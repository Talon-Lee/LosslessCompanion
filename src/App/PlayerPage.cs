using Avalonia.Animation;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Media.Transformation;
using Avalonia.Threading;
using LosslessCompanion.Interface;

namespace LosslessCompanion.UI;

/// <summary>The whole window for the song that plays.</summary>
public sealed class PlayerPage : Panel
{
    private readonly BackdropView backdrop = new(true);
    private readonly CoverView art = new(520, 14);
    private readonly SwapBox title = new(), artist = new(), album = new(), specs = new(), message = new();
    private readonly SwapDirection direction = new();
    private readonly StereoMeter meter;
    private readonly Progress progress = new(40, true);
    private readonly Transport transport = new(true);
    private readonly Control info;
    private readonly Border shadow;
    private readonly Key spec;
    private string chipKey = "", tintKey = "";
    private List<(string Text, IBrush? Dot)> chipList = [];
    private Color? tint;
    private const double InfoWidth = 400, Space = 56;

    public PlayerPage()
    {
        Background = Look.Backdrop;
        meter = new((InfoWidth - 0.01) / (StereoMeter.FaceWidth * 2 + StereoMeter.Gap));
        spec = Keys.Surface(specs, () => { }, L.T("訊號路徑"), 15);
        spec.HorizontalAlignment = HorizontalAlignment.Left;
        spec.Click += (_, _) => App.Window.Panels.Toggle(new(spec, 15, false, L.T("訊號路徑"), () =>
        {
            var row = ChipRow();
            return (row, row.Children.ToList());
        }, SignalPath.Make));
        ToolTip.SetTip(spec, L.T("訊號路徑"));
        artist.Margin = new(0, 4, 0, 0);
        info = Ui.Column(0, title, artist, album.Margin(0, 2), spec.Margin(-6, 8, -6, 8), meter.Margin(0, 20), progress.Margin(0, 22), transport.Margin(0, 14), message.Margin(0, 12))
            .With(p => { p.Width = InfoWidth; p.VerticalAlignment = VerticalAlignment.Center; });
        shadow = new() { CornerRadius = new(14), BoxShadow = BoxShadows.Parse("0 18 60 0 #44000000"), Child = art, VerticalAlignment = VerticalAlignment.Center };
        var close = Keys.Round(Icons.ChevronDown, 32, 16, () => App.Window.FlyPlayer(false), L.T("關閉播放視窗"), 0.08).BarTip(L.T("回到音樂庫"), "Esc").At(HorizontalAlignment.Right, VerticalAlignment.Top).Margin(0, 44, 16);
        var drag = new Panel { Height = 40, VerticalAlignment = VerticalAlignment.Top, Background = Brushes.Transparent };
        Avalonia.Controls.Chrome.WindowDecorationProperties.SetElementRole(drag, WindowDecorationsElementRole.TitleBar);
        Children.AddRange([backdrop, drag, Ui.Row(Space, shadow, info).At(HorizontalAlignment.Center), close]);
        SizeChanged += (_, e) => art.Resize(CoverRect(e.NewSize).Width);
        this.Context(Display.Menu);
    }

    /// <summary>Where the cover rests on a page of this size. The flight needs it before the page is laid out.</summary>
    public static Box CoverRect(Size page)
    {
        var side = Math.Clamp(Math.Min(page.Width - InfoWidth - Space - 96, page.Height - 120), 160, 600);
        return new((page.Width - side - Space - InfoWidth) / 2, (page.Height - side) / 2, side, side);
    }

    public CoverView Cover => art;
    public Box CoverBox(Size page) { art.Resize(CoverRect(page).Width); return CoverRect(page); }
    public bool HidesCover { set => shadow.Opacity = value ? 0 : 1; }
    /// <summary>Tips and the panel on this page carry the colour of the cover.</summary>
    public Lifted Lifted => tint is { } t ? Lifted.Over(t) : Lifted.Standard;

    public void Update()
    {
        var m = App.Model;
        if (m.Player.Current is not { } item) { if (App.Window.ShowsPlayer) App.Window.ShowsPlayer = false; return; }
        var c = UI.Cover.Of(item);
        art.Show(c);
        backdrop.Show(c);
        Tint(c);
        direction.Follow(m.Player.Index);
        var favorite = m.IsFavorite(item);
        title.Show(item.Title, () =>
        {
            var text = Ui.Text(item.Title, 30, FontWeight.Bold, wraps: true);
            text.MaxLines = 2;
            text.TextTrimming = TextTrimming.CharacterEllipsis;
            var star = Ui.Icon(Icons.StarFill, 18, Look.Secondary).Margin(0, 6, 10);
            star.Opacity = favorite ? 1 : 0;
            star.IsVisible = favorite;
            var name = new DockPanel { Children = { star, text } };
            DockPanel.SetDock(star, Dock.Left);
            return name;
        }, direction.Sign, name => Star.Show((Control)((DockPanel)name).Children[0], favorite));
        artist.Show(item.Artist, () => new ArtistLink(15, FontWeight.Medium) { Text = item.Artist, Foreground = Look.Secondary }, direction.Sign);
        album.Show(item.Album, () => Ui.Text(item.Album, 13, brush: Look.Secondary), direction.Sign);
        var said = m.Player.Message ?? "";
        message.IsVisible = said.Length > 0;
        message.Show(said, () => Ui.Text(said, 12, brush: Look.Secondary, wraps: true));
        meter.IsVisible = !m.Settings.NoVUMeter && m.Levels() != null;
        meter.Reference = VUZero.Label(m.Settings.VUZero);
        transport.Update();
        progress.Update();
        meter.Wake();
        Chips(item);
    }

    private async void Tint(Cover c)
    {
        if (tintKey == c.Key) return;
        tintKey = c.Key;
        var bitmap = ArtworkStore.Borrow(c) ?? await ArtworkStore.Load(c, 200);
        if (tintKey == c.Key) tint = bitmap == null ? null : Lifted.Tint(bitmap);
    }

    private PlaybackRoute route;

    private StackPanel ChipRow()
    {
        var row = Ui.Row(6, Tags.Route(route));
        row.Margin = new(6);
        foreach (var (text, dot) in chipList) row.Children.Add(Tags.Chip(text, dot == null ? null : Tags.Dot(dot)));
        return row;
    }

    private void Chips(QueueItem item)
    {
        var m = App.Model;
        var list = new List<(string Text, IBrush? Dot)>();
        if (item.Route == PlaybackRoute.Local)
        {
            if (m.Player.Source is { } s) { list.Add((Format.SampleRate(s.SampleRate), null)); list.Add(($"{s.Bits}-bit", null)); }
            if (item.Local != null) list.Add((item.Local.CodecName, null));
            if (m.Player.Output is { } o) list.Add(o.IsBitPerfect ? (L.T("整數直通"), Look.Accent) : o.IsExclusive ? (L.T("格式經過轉換"), Look.Orange) : (L.T("系統混音"), Look.Orange));
        }
        else if (m.Bridge.Status is { State: BridgeState.Active } b)
        {
            if (b.SampleRate > 0) list.Add((Format.SampleRate(b.SampleRate), null));
            list.Add((L.T("獨佔輸出"), Look.Accent));
        }
        var key = item.Route + string.Join('|', list.Select(x => x.Text));
        (route, chipList, chipKey) = (item.Route, list, key);
        specs.Show(key, ChipRow);
    }

    public void Tick() => progress.Tick();
}
