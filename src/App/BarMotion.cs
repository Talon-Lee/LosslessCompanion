using Avalonia.Animation;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Media.Imaging;
using Avalonia.Media.Transformation;
using Avalonia.Threading;
using Avalonia.VisualTree;
using LosslessCompanion.Interface;

namespace LosslessCompanion.UI;

/// <summary>One content for another: the old one is gone in the first 40% of 200 ms, then the new one comes, so two texts never lie over each other.</summary>
public sealed class SwapBox : Panel
{
    private readonly Track progress = new(1);
    private readonly Frames ticker;
    private Control? now, old;
    private string? key;
    private double sign;

    public SwapBox() => ticker = new(this, dt => { progress.Step(dt); Paint(); return progress.IsMoving; });

    /// <summary>The same key keeps what is there; <paramref name="refresh"/> can bring it up to date.</summary>
    public void Show(string newKey, Func<Control> make, int direction = 0, Action<Control>? refresh = null)
    {
        if (newKey == key && now != null) { refresh?.Invoke(now); return; }
        var first = key == null;
        key = newKey;
        if (old != null) Children.Remove(old);
        old = now;
        now = make();
        Children.Add(now);
        sign = Motion.Reduced ? 0 : direction;
        progress.Set(0);
        if (first || old == null || Hand.IsKeyboard || !IsEffectivelyVisible || TopLevel.GetTopLevel(this) == null) progress.Set(1);
        else { old.IsHitTestVisible = false; progress.To(1, Curve.EaseOut, 0.2); ticker.Wake(); }
        Paint();
    }

    public void Forget() { Children.Clear(); (now, old, key) = (null, null, null); }

    private void Paint()
    {
        var p = progress.Value;
        if (now == null) return;
        now.Opacity = BarMath.Ramp(p, 0.4, 1);
        now.RenderTransform = p >= 1 || sign == 0 ? null : new TranslateTransform(sign * 6 * (1 - now.Opacity), 0);
        if (old == null) return;
        old.Opacity = 1 - BarMath.Ramp(p, 0, 0.4);
        old.RenderTransform = sign == 0 ? null : new TranslateTransform(-sign * 6 * (1 - old.Opacity), 0);
        if (p >= 1) { Children.Remove(old); old = null; }
    }
}

/// <summary>
/// The cover where the song changes: the new one is laid over the old in 200 ms, and until it is read the old one stays.
/// </summary>
public sealed class CoverView : Control
{
    private readonly double radius;
    private readonly Track mix = new(1), note = new();
    private readonly Frames ticker;
    private Bitmap? now, before;
    private Cover? cover;
    private string? drawn;
    private IDisposable? late;
    public Bitmap? Current => now;
    public Cover? Shown => cover;

    public CoverView(double side, double radius)
    {
        this.radius = radius;
        Width = Height = side;
        ticker = new(this, dt => { var a = mix.Step(dt); var b = note.Step(dt); InvalidateVisual(); if (!a) before = null; return a || b; });
    }

    // It draws itself, so it has to be told of another theme.
    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e) { base.OnAttachedToVisualTree(e); Look.Changed += InvalidateVisual; }
    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e) { base.OnDetachedFromVisualTree(e); Look.Changed -= InvalidateVisual; }

    public void Resize(double side)
    {
        if (Math.Abs(side - Width) < 0.5) return;
        Width = Height = side;
        if (cover is { } c) { cover = null; Show(c); }
        InvalidateVisual();
    }

    public void Show(Cover c)
    {
        if (cover?.Key == c.Key) return;
        cover = c;
        late?.Dispose();
        var pixels = Width * (TopLevel.GetTopLevel(this)?.RenderScaling ?? 1.5);
        if (ArtworkStore.TryGet(c, pixels, out var known)) { Set(known, 0.2); return; }
        var borrowed = ArtworkStore.Borrow(c);
        if (borrowed != null) Set(borrowed, 0.2);
        // Only a cover that takes its time shows the note.
        else if (now == null) late = DispatcherTimer.RunOnce(() => { note.To(1, Curve.EaseOut, 0.14); ticker.Wake(); }, Motion.Ms(200));
        _ = Load(c, pixels);
    }

    private async Task Load(Cover c, double pixels)
    {
        var loaded = await ArtworkStore.Load(c, pixels);
        if (cover?.Key != c.Key) return;
        late?.Dispose();
        Set(loaded, 0.2);
    }

    private void Set(Bitmap? b, double seconds)
    {
        if (b == null) note.Set(1);
        if (ReferenceEquals(b, now)) { drawn = cover?.Key; InvalidateVisual(); return; }
        // A sharper picture of the same cover takes its place; the fade from the song before goes on.
        if (b != null && drawn == cover?.Key) { now = b; InvalidateVisual(); return; }
        drawn = cover?.Key;
        (before, now) = (now, b);
        mix.Set(0);
        if (TopLevel.GetTopLevel(this) != null && IsEffectivelyVisible && !(before == null && note.Value == 0 && Hand.IsKeyboard)) mix.To(1, Curve.EaseOut, seconds);
        else mix.Set(1);
        if (!mix.IsMoving) before = null;
        InvalidateVisual();
        if (mix.IsMoving) ticker.Wake();
    }

    public static void Picture(DrawingContext c, Bitmap b, Rect into)
    {
        // Fills the square; what is longer on one side is cut off on both ends.
        var side = Math.Min(b.Size.Width, b.Size.Height);
        c.DrawImage(b, new Rect((b.Size.Width - side) / 2, (b.Size.Height - side) / 2, side, side), into);
    }

    public override void Render(DrawingContext c)
    {
        var all = new Rect(Bounds.Size);
        using var _ = c.PushClip(new RoundedRect(all, radius));
        using var __ = c.PushRenderOptions(new RenderOptions { BitmapInterpolationMode = BitmapInterpolationMode.HighQuality });
        c.FillRectangle(Look.InkAt(0.06), all);
        var symbol = now == null ? note.Value : before == null && mix.Value < 1 ? note.Value * (1 - mix.Value) : 0;
        if (symbol > 0)
        {
            var side = Math.Clamp(Bounds.Width * 0.34, 14, 72);
            var k = side / 20;
            using (c.PushOpacity(symbol))
            using (c.PushTransform(Matrix.CreateScale(k, k) * Matrix.CreateTranslation((Bounds.Width - side) / 2, (Bounds.Height - side) / 2)))
                c.DrawGeometry(Look.Tertiary, null, Ui.Shape(Icons.Note));
        }
        if (before != null) Picture(c, before, all);
        if (now != null) using (c.PushOpacity(mix.Value)) Picture(c, now, all);
    }
}

/// <summary>The turning arc over a cover, only when the song has made us wait 0.2 s.</summary>
public sealed class LateSpinner : Control
{
    private readonly Frames ticker;
    private readonly Track shade = new();
    private IDisposable? late;
    private bool loading, on;
    private double angle;

    public LateSpinner()
    {
        IsHitTestVisible = false;
        ticker = new(this, dt =>
        {
            shade.Step(dt);
            angle += dt * 360;
            InvalidateVisual();
            return (on && IsEffectivelyVisible) || shade.IsMoving;
        });
    }

    public bool IsLoading
    {
        set
        {
            // The turning stops while the bar is out of sight, and goes on when it is back.
            if (value == loading) { if (on) ticker.Wake(); return; }
            loading = value;
            late?.Dispose();
            if (value) late = DispatcherTimer.RunOnce(() => { on = true; shade.To(1, Curve.EaseOut, 0.12); ticker.Wake(); }, Motion.Ms(200));
            else if (on) { on = false; shade.To(0, Curve.EaseOut, 0.12); ticker.Wake(); }
        }
    }

    public override void Render(DrawingContext c)
    {
        if (shade.Value <= 0) return;
        using var _ = c.PushOpacity(shade.Value);
        c.FillRectangle(new SolidColorBrush(Colors.Black, 0.4), new(Bounds.Size));
        var centre = new Point(Bounds.Width / 2, Bounds.Height / 2);
        const double r = 8;
        Point At(double degrees) => centre + new Point(Math.Cos(degrees * Math.PI / 180) * r, Math.Sin(degrees * Math.PI / 180) * r);
        var arc = new StreamGeometry();
        using (var o = arc.Open()) { o.BeginFigure(At(angle), false); o.ArcTo(At(angle + 270), new(r, r), 0, true, SweepDirection.Clockwise); }
        c.DrawGeometry(null, new Pen(Brushes.White, 2, lineCap: PenLineCap.Round), arc);
    }
}

public static class BarKeys
{
    private static readonly ITransform Full = TransformOperations.Parse("scale(1)"), Small = TransformOperations.Parse("scale(0.6)");

    /// <summary>The symbol of a key becomes another: the old one shrinks away while the new one grows. By keyboard it is simply there.</summary>
    public static void SwapIcon(IconView icon, string data)
    {
        if (icon.Data == data) return;
        var was = icon.Data;
        icon.Data = data;
        if (was == null || Hand.IsKeyboard || Motion.Reduced || icon.Parent is not Panel host || !icon.IsEffectivelyVisible) return;
        var ghost = new IconView { Data = was, Width = icon.Width, Height = icon.Height, Fill = icon.Fill, IsHitTestVisible = false, HorizontalAlignment = icon.HorizontalAlignment, VerticalAlignment = icon.VerticalAlignment };
        host.Children.Add(ghost);
        Transitions Both() => [Ui.Fade(Visual.OpacityProperty, Motion.Release), new TransformOperationsTransition { Property = Visual.RenderTransformProperty, Duration = Motion.Release, Easing = Motion.Out }];
        (icon.Transitions, icon.Opacity, icon.RenderTransform) = (null, 0, Small);
        (ghost.Opacity, ghost.RenderTransform) = (1, Full);
        Dispatcher.UIThread.Post(() =>
        {
            (icon.Transitions, ghost.Transitions) = (Both(), Both());
            (icon.Opacity, icon.RenderTransform) = (1, Full);
            (ghost.Opacity, ghost.RenderTransform) = (0, Small);
            DispatcherTimer.RunOnce(() => host.Children.Remove(ghost), Motion.Release);
        }, DispatcherPriority.Loaded);
    }

    /// <summary>While back or forward is held its symbol leans that way.</summary>
    public static Key Nudges(this Key k, double by)
    {
        var icon = ((Panel)k.Content!).Children.OfType<IconView>().First();
        var away = TransformOperations.Parse(FormattableString.Invariant($"translateX({by}px)"));
        k.PropertyChanged += (_, e) =>
        {
            if (e.Property != Button.IsPressedProperty || Motion.Reduced) return;
            icon.Transitions = k.IsPressed ? null : [new TransformOperationsTransition { Property = Visual.RenderTransformProperty, Duration = Motion.Release, Easing = Motion.Out }];
            icon.RenderTransform = k.IsPressed ? away : TransformOperations.Identity;
        };
        return k;
    }

    public static IconView IconOf(Key k) => ((Panel)k.Content!).Children.OfType<IconView>().First();
}

/// <summary>One hover surface for a row of round keys. It slides to the next one; pressing is still painted by each key and never waits.</summary>
public sealed class HoverSurface : Panel
{
    private readonly Border surface = new() { Background = Look.InkAt(0.06), Opacity = 0, IsHitTestVisible = false, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top };
    private static readonly Avalonia.Animation.Easings.Easing Glide = new Avalonia.Animation.Easings.SplineEasing(0.23, 1, 0.32, 1);
    private Key? over;
    private long leftAt = long.MinValue / 2;

    public HoverSurface(Control content, params Key[] keys)
    {
        Children.AddRange([surface, content]);
        foreach (var k in keys)
        {
            k.SharesHover = true;
            k.PointerEntered += (_, _) => Move(k);
            k.PointerExited += (_, _) => { if (over != k) return; over = null; leftAt = Environment.TickCount64; Hide(true); };
            k.PropertyChanged += (_, e) => { if (over == k && (e.Property == Button.IsPressedProperty || e.Property == IsEffectivelyEnabledProperty)) Paint(k); };
        }
    }

    private void Hide(bool fades)
    {
        surface.Transitions = fades ? [Ui.Fade(OpacityProperty, Motion.Hover)] : null;
        surface.Opacity = 0;
    }

    private void Paint(Key k)
    {
        if (!k.IsEffectivelyEnabled || k.IsPressed) { Hide(false); return; }
        surface.Transitions = null;
        surface.Opacity = 1;
    }

    private void Move(Key k)
    {
        if (k.TranslatePoint(default, this) is not { } at) return;
        var slides = !Motion.Reduced && (surface.Opacity > 0 || Environment.TickCount64 - leftAt < 120);
        over = k;
        var to = TransformOperations.Parse(FormattableString.Invariant($"translate({at.X}px, {at.Y}px)"));
        surface.Transitions = !slides ? null : [new TransformOperationsTransition { Property = RenderTransformProperty, Duration = Motion.Release, Easing = Glide },
            new DoubleTransition { Property = WidthProperty, Duration = Motion.Release, Easing = Glide }, new DoubleTransition { Property = HeightProperty, Duration = Motion.Release, Easing = Glide }];
        surface.RenderTransformOrigin = RelativePoint.TopLeft;
        (surface.Width, surface.Height, surface.CornerRadius, surface.RenderTransform) = (k.Bounds.Width, k.Bounds.Height, new(k.Bounds.Width / 2), to);
        if (!k.IsEffectivelyEnabled || k.IsPressed) { surface.Opacity = 0; return; }
        surface.Opacity = 1;
    }
}

/// <summary>
/// The colours of what is lifted out of a button: the tip and the signal panel. On the player page they carry the colour of the cover,
/// and secondary text stays readable on them.
/// </summary>
public readonly record struct Lifted(Color Fill, Color Ink, double Secondary, double DeepSecondary)
{
    private const double Level = 0.08;

    public static Lifted Standard => new(Look.Mix(Look.Color(Slot.Background), Look.Color(Slot.Ink), Level), Look.Color(Slot.Ink), Look.SecondaryAlpha, 0.85);

    public Color Deep(double depth) => Look.Mix(Fill, Ink, depth);

    public static Lifted Over(Color artwork)
    {
        double opacity = Look.IsDark ? 0.42 : 0.34;
        Color back = Look.Mix(Look.Color(Slot.BackdropTop), Look.Color(Slot.BackdropBottom), 0.75), ink = Look.Color(Slot.Ink), page = Look.Mix(back, artwork, opacity);
        Lifted? Try(double tint, double faintest)
        {
            var fill = Look.Mix(Look.Mix(back, artwork, tint), ink, Level);
            var deep = Look.Mix(fill, ink, BarMath.LiftDepth(0.1));
            double? Readable(Color on, double last) => new[] { Look.SecondaryAlpha, 0.8, 0.9, 1 }.Where(a => a <= last && Contrast(Look.Mix(on, ink, a), on) >= 4.5).Select(a => (double?)a).FirstOrDefault();
            if (Readable(fill, faintest) is not { } n || Readable(deep, 1) is not { } d) return null;
            // Both depths have to be seen against the page, and on the same side of it.
            return Contrast(fill, page) >= 1.06 && Contrast(deep, page) >= 1.06 && (Light(fill) > Light(page)) == (Light(deep) > Light(page)) ? new Lifted(fill, ink, n, d) : null;
        }
        foreach (var t in new[] { opacity, opacity - 0.03, opacity - 0.06 }) if (Try(t, 1) is { } a) return a;
        for (var t = opacity - 0.09; t > 0; t -= 0.03) if (Try(t, 0.9) is { } b) return b;
        return Standard;
    }

    private static double Light(Color c)
    {
        static double Linear(byte v) { var s = v / 255.0; return s <= 0.04045 ? s / 12.92 : Math.Pow((s + 0.055) / 1.055, 2.4); }
        return 0.2126 * Linear(c.R) + 0.7152 * Linear(c.G) + 0.0722 * Linear(c.B);
    }

    private static double Contrast(Color a, Color b) { double x = Light(a), y = Light(b); return (Math.Max(x, y) + 0.05) / (Math.Min(x, y) + 0.05); }

    /// <summary>The colour of the cover where the transport keys lie: its lower right.</summary>
    public static unsafe Color Tint(Bitmap source)
    {
        const int n = 12;
        var pixels = new uint[n * n];
        using var small = source.CreateScaledBitmap(new(n, n), BitmapInterpolationMode.HighQuality);
        var rgba = small.Format == Avalonia.Platform.PixelFormat.Rgba8888;
        fixed (uint* p = pixels) small.CopyPixels(new(0, 0, n, n), (nint)p, n * n * 4, n * 4);
        double r = 0, g = 0, b = 0, count = 0;
        for (var y = n / 3; y < n; y++)
            for (var x = n / 3; x < n; x++, count++)
            {
                var v = pixels[y * n + x];
                r += v >> (rgba ? 0 : 16) & 255; g += v >> 8 & 255; b += v >> (rgba ? 16 : 0) & 255;
            }
        return Color.FromRgb((byte)(r / count), (byte)(g / count), (byte)(b / count));
    }
}
