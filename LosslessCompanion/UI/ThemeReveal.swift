//
//  ThemeReveal.swift
//  LosslessCompanion
//
//  換主題與深淺色：從按下的地方開出一個圓，圓裡是新的樣子。
//  換之前先拍下整個視窗，蓋在最上面，再把圓的部分挖掉。底下一直是真的介面，隨時可以按。
//  從鍵盤或系統來的改變沒有「按下的地方」，改成淡過去。
//

import AppKit
import QuartzCore

/// 自己視窗的照片，畫面伺服器實際合成的樣子，包含側欄的玻璃。
/// `cacheDisplay` 畫不出側欄，整塊會是白的。只拍自己的視窗，不需要螢幕錄製權限
enum WindowPicture {
    /// 新的 SDK 不再公開這個函式，所以執行時才找。哪天系統拿掉了就沒有照片，主題會直接換過去
    private static let capture: (@convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?).self)
    }()

    /// 可以在背景執行緒呼叫
    static func take(_ windowNumber: UInt32) -> CGImage? {
        // 8：只拍這個視窗；1 | 8：不含視窗外框的陰影、視窗有幾倍就拍幾倍
        capture?(.null, 8, windowNumber, 1 | 8)?.takeRetainedValue()
    }
}

enum RevealStyle: Equatable {
    /// 視窗座標
    case circle(from: CGPoint)
    case fade

    /// 剛按下滑鼠才知道從哪裡開
    static func choose(eventType: NSEvent.EventType?, age: TimeInterval, location: CGPoint, reduceMotion: Bool) -> RevealStyle {
        guard !reduceMotion, let eventType, [.leftMouseDown, .leftMouseUp].contains(eventType), age < Motion.keyboardMemory else { return .fade }
        return .circle(from: location)
    }

    /// 圓要蓋到最遠的角
    static func radius(from point: CGPoint, in size: CGSize) -> CGFloat {
        hypot(max(point.x, size.width - point.x), max(point.y, size.height - point.y))
    }
}

final class ThemeReveal {
    static let shared = ThemeReveal()

    /// 很少發生，可以比其他動畫長
    static let circleTime: TimeInterval = 0.45
    static let fadeTime: TimeInterval = 0.2

    private weak var cover: RevealCover?
    private var isChanging = false
    private var systemObserver: NSKeyValueObservation?

    /// change 會立刻執行，不等動畫
    func perform(_ change: () -> Void) {
        let event = NSApp.currentEvent
        let window = Self.window
        let isHere = event?.window === window
        let style = RevealStyle.choose(eventType: isHere ? event?.type : nil, age: ProcessInfo.processInfo.systemUptime - (event?.timestamp ?? 0),
                                       location: event?.locationInWindow ?? .zero,
                                       reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let cover = window.flatMap(putCover)
        isChanging = true
        change()
        isChanging = false
        guard let cover, let window else { return }
        // 整個介面會重建，先排好再開始，圓裡才不會是空的
        window.contentView?.layoutSubtreeIfNeeded()
        cover.start(style)
    }

    /// 跟隨系統時，系統換了深淺色也淡過去
    func followSystem() {
        systemObserver = NSApp.observe(\.effectiveAppearance, options: [.old, .new]) { [weak self] _, change in
            guard let self, !self.isChanging, change.oldValue?.name != change.newValue?.name, let window = Self.window,
                  let cover = self.putCover(on: window) else { return }
            // 這時視窗還沒重畫，照片是舊的樣子
            DispatchQueue.main.async { cover.start(.fade) }
        }
    }

    private static var window: NSWindow? {
        NSApp.windows.first { $0.canBecomeMain && $0.isVisible && !$0.isMiniaturized }
    }

    /// 前一次還沒開完就拍現在的樣子，從那裡接下去
    private func putCover(on window: NSWindow) -> RevealCover? {
        guard let frame = window.contentView?.superview, let picture = WindowPicture.take(UInt32(window.windowNumber)) else { return nil }
        cover?.removeFromSuperview()
        let cover = RevealCover(frame: frame.bounds, picture: picture)
        frame.addSubview(cover, positioned: .above, relativeTo: nil)
        self.cover = cover
        // 先蓋上去再換。不然分段選擇的底色會先滑過去，蓋上來時又跳回原位
        CATransaction.flush()
        return cover
    }
}

/// 蓋在整個視窗上的舊樣子。點擊穿過去
private final class RevealCover: NSView {
    private let hole = CAShapeLayer()

    init(frame: CGRect, picture: CGImage) {
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        layer?.contents = picture
        layer?.contentsGravity = .resize
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func start(_ style: RevealStyle) {
        guard let layer else { return removeFromSuperview() }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in self?.removeFromSuperview() }
        switch style {
        case .circle(let point):
            hole.frame = bounds
            hole.fillRule = .evenOdd
            let end = path(around: point, radius: RevealStyle.radius(from: point, in: bounds.size))
            hole.path = end
            layer.mask = hole
            let opening = CABasicAnimation(keyPath: "path")
            opening.fromValue = path(around: point, radius: 0.5)
            opening.toValue = end
            opening.duration = ThemeReveal.circleTime
            opening.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
            hole.add(opening, forKey: "open")
        case .fade:
            layer.opacity = 0
            let fading = CABasicAnimation(keyPath: "opacity")
            fading.fromValue = 1
            fading.toValue = 0
            fading.duration = ThemeReveal.fadeTime
            fading.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(fading, forKey: "fade")
        }
        CATransaction.commit()
    }

    /// 整個視窗減掉一個圓
    private func path(around point: CGPoint, radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.addRect(bounds)
        path.addEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
        return path
    }
}
