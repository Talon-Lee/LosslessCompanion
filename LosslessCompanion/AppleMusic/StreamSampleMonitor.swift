//
//  StreamSampleMonitor.swift
//  LosslessCompanion
//
//  用 Core Audio tap 讀 Music 送往 DAC 的樣本，只計算，不儲存音訊。tap 不碰 DAC，也不改變 Music 的輸出。
//  DAC 換取樣率後 tap 的時鐘不會跟上，一定要整組重建；Music 會等裝置就緒，所以漏掉的只是驗證，不是聲音。
//

import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

protocol MusicTap: AnyObject {
    var sampleRate: Double { get }
    var musicPID: pid_t { get }
    var gaps: Int { get }
    /// 收到過不是 0 的樣本。沒有錄音權限時 tap 照樣運作，但全是 0
    var hasSound: Bool { get }
    func stop()
}

final class MusicProcessTap: MusicTap {
    enum Failure: Error {
        case musicNotRunning
        case coreAudio(OSStatus)
    }

    let sampleRate: Double
    let musicPID: pid_t

    private let ring: SampleRing
    private let gapCount = Atomic<Int>(0)
    private let soundFlag = Atomic<Bool>(false)
    private let ioQueue = DispatchQueue(label: "MusicProcessTap.io", qos: .userInteractive)
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioDeviceID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var nextSampleTime = -1.0

    var gaps: Int { gapCount.load(ordering: .relaxed) }
    var hasSound: Bool { soundFlag.load(ordering: .relaxed) }

    init(deviceUID: String, sampleRate: Double, ring: SampleRing) throws {
        self.sampleRate = sampleRate
        self.ring = ring
        guard let app = Self.musicApp, let process = Self.process(of: app.processIdentifier) else { throw Failure.musicNotRunning }
        musicPID = app.processIdentifier

        let tap = CATapDescription(processes: [process], deviceUID: deviceUID, stream: 0)
        tap.name = "LosslessCompanion"
        tap.isPrivate = true
        tap.muteBehavior = .unmuted
        try Self.check(AudioHardwareCreateProcessTap(tap, &tapID))

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "LosslessCompanion Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            // 開漂移補償就是重取樣，樣本會不一樣
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tap.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: false]],
        ]
        do {
            try Self.check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID))
            try Self.check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, ioQueue) { [weak self] _, input, time, _, _ in
                self?.receive(input, time: time)
            })
            try Self.check(AudioDeviceStart(aggregateID, procID))
        }
        catch {
            stop()
            throw error
        }
    }

    func stop() {
        if let procID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
            self.procID = nil
        }
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioDeviceID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    private func receive(_ list: UnsafePointer<AudioBufferList>, time: UnsafePointer<AudioTimeStamp>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        // VU 錶：只算平方和，不配置記憶體、不加阻塞鎖
        if let sums = LevelMath.sumsOfSquares(buffers) {
            if sums.left + sums.right > 0 { soundFlag.store(true, ordering: .relaxed) }
            // 從來沒有聲音就不記，讓橋接量到的電平代替
            if hasSound { LiveLevelMeter.recordFromTap(left: sums.left, right: sums.right, frames: sums.frames, sampleRate: sampleRate) }
        }

        // 樣本檢查只認得兩聲道交錯
        guard let buffer = buffers.first, buffer.mNumberChannels == 2, let data = buffer.mData else { return }
        let samples = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size

        let now = time.pointee.mSampleTime
        if nextSampleTime >= 0, abs(now - nextSampleTime) > 0.5 { gapCount.add(1, ordering: .relaxed) }
        nextSampleTime = now + Double(samples / 2)

        // 環形緩衝裝的是 Int32，這裡只借用它的位元
        if !ring.write(data.assumingMemoryBound(to: Int32.self), count: samples) {
            gapCount.add(1, ordering: .relaxed)
        }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw Failure.coreAudio(status) }
    }

    static var musicApp: NSRunningApplication? { MusicProcess.current }

    private static func process(of pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var pid = pid
        var process = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process)
        return status == noErr && process != kAudioObjectUnknown ? process : nil
    }
}

/// 每首歌留下區塊雜湊，同一首再播時比對。檔案只有雜湊，沒有音訊
final class StreamFingerprintStore {
    private struct Entry: Codable {
        let trackID: String
        let chunks: [UInt64]
    }

    private static let limit = 500

    private let url: URL
    private var entries: [Entry]

    init(url: URL = AppPaths.support.appendingPathComponent("stream-fingerprints-v1.json")) {
        self.url = url
        entries = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    func chunks(for trackID: String) -> [UInt64]? {
        entries.last { $0.trackID == trackID }?.chunks
    }

    func save(_ chunks: [UInt64], for trackID: String) {
        entries.removeAll { $0.trackID == trackID }
        entries.append(Entry(trackID: trackID, chunks: chunks))
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: url, options: .atomic)
    }
}

enum StreamSamplingState: Equatable {
    case off
    case waiting
    case lossy
    case running(StreamSampleReport)
}

/// Music 與音訊裝置的現況，測試時換成假的
struct StreamTapHost {
    var musicPID: () -> pid_t? = { MusicProcessTap.musicApp?.processIdentifier }
    var outputUIDs: () -> [String] = MusicAudioProcess.outputDeviceUIDs
    var isOutputRunning: () -> Bool? = MusicAudioProcess.isOutputRunning
    /// 裝置不在時是 nil
    var sampleRate: (String) -> Double? = { AudioDeviceLookup.device(forUID: $0).map(DeviceRate.nominal(of:)) }
    var makeTap: (String, Double, SampleRing) throws -> MusicTap = { try MusicProcessTap(deviceUID: $0, sampleRate: $1, ring: $2) }
    var tickInterval: DispatchTimeInterval = .milliseconds(100)
    var now: () -> Date = Date.init
}

final class StreamSampleMonitor {
    /// 主執行緒回呼
    var onState: ((StreamSamplingState) -> Void)?
    /// 聽不聽得到 Music，主執行緒回呼
    var onHearing: ((StreamHearing) -> Void)?
    /// 正在聽，或剛要開始聽
    var isListening: Bool { listening.load(ordering: .relaxed) }
    /// 正在聽的時候每個週期一次，在自己的佇列。沒有 tap 也要：橋接量到的電平一樣要收
    var onTick: (() -> Void)?

    private static let ringCapacity = 1 << 21
    private static let scratchSamples = 1 << 15
    /// 等不到無損規格就當成這首不檢查
    private static let formatTimeout: TimeInterval = 3
    /// 每這麼多次才看一次 Music 用哪台裝置，約一秒
    private static let deviceCheckTicks = 10
    /// 換歌時音樂還在流出，晚一點才收尾
    private static let finishDelay: TimeInterval = 0.4
    /// 換歌時 Music 會短暫停止，不值得重建 tap
    private static let stopDelay: TimeInterval = 3

    private let queue = DispatchQueue(label: "StreamSampleMonitor", qos: .utility)
    private let store: StreamFingerprintStore
    private let host: StreamTapHost
    private var ring: SampleRing?
    private var tap: MusicTap?
    private var timer: DispatchSourceTimer?
    private var pendingStop: DispatchWorkItem?
    /// 照設定應該出聲的裝置，和實際在聽的裝置
    private var expectedUID: String?
    private var tappedUID: String?
    private let listening = Atomic<Bool>(false)
    private var watch = HearingWatch()
    private var ticks = 0
    private var hasLoggedFailure = false

    private var analyzer: StreamSampleAnalyzer?
    private var analyzedFormat: StreamFormat?
    private var trackID: String?
    private var waitingSince: Date?
    private var discardsSamples = false
    private var sawLossy = false
    private var previousTail: TimeInterval?
    private var gapsAtStart = 0
    private var verifies = true

    init(store: StreamFingerprintStore = StreamFingerprintStore(), host: StreamTapHost = StreamTapHost()) {
        self.store = store
        self.host = host
    }

    /// verifies 為 false 時 tap 只供 VU 錶與波形使用：樣本直接丟棄，不分析、不回報狀態
    func start(deviceUID: String, verifies: Bool = true) {
        listening.store(true, ordering: .relaxed)
        queue.async { [self] in
            pendingStop?.cancel()
            pendingStop = nil
            if verifies != self.verifies {
                self.verifies = verifies
                if verifies {
                    // 重新開始驗證：下一個 beginTrack 要能生效
                    trackID = nil
                    discardsSamples = false
                }
                else {
                    analyzer = nil
                    trackID = nil
                    waitingSince = nil
                    discardsSamples = true
                    publish(.off)
                }
            }
            expectedUID = deviceUID
            // Music 重開後是新的程序，舊的 tap 收不到東西。一直聽不到的也重來，可能剛剛才允許錄音
            if targetUID != tappedUID || tap?.musicPID != host.musicPID() || watch.state == .silent { stopTap() }
            if tap == nil { startTap() }
            startTimer()
        }
    }

    /// 從系統設定回來時呼叫：剛允許錄音的話，要重建 tap 才收得到
    func retryIfSilent() {
        queue.async { [self] in
            guard timer != nil, watch.state == .silent else { return }
            stopTap()
            startTap()
        }
    }

    /// 獨佔開始前呼叫，回傳時 tap 已經拆掉
    func stop() {
        listening.store(false, ordering: .relaxed)
        queue.sync { [self] in
            pendingStop?.cancel()
            pendingStop = nil
            stopListening()
        }
    }

    private func stopListening() {
        finishTrack()
        timer?.cancel()
        timer = nil
        stopTap()
        publish(.off)
    }

    func stopSoon() {
        queue.async { [self] in
            guard pendingStop == nil else { return }
            analyzer?.beginSegment()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingStop = nil
                self.listening.store(false, ordering: .relaxed)
                self.stopListening()
            }
            pendingStop = work
            queue.asyncAfter(deadline: .now() + Self.stopDelay, execute: work)
        }
    }

    /// 換歌：規格還沒出來之前，樣本先留在環形緩衝裡
    func beginTrack(id: String?) {
        queue.async { [self] in
            guard verifies, id != trackID else { return }
            let finished = analyzer
            let finishedID = trackID
            analyzer = nil
            trackID = id
            waitingSince = Date()
            discardsSamples = false
            sawLossy = false
            publish(.waiting)
            if let finished {
                // 還留在緩衝裡的尾巴由下一首吸收，比對靠內容定位，不受影響
                queue.asyncAfter(deadline: .now() + Self.finishDelay) { [self] in finalize(finished, trackID: finishedID) }
            }
        }
    }

    func beginSegment() {
        queue.async { [self] in analyzer?.beginSegment() }
    }

    /// 開頭的 AAC 已經從頭重播，之後聽到的都是無損
    func lossyStartReplayed() {
        queue.async { [self] in
            sawLossy = false
            analyzer?.clearLossyStart()
        }
    }

    /// source 是對應的本地檔，已確認規格相同才傳入
    func setFormat(_ format: StreamFormat, reference: StreamReferenceState, makeSource: (() -> StreamReferenceSource?)?) {
        queue.async { [self] in
            guard verifies, analyzer == nil || analyzedFormat != format else { return }
            waitingSince = nil
            analyzer = nil
            guard format.isLossless else {
                discardsSamples = true
                sawLossy = true
                publish(.lossy)
                return
            }
            discardsSamples = false
            analyzedFormat = format
            let source = makeSource?()
            analyzer = StreamSampleAnalyzer(sampleRate: format.sampleRate, bitDepth: format.bitDepth,
                                            reference: source == nil && reference == .searching ? .none : reference, source: source,
                                            startedLossy: sawLossy)
            publishReport()
        }
    }

    private var targetUID: String? { TapTarget.uid(expected: expectedUID, actual: host.outputUIDs()) }

    /// 做不起來時由 tick 每秒再試：Music 剛打開時，系統還查不到它的音訊程序
    private func startTap() {
        guard let uid = targetUID, let rate = host.sampleRate(uid) else { return }
        let ring = self.ring ?? SampleRing(minimumCapacity: Self.ringCapacity)
        self.ring = ring
        do {
            tap = try host.makeTap(uid, rate, ring)
            tappedUID = uid
            hasLoggedFailure = false
        }
        catch {
            if !hasLoggedFailure { print("[StreamSampleMonitor] 無法建立 tap: \(error)") }
            hasLoggedFailure = true
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        ticks = 0
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + host.tickInterval, repeating: host.tickInterval)
        source.setEventHandler { [weak self] in self?.tick() }
        source.resume()
        timer = source
    }

    private func stopTap() {
        // 一直建不起來的也算聽不到，重試時不能重新計時
        if tap != nil { watch.restart() }
        tap?.stop()
        // 沒有聲音的 tap 什麼都沒記，裡面只有橋接量到的，波形可能還沒收
        if tap?.hasSound == true { LiveLevelMeter.accumulator.reset() }
        tap = nil
        tappedUID = nil
    }

    private func tick() {
        ticks += 1
        rebuildIfNeeded()
        if let waitingSince, Date().timeIntervalSince(waitingSince) >= Self.formatTimeout {
            self.waitingSince = nil
            discardsSamples = true
        }
        // 規格還沒到時讓樣本留在緩衝裡
        if analyzer != nil || discardsSamples { drain() }
        listen()
        onTick?()
    }

    private func listen() {
        guard ticks % Self.deviceCheckTicks == 0 else { return }
        let previous = watch.state
        watch.update(hasSound: tap?.hasSound == true, isOutputRunning: host.isOutputRunning(), at: host.now())
        let hearing = watch.state
        if hearing != previous { DispatchQueue.main.async { [weak self] in self?.onHearing?(hearing) } }
    }

    /// 取樣率變了，或 Music 改從別台出聲（換了輸出、橋接開關、搶不回所選的 DAC）
    private func rebuildIfNeeded() {
        let rate = tappedUID.flatMap(host.sampleRate)
        let isRateChanged = tap != nil && rate != nil && rate != tap?.sampleRate
        // Music 停下來的空檔查不到裝置，留在原本那台
        let isMoved = ticks % Self.deviceCheckTicks == 0
            && (tap == nil || TapTarget.uid(expected: tappedUID, actual: host.outputUIDs()) != tappedUID)
        guard isRateChanged || isMoved else { return }
        stopTap()
        analyzer?.markHeadUnreliable()
        startTap()
    }

    private func drain() {
        guard let ring else { return }
        var hadWindow = false
        let scratch = UnsafeMutablePointer<Int32>.allocate(capacity: Self.scratchSamples)
        defer { scratch.deallocate() }
        while true {
            let count = ring.read(into: scratch, count: Self.scratchSamples)
            guard count > 0 else { break }
            analyzer?.feed(UnsafeBufferPointer(start: UnsafeRawPointer(scratch).assumingMemoryBound(to: Float.self), count: count))
            hadWindow = true
        }
        if hadWindow, analyzer != nil { publishReport() }
    }

    private func finishTrack() {
        guard let finished = analyzer else { return }
        analyzer = nil
        finalize(finished, trackID: trackID)
        trackID = nil
    }

    private func finalize(_ finished: StreamSampleAnalyzer, trackID: String?) {
        previousTail = finished.finish()
        guard let trackID, finished.report.isUnchanged else { return }
        store.save(finished.fingerprint.chunks, for: trackID)
    }

    private func publishReport() {
        guard let analyzer else { return }
        var report = analyzer.report
        // tap 剛建立時的跳動不算中斷
        let gaps = tap?.gaps ?? gapsAtStart
        if report.checkedSeconds == 0 { gapsAtStart = gaps }
        report.gaps = max(0, gaps - gapsAtStart)
        report.previousMissingTail = previousTail
        if let trackID, let previous = store.chunks(for: trackID) {
            report.replay = StreamFingerprint.compare(previous, analyzer.fingerprint.chunks)
        }
        publish(.running(report))
    }

    private func publish(_ state: StreamSamplingState) {
        DispatchQueue.main.async { [weak self] in self?.onState?(state) }
    }
}
