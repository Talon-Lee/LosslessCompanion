//
//  HoverGroup.swift
//  LosslessCompanion
//
//  一排傳輸鍵共用一塊滑過的底色：指標移到旁邊的按鍵時，同一塊底色滑過去並換成那顆的大小。
//  按下的顏色與點按仍由按鍵自己畫，不等它滑到。側欄的列也用同一套規則，見 Flashlight.swift。
//

import Observation
import SwiftUI

@Observable
final class HoverGroup {
    /// 一出手就走完大半，指標停下來時底色已經在那裡
    static let slide = Animation.timingCurve(0.23, 1, 0.32, 1, duration: glideTime)
    static let glideTime = 0.14
    static let space = "hoverGroup"

    struct Member: Equatable {
        var frame: CGRect
        var isHovering: Bool
        var isLifted: Bool
        var isPressed: Bool
        /// 提示出來時底色再加深多少，見 LiftedStyle.depth
        var depth = 0.0

        var isActive: Bool { isHovering || isLifted }
    }

    /// 一次換掉整組，畫面依它決定要不要滑
    struct Spot: Equatable {
        var frame = CGRect.zero
        var isVisible = false
        /// 指標還在上面。離開之後只剩提示的那一塊，由 TipCenter.lift 決定剩幾成
        var isHovering = false
        var isLifted = false
        var isPressed = false
        var depth = 0.0
        /// 從旁邊的按鍵滑過來；剛出現時直接在那裡
        var slides = false
        /// 離開與放開才淡，出現與按下是立即的
        var fades = false
    }

    private(set) var spot = Spot()

    @ObservationIgnored private(set) var owner: AnyHashable?
    @ObservationIgnored private var ownerIsHovering = false
    /// 指標離開上一顆的時間
    @ObservationIgnored private var leftAt = -TimeInterval.infinity

    /// 離開之後這段時間內底色還看得到，移到旁邊時從那裡滑過去；再晚就直接出現在新的按鍵上
    private var slideTime: TimeInterval { spot.isLifted ? TipLogic<UUID>.linger + 0.21 : 0.12 }

    func update(_ id: AnyHashable, _ member: Member, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        var next = spot
        if owner != id {
            // 提示收起來之前，上一顆的底色還留著；真正滑過的那一顆優先
            guard member.isActive, member.isHovering || !ownerIsHovering else { return }
            next.slides = ownerIsHovering || now - leftAt < slideTime
        }
        else if spot.frame != member.frame { next.slides = false }
        if ownerIsHovering, !member.isHovering { leftAt = now }
        if member.isActive {
            owner = id
            ownerIsHovering = member.isHovering
            next.frame = member.frame
            next.depth = member.depth
        }
        else {
            owner = nil
            ownerIsHovering = false
        }
        next.fades = !member.isHovering || spot.isPressed && !member.isPressed
        next.isVisible = member.isActive
        next.isHovering = member.isHovering
        next.isLifted = member.isLifted
        next.isPressed = member.isPressed
        if next != spot { spot = next }
    }

    #if DEBUG
    static weak var debugCurrent: HoverGroup?

    /// 影格沒有真的指標，由這裡指定滑過的樣子與底色滑到哪裡
    func debugSet(isHovering: Bool, frame: CGRect? = nil) {
        spot.isHovering = isHovering
        if let frame { spot.frame = frame }
    }
    #endif
}

extension EnvironmentValues {
    /// 有值時按鍵不自己畫滑過的底色，交給這一組
    @Entry var hoverGroup: HoverGroup?
}

extension View {
    /// 裡面的圓形按鍵共用一塊滑過的底色
    func sharesHoverSurface() -> some View { modifier(SharedHoverSurface()) }
}

private struct SharedHoverSurface: ViewModifier {
    @State private var group = HoverGroup()

    func body(content: Content) -> some View {
        content
            .environment(\.hoverGroup, group)
            .background(alignment: .topLeading) { HoverSpot(group: group) }
            .coordinateSpace(.named(HoverGroup.space))
    }
}

/// 自己一個 view，底色移動時按鍵不用跟著重算。
/// 動畫都用 .animation(_:value:) 宣告：HoverGroup 是在按鍵的 onChange 裡更新的，在那裡用 withAnimation，
/// 同一輪出現的提示會停在第一格
private struct HoverSpot: View {
    let group: HoverGroup
    @Environment(\.liftedStyle) private var liftedStyle
    @Environment(\.tipCenter) private var tips

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let spot = group.spot
        let hovers = spot.isHovering && !spot.isPressed
        #if DEBUG
        let _ = HoverGroup.debugCurrent = group
        #endif
        ZStack {
            Circle()
                .fill(Theme.ink.opacity(ControlLevel.hover))
                .opacity(hovers ? 1 : 0)
                .animation(spot.fades ? Motion.hover : nil, value: hovers)
            // 提示的那一塊自己淡，不跟著滑過的底色：指標離開時底下那層已經先退掉，淡的過程才只有一塊
            Circle()
                .fill((liftedStyle ?? .standard).fill)
                .overlay { Circle().fill(Theme.ink.opacity(spot.depth)) }
                .opacity(spot.isLifted && !spot.isPressed ? tips?.lift ?? 1 : 0)
                .animation(spot.isPressed ? nil : Motion.hover, value: spot.isLifted)
                .animation(nil, value: spot.isPressed)
        }
        .frame(width: spot.frame.width, height: spot.frame.height)
        .offset(x: spot.frame.minX, y: spot.frame.minY)
        .animation(spot.slides && !reduceMotion ? HoverGroup.slide : nil, value: spot.frame)
        .accessibilityHidden(true)
    }
}
