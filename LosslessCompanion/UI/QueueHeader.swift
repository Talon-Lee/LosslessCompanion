//
//  QueueHeader.swift
//  LosslessCompanion
//
//  待播清單的標題列。按下「清除待播」後，同一塊底色往左展開成「已清除 N 首　復原」，
//  復原就在指標已經停著的地方，不用移到別處去找。
//

import SwiftUI

/// 清除與復原在同一個位置，連按兩下會按到剛換上來的那一顆，所以剛換過的一小段時間不算數
struct SwapGuard {
    static let delay: TimeInterval = 0.35

    private(set) var swappedAt: TimeInterval?

    mutating func swapped(at time: TimeInterval) { swappedAt = time }

    func accepts(at time: TimeInterval) -> Bool {
        swappedAt.map { time - $0 >= Self.delay } ?? true
    }
}

struct QueueHeader: View {
    let upcoming: Int
    /// 剛清掉、還放得回去的首數
    let cleared: Int
    let onClear: () -> Void
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text("待播清單")
                .font(.system(size: 15, weight: .bold))
                .lineLimit(1)
            Spacer(minLength: 0)
            ClearUndoControl(upcoming: upcoming, cleared: cleared, onClear: onClear, onUndo: onUndo)
        }
        // 清除鍵收起來時標題不會跟著往上跳
        .frame(minHeight: Theme.selectionHeight)
        .padding(.leading, 16)
        // 底色比文字多出 8 點，和底下的列對齊
        .padding(.trailing, 8)
        .padding(.vertical, 12)
    }
}

private struct ClearUndoControl: View {
    let upcoming: Int
    let cleared: Int
    let onClear: () -> Void
    let onUndo: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var swap = SwapGuard()
    /// 收回去的途中還要顯示原本的數字
    @State private var lastCleared = 0

    private static let opening = Animation.spring(duration: 0.28, bounce: 0)
    private static let closing = Animation.spring(duration: 0.22, bounce: 0)

    private var isOpen: Bool { cleared > 0 }
    private var animation: Animation { reduceMotion ? Motion.hover : isOpen ? Self.opening : Self.closing }

    var body: some View {
        ClearUndoMorph(progress: isOpen ? 1 : 0, isOpen: isOpen, resizes: !reduceMotion, upcoming: upcoming,
                       cleared: isOpen ? cleared : lastCleared, onClear: { perform(onClear) }, onUndo: { perform(onUndo) })
            .opacity(isOpen || upcoming > 0 ? 1 : 0)
            .animation(animation, value: isOpen)
            .animation(Motion.hover, value: upcoming > 0)
            .allowsHitTesting(isOpen || upcoming > 0)
            .accessibilityHidden(!isOpen && upcoming == 0)
            .onChange(of: cleared) { old, new in
                if new > 0 { lastCleared = new }
                guard (old > 0) != (new > 0) else { return }
                swap.swapped(at: ProcessInfo.processInfo.systemUptime)
                if new > 0 { AccessibilityNotification.Announcement(String(localized: "已清除 \(new) 首")).post() }
            }
    }

    private func perform(_ action: () -> Void) {
        guard swap.accepts(at: ProcessInfo.processInfo.systemUptime) else { return }
        action()
    }
}

extension EnvironmentValues {
    /// 輸出影格時固定在某一格
    @Entry var clearUndoProgress: CGFloat?
}

private struct ClearUndoMorph: View, Animatable {
    /// 0 是「清除待播」，1 是「已清除 N 首　復原」
    var progress: CGFloat
    let isOpen: Bool
    /// 「減少動態效果」時大小直接到位，只有字淡入淡出
    let resizes: Bool
    let upcoming: Int
    let cleared: Int
    let onClear: () -> Void
    let onUndo: () -> Void

    @Environment(\.clearUndoProgress) private var fixedProgress
    @State private var clearWidth: CGFloat = 64
    @State private var undoWidth: CGFloat = 170

    private static let overhang: CGFloat = 8
    private static let inset: CGFloat = 3

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let progress = min(1, max(0, fixedProgress ?? progress))
        let size = resizes ? progress : isOpen ? 1 : 0
        let height = Theme.selectionHeight
        let shape = RoundedRectangle(cornerRadius: Theme.selectionRadius + (height / 2 - Theme.selectionRadius) * size, style: .continuous)
        let width = clearWidth + (undoWidth - clearWidth) * size
        shape
            .fill(Theme.ink.opacity(0.07 * MorphGeometry.ramp(progress, 0, 0.25)))
            .frame(width: width, height: height)
            .overlay(alignment: .trailing) { clear.opacity(1 - MorphGeometry.ramp(progress, 0, 0.35)) }
            .overlay(alignment: .trailing) { undo(progress: progress, remaining: undoWidth - width) }
            .clipShape(shape)
    }

    private var clear: some View {
        Button("清除待播", action: onClear)
            .buttonStyle(QuietButtonStyle())
            .fixedSize()
            .help("清除接下來的 \(upcoming) 首，正在播放的歌不受影響")
            .padding(.horizontal, Self.overhang)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { clearWidth = $0 }
            .allowsHitTesting(!isOpen)
            .accessibilityHidden(isOpen)
    }

    /// remaining：底色離最後的寬度還差多少。首數貼著左緣一起走，才不會被還沒長到的邊切掉
    private func undo(progress: CGFloat, remaining: CGFloat) -> some View {
        HStack(spacing: 10) {
            Text("已清除 \(cleared) 首")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryInk)
                .monospacedDigit()
                .opacity(MorphGeometry.ramp(progress, 0.82, 0.98))
                .offset(x: remaining)
            Button("復原", action: onUndo)
                // 至少和「清除待播」一樣寬，指標停在哪裡都按得到
                .buttonStyle(InnerCapsuleStyle(minWidth: clearWidth - Self.inset * 2, inset: Self.inset))
                .opacity(MorphGeometry.ramp(progress, 0.4, 0.8))
        }
        .fixedSize()
        .padding(.leading, 12)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { undoWidth = $0 }
        .allowsHitTesting(isOpen)
        .accessibilityHidden(!isOpen)
    }
}

/// 膠囊裡面的按鈕：比外框小一圈，點擊區仍是整個高度
private struct InnerCapsuleStyle: ButtonStyle {
    let minWidth: CGFloat
    let inset: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.ink)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(minWidth: minWidth)
            .frame(height: Theme.selectionHeight - inset * 2)
            .modifier(ControlSurface(shape: Capsule(), resting: 0.07, isPressed: configuration.isPressed, hitOutset: inset))
            .modifier(PressScale(isPressed: configuration.isPressed))
    }
}
