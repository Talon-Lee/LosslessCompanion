//
//  AlbumGrouping.swift
//  LosslessCompanion
//
//  決定每個檔案屬於哪一張專輯。專輯以資料夾為準，但同一個資料夾可能放了好幾張專輯或單曲，
//  這時再依專輯標籤分開。同一張專輯的標籤寫法不一定相同（碟號、EP、版本名稱、不同歌手），那些仍算同一張。
//  反過來，分碟的子資料夾與使用者的合併只看資料夾，裡面換成毫不相干的專輯時也要分開。
//

import Foundation

/// 認得出一張專輯的名稱與歌手
struct AlbumIdentity: Codable, Equatable {
    private(set) var names = Set<String>()
    private(set) var artists = Set<String>()

    init() {}

    /// 沒有專輯標籤的歌不算，那個名稱是用資料夾補的
    init(tracks: [LibraryTrack]) {
        for track in tracks where track.hasAlbumTag != false {
            names.formUnion([TrackMatcher.albumKey(track.album), AlbumFolderSplit.key(of: track.album)].filter { !$0.isEmpty })
            artists.formUnion(TrackMatcher.artistSet(track.artist).union(TrackMatcher.artistSet(track.albumArtist ?? "")))
        }
    }

    mutating func formUnion(_ other: Self) {
        names.formUnion(other.names)
        artists.formUnion(other.artists)
    }

    func sharesName(with other: Self) -> Bool {
        names.contains { name in other.names.contains { TrackMatcher.sameAlbum(name, $0) } }
    }

    func sharesArtist(with other: Self) -> Bool {
        TrackMatcher.overlaps(artists, other.artists)
    }

    /// 名稱不像，歌手也完全不同。有一邊沒有標籤就說不準，不算
    func isUnrelated(to other: Self) -> Bool {
        guard !names.isEmpty, !other.names.isEmpty, !artists.isEmpty, !other.artists.isEmpty else { return false }
        return !sharesName(with: other) && !sharesArtist(with: other)
    }
}

struct AlbumGrouping {
    /// 資料夾路徑裡不會出現的字元
    private static let separator: Character = "\u{1F}"

    private let merges: AlbumMergeLookup
    /// 每個檔案所在的專輯，還沒套用使用者的合併。資料夾裡只有一張專輯時就是資料夾的路徑
    private let parts: [String: String]

    /// tracks 要是完整的音樂庫：只拿其中幾首來分，同一張專輯前後會得到不同的 ID
    init(tracks: [LibraryTrack], merges: AlbumMergeLookup = AlbumMergeLookup()) {
        self.merges = merges
        var folders = [String: [LibraryTrack]]()
        for track in tracks { folders[LibraryBrowser.albumFolder(of: track), default: []].append(track) }

        var parts = [String: String]()
        for (folder, members) in folders {
            let split: [String: String]?
            if merges.contains(folder) {
                // 使用者把整個資料夾併進某張專輯時，照使用者的決定；合併之後才放進來的別張專輯不算
                split = merges.contents(of: folder).flatMap { AlbumFolderSplit.strays(in: members, of: folder, besides: $0) }
            }
            else {
                split = AlbumFolderSplit.keys(for: members, in: folder)
                    ?? Self.mergedKey(of: members, in: folder, merges: merges).map { AlbumFolderSplit.every(members, as: $0) }
            }
            for track in members { parts[track.path] = split?[track.path].map { Self.id(folder: folder, key: $0) } ?? folder }
        }
        self.parts = parts
    }

    /// 合併之前的專輯
    func part(of track: LibraryTrack) -> String {
        parts[track.path] ?? LibraryBrowser.albumFolder(of: track)
    }

    func group(of part: String) -> String {
        merges.group(of: part)
    }

    func merge(for group: String) -> AlbumMerge? {
        merges.merge(for: group)
    }

    /// 資料夾裡的其他專輯移走之後只剩一張，之前單獨合併過的那一張還是要認得
    private static func mergedKey(of tracks: [LibraryTrack], in folder: String, merges: AlbumMergeLookup) -> String? {
        Set(tracks.map(\.album)).map(AlbumFolderSplit.key).first { merges.contains(id(folder: folder, key: $0)) }
    }

    private static func id(folder: String, key: String) -> String {
        folder + String(separator) + key
    }

    static func folder(ofID id: String) -> String {
        id.firstIndex(of: separator).map { String(id[..<$0]) } ?? id
    }
}

/// 一個資料夾裡有幾張專輯
enum AlbumFolderSplit {
    fileprivate struct Part {
        let key: String
        var identity: AlbumIdentity
        var positions: Set<[Int]>
        var tracks: [LibraryTrack]
    }

    /// 分碟的資料夾有這麼多個，每一碟又都是不同的專輯時，是收錄好幾張專輯的套裝
    private static let boxSetDiscs = 3

    /// 只有一張專輯時回傳 nil，否則是每個檔案路徑對應的專輯代號
    static func keys(for tracks: [LibraryTrack], in folder: String) -> [String: String]? {
        guard Set(tracks.map(\.album)).count > 1 else { return nil }
        let folderName = URL(fileURLWithPath: folder).lastPathComponent
        let certain = tracks.filter { hasOwnAlbum($0, folderName: folderName) }
        let loose = joined(Dictionary(grouping: certain.filter { $0.folder == folder }) { key(of: $0.album) })
        var parts = loose
        for disc in discs(certain.filter { $0.folder != folder }, all: tracks, folderName: folderName) {
            if let index = parts.firstIndex(where: { $0.identity.sharesName(with: disc.identity) }) { parts[index].absorb(disc) }
            else if loose.count == 1, !loose[0].identity.isUnrelated(to: disc.identity) { parts[0].absorb(disc) }
            else { parts.append(disc) }
        }
        guard parts.count > 1 else { return nil }

        var keys = [String: String]()
        for part in parts {
            for track in part.tracks { keys[track.path] = part.key }
        }
        // 說不準的檔案：名稱對得上就跟著那一張，否則自己一組，不要硬塞進別張專輯
        for track in tracks where keys[track.path] == nil {
            let name = key(of: track.album)
            keys[track.path] = parts.first { $0.identity.names.contains(name) }?.key ?? ""
        }
        return keys
    }

    /// 合併過的資料夾裡，和那次合併毫不相干的專輯。沒有的話回傳 nil
    static func strays(in tracks: [LibraryTrack], of folder: String, besides contents: MergedContents) -> [String: String]? {
        let strays = Dictionary(grouping: tracks) { key(of: $0.album) }.values.filter(contents.isStray).flatMap { $0 }
        guard let first = strays.first else { return nil }
        return keys(for: strays, in: folder) ?? every(strays, as: key(of: first.album))
    }

    static func every(_ tracks: [LibraryTrack], as key: String) -> [String: String] {
        Dictionary(tracks.map { ($0.path, key) }, uniquingKeysWith: { first, _ in first })
    }

    /// 分碟的子資料夾本來就屬於上層的專輯。只有名稱不像、歌手也完全不同，而且都和上層資料夾的名稱無關時才分開
    private static func discs(_ tagged: [LibraryTrack], all tracks: [LibraryTrack], folderName: String) -> [Part] {
        let parent = TrackMatcher.albumKey(folderName)
        let folders = Dictionary(grouping: tagged, by: \.folder)
        var groups = [(part: Part, isNamedAfterParent: Bool)]()
        for folder in folders.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            let songs = folders[folder] ?? []
            var disc = Part(key: mostCommonKey(songs), tracks: songs)
            // 同一碟裡沒有標籤的檔案跟著這一碟
            disc.tracks = tracks.filter { $0.folder == folder }
            var isNamedAfterParent = disc.identity.names.contains { TrackMatcher.sameAlbum(parent, $0) }
            var others = [(part: Part, isNamedAfterParent: Bool)]()
            for group in groups {
                if (group.isNamedAfterParent && isNamedAfterParent) || !group.part.identity.isUnrelated(to: disc.identity) {
                    isNamedAfterParent = isNamedAfterParent || group.isNamedAfterParent
                    var joined = group.part
                    joined.absorb(disc)
                    disc = joined
                }
                else { others.append(group) }
            }
            groups = others + [(disc, isNamedAfterParent)]
        }
        guard groups.count == folders.count, groups.count >= boxSetDiscs else { return groups.map(\.part) }
        return [groups.dropFirst().reduce(into: groups[0].part) { $0.absorb($1.part) }]
    }

    private static func mostCommonKey(_ tracks: [LibraryTrack]) -> String {
        let counts = Dictionary(tracks.map { (key(of: $0.album), 1) }, uniquingKeysWith: +)
        return counts.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key ?? ""
    }

    /// 專輯標籤說得準才拿來分：沒有標籤時名稱是用資料夾補的
    private static func hasOwnAlbum(_ track: LibraryTrack, folderName: String) -> Bool {
        guard !key(of: track.album).isEmpty else { return false }
        if let hasAlbumTag = track.hasAlbumTag { return hasAlbumTag }
        // 標籤還沒重讀的舊索引：名稱和資料夾一樣、其他標籤也都沒有，就當成是補上去的
        return track.album != folderName || track.albumArtist != nil || track.genre != nil || track.year != nil
    }

    /// 名稱相同就是同一張，不看歌手，合輯才不會被拆開。名稱只有一部分相同時，要有共同的歌手，而且音軌不重複
    private static func joined(_ named: [String: [LibraryTrack]]) -> [Part] {
        let ordered = named.map { Part(key: $0.key, tracks: $0.value) }.sorted {
            $0.tracks.count != $1.tracks.count ? $0.tracks.count > $1.tracks.count : $0.key < $1.key
        }
        var parts = [Part]()
        for part in ordered {
            if let index = parts.firstIndex(where: { $0.isSameAlbum(as: part) }) { parts[index].absorb(part) }
            else { parts.append(part) }
        }
        return parts
    }

    private static let discPattern = try! NSRegularExpression(
        pattern: #"[\s\-–—:：,，(\[（【]*(?:\b(?:disc|disk|cd|dvd)\s*(?:[0-9０-９]+|one|two|three|four)\b|ディスク\s*[0-9０-９]+|第\s*[0-9０-９一二三四五六七八九十]+\s*[碟枚片]).*$"#,
        options: .caseInsensitive)
    private static let releasePattern = try! NSRegularExpression(pattern: #"\s+-\s+(?:single|ep)\s*$"#, options: .caseInsensitive)

    static func withoutDisc(_ album: String) -> String {
        let name = discPattern.stringByReplacingMatches(in: album, range: NSRange(album.startIndex..., in: album), withTemplate: "")
        return name.isEmpty ? album : name
    }

    /// 去掉碟號與 Single、EP 這些結尾。整個名稱都是符號時保留原文
    static func key(of album: String) -> String {
        var name = album
        for pattern in [discPattern, releasePattern] {
            name = pattern.stringByReplacingMatches(in: name, range: NSRange(name.startIndex..., in: name), withTemplate: "")
        }
        let folded = TrackMatcher.fold(name)
        let compact = TitleFingerprint.compact(folded)
        return compact.isEmpty ? folded.trimmingCharacters(in: .whitespaces) : compact
    }
}

private extension AlbumFolderSplit.Part {
    init(key: String, tracks: [LibraryTrack]) {
        self.init(key: key,
                  identity: AlbumIdentity(tracks: tracks),
                  positions: Set(tracks.filter { $0.trackNumber > 0 }.map { [max($0.discNumber, 1), $0.trackNumber] }),
                  tracks: tracks)
    }

    func isSameAlbum(as other: Self) -> Bool {
        positions.isDisjoint(with: other.positions) && identity.sharesArtist(with: other.identity) && identity.sharesName(with: other.identity)
    }

    mutating func absorb(_ other: Self) {
        identity.formUnion(other.identity)
        positions.formUnion(other.positions)
        tracks += other.tracks
    }
}
