//
//  AlbumMerge.swift
//  LosslessCompanion
//
//  專輯以資料夾分組，同一張專輯分在幾個資料夾時可以合併顯示。紀錄存在本機，檔案不動；
//  也可以選擇真的搬到同一個資料夾。
//

import Combine
import Foundation

struct AlbumMerge: Codable, Equatable {
    /// 第一個資料夾是主專輯，順序就是播放順序
    var folders: [String]
    var title: String?
    /// 合併時裡面有哪些歌。資料夾之後換放別的專輯，才不會也被併進來。舊的紀錄沒有
    var contents: MergedContents? = nil

    var target: String { folders[0] }
}

/// 使用者合併的是哪些歌
struct MergedContents: Codable, Equatable {
    private(set) var album = AlbumIdentity()
    /// 改過標籤之後名稱與歌手可能都不一樣，檔案還是同一個
    private(set) var files = Set<String>()

    init(tracks: [LibraryTrack]) {
        album = AlbumIdentity(tracks: tracks)
        files = Set(tracks.map(\.path))
    }

    /// 合併之後才放進資料夾，名稱與歌手又都無關的專輯
    func isStray(_ tracks: [LibraryTrack]) -> Bool {
        !tracks.contains { files.contains($0.path) } && AlbumIdentity(tracks: tracks).isUnrelated(to: album)
    }

    func union(_ other: Self) -> Self {
        var result = self
        result.album.formUnion(other.album)
        result.files.formUnion(other.files)
        return result
    }

    mutating func apply(_ moves: [FileMove]) {
        for move in moves where files.contains(move.from) { files.insert(move.to) }
    }
}

struct AlbumMerges: Codable, Equatable {
    private(set) var merges = [String: AlbumMerge]()

    private var owners: [String: String] {
        var owners = [String: String]()
        for merge in merges.values {
            for folder in merge.folders { owners[folder] = merge.target }
        }
        return owners
    }

    /// 查表用的快照，分組時每一首都要問一次
    var lookup: AlbumMergeLookup { AlbumMergeLookup(owners: owners, merges: merges) }

    func merge(containing folder: String) -> AlbumMerge? {
        owners[folder].flatMap { merges[$0] }
    }

    /// 來源本身已經是合併過的專輯時，它的資料夾全部併進來
    mutating func merge(target: String, sources: [String], title: String?, contents: MergedContents? = nil) {
        var folders = merges[target]?.folders ?? [target]
        var known = merges[target]?.contents
        for source in sources where source != target {
            let merged = merges.removeValue(forKey: source)
            if let more = merged?.contents { known = known.map { $0.union(more) } ?? more }
            folders += (merged?.folders ?? [source]).filter { !folders.contains($0) }
        }
        merges[target] = AlbumMerge(folders: folders, title: title, contents: contents.map { known?.union($0) ?? $0 })
    }

    /// 舊的紀錄沒有記下合併了哪些專輯，照現在的內容補上。
    /// 檔案由本 App 搬走的資料夾，裡面現在的歌是後來才放的，不能算進去
    mutating func learnContents(from albums: [String: AlbumGroup], history: [OrganizeRecord]) {
        for (target, merge) in merges where merge.contents == nil {
            guard let album = albums[target] else { continue }
            let emptied = Self.emptiedFolders(of: merge, history: history)
            let tracks = album.tracks.filter { !emptied.contains(LibraryBrowser.albumFolder(of: $0)) }
            // 有資料夾還讀不到（硬碟沒接上）就等下次，不然會把那裡面的專輯當成不相干
            let present = Set(tracks.map(LibraryBrowser.albumFolder))
            guard merge.folders.map(AlbumGrouping.folder(ofID:)).allSatisfy({ emptied.contains($0) || present.contains($0) }) else { continue }
            merges[target]?.contents = MergedContents(tracks: tracks)
        }
    }

    mutating func apply(_ moves: [FileMove]) {
        for target in merges.keys { merges[target]?.contents?.apply(moves) }
    }

    /// 以最近一次合併為準：之後又把同一個資料夾併進來而沒有搬檔案，就是要合併裡面現在的歌
    private static func emptiedFolders(of merge: AlbumMerge, history: [OrganizeRecord]) -> Set<String> {
        var emptied = Set<String>()
        for record in history.sorted(by: { $0.date < $1.date }) where record.mergedAlbum == merge.target {
            let sources = Set(record.moves.map { LibraryBrowser.albumFolder(ofPath: $0.from) })
            for folder in record.mergedFolders ?? [] {
                if sources.contains(folder) { emptied.insert(folder) } else { emptied.remove(folder) }
            }
        }
        return emptied.subtracting([merge.target])
    }

    mutating func split(target: String) {
        merges[target] = nil
    }

    /// 復原單次合併：之前就併進來的資料夾留著
    mutating func remove(folders: [String], from target: String) {
        guard var merge = merges[target] else { return }
        merge.folders.removeAll(where: folders.contains)
        merges[target] = merge.folders.count > 1 ? merge : nil
    }
}

struct AlbumMergeLookup {
    fileprivate var owners = [String: String]()
    fileprivate var merges = [String: AlbumMerge]()

    func group(of folder: String) -> String {
        owners[folder] ?? folder
    }

    func contains(_ folder: String) -> Bool {
        owners[folder] != nil
    }

    func merge(for group: String) -> AlbumMerge? {
        merges[group]
    }

    func contents(of folder: String) -> MergedContents? {
        merges[group(of: folder)]?.contents
    }
}

final class AlbumMergeStore: ObservableObject {
    @Published private(set) var merges = AlbumMerges() {
        didSet { save() }
    }

    private let fileURL: URL

    init(directory: URL = AppPaths.support) {
        fileURL = directory.appendingPathComponent("album-merges-v1.json")
        if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode(AlbumMerges.self, from: data) {
            merges = saved
        }
    }

    func merge(target: String, sources: [String], title: String?, contents: MergedContents? = nil) {
        merges.merge(target: target, sources: sources, title: title, contents: contents)
    }

    func learnContents(from albums: [String: AlbumGroup], history: [OrganizeRecord]) {
        update { $0.learnContents(from: albums, history: history) }
    }

    func apply(_ moves: [FileMove]) {
        update { $0.apply(moves) }
    }

    /// 沒有改變時不動，免得又重新整理一次
    private func update(_ change: (inout AlbumMerges) -> Void) {
        var changed = merges
        change(&changed)
        if changed != merges { merges = changed }
    }

    func split(target: String) {
        merges.split(target: target)
    }

    func remove(folders: [String], from target: String) {
        merges.remove(folders: folders, from: target)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(merges) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

enum AlbumMergePlanner {
    /// 檔名或音軌重複時放進 Disc N 子資料夾：不會撞名，分組時也還是同一張專輯，
    /// 否則兩個部分的第 1 軌會排在一起
    static func moves(into target: AlbumGroup, from sources: [AlbumGroup],
                      exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [FileMove] {
        var names = Set(target.tracks.map { FileNamer.identity($0.url.lastPathComponent) })
        var numbers = Set(target.tracks.filter { $0.trackNumber > 0 }.map { [$0.discNumber, $0.trackNumber] })
        var disc = 2
        var moves = [FileMove]()

        for source in sources {
            // 本來就在同一個資料夾裡的不用搬
            let folders = Dictionary(grouping: source.tracks.filter { LibraryBrowser.albumFolder(of: $0) != target.folder }, by: \.folder)
            for name in folders.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                let tracks = folders[name] ?? []
                let trackNames = tracks.map { FileNamer.identity($0.url.lastPathComponent) }
                let trackNumbers = tracks.filter { $0.trackNumber > 0 }.map { [$0.discNumber, $0.trackNumber] }
                var folder = URL(fileURLWithPath: target.folder)
                if trackNames.contains(where: names.contains) || trackNumbers.contains(where: numbers.contains) {
                    while exists(folder.appendingPathComponent("Disc \(disc)").path) { disc += 1 }
                    folder.appendPathComponent("Disc \(disc)")
                    disc += 1
                }
                else {
                    names.formUnion(trackNames)
                    numbers.formUnion(trackNumbers)
                }
                moves += tracks.map { FileMove(from: $0.path, to: folder.appendingPathComponent($0.url.lastPathComponent).path) }
            }
        }
        return moves
    }

    /// 同一張專輯的另一份資料夾排在前面，通常就是想合併的那些
    static func candidates(for album: AlbumGroup, in albums: [AlbumGroup]) -> [AlbumGroup] {
        let title = TrackMatcher.albumKey(album.title)
        let artist = SearchText.normalize(album.artist)
        func rank(_ other: AlbumGroup) -> Int {
            let sameTitle = TrackMatcher.sameAlbum(title, TrackMatcher.albumKey(other.title))
            let sameArtist = SearchText.normalize(other.artist) == artist
            if sameTitle { return sameArtist ? 0 : 1 }
            return sameArtist ? 2 : 3
        }
        let ranked: [(album: AlbumGroup, rank: Int)] = albums.filter { $0.id != album.id }.map { ($0, rank($0)) }
        let ordered = ranked.sorted { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            return lhs.album.title.localizedStandardCompare(rhs.album.title) == .orderedAscending
        }
        return ordered.map(\.album)
    }

    /// 兩邊歌名相同的曲目數，通常代表是同一張專輯的另一個版本，合併後會重複
    static func duplicateCount(in albums: [AlbumGroup]) -> Int {
        var seen = Set<String>()
        var duplicates = 0
        for track in albums.flatMap(\.tracks) where !seen.insert(track.titleKey).inserted { duplicates += 1 }
        return duplicates
    }
}
