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

        var resolution = MatchResolution()
        func record(_ entry: MusicPlaylistEntry, _ match: LocalMatch) {
            resolution.matches[entry.trackID] = match
            if resolution.apple[match.track.path] == nil { resolution.apple[match.track.path] = entry }
            if entry.isFavorite == true { resolution.favorites.insert(match.track.path) }
        }

        for entry in entries {
            let link = links.isEmpty ? nil
                : linkedByID[entry.trackID] ?? linkedBySong[ManualLink.songKey(title: entry.title, artist: entry.artist, album: entry.album)]
            let match = link.flatMap { tracksByPath[$0.path] }.map { LocalMatch(track: $0, confidence: .manual) } ?? matcher.match(entry)
            if let match { record(entry, match) }
        }

        // 已經配好的歌（包含使用者手動連結的）透露了歌手的另一種寫法，例如 André Rieu 就是 安德烈・瑞歐。
        // 知道之後再比一次，歌名與長度相同的歌就對得上了
        let byID = Dictionary(entries.map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })
        let aliases = ArtistAliases.learn(from: resolution.matches.compactMap { id, match in byID[id].map { ($0, match.track) } })
        if !aliases.isEmpty {
            for entry in entries where resolution.matches[entry.trackID] == nil {
                if let match = matcher.match(entry, aliases: aliases) { record(entry, match) }
            }
        }

        // 歌名對不上時的後備，每一種都要有很強的旁證
        let fallback = MatchFallback(tracks: tracks, entries: entries, matcher: matcher, aliases: aliases)
        for (entryID, track) in fallback.matches(skipping: Set(resolution.matches.keys), taken: Set(resolution.apple.keys)) {
            guard let entry = byID[entryID] else { continue }
            record(entry, LocalMatch(track: track, confidence: .strong))
        }
        return resolution
    }

    /// 同一首歌硬碟上有兩份時，自動比對只選一份，另一份會留在未匹配。
    /// 回傳這些檔案與被選中的那一份，它們其實不缺對應的歌曲
    static func duplicates(in tracks: [LibraryTrack], scores: [String: Int], suggester: MatchSuggester,
                           matches: [String: LocalMatch]) -> [String: LibraryTrack] {
        var result = [String: LibraryTrack]()
        for track in tracks where (scores[track.path] ?? 0) >= MatchSuggester.certainScore {
            guard let best = suggester.suggestions(for: track, limit: 1).first, best.isCertain,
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

struct MatchSuggestion: Identifiable, Equatable {
    let entry: MusicPlaylistEntry
    let score: Int
    let reasons: [String]
    /// 版本不同（Live、Remix 等）時分數再高也只能由使用者自己決定
    var isSameVersion = true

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
    private var scores = [String: Int?]()

    func update(entries: [MusicPlaylistEntry], tracks: [LibraryTrack]) {
        if entries != self.entries {
            self.entries = entries
            suggester = MatchSuggester(entries: entries)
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

    private struct Candidate {
        let entry: MusicPlaylistEntry
        let fingerprint: TitleFingerprint
        let artists: Set<String>
        let album: String
        let searchKey: String
    }

    private struct Subject {
        let track: LibraryTrack
        let fingerprint: TitleFingerprint
        let artists: Set<String>
        let album: String
    }

    private let candidates: [Candidate]
    private var byTitle = [String: [Int]]()
    private var byArtist = [String: [Int]]()
    private var byAlbum = [String: [Int]]()

    /// entries 不可重複，同一首歌只列一次
    init(entries: [MusicPlaylistEntry] = []) {
        candidates = entries.map { entry in
            Candidate(entry: entry,
                      fingerprint: TitleFingerprint(title: entry.title),
                      artists: TrackMatcher.artistSet(entry.artist).union(TrackMatcher.artistSet(entry.albumArtist)),
                      album: TrackMatcher.albumKey(entry.album),
                      searchKey: SearchText.normalize([entry.title, entry.artist, entry.album].joined(separator: "\n")))
        }
        for (index, candidate) in candidates.enumerated() {
            byTitle[candidate.fingerprint.core, default: []].append(index)
            candidate.artists.forEach { byArtist[$0, default: []].append(index) }
            if !candidate.album.isEmpty { byAlbum[candidate.album, default: []].append(index) }
        }
    }

    func suggestions(for track: LibraryTrack, limit: Int = 8) -> [MatchSuggestion] {
        let subject = Self.subject(for: track)
        var pool = Set(byTitle[subject.fingerprint.core] ?? [])
        pool.formUnion(byAlbum[subject.album] ?? [])
        subject.artists.forEach { pool.formUnion(byArtist[$0] ?? []) }
        return Self.ranked(pool.map { evaluate(candidates[$0], for: subject) }.filter { $0.score >= Self.minimumScore }, limit: limit)
    }

    /// 使用者自己搜尋時不設門檻，自己輸入的就是想看的
    func search(_ query: String, for track: LibraryTrack, limit: Int = 40) -> [MatchSuggestion] {
        let tokens = SearchText.tokens(of: query)
        guard !tokens.isEmpty else { return [] }
        let subject = Self.subject(for: track)
        let found = candidates.filter { candidate in tokens.allSatisfy { candidate.searchKey.contains($0) } }
        return Self.ranked(found.map { evaluate($0, for: subject) }, limit: limit)
    }

    func bestScore(for track: LibraryTrack) -> Int? {
        suggestions(for: track, limit: 1).first?.score
    }

    private static func subject(for track: LibraryTrack) -> Subject {
        Subject(track: track,
                fingerprint: TitleFingerprint(title: track.title),
                artists: TrackMatcher.artistSet(track.artist).union(TrackMatcher.artistSet(track.albumArtist ?? "")),
                album: TrackMatcher.albumKey(track.album))
    }

    private static func ranked(_ suggestions: [MatchSuggestion], limit: Int) -> [MatchSuggestion] {
        Array(suggestions.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.entry.title.localizedStandardCompare(rhs.entry.title) == .orderedAscending
        }.prefix(limit))
    }

    private func evaluate(_ candidate: Candidate, for subject: Subject) -> MatchSuggestion {
        var score = 0
        var reasons = [String]()

        if candidate.fingerprint.core == subject.fingerprint.core {
            score += Points.sameTitle
            reasons.append(String(localized: "歌名相同"))
        }
        else if Self.titleSimilarity(candidate.fingerprint.core, subject.fingerprint.core) >= Self.similarTitleThreshold {
            score += Points.similarTitle
            reasons.append(String(localized: "歌名相近"))
        }

        if TrackMatcher.overlaps(candidate.artists, subject.artists) {
            score += Points.sameArtist
            reasons.append(String(localized: "歌手相同"))
        }

        let sameAlbum = !candidate.album.isEmpty && TrackMatcher.sameAlbum(candidate.album, subject.album)
        if sameAlbum {
            score += Points.sameAlbum
            reasons.append(String(localized: "專輯相同"))
            if subject.track.trackNumber > 0, candidate.entry.trackNumber == subject.track.trackNumber {
                score += Points.sameTrackNumber
                reasons.append(String(localized: "音軌相同"))
            }
        }

        let difference = abs(candidate.entry.duration - subject.track.duration)
        if difference <= TrackMatcher.durationTolerance {
            score += Points.sameLength
            reasons.append(String(localized: "長度相同"))
        }
        else if difference <= Self.closeLength {
            score += Points.closeLength
            reasons.append(String(localized: "長度差 \(Int(difference.rounded())) 秒"))
        }
        else if difference > Self.distantLength {
            score += Points.distantLength
            reasons.append(String(localized: "長度差 \(Int(difference.rounded())) 秒"))
        }

        let isSameVersion = candidate.fingerprint.versions == subject.fingerprint.versions
            && candidate.fingerprint.details == subject.fingerprint.details
        if !isSameVersion {
            score += Points.otherVersion
            reasons.append(String(localized: "版本可能不同"))
        }
        return MatchSuggestion(entry: candidate.entry, score: score, reasons: reasons, isSameVersion: isSameVersion)
    }

    /// 字元雙連組的 Dice 係數，對語序和少數字差異不敏感
    private static func titleSimilarity(_ lhs: String, _ rhs: String) -> Double {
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
                let locals = matcher.tracks(matching: item.fingerprint).filter { abs($0.duration - item.entry.duration) <= Self.titleOnlyTolerance }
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
