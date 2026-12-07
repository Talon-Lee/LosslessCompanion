//
//  LocalOnlyTests.swift
//  LosslessCompanionTests
//
//  「僅本地」的分類：沒有任何候選的本地檔案，加上使用者標記的。
//

import XCTest
@testable import LosslessCompanion

final class LocalOnlyTests: XCTestCase {
    private func track(_ name: String) -> LibraryTrack {
        LibraryTrack(path: "/Music/\(name).flac", title: name, artist: "A", album: "B", trackNumber: 0, discNumber: 0,
                     sampleRate: 44100, bitsPerSample: 16, frameCount: 44100 * 200,
                     titleKey: "", artistKey: "", searchKey: "")
    }

    private func paths(_ tracks: [LibraryTrack]) -> [String] { tracks.map(\.title) }

    func testNoCandidateIsLocalOnlyAndCandidateIsReview() {
        let none = track("none"), some = track("some")
        let result = MatchResolver.localOnly(in: [none, some], scores: [some.path: 60], duplicates: [:],
                                             decisions: MatchDecisions(), hasMusicLibrary: true)
        XCTAssertEqual(paths(result), ["none"])
    }

    func testBelowMinimumScoreCountsAsNoCandidate() {
        let weak = track("weak")
        let result = MatchResolver.localOnly(in: [weak], scores: [weak.path: MatchSuggester.minimumScore - 1], duplicates: [:],
                                             decisions: MatchDecisions(), hasMusicLibrary: true)
        XCTAssertEqual(paths(result), ["weak"])
    }

    func testMarkedLocalOnlyStaysEvenWithCandidates() {
        let marked = track("marked")
        var decisions = MatchDecisions()
        decisions.markLocalOnly(marked.path)
        let result = MatchResolver.localOnly(in: [marked], scores: [marked.path: 90], duplicates: [:],
                                             decisions: decisions, hasMusicLibrary: true)
        XCTAssertEqual(paths(result), ["marked"])
    }

    func testDuplicatesAreNotLocalOnly() {
        let copy = track("copy"), kept = track("kept")
        let result = MatchResolver.localOnly(in: [copy], scores: [:], duplicates: [copy.path: kept],
                                             decisions: MatchDecisions(), hasMusicLibrary: true)
        XCTAssertTrue(result.isEmpty)
    }

    func testEmptyMusicLibraryDoesNotSplit() {
        let result = MatchResolver.localOnly(in: [track("a"), track("b")], scores: [:], duplicates: [:],
                                             decisions: MatchDecisions(), hasMusicLibrary: false)
        XCTAssertTrue(result.isEmpty)
    }

    func testEmptyMusicLibraryKeepsExplicitMarks() {
        let marked = track("marked")
        var decisions = MatchDecisions()
        decisions.markLocalOnly(marked.path)
        let result = MatchResolver.localOnly(in: [marked, track("other")], scores: [:], duplicates: [:],
                                             decisions: decisions, hasMusicLibrary: false)
        XCTAssertEqual(paths(result), ["marked"])
    }
}
