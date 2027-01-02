//
//  StreamLoudness.swift
//  LosslessCompanion
//
//  Apple Music 串流沒有檔案可以分析，改成邊聽邊記：tap（收不到時是橋接）量到的電平配上 Music 每秒回報的位置，
//  換算出每個 50 毫秒視窗的響度，下次再播就有完整的波形。只存響度，不存聲音。
//

import Combine
import CryptoKit
import Foundation

// MARK: - Data

/// 一首串流聽到目前為止的響度，一個視窗一個位元組（0 是還沒聽過）
struct StreamLoudness: Equatable {
    /// 超過這麼長沒聽過就不算完整
    private static let maxGap = 20

    let id = UUID()
    private(set) var revision = 0
    let key: String
    let duration: TimeInterval
    private(set) var levels: [UInt8]
    /// 這些電平是在 Music 音量多少時量的
    var volume: Int? {
        didSet { if volume != oldValue { revision += 1 } }
    }
    private(set) var heardCount = 0
    private(set) var isComplete = false
    /// 到這個視窗為止沒有太長的空白。聽過的只增不減，往後接著找就好
    private var coveredThrough = -1

    var heardSeconds: TimeInterval { Double(heardCount) * LoudnessProfile.windowSeconds }

    init(key: String, duration: TimeInterval) {
        self.key = key
        self.duration = duration
        levels = [UInt8](repeating: 0, count: Self.windowCount(duration))
    }

    static func == (lhs: StreamLoudness, rhs: StreamLoudness) -> Bool { lhs.id == rhs.id && lhs.revision == rhs.revision }

    private static func windowCount(_ duration: TimeInterval) -> Int {
        guard duration.isFinite, duration > 0 else { return 0 }
        // 減掉一點點，200 秒不會因為浮點誤差變成 4001 個
        return Int((min(duration, 86_400) / LoudnessProfile.windowSeconds - 1e-6).rounded(.up))
    }

    /// 只記第一次聽到的：之後音量或接續的誤差不會蓋掉原本的
    @discardableResult
    mutating func store(window: Int, db: Float) -> Bool {
        guard levels.indices.contains(window), levels[window] == 0, db.isFinite else { return false }
        levels[window] = max(1, LoudnessProfile.encode(powf(10, db / 20)))
        heardCount += 1
        revision += 1
        updateCompleteness()
        return true
    }

    private mutating func updateCompleteness() {
        while !isComplete {
            if levels.count - 1 - coveredThrough <= Self.maxGap {
                isComplete = heardCount > 0
                return
            }
            let reach = (coveredThrough + 1)...(coveredThrough + Self.maxGap + 1)
            guard let next = reach.last(where: { levels[$0] != 0 }) else { return }
            coveredThrough = next
        }
    }

    /// 和 LoudnessProfile.envelope 同一套公式。沒聽夠的長條是 unknownBar；
    /// 聽得少的時候頂端與範圍偏向依音量猜的值，否則開頭的安靜前奏會整排頂到最高
    func envelope(bars: Int, maxRangeDB: Float = 30, minRangeDB: Float = 8) -> [Float] {
        guard bars > 0, !levels.isEmpty else { return [] }
        var barLevels = [Float?](repeating: nil, count: bars)
        for bar in 0..<bars {
            let start = bar * levels.count / bars
            let end = min(levels.count, max(start + 1, (bar + 1) * levels.count / bars))
            var energy: Float = 0
            var heard = 0
            for window in start..<end where levels[window] != 0 {
                let level = LoudnessProfile.decode(levels[window])
                energy += level * level
                heard += 1
            }
            guard heard > 0, heard * 10 >= (end - start) * 3 else { continue }
            let mean = energy / Float(heard)
            barLevels[bar] = mean > 0 ? max(LoudnessProfile.floorDB, 10 * log10f(mean)) : LoudnessProfile.floorDB
        }
        let known = barLevels.compactMap { $0 }
        let own = LoudnessProfile.envelopeScale(known, maxRangeDB: maxRangeDB, minRangeDB: minRangeDB)
        let confidence = isComplete ? 1 : Float(min(1, heardSeconds / 45))
        let percent = volume.flatMap { $0 > 0 ? $0 : nil } ?? 100
        let priorTop = -12 + 40 * log10f(Float(percent) / 100)
        let top = confidence * own.top + (1 - confidence) * priorTop
        let range = confidence * own.range + (1 - confidence) * 20
        return barLevels.map { level in
            level.map { LoudnessProfile.barHeight($0, top: top, range: range) } ?? LoudnessProfile.unknownBar
        }
    }

    // MARK: File format

    private static let magic: [UInt8] = Array("SLD1".utf8)

    private static func checksum<S: Sequence>(_ bytes: S) -> UInt64 where S.Element == UInt8 {
        bytes.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
    }

    var serialized: Data {
        var data = Data(Self.magic)
        data.append(UInt8(max(0, min(100, volume ?? 0))))
        withUnsafeBytes(of: UInt32(levels.count).littleEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: levels)
        let sum = Self.checksum(data)
        withUnsafeBytes(of: sum.littleEndian) { data.append(contentsOf: $0) }
        return data
    }

    init?(serialized data: Data, key: String, duration: TimeInterval) {
        let bytes = [UInt8](data)
        guard bytes.count >= 17, Array(bytes[0..<4]) == Self.magic, bytes[4] <= 100 else { return nil }
        let count = (0..<4).reduce(0) { $0 | Int(bytes[5 + $1]) << (8 * $1) }
        guard count > 0, bytes.count == 9 + count + 8 else { return nil }
        let stored = (0..<8).reduce(UInt64(0)) { $0 | UInt64(bytes[9 + count + $1]) << (8 * $1) }
        guard stored == Self.checksum(bytes[0..<(9 + count)]) else { return nil }
        self.init(key: key, duration: duration)
        // 同一首歌在不同地方的長度會差一點，差超過一秒就當成別的版本
        guard !levels.isEmpty, abs(count - levels.count) <= Self.maxGap else { return nil }
        for window in 0..<min(count, levels.count) where bytes[9 + window] != 0 {
            levels[window] = bytes[9 + window]
            heardCount += 1
        }
        volume = bytes[4] == 0 ? nil : Int(bytes[4])
        updateCompleteness()
        revision = 0
    }

    // MARK: Key

    /// 用歌曲資訊而不是 trackID：同一首歌在不同播放列表、重新加入資料庫都還認得
    static func key(title: String, artist: String, album: String, duration: TimeInterval, trackID: String) -> String? {
        guard duration.isFinite, duration > 0, duration < 86_400 else { return nil }
        let seconds = Int(duration.rounded())
        let text = title.isEmpty ? "id|\(trackID)|\(seconds)" : "\(title)|\(artist)|\(album)|\(seconds)"
        return SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

extension QueueItem {
    var streamLoudnessKey: String? {
        guard route == .appleMusic, let stream else { return nil }
        // Music 沒給歌名時放的是佔位文字，不能拿來認歌
        let isPlaceholder = isAutoplay && (title == String(localized: "Apple Music 自動播放") || title == "Apple Music")
        return StreamLoudness.key(title: isPlaceholder ? "" : title, artist: artist, album: album,
                                  duration: duration, trackID: stream.trackID)
    }

    /// 可以拿來畫波形的本地檔案。串流只在長度對得上時借用配對到的檔案
    var waveformFile: LibraryTrack? {
        guard let local else { return nil }
        if route == .local { return local }
        return listedDuration > 0 && abs(local.duration - listedDuration) <= 2 ? local : nil
    }
}

// MARK: - Recorder

/// 把 tap 的電平放到歌曲的時間軸上。純邏輯：沒有時鐘、沒有佇列，時間一律是呼叫端給的 uptime 秒數。
/// 位置回報每秒一次而且會晚到，所以先把電平留著，等回報確認了時間軸才寫入；寧可漏掉，不能放錯
final class StreamLoudnessRecorder {
    struct Song {
        let key: String
        let trackID: String
        let duration: TimeInterval
        let saved: StreamLoudness?
    }

    private static let tolerance = 0.6
    /// 回報比時間軸早算出的位置低這麼多以內，當成晚到
    private static let lateTolerance = 0.9
    private static let offsetLimit = 10
    /// 新時間軸要有這麼多回報才寫入：第一次寫的不會再改
    private static let trustedReports = 3
    private static let settle = 0.3
    private static let startGuard = 0.4
    private static let jumpGuard = 0.2
    private static let quiet = 0.25
    static let pendingLimit = 8.0
    private static let volumeRest = 0.5
    /// 橋接相鄰兩塊的時間最多差這麼多：計時器每 50 毫秒取一次，裝置的緩衝可能比它長
    private static let blockGap = 0.1
    static let alignWindows = 40
    private static let minAlign = 10

    private struct Piece {
        let start: Double
        let end: Double
        let power: Double
        let epoch: Int
        let isMixed: Bool
    }

    /// 歌曲位置 = anchor + uptime
    private struct Line {
        var offsets: [Double]
        var anchor: Double
    }

    private struct Window {
        let index: Int
        let epoch: Int
        var energy = 0.0
        var covered = 0.0
    }

    /// 一段固定音量。gain 是換算到存檔音量要加的 dB，還不知道時先留著視窗
    private struct Epoch {
        let id: Int
        var volume: Int?
        var gain: Float?
        var buffer = [(window: Int, db: Float)]()
    }

    private(set) var loudness: StreamLoudness?
    private var song: Song?
    private var beganAt = 0.0
    private var pending = [Piece]()
    /// 最後收到的一塊。換來源時兩邊會重疊一點
    private var newest: (end: Double, rate: Double, isMixed: Bool, isSilent: Bool)?
    /// 橋接的最後一塊，要等下一塊接上才知道它完不完整
    private var held: Piece?
    /// 比這更早的聲音不在現在的時間軸上。管線塞住時，舊的塊可能在時間軸確認之後才到
    private var usableFrom = (tap: 0.0, bridge: 0.0)
    private var line: Line?
    private var candidate: (time: Double, offset: Double)?
    private var boundary: (time: Double, position: Double, guardTime: Double, isPause: Bool)?
    private(set) var isPausing = false
    private var pausedAt = 0.0
    /// 已經寫入的最後一段有聲音訊結束在哪
    private var heardUntil = 0.0
    private var window: Window?
    private var volume: Int?
    private var restUntil = 0.0
    private var epochs = [Epoch(id: 0)]
    /// 最近寫入的電平（存檔的音量），換音量時拿來對齊
    private var recent = [Float]()

    var wantsBlocks: Bool { song != nil && loudness?.isComplete == false && volume != 0 }
    var pendingSeconds: Double { pending.isEmpty ? 0 : pending[pending.count - 1].end - pending[0].end }
    var bufferedWindows: Int { epochs.map(\.buffer.count).max() ?? 0 }

    // MARK: Input

    func begin(_ song: Song?, at time: Double) {
        endSong(at: time)
        self.song = song
        loudness = song.map { $0.saved ?? StreamLoudness(key: $0.key, duration: $0.duration) }
        beganAt = time
        boundary = (time, 0, Self.startGuard, false)
        isPausing = false
        heardUntil = 0
        recent = []
        let stored = loudness?.volume
        epochs = [Epoch(id: 0, volume: volume, gain: stored == nil || stored == volume ? 0 : nil)]
    }

    func add(_ blocks: [LiveLevelBlock], now: Double) {
        guard song != nil, let epoch = epochs.last?.id else { return }
        if volume != 0 {
            for block in blocks where block.frames > 0 && block.sampleRate > 0 {
                let end = Double(block.time) / 1e9
                var start = end - Double(block.frames) / block.sampleRate
                guard start >= beganAt, start >= restUntil, start >= (block.isMixed ? usableFrom.bridge : usableFrom.tap) else { continue }
                // tap 和橋接交接時，同一段聲音不能算兩次
                if let newest, newest.isMixed != block.isMixed { start = max(start, newest.end) }
                let power = Double(block.left + block.right) / 2 / Double(block.frames)
                guard power.isFinite, start < end else { continue }
                let isSilent = power == 0
                let piece = Piece(start: start, end: end, power: power, epoch: epoch, isMixed: block.isMixed)
                // 橋接一塊 50 毫秒：聲音斷掉和接上的那一塊有一段是靜音，平均起來太小聲。前後都接著同一種的才算
                let continues = newest.map {
                    $0.isMixed && $0.isSilent == isSilent && $0.rate == block.sampleRate && start - $0.end < Self.blockGap
                } ?? false
                if continues, let held { pending.append(held) }
                held = block.isMixed && continues ? piece : nil
                if !block.isMixed { pending.append(piece) }
                newest = (end, block.sampleRate, block.isMixed, isSilent)
            }
        }
        if let newest = pending.last?.end, let keep = pending.firstIndex(where: { $0.end > newest - Self.pendingLimit }), keep > 0 {
            pending.removeFirst(keep)
        }
        if isPausing { checkPause(now: now) }
    }

    func report(position: TimeInterval?, trackID: String?, at time: Double) {
        guard let song, let trackID else { return }
        guard trackID == song.trackID else { return foreign(at: time) }
        guard let position, position.isFinite else { return }
        let offset = position - time

        // 回報只會晚不會早，晚到的算出來偏低，所以取最大值而不是中位數
        let estimate = line?.offsets.max()
        if var current = line, let estimate,
           offset >= estimate - Self.lateTolerance, offset <= estimate + Self.tolerance {
            current.offsets.append(offset)
            if current.offsets.count > Self.offsetLimit { current.offsets.removeFirst() }
            candidate = nil
            let newest = current.offsets.max() ?? offset
            if abs(newest - current.anchor) > 0.12 {
                finishWindow()
                current.anchor = newest
            }
            line = current
            if current.offsets.count >= Self.trustedReports { commit(until: time - Self.settle) }
        }
        else if let first = candidate, abs(offset - first.offset) <= Self.tolerance {
            // 間隔太短的兩次回報不算確認
            guard time - first.time >= 0.5 else { return }
            let anchor = max(offset, first.offset)
            if let old = line {
                // 同一首從頭再播（單曲重複）：舊時間軸的結尾還沒寫入
                let end = song.duration - old.anchor
                if -anchor >= end - 1 { commit(until: min(end, -anchor) - 0.35) }
            }
            finishWindow()
            line = Line(offsets: [first.offset, offset], anchor: anchor)
            var from = first.time + Self.jumpGuard
            usableFrom.bridge = from
            if let boundary {
                let reach = boundary.position - anchor
                if reach >= boundary.time - Self.tolerance { from = min(from, max(boundary.time, reach + boundary.guardTime)) }
                // 從暫停接回來的那一段，橋接聽到的可能是別的 App
                if !boundary.isPause { usableFrom.bridge = from }
            }
            usableFrom.tap = from
            pending.removeAll { $0.start < ($0.isMixed ? usableFrom.bridge : usableFrom.tap) }
            boundary = nil
            candidate = nil
        }
        else {
            // 單一次晚到的回報什麼都不改，下一次準時的回報會和原本的時間軸對上
            candidate = (time, offset)
        }
    }

    func setVolume(_ percent: Int, at time: Double) {
        let percent = max(0, min(100, percent))
        guard percent != volume else { return }
        let isFirst = volume == nil
        volume = percent
        let stored = loudness?.volume
        let gain: Float? = stored == nil || stored == percent ? 0 : nil
        let last = epochs.count - 1
        if isFirst || time < restUntil {
            epochs[last].volume = percent
            epochs[last].gain = gain
        }
        else {
            epochs.append(Epoch(id: epochs[last].id + 1, volume: percent, gain: gain))
            // 待寫入的電平最多 8 秒、每段至少 0.5 秒，更早的段用不到了
            if epochs.count > 24 { epochs.removeFirst() }
        }
        if !isFirst { restUntil = time + Self.volumeRest }
    }

    /// 舊時間軸立刻作廢：往前跳一兩秒時，一個晚到同樣久的回報會剛好和它對上
    func seeked() {
        finishWindow()
        line = nil
        // 跳轉前的單一回報也不能拿來確認跳轉後的時間軸
        candidate = nil
        boundary = nil
    }

    /// Music 過一陣子才真的停下來，聲音還連續的部分照算
    func pause(at time: Double) {
        guard song != nil else { return }
        isPausing = true
        pausedAt = time
    }

    func resume(at time: Double) {
        if isPausing { checkPause(now: time) }
        isPausing = false
    }

    /// 收掉目前這首：播到結尾的最後一秒在這裡寫入，中途跳走的不寫。可以重複呼叫
    func endSong(at time: Double) {
        if isPausing { checkPause(now: time) }
        isPausing = false
        if let song, let line, candidate == nil {
            let end = song.duration - line.anchor
            if time >= end - 1 { commit(until: min(end - 0.1, time - 0.35)) }
        }
        closeLine()
    }

    private func foreign(at time: Double) {
        endSong(at: time)
        // 請它播下一首之後 Music 還在回報上一首，新歌最早從現在開始
        if let waiting = boundary { boundary = (max(waiting.time, time), waiting.position, waiting.guardTime, waiting.isPause) }
    }

    // MARK: Timeline

    private func closeLine() {
        finishWindow()
        resolveAll()
        line = nil
        candidate = nil
        pending = []
    }

    private func checkPause(now: Double) {
        var last = max(pausedAt - 0.3, heardUntil)
        // 橋接還聽得到別的 App，暫停之後的聲音不一定是 Music 的，一律不算
        let isMixed = newest?.isMixed == true
        var hasHole = isMixed
        for piece in pending where !isMixed && piece.end > pausedAt - 0.3 && piece.power > 0 {
            if piece.start - last >= Self.quiet {
                hasHole = true
                break
            }
            last = max(last, piece.end)
        }
        guard hasHole || now - last >= Self.quiet else { return }
        if let line, candidate == nil {
            commit(until: last)
            boundary = isMixed ? nil : (last, line.anchor + last, 0, true)
        }
        else {
            boundary = nil
        }
        closeLine()
        isPausing = false
    }

    private func commit(until: Double) {
        guard let line else { return }
        let size = LoudnessProfile.windowSeconds
        var count = 0
        for piece in pending {
            guard piece.end <= until else { break }
            count += 1
            if piece.power > 0 { heardUntil = max(heardUntil, piece.end) }
            let start = line.anchor + piece.start, end = line.anchor + piece.end
            let first = Int((start / size).rounded(.down)), last = Int((end / size).rounded(.up)) - 1
            guard first <= last else { continue }
            for index in first...last {
                let overlap = min(end, Double(index + 1) * size) - max(start, Double(index) * size)
                guard overlap > 0 else { continue }
                if window?.index != index || window?.epoch != piece.epoch {
                    finishWindow()
                    window = Window(index: index, epoch: piece.epoch)
                }
                window?.energy += piece.power * overlap
                window?.covered += overlap
            }
        }
        pending.removeFirst(count)
    }

    /// 聽到一半以上才算數；完全的數位靜音不記（沒有錄音權限時全是零）
    private func finishWindow() {
        guard let done = window else { return }
        window = nil
        guard done.covered >= LoudnessProfile.windowSeconds * 0.5 - 1e-6, done.energy > 0 else { return }
        deliver(window: done.index, db: Float(10 * log10(done.energy / done.covered)), epoch: done.epoch)
    }

    // MARK: Volume alignment

    private func deliver(window: Int, db: Float, epoch id: Int) {
        resolveAll(before: id)
        guard let index = epochs.firstIndex(where: { $0.id == id }) else { return }
        if let gain = epochs[index].gain {
            write(window: window, db: db + gain, volume: epochs[index].volume)
            return
        }
        epochs[index].buffer.append((window, db))
        guard epochs[index].buffer.count >= Self.alignWindows else { return }
        // 還不知道音量時沒辦法換算，只留最新的
        if epochs[index].volume == nil { epochs[index].buffer.removeFirst() }
        else { resolve(index) }
    }

    private func write(window: Int, db: Float, volume: Int?) {
        if loudness?.volume == nil { loudness?.volume = volume }
        loudness?.store(window: window, db: db)
        recent.append(db)
        if recent.count > Self.alignWindows { recent.removeFirst() }
    }

    private func resolveAll(before id: Int = .max) {
        for index in epochs.indices where epochs[index].id < id && !epochs[index].buffer.isEmpty { resolve(index) }
    }

    /// 換了音量之後要加多少才和存檔的電平一致。Music 的音量曲線沒有公開，介於 20 到 60·log10 之間
    private func resolve(_ index: Int) {
        let buffer = epochs[index].buffer
        epochs[index].buffer = []
        guard let loudness, let volume = epochs[index].volume, volume > 0 else { return }
        var gain: Float = 0
        if let reference = loudness.volume, reference > 0, reference != volume {
            let ratio = log10f(Float(reference) / Float(volume))
            // 重聽到存過的段落，直接比對最準
            let overlap = buffer.compactMap { sample -> Float? in
                guard loudness.levels.indices.contains(sample.window), loudness.levels[sample.window] != 0 else { return nil }
                return 20 * log10f(LoudnessProfile.decode(loudness.levels[sample.window])) - sample.db
            }
            let base = epochs[..<index].last { $0.gain != nil && ($0.volume ?? 0) > 0 }
            if overlap.count >= Self.minAlign {
                gain = Self.clamp(Float(Self.median(overlap.map(Double.init))), 20 * ratio, 60 * ratio, margin: 3)
            }
            else if let base, let baseGain = base.gain, let baseVolume = base.volume,
                    recent.count >= Self.minAlign, buffer.count >= Self.minAlign {
                let step = log10f(Float(volume) / Float(baseVolume))
                let delta = Float(Self.median(buffer.map { Double($0.db) }) - Self.median(recent.map(Double.init))) + baseGain
                gain = baseGain - Self.clamp(delta, 20 * step, 60 * step)
            }
            else {
                gain = 40 * ratio
            }
        }
        epochs[index].gain = gain
        for sample in buffer { write(window: sample.window, db: sample.db + gain, volume: volume) }
    }

    private static func clamp(_ value: Float, _ a: Float, _ b: Float, margin: Float = 0) -> Float {
        min(max(a, b) + margin, max(min(a, b) - margin, value))
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
    }
}

// MARK: - Store

/// 記錄器、檔案讀寫都在自己的佇列上
private final class StreamLoudnessWorker: @unchecked Sendable {
    private static let cacheLimit = 4
    private static let saveInterval = 30.0

    let queue = DispatchQueue(label: "StreamLoudness", qos: .utility)
    /// 在自己的佇列呼叫
    var onChange: ((StreamLoudness) -> Void)?

    private let recorder = StreamLoudnessRecorder()
    private let folder: URL
    private let now: () -> UInt64
    private let blocks: (UInt64) -> [LiveLevelBlock]
    private var lastBlock: UInt64 = 0
    private var cache = [StreamLoudness]()
    private var published: StreamLoudness?
    private var savedRevision = 0
    private var savedAt = 0.0

    init(folder: URL, now: @escaping () -> UInt64, blocks: @escaping (UInt64) -> [LiveLevelBlock]) {
        self.folder = folder
        self.now = now
        self.blocks = blocks
    }

    func time() -> Double { Double(now()) / 1e9 }

    func collect() {
        let wasPausing = recorder.isPausing
        pull()
        changed(settled: wasPausing && !recorder.isPausing)
    }

    /// 不需要時只記下時間，之後不會撿到舊的
    private func pull() {
        guard recorder.wantsBlocks else {
            lastBlock = now()
            if recorder.isPausing { recorder.add([], now: time()) }
            return
        }
        let new = blocks(lastBlock)
        if let last = new.last { lastBlock = last.time }
        recorder.add(new, now: time())
    }

    func perform(_ action: (StreamLoudnessRecorder) -> Void) {
        let wasPausing = recorder.isPausing
        pull()
        action(recorder)
        changed(settled: wasPausing && !recorder.isPausing)
    }

    func begin(key: String?, trackID: String, duration: TimeInterval, at time: Double) {
        pull()
        recorder.endSong(at: time)
        changed(settled: true)
        let song = key.map {
            StreamLoudnessRecorder.Song(key: $0, trackID: trackID, duration: duration, saved: load(key: $0, duration: duration))
        }
        recorder.begin(song, at: time)
        published = recorder.loudness
        savedRevision = recorder.loudness?.revision ?? 0
        savedAt = time
    }

    func load(key: String, duration: TimeInterval) -> StreamLoudness? {
        if let cached = cache.first(where: { $0.key == key }) { return cached }
        guard let data = try? Data(contentsOf: file(key)),
              let loaded = StreamLoudness(serialized: data, key: key, duration: duration) else { return nil }
        remember(loaded)
        return loaded
    }

    private func file(_ key: String) -> URL { folder.appendingPathComponent(key + ".sld") }

    private func remember(_ loudness: StreamLoudness) {
        cache.removeAll { $0.key == loudness.key }
        cache.append(loudness)
        if cache.count > Self.cacheLimit { cache.removeFirst() }
    }

    private func changed(settled: Bool) {
        guard let loudness = recorder.loudness else { return }
        if loudness != published {
            published = loudness
            remember(loudness)
            onChange?(loudness)
        }
        if settled || time() - savedAt >= Self.saveInterval { save() }
    }

    func save() {
        guard let loudness = recorder.loudness, loudness.heardCount > 0, loudness.revision != savedRevision else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try loudness.serialized.write(to: file(loudness.key), options: .atomic)
            savedRevision = loudness.revision
        }
        catch {
            print("[StreamLoudness] 無法儲存: \(error)")
        }
        savedAt = time()
    }
}

@MainActor
final class StreamLoudnessStore: ObservableObject {
    static let shared = StreamLoudnessStore()

    private static let memoryLimit = 4

    /// 正在記錄的這首。畫面用 `loudness(for:)`
    @Published private(set) var current: StreamLoudness?

    private nonisolated let worker: StreamLoudnessWorker
    private var memory = [StreamLoudness]()
    private var item: QueueItem?
    private var key: String?
    private var trackID: String?
    private var preloaded: String?
    private var status = PlaybackCoordinator.Status.idle
    private var subscriptions = Set<AnyCancellable>()

    init(folder: URL = AppPaths.streamLoudnessCache,
         now: @escaping () -> UInt64 = { LiveLevelAccumulator.now() },
         blocks: @escaping (UInt64) -> [LiveLevelBlock] = { LiveLevelMeter.accumulator.blocks(after: $0) }) {
        worker = StreamLoudnessWorker(folder: folder, now: now, blocks: blocks)
        worker.onChange = { [weak self] loudness in
            DispatchQueue.main.async { self?.receive(loudness) }
        }
    }

    /// 什麼都還沒聽到就是 nil
    func loudness(for item: QueueItem?) -> StreamLoudness? {
        guard let item else { return nil }
        let found = item == self.item ? current : item.streamLoudnessKey.flatMap { key in memory.first { $0.key == key } }
        return found.flatMap { $0.heardCount > 0 ? $0 : nil }
    }

    func attach(to player: PlaybackCoordinator, settings: AppSettings, volume: MusicVolume) {
        subscriptions.removeAll()
        let refresh: () -> Void = { [weak self, weak player] in
            guard let self, let player else { return }
            self.refresh(player: player, showsWaveform: settings.showsWaveform)
        }
        // 發布在值改變之前，延到下一輪再讀才是新值
        player.objectWillChange.receive(on: DispatchQueue.main).sink { _ in refresh() }.store(in: &subscriptions)
        settings.$showsWaveform.receive(on: DispatchQueue.main).sink { _ in refresh() }.store(in: &subscriptions)
        LoudnessStore.shared.objectWillChange.receive(on: DispatchQueue.main).sink { _ in refresh() }.store(in: &subscriptions)
        // 第一個值是預設值，不是 Music 實際的音量
        volume.$value.dropFirst().sink { [weak self] value in self?.setVolume(Int(value)) }.store(in: &subscriptions)
        player.onStreamReport = { [weak self] position, trackID in
            MainActor.assumeIsolated { self?.report(position: position, trackID: trackID) }
        }
    }

    func refresh(player: PlaybackCoordinator, showsWaveform: Bool) {
        var wanted = showsWaveform && player.status != .idle ? player.currentItem : nil
        // 有可用的本地檔案就直接分析檔案；讀不出來的才用聽的
        if let file = wanted?.waveformFile, !LoudnessStore.shared.hasFailed(file.path) { wanted = nil }
        let newKey = wanted?.streamLoudnessKey
        let newTrack = newKey == nil ? nil : wanted?.stream?.trackID
        let time = worker.time()
        item = newKey == nil ? nil : wanted
        if newKey != key || newTrack != trackID {
            key = newKey
            trackID = newTrack
            let found = newKey.flatMap { key in memory.first { $0.key == key } }
            if current != found { current = found }
            let duration = wanted?.duration ?? 0
            worker.queue.async { [worker] in
                worker.begin(key: newKey, trackID: newTrack ?? "", duration: duration, at: time)
                if let newKey, let saved = worker.load(key: newKey, duration: duration) { worker.onChange?(saved) }
            }
        }
        else if status == .playing, player.status == .paused {
            worker.queue.async { [worker] in worker.perform { $0.pause(at: time) } }
        }
        else if status == .paused, player.status == .playing {
            worker.queue.async { [worker] in worker.perform { $0.resume(at: time) } }
        }
        // 換歌途中的 preparing 不算，暫停前後才比得出來
        if player.status != .preparing { status = player.status }
        if showsWaveform, let index = player.currentIndex, player.queue.indices.contains(index + 1) {
            preload(player.queue[index + 1])
        }
    }

    /// 下一首先讀進記憶體，換歌的第一格就有波形
    private func preload(_ next: QueueItem) {
        guard let key = next.streamLoudnessKey, key != preloaded, !memory.contains(where: { $0.key == key }) else { return }
        preloaded = key
        let duration = next.duration
        worker.queue.async { [worker] in
            if let saved = worker.load(key: key, duration: duration) { worker.onChange?(saved) }
        }
    }

    private func receive(_ loudness: StreamLoudness) {
        memory.removeAll { $0.key == loudness.key }
        memory.append(loudness)
        if memory.count > Self.memoryLimit { memory.removeFirst() }
        if loudness.key == key, current != loudness { current = loudness }
    }

    /// StreamSampleMonitor 在自己的佇列每個週期呼叫
    nonisolated func collect() {
        worker.queue.async { [worker] in worker.collect() }
    }

    func report(position: TimeInterval?, trackID: String?) {
        let time = worker.time()
        worker.queue.async { [worker] in worker.perform { $0.report(position: position, trackID: trackID, at: time) } }
    }

    nonisolated func musicVolume(_ music: MusicProcessing?) {
        if let music { setVolume(music.isMuted ? 0 : music.volume) }
    }

    private nonisolated func setVolume(_ percent: Int) {
        let time = worker.time()
        worker.queue.async { [worker] in worker.perform { $0.setVolume(percent, at: time) } }
    }

    nonisolated func seeked() {
        worker.queue.async { [worker] in worker.perform { $0.seeked() } }
    }

    /// App 結束前呼叫，返回時已經寫入
    nonisolated func flush() {
        worker.queue.sync { worker.save() }
    }
}

#if DEBUG
extension StreamLoudnessStore {
    /// 預覽用：直接放一份聽過的資料
    func debugShow(_ loudness: StreamLoudness) { receive(loudness) }
}
#endif
