using LosslessCompanion.Interface;

namespace LosslessCompanion.Tests;

public class WaveLayoutTests
{
    [Theory, InlineData(617, 1), InlineData(617.3, 1.25), InlineData(401, 1.5), InlineData(83, 1.75), InlineData(640, 2)]
    public void BarsAndGapsAreWholePixelsAndFitTheWidth(double width, double scale)
    {
        var l = WaveLayout.For(width, scale);
        bool Whole(double v) => Math.Abs(v * scale - Math.Round(v * scale)) < 1e-6;
        Assert.True(Whole(l.Pitch) && Whole(l.BarWidth) && Whole(l.Left));
        var end = l.X(l.Count - 1) + l.BarWidth;
        Assert.InRange(end, width - l.Pitch - 1, width);
        Assert.True(Math.Abs(l.Left - (width - end)) <= 2 / scale);
    }

    [Fact] public void ABarIsPlayedOnceItsMiddleIsReached()
    {
        var l = WaveLayout.For(400, 1);
        Assert.Equal(0, l.Played(0));
        Assert.Equal(1, l.Played(l.X(0) + l.BarWidth / 2));
        Assert.Equal(10, l.Played(l.X(10)));
        Assert.Equal(l.Count, l.Played(400));
    }

    [Fact] public void ATinyWidthStillHasOneBar() => Assert.Equal(1, WaveLayout.For(1, 1).Count);

    [Theory, InlineData(1), InlineData(1.25), InlineData(2)] public void HeightsAreTheSameAboveAndBelowTheMiddle(double scale)
    {
        for (var level = 0.0; level <= 1; level += 0.07) Assert.Equal(0, WaveLayout.Height(level, 20, scale) * scale % 2, 6);
    }
}
