using System.Collections.Concurrent;
using System.IO.Enumeration;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace LosslessCompanion;

public static partial class TrackMetadata
{
    public const int Version = 2;

    public static TrackTags Tags(string path, Dictionary<string, string> raw, bool fillGaps = true)
    {
        string Get(params string[] keys)
        {
            foreach (var k in keys) if (raw.TryGetValue(k, out var v) && v.Length > 0) return v;
            return "";
        }
        var t = new TrackTags
        {
            Title = Get("title"), Artist = Get("artist"), AlbumArtist = Get("album_artist", "albumartist", "album artist"), Album = Get("album"),
            Genre = Get("genre"), Composer = Get("composer"), TrackNumber = Leading(Get("track", "tracknumber")), DiscNumber = Leading(Get("disc", "discnumber")),
            Year = Leading(Get("date", "year", "TDRC", "TYER")), IsCompilation = Get("compilation", "TCMP").ToLowerInvariant() is "1" or "true",
        };
        t.HasAlbumTag = t.Album.Length > 0;
        if (fillGaps) FillGaps(t, path);
        return t;
    }

    /// <summary>Untagged files: the album is the folder, title and artist come from the file name.</summary>
    private static void FillGaps(TrackTags t, string path)
    {
        var stem = Path.GetFileNameWithoutExtension(path);
        if (t.Album.Length == 0) t.Album = Path.GetFileName(Path.GetDirectoryName(path)) ?? "";
        if (t.Title.Length > 0) return;
        if (ArtistNumberTitle().Match(stem) is { Success: true } a)
        {
            if (t.Artist.Length == 0) t.Artist = a.Groups[1].Value;
            if (t.TrackNumber == 0) t.TrackNumber = int.Parse(a.Groups[2].Value);
            t.Title = a.Groups[3].Value;
        }
        else if (NumberTitle().Match(stem) is { Success: true } b)
        {
            if (t.TrackNumber == 0) t.TrackNumber = int.Parse(b.Groups[1].Value);
            t.Title = b.Groups[2].Value;
        }
        else if (ArtistTitle().Match(stem) is { Success: true } c)
        {
            if (t.Artist.Length == 0) t.Artist = c.Groups[1].Value;
            t.Title = c.Groups[2].Value;
        }
        else t.Title = stem;
    }

    [GeneratedRegex(@"^(.+?) - ([0-9]{1,3})\.? +(.+)$")] private static partial Regex ArtistNumberTitle();
    [GeneratedRegex(@"^([0-9]{1,3})[.\- ]+(.+)$")] private static partial Regex NumberTitle();
    [GeneratedRegex(@"^(.+?) - (.+)$")] private static partial Regex ArtistTitle();

    public static int Leading(string? text)
    {
        var n = 0;
        foreach (var c in text ?? "") { if (!char.IsAsciiDigit(c) || n > 100_000_000) break; n = n * 10 + (c - '0'); }
        return n;
    }
}

public sealed record CacheEntry(string Path, long Size, double Modified, LibraryTrack? Track, string? Rejection);

public enum FileState { Playable, Unplayable, Unscanned, Outside }
public sealed record FileStatus(FileState State, LibraryTrack? Track = null, string? Reason = null);

/// <summary>What the current DAC accepts. Rates are bits over <see cref="AudioFiles.Rates"/>.</summary>
public sealed record DeviceCapabilities(int Rates16, int Rates24, int Rates32)
{
    public static DeviceCapabilities? Read(string deviceId)
    {
        var a = Native.lc_device_rates(deviceId, 16);
        // Nothing at all means the device is busy or gone, not that it cannot play anything.
        return a == 0 ? null : new(a, Native.lc_device_rates(deviceId, 24), Native.lc_device_rates(deviceId, 32));
    }

    public bool CanPlay(int rate, int bits)
    {
        var i = Array.IndexOf(AudioFiles.Rates, rate);
        return i >= 0 && ((bits <= 16 ? Rates16 : bits <= 24 ? Rates24 : Rates32) >> i & 1) != 0;
    }

    public int MaxRate => AudioFiles.Rates.Where((_, i) => (Rates24 >> i & 1) != 0).DefaultIfEmpty(0).Max();
}

public sealed class LocalLibrary
{
    public static readonly HashSet<string> Candidates = new(StringComparer.OrdinalIgnoreCase) { ".flac", ".wav", ".wave", ".aif", ".aiff", ".aifc", ".m4a", ".caf" };
    public static readonly HashSet<string> Rejected = new(StringComparer.OrdinalIgnoreCase) { ".mp3", ".aac", ".ogg", ".oga", ".opus", ".wma", ".dsf", ".dff", ".ape", ".wv", ".tak", ".mpc" };
    public const string InboxFolder = "收件匣";

    private readonly string cacheFile;
    private readonly Lock gate = new();
    private Dictionary<string, CacheEntry> entries = new(Paths.Comparer);
    private DeviceCapabilities? capabilities;

    /// <summary>Raised on the scanning thread.</summary>
    public event Action? Changed;
    public event Action<int, int>? Progress;
    public IReadOnlyList<LibraryTrack> Tracks { get; private set; } = [];
    /// <summary>Also what the current DAC cannot play; albums are grouped from these.</summary>
    public IReadOnlyList<LibraryTrack> AllTracks { get; private set; } = [];
    public IReadOnlyDictionary<string, double> AddedAt { get; private set; } = new Dictionary<string, double>();
    public int HiddenCount { get; private set; }

    public LocalLibrary(string cacheFile)
    {
        this.cacheFile = cacheFile;
        if (Store.Read<List<CacheEntry>>(cacheFile) is { } saved) foreach (var e in saved) if (e?.Path != null) entries[e.Path] = e;
        Publish();
    }

    public static LibraryTrack Inspect(string path)
    {
        var info = AudioFiles.Probe(path) ?? throw new InvalidDataException(L.T("無法讀取這個檔案"));
        if (info.Kind != CodecKind.LosslessInteger) throw new InvalidDataException(L.T("不是可直通的無損 PCM 格式"));
        if (info.Channels != 2) throw new InvalidDataException(L.T("只支援雙聲道"));
        if (info.Bits is not (16 or 20 or 24 or 32)) throw new InvalidDataException(L.T("不支援的位元深度"));
        if (Native.lc_check(path) != 0) throw new InvalidDataException(L.T("檔案不完整或已損毀"));
        return Make(path, info);
    }

    private static LibraryTrack Make(string path, FileInfoResult info)
    {
        var t = TrackMetadata.Tags(path, info.Tags);
        static string? N(string s) => s.Length == 0 ? null : string.Intern(s);
        return new()
        {
            Path = path, Title = t.Title, Artist = string.Intern(t.Artist.Length == 0 ? t.AlbumArtist : t.Artist), Album = string.Intern(t.Album), AlbumArtist = N(t.AlbumArtist),
            Genre = N(t.Genre), Composer = N(t.Composer), TrackNumber = t.TrackNumber, DiscNumber = t.DiscNumber, Year = t.Year, IsCompilation = t.IsCompilation,
            SampleRate = info.SampleRate, Bits = info.Bits, Frames = info.Frames, Codec = info.Codec, TagVersion = TrackMetadata.Version, HasAlbumTag = t.HasAlbumTag,
        };
    }

    public void SetCapabilities(DeviceCapabilities? c)
    {
        lock (gate) { if (capabilities == c) return; capabilities = c; }
        Publish();
    }

    /// <summary>Blocking. Folders that cannot be reached keep what is known about them.</summary>
    public void Scan(IReadOnlyList<string> folders, CancellationToken cancel = default)
    {
        var reachable = folders.Where(Directory.Exists).ToList();
        var missing = folders.Except(reachable, Paths.Comparer).ToList();
        var files = new Dictionary<string, (long Size, double Modified)>(Paths.Comparer);
        var rejected = new List<string>();
        var options = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, AttributesToSkip = FileAttributes.Hidden | FileAttributes.System };
        foreach (var root in reachable)
        {
            var inbox = Paths.Prefix(Path.Combine(root, InboxFolder));
            foreach (var f in Files(root, options))
            {
                cancel.ThrowIfCancellationRequested();
                if (f.Name.StartsWith('.') || f.FullName.StartsWith(inbox, StringComparison.OrdinalIgnoreCase)) continue;
                if (Rejected.Contains(f.Extension)) rejected.Add(f.FullName);
                else if (Candidates.Contains(f.Extension)) files.TryAdd(f.FullName, (f.Length, (f.LastWriteTimeUtc - DateTime.UnixEpoch).TotalSeconds));
            }
        }

        Dictionary<string, CacheEntry> previous;
        lock (gate) previous = entries;
        var updated = new ConcurrentDictionary<string, CacheEntry>(Paths.Comparer);
        foreach (var (path, e) in previous) if (missing.Any(m => Paths.IsInside(path, m))) updated[path] = e;
        var pending = new List<string>();
        foreach (var (path, f) in files)
        {
            if (previous.TryGetValue(path, out var known) && known.Size == f.Size && Math.Abs(known.Modified - f.Modified) < 0.001)
            {
                // Kept as it is until its tags have been read again.
                updated[path] = known;
                if (known.Track is { } t && t.TagVersion != TrackMetadata.Version) pending.Add(path);
            }
            else pending.Add(path);
        }
        var done = 0;
        Parallel.ForEach(pending, new ParallelOptions { MaxDegreeOfParallelism = Math.Max(2, Environment.ProcessorCount / 2), CancellationToken = cancel }, path =>
        {
            var f = files[path];
            // An older index only needs the tags: the audio was checked before, and a file that is busy now stays as it was.
            if (updated.TryGetValue(path, out var old))
            {
                if (AudioFiles.Probe(path) is { } info) updated[path] = old with { Track = Make(path, info) };
            }
            else
                try { updated[path] = new(path, f.Size, f.Modified, Inspect(path), null); }
                // A file that cannot even be opened is held by another program or its drive is gone. No size matches, so it is read again next time.
                catch (Exception e) { updated[path] = new(path, CanOpen(path) ? f.Size : -1, f.Modified, null, e.Message); }
            var n = Interlocked.Increment(ref done);
            if (n % 25 == 0 || n == pending.Count) Progress?.Invoke(n, pending.Count);
        });
        foreach (var path in rejected) updated[path] = new(path, 0, 0, null, L.T("不是可直通的無損 PCM 格式"));

        var changed = pending.Count > 0 || updated.Count != previous.Count || updated.Keys.Any(k => !previous.ContainsKey(k));
        lock (gate) entries = new(updated, Paths.Comparer);
        if (changed) Store.TryWrite(cacheFile, updated.Values.OrderBy(e => e.Path, StringComparer.Ordinal).ToList());
        Publish();
    }

    /// <summary>Links to folders are followed, but not back to a folder above, which would list every song dozens of times.</summary>
    private static FileSystemEnumerable<FileInfo> Files(string root, EnumerationOptions options) =>
        new(root, (ref FileSystemEntry e) => (FileInfo)e.ToFileSystemInfo(), options)
        {
            ShouldIncludePredicate = (ref FileSystemEntry e) => !e.IsDirectory,
            ShouldRecursePredicate = (ref FileSystemEntry e) => (e.Attributes & FileAttributes.ReparsePoint) == 0 || !LeadsBack(e.ToFullPath()),
        };

    private static bool LeadsBack(string folder)
    {
        try { return new DirectoryInfo(folder).ResolveLinkTarget(true) is { } to && (Paths.Same(folder, to.FullName) || Paths.IsInside(folder, to.FullName)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return true; }
    }

    private static bool CanOpen(string path)
    {
        try { using var f = File.OpenRead(path); return true; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }

    private void Publish()
    {
        Dictionary<string, CacheEntry> snapshot;
        DeviceCapabilities? caps;
        lock (gate) { snapshot = entries; caps = capabilities; }
        var playable = new List<LibraryTrack>();
        var added = new Dictionary<string, double>(Paths.Comparer);
        var hidden = 0;
        AllTracks = snapshot.Values.Select(e => e.Track).OfType<LibraryTrack>().ToList();
        foreach (var e in snapshot.Values)
        {
            if (e.Track is { } t && (caps?.CanPlay(t.SampleRate, t.Bits) ?? true)) { playable.Add(t); added[t.Path] = e.Modified; }
            else hidden++;
        }
        Tracks = Browser.InPlayOrder(playable);
        AddedAt = added;
        HiddenCount = hidden;
        Changed?.Invoke();
    }

    /// <summary>What the library knows about a file that the user picked by hand.</summary>
    public FileStatus Status(string path, IEnumerable<string> folders)
    {
        path = Path.GetFullPath(path);
        if (Tracks.FirstOrDefault(t => Paths.Same(t.Path, path)) is { } track) return new(FileState.Playable, track);
        CacheEntry? e;
        lock (gate) entries.TryGetValue(path, out e);
        if (e != null) return new(FileState.Unplayable, Reason: e.Rejection ?? L.T("目前的 DAC 不支援這個規格"));
        return new(folders.Any(f => Paths.IsInside(path, f)) ? FileState.Unscanned : FileState.Outside);
    }

    public List<(string Path, string Reason)> Rejections()
    {
        lock (gate) return entries.Values.Where(e => e.Rejection != null).Select(e => (e.Path, e.Rejection!)).OrderBy(e => e.Path, NaturalOrder.Shared).ToList();
    }

    /// <summary>Every word must occur. Titles come before artists, artists before albums and file names.</summary>
    public List<LibraryTrack> Search(string query, int limit = 60)
    {
        var words = SearchText.Tokens(query);
        if (words.Length == 0) return [];
        return Tracks.Where(t => words.All(w => t.SearchKey.Contains(w, StringComparison.Ordinal)))
            .Select(t => (t, rank: words.All(w => t.TitleKey.Contains(w, StringComparison.Ordinal)) ? (t.TitleKey.StartsWith(words[0], StringComparison.Ordinal) ? 0 : 1)
                : words.All(w => t.ArtistKey.Contains(w, StringComparison.Ordinal)) ? 2 : 3))
            .OrderBy(x => x.rank).ThenBy(x => x.t.Album, StringComparer.Ordinal).ThenBy(x => x.t.DiscNumber).ThenBy(x => x.t.TrackNumber)
            .Take(limit).Select(x => x.t).ToList();
    }
}

/// <summary>The cover of a file: in the file itself, then a picture in its folder, then another file of the same album.</summary>
public static class LocalArtwork
{
    private static readonly string[] Names = ["cover", "folder", "front", "albumart"], Extensions = [".jpg", ".jpeg", ".png", ".webp"];

    public static byte[]? Data(LibraryTrack t)
    {
        if (AudioFiles.Cover(t.Path) is { } embedded) return embedded;
        var image = FolderImage(t.Folder) ?? FolderImage(Path.GetDirectoryName(t.Folder));
        var siblings = Directory.Exists(t.Folder) ? Directory.EnumerateFiles(t.Folder)
            .Where(f => LocalLibrary.Candidates.Contains(Path.GetExtension(f)) && !Path.GetFileName(f).StartsWith('.') && !Paths.Same(f, t.Path))
            .Order(NaturalOrder.Shared).ToList() : [];
        // In a folder with several albums the picture belongs to only one of them, so the album's own files come first.
        if (image != null && !siblings.Any(f => Album(f) is { Length: > 0 } a && a != t.Album)) return File.ReadAllBytes(image);
        return Borrowed(t, siblings) ?? (image == null ? null : File.ReadAllBytes(image));
    }

    private static string? FolderImage(string? folder) => folder != null && Directory.Exists(folder)
        ? Directory.EnumerateFiles(folder).FirstOrDefault(f => Names.Contains(Path.GetFileNameWithoutExtension(f), StringComparer.OrdinalIgnoreCase) && Extensions.Contains(Path.GetExtension(f), StringComparer.OrdinalIgnoreCase))
        : null;

    private static byte[]? Borrowed(LibraryTrack t, List<string> siblings) => siblings.Where(f => Album(f) == t.Album).Select(AudioFiles.Cover).FirstOrDefault(c => c != null);

    private static string Album(string path) => AudioFiles.Probe(path) is { } info ? TrackMetadata.Tags(path, info.Tags).Album : "";
}

/// <summary>JSON on disk, replaced in one step so a crash never leaves half a file.</summary>
public static class Store
{
    public static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase, DefaultIgnoreCondition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingDefault,
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
        Converters = { new System.Text.Json.Serialization.JsonStringEnumConverter(JsonNamingPolicy.CamelCase) },
    };
    private static readonly Lock Gate = new();

    public static T? Read<T>(string file) where T : class
    {
        try { return File.Exists(file) ? JsonSerializer.Deserialize<T>(Bytes(file), Options) : null; }
        catch (Exception e) when (e is JsonException or IOException or UnauthorizedAccessException)
        {
            // Keep the unreadable file for a look instead of writing over it.
            try { File.Copy(file, file + ".unreadable", true); } catch (Exception x) when (x is IOException or UnauthorizedAccessException) { }
            return null;
        }
    }

    /// <summary>A scanner or a backup may hold the file for a moment. Giving up at once would start empty and then save over everything.</summary>
    private static byte[] Bytes(string file)
    {
        for (var tries = 0; ; tries++)
        {
            try { return File.ReadAllBytes(file); }
            catch (IOException) when (tries < 20) { Thread.Sleep(100); }
        }
    }

    /// <summary>For saving while the app runs: a full disk or a held file is noted and does not stop anything. The next change saves again.</summary>
    public static void TryWrite<T>(string file, T value)
    {
        try { Write(file, value); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Log.Error("Save " + Path.GetFileName(file), e); }
    }

    public static void Write<T>(string file, T value)
    {
        lock (Gate)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            var temp = file + ".tmp";
            using (var s = File.Create(temp)) { JsonSerializer.Serialize(s, value, Options); s.Flush(true); }
            File.Move(temp, file, true);
        }
    }
}
