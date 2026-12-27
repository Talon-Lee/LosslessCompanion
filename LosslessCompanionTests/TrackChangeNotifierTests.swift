//
//  TrackChangeNotifierTests.swift
//  LosslessCompanionTests
//

import XCTest
@testable import LosslessCompanion

final class TrackChangeNotifierTests: XCTestCase {
    // MARK: - Gate

    func testFirstTrackChosenInTheForegroundIsNotAnnounced() {
        var gate = TrackChangeGate()

        XCTAssertFalse(gate.update(itemID: "a", status: .preparing, isAppActive: true))
        XCTAssertFalse(gate.update(itemID: "a", status: .playing, isAppActive: true))
    }

    func testTrackChosenInTheForegroundStaysQuietAfterSwitchingAway() {
        var gate = TrackChangeGate()

        XCTAssertFalse(gate.update(itemID: "a", status: .preparing, isAppActive: true))
        // 串流緩衝時使用者切到別的 App
        XCTAssertFalse(gate.update(itemID: "a", status: .playing, isAppActive: false))
    }

    func testNextTrackInTheBackgroundIsAnnouncedOnce() {
        var gate = TrackChangeGate()
        _ = gate.update(itemID: "a", status: .playing, isAppActive: true)

        XCTAssertFalse(gate.update(itemID: "b", status: .preparing, isAppActive: false))
        XCTAssertTrue(gate.update(itemID: "b", status: .playing, isAppActive: false))
        XCTAssertFalse(gate.update(itemID: "b", status: .playing, isAppActive: false))
    }

    func testPauseResumeAndRateSwitchHoldsAreNotTrackChanges() {
        var gate = TrackChangeGate()
        _ = gate.update(itemID: "a", status: .playing, isAppActive: false)

        XCTAssertFalse(gate.update(itemID: "a", status: .paused, isAppActive: false))
        XCTAssertFalse(gate.update(itemID: "a", status: .playing, isAppActive: false))
        XCTAssertFalse(gate.update(itemID: "a", status: .preparing, isAppActive: false))
        XCTAssertFalse(gate.update(itemID: "a", status: .playing, isAppActive: false))
    }

    func testNoAnnouncementWhileTheAppIsInFront() {
        var gate = TrackChangeGate()
        _ = gate.update(itemID: "a", status: .playing, isAppActive: true)

        XCTAssertFalse(gate.update(itemID: "b", status: .playing, isAppActive: true))
        // 換歌時在前景，開始播時才切走，仍算使用者看得到的換歌
        XCTAssertFalse(gate.update(itemID: "c", status: .preparing, isAppActive: true))
        XCTAssertFalse(gate.update(itemID: "c", status: .playing, isAppActive: false))
    }

    func testReturningToAnEarlierTrackIsAnnounced() {
        var gate = TrackChangeGate()
        _ = gate.update(itemID: "a", status: .playing, isAppActive: true)
        _ = gate.update(itemID: "b", status: .playing, isAppActive: false)

        XCTAssertTrue(gate.update(itemID: "a", status: .playing, isAppActive: false))
    }

    func testStoppingForgetsTheLastTrack() {
        var gate = TrackChangeGate()
        _ = gate.update(itemID: "a", status: .playing, isAppActive: false)

        XCTAssertFalse(gate.update(itemID: nil, status: .idle, isAppActive: false))
        XCTAssertTrue(gate.update(itemID: "a", status: .playing, isAppActive: false))
    }

    // MARK: - Watching the player

    private let format = AudioSourceFormat(sampleRate: 44_100, bitsPerSample: 16, channels: 2, frameCount: 8_820_000)

    /// 觀察者在主執行緒的下一輪才讀狀態
    private func drain() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    func testWatcherAnnouncesGaplessLocalChangesOnlyInTheBackground() {
        let local = FakeLocal()
        let player = PlaybackCoordinator(local: local, stream: FakeStream(), deviceUID: { "DAC" }, schedule: { _, _ in })
        var isActive = true
        var announced = [String]()
        let watcher = TrackChangeWatcher(player: player, isAppActive: { isActive }) { announced.append($0.title) }

        player.play(items: [localItem("a"), localItem("b"), localItem("c")], startIndex: 0)
        local.finishPlay()
        local.onTrackStarted?(0, format, .directInteger)
        drain()
        isActive = false
        local.onTrackStarted?(1, format, .directInteger)
        drain()
        player.togglePause()
        drain()
        player.togglePause()
        drain()
        player.seek(to: 30)
        drain()
        isActive = true
        local.onTrackStarted?(2, format, .directInteger)
        drain()

        XCTAssertEqual(announced, ["b"])
        withExtendedLifetime(watcher) {}
    }

    /// 使用者直接在 Music 播的歌由 Music 自己通知，不重複跳
    func testWatcherIsSilentWhileFollowingMusic() {
        let stream = FakeStream()
        let player = PlaybackCoordinator(local: FakeLocal(), stream: stream, deviceUID: { "DAC" }, schedule: { _, _ in })
        player.followsMusic = { true }
        var announced = [String]()
        let watcher = TrackChangeWatcher(player: player, isAppActive: { false }) { announced.append($0.title) }

        stream.onEvent?(.playing(trackID: "M"))
        stream.finishRead(MusicCurrentTrack(trackID: "M", title: "m", artist: "", album: "", duration: 100, position: 1, isPlaying: true))
        drain()

        XCTAssertEqual(player.currentItem?.title, "m")
        XCTAssertTrue(announced.isEmpty)
        withExtendedLifetime(watcher) {}
    }

    // MARK: - Content

    func testNotificationShowsTitleAndArtistAlbumWithoutSound() throws {
        let content = try XCTUnwrap(TrackChangeNotifier.content(for: localItem("Rise Up")))

        XCTAssertEqual(content.title, "Rise Up")
        XCTAssertEqual(content.subtitle, "A — B")
        XCTAssertEqual(content.body, "")
        XCTAssertNil(content.sound)
    }

    func testNotificationLeavesOutMissingParts() throws {
        let item = QueueItem(id: "x", title: "Song", artist: "", album: "", duration: 0, route: .local, local: nil, stream: nil)
        let content = try XCTUnwrap(TrackChangeNotifier.content(for: item))

        XCTAssertEqual(content.title, "Song")
        XCTAssertEqual(content.subtitle, "")
    }
}
