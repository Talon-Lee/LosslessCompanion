namespace LosslessCompanion.Tests;

/// <summary>Library albums on the artist pages: who they belong to, their order, the groups of the Apple Music artist page.</summary>
public class ArtistLibraryAlbumsTests
{
    public ArtistLibraryAlbumsTests() => Make.Ready();

    private static MusicEntry Song(string id, string artist, string album, string albumArtist = "", int year = 2020) =>
        new() { TrackId = id, Title = id, Artist = artist, AlbumArtist = albumArtist, Album = album, Duration = 200, TrackNumber = 1, DiscNumber = 1, Year = year };

    /// <summary>As the app builds it: library songs, then those that only a playlist has.</summary>
    private static StreamIndex Build(List<MusicEntry> library, List<MusicEntry>? playlist = null, string[]? local = null, Dictionary<string, HashSet<string>>? aliases = null) =>
        StreamIndex.Build(library.Concat(playlist ?? []).DistinctBy(e => e.TrackId), (local ?? []).Select(n => new ArtistGroup(n, [], [])).ToList(), MusicRecents.AllAlbums(library), aliases ?? []);

    private static IEnumerable<string> Titles(IEnumerable<MusicAlbum> albums) => albums.Select(a => a.Title).Order(StringComparer.Ordinal);

    private static StreamArtistAlbums Groups(StreamIndex index, List<MusicEntry> library, List<MusicEntry> playlist)
    {
        var byTrack = MusicRecents.AllAlbums(library).SelectMany(a => a.Entries, (a, e) => (e.TrackId, a)).ToDictionary(x => x.TrackId, x => x.a);
        return new(index.Named("A")!.Entries, index.LibraryAlbumsOf("A"), byTrack.GetValueOrDefault, playlist.Select(e => e.TrackId).ToHashSet().Contains);
    }

    [Fact] public void ExactName()
    {
        var index = Build([Song("1", "Adele", "25")], local: ["Adele"]);
        Assert.Equal(["25"], Titles(index.LibraryAlbums("Adele")));
        Assert.Equal(["25"], Titles(index.LibraryAlbumsOf("Adele")));
        Assert.Empty(index.LibraryAlbums("Nobody"));
    }

    [Fact] public void TraditionalAndSimplifiedAreTheSameArtist()
    {
        var index = Build([Song("1", "陈绮贞", "太阳")], local: ["陳綺貞"]);
        Assert.Equal(["太阳"], Titles(index.LibraryAlbums("陳綺貞")));
        Assert.Equal(["太阳"], Titles(index.LibraryAlbumsOf("陳綺貞")));
    }

    [Fact] public void CollaboratorCreditShowsOnEveryName()
    {
        var index = Build([Song("1", "A & B", "Duet")], local: ["A", "B"]);
        Assert.Equal(["Duet"], Titles(index.LibraryAlbums("A")));
        Assert.Equal(["Duet"], Titles(index.LibraryAlbums("B")));
        foreach (var name in new[] { "A", "B", "A & B" }) Assert.Equal(["Duet"], Titles(index.LibraryAlbumsOf(name)));
    }

    [Fact] public void LearnedAliasMapsToLocalArtist()
    {
        var tracks = new[] { 1, 2 }.Select(n => Make.Track2($"{n}", "André Rieu", "Album", 200, number: n)).ToList();
        var entries = new[] { 1, 2 }.Select(n => Make.Entry2($"{n}", "安德烈・瑞歐", "Album", 200, number: n)).ToList();
        var aliases = MatchResolver.Resolve(tracks, entries, new()).Aliases;
        var index = Build([Song("1", "安德烈・瑞歐", "Waltz")], local: ["André Rieu"], aliases: aliases);
        Assert.Equal(["Waltz"], Titles(index.LibraryAlbums("André Rieu")));
        Assert.Equal("André Rieu", index.LocalName(index.Named("安德烈・瑞歐")!));
    }

    [Fact] public void VariousArtistsAreExcluded()
    {
        var index = Build([Song("1", "X", "Hits", "Various Artists"), Song("2", "Y", "精選", "群星")], local: ["Various Artists", "群星"]);
        foreach (var name in new[] { "Various Artists", "群星" })
        {
            Assert.Empty(index.LibraryAlbums(name));
            Assert.Empty(index.LibraryAlbumsOf(name));
            // Songs still make "Various Artists" an artist, as before: the song list keeps the space that the exclusion does not expect.
            if (name == "群星") Assert.Null(index.Named(name));
        }
    }

    [Fact] public void NoAlbumIsListedTwice()
    {
        // Both halves of "A, a" are the same artist once normalised.
        var index = Build([Song("1", "A, a", "Twice"), Song("2", "A, a", "Twice")], local: ["A"]);
        Assert.Single(index.LibraryAlbums("A"));
        Assert.Single(index.LibraryAlbumsOf("A"));
    }

    [Fact] public void ArtistOnlyCreditedInLibraryHasAPageButNoSearchResult()
    {
        var index = Build([Song("old", "Solo & Other", "First", year: 2001), Song("new", "Solo & Other", "Second", year: 2020)]);
        Assert.Equal(["new", "old"], index.Named("Solo")!.Entries.Select(e => e.TrackId));
        Assert.DoesNotContain(index.Artists(["solo"], 5), a => a.Name == "Solo");
    }

    [Fact] public void SongsWithoutAnAlbumAreSkipped()
    {
        var index = Build([Song("1", "A", "")], local: ["A"]);
        Assert.Empty(index.LibraryAlbums("A"));
        Assert.Empty(index.LibraryAlbumsOf("A"));
    }

    [Fact] public void SortOrdersPutUnknownYearLast()
    {
        var albums = MusicRecents.AllAlbums([Song("1", "A", "B", year: 2010), Song("2", "A", "Unknown", year: 0),
            Song("3", "A", "A", year: 2001), Song("4", "A", "A", year: 2020), Song("5", "A", "C", year: 2010)]);
        Assert.Equal(["A", "B", "C", "Unknown"], ArtistAlbumOrder.Sorted(albums, 0).Select(a => a.Title));
        Assert.Equal(["B", "C", "A", "Unknown"], ArtistAlbumOrder.Sorted(albums, 1).Select(a => a.Title));
        Assert.Equal(["A", "B", "C", "Unknown"], ArtistAlbumOrder.Sorted(albums, 2).Select(a => a.Title));
    }

    [Fact] public void SearchLooksAtTitleAndArtist()
    {
        var albums = MusicRecents.AllAlbums([Song("1", "A", "太阳"), Song("2", "A", "Moon")]);
        Assert.Equal(["太阳"], ArtistAlbumOrder.Matching(albums, SearchText.Tokens("太陽")).Select(a => a.Title));
        Assert.Equal(2, ArtistAlbumOrder.Matching(albums, SearchText.Tokens("a")).Count());
    }

    [Fact] public void StreamPageGroupsDoNotRepeatALibraryAlbum()
    {
        var own = Song("1", "A", "Mine");
        var hits = Song("2", "A", "Hits", "群星");
        // The version in a curated playlist: not in the library, the album has the same name.
        List<MusicEntry> library = [own, hits], playlist = [own, hits, Song("3", "A", "Elsewhere"), Song("4", "A", "Mine"), Song("5", "A", "")];
        var groups = Groups(Build(library, playlist), library, playlist);
        Assert.Equal(["Mine"], groups.Library.Select(a => a.Title));
        Assert.Equal(["Hits"], groups.Others.Select(b => b.Title));
        Assert.Equal(["Elsewhere"], groups.PlaylistOnly.Select(b => b.Title));
        Assert.Equal(3, groups.Count);
        Assert.Equal(["1", "2", "3", "4", "5"], groups.Songs.Select(e => e.TrackId));
    }

    [Fact] public void HeaderCountsCoverTheSameSongsAsTheAlbums()
    {
        var own = Song("1", "A", "Mine");
        List<MusicEntry> library = [own, Song("2", "A", "Mine"), Song("3", "A", "Older", year: 2001), Song("4", "A", "Newer", year: 2024), Song("6", "A", "Older", year: 2001)];
        // The same song from a curated playlist, which must not count again.
        var copy = new MusicEntry { TrackId = "9", Title = "6", Artist = "A", Album = "Older", Duration = 200, TrackNumber = 1, DiscNumber = 1, Year = 2001 };
        List<MusicEntry> playlist = [own, copy];
        var groups = Groups(Build(library, playlist), library, playlist);
        Assert.Equal(3, groups.Count);
        Assert.Equal(["1", "9", "4", "2", "3"], groups.Songs.Select(e => e.TrackId));
        Assert.Equal(groups.Library.Select(a => a.Title).ToHashSet(), groups.Songs.Select(e => e.Album).ToHashSet());
    }

    [Fact] public void LibrarySongsOnOthersAlbumsStayWhenNoPlaylistHasThem()
    {
        List<MusicEntry> library = [Song("1", "A", "Mine"), Song("2", "A", "Hits", "群星")];
        var groups = Groups(Build(library), library, []);
        Assert.Equal(["Hits"], groups.Others.Select(b => b.Title));
        Assert.Equal(["1", "2"], groups.Songs.Select(e => e.TrackId));
    }
}
