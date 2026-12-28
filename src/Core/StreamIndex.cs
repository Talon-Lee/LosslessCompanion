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
        foreach (var a in index.artists.Values)
        {
            if (!byKey.TryGetValue(a.Key, out var local) && aliases.Count > 0)
                local = TrackMatcher.ArtistSet(a.Name).SelectMany(n => aliases.TryGetValue(n, out var s) ? s : []).Select(n => byCompact.GetValueOrDefault(n)).FirstOrDefault(n => n != null);
            if (local == null) continue;
            index.localNames[a.Key] = local;
            if (!index.keysByLocalName.TryGetValue(local, out var list)) index.keysByLocalName[local] = list = [];
            list.Add(a.Key);
        }
        foreach (var a in albums) if (a.Title.Length > 0) index.albumKeys.Add((Key(a.Title + "\n" + a.Artist), a));
        return index;
    }

    public Artist? Named(string name) => artists.GetValueOrDefault(keysByName.TryGetValue(name, out var k) ? k : Key(name));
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
