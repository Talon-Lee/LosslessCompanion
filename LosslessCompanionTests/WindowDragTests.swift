//
//  WindowDragTests.swift
//  LosslessCompanionTests
//

import SwiftUI
import XCTest
@testable import LosslessCompanion

final class WindowDragTests: XCTestCase {
    private func shield(in root: NSView) -> WindowDragShieldView? {
        if let view = root as? WindowDragShieldView { return view }
        return root.subviews.lazy.compactMap { self.shield(in: $0) }.first
    }

    private func hosted<Content: View>(_ content: Content, size: CGSize) -> NSView {
        let hosting = NSHostingView(rootView: content)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        return hosting
    }

    func testOnlyTheTopStripOfTheBarIsLeftForDragging() throws {
        let root = hosted(Color.clear.frame(width: 800, height: 96).holdsWindow(top: WindowDrag.stripHeight), size: CGSize(width: 800, height: 96))
        let view = try XCTUnwrap(shield(in: root))
        let frame = view.convert(view.bounds, to: root)

        XCTAssertEqual(frame.width, 800)
        XCTAssertEqual(root.isFlipped ? frame.minY : 96 - frame.maxY, WindowDrag.stripHeight)
        XCTAssertEqual(frame.height, 96 - WindowDrag.stripHeight)
        // 夠窄，音量與傳輸鍵的感應範圍都在它下面
        XCTAssertLessThan(WindowDrag.stripHeight, (96 - 40) / 2)
    }

    func testMarginReachesBeyondTheControls() throws {
        let root = hosted(Color.clear.frame(width: 100, height: 40).holdsWindow(margin: 20), size: CGSize(width: 300, height: 200))
        let view = try XCTUnwrap(shield(in: root))

        XCTAssertEqual(view.bounds.size, CGSize(width: 140, height: 80))
    }

    /// 標題列的範圍是系統算的，只扣掉符合這些條件的視圖
    func testSystemKeepsTheTitlebarOffTheShield() throws {
        let view = WindowDragShieldView(frame: NSRect(x: 0, y: 0, width: 50, height: 20))

        XCTAssertFalse(view.mouseDownCanMoveWindow)
        XCTAssertFalse(view.canBecomeKeyView)
        XCTAssertNil(view.hitTest(NSPoint(x: 5, y: 5)))
        let key = "_opaqueRectForWindowMoveWhenInTitlebar"
        guard view.responds(to: Selector((key))) else { throw XCTSkip("系統換了做法，要重新確認標題列的範圍") }
        XCTAssertEqual((view.value(forKey: key) as? NSValue)?.rectValue, view.bounds)
    }
}
