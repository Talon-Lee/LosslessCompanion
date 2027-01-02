//
//  StreamHearingTests.swift
//  LosslessCompanionTests
//
//  VU 錶聽不聽得到 Apple Music。沒有錄音權限、換了輸出、tap 一開始建不起來，以前都只會看到不動的指針。
//

import CoreAudio
import SwiftUI
import Synchronization
import XCTest
@testable import LosslessCompanion

private final class FakeTap: MusicTap {
    let uid: String
    let sampleRate: Double
    let musicPID: pid_t = 1
    let gaps = 0
    let hasSound: Bool
    private let stopped = Mutex(false)
    var isStopped: Bool { stopped.withLock { $0 } }

    init(uid: String, rate: Double, hasSound: Bool) {
        self.uid = uid
        sampleRate = rate
        self.hasSound = hasSound
    }

    func stop() { stopped.withLock { $0 = true } }
}

/// 假的 Music 與裝置。時間每問一次就過半秒，不必真的等
private final class FakeHost: @unchecked Sendable {
    private let lock = NSLock()
    private var _outputs = ["DAC"], _isAllowed = true, _isRunning: Bool? = true, _failures = 0
    private var _taps = [FakeTap](), _seconds: TimeInterval = 0

    private func locked<T>(_ work: () -> T) -> T { lock.withLock(work) }
    var outputs: [String] { get { locked { _outputs } } set { locked { _outputs = newValue } } }
    var isAllowed: Bool { get { locked { _isAllowed } } set { locked { _isAllowed = newValue } } }
    var isRunning: Bool? { get { locked { _isRunning } } set { locked { _isRunning = newValue } } }
    var failures: Int { get { locked { _failures } } set { locked { _failures = newValue } } }
    var taps: [FakeTap] { locked { _taps } }
    /// 正在聽的裝置
    var listening: [String] { taps.filter { !$0.isStopped }.map(\.uid) }

    func make(_ uid: String, _ rate: Double) throws -> MusicTap {
        try lock.withLock {
            if _failures > 0 {
                _failures -= 1
                throw MusicProcessTap.Failure.musicNotRunning
            }
            let tap = FakeTap(uid: uid, rate: rate, hasSound: _isAllowed && _outputs.contains(uid))
            _taps.append(tap)
            return tap
        }
    }

    var host: StreamTapHost {
        StreamTapHost(musicPID: { 1 }, outputUIDs: { self.outputs }, isOutputRunning: { self.isRunning }, sampleRate: { _ in 96_000 },
                      makeTap: { uid, rate, _ in try self.make(uid, rate) }, tickInterval: .milliseconds(1),
                      now: { self.locked { self._seconds += 0.5; return Date(timeIntervalSince1970: self._seconds) } })
    }
}

final class StreamHearingTests: XCTestCase {
    private var fake: FakeHost!
    private var monitor: StreamSampleMonitor!
    private var heard = [StreamHearing]()

    override func setUp() {
        fake = FakeHost()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hearing-\(UUID().uuidString).json")
        monitor = StreamSampleMonitor(store: StreamFingerprintStore(url: url), host: fake.host)
        heard = []
        monitor.onHearing = { [unowned self] in heard.append($0) }
    }

    override func tearDown() {
        monitor.onHearing = nil
        monitor.stop()
    }

    private func wait(_ what: String, until isDone: () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !isDone(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
        XCTAssertTrue(isDone(), what, file: file, line: line)
    }

    // MARK: - 從頭到尾

    /// 「驗證串流樣本」預設是關的。以前這時完全不檢查，沒有權限的人只看到不動的指針
    func testSilenceIsNoticedWithoutVerifyingSamples() {
        fake.isAllowed = false
        monitor.start(deviceUID: "DAC", verifies: false)
        wait("要發現收不到聲音") { self.heard == [.quiet, .silent] }

        // 在系統設定允許之後回到 App
        fake.isAllowed = true
        monitor.retryIfSilent()
        wait("允許之後要恢復") { self.heard == [.quiet, .silent, .heard] }
        XCTAssertEqual(fake.listening, ["DAC"])
    }

    func testSilenceIsNoticedWhileVerifyingSamplesToo() {
        fake.isAllowed = false
        monitor.start(deviceUID: "DAC", verifies: true)
        monitor.beginTrack(id: "A")
        monitor.setFormat(StreamFormat(sampleRate: 96_000, bitDepth: 24), reference: .none, makeSource: nil)
        wait("要發現收不到聲音") { self.heard == [.quiet, .silent] }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertEqual(heard, [.quiet, .silent], "不能來回跳")
    }

    /// 開始播下一首時也會再試一次
    func testTheNextSongTriesAgain() {
        fake.isAllowed = false
        monitor.start(deviceUID: "DAC", verifies: false)
        wait("要發現收不到聲音") { self.heard == [.quiet, .silent] }
        fake.isAllowed = true
        monitor.start(deviceUID: "DAC", verifies: false)
        wait("允許之後要恢復") { self.heard.last == .heard }
    }

    /// 播到一半換了輸出：以前 tap 留在原本那台，指針就停了
    func testTheTapFollowsMusicToAnotherDevice() {
        monitor.start(deviceUID: "DAC", verifies: false)
        wait("先聽 DAC") { self.fake.listening == ["DAC"] && self.heard == [.heard] }
        fake.outputs = ["Headphones"]
        wait("跟到耳機") { self.fake.listening == ["Headphones"] }
        // 下一首的通知帶的還是設定裡的裝置，不能被拉回去
        monitor.start(deviceUID: "DAC", verifies: false)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(fake.listening, ["Headphones"])
        XCTAssertEqual(heard, [.heard])
    }

    /// Music 剛打開時系統還查不到它的音訊程序，以前失敗一次就不再試
    func testAFailedTapIsTriedAgain() {
        fake.failures = 3
        monitor.start(deviceUID: "DAC", verifies: false)
        wait("要自己再試") { self.heard == [.heard] }
        XCTAssertEqual(fake.listening, ["DAC"])
    }

    /// 一直建不起來也要說，不能每次重試都重新計時
    func testATapThatNeverStartsIsSilence() {
        fake.failures = .max
        monitor.start(deviceUID: "DAC", verifies: false)
        wait("要發現收不到聲音") { self.heard == [.quiet, .silent] }
        fake.failures = 0
        wait("建得起來就恢復") { self.heard == [.quiet, .silent, .heard] }
    }

    /// 沒有 tap 時波形也要收得到橋接量的電平
    func testLevelsAreCollectedWithoutATap() {
        fake.failures = .max
        let ticks = Atomic<Int>(0)
        monitor.onTick = { ticks.add(1, ordering: .relaxed) }
        monitor.start(deviceUID: "DAC", verifies: false)
        wait("每個週期都要收一次") { ticks.load(ordering: .relaxed) > 20 }
        monitor.stop()
        monitor.onTick = nil
    }

    /// 下一首會重建沒有聲音的 tap，橋接剛量到的還沒收，不能跟著清掉
    func testRestartingASilentTapKeepsTheBridgeLevels() {
        LiveLevelMeter.accumulator.reset()
        defer { LiveLevelMeter.accumulator.reset() }
        fake.isAllowed = false
        monitor.start(deviceUID: "DAC", verifies: false)
        wait("要發現收不到聲音") { self.heard == [.quiet, .silent] }
        LiveLevelMeter.accumulator.record(left: 1, right: 1, frames: 2_205, sampleRate: 44_100, isMixed: true)
        let count = fake.taps.count
        monitor.start(deviceUID: "DAC", verifies: false)
        wait("重建過") { self.fake.taps.count > count }
        XCTAssertEqual(LiveLevelMeter.accumulator.blocks(after: 0).count, 1)
    }

    /// 播到一半改用 AirPlay：這台 Mac 沒有聲音，聽到過的 tap 也沒有東西可以量
    func testSwitchingToAirPlayIsNoticed() {
        monitor.start(deviceUID: "DAC", verifies: false)
        wait("先聽到") { self.heard == [.heard] }
        fake.outputs = []
        fake.isRunning = false
        wait("要發現沒有輸出") { self.heard == [.heard, .noOutput] }
        fake.outputs = ["DAC"]
        fake.isRunning = true
        wait("回到這台 Mac") { self.heard == [.heard, .noOutput, .heard] }
        XCTAssertEqual(fake.taps.count, 1, "同一個 tap 就夠了")
    }

    /// 換歌的空檔查不到 Music 的裝置，不能因此搬回設定裡的那台
    func testAnIdleMomentDoesNotMoveTheTap() {
        fake.outputs = ["Headphones"]
        monitor.start(deviceUID: "DAC", verifies: false)
        wait("聽耳機") { self.fake.listening == ["Headphones"] && self.heard == [.heard] }
        fake.outputs = []
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertEqual(fake.taps.count, 1)
    }

    func testStoppingLeavesNoTapBehind() {
        monitor.start(deviceUID: "DAC", verifies: false)
        wait("開始聽") { self.heard == [.heard] }
        XCTAssertTrue(monitor.isListening)
        monitor.stop()
        XCTAssertFalse(monitor.isListening)
        let count = fake.taps.count
        XCTAssertEqual(fake.listening, [])
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(fake.taps.count, count)
    }

    // MARK: - 判斷

    func testAQuietStartIsNotAProblem() {
        var watch = HearingWatch()
        let start = Date(timeIntervalSince1970: 0)
        for second in 0..<20 {
            watch.update(hasSound: false, isOutputRunning: true, at: start.addingTimeInterval(Double(second)))
            XCTAssertEqual(watch.state, second < 5 ? .unknown : .quiet)
            XCTAssertNil(StreamSilence.reason(hearing: watch.state, music: MusicProcessing()), "只憑開頭十幾秒的靜音，不能說收不到")
        }
        watch.update(hasSound: true, isOutputRunning: true, at: start.addingTimeInterval(20))
        XCTAssertEqual(watch.state, .heard)
    }

    func testSilenceThatGoesOnIsReported() {
        var watch = HearingWatch()
        let start = Date(timeIntervalSince1970: 0)
        for second in 0...20 { watch.update(hasSound: false, isOutputRunning: true, at: start.addingTimeInterval(Double(second))) }
        XCTAssertEqual(watch.state, .silent)
        XCTAssertEqual(StreamSilence.reason(hearing: watch.state, music: MusicProcessing()), .permission)
    }

    /// 音量是 0 有 Music 的回報為證，不必再等
    func testAKnownReasonIsShownAtOnce() {
        XCTAssertEqual(StreamSilence.reason(hearing: .quiet, music: MusicProcessing(volume: 0)), .muted)
        XCTAssertEqual(StreamSilence.reason(hearing: .quiet, music: MusicProcessing(isAirPlay: true)), .airPlay)
    }

    func testWaitingForMusicToStartIsNotSilence() {
        var watch = HearingWatch()
        let start = Date(timeIntervalSince1970: 0)
        for second in 0...3 { watch.update(hasSound: false, isOutputRunning: false, at: start.addingTimeInterval(Double(second))) }
        for second in 4...8 { watch.update(hasSound: false, isOutputRunning: true, at: start.addingTimeInterval(Double(second))) }
        XCTAssertEqual(watch.state, .unknown, "輸出跑起來才開始算")
        watch.update(hasSound: false, isOutputRunning: true, at: start.addingTimeInterval(9))
        XCTAssertEqual(watch.state, .quiet)
    }

    /// 之前聽得到，新的一首開頭靜音十幾秒，不能叫人去改權限
    func testALongSilentOpeningAfterSoundIsNotAProblem() {
        var watch = HearingWatch()
        let start = Date(timeIntervalSince1970: 0)
        watch.update(hasSound: true, isOutputRunning: true, at: start)
        watch.restart()
        for second in 1...60 { watch.update(hasSound: false, isOutputRunning: true, at: start.addingTimeInterval(Double(second))) }
        XCTAssertEqual(watch.state, .heard)
        watch.update(hasSound: false, isOutputRunning: true, at: start.addingTimeInterval(61))
        XCTAssertEqual(watch.state, .silent)
    }

    func testTheReasonFitsWhatMusicReports() {
        let normal = MusicProcessing()
        XCTAssertNil(StreamSilence.reason(hearing: .unknown, music: normal))
        XCTAssertNil(StreamSilence.reason(hearing: .heard, music: MusicProcessing(isAirPlay: true)))
        XCTAssertEqual(StreamSilence.reason(hearing: .silent, music: normal), .permission)
        XCTAssertEqual(StreamSilence.reason(hearing: .silent, music: nil), .permission)
        XCTAssertEqual(StreamSilence.reason(hearing: .silent, music: MusicProcessing(volume: 0)), .muted)
        XCTAssertEqual(StreamSilence.reason(hearing: .silent, music: MusicProcessing(isMuted: true)), .muted)
        XCTAssertEqual(StreamSilence.reason(hearing: .silent, music: MusicProcessing(isAirPlay: true)), .airPlay)
        XCTAssertEqual(StreamSilence.reason(hearing: .noOutput, music: MusicProcessing(isAirPlay: true)), .airPlay)
        XCTAssertNil(StreamSilence.reason(hearing: .noOutput, music: normal), "還在載入，不是聽不到")
    }

    /// Hog 模式不需要系統錄音權限也量得到，不能叫人去改權限。音量是 0 和 AirPlay 還是要說
    func testTheBridgeStandsInForTheMissingPermission() {
        func reason(_ hearing: StreamHearing, _ music: MusicProcessing) -> StreamSilence? {
            StreamSilence.reason(hearing: hearing, music: music, isBridging: true)
        }
        XCTAssertNil(reason(.silent, MusicProcessing()))
        XCTAssertEqual(reason(.silent, MusicProcessing(volume: 0)), .muted)
        XCTAssertEqual(reason(.silent, MusicProcessing(isAirPlay: true)), .airPlay)
    }

    func testTheTapListensWhereTheSoundIs() {
        XCTAssertEqual(TapTarget.uid(expected: "DAC", actual: []), "DAC")
        XCTAssertEqual(TapTarget.uid(expected: "DAC", actual: ["Speakers", "DAC"]), "DAC")
        XCTAssertEqual(TapTarget.uid(expected: "DAC", actual: ["Speakers"]), "Speakers")
        XCTAssertEqual(TapTarget.uid(expected: nil, actual: ["Speakers"]), "Speakers")
        XCTAssertNil(TapTarget.uid(expected: nil, actual: []))
    }

    // MARK: - 聲道排列

    private func sums(_ buffers: [[Float]], channels: UInt32) -> (left: Float, right: Float, frames: Int)? {
        let list = AudioBufferList.allocate(maximumBuffers: buffers.count)
        defer { free(list.unsafeMutablePointer) }
        let data = buffers.map { samples in
            let copy = UnsafeMutableBufferPointer<Float>.allocate(capacity: samples.count)
            _ = copy.initialize(from: samples)
            return copy
        }
        defer { data.forEach { $0.deallocate() } }
        for (index, samples) in data.enumerated() {
            list[index] = AudioBuffer(mNumberChannels: channels, mDataByteSize: UInt32(samples.count * 4), mData: samples.baseAddress)
        }
        return LevelMath.sumsOfSquares(list)
    }

    /// 以前只認得兩聲道交錯，其他裝置的指針不會動
    func testEveryChannelLayoutIsMeasured() {
        func check(_ result: (left: Float, right: Float, frames: Int)?, _ left: Float, _ right: Float, line: UInt = #line) {
            XCTAssertEqual(result?.left, left, line: line)
            XCTAssertEqual(result?.right, right, line: line)
            XCTAssertEqual(result?.frames, 2, line: line)
        }
        check(sums([[1, 2, 1, 2]], channels: 2), 2, 8)
        check(sums([[1, 1], [2, 2]], channels: 1), 2, 8)
        check(sums([[3, 3]], channels: 1), 18, 18)
        check(sums([[1, 2, 9, 9, 9, 9, 1, 2, 9, 9, 9, 9]], channels: 6), 2, 8)
        XCTAssertNil(sums([[]], channels: 2))
    }

    // MARK: - 橋接量的電平

    /// 平常不量；要了才量。送出去的是平方和與樣本數，和 tap 記的一樣，每次只算上次之後的
    func testTheBridgeMeasuresOnlyWhenAsked() throws {
        let ring = BridgeRing()
        let samples = (0..<1024).map { Float($0 % 2 == 0 ? 0.5 : -0.25) }
        ring.measure(samples, frames: 512)
        XCTAssertNil(ring.takeLevel())

        ring.setMeasuring(true)
        ring.measure(samples, frames: 512)
        ring.measure(samples, frames: 512)
        let level = try XCTUnwrap(ring.takeLevel())
        XCTAssertEqual(level.frames, 1024)
        XCTAssertEqual(LevelMath.rms(sumOfSquares: level.left, frames: level.frames), 0.5, accuracy: 0.0001)
        XCTAssertEqual(LevelMath.rms(sumOfSquares: level.right, frames: level.frames), 0.25, accuracy: 0.0001)
        XCTAssertNil(ring.takeLevel(), "同一段不能算兩次")
        XCTAssertEqual(samples[0], 0.5, "只讀，不改樣本")
    }

    /// 分成幾次讀都一樣：樣本數與能量一個都不少、不重複。換取樣率時，之前量到的不能算進新的
    func testEveryMeasuredSampleIsReportedOnce() {
        let ring = BridgeRing()
        ring.setMeasuring(true)
        let samples = [Float](repeating: 0.5, count: 2 * 480)
        var frames = 0, energy = 0.0
        for index in 1...2_000 {
            ring.measure(samples, frames: 480)
            guard index % 7 == 0 || index == 2_000, let level = ring.takeLevel() else { continue }
            frames += level.frames
            energy += Double(level.left)
        }
        XCTAssertEqual(frames, 2_000 * 480)
        XCTAssertEqual(energy, 2_000 * 480 * 0.25, accuracy: 0.01)

        ring.measure(samples, frames: 480)
        ring.reset()
        XCTAssertNil(ring.takeLevel())
        ring.measure(samples, frames: 480)
        XCTAssertEqual(ring.takeLevel()?.frames, 480)
    }

    /// 橋接的塊要帶著自己的取樣率、量完的時間和來源，波形才放得對位置
    func testABridgeBlockKeepsItsRateAndTime() {
        Thread.sleep(forTimeInterval: 1.05)
        LiveLevelMeter.accumulator.reset()
        defer { LiveLevelMeter.accumulator.reset() }
        let time = LiveLevelAccumulator.now() - 30_000_000
        LiveLevelMeter.recordFromBridge(left: 1, right: 2, frames: 9_600, sampleRate: 192_000, time: time)
        XCTAssertEqual(LiveLevelMeter.accumulator.blocks(after: 0),
                       [LiveLevelBlock(time: time, left: 1, right: 2, frames: 9_600, sampleRate: 192_000, isMixed: true)])
    }

    /// 兩個來源不能同時記：tap 有聲音時不收橋接的，tap 安靜一秒之後才收
    func testOnlyOneSourceFillsTheMeter() {
        LiveLevelMeter.accumulator.reset()
        defer { LiveLevelMeter.accumulator.reset() }
        func level() -> Float { LiveLevelMeter.accumulator.rms(at: LiveLevelAccumulator.now(), window: 0.05, delay: 0).left }
        LiveLevelMeter.recordFromTap(left: 0.25 * 512, right: 0, frames: 512, sampleRate: 44_100)
        LiveLevelMeter.recordFromBridge(left: 512, right: 512, frames: 512, sampleRate: 44_100, time: LiveLevelAccumulator.now())
        XCTAssertEqual(level(), 0.5, accuracy: 0.0001)

        Thread.sleep(forTimeInterval: 1.05)
        LiveLevelMeter.recordFromBridge(left: 512, right: 512, frames: 512, sampleRate: 44_100, time: LiveLevelAccumulator.now())
        XCTAssertEqual(level(), 1, accuracy: 0.0001)
    }

    /// 管線塞住一秒以上：tap 停下之前量的塊晚到，裡面的聲音 tap 已經記過了
    func testALateBridgeBlockIsNotCountedAgain() {
        defer {
            LiveLevelMeter.recordFromTap(left: 0, right: 0, frames: 0, sampleRate: 0, time: 0)
            LiveLevelMeter.accumulator.reset()
        }
        LiveLevelMeter.accumulator.reset()
        let time = LiveLevelAccumulator.now() - 2_000_000_000
        LiveLevelMeter.recordFromTap(left: 1, right: 1, frames: 512, sampleRate: 44_100, time: time)
        LiveLevelMeter.recordFromBridge(left: 1, right: 1, frames: 2_205, sampleRate: 44_100, time: time - 5_000_000)
        XCTAssertEqual(LiveLevelMeter.accumulator.blocks(after: 0).count, 1)
        LiveLevelMeter.recordFromBridge(left: 1, right: 1, frames: 2_205, sampleRate: 44_100, time: time + 1_100_000_000)
        XCTAssertEqual(LiveLevelMeter.accumulator.blocks(after: 0).count, 2)
    }

    // MARK: - 畫面

    /// 說明要放得進錶面的位置，不能把播放列撐高
    @MainActor func testTheExplanationFitsWhereTheMeterWas() {
        for scale in [1, 400 / StereoVUMeter.size.width] {
            for silence in [StreamSilence.permission, .muted, .airPlay] {
                let width = StereoVUMeter.size.width * scale
                let view = NSHostingView(rootView: VUSilenceNote(silence: silence, scale: scale).frame(width: width))
                XCTAssertLessThanOrEqual(view.fittingSize.height, StereoVUMeter.size.height * scale, "\(silence) \(scale)")
                if let folder = ProcessInfo.processInfo.environment["LC_NOTE_FOLDER"] {
                    view.frame = CGRect(origin: .zero, size: CGSize(width: width, height: StereoVUMeter.size.height * scale))
                    view.layoutSubtreeIfNeeded()
                    guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                    view.cacheDisplay(in: view.bounds, to: image)
                    try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/\(silence)-\(Int(scale * 100)).png"))
                }
            }
        }
    }
}
