//
//  AlbumCompletionTests.swift
//  LosslessCompanionTests
//
//  Apple Music 只收了專輯的一部分時，專輯頁要列出整張，只有本地檔案的歌標示「僅本地」。
//

import XCTest
@testable import LosslessCompanion

final class AlbumCompletionTests: XCTestCase {
    /// 走一遍 App 的流程：配對、分組，再補上本地的歌
    private func completed(_ tracks: [LibraryTrack], _ entries: [MusicPlaylistEntry], merges: AlbumMerges = AlbumMerges()) -> [String: [AlbumSong]] {
        let resolution = MatchResolver.resolve(tracks: tracks, entries: entries, decisions: MatchDecisions())
        let index = LibraryIndex.build(tracks: tracks, addedAt: [:], apple: resolution.apple, merges: merges)
        return AlbumCompletion.songs(albums: MusicRecents.allAlbums(from: entries), localAlbums: index.albums,
                                     matches: resolution.matches, apple: resolution.apple) { merges.lookup.merge(for: $0.id) != nil }
    }

    private func summary(_ songs: [AlbumSong]?) -> [String] {
        (songs ?? []).map { song in
            switch song {
            case .apple(let entry): entry.title
            case .local(let track): "僅本地 " + track.title
            }
        }
    }

    private func album(_ titles: [String], album: String = "Album", folder: String = "/m/album") -> [LibraryTrack] {
        titles.enumerated().map {
            makeTrack(title: $1, album: album, number: $0 + 1, seconds: 200 + Double($0) * 10, path: "\(folder)/\($0 + 1).flac")
        }
    }

    func testMissingSongsAreListedInAlbumOrder() {
        let tracks = album(["One", "Two", "Three", "Four"])
        let entries = [makeEntry(0, title: "Two", number: 2, seconds: 210), makeEntry(1, title: "Four", number: 4, seconds: 230)]
        let result = completed(tracks, entries)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(summary(result.values.first), ["僅本地 One", "Two", "僅本地 Three", "Four"])
    }

    func testACompleteAppleAlbumIsLeftAlone() {
        let entries = ["One", "Two"].enumerated().map { makeEntry($0, title: $1, number: $0 + 1, seconds: 200 + Double($0) * 10) }
        XCTAssertTrue(completed(album(["One", "Two"]), entries).isEmpty)
    }

    /// 沒有本地檔案的 Apple Music 歌曲照樣留著
    func testSongsWithoutALocalFileStay() {
        let entries = [makeEntry(0, title: "One", number: 1, seconds: 200), makeEntry(1, title: "Bonus", number: 9, seconds: 300)]
        let songs = completed(album(["One", "Two"]), entries).values.first
        XCTAssertEqual(summary(songs), ["One", "僅本地 Two", "Bonus"])
    }

    /// 精選輯裡的歌配到原專輯的檔案時，不能把整張原專輯塞進精選輯
    func testACompilationDoesNotPullInTheOriginalAlbum() {
        let entries = [makeEntry(0, title: "One", album: "Greatest Hits", number: 7, seconds: 200)]
        XCTAssertTrue(completed(album(["One", "Two", "Three"]), entries).isEmpty)
    }

    /// 單曲頁不需要變成整張專輯；同名的單曲資料夾則要補上其他曲目
    func testASingleOnlyTakesItsOwnFolder() {
        let single = [makeEntry(0, title: "Song", album: "Song - Single", number: 1, seconds: 200)]
        XCTAssertTrue(completed(album(["Song", "Two", "Three", "Four", "Five"], album: "Song"), single).isEmpty)
        XCTAssertEqual(summary(completed(album(["Song", "Song (Instrumental)"], album: "Song"), single).values.first),
                       ["Song", "僅本地 Song (Instrumental)"])
    }

    /// 標準版與豪華版都對得上時，只補給收了比較多首的那一張
    func testExtrasGoToOneEdition() {
        let tracks = album(["One", "Two", "Three", "Four"])
        let entries = [makeEntry(0, title: "One", number: 1, seconds: 200), makeEntry(1, title: "Two", number: 2, seconds: 210),
                       makeEntry(2, title: "One", album: "Album (Deluxe Edition)", number: 1, seconds: 200)]
        let result = completed(tracks, entries)
        XCTAssertEqual(result.values.map(summary), [["One", "Two", "僅本地 Three", "僅本地 Four"]])
    }

    /// 同一張專輯被拆成兩個資料夾，第二個資料夾裡沒有任何歌配對到
    func testAnAlbumSplitOverFoldersIsJoined() {
        let first = album(["One", "Two"], folder: "/m/Album (2023)")
        let second = [makeTrack(title: "Three", number: 3, seconds: 220, path: "/m/Album (2024)/3.flac")]
        let entries = [makeEntry(0, title: "One", number: 1, seconds: 200)]
        XCTAssertEqual(summary(completed(first + second, entries).values.first), ["One", "僅本地 Two", "僅本地 Three"])
    }

    /// 同一首歌的另一份檔案不能多列一次
    func testCopiesAreNotListedTwice() {
        let copy = makeTrack(title: "One", number: 1, seconds: 201, path: "/m/Album (2024)/1.flac")
        let other = makeTrack(title: "Two", number: 2, seconds: 210, rate: 96_000, bits: 24, path: "/m/Album (2024)/2.flac")
        let entries = [makeEntry(0, title: "One", number: 1, seconds: 200)]
        let songs = completed(album(["One", "Two"]) + [copy, other], entries).values.first
        XCTAssertEqual(summary(songs), ["One", "僅本地 Two"])
        XCTAssertEqual(songs?.last, .local(other), "留下規格高的那一份")
    }

    /// Apple Music 把這首歌收在單曲裡，仍然可以串流，不是僅本地
    func testASongOnAnotherAppleAlbumIsNotLocalOnly() {
        let single = makeEntry(1, title: "Two", album: "Two - Single", number: 1, seconds: 210)
        let result = completed(album(["One", "Two", "Three"]), [makeEntry(0, title: "One", number: 1, seconds: 200), single])
        let songs = result.values.first { $0.count == 3 }
        XCTAssertEqual(summary(songs), ["One", "Two", "僅本地 Three"])
        XCTAssertEqual(songs?[1], .apple(single))
    }

    /// 一個資料夾放了好幾張單曲時，只算這張專輯的；使用者自己合併的專輯則全部都算
    func testLooseSinglesInOneFolderStayApart() throws {
        let tracks = [makeTrack(title: "One", album: "One", number: 1, seconds: 200, path: "/m/singles/1.flac"),
                      makeTrack(title: "Two", album: "Two", number: 1, seconds: 210, path: "/m/singles/2.flac")]
        let entries = [makeEntry(0, title: "One", album: "One - Single", number: 1, seconds: 200)]
        XCTAssertTrue(completed(tracks, entries).isEmpty)

        let albums = LibraryIndex.build(tracks: tracks, addedAt: [:], apple: [:]).albumsByPath
        let ids = try tracks.map { try XCTUnwrap(albums[$0.path]?.id) }
        var merges = AlbumMerges()
        merges.merge(target: ids[0], sources: [ids[1]], title: nil, contents: MergedContents(tracks: tracks))
        XCTAssertEqual(completed(tracks, entries, merges: merges).values.first?.count, 2)
    }

    // MARK: Queue

    func testLocalSongsJoinTheQueue() {
        let track = makeTrack(title: "Two", number: 2, path: "/m/2.flac")
        let entry = makeEntry(0, title: "One", number: 1)
        let playlist = MusicPlaylist(id: "AA", name: "Album", isSmart: false, isSubscription: false, entries: [entry])
        let songs: [AlbumSong] = [.apple(entry), .local(track)]

        let built = QueueBuilder.items(for: playlist, songs: songs, startingAt: .local(track), preference: .preferLocal) { _ in nil }
        XCTAssertEqual(built.items.map(\.route), [.appleMusic, .local])
        XCTAssertEqual(built.items.last?.id, track.path, "清單的列用同一個 id，才知道正在播哪一首")
        XCTAssertEqual(built.index, 1)

        let streamed = QueueBuilder.items(for: playlist, songs: songs, startingAt: nil, preference: .appleMusicOnly) { _ in nil }
        XCTAssertEqual(streamed.items.map(\.title), ["One"])
    }
}

/// 播放中與待播清單裡的歌重新配對
final class QueueRematchTests: XCTestCase {
    private let track = makeTrack(title: "File")
    private let item = streamItem("a", trackID: "A")

    private func rematched(_ item: QueueItem, _ match: LibraryTrack?, _ preference: RoutePreference, isStreamable: Bool = true) -> QueueItem {
        QueueBuilder.rematched(item, match: match, isStreamable: isStreamable, preference: preference)
    }

    func testANewLinkPlaysTheLocalFile() {
        let result = rematched(item, track, .preferLocal)
        XCTAssertEqual(result.route, .local)
        XCTAssertEqual(result.local, track)
        XCTAssertEqual(result.id, item.id)
        XCTAssertEqual(rematched(item, track, .appleMusicOnly).route, .appleMusic)
    }

    func testRemovingTheLinkGoesBackToStreaming() {
        let linked = rematched(item, track, .preferLocal)
        XCTAssertEqual(rematched(linked, nil, .preferLocal), item)
        XCTAssertEqual(rematched(linked, nil, .localOnly), linked, "只播本地時沒有別的來源，維持原樣")
        XCTAssertEqual(rematched(linked, nil, .preferLocal, isStreamable: false), linked)
    }

    /// 使用者選了「以 Apple Music 播放」，配對沒有變就不能改回本地
    func testAForcedRouteSurvives() {
        let forced = QueueItem(id: "a", title: "a", artist: "A", album: "B", duration: 200, route: .appleMusic, local: track, stream: item.stream)
        XCTAssertEqual(rematched(forced, track, .preferLocal), forced)
    }

    func testLocalFilesInTheQueueAreNotTouched() {
        let local = QueueItem(track: track)
        XCTAssertEqual(rematched(local, nil, .preferLocal), local)
    }
}
