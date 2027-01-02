//
//  StreamLoudnessTests.swift
//  LosslessCompanionTests
//

import AVFoundation
import Accelerate
import XCTest
@testable import LosslessCompanion

// MARK: - Simulator

private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 1 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// 假的 Music 與 tap：照時間順序把音訊塊和晚到的位置回報送進記錄器
private final class Simulator {
    let recorder = StreamLoudnessRecorder()
    var random: SeededRandom
    var now = 1_000.0
    var sampleRate: Double
    var frames: Int
    /// 一塊的左右平方和：(歌, 起點位置)
    var sums: (String, Double) -> (Float, Float)
    var durations = [String: Double]()
    var reportDelay = 0.01...0.15

    /// Music 正在出聲的歌與位置
    private(set) var track: String?
    private(set) var position = 0.0
    var isAudible = true
    var isStalled = false
    var repeatsOne = false

    /// 電平從哪裡來。橋接每 50 毫秒多一點送一塊，裡面是所有 App 的聲音，沒有聲音時也照送
    /// meter：tap 和橋接都可能在，經過 App 真正的 LiveLevelMeter 取捨
    enum Source { case tap, bridge, none, meter }
    var source = Source.tap
    /// meter 專用。tap 要聽到過聲音才會記；沒有權限時一直是 0
    var hasTap = true { didSet { tapHasSound = false } }
    var tapIsAllowed = true
    var bridgeMeasures = true { didSet { dropMix() } }
    /// 橋接的塊經過管線才到
    var bridgeDelay: () -> Double = { 0 }
    var collectInterval = 0.1
    private var tapHasSound = false
    private var bridgeArrival = 0.0
    private var lastBlock: UInt64 = 0
    /// 記錄器收到的每一塊
    var onBlocks: (([LiveLevelBlock]) -> Void)?
    /// 別的 App 每一步的平方和，只有橋接聽得到
    var noise: Float = 0
    private var mix: (left: Float, right: Float, frames: Int) = (0, 0, 0)
    private var nextMix = 0.0
    /// App 認為正在播，才會輪詢位置
    var polls = false
    private var blocks = [LiveLevelBlock]()
    private var actions = [(time: Double, order: Int, run: () -> Void)]()
    private var order = 0
    private var nextReport = 0.0
    private var nextTick = 0.0
    private var lastDelivery = 0.0
    private var wasLate = false
    var lateChance = 0.0
    var checksLimits: (() -> Void)?
    var setPercent: (Int) -> Void = { _ in }

    init(seed: UInt64 = 1, sampleRate: Double = 44_100, frames: Int = 1_024,
         sums: @escaping (String, Double) -> (Float, Float)) {
        random = SeededRandom(seed: seed)
        self.sampleRate = sampleRate
        self.frames = frames
        self.sums = sums
        nextReport = now + 0.5
    }

    func chance(_ range: ClosedRange<Double>) -> Double { Double.random(in: range, using: &random) }

    func after(_ delay: Double, _ run: @escaping () -> Void) {
        order += 1
        actions.append((now + delay, order, run))
    }

    /// Music 換到這首（nil 是停下），通知晚一點到
    func load(_ key: String?, at position: Double = 0, eventDelay: Double = 0.05) {
        track = key
        self.position = position
        after(eventDelay) { [self] in recorder.report(position: nil, trackID: key, at: now) }
    }

    func begin(_ key: String?, saved: StreamLoudness? = nil) {
        recorder.begin(key.map { .init(key: $0, trackID: $0, duration: durations[$0]!, saved: saved) }, at: now)
    }

    /// App 換歌：記錄器立刻知道，Music 載入完才換
    func play(_ key: String, saved: StreamLoudness? = nil, loadTime: Double = 0.3, at position: Double = 0) {
        begin(key, saved: saved)
        polls = true
        after(loadTime) { [self] in load(key, at: position) }
    }

    func seek(to target: Double, applyAfter: Double = 0.1) {
        recorder.seeked()
        after(applyAfter) { [self] in position = target }
    }

    func pause(stopAfter: Double = 0.1) {
        polls = false
        recorder.pause(at: now)
        after(stopAfter) { [self] in isAudible = false }
    }

    func resume(startAfter: Double = 0.1) {
        polls = true
        recorder.resume(at: now)
        after(startAfter) { [self] in isAudible = true }
    }

    /// 輔助程序重新開始量、換取樣率時，量到一半的不算（StreamBridge 的 measure() 與 ring.reset()）
    func dropMix() {
        mix = (0, 0, 0)
        nextMix = now + 0.05
    }

    private func report() {
        guard let track else { return }
        var delay = chance(reportDelay)
        if lateChance > 0, !wasLate, chance(0...1) < lateChance {
            delay = 1.5
            wasLate = true
        }
        else { wasLate = false }
        // Music 的指令是排隊的，回覆不會超車
        let delivery = max(now + delay, lastDelivery + 0.001)
        lastDelivery = delivery
        let position = position
        after(delivery - now) { [self] in recorder.report(position: position, trackID: track, at: now) }
    }

    func run(_ seconds: Double) {
        let end = now + seconds
        while now < end {
            let step = Double(frames) / sampleRate
            let time = UInt64((now + step) * 1e9)
            var sound: (Float, Float)?
            if let track, isAudible, !isStalled {
                sound = sums(track, position)
                position += step
                if let duration = durations[track], position >= duration, repeatsOne { position -= duration }
            }
            if source == .tap, let (left, right) = sound {
                blocks.append(LiveLevelBlock(time: time, left: left, right: right, frames: frames, sampleRate: sampleRate))
            }
            if source == .meter, hasTap, let (left, right) = sound {
                if tapIsAllowed, left + right > 0 { tapHasSound = true }
                if tapHasSound { LiveLevelMeter.recordFromTap(left: left, right: right, frames: frames, sampleRate: sampleRate, time: time) }
            }
            if source == .bridge || source == .meter && bridgeMeasures {
                mix = (mix.left + (sound?.0 ?? 0) + noise, mix.right + (sound?.1 ?? 0) + noise, mix.frames + frames)
                if now + step >= nextMix, source == .meter {
                    let mix = mix, rate = sampleRate
                    bridgeArrival = max(bridgeArrival, now + step + bridgeDelay())
                    after(bridgeArrival - now) {
                        LiveLevelMeter.recordFromBridge(left: mix.left, right: mix.right, frames: mix.frames, sampleRate: rate, time: time)
                    }
                    self.mix = (0, 0, 0)
                    nextMix = now + step + chance(0.05...0.06)
                }
                else if now + step >= nextMix {
                    blocks.append(LiveLevelBlock(time: time, left: mix.left, right: mix.right, frames: mix.frames, sampleRate: sampleRate, isMixed: true))
                    mix = (0, 0, 0)
                    nextMix = now + step + chance(0.05...0.06)
                }
            }
            now += step
            while let index = actions.indices.filter({ actions[$0].time <= now })
                    .min(by: { (actions[$0].time, actions[$0].order) < (actions[$1].time, actions[$1].order) }) {
                let action = actions.remove(at: index)
                // 事件發生前已經進來的塊要先送到
                flush()
                action.run()
            }
            if now >= nextReport {
                nextReport += 1
                if polls { report() }
            }
            if now >= nextTick {
                nextTick = now + collectInterval
                flush()
                checksLimits?()
            }
        }
        flush()
    }

    private func flush() {
        if source == .meter {
            // 和 StreamLoudnessWorker.pull 一樣
            blocks = LiveLevelMeter.accumulator.blocks(after: lastBlock)
            if let last = blocks.last { lastBlock = last.time }
            onBlocks?(blocks)
        }
        recorder.add(blocks, now: now)
        blocks.removeAll(keepingCapacity: true)
    }
}

/// 固定電平的一塊（左右相同）
private func block(_ db: Double, frames: Int) -> (Float, Float) {
    let sum = Float(pow(10, db / 10) * Double(frames))
    return (sum, sum)
}

private func storedDB(_ level: UInt8) -> Double { Double(level) / 255 * 90 - 90 }

/// 每一秒大 0.6 dB，存下來的電平就看得出是哪個位置
private func ramp(_ position: Double) -> Double { -60 + 0.6 * position }

// 測試在主執行緒寫、背景佇列同時讀，要上鎖
private final class Feed: @unchecked Sendable {
    private let lock = NSLock()
    private var time: UInt64 = 1_000_000_000_000
    private var blocks = [LiveLevelBlock]()
    var now: UInt64 {
        get { lock.withLock { time } }
        set { lock.withLock { time = newValue } }
    }
    func append(_ block: LiveLevelBlock) {
        lock.withLock {
            blocks.append(block)
            blocks.sort { $0.time < $1.time }
        }
    }
    func blocks(after: UInt64) -> [LiveLevelBlock] { lock.withLock { blocks.filter { $0.time > after } } }
}
final class StreamLoudnessTests: XCTestCase {
    private let window = LoudnessProfile.windowSeconds

    private func rampSimulator(seed: UInt64 = 1, duration: Double = 90) -> Simulator {
        let sim = Simulator(seed: seed) { _, position in block(ramp(position), frames: 1_024) }
        sim.durations = ["a": duration, "b": duration]
        sim.recorder.setVolume(100, at: 0)
        return sim
    }

    /// 聽過的視窗都在正確的位置
    private func assertRamp(_ loudness: StreamLoudness, tolerance: Double = 0.6, file: StaticString = #filePath, line: UInt = #line) {
        var worst = 0.0
        for (index, level) in loudness.levels.enumerated() where level != 0 {
            let found = (storedDB(level) + 60) / 0.6
            worst = max(worst, abs(found - (Double(index) + 0.5) * window))
        }
        XCTAssertLessThanOrEqual(worst, tolerance, "位置錯得太遠", file: file, line: line)
    }

    private func longestHole(_ loudness: StreamLoudness, from: Double, to: Double) -> Double {
        var longest = 0, run = 0
        for index in Int(from / window)..<min(loudness.levels.count, Int(to / window)) {
            run = loudness.levels[index] == 0 ? run + 1 : 0
            longest = max(longest, run)
        }
        return Double(longest) * window
    }

    private func heard(_ loudness: StreamLoudness, from: Double, to: Double) -> Int {
        loudness.levels[Int(from / window)..<Int(to / window)].filter { $0 != 0 }.count
    }

    // MARK: Envelope

    func testEnvelopeMatchesTheFileAnalysisAt44kSmallBlocks() throws {
        try assertEnvelopeMatchesTheFile(rate: 44_100, frames: 512, lateness: 0.15)
    }

    func testEnvelopeMatchesTheFileAnalysisAt44kLargeBlocks() throws {
        try assertEnvelopeMatchesTheFile(rate: 44_100, frames: 4_096, lateness: 0.15)
    }

    func testEnvelopeMatchesTheFileAnalysisAt192k() throws {
        try assertEnvelopeMatchesTheFile(rate: 192_000, frames: 512, lateness: 0.15)
    }

    func testEnvelopeMatchesTheFileAnalysisWithLateReports() throws {
        try assertEnvelopeMatchesTheFile(rate: 44_100, frames: 1_024, lateness: 0.5)
    }

    /// 同一段聲音，讀檔分析和邊聽邊記畫出來的波形要一樣
    private func assertEnvelopeMatchesTheFile(rate: Double, frames: Int, lateness: Double) throws {
        // 長條要夠寬，開頭 0.4 秒的保留加上一大塊（4096）之後，第一根仍聽得到三成
        let duration = 90.0
        // 主歌、副歌、安靜的橋段。整段一起算，逐個樣本呼叫 sin 在 Debug 組建很慢
        let count = Int(duration * rate)
        var samples = [Float](repeating: 0, count: count)
        var start = 0
        for (end, amplitude) in [(22.0, 0.12), (44, 0.5), (56, 0.03), (78, 0.45), (90, 0.1)] {
            let length = Int(end * rate) - start
            func phase(_ speed: Double) -> [Double] {
                vForce.sin(vDSP.ramp(withInitialValue: Double(start) / rate * speed, increment: speed / rate, count: length))
            }
            let swell = vDSP.add(multiplication: (phase(2.1), 0.3 * amplitude), amplitude)
            vDSP.convertElements(of: vDSP.multiply(swell, phase(2 * .pi * 997)), to: &samples[start..<start + length])
            start += length
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = buffer.frameCapacity
        let right = vDSP.multiply(0.7, samples)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: count) }
        right.withUnsafeBufferPointer { buffer.floatChannelData![1].update(from: $0.baseAddress!, count: count) }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        let analyzed = try XCTUnwrap(LoudnessAnalyzer.analyze(url: url)).envelope(bars: 100)

        let sim = Simulator(seed: UInt64(frames), sampleRate: rate, frames: frames) { _, position in
            let first = Int((position * rate).rounded())
            guard first < count else { return (0, 0) }
            let sum = vDSP.sumOfSquares(samples[first..<min(count, first + frames)])
            return (sum, sum * 0.49)
        }
        sim.durations = ["a": duration]
        sim.reportDelay = (lateness > 0.15 ? 0 : 0.01)...lateness
        sim.recorder.setVolume(100, at: 0)
        sim.play("a", loadTime: 0)
        sim.run(duration)
        sim.load(nil)
        sim.run(0.3)
        sim.recorder.endSong(at: sim.now)
        let loudness = try XCTUnwrap(sim.recorder.loudness)
        let envelope = loudness.envelope(bars: 100)

        XCTAssertFalse(envelope.contains(LoudnessProfile.unknownBar))
        let differences = zip(envelope, analyzed).map { abs($0 - $1) }
        XCTAssertLessThanOrEqual(differences.max()!, 0.1)
        XCTAssertLessThanOrEqual(differences.reduce(0, +) / 100, 0.03)
    }

    /// 抽出共用公式前後，檔案的波形一個位元都不能變
    func testFileEnvelopeIsUnchanged() {
        var random = SeededRandom(seed: 7)
        for count in [1, 37, 400, 4_001] {
            let planes = (0..<4).map { _ in (0..<count).map { _ in UInt8.random(in: 0...255, using: &random) / (Bool.random(using: &random) ? 1 : 3) } }
            let profile = LoudnessProfile(rmsLeft: planes[0], rmsRight: planes[1], peakLeft: planes[2], peakRight: planes[3])
            for bars in [1, 10, 100, 333] {
                var levels = [Float](repeating: -90, count: bars)
                for bar in 0..<bars {
                    let start = bar * count / bars
                    let end = min(count, max(start + 1, (bar + 1) * count / bars))
                    var energy: Float = 0
                    for window in start..<end {
                        let level = profile.combinedRMS(window: window)
                        energy += level * level
                    }
                    let mean = energy / Float(end - start)
                    levels[bar] = mean > 0 ? max(-90, 10 * log10f(mean)) : -90
                }
                let top = levels.max() ?? 0
                let audible = levels.filter { $0 > -90 }.sorted()
                let quiet = audible.isEmpty ? top : audible[audible.count / 10]
                let range = min(30, max(8, top - quiet + 3))
                let old = levels.map { max(0.04, min(1, 1 - (top - $0) / range)) }
                XCTAssertEqual(profile.envelope(bars: bars), old)
            }
        }
    }

    func testLittleHeardDoesNotFillTheHeight() {
        var five = StreamLoudness(key: "k", duration: 200)
        five.volume = 100
        for index in 0..<100 { five.store(window: index, db: -30 + Float(index % 7)) }
        var ten = five
        for index in 100..<200 { ten.store(window: index, db: -14) }

        let first = five.envelope(bars: 100), second = ten.envelope(bars: 100)
        XCTAssertEqual(first[50], LoudnessProfile.unknownBar)
        XCTAssertLessThan(first[0..<2].max()!, 0.9)
        XCTAssertFalse(first[0..<2].contains(LoudnessProfile.unknownBar))
        for bar in 0..<2 { XCTAssertEqual(first[bar], second[bar], accuracy: 0.25) }
    }

    // MARK: Timeline

    /// 回報晚 0 到 0.5 秒：位置要靠近真正的位置，而不是差在晚到的中間值
    func testLateReportsBarelyShiftAnything() throws {
        // 鋸齒每 5 秒爬 20 dB，一階約 0.09 秒
        func code(_ position: Double) -> Double { -30 + position.truncatingRemainder(dividingBy: 5) * 4 }
        let half = 512 / 44_100.0
        for seed in 1...20 {
            let sim = Simulator(seed: UInt64(seed)) { _, position in block(code(position + half), frames: 1_024) }
            sim.durations = ["a": 90]
            sim.reportDelay = 0...0.5
            sim.recorder.setVolume(100, at: 0)
            sim.play("a")
            sim.run(60)
            let loudness = try XCTUnwrap(sim.recorder.loudness)
            var errors = [Double]()
            for (index, level) in loudness.levels.enumerated() where level != 0 {
                let expected = ((Double(index) + 0.5) * window).truncatingRemainder(dividingBy: 5)
                guard expected > 0.6, expected < 4.4 else { continue }
                errors.append(abs((storedDB(level) + 30) / 4 - expected))
            }
            errors.sort()
            XCTAssertGreaterThan(errors.count, 600, "\(seed)")
            XCTAssertLessThanOrEqual(errors[errors.count / 2], 0.15, "\(seed)")
            XCTAssertLessThanOrEqual(errors.last!, 0.5, "\(seed)")
        }
    }

    func testSeekingLeavesTheSkippedPartEmpty() throws {
        let sim = rampSimulator()
        sim.play("a")
        sim.run(20)
        sim.seek(to: 60)
        sim.run(10)
        var loudness = try XCTUnwrap(sim.recorder.loudness)
        XCTAssertEqual(heard(loudness, from: 20.6, to: 59.4), 0)
        XCTAssertGreaterThan(heard(loudness, from: 62, to: 68), 100)
        assertRamp(loudness)

        sim.seek(to: 30)
        sim.run(10)
        loudness = try XCTUnwrap(sim.recorder.loudness)
        XCTAssertEqual(heard(loudness, from: 20.6, to: 29.4), 0)
        XCTAssertGreaterThan(heard(loudness, from: 32, to: 38), 100)
        XCTAssertEqual(heard(loudness, from: 41, to: 59.4), 0)
        assertRamp(loudness)
    }

    func testOneLateReportCostsNothing() throws {
        let sim = rampSimulator()
        sim.play("a")
        sim.run(10)
        sim.reportDelay = 1.5...1.5
        sim.run(1)
        sim.reportDelay = 0.01...0.15
        sim.run(10)
        let loudness = try XCTUnwrap(sim.recorder.loudness)
        XCTAssertLessThanOrEqual(longestHole(loudness, from: 1, to: 19), 1)
        assertRamp(loudness)
    }

    func testAStallMisplacesNothing() throws {
        let sim = rampSimulator()
        sim.play("a")
        sim.run(10)
        sim.isStalled = true
        sim.run(2.5)
        sim.isStalled = false
        sim.run(10)
        let loudness = try XCTUnwrap(sim.recorder.loudness)
        XCTAssertGreaterThan(heard(loudness, from: 12, to: 18), 100)
        assertRamp(loudness)
    }

    func testPauseAndResume() throws {
        for stopAfter in [0.1, 2.0] {
            let sim = rampSimulator()
            sim.play("a")
            sim.run(10.4)
            sim.pause(stopAfter: stopAfter)
            sim.run(6)
            sim.resume()
            sim.run(8)
            let loudness = try XCTUnwrap(sim.recorder.loudness)
            let paused = 10.1 + stopAfter
            XCTAssertLessThanOrEqual(longestHole(loudness, from: 1, to: paused + 5), 0.5, "\(stopAfter)")
            assertRamp(loudness)
        }
    }

    // MARK: Bridge levels

    /// 沒有錄音權限的 Hog 模式：前 5 秒什麼都收不到，之後才有橋接量的。前 5 秒是沒聽過，不是安靜
    func testBridgeLevelsLandInTheRightPlace() throws {
        for (rate, frames) in [(44_100.0, 512), (96_000, 512), (192_000, 1_024)] {
            let sim = Simulator(seed: UInt64(rate), sampleRate: rate, frames: frames) { _, position in block(ramp(position), frames: frames) }
            sim.durations = ["a": 60]
            sim.recorder.setVolume(100, at: 0)
            sim.source = .none
            sim.play("a", loadTime: 0)
            sim.run(5)
            sim.source = .bridge
            sim.run(54.6)
            sim.recorder.endSong(at: sim.now)
            let first = try XCTUnwrap(sim.recorder.loudness)
            XCTAssertEqual(heard(first, from: 0, to: 4.9), 0)
            XCTAssertLessThanOrEqual(longestHole(first, from: 5.1, to: 59), 0.1, "\(rate)")
            XCTAssertFalse(first.isComplete)
            XCTAssertEqual(first.envelope(bars: 60)[2], LoudnessProfile.unknownBar, "沒聽過的要畫成細線")
            assertRamp(first)

            // 下一次從頭就有，補滿開頭，聽過的不改
            sim.play("a", saved: first, loadTime: 0)
            sim.run(20)
            let second = try XCTUnwrap(sim.recorder.loudness)
            XCTAssertTrue(second.isComplete)
            for index in first.levels.indices where first.levels[index] != 0 { XCTAssertEqual(first.levels[index], second.levels[index]) }
            assertRamp(second)
        }
    }

    /// 橋接和 tap 交接時兩邊會重疊，同一段聲音只算一次
    func testSwitchingTheSourceCountsNothingTwice() throws {
        let recorder = StreamLoudnessRecorder()
        recorder.setVolume(100, at: 0)
        recorder.begin(.init(key: "a", trackID: "a", duration: 60, saved: nil), at: 100)
        for second in 1...4 { recorder.report(position: Double(second), trackID: "a", at: 100 + Double(second)) }
        func add(until end: Double, power: Float, isMixed: Bool) {
            recorder.add([LiveLevelBlock(time: UInt64(end * 1e9), left: power * 2_400, right: power * 2_400, frames: 2_400,
                                         sampleRate: 48_000, isMixed: isMixed)], now: end)
        }
        for index in 1...10 { add(until: 104 + Double(index) * 0.05, power: 0.1, isMixed: true) }
        // 這一塊幾乎都是上面算過的，只有最後 1 毫秒是新的
        add(until: 104.501, power: 0.0001, isMixed: false)
        // 完全算過的
        add(until: 104.45, power: 0.0001, isMixed: true)
        recorder.report(position: 5, trackID: "a", at: 105)
        recorder.report(position: 6, trackID: "a", at: 106)
        let loudness = try XCTUnwrap(recorder.loudness)
        XCTAssertEqual(loudness.levels[80], 0, "橋接的第一塊不知道前面有沒有聲音，不算")
        for index in 81..<90 { XCTAssertEqual(storedDB(loudness.levels[index]), -10, accuracy: 0.4, "\(index)") }
        XCTAssertEqual(loudness.levels[90], 0, "1 毫秒不夠算一個視窗")
    }

    func testSwitchingTheSourceKeepsThePlace() throws {
        let sim = rampSimulator()
        sim.play("a", loadTime: 0)
        for source in [Simulator.Source.bridge, .tap, .bridge, .tap] {
            sim.source = source
            sim.run(8.37)
        }
        let loudness = try XCTUnwrap(sim.recorder.loudness)
        XCTAssertLessThanOrEqual(longestHole(loudness, from: 0.5, to: 32), 0.1)
        assertRamp(loudness)
    }

    /// 一塊 50 毫秒的橋接電平，斷掉和接上的地方有一半是靜音，不能記成小聲的段落
    func testAStallLeavesNoQuietEdges() throws {
        for seed in 1...20 {
            let sim = Simulator(seed: UInt64(seed), frames: 256) { _, _ in block(-10, frames: 256) }
            sim.durations = ["a": 60]
            sim.recorder.setVolume(100, at: 0)
            sim.source = .bridge
            sim.play("a", loadTime: 0)
            sim.run(10)
            sim.isStalled = true
            sim.run(sim.chance(0.2...2))
            sim.isStalled = false
            sim.run(10)
            let loudness = try XCTUnwrap(sim.recorder.loudness)
            XCTAssertGreaterThan(loudness.heardCount, 300)
            for (index, level) in loudness.levels.enumerated() where level != 0 {
                XCTAssertEqual(storedDB(level), -10, accuracy: 0.4, "\(seed) \(index)")
            }
        }
    }

    /// 橋接聽得到別的 App：暫停時瀏覽器在播影片，不能記成這首歌的後半段
    func testAnotherAppDuringAPauseIsNotWritten() throws {
        for pausedFor in [3.0, 9, 95] {
            for resumes in [true, false] {
                let sim = rampSimulator()
                sim.source = .bridge
                sim.play("a", loadTime: 0)
                sim.run(20.4)
                sim.pause()
                sim.noise = 1_024
                sim.run(pausedFor)
                if resumes {
                    sim.resume()
                    sim.noise = 0
                    sim.run(10)
                }
                else { sim.recorder.endSong(at: sim.now) }
                let loudness = try XCTUnwrap(sim.recorder.loudness)
                XCTAssertGreaterThan(heard(loudness, from: 1, to: 20), 370)
                XCTAssertEqual(heard(loudness, from: 31, to: 90), 0)
                XCTAssertEqual(heard(loudness, from: 21, to: 31) > 100, resumes)
                assertRamp(loudness)
            }
        }
    }

    func testSongChange() throws {
        // 無縫接續：結尾前 0.45 秒排下一首
        var sim = rampSimulator(duration: 30)
        sim.play("a", loadTime: 0)
        sim.run(29.55)
        sim.recorder.endSong(at: sim.now)
        var loudness = try XCTUnwrap(sim.recorder.loudness)
        XCTAssertLessThanOrEqual(longestHole(loudness, from: 0.5, to: 29), 0.1)
        XCTAssertGreaterThan(heard(loudness, from: 28, to: 29), 15)
        assertRamp(loudness)

        // 中途跳歌，新歌開始後舊歌還響了 1.5 秒
        sim = rampSimulator()
        sim.play("a")
        sim.run(20)
        sim.play("b", loadTime: 1.5)
        sim.run(1.4)
        XCTAssertEqual(sim.recorder.loudness?.heardCount, 0)
        sim.run(8)
        loudness = try XCTUnwrap(sim.recorder.loudness)
        XCTAssertGreaterThan(loudness.heardCount, 100)
        XCTAssertEqual(heard(loudness, from: 10, to: 30), 0)
        assertRamp(loudness)
    }

    func testReplayDoesNotRewrite() throws {
        let sim = rampSimulator(duration: 30)
        sim.play("a", loadTime: 0)
        sim.run(30)
        sim.load(nil)
        sim.run(0.3)
        sim.recorder.endSong(at: sim.now)
        let first = try XCTUnwrap(sim.recorder.loudness)
        XCTAssertTrue(first.isComplete)

        let louder = Simulator { _, position in block(ramp(position) + 3, frames: 1_024) }
        louder.durations = sim.durations
        louder.recorder.setVolume(100, at: 0)
        louder.play("a", saved: first)
        XCTAssertFalse(louder.recorder.wantsBlocks)
        louder.run(10)
        XCTAssertEqual(louder.recorder.loudness?.levels, first.levels)
    }

    func testRepeatOne() throws {
        let sim = rampSimulator(duration: 30)
        sim.repeatsOne = true
        sim.play("a", loadTime: 0)
        sim.run(38)
        let loudness = try XCTUnwrap(sim.recorder.loudness)
        XCTAssertTrue(loudness.isComplete)
        XCTAssertFalse(sim.recorder.wantsBlocks)
        assertRamp(loudness)
    }

    // MARK: Volume

    private func wobble(_ position: Double) -> Double { -20 + sin(position * 2 * .pi / 0.4) + 2 * sin(position / 7) }

    private func volumeSimulator(volume: Int) -> Simulator {
        var percent = volume
        let sim = Simulator { [unowned self] _, position in
            block(wobble(position) + 40 * log10(Double(max(1, percent)) / 100), frames: 1_024)
        }
        // 讓音量在模擬途中可以改
        sim.setPercent = { percent = $0 }
        sim.durations = ["a": 90]
        sim.recorder.setVolume(volume, at: 0)
        return sim
    }

    private func assertTruth(_ loudness: StreamLoudness, file: StaticString = #filePath, line: UInt = #line) {
        var worst = 0.0
        for (index, level) in loudness.levels.enumerated() where level != 0 {
            let slow = -20 + 2 * sin((Double(index) + 0.5) * window / 7)
            worst = max(worst, abs(storedDB(level) - slow))
        }
        XCTAssertLessThanOrEqual(worst, 2, file: file, line: line)
    }

    func testVolumeChangeDuringASong() throws {
        let sim = volumeSimulator(volume: 100)
        sim.play("a")
        sim.run(20)
        sim.setPercent(50)
        sim.recorder.setVolume(50, at: sim.now)
        sim.run(20)
        let loudness = try XCTUnwrap(sim.recorder.loudness)
        XCTAssertEqual(loudness.volume, 100)
        XCTAssertGreaterThan(heard(loudness, from: 25, to: 35), 180)
        assertTruth(loudness)
    }

    func testContinuingASavedSongAtAnotherVolume() throws {
        let first = volumeSimulator(volume: 100)
        first.play("a")
        first.run(30)
        first.recorder.endSong(at: first.now)
        let saved = try XCTUnwrap(first.recorder.loudness)

        for start in [0.0, 50.0] {
            let sim = volumeSimulator(volume: 40)
            sim.play("a", saved: saved, at: start)
            sim.run(40)
            let loudness = try XCTUnwrap(sim.recorder.loudness)
            XCTAssertGreaterThan(loudness.heardCount, saved.heardCount + 100, "\(start)")
            XCTAssertEqual(loudness.volume, 100)
            assertTruth(loudness)
        }
    }

    func testZeroVolumeAndSilenceRecordNothing() throws {
        let muted = volumeSimulator(volume: 0)
        muted.play("a")
        muted.run(10)
        XCTAssertFalse(muted.recorder.wantsBlocks)
        XCTAssertEqual(muted.recorder.loudness?.heardCount, 0)

        let silent = Simulator { _, _ in (0, 0) }
        silent.durations = ["a": 60]
        silent.play("a")
        silent.run(20)
        silent.recorder.endSong(at: silent.now)
        let loudness = try XCTUnwrap(silent.recorder.loudness)
        XCTAssertEqual(loudness.heardCount, 0)
        XCTAssertEqual(loudness.envelope(bars: 10), [Float](repeating: LoudnessProfile.unknownBar, count: 10))
    }

    // MARK: File and keys

    func testFileRoundTripAndCorruptFiles() throws {
        var loudness = StreamLoudness(key: "k", duration: 100)
        loudness.volume = 70
        for index in stride(from: 0, to: 2_000, by: 3) { loudness.store(window: index, db: -20) }
        let data = loudness.serialized
        let loaded = try XCTUnwrap(StreamLoudness(serialized: data, key: "k", duration: 100))
        XCTAssertEqual(loaded.levels, loudness.levels)
        XCTAssertEqual(loaded.volume, 70)
        XCTAssertEqual(loaded.heardCount, loudness.heardCount)
        XCTAssertEqual(loaded.isComplete, loudness.isComplete)

        func load(_ data: Data, duration: Double = 100) -> StreamLoudness? { StreamLoudness(serialized: data, key: "k", duration: duration) }
        func damaged(_ index: Int, _ value: UInt8) -> Data {
            var copy = data
            copy[index] = value
            return copy
        }
        XCTAssertNil(load(damaged(0, 0)))
        XCTAssertNil(load(data.dropLast()))
        XCTAssertNil(load(Data(data.prefix(5))))
        XCTAssertNil(load(damaged(40, data[40] ^ 1)))
        XCTAssertNil(load(damaged(5, data[5] ^ 1)))
        XCTAssertNil(load(damaged(4, 101)))
        XCTAssertEqual(load(data, duration: 100.5)?.levels.count, 2_010)
        XCTAssertEqual(load(data, duration: 99.5)?.levels.count, 1_990)
        XCTAssertNil(load(data, duration: 103))
    }

    func testKeysAndUnknownDuration() {
        XCTAssertNil(streamItem("Song", trackID: "X", seconds: 0).streamLoudnessKey)
        XCTAssertNil(StreamLoudness.key(title: "Song", artist: "A", album: "B", duration: .infinity, trackID: "X"))
        XCTAssertNil(localItem("Song").streamLoudnessKey)
        XCTAssertEqual(streamItem("Song", trackID: "X").streamLoudnessKey, streamItem("Song", trackID: "Y").streamLoudnessKey)

        func autoplay(_ id: String, title: String) -> QueueItem {
            QueueItem(autoplay: MusicCurrentTrack(trackID: id, title: title, artist: "", album: "", duration: 100,
                                                  position: 0, isPlaying: true))
        }
        XCTAssertNotEqual(autoplay("X", title: "").streamLoudnessKey, autoplay("Y", title: "").streamLoudnessKey)
        XCTAssertEqual(autoplay("X", title: "Song").streamLoudnessKey, autoplay("Y", title: "Song").streamLoudnessKey)

        let recorder = StreamLoudnessRecorder()
        recorder.add([LiveLevelBlock(time: 1_000_000_000, left: 1, right: 1, frames: 512, sampleRate: 44_100)], now: 1)
        XCTAssertNil(recorder.loudness)
        XCTAssertFalse(recorder.wantsBlocks)
    }

    func testWaveformFile() {
        let file = makeTrack(title: "Song", seconds: 200)
        func item(_ route: PlaybackRoute, listed: Double) -> QueueItem {
            QueueItem(id: "1", title: "Song", artist: "A", album: "B", duration: listed, route: route, local: file, stream: nil)
        }
        XCTAssertEqual(item(.local, listed: 0).waveformFile, file)
        XCTAssertEqual(item(.appleMusic, listed: 201.5).waveformFile, file)
        XCTAssertNil(item(.appleMusic, listed: 195).waveformFile)
        XCTAssertNil(item(.appleMusic, listed: 0).waveformFile)
    }

    func testAccumulatorHandsOutEachBlockInOrder() {
        let accumulator = LiveLevelAccumulator()
        for index in 1...300 { accumulator.record(left: Float(index), right: 0, frames: 512) }
        let blocks = accumulator.blocks(after: 0)
        XCTAssertEqual(blocks.map(\.left), (45...300).map(Float.init))
        XCTAssertEqual(blocks.map(\.time), blocks.map(\.time).sorted())
        XCTAssertTrue(accumulator.blocks(after: blocks.last!.time).isEmpty)
        usleep(1_000)
        accumulator.record(left: 301, right: 0, frames: 512)
        XCTAssertEqual(accumulator.blocks(after: blocks.last!.time).map(\.left), [301])
    }

    // MARK: Store

    @MainActor
    func testStorePublishesSavesAndLoads() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = Feed()
        func makeStore() -> StreamLoudnessStore {
            StreamLoudnessStore(folder: folder, now: { feed.now }, blocks: { feed.blocks(after: $0) })
        }
        let stream = FakeStream()
        let player = PlaybackCoordinator(local: FakeLocal(), stream: stream, deviceUID: { "DAC" })
        let store = makeStore()
        player.onStreamReport = { position, trackID in MainActor.assumeIsolated { store.report(position: position, trackID: trackID) } }
        let first = streamItem("One", trackID: "ONE", seconds: 60), second = streamItem("Two", trackID: "TWO", seconds: 60)
        func spin() {
            store.flush()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        player.play(items: [first, second], startIndex: 0)
        stream.finishPlay()
        store.refresh(player: player, showsWaveform: true)
        spin()
        XCTAssertNil(store.loudness(for: first))
        store.collect()
        let start = feed.now
        for second in 1...6 {
            for index in 0..<20 {
                let time = start + UInt64((Double(second - 1) + Double(index + 1) * 0.05) * 1e9)
                feed.append(LiveLevelBlock(time: time, left: 20, right: 20, frames: 2_205, sampleRate: 44_100))
            }
            feed.now = start + UInt64(second) * 1_000_000_000
            stream.onProgress?(Double(second), "ONE")
            spin()
        }
        XCTAssertGreaterThan(store.current?.heardCount ?? 0, 60)
        XCTAssertEqual(store.loudness(for: first), store.current)

        let file = folder.appendingPathComponent(try XCTUnwrap(first.streamLoudnessKey) + ".sld")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        try FileManager.default.removeItem(at: file)
        stream.onProgress?(6, "ONE")
        feed.now += 1_000_000_000
        for index in 0..<20 {
            feed.append(LiveLevelBlock(time: feed.now - UInt64(index) * 50_000_000, left: 20, right: 20, frames: 2_205, sampleRate: 44_100))
        }
        stream.onProgress?(7, "ONE")
        store.flush()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "flush 要寫入")

        try FileManager.default.removeItem(at: file)
        feed.now += 1_000_000_000
        feed.append(LiveLevelBlock(time: feed.now - 500_000_000, left: 20, right: 20, frames: 2_205, sampleRate: 44_100))
        stream.onProgress?(8, "ONE")
        spin()
        player.next()
        store.refresh(player: player, showsWaveform: true)
        spin()
        XCTAssertNil(store.current)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "換歌時要寫入")

        let reopened = makeStore()
        player.previous()
        XCTAssertEqual(player.currentItem, first)
        reopened.refresh(player: player, showsWaveform: true)
        reopened.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertGreaterThan(reopened.loudness(for: first)?.heardCount ?? 0, 60)
    }

    /// 沒有系統音訊錄音權限時 tap 拿到的是全零，不能寫出任何東西
    @MainActor
    func testASilentSessionWritesNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = Feed()
        let store = StreamLoudnessStore(folder: folder, now: { feed.now }, blocks: { feed.blocks(after: $0) })
        let stream = FakeStream()
        let player = PlaybackCoordinator(local: FakeLocal(), stream: stream, deviceUID: { "DAC" })
        player.onStreamReport = { position, trackID in MainActor.assumeIsolated { store.report(position: position, trackID: trackID) } }
        let first = streamItem("One", trackID: "ONE", seconds: 60), second = streamItem("Two", trackID: "TWO", seconds: 60)
        player.play(items: [first, second], startIndex: 0)
        stream.finishPlay()
        store.refresh(player: player, showsWaveform: true)
        store.flush()
        store.collect()
        for second in 1...40 {
            for index in 0..<20 {
                let time = feed.now + UInt64(index + 1) * 50_000_000
                feed.append(LiveLevelBlock(time: time, left: 0, right: 0, frames: 2_205, sampleRate: 44_100))
            }
            feed.now += 1_000_000_000
            stream.onProgress?(Double(second), "ONE")
            store.flush()
        }
        player.next()
        store.refresh(player: player, showsWaveform: true)
        store.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNil(store.loudness(for: first))
        XCTAssertNil(store.loudness(for: second))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    /// 有長度相符的本地檔案就畫檔案的波形，不必記；長度差太多的是別的版本，照樣邊聽邊記
    @MainActor
    func testTheStoreRecordsOnlyWithoutAUsableFile() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (fileSeconds, records) in [(60.0, false), (65.0, true)] {
            let feed = Feed()
            let store = StreamLoudnessStore(folder: folder, now: { feed.now }, blocks: { feed.blocks(after: $0) })
            let stream = FakeStream()
            let player = PlaybackCoordinator(local: FakeLocal(), stream: stream, deviceUID: { "DAC" })
            player.onStreamReport = { position, trackID in MainActor.assumeIsolated { store.report(position: position, trackID: trackID) } }
            let file = makeTrack(title: "Matched", seconds: fileSeconds)
            let item = QueueItem(id: "1", title: "Matched", artist: "A", album: "B", duration: 60, route: .appleMusic,
                                 local: file, stream: StreamReference(playlistID: "AA", trackID: "ONE"))
            player.play(items: [item], startIndex: 0)
            stream.finishPlay()
            store.refresh(player: player, showsWaveform: true)
            store.flush()
            store.collect()
            let start = feed.now
            for second in 1...6 {
                for index in 0..<20 {
                    let time = start + UInt64((Double(second - 1) + Double(index + 1) * 0.05) * 1e9)
                    feed.append(LiveLevelBlock(time: time, left: 20, right: 20, frames: 2_205, sampleRate: 44_100))
                }
                feed.now = start + UInt64(second) * 1_000_000_000
                stream.onProgress?(Double(second), "ONE")
                store.flush()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            XCTAssertEqual(item.waveformFile == nil, records)
            XCTAssertEqual(store.loudness(for: item) != nil, records)
        }
    }

    func testNoSettingsTextSaysStreamsHaveNoWaveform() {
        for item in SettingsItem.allCases {
            let text = item.detail ?? ""
            XCTAssertFalse(text.contains("沒有波形") || text.contains("no waveform"), item.rawValue)
        }
    }

    // MARK: Stress

    func testRandomSessionsNeverMisplaceAnything() {
        let keys = (0..<6).map { "s\($0)" }
        // 每首一個電平帶，帶內是每 10 秒爬 8 dB 的鋸齒；一階約 0.44 秒的一半
        func level(_ key: String, _ position: Double) -> Double {
            let song = Double(keys.firstIndex(of: key)!)
            return -6 - 12 * song + position.truncatingRemainder(dividingBy: 10) / 10 * 8 - 4
        }
        var wrongSong = 0, misplaced = 0, checked = 0
        var worstError = 0.0
        var worstPending = 0.0, worstBuffer = 0
        for seed in 0..<400 {
            let sim = Simulator(seed: UInt64(seed)) { key, position in block(level(key, position), frames: 1_024) }
            // 四分之一用橋接的電平，暫停時別的 App 在出聲（0 dBFS，不屬於任何一首）
            let isBridged = seed % 4 == 3
            if isBridged { sim.source = .bridge }
            for key in keys { sim.durations[key] = sim.chance(25...60) }
            sim.reportDelay = 0.01...0.5
            sim.lateChance = 0.05
            sim.checksLimits = {
                worstPending = max(worstPending, sim.recorder.pendingSeconds)
                worstBuffer = max(worstBuffer, sim.recorder.bufferedWindows)
            }
            sim.recorder.setVolume(100, at: 0)
            var saved = [String: StreamLoudness]()
            var current = keys[0]
            var isPaused = false

            func verify() {
                guard let loudness = sim.recorder.loudness else { return }
                saved[loudness.key] = loudness
                let song = keys.firstIndex(of: loudness.key)!
                for (index, byte) in loudness.levels.enumerated() where byte != 0 {
                    checked += 1
                    let db = storedDB(byte)
                    if Int(((-6 - db) / 12).rounded()) != song {
                        wrongSong += 1
                        continue
                    }
                    let expected = ((Double(index) + 0.5) * window).truncatingRemainder(dividingBy: 10)
                    // 鋸齒跳回去的附近，一個視窗會混到兩端
                    guard expected > 1.3, expected < 8.7 else { continue }
                    let found = (db - (-6 - 12 * Double(song)) + 4) / 8 * 10
                    worstError = max(worstError, abs(found - expected))
                    if abs(found - expected) > 1.2 { misplaced += 1 }
                }
            }
            func change(_ key: String) {
                verify()
                current = key
                isPaused = false
                sim.noise = 0
                sim.isAudible = true
                sim.polls = true
                sim.recorder.endSong(at: sim.now)
                if let loudness = sim.recorder.loudness { saved[loudness.key] = loudness }
                sim.begin(key, saved: saved[key])
                sim.after(sim.chance(0.2...2)) {
                    sim.load(key, eventDelay: sim.chance(0.02...0.25))
                }
            }

            change(current)
            for _ in 0..<8 {
                sim.run(sim.chance(2...8))
                switch Int(sim.chance(0...4.999)) {
                // 換到別首；同一首重新開始在 App 裡不會通知記錄器
                case 0: change(keys[(keys.firstIndex(of: current)! + 1 + Int(sim.chance(0...4.999))) % 6])
                case 1 where !isPaused:
                    sim.seek(to: sim.chance(0...(sim.durations[current]! - 5)), applyAfter: sim.chance(0.02...0.25))
                case 2:
                    if isPaused { sim.resume(startAfter: sim.chance(0.02...0.25)) }
                    else { sim.pause(stopAfter: sim.chance(0.02...0.25)) }
                    sim.noise = isBridged && !isPaused ? 1_024 : 0
                    isPaused.toggle()
                case 3 where !isPaused:
                    sim.isStalled = true
                    sim.run(sim.chance(0.3...3))
                    sim.isStalled = false
                default: break
                }
                // 播過結尾就接下一首
                if sim.position >= sim.durations[current]! - 0.5 { change(keys[(keys.firstIndex(of: current)! + 1) % 6]) }
            }
            verify()
        }
        XCTAssertGreaterThan(checked, 100_000)
        XCTAssertEqual(wrongSong, 0)
        XCTAssertEqual(misplaced, 0)
        XCTAssertLessThanOrEqual(worstPending, StreamLoudnessRecorder.pendingLimit + 0.1)
        XCTAssertLessThanOrEqual(worstBuffer, StreamLoudnessRecorder.alignWindows)
    }

    /// tap 和橋接隨時來來去去，中間換取樣率、有靜音、有斷層、管線塞住：
    /// 同一段聲音不能算兩次，不能憑空多出聲音，靜音和別的 App 的聲音不能記成這首歌
    func testRandomLevelSourcesNeverInventSound() {
        let keys = (0..<4).map { "s\($0)" }
        let silence = 12.0...18.0
        /// 每 30 秒有 6 秒的數位靜音，其他時候每首在自己的電平帶裡爬
        func level(_ key: String, _ position: Double) -> Double? {
            if silence.contains(position.truncatingRemainder(dividingBy: 30)) { return nil }
            return -10 - 15 * Double(keys.firstIndex(of: key)!) + position.truncatingRemainder(dividingBy: 10) / 10 * 8 - 4
        }
        var wrongSong = 0, misplaced = 0, silentStored = 0, twice = 0, checked = 0, switches = 0
        var heard = 0.0, played = 0.0, worstExtra = 0.0
        defer {
            LiveLevelMeter.recordFromTap(left: 0, right: 0, frames: 0, sampleRate: 0, time: 0)
            LiveLevelMeter.accumulator.reset()
        }
        for seed in 0..<300 {
            LiveLevelMeter.recordFromTap(left: 0, right: 0, frames: 0, sampleRate: 0, time: 0)
            LiveLevelMeter.accumulator.reset()
            let sim = Simulator(seed: UInt64(seed) + 50_000) { _, _ in (0, 0) }
            sim.sums = { [unowned sim] key, position in level(key, position).map { block($0, frames: sim.frames) } ?? (0, 0) }
            sim.source = .meter
            sim.tapIsAllowed = seed % 3 != 0
            sim.reportDelay = 0.01...0.5
            sim.lateChance = 0.05
            sim.collectInterval = 0.25
            sim.bridgeDelay = { [unowned sim] in sim.chance(0...1) < 0.01 ? sim.chance(0.5...2) : sim.chance(0...0.02) }
            for key in keys { sim.durations[key] = sim.chance(40...90) }
            sim.recorder.setVolume(100, at: 0)

            var seen = Set<UInt64>(), total = 0.0, last: LiveLevelBlock?, changes = 0
            let started = sim.now
            sim.onBlocks = { blocks in
                for block in blocks {
                    if !seen.insert(block.time << 1 | (block.isMixed ? 1 : 0)).inserted { twice += 1 }
                    total += Double(block.frames) / block.sampleRate
                    if let last, last.isMixed != block.isMixed { changes += 1 }
                    last = block
                }
                // 換來源時最多重疊橋接的一塊，記錄器會再切掉
                worstExtra = max(worstExtra, total - (sim.now - started) - Double(changes + 1) * 0.07)
            }
            var saved = [String: StreamLoudness](), current = keys[0], isPaused = false

            func verify() {
                guard let loudness = sim.recorder.loudness else { return }
                saved[loudness.key] = loudness
                let song = keys.firstIndex(of: loudness.key)!
                for (index, byte) in loudness.levels.enumerated() where byte != 0 {
                    checked += 1
                    let position = (Double(index) + 0.5) * window, cycle = position.truncatingRemainder(dividingBy: 30)
                    if cycle > silence.lowerBound + 1.3, cycle < silence.upperBound - 1.3 { silentStored += 1; continue }
                    // 靜音的邊緣、鋸齒跳回去的附近，一個視窗會混到兩端
                    guard cycle < silence.lowerBound - 1.3 || cycle > silence.upperBound + 1.3 else { continue }
                    let db = storedDB(byte)
                    if Int(((-10 - db) / 15).rounded()) != song { wrongSong += 1; continue }
                    let expected = position.truncatingRemainder(dividingBy: 10)
                    guard expected > 1.3, expected < 8.7 else { continue }
                    if abs((db + 10 + 15 * Double(song) + 4) / 8 * 10 - expected) > 1.2 { misplaced += 1 }
                }
            }
            func change(_ key: String) {
                verify()
                current = key
                isPaused = false
                sim.noise = 0
                sim.isAudible = true
                sim.polls = true
                sim.recorder.endSong(at: sim.now)
                if let loudness = sim.recorder.loudness { saved[loudness.key] = loudness }
                sim.begin(key, saved: saved[key])
                sim.after(sim.chance(0.2...2)) { sim.load(key, eventDelay: sim.chance(0.02...0.25)) }
            }

            change(current)
            for _ in 0..<16 {
                let from = sim.now
                sim.run(sim.chance(1...6))
                if !isPaused { played += sim.now - from }
                switch Int(sim.chance(0...7.999)) {
                case 0: change(keys[(keys.firstIndex(of: current)! + 1 + Int(sim.chance(0...2.999))) % 4])
                case 1 where !isPaused:
                    sim.seek(to: sim.chance(0...(sim.durations[current]! - 5)), applyAfter: sim.chance(0.02...0.25))
                case 2:
                    if isPaused { sim.resume(startAfter: sim.chance(0.02...0.25)) }
                    else { sim.pause(stopAfter: sim.chance(0.02...0.25)) }
                    // 暫停時別的 App 出聲
                    sim.noise = isPaused ? 0 : Float(sim.frames)
                    isPaused.toggle()
                case 3: sim.hasTap.toggle()
                case 4: sim.bridgeMeasures.toggle()
                case 5: sim.tapIsAllowed.toggle()
                // 換取樣率：裝置停一下再用新的格式送
                case 6:
                    sim.isStalled = true
                    sim.run(sim.chance(0.05...0.6))
                    sim.sampleRate = [44_100, 48_000, 96_000, 192_000].filter { $0 != sim.sampleRate }[Int(sim.chance(0...2.999))]
                    sim.frames = [512, 1_024, 4_096][Int(sim.chance(0...2.999))]
                    if sim.noise > 0 { sim.noise = Float(sim.frames) }
                    sim.dropMix()
                    sim.isStalled = false
                default:
                    sim.isStalled = true
                    sim.run(sim.chance(0.3...3))
                    sim.isStalled = false
                }
                if sim.position >= sim.durations[current]! - 0.5 { change(keys[(keys.firstIndex(of: current)! + 1) % 4]) }
            }
            verify()
            heard += total
            switches += changes
        }
        print("LEVELS 視窗 \(checked)，換來源 \(switches) 次，收到 \(Int(heard)) 秒，播放 \(Int(played)) 秒；歌不對 \(wrongSong)，位置不對 \(misplaced)，記了靜音 \(silentStored)，重複 \(twice)，多出 \(worstExtra)")
        XCTAssertGreaterThan(checked, 20_000)
        XCTAssertGreaterThan(switches, 300)
        XCTAssertEqual(wrongSong, 0)
        XCTAssertEqual(misplaced, 0)
        XCTAssertEqual(silentStored, 0)
        XCTAssertEqual(twice, 0, "同一塊不能收兩次")
        XCTAssertLessThanOrEqual(worstExtra, 0, "收到的聲音不能比過的時間長")
    }

    /// 暫停時橋接的塊還塞在管線裡：之後才到的是別的 App 的聲音，接著播時不能算進來
    func testSoundHeardWhilePausedIsNotTheSong() throws {
        let recorder = StreamLoudnessRecorder()
        recorder.setVolume(100, at: 0)
        recorder.begin(.init(key: "a", trackID: "a", duration: 60, saved: nil), at: 100)
        func add(from start: Double, to end: Double, db: Double) {
            let blocks = stride(from: start + 0.05, through: end + 0.001, by: 0.05).map { time in
                let (left, right) = block(db, frames: 2_400)
                return LiveLevelBlock(time: UInt64(time * 1e9), left: left, right: right, frames: 2_400, sampleRate: 48_000, isMixed: true)
            }
            recorder.add(blocks, now: end)
        }
        // 塊晚半秒才到，暫停的時候手上一塊都沒有
        add(from: 100, to: 100.5, db: -20)
        for second in 1...5 {
            add(from: 98.5 + Double(second) + (second == 1 ? 1 : 0), to: 99.5 + Double(second), db: -20)
            recorder.report(position: Double(second), trackID: "a", at: 100 + Double(second))
        }
        recorder.pause(at: 105)
        recorder.add([], now: 105.4)
        add(from: 104.5, to: 105, db: -20)
        add(from: 105, to: 115, db: 0)
        recorder.resume(at: 115)
        for second in 6...9 {
            add(from: 109 + Double(second), to: 110 + Double(second), db: -20)
            recorder.report(position: Double(second), trackID: "a", at: 110 + Double(second))
        }
        let levels = try XCTUnwrap(recorder.loudness).levels.filter { $0 != 0 }
        XCTAssertGreaterThan(levels.count, 120)
        for level in levels { XCTAssertEqual(storedDB(level), -20, accuracy: 0.4) }
    }

    /// 跳轉之前的聲音在新的時間軸確認之後才到，不能放到跳過去的地方
    func testLateBlocksFromBeforeASeekAreDropped() throws {
        let recorder = StreamLoudnessRecorder()
        recorder.setVolume(100, at: 0)
        recorder.begin(.init(key: "a", trackID: "a", duration: 60, saved: nil), at: 100)
        for second in 1...4 { recorder.report(position: Double(second), trackID: "a", at: 100 + Double(second)) }
        recorder.seeked()
        for second in 5...6 { recorder.report(position: 35 + Double(second), trackID: "a", at: 100 + Double(second)) }
        let (left, right) = block(-10, frames: 2_400)
        recorder.add(stride(from: 103.05, to: 105, by: 0.05).map {
            LiveLevelBlock(time: UInt64($0 * 1e9), left: left, right: right, frames: 2_400, sampleRate: 48_000, isMixed: true)
        }, now: 106)
        for second in 7...9 { recorder.report(position: 35 + Double(second), trackID: "a", at: 100 + Double(second)) }
        XCTAssertEqual(recorder.loudness?.heardCount, 0)
    }
}
