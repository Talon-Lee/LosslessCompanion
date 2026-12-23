//
//  GooeyTip.swift
//  LosslessCompanion
//
//  播放列與播放頁按鍵的提示：從按鍵的底色拉出一滴，頸部變細、斷開，再展開成浮著的提示。
//  提示開著時移到旁邊的按鍵，同一塊提示滑過去，文字在裡面換。其他地方一律用系統的 .help。
//  形狀用算的，不用模糊加門檻：邊緣銳利，每一格只是兩條路徑。
//

import AppKit
import Observation
import SwiftUI

// MARK: - 幾何

/// 圓角矩形的上緣或下緣。圓形是半徑等於半邊長的特例，所以圓鍵、長方形的鍵與提示用同一套算法
struct GooeyBox: Equatable {
    var rect: CGRect
    var radius: CGFloat

    fileprivate var corner: CGFloat { max(0, min(radius, rect.width / 2, rect.height / 2)) }

    func inset(by distance: CGFloat) -> GooeyBox {
        GooeyBox(rect: rect.insetBy(dx: distance, dy: distance), radius: max(0, radius - distance))
    }

    var path: Path { Path(roundedRect: rect, cornerRadius: corner, style: .circular) }
}

/// 一個進度值決定整個形狀。全部以「往下」計算，往上的提示由 GooeyTipFrame 上下翻轉
struct GooeyGeometry: Equatable {
    /// 按鍵自己的底色範圍
    var source: GooeyBox
    /// 停下來時的提示
    var bubble: GooeyBox
    /// 0 是完全收在按鍵裡，1 是停下來的提示
    var progress: CGFloat
    /// 頸部提早斷開：形成到一半就滑到別的按鍵
    var detach: CGFloat = 0

    /// 頸部在這裡斷開
    static let breakPoint: CGFloat = 0.6
    /// 斷開後兩邊的尖端在這裡完全收回去
    static let settlePoint: CGFloat = 0.78

    private static let seedRadius: CGFloat = 5
    /// 按鍵裡面離邊緣這麼遠就不畫，才不會蓋到圖示
    private static let rim: CGFloat = 4

    private static let dropCurve = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.3, y: 0.1), endControlPoint: UnitPoint(x: 0.25, y: 1))
    private static let widenCurve = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.3, y: 0), endControlPoint: UnitPoint(x: 0.15, y: 1))

    private static func ramp(_ value: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGFloat {
        min(1, max(0, (value - start) / (end - start)))
    }

    private static func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    private var time: CGFloat { progress.isFinite ? min(1, max(0, progress)) : 0 }

    /// 上下移動領先，寬度跟在後面
    var drop: CGFloat { CGFloat(Self.dropCurve.value(at: Self.ramp(time, 0, 0.7))) }
    var widen: CGFloat { CGFloat(Self.widenCurve.value(at: Self.ramp(time, 0.34, 1))) }
    /// 離開按鍵才有陰影，不會弄髒按鍵
    var shadow: CGFloat { UnitCurve.easeInOut.value(at: Self.ramp(time, 0.35, 0.85)) }
    var textOpacity: CGFloat { UnitCurve.easeInOut.value(at: Self.ramp(time, 0.45, 0.85)) }

    /// 頸部還剩幾成：1 是和水滴一樣粗，0 是斷開
    var neck: CGFloat {
        let closing = max(Self.ramp(time, 0, Self.breakPoint), min(1, max(0, detach)))
        // 一開始幾乎不變，越細斷得越快，和真的水滴一樣
        return 1 - closing * closing
    }

    /// 斷開後尖端還露出幾成
    var spike: CGFloat {
        guard neck <= 0 else { return 1 }
        return 1 - UnitCurve.easeOut.value(at: max(Self.ramp(time, Self.breakPoint, Self.settlePoint), Self.ramp(detach, 1, 2)))
    }

    /// 從按鍵中央垂下來的位置
    private var axis: CGFloat { source.rect.midX }

    /// 目前的水滴或提示
    var blob: GooeyBox {
        let seed = min(Self.seedRadius, source.rect.height / 4)
        let halfHeight = Self.mix(seed, bubble.rect.height / 2, drop)
        let halfWidth = Self.mix(halfHeight, bubble.rect.width / 2, widen)
        let centerY = Self.mix(source.rect.maxY - seed - 1, bubble.rect.midY, drop)
        // 展開時才往旁邊移，靠近視窗邊緣的提示一樣從按鍵正下方落下
        let centerX = Self.mix(axis, bubble.rect.midX, widen)
        return GooeyBox(rect: CGRect(x: centerX - halfWidth, y: centerY - halfHeight, width: halfWidth * 2, height: halfHeight * 2),
                        radius: Self.mix(halfHeight, bubble.radius, widen))
    }

    /// 水滴的形狀，還在按鍵裡面的部分不畫
    var blobPath: Path {
        let core = source.inset(by: Self.rim)
        let blob = blob
        guard blob.rect.minY < core.rect.maxY else { return blob.path }
        return blob.path.subtracting(core.path)
    }

    /// 按鍵與水滴之間的頸部：兩側各一段圓弧，同時和按鍵、水滴相切，所以接縫一定是平順的。
    /// 圓弧很大時兩側接近直線，是水滴的形狀；越小腰越細，兩側在中線碰到就斷開
    var neckPath: Path {
        guard time > 0, spike > 0 else { return Path() }
        let sides = sides
        var path = Path()
        if neck > 0 {
            guard let right = sides[0].fillet(neck: neck), let left = sides[1].fillet(neck: neck) else { return Path() }
            path.move(to: right.upperLap)
            path.addLine(to: right.upper)
            path.addArc(center: right.center, radius: right.radius, startAngle: right.angle(to: right.upper),
                        endAngle: right.angle(to: right.lower), clockwise: true)
            path.addLine(to: right.lowerLap)
            path.addLine(to: left.lowerLap)
            path.addLine(to: left.lower)
            path.addArc(center: left.center, radius: left.radius, startAngle: left.angle(to: left.lower),
                        endAngle: left.angle(to: left.upper), clockwise: true)
            path.addLine(to: left.upperLap)
            path.closeSubpath()
        }
        else {
            // 斷開後兩邊各剩一個尖端，圓弧越來越小，尖端就收回去
            for isUpper in [true, false] {
                guard let right = sides[0].spike(isUpper: isUpper, scale: spike), let left = sides[1].spike(isUpper: isUpper, scale: spike) else { continue }
                let (from, to) = isUpper ? (right.upper, left.upper) : (right.lower, left.lower)
                path.move(to: isUpper ? right.upperLap : right.lowerLap)
                path.addLine(to: from)
                path.addArc(center: right.center, radius: right.radius, startAngle: right.angle(to: from), endAngle: .degrees(180), clockwise: isUpper)
                path.addArc(center: left.center, radius: left.radius, startAngle: .degrees(0), endAngle: left.angle(to: to), clockwise: isUpper)
                path.addLine(to: isUpper ? left.upperLap : left.lowerLap)
                path.closeSubpath()
            }
        }
        let core = source.inset(by: Self.rim)
        return path.isEmpty || path.boundingRect.minY >= core.rect.maxY ? path : path.subtracting(core.path)
    }

    /// 頸部最細處的寬度，斷開後是 0
    var neckWidth: CGFloat {
        guard neck > 0 else { return 0 }
        return max(0, sides.compactMap { side in side.fillet(neck: neck).map { abs($0.center.x - axis) - $0.radius } }.reduce(0, +))
    }

    /// 收回去時，水滴在這個進度就整顆進到按鍵裡，畫面上只剩按鍵自己的底色
    var hiddenProgress: CGFloat {
        var low: CGFloat = 0, high = Self.breakPoint
        for _ in 0..<16 {
            let middle = (low + high) / 2
            var geometry = self
            geometry.progress = middle
            if geometry.blob.rect.maxY <= source.rect.maxY { low = middle } else { high = middle }
        }
        return low
    }

    private var sides: [Fillet.Side] {
        let blob = blob
        return [CGFloat(1), -1].map { Fillet.Side(source: source, blob: blob, axis: axis, direction: $0) }
    }
}

/// 和上下兩塊都相切的圓弧
private struct Fillet {
    let center: CGPoint
    let radius: CGFloat
    /// 碰到按鍵與碰到水滴的點
    let upper: CGPoint
    let lower: CGPoint

    /// 伸進按鍵與水滴裡面一點，接縫才不會有一條淡邊
    private static let lap: CGFloat = 2

    var upperLap: CGPoint { inward(from: upper) }
    var lowerLap: CGPoint { inward(from: lower) }

    func angle(to point: CGPoint) -> Angle { .radians(atan2(point.y - center.y, point.x - center.x)) }

    private func inward(from point: CGPoint) -> CGPoint {
        guard radius > 0 else { return point }
        let scale = Self.lap / radius
        return CGPoint(x: point.x + (point.x - center.x) * scale, y: point.y + (point.y - center.y) * scale)
    }

    /// 頸部的一側。橫向一律從 axis 往這一側量，算完再換回畫面上的位置
    struct Side {
        let source: GooeyBox
        let blob: GooeyBox
        let axis: CGFloat
        let direction: CGFloat

        /// 水滴形時圓弧比斷開前大多少
        private static let widest: CGFloat = 60
        private static let maxWaist: CGFloat = 16

        private static func bisect(_ low: CGFloat, _ high: CGFloat, _ isPast: (CGFloat) -> Bool) -> CGFloat {
            var low = low, high = high
            for _ in 0..<32 {
                let middle = (low + high) / 2
                if isPast(middle) { high = middle } else { low = middle }
            }
            return high
        }

        /// 直邊到哪裡為止；圓角的圓心也在這裡
        private func flat(_ box: GooeyBox) -> CGFloat { (box.rect.midX - axis) * direction + box.rect.width / 2 - box.corner }

        /// 沿著按鍵下緣往外 radius 的平行線走 length：先是直邊，再繞著圓角
        private func track(_ length: CGFloat, _ radius: CGFloat) -> CGPoint {
            let flat = flat(source), bottom = source.rect.maxY - source.corner, total = source.corner + radius
            guard length > flat, total > 0 else { return CGPoint(x: length, y: bottom + total) }
            let angle = (length - flat) / total
            return CGPoint(x: flat + sin(angle) * total, y: bottom + cos(angle) * total)
        }

        /// 平行線在 x 的那一點
        private func track(at x: CGFloat, _ radius: CGFloat) -> CGPoint {
            let flat = flat(source), total = source.corner + radius
            guard x > flat, total > 0 else { return track(x, radius) }
            return track(flat + asin(min(1, (x - flat) / total)) * total, radius)
        }

        /// 水滴上離這一點最近的圓角圓心（或直邊往內 corner 的地方）
        private func anchor(_ point: CGPoint) -> CGPoint {
            let center = (blob.rect.midX - axis) * direction
            let inner = CGSize(width: blob.rect.width / 2 - blob.corner, height: blob.rect.height / 2 - blob.corner)
            return CGPoint(x: min(max(point.x, center - inner.width), center + inner.width),
                           y: min(max(point.y, blob.rect.midY - inner.height), blob.rect.midY + inner.height))
        }

        /// 到水滴邊緣的距離，在裡面是負的
        private func distance(_ point: CGPoint) -> CGFloat {
            let anchor = anchor(point)
            return hypot(point.x - anchor.x, point.y - anchor.y) - blob.corner
        }

        /// 腰剛好是這個寬度的圓弧；兩塊在那裡已經疊在一起時沒有這種圓弧，回傳 0
        private func radius(waist: CGFloat) -> CGFloat {
            guard distance(track(at: waist, 0)) > 0 else { return 0 }
            func touches(_ radius: CGFloat) -> Bool { distance(track(at: waist + radius, radius)) <= radius }
            // 要的是最小的那個。圓弧再大又會碰不到（按鍵下緣是直邊或很大的圓時），所以先由小往大找到它在哪一段，再細分
            var low: CGFloat = 0, high: CGFloat = 0.5
            while !touches(high) {
                guard high < 400 else { return high }
                (low, high) = (high, high * 1.2)
            }
            return Self.bisect(low, high, touches)
        }

        func fillet(neck: CGFloat) -> Fillet? {
            // 滑到旁邊時水滴可能已經不在按鍵下面
            guard flat(blob) + blob.corner > 0 else { return nil }
            let radius = radius(waist: 0) + Self.widest * neck * neck * neck
            // 水滴整顆還在按鍵裡，沒有東西要接
            guard radius > 0.05, distance(track(0, radius)) < radius else { return nil }
            let length = Self.bisect(0, flat(source) + (source.corner + radius) * .pi / 2) { distance(track($0, radius)) >= radius }
            let center = track(length, radius)
            // 上下都是直邊時，圓弧的大小決定不了腰寬
            let limit = Self.maxWaist * neck
            guard center.x - radius > limit else { return touching(center, radius) }
            let limited = self.radius(waist: limit)
            return limited > 0.05 ? touching(track(at: limit + limited, limited), limited) : touching(center, radius)
        }

        /// 斷開後的一半：圓弧貼著中線，scale 越小尖端越短
        func spike(isUpper: Bool, scale: CGFloat) -> Fillet? {
            let radius = radius(waist: 0) * scale
            guard radius > 0.05, flat(isUpper ? source : blob) + (isUpper ? source : blob).corner > radius else { return nil }
            guard !isUpper else { return touching(track(at: radius, radius), radius) }
            // 水滴的上緣：同一段平行線，方向相反
            let over = max(0, radius - flat(blob)), total = blob.corner + radius
            return touching(CGPoint(x: radius, y: blob.rect.minY + blob.corner - max(0, total * total - over * over).squareRoot()), radius)
        }

        private func touching(_ point: CGPoint, _ radius: CGFloat) -> Fillet {
            let flat = flat(source), bottom = source.rect.maxY - source.corner
            let upper = CGPoint(x: min(point.x, flat), y: bottom), lower = anchor(point)
            func foot(_ anchor: CGPoint, _ corner: CGFloat) -> CGPoint {
                let length = max(0.001, hypot(point.x - anchor.x, point.y - anchor.y))
                return onScreen(CGPoint(x: anchor.x + (point.x - anchor.x) * corner / length, y: anchor.y + (point.y - anchor.y) * corner / length))
            }
            return Fillet(center: onScreen(point), radius: radius, upper: foot(upper, source.corner), lower: foot(lower, blob.corner))
        }

        private func onScreen(_ point: CGPoint) -> CGPoint { CGPoint(x: axis + point.x * direction, y: point.y) }
    }
}

/// 提示停在哪裡
enum GooeyPlacement {
    /// 提示與視窗邊緣的距離
    static let windowMargin: CGFloat = 8
    static let padding = CGSize(width: 10, height: 5)
    static let bubbleRadius: CGFloat = 8

    /// 放在按鍵下面；下面放不下就放上面。distance 是按鍵中心到提示近端的距離
    static func bubble(text: CGSize, source: CGRect, distance: CGFloat, in window: CGRect) -> (rect: CGRect, isAbove: Bool) {
        let size = CGSize(width: (text.width + padding.width * 2).rounded(.up), height: (text.height + padding.height * 2).rounded(.up))
        let limits = window.insetBy(dx: windowMargin, dy: windowMargin)
        let below = source.midY + distance
        let isAbove = below + size.height > limits.maxY && source.midY - distance - size.height >= limits.minY
        let y = isAbove ? source.midY - distance - size.height : below
        // 視窗比提示還窄時靠左，至少看得到開頭
        let x = max(limits.minX, min(source.midX - size.width / 2, limits.maxX - size.width))
        return (CGRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: size), isAbove)
    }
}

// MARK: - 狀態

/// 什麼時候出現、滑過去、收起來。只算時間，不碰畫面，方便測試
struct TipLogic<ID: Hashable> {
    /// 停在按鍵上多久才出現
    static var dwell: TimeInterval { 0.5 }
    /// 離開後稍等一下，跨過按鍵之間的空隙時提示不會先縮回去
    static var linger: TimeInterval { 0.07 }
    /// 收起來之後這段時間內移到別的按鍵，不用再等
    static var grace: TimeInterval { 0.3 }

    private(set) var hovered: ID?
    private(set) var shown: ID?
    /// 按過的按鍵，指標離開之前都不再提示
    private(set) var muted: ID?
    private var opensAt: TimeInterval?
    private var closesAt: TimeInterval?
    private var warmUntil = -TimeInterval.infinity

    /// 下一次需要 tick 的時間
    var deadline: TimeInterval? { opensAt ?? closesAt }

    mutating func enter(_ id: ID, at time: TimeInterval) {
        hovered = id
        if muted != id { muted = nil }
        guard muted == nil else { return }
        if shown != nil || time < warmUntil {
            shown = id
            opensAt = nil
            closesAt = nil
        }
        else {
            opensAt = time + Self.dwell
        }
    }

    /// 進到下一顆的通知可能比離開這一顆還早到，那時就不用理會
    mutating func leave(_ id: ID, at time: TimeInterval) {
        guard hovered == id else { return }
        hovered = nil
        muted = nil
        opensAt = nil
        if shown != nil { closesAt = time + Self.linger }
    }

    /// 按下、拖曳、捲動、換頁、視窗退到後面：立刻收起來，這一顆在指標離開之前都不再提示
    mutating func dismiss() {
        muted = hovered ?? muted
        shown = nil
        opensAt = nil
        closesAt = nil
        warmUntil = -.infinity
    }

    /// 按鍵從畫面上消失
    mutating func remove(_ id: ID) {
        if hovered == id { hovered = nil }
        if muted == id { muted = nil }
        if hovered == nil { opensAt = nil }
        if shown == id {
            shown = nil
            closesAt = nil
        }
    }

    mutating func tick(at time: TimeInterval) {
        if let opensAt, opensAt <= time {
            shown = hovered
            self.opensAt = nil
        }
        if let closesAt, closesAt <= time {
            shown = nil
            self.closesAt = nil
            warmUntil = closesAt + Self.grace
        }
    }
}

struct TipText: Equatable {
    static let font = NSFont.systemFont(ofSize: 12)
    static let gap: CGFloat = 8
    /// 太長就換行
    static let maxWidth: CGFloat = 300

    var title: String
    var shortcut: String?

    /// 給 VoiceOver 的提示
    var spoken: String { shortcut.map { String(localized: "\(title)（\($0)）") } ?? title }

    var size: CGSize {
        func measure(_ text: String) -> CGSize {
            (text as NSString).boundingRect(with: CGSize(width: Self.maxWidth, height: .greatestFiniteMagnitude),
                                            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: Self.font]).size
        }
        let title = measure(title)
        guard let shortcut else { return CGSize(width: ceil(title.width), height: ceil(title.height)) }
        return CGSize(width: ceil(title.width) + Self.gap + ceil(measure(shortcut).width), height: ceil(title.height))
    }
}

/// 一顆按鍵的位置與提示文字
struct TipAnchor: Equatable {
    var frame: CGRect
    var radius: CGFloat
    /// 按鍵中心到提示近端的距離。同一排的按鍵用同一個值，提示滑過去時才不會上下跳
    var distance: CGFloat
    var text: TipText
    var style = LiftedStyle.standard
    /// 比 style 的底色再深多少，和按鍵滑過時一樣
    var depth = 0.0
}

/// 畫面上的提示。所有會動的值都在這裡，動畫由 TipCenter 決定
struct TipScene {
    struct Label: Identifiable {
        let id: Int
        var text: TipText
        /// 在文字帶上的位置：指標往右移時新的字排在右邊，提示像一個往右滑的視窗
        let position: CGFloat
        /// 底色加深過的提示，快捷鍵用濃一點的字
        var isDeep = false
    }

    var source: GooeyBox
    var bubble: CGRect
    var isAbove: Bool
    var progress: CGFloat = 0
    var detach: CGFloat = 0
    var labels: [Label]
    var style = LiftedStyle.standard
    var depth = 0.0
    var offset: CGFloat = 0
    var opacity: CGFloat = 1

    /// 往上的提示：以按鍵中心上下翻轉，形狀只要算一種
    func flipped(_ rect: CGRect) -> CGRect {
        guard isAbove else { return rect }
        return CGRect(x: rect.minX, y: source.rect.midY * 2 - rect.maxY, width: rect.width, height: rect.height)
    }

    var geometry: GooeyGeometry {
        GooeyGeometry(source: source, bubble: GooeyBox(rect: flipped(bubble), radius: GooeyPlacement.bubbleRadius), progress: progress, detach: detach)
    }
}

/// 整個視窗共用一個提示
@Observable
final class TipCenter {
    /// 出現約 0.32 秒，收起來快一倍
    static let appearTime = 0.32
    static let disappearTime = 0.16
    static let appear = Animation.linear(duration: appearTime)
    static let disappear = Animation.easeOut(duration: disappearTime)
    static let glide = Animation.spring(duration: 0.28, bounce: 0)
    static let fade = Animation.easeOut(duration: 0.08)

    /// 提示正從這顆按鍵拉出來，按鍵的底色要和提示一樣
    private(set) var liftedID: UUID?
    /// 那塊底色還剩幾成。水滴一收進按鍵就開始淡，和放開按鍵一樣快
    private(set) var lift = 1.0
    private(set) var scene: TipScene?

    @ObservationIgnored private var logic = TipLogic<UUID>()
    @ObservationIgnored private var anchors = [UUID: TipAnchor]()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var keyObserver: NSObjectProtocol?
    @ObservationIgnored private var window = CGRect.zero
    @ObservationIgnored private var nextLabel = 0
    /// 每次出現或收起都換一個，舊的動畫結束時才不會清掉新的提示
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var openedAt: TimeInterval = 0
    @ObservationIgnored private var glidedAt: TimeInterval = 0
    /// 中途長回來或滑走過，進度不再照 appear 的時間走
    @ObservationIgnored private var isDetoured = false

    /// 訊號路徑面板開著時不提示
    @ObservationIgnored var isBlocked = false {
        didSet { if isBlocked, !oldValue { dismiss() } }
    }

    #if DEBUG
    /// 測試用的視窗不在前景，也不能搶走使用者的焦點
    static let ignoresKeyWindow = ProcessInfo.processInfo.environment["LC_DEBUG_DIR"] != nil
    #else
    static let ignoresKeyWindow = false
    #endif

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    deinit {
        timer?.invalidate()
        monitor.map(NSEvent.removeMonitor)
        keyObserver.map(NotificationCenter.default.removeObserver)
    }

    // MARK: 按鍵回報

    func enter(_ id: UUID, _ anchor: TipAnchor) {
        guard !isBlocked, Self.ignoresKeyWindow || NSApp.keyWindow?.canBecomeMain == true else { return }
        // 按住滑鼠拖進來的不算
        guard NSEvent.pressedMouseButtons == 0 else { return }
        anchors[id] = anchor
        watchInput()
        change { $0.enter(id, at: now) }
    }

    func leave(_ id: UUID) {
        change { $0.leave(id, at: now) }
        if logic.hovered == nil, logic.shown == nil { stopWatchingInput() }
    }

    /// 位置或文字變了，例如重複模式換了一種
    func update(_ id: UUID, _ anchor: TipAnchor) {
        guard anchors[id] != nil, anchors[id] != anchor else { return }
        anchors[id] = anchor
        guard logic.shown == id, var scene else { return }
        let placement = place(anchor)
        scene.source = GooeyBox(rect: anchor.frame, radius: anchor.radius)
        scene.bubble = placement.rect
        scene.isAbove = placement.isAbove
        scene.style = anchor.style
        scene.depth = anchor.depth
        if let last = scene.labels.indices.last {
            scene.labels[last].text = anchor.text
            scene.labels[last].isDeep = anchor.depth > 0
        }
        // 這裡是從 onChange 進來的。在那裡面開始動畫，畫面會漏掉同一輪的其他變化，所以等到下一輪
        let generation = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == generation, self.scene != nil else { return }
            withAnimation(self.reducesMotion ? nil : Self.glide) { self.scene = scene }
        }
    }

    func remove(_ id: UUID) {
        guard anchors.removeValue(forKey: id) != nil else { return }
        change { $0.remove(id) }
    }

    /// 立刻收起來：按下、捲動、換頁、視窗退到後面
    func dismiss() {
        guard logic.hovered != nil || logic.shown != nil else { return }
        let wasShown = logic.shown != nil
        logic.dismiss()
        schedule()
        if wasShown { hide(fades: true) }
    }

    func resize(to window: CGRect) {
        guard self.window != window else { return }
        self.window = window
        if scene != nil { dismiss() }
    }

    // MARK: 時間

    private func change(_ body: (inout TipLogic<UUID>) -> Void) {
        let before = logic.shown
        body(&logic)
        schedule()
        guard logic.shown != before else { return }
        if let id = logic.shown, let anchor = anchors[id] { show(id, anchor, from: before) }
        else { hide(fades: false) }
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard let deadline = logic.deadline else { return }
        let timer = Timer(timeInterval: max(0, deadline - now), repeats: false) { [weak self] _ in
            guard let self else { return }
            // 計時器可能早一點點到
            self.change { $0.tick(at: max(deadline, self.now)) }
            if self.logic.hovered == nil, self.logic.shown == nil { self.stopWatchingInput() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// 只在指標停在這些按鍵上時才聽，平常沒有成本
    private func watchInput() {
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
                self?.dismiss()
                return event
            }
        }
        if keyObserver == nil {
            keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self] _ in
                self?.dismiss()
            }
        }
    }

    private func stopWatchingInput() {
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
        keyObserver.map(NotificationCenter.default.removeObserver)
        keyObserver = nil
    }

    // MARK: 畫面

    private func place(_ anchor: TipAnchor) -> (rect: CGRect, isAbove: Bool) {
        GooeyPlacement.bubble(text: anchor.text.size, source: anchor.frame, distance: anchor.distance, in: window)
    }

    private func label(_ anchor: TipAnchor, at position: CGFloat) -> TipScene.Label {
        nextLabel += 1
        return TipScene.Label(id: nextLabel, text: anchor.text, position: position, isDeep: anchor.depth > 0)
    }

    private func show(_ id: UUID, _ anchor: TipAnchor, from previous: UUID?) {
        // 上一個提示的底色可能正淡到一半，從那裡接回來
        withAnimation(Motion.hover) {
            liftedID = id
            lift = 1
        }
        generation += 1
        let placement = place(anchor)
        let source = GooeyBox(rect: anchor.frame, radius: anchor.radius)

        // 縮回去的途中又回到同一顆按鍵：從現在的樣子長回來
        if let scene, scene.progress == 0, scene.opacity == 1, scene.source == source, scene.labels.last?.text == anchor.text {
            openedAt = now
            isDetoured = true
            withAnimation(Self.glide) { self.scene?.progress = 1 }
            return
        }
        // 還看得到上一個提示：同一塊滑過去。上下方向不同時沒有路可以滑，重新長一個
        if let scene, scene.isAbove == placement.isAbove, scene.opacity == 1 {
            glide(scene, to: anchor, source: source, bubble: placement.rect)
            return
        }
        openedAt = now
        isDetoured = false
        var scene = TipScene(source: source, bubble: placement.rect, isAbove: placement.isAbove, labels: [label(anchor, at: 0)],
                             style: anchor.style, depth: anchor.depth)
        if reducesMotion {
            scene.progress = 1
            scene.opacity = 0
            self.scene = scene
            withAnimation(Motion.hover) { self.scene?.opacity = 1 }
        }
        else {
            self.scene = scene
            withAnimation(Self.appear) { self.scene?.progress = 1 }
        }
    }

    private func glide(_ scene: TipScene, to anchor: TipAnchor, source: GooeyBox, bubble: CGRect) {
        var next = scene
        // 前一次滑動停下來之後，看不到的舊文字就不用留著
        if now - glidedAt > 0.5 { next.labels = next.labels.suffix(1) }
        next.labels = Array(next.labels.suffix(2))
        self.scene = next
        glidedAt = now
        isDetoured = true

        let last = next.labels.last?.position ?? 0
        let travel = (scene.bubble.width + bubble.width) / 2 + GooeyPlacement.padding.width
        next.labels.append(label(anchor, at: last + (bubble.midX >= scene.bubble.midX ? travel : -travel)))
        // 新的文字先放進文字帶，還在提示外面，再一起滑過去
        self.scene = next
        // 頸部還連著上一顆：讓它很快斷開，斷開之後才換到新的按鍵
        let isAttached = scene.progress < 1 || now - openedAt < Self.appearTime * GooeyGeometry.settlePoint
        next.offset = next.labels.last?.position ?? 0
        next.bubble = bubble
        next.depth = anchor.depth
        next.progress = 1
        if !isAttached { next.source = source }

        guard !reducesMotion else {
            next.source = source
            next.labels = next.labels.suffix(1)
            self.scene = next
            return
        }
        withAnimation(Self.glide) { self.scene = next }
        guard isAttached else { return }
        let generation = generation
        withAnimation(.easeOut(duration: 0.14)) {
            self.scene?.detach = 2
        } completion: { [weak self] in
            guard let self, self.generation == generation else { return }
            self.scene?.source = source
            self.scene?.detach = 0
        }
    }

    private func hide(fades: Bool) {
        generation += 1
        guard let scene else {
            liftedID = nil
            return
        }
        let generation = generation
        guard !fades, !reducesMotion, scene.detach == 0 else {
            liftedID = nil
            withAnimation(fades ? Self.fade : Motion.hover) {
                self.scene?.opacity = 0
            } completion: { [weak self] in
                guard let self, self.generation == generation else { return }
                self.scene = nil
            }
            return
        }
        withAnimation(Self.disappear) {
            self.scene?.progress = 0
        } completion: { [weak self] in
            guard let self, self.generation == generation else { return }
            self.scene = nil
        }
        // 水滴還露在外面時底色要留著，否則它會掛在空中；一收進去就接著淡，中間不停頓
        let grown = isDetoured ? 1 : min(1, (now - openedAt) / Self.appearTime)
        withAnimation(Motion.release.delay(Self.releaseDelay(scene.geometry, from: grown))) {
            lift = 0
        } completion: { [weak self] in
            guard let self, self.generation == generation else { return }
            self.liftedID = nil
        }
    }

    /// 從目前的進度往回收，多久之後水滴整顆進到按鍵裡
    static func releaseDelay(_ geometry: GooeyGeometry, from progress: CGFloat) -> TimeInterval {
        let hidden = geometry.hiddenProgress
        guard progress > hidden else { return 0 }
        return UnitCurve.easeOut.inverse.value(at: 1 - hidden / progress) * disappearTime
    }

    #if DEBUG
    /// 固定在某一格，用來輸出影格
    func debugShow(_ scene: TipScene?, lifted: UUID?, lift: Double = 1) {
        self.scene = scene
        liftedID = lifted
        self.lift = lift
    }

    /// 每一顆按鍵的位置，影格與實測時照名稱找
    @ObservationIgnored private(set) var debugAnchors = [UUID: TipAnchor]()

    var debugTitles: [String] { debugAnchors.values.map { "\($0.text.spoken) \($0.frame)" }.sorted() }

    func debugRecord(_ id: UUID, _ anchor: TipAnchor) { debugAnchors[id] = anchor }

    func debugAnchor(titled titles: [String]) -> (id: UUID, anchor: TipAnchor)? {
        debugAnchors.first { titles.contains($0.value.text.title) }.map { ($0.key, $0.value) }
    }

    func debugScene(for anchor: TipAnchor, progress: Double) -> TipScene {
        let placement = place(anchor)
        return TipScene(source: GooeyBox(rect: anchor.frame, radius: anchor.radius), bubble: placement.rect, isAbove: placement.isAbove,
                        progress: progress, labels: [TipScene.Label(id: 1, text: anchor.text, position: 0, isDeep: anchor.depth > 0)], style: anchor.style, depth: anchor.depth)
    }

    func debugGlide(from old: TipAnchor, to new: TipAnchor, amount: Double) -> TipScene {
        var scene = debugScene(for: old, progress: 1)
        let target = place(new).rect
        let travel = (scene.bubble.width + target.width) / 2 + GooeyPlacement.padding.width
        let position = target.midX >= scene.bubble.midX ? travel : -travel
        scene.labels.append(TipScene.Label(id: 2, text: new.text, position: position, isDeep: new.depth > 0))
        scene.offset = position * amount
        scene.depth += (new.depth - scene.depth) * amount
        scene.source = GooeyBox(rect: new.frame, radius: new.radius)
        var bubble = scene.bubble.animatableData, difference = target.animatableData - bubble
        difference.scale(by: amount)
        bubble += difference
        scene.bubble.animatableData = bubble
        return scene
    }
    #endif
}

// MARK: - 畫面

extension EnvironmentValues {
    /// 沒有提示層的地方（預覽、測試）是 nil，按鍵照常運作
    @Entry var tipCenter: TipCenter?
    /// 提示正從這顆按鍵拉出來
    @Entry var isTipLifted = false
    /// 播放頁的底色帶著封面的顏色，拉起來的一塊也要。其他地方是 nil，用主題的顏色
    @Entry var liftedStyle: LiftedStyle?
}

extension View {
    /// 播放列與播放頁按鍵的提示，取代 .help。要放在 .disabled 外面，停用的按鍵也要能提示。
    /// 圓形按鍵不用給 radius；distance 是按鍵中心到提示近端的距離，同一排要一樣。
    /// resting 和按鍵的 IconButtonStyle 用同一個值
    func barTip(_ title: LocalizedStringResource, shortcut: String? = nil, radius: CGFloat? = nil, distance: CGFloat = BarTip.barDistance,
                resting: Double = 0) -> some View {
        modifier(BarTip(text: TipText(title: String(localized: title), shortcut: shortcut), radius: radius, distance: distance, resting: resting))
    }

    func barTip(verbatim title: String, shortcut: String? = nil, radius: CGFloat? = nil, distance: CGFloat = BarTip.barDistance,
                resting: Double = 0) -> some View {
        modifier(BarTip(text: TipText(title: title, shortcut: shortcut), radius: radius, distance: distance, resting: resting))
    }
}

struct BarTip: ViewModifier {
    /// 播放列最大的按鍵半徑 20，再空 10 點：每一顆的提示都在同一條線上
    static let barDistance: CGFloat = 30

    let text: TipText
    let radius: CGFloat?
    let distance: CGFloat
    let resting: Double

    @Environment(\.tipCenter) private var center
    @Environment(\.isCovered) private var isCovered
    @Environment(\.liftedStyle) private var style
    @State private var id = UUID()
    @State private var frame = CGRect.zero

    private var anchor: TipAnchor {
        TipAnchor(frame: frame, radius: radius ?? min(frame.width, frame.height) / 2, distance: distance, text: text, style: style ?? .standard,
                  depth: LiftedStyle.depth(resting: resting))
    }

    func body(content: Content) -> some View {
        content
            .environment(\.isTipLifted, center?.liftedID == id)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .onHover { isInside in
                // 播放頁蓋住時底下的播放列仍收得到滑過的通知
                if isInside, !isCovered { center?.enter(id, anchor) }
                else { center?.leave(id) }
            }
            .onChange(of: anchor, initial: true) {
                center?.update(id, anchor)
                #if DEBUG
                center?.debugRecord(id, anchor)
                #endif
            }
            .onDisappear { center?.remove(id) }
            .accessibilityHint(text.spoken)
    }
}

/// 本來沒有底色的控制項，提示出來時才鋪一塊同色的底，提示才有地方拉出來
struct LiftedSurface: View {
    let radius: CGFloat
    @Environment(\.isTipLifted) private var isLifted
    @Environment(\.tipCenter) private var tips

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Theme.lifted)
            .opacity(isLifted ? tips?.lift ?? 1 : 0)
            .animation(Motion.hover, value: isLifted)
    }
}

/// 放在視窗最上層，蓋過頁面與播放頁，收不到點擊
struct GooeyTipHost: View {
    let center: TipCenter

    var body: some View {
        GeometryReader { geometry in
            let window = geometry.frame(in: .global)
            Color.clear
                .overlay(alignment: .topLeading) {
                    if let scene = center.scene {
                        GooeyTipView(scene: scene)
                            .offset(x: -window.minX, y: -window.minY)
                    }
                }
                .onChange(of: window, initial: true) { center.resize(to: window) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 某一格的樣子。會動的數值都放進 animatableData，SwiftUI 每一格重算一次形狀
struct GooeyTipView: View, Animatable {
    var scene: TipScene

    private typealias Pair = AnimatablePair
    var animatableData: AnimatablePair<AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, AnimatablePair<CGFloat, Double>>>,
                                       CGRect.AnimatableData> {
        get { Pair(Pair(Pair(scene.progress, scene.detach), Pair(scene.offset, Pair(scene.opacity, scene.depth))), scene.bubble.animatableData) }
        set {
            scene.progress = newValue.first.first.first
            scene.detach = newValue.first.first.second
            scene.offset = newValue.first.second.first
            scene.opacity = newValue.first.second.second.first
            scene.depth = newValue.first.second.second.second
            scene.bubble.animatableData = newValue.second
        }
    }

    private func flipped(_ path: Path) -> Path {
        guard scene.isAbove else { return path }
        return path.applying(CGAffineTransform(translationX: 0, y: scene.source.rect.midY * 2).scaledBy(x: 1, y: -1))
    }

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let geometry = scene.geometry
        let blob = GooeyBox(rect: scene.flipped(geometry.blob.rect), radius: geometry.blob.radius)
        ZStack(alignment: .topLeading) {
            flipped(geometry.blobPath)
                .fill(scene.style.fill)
                .overlay { flipped(geometry.blobPath).fill(Theme.ink.opacity(scene.depth)) }
                .shadow(color: .black.opacity((scheme == .dark ? 0.36 : 0.18) * geometry.shadow), radius: 7, y: 4)
            flipped(geometry.neckPath)
                .fill(scene.style.fill)
                .overlay { flipped(geometry.neckPath).fill(Theme.ink.opacity(scene.depth)) }
            labels
                .opacity(geometry.textOpacity)
                .frame(width: blob.rect.width, height: blob.rect.height)
                .mask { edgeFade(width: blob.rect.width) }
                .offset(x: blob.rect.minX, y: blob.rect.minY)
        }
        .opacity(min(1, max(0, scene.opacity)))
    }

    /// 字滑進滑出時在兩端淡掉，不會被邊緣切一刀。停下來時字在留白裡面，不受影響
    private func edgeFade(width: CGFloat) -> some View {
        let edge = min(0.5, GooeyPlacement.padding.width / max(1, width))
        return LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: edge),
                                      .init(color: .black, location: 1 - edge), .init(color: .clear, location: 1)],
                              startPoint: .leading, endPoint: .trailing)
    }

    private var labels: some View {
        ZStack {
            ForEach(scene.labels) { label in
                TipLabel(text: label.text, secondary: label.isDeep ? scene.style.deepSecondary : scene.style.secondary)
                    .offset(x: label.position - scene.offset)
                    .transition(.identity)
            }
        }
    }
}

private struct TipLabel: View {
    let text: TipText
    let secondary: Color

    var body: some View {
        HStack(spacing: TipText.gap) {
            Text(text.title)
                .foregroundStyle(Theme.solidInk)
                .fixedSize(horizontal: false, vertical: true)
            if let shortcut = text.shortcut {
                Text(shortcut)
                    .foregroundStyle(secondary)
                    .lineLimit(1)
            }
        }
        .font(.system(size: 12))
        .frame(width: text.size.width + 1, height: text.size.height)
        .fixedSize()
    }
}
