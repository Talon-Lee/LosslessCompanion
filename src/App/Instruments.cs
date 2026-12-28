using Avalonia.Input;

namespace LosslessCompanion.UI;

/// <summary>A needle with the weight of a real one: a spring of the second order that rises in 300 ms and swings over by about one percent.</summary>
public struct Needle
{
    public double Position, Velocity;
    private const double Omega = 14.3, Damping = 2 * 0.81 * Omega, MaximumStep = 0.002;

    public void Step(double target, double seconds)
    {
        for (var left = Math.Clamp(seconds, 0, 0.1); left > 0; left -= MaximumStep)
        {
            var dt = Math.Min(MaximumStep, left);
            Velocity += (Omega * Omega * (target - Position) - Damping * Velocity) * dt;
            Position += Velocity * dt;
        }
    }
    public void Scale(double ratio) { Position *= ratio; Velocity *= ratio; }
    public readonly bool IsAtRest => Math.Abs(Position) < 1e-4 && Math.Abs(Velocity) < 1e-3;
}

/// <summary>Two VU meters. The faces are drawn once; only the needles move.</summary>
public sealed class StereoMeter : Panel
{
    public const double FaceWidth = 124, FaceHeight = 68, Gap = 6;
    private const double Sweep = 40 * Math.PI / 180;
    private static readonly Color Red = Color.FromRgb(219, 77, 66);
    private readonly double k;
    private readonly Face left, right;
    private readonly Hand leftHand, rightHand;
    private Needle l, r;
    private string? song;
    private double last = -1, zero = -16;
    private bool scheduled;
    /// <summary>The preview sets the needles by hand.</summary>
    public static (double, double)? Fixed { get; set; }

    public StereoMeter(double scale)
    {
        k = scale;
        Width = (FaceWidth * 2 + Gap) * k;
        Height = FaceHeight * k;
        IsHitTestVisible = false;
        (left, right) = (new Face(k, "L"), new Face(k, "R"));
        (leftHand, rightHand) = (new Hand(k), new Hand(k));
        Children.AddRange([left, right, leftHand, rightHand]);
        Avalonia.Automation.AutomationProperties.SetAccessibilityView(this, Avalonia.Automation.AccessibilityView.Raw);
    }

    protected override Size MeasureOverride(Size available) { foreach (var c in Children) c.Measure(new(FaceWidth * k, FaceHeight * k)); return new(Width, Height); }
    protected override Size ArrangeOverride(Size final)
    {
        for (var i = 0; i < 4; i++) Children[i].Arrange(new(i % 2 * (FaceWidth + Gap) * k, 0, FaceWidth * k, FaceHeight * k));
        return final;
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e) { base.OnAttachedToVisualTree(e); last = -1; Wake(); }

    public string? Reference { set { left.Reference = right.Reference = value; } }

    /// <summary>Runs from the first sound until the needles lie still again, and costs nothing in between.</summary>
    public void Wake()
    {
        if (scheduled || TopLevel.GetTopLevel(this) is not { } top) return;
        scheduled = true;
        top.RequestAnimationFrame(Frame);
    }

    private void Frame(TimeSpan at)
    {
        scheduled = false;
        if (!IsEffectivelyVisible || TopLevel.GetTopLevel(this) == null) { last = -1; return; }
        var levels = App.Model.Levels();
        if (levels is { } v)
        {
            // Another song has another 0 VU: the needles stay where they are on the face and go on from there.
            var now = App.Model.Player.Current is { } i ? i.Local?.Path ?? i.Stream?.TrackId.ToString() : null;
            if (song != null && now != song) { var ratio = Math.Pow(10, (v.Zero - zero) / 20); l.Scale(ratio); r.Scale(ratio); }
            (song, zero) = (now, v.Zero);
        }
        var (tl, tr) = Fixed is { } f ? f : levels is { } x ? (x.Left, x.Right) : (0, 0);
        var dt = last < 0 ? 0 : at.TotalSeconds - last;
        last = at.TotalSeconds;
        if (Fixed is { } still) { l.Position = still.Item1; r.Position = still.Item2; }
        l.Step(tl, dt);
        r.Step(tr, dt);
        leftHand.Fraction = Fraction(l.Position, zero);
        rightHand.Fraction = Fraction(r.Position, zero);
        if (Fixed != null) return;
        if (App.Model.Player.Status == PlaybackStatus.Playing || tl > 0 || tr > 0 || !l.IsAtRest || !r.IsAtRest) Wake();
        else last = -1;
    }

    /// <summary>The needle follows the voltage, so the scale is wide at the top and crowded at the bottom.</summary>
    public static double FractionOf(double vu) => Math.Pow(10, (vu - 3) / 20);
    private static double Fraction(double linear, double zeroDb) => linear <= 0 ? 0 : Math.Min(1.03, FractionOf(20 * Math.Log10(linear) - zeroDb));

    private static Point At(double k, double fraction, double radius)
    {
        var a = (fraction * 2 - 1) * Sweep;
        return new(FaceWidth * k / 2 + Math.Sin(a) * radius, (FaceHeight + 24) * k - Math.Cos(a) * radius);
    }

    private sealed class Hand(double k) : Control
    {
        private double fraction = -1;
        public double Fraction { set
            {
                // Less than a twentieth of a pixel at the tip is not drawn, so quiet passages cost nothing.
                var pixels = Math.Abs(value - fraction) * 2 * Sweep * (FaceHeight + 14) * k * (TopLevel.GetTopLevel(this)?.RenderScaling ?? 2);
                if (fraction >= 0 && pixels < 0.05) return;
                fraction = value;
                InvalidateVisual();
            } }

        public override void Render(DrawingContext c)
        {
            var f = Math.Max(0, fraction);
            Point a = At(k, f, 22 * k), b = At(k, f, (FaceHeight + 14) * k), drop = new(0, 1.1 * k);
            using var _ = c.PushClip(new RoundedRect(new Rect(Bounds.Size), 5 * k));
            c.DrawLine(new Pen(new SolidColorBrush(Colors.Black, 0.18), 1.6 * k, lineCap: PenLineCap.Round), a + drop, b + drop);
            c.DrawLine(new Pen(Look.InkAt(0.9), 1.6 * k, lineCap: PenLineCap.Round), a, b);
        }
    }

    private sealed class Face(double k, string channel) : Control
    {
        private string? reference;
        public string? Reference { set { if (reference == value) return; reference = value; InvalidateVisual(); } }

        private static readonly double[] Major = [-20, -10, -5, 0, 3], Medium = [-7, -3], Minor = [-15, -2, -1, 1, 2];

        private StreamGeometry Arc(double from, double to, double radius)
        {
            var g = new StreamGeometry();
            using var o = g.Open();
            o.BeginFigure(At(k, FractionOf(from), radius), false);
            o.ArcTo(At(k, FractionOf(to), radius), new(radius, radius), 0, false, SweepDirection.Clockwise);
            return g;
        }

        private void Label(DrawingContext c, string text, double size, FontWeight weight, IBrush brush, Point at, double anchor = 0.5)
        {
            var t = new FormattedText(text, System.Globalization.CultureInfo.InvariantCulture, FlowDirection.LeftToRight, new(Look.Font, weight: weight), size * k, brush);
            c.DrawText(t, new(at.X - t.Width * anchor, at.Y - t.Height / 2));
        }

        public override void Render(DrawingContext c)
        {
            var size = Bounds.Size;
            var radius = (FaceHeight + 13) * k;
            var face = new RoundedRect(new Rect(size), 5 * k);
            var red = new SolidColorBrush(Red);
            using var _ = c.PushClip(face);
            c.DrawRectangle(Look.InkAt(0.05), null, face);

            var wedge = new StreamGeometry();
            using (var o = wedge.Open())
            {
                o.BeginFigure(At(k, FractionOf(0), radius - 16 * k), true);
                o.LineTo(At(k, FractionOf(0), radius + k));
                o.ArcTo(At(k, 1, radius + k), new(radius + k, radius + k), 0, false, SweepDirection.Clockwise);
                o.LineTo(At(k, 1, radius - 16 * k));
                o.EndFigure(true);
            }
            c.DrawGeometry(new SolidColorBrush(Red, 0.14), null, wedge);
            c.DrawGeometry(null, new Pen(Look.InkAt(0.5), k), Arc(-20, 0, radius));
            c.DrawGeometry(null, new Pen(new SolidColorBrush(Red, 0.9), 2.4 * k), Arc(0, 3, radius));

            void Ticks(double[] at, double length, double alpha, double width)
            {
                foreach (var v in at) c.DrawLine(new Pen(v > 0 ? new SolidColorBrush(Red, 0.9) : Look.InkAt(alpha), width * k), At(k, FractionOf(v), radius), At(k, FractionOf(v), radius - length * k));
            }
            Ticks(Major, 7, 0.65, 1.1);
            Ticks(Medium, 5.5, 0.5, 0.7);
            Ticks(Minor, 4, 0.35, 0.7);
            foreach (var v in Major) Label(c, v > 0 ? "+" + v : v.ToString(), 8, FontWeight.Medium, v > 0 ? red : Look.InkAt(0.62), At(k, FractionOf(v), radius - 15 * k));
            Label(c, "VU", 9, FontWeight.Bold, Look.InkAt(0.5), new(size.Width / 2, size.Height - 9 * k));
            Label(c, channel, 8.5, FontWeight.SemiBold, Look.Secondary, new(9 * k, size.Height - 9 * k));
            if (reference != null) Label(c, reference, 6.5, FontWeight.Medium, Look.InkAt(0.42), new(size.Width - 6 * k, 7.5 * k), 1);
            c.DrawRectangle(null, new Pen(Look.Edge, 0.6), new RoundedRect(new Rect(size).Deflate(0.3), 5 * k));
        }
    }
}

/// <summary>The position in the song: its loudness as bars, or a line while that is not known or not wanted.</summary>
public sealed class Scrubber : Control
{
    private const double Pitch = 3, BarWidth = 2;
    private readonly double height;
    private float[] bars = [];
    private object? barsOf;
    private double? drag;
    private double dragFrom, dragX, last = -1, drawnAt = -1;
    private int bar = -1, drawnBar = -1;
    private bool scheduled;
    /// <summary>The time under the finger while dragging, or null.</summary>
    public event Action<double?>? Previewed;

    public Scrubber(double waveHeight)
    {
        height = waveHeight;
        Height = waveHeight + 10;
        Focusable = true;
        this.Named(L.T("播放位置"));
    }

    private static Player P => App.Model.Player;
    private static bool ShowsWave => !App.Model.Settings.NoWaveform && P.Current is { Route: PlaybackRoute.Local };

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e) { base.OnAttachedToVisualTree(e); Look.Changed += InvalidateVisual; Update(); }
    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e) { base.OnDetachedFromVisualTree(e); Look.Changed -= InvalidateVisual; }

    public void Update() { InvalidateVisual(); Wake(); }

    private void Wake()
    {
        if (scheduled || P.Status != PlaybackStatus.Playing || TopLevel.GetTopLevel(this) is not { } top) return;
        scheduled = true;
        top.RequestAnimationFrame(t =>
        {
            scheduled = false;
            if (!IsEffectivelyVisible) return;
            // Only when something would look different: a bar turns dark every second or two, a line or the position mark moves by half a pixel.
            var x = P.Duration > 0 ? P.Elapsed / P.Duration * Bounds.Width : 0;
            var whole = bar > 0 && !IsPointerOver && drag == null;
            var changed = whole ? Played(x / Bounds.Width, bar) != drawnBar : Math.Abs(x - drawnAt) >= 0.5;
            if (changed && t.TotalSeconds - last >= 1 / 30.0) { last = t.TotalSeconds; InvalidateVisual(); }
            Wake();
        });
    }

    public override void Render(DrawingContext c)
    {
        double w = Bounds.Width, h = Bounds.Height;
        c.FillRectangle(Brushes.Transparent, new(Bounds.Size));
        if (w <= 0) return;
        var fraction = drag ?? (P.Duration > 0 ? Math.Clamp(P.Elapsed / P.Duration, 0, 1) : 0);
        drawnAt = fraction * w;
        bar = -1;
        var active = IsPointerOver || drag != null;
        var profile = ShowsWave ? App.Model.Loudness.Profile(P.Current!.Local?.Path) : null;
        if (profile == null)
        {
            var t = active ? 5 : 3;
            c.DrawRectangle(Look.InkAt(0.14), null, new RoundedRect(new Rect(0, (h - t) / 2, w, t), t / 2.0));
            if (fraction > 0) c.DrawRectangle(Look.InkAt(0.75), null, new RoundedRect(new Rect(0, (h - t) / 2, w * fraction, t), t / 2.0));
            return;
        }
        var count = Math.Max(1, (int)(w / Pitch));
        if (!ReferenceEquals(barsOf, profile) || bars.Length != count) (bars, barsOf) = (profile.Bars(count), profile);
        var scale = TopLevel.GetTopLevel(this)?.RenderScaling ?? 1;
        double Snap(double v) => Math.Round(v * scale) / scale;
        var grow = active ? 1 : 0.82;
        (bar, drawnBar) = (count, Played(fraction, count));
        for (var i = 0; i < count; i++)
        {
            var bar = Snap(Math.Max(2, bars[i] * height * grow));
            var x = (i + 0.5) * w / count;
            c.DrawRectangle(x / w <= fraction ? Look.InkAt(0.75) : Look.InkAt(0.2), null, new RoundedRect(new Rect(Snap(x - BarWidth / 2), Snap((h - bar) / 2), BarWidth, bar), BarWidth / 2));
        }
        if (active) c.FillRectangle(Look.InkAt(0.9), new(Snap(w * fraction - 0.5), (h - height) / 2, 1, height));
    }

    /// <summary>A bar counts as played when its middle lies left of the position.</summary>
    private static int Played(double fraction, int count) => Math.Clamp((int)Math.Floor(fraction * count + 0.5), 0, count);

    protected override void OnPointerEntered(PointerEventArgs e) { base.OnPointerEntered(e); InvalidateVisual(); }
    protected override void OnPointerExited(PointerEventArgs e) { base.OnPointerExited(e); InvalidateVisual(); }

    protected override void OnPointerPressed(PointerPressedEventArgs e)
    {
        base.OnPointerPressed(e);
        if (P.Duration <= 0 || !e.GetCurrentPoint(this).Properties.IsLeftButtonPressed) return;
        e.Pointer.Capture(this);
        e.Handled = true;
        dragX = e.GetPosition(this).X;
        Drag(dragFrom = Math.Clamp(dragX / Bounds.Width, 0, 1));
    }

    private void Drag(double f) { drag = Math.Clamp(f, 0, 1); Previewed?.Invoke(drag * P.Duration); InvalidateVisual(); }

    protected override void OnPointerMoved(PointerEventArgs e)
    {
        base.OnPointerMoved(e);
        if (drag == null) return;
        var x = e.GetPosition(this).X;
        var next = e.KeyModifiers.HasFlag(KeyModifiers.Shift) ? drag.Value + (x - dragX) / Bounds.Width * 0.1 : x / Bounds.Width;
        dragX = x;
        Drag(next);
    }

    protected override void OnPointerReleased(PointerReleasedEventArgs e)
    {
        base.OnPointerReleased(e);
        if (drag is { } f) P.Seek(f * P.Duration);
        End();
        e.Pointer.Capture(null);
    }

    protected override void OnPointerCaptureLost(PointerCaptureLostEventArgs e) { base.OnPointerCaptureLost(e); End(); }
    private void End() { if (drag == null) return; drag = null; Previewed?.Invoke(null); InvalidateVisual(); }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (e.Key is not (Avalonia.Input.Key.Left or Avalonia.Input.Key.Right) || e.KeyModifiers != KeyModifiers.None) return;
        P.Seek(P.Elapsed + (e.Key == Avalonia.Input.Key.Right ? 10 : -10));
        e.Handled = true;
    }
}

/// <summary>Elapsed on the left, what is left on the right, and the scrubber between or above them.</summary>
public sealed class Progress : Panel
{
    private readonly TextBlock elapsed = Ui.Digits("0:00"), remaining = Ui.Digits("-0:00");
    private readonly Scrubber scrubber;
    private double? preview;

    public Progress(double waveHeight, bool isTall)
    {
        scrubber = new(waveHeight);
        scrubber.Previewed += v => { preview = v; Tick(); };
        remaining.HorizontalAlignment = HorizontalAlignment.Right;
        if (isTall) Children.Add(Ui.Rows("Auto,4,Auto", scrubber, null, Ui.Layers(elapsed.At(HorizontalAlignment.Left), remaining)));
        else
        {
            elapsed.MinWidth = remaining.MinWidth = 32;
            elapsed.TextAlignment = TextAlignment.Right;
            remaining.TextAlignment = TextAlignment.Left;
            Children.Add(Ui.Columns("Auto,9,*,9,Auto", elapsed, null, scrubber, null, remaining));
        }
    }

    public void Tick()
    {
        var p = App.Model.Player;
        var at = preview ?? p.Elapsed;
        elapsed.Text = Format.Time(at);
        remaining.Text = p.Duration > 0 ? "-" + Format.Time(Math.Max(0, p.Duration - at)) : "";
    }

    public void Update() { Tick(); scrubber.Update(); }
}
