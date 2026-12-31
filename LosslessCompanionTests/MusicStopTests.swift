//
//  MusicStopTests.swift
//  LosslessCompanionTests
//
//  「Music 停止了」不一定是真的。Music 還在播，App 卻可能顯示已停止播放，
//  待播清單也回到最前面：每秒一次的查詢剛好碰上別的程式啟動，系統回報找不到 Music。
//

import XCTest
@testable import LosslessCompanion

final class MusicStopTests: XCTestCase {
    private var local: FakeLocal!
    private var stream: FakeStream!
    private var clock: TestClock!
    private var player: PlaybackCoordinator!
    private var timers: [(delay: TimeInterval, item: DispatchWorkItem)]!
    private var isFollowing = true

    private let stopped = String(localized: "Apple Music 已停止播放")

    override func setUp() {
        local = FakeLocal()
        stream = FakeStream()
        clock = TestClock()
        timers = []
        isFollowing = true
        let testClock = clock!
        player = PlaybackCoordinator(local: local, stream: stream, deviceUID: { "DAC" }, now: { testClock.date },
                                     schedule: { [unowned self] delay, item in self.timers.append((delay, item)) })
        player.followsMusic = { [unowned self] in self.isFollowing }
    }

    private func track(_ id: String, position: TimeInterval = 22, isPlaying: Bool = true) -> MusicCurrentTrack {
        MusicCurrentTrack(trackID: id, title: "song " + id, artist: "X", album: "Y", duration: 299, position: position, isPlaying: isPlaying)
    }

    private func fireLiveTimers() {
        let pending = timers.filter { !$0.item.isCancelled }
        timers.removeAll()
        pending.forEach { $0.item.perform() }
    }

    /// 一首本地，接著三首串流，最後一首播到第 20 秒
    private func playUntilTheFourthSong() {
        player.play(items: [localItem("Local"), streamItem("First", trackID: "A", seconds: 536), streamItem("Second", trackID: "B", seconds: 266),
                            streamItem("Third", trackID: "C", seconds: 299), streamItem("Fourth", trackID: "D")], startIndex: 0)
        local.finishPlay()
        local.onFinished?(0)
        for (id, length) in [("A", 536.0), ("B", 266.0)] {
            start(id)
            stream.onProgress?(length - 1, id)
            fireLiveTimers()
        }
        start("C")
        stream.onProgress?(20, "C")
        XCTAssertEqual(player.currentIndex, 3)
    }

    private func start(_ id: String) {
        XCTAssertEqual(stream.played.last?.trackID, id)
        stream.finishPlay()
        clock.advance(3)
        stream.onEvent?(.playing(trackID: id))
        stream.onProgress?(2, id)
        timers.removeAll()
    }

    /// 找不到 Music 的程序時，輪詢會停掉並回報停止
    private func loseMusicForAMoment() {
        stream.polling = false
        stream.onEvent?(.stopped)
    }

    // MARK: - 其實還在播

    func testStopThatIsNotTrueChangesNothing() {
        playUntilTheFourthSong()

        loseMusicForAMoment()
        XCTAssertEqual(player.currentIndex, 3)
        XCTAssertNil(player.message)

        fireLiveTimers()
        stream.finishRead(track("C"))

        XCTAssertEqual(player.status, .playing)
        XCTAssertEqual(player.currentIndex, 3)
        XCTAssertEqual(player.queue.count, 5)
        XCTAssertNil(player.message)
        XCTAssertEqual(player.clock.elapsed, 22)
        XCTAssertTrue(stream.polling, "keeps watching for the end of the song")
        XCTAssertEqual(stream.played.count, 3, "the song is not started again")
    }

    func testTheNextSongStillPlaysAfterAFalseStop() {
        playUntilTheFourthSong()
        loseMusicForAMoment()
        fireLiveTimers()
        stream.finishRead(track("C"))

        stream.onProgress?(298, "C")
        fireLiveTimers()

        XCTAssertEqual(stream.played.last?.trackID, "D")
        XCTAssertEqual(player.currentIndex, 4)
    }

    /// 忙著載入時讀不到歌，要再問一次才能當成停止
    func testUnreadableSongIsAskedForAgain() {
        playUntilTheFourthSong()
        loseMusicForAMoment()
        fireLiveTimers()
        stream.finishRead(nil)
        XCTAssertEqual(player.status, .playing)

        fireLiveTimers()
        stream.finishRead(track("C"))

        XCTAssertEqual(player.status, .playing)
        XCTAssertNil(player.message)
    }

    func testPlayingAgainRightAfterAStopNeedsNoQuestion() {
        playUntilTheFourthSong()
        stream.onEvent?(.stopped)
        stream.onEvent?(.playing(trackID: "C"))
        fireLiveTimers()

        XCTAssertEqual(stream.currentTrackReads, 0)
        XCTAssertEqual(player.status, .playing)
        XCTAssertEqual(player.currentIndex, 3)
    }

    /// 換取樣率時是橋接暫停了 Music，等它接回去再問
    func testStopIsNotJudgedWhileTheBridgeHoldsMusic() {
        playUntilTheFourthSong()
        stream.onEvent?(.stopped)
        player.setRateSwitchHold(true)
        fireLiveTimers()
        XCTAssertEqual(stream.currentTrackReads, 0)

        player.setRateSwitchHold(false)
        clock.advance(3)
        fireLiveTimers()
        stream.finishRead(track("C"))

        XCTAssertEqual(player.status, .playing)
    }

    // MARK: - 真的停止

    private func stopForReal() {
        stream.isStopped = true
        stream.onEvent?(.stopped)
        fireLiveTimers()
        stream.finishRead(nil)
    }

    func testRealStopKeepsThePlaceInTheQueue() {
        playUntilTheFourthSong()
        stopForReal()

        XCTAssertEqual(player.status, .paused)
        XCTAssertEqual(player.currentIndex, 3)
        XCTAssertEqual(player.message, stopped)
        XCTAssertEqual(player.clock.elapsed, 20)
        XCTAssertFalse(stream.polling)
        XCTAssertEqual(QueueSections(count: player.queue.count, currentIndex: player.currentIndex).upcoming, 4..<5)
    }

    func testPlayAfterARealStopContinuesTheSameSong() {
        playUntilTheFourthSong()
        stopForReal()

        player.togglePause()

        XCTAssertEqual(stream.resumes, 0, "a stopped Music has nothing to resume")
        XCTAssertEqual(stream.played.last?.trackID, "C")
        XCTAssertEqual(stream.played.count, 4)
        XCTAssertNil(player.message)
        stream.isStopped = false
        stream.finishPlay()
        stream.onProgress?(1.5, "C")
        XCTAssertEqual(stream.seeks, [20])
        XCTAssertEqual(player.status, .playing)
        XCTAssertEqual(player.currentIndex, 3)
    }

    func testMusicThatWasQuitCountsAsStopped() {
        playUntilTheFourthSong()
        loseMusicForAMoment()
        for _ in 0..<2 {
            fireLiveTimers()
            stream.finishRead(nil)
        }

        XCTAssertEqual(player.status, .paused)
        XCTAssertEqual(player.currentIndex, 3)
        XCTAssertEqual(player.message, stopped)
    }

    func testSeekingWhileStoppedOnlyMovesTheStartingPoint() {
        playUntilTheFourthSong()
        stopForReal()

        player.seek(to: 100)
        XCTAssertEqual(stream.seeks, [], "Music has no song to move in")

        player.togglePause()
        stream.finishPlay()
        stream.onProgress?(1.5, "C")
        XCTAssertEqual(stream.seeks, [100])
    }

    func testNextAndStopStillWorkAfterARealStop() {
        playUntilTheFourthSong()
        stopForReal()
        player.next()
        XCTAssertEqual(stream.played.last?.trackID, "D")

        stopForReal()
        player.stop()
        XCTAssertEqual(player.status, .idle)
        XCTAssertNil(player.currentIndex)
    }

    /// 停止了一陣子才在 Music 按播放，播的是同一首：接著顯示，佇列照舊
    func testPlayingTheSameSongInMusicAfterARealStopTakesItUpAgain() {
        playUntilTheFourthSong()
        stopForReal()
        clock.advance(60)

        stream.isStopped = false
        stream.onEvent?(.playing(trackID: "C"))

        XCTAssertEqual(player.status, .playing)
        XCTAssertEqual(player.currentIndex, 3)
        XCTAssertNil(player.message)
        XCTAssertTrue(stream.polling)
        XCTAssertEqual(stream.played.count, 3)
    }

    func testPausedHereThenStoppedInMusicStartsTheSongAgain() {
        playUntilTheFourthSong()
        player.togglePause()
        clock.advance(600)
        stream.isStopped = true
        stream.onEvent?(.stopped)

        player.togglePause()

        XCTAssertEqual(stream.resumes, 0)
        XCTAssertEqual(stream.played.last?.trackID, "C")
        XCTAssertEqual(player.currentIndex, 3)
    }

    // MARK: - 連續失敗與卡死

    private struct Failure: LocalizedError { var errorDescription: String? { "timed out" } }

    /// 播到第四首之後，後面的歌一首接一首失敗
    private func failThreeSongsInARow() {
        let songs = (0..<8).map { streamItem("s\($0)", trackID: "S\($0)", seconds: 200) }
        player.play(items: songs, startIndex: 2)
        start("S2")
        clock.advance(60)
        player.next()
        for _ in 0..<3 { stream.finishPlay(Failure()) }
    }

    private func assertHeld(at index: Int, count: Int, line: UInt = #line) {
        XCTAssertEqual(player.status, .paused, line: line)
        XCTAssertEqual(player.currentIndex, index, line: line)
        XCTAssertEqual(player.queue.count, count, line: line)
        XCTAssertEqual(QueueSections(count: player.queue.count, currentIndex: player.currentIndex).upcoming, (index + 1)..<count, line: line)
        XCTAssertNotNil(player.message, line: line)
        XCTAssertFalse(stream.polling, line: line)
    }

    func testThreeFailuresInARowKeepThePlaceInTheQueue() {
        failThreeSongsInARow()
        assertHeld(at: 5, count: 8)
        XCTAssertEqual(player.message, "timed out")
    }

    func testPlayAfterThreeFailuresTriesTheSameSong() {
        failThreeSongsInARow()
        player.togglePause()
        XCTAssertEqual(stream.played.last?.trackID, "S5")
        start("S5")

        XCTAssertEqual(player.status, .playing)
        XCTAssertEqual(player.currentIndex, 5)
        XCTAssertNil(player.message)
    }

    /// 網路還沒恢復就一直按播放，位置不能一首一首往後跑
    func testPlayingAgainWhileItStillFailsStaysOnTheSameSong() {
        failThreeSongsInARow()
        for _ in 0..<3 {
            player.togglePause()
            stream.finishPlay(Failure())
            assertHeld(at: 5, count: 8)
        }
        XCTAssertEqual(Set(stream.played.suffix(4).map(\.trackID)), ["S5"])
    }

    /// 恢復正常之後，偶爾一首失敗還是跳到下一首
    func testOneFailureAfterRecoveringStillSkipsAhead() {
        failThreeSongsInARow()
        player.togglePause()
        start("S5")
        player.next()
        stream.finishPlay(Failure())

        XCTAssertEqual(stream.played.last?.trackID, "S7")
        XCTAssertEqual(player.currentIndex, 7)
    }

    /// Music 收下指令卻沒有播，也算失敗，不能一路跳到清單最後
    func testAcceptedSongsThatNeverStartCountAsFailures() {
        player.play(items: (0..<8).map { streamItem("s\($0)", trackID: "S\($0)", seconds: 200) }, startIndex: 0)
        stream.isStopped = true
        for _ in 0..<40 where player.status != .paused {
            if stream.playCompletion != nil { stream.finishPlay() }
            clock.advance(3)
            fireLiveTimers()
        }
        assertHeld(at: 2, count: 8)
    }

    /// 接回第 20 秒時失敗：停在第 20 秒，不是開頭
    func testAFailedResumeKeepsThePosition() {
        playUntilTheFourthSong()
        stopForReal()
        player.togglePause()
        stream.finishPlay(MusicScriptError.notAuthorized)

        assertHeld(at: 3, count: 5)
        XCTAssertEqual(player.clock.elapsed, 20)

        player.togglePause()
        stream.isStopped = false
        stream.finishPlay()
        stream.onProgress?(1.5, "C")
        XCTAssertEqual(stream.seeks, [20])
    }

    /// 指令逾時的歌晚一點才真的開始播：回到那一首，佇列照舊
    func testASongThatStartsLateIsTakenUpWhereItIsInTheQueue() {
        failThreeSongsInARow()
        stream.onEvent?(.playing(trackID: "S4"))

        XCTAssertEqual(player.status, .playing)
        XCTAssertEqual(player.currentIndex, 4)
        XCTAssertEqual(player.queue.count, 8)
        XCTAssertNil(player.message)
        XCTAssertTrue(stream.polling)
    }

    func testAStuckMusicKeepsTheSongAndPosition() {
        playUntilTheFourthSong()
        player.musicStayedStuck()
        assertHeld(at: 3, count: 5)
        XCTAssertEqual(player.clock.elapsed, 20)

        player.noteMusicRestarted()
        assertHeld(at: 3, count: 5)

        player.togglePause()
        XCTAssertEqual(stream.played.last?.trackID, "C")
        stream.finishPlay()
        stream.onProgress?(1.5, "C")
        XCTAssertEqual(stream.seeks, [20])
        XCTAssertEqual(player.status, .playing)
    }

    /// 自動重開過一次、還沒跳回原位又卡住
    func testStuckAgainRightAfterARestartKeepsTheOldPosition() {
        playUntilTheFourthSong()
        XCTAssertTrue(player.musicWillRestart())
        player.musicDidRestart()
        stream.finishPlay()

        player.musicStayedStuck()

        assertHeld(at: 3, count: 5)
        XCTAssertEqual(player.clock.elapsed, 20)
    }

    func testAStuckMusicDoesNotTouchLocalPlaybackOrAnEarlierStop() {
        player.play(items: [localItem("a"), localItem("b")], startIndex: 0)
        local.finishPlay()
        player.musicStayedStuck()
        XCTAssertEqual(player.status, .playing)
        XCTAssertEqual(player.currentIndex, 0)

        playUntilTheFourthSong()
        stopForReal()
        player.musicStayedStuck()
        XCTAssertEqual(player.message, stopped)
        assertHeld(at: 3, count: 5)
    }

    // MARK: - 使用者在 Music 的操作

    /// 在 Music 點別首時會先收到停止，緊接著才開始播
    func testPickingAnotherSongInMusicIsStillFollowed() {
        playUntilTheFourthSong()
        stream.onEvent?(.stopped)
        stream.onEvent?(.playing(trackID: "Z"))
        stream.finishRead(track("Z", position: 1))

        XCTAssertTrue(player.isFollowingMusic)
        XCTAssertEqual(player.currentItem?.stream?.trackID, "Z")
        XCTAssertEqual(player.status, .playing)
    }

    func testPickingAnotherSongIsFoundWhenOnlyTheCheckSeesIt() {
        playUntilTheFourthSong()
        loseMusicForAMoment()
        fireLiveTimers()
        stream.finishRead(track("Z", position: 1))
        stream.finishRead(track("Z", position: 1))

        XCTAssertEqual(player.currentItem?.stream?.trackID, "Z")
        XCTAssertTrue(player.isFollowingMusic)
    }

    func testPickingAnotherSongAfterARealStopIsFollowed() {
        playUntilTheFourthSong()
        stopForReal()
        clock.advance(60)

        stream.isStopped = false
        stream.onEvent?(.playing(trackID: "Z"))
        stream.finishRead(track("Z", position: 1))

        XCTAssertEqual(player.currentItem?.stream?.trackID, "Z")
        XCTAssertTrue(player.isFollowingMusic)
        XCTAssertNil(player.message)
    }

    func testPickingAnotherSongWithoutFollowingReleasesTheQueue() {
        isFollowing = false
        playUntilTheFourthSong()
        stream.onEvent?(.stopped)
        stream.onEvent?(.playing(trackID: "Z"))

        XCTAssertEqual(player.status, .idle)
        XCTAssertEqual(player.message, String(localized: "Apple Music 正在播放其他歌曲"))
    }

    func testPausedInMusicAfterTheStopIsShownAsPaused() {
        playUntilTheFourthSong()
        stream.onEvent?(.stopped)
        stream.onEvent?(.paused(trackID: "C"))
        fireLiveTimers()

        XCTAssertEqual(player.status, .paused)
        XCTAssertNil(player.message)
        XCTAssertEqual(stream.currentTrackReads, 0)
    }

    /// 自動播放接上的歌不在歌單裡，不能重新請 Music 播它
    func testAutoplaySongIsNotRequestedAgainAfterAStop() {
        player.followsAutoplay = { true }
        player.play(items: [streamItem("a", trackID: "A", seconds: 100)], startIndex: 0)
        start("A")
        stream.onProgress?(99, "A")
        stream.onEvent?(.playing(trackID: "AUTO"))
        stream.finishRead(track("AUTO", position: 1))
        clock.advance(3)
        stream.onProgress?(20, "AUTO")
        timers.removeAll()
        stopForReal()
        XCTAssertEqual(player.currentItem?.stream?.trackID, "AUTO")

        player.togglePause()
        XCTAssertEqual(stream.resumes, 1)
        XCTAssertEqual(stream.played.count, 1)
        XCTAssertEqual(player.status, .playing)

        clock.advance(3)
        fireLiveTimers()
        stream.finishRead(nil)
        XCTAssertEqual(player.status, .paused, "Music did not go on")
        XCTAssertEqual(player.message, stopped)
    }

    // MARK: - 找 Music 的程序

    private final class FakeProcess: Sendable {}

    func testAProcessMissingFromTheListIsStillThereWhileItIsAlive() {
        let music = FakeProcess()
        nonisolated(unsafe) var listed: FakeProcess? = music
        nonisolated(unsafe) var isAlive = true
        let lookup = ProcessLookup<FakeProcess>(find: { listed }, isAlive: { _ in isAlive })
        XCTAssertTrue(lookup.current === music)

        listed = nil
        XCTAssertTrue(lookup.current === music)

        isAlive = false
        XCTAssertNil(lookup.current)
        isAlive = true
        XCTAssertNil(lookup.current, "a finished process does not come back")
    }

    func testTheNewProcessIsUsedAfterMusicWasReopened() {
        let old = FakeProcess(), new = FakeProcess()
        nonisolated(unsafe) var listed: FakeProcess? = old
        let lookup = ProcessLookup<FakeProcess>(find: { listed }, isAlive: { _ in true })
        XCTAssertTrue(lookup.current === old)
        listed = new
        XCTAssertTrue(lookup.current === new)
    }

    func testNothingIsFoundBeforeMusicWasEverSeen() {
        let lookup = ProcessLookup<FakeProcess>(find: { nil }, isAlive: { _ in true })
        XCTAssertNil(lookup.current)
    }
}
