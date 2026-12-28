using Avalonia.Automation;
using Avalonia.Controls.Chrome;
using Avalonia.Input;
using Avalonia.Interactivity;
using LosslessCompanion.Interface;

namespace LosslessCompanion.UI;

/// <summary>What a button grows into. The label is a second copy of what the button shows, in the parts that leave one after another.</summary>
public sealed record Morph(Key Source, double Radius, bool Trailing, string Title, Func<(Control Label, IReadOnlyList<Control> Pieces)> Label, Func<Panel> Content);

/// <summary>
/// The button itself grows into the panel and goes back into it, from anywhere on the way. The content is laid out before the first step,
/// so nothing reflows while it moves. One panel for the whole window.
/// </summary>
public sealed class MorphLayer : Panel
{
    private const double PanelRadius = 14, PanelWidth = 332, Opening = 0.32, Closing = 0.22;

    /// <summary>Label and content inside the growing surface.</summary>
    private sealed class Inside : Panel
    {
        public Control? Label, Content;
        public Point LabelAt, ContentAt;
        public Size LabelSize;
        protected override Size MeasureOverride(Size available)
        {
            Label?.Measure(LabelSize);
            Content?.Measure(new(PanelWidth, double.PositiveInfinity));
            return default;
        }
        protected override Size ArrangeOverride(Size final)
        {
            Label?.Arrange(new(LabelAt, LabelSize));
            Content?.Arrange(new(ContentAt, new Size(PanelWidth, Content.DesiredSize.Height)));
            return final;
        }
    }

    private readonly Inside inside = new();
    private readonly Border clip, surface;
    private readonly Track progress = new(0, 0.0005), opacity = new(1), left = new();
    private readonly Frames ticker;
    private Morph? morph;
    private IReadOnlyList<Control> pieces = [];
    private Box source, target;
    private string signature = "";
    private Key? after;
    private Lifted style;

    public bool IsOpen { get; private set; }
    public bool IsShowing => morph != null;
    /// <summary>Open or closed, so that tips can stand aside.</summary>
    public event Action<bool>? Toggled;

    public MorphLayer()
    {
        ticker = new(this, Step);
        clip = new() { ClipToBounds = true, Child = inside };
        surface = new() { Child = clip, IsVisible = false, Focusable = true, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top };
        // It lies over the title bar, where a press would otherwise drag the window.
        WindowDecorationProperties.SetElementRole(surface, WindowDecorationsElementRole.User);
        Children.Add(surface);
    }

    public void Watch(Window window)
    {
        window.AddHandler(KeyDownEvent, (_, e) => { if (IsOpen && e.Key == Avalonia.Input.Key.Escape) { Close(); e.Handled = true; } else if (IsOpen && e.Key == Avalonia.Input.Key.Tab) Close(); }, RoutingStrategies.Tunnel);
        window.AddHandler(PointerPressedEvent, (_, e) =>
        {
            if (morph == null) return;
            var p = e.GetPosition(this);
            // The button's own place: a second press closes, and while closing it opens again. It never reaches the hidden button.
            if (source.Contains(p.X, p.Y)) { if (IsOpen) Close(); else Reopen(); e.Handled = true; }
            else if (IsOpen && !target.Contains(p.X, p.Y)) Close();
        }, RoutingStrategies.Tunnel);
        window.SizeChanged += (_, _) => Close(true);
    }

    public void Toggle(Morph m)
    {
        if (morph?.Source == m.Source) { if (IsOpen) Close(); else Reopen(); return; }
        Remove();
        if (m.Source.TranslatePoint(default, this) is not { } at) return;
        morph = m;
        source = new(at.X, at.Y, m.Source.Bounds.Width, m.Source.Bounds.Height);
        style = App.Window.LiftedFor(m.Source);
        surface.IsVisible = true;
        AutomationProperties.SetName(surface, m.Title);
        Fill();
        m.Source.Opacity = 0;
        IsOpen = true;
        Toggled?.Invoke(true);
        progress.Set(0); opacity.Set(1);
        if (Hand.IsKeyboard) progress.Set(1);
        else if (Motion.Reduced) { progress.Set(1); opacity.Set(0); opacity.To(1, Curve.EaseOut, 0.12); }
        else progress.To(1, Curve.Spring, Opening);
        surface.Focus(Hand.IsKeyboard ? NavigationMethod.Tab : NavigationMethod.Unspecified);
        Place();
        ticker.Wake();
    }

    /// <summary>Lays out label and content at their final size.</summary>
    private void Fill()
    {
        if (morph is not { } m) return;
        var (label, parts) = m.Label();
        var content = m.Content();
        pieces = parts;
        inside.Children.Clear();
        inside.Label = new Border { Child = label };
        inside.Content = content;
        inside.LabelSize = new(source.Width, source.Height);
        inside.Children.Add(inside.Label);
        inside.Children.Add(content);
        content.Measure(new(PanelWidth, double.PositiveInfinity));
        target = BarMath.PanelTarget(source, PanelWidth, content.DesiredSize.Height, m.Trailing, Bounds.Width, Bounds.Height);
        signature = Signature(content);
    }

    private static string Signature(Visual v) => (v as TextBlock)?.Text + string.Join('|', Avalonia.VisualTree.VisualExtensions.GetVisualChildren(v).Select(Signature))
        + (v is Panel p ? string.Join('|', p.Children.Select(Signature)) : "");

    /// <summary>The song or the device changed while the panel was open.</summary>
    public void Refresh()
    {
        if (morph is not { } m || !IsOpen) return;
        if (!m.Source.IsEffectivelyVisible) { Close(true); return; }
        if (Signature(m.Content()) == signature) return;
        Fill();
        m.Source.Opacity = 0;
        Place();
    }

    private void Reopen()
    {
        if (morph == null || IsOpen) return;
        IsOpen = true;
        Toggled?.Invoke(true);
        opacity.To(1, Curve.EaseOut, 0.12);
        if (Motion.Reduced) progress.Set(1); else progress.To(1, Curve.Spring, Opening);
        ticker.Wake();
    }

    /// <summary><paramref name="fades"/>: the button is no longer there, so there is nothing to go back into.</summary>
    public void Close(bool fades = false)
    {
        if (morph == null || !IsOpen) return;
        IsOpen = false;
        Toggled?.Invoke(false);
        if (surface.IsKeyboardFocusWithin) morph.Source.Focus(Hand.IsKeyboard ? NavigationMethod.Tab : NavigationMethod.Unspecified);
        if (Hand.IsKeyboard) { Remove(); return; }
        if (fades || Motion.Reduced) opacity.To(0, Curve.EaseOut, 0.12);
        else progress.To(0, Curve.Spring, Closing);
        ticker.Wake();
    }

    private void Remove()
    {
        if (morph == null) return;
        if (IsOpen) { IsOpen = false; Toggled?.Invoke(false); }
        morph.Source.Opacity = 1;
        morph = null;
        surface.IsVisible = false;
        inside.Children.Clear();
        (inside.Label, inside.Content, pieces) = (null, null, []);
    }

    private bool Step(double dt)
    {
        var moving = progress.Step(dt) | opacity.Step(dt);
        if (morph != null)
        {
            Place();
            if (!IsOpen && !moving)
            {
                // The surface stays on the button a moment and fades there.
                if (opacity.Value > 0) { after = morph.Source; left.Set(1); left.To(0, Curve.EaseOut, 0.12); }
                Remove();
            }
        }
        if (after != null)
        {
            left.Step(dt);
            after.Lift(left.IsMoving ? new SolidColorBrush(style.Fill) : null, left.Value);
            if (left.IsMoving) return true;
            after = null;
        }
        return moving;
    }

    private void Place()
    {
        if (morph is not { } m) return;
        var p = Math.Clamp(progress.Value, 0, 1);
        var now = Box.Mix(source, target, p);
        var radius = new CornerRadius(BarMath.Mix(m.Radius, PanelRadius, p));
        surface.Width = now.Width;
        surface.Height = now.Height;
        surface.Margin = new(now.X, now.Y, 0, 0);
        surface.CornerRadius = clip.CornerRadius = radius;
        surface.Background = new SolidColorBrush(style.Fill);
        surface.BoxShadow = new BoxShadows(new BoxShadow { OffsetY = 8, Blur = 36, Color = Look.WithAlpha(Colors.Black, (Look.IsDark ? 0.4 : 0.2) * p) });
        surface.Opacity = opacity.Value;
        surface.IsHitTestVisible = IsOpen;
        inside.LabelAt = new(source.X - now.X, source.Y - now.Y);
        // Sideways the content travels with the left edge, or its first letters would be cut off until the edge arrives.
        inside.ContentAt = new(0, target.Y - now.Y);
        for (var i = 0; i < pieces.Count; i++)
        {
            var gone = BarMath.Departure(i, p);
            pieces[i].Opacity = 1 - gone;
            pieces[i].RenderTransform = gone > 0 ? new TranslateTransform(0, gone * 6) : null;
        }
        if (inside.Label != null) inside.Label.IsVisible = p < 0.98;
        if (inside.Content is Panel rows)
            for (var i = 0; i < rows.Children.Count; i++) rows.Children[i].Opacity = BarMath.Arrival(i, p);
        inside.InvalidateArrange();
    }
}
