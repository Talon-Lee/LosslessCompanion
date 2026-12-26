using Avalonia.Controls.Shapes;
using Avalonia.Input;

namespace LosslessCompanion.UI;

/// <summary>Repeat, back, play and forward, in the sizes of the bar or of the player page.</summary>
public sealed class Transport : Panel
{
    private readonly Key repeat, previous, play, next;
    private readonly IconView repeatIcon, playIcon;
    private static Player P => App.Model.Player;

    public Transport(bool isLarge)
    {
        repeat = Keys.Round(Icons.RepeatAll, isLarge ? 36 : 28, isLarge ? 18 : 16, Cycle, L.T("重複播放"), brush: Look.Secondary);
        previous = Keys.Round(Icons.Previous, isLarge ? 44 : 32, isLarge ? 26 : 19, P.Previous, L.T("上一首")).Tip(L.Hint(L.T("上一首"), "Ctrl+←"));
        play = Keys.Round(Icons.Play, isLarge ? 58 : 40, isLarge ? 28 : 26, P.TogglePause, L.T("播放"), isLarge ? 0.08 : 0);
        next = Keys.Round(Icons.Next, isLarge ? 44 : 32, isLarge ? 26 : 19, P.Next, L.T("下一首")).Tip(L.Hint(L.T("下一首"), "Ctrl+→"));
        repeatIcon = Find(repeat);
        playIcon = Find(play);
        if (!isLarge) { Children.Add(Ui.Row(2, repeat, previous, play, next)); return; }
        var stop = Keys.Round(Icons.Stop, 36, 16, P.Stop, L.T("停止"), brush: Look.Secondary).Tip(L.T("停止並交還 DAC（⌘.）").Replace("⌘", "Ctrl+"));
        Children.Add(Ui.Columns("Auto,*,Auto", repeat, Ui.Row(12, previous, play, next).At(HorizontalAlignment.Center), stop));
    }

    private static IconView Find(Key k) => ((Panel)k.Content!).Children.OfType<IconView>().First();
    public static void Cycle() => P.Repeat = P.Repeat switch { RepeatMode.Off => RepeatMode.All, RepeatMode.All => RepeatMode.One, _ => RepeatMode.Off };

    public void Update()
    {
        var idle = P.Status == PlaybackStatus.Idle;
        repeat.Resting = P.Repeat == RepeatMode.Off ? 0 : 0.08;
        repeatIcon.Data = P.Repeat == RepeatMode.One ? Icons.RepeatOne : Icons.RepeatAll;
        repeatIcon.Fill = P.Repeat == RepeatMode.Off ? Look.Secondary : Look.Ink;
        repeat.Tip(L.Hint(L.T(P.Repeat switch { RepeatMode.Off => "重複：關閉", RepeatMode.All => "重複：全部", _ => "重複：單曲" }), "Ctrl+R"));
        previous.IsEnabled = !idle;
        play.IsEnabled = P.Status is PlaybackStatus.Playing or PlaybackStatus.Paused;
        next.IsEnabled = !idle && (P.Index + 1 < P.Queue.Count || P.Repeat == RepeatMode.All || P.Current?.IsAutoplay == true);
        var playing = P.Status == PlaybackStatus.Playing;
        playIcon.Data = playing ? Icons.Pause : Icons.Play;
        play.Named(L.T(playing ? "暫停" : "播放")).Tip(L.T(playing ? "暫停（空白鍵）" : "播放（空白鍵）"));
    }
}

/// <summary>Where the sound comes from and what the device was opened with. Opens the whole path.</summary>
public sealed class SignalStatus : Panel
{
    private readonly Ellipse dot = Tags.Dot(Look.Accent);
    private readonly TextBlock route = Ui.Text("", 11, FontWeight.SemiBold), format = Ui.Digits("", 11, Look.Ink, FontWeight.Medium), device = Ui.Text("", 11, brush: Look.Secondary);
    private readonly Key key;

    public SignalStatus()
    {
        device.MaxWidth = 190;
        key = Keys.Surface(Ui.Column(3, Ui.Row(5, dot, route, format), device).With(s => { s.Margin = new(8, 5); s.VerticalAlignment = VerticalAlignment.Center; }), () => { }, L.T("訊號路徑"), 7);
        key.Click += (_, _) => Menus.Popover(key, SignalPath.Make());
        key.Tip(L.T("訊號路徑"));
        Children.Add(key);
    }

    public void Update()
    {
        var m = App.Model;
        var p = m.Player;
        key.IsVisible = p.Current != null;
        if (p.Current is not { } item) return;
        var local = item.Route == PlaybackRoute.Local;
        (dot.Fill, dot.Stroke, dot.StrokeThickness) = (local ? Look.Accent : null, local ? null : Look.Secondary, local ? 0 : 1);
        route.Text = L.T(local ? "本地" : "串流");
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
            device.Text = b is { State: BridgeState.Active } ? b.Endpoint : "Apple Music";
            device.Foreground = b is { State: BridgeState.Failed } ? Look.Orange : Look.Secondary;
        }
    }
}

/// <summary>Every step from the file to the DAC, each from what the device reports and not from what was asked of it.</summary>
public static class SignalPath
{
    public static Control Make()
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
            Head(b?.Text ?? L.T(ExclusiveBridge.IsInstalled ? "Apple Music 尚未連上 AMExclusive" : "Apple Music 經過 Windows 混音"), b?.State == BridgeState.Active, b?.State == BridgeState.Failed || (b == null && !ExclusiveBridge.IsInstalled));
            if (b != null)
            {
                if (b.SampleRate > 0) Step(L.T("DAC 格式"), Format.SampleRate(b.SampleRate) + (b.Format.Length > 0 ? $"\n{b.Format}" : ""));
                Step(L.T("系統混音"), b.State == BridgeState.Active ? L.T("已略過") : L.T("使用中"), b.State != BridgeState.Active);
                if (b.Endpoint.Length > 0) Step(L.T("裝置"), b.Endpoint);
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

    public VolumeControl()
    {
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
        this.Tip(free ? $"{L.T("音量")} {slider.Value * 100:0}%" : item?.Route == PlaybackRoute.AppleMusic ? L.T("串流的音量請在 Apple Music 裡調整") : L.T("獨佔輸出不經過軟體音量，請用 DAC 或耳擴調整"));
    }
}

/// <summary>The panel in the middle: cover, song, progress and meters.</summary>
public sealed class Display : Border
{
    public const double PanelHeight = 80;
    private readonly ArtworkView art = new(PanelHeight, 0);
    private readonly Border hint, busy;
    private readonly TextBlock title = Ui.Text("", 15, FontWeight.SemiBold), subtitle = Ui.Text("", 12, brush: Look.Secondary);
    private readonly Control star = Ui.Icon(Icons.StarFill, 12, Look.Secondary), empty = Ui.Icon(Icons.Note, 20, Look.Tertiary);
    private readonly TextBlock problem = Ui.Text("", 12, brush: Look.Secondary, wraps: true);
    private readonly Progress progress = new(14, false);
    private readonly StereoMeter meter = new(1);
    private readonly Grid content;

    public Display()
    {
        Height = PanelHeight;
        CornerRadius = new(11);
        ClipToBounds = true;
        Background = Look.InkAt(0.055);
        hint = new() { Background = new SolidColorBrush(Colors.Black, 0.46), Opacity = 0, IsHitTestVisible = false, Child = Ui.Icon(Icons.Expand, 18, Brushes.White), Transitions = [Ui.Fade(OpacityProperty, Motion.Hover)] };
        busy = new() { Background = new SolidColorBrush(Colors.Black, 0.3), IsVisible = false, IsHitTestVisible = false, Child = new PlayingBars { Moves = true, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center } };
        title.HorizontalAlignment = subtitle.HorizontalAlignment = HorizontalAlignment.Center;
        // The star sits beside the title without moving its centre off when the title is long.
        var text = new DockPanel { HorizontalAlignment = HorizontalAlignment.Center, Children = { star, title } };
        DockPanel.SetDock(star, Dock.Left);
        content = Ui.Columns("Auto,*,Auto", Ui.Layers(art, busy, hint), new StackPanel { Spacing = 3, Margin = new(14, 0), VerticalAlignment = VerticalAlignment.Center, Children = { text, subtitle, progress } }, meter.Margin(0, 0, 12));
        problem.HorizontalAlignment = HorizontalAlignment.Center;
        problem.Margin = new(16, 0);
        Child = Ui.Layers(empty, problem, content, new Border { CornerRadius = new(11), BorderThickness = new(1), BorderBrush = Look.Edge, IsHitTestVisible = false });
        PointerEntered += (_, _) => hint.Opacity = App.Model.Player.Current == null ? 0 : 1;
        PointerExited += (_, _) => hint.Opacity = 0;
        PointerPressed += (_, e) => { if (App.Model.Player.Current != null && e.GetCurrentPoint(this).Properties.IsLeftButtonPressed) { App.Window.ShowsPlayer = true; e.Handled = true; } };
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
        problem.IsVisible = item == null && m.Player.Message != null;
        empty.IsVisible = item == null && m.Player.Message == null;
        content.IsVisible = item != null;
        Cursor = item == null ? null : new Cursor(StandardCursorType.Hand);
        if (item == null) { subtitle.Text = ""; this.Tip(null); return; }
        art.Show(Cover.Of(item));
        title.Text = item.Title;
        subtitle.Text = m.Player.Message ?? string.Join(" — ", new[] { item.Artist, item.Album }.Where(s => s.Length > 0));
        star.IsVisible = m.IsFavorite(item);
        star.Margin = new(0, 0, 5, 0);
        busy.IsVisible = m.Player.Status == PlaybackStatus.Preparing;
        progress.Update();
        meter.Reference = VUZero.Label(m.Settings.VUZero);
        Fit();
        meter.Wake();
        this.Tip(L.T("打開播放視窗（⌘L）").Replace("⌘", "Ctrl+"));
    }

    public void Tick() => progress.Tick();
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

    public NowPlayingBar()
    {
        Height = BarHeight;
        Background = Brushes.Transparent;
        sidebar = Keys.Round(Icons.Sidebar, 28, 17, () => App.Window.ShowsSidebar = !App.Window.ShowsSidebar, L.T("隱藏側邊欄"), brush: Look.Secondary);
        queue = Keys.Round(Icons.Queue, 28, 17, () => App.Window.ShowsQueue = !App.Window.ShowsQueue, L.T("待播清單")).Tip(L.Hint(L.T("待播清單"), "Ctrl+Alt+U"));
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
        sidebar.Tip(L.T(App.Window.ShowsSidebar ? "隱藏側邊欄" : "顯示側邊欄"));
    }

    public void Tick() => display.Tick();
}
