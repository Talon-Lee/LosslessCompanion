//
//  ThemeReveal.swift
//  LosslessCompanion
//
//  換主題與深淺色：從按下的地方開出一個圓，圓裡是新的樣子。
//  換之前先拍下整個視窗，蓋在最上面，再把圓的部分挖掉。底下一直是真的介面，隨時可以按。
//  從鍵盤或系統來的改變沒有「按下的地方」，改成淡過去。
//  圓或淡入淡出裡面一開始就是全部的新顏色：換的那一刻，底下的介面自己不做任何動畫。
//

import AppKit
import QuartzCore
import SwiftUI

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
        #if DEBUG
        let covered = CACurrentMediaTime()
        #endif
        isChanging = true
        // 文字與底色跟著選取淡過去的那些動畫也停掉，圓裡一開始就是新的顏色
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
        isChanging = false
        guard let cover, let window else { return }
        // 先把新的樣子排好再開始，圓裡才不會是空的
        settle(window)
        cover.start(style)
        #if DEBUG
        let now = CACurrentMediaTime(), pressed = (ProcessInfo.processInfo.systemUptime - (event?.timestamp ?? 0)) * 1000
        DebugControl.shared.log(String(format: "theme: event to start %.0f ms, set and layout %.0f ms", pressed, (now - covered) * 1000))
        DispatchQueue.main.async { DebugControl.shared.log(String(format: "theme: next turn %.0f ms after start", (CACurrentMediaTime() - now) * 1000)) }
        #endif
    }

    /// 深淺色一換，AppKit 會替畫在玻璃上的 view（側欄的搜尋欄、「設定」與底部文字、視窗按鈕）各加一段 0.6 秒的淡入淡出，
    /// 圓都開完了它們還停在舊的顏色。過場只由蓋在上面的那一層來做，這些拿掉
    static func dropSystemFades(under layer: CALayer) {
        if layer.animation(forKey: kCATransition) is CATransition { layer.removeAnimation(forKey: kCATransition) }
        layer.sublayers?.forEach(dropSystemFades)
    }

    /// 新的樣子排好、畫好，系統的淡入淡出拿掉
    private func settle(_ window: NSWindow) {
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        // 系統是在這一次送出畫面時才加上淡入淡出，要先送出去才拿得到。這時照片還蓋滿整個視窗，看不到
        CATransaction.flush()
        for window in NSApp.windows where window.isVisible { window.contentView?.superview?.layer.map(Self.dropSystemFades) }
    }

    /// 跟隨系統時，系統換了深淺色也淡過去
    func followSystem() {
        systemObserver = NSApp.observe(\.effectiveAppearance, options: [.old, .new]) { [weak self] _, change in
            guard let self, !self.isChanging, change.oldValue?.name != change.newValue?.name, let window = Self.window,
                  let cover = self.putCover(on: window) else { return }
            // 這時視窗還沒重畫，照片是舊的樣子
            DispatchQueue.main.async {
                self.settle(window)
                cover.start(.fade)
            }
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
final class RevealCover: NSView {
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
        // 圖層本身的值是「已經開完」。動畫的開始時間偶爾比那一格的時間晚一點，沒有 fillMode 的話那一格會整片閃出新的樣子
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
            opening.fillMode = .backwards
            hole.add(opening, forKey: "open")
        case .fade:
            layer.opacity = 0
            let fading = CABasicAnimation(keyPath: "opacity")
            fading.fromValue = 1
            fading.toValue = 0
            fading.duration = ThemeReveal.fadeTime
            fading.timingFunction = CAMediaTimingFunction(name: .easeOut)
            fading.fillMode = .backwards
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
