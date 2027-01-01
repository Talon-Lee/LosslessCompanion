namespace LosslessCompanion.Tests;

/// <summary>Apple Music has only part of an album: the page lists all of it, files without a song marked.</summary>
public class AlbumCompletionTests
{
    public AlbumCompletionTests() => Make.Ready();

    private static MusicEntry E(string title, int number, double seconds, string album = "Album") => Make.Entry(title, album: album, number: number, seconds: seconds);
    private static LibraryTrack[] Album(string[] titles, string album = "Album", string folder = "/m/album") =>
        [.. titles.Select((t, i) => Make.Track(t, album: album, number: i + 1, seconds: 200 + i * 10, path: $"{folder}/{i + 1}.flac"))];

    /// <summary>The steps of the app: match, group, complete.</summary>
    private static Dictionary<string, List<AlbumSong>> Completed(IEnumerable<LibraryTrack> files, MusicEntry[] entries, AlbumMerges? merges = null)
    {
        var tracks = files.ToList();
        var r = MatchResolver.Resolve(tracks, entries, new());
        return AlbumCompletion.Songs(MusicRecents.AllAlbums(entries), Browser.Albums(tracks, new Dictionary<string, double>(), r.Apple, merges ?? new()), r.Matches, r.Apple, a => merges?.Merges.ContainsKey(a.Id) == true);
    }

    private static string[] Rows(List<AlbumSong> songs) => [.. songs.Select(s => s.Apple?.Title ?? "* " + s.Local!.Title)];

    [Fact] public void MissingSongsAreListedInAlbumOrder()
    {
        var one = Completed(Album(["One", "Two", "Three", "Four"]), [E("Two", 2, 210), E("Four", 4, 230)]);
        Assert.Equal(["* One", "Two", "* Three", "Four"], Rows(one.Values.Single()));
        Assert.Empty(Completed(Album(["One", "Two"]), [E("One", 1, 200), E("Two", 2, 210)]));
        Assert.Equal(["One", "* Two", "Bonus"], Rows(Completed(Album(["One", "Two"]), [E("One", 1, 200), E("Bonus", 9, 300)]).Values.Single()));
    }

    [Fact] public void CompilationsAndSinglesDoNotPullInOtherAlbums()
    {
        Assert.Empty(Completed(Album(["One", "Two", "Three"]), [E("One", 7, 200, "Greatest Hits")]));
        MusicEntry[] single = [E("Song", 1, 200, "Song - Single")];
        Assert.Empty(Completed(Album(["Song", "Two", "Three", "Four", "Five"], "Song"), single));
        Assert.Equal(["Song", "* Song (Instrumental)"], Rows(Completed(Album(["Song", "Song (Instrumental)"], "Song"), single).Values.Single()));
        LibraryTrack[] loose = [Make.Track("One", album: "One", seconds: 200, path: "/m/singles/1.flac"), Make.Track("Two", album: "Two", seconds: 210, path: "/m/singles/2.flac")];
        MusicEntry[] entries = [E("One", 1, 200, "One - Single")];
        Assert.Empty(Completed(loose, entries));
        var ids = Browser.Albums(loose, new Dictionary<string, double>(), new Dictionary<string, MusicEntry>(), new()).Select(a => a.Id).ToList();
        Assert.Equal(2, Completed(loose, entries, new AlbumMerges().Merge(ids[0], [ids[1]], null, MergedContents.Of(loose))).Values.Single().Count);
    }

    [Fact] public void ExtrasGoToOneEditionAndSplitFoldersAreJoined()
    {
        var editions = Completed(Album(["One", "Two", "Three", "Four"]), [E("One", 1, 200), E("Two", 2, 210), E("One", 1, 200, "Album (Deluxe Edition)")]);
        Assert.Equal(["One", "Two", "* Three", "* Four"], Rows(editions.Values.Single()));
        var split = Album(["One", "Two"], folder: "/m/Album (2023)").Append(Make.Track("Three", number: 3, seconds: 220, path: "/m/Album (2024)/3.flac"));
        Assert.Equal(["One", "* Two", "* Three"], Rows(Completed(split, [E("One", 1, 200)]).Values.Single()));
    }

    [Fact] public void CopiesAreListedOnceAndSongsOfOtherAlbumsStayStreamable()
    {
        var copy = Make.Track("One", seconds: 201, path: "/m/Album (2024)/1.flac");
        var better = Make.Track("Two", number: 2, seconds: 210, rate: 96_000, bits: 24, path: "/m/Album (2024)/2.flac");
        var songs = Completed(Album(["One", "Two"]).Append(copy).Append(better), [E("One", 1, 200)]).Values.Single();
        Assert.Equal(["One", "* Two"], Rows(songs));
        Assert.Equal(better, songs[^1].Local);
        var single = E("Two", 1, 210, "Two - Single");
        var other = Completed(Album(["One", "Two", "Three"]), [E("One", 1, 200), single]).Values.Single(s => s.Count == 3);
        Assert.Equal(["One", "Two", "* Three"], Rows(other));
        Assert.Equal(single, other[1].Apple);
    }

    [Fact] public void LocalSongsJoinTheQueue()
    {
        var track = Make.Track("Two", number: 2, path: "/m/2.flac");
        AlbumSong[] songs = [new(E("One", 1, 200), null), new(null, track)];
        var (items, index) = QueueBuilder.Items(songs, songs[1], RoutePreference.PreferLocal, null, "AA", _ => null);
        Assert.Equal([PlaybackRoute.AppleMusic, PlaybackRoute.Local], items.Select(i => i.Route));
        Assert.Equal(1, index);
        Assert.Equal(["One"], QueueBuilder.Items(songs, null, RoutePreference.AppleMusicOnly, null, "AA", _ => null).Items.Select(i => i.Title));
    }
}
