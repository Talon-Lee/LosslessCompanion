namespace LosslessCompanion.Tests;

public class MotionTests
{
    [Fact]
    public void GlideArrivesWithoutBounce()
    {
        var g = new Glide(0);
        g.HeadTo(100, 0.34, 0);
        var last = 0.0;
        for (var t = 0.0; t < 1; t += 1 / 60.0) { var v = g.Value(t); Assert.InRange(v, last - 1e-9, 100 + 1e-9); last = v; }
        Assert.True(g.IsSettled(1));
    }

    [Fact]
    public void GlideTurnsAroundFromWhereItIs()
    {
        var g = new Glide(0);
        g.HeadTo(100, 0.34, 0);
        var (place, speed) = (g.Value(0.1), g.Velocity(0.1));
        g.HeadTo(0, 0.34, 0.1);
        Assert.Equal(place, g.Value(0.1), 6);
        Assert.Equal(speed, g.Velocity(0.1), 6);
    }

    [Fact]
    public void DelayedGlideKeepsGoingUntilItBegins()
    {
        var g = new Glide(0);
        g.HeadTo(10, 0.2, 0, delay: 0.1);
        Assert.Equal(0, g.Value(0.05), 6);
        Assert.False(g.IsSettled(0.05));
        Assert.True(g.Value(0.2) > 0);
        g.Shift(5);
        Assert.Equal(15, g.Target);
    }

    [Fact]
    public void QueuePlacesAndRoomBelow()
    {
        var l = new QueueLayout(5, 2, 600);
        Assert.Equal(32, l.RowTop(0));
        Assert.Equal(128, l.CurrentTop);
        Assert.Equal(160, l.RowTop(2));
        Assert.Equal(240, l.RowTop(3));
        Assert.Equal(728, l.Height);
        Assert.Equal(0, new QueueLayout(0, -1, 600).Height);
    }

    [Theory]
    [InlineData(new long[] { 1, 2, 3 }, 0, new long[] { 1, 2, 3 }, 0, QueueChange.None)]
    [InlineData(new long[] { 1, 2, 3 }, 0, new long[] { 1, 2, 3 }, 1, QueueChange.Song)]
    [InlineData(new long[] { 1, 2, 3 }, 0, new long[] { 1, 3 }, 0, QueueChange.Edit)]
    [InlineData(new long[] { 1, 2, 3 }, 0, new long[] { 7, 8 }, 0, QueueChange.Replaced)]
    [InlineData(new long[] { }, -1, new long[] { 7, 8 }, 0, QueueChange.Replaced)]
    public void QueueChanges(long[] old, int was, long[] now, int current, QueueChange expected) => Assert.Equal(expected, ListChanges.Queue(old, was, now, current, 600));

    [Fact]
    public void FarJumpOnlyFades()
    {
        var ids = Enumerable.Range(0, 100).Select(i => (long)i).ToArray();
        Assert.Equal(QueueChange.Replaced, ListChanges.Queue(ids, 0, ids, 50, 600));
    }

    [Fact]
    public void ScrollFollowsRowsRemovedAbove()
    {
        long[] old = [1, 2, 3, 4], now = [2, 3, 4];
        Assert.Equal(-48, ListChanges.Shift(old, new(4, 2, 100), now, new(3, 1, 100), 80));
    }

    [Fact]
    public void RemovalsOnlyWhenFewLinesWent()
    {
        Assert.Equal([0, 2, 3], ListChanges.Removals(["a", "b", "c", "d"], ["a", "c", "d"])!);
        Assert.Null(ListChanges.Removals(["a", "b"], ["b", "a"]));
        Assert.Null(ListChanges.Removals(["a", "b", "c"], ["c", "a"]));
        Assert.Null(ListChanges.Removals(Enumerable.Range(0, 100).ToList(), [1]));
    }
}
