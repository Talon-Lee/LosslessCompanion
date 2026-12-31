//
//  ScatteredAlbumTests.swift
//  LosslessCompanionTests
//
//  檔案不在同一個資料夾，也可能被當成同一張專輯：分碟的子資料夾，以及使用者合併專輯留下的紀錄。
//

import XCTest
@testable import LosslessCompanion

private func song(_ title: String, album: String, artist: String, number: Int, folder: String, rate: Double = 44_100,
                  albumArtist: String? = nil) -> LibraryTrack {
    var track = makeTrack(title: title, artist: artist, album: album, number: number, rate: rate, bits: 24, path: "\(folder)/\(title).flac")
    track.albumArtist = albumArtist
    track.genre = "Rock"
    return track
}

private let busTitle = "NIGHT BUS - The Complete Edition"

private func bus(in folder: String) -> [LibraryTrack] {
    [song("Night Bus", album: busTitle, artist: "Paper Lanterns", number: 1, folder: folder, rate: 384_000),
     song("Night Bus - Duet Ver.", album: busTitle, artist: "Paper Lanterns x Glass Harbour", number: 2, folder: folder, rate: 384_000)]
}

private func garden(in folder: String) -> [LibraryTrack] {
    ["月の庭", "Tide Pt.2", "Windy Windy", "Tide"].enumerated().map {
        song($1, album: "月の庭", artist: "Velvet Orbit", number: $0 + 1, folder: folder)
    }
}

/// 專輯頁看到的樣子
private struct Page: Equatable, CustomStringConvertible {
    let title: String
    let artist: String
    let songs: Int
    /// 從第一首算起，連續幾首標示「僅本地」
    let localOnly: Int

    var description: String { "《\(title)》\(artist)，\(songs) 首，前 \(localOnly) 首僅本地" }

    /// 誤合時的樣子
    static let mixed = Page(title: busTitle, artist: "Velvet Orbit", songs: 6, localOnly: 2)
    static let separate = [Page(title: "月の庭", artist: "Velvet Orbit", songs: 4, localOnly: 0),
                           Page(title: busTitle, artist: "Paper Lanterns", songs: 2, localOnly: 2)]
}

/// 只有《月の庭》在 Apple Music 資料庫裡
private func pages(_ tracks: [LibraryTrack], merges: AlbumMerges = AlbumMerges()) -> [Page] {
    let apple = Dictionary(uniqueKeysWithValues: tracks.filter { $0.album == "月の庭" }.map {
        ($0.path, makeEntry(title: $0.title, artist: $0.artist, album: $0.album, number: $0.trackNumber))
    })
    return LibraryIndex.build(tracks: tracks, addedAt: [:], apple: apple, merges: merges).albums.map { album in
        Page(title: album.title, artist: album.artist, songs: album.tracks.count,
             localOnly: album.tracks.prefix { apple[$0.path] == nil }.count)
    }.sorted { $0.songs > $1.songs }
}

/// 修正前這些都會變成 Page.mixed
final class UnrelatedDiscFolderTests: XCTestCase {
    func testDiscFoldersOfUnrelatedAlbumsAreSeparate() {
        XCTAssertEqual(pages(bus(in: "/m/CD1") + garden(in: "/m/CD2")), Page.separate)
    }

    func testDiscFolderNextToLooseFilesIsSeparate() {
        XCTAssertEqual(pages(bus(in: "/m") + garden(in: "/m/CD1")), Page.separate)
        XCTAssertEqual(pages(bus(in: "/m/\(busTitle)") + garden(in: "/m/\(busTitle)/Disc 2")), Page.separate)
    }

    func testDiscFolderNextToSeveralLooseAlbumsIsItsOwnAlbum() {
        let other = [song("Ash", album: "Lighthouse", artist: "Slow Trains", number: 1, folder: "/m")]
        XCTAssertEqual(pages(bus(in: "/m") + other + garden(in: "/m/CD1")),
                       Page.separate + [Page(title: "Lighthouse", artist: "Slow Trains", songs: 1, localOnly: 1)])
    }

    func testAlbumsFromDiscFoldersCanBeOpenedAndMergedOnTheirOwn() throws {
        let tracks = bus(in: "/m/CD1") + garden(in: "/m/CD2")
        let index = LibraryIndex.build(tracks: tracks, addedAt: [:], apple: [:])
        let first = try XCTUnwrap(index.albumsByPath[tracks[0].path]), second = try XCTUnwrap(index.albumsByPath[tracks[2].path])
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(first.folder, "/m")
        XCTAssertTrue(first.sharesFolder)

        var merges = AlbumMerges()
        merges.merge(target: first.id, sources: [second.id], title: nil, contents: MergedContents(tracks: tracks))
        XCTAssertEqual(pages(tracks, merges: merges), [.mixed])
    }
}

final class RelatedDiscFolderTests: XCTestCase {
    private func assertOneAlbum(_ tracks: [LibraryTrack], line: UInt = #line) {
        XCTAssertEqual(LibraryBrowser.albums(from: tracks, addedAt: [:]).map(\.id), ["/m/Box"], line: line)
    }

    private func disc(_ number: Int, album: String, artist: String, albumArtist: String? = nil) -> LibraryTrack {
        song("Song \(number)", album: album, artist: artist, number: 1, folder: "/m/Box/Disc \(number)", albumArtist: albumArtist)
    }

    func testDiscsWithTheSameArtistStayTogether() {
        assertOneAlbum([disc(1, album: "Harbour", artist: "Paper Lanterns"), disc(2, album: "Live at the Pier", artist: "Paper Lanterns")])
        assertOneAlbum([disc(1, album: "Harbour", artist: "Slow Trains", albumArtist: "Various Artists"),
                        disc(2, album: "Garden", artist: "Velvet Orbit", albumArtist: "Various Artists")])
    }

    func testDiscsWithSimilarNamesStayTogether() {
        assertOneAlbum([disc(1, album: "Harbour Sessions", artist: "Slow Trains"), disc(2, album: "Harbour Sessions (Bonus)", artist: "Velvet Orbit")])
    }

    func testDiscsNamedAfterTheFolderStayTogether() {
        let tracks = [song("A", album: "Pier Hits Vol. 1", artist: "Slow Trains", number: 1, folder: "/m/Pier Hits/CD1"),
                      song("B", album: "Pier Hits Vol. 2", artist: "Velvet Orbit", number: 1, folder: "/m/Pier Hits/CD2")]
        XCTAssertEqual(LibraryBrowser.albums(from: tracks, addedAt: [:]).map(\.id), ["/m/Pier Hits"])
    }

    func testBoxSetOfDifferentAlbumsStaysTogether() {
        assertOneAlbum([disc(1, album: "Harbour", artist: "Slow Trains"), disc(2, album: "Garden", artist: "Velvet Orbit"),
                        disc(3, album: "Lighthouse", artist: "Paper Lanterns")])
    }

    func testDiscWithoutTagsStaysWithTheAlbum() {
        var untagged = disc(2, album: "Box", artist: "Artist")
        untagged.hasAlbumTag = false
        assertOneAlbum([disc(1, album: "Harbour", artist: "Slow Trains"), untagged])
    }
}

final class ReusedMergeFolderTests: XCTestCase {
    /// 使用者把兩個資料夾裡的《NIGHT BUS》合併，之後第二個資料夾換放了別的專輯
    private func mergeOfBus(moves: [FileMove]? = nil) -> (merges: AlbumMerges, history: [OrganizeRecord]) {
        var merges = AlbumMerges()
        merges.merge(target: "/m/Bus", sources: ["/m/New"], title: nil)
        let record = OrganizeRecord(id: UUID(), date: Date(), title: "", moves: moves ?? [], tags: [], mergedAlbum: "/m/Bus", mergedFolders: ["/m/New"])
        return (merges, [record])
    }

    func testAlbumPutIntoAMergedFolderLaterIsSeparate() {
        var merges = AlbumMerges()
        merges.merge(target: "/m/Bus", sources: ["/m/New"], title: nil,
                     contents: MergedContents(tracks: [bus(in: "/m/Bus")[0], bus(in: "/m/New")[1]]))
        XCTAssertEqual(pages(bus(in: "/m/Bus") + garden(in: "/m/New"), merges: merges), Page.separate)
        XCTAssertEqual(pages([bus(in: "/m/Bus")[0], bus(in: "/m/New")[1]] + garden(in: "/m/New"), merges: merges), Page.separate)
    }

    func testMissingSongOfTheMergedAlbumStillJoins() {
        var merges = AlbumMerges()
        merges.merge(target: "/m/Bus", sources: ["/m/New"], title: nil, contents: MergedContents(tracks: bus(in: "/m/Bus")))
        let late = song("Night Bus (Live)", album: "Night Bus", artist: "Paper Lanterns", number: 3, folder: "/m/New")
        XCTAssertEqual(pages(bus(in: "/m/Bus") + [late], merges: merges).map(\.songs), [3])
    }

    /// 使用者自己合併的不管多不像都保留，改了標籤或檔名之後也一樣
    func testManualMergeOfUnrelatedAlbumsIsKept() {
        let tracks = bus(in: "/m/Bus") + garden(in: "/m/New")
        var merges = AlbumMerges()
        merges.merge(target: "/m/Bus", sources: ["/m/New"], title: nil, contents: MergedContents(tracks: tracks))
        XCTAssertEqual(pages(tracks, merges: merges), [.mixed])

        let retagged = tracks.map { song($0.title, album: "Lighthouse", artist: "Slow Trains", number: $0.trackNumber, folder: $0.folder) }
        XCTAssertEqual(pages(retagged, merges: merges).map(\.songs), [6])

        let renamed = retagged.map { song("New \($0.title)", album: $0.album, artist: $0.artist, number: $0.trackNumber, folder: $0.folder) }
        merges.apply(zip(retagged, renamed).map { FileMove(from: $0.path, to: $1.path) })
        XCTAssertEqual(pages(renamed, merges: merges).map(\.songs), [6])
    }

    func testOldRecordLearnsWhatItHoldsNow() {
        var (merges, history) = mergeOfBus()
        let now = [bus(in: "/m/Bus")[0], bus(in: "/m/New")[1]]
        merges.learnContents(from: LibraryIndex.build(tracks: now, addedAt: [:], apple: [:], merges: merges).albumsByID, history: history)
        XCTAssertEqual(pages(now + garden(in: "/m/New"), merges: merges), Page.separate)
    }

    /// 舊的紀錄分不出是不是使用者要的，照樣保留
    func testOldRecordOfUnrelatedAlbumsIsKept() {
        var (merges, history) = mergeOfBus()
        let now = bus(in: "/m/Bus") + garden(in: "/m/New")
        XCTAssertEqual(pages(now, merges: merges), [.mixed])
        merges.learnContents(from: LibraryIndex.build(tracks: now, addedAt: [:], apple: [:], merges: merges).albumsByID, history: history)
        XCTAssertEqual(pages(now, merges: merges), [.mixed])
        merges.split(target: "/m/Bus")
        XCTAssertEqual(pages(now, merges: merges), Page.separate)
    }

    /// 本 App 搬空過的資料夾，現在裡面的歌一定是後來放的
    func testOldRecordSeparatesAFolderTheAppHadEmptied() {
        var (merges, history) = mergeOfBus(moves: [FileMove(from: "/m/New/Night Bus - Duet Ver.flac", to: "/m/Bus/Night Bus - Duet Ver.flac")])
        let now = bus(in: "/m/Bus") + garden(in: "/m/New")
        XCTAssertEqual(pages(now, merges: merges), [.mixed])
        merges.learnContents(from: LibraryIndex.build(tracks: now, addedAt: [:], apple: [:], merges: merges).albumsByID, history: history)
        XCTAssertEqual(pages(now, merges: merges), Page.separate)
    }

    func testOldRecordWaitsUntilEveryFolderIsReadable() {
        var (merges, history) = mergeOfBus()
        merges.learnContents(from: LibraryIndex.build(tracks: bus(in: "/m/Bus"), addedAt: [:], apple: [:], merges: merges).albumsByID, history: history)
        XCTAssertNil(merges.merge(containing: "/m/New")?.contents)
        XCTAssertEqual(pages(bus(in: "/m/Bus") + garden(in: "/m/New"), merges: merges), [.mixed])
    }

    func testMergedPartStaysMergedAfterTheOtherAlbumLeavesTheFolder() throws {
        let tracks = bus(in: "/m/Mixed") + garden(in: "/m/Mixed")
        let extra = song("Night Bus (Live)", album: "Night Bus", artist: "Paper Lanterns", number: 3, folder: "/m/Extra")
        let part = try XCTUnwrap(LibraryIndex.build(tracks: tracks + [extra], addedAt: [:], apple: [:]).albumsByPath[tracks[0].path])
        var merges = AlbumMerges()
        merges.merge(target: part.id, sources: ["/m/Extra"], title: nil, contents: MergedContents(tracks: part.tracks + [extra]))
        XCTAssertEqual(pages(bus(in: "/m/Mixed") + [extra], merges: merges).map(\.songs), [3])
    }

    func testRecordsFromEarlierVersionsStillOpen() throws {
        let saved = Data(#"{"merges":{"/a":{"folders":["/a","/b"],"title":"T"}}}"#.utf8)
        let merges = try JSONDecoder().decode(AlbumMerges.self, from: saved)
        XCTAssertEqual(merges.merge(containing: "/b")?.title, "T")
        XCTAssertNil(merges.merge(containing: "/b")?.contents)
    }
}
