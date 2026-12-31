//
//  ArtistLibraryAlbumsTests.swift
//  LosslessCompanionTests
//
//  歌手頁上使用者加進 Apple Music 資料庫的專輯：歸給誰、怎麼排、Apple Music 歌手頁怎麼分組。
//

import XCTest
@testable import LosslessCompanion

final class ArtistLibraryAlbumsTests: XCTestCase {
    private func song(_ id: String, artist: String, album: String, albumArtist: String = "", year: Int = 2020) -> MusicPlaylistEntry {
        MusicPlaylistEntry(position: 0, trackID: id, title: id, artist: artist, albumArtist: albumArtist, album: album,
                           duration: 200, trackNumber: 1, discNumber: 1, year: year, cloudStatus: "subscription")
    }

    private func playlist(_ entries: [MusicPlaylistEntry]) -> MusicPlaylist {
        MusicPlaylist(id: "p", name: "p", isSmart: false, isSubscription: false, entries: entries)
    }

    private func build(_ library: [MusicPlaylistEntry], playlists: [MusicPlaylist] = [], local: [String] = [],
                       aliases: [String: Set<String>] = [:]) -> StreamIndex {
        StreamIndex.build(playlists: playlists, localArtists: local.map { ArtistGroup(id: $0, name: $0, albums: []) },
                          musicAlbums: MusicRecents.allAlbums(from: library), aliases: aliases)
    }

    private func titles(_ albums: [MusicAlbum]) -> [String] { albums.map(\.title).sorted() }

    func testExactName() {
        let index = build([song("1", artist: "Adele", album: "25")], local: ["Adele"])
        XCTAssertEqual(titles(index.libraryAlbums(forLocalArtist: "Adele")), ["25"])
        XCTAssertEqual(titles(index.libraryAlbums(forStreamArtist: "Adele")), ["25"])
        XCTAssertTrue(index.libraryAlbums(forLocalArtist: "Nobody").isEmpty)
    }

    func testTraditionalAndSimplifiedAreTheSameArtist() {
        let index = build([song("1", artist: "陈绮贞", album: "太阳")], local: ["陳綺貞"])
        XCTAssertEqual(titles(index.libraryAlbums(forLocalArtist: "陳綺貞")), ["太阳"])
        XCTAssertEqual(titles(index.libraryAlbums(forStreamArtist: "陳綺貞")), ["太阳"])
    }

    func testCollaboratorCreditShowsOnEveryName() {
        let index = build([song("1", artist: "A & B", album: "Duet")], local: ["A", "B"])
        XCTAssertEqual(titles(index.libraryAlbums(forLocalArtist: "A")), ["Duet"])
        XCTAssertEqual(titles(index.libraryAlbums(forLocalArtist: "B")), ["Duet"])
        for name in ["A", "B", "A & B"] {
            XCTAssertEqual(titles(index.libraryAlbums(forStreamArtist: name)), ["Duet"], name)
        }
    }

    func testLearnedAliasMapsToLocalArtist() {
        let aliases = ArtistAliases.learn(from: [1, 2].map { number in
            (makeEntry(number, title: "\(number)", artist: "安德烈・瑞歐"),
             makeTrack(title: "\(number)", artist: "André Rieu", number: number))
        })
        let index = build([song("1", artist: "安德烈・瑞歐", album: "Waltz")], local: ["André Rieu"], aliases: aliases)
        XCTAssertEqual(titles(index.libraryAlbums(forLocalArtist: "André Rieu")), ["Waltz"])
        XCTAssertEqual(index.artist(named: "安德烈・瑞歐").flatMap { index.localName(for: $0) }, "André Rieu")
    }

    func testVariousArtistsAreExcluded() {
        let index = build([song("1", artist: "X", album: "Hits", albumArtist: "Various Artists"),
                           song("2", artist: "Y", album: "精選", albumArtist: "群星")], local: ["Various Artists", "群星"])
        for name in ["Various Artists", "群星"] {
            XCTAssertTrue(index.libraryAlbums(forLocalArtist: name).isEmpty, name)
            XCTAssertTrue(index.libraryAlbums(forStreamArtist: name).isEmpty, name)
            XCTAssertNil(index.artist(named: name), name)
        }
    }

    func testNoAlbumIsListedTwice() {
        // 「A, a」兩段正規化後是同一位
        let index = build([song("1", artist: "A, a", album: "Twice"), song("2", artist: "A, a", album: "Twice")], local: ["A"])
        XCTAssertEqual(index.libraryAlbums(forLocalArtist: "A").count, 1)
        XCTAssertEqual(index.libraryAlbums(forStreamArtist: "A").count, 1)
    }

    func testArtistOnlyInLibraryHasAPageButNoSearchResult() throws {
        let index = build([song("old", artist: "Solo", album: "First", year: 2001),
                           song("new", artist: "Solo", album: "Second", year: 2020)])
        let artist = try XCTUnwrap(index.artist(named: "Solo"))
        XCTAssertEqual(artist.items.map(\.id), ["new", "old"])
        XCTAssertEqual(artist.items.first?.playlist.id, MusicScripts.libraryPlaylistID)
        XCTAssertTrue(index.artists(matching: ["solo"], limit: 5).isEmpty)
    }

    func testPlaylistArtistKeepsPlaylistSongs() throws {
        let inPlaylist = song("1", artist: "A", album: "One")
        let index = build([inPlaylist, song("2", artist: "A", album: "Two")], playlists: [playlist([inPlaylist])])
        XCTAssertEqual(try XCTUnwrap(index.artist(named: "A")).items.map(\.id), ["1"])
        XCTAssertEqual(titles(index.libraryAlbums(forStreamArtist: "A")), ["One", "Two"])
    }

    func testSongsWithoutAnAlbumAreSkipped() {
        let index = build([song("1", artist: "A", album: "")], local: ["A"])
        XCTAssertTrue(index.libraryAlbums(forLocalArtist: "A").isEmpty)
        XCTAssertNil(index.artist(named: "A"))
    }

    func testSortOrdersPutUnknownYearLast() {
        let albums = MusicRecents.allAlbums(from: [
            song("1", artist: "A", album: "B", year: 2010), song("2", artist: "A", album: "Unknown", year: 0),
            song("3", artist: "A", album: "A", year: 2001), song("4", artist: "A", album: "A", year: 2020),
            song("5", artist: "A", album: "C", year: 2010),
        ])
        XCTAssertEqual(ArtistAlbumSort.newest.sorted(albums).map(\.title), ["A", "B", "C", "Unknown"])
        XCTAssertEqual(ArtistAlbumSort.oldest.sorted(albums).map(\.title), ["B", "C", "A", "Unknown"])
        XCTAssertEqual(ArtistAlbumSort.name.sorted(albums).map(\.title), ["A", "B", "C", "Unknown"])
    }

    func testStreamPageGroupsDoNotRepeatALibraryAlbum() {
        let own = song("1", artist: "A", album: "Mine")
        let hits = song("2", artist: "A", album: "Hits", albumArtist: "群星")
        let outside = song("3", artist: "A", album: "Elsewhere")
        // 精選歌單裡的版本：不在資料庫，專輯名和資料庫的一樣
        let sameTitle = song("4", artist: "A", album: "Mine")
        let loose = song("5", artist: "A", album: "")
        let library = [own, hits]
        let albums = MusicRecents.allAlbums(from: library)
        let byTrack = MusicRecents.albumsByTrack(albums)
        let index = build(library, playlists: [playlist([own, hits, outside, sameTitle, loose])])

        let groups = StreamArtistAlbums(items: index.artist(named: "A")?.items ?? [],
                                        library: index.libraryAlbums(forStreamArtist: "A")) { byTrack[$0] }
        XCTAssertEqual(groups.library.map(\.title), ["Mine"])
        XCTAssertEqual(groups.others.map(\.title), ["Hits"])
        XCTAssertEqual(groups.playlistOnly.map(\.title), ["Elsewhere"])
        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(groups.songs.map(\.id), ["1", "2", "3", "4", "5"], "清單裡的歌照原本的順序，不重複")
    }

    /// 頁首的專輯數、歌曲數要是同一個範圍：每張看得到的專輯，它的歌都算進去
    func testHeaderCountsCoverTheSameSongsAsTheAlbums() {
        let own = song("1", artist: "A", album: "Mine")
        let library = [own, song("2", artist: "A", album: "Mine"), song("3", artist: "A", album: "Older", year: 2001),
                       song("4", artist: "A", album: "Newer", year: 2024), song("6", artist: "A", album: "Older", year: 2001)]
        // 精選歌單裡同一首歌的另一個版本，不能多算
        let copy = MusicPlaylistEntry(position: 0, trackID: "9", title: "6", artist: "A", albumArtist: "", album: "Older",
                                      duration: 200, trackNumber: 1, discNumber: 1, year: 2001, cloudStatus: "subscription")
        let byTrack = MusicRecents.albumsByTrack(MusicRecents.allAlbums(from: library))
        let index = build(library, playlists: [playlist([own, copy])])

        let groups = StreamArtistAlbums(items: index.artist(named: "A")?.items ?? [],
                                        library: index.libraryAlbums(forStreamArtist: "A")) { byTrack[$0] }
        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(groups.songs.map(\.id), ["1", "9", "4", "2", "3"])
        XCTAssertEqual(Set(groups.songs.map(\.entry.album)), Set(groups.library.map(\.title)))
    }
}
