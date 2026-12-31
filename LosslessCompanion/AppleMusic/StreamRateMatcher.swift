//
//  StreamRateMatcher.swift
//  LosslessCompanion
//
//  串流走系統音訊，能做的只有讓 DAC 跟上歌曲的取樣率，並補足位元深度（見 StreamFormatSwitch）。
//  LosslessSwitcher 正在執行時完全不動作，避免兩個 App 同時切換同一台 DAC。
//

import AppKit
import CoreAudio
import Foundation
import Synchronization

final class StreamRateMatcher {
    private let watcher = MusicFormatWatcher()
    private let deviceUID: () -> String?
    private var pendingSwitch: DispatchSourceTimer?
    private var formatSwitch: StreamFormatSwitch?
    /// 換不了位元深度的裝置，重新接上會拿到新的 ID，到時再試一次
    private var depthRefusingDevice: AudioDeviceID?
    private var switchingDevice: AudioDeviceID?
    private var switchWatch: DispatchSourceTimer?

    /// Music 遲遲沒有開始輸出時就放棄這次切換，下一次播放會重新判斷
    private static let outputStartTimeout: TimeInterval = 6
    private static let losslessSwitcherBundleID = "com.vincent-neo.LosslessSwitcher"

    /// 主執行緒回呼
    var onFormat: ((StreamFormat) -> Void)?
    var onPlaybackChanged: ((Bool) -> Void)?
    var onSignal: ((MusicLogSignal) -> Void)?
    var onTrackChanged: ((String?) -> Void)?
    /// DAC 換好取樣率或位元深度花的時間
    var onRateSwitched: ((TimeInterval) -> Void)?

    /// Hog 模式：串流經由 Bridge 橋接到獨佔的 DAC，換歌時改的是橋接的取樣率與格點
    var bridge: StreamBridgeClient?
    var usesBridge: () -> Bool = { false }
    private let bridgeQueue = DispatchQueue(label: "StreamRateMatcher.bridge", qos: .userInitiated)
    /// 本地獨佔要用 DAC 時暫停橋接，直到串流再次開始
    private let bridgeHeld = Atomic<Bool>(false)
    /// 要關橋接時加一，還在等相位鎖定的就不等了，DAC 才能馬上交還
    private let flowWait = Atomic<Int>(0)
    /// 排在 bridgeQueue 上還沒做完的開關，主執行緒讀寫
    private var pendingBridgeWork = 0
    private var isBridgeStopping = false

    /// 主執行緒讀取
    var bridgePhase: StreamOutputSituation.Bridge {
        pendingBridgeWork > 0 ? .changing : bridge?.phase ?? .off
    }
    /// 橋接開好、關好或失敗之後，主執行緒回呼
    var onBridgeSettled: (() -> Void)?

    var currentFormat: StreamFormat? { watcher.currentFormat }
    var currentTrackFormat: StreamFormat? { watcher.currentTrackFormat }
    var isMusicPlaying: Bool { watcher.isMusicPlaying }

    init(deviceUID: @escaping () -> String?) {
        self.deviceUID = deviceUID
    }

    func start() {
        watcher.onFormat = { [weak self] format in
            self?.onFormat?(format)
            self?.apply(format)
        }
        watcher.onPlaybackChanged = { [weak self] playing in self?.onPlaybackChanged?(playing) }
        watcher.onSignal = { [weak self] signal in self?.onSignal?(signal) }
        watcher.onTrackChanged = { [weak self] id in self?.onTrackChanged?(id) }
        watcher.start()
    }

    func stop() {
        switchGate.abandon()
        pendingSwitch?.cancel()
        pendingSwitch = nil
        endSwitch()
        watcher.stop()
    }

    /// 本地播放結束後 Music 若還在播，DAC 要跟回它的規格
    func reapply() {
        if !BitPerfectClient.isExclusive { bridgeHeld.store(false, ordering: .relaxed) }
        if watcher.isMusicPlaying, let format = watcher.currentFormat { apply(format) }
        else if watcher.isMusicPlaying { ensureBridge() }
    }

    // MARK: - Hog bridge

    /// Music 開始輸出前先把橋接開好，Music 一開始就輸出到 Bridge。
    /// 規格還不知道時先用上一首或 DAC 目前的取樣率，日誌出現後再調整。
    /// waitsForLock：剛開好的橋接前兩秒多只送靜音。歌已經載入時 Music 一接到指令就出聲，要等鎖定才能播，
    /// 否則會少掉一秒多；換別首時 Music 自己要載入，實測不會少
    func ensureBridge(waitsForLock: Bool = false, completion: (() -> Void)? = nil) {
        bridgeHeld.store(false, ordering: .relaxed)
        guard usesBridge(), let bridge, !BitPerfectClient.isExclusive, let uid = deviceUID(),
              let device = AudioDeviceLookup.device(forUID: uid),
              // 已經開好就不用動；正要關掉、開在別台 DAC 上，或停止時才認出規格而還沒換的不算
              !bridge.isRunning || isBridgeStopping || bridge.activeDeviceUID != uid || completion != nil && isRateOutdated(on: device) else {
            guard let completion else { return }
            guard waitsForLock, usesBridge(), let bridge, bridge.isRunning, !bridge.isReady, !BitPerfectClient.isExclusive else { return completion() }
            // 剛才為了上一首打開的橋接還沒鎖定
            let token = flowWait.load(ordering: .relaxed)
            bridgeQueue.async { [weak self] in
                self?.waitForFlow(token)
                DispatchQueue.main.async(execute: completion)
            }
            return
        }
        let format = watcher.currentFormat
        let rate = DeviceRate.closestSupported(to: format?.sampleRate ?? DeviceRate.nominal(of: device), device: device)
            ?? DeviceRate.nominal(of: device)
        configureBridge(uid: uid, rate: rate, bits: Self.gridBits(format), since: Date(), waitsForLock: waitsForLock, completion: completion)
    }

    /// Music 沒在播，橋接也沒在換，取樣率卻和最近認出的規格不同
    private func isRateOutdated(on device: AudioDeviceID) -> Bool {
        guard !watcher.isMusicPlaying, !switchGate.isBusy, pendingBridgeWork == 0, let format = watcher.currentFormat,
              let configured = bridge?.configuredRate else { return false }
        return DeviceRate.closestSupported(to: format.sampleRate, device: device).map { $0 != configured } ?? false
    }

    /// 本地獨佔開始前呼叫，返回時 DAC 已交還。會等排隊中的設定做完，避免它在交還後又把橋接開起來
    func stopBridgeForExclusive() {
        bridgeHeld.store(true, ordering: .relaxed)
        flowWait.add(1, ordering: .relaxed)
        bridgeQueue.sync { bridge?.stop() }
    }

    /// 閒置或結束時交還 DAC。uid：預設輸出改交給這一台，而不是還給使用者
    func stopBridge(wait: Bool = false, handingDefaultTo uid: String? = nil) {
        guard let bridge else { return }
        flowWait.add(1, ordering: .relaxed)
        if wait { return bridgeQueue.sync { bridge.stop() } }
        guard bridge.isRunning || pendingBridgeWork > 0 else { return }
        isBridgeStopping = true
        pendingBridgeWork += 1
        bridgeQueue.async { [weak self] in
            bridge.stop(handingDefaultTo: uid)
            DispatchQueue.main.async {
                self?.isBridgeStopping = false
                self?.bridgeWorkDone()
            }
        }
    }

    /// 設定裡換了輸出裝置：播放中就把橋接與取樣率換過去，沒在播就先交還原本的 DAC
    func outputDeviceChanged() {
        if watcher.isMusicPlaying { reapply() }
        else if let active = bridge?.activeDeviceUID, active != deviceUID() { stopBridge() }
    }

    private func bridgeWorkDone() {
        pendingBridgeWork -= 1
        onBridgeSettled?()
    }

    /// 有損或不知道位元深度時四捨五入到 24-bit，對 Float32 來說等於原樣
    static func gridBits(_ format: StreamFormat?) -> Int {
        guard let format, format.isLossless, format.bitDepth > 0 else { return 24 }
        return min(format.bitDepth, 24)
    }

    private func applyBridge(_ format: StreamFormat) {
        guard let bridge, !BitPerfectClient.isExclusive, !bridgeHeld.load(ordering: .relaxed),
              let uid = deviceUID(), let device = AudioDeviceLookup.device(forUID: uid),
              let rate = DeviceRate.closestSupported(to: format.sampleRate, device: device) else { return }
        let bits = Self.gridBits(format)
        let target = RateSwitchTarget(deviceUID: uid, rate: rate, bits: bits)
        if bridge.isConfigured(deviceUID: uid, rate: rate, bits: bits) {
            // 切換途中來的規格若剛好回到目前設定：還沒暫停就取消，已經暫停就交給 finish 重新比對
            switch switchGate.phase {
            case .waitingForOutput:
                switchGate.abandon()
                bridge.setMuted(false)
            case .inProgress:
                _ = switchGate.request(target)
            case .idle:
                break
            }
            return
        }

        // 只改格點或橋接還沒開：沒有東西會被吃掉，直接設定
        if !bridge.isRunning || bridge.configuredRate == rate {
            configureBridge(uid: uid, rate: rate, bits: bits, since: Date())
            return
        }
        switch switchGate.request(target) {
        case .begin, .retarget: waitForOutput(then: target)
        case .queued: break
        }
    }

    /// 換取樣率：Music 已經在往舊取樣率的橋接輸出，要先讓它停下來，橋接重設好再從頭播。
    /// 1. 立刻讓 DAC 靜音（舊取樣率的片段不該被聽到）
    /// 2. 等 Music 的輸出跑起來（輸出啟動中切換 Music 有機率卡死），再暫停它
    /// 3. 重設橋接並等相位鎖定、緩衝流動
    /// 4. 位置還在開頭附近就倒回 0，繼續播放
    private func waitForOutput(then target: RateSwitchTarget) {
        pendingSwitch?.cancel()
        pendingSwitch = nil
        bridge?.setMuted(true)
        let detected = Date()
        let deadline = detected.addingTimeInterval(RateSwitchTiming.outputStartTimeout)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(5))
        timer.setEventHandler { [weak self, weak timer] in
            guard let self else { return }
            if self.isStreamEnding() {
                timer?.cancel()
                self.pendingSwitch = nil
                self.switchGate.abandon()
                self.bridge?.setMuted(false)
            }
            else if MusicAudioProcess.isOutputRunning() != false {
                timer?.cancel()
                self.pendingSwitch = nil
                guard let current = self.switchGate.outputStarted() else { return }
                self.holdAndReconfigure(current, since: detected)
            }
            else if Date() >= deadline {
                timer?.cancel()
                self.pendingSwitch = nil
                self.switchGate.abandon()
                self.bridge?.setMuted(false)
            }
        }
        pendingSwitch = timer
        timer.resume()
    }

    private func holdAndReconfigure(_ target: RateSwitchTarget, since start: Date) {
        onSwitchHold?(true)
        let reconfigure = { [weak self] in
            guard let self, let bridge = self.bridge else { return }
            let token = self.flowWait.load(ordering: .relaxed)
            self.bridgeQueue.async {
                var failure: Error?
                var aborted = self.bridgeHeld.load(ordering: .relaxed) || BitPerfectClient.isExclusive
                if !aborted {
                    do {
                        try bridge.configure(deviceUID: target.deviceUID, rate: target.rate, sourceBits: target.bits)
                        self.waitForFlow(token)
                    }
                    catch { failure = error }
                    aborted = failure != nil || self.bridgeHeld.load(ordering: .relaxed) || BitPerfectClient.isExclusive
                }
                DispatchQueue.main.async { self.finishSwitch(aborted: aborted, failure: failure, since: start) }
            }
        }
        if let holdMusic { holdMusic(reconfigure) }
        else { reconfigure() }
    }

    private func finishSwitch(aborted: Bool, failure: Error?, since start: Date) {
        let elapsed = Date().timeIntervalSince(start)
        let done = { [weak self] in
            guard let self else { return }
            self.onSwitchHold?(false)
            let bridge = self.bridge
            if let next = self.switchGate.finish(isConfigured: { bridge?.isConfigured(deviceUID: $0.deviceUID, rate: $0.rate, bits: $0.bits) ?? true }) {
                self.waitForOutput(then: next)
            }
        }
        if let failure { onBridgeFailed?(failure.localizedDescription) }
        else if !aborted { onRateSwitched?(elapsed) }
        if !aborted, let releaseMusic { releaseMusic(done) }
        else { done() }
    }

    /// 剛在這裡按了停止，Music 正要停下來。這時才認出的規格不用換：換取樣率要先暫停再接回 Music，會讓它又播起來
    var isStreamEnding: () -> Bool = { false }

    /// 橋接切換期間 Music 被暫停，由 App 決定是否真的接回（使用者可能在這段時間按了暫停）
    var holdMusic: ((@escaping () -> Void) -> Void)?
    var releaseMusic: ((@escaping () -> Void) -> Void)?
    var onSwitchHold: ((Bool) -> Void)?
    private var switchGate = RateSwitchGate()

    private func configureBridge(uid: String, rate: Double, bits: Int, since start: Date, waitsForLock: Bool = false,
                                 completion: (() -> Void)? = nil) {
        guard let bridge else {
            completion?()
            return
        }
        pendingBridgeWork += 1
        isBridgeStopping = false
        let token = flowWait.load(ordering: .relaxed)
        bridgeQueue.async { [weak self] in
            guard let self, !self.bridgeHeld.load(ordering: .relaxed), !BitPerfectClient.isExclusive else {
                DispatchQueue.main.async {
                    self?.bridgeWorkDone()
                    completion?()
                }
                return
            }
            let wasRate = bridge.configuredRate
            var failure: Error?
            do { try bridge.configure(deviceUID: uid, rate: rate, sourceBits: bits) }
            catch { failure = error }
            let elapsed = Date().timeIntervalSince(start)
            if failure == nil, waitsForLock { self.waitForFlow(token) }
            DispatchQueue.main.async {
                if failure == nil, wasRate != rate { self.onRateSwitched?(elapsed) }
                if let failure { self.onBridgeFailed?(failure.localizedDescription) }
                self.bridgeWorkDone()
                completion?()
            }
        }
    }

    /// 在 bridgeQueue 上呼叫。token 是排進佇列時的 flowWait
    private func waitForFlow(_ token: Int) {
        _ = bridge?.waitUntilFlowing(timeout: RateSwitchTiming.flowTimeout) { self.flowWait.load(ordering: .relaxed) != token }
    }

    /// 橋接開不起來時通知 App，主執行緒回呼
    var onBridgeFailed: ((String) -> Void)?

    static var isLosslessSwitcherRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: losslessSwitcherBundleID).isEmpty
    }

    private func apply(_ format: StreamFormat) {
        guard !isStreamEnding() else { return }
        pendingSwitch?.cancel()
        pendingSwitch = nil
        if usesBridge() {
            endSwitch()
            return applyBridge(format)
        }
        guard !Self.isLosslessSwitcherRunning, !BitPerfectClient.isExclusive,
              let uid = deviceUID(), let device = AudioDeviceLookup.device(forUID: uid),
              let rate = DeviceRate.closestSupported(to: format.sampleRate, device: device) else { return endSwitch() }
        let next = StreamFormatSwitch(song: format, rate: rate, device: HALStreamOutput(device: device),
                                      raisesDepth: device != depthRefusingDevice)
        // 正在換成同樣的規格就讓它換完
        if let formatSwitch, switchingDevice == device, formatSwitch.song == format, formatSwitch.rate == rate { return }
        endSwitch()
        guard next.isNeeded else { return }

        // 切換撞上 Music 正在啟動輸出時，Music 有機率卡死到重開為止，所以一定等它的輸出跑起來才切。
        // 此時歌曲才剛開始，Music 會等裝置就緒再繼續，開頭不會被切掉
        let deadline = Date().addingTimeInterval(Self.outputStartTimeout)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(5))
        timer.setEventHandler { [weak self, weak timer] in
            guard let self else { return }
            if MusicAudioProcess.isOutputRunning() != false {
                timer?.cancel()
                self.pendingSwitch = nil
                guard !BitPerfectClient.isExclusive, !Self.isLosslessSwitcherRunning else { return }
                self.run(next, on: device)
            }
            else if Date() >= deadline {
                timer?.cancel()
                self.pendingSwitch = nil
            }
        }
        pendingSwitch = timer
        timer.resume()
    }

    private func run(_ formatSwitch: StreamFormatSwitch, on device: AudioDeviceID) {
        let start = Date()
        self.formatSwitch = formatSwitch
        switchingDevice = device
        formatSwitch.begin(at: start)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(5))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            // 本地播放接手後 DAC 就不歸這裡管
            guard !BitPerfectClient.isExclusive else { return self.endSwitch() }
            let now = Date()
            let state = formatSwitch.advance(at: now)
            if state == .inProgress { return }
            if formatSwitch.isDepthRefused { self.depthRefusingDevice = device }
            self.endSwitch()
            if state == .switched { self.onRateSwitched?(now.timeIntervalSince(start)) }
        }
        switchWatch = timer
        timer.resume()
    }

    private func endSwitch() {
        switchWatch?.cancel()
        switchWatch = nil
        formatSwitch = nil
        switchingDevice = nil
    }
}

enum DeviceRate {
    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    static func nominal(of device: AudioDeviceID) -> Double {
        var address = address(kAudioDevicePropertyNominalSampleRate)
        var rate = 0.0
        var size = UInt32(MemoryLayout<Double>.size)
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate)
        return rate
    }

    static func set(_ rate: Double, device: AudioDeviceID) {
        var address = address(kAudioDevicePropertyNominalSampleRate)
        var value = rate
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Double>.size), &value)
    }

    static func closestSupported(to rate: Double, device: AudioDeviceID) -> Double? {
        var address = address(kAudioDevicePropertyAvailableNominalSampleRates)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return nil }
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &ranges) == noErr else { return nil }
        return ranges.map(\.mMinimum).min { abs($0 - rate) < abs($1 - rate) }
    }
}

/// 列出可選擇的輸出裝置
struct OutputDeviceInfo: Identifiable, Hashable {
    let uid: String
    let name: String

    var id: String { uid }

    static func all() -> [OutputDeviceInfo] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices) == noErr else { return [] }

        return devices.compactMap { device in
            guard hasOutput(device), let uid = AudioDeviceLookup.uid(of: device) else { return nil }
            return OutputDeviceInfo(uid: uid, name: name(of: device))
        }
    }

    static func name(uid: String) -> String? {
        AudioDeviceLookup.device(forUID: uid).map(name(of:))
    }

    private static func hasOutput(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: kAudioObjectPropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func name(of device: AudioDeviceID) -> String {
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr,
              let name else { return String(localized: "未知裝置") }
        return name.takeRetainedValue() as String
    }
}
