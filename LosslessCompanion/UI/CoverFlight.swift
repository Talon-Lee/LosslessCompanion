//
//  CoverFlight.swift
//  LosslessCompanion
//
//  用滑鼠打開播放頁時，播放列上的封面自己長成播放頁的封面，關上時縮回去；頁面在它周圍淡入淡出。
//  飛行途中兩端的封面都先藏起來，畫面上只有一張。大圖還沒準備好、用鍵盤操作或開了「減少動態效果」時，
//  和原本一樣只淡入淡出。
//

import AppKit
import Observation
import SwiftUI

@Observable
final class CoverFlight {
    static let opening = Animation.spring(duration: 0.36, bounce: 0)
    static let closing = Animation.spring(duration: 0.28, bounce: 0)
    /// 播放列封面的邊長
    static let barSide: CGFloat = 80
    static let barRadius: CGFloat = 11
    static let pageRadius: CGFloat = 14

    private(set) var isFlying = false
    /// 0 在播放列，1 在播放頁
    private(set) var progress: CGFloat = 0
    /// 點播放列時指標就在封面上，起飛時帶著那個提示；關上時指標在別處，不帶。途中不變
    private(set) var carriesHint = false
    private(set) var small: NSImage?
    private(set) var large: NSImage?
    var barFrame = CGRect.zero
    @ObservationIgnored var window = CGSize.zero
    /// 播放頁的封面讀取時用的大小。之後視窗變大變小，畫面上仍是那一張
    @ObservationIgnored var pageSide: CGFloat = 0
    @ObservationIgnored private var isOpening = false
    /// 中途反向時，前一段的結束通知不算數
    @ObservationIgnored private var generation = 0

    /// 指標移到播放列上就先把大圖準備好，按下去才不用等
    func prepare(_ source: ArtworkSource) {
        let side = PlayerPage.coverFrame(in: window).width
        guard window != .zero, ArtworkStore.shared.cached(source, side: side) == nil else { return }
        Task { _ = await ArtworkStore.shared.image(for: source, side: side) }
    }

    func open(_ source: ArtworkSource, _ navigation: NavigationModel) {
        guard !navigation.showsPlayer else { return }
        let side = PlayerPage.coverFrame(in: window).width
        if isFlying { fly(opening: true) }
        else if canFly, load(source, side: side) { takeOff(opening: true) }
        navigation.showsPlayer = true
    }

    func close(_ source: ArtworkSource?, _ navigation: NavigationModel) {
        if isFlying {
            fly(opening: false)
            navigation.showsPlayer = false
            return
        }
        guard let source, canFly, load(source, side: pageSide) else {
            navigation.showsPlayer = false
            return
        }
        // 播放頁要先把自己的封面藏起來再退場：同一輪就移除的話，它會帶著封面一起淡出，畫面上變成兩張
        place(opening: false)
        DispatchQueue.main.async { [weak self] in
            navigation.showsPlayer = false
            self?.fly(opening: false, afterPageSwitch: true)
        }
    }

    /// 飛到一半播放頁被別的方式打開或關上（Esc、⌘L、換頁）：同一張封面從現在的位置折返
    func sync(showsPlayer: Bool) {
        guard isFlying, isOpening != showsPlayer else { return }
        // 從 onChange 進來的，等到下一輪才能開始動畫
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isFlying, self.isOpening != showsPlayer else { return }
            self.fly(opening: showsPlayer)
        }
    }

    /// 飛到一半換歌
    func change(to source: ArtworkSource?) {
        guard isFlying else { return }
        guard let source else { return land() }
        let side = PlayerPage.coverFrame(in: window).width, generation = generation
        Task { @MainActor [weak self] in
            let small = await ArtworkStore.shared.image(for: source, side: Self.barSide)
            let large = await ArtworkStore.shared.image(for: source, side: side)
            guard let self, self.isFlying, self.generation == generation else { return }
            self.small = small
            self.large = large
        }
    }

    private var canFly: Bool {
        #if DEBUG
        if Self.debugIgnoresEvent { return barFrame != .zero && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        #endif
        // Esc 走的也是關閉按鈕，用鍵盤就不飛
        let isKeyboard = NSApp.currentEvent.map { [.keyDown, .keyUp].contains($0.type) } ?? false
        return !isKeyboard && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && barFrame != .zero
    }

    private func load(_ source: ArtworkSource, side: CGFloat) -> Bool {
        guard let small = ArtworkStore.shared.cached(source, side: Self.barSide),
              let large = ArtworkStore.shared.cached(source, side: side) else { return false }
        if self.small !== small { self.small = small }
        if self.large !== large { self.large = large }
        return true
    }

    private func takeOff(opening: Bool) {
        place(opening: opening)
        fly(opening: opening, afterPageSwitch: true)
    }

    /// 先放在起點，和原本的封面完全重疊
    private func place(opening: Bool) {
        progress = opening ? 0 : 1
        carriesHint = opening
        isOpening = opening
        isFlying = true
    }

    /// 切換頁面的那一格要重排整個視窗，比較久。等它畫完才起飛，封面才不會一開始就跳一段；已經在飛的直接折返
    private func fly(opening: Bool, afterPageSwitch: Bool = false) {
        isOpening = opening
        generation += 1
        let generation = generation
        guard !afterPageSwitch else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
                guard let self, self.generation == generation, self.isFlying else { return }
                self.fly(opening: opening)
            }
            return
        }
        #if DEBUG
        Self.debugOnTakeOff?()
        #endif
        withAnimation(opening ? Self.opening : Self.closing) {
            progress = opening ? 1 : 0
        } completion: { [weak self] in
            guard let self, self.generation == generation else { return }
            self.land()
        }
    }

    private func land() {
        generation += 1
        isFlying = false
        small = nil
        large = nil
    }

    #if DEBUG
    /// 測試的視窗不在前景，點按手勢不會觸發，由 DebugControl 直接呼叫
    static var debugIgnoresEvent = false
    static weak var debugCurrent: CoverFlight?
    static var debugOnTakeOff: (() -> Void)?

    func debugState(_ source: ArtworkSource?) -> [String: Any] {
        let side = PlayerPage.coverFrame(in: window).width
        return ["window": NSStringFromSize(window), "bar": NSStringFromRect(barFrame), "side": side, "pageSide": pageSide,
                "small": source.flatMap { ArtworkStore.shared.cached($0, side: Self.barSide) } != nil,
                "large": source.flatMap { ArtworkStore.shared.cached($0, side: side) } != nil,
                "reduce": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "flying": isFlying, "progress": progress]
    }

    func debugLand() { land() }

    func debugShow(_ source: ArtworkSource, progress: CGFloat, carriesHint: Bool) -> Bool {
        guard load(source, side: PlayerPage.coverFrame(in: window).width) else { return false }
        isFlying = true
        self.carriesHint = carriesHint
        self.progress = progress
        return true
    }
    #endif
}

extension EnvironmentValues {
    /// 沒有這一層的地方（預覽、測試）是 nil，封面照常顯示
    @Entry var coverFlight: CoverFlight?
}

extension View {
    /// 兩端的封面在飛行時藏起來。立即藏、立即回來：跟著頁面一起淡的話，會看到兩張
    func hiddenInFlight() -> some View { modifier(HiddenInFlight()) }
}

private struct HiddenInFlight: ViewModifier {
    @Environment(\.coverFlight) private var flight

    func body(content: Content) -> some View {
        let isFlying = flight?.isFlying == true
        content
            .opacity(isFlying ? 0 : 1)
            .animation(nil, value: isFlying)
    }
}

/// 放在播放頁上面，收不到點擊
struct CoverFlightHost: View {
    let flight: CoverFlight

    var body: some View {
        GeometryReader { geometry in
            let window = geometry.frame(in: .global)
            // 還沒起飛就要先讀：沒有畫面在看的值，withAnimation 不會動，結束通知會當場就來
            let progress = flight.progress
            #if DEBUG
            let _ = CoverFlight.debugCurrent = flight
            #endif
            Color.clear
                .overlay(alignment: .topLeading) {
                    if flight.isFlying, let small = flight.small, let large = flight.large {
                        FlyingCover(small: small, large: large, bar: flight.barFrame.offsetBy(dx: -window.minX, dy: -window.minY),
                                    page: PlayerPage.coverFrame(in: window.size), carriesHint: flight.carriesHint, progress: progress)
                            .transition(.identity)
                    }
                }
                .onChange(of: window.size, initial: true) { flight.window = window.size }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct FlyingCover: View, Animatable {
    let small: NSImage
    let large: NSImage
    let bar: CGRect
    let page: CGRect
    var carriesHint = false
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let progress = min(1, max(0, progress))
        let rect = MorphGeometry.mix(bar, page, progress)
        // 在播放列上只有左邊兩個角是圓的
        let leading = CoverFlight.barRadius + (CoverFlight.pageRadius - CoverFlight.barRadius) * progress
        let trailing = CoverFlight.pageRadius * progress
        let shape = UnevenRoundedRectangle(topLeadingRadius: leading, bottomLeadingRadius: leading,
                                           bottomTrailingRadius: trailing, topTrailingRadius: trailing, style: .continuous)
        ZStack {
            picture(small)
            // 起點用播放列自己的小圖，和原本的畫面一模一樣；離開之後馬上換成大圖縮小，不會看到放大的小圖
            picture(large).opacity(MorphGeometry.ramp(progress, 0.02, 0.2))
            CoverExpandHint().opacity(carriesHint ? 1 - MorphGeometry.ramp(progress, 0, 0.2) : 0)
        }
        .frame(width: rect.width, height: rect.height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.ink.opacity(0.08), lineWidth: 0.5) }
        // 先壓成一張再投影：兩張圖各投一次的話，影子會比播放頁的深一倍，落地時會跳一下
        .compositingGroup()
        .shadow(color: .black.opacity(0.3 * progress), radius: 28 * progress, y: 14 * progress)
        .offset(x: rect.minX, y: rect.minY)
        // 會動的只有進度。折返時裡面的圖不能再各自接上新的動畫，否則會留下殘影
        .transaction { $0.animation = nil }
    }

    private func picture(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
    }
}

/// 滑過播放列的封面時，先說清楚點了會放大
struct CoverExpandHint: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.46)
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
