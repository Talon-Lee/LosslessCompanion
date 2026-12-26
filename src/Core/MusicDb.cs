using System.Buffers.Binary;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;

namespace LosslessCompanion;

/// <summary>
/// Reads the library that Apple Music for Windows keeps in Library.musicdb. Read only, and always from a copy in memory:
/// Apple Music has the file open. Format notes: home.vollink.com/gary/playlister/musicdb.html, github.com amlx (MIT).
/// </summary>
public static class MusicDb
{
    // The same published constant for every installation. It only covers the start of the file, no media.
    private static readonly byte[] Key = "BHUILuilfghuila3"u8.ToArray();
    private const uint AppleToUnix = 2_082_844_800;   // seconds from 1904 to 1970

    public static string? Find()
    {
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var candidates = new List<string> { Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyMusic), "Apple Music"), Path.Combine(home, "Music", "Apple Music") };
        try
        {
            var packages = Path.Combine(local, "Packages");
            if (Directory.Exists(packages)) foreach (var p in Directory.EnumerateDirectories(packages, "AppleInc.AppleMusic*")) candidates.Add(Path.Combine(p, "LocalState"));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        var options = new EnumerationOptions { RecurseSubdirectories = true, MaxRecursionDepth = 3, IgnoreInaccessible = true };
        return candidates.Where(Directory.Exists).SelectMany(c => Directory.EnumerateFiles(c, "Library.musicdb", options)).Where(f => !f.Contains("Previous Libraries", StringComparison.OrdinalIgnoreCase)).OrderByDescending(File.GetLastWriteTimeUtc).FirstOrDefault();
    }

    public static MusicSnapshot Read(string path)
    {
        using var f = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        var raw = new byte[f.Length];
        f.ReadExactly(raw);
        return Parse(Inflate(raw));
    }

    public static byte[] Inflate(byte[] raw)
    {
        if (raw.Length < 160 || !raw.AsSpan(0, 4).SequenceEqual("hfma"u8)) throw new InvalidDataException("Not a musicdb file");
        var header = (int)U32(raw, 4);
        if (header < 88 || header >= raw.Length) throw new InvalidDataException("Bad header");
        var payload = raw.AsSpan(header).ToArray();
        var limit = U32(raw, 84);
        var crypt = limit > 0 && limit < payload.Length ? (int)limit : payload.Length;
        crypt -= crypt % 16;
        using var aes = Aes.Create();
        aes.Key = Key;
        aes.DecryptEcb(payload.AsSpan(0, crypt), payload.AsSpan(0, crypt), PaddingMode.None);
        using var z = new ZLibStream(new MemoryStream(payload), CompressionMode.Decompress);
        using var result = new MemoryStream(payload.Length * 4);
        z.CopyTo(result);
        return result.ToArray();
    }

    private static uint U32(ReadOnlySpan<byte> d, int o) => BinaryPrimitives.ReadUInt32LittleEndian(d[o..]);
    private static ulong U64(ReadOnlySpan<byte> d, int o) => BinaryPrimitives.ReadUInt64LittleEndian(d[o..]);
    private static ushort U16(ReadOnlySpan<byte> d, int o) => BinaryPrimitives.ReadUInt16LittleEndian(d[o..]);

    private sealed class Song
    {
        public ulong Id;
        public string Title = "", Artist = "", AlbumArtist = "", Album = "", Genre = "", Composer = "";
        public string? File;
        public int Number, Disc, Year;
        public bool Favorite;
        public uint Milliseconds, Added;
        public ulong Catalog, CatalogAlbum;
    }

    private sealed class List { public ulong Id, Parent; public string Name = ""; public bool Smart, System; public int Kind; public readonly List<ulong> Songs = []; }

    /// <summary>
    /// The sections follow each other in one flat stream; a "boma" belongs to the item opened last. Apple may add fields at any time,
    /// so everything is checked against the section's own size and what is not understood is passed over.
    /// </summary>
    public static MusicSnapshot Parse(byte[] data)
    {
        ReadOnlySpan<byte> all = data;
        var songs = new Dictionary<ulong, Song>();
        var order = new List<Song>();
        var lists = new List<List>();
        ulong libraryId = 0;
        Song? song = null;
        List? list = null;

        for (var pos = 0; pos + 16 <= all.Length;)
        {
            var sig = all.Slice(pos, 4);
            var isBoma = sig.SequenceEqual("boma"u8);
            var size = U32(all, pos + (isBoma ? 8 : 4));
            if (size < (isBoma ? 16 : 8) || size > all.Length - pos) break;
            var s = all.Slice(pos, (int)size);
            pos += (int)size;

            if (isBoma)
            {
                var kind = U32(s, 12);
                if (song != null) ReadSong(s, kind, song);
                else if (list != null) ReadList(s, kind, list);
                continue;
            }
            if (sig.SequenceEqual("hfma"u8)) { if (s.Length >= 36) libraryId = U64(s, 28); continue; }
            song = null;
            list = null;
            if (sig.SequenceEqual("itma"u8) && s.Length >= 24)
            {
                var id = U64(s, 16);
                if (!songs.TryGetValue(id, out song)) { songs[id] = song = new() { Id = id }; order.Add(song); }
                if (s.Length > 62) song.Favorite = s[62] == 2;
                if (s.Length >= 172)
                {
                    song.Number = U16(s, 160);
                    song.Disc = Plausible(U16(s, 84), 100);
                    song.Year = Plausible((int)U32(s, 168), 2200);
                }
            }
            else if (sig.SequenceEqual("lpma"u8))
            {
                list = new();
                lists.Add(list);
                if (s.Length >= 38) list.Id = U64(s, 30);
                if (s.Length >= 58) list.Parent = U64(s, 50) is var p && p == libraryId ? 0 : p;
                if (s.Length >= 82) list.Kind = s[list.Parent == 0 ? 79 : 80];
                list.System = list.Kind != 0;
            }
        }
        return Snapshot(order, songs, lists);
    }

    private static int Plausible(int v, int limit) => v > 0 && v < limit ? v : 0;

    private static string Wide(ReadOnlySpan<byte> s)
    {
        if (s.Length < 36) return "";
        var n = U32(s, 24);
        return n == 0 || n > s.Length - 36 ? "" : Encoding.Unicode.GetString(s.Slice(36, (int)n)).TrimEnd('\0').Trim();
    }

    private static void ReadSong(ReadOnlySpan<byte> s, uint kind, Song t)
    {
        switch (kind)
        {
            case 0x01 when s.Length >= 180: t.Added = U32(s, 112); t.Milliseconds = U32(s, 176);
                // The ids of the public catalogue; without them a song can only be looked up by name.
                if (s.Length >= 332) (t.CatalogAlbum, t.Catalog) = (U64(s, 180), U64(s, 324));
                break;
            case 0x02: t.Title = Wide(s); break;
            case 0x03: t.Album = Wide(s); break;
            case 0x04: t.Artist = Wide(s); break;
            case 0x05: t.Genre = Wide(s); break;
            case 0x0C: t.Composer = Wide(s); break;
            case 0x1B: t.AlbumArtist = Wide(s); break;
            case 0x0B when s.Length > 36:
                var n = U32(s, 24);
                if (n > 0 && n <= s.Length - 36) t.File = LocalPath(Encoding.UTF8.GetString(s.Slice(36, (int)n)).TrimEnd('\0'));
                break;
        }
    }

    public static string? LocalPath(string url)
    {
        if (!url.StartsWith("file:", StringComparison.OrdinalIgnoreCase)) return null;
        try
        {
            var u = new Uri(url.Replace("file://localhost/", "file:///", StringComparison.OrdinalIgnoreCase));
            return u.IsFile ? u.LocalPath : null;
        }
        catch (UriFormatException) { return null; }
    }

    private static void ReadList(ReadOnlySpan<byte> s, uint kind, List l)
    {
        switch (kind)
        {
            case 0xC8: l.Name = Wide(s); break;
            case 0xC9: l.Smart = true; break;
            case 0xCE when s.Length >= 48 && s.Slice(20, 4).SequenceEqual("ipfa"u8): l.Songs.Add(U64(s, 40)); break;
            // Apple Music 1.7 keeps the songs of the playlists that people make in a section of its own.
            case 0xDA when s.Length >= 44: l.Songs.Add(U64(s, 36)); break;
        }
    }

    private static MusicSnapshot Snapshot(List<Song> order, Dictionary<ulong, Song> songs, List<List> lists)
    {
        static MusicEntry Entry(Song s, int position) => new()
        {
            Position = position, TrackId = s.Id.ToString("X16"), Title = s.Title, Artist = s.Artist, AlbumArtist = s.AlbumArtist, Album = s.Album, Duration = s.Milliseconds / 1000.0,
            TrackNumber = s.Number, DiscNumber = s.Disc, Year = s.Year, Genre = s.Genre.Length == 0 ? null : s.Genre, Composer = s.Composer.Length == 0 ? null : s.Composer,
            CatalogId = (long)s.Catalog, CatalogAlbumId = (long)s.CatalogAlbum, IsFavorite = s.Favorite, DateAdded = s.Added > AppleToUnix ? s.Added - AppleToUnix : 0, FilePath = s.File,
        };
        var library = order.Where(s => s.Title.Length > 0).Select((s, i) => Entry(s, i + 1)).ToList();
        var byId = library.ToDictionary(e => e.TrackId, StringComparer.Ordinal);
        // The library itself is stored as a list too, and so are Music, Videos and the like. Folders have no songs of their own.
        var playlists = lists.Where(l => !l.System && l.Name.Length > 0 && l.Songs.Count > 0 && !(lists[0] == l && l.Songs.Count >= songs.Count)).Select(l => new MusicPlaylist
        {
            Id = l.Id.ToString("X16"), Name = l.Name, IsSmart = l.Smart,
            Entries = l.Songs.Select((id, i) => byId.TryGetValue(id.ToString("X16"), out var e) ? e.At(i + 1) : null).OfType<MusicEntry>().ToList(),
        }).Where(p => p.Entries.Count > 0).ToList();
        return new() { Library = library, Playlists = playlists };
    }
}
