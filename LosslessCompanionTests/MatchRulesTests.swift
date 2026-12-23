//
//  MatchRulesTests.swift
//  LosslessCompanionTests
//
//  版本、括號說明、專輯對齊與同一份錄音的規則。例子都取自真實音樂庫裡配錯或漏掉的歌。
//

import XCTest
@testable import LosslessCompanion

final class MatchRulesTests: XCTestCase {
    private func resolve(_ tracks: [LibraryTrack], _ entries: [MusicPlaylistEntry],
                         links: [(LibraryTrack, MusicPlaylistEntry)] = []) -> MatchResolution {
        var decisions = MatchDecisions()
        links.forEach { decisions.link($0.0, to: $0.1) }
        return MatchResolver.resolve(tracks: tracks, entries: entries, decisions: decisions)
    }

    // MARK: Versions

    func testReRecordedVersionsAreNotTheStudioRecording() {
        let matcher = TrackMatcher(tracks: [makeTrack(title: "Song", album: "Album", seconds: 200)])
        for title in ["Song (Apple Music Home Session)", "Song (Reloaded)", "Song (Orchestral)", "Song - From THE FIRST TAKE",
                      "Song (Extended)", "Song (A Cappella)", "Song (Unplugged)", "Song (Re-recorded)"] {
            XCTAssertNil(matcher.match(makeEntry(title: title, album: "Another", seconds: 200.6)), title)
        }
    }

    func testTheSameVersionInTwoLanguagesMatches() {
        let track = makeTrack(title: "Peter Pan -Orchestral Arrangement Version-", artist: "Yuuri", album: "Hibiku", number: 4, seconds: 256)
        let entries = [makeEntry(title: "ピーターパン -オーケストラアレンジver.-", artist: "Yuuri", album: "響", number: 4, seconds: 256)]
        XCTAssertEqual(TitleFingerprint(title: track.title).versions, TitleFingerprint(title: entries[0].title).versions)
    }

    func testAnotherNoteInBracketsNeedsTheExactSameLength() {
        let matcher = TrackMatcher(tracks: [makeTrack(title: "極楽浄土 [PROGRESS]", artist: "GARNiDELiA", album: "極楽浄土 [PROGRESS]", seconds: 217)])
        XCTAssertNil(matcher.match(makeEntry(title: "極楽浄土", artist: "GARNiDELiA", album: "Violet Cry", seconds: 218)))
        XCTAssertNotNil(matcher.match(makeEntry(title: "極楽浄土", artist: "GARNiDELiA", album: "Violet Cry", seconds: 217)))
    }

    func testNotesAboutTheSourceDoNotCount() {
        let matcher = TrackMatcher(tracks: [makeTrack(title: "My Heart Will Go On", artist: "Celine Dion", album: "Hits", seconds: 280)])
        XCTAssertNotNil(matcher.match(makeEntry(title: "My Heart Will Go On (From \"Titanic\")", artist: "Celine Dion", album: "Titanic", seconds: 281)))
    }

    func testTheExactWritingBeatsAHigherResolution() {
        let plain = makeTrack(title: "Song", number: 1, seconds: 200)
        let reprise = makeTrack(title: "Song (Reprise)", number: 9, seconds: 200, rate: 96_000, bits: 24)
        let matcher = TrackMatcher(tracks: [reprise, plain])
        XCTAssertEqual(matcher.match(makeEntry(title: "Song", number: 1, seconds: 200))?.track, plain)
        XCTAssertEqual(matcher.match(makeEntry(title: "Song (Reprise)", number: 9, seconds: 200))?.track, reprise)
    }

    // MARK: Artists

    func testShortNamesInsideAnotherNameAreNotTheSameArtist() {
        XCTAssertFalse(TrackMatcher.overlaps(TrackMatcher.artistSet("DA"), TrackMatcher.artistSet("Nightcordat25")))
        XCTAssertFalse(TrackMatcher.overlaps(TrackMatcher.artistSet("Sia"), TrackMatcher.artistSet("Anastasia")))
        XCTAssertTrue(TrackMatcher.overlaps(TrackMatcher.artistSet("G.E.M."), TrackMatcher.artistSet("G.E.M. 鄧紫棋")))
        XCTAssertTrue(TrackMatcher.overlaps(TrackMatcher.artistSet("Sia"), TrackMatcher.artistSet("Sia & David Guetta")))
    }

    /// 9Lana 的 "Let me battle" 同一張專輯有四個版本，長度一樣，只差在誰來客串
    func testGuestsDecideBetweenVersionsOfTheSameLength() {
        let solo = makeTrack(title: "Let me battle", artist: "9Lana", album: "Let me battle", number: 1, seconds: 180.5, path: "/m/1.flac")
        let muto = makeTrack(title: "Let me battle", artist: "9Lana, Muto", album: "Let me battle", number: 3, seconds: 181.2, path: "/m/3.flac")
        let entries = [
            makeEntry(0, title: "Let me battle", artist: "9Lana", album: "Let me battle", number: 1, seconds: 182.5),
            makeEntry(1, title: "Let me battle (feat. つぐ & みょみょ)", artist: "9Lana", album: "Let me battle", number: 2, seconds: 182.5),
            makeEntry(2, title: "Let me battle (feat. むト)", artist: "9Lana", album: "Let me battle", number: 3, seconds: 182.5),
            makeEntry(3, title: "Let me battle (feat. 缶缶)", artist: "9Lana", album: "Let me battle", number: 4, seconds: 182.5),
        ]
        let matches = resolve([solo, muto], entries).matches
        XCTAssertEqual(matches[entries[0].trackID]?.track, solo)
        XCTAssertEqual(matches[entries[2].trackID]?.track, muto)
        XCTAssertNil(matches[entries[1].trackID], "沒有這個版本的檔案，就用串流")
        XCTAssertNil(matches[entries[3].trackID])
    }

    func testARecordingIncludedTwiceKeepsItsFile() {
        let track = makeTrack(title: "Song", number: 1, seconds: 200)
        let entries = [makeEntry(0, title: "Song", number: 1, seconds: 200), makeEntry(1, title: "Song", number: 14, seconds: 200)]
        XCTAssertEqual(resolve([track], entries).matches.count, 2)
    }

    // MARK: Linked albums

    private let localTitles = ["Bathroom (LP Version)", "Happiness (LP Version)", "Dream (LP Version)", "Road (LP Version)", "Blue (LP Version)"]
    private let appleTitles = ["浴室", "快樂", "夢", "路", "藍色"]

    /// deca joins 的《浴室》：本地是英文歌名加 (LP Version)，長度又差了好幾秒
    private func bathroom() -> (tracks: [LibraryTrack], entries: [MusicPlaylistEntry]) {
        let lengths: [Double] = [255, 211, 246, 245, 212]
        let gaps: [Double] = [4, 2, -1, 2, -5]
        return (localTitles.indices.map { makeTrack(title: localTitles[$0], artist: "deca joins", album: "Bathroom (LP Version)", number: $0 + 1, seconds: lengths[$0]) },
                appleTitles.indices.map { makeEntry($0, title: appleTitles[$0], artist: "deca joins", album: "浴室", number: $0 + 1, seconds: lengths[$0] + gaps[$0]) })
    }

    func testTwoLinksCompleteTheRestOfTheAlbum() {
        let (tracks, entries) = bathroom()
        XCTAssertTrue(resolve(tracks, entries).matches.isEmpty)

        let matches = resolve(tracks, entries, links: [(tracks[0], entries[0]), (tracks[4], entries[4])]).matches
        XCTAssertEqual(entries.map { matches[$0.trackID]?.track }, tracks)
        XCTAssertEqual(matches[entries[1].trackID]?.confidence, .strong, "推得的不算使用者的決定")
    }

    func testOneLinkSaysNothingAboutTheAlbum() {
        let (tracks, entries) = bathroom()
        XCTAssertEqual(resolve(tracks, entries, links: [(tracks[0], entries[0])]).matches.count, 1)
    }

    func testLinksThatDisagreeAboutTheOrderAreIgnored() {
        let (tracks, entries) = bathroom()
        XCTAssertEqual(resolve(tracks, entries, links: [(tracks[0], entries[0]), (tracks[4], entries[3])]).matches.count, 2)
    }

    func testATrackMarkedLocalOnlyIsNotCompleted() {
        let (tracks, entries) = bathroom()
        var decisions = MatchDecisions()
        decisions.link([(tracks[0], entries[0]), (tracks[4], entries[4])])
        decisions.markLocalOnly(tracks[2].path)
        XCTAssertNil(MatchResolver.resolve(tracks: tracks, entries: entries, decisions: decisions).matches[entries[2].trackID])
    }

    // MARK: Albums aligned by automatic matches

    /// 三首自動對上，其餘翻譯歌名的歌照曲序接上
    func testAnAlbumWithSeveralMatchesFillsInTranslatedTitles() {
        let local = ["Intro", "Inori", "M", "夜の踊り子", "ミュージック"], apple = ["Intro", "Inori", "M", "Yoru No Odoriko", "Music"]
        let tracks = local.enumerated().map { makeTrack(title: $1, artist: "サカナクション", album: "sakanaction", number: $0 + 1, seconds: 200 + Double($0) * 9) }
        let entries = apple.enumerated().map { makeEntry($0, title: $1, artist: "サカナクション", album: "Sakanaction", number: $0 + 1, seconds: 203.5 + Double($0) * 9) }
        let matches = resolve(tracks, entries).matches
        XCTAssertEqual(entries.map { matches[$0.trackID]?.track }, tracks)
        XCTAssertEqual(matches[entries[4].trackID]?.confidence, .strong)
    }

    /// 只有兩首自動對上時證據不夠；長度差太多或同一種文字卻完全不同的歌名也不接。
    /// 最後一首的長度差 3.5 秒，單看位置與長度不足以配對
    func testAutomaticAlignmentNeedsMoreEvidence() {
        func pairs(_ local: [String], _ apple: [String], extra: Double = 3.5) -> [String?] {
            let tracks = local.enumerated().map { makeTrack(title: $1, artist: "サカナクション", album: "sakanaction", number: $0 + 1, seconds: 200 + Double($0) * 9) }
            let entries = apple.enumerated().map {
                makeEntry($0, title: $1, artist: "サカナクション", album: "Sakanaction", number: $0 + 1, seconds: 200 + Double($0) * 9 + ($0 == apple.count - 1 ? extra : 0))
            }
            let matches = resolve(tracks, entries).matches
            return entries.map { matches[$0.trackID]?.track.title }
        }
        XCTAssertNotNil(pairs(["Intro", "Inori", "M", "夜の踊り子"], ["Intro", "Inori", "M", "Yoru No Odoriko"]).last!)
        XCTAssertNil(pairs(["Intro", "Inori", "夜の踊り子"], ["Intro", "Inori", "Yoru No Odoriko"]).last!)
        XCTAssertNil(pairs(["Intro", "Inori", "M", "夜の踊り子"], ["Intro", "Inori", "M", "Yoru No Odoriko"], extra: 9).last!)
        XCTAssertNil(pairs(["Intro", "Inori", "M", "夜の踊り子"], ["Intro", "Inori", "M", "僕と花"]).last!)
    }

    // MARK: Same recording

    /// 單曲和專輯在 Music 裡是同一份錄音，本地檔案只寫著另一種語言的歌名
    func testASingleSharesTheFileOfItsAlbumVersion() {
        let track = makeTrack(title: "Alter Ego", artist: "DUSTCELL", album: "ROUND TRIP", number: 2, seconds: 222)
        let album = makeEntry(0, title: "オルターエゴ", artist: "DUSTCELL", album: "ROUND TRIP", number: 2, seconds: 222)
        let single = makeEntry(1, title: "オルターエゴ", artist: "DUSTCELL", album: "オルターエゴ - Single", number: 1, seconds: 222.4)
        let live = makeEntry(2, title: "オルターエゴ (Live)", artist: "DUSTCELL", album: "Live", number: 1, seconds: 222.4)
        let resolution = resolve([track], [album, single, live], links: [(track, album)])
        XCTAssertEqual(resolution.matches[single.trackID]?.track, track)
        XCTAssertNil(resolution.matches[live.trackID])
        XCTAssertEqual(resolution.apple[track.path], album, "以同一張專輯的那一首代表這個檔案")
    }

    // MARK: Album coherence

    func testEqualCopiesComeFromTheFolderWithTheWholeAlbum() {
        let titles = ["One", "Two", "Three"]
        let whole = titles.enumerated().map { makeTrack(title: $1, number: $0 + 1, seconds: 200 + Double($0), path: "/m/z whole/\($0 + 1).flac") }
        let part = [makeTrack(title: "Two", number: 2, seconds: 201, path: "/m/a part/2.flac")]
        let entries = titles.enumerated().map { makeEntry($0, title: $1, number: $0 + 1, seconds: 200 + Double($0)) }
        let matches = resolve(part + whole, entries).matches
        XCTAssertEqual(entries.compactMap { matches[$0.trackID]?.track.path }, whole.map(\.path))
    }

    func testABetterCopyIsNotGivenUpForTheFolder() {
        let whole = [makeTrack(title: "One", number: 1, path: "/m/z/1.flac"), makeTrack(title: "Two", number: 2, path: "/m/z/2.flac")]
        let better = makeTrack(title: "Two", number: 2, rate: 96_000, bits: 24, path: "/m/a/2.flac")
        let entries = [makeEntry(0, title: "One", number: 1), makeEntry(1, title: "Two", number: 2)]
        XCTAssertEqual(resolve(whole + [better], entries).matches[entries[1].trackID]?.track, better)
    }

    // MARK: Suggestions

    /// 只有一部分在 Apple Music 的專輯，其他歌不能因為歌手與專輯相同就變成候選
    func testOtherSongsOfAPartlyOwnedAlbumAreNotCandidates() {
        let track = makeTrack(title: "Feelings", artist: "Lauv", album: "~how i'm feeling~", number: 6, seconds: 189)
        let entry = makeEntry(title: "Modern Loneliness", artist: "Lauv", album: "~how i'm feeling~", number: 21, seconds: 246)
        XCTAssertTrue(MatchSuggester(entries: [entry]).suggestions(for: track).isEmpty)
    }

    func testRomanizedTitlesAreSuggested() {
        let track = makeTrack(title: "Kakurenbo", artist: "Yuuri", album: "Ichi", number: 2, seconds: 277)
        let entry = makeEntry(title: "かくれんぼ", artist: "優里", album: "壱", number: 2, seconds: 283)
        XCTAssertEqual(MatchSuggester(entries: [entry]).suggestions(for: track).first?.reasons.first, .sameTitle)
    }

    func testTheSameSongOnAnotherAlbumIsADuplicate() {
        let kept = makeTrack(title: "Song", album: "Album", number: 1, path: "/m/kept.flac")
        let copy = makeTrack(title: "Song", album: "Best Of", number: 7, path: "/m/copy.flac")
        let entry = makeEntry(title: "Song", album: "Album", number: 1)
        let resolution = resolve([kept, copy], [entry])
        let suggester = MatchSuggester(entries: [entry])
        let scores = [copy.path: suggester.bestScore(for: copy)!]
        XCTAssertEqual(MatchResolver.duplicates(in: [copy], scores: scores, suggester: suggester, matches: resolution.matches), [copy.path: kept])
    }
}
