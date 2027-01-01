namespace LosslessCompanion.Tests;

/// <summary>Ported from AlbumGroupingTests.swift and ScatteredAlbumTests.swift.</summary>
public class AlbumGroupingTests
{
    public AlbumGroupingTests() => Make.Ready();

    private static string Dir(string folder) => Path.GetDirectoryName(folder + "/x")!;

    private static LibraryTrack Song(string title, string album, int number, string artist = "Paper Lanterns", string? albumArtist = null,
        string? genre = "Rock", bool? tagged = null, string folder = "/m/Inbox Zero", int disc = 0) => new()
    {
        Path = Path.Combine(Dir(folder), title + ".flac"), Title = title, Artist = artist, Album = album, AlbumArtist = albumArtist, Genre = genre,
        HasAlbumTag = tagged, TrackNumber = number, DiscNumber = disc, SampleRate = 44_100, Bits = 24, Frames = 44_100 * 200, Codec = "flac",
    };

    private static List<AlbumGroup> Albums(IEnumerable<LibraryTrack> tracks, AlbumMerges? merges = null, Dictionary<string, MusicEntry>? apple = null) =>
        Browser.Albums(tracks, new Dictionary<string, double>(), apple ?? [], merges ?? new());
    private static LibraryIndex Build(IReadOnlyList<LibraryTrack> tracks, AlbumMerges? merges = null) =>
        LibraryIndex.Build(tracks, new Dictionary<string, double>(), [], new(), new(), merges ?? new());
    private static Dictionary<string, string[]> Titles(IEnumerable<LibraryTrack> tracks) => Albums(tracks).ToDictionary(a => a.Title, a => a.Tracks.Select(t => t.Title).ToArray());

    // MARK: One folder, several albums

    [Fact] public void DifferentAlbumsInOneFolderAreSeparate()
    {
        var t = Titles([Song("Neon", "NIGHT BUS - The Complete Edition", 1), Song("Neon x Guest", "NIGHT BUS - The Complete Edition", 2),
            Song("Moon", "月の庭", 3), Song("Tide", "月の庭", 4), Song("Star", "月の庭", 5), Song("Rain", "月の庭", 6)]);
        Assert.Equal(2, t.Count);
        Assert.Equal(["Neon", "Neon x Guest"], t["NIGHT BUS - The Complete Edition"]);
        Assert.Equal(["Moon", "Tide", "Star", "Rain"], t["月の庭"]);
    }

    [Fact] public void TwoSongsOfOneAlbumAndFourOfAnotherArtist()
    {
        List<LibraryTrack> tracks = [Song("Neon", "NIGHT BUS", 1), Song("Neon (Duet)", "NIGHT BUS", 2, "Paper Lanterns x Glass Harbour"),
            .. new[] { "Moon", "Tide", "Star", "Rain" }.Select((n, i) => Song(n, "月の庭", i + 3, "Velvet Orbit"))];
        var index = Build(tracks);
        AlbumGroup bus = index.AlbumsByPath[tracks[0].Path], garden = index.AlbumsByPath[tracks[2].Path];
        Assert.Equal(2, index.Albums.Count);
        Assert.Equal(("NIGHT BUS", "Paper Lanterns", 2), (bus.Title, bus.Artist, bus.Tracks.Count));
        Assert.Equal(("月の庭", "Velvet Orbit", 4), (garden.Title, garden.Artist, garden.Tracks.Count));
    }

    [Fact] public void OneStrayTrackDoesNotJoinTheAlbumEvenWhenItFillsAGap()
    {
        var t = Titles([.. Enumerable.Range(2, 5).Select(i => Song($"Song {i}", "Harbour", i)), Song("Stray", "Lighthouse", 1)]);
        Assert.Equal(["Stray"], t["Lighthouse"]);
        Assert.Equal(5, t["Harbour"].Length);
    }

    [Fact] public void FolderOfSinglesShowsEachSingle() => Assert.Equal(["Ash - Single", "Birch - Single", "Cedar - Single"],
        Albums(new[] { "Ash", "Birch", "Cedar" }.Select(n => Song(n, n + " - Single", 1))).Select(a => a.Title));

    [Fact] public void TheFolderLeadsToTheLargestAlbumAndIdsComeFromTheWholeLibrary()
    {
        List<LibraryTrack> tracks = [Song("Neon", "Night Bus", 1), Song("Moon", "Garden", 1), Song("Tide", "Garden", 2)];
        var index = Build(tracks);
        var id = index.AlbumsByPath[tracks[1].Path].Id;
        // What the DAC cannot play is left out of the pages, not out of the grouping.
        var part = LibraryIndex.Build([tracks[1]], new Dictionary<string, double>(), [], new(), new(), new(), tracks);
        Assert.Equal(id, Assert.Single(part.Albums).Id);
        Assert.Equal(Dir("/m/Inbox Zero"), part.Albums[0].Folder);
        Assert.Equal("Garden", index.AlbumsById[Dir("/m/Inbox Zero")].Title);
    }

    // MARK: Still one album

    private static void OneAlbum(params LibraryTrack[] tracks)
    {
        var a = Assert.Single(Albums(tracks));
        Assert.Equal((tracks[0].Folder, tracks.Length), (a.Id, a.Tracks.Count));
    }

    [Fact] public void CompilationWithDifferentArtistsStaysTogether() => OneAlbum([.. Enumerable.Range(1, 6).Select(i => Song($"Song {i}", "Summer Mix", i, $"Artist {i}"))]);

    [Theory]
    [InlineData("Live 1999 [Disc 1]", "Live 1999 [Disc 2]"), InlineData("Live 1999 (CD1)", "Live 1999 (CD2)"), InlineData("Live 1999 - DISC 1", "Live 1999")]
    [InlineData("Live 1999 ディスク1", "Live 1999 ディスク2"), InlineData("現場 第一碟", "現場 第二碟"), InlineData("Live 1999 Disc One", "Live 1999 Disc Two")]
    public void DiscMarkersInTheAlbumNameStayTogether(string first, string second) => OneAlbum(Song("A", first, 1), Song("B", second, 1));

    [Fact] public void EPAndSingleSuffixesStayTogether() => OneAlbum(Song("A", "ALARM - EP", 2), Song("B", "ALARM - Single", 1));

    [Fact] public void EditionNamesStayTogetherWhenTrackNumbersFit()
    {
        OneAlbum(Song("A", "Harbour", 1), Song("B", "Harbour (Deluxe Edition)", 2));
        OneAlbum(Song("A", "Tides - Four Seasons Reworked", 1), Song("B", "Four Seasons Reworked", 2));
    }

    [Fact] public void EditionsWithTheSameTrackNumbersAreDifferentAlbums() => Assert.Equal(2, Albums([Song("A", "Harbour", 1), Song("A2", "Harbour (Remix)", 1)]).Count);

    [Fact] public void DiscSubfoldersStayWithTheAlbum() =>
        Assert.Equal([Dir("/m/Box")], Albums([Song("A", "Box", 1, folder: "/m/Box/Disc 1"), Song("B", "Box Extras", 1, folder: "/m/Box/Disc 2")]).Select(a => a.Id));

    [Fact] public void FilesWithoutAnAlbumTagStayWithTheAlbum()
    {
        OneAlbum(Song("A", "Harbour", 1), Song("B", "Inbox Zero", 2, tagged: false));
        // An old index whose tags were not read again yet.
        OneAlbum(Song("A", "Harbour", 1), Song("B", "Inbox Zero", 2, genre: null));
    }

    [Fact] public void AlbumTagThatMatchesTheFolderNameCounts() => Assert.Equal(2, Albums([Song("A", "Harbour", 1), Song("B", "Inbox Zero", 2, genre: null, tagged: true)]).Count);

    [Fact] public void FilesWithoutAnAlbumTagFormTheirOwnGroupBetweenSeveralAlbums()
    {
        var t = Titles([Song("A", "Harbour", 1), Song("B", "Garden", 1), Song("C", "Inbox Zero", 1, tagged: false)]);
        Assert.Equal(3, t.Count);
        Assert.Equal(["C"], t["Inbox Zero"]);
    }

    [Fact] public void NamesOnlyMadeOfSymbolsAreStillNames()
    {
        Assert.NotEqual(AlbumFolderSplit.Key("+"), AlbumFolderSplit.Key("÷"));
        Assert.Equal("", AlbumFolderSplit.Key("CD 1"));
        Assert.Equal(SearchText.Normalize("第二人生"), AlbumFolderSplit.Key("第二人生"));
    }

    // MARK: Merges in a shared folder

    private static readonly LibraryTrack[] Mixed = [Song("Neon", "Night Bus", 1), Song("Moon", "Garden", 1), Song("Tide", "Garden", 2), Song("Far", "Night Bus Extras", 5, folder: "/m/Extras")];

    [Fact] public void FolderInsideAMergeIsNotSplit()
    {
        var index = Build(Mixed, new AlbumMerges().Merge(Dir("/m/Extras"), [Dir("/m/Inbox Zero")], "All"));
        var a = Assert.Single(index.Albums);
        Assert.Equal(("All", 4), (a.Title, a.Tracks.Count));
    }

    [Fact] public void OneAlbumOfASharedFolderCanBeMerged()
    {
        var part = Build(Mixed).AlbumsByPath[Mixed[0].Path];
        var index = Build(Mixed, new AlbumMerges().Merge(part.Id, [Dir("/m/Extras")], null));
        Assert.Equal(["Neon", "Far"], index.AlbumsById[Dir("/m/Extras")].Tracks.Select(t => t.Title));
        Assert.Equal(["Moon", "Tide"], index.AlbumsByPath[Mixed[1].Path].Tracks.Select(t => t.Title));
    }

    // MARK: Disc folders

    private const string BusTitle = "NIGHT BUS - The Complete Edition";
    private static LibraryTrack[] Bus(string folder) => [Song("Night Bus", BusTitle, 1, folder: folder), Song("Night Bus - Duet Ver.", BusTitle, 2, "Paper Lanterns x Glass Harbour", folder: folder)];
    private static LibraryTrack[] Garden(string folder) => [.. new[] { "月の庭", "Tide Pt.2", "Windy Windy", "Tide" }.Select((n, i) => Song(n, "月の庭", i + 1, "Velvet Orbit", folder: folder))];

    /// <summary>What an album page shows. Only 月の庭 is in Apple Music.</summary>
    private static (string Title, string Artist, int Songs, int LocalOnly)[] Pages(IEnumerable<LibraryTrack> files, AlbumMerges? merges = null)
    {
        var tracks = files.ToList();
        var apple = tracks.Where(t => t.Album == "月の庭").ToDictionary(t => t.Path, t => Make.Entry(t.Title, t.Artist, t.Album, t.TrackNumber));
        return [.. Albums(tracks, merges, apple).Select(a => (a.Title, a.Artist, a.Tracks.Count, a.Tracks.TakeWhile(t => !apple.ContainsKey(t.Path)).Count())).OrderByDescending(p => p.Count)];
    }

    private static readonly (string, string, int, int) Together = (BusTitle, "Velvet Orbit", 6, 2);
    private static readonly (string, string, int, int)[] Separate = [("月の庭", "Velvet Orbit", 4, 0), (BusTitle, "Paper Lanterns", 2, 2)];

    [Fact] public void DiscFoldersOfUnrelatedAlbumsAreSeparate() => Assert.Equal(Separate, Pages([.. Bus("/m/CD1"), .. Garden("/m/CD2")]));

    [Fact] public void DiscFolderNextToLooseFilesIsSeparate()
    {
        Assert.Equal(Separate, Pages([.. Bus("/m"), .. Garden("/m/CD1")]));
        Assert.Equal(Separate, Pages([.. Bus($"/m/{BusTitle}"), .. Garden($"/m/{BusTitle}/Disc 2")]));
    }

    [Fact] public void DiscFolderNextToSeveralLooseAlbumsIsItsOwnAlbum() =>
        Assert.Equal([.. Separate, ("Lighthouse", "Slow Trains", 1, 1)], Pages([.. Bus("/m"), Song("Ash", "Lighthouse", 1, "Slow Trains", folder: "/m"), .. Garden("/m/CD1")]));

    [Fact] public void AlbumsFromDiscFoldersCanBeOpenedAndMergedOnTheirOwn()
    {
        LibraryTrack[] tracks = [.. Bus("/m/CD1"), .. Garden("/m/CD2")];
        var index = Build(tracks);
        AlbumGroup first = index.AlbumsByPath[tracks[0].Path], second = index.AlbumsByPath[tracks[2].Path];
        Assert.NotEqual(first.Id, second.Id);
        Assert.Equal(Dir("/m"), first.Folder);
        Assert.True(first.SharesFolder);
        Assert.Equal([Together], Pages(tracks, new AlbumMerges().Merge(first.Id, [second.Id], null, MergedContents.Of(tracks))));
    }

    private static LibraryTrack Disc(int number, string album, string artist, string? albumArtist = null, bool? tagged = null) =>
        Song($"Song {number}", album, 1, artist, albumArtist, tagged: tagged, folder: $"/m/Box/Disc {number}");
    private static void Box(params LibraryTrack[] tracks) => Assert.Equal([Dir("/m/Box")], Albums(tracks).Select(a => a.Id));

    [Fact] public void DiscsWithTheSameArtistStayTogether()
    {
        Box(Disc(1, "Harbour", "Paper Lanterns"), Disc(2, "Live at the Pier", "Paper Lanterns"));
        Box(Disc(1, "Harbour", "Slow Trains", "Various Artists"), Disc(2, "Garden", "Velvet Orbit", "Various Artists"));
    }

    [Fact] public void DiscsWithSimilarNamesStayTogether() => Box(Disc(1, "Harbour Sessions", "Slow Trains"), Disc(2, "Harbour Sessions (Bonus)", "Velvet Orbit"));

    [Fact] public void DiscsNamedAfterTheFolderStayTogether() => Assert.Equal([Dir("/m/Pier Hits")], Albums(
        [Song("A", "Pier Hits Vol. 1", 1, "Slow Trains", folder: "/m/Pier Hits/CD1"), Song("B", "Pier Hits Vol. 2", 1, "Velvet Orbit", folder: "/m/Pier Hits/CD2")]).Select(a => a.Id));

    [Fact] public void BoxSetOfDifferentAlbumsStaysTogether() => Box(Disc(1, "Harbour", "Slow Trains"), Disc(2, "Garden", "Velvet Orbit"), Disc(3, "Lighthouse", "Paper Lanterns"));

    [Fact] public void DiscWithoutTagsStaysWithTheAlbum() => Box(Disc(1, "Harbour", "Slow Trains"), Disc(2, "Box", "Artist", tagged: false));

    // MARK: Merged folders that got other albums later

    private static string BusDir => Dir("/m/Bus");
    private static string NewDir => Dir("/m/New");
    private static AlbumMerges BusMerge(IEnumerable<LibraryTrack>? contents = null) =>
        new AlbumMerges().Merge(BusDir, [NewDir], null, contents == null ? null : MergedContents.Of(contents));

    [Fact] public void AlbumPutIntoAMergedFolderLaterIsSeparate()
    {
        LibraryTrack[] merged = [Bus("/m/Bus")[0], Bus("/m/New")[1]];
        var merges = BusMerge(merged);
        Assert.Equal(Separate, Pages([.. Bus("/m/Bus"), .. Garden("/m/New")], merges));
        Assert.Equal(Separate, Pages([.. merged, .. Garden("/m/New")], merges));
        // The stray album does not take over the id of the merged one.
        LibraryTrack[] many = [.. merged, .. Garden("/m/Bus"), Song("More", "月の庭", 5, "Velvet Orbit", folder: "/m/Bus")];
        Assert.Equal(BusDir, Build(many, merges).AlbumsById[BusDir].Id);
    }

    [Fact] public void MissingSongOfTheMergedAlbumStillJoins() => Assert.Equal([3],
        Pages([.. Bus("/m/Bus"), Song("Night Bus (Live)", "Night Bus", 3, folder: "/m/New")], BusMerge(Bus("/m/Bus"))).Select(p => p.Songs));

    [Fact] public void ManualMergeOfUnrelatedAlbumsIsKept()
    {
        LibraryTrack[] tracks = [.. Bus("/m/Bus"), .. Garden("/m/New")];
        var merges = BusMerge(tracks);
        Assert.Equal([Together], Pages(tracks, merges));
        var retagged = tracks.Select(t => Song(t.Title, "Lighthouse", t.TrackNumber, "Slow Trains", folder: t.Folder));
        Assert.Equal([6], Pages(retagged, merges).Select(p => p.Songs));
    }

    [Fact] public void OldRecordLearnsWhatItHoldsNow()
    {
        LibraryTrack[] now = [Bus("/m/Bus")[0], Bus("/m/New")[1]];
        var merges = BusMerge().LearnContents(now);
        Assert.Equal(Separate, Pages([.. now, .. Garden("/m/New")], merges));
    }

    [Fact] public void OldRecordOfUnrelatedAlbumsIsKept()
    {
        LibraryTrack[] now = [.. Bus("/m/Bus"), .. Garden("/m/New")];
        Assert.Equal([Together], Pages(now, BusMerge()));
        var merges = BusMerge().LearnContents(now);
        Assert.Equal([Together], Pages(now, merges));
        Assert.Equal(Separate, Pages(now, merges.Split(BusDir)));
    }

    [Fact] public void OldRecordWaitsUntilEveryFolderIsReadable()
    {
        var merges = BusMerge().LearnContents(Bus("/m/Bus"));
        Assert.Null(merges.Containing(NewDir)!.Contents);
        Assert.Equal([Together], Pages([.. Bus("/m/Bus"), .. Garden("/m/New")], merges));
    }

    [Fact] public void MergedPartStaysMergedAfterTheOtherAlbumLeavesTheFolder()
    {
        LibraryTrack[] tracks = [.. Bus("/m/Mixed"), .. Garden("/m/Mixed")];
        var extra = Song("Night Bus (Live)", "Night Bus", 3, folder: "/m/Extra");
        var part = Build([.. tracks, extra]).AlbumsByPath[tracks[0].Path];
        var merges = new AlbumMerges().Merge(part.Id, [Dir("/m/Extra")], null, MergedContents.Of([.. part.Tracks, extra]));
        Assert.Equal([3], Pages([.. Bus("/m/Mixed"), extra], merges).Select(p => p.Songs));
    }

    [Fact] public void AnOldMergeFileLearnsItsSongsAndKeepsEveryMerge()
    {
        var root = Directory.CreateTempSubdirectory("lcmerge").FullName;
        var file = Path.Combine(root, "album-merges-v1.json");
        string gone = Dir("/m/Gone"), away = Dir("/m/Away");
        Store.Write(file, new { merges = new Dictionary<string, object> { [BusDir] = new { folders = new[] { BusDir, NewDir }, title = "T" }, [gone] = new { folders = new[] { gone, away } } } });
        var old = File.ReadAllText(file);
        var store = new AlbumMergeStore(file);
        store.LearnContents([]);
        Assert.Equal(old, File.ReadAllText(file));

        LibraryTrack[] now = [.. Bus("/m/Bus"), Bus("/m/New")[1], .. Bus("/m/Gone")];
        store.LearnContents(now);
        var read = new AlbumMergeStore(file).Merges;
        Assert.Equal(2, read.Merges.Count);
        Assert.Equal("T", read.Merges[BusDir].Title);
        Assert.Equal([BusDir, NewDir], read.Merges[BusDir].Folders);
        Assert.Equal(3, read.Merges[BusDir].Contents!.Files.Count);
        Assert.Contains(now[0].Path, read.Merges[BusDir].Contents!.Files);
        // One folder of the other merge cannot be read yet: it waits, and stays as it was.
        Assert.Equal([gone, away], read.Merges[gone].Folders);
        Assert.Null(read.Merges[gone].Contents);
        // The record holds after a restart.
        Assert.Equal([("月の庭", 4), ("T", 2)], Pages([.. Bus("/m/Bus"), .. Garden("/m/New")], read).Select(p => (p.Title, p.Songs)));
        Directory.Delete(root, true);
    }
}
