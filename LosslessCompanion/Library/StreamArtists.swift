//
//  StreamArtists.swift
//  LosslessCompanion
//
//  Apple Music 資料庫裡的歌手與專輯索引。搜尋頁每打一個字就要比對一次，
//  所以正規化只在資料變動時做一次，查詢只剩字串比對。
//

import Foundation

extension MusicAlbum {
    /// 專輯的年份取歌曲裡最晚的一年，0 是不明
    var year: Int { playlist.entries.map(\.year).max() ?? 0 }
}

/// Apple Music 歌手頁上，同一張專輯的歌曲
struct StreamAlbumBucket: Identifiable {
    let id: String
    let title: String
    let album: MusicAlbum?
    let items: [StreamIndex.Item]
    let year: Int

    static func newestFirst(_ lhs: StreamAlbumBucket, _ rhs: StreamAlbumBucket) -> Bool {
        if lhs.year != rhs.year { return lhs.year > rhs.year }
        return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
    }
}

/// Apple Music 歌手頁的專輯分成三組。同一張專輯只出現一次
struct StreamArtistAlbums {
    /// 使用者加進資料庫的這位歌手的專輯
    let library: [MusicAlbum]
    /// 在資料庫裡但算別人名下的專輯，例如合輯與客串
    let others: [StreamAlbumBucket]
    /// 資料庫裡沒有的專輯，歌曲只在播放列表裡
    let playlistOnly: [StreamAlbumBucket]
    /// 這一頁的所有歌曲：播放列表裡的，再加上資料庫專輯裡還沒列到的。
    /// 頁首的數字、「歌曲」分頁和播放鈕都用它，才會和看得到的專輯是同一個範圍
    let songs: [StreamIndex.Item]

    var count: Int { library.count + others.count + playlistOnly.count }

    /// album：這首歌在資料庫裡的專輯。沒有專輯名稱的歌曲不分組
    init(items: [StreamIndex.Item], library: [MusicAlbum], album: (String) -> MusicAlbum?) {
        var order = [String]()
        var groups = [String: (title: String, album: MusicAlbum?, items: [StreamIndex.Item])]()
        for item in items where !item.entry.album.isEmpty {
            let music = album(item.entry.trackID)
            let key = music.map { "m:" + $0.id } ?? "a:" + item.entry.album
            if groups[key] == nil {
                order.append(key)
                groups[key] = (music?.title ?? item.entry.album, music, [])
            }
            groups[key]?.items.append(item)
        }
        // 精選歌單裡的版本和資料庫的是不同的 ID，歌名和專輯都相同就是同一首
        func songKey(_ entry: MusicPlaylistEntry) -> String { SearchText.normalize(entry.album + "\n" + entry.title) }
        var seenIDs = Set(items.map(\.id))
        let outside = Set(items.filter { album($0.entry.trackID) == nil }.map { songKey($0.entry) })
        let library = ArtistAlbumSort.newest.sorted(library)
        songs = items + library.flatMap { album in
            album.playlist.entries.map { StreamIndex.Item(playlist: album.playlist, entry: $0) }
        }
        .filter { seenIDs.insert($0.id).inserted && !outside.contains(songKey($0.entry)) }

        // 不在資料庫的歌（例如精選歌單裡的）專輯名和資料庫的專輯相同時，也算同一張
        let ids = Set(library.map(\.id))
        let titles = Set(library.map { SearchText.normalize($0.title) })
        var buckets = [StreamAlbumBucket]()
        for key in order {
            guard let group = groups[key] else { continue }
            if let music = group.album {
                if ids.contains(music.id) { continue }
            }
            else if titles.contains(SearchText.normalize(group.title)) { continue }
            buckets.append(StreamAlbumBucket(id: key, title: group.title, album: group.album, items: group.items,
                                             year: group.items.map(\.entry.year).max() ?? 0))
        }
        buckets.sort(by: StreamAlbumBucket.newestFirst)
        self.library = library
        others = buckets.filter { $0.album != nil }
        playlistOnly = buckets.filter { $0.album == nil }
    }
}

struct StreamIndex {
    struct Item: Identifiable, Hashable {
        let playlist: MusicPlaylist
        let entry: MusicPlaylistEntry

        var id: String { entry.trackID }
    }

    struct Artist: Identifiable {
        let key: String
        let name: String
        var items = [Item]()

        var id: String { key }
    }

    private(set) var artists = [String: Artist]()
    /// 原始名稱 → 正規化後的 key，歌手連結用名稱直接查，不必再正規化
    private var keysByName = [String: String]()
    /// 串流歌手 key → 同一位歌手在本地的名稱
    private var localNames = [String: String]()
    private var keysByLocalName = [String: [String]]()
    private var localArtistKeys = [(key: String, name: String)]()
    private var albumKeys = [(key: String, album: MusicAlbum)]()
    /// 只在資料庫、不在任何播放列表的歌手。和 artists 分開放，搜尋結果才不受影響
    private var libraryOnlyArtists = [String: Artist]()
    private var libraryAlbumsByKey = [String: [MusicAlbum]]()
    private var libraryAlbumsByLocalName = [String: [MusicAlbum]]()

    /// 合輯的「群星」不是一位歌手
    private static let generic: Set<String> = ["群星", "variousartists", "various", "va", "合辑", "オムニバス", "unknownartist", "unknown", "未知歌手"]

    /// aliases：ArtistAliases.learn 的結果，Music 的名稱 → 本地檔案用的名稱
    static func build(playlists: [MusicPlaylist], localArtists: [ArtistGroup], musicAlbums: [MusicAlbum],
                      aliases: [String: Set<String>] = [:]) -> StreamIndex {
        var index = StreamIndex()
        var normalized = [String: String]()
        func key(_ text: String) -> String {
            if let known = normalized[text] { return known }
            let value = SearchText.normalize(text).trimmingCharacters(in: .whitespaces)
            normalized[text] = value
            return value
        }

        var seen = [String: Set<String>]()
        for playlist in playlists {
            for entry in playlist.entries {
                var names = [entry.artist]
                if !entry.albumArtist.isEmpty, entry.albumArtist != entry.artist { names.append(entry.albumArtist) }
                for name in names where !name.isEmpty {
                    let artistKey = key(name)
                    guard !generic.contains(artistKey) else { continue }
                    index.keysByName[name] = artistKey
                    guard seen[artistKey, default: []].insert(entry.trackID).inserted else { continue }
                    index.artists[artistKey, default: Artist(key: artistKey, name: name)].items.append(Item(playlist: playlist, entry: entry))
                }
            }
        }

        // 本地歌手：先比正規化後的名稱，比不到再用 Music 與本地不同寫法的對照
        var localByKey = [String: String]()
        var localByCompact = [String: String]()
        for artist in localArtists {
            let artistKey = key(artist.name)
            index.localArtistKeys.append((artistKey, artist.name))
            if localByKey[artistKey] == nil { localByKey[artistKey] = artist.name }
            if !aliases.isEmpty {
                for compact in TrackMatcher.artistSet(artist.name) where !compact.hasPrefix("~") && localByCompact[compact] == nil {
                    localByCompact[compact] = artist.name
                }
            }
        }
        func localName(_ artistKey: String, _ name: String) -> String? {
            if let local = localByKey[artistKey] { return local }
            guard !aliases.isEmpty else { return nil }
            return TrackMatcher.artistSet(name)
                .compactMap { aliases[$0] }
                .lazy.flatMap { $0 }
                .compactMap { localByCompact[$0] }
                .first
        }
        for (artistKey, artist) in index.artists {
            if let local = localName(artistKey, artist.name) {
                index.localNames[artistKey] = local
                index.keysByLocalName[local, default: []].append(artistKey)
            }
        }

        // 資料庫的專輯歸給掛名的每一位歌手。沒有專輯名稱的是 MusicRecents 替單曲湊的，不算
        var addedKeys = [String: Set<String>]()
        var addedLocal = [String: Set<String>]()
        var libraryNames = [String: String]()
        for album in musicAlbums where album.playlist.entries.first?.album.isEmpty == false {
            for name in ArtistCredit.names(in: album.artist) {
                let artistKey = key(name)
                // 「Various Artists」正規化後還有空白
                guard !artistKey.isEmpty, !generic.contains(artistKey.filter { !$0.isWhitespace }) else { continue }
                index.keysByName[name] = artistKey
                libraryNames[artistKey] = libraryNames[artistKey] ?? name
                if addedKeys[artistKey, default: []].insert(album.id).inserted {
                    index.libraryAlbumsByKey[artistKey, default: []].append(album)
                }
                if let local = localName(artistKey, name), addedLocal[local, default: []].insert(album.id).inserted {
                    index.libraryAlbumsByLocalName[local, default: []].append(album)
                }
            }
        }
        for (artistKey, name) in libraryNames where index.artists[artistKey] == nil {
            var seenTracks = Set<String>()
            let items = ArtistAlbumSort.newest.sorted(index.libraryAlbumsByKey[artistKey] ?? []).flatMap { album in
                album.playlist.entries.map { Item(playlist: album.playlist, entry: $0) }
            }
            .filter { seenTracks.insert($0.id).inserted }
            index.libraryOnlyArtists[artistKey] = Artist(key: artistKey, name: name, items: items)
            if let local = localName(artistKey, name) { index.localNames[artistKey] = local }
        }

        index.albumKeys = musicAlbums.compactMap { album in
            guard let first = album.playlist.entries.first, !first.album.isEmpty else { return nil }
            return (key(album.title + "\n" + album.artist), album)
        }
        return index
    }

    // MARK: Lookups

    /// 這個名稱在 Apple Music 資料庫裡的歌手；名稱要和歌曲上的一字不差，或正規化後相同
    func artist(named name: String) -> Artist? {
        let key = key(forName: name)
        return artists[key] ?? libraryOnlyArtists[key]
    }

    private func key(forName name: String) -> String {
        keysByName[name] ?? SearchText.normalize(name).trimmingCharacters(in: .whitespaces)
    }

    /// 本地歌手名下、使用者加進資料庫的 Apple Music 專輯
    func libraryAlbums(forLocalArtist name: String) -> [MusicAlbum] { libraryAlbumsByLocalName[name] ?? [] }

    /// Apple Music 歌手名下的資料庫專輯
    func libraryAlbums(forStreamArtist name: String) -> [MusicAlbum] { libraryAlbumsByKey[key(forName: name)] ?? [] }

    /// 串流歌手在本地的歌手名稱，沒有就是 nil
    func localName(for artist: Artist) -> String? { localNames[artist.key] }

    /// 本地歌手在 Apple Music 資料庫的歌曲，包含別種寫法的名稱；已經有本地檔案的不列
    func streamOnlyItems(forLocalArtist name: String, hasLocalFile: (MusicPlaylistEntry) -> Bool) -> [Item] {
        var seen = Set<String>()
        var items = [Item]()
        for key in keysByLocalName[name] ?? [] {
            for item in artists[key]?.items ?? [] where !hasLocalFile(item.entry) && seen.insert(item.id).inserted {
                items.append(item)
            }
        }
        return items
    }

    // MARK: Search

    func localArtistNames(matching tokens: [String], limit: Int) -> [String] {
        guard !tokens.isEmpty else { return [] }
        let hits = localArtistKeys.filter { entry in tokens.allSatisfy(entry.key.contains) }
        return Self.prefixFirst(hits, tokens: tokens, key: \.key).prefix(limit).map(\.name)
    }

    func artists(matching tokens: [String], limit: Int) -> [Artist] {
        guard !tokens.isEmpty else { return [] }
        let hits = artists.values.filter { artist in tokens.allSatisfy(artist.key.contains) }
            .sorted { $0.items.count != $1.items.count ? $0.items.count > $1.items.count : $0.name < $1.name }
        return Array(Self.prefixFirst(hits, tokens: tokens, key: \.key).prefix(limit))
    }

    func albums(matching tokens: [String], limit: Int) -> [MusicAlbum] {
        guard !tokens.isEmpty else { return [] }
        return albumKeys.filter { entry in tokens.allSatisfy(entry.key.contains) }.prefix(limit).map(\.album)
    }

    /// 名稱以搜尋字開頭的排前面，其餘維持原順序
    private static func prefixFirst<T>(_ values: [T], tokens: [String], key: KeyPath<T, String>) -> [T] {
        guard let first = tokens.first else { return values }
        return values.filter { $0[keyPath: key].hasPrefix(first) } + values.filter { !$0[keyPath: key].hasPrefix(first) }
    }
}
