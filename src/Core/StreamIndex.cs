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

/// <summary>The files that may be this Apple Music song, for choosing one by hand.</summary>
public static class LocalMatchCandidates
{
    public sealed record Candidate(LibraryTrack Track, MatchEvaluation Evaluation);

    /// <summary>With no query: only files that look like the song. With words: all files with these words in tags or path. A path: the files below it.</summary>
    public static List<Candidate> Find(MusicEntry entry, IReadOnlyList<LibraryTrack> tracks, IReadOnlyDictionary<string, HashSet<string>> aliases, string query, int limit = 60)
    {
        var subject = new MatchSubject(entry, aliases);
        query = query.Trim().Trim('"');
        IEnumerable<LibraryTrack> pool = tracks;
        var suggests = query.Length == 0;
        if (!suggests)
        {
            if (query.Contains('\\') || query.Contains('/'))
            {
                var part = query.Replace('/', Path.DirectorySeparatorChar);
                pool = tracks.Where(t => t.Path.Contains(part, StringComparison.OrdinalIgnoreCase));
            }
            else
            {
                var words = SearchText.Tokens(query);
                if (words.Length == 0) return [];
                pool = tracks.Where(t => words.All(w => t.SearchKey.Contains(w, StringComparison.Ordinal) || t.Path.Contains(w, StringComparison.OrdinalIgnoreCase)));
            }
        }
        return pool.AsParallel().Select(t => new Candidate(t, MatchSuggester.Evaluate(subject, new(t))))
            .Where(c => !suggests || c.Evaluation.Score >= MatchSuggester.MinimumScore || c.Evaluation.Has(MatchReasonKind.SameTitle) || c.Evaluation.Has(MatchReasonKind.SimilarTitle))
            .OrderByDescending(c => c.Evaluation.Score).ThenByDescending(c => c.Evaluation.Has(MatchReasonKind.SameArtist))
            .ThenBy(c => Math.Abs(c.Track.Duration - entry.Duration)).ThenBy(c => c.Track.Path, StringComparer.Ordinal).Take(limit).ToList();
    }
}
