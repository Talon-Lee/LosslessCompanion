using System.Text;

namespace LosslessCompanion;

/// <summary>For songs whose title finds nothing. Each rule asks for strong evidence of another kind.</summary>
public sealed class MatchFallback(IReadOnlyList<LibraryTrack> tracks, IReadOnlyList<MusicEntry> entries, TrackMatcher matcher, IReadOnlyDictionary<string, HashSet<string>> aliases)
{
    public const double AlignedTolerance = 2.5, AlbumNameTolerance = 1.5, TitleOnlyTolerance = 1.0;
    /// <summary>
    /// The same master. In real libraries correct pairs lie within 0.01 s, another song of similar length on the same album 0.6 s or more away.
    /// </summary>
    public const double IdenticalLength = 0.1;
    private const int MinimumAlignedTracks = 3, MinimumTitleLength = 4, DistinctiveMovementLength = 10, MaximumSingleTracks = 3;
    private const double AlignedShare = 0.8;

    public Dictionary<string, LibraryTrack> Matches(HashSet<string> matched, HashSet<string> taken)
    {
        var result = new Dictionary<string, LibraryTrack>(StringComparer.Ordinal);
        void Add(Dictionary<string, LibraryTrack> found)
        {
            foreach (var (id, t) in found) if (result.TryAdd(id, t)) { matched.Add(id); taken.Add(t.Path); }
        }
        Add(AlignedAlbums(matched));
        Add(Movements(matched, taken));
        Add(SameReleaseAndLength(matched, taken));
        Add(TranslatedSingles(matched, taken));
        Add(SameTitleAndLength(matched, taken));
        return result;
    }

    private HashSet<string> Artists(MusicEntry e) => TrackMatcher.Artists(e, aliases);

    private sealed class Album<T> { public readonly HashSet<string> Artists = new(StringComparer.Ordinal); public string Name = ""; public readonly Dictionary<(int, int), T> Songs = []; }

    /// <summary>One artist, and every position and length agrees: the same album, even with titles in another language.</summary>
    private Dictionary<string, LibraryTrack> AlignedAlbums(HashSet<string> matched)
    {
        var local = new Dictionary<string, Album<LibraryTrack>>(StringComparer.Ordinal);
        foreach (var t in tracks)
        {
            if (t.TrackNumber <= 0) continue;
            if (!local.TryGetValue(t.Folder, out var a)) local[t.Folder] = a = new();
            a.Artists.UnionWith(TrackMatcher.Artists(t));
            if (a.Name.Length == 0) a.Name = TrackMatcher.AlbumKey(t.Album);
            a.Songs[(Math.Max(t.DiscNumber, 1), t.TrackNumber)] = t;
        }
        var apple = new Dictionary<string, Album<MusicEntry>>(StringComparer.Ordinal);
        foreach (var e in entries)
        {
            if (e.TrackNumber <= 0 || e.Album.Length == 0) continue;
            var key = LinkedAlbums.AlbumKey(e);
            if (!apple.TryGetValue(key, out var a)) apple[key] = a = new();
            a.Artists.UnionWith(Artists(e));
            a.Name = TrackMatcher.AlbumKey(e.Album);
            a.Songs[(Math.Max(e.DiscNumber, 1), e.TrackNumber)] = e;
        }

        var result = new Dictionary<string, LibraryTrack>(StringComparer.Ordinal);
        // Comparing every pair of albums would be slow: let positions of similar length vote first.
        var albums = apple.Values.Where(a => a.Songs.Count >= MinimumAlignedTracks).ToList();
        var byPosition = new Dictionary<(int, int), List<(double Duration, int Album)>>();
        for (var i = 0; i < albums.Count; i++) foreach (var (place, e) in albums[i].Songs)
        {
            if (e.Duration <= 0) continue;
            if (!byPosition.TryGetValue(place, out var list)) byPosition[place] = list = [];
            list.Add((e.Duration, i));
        }
        foreach (var a in local.Values)
        {
            if (a.Songs.Count < MinimumAlignedTracks) continue;
            var votes = new Dictionary<int, int>();
            foreach (var (place, t) in a.Songs)
                if (byPosition.TryGetValue(place, out var list))
                    foreach (var (duration, i) in list) if (Math.Abs(duration - t.Duration) <= AlignedTolerance) votes[i] = votes.GetValueOrDefault(i) + 1;
            foreach (var (i, count) in votes)
            {
                if (count < MinimumAlignedTracks) continue;
                var other = albums[i];
                // With a translated artist the album name has to agree, and each length more closely.
                var sameArtist = TrackMatcher.Overlaps(a.Artists, other.Artists);
                if (!sameArtist && !TrackMatcher.SameAlbum(a.Name, other.Name)) continue;
                var tolerance = sameArtist ? AlignedTolerance : AlbumNameTolerance;
                var pairs = a.Songs.Where(s => other.Songs.TryGetValue(s.Key, out var e) && e.Duration > 0 && Math.Abs(e.Duration - s.Value.Duration) <= tolerance)
                    .Select(s => (Entry: other.Songs[s.Key], Track: s.Value)).ToList();
                if (pairs.Count < Math.Max(MinimumAlignedTracks, (int)Math.Ceiling(Math.Min(a.Songs.Count, other.Songs.Count) * AlignedShare))) continue;
                foreach (var (e, t) in pairs)
                    if (!matched.Contains(e.TrackId) && TitleFingerprint.Of(e.Title).Versions.Equals(TitleFingerprint.Of(t.Title).Versions)) result.TryAdd(e.TrackId, t);
            }
        }
        return result;
    }

    /// <summary>
    /// Classical: one side names the work, the other only the movement, and the artist is a translated name. There are countless
    /// "Four Seasons", so two movements of an album have to agree, or one whose name is distinctive.
    /// </summary>
    private Dictionary<string, LibraryTrack> Movements(HashSet<string> matched, HashSet<string> taken)
    {
        var groups = new Dictionary<string, List<(MusicEntry Entry, LibraryTrack Track, string Key)>>(StringComparer.Ordinal);
        foreach (var e in entries)
        {
            if (matched.Contains(e.TrackId) || matcher.MovementCandidates(e, taken) is not { Tracks.Count: 1 } found) continue;
            var t = found.Tracks[0];
            // The performer's local name is known and it is not this one: somebody else's recording.
            var known = TrackMatcher.Artists(e).SelectMany(n => aliases.TryGetValue(n, out var a) ? a : []).ToHashSet(StringComparer.Ordinal);
            var names = TrackMatcher.Artists(t);
            if (known.Count > 0 && names.Count > 0 && !TrackMatcher.Overlaps(known, names)) continue;
            var key = t.Folder + "\n" + TrackMatcher.AlbumKey(e.Album);
            if (!groups.TryGetValue(key, out var list)) groups[key] = list = [];
            list.Add((e, t, found.Key));
        }
        var result = new Dictionary<string, LibraryTrack>(StringComparer.Ordinal);
        foreach (var g in groups.Values)
        {
            var several = g.Select(i => i.Track.Path).Distinct(Paths.Comparer).Count() >= 2;
            foreach (var (e, t, key) in g) if (several || key.Length >= DistinctiveMovementLength) result[e.TrackId] = t;
        }
        return result;
    }

    /// <summary>
    /// Artist and album agree, the length is identical, and it is the only one left on both sides: the title is just spelt differently or
    /// in another language. If the titles look unrelated the position has to agree as well.
    /// </summary>
    private Dictionary<string, LibraryTrack> SameReleaseAndLength(HashSet<string> matched, HashSet<string> taken)
    {
        var result = new Dictionary<string, LibraryTrack>(StringComparer.Ordinal);
        var localByAlbum = tracks.Where(t => !taken.Contains(t.Path)).GroupBy(t => TrackMatcher.AlbumKey(t.Album)).Where(g => g.Key.Length > 0)
            .Select(g => (g.Key, Songs: g.Select(t => (Track: t, Print: TitleFingerprint.Of(t.Title))).ToList())).ToList();
        if (localByAlbum.Count == 0) return result;
        var appleByAlbum = entries.GroupBy(e => TrackMatcher.AlbumKey(e.Album)).Where(g => g.Key.Length > 0);
        foreach (var group in appleByAlbum)
        {
            var songs = group.Select(e => (Entry: e, Print: TitleFingerprint.Of(e.Title))).ToList();
            var open = songs.Where(s => !matched.Contains(s.Entry.TrackId) && s.Entry.Duration > 0).ToList();
            if (open.Count == 0) continue;
            // A local file whose title is already matched here is a second copy, not the missing one.
            var settled = songs.Where(s => matched.Contains(s.Entry.TrackId)).Select(s => s.Print.Core).ToHashSet(StringComparer.Ordinal);
            var locals = localByAlbum.Where(l => TrackMatcher.SameAlbum(group.Key, l.Key)).SelectMany(l => l.Songs).Where(l => !settled.Contains(l.Print.Core)).ToList();
            if (locals.Count == 0) continue;
            foreach (var (e, print) in open)
            {
                var names = Artists(e);
                var eligible = locals.Where(l =>
                {
                    if (!l.Print.Versions.Equals(print.Versions)) return false;
                    var n = TrackMatcher.Artists(l.Track);
                    return n.Count == 0 || TrackMatcher.Overlaps(names, n);
                }).ToList();
                // Identical lengths first: albums often have two songs less than a second apart.
                var tolerance = IdenticalLength;
                var near = eligible.Where(l => Math.Abs(l.Track.Duration - e.Duration) <= tolerance).ToList();
                if (near.Count == 0)
                {
                    tolerance = TitleOnlyTolerance;
                    near = eligible.Where(l => Math.Abs(l.Track.Duration - e.Duration) <= tolerance).ToList();
                }
                if (near.Count != 1) continue;
                var (track, found) = near[0];
                if (open.Where(o => Math.Abs(o.Entry.Duration - track.Duration) <= tolerance).Select(o => o.Print.Core).Distinct(StringComparer.Ordinal).Count() != 1) continue;
                var sameNumber = track.TrackNumber > 0 && track.TrackNumber == e.TrackNumber;
                if (sameNumber || (IsSimilar(found.Core, print.Core) && Math.Abs(track.Duration - e.Duration) <= IdenticalLength)) result[e.TrackId] = track;
            }
        }
        return result;
    }

    /// <summary>
    /// A single whose title is translated has no text to compare at all. Same artist, identical length, no conflicting year, and the
    /// only such song of that artist on either side. An instrumental of the same length is another version and no rival.
    /// </summary>
    private Dictionary<string, LibraryTrack> TranslatedSingles(HashSet<string> matched, HashSet<string> taken)
    {
        static bool IsTitleSingle(TitleFingerprint f, string album) => TrackMatcher.AlbumKey(album) is { Length: > 0 } key && key == f.Core;
        static bool IsStoreSingle(string album) => SearchText.Normalize(album).EndsWith(" - single", StringComparison.Ordinal);
        var result = new Dictionary<string, LibraryTrack>(StringComparer.Ordinal);
        var folderSize = tracks.GroupBy(t => t.Folder, StringComparer.Ordinal).ToDictionary(g => g.Key, g => g.Count(), StringComparer.Ordinal);
        var locals = tracks.Where(t => !taken.Contains(t.Path)).Select(t =>
        {
            var f = TitleFingerprint.Of(t.Title);
            var titleSingle = IsTitleSingle(f, t.Album);
            var small = folderSize[t.Folder] <= MaximumSingleTracks && TrackMatcher.AlbumKey(t.Album).Length > 0;
            return (Track: t, Print: f, Artists: TrackMatcher.Artists(t), TitleSingle: titleSingle, Use: titleSingle || small);
        }).Where(l => l.Use && l.Artists.Count > 0).OrderBy(l => l.Track.Duration).ToList();
        if (locals.Count == 0) return result;
        var open = entries.Where(e => !matched.Contains(e.TrackId) && e.Duration > 0).Select(e =>
        {
            var f = TitleFingerprint.Of(e.Title);
            return (Entry: e, Print: f, Artists: Artists(e), IsSingle: IsTitleSingle(f, e.Album) || IsStoreSingle(e.Album));
        }).OrderBy(e => e.Entry.Duration).ToList();

        static IEnumerable<T> Window<T>(List<T> sorted, double center, double radius, Func<T, double> length)
        {
            int low = 0, high = sorted.Count;
            while (low < high)
            {
                var mid = (low + high) / 2;
                if (length(sorted[mid]) < center - radius) low = mid + 1; else high = mid;
            }
            for (var i = low; i < sorted.Count && length(sorted[i]) <= center + radius; i++) yield return sorted[i];
        }

        foreach (var s in open)
        {
            var near = Window(locals, s.Entry.Duration, IdenticalLength, l => l.Track.Duration)
                .Where(l => l.Print.Versions.Equals(s.Print.Versions) && TrackMatcher.Overlaps(s.Artists, l.Artists) && (l.TitleSingle || s.IsSingle)).Take(2).ToList();
            if (near.Count != 1) continue;
            var found = near[0];
            if (Ascii.IsValid(found.Print.Core) == Ascii.IsValid(s.Print.Core)) continue;   // not a translation
            if (found.Track.Year != 0 && s.Entry.Year != 0 && found.Track.Year != s.Entry.Year) continue;
            var rivals = Window(open, found.Track.Duration, TitleOnlyTolerance, o => o.Entry.Duration)
                .Where(o => o.Print.Versions.Equals(found.Print.Versions) && TrackMatcher.Overlaps(o.Artists, found.Artists)).Select(o => o.Print.Core).Distinct(StringComparer.Ordinal).Count();
            if (rivals == 1) result[s.Entry.TrackId] = found.Track;
        }
        return result;
    }

    /// <summary>One title in two spellings: one contains the other, or a letter or two differ.</summary>
    public static bool IsSimilar(string a, string b)
    {
        if (a == b) return true;
        var (shorter, longer) = a.Length < b.Length ? (a, b) : (b, a);
        if (shorter.Length < 2) return false;
        if (shorter.Length >= 3 && longer.Contains(shorter, StringComparison.Ordinal)) return true;
        var allowed = Math.Max(1, shorter.Length / 5);
        if (longer.Length - shorter.Length > allowed) return false;
        var previous = Enumerable.Range(0, shorter.Length + 1).ToArray();
        var current = new int[shorter.Length + 1];
        for (var row = 0; row < longer.Length; row++)
        {
            current[0] = row + 1;
            for (var c = 0; c < shorter.Length; c++) current[c + 1] = Math.Min(Math.Min(previous[c + 1] + 1, current[c] + 1), previous[c] + (shorter[c] == longer[row] ? 0 : 1));
            (previous, current) = (current, previous);
        }
        return previous[shorter.Length] <= allowed;
    }

    /// <summary>A translated artist on another album leaves title and length. Only with a single file here and a single performer there.</summary>
    private Dictionary<string, LibraryTrack> SameTitleAndLength(HashSet<string> matched, HashSet<string> taken)
    {
        var result = new Dictionary<string, LibraryTrack>(StringComparer.Ordinal);
        foreach (var group in entries.GroupBy(e => TitleFingerprint.Of(e.Title).Core, StringComparer.Ordinal))
        {
            if (group.Key.Length < MinimumTitleLength) continue;
            foreach (var e in group)
            {
                if (matched.Contains(e.TrackId) || e.Duration <= 0) continue;
                var f = TitleFingerprint.Of(e.Title);
                var locals = matcher.Tracks(f, e.Duration, TitleOnlyTolerance);
                if (locals.Count != 1 || taken.Contains(locals[0].Path)) continue;
                var performer = TrackMatcher.ArtistSet(e.Artist);
                if (!group.Where(o => TitleFingerprint.Of(o.Title).Versions.Equals(f.Versions) && Math.Abs(o.Duration - locals[0].Duration) <= TrackMatcher.SameReleaseTolerance)
                    .All(o => TrackMatcher.Overlaps(TrackMatcher.ArtistSet(o.Artist), performer))) continue;
                // Two names in one script that do not agree are two people; only across scripts may it be a translation.
                var names = TrackMatcher.Artists(locals[0]);
                if (names.Count == 0 || TrackMatcher.Overlaps(names, performer) || names.All(n => Ascii.IsValid(n)) != performer.All(n => Ascii.IsValid(n))) result[e.TrackId] = locals[0];
            }
        }
        return result;
    }
}
