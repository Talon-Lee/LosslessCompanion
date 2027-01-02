//
//  SteadyClockTests.swift
//  LosslessCompanionTests
//
//  播放時間每一秒要一樣長。位置是排隊問 Music 的，每兩秒的狀態查詢排在前面時，答案會晚到，
//  照答案顯示的話，秒數就會一長一短。
//

import Combine
import XCTest
@testable import LosslessCompanion

/// 一條序列佇列：每秒問一次位置，每兩秒問一次狀態。回傳每次位置讀到的時間與當時的位置
enum ScriptQueueModel {
    struct Reading: Equatable {
        let date: TimeInterval
        let position: TimeInterval
    }

    /// pollPhase、statusPhase：第一次各在第幾秒問。statusCost：狀態查詢要多久。start：時間 0 的播放位置
    static func readings(seconds: TimeInterval, pollPhase: TimeInterval, statusPhase: TimeInterval, statusCost: TimeInterval,
                         pollCost: TimeInterval = 0.03, start: TimeInterval) -> [Reading] {
        var jobs = [(asked: TimeInterval, cost: TimeInterval, isPoll: Bool)]()
        for time in stride(from: pollPhase, to: seconds, by: 1) { jobs.append((time, pollCost, true)) }
        for time in stride(from: statusPhase, to: seconds, by: 2) { jobs.append((time, statusCost, false)) }
        var free: TimeInterval = 0
        return jobs.sorted { $0.asked < $1.asked }.compactMap { job in
            free = max(free, job.asked) + job.cost
            return job.isPoll ? Reading(date: free, position: start + free) : nil
        }
    }
}

/// 假的時間：計時器照順序在指定的時間醒來
private final class VirtualTime {
    private(set) var seconds: TimeInterval = 0
    private var pending = [(date: TimeInterval, id: Int, work: () -> Void)]()
    private var lastID = 0

    var date: Date { Date(timeIntervalSince1970: 1_000 + seconds) }
    var isIdle: Bool { pending.isEmpty }

    func schedule(_ delay: TimeInterval, _ work: @escaping () -> Void) -> () -> Void {
        lastID += 1
        let id = lastID
        pending.append((seconds + delay, id, work))
        return { [weak self] in self?.pending.removeAll { $0.id == id } }
    }

    func run(until end: TimeInterval) {
        while let next = pending.filter({ $0.date <= end }).min(by: { ($0.date, $0.id) < ($1.date, $1.id) }) {
            pending.removeAll { $0.id == next.id }
            seconds = max(seconds, next.date)
            next.work()
        }
        seconds = end
    }
}

final class SteadyClockTests: XCTestCase {
    private var time: VirtualTime!
    private var stream: FakeStream!
    private var local: FakeLocal!
    private var player: PlaybackCoordinator!
    private var changes = [(label: String, date: TimeInterval)]()
    private var watching: AnyCancellable?

    private var clock: PlaybackClock { player.clock }

    override func setUp() {
        let time = VirtualTime()
        self.time = time
        stream = FakeStream()
        local = FakeLocal()
        player = PlaybackCoordinator(local: local, stream: stream, deviceUID: { "DAC" }, now: { time.date },
                                     clock: PlaybackClock(now: { time.date }, schedule: time.schedule), schedule: { _, _ in })
        changes = []
        watching = clock.$shown.map { Format.time($0) }.removeDuplicates().sink { [unowned self] in changes.append(($0, self.time.seconds)) }
    }

    override func tearDown() { watching = nil }

    private func playStream(seconds: Double = 200) {
        player.play(items: [streamItem("a", trackID: "00000000000000AA", seconds: seconds), streamItem("b", trackID: "00000000000000BB")], startIndex: 0)
        stream.finishPlay()
    }

    private func report(_ position: TimeInterval, at date: TimeInterval) {
        time.run(until: date)
        stream.onProgress?(position, nil)
    }

    private func gaps(_ changes: [(label: String, date: TimeInterval)]) -> [TimeInterval] {
        zip(changes.dropFirst(), changes).map { $0.date - $1.date }
    }

    private func assertNeverBackwards(file: StaticString = #filePath, line: UInt = #line) {
        let seconds = changes.map { $0.label.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) } }
        XCTAssertEqual(seconds, seconds.sorted(), file: file, line: line)
    }

    // MARK: - 一長一短的秒數

    /// 狀態查詢要 0.49 秒時，照回報顯示的標籤在 1.10、1.63、3.10、3.63 秒變，和實際錄到的一樣
    func testASlowStatusQueryNoLongerMakesSecondsUneven() {
        playStream()
        var raw = [(label: String, date: TimeInterval)]()
        for reading in ScriptQueueModel.readings(seconds: 30, pollPhase: 0.6, statusPhase: 0.58, statusCost: 0.49, start: 6.5) {
            report(reading.position, at: reading.date)
            let label = Format.time(clock.elapsed)
            if label != raw.last?.label { raw.append((label, reading.date)) }
        }
        XCTAssertEqual(raw.prefix(6).map(\.label), ["0:07", "0:08", "0:09", "0:10", "0:11", "0:12"])
        for (change, expected) in zip(raw, [1.10, 1.63, 3.10, 3.63, 5.10, 5.63]) { XCTAssertEqual(change.date, expected, accuracy: 0.001) }

        let steady = changes.drop { $0.label != "0:09" }
        XCTAssertGreaterThan(steady.count, 25)
        for gap in gaps(Array(steady)) { XCTAssertEqual(gap, 1, accuracy: 0.03) }
        assertNeverBackwards()
    }

    /// 較輕的情況：0.7 秒與 1.3 秒輪流
    func testAShorterDelayIsEvenToo() {
        playStream()
        var raw = [(label: String, date: TimeInterval)]()
        for reading in ScriptQueueModel.readings(seconds: 30, pollPhase: 0.5, statusPhase: 0.45, statusCost: 0.35, start: 17.7) {
            report(reading.position, at: reading.date)
            let label = Format.time(clock.elapsed)
            if label != raw.last?.label { raw.append((label, reading.date)) }
        }
        for gap in gaps(Array(raw.dropFirst())) { XCTAssertEqual(abs(gap - 1), 0.3, accuracy: 0.02) }
        for gap in gaps(Array(changes.dropFirst(3))) { XCTAssertEqual(gap, 1, accuracy: 0.03) }
        assertNeverBackwards()
    }

    /// 主執行緒忙，回報晚 0.4 秒才送到：用讀到的時間對時
    func testALateDeliveryIsCountedFromWhenItWasRead() {
        playStream()
        for second in 1...20 {
            stream.progressAge = second % 2 == 0 ? 0.4 : 0
            report(Double(second) + 0.2, at: Double(second) + stream.progressAge)
        }
        for gap in gaps(Array(changes.dropFirst(3))) { XCTAssertEqual(gap, 1, accuracy: 0.01) }
        assertNeverBackwards()
    }

    /// 回報本身有誤差，也不能倒退或跳過一秒
    func testJitterNeitherRepeatsNorSkipsASecond() {
        playStream()
        let errors = [0.0, 0.25, -0.3, 0.1, -0.2, 0.3, -0.3, 0.3, 0.05, -0.25]
        for second in 1...60 { report(Double(second) + errors[second % errors.count], at: Double(second)) }
        assertNeverBackwards()
        for gap in gaps(Array(changes.dropFirst(3))) { XCTAssertEqual(gap, 1, accuracy: 0.16) }
    }

    /// 本地歌曲每半秒回報一次
    func testLocalSongsTickEvenly() {
        player.play(items: [localItem("a")], startIndex: 0)
        local.finishPlay()
        local.onTrackStarted?(0, AudioSourceFormat(sampleRate: 44_100, bitsPerSample: 16, channels: 2, frameCount: 200 * 44_100), .directInteger)
        for step in 1...40 {
            time.run(until: Double(step) * 0.55)
            local.onPosition?(0, Int64(time.seconds * 44_100))
        }
        for gap in gaps(Array(changes.dropFirst(2))) { XCTAssertEqual(gap, 1, accuracy: 0.03) }
        XCTAssertEqual(changes.last?.label, "0:22")
        assertNeverBackwards()
    }

    // MARK: - 載入與緩衝

    func testTheTimeWaitsWhileMusicIsLoading() {
        playStream()
        for second in 1...5 { report(0, at: Double(second)) }
        time.run(until: 5.9)
        XCTAssertEqual(clock.shown, 0)
        XCTAssertTrue(time.isIdle)
        report(0.4, at: 6)
        time.run(until: 6.7)
        XCTAssertEqual(clock.shown, 1)
    }

    /// 播到一半停下來緩衝：最多多走一秒，之後停在原地等，不倒退
    func testBufferingHoldsTheTime() {
        playStream()
        for second in 1...10 { report(Double(second), at: Double(second)) }
        for second in 11...15 { report(10.2, at: Double(second)) }
        XCTAssertEqual(clock.shown, 11)
        for second in 16...20 { report(10.2 + Double(second - 15), at: Double(second)) }
        XCTAssertEqual(clock.shown, 15)
        assertNeverBackwards()
    }

    /// Music 一直不回答時，不會無止境地自己往前走
    func testTheTimeStopsWithoutReports() {
        playStream()
        for second in 1...5 { report(Double(second), at: Double(second)) }
        time.run(until: 30)
        XCTAssertEqual(clock.shown, 8)
    }

    // MARK: - 暫停、跳轉、換歌

    func testPausingFreezesTheTimeWhereItIs() {
        playStream()
        for second in 1...10 { report(Double(second) + 0.3, at: Double(second)) }
        time.run(until: 10.9)
        XCTAssertEqual(clock.shown, 11)
        player.togglePause()
        XCTAssertEqual(player.status, .paused)
        // 畫面已經是 11 秒，最後一次回報是 10.3 秒
        XCTAssertEqual(clock.shown, 11)
        XCTAssertTrue(time.isIdle, "暫停時不留計時器")
        time.run(until: 60)
        XCTAssertEqual(clock.shown, 11)
        XCTAssertEqual(clock.current, 11.2, accuracy: 0.01)

        player.togglePause()
        time.run(until: 60.5)
        XCTAssertEqual(clock.shown, 11, "Music 真的接著播才走")
        for second in 0...5 { report(11.5 + Double(second), at: 61 + Double(second)) }
        XCTAssertEqual(clock.shown, 16)
        assertNeverBackwards()
    }

    func testSeekingShowsTheNewPlaceAtOnce() {
        playStream()
        for second in 1...10 { report(Double(second), at: Double(second)) }
        player.seek(to: 150.6)
        XCTAssertEqual(clock.shown, 150.6)
        // 跳之前問的位置，現在才回來
        report(10.4, at: 10.4)
        XCTAssertEqual(clock.shown, 150.6)
        report(151.4, at: 11.4)
        XCTAssertEqual(clock.shown, 151)

        player.seek(to: 149.8)
        XCTAssertEqual(clock.shown, 149.8, "往回拖一點點也要照做")
        report(152, at: 12)
        XCTAssertEqual(clock.shown, 149.8)
        report(150.6, at: 13)
        time.run(until: 13.5)
        XCTAssertEqual(clock.shown, 151)
    }

    /// 在 Music 裡拖回前面
    func testAJumpMadeInMusicIsFollowed() {
        playStream()
        for second in 1...100 { report(Double(second), at: Double(second)) }
        report(20, at: 101)
        XCTAssertEqual(clock.shown, 20)
        report(21, at: 102)
        report(80, at: 103)
        XCTAssertEqual(clock.shown, 80)
    }

    func testTheNextSongStartsFromZero() {
        playStream()
        for second in 1...30 { report(Double(second), at: Double(second)) }
        player.next()
        XCTAssertEqual(clock.shown, 0)
        time.run(until: 33)
        XCTAssertEqual(clock.shown, 0)
        stream.finishPlay()
        report(0.5, at: 34)
        time.run(until: 34.6)
        XCTAssertEqual(clock.shown, 1)
        player.stop()
        XCTAssertEqual(clock.shown, 0)
        XCTAssertTrue(time.isIdle)
    }

    func testTheTimeStopsAtTheEndOfTheSong() {
        playStream(seconds: 10.5)
        for second in 1...9 { report(Double(second), at: Double(second)) }
        time.run(until: 11.9)
        XCTAssertEqual(clock.shown, 10)
        XCTAssertTrue(time.isIdle)
    }

    // MARK: - 省電

    /// 整秒才發布，推算本身不讓畫面重算
    func testTheDisplayChangesOncePerSecond() {
        playStream()
        var updates = 0
        let token = clock.$shown.dropFirst().sink { _ in updates += 1 }
        for reading in ScriptQueueModel.readings(seconds: 60, pollPhase: 0.6, statusPhase: 0.58, statusCost: 0.49, start: 0) {
            report(reading.position, at: reading.date)
        }
        XCTAssertEqual(updates, 60, accuracy: 1)
        withExtendedLifetime(token) {}
    }

    // MARK: - 隨機測試找到的（PlaybackStressTests）

    private func startLocal(_ name: String, at index: Int = 0) {
        local.finishPlay()
        local.onTrackStarted?(index, AudioSourceFormat(sampleRate: 44_100, bitsPerSample: 16, channels: 2, frameCount: 200 * 44_100), .directInteger)
    }

    /// 換一批歌時，引擎還會送來上一首的位置
    func testTheLastPositionOfTheOldSongIsNotShown() {
        player.play(items: [localItem("a")], startIndex: 0)
        startLocal("a")
        local.onPosition?(0, 90 * 44_100)
        player.play(items: [localItem("b", seconds: 30)], startIndex: 0)
        local.onPosition?(0, 90 * 44_100)
        XCTAssertEqual(clock.shown, 0)
        XCTAssertEqual(clock.elapsed, 0)
        startLocal("b")
        local.onPosition?(0, 44_100)
        XCTAssertEqual(clock.elapsed, 1)
    }

    /// 暫停中拖曳，路上還有拖之前的位置
    func testDraggingWhilePausedStaysWhereItWasDropped() {
        player.play(items: [localItem("a")], startIndex: 0)
        startLocal("a")
        local.onPosition?(0, 5 * 44_100)
        player.togglePause()
        time.run(until: 20)
        player.seek(to: 49.7)
        local.onPosition?(0, 5 * 44_100)
        XCTAssertEqual(clock.shown, 49.7)
        time.run(until: 20.3)
        local.onPosition?(0, Int64(49.7 * 44_100))
        XCTAssertEqual(clock.shown, 49.7)
    }

    /// 引擎每 0.25 秒回報一次，第一筆常常是 0
    func testLocalSongsTickEvenlyAtTheRealPace() {
        player.play(items: [localItem("a")], startIndex: 0)
        startLocal("a")
        for step in 0...80 {
            time.run(until: Double(step) * 0.253)
            local.onPosition?(0, Int64(time.seconds * 44_100))
        }
        for gap in gaps(Array(changes.dropFirst(2))) { XCTAssertEqual(gap, 1, accuracy: 0.03) }
        assertNeverBackwards()
    }

    /// Music 剛重開、還沒接回原本的位置時又拖到別處
    func testDraggingWhileResumingKeepsTheNewPlace() {
        playStream()
        for second in 1...25 { report(Double(second), at: Double(second)) }
        XCTAssertTrue(player.musicWillRestart())
        player.musicDidRestart()
        stream.finishPlay()
        player.seek(to: 120)
        XCTAssertEqual(stream.seeks, [], "歌還沒開始播，現在跳會跳到別首")
        report(1.2, at: 28)
        XCTAssertEqual(stream.seeks, [120])
        XCTAssertEqual(clock.shown, 120)
    }

    /// 再播一次 Music 手上快播完的那首：還沒從頭開始之前，回報的是上一輪的結尾
    func testReplayingASongIgnoresItsOldEnd() {
        player.play(items: [streamItem("a", trackID: "00000000000000AA", seconds: 60)], startIndex: 0)
        stream.finishPlay()
        for second in 1...58 { time.run(until: Double(second)); stream.onProgress?(Double(second), "00000000000000AA") }
        player.play(items: [streamItem("a2", trackID: "00000000000000AA", seconds: 60)], startIndex: 0)
        stream.finishPlay()
        for second in 59...61 { time.run(until: Double(second)); stream.onProgress?(58.4, "00000000000000AA") }
        XCTAssertEqual(player.status, .playing)
        XCTAssertEqual(clock.elapsed, 0)
        for second in 62...70 { time.run(until: Double(second)); stream.onProgress?(Double(second) - 61.5, "00000000000000AA") }
        XCTAssertEqual(clock.shown, 8)
        XCTAssertEqual(player.currentItem?.id, "a2")
    }

    /// Music 按了繼續之後好幾秒才真的動
    func testTheTimeWaitsForASlowResume() {
        playStream()
        for second in 1...10 { report(Double(second), at: Double(second)) }
        player.togglePause()
        time.run(until: 30)
        player.togglePause()
        for second in 31...34 { report(10.3, at: Double(second)) }
        XCTAssertEqual(clock.shown, 10)
        for second in 35...40 { report(10.3 + Double(second - 34), at: Double(second)) }
        XCTAssertEqual(clock.shown, 16)
        assertNeverBackwards()
    }

    /// 歌剛開始那一秒就在 Music 按了暫停：通知當時不能算數，之後位置一直停著，就要看得出來
    func testAPauseInTheFirstSecondIsNoticedLater() {
        playStream()
        stream.onEvent?(.playing(trackID: first))
        time.run(until: 1)
        stream.onEvent?(.paused(trackID: first))
        XCTAssertEqual(player.status, .playing)
        for second in 1...4 { time.run(until: Double(second)); stream.onProgress?(1.6, first) }
        XCTAssertEqual(player.status, .playing)
        for second in 5...6 { time.run(until: Double(second)); stream.onProgress?(1.6, first) }
        XCTAssertEqual(player.status, .paused)
        player.togglePause()
        XCTAssertEqual(stream.resumes, 1)
    }

    /// Music 接回去要好幾秒時，位置也是停著的，但不是暫停
    func testASlowResumeIsNotAPause() {
        playStream()
        for second in 1...10 { time.run(until: Double(second)); stream.onProgress?(Double(second), first) }
        player.togglePause()
        stream.onEvent?(.paused(trackID: first))
        time.run(until: 20)
        player.togglePause()
        for second in 21...27 { time.run(until: Double(second)); stream.onProgress?(10.3, first) }
        XCTAssertEqual(player.status, .playing)
    }

    /// 載入很久但沒有暫停的歌，不能當成暫停
    func testASlowStartIsNotAPause() {
        playStream()
        stream.onEvent?(.paused(trackID: first))
        stream.onEvent?(.playing(trackID: first))
        for second in 1...9 { time.run(until: Double(second)); stream.onProgress?(0, first) }
        XCTAssertEqual(player.status, .playing)
    }

    // MARK: - 隨機測試找到的：播放與暫停

    private let first = "00000000000000AA", second = "00000000000000BB"

    /// 排定的檢查要自己執行時用
    private func makePlayerCollectingChecks() -> () -> DispatchWorkItem? {
        var checks = [DispatchWorkItem]()
        let time = self.time!
        player = PlaybackCoordinator(local: local, stream: stream, deviceUID: { "DAC" }, now: { time.date },
                                     clock: PlaybackClock(now: { time.date }, schedule: time.schedule), schedule: { checks.append($1) })
        return {
            checks.removeAll { $0.isCancelled }
            return checks.isEmpty ? nil : checks.removeFirst()
        }
    }

    /// Music 接回來之後停在中途沒動：只憑一筆回報不能一直往前走，不然下一筆到了就要倒退
    func testOneReportDoesNotRunFarAhead() {
        playStream()
        report(1.6, at: 2)
        time.run(until: 9)
        XCTAssertLessThanOrEqual(clock.shown, 3)
        report(1.6, at: 9)
        report(1.6, at: 10)
        XCTAssertLessThanOrEqual(clock.shown, 3)
        assertNeverBackwards()
    }

    /// 暫停時在 Music 拖到前面：接回來之後馬上跟上，不再停在舊的秒數
    func testADragMadeInMusicWhilePausedIsFollowedAfterResuming() {
        playStream()
        for second in 1...44 { report(Double(second), at: Double(second)) }
        player.togglePause()
        time.run(until: 60)
        player.togglePause()
        report(28.2, at: 60.5)
        XCTAssertEqual(clock.shown, 28)
    }

    /// 剛按過暫停又繼續，歌正好在這時停掉：要再問一次，不能一直顯示播放中
    func testAStopRightAfterAnActionIsChecked() {
        let nextCheck = makePlayerCollectingChecks()
        playStream()
        stream.onEvent?(.playing(trackID: first))
        for second in 1...50 { time.run(until: Double(second)); stream.onProgress?(Double(second), first) }
        player.togglePause()
        player.togglePause()
        stream.isStopped = true
        stream.onEvent?(.stopped)
        XCTAssertEqual(player.status, .playing)
        time.run(until: 54)
        while stream.currentTrackCompletion == nil, let check = nextCheck() { check.perform() }
        stream.finishRead(nil)
        XCTAssertEqual(player.status, .paused)
        XCTAssertEqual(player.currentItem?.id, "a")
    }

    /// 本地的歌：繼續之後、Music 停下來之前又按了暫停，引擎不能自己播起來
    func testPausingAgainWhileMusicStopsKeepsTheLocalSongPaused() {
        player.play(items: [localItem("a")], startIndex: 0)
        local.finishPlay()
        local.onTrackStarted?(0, AudioSourceFormat(sampleRate: 44_100, bitsPerSample: 16, channels: 2, frameCount: 44_100 * 200), .directInteger)
        player.togglePause()
        stream.completesPauseImmediately = false
        player.togglePause()
        player.togglePause()
        XCTAssertEqual(player.status, .paused)
        stream.pauseCompletion?()
        XCTAssertEqual(local.pausedStates.last, true)
    }

    /// 歌還在載入就按暫停：Music 這時沒有東西可以停，開始播之後要再停一次
    func testPausingWhileASongLoadsStopsItWhenItStarts() {
        var pauses = 0
        playStream()
        player.togglePause()
        stream.log = { if $0 == "stream.pause" { pauses += 1 } }
        time.run(until: 3)
        stream.onEvent?(.playing(trackID: first))
        // Music 停下來時會先回報一次播放，不是使用者按的
        stream.onEvent?(.playing(trackID: first))
        XCTAssertEqual(pauses, 1)
        XCTAssertEqual(player.status, .paused)
        stream.onEvent?(.paused(trackID: first))
        // 之後才是使用者在 Music 按的
        time.run(until: 8)
        stream.onEvent?(.playing(trackID: first))
        XCTAssertEqual(pauses, 1)
        XCTAssertEqual(player.status, .playing)
    }

    /// 繼續之後馬上又暫停：Music 還沒接回去，第二次暫停沒有作用，它接回來時要再停一次
    func testPausingRightAfterResumingStopsItWhenItStarts() {
        var pauses = 0
        playStream()
        stream.onEvent?(.playing(trackID: first))
        for second in 1...10 { report(Double(second), at: Double(second)) }
        player.togglePause()
        stream.onEvent?(.paused(trackID: first))
        time.run(until: 20)
        player.togglePause()
        player.togglePause()
        stream.log = { if $0 == "stream.pause" { pauses += 1 } }
        time.run(until: 24)
        stream.onEvent?(.playing(trackID: first))
        XCTAssertEqual(pauses, 1)
        XCTAssertEqual(player.status, .paused)
    }

    /// 一般的暫停之後在 Music 按播放，要照樣跟上
    func testPlayingInMusicAfterANormalPauseIsFollowed() {
        var pauses = 0
        playStream()
        stream.onEvent?(.playing(trackID: first))
        for second in 1...10 { report(Double(second), at: Double(second)) }
        player.togglePause()
        stream.onEvent?(.paused(trackID: first))
        stream.log = { if $0 == "stream.pause" { pauses += 1 } }
        time.run(until: 13)
        stream.onEvent?(.playing(trackID: first))
        XCTAssertEqual(pauses, 0)
        XCTAssertEqual(player.status, .playing)
    }

    /// 歌還在載入就拖：現在跳的會是上一首，要等這首開始
    func testDraggingWhileASongLoadsWaitsForIt() {
        playStream()
        stream.onEvent?(.playing(trackID: first))
        for second in 1...10 { time.run(until: Double(second)); stream.onProgress?(Double(second), first) }
        player.next()
        stream.finishPlay()
        stream.onProgress?(10.5, first)
        player.seek(to: 90)
        XCTAssertEqual(stream.seeks, [])
        time.run(until: 13)
        stream.onProgress?(1.2, second)
        XCTAssertEqual(stream.seeks, [90])
        XCTAssertEqual(clock.shown, 90)
    }

    /// 換歌失敗：畫面停在新的一首，舊的那首不能還在播
    func testAFailedSongDoesNotLeaveTheOldOnePlaying() {
        var pauses = 0
        player.play(items: [streamItem("a", trackID: first), streamItem("b", trackID: second)], startIndex: 0)
        stream.finishPlay()
        stream.onEvent?(.playing(trackID: first))
        for second in 1...10 { report(Double(second), at: Double(second)) }
        player.next()
        stream.log = { if $0 == "stream.pause" { pauses += 1 } }
        stream.finishPlay(MusicScriptError.failed(-1728, "找不到"))
        stream.onEvent?(.playing(trackID: first))
        stream.onEvent?(.paused(trackID: first))
        XCTAssertEqual(player.status, .paused)
        XCTAssertEqual(pauses, 1)
        XCTAssertEqual(player.currentItem?.id, "b")
        XCTAssertEqual(player.queue.count, 2)
    }

    /// 逾時的歌等一下可能就開始了，不能去停它
    func testATimedOutSongIsNotPaused() {
        var pauses = 0
        player.play(items: [streamItem("a", trackID: first)], startIndex: 0)
        stream.log = { if $0 == "stream.pause" { pauses += 1 } }
        stream.finishPlay(MusicScriptError.failed(-1712, "逾時"))
        XCTAssertEqual(pauses, 0)
        stream.onEvent?(.playing(trackID: first))
        XCTAssertEqual(player.status, .playing)
    }

    /// 通知沒說是哪一首：可能還是上一首，也可能就是這首，兩次都要停
    func testAnUnnamedStartIsPausedToo() {
        var pauses = 0
        playStream()
        player.togglePause()
        stream.log = { if $0 == "stream.pause" { pauses += 1 } }
        time.run(until: 3)
        stream.onEvent?(.playing(trackID: nil))
        stream.onEvent?(.playing(trackID: first))
        XCTAssertEqual(pauses, 2)
        XCTAssertEqual(player.status, .paused)
    }

    /// 剛選了另一首本地的歌，上一段正好播完：不能把新選的這首當成播完而往下跳
    func testTheEndOfTheOldLocalRunDoesNotSkipTheNewSong() {
        player.play(items: [localItem("a")], startIndex: 0)
        local.finishPlay()
        local.onTrackStarted?(0, AudioSourceFormat(sampleRate: 44_100, bitsPerSample: 16, channels: 2, frameCount: 44_100 * 200), .directInteger)
        player.play(items: [localItem("b"), streamItem("c", trackID: second)], startIndex: 0)
        local.onFinished?(0)
        XCTAssertEqual(stream.played.count, 0)
        local.finishPlay()
        XCTAssertEqual(player.currentItem?.id, "b")
        XCTAssertEqual(player.status, .playing)
        // 新的這段播完就照常往下
        local.onFinished?(0)
        XCTAssertEqual(player.currentItem?.id, "c")
    }

    /// 拖了還在載入的歌，Music 卻換到別首：那個位置是前一首的，不能套到這首
    func testAPlaceWaitingForOneSongIsNotUsedForAnother() {
        let nextCheck = makePlayerCollectingChecks()
        player.followsMusic = { true }
        playStream()
        player.seek(to: 150)
        time.run(until: 12)
        stream.onEvent?(.playing(trackID: "E000000000000001"))
        while stream.currentTrackCompletion == nil, let check = nextCheck() { check.perform() }
        stream.finishRead(MusicCurrentTrack(trackID: "E000000000000001", title: "e", artist: "", album: "", duration: 25, position: 0.2, isPlaying: true))
        XCTAssertEqual(player.currentItem?.title, "e")
        let seeks = stream.seeks
        stream.onProgress?(1.5, "E000000000000001")
        XCTAssertEqual(stream.seeks, seeks)
        XCTAssertLessThan(clock.shown, 25)
    }

    /// 跟著 Music 顯示的歌重播失敗而停住，之後又播起來：秒數要接著走
    func testAFollowedSongIsTakenUpAgainAfterItWasHalted() {
        let nextCheck = makePlayerCollectingChecks()
        player.followsMusic = { true }
        let track = MusicCurrentTrack(trackID: first, title: "e", artist: "", album: "", duration: 200, position: 3, isPlaying: true)
        stream.onEvent?(.playing(trackID: first))
        stream.finishRead(track)
        player.jump(to: 0)
        stream.finishPlay(MusicScriptError.failed(-1728, "找不到"))
        XCTAssertEqual(player.status, .paused)
        time.run(until: 5)
        player.togglePause()
        stream.onEvent?(.playing(trackID: first))
        time.run(until: 9)
        while stream.currentTrackCompletion == nil, let check = nextCheck() { check.perform() }
        stream.finishRead(track)
        for second in 10...15 { time.run(until: Double(second)); stream.onProgress?(Double(second) - 6, first) }
        XCTAssertEqual(player.status, .playing)
        XCTAssertEqual(clock.elapsed, 9)
    }

    /// 按了繼續馬上按停止：Music 晚一點才接回去，那時要再停一次
    func testStoppingRightAfterResumingStopsItWhenItStarts() {
        playStream()
        stream.onEvent?(.playing(trackID: first))
        for second in 1...10 { time.run(until: Double(second)); stream.onProgress?(Double(second), first) }
        player.togglePause()
        stream.onEvent?(.paused(trackID: first))
        time.run(until: 20)
        player.togglePause()
        time.run(until: 20.5)
        var pauses = 0
        stream.log = { if $0 == "stream.pause" { pauses += 1 } }
        player.stop()
        XCTAssertEqual(pauses, 1)
        time.run(until: 21)
        stream.onEvent?(.playing(trackID: first))
        XCTAssertEqual(pauses, 2)
        XCTAssertEqual(player.status, .idle)
    }

    /// 一秒內連按暫停、繼續、暫停：前一次暫停的通知混在中間，Music 最後卻接回去了。過一下要再停一次
    func testPressingPauseRepeatedlyEndsPaused() {
        let nextCheck = makePlayerCollectingChecks()
        var pauses = 0
        playStream()
        for second in 1...10 { report(Double(second), at: Double(second)) }
        while nextCheck() != nil {}
        stream.onEvent?(.playing(trackID: first))
        player.togglePause()
        player.togglePause()
        player.togglePause()
        stream.onEvent?(.playing(trackID: first))
        stream.onEvent?(.paused(trackID: nil))
        stream.onEvent?(.playing(trackID: first))
        stream.log = { if $0 == "stream.pause" { pauses += 1 } }
        time.run(until: 13)
        while pauses == 0, let check = nextCheck() { check.perform() }
        XCTAssertEqual(pauses, 1)
        XCTAssertEqual(player.status, .paused)
        // 停下來之後就不再送
        stream.onEvent?(.paused(trackID: first))
        while let check = nextCheck() { check.perform() }
        XCTAssertEqual(pauses, 1)
    }

    /// 暫停後馬上在 Music 點別首：那首不能被停掉
    func testASongPickedInMusicRightAfterPausingKeepsPlaying() {
        let nextCheck = makePlayerCollectingChecks()
        var pauses = 0
        playStream()
        for second in 1...10 { report(Double(second), at: Double(second)) }
        player.togglePause()
        stream.log = { if $0 == "stream.pause" { pauses += 1 } }
        stream.onEvent?(.playing(trackID: "E000000000000001"))
        time.run(until: 13)
        while let check = nextCheck() { check.perform() }
        XCTAssertEqual(pauses, 0)
    }

    /// 跟著 Music 換到別首時，讀到的位置是 Music 說的，接下來的回報馬上就要算數
    func testTheFirstReportAfterFollowingASongCounts() {
        player.followsMusic = { true }
        stream.onEvent?(.playing(trackID: first))
        stream.finishRead(MusicCurrentTrack(trackID: first, title: "e", artist: "", album: "", duration: 200, position: 28.7, isPlaying: true))
        XCTAssertEqual(clock.shown, 28.7)
        time.run(until: 0.5)
        stream.onProgress?(0.2, first)
        XCTAssertEqual(clock.shown, 0)
    }

    /// 舊的那首快播完時按下一首，Music 換得慢，播完先接了一首自動播放的
    private func playExtraSongBeforeTheNext(_ nextCheck: () -> DispatchWorkItem?) {
        player.play(items: [streamItem("a", trackID: first, seconds: 20), streamItem("b", trackID: second)], startIndex: 0)
        stream.finishPlay()
        stream.onEvent?(.playing(trackID: first))
        for second in 1...15 { time.run(until: Double(second)); stream.onProgress?(Double(second), first) }
        player.next()
        stream.finishPlay()
        while nextCheck() != nil {}
        time.run(until: 20)
        stream.onEvent?(.playing(trackID: "E000000000000001"))
    }

    /// 這首自動播放的馬上就會換掉：不能跟著它走而丟掉佇列，也不能停在準備中
    func testAnAutoplaySongBeforeOursKeepsTheQueue() {
        let nextCheck = makePlayerCollectingChecks()
        player.followsMusic = { true }
        playExtraSongBeforeTheNext(nextCheck)
        XCTAssertEqual(stream.currentTrackReads, 0)
        time.run(until: 22)
        while stream.currentTrackCompletion == nil, let check = nextCheck() { check.perform() }
        stream.finishRead(MusicCurrentTrack(trackID: second, title: "b", artist: "A", album: "B", duration: 200, position: 0.5, isPlaying: true))
        XCTAssertEqual(player.queue.map(\.id), ["a", "b"])
        XCTAssertEqual(player.currentItem?.id, "b")
        XCTAssertEqual(player.status, .playing)
    }

    /// 沒有跟著 Music 顯示時也一樣；等不到才算使用者換了歌
    func testAnAutoplaySongBeforeOursKeepsTheQueueWithoutFollowing() {
        for isOursLate in [true, false] {
            setUp()
            let nextCheck = makePlayerCollectingChecks()
            playExtraSongBeforeTheNext(nextCheck)
            XCTAssertEqual(player.queue.count, 2)
            time.run(until: 21)
            if isOursLate { stream.onEvent?(.playing(trackID: second)) }
            time.run(until: 22)
            while let check = nextCheck() { check.perform() }
            XCTAssertEqual(player.currentItem?.id, isOursLate ? "b" : nil)
            XCTAssertEqual(player.status, isOursLate ? .playing : .idle)
        }
    }
}
