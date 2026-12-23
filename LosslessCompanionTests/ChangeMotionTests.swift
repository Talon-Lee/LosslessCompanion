//
//  ChangeMotionTests.swift
//  LosslessCompanionTests
//
//  內容改變時的動畫：什麼時候要動、什麼時候直接換、數字怎麼合併。畫面本身用 watch 逐格看。
//

import SwiftUI
import XCTest
@testable import LosslessCompanion

@MainActor
final class ChangeMotionTests: XCTestCase {
    // MARK: - 播放中的長條

    func testPlayingBarsLoopWithoutASeamAndStayInside() {
        for index in PlayingBars.waves.indices {
            XCTAssertEqual(PlayingBars.height(of: index, at: 0), PlayingBars.height(of: index, at: PlayingBars.period), accuracy: 0.001)
            let step = 1.0 / 60
            XCTAssertEqual(PlayingBars.height(of: index, at: step) - PlayingBars.height(of: index, at: 0),
                           PlayingBars.height(of: index, at: PlayingBars.period + step) - PlayingBars.height(of: index, at: PlayingBars.period), accuracy: 0.001)
            let heights = stride(from: 0, to: PlayingBars.period, by: 0.05).map { PlayingBars.height(of: index, at: $0) }
            XCTAssertGreaterThanOrEqual(heights.min()!, PlayingBars.restingHeight - 0.001)
            XCTAssertLessThanOrEqual(heights.max()!, PlayingBars.maxHeight + 0.001)
            XCTAssertGreaterThan(heights.max()! - heights.min()!, 6, "看得出在動")
        }
    }

    // MARK: - 側欄

    /// 側欄收起時播放列讓開視窗按鈕；側欄進來的途中，這一欄超出視窗的部分不排內容
    func testTheDetailColumnMakesRoomForTheWindowButtonsAndStaysInTheWindow() {
        let edges = DetailEdges()
        edges.windowWidth = 1180
        edges.frame = 236...1180
        XCTAssertEqual(edges.buttonsInset, 0)
        XCTAssertEqual(edges.overflow, 0)
        edges.frame = 0...1180
        XCTAssertEqual(edges.buttonsInset, 130)
        edges.frame = 100...1280
        XCTAssertEqual(edges.buttonsInset, 30)
        XCTAssertEqual(edges.overflow, 100)
    }

    // MARK: - 鍵盤與滑鼠

    func testOnlyAFreshKeyPressCountsAsTheKeyboard() {
        XCTAssertTrue(Motion.isKeyboard(.keyDown, at: 10, now: 10.1))
        XCTAssertTrue(Motion.isKeyboard(.keyUp, at: 10, now: 10.1))
        XCTAssertFalse(Motion.isKeyboard(.keyDown, at: 10, now: 12), "兩秒前的按鍵和現在的換歌無關")
        XCTAssertFalse(Motion.isKeyboard(.leftMouseUp, at: 10, now: 10.1))
        XCTAssertFalse(Motion.isKeyboard(.scrollWheel, at: 10, now: 10))
    }

    // MARK: - 換頁

    /// 打字過程中一直是同一頁，只有進出搜尋與換頁才淡入
    func testTypingInTheSearchFieldStaysOnOnePage() {
        let navigation = NavigationModel()
        navigation.open(.songs)
        XCTAssertEqual(MainPageKey(navigation), .page(.songs))
        navigation.searchText = "a"
        XCTAssertEqual(MainPageKey(navigation), .search)
        navigation.searchText = "ab"
        XCTAssertEqual(MainPageKey(navigation), .search)
        navigation.searchText = ""
        XCTAssertEqual(MainPageKey(navigation), .page(.songs))
    }

    // MARK: - 換歌的方向

    func testTheTitleMovesOnlyToANeighbour() {
        let direction = SwapDirection()
        direction.follow(3)
        XCTAssertEqual(direction.sign, 0, "第一次出現不動")
        direction.follow(4)
        XCTAssertEqual(direction.sign, 1)
        direction.follow(4)
        XCTAssertEqual(direction.sign, 1, "重算畫面不會改變方向")
        direction.follow(3)
        XCTAssertEqual(direction.sign, -1)
        direction.follow(20)
        XCTAssertEqual(direction.sign, 0, "跳到遠處的歌只淡，不移動")
        direction.follow(nil)
        direction.follow(21)
        XCTAssertEqual(direction.sign, 0)
    }

    func testReduceMotionKeepsTheTitleInPlace() {
        XCTAssertEqual(SwapDirection.offset(0, sign: 1, side: 1, reduceMotion: false), SwapDirection.distance)
        XCTAssertEqual(SwapDirection.offset(0, sign: 1, side: -1, reduceMotion: false), -SwapDirection.distance)
        XCTAssertEqual(SwapDirection.offset(1, sign: 1, side: 1, reduceMotion: false), 0)
        XCTAssertEqual(SwapDirection.offset(0, sign: 1, side: 1, reduceMotion: true), 0)
    }

    // MARK: - 轉圈

    func testAQuickLoadNeverShowsTheSpinner() async {
        let flag = LateFlag(delay: 0.08)
        flag.update(true)
        XCTAssertFalse(flag.isOn)
        try? await Task.sleep(for: .milliseconds(20))
        flag.update(false)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(flag.isOn)
    }

    func testASlowLoadShowsTheSpinnerAndHidesItAtOnce() async {
        let flag = LateFlag(delay: 0.03)
        flag.update(true)
        await wait { flag.isOn }
        XCTAssertTrue(flag.isOn)
        flag.update(false)
        XCTAssertFalse(flag.isOn)
    }

    // MARK: - 加入待播

    func testAdditionsAddUpWhileTheCountIsShowing() async {
        let additions = QueueAdditions(stay: 0.1)
        var announced = [Int]()
        additions.announce = { announced.append($0) }
        additions.add(0)
        XCTAssertNil(additions.text)
        XCTAssertEqual(additions.stamp, 0)
        additions.add(3)
        XCTAssertEqual(additions.text, "+3")
        additions.add(12)
        XCTAssertEqual(additions.text, "+15")
        XCTAssertEqual(additions.stamp, 2, "每加一次脹一下")
        XCTAssertEqual(announced, [3, 12], "旁白每次說這次加了幾首")
        await wait { additions.count == nil }
        XCTAssertNil(additions.text)
        additions.add(1)
        XCTAssertEqual(additions.text, "+1", "消失之後重新算")
    }

    func testAVeryLargeAdditionStillFitsTheButton() {
        let additions = QueueAdditions(stay: 5)
        additions.announce = { _ in }
        additions.add(4200)
        XCTAssertEqual(additions.text, "999+")
        XCTAssertEqual(additions.count, 4200)
    }

    /// 等到條件成立，最多兩秒：忙碌的機器上計時會晚一點
    private func wait(until isDone: () -> Bool) async {
        for _ in 0..<200 where !isDone() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    // MARK: - 換主題

    func testThemeOpensFromAFreshClickAndOtherwiseFades() {
        func style(_ type: NSEvent.EventType?, age: TimeInterval = 0.01, reduceMotion: Bool = false) -> RevealStyle {
            .choose(eventType: type, age: age, location: CGPoint(x: 30, y: 40), reduceMotion: reduceMotion)
        }
        XCTAssertEqual(style(.leftMouseUp), .circle(from: CGPoint(x: 30, y: 40)))
        XCTAssertEqual(style(.leftMouseDown), .circle(from: CGPoint(x: 30, y: 40)))
        XCTAssertEqual(style(.keyDown), .fade, "鍵盤沒有按下的地方")
        XCTAssertEqual(style(nil), .fade, "系統或輔助使用換的")
        XCTAssertEqual(style(.leftMouseUp, age: 5), .fade, "很久以前的點擊")
        XCTAssertEqual(style(.leftMouseUp, reduceMotion: true), .fade)
    }

    func testThemeCircleReachesTheFarthestCorner() {
        let size = CGSize(width: 300, height: 400)
        XCTAssertEqual(RevealStyle.radius(from: .zero, in: size), 500, accuracy: 0.001)
        XCTAssertEqual(RevealStyle.radius(from: CGPoint(x: 300, y: 400), in: size), 500, accuracy: 0.001)
        XCTAssertEqual(RevealStyle.radius(from: CGPoint(x: 150, y: 200), in: size), 250, accuracy: 0.001)
    }

    /// 沒有視窗可拍時（縮到 Dock、測試中）也一定要換
    func testThemeChangesEvenWithoutAWindow() {
        var changed = false
        ThemeReveal.shared.perform { changed = true }
        XCTAssertTrue(changed)
    }

    /// 畫面讀了主題的顏色，換主題時就要自己更新；設成同一個主題不算
    func testThemeColoursAreObserved() {
        let before = Theme.current
        defer { Theme.current = before }
        Theme.current = .snowCountry
        var updates = 0, posts = 0
        let observer = NotificationCenter.default.addObserver(forName: Theme.didChange, object: nil, queue: nil) { _ in posts += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        withObservationTracking { _ = Theme.ink } onChange: { updates += 1 }
        Theme.current = .snowCountry
        XCTAssertEqual([updates, posts], [0, 0])
        Theme.current = .harborDawn
        XCTAssertEqual([updates, posts], [1, 1])
    }

    /// 只拿掉系統加的淡入淡出，自己的動畫不動
    func testOnlyTheSystemFadesAreDropped() {
        let root = CALayer(), glass = CALayer(), bar = CALayer()
        root.addSublayer(glass)
        glass.addSublayer(bar)
        bar.add(CATransition(), forKey: kCATransition)
        bar.add(CABasicAnimation(keyPath: "position"), forKey: "slide")
        glass.add(CABasicAnimation(keyPath: "opacity"), forKey: kCATransition)
        ThemeReveal.dropSystemFades(under: root)
        XCTAssertEqual(bar.animationKeys(), ["slide"])
        XCTAssertEqual(glass.animationKeys(), [kCATransition])
    }

    /// 圖層的值一開始就是「已經開完」，所以動畫還沒算到開始的那一格要停在舊的樣子，不然整個視窗會閃出新的顏色
    func testTheOldLookIsHeldUntilTheRevealBegins() throws {
        let picture = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?.cgImage)
        for style in [RevealStyle.circle(from: CGPoint(x: 30, y: 40)), .fade] {
            let cover = RevealCover(frame: CGRect(x: 0, y: 0, width: 300, height: 400), picture: picture)
            cover.start(style)
            let layer = try XCTUnwrap(cover.layer), animated = layer.mask ?? layer
            let animation = try XCTUnwrap(animated.animationKeys()?.first.flatMap(animated.animation))
            XCTAssertEqual(animation.fillMode, .backwards, "\(style)")
        }
    }

    // MARK: - 清單多了或少了幾列

    /// 離開的比補上來的早走一步，字才不會疊在一起
    func testRowsThatLeaveCloseTheGapSlowerThanRowsThatArriveOpenIt() throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "「減少動態效果」時不移動")
        let change = RowChange()
        _ = change.animation(for: 507, in: "tracks")
        XCTAssertEqual(change.animation(for: 505, in: "tracks"), Motion.collapse)
        XCTAssertEqual(change.animation(for: 507, in: "tracks"), Motion.reveal)
    }

    func testOnlyRowsJustAddedFadeIn() {
        let arrivals = RowArrivals<String>()
        arrivals.follow(["a", "b"], animates: true, now: 10)
        XCTAssertFalse(arrivals.isNew("a", now: 10), "第一次出現")
        arrivals.follow(["a", "b", "c"], animates: true, now: 20)
        XCTAssertTrue(arrivals.isNew("c", now: 20))
        XCTAssertFalse(arrivals.isNew("a", now: 20))
        arrivals.follow(["a", "b", "c"], animates: true, now: 20.1)
        XCTAssertTrue(arrivals.isNew("c", now: 20.1), "同一次更新裡可能重畫好幾次")
        XCTAssertFalse(arrivals.isNew("c", now: 21), "捲出去再捲回來不能又淡一次")
        arrivals.follow(["a", "b", "c", "d"], animates: false, now: 30)
        XCTAssertFalse(arrivals.isNew("d", now: 30), "鍵盤造成的直接出現")
        arrivals.follow((0...RowChange.limit + 5).map(String.init), animates: true, now: 40)
        XCTAssertFalse(arrivals.isNew("0", now: 40), "換掉一整批")
    }

    func testOnlyAFewHandledRowsCollapse() throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "「減少動態效果」時不移動")
        let change = RowChange()
        XCTAssertNil(change.animation(for: 507, in: "tracks"), "第一次出現")
        XCTAssertNotNil(change.animation(for: 505, in: "tracks"), "標記了兩首")
        XCTAssertNotNil(change.animation(for: 505, in: "tracks"), "同一次更新裡可能重畫好幾次")
        XCTAssertNotNil(change.animation(for: 507, in: "tracks"), "復原")
        XCTAssertNil(change.animation(for: 507 + RowChange.limit + 1, in: "tracks"), "同步帶來一整批")
        XCTAssertNil(change.animation(for: 520, in: "reviewed"), "切換到另一份清單，列數剛好差不多")
        XCTAssertNotNil(change.animation(for: 519, in: "reviewed"))
    }
}
