//
//  StreamArtists.swift
//  LosslessCompanion
//
//  Apple Music 資料庫裡的歌手與專輯索引。搜尋頁每打一個字就要比對一次，
//  所以正規化只在資料變動時做一次，查詢只剩字串比對。
//

import Foundation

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
        for (artistKey, artist) in index.artists {
            var local = localByKey[artistKey]
            if local == nil, !aliases.isEmpty {
                local = TrackMatcher.artistSet(artist.name)
                    .compactMap { aliases[$0] }
                    .lazy.flatMap { $0 }
                    .compactMap { localByCompact[$0] }
                    .first
            }
            if let local {
                index.localNames[artistKey] = local
                index.keysByLocalName[local, default: []].append(artistKey)
            }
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
        if let key = keysByName[name] { return artists[key] }
        return artists[SearchText.normalize(name).trimmingCharacters(in: .whitespaces)]
    }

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
