//
//  LoudnessAnalyzer.swift
//  LosslessCompanion
//
//  響度波形與 VU 錶用的資料：把檔案解碼一次，每 50 毫秒記下左右聲道的 RMS 與峰值。
//  播放在另一個 helper 程序，這裡完全獨立讀檔，不碰播放路徑，所以不影響 Bit-Perfect。
//

import Accelerate
import AVFoundation
import Foundation

/// 每個視窗 50 毫秒、每個聲道 RMS 與峰值各一個位元組（-90…0 dBFS 對應 0…255，約 0.35 dB 一階）
struct LoudnessProfile: Equatable {
    static let windowSeconds = 0.05
    static let floorDB: Float = -90

    /// 0 代表 -90 dBFS 以下（靜音）
    private static let decodeTable: [Float] = (0...255).map { $0 == 0 ? 0 : powf(10, (Float($0) / 255 * 90 - 90) / 20) }

    let id = UUID()
    let rmsLeft: [UInt8]
    let rmsRight: [UInt8]
    let peakLeft: [UInt8]
    let peakRight: [UInt8]

    static func == (lhs: LoudnessProfile, rhs: LoudnessProfile) -> Bool { lhs.id == rhs.id }

    var windowCount: Int { rmsLeft.count }
    var duration: TimeInterval { Double(windowCount) * Self.windowSeconds }

    static func encode(_ linear: Float) -> UInt8 {
        guard linear > 0 else { return 0 }
        let db = 20 * log10f(linear)
        guard db > floorDB else { return 0 }
        return UInt8(min(255, ((min(db, 0) - floorDB) / -floorDB * 255).rounded()))
    }

    static func decode(_ value: UInt8) -> Float { decodeTable[Int(value)] }

    /// 兩個聲道合併的 RMS（線性），給波形用
    func combinedRMS(window: Int) -> Float {
        let left = Self.decode(rmsLeft[window]), right = Self.decode(rmsRight[window])
        return ((left * left + right * right) / 2).squareRoot()
    }

    /// 某個時間點的左右 RMS（線性），相鄰兩個視窗之間做線性內插
    func rms(at seconds: TimeInterval) -> (left: Float, right: Float) {
        guard windowCount > 0, seconds >= 0 else { return (0, 0) }
        let position = seconds / Self.windowSeconds - 0.5
        let base = Int(position.rounded(.down))
        let fraction = Float(position - Double(base))
        func sample(_ values: [UInt8]) -> Float {
            let a = values.indices.contains(base) ? Self.decode(values[base]) : 0
            let b = values.indices.contains(base + 1) ? Self.decode(values[base + 1]) : 0
            return a + (b - a) * fraction
        }
        return (sample(rmsLeft), sample(rmsRight))
    }

    /// 波形：每根長條取該段的平均能量（不是最大值，否則壓縮過的流行樂每根都頂到最高），
    /// 換成 dB 後依這首歌自己的動態範圍拉開：最安靜的一成段落接近底部，最大聲的段落到頂，回傳 0…1
    func envelope(bars: Int, maxRangeDB: Float = 30, minRangeDB: Float = 8) -> [Float] {
        guard bars > 0, windowCount > 0 else { return [] }
        var levels = [Float](repeating: Self.floorDB, count: bars)
        for bar in 0..<bars {
            let start = bar * windowCount / bars
            let end = min(windowCount, max(start + 1, (bar + 1) * windowCount / bars))
            var energy: Float = 0
            for window in start..<end {
                let level = combinedRMS(window: window)
                energy += level * level
            }
            let mean = energy / Float(end - start)
            levels[bar] = mean > 0 ? max(Self.floorDB, 10 * log10f(mean)) : Self.floorDB
        }
        let (top, range) = Self.envelopeScale(levels, maxRangeDB: maxRangeDB, minRangeDB: minRangeDB)
        return levels.map { Self.barHeight($0, top: top, range: range) }
    }

    /// 長條還沒聽過、高度未知
    static let unknownBar: Float = -1

    /// 由各長條的電平（dB）決定頂端與動態範圍。串流邊聽邊長出來的波形用同一套公式
    static func envelopeScale(_ levels: [Float], maxRangeDB: Float = 30, minRangeDB: Float = 8) -> (top: Float, range: Float) {
        let top = levels.max() ?? 0
        let audible = levels.filter { $0 > Self.floorDB }.sorted()
        let quiet = audible.isEmpty ? top : audible[audible.count / 10]
        return (top, min(maxRangeDB, max(minRangeDB, top - quiet + 3)))
    }

    static func barHeight(_ level: Float, top: Float, range: Float) -> Float {
        max(0.04, min(1, 1 - (top - level) / range))
    }

    // MARK: Cache format

    private static let magic: [UInt8] = Array("LUF1".utf8)

    var serialized: Data {
        var data = Data(Self.magic)
        withUnsafeBytes(of: UInt32(windowCount).littleEndian) { data.append(contentsOf: $0) }
        for plane in [rmsLeft, rmsRight, peakLeft, peakRight] { data.append(contentsOf: plane) }
        return data
    }

    /// 這首歌大聲段落的電平：所有非靜音 50 毫秒視窗合併 RMS 的第 90 百分位（dBFS），大致就是副歌的音量。
    /// VU 錶用它校準 0 VU，母帶很大聲的流行樂與動態大的古典樂指針才都會在合理的範圍擺動
    let referenceDBFS: Float

    init(rmsLeft: [UInt8], rmsRight: [UInt8], peakLeft: [UInt8], peakRight: [UInt8]) {
        self.rmsLeft = rmsLeft
        self.rmsRight = rmsRight
        self.peakLeft = peakLeft
        self.peakRight = peakRight
        referenceDBFS = Self.loudSectionLevel(rmsLeft: rmsLeft, rmsRight: rmsRight)
    }

    static func loudSectionLevel(rmsLeft: [UInt8], rmsRight: [UInt8]) -> Float {
        var levels = [Float]()
        levels.reserveCapacity(rmsLeft.count)
        for index in rmsLeft.indices where index < rmsRight.count {
            let left = decode(rmsLeft[index]), right = decode(rmsRight[index])
            let power = (left * left + right * right) / 2
            // -60 dBFS 以下當成靜音，不讓前後的空白拉低基準
            if power > 1e-6 { levels.append(10 * log10f(power)) }
        }
        guard !levels.isEmpty else { return VUScale.defaultReferenceDBFS }
        levels.sort()
        return levels[min(levels.count - 1, levels.count * 9 / 10)]
    }

    init?(serialized data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 8, Array(bytes[0..<4]) == Self.magic else { return nil }
        let count = Int(bytes[4]) | Int(bytes[5]) << 8 | Int(bytes[6]) << 16 | Int(bytes[7]) << 24
        guard count > 0, bytes.count == 8 + count * 4 else { return nil }
        func plane(_ index: Int) -> [UInt8] { Array(bytes[(8 + index * count)..<(8 + (index + 1) * count)]) }
        self.init(rmsLeft: plane(0), rmsRight: plane(1), peakLeft: plane(2), peakRight: plane(3))
    }
}

enum LoudnessAnalyzer {
    /// 解碼整個檔案。單聲道兩邊用同一份，多聲道只取前兩個。檔案打不開、解碼失敗或被取消時回傳 nil。
    /// 同步執行，請在背景佇列呼叫
    static func analyze(url: URL, isCancelled: () -> Bool = { false }) -> LoudnessProfile? {
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false) else { return nil }
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        let total = file.length
        guard total > 0, sampleRate > 0, format.channelCount >= 1 else { return nil }
        let chunkFrames: AVAudioFrameCount = 1 << 16
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames) else { return nil }

        let windowCount = Int((Double(total) / sampleRate / LoudnessProfile.windowSeconds).rounded(.up))
        var rms = [[UInt8]](repeating: [UInt8](repeating: 0, count: windowCount), count: 2)
        var peaks = rms
        var sumSquares: [Float] = [0, 0]
        var peak: [Float] = [0, 0]
        var windowFrames = 0
        var window = 0
        // 視窗邊界用累計的實際位置換算，避免 44.1 kHz 時 2205 以外的誤差累積
        func boundary(_ index: Int) -> Int64 { Int64((Double(index + 1) * sampleRate * LoudnessProfile.windowSeconds).rounded()) }
        var nextBoundary = boundary(0)
        var position: Int64 = 0

        func flush() {
            guard window < windowCount else { return }
            let frames = Float(max(1, windowFrames))
            for channel in 0..<2 {
                rms[channel][window] = LoudnessProfile.encode((sumSquares[channel] / frames).squareRoot())
                peaks[channel][window] = LoudnessProfile.encode(peak[channel])
                sumSquares[channel] = 0
                peak[channel] = 0
            }
            window += 1
            windowFrames = 0
            nextBoundary = boundary(window)
        }

        while position < total {
            if isCancelled() { return nil }
            do { try file.read(into: buffer, frameCount: chunkFrames) } catch { return nil }
            let frames = Int(buffer.frameLength)
            if frames == 0 { break }
            guard let channels = buffer.floatChannelData else { return nil }
            var offset = 0
            while offset < frames {
                let segment = Int(min(Int64(frames - offset), max(1, nextBoundary - (position + Int64(offset)))))
                for channel in 0..<2 {
                    let source = channels[min(channel, Int(format.channelCount) - 1)] + offset
                    var squares: Float = 0
                    var maximum: Float = 0
                    vDSP_svesq(source, 1, &squares, vDSP_Length(segment))
                    vDSP_maxmgv(source, 1, &maximum, vDSP_Length(segment))
                    sumSquares[channel] += squares
                    peak[channel] = max(peak[channel], maximum)
                }
                windowFrames += segment
                offset += segment
                if position + Int64(offset) >= nextBoundary { flush() }
            }
            position += Int64(frames)
        }
        if windowFrames > 0 { flush() }
        guard window > 0 else { return nil }
        return LoudnessProfile(rmsLeft: Array(rms[0][0..<window]), rmsRight: Array(rms[1][0..<window]),
                               peakLeft: Array(peaks[0][0..<window]), peakRight: Array(peaks[1][0..<window]))
    }
}
