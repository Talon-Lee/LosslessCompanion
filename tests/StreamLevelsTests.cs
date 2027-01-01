using System.Buffers.Binary;
using System.Diagnostics;

namespace LosslessCompanion.Tests;

public class StreamLevelsTests
{
    private readonly byte[] block = new byte[StreamLevels.Size];
    private long written, now = 1_000_000_000;
    private bool exists = true;
    private readonly StreamLevels levels;

    public StreamLevelsTests()
    {
        Put(0, StreamLevels.Magic); Put(4, StreamLevels.Version); Put(8, StreamLevels.Entries); Put(12, StreamLevels.EntrySize);
        levels = new(b => { if (exists) block.CopyTo(b, 0); return exists; }, () => now);
    }

    private void Put(int at, uint v) => BinaryPrimitives.WriteUInt32LittleEndian(block.AsSpan(at), v);
    private static long Ms(double ms) => (long)(ms / 1000 * Stopwatch.Frequency);
    /// <summary>A part of 10 ms that is heard so many ms from now.</summary>
    private void Write(float l, float r, double inMs)
    {
        var o = StreamLevels.Header + (int)(written % StreamLevels.Entries) * StreamLevels.EntrySize;
        BinaryPrimitives.WriteInt64LittleEndian(block.AsSpan(o), now + Ms(inMs));
        BinaryPrimitives.WriteSingleLittleEndian(block.AsSpan(o + 8), l);
        BinaryPrimitives.WriteSingleLittleEndian(block.AsSpan(o + 12), r);
        BinaryPrimitives.WriteInt64LittleEndian(block.AsSpan(16), ++written);
    }

    [Fact] public void WithoutAChangedAmExclusiveThereIsNoMeter()
    {
        exists = false;
        Assert.Null(levels.Now());
        exists = true;
        Assert.Equal((0f, 0f), levels.Now());
        Put(4, 2);
        Assert.Null(levels.Now());
        Put(4, 1); Put(0, 0);
        Assert.Null(levels.Now());
    }

    [Fact] public void OnlyWhatIsHeardNowCounts()
    {
        Write(0.9f, 0.9f, -25);
        Write(0.3f, 0.1f, -15);
        Write(0.4f, 0.1f, -5);
        // Already on its way to the DAC, but not heard yet.
        Write(1, 1, 5);
        Write(1, 1, 15);
        var (l, r) = levels.Now()!.Value;
        Assert.Equal(Math.Sqrt((0.09 + 0.16) / 2), l, 4);
        Assert.Equal(0.1, r, 4);
        now += Ms(300);
        Assert.Equal((0f, 0f), levels.Now());
    }

    [Fact] public void TheRingGoesRoundAndABrokenValueDoesNoHarm()
    {
        for (var i = 0; i < 500; i++) { Write(0.25f, 0.5f, 0); now += Ms(10); }
        Assert.Equal((0.25f, 0.5f), levels.Now());
        Write(float.NaN, 7, 0);
        Write(float.NaN, 7, 0);
        Assert.Equal((0f, 1f), levels.Now());
        // Apple Music was started again and counts from the beginning.
        written = 0;
        for (var i = 0; i < 3; i++) Write(0.1f, 0.1f, -i);
        Assert.Equal(0.1f, levels.Now()!.Value.Left, 4);
    }

    [Theory, InlineData(-8), InlineData(-20), InlineData(-30)] public void ZeroVuIsFoundWhileTheSongPlays(double loud)
    {
        levels.Reference.Follow("a");
        var start = levels.Reference.Value;
        var random = new Random(1);
        var steps = new List<double>();
        for (var i = 0; i < 9000; i++)
        {
            // A fifth of the song is as loud as that, the rest is softer.
            var v = (float)Math.Pow(10, (i / 50 % 5 == 0 ? loud : loud - 3 - random.NextDouble() * 12) / 20);
            Write(v, v, 0);
            now += Ms(10);
            var before = levels.Reference.Value;
            levels.Now();
            steps.Add(Math.Abs(levels.Reference.Value - before));
        }
        Assert.Equal(loud, levels.Reference.Value, 1.1);
        Assert.NotEqual(start, levels.Reference.Value);
        Assert.True(steps.Max() < 0.7);
        levels.Reference.Follow("a");
        var kept = levels.Reference.Value;
        levels.Reference.Follow("b");
        Assert.Equal(kept, levels.Reference.Value);
    }
}
