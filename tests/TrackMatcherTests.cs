namespace LosslessCompanion.Tests;

public class TrackMatcherTests
{
    static TrackMatcherTests() => Make.Ready();
    [Fact] public void ExactMatchNeedsTitleArtistAlbumAndDuration()
    {
        var track = Make.Track(title: "夜に駆ける", artist: "YOASOBI", album: "THE BOOK", seconds: 261);
        var matcher = new TrackMatcher([track]);

        var match = matcher.Match(Make.Entry(title: "夜に駆ける", artist: "YOASOBI", album: "THE BOOK", seconds: 261.5));

        Check.Equal(track, match?.Track);
        Check.Equal(MatchConfidence.Exact, match?.Confidence);
    }

    [Fact] public void TrackNumberInsideTitleIsIgnored()
    {
        var track = Make.Track(title: "01. 不知反省", artist: "老王乐队", album: "吾日三省吾身 [台湾版]", seconds: 106);
        var matcher = new TrackMatcher([track]);

        Assert.NotNull(matcher.Match(Make.Entry(title: "不知反省", artist: "老王樂隊", album: "吾日三省吾身", seconds: 106)));
    }

    [Fact] public void TraditionalAndSimplifiedTitlesAreEquivalent()
    {
        var track = Make.Track(title: "後來", artist: "劉若英", album: "我等你", seconds: 300);
        var matcher = new TrackMatcher([track]);

        Assert.NotNull(matcher.Match(Make.Entry(title: "后来", artist: "刘若英", album: "我等你", seconds: 300)));
    }

    [Fact] public void LiveVersionIsNotMatchedToStudioRecording()
    {
        var matcher = new TrackMatcher([Make.Track(title: "Song", seconds: 200)]);

        Assert.Null(matcher.Match(Make.Entry(title: "Song (Live)", seconds: 200)));
        Assert.Null(matcher.Match(Make.Entry(title: "Song - Live at Budokan", seconds: 200)));
    }

    [Fact] public void RemasterAndRemixAreSeparateVersions()
    {
        var matcher = new TrackMatcher([Make.Track(title: "Song", seconds: 200)]);

        Assert.Null(matcher.Match(Make.Entry(title: "Song (2011 Remaster)", seconds: 200)));
        Assert.Null(matcher.Match(Make.Entry(title: "Song (Club Remix)", seconds: 200)));
    }

    [Fact] public void AlternateMixIsSeparateVersion()
    {
        var matcher = new TrackMatcher([Make.Track(title: "Song", seconds: 200)]);

        Assert.Null(matcher.Match(Make.Entry(title: "Song (Eight Mix) [feat. Guest]", seconds: 200)));
    }

    [Fact] public void TrackFromLiveAlbumIsNotTheStudioRecording()
    {
        var matcher = new TrackMatcher([Make.Track(title: "Song", album: "2024 World Tour", seconds: 200)]);

        Assert.Null(matcher.Match(Make.Entry(title: "Song", album: "Studio Album", seconds: 200)));
    }

    [Fact] public void InstrumentalIsNotTheVocalVersion()
    {
        var matcher = new TrackMatcher([Make.Track(title: "Song", seconds: 200)]);

        Assert.Null(matcher.Match(Make.Entry(title: "Song (Instrumental)", seconds: 200)));
        Assert.Null(matcher.Match(Make.Entry(title: "Song (伴奏)", seconds: 200)));
    }

    [Fact] public void SameVersionTagsMatch()
    {
        var track = Make.Track(title: "Song (Live)", seconds: 200);
        var matcher = new TrackMatcher([track]);

        Check.Equal(track, matcher.Match(Make.Entry(title: "Song [Live]", seconds: 200))?.Track);
    }

    [Fact] public void FeaturedArtistInTitleDoesNotBlockMatch()
    {
        var track = Make.Track(title: "Song", artist: "Main", seconds: 200);
        var matcher = new TrackMatcher([track]);

        Check.Equal(track, matcher.Match(Make.Entry(title: "Song (feat. Guest)", artist: "Main", seconds: 200))?.Track);
    }

    [Fact] public void CoverByAnotherArtistIsRejected()
    {
        var matcher = new TrackMatcher([Make.Track(title: "Song", artist: "Original", album: "One", seconds: 200)]);

        Assert.Null(matcher.Match(Make.Entry(title: "Song", artist: "Cover Band", album: "Two", seconds: 200)));
    }

    [Fact] public void DurationOutsideToleranceIsRejected()
    {
        var matcher = new TrackMatcher([Make.Track(title: "Song", seconds: 200)]);

        Assert.Null(matcher.Match(Make.Entry(title: "Song", number: 2, seconds: 205)));
        Assert.NotNull(matcher.Match(Make.Entry(title: "Song", seconds: 205)));   // the same place on the same album allows for a longer fade
        Assert.Null(matcher.Match(Make.Entry(title: "Song", seconds: 209)));
        Assert.NotNull(matcher.Match(Make.Entry(title: "Song", seconds: 202)));
    }

    [Fact] public void ArtistWrittenDifferentlyMatchesThroughAlbumSlot()
    {
        var track = Make.Track(title: "Song", artist: "ヨルシカ", album: "Album Name", number: 3, seconds: 200);
        var matcher = new TrackMatcher([track]);

        var match = matcher.Match(Make.Entry(title: "Song", artist: "Yorushika", album: "Album Name", number: 3, seconds: 200.5));

        Check.Equal(MatchConfidence.Strong, match?.Confidence);
    }

    [Fact] public void TranslatedArtistMatchesThroughAlbumAndDuration()
    {
        var track = Make.Track(title: "Francesca da Rimini, Op. 32", artist: "Antonio Pappano", album: "Tchaikovsky: Overtures", number: 4, seconds: 1400);
        var matcher = new TrackMatcher([track]);

        Assert.NotNull(matcher.Match(Make.Entry(title: "Francesca da Rimini, Op. 32", artist: "安東尼奧・帕帕諾",
                                                album: "Tchaikovsky: Overtures & Fantasies", number: 2, seconds: 1400.3)));
    }

    [Fact] public void DifferentArtistInSameAlbumNeedsCloseDuration()
    {
        var matcher = new TrackMatcher([Make.Track(title: "Song", artist: "ヨルシカ", album: "Album Name", seconds: 200)]);

        Assert.Null(matcher.Match(Make.Entry(title: "Song", artist: "Yorushika", album: "Album Name", seconds: 202)));
    }

    [Fact] public void SameReleaseAllowsLargerDurationDifference()
    {
        var track = Make.Track(title: "Song", artist: "Main", album: "Album Name", seconds: 200);
        var matcher = new TrackMatcher([track]);

        Check.Equal(MatchConfidence.Exact, matcher.Match(Make.Entry(title: "Song", artist: "Main", album: "Album Name", seconds: 203.5))?.Confidence);
        Assert.Null(matcher.Match(Make.Entry(title: "Song", artist: "Main", album: "Other Record", seconds: 203.5)));
    }

    [Fact] public void ArtistListsOverlap()
    {
        var track = Make.Track(title: "Song", artist: "Alpha, Beta", seconds: 200);
        var matcher = new TrackMatcher([track]);

        Check.Equal(track, matcher.Match(Make.Entry(title: "Song", artist: "Beta & Gamma", seconds: 200))?.Track);
    }

    [Fact] public void PrefersSameAlbumOverHigherResolutionElsewhere()
    {
        var compilation = Make.Track(title: "Song", album: "Best Of", seconds: 200, rate: 96_000, bits: 24);
        var original = Make.Track(title: "Song", album: "Album", seconds: 200);
        var matcher = new TrackMatcher([compilation, original]);

        Check.Equal(original, matcher.Match(Make.Entry(title: "Song", album: "Album", seconds: 200))?.Track);
    }

    [Fact] public void PrefersHigherResolutionAmongEqualCandidates()
    {
        var cd = Make.Track(title: "Song", seconds: 200);
        var hiRes = Make.Track(title: "Song", seconds: 200, rate: 96_000, bits: 24, path: "/hi/song.flac");
        var matcher = new TrackMatcher([cd, hiRes]);

        Check.Equal(hiRes, matcher.Match(Make.Entry(title: "Song", seconds: 200))?.Track);
    }

    [Fact] public void SingleAndEPSuffixesAreIgnored()
    {
        Check.Equal(TrackMatcher.AlbumKey("Thing"), TrackMatcher.AlbumKey("Thing - Single"));
        Check.Equal(TrackMatcher.AlbumKey("Thing"), TrackMatcher.AlbumKey("Thing - EP"));
        Check.Equal(TrackMatcher.AlbumKey("Thing"), TrackMatcher.AlbumKey("Thing (Deluxe Edition)"));
    }

    [Fact] public void VersionedLanguageTitlesStayDistinct()
    {
        var fingerprint = TitleFingerprint.Of("Song (Japanese Ver.)");

        Check.Equal("song", fingerprint.Core);
        Assert.False(fingerprint.Versions.IsEmpty);
    }

    [Fact] public void SymbolOnlyTitlesStillHaveKey()
    {
        Assert.False(TitleFingerprint.Of("(  )").Core.Length == 0 && TitleFingerprint.Of("1").Core.Length == 0);
    }
}

