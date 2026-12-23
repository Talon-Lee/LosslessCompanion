//
//  VUMeter.swift
//  LosslessCompanion
//
//  播放列 LCD 右側的立體聲 VU 錶。本地歌曲的資料來自預先算好的響度（LoudnessStore），
//  依播放位置取值；Apple Music 則取自 MusicProcessTap 的即時電平（LiveLevelMeter）。再套上 VU 錶的慣性。單色，只有 0 到 +3 的區段帶一點紅。
//  錶面只畫一次；每一格在動的只有指針，是轉動的圖層，SwiftUI 不參與（`VUNeedleDriver`）。
//

import AppKit
import SwiftUI

/// 0 VU 不是固定的 dBFS，而是跟著歌曲校準：歌曲大聲段落（副歌）的電平 + headroomDB。
/// 固定 -14 dBFS 時，現代流行樂副歌約 -8 到 -6 dBFS，指針整段頂在 +3 動不了
enum VUScale {
    /// 還不知道歌曲電平時（Apple Music 剛開始播）假設的大聲段落電平
    static let defaultReferenceDBFS: Float = -16
    /// 0 VU 比大聲段落高幾 dB：副歌落在 -2 VU 附近，鼓點與高潮才會碰到 0 以上
    static let headroomDB: Float = 2
    /// 校準後 0 VU 的範圍，避免很安靜或很吵的檔案把刻度推到不合理的位置
    static let zeroRange: ClosedRange<Float> = -26 ... -4
    static let minimumVU: Float = -20
    static let maximumVU: Float = 3

    static func zeroVU(forReference reference: Float) -> Float {
        min(max(reference + headroomDB, zeroRange.lowerBound), zeroRange.upperBound)
    }

    /// 線性 RMS 轉成 VU 值
    static func vu(fromLinear value: Float, zeroVU: Float) -> Float {
        guard value > 1e-6 else { return -.infinity }
        return 20 * log10f(value) - zeroVU
    }

    /// 錶面上的位置，0 是指針靜止處、1 是 +3。真的 VU 錶刻度和電壓成正比，不是 dB 等距：
    /// 0 VU 在 71%，-20 擠在最左邊，0 到 +3 的紅區佔四分之一以上
    static func fraction(forVU vu: Float) -> CGFloat {
        guard vu.isFinite else { return 0 }
        return CGFloat(powf(10, (vu - maximumVU) / 20))
    }
}

/// Apple Music 沒有整首的資料可以事先算基準，邊播邊估：比基準大聲時 4 秒追上、小聲時 40 秒才放下，
/// 大約停在響度的第 90 百分位。全 App 共用一份，換頁或換歌時不會從頭估
final class LiveReference {
    static let shared = LiveReference()

    private var referenceDB = VUScale.defaultReferenceDBFS
    private var lastDate: Date?

    func zeroVU(updatingWith levels: (left: Float, right: Float), at date: Date, isPlaying: Bool) -> Float {
        defer { lastDate = date }
        if isPlaying, let previous = lastDate {
            let elapsed = Float(max(0, min(0.1, date.timeIntervalSince(previous))))
            let power = (levels.left * levels.left + levels.right * levels.right) / 2
            if power > 1e-6 {
                let level = 10 * log10f(power)
                let timeConstant: Float = level > referenceDB ? 4 : 40
                referenceDB += (level - referenceDB) * (1 - expf(-elapsed / timeConstant))
            }
        }
        return VUScale.zeroVU(forReference: referenceDB)
    }
}

/// 兩個聲道的指針狀態。放在 @State 裡的參考型別，每個畫面推進一次，不觸發 SwiftUI 重算。
/// 用真的錶頭模型：指針是有質量的彈簧阻尼系統（二階），不是兩個低通濾波疊起來。
/// VU 規格是 300 毫秒到達 99%、過衝 1 到 1.5%：阻尼比 0.81、自然頻率 14.3 rad/s 正好符合。
/// 每個畫面的時間不一定一樣長，所以切成 2 毫秒的小步積分，掉幀時指針也不會跳
final class VUBallistics {
    private static let naturalFrequency: Float = 14.3
    private static let dampingRatio: Float = 0.81
    private static let maximumStep: Float = 0.002

    private var position: (Float, Float) = (0, 0)
    private var velocity: (Float, Float) = (0, 0)
    private var lastDate: Date?
    /// 指針現在照哪一首的 0 VU 在畫
    private(set) var zeroVU: Float?
    private var song: AnyHashable?

    /// 換了一首歌，0 VU 也跟著換：指針留在錶面上同一個位置，從那裡接下去，不會跳一下。同一首歌裡只記下來
    func calibrate(to zeroVU: Float, song: AnyHashable) {
        defer { (self.zeroVU, self.song) = (zeroVU, song) }
        guard let old = self.zeroVU, song != self.song else { return }
        let ratio = powf(10, (zeroVU - old) / 20)
        position = (position.0 * ratio, position.1 * ratio)
        velocity = (velocity.0 * ratio, velocity.1 * ratio)
    }

    /// 回傳兩個聲道指針目前代表的線性振幅
    func step(to target: (left: Float, right: Float), at date: Date) -> (left: Float, right: Float) {
        guard let previous = lastDate else {
            // 第一個畫面直接到位，歌曲中途出現時指針不必從零爬起
            lastDate = date
            position = (target.left, target.right)
            velocity = (0, 0)
            return target
        }
        var remaining = Float(max(0, min(0.1, date.timeIntervalSince(previous))))
        lastDate = date
        let omega = Self.naturalFrequency, damping = 2 * Self.dampingRatio * Self.naturalFrequency
        while remaining > 0 {
            let dt = min(Self.maximumStep, remaining)
            remaining -= dt
            velocity.0 += (omega * omega * (target.left - position.0) - damping * velocity.0) * dt
            velocity.1 += (omega * omega * (target.right - position.1) - damping * velocity.1) * dt
            position.0 += velocity.0 * dt
            position.1 += velocity.1 * dt
        }
        return (max(0, position.0), max(0, position.1))
    }

    var isAtRest: Bool {
        abs(position.0) < 1e-4 && abs(position.1) < 1e-4 && abs(velocity.0) < 1e-3 && abs(velocity.1) < 1e-3
    }

    func reset() {
        position = (0, 0)
        velocity = (0, 0)
        lastDate = nil
    }
}

enum VUSource {
    case profile(LoudnessProfile)
    case live
    /// 這首的資料還沒備妥：指針落回原位等著，錶面留在原地
    case waiting

    /// 哪一首的校準。Apple Music 全部共用一份
    var song: AnyHashable {
        switch self {
        case .profile(let profile): return profile.id
        case .live: return "live"
        case .waiting: return "waiting"
        }
    }
}

/// 指針在某一刻指在哪裡：取這一刻的電平、換算 0 VU、套上慣性。放在這裡而不是畫面裡，才測得到
final class VUMovement {
    var source = VUSource.waiting
    var reference = VUReference.perSong
    private(set) var isPlaying = false
    private var elapsed: TimeInterval = 0
    private var duration: TimeInterval = 0
    private let interpolator = PositionInterpolator()
    private let ballistics = VUBallistics()
    private var hasPosition = false

    /// 播放位置每半秒左右回報一次，中間用實際經過的時間往前推
    func report(elapsed: TimeInterval, duration: TimeInterval, isPlaying: Bool, at date: Date = Date()) {
        defer { (self.elapsed, self.duration, self.isPlaying, hasPosition) = (elapsed, duration, isPlaying, true) }
        // 暫停再繼續時舊的起點已經過時，要重設
        guard hasPosition, isPlaying == self.isPlaying else { return interpolator.anchor(elapsed, at: date) }
        guard elapsed != self.elapsed else { return }
        if isPlaying { interpolator.report(elapsed, at: date, duration: duration) }
        else { interpolator.anchor(elapsed, at: date) }
    }

    private func target(at date: Date) -> (left: Float, right: Float) {
        guard isPlaying else { return (0, 0) }
        switch source {
        case .profile(let profile): return profile.rms(at: interpolator.position(at: date, isPlaying: true, duration: duration))
        case .live: return LiveLevelMeter.levels()
        case .waiting: return (0, 0)
        }
    }

    private func zeroVU(target: (left: Float, right: Float), date: Date) -> Float {
        let calibrated: Float
        switch source {
        case .profile(let profile): calibrated = VUScale.zeroVU(forReference: profile.referenceDBFS)
        // 固定基準時也照常更新估計，切回依歌曲校準時不必從頭估
        case .live: calibrated = LiveReference.shared.zeroVU(updatingWith: target, at: date, isPlaying: isPlaying)
        case .waiting: calibrated = ballistics.zeroVU ?? VUScale.zeroVU(forReference: VUScale.defaultReferenceDBFS)
        }
        if case .fixed(let dBFS) = reference { return dBFS }
        return calibrated
    }

    /// 兩根指針離正中央幾度的弧度，順時針為正
    func angles(at date: Date) -> (left: CGFloat, right: CGFloat) {
        let target = target(at: date)
        let zero = zeroVU(target: target, date: date)
        ballistics.calibrate(to: zero, song: source.song)
        let smoothed = ballistics.step(to: target, at: date)
        return (VUDial.needleAngle(forVU: VUScale.vu(fromLinear: smoothed.left, zeroVU: zero)),
                VUDial.needleAngle(forVU: VUScale.vu(fromLinear: smoothed.right, zeroVU: zero)))
    }

    /// 停播而且指針已經落回原位，不必再算下一格
    var isAtRest: Bool { !isPlaying && ballistics.isAtRest }
}

struct StereoVUMeter: View {
    let source: VUSource
    /// 錶面直接用這個倍率畫，不用 scaleEffect 放大，放大後的線條和字才會清楚
    var scale: CGFloat = 1
    var reference: VUReference = .perSong

    @State private var driver = VUNeedleDriver()

    static let faceSize = CGSize(width: 124, height: 68)
    static let gap: CGFloat = 6
    static let size = CGSize(width: faceSize.width * 2 + gap, height: faceSize.height)

    var body: some View {
        HStack(spacing: Self.gap * scale) {
            face("L", channel: 0)
            face("R", channel: 1)
        }
        .overlay {
            HStack(spacing: Self.gap * scale) {
                edge
                edge
            }
        }
        .frame(width: Self.size.width * scale, height: Self.size.height * scale)
        .accessibilityHidden(true)
    }

    /// 指針壓在刻度字上面。兩根各有自己的 view，和錶面一起對齊像素，才不會差半個點
    private func face(_ label: String, channel: Int) -> some View {
        VUFace(label: label, referenceLabel: reference.faceLabel, scale: scale)
            .overlay { VUNeedle(driver: driver, channel: channel, source: source, reference: reference, scale: scale) }
    }

    /// 和中央面板同一個光源：下緣比上緣深一點
    private var edge: some View {
        RoundedRectangle(cornerRadius: 5 * scale)
            .strokeBorder(LinearGradient(colors: [Theme.ink.opacity(0.06), Theme.ink.opacity(0.14)], startPoint: .top, endPoint: .bottom),
                          lineWidth: 0.5)
            .allowsHitTesting(false)
    }
}

/// 錶面與指針共用的幾何，單位是還沒乘上倍率的點
enum VUDial {
    static let sweep = 40.0
    /// 轉軸在錶面下緣以下這麼遠
    static let pivotDepth: CGFloat = 24
    /// 刻度弧線離錶面上緣
    static let arcInset: CGFloat = 11
    static let needleStart: CGFloat = 22
    /// 針尖比刻度弧線多出一點
    static let needleOvershoot: CGFloat = 1
    static let needleWidth: CGFloat = 1.6
    /// 淡淡的影子讓指針浮在錶面上，光從正上方來，影子只往下
    static let shadowDrop: CGFloat = 1.1

    /// 高度用實際畫出來的：放大後不是整數，系統會對齊像素，錶面和指針要跟著同一個數字才對得上
    static func radius(height: CGFloat, scale: CGFloat) -> CGFloat { height + (pivotDepth - arcInset) * scale }

    static func angle(fraction: CGFloat) -> CGFloat { (fraction * 2 - 1) * sweep * .pi / 180 }

    /// 靜止時停在 -20 左邊一點，過載時只略超出 +3，像真的錶針碰到止檔
    static func needleAngle(forVU vu: Float) -> CGFloat { angle(fraction: min(1.03, VUScale.fraction(forVU: vu))) }
}

/// 把時鐘與播放狀態交給指針。位置更新時只有這裡重算，錶面不跟著重畫
private struct VUNeedle: View {
    let driver: VUNeedleDriver
    let channel: Int
    let source: VUSource
    let reference: VUReference
    let scale: CGFloat

    @EnvironmentObject private var clock: PlaybackClock
    @EnvironmentObject private var player: PlaybackCoordinator

    var body: some View {
        VUNeedleLayer(driver: driver, channel: channel, source: source, reference: reference, scale: scale, ink: Theme.ink,
                      elapsed: clock.elapsed, duration: clock.duration, isPlaying: player.status == .playing)
            .allowsHitTesting(false)
    }
}

private struct VUNeedleLayer: NSViewRepresentable {
    let driver: VUNeedleDriver
    let channel: Int
    let source: VUSource
    let reference: VUReference
    let scale: CGFloat
    let ink: Color
    let elapsed: TimeInterval
    let duration: TimeInterval
    let isPlaying: Bool

    func makeNSView(context: Context) -> VUNeedleView {
        let view = VUNeedleView(driver: driver)
        driver.views[channel] = view
        return view
    }

    func updateNSView(_ view: VUNeedleView, context: Context) {
        view.scale = scale
        view.color = ink.opacity(0.9).resolve(in: context.environment).cgColor
        // 左右兩根各說一次，內容相同，第二次不會改變什麼
        driver.movement.source = source
        driver.movement.reference = reference
        driver.movement.report(elapsed: elapsed, duration: duration, isPlaying: isPlaying)
        driver.isCovered = context.environment.isCovered
        driver.updateLink()
    }

    static func dismantleNSView(_ view: VUNeedleView, coordinator: ()) { view.driver.removed(view) }
}

/// 跟著螢幕更新算出兩根指針的角度。每一格只改四個圖層，交給畫面伺服器合成；
/// 以前整個錶面（刻度、數字、弧線）用 Canvas 逐格重畫，兩個錶就用掉將近三成的 CPU
final class VUNeedleDriver: NSObject {
    let movement = VUMovement()
    /// 被播放頁蓋住，看不到
    var isCovered = false
    /// 左、右
    var views: [VUNeedleView?] {
        get { [left, right] }
        set { (left, right) = (newValue[0], newValue[1]) }
    }
    private weak var left: VUNeedleView?
    private weak var right: VUNeedleView?
    private var link: CADisplayLink?
    private var occlusion: NSObjectProtocol?

    #if DEBUG
    /// 量效能與拍片用的視窗在螢幕外，照樣要動
    private static let ignoresOcclusion = ProcessInfo.processInfo.environment["LC_PREVIEW_ROOT"] != nil
    private(set) static var debugTicks = 0
    #endif

    @objc private func tick(_ link: CADisplayLink) {
        #if DEBUG
        Self.debugTicks += 1
        #endif
        let angles = movement.angles(at: Date(timeIntervalSinceNow: link.timestamp - CACurrentMediaTime()))
        left?.point(to: angles.left)
        right?.point(to: angles.right)
        if movement.isAtRest { link.isPaused = true }
    }

    /// 只在看得到、而且指針還會動的時候逐格算
    func updateLink() {
        link?.isPaused = isCovered || movement.isAtRest || !isOnScreen
    }

    private var isOnScreen: Bool {
        #if DEBUG
        if Self.ignoresOcclusion { return true }
        #endif
        return left?.window?.occlusionState.contains(.visible) == true
    }

    private func makeLink(for view: NSView) -> CADisplayLink? {
        #if DEBUG
        // 視窗不在螢幕上時，view 自己的 display link 不會動
        if Self.ignoresOcclusion { return NSScreen.main?.displayLink(target: self, selector: #selector(tick)) }
        #endif
        return view.displayLink(target: self, selector: #selector(tick))
    }

    /// 跟著左邊那根進出視窗就夠了，兩根一定在一起
    func windowChanged(of view: VUNeedleView) {
        guard view === left else { return }
        stop()
        guard let window = view.window else { return }
        link = makeLink(for: view)
        link?.add(to: .main, forMode: .common)
        occlusion = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
            self?.updateLink()
        }
        updateLink()
    }

    /// 錶面換掉時新的指針會先接手，舊的離開不能把它停下來
    func removed(_ view: VUNeedleView) {
        if left == nil || view === left { stop() }
    }

    private func stop() {
        link?.invalidate()
        link = nil
        occlusion.map(NotificationCenter.default.removeObserver)
        occlusion = nil
    }
}

/// 一根指針和它的影子
final class VUNeedleView: NSView {
    let driver: VUNeedleDriver
    var scale: CGFloat = 1 { didSet { if scale != oldValue { layOut() } } }
    var color: CGColor? { didSet { if color != oldValue { needle.backgroundColor = color } } }

    private let needle = CALayer()
    private let shade = CALayer()
    private var shown: CGFloat?

    override var isFlipped: Bool { false }
    override var allowsVibrancy: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(driver: VUNeedleDriver) {
        self.driver = driver
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(false)
        // 指針的起點在錶面下緣以外，超出的部分裁掉。裁成矩形就夠，指針碰不到圓角
        clipsToBounds = true
        shade.backgroundColor = CGColor(gray: 0, alpha: 0.18)
        for part in [shade, needle] {
            // 角度每一格直接到位，不要系統的隱含動畫
            part.actions = ["transform": NSNull(), "position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull(), "cornerRadius": NSNull()]
            part.allowsEdgeAntialiasing = true
            layer?.addSublayer(part)
        }
        layOut()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ size: NSSize) {
        let changed = size != frame.size
        super.setFrameSize(size)
        if changed { layOut() }
    }

    /// 從轉軸到針尖
    private var reach: CGFloat { VUDial.radius(height: bounds.height, scale: scale) + VUDial.needleOvershoot * scale }

    private func layOut() {
        // 兩端是圓頭，各多出半個線寬
        let cap = VUDial.needleWidth / 2 * scale, start = VUDial.needleStart * scale - cap
        let length = reach + cap - start
        for (part, drop) in [(shade, VUDial.shadowDrop), (needle, 0)] {
            part.bounds = CGRect(x: 0, y: 0, width: cap * 2, height: length)
            part.cornerRadius = cap
            // 錨點放在轉軸上，只改角度就會繞著它轉
            part.anchorPoint = CGPoint(x: 0.5, y: -start / length)
            part.position = CGPoint(x: bounds.width / 2, y: (-VUDial.pivotDepth - drop) * scale)
        }
        let angle = shown ?? VUDial.angle(fraction: 0)
        shown = nil
        point(to: angle)
    }

    func point(to angle: CGFloat) {
        // 針尖移動不到二十分之一個像素就不送出去，安靜的段落畫面伺服器也能休息
        if let shown, abs(shown - angle) * reach * (window?.backingScaleFactor ?? 2) < 0.05 { return }
        shown = angle
        let turn = CATransform3DMakeRotation(-angle, 0, 0, 1)
        shade.transform = turn
        needle.transform = turn
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        driver.windowChanged(of: self)
    }
}

/// 單一聲道的錶面：弧形刻度與 0 到 +3 的紅區，不含指針。所有尺寸都乘上 scale，在實際大小下向量繪製
private struct VUFace: View {
    let label: String
    /// 固定基準時印在右下角，例如「−18 dBFS」
    let referenceLabel: String?
    let scale: CGFloat

    private static let red = Color(red: 0.86, green: 0.3, blue: 0.26)
    private static let minorTicks: [Float] = [-15, -2, -1, 1, 2]

    /// 電壓刻度上 -7、-5、-3 靠得很近，只標 -5，其餘留刻度線
    private var labelled: [Float] { [-20, -10, -5, 0, 3] }
    private var mediumTicks: [Float] { [-7, -3] }

    var body: some View {
        // 在這裡讀，換主題時才會重畫；Canvas 裡面讀的不算
        let ink = Theme.ink, secondaryInk = Theme.secondaryInk
        Canvas { context, size in
            let k = scale
            let width = size.width, height = size.height
            let pivot = CGPoint(x: width / 2, y: height + VUDial.pivotDepth * k)
            let radius = VUDial.radius(height: height, scale: k)
            func angle(_ vu: Float) -> Double { Double(VUDial.angle(fraction: VUScale.fraction(forVU: vu))) }
            func point(_ vu: Float, _ radius: CGFloat) -> CGPoint {
                let a = angle(vu)
                return CGPoint(x: pivot.x + sin(a) * radius, y: pivot.y - cos(a) * radius)
            }
            func arc(from: Float, to: Float, radius: CGFloat) -> Path {
                Path { path in
                    path.addArc(center: pivot, radius: radius,
                                startAngle: .radians(angle(from) - .pi / 2), endAngle: .radians(angle(to) - .pi / 2), clockwise: false)
                }
            }

            let face = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 5 * k)
            context.clip(to: face)
            context.fill(face, with: .color(ink.opacity(0.05)))
            // 紅區的淡底
            var wedge = Path()
            wedge.move(to: point(0, radius - 16 * k))
            wedge.addLine(to: point(0, radius + 1 * k))
            wedge.addArc(center: pivot, radius: radius + 1 * k, startAngle: .radians(angle(0) - .pi / 2), endAngle: .radians(angle(VUScale.maximumVU) - .pi / 2), clockwise: false)
            wedge.addLine(to: point(VUScale.maximumVU, radius - 16 * k))
            wedge.closeSubpath()
            context.fill(wedge, with: .color(Self.red.opacity(0.14)))

            context.stroke(arc(from: VUScale.minimumVU, to: 0, radius: radius), with: .color(ink.opacity(0.5)), lineWidth: 1 * k)
            context.stroke(arc(from: 0, to: VUScale.maximumVU, radius: radius), with: .color(Self.red.opacity(0.9)), lineWidth: 2.4 * k)
            for tick in labelled + mediumTicks + Self.minorTicks {
                let isMajor = labelled.contains(tick)
                let isMedium = mediumTicks.contains(tick)
                var path = Path()
                path.move(to: point(tick, radius))
                path.addLine(to: point(tick, radius - (isMajor ? 7 : (isMedium ? 5.5 : 4)) * k))
                let color: Color = tick > 0 ? Self.red.opacity(0.9) : ink.opacity(isMajor ? 0.65 : (isMedium ? 0.5 : 0.35))
                context.stroke(path, with: .color(color), lineWidth: (isMajor ? 1.1 : 0.7) * k)
            }
            for tick in labelled {
                let string = tick > 0 ? "+\(Int(tick))" : String(Int(tick))
                let text = Text(string).font(.system(size: 8 * k, weight: .medium)).monospacedDigit()
                    .foregroundColor(tick > 0 ? Self.red : ink.opacity(0.62))
                context.draw(context.resolve(text), at: point(tick, radius - 15 * k), anchor: .center)
            }
            let vuText = Text("VU").font(.system(size: 9 * k, weight: .bold)).foregroundColor(ink.opacity(0.5))
            context.draw(context.resolve(vuText), at: CGPoint(x: width / 2, y: height - 9 * k), anchor: .center)
            let channel = Text(label).font(.system(size: 8.5 * k, weight: .semibold)).foregroundColor(secondaryInk)
            context.draw(context.resolve(channel), at: CGPoint(x: 9 * k, y: height - 9 * k), anchor: .center)
            // 印在右上角：弧線和指針都碰不到那裡，印在下面會被頂到 +3 的指針蓋住
            if let referenceLabel {
                let reference = Text(referenceLabel).font(.system(size: 6.5 * k, weight: .medium)).monospacedDigit()
                    .foregroundColor(ink.opacity(0.42))
                context.draw(context.resolve(reference), at: CGPoint(x: width - 6 * k, y: 7.5 * k), anchor: .trailing)
            }
        }
        .frame(width: StereoVUMeter.faceSize.width * scale, height: StereoVUMeter.faceSize.height * scale)
    }
}
