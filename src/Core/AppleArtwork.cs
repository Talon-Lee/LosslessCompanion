using System.Globalization;
using System.Runtime.InteropServices;

namespace LosslessCompanion;

/// <summary>The covers that Apple Music keeps on this computer for its own library. Read only, through the SQLite that comes with Windows.</summary>
public sealed unsafe partial class AppleArtwork(Func<string?> library) : IDisposable
{
    private const string Lib = "winsqlite3";
    private const int ReadOnly = 1, NoMutex = 0x8000, Row = 100;
    private readonly Lock gate = new();
    private string? folder;
    private nint db, query;
    private long retryAt;

    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] private static partial int sqlite3_open_v2(string file, out nint db, int flags, nint vfs);
    [LibraryImport(Lib)] private static partial int sqlite3_busy_timeout(nint db, int ms);
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] private static partial int sqlite3_prepare_v2(nint db, string sql, int length, out nint statement, nint tail);
    [LibraryImport(Lib)] private static partial int sqlite3_bind_int64(nint statement, int index, long value);
    [LibraryImport(Lib)] private static partial int sqlite3_step(nint statement);
    [LibraryImport(Lib)] private static partial int sqlite3_reset(nint statement);
    [LibraryImport(Lib)] private static partial byte* sqlite3_column_text(nint statement, int column);
    [LibraryImport(Lib)] private static partial int sqlite3_column_int(nint statement, int column);
    [LibraryImport(Lib)] private static partial int sqlite3_finalize(nint statement);
    [LibraryImport(Lib)] private static partial int sqlite3_close(nint db);

    /// <summary>The picture of a song, by its persistent id in hexadecimal.</summary>
    public string? Find(string trackId)
    {
        if (!ulong.TryParse(trackId, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var id)) return null;
        lock (gate)
        {
            if (!Open()) return null;
            sqlite3_bind_int64(query, 1, unchecked((long)id));
            var result = sqlite3_step(query);
            string? file = null;
            if (result == Row)
                file = Path.Combine(folder!, "artwork", $"{Marshal.PtrToStringUTF8((nint)sqlite3_column_text(query, 0))}_sk{sqlite3_column_int(query, 1)}.{Marshal.PtrToStringUTF8((nint)sqlite3_column_text(query, 2))}");
            sqlite3_reset(query);
            // Apple Music may have put a new file in the place of the old one.
            if (result is not (Row or 101)) Close();
            return file != null && File.Exists(file) ? file : null;
        }
    }

    private bool Open()
    {
        if (query != 0) return true;
        if (Environment.TickCount64 < retryAt) return false;
        retryAt = Environment.TickCount64 + 5000;
        try
        {
            if (library() is not { } music || Path.GetDirectoryName(music) is not { } at || !File.Exists(Path.Combine(at, "artwork.sqlite"))) return false;
            folder = at;
            if (sqlite3_open_v2(Path.Combine(at, "artwork.sqlite"), out db, ReadOnly | NoMutex, 0) != 0) { Close(); return false; }
            sqlite3_busy_timeout(db, 500);
            if (sqlite3_prepare_v2(db, "SELECT c.artwork_id, c.size_kind, c.extension FROM item_to_artwork i JOIN cache_items c ON c.artwork_id = i.artwork_id WHERE i.item_id = ?1 ORDER BY c.size_kind DESC LIMIT 1", -1, out query, 0) != 0) { Close(); return false; }
            return true;
        }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException) { retryAt = long.MaxValue; return false; }
    }

    private void Close()
    {
        if (query != 0) sqlite3_finalize(query);
        if (db != 0) sqlite3_close(db);
        (query, db) = (0, 0);
    }

    public void Dispose() { lock (gate) { Close(); retryAt = long.MaxValue; } }
}
