//
//  DockMenuTests.swift
//  LosslessCompanionTests
//

import AppKit
import XCTest
@testable import LosslessCompanion

final class DockMenuTests: XCTestCase {
    private var local: FakeLocal!
    private var player: PlaybackCoordinator!
    private var actions: DockMenuActions!

    private let format = AudioSourceFormat(sampleRate: 44_100, bitsPerSample: 16, channels: 2, frameCount: 8_820_000)

    override func setUp() {
        local = FakeLocal()
        player = PlaybackCoordinator(local: local, stream: FakeStream(), deviceUID: { "DAC" },
                                     schedule: { _, _ in })
        actions = DockMenuActions(player: player, navigation: NavigationModel())
    }

    private func startLocal(_ items: [QueueItem], at index: Int = 0) {
        player.play(items: items, startIndex: index)
        local.finishPlay()
        local.onTrackStarted?(0, format, .directInteger)
    }

    /// 一行一個項目，和 DebugControl 的 dockmenu 輸出相同
    private func lines(_ menu: NSMenu) -> [String] {
        menu.items.flatMap { item -> [String] in
            if item.isSeparatorItem { return ["----"] }
            let line = (item.state == .on ? "✓ " : "") + item.title + (item.isEnabled ? "" : " (disabled)")
            return [line] + (item.submenu.map { lines($0).map { "    " + $0 } } ?? [])
        }
    }

    private func item(_ title: String, in menu: NSMenu) throws -> NSMenuItem {
        try XCTUnwrap(menu.items.first { $0.title == title })
    }

    // MARK: - Caption

    func testCaptionJoinsArtistAndAlbum() {
        XCTAssertEqual(TrackCaption(title: "Rise Up", artist: "Thomas Jack", album: "Rise Up - Single"),
                       TrackCaption(title: "Rise Up", artist: "Thomas Jack", album: "Rise Up - Single"))
        let caption = TrackCaption(title: "Rise Up", artist: "Thomas Jack", album: "Rise Up - Single")
        XCTAssertEqual(caption?.title, "Rise Up")
        XCTAssertEqual(caption?.detail, "Thomas Jack — Rise Up - Single")
    }

    func testCaptionSkipsMissingParts() {
        XCTAssertEqual(TrackCaption(title: "a", artist: "", album: "Album")?.detail, "Album")
        XCTAssertEqual(TrackCaption(title: "a", artist: "Artist", album: "  ")?.detail, "Artist")
        XCTAssertNil(TrackCaption(title: "a", artist: "", album: "")?.detail)
    }

    func testCaptionWithoutTitleMovesTheSecondLineUp() {
        let caption = TrackCaption(title: " ", artist: "Artist", album: "Album")
        XCTAssertEqual(caption?.title, "Artist — Album")
        XCTAssertNil(caption?.detail)
        XCTAssertNil(TrackCaption(title: "", artist: "", album: ""))
    }

    // MARK: - Menu

    func testIdleMenuHasNoNowPlayingSection() {
        let menu = actions.menu()

        XCTAssertEqual(lines(menu), [
            String(localized: "重複"),
            "    ✓ " + RepeatMode.off.dockTitle,
            "    " + RepeatMode.all.dockTitle,
            "    " + RepeatMode.album.dockTitle,
            "    " + RepeatMode.one.dockTitle,
            "----",
            String(localized: "播放") + " (disabled)",
            String(localized: "下一首") + " (disabled)",
            String(localized: "上一首") + " (disabled)",
        ])
    }

    func testPlayingMenuMirrorsAppleMusic() {
        startLocal([localItem("a"), localItem("b")])

        XCTAssertEqual(lines(actions.menu()), [
            String(localized: "正在播放") + " (disabled)",
            "a (disabled)",
            "A — B (disabled)",
            "----",
            String(localized: "前往目前歌曲"),
            "----",
            String(localized: "重複"),
            "    ✓ " + RepeatMode.off.dockTitle,
            "    " + RepeatMode.all.dockTitle,
            "    " + RepeatMode.album.dockTitle,
            "    " + RepeatMode.one.dockTitle,
            "----",
            String(localized: "暫停"),
            String(localized: "下一首"),
            String(localized: "上一首"),
        ])
    }

    func testPausedMenuSaysPausedAndOffersPlay() throws {
        startLocal([localItem("a")])
        player.togglePause()

        let menu = actions.menu()
        XCTAssertEqual(menu.items.first?.title, String(localized: "已暫停"))
        XCTAssertTrue(try item(String(localized: "播放"), in: menu).isEnabled)
    }

    func testNextIsDisabledOnTheLastTrackUnlessRepeatingAll() throws {
        startLocal([localItem("a"), localItem("b")], at: 1)
        XCTAssertFalse(try item(String(localized: "下一首"), in: actions.menu()).isEnabled)
        XCTAssertTrue(try item(String(localized: "上一首"), in: actions.menu()).isEnabled)

        for mode in [RepeatMode.all, .album] {
            player.repeatMode = mode
            XCTAssertTrue(try item(String(localized: "下一首"), in: actions.menu()).isEnabled)
        }
    }

    func testMenuItemsCallThePlayer() throws {
        startLocal([localItem("a"), localItem("b")])
        let menu = actions.menu()

        let next = try item(String(localized: "下一首"), in: menu)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(next.action), to: next.target, from: next))
        XCTAssertEqual(local.skips, [1])
        XCTAssertEqual(player.currentItem?.title, "b")

        let pause = try item(String(localized: "暫停"), in: menu)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(pause.action), to: pause.target, from: pause))
        XCTAssertEqual(player.status, .paused)
    }

    func testRepeatSubmenuSetsAndChecksTheMode() throws {
        startLocal([localItem("a")])
        let repeatMenu = try XCTUnwrap(try item(String(localized: "重複"), in: actions.menu()).submenu)
        let one = try item(RepeatMode.one.dockTitle, in: repeatMenu)

        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(one.action), to: one.target, from: one))

        XCTAssertEqual(player.repeatMode, .one)
        let rebuilt = try XCTUnwrap(try item(String(localized: "重複"), in: actions.menu()).submenu)
        XCTAssertEqual(rebuilt.items.filter { $0.state == .on }.map(\.title), [RepeatMode.one.dockTitle])
    }

    func testLongTitlesAreClipped() {
        let long = String(repeating: "長", count: 100)
        startLocal([QueueItem(id: "x", title: long, artist: "A", album: "B", duration: 200, route: .local,
                              local: makeTrack(title: long), stream: nil)])

        let title = actions.menu().items[1].title
        XCTAssertEqual(title.count, DockMenuBuilder.maxTitleLength)
        XCTAssertTrue(title.hasSuffix("…"))
    }
}
