//
//  AlbumGroupingTests.swift
//  LosslessCompanionTests
//

import XCTest
@testable import LosslessCompanion

private func song(_ title: String, album: String, number: Int, disc: Int = 0, artist: String = "Paper Lanterns", albumArtist: String? = nil,
                  genre: String? = "Rock", hasAlbumTag: Bool? = nil, folder: String = "/m/Inbox Zero") -> LibraryTrack {
    var track = makeTrack(title: title, artist: artist, album: album, number: number, path: "\(folder)/\(title).flac")
    track.discNumber = disc
    track.albumArtist = albumArtist
    track.genre = genre
    track.hasAlbumTag = hasAlbumTag
    return track
}

private func titles(_ tracks: [LibraryTrack]) -> [String: [String]] {
    Dictionary(LibraryBrowser.albums(from: tracks, addedAt: [:]).map { ($0.title, $0.tracks.map(\.title)) }, uniquingKeysWith: +)
}

/// 修正前全部依資料夾分組，這一組測試都會失敗
final class MixedFolderTests: XCTestCase {
    func testDifferentAlbumsInOneFolderAreSeparate() {
        let tracks = [song("Neon", album: "NIGHT BUS - The Complete Edition", number: 1),
                      song("Neon x Guest", album: "NIGHT BUS - The Complete Edition", number: 2),
                      song("Moon", album: "月の庭", number: 3), song("Tide", album: "月の庭", number: 4),
                      song("Star", album: "月の庭", number: 5), song("Rain", album: "月の庭", number: 6)]

        XCTAssertEqual(titles(tracks), ["NIGHT BUS - The Complete Edition": ["Neon", "Neon x Guest"],
                                        "月の庭": ["Moon", "Tide", "Star", "Rain"]])
    }

    /// 兩首歌手寫法不同的歌屬於同一張，其他四首是另一位歌手的專輯，音軌編號也剛好接得上
    func testTwoSongsOfOneAlbumAndFourOfAnotherArtist() throws {
        let tracks = [song("Neon", album: "NIGHT BUS - The Complete Edition", number: 1, artist: "Paper Lanterns"),
                      song("Neon (Duet)", album: "NIGHT BUS - The Complete Edition", number: 2, artist: "Paper Lanterns x Glass Harbour")]
            + ["Moon", "Tide", "Star", "Rain"].enumerated().map { song($1, album: "月の庭", number: $0 + 3, artist: "Velvet Orbit") }
        let index = LibraryIndex.build(tracks: tracks, addedAt: [:], apple: [:])
        let bus = try XCTUnwrap(index.albumsByPath[tracks[0].path]), garden = try XCTUnwrap(index.albumsByPath[tracks[2].path])

        XCTAssertEqual(index.albums.count, 2)
        XCTAssertEqual(bus.title, "NIGHT BUS - The Complete Edition")
        XCTAssertEqual(bus.artist, "Paper Lanterns")
        XCTAssertEqual(bus.tracks.map(\.title), ["Neon", "Neon (Duet)"])
        XCTAssertEqual(garden.title, "月の庭")
        XCTAssertEqual(garden.artist, "Velvet Orbit")
        XCTAssertEqual(garden.tracks.map(\.title), ["Moon", "Tide", "Star", "Rain"])
    }

    func testOneStrayTrackDoesNotJoinTheAlbumEvenWhenItFillsAGap() {
        let tracks = (2...6).map { song("Song \($0)", album: "Harbour", number: $0) } + [song("Stray", album: "Lighthouse", number: 1)]

        XCTAssertEqual(titles(tracks)["Lighthouse"], ["Stray"])
        XCTAssertEqual(titles(tracks)["Harbour"]?.count, 5)
    }

    func testFolderOfSinglesShowsEachSingle() {
        let tracks = ["Ash", "Birch", "Cedar"].map { song($0, album: "\($0) - Single", number: 1) }

        XCTAssertEqual(LibraryBrowser.albums(from: tracks, addedAt: [:]).map(\.title), ["Ash - Single", "Birch - Single", "Cedar - Single"])
    }

    func testAlbumsMadeFromSomeTracksKeepTheSameIDs() throws {
        let tracks = [song("Neon", album: "Night Bus", number: 1), song("Moon", album: "Garden", number: 1), song("Tide", album: "Garden", number: 2)]
        let index = LibraryIndex.build(tracks: tracks, addedAt: [:], apple: [:])
        let part = LibraryBrowser.albums(from: [tracks[1]], addedAt: [:], grouping: index.grouping)

        XCTAssertEqual(part.map(\.id), [index.albumsByPath[tracks[1].path]?.id])
        XCTAssertEqual(part.first?.folder, "/m/Inbox Zero")
        // 只知道資料夾時看最大的那一張
        XCTAssertEqual(index.albumsByID["/m/Inbox Zero"]?.title, "Garden")
    }
}

final class SameAlbumTests: XCTestCase {
    private func assertOneAlbum(_ tracks: [LibraryTrack], _ message: String = "", line: UInt = #line) {
        let albums = LibraryBrowser.albums(from: tracks, addedAt: [:])
        XCTAssertEqual(albums.count, 1, message, line: line)
        XCTAssertEqual(albums.first?.id, tracks[0].folder, message, line: line)
        XCTAssertEqual(albums.first?.tracks.count, tracks.count, message, line: line)
    }

    func testCompilationWithDifferentArtistsStaysTogether() {
        assertOneAlbum((1...6).map { song("Song \($0)", album: "Summer Mix", number: $0, artist: "Artist \($0)") })
    }

    func testDiscMarkersInTheAlbumNameStayTogether() {
        for (first, second) in [("Live 1999 [Disc 1]", "Live 1999 [Disc 2]"), ("Live 1999 (CD1)", "Live 1999 (CD2)"),
                                ("Live 1999 - DISC 1", "Live 1999"), ("Live 1999 ディスク1", "Live 1999 ディスク2"), ("現場 第一碟", "現場 第二碟"),
                                ("Live 1999 Disc One", "Live 1999 Disc Two")] {
            // 碟號標籤常常是空的，兩碟的音軌都從 1 開始
            assertOneAlbum([song("A", album: first, number: 1), song("B", album: second, number: 1)], first)
        }
    }

    func testEPAndSingleSuffixesStayTogether() {
        assertOneAlbum([song("A", album: "ALARM - EP", number: 2), song("B", album: "ALARM - Single", number: 1)])
    }

    func testEditionNamesStayTogetherWhenTrackNumbersFit() {
        assertOneAlbum([song("A", album: "Harbour", number: 1), song("B", album: "Harbour (Deluxe Edition)", number: 2)])
        assertOneAlbum([song("A", album: "Tides - Four Seasons Reworked", number: 1), song("B", album: "Four Seasons Reworked", number: 2)])
    }

    func testEditionsWithTheSameTrackNumbersAreDifferentAlbums() {
        let tracks = [song("A", album: "Harbour", number: 1), song("A2", album: "Harbour (Remix)", number: 1)]
        XCTAssertEqual(LibraryBrowser.albums(from: tracks, addedAt: [:]).count, 2)
    }

    func testDiscSubfoldersStayWithTheAlbum() {
        let tracks = [song("A", album: "Box", number: 1, folder: "/m/Box/Disc 1"), song("B", album: "Box Extras", number: 1, folder: "/m/Box/Disc 2")]
        XCTAssertEqual(LibraryBrowser.albums(from: tracks, addedAt: [:]).map(\.id), ["/m/Box"])
    }

    func testFilesWithoutAnAlbumTagStayWithTheAlbum() {
        // 沒有標籤的檔案，專輯名稱是用資料夾名稱補的
        assertOneAlbum([song("A", album: "Harbour", number: 1), song("B", album: "Inbox Zero", number: 2, hasAlbumTag: false)])
        // 還沒重讀標籤的舊索引
        assertOneAlbum([song("A", album: "Harbour", number: 1), song("B", album: "Inbox Zero", number: 2, genre: nil)])
    }

    func testAlbumTagThatMatchesTheFolderNameCounts() {
        let tracks = [song("A", album: "Harbour", number: 1), song("B", album: "Inbox Zero", number: 2, genre: nil, hasAlbumTag: true)]
        XCTAssertEqual(LibraryBrowser.albums(from: tracks, addedAt: [:]).count, 2)
    }

    func testFilesWithoutAnAlbumTagFormTheirOwnGroupBetweenSeveralAlbums() {
        let tracks = [song("A", album: "Harbour", number: 1), song("B", album: "Garden", number: 1),
                      song("C", album: "Inbox Zero", number: 1, hasAlbumTag: false)]
        XCTAssertEqual(titles(tracks), ["Harbour": ["A"], "Garden": ["B"], "Inbox Zero": ["C"]])
    }

    func testNamesOnlyMadeOfSymbolsAreStillNames() {
        XCTAssertNotEqual(AlbumFolderSplit.key(of: "+"), AlbumFolderSplit.key(of: "÷"))
        XCTAssertEqual(AlbumFolderSplit.key(of: "CD 1"), "")
        XCTAssertEqual(AlbumFolderSplit.key(of: "第二人生"), TrackMatcher.fold("第二人生"))
    }
}

final class MixedFolderMergeTests: XCTestCase {
    private let tracks = [song("Neon", album: "Night Bus", number: 1), song("Moon", album: "Garden", number: 1), song("Tide", album: "Garden", number: 2),
                          song("Far", album: "Night Bus Extras", number: 5, folder: "/m/Extras")]

    func testFolderInsideAMergeIsNotSplit() {
        var merges = AlbumMerges()
        merges.merge(target: "/m/Extras", sources: ["/m/Inbox Zero"], title: "All")
        let index = LibraryIndex.build(tracks: tracks, addedAt: [:], apple: [:], merges: merges)

        XCTAssertEqual(index.albums.map(\.title), ["All"])
        XCTAssertEqual(index.albums.first?.tracks.count, 4)
    }

    func testOneAlbumOfASharedFolderCanBeMerged() throws {
        let part = try XCTUnwrap(LibraryIndex.build(tracks: tracks, addedAt: [:], apple: [:]).albumsByPath[tracks[0].path])
        var merges = AlbumMerges()
        merges.merge(target: part.id, sources: ["/m/Extras"], title: nil)
        let index = LibraryIndex.build(tracks: tracks, addedAt: [:], apple: [:], merges: merges)

        XCTAssertEqual(index.albumsByID["/m/Extras"]?.tracks.map(\.title), ["Neon", "Far"])
        XCTAssertEqual(index.albumsByPath[tracks[1].path]?.tracks.map(\.title), ["Moon", "Tide"])
    }

    func testMergingTwoAlbumsOfTheSameFolderMovesNothing() throws {
        let index = LibraryIndex.build(tracks: tracks, addedAt: [:], apple: [:])
        let bus = try XCTUnwrap(index.albumsByPath[tracks[0].path]), garden = try XCTUnwrap(index.albumsByPath[tracks[1].path])
        XCTAssertEqual(AlbumMergePlanner.moves(into: garden, from: [bus], exists: { _ in false }), [])
        // 從別的資料夾併進來的還是搬到資料夾本身，不會跑到帶著專輯名稱的 ID
        let extras = try XCTUnwrap(index.albumsByID["/m/Extras"])
        XCTAssertEqual(AlbumMergePlanner.moves(into: garden, from: [extras], exists: { _ in false }).map(\.to), ["/m/Inbox Zero/Far.flac"])
    }
}

/// 用真實資料量會拆開哪些資料夾：TEST_RUNNER_LC_MATCH_AUDIT=<放快取副本的資料夾>。只讀副本
final class AlbumGroupingAuditTests: XCTestCase {
    private struct CacheRow: Decodable {
        let track: LibraryTrack?
    }

    func testAuditRealLibrary() throws {
        guard let folder = ProcessInfo.processInfo.environment["LC_MATCH_AUDIT"] else { throw XCTSkip("沒有指定資料") }
        let data = try Data(contentsOf: URL(fileURLWithPath: folder).appendingPathComponent("library-v1.json"))
        let tracks = try JSONDecoder().decode([CacheRow].self, from: data).compactMap(\.track)
        let started = Date()
        let albums = LibraryBrowser.albums(from: tracks, addedAt: [:])
        print("AUDIT seconds=\(Date().timeIntervalSince(started)) tracks=\(tracks.count) albums=\(albums.count)",
              "folders=\(Set(tracks.map(LibraryBrowser.albumFolder)).count)")
        for (folder, parts) in Dictionary(grouping: albums.filter(\.sharesFolder), by: \.folder).sorted(by: { $0.key < $1.key }) {
            print("AUDIT split \(URL(fileURLWithPath: folder).lastPathComponent): " + parts.map { "\($0.title) (\($0.tracks.count))" }.joined(separator: " | "))
        }
    }
}
