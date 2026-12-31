//
//  StreamFormatSwitchTests.swift
//  LosslessCompanionTests
//
//  沒有 Bridge 時 DAC 要跟上串流歌曲的取樣率，並補足位元深度。用假的 DAC，不碰真的裝置。
//

import CoreAudio
import XCTest
@testable import LosslessCompanion

/// 假的 DAC：設定之後要過 `delay` 才生效，和真的裝置一樣
private final class FakeDAC: StreamOutputDevice {
    enum Behaviour {
        case works
        /// 當場拒絕
        case refuses
        /// 回報成功，但實體格式沒有變
        case ignores
    }

    var formats: [AudioStreamRangedDescription]
    var current: AudioStreamBasicDescription
    var depth = Behaviour.works
    var acceptsRate = true
    /// 只換取樣率時，驅動自己挑的位元深度
    var bitsAfterRateChange: Int?
    var delay: TimeInterval = 0.2
    var now = Date(timeIntervalSinceReferenceDate: 0)
    private(set) var log = [String]()
    private var pending: (format: AudioStreamBasicDescription, at: Date)?

    init(_ formats: [AudioStreamRangedDescription], current: AudioStreamBasicDescription) {
        self.formats = formats
        self.current = current
    }

    private func settle() {
        guard let pending, now >= pending.at else { return }
        current = pending.format
        self.pending = nil
    }

    var sampleRate: Double { settle(); return current.mSampleRate }
    var physicalFormat: AudioStreamBasicDescription? { settle(); return current }
    var availableFormats: [AudioStreamRangedDescription] { formats }

    func setSampleRate(_ rate: Double) {
        log.append("rate \(Int(rate))")
        guard acceptsRate else { return }
        var next = current
        next.mSampleRate = rate
        if let bitsAfterRateChange { next.mBitsPerChannel = UInt32(bitsAfterRateChange) }
        pending = (next, now.addingTimeInterval(delay))
    }

    func setPhysicalFormat(_ format: AudioStreamBasicDescription) -> Bool {
        log.append("format \(Int(format.mSampleRate))/\(format.mBitsPerChannel) in \(format.mBytesPerFrame)")
        switch depth {
        case .works: pending = (format, now.addingTimeInterval(delay))
        case .refuses: return false
        case .ignores: break
        }
        return true
    }
}

final class StreamFormatSwitchTests: XCTestCase {
    private static let cdRates: [Double] = [44100, 48000, 88200, 96000]
    private static let allRates: [Double] = [44100, 48000, 88200, 96000, 176400, 192000, 352800, 384000]

    private func format(_ rate: Double, _ bits: Int, container: Int? = nil, channels: Int = 2, mixable: Bool = true,
                        float: Bool = false) -> AudioStreamBasicDescription {
        let bytes = (container ?? bits) / 8 * channels
        var flags = float ? kAudioFormatFlagIsFloat : kAudioFormatFlagIsSignedInteger
        flags |= (container ?? bits) == bits ? kAudioFormatFlagIsPacked : kAudioFormatFlagIsAlignedHigh
        if !mixable { flags |= kAudioFormatFlagIsNonMixable }
        return AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: flags,
                                           mBytesPerPacket: UInt32(bytes), mFramesPerPacket: 1, mBytesPerFrame: UInt32(bytes),
                                           mChannelsPerFrame: UInt32(channels), mBitsPerChannel: UInt32(bits), mReserved: 0)
    }

    private func ranged(_ format: AudioStreamBasicDescription) -> AudioStreamRangedDescription {
        AudioStreamRangedDescription(mFormat: format,
                                     mSampleRateRange: AudioValueRange(mMinimum: format.mSampleRate, mMaximum: format.mSampleRate))
    }

    /// 每種格式都有可混音與不可混音兩份，和 HAL 列出來的一樣
    private func list(_ rates: [Double], _ shapes: [(bits: Int, container: Int)]) -> [AudioStreamRangedDescription] {
        rates.flatMap { rate in
            shapes.flatMap { shape in
                [true, false].map { ranged(format(rate, shape.bits, container: shape.container, mixable: $0)) }
            }
        }
    }

    /// 常見的 USB 介面：16、24、32-bit，最高 384 kHz，沒有音量控制
    private func usbDAC(at rate: Double, _ bits: Int) -> FakeDAC {
        FakeDAC(list(Self.allRates, [(16, 16), (24, 32), (32, 32)]), current: format(rate, bits, container: bits == 24 ? 32 : bits))
    }

    private func song(_ rate: Double, _ bits: Int) -> StreamFormat { StreamFormat(sampleRate: rate, bitDepth: bits) }

    /// 照 App 的方式每 5 ms 推進一次，回傳結果與花的時間
    @discardableResult
    private func play(_ song: StreamFormat, on dac: FakeDAC, raisesDepth: Bool = true)
        -> (state: StreamFormatSwitch.State?, seconds: TimeInterval, refused: Bool) {
        let formatSwitch = StreamFormatSwitch(song: song, rate: song.sampleRate, device: dac, raisesDepth: raisesDepth)
        guard formatSwitch.isNeeded else { return (nil, 0, false) }
        let start = dac.now
        formatSwitch.begin(at: start)
        for _ in 0..<4000 {
            let state = formatSwitch.advance(at: dac.now)
            if state != .inProgress { return (state, dac.now.timeIntervalSince(start), formatSwitch.isDepthRefused) }
            dac.now += 0.005
        }
        XCTFail("switch never ended")
        return (.inProgress, 0, false)
    }

    private func assertDAC(_ dac: FakeDAC, _ rate: Double, _ bits: Int, line: UInt = #line) {
        XCTAssertEqual(dac.sampleRate, rate, line: line)
        XCTAssertEqual(dac.physicalFormat.map { Int($0.mBitsPerChannel) }, bits, line: line)
        XCTAssertEqual(dac.current.mFormatFlags & kAudioFormatFlagIsNonMixable, 0, "Music 不獨佔，不能停在不可混音格式", line: line)
    }

    // MARK: - DAC 停在 16-bit

    /// 播完本地 16-bit，DAC 停在 48 kHz/16-bit，接著播 48 kHz/24-bit 的串流
    func testA24BitStreamRaisesADACLeftAt16Bit() {
        let dac = usbDAC(at: 48000, 16)
        XCTAssertEqual(play(song(48000, 24), on: dac).state, .switched)
        assertDAC(dac, 48000, 24)
        XCTAssertEqual(dac.log, ["format 48000/24 in 8"])
    }

    /// 本地播放結束後萬一沒有還原，DAC 會停在不可混音的 16-bit，一樣要補足並換回可混音
    func testA16BitFormatLeftByLocalPlaybackIsReplaced() {
        let dac = FakeDAC(list(Self.allRates, [(16, 32), (24, 32), (32, 32)]), current: format(44100, 16, container: 32, mixable: false))
        XCTAssertEqual(play(song(48000, 24), on: dac).state, .switched)
        assertDAC(dac, 48000, 24)
    }

    func testRateAndDepthChangeInOneStep() {
        let dac = usbDAC(at: 44100, 16)
        XCTAssertEqual(play(song(192000, 24), on: dac).state, .switched)
        assertDAC(dac, 192000, 24)
        XCTAssertEqual(dac.log, ["format 192000/24 in 8"], "DAC 只該中斷一次")
    }

    /// 專輯混著 16 與 24-bit：補足一次之後就一直夠用，不會每首歌都切換
    func testMixedDepthsSwitchOnlyOnce() {
        let dac = usbDAC(at: 44100, 16)
        for bits in [16, 24, 16, 24, 16] { play(song(44100, bits), on: dac) }
        assertDAC(dac, 44100, 24)
        XCTAssertEqual(dac.log.count, 1)
    }

    func testEveryRateOfA384kDACCanBeRaised() {
        for rate in Self.allRates {
            let dac = usbDAC(at: 44100, 16)
            XCTAssertEqual(play(song(rate, 24), on: dac).state, .switched)
            assertDAC(dac, rate, 24)
        }
    }

    // MARK: - 不用動的情況

    func testEnoughDepthIsLeftAlone() {
        for bits in [24, 32] {
            let dac = usbDAC(at: 96000, bits)
            XCTAssertNil(play(song(96000, 24), on: dac).state)
            XCTAssertNil(play(song(96000, 16), on: dac).state)
            XCTAssertEqual(dac.log, [])
            assertDAC(dac, 96000, bits)
        }
    }

    func testDepthIsNeverLowered() {
        let dac = usbDAC(at: 96000, 32)
        play(song(44100, 16), on: dac)
        assertDAC(dac, 44100, 32)
        XCTAssertEqual(dac.log, ["rate 44100"])
    }

    func testLossyOrUnknownDepthOnlyFollowsTheRate() {
        let dac = usbDAC(at: 48000, 16)
        play(StreamFormat(sampleRate: 44100, bitDepth: 0, lossyCodec: "AAC"), on: dac)
        XCTAssertEqual(dac.log, ["rate 44100"])
        assertDAC(dac, 44100, 16)
    }

    func testFloatDeviceIsLeftAlone() {
        let dac = FakeDAC([ranged(format(48000, 32, float: true))], current: format(48000, 32, float: true))
        XCTAssertNil(play(song(48000, 24), on: dac).state)
    }

    // MARK: - 挑格式

    func test16BitOnlyDACStaysAsItIs() {
        let dac = FakeDAC(list([44100, 48000], [(16, 16)]), current: format(44100, 16))
        XCTAssertNil(play(song(44100, 24), on: dac).state)
        XCTAssertEqual(play(song(48000, 24), on: dac).state, .switched, "取樣率還是要跟上")
        assertDAC(dac, 48000, 16)
        XCTAssertEqual(dac.log, ["rate 48000"])
    }

    /// 同樣是 24-bit，有的驅動用 3 bytes 緊密排列，有的放在 32-bit 容器裡
    func testPackedAndPadded24BitFormatsBothWork() {
        let shapes: [(bits: Int, container: Int)] = [(24, 24), (24, 32)]
        for shape in shapes {
            let dac = FakeDAC(list(Self.cdRates, [(16, 16), shape]), current: format(44100, 16))
            play(song(96000, 24), on: dac)
            assertDAC(dac, 96000, 24)
            XCTAssertEqual(Int(dac.current.mBytesPerFrame), shape.container / 4)
        }
        let both = FakeDAC(list(Self.cdRates, [(16, 16), (24, 24), (24, 32)]), current: format(44100, 16))
        play(song(96000, 24), on: both)
        XCTAssertEqual(both.current.mBytesPerFrame, 6, "兩種都有時用驅動先列出的")
    }

    func test32BitIsUsedWhenThereIsNo24Bit() {
        let dac = FakeDAC(list(Self.cdRates, [(16, 16), (32, 32)]), current: format(44100, 16))
        play(song(44100, 24), on: dac)
        assertDAC(dac, 44100, 32)
    }

    /// 24-bit 只到 96 kHz 的 DAC，不能為了位元深度選到別的取樣率
    func testDepthMustExistAtTheSongsRate() {
        let dac = FakeDAC(list([44100, 96000], [(24, 32)]) + list([44100, 192000], [(16, 16)]), current: format(44100, 16))
        play(song(192000, 24), on: dac)
        assertDAC(dac, 192000, 16)
    }

    func testChannelCountIsKept() {
        let dac = FakeDAC([ranged(format(48000, 16)), ranged(format(48000, 24, container: 32, channels: 8))], current: format(48000, 16))
        XCTAssertNil(play(song(48000, 24), on: dac).state)
    }

    /// 有些驅動把取樣率寫成 0，另外給一段範圍
    func testFormatsListedAsARateRange() {
        var flexible = ranged(format(0, 24, container: 32))
        flexible.mSampleRateRange = AudioValueRange(mMinimum: 44100, mMaximum: 96000)
        let dac = FakeDAC([ranged(format(48000, 16)), flexible], current: format(48000, 16))
        play(song(88200, 24), on: dac)
        assertDAC(dac, 88200, 24)
        play(song(192000, 24), on: dac)
        XCTAssertEqual(dac.log, ["format 88200/24 in 8", "rate 192000"])
    }

    // MARK: - 失敗時

    func testRefusedDepthStillFollowsTheRate() {
        let dac = usbDAC(at: 44100, 16)
        dac.depth = .refuses
        let result = play(song(96000, 24), on: dac)
        XCTAssertEqual(result.state, .switched)
        XCTAssertTrue(result.refused)
        XCTAssertLessThan(result.seconds, 1, "當場拒絕就不用等")
        assertDAC(dac, 96000, 16)
    }

    func testRefusedDepthAtTheSameRateChangesNothing() {
        let dac = usbDAC(at: 48000, 16)
        dac.depth = .refuses
        let result = play(song(48000, 24), on: dac)
        XCTAssertEqual(result.state, .unchanged, "沒換成就不能回報切換時間")
        XCTAssertTrue(result.refused)
        assertDAC(dac, 48000, 16)
        XCTAssertEqual(dac.log.count, 1)
    }

    /// 回報成功卻沒有生效：等到逾時後退回只換取樣率
    func testIgnoredDepthFallsBackToTheRate() {
        let dac = usbDAC(at: 44100, 16)
        dac.depth = .ignores
        let first = play(song(96000, 24), on: dac)
        XCTAssertEqual(first.state, .switched)
        XCTAssertTrue(first.refused)
        assertDAC(dac, 96000, 16)
        XCTAssertEqual(dac.log, ["format 96000/24 in 8", "rate 96000"])

        // 之後對同一台只換取樣率，不再每首歌多等三秒
        let second = play(song(48000, 24), on: dac, raisesDepth: false)
        XCTAssertLessThan(second.seconds, 1)
        assertDAC(dac, 48000, 16)
    }

    func testADACThatCannotChangeAtAllEndsTheSwitch() {
        let dac = usbDAC(at: 44100, 16)
        dac.depth = .ignores
        dac.acceptsRate = false
        let result = play(song(96000, 24), on: dac)
        XCTAssertEqual(result.state, .unchanged)
        XCTAssertLessThan(result.seconds, 2 * StreamFormatSwitch.timeout + 0.1)
        assertDAC(dac, 44100, 16)
    }

    // MARK: - 換取樣率時位元深度被換低

    func testDepthDroppedByTheDriverIsRaisedAgain() {
        let dac = usbDAC(at: 44100, 24)
        dac.bitsAfterRateChange = 16
        XCTAssertEqual(play(song(96000, 24), on: dac).state, .switched)
        assertDAC(dac, 96000, 24)
        XCTAssertEqual(dac.log, ["rate 96000", "format 96000/24 in 8"])
    }

    /// 16-bit 的歌用不到更深的格式，被換低也不用再中斷一次
    func testDroppedDepthIsFineForA16BitSong() {
        let dac = usbDAC(at: 44100, 24)
        dac.bitsAfterRateChange = 16
        play(song(48000, 16), on: dac)
        XCTAssertEqual(dac.log, ["rate 48000"])
    }

    // MARK: - 串流檢查

    /// 訊號路徑：位元深度不足時要警告，補足後就只剩音量
    func testThePanelWarningGoesAwayOnceTheDepthIsRaised() {
        let dac = usbDAC(at: 48000, 16)
        func status() -> StreamPathStatus {
            var status = StreamPathStatus()
            status.format = song(48000, 24)
            status.device = StreamDeviceState(sampleRate: dac.sampleRate, bitDepth: Int(dac.current.mBitsPerChannel), isInteger: true,
                                              isPhysical: true, transport: "USB", volume: nil)
            status.music = MusicProcessing(volume: 100)
            return status
        }
        XCTAssertNotNil(status().firstProblem(deviceName: "USB DAC", sampling: .off))
        play(song(48000, 24), on: dac)
        XCTAssertNil(status().firstProblem(deviceName: "USB DAC", sampling: .off))
    }
}
