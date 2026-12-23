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

    /// 按鍵的底色要等水滴整顆進到按鍵裡才開始淡，早了水滴會掛在空中，晚了會停頓一下
    func testTheSurfaceStartsToFadeWhenTheDropIsBackInsideItsButton() {
        for source in sources {
            for start in stride(from: CGFloat(0.02), through: 1, by: 0.07) {
                let delay = TipCenter.releaseDelay(geometry(source, progress: start), from: start)
                XCTAssertTrue((0..<TipCenter.disappearTime).contains(delay), "\(source.rect) from \(start): \(delay)")
                func overhang(at time: TimeInterval) -> CGFloat {
                    let progress = start * (1 - UnitCurve.easeOut.value(at: time / TipCenter.disappearTime))
                    return geometry(source, progress: progress).blob.rect.maxY - source.rect.maxY
                }
                XCTAssertLessThanOrEqual(overhang(at: delay), 0.3, "\(source.rect) from \(start)")
                if delay > 0.02 { XCTAssertGreaterThan(overhang(at: delay - 0.02), 0, "\(source.rect) from \(start)") }
            }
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

    private func panel(_ id: UUID) -> MorphPanelCenter.Panel {
        MorphPanelCenter.Panel(id: id, source: CGRect(x: 706, y: 25, width: 150, height: 46), radius: 8, edge: .trailing, title: "",
                               label: AnyView(EmptyView()), content: AnyView(EmptyView()))
    }

    /// 指標停一下就先排好版，看不到；離開就拿掉，只是經過時什麼都不做
    func testThePanelIsLaidOutWhileThePointerRestsOnItsButton() async throws {
        let center = MorphPanelCenter(), id = UUID()
        center.enter(id) { self.panel(id) }
        XCTAssertNil(center.panel)
        center.leave(id)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(center.panel)

        center.enter(id) { self.panel(id) }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(center.panel?.id, id)
        XCTAssertFalse(center.isVisible)
        XCTAssertFalse(center.isOpen)
        center.measured(CGSize(width: 320, height: 268))
        XCTAssertEqual(center.progress, 0)
        center.leave(id)
        XCTAssertNil(center.panel)
    }

    func testAPanelThatIsAlreadyLaidOutGrowsAtOnce() async throws {
        let center = MorphPanelCenter(), id = UUID()
        center.enter(id) { self.panel(id) }
        try await Task.sleep(for: .milliseconds(150))
        center.measured(CGSize(width: 320, height: 268))
        center.toggle(panel(id))
        XCTAssertTrue(center.isVisible && center.isOpen)
        XCTAssertEqual(center.progress, 1)
        // 打開之後指標移開，面板留著
        center.leave(id)
        XCTAssertTrue(center.isOpen)
        XCTAssertNotNil(center.panel)
        center.close()
        XCTAssertFalse(center.isOpen)
    }

    /// 沒有先滑過就按（觸控板輕點、輔助使用）：量到高度才開始長
    func testAPanelOpenedWithoutHoverWaitsForItsSize() {
        let center = MorphPanelCenter(), id = UUID()
        center.toggle(panel(id))
        XCTAssertTrue(center.isOpen)
        XCTAssertEqual(center.progress, 0)
        center.measured(CGSize(width: 320, height: 268))
        XCTAssertEqual(center.progress, 1)
        center.close()
    }

    // MARK: - 封面

    func testTheCoverStopsAtItsDestination() {
        for opens in [true, false] {
            let leg = CoverFlight.Leg(opens: opens, start: opens ? 0 : 1, beganAt: 100)
            XCTAssertEqual(leg.progress(at: 99), opens ? 0 : 1)
            XCTAssertEqual(leg.progress(at: 100), opens ? 0 : 1)
            // 從 80 點長到 464 點，差 0.0005 是 0.2 點
            XCTAssertEqual(leg.progress(at: 100 + leg.duration), opens ? 1 : 0, accuracy: 0.0006)
            XCTAssertLessThan(leg.duration, 0.8)
        }
    }

    /// 任何時候折返，位置與速度都接得上
    func testTheCoverTurnsAroundWithoutAJump() {
        for opens in [true, false] {
            for delay in stride(from: 0.0, through: 0.5, by: 0.05) {
                let first = CoverFlight.Leg(opens: opens, start: opens ? 0 : 1, beganAt: 100), turn = 100 + delay
                let legs = [first, first.turned(opens: !opens, at: turn)]
                XCTAssertEqual(legs.progress(at: turn), first.progress(at: turn), accuracy: 0.0001)
                XCTAssertEqual(legs[1].velocity(at: turn), first.velocity(at: turn), accuracy: 0.01)
                let positions = (0...240).map { legs.progress(at: 100 + Double($0) / 240) }
                for (previous, next) in zip(positions, positions.dropFirst()) {
                    // 最快的一段（關上）每 1/240 秒走 3.5%
                    XCTAssertLessThan(abs(next - previous), 0.04, "opens \(opens), turned after \(delay)")
                    XCTAssertTrue((0...1).contains(next))
                }
                XCTAssertEqual(positions.last ?? -1, opens ? 0 : 1, accuracy: 0.01)
            }
        }
    }

    /// 起點和播放列的封面一模一樣，終點和播放頁的一樣
    func testTheFlyingCoverMatchesBothEnds() {
        let bar = CGRect(x: 316, y: 8, width: 80, height: 80), page = PlayerPage.coverFrame(in: window.size)
        let path = FlightPath(legs: [CoverFlight.Leg(opens: true, start: 0, beganAt: 100)], bar: bar, page: page, carriesHint: true, largeArrivedAt: 0)
        let start = path.sample(at: 100), end = path.sample(at: 102)
        XCTAssertEqual(start.rect, bar)
        XCTAssertEqual(start.leadingRadius, CoverFlight.barRadius)
        XCTAssertEqual([start.trailingRadius, start.shadow, start.large, start.hint], [0, 0, 0, 1])
        XCTAssertEqual(end.rect.width, page.width, accuracy: 0.1)
        XCTAssertEqual(end.rect.minX, page.minX, accuracy: 0.1)
        XCTAssertEqual([end.shadow, end.large, end.hint].map { ($0 * 100).rounded() / 100 }, [1, 1, 0])
        // 大圖晚到就晚一點疊上去，不會突然換掉
        let late = FlightPath(legs: path.legs, bar: bar, page: page, carriesHint: true, largeArrivedAt: 100.3)
        XCTAssertEqual(late.sample(at: 100.3).large, 0)
        XCTAssertEqual(late.sample(at: 100.35).large, 0.5, accuracy: 0.01)
        XCTAssertEqual(late.sample(at: 100.41).large, 1)
        XCTAssertGreaterThanOrEqual(late.beganAt + late.duration, 100.4)
    }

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

    /// 指標離開後只剩提示那一塊，滑過的底色先退；那塊淡完之前移到旁邊，要從那裡滑過去
    func testTheTipSurfaceStaysBehindWithoutTheHoverSurface() {
        for (delay, slides) in [(0.2, true), (0.35, false)] {
            let group = HoverGroup(), first = UUID(), second = UUID()
            group.update(first, member(0, hovering: true, lifted: true), at: 1)
            XCTAssertTrue(group.spot.isHovering)
            group.update(first, member(0, lifted: true), at: 2)
            XCTAssertTrue(group.spot.isVisible && group.spot.isLifted && group.spot.fades)
            XCTAssertFalse(group.spot.isHovering)
            group.update(second, member(40, hovering: true), at: 2 + delay)
            XCTAssertEqual(group.spot.slides, slides, "after \(delay)")
            XCTAssertTrue(group.spot.isHovering)
        }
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
