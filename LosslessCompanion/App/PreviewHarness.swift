//
//  PreviewHarness.swift
//  LosslessCompanion
//
//  僅 Debug 組建：設定 LC_PREVIEW 後只顯示快取資料，用假的傳輸層模擬播放中的畫面，
//  把頁面畫成圖片檢查版面。不會控制 Music，也不會開啟音訊輸出。
//  原生側欄與工具列的材質畫不進圖片，這裡用相同元件排出版面。
//  正式執行的實機測試由 DebugControl 負責。
//
//  串流波形：LC_PREVIEW_STREAMWAVE=half|gap|full|none|live 搭配 LC_PREVIEW_FOLLOW。live 用假的 tap 塊與位置回報
//  走完整條記錄路徑，會寫快取，一定要用 CFFIXED_USER_HOME 隔開。
//

#if DEBUG
import AppKit
import SwiftUI

enum PreviewHarness {
    private static var navigation: NavigationModel { AppModel.shared.navigation }
    private static var window: NSWindow?
    /// 長頁面可以用 LC_PREVIEW_HEIGHT 拉高，一次看完；待播清單打開時版面比較寬，用 LC_PREVIEW_WIDTH 加寬
    private static let size = NSSize(width: Double(environment["LC_PREVIEW_WIDTH"] ?? "") ?? 1280,
                                     height: Double(environment["LC_PREVIEW_HEIGHT"] ?? "") ?? 840)

    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    /// LC_PREVIEW 的格式：頁面[:參數]，例如 playlist:2、search:周杰倫、album:10
    static func start(model: AppModel) {
        if !UpdateDebug.has("front") { NSApp.setActivationPolicy(.accessory) }
        let usesRealWindow = environment["LC_PREVIEW_ROOT"] != nil
        if usesRealWindow {
            // 不改配色設定：那會寫進和正式版共用的偏好設定
            if let appearance = environment["LC_PREVIEW_APPEARANCE"] {
                NSApp.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
            }
            // 真實視窗畫不成圖片，這個模式只用來檢查版面會不會空轉。螢幕外的視窗輔助使用讀不到，要操作時排到最後面
            if environment["LC_PREVIEW_AX"] != nil { NSApp.windows.first?.orderBack(nil) }
            else { NSApp.windows.first?.setFrameOrigin(NSPoint(x: -3000, y: 200)) }
        }
        else {
            NSApp.windows.forEach { $0.orderOut(nil) }
        }
        if environment["LC_PREVIEW_NOACCESS"] != nil { model.injectPreviewNoAccess() }
        // 閒置時播放列上的說明
        if environment["LC_PREVIEW_IDLEMESSAGE"] != nil { model.player.noteMusicRestarted() }
        // 更新的膠囊與視窗，見 UpdateManager.injectPreview
        if let state = environment["LC_PREVIEW_UPDATE"] { MainActor.assumeIsolated { UpdateManager.shared.injectPreview(state) } }
        if let mode = environment["LC_PREVIEW_STREAM"] { model.injectPreviewStreamCheck(hasProblem: mode == "warn") }
        // VU 錶的位置改成收不到聲音的說明
        if environment["LC_PREVIEW_SILENT"] != nil { model.hearingChanged(.silent) }
        if let path = environment["LC_PREVIEW_RAW"], let raw = try? String(contentsOfFile: path, encoding: .utf8) {
            model.playlists.debugReplace(MusicPlaylistParser.parse(raw.trimmingCharacters(in: .newlines)))
        }
        // 預覽平常只讀快取；放了假音檔的隔離家目錄要掃一次才看得到本地歌曲
        if environment["LC_PREVIEW_SCAN"] != nil { model.library.rescan() }
        // 專輯要等比對跑完才有資料，LC_PREVIEW_WAIT 可以多等一下
        DispatchQueue.main.asyncAfter(deadline: .now() + (Double(environment["LC_PREVIEW_WAIT"] ?? "") ?? 2.5)) {
            if usesRealWindow { navigate(model) }
            else { render(model) }
        }
    }

    /// 走正式的啟動流程但不顯示視窗：同步歌單、啟動監看，幾秒後回報並正常結束。不發出任何播放指令
    static func runLiveSmoke(model: AppModel) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.windows.forEach { $0.setFrameOrigin(NSPoint(x: -3000, y: 200)) }
        // 用 DebugControl 實測時值設成要跑的秒數，一般冒煙測試設 1
        let seconds = Double(environment["LC_LIVE_SMOKE"] ?? "").flatMap { $0 > 1 ? $0 : nil } ?? 9
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            let entries = model.playlists.playlists.reduce(0) { $0 + $1.entries.count }
            print("LIVE playlists=\(model.playlists.playlists.count) entries=\(entries) sync=\(model.playlists.syncState)",
                  "matches=\(model.matches.count) tracks=\(model.library.tracks.count) hidden=\(model.library.hiddenCount)",
                  "albums=\(model.albums.count) artists=\(model.artists.count) volume=\(model.musicVolume.value)",
                  "status=\(model.player.status) lsRunning=\(StreamRateMatcher.isLosslessSwitcherRunning)")
            fflush(stdout)
            NSApp.terminate(nil)
        }
    }

    private static func render(_ model: AppModel) {
        navigate(model)
        let appearance = environment["LC_PREVIEW_APPEARANCE"] == "dark" ? NSAppearance.Name.darkAqua : .aqua
        let scheme: ColorScheme = appearance == .darkAqua ? .dark : .light
        // LC_PREVIEW_SPLASH：只畫開啟時的標誌畫面
        let base = environment["LC_PREVIEW_SPLASH"] != nil ? AnyView(LaunchSplash()) : AnyView(PreviewComposite())
        let content = base
            .environment(\.colorScheme, scheme)
            .environmentObject(navigation)
            .environmentObject(model)
            .environmentObject(model.settings)
            .environmentObject(model.library)
            .environmentObject(model.playlists)
            .environmentObject(model.player)
            .environmentObject(model.player.clock)
            .environmentObject(model.musicVolume)
            .environmentObject(model.review)
            .environmentObject(model.playCounts)
            .environmentObject(model.organizer)
            .environmentObject(model.inbox)
            .environmentObject(model.folderPlaylists)
            .tint(Theme.accent)
            .frame(width: size.width, height: size.height)
            .background(Color(white: scheme == .dark ? 0.12 : 0.98))
        let hosting = NSHostingView(rootView: content)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = hosting
        // 側欄的 List 一出現就會寫回選取，把剛推入的頁面和搜尋文字清掉，所以等它出現後再放回去
        let path = navigation.path, searchText = navigation.searchText
        window.orderBack(nil)
        self.window = window
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if navigation.searchText != searchText { navigation.searchText = searchText }
            if navigation.path != path { navigation.path = path }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
            // 用畫面伺服器合成的圖：cacheDisplay 畫不出側欄列表的邊緣淡出，陰影也會上下顛倒
            guard let output = environment["LC_PREVIEW_OUT"], let bitmap = DebugControl.capture(window) else { return }
            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output))
            print("LC_DONE")
            fflush(stdout)
        }
    }

    // MARK: - 串流波形

    private static var liveWave: [DispatchSourceTimer] = []

    /// 假歌的響度（dBFS）：前奏、主歌、副歌、橋段、淡出，上面疊一點起伏。截圖用的本地假音檔也照這條曲線做
    private static func songLevel(at time: TimeInterval, duration: TimeInterval) -> Double {
        let fraction = time / duration
        let sections: [(end: Double, level: Double)] = [(0.06, -24), (0.24, -17), (0.38, -11), (0.52, -18), (0.66, -11),
                                                        (0.74, -29), (0.92, -9), (1, -9)]
        var level = sections.first { fraction < $0.end }?.level ?? -9
        if fraction > 0.92 { level -= (fraction - 0.92) / 0.08 * 34 }
        return level + 2.5 * sin(time * 1.9) + 1.5 * sin(time * 0.71) + sin(time * 5.3)
    }

    private static func showStreamWave(_ mode: String, model: AppModel) {
        guard let item = model.player.currentItem, let key = item.streamLoudnessKey else { return }
        if mode == "live" { return startLiveWave(item, model: model) }
        // 停住播放位置，截圖才固定
        model.player.togglePause()
        let heard: [ClosedRange<Double>]
        switch mode {
        case "half": heard = [0...0.38]
        case "gap": heard = [0...0.2, 0.38...0.55]
        case "full": heard = [0...1]
        default: return
        }
        var loudness = StreamLoudness(key: key, duration: item.duration)
        loudness.volume = 100
        for window in loudness.levels.indices {
            let time = (Double(window) + 0.5) * LoudnessProfile.windowSeconds
            guard heard.contains(where: { $0.contains(time / item.duration) }) else { continue }
            loudness.store(window: window, db: Float(songLevel(at: time, duration: item.duration)))
        }
        MainActor.assumeIsolated { StreamLoudnessStore.shared.debugShow(loudness) }
    }

    /// 和正式串流一樣的節奏：每秒約 86 塊電平進 tap 的緩衝，每 0.1 秒收一次，每秒回報一次位置
    private static func startLiveWave(_ item: QueueItem, model: AppModel) {
        guard let trackID = item.stream?.trackID else { return }
        let store = MainActor.assumeIsolated { StreamLoudnessStore.shared }
        store.musicVolume(MusicProcessing(volume: 100, isEQEnabled: false))
        let frames = 512, sampleRate = 44_100.0
        let duration = item.duration, from = model.player.clock.elapsed
        let began = LiveLevelAccumulator.now()
        let position: () -> TimeInterval = { min(duration, from + Double(LiveLevelAccumulator.now() - began) / 1e9) }
        func every(_ interval: Double, on queue: DispatchQueue, _ run: @escaping () -> Void) {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(1))
            timer.setEventHandler(handler: run)
            timer.resume()
            liveWave.append(timer)
        }
        let tap = DispatchQueue(label: "PreviewTap", qos: .userInteractive)
        every(Double(frames) / sampleRate, on: tap) {
            let sum = Float(pow(10, songLevel(at: position(), duration: duration) / 10) * Double(frames))
            LiveLevelMeter.recordFromTap(left: sum, right: sum, frames: frames, sampleRate: sampleRate)
        }
        every(0.1, on: tap) { store.collect() }
        every(1, on: .main) {
            model.player.clock.report(position())
            model.player.onStreamReport?(position(), trackID)
        }
    }

    /// 參數是專輯的位置或標題的一部分
    private static func album(named argument: String, in model: AppModel) -> AlbumGroup? {
        if let index = Int(argument) { return model.albums.indices.contains(index) ? model.albums[index] : nil }
        return model.albums.first { $0.title.contains(argument) }
    }

    private static func navigate(_ model: AppModel) {
        guard let page = environment["LC_PREVIEW"] else { return }
        let parts = page.split(separator: ":", maxSplits: 1).map(String.init)
        let argument = parts.count > 1 ? parts[1] : ""

        switch parts[0] {
        case "albums": navigation.open(.albums)
        case "artists":
            navigation.open(.artists)
            // 參數是位置或歌手名稱
            if let index = Int(argument), model.artists.indices.contains(index) { navigation.open(.artist(model.artists[index])) }
            else if let artist = model.localArtist(named: argument) { navigation.open(.artist(artist)) }
        case "streamartist": navigation.open(.streamArtist(argument))
        case "songs": navigation.open(.songs)
        case "recent": navigation.open(.recentlyAdded)
        case "genres": navigation.open(.genres)
        case "composers": navigation.open(.composers)
        case "compilations": navigation.open(.compilations)
        case "unmatched": navigation.open(.unmatched)
        case "localonly": navigation.open(.localOnly)
        case "inbox":
            model.inbox.injectPreview()
            navigation.open(.inbox)
        case "musicrecent": navigation.open(.musicRecent)
        case "musicalbum":
            // 也可以用標題的一部分，找得到「最近加入」以外的專輯
            let album = Int(argument).map { model.index.recentMusic.indices.contains($0) ? model.index.recentMusic[$0] : nil }
                ?? model.index.musicAlbumsByTrack.values.first { $0.title.contains(argument) }
            if let album {
                navigation.open(.musicRecent)
                navigation.open(.musicAlbum(album))
            }
        case "settings":
            // 參數是分類，例如 settings:playback
            if let category = SettingsCategory(rawValue: argument) { navigation.settingsCategory = category }
            navigation.open(.settings)
        case "review":
            navigation.open(.unmatched)
            // 比對要幾秒才跑完，太早開佇列是空的
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { navigation.review(model.reviewQueue) }
        case "match":
            // 參數是歌名的一部分；LC_PREVIEW_QUERY 預先填入搜尋欄
            if let entry = model.playlists.library.first(where: { $0.title.contains(argument) }) {
                navigation.open(.musicRecent)
                navigation.matchLocal(entry)
            }
        case "playlist":
            let playlists = model.playlists.playlists
            if let index = Int(argument), playlists.indices.contains(index) {
                navigation.open(.playlist(playlists[index].id))
            }
        case "album":
            if let album = album(named: argument, in: model) {
                navigation.open(.albums)
                navigation.open(.album(album))
            }
        case "search":
            navigation.searchText = argument
        case "folder":
            // 隔離的假家目錄裡音樂庫根目錄不同，這裡直接取專輯的上一層
            if let index = Int(argument), model.albums.indices.contains(index) {
                model.openFolderPlaylist(for: URL(fileURLWithPath: model.albums[index].folder).deletingLastPathComponent().path)
            }
        case "organize", "merge", "export":
            guard let album = album(named: argument, in: model) else { break }
            navigation.open(.albums)
            navigation.open(.album(album))
            // 比對要幾秒才跑完，太早開看不到 Apple Music 的資料
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                switch parts[0] {
                case "organize": navigation.organizeRequest = OrganizeSheetRequest(title: album.title, tracks: album.tracks)
                case "merge": navigation.mergeRequest = AlbumMergeSheetRequest(album: album)
                default: navigation.exportRequest = ExportSheetRequest(title: album.title, albums: [album])
                }
            }
        default:
            navigation.open(.home)
        }

        navigation.showsQueue = environment["LC_PREVIEW_QUEUE"] != nil
        // 使用者直接在 Music 播的歌，參數是 trackID 或歌名的一部分
        if let song = environment["LC_PREVIEW_FOLLOW"],
           let entry = model.playlists.library.first(where: { $0.trackID == song || $0.title.contains(song) }) {
            let wave = environment["LC_PREVIEW_STREAMWAVE"]
            InertStreamTransport.previewTrack = MusicCurrentTrack(trackID: entry.trackID, title: entry.title, artist: entry.artist,
                                                                  album: entry.album, duration: entry.duration,
                                                                  position: entry.duration * (wave == "gap" ? 0.55 : 0.38), isPlaying: true)
            model.player.followMusicIfPlaying()
            navigation.showsPlayer = environment["LC_PREVIEW_PLAYER"] != nil
            if let wave { showStreamWave(wave, model: model) }
            if environment["LC_PREVIEW_SIMULATE"] != nil { model.simulateStreaming() }
        }
        if environment["LC_PREVIEW_PLAYING"] != nil,
           let playlist = model.playlists.playlists.first(where: { !$0.isSmart && !$0.entries.isEmpty }) {
            let entry = playlist.entries.first { model.match(for: $0) != nil } ?? playlist.entries[0]
            model.play(playlist, from: entry)
            if let index = Int(environment["LC_PREVIEW_JUMP"] ?? "") { model.player.jump(to: index) }
            model.player.clock.elapsed = model.player.clock.duration * 0.38
            navigation.showsPlayer = environment["LC_PREVIEW_PLAYER"] != nil
            // 量效能用，搭配 LC_PREVIEW_VULIVE=moving
            if environment["LC_PREVIEW_SIMULATE"] != nil { model.simulateStreaming() }
        }
    }
}

private struct PreviewComposite: View {
    @EnvironmentObject private var navigation: NavigationModel

    var body: some View {
        HStack(spacing: 0) {
            SidebarView()
                .padding(.top, 30)
                .frame(width: 236)
            Divider()
            VStack(spacing: 0) {
                NowPlayingBar(showsQueue: $navigation.showsQueue)
                Divider()
                FolderAccessBanner()
                HStack(spacing: 0) {
                    Group {
                        if let destination = navigation.path.last {
                            DestinationPage(destination: destination)
                        }
                        else {
                            MainPage()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if navigation.showsQueue {
                        Divider()
                        QueueView()
                            .themedBackground()
                            .frame(width: 320)
                    }
                }
            }
            .themedBackground()
        }
        .overlay {
            if navigation.showsPlayer { PlayerPage() }
            if ProcessInfo.processInfo.environment["LC_PREVIEW_SIGNAL"] != nil {
                sheet { SignalPathView() }
            }
            // 不改排序設定，那會寫進使用者的偏好設定
            if ProcessInfo.processInfo.environment["LC_PREVIEW_RATES"] != nil {
                // 每一類只取幾張，一張圖看得到所有分類
                let sample = LibraryBrowser.rateGroups(from: AlbumSortKey.title.sorted(AppModel.shared.albums)).flatMap { $0.albums.prefix(5) }
                ScrollView { AlbumRateSections(albums: sample).padding(Theme.pagePadding) }
                    .background(Color(nsColor: .windowBackgroundColor))
            }
            if ProcessInfo.processInfo.environment["LC_PREVIEW_DUPLICATES"] != nil {
                ScrollView { DuplicateList().padding(Theme.pagePadding) }
                    .background(Color(nsColor: .windowBackgroundColor))
            }
            if let request = navigation.reviewRequest {
                sheet { MatchReviewSheet(request: request) }
            }
            if UpdateManager.shared.isWindowShown {
                sheet { UpdateSheet() }
            }
            if let request = navigation.localMatchRequest {
                sheet { LocalMatchPickerSheet(request: request) }
            }
            if let request = navigation.organizeRequest {
                sheet { OrganizeSheet(request: request) }
            }
            if let request = navigation.mergeRequest {
                sheet { AlbumMergeSheet(request: request) }
            }
            if let request = navigation.exportRequest {
                sheet { ExportSheet(request: request) }
            }
        }
        .appTheme()
    }

    private func sheet<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .background(Theme.isThemed ? Theme.background : Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(radius: 24)
    }
}
#endif
