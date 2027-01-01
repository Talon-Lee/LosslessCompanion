using System.Text.Json.Serialization;

namespace LosslessCompanion;

public sealed class TrackTags
{
    public string Title = "", Artist = "", AlbumArtist = "", Album = "", Genre = "", Composer = "";
    public int TrackNumber, DiscNumber, Year;
    public bool IsCompilation;
    /// <summary>There was an album name before the gaps were filled.</summary>
    public bool HasAlbumTag;
}

/// <summary>A local file that can be played bit-perfect.</summary>
public sealed class LibraryTrack : IEquatable<LibraryTrack>
{
    public required string Path { get; init; }
    public string Title { get; init; } = "";
    public string Artist { get; init; } = "";
    public string Album { get; init; } = "";
    public string? AlbumArtist { get; init; }
    public string? Genre { get; init; }
    public string? Composer { get; init; }
    public int TrackNumber { get; init; }
    public int DiscNumber { get; init; }
    public int Year { get; init; }
    public bool IsCompilation { get; init; }
    public int SampleRate { get; init; }
    public int Bits { get; init; }
    public long Frames { get; init; }
    public string Codec { get; init; } = "";
    public int TagVersion { get; init; }
    /// <summary>The album name is a tag of the file and not the folder's name. Unknown in an index of version 1.</summary>
    public bool? HasAlbumTag { get; init; }

    private string? titleKey, artistKey, searchKey, folder;
    [JsonIgnore] public string TitleKey => titleKey ??= SearchText.Normalize(Title);
    [JsonIgnore] public string ArtistKey => artistKey ??= SearchText.Normalize(Artist);
    [JsonIgnore] public string SearchKey => searchKey ??= SearchText.Normalize(string.Join('\n', Title, Artist, AlbumArtist, Album,
        System.IO.Path.GetFileNameWithoutExtension(Path), System.IO.Path.GetFileName(Folder), System.IO.Path.GetFileName(System.IO.Path.GetDirectoryName(Folder) ?? "")));
    [JsonIgnore] public string Folder => folder ??= System.IO.Path.GetDirectoryName(Path) ?? "";
    [JsonIgnore] public double Duration => SampleRate > 0 ? (double)Frames / SampleRate : 0;
    [JsonIgnore] public string FileType => System.IO.Path.GetExtension(Path).TrimStart('.').ToUpperInvariant();
    [JsonIgnore] public string CodecName => Codec switch { "flac" => "FLAC", "alac" => "ALAC", _ => FileType is "AIF" or "AIFF" or "AIFC" ? "AIFF" : "PCM" };

    public bool Equals(LibraryTrack? other) => other != null && Paths.Same(Path, other.Path);
    public override bool Equals(object? obj) => Equals(obj as LibraryTrack);
    public override int GetHashCode() => Paths.Comparer.GetHashCode(Path);
}

public static class Paths
{
    // Windows treats names that differ only in case as one file.
    public static readonly StringComparer Comparer = OperatingSystem.IsWindows() ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal;
    public static bool Same(string a, string b) => Comparer.Equals(a, b);
    public static string Prefix(string folder) => folder.EndsWith(System.IO.Path.DirectorySeparatorChar) ? folder : folder + System.IO.Path.DirectorySeparatorChar;
    public static bool IsInside(string path, string folder) => path.StartsWith(Prefix(folder), OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal);
}

/// <summary>A song in the Apple Music library or in one of its playlists.</summary>
public sealed class MusicEntry
{
    public int Position { get; init; }
    public string TrackId { get; init; } = "";
    public string Title { get; init; } = "";
    public string Artist { get; init; } = "";
    public string AlbumArtist { get; init; } = "";
    public string Album { get; init; } = "";
    public double Duration { get; init; }
    public int TrackNumber { get; init; }
    public int DiscNumber { get; init; }
    public int Year { get; init; }
    public string? Genre { get; init; }
    public string? Composer { get; init; }
    public bool IsFavorite { get; init; }
    public double DateAdded { get; init; }
    /// <summary>Set when the library entry points at a file on this computer.</summary>
    public string? FilePath { get; init; }
    /// <summary>In Apple's public catalogue; 0 when the song is not from there.</summary>
    public long CatalogId { get; init; }
    public long CatalogAlbumId { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.Never)] public bool IsStreamable { get; init; } = true;

    [JsonIgnore] public string Id => $"{Position}-{TrackId}";
    [JsonIgnore] public string Owner => AlbumArtist.Length == 0 ? Artist : AlbumArtist;
    public MusicEntry At(int position) => new()
    {
        Position = position, TrackId = TrackId, Title = Title, Artist = Artist, AlbumArtist = AlbumArtist, Album = Album, Duration = Duration,
        TrackNumber = TrackNumber, DiscNumber = DiscNumber, Year = Year, Genre = Genre, Composer = Composer, IsFavorite = IsFavorite,
        DateAdded = DateAdded, FilePath = FilePath, IsStreamable = IsStreamable, CatalogId = CatalogId, CatalogAlbumId = CatalogAlbumId,
    };
}

public sealed class MusicPlaylist
{
    public required string Id { get; init; }
    public string Name { get; init; } = "";
    public bool IsSmart { get; init; }
    public bool IsFavorites { get; init; }
    public List<MusicEntry> Entries { get; init; } = [];
    [JsonIgnore] public double TotalDuration => Entries.Sum(e => e.Duration);
}

public sealed class MusicSnapshot
{
    public List<MusicPlaylist> Playlists { get; init; } = [];
    public List<MusicEntry> Library { get; init; } = [];
}

public sealed record MusicAlbum(string Id, string Title, string Artist, double AddedAt, List<MusicEntry> Entries)
{
    /// <summary>The latest of its songs, 0 when unknown.</summary>
    public int Year => Entries.Max(e => e.Year);
}

public static class MusicRecents
{
    public const int AlbumLimit = 120;

    /// <summary>By the song added last, as in Apple Music. Songs without an album stand alone.</summary>
    public static List<MusicAlbum> AllAlbums(IEnumerable<MusicEntry> library) => library
        .GroupBy(e => e.Album.Length == 0 ? e.TrackId : e.Album + "\n" + e.Owner)
        .Select(g =>
        {
            var ordered = g.OrderBy(e => e.DiscNumber).ThenBy(e => e.TrackNumber).ThenBy(e => e.Position).ToList();
            var first = ordered[0];
            return new MusicAlbum(g.Key, first.Album.Length == 0 ? first.Title : first.Album, first.Owner.Length == 0 ? L.T("未知歌手") : first.Owner,
                ordered.Max(e => e.DateAdded), ordered);
        })
        .OrderByDescending(a => a.AddedAt).ThenBy(a => a.Id, StringComparer.Ordinal).ToList();
}
