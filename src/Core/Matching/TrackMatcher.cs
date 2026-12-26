using System.Collections.Concurrent;
using System.Text;
using System.Text.RegularExpressions;

namespace LosslessCompanion;

public enum MatchConfidence
{
    /// <summary>Artist and length agree, or album and length.</summary>
    Strong,
    /// <summary>Title, artist, album and length all agree.</summary>
    Exact,
    /// <summary>Confirmed by the user.</summary>
    Manual,
}

public sealed record LocalMatch(LibraryTrack Track, MatchConfidence Confidence);

/// <summary>
/// Finds the lossless file for a song in Apple Music. Only text and length can be compared, so the rules are careful:
/// another version, or too little evidence, means no match. Streaming beats playing the wrong version.
/// </summary>
public sealed partial class TrackMatcher
{
    /// <summary>Streams and CDs often differ by a second or two of silence.</summary>
    public const double DurationTolerance = 2.5;
    public const double SameReleaseTolerance = 4;
    /// <summary>Title, artist, album and position all agree: a few seconds are just a longer fade into silence.</summary>
    public const double SamePositionTolerance = 8;
    /// <summary>With only the album to go by (the artist is a translated name) the length has to be closer.</summary>
    public const double AlbumOnlyTolerance = 1.5;

    private sealed record Candidate(LibraryTrack Track, TagSet Versions, TagSet Qualifiers, TagSet AlbumVersions, HashSet<string> Artists, string Album, bool IsLiveAlbum);
    private readonly record struct Found(Candidate Candidate, MatchConfidence Confidence, double Difference, bool SameQualifiers);

    private readonly Dictionary<string, List<Candidate>> byTitle = new(StringComparer.Ordinal), byMovement = new(StringComparer.Ordinal),
        byJapaneseReading = new(StringComparer.Ordinal), byLatinSpelling = new(StringComparer.Ordinal);

    private const RegexOptions O = RegexOptions.CultureInvariant;
    [GeneratedRegex(@"\s-\s(single|ep)$", O)] private static partial Regex Suffix();
    [GeneratedRegex(@"[(\[（【][^)\]）】]*[)\]）】]", O)] private static partial Regex Bracket();
    [GeneratedRegex(@"[(\[（【][^)\]）】]*(edition|bonus|deluxe|expanded|anniversary)[^)\]）】]*[)\]）】]", O)] private static partial Regex Edition();
    [GeneratedRegex(@"\blive\b|\bconcert\b|\btour\b|现场|演唱会|ライブ", O)] private static partial Regex LiveAlbum();
    [GeneratedRegex(@"(?<=[a-z])(?=[A-Z])", O)] private static partial Regex CamelCase();
    [GeneratedRegex(@"\s*(,|、|&|/|／|;|；|×|\||\sx\s|\sand\s|\sfeat\.?\s|\sft\.?\s|\swith\s|和)\s*", O)] private static partial Regex ArtistSeparators();

    public TrackMatcher(IEnumerable<LibraryTrack> tracks)
    {
        static void Add(Dictionary<string, List<Candidate>> d, string key, Candidate c)
        {
            if (!d.TryGetValue(key, out var list)) d[key] = list = [];
            list.Add(c);
        }
        foreach (var t in tracks)
        {
            var f = TitleFingerprint.Of(t.Title);
            if (f.Core.Length == 0) continue;
            var album = AlbumKey(t.Album);
            var c = new Candidate(t, f.Versions, f.Qualifiers, AlbumVersions(t.Album, album, f), Artists(t), album, IsLiveAlbum(t.Album));
            Add(byTitle, f.Core, c);
            if (f.Movement != null) Add(byMovement, f.Movement, c);
            if (f.Romanized != null) Add(f.Romanized.IsJapanese ? byJapaneseReading : byLatinSpelling, f.Romanized.Key, c);
        }
    }

    public static HashSet<string> Artists(LibraryTrack t) => Union(ArtistSet(t.Artist), ArtistSet(t.AlbumArtist ?? ""));
    public static HashSet<string> Artists(MusicEntry e) => Union(ArtistSet(e.Artist), ArtistSet(e.AlbumArtist));
    public static HashSet<string> Artists(MusicEntry e, IReadOnlyDictionary<string, HashSet<string>> aliases)
    {
        var names = Artists(e);
        if (aliases.Count == 0) return names;
        var all = new HashSet<string>(names, StringComparer.Ordinal);
        foreach (var n in names) if (aliases.TryGetValue(n, out var more)) all.UnionWith(more);
        return all;
    }

    private static HashSet<string> Union(HashSet<string> a, HashSet<string> b)
    {
        if (b.Count == 0 || b.IsSubsetOf(a)) return a;
        var u = new HashSet<string>(a, StringComparer.Ordinal);
        u.UnionWith(b);
        return u;
    }

    public static readonly IReadOnlyDictionary<string, HashSet<string>> NoAliases = new Dictionary<string, HashSet<string>>();

    public LocalMatch? Match(MusicEntry entry, IReadOnlyDictionary<string, HashSet<string>>? aliases = null)
    {
        var all = Find(entry, aliases ?? NoAliases);
        if (all.Count == 0) return null;
        var credits = Credits(entry);
        var best = all[0];
        foreach (var next in all.Skip(1)) if (IsBetter(next, best, credits)) best = next;
        return new(best.Candidate.Track, best.Confidence);
    }

    /// <summary>Other copies that are exactly as good as the chosen one, so that any of them sounds the same.</summary>
    public List<LibraryTrack> Equivalents(LocalMatch match, MusicEntry entry, IReadOnlyDictionary<string, HashSet<string>>? aliases = null)
    {
        var all = Find(entry, aliases ?? NoAliases);
        var i = all.FindIndex(f => f.Candidate.Track.Equals(match.Track));
        if (i < 0) return [match.Track];
        var chosen = all[i];
        var credits = Credits(match.Track);
        return all.Where(f =>
        {
            var t = f.Candidate.Track;
            var d = Math.Abs(t.Duration - match.Track.Duration);
            return f.Confidence == chosen.Confidence && f.SameQualifiers == chosen.SameQualifiers && d <= MatchFallback.TitleOnlyTolerance &&
                (d <= MatchFallback.IdenticalLength || Credits(t).SetEquals(credits)) && t.SampleRate == match.Track.SampleRate && t.Bits == match.Track.Bits;
        }).Select(f => f.Candidate.Track).ToList();
    }

    private static readonly List<Candidate> None = [];

    private List<Found> Find(MusicEntry entry, IReadOnlyDictionary<string, HashSet<string>> aliases)
    {
        var f = TitleFingerprint.Of(entry.Title);
        var artists = Artists(entry, aliases);
        var album = AlbumKey(entry.Album);
        var isLive = IsLiveAlbum(entry.Album);
        var albumVersions = AlbumVersions(entry.Album, album, f);

        var pools = new List<(IEnumerable<Candidate> Candidates, bool Full)>(4);
        if (byTitle.TryGetValue(f.Core, out var same)) pools.Add((same, true));
        if (f.Romanized != null && (f.Romanized.IsJapanese ? byLatinSpelling : byJapaneseReading).TryGetValue(f.Romanized.Key, out var roman)) pools.Add((roman, true));
        if (f.Movement != null) pools.Add((byTitle.GetValueOrDefault(f.Movement, None).Concat(byMovement.GetValueOrDefault(f.Movement, None)), false));
        if (byMovement.TryGetValue(f.Core, out var parts)) pools.Add((parts, false));

        var ignoresAlbumLiveness = f.Versions.Contains("live");
        foreach (var (candidates, full) in pools)
        {
            var result = new List<Found>();
            foreach (var c in candidates)
            {
                if (c.IsLiveAlbum != isLive && !ignoresAlbumLiveness) continue;
                var sameAlbum = album.Length > 0 && SameAlbum(album, c.Album);
                if (!c.Versions.Equals(f.Versions) && !c.Versions.Union(c.AlbumVersions).Equals(f.Versions.Union(albumVersions)) &&
                    !DifferOnlyByLiveTag(c.Versions, f.Versions, isLive && c.IsLiveAlbum && sameAlbum)) continue;
                var sameArtist = Overlaps(artists, c.Artists);
                var sameQualifiers = c.Qualifiers.Equals(f.Qualifiers);

                // Songs without a length (not released yet) can only go by text, so all of it has to agree.
                if (entry.Duration <= 0)
                {
                    if (full && sameArtist && sameAlbum) result.Add(new(c, MatchConfidence.Strong, 0, sameQualifiers));
                    continue;
                }
                var difference = Math.Abs(c.Track.Duration - entry.Duration);
                if (!sameAlbum && !IsSameRecording(sameQualifiers, difference)) continue;

                MatchConfidence confidence;
                if (full)
                {
                    if (sameArtist && sameAlbum && difference <= SameReleaseTolerance) confidence = MatchConfidence.Exact;
                    else if (sameArtist && difference <= DurationTolerance) confidence = MatchConfidence.Strong;
                    else if (sameAlbum && difference <= AlbumOnlyTolerance) confidence = MatchConfidence.Strong;
                    else if (sameArtist && sameAlbum && sameQualifiers && difference <= SamePositionTolerance && SamePosition(c.Track, entry)) confidence = MatchConfidence.Strong;
                    else continue;
                }
                else
                {
                    // Movements repeat (Allegro) and so do albums (The Four Seasons): artist and album both have to agree.
                    if (!sameAlbum || !sameArtist || difference > AlbumOnlyTolerance) continue;
                    if (c.Track.TrackNumber != 0 && entry.TrackNumber != 0 && c.Track.TrackNumber != entry.TrackNumber) continue;
                    confidence = MatchConfidence.Strong;
                }
                result.Add(new(c, confidence, difference, sameQualifiers));
            }
            if (result.Count > 0) return result;
        }
        return [];
    }

    /// <summary>With different words in brackets ("Song" and "Song [PROGRESS]") only the very same length means the same recording.</summary>
    public static bool IsSameRecording(bool sameQualifiers, double difference) => sameQualifiers || difference <= MatchFallback.IdenticalLength;

    private static bool SamePosition(LibraryTrack t, MusicEntry e) => t.TrackNumber > 0 && t.TrackNumber == e.TrackNumber && Math.Max(t.DiscNumber, 1) == Math.Max(e.DiscNumber, 1);

    /// <summary>The artist is a translated name and only the movement agrees: album, position and length must as well.</summary>
    public (string Key, List<LibraryTrack> Tracks)? MovementCandidates(MusicEntry entry, HashSet<string> taken)
    {
        if (entry.Duration <= 0 || entry.TrackNumber <= 0) return null;
        var f = TitleFingerprint.Of(entry.Title);
        var album = AlbumKey(entry.Album);
        if (album.Length == 0) return null;
        var pools = new List<(string Key, IEnumerable<Candidate> Candidates)>();
        if (byMovement.TryGetValue(f.Core, out var parts)) pools.Add((f.Core, parts));
        if (f.Movement != null) pools.Add((f.Movement, byTitle.GetValueOrDefault(f.Movement, None).Concat(byMovement.GetValueOrDefault(f.Movement, None))));
        var isLive = IsLiveAlbum(entry.Album);
        foreach (var (key, candidates) in pools)
        {
            var found = candidates.Where(c => c.Versions.Equals(f.Versions) && c.IsLiveAlbum == isLive && !taken.Contains(c.Track.Path) &&
                c.Track.TrackNumber == entry.TrackNumber && SameAlbum(album, c.Album) && Math.Abs(c.Track.Duration - entry.Duration) <= AlbumOnlyTolerance)
                .Select(c => c.Track).Distinct().ToList();
            if (found.Count > 0) return (key, found);
        }
        return null;
    }

    /// <summary>On one and the same live album, one side may leave out "(Live)".</summary>
    public static bool DifferOnlyByLiveTag(TagSet a, TagSet b, bool liveAlbums) => liveAlbums && a.Without("live").Equals(b.Without("live"));

    /// <summary>A single is named after its song, so the marks in the album name speak about the song.</summary>
    private static TagSet AlbumVersions(string album, string key, TitleFingerprint title) => key == title.Core ? TitleFingerprint.VersionTags(album) : TagSet.Empty;

    public List<LibraryTrack> Tracks(TitleFingerprint f, double duration, double tolerance) => byTitle.GetValueOrDefault(f.Core, None).Where(c =>
    {
        var d = Math.Abs(c.Track.Duration - duration);
        return c.Versions.Equals(f.Versions) && d <= tolerance && IsSameRecording(c.Qualifiers.Equals(f.Qualifiers), d);
    }).Select(c => c.Track).ToList();

    /// <summary>Everyone who performs, including guests named in the title.</summary>
    public static HashSet<string> Credits(MusicEntry e) => Names(ArtistSet(e.Artist), TitleFingerprint.Of(e.Title).Guests);
    public static HashSet<string> Credits(LibraryTrack t) => Names(ArtistSet(t.Artist), TitleFingerprint.Of(t.Title).Guests);
    private static HashSet<string> Names(HashSet<string> artists, TagSet guests) =>
        artists.Where(a => a[0] != '~').Concat(guests.Items).Select(TitleFingerprint.RomanizedName).ToHashSet(StringComparer.Ordinal);

    /// <summary>How alike two lists of performers are; 1 is the same list.</summary>
    public static double Agreement(HashSet<string> a, HashSet<string> b)
    {
        var both = a.Count(b.Contains);
        var all = a.Count + b.Count - both;
        return all == 0 ? 1 : (double)both / all;
    }

    private static bool IsBetter(Found f, Found current, HashSet<string> credits)
    {
        if (f.Confidence != current.Confidence) return f.Confidence > current.Confidence;
        // With "Song" and "Song (Reprise)" on one album, the same wording wins over the better format.
        if (f.SameQualifiers != current.SameQualifiers) return f.SameQualifiers;
        LibraryTrack a = f.Candidate.Track, b = current.Candidate.Track;
        // Another length is another recording, "Levitating" and "Levitating (feat. DaBaby)": go by who performs.
        if (Math.Abs(a.Duration - b.Duration) > MatchFallback.IdenticalLength)
        {
            double left = Agreement(credits, Credits(a)), right = Agreement(credits, Credits(b));
            if (left != right) return left > right;
        }
        long qa = (long)a.SampleRate * a.Bits, qb = (long)b.SampleRate * b.Bits;
        return qa != qb ? qa > qb : f.Difference < current.Difference;
    }

    // MARK: Names

    private static readonly ConcurrentDictionary<string, HashSet<string>> ArtistCache = new(StringComparer.Ordinal);
    private static readonly ConcurrentDictionary<string, string> AlbumCache = new(StringComparer.Ordinal);
    private static readonly HashSet<string> NoNames = new(StringComparer.Ordinal);

    /// <summary>
    /// One name per artist. Two or more Latin words also give a form without order (starting with ~),
    /// because Japanese names come either way round. The result is shared: do not change it.
    /// </summary>
    public static HashSet<string> ArtistSet(string text)
    {
        if (text.Length == 0) return NoNames;
        if (ArtistCache.TryGetValue(text, out var known)) return known;
        if (ArtistCache.Count > 60_000) ArtistCache.Clear();
        return ArtistCache[text] = Parse(text);
    }

    private static HashSet<string> Parse(string text)
    {
        var names = new HashSet<string>(StringComparer.Ordinal);
        foreach (var part in ArtistSeparators().Replace(SearchText.Normalize(CamelCase().Replace(text, " ")), "\u001F").Split('\u001F'))
        {
            var name = TitleFingerprint.Compact(part);
            if (name.Length == 0) continue;
            names.Add(name);
            var words = part.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).Select(TitleFingerprint.Compact).Where(w => w.Length > 0).ToArray();
            if (words.Length is >= 2 and <= 4 && words.All(w => w.Length >= 2 && Ascii.IsValid(w)))
            {
                Array.Sort(words, StringComparer.Ordinal);
                names.Add("~" + string.Join('~', words));
            }
        }
        return names;
    }

    /// <summary>One name inside the other counts as well, 鄧紫棋 and G.E.M. 鄧紫棋.</summary>
    public static bool Overlaps(HashSet<string> a, HashSet<string> b)
    {
        foreach (var l in a) if (b.Contains(l)) return true;
        foreach (var l in a) foreach (var r in b) if (l.Length < r.Length ? Embeds(r, l) : Embeds(l, r)) return true;
        return false;
    }

    // A Latin name this long is not part of another by accident; "DA" or "Sia" (in "Anasia") is.
    private const int MinimumEmbeddedName = 5;

    private static bool Embeds(string longer, string name)
    {
        if (name.Length < 2) return false;
        var at = longer.IndexOf(name, StringComparison.Ordinal);
        if (at < 0) return false;
        if (name.Length >= MinimumEmbeddedName || !Ascii.IsValid(name)) return true;
        var end = at + name.Length;
        return !(at > 0 && char.IsAsciiLetter(longer[at - 1])) && !(end < longer.Length && char.IsAsciiLetter(longer[end]));
    }

    /// <summary>"AM (Live EP Bonus Edition)" is a studio album with live extras, so editions are left out first.</summary>
    public static bool IsLiveAlbum(string text) => text.Length > 0 && LiveAlbum().IsMatch(Edition().Replace(SearchText.Normalize(text), " "));

    public static string AlbumKey(string text)
    {
        if (text.Length == 0) return "";
        if (AlbumCache.TryGetValue(text, out var known)) return known;
        if (AlbumCache.Count > 60_000) AlbumCache.Clear();
        return AlbumCache[text] = TitleFingerprint.Compact(Bracket().Replace(Suffix().Replace(SearchText.Normalize(text), ""), ""));
    }

    public static bool SameAlbum(string a, string b) => b.Length > 0 &&
        (a == b || (Math.Min(a.Length, b.Length) >= 4 && (a.Contains(b, StringComparison.Ordinal) || b.Contains(a, StringComparison.Ordinal))));
}
