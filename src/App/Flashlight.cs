using Avalonia.Media.Immutable;

namespace LosslessCompanion.UI;

public enum LightShape { Row, Queue, Segment }

/// <summary>
/// The one surface of a selection in a list. It slides to what is chosen, and the light on it leaves a little later and arrives later, like a torch
/// that follows. At rest nothing runs. It draws in its own coordinates, under the items.
/// </summary>
public sealed class SelectionLight : Control
{
    private const double Pill = 0.34, Spill = 0.46, Delay = 0.035, Rim = 0.5, FadeIn = 0.16, FadeOut = 0.12, HandOff = 40, HandOffDelay = 0.04;
    private readonly LightShape shape;
    private readonly bool lightsEdge;
    private readonly Glide x = new(), y = new(), w = new(), h = new(), gx = new(), gy = new(), rim = new(), shown = new(), ghost = new();
    private Rect ghostAt;
    private double clock;
    private readonly Frames frames;

    public Rect Target => new(x.Target, y.Target, w.Target, h.Target);
    public bool IsShown => shown.Target > 0;

    public SelectionLight(LightShape shape = LightShape.Row, bool lightsEdge = false)
    {
        (this.shape, this.lightsEdge) = (shape, lightsEdge);
        IsHitTestVisible = false;
        ClipToBounds = shape == LightShape.Segment;
        frames = new(this, Step);
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e) { base.OnAttachedToVisualTree(e); Look.Changed += InvalidateVisual; }
    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e) { base.OnDetachedFromVisualTree(e); Look.Changed -= InvalidateVisual; }

    private Glide[] All => [x, y, w, h, gx, gy, rim, shown, ghost];

    private bool Step(double passed)
    {
        clock += passed;
        InvalidateVisual();
        var rests = All.All(g => g.IsSettled(clock, g == shown || g == ghost ? 0.005 : 0.1));
        if (rests) foreach (var g in All) g.Jump(g.Target);
        return !rests;
    }

    private Point Focus(Rect r) => new(r.X + Math.Min(shape switch { LightShape.Row => 64, LightShape.Queue => 84, _ => double.MaxValue }, r.Width / 2), r.Y);
    private void Go() { InvalidateVisual(); frames.Wake(); }

    private void Put(Rect r)
    {
        var f = Focus(r);
        x.Jump(r.X); y.Jump(r.Y); w.Jump(r.Width); h.Jump(r.Height);
        gx.Jump(f.X); gy.Jump(f.Y); rim.Jump(r.Center.Y);
    }

    /// <summary>There at once.</summary>
    public void Jump(Rect r) { Put(r); shown.Jump(1); ghost.Jump(0); Go(); }

    /// <summary>From where it is. When it cannot be seen there is nothing to slide from, and it fades in.</summary>
    public void Slide(Rect r, double time = Pill)
    {
        if (!IsShown) { Fade(r); return; }
        var f = Focus(r);
        x.HeadTo(r.X, time, clock); y.HeadTo(r.Y, time, clock); w.HeadTo(r.Width, time, clock); h.HeadTo(r.Height, time, clock);
        gx.HeadTo(f.X, Spill, clock, Delay); gy.HeadTo(f.Y, Spill, clock, Delay); rim.HeadTo(r.Center.Y, Rim, clock);
        Go();
    }

    /// <summary>In where it belongs; what could be seen fades where it was.</summary>
    public void Fade(Rect r)
    {
        if (shown.Value(clock) > 0.01) { ghostAt = Now; ghost.Jump(shown.Value(clock)); ghost.HeadTo(0, FadeOut, clock); }
        Put(r);
        shown.Jump(0);
        shown.HeadTo(1, FadeIn, clock);
        Go();
    }

    /// <summary>The item itself moved or changed its width: along with it, without a movement of its own.</summary>
    public void Carry(Rect r)
    {
        if (!IsShown) { Jump(r); return; }
        if (r == Target) return;
        var f = Focus(r);
        x.Shift(r.X - x.Target); y.Shift(r.Y - y.Target); w.Shift(r.Width - w.Target); h.Shift(r.Height - h.Target);
        gx.Shift(f.X - gx.Target); gy.Shift(f.Y - gy.Target); rim.Shift(r.Center.Y - rim.Target);
        Go();
    }

    /// <summary>The list was scrolled under it in one step: the surface stays where it was seen.</summary>
    public void Shift(double by) { y.Shift(by); gy.Shift(by); rim.Shift(by); InvalidateVisual(); }

    public void Hide(bool fades)
    {
        if (fades && IsShown) shown.HeadTo(0, FadeOut, clock); else { shown.Jump(0); ghost.Jump(0); }
        Go();
    }

    /// <summary>The choice went to another panel, above (-1) or below (1): the surface fades where it is and only the light goes that way.</summary>
    public void Leave(int direction)
    {
        var away = direction * HandOff;
        gy.HeadTo(gy.Target + away, Pill, clock);
        rim.HeadTo(rim.Target + away, Pill, clock);
        shown.HeadTo(0, FadeOut, clock);
        Go();
    }

    /// <summary>It comes from the other panel: the surface fades in where it belongs and the light enters from that side.</summary>
    public void Arrive(Rect r, int direction)
    {
        if (shown.Value(clock) < 0.05 || r != Target)
        {
            Put(r);
            gy.Jump(r.Y + direction * HandOff);
            rim.Jump(r.Center.Y + direction * HandOff);
            shown.Jump(0);
        }
        gy.HeadTo(r.Y, Pill, clock, HandOffDelay);
        rim.HeadTo(r.Center.Y, Pill, clock, HandOffDelay);
        shown.HeadTo(1, FadeIn, clock, HandOffDelay);
        Go();
    }

    /// <summary>How long until the surface covers its place, for what has to stay lit until then.</summary>
    public TimeSpan Arrival => TimeSpan.FromSeconds(Math.Max(y.ArrivesIn(clock), x.ArrivesIn(clock)));

    private Rect Now => new(x.Value(clock), y.Value(clock), Math.Max(0, w.Value(clock)), Math.Max(0, h.Value(clock)));

    private static double Ramp(double v, double from, double to) => Math.Clamp((v - from) / (to - from), 0, 1);

    private static IImmutableBrush Radial(double alpha)
    {
        // Close to a gauss, with no edge that could be seen.
        (double A, double At)[] falloff = [(1, 0), (0.86, 0.18), (0.55, 0.38), (0.26, 0.58), (0.08, 0.79), (0, 1)];
        var brush = new RadialGradientBrush { RadiusX = new(0.5, RelativeUnit.Relative), RadiusY = new(0.5, RelativeUnit.Relative) };
        brush.GradientStops.AddRange(falloff.Select(s => new GradientStop(Color.FromArgb((byte)Math.Round(255 * alpha * s.A), 255, 255, 255), s.At)));
        return brush.ToImmutable();
    }

    private static IImmutableBrush Across(double alpha, bool down) => new ImmutableLinearGradientBrush(
        [new(0, Color.FromArgb(0, 255, 255, 255)), new(0.5, Color.FromArgb((byte)Math.Round(255 * alpha), 255, 255, 255)), new(1, Color.FromArgb(0, 255, 255, 255))],
        startPoint: new RelativePoint(0, 0, RelativeUnit.Relative), endPoint: down ? new RelativePoint(0, 1, RelativeUnit.Relative) : new RelativePoint(1, 0, RelativeUnit.Relative));

    public override void Render(DrawingContext c)
    {
        var (spill, glint, trail) = Look.Light;
        var radius = shape == LightShape.Segment ? 6 : Look.SelectionRadius;
        var fill = shape == LightShape.Segment ? Look.Of(Slot.Thumb) : Look.Selection;
        double alpha = Math.Clamp(shown.Value(clock), 0, 1), left = Math.Clamp(ghost.Value(clock), 0, 1);
        if (left > 0.01) using (c.PushOpacity(left)) c.DrawRectangle(fill, null, new RoundedRect(ghostAt, radius));
        var pill = Now;
        var glow = new Point(gx.Value(clock), gy.Value(clock));
        var home = Focus(pill);
        var behind = Math.Sqrt(Math.Pow(glow.X - home.X, 2) + Math.Pow(glow.Y - home.Y, 2));
        var reach = shape switch { LightShape.Row => new Size(110, 24), LightShape.Queue => new Size(132, 36), _ => new Size(Math.Max(24, w.Target * 0.62), 24) };
        var around = new Rect(glow.X - reach.Width, glow.Y - reach.Height, reach.Width * 2, reach.Height * 2);
        if (alpha * Ramp(behind, 4, 40) is > 0.01 and var t) using (c.PushOpacity(t)) c.DrawRectangle(Radial(trail), null, around);
        if (alpha <= 0.005 || pill.Width <= 0) return;
        using var _ = c.PushOpacity(alpha);
        var rounded = new RoundedRect(pill, radius);
        c.DrawRectangle(fill, null, rounded, shape == LightShape.Segment ? BoxShadows.Parse("0 1 2 0 #22000000") : default);
        using (c.PushClip(rounded))
        {
            c.DrawRectangle(Radial(spill), null, around);
            var line = Math.Min(reach.Width * 2, pill.Width);
            using (c.PushOpacity(1 - Ramp(behind, 1, 14))) c.DrawRectangle(Across(glint, false), null, new Rect(glow.X - line / 2, pill.Y, line, 1));
        }
        // The edge of the panel catches the light beside the chosen row, slowest of all. Hardly to be seen in a light look.
        if (lightsEdge) c.DrawRectangle(Across(glint * 0.6, true), null, new Rect(Bounds.Width - 1, rim.Value(clock) - pill.Height * 1.5, 1, pill.Height * 3));
    }
}
