using System.Text.RegularExpressions;

namespace LosslessCompanion;

/// <summary>The names and artists that tell one album from another.</summary>
public sealed class AlbumIdentity
{
    public HashSet<string> Names { get; init; } = new(StringComparer.Ordinal);
    public HashSet<string> Artists { get; init; } = new(StringComparer.Ordinal);

    /// <summary>Songs without an album tag do not count: their name was filled in from the folder.</summary>
    public static AlbumIdentity Of(IEnumerable<LibraryTrack> tracks)
    {
        var result = new AlbumIdentity();
        foreach (var t in tracks.Where(t => t.HasAlbumTag != false))
        {
            result.Names.UnionWith(new[] { TrackMatcher.AlbumKey(t.Album), AlbumFolderSplit.Key(t.Album) }.Where(n => n.Length > 0));
            result.Artists.UnionWith(TrackMatcher.ArtistSet(t.Artist));
            result.Artists.UnionWith(TrackMatcher.ArtistSet(t.AlbumArtist ?? ""));
        }
        return result;
    }

    public void UnionWith(AlbumIdentity other) { Names.UnionWith(other.Names); Artists.UnionWith(other.Artists); }
    public bool SharesName(AlbumIdentity other) => Names.Any(n => other.Names.Any(o => TrackMatcher.SameAlbum(n, o)));
    public bool SharesArtist(AlbumIdentity other) => TrackMatcher.Overlaps(Artists, other.Artists);

    /// <summary>Names nothing alike and no artist in common. Without tags on one side nothing can be told.</summary>
    public bool IsUnrelatedTo(AlbumIdentity other) => Names.Count > 0 && other.Names.Count > 0 && Artists.Count > 0 && other.Artists.Count > 0 && !SharesName(other) && !SharesArtist(other);
}

/// <summary>Which songs the user merged, so that another album put into one of the folders later does not join them.</summary>
public sealed class MergedContents
{
    public AlbumIdentity Album { get; init; } = new();
    private readonly HashSet<string> files = new(Paths.Comparer);
    /// <summary>After new tags, names and artists may all differ; the file is still the same.</summary>
    public HashSet<string> Files { get => files; init => files = new(value, Paths.Comparer); }

    public static MergedContents Of(IEnumerable<LibraryTrack> tracks)
    {
        var list = tracks.ToList();
        return new() { Album = AlbumIdentity.Of(list), Files = list.Select(t => t.Path).ToHashSet() };
    }

    /// <summary>Put into the folder after the merge, and unrelated by name and artist.</summary>
    public bool IsStray(IReadOnlyCollection<LibraryTrack> tracks) => !tracks.Any(t => Files.Contains(t.Path)) && AlbumIdentity.Of(tracks).IsUnrelatedTo(Album);

    public MergedContents Union(MergedContents other)
    {
        var album = new AlbumIdentity();
        album.UnionWith(Album);
        album.UnionWith(other.Album);
        return new() { Album = album, Files = [.. Files, .. other.Files] };
    }
}

/// <summary>
/// Which album each file belongs to. The folder decides, but one folder may hold several albums or singles, which their tags tell apart.
/// Disc folders and merged folders go by folder, so unrelated albums in them are set apart as well.
/// </summary>
public sealed class AlbumGrouping
{
    /// <summary>No path contains it.</summary>
    private const char Separator = '\u001F';

    private readonly Dictionary<string, string> owners;
    /// <summary>The album of each file before merges: the folder itself, when it holds one album.</summary>
    private readonly Dictionary<string, string> parts = new(Paths.Comparer);

    /// <summary>The tracks must be the whole library: from a part of it the same album would get another id.</summary>
    public AlbumGrouping(IEnumerable<LibraryTrack> tracks, AlbumMerges merges)
    {
        owners = merges.Owners();
        foreach (var group in tracks.GroupBy(Browser.AlbumFolder, Paths.Comparer))
        {
            var (folder, members) = (group.Key, group.ToList());
            Dictionary<string, string>? split;
            if (owners.ContainsKey(folder))
                // A folder that the user merged as a whole stays; only what came later and is unrelated is set apart.
                split = merges.Containing(folder)?.Contents is { } contents ? AlbumFolderSplit.Strays(members, folder, contents) : null;
            else split = AlbumFolderSplit.Keys(members, folder) ?? MergedKey(members, folder);
            foreach (var t in members) parts[t.Path] = split != null && split.TryGetValue(t.Path, out var key) ? folder + Separator + key : folder;
        }
    }

    /// <summary>The album before merges.</summary>
    public string Part(LibraryTrack t) => parts.GetValueOrDefault(t.Path) ?? Browser.AlbumFolder(t);
    /// <summary>The album as shown.</summary>
    public string Group(string part) => owners.GetValueOrDefault(part, part);

    /// <summary>After the other albums left the folder, the one that was merged on its own is still known.</summary>
    private Dictionary<string, string>? MergedKey(List<LibraryTrack> tracks, string folder) =>
        tracks.Select(t => AlbumFolderSplit.Key(t.Album)).Distinct().Order(StringComparer.Ordinal).FirstOrDefault(k => owners.ContainsKey(folder + Separator + k)) is { } key
            ? AlbumFolderSplit.Every(tracks, key) : null;

    public static string Folder(string id) => id.IndexOf(Separator) is >= 0 and var at ? id[..at] : id;
}

/// <summary>The albums in one folder.</summary>
public static partial class AlbumFolderSplit
{
    private sealed class Part
    {
        public readonly string Key;
        public readonly AlbumIdentity Identity;
        private readonly HashSet<(int, int)> positions;
        public List<LibraryTrack> Tracks;

        public Part(string key, List<LibraryTrack> tracks)
        {
            (Key, Tracks, Identity) = (key, tracks, AlbumIdentity.Of(tracks));
            positions = tracks.Where(t => t.TrackNumber > 0).Select(t => (Math.Max(t.DiscNumber, 1), t.TrackNumber)).ToHashSet();
        }

        public bool IsSameAlbum(Part other) => !positions.Overlaps(other.positions) && Identity.SharesArtist(other.Identity) && Identity.SharesName(other.Identity);

        public void Absorb(Part other)
        {
            Identity.UnionWith(other.Identity);
            positions.UnionWith(other.positions);
            Tracks = [.. Tracks, .. other.Tracks];
        }
    }

    /// <summary>With this many disc folders, each a different album, it is a box set.</summary>
    private const int BoxSetDiscs = 3;

    /// <summary>Null when it is all one album, otherwise the key of the album of every path.</summary>
    public static Dictionary<string, string>? Keys(List<LibraryTrack> tracks, string folder)
    {
        if (tracks.Select(t => t.Album).Distinct().Count() < 2) return null;
        var folderName = Path.GetFileName(folder);
        var certain = tracks.Where(t => HasOwnAlbum(t, folderName)).ToList();
        var parts = Joined(certain.Where(t => Paths.Same(t.Folder, folder)));
        // As the loose files were, before any disc joins them.
        var only = parts.Count == 1 ? AlbumIdentity.Of(parts[0].Tracks) : null;
        foreach (var disc in Discs(certain.Where(t => !Paths.Same(t.Folder, folder)), tracks, folderName))
        {
            if (parts.Find(p => p.Identity.SharesName(disc.Identity)) is { } same) same.Absorb(disc);
            else if (only != null && !only.IsUnrelatedTo(disc.Identity)) parts[0].Absorb(disc);
            else parts.Add(disc);
        }
        if (parts.Count < 2) return null;

        var keys = new Dictionary<string, string>(Paths.Comparer);
        foreach (var p in parts) foreach (var t in p.Tracks) keys[t.Path] = p.Key;
        // Files that cannot be told follow the album of the same name, or stay on their own rather than being forced into another.
        foreach (var t in tracks.Where(t => !keys.ContainsKey(t.Path)))
        {
            var name = Key(t.Album);
            keys[t.Path] = parts.Find(p => p.Identity.Names.Contains(name))?.Key ?? "";
        }
        return keys;
    }

    /// <summary>In a merged folder, the albums that have nothing to do with the merge. Null when there is none.</summary>
    public static Dictionary<string, string>? Strays(List<LibraryTrack> tracks, string folder, MergedContents contents)
    {
        var strays = tracks.GroupBy(t => Key(t.Album)).Select(g => g.ToList()).Where(contents.IsStray).SelectMany(g => g).ToList();
        return strays.Count == 0 ? null : Keys(strays, folder) ?? Every(strays, Key(strays[0].Album));
    }

    public static Dictionary<string, string> Every(IEnumerable<LibraryTrack> tracks, string key) => tracks.DistinctBy(t => t.Path, Paths.Comparer).ToDictionary(t => t.Path, _ => key, Paths.Comparer);

    /// <summary>Disc folders belong to the album above, unless names and artists are unrelated and neither is named after that folder.</summary>
    private static List<Part> Discs(IEnumerable<LibraryTrack> tagged, List<LibraryTrack> tracks, string folderName)
    {
        var parent = TrackMatcher.AlbumKey(folderName);
        var folders = tagged.GroupBy(t => t.Folder, Paths.Comparer).OrderBy(g => g.Key, NaturalOrder.Shared).ToList();
        var groups = new List<(Part Part, bool Named)>();
        foreach (var songs in folders)
        {
            var disc = new Part(MostCommonKey(songs), [.. songs]);
            // Untagged files of a disc go with that disc.
            disc.Tracks = tracks.Where(t => Paths.Same(t.Folder, songs.Key)).ToList();
            var named = disc.Identity.Names.Any(n => TrackMatcher.SameAlbum(parent, n));
            var others = new List<(Part, bool)>();
            foreach (var g in groups)
            {
                if ((g.Named && named) || !g.Part.Identity.IsUnrelatedTo(disc.Identity))
                {
                    named |= g.Named;
                    g.Part.Absorb(disc);
                    disc = g.Part;
                }
                else others.Add(g);
            }
            groups = [.. others, (disc, named)];
        }
        if (groups.Count != folders.Count || groups.Count < BoxSetDiscs) return groups.Select(g => g.Part).ToList();
        foreach (var g in groups.Skip(1)) groups[0].Part.Absorb(g.Part);
        return [groups[0].Part];
    }

    private static string MostCommonKey(IEnumerable<LibraryTrack> tracks) =>
        tracks.GroupBy(t => Key(t.Album)).OrderByDescending(g => g.Count()).ThenBy(g => g.Key, StringComparer.Ordinal).First().Key;

    /// <summary>The album tag only tells albums apart when it is really there, not filled in from the folder.</summary>
    private static bool HasOwnAlbum(LibraryTrack t, string folderName) => Key(t.Album).Length > 0 &&
        // An old index whose tags were not read again: the folder's name and no other tag means it was filled in.
        (t.HasAlbumTag ?? (t.Album != folderName || t.AlbumArtist != null || t.Genre != null || t.Year != 0));

    /// <summary>One name is one album whatever the artists, so compilations stay whole. Names that only partly agree need a common artist and no track twice.</summary>
    private static List<Part> Joined(IEnumerable<LibraryTrack> tracks)
    {
        var parts = new List<Part>();
        foreach (var part in tracks.GroupBy(t => Key(t.Album)).OrderByDescending(g => g.Count()).ThenBy(g => g.Key, StringComparer.Ordinal).Select(g => new Part(g.Key, [.. g])))
        {
            if (parts.Find(p => p.IsSameAlbum(part)) is { } same) same.Absorb(part);
            else parts.Add(part);
        }
        return parts;
    }

    [GeneratedRegex(@"[\s\-–—:：,，(\[（【]*(?:\b(?:disc|disk|cd|dvd)\s*(?:[0-9０-９]+|one|two|three|four)\b|ディスク\s*[0-9０-９]+|第\s*[0-9０-９一二三四五六七八九十]+\s*[碟枚片]).*$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)] private static partial Regex Disc();
    [GeneratedRegex(@"\s+-\s+(?:single|ep)\s*$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)] private static partial Regex Release();

    public static string WithoutDisc(string album) => Disc().Replace(album, "");

    /// <summary>Without disc numbers and endings such as Single or EP. A name made of symbols keeps them.</summary>
    public static string Key(string album)
    {
        var folded = SearchText.Normalize(Release().Replace(Disc().Replace(album, ""), ""));
        var compact = TitleFingerprint.Compact(folded);
        return compact.Length == 0 ? folded.Trim() : compact;
    }
}
