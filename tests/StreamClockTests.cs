namespace LosslessCompanion.Tests;

public class StreamClockTests
{
    /// <summary>As measured: whole seconds, 1.0 to 1.3 s apart, and the first sound 1.6 s after the title.</summary>
    private static StreamClock Playing(double start, double until, int seed, out double truth)
    {
        var clock = new StreamClock();
        var random = new Random(seed);
        clock.Restart(100, true);
        for (var t = 100.3; t < until; t += 1 + random.NextDouble() * 0.3) clock.Report(Math.Floor(Math.Max(0, t - start)), t);
        truth = until - start;
        return clock;
    }

    [Fact]
    public void WholeSecondsBecomeAPlace()
    {
        for (var seed = 0; seed < 50; seed++)
        {
            var clock = Playing(101.6, 125, seed, out var truth);
            Assert.InRange(clock.At(125) - truth, -0.2, 0.2);
        }
    }

    [Fact]
    public void APauseKeepsTheFinerPlace()
    {
        var clock = Playing(100, 130.7, 3, out var truth);
        clock.SetRunning(false, 130.7);
        clock.Report(30, 130.8);
        Assert.InRange(clock.At(500) - truth, -0.2, 0.2);
        clock.SetRunning(true, 500);
        Assert.InRange(clock.At(500.5) - truth - 0.5, -0.2, 0.2);
        clock.Report(12, 501);   // moved in Apple Music itself
        clock.SetRunning(false, 501);
        Assert.InRange(clock.At(501), 12, 13);
    }

    [Fact]
    public void AfterAJumpTheOldPlaceIsIgnored()
    {
        var clock = Playing(100, 110, 1, out _);
        clock.Seek(60, 110);
        clock.Report(10, 110.4);
        Assert.InRange(clock.At(110.5), 60.4, 60.6);
        clock.Report(61, 111.9);
        Assert.InRange(clock.At(112), 61, 62.2);
    }

    [Fact]
    public void AJumpInAppleMusicIsFollowed()
    {
        var clock = Playing(100, 120, 2, out _);
        clock.Report(95, 121);
        Assert.InRange(clock.At(121), 95, 96);
        clock.Report(3, 122.1);
        Assert.InRange(clock.At(122.1), 3, 4);
    }

    [Fact]
    public void ASongThatIsStillLoadingIsNotCountedOn()
    {
        var clock = new StreamClock();
        clock.Restart(100, true);
        for (var t = 100.3; t < 105; t += 1.1) { clock.Report(0, t); Assert.InRange(clock.At(t + 1), 0, 0.999); }
        clock.Report(1, 105);
        Assert.InRange(clock.At(105.1), 1, 2);
        // The same song from its start again.
        clock.Seek(0, 110);
        Assert.InRange(clock.At(113), 0, 0.999);
        // Anywhere else the place goes on without a report.
        clock.Seek(60, 120);
        Assert.InRange(clock.At(121), 60.9, 61.1);
    }
}
