namespace LosslessCompanion.Tests;

public class MatchReviewTests
{
    private static MatchSuggestion? Top(LibraryTrack t, params MusicEntry[] entries) => new MatchSuggester(entries).Suggestions(t).FirstOrDefault();

    [Fact] public void TranslatedTitleIsFoundThroughAlbumAndLength()
    {
        var top = Top(Make.Track("Trenchikotomafia", "Creepy Nuts", "Creep Show", 9, 180), Make.Entry("トレンチコートマフィア", "Creepy Nuts", "Creep Show", 9, 181))!;
        Assert.Equal([MatchReasonKind.SameArtist, MatchReasonKind.SameAlbum, MatchReasonKind.SameTrackNumber, MatchReasonKind.SameLength], top.Evaluation.Reasons.Select(r => r.Kind));
        Assert.Null(Top(Make.Track("Intro", seconds: 60), Make.Entry("Finale", number: 12, seconds: 300)));
    }

    [Fact] public void OnlyAnExactAgreementIsCertain()
    {
        var track = Make.Track("Song", "Band", "Record");
        Assert.True(Top(track, Make.Entry("Song", "Band", "Record", seconds: 201))!.IsCertain);
        Assert.False(Top(track, Make.Entry("Song", "Band", "Greatest Hits", seconds: 201))!.IsCertain);
        Assert.False(Top(Make.Track("Song (Live)", "Band", "Record", 3), Make.Entry("Song", "Band", "Record", 3))!.IsLikely);
        Assert.False(Top(Make.Track("ECHO (ReAdmission Remix)", "Crusher-P", "Remixes"), Make.Entry("ECHO (feat. Gumi) [dj-Jo Remix]", "Crusher-P", "Remixes"))!.IsCertain);
        Assert.True(Top(Make.Track("Genius", "LSD", "LSD"), Make.Entry("Genius (feat. Sia, Diplo & Labrinth)", "LSD", "LSD"))!.IsCertain);
    }

    [Fact] public void SearchHasNoThreshold()
    {
        var s = new MatchSuggester([Make.Entry("周杰倫的歌", "周杰倫", "Jay", seconds: 300)]);
        var t = Make.Track("Local Name", "A", "B", seconds: 100);
        Assert.Empty(s.Suggestions(t));
        Assert.Single(s.Search("周杰倫", t));
        Assert.Empty(s.Search("不存在", t));
    }

    [Fact] public void ASongLinksToOneFileAndDecisionsReplaceEachOther()
    {
        LibraryTrack a = Make.Track("A", path: "/a.flac"), b = Make.Track("A", path: "/b.flac");
        var e = Make.Entry("A");
        var d = new MatchDecisions().Link([(a, e)]).Link([(b, e)]);
        Assert.Equal(["/b.flac"], d.Links.Keys);
        d = d.MarkLocalOnly(["/b.flac"]);
        Assert.Empty(d.Links);
        d = d.Link([(b, e)]);
        Assert.Empty(d.LocalOnly);
        Assert.Empty(d.Undo(["/b.flac"]).Links);
    }

    [Fact] public void ManualLinksWinAndFollowTheSongToOtherIds()
    {
        LibraryTrack automatic = Make.Track("Song", path: "/auto.flac"), preferred = Make.Track("Other Name", path: "/manual.flac");
        MusicEntry library = Make.Entry("Song", id: "AAAA"), curated = Make.Entry("Song", id: "BBBB");
        var d = new MatchDecisions().Link([(preferred, library)]);
        var r = MatchResolver.Resolve([automatic, preferred], [library, curated], d);
        Assert.Equal(("/manual.flac", MatchConfidence.Manual), (r.Matches["AAAA"].Track.Path, r.Matches["AAAA"].Confidence));
        Assert.Equal("/manual.flac", r.Matches["BBBB"].Track.Path);
        Assert.False(r.Apple.ContainsKey("/auto.flac"));

        var gone = MatchResolver.Resolve([automatic], [library], d);
        Assert.Equal(("/auto.flac", MatchConfidence.Exact), (gone.Matches["AAAA"].Track.Path, gone.Matches["AAAA"].Confidence));
    }

    [Fact] public void SecondCopiesAreDuplicates()
    {
        LibraryTrack kept = Make.Track("Song", "Band", "Record", path: "/hires/song.flac"), copy = Make.Track("Song", "Band", "Record", path: "/cd/song.flac"), live = Make.Track("Song (Live)", "Band", "Record", path: "/live/song.flac");
        var e = Make.Entry("Song", "Band", "Record");
        var s = new MatchSuggester([e]);
        Dictionary<string, LibraryTrack> Of(LibraryTrack t, LibraryTrack? match) => MatchResolver.Duplicates([t], new Dictionary<string, int> { [t.Path] = s.BestScore(t) ?? 0 }, s,
            match == null ? new Dictionary<string, LocalMatch>() : new Dictionary<string, LocalMatch> { [e.TrackId] = new LocalMatch(match, MatchConfidence.Exact) });
        Assert.Equal(kept, Of(copy, kept)[copy.Path]);
        Assert.Empty(Of(copy, null));
        Assert.Empty(Of(kept, kept));
        Assert.Empty(Of(live, kept));
    }
}
