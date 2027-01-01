using Avalonia.Controls.Shapes;
using Avalonia.Input;
using LosslessCompanion.Interface;

namespace LosslessCompanion.UI;

/// <summary>Repeat, back, play and forward, in the sizes of the bar or of the player page.</summary>
public sealed class Transport : Panel
{
    private readonly Key repeat, previous, play, next;
    private readonly IconView repeatIcon, playIcon;
    private readonly double distance;
    private static Player P => App.Model.Player;

    public Transport(bool isLarge)
    {
        var distance = isLarge ? BarTips.PageDistance : BarTips.BarDistance;
        this.distance = distance;
        repeat = Keys.Round(Icons.RepeatAll, isLarge ? 36 : 28, isLarge ? 18 : 16, Cycle, L.T("重複播放"), brush: Look.Secondary);
        previous = Keys.Round(Icons.Previous, isLarge ? 44 : 32, isLarge ? 26 : 19, P.Previous, L.T("上一首")).BarTip(L.T("上一首"), "Ctrl+←", distance).Nudges(isLarge ? -2 : -1.5);
        play = Keys.Round(Icons.Play, isLarge ? 58 : 40, isLarge ? 28 : 26, P.TogglePause, L.T("播放"), isLarge ? 0.08 : 0);
        next = Keys.Round(Icons.Next, isLarge ? 44 : 32, isLarge ? 26 : 19, P.Next, L.T("下一首")).BarTip(L.T("下一首"), "Ctrl+→", distance).Nudges(isLarge ? 2 : 1.5);
        repeatIcon = BarKeys.IconOf(repeat);
        playIcon = BarKeys.IconOf(play);
        if (!isLarge) { Children.Add(new HoverSurface(Ui.Row(2, repeat, previous, play, next), repeat, previous, play, next)); return; }
        var stop = Keys.Round(Icons.Stop, 36, 16, P.Stop, L.T("停止"), brush: Look.Secondary).BarTip(L.T("停止並交還 DAC"), "Ctrl+.", distance);
        var middle = new HoverSurface(Ui.Row(12, previous, play, next), previous, play, next);
        Children.Add(Ui.Columns("Auto,*,Auto", repeat, middle.At(HorizontalAlignment.Center), stop));
    }

    public static void Cycle() => P.Repeat = P.Repeat switch { RepeatMode.Off => RepeatMode.All, RepeatMode.All => RepeatMode.Album, RepeatMode.Album => RepeatMode.One, _ => RepeatMode.Off };

    public void Update()
    {
        var idle = P.Status == PlaybackStatus.Idle;
        repeat.Resting = P.Repeat == RepeatMode.Off ? 0 : 0.08;
        BarKeys.SwapIcon(repeatIcon, P.Repeat switch { RepeatMode.One => Icons.RepeatOne, RepeatMode.Album => Icons.RepeatAlbum, _ => Icons.RepeatAll });
        repeatIcon.Fill = P.Repeat == RepeatMode.Off ? Look.Secondary : Look.Ink;
        repeat.BarTip(L.T(P.Repeat switch { RepeatMode.Off => "重複：關閉", RepeatMode.All => "重複：全部", RepeatMode.Album => "重複：專輯", _ => "重複：單曲" }), "Ctrl+R", distance);
        previous.IsEnabled = !idle;
        play.IsEnabled = P.Status is PlaybackStatus.Playing or PlaybackStatus.Paused;
        next.IsEnabled = !idle && (P.Index + 1 < P.Queue.Count || P.Repeat == RepeatMode.All || P.LoopsAlbum || P.Current?.IsAutoplay == true);
        var playing = P.Status == PlaybackStatus.Playing;
        BarKeys.SwapIcon(playIcon, playing ? Icons.Pause : Icons.Play);
        play.Named(L.T(playing ? "暫停" : "播放")).BarTip(L.T(playing ? "暫停" : "播放"), L.T("空白鍵"), distance);
    }
}

/// <summary>Where the sound comes from and what the device was opened with. The button grows into the whole path.</summary>
public sealed class SignalStatus : Panel
{
    private readonly Chip chip = new();
    private readonly Key key;

    /// <summary>What the button shows; the panel draws a second one while it grows out of it.</summary>
    private sealed class Chip
    {
        private readonly Ellipse dot = Tags.Dot(Look.Accent);
        private readonly Control mark = Ui.Icon(Icons.WarningFill, 11, Look.Orange);
        private readonly TextBlock route = Ui.Text("", 11, FontWeight.SemiBold), format = Ui.Digits("", 11, Look.Ink, FontWeight.Medium), device = Ui.Text("", 11, brush: Look.Secondary);
        public readonly Control[] Lines;
        public readonly StackPanel View;

        public Chip()
        {
            device.MaxWidth = 190;
            Lines = [Ui.Row(5, dot, route, format), Ui.Row(4, mark, device)];
            View = Ui.Column(3, Lines).With(s => { s.Margin = new(8, 5); s.VerticalAlignment = VerticalAlignment.Center; });
        }

        public void Update(QueueItem item)
        {
            var m = App.Model;
            var p = m.Player;
            var local = item.Route == PlaybackRoute.Local;
            (dot.Fill, dot.Stroke, dot.StrokeThickness) = (local ? Look.Accent : null, local ? null : Look.Secondary, local ? 0 : 1);
            route.Text = L.T(local ? "本地" : "串流");
            var stray = local ? null : m.StrayWarning;
            // The warning names two devices, so it may take a second line.
            mark.IsVisible = stray != null;
            (device.TextWrapping, device.MaxLines) = stray != null ? (TextWrapping.Wrap, 2) : (TextWrapping.NoWrap, 1);
            if (local)
            {
                format.Text = p.Source is { } s ? Format.Spec(s.SampleRate, s.Bits) : "";
                device.Text = p.Output?.Device ?? m.DeviceName;
                device.Foreground = p.Output is { IsBitPerfect: false } ? Look.Orange : Look.Secondary;
            }
            else
            {
                var b = m.Bridge.Status;
                format.Text = b is { State: BridgeState.Active, SampleRate: > 0 } ? Format.SampleRate(b.SampleRate) : "";
                device.Text = stray ?? (b is { State: BridgeState.Active } ? m.BridgeDevice ?? "Apple Music" : "Apple Music");
                device.Foreground = stray != null || b is { State: BridgeState.Failed } ? Look.Orange : Look.Secondary;
            }
        }
    }

    public SignalStatus()
    {
        key = Keys.Surface(chip.View, () => { }, L.T("訊號路徑"), 7);
        key.Click += (_, _) => App.Window.Panels.Toggle(new(key, 7, true, L.T("訊號路徑"), () =>
        {
            var copy = new Chip();
            if (App.Model.Player.Current is { } item) copy.Update(item);
            return (copy.View, copy.Lines);
        }, SignalPath.Make));
        key.BarTip(L.T("訊號路徑"), radius: 7);
        Children.Add(key);
    }

    public void Update()
    {
        var item = App.Model.Player.Current;
        key.IsVisible = item != null;
        if (item != null) chip.Update(item);
    }
}

/// <summary>Every step from the file to the DAC, each from what the device reports and not from what was asked of it.</summary>
public static class SignalPath
{
    public static Panel Make()
    {
        var m = App.Model;
        var p = m.Player;
        var rows = new StackPanel { Spacing = 10, Width = 300, Margin = new(16) };
        void Head(string text, bool good, bool warns)
        {
            var brush = warns ? Look.Orange : good ? Look.Ink : Look.Secondary;
            rows.Children.Add(Ui.Row(7, Ui.Icon(warns ? Icons.WarningFill : good ? Icons.SealFill : Icons.Cloud, 16, brush), Ui.Text(text, 13, FontWeight.SemiBold, brush)).Margin(0, 0, 0, 2));
        }
        void Step(string title, string value, bool warns = false) => rows.Children.Add(Ui.Columns("74,*", Ui.Text(title, 12, brush: Look.Secondary).With(t => t.VerticalAlignment = VerticalAlignment.Top), Ui.Text(value, 12, brush: warns ? Look.Orange : Look.Ink, wraps: true)));

        if (p.Current is { Route: PlaybackRoute.Local } item)
        {
            var o = p.Output;
            var exact = o is { IsBitPerfect: true };
            Head(o == null ? L.T("準備中") : exact ? L.T("Bit-Perfect 獨佔輸出") : o.IsExclusive ? L.T("獨佔輸出，格式經過轉換") : L.T("共用模式，經過 Windows 混音"), exact, o != null && !exact);
            Step(L.T("音訊規格"), p.Source is { } s ? Format.Spec(s.SampleRate, s.Bits) : L.T("準備中"));
            Step(L.T("解碼"), item.Local?.CodecName ?? "PCM");
            if (o != null)
            {
                Step(L.T("輸出"), o.IsExclusive ? L.T("WASAPI 獨佔，{0}-bit 整數（{1}-bit 容器）", o.ValidBits, o.ContainerBits) : L.T("WASAPI 共用"), !o.IsExclusive);
                Step(L.T("DAC 格式"), Format.SampleRate(o.SampleRate) + (o.IsResampled ? L.T("，與歌曲不同") : ""), o.IsResampled);
                Step(L.T("系統混音"), o.IsExclusive ? L.T("已略過") : L.T("使用中"), !o.IsExclusive);
                Step(L.T("裝置"), o.Device);
                Step(L.T("緩衝"), $"{o.BufferMs:0.#} ms");
                if (o.Underruns > 0) Step(L.T("中斷"), L.T("{0} 次", o.Underruns), true);
            }
        }
        else
        {
            var b = m.Bridge.Status;
            var stray = m.StrayWarning;
            Head(b?.Text ?? L.T(ExclusiveBridge.IsInstalled ? "Apple Music 尚未連上 AMExclusive" : "Apple Music 經過 Windows 混音"), b?.State == BridgeState.Active, stray != null || b?.State == BridgeState.Failed || (b == null && !ExclusiveBridge.IsInstalled));
            if (b != null)
            {
                if (b.SampleRate > 0) Step(L.T("DAC 格式"), Format.SampleRate(b.SampleRate) + (b.Format.Length > 0 ? $"\n{b.Format}" : ""));
                Step(L.T("系統混音"), b.State == BridgeState.Active ? L.T("已略過") : L.T("使用中"), b.State != BridgeState.Active);
                if (m.BridgeDevice is { } name) Step(L.T("裝置"), stray ?? name, stray != null);
                if (b.BufferMs > 0) Step(L.T("緩衝"), $"{b.BufferMs} ms");
                if (b.State == BridgeState.Failed && b.Detail.Length > 0) Step(L.T("原因"), b.Detail, true);
            }
            else Step(L.T("系統混音"), L.T("使用中"), true);
        }
        return rows;
    }
}

public sealed class VolumeControl : Panel
{
    private readonly IconView icon = (IconView)Ui.Icon(Icons.LockFill, 14, Look.Secondary);
    private readonly MiniSlider slider = new() { Width = 78, VerticalAlignment = VerticalAlignment.Center };

    private readonly Border surface = new() { CornerRadius = new(8), Margin = new(-6, 0), Height = 28, Opacity = 0, IsHitTestVisible = false };

    public VolumeControl()
    {
        Background = Brushes.Transparent;
        Children.Add(surface);
        Children.Add(Ui.Row(6, new Panel { Width = 20, Children = { icon } }, slider));
        slider.Named(L.T("音量"));
        slider.Moved += v => { App.Model.SetSharedVolume(v); Update(); };
    }

    public void Update()
    {
        var m = App.Model;
        var item = m.Player.Current;
        // Without exclusive mode Windows mixes anyway, and only then may the volume be changed here.
        var free = item?.Route != PlaybackRoute.AppleMusic && !m.Output.IsExclusive;
        slider.IsEnabled = free;
        slider.Value = free ? m.Settings.SharedVolume is 0 ? 1 : m.Settings.SharedVolume : 1;
        icon.Data = !free ? Icons.LockFill : slider.Value < 0.005 ? Icons.SpeakerMuteFill : slider.Value < 0.34 ? Icons.Speaker0Fill : slider.Value < 0.67 ? Icons.Speaker1Fill : Icons.Speaker2Fill;
        this.BarTip(free ? $"{L.T("音量")} {slider.Value * 100:0}%" : item?.Route == PlaybackRoute.AppleMusic ? L.T("串流的音量請在 Apple Music 裡調整") : L.T("獨佔輸出不經過軟體音量，請用 DAC 或耳擴調整"), radius: 8);
        BarTips.Of(this)!.Lift = (brush, amount) => { surface.Background = brush; surface.Opacity = amount; };
    }
}

/// <summary>The panel in the middle: cover, song, progress and meters.</summary>
public sealed class Display : Border
{
    public const double PanelHeight = 80;
    private readonly CoverView art = new(PanelHeight, 0);
    private readonly Border hint;
    private readonly LateSpinner busy = new();
    private readonly SwapBox title = new(), subtitle = new();
    private readonly SwapDirection direction = new();
    private readonly Control empty = Ui.Icon(Icons.Note, 20, Look.Tertiary);
    private readonly Panel artSlot;
    private readonly StackPanel idle;
    private readonly TextBlock problem = Ui.Text("", 12, brush: Look.Secondary, wraps: true);
    private readonly Progress progress = new(20, false);
    private readonly StereoMeter meter = new(1);
    private readonly Grid content;

    public Display()
    {
        Height = PanelHeight;
        CornerRadius = new(11);
        ClipToBounds = true;
        Background = Look.InkAt(0.055);
        hint = new() { Background = new SolidColorBrush(Colors.Black, 0.46), Opacity = 0, IsHitTestVisible = false, Child = Ui.Icon(Icons.Expand, 18, Brushes.White), Transitions = [Ui.Fade(OpacityProperty, Motion.Hover)] };
        artSlot = Ui.Layers(art, busy, hint);
        content = Ui.Columns("Auto,*,Auto", artSlot, new StackPanel { Spacing = 3, Margin = new(14, 0), VerticalAlignment = VerticalAlignment.Center, Children = { title, subtitle, progress } }, meter.Margin(0, 0, 12));
        problem.TextAlignment = TextAlignment.Center;
        problem.MaxLines = 2;
        problem.TextTrimming = TextTrimming.CharacterEllipsis;
        idle = Ui.Column(6, empty, problem).With(c => { c.VerticalAlignment = VerticalAlignment.Center; c.Margin = new(14, 0); });
        Child = Ui.Layers(idle, content, new Border { CornerRadius = new(11), BorderThickness = new(1), BorderBrush = Look.Edge, IsHitTestVisible = false });
        PointerEntered += (_, _) =>
        {
            hint.Opacity = App.Model.Player.Current == null ? 0 : 1;
            // The large cover is read ahead, so that it takes off sharp.
            if (art.Shown is { } c && TopLevel.GetTopLevel(this) is { } top) _ = ArtworkStore.Load(c, PlayerPage.CoverRect(top.ClientSize).Width * top.RenderScaling);
        };
        PointerExited += (_, _) => hint.Opacity = 0;
        PointerPressed += (_, e) => { if (App.Model.Player.Current != null && e.GetCurrentPoint(this).Properties.IsLeftButtonPressed) { App.Window.FlyPlayer(true); e.Handled = true; } };
        this.Context(Menu);
        SizeChanged += (_, _) => Fit();
    }

    private void Fit() => meter.IsVisible = Bounds.Width >= 600 && !App.Model.Settings.NoVUMeter && App.Model.Player.Current != null && App.Model.Levels() != null;

    public static IEnumerable<Control> Menu()
    {
        var m = App.Model;
        if (m.Player.Current is { } item)
        {
            if (m.LocalAlbum(item) is { } a) yield return Menus.Item(L.T("前往本地專輯"), () => App.Nav.Open(new Destination.Album(a.Id)));
            if (m.MusicAlbum(item) is { } b) yield return Menus.Item(L.T("前往 Apple Music 專輯"), () => App.Nav.Open(new Destination.MusicAlbum(b.Id)));
            yield return Menus.Line;
            var pairing = Commands.Pairing(item).ToList();
            foreach (var c in pairing) yield return c;
            if (pairing.Count > 0) yield return Menus.Line;
        }
        var s = m.Settings;
        yield return Menus.Choice(L.T("顯示響度波形"), !s.NoWaveform, () => { s.NoWaveform = !s.NoWaveform; s.Save(); });
        yield return Menus.Choice(L.T("顯示 VU 錶"), !s.NoVUMeter, () => { s.NoVUMeter = !s.NoVUMeter; s.Save(); });
        yield return Menus.Sub(L.T("VU 錶基準"), VUZero.Choices.Select(v => Menus.Choice(VUZero.Title(v), s.VUZero == v, () => { s.VUZero = v; s.Save(); }))).With(x => x.IsEnabled = !s.NoVUMeter);
    }

    public void Update()
    {
        var m = App.Model;
        var item = m.Player.Current;
        problem.Text = m.Player.Message;
        problem.IsVisible = m.Player.Message != null;
        idle.IsVisible = item == null;
        content.IsVisible = item != null;
        Cursor = item == null ? null : new Cursor(StandardCursorType.Hand);
        direction.Follow(item == null ? null : m.Player.Index);
        busy.IsLoading = item != null && m.Player.Status == PlaybackStatus.Preparing;
        if (item == null) { title.Forget(); subtitle.Forget(); this.Tip(null); return; }
        art.Show(UI.Cover.Of(item));
        var favorite = m.IsFavorite(item);
        title.Show(item.Title, () =>
        {
            // The star sits beside the title without moving its centre off when the title is long.
            var star = Ui.Icon(Icons.StarFill, 12, Look.Secondary).Margin(0, 0, 5);
            star.Opacity = favorite ? 1 : 0;
            star.IsVisible = favorite;
            var row = new DockPanel { HorizontalAlignment = HorizontalAlignment.Center, Children = { star, Ui.Text(item.Title, 15, FontWeight.SemiBold) } };
            DockPanel.SetDock(star, Dock.Left);
            return row;
        }, direction.Sign, row => Star.Show((Control)((DockPanel)row).Children[0], favorite));
        var line = m.Player.Message ?? string.Join(" — ", new[] { item.Artist, item.Album }.Where(s => s.Length > 0));
        subtitle.Show(line, () => Ui.Text(line, 12, brush: Look.Secondary).At(HorizontalAlignment.Center), direction.Sign);
        progress.Update();
        meter.Reference = VUZero.Label(m.Settings.VUZero);
        Fit();
        meter.Wake();
        this.Tip(L.T("打開播放視窗（⌘L）").Replace("⌘", "Ctrl+"));
    }

    public CoverView Art => art;
    public bool HidesCover { set => artSlot.Opacity = value ? 0 : 1; }

    public void Tick() => progress.Tick();
}

/// <summary>The favourite star comes and goes with a short fade; the song itself does not change.</summary>
internal static class Star
{
    public static void Show(Control star, bool on)
    {
        if (on == (star.Opacity > 0.5)) return;
        star.Transitions = Hand.IsKeyboard ? null : [Ui.Fade(Visual.OpacityProperty, Motion.Ms(200))];
        if (on) star.IsVisible = true;
        star.Opacity = on ? 1 : 0;
        if (!on) Avalonia.Threading.DispatcherTimer.RunOnce(() => { if (star.Opacity == 0) star.IsVisible = false; }, Motion.Ms(200));
    }
}

public static class VUZero
{
    public static readonly double[] Choices = [0, -18, -14, -10];
    public static string Title(double v) => v switch { 0 => L.T("依歌曲校準"), -18 => L.T("固定 {0}（錄音室標準）", "-18 dBFS"), -10 => L.T("固定 {0}（大聲母帶）", "-10 dBFS"), _ => L.T("固定 {0}", $"{v:0} dBFS") };
    public static string? Label(double v) => v == 0 ? null : $"0 VU = {v:0} dBFS";
}

/// <summary>Controls, panel and status in one line. The panel stays in the middle of the window until its neighbours need the room.</summary>
public sealed class NowPlayingBar : Panel
{
    public const double BarHeight = 96;
    /// <summary>The caption buttons lie over the upper right corner, so what is there sits a little lower.</summary>
    private const double Lowered = 13;
    private readonly Transport transport = new(false);
    private readonly Display display = new();
    private readonly SignalStatus status = new();
    private readonly VolumeControl volume = new();
    private readonly Key queue, sidebar;
    private readonly Control left, right;
    private readonly Track glide = new(1);
    private readonly Frames gliding;
    private Box glideFrom, glideTo;
    private (double Window, double Right, double X, double Width)? placed;

    public NowPlayingBar()
    {
        gliding = new(this, dt => { var moving = glide.Step(dt); InvalidateArrange(); return moving; });
        Height = BarHeight;
        Background = Brushes.Transparent;
        sidebar = Keys.Round(Icons.Sidebar, 28, 17, () => App.Window.ShowsSidebar = !App.Window.ShowsSidebar, L.T("隱藏側邊欄"), brush: Look.Secondary);
        queue = Keys.Round(Icons.Queue, 28, 17, () => App.Window.ShowsQueue = !App.Window.ShowsQueue, L.T("待播清單")).BarTip(L.T("待播清單"), "Ctrl+Alt+U");
        left = Ui.Row(12, sidebar, transport);
        right = Ui.Row(12, status, Ui.Line(true).With(l => l.Height = 24), volume, queue);
        Children.AddRange([left, display, right]);
    }

    protected override Size MeasureOverride(Size available)
    {
        left.Measure(Size.Infinity);
        right.Measure(Size.Infinity);
        display.Measure(new(Place(available.Width).Width, Display.PanelHeight));
        return new(available.Width, BarHeight);
    }

    private (double X, double Width) Place(double width)
    {
        const double pad = 14, gap = 18;
        double l = pad + left.DesiredSize.Width + gap, r = pad + right.DesiredSize.Width + gap;
        var w = Math.Clamp(width - l - r, 0, 1080);
        return (Math.Clamp((width - w) / 2, l, Math.Max(l, width - r - w)), w);
    }

    protected override Size ArrangeOverride(Size final)
    {
        left.Arrange(new(14, 0, left.DesiredSize.Width, BarHeight));
        var (x, w) = Place(final.Width);
        // Only for the right side changing by itself; a resized window or a moving side panel is followed directly.
        if (placed is { } was && was.Window == final.Width && was.Right != right.DesiredSize.Width && !Motion.Reduced && !Hand.IsKeyboard)
        {
            var at = glide.IsMoving ? Box.Mix(glideFrom, glideTo, glide.Value) : new(was.X, 0, was.Width, 0);
            (glideFrom, glideTo) = (at, new(x, 0, w, 0));
            glide.Set(0);
            glide.To(1, Curve.EaseOut, 0.2);
            gliding.Wake();
        }
        else if (placed is { } same && same.Window != final.Width) glide.Set(1);
        placed = (final.Width, right.DesiredSize.Width, x, w);
        if (glide.IsMoving) { var g = Box.Mix(glideFrom, glideTo, glide.Value); (x, w) = (g.X, g.Width); }
        display.Arrange(new(x, (BarHeight - Display.PanelHeight) / 2, w, Display.PanelHeight));
        right.Arrange(new(final.Width - 14 - right.DesiredSize.Width, Lowered, right.DesiredSize.Width, BarHeight));
        return final;
    }

    public void Update()
    {
        transport.Update();
        display.Update();
        status.Update();
        volume.Update();
        queue.Resting = App.Window.ShowsQueue ? 0.08 : 0;
        sidebar.BarTip(L.T(App.Window.ShowsSidebar ? "隱藏側邊欄" : "顯示側邊欄"), "Ctrl+B");
    }

    public CoverView Cover => display.Art;
    public bool HidesCover { set => display.HidesCover = value; }
    public Box CoverBox(Visual relativeTo) => display.Art.TranslatePoint(default, relativeTo) is { } p && display.Art.Bounds.Width > 0 ? new(p.X, p.Y, display.Art.Bounds.Width, display.Art.Bounds.Height) : default;

    public void Tick() => display.Tick();
}
