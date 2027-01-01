namespace LosslessCompanion;

public static class AppPaths
{
    /// <summary>LC_DATA points tests and previews somewhere else, so they never touch the user's data.</summary>
    public static readonly string Support = Environment.GetEnvironmentVariable("LC_DATA") is { Length: > 0 } d ? d
        : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "LosslessCompanion");
    public static string File(string name) => Path.Combine(Support, name);
    public static string Loudness => Path.Combine(Support, "Cache", "Loudness-v1");
    public static string Artwork => Path.Combine(Support, "Cache", "Artwork-v1");
    public static string Updates => Path.Combine(Support, "Cache", "Updates");
}

public sealed record PlayRecord(int Count, DateTime LastPlayed);

/// <summary>Kept here and not in the files: writing to them would change their date with every play.</summary>
public sealed class PlayCountStore(string file)
{
    private readonly Dictionary<string, PlayRecord> records = new((Store.Read<Dictionary<string, PlayRecord>>(file) ?? []).Where(r => r.Value != null), Paths.Comparer);
    public event Action? Changed;
    public int Count(string path) => records.TryGetValue(path, out var r) ? r.Count : 0;
    public PlayRecord? Of(string path) => records.GetValueOrDefault(path);
    public IEnumerable<(string Path, PlayRecord Record)> All => records.Select(r => (r.Key, r.Value));

    public void Record(string path, DateTime at)
    {
        records[path] = new(Count(path) + 1, at);
        Store.TryWrite(file, records);
        Changed?.Invoke();
    }

    public void Apply(IEnumerable<FileMove> moves)
    {
        foreach (var m in moves) if (records.Remove(m.From, out var r)) records[m.To] = r;
        Store.TryWrite(file, records);
    }
}

public sealed class AlbumMergeStore(string file)
{
    public AlbumMerges Merges { get; private set; } = new() { Merges = new(Store.Read<AlbumMerges>(file)?.Merges?.Where(m => m.Value?.Folders != null) ?? [], Paths.Comparer) };
    public event Action? Changed;
    private void Set(AlbumMerges m) { Merges = m; Store.TryWrite(file, m); Changed?.Invoke(); }
    public void Merge(string target, IEnumerable<string> sources, string? title, MergedContents? contents = null) => Set(Merges.Merge(target, sources, title, contents));
    public void LearnContents(IReadOnlyList<LibraryTrack> tracks) { if (Merges.LearnContents(tracks) is var m && m != Merges) Set(m); }
    public void Split(string target) => Set(Merges.Split(target));
    public void Remove(IReadOnlyList<string> folders, string target) => Set(Merges.Remove(folders, target));
}

public sealed record FolderPlaylist(string Id, string Name, string Folder);

/// <summary>A folder shown as a playlist. Only the folder is stored; the songs come from the library each time.</summary>
public sealed class FolderPlaylistStore(string file)
{
    private readonly List<FolderPlaylist> list = Store.Read<List<FolderPlaylist>>(file)?.Where(p => p is { Name: not null, Folder: not null }).ToList() ?? [];
    public IReadOnlyList<FolderPlaylist> Playlists => list;
    public event Action? Changed;
    private void Save() { Store.TryWrite(file, list); Changed?.Invoke(); }

    public FolderPlaylist Add(string folder)
    {
        if (list.FirstOrDefault(p => Paths.Same(p.Folder, folder)) is { } known) return known;
        var p = new FolderPlaylist(Guid.NewGuid().ToString("N"), Path.GetFileName(folder.TrimEnd(Path.DirectorySeparatorChar)), folder);
        list.Add(p);
        Save();
        return p;
    }

    public void Rename(string id, string name)
    {
        var i = list.FindIndex(p => p.Id == id);
        if (i < 0 || name.Trim().Length == 0) return;
        list[i] = list[i] with { Name = name.Trim() };
        Save();
    }

    public void Remove(string id) { if (list.RemoveAll(p => p.Id == id) > 0) Save(); }

    /// <summary>Folder by folder, or the first tracks of all albums would come in a row.</summary>
    public static List<LibraryTrack> Tracks(string folder, IEnumerable<LibraryTrack> all) => all.Where(t => Paths.IsInside(t.Path, folder))
        .OrderBy(t => t.Folder, NaturalOrder.Shared).ThenBy(t => t.DiscNumber).ThenBy(t => t.TrackNumber).ThenBy(t => t.Path, NaturalOrder.Shared).ToList();

    /// <summary>This folder and those above it, up to the music folder itself.</summary>
    public static List<string> Choices(string folder, IReadOnlyList<string> roots)
    {
        var result = new List<string>();
        for (var f = folder; f != null && roots.Any(r => Paths.IsInside(f, r)); f = Path.GetDirectoryName(f)) result.Add(f);
        return result;
    }
}

public enum AppearanceMode { System, Light, Dark }
public enum ColorTheme { Standard, Moon, Harbour, Snow }
public enum AppLanguage { System, Chinese, English }

/// <summary>Everything the user can choose. Saved a moment after the last change.</summary>
public sealed class AppSettings
{
    public List<string> LibraryFolders { get; set; } = [];
    /// <summary>Empty follows the default device of Windows.</summary>
    public string DeviceId { get; set; } = "";
    public RoutePreference DefaultPreference { get; set; }
    public Dictionary<string, RoutePreference> PlaylistPreferences { get; set; } = [];
    public Dictionary<string, string> TrackSorts { get; set; } = [];
    public AlbumSortKey AlbumSort { get; set; }
    public AppearanceMode Appearance { get; set; }
    public ColorTheme Theme { get; set; }
    public AppLanguage Language { get; set; }
    public Dictionary<string, OutputOptions> Outputs { get; set; } = [];
    /// <summary>These are on unless turned off, so the stored names say "off": a missing value then means the default.</summary>
    public bool NoBackground { get; set; }
    public bool NoNotifications { get; set; }
    public bool NoAutoplay { get; set; }
    /// <summary>Songs started in Apple Music itself are not shown. Only the display; the sound goes the same way either way.</summary>
    public bool NoMusicPlayback { get; set; }
    public bool NoVUMeter { get; set; }
    public bool NoWaveform { get; set; }
    public bool NoExclusiveBridge { get; set; }
    public bool NoAutoUpdate { get; set; }
    /// <summary>0 calibrates by song; otherwise the level in dBFS that reads 0 VU.</summary>
    public double VUZero { get; set; }
    public double WindowWidth { get; set; }
    public double WindowHeight { get; set; }
    public bool IsMaximized { get; set; }
    public double SharedVolume { get; set; }

    private string file = "";
    private Timer? timer;
    public event Action? Changed;

    public static AppSettings Load(string file)
    {
        var s = Store.Read<AppSettings>(file) ?? new();
        s.file = file;
        // A null in the file would stop the app at every start.
        s.LibraryFolders ??= [];
        s.DeviceId ??= "";
        s.PlaylistPreferences ??= [];
        s.TrackSorts ??= [];
        s.Outputs ??= [];
        return s;
    }

    public void Save()
    {
        Changed?.Invoke();
        if (file.Length == 0) return;
        timer ??= new(_ => Flush());
        timer.Change(400, Timeout.Infinite);
    }

    public void Flush()
    {
        if (file.Length == 0) return;
        // This also runs on the timer's thread, where an error would end the app. A setting changed during the write has its own save coming.
        try { lock (this) Store.TryWrite(file, this); }
        catch (InvalidOperationException) { }
    }

    public RoutePreference Preference(string playlist) => PlaylistPreferences.GetValueOrDefault(playlist, DefaultPreference);
    public OutputOptions Output(string device) => Outputs.GetValueOrDefault(device) ?? new();
    public TrackSort Sort(string key) => TrackSorts.TryGetValue(key, out var s) && s.Split(':') is [var k, var d] && Enum.TryParse<TrackSortKey>(k, out var parsed) ? new(parsed, d == "asc") : TrackSort.Original;
    public void SetSort(string key, TrackSort s) { TrackSorts[key] = $"{s.Key}:{(s.Ascending ? "asc" : "desc")}"; Save(); }
}
