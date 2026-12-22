//
//  InteractionTests.swift
//  LosslessCompanionTests
//

import XCTest
@testable import LosslessCompanion

final class InteractionTests: XCTestCase {
    // MARK: - 拖曳進度

    func testPressJumpsToThePointerAndThenFollowsItOneToOne() {
        var tracker = ScrubTracker()

        XCTAssertEqual(tracker.update(x: 50, width: 200, isFine: false), 0.25, accuracy: 1e-9)
        XCTAssertEqual(tracker.update(x: 100, width: 200, isFine: false), 0.5, accuracy: 1e-9)
        XCTAssertEqual(tracker.update(x: 20, width: 200, isFine: false), 0.1, accuracy: 1e-9)
    }

    func testOptionMovesOneTenthWithoutJumpingWhenToggled() {
        var tracker = ScrubTracker()
        _ = tracker.update(x: 100, width: 200, isFine: false)

        // 按下 Option 的那一刻位置不變
        XCTAssertEqual(tracker.update(x: 100, width: 200, isFine: true), 0.5, accuracy: 1e-9)
        XCTAssertEqual(tracker.update(x: 120, width: 200, isFine: true), 0.51, accuracy: 1e-9)
        // 放開 Option 也不跳
        XCTAssertEqual(tracker.update(x: 120, width: 200, isFine: false), 0.51, accuracy: 1e-9)
        XCTAssertEqual(tracker.update(x: 140, width: 200, isFine: false), 0.61, accuracy: 1e-9)
    }

    func testDraggingPastTheEndsStopsThereAndComesStraightBack() {
        var tracker = ScrubTracker()
        _ = tracker.update(x: 180, width: 200, isFine: false)

        XCTAssertEqual(tracker.update(x: 400, width: 200, isFine: false), 1)
        XCTAssertEqual(tracker.update(x: -50, width: 200, isFine: false), 0)
        XCTAssertEqual(tracker.update(x: 100, width: 200, isFine: false), 0.5, accuracy: 1e-9)
    }

    func testEachDragStartsAtItsOwnPosition() {
        var tracker = ScrubTracker()
        _ = tracker.update(x: 180, width: 200, isFine: false)
        tracker.end()

        XCTAssertEqual(tracker.update(x: 20, width: 200, isFine: false), 0.1, accuracy: 1e-9)
        XCTAssertEqual(tracker.update(x: 20, width: 0, isFine: false), 0.1, accuracy: 1e-9)
    }

    // MARK: - 列表的方向鍵

    func testArrowKeysStopAtBothEnds() {
        XCTAssertEqual(ListKeyboard.moved(from: 3, by: 1, count: 5), 4)
        XCTAssertEqual(ListKeyboard.moved(from: 4, by: 1, count: 5), 4)
        XCTAssertEqual(ListKeyboard.moved(from: 0, by: -1, count: 5), 0)
    }

    func testArrowKeysStartFromTheNearestEnd() {
        XCTAssertEqual(ListKeyboard.moved(from: nil, by: 1, count: 5), 0)
        XCTAssertEqual(ListKeyboard.moved(from: nil, by: -1, count: 5), 4)
        XCTAssertNil(ListKeyboard.moved(from: nil, by: 1, count: 0))
    }

    // MARK: - 上一頁

    func testGoingBackClosesThePlayerBeforeLeavingThePage() {
        let navigation = NavigationModel()
        XCTAssertFalse(navigation.canGoBack)

        navigation.open(.streamArtist("A"))
        navigation.showsPlayer = true
        navigation.goBack()
        XCTAssertFalse(navigation.showsPlayer)
        XCTAssertEqual(navigation.path.count, 1)

        navigation.goBack()
        XCTAssertTrue(navigation.path.isEmpty)
        XCTAssertFalse(navigation.canGoBack)
    }

    // MARK: - 窄視窗的控制列

    private func wrapped(_ widths: [CGFloat], in width: CGFloat) -> [CGRect] {
        WrappingRow.frames(of: widths.map { CGSize(width: $0, height: $0 == 100 ? 30 : 20) }, width: width, spacing: 16, lineSpacing: 10)
    }

    func testControlsWrapOnlyWhenTheLineIsFull() {
        XCTAssertEqual(wrapped([230, 260], in: 506).map(\.minX), [0, 246])
        // 對齊像素時少掉的零頭不算放不下
        XCTAssertEqual(wrapped([230, 260], in: 505.6).map(\.minX), [0, 246])

        let narrow = wrapped([230, 260, 72], in: 400)
        XCTAssertEqual(narrow.map(\.minX), [0, 0, 276])
        XCTAssertEqual(narrow.map(\.minY), [0, 30, 30])
        XCTAssertLessThanOrEqual(narrow.map(\.maxX).max() ?? 0, 400)
    }

    func testControlsOnOneLineAreCentred() {
        XCTAssertEqual(wrapped([50, 100], in: 400).map(\.midY), [15, 15])
        // 比整行還寬的元件自己佔一行，不會留下空行
        XCTAssertEqual(wrapped([600, 50], in: 400).map(\.minY), [0, 30])
    }

    // MARK: - 文字對比

    private func channels(_ hex: UInt32) -> [Double] {
        [hex >> 16 & 0xFF, hex >> 8 & 0xFF, hex & 0xFF].map { Double($0) / 255 }
    }

    private func luminance(_ channels: [Double]) -> Double {
        let linear = channels.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    private func contrast(of ink: UInt32, alpha: Double, on background: UInt32) -> Double {
        let under = channels(background)
        let blended = zip(channels(ink), under).map { $0 * alpha + $1 * (1 - alpha) }
        let (l1, l2) = (luminance(blended), luminance(under))
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    func testSecondaryTextIsReadableInEveryTheme() throws {
        for theme in ColorTheme.allCases where theme != .standard {
            for isDark in [false, true] {
                let palette = try XCTUnwrap(theme.palette(isDark: isDark))
                let surfaces = ["background": palette.background, "sidebar top": palette.sidebarTop, "sidebar bottom": palette.sidebarBottom]
                for (surface, color) in surfaces {
                    XCTAssertGreaterThanOrEqual(contrast(of: palette.ink, alpha: Theme.secondaryInkAlpha, on: color), 4.5,
                                                "\(theme) \(isDark ? "dark" : "light"): secondary text on \(surface)")
                }
            }
        }
    }
}
