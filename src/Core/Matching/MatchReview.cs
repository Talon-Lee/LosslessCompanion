using System.Text.Json.Serialization;

namespace LosslessCompanion;

/// <summary>Keeps the song's text too: a playlist can carry another id for the same song than the library does.</summary>
// With two constructors the reader has to be told which one is for the file, or no saved link can be read back.
[method: JsonConstructor]
public sealed record ManualLink(string Path, string TrackId, string Title, string Artist, string Album, double Duration)
{
    public ManualLink(LibraryTrack t, MusicEntry e) : this(t.Path, e.TrackId, e.Title, e.Artist, e.Album, e.Duration) { }
    public static string SongKey(string title, string artist, string album) => SearchText.Normalize($"{title}\n{artist}\n{album}");
}

public sealed record FileMove(string From, string To);

/// <summary>What the user decided. Never changed in place, so the matching thread can keep reading an older one.</summary>
public sealed class MatchDecisions
{
    public Dictionary<string, ManualLink> Links { get; init; } = new(Paths.Comparer);
    public HashSet<string> LocalOnly { get; init; } = new(Paths.Comparer);
    [JsonIgnore] public bool IsEmpty => Links.Count == 0 && LocalOnly.Count == 0;

    private MatchDecisions Copy() => new() { Links = new(Links, Paths.Comparer), LocalOnly = new(LocalOnly, Paths.Comparer) };

    /// <summary>One song has one file; the latest decision replaces the earlier one.</summary>
    public MatchDecisions Link(IEnumerable<(LibraryTrack Track, MusicEntry Entry)> pairs)
    {
        var d = Copy();
        foreach (var (track, entry) in pairs)
        {
            foreach (var old in d.Links.Where(l => l.Value.TrackId == entry.TrackId).Select(l => l.Key).ToList()) d.Links.Remove(old);
            d.Links[track.Path] = new(track, entry);
            d.LocalOnly.Remove(track.Path);
        }
        return d;
    }

    public MatchDecisions MarkLocalOnly(IEnumerable<string> paths)
    {
        var d = Copy();
        foreach (var p in paths) { d.Links.Remove(p); d.LocalOnly.Add(p); }
        return d;
    }

    public MatchDecisions Undo(IEnumerable<string> paths)
    {
        var d = Copy();
        foreach (var p in paths) { d.Links.Remove(p); d.LocalOnly.Remove(p); }
        return d;
    }

    public MatchDecisions Apply(IEnumerable<FileMove> moves)
    {
        var d = Copy();
        foreach (var m in moves)
        {
            if (d.Links.Remove(m.From, out var link)) d.Links[m.To] = link with { Path = m.To };
            if (d.LocalOnly.Remove(m.From)) d.LocalOnly.Add(m.To);
        }
        return d;
    }
}

public sealed class MatchReviewStore(string file)
{
    public MatchDecisions Decisions { get; private set; } = Load(file);
    public event Action? Changed;

    private static MatchDecisions Load(string file)
    {
        var d = Store.Read<MatchDecisions>(file) ?? new();
        // The reader makes plain dictionaries; paths need the file system's idea of equality.
        return new() { Links = new(d.Links?.Where(l => l.Value != null) ?? [], Paths.Comparer), LocalOnly = new(d.LocalOnly?.OfType<string>() ?? [], Paths.Comparer) };
    }

    private void Set(MatchDecisions d) { Decisions = d; Store.TryWrite(file, d); Changed?.Invoke(); }
    public void Link(params (LibraryTrack Track, MusicEntry Entry)[] pairs) => Set(Decisions.Link(pairs));
    public void MarkLocalOnly(IEnumerable<string> paths) => Set(Decisions.MarkLocalOnly(paths));
    public void Undo(params string[] paths) => Set(Decisions.Undo(paths));
    public void Apply(IEnumerable<FileMove> moves) => Set(Decisions.Apply(moves));
    public void ClearAll() => Set(new());
}

public sealed class MatchResolution
{
    /// <summary>By the id of the song in Apple Music.</summary>
    public Dictionary<string, LocalMatch> Matches { get; init; } = new(StringComparer.Ordinal);
    /// <summary>The song in Apple Music, by the path of the local file.</summary>
    public Dictionary<string, MusicEntry> Apple { get; init; } = new(Paths.Comparer);
    public HashSet<string> Favorites { get; init; } = new(Paths.Comparer);
    /// <summary>Learnt while matching: how Apple Music writes an artist → how the files do.</summary>
    public Dictionary<string, HashSet<string>> Aliases { get; init; } = new(StringComparer.Ordinal);
}

public static class MatchResolver
{
    /// <summary>Links made by hand win. A link to a file that is gone does nothing and the song keeps streaming.</summary>
    public static MatchResolution Resolve(IReadOnlyList<LibraryTrack> tracks, IReadOnlyList<MusicEntry> entries, MatchDecisions decisions)
    {
        var matcher = new TrackMatcher(tracks);
        var linkedById = new Dictionary<string, ManualLink>(StringComparer.Ordinal);
        var linkedBySong = new Dictionary<string, ManualLink>(StringComparer.Ordinal);
        foreach (var l in decisions.Links.Values) { linkedById.TryAdd(l.TrackId, l); linkedBySong.TryAdd(ManualLink.SongKey(l.Title, l.Artist, l.Album), l); }
        var byPath = new Dictionary<string, LibraryTrack>(Paths.Comparer);
        var filesOfLibrary = entries.Any(e => e.FilePath != null);
        if (decisions.Links.Count > 0 || filesOfLibrary) foreach (var t in tracks) byPath.TryAdd(t.Path, t);

        var matches = new Dictionary<string, LocalMatch>(StringComparer.Ordinal);
        foreach (var e in entries)
        {
            if (decisions.Links.Count > 0 && (linkedById.GetValueOrDefault(e.TrackId) ?? linkedBySong.GetValueOrDefault(ManualLink.SongKey(e.Title, e.Artist, e.Album))) is { } link
                && byPath.TryGetValue(link.Path, out var linked)) matches[e.TrackId] = new(linked, MatchConfidence.Manual);
            // The library itself says which file this is.
            else if (e.FilePath != null && byPath.TryGetValue(e.FilePath, out var own)) matches[e.TrackId] = new(own, MatchConfidence.Exact);
            else if (matcher.Match(e) is { } m) matches[e.TrackId] = m;
        }

        // Matched songs reveal other names of an artist, André Rieu is 安德烈・瑞歐. With those, look once more.
        var byId = new Dictionary<string, MusicEntry>(StringComparer.Ordinal);
        foreach (var e in entries) byId.TryAdd(e.TrackId, e);
        var aliases = ArtistAliases.Learn(matches.Select(m => (byId[m.Key], m.Value.Track)));
        if (aliases.Count > 0)
            foreach (var e in entries) if (!matches.ContainsKey(e.TrackId) && matcher.Match(e, aliases) is { } m) matches[e.TrackId] = m;

        void Add(Dictionary<string, LibraryTrack> found) { foreach (var (id, t) in found) matches.TryAdd(id, new(t, MatchConfidence.Strong)); }

        // Albums where several songs agree: the rest follows the same order.
        var albums = new LinkedAlbums(tracks, entries, matches);
        foreach (var (id, t) in albums.Matches(tracks, entries, matches, decisions.LocalOnly)) matches[id] = new(t, MatchConfidence.Strong);
        Add(new MatchFallback(tracks, entries, matcher, aliases).Matches([.. matches.Keys], matches.Values.Select(m => m.Track.Path).ToHashSet(Paths.Comparer)));
        Add(SameRecording.Matches(entries, matches));
        SharedFiles.Separate(matches, entries);
        AlbumCoherence.Settle(matches, entries, matcher, aliases);

        var r = new MatchResolution { Matches = matches, Aliases = aliases };
        foreach (var e in entries)
        {
            if (!matches.TryGetValue(e.TrackId, out var m)) continue;
            // The single and the album version share a file: the one on the same album stands for it.
            if (!r.Apple.TryGetValue(m.Track.Path, out var current) || !matches.TryGetValue(current.TrackId, out var known) || known.Confidence < m.Confidence) r.Apple[m.Track.Path] = e;
            if (e.IsFavorite) r.Favorites.Add(m.Track.Path);
        }
        return r;
    }

    /// <summary>Second copies of a song: matching picks one, and the other does not lack a counterpart. Copy → the one in use.</summary>
    public static Dictionary<string, LibraryTrack> Duplicates(IEnumerable<LibraryTrack> tracks, IReadOnlyDictionary<string, int> scores, MatchSuggester suggester,
        IReadOnlyDictionary<string, LocalMatch> matches)
    {
        var result = new Dictionary<string, LibraryTrack>(Paths.Comparer);
        foreach (var t in tracks)
        {
            if (scores.GetValueOrDefault(t.Path) < MatchSuggester.LikelyScore) continue;
            if (suggester.Suggestions(t, 1).FirstOrDefault() is not { } best || !(best.IsCertain || best.IsSameSong)) continue;
            if (matches.TryGetValue(best.Entry.TrackId, out var kept) && !kept.Track.Equals(t)) result[t.Path] = kept.Track;
        }
        return result;
    }

    /// <summary>Files with nothing like them in Apple Music, plus those the user marked. Without a library nothing can be said.</summary>
    public static List<LibraryTrack> LocalOnly(IEnumerable<LibraryTrack> tracks, IReadOnlyDictionary<string, int> scores, IReadOnlyDictionary<string, LibraryTrack> duplicates,
        MatchDecisions decisions, bool hasMusicLibrary) => tracks.Where(t => decisions.LocalOnly.Contains(t.Path) ||
            (hasMusicLibrary && !duplicates.ContainsKey(t.Path) && scores.GetValueOrDefault(t.Path) < MatchSuggester.MinimumScore)).ToList();
}

public enum MatchReasonKind { SameTitle, SimilarTitle, SameArtist, SameAlbum, SameTrackNumber, SameLength, LengthDifference, OtherVersion }

public readonly record struct MatchReason(MatchReasonKind Kind, int Seconds = 0)
{
    public string Text => Kind switch
    {
        MatchReasonKind.SameTitle => L.T("歌名相同"),
        MatchReasonKind.SimilarTitle => L.T("歌名相近"),
        MatchReasonKind.SameArtist => L.T("歌手相同"),
        MatchReasonKind.SameAlbum => L.T("專輯相同"),
        MatchReasonKind.SameTrackNumber => L.T("音軌相同"),
        MatchReasonKind.SameLength => L.T("長度相同"),
        MatchReasonKind.LengthDifference => L.T("長度差 {0} 秒", Seconds),
        _ => L.T("版本可能不同"),
    };
    public static string Summary(IEnumerable<MatchReason> reasons) => string.Join(L.T("、"), reasons.Select(r => r.Text));
}

public sealed record MatchEvaluation(int Score, List<MatchReason> Reasons, bool IsSameVersion, bool IsSameSong)
{
    public bool IsLikely => IsSameVersion && Score >= MatchSuggester.LikelyScore;
    public bool Has(MatchReasonKind kind) => Reasons.Any(r => r.Kind == kind);
}

public sealed record MatchSuggestion(MusicEntry Entry, MatchEvaluation Evaluation)
{
    public int Score => Evaluation.Score;
    /// <summary>Another version, whatever its score, is for the user to decide.</summary>
    public bool IsLikely => Evaluation.IsLikely;
    public bool IsCertain => Evaluation.IsSameVersion && Score >= MatchSuggester.CertainScore;
    public bool IsSameSong => Evaluation.IsSameSong;
}

/// <summary>What is compared, in one form for files and songs so that both directions share the scoring.</summary>
public sealed class MatchSubject
{
    public readonly TitleFingerprint Fingerprint;
    public readonly HashSet<string> Artists;
    public readonly string Album;
    public readonly double Duration;
    public readonly int TrackNumber;
    public readonly string[] TitleKeys;

    private MatchSubject(TitleFingerprint f, HashSet<string> artists, string album, double duration, int number)
    {
        (Fingerprint, Artists, Album, Duration, TrackNumber) = (f, artists, album, duration, number);
        var keys = new List<string> { f.Core };
        if (f.Movement != null) keys.Add(f.Movement);
        if (f.Romanized != null) keys.Add("~" + f.Romanized.Key);
        TitleKeys = [.. keys];
    }

    public MatchSubject(LibraryTrack t) : this(TitleFingerprint.Of(t.Title), TrackMatcher.Artists(t), TrackMatcher.AlbumKey(t.Album), t.Duration, t.TrackNumber) { }
    public MatchSubject(MusicEntry e, IReadOnlyDictionary<string, HashSet<string>> aliases)
        : this(TitleFingerprint.Of(e.Title), TrackMatcher.Artists(e, aliases), TrackMatcher.AlbumKey(e.Album), e.Duration, e.TrackNumber) { }
}

/// <summary>Finds what matching was not sure about: same title but another length or artist, or a translated title with the same album and length.</summary>
public sealed class MatchSuggester
{
    public const int MinimumScore = 40, LikelyScore = 75, CertainScore = 100;
    private const double CloseLength = 6, DistantLength = 20, SimilarTitle = 0.5;

    private readonly (MusicEntry Entry, MatchSubject Subject, string SearchKey)[] candidates;
    private readonly Dictionary<string, List<int>> byTitle = new(StringComparer.Ordinal), byArtist = new(StringComparer.Ordinal), byAlbum = new(StringComparer.Ordinal);

    public MatchSuggester(IEnumerable<MusicEntry>? entries = null, IReadOnlyDictionary<string, HashSet<string>>? aliases = null)
    {
        aliases ??= TrackMatcher.NoAliases;
        candidates = (entries ?? []).Select(e => (e, new MatchSubject(e, aliases), SearchText.Normalize($"{e.Title}\n{e.Artist}\n{e.Album}"))).ToArray();
        static void Add(Dictionary<string, List<int>> d, string key, int i) { if (!d.TryGetValue(key, out var l)) d[key] = l = []; l.Add(i); }
        for (var i = 0; i < candidates.Length; i++)
        {
            var s = candidates[i].Subject;
            foreach (var k in s.TitleKeys) Add(byTitle, k, i);
            foreach (var a in s.Artists) Add(byArtist, a, i);
            if (s.Album.Length > 0) Add(byAlbum, s.Album, i);
        }
    }

    public List<MatchSuggestion> Suggestions(LibraryTrack track, int limit = 8)
    {
        var s = new MatchSubject(track);
        var pool = new HashSet<int>();
        foreach (var k in s.TitleKeys) if (byTitle.TryGetValue(k, out var l)) pool.UnionWith(l);
        if (byAlbum.TryGetValue(s.Album, out var al)) pool.UnionWith(al);
        foreach (var a in s.Artists) if (byArtist.TryGetValue(a, out var l)) pool.UnionWith(l);
        return Ranked(pool.Select(i => new MatchSuggestion(candidates[i].Entry, Evaluate(candidates[i].Subject, s))).Where(m => m.Score >= MinimumScore), limit);
    }

    /// <summary>No threshold: what the user typed is what they want to see.</summary>
    public List<MatchSuggestion> Search(string query, LibraryTrack track, int limit = 40)
    {
        var words = SearchText.Tokens(query);
        if (words.Length == 0) return [];
        var s = new MatchSubject(track);
        return Ranked(candidates.Where(c => words.All(w => c.SearchKey.Contains(w, StringComparison.Ordinal))).Select(c => new MatchSuggestion(c.Entry, Evaluate(c.Subject, s))), limit);
    }

    public int? BestScore(LibraryTrack track) => Suggestions(track, 1).FirstOrDefault()?.Score;

    private static List<MatchSuggestion> Ranked(IEnumerable<MatchSuggestion> list, int limit) =>
        list.OrderByDescending(m => m.Score).ThenBy(m => m.Entry.Title, NaturalOrder.Shared).Take(limit).ToList();

    public static MatchEvaluation Evaluate(MatchSubject apple, MatchSubject local)
    {
        var score = 0;
        var reasons = new List<MatchReason>(5);
        void Add(int points, MatchReasonKind kind, int seconds = 0) { score += points; reasons.Add(new(kind, seconds)); }

        var sameTitle = apple.TitleKeys.Any(local.TitleKeys.Contains);
        var similarTitle = !sameTitle && TitleSimilarity.Dice(apple.Fingerprint.Core, local.Fingerprint.Core) >= SimilarTitle;
        if (sameTitle) Add(50, MatchReasonKind.SameTitle);
        else if (similarTitle) Add(25, MatchReasonKind.SimilarTitle);
        var sameArtist = TrackMatcher.Overlaps(apple.Artists, local.Artists);
        if (sameArtist) Add(25, MatchReasonKind.SameArtist);
        if (apple.Album.Length > 0 && TrackMatcher.SameAlbum(apple.Album, local.Album))
        {
            Add(15, MatchReasonKind.SameAlbum);
            if (local.TrackNumber > 0 && apple.TrackNumber == local.TrackNumber) Add(10, MatchReasonKind.SameTrackNumber);
        }
        // Apple Music does not know every length, and then there is no difference to speak of.
        double? difference = apple.Duration > 0 ? Math.Abs(apple.Duration - local.Duration) : null;
        if (difference is { } d)
        {
            if (d <= TrackMatcher.DurationTolerance) Add(10, MatchReasonKind.SameLength);
            else if (d <= CloseLength) Add(5, MatchReasonKind.LengthDifference, (int)Math.Round(d));
            else if (d > DistantLength) Add(-15, MatchReasonKind.LengthDifference, (int)Math.Round(d));
        }
        var sameVersion = apple.Fingerprint.Versions.Equals(local.Fingerprint.Versions) && apple.Fingerprint.Details.Equals(local.Fingerprint.Details);
        if (!sameVersion) Add(-10, MatchReasonKind.OtherVersion);
        // Only artist and album agree: another song on the same album, not a candidate.
        if (!sameTitle && !similarTitle && (difference ?? 0) > CloseLength) score = Math.Min(score, MinimumScore - 1);
        return new(score, reasons, sameVersion, sameTitle && sameArtist && sameVersion && (difference ?? double.PositiveInfinity) <= TrackMatcher.DurationTolerance);
    }
}

/// <summary>Every decision rebuilds the index, but the scores depend only on the library and the tags. Use from one thread.</summary>
public sealed class MatchSuggestionCache
{
    public MatchSuggester Suggester { get; private set; } = new();
    private IReadOnlyList<MusicEntry>? entries;
    private IReadOnlyList<LibraryTrack>? tracks;
    private string aliasKey = "";
    private readonly Dictionary<string, int?> scores = new(Paths.Comparer);

    public void Update(IReadOnlyList<MusicEntry> newEntries, IReadOnlyList<LibraryTrack> newTracks, IReadOnlyDictionary<string, HashSet<string>> aliases)
    {
        var key = string.Join('\n', aliases.OrderBy(a => a.Key, StringComparer.Ordinal).Select(a => a.Key + "=" + string.Join(',', a.Value.Order(StringComparer.Ordinal))));
        if (!ReferenceEquals(entries, newEntries) || key != aliasKey)
        {
            (entries, aliasKey) = (newEntries, key);
            Suggester = new(newEntries, aliases);
            scores.Clear();
        }
        if (!ReferenceEquals(tracks, newTracks)) { tracks = newTracks; scores.Clear(); }
    }

    public Dictionary<string, int> Scores(IReadOnlyList<LibraryTrack> list)
    {
        var missing = list.Where(t => !scores.ContainsKey(t.Path)).ToList();
        var found = new int?[missing.Count];
        Parallel.For(0, missing.Count, i => found[i] = Suggester.BestScore(missing[i]));
        for (var i = 0; i < found.Length; i++) scores[missing[i].Path] = found[i];
        var result = new Dictionary<string, int>(Paths.Comparer);
        foreach (var t in list) if (scores[t.Path] is { } s) result[t.Path] = s;
        return result;
    }
}

public static class TitleSimilarity
{
    /// <summary>Dice coefficient of the letter pairs; word order and a few letters matter little.</summary>
    public static double Dice(string a, string b)
    {
        if (a.Length < 2 || b.Length < 2) return 0;
        var left = Pairs(a);
        var right = Pairs(b);
        return 2.0 * left.Count(right.Contains) / (left.Count + right.Count);
    }

    private static HashSet<int> Pairs(string s)
    {
        var set = new HashSet<int>(s.Length);
        for (var i = 0; i + 1 < s.Length; i++) set.Add(s[i] << 16 | s[i + 1]);
        return set;
    }
}

public static class ArtistAliases
{
    public const int MinimumPairs = 2;
    private static readonly HashSet<string> Generic = ["variousartists", "various", "va", "群星", "合辑", "オムニバス", "unknownartist", "unknown"];

    /// <summary>Apple Music translates artists into the language of the interface; files usually keep the original.</summary>
    public static Dictionary<string, HashSet<string>> Learn(IEnumerable<(MusicEntry Entry, LibraryTrack Track)> pairs)
    {
        var counts = new Dictionary<string, Dictionary<string, HashSet<string>>>(StringComparer.Ordinal);
        foreach (var (entry, track) in pairs)
        {
            var apple = Names(TrackMatcher.Artists(entry));
            var local = Names(TrackMatcher.Artists(track));
            if (apple.Count == 0 || local.Count == 0 || TrackMatcher.Overlaps(apple, local)) continue;
            foreach (var a in apple) foreach (var l in local)
            {
                if (!counts.TryGetValue(a, out var others)) counts[a] = others = new(StringComparer.Ordinal);
                if (!others.TryGetValue(l, out var paths)) others[l] = paths = new(Paths.Comparer);
                paths.Add(track.Path);
            }
        }
        return counts.Select(c => (c.Key, Names: c.Value.Where(o => o.Value.Count >= MinimumPairs).Select(o => o.Key).ToHashSet(StringComparer.Ordinal)))
            .Where(c => c.Names.Count > 0).ToDictionary(c => c.Key, c => c.Names, StringComparer.Ordinal);
    }

    private static HashSet<string> Names(HashSet<string> set) => set.Where(n => n[0] != '~' && !Generic.Contains(n)).ToHashSet(StringComparer.Ordinal);
}
