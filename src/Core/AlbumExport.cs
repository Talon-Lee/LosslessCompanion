using System.IO.Compression;
using System.Text;

namespace LosslessCompanion;

public static class FileNames
{
    private const string Forbidden = "/\\:*?\"<>|", Wide = "／＼：＊？＂＜＞｜";

    /// <summary>The full-width characters look the same and are legal on every system.</summary>
    public static string Sanitized(string name)
    {
        var text = new StringBuilder(name.Length);
        foreach (var c in name) if (!char.IsControl(c)) text.Append(Forbidden.IndexOf(c) is >= 0 and var i ? Wide[i] : c);
        return text.ToString().Normalize(NormalizationForm.FormC).Trim(' ', '　').TrimStart('.').TrimEnd('.', ' ');
    }

    public static string Unique(string path, HashSet<string> used)
    {
        if (used.Add(Identity(path))) return path;
        var dot = path.LastIndexOf('.') is var d && d > path.LastIndexOf('/') ? d : path.Length;
        for (var n = 2; ; n++) if ($"{path[..dot]} {n}{path[dot..]}" is var next && used.Add(Identity(next))) return next;
    }

    private static string Identity(string path) => path.Normalize(NormalizationForm.FormC).ToLowerInvariant();
}

/// <summary>One file in the archive: a file on the disk, or text made here.</summary>
public sealed record ExportEntry(string Path, string? File, byte[]? Text, long Size);

/// <summary>Packs albums into one ZIP. Music does not get any smaller, so the files are only stored and stay as they are.</summary>
public static class AlbumExport
{
    private static readonly HashSet<string> Extras = new(StringComparer.OrdinalIgnoreCase) { ".jpg", ".jpeg", ".png", ".webp", ".tif", ".tiff", ".pdf" };

    public static List<ExportEntry> Plan(IReadOnlyList<AlbumGroup> albums, Func<string, PlayRecord?> plays)
    {
        var entries = new List<ExportEntry>();
        var folders = new HashSet<string>(StringComparer.Ordinal);
        var rows = new List<string> { L.T("歌手,專輯,歌名,檔案,播放次數,上次播放") };
        foreach (var album in albums)
        {
            var folder = FileNames.Unique(FileNames.Sanitized($"{album.Artist} - {album.Title}"), folders);
            var names = new HashSet<string>(StringComparer.Ordinal);
            foreach (var t in album.Tracks)
            {
                var path = FileNames.Unique($"{folder}/{Below(t.Folder, album.Folder, true)}{Path.GetFileName(t.Path)}", names);
                entries.Add(new(path, t.Path, null, Size(t.Path)));
                var record = plays(t.Path);
                rows.Add(string.Join(',', new[] { album.Artist, album.Title, t.Title, path, (record?.Count ?? 0).ToString(), record?.LastPlayed.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ") ?? "" }.Select(Field)));
            }
            // Covers and booklets go along; other files in the folder may have nothing to do with this album.
            foreach (var source in album.Tracks.Select(t => t.Folder).Distinct(Paths.Comparer))
                foreach (var file in Files(source).Where(f => Extras.Contains(Path.GetExtension(f))).Order(StringComparer.Ordinal))
                    entries.Add(new(FileNames.Unique($"{folder}/{Below(source, album.Folder, false)}{Path.GetFileName(file)}", names), file, null, Size(file)));
        }
        // Excel only takes a file for UTF-8 with this mark at the start.
        var text = new UTF8Encoding(true).GetPreamble().Concat(Encoding.UTF8.GetBytes(string.Join("\r\n", rows) + "\r\n")).ToArray();
        entries.Add(new(L.T("播放次數.csv"), null, text, text.Length));
        return entries;
    }

    /// <summary>Folders below the album stay; what was merged from elsewhere gets a folder with its own name.</summary>
    private static string Below(string folder, string album, bool isTrack) =>
        Paths.Same(folder, album) ? "" : Paths.IsInside(folder, album) ? Path.GetRelativePath(album, folder).Replace('\\', '/') + "/" : isTrack ? Path.GetFileName(folder) + "/" : "";

    private static string Field(string text) => text.AsSpan().IndexOfAny(",\"\n\r") < 0 ? text : "\"" + text.Replace("\"", "\"\"") + "\"";
    private static long Size(string file) { try { return new FileInfo(file).Length; } catch (IOException) { return 0; } }
    private static IEnumerable<string> Files(string folder) { try { return Directory.GetFiles(folder); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return []; } }

    /// <summary>The name appears only when everything is written, so a stop in between leaves no half archive and no broken old one.</summary>
    public static void Write(IReadOnlyList<ExportEntry> entries, string target, Action<double> progress, CancellationToken cancel)
    {
        var total = Math.Max(1, entries.Sum(e => e.Size));
        var folder = Path.GetDirectoryName(target)!;
        if (OperatingSystem.IsWindows() && Path.GetPathRoot(target) is { Length: 3 } drive && new DriveInfo(drive).AvailableFreeSpace is var free && free < total)
            throw new IOException(L.T("目的地空間不足：需要 {0}，只剩 {1}", ByteText(total), ByteText(free)));
        var partial = Path.Combine(folder, $".{Path.GetFileName(target)}.partial");
        try
        {
            using (var output = new FileStream(partial, FileMode.Create, FileAccess.ReadWrite))
            using (var zip = new ZipArchive(output, ZipArchiveMode.Create, false, Encoding.UTF8))
            {
                var buffer = new byte[1 << 20];
                long written = 0;
                foreach (var e in entries)
                {
                    cancel.ThrowIfCancellationRequested();
                    var entry = zip.CreateEntry(e.Path, CompressionLevel.NoCompression);
                    if (e.File != null && File.GetLastWriteTime(e.File) is { Year: >= 1980 and < 2108 } time) entry.LastWriteTime = time;
                    using var to = entry.Open();
                    if (e.Text != null) { to.Write(e.Text); written += e.Text.Length; continue; }
                    using var from = File.OpenRead(e.File!);
                    for (int n; (n = from.Read(buffer)) > 0;)
                    {
                        cancel.ThrowIfCancellationRequested();
                        to.Write(buffer, 0, n);
                        written += n;
                        progress((double)written / total);
                    }
                }
            }
            File.Move(partial, target, true);
        }
        finally { if (File.Exists(partial)) File.Delete(partial); }
    }

    /// <summary>As the Explorer counts, with 1024.</summary>
    public static string ByteText(long bytes) => bytes switch { >= 1L << 30 => $"{bytes / (double)(1L << 30):0.##} GB", >= 1L << 20 => $"{bytes / (double)(1L << 20):0.#} MB", _ => $"{Math.Max(1, bytes >> 10)} KB" };
}
