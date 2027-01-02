//
//  PlaybackCoordinator.swift
//  LosslessCompanion
//
//  佇列由這裡掌控，Music 一次只播一首。腳本播放的歌曲不帶歌單順序，放著不管就會進入自動播放，
//  所以在串流快結束時主動換到下一首；佇列播完後依設定跟著顯示自動播放的歌，或是暫停 Music。連續的本地歌曲交給同一段引擎播放才能無縫接續；
//  切換來源時先讓目前的一方完全放開 DAC，另一方才開始。所有狀態都只在主執行緒存取。
//

import Combine
import Foundation

final class PlaybackCoordinator: ObservableObject {
    enum Status: Equatable {
        case idle, preparing, playing, paused
    }

    @Published private(set) var status = Status.idle { didSet { clock.isRunning = status == .playing } }
    @Published private(set) var queue = [QueueItem]()
    @Published private(set) var currentIndex: Int?
    @Published private(set) var sourceFormat: AudioSourceFormat?
    @Published private(set) var outputPath: OutputPath?
    @Published private(set) var lastVerification: TrackVerification?
    @Published private(set) var message: String?
    /// 本地播放因為沒有資料夾讀取權限而失敗（照常改用串流，另外通知 App 顯示提示）
    var onFolderAccessDenied: (() -> Void)?
    /// Music 回報的位置與歌曲，照單全收（串流響度用）。通知沒有位置，是 nil
    var onStreamReport: ((_ position: TimeInterval?, _ trackID: String?) -> Void)?
    @Published var repeatMode = RepeatMode.off {
        // 引擎可能已經排好接下來的歌，換模式要重新排
        didSet { if repeatMode != oldValue { updateUpcoming() } }
    }
    /// 一首歌屬於哪一張專輯，重複專輯時用。可能不只一張，認不出來時是空的
    var albumIDs: (QueueItem) -> [String] = { $0.album.isEmpty ? [] : [$0.album + "\n" + $0.artist] }

    let clock: PlaybackClock

    /// Music 的輸出是否沒有在跑，用來分辨它是卡住跳歌，還是使用者自己換歌
    var isMusicOutputStuck: () -> Bool = { false }
    /// Music 還沒開始播就跳走而且輸出沒在跑；由 App 重開它，見 musicWillRestart
    var onMusicStuck: (() -> Void)?
    /// 本地歌曲聽夠久了，算一次播放
    var onLocalPlayCounted: ((LibraryTrack) -> Void)?
    /// 佇列最後一首串流播完後，Music 接上的自動播放要跟著顯示（true），還是暫停 Music（false）
    var followsAutoplay: () -> Bool = { false }
    /// 使用者直接在 Music 播的歌，要不要跟著顯示。只影響這裡的畫面，不影響 Music 與聲音
    var followsMusic: () -> Bool = { false }
    /// 跟上了一首 Music 自己播的歌。它是 Music 先開始播的，規格可能在這之前就到了
    var onAutoplayFollowed: (() -> Void)?
    /// 這首歌照目前的配對該怎麼播。加入佇列之後才配對的歌，輪到時要用新的檔案
    var currentSource: (QueueItem) -> QueueItem = { $0 }

    var currentItem: QueueItem? {
        currentIndex.flatMap { queue.indices.contains($0) ? queue[$0] : nil }
    }

    /// 正在顯示使用者直接在 Music 播的歌
    var isFollowingMusic: Bool { currentItem?.isFollowed == true }

    var activeRoute: PlaybackRoute? {
        status == .idle ? nil : currentItem?.route
    }

    private let local: LocalTransport
    private let stream: StreamTransport
    private let deviceUID: () -> String?
    private let now: () -> Date
    private let schedule: (TimeInterval, DispatchWorkItem) -> Void

    /// 每次換歌或停止都會遞增，較慢回來的回呼據此判斷自己是否已過期
    private var generation = 0
    /// 引擎手上的每一首在佇列的位置，空的代表沒有交給引擎。重複專輯時同一首會出現好幾次。
    /// nil 是佇列已經改變、對不上的歌，要跳過去時由 start 重新開始
    private var engineTracks = [Int?]()
    /// 引擎正在播 engineTracks 的哪一首
    private var enginePosition = 0
    private var engineActive = false
    private var musicActive = false
    private var ignoreMusicUntil = Date.distantPast
    private var streamFailures = 0
    private var endTimer: DispatchWorkItem?
    private var startCheck: DispatchWorkItem?
    private var followCheck: DispatchWorkItem?
    private var stopCheck: DispatchWorkItem?
    private var playAttempts = 0
    /// Music 確實開始播這首之前，它的停止與暫停通知都只是啟動過程
    private var musicConfirmed = false
    private var streamStartedAt = Date.distantPast
    /// Music 最後回報的歌，不管有沒有採用
    private var reportedTrackID: String?
    /// 最後一次請 Music 播的歌
    private var requestedTrackID: String?
    /// Music 換到這首之前還可能回報的歌：它原本停著的那首、被更新的指令取代的那幾首，
    /// 和指令剛送出時搶先接上的自動播放。見 isOutgoing
    private var outgoingTrackIDs = Set<String>()
    private var outgoingPosition: TimeInterval?
    /// 舊歌還在往前播，代表播放指令沒有生效，不是還在載入
    private var isOutgoingAdvancing = false
    private var isRestartingMusic = false
    /// 剛重開的 Music 還在載入，回報的是上次的歌，輸出也還沒啟動，這段時間不能再判定卡住
    private var musicColdStartUntil = Date.distantPast
    /// 重開後要接回的位置；等 Music 確實開始播才跳過去，冷啟動時太早送會被蓋掉
    private var resumePosition: TimeInterval?
    /// 實際聽過的時間，拖動進度條跳過的部分不算
    private var listenedTime: TimeInterval = 0
    private var lastPosition: TimeInterval?
    private var hasCountedPlay = false
    /// 請 Music 重播它手上的同一首：真的從頭開始之前，回報的還是上一輪的位置
    private var isReplaying = false
    /// Music 最後一次說的是這首暫停了。剛操作過的那兩秒分不出是誰按的，通知會略過，要看位置有沒有停住
    private var isReportedPaused = false
    /// Music 的位置從什麼時候開始停著不動
    private var stalledAt: (position: TimeInterval, since: Date)?
    /// 換歌時舊的那首原本會在什麼時候播完。Music 換得慢時它可能先播完，接上一首自動播放的
    private var outgoingEnd: Date?
    /// 已經在等 Music 換到請它播的歌（記的是 generation）
    private var foreignCheckToken: Int?
    /// 已經請引擎播新的一段，它還沒開始（記的是 generation）。這時的播完與中斷是上一段的
    private var loadingRun: Int?
    /// 暫停時 Music 還沒開始播（歌在載入，或剛按了繼續），沒有東西可以停。它在這之前開始播的話要再停一次
    private var pausesStartUntil = Date.distantPast
    /// 每按一次暫停或繼續就加一
    private var pauseRequest = 0
    /// 換取樣率時橋接暫停了 Music：這段時間它的暫停與播放通知都是我們自己造成的
    private var isHoldingMusic = false
    private var holdWasOurs = false
    /// 在這裡按了暫停，不是跟著 Music 變成暫停的
    private var isPausedHere = false
    /// Music 確定停止了。位置留在這一首，按播放要請它從頭載入，不能只叫它接回
    private var isHalted = false

    /// 按停止之後 Music 停下來的過程。暫停時它會先回報一次播放、再回報暫停，第一個不是使用者按的
    private enum Ending { case none, waiting, settled }
    private var ending = Ending.none
    private var endingUntil = Date.distantPast
    private var isMusicReportedPlaying = false
    /// 停止時歌還在載入，當下的暫停沒有作用，它開始播時要再暫停一次
    private var pausesLateStart = false

    /// 佇列剛播完的這幾秒內，Music 開始播別首就是它接上的自動播放
    private struct AutoplayWatch {
        let finishedTrackID: String?
        /// 播完的佇列；跟著顯示時接回去，上一首才回得去
        let queue: [QueueItem]
        let until: Date
    }
    private var autoplayWatch: AutoplayWatch?
    /// 正在讀自動播放的歌，值是當時的 generation；讀回來之前不重複讀
    private var autoplayReadToken: Int?
    /// 正在讀的是使用者直接在 Music 播的歌，不是自動播放
    private var followReadToken: Int?
    /// 在自動播放的歌上按了下一首，Music 換的歌要接著顯示
    private var skipsAutoplay = false

    /// 超過這個時間按「上一首」會回到歌曲開頭
    private static let restartThreshold: TimeInterval = 3
    /// 我們自己操作 Music 後，它的通知會連發幾次，這段時間不當成使用者的動作
    private static let musicSettleTime: TimeInterval = 2
    /// 離結尾這麼近時，Music 自己換歌或停止都算播完；位置每秒更新一次，不會剛好等於長度
    private static let endMargin: TimeInterval = 4
    /// 剩下這麼多時間才開始排定換歌，每次回報位置都會重排
    private static let endTimerWindow: TimeInterval = 3
    /// Music 收到播放指令約 0.3 秒才放掉目前的歌，提早送出才不會聽到自動播放的歌
    private static let playLead: TimeInterval = 0.45
    /// 暫停比換歌快
    private static let pauseLead: TimeInterval = 0.25
    /// 串流可能要緩衝幾秒才開始，自動播放接上的歌在這段時間內出現
    private static let autoplayWatchTime: TimeInterval = 8
    /// 按停止後最多這麼久，Music 的動靜還算是停下來的過程
    private static let endingTime: TimeInterval = 6
    /// 位置超過這裡才算 Music 真的開始播放
    private static let confirmedPosition: TimeInterval = 1
    /// Music 剛啟動時要載入資料庫，這段時間內的停止通知不算數
    private static let musicStartGrace: TimeInterval = 10
    /// Music 冷啟動時會恢復上次的停止狀態，蓋掉剛收到的播放指令，要隔一段時間檢查並重送
    private static let startCheckDelay: TimeInterval = 4
    /// 按了暫停之後，這段時間內才開始播的都算是之前請它播的。更晚就照 Music 的狀態顯示
    private static let lateStartTime: TimeInterval = 15
    private static let maxPauseChecks = 5
    private static let maxPlayAttempts = 4
    /// 連續這麼多首都無法串流就停下來，不要把整個歌單快速跑完
    private static let maxStreamFailures = 3
    /// 聽完一半或四分鐘算一次播放，和 Last.fm 的算法相同
    private static let playCountFraction = 0.5
    /// 重複很短的專輯時，至少先排這麼多首，引擎解碼到結尾之前才來得及補上
    private static let minimumLap = 3
    private static let playCountLimit: TimeInterval = 240
    /// 位置回報的間隔遠小於這個值，跳得比這遠就是拖動進度條
    private static let maxPositionStep: TimeInterval = 3

    init(local: LocalTransport, stream: StreamTransport, deviceUID: @escaping () -> String?, now: @escaping () -> Date = Date.init, clock: PlaybackClock? = nil,
         schedule: @escaping (TimeInterval, DispatchWorkItem) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }) {
        self.local = local
        self.stream = stream
        self.deviceUID = deviceUID
        self.now = now
        self.clock = clock ?? PlaybackClock(now: now)
        self.schedule = schedule
        connectTransports()
    }

    // MARK: - Commands

    func play(items: [QueueItem], startIndex: Int) {
        guard items.indices.contains(startIndex) else { return }
        queue = items
        engineTracks = []
        streamFailures = 0
        start(at: startIndex)
    }

    /// 排在目前這首之後，閒置時直接開始播放
    func playNext(_ items: [QueueItem]) {
        guard !items.isEmpty else { return }
        if let currentIndex, status != .idle {
            queue.insert(contentsOf: items, at: currentIndex + 1)
            syncLocalRun()
        }
        else {
            play(items: items, startIndex: 0)
        }
    }

    /// 加到佇列最後面，閒置時直接開始播放
    func enqueue(_ items: [QueueItem]) {
        guard !items.isEmpty else { return }
        if status == .idle {
            play(items: items, startIndex: 0)
        }
        else {
            queue.append(contentsOf: items)
            syncLocalRun()
        }
    }

    /// 清掉還沒播的歌，正在播的不中斷，已播放的留著；沒有在播時整份清空
    func clearUpcoming() {
        guard let currentIndex, status != .idle else {
            queue = []
            return
        }
        queue.removeSubrange((currentIndex + 1)...)
        syncLocalRun()
    }

    /// 移除已播放或還沒播的歌；正在播的不能從這裡移除，要換歌用下一首
    func remove(at index: Int) {
        guard queue.indices.contains(index), index != currentIndex else { return }
        queue.remove(at: index)
        guard let currentIndex else { return }
        if index > currentIndex {
            syncLocalRun()
        }
        else {
            self.currentIndex = currentIndex - 1
            shiftEngineTracks(afterRemoving: index)
            updateUpcoming()
        }
    }

    /// 只調整接下來的順序，正在播的和已播放的不動
    func moveUpcoming(from source: Int, to destination: Int) {
        let upcoming = QueueSections(count: queue.count, currentIndex: currentIndex).upcoming
        guard source != destination, upcoming.contains(source), upcoming.contains(destination) else { return }
        queue.insert(queue.remove(at: source), at: destination)
        syncLocalRun()
    }

    /// 配對改變後，其他歌改用新的來源。正在播的不中斷，下次播到才換
    func refreshSources() {
        let updated = queue.enumerated().map { $0.offset == currentIndex ? $0.element : currentSource($0.element) }
        let changed = queue.indices.filter { queue[$0] != updated[$0] }
        guard let last = changed.last else { return }
        queue = updated
        guard let currentIndex else { return }
        // 引擎手上還是舊的檔案，已播放的那幾首不能再跳回去，跳的時候才會重新開始
        let isNextLapStale = engineTracks.dropFirst(enginePosition + 1).contains { $0.map(changed.contains) ?? false }
        if let stale = engineTracks.prefix(enginePosition).lastIndex(where: { $0.map(changed.contains) ?? false }) { forgetTracks(through: stale) }
        if last > currentIndex || isNextLapStale { syncLocalRun() }
    }

    func togglePause() {
        switch status {
        case .playing: setPaused(true)
        case .paused: setPaused(false)
        default: break
        }
    }

    func next() {
        guard let currentIndex else { return }
        if let next = nextInAlbum(after: currentIndex) {
            jump(to: next)
        }
        else if currentIndex + 1 < queue.count {
            jump(to: currentIndex + 1)
        }
        else if isFollowingMusic {
            stream.skipToNextTrack()
        }
        else if repeatMode == .all, !queue.isEmpty {
            jump(to: 0)
        }
        else if currentItem?.isAutoplay == true, musicActive, status == .playing {
            // 自動播放沒有佇列可以跳，請 Music 自己換歌，換到的歌接著顯示
            skipsAutoplay = true
            cancelTimers()
            stream.skipToNextTrack()
        }
    }

    func previous() {
        guard let currentIndex else { return }
        if isFollowingMusic, clock.elapsed <= Self.restartThreshold {
            stream.skipToPreviousTrack()
        }
        else if clock.elapsed > Self.restartThreshold || currentIndex == 0 {
            seek(to: 0)
        }
        else {
            jump(to: currentIndex - 1)
        }
    }

    func jump(to index: Int) {
        guard queue.indices.contains(index) else { return }
        if engineActive, let position = enginePosition(of: index), currentSource(queue[index]) == queue[index] {
            generation &+= 1
            enginePosition = position
            select(index)
            status = .playing
            local.setPaused(false)
            local.skip(toIndex: position)
            updateUpcoming()
            return
        }
        start(at: index)
    }

    func seek(to seconds: TimeInterval) {
        guard let item = currentItem, status == .playing || status == .paused else { return }
        // 長度不明時沒有終點可以擋，不能當成 0 而跳回開頭
        let target = max(0, clock.duration > 0 ? min(seconds, clock.duration) : seconds)
        clock.elapsed = target
        // Music 沒有歌可以跳，按播放時才從這裡開始
        if isHalted { return }
        // 正要接回原本的位置時又拖到別處：改成接到新的位置，否則 Music 一開始播就會跳回舊的。
        // 歌還在載入時也一樣要等它開始，現在跳的會是上一首
        if item.route == .appleMusic, resumePosition != nil || !isMusicLoaded {
            let isWaiting = resumePosition != nil || isReplaying || reportedTrackID.map(isOutgoing) == true
            resumePosition = target
            if isWaiting { return }
        }
        cancelTimers()
        isReplaying = false
        switch item.route {
        case .local:
            guard let format = sourceFormat else { return }
            local.seek(toFrame: min(Int64(target * format.sampleRate), max(0, format.frameCount - 1)))
        case .appleMusic:
            stream.seek(to: target)
        }
    }

    /// Music 要重開了。佇列在這裡，不會跟著消失，重開後由 musicDidRestart 從同一首接回去。
    /// 回傳 false 代表目前不是由這裡在播串流，沒有東西要接回
    func musicWillRestart() -> Bool {
        guard musicActive, status != .idle, currentItem?.route == .appleMusic else { return false }
        // Music 自己的播放順序不在這裡，重開之後接不回去
        if isFollowingMusic {
            release(message: nil)
            return false
        }
        generation &+= 1
        cancelTimers()
        musicActive = false
        isRestartingMusic = true
        resumePosition = clock.elapsed >= Self.confirmedPosition ? clock.elapsed : nil
        stream.setPositionPolling(false)
        status = .preparing
        message = String(localized: "Apple Music 的輸出卡住了，正在重新開啟")
        return true
    }

    func musicDidRestart() {
        guard isRestartingMusic, let currentIndex else { return }
        musicColdStartUntil = now().addingTimeInterval(Self.musicStartGrace)
        start(at: currentIndex, from: resumePosition)
    }

    /// 重開也沒有用。佇列留在這一首，Music 恢復之後按播放就接回去
    func musicStayedStuck() {
        guard status != .idle else { return stop() }
        // 本地的歌不受影響，已經停下來的也不用再停一次
        guard currentItem?.route == .appleMusic, !isHalted else { return }
        ignoreMusicUntil = now().addingTimeInterval(Self.musicSettleTime)
        stream.pauseIfPlaying {}
        halt(message: String(localized: "Apple Music 的輸出卡住了，重新開啟它之後按播放繼續"))
    }

    /// 使用者直接在 Music 播放、或佇列已經停下來時不自動接回，只告訴他已經重開
    func noteMusicRestarted() {
        musicColdStartUntil = now().addingTimeInterval(Self.musicStartGrace)
        if status == .idle || isHalted { message = String(localized: "Apple Music 的輸出卡住了，已重新開啟，請再播放一次") }
    }

    /// 橋接換取樣率期間 Music 被暫停（見 StreamRateMatcher）。暫停通知不能當成使用者的操作
    func setRateSwitchHold(_ active: Bool) {
        isHoldingMusic = active
        if active {
            // 使用者在 Music 播的歌（包括剛換過去、還在讀是哪一首）和沒有在跟隨時一樣，一律接回
            holdWasOurs = musicActive && !isFollowingMusic && followReadToken != generation
        }
        else {
            ignoreMusicUntil = now().addingTimeInterval(Self.musicSettleTime)
        }
    }

    /// 暫停期間使用者按了暫停或停止，就不能擅自接回；Music 不是由這裡在播時照常接回
    var canResumeAfterRateSwitch: Bool {
        // 不跟隨自動播放時，佇列播完後才開始的歌不能被接回去播
        if isBlockingAutoplay || isEndingStream { return false }
        guard holdWasOurs else { return !(isFollowingMusic && status == .paused && isPausedHere) }
        return musicActive && status != .paused && status != .idle
    }

    /// 剛在這裡按了停止，Music 還沒自己再播別的
    var isEndingStream: Bool { ending != .none && now() < endingUntil }

    func stop() {
        generation &+= 1
        cancelTimers()
        ignoreMusicUntil = now().addingTimeInterval(Self.musicSettleTime)
        stream.cancelPendingPlay()
        if musicActive {
            ending = isMusicReportedPlaying ? .waiting : .settled
            endingUntil = now().addingTimeInterval(Self.endingTime)
            pausesLateStart = (!musicConfirmed || clock.isWaitingToResume) && !isHalted && status != .paused
        }
        if engineActive {
            engineActive = false
            local.stop {}
        }
        if musicActive {
            musicActive = false
            stream.setPositionPolling(false)
            stream.pauseIfPlaying {}
        }
        reset(message: nil)
    }

    /// App 剛開啟或剛打開設定時，Music 可能已經在播
    func followMusicIfPlaying() {
        guard status == .idle else { return }
        followMusic(after: .stopped)
    }

    /// 關掉設定：只收起顯示，Music 照樣播
    func stopFollowingMusic() {
        if isFollowingMusic { release(message: status == .playing ? Self.otherSongMessage : nil) }
    }

    /// App 結束時呼叫，DAC 要先還原
    func stopForTermination() {
        generation &+= 1
        cancelTimers()
        guard engineActive else { return }
        engineActive = false
        local.stopAndWait()
    }

    // MARK: - Starting tracks

    /// position：Music 確實開始播之後才跳到這裡。只有串流用得到
    private func start(at index: Int, from position: TimeInterval? = nil) {
        ending = .none
        let index = dropAutoplayItems(keeping: index)
        let source = currentSource(queue[index])
        if source != queue[index] { queue[index] = source }
        generation &+= 1
        cancelTimers()
        autoplayWatch = nil
        skipsAutoplay = false
        isRestartingMusic = false
        resumePosition = position
        // 還沒換過去又換一次時，Music 播的仍是更早的那首
        if !musicActive { outgoingEnd = nil }
        else if musicConfirmed {
            outgoingEnd = status == .playing && clock.duration > 0 ? now().addingTimeInterval(clock.duration - clock.current) : nil
        }
        let token = generation
        select(index)
        outputPath = nil
        status = .preparing

        let item = queue[index]
        switch item.route {
        case .local: beginLocal(at: index, token: token)
        case .appleMusic: beginStream(item, token: token)
        }
    }

    private func select(_ index: Int) {
        currentIndex = index
        clock.elapsed = 0
        clock.duration = queue[index].duration
        sourceFormat = queue[index].route == .local ? queue[index].local?.format : nil
        message = nil
        isPausedHere = false
        isHalted = false
        listenedTime = 0
        lastPosition = nil
        hasCountedPlay = false
    }

    /// 聽了多久算播過一次：一半，最多 playCountLimit
    private static func playCountTime(for duration: TimeInterval) -> TimeInterval {
        duration > 0 ? min(duration * playCountFraction, playCountLimit) : playCountLimit
    }

    private func notePosition(_ position: TimeInterval, of item: QueueItem) {
        if let last = lastPosition, position > last, position - last <= Self.maxPositionStep {
            listenedTime += position - last
        }
        lastPosition = position
        guard !hasCountedPlay, let track = item.local,
              listenedTime >= Self.playCountTime(for: clock.duration) else { return }
        hasCountedPlay = true
        onLocalPlayCounted?(track)
    }

    private func beginLocal(at index: Int, token: Int) {
        guard let uid = deviceUID() else {
            reset(message: BitPerfectError.deviceNotFound.errorDescription)
            return
        }
        let run = [index] + upcomingRun(after: index)
        guard run.allSatisfy({ queue[$0].local != nil }) else {
            reset(message: String(localized: "找不到本地檔案"))
            return
        }
        ignoreMusicUntil = now().addingTimeInterval(Self.musicSettleTime)
        musicActive = false
        stream.cancelPendingPlay()
        stream.setPositionPolling(false)
        engineTracks = run
        enginePosition = 0
        loadingRun = token

        stream.pauseIfPlaying { [weak self] in
            guard let self, self.generation == token, !self.engineTracks.isEmpty else { return }
            self.engineActive = true
            // 等 Music 放手的這段時間，佇列可能已經改變
            self.local.play(tracks: self.engineTracks.compactMap { $0.flatMap { self.queue[$0].local } }, deviceUID: uid) { [weak self] error in
                if self?.loadingRun == token { self?.loadingRun = nil }
                guard let self, self.generation == token else { return }
                if let error {
                    self.engineActive = false
                    self.handleLocalFailure(error.localizedDescription, deniedAccess: Self.isFolderAccessDenied(error))
                }
                else {
                    self.status = .playing
                }
            }
        }
    }

    private func beginStream(_ item: QueueItem, token: Int) {
        guard let reference = item.stream else {
            reset(message: String(localized: "這首歌沒有對應的 Apple Music 項目"))
            return
        }
        ignoreMusicUntil = now().addingTimeInterval(Self.musicSettleTime)
        // 上一次請它播的歌已經開始播，更早的就不會再出現了
        if musicConfirmed { outgoingTrackIDs = [] }
        outgoingTrackIDs.formUnion([reportedTrackID, requestedTrackID].compactMap { $0 })
        outgoingTrackIDs.remove(reference.trackID)
        // 停止過的 Music 手上沒有歌，也就沒有上一輪
        isReplaying = reportedTrackID == reference.trackID && !stream.isStopped && resumePosition == nil
        isReportedPaused = false
        stalledAt = nil
        pausesStartUntil = .distantPast
        requestedTrackID = reference.trackID
        musicConfirmed = false
        streamStartedAt = now()
        playAttempts = 0

        let startMusic = { [weak self] in
            guard let self, self.generation == token else { return }
            self.musicActive = true
            self.sendPlay(reference, token: token)
        }

        engineTracks = []
        if engineActive {
            // 要等輔助程序退出、DAC 還原，Music 才能接手
            engineActive = false
            local.stop(completion: startMusic)
        }
        else {
            startMusic()
        }
    }

    private func sendPlay(_ reference: StreamReference, token: Int) {
        playAttempts += 1
        outgoingPosition = nil
        isOutgoingAdvancing = false
        stream.play(reference) { [weak self] error in
            guard let self, self.generation == token else { return }
            if let error {
                self.handleStreamFailure(error)
            }
            else {
                self.status = .playing
                // 開橋接、等 DAC 放開可能就花掉一兩秒，從指令真的送出時重新算
                self.ignoreMusicUntil = self.now().addingTimeInterval(Self.musicSettleTime)
                self.stream.setPositionPolling(true)
                self.armStartCheck(reference, token: token)
            }
        }
    }

    private func armStartCheck(_ reference: StreamReference, token: Int) {
        let check = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, self.musicActive, !self.musicConfirmed else { return }
            // 還沒停止代表 Music 只是在緩衝，繼續等
            guard self.stream.isStopped || self.isPlayIgnored else { return self.armStartCheck(reference, token: token) }
            guard self.playAttempts < Self.maxPlayAttempts else {
                return self.handleStreamFailure(MusicScriptError.failed(0, String(localized: "沒有開始播放")))
            }
            self.streamStartedAt = self.now()
            self.ignoreMusicUntil = self.now().addingTimeInterval(Self.musicSettleTime)
            self.sendPlay(reference, token: token)
        }
        startCheck = check
        schedule(Self.startCheckDelay, check)
    }

    /// 這首之後連續的本地歌曲，同一段引擎播放才能無縫。
    /// 重複專輯時只排這張專輯的歌，繞回第一首也先排好，引擎才能無縫接上，也不會預先解碼到別張
    private func upcomingRun(after index: Int) -> [Int] {
        if repeatMode == .one { return [] }
        var run = [Int]()
        if let members = albumMembers(around: index) {
            var next = AlbumLoop.next(after: index, in: members)
            // 每換一首就補上一首，隨時有一整圈排在後面
            while run.count < max(members.count, Self.minimumLap), queue[next].route == .local {
                run.append(next)
                next = AlbumLoop.next(after: next, in: members)
            }
        }
        else {
            var next = index + 1
            while next < queue.count, queue[next].route == .local {
                run.append(next)
                next += 1
            }
        }
        return run
    }

    /// 佇列改變後，把目前這首之後連續的本地歌曲重新交給引擎，新歌才能接在同一段播放裡
    private func syncLocalRun() {
        guard let currentIndex, engineTracks.indices.contains(enginePosition), engineTracks[enginePosition] == currentIndex else { return }
        let upcoming = upcomingRun(after: currentIndex)
        // 上一圈播過、在清單裡排在後面的歌，位置可能已經變了
        for position in 0..<enginePosition where engineTracks[position].map({ $0 > currentIndex }) == true { engineTracks[position] = nil }
        engineTracks = engineTracks[...enginePosition] + upcoming
        if engineActive {
            local.replaceUpcoming(after: enginePosition, with: upcoming.compactMap { queue[$0].local })
        }
    }

    /// 接下來該播的歌和引擎手上的不同時才重新交給它
    private func updateUpcoming() {
        guard let currentIndex, !engineTracks.isEmpty,
              Array(engineTracks.dropFirst(enginePosition + 1)) != upcomingRun(after: currentIndex) else { return }
        syncLocalRun()
    }

    /// 先找還沒播到的，重複專輯時才會往下一圈走
    private func enginePosition(of index: Int) -> Int? {
        engineTracks.indices.dropFirst(enginePosition + 1).first { engineTracks[$0] == index }
            ?? engineTracks.prefix(enginePosition + 1).lastIndex { $0 == index }
    }

    /// 引擎手上的曲目沒有變，只是佇列位置往前一格。被移除的歌和它前面那些不能再跳回去，之後由 start 重新開始
    private func shiftEngineTracks(afterRemoving index: Int) {
        if let removed = engineTracks.prefix(enginePosition).lastIndex(of: index) { forgetTracks(through: removed) }
        engineTracks = engineTracks.map { track in
            guard let track, track != index else { return nil }
            return track > index ? track - 1 : track
        }
    }

    private func forgetTracks(through position: Int) {
        for position in 0...position { engineTracks[position] = nil }
    }

    /// 重複專輯時，待播清單裡和 index 同一張專輯的歌。沒有在重複專輯時是 nil。
    /// 使用者在 Music 播的歌與自動播放不套用
    private func albumMembers(around index: Int) -> [Int]? {
        guard repeatMode == .album, !isFollowingMusic, !queue[index].isAutoplay else { return nil }
        return AlbumLoop.members(around: index, in: queue.map(albumIDs))
    }

    private func nextInAlbum(after index: Int) -> Int? {
        albumMembers(around: index).map { AlbumLoop.next(after: index, in: $0) }
    }

    /// 目前這首正在重複專輯
    var loopsAlbum: Bool { repeatMode == .album && !isFollowingMusic && currentItem?.isAutoplay == false }

    private func setPaused(_ paused: Bool) {
        guard let item = currentItem else { return }
        // Music 停止之後沒有歌可以接回，直接叫它播放會播到別的地方去
        if !paused, item.route == .appleMusic, isHalted || stream.isStopped, let currentIndex {
            if !item.isAutoplay {
                return start(at: currentIndex, from: clock.elapsed >= Self.confirmedPosition ? clock.elapsed : nil)
            }
            // 自動播放的歌不在任何歌單裡，只能請 Music 自己接下去，再看它有沒有播
            if !isFollowingMusic {
                takeUp(nil)
                armStopCheck()
            }
        }
        let isStarting = isMusicStarting
        pauseRequest &+= 1
        status = paused ? .paused : .playing
        isPausedHere = paused
        cancelTimers()
        ignoreMusicUntil = now().addingTimeInterval(Self.musicSettleTime)
        switch item.route {
        case .local:
            if paused {
                local.setPaused(true)
            }
            else {
                stream.pauseIfPlaying { [weak self] in
                    // 等 Music 停下來的這段時間可能又按了暫停
                    guard let self, self.status == .playing else { return }
                    self.local.setPaused(false)
                }
            }
        case .appleMusic:
            pausesStartUntil = paused && isStarting ? now().addingTimeInterval(Self.lateStartTime) : .distantPast
            if paused {
                stream.pauseIfPlaying {}
                armPauseCheck()
            }
            else {
                isReportedPaused = false
                stream.resume()
            }
        }
    }

    /// 連按暫停、繼續、暫停時，Music 可能在略過通知的那段時間才接回去。過了之後它還說在播，就再停一次
    private func armPauseCheck(tries: Int = maxPauseChecks) {
        let token = generation, request = pauseRequest
        schedule(Self.musicSettleTime, DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, self.pauseRequest == request, self.musicActive, self.status == .paused,
                  self.isMusicReportedPlaying, self.reportedTrackID == self.currentItem?.stream?.trackID else { return }
            if !self.isHoldingMusic {
                self.ignoreMusicUntil = self.now().addingTimeInterval(Self.musicSettleTime)
                self.stream.pauseIfPlaying {}
            }
            if tries > 1 { self.armPauseCheck(tries: tries - 1) }
        })
    }

    private func advance() {
        guard let index = currentIndex else { return }
        if repeatMode == .one, !isFollowingMusic {
            start(at: index)
        }
        else if let next = nextInAlbum(after: index) {
            start(at: next)
        }
        else if index + 1 < queue.count {
            start(at: index + 1)
        }
        else if repeatMode == .all, !queue.isEmpty {
            start(at: 0)
        }
        else {
            endQueue()
        }
    }

    /// 佇列播完了。最後一首是串流時 Music 會接上自動播放：不跟隨就暫停它；
    /// 兩種情況都在接下來幾秒內留意晚到的自動播放，見 handleAutoplayWatch
    private func endQueue() {
        let finished = currentItem
        let finishedQueue = queue
        let wasStream = finished?.route == .appleMusic
        if wasStream {
            ignoreMusicUntil = now().addingTimeInterval(Self.musicSettleTime)
            musicActive = false
            stream.setPositionPolling(false)
            if !followsAutoplay() { stream.pauseIfPlaying {} }
        }
        reset(message: nil)
        queue = []
        if wasStream {
            autoplayWatch = AutoplayWatch(finishedTrackID: finished?.stream?.trackID, queue: finishedQueue,
                                          until: now().addingTimeInterval(Self.autoplayWatchTime))
        }
    }

    private func reset(message: String?) {
        generation &+= 1
        cancelTimers()
        status = .idle
        currentIndex = nil
        isHalted = false
        engineTracks = []
        isRestartingMusic = false
        resumePosition = nil
        sourceFormat = nil
        outputPath = nil
        clock.elapsed = 0
        clock.duration = 0
        autoplayWatch = nil
        skipsAutoplay = false
        // 使用者在 Music 播的歌不能從這裡播，不留在清單裡
        if queue.contains(where: \.isFollowed) { queue.removeAll(where: \.isFollowed) }
        self.message = message
    }

    // MARK: - Failures

    /// 本地失敗時，同一首有串流可用就改走串流，音樂不中斷
    private func handleLocalFailure(_ reason: String, deniedAccess: Bool = false) {
        if deniedAccess { onFolderAccessDenied?() }
        guard let index = currentIndex, let fallback = streamFallback(at: index) else {
            reset(message: reason)
            return
        }
        queue[index] = fallback
        start(at: index)
        message = deniedAccess
            ? String(localized: "沒有讀取音樂資料夾的權限，改用 Apple Music")
            : String(localized: "本地播放失敗，改用 Apple Music：\(reason)")
    }

    private static func isFolderAccessDenied(_ error: Error) -> Bool {
        if case BitPerfectError.noFolderAccess = error { return true }
        return false
    }

    private func streamFallback(at index: Int) -> QueueItem? {
        let item = queue[index]
        guard item.stream != nil else { return nil }
        return QueueItem(id: item.id, title: item.title, artist: item.artist, album: item.album,
                         duration: item.listedDuration, route: .appleMusic, local: item.local, stream: item.stream)
    }

    /// 放棄時留在這一首。次數不歸零，再按播放若還是失敗就停在原地，不會每按一次又往後跳
    private func handleStreamFailure(_ error: Error) {
        streamFailures += 1
        let isPermanent = (error as? MusicScriptError) == .notAuthorized
        // Music 明確說不行（0 是我們自己等不到而放棄）。逾時的不算，它等一下可能就開始了
        var isRefused = false
        if case .failed(let code, _)? = error as? MusicScriptError { isRefused = code != 0 && code != errAETimeout }
        let index = currentIndex ?? 0
        let next = currentIndex.flatMap(nextInAlbum) ?? index + 1
        guard !isPermanent, streamFailures < Self.maxStreamFailures, currentIndex != nil, next != index, next < queue.count else {
            halt(message: error.localizedDescription)
            if isRefused {
                // Music 沒有換歌，原本的還在播，畫面卻已經停在這一首。停下來時它會先回報一次播放，不是使用者按的
                ignoreMusicUntil = now().addingTimeInterval(Self.musicSettleTime)
                stream.pauseIfPlaying {}
            }
            else {
                // 指令逾時的歌可能晚一點才開始播，那時要接上
                ignoreMusicUntil = now()
            }
            return
        }
        musicActive = false
        start(at: next)
        message = error.localizedDescription
    }

    // MARK: - Transport events

    private func queueIndex(ofEngine index: Int) -> Int? {
        engineTracks.indices.contains(index) ? engineTracks[index] : nil
    }

    private func connectTransports() {
        local.onTrackStarted = { [weak self] index, format, path in
            guard let self, let queueIndex = self.queueIndex(ofEngine: index) else { return }
            // 只有一首的專輯重複時，佇列位置相同也是重新開始
            let isNewStart = index != self.enginePosition || queueIndex != self.currentIndex
            self.enginePosition = index
            if isNewStart { self.select(queueIndex) }
            self.updateUpcoming()
            self.sourceFormat = format
            // 引擎實際打開的檔案最準，索引可能是舊的
            if format.frameCount > 0, format.sampleRate > 0 { self.clock.duration = Double(format.frameCount) / format.sampleRate }
            self.outputPath = path
            if self.status == .preparing { self.status = .playing }
        }
        local.onPosition = { [weak self] index, frame in
            // 準備中收到的是上一段播放還沒送完的位置，這首要等 onTrackStarted 才開始
            guard let self, self.status != .preparing, index == self.enginePosition,
                  let queueIndex = self.queueIndex(ofEngine: index), queueIndex == self.currentIndex,
                  let format = self.sourceFormat else { return }
            self.clock.report(Double(frame) / format.sampleRate)
            if let item = self.currentItem { self.notePosition(self.clock.elapsed, of: item) }
        }
        local.onVerified = { [weak self] index, result in
            guard let self, let queueIndex = self.queueIndex(ofEngine: index) else { return }
            self.lastVerification = TrackVerification(title: self.queue[queueIndex].title,
                                                      passed: result.passed, matchedFile: result.matchedFile)
        }
        local.onFinished = { [weak self] lastIndex in
            guard let self, self.engineActive, self.loadingRun == nil, !self.engineTracks.isEmpty else { return }
            self.engineActive = false
            // 以引擎回報的為準：剛結束時才加入的歌它沒有收到，要從這裡接下去
            self.currentIndex = self.queueIndex(ofEngine: min(lastIndex, self.engineTracks.count - 1)) ?? self.currentIndex
            self.advance()
        }
        local.onInterrupted = { [weak self] reason in
            guard let self, self.engineActive, self.loadingRun == nil else { return }
            self.engineActive = false
            self.handleLocalFailure(reason, deniedAccess: reason == BitPerfectError.noFolderAccess.errorDescription)
        }
        stream.onEvent = { [weak self] event in self?.handleStream(event) }
        stream.onProgress = { [weak self] position, trackID in self?.handleProgress(position, trackID: trackID) }
    }

    private func handleStream(_ event: StreamEvent) {
        onStreamReport?(nil, event.trackID)
        noteReported(event.trackID)
        if event.isPlaying { isReportedPaused = false }
        else if case .paused(let trackID?) = event, trackID == requestedTrackID { isReportedPaused = true }
        if handleEnding(event) || handleAutoplayWatch(event) { return }
        if event.isPlaying, musicActive, event.trackID == nil || event.trackID == currentItem?.stream?.trackID {
            if status == .paused, now() < pausesStartUntil {
                // 沒說是哪一首、或正在重播同一首時，這可能還是上一首（上一輪）的
                if musicConfirmed || (event.trackID != nil && !isReplaying) { pausesStartUntil = .distantPast }
                // Music 停下來時會先回報一次播放
                ignoreMusicUntil = now().addingTimeInterval(Self.musicSettleTime)
                return stream.pauseIfPlaying {}
            }
        }
        guard now() >= ignoreMusicUntil, !isHoldingMusic else {
            if isFollowingMusic || (status == .idle && event.isPlaying) { armFollowCheck(after: event) }
            // 剛按過暫停或拖曳時歌正好停了：現在分不出來，過一下再問，否則會一直停在播放中
            else if case .stopped = event, musicActive, status == .playing, isMusicStarted { armStopCheck() }
            return
        }

        // 本地播放期間使用者回到 Music 按播放，就把 DAC 交還給它
        if engineActive {
            if case .playing = event {
                stop()
                message = String(localized: "已交還給 Apple Music")
                if followsMusic() { followMusic() }
            }
            return
        }

        guard musicActive, let item = currentItem else {
            if status == .idle { handleIdleStream(event) }
            else if isHalted, event.isPlaying { resumeHalted(event) }
            return
        }
        if let trackID = event.trackID {
            if isOutgoing(trackID) { return }
            // 暫停中也可能換歌
            if item.isFollowed, trackID != item.stream?.trackID {
                return handleForeignTrack(item, after: event)
            }
        }
        else if item.isFollowed, case .paused = event {
            // 暫停中不輪詢，通知又沒帶歌曲：在 Music 或這裡按了下一首時要自己確認
            armFollowCheck(after: event)
        }
        switch event {
        case .playing(let trackID):
            if let trackID, let expected = item.stream?.trackID, trackID != expected {
                handleForeignTrack(item)
            }
            else if status != .preparing {
                status = .playing
                if trackID != nil { stopCheck?.cancel() }
            }
        case .paused:
            if status == .playing, isMusicStarted {
                stopCheck?.cancel()
                cancelTimers()
                status = .paused
            }
        case .stopped:
            if isNearEnd(of: item), !item.isFollowed || hasNext {
                finishStream()
            }
            else if item.isFollowed {
                // 在 Music 點別首時會先收到停止，緊接著才開始播，不要閃一下空白
                status = .paused
                armFollowCheck(after: event)
            }
            else if status != .preparing, isMusicStarted {
                armStopCheck()
            }
        }
    }

    /// 回傳 true 代表已經處理完
    private func handleEnding(_ event: StreamEvent) -> Bool {
        isMusicReportedPlaying = event.isPlaying
        guard isEndingStream else {
            ending = .none
            return false
        }
        guard event.isPlaying else {
            ending = .settled
            return false
        }
        if pausesLateStart, event.trackID == nil || event.trackID == requestedTrackID {
            pausesLateStart = false
            ending = .waiting
            stream.pauseIfPlaying {}
            return true
        }
        // 已經停下來又開始播，就是使用者在 Music 按的
        if ending == .settled { ending = .none }
        return false
    }

    // MARK: - Checking a stop

    /// 收到停止時先留著目前的畫面，過一下再問 Music 現在在播什麼。
    /// 在 Music 點別首時會先停止才開始播；查不到 Music 的程序也會回報停止，兩種都不是真的停了
    private func armStopCheck(canRetry: Bool = true) {
        stopCheck?.cancel()
        let token = generation
        let check = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, self.musicActive else { return }
            // 我們自己剛操作過，或橋接正暫停著它，這時的狀態不算數
            guard self.now() >= self.ignoreMusicUntil, !self.isHoldingMusic else { return self.armStopCheck(canRetry: canRetry) }
            self.stream.readCurrentTrack { [weak self] track in
                guard let self, self.generation == token, self.musicActive, let item = self.currentItem else { return }
                self.judgeStop(of: item, track: track, canRetry: canRetry)
            }
        }
        stopCheck = check
        schedule(Self.musicSettleTime, check)
    }

    private func judgeStop(of item: QueueItem, track: MusicCurrentTrack?, canRetry: Bool) {
        guard let track else {
            // Music 沒說自己停止，讀不到可能只是在忙
            if canRetry, !stream.isStopped { armStopCheck(canRetry: false) }
            else if isNearEnd(of: item), !item.isFollowed || hasNext { finishStream() }
            else { halt(message: Self.stoppedMessage) }
            return
        }
        if track.trackID == item.stream?.trackID { takeUp(track) }
        else if track.isPlaying { handleForeignTrack(item) }
        else { halt(message: Self.stoppedMessage) }
    }

    private static var stoppedMessage: String { String(localized: "Apple Music 已停止播放") }

    /// Music 播不下去了：佇列留在這一首，按播放就從停下的地方繼續
    private func halt(message: String) {
        generation &+= 1
        cancelTimers()
        musicActive = false
        stream.setPositionPolling(false)
        status = .paused
        isHalted = true
        // 還沒跳回去就停了，要停在原本要接回的位置
        if let resumePosition { clock.elapsed = resumePosition }
        resumePosition = nil
        isRestartingMusic = false
        self.message = message
    }

    /// 放棄之後才開始播的歌：先前請 Music 播、等不到就跳過的那幾首，不是使用者選的
    private func lateStart(of trackID: String) -> Int? {
        guard isHalted, isOutgoing(trackID), let currentIndex else { return nil }
        return queue[..<currentIndex].lastIndex { $0.route == .appleMusic && $0.stream?.trackID == trackID }
    }

    /// 停止之後使用者在 Music 按了播放
    private func resumeHalted(_ event: StreamEvent) {
        guard let item = currentItem else { return }
        if let trackID = event.trackID, trackID == item.stream?.trackID {
            takeUp(nil)
        }
        else if let trackID = event.trackID, let index = lateStart(of: trackID) {
            select(index)
            takeUp(nil)
        }
        else if followsMusic() {
            followMusic(after: event)
        }
        else {
            release(message: Self.otherSongMessage)
        }
    }

    /// Music 還在播佇列裡的這一首，接著顯示
    private func takeUp(_ track: MusicCurrentTrack?) {
        musicActive = true
        musicConfirmed = true
        if isHalted {
            isHalted = false
            message = nil
        }
        status = track?.isPlaying == false ? .paused : .playing
        if let track { clock.report(track.position) }
        stream.setPositionPolling(true)
    }

    /// 接近結尾時換歌是 Music 自己接上的自動播放，不是使用者的操作
    private func handleForeignTrack(_ item: QueueItem, after event: StreamEvent = .playing(trackID: nil)) {
        // 已經在讀換上的歌
        if autoplayReadToken == generation { return }
        if item.isFollowed {
            // 在這裡加了接下來要播的歌，這首播完就接回來；否則 Music 播什麼就顯示什麼
            if hasNext, isNearEnd(of: item) { finishStream() }
            else { followMusic(after: event) }
        }
        else if isAutoplayStart(after: item) {
            followAutoplay(replacing: item.stream?.trackID, base: nil)
        }
        else if isNearEnd(of: item) {
            finishStream()
        }
        else if !musicConfirmed, isMusicOutputStuck(), let onMusicStuck {
            // 還沒真的開始就跳走，輸出也沒在跑：不是使用者換歌，是 Music 卡住了
            if now() >= musicColdStartUntil { onMusicStuck() }
        }
        else if followsMusic() {
            followMusic()
        }
        else if !isOutgoingEnding {
            // 使用者在 Music 點了別的歌，這份佇列就不再由我們控制
            release(message: Self.otherSongMessage)
        }
        else if foreignCheckToken != generation {
            let token = generation
            foreignCheckToken = token
            schedule(Self.musicSettleTime, DispatchWorkItem { [weak self] in
                guard let self, self.generation == token else { return }
                self.foreignCheckToken = nil
                if self.musicActive, !self.musicConfirmed, self.reportedTrackID != self.requestedTrackID { self.release(message: Self.otherSongMessage) }
            })
        }
    }

    /// 請 Music 播的歌還沒開始，舊的那首卻正好播完：現在出現的別首多半是自動接上的，馬上又會換成我們要的
    private var isOutgoingEnding: Bool {
        guard musicActive, !musicConfirmed, currentItem?.isFollowed == false, let outgoingEnd else { return false }
        return abs(now().timeIntervalSince(outgoingEnd)) < Self.endMargin
    }

    private static var otherSongMessage: String { String(localized: "Apple Music 正在播放其他歌曲") }

    /// 不再控制 Music，也不去動它
    private func release(message: String?) {
        musicActive = false
        stream.setPositionPolling(false)
        reset(message: message)
    }

    private func handleProgress(_ position: TimeInterval, trackID: String?) {
        // 串流響度只從這裡拿 Music 回報的原始位置，要在下面任何判斷與修改之前
        onStreamReport?(position, trackID)
        noteReported(trackID)
        guard musicActive, status == .playing, let item = currentItem else { return }
        if let trackID, isOutgoing(trackID) {
            isOutgoingAdvancing = outgoingPosition.map { position > $0 } ?? false
            outgoingPosition = position
            return
        }
        if let trackID, let expected = item.stream?.trackID, trackID != expected {
            // 剛送出播放指令時，Music 回報的可能還是上一首。自動播放不是我們送的指令，不必等
            if now() >= ignoreMusicUntil || (!isHoldingMusic && isAutoplayStart(after: item)) {
                handleForeignTrack(item)
            }
            return
        }
        // 從頭播的歌，位置不可能比送出指令後過的時間還多。多出來的是上一輪的，快播完時照它算，佇列會馬上往下跳
        if isReplaying, !musicConfirmed, !isMusicStarted, position > now().timeIntervalSince(streamStartedAt) + Self.confirmedPosition { return }
        if let stalledAt, !isHoldingMusic, abs(stalledAt.position - position) < 0.01 {
            // 說暫停了，位置也真的停著：是使用者在 Music 按的
            if isReportedPaused, now().timeIntervalSince(stalledAt.since) >= Self.startCheckDelay {
                cancelTimers()
                status = .paused
                return
            }
        }
        else {
            stalledAt = (position, now())
        }
        if position >= Self.confirmedPosition {
            musicConfirmed = true
            // 收下指令不算成功，Music 可能收下之後什麼都沒播
            streamFailures = 0
            if let target = resumePosition {
                resumePosition = nil
                // 已經播到那裡附近就不必再跳，秒數才不會倒退
                if target > position + 1 {
                    stream.seek(to: target)
                    clock.elapsed = target
                    return
                }
            }
        }
        clock.report(position, at: now().addingTimeInterval(-stream.progressAge))
        // Music 沒有回報長度的歌沒有結尾可以等
        if item.listedDuration > 0 { armEndTimer(remaining: item.listedDuration - position) }
    }

    /// 我們自己的指令送出後那幾秒內出現的別首，是換歌過程的一部分，不是使用者選的
    private func noteReported(_ trackID: String?) {
        guard let trackID else { return }
        reportedTrackID = trackID
        if musicActive, !musicConfirmed, now() < ignoreMusicUntil, trackID != requestedTrackID {
            outgoingTrackIDs.insert(trackID)
        }
    }

    /// Music 還沒換到這首，回報的仍是舊歌。它照順序做事：剛被要求接回一首暫停很久的歌時，要先把那首載入完
    /// 才會換歌，實測 3.4 秒，網路慢就更久。所以看的是哪一首，不是過了幾秒；當成使用者換歌就會把整份狀態清空
    private func isOutgoing(_ trackID: String) -> Bool {
        !musicConfirmed && outgoingTrackIDs.contains(trackID)
    }

    /// Music 還留在舊歌，而且不像是在載入：舊歌一直往前播，或是等了很久都沒有換
    private var isPlayIgnored: Bool {
        guard let reportedTrackID, isOutgoing(reportedTrackID) else { return false }
        return isOutgoingAdvancing || isMusicStarted
    }

    /// Music 手上已經是請它播的那首
    private var isMusicLoaded: Bool { musicConfirmed || (reportedTrackID == requestedTrackID && !isReplaying) }

    /// 請 Music 播了，但是還看不出它開始播
    private var isMusicStarting: Bool { musicActive && status == .playing && !clock.isAdvancing }

    private var isMusicStarted: Bool {
        musicConfirmed || now().timeIntervalSince(streamStartedAt) >= Self.musicStartGrace
    }

    private func armEndTimer(remaining: TimeInterval) {
        endTimer?.cancel()
        endTimer = nil
        guard remaining <= Self.endTimerWindow, currentIndex != nil else { return }
        // 跟隨自動播放：最後一首不暫停，讓 Music 自己接下去，換歌時由 handleForeignTrack 跟上。
        // 使用者在 Music 播的歌也一樣
        if !hasNext, followsAutoplay() || isFollowingMusic { return }
        let token = generation
        let timer = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, self.musicActive, self.currentIndex != nil else { return }
            self.endTimer = nil
            // 排定之後才加入的歌也要算進去；移除已播放的歌之後位置也會變，所以這裡重新取
            if self.hasNext {
                self.finishStream()
            }
            else if !self.followsAutoplay(), !self.isFollowingMusic {
                self.endQueue()
            }
        }
        endTimer = timer
        schedule(max(0, remaining - (hasNext ? Self.playLead : Self.pauseLead)), timer)
    }

    /// 目前這首播完後，這裡還有沒有歌要播。使用者在 Music 播的歌不套用這裡的重複播放
    private var hasNext: Bool {
        guard let currentIndex else { return false }
        if currentIndex + 1 < queue.count || loopsAlbum { return true }
        return (repeatMode == .all || repeatMode == .one) && !isFollowingMusic
    }

    private func cancelTimers() {
        endTimer?.cancel()
        endTimer = nil
        startCheck?.cancel()
        startCheck = nil
        followCheck?.cancel()
        followCheck = nil
    }

    private func isNearEnd(of item: QueueItem) -> Bool {
        clock.elapsed >= item.listedDuration - Self.endMargin
    }

    private func finishStream() {
        musicActive = false
        stream.setPositionPolling(false)
        advance()
    }

    // MARK: - Autoplay

    /// Music 自己接上的歌：佇列最後一首確實播到結尾時換歌，或是在自動播放的歌上按了下一首
    private func isAutoplayStart(after item: QueueItem) -> Bool {
        guard item.route == .appleMusic, currentIndex != nil else { return false }
        if skipsAutoplay { return true }
        return followsAutoplay() && musicConfirmed && !hasNext && isNearEnd(of: item)
    }

    /// 不跟隨自動播放，而且佇列剛播完：這時 Music 開始播的歌都要擋下
    private var isBlockingAutoplay: Bool {
        guard let watch = autoplayWatch, status == .idle, now() < watch.until else { return false }
        return !followsAutoplay()
    }

    /// 佇列剛播完時 Music 開始播別首，就是它接上的自動播放。回傳 true 代表這個通知已經處理完。
    /// 通知要立刻處理，不受 ignoreMusicUntil 影響：暫停得越快，聽到的自動播放越少
    private func handleAutoplayWatch(_ event: StreamEvent) -> Bool {
        guard let watch = autoplayWatch else { return false }
        guard status == .idle, now() < watch.until else {
            autoplayWatch = nil
            return false
        }
        // 自動播放的歌通知裡常常沒有 PersistentID；同一首是使用者在 Music 接著播
        guard case .playing(let trackID) = event, trackID == nil || trackID != watch.finishedTrackID else { return false }
        if followsAutoplay() {
            autoplayWatch = nil
            followAutoplay(replacing: watch.finishedTrackID, base: watch.queue)
        }
        else {
            // DAC 的取樣率照樣交給 StreamRateMatcher：之後在 Music 接著播這首時才不會用錯規格
            stream.pauseIfPlaying {}
        }
        return true
    }

    /// 向 Music 讀目前的歌，接在佇列最後面顯示。base 是 nil 時接在目前的佇列後面
    private func followAutoplay(replacing previousTrackID: String?, base: [QueueItem]?) {
        generation &+= 1
        cancelTimers()
        skipsAutoplay = false
        let token = generation
        autoplayReadToken = token
        stream.readCurrentTrack { [weak self] track in
            guard let self, self.generation == token else { return }
            self.autoplayReadToken = nil
            guard let track else {
                // Music 沒有接著播：當成佇列播完
                if base == nil, self.currentItem != nil { self.finishStream() }
                return
            }
            // 讀到的還是上一首：Music 還沒換過去，等下一次回報再讀
            guard track.trackID != previousTrackID else { return }
            self.adoptAutoplay(track, base: base ?? self.queue)
        }
    }

    private func adoptAutoplay(_ track: MusicCurrentTrack, base: [QueueItem]) {
        queue = base.filter { !$0.isAutoplay } + [QueueItem(autoplay: track)]
        showMusicTrack(at: queue.count - 1, track)
    }

    /// Music 自己已經在播的歌：從它目前的位置開始顯示
    private func showMusicTrack(at index: Int, _ track: MusicCurrentTrack) {
        engineTracks = []
        autoplayWatch = nil
        select(index)
        clock.place(at: track.position)
        outputPath = nil
        sourceFormat = nil
        musicActive = true
        musicConfirmed = true
        // 原本要接回的位置是前一首的
        resumePosition = nil
        pausesStartUntil = .distantPast
        streamStartedAt = now()
        playAttempts = 0
        streamFailures = 0
        // 換取樣率的橋接正暫停著 Music，等一下會接回去，不算使用者按了暫停
        status = track.isPlaying || isHoldingMusic ? .playing : .paused
        stream.setPositionPolling(true)
        onAutoplayFollowed?()
    }

    // MARK: - Following Music

    /// 沒有在播時 Music 的動靜：跟著顯示，或至少說明聲音是哪裡來的
    private func handleIdleStream(_ event: StreamEvent) {
        if event.isPlaying {
            if followsMusic() { followMusic() }
            else if message == nil { message = Self.otherSongMessage }
        }
        else if message == Self.otherSongMessage {
            message = nil
        }
    }

    /// 向 Music 讀目前的歌來顯示。event 是 Music 最後的動靜，讀不到歌時用它決定畫面
    private func followMusic(after event: StreamEvent = .playing(trackID: nil)) {
        // Music 常連發兩次相同通知
        guard autoplayReadToken != generation else { return }
        generation &+= 1
        cancelTimers()
        skipsAutoplay = false
        autoplayReadToken = generation
        followReadToken = generation
        let token = generation
        guard isOutgoingEnding else {
            return readFollowed(token: token, after: event, canRetry: event.isPlaying)
        }
        schedule(Self.musicSettleTime, DispatchWorkItem { [weak self] in
            guard let self, self.generation == token else { return }
            self.readFollowed(token: token, after: event, canRetry: event.isPlaying)
        })
    }

    private func readFollowed(token: Int, after event: StreamEvent, canRetry: Bool) {
        stream.readCurrentTrack { [weak self] track in
            guard let self, self.generation == token else { return }
            if track == nil, canRetry, !self.stream.isStopped {
                // Music 忙著換歌時會讀不到，先留著目前的畫面。這時不能取消，否則不會再讀
                self.schedule(Self.musicSettleTime, DispatchWorkItem { [weak self] in
                    guard let self, self.generation == token else { return }
                    self.readFollowed(token: token, after: event, canRetry: false)
                })
                return
            }
            self.autoplayReadToken = nil
            self.followReadToken = nil
            if let track { return self.show(followed: track) }
            // 只是暫停，還是原來那首
            if case .paused = event, self.isFollowingMusic, !self.stream.isStopped { return }
            // 停止了，或是讀不到（例如直播電台）
            let message = event.isPlaying && !self.stream.isStopped ? Self.otherSongMessage : nil
            if self.status != .idle { self.release(message: message) }
            else if self.message == nil { self.message = message }
        }
    }

    private func show(followed track: MusicCurrentTrack) {
        let isPlaying = track.isPlaying || isHoldingMusic
        if status == .idle {
            guard isPlaying else { return }
            guard followsMusic() else {
                if message == nil { message = Self.otherSongMessage }
                return
            }
        }
        if let item = currentItem, item.stream?.trackID == track.trackID {
            // 同一首：只對齊狀態。佇列裡的歌還是照佇列播
            guard item.isFollowed else {
                // 送出播放之後 Music 先換到別首、又換到這首：沒有人會再說它開始播了
                if isPlaying, isHalted || status == .preparing { takeUp(track) }
                return
            }
            // 停在這一首之後又開始播，要重新接手，不然秒數不會動
            if isHalted, isPlaying { takeUp(track) }
            status = isPlaying ? .playing : .paused
            clock.report(track.position)
            stream.setPositionPolling(true)
            return
        }
        if isPlaying, let index = lateStart(of: track.trackID) {
            select(index)
            return takeUp(track)
        }
        let item = QueueItem(followed: track)
        if isFollowingMusic, let currentIndex {
            // 後面可能有在這裡加的歌，位置不變
            queue[currentIndex] = item
            showMusicTrack(at: currentIndex, track)
        }
        else {
            // 原本的佇列留著，可以從待播清單點回去
            queue = queue.filter { !$0.isAutoplay } + [item]
            showMusicTrack(at: queue.count - 1, track)
        }
    }

    /// 停止之後、或我們剛操作過而略過通知時，過一下再向 Music 問一次實際的狀態
    private func armFollowCheck(after event: StreamEvent) {
        guard followsMusic() else { return }
        followCheck?.cancel()
        let token = generation
        let check = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, self.isFollowingMusic || self.status == .idle else { return }
            self.followMusic(after: event)
        }
        followCheck = check
        schedule(Self.musicSettleTime, check)
    }

    /// 自動播放的歌只在正在播時留在佇列裡：它們不在任何歌單中，離開後就無法再從這裡播放。
    /// 回傳 index 在移除之後的位置
    private func dropAutoplayItems(keeping index: Int) -> Int {
        guard queue.indices.contains(where: { $0 != index && queue[$0].isAutoplay }) else { return index }
        let removedBefore = queue[..<index].filter(\.isAutoplay).count
        queue = queue.enumerated().filter { $0.offset == index || !$0.element.isAutoplay }.map(\.element)
        return index - removedBefore
    }
}
