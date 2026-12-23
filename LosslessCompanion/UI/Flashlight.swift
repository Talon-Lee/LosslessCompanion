//
//  Flashlight.swift
//  LosslessCompanion
//
//  側欄、設定目錄、分段選擇與待播清單共用的選取底色。一份清單只有一塊：選到別的項目時，同一塊底色滑過去，
//  上面的光晚一點出發、慢一點到，像有人在上方拿著手電筒跟著照。滑過的底色也只有一塊，在列與列之間滑。
//
//  位置與速度任何時刻都算得出來（Glide），整段路徑排成影格交給 Core Animation：換頁時主執行緒要忙上百毫秒，
//  底色照樣在按下去的下一格就出發。靜止時沒有任何動畫，不重畫。
//

import AppKit
import SwiftUI

// MARK: - 路徑

/// 一個會動的數值。中途換目的地時，從那一刻的位置、帶著那一刻的速度接下去
struct Glide<Value: Animatable & Equatable>: Equatable {
    struct Leg: Equatable {
        var from: Value
        var velocity: Value
        var to: Value
        var beganAt: CFTimeInterval
        /// 彈簧的時間，沒有回彈。實際停下來大約是它的 1.4 倍
        var time: TimeInterval

        private var spring: Spring { Spring(duration: time, bounce: 0) }

        func value(at now: CFTimeInterval) -> Value {
            time > 0 ? spring.value(fromValue: from, toValue: to, initialVelocity: velocity, time: max(0, now - beganAt)) : to
        }

        func velocity(at now: CFTimeInterval) -> Value {
            guard time > 0 else { return Glide.zero(to) }
            return spring.velocity(fromValue: from, toValue: to, initialVelocity: velocity, time: max(0, now - beganAt))
        }

        func settlesAt(within tolerance: Double) -> CFTimeInterval {
            guard time > 0, from != to || velocity != Glide.zero(to) else { return beganAt }
            return beganAt + spring.settlingDuration(fromValue: from, toValue: to, initialVelocity: velocity, epsilon: tolerance)
        }
    }

    /// 晚一點才出發時，前一段先走完它的路，所以可能不只一段
    private(set) var legs: [Leg]

    init(_ value: Value) {
        legs = [Leg(from: value, velocity: Self.zero(value), to: value, beganAt: 0, time: 0)]
    }

    var target: Value { legs[legs.count - 1].to }

    private func leg(at now: CFTimeInterval) -> Leg { legs.last { $0.beganAt <= now } ?? legs[0] }
    func value(at now: CFTimeInterval) -> Value { leg(at: now).value(at: now) }
    func velocity(at now: CFTimeInterval) -> Value { leg(at: now).velocity(at: now) }
    func settlesAt(within tolerance: Double) -> CFTimeInterval { legs[legs.count - 1].settlesAt(within: tolerance) }

    mutating func head(to value: Value, over time: TimeInterval, after delay: TimeInterval = 0, now: CFTimeInterval) {
        let start = now + delay
        let next = Leg(from: self.value(at: start), velocity: velocity(at: start), to: value, beganAt: start, time: time)
        legs.removeAll { $0.beganAt > now }
        if legs.count > 1 { legs.removeFirst(legs.count - 1) }
        if legs.isEmpty { legs = [Leg(from: next.from, velocity: Self.zero(value), to: next.from, beganAt: 0, time: 0)] }
        legs.append(next)
    }

    mutating func jump(to value: Value) { self = Glide(value) }

    /// 目的地自己被挪開了（上面多了一列、側欄變寬）：整段路徑一起平移，不重新出發
    mutating func carry(to value: Value) {
        let delta = value.animatableData - target.animatableData
        for index in legs.indices {
            legs[index].from.animatableData += delta
            legs[index].to.animatableData += delta
        }
        legs[legs.count - 1].to = value
    }

    private static func zero(_ value: Value) -> Value {
        var value = value
        value.animatableData = .zero
        return value
    }
}

// MARK: - 數值

/// 光有多亮。白色，只在底色裡面看得到，旁邊沒有光暈
struct LightLevel: Equatable {
    /// 灑在底色上的光，最亮的地方
    var spill: CGFloat
    /// 上緣那一條細線，正中間
    var glint: CGFloat
    /// 移動時落在後面的光，靜止時沒有
    var trail: CGFloat
    /// 面板邊緣最亮的地方
    var edge: CGFloat { glint * 0.6 }
}

enum LightMotion {
    /// 底色：160 毫秒走完八成，沒有回彈
    static let pill = 0.34
    /// 光晚一點出發，慢一點到
    static let lightDelay = 0.035
    static let light = 0.46
    /// 面板邊緣的亮點最慢，三層各走各的
    static let edge = 0.5
    /// 出現與離開
    static let fadeIn = 0.16
    static let fadeOut = 0.12
    /// 列表與底部的「設定」不在同一塊面板上：底色各自留在原地淡掉與淡入，只有光走過去，
    /// 往另一邊移這麼多，另一塊的光從那個方向進來
    static let handOff: CGFloat = 40
    static let handOffDelay = 0.04
    /// 文字與圖示換色
    static let ink = Animation.easeOut(duration: 0.15)
}

// MARK: - 畫面

/// 選取底色、光與滑過的底色畫在這裡。放在項目後面，不收事件。座標從左上角算起
final class LightStage: NSView {
    struct Look: Equatable {
        enum Fill {
            case selection, segment

            /// 用到時才取，換主題時才會是新的顏色
            var color: NSColor { self == .selection ? Theme.selectionNSColor : Theme.segmentThumbNSColor }
        }

        var fill: Fill
        var radius: CGFloat = Theme.selectionRadius
        /// 光的中心離底色左緣多遠；nil 是正中間
        var focus: CGFloat?
        /// 舞台的右緣就是面板的邊
        var lightsEdge = false
        /// 光往左右、往下照到多遠
        var reach = CGSize(width: 110, height: 24)
        /// 舞台自己的圓角；有給的話，光不會照到外面
        var clip: CGFloat?

        /// 側欄與目錄：光對著圖示與文字，不是整條底色的中間
        static var row: Look { Look(fill: .selection, focus: 64) }
        /// 待播清單的列比較高，光對著封面與歌名
        static var queue: Look { Look(fill: .selection, focus: 84, reach: CGSize(width: 132, height: 36)) }
        /// 分段選擇：浮起來的一段，光在正中間
        static var segment: Look { Look(fill: .segment, radius: 6, clip: 8) }
    }

    var look: Look { didSet { if look != oldValue { recolor(); render() } } }
    /// 找得到它的清單。表格裡的舞台要替清單留意滑過、按下與重新排列
    weak var light: SelectionLight?

    private(set) var rect = Glide(CGRect.zero)
    private(set) var glow = Glide(CGPoint.zero)
    /// 面板邊緣的亮點多高
    private(set) var rim = Glide(CGFloat(0))
    private(set) var shown = Glide(CGFloat(0))
    var isShown: Bool { shown.target > 0 }
    private var isCarried = false

    private let trail = CAGradientLayer()
    private let hover = CALayer()
    /// 滑過的底色放在這裡面。選取底是半透明的主題，兩塊疊在一起會更深，所以選取底蓋到的地方把滑過的底色挖掉
    private let hoverField = CALayer()
    private let cut = CAShapeLayer()
    private let ghost = CALayer()
    private let pill = CALayer()
    private let press = CALayer()
    private let spill = CAGradientLayer()
    private let glint = CAGradientLayer()
    /// 面板的邊緣在選取的那一列旁邊亮一點
    private let edge = CAGradientLayer()

    /// 中間由畫面伺服器補
    private static let step = 1.0 / 120
    private static let tolerance = 0.1
    /// 柔邊：接近高斯，外圍沒有看得出來的邊
    private static let falloff: [(CGFloat, NSNumber)] = [(1, 0), (0.86, 0.18), (0.55, 0.38), (0.26, 0.58), (0.08, 0.79), (0, 1)]

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var allowsVibrancy: Bool { false }

    init(look: Look) {
        self.look = look
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        clipsToBounds = look.clip != nil
        if let clip = look.clip {
            layer?.cornerRadius = clip
            layer?.cornerCurve = .continuous
        }
        setAccessibilityElement(false)
        for gradient in [trail, spill] {
            gradient.type = .radial
            gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 1)
            gradient.locations = Self.falloff.map(\.1)
        }
        glint.startPoint = CGPoint(x: 0, y: 0.5)
        glint.endPoint = CGPoint(x: 1, y: 0.5)
        glint.locations = [0, 0.5, 1]
        for layer in [hover, ghost, pill, press] {
            layer.anchorPoint = .zero
            layer.cornerCurve = .continuous
        }
        pill.masksToBounds = true
        for layer in [trail, hover, ghost, pill] { layer.opacity = 0 }
        for layer in [trail, hoverField, ghost, pill] { self.layer?.addSublayer(layer) }
        hoverField.addSublayer(hover)
        cut.fillRule = .evenOdd
        edge.locations = [0, 0.5, 1]
        edge.opacity = 0
        self.layer?.addSublayer(edge)
        press.opacity = 0
        for layer in [spill, glint, press] { pill.addSublayer(layer) }
        recolor()
        themeObserver = NotificationCenter.default.addObserver(forName: Theme.didChange, object: nil, queue: nil) { [weak self] _ in self?.recolor() }
    }

    private var themeObserver: NSObjectProtocol?

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        recolor()
    }

    private var isDark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    private func recolor() {
        let level = Theme.light(isDark: isDark)
        func white(_ alpha: CGFloat) -> CGColor { CGColor(gray: 1, alpha: alpha) }
        withoutActions {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                pill.backgroundColor = look.fill.color.cgColor
                ghost.backgroundColor = look.fill.color.cgColor
                hover.backgroundColor = Theme.inkNSColor.withAlphaComponent(1).cgColor
                press.backgroundColor = Theme.inkNSColor.withAlphaComponent(Theme.rowLevel(isDark: isDark).press).cgColor
            }
            hoverField.mask = (pill.backgroundColor?.alpha ?? 1) < 1 ? cut : nil
            spill.colors = Self.falloff.map { white(level.spill * $0.0) }
            trail.colors = Self.falloff.map { white(level.trail * $0.0) }
            glint.colors = [white(0), white(level.glint), white(0)]
            edge.colors = [white(0), white(level.edge), white(0)]
            for layer in [hover, ghost, pill, press] { layer.cornerRadius = look.radius }
        }
    }

    private func withoutActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    // MARK: 選取

    private func focus(of rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + (look.focus.map { min($0, rect.width / 2) } ?? rect.width / 2), y: rect.minY)
    }

    /// 直接在那裡
    func jump(to target: CGRect) {
        rect.jump(to: target)
        glow.jump(to: focus(of: target))
        rim.jump(to: target.midY)
        shown.jump(to: 1)
        render()
    }

    /// 從現在的地方滑過去。isCarried：底色跟著清單一起捲，走動由清單做，這裡只管光落後多少
    func slide(to target: CGRect, isCarried: Bool = false, now: CFTimeInterval = CACurrentMediaTime()) {
        self.isCarried = isCarried
        rect.head(to: target, over: LightMotion.pill, now: now)
        glow.head(to: focus(of: target), over: LightMotion.light, after: LightMotion.lightDelay, now: now)
        rim.head(to: target.midY, over: LightMotion.edge, now: now)
        if shown.target < 1 { shown.head(to: 1, over: LightMotion.fadeIn, now: now) }
        render(now: now)
    }

    /// 在那裡淡入；原本看得到的那一塊在原地淡掉
    func fade(to target: CGRect, now: CFTimeInterval = CACurrentMediaTime()) {
        let alpha = shown.value(at: now)
        if alpha > 0.01 { leaveGhost(at: rect.value(at: now), alpha: alpha) }
        rect.jump(to: target)
        glow.jump(to: focus(of: target))
        rim.jump(to: target.midY)
        shown.jump(to: 0)
        shown.head(to: 1, over: LightMotion.fadeIn, now: now)
        yieldHover(to: target)
        render(now: now)
    }

    func hide(fades: Bool, now: CFTimeInterval = CACurrentMediaTime()) {
        if fades { shown.head(to: 0, over: LightMotion.fadeOut, now: now) }
        else { shown.jump(to: 0) }
        render(now: now)
    }

    /// 選到另一塊面板上的項目：底色在原地淡掉，光往那邊走。direction 是 1 往下、-1 往上
    func leave(toward direction: CGFloat, now: CFTimeInterval = CACurrentMediaTime()) {
        let away = direction * LightMotion.handOff
        glow.head(to: CGPoint(x: glow.target.x, y: glow.target.y + away), over: LightMotion.pill, now: now)
        rim.head(to: rim.target + away, over: LightMotion.pill, now: now)
        shown.head(to: 0, over: LightMotion.fadeOut, now: now)
        render(now: now)
    }

    /// 從另一塊面板過來：底色在原地淡入，光從那個方向進來
    func arrive(at target: CGRect, from direction: CGFloat, now: CFTimeInterval = CACurrentMediaTime()) {
        let home = focus(of: target), away = direction * LightMotion.handOff
        // 還沒淡完又回來，就從現在的地方回來
        if shown.value(at: now) < 0.05 || rect.target != target {
            rect.jump(to: target)
            glow.jump(to: CGPoint(x: home.x, y: home.y + away))
            rim.jump(to: target.midY + away)
            shown.jump(to: 0)
        }
        glow.head(to: home, over: LightMotion.pill, after: LightMotion.handOffDelay, now: now)
        rim.head(to: target.midY, over: LightMotion.pill, after: LightMotion.handOffDelay, now: now)
        shown.head(to: 1, over: LightMotion.fadeIn, after: LightMotion.handOffDelay, now: now)
        yieldHover(to: target, after: LightMotion.handOffDelay)
        render(now: now)
    }

    /// 底色在原地淡入時，按下的顏色跟著它一起淡掉。各淡各的，兩層加起來會先變深或先變淺，看起來像閃了一下
    private func yieldHover(to target: CGRect, after delay: TimeInterval = 0) {
        let old = (hover.presentation() ?? hover).opacity
        guard old > 0, hover.position == target.origin else { return }
        withoutActions {
            hover.opacity = 0
            hover.removeAnimation(forKey: "opacity")
            hover.add(Self.fade(from: old, to: 0, over: LightMotion.fadeIn, after: delay), forKey: "opacity")
        }
    }

    /// 項目自己移動了位置或換了寬度，底色跟著，不做動畫。滑到一半的繼續滑
    func carry(to target: CGRect) {
        guard rect.target != target else { return }
        rect.carry(to: target)
        glow.carry(to: focus(of: target))
        rim.carry(to: target.midY)
        render()
    }

    private func leaveGhost(at frame: CGRect, alpha: CGFloat) {
        withoutActions {
            ghost.position = frame.origin
            ghost.bounds.size = frame.size
            ghost.opacity = 0
            ghost.add(Self.fade(from: Float(alpha), to: 0, over: LightMotion.fadeOut), forKey: "opacity")
        }
    }

    private static func fade(from: Float, to: Float, over duration: TimeInterval, after delay: TimeInterval = 0) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animation.beginTime = CACurrentMediaTime() + delay
        // 開始之前也要是原來的樣子，否則會先閃到最後的值
        animation.fillMode = .backwards
        return animation
    }

    // MARK: 排成影格

    /// 某一刻的樣子，全部由三條路徑決定
    struct Sample: Equatable {
        var pill: CGRect
        /// 光相對於底色左上角的位置
        var spill: CGPoint
        var glow: CGPoint
        var shown: CGFloat
        /// 光還沒照到時，上緣的細線先暗著
        var glint: CGFloat
        /// 光離底色多遠就有多亮，靜止時是 0
        var trail: CGFloat
        var rim: CGFloat
    }

    func sample(at time: CFTimeInterval) -> Sample {
        var pill = rect.value(at: time), glow = self.glow.value(at: time)
        if isCarried {
            glow.y += rect.target.minY - pill.minY
            pill.origin.y = rect.target.minY
        }
        let shown = min(1, max(0, self.shown.value(at: time)))
        let home = focus(of: pill)
        let distance = hypot(glow.x - home.x, glow.y - home.y)
        return Sample(pill: pill, spill: CGPoint(x: glow.x - pill.minX, y: glow.y - pill.minY), glow: glow, shown: shown,
                      glint: 1 - MorphGeometry.ramp(distance, 1, 14), trail: shown * MorphGeometry.ramp(distance, 4, 40),
                      rim: rim.value(at: time))
    }

    var settlesAt: CFTimeInterval {
        // 沒有邊緣的光，就不必為它多跑幾格
        max(rect.settlesAt(within: Self.tolerance), glow.settlesAt(within: Self.tolerance), shown.settlesAt(within: 0.004),
            look.lightsEdge ? rim.settlesAt(within: Self.tolerance) : 0)
    }

    private func render(now: CFTimeInterval = CACurrentMediaTime()) {
        let end = settlesAt, last = sample(at: end + 1)
        let reach = look.focus == nil ? CGSize(width: max(24, last.pill.width * 0.62), height: look.reach.height) : look.reach
        withoutActions {
            for layer in [spill, trail] { layer.bounds.size = CGSize(width: reach.width * 2, height: reach.height * 2) }
            var samples = [Sample]()
            if end > now {
                let count = Int(((end - now) / Self.step).rounded(.up)) + 1
                samples = (0..<count).map { sample(at: now + (end - now) * Double($0) / Double(count - 1)) }
            }
            func set<Output: Equatable>(_ layer: CALayer, _ key: String, _ value: (Sample) -> Output, _ boxed: (Output) -> Any) {
                layer.removeAnimation(forKey: key)
                let final = value(last)
                layer.setValue(boxed(final), forKeyPath: key)
                let values = samples.map(value)
                guard values.contains(where: { $0 != final }) else { return }
                let animation = CAKeyframeAnimation(keyPath: key)
                animation.values = values.map(boxed)
                animation.beginTime = now
                animation.duration = end - now
                // 這一格的時間可能比 now 早一點點，沒有它會先閃到終點的樣子
                animation.fillMode = .backwards
                layer.add(animation, forKey: key)
            }
            set(pill, "position", { $0.pill.origin }) { NSValue(point: $0) }
            set(pill, "bounds.size", { $0.pill.size }) { NSValue(size: $0) }
            set(pill, "opacity", { $0.shown }) { $0 }
            set(press, "bounds.size", { $0.pill.size }) { NSValue(size: $0) }
            set(spill, "position", { $0.spill }) { NSValue(point: $0) }
            set(glint, "bounds.size", { CGSize(width: min(reach.width * 2, $0.pill.width), height: 1) }) { NSValue(size: $0) }
            set(glint, "position", { CGPoint(x: $0.spill.x, y: 0.5) }) { NSValue(point: $0) }
            set(glint, "opacity", { $0.glint }) { $0 }
            edge.isHidden = !look.lightsEdge
            edge.bounds.size = CGSize(width: 1, height: last.pill.height * 3)
            edge.position.x = bounds.maxX - 0.5
            if look.lightsEdge {
                set(edge, "position.y", { $0.rim }) { $0 }
                set(edge, "opacity", { $0.shown }) { $0 }
            }
            // 還在淡入的底色先不挖，按下的顏色和它各淡各的
            set(cut, "path", { $0.shown > 0.98 ? $0.pill : $0.pill.offsetBy(dx: -Self.farAway, dy: 0) }) { [look] in Self.everything(except: $0, radius: look.radius) }
            set(trail, "position", { $0.glow }) { NSValue(point: $0) }
            set(trail, "opacity", { $0.trail }) { $0 }
        }
    }

    private static let farAway: CGFloat = 100_000

    private static func everything(except rect: CGRect, radius: CGFloat) -> CGPath {
        let path = CGMutablePath(), corner = max(0.01, min(radius, rect.width / 2, rect.height / 2))
        path.addRect(CGRect(x: -farAway / 2, y: -farAway / 2, width: farAway, height: farAway))
        path.addRoundedRect(in: rect, cornerWidth: corner, cornerHeight: corner)
        return path
    }

    /// 底色再過多久完全蓋住 frame；不是往那裡去就回傳 nil
    func reaches(_ frame: CGRect, after now: CFTimeInterval = CACurrentMediaTime()) -> TimeInterval? {
        guard rect.target == frame, shown.target > 0 else { return nil }
        let steps = Int((max(0, rect.settlesAt(within: 0.5) - now) / Self.step).rounded(.up))
        let step = (0...steps).first { index in
            let pill = rect.value(at: now + Double(index) * Self.step)
            return hypot(pill.minX - frame.minX, pill.minY - frame.minY) < 1 && abs(pill.width - frame.width) < 1
        }
        return Double(step ?? steps) * Self.step
    }

    // MARK: 滑過與按下

    /// 哪一列、要不要滑過去由 HoverGroup 決定，和播放列的傳輸鍵同一套
    private let hovers = HoverGroup()
    private var tracking: NSTrackingArea?
    private var monitor: Any?
    private var scrolling: NSObjectProtocol?
    private var pressed: AnyHashable?

    /// 滑過與按下也畫在這裡：和選取同一塊底色的交接才不必等主執行緒
    var watchesPointer = false { didSet { if watchesPointer != oldValue { updateTrackingAreas(); watchPresses() } } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = nil
        guard watchesPointer else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { pointerMoved(to: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { pointerMoved(to: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { pointerMoved(to: nil) }

    /// 捲動時指標沒有動，底下已經是別的列：底色先收掉，等指標再動
    func pointerMoved(to location: NSPoint?) {
        let spot = location.flatMap { isObscured(at: $0) ? nil : light?.spot(at: convert($0, from: nil), in: self) }
        if let spot, let frame = spot.stageRect, spot.item != light?.selection {
            hovers.update(spot.id, HoverGroup.Member(frame: frame, isHovering: true, isLifted: false, isPressed: pressed == AnyHashable(spot.id)))
            showHover()
        }
        else { endHover() }
    }

    /// 自己知道有沒有滑過的列（待播清單）直接說
    func hover(_ id: AnyHashable, at frame: CGRect) {
        hovers.update(id, HoverGroup.Member(frame: frame, isHovering: true, isLifted: false, isPressed: false))
        showHover()
    }

    /// 只收自己的：指標已經到了別列，前一列晚一步才說離開
    func endHover(_ id: AnyHashable? = nil) {
        guard let owner = hovers.owner, id == nil || owner == id else { return }
        hovers.update(owner, HoverGroup.Member(frame: hovers.spot.frame, isHovering: false, isLifted: false, isPressed: false))
        showHover()
    }

    /// 搜尋欄與底部的「設定」疊在列表上面，指標在它們上面時不算滑過底下的列
    private func isObscured(at location: NSPoint) -> Bool {
        guard let table = superview as? NSTableView else { return false }
        guard let content = window?.contentView?.superview ?? window?.contentView else { return true }
        return content.hitTest(location)?.isDescendant(of: table) != true
    }

    /// 剛按下的那一項選到了：按下的顏色留到底色滑過來蓋住它，再遠都不會有一段什麼都沒亮。
    /// 先排好，主執行緒接下來要忙著換頁
    func release(_ id: AnyHashable) {
        if pressed == id { pressed = nil }
        guard hovers.owner == id else { return }
        let frame = hovers.spot.frame
        hovers.update(id, HoverGroup.Member(frame: frame, isHovering: false, isLifted: false, isPressed: false))
        showHover(fadesAfter: reaches(frame) ?? 0)
    }

    private func showHover(fadesAfter delay: TimeInterval = 0) {
        let spot = hovers.spot
        let levels = Theme.rowLevel(isDark: isDark)
        let level = Float(spot.isPressed ? levels.press : spot.isHovering ? levels.hover : 0)
        withoutActions {
            if spot.frame != .zero, hover.position != spot.frame.origin || hover.bounds.size != spot.frame.size {
                let old = (hover.presentation() ?? hover).position
                hover.position = spot.frame.origin
                hover.bounds.size = spot.frame.size
                hover.removeAnimation(forKey: "position")
                if spot.slides, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    let slide = CABasicAnimation(keyPath: "position")
                    slide.fromValue = NSValue(point: old)
                    slide.toValue = NSValue(point: spot.frame.origin)
                    slide.duration = HoverGroup.glideTime
                    slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
                    // 和選取的底色一樣，不加的話會先閃到終點
                    slide.fillMode = .backwards
                    hover.add(slide, forKey: "position")
                }
            }
            guard hover.opacity != level else { return }
            let old = (hover.presentation() ?? hover).opacity
            hover.opacity = level
            hover.removeAnimation(forKey: "opacity")
            // 碰到與按下立即出現，離開與放開才淡
            if level < old { hover.add(Self.fade(from: old, to: level, over: 0.12, after: delay), forKey: "opacity") }
        }
    }

    /// 表格在按下時就選取，放開之前都在自己的迴圈裡，所以從外面看按下，選好之後就放開
    private func watchPresses() {
        stopWatching()
        guard watchesPointer, window != nil else { return }
        if let clip = (superview as? NSTableView)?.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            scrolling = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { [weak self] _ in
                guard let self else { return }
                self.light?.scrolled(self)
            }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            self.setPressed(event.type == .leftMouseDown ? event.locationInWindow : nil)
            return event
        }
    }

    func setPressed(_ location: NSPoint?) {
        let spot = location.flatMap { isObscured(at: $0) ? nil : light?.spot(at: convert($0, from: nil), in: self) }
        guard spot != nil || pressed != nil else { return }
        pressed = spot?.id
        let pressesSelected = spot != nil && spot?.item == light?.selection
        withoutActions {
            let old = (press.presentation() ?? press).opacity
            press.opacity = pressesSelected ? 1 : 0
            press.removeAnimation(forKey: "opacity")
            if !pressesSelected, old > 0 { press.add(Self.fade(from: old, to: 0, over: 0.14), forKey: "opacity") }
        }
        if let location { pointerMoved(to: location) }
        else if let window { pointerMoved(to: window.mouseLocationOutsideOfEventStream) }
    }

    private func stopWatching() {
        monitor.map(NSEvent.removeMonitor)
        scrolling.map(NotificationCenter.default.removeObserver)
        (monitor, scrolling) = (nil, nil)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watchPresses()
    }

    deinit {
        stopWatching()
        themeObserver.map(NotificationCenter.default.removeObserver)
    }

    // MARK: 跟著項目

    override func layout() {
        super.layout()
        withoutActions { edge.position.x = bounds.maxX - 0.5 }
        light?.resolve()
    }

    #if DEBUG
    var debugHover: HoverGroup.Spot { hovers.spot }
    #endif
}

// MARK: - 清單

/// 一份清單的選取底色在哪裡、要怎麼過去。清單裡的每一項用 LightSpot 標出位置
final class SelectionLight {
    private(set) var selection: AnyHashable?
    /// 清單的右緣就是側欄面板的邊，選取的那一列旁邊亮一點
    private let lightsEdge: Bool

    init(lightsEdge: Bool = false) { self.lightsEdge = lightsEdge }

    private let spots = NSHashTable<LightSpotView>.weakObjects()
    /// 不在表格裡的項目（底部的「設定」、分段選擇）畫在這裡
    private weak var openStage: LightStage?
    /// 底色現在在哪一塊面板上、照著哪一項
    private weak var stage: LightStage?
    private weak var anchor: LightSpotView?
    private var isWaiting = false
    private var scrolledAt = -TimeInterval.infinity

    /// 鍵盤一天上百次，直接到位。選單的快捷鍵也是鍵盤
    private static var isKeyboard: Bool { Motion.isKeyboard }

    // MARK: 換選取

    /// 使用者剛按下去，內容還沒換。先把動畫送出去，之後主執行緒再忙也不影響
    func press(_ tag: AnyHashable) {
        guard tag != selection else { return }
        selection = tag
        isWaiting = false
        guard !Self.isKeyboard else { return move(slides: false) }
        move(slides: true)
        spot(for: tag).map { $0.stage?.release($0.id) }
        #if DEBUG
        let began = CACurrentMediaTime()
        defer { DebugControl.shared.log(String(format: "light sent, flush took %.1f ms", (CACurrentMediaTime() - began) * 1000)) }
        #endif
        CATransaction.flush()
    }

    /// 內容已經換了。從別的地方換頁時，等新的一頁畫完再滑，不然開頭那幾格會跳掉
    func follow(_ tag: AnyHashable?) {
        guard tag != selection else { return }
        let isFirst = selection == nil && stage == nil
        selection = tag
        if isFirst || Self.isKeyboard { return move(slides: false) }
        isWaiting = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isWaiting else { return }
            self.isWaiting = false
            self.move(slides: true)
        }
    }

    private func move(slides: Bool) {
        let old = stage, isLit = old?.isShown == true && (anchor.map { isVisible($0) } ?? false)
        let target = selection.flatMap(spot(for:))
        let reduces = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let oldFrame = anchor?.windowRect
        anchor = target
        guard let target, let stage = target.stage, let rect = target.stageRect else {
            old?.hide(fades: slides)
            return
        }
        self.stage = stage
        guard slides else {
            if old !== stage { old?.hide(fades: false) }
            return stage.jump(to: rect)
        }
        // 看不到的列不滑過去：底色會從邊緣衝出畫面
        guard isVisible(target), isLit, !reduces else {
            if old !== stage { old?.hide(fades: true) }
            return stage.fade(to: rect)
        }
        if old === stage { return stage.slide(to: rect) }
        let direction: CGFloat = (target.windowRect?.midY ?? 0) < (oldFrame?.midY ?? 0) ? 1 : -1
        old?.leave(toward: direction)
        stage.arrive(at: rect, from: -direction)
    }

    private func isVisible(_ spot: LightSpotView) -> Bool {
        guard let rect = spot.stageRect, spot.window != nil else { return false }
        guard let table = spot.table else { return true }
        return table.clearRect.insetBy(dx: 0, dy: -rect.height / 2).contains(CGPoint(x: rect.midX, y: rect.midY))
    }

    // MARK: 跟著項目

    func setNeedsResolve() {
        stage?.needsLayout = true
        for case let stage? in Set(spots.allObjects.map(\.stage)) { stage.needsLayout = true }
    }

    /// 排版時呼叫：列被重複使用、上下多了幾列、側欄變寬，都在同一格裡把底色帶過去
    func resolve() {
        guard !isWaiting else { return }
        let target = selection.flatMap(spot(for:))
        guard let target, let next = target.stage, let rect = target.stageRect else {
            if let stage, stage.isShown {
                // 捲出去的直接收掉；還看得到卻不見了（換成搜尋結果）就在原地淡掉
                stage.hide(fades: ProcessInfo.processInfo.systemUptime - scrolledAt > 0.2)
            }
            anchor = nil
            return
        }
        defer { (anchor, stage) = (target, next) }
        if next === stage, next.isShown { return next.carry(to: rect) }
        if stage !== next { stage?.hide(fades: true) }
        if stage == nil || ProcessInfo.processInfo.systemUptime - scrolledAt < 0.2 || !isVisible(target) { next.jump(to: rect) }
        else { next.fade(to: rect) }
    }

    func scrolled(_ stage: LightStage) {
        scrolledAt = ProcessInfo.processInfo.systemUptime
        stage.pointerMoved(to: nil)
    }

    // MARK: 位置

    func open(_ stage: LightStage) {
        openStage = stage
        stage.light = self
        setNeedsResolve()
    }

    func add(_ spot: LightSpotView) {
        spots.add(spot)
        setNeedsResolve()
    }

    /// 照著的那一列被挪動，同一格就跟過去
    func moved(_ spot: LightSpotView) {
        if spot === anchor, !isWaiting, let stage, stage.isShown, stage === spot.stage, let rect = spot.stageRect { stage.carry(to: rect) }
        else { setNeedsResolve() }
    }

    func remove(_ spot: LightSpotView) {
        let stage = spot.stage
        spots.remove(spot)
        stage?.needsLayout = true
        setNeedsResolve()
    }

    func spot(at point: CGPoint, in stage: LightStage) -> LightSpotView? {
        spots.allObjects.first { !$0.isLeftover && $0.stage === stage && $0.stageRect?.contains(point) == true }
    }

    private func spot(for tag: AnyHashable) -> LightSpotView? {
        spots.allObjects.first { $0.item == tag && !$0.isLeftover && $0.stage != nil }
    }

    fileprivate func stage(for spot: LightSpotView) -> LightStage? {
        // 還沒放進表格的列沒有位置
        guard let table = spot.table else { return spot.row == nil ? openStage : nil }
        if let stage = table.subviews.lazy.compactMap({ $0 as? LightStage }).first { return stage }
        var look = LightStage.Look.row
        look.lightsEdge = lightsEdge
        let stage = LightStage(look: look)
        stage.light = self
        stage.frame = table.bounds
        stage.autoresizingMask = [.width, .height]
        table.addSubview(stage, positioned: .below, relativeTo: nil)
        stage.watchesPointer = true
        return stage
    }

    #if DEBUG
    var debugStage: LightStage? { stage }
    #endif
}

private extension NSTableView {
    /// 沒有被上下固定的內容蓋住的範圍
    var clearRect: CGRect {
        guard let scrollView = enclosingScrollView else { return visibleRect }
        let clip = scrollView.contentView, insets = scrollView.contentInsets
        var rect = clip.bounds
        rect.origin.y += insets.top
        rect.size.height -= insets.top + insets.bottom
        return convert(rect, from: clip)
    }
}

/// 一項的位置。表格裡的量整列，其他的量自己
final class LightSpotView: NSView {
    let id = UUID()
    var item: AnyHashable? { didSet { if item != oldValue { light?.setNeedsResolve() } } }
    fileprivate weak var light: SelectionLight?
    private(set) weak var row: NSTableRowView?
    private var observers = [NSObjectProtocol]()

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var table: NSTableView? { row?.superview as? NSTableView }
    var stage: LightStage? { window == nil ? nil : light?.stage(for: self) }

    /// SwiftUI 把換下來的列藏在分組標題的那一列裡，等著重複使用，標記還是原來那一項。不跳過的話，底色會跑到標題上。
    /// 整個側欄收起來時也是藏著，那不算
    var isLeftover: Bool {
        guard let table else { return false }
        return isHiddenOrHasHiddenAncestor && !table.isHiddenOrHasHiddenAncestor
    }

    override func viewDidHide() {
        super.viewDidHide()
        light?.setNeedsResolve()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        light?.setNeedsResolve()
    }

    /// 底色在舞台上的範圍
    var stageRect: CGRect? {
        if let row { return row.frame.insetBy(dx: Theme.selectionInset, dy: SelectionRow.verticalInset) }
        return stage.map { convert(bounds, to: $0) }
    }

    /// 視窗座標，往上是正的
    var windowRect: CGRect? {
        guard window != nil else { return nil }
        return row.map { $0.convert($0.bounds, to: nil) } ?? convert(bounds, to: nil)
    }

    func set(_ item: AnyHashable, light: SelectionLight?) {
        if self.light !== light {
            self.light?.remove(self)
            self.light = light
            if window != nil { light?.add(self) }
        }
        self.item = item
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow == nil else { return }
        light?.remove(self)
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        row = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        row = sequence(first: self as NSView, next: \.superview).lazy.compactMap { $0 as? NSTableRowView }.first
        let moved: [NSView] = [row ?? self, superview].compactMap { $0 }
        observers = moved.map { view in
            NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: nil) { [weak self] _ in
                if let self { self.light?.moved(self) }
            }
        }
        light?.add(self)
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }
}

// MARK: - 放進畫面

extension EnvironmentValues {
    @Entry var selectionLight: SelectionLight?
}

extension View {
    /// 裡面用 LightSpot 標出的項目共用一塊選取底色，跟著 selection 走
    func selectionLight<Item: Hashable>(_ light: SelectionLight, follows selection: Item?) -> some View {
        environment(\.selectionLight, light)
            .onChange(of: selection, initial: true) { light.follow(selection.map(AnyHashable.init)) }
    }
}

/// 標出一項的位置，選到時底色就到這裡
struct LightSpot: NSViewRepresentable {
    let item: AnyHashable
    @Environment(\.selectionLight) private var light

    init(_ item: some Hashable) { self.item = AnyHashable(item) }

    func makeNSView(context: Context) -> LightSpotView { LightSpotView() }
    func updateNSView(_ view: LightSpotView, context: Context) { view.set(item, light: light) }
}

/// 位置自己算好的清單（待播清單）用這個：直接說底色該去哪裡、怎麼去
final class RowLight {
    /// slide 與 carry 的走動都由清單做，才會和列用同一個時鐘。slide 的光會落後，carry 是那一列自己被挪動，光也跟著
    enum Move { case jump, slide, fade, carry }

    private weak var stage: LightStage?
    /// 還沒放進畫面就先記著
    private var frame: CGRect?
    private(set) var width: CGFloat = 0

    fileprivate func open(_ stage: LightStage) {
        self.stage = stage
        frame.map(stage.jump)
    }

    func move(to frame: CGRect?, _ move: Move) {
        self.frame = frame
        guard let stage else { return }
        guard let frame else { return stage.hide(fades: true) }
        switch move {
        case .carry: stage.isShown ? stage.carry(to: frame) : stage.jump(to: frame)
        case .jump: stage.jump(to: frame)
        case .fade: stage.fade(to: frame)
        case .slide: canSlide ? stage.slide(to: frame, isCarried: true) : stage.fade(to: frame)
        }
    }

    /// 看得到底色才滑得過去
    var canSlide: Bool { stage?.isShown == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// 清單變寬變窄
    func resize(to width: CGFloat) {
        self.width = width
        guard var frame, frame.width != width else { return }
        frame.size.width = width
        self.frame = frame
        stage?.carry(to: frame)
    }

    func hover(_ id: AnyHashable, at frame: CGRect) { stage?.hover(id, at: frame) }
    func endHover(_ id: AnyHashable? = nil) { stage?.endHover(id) }
}

struct RowLightField: NSViewRepresentable {
    let light: RowLight
    var look = LightStage.Look.row

    func makeNSView(context: Context) -> LightStage {
        let stage = LightStage(look: look)
        light.open(stage)
        return stage
    }

    func updateNSView(_ stage: LightStage, context: Context) { stage.look = look }
}

/// 不在表格裡的項目，底色畫在這裡。放在它們的背後
struct LightField: NSViewRepresentable {
    var look = LightStage.Look.row
    /// 滑過與按下也由它畫，按鈕自己不畫
    var watchesPointer = false
    @Environment(\.selectionLight) private var light

    func makeNSView(context: Context) -> LightStage { LightStage(look: look) }

    func updateNSView(_ stage: LightStage, context: Context) {
        stage.look = look
        stage.watchesPointer = watchesPointer
        if stage.light !== light { light?.open(stage) }
    }
}
