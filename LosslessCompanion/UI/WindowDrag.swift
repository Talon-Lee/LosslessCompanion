//
//  WindowDrag.swift
//  LosslessCompanion
//
//  哪裡按住可以拖動視窗。標題列雖然看不見，仍然蓋著視窗最上面 52 點，那裡的任何地方都能拖動視窗，
//  播放列的上半部（音量、傳輸鍵、歌名）正好在底下。這裡只留最上面窄窄的一條，其他地方留給控制項。
//

import AppKit
import SwiftUI

enum WindowDrag {
    /// 播放列最上面可以拖動視窗的高度：面板上方的空白 8 點，再加面板的邊
    static let stripHeight: CGFloat = 12
    /// 播放頁的控制項往外多少距離以內不拖動視窗
    static let controlMargin: CGFloat = 28
}

extension View {
    /// 在這一塊與往外 margin 點以內按住拖曳時，視窗不會動。top 是最上面仍然可以拖動視窗的高度
    func holdsWindow(margin: CGFloat = 0, top: CGFloat = 0) -> some View {
        background {
            // 沒有人處理的按下會傳給標題列而開始拖動視窗，也會落到後面的 WindowDragGesture，所以這裡要接住。
            // 底下的 AppKit 視圖再把這一塊從標題列的範圍裡扣掉
            Color.clear
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0))
                .background { WindowDragShield() }
                .padding(.top, top)
                .padding(-margin)
                .accessibilityHidden(true)
        }
    }
}

/// 標題列底下的東西，系統只替收得到鍵盤焦點的 NSControl 讓出位置，按在上面才不會拖動視窗；一般的視圖不算
final class WindowDragShieldView: NSControl {
    override var mouseDownCanMoveWindow: Bool { false }
    /// 是 false 的話系統就不會讓出位置。實際上不會拿到焦點：點不到，也不在 Tab 的順序裡
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { false }
    override func isAccessibilityElement() -> Bool { false }
    /// 點擊照常交給 SwiftUI
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct WindowDragShield: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowDragShieldView { WindowDragShieldView() }
    func updateNSView(_ view: WindowDragShieldView, context: Context) {}
}
