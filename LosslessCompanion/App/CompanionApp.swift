//
//  CompanionApp.swift
//  LosslessCompanion
//

import AppKit
import Combine
import SwiftUI

/// 同一個執行檔也是獨佔輸出的輔助程序，要在 SwiftUI 啟動前判斷
@main
enum CompanionEntry {
    static func main() {
        if CommandLine.arguments.contains(BitPerfectHelper.launchFlag) {
            BitPerfectHelper.run()
        }
        if CommandLine.arguments.contains(StreamBridgeHelper.launchFlag) {
            StreamBridgeHelper.run()
        }
        if CommandLine.arguments.contains(UpdateHelper.launchFlag) {
            UpdateHelper.run()
        }
        #if DEBUG
        UpdateDebug.runFaults()
        #endif
        CompanionApp.main()
    }
}

struct CompanionApp: App {
    @NSApplicationDelegateAdaptor(CompanionDelegate.self) private var delegate

    private var model: AppModel { .shared }

    var body: some Scene {
        // 用 WindowGroup：單一 Window 場景在 App 不隨視窗結束時，關閉鈕會被停用
        WindowGroup("LosslessCompanion", id: "main") {
            RootView()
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
                // 全螢幕時工具列是獨立的不透明視窗，會蓋住貼齊頂端的播放列，要等游標移到頂端才出現
                .windowToolbarFullScreenVisibility(.onHover)
        }
        .defaultSize(width: 1280, height: 860)
        .windowStyle(.hiddenTitleBar)
        // 打開的話，按住任何沒有控制項的地方都會拖動視窗，調音量時差一點就拖走了。可以拖的地方見 WindowDrag
        .windowBackgroundDragBehavior(.disabled)
        .commands {
            SidebarCommands()
            PlayerCommands(player: model.player, navigation: model.navigation)
            // 只有一個音樂庫，開第二個視窗沒有意義
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) { UpdateMenuButton() }
            CommandGroup(replacing: .appSettings) {
                SettingsMenuButton(navigation: model.navigation)
            }
        }
    }
}

struct SettingsMenuButton: View {
    let navigation: NavigationModel

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("設定…") {
            navigation.open(.settings)
            // 關掉視窗後 App 還留在背景，這時要重新開一個；已有視窗時再開會多一個
            if !NSApp.windows.contains(where: { $0.canBecomeMain && $0.isVisible }) {
                openWindow(id: "main")
            }
            NSApp.activate()
        }
        .keyboardShortcut(",", modifiers: .command)
    }
}

final class CompanionDelegate: NSObject, NSApplicationDelegate {
    private static let minimumVisibleSize = NSSize(width: 200, height: 100)

    private var appearanceObserver: AnyCancellable?
    private var spaceMonitor: SpaceKeyMonitor?
    private var backMonitor: BackGestureMonitor?
    /// Dock 選單項目的目標，NSMenuItem 不會保留它
    private lazy var dockMenuActions = DockMenuActions(player: AppModel.shared.player, navigation: AppModel.shared.navigation)

    func applicationWillFinishLaunching(_ notification: Notification) {
        appearanceObserver = AppSettings.shared.$appearance.sink { NSApp.appearance = $0.nsAppearance }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ThemeReveal.shared.followSystem()
        if case .testing = AppRuntime.current {
            NSApp.setActivationPolicy(.prohibited)
        }
        if case .testing = AppRuntime.current {} else {
            // 響度波形與 VU 錶的資料：只讀檔案與 tap 的電平，不經過播放引擎
            LoudnessStore.shared.attach(to: AppModel.shared.player, settings: AppSettings.shared)
            StreamLoudnessStore.shared.attach(to: AppModel.shared.player, settings: AppSettings.shared,
                                              volume: AppModel.shared.musicVolume)
        }
        if AppRuntime.current.isLive {
            spaceMonitor = SpaceKeyMonitor(player: AppModel.shared.player)
            spaceMonitor?.start()
            backMonitor = BackGestureMonitor(navigation: AppModel.shared.navigation)
            backMonitor?.start()
            MusicAutomation.requestAccessIfNeeded()
            DispatchQueue.main.async(execute: bringWindowsOnScreen)
        }
        if case .testing = AppRuntime.current {} else {
            // 預覽不問通知權限，只讓 Debug 指令讀得到狀態
            TrackChangeNotifier.start(player: AppModel.shared.player, settings: AppSettings.shared,
                                      requestsAuthorization: AppRuntime.current.isLive)
        }
        if AppRuntime.current.isLive { UpdateManager.shared.start(checksAutomatically: AppSettings.shared.checksForUpdates) }
        #if DEBUG
        if case .preview = AppRuntime.current, UpdateDebug.isTesting { UpdateDebug.start(.shared) }
        DebugControl.shared.start()
        if case .preview = AppRuntime.current {
            PreviewHarness.start(model: .shared)
        }
        if ProcessInfo.processInfo.environment["LC_LIVE_SMOKE"] != nil {
            PreviewHarness.runLiveSmoke(model: .shared)
        }
        #endif
    }

    /// 記住的位置可能在已拔除的外接螢幕上，看不到視窗就無從操作
    private func bringWindowsOnScreen() {
        for window in NSApp.windows where window.canBecomeMain {
            let isReachable = NSScreen.screens.contains { screen in
                let visible = screen.visibleFrame.intersection(window.frame)
                return visible.width >= Self.minimumVisibleSize.width && visible.height >= Self.minimumVisibleSize.height
            }
            if !isReachable { window.center() }
        }
    }

    /// Dock 圖示的右鍵選單：目前的歌與播放控制，每次打開都依當下狀態重建
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        dockMenuActions.menu()
    }

    /// 取代 LosslessSwitcher 後，關掉視窗也要繼續切換取樣率，所以預設和 Apple Music 一樣留在背景
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !AppSettings.shared.keepsRunningInBackground
    }

    func applicationWillTerminate(_ notification: Notification) {
        UpdateManager.shared.applicationWillTerminate()
        AppModel.shared.prepareForTermination()
    }
}

struct PlayerCommands: Commands {
    @ObservedObject var player: PlaybackCoordinator
    @ObservedObject var navigation: NavigationModel

    var body: some Commands {
        CommandMenu("控制") {
            // 空白鍵由 SpaceKeyMonitor 處理，這裡不綁，否則輸入文字時會被選單搶走
            Button(player.status == .playing ? "暫停" : "播放") { player.togglePause() }
                .disabled(player.status == .idle)
            Button("下一首") { player.next() }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(player.status == .idle)
            Button("上一首") { player.previous() }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(player.status == .idle)
            Button("快轉 10 秒") { player.seek(by: PlaybackCoordinator.seekStep) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(player.status == .idle)
            Button("倒轉 10 秒") { player.seek(by: -PlaybackCoordinator.seekStep) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(player.status == .idle)
            Divider()
            Button(player.repeatMode.menuTitle) { player.cycleRepeatMode() }
                .keyboardShortcut("r", modifiers: .command)
            Button("前往目前歌曲") { navigation.showsPlayer = true }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(player.currentItem == nil)
            Button(navigation.showsQueue ? "隱藏佇列" : "顯示佇列") { navigation.showsQueue.toggle() }
                .keyboardShortcut("u", modifiers: [.command, .option])
            Divider()
            Button("停止") { player.stop() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(player.status == .idle)
        }
        CommandMenu("前往") {
            ForEach(Array(Self.destinations.enumerated()), id: \.offset) { offset, destination in
                Button(destination.title) { navigation.open(destination.item) }
                    .keyboardShortcut(KeyEquivalent(Character(String(offset + 1))), modifiers: .command)
            }
        }
    }

    private static let destinations: [(title: LocalizedStringKey, item: SidebarItem)] = [
        ("首頁", .home), ("歌手", .artists), ("專輯", .albums), ("歌曲", .songs), ("收件匣", .inbox),
    ]
}
