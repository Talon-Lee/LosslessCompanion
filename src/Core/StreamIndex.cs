namespace LosslessCompanion;

/// <summary>Artists and albums of the Apple Music library. Names are normalised once, because the search page asks with every key.</summary>
public sealed class StreamIndex
{
    public sealed class Artist(string key, string name)
    {
        public string Key => key;
        public string Name => name;
        public List<MusicEntry> Entries { get; } = [];
    }

    private readonly Dictionary<string, Artist> artists = new(StringComparer.Ordinal);
    private readonly Dictionary<string, string> keysByName = new(StringComparer.Ordinal), localNames = new(StringComparer.Ordinal);
    private readonly Dictionary<string, List<string>> keysByLocalName = new(StringComparer.Ordinal);
    private readonly List<(string Key, string Name)> localKeys = [];
    private readonly List<(string Key, MusicAlbum Album)> albumKeys = [];
    /// <summary>Credited only on albums of the library. Apart from the others, so that search results stay as they were.</summary>
    private readonly Dictionary<string, Artist> libraryOnly = new(StringComparer.Ordinal);
    private readonly Dictionary<string, List<MusicAlbum>> libraryAlbumsByKey = new(StringComparer.Ordinal), libraryAlbumsByLocalName = new(StringComparer.Ordinal);
    /// <summary>"Various artists" is not an artist.</summary>
    private static readonly HashSet<string> Generic = ["群星", "variousartists", "various", "va", "合辑", "オムニバス", "unknownartist", "unknown", "未知歌手"];

    private static string Key(string s) => SearchText.Normalize(s).Trim();

    public static StreamIndex Build(IEnumerable<MusicEntry> entries, IReadOnlyList<ArtistGroup> locals, IReadOnlyList<MusicAlbum> albums, IReadOnlyDictionary<string, HashSet<string>> aliases)
    {
        var index = new StreamIndex();
        var seen = new HashSet<(string, string)>();
        foreach (var e in entries)
            foreach (var name in e.AlbumArtist.Length > 0 && e.AlbumArtist != e.Artist ? new[] { e.Artist, e.AlbumArtist } : [e.Artist])
            {
                if (name.Length == 0) continue;
                if (!index.keysByName.TryGetValue(name, out var key)) index.keysByName[name] = key = Key(name);
                if (Generic.Contains(key) || !seen.Add((key, e.TrackId))) continue;
                if (!index.artists.TryGetValue(key, out var a)) index.artists[key] = a = new(key, name);
                a.Entries.Add(e);
            }

        // The normalised name first, then spellings that Apple Music and the files do not share.
        var byKey = new Dictionary<string, string>(StringComparer.Ordinal);
        var byCompact = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var a in locals)
        {
            var key = Key(a.Name);
            index.localKeys.Add((key, a.Name));
            byKey.TryAdd(key, a.Name);
            if (aliases.Count > 0) foreach (var c in TrackMatcher.ArtistSet(a.Name)) if (!c.StartsWith('~')) byCompact.TryAdd(c, a.Name);
        }
        string? LocalFor(string key, string name) => byKey.TryGetValue(key, out var local) || aliases.Count == 0 ? local :
            TrackMatcher.ArtistSet(name).SelectMany(n => aliases.TryGetValue(n, out var s) ? s : []).Select(n => byCompact.GetValueOrDefault(n)).FirstOrDefault(n => n != null);
        foreach (var a in index.artists.Values)
        {
            if (LocalFor(a.Key, a.Name) is not { } local) continue;
            index.localNames[a.Key] = local;
            if (!index.keysByLocalName.TryGetValue(local, out var list)) index.keysByLocalName[local] = list = [];
            list.Add(a.Key);
        }
        // An album belongs to everyone it credits. Without an album name it is a song that MusicRecents let stand alone.
        var credited = new HashSet<(string, string)>();
        var addedLocal = new HashSet<(string, string)>();
        var creditNames = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var album in albums)
        {
            if (album.Entries[0].Album.Length == 0) continue;
            foreach (var name in ArtistCredit.Names(album.Artist))
            {
                var key = Key(name);
                // "Various Artists" keeps its space when normalised.
                if (key.Length == 0 || Generic.Contains(key.Replace(" ", ""))) continue;
                index.keysByName[name] = key;
                creditNames.TryAdd(key, name);
                if (credited.Add((key, album.Id))) Add(index.libraryAlbumsByKey, key, album);
                if (LocalFor(key, name) is { } local && addedLocal.Add((local, album.Id))) Add(index.libraryAlbumsByLocalName, local, album);
            }
        }
        foreach (var (key, name) in creditNames)
        {
            if (index.artists.ContainsKey(key)) continue;
            var artist = index.libraryOnly[key] = new(key, name);
            artist.Entries.AddRange(ArtistAlbumOrder.Sorted(index.libraryAlbumsByKey[key], 0).SelectMany(a => a.Entries).DistinctBy(e => e.TrackId));
            if (LocalFor(key, name) is { } local) index.localNames[key] = local;
        }

        foreach (var a in albums) if (a.Title.Length > 0) index.albumKeys.Add((Key(a.Title + "\n" + a.Artist), a));
        return index;
    }

    private static void Add(Dictionary<string, List<MusicAlbum>> to, string key, MusicAlbum album)
    {
        if (!to.TryGetValue(key, out var list)) to[key] = list = [];
        list.Add(album);
    }

    private string KeyFor(string name) => keysByName.TryGetValue(name, out var k) ? k : Key(name);
    public Artist? Named(string name) => KeyFor(name) is var k && artists.TryGetValue(k, out var a) ? a : libraryOnly.GetValueOrDefault(k);
    /// <summary>Albums of the Apple Music library under a local artist's name.</summary>
    public IReadOnlyList<MusicAlbum> LibraryAlbums(string localArtist) => libraryAlbumsByLocalName.GetValueOrDefault(localArtist) ?? [];
    public IReadOnlyList<MusicAlbum> LibraryAlbumsOf(string streamArtist) => libraryAlbumsByKey.GetValueOrDefault(KeyFor(streamArtist)) ?? [];
    public string? LocalName(Artist a) => localNames.GetValueOrDefault(a.Key);

    /// <summary>Songs of a local artist that exist only in Apple Music, under any spelling of the name.</summary>
    public List<MusicEntry> StreamOnly(string localArtist, Func<MusicEntry, bool> hasFile)
    {
        var seen = new HashSet<string>(StringComparer.Ordinal);
        return keysByLocalName.TryGetValue(localArtist, out var keys) ? keys.SelectMany(k => artists[k].Entries).Where(e => !hasFile(e) && seen.Add(e.TrackId)).ToList() : [];
    }

    public List<string> LocalArtists(string[] words, int limit) => words.Length == 0 ? [] :
        PrefixFirst(localKeys.Where(k => words.All(w => k.Key.Contains(w, StringComparison.Ordinal))), words, k => k.Key).Take(limit).Select(k => k.Name).ToList();
    public List<Artist> Artists(string[] words, int limit) => words.Length == 0 ? [] :
        PrefixFirst(artists.Values.Where(a => words.All(w => a.Key.Contains(w, StringComparison.Ordinal))).OrderByDescending(a => a.Entries.Count).ThenBy(a => a.Name, StringComparer.Ordinal), words, a => a.Key).Take(limit).ToList();
    public List<MusicAlbum> Albums(string[] words, int limit) => words.Length == 0 ? [] : albumKeys.Where(a => words.All(w => a.Key.Contains(w, StringComparison.Ordinal))).Take(limit).Select(a => a.Album).ToList();

    private static IEnumerable<T> PrefixFirst<T>(IEnumerable<T> values, string[] words, Func<T, string> key)
    {
        var list = values.ToList();
        return list.Where(v => key(v).StartsWith(words[0], StringComparison.Ordinal)).Concat(list.Where(v => !key(v).StartsWith(words[0], StringComparison.Ordinal)));
    }
}

/// <summary>The order of albums on an artist page: 0 newest first, 1 oldest first, 2 by name. Unknown years come last.</summary>
public static class ArtistAlbumOrder
{
    public static List<T> Sorted<T>(IEnumerable<T> albums, int order, Func<T, int> year, Func<T, string> title) => (order switch
    {
        0 => albums.OrderBy(a => year(a) == 0).ThenByDescending(year),
        1 => albums.OrderBy(a => year(a) == 0).ThenBy(year),
        _ => albums.OrderBy(_ => 0),
    }).ThenBy(title, NaturalOrder.Shared).ToList();

    public static List<MusicAlbum> Sorted(IEnumerable<MusicAlbum> albums, int order) => Sorted(albums, order, a => a.Year, a => a.Title);

    public static IEnumerable<MusicAlbum> Matching(IEnumerable<MusicAlbum> albums, string[] words) => words.Length == 0 ? albums :
        albums.Where(a => SearchText.Normalize(a.Title + "\n" + a.Artist) is var k && words.All(w => k.Contains(w, StringComparison.Ordinal)));
}

/// <summary>The albums of an Apple Music artist in three groups, no album twice.</summary>
public sealed class StreamArtistAlbums
{
    /// <summary>Songs of one album that is not among the artist's own.</summary>
    public sealed record Bucket(string Title, MusicAlbum? Album, List<MusicEntry> Entries)
    {
        public int Year => Entries.Max(e => e.Year);
    }

    public List<MusicAlbum> Library { get; }
    /// <summary>In the library under someone else's name, such as compilations and guest spots.</summary>
    public List<Bucket> Others { get; }
    /// <summary>Not in the library: the songs are only in playlists.</summary>
    public List<Bucket> PlaylistOnly { get; }
    /// <summary>For the header, the song list and Play, so that they cover what the albums show.</summary>
    public List<MusicEntry> Songs { get; }
    public int Count => Library.Count + Others.Count + PlaylistOnly.Count;

    /// <param name="albumOf">The library album of a song by its id, null when the song is not in the library.</param>
    public StreamArtistAlbums(IReadOnlyList<MusicEntry> entries, IReadOnlyList<MusicAlbum> library, Func<string, MusicAlbum?> albumOf, Func<string, bool> inPlaylist)
    {
        Library = ArtistAlbumOrder.Sorted(library, 0);
        // A curated playlist has another id for the same song; title and album tell that it is the same.
        static string Same(MusicEntry e) => SearchText.Normalize(e.Album + "\n" + e.Title);
        var outside = entries.Where(e => albumOf(e.TrackId) == null).Select(Same).ToHashSet(StringComparer.Ordinal);
        var listed = entries.Where(e => inPlaylist(e.TrackId))
            .Concat(Library.SelectMany(a => a.Entries).Where(e => !outside.Contains(Same(e))))
            .Concat(entries.Where(e => albumOf(e.TrackId) == null || !outside.Contains(Same(e))));
        Songs = listed.DistinctBy(e => e.TrackId).ToList();

        var ids = library.Select(a => a.Id).ToHashSet(StringComparer.Ordinal);
        var titles = library.Select(a => SearchText.Normalize(a.Title)).ToHashSet(StringComparer.Ordinal);
        var buckets = entries.Where(e => e.Album.Length > 0)
            .GroupBy(e => albumOf(e.TrackId) is { } a ? (true, a.Id) : (false, e.Album))
            .Select(g => (Songs: g.ToList(), Album: albumOf(g.First().TrackId)))
            .Where(g => g.Album != null ? !ids.Contains(g.Album.Id) : !titles.Contains(SearchText.Normalize(g.Songs[0].Album)))
            .Select(g => new Bucket(g.Album?.Title ?? g.Songs[0].Album, g.Album, g.Songs))
            .OrderByDescending(b => b.Year).ThenBy(b => b.Title, NaturalOrder.Shared).ToList();
        Others = buckets.Where(b => b.Album != null).ToList();
        PlaylistOnly = buckets.Where(b => b.Album == null).ToList();
    }
}

/// <summary>The library made ready for comparing. It depends on the files only, so it serves one song after another.</summary>
public sealed class LocalMatchIndex(IReadOnlyList<LibraryTrack> tracks)
{
    public sealed record Item(LibraryTrack Track, MatchSubject Subject, string Location);
    /// <summary>In the order of File Explorer.</summary>
    public IReadOnlyList<Item> Items { get; } = tracks.OrderBy(t => t.Path, NaturalOrder.Shared).AsParallel().AsOrdered()
        .Select(t => new Item(t, new MatchSubject(t), FileLocation.SearchKey(t.Path))).ToList();
}

/// <summary>Every file that may be this Apple Music song, for choosing one by hand.</summary>
public sealed class LocalMatchCandidates
{
    public sealed record Candidate(LibraryTrack Track, MatchEvaluation Evaluation);
    private sealed record Scored(LocalMatchIndex.Item Item, Candidate Candidate, double Difference);

    private readonly List<Scored> ranked, located;

    /// <param name="aliases">Other spellings of the artist that the files use.</param>
    public LocalMatchCandidates(MusicEntry entry, LocalMatchIndex index, IReadOnlyDictionary<string, HashSet<string>>? aliases = null)
    {
        var subject = new MatchSubject(entry, aliases ?? TrackMatcher.NoAliases);
        located = index.Items.Select(i => new Scored(i, new(i.Track, MatchSuggester.Evaluate(subject, i.Subject)), Math.Abs(i.Track.Duration - entry.Duration))).ToList();
        // A stable sort: equals stay in the order of their place.
        ranked = located.OrderByDescending(s => s.Candidate.Evaluation.Score).ThenByDescending(s => s.Candidate.Evaluation.Has(MatchReasonKind.SameArtist)).ThenBy(s => s.Difference).ToList();
    }

    /// <summary>Before anything is typed: title or artist agrees, or else album and length.</summary>
    public List<Candidate> Suggestions(int limit = 50) => ranked.Select(s => s.Candidate).Where(c => c.Evaluation.Score >= MatchSuggester.MinimumScore ||
        c.Evaluation.Has(MatchReasonKind.SameTitle) || c.Evaluation.Has(MatchReasonKind.SimilarTitle) || c.Evaluation.Has(MatchReasonKind.SameArtist)).Take(limit).ToList();

    /// <summary>Title, artist, album or file name holds every word.</summary>
    public List<Candidate> Search(string query, int limit = 50)
    {
        var words = SearchText.Tokens(query);
        return words.Length == 0 ? Suggestions(limit)
            : ranked.Where(s => words.All(w => s.Item.Track.SearchKey.Contains(w, StringComparison.Ordinal))).Take(limit).Select(s => s.Candidate).ToList();
    }

    /// <summary>Files at this place. Likely ones first, the others by place, so that a folder stays together.</summary>
    public List<Candidate> Search(FileLocation location, int limit = 200)
    {
        var found = located.Where(s => location.Matches(s.Item.Track.Path, s.Item.Location)).Select(s => s.Candidate).ToList();
        return found.Where(c => c.Evaluation.IsLikely).Concat(found.Where(c => !c.Evaluation.IsLikely)).Take(limit).ToList();
    }

    public List<Candidate> Files(IReadOnlySet<string> folders, int limit = 200) =>
        located.Where(s => folders.Contains(s.Item.Track.Folder)).Take(limit).Select(s => s.Candidate).ToList();
}

/// <summary>A place typed by the user: a pasted path, or a few words of folder and file names.</summary>
public sealed class FileLocation
{
    /// <summary>The start of a path, which may stop at a folder or half way through a name.</summary>
    public string? PathStart { get; private init; }
    public IReadOnlyList<string> Words { get; private init; } = [];

    /// <summary>Takes "Copy as path" with its quotes, ~, file:// addresses and either kind of slash.</summary>
    public static FileLocation? Parse(string text, string? home = null)
    {
        text = text.Trim();
        if (text.Length >= 2 && text[0] is '"' or '\'' && text[^1] == text[0]) text = text[1..^1];
        if (text.Length == 0) return null;
        if (text.StartsWith("file://", StringComparison.OrdinalIgnoreCase))
            return Uri.TryCreate(text, UriKind.Absolute, out var url) && url.IsFile ? new() { PathStart = PathKey(url.LocalPath) } : null;
        if (text == "~" || text.StartsWith("~/", StringComparison.Ordinal) || text.StartsWith("~\\", StringComparison.Ordinal))
            text = (home ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)) + text[1..];
        if (text[0] is '/' or '\\' || (text.Length > 2 && char.IsAsciiLetter(text[0]) && text[1] == ':' && text[2] is '/' or '\\')) return new() { PathStart = PathKey(text) };
        var words = SearchKey(text).Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).SelectMany(w => w.Split('/', StringSplitOptions.RemoveEmptyEntries)).ToList();
        return words.Count == 0 ? null : new() { Words = words };
    }

    /// <param name="key"><see cref="SearchKey"/> of the path, made once for the whole library.</param>
    public bool Matches(string path, string key) => PathStart is { } start ? PathKey(path).StartsWith(start, StringComparison.Ordinal) : Words.All(w => key.Contains(w, StringComparison.Ordinal));

    public static string SearchKey(string path) => SearchText.Normalize(path.Replace('\\', '/'));
    // The file system ignores case, and combined letters are written in two ways.
    private static string PathKey(string path) => path.Replace('\\', '/').Normalize(System.Text.NormalizationForm.FormC).ToLowerInvariant();

    /// <summary>For showing: without the music folder in front, so that the part that differs is seen.</summary>
    public static string DisplayPath(string path, IEnumerable<string> folders)
    {
        var prefix = folders.Where(f => Paths.IsInside(path, f)).Select(Paths.Prefix).MaxBy(p => p.Length);
        return prefix == null ? path : path[prefix.Length..];
    }
}
