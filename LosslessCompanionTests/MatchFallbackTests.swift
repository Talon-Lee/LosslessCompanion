//
//  MatchFallbackTests.swift
//  LosslessCompanionTests
//
//  例子都取自使用者實際手動校閱過的歌：自動比對應該自己找到，也不能因此配錯。
//

import XCTest
@testable import LosslessCompanion

final class MatchFallbackTests: XCTestCase {
    private func track(_ title: String, _ artist: String, _ album: String, _ seconds: Double, number: Int = 0,
                       folder: String? = nil) -> LibraryTrack {
        let path = "/Music/\(folder ?? album)/\(number) \(title).flac"
        return LibraryTrack(path: path, title: title, artist: artist, album: album, trackNumber: number, discNumber: 0,
                            sampleRate: 44100, bitsPerSample: 16, frameCount: Int64(seconds * 44100),
                            titleKey: "", artistKey: "", searchKey: "")
    }

    private func entry(_ title: String, _ artist: String, _ album: String, _ seconds: Double, number: Int = 0,
                       id: String? = nil) -> MusicPlaylistEntry {
        MusicPlaylistEntry(position: 0, trackID: id ?? "\(title)|\(artist)|\(album)", title: title, artist: artist, albumArtist: "",
                           album: album, duration: seconds, trackNumber: number, discNumber: 1, year: 0, cloudStatus: "")
    }

    private func resolve(_ tracks: [LibraryTrack], _ entries: [MusicPlaylistEntry]) -> [String: String] {
        MatchResolver.resolve(tracks: tracks, entries: entries, decisions: MatchDecisions()).matches.mapValues(\.track.title)
    }

    // MARK: Titles

    func testBonusEditionIsNotALiveAlbum() {
        let matches = resolve([track("Snap Out Of It", "Arctic Monkeys", "AM", 192)],
                              [entry("Snap Out of It", "Arctic Monkeys", "AM (Live EP Bonus Edition)", 192)])
        XCTAssertEqual(matches.count, 1)
        XCTAssertTrue(TrackMatcher.isLiveAlbum("Live at the Royal Albert Hall"))
    }

    func testLiveTitlesIgnoreTheAlbumName() {
        let matches = resolve([track("艷紅 (Live)", "deca joins", "3 Songs", 368)],
                              [entry("艷紅 (Live)", "deca joins", "3 Songs (Live) - Single", 368)])
        XCTAssertEqual(matches.count, 1)
    }

    func testNestedBracketsAreRemovedWhole() {
        let annotated = TitleFingerprint(title: "在這座城市遺失了你 (戲劇《他們創業的那些鳥事》插曲)")
        XCTAssertEqual(annotated.core, TitleFingerprint(title: "在這座城市遺失了你").core)
        XCTAssertEqual(TitleFingerprint(title: "Song (feat. A) [Live]").versions, ["live"])
    }

    func testVerAndVersionAreTheSameVersion() {
        XCTAssertEqual(TitleFingerprint(title: "Fly High (Orchestra Ver.)").versions,
                       TitleFingerprint(title: "Fly High  (Orchestra Version)").versions)
        XCTAssertNotEqual(TitleFingerprint(title: "Fly High (Orchestra Ver.)").versions,
                          TitleFingerprint(title: "Fly High (Piano Ver.)").versions)
    }

    func testDashedFileNamesAreRepaired() {
        XCTAssertEqual(TitleFingerprint.repairedFileName("Til-We-Die--Feat--Vian-Izak-"), "Til We Die (Feat Vian Izak)")
        XCTAssertEqual(TitleFingerprint(title: "Will-I-Find-My-Home--Remix-").core, TitleFingerprint(title: "Will I Find My Home (I the Ai Remix)").core)
        XCTAssertEqual(TitleFingerprint.repairedFileName("Spider-Man"), "Spider-Man", "只有一個連字號的是真的歌名")
        XCTAssertEqual(TitleFingerprint.repairedFileName("Re: Re-"), "Re: Re-")
    }

    func testCompatibilityCharactersAreFolded() {
        XCTAssertEqual(TitleFingerprint(title: "⼭").core, TitleFingerprint(title: "山").core)
        XCTAssertFalse(TitleFingerprint(title: "⼭").core.isEmpty)
    }

    // MARK: Whole albums

    private let localAOI = [("Blue Marble", 192.0), ("BLUE", 172.0), ("In the End", 192.0), ("MUSIC", 178.0)]
    private let appleAOI = [("ブルーマーブル", 192.0), ("青", 172.0), ("畢竟", 191.0), ("音楽", 178.0)]

    func testAnAlbumWithTranslatedTitlesMatchesByTrackOrderAndLength() {
        let tracks = localAOI.enumerated().map { track($1.0, "DUSTCELL", "AOI", $1.1, number: $0 + 1) }
        let entries = appleAOI.enumerated().map { entry($1.0, "DUSTCELL", "碧い海", $1.1, number: $0 + 1) }
        let matches = resolve(tracks, entries)
        XCTAssertEqual(matches["ブルーマーブル|DUSTCELL|碧い海"], "Blue Marble")
        XCTAssertEqual(matches["畢竟|DUSTCELL|碧い海"], "In the End")
        XCTAssertEqual(matches.count, 4)
    }

    func testAlbumsOfAnotherArtistOrWithDifferentLengthsDoNotAlign() {
        let tracks = localAOI.enumerated().map { track($1.0, "DUSTCELL", "AOI", $1.1, number: $0 + 1) }
        let otherArtist = appleAOI.enumerated().map { entry($1.0, "Someone Else", "碧い海", $1.1, number: $0 + 1) }
        XCTAssertTrue(resolve(tracks, otherArtist).isEmpty)

        let shifted = appleAOI.enumerated().map { entry($1.0, "DUSTCELL", "碧い海", $1.1 + Double($0 % 2) * 6, number: $0 + 1) }
        XCTAssertTrue(resolve(tracks, shifted).isEmpty, "一半的歌長度差太多，不是同一張")

        let twoTracks = Array(tracks.prefix(2))
        XCTAssertTrue(resolve(twoTracks, Array(appleAOI.enumerated().map { entry($1.0, "DUSTCELL", "碧い海", $1.1, number: $0 + 1) }.prefix(2))).isEmpty,
                      "兩首歌太少，可能只是巧合")
    }

    // MARK: Same title and length

    func testTranslatedArtistMatchesByTitleAndLength() {
        let matches = resolve([track("My Way", "André Rieu", "Voilà! The Music of Andre Rieu", 312)],
                              [entry("My Way", "安德烈・瑞歐 & 約翰 · 史特勞斯管弦樂團", "New York Memories", 311)])
        XCTAssertEqual(matches.count, 1)
    }

    func testCoversByOtherArtistsAreNotMatched() {
        // 兩邊都是拉丁字母的名字卻對不上，代表是不同的人
        XCTAssertTrue(resolve([track("Yesterday", "Frank Sinatra", "Album", 204)],
                              [entry("Yesterday", "The Beatles", "Help!", 204)]).isEmpty)
        // Music 裡有兩位不同演出者的同名歌，長度又接近，無法判斷是哪一首
        XCTAssertTrue(resolve([track("My Way", "André Rieu", "Voilà", 312)],
                              [entry("My Way", "安德烈・瑞歐", "New York Memories", 311),
                               entry("My Way", "法蘭克・辛納屈", "My Way", 314)]).isEmpty)
        // 本地有兩個長度相同的檔案時也不猜
        XCTAssertTrue(resolve([track("My Way", "André Rieu", "Voilà", 312), track("My Way", "André Rieu", "Live", 312, folder: "Live copy")],
                              [entry("My Way", "安德烈・瑞歐", "New York Memories", 311)]).isEmpty)
        // 太短的歌名不夠獨特
        XCTAssertTrue(resolve([track("Go", "André Rieu", "Voilà", 200)], [entry("Go", "安德烈・瑞歐", "X", 200)]).isEmpty)
    }

    // MARK: Second round (2026-11-10)

    func testSongsWithoutALengthNeedTitleArtistAndAlbum() {
        // Music 沒有回報長度的歌（草東沒有派對《醜奴兒》）
        let tracks = [track("大風吹", "草東沒有派對", "醜奴兒 [Explicit]", 236)]
        XCTAssertEqual(resolve(tracks, [entry("大風吹", "草東沒有派對", "醜奴兒", 0)]).count, 1)
        XCTAssertTrue(resolve(tracks, [entry("大風吹", "草東沒有派對", "別張專輯", 0)]).isEmpty)
        XCTAssertTrue(resolve(tracks, [entry("大風吹", "別人", "醜奴兒", 0)]).isEmpty)
    }

    func testReversedNameOrderIsTheSameArtist() {
        XCTAssertTrue(TrackMatcher.overlaps(TrackMatcher.artistSet("TakaseToya"), TrackMatcher.artistSet("Toya Takase")))
        XCTAssertFalse(TrackMatcher.overlaps(TrackMatcher.artistSet("Toya Takase"), TrackMatcher.artistSet("Toya Tanaka")))
        XCTAssertEqual(resolve([track("FAKER", "TakaseToya", "The 1st of the 13th month", 173)],
                               [entry("FAKER", "Toya Takase", "13月1日 - EP", 173)]).count, 1)
    }

    func testRomanizedJapaneseTitlesMatchTheOriginal() {
        XCTAssertEqual(resolve([track("Natsutourou", "HACHI", "Natsutourou", 253)], [entry("夏灯篭", "HACHI", "夏灯篭 - Single", 253)]).count, 1)
        XCTAssertEqual(resolve([track("再会 (produced by Ayase)", "LiSA, Uru", "再会", 242)],
                               [entry("Saikai (produced by Ayase)", "LiSA & Uru", "Saikai - Single", 242)]).count, 1)
        XCTAssertEqual(resolve([track("神様になった日", "Reol", "Σ", 245)], [entry("Kamisama Ni Nattahi", "REOL", "Sigma", 245)]).count, 1)
        // 翻譯不是拼音，歌名本身對不上
        XCTAssertNotEqual(TitleFingerprint(title: "蜜蜂").romanized?.key, TitleFingerprint(title: "Honey Bee").romanized?.key)
        // 兩個英文歌名不會因為長音的寫法被當成同一首
        XCTAssertTrue(resolve([track("Soul", "Someone", "A", 200)], [entry("Sol", "Someone", "B", 200)]).isEmpty)
    }

    func testFeatureWithoutBracketsIsNotPartOfTheTitle() {
        XCTAssertEqual(TitleFingerprint(title: "Suzume feat. Toaka").core, TitleFingerprint(title: "Suzume (feat. Toaka)").core)
        XCTAssertEqual(TitleFingerprint(title: "Nighthawk feat. Tanaka").core, "nighthawk")
    }

    func testUsageNotesAreNotVersions() {
        XCTAssertEqual(TitleFingerprint(title: "與海無關 (《比悲傷更悲傷的故事》影集版插曲)").versions, [])
        XCTAssertFalse(TitleFingerprint(title: "與海無關 (鋼琴版)").versions.isEmpty)
    }

    func testASinglesVersionCanBeNamedOnTheAlbum() {
        let matches = resolve([track("Dusk Till Dawn  (Radio Edit)", "Zayn, Sia", "Dusk Till Dawn  (Radio Edit)", 239)],
                              [entry("Dusk Till Dawn (feat. Sia)", "ZAYN", "Dusk Till Dawn (Radio Edit) [feat. Sia] - Single", 239)])
        XCTAssertEqual(matches.count, 1)
        // 專輯版不能配到 Radio Edit
        XCTAssertTrue(resolve([track("Dusk Till Dawn (Radio Edit)", "Zayn", "Dusk Till Dawn (Radio Edit)", 239)],
                              [entry("Dusk Till Dawn", "ZAYN", "Icarus Falls", 239)]).isEmpty)
    }

    func testMovementsMatchWorksWithTheSameArtistAndAlbum() {
        let local = track("4. Allegro ma non troppo", "Budapest Festival Orchestra", "Dvorak: Symphonies Nos. 8 & 9", 627, number: 8)
        let apple = entry("Symphony No. 8 in G Major, Op. 88: IV. Allegro ma non troppo", "Budapest Festival Orchestra & Iván Fischer",
                          "Dvořák: Symphonies Nos. 8 & 9", 627, number: 8)
        XCTAssertEqual(resolve([local], [apple]).count, 1)
        XCTAssertEqual(TitleFingerprint(title: "Il barbiere di Siviglia, Act 1: \"Largo al factotum\"").movement, "largoalfactotum")
        // 同一張專輯的另一個 Allegro，曲序不同、長度也差了一秒多
        let other = entry("Symphony No. 9 in E Minor, Op. 95: IV. Allegro ma non troppo", "Budapest Festival Orchestra", "Dvořák: Symphonies Nos. 8 & 9", 628.2, number: 4)
        XCTAssertTrue(resolve([local], [other]).isEmpty)
    }

    func testMovementsOfATranslatedArtistNeedMoreThanOneCoincidence() {
        // 約夏・貝爾的《四季》不能配到帕爾曼的檔案：專輯同名、曲序與長度剛好一樣，但只有這一個樂章
        let perlman = track("Le quattro stagioni, \"Autumn\": III. Allegro (La caccia)", "Itzhak Perlman", "Vivaldi: The Four Seasons", 200, number: 9)
        let bell = entry("Le quattro stagione, Op. 8, Concerto No. 3 \"L'autunno\": III. Allegro", "約夏・貝爾", "Vivaldi: The Four Seasons", 200, number: 9)
        XCTAssertTrue(resolve([perlman], [bell]).isEmpty)

        // 兩個以上的樂章都對上，才是同一張專輯
        let tracks = [track("1. Allegro con brio", "Budapest Festival Orchestra", "Dvorak: Symphonies", 610, number: 5),
                      track("3. Allegretto grazioso", "Budapest Festival Orchestra", "Dvorak: Symphonies", 342, number: 7)]
        let entries = [entry("Symphony No. 8, Op. 88: I. Allegro con brio", "布達佩斯節慶管弦樂團", "Dvořák: Symphonies", 609, number: 5),
                       entry("Symphony No. 8, Op. 88: III. Allegretto grazioso", "布達佩斯節慶管弦樂團", "Dvořák: Symphonies", 341.6, number: 7)]
        XCTAssertEqual(resolve(tracks, entries).count, 2)
    }

    func testArtistAliasesAreLearnedFromMatchedSongs() {
        // 同專輯的兩首歌告訴我們 魚韻 就是 サカナクション，第三首只有歌名與長度（差兩秒）也能配
        let tracks = [track("Aoi", "サカナクション", "sakanaction", 240), track("Music", "サカナクション", "sakanaction", 300),
                      track("新宝島", "サカナクション", "834.194", 305)]
        let entries = [entry("Aoi", "魚韻", "Sakanaction", 240), entry("Music", "魚韻", "Sakanaction", 300),
                       entry("新宝島", "魚韻", "新宝島 - Single", 307)]
        XCTAssertEqual(resolve(tracks, entries).count, 3)
        // 只有一首佐證時不算
        XCTAssertEqual(resolve(Array(tracks.dropFirst()), Array(entries.dropFirst())).count, 1)
    }

    func testAnotherSongOfSimilarLengthOnTheSameAlbumIsNotMatched() {
        // 米津玄師 STRAY SHEEP：本地有「馬と鹿」、Music 有「感電」，長度只差 0.6 秒
        XCTAssertTrue(resolve([track("馬と鹿", "米津玄師", "STRAY SHEEP", 264.6, number: 6)],
                              [entry("感電", "米津玄師", "STRAY SHEEP", 264, number: 3)]).isEmpty)
        // 曲序相同就是同一首（歌名是翻譯）
        XCTAssertEqual(resolve([track("Spirits of the Sea", "米津玄師", "STRAY SHEEP", 234, number: 14)],
                               [entry("海の幽霊", "米津玄師", "STRAY SHEEP", 234, number: 14)]).count, 1)
        // 沒有曲序時，歌名只差一個字、長度一模一樣也可以
        XCTAssertEqual(resolve([track("小綿針", "石巖", "南吹先生", 113)], [entry("小棉針", "石岩", "南吹先生", 113, number: 8)]).count, 1)
    }

    func testTranslatedSinglesNeedTheExactSameLength() {
        XCTAssertEqual(resolve([track("Midnight Parade", "9Lana", "Midnight Parade", 193.01)],
                               [entry("ヨフケノパレエド", "9Lana", "ヨフケノパレエド - Single", 193)]).count, 1)
        // Jon-Yakitory 的兩首不同單曲，長度差 0.87 秒
        XCTAssertTrue(resolve([track("アンチシステム's", "Jon-Yakitory", "アンチシステム's - Single", 215.13)],
                              [entry("Noisy Sweet Home (feat. Eye)", "Jon-Yakitory", "Noisy Sweet Home - Single", 216)]).isEmpty)
        // 兩邊都是英文歌名卻不同，就是不同的歌
        XCTAssertTrue(resolve([track("First Song", "Band", "First Song", 200)], [entry("Second Song", "Band", "Second Song - Single", 200)]).isEmpty)
    }

    func testSimilarSpellings() {
        XCTAssertTrue(MatchFallback.isSimilar("fraction", "fractions"))
        XCTAssertTrue(MatchFallback.isSimilar("嗜愛動物", "嗜愛動物loveholic"))
        XCTAssertTrue(MatchFallback.isSimilar("小棉針", "小綿針"))
        XCTAssertFalse(MatchFallback.isSimilar("感電", "馬と鹿"))
        XCTAssertFalse(MatchFallback.isSimilar("firstsong", "secondsong"))
    }
}
