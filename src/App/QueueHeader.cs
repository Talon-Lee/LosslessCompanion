using Avalonia.Animation;
using Avalonia.Threading;
using Avalonia.VisualTree;

namespace LosslessCompanion.UI;

/// <summary>
/// "Clear" turns into "cleared n, Undo" in place: one surface grows to the left, and Undo is where the pointer already is.
/// </summary>
public sealed class ClearUndo : Panel
{
    private sealed class Surface : Control
    {
        public double Width_, Strength;
        public override void Render(DrawingContext c)
        {
            if (Strength <= 0) return;
            const double h = 28;
            using var _ = c.PushOpacity(Strength);
            c.DrawRectangle(Look.InkAt(0.07), null, new RoundedRect(new Rect(Bounds.Width - Width_, (Bounds.Height - h) / 2, Width_, h), h / 2));
        }
    }

    private readonly Surface surface = new();
    private readonly Key clear, undo;
    private readonly TextBlock count = Ui.Digits("", 12);
    private readonly StackPanel cleared;
    private readonly TranslateTransform countAt = new();
    private readonly Glide progress = new();
    private readonly Frames frames;
    private double clock, swapped = -10;
    private bool isOpen;

    public ClearUndo(Action onClear, Action onUndo)
    {
        // Both sit in one place; a second click right after a swap would hit the other one.
        void Guarded(Action a) { if (App.Now - swapped >= 0.35) a(); }
        clear = Keys.Quiet(L.T("清除待播"), null, () => Guarded(onClear), hangs: false);
        clear.HorizontalAlignment = HorizontalAlignment.Right;
        var text = Ui.Text(L.T("復原"), 12, FontWeight.SemiBold).At(HorizontalAlignment.Center);
        undo = new Key(text.Margin(10, 0), 11, 0.07) { Height = 22, MinWidth = 58, Margin = new(0, 0, 3, 0), VerticalAlignment = VerticalAlignment.Center };
        undo.Named(L.T("復原")).Click += (_, _) => Guarded(onUndo);
        count.RenderTransform = countAt;
        cleared = Ui.Row(10, count, undo);
        cleared.Margin = new(12, 0, 0, 0);
        cleared.HorizontalAlignment = HorizontalAlignment.Right;
        VerticalAlignment = VerticalAlignment.Center;
        Height = 28;
        Children.Add(surface);
        Children.Add(cleared);
        Children.Add(clear);
        frames = new(this, passed => { clock += passed; var rests = progress.IsSettled(clock, 0.005); Paint(rests ? progress.Target : progress.Value(clock)); return !rests; });
        LayoutUpdated += (_, _) => Paint(progress.Value(clock));
        Paint(0);
    }

    public void Show(int upcoming, int gone)
    {
        var open = gone > 0;
        if (open) count.Text = L.T("已清除 {0} 首", gone);
        ToolTip.SetTip(clear, L.T("清除接下來的 {0} 首，正在播放的歌不受影響", upcoming));
        var there = open || upcoming > 0;
        Transitions ??= [Ui.Fade(OpacityProperty, Motion.Hover)];
        Opacity = there ? 1 : 0;
        IsHitTestVisible = there;
        clear.IsEnabled = undo.IsEnabled = there;
        if (open == isOpen) return;
        isOpen = open;
        swapped = App.Now;
        progress.HeadTo(open ? 1 : 0, Hand.IsKeyboard ? 0 : open ? 0.28 : 0.22, clock);
        frames.Wake();
    }

    private static double Ramp(double v, double from, double to) => Math.Clamp((v - from) / (to - from), 0, 1);

    private void Paint(double p)
    {
        p = Math.Clamp(p, 0, 1);
        // With movement reduced the size is simply there and only the words fade.
        var size = Motion.Reduced ? isOpen ? 1 : 0 : p;
        double closed = clear.Bounds.Width, opened = cleared.Bounds.Width + 12, width = closed + (opened - closed) * size;
        clear.Opacity = 1 - Ramp(p, 0, 0.35);
        clear.IsVisible = clear.Opacity > 0;
        clear.IsHitTestVisible = !isOpen;
        cleared.IsHitTestVisible = isOpen;
        cleared.Opacity = p > 0 ? 1 : 0;
        undo.Opacity = Ramp(p, 0.4, 0.8);
        undo.Focusable = isOpen;
        count.Opacity = Ramp(p, 0.82, 0.98);
        // The count travels with the left edge, so the growing surface does not cut it.
        var x = opened - width;
        if (countAt.X != x) countAt.X = x;
        var strength = Ramp(p, 0, 0.25);
        if (surface.Width_ == width && surface.Strength == strength) return;
        (surface.Width_, surface.Strength) = (width, strength);
        surface.InvalidateVisual();
    }
}

/// <summary>Songs just added to the queue show on its key as "+n" for a moment; more that follow are counted together.</summary>
public static class QueueAdditions
{
    private static int count;
    private static TextBlock? badge;
    private static Control? icon;
    private static DispatcherTimer? leaving;

    public static void Show(int added)
    {
        if (added <= 0) return;
        var key = App.Window.GetVisualDescendants().OfType<NowPlayingBar>().FirstOrDefault()?.GetVisualDescendants().OfType<Key>()
            .FirstOrDefault(k => Avalonia.Automation.AutomationProperties.GetName(k) == L.T("待播清單"));
        if (key?.Content is not Panel face) return;
        if (badge?.Parent != face)
        {
            if (badge?.Parent is Panel gone) gone.Children.Remove(badge);
            icon = face.Children[^1];
            badge = Ui.Digits("", 11, Look.Ink, FontWeight.SemiBold).At(HorizontalAlignment.Center);
            face.Children.Add(badge);
            icon.Transitions = badge.Transitions = [Ui.Fade(Visual.OpacityProperty, Motion.Hover)];
            count = 0;
        }
        count += added;
        badge.Text = count > 999 ? "999+" : "+" + count;
        badge.Opacity = 1;
        icon!.Opacity = 0;
        // One swell, no bounce.
        if (!Motion.Reduced)
        {
            var swells = badge;
            Change.Animate(swells, ScaleTransform.ScaleXProperty, 1, 1.16, 112);
            DispatcherTimer.RunOnce(() => Change.Animate(swells, ScaleTransform.ScaleXProperty, 1.16, 1, 168), Motion.Ms(112));
        }
        leaving?.Stop();
        leaving = new() { Interval = TimeSpan.FromSeconds(1.2) };
        leaving.Tick += (_, _) => { leaving!.Stop(); count = 0; badge.Opacity = 0; icon!.Opacity = 1; };
        leaving.Start();
    }
}
