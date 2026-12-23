//
//  QueueLayoutTests.swift
//  LosslessCompanionTests
//
//  待播清單每一列在哪裡、換歌與移除之後誰是誰。
//

import XCTest
@testable import LosslessCompanion

final class QueueLayoutTests: XCTestCase {
    private func item(_ id: String, title: String? = nil) -> QueueItem {
        QueueItem(id: id, title: title ?? id, artist: "a", album: "b", duration: 200, route: .local, local: nil, stream: nil)
    }

    private func queue(_ count: Int, prefix: String = "s") -> [QueueItem] { (0..<count).map { item("\(prefix)\($0)") } }

    private func snapshot(_ items: [QueueItem], _ current: Int?) -> QueueSnapshot { QueueSnapshot().updated(to: items, current: current) }

    private func layout(_ count: Int, _ current: Int?, viewport: CGFloat = 600) -> QueueLayout {
        QueueLayout(sections: QueueSections(count: count, currentIndex: current), viewport: viewport)
    }

    // MARK: - 認得出同一首

    func testNextSongKeepsEveryRow() {
        let old = snapshot(queue(10), 2), new = old.updated(to: old.items, current: 3)
        XCTAssertEqual(new.serials, old.serials)
        XCTAssertEqual(new.currentSerial, old.serials[3])
        XCTAssertEqual(QueueChange(from: old, to: new, viewport: 600), .song)
    }

    func testRemovingARowKeepsTheOthers() {
        let items = queue(10), old = snapshot(items, 2)
        var fewer = items
        fewer.remove(at: 6)
        let new = old.updated(to: fewer, current: 2)
        var expected = old.serials
        expected.remove(at: 6)
        XCTAssertEqual(new.serials, expected)
        XCTAssertEqual(QueueChange(from: old, to: new, viewport: 600), .edit)
    }

    func testMovingARowKeepsItsIdentity() {
        var items = queue(6)
        let old = snapshot(items, 0)
        items.insert(items.remove(at: 4), at: 1)
        let new = old.updated(to: items, current: 0)
        XCTAssertEqual(new.serials[1], old.serials[4])
        XCTAssertEqual(Set(new.serials), Set(old.serials))
    }

    func testTheSameSongTwiceHasTwoRows() {
        let items = [item("a"), item("b"), item("a"), item("c")], old = snapshot(items, 0)
        XCTAssertEqual(Set(old.serials).count, 4)
        let new = old.updated(to: [items[0], items[1], items[3]], current: 0)
        XCTAssertEqual(new.serials, [old.serials[0], old.serials[1], old.serials[3]], "留下來的是前面那一首")
    }

    func testInsertedSongIsNewAndNeverReusesANumber() {
        let items = queue(4), old = snapshot(items, 0)
        let shorter = old.updated(to: Array(items.dropLast()), current: 0)
        let new = shorter.updated(to: [items[0], item("x")] + items[1...2], current: 0)
        XCTAssertFalse(old.serials.contains(new.serials[1]))
        XCTAssertEqual(new.serials[2], old.serials[1])
    }

    func testBetterMatchOnlyChangesTheContents() {
        let items = queue(3), old = snapshot(items, 1)
        var renamed = items
        renamed[2] = item("s2", title: "別的名字")
        let new = old.updated(to: renamed, current: 1)
        XCTAssertEqual(new.serials, old.serials)
        XCTAssertEqual(new.items[2].title, "別的名字")
        XCTAssertFalse(old.shows(renamed, current: 1))
        XCTAssertTrue(new.shows(renamed, current: 1))
    }

    func testRowsAlwaysShowTheRealSongs() {
        var generator = SystemRandomNumberGenerator()
        var items = queue(30), shown = snapshot(items, 0), next = 30
        for _ in 0..<300 {
            switch Int.random(in: 0..<4, using: &generator) {
            case 0 where items.count > 2: items.remove(at: Int.random(in: 0..<items.count, using: &generator))
            case 1:
                items.insert(item("s\(next)"), at: Int.random(in: 0...items.count, using: &generator))
                next += 1
            case 2: items.insert(items.remove(at: Int.random(in: 0..<items.count, using: &generator)), at: Int.random(in: 0..<items.count, using: &generator))
            default: items.insert(items.randomElement()!, at: Int.random(in: 0...items.count, using: &generator))
            }
            let current = Int.random(in: 0..<items.count, using: &generator)
            shown = shown.updated(to: items, current: current)
            XCTAssertEqual(shown.items, items)
            XCTAssertEqual(shown.serials.count, items.count)
            XCTAssertEqual(Set(shown.serials).count, items.count)
            XCTAssertEqual(shown.current, current)
        }
    }

    // MARK: - 怎麼過去

    func testFarJumpAndNewListFade() {
        let old = snapshot(queue(100), 2)
        XCTAssertEqual(QueueChange(from: old, to: old.updated(to: old.items, current: 14), viewport: 600), .song)
        XCTAssertEqual(QueueChange(from: old, to: old.updated(to: old.items, current: 15), viewport: 600), .replaced)
        XCTAssertEqual(QueueChange(from: old, to: old.updated(to: queue(5, prefix: "x"), current: 0), viewport: 600), .replaced)
        XCTAssertEqual(QueueChange(from: QueueSnapshot(), to: old, viewport: 600), .replaced)
    }

    func testClearingAndUndoingAreEdits() {
        let items = queue(20), old = snapshot(items, 4), cleared = old.updated(to: Array(items[0...4]), current: 4)
        XCTAssertEqual(QueueChange(from: old, to: cleared, viewport: 600), .edit)
        XCTAssertEqual(QueueChange(from: cleared, to: cleared.updated(to: items, current: 4), viewport: 600), .edit)
    }

    func testCurrentOutOfRangeIsNone() {
        XCTAssertNil(snapshot(queue(3), 7).current)
        XCTAssertNil(snapshot([], 0).currentSerial)
    }

    // MARK: - 位置

    func testRowsFollowEachOtherWithTheirHeadings() {
        let layout = layout(8, 3), row = QueueLayout.rowHeight, heading = QueueLayout.headingHeight
        XCTAssertEqual(layout.y(of: .played), 0)
        XCTAssertEqual(layout.y(ofRow: 0), heading)
        XCTAssertEqual(layout.y(of: .current), heading + row * 3)
        XCTAssertEqual(layout.y(ofRow: 3), layout.y(of: .current) + heading)
        XCTAssertEqual(layout.y(of: .upcoming), layout.y(ofRow: 3) + row)
        XCTAssertEqual(layout.y(ofRow: 4), layout.y(of: .upcoming) + heading)
        XCTAssertEqual(layout.y(ofRow: 7), layout.y(ofRow: 4) + row * 3)
        // 第一首在播時沒有「播放過」
        XCTAssertEqual(self.layout(3, 0).currentTop, 0)
        XCTAssertEqual(self.layout(3, nil).y(ofRow: 0), heading)
    }

    func testTheLastSongCanStillScrollToTheTop() {
        for (count, current) in [(1, 0), (20, 19), (20, 10), (900, 899)] {
            let layout = layout(count, current)
            XCTAssertGreaterThanOrEqual(layout.height - layout.viewport, layout.currentTop)
        }
    }

    /// 捲到哪裡，看得到的每一列都要在，而且不會把整份佇列都畫出來
    func testEveryVisibleRowIsDrawnAndNotManyMore() {
        let layout = layout(900, 300), serials = Array(0..<900)
        for offset in stride(from: CGFloat(0), through: layout.height - layout.viewport, by: 37) {
            let elements = layout.elements(from: QueueLayout.snapped(offset), serials: serials)
            let drawn = Set(elements.map(\.id))
            for index in 0..<900 {
                let y = layout.y(ofRow: index)
                if y + QueueLayout.rowHeight > offset, y < offset + layout.viewport { XCTAssertTrue(drawn.contains(.row(index)), "\(index) at \(offset)") }
            }
            for heading in [QueueLayout.Heading.played, .current, .upcoming] {
                let y = layout.y(of: heading)
                if y + QueueLayout.headingHeight > offset, y < offset + layout.viewport { XCTAssertTrue(drawn.contains(.heading(heading))) }
            }
            XCTAssertLessThan(elements.count, 30)
            XCTAssertEqual(drawn.count, elements.count)
        }
    }

    /// 上面看不到的歌被移除，看得到的不動；看得到的被移除，上面的不動
    func testRemovingAHiddenRowDoesNotMoveWhatIsVisible() {
        let items = queue(40), old = snapshot(items, 10), before = layout(40, 10), top = before.currentTop
        var fewer = items
        fewer.remove(at: 3)
        let new = old.updated(to: fewer, current: 9), after = layout(39, 9)
        XCTAssertEqual(QueueChange(from: old, to: new, viewport: 600), .edit)
        XCTAssertEqual(before.shift(of: old, to: new, in: after, from: top), -QueueLayout.rowHeight)

        fewer = items
        fewer.remove(at: 14)
        XCTAssertEqual(before.shift(of: old, to: old.updated(to: fewer, current: 10), in: layout(39, 10), from: top), 0)
    }
}
