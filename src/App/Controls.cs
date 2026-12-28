using Avalonia.Animation;
using Avalonia.Automation;
using Avalonia.Controls.Presenters;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Shapes;
using Avalonia.Controls.Templates;
using Avalonia.Input;
using Avalonia.Media.Transformation;
using Avalonia.VisualTree;

namespace LosslessCompanion.UI;

/// <summary>Short names for the pieces that every view is made of.</summary>
public static class Ui
{
    private static readonly Dictionary<string, Geometry> Parsed = [];
    public static Geometry Shape(string data) => Parsed.TryGetValue(data, out var g) ? g : Parsed[data] = Geometry.Parse(data);

    public static TextBlock Text(string text, double size = 13, FontWeight weight = FontWeight.Normal, IBrush? brush = null, bool wraps = false) => new()
    {
        Text = text, FontSize = size, FontWeight = weight, Foreground = brush ?? Look.Ink, VerticalAlignment = VerticalAlignment.Center,
        TextTrimming = wraps ? TextTrimming.None : TextTrimming.CharacterEllipsis, TextWrapping = wraps ? TextWrapping.Wrap : TextWrapping.NoWrap,
    };

    public static TextBlock Digits(string text, double size = 11, IBrush? brush = null, FontWeight weight = FontWeight.Normal)
    {
        var t = Text(text, size, weight, brush ?? Look.Secondary);
        t.FontFeatures = Look.Digits;
        return t;
    }

    /// <summary>The path is drawn on its 20 px grid, so the optical size stays what the designer meant.</summary>
    public static Control Icon(string data, double size = 16, IBrush? brush = null) => new IconView { Data = data, Width = size, Height = size, Fill = brush ?? Look.Ink, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };

    public static StackPanel Row(double spacing, params Control?[] children) => Stack(Orientation.Horizontal, spacing, children);
    public static StackPanel Column(double spacing, params Control?[] children) => Stack(Orientation.Vertical, spacing, children);
    private static StackPanel Stack(Orientation o, double spacing, Control?[] children)
    {
        var p = new StackPanel { Orientation = o, Spacing = spacing };
        foreach (var c in children) if (c != null) p.Children.Add(c);
        return p;
    }

    public static Panel Layers(params Control?[] children)
    {
        var p = new Panel();
        foreach (var c in children) if (c != null) p.Children.Add(c);
        return p;
    }

    /// <summary>Columns such as "Auto,*,Auto", filled from the left.</summary>
    public static Grid Columns(string widths, params Control?[] children)
    {
        var g = new Grid { ColumnDefinitions = new(widths) };
        for (var i = 0; i < children.Length; i++)
        {
            if (children[i] is not { } c) continue;
            Grid.SetColumn(c, i);
            g.Children.Add(c);
        }
        return g;
    }

    public static Grid Rows(string heights, params Control?[] children)
    {
        var g = new Grid { RowDefinitions = new(heights) };
        for (var i = 0; i < children.Length; i++)
        {
            if (children[i] is not { } c) continue;
            Grid.SetRow(c, i);
            g.Children.Add(c);
        }
        return g;
    }

    public static T With<T>(this T c, Action<T> change) { change(c); return c; }
    public static T Margin<T>(this T c, double l, double t = 0, double r = 0, double b = 0) where T : Control { c.Margin = new(l, t, r, b); return c; }
    public static T Tip<T>(this T c, string? tip) where T : Control { ToolTip.SetTip(c, tip); return c; }
    public static T Named<T>(this T c, string name) where T : Control { AutomationProperties.SetName(c, name); return c; }
    public static T At<T>(this T c, HorizontalAlignment h, VerticalAlignment v = VerticalAlignment.Center) where T : Control { c.HorizontalAlignment = h; c.VerticalAlignment = v; return c; }

    public static Border Line(bool vertical = false) => new() { Background = Look.InkAt(0.12), Width = vertical ? 1 : double.NaN, Height = vertical ? double.NaN : 1 };

    public static DoubleTransition Fade(AvaloniaProperty p, TimeSpan t) => new() { Property = p, Duration = t, Easing = Motion.Out };

    public static Control Empty(string text, string icon) => Column(10, Icon(icon, 30, Look.Tertiary), Text(text, 15, FontWeight.SemiBold, Look.Secondary, true).With(t => t.TextAlignment = TextAlignment.Center))
        .With(p => { p.HorizontalAlignment = HorizontalAlignment.Center; p.Margin = new(24, 72); }).FadesIn();
}

public sealed class IconView : Control
{
    public static readonly StyledProperty<IBrush?> FillProperty = AvaloniaProperty.Register<IconView, IBrush?>(nameof(Fill));
    public static readonly StyledProperty<string?> DataProperty = AvaloniaProperty.Register<IconView, string?>(nameof(Data));
    static IconView() => AffectsRender<IconView>(FillProperty, DataProperty);
    public IBrush? Fill { get => GetValue(FillProperty); set => SetValue(FillProperty, value); }
    public string? Data { get => GetValue(DataProperty); set => SetValue(DataProperty, value); }

    public override void Render(DrawingContext c)
    {
        if (Data == null) return;
        var k = Math.Min(Bounds.Width, Bounds.Height) / 20;
        using (c.PushTransform(Matrix.CreateScale(k, k) * Matrix.CreateTranslation((Bounds.Width - 20 * k) / 2, (Bounds.Height - 20 * k) / 2)))
            c.DrawGeometry(Fill, null, Ui.Shape(Data));
    }
}

/// <summary>
/// The one button. A fill of ink at rest, a little more under the pointer and more when pressed: pressing answers at once, letting go takes 140 ms.
/// </summary>
public class Key : Button
{
    protected override Type StyleKeyOverride => typeof(Key);
    private static readonly FuncControlTemplate<Key> Plain = new((k, _) => new ContentPresenter { [!ContentPresenter.ContentProperty] = k[!ContentProperty] });

    private readonly Border fill, lifted;
    /// <summary>A surface shared with its neighbours paints the hover, see <see cref="HoverSurface"/>.</summary>
    public bool SharesHover;
    private readonly ITransform? pressed;
    private readonly Transitions fade;
    private double resting;
    /// <summary>The colour of the text goes from quiet to full under the pointer.</summary>
    public Action<bool>? Hovering;
    private readonly double disabled;

    public Key(Control content, double radius, double resting = 0, IBrush? surface = null, IBrush? tint = null, double scale = 0.97, double disabled = 0.4)
    {
        this.resting = resting;
        this.disabled = disabled;
        Template = Plain;
        pressed = scale < 1 ? TransformOperations.Parse(FormattableString.Invariant($"scale({scale})")) : null;
        fade = [Ui.Fade(OpacityProperty, Motion.Hover)];
        fill = new Border { CornerRadius = new(radius), Background = tint ?? Look.Ink, Opacity = resting, IsHitTestVisible = false };
        lifted = new Border { CornerRadius = new(radius), Opacity = 0, IsHitTestVisible = false };
        Content = new Panel { Background = Brushes.Transparent, Children = { new Border { CornerRadius = new(radius), Background = surface, IsHitTestVisible = false }, fill, lifted, content } };
        Padding = default;
        RenderTransformOrigin = RelativePoint.Center;
        Transitions = [new TransformOperationsTransition { Property = RenderTransformProperty, Duration = Motion.Release, Easing = Motion.Out }];
        Cursor = Cursor.Default;
        FocusAdorner = new FuncTemplate<Control>(() => new Border { BorderBrush = Look.Accent, BorderThickness = new(2), CornerRadius = new(radius + 2), Margin = new(-2) });
    }

    public double Resting { get => resting; set { resting = value; Paint(); } }

    /// <summary>The solid surface a tip or a panel grows out of.</summary>
    public void Lift(IBrush? brush, double amount) { lifted.Background = brush; lifted.Opacity = amount; }

    private bool covered;
    /// <summary>The surface of a selection lies under this one: no fill of its own on top, which would make hover outweigh the choice.</summary>
    public void Cover(bool on, TimeSpan after)
    {
        covered = on;
        if (on && after > TimeSpan.Zero) { fill.Transitions = [new DoubleTransition { Property = OpacityProperty, Duration = Motion.Hover, Delay = after }]; fill.Opacity = 0; }
        else Paint();
    }

    private void Paint()
    {
        var level = covered ? IsPressed ? 0.05 : 0 : !IsEffectivelyEnabled ? resting : IsPressed ? resting + 0.1 : IsPointerOver && !SharesHover ? resting + 0.06 : resting;
        fill.Transitions = level > fill.Opacity ? null : fade;
        fill.Opacity = level;
    }

    protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs e)
    {
        base.OnPropertyChanged(e);
        if (fill == null) return;
        if (e.Property == IsPointerOverProperty) { Paint(); Hovering?.Invoke(IsPointerOver && IsEffectivelyEnabled); }
        else if (e.Property == IsPressedProperty) { Paint(); if (pressed != null && !Motion.Reduced) RenderTransform = IsPressed ? pressed : TransformOperations.Identity; }
        else if (e.Property == IsEffectivelyEnabledProperty) { Paint(); Opacity = IsEffectivelyEnabled ? 1 : disabled; }
    }
}

public static class Keys
{
    public static Key Round(string icon, double side, double size, Action act, string name, double resting = 0, IBrush? brush = null, bool tip = true)
    {
        var k = new Key(Ui.Icon(icon, size, brush), side / 2, resting, disabled: 0.35) { Width = side, Height = side };
        k.Click += (_, _) => act();
        return tip ? k.Named(name).Tip(name) : k.Named(name);
    }

    public static Key Pill(string text, string? icon, Action act, bool primary = false, bool compact = false, Control? trailing = null)
    {
        var tint = primary ? Look.OnAccent : Look.Ink;
        var label = Ui.Row(8, icon == null ? null : Ui.Icon(icon, compact ? 13 : 14, tint), Ui.Text(text, compact ? 12 : 13, FontWeight.SemiBold, tint), trailing);
        label.HorizontalAlignment = HorizontalAlignment.Center;
        label.Margin = new(compact ? 14 : 20, 0);
        var h = compact ? 26 : 32;
        var k = new Key(label, h / 2.0, primary ? 0 : 0.07, primary ? Look.Accent : null, tint) { Height = h, VerticalAlignment = VerticalAlignment.Center };
        k.Click += (_, _) => act();
        return k.Named(text);
    }

    /// <summary>Text only. The surface hangs over by 8 on both sides, so the text lines up with what is above it.</summary>
    public static Key Quiet(string text, string? icon, Action? act = null, bool hangs = true, Action<TextBlock>? label = null)
    {
        var t = Ui.Text(text, 12, FontWeight.Normal, Look.Secondary);
        label?.Invoke(t);
        var i = icon == null ? null : (IconView)Ui.Icon(icon, 14, Look.Secondary);
        var k = new Key(Ui.Row(7, i, t).Margin(8, 0, 8), Look.SelectionRadius) { Height = Look.SelectionHeight, VerticalAlignment = VerticalAlignment.Center };
        if (hangs) k.Margin = new(-8, 0);
        k.Hovering = h => { t.Foreground = h ? Look.Ink : Look.Secondary; if (i != null) i.Fill = t.Foreground; };
        if (act != null) k.Click += (_, _) => act();
        return k.Named(text);
    }

    public static Key Surface(Control content, Action act, string name, double radius = 8)
    {
        var k = new Key(content, radius, scale: 1);
        k.Click += (_, _) => act();
        return k.Named(name);
    }

    /// <summary>A button that opens a menu; the items are made when it opens.</summary>
    public static Key Menu(this Key k, Func<IEnumerable<Control>> items)
    {
        k.Click += (_, _) => Menus.Show(k, items());
        return k;
    }
}

public static class Menus
{
    public static MenuItem Item(string text, Action act, bool enabled = true)
    {
        var m = new MenuItem { Header = text, IsEnabled = enabled };
        m.Click += (_, _) => act();
        return m;
    }

    public static MenuItem Choice(string text, bool isChosen, Action act)
    {
        var m = Item(text, act);
        m.Icon = isChosen ? Ui.Icon(Icons.Checkmark, 14) : new Control { Width = 14 };
        return m;
    }

    public static MenuItem Sub(string text, IEnumerable<Control> items) { var m = new MenuItem { Header = text }; foreach (var i in Tidy(items)) m.Items.Add(i); return m; }
    public static Separator Line => new();

    /// <summary>No separators at the ends and never two in a row.</summary>
    private static List<Control> Tidy(IEnumerable<Control> items)
    {
        var list = new List<Control>();
        foreach (var i in items) if (i is not Separator || (list.Count > 0 && list[^1] is not Separator)) list.Add(i);
        if (list.Count > 0 && list[^1] is Separator) list.RemoveAt(list.Count - 1);
        return list;
    }

    public static void Show(Control anchor, IEnumerable<Control> items, bool atPointer = false)
    {
        var menu = new MenuFlyout { Placement = atPointer ? PlacementMode.Pointer : PlacementMode.BottomEdgeAlignedLeft };
        foreach (var i in Tidy(items)) menu.Items.Add(i);
        if (menu.Items.Count > 0) menu.ShowAt(anchor, atPointer);
    }

    /// <summary>Right click, and the menu key.</summary>
    public static T Context<T>(this T c, Func<IEnumerable<Control>> items) where T : Control
    {
        c.ContextRequested += (_, e) => { e.Handled = true; Show(c, items(), true); };
        return c;
    }

    public static Flyout Popover(Control anchor, Control content, PlacementMode placement = PlacementMode.Bottom)
    {
        var f = new Flyout { Content = content, Placement = placement, VerticalOffset = 4 };
        f.ShowAt(anchor);
        return f;
    }
}

/// <summary>One light surface that slides to the chosen part.</summary>
public sealed class Segmented<T> : Border where T : notnull
{
    private readonly List<(T Value, TextBlock Text, Control Cell)> parts = [];
    private readonly SelectionLight thumb = new(LightShape.Segment);
    public T Value { get; private set; }

    public Segmented(string name, IEnumerable<T> values, T value, Func<T, string> title, Action<T> chosen)
    {
        Value = value;
        Background = Look.InkAt(0.06);
        CornerRadius = new(8);
        Padding = new(2);
        VerticalAlignment = VerticalAlignment.Center;
        HorizontalAlignment = HorizontalAlignment.Left;
        var row = new StackPanel { Orientation = Orientation.Horizontal };
        foreach (var v in values)
        {
            var text = Ui.Text(title(v), 12, FontWeight.Medium, Look.Secondary);
            text.Transitions = [new BrushTransition { Property = TextBlock.ForegroundProperty, Duration = Motion.Ms(150) }];
            var cell = new Key(text.Margin(12, 0, 12), 6, scale: 1) { Height = 24 };
            cell.Named(title(v)).Hovering = h => text.Foreground = h || v.Equals(Value) ? Look.Ink : Look.Secondary;
            cell.Click += (_, _) => { if (v.Equals(Value)) return; Set(v); chosen(v); };
            parts.Add((v, text, cell));
            row.Children.Add(cell);
        }
        Child = Ui.Layers(thumb, row);
        this.Named(name);
        row.LayoutUpdated += (_, _) => Place(false);
        Set(value);
    }

    public void Set(T value) { Value = value; foreach (var (v, t, _) in parts) t.Foreground = v.Equals(value) ? Look.Ink : Look.Secondary; Place(true); }

    private void Place(bool chooses)
    {
        foreach (var p in parts) ((Key)p.Cell).Cover(p.Value.Equals(Value), TimeSpan.Zero);
        var cell = parts.FirstOrDefault(p => p.Value.Equals(Value)).Cell;
        if (cell == null || cell.Bounds.Width <= 0) return;
        var to = cell.Bounds;
        if (!chooses || !thumb.IsShown) thumb.Carry(to);
        else if (Hand.IsKeyboard) thumb.Jump(to);
        else if (Motion.Reduced) thumb.Fade(to);
        else thumb.Slide(to);
    }
}

public sealed class Switch : Avalonia.Controls.Primitives.ToggleButton
{
    protected override Type StyleKeyOverride => typeof(Switch);
    private readonly Border track, knob;

    public Switch(bool on, string name, Action<bool> changed)
    {
        knob = new() { Width = 16, Height = 16, CornerRadius = new(8), Background = Brushes.White, HorizontalAlignment = HorizontalAlignment.Left, Margin = new(2, 0), BoxShadow = BoxShadows.Parse("0 1 2 0 #33000000"),
            Transitions = [new TransformOperationsTransition { Property = RenderTransformProperty, Duration = Motion.Moving(Motion.Release), Easing = Motion.Out }] };
        track = new() { Width = 38, Height = 20, CornerRadius = new(10), Child = knob, Transitions = [new BrushTransition { Property = BackgroundProperty, Duration = Motion.Hover }] };
        Template = new FuncControlTemplate<Switch>((_, _) => track);
        VerticalAlignment = VerticalAlignment.Center;
        FocusAdorner = new FuncTemplate<Control>(() => new Border { BorderBrush = Look.Accent, BorderThickness = new(2), CornerRadius = new(12), Margin = new(-2) });
        this.Named(name);
        IsChecked = on;
        Paint();
        IsCheckedChanged += (_, _) => { Paint(); changed(IsChecked == true); };
    }

    private void Paint()
    {
        var on = IsChecked == true;
        track.Background = on ? Look.Accent : Look.InkAt(0.18);
        knob.Background = on ? Look.OnAccent : Brushes.White;
        knob.RenderTransform = TransformOperations.Parse(on ? "translateX(18px)" : "translateX(0px)");
        Opacity = IsEnabled ? 1 : 0.4;
    }

    protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs e) { base.OnPropertyChanged(e); if (e.Property == IsEnabledProperty && track != null) Paint(); }
}

/// <summary>Square, 14 px, drawn in one stroke.</summary>
public sealed class Check : Avalonia.Controls.Primitives.ToggleButton
{
    protected override Type StyleKeyOverride => typeof(Check);
    public Check(string text, bool on, Action<bool> changed, double size = 12)
    {
        var box = new DrawnCheck(on);
        Template = new FuncControlTemplate<Check>((_, _) => new Border { Background = Brushes.Transparent, Child = Ui.Row(7, box, text.Length == 0 ? null : Ui.Text(text, size)) });
        MinHeight = 24;
        this.Named(text);
        IsChecked = on;
        IsCheckedChanged += (_, _) => { box.Set(IsChecked == true, !Hand.IsKeyboard); changed(IsChecked == true); };
    }
}

public sealed class SearchField : Border
{
    public TextBox Box { get; }
    private readonly Key clear;
    public string Text { get => Box.Text ?? ""; set => Box.Text = value; }

    public SearchField(string prompt, Action<string> changed, double width = double.NaN)
    {
        Width = width;
        Height = Look.SelectionHeight;
        CornerRadius = new(Look.SelectionRadius);
        Background = Look.InkAt(0.07);
        BorderThickness = new(1.5);
        BorderBrush = Brushes.Transparent;
        VerticalAlignment = VerticalAlignment.Center;
        Transitions = [new BrushTransition { Property = BorderBrushProperty, Duration = Motion.Hover }];
        Box = new() { PlaceholderText = prompt, FontSize = 13, Background = Brushes.Transparent, BorderThickness = default, Padding = new(0), MinHeight = 0, VerticalContentAlignment = VerticalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        // The Fluent theme paints a box behind the text while it has the pointer or the focus; the field itself already shows both.
        foreach (var k in new[] { "TextControlBackground", "TextControlBackgroundPointerOver", "TextControlBackgroundFocused", "TextControlBorderBrush", "TextControlBorderBrushPointerOver", "TextControlBorderBrushFocused" }) Box.Resources[k] = Brushes.Transparent;
        Box.Resources["TextControlBorderThemeThicknessFocused"] = new Thickness(0);
        Box.Resources["TextControlBorderThemeThickness"] = new Thickness(0);
        Box.Named(prompt);
        clear = Keys.Round(Icons.Dismiss, 20, 11, () => { Box.Text = ""; Box.Focus(); }, L.T("清除"), brush: Look.Secondary);
        clear.Opacity = 0;
        clear.IsHitTestVisible = false;
        clear.Focusable = false;
        var small = TransformOperations.Parse(Motion.Reduced ? "scale(1)" : "scale(0.9)");
        clear.RenderTransform = small;
        clear.Transitions = [Ui.Fade(OpacityProperty, Motion.Hover), new TransformOperationsTransition { Property = RenderTransformProperty, Duration = Motion.Hover, Easing = Motion.Out }];
        Child = Ui.Columns("30,*,24", Ui.Icon(Icons.Search, 15, Look.Secondary), Box, clear);
        Box.TextChanged += (_, _) => { var has = Text.Length > 0; clear.Opacity = has ? 1 : 0; clear.RenderTransform = has ? TransformOperations.Identity : small; clear.IsHitTestVisible = has; changed(Text); };
        Box.GotFocus += (_, _) => BorderBrush = Look.InkAt(0.35);
        Box.LostFocus += (_, _) => BorderBrush = Brushes.Transparent;
        Box.KeyDown += (_, e) =>
        {
            if (e.Key != Avalonia.Input.Key.Escape) return;
            if (Text.Length > 0) Box.Text = ""; else TopLevel.GetTopLevel(this)?.FocusManager?.Focus(null);
            e.Handled = true;
        };
    }
}

/// <summary>A thin line with a knob. Follows the hand exactly: the volume must never overshoot.</summary>
public sealed class MiniSlider : Control
{
    private double value;
    private bool dragging;
    private double from, start;
    public event Action<double>? Moved;
    public double Value { get => value; set { if (dragging || this.value == value) return; this.value = Math.Clamp(value, 0, 1); InvalidateVisual(); } }

    public MiniSlider() { Height = 20; Focusable = true; }
    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e) { base.OnAttachedToVisualTree(e); Look.Changed += InvalidateVisual; }
    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e) { base.OnDetachedFromVisualTree(e); Look.Changed -= InvalidateVisual; }

    private void Set(double v) { v = Math.Clamp(v, 0, 1); if (v == value) return; value = v; InvalidateVisual(); Moved?.Invoke(v); }
    private double Span => Math.Max(1, Bounds.Width - 14);

    protected override void OnPointerPressed(PointerPressedEventArgs e)
    {
        base.OnPointerPressed(e);
        if (!IsEffectivelyEnabled || !e.GetCurrentPoint(this).Properties.IsLeftButtonPressed) return;
        dragging = true;
        e.Pointer.Capture(this);
        var x = e.GetPosition(this).X;
        if (Math.Abs(x - 7 - value * Span) > 9) Set((x - 7) / Span);
        (from, start) = (value, x);
        e.Handled = true;
    }

    protected override void OnPointerMoved(PointerEventArgs e)
    {
        base.OnPointerMoved(e);
        if (!dragging) return;
        var x = e.GetPosition(this).X;
        // Shift moves a tenth as far.
        Set(from + (x - start) / Span * (e.KeyModifiers.HasFlag(KeyModifiers.Shift) ? 0.1 : 1));
    }

    protected override void OnPointerReleased(PointerReleasedEventArgs e) { base.OnPointerReleased(e); dragging = false; e.Pointer.Capture(null); }
    protected override void OnPointerCaptureLost(PointerCaptureLostEventArgs e) { base.OnPointerCaptureLost(e); dragging = false; }
    protected override void OnPointerWheelChanged(PointerWheelEventArgs e) { base.OnPointerWheelChanged(e); if (!IsEffectivelyEnabled) return; Set(value + e.Delta.Y * 0.02); e.Handled = true; }
    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (e.Key is Avalonia.Input.Key.Left or Avalonia.Input.Key.Right && IsEffectivelyEnabled) { Set(value + (e.Key == Avalonia.Input.Key.Right ? 0.02 : -0.02)); e.Handled = true; }
    }

    public override void Render(DrawingContext c)
    {
        double y = Bounds.Height / 2, x = 7 + value * Span;
        c.FillRectangle(Brushes.Transparent, new(Bounds.Size));
        c.DrawRectangle(Look.InkAt(0.16), null, new RoundedRect(new Rect(0, y - 2, Bounds.Width, 4), 2));
        c.DrawRectangle(Look.InkAt(IsEffectivelyEnabled ? 0.6 : 0.16), null, new RoundedRect(new Rect(0, y - 2, x, 4), 2));
        c.DrawEllipse(IsEffectivelyEnabled ? Look.Ink : Look.Of(Slot.Background), new Pen(Look.InkAt(0.18)), new Point(x, y), 6.5, 6.5);
        if (!IsEffectivelyEnabled) c.DrawEllipse(Look.InkAt(0.22), null, new Point(x, y), 6, 6);
    }
}

public static class Tags
{
    public static Border Outline(string text, bool strong) => new()
    {
        BorderThickness = new(0.7), BorderBrush = Look.InkAt(strong ? 0.42 : 0.2), CornerRadius = new(3), Height = 17, Padding = new(5, 0), VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center,
        Child = Ui.Text(text, 10.5, FontWeight.Medium, strong ? Look.Ink : Look.Secondary),
    };

    public static Border Quality(LibraryTrack t) { var hi = Format.IsHiRes(t.SampleRate, t.Bits); return Outline(hi ? "Hi-Res" : L.T("無損"), hi).Tip(Format.Spec(t.SampleRate, t.Bits)); }

    public static Ellipse Dot(IBrush? fill, bool hollow = false) => new() { Width = 6, Height = 6, Fill = hollow ? null : fill, Stroke = hollow ? Look.Secondary : null, StrokeThickness = 1, VerticalAlignment = VerticalAlignment.Center };

    public static Border Chip(string text, Control? dot = null, IBrush? brush = null) => new()
    {
        Background = Look.InkAt(0.07), CornerRadius = new(9), Height = 18, Padding = new(7, 0), VerticalAlignment = VerticalAlignment.Center,
        Child = Ui.Row(4, dot, Ui.Digits(text, 10.5, brush ?? Look.Ink, FontWeight.Medium)),
    };

    public static Border Route(PlaybackRoute r) => Chip(r == PlaybackRoute.Local ? L.T("本地") : L.T("串流"), Dot(Look.Accent, r != PlaybackRoute.Local), r == PlaybackRoute.Local ? Look.Ink : Look.Secondary);
}

/// <summary>From left to right, going on in the next line when the space ends. Items in a line are centred on each other.</summary>
public sealed class WrapRow : Panel
{
    public double Spacing { get; set; } = 16;
    public double LineSpacing { get; set; } = 10;
    /// <summary>The first child goes left and the rest right while everything fits in one line.</summary>
    public bool Spreads { get; set; }

    private List<Rect> Place(double width, out Size size)
    {
        var rects = new List<Rect>();
        double x = 0, y = 0, line = 0, widest = 0;
        var start = 0;
        void Center(int end) { for (var i = start; i < end; i++) rects[i] = rects[i].WithY(y + (line - rects[i].Height) / 2); }
        foreach (var c in Children)
        {
            var s = c.DesiredSize;
            if (rects.Count > start && x + s.Width > width + 0.5) { Center(rects.Count); y += line + LineSpacing; start = rects.Count; (x, line) = (0, 0); }
            rects.Add(new(x, y, s.Width, s.Height));
            if (s.Width > 0) { x += s.Width; widest = Math.Max(widest, x); x += Spacing; }
            line = Math.Max(line, s.Height);
        }
        Center(rects.Count);
        size = new(widest, y + line);
        if (Spreads && start == 0 && !double.IsInfinity(width) && rects.Count > 1)
        {
            var shift = Math.Max(0, width - widest);
            for (var i = 1; i < rects.Count; i++) rects[i] = rects[i].Translate(new(shift, 0));
        }
        return rects;
    }

    protected override Size MeasureOverride(Size available)
    {
        foreach (var c in Children) c.Measure(new(available.Width, double.PositiveInfinity));
        Place(available.Width, out var size);
        return new(Spreads && !double.IsInfinity(available.Width) ? available.Width : Math.Min(size.Width, available.Width), size.Height);
    }

    protected override Size ArrangeOverride(Size final)
    {
        var rects = Place(final.Width, out _);
        for (var i = 0; i < Children.Count; i++) Children[i].Arrange(rects[i]);
        return final;
    }

    public static WrapRow Of(double spacing, params Control?[] children)
    {
        var w = new WrapRow { Spacing = spacing };
        foreach (var c in children) if (c != null) w.Children.Add(c);
        return w;
    }
}

/// <summary>
/// Shows only what can be seen of a long list or grid inside any scroll view, and uses the same controls again for what comes next.
/// </summary>
public sealed partial class LazyGrid<T> : Panel where T : Control
{
    private readonly Func<T> create;
    private readonly Action<T, int> bind;
    private readonly Dictionary<int, T> shown = [];
    private readonly Stack<T> spare = [];
    private int count, columns = 1;
    private double cellWidth;
    private Rect view = new(0, 0, 0, 1200);

    public double MinCell { get; init; }
    public double CellHeight { get; init; }
    public double Gap { get; init; }
    public double RowGap { get; init; }
    public int MaxRows { get; set; } = int.MaxValue;

    public LazyGrid(Func<T> create, Action<T, int> bind)
    {
        this.create = create;
        this.bind = bind;
        HorizontalAlignment = HorizontalAlignment.Stretch;
        EffectiveViewportChanged += (_, e) =>
        {
            var v = e.EffectiveViewport;
            // A new layout only when another line comes into view.
            if (Range(v) != Range(view)) InvalidateMeasure();
            view = v;
        };
    }

    public int Count => count;
    public IEnumerable<KeyValuePair<int, T>> Shown => shown;
    private double Pitch => CellHeight + RowGap;

    private (int, int) Range(Rect v)
    {
        var rows = (count + columns - 1) / columns;
        rows = Math.Min(rows, MaxRows);
        if (v.Height <= 0) return (0, 0);
        return (Math.Clamp((int)Math.Floor((v.Top - 200) / Pitch), 0, rows), Math.Clamp((int)Math.Ceiling((v.Bottom + 200) / Pitch), 0, rows));
    }

    /// <summary>New content. Controls in view keep their places and get new values.</summary>
    public void Show(int newCount)
    {
        count = newCount;
        foreach (var i in shown.Keys.Where(i => i >= count).ToList()) Drop(i);
        foreach (var (i, c) in shown) bind(c, i);
        InvalidateMeasure();
    }

    private void Drop(int i) { var c = shown[i]; shown.Remove(i); c.IsVisible = false; spare.Push(c); }

    protected override Size MeasureOverride(Size available)
    {
        var width = double.IsInfinity(available.Width) ? 800 : available.Width;
        columns = MinCell <= 0 ? 1 : Math.Max(1, (int)((width + Gap) / (MinCell + Gap)));
        cellWidth = (width - Gap * (columns - 1)) / columns;
        var rows = Math.Min((count + columns - 1) / columns, MaxRows);
        var (from, to) = Range(view);
        int first = from * columns, last = Math.Min(count, to * columns);
        foreach (var i in shown.Keys.Where(i => i < first || i >= last).ToList()) Drop(i);
        for (var i = first; i < last; i++)
        {
            if (!shown.TryGetValue(i, out var c))
            {
                if (spare.TryPop(out c)) c.IsVisible = true;
                else { c = create(); Children.Add(c); }
                shown[i] = c;
                bind(c, i);
                if (cameFrom != null) Close(c, cameFrom(i) - i);
            }
            c.Measure(new(cellWidth, CellHeight));
        }
        return new(width, rows == 0 ? 0 : rows * Pitch - RowGap);
    }

    protected override Size ArrangeOverride(Size final)
    {
        foreach (var (i, c) in shown) c.Arrange(CellAt(i));
        return final;
    }

    public Rect CellAt(int i) => new(i % columns * (cellWidth + Gap), i / columns * Pitch, cellWidth, CellHeight);
}
