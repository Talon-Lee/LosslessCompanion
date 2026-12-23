//
//  LocalMatchCandidatesTests.swift
//  LosslessCompanionTests
//
//  從 Apple Music 歌曲找本地檔案的排序、篩選與檔案位置搜尋。
//

import XCTest
@testable import LosslessCompanion

final class LocalMatchCandidatesTests: XCTestCase {
    private func track(_ title: String, artist: String, seconds: Double, name: String? = nil) -> LibraryTrack {
        LibraryTrack(path: "/Music/\(name ?? title)-\(artist).flac", title: title, artist: artist, album: "Album", trackNumber: 0, discNumber: 0,
                     sampleRate: 44100, bitsPerSample: 16, frameCount: Int64(seconds * 44100),
                     titleKey: SearchText.normalize(title), artistKey: SearchText.normalize(artist),
                     searchKey: SearchText.normalize([title, artist, "Album"].joined(separator: "\n")))
    }

    private func entry(_ title: String, artist: String, seconds: Double) -> MusicPlaylistEntry {
        MusicPlaylistEntry(position: 0, trackID: "T1", title: title, artist: artist, albumArtist: "", album: "Album",
                           duration: seconds, trackNumber: 0, discNumber: 0, year: 0, cloudStatus: "subscription")
    }

    private func candidates(_ entry: MusicPlaylistEntry, _ tracks: [LibraryTrack], aliases: [String: Set<String>] = [:]) -> LocalMatchCandidates {
        LocalMatchCandidates(entry: entry, index: LocalMatchIndex(tracks: tracks), aliases: aliases)
    }

    // MARK: Song information

    func testExactTitleAndArtistBeatsSameTitleOtherArtist() {
        let other = track("Song", artist: "Other", seconds: 200)
        let exact = track("Song", artist: "Me", seconds: 230)
        let result = candidates(entry("Song", artist: "Me", seconds: 200), [other, exact]).suggestions()
        XCTAssertEqual(result.map(\.id), [exact.path, other.path])
    }

    func testCloserDurationWinsAmongEqualTitles() {
        let far = track("Song", artist: "Me", seconds: 260, name: "far")
        let near = track("Song", artist: "Me", seconds: 201, name: "near")
        let result = candidates(entry("Song", artist: "Me", seconds: 200), [far, near]).suggestions()
        XCTAssertEqual(result.map(\.id), [near.path, far.path])
    }

    func testQueryTokensFilterCaseAndWidthInsensitive() {
        let a = track("Blue Moon", artist: "Me", seconds: 200)
        let b = track("Red Sun", artist: "Me", seconds: 200)
        let result = candidates(entry("Song", artist: "Me", seconds: 200), [a, b]).search("ＢＬＵＥ me")
        XCTAssertEqual(result.map(\.id), [a.path])
    }

    func testSuggestionsLeaveOutUnrelatedSongs() {
        let unrelated = track("Other", artist: "Nobody", seconds: 200)
        let found = candidates(entry("Song", artist: "Me", seconds: 200), [unrelated])
        XCTAssertTrue(found.suggestions().isEmpty)
        XCTAssertEqual(found.search("other").map(\.id), [unrelated.path], "自己輸入的一定要找得到")
    }

    func testLimitIsRespected() {
        let tracks = (0..<10).map { track("Song", artist: "Me", seconds: 200 + Double($0), name: "n\($0)") }
        let result = candidates(entry("Song", artist: "Me", seconds: 200), tracks).search("song", limit: 3)
        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result.first?.id, tracks[0].path)
    }

    func testArtistNamesLearnedFromOtherSongsCount() {
        let song = track("Song", artist: "André Rieu", seconds: 200)
        let entry = entry("Song", artist: "安德烈・瑞歐", seconds: 200)
        let aliases = [TrackMatcher.artistSet(entry.artist).first!: TrackMatcher.artistSet(song.artist)]
        XCTAssertFalse(candidates(entry, [song]).suggestions()[0].reasons.contains(.sameArtist))
        XCTAssertTrue(candidates(entry, [song], aliases: aliases).suggestions()[0].reasons.contains(.sameArtist))
    }

    // MARK: File location

    private func file(_ path: String, title: String = "Song", artist: String = "Me", seconds: Double = 200) -> LibraryTrack {
        makeTrack(title: title, artist: artist, seconds: seconds, path: path)
    }

    private func locate(_ text: String, in tracks: [LibraryTrack], entry: MusicPlaylistEntry? = nil) -> [String] {
        guard let location = FileLocation(text, home: "/Users/me") else { return [] }
        return candidates(entry ?? self.entry("Another", artist: "Nobody", seconds: 10), tracks).search(location: location).map(\.id)
    }

    func testWordsMatchAnyPartOfThePath() {
        let a = file("/Users/me/Music/日本/Ado/Zanmu (2024)/03 Show.flac")
        let b = file("/Users/me/Music/日本/Ado/狂言/03 Show.flac")
        XCTAssertEqual(locate("ado zanmu", in: [a, b]), [a.path])
        XCTAssertEqual(locate("Ado/狂言", in: [a, b]), [b.path])
        XCTAssertEqual(locate("flac 日本", in: [a, b]).count, 2)
        XCTAssertTrue(locate("Yorushika", in: [a, b]).isEmpty)
    }

    func testAPastedPathFindsTheFileOrItsFolder() {
        let a = file("/Users/me/Music/Blue Album/01 One.flac")
        let b = file("/Users/me/Music/Blue Album/02 Two.flac")
        let c = file("/Users/me/Music/Red Album/01 One.flac")
        let tracks = [a, b, c]
        XCTAssertEqual(locate(a.path, in: tracks), [a.path])
        XCTAssertEqual(locate("  '\(a.path)'\n", in: tracks), [a.path], "從 Finder 複製的路徑可能帶引號")
        XCTAssertEqual(locate(#"/Users/me/Music/Blue\ Album/"#, in: tracks), [a.path, b.path], "終端機的寫法")
        XCTAssertEqual(locate("~/music/blue album", in: tracks), [a.path, b.path], "檔案系統不分大小寫")
        XCTAssertEqual(locate("file:///Users/me/Music/Red%20Album/01%20One.flac", in: tracks), [c.path])
    }

    func testDecomposedFileNamesAreFound() {
        let track = file("/Users/me/Music/がぎ/01.flac".decomposedStringWithCanonicalMapping)
        XCTAssertEqual(locate("/Users/me/Music/がぎ", in: [track]), [track.path])
        XCTAssertEqual(locate("がぎ", in: [track]), [track.path])
    }

    func testLocationResultsKeepFinderOrderAfterTheLikelyOnes() {
        let tracks = [file("/m/A/10 J.flac", title: "J"), file("/m/A/2 B.flac", title: "B"), file("/m/A/3 Song.flac", title: "Song")]
        let entry = entry("Song", artist: "Me", seconds: 200)
        XCTAssertEqual(locate("/m/A", in: tracks, entry: entry), ["/m/A/3 Song.flac", "/m/A/2 B.flac", "/m/A/10 J.flac"])
    }

    func testEmptyLocationsAreIgnored() {
        XCTAssertNil(FileLocation("  "))
        XCTAssertNil(FileLocation("''"))
    }

    func testDisplayedPathStartsInsideTheMusicFolder() {
        XCTAssertEqual(FileLocation.displayPath("/Users/me/Music/Ado/1.flac", folders: ["/Users/me/Music"]), "Ado/1.flac")
        XCTAssertEqual(FileLocation.displayPath("/Users/me/Music/Ado/1.flac", folders: ["/Users/me", "/Users/me/Music/"]), "Ado/1.flac")
        XCTAssertEqual(FileLocation.displayPath("/Volumes/USB/1.flac", folders: ["/Users/me/Music"]), "/Volumes/USB/1.flac")
    }
}

/// 從 Finder 選的檔案能不能直接連結
final class FinderFileStatusTests: XCTestCase {
    private struct CacheEntry: Encodable {
        let path: String
        var size: Int64 = 1
        var modified = 1.0
        var track: LibraryTrack?
        var rejection: String?
    }

    private var root: URL!

    override func setUpWithError() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("finder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Music"), withIntermediateDirectories: true)
        // 掃描存的是解開捷徑之後的路徑（/var 其實是 /private/var）
        root = URL(fileURLWithPath: String(cString: realpath(folder.path, nil)))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func testEachKindOfFile() throws {
        let music = root.appendingPathComponent("Music")
        func file(_ name: String, in folder: URL) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try Data([0]).write(to: url)
            return url
        }
        let good = try file("good.flac", in: music), hiRes = try file("hires.flac", in: music), lossy = try file("lossy.mp3", in: music)
        let new = try file("new.flac", in: music), outside = try file("outside.flac", in: root)
        let track = makeTrack(title: "Good", path: good.path)
        let entries = [CacheEntry(path: good.path, track: track),
                       CacheEntry(path: hiRes.path, track: makeTrack(title: "Hi-Res", rate: 768_000, bits: 32, path: hiRes.path)),
                       CacheEntry(path: lossy.path, rejection: "有損格式")]
        let cache = root.appendingPathComponent("library.json")
        try JSONEncoder().encode(entries).write(to: cache)

        let library = LocalLibrary(folders: [music.path], cacheURL: cache)
        library.updateCapabilities(DeviceCapabilities(sampleRates: [44_100], maxBits: 24))

        XCTAssertEqual(library.status(ofFile: good), .playable(track))
        XCTAssertEqual(library.status(ofFile: lossy), .unplayable(reason: "有損格式"))
        XCTAssertEqual(library.status(ofFile: new), .unscanned)
        XCTAssertEqual(library.status(ofFile: outside), .outside)
        guard case .unplayable = library.status(ofFile: hiRes) else { return XCTFail("DAC 不支援的規格不能連結") }

        // 從捷徑選進來的也要認得
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: music)
        XCTAssertEqual(library.status(ofFile: alias.appendingPathComponent("good.flac")), .playable(track))
    }
}
