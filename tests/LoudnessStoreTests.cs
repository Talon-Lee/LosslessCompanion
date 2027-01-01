using System.Collections.Concurrent;
using System.Security.Cryptography;
using System.Text;

namespace LosslessCompanion.Tests;

public class LoudnessStoreTests
{
    /// <summary>A store whose files are read by the test, with its results handed to the test's thread.</summary>
    private sealed class Rig
    {
        public readonly LoudnessStore Store;
        public double Now;
        public readonly ConcurrentQueue<string> Loads = new();
        public Func<string, LoudnessProfile?> Read = _ => Profile();
        private readonly BlockingCollection<Action> posted = [];

        public Rig() => Store = new(posted.Add, () => Now, (path, _, _) => { Loads.Enqueue(path); return Read(path); });

        public void Arrive(int count = 1)
        {
            for (var i = 0; i < count; i++)
            {
                Assert.True(posted.TryTake(out var a, 5000), "nothing arrived");
                a!();
            }
        }

        /// <summary>Nothing more is on its way.</summary>
        public void Quiet() => Assert.False(posted.TryTake(out _, 100));
    }

    private static LoudnessProfile Profile() => new(new byte[4], 1);
    private static LibraryTrack Song(int n) => Make.Track("Song " + n, number: n);

    [Fact]
    public void KeepsSix()
    {
        var r = new Rig();
        for (var i = 1; i <= 7; i++) { r.Store.Want([Song(i)]); r.Arrive(); }
        Assert.Null(r.Store.Profile(Song(1).Path));
        Assert.NotNull(r.Store.Profile(Song(2).Path));
    }

    [Fact]
    public void UsedAgainCountsAsNew()
    {
        var r = new Rig();
        for (var i = 1; i <= 6; i++) { r.Store.Want([Song(i)]); r.Arrive(); }
        r.Store.Want([Song(1)]);
        r.Store.Want([Song(1), Song(7)]);
        r.Arrive();
        r.Store.Want([Song(8)]);
        r.Arrive();
        Assert.NotNull(r.Store.Profile(Song(1).Path));
        Assert.Null(r.Store.Profile(Song(2).Path));
        Assert.Null(r.Store.Profile(Song(3).Path));
        Assert.Equal(8, r.Loads.Count);
    }

    [Fact]
    public void NeverDropsAWantedSong()
    {
        var r = new Rig();
        r.Store.Want([Song(1)]);
        r.Arrive();
        var wanted = Enumerable.Range(1, 8).Select(Song).ToList();
        r.Store.Want(wanted);
        r.Arrive(7);
        Assert.All(wanted, t => Assert.NotNull(r.Store.Profile(t.Path)));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void FailureRunsOut(bool throws)
    {
        var r = new Rig { Read = _ => throws ? throw new UnauthorizedAccessException() : null };
        r.Store.Want([Song(1)]);
        r.Arrive();
        r.Read = _ => Profile();
        r.Now = 59;
        r.Store.Want([Song(1)]);
        r.Quiet();
        Assert.True(r.Store.HasFailed(Song(1).Path));
        r.Now = 60;
        Assert.False(r.Store.HasFailed(Song(1).Path));
        r.Store.Want([Song(1)]);
        r.Arrive();
        Assert.NotNull(r.Store.Profile(Song(1).Path));
        Assert.Equal(2, r.Loads.Count);
    }

    [Fact]
    public void AThrownErrorDoesNotStopTheNextSong()
    {
        var r = new Rig { Read = path => path == Song(1).Path ? throw new InvalidOperationException() : Profile() };
        r.Store.Want([Song(1), Song(2)]);
        r.Arrive(2);
        Assert.True(r.Store.HasFailed(Song(1).Path));
        Assert.NotNull(r.Store.Profile(Song(2).Path));
    }

    [Fact]
    public void RetryDoesNotStartWorkTwice()
    {
        var r = new Rig { Read = _ => null };
        r.Store.Want([Song(1)]);
        r.Arrive();
        using var gate = new ManualResetEventSlim();
        r.Read = path => { if (path == Song(2).Path) gate.Wait(5000); return Profile(); };
        r.Store.Want([Song(1), Song(2)]);
        r.Now = 60;
        // The next song is still being read when the failure of the first runs out.
        r.Store.Want([Song(1), Song(2)]);
        r.Store.Want([Song(1), Song(2)]);
        r.Arrive();
        gate.Set();
        r.Arrive();
        r.Quiet();
        Assert.Equal([2, 1], new[] { Song(1), Song(2) }.Select(t => r.Loads.Count(p => p == t.Path)).ToArray());
    }

    [Fact]
    public void ACacheThatMayNotBeWrittenIsNoError()
    {
        var folder = Directory.CreateTempSubdirectory("lcloud").FullName;
        var song = Path.Combine(folder, "a.wav");
        using (var w = new BinaryWriter(File.Create(song)))
        {
            const int bytes = 44100 * 4;
            w.Write("RIFF"u8); w.Write(36 + bytes); w.Write("WAVEfmt "u8); w.Write(16); w.Write((short)1); w.Write((short)2);
            w.Write(44100); w.Write(44100 * 4); w.Write((short)4); w.Write((short)16); w.Write("data"u8); w.Write(bytes); w.Write(new byte[bytes]);
        }
        var f = new FileInfo(song);
        var key = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes($"{song}|{f.LastWriteTimeUtc.Ticks}|{f.Length}")).AsSpan(0, 16));
        // A folder in the place of the cache file is refused to everyone, also to root.
        var cache = Directory.CreateDirectory(Path.Combine(AppPaths.Loudness, key + ".loud"));
        try { Assert.NotNull(LoudnessProfile.Load(song, 1, default)); }
        finally { cache.Delete(); Directory.Delete(folder, true); }
    }
}
