using System.Text;
using System.Text.Json;

namespace LosslessCompanion.Tests;

public class MacImportTests
{
    private const string MacRoot = "/Users/me/HI-RES", WinRoot = @"D:\Music\HI-RES";

    private static string Win(string relative) => WinRoot + "\\" + relative.Replace('/', '\\');

    [Fact] public void PathsOfTheMacAreFoundHere()
    {
        var map = new PathMap(MacRoot, WinRoot,
        [
            Win("Pop/Café/01 Song.flac"), Win("Pop/What_/02 A - B.flac"), Win("Pop/Vol_/03 x.flac"), Win("Pop/Hits/04 Who.flac"), Win("Moved/Deep/Album/05 y.flac"),
            Win("A/Same/06 z.flac"), Win("B/Same/06 z.flac"), Win("Pop/T 12/07 n.flac"), @"E:\else\08.flac",
        ]);
        string? File(string relative) => map.File($"{MacRoot}/{relative}").Path;
        Assert.Equal(Win("Pop/Café/01 Song.flac"), File("pop/" + "Café".Normalize(NormalizationForm.FormD) + "/01 song.flac"));
        Assert.Equal(Win("Pop/What_/02 A - B.flac"), File("Pop/What?/02 A :- B.flac"));
        Assert.Equal(Win("Pop/Vol_/03 x.flac"), File("Pop/Vol./03 x.flac"));
        Assert.Equal(Win("Pop/Hits/04 Who.flac"), File("Pop/Hits/04 Who?.flac"));
        Assert.Equal(Win("Moved/Deep/Album/05 y.flac"), File("Other/Album/05 y.flac"));
        Assert.Equal((null, "ambiguous"), map.File($"{MacRoot}/C/Same/06 z.flac"));
        // A missing "T 1?" must not become "T 12".
        Assert.Equal((null, "file missing"), map.File($"{MacRoot}/Pop/T 1?/07 m.flac"));
        Assert.Equal((null, "outside the Mac music folder"), map.File("/Volumes/x/08.flac"));
        Assert.Equal(Win("Pop/Hits"), map.Folder($"{MacRoot}/Pop/Hits").Path);
        Assert.Equal(WinRoot, map.Folder(MacRoot).Path);
        Assert.Equal((null, "folder missing"), map.Folder($"{MacRoot}/Gone"));
    }

    [Fact] public void SongsAreFoundByWhatTheyAre()
    {
        var songs = new SongFinder(new()
        {
            Library = [Make.Entry("T", seconds: 200, id: "1"), Make.Entry("T", seconds: 300, id: "2"), Make.Entry("U", album: "Other", seconds: 100, id: "3")],
        });
        Assert.Equal("2", songs.Find("T", "Artist", "Album", 298)?.TrackId);
        Assert.Null(songs.Find("T", "Artist", "Album", 250));
        Assert.Equal("3", songs.Find("U", "Artist", "Album", 101)?.TrackId);
        Assert.Null(songs.Find("U", "Artist", "Album", 105));
    }

    private sealed class Folders : IDisposable
    {
        private readonly string root = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
        public string Mac => Path.Combine(root, "mac");
        public string Data => Path.Combine(root, "data");
        public Folders() { Directory.CreateDirectory(Mac); Directory.CreateDirectory(Data); }
        public void Dispose() => Directory.Delete(root, true);
        public void FromMac(string name, object value) => File.WriteAllText(Path.Combine(Mac, name), JsonSerializer.Serialize(value));
        public T Here<T>(string name) where T : class => Store.Read<T>(Path.Combine(Data, name))!;
        public ImportResult Run(MusicSnapshot music) => MacImport.Run(Mac, MacRoot, WinRoot, Data, music);
    }

    private static object Link(string path, string title) => new { path, trackID = "M" + title, title, artist = "Artist", album = "Album", duration = 200.0 };

    [Fact] public void TheMacRecordsAreMergedOnceAndWhatIsHereStays()
    {
        using var f = new Folders();
        string[] here = [Win("a/1.flac"), Win("a/2.flac"), Win("a/3.flac"), Win("b/4.flac"), Win("c/5.flac"), Win("d/6.flac")];
        Store.Write(Path.Combine(f.Data, "library-v1.json"), here.Select(p => new CacheEntry(p, 1, 1, Make.Track("x", path: p), null)).ToList());
        Store.Write(Path.Combine(f.Data, "match-review-v1.json"), new MatchDecisions { Links = new() { [here[1]] = new(here[1], "W9", "Kept", "Artist", "Album", 200) } });
        var later = new DateTime(2030, 1, 1, 0, 0, 0, DateTimeKind.Utc);
        Store.Write(Path.Combine(f.Data, "play-counts-v1.json"), new Dictionary<string, PlayRecord> { [here[0]] = new(2, later) });

        string M(string p) => $"{MacRoot}/{p}";
        f.FromMac("match-review-v1.json", new
        {
            links = new Dictionary<string, object>
            {
                [M("a/1.flac")] = Link(M("a/1.flac"), "One"), [M("a/2.flac")] = Link(M("a/2.flac"), "Two"),
                [M("a/3.flac")] = Link(M("a/3.flac"), "Unknown"), [M("a/9.flac")] = Link(M("a/9.flac"), "Nine"),
            },
            localOnly = new[] { M("b/4.flac"), M("a/2.flac") },
        });
        f.FromMac("album-merges-v1.json", new
        {
            merges = new Dictionary<string, object>
            {
                [M("a")] = new { folders = new[] { M("a"), M("b") }, title = "Both" },
                [M("c")] = new { folders = new[] { M("c"), M("gone") } },
            },
        });
        f.FromMac("play-counts-v1.json", new Dictionary<string, object> { [M("a/1.flac")] = new { count = 5, lastPlayed = 0.0 }, [M("c/5.flac")] = new { count = 1, lastPlayed = 86400.5 } });
        f.FromMac("folder-playlists-v1.json", new[] { new { id = "ABC", name = "Mine", folder = M("d") } });
        var music = new MusicSnapshot { Library = [Make.Entry("One", id: "W1"), Make.Entry("Two", id: "W2")] };

        var r = f.Run(music);
        Assert.Equal((4, 2, 1, 1), (r.Links.Total, r.Links.Imported, r.Links.Kept.Count, r.Links.Failed.Count));
        Assert.Equal(["a/3.flac"], r.Links.ByTextOnly);
        Assert.Equal((1, 1), (r.LocalOnly.Imported, r.LocalOnly.Kept.Count));
        Assert.Equal((1, 1), (r.MergedAlbums.Imported, r.MergedAlbums.Failed.Count));
        Assert.Equal((2, 1), (r.PlayCounts.Imported, r.FolderLists.Imported));
        Assert.Contains(r.Report(), l => l.Contains("a/9.flac (file missing)"));

        var backup = MacImport.Write(f.Data, r, new DateTime(2026, 1, 2, 3, 4, 5))!;
        Assert.Equal("Before-import-20260102-030405", Path.GetFileName(backup));
        Assert.Equal(["match-review-v1.json", "play-counts-v1.json"], Directory.GetFiles(backup).Select(Path.GetFileName).Order());
        var d = f.Here<MatchDecisions>("match-review-v1.json");
        Assert.Equal(("W1", "Kept", "MAC:MUnknown"), (d.Links[here[0]].TrackId, d.Links[here[1]].Title, d.Links[here[2]].TrackId));
        Assert.Equal([here[3]], d.LocalOnly);
        Assert.Equal([Win("a"), Win("b")], f.Here<AlbumMerges>("album-merges-v1.json").Merges[Win("a")].Folders);
        var plays = f.Here<Dictionary<string, PlayRecord>>("play-counts-v1.json");
        Assert.Equal(new PlayRecord(5, later), plays[here[0]]);
        Assert.Equal(new DateTime(2001, 1, 2, 0, 0, 0, 500, DateTimeKind.Utc), plays[here[4]].LastPlayed);
        Assert.Equal(new FolderPlaylist("ABC", "Mine", Win("d")), Assert.Single(f.Here<List<FolderPlaylist>>("folder-playlists-v1.json")));

        var again = f.Run(music);
        Assert.Equal((0, 2, 0, 1), (again.Links.Imported, again.Links.AlreadyThere, again.LocalOnly.Imported, again.LocalOnly.AlreadyThere));
        Assert.Equal((0, 1, 0, 0), (again.MergedAlbums.Imported, again.MergedAlbums.AlreadyThere, again.PlayCounts.Imported, again.FolderLists.Imported));
        Assert.Null(MacImport.Write(f.Data, again, DateTime.Now));
    }

    [Fact] public void ALinkMadeByHandSurvivesARestart()
    {
        using var f = new Folders();
        var file = Path.Combine(f.Data, "match-review-v1.json");
        new MatchReviewStore(file).Link((Make.Track("x", path: "/m/x.flac"), Make.Entry("One", id: "1")));
        Assert.Equal("1", new MatchReviewStore(file).Decisions.Links["/m/x.flac"].TrackId);
    }

    [Fact] public void AnUnreadableFileHereStopsTheImport()
    {
        using var f = new Folders();
        Store.Write(Path.Combine(f.Data, "library-v1.json"), new List<CacheEntry>());
        File.WriteAllText(Path.Combine(f.Data, "match-review-v1.json"), "{broken");
        f.FromMac("match-review-v1.json", new { });
        Assert.Throws<InvalidDataException>(() => f.Run(new()));
    }
}
