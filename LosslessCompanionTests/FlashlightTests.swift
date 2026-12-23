//
//  FlashlightTests.swift
//  LosslessCompanionTests
//
//  選取底色與它的光：路徑、中途改變、列表與底部「設定」的交接、文字在光底下的對比。
//

import SwiftUI
import XCTest
@testable import LosslessCompanion

@MainActor
final class FlashlightTests: XCTestCase {
    private let first = CGRect(x: 8, y: 0, width: 220, height: 28)
    private let far = CGRect(x: 8, y: 320, width: 220, height: 28)
    private let start: CFTimeInterval = 1000

    private func stage() -> LightStage {
        let stage = LightStage(look: LightStage.Look.row)
        stage.frame = CGRect(x: 0, y: 0, width: 236, height: 600)
        stage.jump(to: first)
        return stage
    }

    // MARK: - 路徑

    func testGlideArrivesWithoutOvershooting() {
        var glide = Glide(CGFloat(0))
        glide.head(to: 100, over: LightMotion.pill, now: start)
        var last: CGFloat = 0
        for step in 0...120 {
            let value = glide.value(at: start + Double(step) / 120)
            XCTAssertGreaterThanOrEqual(value, last - 0.001)
            XCTAssertLessThanOrEqual(value, 100.001)
            last = value
        }
        XCTAssertGreaterThan(glide.value(at: start + 0.16), 63)
        XCTAssertGreaterThan(glide.value(at: start + 0.5), 99)
        XCTAssertLessThan(glide.settlesAt(within: 0.1) - start, 0.8)
    }

    func testInterruptedGlideKeepsPositionAndSpeed() {
        var glide = Glide(CGFloat(0))
        glide.head(to: 100, over: LightMotion.pill, now: start)
        let now = start + 0.07, position = glide.value(at: now), speed = glide.velocity(at: now)
        glide.head(to: -50, over: LightMotion.pill, now: now)
        XCTAssertEqual(glide.value(at: now), position, accuracy: 0.001)
        XCTAssertEqual(glide.velocity(at: now), speed, accuracy: 0.5)
        XCTAssertGreaterThan(speed, 0)
        // 帶著原來的速度多走一點才回頭
        XCTAssertGreaterThan(glide.value(at: now + 0.01), position)
        XCTAssertEqual(glide.value(at: now + 2), -50, accuracy: 0.01)
    }

    func testDelayedGlideFinishesTheOldWayFirst() {
        var glide = Glide(CGFloat(0))
        glide.head(to: 100, over: LightMotion.pill, now: start)
        let old = glide, now = start + 0.05
        glide.head(to: 0, over: LightMotion.light, after: 0.035, now: now)
        for step in 0..<7 {
            let time = now + Double(step) * 0.005
            XCTAssertEqual(glide.value(at: time), old.value(at: time), accuracy: 0.001)
        }
        XCTAssertEqual(glide.value(at: now + 2), 0, accuracy: 0.01)
    }

    func testCarryMovesTheWholePath() {
        var glide = Glide(CGFloat(0))
        glide.head(to: 100, over: LightMotion.pill, now: start)
        let before = glide
        glide.carry(to: 132)
        for time in [0, 0.05, 0.2, 1] {
            XCTAssertEqual(glide.value(at: start + time), before.value(at: start + time) + 32, accuracy: 0.001)
            XCTAssertEqual(glide.velocity(at: start + time), before.velocity(at: start + time), accuracy: 0.001)
        }
        XCTAssertEqual(glide.target, 132)
    }

    // MARK: - 底色與光

    func testLightTrailsThePillAndCatchesUp() {
        let stage = stage()
        let resting = stage.sample(at: start)
        XCTAssertEqual(resting.trail, 0)
        XCTAssertEqual(resting.glint, 1)
        stage.slide(to: far, now: start)

        let moving = stage.sample(at: start + 0.1)
        XCTAssertGreaterThan(moving.pill.minY, first.minY + 40)
        XCTAssertLessThan(moving.glow.y, moving.pill.minY - 20, "光落在底色後面")
        XCTAssertGreaterThan(moving.trail, 0.2)
        XCTAssertLessThan(moving.glint, 0.5)
        XCTAssertEqual(moving.shown, 1)

        let settled = stage.sample(at: stage.settlesAt + 0.01)
        XCTAssertEqual(settled.pill.minY, far.minY, accuracy: 0.2)
        XCTAssertEqual(settled.spill.y, 0, accuracy: 0.3)
        XCTAssertEqual(settled.trail, 0, accuracy: 0.001)
        XCTAssertEqual(settled.glint, 1, accuracy: 0.001)
        XCTAssertLessThan(stage.settlesAt - start, 1)
    }

    func testChangingTargetMidwayDoesNotJump() {
        let stage = stage()
        stage.slide(to: far, now: start)
        let now = start + 0.09, before = stage.sample(at: now)
        stage.slide(to: CGRect(x: 8, y: 64, width: 220, height: 28), now: now)
        let after = stage.sample(at: now)
        XCTAssertEqual(after.pill.minY, before.pill.minY, accuracy: 0.01)
        XCTAssertEqual(after.glow.y, before.glow.y, accuracy: 0.01)
        XCTAssertEqual(after.shown, before.shown, accuracy: 0.001)
        XCTAssertEqual(stage.sample(at: now + 2).pill.minY, 64, accuracy: 0.05)
    }

    func testRowMovedWhileSlidingTakesThePillAlong() {
        let stage = stage()
        stage.slide(to: far, now: start)
        let before = stage.sample(at: start + 0.1)
        stage.carry(to: far.offsetBy(dx: 0, dy: 32))
        let after = stage.sample(at: start + 0.1)
        XCTAssertEqual(after.pill.minY, before.pill.minY + 32, accuracy: 0.01)
        XCTAssertEqual(after.glow.y, before.glow.y + 32, accuracy: 0.01)
    }

    /// 待播清單的走動由清單自己做，舞台只畫光落後多少
    func testCarriedSlideHoldsThePillStill() {
        let stage = stage()
        stage.slide(to: far, isCarried: true, now: start)
        for time in [0, 0.05, 0.1, 0.3, 1] {
            XCTAssertEqual(stage.sample(at: start + time).pill.minY, far.minY, accuracy: 0.001)
        }
        XCTAssertLessThan(stage.sample(at: start + 0.1).spill.y, -10)
        XCTAssertEqual(stage.sample(at: start + 2).spill.y, 0, accuracy: 0.05)
    }

    // MARK: - 列表與底部的「設定」

    func testHandOffMovesOnlyTheLight() {
        let list = stage(), footer = LightStage(look: LightStage.Look.row)
        let button = CGRect(x: 0, y: 0, width: 220, height: 28)
        list.leave(toward: 1, now: start)
        footer.arrive(at: button, from: -1, now: start)
        for step in 0...60 {
            let time = start + Double(step) / 120
            let leaving = list.sample(at: time), arriving = footer.sample(at: time)
            XCTAssertEqual(leaving.pill, first, "底色留在原地")
            XCTAssertEqual(arriving.pill, button)
            XCTAssertLessThan(leaving.shown + arriving.shown, 1.05, "不會同時有兩塊")
            XCTAssertGreaterThanOrEqual(leaving.glow.y, 0)
            XCTAssertLessThanOrEqual(arriving.glow.y, 0.001)
        }
        XCTAssertLessThan(footer.sample(at: start).glow.y, -30, "光從列表那個方向進來")
        XCTAssertEqual(list.sample(at: start + 1).shown, 0, accuracy: 0.01)
        XCTAssertEqual(footer.sample(at: start + 1).shown, 1, accuracy: 0.01)
        XCTAssertEqual(footer.sample(at: start + 2).glow.y, 0, accuracy: 0.05)
    }

    func testComingBackDuringHandOffDoesNotRestart() {
        let list = stage()
        list.leave(toward: 1, now: start)
        let now = start + 0.03, before = list.sample(at: now)
        XCTAssertGreaterThan(before.shown, 0.3)
        list.arrive(at: first, from: 1, now: now)
        XCTAssertEqual(list.sample(at: now).shown, before.shown, accuracy: 0.001)
        XCTAssertEqual(list.sample(at: now).glow.y, before.glow.y, accuracy: 0.001)
        XCTAssertEqual(list.sample(at: now + 2).shown, 1, accuracy: 0.001)
    }

    // MARK: - 真的表格

    private final class Rows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var names: [String]
        let light: SelectionLight
        init(_ names: [String], light: SelectionLight) { (self.names, self.light) = (names, light) }
        func numberOfRows(in tableView: NSTableView) -> Int { names.count }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let spot = LightSpotView()
            spot.set(names[row], light: light)
            return spot
        }
    }

    private struct Sidebar {
        let window: NSWindow, table: NSTableView, rows: Rows, light: SelectionLight, footer: LightStage
    }

    /// 上面一份表格，底下一顆「設定」，和主側欄一樣
    private func sidebar(_ names: [String]) -> Sidebar {
        let light = SelectionLight(lightsEdge: true), rows = Rows(names, light: light)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 236, height: 400), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = window.contentView!
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 40, width: 236, height: 360))
        let table = NSTableView(frame: scroll.bounds)
        table.addTableColumn(NSTableColumn(identifier: .init("name")))
        table.rowHeight = 32
        table.intercellSpacing = .zero
        table.headerView = nil
        table.dataSource = rows
        table.delegate = rows
        scroll.documentView = table
        content.addSubview(scroll)
        let footer = LightStage(look: LightStage.Look.row)
        footer.frame = CGRect(x: 8, y: 6, width: 220, height: 28)
        content.addSubview(footer)
        light.open(footer)
        let settings = LightSpotView(frame: footer.bounds)
        footer.addSubview(settings)
        settings.set("設定", light: light)
        table.reloadData()
        content.layoutSubtreeIfNeeded()
        return Sidebar(window: window, table: table, rows: rows, light: light, footer: footer)
    }

    private func frame(_ row: Int, in sidebar: Sidebar) -> CGRect {
        sidebar.table.rect(ofRow: row).insetBy(dx: Theme.selectionInset, dy: SelectionRow.verticalInset)
    }

    func testOnePillFollowsTheSelectionInATable() throws {
        let sidebar = sidebar(["首頁", "歌手", "專輯", "歌曲"])
        sidebar.light.follow("首頁")
        sidebar.window.contentView?.layoutSubtreeIfNeeded()
        let stage = try XCTUnwrap(sidebar.light.debugStage)
        XCTAssertEqual(stage.rect.target.minY, frame(0, in: sidebar).minY, accuracy: 0.5)

        sidebar.light.press("歌曲")
        XCTAssertTrue(sidebar.light.debugStage === stage, "同一塊底色")
        XCTAssertEqual(stage.rect.target.minY, frame(3, in: sidebar).minY, accuracy: 0.5)
        XCTAssertEqual(sidebar.table.subviews.filter { $0 is LightStage }.count, 1)
    }

    /// SwiftUI 把換下來的列藏在分組標題的列裡，標記還在。底色與滑過的底色都不能跑到標題上
    func testMarkersParkedInsideAHeadingAreIgnored() throws {
        let sidebar = sidebar(["首頁", "標題", "歌手", "歌曲"])
        let heading = try XCTUnwrap(sidebar.table.rowView(atRow: 1, makeIfNecessary: true))
        let parked = NSView(frame: heading.bounds)
        parked.isHidden = true
        heading.addSubview(parked)
        // 標記沒有順序，多放幾個才一定碰得到
        for _ in 0..<16 {
            let spot = LightSpotView()
            spot.set("歌曲", light: sidebar.light)
            parked.addSubview(spot)
        }
        sidebar.light.follow("首頁")
        sidebar.window.contentView?.layoutSubtreeIfNeeded()
        sidebar.light.press("歌曲")
        let stage = try XCTUnwrap(sidebar.light.debugStage)
        XCTAssertEqual(stage.rect.target.minY, frame(3, in: sidebar).minY, accuracy: 0.5)
        sidebar.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(stage.rect.target.minY, frame(3, in: sidebar).minY, accuracy: 0.5)
        let hovered = sidebar.light.spot(at: CGPoint(x: 100, y: sidebar.table.rect(ofRow: 1).midY), in: stage)
        XCTAssertNotEqual(hovered?.item, "歌曲")
    }

    func testPillStaysWithItsRowWhenARowAboveIsRemoved() throws {
        let sidebar = sidebar(["首頁", "歌手", "專輯", "歌曲"])
        sidebar.light.follow("歌曲")
        sidebar.window.contentView?.layoutSubtreeIfNeeded()
        let stage = try XCTUnwrap(sidebar.light.debugStage)
        sidebar.rows.names.remove(at: 1)
        sidebar.table.removeRows(at: [1], withAnimation: [])
        sidebar.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(stage.rect.target.minY, frame(2, in: sidebar).minY, accuracy: 0.5)
        XCTAssertTrue(stage.isShown)
    }

    func testPillLeavesWhenItsRowIsGone() throws {
        let sidebar = sidebar(["首頁", "歌手", "專輯"])
        sidebar.light.follow("歌手")
        sidebar.window.contentView?.layoutSubtreeIfNeeded()
        let stage = try XCTUnwrap(sidebar.light.debugStage)
        XCTAssertTrue(stage.isShown)
        sidebar.rows.names = ["搜尋結果"]
        sidebar.table.reloadData()
        sidebar.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(stage.isShown)
    }

    func testListAndSettingsAreNeverLitTogether() throws {
        let sidebar = sidebar(["首頁", "歌手"])
        sidebar.light.follow("首頁")
        sidebar.window.contentView?.layoutSubtreeIfNeeded()
        let list = try XCTUnwrap(sidebar.light.debugStage)
        sidebar.light.press("設定")
        XCTAssertTrue(sidebar.light.debugStage === sidebar.footer)
        XCTAssertFalse(list.isShown)
        XCTAssertTrue(sidebar.footer.isShown)
        sidebar.light.press("歌手")
        XCTAssertTrue(list.isShown)
        XCTAssertFalse(sidebar.footer.isShown)
        XCTAssertEqual(list.rect.target.minY, frame(1, in: sidebar).minY, accuracy: 0.5)
    }

    // MARK: - 滑過與按下

    /// 按下的那一列要亮到底色過來為止，跳得越遠等得越久
    func testThePressedRowStaysLitUntilThePillArrives() throws {
        let near = CGRect(x: 8, y: 32, width: 220, height: 28)
        var waits = [TimeInterval]()
        for target in [near, far] {
            let stage = stage()
            stage.slide(to: target, now: start)
            let wait = try XCTUnwrap(stage.reaches(target, after: start))
            XCTAssertEqual(stage.sample(at: start + wait).pill.minY, target.minY, accuracy: 1)
            XCTAssertGreaterThan(abs(stage.sample(at: start + wait * 0.6).pill.minY - target.minY), 1, "還沒到就不能淡")
            waits.append(wait)
        }
        XCTAssertGreaterThan(waits[1], waits[0])
        XCTAssertLessThan(waits[1], 0.5)
    }

    func testOnlyTheRowThePillIsHeadingForWaits() {
        let stage = stage()
        stage.slide(to: far, now: start)
        XCTAssertNil(stage.reaches(first, after: start))
        stage.hide(fades: false)
        XCTAssertNil(stage.reaches(far, after: start))
    }

    /// 滑過與按下都比選取底淺，每一套主題、深色淺色都一樣
    func testHoverIsWeakerThanTheSelectionInEveryTheme() throws {
        let before = Theme.current
        defer { Theme.current = before }
        for theme in ColorTheme.allCases {
            Theme.current = theme
            for isDark in [false, true] {
                let palette = theme.palette(isDark: isDark)
                // 側欄是漸層，上下兩端都要成立；預設主題是系統材質，用接近的灰
                let pages = palette.map { [Theme.color($0.sidebarTop), Theme.color($0.sidebarBottom)] } ?? [NSColor(white: isDark ? 0.12 : 0.97, alpha: 1)]
                try XCTUnwrap(NSAppearance(named: isDark ? .darkAqua : .aqua)).performAsCurrentDrawingAppearance {
                    let selection = Theme.selectionNSColor.usingColorSpace(.sRGB) ?? .black, level = Theme.rowLevel(isDark: isDark)
                    for page in pages {
                        func strength(_ color: NSColor, _ alpha: Double) -> Double {
                            Theme.contrast(Theme.mix(page, color.withAlphaComponent(1), alpha), page)
                        }
                        let ink = palette.map { Theme.color($0.ink) } ?? (isDark ? .white : .black)
                        let selected = strength(selection, selection.alphaComponent)
                        XCTAssertLessThan(strength(ink, level.hover), strength(ink, level.press), "\(theme) dark=\(isDark)")
                        XCTAssertLessThan(strength(ink, level.press), selected, "\(theme) dark=\(isDark)")
                    }
                }
            }
        }
    }

    /// 選取底色畫在圖層裡，SwiftUI 不會替它更新：換主題的那一刻自己換成新的顏色
    func testTheSelectionTakesTheNewThemeAtOnce() throws {
        let before = Theme.current
        defer { Theme.current = before }
        for look in [LightStage.Look.row, .queue, .segment] {
            Theme.current = .snowCountry
            let stage = LightStage(look: look)
            stage.appearance = NSAppearance(named: .darkAqua)
            stage.frame = CGRect(x: 0, y: 0, width: 236, height: 600)
            stage.jump(to: first)
            func colors(_ layer: CALayer) -> [CGColor] { [layer.backgroundColor].compactMap { $0 } + (layer.sublayers ?? []).flatMap(colors) }
            func expected() -> CGColor {
                var color = CGColor.clear
                stage.effectiveAppearance.performAsCurrentDrawingAppearance { color = look.fill.color.cgColor }
                return color
            }
            let old = expected(), layer = try XCTUnwrap(stage.layer)
            XCTAssertTrue(colors(layer).contains(old))
            Theme.current = .harborDawn
            XCTAssertNotEqual(old, expected())
            XCTAssertTrue(colors(layer).contains(expected()))
            XCTAssertFalse(colors(layer).contains(old))
        }
    }

    // MARK: - 對比

    /// 光最亮的那一點上，主要與次要文字都要讀得清楚。預設主題的文字色帶透明度，先疊到底色上再比
    func testTextIsReadableUnderTheLightInEveryTheme() throws {
        let before = Theme.current
        defer { Theme.current = before }
        for theme in ColorTheme.allCases {
            Theme.current = theme
            for isDark in [false, true] {
                try XCTUnwrap(NSAppearance(named: isDark ? .darkAqua : .aqua)).performAsCurrentDrawingAppearance {
                    let level = Theme.light(isDark: isDark), page = isDark ? NSColor.black : .white
                    func over(_ base: NSColor, _ color: NSColor) -> NSColor {
                        let color = color.usingColorSpace(.sRGB) ?? color
                        return Theme.mix(base, color.withAlphaComponent(1), color.alphaComponent)
                    }
                    for (name, fill) in [("row", Theme.selectionNSColor), ("segment", Theme.segmentThumbNSColor)] {
                        let resting = over(page, fill)
                        for spill in [0, level.spill] {
                            let lit = Theme.mix(resting, .white, spill)
                            let ink = Theme.inkNSColor.usingColorSpace(.sRGB) ?? .black
                            let label = "\(theme) dark=\(isDark) \(name) spill \(spill)"
                            XCTAssertGreaterThanOrEqual(Theme.contrast(over(lit, ink), lit), 4.5, label)
                        }
                        // 次要文字只有待播清單有，在第二行，光到那裡幾乎沒有了
                        let ink = Theme.inkNSColor.usingColorSpace(.sRGB) ?? .black
                        let secondary = ink.withAlphaComponent(ink.alphaComponent * (theme == .standard ? Theme.secondaryInkAlpha : Theme.selectedSecondaryInkAlpha))
                        XCTAssertGreaterThanOrEqual(Theme.contrast(over(resting, secondary), resting), 4.5, "\(theme) dark=\(isDark) \(name) secondary")
                    }
                }
            }
        }
    }
}
