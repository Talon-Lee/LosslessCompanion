//
//  DockMenu.swift
//  LosslessCompanion
//
//  Dock 圖示的右鍵選單，排法和 Apple Music 一樣：目前的歌、重複模式、播放控制。
//  每次打開都重新建立，反映當下的狀態；系統會自己在最後加上「顯示所有視窗」「隱藏」「結束」。
//  只呼叫播放佇列原本的指令，不碰播放引擎。
//

import AppKit

/// 選單與通知上的兩行字：歌名，以及「歌手 — 專輯」。缺的部分省略，不顯示空白或替代文字
struct TrackCaption: Equatable {
    let title: String
    let detail: String?

    init?(title: String, artist: String, album: String) {
        let parts = [artist, album].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let detail = parts.isEmpty ? nil : parts.joined(separator: " — ")
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            self.title = title
            self.detail = detail
        }
        else if let detail {
            // 沒有歌名時，第二行升上來當標題
            self.title = detail
            self.detail = nil
        }
        else {
            return nil
        }
    }

    init?(_ item: QueueItem) {
        self.init(title: item.title, artist: item.artist, album: item.album)
    }
}

/// 選單要顯示的狀態。從播放佇列讀出，測試時可以直接給
struct DockMenuState: Equatable {
    /// 閒置時是 nil，整段目前歌曲連同分隔線都不顯示
    var nowPlaying: TrackCaption?
    var status: PlaybackCoordinator.Status
    var canGoNext: Bool
    var repeatMode: RepeatMode
}

extension DockMenuState {
    init(player: PlaybackCoordinator) {
        let item = player.status == .idle ? nil : player.currentItem
        self.init(nowPlaying: item.flatMap(TrackCaption.init), status: player.status,
                  canGoNext: player.canGoNext, repeatMode: player.repeatMode)
    }
}

enum DockMenuBuilder {
    /// 很長的歌名會把選單撐得比螢幕還寬
    static let maxTitleLength = 60

    static func menu(for state: DockMenuState, actions: DockMenuActions) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        if let nowPlaying = state.nowPlaying {
            menu.addItem(label(state.status == .paused ? String(localized: "已暫停") : String(localized: "正在播放")))
            menu.addItem(label(nowPlaying.title))
            if let detail = nowPlaying.detail { menu.addItem(label(detail)) }
            menu.addItem(.separator())
            menu.addItem(command(String(localized: "前往目前歌曲"), #selector(DockMenuActions.showCurrentSong), actions))
            menu.addItem(.separator())
        }

        let repeatItem = NSMenuItem(title: String(localized: "重複"), action: nil, keyEquivalent: "")
        let repeatMenu = NSMenu()
        repeatMenu.autoenablesItems = false
        for mode in RepeatMode.allCases {
            let item = command(mode.dockTitle, #selector(DockMenuActions.setRepeatMode(_:)), actions)
            item.representedObject = mode.rawValue
            item.state = mode == state.repeatMode ? .on : .off
            repeatMenu.addItem(item)
        }
        repeatItem.submenu = repeatMenu
        menu.addItem(repeatItem)
        menu.addItem(.separator())

        // 準備中按暫停沒有作用，和播放列一樣先顯示成暫停但不能按
        let isRunning = state.status == .playing || state.status == .preparing
        menu.addItem(command(isRunning ? String(localized: "暫停") : String(localized: "播放"),
                             #selector(DockMenuActions.togglePause), actions,
                             isEnabled: state.status == .playing || state.status == .paused))
        menu.addItem(command(String(localized: "下一首"), #selector(DockMenuActions.next), actions,
                             isEnabled: state.canGoNext))
        menu.addItem(command(String(localized: "上一首"), #selector(DockMenuActions.previous), actions,
                             isEnabled: state.status != .idle))
        return menu
    }

    static func clipped(_ text: String) -> String {
        text.count > maxTitleLength ? String(text.prefix(maxTitleLength - 1)) + "…" : text
    }

    /// 灰色、不能按的說明列，和 Apple Music 的「播放中」一樣
    private static func label(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: clipped(title), action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private static func command(_ title: String, _ action: Selector, _ target: DockMenuActions,
                                isEnabled: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = target
        item.isEnabled = isEnabled
        return item
    }
}

/// 選單項目的目標。NSMenuItem 不保留 target，所以由 App delegate 持有這個物件；選單動作都在主執行緒送來
final class DockMenuActions: NSObject {
    private let player: PlaybackCoordinator
    private let navigation: NavigationModel

    init(player: PlaybackCoordinator, navigation: NavigationModel) {
        self.player = player
        self.navigation = navigation
    }

    func menu() -> NSMenu {
        DockMenuBuilder.menu(for: DockMenuState(player: player), actions: self)
    }

    @objc func togglePause() { onMain { $0.player.togglePause() } }
    @objc func next() { onMain { $0.player.next() } }
    @objc func previous() { onMain { $0.player.previous() } }

    @objc func setRepeatMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = RepeatMode(rawValue: raw) else { return }
        onMain { $0.player.repeatMode = mode }
    }

    @objc func showCurrentSong() {
        onMain {
            $0.navigation.showsPlayer = true
            MainWindow.bringForward()
        }
    }

    /// 播放佇列的狀態只在主執行緒存取
    private func onMain(_ action: @escaping (DockMenuActions) -> Void) {
        if Thread.isMainThread { action(self) }
        else { DispatchQueue.main.async { action(self) } }
    }
}

extension RepeatMode {
    /// Dock 選單「重複」子選單的選項，「關閉」在這裡是狀態不是關掉視窗，所以用自己的 key
    var dockTitle: String {
        switch self {
        case .off: return String(localized: "dock.repeat.off", defaultValue: "關閉")
        case .all: return String(localized: "dock.repeat.all", defaultValue: "全部")
        case .album: return String(localized: "dock.repeat.album", defaultValue: "專輯")
        case .one: return String(localized: "dock.repeat.one", defaultValue: "單曲")
        }
    }
}

/// 把主視窗帶到最前面。開關「關閉視窗後繼續在背景執行」打開時，視窗可能已經關掉了
enum MainWindow {
    static func bringForward() {
        // 隱藏中的 App 視窗都算不可見，要先取消隱藏才找得到
        if NSApp.isHidden { NSApp.unhide(nil) }
        if let window = NSApp.windows.first(where: { $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        else {
            requestReopen()
        }
        NSApp.activate()
    }

    /// 送出和點 Dock 圖示相同的「重新開啟」事件給自己，SwiftUI 收到後會開一個新的主視窗
    private static func requestReopen() {
        let target = NSAppleEventDescriptor(processIdentifier: ProcessInfo.processInfo.processIdentifier)
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
                                           targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        _ = try? event.sendEvent(options: [.noReply], timeout: 2)
    }
}
