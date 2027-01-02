//
//  PlaybackStressTests.swift
//  LosslessCompanionTests
//
//  隨機操作：假的 Music 與引擎照真的節奏回應，會慢、會漏、會重複、順序會亂，操作也隨時插進來。
//  每個種子都可以重跑。失敗時印出種子與最後的經過；LC_STRESS_SEED 只跑一個種子，LC_STRESS_COUNT 改變數量。
//

import Combine
import XCTest
@testable import LosslessCompanion

private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

/// 假的時間與亂數，兩個傳輸層與播放器共用
private final class World {
    private(set) var seconds: TimeInterval = 0
    private var pending = [(date: TimeInterval, id: Int, work: () -> Void)]()
    private var lastID = 0
    var random: SeededRandom
    private(set) var trace = [String]()

    init(seed: UInt64) { random = SeededRandom(seed: seed) }

    var date: Date { Date(timeIntervalSince1970: 1_000 + seconds) }
    var pendingCount: Int { pending.count }

    func chance(_ probability: Double) -> Bool { Double.random(in: 0..<1, using: &random) < probability }
    func pick(_ range: ClosedRange<Double>) -> Double { Double.random(in: range, using: &random) }
    func pick(_ range: Range<Int>) -> Int { Int.random(in: range, using: &random) }

    @discardableResult
    func after(_ delay: TimeInterval, _ work: @escaping () -> Void) -> () -> Void {
        lastID += 1
        let id = lastID
        pending.append((seconds + max(0, delay), id, work))
        return { [weak self] in self?.pending.removeAll { $0.id == id } }
    }

    func run(until end: TimeInterval, _ check: () -> Void) {
        while let next = pending.indices.filter({ pending[$0].date <= end }).min(by: { (pending[$0].date, pending[$0].id) < (pending[$1].date, pending[$1].id) }) {
            let job = pending.remove(at: next)
            seconds = max(seconds, job.date)
            job.work()
            check()
        }
        seconds = end
    }

    func note(_ text: @autoclosure () -> String) {
        trace.append(String(format: "%8.2f  ", seconds) + text())
        if trace.count > 400 { trace.removeFirst(200) }
    }
}

/// 不可靠的程度
private struct Faults {
    var missing = 0.0, repeated = 0.0, unnamed = 0.0, disordered = 0.0
    var failedPlay = 0.0, ignoredPlay = 0.0, unreadable = 0.0, interrupted = 0.0, slow = 0.0

    static let none = Faults()
    /// 平常就會遇到的：通知沒帶歌曲、重複、指令失敗
    static let usual = Faults(repeated: 0.15, unnamed: 0.2, failedPlay: 0.02, ignoredPlay: 0.01, unreadable: 0.04, interrupted: 0.0005, slow: 0.05)
    static let heavy = Faults(missing: 0.08, repeated: 0.3, unnamed: 0.5, disordered: 0.15, failedPlay: 0.08, ignoredPlay: 0.05,
                              unreadable: 0.2, interrupted: 0.002, slow: 0.15)
}

// MARK: - Music

/// 指令一個接一個做；通知另外送，會晚到。欄位和 AppleMusicTransport 一樣分成「Music 實際的狀態」與「App 知道的狀態」
private final class SimulatedMusic: StreamTransport {
    enum State { case playing, paused, stopped }

    var onEvent: ((StreamEvent) -> Void)?
    var onProgress: ((TimeInterval, String?) -> Void)?
    private(set) var progressAge: TimeInterval = 0
    /// App 從通知知道的狀態
    private(set) var knownState: State?
    var isStopped: Bool { knownState == .stopped }

    let world: World
    var faults: Faults
    var durations: [String: Double]
    private(set) var state = State.stopped
    private(set) var track: String?
    private var anchor = (position: 0.0, time: 0.0)
    /// 還在載入：位置停在原地
    private var loadingUntil = 0.0
    /// 位置或歌曲上一次不連續的時間
    private(set) var changedAt = -100.0
    private(set) var soundStartedByApp = false
    private(set) var draggedAt = -100.0

    private var busyUntil = 0.0
    private var playRequest = 0
    /// 和 AppleMusicTransport 一樣：跳之前就問的位置不算數
    private static let dropsOldAnswers = true
    private static let trustsPositions = true
    private var lastAnswer: (position: Double, read: Double, isAdvancing: Bool)?
    private var seekRequest = 0
    private var soughtPosition = 0.0
    private var deliveredAt = 0.0
    /// App 最後一次收到位置時，那個答案是幾時讀的
    private(set) var answeredAt = -100.0
    /// 最近三次的答案：讀的時間與位置
    private(set) var answers = [(read: Double, position: Double)]()
    /// App 暫停時照樣問，但是不看答案
    var isHeard: () -> Bool = { true }
    private var polling = false
    private var cancelPoll: (() -> Void)?
    private var cancelEnd: (() -> Void)?
    private var extra = 0
    private var pauses = 0

    init(world: World, faults: Faults, durations: [String: Double]) {
        self.world = world
        self.faults = faults
        self.durations = durations
    }

    var position: Double {
        let moving = state == .playing ? max(0, world.seconds - max(anchor.time, loadingUntil)) : 0
        return anchor.position + moving
    }
    var isSounding: Bool { state == .playing && world.seconds >= loadingUntil }

    // MARK: Music 本身

    private func set(_ state: State, track: String?, position: Double, load: Double = 0) {
        if track != self.track || state != self.state || abs(position - self.position) > 0.01 { changedAt = world.seconds }
        self.state = state
        self.track = track
        anchor = (position, world.seconds)
        loadingUntil = world.seconds + load
        if load > 0 { changedAt = world.seconds + load }
        armEnd()
    }

    private func armEnd() {
        cancelEnd?()
        cancelEnd = nil
        guard state == .playing, let track, let duration = durations[track], duration > 0 else { return }
        let left = duration - position + max(0, loadingUntil - world.seconds)
        cancelEnd = world.after(left) { [self] in
            world.note("Music: \(track) 播完")
            if world.chance(0.7) { playExtra() }
            else {
                set(.stopped, track: nil, position: 0)
                notify()
            }
        }
    }

    /// 自動播放或使用者在 Music 點的別首
    private func playExtra() {
        extra += 1
        let id = String(format: "E%015X", extra % 9)
        durations[id] = Double(15 + extra % 5 * 10)
        soundStartedByApp = false
        set(.playing, track: id, position: 0, load: world.pick(0.1...0.8))
        notify()
    }

    private func notify() {
        let state = state, track = track
        if world.chance(faults.missing) { return world.note("（漏掉通知 \(state)）") }
        let event: StreamEvent
        let id = world.chance(faults.unnamed) ? nil : track
        switch state {
        case .playing: event = .playing(trackID: id)
        case .paused: event = .paused(trackID: id)
        case .stopped: event = .stopped
        }
        let delay = world.chance(faults.disordered) ? world.pick(0.5...2.5) : 0.03
        for copy in 0..<(world.chance(faults.repeated) ? 2 : 1) {
            world.after(delay + Double(copy) * 0.02) { [self] in
                knownState = state
                world.note("通知 \(event)")
                onEvent?(event)
                if id == nil, state != .stopped, polling { poll() }
            }
        }
    }

    // MARK: 使用者在 Music 裡的操作

    func userPlaysAnother() {
        world.note("使用者在 Music 點了別首")
        playExtra()
    }
    func userTogglesPause() {
        guard state != .stopped else { return }
        world.note("使用者在 Music 按了暫停或播放")
        soundStartedByApp = false
        set(state == .playing ? .paused : .playing, track: track, position: position)
        notify()
    }
    func userDrags() {
        guard let track, let duration = durations[track], duration > 0, state != .stopped else { return }
        set(state, track: track, position: world.pick(0...duration * 0.9))
        draggedAt = world.seconds
        world.note("使用者在 Music 拖到 \(position)")
    }
    func quit() {
        world.note("Music 結束")
        playRequest += 1
        set(.stopped, track: nil, position: 0)
        knownState = .stopped
        onEvent?(.stopped)
    }
    /// 換取樣率的橋接暫停與接回，不是使用者按的
    func bridge(pauses: Bool) {
        guard state == (pauses ? .playing : .paused) else { return }
        set(pauses ? .paused : .playing, track: track, position: position)
        notify()
    }

    // MARK: App 的指令

    private func command(cost: ClosedRange<Double>, _ work: @escaping () -> Void) {
        let slow = world.chance(faults.slow) ? world.pick(1...4) : 0
        busyUntil = max(busyUntil, world.seconds) + world.pick(cost) + slow
        world.after(busyUntil - world.seconds, work)
    }

    func play(_ reference: StreamReference, completion: @escaping (Error?) -> Void) {
        playRequest += 1
        let request = playRequest
        world.note("→ Music 播放 \(reference.trackID)")
        // Hog 模式先開橋接
        world.after(world.pick(0...1)) { [self] in
            guard playRequest == request else { return }
            command(cost: 0.05...0.4) { [self] in
                if world.chance(faults.failedPlay) { return completion(MusicScriptError.failed(-1, "測試")) }
                completion(nil)
                if world.chance(faults.ignoredPlay) { return world.note("Music 沒有理會播放指令") }
                // 有時候先把舊歌接著播完一段才換
                world.after(world.chance(0.15) ? world.pick(1...3.4) : world.pick(0...0.3)) { [self] in
                    guard playRequest == request else { return }
                    soundStartedByApp = true
                    set(.playing, track: reference.trackID, position: 0, load: world.pick(0.1...1.5))
                    world.note("Music 換到 \(reference.trackID)")
                    notify()
                }
            }
        }
    }

    func resume() {
        let request = playRequest
        command(cost: 0.03...0.2) { [self] in
            guard playRequest == request, state == .paused else { return }
            soundStartedByApp = true
            set(.playing, track: track, position: position)
            notify()
        }
    }

    func cancelPendingPlay() { playRequest += 1 }

    func pauseIfPlaying(completion: @escaping () -> Void) {
        // 和 AppleMusicTransport 一樣：以為停著，問到的位置卻在往前走，就照樣送
        let isHeardPlaying = Self.trustsPositions && (lastAnswer.map { $0.isAdvancing && world.seconds - $0.read < 3 } ?? false)
        guard knownState == .playing || isHeardPlaying || (knownState == nil && state == .playing) else { return completion() }
        world.after(world.chance(faults.slow) ? world.pick(1...4) : world.pick(0.03...0.3)) { [self] in
            guard state == .playing else { return }
            pauses += 1
            guard pauses % 2 == 0 else {
                set(.paused, track: track, position: position)
                return notify()
            }
            // 停下來時常常先回報一次播放，再回報暫停
            notify()
            world.after(0.1) { [self] in
                guard state == .playing else { return }
                set(.paused, track: track, position: position)
                notify()
            }
        }
        let deadline = world.seconds + 6
        func check() {
            if knownState != .playing || world.seconds >= deadline { completion() }
            else { world.after(0.05, check) }
        }
        check()
    }

    func seek(to seconds: TimeInterval) {
        seekRequest += 1
        soughtPosition = seconds
        world.note("→ Music 跳到 \(seconds)")
        command(cost: 0.03...0.15) { [self] in
            guard state != .stopped, let track else { return }
            // 位置不會超過歌曲長度：跳的時候可能已經換成比較短的歌
            let seconds = durations[track].map { $0 > 0 ? min(seconds, $0) : seconds } ?? seconds
            set(state, track: track, position: seconds, load: state == .playing ? world.pick(0...0.4) : 0)
            world.note("Music 跳到 \(seconds)")
        }
    }

    func setPositionPolling(_ enabled: Bool) {
        guard enabled != polling else { return }
        polling = enabled
        cancelPoll?()
        cancelPoll = nil
        guard enabled else { return }
        var count = 0
        func tick() {
            count += 1
            // 每兩秒還有一次狀態查詢排在同一條佇列
            if count % 2 == 0 { command(cost: 0.02...0.5) {} }
            poll()
            cancelPoll = world.after(1, tick)
        }
        cancelPoll = world.after(1, tick)
    }

    private func poll() {
        let request = seekRequest
        command(cost: 0.01...0.05) { [self] in
            let answer = position, id = track, read = world.seconds
            guard state != .stopped else { return }
            // 主執行緒忙時會晚到，但答案都從同一條序列佇列回來，不會超車（MusicScriptRunner）
            deliveredAt = max(deliveredAt, world.seconds + (world.chance(faults.slow) ? world.pick(0.2...1.5) : world.pick(0...0.05)))
            world.after(deliveredAt - world.seconds) { [self] in
                guard polling, !Self.dropsOldAnswers || request == seekRequest else { return }
                answeredAt = read
                if isHeard() { answers = (answers + [(read, answer)]).suffix(3) }
                progressAge = world.seconds - read
                lastAnswer = (answer, read, lastAnswer.map { answer > $0.position && read - $0.read < 3 } ?? false)
                onProgress?(answer, id)
            }
        }
    }

    func readCurrentTrack(completion: @escaping (MusicCurrentTrack?) -> Void) {
        let request = seekRequest
        command(cost: 0.05...0.4) { [self] in
            guard let track, state != .stopped, !world.chance(faults.unreadable) else { return completion(nil) }
            // 問了之後又拖到別處時，和 AppleMusicTransport 一樣改用拖到的位置
            let position = Self.dropsOldAnswers && request != seekRequest ? min(soughtPosition, durations[track] ?? 0) : position
            answers = (answers + [(world.seconds, position)]).suffix(3)
            completion(MusicCurrentTrack(trackID: track, title: "歌 " + track, artist: "A", album: "B", duration: durations[track] ?? 0,
                                         position: position, isPlaying: state == .playing))
        }
    }

    func skipToNextTrack() { command(cost: 0.05...0.3) { [self] in if state != .stopped { playExtra() } } }
    func skipToPreviousTrack() { command(cost: 0.05...0.3) { [self] in if state != .stopped { playExtra() } } }
}

// MARK: - Engine

/// 和 BitPerfectClient 一樣：指令在背景佇列依序執行，回呼排回主執行緒
private final class SimulatedEngine: LocalTransport {
    var onTrackStarted: ((Int, AudioSourceFormat, OutputPath) -> Void)?
    var onPosition: ((Int, Int64) -> Void)?
    var onVerified: ((Int, TrackResult) -> Void)?
    var onFinished: ((Int) -> Void)?
    var onInterrupted: ((String) -> Void)?

    let world: World
    var faults: Faults
    private(set) var tracks = [LibraryTrack]()
    private(set) var index = 0
    private(set) var holdsDAC = false
    private(set) var isPaused = false
    private(set) var changedAt = -100.0
    private var anchor = (position: 0.0, time: 0.0)
    private var announced = -1
    private var busyUntil = 0.0
    private var session = 0
    private var ticks = 0
    /// 上一段的播完或中斷要送到這時候。真的引擎會等上一個輔助程序退出才開始下一段（waitForEndingHelper），
    /// 所以那些通知一定比新的一段早到
    private var endingUntil = 0.0
    var isConnected: () -> Bool = { true }
    /// 拿到 DAC 的那一刻
    var onExclusive: (() -> Void)?

    init(world: World, faults: Faults) {
        self.world = world
        self.faults = faults
    }

    var position: Double { anchor.position + (holdsDAC && !isPaused ? world.seconds - anchor.time : 0) }
    var title: String? { holdsDAC && tracks.indices.contains(index) ? tracks[index].title : nil }

    private func command(_ cost: ClosedRange<Double> = 0.005...0.06, _ work: @escaping () -> Void) {
        busyUntil = max(busyUntil, world.seconds) + world.pick(cost)
        world.after(busyUntil - world.seconds, work)
    }

    private func begin(_ index: Int, at position: Double) {
        self.index = index
        anchor = (position, world.seconds)
        changedAt = world.seconds
        announced = -1
    }

    func play(tracks: [LibraryTrack], deviceUID: String, completion: @escaping (Error?) -> Void) {
        busyUntil = max(busyUntil, endingUntil)
        command(0.3...1.5) { [self] in
            if endingUntil >= world.seconds { return play(tracks: tracks, deviceUID: deviceUID, completion: completion) }
            if world.chance(faults.failedPlay) || !isConnected() {
                holdsDAC = false
                session += 1
                world.note("引擎無法開始")
                world.after(0.01) { completion(BitPerfectError.deviceNotFound) }
                return
            }
            self.tracks = tracks
            isPaused = false
            holdsDAC = true
            begin(0, at: 0)
            world.note("引擎開始播 \(tracks.map(\.title))")
            onExclusive?()
            session += 1
            tick(session)
            world.after(0.01) { completion(nil) }
        }
    }

    private func tick(_ session: Int) {
        world.after(0.05) { [self] in
            guard session == self.session, holdsDAC else { return }
            if !isPaused, position >= tracks[index].duration {
                guard index + 1 < tracks.count else {
                    return finish()
                }
                begin(index + 1, at: position - tracks[index].duration)
            }
            if announced != index {
                announced = index
                let format = tracks[index].format, index = index
                world.after(0.005) { [self] in onTrackStarted?(index, format, .directInteger) }
            }
            ticks += 1
            if ticks % 5 == 0 {
                let index = index, frame = Int64(position * tracks[index].sampleRate)
                world.after(0.005) { [self] in onPosition?(index, frame) }
            }
            if world.chance(faults.interrupted) { return interrupt() }
            tick(session)
        }
    }

    private func finish() {
        let last = tracks.count - 1
        world.note("引擎播完")
        holdsDAC = false
        session += 1
        endingUntil = world.seconds + world.pick(0.1...0.4)
        world.after(endingUntil - world.seconds) { [self] in onFinished?(last) }
    }

    /// 拔掉 DAC、失去獨佔權
    func interrupt() {
        guard holdsDAC else { return }
        world.note("引擎中斷")
        holdsDAC = false
        session += 1
        endingUntil = world.seconds + world.pick(0.1...0.4)
        world.after(endingUntil - world.seconds) { [self] in onInterrupted?("測試中斷") }
    }

    func setPaused(_ paused: Bool) {
        command { [self] in
            guard holdsDAC, paused != isPaused else { return }
            let position = position
            isPaused = paused
            anchor = (position, world.seconds)
            changedAt = world.seconds
        }
    }
    func seek(toFrame frame: Int64) {
        command { [self] in if holdsDAC { begin(index, at: Double(frame) / tracks[index].sampleRate) } }
    }
    func skip(toIndex index: Int) {
        command { [self] in if holdsDAC, tracks.indices.contains(index) { begin(index, at: 0) } }
    }
    func replaceUpcoming(after index: Int, with upcoming: [LibraryTrack]) {
        command { [self] in
            guard holdsDAC, tracks.indices.contains(index) else { return }
            let old = tracks
            tracks = Array(old[...index]) + upcoming
            // 已經播到被換掉的歌：真的引擎會切掉它，從新清單的同一個位置接下去，沒有就結束（PlaybackSession.updateQueue）
            let kept = zip(old, tracks).prefix { $0.0.path == $0.1.path }.count
            guard self.index >= kept else { return }
            if tracks.indices.contains(kept) { begin(kept, at: 0) }
            else { finish() }
        }
    }
    func stop(completion: @escaping () -> Void) {
        command(0.05...0.5) { [self] in
            holdsDAC = false
            session += 1
            world.after(0.005, completion)
        }
    }
    func stopAndWait() {
        holdsDAC = false
        session += 1
    }
}

// MARK: - 一次隨機過程

private final class StressSession {
    /// 分開算：秒數的問題再多，也不能蓋掉佇列或卡住的問題
    enum Kind: String, CaseIterable { case time = "秒數", queue = "佇列", stuck = "卡住" }
    struct Failure {
        let text: String
        let trace: [String]
        var full: String { text + "\n" + trace.suffix(ProcessInfo.processInfo.environment["LC_STRESS_SEED"] == nil ? 45 : 400).joined(separator: "\n") }
    }

    let world: World
    let music: SimulatedMusic
    let engine: SimulatedEngine
    let player: PlaybackCoordinator
    /// 每一種第一次發生時的經過，和一共幾次
    private(set) var failures = [Kind: Failure]()
    private(set) var counts = [Kind: Int]()
    private(set) var steps = 0
    private(set) var measured = 0

    private var items = [QueueItem]()
    private var rematched = [String: QueueItem]()
    private var copies = 0
    private var hasDevice = true
    private var watching: AnyCancellable?

    // 觀察到的
    private var isOperating = false
    private var operatedAt = -100.0
    /// 上一次在 App 裡拖
    private var soughtAt = -100.0
    private var heldSince: Double?
    private var shown = 0.0
    private var shownItem: String?
    private var ownQueue = [String]()
    /// 剛播完、清掉的那份佇列
    private var finishedQueue = [String]()
    private var previous: (index: Int?, item: String?, status: PlaybackCoordinator.Status, isLast: Bool) = (nil, nil, .idle, false)
    private var itemChangedAt = -100.0
    private var pausedShown: (value: Double, since: Double)?
    private var preparingSince: Double?
    private var misplacedSince: Double?
    private var deadSince: Double?
    private var loudSince: Double?
    private var holdUntil = 0.0

    private var clock: PlaybackClock { player.clock }

    init(seed: UInt64, faults: Faults) {
        let world = World(seed: seed)
        self.world = world
        var durations = [String: Double]()
        for index in 0..<14 {
            let seconds = Double(8 + world.pick(0..<50)), rate = index % 3 == 0 ? 96_000.0 : 44_100
            let album = "專輯 \(index / 4)"
            let track = LibraryTrack(path: "/music/\(index).flac", title: "歌 \(index)", artist: "A", album: album, trackNumber: index, discNumber: 1,
                                     sampleRate: rate, bitsPerSample: 24, frameCount: Int64(seconds * rate),
                                     titleKey: "\(index)", artistKey: "a", searchKey: "\(index)")
            let trackID = String(format: "%016X", index + 1)
            let kind = index % 5
            // 有的歌 Music 不回報長度
            let hidesLength = kind == 4 && index > 9
            durations[trackID] = seconds
            items.append(QueueItem(id: "\(index)", title: "歌 \(index)", artist: "A", album: album, duration: hidesLength ? 0 : seconds,
                                   route: kind < 2 ? .local : .appleMusic, local: kind < 3 ? track : nil,
                                   stream: kind == 0 ? nil : StreamReference(playlistID: "AA", trackID: trackID)))
        }
        music = SimulatedMusic(world: world, faults: faults, durations: durations)
        engine = SimulatedEngine(world: world, faults: faults)
        var device: () -> String? = { nil }
        player = PlaybackCoordinator(local: engine, stream: music, deviceUID: { device() }, now: { world.date },
                                     clock: PlaybackClock(now: { world.date }, schedule: { world.after($0, $1) }),
                                     schedule: { delay, work in world.after(delay) { if !work.isCancelled { work.perform() } } })
        device = { [unowned self] in hasDevice ? "DAC" : nil }
        let follows = world.chance(0.5), autoplay = world.chance(0.4)
        player.followsMusic = { follows }
        player.followsAutoplay = { autoplay }
        player.currentSource = { [unowned self] item in
            guard let changed = rematched[baseID(item.id)] else { return item }
            return QueueItem(id: item.id, title: item.title, artist: item.artist, album: item.album, duration: item.listedDuration,
                             route: changed.route, local: changed.local, stream: changed.stream)
        }
        watching = clock.$shown.dropFirst().sink { [unowned self] in shownChanged(to: $0) }
        engine.onExclusive = { [unowned self] in checkHandover() }
        engine.isConnected = { [unowned self] in hasDevice }
        music.isHeard = { [unowned self] in player.status == .playing }
    }

    private func baseID(_ id: String) -> String { String(id.split(separator: "#")[0]) }

    /// 記下來之後繼續跑，後面的問題才看得到
    private func fail(_ kind: Kind, _ text: String) {
        world.note("✗ " + text)
        counts[kind, default: 0] += 1
        if failures[kind] == nil { failures[kind] = Failure(text: text, trace: world.trace) }
    }

    /// 同一首歌可以排很多次，每次的 id 不同才分得出是哪一份
    private func freshItems(_ count: Int) -> [QueueItem] {
        (0..<count).map { _ in
            let item = items[world.pick(0..<items.count)]
            copies += 1
            return QueueItem(id: "\(item.id)#\(copies)", title: item.title, artist: item.artist, album: item.album, duration: item.listedDuration,
                             route: item.route, local: item.local, stream: item.stream)
        }
    }

    // MARK: 操作

    private func own(_ queue: [QueueItem]) -> [String] { queue.filter { !$0.isAutoplay }.map(\.id) }

    /// expected：這個操作之後，自己排的歌應該剩下哪些
    private func operate(_ name: String, expected: [String]? = nil, _ run: () -> Void) {
        world.note("● \(name)（\(player.status)，第 \(player.currentIndex.map(String.init) ?? "-") 首，\(clock.shown) 秒）")
        steps += 1
        isOperating = true
        run()
        isOperating = false
        operatedAt = world.seconds
        let now = own(player.queue), wanted = expected ?? ownQueue
        if now != wanted { fail(.queue, "「\(name)」之後佇列是 \(now)，應該是 \(wanted)") }
        ownQueue = now
        check()
    }

    private let isVerbose = ProcessInfo.processInfo.environment["LC_STRESS_SEED"] != nil

    func step() {
        let queue = player.queue, current = player.currentIndex
        switch world.pick(0..<100) {
        case 0..<10:
            let fresh = freshItems(world.pick(1..<9)), start = world.pick(0..<fresh.count)
            operate("播放 \(fresh.map(\.id))，從第 \(start) 首", expected: fresh.map(\.id)) { player.play(items: fresh, startIndex: start) }
        case 10..<27: operate("暫停或繼續") { player.togglePause() }
        case 27..<40:
            let target = world.pick(0...max(1, clock.duration))
            operate("跳到 \(Int(target)) 秒") { player.seek(to: target) }
            soughtAt = world.seconds
        case 40..<43:
            let target = max(0, clock.duration - world.pick(0...6))
            operate("跳到結尾前 \(Int(target)) 秒") { player.seek(to: target) }
            soughtAt = world.seconds
        case 43..<51: operate("下一首") { player.next() }
        case 51..<56: operate("上一首") { player.previous() }
        case 56..<61:
            guard !queue.isEmpty else { return }
            let index = world.pick(0..<queue.count)
            operate("點第 \(index) 首") { player.jump(to: index) }
        case 61..<66:
            let mode = [RepeatMode.off, .all, .album, .one][world.pick(0..<4)]
            operate("重複模式 \(mode)") { player.repeatMode = mode }
        case 66..<71:
            let fresh = freshItems(world.pick(1..<4))
            var wanted = queue
            if let current, player.status != .idle { wanted.insert(contentsOf: fresh, at: current + 1) } else { wanted = fresh }
            operate("接著播放 \(fresh.map(\.id))", expected: own(wanted)) { player.playNext(fresh) }
        case 71..<76:
            let fresh = freshItems(world.pick(1..<4))
            operate("加到最後 \(fresh.map(\.id))", expected: own(player.status == .idle ? fresh : queue + fresh)) { player.enqueue(fresh) }
        case 76..<80:
            guard !queue.isEmpty else { return }
            let index = world.pick(0..<queue.count)
            var wanted = queue
            if index != current { wanted.remove(at: index) }
            operate("移除第 \(index) 首", expected: own(wanted)) { player.remove(at: index) }
        case 80..<85:
            let upcoming = QueueSections(count: queue.count, currentIndex: current).upcoming
            guard upcoming.count > 1 else { return }
            let from = world.pick(upcoming), to = world.pick(upcoming)
            var wanted = queue
            wanted.insert(wanted.remove(at: from), at: to)
            operate("把第 \(from) 首移到 \(to)", expected: own(wanted)) { player.moveUpcoming(from: from, to: to) }
        case 85..<86:
            operate("清空接下來的", expected: own(current.map { Array(queue[...$0]) } ?? [])) { player.clearUpcoming() }
        case 86..<89:
            rematch()
            operate("換了配對") { player.refreshSources() }
        case 89..<90: operate("停止") { player.stop() }
        case 90..<92:
            hasDevice.toggle()
            world.note(hasDevice ? "DAC 接上" : "DAC 拔掉")
            if !hasDevice { engine.interrupt() }
        case 92..<94: music.userDrags()
        case 94..<95: music.userTogglesPause()
        case 95..<96: music.userPlaysAnother()
        case 96..<97: restartMusic()
        case 97..<99: switchRate()
        default: break
        }
    }

    /// 本地與串流互換
    private func rematch() {
        let item = items[world.pick(0..<items.count)]
        guard item.local != nil, item.stream != nil else { return }
        let now = rematched[item.id] ?? item
        rematched[item.id] = QueueItem(id: item.id, title: item.title, artist: item.artist, album: item.album, duration: item.listedDuration,
                                       route: now.route == .local ? .appleMusic : .local, local: item.local, stream: item.stream)
    }

    private func restartMusic() {
        var resumes = false
        operate("Music 卡住，重新開啟") { resumes = player.musicWillRestart() }
        music.quit()
        world.after(world.pick(1...5)) { [self] in
            guard resumes else { return operate("Music 開好了") { player.noteMusicRestarted() } }
            if world.chance(0.8) { operate("Music 開好了，接回去") { player.musicDidRestart() } }
            else { operate("重開也沒有用") { player.musicStayedStuck() } }
        }
    }

    /// 橋接換取樣率時先暫停 Music，換好再接回
    private func switchRate() {
        guard music.state == .playing, world.seconds > holdUntil else { return }
        world.note("橋接換取樣率")
        player.setRateSwitchHold(true)
        music.bridge(pauses: true)
        let length = world.pick(0.5...2)
        holdUntil = world.seconds + length + 3
        world.after(length) { [self] in
            // 本地已經獨佔 DAC 時橋接就放棄換取樣率，也不接回（StreamRateMatcher.finishSwitch）
            if player.canResumeAfterRateSwitch, !engine.holdsDAC { music.bridge(pauses: false) }
            player.setRateSwitchHold(false)
        }
    }

    // MARK: 檢查

    private var truth: (position: Double, changedAt: Double, isPlaying: Bool)? {
        guard let item = player.currentItem else { return nil }
        if item.route == .local {
            guard engine.title == item.title else { return nil }
            return (engine.position, engine.changedAt, !engine.isPaused)
        }
        guard music.track == item.stream?.trackID else { return nil }
        return (music.position, music.changedAt, music.isSounding)
    }

    /// 顯示的秒數只能因為操作、換歌、或真的往回跳才變小
    private func shownChanged(to value: Double) {
        defer { shown = value; shownItem = player.currentItem?.id }
        if clock.duration > 0, value > clock.duration + 0.01 { fail(.time, "秒數 \(value) 超過長度 \(clock.duration)") }
        if value < 0 || !value.isFinite { fail(.time, "秒數是 \(value)") }
        guard value < shown - 0.001, !isOperating, shownItem == player.currentItem?.id else { return }
        // 從頭開始（重複、重送）
        if value == 0 { return }
        // Music 裡真的往回跳了（暫停中不問位置，接著播才知道）：只能照它回答的位置，而且是在上上次回答之後才跳的
        // 現在已經換到別首時，看使用者上次在 Music 拖是什麼時候
        let jumpedAt = truth?.changedAt ?? music.draggedAt
        if player.currentItem?.route == .appleMusic, let first = music.answers.first, let last = music.answers.last,
           value > last.position - 1, value <= last.position + music.progressAge + 0.1,
           // 在這裡剛拖過的 1.5 秒內，App 不信往回的回報，會晚一點才跟上
           jumpedAt > first.read || music.answers.count < 3
            || (jumpedAt >= soughtAt && world.seconds - soughtAt < 3.5) { return }
        if let truth, player.currentItem?.route == .local, abs(truth.position - value) <= 2, world.seconds - truth.changedAt < 2 { return }
        fail(.time, "秒數從 \(shown) 倒退到 \(value)，實際位置 \(truth.map { "\($0.position)，\($0.changedAt) 之後連續" } ?? "不明")，回答過 \(music.answers)，上次操作 \(operatedAt)")
    }

    private func checkHandover() {
        // App 知道 Music 在播，就要先等它停
        if music.isSounding, music.soundStartedByApp, music.knownState == .playing, world.seconds - music.changedAt > 7 {
            fail(.stuck, "引擎拿到 DAC 時 Music 還在出聲")
        }
    }

    func check() {
        let status = player.status, index = player.currentIndex, item = player.currentItem
        if status == .idle ? index != nil : item == nil {
            fail(.queue, "狀態 \(status) 時目前的歌是 \(index.map(String.init) ?? "沒有")，佇列有 \(player.queue.count) 首")
        }
        if world.pendingCount > 60 { fail(.stuck, "計時器越積越多：\(world.pendingCount)") }

        // 佇列：不是操作造成的，只有播完才會清空
        let now = own(player.queue)
        if now != ownQueue {
            // 整份播完之後 Music 自己接著播：剛才的佇列留著，自動播放的歌接在後面（followAutoplay 的 base）
            let isAutoplay = ownQueue.isEmpty && now == finishedQueue && player.currentItem?.isAutoplay == true
            if now.isEmpty { finishedQueue = ownQueue }
            if !isAutoplay, !now.isEmpty || !previous.isLast || previous.status == .idle { fail(.queue, "沒有人動，佇列卻從 \(ownQueue) 變成 \(now)") }
            ownQueue = now
        }
        if index != previous.index || item?.id != previous.item { itemChangedAt = world.seconds }
        let canEnd = player.repeatMode == .off || (player.repeatMode == .album && item?.isAutoplay == true) || item?.isFollowed == true
        previous = (index, item?.id, status, index == player.queue.count - 1 && canEnd)

        // 暫停：秒數不動，除非操作或 Music 裡真的拖走了
        if status == .paused {
            if let paused = pausedShown, paused.value != clock.shown {
                if max(operatedAt, truth?.changedAt ?? world.seconds, itemChangedAt) < paused.since { fail(.time, "暫停中秒數從 \(paused.value) 變成 \(clock.shown)") }
                pausedShown = (clock.shown, world.seconds)
            }
            else if pausedShown == nil { pausedShown = (clock.shown, world.seconds) }
        }
        else { pausedShown = nil }

        // 準備中不能沒完沒了
        if status == .preparing {
            if let since = preparingSince, world.seconds - max(since, operatedAt) > 45 {
                fail(.stuck, "一直停在準備中")
                preparingSince = world.seconds
            }
            else if preparingSince == nil { preparingSince = world.seconds }
        }
        else { preparingSince = nil }

        // 顯示播放中，就要真的有聲音。通知會漏掉時 App 無從得知，不檢查
        let isDead = status == .playing && music.faults.missing == 0 && (item?.route == .local ? !engine.holdsDAC : music.state != .playing)
        if isDead {
            if let since = deadSince, world.seconds - max(since, operatedAt) > 45 {
                fail(.stuck, "顯示播放中，卻一直沒有聲音")
                deadSince = world.seconds
            }
            else if deadSince == nil { deadSince = world.seconds }
        }
        else { deadSince = nil }

        // 在播串流，引擎就不能還佔著 DAC
        if status == .playing, item?.route == .appleMusic, engine.holdsDAC {
            if let since = heldSince, world.seconds - max(since, operatedAt) > 8 {
                fail(.stuck, "在播串流，引擎還佔著 DAC")
                heldSince = world.seconds
            }
            else if heldSince == nil { heldSince = world.seconds }
        }
        else { heldSince = nil }

        // 反過來，顯示暫停就不能還在播我們請它播的歌
        if status == .paused, music.faults.missing == 0, music.isSounding, music.soundStartedByApp {
            if let since = loudSince, world.seconds - max(since, operatedAt, music.changedAt) > 8 {
                fail(.stuck, "顯示暫停，聲音卻沒有停")
                loudSince = world.seconds
            }
            else if loudSince == nil { loudSince = world.seconds }
        }
        else { loudSince = nil }
    }

    /// 平穩播放時，顯示的秒數要和實際位置一致
    private func compare() {
        guard player.status == .playing, let truth, truth.isPlaying,
              world.seconds - max(operatedAt, truth.changedAt, itemChangedAt, holdUntil) > 8 else {
            misplacedSince = nil
            return
        }
        // Music 太久沒有回答時，秒數本來就要停下來等，不能自己一直往前走（PlaybackClock.maxExtrapolation）
        guard player.currentItem?.route == .local || world.seconds - music.answeredAt < 3 else {
            misplacedSince = nil
            return
        }
        measured += 1
        guard abs(clock.shown - truth.position) > 1.3 else {
            misplacedSince = nil
            return
        }
        // 回報晚到時可以短暫落後，不能一直錯
        let since = misplacedSince ?? world.seconds
        misplacedSince = since
        if world.seconds - since > 4 {
            fail(.time, "顯示 \(clock.shown) 秒，實際 \(truth.position) 秒，已經 \(Int(world.seconds - since)) 秒")
            misplacedSince = world.seconds
        }
    }

    /// 找原因時用：播放器自己記的狀態
    private var internals: String {
        let names: Set = ["musicActive", "musicConfirmed", "engineActive", "isHalted", "isReplaying", "isHoldingMusic", "isReportedPaused", "resumePosition", "loadingRun"]
        return Mirror(reflecting: player).children.compactMap { child in
            guard let label = child.label, names.contains(label) else { return nil }
            let value = "\(child.value)"
            return value == "false" || value == "nil" ? nil : value == "true" ? label : "\(label) \(value)"
        }.joined(separator: " ")
    }

    private func pass(_ seconds: Double) {
        let end = world.seconds + seconds
        while world.seconds < end {
            world.run(until: min(end, world.seconds + 0.5), check)
            // 只跑一個種子時連秒數一起印
            if isVerbose { world.note("   顯示 \(clock.shown)，回報 \(clock.elapsed)，實際 \(truth.map { "\($0.position)" } ?? "不明")，\(internals)，\(player.status)") }
            check()
            compare()
        }
    }

    func run(steps count: Int) {
        for _ in 0..<count {
            step()
            // 連按，或好好聽一段
            pass(world.chance(0.35) ? world.pick(0.01...0.6) : world.chance(0.6) ? world.pick(0.6...6) : world.pick(6...40))
        }
        recover()
    }

    /// 一切恢復正常之後，不管剛才怎麼亂，都要能正常播：串流、本地、再串流
    private func recover() {
        world.note("── 恢復正常")
        music.faults = .none
        engine.faults = .none
        hasDevice = true
        rematched = [:]
        operate("重複模式 off") { player.repeatMode = .off }
        pass(20)
        for route in [PlaybackRoute.appleMusic, .local, .appleMusic] {
            let base = items.filter { $0.route == route && $0.listedDuration > 0 }.max { $0.duration < $1.duration }!
            copies += 1
            let fresh = [QueueItem(id: "\(base.id)#\(copies)", title: base.title, artist: "A", album: base.album, duration: base.listedDuration,
                                   route: route, local: base.local, stream: base.stream)]
            operate("最後播一首 \(route)", expected: fresh.map(\.id)) { player.play(items: fresh, startIndex: 0) }
            pass(min(base.duration - 4, 12))
            if player.status != .playing || player.currentItem?.id != fresh[0].id { fail(.stuck, "播不起來：\(player.status)，\(player.message ?? "沒有訊息")") }
            if route == .local, engine.title != base.title || engine.isPaused || music.isSounding { fail(.stuck, "本地沒有獨佔播放") }
            if route == .appleMusic, music.track != base.stream?.trackID || !music.isSounding || engine.holdsDAC { fail(.stuck, "串流沒有接手") }
            if let truth, abs(clock.shown - truth.position) > 1.6 { fail(.time, "顯示 \(clock.shown)，實際 \(truth.position)") }
        }
        operate("停止") { player.stop() }
        pass(10)
        if engine.holdsDAC || (music.isSounding && music.soundStartedByApp) { fail(.stuck, "停止之後還有聲音") }
    }
}

final class PlaybackStressTests: XCTestCase {
    private func run(_ name: String, faults: Faults, file: StaticString = #filePath, line: UInt = #line) {
        let environment = ProcessInfo.processInfo.environment
        let only = environment["LC_STRESS_SEED"].flatMap(UInt64.init)
        let count = environment["LC_STRESS_COUNT"].flatMap(Int.init) ?? 100
        var failed = [StressSession.Kind: [UInt64]](), reasons = [String](), total = 0, measured = 0
        for seed in only.map({ [$0] }) ?? (1...UInt64(count)).map({ $0 }) {
            autoreleasepool {
                let session = StressSession(seed: seed, faults: faults)
                session.run(steps: 120)
                total += session.steps
                measured += session.measured
                for (kind, failure) in session.failures {
                    failed[kind, default: []].append(seed)
                    reasons.append("\(kind.rawValue) 種子 \(seed)，\(session.counts[kind] ?? 0) 次：\(failure.text.prefix(120))")
                    if failed[kind]!.count <= 2 { XCTFail("\(name) 種子 \(seed)：\(failure.full)", file: file, line: line) }
                }
            }
        }
        let summary = StressSession.Kind.allCases.map { "\($0.rawValue) \(failed[$0]?.count ?? 0)" }.joined(separator: "，")
        print("STRESS \(name)：\(total) 次操作，\(measured) 次對時，失敗的種子：\(summary)\n" + reasons.sorted().map { "STRESS   \($0)\n" }.joined())
        if only == nil { XCTAssertGreaterThan(measured, count * 20, "幾乎沒有平穩播放過，這次檢查不算數", file: file, line: line) }
    }

    func testRandomOperationsWithAReliableMusic() { run("正常", faults: .none) }
    func testRandomOperationsWithUsualTrouble() { run("平常的狀況", faults: .usual) }
    func testRandomOperationsWithHeavyTrouble() { run("很糟的狀況", faults: .heavy) }
}
