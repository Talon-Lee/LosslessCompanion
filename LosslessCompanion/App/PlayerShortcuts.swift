//
//  PlayerShortcuts.swift
//  LosslessCompanion
//
//  空白鍵不能交給選單：選單的按鍵等價會在文字欄位之前攔截，搜尋框、編輯表單裡就打不出空格。
//  所以改用本地按鍵監聽，輸入中就放行；選單裡的「播放／暫停」只保留給滑鼠點。
//

import AppKit

extension PlaybackCoordinator {
    static let seekStep: TimeInterval = 10

    /// 相對目前位置跳轉，範圍由 seek(to:) 夾在 0…長度
    func seek(by delta: TimeInterval) {
        seek(to: clock.elapsed + delta)
    }

    func cycleRepeatMode() {
        repeatMode = repeatMode.next
    }

    /// 「下一首」有地方可去：佇列後面還有歌、重複全部或專輯，正在播的自動播放歌曲可以請 Music 換歌，或是跟隨中由 Music 換歌。和 next() 的判斷相同
    var canGoNext: Bool {
        guard status != .idle, let currentIndex else { return false }
        return currentIndex + 1 < queue.count
            || (repeatMode == .all && !queue.isEmpty)
            || loopsAlbum
            || (currentItem?.isAutoplay == true && status == .playing)
            || isFollowingMusic
    }
}

extension RepeatMode {
    /// 選單標題顯示目前的模式
    var menuTitle: String {
        switch self {
        case .off: return String(localized: "重複：關閉")
        case .all: return String(localized: "重複：全部")
        case .album: return String(localized: "重複：專輯")
        case .one: return String(localized: "重複：單曲")
        }
    }
}

final class SpaceKeyMonitor {
    private var monitor: Any?
    private let player: PlaybackCoordinator

    init(player: PlaybackCoordinator) {
        self.player = player
    }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event) ?? event
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard event.keyCode == Self.spaceKeyCode,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock).isEmpty,
              let window = event.window, window === NSApp.keyWindow, window.canBecomeMain,
              window.attachedSheet == nil,
              !Self.consumesSpace(window.firstResponder),
              player.status != .idle else { return event }
        if !event.isARepeat { player.togglePause() }
        return nil
    }

    private static let spaceKeyCode: UInt16 = 49

    /// 正在輸入文字，或焦點在會用空白鍵觸發的控制項上
    static func consumesSpace(_ responder: NSResponder?) -> Bool {
        responder is NSText || responder is NSTextField || responder is NSButton || responder is NSTextInputClient
    }
}
