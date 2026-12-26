using System.Diagnostics;
using System.Reflection;
using System.Runtime.InteropServices;

namespace LosslessCompanion.Tests;

public class AppleArtworkTests
{
    static AppleArtworkTests() => NativeLibrary.SetDllImportResolver(typeof(AppleArtwork).Assembly, (name, assembly, path) =>
        name == "winsqlite3" && !OperatingSystem.IsWindows() ? NativeLibrary.Load("libsqlite3.so.0") : 0);

    [Fact]
    public void FindsTheCoverOfASong()
    {
        var folder = Directory.CreateTempSubdirectory("lcart").FullName;
        Directory.CreateDirectory(Path.Combine(folder, "artwork"));
        var file = Path.Combine(folder, "artwork.sqlite");
        // The id above 2^63 is stored as a negative number.
        var sql = $"PRAGMA journal_mode=WAL; CREATE TABLE item_to_artwork(item_id INTEGER, artwork_id TEXT); CREATE TABLE cache_items(artwork_id TEXT, size_kind INTEGER, extension TEXT);" +
            $"INSERT INTO item_to_artwork VALUES({unchecked((long)0xF123456789ABCDEF)}, 'AA-1'), (5, 'BB-2'); INSERT INTO cache_items VALUES('AA-1', 1, 'jpeg'), ('BB-2', 1, 'jpeg');";
        using (var p = Process.Start(new ProcessStartInfo("python3") { ArgumentList = { "-c", "import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.executescript(sys.argv[2]); c.commit()", file, sql } })!) p.WaitForExit();
        File.WriteAllBytes(Path.Combine(folder, "artwork", "AA-1_sk1.jpeg"), [1]);
        using var art = new AppleArtwork(() => Path.Combine(folder, "Library.musicdb"));
        Assert.Equal(Path.Combine(folder, "artwork", "AA-1_sk1.jpeg"), art.Find("F123456789ABCDEF"));
        Assert.Null(art.Find("0000000000000005"));   // known, but the picture is gone
        Assert.Null(art.Find("0000000000000006"));
    }
}
