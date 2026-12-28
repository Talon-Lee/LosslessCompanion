namespace LosslessCompanion;

/// <summary>A value on a spring without bounce. A new aim takes over from the place and speed of that moment, so a movement can be turned around at any time.</summary>
public sealed class Glide
{
    private readonly record struct Leg(double From, double Velocity, double To, double Began, double Time);
    private Leg leg;
    /// <summary>What goes on until a delayed leg begins.</summary>
    private Leg? earlier;

    public Glide(double value = 0) => leg = new(value, 0, value, 0, 0);
    public double Target => leg.To;

    private Leg At(double now) => now < leg.Began && earlier is { } e ? e : leg;

    private static (double Value, double Velocity) Solve(Leg l, double now)
    {
        if (l.Time <= 0) return (l.To, 0);
        double t = Math.Max(0, now - l.Began), w = 2 * Math.PI / l.Time, a = l.From - l.To, b = l.Velocity + w * a, e = Math.Exp(-w * t);
        return (l.To + (a + b * t) * e, (b - w * (a + b * t)) * e);
    }

    public double Value(double now) => Solve(At(now), now).Value;
    public double Velocity(double now) => Solve(At(now), now).Velocity;

    public void HeadTo(double to, double time, double now, double delay = 0)
    {
        var start = now + delay;
        var (value, velocity) = Solve(At(start), start);
        earlier = delay > 0 ? At(now) : null;
        leg = new(value, velocity, to, start, time);
    }

    public void Jump(double value) { earlier = null; leg = new(value, 0, value, 0, 0); }

    /// <summary>The place it is aimed at was moved itself: the whole way goes with it.</summary>
    public void Shift(double by)
    {
        static Leg Moved(Leg l, double d) => l with { From = l.From + d, To = l.To + d };
        leg = Moved(leg, by);
        if (earlier is { } e) earlier = Moved(e, by);
    }

    public bool IsSettled(double now, double tolerance = 0.1) => now >= leg.Began && Math.Abs(Value(now) - leg.To) < tolerance && Math.Abs(Velocity(now)) < tolerance * 20;

    /// <summary>Seconds from now until it is within the tolerance of its aim.</summary>
    public double ArrivesIn(double now, double tolerance = 1)
    {
        var t = 0.0;
        while (t < 2 && (now + t < leg.Began || Math.Abs(Value(now + t) - leg.To) > tolerance)) t += 1 / 120.0;
        return t;
    }
}

/// <summary>Where each line of the queue is. All places are computed here, so that a song can move from where it was and only what is seen has to exist.</summary>
public readonly record struct QueueLayout(int Count, int Current, double Viewport)
{
    public const double Row = 48, Heading = 32, Bottom = 16;

    public int Played => Math.Max(0, Current);
    public int Upcoming => Current < 0 ? 0 : Count - Current - 1;
    /// <summary>The top of the heading "now playing", where the list scrolls to.</summary>
    public double CurrentTop => Played > 0 ? Heading + Played * Row : 0;
    public double UpcomingTop => CurrentTop + (Current < 0 ? 0 : Heading + Row);

    public double RowTop(int index) => index < Current ? Heading + index * Row : index == Current ? CurrentTop + Heading : UpcomingTop + Heading + (index - Current - 1) * Row;

    /// <summary>Room is left below, so that the song that plays can always be at the top.</summary>
    public double Height => Current < 0 ? 0 : Math.Max((Upcoming > 0 ? UpcomingTop + Heading + Upcoming * Row : UpcomingTop) + Bottom, CurrentTop + Viewport);

    /// <summary>The rows that may be seen between two places; a few more do not matter.</summary>
    public (int First, int End) Rows(double top, double bottom)
    {
        var first = Math.Clamp((int)Math.Floor((top - Heading * 3) / Row), 0, Count);
        return (first, Math.Clamp((int)Math.Ceiling(bottom / Row), first, Count));
    }
}

/// <summary>How the screen should get from one state of the queue to the next.</summary>
public enum QueueChange
{
    None,
    /// <summary>The next song: the list moves up and the light goes over to it.</summary>
    Song,
    /// <summary>Removed, added or reordered: the others close up or make room.</summary>
    Edit,
    /// <summary>Another queue, or a song far away: nothing could be followed, so it only fades.</summary>
    Replaced,
}

public static class ListChanges
{
    public static QueueChange Queue(IReadOnlyList<long> old, int oldCurrent, IReadOnlyList<long> now, int current, double viewport)
    {
        long? before = oldCurrent >= 0 && oldCurrent < old.Count ? old[oldCurrent] : null, after = current >= 0 && current < now.Count ? now[current] : null;
        if (before == after)
        {
            if (oldCurrent == current && old.SequenceEqual(now)) return QueueChange.None;
            var known = old.ToHashSet();
            return now.Any(known.Contains) ? QueueChange.Edit : QueueChange.Replaced;
        }
        if (before is not { } b || after is not { } a || !now.Contains(b)) return QueueChange.Replaced;
        for (var i = 0; i < old.Count; i++) if (old[i] == a) return Math.Abs(i - oldCurrent) * QueueLayout.Row <= viewport ? QueueChange.Song : QueueChange.Replaced;
        return QueueChange.Replaced;
    }

    /// <summary>How far the list has to scroll so that what is seen stays put when lines above it went or came.</summary>
    public static double Shift(IReadOnlyList<long> old, QueueLayout was, IReadOnlyList<long> now, QueueLayout next, double top)
    {
        var at = new Dictionary<long, int>();
        for (var i = 0; i < now.Count; i++) at[now[i]] = i;
        for (var i = 0; i < old.Count; i++)
            if (was.RowTop(i) >= top && at.TryGetValue(old[i], out var n)) return next.RowTop(n) - was.RowTop(i);
        return 0;
    }

    /// <summary>
    /// For each line of the new list the place it had before, when the only change is that a few lines went (as after matching a song). Null otherwise:
    /// sorting, or a scan that changes hundreds, is simply there.
    /// </summary>
    public static int[]? Removals<T>(IReadOnlyList<T> old, IReadOnlyList<T> now, int limit = 20) where T : notnull
    {
        if (old.Count - now.Count is var gone && (gone < 1 || gone > limit)) return null;
        var was = new int[now.Count];
        var j = 0;
        for (var i = 0; i < now.Count; i++, j++)
        {
            while (j < old.Count && !EqualityComparer<T>.Default.Equals(old[j], now[i])) j++;
            if (j == old.Count) return null;
            was[i] = j;
        }
        return was;
    }
}
