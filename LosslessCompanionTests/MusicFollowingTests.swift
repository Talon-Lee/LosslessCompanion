//
//  MusicFollowingTests.swift
//  LosslessCompanionTests
//
//  使用者直接在 Music 播歌時，播放列只跟著顯示，不去控制 Music。
//

import XCTest
@testable import LosslessCompanion

final class MusicFollowingTests: XCTestCase {
    private var local: FakeLocal!
    private var stream: FakeStream!
    private var clock: TestClock!
    private var player: PlaybackCoordinator!
    private var events: [String]!
    private var timers: [(delay: TimeInterval, item: DispatchWorkItem)]!
    private var isFollowing = true

    private let format = AudioSourceFormat(sampleRate: 44_100, bitsPerSample: 16, channels: 2, frameCount: 8_820_000)
    private let otherSong = String(localized: "Apple Music 正在播放其他歌曲")

    override func setUp() {
        local = FakeLocal()
        stream = FakeStream()
        clock = TestClock()
        events = []
        timers = []
        isFollowing = true
        local.log = { [unowned self] in self.events.append($0) }
        stream.log = { [unowned self] in self.events.append($0) }
        let testClock = clock!
        player = PlaybackCoordinator(local: local, stream: stream, deviceUID: { "DAC" }, now: { testClock.date },
                                     schedule: { [unowned self] delay, item in self.timers.append((delay, item)) })
        player.followsMusic = { [unowned self] in self.isFollowing }
    }

    private func track(_ id: String, position: TimeInterval = 1, isPlaying: Bool = true) -> MusicCurrentTrack {
        MusicCurrentTrack(trackID: id, title: "song " + id, artist: "X", album: "Y", duration: 100, position: position, isPlaying: isPlaying)
    }

    /// 使用者在 Music 點了一首歌
    private func pick(_ id: String) {
        stream.onEvent?(.playing(trackID: id))
        stream.finishRead(track(id))
    }

    private func startQueue(_ items: [QueueItem]) {
        player.play(items: items, startIndex: 0)
        stream.finishPlay()
        clock.advance(3)
        stream.onEvent?(.playing(trackID: items[0].stream?.trackID))
        stream.onProgress?(30, items[0].stream?.trackID)
    }

    private func fireLiveTimers() {
        let pending = timers.filter { !$0.item.isCancelled }
        timers.removeAll()
        pending.forEach { $0.item.perform() }
    }

    /// 沒有對 Music 做任何事：沒播、沒暫停、沒接回、沒跳位置、沒換歌
    private func assertMusicUntouched(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(events, [], file: file, line: line)
        XCTAssertEqual(stream.played.count, 0, file: file, line: line)
        XCTAssertEqual(stream.resumes, 0, file: file, line: line)
        XCTAssertEqual(stream.seeks, [], file: file, line: line)
    }

    // MARK: - 顯示

    func testShowsTheSongPickedInMusicWhileIdle() {
        pick("M")

        XCTAssertEqual(player.currentItem?.title, "song M")
        XCTAssertEqual(player.currentItem?.artist, "X")
        XCTAssertEqual(player.currentItem?.album, "Y")
        XCTAssertEqual(player.status, .playing)
        XCTAssertEqual(player.activeRoute, .appleMusic)
        XCTAssertEqual(player.clock.elapsed, 1)
        XCTAssertEqual(player.clock.duration, 100)
        XCTAssertNil(player.message)
        XCTAssertTrue(stream.polling)

        stream.onProgress?(20, "M")
        XCTAssertEqual(player.clock.elapsed, 20)
        assertMusicUntouched()
    }

    /// 規格可能在讀到歌名之前就到了，要通知外面補上
    func testAnnouncesTheFollowedSongSoItsFormatCanBeShown() {
        var count = 0
        player.onAutoplayFollowed = { count += 1 }

        pick("M")
        pick("N")

        XCTAssertEqual(count, 2)
    }

    func testPausingAndResumingInMusicIsMirrored() {
        pick("M")

        stream.onEvent?(.paused(trackID: "M"))
        XCTAssertEqual(player.status, .paused)
        stream.onEvent?(.playing(trackID: "M"))
        XCTAssertEqual(player.status, .playing)
        assertMusicUntouched()
    }

    func testChangingSongsInMusicReplacesTheDisplayedSong() {
        pick("M")
        pick("N")

        XCTAssertEqual(player.queue.map(\.title), ["song N"])
        XCTAssertEqual(player.currentItem?.title, "song N")
        assertMusicUntouched()
    }

    /// 通知常常不帶歌曲，要靠輪詢發現換歌
    func testSongChangeSeenOnlyByPollingIsFollowed() {
        pick("M")
        stream.onProgress?(30, "M")

        stream.onProgress?(0.5, "N")
        stream.onProgress?(1.5, "N")
        XCTAssertEqual(stream.currentTrackReads, 2)
        stream.finishRead(track("N"))

        XCTAssertEqual(player.currentItem?.title, "song N")
        assertMusicUntouched()
    }

    func testSongChangedWhilePausedIsShownPaused() {
        pick("M")
        stream.onEvent?(.paused(trackID: "M"))

        stream.onEvent?(.paused(trackID: "N"))
        stream.finishRead(track("N", isPlaying: false))

        XCTAssertEqual(player.currentItem?.title, "song N")
        XCTAssertEqual(player.status, .paused)
        assertMusicUntouched()
    }

    func testPausedMusicIsNotShownWhileIdle() {
        stream.onEvent?(.paused(trackID: "M"))
        XCTAssertEqual(stream.currentTrackReads, 0)

        player.followMusicIfPlaying()
        stream.finishRead(track("M", isPlaying: false))

        XCTAssertEqual(player.status, .idle)
        XCTAssertNil(player.message)
    }

    func testMusicAlreadyPlayingAtLaunchIsShown() {
        player.followMusicIfPlaying()
        stream.finishRead(track("M", position: 42))

        XCTAssertEqual(player.currentItem?.title, "song M")
        XCTAssertEqual(player.clock.elapsed, 42)
        assertMusicUntouched()
    }

    // MARK: - 不控制 Music

    /// 播到結尾、開著重複播放，都由 Music 自己決定接什麼
    func testReachingTheEndNeverPausesOrRestartsMusic() {
        for mode in [RepeatMode.off, .all, .album, .one] {
            player.repeatMode = mode
            pick("M" + mode.rawValue.description)
            let id = player.currentItem?.stream?.trackID
            stream.onProgress?(98, id)
            stream.onProgress?(99.5, id)
            fireLiveTimers()
            stream.onEvent?(.stopped)
            pick("N" + mode.rawValue.description)
            XCTAssertEqual(player.status, .playing)
        }
        assertMusicUntouched()
    }

    /// 在 Music 點別首時會先收到停止，畫面不能閃一下空白
    func testStopBetweenSongsKeepsTheDisplay() {
        pick("M")

        stream.onEvent?(.stopped)
        XCTAssertEqual(player.currentItem?.title, "song M")
        pick("N")

        XCTAssertEqual(player.currentItem?.title, "song N")
        XCTAssertEqual(player.status, .playing)
        assertMusicUntouched()
    }

    func testStoppingMusicClearsTheDisplayAfterAMoment() {
        pick("M")
        stream.isStopped = true
        stream.onEvent?(.stopped)

        fireLiveTimers()
        stream.finishRead(nil)

        XCTAssertEqual(player.status, .idle)
        XCTAssertNil(player.message)
        XCTAssertTrue(player.queue.isEmpty)
        XCTAssertFalse(stream.polling)
        assertMusicUntouched()
    }

    func testNextAndPreviousAreLeftToMusic() {
        pick("M")

        player.next()
        player.previous()

        XCTAssertEqual(stream.skips, 1)
        XCTAssertEqual(stream.backSkips, 1)
        XCTAssertEqual(stream.played.count, 0)
        XCTAssertTrue(player.canGoNext)
    }

    /// 暫停時按下一首也要換歌，通知沒帶歌曲就自己再讀一次
    func testNextWhilePausedShowsTheSongMusicMovedTo() {
        pick("M")
        stream.onEvent?(.paused(trackID: "M"))
        XCTAssertTrue(player.canGoNext)

        player.next()
        XCTAssertEqual(stream.skips, 1)
        stream.onEvent?(.paused(trackID: nil))
        fireLiveTimers()
        stream.finishRead(track("N", isPlaying: false))

        XCTAssertEqual(player.currentItem?.title, "song N")
        XCTAssertEqual(player.status, .paused)
    }

    /// 暫停中讀不到歌，還是原來那首，不能清空
    func testUnreadableSongWhilePausedKeepsTheDisplay() {
        pick("M")
        stream.onEvent?(.paused(trackID: nil))
        fireLiveTimers()
        stream.finishRead(nil)

        XCTAssertEqual(player.currentItem?.title, "song M")
        XCTAssertEqual(player.status, .paused)
    }

    /// 換取樣率時橋接會暫停再接回 Music，和沒有在跟隨時一樣一律接回，除非在這裡按了暫停
    func testRateSwitchResumesAFollowedSongUnlessPausedHere() {
        pick("M")

        player.setRateSwitchHold(true)
        stream.onEvent?(.paused(trackID: "M"))
        XCTAssertEqual(player.status, .playing)
        XCTAssertTrue(player.canResumeAfterRateSwitch)

        player.togglePause()
        XCTAssertFalse(player.canResumeAfterRateSwitch)
    }

    /// 剛換過去、還在讀是哪一首時開始換取樣率，也要接回
    func testRateSwitchWhileReadingTheNewSongStillResumes() {
        startQueue([streamItem("a", trackID: "A", seconds: 100)])
        stream.onEvent?(.playing(trackID: "M"))

        player.setRateSwitchHold(true)
        stream.finishRead(track("M", isPlaying: false))

        XCTAssertEqual(player.currentItem?.title, "song M")
        XCTAssertEqual(player.status, .playing)
        XCTAssertTrue(player.canResumeAfterRateSwitch)
    }

    /// 跟隨中重開 Music：它自己的播放順序不在這裡，不嘗試接回
    func testRestartingMusicDoesNotReplayAFollowedSong() {
        pick("M")

        XCTAssertFalse(player.musicWillRestart())
        XCTAssertEqual(player.status, .idle)
        assertMusicUntouched()
    }

    // MARK: - 播放視窗、Dock 選單與控制中心

    /// 播放列與播放視窗讀 currentItem、status、clock；Dock 選單從同一個 player 產生
    func testDockMenuShowsAndControlsTheFollowedSong() throws {
        pick("M")
        let actions = DockMenuActions(player: player, navigation: NavigationModel())

        var state = DockMenuState(player: player)
        XCTAssertEqual(state.nowPlaying, TrackCaption(title: "song M", artist: "X", album: "Y"))
        XCTAssertEqual(state.status, .playing)
        XCTAssertTrue(state.canGoNext)

        actions.next()
        actions.previous()
        XCTAssertEqual(events, ["stream.next", "stream.previous"])
        actions.togglePause()
        XCTAssertEqual(events.last, "stream.pause")
        state = DockMenuState(player: player)
        XCTAssertEqual(state.status, .paused)
        XCTAssertTrue(state.canGoNext)
        actions.togglePause()
        XCTAssertEqual(stream.resumes, 1)
        XCTAssertEqual(player.status, .playing)
    }

    /// 封面向 Music 目前的歌要，換歌就跟著換。播放列、播放視窗用的是同一個來源
    func testArtworkFollowsTheSong() {
        pick("M")
        XCTAssertEqual(player.currentItem?.artworkSource, .nowPlaying(trackID: "M", title: "song M", artist: "X"))
        pick("N")
        XCTAssertEqual(player.currentItem?.artworkSource, .nowPlaying(trackID: "N", title: "song N", artist: "X"))
    }

    /// 控制中心只留 Music 自己的項目，媒體鍵才不會兩邊搶；從這裡播的歌照舊宣告
    func testOnlySongsPlayedHereAreAnnouncedToControlCenter() {
        XCTAssertNil(NowPlayingSnapshot.announcedItem(player))
        pick("M")
        XCTAssertNil(NowPlayingSnapshot.announcedItem(player))
        startQueue([streamItem("a", trackID: "A", seconds: 100)])
        XCTAssertEqual(NowPlayingSnapshot.announcedItem(player)?.title, "a")
        pick("N")
        XCTAssertNil(NowPlayingSnapshot.announcedItem(player))
    }

    // MARK: - 佇列

    /// 佇列播到一半在 Music 點了別首：跟著顯示，原本的佇列留著可以點回去
    func testPickingAnotherSongMidQueueFollowsItAndKeepsTheQueue() {
        startQueue([streamItem("a", trackID: "A", seconds: 100), streamItem("b", trackID: "B")])
        events.removeAll()

        pick("M")

        XCTAssertEqual(player.queue.map(\.title), ["a", "b", "song M"])
        XCTAssertEqual(player.currentItem?.title, "song M")
        XCTAssertEqual(player.status, .playing)
        XCTAssertEqual(events, [])
        XCTAssertEqual(stream.played.count, 1)

        player.jump(to: 0)
        XCTAssertEqual(stream.played.last?.trackID, "A")
        XCTAssertEqual(player.queue.map(\.title), ["a", "b"])
    }

    /// 讀到的還是佇列裡的歌：佇列照常控制
    func testReadingTheQueuesOwnSongKeepsTheQueue() {
        startQueue([streamItem("a", trackID: "A", seconds: 100), streamItem("b", trackID: "B")])
        stream.onEvent?(.playing(trackID: "M"))
        stream.finishRead(track("A", position: 31))

        XCTAssertEqual(player.currentItem?.title, "a")
        XCTAssertFalse(player.isFollowingMusic)
        XCTAssertEqual(player.status, .playing)
        player.setRateSwitchHold(true)
        player.togglePause()
        XCTAssertFalse(player.canResumeAfterRateSwitch)
    }

    /// 跟隨中加入的歌，等 Music 這首播完才接著播
    func testSongsQueuedWhileFollowingPlayAfterTheCurrentSong() {
        pick("M")
        player.enqueue([streamItem("b", trackID: "B")])
        XCTAssertEqual(stream.played.count, 0)
        pick("N")
        XCTAssertEqual(player.queue.map(\.title), ["song N", "b"])

        stream.onProgress?(99, "N")
        fireLiveTimers()

        XCTAssertEqual(stream.played.map(\.trackID), ["B"])
        XCTAssertEqual(player.currentItem?.title, "b")
    }

    /// 本地播放中在 Music 按播放：照舊交還 DAC，接著顯示 Music 的歌
    func testLocalPlaybackHandsBackTheDACThenFollows() {
        player.play(items: [localItem("a")], startIndex: 0)
        local.finishPlay()
        local.onTrackStarted?(0, format, .directInteger)
        clock.advance(3)

        stream.onEvent?(.playing(trackID: "M"))
        XCTAssertEqual(player.status, .idle)
        stream.finishRead(track("M"))

        XCTAssertEqual(player.currentItem?.title, "song M")
        XCTAssertEqual(player.activeRoute, .appleMusic)
        XCTAssertEqual(stream.played.count, 0)
        XCTAssertEqual(stream.resumes, 0)
    }

    // MARK: - 讀不到與略過的通知

    func testUnreadableSongIsReadAgainBeforeClearing() {
        startQueue([streamItem("a", trackID: "A", seconds: 100)])
        stream.onEvent?(.playing(trackID: "M"))
        stream.finishRead(nil)
        XCTAssertEqual(player.status, .playing)

        fireLiveTimers()
        stream.finishRead(track("M"))
        XCTAssertEqual(player.currentItem?.title, "song M")
    }

    func testSongThatCannotBeReadShowsTheMessage() {
        stream.onEvent?(.playing(trackID: nil))
        stream.finishRead(nil)
        fireLiveTimers()
        stream.finishRead(nil)

        XCTAssertEqual(player.status, .idle)
        XCTAssertEqual(player.message, otherSong)
    }

    /// 在這裡按停止後馬上到 Music 按播放：通知被略過，過一下要自己補上
    func testPlayIgnoredRightAfterStoppingIsCaughtUp() {
        pick("M")
        player.stop()
        stream.onEvent?(.playing(trackID: "N"))
        XCTAssertEqual(player.status, .idle)

        clock.advance(3)
        fireLiveTimers()
        stream.finishRead(track("N"))

        XCTAssertEqual(player.currentItem?.title, "song N")
        XCTAssertEqual(player.status, .playing)
    }

    // MARK: - 關閉設定

    func testTurnedOffShowsOnlyTheMessage() {
        isFollowing = false
        startQueue([streamItem("a", trackID: "A", seconds: 100)])
        stream.onEvent?(.playing(trackID: "M"))

        XCTAssertEqual(player.status, .idle)
        XCTAssertEqual(player.message, otherSong)
        XCTAssertEqual(stream.currentTrackReads, 0)
        XCTAssertEqual(stream.played.count, 1)
    }

    func testTurnedOffIdleMessageFollowsMusic() {
        isFollowing = false
        player.followMusicIfPlaying()
        stream.finishRead(track("M"))
        XCTAssertEqual(player.status, .idle)
        XCTAssertEqual(player.message, otherSong)

        stream.onEvent?(.paused(trackID: "M"))
        XCTAssertNil(player.message)
        stream.onEvent?(.playing(trackID: "M"))
        XCTAssertEqual(player.message, otherSong)
        assertMusicUntouched()
    }

    func testTurningItOffWhileFollowingLeavesMusicPlaying() {
        pick("M")
        isFollowing = false
        player.stopFollowingMusic()

        XCTAssertEqual(player.status, .idle)
        XCTAssertEqual(player.message, otherSong)
        XCTAssertFalse(stream.polling)
        assertMusicUntouched()
    }
}
