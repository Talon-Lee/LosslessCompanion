//
//  AlbumCompletion.swift
//  LosslessCompanion
//
//  Apple Music 資料庫常常只收了專輯的一部分，硬碟上卻是完整的一張。專輯頁把兩邊合起來列出整張專輯，
//  只有本地檔案的歌標示「僅本地」。
//

import Foundation

/// 專輯頁的一首歌
enum AlbumSong: Hashable {
    /// Apple Music 資料庫裡的歌，有沒有本地檔案另外查
    case apple(MusicPlaylistEntry)
    /// Apple Music 資料庫沒有，只有本地檔案
    case local(LibraryTrack)

    var duration: TimeInterval {
        switch self {
        case .apple(let entry): entry.duration
        case .local(let track): track.duration
        }
    }

    var isLocalOnly: Bool {
        if case .local = self { return true }
        return false
    }
}

enum AlbumCompletion {
    /// 歌名與專輯都相同時，長度差這麼多還是同一首歌的另一份檔案
    private static let sameSongTolerance: TimeInterval = 4
    /// 曲序相同、長度幾乎一樣時，歌名寫法不同也是同一首
    private static let samePositionTolerance: TimeInterval = 1
    /// 專輯名稱是另一種語言時，至少要有這麼多首的曲序相同
    private static let minimumAlignedSongs = 2
    /// Apple Music 把單曲寫成「歌名 - Single」。同名的本地專輯歌這麼少才是那張單曲，不然是收錄它的專輯
    private static let singleLimit = 3

    /// 每張 Apple Music 專輯補上本地檔案後的完整曲目。沒有東西可以補的不在裡面。
    /// apple：本地檔案對應到的 Apple Music 歌曲；merged：使用者自己合併的本地專輯，裡面的歌不管標籤都算同一張
    static func songs(albums: [MusicAlbum], localAlbums: [AlbumGroup], matches: [String: LocalMatch],
                      apple: [String: MusicPlaylistEntry], merged: (AlbumGroup) -> Bool = { _ in false }) -> [String: [AlbumSong]] {
        songs(albums: albums, localAlbums: localAlbums, matches: matches, apple: apple, merged: merged,
              owners: owners(albums: albums, localAlbums: localAlbums, matches: matches, apple: apple))
    }

    static func songs(albums: [MusicAlbum], localAlbums: [AlbumGroup], matches: [String: LocalMatch], apple: [String: MusicPlaylistEntry],
                      merged: (AlbumGroup) -> Bool, owners: [Int: Int]) -> [String: [AlbumSong]] {
        var result = [String: [AlbumSong]]()
        for (album, groups) in Dictionary(grouping: owners.keys, by: { owners[$0]! }) {
            let completed = complete(albums[album], with: groups.sorted().map { localAlbums[$0] }, matches: matches, apple: apple, merged: merged)
            if completed.count > albums[album].playlist.entries.count { result[albums[album].id] = completed }
        }
        return result
    }

    /// 每張本地專輯是哪一張 Apple Music 專輯，都用位置表示。對不上的不在裡面
    static func owners(albums: [MusicAlbum], localAlbums: [AlbumGroup], matches: [String: LocalMatch],
                       apple: [String: MusicPlaylistEntry]) -> [Int: Int] {
        var groupByPath = [String: Int]()
        var siblings = [String: [Int]]()
        for (index, group) in localAlbums.enumerated() {
            for track in group.tracks { groupByPath[track.path] = index }
            siblings[siblingKey(group), default: []].append(index)
        }

        // 同一張本地專輯可能對到標準版、豪華版與單曲，只補給收了最多首的那一張
        var owners = [Int: (album: Int, count: Int, sameTitle: Bool)]()
        for (index, album) in albums.enumerated() {
            for (group, pairs) in pairs(of: album, matches: matches, groupByPath: groupByPath)
            where belongs(localAlbums[group], to: album, pairs: pairs) {
                let sameTitle = TrackMatcher.fold(localAlbums[group].title) == TrackMatcher.fold(album.title)
                if let owner = owners[group], (owner.count, owner.sameTitle ? 1 : 0) >= (pairs.count, sameTitle ? 1 : 0) { continue }
                owners[group] = (index, pairs.count, sameTitle)
            }
        }
        // 有些下載工具把同一張專輯依年份分成好幾個資料夾，沒有任何歌配對到的那幾個也要算進來
        for indices in siblings.values where indices.count > 1 {
            let found = Set(indices.compactMap { owners[$0]?.album })
            guard found.count == 1, let album = found.first else { continue }
            for index in indices where owners[index] == nil && !localAlbums[index].tracks.contains(where: { apple[$0.path] != nil }) {
                owners[index] = (album, 0, true)
            }
        }

        return owners.mapValues(\.album)
    }

    private typealias Shift = (disc: Int, number: Int)
    private typealias Pair = (entry: MusicPlaylistEntry, track: LibraryTrack)

    private static func pairs(of album: MusicAlbum, matches: [String: LocalMatch], groupByPath: [String: Int]) -> [Int: [Pair]] {
        var result = [Int: [Pair]]()
        for entry in album.playlist.entries where !entry.album.isEmpty {
            guard let track = matches[entry.trackID]?.track, let group = groupByPath[track.path] else { continue }
            result[group, default: []].append((entry, track))
        }
        return result
    }

    private static func siblingKey(_ group: AlbumGroup) -> String {
        TrackMatcher.fold(group.title) + "\n" + TrackMatcher.fold(group.artist)
    }

    /// 有歌配對到還不夠，精選輯裡的歌也會配到原專輯：名稱要相同，或者好幾首的曲序都相同
    private static func belongs(_ group: AlbumGroup, to album: MusicAlbum, pairs: [Pair]) -> Bool {
        if album.title.hasSuffix(" - Single"), group.tracks.count > singleLimit { return false }
        if TrackMatcher.isLiveAlbum(group.title) == TrackMatcher.isLiveAlbum(album.title),
           TrackMatcher.sameAlbum(TrackMatcher.albumKey(album.title), TrackMatcher.albumKey(group.title)) { return true }
        let aligned = pairs.filter { $0.entry.trackNumber > 0 && $0.entry.trackNumber == $0.track.trackNumber }
        return !group.isCompilation && aligned.count >= minimumAlignedSongs && aligned.count == pairs.count
    }

    /// 列出來的一首歌，用來認出同一首歌的其他份檔案
    private struct Listed {
        let fingerprint: TitleFingerprint
        let duration: TimeInterval
        let position: [Int]

        init(title: String, duration: TimeInterval, disc: Int, number: Int) {
            fingerprint = TitleFingerprint(title: title)
            self.duration = duration
            position = [max(disc, 1), number]
        }

        init(_ track: LibraryTrack, shift: Shift) {
            self.init(title: track.title, duration: track.duration, disc: max(track.discNumber, 1) + shift.disc, number: track.trackNumber + shift.number)
        }

        func isSameSong(as other: Listed) -> Bool {
            guard fingerprint.versions == other.fingerprint.versions, fingerprint.qualifiers == other.fingerprint.qualifiers else { return false }
            let difference = duration == 0 || other.duration == 0 ? 0 : abs(duration - other.duration)
            // 古典樂與原聲帶的同名樂章（Allegro、Prelude）長度差很多，是不同的曲目
            if fingerprint.core == other.fingerprint.core { return difference <= sameSongTolerance }
            return position == other.position && position[1] > 0 && duration > 0 && other.duration > 0 && difference <= samePositionTolerance
        }
    }

    private struct Row {
        let song: AlbumSong
        let disc: Int
        let number: Int
        /// 位置相同時 Apple Music 的歌在前面
        let order: Int
    }

    private static func complete(_ album: MusicAlbum, with groups: [AlbumGroup], matches: [String: LocalMatch],
                                 apple: [String: MusicPlaylistEntry], merged: (AlbumGroup) -> Bool) -> [AlbumSong] {
        let entries = album.playlist.entries
        var rows = entries.enumerated().map { Row(song: .apple($1), disc: max($1.discNumber, 1), number: $1.trackNumber, order: $0) }
        var listed = entries.map { Listed(title: $0.title, duration: $0.duration, disc: $0.discNumber, number: $0.trackNumber) }
        var ids = Set(entries.map(\.trackID))
        let used = Set(entries.compactMap { matches[$0.trackID]?.track.path })

        var candidates = [(track: LibraryTrack, shift: Shift)]()
        for group in groups {
            let shift = shift(of: group, entries: entries, matches: matches)
            let matched = group.tracks.filter { used.contains($0.path) }
            listed += matched.map { Listed($0, shift: shift) }
            // 一個資料夾裡放了好幾張單曲時，只要這張專輯的
            let names = Set((matched.map(\.album) + [album.title]).map(TrackMatcher.albumKey))
            let isMerged = merged(group)
            candidates += group.tracks.filter { track in
                guard !used.contains(track.path) else { return false }
                let name = TrackMatcher.albumKey(track.album)
                return isMerged || name.isEmpty || names.contains { TrackMatcher.sameAlbum($0, name) }
            }.map { ($0, shift) }
        }
        // 規格高的先列，同一首歌的其他份就不再列
        let ordered = candidates.enumerated().sorted { lhs, rhs in
            let left = quality(lhs.element.track), right = quality(rhs.element.track)
            return left != right ? left > right : lhs.offset < rhs.offset
        }
        for (offset, candidate) in ordered {
            let track = candidate.track
            let item = Listed(track, shift: candidate.shift)
            guard !listed.contains(where: item.isSameSong) else { continue }
            listed.append(item)
            // 這首在 Apple Music 收在別張專輯（單曲、另一個版本），仍然可以串流，不是僅本地
            let song: AlbumSong
            if let entry = apple[track.path] {
                guard ids.insert(entry.trackID).inserted else { continue }
                song = .apple(entry)
            }
            else {
                song = .local(track)
            }
            rows.append(Row(song: song, disc: item.position[0], number: item.position[1], order: entries.count + offset))
        }
        return rows.sorted { ($0.disc, $0.number, $0.order) < ($1.disc, $1.number, $1.order) }.map(\.song)
    }

    private static func quality(_ track: LibraryTrack) -> Double {
        track.sampleRate * Double(track.bitsPerSample)
    }

    /// 本地的碟號與曲序和 Apple Music 差一個固定的數字時（例如拆成兩個資料夾各自從 1 開始），照配對到的歌換算
    private static func shift(of group: AlbumGroup, entries: [MusicPlaylistEntry], matches: [String: LocalMatch]) -> Shift {
        let paths = Set(group.tracks.map(\.path))
        let shifts = Set(entries.compactMap { entry -> [Int]? in
            guard entry.trackNumber > 0, let track = matches[entry.trackID]?.track, paths.contains(track.path), track.trackNumber > 0 else { return nil }
            return [max(entry.discNumber, 1) - max(track.discNumber, 1), entry.trackNumber - track.trackNumber]
        })
        guard shifts.count == 1, let shift = shifts.first else { return (0, 0) }
        return (shift[0], shift[1])
    }
}
