using System.Runtime.CompilerServices;
using Avalonia.Automation;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Threading;
using Avalonia.VisualTree;
using LosslessCompanion.Interface;

namespace LosslessCompanion.UI;

/// <summary>What one button says. Kept beside the control, so nothing else has to know about tips.</summary>
public sealed class TipInfo
{
    public string Title = "";
    public string? Shortcut;
    /// <summary>From the centre of the button to the near end of the tip. Buttons in one row use the same, so a gliding tip does not hop.</summary>
    public double Distance = BarTips.BarDistance;
    public double? Radius;
    /// <summary>Paints the surface under a control that has none of its own.</summary>
    public Action<IBrush?, double>? Lift;
}

public static class BarTips
{
    public const double BarDistance = 30, PageDistance = 39;
    private static readonly ConditionalWeakTable<Control, TipInfo> All = [];

    public static TipInfo? Of(Control c) => All.TryGetValue(c, out var t) ? t : null;

    /// <summary>The tip grows out of the button, instead of a system tooltip. Call again to change what it says.</summary>
    public static T BarTip<T>(this T c, string title, string? shortcut = null, double distance = BarDistance, double? radius = null) where T : Control
    {
        var t = All.GetValue(c, _ => new());
        var changed = t.Title != title || t.Shortcut != shortcut;
        (t.Title, t.Shortcut, t.Distance, t.Radius) = (title, shortcut, distance, radius);
        if (c is Key k) t.Lift = k.Lift;
        ToolTip.SetTip(c, null);
        AutomationProperties.SetHelpText(c, shortcut == null ? title : L.T("{0}（{1}）", title, shortcut));
        if (changed) App.Window?.Tips?.Changed(c);
        return c;
    }
}

/// <summary>
/// The one tip of the window, drawn over everything and never in the way of a click. It comes out of the button's own surface as a drop,
/// the neck thins and breaks, and the drop widens into the tip; from button to button the same tip glides.
/// </summary>
public sealed class TipLayer : Control
{
    private const double Appear = 0.32, Disappear = 0.16, Glide = 0.28;

    private sealed record Label(FormattedText Title, FormattedText? Shortcut, double Position);

    private readonly TipLogic logic = new();
    private readonly DispatcherTimer timer = new();
    private readonly Frames ticker;
    private readonly Track progress = new(), detach = new(), offset = new(0, 0.1), opacity = new(1), depth = new(), lift = new(), x = new(0, 0.1), y = new(0, 0.1), w = new(0, 0.1), h = new(0, 0.1);
    private readonly List<Label> labels = [];
    private Control? lifted;
    private Box source, next;
    private double radius, nextRadius;
    private bool isAbove, hasScene, isHiding, isBlocked, isDetaching;
    private Lifted style;

    public TipLayer()
    {
        IsHitTestVisible = false;
        ticker = new(this, Step);
        timer.Tick += (_, _) => { timer.Stop(); Change(() => logic.Tick(Math.Max(Now, logic.Deadline ?? 0))); };
    }

    private static double Now => Environment.TickCount64 / 1000.0;

    /// <summary>While the signal panel is open there is no tip.</summary>
    public bool IsBlocked { set { if (isBlocked == value) return; isBlocked = value; if (value) Dismiss(); } }

    public void Watch(Window window)
    {
        // Disabled buttons get no events of their own, and they have tips too, so the window looks for what is under the pointer.
        window.AddHandler(PointerMovedEvent, (_, e) => Pointer(window, e), RoutingStrategies.Tunnel, true);
        window.PointerExited += (_, _) => Over(null);
        window.AddHandler(PointerPressedEvent, (_, _) => Dismiss(), RoutingStrategies.Tunnel, true);
        window.AddHandler(PointerWheelChangedEvent, (_, _) => Dismiss(), RoutingStrategies.Tunnel, true);
        window.Deactivated += (_, _) => Dismiss();
        window.SizeChanged += (_, _) => Dismiss();
    }

    private void Pointer(Window window, PointerEventArgs e)
    {
        var p = e.GetCurrentPoint(window);
        if (p.Properties.IsLeftButtonPressed || p.Properties.IsRightButtonPressed) return;
        var hit = window.InputHitTest(p.Position, false) as Visual;
        while (hit != null && !(hit is Control c && BarTips.Of(c) != null)) hit = hit.GetVisualParent();
        Over(hit as Control);
    }

    private void Over(Control? c)
    {
        if (ReferenceEquals(c, logic.Hovered) || isBlocked) return;
        Change(() =>
        {
            if (logic.Hovered is { } old) logic.Leave(old, Now);
            if (c != null) logic.Enter(c, Now);
        });
    }

    private void Change(Action change)
    {
        var before = logic.Shown;
        change();
        timer.Stop();
        if (logic.Deadline is { } d) { timer.Interval = TimeSpan.FromSeconds(Math.Max(0.001, d - Now)); timer.Start(); }
        if (ReferenceEquals(before, logic.Shown)) return;
        if (logic.Shown is Control c && c.IsEffectivelyVisible) Show(c);
        else Hide(false);
    }

    public void Dismiss()
    {
        if (logic.Hovered == null && logic.Shown == null) return;
        var was = logic.Shown != null;
        logic.Dismiss();
        timer.Stop();
        if (was) Hide(true);
    }

    /// <summary>A button now says something else, or has gone.</summary>
    public void Changed(Control c)
    {
        if (ReferenceEquals(logic.Shown, c) && hasScene && !isHiding) Show(c);
    }

    private Box? BoxOf(Control c) => c.TranslatePoint(default, this) is { } p ? new(p.X, p.Y, c.Bounds.Width, c.Bounds.Height) : null;

    private static FormattedText Text(string s, IBrush brush) => new(s, System.Globalization.CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, new(Look.Font), 12, brush) { MaxTextWidth = 300 };

    private void Show(Control c)
    {
        if (BarTips.Of(c) is not { } info || BoxOf(c) is not { } at) return;
        var resting = c is Key k ? k.Resting : 0;
        var deep = BarMath.LiftDepth(resting);
        var tone = App.Window.LiftedFor(c);
        var title = Text(info.Title, new SolidColorBrush(tone.Ink));
        var keys = info.Shortcut == null ? null : Text(info.Shortcut, new SolidColorBrush(tone.Ink, deep > 0 ? tone.DeepSecondary : tone.Secondary));
        var (bubble, above) = BarMath.PlaceTip(title.WidthIncludingTrailingWhitespace + (keys == null ? 0 : 8 + keys.WidthIncludingTrailingWhitespace), title.Height, at, info.Distance, Bounds.Width, Bounds.Height);
        var r = info.Radius ?? Math.Min(at.Width, at.Height) / 2;
        if (above) bubble = bubble with { Y = 2 * at.MidY - bubble.Bottom };

        if (!ReferenceEquals(lifted, c)) { Paint(lifted, 0); lifted = c; lift.Set(0); }
        lift.To(1, Curve.EaseOut, 0.12);
        var reuses = hasScene && above == isAbove && opacity.Value >= 1 && progress.Value > 0;
        style = tone;
        isAbove = above;
        isHiding = false;
        hasScene = true;
        if (!reuses)
        {
            labels.Clear();
            labels.Add(new(title, keys, 0));
            (source, next, radius, nextRadius, isDetaching) = (at, at, r, r, false);
            offset.Set(0); detach.Set(0); depth.Set(deep);
            x.Set(bubble.X); y.Set(bubble.Y); w.Set(bubble.Width); h.Set(bubble.Height);
            progress.Set(0); opacity.Set(1);
            // With reduced motion the finished tip only fades in.
            if (Motion.Reduced) { progress.Set(1); opacity.Set(0); opacity.To(1, Curve.EaseOut, 0.12); }
            else progress.To(1, Curve.Linear, Appear);
        }
        else
        {
            var last = labels[^1].Position;
            var moved = Math.Abs(bubble.MidX - (x.Target + w.Target / 2)) > 1;
            var travel = moved ? (w.Value + bubble.Width) / 2 + 10 : 0;
            // Only the text that is leaving and the new one are kept.
            while (labels.Count > 1) labels.RemoveAt(0);
            if (!moved) labels.Clear();
            var position = moved ? last + (bubble.MidX >= x.Value + w.Value / 2 ? travel : -travel) : offset.Target;
            labels.Add(new(title, keys, position));
            (next, nextRadius) = (at, r);
            if (Motion.Reduced)
            {
                (source, radius) = (at, r);
                offset.Set(position); depth.Set(deep); progress.Set(1);
                x.Set(bubble.X); y.Set(bubble.Y); w.Set(bubble.Width); h.Set(bubble.Height);
            }
            else
            {
                offset.To(position, Curve.Spring, Glide); depth.To(deep, Curve.Spring, Glide); progress.To(1, Curve.Spring, Glide);
                x.To(bubble.X, Curve.Spring, Glide); y.To(bubble.Y, Curve.Spring, Glide); w.To(bubble.Width, Curve.Spring, Glide); h.To(bubble.Height, Curve.Spring, Glide);
                // A neck that still holds on to the last button breaks first; the drop then belongs to the new one.
                isDetaching = moved && progress.Value < GooeyShape.SettlePoint;
                if (isDetaching) { detach.Set(0); detach.To(2, Curve.EaseOut, 0.14); }
                else (source, radius, _) = (at, r, detach.Value);
            }
        }
        ticker.Wake();
        InvalidateVisual();
    }

    private void Hide(bool fades)
    {
        if (!hasScene) return;
        isHiding = true;
        if (fades || Motion.Reduced || isDetaching)
        {
            opacity.To(0, Curve.EaseOut, fades ? 0.08 : 0.12);
            lift.To(0, Curve.EaseOut, 0.12);
        }
        else
        {
            // The surface of the button stays while the drop is still outside, and fades as soon as it is in.
            var hidden = Shape().HiddenProgress();
            var grown = progress.Value;
            progress.To(0, Curve.EaseOut, Disappear);
            var delay = grown > hidden ? BarMath.EaseOutInverse(1 - hidden / grown) * Disappear : 0;
            lift.To(0, Curve.EaseOut, 0.14, delay);
        }
        ticker.Wake();
    }

    private void Paint(Control? c, double amount)
    {
        if (c == null || BarTips.Of(c)?.Lift is not { } paint) return;
        paint(amount <= 0 ? null : new SolidColorBrush(style.Deep(BarMath.LiftDepth(c is Key k ? k.Resting : 0))), amount);
    }

    private bool Step(double dt)
    {
        var moving = false;
        foreach (var t in new[] { progress, detach, offset, opacity, depth, lift, x, y, w, h }) moving |= t.Step(dt);
        if (isDetaching && !detach.IsMoving) { (source, radius, isDetaching) = (next, nextRadius, false); detach.Set(0); }
        Paint(lifted, lifted is Key { IsPressed: true } ? 0 : lift.Value);
        if (isHiding && (opacity.Value <= 0 || (!progress.IsMoving && progress.Value <= 0))) (hasScene, isHiding) = (false, false);
        InvalidateVisual();
        return moving;
    }

    private GooeyShape Shape() => new(source, radius, new(x.Value, y.Value, w.Value, h.Value), 8, progress.Value, detach.Value);

    public override void Render(DrawingContext c)
    {
        if (!hasScene || opacity.Value <= 0) return;
        var g = Shape();
        var blob = g.Blob;
        var fill = new SolidColorBrush(style.Deep(depth.Value));
        using var _ = c.PushOpacity(opacity.Value);
        using (isAbove ? c.PushTransform(Matrix.CreateScale(1, -1) * Matrix.CreateTranslation(0, source.MidY * 2)) : default(IDisposable?))
        {
            var rect = new Rect(blob.Box.X, blob.Box.Y, blob.Box.Width, blob.Box.Height);
            var shadow = g.Shadow;
            if (shadow > 0)
            {
                var dark = Look.IsDark ? 0.36 : 0.18;
                c.DrawRectangle(fill, null, new RoundedRect(rect, blob.Radius), new BoxShadows(new BoxShadow { OffsetY = isAbove ? -4 : 4, Blur = 14, Color = Look.WithAlpha(Colors.Black, dark * shadow) }));
            }
            if (g.Geometry() is { } shape) c.DrawGeometry(fill, null, shape);
        }
        var text = g.TextOpacity;
        if (text <= 0) return;
        var box = new Rect(blob.Box.X, isAbove ? source.MidY * 2 - blob.Box.Bottom : blob.Box.Y, blob.Box.Width, blob.Box.Height);
        using var __ = c.PushClip(box);
        using var ___ = c.PushOpacity(text);
        // The words fade at both ends as they slide past, instead of being cut off.
        var edge = Math.Min(0.5, 10 / Math.Max(1, box.Width));
        using var ____ = c.PushOpacityMask(new LinearGradientBrush { StartPoint = new(0, 0, RelativeUnit.Relative), EndPoint = new(1, 0, RelativeUnit.Relative),
            GradientStops = { new(Colors.Transparent, 0), new(Colors.Black, edge), new(Colors.Black, 1 - edge), new(Colors.Transparent, 1) } }, box);
        foreach (var l in labels)
        {
            var width = l.Title.WidthIncludingTrailingWhitespace + (l.Shortcut == null ? 0 : 8 + l.Shortcut.WidthIncludingTrailingWhitespace);
            var at = new Point(box.Center.X - width / 2 + l.Position - offset.Value, box.Center.Y - l.Title.Height / 2);
            c.DrawText(l.Title, at);
            if (l.Shortcut != null) c.DrawText(l.Shortcut, at + new Point(l.Title.WidthIncludingTrailingWhitespace + 8, 0));
        }
    }
}
