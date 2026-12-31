//
//  QueueAlbums.swift
//  LosslessCompanion
//
//  「重複：專輯」要認得出待播清單裡哪些歌是同一張專輯。清單可能同時有本地檔案與 Apple Music 的歌：
//  本地檔案照音樂庫的專輯分組，Apple Music 的歌照它資料庫裡的專輯，兩邊是同一張時用同一個代號。
//

import Foundation

struct QueueAlbums {
    /// 本地檔案所在的專輯
    private var local = [String: String]()
    /// Apple Music 歌曲所在的專輯，自己的那一張在最前面。
    /// 完整專輯頁會借用收在別張（單曲、另一個版本）的歌，所以可能不只一張
    private var streams = [String: [String]]()

    init() {}

    /// owners：本地專輯對應到哪一張 Apple Music 專輯，見 AlbumCompletion.owners
    init(localAlbums: [AlbumGroup], entries: [MusicPlaylistEntry], musicAlbums: [MusicAlbum], owners: [Int: Int],
         completed: [String: [AlbumSong]]) {
        for entry in entries { streams[entry.trackID] = Self.ids(of: entry) }
        for (index, album) in localAlbums.enumerated() {
            let id = owners[index].flatMap { Self.id(of: musicAlbums[$0]) } ?? album.id
            for track in album.tracks { local[track.path] = id }
        }
        for album in musicAlbums {
            guard let songs = completed[album.id], let id = Self.id(of: album) else { continue }
            for case .apple(let entry) in songs where streams[entry.trackID]?.contains(id) != true {
                streams[entry.trackID, default: []].append(id)
            }
        }
    }

    /// 可能的專輯代號，最準的在前面。認不出專輯時是空的
    func ids(for item: QueueItem) -> [String] {
        if let ids = item.stream.flatMap({ streams[$0.trackID] }), !ids.isEmpty { return ids }
        if let path = item.local?.path { return [local[path] ?? LibraryBrowser.albumFolder(ofPath: path) + "\n" + AlbumFolderSplit.key(of: item.album)] }
        return Self.ids(album: item.album, artist: item.artist)
    }

    private static func id(of album: MusicAlbum) -> String? {
        album.playlist.entries.first.flatMap { ids(of: $0).first }
    }

    private static func ids(of entry: MusicPlaylistEntry) -> [String] {
        guard !entry.album.isEmpty, !entry.albumArtist.isEmpty else { return ids(album: entry.album, artist: entry.artist) }
        return [id(album: entry.album, artist: entry.albumArtist)]
    }

    /// 沒有專輯歌手時，同一張專輯裡客串的歌也要認得，所以每位歌手各算一個
    private static func ids(album: String, artist: String) -> [String] {
        guard !album.isEmpty else { return [] }
        return ArtistCredit.names(in: artist).map { id(album: album, artist: $0) }
    }

    /// 名稱與歌手都要相同，同名不同歌手的專輯才不會混在一起。碟號不算
    private static func id(album: String, artist: String) -> String {
        TrackMatcher.fold(AlbumFolderSplit.withoutDisc(album)) + "\n" + TrackMatcher.fold(artist)
    }
}

/// 待播清單裡同一張專輯的歌
enum AlbumLoop {
    /// index 那一首所在的專輯，回傳清單裡的位置，由前往後，一定包含 index 自己。
    /// 一首歌可能屬於好幾張專輯時，選它前後連著最多首的那一張；一樣多就選清單裡最多首的
    static func members(around index: Int, in albums: [[String]]) -> [Int] {
        var best = (members: [index], adjacent: 1)
        for id in albums[index] {
            let members = albums.indices.filter { albums[$0].contains(id) }
            var first = index, last = index
            while first > 0, albums[first - 1].contains(id) { first -= 1 }
            while last + 1 < albums.count, albums[last + 1].contains(id) { last += 1 }
            let adjacent = last - first + 1
            if (adjacent, members.count) > (best.adjacent, best.members.count) { best = (members, adjacent) }
        }
        return best.members
    }

    /// index 之後要播的那一首；已經是最後一首就回到第一首
    static func next(after index: Int, in members: [Int]) -> Int {
        members.first { $0 > index } ?? members.first ?? index
    }
}
