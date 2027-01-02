//
//  LiveLevelMeter.swift
//  LosslessCompanion
//
//  Apple Music 播放時的 VU 錶資料。MusicProcessTap 的 IO 回呼只做一件事：
//  對每個緩衝算出左右聲道的平方和，丟進固定大小的環狀槽。UI 端在顯示頻率取最近約 50 毫秒的 RMS。
//  回呼端沒有配置記憶體、沒有 Swift 陣列、沒有阻塞鎖（拿不到鎖就略過這一塊）、不寫日誌。
//

import Accelerate
import CoreAudio
import Foundation
import os
import Synchronization

enum LevelMath {
    /// 交錯的 Float32 緩衝：回傳左右聲道的平方和（單聲道時右 = 左）。
    /// 不配置記憶體，只用 vDSP。
    static func sumsOfSquares(interleaved samples: UnsafePointer<Float>, frames: Int, channels: Int) -> (left: Float, right: Float) {
        guard frames > 0, channels > 0 else { return (0, 0) }
        var left: Float = 0
        vDSP_svesq(samples, vDSP_Stride(channels), &left, vDSP_Length(frames))
        guard channels > 1 else { return (left, left) }
        var right: Float = 0
        vDSP_svesq(samples + 1, vDSP_Stride(channels), &right, vDSP_Length(frames))
        return (left, right)
    }

    /// 任何聲道排列都量前兩聲道：交錯、每聲道一塊、單聲道、多聲道
    static func sumsOfSquares(_ buffers: UnsafeMutableAudioBufferListPointer) -> (left: Float, right: Float, frames: Int)? {
        guard let first = buffers.first, first.mNumberChannels > 0, let data = first.mData else { return nil }
        let channels = Int(first.mNumberChannels)
        let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / channels
        guard frames > 0 else { return nil }
        let sums = sumsOfSquares(interleaved: data.assumingMemoryBound(to: Float.self), frames: frames, channels: channels)
        guard channels == 1, buffers.count > 1, buffers[1].mDataByteSize == first.mDataByteSize, let other = buffers[1].mData else {
            return (sums.left, sums.right, frames)
        }
        return (sums.left, sumsOfSquares(interleaved: other.assumingMemoryBound(to: Float.self), frames: frames, channels: 1).left, frames)
    }

    static func rms(sumOfSquares: Float, frames: Int) -> Float {
        frames > 0 ? sqrtf(sumOfSquares / Float(frames)) : 0
    }
}

/// 一個回呼塊。time 是塊結束時的 uptime（奈秒），left、right 是平方和
struct LiveLevelBlock: Equatable {
    var time: UInt64
    var left: Float
    var right: Float
    var frames: Int
    var sampleRate: Double
    /// 橋接量到的：裡面是所有 App 的聲音，tap 只聽得到 Music
    var isMixed = false
}

/// 多個回呼塊的環狀紀錄。寫入端是即時執行緒，讀取端是主執行緒
final class LiveLevelAccumulator: @unchecked Sendable {
    private struct Block {
        var time: UInt64 = 0
        var left: Float = 0
        var right: Float = 0
        var frames: Int32 = 0
        var isMixed = false
        var sampleRate = 0.0
    }

    private static let slotCount = 256
    private let slots: UnsafeMutablePointer<Block>
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var head = 0

    init() {
        slots = .allocate(capacity: Self.slotCount)
        slots.initialize(repeating: Block(), count: Self.slotCount)
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
    }

    deinit {
        slots.deallocate()
        lock.deallocate()
    }

    static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    /// 即時執行緒呼叫。拿不到鎖就放棄這一塊
    func record(left: Float, right: Float, frames: Int, sampleRate: Double = 0, time: UInt64 = now(), isMixed: Bool = false) {
        guard os_unfair_lock_trylock(lock) else { return }
        slots[head] = Block(time: time, left: left, right: right, frames: Int32(truncatingIfNeeded: frames),
                            isMixed: isMixed, sampleRate: sampleRate)
        head = (head + 1) % Self.slotCount
        os_unfair_lock_unlock(lock)
    }

    /// 取 [now - delay - window, now - delay] 內各塊的 RMS。窗內沒有塊時，沿用不超過 holdLimit 的最近一塊
    func rms(at now: UInt64, window: TimeInterval, delay: TimeInterval, holdLimit: TimeInterval = 0.25) -> (left: Float, right: Float) {
        let end = now &- UInt64(delay * 1e9)
        let start = end &- UInt64(window * 1e9)
        var sumL: Float = 0, sumR: Float = 0
        var frames = 0
        var newest = Block()
        os_unfair_lock_lock(lock)
        for index in 0..<Self.slotCount {
            let block = slots[index]
            guard block.frames > 0, block.time <= end else { continue }
            if block.time > newest.time { newest = block }
            if block.time >= start {
                sumL += block.left
                sumR += block.right
                frames += Int(block.frames)
            }
        }
        os_unfair_lock_unlock(lock)
        if frames == 0 {
            guard newest.frames > 0, Double(end &- newest.time) / 1e9 <= holdLimit else { return (0, 0) }
            return (LevelMath.rms(sumOfSquares: newest.left, frames: Int(newest.frames)),
                    LevelMath.rms(sumOfSquares: newest.right, frames: Int(newest.frames)))
        }
        return (LevelMath.rms(sumOfSquares: sumL, frames: frames), LevelMath.rms(sumOfSquares: sumR, frames: frames))
    }

    /// time 之後的塊，舊的在前
    func blocks(after time: UInt64) -> [LiveLevelBlock] {
        var result = [LiveLevelBlock]()
        // 拿鎖之前就配置好，持鎖期間越短，回呼越不容易漏掉
        result.reserveCapacity(Self.slotCount)
        os_unfair_lock_lock(lock)
        for offset in 0..<Self.slotCount {
            let block = slots[(head + offset) % Self.slotCount]
            guard block.frames > 0, block.time > time else { continue }
            result.append(LiveLevelBlock(time: block.time, left: block.left, right: block.right, frames: Int(block.frames),
                                         sampleRate: block.sampleRate, isMixed: block.isMixed))
        }
        os_unfair_lock_unlock(lock)
        return result
    }

    func reset() {
        os_unfair_lock_lock(lock)
        for index in 0..<Self.slotCount { slots[index] = Block() }
        head = 0
        os_unfair_lock_unlock(lock)
    }
}

/// UI 讀取端
enum LiveLevelMeter {
    static let accumulator = LiveLevelAccumulator()
    /// tap 最近一次記錄的時間
    private static let tapTime = Atomic<UInt64>(0)
    private static let bridgeWait: UInt64 = 1_000_000_000

    /// tap 的 IO 回呼
    static func recordFromTap(left: Float, right: Float, frames: Int, sampleRate: Double, time: UInt64 = LiveLevelAccumulator.now()) {
        tapTime.store(time, ordering: .relaxed)
        accumulator.record(left: left, right: right, frames: frames, sampleRate: sampleRate, time: time)
    }

    /// 橋接的輔助程序送來的，time 是它量完的時間（uptime 各個程序共用）。同一段聲音只能記一次：tap 一秒內記過就用 tap 的。
    /// 比的是量到的時間，不是送到的時間：管線塞住時，tap 停下之前量的塊可能一秒後才送到
    static func recordFromBridge(left: Float, right: Float, frames: Int, sampleRate: Double, time: UInt64) {
        let tap = tapTime.load(ordering: .relaxed)
        guard frames > 0, tap == 0 || time > tap &+ bridgeWait else { return }
        accumulator.record(left: left, right: right, frames: frames, sampleRate: sampleRate, time: time, isMixed: true)
    }

    /// 取樣窗長度
    static let window: TimeInterval = 0.05
    /// tap 在 Bridge 與 DAC 的緩衝之前取樣，指針要延後這麼久才對得上聲音。
    /// 目前沒有現成的延遲數字可用，先設 0，實機聽感不同步時只要調這個常數（秒）
    static let outputLatency: TimeInterval = 0

    #if DEBUG
    private static let previewMode = ProcessInfo.processInfo.environment["LC_PREVIEW_VULIVE"]

    /// 像音樂一樣一直起伏的電平：每秒兩下鼓點，上面疊兩個慢的波動
    static func previewLevels(at time: TimeInterval) -> (left: Float, right: Float) {
        let beat = exp(-6 * (time * 2).truncatingRemainder(dividingBy: 1))
        func level(_ phase: Double) -> Float { Float(0.07 + 0.09 * beat + 0.03 * sin(time * 2.3 + phase) + 0.02 * sin(time * 7.1 + phase * 2)) }
        return (level(0), level(1.3))
    }
    #endif

    static func levels(at now: UInt64 = LiveLevelAccumulator.now()) -> (left: Float, right: Float) {
        #if DEBUG
        if let mode = previewMode { return mode == "moving" ? previewLevels(at: Double(now) / 1e9) : (0.17, 0.12) }
        #endif
        return accumulator.rms(at: now, window: window, delay: outputLatency)
    }
}
