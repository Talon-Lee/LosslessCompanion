using LosslessCompanion.Interface;

namespace LosslessCompanion.Tests;

public class BarMathTests
{
    private static void Run(Track t, double seconds) { for (var i = 0; i < (int)(seconds * 120); i++) t.Step(1 / 120.0); }

    [Fact]
    public void SpringArrivesWithoutBounce()
    {
        var t = new Track();
        t.To(1, Curve.Spring, 0.36);
        var highest = 0.0;
        for (var i = 0; i < 120; i++) { t.Step(1 / 120.0); highest = Math.Max(highest, t.Value); }
        Assert.False(t.IsMoving);
        Assert.Equal(1, t.Value);
        Assert.True(highest <= 1);
    }

    [Fact]
    public void SpringTurnsRoundFromWhereItIsWithItsSpeed()
    {
        var t = new Track();
        t.To(1, Curve.Spring, 0.36);
        Run(t, 0.08);
        var (at, speed) = (t.Value, t.Velocity);
        t.To(0, Curve.Spring, 0.28);
        t.Step(0.001);
        Assert.True(speed > 0 && t.Value > at);
        Run(t, 1);
        Assert.Equal(0, t.Value);
    }

    [Fact]
    public void ADelayedCurveWaits()
    {
        var t = new Track(1);
        t.To(0, Curve.EaseOut, 0.14, 0.1);
        t.Step(0.09);
        Assert.Equal(1, t.Value);
        Run(t, 0.3);
        Assert.Equal(0, t.Value);
    }

    [Fact]
    public void TipWaitsThenMovesOnAtOnce()
    {
        var l = new TipLogic();
        object a = new(), b = new();
        l.Enter(a, 0);
        l.Tick(0.4);
        Assert.Null(l.Shown);
        l.Tick(0.5);
        Assert.Same(a, l.Shown);
        l.Leave(a, 1);
        l.Enter(b, 1.02);
        Assert.Same(b, l.Shown);
        l.Leave(b, 2);
        l.Tick(2.07);
        Assert.Null(l.Shown);
        l.Enter(a, 2.2);
        Assert.Same(a, l.Shown);
    }

    [Fact]
    public void APressKeepsTheTipAwayUntilThePointerLeaves()
    {
        var l = new TipLogic();
        object a = new();
        l.Enter(a, 0);
        l.Tick(0.5);
        l.Dismiss();
        Assert.Null(l.Shown);
        l.Enter(a, 1);
        Assert.Null(l.Deadline);
        l.Leave(a, 1.1);
        l.Enter(a, 1.2);
        Assert.Equal(1.7, l.Deadline!.Value, 6);
    }

    [Fact]
    public void TipStaysInTheWindow()
    {
        var (below, above) = BarMath.PlaceTip(80, 16, new(1000, 30, 28, 28), 30, 1040, 640);
        Assert.False(above);
        Assert.Equal(1032, below.Right);
        Assert.Equal(74, below.Y);
        var (up, isAbove) = BarMath.PlaceTip(80, 16, new(500, 600, 32, 32), 30, 1040, 640);
        Assert.True(isAbove);
        Assert.Equal(586, up.Bottom);
    }

    [Fact]
    public void PanelSharesASideAndStaysInside()
    {
        var source = new Box(900, 28, 130, 46);
        Assert.Equal(source.Right - 332, BarMath.PanelTarget(source, 332, 300, true, 1440, 900).X);
        Assert.Equal(1440 - 8 - 332, BarMath.PanelTarget(new(1300, 28, 100, 40), 332, 300, false, 1440, 900).X);
    }

    [Fact]
    public void LabelLeavesBeforeTheRowsCome()
    {
        Assert.Equal(1, BarMath.Departure(2, 0.65), 6);
        Assert.Equal(0, BarMath.Arrival(0, 0.65));
        Assert.Equal(1, BarMath.Arrival(9, 1), 6);
    }

    [Fact]
    public void ASongChangeKnowsItsDirection()
    {
        var d = new SwapDirection();
        d.Follow(3);
        d.Follow(4);
        Assert.Equal(1, d.Sign);
        d.Follow(3);
        Assert.Equal(-1, d.Sign);
        d.Follow(9);
        Assert.Equal(0, d.Sign);
    }
}
