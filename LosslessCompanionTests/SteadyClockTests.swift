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
}
