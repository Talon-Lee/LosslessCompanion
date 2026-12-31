//
//  OutputRouting.swift
//  LosslessCompanion
//
//  獨佔 DAC 時 macOS 會把預設輸出移到內建喇叭，放開後才移回來。這段期間的預設輸出
//  不代表使用者的選擇，直接採用的話，下一段播放會跑到喇叭，音樂庫也會用喇叭的規格過濾。
//
//  Apple Music 的聲音一律從系統的預設輸出出來。串流要從設定裡選的 DAC 出來，只能在串流期間接管預設輸出，
//  停下來再還給使用者。使用者中途換了輸出時記下新的選擇，聲音仍然留在 DAC。
//

import CoreAudio
import Foundation

/// 記住真正的輸出裝置，規則獨立出來才能測試
struct OutputMemory {
    private(set) var defaultUID: String?

    init(defaultUID: String?) {
        self.defaultUID = defaultUID
    }

    /// 回傳 true 代表裝置真的換了
    mutating func defaultChanged(to uid: String?, isExclusive: Bool) -> Bool {
        guard !isExclusive, let uid, uid != defaultUID else { return false }
        defaultUID = uid
        return true
    }

    func resolve(selected: String?, exists: (String) -> Bool) -> String? {
        if let selected, exists(selected) { return selected }
        return defaultUID
    }
}

/// 串流需要預設輸出停在哪裡
enum StreamOutputNeed: Equatable {
    case hold(String)
    /// 維持現狀：暫停中，或橋接正在開關
    case keep
    /// 還給使用者
    case release
}

/// 決定要不要接管預設輸出的條件
struct StreamOutputSituation: Equatable {
    enum Playback { case stopped, paused, playing }
    enum Bridge { case off, changing, running }

    var playback = Playback.stopped
    var bridge = Bridge.off
    /// 設定裡選的 DAC。跟隨系統預設，或裝置沒接上時是 nil
    var selectedUID: String?

    var need: StreamOutputNeed {
        switch (playback, bridge) {
        case (_, .changing), (.paused, _): return .keep
        case (.playing, .running): return .hold(StreamBridgeConstants.bridgeUID)
        case (.playing, .off): return selectedUID.map(StreamOutputNeed.hold) ?? .release
        // 這裡沒在串流時不搶輸出；橋接結束時輔助程序自己會還原
        case (.stopped, .running): return .keep
        case (.stopped, .off): return .release
        }
    }
}

/// 串流期間接管預設輸出的規則。輸出被換走時搶回來，但有次數上限，不和使用者或別的 App 沒完沒了地互搶
struct OutputHold: Equatable {
    static let claimLimit = 3
    static let claimWindow: TimeInterval = 30

    enum Step: Equatable {
        case none
        case set(String)
        /// 改回使用者自己選的裝置
        case restore
        /// 搶太多次，放棄接管
        case yield
    }

    private(set) var targetUID: String?
    private(set) var yieldedUID: String?
    private var claims = [TimeInterval]()

    mutating func step(_ need: StreamOutputNeed, current: String?, now: TimeInterval, exists: (String) -> Bool) -> Step {
        // DAC 拔掉了：不硬搶，macOS 挑的裝置也不是使用者選的
        if let targetUID, !exists(targetUID) {
            end()
            return .restore
        }
        switch need {
        case .hold(let uid):
            guard uid != yieldedUID else { return .none }
            yieldedUID = nil
            guard uid == targetUID else {
                targetUID = uid
                claims.removeAll()
                return current == uid ? .none : .set(uid)
            }
            guard current != uid else { return .none }
            claims.removeAll { now - $0 >= Self.claimWindow }
            guard claims.count < Self.claimLimit else {
                end()
                yieldedUID = uid
                return .yield
            }
            claims.append(now)
            return .set(uid)
        case .keep:
            // 暫停時使用者換了輸出就照他的，接回播放時再接管
            if current != targetUID { targetUID = nil }
            return .none
        case .release:
            let isHolding = targetUID != nil && current == targetUID
            end()
            return isHolding ? .restore : .none
        }
    }

    /// 使用者又按了播放，先前放棄的再試一次
    mutating func forgiveYield() {
        yieldedUID = nil
    }

    private mutating func end() {
        targetUID = nil
        yieldedUID = nil
        claims.removeAll()
    }
}

/// 系統的預設輸出，測試時換成假的
struct SystemOutput {
    var defaultUID: () -> String?
    var setDefault: (String) -> Void
    var exists: (String) -> Bool
    /// 使用者選的裝置也不在時的最後選擇
    var fallbackUID: () -> String?

    static let live = SystemOutput(defaultUID: AudioDeviceLookup.defaultOutputUID,
                                   setDefault: { AudioDeviceLookup.setDefaultOutput(uid: $0) },
                                   exists: { AudioDeviceLookup.device(forUID: $0) != nil },
                                   fallbackUID: AudioDeviceLookup.fallbackOutputUID)
}

final class OutputRouting {
    /// 主執行緒回呼
    var onDeviceChanged: (() -> Void)?
    /// 使用者換了輸出，橋接結束時要還原成這一台。主執行緒回呼
    var onUserChoice: ((String?) -> Void)?
    /// 接管的狀態變了，主執行緒回呼
    var onHoldChanged: (() -> Void)?
    /// 橋接開著，系統輸出卻被換到別台。主執行緒回呼
    var onBridgeLeft: (() -> Void)?

    /// 主執行緒讀取
    var situation: () -> StreamOutputSituation = { StreamOutputSituation() }
    /// 換輸出撞上 Music 正在啟動輸出時，它有機率卡死，要等輸出跑起來。nil 代表查不到
    var isMusicOutputRunning: () -> Bool? = { nil }
    /// 本地獨佔中，預設輸出是 macOS 移走的
    var isExclusive: () -> Bool = { BitPerfectClient.isExclusive }

    /// 上次接管到一半就被強制結束時，下次啟動靠它還原
    private struct Record: Codable, Equatable {
        var userUID: String?
        var heldUID: String
    }

    static let recordKey = "heldSystemOutput"
    private static let bridgeUID = StreamBridgeConstants.bridgeUID
    /// 使用者在選單裡換輸出時會連續收到幾次通知
    private static let settleDelay: TimeInterval = 0.2
    private static let pollInterval: TimeInterval = 0.02
    private static let musicStartTimeout: TimeInterval = 3
    private static let setTimeout: TimeInterval = 1

    /// 設定裡選的裝置，跟隨系統預設時是 nil
    private let selection: () -> String?
    private let system: SystemOutput
    private let defaults: UserDefaults
    /// 本地獨佔開始前會在背景佇列還原，其他都在主執行緒
    private let lock = NSRecursiveLock()
    private var memory: OutputMemory
    private var hold = OutputHold()
    private var lastSeenUID: String?
    /// 剛由這裡設定、還沒收到通知的裝置
    private var expectedUID: String?
    private var unsettledUID: String?
    private(set) var isBridgeLeft = false
    /// 上次檢查時，輸出停在沒有人讀的 Bridge
    private var isStranded = false
    private var record: Record?
    private var claimTimer: DispatchSourceTimer?
    private var listener: AudioObjectPropertyListenerBlock?

    private static var defaultDeviceAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    init(selection: @escaping () -> String?, system: SystemOutput = .live, defaults: UserDefaults = .standard) {
        self.selection = selection
        self.system = system
        self.defaults = defaults
        let current = system.defaultUID()
        lastSeenUID = current
        memory = OutputMemory(defaultUID: current == Self.bridgeUID ? nil : current)
    }

    var currentUID: String? {
        lock.withLock { memory.resolve(selected: selection(), exists: system.exists) }
    }

    /// 使用者自己最後選的系統輸出，橋接結束時要還原成這一台
    var userUID: String? { lock.withLock { memory.defaultUID } }

    /// 設定裡選的裝置，沒選或沒接上時是 nil
    var selectedUID: String? { selection().flatMap { system.exists($0) ? $0 : nil } }

    var heldUID: String? { lock.withLock { hold.targetUID } }
    /// 搶不回輸出，已經放棄
    var hasYielded: Bool { lock.withLock { hold.yieldedUID != nil } }

    func startListening() {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.defaultDeviceChanged() }
        var address = Self.defaultDeviceAddress
        guard AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block) == noErr else { return }
        listener = block
    }

    // MARK: - 使用者的選擇

    func defaultDeviceChanged() {
        let uid = system.defaultUID()
        let bridge = situation().bridge
        let isBridgeChanging = bridge == .changing
        lock.lock()
        let isRepeated = uid == lastSeenUID
        let wasOnBridge = lastSeenUID == Self.bridgeUID
        lastSeenUID = uid
        let isOurs = uid != nil && uid == expectedUID
        if isOurs { expectedUID = nil }
        let isTargetGone = hold.targetUID.map { !system.exists($0) } ?? false
        // 橋接開關途中 macOS 也會因為 DAC 被獨佔而移走預設輸出；Bridge 從來不是使用者的選擇
        let isMoved = isExclusive() || isBridgeChanging || uid == Self.bridgeUID || isOurs || isTargetGone
        let isChanged = !isRepeated && memory.defaultChanged(to: uid, isExclusive: isMoved)
        if isChanged { saveRecord() }
        lock.unlock()

        if uid == Self.bridgeUID || bridge == .off { isBridgeLeft = false }
        // 換回原本就記著的那一台也算，所以不能只看 isChanged
        else if !isRepeated, wasOnBridge, !isMoved { isBridgeLeft = true }
        if isChanged {
            onUserChoice?(uid)
            onDeviceChanged?()
        }
        update()
        if isBridgeLeft { onBridgeLeft?() }
    }

    /// 本地獨佔期間換的輸出當下分不出是誰換的。都放開之後還停在別台，就當成使用者選的，之後才不會改回舊的那台。
    /// 只在另外選了 DAC 時採用：跟隨系統的人，播放裝置不能因為 macOS 還沒把輸出移回來就換掉。定期呼叫，連續兩次相同才算
    func settle() {
        let uid = system.defaultUID()
        let isFree = situation().bridge == .off && !isExclusive() && selectedUID != nil
        lock.lock()
        let isQuiet = isFree && hold.targetUID == nil
        guard isQuiet, let uid, uid != Self.bridgeUID, uid != memory.defaultUID, uid == unsettledUID else {
            unsettledUID = isQuiet && uid != memory.defaultUID ? uid : nil
            lock.unlock()
            return
        }
        unsettledUID = nil
        _ = memory.defaultChanged(to: uid, isExclusive: false)
        lock.unlock()
        onUserChoice?(uid)
        onDeviceChanged?()
    }

    /// 最後一道保險：橋接沒開、系統輸出卻是 Bridge，所有聲音都會不見，不管怎麼發生的都改回來。
    /// 定期呼叫，連續兩次才算，開關橋接途中不會誤判
    func rescueFromBridge() {
        let isUnread = situation().bridge == .off && !isExclusive() && system.defaultUID() == Self.bridgeUID
        defer { isStranded = isUnread && !isStranded }
        guard isUnread, isStranded else { return }
        lock.withLock {
            hold = OutputHold()
            restore()
            saveRecord()
        }
        onHoldChanged?()
    }

    // MARK: - 接管

    /// 依目前的狀況接管或還原，隨時可以重複呼叫
    func update() {
        let need = situation().need
        lock.lock()
        var next = hold
        let step = next.step(need, current: system.defaultUID(), now: now, exists: system.exists)
        // Music 正在播，換輸出要挑時機
        if case .set = step {
            lock.unlock()
            return claimWhenMusicIsReady()
        }
        let isChanged = next != hold
        hold = next
        perform(step)
        lock.unlock()
        cancelClaim()
        if isChanged { onHoldChanged?() }
    }

    /// Music 開始播之前先把輸出換好，換好才呼叫 start
    func prepareForStream(_ start: @escaping () -> Void) {
        cancelClaim()
        var situation = situation()
        situation.playback = .playing
        lock.lock()
        hold.forgiveYield()
        let step = hold.step(situation.need, current: system.defaultUID(), now: now, exists: system.exists)
        perform(step)
        lock.unlock()
        onHoldChanged?()
        guard case .set(let uid) = step else { return start() }
        wait(until: { [system] in system.defaultUID() == uid }, timeout: Self.setTimeout) { _ in start() }
    }

    /// 本地獨佔 DAC 之前、結束 App 之前還原，返回時已經改好。可以在背景佇列呼叫
    func releaseNow() {
        lock.lock()
        let step = hold.step(.release, current: system.defaultUID(), now: now, exists: system.exists)
        perform(step)
        let uid = memory.defaultUID
        lock.unlock()
        guard step == .restore, let uid, system.exists(uid) else { return }
        let deadline = Date().addingTimeInterval(Self.setTimeout)
        while system.defaultUID() != uid, Date() < deadline { usleep(10_000) }
    }

    /// 上次沒有正常結束時，預設輸出可能還停在 Bridge 或接管的 DAC
    func recover(fallback: String?) {
        let saved = defaults.data(forKey: Self.recordKey).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
        defaults.removeObject(forKey: Self.recordKey)
        let current = system.defaultUID()
        guard let current, current == Self.bridgeUID || current == saved?.heldUID else { return }
        lock.withLock {
            if let uid = [saved?.userUID, fallback].compactMap({ $0 }).first(where: { $0 != Self.bridgeUID && system.exists($0) }) {
                _ = memory.defaultChanged(to: uid, isExclusive: false)
            }
            restore()
        }
    }

    /// Music 現在實際往哪裡出聲。橋接中是它獨佔的 DAC
    func actualUID(bridgedTo dac: String?) -> String? {
        let uid = system.defaultUID()
        return uid == Self.bridgeUID ? dac ?? uid : uid
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func perform(_ step: OutputHold.Step) {
        switch step {
        case .set(let uid): set(uid)
        case .restore: restore()
        case .none, .yield: break
        }
        saveRecord()
    }

    private func set(_ uid: String) {
        guard system.defaultUID() != uid else { return }
        expectedUID = uid
        system.setDefault(uid)
    }

    private func restore() {
        let current = system.defaultUID()
        if let uid = memory.defaultUID, system.exists(uid) { return set(uid) }
        // 使用者選的那台也不在了：聲音已經在 macOS 挑的裝置上就跟著它，只有 Bridge 一定要換掉
        if current == Self.bridgeUID, let uid = system.fallbackUID() {
            _ = memory.defaultChanged(to: uid, isExclusive: false)
            set(uid)
        }
        else if current != Self.bridgeUID {
            _ = memory.defaultChanged(to: current, isExclusive: false)
        }
    }

    private func saveRecord() {
        let next = hold.targetUID.map { Record(userUID: memory.defaultUID, heldUID: $0) }
        guard next != record else { return }
        record = next
        if let next { defaults.set(try? JSONEncoder().encode(next), forKey: Self.recordKey) }
        else { defaults.removeObject(forKey: Self.recordKey) }
    }

    // MARK: - 等待時機

    private func claimWhenMusicIsReady() {
        guard claimTimer == nil else { return }
        let deadline = Date().addingTimeInterval(Self.settleDelay + Self.musicStartTimeout)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.settleDelay, repeating: Self.pollInterval)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            // 一直沒有輸出就先不換，下一次定期檢查再看
            guard self.isMusicOutputRunning() != false else {
                if Date() >= deadline { self.cancelClaim() }
                return
            }
            self.cancelClaim()
            self.claim()
        }
        claimTimer = timer
        timer.resume()
    }

    private func claim() {
        // 等 Music 的時候可能已經停播或換了裝置，重新判斷一次
        let need = situation().need
        lock.lock()
        let step = hold.step(need, current: system.defaultUID(), now: now, exists: system.exists)
        perform(step)
        lock.unlock()
        onHoldChanged?()
    }

    private func cancelClaim() {
        claimTimer?.cancel()
        claimTimer = nil
    }

    private func wait(until isDone: @escaping () -> Bool, timeout: TimeInterval, completion: @escaping (Bool) -> Void) {
        if isDone() { return completion(true) }
        let deadline = Date().addingTimeInterval(timeout)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.pollInterval, repeating: Self.pollInterval)
        // 計時器自己留著，做完才放掉
        timer.setEventHandler {
            let done = isDone()
            guard done || Date() >= deadline else { return }
            timer.cancel()
            completion(done)
        }
        timer.resume()
    }

    deinit {
        claimTimer?.cancel()
        guard let listener else { return }
        var address = Self.defaultDeviceAddress
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
    }
}
