//
//  StreamFormatSwitch.swift
//  LosslessCompanion
//
//  不經過 Bridge 時，把 DAC 換成串流歌曲的規格。
//  取樣率要相同；位元深度只補足、不降低：DAC 停在 16-bit 時，24-bit 的歌會被系統截短。
//

import CoreAudio
import Foundation

/// 切換時用到的裝置操作，測試時換成假的 DAC
protocol StreamOutputDevice {
    var sampleRate: Double { get }
    var physicalFormat: AudioStreamBasicDescription? { get }
    var availableFormats: [AudioStreamRangedDescription] { get }
    func setSampleRate(_ rate: Double)
    /// 回傳 false 代表裝置當場拒絕；接受之後要過一會才生效
    func setPhysicalFormat(_ format: AudioStreamBasicDescription) -> Bool
}

enum StreamFormatChoice {
    /// 位元深度不夠時要換成的實體格式，不用換或沒得換就是 nil。
    /// 只考慮同取樣率、同聲道、可混音的整數格式：Music 不獨佔，換成不可混音的格式會讓系統不再把 DAC 當成預設輸出
    static func deeperFormat(for song: StreamFormat, rate: Double, current: AudioStreamBasicDescription?,
                             available: [AudioStreamRangedDescription]) -> AudioStreamBasicDescription? {
        guard song.isLossless, let current, isInteger(current), Int(current.mBitsPerChannel) < song.bitDepth else { return nil }
        let candidates = available.filter {
            let format = $0.mFormat
            return isInteger(format)
                && format.mFormatFlags & kAudioFormatFlagIsNonMixable == 0
                && format.mFormatFlags & kAudioFormatFlagIsBigEndian == current.mFormatFlags & kAudioFormatFlagIsBigEndian
                && format.mChannelsPerFrame == current.mChannelsPerFrame
                && Int(format.mBitsPerChannel) >= song.bitDepth
                && supports(rate, $0)
        }
        // 位元數相同的有好幾種容器時，用驅動列在最前面的
        guard var chosen = candidates.min(by: { $0.mFormat.mBitsPerChannel < $1.mFormat.mBitsPerChannel })?.mFormat else { return nil }
        chosen.mSampleRate = rate
        return chosen
    }

    private static func isInteger(_ format: AudioStreamBasicDescription) -> Bool {
        format.mFormatID == kAudioFormatLinearPCM && format.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0
    }

    /// 取樣率寫 0 的是一整段範圍，有些驅動連範圍都不寫
    private static func supports(_ rate: Double, _ description: AudioStreamRangedDescription) -> Bool {
        let listed = description.mFormat.mSampleRate
        guard listed == 0 else { return listed == rate }
        let range = description.mSampleRateRange
        return range.mMaximum == 0 || (range.mMinimum...max(range.mMinimum, range.mMaximum)).contains(rate)
    }
}

/// 一次切換。取樣率和位元深度盡量合成一次設定，DAC 只中斷一次；
/// 任何一步失敗都退回只換取樣率，位元深度維持原狀，由串流檢查顯示警告
final class StreamFormatSwitch {
    enum State: Equatable {
        case inProgress
        /// 取樣率或位元深度換好了
        case switched
        /// 什麼都沒換成，DAC 維持原狀
        case unchanged
    }

    static let timeout: TimeInterval = 3

    let song: StreamFormat
    let rate: Double
    private let device: StreamOutputDevice
    /// 裝置不接受換位元深度。之後對同一台只換取樣率，才不會每首歌都多等一次
    private(set) var isDepthRefused = false
    private var state = State.inProgress
    /// 正在等它生效的位元深度，只換取樣率時是 nil
    private var expectedBits: Int?
    private var raisesDepth: Bool
    private var hasRaisedDepth = false
    private var startRate = 0.0
    private var deadline = Date.distantPast

    init(song: StreamFormat, rate: Double, device: StreamOutputDevice, raisesDepth: Bool = true) {
        self.song = song
        self.rate = rate
        self.device = device
        self.raisesDepth = raisesDepth
    }

    var isNeeded: Bool { device.sampleRate != rate || deeperFormat != nil }

    func begin(at now: Date) {
        startRate = device.sampleRate
        if raiseDepth(at: now) { return }
        changeRate(at: now)
    }

    /// 由計時器反覆呼叫，直到不再是 inProgress
    func advance(at now: Date) -> State {
        guard state == .inProgress else { return state }
        if hasSettled {
            if expectedBits != nil { hasRaisedDepth = true }
            // 只換取樣率時，系統或驅動可能順便把位元深度換低
            else if raiseDepth(at: now) { return state }
            finish()
        }
        else if now >= deadline {
            if expectedBits != nil {
                isDepthRefused = true
                changeRate(at: now)
            }
            else { finish() }
        }
        return state
    }

    private func finish() {
        state = device.sampleRate == rate && (startRate != rate || hasRaisedDepth) ? .switched : .unchanged
    }

    private var hasSettled: Bool {
        guard device.sampleRate == rate else { return false }
        guard let format = device.physicalFormat else { return expectedBits == nil }
        // 名目取樣率先變、實體格式晚一點才跟上，這時讀到的位元深度還是舊的
        guard format.mSampleRate == rate || format.mSampleRate == 0 else { return false }
        return expectedBits.map { Int(format.mBitsPerChannel) == $0 } ?? true
    }

    /// 一次切換只試一次，裝置不聽話時才不會來回中斷
    private func raiseDepth(at now: Date) -> Bool {
        guard let format = deeperFormat else { return false }
        raisesDepth = false
        guard device.setPhysicalFormat(format) else {
            isDepthRefused = true
            return false
        }
        expectedBits = Int(format.mBitsPerChannel)
        deadline = now.addingTimeInterval(Self.timeout)
        return true
    }

    private func changeRate(at now: Date) {
        expectedBits = nil
        deadline = now.addingTimeInterval(Self.timeout)
        if device.sampleRate != rate { device.setSampleRate(rate) }
    }

    private var deeperFormat: AudioStreamBasicDescription? {
        guard raisesDepth else { return nil }
        return StreamFormatChoice.deeperFormat(for: song, rate: rate, current: device.physicalFormat, available: device.availableFormats)
    }
}

/// 真的 DAC，只看第一個輸出串流
struct HALStreamOutput: StreamOutputDevice {
    let device: AudioDeviceID

    var sampleRate: Double { DeviceRate.nominal(of: device) }

    func setSampleRate(_ rate: Double) { DeviceRate.set(rate, device: device) }

    var physicalFormat: AudioStreamBasicDescription? {
        guard let stream else { return nil }
        var address = Self.address(kAudioStreamPropertyPhysicalFormat)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        return AudioObjectGetPropertyData(stream, &address, 0, nil, &size, &format) == noErr ? format : nil
    }

    var availableFormats: [AudioStreamRangedDescription] {
        stream.map { Self.list($0, Self.address(kAudioStreamPropertyAvailablePhysicalFormats), AudioStreamRangedDescription()) } ?? []
    }

    func setPhysicalFormat(_ format: AudioStreamBasicDescription) -> Bool {
        guard let stream else { return false }
        var address = Self.address(kAudioStreamPropertyPhysicalFormat)
        var value = format
        return AudioObjectSetPropertyData(stream, &address, 0, nil, UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &value) == noErr
    }

    private var stream: AudioStreamID? {
        Self.list(device, Self.address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput), AudioStreamID(0)).first
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func list<T: BitwiseCopyable>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ empty: T) -> [T] {
        var address = address
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var values = [T](repeating: empty, count: Int(size) / MemoryLayout<T>.stride)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &values) == noErr else { return [] }
        return values
    }
}
