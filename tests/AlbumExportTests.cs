using System.IO.Compression;

namespace LosslessCompanion.Tests;

public class AlbumExportTests
{
    [Fact]
    public void PacksAnAlbumWithItsCoverAndPlays()
    {
        var root = Directory.CreateTempSubdirectory("lcexport").FullName;
        string album = Path.Combine(root, "A"), disc = Path.Combine(album, "Disc 2"), other = Path.Combine(root, "Elsewhere");
        foreach (var d in new[] { disc, other }) Directory.CreateDirectory(d);
        string one = Path.Combine(album, "01.flac"), two = Path.Combine(disc, "01.flac"), three = Path.Combine(other, "03.flac"), cover = Path.Combine(album, "cover.jpg");
        var music = new byte[3_000_000];
        new Random(1).NextBytes(music);
        File.WriteAllBytes(one, music); File.WriteAllBytes(two, [2, 2]); File.WriteAllBytes(three, [3]); File.WriteAllBytes(cover, [9]);
        File.WriteAllText(Path.Combine(album, "notes.txt"), "private");
        var group = new AlbumGroup { Id = album, Title = "夏/冬: \"A\"", Artist = "歌手, 二", Tracks = [Make.Track("一", path: one), Make.Track("二", path: two), Make.Track("三", path: three)] };
        var played = new DateTime(2026, 1, 2, 3, 4, 5, DateTimeKind.Utc);
        var plan = AlbumExport.Plan([group, group], p => p == one ? new(4, played) : null);
        var target = Path.Combine(root, "out.zip");
        var last = 0.0;
        AlbumExport.Write(plan, target, f => last = f, default);
        Assert.InRange(last, 0.99, 1);

        using var zip = ZipFile.OpenRead(target);
        const string folder = "歌手, 二 - 夏／冬： ＂A＂";
        Assert.Equal([$"{folder}/01.flac", $"{folder}/Disc 2/01.flac", $"{folder}/Elsewhere/03.flac", $"{folder}/cover.jpg"], zip.Entries.Take(4).Select(e => e.FullName));
        Assert.Equal($"{folder} 2/01.flac", zip.Entries[4].FullName);
        Assert.Equal(9, zip.Entries.Count);
        Assert.Equal(music.Length, zip.Entries[0].CompressedLength);
        using var copy = new MemoryStream();
        using (var s = zip.Entries[0].Open()) s.CopyTo(copy);
        Assert.Equal(music, copy.ToArray());
        using var reader = new StreamReader(zip.Entries[^1].Open());
        var rows = reader.ReadToEnd().Split("\r\n");
        Assert.Equal($"\"歌手, 二\",\"夏/冬: \"\"A\"\"\",一,\"{folder}/01.flac\",4,2026-01-02T03:04:05Z", rows[1]);
        Assert.EndsWith(",0,", rows[2]);
        Directory.Delete(root, true);
    }

    [Fact]
    public void AStopLeavesNothingBehind()
    {
        var root = Directory.CreateTempSubdirectory("lcexport").FullName;
        var file = Path.Combine(root, "a.flac");
        File.WriteAllBytes(file, new byte[5_000_000]);
        var stop = new CancellationTokenSource();
        Assert.Throws<OperationCanceledException>(() => AlbumExport.Write([new("a.flac", file, null, 5_000_000)], Path.Combine(root, "x.zip"), _ => stop.Cancel(), stop.Token));
        Assert.Equal([file], Directory.GetFiles(root));
        Directory.Delete(root, true);
    }
}
