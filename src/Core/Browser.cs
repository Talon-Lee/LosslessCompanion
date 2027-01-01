using System.Text.RegularExpressions;

namespace LosslessCompanion;

public sealed class AlbumGroup
{
    public required string Id { get; init; }
    public required string Title { get; init; }
    public required string Artist { get; init; }
    public required List<LibraryTrack> Tracks { get; init; }
    public double AddedAt { get; init; }
    public string Genre { get; init; } = "";
    public int Year { get; init; }
    public bool IsCompilation { get; init; }

    /// <summary>With several albums in one folder the id also carries the album's name; this is the path.</summary>
    public string Folder => AlbumGrouping.Folder(Id);
    public bool SharesFolder => Folder != Id;
    public LibraryTrack Representative => Tracks[0];
    public double TotalDuration => Tracks.Sum(t => t.Duration);
    private int[]? rates;
    /// <summary>Ascending; an album with mixed formats has several.</summary>
    public int[] SampleRates => rates ??= [.. Tracks.Select(t => t.SampleRate).Distinct().Order()];
    /// <summary>The best format on the album, shown on its label.</summary>
    public (int Rate, int Bits) BestFormat => Tracks.Select(t => (t.SampleRate, t.Bits)).Max();
}

public sealed record AlbumRateGroup(int[] Rates, List<AlbumGroup> Albums) { public string Title => Format.SampleRates(Rates); }

/// <summary><see cref="Guests"/>: songs of this artist on other people's albums.</summary>
public sealed record ArtistGroup(string Name, List<AlbumGroup> Albums, List<LibraryTrack> Guests)
{
    public int TrackCount => Albums.Sum(a => a.Tracks.Count);
    public IEnumerable<LibraryTrack> AllTracks => Albums.SelectMany(a => a.Tracks).Concat(Guests);
}

public sealed record CategoryGroup(string Name, List<AlbumGroup> Albums) { public int TrackCount => Albums.Sum(a => a.Tracks.Count); }

public static partial class ArtistCredit
{
    [GeneratedRegex(@"\s*(?:[,，、&＆/／;；×]|\b(?:feat\.?|ft\.?|featuring|with)(?=\s)|\sx\s)\s*", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)] private static partial Regex Separator();

    /// <summary>The whole field counts too, or bands like Simon &amp; Garfunkel would not be found.</summary>
    public static IEnumerable<string> Names(string artist)
    {
        yield return artist;
        foreach (var p in Separator().Split(artist)) if (p.Length > 0 && p != artist) yield return p;
    }
}

/// <summary>Tags spell genres in many ways; one name each, as Apple Music writes them.</summary>
public static class GenreName
{
    public static string Unclassified => L.T("未分類");

    private static readonly Dictionary<string, string> Aliases = Build();
    private static Dictionary<string, string> Build()
    {
        var d = new Dictionary<string, string>();
        foreach (var line in """
            J-Pop=j-pop|jpop|j pop|j-pop/general|ポップス|日本流行樂
            Pop=pop|流行|流行音樂
            Pop/Rock=pop/rock
            Mandopop=mandopop|c-pop|cpop|華語流行|华语流行|中文流行
            Alternative=alternative|alternative & indie|alternative/indie rock|alt|alternative rock|alternativ und indie
            Indie Rock=indie rock|indie
            Indie Pop=indie pop
            Rock=rock|ロック|搖滾|摇滚
            Metal=metal|メタル|heavy metal
            Hip-Hop/Rap=hip-hop/rap|rap/hip hop|hip hop|hip-hop|rap|rap & hip-hop
            R&B/Soul=r&b/soul|r&b|rnb|soul
            Classical=classical|classic|classical, instrumental|klassik|classique|violin solos|opera|古典|クラシック
            Soundtrack=soundtrack|soundtracks|film soundtracks|cinema music|game soundtrack|ost|原聲帶|サウンドトラック
            Anime=anime|アニメ|動漫
            Electronic=electronic|electronica|edm|電子
            Dance=dance
            Jazz=jazz|爵士
            Folk=folk|民謠
            Singer/Songwriter=singer/songwriter
            """.Split('\n'))
        {
            var at = line.IndexOf('=');
            foreach (var a in line[(at + 1)..].Trim().Split('|')) d[a] = line[..at].Trim();
        }
        return d;
    }
    private static readonly HashSet<string> Meaningless = ["", "miscellaneous", "other", "unknown", "general", "asia", "international/far east & asia", "world", "default", "none"];

    public static string? Canonical(string? raw)
    {
        if (raw == null) return null;
        var name = (raw.Split(';', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() ?? raw).Trim();
        if (name.EndsWith("/general", StringComparison.OrdinalIgnoreCase)) name = name[..^8];
        var key = name.ToLowerInvariant();
        if (Meaningless.Contains(key)) return null;
        return key.StartsWith("classical/", StringComparison.Ordinal) ? "Classical" : Aliases.GetValueOrDefault(key, name);
    }
}

public enum FormatTier { HiRes, Standard }

/// <summary>Within a group any choice may fit; across groups one and the same song has to fit all.</summary>
public sealed class FormatFilter
{
    public HashSet<FormatTier> Tiers { get; } = [];
    public HashSet<int> SampleRates { get; } = [];
    public HashSet<int> BitDepths { get; } = [];
    public HashSet<string> FileTypes { get; } = [];
    public bool IsAll => Tiers.Count + SampleRates.Count + BitDepths.Count + FileTypes.Count == 0;

    public static string TitleOf(FormatTier t) => t == FormatTier.HiRes ? "Hi-Res" : L.T("CD 規格以下");
    public string Title => IsAll ? L.T("全部") : string.Join(L.T("、"), Tiers.Order().Select(TitleOf).Concat(SampleRates.Order().Select(r => Format.SampleRate(r)))
        .Concat(BitDepths.Order().Select(b => $"{b}-bit")).Concat(FileTypes.Order(StringComparer.Ordinal)));

    public bool Matches(LibraryTrack t) => (Tiers.Count == 0 || Tiers.Contains(Format.IsHiRes(t.SampleRate, t.Bits) ? FormatTier.HiRes : FormatTier.Standard)) &&
        (SampleRates.Count == 0 || SampleRates.Contains(t.SampleRate)) && (BitDepths.Count == 0 || BitDepths.Contains(t.Bits)) && (FileTypes.Count == 0 || FileTypes.Contains(t.FileType));
    public bool Matches(AlbumGroup a) => IsAll || a.Tracks.Any(Matches);
}

/// <summary><see cref="Contents"/>: what was in the folders when they were merged. Records of earlier versions have none.</summary>
public sealed record AlbumMerge(List<string> Folders, string? Title, MergedContents? Contents = null);

/// <summary>Folders shown as one album. The files stay where they are. The first folder is the main one, and the order is the play order.</summary>
public sealed class AlbumMerges
{
    public Dictionary<string, AlbumMerge> Merges { get; init; } = new(Paths.Comparer);

    public Dictionary<string, string> Owners()
    {
        var d = new Dictionary<string, string>(Paths.Comparer);
        foreach (var (target, m) in Merges) foreach (var f in m.Folders) d[f] = target;
        return d;
    }

    public AlbumMerge? Containing(string folder) => Owners().TryGetValue(folder, out var target) ? Merges[target] : null;

    public AlbumMerges Merge(string target, IEnumerable<string> sources, string? title, MergedContents? contents = null)
    {
        var d = new Dictionary<string, AlbumMerge>(Merges, Paths.Comparer);
        var folders = d.TryGetValue(target, out var known) ? known.Folders.ToList() : [target];
        var recorded = known?.Contents;
        foreach (var s in sources)
        {
            if (Paths.Same(s, target)) continue;
            var group = d.Remove(s, out var m) ? m.Folders : [s];
            if (m?.Contents is { } more) recorded = recorded?.Union(more) ?? more;
            folders.AddRange(group.Where(f => !folders.Contains(f, Paths.Comparer)));
        }
        d[target] = new(folders, title, contents == null ? null : recorded?.Union(contents) ?? contents);
        return new() { Merges = d };
    }

    /// <summary>
    /// Records made without their songs get them from what the folders hold now. The tracks must be the whole library.
    /// The same object when there is nothing to fill in.
    /// </summary>
    public AlbumMerges LearnContents(IReadOnlyList<LibraryTrack> tracks)
    {
        if (Merges.Values.All(m => m.Contents != null)) return this;
        var grouping = new AlbumGrouping(tracks, this);
        var albums = tracks.ToLookup(t => grouping.Group(grouping.Part(t)), Paths.Comparer);
        var d = new Dictionary<string, AlbumMerge>(Merges, Paths.Comparer);
        var changed = false;
        foreach (var (target, m) in Merges.Where(x => x.Value.Contents == null))
        {
            var present = albums[target].Select(Browser.AlbumFolder).ToHashSet(Paths.Comparer);
            // A folder that cannot be read now waits for another time, or its album would later pass for an unrelated one.
            if (present.Count == 0 || !m.Folders.All(f => present.Contains(AlbumGrouping.Folder(f)))) continue;
            d[target] = m with { Contents = MergedContents.Of(albums[target]) };
            changed = true;
        }
        return changed ? new() { Merges = d } : this;
    }

    public AlbumMerges Split(string target)
    {
        var d = new Dictionary<string, AlbumMerge>(Merges, Paths.Comparer);
        d.Remove(target);
        return new() { Merges = d };
    }

    /// <summary>Takes back one merge; folders that were there before stay.</summary>
    public AlbumMerges Remove(IReadOnlyList<string> folders, string target)
    {
        if (!Merges.TryGetValue(target, out var m)) return this;
        var d = new Dictionary<string, AlbumMerge>(Merges, Paths.Comparer);
        var rest = m.Folders.Where(f => !folders.Contains(f, Paths.Comparer)).ToList();
        if (rest.Count > 1) d[target] = m with { Folders = rest }; else d.Remove(target);
        return new() { Merges = d };
    }
}

public static class AlbumMergePlanner
{
    /// <summary>Other copies of the same album come first: usually what one wants to merge.</summary>
    public static List<AlbumGroup> Candidates(AlbumGroup album, IEnumerable<AlbumGroup> albums)
    {
        var title = TrackMatcher.AlbumKey(album.Title);
        var artist = SearchText.Normalize(album.Artist);
        return albums.Where(a => a.Id != album.Id).Select(a => (a, rank: (TrackMatcher.SameAlbum(title, TrackMatcher.AlbumKey(a.Title)) ? 0 : 2) + (SearchText.Normalize(a.Artist) == artist ? 0 : 1)))
            .OrderBy(x => x.rank).ThenBy(x => x.a.Title, NaturalOrder.Shared).Select(x => x.a).ToList();
    }

    public static int DuplicateCount(IEnumerable<AlbumGroup> albums)
    {
        var seen = new HashSet<string>();
        return albums.SelectMany(a => a.Tracks).Count(t => !seen.Add(t.TitleKey));
    }
}

public static partial class Browser
{
    [GeneratedRegex(@"^(disc|disk|cd)\s*\d+$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)] private static partial Regex DiscFolder();
    private static readonly HashSet<string> VariousArtists = ["various artists", "various", "va", "v.a.", "群星", "合輯", "オムニバス"];
    /// <summary>Without an album artist, this many artists make a compilation.</summary>
    private const int CompilationArtistCount = 4;

    public static List<LibraryTrack> InPlayOrder(IEnumerable<LibraryTrack> tracks) =>
        tracks.OrderBy(t => t.DiscNumber).ThenBy(t => t.TrackNumber).ThenBy(t => t.Path, NaturalOrder.Shared).ToList();

    /// <summary>Discs in folders of their own are still one album.</summary>
    public static string AlbumFolder(LibraryTrack t) => DiscFolder().IsMatch(Path.GetFileName(t.Folder)) ? Path.GetDirectoryName(t.Folder) ?? t.Folder : t.Folder;

    /// <summary>Without a grouping, the tracks are the whole library.</summary>
    public static List<AlbumGroup> Albums(IEnumerable<LibraryTrack> tracks, IReadOnlyDictionary<string, double> addedAt, IReadOnlyDictionary<string, MusicEntry> apple, AlbumMerges merges,
        AlbumGrouping? grouping = null)
    {
        var list = tracks.ToList();
        grouping ??= new(list, merges);
        return list.Select(t => (Track: t, Part: grouping.Part(t)))
            .GroupBy(m => grouping.Group(m.Part), Paths.Comparer).Select(g =>
            {
                merges.Merges.TryGetValue(g.Key, out var merge);
                var ordered = Ordered(g.ToList(), merge);
                var matched = ordered.Select(t => apple.GetValueOrDefault(t.Path)).OfType<MusicEntry>().ToList();
                var compilation = IsCompilation(ordered, matched);
                var years = ordered.Where(t => t.Year > 0).Select(t => t.Year).ToList();
                return new AlbumGroup
                {
                    Id = g.Key, Title = merge?.Title ?? ordered[0].Album, Tracks = ordered, IsCompilation = compilation,
                    Artist = compilation ? L.T("群星") : MostCommon(ordered.Select(t => t.AlbumArtist)) ?? MostCommon(matched.Select(m => m.AlbumArtist)) ?? MostCommon(ordered.Select(t => t.Artist)) ?? L.T("未知歌手"),
                    AddedAt = ordered.Max(t => addedAt.GetValueOrDefault(t.Path)),
                    // One matched song is enough for the whole album to use Apple Music's genre.
                    Genre = MostCommon(matched.Select(m => GenreName.Canonical(m.Genre))) ?? MostCommon(ordered.Select(t => GenreName.Canonical(t.Genre))) ?? GenreName.Unclassified,
                    Year = years.Count > 0 ? years.Max() : matched.Select(m => m.Year).DefaultIfEmpty(0).Max(),
                };
            }).OrderBy(a => a.Title, NaturalOrder.Shared).ToList();
    }

    /// <summary>Across folders the folder comes before the track number, or two first tracks would sit next to each other.</summary>
    private static List<LibraryTrack> Ordered(List<(LibraryTrack Track, string Part)> members, AlbumMerge? merge)
    {
        var folders = members.Select(m => m.Track.Folder).Distinct(Paths.Comparer).Order(NaturalOrder.Shared).ToList();
        if (folders.Count < 2) return InPlayOrder(members.Select(m => m.Track));
        var rank = folders.Select((f, i) => (f, i)).ToDictionary(x => x.f, x => x.i, Paths.Comparer);
        return members.OrderBy(m => Math.Max(0, merge?.Folders.FindIndex(f => Paths.Same(f, m.Part)) ?? 0)).ThenBy(m => m.Track.DiscNumber).ThenBy(m => rank[m.Track.Folder])
            .ThenBy(m => m.Track.TrackNumber).ThenBy(m => m.Track.Path, NaturalOrder.Shared).Select(m => m.Track).ToList();
    }

    private static bool IsCompilation(List<LibraryTrack> tracks, List<MusicEntry> matched)
    {
        if (tracks.Any(t => t.IsCompilation)) return true;
        if (MostCommon(tracks.Select(t => t.AlbumArtist).Concat(matched.Select(m => m.AlbumArtist))) is { } name) return VariousArtists.Contains(name.ToLowerInvariant());
        return tracks.Select(t => t.Artist).Distinct().Count() >= CompilationArtistCount;
    }

    private static string? MostCommon(IEnumerable<string?> values) => values.Where(v => !string.IsNullOrEmpty(v)).GroupBy(v => v!, StringComparer.Ordinal)
        .OrderByDescending(g => g.Count()).ThenBy(g => g.Key, StringComparer.Ordinal).FirstOrDefault()?.Key;

    public static List<AlbumRateGroup> RateGroups(IEnumerable<AlbumGroup> albums) => albums.GroupBy(a => Format.SampleRates(a.SampleRates))
        .Select(g => new AlbumRateGroup(g.First().SampleRates, g.ToList())).OrderBy(g => g.Rates, Comparer<int[]>.Create((a, b) => a.AsSpan().SequenceCompareTo(b))).ToList();

    public static List<ArtistGroup> Artists(IReadOnlyList<AlbumGroup> albums)
    {
        var groups = albums.Where(a => !a.IsCompilation).GroupBy(a => a.Artist, StringComparer.Ordinal).ToDictionary(g => g.Key, g => new ArtistGroup(g.Key, g.ToList(), []), StringComparer.Ordinal);
        foreach (var a in albums) foreach (var t in a.Tracks) foreach (var n in ArtistCredit.Names(t.Artist).Distinct())
            if (n != a.Artist && groups.TryGetValue(n, out var g)) g.Guests.Add(t);
        return groups.Values.OrderBy(g => g.Name, NaturalOrder.Shared).ToList();
    }

    public static List<CategoryGroup> Genres(IEnumerable<AlbumGroup> albums) => Categories(albums.Select(a => (a.Genre, a)));
    public static List<CategoryGroup> Composers(IEnumerable<AlbumGroup> albums, IReadOnlyDictionary<string, MusicEntry> apple) => Categories(albums.SelectMany(a => a.Tracks
        .SelectMany(t => (t.Composer ?? apple.GetValueOrDefault(t.Path)?.Composer ?? "").Split([';', '；', '/', '／', '、'], StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
        .Distinct().Select(n => (n, a))));

    private static List<CategoryGroup> Categories(IEnumerable<(string Name, AlbumGroup Album)> pairs) => pairs.GroupBy(p => p.Name, StringComparer.Ordinal)
        .Select(g => new CategoryGroup(g.Key, g.Select(p => p.Album).ToList())).OrderBy(c => c.Name == GenreName.Unclassified).ThenBy(c => c.Name, NaturalOrder.Shared).ToList();
}

/// <summary>Everything the pages of the local library need, worked out once in the background.</summary>
public sealed class LibraryIndex
{
    public const int RecentLimit = 120;
    public List<AlbumGroup> Albums { get; private init; } = [];
    public Dictionary<string, AlbumGroup> AlbumsByPath { get; } = new(Paths.Comparer);
    /// <summary>Also by the ids of albums merged into another, so an open page finds its way.</summary>
    public Dictionary<string, AlbumGroup> AlbumsById { get; } = new(Paths.Comparer);
    public List<ArtistGroup> Artists { get; private init; } = [];
    public Dictionary<string, ArtistGroup> ArtistsByName { get; private init; } = [];
    public List<CategoryGroup> Genres { get; private init; } = [];
    public List<CategoryGroup> Composers { get; private init; } = [];
    public List<AlbumGroup> Compilations { get; private init; } = [];
    public List<AlbumGroup> Recent { get; private init; } = [];
    public List<LibraryTrack> UnmatchedTracks { get; private init; } = [];
    public List<LibraryTrack> LocalOnlyTracks { get; set; } = [];
    public List<LibraryTrack> LinkedTracks { get; private init; } = [];
    public Dictionary<string, LibraryTrack> Duplicates { get; set; } = [];
    public List<MusicAlbum> MusicAlbums { get; private init; } = [];
    public Dictionary<string, MusicAlbum> MusicAlbumsByTrack { get; } = new(StringComparer.Ordinal);
    /// <summary>Albums of which Apple Music has only a part and the disk has more, by album id.</summary>
    public Dictionary<string, List<AlbumSong>> CompletedAlbums { get; private init; } = [];
    public MatchResolution Matches { get; private init; } = new();
    public QueueAlbums QueueAlbums { get; private init; } = new();

    public static LibraryIndex Build(IReadOnlyList<LibraryTrack> tracks, IReadOnlyDictionary<string, double> addedAt, IReadOnlyList<MusicEntry> library, MatchResolution matches,
        MatchDecisions decisions, AlbumMerges merges, IReadOnlyList<LibraryTrack>? all = null)
    {
        var apple = matches.Apple;
        // All also counts what the DAC cannot play, so that ids do not change with the device.
        var albums = Browser.Albums(tracks, addedAt, apple, merges, new(all ?? tracks, merges));
        var artists = Browser.Artists(albums);
        var musicAlbums = MusicRecents.AllAlbums(library);
        var owners = AlbumCompletion.Owners(musicAlbums, albums, matches.Matches, apple);
        var completed = AlbumCompletion.Songs(musicAlbums, albums, matches.Matches, apple, a => merges.Merges.ContainsKey(a.Id), owners);
        var index = new LibraryIndex
        {
            Albums = albums, Artists = artists, ArtistsByName = artists.ToDictionary(a => a.Name, StringComparer.Ordinal), Matches = matches,
            Genres = Browser.Genres(albums), Composers = Browser.Composers(albums, apple), Compilations = albums.Where(a => a.IsCompilation).ToList(),
            Recent = albums.OrderByDescending(a => a.AddedAt).Take(RecentLimit).ToList(),
            UnmatchedTracks = tracks.Where(t => !apple.ContainsKey(t.Path) && !decisions.LocalOnly.Contains(t.Path)).ToList(),
            LinkedTracks = tracks.Where(t => decisions.Links.ContainsKey(t.Path)).ToList(),
            LocalOnlyTracks = tracks.Where(t => decisions.LocalOnly.Contains(t.Path)).ToList(),
            MusicAlbums = musicAlbums,
            CompletedAlbums = completed,
            QueueAlbums = new(albums, musicAlbums, owners, completed),
        };
        foreach (var a in albums)
        {
            foreach (var t in a.Tracks) index.AlbumsByPath[t.Path] = a;
            index.AlbumsById[a.Id] = a;
            if (merges.Merges.TryGetValue(a.Id, out var m)) foreach (var f in m.Folders) index.AlbumsById[f] = a;
        }
        // A page that only knows the folder shows the largest album in it. A merged album keeps its own id.
        foreach (var a in albums.Where(a => a.SharesFolder).OrderByDescending(a => a.Tracks.Count)) index.AlbumsById.TryAdd(a.Folder, a);
        foreach (var a in musicAlbums) foreach (var e in a.Entries) index.MusicAlbumsByTrack[e.TrackId] = a;
        return index;
    }
}

/// <summary>A row on an album page: a song in Apple Music, or one that exists only as a file.</summary>
public sealed record AlbumSong(MusicEntry? Apple, LibraryTrack? Local)
{
    public bool IsLocalOnly => Apple == null;
    public double Duration => Apple?.Duration ?? Local!.Duration;
}

/// <summary>Apple Music often has only a part of an album that is complete on disk. The album page lists all of it.</summary>
public static class AlbumCompletion
{
    private const double SameSongTolerance = 4, SamePositionTolerance = 1;
    private const int MinimumAlignedSongs = 2, SingleLimit = 3;

    public static Dictionary<string, List<AlbumSong>> Songs(IReadOnlyList<MusicAlbum> albums, IReadOnlyList<AlbumGroup> local, IReadOnlyDictionary<string, LocalMatch> matches,
        IReadOnlyDictionary<string, MusicEntry> apple, Func<AlbumGroup, bool> merged, Dictionary<int, int>? owners = null)
    {
        var result = new Dictionary<string, List<AlbumSong>>(StringComparer.Ordinal);
        foreach (var g in (owners ?? Owners(albums, local, matches, apple)).GroupBy(o => o.Value))
        {
            var songs = Complete(albums[g.Key], g.Select(o => o.Key).Order().Select(i => local[i]).ToList(), matches, apple, merged);
            if (songs.Count > albums[g.Key].Entries.Count) result[albums[g.Key].Id] = songs;
        }
        return result;
    }

    /// <summary>Which Apple Music album each local album is, both by position. Those that fit none are left out.</summary>
    public static Dictionary<int, int> Owners(IReadOnlyList<MusicAlbum> albums, IReadOnlyList<AlbumGroup> local, IReadOnlyDictionary<string, LocalMatch> matches,
        IReadOnlyDictionary<string, MusicEntry> apple)
    {
        var groupByPath = new Dictionary<string, int>(Paths.Comparer);
        for (var i = 0; i < local.Count; i++) foreach (var t in local[i].Tracks) groupByPath[t.Path] = i;

        // A local album can fit the standard edition, the deluxe one and the single: it completes the one with the most songs.
        var owners = new Dictionary<int, (int Album, int Count, bool SameTitle)>();
        for (var a = 0; a < albums.Count; a++)
        {
            var groups = albums[a].Entries.Where(e => e.Album.Length > 0 && matches.TryGetValue(e.TrackId, out var m) && groupByPath.ContainsKey(m.Track.Path))
                .Select(e => (Entry: e, matches[e.TrackId].Track)).GroupBy(p => groupByPath[p.Track.Path]);
            foreach (var g in groups)
            {
                var pairs = g.ToList();
                if (!Belongs(local[g.Key], albums[a], pairs)) continue;
                var sameTitle = SearchText.Normalize(local[g.Key].Title) == SearchText.Normalize(albums[a].Title);
                if (owners.TryGetValue(g.Key, out var o) && (o.Count, o.SameTitle).CompareTo((pairs.Count, sameTitle)) >= 0) continue;
                owners[g.Key] = (a, pairs.Count, sameTitle);
            }
        }
        // Some tools split one album into folders by year; those without a match belong as well.
        foreach (var siblings in Enumerable.Range(0, local.Count).GroupBy(i => SearchText.Normalize(local[i].Title) + "\n" + SearchText.Normalize(local[i].Artist)))
        {
            var list = siblings.ToList();
            if (list.Count < 2) continue;
            var found = list.Where(owners.ContainsKey).Select(i => owners[i].Album).Distinct().ToList();
            if (found.Count != 1) continue;
            foreach (var i in list) if (!owners.ContainsKey(i) && !local[i].Tracks.Any(t => apple.ContainsKey(t.Path))) owners[i] = (found[0], 0, true);
        }

        return owners.ToDictionary(o => o.Key, o => o.Value.Album);
    }

    /// <summary>Songs on a "best of" match the original album too, so the name has to agree, or several positions.</summary>
    private static bool Belongs(AlbumGroup group, MusicAlbum album, List<(MusicEntry Entry, LibraryTrack Track)> pairs)
    {
        if (album.Title.EndsWith(" - Single", StringComparison.Ordinal) && group.Tracks.Count > SingleLimit) return false;
        if (TrackMatcher.IsLiveAlbum(group.Title) == TrackMatcher.IsLiveAlbum(album.Title) && TrackMatcher.SameAlbum(TrackMatcher.AlbumKey(album.Title), TrackMatcher.AlbumKey(group.Title))) return true;
        var aligned = pairs.Count(p => p.Entry.TrackNumber > 0 && p.Entry.TrackNumber == p.Track.TrackNumber);
        return !group.IsCompilation && aligned >= MinimumAlignedSongs && aligned == pairs.Count;
    }

    private sealed record Listed(TitleFingerprint Print, double Duration, int Disc, int Number)
    {
        public Listed(LibraryTrack t, (int Disc, int Number) shift) : this(TitleFingerprint.Of(t.Title), t.Duration, Math.Max(t.DiscNumber, 1) + shift.Disc, t.TrackNumber + shift.Number) { }
        public bool IsSameSong(Listed o)
        {
            if (!Print.Versions.Equals(o.Print.Versions) || !Print.Qualifiers.Equals(o.Print.Qualifiers)) return false;
            var d = Duration == 0 || o.Duration == 0 ? 0 : Math.Abs(Duration - o.Duration);
            // Two movements called Allegro differ in length: different pieces.
            if (Print.Core == o.Print.Core) return d <= SameSongTolerance;
            return Disc == o.Disc && Number == o.Number && Number > 0 && Duration > 0 && o.Duration > 0 && d <= SamePositionTolerance;
        }
    }

    private static List<AlbumSong> Complete(MusicAlbum album, List<AlbumGroup> groups, IReadOnlyDictionary<string, LocalMatch> matches, IReadOnlyDictionary<string, MusicEntry> apple, Func<AlbumGroup, bool> merged)
    {
        var rows = album.Entries.Select((e, i) => (Song: new AlbumSong(e, null), Disc: Math.Max(e.DiscNumber, 1), Number: e.TrackNumber, Order: i)).ToList();
        var listed = album.Entries.Select(e => new Listed(TitleFingerprint.Of(e.Title), e.Duration, Math.Max(e.DiscNumber, 1), e.TrackNumber)).ToList();
        var ids = album.Entries.Select(e => e.TrackId).ToHashSet(StringComparer.Ordinal);
        var used = album.Entries.Select(e => matches.GetValueOrDefault(e.TrackId)?.Track.Path).OfType<string>().ToHashSet(Paths.Comparer);
        var candidates = new List<(LibraryTrack Track, (int, int) Shift)>();
        foreach (var g in groups)
        {
            var shift = Shift(g, album.Entries, matches);
            var matched = g.Tracks.Where(t => used.Contains(t.Path)).ToList();
            listed.AddRange(matched.Select(t => new Listed(t, shift)));
            // A folder can hold several singles; only this album's songs count.
            var names = matched.Select(t => t.Album).Append(album.Title).Select(TrackMatcher.AlbumKey).ToHashSet(StringComparer.Ordinal);
            var isMerged = merged(g);
            candidates.AddRange(g.Tracks.Where(t => !used.Contains(t.Path) && (isMerged || TrackMatcher.AlbumKey(t.Album) is var n && (n.Length == 0 || names.Any(x => TrackMatcher.SameAlbum(x, n))))).Select(t => (t, shift)));
        }
        var order = album.Entries.Count;
        // The better format first, then other copies of the song are left out.
        foreach (var (track, shift) in candidates.OrderByDescending(c => (long)c.Track.SampleRate * c.Track.Bits))
        {
            var item = new Listed(track, shift);
            if (listed.Any(item.IsSameSong)) continue;
            listed.Add(item);
            // On another album in Apple Music: it can still be streamed.
            if (apple.TryGetValue(track.Path, out var e)) { if (!ids.Add(e.TrackId)) continue; rows.Add((new(e, null), item.Disc, item.Number, order++)); }
            else rows.Add((new(null, track), item.Disc, item.Number, order++));
        }
        return rows.OrderBy(r => r.Disc).ThenBy(r => r.Number).ThenBy(r => r.Order).Select(r => r.Song).ToList();
    }

    /// <summary>Disc and track numbers that are off by a constant (each folder starting at 1) are translated.</summary>
    private static (int, int) Shift(AlbumGroup group, List<MusicEntry> entries, IReadOnlyDictionary<string, LocalMatch> matches)
    {
        var paths = group.Tracks.Select(t => t.Path).ToHashSet(Paths.Comparer);
        var shifts = entries.Where(e => e.TrackNumber > 0 && matches.TryGetValue(e.TrackId, out var m) && paths.Contains(m.Track.Path) && m.Track.TrackNumber > 0)
            .Select(e => (e, matches[e.TrackId].Track)).Select(p => (Math.Max(p.e.DiscNumber, 1) - Math.Max(p.Track.DiscNumber, 1), p.e.TrackNumber - p.Track.TrackNumber)).Distinct().ToList();
        return shifts.Count == 1 ? shifts[0] : (0, 0);
    }
}
