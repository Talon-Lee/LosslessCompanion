namespace LosslessCompanion.Tests;

/// <summary>Versions, notes in brackets, album alignment and shared recordings; the same cases as on the Mac.</summary>
public class MatchRulesTests
{
    public MatchRulesTests() => Make.Ready();

    private static LibraryTrack T(string title, string artist = "Artist", string album = "Album", int number = 1, double seconds = 200, double rate = 44_100, int bits = 16, string? path = null) =>
        Make.Track(title, artist, album, number, seconds, rate, bits, path);
    private static MusicEntry E(string title, string artist = "Artist", string album = "Album", int number = 1, double seconds = 200) => Make.Entry(title, artist, album, number, seconds, $"{title}|{album}|{number}");
    private static MatchResolution Resolve(LibraryTrack[] tracks, MusicEntry[] entries, params (LibraryTrack, MusicEntry)[] links) =>
        MatchResolver.Resolve(tracks, entries, new MatchDecisions().Link(links));
    private static string? File(MatchResolution r, MusicEntry e) => r.Matches.GetValueOrDefault(e.TrackId)?.Track.Path;

    [Fact] public void ReRecordedVersionsAreNotTheStudioRecording()
    {
        var matcher = new TrackMatcher([T("Song")]);
        foreach (var title in new[] { "Song (Apple Music Home Session)", "Song (Reloaded)", "Song (Orchestral)", "Song - From THE FIRST TAKE", "Song (Extended)", "Song (A Cappella)", "Song (Unplugged)", "Song (Re-recorded)" })
            Assert.Null(matcher.Match(E(title, album: "Another", seconds: 200.6)));
        Assert.Equal(TitleFingerprint.Of("Peter Pan -Orchestral Arrangement Version-").Versions, TitleFingerprint.Of("ピーターパン -オーケストラアレンジver.-").Versions);
    }

    [Fact] public void AnotherNoteInBracketsNeedsTheExactSameLength()
    {
        var matcher = new TrackMatcher([T("極楽浄土 [PROGRESS]", "GARNiDELiA", "極楽浄土 [PROGRESS]", seconds: 217)]);
        Assert.Null(matcher.Match(E("極楽浄土", "GARNiDELiA", "Violet Cry", seconds: 218)));
        Assert.NotNull(matcher.Match(E("極楽浄土", "GARNiDELiA", "Violet Cry", seconds: 217)));
        var source = new TrackMatcher([T("My Heart Will Go On", "Celine Dion", "Hits", seconds: 280)]);
        Assert.NotNull(source.Match(E("My Heart Will Go On (From \"Titanic\")", "Celine Dion", "Titanic", seconds: 281)));
    }

    [Fact] public void TheExactWritingBeatsAHigherResolution()
    {
        LibraryTrack plain = T("Song"), reprise = T("Song (Reprise)", number: 9, rate: 96_000, bits: 24);
        var matcher = new TrackMatcher([reprise, plain]);
        Assert.Equal(plain, matcher.Match(E("Song"))!.Track);
        Assert.Equal(reprise, matcher.Match(E("Song (Reprise)", number: 9))!.Track);
    }

    [Fact] public void ShortNamesInsideAnotherNameAreNotTheSameArtist()
    {
        static bool Same(string a, string b) => TrackMatcher.Overlaps(TrackMatcher.ArtistSet(a), TrackMatcher.ArtistSet(b));
        Assert.False(Same("DA", "Nightcordat25"));
        Assert.False(Same("Sia", "Anastasia"));
        Assert.True(Same("G.E.M.", "G.E.M. 鄧紫棋"));
        Assert.True(Same("Sia", "Sia & David Guetta"));
    }

    [Fact] public void GuestsDecideBetweenVersionsOfTheSameLength()
    {
        var solo = T("Let me battle", "9Lana", "Let me battle", 1, 180.5, path: "/m/1.flac");
        var muto = T("Let me battle", "9Lana, Muto", "Let me battle", 3, 181.2, path: "/m/3.flac");
        MusicEntry[] entries = [E("Let me battle", "9Lana", "Let me battle", 1, 182.5), E("Let me battle (feat. つぐ & みょみょ)", "9Lana", "Let me battle", 2, 182.5),
            E("Let me battle (feat. むト)", "9Lana", "Let me battle", 3, 182.5), E("Let me battle (feat. 缶缶)", "9Lana", "Let me battle", 4, 182.5)];
        var r = Resolve([solo, muto], entries);
        Assert.Equal(["/m/1.flac", null, "/m/3.flac", null], entries.Select(e => File(r, e)));
        Assert.Equal(2, Resolve([T("Song")], [E("Song"), E("Song", number: 14)]).Matches.Count);
    }

    /// <summary>English titles with (LP Version) on disk, Chinese ones in Apple Music, lengths several seconds apart.</summary>
    private static (LibraryTrack[] Tracks, MusicEntry[] Entries) Bathroom()
    {
        string[] local = ["Bathroom", "Happiness", "Dream", "Road", "Blue"], apple = ["浴室", "快樂", "夢", "路", "藍色"];
        double[] lengths = [255, 211, 246, 245, 212], gaps = [4, 2, -1, 2, -5];
        return ([.. local.Select((n, i) => T(n + " (LP Version)", "deca joins", "Bathroom (LP Version)", i + 1, lengths[i]))],
            [.. apple.Select((n, i) => E(n, "deca joins", "浴室", i + 1, lengths[i] + gaps[i]))]);
    }

    [Fact] public void TwoLinksCompleteTheRestOfTheAlbum()
    {
        var (tracks, entries) = Bathroom();
        Assert.Empty(Resolve(tracks, entries).Matches);
        Assert.Single(Resolve(tracks, entries, (tracks[0], entries[0])).Matches);
        Assert.Equal(2, Resolve(tracks, entries, (tracks[0], entries[0]), (tracks[4], entries[3])).Matches.Count);
        var r = Resolve(tracks, entries, (tracks[0], entries[0]), (tracks[4], entries[4]));
        Assert.Equal(tracks.Select(t => t.Path), entries.Select(e => File(r, e)));
        Assert.Equal(MatchConfidence.Strong, r.Matches[entries[1].TrackId].Confidence);
        var marked = new MatchDecisions().Link([(tracks[0], entries[0]), (tracks[4], entries[4])]).MarkLocalOnly([tracks[2].Path]);
        Assert.False(MatchResolver.Resolve(tracks, entries, marked).Matches.ContainsKey(entries[2].TrackId));
    }

    [Fact] public void AutomaticAlignmentNeedsEnoughEvidence()
    {
        static (string?[] Found, string?[] Files) Pairs(string[] local, string[] apple, double extra = 3.5)
        {
            var tracks = local.Select((n, i) => T(n, "サカナクション", "sakanaction", i + 1, 200 + i * 9)).ToArray();
            var entries = apple.Select((n, i) => E(n, "サカナクション", "Sakanaction", i + 1, 200 + i * 9 + (i == apple.Length - 1 ? extra : 0))).ToArray();
            var r = Resolve(tracks, entries);
            return (entries.Select(e => File(r, e)).ToArray(), tracks.Select(t => (string?)t.Path).ToArray());
        }
        var all = Pairs(["Intro", "Inori", "M", "夜の踊り子"], ["Intro", "Inori", "M", "Yoru No Odoriko"]);
        Assert.Equal(all.Files, all.Found);
        Assert.Null(Pairs(["Intro", "Inori", "夜の踊り子"], ["Intro", "Inori", "Yoru No Odoriko"]).Found[^1]);
        Assert.Null(Pairs(["Intro", "Inori", "M", "夜の踊り子"], ["Intro", "Inori", "M", "Yoru No Odoriko"], 9).Found[^1]);
        Assert.Null(Pairs(["Intro", "Inori", "M", "夜の踊り子"], ["Intro", "Inori", "M", "僕と花"]).Found[^1]);
    }

    [Fact] public void ASingleSharesTheFileOfItsAlbumVersion()
    {
        var track = T("Alter Ego", "DUSTCELL", "ROUND TRIP", 2, 222);
        MusicEntry album = E("オルターエゴ", "DUSTCELL", "ROUND TRIP", 2, 222), single = E("オルターエゴ", "DUSTCELL", "オルターエゴ - Single", 1, 222.4), live = E("オルターエゴ (Live)", "DUSTCELL", "Live", 1, 222.4);
        var r = Resolve([track], [album, single, live], (track, album));
        Assert.Equal(track.Path, File(r, single));
        Assert.Null(File(r, live));
        Assert.Equal(album, r.Apple[track.Path]);
    }

    [Fact] public void EqualCopiesComeFromTheFolderWithTheWholeAlbum()
    {
        string[] titles = ["One", "Two", "Three"];
        var whole = titles.Select((n, i) => T(n, number: i + 1, seconds: 200 + i, path: $"/m/z whole/{i + 1}.flac")).ToArray();
        var part = T("Two", number: 2, seconds: 201, path: "/m/a part/2.flac");
        var entries = titles.Select((n, i) => E(n, number: i + 1, seconds: 200 + i)).ToArray();
        var r = Resolve([part, .. whole], entries);
        Assert.Equal(whole.Select(t => t.Path), entries.Select(e => File(r, e)));
        var better = T("Two", number: 2, seconds: 201, rate: 96_000, bits: 24, path: "/m/a/2.flac");
        Assert.Equal(better.Path, File(Resolve([.. whole, better], entries), entries[1]));
    }

    [Fact] public void TheSamePositionOnTheSameAlbumAllowsMore()
    {
        var matcher = new TrackMatcher([T("Song", number: 3)]);
        Assert.NotNull(matcher.Match(E("Song", number: 3, seconds: 206)));
        Assert.Null(matcher.Match(E("Song", number: 3, seconds: 210)));
        Assert.Null(matcher.Match(E("Song", album: "Another", number: 3, seconds: 206)));
    }

    [Fact] public void SuggestionsLeaveOutOtherSongsAndFindRomanizedTitlesAndCopies()
    {
        var other = E("Modern Loneliness", "Lauv", "~how i'm feeling~", 21, 246);
        Assert.Empty(new MatchSuggester([other]).Suggestions(T("Feelings", "Lauv", "~how i'm feeling~", 6, 189)));
        var roman = new MatchSuggester([E("かくれんぼ", "優里", "壱", 2, 283)]).Suggestions(T("Kakurenbo", "Yuuri", "Ichi", 2, 277));
        Assert.Equal(MatchReasonKind.SameTitle, roman[0].Evaluation.Reasons[0].Kind);
        LibraryTrack kept = T("Song", path: "/m/kept.flac"), copy = T("Song", album: "Best Of", number: 7, path: "/m/copy.flac");
        var entry = E("Song");
        var suggester = new MatchSuggester([entry]);
        var found = MatchResolver.Duplicates([copy], new Dictionary<string, int> { [copy.Path] = suggester.BestScore(copy)!.Value }, suggester, Resolve([kept, copy], [entry]).Matches);
        Assert.Equal(kept, found[copy.Path]);
    }
}
