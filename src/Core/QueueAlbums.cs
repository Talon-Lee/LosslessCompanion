namespace LosslessCompanion;

/// <summary>
/// Which songs of the queue are one album, for repeating it. A file belongs to its album in the library, a song in Apple Music to its
/// album there; where the two are the same album they get the same id.
/// </summary>
public sealed class QueueAlbums
{
    private readonly Dictionary<string, string> local = new(Paths.Comparer);
    /// <summary>A completed album borrows songs that Apple Music lists on another one, a single or another edition.</summary>
    private readonly Dictionary<string, List<string>> borrowed = new(StringComparer.Ordinal);

    public QueueAlbums() { }

    public QueueAlbums(IReadOnlyList<AlbumGroup> albums, IReadOnlyList<MusicAlbum> musicAlbums, IReadOnlyDictionary<int, int> owners, IReadOnlyDictionary<string, List<AlbumSong>> completed)
    {
        for (var i = 0; i < albums.Count; i++)
        {
            var id = (owners.TryGetValue(i, out var owner) ? Id(musicAlbums[owner]) : null) ?? albums[i].Id;
            foreach (var t in albums[i].Tracks) local[t.Path] = id;
        }
        foreach (var album in musicAlbums)
        {
            if (!completed.TryGetValue(album.Id, out var songs) || Id(album) is not { } id) continue;
            foreach (var s in songs)
            {
                if (s.Apple is not { } e) continue;
                if (!borrowed.TryGetValue(e.TrackId, out var ids)) borrowed[e.TrackId] = ids = [];
                ids.Add(id);
            }
        }
    }

    /// <summary>All the albums the song may belong to; empty when none can be told.</summary>
    public IReadOnlyList<string> Ids(QueueItem item)
    {
        var ids = new List<string>();
        if (item.Stream is { } e)
        {
            ids.AddRange(Of(e));
            ids.AddRange(borrowed.GetValueOrDefault(e.TrackId) ?? []);
        }
        // Apple Music can have the file's song on a single or a collection only, so the file's own album counts as well.
        if (item.Local is { } t) ids.Add(local.GetValueOrDefault(t.Path) ?? Browser.AlbumFolder(t) + "\n" + AlbumFolderSplit.Key(item.Album));
        return ids.Count > 0 ? ids.Distinct().ToList() : Ids(item.Album, item.Artist);
    }

    private static string? Id(MusicAlbum album) => Of(album.Entries[0]).FirstOrDefault();

    private static List<string> Of(MusicEntry e) => e.Album.Length > 0 && e.AlbumArtist.Length > 0 ? [Id(e.Album, e.AlbumArtist)] : Ids(e.Album, e.Artist);

    /// <summary>Without an album artist, songs with guests must still be found, so every artist gives an id.</summary>
    private static List<string> Ids(string album, string artist) => album.Length == 0 ? [] : ArtistCredit.Names(artist).Select(a => Id(album, a)).ToList();

    /// <summary>Name and artist both have to agree, so that albums of one name stay apart. Disc numbers do not count.</summary>
    private static string Id(string album, string artist) => SearchText.Normalize(AlbumFolderSplit.WithoutDisc(album)) + "\n" + SearchText.Normalize(artist);
}

/// <summary>The songs of one album in the queue.</summary>
public static class AlbumLoop
{
    /// <summary>
    /// The positions of the album of the song at <paramref name="index"/>, in order and including itself. Of several albums it is the one
    /// with the most songs in a row around it, then the one with the most songs in the queue.
    /// </summary>
    public static List<int> Members(int index, IReadOnlyList<IReadOnlyList<string>> albums)
    {
        var best = (Members: new List<int> { index }, Adjacent: 1);
        foreach (var id in albums[index])
        {
            var members = Enumerable.Range(0, albums.Count).Where(i => albums[i].Contains(id)).ToList();
            int first = index, last = index;
            while (first > 0 && albums[first - 1].Contains(id)) first--;
            while (last + 1 < albums.Count && albums[last + 1].Contains(id)) last++;
            var adjacent = last - first + 1;
            if ((adjacent, members.Count).CompareTo((best.Adjacent, best.Members.Count)) > 0) best = (members, adjacent);
        }
        return best.Members;
    }

    /// <summary>The one after <paramref name="index"/>; after the last it is the first again.</summary>
    public static int Next(int index, IReadOnlyList<int> members)
    {
        foreach (var m in members) if (m > index) return m;
        return members.Count > 0 ? members[0] : index;
    }
}
