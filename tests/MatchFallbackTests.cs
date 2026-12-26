namespace LosslessCompanion.Tests;

public class MatchFallbackTests
{
    static MatchFallbackTests() => Make.Ready();

    [Fact] public void BonusEditionIsNotALiveAlbum()
    {
        var matches = Make.Resolve([Make.Track2("Snap Out Of It", "Arctic Monkeys", "AM", 192)],
                              [Make.Entry2("Snap Out of It", "Arctic Monkeys", "AM (Live EP Bonus Edition)", 192)]);
        Check.Equal(1, matches.Count);
        Assert.True(TrackMatcher.IsLiveAlbum("Live at the Royal Albert Hall"));
    }

    [Fact] public void LiveTitlesIgnoreTheAlbumName()
    {
        var matches = Make.Resolve([Make.Track2("艷紅 (Live)", "deca joins", "3 Songs", 368)],
                              [Make.Entry2("艷紅 (Live)", "deca joins", "3 Songs (Live) - Single", 368)]);
        Check.Equal(1, matches.Count);
    }

    [Fact] public void NestedBracketsAreRemovedWhole()
    {
        var annotated = TitleFingerprint.Of("在這座城市遺失了你 (戲劇《他們創業的那些鳥事》插曲)");
        Check.Equal(TitleFingerprint.Of("在這座城市遺失了你").Core, annotated.Core);
        Check.Equal(TagSet.Of(["live"]), TitleFingerprint.Of("Song (feat. A) [Live]").Versions);
    }

    [Fact] public void VerAndVersionAreTheSameVersion()
    {
        Check.Equal(TitleFingerprint.Of("Fly High  (Orchestra Version)").Versions, TitleFingerprint.Of("Fly High (Orchestra Ver.)").Versions);
        Check.NotEqual(TitleFingerprint.Of("Fly High (Piano Ver.)").Versions, TitleFingerprint.Of("Fly High (Orchestra Ver.)").Versions);
    }

    [Fact] public void DashedFileNamesAreRepaired()
    {
        Check.Equal("Til We Die (Feat Vian Izak)", TitleFingerprint.RepairedFileName("Til-We-Die--Feat--Vian-Izak-"));
        Check.Equal(TitleFingerprint.Of("Will I Find My Home (I the Ai Remix)").Core, TitleFingerprint.Of("Will-I-Find-My-Home--Remix-").Core);
        Check.Equal("Spider-Man", TitleFingerprint.RepairedFileName("Spider-Man"));
        Check.Equal("Re: Re-", TitleFingerprint.RepairedFileName("Re: Re-"));
    }

    [Fact] public void CompatibilityCharactersAreFolded()
    {
        Check.Equal(TitleFingerprint.Of("山").Core, TitleFingerprint.Of("⼭").Core);
        Assert.False(TitleFingerprint.Of("⼭").Core.Length == 0);
    }


    private readonly (string, double)[] localAOI = [("Blue Marble", 192.0), ("BLUE", 172.0), ("In the End", 192.0), ("MUSIC", 178.0)];
    private readonly (string, double)[] appleAOI = [("ブルーマーブル", 192.0), ("青", 172.0), ("畢竟", 191.0), ("音楽", 178.0)];

    [Fact] public void AnAlbumWithTranslatedTitlesMatchesByTrackOrderAndLength()
    {
        var tracks = localAOI.Select((x, i) => Make.Track2(x.Item1, "DUSTCELL", "AOI", x.Item2, number: i + 1)).ToList();
        var entries = appleAOI.Select((x, i) => Make.Entry2(x.Item1, "DUSTCELL", "碧い海", x.Item2, number: i + 1)).ToList();
        var matches = Make.Resolve(tracks, entries);
        Check.Equal("Blue Marble", matches["ブルーマーブル|DUSTCELL|碧い海"]);
        Check.Equal("In the End", matches["畢竟|DUSTCELL|碧い海"]);
        Check.Equal(4, matches.Count);
    }

    [Fact] public void AlbumsOfAnotherArtistOrWithDifferentLengthsDoNotAlign()
    {
        var tracks = localAOI.Select((x, i) => Make.Track2(x.Item1, "DUSTCELL", "AOI", x.Item2, number: i + 1)).ToList();
        var otherArtist = appleAOI.Select((x, i) => Make.Entry2(x.Item1, "Someone Else", "碧い海", x.Item2, number: i + 1)).ToList();
        Assert.True(Make.Resolve(tracks, otherArtist).Count == 0);

        var shifted = appleAOI.Select((x, i) => Make.Entry2(x.Item1, "DUSTCELL", "碧い海", x.Item2 + (i % 2) * 6, number: i + 1)).ToList();
        Assert.True(Make.Resolve(tracks, shifted).Count == 0);

        var twoTracks = tracks.Take(2).ToList();
        Assert.True(Make.Resolve(twoTracks, appleAOI.Take(2).Select((x, i) => Make.Entry2(x.Item1, "DUSTCELL", "碧い海", x.Item2, number: i + 1)).ToList()).Count == 0);
    }


    [Fact] public void TranslatedArtistMatchesByTitleAndLength()
    {
        var matches = Make.Resolve([Make.Track2("My Way", "André Rieu", "Voilà! The Music of Andre Rieu", 312)],
                              [Make.Entry2("My Way", "安德烈・瑞歐 & 約翰 · 史特勞斯管弦樂團", "New York Memories", 311)]);
        Check.Equal(1, matches.Count);
    }

    [Fact] public void CoversByOtherArtistsAreNotMatched()
    {
        // 兩邊都是拉丁字母的名字卻對不上，代表是不同的人
        Assert.True(Make.Resolve([Make.Track2("Yesterday", "Frank Sinatra", "Album", 204)],
                              [Make.Entry2("Yesterday", "The Beatles", "Help!", 204)]).Count == 0);
        // Music 裡有兩位不同演出者的同名歌，長度又接近，無法判斷是哪一首
        Assert.True(Make.Resolve([Make.Track2("My Way", "André Rieu", "Voilà", 312)],
                              [Make.Entry2("My Way", "安德烈・瑞歐", "New York Memories", 311),
                               Make.Entry2("My Way", "法蘭克・辛納屈", "My Way", 314)]).Count == 0);
        // 本地有兩個長度相同的檔案時也不猜
        Assert.True(Make.Resolve([Make.Track2("My Way", "André Rieu", "Voilà", 312), Make.Track2("My Way", "André Rieu", "Live", 312, folder: "Live copy")],
                              [Make.Entry2("My Way", "安德烈・瑞歐", "New York Memories", 311)]).Count == 0);
        // 太短的歌名不夠獨特
        Assert.True(Make.Resolve([Make.Track2("Go", "André Rieu", "Voilà", 200)], [Make.Entry2("Go", "安德烈・瑞歐", "X", 200)]).Count == 0);
    }


    [Fact] public void SongsWithoutALengthNeedTitleArtistAndAlbum()
    {
        // Music 沒有回報長度的歌（草東沒有派對《醜奴兒》）
        List<LibraryTrack> tracks = [Make.Track2("大風吹", "草東沒有派對", "醜奴兒 [Explicit]", 236)];
        Check.Equal(1, Make.Resolve(tracks, [Make.Entry2("大風吹", "草東沒有派對", "醜奴兒", 0)]).Count);
        Assert.True(Make.Resolve(tracks, [Make.Entry2("大風吹", "草東沒有派對", "別張專輯", 0)]).Count == 0);
        Assert.True(Make.Resolve(tracks, [Make.Entry2("大風吹", "別人", "醜奴兒", 0)]).Count == 0);
    }

    [Fact] public void ReversedNameOrderIsTheSameArtist()
    {
        Assert.True(TrackMatcher.Overlaps(TrackMatcher.ArtistSet("TakaseToya"), TrackMatcher.ArtistSet("Toya Takase")));
        Assert.False(TrackMatcher.Overlaps(TrackMatcher.ArtistSet("Toya Takase"), TrackMatcher.ArtistSet("Toya Tanaka")));
        Check.Equal(1, Make.Resolve([Make.Track2("FAKER", "TakaseToya", "The 1st of the 13th month", 173)],
                               [Make.Entry2("FAKER", "Toya Takase", "13月1日 - EP", 173)]).Count);
    }

    [Fact] public void RomanizedJapaneseTitlesMatchTheOriginal()
    {
        Check.Equal(1, Make.Resolve([Make.Track2("Natsutourou", "HACHI", "Natsutourou", 253)], [Make.Entry2("夏灯篭", "HACHI", "夏灯篭 - Single", 253)]).Count);
        Check.Equal(1, Make.Resolve([Make.Track2("再会 (produced by Ayase)", "LiSA, Uru", "再会", 242)],
                               [Make.Entry2("Saikai (produced by Ayase)", "LiSA & Uru", "Saikai - Single", 242)]).Count);
        Check.Equal(1, Make.Resolve([Make.Track2("神様になった日", "Reol", "Σ", 245)], [Make.Entry2("Kamisama Ni Nattahi", "REOL", "Sigma", 245)]).Count);
        // 翻譯不是拼音，歌名本身對不上
        Check.NotEqual(TitleFingerprint.Of("Honey Bee").Romanized?.Key, TitleFingerprint.Of("蜜蜂").Romanized?.Key);
        // 兩個英文歌名不會因為長音的寫法被當成同一首
        Assert.True(Make.Resolve([Make.Track2("Soul", "Someone", "A", 200)], [Make.Entry2("Sol", "Someone", "B", 200)]).Count == 0);
    }

    [Fact] public void FeatureWithoutBracketsIsNotPartOfTheTitle()
    {
        Check.Equal(TitleFingerprint.Of("Suzume (feat. Toaka)").Core, TitleFingerprint.Of("Suzume feat. Toaka").Core);
        Check.Equal("nighthawk", TitleFingerprint.Of("Nighthawk feat. Tanaka").Core);
    }

    [Fact] public void UsageNotesAreNotVersions()
    {
        Assert.True(TitleFingerprint.Of("與海無關 (《比悲傷更悲傷的故事》影集版插曲)").Versions.IsEmpty);
        Assert.False(TitleFingerprint.Of("與海無關 (鋼琴版)").Versions.IsEmpty);
    }

    [Fact] public void ASinglesVersionCanBeNamedOnTheAlbum()
    {
        var matches = Make.Resolve([Make.Track2("Dusk Till Dawn  (Radio Edit)", "Zayn, Sia", "Dusk Till Dawn  (Radio Edit)", 239)],
                              [Make.Entry2("Dusk Till Dawn (feat. Sia)", "ZAYN", "Dusk Till Dawn (Radio Edit) [feat. Sia] - Single", 239)]);
        Check.Equal(1, matches.Count);
        // 專輯版不能配到 Radio Edit
        Assert.True(Make.Resolve([Make.Track2("Dusk Till Dawn (Radio Edit)", "Zayn", "Dusk Till Dawn (Radio Edit)", 239)],
                              [Make.Entry2("Dusk Till Dawn", "ZAYN", "Icarus Falls", 239)]).Count == 0);
    }

    [Fact] public void MovementsMatchWorksWithTheSameArtistAndAlbum()
    {
        var local = Make.Track2("4. Allegro ma non troppo", "Budapest Festival Orchestra", "Dvorak: Symphonies Nos. 8 & 9", 627, number: 8);
        var apple = Make.Entry2("Symphony No. 8 in G Major, Op. 88: IV. Allegro ma non troppo", "Budapest Festival Orchestra & Iván Fischer",
                          "Dvořák: Symphonies Nos. 8 & 9", 627, number: 8);
        Check.Equal(1, Make.Resolve([local], [apple]).Count);
        Check.Equal("largoalfactotum", TitleFingerprint.Of("Il barbiere di Siviglia, Act 1: \"Largo al factotum\"").Movement);
        // 同一張專輯的另一個 Allegro，曲序不同、長度也差了一秒多
        var other = Make.Entry2("Symphony No. 9 in E Minor, Op. 95: IV. Allegro ma non troppo", "Budapest Festival Orchestra", "Dvořák: Symphonies Nos. 8 & 9", 628.2, number: 4);
        Assert.True(Make.Resolve([local], [other]).Count == 0);
    }

    [Fact] public void MovementsOfATranslatedArtistNeedMoreThanOneCoincidence()
    {
        // 約夏・貝爾的《四季》不能配到帕爾曼的檔案：專輯同名、曲序與長度剛好一樣，但只有這一個樂章
        var perlman = Make.Track2("Le quattro stagioni, \"Autumn\": III. Allegro (La caccia)", "Itzhak Perlman", "Vivaldi: The Four Seasons", 200, number: 9);
        var bell = Make.Entry2("Le quattro stagione, Op. 8, Concerto No. 3 \"L'autunno\": III. Allegro", "約夏・貝爾", "Vivaldi: The Four Seasons", 200, number: 9);
        Assert.True(Make.Resolve([perlman], [bell]).Count == 0);

        // 兩個以上的樂章都對上，才是同一張專輯
        List<LibraryTrack> tracks = [Make.Track2("1. Allegro con brio", "Budapest Festival Orchestra", "Dvorak: Symphonies", 610, number: 5),
                      Make.Track2("3. Allegretto grazioso", "Budapest Festival Orchestra", "Dvorak: Symphonies", 342, number: 7)];
        List<MusicEntry> entries = [Make.Entry2("Symphony No. 8, Op. 88: I. Allegro con brio", "布達佩斯節慶管弦樂團", "Dvořák: Symphonies", 609, number: 5),
                       Make.Entry2("Symphony No. 8, Op. 88: III. Allegretto grazioso", "布達佩斯節慶管弦樂團", "Dvořák: Symphonies", 341.6, number: 7)];
        Check.Equal(2, Make.Resolve(tracks, entries).Count);
    }

    [Fact] public void ArtistAliasesAreLearnedFromMatchedSongs()
    {
        // 同專輯的兩首歌告訴我們 魚韻 就是 サカナクション，第三首只有歌名與長度（差兩秒）也能配
        List<LibraryTrack> tracks = [Make.Track2("Aoi", "サカナクション", "sakanaction", 240), Make.Track2("Music", "サカナクション", "sakanaction", 300),
                      Make.Track2("新宝島", "サカナクション", "834.194", 305)];
        List<MusicEntry> entries = [Make.Entry2("Aoi", "魚韻", "Sakanaction", 240), Make.Entry2("Music", "魚韻", "Sakanaction", 300),
                       Make.Entry2("新宝島", "魚韻", "新宝島 - Single", 307)];
        Check.Equal(3, Make.Resolve(tracks, entries).Count);
        // 只有一首佐證時不算
        Check.Equal(1, Make.Resolve(tracks.Skip(1).ToList(), entries.Skip(1).ToList()).Count);
    }

    [Fact] public void AnotherSongOfSimilarLengthOnTheSameAlbumIsNotMatched()
    {
        // 米津玄師 STRAY SHEEP：本地有「馬と鹿」、Music 有「感電」，長度只差 0.6 秒
        Assert.True(Make.Resolve([Make.Track2("馬と鹿", "米津玄師", "STRAY SHEEP", 264.6, number: 6)],
                              [Make.Entry2("感電", "米津玄師", "STRAY SHEEP", 264, number: 3)]).Count == 0);
        // 曲序相同就是同一首（歌名是翻譯）
        Check.Equal(1, Make.Resolve([Make.Track2("Spirits of the Sea", "米津玄師", "STRAY SHEEP", 234, number: 14)],
                               [Make.Entry2("海の幽霊", "米津玄師", "STRAY SHEEP", 234, number: 14)]).Count);
        // 沒有曲序時，歌名只差一個字、長度一模一樣也可以
        Check.Equal(1, Make.Resolve([Make.Track2("小綿針", "石巖", "南吹先生", 113)], [Make.Entry2("小棉針", "石岩", "南吹先生", 113, number: 8)]).Count);
    }

    [Fact] public void TranslatedSinglesNeedTheExactSameLength()
    {
        Check.Equal(1, Make.Resolve([Make.Track2("Midnight Parade", "9Lana", "Midnight Parade", 193.01)],
                               [Make.Entry2("ヨフケノパレエド", "9Lana", "ヨフケノパレエド - Single", 193)]).Count);
        // Jon-Yakitory 的兩首不同單曲，長度差 0.87 秒
        Assert.True(Make.Resolve([Make.Track2("アンチシステム's", "Jon-Yakitory", "アンチシステム's - Single", 215.13)],
                              [Make.Entry2("Noisy Sweet Home (feat. Eye)", "Jon-Yakitory", "Noisy Sweet Home - Single", 216)]).Count == 0);
        // 兩邊都是英文歌名卻不同，就是不同的歌
        Assert.True(Make.Resolve([Make.Track2("First Song", "Band", "First Song", 200)], [Make.Entry2("Second Song", "Band", "Second Song - Single", 200)]).Count == 0);
    }

    [Fact] public void SimilarSpellings()
    {
        Assert.True(MatchFallback.IsSimilar("fraction", "fractions"));
        Assert.True(MatchFallback.IsSimilar("嗜愛動物", "嗜愛動物loveholic"));
        Assert.True(MatchFallback.IsSimilar("小棉針", "小綿針"));
        Assert.False(MatchFallback.IsSimilar("感電", "馬と鹿"));
        Assert.False(MatchFallback.IsSimilar("firstsong", "secondsong"));
    }
}
