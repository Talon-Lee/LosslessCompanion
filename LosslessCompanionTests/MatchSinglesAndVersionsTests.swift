//
//  MatchSinglesAndVersionsTests.swift
//  LosslessCompanionTests
//
//  版本標記與單曲的比對規則。例子都取自使用者實際的資料，每條規則都附一個不能配的反例。
//

import XCTest
@testable import LosslessCompanion

final class MatchSinglesAndVersionsTests: XCTestCase {
    private func track(_ title: String, _ artist: String, _ album: String, _ seconds: Double, number: Int = 1,
                       folder: String? = nil, year: Int? = nil) -> LibraryTrack {
        let path = "/Music/\(folder ?? album)/\(number) \(title).flac"
        var track = LibraryTrack(path: path, title: title, artist: artist, album: album, trackNumber: number, discNumber: 0,
                                 sampleRate: 44100, bitsPerSample: 16, frameCount: Int64(seconds * 44100),
                                 titleKey: "", artistKey: "", searchKey: "")
        track.year = year
        return track
    }

    private func entry(_ title: String, _ artist: String, _ album: String, _ seconds: Double, number: Int = 1,
                       id: String? = nil, year: Int = 0) -> MusicPlaylistEntry {
        MusicPlaylistEntry(position: 0, trackID: id ?? "\(title)|\(artist)|\(album)", title: title, artist: artist, albumArtist: "",
                           album: album, duration: seconds, trackNumber: number, discNumber: 1, year: year, cloudStatus: "")
    }

    private func resolve(_ tracks: [LibraryTrack], _ entries: [MusicPlaylistEntry]) -> [String: String] {
        MatchResolver.resolve(tracks: tracks, entries: entries, decisions: MatchDecisions()).matches.mapValues(\.track.title)
    }

    // MARK: 「ver」只是括號裡的幾個字母

    func testLettersInsideAWordAreNotAVersion() {
        for title in ["Michi Teyu Ku (Overflowing)", "Heartbeat (To Your New Lover)", "Song (Forever)", "Song (River)",
                      "Carl Orff: Carmina Burana - I. Primo Vere: Omnia sol temperat"] {
            XCTAssertTrue(TitleFingerprint(title: title).versions.isEmpty, title)
        }
        // 真正的版本標記照舊
        XCTAssertFalse(TitleFingerprint(title: "Fly High (Orchestra Ver.)").versions.isEmpty)
        XCTAssertFalse(TitleFingerprint(title: "Fly High (Piano Version)").versions.isEmpty)
        XCTAssertFalse(TitleFingerprint(title: "Fly High (Ver.2)").versions.isEmpty)
        XCTAssertFalse(TitleFingerprint(title: "Fly High (Original ver)").versions.isEmpty)
    }

    func testCoversAndSlowedVersionsStayDifferentSongs() {
        // 以前靠「ver」三個字母碰巧擋下來，現在要自己認得
        XCTAssertFalse(TitleFingerprint(title: "Song (Cover)").versions.isEmpty)
        XCTAssertFalse(TitleFingerprint(title: "Song (Slowed + Reverb)").versions.isEmpty)
        XCTAssertNotEqual(TitleFingerprint(title: "Song (Cover)").versions, TitleFingerprint(title: "Song").versions)
        XCTAssertTrue(resolve([track("Song", "Artist", "Album", 200)], [entry("Song (Cover)", "Artist", "Album", 200)]).isEmpty)
        XCTAssertTrue(resolve([track("Song", "Artist", "Album", 200)], [entry("Song (Slowed + Reverb)", "Artist", "Album", 200)]).isEmpty)
        XCTAssertTrue(resolve([track("Song (Sped Up)", "Artist", "Album", 160)], [entry("Song", "Artist", "Album", 160)]).isEmpty)
        // 兩邊都標了同一種就是同一個版本
        XCTAssertEqual(resolve([track("Song (Cover)", "Artist", "Album", 200)], [entry("Song (Cover)", "Artist", "Album", 200)]).count, 1)
    }

    func testAParenthesisWithLettersInsideAWordMatchesAcrossLanguages() {
        // 藤井風：本地是原文，Music 是羅馬拼音加英文副標
        XCTAssertEqual(resolve([track("満ちてゆく", "藤井 風", "満ちてゆく", 310)],
                               [entry("Michi Teyu Ku (Overflowing)", "藤井風", "Michi Teyu Ku (Overflowing) - Single", 310)]).count, 1)
        // 同樣的括號但長度不同，仍然不配
        XCTAssertTrue(resolve([track("満ちてゆく", "藤井 風", "満ちてゆく", 310)],
                              [entry("Michi Teyu Ku (Overflowing)", "藤井風", "Michi Teyu Ku (Overflowing) - Single", 316)]).isEmpty)
    }

    // MARK: 現場專輯的歌名有沒有標 Live

    func testLiveTagIsRedundantInsideTheSameLiveAlbum() {
        let live = "My 21st Century Symphony. (Live at the Royal Albert Hall)"
        XCTAssertEqual(resolve([track("Oscar Winning Tears.", "RAYE; The Heritage Orchestra", live, 200.95, number: 2)],
                               [entry("Oscar Winning Tears. (Live at the Royal Albert Hall)", "RAYE & The Heritage Orchestra", live, 200, number: 2)]).count, 1)
        // 其他版本標記不一樣時不算
        XCTAssertTrue(resolve([track("Oscar Winning Tears.", "RAYE", live, 200, number: 2)],
                              [entry("Oscar Winning Tears. (Live Acoustic)", "RAYE", live, 200, number: 2)]).isEmpty)
        // 錄音室專輯的檔案配不上現場版
        XCTAssertTrue(resolve([track("Oscar Winning Tears.", "RAYE", "My 21st Century Symphony.", 200, number: 2)],
                              [entry("Oscar Winning Tears. (Live at the Royal Albert Hall)", "RAYE", live, 200, number: 2)]).isEmpty)
        // 兩邊都是現場專輯，但不是同一張，不能因為少了 Live 就配
        XCTAssertTrue(resolve([track("Oscar Winning Tears.", "RAYE", "Another Night (Live)", 200, number: 2)],
                              [entry("Oscar Winning Tears. (Live)", "RAYE", live, 200, number: 2)]).isEmpty)
    }

    // MARK: 翻譯單曲

    func testAnInstrumentalOfTheSameLengthDoesNotBlockTheSingle() {
        // suisoh：原曲與伴奏長度一模一樣，Music 只有原曲
        let tracks = [track("LOLLIPOP BULLET", "suisoh", "LOLLIPOP BULLET", 188.08, number: 1),
                      track("LOLLIPOP BULLET - instrumental", "suisoh", "LOLLIPOP BULLET", 188.08, number: 2)]
        let matches = resolve(tracks, [entry("ロリポップ・バレット", "suisoh", "ロリポップ・バレット - Single", 188.08)])
        XCTAssertEqual(matches.values.first, "LOLLIPOP BULLET")
        // 兩個長度一樣、版本也一樣的檔案分不出來，不配
        let twins = [track("LOLLIPOP BULLET", "suisoh", "LOLLIPOP BULLET", 188.08, folder: "a"),
                     track("LOLLIPOP BULLET", "suisoh", "LOLLIPOP BULLET", 188.08, folder: "b")]
        XCTAssertTrue(resolve(twins, [entry("ロリポップ・バレット", "suisoh", "ロリポップ・バレット - Single", 188.08)]).isEmpty)
        // Music 的是伴奏版，不能配到原曲
        XCTAssertTrue(resolve([tracks[0]], [entry("ロリポップ・バレット (Instrumental)", "suisoh", "ロリポップ・バレット - Single", 188.08)]).isEmpty)
    }

    func testASmallFolderMatchesAStoreSingleWithAnotherName() {
        // deca joins：本地專輯名稱與歌名無關，資料夾只有這一首與它的伴奏
        let tracks = [track("Fog", "deca joins", "When Fog Dissipates", 301.16, number: 1),
                      track("Fog (Instrumental)", "deca joins", "When Fog Dissipates", 301.16, number: 2)]
        XCTAssertEqual(resolve(tracks, [entry("霧", "deca joins", "霧散去的時候 - Single", 301.16)]).values.first, "Fog")
        // Music 的不是單曲：同一個長度的歌在大專輯裡很常見，不配
        XCTAssertTrue(resolve(tracks, [entry("霧", "deca joins", "霧散去的時候", 301.16, number: 4)]).isEmpty)
        // 資料夾是一整張專輯，不算單曲
        var album = [LibraryTrack]()
        for number in 1...8 {
            let seconds: Double = number == 1 ? 301.16 : 200 + Double(number) * 7
            album.append(track(number == 1 ? "Fog" : "Song \(number)", "deca joins", "When Fog Dissipates", seconds, number: number))
        }
        XCTAssertTrue(resolve(album, [entry("霧", "deca joins", "霧散去的時候 - Single", 301.16)]).isEmpty)
        // 長度差一秒就是另一首
        XCTAssertTrue(resolve(tracks, [entry("霧", "deca joins", "霧散去的時候 - Single", 302.2)]).isEmpty)
    }

    func testASingleLaterReleasedOnAnAlbumMatchesTheAlbumTrack() {
        // 本地是單曲（專輯名稱就是歌名），Music 只有收進專輯的那一首
        let local = track("Mountain", "Taiko", "Mountain", 374.01, number: 1)
        XCTAssertEqual(resolve([local], [entry("山の歌", "Taiko", "Hyakkei", 374.01, number: 3)]).values.first, "Mountain")
        // 同一位歌手在 Music 還有另一首長度只差 0.5 秒的歌，分不出來
        XCTAssertTrue(resolve([local], [entry("山の歌", "Taiko", "Hyakkei", 374.01, number: 3),
                                        entry("川の歌", "Taiko", "Hyakkei", 374.5, number: 4)]).isEmpty)
        // 年份衝突
        XCTAssertTrue(resolve([track("Mountain", "Taiko", "Mountain", 374.01, year: 1997)],
                              [entry("山の歌", "Taiko", "Hyakkei", 374.01, number: 3, year: 2010)]).isEmpty)
        // 歌手不同
        XCTAssertTrue(resolve([local], [entry("山の歌", "Someone Else", "Hyakkei", 374.01, number: 3)]).isEmpty)
    }
}
