using Avalonia.Animation.Easings;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Media.TextFormatting;
using Avalonia.Threading;

namespace LosslessCompanion.UI;

/// <summary>What the hand did last: changes from the keyboard are simply there, and a new theme opens where the click was.</summary>
public static class Hand
{
    private static double key = -10, pointer = -10;
    public static Point At { get; private set; }
    public static bool IsKeyboard => key > pointer && App.Now - key < 0.6;
    public static bool Clicked => pointer > key && App.Now - pointer < 0.6;
    /// <summary>Whether something may travel or change its size.</summary>
    public static bool Moves => !Motion.Reduced && !IsKeyboard;

    public static void Watch(Window w)
    {
        w.AddHandler(InputElement.KeyDownEvent, (_, _) => key = App.Now, RoutingStrategies.Tunnel, true);
        void Point(PointerEventArgs e) { pointer = App.Now; At = e.GetPosition(w); }
        w.AddHandler(InputElement.PointerPressedEvent, (_, e) => Point(e), RoutingStrategies.Tunnel, true);
        w.AddHandler(InputElement.PointerReleasedEvent, (_, e) => Point(e), RoutingStrategies.Tunnel, true);
    }
}

/// <summary>Calls a step for every frame as long as it asks for more, so nothing ticks while all is at rest.</summary>
public sealed class Frames(Visual owner, Func<double, bool> step)
{
    private bool asked;
    private int count;
    private TimeSpan? last;
    public static int Running { get; private set; }
    /// <summary>Below 1 in the preview, to take pictures of a movement.</summary>
    public static double Speed { get; set; } = 1;

    public void Wake()
    {
        if (asked) return;
        if (TopLevel.GetTopLevel(owner) is not { } top) { for (var i = 0; i < 8 && step(1); i++) { } return; }
        (asked, last, count) = (true, null, 0);
        Running++;
        top.RequestAnimationFrame(Frame);
    }

    private void Frame(TimeSpan now)
    {
        // A page that takes long to build must not eat the movement that started with it. Later a slow machine shows fewer pictures, not a slower movement.
        var passed = last is { } l ? Math.Clamp((now - l).TotalSeconds, 0, ++count < 4 ? 1 / 30.0 : 0.15) : 1 / 60.0;
        last = now;
        if (step(passed * Speed) && TopLevel.GetTopLevel(owner) is { } top) { top.RequestAnimationFrame(Frame); return; }
        asked = false;
        Running--;
    }
}

/// <summary>The changes of content that the whole app shares.</summary>
public static class Change
{
    /// <summary>A few lines going: slow at first, so that what goes has faded before the place closes.</summary>
    public static readonly Easing Collapse = new SplineEasing(0.55, 0, 0.25, 1);

    /// <summary>What is on the way, so that a new movement of the same thing takes the place of the old one.</summary>
    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<Visual, Dictionary<AvaloniaProperty, object>> Going = [];

    /// <summary>One value from here to there, set frame by frame. It ends at "to" and nothing runs after that.</summary>
    public static void Animate(Visual v, AvaloniaProperty p, double from, double to, int ms, Easing? easing = null, int delay = 0)
    {
        var mine = new object();
        var now = Going.GetOrCreateValue(v);
        now[p] = mine;
        void Set(double value)
        {
            if (p == TranslateTransform.XProperty || p == TranslateTransform.YProperty) ((v.RenderTransform as TranslateTransform) ?? (TranslateTransform)(v.RenderTransform = new TranslateTransform())).SetValue(p, value);
            else if (p == RotateTransform.AngleProperty) ((v.RenderTransform as RotateTransform) ?? (RotateTransform)(v.RenderTransform = new RotateTransform())).Angle = value;
            else if (p == ScaleTransform.ScaleXProperty) v.RenderTransform = new ScaleTransform(value, value);
            else v.SetValue(p, value);
        }
        var time = -delay / 1000.0;
        Set(from);
        new Frames(v, passed =>
        {
            if (!now.TryGetValue(p, out var latest) || latest != mine) return false;
            time += passed;
            var at = Math.Clamp(time / (ms / 1000.0), 0, 1);
            Set(at >= 1 ? to : from + (to - from) * (easing ?? Motion.Out).Ease(at));
            return at < 1;
        }).Wake();
    }

    /// <summary>Other content in the same place: the old one goes at once, the new one comes from 60%. Never from nothing, which looks like a flash.</summary>
    public static void FadeIn(Visual v, double from = 0.6, int ms = 140, int delay = 0)
    {
        if (!Hand.IsKeyboard) Animate(v, Visual.OpacityProperty, from, 1, ms, delay: delay);
    }

    public static void Turn(Visual v, double degrees, int ms) { if (Hand.Moves) Animate(v, RotateTransform.AngleProperty, degrees, 0, ms); }
    public static void Slide(Visual v, double x, int ms) { if (Hand.Moves) Animate(v, TranslateTransform.XProperty, x, 0, ms); }

    /// <summary>One wording for another: the old one leaves first, so two texts are never read through each other.</summary>
    public static void Reword(TextBlock t, string text)
    {
        if (t.Text == text) return;
        if (t.Tag is string) { t.Tag = text; return; }
        if (string.IsNullOrEmpty(t.Text) || Hand.IsKeyboard || !t.IsEffectivelyVisible) { t.Text = text; return; }
        t.Tag = text;
        Animate(t, Visual.OpacityProperty, 1, 0, 80);
        DispatcherTimer.RunOnce(() => { if (t.Tag is string next) t.Text = next; t.Tag = null; Animate(t, Visual.OpacityProperty, 0, 1, 120); }, Motion.Ms(80));
    }

    /// <summary>For what comes by itself: an empty state. What typing causes is simply there.</summary>
    public static T FadesIn<T>(this T c) where T : Control
    {
        c.AttachedToVisualTree += (_, _) => FadeIn(c, 0);
        return c;
    }
}

/// <summary>A number on its own: only the digits that changed roll over.</summary>
public sealed class RollingText : Control
{
    private string text = "", old = "";
    private double progress = 1;
    private readonly Frames frames;
    private readonly IBrush brush = Look.Secondary;
    private const double Size = 11;

    public RollingText()
    {
        VerticalAlignment = VerticalAlignment.Center;
        ClipToBounds = true;
        frames = new(this, passed => { progress = Math.Min(1, progress + passed / 0.2); InvalidateVisual(); return progress < 1; });
    }

    public string Text
    {
        set
        {
            if (value == text) return;
            var rolls = text.Length > 0 && value.Length > 0 && Hand.Moves && IsEffectivelyVisible;
            (old, text, progress) = (text, value, rolls ? 0 : 1);
            InvalidateMeasure();
            InvalidateVisual();
            if (rolls) frames.Wake();
        }
    }

    private static TextLayout Glyph(char c, IBrush brush) => new(c.ToString(), new Typeface(Look.Font), Size, brush, fontFeatures: Look.Digits);
    private double TextWidth(string s) => s.Sum(c => Glyph(c, brush).WidthIncludingTrailingWhitespace);
    protected override Size MeasureOverride(Size available) => new(TextWidth(text), Glyph('0', brush).Height);

    public override void Render(DrawingContext c)
    {
        var p = Motion.Out.Ease(progress);
        var x = Bounds.Width;
        // From the right, where the units are.
        for (var i = 1; i <= Math.Max(text.Length, progress < 1 ? old.Length : 0); i++)
        {
            char now = i <= text.Length ? text[^i] : ' ', was = i <= old.Length ? old[^i] : ' ';
            using var layout = Glyph(now == ' ' ? was : now, brush);
            x -= layout.WidthIncludingTrailingWhitespace;
            if (progress >= 1 || now == was) { if (now != ' ') layout.Draw(c, new(x, 0)); continue; }
            var h = layout.Height * 0.7;
            using var leaving = Glyph(was, brush);
            using (c.PushOpacity(1 - p)) leaving.Draw(c, new(x, -h * p));
            using var coming = Glyph(now, brush);
            using (c.PushOpacity(p)) coming.Draw(c, new(x, h * (1 - p)));
        }
    }
}

/// <summary>Lines that went fade where they were while those below close up.</summary>
public sealed partial class LazyGrid<T>
{
    private Func<int, int>? cameFrom;

    public void Collapse(int newCount, Func<int, int> was)
    {
        var old = shown.ToDictionary();
        shown.Clear();
        count = newCount;
        for (var n = 0; n < newCount; n++)
        {
            var o = was(n);
            if (!old.Remove(o, out var c)) continue;
            shown[n] = c;
            bind(c, n);
            Close(c, o - n);
        }
        foreach (var ghost in old.Values)
        {
            ghost.IsHitTestVisible = false;
            Change.Animate(ghost, Visual.OpacityProperty, 1, 0, 120);
            DispatcherTimer.RunOnce(() => { ghost.Opacity = 1; ghost.IsHitTestVisible = true; ghost.IsVisible = false; spare.Push(ghost); }, Motion.Ms(240));
        }
        // Lines that come into view from below close up like the others.
        cameFrom = was;
        InvalidateMeasure();
        Dispatcher.UIThread.Post(() => cameFrom = null, DispatcherPriority.Background);
    }

    private void Close(T c, int lines) { if (lines > 0) Change.Animate(c, TranslateTransform.YProperty, lines * Pitch, 0, 240, Change.Collapse); }
}
