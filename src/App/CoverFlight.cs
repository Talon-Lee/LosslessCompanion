using Avalonia.Media.Imaging;
using LosslessCompanion.Interface;

namespace LosslessCompanion.UI;

/// <summary>
/// The cover of the bar grows into the cover of the player page and back, while the page fades around it. Both covers are hidden on the way,
/// so there is only ever one, and it can turn round from where it is.
/// </summary>
public sealed class FlightLayer : Control
{
    private const double Opening = 0.36, Closing = 0.28, BarRadius = 11, PageRadius = 14;

    private readonly Track progress = new(0, 0.0005), sharp = new();
    private readonly Frames ticker;
    private Bitmap? small, large;
    private Box bar, page;
    private bool opens, carriesHint;
    private double waited;
    private string key = "";
    public bool IsFlying { get; private set; }
    /// <summary>The two ends hide or come back.</summary>
    public event Action<bool>? Flying;

    public FlightLayer()
    {
        IsHitTestVisible = false;
        ticker = new(this, Step);
    }

    /// <summary>False when there is nothing to fly with: then the page only fades.</summary>
    public bool Start(bool opening, CoverView from, Box barBox, Box pageBox)
    {
        if (IsFlying) { Turn(opening); return true; }
        if (Motion.Reduced || Hand.IsKeyboard || barBox.Width <= 0 || from.Shown is not { } cover || from.Current is not { } picture) return false;
        (small, large, key) = (picture, null, cover.Key);
        (bar, page, opens, carriesHint, waited) = (barBox, pageBox, opening, opening, 0);
        var pixels = pageBox.Width * (TopLevel.GetTopLevel(this)?.RenderScaling ?? 1.5);
        sharp.Set(0);
        if (ArtworkStore.TryGet(cover, pixels, out var known) && known != null) { large = known; sharp.Set(1); }
        // Going back without the large picture would fly a blurred one.
        else if (!opening) return false;
        else _ = Load(cover, pixels);
        progress.Set(opening ? 0 : 1);
        progress.To(opening ? 1 : 0, Curve.Spring, opening ? Opening : Closing);
        IsFlying = true;
        Flying?.Invoke(true);
        InvalidateVisual();
        ticker.Wake();
        return true;
    }

    private async Task Load(Cover c, double pixels)
    {
        var loaded = await ArtworkStore.Load(c, pixels);
        if (!IsFlying || key != c.Key || large != null || loaded == null) return;
        large = loaded;
        sharp.To(1, Curve.Linear, 0.1);
        ticker.Wake();
    }

    /// <summary>The page was opened or closed on the way, by any means: the same cover goes the other way with the speed it has.</summary>
    public void Turn(bool opening)
    {
        if (!IsFlying || opens == opening) return;
        opens = opening;
        waited = 0;
        progress.To(opening ? 1 : 0, Curve.Spring, opening ? Opening : Closing);
        ticker.Wake();
    }

    /// <summary>Another song on the way.</summary>
    public async void Change(Cover c)
    {
        if (!IsFlying || c.Key == key) return;
        key = c.Key;
        var little = await ArtworkStore.Load(c, bar.Width * 2);
        var big = await ArtworkStore.Load(c, page.Width * 1.5);
        if (!IsFlying || key != c.Key || little == null) return;
        (small, large) = (little, big);
        sharp.Set(big == null ? 0 : 1);
        InvalidateVisual();
    }

    public void Land()
    {
        if (!IsFlying) return;
        IsFlying = false;
        progress.Set(progress.Target);
        (small, large, key) = (null, null, "");
        Flying?.Invoke(false);
        InvalidateVisual();
    }

    private bool Step(double dt)
    {
        if (!IsFlying) return false;
        var moving = progress.Step(dt) | sharp.Step(dt);
        InvalidateVisual();
        if (moving) return true;
        // The page shows the large picture; stay at the end until it is here too, but not for ever.
        if (opens && sharp.Value < 1 && (waited += dt) < 1) return true;
        Land();
        return false;
    }

    public override void Render(DrawingContext c)
    {
        if (!IsFlying || small == null) return;
        var p = Math.Clamp(progress.Value, 0, 1);
        var now = Box.Mix(bar, page, p);
        var rect = new Rect(now.X, now.Y, now.Width, now.Height);
        // In the bar only the left corners are round.
        double leading = BarMath.Mix(BarRadius, PageRadius, p), trailing = PageRadius * p;
        var shape = new RoundedRect(rect, leading, trailing, trailing, leading);
        if (p > 0)
            c.DrawRectangle(Look.Background, null, shape, new BoxShadows(new BoxShadow { OffsetY = 18 * p, Blur = 60 * p, Color = Look.WithAlpha(Colors.Black, 0.27 * p) }));
        using var _ = c.PushClip(shape);
        using var __ = c.PushRenderOptions(new RenderOptions { BitmapInterpolationMode = BitmapInterpolationMode.HighQuality });
        CoverView.Picture(c, small, rect);
        // The start looks exactly like the bar; then the large picture takes over, so no small one is ever seen enlarged.
        var show = Math.Min(BarMath.Ramp(p, 0.02, 0.2), sharp.Value);
        if (large != null && show > 0) using (c.PushOpacity(show)) CoverView.Picture(c, large, rect);
        var hint = carriesHint ? 1 - BarMath.Ramp(p, 0, 0.2) : 0;
        if (hint <= 0) return;
        using var ___ = c.PushOpacity(hint);
        c.FillRectangle(new SolidColorBrush(Colors.Black, 0.46), rect);
        using var ____ = c.PushTransform(Matrix.CreateScale(0.9, 0.9) * Matrix.CreateTranslation(rect.Center.X - 9, rect.Center.Y - 9));
        c.DrawGeometry(Brushes.White, null, Ui.Shape(Icons.Expand));
    }
}
