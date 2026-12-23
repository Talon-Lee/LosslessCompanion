//
//  MatchReview.swift
//  LosslessCompanion
//
//  手動校閱。自動比對寧可漏掉也不配錯，漏掉的由使用者確認；
//  決定存在本機，重新掃描或同步 Apple Music 都不會消失。
//

import Combine
import Foundation

/// 保留歌曲文字：同一首歌在訂閱歌單裡的 persistent ID 可能和資料庫不同
struct ManualLink: Codable, Hashable {
    var path: String
    let trackID: String
    let title: String
    let artist: String
    let album: String
    let duration: TimeInterval

    init(track: LibraryTrack, entry: MusicPlaylistEntry) {
        path = track.path
        trackID = entry.trackID
        title = entry.title
        artist = entry.artist
        album = entry.album
        duration = entry.duration
    }

    static func songKey(title: String, artist: String, album: String) -> String {
        SearchText.normalize([title, artist, album].joined(separator: "\n"))
    }
}

struct MatchDecisions: Codable, Equatable {
    /// 以本地檔案路徑為索引
    private(set) var links = [String: ManualLink]()
    private(set) var localOnly = Set<String>()

    var isEmpty: Bool { links.isEmpty && localOnly.isEmpty }

    /// 一首歌只對應一個檔案，後來的決定取代先前的
    mutating func link(_ track: LibraryTrack, to entry: MusicPlaylistEntry) {
        links = links.filter { $0.value.trackID != entry.trackID }
        links[track.path] = ManualLink(track: track, entry: entry)
        localOnly.remove(track.path)
    }

    mutating func link(_ pairs: [(track: LibraryTrack, entry: MusicPlaylistEntry)]) {
        pairs.forEach { link($0.track, to: $0.entry) }
    }

    mutating func markLocalOnly(_ path: String) {
        links[path] = nil
        localOnly.insert(path)
    }

    mutating func undo(_ path: String) {
        links[path] = nil
        localOnly.remove(path)
    }

    /// 決定以路徑為索引，檔案改名後要跟著換，否則連結會失效
    mutating func apply(_ moves: [FileMove]) {
        for move in moves {
            if var link = links.removeValue(forKey: move.from) {
                link.path = move.to
                links[move.to] = link
            }
            if localOnly.remove(move.from) != nil { localOnly.insert(move.to) }
        }
    }
}

enum ReviewStatus: Equatable {
    case automatic
    case unmatched
    case linked(ManualLink)
    case localOnly
}

final class MatchReviewStore: ObservableObject {
    @Published private(set) var decisions = MatchDecisions() {
        didSet { save() }
    }

    private let fileURL: URL

    init(directory: URL = AppPaths.support) {
        fileURL = directory.appendingPathComponent("match-review-v1.json")
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode(MatchDecisions.self, from: data) {
            decisions = saved
        }
    }

    func link(_ track: LibraryTrack, to entry: MusicPlaylistEntry) {
        decisions.link(track, to: entry)
    }

    /// 一次改完才寫檔與重建，不會一首觸發一次
    func link(_ pairs: [(track: LibraryTrack, entry: MusicPlaylistEntry)]) {
        decisions.link(pairs)
    }

    func markLocalOnly(_ track: LibraryTrack) {
        decisions.markLocalOnly(track.path)
    }

    func markLocalOnly(_ tracks: [LibraryTrack]) {
        var updated = decisions
        tracks.forEach { updated.markLocalOnly($0.path) }
        decisions = updated
    }

    func undo(_ path: String) {
        decisions.undo(path)
    }

    /// 一次復原多首，只寫檔與重建一次
    func undo(_ paths: [String]) {
        var updated = decisions
        paths.forEach { updated.undo($0) }
        decisions = updated
    }

    func clearAll() {
        decisions = MatchDecisions()
    }

    func apply(_ moves: [FileMove]) {
        var updated = decisions
        updated.apply(moves)
        decisions = updated
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(decisions) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - Applying decisions

struct MatchResolution {
    var matches = [String: LocalMatch]()
    /// 本地路徑對應到的 Music 歌曲
    var apple = [String: MusicPlaylistEntry]()
    var favorites = Set<String>()
    /// 比對時學到的歌手對照，Music 的寫法 → 本地的寫法
    var aliases = [String: Set<String>]()
}

enum MatchResolver {
    /// 手動連結優先於自動比對。檔案已移走的連結不生效，歌曲維持串流
    static func resolve(tracks: [LibraryTrack], entries: [MusicPlaylistEntry], decisions: MatchDecisions) -> MatchResolution {
        let matcher = TrackMatcher(tracks: tracks)
        let links = Array(decisions.links.values)
        let linkedByID = Dictionary(links.map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })
        let linkedBySong = Dictionary(links.map { (ManualLink.songKey(title: $0.title, artist: $0.artist, album: $0.album), $0) },
                                      uniquingKeysWith: { first, _ in first })
        let tracksByPath = links.isEmpty ? [:] : Dictionary(tracks.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })

        var matches = [String: LocalMatch]()
        for entry in entries {
            let link = links.isEmpty ? nil
                : linkedByID[entry.trackID] ?? linkedBySong[ManualLink.songKey(title: entry.title, artist: entry.artist, album: entry.album)]
            matches[entry.trackID] = link.flatMap { tracksByPath[$0.path] }.map { LocalMatch(track: $0, confidence: .manual) } ?? matcher.match(entry)
        }

        // 已經配好的歌（包含使用者手動連結的）透露了歌手的另一種寫法，例如 André Rieu 就是 安德烈・瑞歐。
        // 知道之後再比一次，歌名與長度相同的歌就對得上了
        let byID = Dictionary(entries.map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })
        let aliases = ArtistAliases.learn(from: matches.compactMap { id, match in byID[id].map { ($0, match.track) } })
        if !aliases.isEmpty {
            for entry in entries where matches[entry.trackID] == nil {
                matches[entry.trackID] = matcher.match(entry, aliases: aliases)
            }
        }

        func add(_ found: [String: LibraryTrack]) {
            for (id, track) in found where matches[id] == nil { matches[id] = LocalMatch(track: track, confidence: .strong) }
        }
        var taken: Set<String> { Set(matches.values.map(\.track.path)) }

        // 已經對上好幾首的專輯，同一張的其他歌照同樣的曲序接上
        let albums = LinkedAlbums(tracks: tracks, entries: entries, matches: matches)
        for (id, track) in albums.matches(tracks: tracks, entries: entries, current: matches, localOnly: decisions.localOnly) {
            matches[id] = LocalMatch(track: track, confidence: .strong)
        }
        // 歌名對不上時的後備，每一種都要有很強的旁證
        let fallback = MatchFallback(tracks: tracks, entries: entries, matcher: matcher, aliases: aliases)
        add(fallback.matches(skipping: Set(matches.keys), taken: taken))
        add(SameRecording.matches(entries: entries, matches: matches))
        SharedFiles.separate(&matches, entries: entries)
        AlbumCoherence.settle(&matches, entries: entries, matcher: matcher, aliases: aliases)

        var resolution = MatchResolution(matches: matches, aliases: aliases)
        for entry in entries {
            guard let match = matches[entry.trackID] else { continue }
            // 單曲和專輯版本指向同一個檔案時，以同一張專輯的那一首代表它
            if let current = resolution.apple[match.track.path], let known = matches[current.trackID], known.confidence >= match.confidence {}
            else { resolution.apple[match.track.path] = entry }
            if entry.isFavorite == true { resolution.favorites.insert(match.track.path) }
        }
        return resolution
    }

    /// 同一首歌硬碟上有兩份時，自動比對只選一份，另一份會留在未匹配。
    /// 回傳這些檔案與被選中的那一份，它們其實不缺對應的歌曲
    static func duplicates(in tracks: [LibraryTrack], scores: [String: Int], suggester: MatchSuggester,
                           matches: [String: LocalMatch]) -> [String: LibraryTrack] {
        var result = [String: LibraryTrack]()
        for track in tracks where (scores[track.path] ?? 0) >= MatchSuggester.likelyScore {
            guard let best = suggester.suggestions(for: track, limit: 1).first, best.isCertain || best.isSameSong,
                  let kept = matches[best.entry.trackID]?.track, kept.path != track.path else { continue }
            result[track.path] = kept
        }
        return result
    }

    /// 在 Apple Music 裡完全沒有近似歌曲的本地檔案，加上使用者標記為僅本地的。
    /// tracks 是未匹配加上已標記的曲目；scores 沒有的路徑就是沒有任何候選。
    /// 重複檔案不算。Music 資料庫還沒載入時不能判斷，只留下使用者明確標記的
    static func localOnly(in tracks: [LibraryTrack], scores: [String: Int], duplicates: [String: LibraryTrack],
                          decisions: MatchDecisions, hasMusicLibrary: Bool) -> [LibraryTrack] {
        tracks.filter { track in
            if decisions.localOnly.contains(track.path) { return true }
            guard hasMusicLibrary, duplicates[track.path] == nil else { return false }
            return (scores[track.path] ?? 0) < MatchSuggester.minimumScore
        }
    }
}

// MARK: - Suggestions

/// 為什麼像同一首歌。文字要用到時才組，算分數時一次要看幾千首
enum MatchReason: Hashable {
    case sameTitle, similarTitle, sameArtist, sameAlbum, sameTrackNumber, sameLength, otherVersion
    case lengthDifference(seconds: Int)

    var text: String {
        switch self {
        case .sameTitle: String(localized: "歌名相同")
        case .similarTitle: String(localized: "歌名相近")
        case .sameArtist: String(localized: "歌手相同")
        case .sameAlbum: String(localized: "專輯相同")
        case .sameTrackNumber: String(localized: "音軌相同")
        case .sameLength: String(localized: "長度相同")
        case .lengthDifference(let seconds): String(localized: "長度差 \(seconds) 秒")
        case .otherVersion: String(localized: "版本可能不同")
        }
    }

    static func summary(_ reasons: [MatchReason]) -> String {
        reasons.map(\.text).joined(separator: String(localized: "、"))
    }
}

struct MatchSuggestion: Identifiable, Equatable {
    let entry: MusicPlaylistEntry
    let score: Int
    let reasons: [MatchReason]
    /// 版本不同（Live、Remix 等）時分數再高也只能由使用者自己決定
    var isSameVersion = true
    /// 歌名、歌手、版本與長度都相同，只是收在另一張專輯
    var isSameSong = false

    var id: String { entry.trackID }
    var isLikely: Bool { isSameVersion && score >= MatchSuggester.likelyScore }
    var isCertain: Bool { isSameVersion && score >= MatchSuggester.certainScore }
}

/// 找出自動比對不敢確定的候選。歌名相同但長度或歌手對不上、譯名不同但專輯與長度相同，都在這裡浮現
/// 校閱時每個決定都會重建索引，但候選只和 Music 資料庫與本地標籤有關，分數算過就不必再算。
/// 只在比對的佇列上使用
final class MatchSuggestionCache {
    private(set) var suggester = MatchSuggester()
    private var entries = [MusicPlaylistEntry]()
    private var tracks = [LibraryTrack]()
    private var aliases = [String: Set<String>]()
    private var scores = [String: Int?]()

    func update(entries: [MusicPlaylistEntry], tracks: [LibraryTrack], aliases: [String: Set<String>] = [:]) {
        if entries != self.entries || aliases != self.aliases {
            self.entries = entries
            self.aliases = aliases
            suggester = MatchSuggester(entries: entries, aliases: aliases)
            scores = [:]
        }
        if tracks != self.tracks {
            self.tracks = tracks
            scores = [:]
        }
    }

    func scores(for tracks: [LibraryTrack]) -> [String: Int] {
        var result = [String: Int]()
        for track in tracks {
            let score: Int?
            if let known = scores[track.path] {
                score = known
            }
            else {
                score = suggester.bestScore(for: track)
                scores[track.path] = .some(score)
            }
            if let score { result[track.path] = score }
        }
        return result
    }
}

final class MatchSuggester {
    static let minimumScore = 40
    static let likelyScore = 75
    /// 歌名、歌手、專輯與長度全部相符，才允許一次套用
    static let certainScore = 100

    private enum Points {
        static let sameTitle = 50
        static let similarTitle = 25
        static let sameArtist = 25
        static let sameAlbum = 15
        static let sameTrackNumber = 10
        static let sameLength = 10
        static let closeLength = 5
        static let distantLength = -15
        static let otherVersion = -10
    }

    private static let closeLength: TimeInterval = 6
    private static let distantLength: TimeInterval = 20
    private static let similarTitleThreshold = 0.5

    /// 比對時會看的資料，本地檔案與 Music 的歌曲用同一種寫法，兩個方向才能共用同一套評分
    struct Subject {
        let fingerprint: TitleFingerprint
        let artists: Set<String>
        let album: String
        let duration: TimeInterval
        let trackNumber: Int

        init(_ track: LibraryTrack) {
            fingerprint = TitleFingerprint(title: track.title)
            artists = TrackMatcher.artistSet(track.artist).union(TrackMatcher.artistSet(track.albumArtist ?? ""))
            album = TrackMatcher.albumKey(track.album)
            duration = track.duration
            trackNumber = track.trackNumber
        }

        /// aliases：這位歌手在本地用的其他寫法，比對時學到的
        init(_ entry: MusicPlaylistEntry, aliases: [String: Set<String>] = [:]) {
            fingerprint = TitleFingerprint(title: entry.title)
            var names = TrackMatcher.artistSet(entry.artist).union(TrackMatcher.artistSet(entry.albumArtist))
            for name in names { names.formUnion(aliases[name] ?? []) }
            artists = names
            album = TrackMatcher.albumKey(entry.album)
            duration = entry.duration
            trackNumber = entry.trackNumber
        }
    }

    struct Evaluation {
        var score = 0
        var reasons = [MatchReason]()
        var isSameVersion = true
        var isSameSong = false

        var isLikely: Bool { isSameVersion && score >= likelyScore }
    }

    private struct Candidate {
        let entry: MusicPlaylistEntry
        let subject: Subject
        let searchKey: String
    }

    private let candidates: [Candidate]
    private var byTitle = [String: [Int]]()
    private var byArtist = [String: [Int]]()
    private var byAlbum = [String: [Int]]()

    /// entries 不可重複，同一首歌只列一次
    init(entries: [MusicPlaylistEntry] = [], aliases: [String: Set<String>] = [:]) {
        candidates = entries.map { entry in
            Candidate(entry: entry, subject: Subject(entry, aliases: aliases),
                      searchKey: SearchText.normalize([entry.title, entry.artist, entry.album].joined(separator: "\n")))
        }
        for (index, candidate) in candidates.enumerated() {
            Self.titleKeys(candidate.subject.fingerprint).forEach { byTitle[$0, default: []].append(index) }
            candidate.subject.artists.forEach { byArtist[$0, default: []].append(index) }
            if !candidate.subject.album.isEmpty { byAlbum[candidate.subject.album, default: []].append(index) }
        }
    }

    /// 同一個歌名的幾種寫法：原文、羅馬拼音、去掉作品名稱的樂章
    private static func titleKeys(_ fingerprint: TitleFingerprint) -> Set<String> {
        var keys: Set<String> = [fingerprint.core]
        if let movement = fingerprint.movement { keys.insert(movement) }
        if let romanized = fingerprint.romanized { keys.insert("~" + romanized.key) }
        return keys
    }

    func suggestions(for track: LibraryTrack, limit: Int = 8) -> [MatchSuggestion] {
        let subject = Subject(track)
        var pool = Set<Int>()
        Self.titleKeys(subject.fingerprint).forEach { pool.formUnion(byTitle[$0] ?? []) }
        pool.formUnion(byAlbum[subject.album] ?? [])
        subject.artists.forEach { pool.formUnion(byArtist[$0] ?? []) }
        return Self.ranked(pool.map { suggestion(candidates[$0], for: subject) }.filter { $0.score >= Self.minimumScore }, limit: limit)
    }

    /// 使用者自己搜尋時不設門檻，自己輸入的就是想看的
    func search(_ query: String, for track: LibraryTrack, limit: Int = 40) -> [MatchSuggestion] {
        let tokens = SearchText.tokens(of: query)
        guard !tokens.isEmpty else { return [] }
        let subject = Subject(track)
        let found = candidates.filter { candidate in tokens.allSatisfy { candidate.searchKey.contains($0) } }
        return Self.ranked(found.map { suggestion($0, for: subject) }, limit: limit)
    }

    func bestScore(for track: LibraryTrack) -> Int? {
        suggestions(for: track, limit: 1).first?.score
    }

    private static func ranked(_ suggestions: [MatchSuggestion], limit: Int) -> [MatchSuggestion] {
        Array(suggestions.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.entry.title.localizedStandardCompare(rhs.entry.title) == .orderedAscending
        }.prefix(limit))
    }

    private func suggestion(_ candidate: Candidate, for subject: Subject) -> MatchSuggestion {
        let result = Self.evaluate(apple: candidate.subject, local: subject)
        return MatchSuggestion(entry: candidate.entry, score: result.score, reasons: result.reasons,
                               isSameVersion: result.isSameVersion, isSameSong: result.isSameSong)
    }

    static func evaluate(apple: Subject, local: Subject) -> Evaluation {
        var result = Evaluation()

        let sameTitle = !titleKeys(apple.fingerprint).isDisjoint(with: titleKeys(local.fingerprint))
        let similarTitle = !sameTitle && TitleSimilarity.dice(apple.fingerprint.core, local.fingerprint.core) >= similarTitleThreshold
        if sameTitle {
            result.score += Points.sameTitle
            result.reasons.append(.sameTitle)
        }
        else if similarTitle {
            result.score += Points.similarTitle
            result.reasons.append(.similarTitle)
        }

        let sameArtist = TrackMatcher.overlaps(apple.artists, local.artists)
        if sameArtist {
            result.score += Points.sameArtist
            result.reasons.append(.sameArtist)
        }

        if !apple.album.isEmpty && TrackMatcher.sameAlbum(apple.album, local.album) {
            result.score += Points.sameAlbum
            result.reasons.append(.sameAlbum)
            if local.trackNumber > 0, apple.trackNumber == local.trackNumber {
                result.score += Points.sameTrackNumber
                result.reasons.append(.sameTrackNumber)
            }
        }

        // Music 沒有回報長度的歌不能說長度差多少
        let difference = apple.duration > 0 ? abs(apple.duration - local.duration) : nil
        if let difference {
            if difference <= TrackMatcher.durationTolerance {
                result.score += Points.sameLength
                result.reasons.append(.sameLength)
            }
            else if difference <= closeLength {
                result.score += Points.closeLength
                result.reasons.append(.lengthDifference(seconds: Int(difference.rounded())))
            }
            else if difference > distantLength {
                result.score += Points.distantLength
                result.reasons.append(.lengthDifference(seconds: Int(difference.rounded())))
            }
        }

        result.isSameVersion = apple.fingerprint.versions == local.fingerprint.versions
            && apple.fingerprint.details == local.fingerprint.details
        if !result.isSameVersion {
            result.score += Points.otherVersion
            result.reasons.append(.otherVersion)
        }
        result.isSameSong = sameTitle && sameArtist && result.isSameVersion && (difference ?? .infinity) <= TrackMatcher.durationTolerance
        // 歌名和長度都對不上，只有歌手與專輯相同：是同一張專輯的另一首歌，不是候選
        if !sameTitle, !similarTitle, (difference ?? 0) > closeLength { result.score = min(result.score, minimumScore - 1) }
        return result
    }
}

enum TitleSimilarity {
    /// 字元雙連組的 Dice 係數，對語序和少數字差異不敏感
    static func dice(_ lhs: String, _ rhs: String) -> Double {
        let left = bigrams(lhs)
        let right = bigrams(rhs)
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        return 2 * Double(left.intersection(right).count) / Double(left.count + right.count)
    }

    private static func bigrams(_ text: String) -> Set<String> {
        let characters = Array(text)
        guard characters.count >= 2 else { return [] }
        return Set((0..<(characters.count - 1)).map { String(characters[$0...($0 + 1)]) })
    }
}

// MARK: - Artist aliases

/// 同一位歌手在兩邊的不同寫法。Apple Music 會把歌手名稱翻成介面語言，本地檔案通常是原文
enum ArtistAliases {
    /// 至少要有這麼多首歌佐證
    static let minimumPairs = 2
    private static let generic: Set<String> = ["variousartists", "various", "va", "群星", "合辑", "オムニバス", "unknownartist", "unknown"]

    /// 回傳 Music 的歌手名稱 → 本地檔案用的名稱
    static func learn(from pairs: [(entry: MusicPlaylistEntry, track: LibraryTrack)]) -> [String: Set<String>] {
        var counts = [String: [String: Set<String>]]()
        for (entry, track) in pairs {
            let apple = names(TrackMatcher.artistSet(entry.artist).union(TrackMatcher.artistSet(entry.albumArtist)))
            let local = names(TrackMatcher.artistSet(track.artist).union(TrackMatcher.artistSet(track.albumArtist ?? "")))
            guard !apple.isEmpty, !local.isEmpty, !TrackMatcher.overlaps(apple, local) else { continue }
            for name in apple {
                for other in local { counts[name, default: [:]][other, default: []].insert(track.path) }
            }
        }
        var aliases = [String: Set<String>]()
        for (name, others) in counts {
            let confirmed = others.filter { $0.value.count >= minimumPairs }.map(\.key)
            if !confirmed.isEmpty { aliases[name] = Set(confirmed) }
        }
        return aliases
    }

    private static func names(_ set: Set<String>) -> Set<String> {
        set.filter { !$0.hasPrefix("~") && !generic.contains($0) }
    }
}

// MARK: - Learning from matched songs

/// 一張本地專輯有好幾首都對到同一張 Music 專輯，而且曲序的對法一致，就知道這兩張是同一張專輯。
/// 其他還沒對應的歌照同樣的曲序接上（黑膠版、譯名、結尾留白不同的版本都是這種情況）。
/// 使用者手動連結的兩首就夠；自動比對的要更多首，而且佔這張專輯的一半以上
struct LinkedAlbums {
    static let minimumLinks = 2
    static let minimumMatches = 3
    static let matchedShare = 0.5
    /// 這張專輯連結過的歌最多差幾秒，其他的歌就容許差多一點點
    static let baseTolerance: TimeInterval = 4
    static let maximumTolerance: TimeInterval = 15
    /// 沒有使用者的連結當證據時，不能放得這麼寬
    static let maximumAutomaticTolerance: TimeInterval = 6
    private static let unrelatedTitles = 0.3

    private struct Key: Hashable {
        let folder: String
        let localDisc: Int
        let album: String
        let appleDisc: Int
    }

    private struct Pairing {
        /// Music 的曲序減去本地的曲序
        let offset: Int
        let tolerance: TimeInterval
        /// 連結過的歌兩邊版本標記差在哪裡，例如本地整張都寫著 (LP Version)
        let versions: Set<[Set<String>]>
        let isManual: Bool
        /// 對上了幾首
        let support: Int
    }

    private let pairings: [Key: Pairing]

    static func albumKey(of entry: MusicPlaylistEntry) -> String {
        TrackMatcher.fold(entry.album) + "\n" + TrackMatcher.fold(entry.albumArtist.isEmpty ? entry.artist : entry.albumArtist)
    }

    private static func key(_ entry: MusicPlaylistEntry, _ track: LibraryTrack) -> Key {
        Key(folder: track.folder, localDisc: max(track.discNumber, 1), album: albumKey(of: entry), appleDisc: max(entry.discNumber, 1))
    }

    /// 本地多出來的版本標記、Music 多出來的版本標記
    private static func versionDifference(_ entry: MusicPlaylistEntry, _ track: LibraryTrack) -> [Set<String>] {
        let apple = TitleFingerprint(title: entry.title).versions
        let local = TitleFingerprint(title: track.title).versions
        return [local.subtracting(apple), apple.subtracting(local)]
    }

    init(tracks: [LibraryTrack], entries: [MusicPlaylistEntry], matches: [String: LocalMatch]) {
        typealias Pair = (entry: MusicPlaylistEntry, match: LocalMatch)
        var groups = [Key: [Pair]]()
        var appleCounts = [String: Set<Int>](), localCounts = [String: Int]()
        for entry in entries where !entry.album.isEmpty && entry.trackNumber > 0 {
            appleCounts["\(Self.albumKey(of: entry))\n\(max(entry.discNumber, 1))", default: []].insert(entry.trackNumber)
            guard let match = matches[entry.trackID], match.track.trackNumber > 0 else { continue }
            groups[Self.key(entry, match.track), default: []].append((entry, match))
        }
        for track in tracks where track.trackNumber > 0 { localCounts["\(track.folder)\n\(max(track.discNumber, 1))", default: 0] += 1 }

        pairings = groups.reduce(into: [:]) { result, group in
            let (key, pairs) = group
            func pairing(_ pairs: [Pair], isManual: Bool, limit: TimeInterval) -> Pairing? {
                let offsets = Set(pairs.map { $0.entry.trackNumber - $0.match.track.trackNumber })
                guard offsets.count == 1, let offset = offsets.first else { return nil }
                let difference = pairs.filter { $0.entry.duration > 0 }.map { abs($0.entry.duration - $0.match.track.duration) }.max() ?? 0
                return Pairing(offset: offset, tolerance: min(max(Self.baseTolerance, difference * 1.5), limit),
                               versions: Set(pairs.map { Self.versionDifference($0.entry, $0.match.track) }),
                               isManual: isManual, support: Set(pairs.map(\.match.track.path)).count)
            }
            let links = pairs.filter { $0.match.confidence == .manual }
            if Set(links.map(\.match.track.path)).count >= Self.minimumLinks {
                result[key] = pairing(links, isManual: true, limit: Self.maximumTolerance)
                return
            }
            let size = min(appleCounts["\(key.album)\n\(key.appleDisc)"]?.count ?? 0, localCounts["\(key.folder)\n\(key.localDisc)"] ?? 0)
            guard let found = pairing(pairs, isManual: false, limit: Self.maximumAutomaticTolerance), found.support >= Self.minimumMatches,
                  Double(found.support) >= Double(size) * Self.matchedShare else { return }
            result[key] = found
        }
    }

    /// 已經有對應的歌也會看：配到別張專輯的檔案時，改用這張專輯裡的那一份
    func matches(tracks: [LibraryTrack], entries: [MusicPlaylistEntry], current: [String: LocalMatch], localOnly: Set<String>) -> [String: LibraryTrack] {
        guard !pairings.isEmpty else { return [:] }
        let taken = Set(current.values.map(\.track.path))
        var positions = [String: [LibraryTrack]]()
        let folders = Set(pairings.keys.map(\.folder))
        for track in tracks where track.trackNumber > 0 && !taken.contains(track.path) && !localOnly.contains(track.path) {
            let folder = track.folder
            if folders.contains(folder) { positions["\(folder)\n\(max(track.discNumber, 1))-\(track.trackNumber)", default: []].append(track) }
        }
        // 使用者連結的先看，再來是對上最多首的
        let byAlbum = Dictionary(grouping: pairings, by: \.key.album).mapValues { pairings in
            pairings.sorted { lhs, rhs in
                if lhs.value.isManual != rhs.value.isManual { return lhs.value.isManual }
                if lhs.value.support != rhs.value.support { return lhs.value.support > rhs.value.support }
                return lhs.key.folder < rhs.key.folder
            }
        }
        var result = [String: LibraryTrack]()
        for entry in entries where entry.trackNumber > 0 && Self.isOpen(entry, current[entry.trackID]) {
            for (key, pairing) in byAlbum[Self.albumKey(of: entry)] ?? [] where key.appleDisc == max(entry.discNumber, 1) {
                let place = "\(key.folder)\n\(key.localDisc)-\(entry.trackNumber - pairing.offset)"
                guard let candidates = positions[place], candidates.count == 1, let track = candidates.first,
                      entry.duration == 0 || abs(entry.duration - track.duration) <= pairing.tolerance,
                      pairing.versions.contains(Self.versionDifference(entry, track)),
                      !Self.areUnrelated(entry.title, track.title, isManual: pairing.isManual) else { continue }
                result[entry.trackID] = track
                break
            }
        }
        return result
    }

    private static func isOpen(_ entry: MusicPlaylistEntry, _ match: LocalMatch?) -> Bool {
        guard let match else { return true }
        return match.confidence == .strong
            && !TrackMatcher.sameAlbum(TrackMatcher.albumKey(match.track.album), TrackMatcher.albumKey(entry.album))
    }

    /// 兩邊是同一種文字，寫法卻完全不像：曲序剛好一樣的另一首歌。一邊是中日文、一邊是英文時看不出來，靠曲序與長度。
    /// 中日文之間的譯名有時一個字都不一樣，使用者連結過的專輯就不擋
    private static func areUnrelated(_ lhs: String, _ rhs: String, isManual: Bool) -> Bool {
        let left = TitleFingerprint(title: lhs), right = TitleFingerprint(title: rhs)
        let isLatin = (left.core.unicodeScalars.allSatisfy(\.isASCII), right.core.unicodeScalars.allSatisfy(\.isASCII))
        guard isLatin.0 == isLatin.1 else { return false }
        guard isLatin.0 else { return !isManual && Set(left.core).isDisjoint(with: right.core) }
        for one in [left.core, left.movement].compactMap({ $0 }) {
            for other in [right.core, right.movement].compactMap({ $0 }) where one.contains(other) || other.contains(one) { return false }
        }
        return TitleSimilarity.dice(left.core, right.core) < unrelatedTitles
    }
}

// MARK: - Same recording

/// Music 裡同一份錄音常同時收在單曲與專輯裡。其中一首有本地檔案，另一首就是同一個檔案
enum SameRecording {
    /// 同一份母帶在不同發行裡的長度
    static let tolerance: TimeInterval = 1

    static func matches(entries: [MusicPlaylistEntry], matches: [String: LocalMatch]) -> [String: LibraryTrack] {
        var known = [String: [(entry: MusicPlaylistEntry, fingerprint: TitleFingerprint, artists: Set<String>, match: LocalMatch)]]()
        for entry in entries where entry.duration > 0 {
            guard let match = matches[entry.trackID] else { continue }
            let fingerprint = TitleFingerprint(title: entry.title)
            known[fingerprint.core, default: []].append((entry, fingerprint, TrackMatcher.artistSet(entry.artist), match))
        }
        var result = [String: LibraryTrack]()
        for entry in entries where entry.duration > 0 && matches[entry.trackID] == nil {
            let fingerprint = TitleFingerprint(title: entry.title)
            guard let siblings = known[fingerprint.core] else { continue }
            let artists = TrackMatcher.artistSet(entry.artist)
            let isLive = TrackMatcher.isLiveAlbum(entry.album)
            let best = siblings.filter {
                $0.fingerprint.versions == fingerprint.versions && $0.fingerprint.qualifiers == fingerprint.qualifiers
                    && abs($0.entry.duration - entry.duration) <= tolerance
                    && TrackMatcher.isLiveAlbum($0.entry.album) == isLive
                    && TrackMatcher.overlaps($0.artists, artists)
                    && ($0.match.confidence == .manual || abs($0.match.track.duration - entry.duration) <= TrackMatcher.sameReleaseTolerance)
            }.min { abs($0.entry.duration - entry.duration) < abs($1.entry.duration - entry.duration) }
            if let best { result[entry.trackID] = best.match.track }
        }
        return result
    }
}

// MARK: - Two songs, one file

/// 同一張 Music 專輯裡不同曲序的兩首歌不會是同一個檔案，例如同一首歌找了三組不同的人客串。
/// 只留演出者名單最像的那一首，其他的退回串流，不要播錯版本
enum SharedFiles {
    static func separate(_ matches: inout [String: LocalMatch], entries: [MusicPlaylistEntry]) {
        var groups = [String: [MusicPlaylistEntry]]()
        for entry in entries where !entry.album.isEmpty && entry.trackNumber > 0 {
            guard let match = matches[entry.trackID], match.confidence != .manual else { continue }
            groups[LinkedAlbums.albumKey(of: entry) + "\n" + match.track.path, default: []].append(entry)
        }
        for group in groups.values where Set(group.map { [max($0.discNumber, 1), $0.trackNumber] }).count > 1 {
            guard let track = matches[group[0].trackID]?.track else { continue }
            let credits = TrackMatcher.credits(of: track)
            func rank(_ entry: MusicPlaylistEntry) -> (Double, Int, Double) {
                (TrackMatcher.agreement(credits, TrackMatcher.credits(of: entry)), entry.trackNumber == track.trackNumber ? 1 : 0,
                 -abs(entry.duration - track.duration))
            }
            guard let best = group.max(by: { rank($0) < rank($1) }) else { continue }
            let bestCredits = TrackMatcher.credits(of: best)
            // 演出者與長度都一樣，是同一份錄音收錄了兩次（例如豪華版的第二張），都用這個檔案
            for entry in group where TrackMatcher.credits(of: entry) != bestCredits || abs(entry.duration - best.duration) > SameRecording.tolerance {
                matches[entry.trackID] = nil
            }
        }
    }
}

// MARK: - Album coherence

/// 同一張專輯硬碟上有兩三份、規格也一樣時，逐首挑選會挑到不同資料夾。整張專輯改用同一份：
/// 先看使用者手動連結的是哪一份，再看哪一份的歌最齊
enum AlbumCoherence {
    static func settle(_ matches: inout [String: LocalMatch], entries: [MusicPlaylistEntry], matcher: TrackMatcher, aliases: [String: Set<String>]) {
        var albums = [String: [MusicPlaylistEntry]]()
        for entry in entries where !entry.album.isEmpty && matches[entry.trackID] != nil {
            albums[LinkedAlbums.albumKey(of: entry), default: []].append(entry)
        }
        for album in albums.values where album.count > 1 {
            // 都在同一個資料夾就不必再找別份
            guard Set(album.compactMap { matches[$0.trackID]?.track.folder }).count > 1 else { continue }
            var links = [String: Int]()
            var coverage = [String: Int]()
            var choices = [(id: String, match: LocalMatch, tracks: [LibraryTrack])]()
            for entry in album {
                guard let match = matches[entry.trackID] else { continue }
                if match.confidence == .manual {
                    links[match.track.folder, default: 0] += 1
                    continue
                }
                let tracks = matcher.equivalents(of: match, for: entry, aliases: aliases)
                choices.append((entry.trackID, match, tracks))
                for folder in Set(tracks.map(\.folder)) { coverage[folder, default: 0] += 1 }
            }
            func isBetter(_ lhs: String, _ rhs: String) -> Bool {
                let left = (links[lhs] ?? 0, coverage[lhs] ?? 0), right = (links[rhs] ?? 0, coverage[rhs] ?? 0)
                return left != right ? left > right : lhs < rhs
            }
            for choice in choices where choice.tracks.count > 1 {
                guard let best = choice.tracks.min(by: { isBetter($0.folder, $1.folder) }), best.path != choice.match.track.path else { continue }
                matches[choice.id] = LocalMatch(track: best, confidence: choice.match.confidence)
            }
        }
    }
}

// MARK: - Fallback matching

/// 歌名比對找不到時的後備。每一種都要求很強的旁證，寧可留給使用者校閱也不要配錯
struct MatchFallback {
    /// 曲序對得上的歌，長度可以差這麼多（同一張專輯在不同地區的版本常差一兩秒）
    static let alignedTolerance: TimeInterval = 2.5
    /// 只靠專輯名稱對齊時（歌手是譯名的古典專輯），每首的長度要更接近：同名的專輯很多
    static let albumNameTolerance: TimeInterval = 1.5
    /// 歌名相同、歌手對不上時，長度要幾乎一樣
    static let titleOnlyTolerance: TimeInterval = 1.0
    /// 歌名完全不能比的時候，長度要一模一樣，也就是同一份母帶。
    /// 實際資料裡正確的配對都在 0.01 秒內，同專輯長度相近的另一首歌差 0.6 秒以上
    static let identicalLength: TimeInterval = 0.1
    static let minimumAlignedTracks = 3
    static let alignedShare = 0.8
    /// 太短的歌名（例如 "Go"）不夠獨特
    static let minimumTitleLength = 4

    private struct Song {
        let fingerprint: TitleFingerprint
        let artists: Set<String>
        let album: String
    }

    private let tracks: [LibraryTrack]
    private let entries: [MusicPlaylistEntry]
    private let matcher: TrackMatcher
    private let aliases: [String: Set<String>]

    init(tracks: [LibraryTrack], entries: [MusicPlaylistEntry], matcher: TrackMatcher, aliases: [String: Set<String>] = [:]) {
        self.tracks = tracks
        self.entries = entries
        self.matcher = matcher
        self.aliases = aliases
    }

    /// 回傳歌曲 ID → 本地檔案。已經配到的歌與檔案不再動
    func matches(skipping matched: Set<String>, taken: Set<String>) -> [String: LibraryTrack] {
        var result = [String: LibraryTrack]()
        var matched = matched
        var taken = taken
        func add(_ found: [String: LibraryTrack]) {
            for (id, track) in found where result[id] == nil {
                result[id] = track
                matched.insert(id)
                taken.insert(track.path)
            }
        }
        add(alignedAlbums(skipping: matched))
        add(movements(skipping: matched, taken: taken))
        add(sameReleaseAndLength(skipping: matched, taken: taken))
        add(translatedSingles(skipping: matched, taken: taken))
        add(sameTitleAndLength(skipping: matched, taken: taken))
        return result
    }

    private func artists(of entry: MusicPlaylistEntry) -> Set<String> {
        var names = TrackMatcher.artistSet(entry.artist).union(TrackMatcher.artistSet(entry.albumArtist))
        for name in names { names.formUnion(aliases[name] ?? []) }
        return names
    }

    private func artists(of track: LibraryTrack) -> Set<String> {
        TrackMatcher.artistSet(track.artist).union(TrackMatcher.artistSet(track.albumArtist ?? ""))
    }

    // MARK: Whole albums

    /// 同一位歌手的專輯，曲序與每首的長度都對得上，就是同一張專輯，即使歌名或專輯名稱是另一種語言
    /// （例如 DUSTCELL 的「Honey Bee」與「蜜蜂」、「HIKARI」與「光」）
    func alignedAlbums(skipping matched: Set<String>) -> [String: LibraryTrack] {
        struct Album {
            var artists = Set<String>()
            var name = ""
            var tracks = [String: LibraryTrack]()
            var entries = [String: MusicPlaylistEntry]()
        }
        func position(_ disc: Int, _ number: Int) -> String { "\(max(disc, 1))-\(number)" }

        var local = [String: Album]()
        for track in tracks where track.trackNumber > 0 {
            var album = local[track.folder, default: Album()]
            album.artists.formUnion(artists(of: track))
            if album.name.isEmpty { album.name = TrackMatcher.albumKey(track.album) }
            album.tracks[position(track.discNumber, track.trackNumber)] = track
            local[track.folder] = album
        }
        var apple = [String: Album]()
        for entry in entries where entry.trackNumber > 0 && !entry.album.isEmpty {
            let key = TrackMatcher.fold(entry.album) + "\n" + TrackMatcher.fold(entry.albumArtist.isEmpty ? entry.artist : entry.albumArtist)
            var album = apple[key, default: Album()]
            album.artists.formUnion(artists(of: entry))
            album.name = TrackMatcher.albumKey(entry.album)
            album.entries[position(entry.discNumber, entry.trackNumber)] = entry
            apple[key] = album
        }

        var result = [String: LibraryTrack]()
        let appleAlbums = apple.values.filter { $0.entries.count >= Self.minimumAlignedTracks }
        // 每張本地專輯和每張 Music 專輯都比一次太慢。先用「同一個曲序、長度相近」投票，只看票數夠的組合
        var byPosition = [String: [(duration: TimeInterval, album: Int)]]()
        for (index, album) in appleAlbums.enumerated() {
            for (key, entry) in album.entries where entry.duration > 0 { byPosition[key, default: []].append((entry.duration, index)) }
        }
        for album in local.values where album.tracks.count >= Self.minimumAlignedTracks {
            var votes = [Int: Int]()
            for (key, track) in album.tracks {
                for item in byPosition[key] ?? [] where abs(item.duration - track.duration) <= Self.alignedTolerance {
                    votes[item.album, default: 0] += 1
                }
            }
            for (index, count) in votes where count >= Self.minimumAlignedTracks {
                let candidate = appleAlbums[index]
                // 歌手相同，或歌手是譯名但專輯名稱相同（古典專輯）。後者每首的長度要更接近
                let sameArtist = TrackMatcher.overlaps(album.artists, candidate.artists)
                guard sameArtist || TrackMatcher.sameAlbum(album.name, candidate.name) else { continue }
                let tolerance = sameArtist ? Self.alignedTolerance : Self.albumNameTolerance
                var pairs = [(MusicPlaylistEntry, LibraryTrack)]()
                for (key, track) in album.tracks {
                    guard let entry = candidate.entries[key], entry.duration > 0,
                          abs(entry.duration - track.duration) <= tolerance else { continue }
                    pairs.append((entry, track))
                }
                let needed = max(Self.minimumAlignedTracks,
                                 Int((Double(min(album.tracks.count, candidate.entries.count)) * Self.alignedShare).rounded(.up)))
                guard pairs.count >= needed else { continue }
                for (entry, track) in pairs where !matched.contains(entry.trackID) && result[entry.trackID] == nil {
                    // 版本不同（例如一邊是 Live）時曲序剛好對上也不算
                    guard TitleFingerprint(title: entry.title).versions == TitleFingerprint(title: track.title).versions else { continue }
                    result[entry.trackID] = track
                }
            }
        }
        return result
    }

    // MARK: Movements

    /// 樂章名稱夠長才算獨特（"nessundorma"）；"allegro" 這種到處都有
    static let distinctiveMovementLength = 10

    /// 古典與歌劇：一邊的曲名帶作品名稱（"Symphony No. 8 in G Major, Op. 88: IV. Allegro ma non troppo"），
    /// 另一邊只有樂章（"4. Allegro ma non troppo"），歌手又是譯名。專輯名稱、曲序與長度都相同才考慮；
    /// 同名的專輯很多（Vivaldi: The Four Seasons 有無數個版本），所以還要再滿足其中一項：
    /// 同一張專輯有兩個以上的樂章這樣對上，或樂章名稱夠獨特。已經知道歌手另有其人時不採用
    func movements(skipping matched: Set<String>, taken: Set<String>) -> [String: LibraryTrack] {
        var groups = [String: [(entry: MusicPlaylistEntry, track: LibraryTrack, key: String)]]()
        for entry in entries where !matched.contains(entry.trackID) {
            guard let found = matcher.movementCandidates(for: entry, excluding: taken), found.tracks.count == 1,
                  let track = found.tracks.first else { continue }
            // 這位演出者在本地用的名字已經知道了，卻不是這個檔案的歌手：是另一位演出者的錄音
            let names = TrackMatcher.artistSet(entry.artist).union(TrackMatcher.artistSet(entry.albumArtist))
            let known = names.reduce(into: Set<String>()) { $0.formUnion(aliases[$1] ?? []) }
            let localNames = artists(of: track)
            if !known.isEmpty, !localNames.isEmpty, !TrackMatcher.overlaps(known, localNames) { continue }
            groups[track.folder + "\n" + TrackMatcher.albumKey(entry.album), default: []].append((entry, track, found.key))
        }
        var result = [String: LibraryTrack]()
        for group in groups.values {
            let files = Set(group.map(\.track.path))
            for item in group where files.count >= 2 || item.key.count >= Self.distinctiveMovementLength {
                // 兩首歌指向同一個檔案時，是同一首歌的兩筆資料，都算
                result[item.entry.trackID] = item.track
            }
        }
        return result
    }

    // MARK: Same release, same length

    /// 歌手與專輯都相同、長度一模一樣，而且專輯裡兩邊都只剩這一首對不上：歌名只是拼法或語言不同
    /// （例如 "Fraction--Acoustic-Version-" 與 "Fractions (Acoustic Version)"、「海の幽霊」與 "Spirits of the Sea"）。
    /// 歌名看不出關聯時，曲序也要相同
    func sameReleaseAndLength(skipping matched: Set<String>, taken: Set<String>) -> [String: LibraryTrack] {
        var localByAlbum = [String: [(track: LibraryTrack, fingerprint: TitleFingerprint)]]()
        for track in tracks where !taken.contains(track.path) {
            let key = TrackMatcher.albumKey(track.album)
            if !key.isEmpty { localByAlbum[key, default: []].append((track, TitleFingerprint(title: track.title))) }
        }
        guard !localByAlbum.isEmpty else { return [:] }
        var appleByAlbum = [String: [(entry: MusicPlaylistEntry, fingerprint: TitleFingerprint)]]()
        for entry in entries {
            let key = TrackMatcher.albumKey(entry.album)
            if !key.isEmpty { appleByAlbum[key, default: []].append((entry, TitleFingerprint(title: entry.title))) }
        }

        var result = [String: LibraryTrack]()
        // 專輯名稱一邊包含另一邊也算相同（「鳥鳥鳥 Bird and Reflections」）。組合有上百萬個，用位元組比對才夠快
        let localKeys = localByAlbum.keys.map { (key: $0, bytes: Array($0.utf8), length: $0.count) }
        for (key, group) in appleByAlbum where group.contains(where: { !matched.contains($0.entry.trackID) }) {
            // 這張專輯裡已經配到的歌名。本地同名的檔案是另一份重複的，不是缺對應的那一首
            let settled = Set(group.filter { matched.contains($0.entry.trackID) }.map(\.fingerprint.core))
            let bytes = Array(key.utf8)
            let length = key.count
            let locals = localKeys.filter { local in
                if local.bytes == bytes { return true }
                guard min(local.length, length) >= 4 else { return false }
                return Self.contains(local.bytes, bytes) || Self.contains(bytes, local.bytes)
            }.flatMap { localByAlbum[$0.key] ?? [] }
                .filter { !settled.contains($0.fingerprint.core) }
            guard !locals.isEmpty else { continue }
            let open = group.filter { !matched.contains($0.entry.trackID) && $0.entry.duration > 0 }
            for item in open {
                let names = artists(of: item.entry)
                let eligible = locals.filter { local in
                    guard local.fingerprint.versions == item.fingerprint.versions else { return false }
                    let localNames = artists(of: local.track)
                    return localNames.isEmpty || TrackMatcher.overlaps(names, localNames)
                }
                // 先找長度一模一樣的；專輯裡常有兩首歌只差不到一秒，放寬之後就分不出來
                var tolerance = Self.identicalLength
                var near = eligible.filter { abs($0.track.duration - item.entry.duration) <= tolerance }
                if near.isEmpty {
                    tolerance = Self.titleOnlyTolerance
                    near = eligible.filter { abs($0.track.duration - item.entry.duration) <= tolerance }
                }
                guard near.count == 1, let local = near.first else { continue }
                let rivals = Set(open.filter { abs($0.entry.duration - local.track.duration) <= tolerance }.map(\.fingerprint.core))
                guard rivals.count == 1 else { continue }
                // 曲序相同，或歌名只是拼法不同而且長度一模一樣。兩樣都沒有的，只是同專輯裡長度相近的另一首歌
                let number = local.track.trackNumber
                let sameNumber = number > 0 && number == item.entry.trackNumber
                let sameSpelling = Self.isSimilar(local.fingerprint.core, item.fingerprint.core)
                    && abs(local.track.duration - item.entry.duration) <= Self.identicalLength
                guard sameNumber || sameSpelling else { continue }
                result[item.entry.trackID] = local.track
            }
        }
        return result
    }

    private static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard needle.count <= haystack.count, !needle.isEmpty else { return false }
        return haystack.withUnsafeBytes { whole in
            needle.withUnsafeBytes { part in
                memmem(whole.baseAddress, whole.count, part.baseAddress, part.count) != nil
            }
        }
    }

    // MARK: Translated singles

    /// 太大的專輯不算單曲：長度一模一樣的巧合在三十首的原聲帶裡很常見
    static let maximumSingleTracks = 3

    /// 單曲的歌名一邊是原文、一邊是翻譯（例如 9Lana 的「Midnight Parade」與「ヨフケノパレエド」），沒有任何文字可比。
    /// 同一位歌手、本地是單曲、長度一模一樣、年份不衝突，而且這位歌手兩邊都只有這一首符合時才採用。
    /// 本地的單曲是專輯名稱等於歌名，或資料夾裡只有兩三首（單曲加伴奏）而 Music 那邊是「- Single」；
    /// Music 那邊可以是單曲，也可以是後來收進專輯的同一首歌。伴奏版與原曲長度一樣，所以版本不同的不算對手
    func translatedSingles(skipping matched: Set<String>, taken: Set<String>) -> [String: LibraryTrack] {
        func isTitleSingle(_ fingerprint: TitleFingerprint, album: String) -> Bool {
            let key = TrackMatcher.albumKey(album)
            return !key.isEmpty && key == fingerprint.core
        }
        /// Music 的單曲專輯名稱都有「- Single」
        func isStoreSingle(_ album: String) -> Bool { TrackMatcher.fold(album).hasSuffix(" - single") }

        var folderSize = [String: Int]()
        for track in tracks { folderSize[track.folder, default: 0] += 1 }
        typealias Local = (track: LibraryTrack, fingerprint: TitleFingerprint, artists: Set<String>, isTitleSingle: Bool, isSmallRelease: Bool)
        let locals = tracks.filter { !taken.contains($0.path) }.compactMap { track -> Local? in
            let fingerprint = TitleFingerprint(title: track.title)
            let names = artists(of: track)
            guard !names.isEmpty else { return nil }
            let titleSingle = isTitleSingle(fingerprint, album: track.album)
            let small = (folderSize[track.folder] ?? 0) <= Self.maximumSingleTracks && !TrackMatcher.albumKey(track.album).isEmpty
            return titleSingle || small ? (track, fingerprint, names, titleSingle, small) : nil
        }
        guard !locals.isEmpty else { return [:] }
        let localsByLength = locals.sorted { $0.track.duration < $1.track.duration }
        typealias Apple = (entry: MusicPlaylistEntry, fingerprint: TitleFingerprint, artists: Set<String>, isSingle: Bool)
        let open = entries.filter { !matched.contains($0.trackID) && $0.duration > 0 }.map { entry -> Apple in
            let fingerprint = TitleFingerprint(title: entry.title)
            return (entry, fingerprint, artists(of: entry), isTitleSingle(fingerprint, album: entry.album) || isStoreSingle(entry.album))
        }

        let openByLength = open.sorted { $0.entry.duration < $1.entry.duration }
        /// 依長度排好的陣列裡，長度在 center ± radius 的那一段
        func window<T>(_ sorted: [T], center: TimeInterval, radius: TimeInterval, length: (T) -> TimeInterval) -> ArraySlice<T> {
            var low = 0, high = sorted.count
            while low < high {
                let mid = (low + high) / 2
                if length(sorted[mid]) < center - radius { low = mid + 1 } else { high = mid }
            }
            var end = low
            while end < sorted.count, length(sorted[end]) <= center + radius { end += 1 }
            return sorted[low..<end]
        }

        var result = [String: LibraryTrack]()
        for single in open {
            func fits(_ local: Local) -> Bool {
                abs(local.track.duration - single.entry.duration) <= Self.identicalLength
                    && local.fingerprint.versions == single.fingerprint.versions
                    && TrackMatcher.overlaps(single.artists, local.artists)
                    // 單曲對單曲，或本地的單曲後來收進專輯；本地只是小資料夾時，Music 那邊一定要是單曲
                    && (local.isTitleSingle || single.isSingle)
            }
            let near = window(localsByLength, center: single.entry.duration, radius: Self.identicalLength) { $0.track.duration }.filter(fits)
            guard near.count == 1, let local = near.first,
                  Self.isTranslation(local.fingerprint.core, single.fingerprint.core),
                  (local.track.year ?? 0) == 0 || single.entry.year == 0 || local.track.year == single.entry.year else { continue }
            let rivals = Set(window(openByLength, center: local.track.duration, radius: Self.titleOnlyTolerance) { $0.entry.duration }.filter {
                $0.fingerprint.versions == local.fingerprint.versions && TrackMatcher.overlaps($0.artists, local.artists)
            }.map(\.fingerprint.core))
            guard rivals.count == 1 else { continue }
            result[single.entry.trackID] = local.track
        }
        return result
    }

    /// 拼法略有不同的同一個歌名：一邊包含另一邊（"Fraction" 與 "Fractions"、「嗜愛動物」與「嗜愛動物 Loveholic」），
    /// 或只差一兩個字（「小棉針」與「小綿針」）
    static func isSimilar(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        let (shorter, longer) = lhs.count < rhs.count ? (Array(lhs), Array(rhs)) : (Array(rhs), Array(lhs))
        guard shorter.count >= 2 else { return false }
        if shorter.count >= 3, String(longer).contains(String(shorter)) { return true }
        let allowed = max(1, shorter.count / 5)
        guard longer.count - shorter.count <= allowed else { return false }
        var previous = Array(0...shorter.count)
        for (row, character) in longer.enumerated() {
            var current = [row + 1] + Array(repeating: 0, count: shorter.count)
            for column in 0..<shorter.count {
                current[column + 1] = min(previous[column + 1] + 1, current[column] + 1, previous[column] + (shorter[column] == character ? 0 : 1))
            }
            previous = current
        }
        return previous[shorter.count] <= allowed
    }

    /// 一邊只有拉丁字母、另一邊有中日文字：可能是翻譯或原文。兩邊都是英文卻不同，就是不同的歌
    private static func isTranslation(_ lhs: String, _ rhs: String) -> Bool {
        func isLatin(_ text: String) -> Bool { text.unicodeScalars.allSatisfy(\.isASCII) }
        return isLatin(lhs) != isLatin(rhs)
    }

    // MARK: Same title and length

    /// 歌手是在地化譯名、又收在不同專輯時（例如 André Rieu 與「安德烈・瑞歐」），只剩歌名與長度可比。
    /// 只有在本地只有一個檔案、Music 裡也只有同一位演出者的這一首時才採用
    func sameTitleAndLength(skipping matched: Set<String>, taken: Set<String>) -> [String: LibraryTrack] {
        var byCore = [String: [(entry: MusicPlaylistEntry, fingerprint: TitleFingerprint)]]()
        for entry in entries {
            let fingerprint = TitleFingerprint(title: entry.title)
            byCore[fingerprint.core, default: []].append((entry, fingerprint))
        }

        var result = [String: LibraryTrack]()
        for (core, list) in byCore where core.count >= Self.minimumTitleLength {
            for item in list where !matched.contains(item.entry.trackID) && item.entry.duration > 0 {
                let locals = matcher.tracks(matching: item.fingerprint, duration: item.entry.duration, tolerance: Self.titleOnlyTolerance)
                guard locals.count == 1, let track = locals.first, !taken.contains(track.path) else { continue }
                // Music 裡同名、長度相近的歌都要是同一位演出者，否則可能是另一個人的翻唱
                let rivals = list.filter {
                    $0.fingerprint.versions == item.fingerprint.versions && abs($0.entry.duration - track.duration) <= TrackMatcher.sameReleaseTolerance
                }
                let performer = TrackMatcher.artistSet(item.entry.artist)
                guard rivals.allSatisfy({ TrackMatcher.overlaps(TrackMatcher.artistSet($0.entry.artist), performer) }) else { continue }
                // 歌名相同、長度相同但本地是另一位歌手，而且兩邊的專輯也不同：只在兩邊的歌手名稱寫法完全不同時才接受，
                // 名稱寫法相近卻對不上（例如不同的英文名字）代表真的是不同人
                let localArtists = artists(of: track)
                guard localArtists.isEmpty || TrackMatcher.overlaps(localArtists, performer) || !Self.sameScript(localArtists, performer) else { continue }
                result[item.entry.trackID] = track
            }
        }
        return result
    }

    /// 兩邊的名字都是拉丁字母時，對不上就是不同的人；一邊是中文或日文的譯名時才可能是同一個人
    private static func sameScript(_ lhs: Set<String>, _ rhs: Set<String>) -> Bool {
        func isLatin(_ names: Set<String>) -> Bool {
            names.allSatisfy { $0.unicodeScalars.allSatisfy { $0.isASCII } }
        }
        return isLatin(lhs) == isLatin(rhs)
    }
}
