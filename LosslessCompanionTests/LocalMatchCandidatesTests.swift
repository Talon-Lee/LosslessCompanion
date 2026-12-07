//
//  LocalMatchCandidatesTests.swift
//  LosslessCompanionTests
//
//  從 Apple Music 歌曲找本地檔案的排序與篩選。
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

    func testExactTitleAndArtistBeatsSameTitleOtherArtist() {
        let other = track("Song", artist: "Other", seconds: 200)
        let exact = track("Song", artist: "Me", seconds: 230)
        let result = LocalMatchCandidates.rank(entry: entry("Song", artist: "Me", seconds: 200), tracks: [other, exact], query: "", limit: 50)
        XCTAssertEqual(result.map(\.path), [exact.path, other.path])
    }

    func testCloserDurationWinsAmongEqualTitles() {
        let far = track("Song", artist: "Me", seconds: 260, name: "far")
        let near = track("Song", artist: "Me", seconds: 201, name: "near")
        let result = LocalMatchCandidates.rank(entry: entry("Song", artist: "Me", seconds: 200), tracks: [far, near], query: "", limit: 50)
        XCTAssertEqual(result.map(\.path), [near.path, far.path])
    }

    func testQueryTokensFilterCaseAndWidthInsensitive() {
        let a = track("Blue Moon", artist: "Me", seconds: 200)
        let b = track("Red Sun", artist: "Me", seconds: 200)
        let result = LocalMatchCandidates.rank(entry: entry("Song", artist: "Me", seconds: 200), tracks: [a, b], query: "ＢＬＵＥ me", limit: 50)
        XCTAssertEqual(result.map(\.path), [a.path])
    }

    func testEmptyQueryKeepsOnlySuggestions() {
        let unrelated = track("Other", artist: "Nobody", seconds: 200)
        let result = LocalMatchCandidates.rank(entry: entry("Song", artist: "Me", seconds: 200), tracks: [unrelated], query: "", limit: 50)
        XCTAssertTrue(result.isEmpty)
    }

    func testLimitIsRespected() {
        let tracks = (0..<10).map { track("Song", artist: "Me", seconds: 200 + Double($0), name: "n\($0)") }
        let result = LocalMatchCandidates.rank(entry: entry("Song", artist: "Me", seconds: 200), tracks: tracks, query: "song", limit: 3)
        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result.first?.path, tracks[0].path)
    }
}
