//
//  CoverFlight.swift
//  LosslessCompanion
//
//  用滑鼠打開播放頁時，播放列上的封面自己長成播放頁的封面，關上時縮回去；頁面在它周圍淡入淡出。
//  飛行途中兩端的封面都先藏起來，畫面上只有一張。用鍵盤操作或開了「減少動態效果」時只淡入淡出。
//
//  整段路徑先算好交給 Core Animation，由畫面伺服器播放：播放頁要將近 0.1 秒才排得出來，
//  主執行緒那段時間動不了，封面照樣在按下去的下一格就出發。
//

import AppKit
import Observation
import SwiftUI

@Observable
final class CoverFlight {
    /// 播放列封面的邊長
    static let barSide: CGFloat = 80
    static let barRadius: CGFloat = 11
    static let pageRadius: CGFloat = 14

    /// 一段飛行。0 在播放列，1 在播放頁。任何時刻的位置與速度都算得出來，中途折返才接得上
    struct Leg: Equatable {
        var opens: Bool
        var start: CGFloat
        var velocity: CGFloat = 0
        var beganAt: CFTimeInterval

        /// 開比關慢一點，都沒有回彈
        static let openingTime = 0.36
        static let closingTime = 0.28

        private var spring: Spring { Spring(duration: opens ? Self.openingTime : Self.closingTime, bounce: 0) }
        private var target: CGFloat { opens ? 1 : 0 }

        /// 到這裡離終點不到 0.2 點，換回頁面自己的封面時看不出來
        var duration: TimeInterval {
            spring.settlingDuration(fromValue: start, toValue: target, initialVelocity: velocity, epsilon: 0.0005)
        }

        func progress(at time: CFTimeInterval) -> CGFloat {
            let value = spring.value(fromValue: start, toValue: target, initialVelocity: velocity, time: max(0, time - beganAt))
            return min(1, max(0, value))
        }

        func velocity(at time: CFTimeInterval) -> CGFloat {
            spring.velocity(fromValue: start, toValue: target, initialVelocity: velocity, time: max(0, time - beganAt))
        }

        /// 從現在的位置、帶著現在的速度往另一邊
        func turned(opens: Bool, at time: CFTimeInterval) -> Leg {
            Leg(opens: opens, start: progress(at: time), velocity: velocity(at: time), beganAt: time)
        }
    }

    /// 折返時舊的那一段也留著：新的一段晚一點才接手，見 turnLead
    private(set) var legs = [Leg]()
    private var leg: Leg? { legs.last }
    var isFlying: Bool { !legs.isEmpty }
    /// 點播放列時指標就在封面上，起飛時帶著那個提示；關上時指標在別處，不帶。途中不變
    private(set) var carriesHint = false
    private(set) var small: NSImage?
    /// 還沒讀好也先起飛，好了再疊上去
    private(set) var large: NSImage?
    private(set) var largeArrivedAt: CFTimeInterval = 0
    var barFrame = CGRect.zero
    @ObservationIgnored var window = CGSize.zero
    /// 播放頁的封面讀取時用的大小。之後視窗變大變小，畫面上仍是那一張
    @ObservationIgnored var pageSide: CGFloat = 0
    /// 封面已經在動了才切換頁面
    @ObservationIgnored private var pendingSwitch: (() -> Void)?
    /// 中途反向時，前一段的結束通知不算數
    @ObservationIgnored private var generation = 0

    /// 折返的路徑要一兩格才送得到畫面伺服器，這段時間照原路走，接上時才不會跳
    static let turnLead = 0.035
    /// 等不到動畫開始的通知（視窗縮小了）或大圖時，最多等多久
    private static let switchTimeout = 0.05
    private static let imageTimeout = 1.0

    /// 指標移到播放列上就先把大圖準備好，起飛時就是清楚的
    func prepare(_ source: ArtworkSource) {
        let side = PlayerPage.coverFrame(in: window).width
        guard window != .zero, ArtworkStore.shared.cached(source, side: side) == nil else { return }
        Task { _ = await ArtworkStore.shared.image(for: source, side: side) }
    }

    func open(_ source: ArtworkSource, _ navigation: NavigationModel) {
        guard !navigation.showsPlayer else { return }
        let side = PlayerPage.coverFrame(in: window).width
        guard leg != nil || canFly && load(source, side: side, needsLarge: false) else {
            navigation.showsPlayer = true
            return
        }
        if leg == nil { carriesHint = true }
        fly(opens: true) { navigation.showsPlayer = true }
        if large == nil { loadLarge(source, side: side) }
    }

    func close(_ source: ArtworkSource?, _ navigation: NavigationModel) {
        // 已經在飛的，用鍵盤也是從現在的位置折返
        guard let source, leg != nil || canFly && load(source, side: pageSide, needsLarge: true) else {
            navigation.showsPlayer = false
            return
        }
        if leg == nil { carriesHint = false }
        fly(opens: false) { navigation.showsPlayer = false }
    }

    /// 飛到一半播放頁被別的方式打開或關上（⌘L、換頁）：同一張封面從現在的位置折返。
    /// 頁面這一格要重排將近 0.1 秒，等它畫完再折返，不然位置是那之前算的，封面會跳一下
    func sync(showsPlayer: Bool) {
        guard needsTurn(showsPlayer) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.needsTurn(showsPlayer) else { return }
            self.fly(opens: showsPlayer)
        }
    }

    private func needsTurn(_ opens: Bool) -> Bool {
        guard let leg else { return false }
        return leg.opens != opens && pendingSwitch == nil
    }

    /// 飛到一半換歌
    func change(to source: ArtworkSource?) {
        guard isFlying else { return }
        guard let source else { return land() }
        let side = PlayerPage.coverFrame(in: window).width, generation = generation
        Task { @MainActor [weak self] in
            let small = await ArtworkStore.shared.image(for: source, side: Self.barSide)
            let large = await ArtworkStore.shared.image(for: source, side: side)
            guard let self, self.isFlying, self.generation == generation, let small else { return }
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

    private func load(_ source: ArtworkSource, side: CGFloat, needsLarge: Bool) -> Bool {
        guard let small = ArtworkStore.shared.cached(source, side: Self.barSide) else { return false }
        let large = ArtworkStore.shared.cached(source, side: side)
        guard large != nil || !needsLarge else { return false }
        self.small = small
        self.large = large
        largeArrivedAt = 0
        return true
    }

    private func loadLarge(_ source: ArtworkSource, side: CGFloat) {
        let small = small
        Task { @MainActor [weak self] in
            let large = await ArtworkStore.shared.image(for: source, side: side)
            // 途中換過歌就不是這一張了
            guard let self, self.isFlying, self.small === small, self.large == nil else { return }
            self.largeArrivedAt = CACurrentMediaTime()
            self.large = large
        }
    }

    /// 這一格只放上封面並出發，頁面等它送到畫面伺服器之後才切換
    private func fly(opens: Bool, thenSwitch: (() -> Void)? = nil) {
        let now = CACurrentMediaTime()
        generation += 1
        let generation = generation
        if let leg {
            if let current = legs.lastIndex(where: { $0.beganAt <= now }) { legs.removeFirst(current) }
            legs.append(leg.turned(opens: opens, at: now + Self.turnLead))
        }
        else { legs = [Leg(opens: opens, start: opens ? 0 : 1, beganAt: now)] }
        pendingSwitch = thenSwitch
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.switchTimeout) { [weak self] in
            if let self, self.generation == generation { self.tookOff() }
        }
        landWhenSettled()
    }

    /// 畫面伺服器已經開始播放這一段
    fileprivate func tookOff() {
        guard let pendingSwitch else { return }
        self.pendingSwitch = nil
        #if DEBUG
        Self.debugOnTakeOff?()
        #endif
        DispatchQueue.main.async(execute: pendingSwitch)
    }

    private func landWhenSettled(retryAfter delay: TimeInterval? = nil) {
        guard let leg else { return }
        let generation = generation, wait = delay ?? leg.beganAt + leg.duration - CACurrentMediaTime()
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.generation == generation else { return }
            // 播放頁自己的封面和 large 是同一張，還沒疊好就先停在終點
            let now = CACurrentMediaTime(), isSharp = self.large != nil && now >= self.largeArrivedAt + FlightPath.sharpening
            if leg.opens, !isSharp, now - leg.beganAt < leg.duration + Self.imageTimeout {
                self.landWhenSettled(retryAfter: 0.05)
            }
            else { self.land() }
        }
    }

    private func land() {
        generation += 1
        legs = []
        small = nil
        large = nil
        if let pendingSwitch {
            self.pendingSwitch = nil
            pendingSwitch()
        }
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
                "reduce": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "flying": isFlying,
                "progress": isFlying ? legs.progress(at: CACurrentMediaTime()) : -1]
    }

    func debugLand() { land() }

    /// 只把兩端的封面藏起來，飛行中的那一張由 MotionFrames 自己畫
    func debugHold(_ source: ArtworkSource) -> Bool {
        guard load(source, side: PlayerPage.coverFrame(in: window).width, needsLarge: true) else { return false }
        legs = [Leg(opens: true, start: 0, beganAt: 0)]
        return true
    }
    #endif
}

extension [CoverFlight.Leg] {
    /// 這一刻由哪一段決定：最後一段已經開始的
    func progress(at time: CFTimeInterval) -> CGFloat { (last { $0.beganAt <= time } ?? first)?.progress(at: time) ?? 0 }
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

/// 放在播放頁上面，收不到點擊。沒有在飛時裡面是空的
struct CoverFlightHost: View {
    let flight: CoverFlight
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            let window = geometry.frame(in: .global)
            #if DEBUG
            let _ = CoverFlight.debugCurrent = flight
            #endif
            Color.clear
                .overlay {
                    if flight.isFlying, let small = flight.small {
                        FlyingCover(path: FlightPath(legs: flight.legs, bar: flight.barFrame.offsetBy(dx: -window.minX, dy: -window.minY),
                                                     page: PlayerPage.coverFrame(in: window.size), carriesHint: flight.carriesHint,
                                                     largeArrivedAt: flight.largeArrivedAt),
                                    small: small, large: flight.large, scale: displayScale) { [weak flight] in flight?.tookOff() }
                            .transition(.identity)
                    }
                }
                .onChange(of: window.size, initial: true) { flight.window = window.size }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 飛行中的樣子

/// 某一刻封面在哪裡、長什麼樣子。全部由進度決定
struct FlightPath: Equatable {
    struct Sample {
        var rect: CGRect
        /// 在播放列上只有左邊兩個角是圓的
        var leadingRadius: CGFloat
        var trailingRadius: CGFloat
        /// 投影在起點沒有，落地時和播放頁的封面一樣
        var shadow: CGFloat
        var large: CGFloat
        var hint: CGFloat

        func edge(lineWidth: CGFloat) -> CGPath {
            let inset = lineWidth / 2
            return UnevenRoundedRectangle(topLeadingRadius: max(0, leadingRadius - inset), bottomLeadingRadius: max(0, leadingRadius - inset),
                                          bottomTrailingRadius: max(0, trailingRadius - inset), topTrailingRadius: max(0, trailingRadius - inset),
                                          style: .continuous)
                .path(in: CGRect(origin: .zero, size: rect.size).insetBy(dx: inset, dy: inset)).cgPath
        }
    }

    /// 大圖晚到時用這麼久疊上去
    static let sharpening = 0.1

    var legs: [CoverFlight.Leg]
    var bar: CGRect
    var page: CGRect
    var carriesHint: Bool
    var largeArrivedAt: CFTimeInterval

    var beganAt: CFTimeInterval { legs.first?.beganAt ?? 0 }
    var duration: TimeInterval {
        max(legs.last.map { $0.beganAt + $0.duration } ?? 0, largeArrivedAt + Self.sharpening) - beganAt
    }

    func sample(at time: CFTimeInterval) -> Sample {
        let progress = legs.progress(at: time)
        return Sample(rect: MorphGeometry.mix(bar, page, progress),
                      leadingRadius: CoverFlight.barRadius + (CoverFlight.pageRadius - CoverFlight.barRadius) * progress,
                      trailingRadius: CoverFlight.pageRadius * progress, shadow: progress,
                      // 起點用播放列自己的小圖，和原本的畫面一模一樣；離開之後馬上換成大圖縮小，不會看到放大的小圖
                      large: min(MorphGeometry.ramp(progress, 0.02, 0.2), MorphGeometry.ramp(time - largeArrivedAt, 0, Self.sharpening)),
                      hint: carriesHint ? 1 - MorphGeometry.ramp(progress, 0, 0.2) : 0)
    }
}

/// 封面的圖層。會動的屬性全部排成影格交給 Core Animation，開始之後主執行緒不用再碰
final class FlyingCoverLayer {
    let root = CALayer()
    private let leading = CALayer()
    private let trailing = CALayer()
    private let small = CALayer()
    private let large = CALayer()
    private let hint = CALayer()
    private let symbol = CALayer()
    private let edge = CAShapeLayer()

    private static let edgeWidth: CGFloat = 0.5
    /// 每秒 120 格，中間由畫面伺服器補
    private static let step = 1.0 / 120

    init() {
        // 圖層的角只能一樣圓，左右各用一層裁
        for (layer, corners) in [(leading, CACornerMask([.layerMinXMinYCorner, .layerMinXMaxYCorner])),
                                 (trailing, CACornerMask([.layerMaxXMinYCorner, .layerMaxXMaxYCorner]))] {
            layer.masksToBounds = true
            layer.cornerCurve = .continuous
            layer.maskedCorners = corners
        }
        for layer in [root, leading, trailing, small, large, hint, edge] { layer.anchorPoint = .zero }
        for layer in [small, large] {
            layer.contentsGravity = .resize
            layer.minificationFilter = .trilinear
        }
        root.shadowColor = .black
        hint.backgroundColor = CGColor(gray: 0, alpha: CoverExpandHint.shade)
        edge.fillColor = nil
        edge.lineWidth = Self.edgeWidth
        root.addSublayer(leading)
        leading.addSublayer(trailing)
        for layer in [small, large, hint] { trailing.addSublayer(layer) }
        hint.addSublayer(symbol)
        root.addSublayer(edge)
    }

    func setImages(small image: NSImage, large largeImage: NSImage?, ink: CGColor, scale: CGFloat) {
        small.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        large.contents = largeImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        edge.strokeColor = ink
        edge.contentsScale = scale
        let icon = CoverExpandHint.image
        symbol.contents = icon?.layerContents(forContentsScale: scale)
        symbol.contentsScale = scale
        symbol.bounds.size = icon?.size ?? .zero
    }

    /// onStart：這一段已經送到畫面伺服器
    func fly(_ path: FlightPath, onStart: @escaping () -> Void) {
        let began = path.beganAt, duration = path.duration
        let count = max(2, Int((duration / Self.step).rounded(.up)) + 1)
        let samples = (0..<count).map { path.sample(at: began + duration * Double($0) / Double(count - 1)) }
        let last = path.sample(at: began + duration + 1)

        func set<Value>(_ layer: CALayer, _ key: String, _ value: (FlightPath.Sample) -> Value) {
            layer.setValue(value(last), forKeyPath: key)
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = samples.map(value)
            animation.beginTime = began
            animation.duration = duration
            if key == "position", layer === root { animation.delegate = Start(onStart) }
            layer.add(animation, forKey: key)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        set(root, "position") { NSValue(point: $0.rect.origin) }
        for layer in [root, leading, trailing, small, large, hint, edge] { set(layer, "bounds.size") { NSValue(size: $0.rect.size) } }
        set(symbol, "position") { NSValue(point: CGPoint(x: $0.rect.width / 2, y: $0.rect.height / 2)) }
        set(leading, "cornerRadius") { $0.leadingRadius }
        set(trailing, "cornerRadius") { $0.trailingRadius }
        set(large, "opacity") { $0.large }
        set(hint, "opacity") { $0.hint }
        set(edge, "path") { $0.edge(lineWidth: Self.edgeWidth) }
        set(root, "shadowOpacity") { 0.3 * $0.shadow }
        set(root, "shadowRadius") { 28 * $0.shadow }
        set(root, "shadowOffset") { NSValue(size: CGSize(width: 0, height: 14 * $0.shadow)) }
        CATransaction.commit()
    }

    private final class Start: NSObject, CAAnimationDelegate {
        private let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        func animationDidStart(_ animation: CAAnimation) { action() }
    }
}

private struct FlyingCover: NSViewRepresentable {
    let path: FlightPath
    let small: NSImage
    let large: NSImage?
    let scale: CGFloat
    let onStart: () -> Void

    func makeNSView(context: Context) -> Canvas { Canvas() }

    func updateNSView(_ view: Canvas, context: Context) {
        let ink = Theme.ink.opacity(0.08).resolve(in: context.environment).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if view.small !== small || view.large !== large || view.ink != ink {
            (view.small, view.large, view.ink) = (small, large, ink)
            view.cover.setImages(small: small, large: large, ink: ink, scale: scale)
        }
        // 和飛行無關的重算不能讓它重來
        if view.path != path {
            view.path = path
            view.cover.fly(path, onStart: onStart)
        }
        CATransaction.commit()
    }

    final class Canvas: NSView {
        let cover = FlyingCoverLayer()
        var path: FlightPath?
        var small: NSImage?
        var large: NSImage?
        var ink: CGColor?

        override var isFlipped: Bool { true }

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.addSublayer(cover.root)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// 滑過播放列的封面時，先說清楚點了會放大
struct CoverExpandHint: View {
    static let shade = 0.46
    private static let symbol = "arrow.up.left.and.arrow.down.right"
    private static let symbolSize: CGFloat = 15

    /// 起飛時由圖層接手畫，要和這裡一樣
    static let image: NSImage? = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: symbolSize, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white])))

    var body: some View {
        ZStack {
            Color.black.opacity(Self.shade)
            Image(systemName: Self.symbol)
                .font(.system(size: Self.symbolSize, weight: .semibold))
                .foregroundStyle(.white)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
