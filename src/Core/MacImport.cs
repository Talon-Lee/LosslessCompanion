using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace LosslessCompanion;

public sealed class ImportTally(string kind)
{
    public string Kind { get; } = kind;
    public int Total, Imported, AlreadyThere;
    public List<(string Path, string Reason)> Kept { get; } = [];
    public List<(string Path, string Reason)> Failed { get; } = [];
    /// <summary>Imported, but the song is not in the library here: only its text can find it.</summary>
    public List<string> ByTextOnly { get; } = [];
}

/// <summary>Each store is null when nothing in it changes.</summary>
public sealed class ImportResult
{
    public ImportTally Links { get; } = new("links");
    public ImportTally LocalOnly { get; } = new("local-only marks");
    public ImportTally MergedAlbums { get; } = new("album merges");
    public ImportTally PlayCounts { get; } = new("play counts");
    public ImportTally FolderLists { get; } = new("folder playlists");
    public List<string> Unreadable { get; } = [];
    public List<string> Absent { get; } = [];
    public MatchDecisions? Decisions;
    public AlbumMerges? Merges;
    public Dictionary<string, PlayRecord>? Plays;
    public List<FolderPlaylist>? Folders;

    public IEnumerable<string> Report()
    {
        foreach (var f in Absent) yield return $"not in the Mac folder: {f}";
        foreach (var f in Unreadable) yield return $"could not be read: {f}";
        foreach (var t in new[] { Links, LocalOnly, MergedAlbums, PlayCounts, FolderLists })
        {
            yield return $"{t.Kind}: total {t.Total}, imported {t.Imported}, already there {t.AlreadyThere}, kept as it is here {t.Kept.Count}, not carried over {t.Failed.Count}";
            foreach (var p in t.ByTextOnly) yield return $"  imported by text only, song not found: {p}";
            foreach (var (p, why) in t.Kept) yield return $"  kept: {p} ({why})";
            foreach (var (p, why) in t.Failed) yield return $"  not carried over: {p} ({why})";
        }
    }
}

/// <summary>Brings what was decided in the Mac app to the data folder here. What is already here wins, and a second run changes nothing.</summary>
public static class MacImport
{
    // Both apps use the same names.
    private const string ReviewFile = "match-review-v1.json", MergeFile = "album-merges-v1.json", PlayFile = "play-counts-v1.json", FolderFile = "folder-playlists-v1.json", LibraryFile = "library-v1.json";

    // As Swift's JSONEncoder writes them: names as in the source, a Set as an array, a Date as seconds since 2001.
    private sealed record MacLink(string Path, string TrackID, string Title, string Artist, string Album, double Duration);
    private sealed record MacDecisions(Dictionary<string, MacLink>? Links, List<string>? LocalOnly);
    private sealed record MacMerge(List<string>? Folders, string? Title);
    private sealed record MacMerges(Dictionary<string, MacMerge>? Merges);
    private sealed record MacPlay(int Count, double LastPlayed);
    private sealed record MacFolder(string Id, string Name, string Folder);

    private static readonly JsonSerializerOptions Swift = new() { PropertyNameCaseInsensitive = true };
    private static readonly DateTime Reference = new(2001, 1, 1, 0, 0, 0, DateTimeKind.Utc);

    public static ImportResult Run(string macFolder, string macRoot, string windowsRoot, string dataFolder, MusicSnapshot music)
    {
        var index = Own<List<CacheEntry>>(dataFolder, LibraryFile) ?? throw new InvalidDataException($"No {LibraryFile} in {dataFolder}: let the app scan the music first");
        var paths = new PathMap(macRoot, windowsRoot, index.Where(e => e.Track != null).Select(e => e.Path));
        var songs = new SongFinder(music);
        var r = new ImportResult();

        T? Mac<T>(string name) where T : class
        {
            var file = Path.Combine(macFolder, name);
            if (!File.Exists(file)) { r.Absent.Add(name); return null; }
            try { return JsonSerializer.Deserialize<T>(File.ReadAllBytes(file), Swift); }
            catch (JsonException) { r.Unreadable.Add(name); return null; }
        }
        if (!Directory.Exists(macFolder)) throw new DirectoryNotFoundException($"No folder {macFolder}");

        if (Mac<MacDecisions>(ReviewFile) is { } decisions) Decide(decisions, Own<MatchDecisions>(dataFolder, ReviewFile) ?? new(), paths, songs, r);
        if (Mac<MacMerges>(MergeFile) is { } merges) Merge(merges, Own<AlbumMerges>(dataFolder, MergeFile) ?? new(), paths, r);
        if (Mac<Dictionary<string, MacPlay>>(PlayFile) is { } plays) Count(plays, Own<Dictionary<string, PlayRecord>>(dataFolder, PlayFile) ?? [], paths, r);
        if (Mac<List<MacFolder>>(FolderFile) is { } folders) Lists(folders, Own<List<FolderPlaylist>>(dataFolder, FolderFile) ?? [], paths, r);
        return r;
    }

    /// <summary>A file here that cannot be read must not be written over.</summary>
    private static T? Own<T>(string folder, string name) where T : class
    {
        var file = Path.Combine(folder, name);
        if (!File.Exists(file)) return null;
        return Store.Read<T>(file) ?? throw new InvalidDataException($"Cannot read {file}");
    }

    /// <summary>Copies what is about to change, then writes it. The folder with the copies, or null when nothing changes.</summary>
    public static string? Write(string dataFolder, ImportResult r, DateTime now)
    {
        var changes = new List<(string Name, Action<string> Write)>();
        if (r.Decisions is { } d) changes.Add((ReviewFile, f => Store.Write(f, d)));
        if (r.Merges is { } m) changes.Add((MergeFile, f => Store.Write(f, m)));
        if (r.Plays is { } p) changes.Add((PlayFile, f => Store.Write(f, p)));
        if (r.Folders is { } l) changes.Add((FolderFile, f => Store.Write(f, l)));
        if (changes.Count == 0) return null;
        var backup = Path.Combine(dataFolder, $"Before-import-{now:yyyyMMdd-HHmmss}");
        Directory.CreateDirectory(backup);
        foreach (var (name, _) in changes) if (File.Exists(Path.Combine(dataFolder, name))) File.Copy(Path.Combine(dataFolder, name), Path.Combine(backup, name));
        foreach (var (name, write) in changes) write(Path.Combine(dataFolder, name));
        return backup;
    }

    private static void Decide(MacDecisions mac, MatchDecisions own, PathMap paths, SongFinder songs, ImportResult r)
    {
        var links = new Dictionary<string, ManualLink>(own.Links, Paths.Comparer);
        var localOnly = new HashSet<string>(own.LocalOnly, Paths.Comparer);
        static bool SameSong(ManualLink a, string id, string key, double duration) =>
            a.TrackId == id || (ManualLink.SongKey(a.Title, a.Artist, a.Album) == key && Math.Abs(a.Duration - duration) <= 3);

        foreach (var (at, l) in (mac.Links ?? []).OrderBy(x => x.Key, StringComparer.Ordinal))
        {
            var t = r.Links;
            t.Total++;
            var (path, why) = paths.File(at);
            if (path == null) { t.Failed.Add((paths.Show(at), why)); continue; }
            var song = songs.Find(l.Title, l.Artist, l.Album, l.Duration);
            // MatchResolver finds a link by the song's text too, so one with an id that nothing has still works.
            var link = song != null ? new ManualLink(path, song.TrackId, song.Title, song.Artist, song.Album, song.Duration)
                : new ManualLink(path, "MAC:" + l.TrackID, l.Title, l.Artist, l.Album, l.Duration);
            var key = ManualLink.SongKey(link.Title, link.Artist, link.Album);
            var macKey = ManualLink.SongKey(l.Title, l.Artist, l.Album);
            if (links.TryGetValue(path, out var here))
            {
                if (SameSong(here, link.TrackId, key, link.Duration) || SameSong(here, link.TrackId, macKey, l.Duration)) t.AlreadyThere++;
                else t.Kept.Add((paths.Show(at), "this file is linked to another song"));
            }
            else if (localOnly.Contains(path)) t.Kept.Add((paths.Show(at), "marked local only here"));
            else if (links.Values.Any(o => SameSong(o, link.TrackId, key, link.Duration))) t.Kept.Add((paths.Show(at), "the song is linked to another file"));
            else
            {
                links[path] = link;
                t.Imported++;
                if (song == null) t.ByTextOnly.Add(paths.Show(at));
            }
        }
        foreach (var at in (mac.LocalOnly ?? []).Order(StringComparer.Ordinal))
        {
            var t = r.LocalOnly;
            t.Total++;
            var (path, why) = paths.File(at);
            if (path == null) t.Failed.Add((paths.Show(at), why));
            else if (links.ContainsKey(path)) t.Kept.Add((paths.Show(at), "linked here"));
            else if (localOnly.Add(path)) t.Imported++;
            else t.AlreadyThere++;
        }
        if (r.Links.Imported + r.LocalOnly.Imported > 0) r.Decisions = new() { Links = links, LocalOnly = localOnly };
    }

    private static void Merge(MacMerges mac, AlbumMerges own, PathMap paths, ImportResult r)
    {
        var merges = new Dictionary<string, AlbumMerge>(own.Merges, Paths.Comparer);
        var t = r.MergedAlbums;
        foreach (var (target, m) in (mac.Merges ?? []).OrderBy(x => x.Key, StringComparer.Ordinal))
        {
            t.Total++;
            var found = (m.Folders ?? []).Select(f => (Mac: f, Here: paths.Folder(f))).ToList();
            // All of it or nothing: a part would stand in the way of the whole once the rest has been copied.
            var missing = found.Where(f => f.Here.Path == null).Select(f => $"{f.Here.Why}: {paths.Show(f.Mac)}").ToList();
            var folders = found.Select(f => f.Here.Path).OfType<string>().Distinct(Paths.Comparer).ToList();
            if (missing.Count > 0 || folders.Count < 2) { t.Failed.Add((paths.Show(target), missing.Count > 0 ? string.Join("; ", missing) : "fewer than two folders here")); continue; }
            var taken = merges.Values.Where(o => o.Folders.Intersect(folders, Paths.Comparer).Any()).ToList();
            if (taken.Count == 0 && !merges.ContainsKey(folders[0])) { merges[folders[0]] = new(folders, m.Title); t.Imported++; }
            else if (taken.Count == 1 && !folders.Except(taken[0].Folders, Paths.Comparer).Any()) t.AlreadyThere++;
            else t.Kept.Add((paths.Show(target), "merged differently here"));
        }
        if (t.Imported > 0) r.Merges = new() { Merges = merges };
    }

    private static void Count(Dictionary<string, MacPlay> mac, Dictionary<string, PlayRecord> own, PathMap paths, ImportResult r)
    {
        var plays = new Dictionary<string, PlayRecord>(own, Paths.Comparer);
        var t = r.PlayCounts;
        foreach (var (at, p) in mac.OrderBy(x => x.Key, StringComparer.Ordinal))
        {
            t.Total++;
            var (path, why) = paths.File(at);
            if (path == null) { t.Failed.Add((paths.Show(at), why)); continue; }
            var played = Reference.AddSeconds(p.LastPlayed);
            var old = plays.GetValueOrDefault(path);
            var merged = old == null ? new(p.Count, played) : new PlayRecord(Math.Max(old.Count, p.Count), old.LastPlayed > played ? old.LastPlayed : played);
            if (merged == old) t.AlreadyThere++;
            else { plays[path] = merged; t.Imported++; }
        }
        if (t.Imported > 0) r.Plays = plays;
    }

    private static void Lists(List<MacFolder> mac, List<FolderPlaylist> own, PathMap paths, ImportResult r)
    {
        var lists = own.ToList();
        var t = r.FolderLists;
        foreach (var p in mac)
        {
            t.Total++;
            var (folder, why) = paths.Folder(p.Folder);
            if (folder == null) t.Failed.Add((paths.Show(p.Folder), why));
            else if (lists.Any(o => Paths.Same(o.Folder, folder))) t.AlreadyThere++;
            else
            {
                lists.Add(new(lists.Any(o => o.Id == p.Id) ? Guid.NewGuid().ToString("N") : p.Id, p.Name, folder));
                t.Imported++;
            }
        }
        if (t.Imported > 0) r.Folders = lists;
    }
}

/// <summary>Where a file or folder of the Mac is in the library here. Works on the stored index only.</summary>
public sealed class PathMap
{
    private sealed record Target(string Path, string[] Parts);

    private readonly string[] macRoot;
    private readonly List<Target> files = [], folders = [];

    public PathMap(string macRoot, string windowsRoot, IEnumerable<string> index)
    {
        this.macRoot = Split(macRoot, '/');
        var root = Split(windowsRoot, '/', '\\');
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var path in index)
        {
            var parts = Split(path, '/', '\\');
            if (parts.Length <= root.Length || !root.Select((p, i) => Same(p, parts[i])).All(x => x)) continue;
            files.Add(new(path, parts[root.Length..]));
            // The folders above, cut out of the path itself so that they are written as the library writes them.
            var folder = path;
            for (var n = parts.Length - 1; n >= root.Length; n--)
            {
                folder = folder[..folder.LastIndexOfAny(['/', '\\'])];
                if (!seen.Add(folder)) break;
                folders.Add(new(folder, parts[root.Length..n]));
            }
        }
    }

    public (string? Path, string Why) File(string mac) => Find(mac, files, byName: true, "file missing");
    public (string? Path, string Why) Folder(string mac) => Find(mac, folders, byName: false, "folder missing");

    /// <summary>Below the Mac's music folder, or the whole path when it is elsewhere.</summary>
    public string Show(string mac) => Relative(mac) is { Length: > 0 } r ? string.Join('/', r) : mac;

    private string[]? Relative(string mac)
    {
        var parts = Split(mac, '/');
        return parts.Length >= macRoot.Length && macRoot.Select((p, i) => Same(p, parts[i])).All(x => x) ? parts[macRoot.Length..] : null;
    }

    private (string?, string) Find(string mac, List<Target> targets, bool byName, string missing)
    {
        if (Relative(mac) is not { } wanted) return (null, "outside the Mac music folder");
        var found = targets.Where(t => t.Parts.Length == wanted.Length && t.Parts.Select((p, i) => Same(p, wanted[i])).All(x => x)).ToList();
        if (found.Count == 0)
        {
            var loose = wanted.Select(Loose).ToArray();
            found = targets.Where(t => t.Parts.Length == loose.Length && t.Parts.Select((p, i) => loose[i].IsMatch(p)).All(x => x)).ToList();
            if (found.Count == 0 && byName && loose.Length > 1)
                found = targets.Where(t => t.Parts.Length > 1 && loose[^1].IsMatch(t.Parts[^1]) && loose[^2].IsMatch(t.Parts[^2])).ToList();
        }
        return found.Count == 1 ? (found[0].Path, "") : (null, found.Count == 0 ? missing : "ambiguous");
    }

    private static string[] Split(string path, params char[] separators) => path.Normalize(NormalizationForm.FormC).Split(separators, StringSplitOptions.RemoveEmptyEntries);
    private static bool Same(string a, string b) => string.Equals(a, b, StringComparison.OrdinalIgnoreCase);

    /// <summary>A copy may have dropped what Windows does not allow, or put another sign there; never a letter or a digit.</summary>
    private static Regex Loose(string part)
    {
        const string Stand = @"[^\p{L}\p{Nd}]{0,2}";
        var core = part.TrimEnd('.', ' ');
        var pattern = string.Concat(core.Select(c => c is ':' or '?' or '"' or '*' or '<' or '>' or '|' or '\\' || char.IsControl(c) ? Stand : Regex.Escape(c.ToString())));
        return new($"^{pattern}{(core.Length < part.Length ? @"[._ \-]{0,2}" : "")}$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
    }
}

/// <summary>The Mac's ids mean nothing here, so a song is found by what it is.</summary>
public sealed class SongFinder
{
    private readonly ILookup<string, MusicEntry> bySong, byTitle;

    public SongFinder(MusicSnapshot music)
    {
        var all = music.Library.Concat(music.Playlists.SelectMany(p => p.Entries)).DistinctBy(e => e.TrackId).ToList();
        bySong = all.ToLookup(e => ManualLink.SongKey(e.Title, e.Artist, e.Album));
        byTitle = all.ToLookup(e => SearchText.Normalize($"{e.Title}\n{e.Artist}"));
    }

    public MusicEntry? Find(string title, string artist, string album, double duration)
    {
        var same = bySong[ManualLink.SongKey(title, artist, album)].ToList();
        if (same.Count == 1) return same[0];
        if (same.Where(e => Math.Abs(e.Duration - duration) <= 3).MinBy(e => Math.Abs(e.Duration - duration)) is { } closest) return closest;
        var near = byTitle[SearchText.Normalize($"{title}\n{artist}")].Where(e => duration > 0 && e.Duration > 0 && Math.Abs(e.Duration - duration) <= 2).Take(2).ToList();
        return near.Count == 1 ? near[0] : null;
    }
}
