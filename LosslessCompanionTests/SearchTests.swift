//
//  SearchTests.swift
//  LosslessCompanionTests
//
//  搜尋頁：目錄回應的解碼、Apple Music 歌手索引與歌手頁的專輯排序。不連網。
//

import XCTest
@testable import LosslessCompanion

final class SearchTests: XCTestCase {
    private let songJSON = """
    {"resultCount":3,"results":[
      {"wrapperType":"track","kind":"song","trackId":11,"trackName":"夜曲","artistName":"周杰倫","collectionName":"十一月的蕭邦",
       "trackViewUrl":"https://music.apple.com/tw/album/x/1?i=11&uo=4","artworkUrl100":"https://is1.example/a/100x100bb.jpg","trackTimeMillis":226000},
      {"wrapperType":"track","kind":"music-video","trackId":12,"trackName":"MV","artistName":"周杰倫",
       "trackViewUrl":"https://music.apple.com/tw/music-video/x/12"},
      {"wrapperType":"track","kind":"song","trackId":13,"trackName":"壞連結","artistName":"X","trackViewUrl":"https://evil.example/x"}
    ]}
    """

    private let albumJSON = """
    {"results":[{"wrapperType":"collection","collectionType":"Album","collectionId":5,"collectionName":"七里香","artistName":"周杰倫",
      "collectionViewUrl":"https://music.apple.com/tw/album/y/5","artworkUrl100":"https://is1.example/b/100x100bb.jpg","releaseDate":"2004-08-03T07:00:00Z"}]}
    """

    private let artistJSON = """
    {"results":[{"wrapperType":"artist","artistType":"Artist","artistName":"周杰倫","artistLinkUrl":"https://music.apple.com/tw/artist/z/9",
      "artistId":9,"primaryGenreName":"Mandopop"}]}
    """

    func testDecodesSongsAndDropsVideosAndForeignLinks() throws {
        let songs = CatalogSearch.decode(Data(songJSON.utf8), kind: .song)

        XCTAssertEqual(songs.count, 1)
        let song = try XCTUnwrap(songs.first)
        XCTAssertEqual(song.id, "song-11")
        XCTAssertEqual(song.title, "夜曲")
        XCTAssertEqual(song.subtitle, "周杰倫")
        XCTAssertEqual(song.detail, "十一月的蕭邦")
        XCTAssertEqual(song.duration, 226, accuracy: 0.001)
        XCTAssertEqual(song.artworkURL?.absoluteString, "https://is1.example/a/300x300bb.jpg")
    }

    func testDecodesAlbumAndArtist() throws {
        let album = try XCTUnwrap(CatalogSearch.decode(Data(albumJSON.utf8), kind: .album).first)
        XCTAssertEqual(album.title, "七里香")
        XCTAssertEqual(album.detail, "2004")
        XCTAssertEqual(album.link.host, "music.apple.com")

        let artist = try XCTUnwrap(CatalogSearch.decode(Data(artistJSON.utf8), kind: .artist).first)
        XCTAssertEqual(artist.id, "artist-9")
        XCTAssertEqual(artist.subtitle, "Mandopop")
        XCTAssertNil(artist.artworkURL)
    }

    func testMusicURLUsesMusicScheme() throws {
        let song = try XCTUnwrap(CatalogSearch.decode(Data(songJSON.utf8), kind: .song).first)
        XCTAssertEqual(song.musicURL.scheme, "music")
        XCTAssertEqual(song.musicURL.host, "music.apple.com")
        XCTAssertEqual(song.link.scheme, "https")
    }

    func testGarbageDecodesToEmpty() {
        XCTAssertTrue(CatalogSearch.decode(Data("not json".utf8), kind: .song).isEmpty)
        XCTAssertTrue(CatalogSearch.decode(Data("{}".utf8), kind: .album).isEmpty)
    }

    func testRequestAsksForTheRightEntityAndLimit() throws {
        let request = try XCTUnwrap(CatalogSearch.request(term: "周杰倫", kind: .artist, country: "TW"))
        let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        XCTAssertEqual(value("entity"), "musicArtist")
        XCTAssertEqual(value("limit"), "6")
        XCTAssertEqual(value("country"), "TW")
        XCTAssertEqual(value("term"), "周杰倫")
    }

    // MARK: Stream index

    private func playlist(_ id: String, _ entries: [MusicPlaylistEntry]) -> MusicPlaylist {
        MusicPlaylist(id: id, name: id, isSmart: false, isSubscription: false, entries: entries)
    }

    private func localArtist(_ name: String) -> ArtistGroup {
        ArtistGroup(id: name, name: name, albums: [])
    }

    func testStreamArtistsDedupeByTrackIDAcrossPlaylists() throws {
        let song = makeEntry(0, title: "A", artist: "Adele", id: "T1")
        let other = makeEntry(1, title: "B", artist: "ADELE", id: "T2")
        let index = StreamIndex.build(playlists: [playlist("p1", [song, other]), playlist("p2", [song])],
                                      localArtists: [], musicAlbums: [])

        let artist = try XCTUnwrap(index.artist(named: "Adele"))
        XCTAssertEqual(artist.items.map(\.id), ["T1", "T2"])
        // 大小寫不同的寫法是同一位歌手
        XCTAssertEqual(index.artist(named: "ADELE")?.key, artist.key)
        XCTAssertEqual(index.artists(matching: SearchText.tokens(of: "adel"), limit: 5).count, 1)
        XCTAssertTrue(index.artists(matching: SearchText.tokens(of: "zzz"), limit: 5).isEmpty)
    }

    func testVariousArtistsIsNotAnArtist() {
        let entry = makeEntry(0, title: "A", artist: "群星", id: "T1")
        let index = StreamIndex.build(playlists: [playlist("p", [entry])], localArtists: [], musicAlbums: [])
        XCTAssertNil(index.artist(named: "群星"))
    }

    func testLocalArtistMatchesIgnoringCaseAndWidth() throws {
        let entry = makeEntry(0, title: "A", artist: "ＡＤＥＬＥ", id: "T1")
        let index = StreamIndex.build(playlists: [playlist("p", [entry])], localArtists: [localArtist("Adele")], musicAlbums: [])

        let artist = try XCTUnwrap(index.artist(named: "ＡＤＥＬＥ"))
        XCTAssertEqual(index.localName(for: artist), "Adele")
        XCTAssertEqual(index.localArtistNames(matching: ["adel"], limit: 3), ["Adele"])
    }

    func testAliasMapsTranslatedNameToLocalArtist() throws {
        let entry = makeEntry(0, title: "A", artist: "安德烈・瑞歐", id: "T1")
        let aliases = ArtistAliases.learn(from: [
            (makeEntry(1, title: "x", artist: "安德烈・瑞歐"), makeTrack(title: "x", artist: "André Rieu", number: 1)),
            (makeEntry(2, title: "y", artist: "安德烈・瑞歐"), makeTrack(title: "y", artist: "André Rieu", number: 2)),
        ])
        let index = StreamIndex.build(playlists: [playlist("p", [entry])], localArtists: [localArtist("André Rieu")],
                                      musicAlbums: [], aliases: aliases)

        let artist = try XCTUnwrap(index.artist(named: "安德烈・瑞歐"))
        XCTAssertEqual(index.localName(for: artist), "André Rieu")
    }

    func testStreamOnlyItemsOfLocalArtistSkipsSongsWithFiles() {
        let withFile = makeEntry(0, title: "A", artist: "Adele", id: "T1")
        let streamOnly = makeEntry(1, title: "B", artist: "Adele", id: "T2")
        let index = StreamIndex.build(playlists: [playlist("p", [withFile, streamOnly])],
                                      localArtists: [localArtist("Adele")], musicAlbums: [])

        let items = index.streamOnlyItems(forLocalArtist: "Adele") { $0.trackID == "T1" }
        XCTAssertEqual(items.map(\.id), ["T2"])
        XCTAssertTrue(index.streamOnlyItems(forLocalArtist: "Nobody") { _ in false }.isEmpty)
    }

    // MARK: Album sort

    func testAlbumSortByYearPutsUnknownLast() {
        func album(_ title: String, _ year: Int) -> AlbumGroup {
            AlbumGroup(id: title, title: title, artist: "A", tracks: [], addedAt: 0, year: year)
        }
        let albums = [album("B", 2010), album("Unknown", 0), album("A", 2020), album("C", 2010)]

        XCTAssertEqual(ArtistAlbumSort.newest.sorted(albums).map(\.title), ["A", "B", "C", "Unknown"])
        XCTAssertEqual(ArtistAlbumSort.oldest.sorted(albums).map(\.title), ["B", "C", "A", "Unknown"])
        XCTAssertEqual(ArtistAlbumSort.name.sorted(albums).map(\.title), ["A", "B", "C", "Unknown"])
    }
}
