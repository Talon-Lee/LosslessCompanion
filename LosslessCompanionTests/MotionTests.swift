//
//  MotionTests.swift
//  LosslessCompanionTests
//
//  提示、訊號路徑面板、清除待播與共用底色的幾何和狀態。畫面本身用 MotionFrames 逐格看。
//

import SwiftUI
import XCTest
@testable import LosslessCompanion

final class MotionTests: XCTestCase {
    private let window = CGRect(x: 0, y: 0, width: 1040, height: 640)

    // MARK: - 提示的形狀

    /// 播放列與播放頁上真正的按鍵：圓鍵、長方形的訊號鍵、靠視窗邊緣的待播鍵
    private var sources: [GooeyBox] {
        [GooeyBox(rect: CGRect(x: 190, y: 32, width: 32, height: 32), radius: 16),
         GooeyBox(rect: CGRect(x: 235, y: 28, width: 40, height: 40), radius: 20),
         GooeyBox(rect: CGRect(x: 751, y: 477, width: 58, height: 58), radius: 29),
         GooeyBox(rect: CGRect(x: 823, y: 484, width: 44, height: 44), radius: 22),
         GooeyBox(rect: CGRect(x: 706, y: 25, width: 150, height: 46), radius: 8),
         GooeyBox(rect: CGRect(x: 996, y: 32, width: 32, height: 32), radius: 16)]
    }

    private func geometry(_ source: GooeyBox, text: CGSize = CGSize(width: 86, height: 15), progress: CGFloat, detach: CGFloat = 0) -> GooeyGeometry {
        // 播放列是 30，播放頁的鍵比較大，是 39
        let distance: CGFloat = source.rect.minY > 400 ? 39 : BarTip.barDistance
        let placed = GooeyPlacement.bubble(text: text, source: source.rect, distance: distance, in: window)
        return GooeyGeometry(source: source, bubble: GooeyBox(rect: placed.rect, radius: GooeyPlacement.bubbleRadius), progress: progress, detach: detach)
    }

    private func isFinite(_ path: Path) -> Bool {
        var isFinite = true
        path.forEach { element in
            let points: [CGPoint]
            switch element {
            case .move(let to), .line(let to): points = [to]
            case .quadCurve(let to, let control): points = [to, control]
            case .curve(let to, let first, let second): points = [to, first, second]
            case .closeSubpath: points = []
            }
            if points.contains(where: { !$0.x.isFinite || !$0.y.isFinite }) { isFinite = false }
        }
        return isFinite
    }

    func testEveryFrameOfTheTipIsFinite() {
        for source in sources {
            for step in -4...104 {
                for detach in [CGFloat(0), 0.5, 1, 1.5, 2] {
                    let shape = geometry(source, progress: CGFloat(step) / 100, detach: detach)
                    XCTAssertTrue(isFinite(shape.blobPath) && isFinite(shape.neckPath), "\(source.rect) at \(step), detach \(detach)")
                    XCTAssertTrue(shape.neckWidth.isFinite && shape.blob.rect.width > 0 && shape.blob.rect.height > 0)
                }
            }
        }
        XCTAssertTrue(isFinite(geometry(sources[0], progress: .nan).blobPath))
    }

    func testTheNeckOnlyGetsThinnerAndIsGoneBeforeTheEnd() {
        for source in sources {
            let widths = stride(from: 0, through: 100, by: 2).map { geometry(source, progress: CGFloat($0) / 100).neckWidth }
            // 水滴整顆還在按鍵裡時沒有頸部，越大的按鍵越晚離開
            let visible = widths.drop { $0 == 0 }
            XCTAssertGreaterThan(visible.first ?? 0, 0, "\(source.rect) never has a neck")
            let peak = visible.firstIndex(of: visible.max() ?? 0) ?? 0
            for (previous, next) in zip(widths[peak...], widths[peak...].dropFirst()) {
                XCTAssertLessThanOrEqual(next, previous + 0.01, "\(source.rect): \(widths[peak...])")
            }
            XCTAssertLessThan(CGFloat(peak) / 50, 0.45, "\(source.rect): the neck grows for too long")
            XCTAssertEqual(geometry(source, progress: GooeyGeometry.breakPoint).neckWidth, 0)
            XCTAssertTrue(geometry(source, progress: GooeyGeometry.settlePoint).neckPath.isEmpty)
            XCTAssertTrue(geometry(source, progress: 1).neckPath.isEmpty)
        }
    }

    func testTheTipEndsExactlyOnItsBubble() {
        for source in sources {
            let shape = geometry(source, progress: 1)
            XCTAssertEqual(shape.blob.rect.minX, shape.bubble.rect.minX, accuracy: 0.01)
            XCTAssertEqual(shape.blob.rect.width, shape.bubble.rect.width, accuracy: 0.01)
            XCTAssertEqual(shape.blob.rect.midY, shape.bubble.rect.midY, accuracy: 0.01)
            XCTAssertEqual(shape.textOpacity, 1)
        }
    }

    func testTheBubbleStaysInsideTheWindow() {
        for text in [CGSize(width: 30, height: 15), CGSize(width: 180, height: 15), CGSize(width: 300, height: 60)] {
            for x in stride(from: CGFloat(0), through: 1008, by: 48) {
                for y in [CGFloat(8), 32, 300, 560, 600] {
                    let source = CGRect(x: x, y: y, width: 32, height: 32)
                    let placed = GooeyPlacement.bubble(text: text, source: source, distance: 28, in: window)
                    XCTAssertTrue(window.insetBy(dx: 7.5, dy: 7.5).contains(placed.rect), "\(placed.rect) from \(source)")
                    XCTAssertFalse(placed.rect.intersects(source), "covers its own button at \(source)")
                    XCTAssertEqual(placed.isAbove, placed.rect.maxY <= source.minY)
                }
            }
        }
    }

    // MARK: - 提示的時機

    func testATipNeedsADwellAndThenGlidesAtOnce() {
        var tip = TipLogic<String>()
        tip.enter("previous", at: 0)
        tip.tick(at: 0.49)
        XCTAssertNil(tip.shown)
        tip.tick(at: 0.5)
        XCTAssertEqual(tip.shown, "previous")

        // 旁邊那顆的進入通知可能比這一顆的離開還早
        tip.enter("next", at: 1)
        tip.leave("previous", at: 1.001)
        XCTAssertEqual(tip.shown, "next")
        tip.tick(at: 5)
        XCTAssertEqual(tip.shown, "next")
    }

    func testCrossingAGapKeepsTheTipOpen() {
        var tip = TipLogic<String>()
        tip.enter("previous", at: 0)
        tip.tick(at: 0.5)
        tip.leave("previous", at: 1)
        tip.tick(at: 1.05)
        XCTAssertEqual(tip.shown, "previous")
        tip.enter("next", at: 1.06)
        tip.tick(at: 1.2)
        XCTAssertEqual(tip.shown, "next")
    }

    func testTheNextTipSkipsTheDwellOnlyDuringTheGraceTime() {
        for (delay, isImmediate) in [(0.2, true), (0.5, false)] {
            var tip = TipLogic<String>()
            tip.enter("previous", at: 0)
            tip.tick(at: 0.5)
            tip.leave("previous", at: 1)
            tip.tick(at: 1 + TipLogic<String>.linger)
            XCTAssertNil(tip.shown)
            tip.enter("next", at: 1 + delay)
            XCTAssertEqual(tip.shown, isImmediate ? "next" : nil)
        }
    }

    func testLeavingBeforeTheDwellShowsNothing() {
        var tip = TipLogic<String>()
        tip.enter("play", at: 0)
        tip.leave("play", at: 0.3)
        XCTAssertNil(tip.deadline)
        tip.tick(at: 1)
        XCTAssertNil(tip.shown)
    }

    func testPressingHidesTheTipUntilThePointerLeaves() {
        var tip = TipLogic<String>()
        tip.enter("play", at: 0)
        tip.tick(at: 0.5)
        tip.dismiss()
        XCTAssertNil(tip.shown)
        // 同一顆再通知一次也不算重新進入
        tip.enter("play", at: 0.6)
        tip.tick(at: 3)
        XCTAssertNil(tip.shown)
        // 按過之後移到旁邊要重新等
        tip.leave("play", at: 3)
        tip.enter("next", at: 3.05)
        XCTAssertNil(tip.shown)
        tip.leave("next", at: 3.1)
        tip.enter("play", at: 4)
        tip.tick(at: 4.5)
        XCTAssertEqual(tip.shown, "play")
    }

    func testAButtonThatDisappearsTakesItsTipAlong() {
        var tip = TipLogic<String>()
        tip.enter("play", at: 0)
        tip.tick(at: 0.5)
        tip.remove("play")
        XCTAssertNil(tip.shown)
        XCTAssertNil(tip.hovered)
        XCTAssertNil(tip.deadline)
    }

    // MARK: - 清除待播

    func testUndoIgnoresTheSecondClickOfADoubleClick() {
        var swap = SwapGuard()
        XCTAssertTrue(swap.accepts(at: 0))
        swap.swapped(at: 10)
        XCTAssertFalse(swap.accepts(at: 10.2))
        XCTAssertFalse(swap.accepts(at: 10.34))
        XCTAssertTrue(swap.accepts(at: 10.36))
        // 換回來時也一樣
        swap.swapped(at: 12)
        XCTAssertFalse(swap.accepts(at: 12.1))
    }

    // MARK: - 訊號路徑面板

    func testThePanelStaysInsideTheWindowAndStartsFromItsButton() {
        let size = CGSize(width: 320, height: 268)
        for edge in [HorizontalEdge.leading, .trailing] {
            for source in [CGRect(x: 706, y: 25, width: 150, height: 46), CGRect(x: 2, y: 2, width: 60, height: 20), CGRect(x: 980, y: 600, width: 56, height: 24)] {
                let target = MorphGeometry.target(source: source, size: size, edge: edge, in: window)
                XCTAssertTrue(window.insetBy(dx: 8, dy: 8).contains(target), "\(target)")
                XCTAssertEqual(MorphGeometry.mix(source, target, 0), source)
                XCTAssertEqual(MorphGeometry.mix(source, target, 1), target)
            }
        }
    }

    func testTheButtonIsEmptyBeforeThePanelArrives() {
        for index in 0...4 { XCTAssertEqual(MorphGeometry.departure(index, at: 0), 0) }
        XCTAssertEqual(MorphGeometry.departure(1, at: 0.72), 1)
        for index in 0...12 {
            XCTAssertEqual(MorphGeometry.arrival(index, at: 0.7), 0)
            XCTAssertEqual(MorphGeometry.arrival(index, at: 1), 1, accuracy: 0.001)
        }
    }

    // MARK: - 封面

    func testTheCoverLandsWhereThePlayerPagePutsIt() {
        for size in [CGSize(width: 1040, height: 640), CGSize(width: 1280, height: 800), CGSize(width: 1920, height: 1080)] {
            let frame = PlayerPage.coverFrame(in: size)
            XCTAssertEqual(frame.width, frame.height)
            XCTAssertEqual(frame.midY, size.height / 2, accuracy: 0.01)
            XCTAssertTrue(CGRect(origin: .zero, size: size).contains(frame))
        }
    }

    // MARK: - 共用的滑過底色

    private func member(_ x: CGFloat, hovering: Bool = false, lifted: Bool = false, pressed: Bool = false) -> HoverGroup.Member {
        HoverGroup.Member(frame: CGRect(x: x, y: 0, width: 32, height: 32), isHovering: hovering, isLifted: lifted, isPressed: pressed)
    }

    func testTheHoverSurfaceSlidesBetweenNeighboursButAppearsInPlace() {
        let group = HoverGroup(), first = UUID(), second = UUID()
        group.update(first, member(0, hovering: true), at: 10)
        XCTAssertFalse(group.spot.slides)
        group.update(second, member(40, hovering: true), at: 10.1)
        XCTAssertTrue(group.spot.slides)
        XCTAssertEqual(group.spot.frame.minX, 40)
        // 上一顆晚到的離開通知不會把底色關掉
        group.update(first, member(0), at: 10.11)
        XCTAssertTrue(group.spot.isVisible)
        XCTAssertEqual(group.owner, second)
        group.update(second, member(40), at: 11)
        XCTAssertFalse(group.spot.isVisible)
        group.update(first, member(0, hovering: true), at: 12)
        XCTAssertFalse(group.spot.slides)
    }

    func testTheHoveredButtonWinsOverTheOneWhoseTipIsStillClosing() {
        let group = HoverGroup(), first = UUID(), second = UUID()
        group.update(first, member(0, hovering: true, lifted: true), at: 1)
        group.update(first, member(0, lifted: true), at: 2)
        XCTAssertTrue(group.spot.isVisible)
        group.update(second, member(40, hovering: true), at: 2.05)
        group.update(first, member(0, lifted: true), at: 2.06)
        XCTAssertEqual(group.owner, second)
    }

    func testPressingShowsAtOnceAndReleasingFades() {
        let group = HoverGroup(), id = UUID()
        group.update(id, member(0, hovering: true), at: 1)
        group.update(id, member(0, hovering: true, pressed: true), at: 2)
        XCTAssertTrue(group.spot.isPressed)
        XCTAssertFalse(group.spot.fades)
        group.update(id, member(0, hovering: true), at: 3)
        XCTAssertTrue(group.spot.fades)
    }

    // MARK: - 對比

    private func resolved(_ color: Color, isDark: Bool) -> NSColor {
        var result = NSColor.black
        NSAppearance(named: isDark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            result = NSColor(color).usingColorSpace(.sRGB) ?? .black
        }
        return result
    }

    /// 提示出來時，按鍵的底色要和滑過時一樣深，不能變淡
    func testTipIsAsDeepAsItsButtonHovered() {
        for resting in [0.08, 0.1] {
            let level = 1 - (1 - Theme.liftedLevel) * (1 - LiftedStyle.depth(resting: resting))
            XCTAssertEqual(level, resting + ControlLevel.hover, accuracy: 0.0001)
        }
        XCTAssertEqual(LiftedStyle.depth(resting: 0), 0)
    }

    /// 不管封面多亮多暗，播放頁的提示和按鍵都要看得出是一塊
    func testTipStandsOutFromThePlayerPage() {
        let original = Theme.current
        defer { Theme.current = original }
        for theme in ColorTheme.allCases {
            Theme.current = theme
            for isDark in [false, true] {
                let opacity = isDark ? 0.42 : 0.34, (base, ink) = LiftedStyle.surroundings(isDark: isDark)
                for step in 0...10 {
                    let artwork = NSColor(white: CGFloat(step) / 10, alpha: 1).usingColorSpace(.sRGB)!
                    let style = LiftedStyle.over(artwork, opacity: opacity, isDark: isDark), page = Theme.mix(base, artwork, opacity)
                    let fill = resolved(style.fill, isDark: isDark)
                    for resting in [0, 0.08, 0.1] {
                        let shown = Theme.mix(fill, ink, LiftedStyle.depth(resting: resting))
                        XCTAssertGreaterThanOrEqual(Theme.contrast(shown, page), 1.05, "\(theme) dark=\(isDark) cover \(step) resting \(resting)")
                    }
                }
            }
        }
    }

    func testTextOnTheTipIsReadableInEveryTheme() {
        let original = Theme.current
        defer { Theme.current = original }
        let artworks: [NSColor] = [.white, .black, .systemRed, .systemYellow, .systemBlue, .systemPink, .gray,
                                   NSColor(srgbRed: 0.83, green: 0.53, blue: 0.58, alpha: 1)]
        for theme in ColorTheme.allCases {
            Theme.current = theme
            for isDark in [false, true] {
                let styles = [LiftedStyle.standard] + artworks.map { artwork in
                    var style = LiftedStyle.standard
                    NSAppearance(named: isDark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
                        style = LiftedStyle.over(artwork, opacity: isDark ? 0.42 : 0.34, isDark: isDark)
                    }
                    return style
                }
                for (index, style) in styles.enumerated() {
                    let base = resolved(style.fill, isDark: isDark)
                    for resting in [0, 0.08, 0.1] {
                        let ink = resolved(Theme.ink, isDark: isDark)
                        let text = resolved(resting > 0 ? style.deepSecondary : style.secondary, isDark: isDark)
                        let fill = Theme.mix(base, ink.withAlphaComponent(1), LiftedStyle.depth(resting: resting) * ink.alphaComponent)
                        let shown = Theme.mix(fill, text.withAlphaComponent(1), text.alphaComponent)
                        XCTAssertGreaterThanOrEqual(Theme.contrast(shown, fill), 4.45, "\(theme) dark=\(isDark) style \(index) resting \(resting)")
                    }
                }
            }
        }
    }
}
