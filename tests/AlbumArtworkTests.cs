using System.Buffers.Binary;
using System.Text;

namespace LosslessCompanion.Tests;

/// <summary>Ported from ArtworkTests.swift (borrowing), and the reading again of old index entries.</summary>
public sealed class AlbumArtworkTests : IDisposable
{
    private static readonly byte[] Picture = [0xFF, 0xD8, 0xFF, 0xE0, 0x10, 0x20, 0x30];
    private readonly string root = Directory.CreateTempSubdirectory("lcart").FullName;
    public void Dispose() => Directory.Delete(root, true);

    private static byte[] BigEndian(int v) { var b = new byte[4]; BinaryPrimitives.WriteInt32BigEndian(b, v); return b; }
    private static byte[] Syncsafe(int v) => [(byte)(v >> 21 & 127), (byte)(v >> 14 & 127), (byte)(v >> 7 & 127), (byte)(v & 127)];
    private static byte[] Frame(string id, byte[] body) => [.. Encoding.ASCII.GetBytes(id), .. BigEndian(body.Length), 0, 0, .. body];
    private static byte[] Text(string id, string value) => Frame(id, [3, .. Encoding.UTF8.GetBytes(value)]);
    private static byte[] Apic(byte[] image) => Frame("APIC", [0, .. "image/jpeg"u8, 0, 3, 0, .. image]);
    private static byte[] Chunk(string name, byte[] body) => [.. Encoding.ASCII.GetBytes(name), .. BitConverter.GetBytes(body.Length), .. body, .. new byte[body.Length % 2]];

    private string Wav(string name, params byte[][] frames)
    {
        byte[] format = [1, 0, 2, 0, .. BitConverter.GetBytes(44_100), .. BitConverter.GetBytes(176_400), 4, 0, 16, 0];
        var all = frames.SelectMany(f => f).ToArray();
        byte[] body = [.. "WAVE"u8, .. Chunk("fmt ", format), .. Chunk("data", new byte[4]), .. all.Length == 0 ? [] : Chunk("id3 ", [.. "ID3"u8, 3, 0, 0, .. Syncsafe(all.Length), .. all])];
        var path = Path.Combine(root, name);
        File.WriteAllBytes(path, [.. "RIFF"u8, .. BitConverter.GetBytes(body.Length), .. body]);
        return path;
    }

    private void Cover(byte[] data) => File.WriteAllBytes(Path.Combine(root, "cover.jpg"), data);
    private static byte[]? Art(string path) => LocalArtwork.Data(LocalLibrary.Inspect(path));

    [Fact] public void EmbeddedPictureWinsOverFolderImage()
    {
        Cover([1, 2, 3]);
        Assert.Equal(Picture, Art(Wav("a.wav", Apic(Picture))));
    }

    [Fact] public void FolderImageComesBeforeBorrowing()
    {
        Cover([1, 2, 3]);
        Wav("a.wav", Apic(Picture));
        Assert.Equal([1, 2, 3], Art(Wav("b.wav"))!);
    }

    [Fact] public void BorrowsFromAnotherFileOfTheSameAlbum()
    {
        Wav("b.wav", Apic(Picture));
        Assert.Equal(Picture, Art(Wav("a.wav")));
    }

    [Fact] public void DoesNotBorrowFromAnotherAlbum()
    {
        Wav("b.wav", Apic(Picture));
        Assert.Null(LocalArtwork.Data(Make.Track("A", album: "Another Album", path: Wav("a.wav"))));
    }

    [Fact] public void EachAlbumOfASharedFolderKeepsItsOwnCover()
    {
        byte[] bus = Picture, garden = [.. Picture.Reverse()];
        LibraryTrack Add(string title, string album, string artist, int number, byte[]? cover = null) => LocalLibrary.Inspect(Wav($"{number}.wav",
            [Text("TIT2", title), Text("TPE1", artist), Text("TALB", album), Text("TRCK", $"{number}"), cover == null ? [] : Apic(cover)]));
        Cover(bus);
        LibraryTrack[] tracks = [Add("Neon", "Night Bus", "Paper Lanterns", 1), Add("Neon (Duet)", "Night Bus", "Paper Lanterns x Glass Harbour", 2, bus),
            Add("Moon", "Garden", "Velvet Orbit", 3), Add("Tide", "Garden", "Velvet Orbit", 4, garden)];
        var index = LibraryIndex.Build(tracks, new Dictionary<string, double>(), [], new(), new(), new());
        Assert.Equal(["Garden", "Night Bus"], index.Albums.Select(a => a.Title));
        Assert.Equal([garden, bus], index.Albums.Select(a => LocalArtwork.Data(a.Representative)!));
    }

    [Fact] public void AnOldIndexReadsItsTagsAgain()
    {
        var music = Directory.CreateDirectory(Path.Combine(root, "music")).FullName;
        var cache = Path.Combine(root, "library-v1.json");
        string plain = Wav("music/plain.wav"), tagged = Wav("music/tagged.wav", Text("TALB", "Harbour"));
        new LocalLibrary(cache).Scan([music]);
        // As version 1 wrote it: no word about the album tag.
        var old = System.Text.RegularExpressions.Regex.Replace(File.ReadAllText(cache), ",\"hasAlbumTag\":(true|false)", "").Replace("\"tagVersion\":2", "\"tagVersion\":1");
        File.WriteAllText(cache, old);
        var library = new LocalLibrary(cache);
        Assert.All(library.Tracks, t => Assert.Null(t.HasAlbumTag));
        var added = library.AddedAt.Values.Order().ToList();
        library.Scan([music]);
        var read = new LocalLibrary(cache);
        Assert.Equal([false, true], new[] { plain, tagged }.Select(p => read.Tracks.Single(t => t.Path == p).HasAlbumTag!.Value));
        Assert.Equal(added, read.AddedAt.Values.Order());
        Assert.All(read.Tracks, t => Assert.Equal(TrackMetadata.Version, t.TagVersion));
    }
}
