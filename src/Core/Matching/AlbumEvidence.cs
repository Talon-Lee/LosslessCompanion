namespace LosslessCompanion;

/// <summary>
/// Several songs of a local album point at one album in Apple Music, all with the same shift in track number: it is that album.
/// Songs still open follow the same order (vinyl rips, translated titles, longer endings). Two links by hand are enough;
/// automatic matches have to be more, and at least half of the album.
/// </summary>
public sealed class LinkedAlbums
{
    public const int MinimumLinks = 2, MinimumMatches = 3;
    private const double MatchedShare = 0.5, BaseTolerance = 4, MaximumTolerance = 15, MaximumAutomaticTolerance = 6, UnrelatedTitles = 0.3;

    private readonly record struct Key(string Folder, int LocalDisc, string Album, int AppleDisc);
    private readonly record struct Marks(TagSet Local, TagSet Apple);
    private sealed record Pairing(int Offset, double Tolerance, HashSet<Marks> Versions, bool IsManual, int Support);
    private readonly Dictionary<Key, Pairing> pairings = [];

    public static string AlbumKey(MusicEntry e) => SearchText.Normalize(e.Album) + "\n" + SearchText.Normalize(e.Owner);
    private static Key KeyOf(MusicEntry e, LibraryTrack t) => new(t.Folder, Math.Max(t.DiscNumber, 1), AlbumKey(e), Math.Max(e.DiscNumber, 1));

    private static Marks Difference(MusicEntry e, LibraryTrack t)
    {
        TagSet apple = TitleFingerprint.Of(e.Title).Versions, local = TitleFingerprint.Of(t.Title).Versions;
        return new(local.Except(apple), apple.Except(local));
    }

    public LinkedAlbums(IReadOnlyList<LibraryTrack> tracks, IReadOnlyList<MusicEntry> entries, Dictionary<string, LocalMatch> matches)
    {
        var groups = new Dictionary<Key, List<(MusicEntry Entry, LocalMatch Match)>>();
        var appleCounts = new Dictionary<(string, int), HashSet<int>>();
        var localCounts = new Dictionary<(string, int), int>();
        foreach (var e in entries)
        {
            if (e.Album.Length == 0 || e.TrackNumber <= 0) continue;
            var place = (AlbumKey(e), Math.Max(e.DiscNumber, 1));
            if (!appleCounts.TryGetValue(place, out var numbers)) appleCounts[place] = numbers = [];
            numbers.Add(e.TrackNumber);
            if (!matches.TryGetValue(e.TrackId, out var m) || m.Track.TrackNumber <= 0) continue;
            var key = KeyOf(e, m.Track);
            if (!groups.TryGetValue(key, out var list)) groups[key] = list = [];
            list.Add((e, m));
        }
        foreach (var t in tracks)
        {
            if (t.TrackNumber <= 0) continue;
            var place = (t.Folder, Math.Max(t.DiscNumber, 1));
            localCounts[place] = localCounts.GetValueOrDefault(place) + 1;
        }

        static Pairing? Pair(List<(MusicEntry Entry, LocalMatch Match)> pairs, bool manual, double limit)
        {
            var offset = pairs[0].Entry.TrackNumber - pairs[0].Match.Track.TrackNumber;
            if (pairs.Any(p => p.Entry.TrackNumber - p.Match.Track.TrackNumber != offset)) return null;
            var difference = pairs.Where(p => p.Entry.Duration > 0).Select(p => Math.Abs(p.Entry.Duration - p.Match.Track.Duration)).DefaultIfEmpty(0).Max();
            return new(offset, Math.Min(Math.Max(BaseTolerance, difference * 1.5), limit), pairs.Select(p => Difference(p.Entry, p.Match.Track)).ToHashSet(), manual,
                pairs.Select(p => p.Match.Track.Path).Distinct(Paths.Comparer).Count());
        }

        foreach (var (key, pairs) in groups)
        {
            var links = pairs.Where(p => p.Match.Confidence == MatchConfidence.Manual).ToList();
            if (links.Select(p => p.Match.Track.Path).Distinct(Paths.Comparer).Count() >= MinimumLinks)
            {
                if (Pair(links, true, MaximumTolerance) is { } manual) pairings[key] = manual;
                continue;
            }
            var size = Math.Min(appleCounts.TryGetValue((key.Album, key.AppleDisc), out var n) ? n.Count : 0, localCounts.GetValueOrDefault((key.Folder, key.LocalDisc)));
            if (Pair(pairs, false, MaximumAutomaticTolerance) is { } found && found.Support >= MinimumMatches && found.Support >= size * MatchedShare) pairings[key] = found;
        }
    }

    /// <summary>Also looks at matched songs: one that uses a file of another album moves to the copy in this one.</summary>
    public Dictionary<string, LibraryTrack> Matches(IReadOnlyList<LibraryTrack> tracks, IReadOnlyList<MusicEntry> entries, Dictionary<string, LocalMatch> current, HashSet<string> localOnly)
    {
        var result = new Dictionary<string, LibraryTrack>(StringComparer.Ordinal);
        if (pairings.Count == 0) return result;
        var taken = current.Values.Select(m => m.Track.Path).ToHashSet(Paths.Comparer);
        var folders = pairings.Keys.Select(k => k.Folder).ToHashSet(StringComparer.Ordinal);
        var positions = tracks.Where(t => t.TrackNumber > 0 && !taken.Contains(t.Path) && !localOnly.Contains(t.Path) && folders.Contains(t.Folder))
            .ToLookup(t => (t.Folder, Math.Max(t.DiscNumber, 1), t.TrackNumber));
        var byAlbum = pairings.OrderByDescending(p => p.Value.IsManual).ThenByDescending(p => p.Value.Support).ThenBy(p => p.Key.Folder, StringComparer.Ordinal)
            .ToLookup(p => p.Key.Album);
        foreach (var e in entries)
        {
            if (e.TrackNumber <= 0 || !IsOpen(e, current.GetValueOrDefault(e.TrackId))) continue;
            foreach (var (key, p) in byAlbum[AlbumKey(e)])
            {
                if (key.AppleDisc != Math.Max(e.DiscNumber, 1)) continue;
                var found = positions[(key.Folder, key.LocalDisc, e.TrackNumber - p.Offset)].Take(2).ToArray();
                if (found.Length != 1) continue;
                var t = found[0];
                if (e.Duration != 0 && Math.Abs(e.Duration - t.Duration) > p.Tolerance) continue;
                if (!p.Versions.Contains(Difference(e, t)) || AreUnrelated(e.Title, t.Title, p.IsManual)) continue;
                result[e.TrackId] = t;
                break;
            }
        }
        return result;
    }

    private static bool IsOpen(MusicEntry e, LocalMatch? m) => m == null ||
        (m.Confidence == MatchConfidence.Strong && !TrackMatcher.SameAlbum(TrackMatcher.AlbumKey(m.Track.Album), TrackMatcher.AlbumKey(e.Album)));

    /// <summary>
    /// Both titles in one script, yet nothing alike: another song that happens to sit in the same place. Across scripts nothing can be told.
    /// Chinese and Japanese titles may share no character at all, so an album linked by hand is not held back.
    /// </summary>
    private static bool AreUnrelated(string a, string b, bool isManual)
    {
        TitleFingerprint left = TitleFingerprint.Of(a), right = TitleFingerprint.Of(b);
        bool l = System.Text.Ascii.IsValid(left.Core), r = System.Text.Ascii.IsValid(right.Core);
        if (l != r) return false;
        if (!l) return !isManual && !left.Core.Any(right.Core.Contains);
        foreach (var one in new[] { left.Core, left.Movement }) foreach (var other in new[] { right.Core, right.Movement })
            if (one != null && other != null && (one.Contains(other, StringComparison.Ordinal) || other.Contains(one, StringComparison.Ordinal))) return false;
        return TitleSimilarity.Dice(left.Core, right.Core) < UnrelatedTitles;
    }
}

/// <summary>Apple Music lists one recording on the single and on the album. When one has a file, so does the other.</summary>
public static class SameRecording
{
    public const double Tolerance = 1;

    public static Dictionary<string, LibraryTrack> Matches(IReadOnlyList<MusicEntry> entries, Dictionary<string, LocalMatch> matches)
    {
        var known = entries.Where(e => e.Duration > 0 && matches.ContainsKey(e.TrackId)).ToLookup(e => TitleFingerprint.Of(e.Title).Core);
        var result = new Dictionary<string, LibraryTrack>(StringComparer.Ordinal);
        foreach (var e in entries)
        {
            if (e.Duration <= 0 || matches.ContainsKey(e.TrackId)) continue;
            var f = TitleFingerprint.Of(e.Title);
            var artists = TrackMatcher.ArtistSet(e.Artist);
            var isLive = TrackMatcher.IsLiveAlbum(e.Album);
            var best = known[f.Core].Where(k =>
            {
                var g = TitleFingerprint.Of(k.Title);
                var m = matches[k.TrackId];
                return g.Versions.Equals(f.Versions) && g.Qualifiers.Equals(f.Qualifiers) && Math.Abs(k.Duration - e.Duration) <= Tolerance &&
                    TrackMatcher.IsLiveAlbum(k.Album) == isLive && TrackMatcher.Overlaps(TrackMatcher.ArtistSet(k.Artist), artists) &&
                    (m.Confidence == MatchConfidence.Manual || Math.Abs(m.Track.Duration - e.Duration) <= TrackMatcher.SameReleaseTolerance);
            }).MinBy(k => Math.Abs(k.Duration - e.Duration));
            if (best != null) result[e.TrackId] = matches[best.TrackId].Track;
        }
        return result;
    }
}

/// <summary>
/// Two songs in different places on one album are not one file, for example a song recorded with three different guests.
/// Only the one whose performers fit best keeps it; the others stream again.
/// </summary>
public static class SharedFiles
{
    public static void Separate(Dictionary<string, LocalMatch> matches, IReadOnlyList<MusicEntry> entries)
    {
        var groups = entries.Where(e => e.Album.Length > 0 && e.TrackNumber > 0 && matches.TryGetValue(e.TrackId, out var m) && m.Confidence != MatchConfidence.Manual)
            .GroupBy(e => LinkedAlbums.AlbumKey(e) + "\n" + matches[e.TrackId].Track.Path).Select(g => g.ToList()).Where(g => g.Count > 1).ToList();
        foreach (var group in groups)
        {
            if (group.Select(e => (Math.Max(e.DiscNumber, 1), e.TrackNumber)).Distinct().Count() < 2) continue;
            var track = matches[group[0].TrackId].Track;
            var credits = TrackMatcher.Credits(track);
            var best = group.OrderByDescending(e => TrackMatcher.Agreement(credits, TrackMatcher.Credits(e))).ThenByDescending(e => e.TrackNumber == track.TrackNumber)
                .ThenBy(e => Math.Abs(e.Duration - track.Duration)).First();
            var bestCredits = TrackMatcher.Credits(best);
            // Same performers and length: one recording listed twice, for example on the second disc of a deluxe edition.
            foreach (var e in group)
                if (!TrackMatcher.Credits(e).SetEquals(bestCredits) || Math.Abs(e.Duration - best.Duration) > SameRecording.Tolerance) matches.Remove(e.TrackId);
        }
    }
}

/// <summary>
/// With two or three equally good copies of an album, choosing song by song would mix folders. The whole album uses one copy:
/// first the one linked by hand, then the most complete.
/// </summary>
public static class AlbumCoherence
{
    public static void Settle(Dictionary<string, LocalMatch> matches, IReadOnlyList<MusicEntry> entries, TrackMatcher matcher, IReadOnlyDictionary<string, HashSet<string>> aliases)
    {
        foreach (var album in entries.Where(e => e.Album.Length > 0 && matches.ContainsKey(e.TrackId)).GroupBy(LinkedAlbums.AlbumKey).Select(g => g.ToList()).ToList())
        {
            if (album.Count < 2 || album.Select(e => matches[e.TrackId].Track.Folder).Distinct(Paths.Comparer).Count() < 2) continue;
            var links = new Dictionary<string, int>(Paths.Comparer);
            var coverage = new Dictionary<string, int>(Paths.Comparer);
            var choices = new List<(string Id, LocalMatch Match, List<LibraryTrack> Tracks)>();
            foreach (var e in album)
            {
                var m = matches[e.TrackId];
                if (m.Confidence == MatchConfidence.Manual) { links[m.Track.Folder] = links.GetValueOrDefault(m.Track.Folder) + 1; continue; }
                var tracks = matcher.Equivalents(m, e, aliases);
                choices.Add((e.TrackId, m, tracks));
                foreach (var f in tracks.Select(t => t.Folder).Distinct(Paths.Comparer)) coverage[f] = coverage.GetValueOrDefault(f) + 1;
            }
            foreach (var (id, m, tracks) in choices)
            {
                if (tracks.Count < 2) continue;
                var best = tracks.OrderByDescending(t => links.GetValueOrDefault(t.Folder)).ThenByDescending(t => coverage.GetValueOrDefault(t.Folder)).ThenBy(t => t.Folder, StringComparer.Ordinal).First();
                if (!best.Equals(m.Track)) matches[id] = m with { Track = best };
            }
        }
    }
}
