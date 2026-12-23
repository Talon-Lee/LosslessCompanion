//
//  PlayingIndicator.swift
//  LosslessCompanion
//
//  播放中的那四條長條。整段起伏一次排好交給 Core Animation，播放時主執行緒什麼都不用做：
//  以前每秒重排 24 次，待播清單開著就多用將近兩成的 CPU。
//

import AppKit
import SwiftUI

/// 播放中的動態圖示，暫停時停在低位
struct PlayingIndicator: NSViewRepresentable {
    let isAnimating: Bool

    func makeNSView(context: Context) -> PlayingBarsView { PlayingBarsView() }

    func updateNSView(_ view: PlayingBarsView, context: Context) {
        let environment = context.environment
        // 看不到的時候不用動
        let isVisible = environment.isPageOnTop && !environment.isCovered
        view.mode = !isAnimating ? .resting : environment.accessibilityReduceMotion || !isVisible ? .still : .moving
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PlayingBarsView, context: Context) -> CGSize? { PlayingBars.size }
}

/// 每一條在某一刻多高。每 16 秒回到原點，接回去時看不出接縫
enum PlayingBars {
    /// 16 秒裡快的與慢的各走幾圈：兩個頻率疊加，看起來才不像固定循環
    static let waves: [(fast: Double, slow: Double, phase: Double)] = [(13, 5, 0), (18, 7, 1.7), (11, 4, 3.1), (16, 6, 0.9)]
    static let period = 16.0
    static let width: CGFloat = 2.5
    static let spacing: CGFloat = 2
    static let maxHeight: CGFloat = 14
    static let restingHeight: CGFloat = 4
    /// 「減少動態效果」時長條停住，高低不一才看得出和暫停不同
    static let stillHeights: [CGFloat] = [8, 14, 6, 11]
    static let size = CGSize(width: CGFloat(waves.count) * width + CGFloat(waves.count - 1) * spacing, height: maxHeight)

    static func height(of index: Int, at time: TimeInterval) -> CGFloat {
        let wave = waves[index], turn = 2 * Double.pi * time / period
        let value = sin(turn * wave.fast + wave.phase) * 0.6 + sin(turn * wave.slow + wave.phase * 2) * 0.4
        return restingHeight + (maxHeight - restingHeight) * CGFloat((value + 1) / 2)
    }
}

final class PlayingBarsView: NSView {
    enum Mode { case resting, still, moving }

    var mode: Mode? { didSet { if mode != oldValue { change(from: oldValue) } } }

    private let bars = PlayingBars.waves.indices.map { _ in CALayer() }

    override var isFlipped: Bool { false }
    override var intrinsicContentSize: NSSize { PlayingBars.size }
    override var allowsVibrancy: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init() {
        super.init(frame: CGRect(origin: .zero, size: PlayingBars.size))
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(false)
        for (index, bar) in bars.enumerated() {
            bar.anchorPoint = CGPoint(x: 0, y: 0)
            bar.position.x = CGFloat(index) * (PlayingBars.width + PlayingBars.spacing)
            bar.bounds.size = CGSize(width: PlayingBars.width, height: PlayingBars.restingHeight)
            bar.cornerRadius = PlayingBars.width / 2
            bar.backgroundColor = CGColor(gray: 1, alpha: 1)
            layer?.addSublayer(bar)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    private static let key = "bounds.size.height"
    /// 開始與暫停時，長條從現在的高度走過去
    private static let settleTime = 0.2

    private func change(from old: Mode?) {
        guard let mode else { return }
        let now = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (index, bar) in bars.enumerated() {
            let current = (bar.presentation() ?? bar).bounds.height
            let target: CGFloat = switch mode {
            case .resting: PlayingBars.restingHeight
            case .still: PlayingBars.stillHeights[index]
            case .moving: PlayingBars.height(of: index, at: now)
            }
            bar.removeAllAnimations()
            bar.bounds.size.height = mode == .moving ? PlayingBars.restingHeight : target
            if mode == .moving { bar.add(Self.wave(index, now: now), forKey: "wave") }
            // 第一次出現時直接是那個樣子；停住的樣子是「減少動態效果」或看不到的時候，也不用走過去
            guard let old, old != .still, mode != .still, current != target else { continue }
            let settle = CABasicAnimation(keyPath: Self.key)
            settle.fromValue = current - target
            settle.toValue = 0
            settle.isAdditive = true
            settle.duration = Self.settleTime
            settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
            bar.add(settle, forKey: "settle")
        }
    }

    /// 從同一個時鐘算起，待播清單與頁面上的長條一起動
    private static func wave(_ index: Int, now: CFTimeInterval) -> CAAnimation {
        let animation = CAKeyframeAnimation(keyPath: key)
        let count = Int(PlayingBars.period * 12)
        animation.values = (0...count).map { PlayingBars.height(of: index, at: PlayingBars.period * Double($0) / Double(count)) }
        animation.calculationMode = .cubic
        animation.duration = PlayingBars.period
        animation.beginTime = (now / PlayingBars.period).rounded(.down) * PlayingBars.period
        animation.repeatCount = .infinity
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 24)
        return animation
    }

    /// 從視窗拿下來時系統會丟掉動畫，放回去要重新排
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, let mode, mode == .moving else { return }
        change(from: nil)
    }
}
