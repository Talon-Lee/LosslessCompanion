//
//  AppModel.swift
//  LosslessCompanion
//
//  組合音樂庫、Apple Music 歌單與播放。歌單比對在背景執行，結果以歌曲的 persistent ID 為索引。
//

import AppKit
import Combine
import Foundation

enum AppRuntime {
    case live
    /// 單元測試由 App 載入，不能碰 Music 或音訊裝置
    case testing
    #if DEBUG
    /// 截圖驗證介面用：只讀快取，不控制 Music，也不開啟音訊輸出
    case preview
    #endif

    static let current: AppRuntime = {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return .testing }
        #if DEBUG
        if ProcessInfo.processInfo.environment["LC_PREVIEW"] != nil { return .preview }
        #endif
        return .live
    }()

    var isLive: Bool {
        if case .live = self { return true }
        return false
    }

    /// 讀封面不影響播放；截圖驗證時也可以開啟
    var canReadMusic: Bool {
        isLive || ProcessInfo.processInfo.environment["LC_PREVIEW_READ_MUSIC"] != nil
    }
}

struct PlaylistCoverage {
    let matched: Int
    let total: Int

    var fraction: Double { total == 0 ? 0 : Double(matched) / Double(total) }

    /// 無條件捨去，還差幾首時才不會顯示 100%；加一點點是因為 0.29 × 100 會略小於 29
    static func percent(_ fraction: Double) -> Int {
        Int(fraction * 100 + 1e-9)
    }

    /// 音樂資料庫加上自己的播放列表，同一首只算一次。Apple Music 精選是訂閱來的，不算收藏
    static func library(_ entries: [MusicPlaylistEntry], playlists: [MusicPlaylist], isMatched: (String) -> Bool) -> PlaylistCoverage {
        var ids = Set(entries.map(\.trackID))
        for playlist in playlists where !playlist.isSubscription {
            ids.formUnion(playlist.entries.map(\.trackID))
        }
        return PlaylistCoverage(matched: ids.filter(isMatched).count, total: ids.count)
    }
}

/// 串流途中每秒變好幾次的狀態，不放在 AppModel：它一發布，正在看的整頁都會重算，
/// 播放列表一次要八、九十毫秒，每秒兩次就看得出頓。只有顯示這些值的小視圖觀察這裡
final class StreamStatus: ObservableObject {
    @Published fileprivate(set) var path = StreamPathStatus()
    @Published fileprivate(set) var sampling = StreamSamplingState.off
    /// Hog 模式橋接的狀態；沒有在橋接時是 nil
    @Published fileprivate(set) var bridge: StreamBridgeStatus?
}

final class AppModel: ObservableObject {
    static let shared = AppModel()

    let settings = AppSettings.shared
    let library: LocalLibrary
    let playlists: PlaylistStore
    let player: PlaybackCoordinator
    let musicVolume = MusicVolume()
    let navigation = NavigationModel()
    /// 剛加進待播清單的首數，待播鍵上顯示一下
    let queueAdditions = QueueAdditions()
    let review = MatchReviewStore()
    let playCounts = PlayCountStore()
    let albumMerges = AlbumMergeStore()
    let organizer = LibraryOrganizer()
    let folderPlaylists = FolderPlaylistStore()
    let inbox = InboxModel()
    let routing: OutputRouting
    let stream = StreamStatus()
    private let volumeHold: StreamVolumeHold

    @Published private(set) var matches = [String: LocalMatch]()
    @Published private(set) var index = LibraryIndex()
    /// Apple Music 資料庫的歌手與專輯，搜尋與歌手頁用
    @Published private(set) var streamIndex = StreamIndex()
    /// 本地路徑對應到的 Music 歌曲
    @Published private(set) var appleEntries = [String: MusicPlaylistEntry]()
    /// 資料庫與播放列表裡的所有 Music 歌曲，以歌曲 ID 查
    private var entriesByID = [String: MusicPlaylistEntry]()
    @Published private(set) var libraryCoverage = PlaylistCoverage(matched: 0, total: 0)
    /// 剛完成的整理，顯示可以復原的提示
    @Published var organizeNotice: OrganizeRecord?
    /// 也在 Music 資料庫裡的本地檔案，改名或搬移後 Music 可能找不到
    @Published private(set) var musicFilePaths = Set<String>()
    @Published private(set) var suggester = MatchSuggester()
    /// 未匹配曲目的最佳候選分數；沒有候選的不在裡面
    @Published private(set) var reviewScores = [String: Int]()
    /// 硬碟上的重複檔案，對應到已經配對的那一份
    @Published private(set) var duplicates = [String: LibraryTrack]()
    /// 在 Apple Music 裡沒有對應的本地音樂：沒有任何候選的，加上使用者標記為僅本地的
    @Published private(set) var localOnlyTracks = [LibraryTrack]()
    /// 僅本地的曲目依專輯分組，專輯檢視用
    @Published private(set) var localOnlyAlbums = [AlbumGroup]()
    /// 配對到 Music 喜好歌曲的本地檔案
    @Published private(set) var favoritePaths = Set<String>()
    /// Music 裡的喜好歌曲，串流沒有本地檔案時用這個判斷
    @Published private(set) var favoriteTrackIDs = Set<String>()
    @Published private(set) var outputDeviceName = ""
    /// Music 的聲音沒有從所選的 DAC 出來時，實際出聲的裝置
    @Published private(set) var strayDeviceName: String?
    /// 輸出裝置自己的音量；沒有音量控制的裝置是 nil
    @Published private(set) var deviceVolume: Float?
    @Published private(set) var isMusicStalled = false
    /// 沒有讀取音樂資料夾的權限（換新組建後系統的「文件」授權會消失）
    @Published private(set) var folderAccessDenied = false
    @Published private(set) var streamFormat: StreamFormat?
    /// 收不到 Apple Music 的聲音時是原因，VU 錶的位置改成說明
    @Published private(set) var streamSilence: StreamSilence?
    /// 串流播放中第一個有問題的項目，顯示在播放列
    @Published private(set) var streamWarning: String?
    @Published private(set) var isMatching = false
    /// 橋接開不起來或意外結束的原因，下次成功時清掉
    @Published private(set) var bridgeProblem: String?

    // 值沒變就不寫：@Published 不管新舊相不相同都會通知
    private(set) var streamPath: StreamPathStatus {
        get { stream.path }
        set { if newValue != stream.path { stream.path = newValue } }
    }
    private(set) var streamSampling: StreamSamplingState {
        get { stream.sampling }
        set { if newValue != stream.sampling { stream.sampling = newValue } }
    }
    private(set) var bridgeStatus: StreamBridgeStatus? {
        get { stream.bridge }
        set { if newValue != stream.bridge { stream.bridge = newValue } }
    }

    /// 設定頁上橋接那一列的說明；沒有特別的狀況是 nil
    var bridgeSummary: String? {
        if !StreamBridgeClient.isInstalled {
            return String(localized: "需要先安裝 LosslessCompanion Bridge 虛擬裝置。")
        }
        if let problem = bridgeProblem {
            return String(localized: "橋接沒有啟動：\(problem)。這段期間改用一般方式播放。")
        }
        return bridgeStatus.map {
            String(localized: "橋接中：\(Format.sampleRate($0.sampleRate))，四捨五入到 \($0.sourceBits)-bit。")
        }
    }

    private static let fullVolumeThreshold: Float = 0.995
    private static let handbackDelay: TimeInterval = 1

    private let matchQueue = DispatchQueue(label: "AppModel.match", qos: .userInitiated)
    private let suggestionCache = MatchSuggestionCache()
    private var matchToken = 0
    /// 比對時學到的歌手對照，配對視窗找候選也用得到
    private var artistAliases = [String: Set<String>]()
    /// 配對視窗用的索引，音樂庫沒變就沿用
    private var matchIndex: (tracks: [LibraryTrack], index: LocalMatchIndex)?
    private var entrySearchKeys = [String: String]()
    /// 專輯、歌手、類型的搜尋用鍵；文字沒變就沿用，正規化很慢
    private var groupSearchKeys = [String: (text: String, key: String)]()
    private var cancellables = Set<AnyCancellable>()
    private var rateMatcher: StreamRateMatcher?
    private let sampleMonitor: StreamSampleMonitor
    private let streamLoudness = MainActor.assumeIsolated { StreamLoudnessStore.shared }
    private var musicTransport: AppleMusicTransport?
    private var engineTransport: EngineTransport?
    let streamBridge = StreamBridgeClient()
    private var streamRelease = StreamRelease()
    private(set) var hearing = StreamHearing.unknown
    private var strayUID: String?
    private var strayingSince: Date?
    /// 換裝置的過程不算
    private static let strayTolerance: TimeInterval = 1.5
    private var streamTrackID: String?
    private var soundCheckSignal: Bool?
    private var lossyStart = LossyStartTracker()
    private var warningFilter = StreamWarningFilter()

    private static let streamWatchInterval: TimeInterval = 2
    private var nowPlaying: NowPlayingPublisher?
    private let stallMonitor = MusicStallMonitor()
    private var restartPolicy = MusicRestartPolicy()
    private var isRestartingMusic = false

    private init() {
        library = LocalLibrary()
        playlists = PlaylistStore()

        let routing = OutputRouting { [settings] in settings.deviceUID }
        self.routing = routing
        let volumeHold = StreamVolumeHold()
        self.volumeHold = volumeHold
        let sampleMonitor = StreamSampleMonitor()
        self.sampleMonitor = sampleMonitor
        let uid: () -> String? = { routing.currentUID }

        let stream: StreamTransport
        let local: LocalTransport
        if AppRuntime.current.isLive {
            let music = AppleMusicTransport()
            musicVolume.transport = music
            musicTransport = music
            music.onSeek = { [streamLoudness] in
                sampleMonitor.beginSegment()
                streamLoudness.seeked()
            }
            stream = music
            let engine = EngineTransport { [settings] uid in
                // 輔助程序要讀到原本的音量，結束時才還原得回去
                volumeHold.release()
                sampleMonitor.stop()
                return settings.outputOptions(for: uid)
            }
            engineTransport = engine
            local = engine
        }
        else {
            stream = InertStreamTransport()
            local = InertLocalTransport()
        }
        player = PlaybackCoordinator(local: local, stream: stream, deviceUID: uid)

        player.onFolderAccessDenied = { [weak self] in self?.folderAccessDenied = true }
        player.onLocalPlayCounted = { [playCounts] track in playCounts.recordPlay(of: track.path) }
        player.followsAutoplay = { [settings] in settings.followsMusicAutoplay }
        player.followsMusic = { [settings] in settings.showsMusicPlayback }
        player.currentSource = { [weak self] item in self?.currentSource(of: item) ?? item }
        player.albumIDs = { [weak self] item in self?.index.queueAlbums.ids(for: item) ?? [] }
        inbox.libraryTracks = { [library] in library.tracks }
        inbox.musicLibrary = { [playlists] in playlists.library }
        inbox.isMusicLibraryReady = { [playlists] in playlists.lastSynced != nil || !playlists.library.isEmpty }
        inbox.organize = { [weak self] request, completion in
            guard let self else { return }
            self.organize(request, completion: completion)
        }
        if AppRuntime.current.isLive { applyMoves(organizer.recover()) }

        Publishers.CombineLatest3(Publishers.CombineLatest4(library.$tracks, library.$addedAt, playlists.$playlists, playlists.$library),
                                  review.$decisions, albumMerges.$merges)
            .debounce(for: .milliseconds(200), scheduler: DispatchQueue.main)
            .sink { [weak self] sources, decisions, merges in
                let (tracks, addedAt, playlists, musicLibrary) = sources
                self?.rebuild(tracks, addedAt: addedAt, playlists: playlists, musicLibrary: musicLibrary, decisions: decisions, merges: merges)
            }
            .store(in: &cancellables)

        refreshOutputDevice()
        if AppRuntime.current.isLive { startLiveServices(deviceUID: uid) }
        else { library.updateCapabilities(uid().flatMap(ExclusiveOutput.capabilities(deviceUID:))) }
    }

    private func startLiveServices(deviceUID: @escaping () -> String?) {
        ExclusiveOutput.recoverStrandedDevices()
        routing.recover(fallback: settings.deviceUID)
        refreshOutputDevice()
        library.updateCapabilities(deviceUID().flatMap(ExclusiveOutput.capabilities(deviceUID:)))
        routing.onDeviceChanged = { [weak self] in
            self?.library.updateCapabilities(deviceUID().flatMap(ExclusiveOutput.capabilities(deviceUID:)))
            self?.rateMatcher?.reapply()
            self?.refreshOutputDevice()
            self?.updateStreamVolume()
        }
        routing.situation = { [weak self] in self?.streamSituation ?? StreamOutputSituation() }
        routing.isMusicOutputRunning = MusicAudioProcess.isOutputRunning
        routing.onUserChoice = { [streamBridge] _ in streamBridge.updateRestore() }
        routing.onHoldChanged = { [weak self] in self?.refreshStrayDevice() }
        routing.onBridgeLeft = { [weak self] in self?.updateStreamOutput() }
        streamBridge.restoreUID = { [routing] in routing.userUID }
        routing.startListening()
        inbox.start()
        library.refreshIfStale()
        playlists.syncIfStale()
        musicVolume.refresh()

        let matcher = StreamRateMatcher(deviceUID: deviceUID)
        matcher.bridge = streamBridge
        matcher.usesBridge = { [settings] in
            settings.usesHogBridge && StreamBridgeClient.isInstalled && StreamBridgeClient.hasMicrophoneAccess
        }
        matcher.onBridgeFailed = { [weak self] reason in self?.bridgeProblem = reason }
        matcher.onBridgeSettled = { [weak self] in self?.updateStreamOutput() }
        engineTransport?.beforeExclusive = { [weak matcher, routing] in
            matcher?.stopBridgeForExclusive()
            routing.releaseNow()
        }
        musicTransport?.prepare = { [weak matcher, routing] startsAtOnce, start in
            guard let matcher else { return start() }
            matcher.ensureBridge(waitsForLock: startsAtOnce) { routing.prepareForStream(start) }
        }
        matcher.holdMusic = { [weak self] done in
            guard let transport = self?.musicTransport else { return done() }
            transport.pauseIfPlaying(completion: done)
        }
        matcher.releaseMusic = { [weak self] done in
            guard let self, let transport = self.musicTransport, self.player.canResumeAfterRateSwitch else { return done() }
            transport.resumeFromStart(completion: done)
        }
        matcher.onSwitchHold = { [weak self] active in self?.player.setRateSwitchHold(active) }
        matcher.isStreamEnding = { [player] in player.isEndingStream }
        streamBridge.onStatus = { [weak self] status in self?.bridgeReported(status) }
        streamBridge.onEnded = { [weak self] reason in
            self?.bridgeProblem = reason
            self?.updateStreamOutput()
        }
        settings.$usesHogBridge
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak matcher] enabled in
                if enabled { self?.requestBridgeAccess() }
                // 播到一半關掉時直接交給 DAC，聲音不會先跑到別的裝置
                else { matcher?.stopBridge(handingDefaultTo: self?.streamPlayback == .playing ? self?.routing.selectedUID : nil) }
            }
            .store(in: &cancellables)
        requestBridgeAccess()
        matcher.onFormat = { [weak self] format in
            guard let self else { return }
            self.streamFormat = format
            self.configureSampling(for: format)
            if self.lossyStart.formatSeen(format, trackID: self.streamTrackID) { self.replayLossyStart() }
            self.refreshStreamPath()
        }
        matcher.onPlaybackChanged = { [weak self, weak matcher] playing in
            if playing { self?.stallMonitor.musicStartedPlaying() }
            else { self?.stallMonitor.musicStoppedPlaying() }
            if playing { matcher?.ensureBridge() }
            self?.updateStreamOutput()
            self?.updateStreamVolume()
            self?.updateSampling(isMusicPlaying: playing)
        }
        matcher.onSignal = { [weak self] signal in self?.apply(signal) }
        matcher.onTrackChanged = { [weak self] id in
            self?.streamTrackID = id
            self?.lossyStart.trackChanged()
            self?.streamPath.overloads = 0
            self?.streamPath.switchTime = nil
            self?.sampleMonitor.beginTrack(id: id)
        }
        matcher.onRateSwitched = { [weak self] elapsed in
            self?.streamPath.switchTime = elapsed
            self?.refreshStreamPath()
        }
        matcher.start()
        rateMatcher = matcher

        sampleMonitor.onState = { [weak self] state in self?.streamSampling = state }
        sampleMonitor.onHearing = { [weak self] hearing in self?.hearingChanged(hearing) }
        sampleMonitor.onTick = { [streamLoudness] in streamLoudness.collect() }
        Timer.publish(every: Self.streamWatchInterval, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.updateStreamOutput()
                self?.routing.settle()
                self?.routing.rescueFromBridge()
                self?.watchStream()
            }
            .store(in: &cancellables)
        // @Published 在新值寫入前就發出，延到下一輪才讀得到新設定
        settings.$verifiesStreamSamples
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateSampling(isMusicPlaying: self?.rateMatcher?.isMusicPlaying == true)
            }
            .store(in: &cancellables)
        // VU 錶與波形的開關也決定 tap 要不要開
        settings.$showsVUMeter.combineLatest(settings.$showsWaveform)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateSampling(isMusicPlaying: self?.rateMatcher?.isMusicPlaying == true)
            }
            .store(in: &cancellables)

        stallMonitor.isSuppressed = { BitPerfectClient.isExclusive }
        stallMonitor.onStallChanged = { [weak self] stalled in
            if stalled { self?.recoverFromStall() }
            else { self?.isMusicStalled = false }
        }
        player.isMusicOutputStuck = { MusicAudioProcess.isOutputRunning() == false }
        player.onMusicStuck = { [weak self] in self?.recoverFromStall() }

        // 不是每首串流都有無損規格的日誌，換歌時要清掉，否則會顯示上一首的規格
        player.$currentIndex
            .removeDuplicates()
            .sink { [weak self] _ in self?.streamFormat = nil }
            .store(in: &cancellables)
        // 自動播放的歌是 Music 先開始播、這裡才跟上，規格可能已經到了，要取回 Music 這首的紀錄。
        // 接連兩首自動播放時佇列位置不變，上面不會清掉，所以這裡一律重設
        player.onAutoplayFollowed = { [weak self] in
            guard let self else { return }
            self.streamFormat = self.rateMatcher?.currentTrackFormat
            self.refreshStreamPath()
        }

        settings.$deviceUID
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshOutputDevice()
                self?.rateMatcher?.outputDeviceChanged()
                self?.updateStreamOutput()
                self?.updateStreamVolume()
            }
            .store(in: &cancellables)

        // 停止的時間要在當下記住：下面等到下一輪的時候，Music 的通知可能已經先到了
        player.$status
            .removeDuplicates()
            .dropFirst()
            .filter { $0 == .idle }
            .sink { [weak self] _ in self?.streamRelease.ended(at: ProcessInfo.processInfo.systemUptime) }
            .store(in: &cancellables)

        player.$status
            .removeDuplicates()
            .filter { $0 == .idle }
            .sink { [weak self] _ in self?.rateMatcher?.reapply() }
            .store(in: &cancellables)

        // Published 在值改變之前發出，要等主執行緒下一輪才讀得到新狀態
        player.$status
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                self?.updateStreamOutput()
                self?.updateStreamVolume()
                // 交還 DAC 給 Music 時輔助程序還沒退出，等它放手再看一次
                if status == .idle {
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.handbackDelay) { self?.updateStreamVolume() }
                }
            }
            .store(in: &cancellables)

        settings.outputOptionsChanged
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.updateStreamVolume() }
            .store(in: &cancellables)

        // 使用者可能隨時用鍵盤改系統音量，開始播放與換歌時都重新讀一次
        Publishers.Merge(player.$status.map { _ in () }, player.$currentIndex.map { _ in () })
            .sink { [weak self] in self?.refreshDeviceVolume() }
            .store(in: &cancellables)

        settings.$showsMusicPlayback
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] shows in
                if shows { self?.player.followMusicIfPlaying() }
                else { self?.player.stopFollowingMusic() }
            }
            .store(in: &cancellables)
        player.followMusicIfPlaying()

        nowPlaying = NowPlayingPublisher(player: player)
        // 啟動時就實際讀一個檔案，系統的授權詢問才會在使用者看著 App 時跳出，而不是播放到一半
        checkFolderAccess()

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                self?.playlists.syncIfStale()
                self?.library.refreshIfStale()
                self?.musicVolume.refresh()
                self?.sampleMonitor.retryIfSilent()
                if self?.folderAccessDenied == true { self?.checkFolderAccess() }
            }
            .store(in: &cancellables)
    }

    /// 橋接中輔助程序每半秒回報一次
    func bridgeReported(_ status: StreamBridgeStatus?) {
        let wasBridging = bridgeStatus != nil
        bridgeStatus = status
        // 開始或結束橋接時 Music 換了輸出裝置，樣本檢查要跟著換
        if wasBridging != (status != nil) {
            updateSampling(isMusicPlaying: rateMatcher?.isMusicPlaying == true)
            hearingChanged(hearing)
        }
        if status != nil, bridgeProblem != nil { bridgeProblem = nil }
    }

    // MARK: - Lookups

    func match(for entry: MusicPlaylistEntry) -> LocalMatch? {
        matches[entry.trackID]
    }

    /// Music 沒有回報長度的歌，用配對到的檔案的長度
    func duration(of song: AlbumSong) -> TimeInterval {
        guard case .apple(let entry) = song, entry.duration <= 0 else { return song.duration }
        return match(for: entry)?.track.duration ?? 0
    }

    /// 這首歌的所有本地候選。整理歌名要零點幾秒，在背景做
    func localCandidates(for entry: MusicPlaylistEntry) async -> LocalMatchCandidates {
        let tracks = library.tracks, aliases = artistAliases
        let known = matchIndex.flatMap { $0.tracks == tracks ? $0.index : nil }
        let (index, candidates) = await Task.detached(priority: .userInitiated) {
            let index = known ?? LocalMatchIndex(tracks: tracks)
            return (index, LocalMatchCandidates(entry: entry, index: index, aliases: aliases))
        }.value
        matchIndex = (tracks, index)
        return candidates
    }

    /// 同一張 Apple Music 專輯的其他歌在硬碟上的資料夾，要找的檔案多半也在那裡
    func localFolders(near entry: MusicPlaylistEntry) -> Set<String> {
        let songs = [entry] + (musicAlbum(forTrackID: entry.trackID)?.playlist.entries ?? [])
        return Set(songs.compactMap { matches[$0.trackID]?.track.folder })
    }

    /// 這首歌的本地檔案所在的專輯
    func localAlbum(for entry: MusicPlaylistEntry) -> AlbumGroup? {
        match(for: entry).flatMap { index.albumsByPath[$0.track.path] }
    }

    /// 串流中的歌曲也算，只要它有本地檔案
    func localAlbum(for item: QueueItem) -> AlbumGroup? {
        let path = item.local?.path ?? item.stream.flatMap { matches[$0.trackID]?.track.path }
        return path.flatMap { index.albumsByPath[$0] }
    }

    /// 佇列裡這首歌對應的 Music 歌曲，用來替它挑本地檔案。
    /// 自動播放接上、還沒加入資料庫的歌沒有，連結了也沒有地方可以播
    func appleEntry(for item: QueueItem) -> MusicPlaylistEntry? {
        item.stream.map { entriesByID[$0.trackID] } ?? item.local.flatMap { appleEntries[$0.path] }
    }

    private func currentSource(of item: QueueItem) -> QueueItem {
        guard let stream = item.stream, let entry = entriesByID[stream.trackID] else { return item }
        return QueueBuilder.rematched(item, match: matches[stream.trackID]?.track, isStreamable: entry.isStreamable,
                                      preference: settings.preference(for: stream.playlistID))
    }

    /// Music 資料庫裡這首歌的專輯；不在資料庫的歌（例如精選歌單裡的）沒有
    func musicAlbum(forTrackID trackID: String) -> MusicAlbum? {
        index.musicAlbumsByTrack[trackID]
    }

    /// 本地曲目配對到的 Music 歌曲所在的專輯；沒有配對或不在資料庫裡就是 nil
    func musicAlbum(for track: LibraryTrack) -> MusicAlbum? {
        appleEntries[track.path].flatMap { index.musicAlbumsByTrack[$0.trackID] }
    }

    /// 這個名稱的本地歌手；Apple Music 上的寫法和本地不同時，靠比對時學到的對照
    func localArtist(named name: String) -> ArtistGroup? {
        if let artist = index.artistsByName[name] { return artist }
        return streamIndex.artist(named: name)
            .flatMap { streamIndex.localName(for: $0) }
            .flatMap { index.artistsByName[$0] }
    }

    /// 這位歌手在 Apple Music 資料庫裡的歌曲（所有播放列表，歌曲 ID 不重複）
    func streamArtist(named name: String) -> StreamIndex.Artist? {
        streamIndex.artist(named: name)
    }

    /// 本地歌手在 Apple Music 裡、硬碟上沒有檔案的歌曲
    func streamOnlyItems(forLocalArtist name: String) -> [StreamIndex.Item] {
        streamIndex.streamOnlyItems(forLocalArtist: name) { [matches] in matches[$0.trackID] != nil }
    }

    func libraryAlbums(forLocalArtist name: String) -> [MusicAlbum] {
        streamIndex.libraryAlbums(forLocalArtist: name)
    }

    func libraryAlbums(forStreamArtist name: String) -> [MusicAlbum] {
        streamIndex.libraryAlbums(forStreamArtist: name)
    }

    /// 收錄這首歌的播放列表，依側欄順序
    func playlists(containing trackID: String) -> [MusicPlaylist] {
        playlists.playlists.filter { playlist in playlist.entries.contains { $0.trackID == trackID } }
    }

    /// 播放列表內搜尋用。正規化要做繁簡與假名轉換，很慢，每首歌只算一次
    func searchKey(for entry: MusicPlaylistEntry) -> String {
        if let key = entrySearchKeys[entry.trackID] { return key }
        let key = SearchText.normalize(entry.title + "\n" + entry.artist + "\n" + entry.album)
        entrySearchKeys[entry.trackID] = key
        return key
    }

    private func groupKey(_ id: String, _ text: String) -> String {
        if let cached = groupSearchKeys[id], cached.text == text { return cached.key }
        let key = SearchText.normalize(text)
        groupSearchKeys[id] = (text, key)
        return key
    }

    /// 頁面內搜尋：每個詞都要出現在專輯名或歌手裡；沒有詞就原樣回傳
    func searching(_ albums: [AlbumGroup], _ query: String) -> [AlbumGroup] {
        let tokens = SearchText.tokens(of: query)
        guard !tokens.isEmpty else { return albums }
        return albums.filter { album in
            let key = groupKey("a:" + album.id, album.title + "\n" + album.artist)
            return tokens.allSatisfy(key.contains)
        }
    }

    func searching(_ albums: [MusicAlbum], _ query: String) -> [MusicAlbum] {
        let tokens = SearchText.tokens(of: query)
        guard !tokens.isEmpty else { return albums }
        return albums.filter { album in
            let key = groupKey("m:" + album.id, album.title + "\n" + album.artist)
            return tokens.allSatisfy(key.contains)
        }
    }

    func searching(_ artists: [ArtistGroup], _ query: String) -> [ArtistGroup] {
        let tokens = SearchText.tokens(of: query)
        guard !tokens.isEmpty else { return artists }
        return artists.filter { artist in
            let key = groupKey("r:" + artist.id, artist.name)
            return tokens.allSatisfy(key.contains)
        }
    }

    func searching(_ groups: [CategoryGroup], _ query: String) -> [CategoryGroup] {
        let tokens = SearchText.tokens(of: query)
        guard !tokens.isEmpty else { return groups }
        return groups.filter { group in
            let key = groupKey("c:" + group.id, group.name)
            return tokens.allSatisfy(key.contains)
        }
    }

    /// LibraryTrack.searchKey 已經正規化（標題、歌手、專輯）
    func searching(_ tracks: [LibraryTrack], _ query: String) -> [LibraryTrack] {
        let tokens = SearchText.tokens(of: query)
        guard !tokens.isEmpty else { return tracks }
        return tracks.filter { track in tokens.allSatisfy(track.searchKey.contains) }
    }

    func isFavorite(_ item: QueueItem) -> Bool {
        if let path = item.local?.path, favoritePaths.contains(path) { return true }
        return item.stream.map { favoriteTrackIDs.contains($0.trackID) } ?? false
    }

    var albums: [AlbumGroup] { index.albums }
    var artists: [ArtistGroup] { index.artists }

    func sortedEntries(of playlist: MusicPlaylist) -> [MusicPlaylistEntry] {
        TrackSorter.sorted(playlist.entries, by: settings.trackSort(for: playlist.id), fields: \.sortFields)
    }

    /// Music 資料庫的專輯加上只有本地檔案的歌，依專輯順序
    func songs(of album: MusicAlbum) -> [AlbumSong] {
        index.completedAlbums[album.id] ?? album.playlist.entries.map(AlbumSong.apple)
    }

    func sorted(_ songs: [AlbumSong], for playlist: MusicPlaylist) -> [AlbumSong] {
        let addedAt = library.addedAt
        return TrackSorter.sorted(songs, by: settings.trackSort(for: playlist.id)) { song in
            switch song {
            case .apple(let entry): entry.sortFields
            case .local(let track): track.sortFields(addedAt: addedAt[track.path] ?? 0)
            }
        }
    }

    /// 硬碟上有檔案，Apple Music 資料庫裡沒有這首歌。重複的檔案不算，它的另一份已經配對了
    func isLocalOnly(_ track: LibraryTrack) -> Bool {
        appleEntries[track.path] == nil && duplicates[track.path] == nil
    }

    func sortedTracks(_ tracks: [LibraryTrack], by sort: TrackSort) -> [LibraryTrack] {
        let addedAt = library.addedAt
        let records = playCounts.records
        return TrackSorter.sorted(tracks, by: sort) {
            $0.sortFields(addedAt: addedAt[$0.path] ?? 0, plays: records[$0.path]?.count ?? 0)
        }
    }

    func coverage(of playlist: MusicPlaylist) -> PlaylistCoverage {
        PlaylistCoverage(matched: playlist.entries.filter { matches[$0.trackID] != nil }.count,
                         total: playlist.entries.count)
    }

    /// 只有本地檔案的歌當然也能用本地播放
    func coverage(of songs: [AlbumSong]) -> PlaylistCoverage {
        PlaylistCoverage(matched: songs.filter { song in
            if case .apple(let entry) = song { return matches[entry.trackID] != nil }
            return true
        }.count, total: songs.count)
    }

    /// 裝置音量若是數位縮放，樣本到了 DAC 就不是原樣
    var isDeviceAttenuated: Bool {
        (deviceVolume ?? 1) < Self.fullVolumeThreshold
    }

    func reviewStatus(of track: LibraryTrack) -> ReviewStatus {
        if let link = review.decisions.links[track.path] { return .linked(link) }
        if review.decisions.localOnly.contains(track.path) { return .localOnly }
        return index.unmatchedPaths.contains(track.path) ? .unmatched : .automatic
    }

    /// 可以放心一次連結的曲目：全部欄位都相符，而且那首歌還沒有對應的本地檔案
    func certainLinks(in tracks: [LibraryTrack]) -> [(track: LibraryTrack, entry: MusicPlaylistEntry)] {
        var used = Set<String>()
        // 分數已經算好，先用它篩掉絕大多數曲目；校閱視窗每次重繪都會呼叫
        return tracks.filter { (reviewScores[$0.path] ?? 0) >= MatchSuggester.certainScore }.compactMap { track in
            guard let best = suggester.suggestions(for: track, limit: 1).first, best.isCertain,
                  match(for: best.entry) == nil, used.insert(best.entry.trackID).inserted else { return nil }
            return (track, best.entry)
        }
    }

    /// 重複檔案不缺對應的歌曲，不用校閱。有候選的排在前面，分數高的先看
    var reviewQueue: [LibraryTrack] {
        let scores = reviewScores
        let duplicates = self.duplicates
        return index.unmatchedTracks.filter { duplicates[$0.path] == nil }.enumerated().sorted { lhs, rhs in
            let left = scores[lhs.element.path] ?? 0
            let right = scores[rhs.element.path] ?? 0
            return left != right ? left > right : lhs.offset < rhs.offset
        }.map(\.element)
    }

    // MARK: - Playback

    func play(_ playlist: MusicPlaylist, from entry: MusicPlaylistEntry? = nil, forcedRoute: PlaybackRoute? = nil, shuffled: Bool = false) {
        play(sortedEntries(of: playlist).map(AlbumSong.apple), in: playlist, from: entry.map(AlbumSong.apple),
             forcedRoute: forcedRoute, shuffled: shuffled)
    }

    /// 照傳入的順序播放，專輯頁裡可能有只有本地檔案的歌
    func play(_ songs: [AlbumSong], in playlist: MusicPlaylist, from song: AlbumSong? = nil, forcedRoute: PlaybackRoute? = nil,
              shuffled: Bool = false) {
        let preference = settings.preference(for: playlist.id)
        let built = QueueBuilder.items(for: playlist, songs: songs, startingAt: song,
                                       preference: preference, forcedRoute: forcedRoute) {
            matches[$0.trackID]?.track
        }
        guard !built.items.isEmpty else { return }
        if shuffled {
            player.play(items: built.items.shuffled(), startIndex: 0)
        }
        else {
            player.play(items: built.items, startIndex: built.index)
        }
    }

    /// 跨播放列表的歌曲清單，例如某位歌手的所有歌。每首歌各自依所在播放列表的來源設定決定走本地或串流，
    /// 播放時仍然用那首歌所在的播放列表去找（Music 腳本需要播放列表與歌曲 ID）
    func play(streamItems items: [StreamIndex.Item], from start: StreamIndex.Item? = nil, shuffled: Bool = false) {
        var queue = [QueueItem]()
        var startIndex = 0
        for item in items {
            if item.id == start?.id { startIndex = queue.count }
            queue += queueItems([item.entry], in: item.playlist)
        }
        guard !queue.isEmpty else { return }
        if shuffled {
            player.play(items: queue.shuffled(), startIndex: 0)
        }
        else {
            player.play(items: queue, startIndex: min(startIndex, queue.count - 1))
        }
    }

    func playNext(streamItems items: [StreamIndex.Item]) {
        addToQueue(items.flatMap { queueItems([$0.entry], in: $0.playlist) }, next: true)
    }

    func enqueue(streamItems items: [StreamIndex.Item]) {
        addToQueue(items.flatMap { queueItems([$0.entry], in: $0.playlist) }, next: false)
    }

    /// 整張專輯，包含 Apple Music 沒有的歌
    func play(_ album: MusicAlbum) {
        play(sorted(songs(of: album), for: album.playlist), in: album.playlist)
    }

    /// 從第一首開始播整張，播完回到第一首。不管頁面目前怎麼排序，都照專輯的順序
    func loop(_ album: MusicAlbum) {
        guard !queueItems(songs(of: album), in: album.playlist).isEmpty else { return }
        player.repeatMode = .album
        play(songs(of: album), in: album.playlist)
    }

    func loop(_ album: AlbumGroup) {
        player.repeatMode = .album
        play(tracks: album.tracks)
    }

    func playNext(_ album: MusicAlbum) {
        addToQueue(queueItems(songs(of: album), in: album.playlist), next: true)
    }

    func enqueue(_ album: MusicAlbum) {
        addToQueue(queueItems(songs(of: album), in: album.playlist), next: false)
    }

    func play(tracks: [LibraryTrack], from track: LibraryTrack? = nil, shuffled: Bool = false) {
        let items = (shuffled ? tracks.shuffled() : tracks).map { QueueItem(track: $0) }
        let index = track.flatMap { tracks.firstIndex(of: $0) } ?? 0
        guard !items.isEmpty else { return }
        player.play(items: items, startIndex: shuffled ? 0 : index)
    }

    func playNext(tracks: [LibraryTrack]) {
        addToQueue(tracks.map { QueueItem(track: $0) }, next: true)
    }

    func playNext(_ entries: [MusicPlaylistEntry], in playlist: MusicPlaylist) {
        addToQueue(queueItems(entries, in: playlist), next: true)
    }

    func enqueue(tracks: [LibraryTrack]) {
        addToQueue(tracks.map { QueueItem(track: $0) }, next: false)
    }

    func enqueue(_ entries: [MusicPlaylistEntry], in playlist: MusicPlaylist) {
        addToQueue(queueItems(entries, in: playlist), next: false)
    }

    /// 閒置時會直接開始播放，那時不用說加了幾首
    private func addToQueue(_ items: [QueueItem], next: Bool) {
        let isIdle = player.status == .idle
        if next { player.playNext(items) }
        else { player.enqueue(items) }
        if !isIdle { queueAdditions.add(items.count) }
    }

    private func queueItems(_ entries: [MusicPlaylistEntry], in playlist: MusicPlaylist) -> [QueueItem] {
        queueItems(entries.map(AlbumSong.apple), in: playlist)
    }

    private func queueItems(_ songs: [AlbumSong], in playlist: MusicPlaylist) -> [QueueItem] {
        QueueBuilder.items(for: playlist, songs: songs, startingAt: nil,
                           preference: settings.preference(for: playlist.id)) { matches[$0.trackID]?.track }.items
    }

    func restartMusic() {
        isMusicStalled = false
        performMusicRestart()
    }

    /// 自動重開，串流會從同一首接回去。短時間內又卡住代表重開沒有用，
    /// 這時停下來改成提示，不然 Music 會一路跳歌把佇列跑完
    private func recoverFromStall() {
        guard !isRestartingMusic else { return }
        if restartPolicy.allowsRestart(at: Date()) {
            performMusicRestart()
        }
        else {
            isMusicStalled = true
            // 使用者在 Music 播的歌不由這裡暫停
            if player.isFollowingMusic { player.stopFollowingMusic() }
            else { player.musicStayedStuck() }
        }
    }

    private func performMusicRestart() {
        guard !isRestartingMusic else { return }
        isRestartingMusic = true
        let willResume = player.musicWillRestart()
        stallMonitor.restartMusic { [weak self] in
            guard let self else { return }
            self.isRestartingMusic = false
            if willResume { self.player.musicDidRestart() }
            else { self.player.noteMusicRestarted() }
        }
    }

    /// 只讀一個檔案（沒有索引時列出資料夾），不掃描。權限被拒才顯示提示，拿到權限就收起來
    private func checkFolderAccess() {
        let path = library.tracks.first?.path
        let folders = library.folders
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let denied = FolderAccess.isDenied(filePath: path, folders: folders)
            DispatchQueue.main.async { self?.folderAccessDenied = denied }
        }
    }

    func dismissFolderAccess() {
        folderAccessDenied = false
    }

    #if DEBUG
    func injectPreviewNoAccess() { folderAccessDenied = true }
    #endif

    func dismissStall() {
        stallMonitor.dismiss()
    }

    /// 沒有麥克風權限時 Hog 模式不啟用，串流照一般方式播放，不會變成無聲
    private func requestBridgeAccess() {
        guard settings.usesHogBridge, StreamBridgeClient.isInstalled else { return }
        StreamBridgeClient.requestMicrophoneAccess { [weak self] granted in
            guard let self else { return }
            if granted {
                if self.bridgeProblem == Self.microphoneProblem { self.bridgeProblem = nil }
                self.rateMatcher?.reapply()
            }
            else {
                self.bridgeProblem = Self.microphoneProblem
            }
        }
    }

    private static let microphoneProblem = String(localized: "沒有麥克風權限，請到「系統設定 › 隱私權與安全性 › 麥克風」打開 LosslessCompanion")

    func prepareForTermination() {
        rateMatcher?.stop()
        rateMatcher?.stopBridge(wait: true)
        player.stopForTermination()
        volumeHold.release()
        routing.releaseNow()
        streamLoudness.flush()
    }

    /// 等這個程序結束、DAC 交還後才開新的，兩邊才不會同時搶輸出
    func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; /usr/bin/open \"$2\"",
                             "sh", String(getpid()), Bundle.main.bundlePath]
        guard (try? process.run()) != nil else { return }
        NSApp.terminate(nil)
    }

    // MARK: - Folder playlists

    func openFolderPlaylist(for folder: String) {
        navigation.open(.folderPlaylist(folderPlaylists.add(folder: folder).id))
    }

    /// 這個資料夾與它上面幾層，都可以變成播放列表
    func folderChoices(for folder: String) -> [String] {
        FolderPlaylistPlanner.choices(for: folder, roots: library.folders)
    }

    func removeFolderPlaylist(_ playlist: FolderPlaylist) {
        folderPlaylists.remove(id: playlist.id)
        if navigation.selection == .folderPlaylist(playlist.id) { navigation.open(.home) }
    }

    // MARK: - Organizing files

    /// 只問已經開著的 Music，不會為了這個把它叫起來
    func refreshMusicFiles() {
        guard AppRuntime.current.canReadMusic, MusicScriptRunner.shared.isMusicRunning else { return }
        MusicScriptRunner.shared.runInSubprocess(MusicScripts.fileTrackLocations) { [weak self] result in
            guard case .success(let text) = result else { return }
            let paths = Set(text.split(whereSeparator: \.isNewline).map { String($0).precomposedStringWithCanonicalMapping })
            DispatchQueue.main.async { self?.musicFilePaths = paths }
        }
    }

    func musicFileCount(in paths: [String]) -> Int {
        paths.filter { musicFilePaths.contains($0.precomposedStringWithCanonicalMapping) }.count
    }

    /// 佇列裡的檔案不能動：引擎接下來要用舊路徑開啟它們
    func isInQueue(_ paths: Set<String>) -> Bool {
        player.status != .idle && player.queue.contains { $0.local.map { paths.contains($0.path) } ?? false }
    }

    func organize(_ request: OrganizeRequest, progress: @escaping (Int, Int) -> Void = { _, _ in },
                  completion: @escaping (Result<OrganizeOutcome, Error>) -> Void) {
        guard !isInQueue(Set(request.moves.map(\.from) + request.tags.map(\.path))) else {
            completion(.failure(OrganizeError.inQueue))
            return
        }
        let organizer = self.organizer
        FileWork.shared.begin()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result {
                try organizer.run(request) { done, total in DispatchQueue.main.async { progress(done, total) } }
            }
            DispatchQueue.main.async {
                FileWork.shared.end()
                if case .success(let outcome) = result { self?.finish(outcome.record) }
                completion(result)
            }
        }
    }

    func undo(_ record: OrganizeRecord, completion: @escaping (Error?) -> Void = { _ in }) {
        guard !isInQueue(Set(record.moves.map(\.to) + record.tags.map(\.path))) else {
            completion(OrganizeError.inQueue)
            return
        }
        let organizer = self.organizer
        FileWork.shared.begin()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try organizer.undo(record) }
            DispatchQueue.main.async {
                FileWork.shared.end()
                guard let self else { return }
                switch result {
                case .success:
                    self.applyMoves(record.moves.reversed().map(\.reversed))
                    self.library.markOutdated(record.tags.map(\.path))
                    if let album = record.mergedAlbum { self.albumMerges.remove(folders: record.mergedFolders ?? [], from: album) }
                    self.organizer.finish(undoing: record)
                    if record.fromInbox == true { self.inbox.hold(record.moves.map(\.from)) }
                    if self.organizeNotice?.id == record.id { self.organizeNotice = nil }
                    self.library.rescan()
                    completion(nil)
                case .failure(let error):
                    completion(error)
                }
            }
        }
    }

    /// 只有選擇搬移檔案時才會碰到硬碟
    func merge(_ sources: [AlbumGroup], into target: AlbumGroup, title: String?, movesFiles: Bool,
               progress: @escaping (Int, Int) -> Void = { _, _ in }, completion: @escaping (Result<OrganizeOutcome, Error>) -> Void) {
        let name = title ?? target.title
        var request = OrganizeRequest(title: String(localized: "合併《\(name)》"))
        request.mergedAlbum = target.id
        request.mergedFolders = sources.flatMap { albumMerges.merges.merge(containing: $0.id)?.folders ?? [$0.id] }
        if movesFiles { request.moves = AlbumMergePlanner.moves(into: target, from: sources) }
        albumMerges.merge(target: target.id, sources: sources.map(\.id), title: title,
                          contents: MergedContents(tracks: target.tracks + sources.flatMap(\.tracks)))
        organize(request, progress: progress) { [weak self] result in
            if case .failure = result { self?.albumMerges.remove(folders: request.mergedFolders ?? [], from: target.id) }
            completion(result)
        }
    }

    private func finish(_ record: OrganizeRecord) {
        applyMoves(record.moves)
        let destinations = Dictionary(record.moves.map { ($0.from, $0.to) }, uniquingKeysWith: { first, _ in first })
        library.markOutdated(record.tags.map { destinations[$0.path] ?? $0.path })
        organizer.finish(record)
        organizeNotice = record
        library.rescan()
    }

    private func applyMoves(_ moves: [FileMove]) {
        guard !moves.isEmpty else { return }
        library.applyMoves(moves)
        albumMerges.apply(moves)
        review.apply(moves)
        playCounts.apply(moves)
    }

    // MARK: - Derived data

    private func refreshOutputDevice() {
        outputDeviceName = routing.currentUID.flatMap(OutputDeviceInfo.name(uid:)) ?? String(localized: "未知裝置")
        refreshDeviceVolume()
    }

    // MARK: - 串流的輸出

    private var streamSituation: StreamOutputSituation {
        StreamOutputSituation(playback: streamPlayback, bridge: rateMatcher?.bridgePhase ?? .off, selectedUID: routing.selectedUID)
    }

    private var streamPlayer: StreamRelease.Player {
        guard player.status != .idle else { return .idle }
        guard player.activeRoute == .appleMusic else { return .local }
        return player.status == .paused ? .paused : .playing
    }

    private var streamPlayback: StreamOutputSituation.Playback {
        streamRelease.playback(streamPlayer, isMusicPlaying: rateMatcher?.isMusicPlaying == true, at: ProcessInfo.processInfo.systemUptime)
    }

    /// 播放串流時讓 Music 的聲音留在所選的 DAC，停下來就把系統輸出還給使用者
    private func updateStreamOutput() {
        guard AppRuntime.current.isLive else { return }
        let bridge = rateMatcher?.bridgePhase ?? .off
        let situation = StreamRelease.Situation(player: streamPlayer, isMusicPlaying: rateMatcher?.isMusicPlaying == true, bridge: bridge,
                                                isOutputTaken: routing.isBridgeLeft,
                                                isMusicOpen: bridge != .running || MusicProcess.current != nil)
        if streamRelease.update(situation, at: ProcessInfo.processInfo.systemUptime) { rateMatcher?.stopBridge() }
        routing.update()
        refreshStrayDevice()
    }

    /// 播放列與訊號路徑顯示的裝置：聲音真正從哪裡出來就顯示哪裡
    var playingDeviceName: String { strayDeviceName ?? outputDeviceName }

    private func refreshStrayDevice() {
        guard AppRuntime.current.isLive else { return }
        let actual = routing.actualUID(bridgedTo: streamBridge.activeDeviceUID)
        let isStray = streamPlayback == .playing && rateMatcher?.isMusicPlaying == true && rateMatcher?.bridgePhase != .changing
            && actual != nil && actual != routing.currentUID
        strayingSince = isStray ? strayingSince ?? Date() : nil
        let isLasting = routing.hasYielded || strayingSince.map { Date().timeIntervalSince($0) >= Self.strayTolerance } ?? false
        let uid = isStray && isLasting ? actual : nil
        guard uid != strayUID else { return }
        strayUID = uid
        strayDeviceName = uid.map { OutputDeviceInfo.name(uid: $0) ?? String(localized: "未知裝置") }
        refreshStreamPath()
    }

    func refreshDeviceVolume() {
        let volume = routing.currentUID.flatMap(ExclusiveOutput.volume(deviceUID:))
        if volume != deviceVolume { deviceVolume = volume }
    }

    func refreshStreamPath() {
        guard AppRuntime.current.isLive, let uid = strayUID ?? routing.currentUID else { return }
        var path = streamPath
        path.missedDevice = strayUID == nil ? nil : outputDeviceName
        path.format = streamFormat
        path.device = StreamPathProbe.device(uid: uid)
        path.soundCheck = StreamPathProbe.musicPreference("optimizeSongVolume") ?? soundCheckSignal
        path.transitions = StreamPathProbe.musicPreference("TransitionsEnabled")
        streamPath = path
        musicTransport?.readProcessing { [weak self] music in
            guard let self else { return }
            streamPath.music = music
            streamLoudness.musicVolume(music)
            hearingChanged(hearing)
        }
    }

    func hearingChanged(_ hearing: StreamHearing) {
        self.hearing = hearing
        let isBridging = bridgeStatus != nil
        let reason = StreamSilence.reason(hearing: hearing, music: streamPath.music, isBridging: isBridging)
        if reason != streamSilence { streamSilence = reason }
        // 輔助程序量幾秒就停，watchStream 每兩秒會再走到這裡
        if isBridging, hearing.isSilent, settings.showsLevels { streamBridge.measureLevels() }
    }

    var streamRows: [StreamCheckRow] {
        streamPath.pathRows(deviceName: playingDeviceName)
    }

    var streamVerdict: StreamVerdict {
        streamPath.verdict(deviceName: playingDeviceName, sampling: streamSampling)
    }

    #if DEBUG
    /// 預覽用：不連到 Music 也能看串流檢查的版面
    func injectPreviewStreamCheck(hasProblem: Bool) {
        streamFormat = StreamFormat(sampleRate: 96000, bitDepth: 24)
        streamPath.format = streamFormat
        streamPath.device = StreamDeviceState(sampleRate: 96000, bitDepth: 24, isInteger: true, isPhysical: true, transport: "USB", volume: 1)
        streamPath.music = MusicProcessing(volume: hasProblem ? 80 : 100, isEQEnabled: hasProblem)
        streamPath.soundCheck = hasProblem
        streamPath.transitions = false
        streamPath.soundEnhancer = false
        streamPath.switchTime = 0.42
        var report = StreamSampleReport()
        report.checkedSeconds = 63
        report.changedSeconds = hasProblem ? 63 : 0
        report.reference = hasProblem ? .different : .matching(seconds: 62, exactShare: 0.986)
        report.replay = hasProblem ? .firstPlay : .same
        report.startedLossy = hasProblem
        report.previousMissingTail = hasProblem ? 0.12 : nil
        streamSampling = .running(report)
    }
    #endif

    #if DEBUG
    private var simulation: Timer?

    /// 量效能用：照正式串流時的節奏回報橋接、訊號路徑、樣本檢查與播放位置。不碰 Music，也不碰音訊裝置
    func simulateStreaming() {
        injectPreviewStreamCheck(hasProblem: false)
        var tick = 0
        simulation = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            tick += 1
            bridgeReported(StreamBridgeStatus(sampleRate: 96000, sourceBits: 24, phaseError: Double(tick % 7) * 0.01))
            guard player.status == .playing else { return }
            player.clock.report(min(player.clock.elapsed + 0.5, player.clock.duration))
            if tick % 2 == 0 {
                var report = StreamSampleReport()
                report.checkedSeconds = tick / 2
                streamSampling = .running(report)
            }
            if tick % 4 == 0 {
                let path = streamPath
                streamPath = path
                streamPath.music = MusicProcessing(volume: 100, isEQEnabled: false)
            }
        }
    }
    #endif

    /// 串流時持續檢查，有問題不必打開訊號路徑也看得到
    private func watchStream() {
        // 開始播的當下 DAC 還在獨佔、或 App 打開時 Music 已經在播，都會錯過開始聽的時機
        if player.activeRoute == .appleMusic, player.status == .playing, !sampleMonitor.isListening,
           settings.verifiesStreamSamples || settings.showsLevels {
            updateSampling(isMusicPlaying: true)
        }
        guard player.activeRoute == .appleMusic, rateMatcher?.isMusicPlaying == true else {
            warningFilter = StreamWarningFilter()
            if streamWarning != nil { streamWarning = nil }
            return
        }
        refreshStreamPath()
        warningFilter.update(streamPath.firstProblem(deviceName: playingDeviceName, sampling: streamSampling))
        if streamWarning != warningFilter.warning { streamWarning = warningFilter.warning }
    }

    /// 只處理 App 自己排的串流；Music 裡直接點的歌不去動它
    private func replayLossyStart() {
        guard player.activeRoute == .appleMusic, !player.isFollowingMusic,
              player.clock.elapsed < LossyStartTracker.replayLimit else { return }
        musicTransport?.seek(to: 0)
        sampleMonitor.lossyStartReplayed()
    }

    private func apply(_ signal: MusicLogSignal) {
        switch signal {
        case .soundCheck(let isOn): soundCheckSignal = isOn
        case .soundEnhancer(let isOn): streamPath.soundEnhancer = isOn
        case .overload: streamPath.overloads += 1
        }
    }

    private func updateSampling(isMusicPlaying: Bool) {
        let verifies = settings.verifiesStreamSamples
        // 驗證關閉但 VU 錶或波形開著時，tap 只用來量音量
        guard verifies || settings.showsLevels else { return sampleMonitor.stop() }
        guard isMusicPlaying else { return sampleMonitor.stopSoon() }
        // 橋接時 Music 輸出到 Bridge，要在那裡聽
        let device = StreamBridgeClient.isActive ? StreamBridgeConstants.bridgeUID : routing.currentUID
        guard !BitPerfectClient.isExclusive, let uid = device else { return }
        sampleMonitor.start(deviceUID: uid, verifies: verifies)
        guard verifies else { return }
        sampleMonitor.beginTrack(id: streamTrackID)
        configureSampling(for: rateMatcher?.currentTrackFormat)
    }

    /// 只有取樣率和位深都相同的本地檔才值得比對
    private func configureSampling(for format: StreamFormat?) {
        guard let format, settings.verifiesStreamSamples else { return }
        var reference = StreamReferenceState.none
        var makeSource: (() -> StreamReferenceSource?)?
        if let track = streamTrackID.flatMap({ matches[$0]?.track }) {
            if track.sampleRate == format.sampleRate, track.bitsPerSample == format.bitDepth {
                let url = URL(fileURLWithPath: track.path)
                reference = .searching
                makeSource = { try? PCMFileReader(url: url) }
            }
            else {
                reference = .otherVersion
            }
        }
        sampleMonitor.setFormat(format, reference: reference, makeSource: makeSource)
    }

    /// 「固定 100%」要連串流一起算：只固定獨佔的話，串流跟著系統音量，
    /// DAC 的音量曲線很陡，滑桿 61% 就可能是 -28 dB，切到串流會小很多
    private func updateStreamVolume() {
        let uid = routing.currentUID
        let isStreaming = rateMatcher?.isMusicPlaying == true || (player.activeRoute == .appleMusic && player.status != .paused)
        let isWanted = uid.map { settings.outputOptions(for: $0).forcesMaxVolume } == true
        volumeHold.update(deviceUID: isStreaming && isWanted && !BitPerfectClient.isExclusive ? uid : nil)
        refreshDeviceVolume()
    }

    private func rebuild(_ tracks: [LibraryTrack], addedAt: [String: Double], playlists: [MusicPlaylist],
                         musicLibrary: [MusicPlaylistEntry], decisions: MatchDecisions, merges: AlbumMerges) {
        matchToken += 1
        let token = matchToken
        isMatching = true
        matchQueue.async { [weak self, suggestionCache] in
            var seen = Set<String>()
            let entries = (musicLibrary + playlists.flatMap(\.entries)).filter { seen.insert($0.trackID).inserted }
            let resolution = MatchResolver.resolve(tracks: tracks, entries: entries, decisions: decisions)
            let coverage = PlaylistCoverage.library(musicLibrary, playlists: playlists) { resolution.matches[$0] != nil }
            var index = LibraryIndex.build(tracks: tracks, addedAt: addedAt, apple: resolution.apple, decisions: decisions, merges: merges)
            let musicAlbums = MusicRecents.allAlbums(from: musicLibrary)
            index.recentMusic = Array(musicAlbums.prefix(MusicRecents.albumLimit))
            index.musicAlbumsByTrack = MusicRecents.albumsByTrack(musicAlbums)
            let mergeLookup = merges.lookup
            let owners = AlbumCompletion.owners(albums: musicAlbums, localAlbums: index.albums, matches: resolution.matches, apple: resolution.apple)
            index.completedAlbums = AlbumCompletion.songs(albums: musicAlbums, localAlbums: index.albums, matches: resolution.matches,
                                                          apple: resolution.apple, merged: { mergeLookup.merge(for: $0.id) != nil }, owners: owners)
            index.queueAlbums = QueueAlbums(localAlbums: index.albums, entries: entries, musicAlbums: musicAlbums, owners: owners,
                                            completed: index.completedAlbums)
            let tracksByPath = Dictionary(tracks.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            let aliases = ArtistAliases.learn(from: resolution.apple.compactMap { path, entry in tracksByPath[path].map { (entry, $0) } })
            let streamIndex = StreamIndex.build(playlists: playlists, localArtists: index.artists, musicAlbums: musicAlbums, aliases: aliases)
            suggestionCache.update(entries: entries, tracks: tracks, aliases: resolution.aliases)
            let suggester = suggestionCache.suggester
            let entriesByID = Dictionary(entries.map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })
            let favoriteTrackIDs = Set(entries.filter { $0.isFavorite == true }.map(\.trackID))
            let scores = suggestionCache.scores(for: index.unmatchedTracks)
            let duplicates = MatchResolver.duplicates(in: index.unmatchedTracks, scores: scores, suggester: suggester,
                                                      matches: resolution.matches)
            // 沒有任何候選的歸到「僅本地」，未匹配頁只留下需要校閱的
            let localOnly = MatchResolver.localOnly(in: index.unmatchedTracks + index.localOnlyTracks, scores: scores,
                                                    duplicates: duplicates, decisions: decisions,
                                                    hasMusicLibrary: !entries.isEmpty)
            let localOnlyPaths = Set(localOnly.map(\.path))
            if !localOnlyPaths.isEmpty {
                index.unmatchedTracks = index.unmatchedTracks.filter { !localOnlyPaths.contains($0.path) }
                index.unmatchedAlbums = LibraryBrowser.albums(from: index.unmatchedTracks, addedAt: addedAt,
                                                              apple: resolution.apple, grouping: index.grouping)
            }
            let localOnlyAlbums = LibraryBrowser.albums(from: localOnly, addedAt: addedAt, apple: resolution.apple, grouping: index.grouping)
            DispatchQueue.main.async {
                guard let self, self.matchToken == token else { return }
                self.artistAliases = resolution.aliases
                self.matches = resolution.matches
                self.entriesByID = entriesByID
                self.favoritePaths = resolution.favorites
                self.favoriteTrackIDs = favoriteTrackIDs
                self.appleEntries = resolution.apple
                self.libraryCoverage = coverage
                self.index = index
                self.streamIndex = streamIndex
                self.suggester = suggester
                self.reviewScores = scores
                self.duplicates = duplicates
                self.localOnlyTracks = localOnly
                self.localOnlyAlbums = localOnlyAlbums
                self.isMatching = false
                self.player.refreshSources()
                if !self.library.isScanning { self.albumMerges.learnContents(from: index.albumsByID, history: self.organizer.history) }
            }
        }
    }
}

/// Music 的音量；本地獨佔不經過軟體音量
final class MusicVolume: ObservableObject {
    @Published var value: Double = 100

    fileprivate weak var transport: AppleMusicTransport?

    func refresh() {
        transport?.readVolume { [weak self] volume in
            if let volume { self?.value = Double(volume) }
        }
    }

    func set(_ volume: Double) {
        value = volume
        transport?.setVolume(Int(volume))
    }
}

// MARK: - Inert transports

/// 不是正式執行時使用，保證測試與截圖不會影響 Music 和 DAC
final class InertLocalTransport: LocalTransport {
    var onTrackStarted: ((Int, AudioSourceFormat, OutputPath) -> Void)?
    var onPosition: ((Int, Int64) -> Void)?
    var onVerified: ((Int, TrackResult) -> Void)?
    var onFinished: ((Int) -> Void)?
    var onInterrupted: ((String) -> Void)?

    func play(tracks: [LibraryTrack], deviceUID: String, completion: @escaping (Error?) -> Void) {
        completion(nil)
        if let first = tracks.first { onTrackStarted?(0, first.format, .directInteger) }
    }
    func setPaused(_ paused: Bool) {}
    func seek(toFrame frame: Int64) {}
    func skip(toIndex index: Int) {}
    func replaceUpcoming(after index: Int, with tracks: [LibraryTrack]) {}
    func stop(completion: @escaping () -> Void) { completion() }
    func stopAndWait() {}
}

final class InertStreamTransport: StreamTransport {
    var onEvent: ((StreamEvent) -> Void)?
    var onProgress: ((TimeInterval, String?) -> Void)?
    var isStopped: Bool { false }
    /// Debug 預覽用：當作 Music 正在播的歌
    static var previewTrack: MusicCurrentTrack?

    func play(_ reference: StreamReference, completion: @escaping (Error?) -> Void) { completion(nil) }
    func resume() {}
    func cancelPendingPlay() {}
    func pauseIfPlaying(completion: @escaping () -> Void) { completion() }
    func seek(to seconds: TimeInterval) {}
    func setPositionPolling(_ enabled: Bool) {}
    func readCurrentTrack(completion: @escaping (MusicCurrentTrack?) -> Void) { completion(Self.previewTrack) }
    func skipToNextTrack() {}
    func skipToPreviousTrack() {}
}

/// Debug 預覽用：LC_PREVIEW_QUERY 可以預先填入頁內搜尋框。正式版永遠是空的
enum PreviewQuery {
    static var initial: String {
        #if DEBUG
        return ProcessInfo.processInfo.environment["LC_PREVIEW_QUERY"] ?? ""
        #else
        return ""
        #endif
    }
}
