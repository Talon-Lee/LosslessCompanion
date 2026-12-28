using Avalonia.Animation;

namespace LosslessCompanion.UI;

/// <summary>A check box or round mark drawn here: the fill comes first and the tick is drawn in one stroke, 180 ms; taken away it draws back and fades.</summary>
public sealed class DrawnCheck : Control
{
    private static readonly StyledProperty<double> TintProperty = AvaloniaProperty.Register<DrawnCheck, double>("Tint");
    private static readonly StyledProperty<double> DrawnProperty = AvaloniaProperty.Register<DrawnCheck, double>("Drawn");
    static DrawnCheck() => AffectsRender<DrawnCheck>(TintProperty, DrawnProperty);
    private readonly bool isRound, outlined;

    public DrawnCheck(bool on, double side = 14, bool round = false, bool outline = true)
    {
        (Width, Height, isRound, outlined) = (side, side, round, outline);
        VerticalAlignment = VerticalAlignment.Center;
        Set(on, false);
    }

    public void Set(bool on, bool draws)
    {
        DoubleTransition To(AvaloniaProperty p, int ms) => new() { Property = p, Duration = Motion.Ms(ms), Easing = Motion.Out };
        Transitions = draws ? [To(TintProperty, 120), To(DrawnProperty, on ? 180 : 120)] : null;
        SetValue(TintProperty, on ? 1 : 0);
        SetValue(DrawnProperty, on ? 1 : 0);
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e) { base.OnAttachedToVisualTree(e); Look.Changed += InvalidateVisual; }
    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e) { base.OnDetachedFromVisualTree(e); Look.Changed -= InvalidateVisual; }

    public override void Render(DrawingContext c)
    {
        double side = Math.Min(Bounds.Width, Bounds.Height), tint = GetValue(TintProperty);
        var box = new RoundedRect(new Rect(0, 0, side, side), isRound ? side / 2 : side * 0.26);
        if (outlined) c.DrawRectangle(Look.InkAt(0.04), new Pen(Look.Secondary), box.Deflate(0.5, 0.5));
        if (tint <= 0) return;
        using var _ = c.PushOpacity(tint);
        c.DrawRectangle(Look.Accent, null, box);
        // With movement reduced the tick fades in with the fill and is not drawn.
        var drawn = Motion.Reduced ? 1 : GetValue(DrawnProperty);
        if (drawn <= 0) return;
        Point a = new(side * 0.27, side * 0.53), b = new(side * 0.44, side * 0.70), d = new(side * 0.75, side * 0.33);
        double first = Point.Distance(a, b), second = Point.Distance(b, d), length = drawn * (first + second);
        var pen = new Pen(Look.OnAccent, side * 0.12, lineCap: PenLineCap.Round, lineJoin: PenLineJoin.Round);
        var stroke = new StreamGeometry();
        using (var g = stroke.Open())
        {
            g.BeginFigure(a, false);
            g.LineTo(a + (b - a) * Math.Min(1, length / first));
            if (length > first) g.LineTo(b + (d - b) * ((length - first) / second));
            g.EndFigure(false);
        }
        c.DrawGeometry(null, pen, stroke);
    }
}
