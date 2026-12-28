namespace LosslessCompanion.Interface;

/// <summary>The maths of the moving parts of the player bar, without a window, so that it can be tested.</summary>
public readonly record struct Box(double X, double Y, double Width, double Height)
{
    public double Right => X + Width;
    public double Bottom => Y + Height;
    public double MidX => X + Width / 2;
    public double MidY => Y + Height / 2;
    public bool Contains(double x, double y) => x >= X && x < Right && y >= Y && y < Bottom;
    public static Box Mix(Box a, Box b, double t) => new(BarMath.Mix(a.X, b.X, t), BarMath.Mix(a.Y, b.Y, t), Math.Max(0, BarMath.Mix(a.Width, b.Width, t)), Math.Max(0, BarMath.Mix(a.Height, b.Height, t)));
}

public static class BarMath
{
    public static double Mix(double a, double b, double t) => a + (b - a) * t;
    public static double Ramp(double value, double start, double end) => Math.Clamp((value - start) / (end - start), 0, 1);
    public static double EaseOut(double t) => 1 - Math.Pow(1 - Math.Clamp(t, 0, 1), 3);
    public static double EaseInOut(double t) { t = Math.Clamp(t, 0, 1); return t * t * (3 - 2 * t); }

    /// <summary>A cubic Bézier from (0,0) to (1,1), read at x.</summary>
    public static double Bezier(double x1, double y1, double x2, double y2, double x)
    {
        static double At(double a, double b, double t) => 3 * (1 - t) * (1 - t) * t * a + 3 * (1 - t) * t * t * b + t * t * t;
        x = Math.Clamp(x, 0, 1);
        double low = 0, high = 1;
        for (var i = 0; i < 24; i++) { var m = (low + high) / 2; if (At(x1, x2, m) < x) low = m; else high = m; }
        return At(y1, y2, (low + high) / 2);
    }

    /// <summary>How long after the start of an ease-out it has gone this far.</summary>
    public static double EaseOutInverse(double done) => 1 - Math.Cbrt(1 - Math.Clamp(done, 0, 1));

    /// <summary>How deep a lifted surface is painted so that it is as deep as its button under the pointer.</summary>
    public static double LiftDepth(double resting, double hover = 0.06, double lifted = 0.08) => Math.Max(0, 1 - (1 - resting - hover) / (1 - lifted));

    /// <summary>The tip goes below its button, or above when there is no room, and stays 8 inside the window.</summary>
    public static (Box Bubble, bool IsAbove) PlaceTip(double textWidth, double textHeight, Box source, double distance, double width, double height)
    {
        double w = Math.Ceiling(textWidth + 20), h = Math.Ceiling(textHeight + 10), below = source.MidY + distance;
        var above = below + h > height - 8 && source.MidY - distance - h >= 8;
        var x = Math.Max(8, Math.Min(source.MidX - w / 2, width - 8 - w));
        return (new(Math.Round(x), Math.Round(above ? source.MidY - distance - h : below), w, h), above);
    }

    /// <summary>A panel shares the top and one side with its button, grows the other way and stays inside the window.</summary>
    public static Box PanelTarget(Box source, double width, double height, bool trailing, double windowWidth, double windowHeight)
    {
        var x = trailing ? source.Right - width : source.X;
        return new(Math.Max(8, Math.Min(x, windowWidth - 8 - width)), Math.Max(8, Math.Min(source.Y, windowHeight - 8 - height)), width, height);
    }

    /// <summary>How far a part of the button's label has left: one after another, all gone early.</summary>
    public static double Departure(int index, double progress) { var s = 0.04 + 0.13 * Math.Min(index, 4); return EaseInOut(Ramp(progress, s, s + 0.32)); }
    /// <summary>How far a row of the panel has come: only when the panel is nearly there.</summary>
    public static double Arrival(int index, double progress) { var s = 0.72 + 0.028 * Math.Min(index, 6); return EaseOut(Ramp(progress, s, s + 0.1)); }
}

public enum Curve { Linear, EaseOut, Spring }

/// <summary>
/// One value on its way. A spring here has no bounce and keeps its speed when it is sent somewhere else, so a movement can turn round half way.
/// </summary>
public sealed class Track(double value = 0, double precision = 0.001)
{
    private double from = value, to = value, time, duration, wait, velocity;
    private Curve curve;
    public double Value { get; private set; } = value;
    public double Target => to;
    public double Velocity => velocity;
    public bool IsMoving { get; private set; }

    public void Set(double v) { from = to = Value = v; velocity = 0; IsMoving = false; }

    public void To(double target, Curve how, double seconds, double delay = 0)
    {
        if (seconds <= 0) { Set(target); return; }
        (from, to, time, duration, wait, curve) = (Value, target, 0, seconds, delay, how);
        IsMoving = true;
    }

    /// <summary>True while it has not arrived.</summary>
    public bool Step(double seconds)
    {
        if (!IsMoving) return false;
        if (wait > 0) { var rest = seconds - wait; wait -= seconds; if (rest <= 0) return true; seconds = rest; }
        if (curve == Curve.Spring)
        {
            var w = 2 * Math.PI / duration;
            double x = Value - to, b = velocity + w * x, e = Math.Exp(-w * seconds);
            Value = to + (x + b * seconds) * e;
            velocity = (velocity - w * b * seconds) * e;
            if (Math.Abs(Value - to) < precision && Math.Abs(velocity) < precision * 40) Set(to);
        }
        else
        {
            time += seconds;
            var t = Math.Min(1, time / duration);
            var next = BarMath.Mix(from, to, curve == Curve.Linear ? t : BarMath.EaseOut(t));
            if (seconds > 0) velocity = (next - Value) / seconds;
            Value = next;
            if (t >= 1) Set(to);
        }
        return IsMoving;
    }
}

/// <summary>When the tip of a button appears, moves on to the next button and leaves. Only times, nothing on the screen.</summary>
public sealed class TipLogic
{
    public const double Dwell = 0.5, Linger = 0.07, Grace = 0.3;
    public object? Hovered { get; private set; }
    public object? Shown { get; private set; }
    private object? muted;
    private double? opensAt, closesAt;
    private double warmUntil = double.NegativeInfinity;

    /// <summary>When <see cref="Tick"/> is wanted next.</summary>
    public double? Deadline => opensAt ?? closesAt;

    public void Enter(object id, double time)
    {
        Hovered = id;
        if (muted != id) muted = null;
        if (muted != null) return;
        if (Shown != null || time < warmUntil) (Shown, opensAt, closesAt) = (id, null, null);
        else opensAt = time + Dwell;
    }

    public void Leave(object id, double time)
    {
        if (Hovered != id) return;
        (Hovered, muted, opensAt) = (null, null, null);
        if (Shown != null) closesAt = time + Linger;
    }

    /// <summary>A press, a scroll, another page, the window in the back: gone at once, and quiet until the pointer leaves the button.</summary>
    public void Dismiss()
    {
        muted = Hovered ?? muted;
        (Shown, opensAt, closesAt, warmUntil) = (null, null, null, double.NegativeInfinity);
    }

    public void Tick(double time)
    {
        if (opensAt <= time) (Shown, opensAt) = (Hovered, null);
        if (closesAt <= time) { warmUntil = closesAt.Value + Grace; (Shown, closesAt) = (null, null); }
    }
}

/// <summary>Which way a change of song goes: 1 for the next one in the queue, -1 for the one before, 0 for anywhere else.</summary>
public sealed class SwapDirection
{
    private int? index;
    public int Sign { get; private set; }
    public void Follow(int? now)
    {
        if (now is { } n && index is { } old && old != n) Sign = Math.Abs(n - old) == 1 ? n - old : 0;
        index = now;
    }
}
