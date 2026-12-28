using Avalonia.Media.Imaging;

namespace LosslessCompanion.UI;

/// <summary>
/// A new theme or a new light or dark look. A picture of the old one is laid over the window and a circle is cut out of it, from the place of the click.
/// The app underneath is the real one all the time. From the keyboard, from Windows or with movement reduced the picture simply fades.
/// </summary>
public sealed class ThemeReveal : Control
{
    private readonly RenderTargetBitmap picture;
    private readonly Point? from;
    private readonly Frames frames;
    private double time;
    private static readonly Avalonia.Animation.Easings.Easing Opening = new Avalonia.Animation.Easings.SplineEasing(0.4, 0, 0.2, 1);
    private double Seconds => from == null ? 0.2 : 0.45;

    private ThemeReveal(RenderTargetBitmap picture, Point? from)
    {
        (this.picture, this.from) = (picture, from);
        IsHitTestVisible = false;
        frames = new(this, passed =>
        {
            time += passed;
            InvalidateVisual();
            if (time < Seconds) return true;
            if (Parent is Panel p) { p.Children.Remove(this); picture.Dispose(); }
            return false;
        });
    }

    public static void Run(Window w, Action change)
    {
        if (w.Content is not Panel root || w.ClientSize.Width < 1) { change(); return; }
        var scale = w.RenderScaling;
        var picture = new RenderTargetBitmap(new((int)Math.Ceiling(w.ClientSize.Width * scale), (int)Math.Ceiling(w.ClientSize.Height * scale)), new(96 * scale, 96 * scale));
        // One that is still opening is part of the picture, and this one goes on from there.
        picture.Render(w);
        foreach (var old in root.Children.OfType<ThemeReveal>().ToList()) { root.Children.Remove(old); old.picture.Dispose(); }
        var cover = new ThemeReveal(picture, Hand.Clicked && !Motion.Reduced ? Hand.At : null);
        root.Children.Add(cover);
        change();
        root.UpdateLayout();
        cover.frames.Wake();
    }

    public override void Render(DrawingContext c)
    {
        if (time >= Seconds || TopLevel.GetTopLevel(this) is not Window w) return;
        // A maximised window is padded; the picture is of the whole of it.
        var at = this.TranslatePoint(default, w) ?? default;
        var all = new Rect(-at.X, -at.Y, w.ClientSize.Width, w.ClientSize.Height);
        if (from is not { } click) { using (c.PushOpacity(1 - Motion.Out.Ease(time / Seconds))) c.DrawImage(picture, all); return; }
        var centre = click - at;
        var reach = new[] { all.TopLeft, all.TopRight, all.BottomLeft, all.BottomRight }.Max(p => Point.Distance(p, centre));
        var radius = 0.5 + reach * Opening.Ease(time / Seconds);
        using (c.PushGeometryClip(new CombinedGeometry(GeometryCombineMode.Exclude, new RectangleGeometry(all), new EllipseGeometry(new(centre.X - radius, centre.Y - radius, radius * 2, radius * 2)))))
            c.DrawImage(picture, all);
    }
}
