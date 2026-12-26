namespace LosslessCompanion.Tests;

public class MatchSinglesAndVersionsTests
{
    static MatchSinglesAndVersionsTests() => Make.Ready();

    [Fact] public void LettersInsideAWordAreNotAVersion()
    {
        foreach (var title in new[] { "Michi Teyu Ku (Overflowing)", "Heartbeat (To Your New Lover)", "Song (Forever)", "Song (River)",
                      "Carl Orff: Carmina Burana - I. Primo Vere: Omnia sol temperat" }) {
            Assert.True(TitleFingerprint.Of(title).Versions.IsEmpty);
        }
        // 真正的版本標記照舊
        Assert.False(TitleFingerprint.Of("Fly High (Orchestra Ver.)").Versions.IsEmpty);
        Assert.False(TitleFingerprint.Of("Fly High (Piano Version)").Versions.IsEmpty);
        Assert.False(TitleFingerprint.Of("Fly High (Ver.2)").Versions.IsEmpty);
        Assert.False(TitleFingerprint.Of("Fly High (Original ver)").Versions.IsEmpty);
    }

    [Fact] public void CoversAndSlowedVersionsStayDifferentSongs()
    {
        // 以前靠「ver」三個字母碰巧擋下來，現在要自己認得
        Assert.False(TitleFingerprint.Of("Song (Cover)").Versions.IsEmpty);
        Assert.False(TitleFingerprint.Of("Song (Slowed + Reverb)").Versions.IsEmpty);
        Check.NotEqual(TitleFingerprint.Of("Song").Versions, TitleFingerprint.Of("Song (Cover)").Versions);
        Assert.True(Make.Resolve([Make.Track2("Song", "Artist", "Album", 200)], [Make.Entry2("Song (Cover)", "Artist", "Album", 200)]).Count == 0);
        Assert.True(Make.Resolve([Make.Track2("Song", "Artist", "Album", 200)], [Make.Entry2("Song (Slowed + Reverb)", "Artist", "Album", 200)]).Count == 0);
        Assert.True(Make.Resolve([Make.Track2("Song (Sped Up)", "Artist", "Album", 160)], [Make.Entry2("Song", "Artist", "Album", 160)]).Count == 0);
        // 兩邊都標了同一種就是同一個版本
        Check.Equal(1, Make.Resolve([Make.Track2("Song (Cover)", "Artist", "Album", 200)], [Make.Entry2("Song (Cover)", "Artist", "Album", 200)]).Count);
    }

    [Fact] public void AParenthesisWithLettersInsideAWordMatchesAcrossLanguages()
    {
        // 藤井風：本地是原文，Music 是羅馬拼音加英文副標
        Check.Equal(1, Make.Resolve([Make.Track2("満ちてゆく", "藤井 風", "満ちてゆく", 310)],
                               [Make.Entry2("Michi Teyu Ku (Overflowing)", "藤井風", "Michi Teyu Ku (Overflowing) - Single", 310)]).Count);
        // 同樣的括號但長度不同，仍然不配
        Assert.True(Make.Resolve([Make.Track2("満ちてゆく", "藤井 風", "満ちてゆく", 310)],
                              [Make.Entry2("Michi Teyu Ku (Overflowing)", "藤井風", "Michi Teyu Ku (Overflowing) - Single", 316)]).Count == 0);
    }


    [Fact] public void LiveTagIsRedundantInsideTheSameLiveAlbum()
    {
        var live = "My 21st Century Symphony. (Live at the Royal Albert Hall)";
        Check.Equal(1, Make.Resolve([Make.Track2("Oscar Winning Tears.", "RAYE; The Heritage Orchestra", live, 200.95, number: 2)],
                               [Make.Entry2("Oscar Winning Tears. (Live at the Royal Albert Hall)", "RAYE & The Heritage Orchestra", live, 200, number: 2)]).Count);
        // 其他版本標記不一樣時不算
        Assert.True(Make.Resolve([Make.Track2("Oscar Winning Tears.", "RAYE", live, 200, number: 2)],
                              [Make.Entry2("Oscar Winning Tears. (Live Acoustic)", "RAYE", live, 200, number: 2)]).Count == 0);
        // 錄音室專輯的檔案配不上現場版
        Assert.True(Make.Resolve([Make.Track2("Oscar Winning Tears.", "RAYE", "My 21st Century Symphony.", 200, number: 2)],
                              [Make.Entry2("Oscar Winning Tears. (Live at the Royal Albert Hall)", "RAYE", live, 200, number: 2)]).Count == 0);
        // 兩邊都是現場專輯，但不是同一張，不能因為少了 Live 就配
        Assert.True(Make.Resolve([Make.Track2("Oscar Winning Tears.", "RAYE", "Another Night (Live)", 200, number: 2)],
                              [Make.Entry2("Oscar Winning Tears. (Live)", "RAYE", live, 200, number: 2)]).Count == 0);
    }


    [Fact] public void AnInstrumentalOfTheSameLengthDoesNotBlockTheSingle()
    {
        // suisoh：原曲與伴奏長度一模一樣，Music 只有原曲
        List<LibraryTrack> tracks = [Make.Track2("LOLLIPOP BULLET", "suisoh", "LOLLIPOP BULLET", 188.08, number: 1),
                      Make.Track2("LOLLIPOP BULLET - instrumental", "suisoh", "LOLLIPOP BULLET", 188.08, number: 2)];
        var matches = Make.Resolve(tracks, [Make.Entry2("ロリポップ・バレット", "suisoh", "ロリポップ・バレット - Single", 188.08)]);
        Check.Equal("LOLLIPOP BULLET", matches.Values.FirstOrDefault());
        // 兩個長度一樣、版本也一樣的檔案分不出來，不配
        List<LibraryTrack> twins = [Make.Track2("LOLLIPOP BULLET", "suisoh", "LOLLIPOP BULLET", 188.08, folder: "a"),
                     Make.Track2("LOLLIPOP BULLET", "suisoh", "LOLLIPOP BULLET", 188.08, folder: "b")];
        Assert.True(Make.Resolve(twins, [Make.Entry2("ロリポップ・バレット", "suisoh", "ロリポップ・バレット - Single", 188.08)]).Count == 0);
        // Music 的是伴奏版，不能配到原曲
        Assert.True(Make.Resolve([tracks[0]], [Make.Entry2("ロリポップ・バレット (Instrumental)", "suisoh", "ロリポップ・バレット - Single", 188.08)]).Count == 0);
    }

    [Fact] public void ASmallFolderMatchesAStoreSingleWithAnotherName()
    {
        // deca joins：本地專輯名稱與歌名無關，資料夾只有這一首與它的伴奏
        List<LibraryTrack> tracks = [Make.Track2("Fog", "deca joins", "When Fog Dissipates", 301.16, number: 1),
                      Make.Track2("Fog (Instrumental)", "deca joins", "When Fog Dissipates", 301.16, number: 2)];
        Check.Equal("Fog", Make.Resolve(tracks, [Make.Entry2("霧", "deca joins", "霧散去的時候 - Single", 301.16)]).Values.FirstOrDefault());
        // Music 的不是單曲：同一個長度的歌在大專輯裡很常見，不配
        Assert.True(Make.Resolve(tracks, [Make.Entry2("霧", "deca joins", "霧散去的時候", 301.16, number: 4)]).Count == 0);
        // 資料夾是一整張專輯，不算單曲
        var album = new List<LibraryTrack>();
        for (var number = 1; number <= 8; number++) {
            var seconds = number == 1 ? 301.16 : 200 + number * 7;
            album.Add(Make.Track2(number == 1 ? "Fog" : $"Song {number}", "deca joins", "When Fog Dissipates", seconds, number: number));
        }
        Assert.True(Make.Resolve(album, [Make.Entry2("霧", "deca joins", "霧散去的時候 - Single", 301.16)]).Count == 0);
        // 長度差一秒就是另一首
        Assert.True(Make.Resolve(tracks, [Make.Entry2("霧", "deca joins", "霧散去的時候 - Single", 302.2)]).Count == 0);
    }

    [Fact] public void ASingleLaterReleasedOnAnAlbumMatchesTheAlbumTrack()
    {
        // 本地是單曲（專輯名稱就是歌名），Music 只有收進專輯的那一首
        var local = Make.Track2("Mountain", "Taiko", "Mountain", 374.01, number: 1);
        Check.Equal("Mountain", Make.Resolve([local], [Make.Entry2("山の歌", "Taiko", "Hyakkei", 374.01, number: 3)]).Values.FirstOrDefault());
        // 同一位歌手在 Music 還有另一首長度只差 0.5 秒的歌，分不出來
        Assert.True(Make.Resolve([local], [Make.Entry2("山の歌", "Taiko", "Hyakkei", 374.01, number: 3),
                                        Make.Entry2("川の歌", "Taiko", "Hyakkei", 374.5, number: 4)]).Count == 0);
        // 年份衝突
        Assert.True(Make.Resolve([Make.Track2("Mountain", "Taiko", "Mountain", 374.01, year: 1997)],
                              [Make.Entry2("山の歌", "Taiko", "Hyakkei", 374.01, number: 3, year: 2010)]).Count == 0);
        // 歌手不同
        Assert.True(Make.Resolve([local], [Make.Entry2("山の歌", "Someone Else", "Hyakkei", 374.01, number: 3)]).Count == 0);
    }
}
