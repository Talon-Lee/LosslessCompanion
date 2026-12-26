using Avalonia.Animation;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Media.Transformation;
using Avalonia.Threading;

namespace LosslessCompanion.UI;

/// <summary>One surface that slides from choice to choice while the light on it follows a little later.</summary>
public sealed class SelectionLight : Panel
{
    private readonly Border surface = new() { CornerRadius = new(Look.SelectionRadius), Background = Look.Selection };
    private readonly Border light = new() { CornerRadius = new(Look.SelectionRadius) };
    private double y = double.NaN;

    public SelectionLight()
    {
        IsHitTestVisible = false;
        VerticalAlignment = VerticalAlignment.Top;
        Height = Look.SelectionHeight;
        Margin = new(Look.SelectionInset, 0);
        light.Background = new RadialGradientBrush
        {
            Center = new(0.5, 0, RelativeUnit.Relative), GradientOrigin = new(0.5, 0, RelativeUnit.Relative), RadiusX = new(0.5, RelativeUnit.Relative), RadiusY = new(1.1, RelativeUnit.Relative),
            GradientStops = { new(Color.FromArgb(26, 255, 255, 255), 0), new(Color.FromArgb(0, 255, 255, 255), 1) },
        };
        ClipToBounds = false;
        Children.Add(surface);
        Children.Add(light);
        Opacity = 0;
    }

    public void MoveTo(double? to, bool slides)
    {
        if (to is not { } at) { Opacity = 0; y = double.NaN; return; }
        if (at == y) return;
        slides &= !double.IsNaN(y) && !Motion.Reduced;
        var place = TransformOperations.Parse(FormattableString.Invariant($"translateY({at}px)"));
        foreach (var (b, ms) in new[] { (surface, 340), (light, 460) })
        {
            b.Transitions = slides ? [new TransformOperationsTransition { Property = RenderTransformProperty, Duration = Motion.Ms(ms), Easing = Motion.Settle }] : null;
            b.RenderTransform = place;
        }
        y = at;
        Opacity = 1;
    }
}

public sealed class Sidebar : Panel
{
    private sealed record Item(Destination To, Control Row, TextBlock Label, IconView Icon, TextBlock? Count);
    private readonly List<Item> items = [];
    private readonly StackPanel rows = new();
    private readonly SelectionLight light = new();
    private readonly TextBlock status = Ui.Digits("", 11);
    private readonly SearchField search;
    private readonly Key back;
    private readonly Item settings;
    private string signature = "";
    private Destination? shown;
    private Destination before = new Destination.Section(Place.Home);

    public Sidebar()
    {
        Background = Look.Sidebar;
        search = new(L.T("搜尋"), Search);
        back = Keys.Round(Icons.ChevronLeft, 28, 15, App.Nav.Back, L.T("返回"), brush: Look.Secondary).Tip(L.Hint(L.T("返回"), "Alt+←"));
        settings = Row(new Destination.Section(Place.Settings), L.T("設定"), Icons.Settings);
        settings.Row.Margin = new(Look.SelectionInset, 0);
        var top = new Panel { Height = 44, Background = Brushes.Transparent, Children = { Ui.Row(4, back, Ui.Text("Lossless Companion", 12, FontWeight.Medium, Look.Secondary)).Margin(10, 6, 0) } };
        Avalonia.Controls.Chrome.WindowDecorationProperties.SetElementRole(top, WindowDecorationsElementRole.TitleBar);
        Avalonia.Controls.Chrome.WindowDecorationProperties.SetElementRole(back, WindowDecorationsElementRole.User);
        Children.Add(Ui.Rows("Auto,Auto,*,Auto", top, search.Margin(8, 2, 8, 8),
            new ScrollViewer { Content = Ui.Layers(light, rows), HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, Padding = new(0, 2, 0, 12) },
            Ui.Column(2, settings.Row, status.Margin(18, 2, 12, 12)).Margin(0, 6)));
        rows.LayoutUpdated += (_, _) => Light(false);
    }

    private Item Row(Destination to, string name, string icon, Func<IEnumerable<Control>>? menu = null, bool counts = false)
    {
        var i = (IconView)Ui.Icon(icon, 18, Look.Secondary);
        var label = Ui.Text(name, 13, brush: Look.Secondary);
        var count = counts ? Ui.Digits("", 11) : null;
        var k = new Key(Ui.Columns("20,8,*,Auto", i, null, label, count).Margin(10, 0, 10), Look.SelectionRadius, scale: 1) { Height = Look.SelectionHeight, Margin = new(Look.SelectionInset, 2) };
        k.Named(name);
        k.Click += (_, _) => { if (search.Text.Length > 0) search.Text = ""; App.Nav.Go(to); };
        if (menu != null) k.Context(menu);
        return new(to, k, label, i, count);
    }

    private static TextBlock Section(string text) => Ui.Text(text, 11, FontWeight.SemiBold, Look.Secondary);

    public void Refresh()
    {
        var m = App.Model;
        back.IsEnabled = App.Nav.CanGoBack;
        status.Text = m.IsScanning ? L.T("正在掃描本地音檔") + (m.ScanProgress.Total > 0 ? $" {Format.Count(m.ScanProgress.Done)} / {Format.Count(m.ScanProgress.Total)}" : "")
            : m.MusicSync == SyncState.Working ? L.T("正在同步 Apple Music") : L.T("{0} 首本地音檔", Format.Count(m.Library.Tracks.Count));
        status.Tip(m.MusicProblem);
        var now = string.Join('|', m.Folders.Playlists.Select(p => p.Id + p.Name)) + "\n" + string.Join('|', m.Music.Playlists.Select(p => p.Id + p.Name)) + L.IsEnglish;
        if (now != signature)
        {
            signature = now;
            items.Clear();
            rows.Children.Clear();
            void Add(Item i) { items.Add(i); rows.Children.Add(i.Row); }
            Add(Row(new Destination.Section(Place.Home), L.T("首頁"), Icons.Home));
            var add = Keys.Round(Icons.Add, 24, 13, () => _ = Dialogs.AddFolderPlaylist(), L.T("把資料夾加入成播放列表"), brush: Look.Secondary);
            rows.Children.Add(Ui.Columns("*,Auto", Section(L.T("本地音樂庫")), add).Margin(18, 14, 10, 2));
            foreach (var (place, name, icon, counts) in new[]
            {
                (Place.Recent, "最近加入", Icons.Clock, false), (Place.Artists, "歌手", Icons.Mic, false), (Place.Albums, "專輯", Icons.Album, false), (Place.Songs, "歌曲", Icons.Note, false), (Place.Genres, "類型", Icons.Guitar, false),
                (Place.Composers, "作曲者", Icons.Notes, false), (Place.Compilations, "合輯", Icons.People, false), (Place.Unmatched, "未匹配曲目／專輯", Icons.Question, true), (Place.LocalOnly, "僅本地", Icons.Drive, true),
            }) Add(Row(new Destination.Section(place), L.T(name), icon, counts: counts));
            foreach (var p in m.Folders.Playlists) Add(Row(new Destination.Folder(p.Id), p.Name, Icons.Folder, () => FolderPage.Actions(p)));
            rows.Children.Add(Section("Apple Music").Margin(18, 16, 10, 5));
            Add(Row(new Destination.Section(Place.MusicRecent), L.T("最近加入"), Icons.Clock));
            foreach (var p in m.Music.Playlists) Add(Row(new Destination.Playlist(p.Id), p.Name, p.IsSmart ? Icons.Settings : Icons.PlaylistIcon));
        }
        void Count(Place p, int n) { var i = items.FirstOrDefault(i => i.To == new Destination.Section(p)); if (i?.Count != null) i.Count.Text = n > 0 ? Format.Count(n) : ""; }
        Count(Place.Unmatched, m.HasMusicLibrary ? m.Index.UnmatchedTracks.Count - m.Index.Duplicates.Count : 0);
        Count(Place.LocalOnly, m.Index.LocalOnlyTracks.Count);
        var slides = shown != null && !Equals(shown, App.Nav.Root);
        shown = App.Nav.Root;
        foreach (var i in items.Append(settings))
        {
            var on = Equals(i.To, shown);
            i.Label.Foreground = i.Icon.Fill = on ? Look.Ink : Look.Secondary;
            i.Label.FontWeight = on ? FontWeight.Medium : FontWeight.Normal;
        }
        ((Key)settings.Row).Resting = Equals(settings.To, shown) ? 0.12 : 0;
        Light(slides);
    }

    private void Light(bool slides)
    {
        var row = items.FirstOrDefault(i => Equals(i.To, shown))?.Row;
        if (row != null && row.Bounds.Height <= 0) return;
        light.MoveTo(row?.Bounds.Y, slides);
    }

    private void Search(string text)
    {
        if (text.Trim().Length == 0) { if (App.Nav.Root is Destination.Search) App.Nav.Go(before); return; }
        if (App.Nav.Root is Destination.Search)
        {
            while (App.Nav.CanGoBack) App.Nav.Back();
            ((SearchPage)App.Nav.Top).SetQuery(text);
            return;
        }
        before = App.Nav.Root;
        App.Nav.Go(new Destination.Search(text));
        search.Box.Focus();
    }

    public void FocusSearch() { search.Box.Focus(); search.Box.SelectAll(); }
}

public sealed class QueueRow : Panel
{
    private readonly Border fill = new() { CornerRadius = new(Look.SelectionRadius) };
    private readonly ArtworkView art = new(36, Look.SmallArtworkRadius);
    private readonly Border veil;
    private readonly PlayingBars bars = new() { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock title = Ui.Text("", 13), artist = Ui.Text("", 12, brush: Look.Secondary);
    private readonly Control star = Ui.Icon(Icons.StarFill, 12, Look.Secondary);
    private readonly Panel route = new();
    private readonly Key remove;
    public int Index { get; private set; }
    private bool isCurrent, isPast;
    public Action<QueueRow>? Removed;

    public QueueRow()
    {
        Height = 48;
        Background = Brushes.Transparent;
        Margin = new(8, 0);
        veil = new() { CornerRadius = new(Look.SmallArtworkRadius), Background = new SolidColorBrush(Colors.Black, 0.46), Child = bars, Width = 36, Height = 36 };
        remove = Keys.Round(Icons.Dismiss, 28, 13, () => Removed?.Invoke(this), L.T("從待播清單移除"), brush: Look.Secondary);
        remove.Opacity = 0;
        remove.IsHitTestVisible = false;
        Children.Add(fill);
        Children.Add(Ui.Columns("Auto,9,*,6,Auto", Ui.Layers(art, veil), null, Ui.Column(0, title, artist).With(s => s.VerticalAlignment = VerticalAlignment.Center), null, Ui.Layers(Ui.Row(6, route, star).At(HorizontalAlignment.Right), remove)).Margin(8, 0, 8));
        PointerEntered += (_, _) => Paint();
        PointerExited += (_, _) => Paint();
        this.Context(() => App.Model.Player.Queue.ElementAtOrDefault(Index) is { } i ? Menu(i) : []);
    }

    private IEnumerable<Control> Menu(QueueItem i)
    {
        var m = App.Model;
        if (m.LocalAlbum(i) is { } a) yield return Menus.Item(L.T("前往本地專輯"), () => App.Nav.Open(new Destination.Album(a.Id)));
        if (m.MusicAlbum(i) is { } b) yield return Menus.Item(L.T("前往 Apple Music 專輯"), () => App.Nav.Open(new Destination.MusicAlbum(b.Id)));
        yield return Menus.Line;
        if (!isCurrent) yield return Menus.Item(L.T("從待播清單移除"), () => Removed?.Invoke(this));
    }

    public void Show(int index, QueueItem i, int current)
    {
        Index = index;
        (isCurrent, isPast) = (index == current, index < current);
        art.Show(Cover.Of(i));
        title.Text = i.Title;
        artist.Text = i.Artist;
        title.FontWeight = isCurrent ? FontWeight.SemiBold : FontWeight.Medium;
        star.IsVisible = App.Model.IsFavorite(i);
        route.Children.Clear();
        if (i.Route == PlaybackRoute.AppleMusic) route.Children.Add(Tags.Route(i.Route));
        veil.IsVisible = isCurrent;
        bars.Moves = isCurrent && App.Model.Player.Status == PlaybackStatus.Playing;
        this.Named($"{i.Title}, {i.Artist}");
        Paint();
    }

    private void Paint()
    {
        fill.Background = isCurrent ? Look.InkAt(0.05) : IsPointerOver ? Look.InkAt(0.07) : null;
        Children[1].Opacity = isPast ? 0.6 : 1;
        var shows = IsPointerOver && !isCurrent;
        remove.Opacity = shows ? 1 : 0;
        remove.IsHitTestVisible = shows;
        route.Opacity = star.Opacity = shows ? 0 : 1;
    }
}

public sealed class QueuePanel : Panel
{
    private readonly LazyGrid<QueueRow> past, next;
    private readonly QueueRow now;
    private readonly Control pastHead, nowHead, nextHead, empty;
    private readonly ScrollViewer scroll;
    private readonly Panel head = new() { Height = 54 };
    private readonly Border mark;
    private List<QueueItem>? undo;
    private DispatcherTimer? undoTimer;
    private int from = -1, to = -1;
    private Point pressed;
    private bool isDragging;
    private int headState = -1;
    private static Player P => App.Model.Player;

    public QueuePanel()
    {
        Background = Look.Background;
        LazyGrid<QueueRow> Rows(Func<int> offset) => new(() => { var r = new QueueRow { Removed = r => P.Remove(r.Index) }; Wire(r); return r; }, (r, i) => { var at = offset() + i; if (at < P.Queue.Count) r.Show(at, P.Queue[at], P.Index); }) { CellHeight = 48 };
        past = Rows(() => 0);
        next = Rows(() => P.Index + 1);
        now = new();
        Control Head(string t) => Ui.Text(L.T(t), 11, FontWeight.SemiBold, Look.Secondary).Margin(16, 12, 16, 5);
        (pastHead, nowHead, nextHead) = (Head("已播放"), Head("正在播放"), Head("接下來"));
        mark = new() { Height = 2, CornerRadius = new(1), Background = Look.Accent, Margin = new(16, 0), VerticalAlignment = VerticalAlignment.Top, IsVisible = false, IsHitTestVisible = false };
        empty = Ui.Text(L.T("目前沒有歌曲"), 13, brush: Look.Secondary).At(HorizontalAlignment.Center, VerticalAlignment.Top).Margin(0, 60);
        scroll = new() { Content = Ui.Layers(Ui.Column(0, pastHead, past, nowHead, now, nextHead, next).Margin(0, 0, 0, 16), mark), HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        Children.Add(Ui.Rows("Auto,*", head, Ui.Layers(scroll, empty)));
    }

    /// <summary>Double click plays; pressing and moving takes a song along.</summary>
    private void Wire(QueueRow r)
    {
        r.PointerPressed += (_, e) =>
        {
            if (!e.GetCurrentPoint(r).Properties.IsLeftButtonPressed) return;
            if (e.ClickCount == 2) { P.Jump(r.Index); from = -1; return; }
            (from, pressed, isDragging) = (r.Index > P.Index ? r.Index : -1, e.GetPosition(this), false);
            if (from >= 0) e.Pointer.Capture(r);
        };
        r.PointerMoved += (_, e) =>
        {
            if (from < 0) return;
            var p = e.GetPosition(this);
            if (!isDragging && Math.Abs(p.Y - pressed.Y) < 5) return;
            isDragging = true;
            var y = e.GetPosition(next).Y;
            var slot = Math.Clamp((int)Math.Round(y / 48), 0, next.Count);
            to = P.Index + 1 + slot;
            mark.IsVisible = true;
            mark.Margin = new(16, (next.TranslatePoint(new(0, slot * 48), (Visual)scroll.Content!)?.Y ?? 0) - 1, 16, 0);
            var inView = e.GetPosition(scroll).Y;
            if (inView < 40) scroll.Offset -= new Vector(0, 14); else if (inView > scroll.Bounds.Height - 40) scroll.Offset += new Vector(0, 14);
        };
        r.PointerReleased += (_, e) => { e.Pointer.Capture(null); if (isDragging && from >= 0) P.MoveUpcoming(from, to > from ? to - 1 : to); Stop(); };
        r.PointerCaptureLost += (_, _) => Stop();
    }

    private void Stop() { from = -1; isDragging = false; mark.IsVisible = false; }

    public void Update()
    {
        var upcoming = P.Current == null ? 0 : P.Queue.Count - P.Index - 1;
        var before = Math.Max(0, P.Index);
        pastHead.IsVisible = before > 0;
        nowHead.IsVisible = now.IsVisible = P.Current != null;
        nextHead.IsVisible = upcoming > 0;
        empty.IsVisible = P.Current == null;
        if (P.Current is { } c) now.Show(P.Index, c, P.Index);
        past.Show(before);
        next.Show(upcoming);
        Header(undo != null ? 2 : upcoming > 0 ? 1 : 0);
    }

    private void Header(int state)
    {
        if (state == headState) return;
        headState = state;
        head.Children.Clear();
        var title = Ui.Text(state == 2 ? L.T("已清除 {0} 首", undo!.Count) : L.T("待播清單"), 15, FontWeight.SemiBold);
        var act = state switch { 1 => Keys.Quiet(L.T("清除待播"), null, Clear).Tip(L.T("清除接下來的 {0} 首，正在播放的歌不受影響", P.Queue.Count - P.Index - 1)), 2 => Keys.Quiet(L.T("復原"), null, Undo), _ => null };
        head.Children.Add(Ui.Columns("*,Auto", title, act).Margin(16, 0, 16));
    }

    private void Clear()
    {
        undo = P.Queue.Skip(P.Index + 1).ToList();
        undoTimer?.Stop();
        undoTimer = new() { Interval = TimeSpan.FromSeconds(8) };
        undoTimer.Tick += (_, _) => { undoTimer!.Stop(); undo = null; headState = -1; Update(); };
        undoTimer.Start();
        P.ClearUpcoming();
    }

    private void Undo()
    {
        var items = undo;
        undo = null;
        undoTimer?.Stop();
        if (items != null && P.Current != null) P.Enqueue(items);
        headState = -1;
        Update();
    }

    /// <summary>What has been played stays above, out of sight, when the panel opens.</summary>
    public void ShowCurrent() => Dispatcher.UIThread.Post(() => scroll.Offset = new(0, nowHead.Bounds.Y), DispatcherPriority.Loaded);
}

/// <summary>The whole window for the song that plays.</summary>
public sealed class PlayerPage : Panel
{
    private readonly BackdropView backdrop = new(true);
    private readonly ArtworkView art = new(520, 14);
    private readonly TextBlock title = Ui.Text("", 30, FontWeight.Bold, wraps: true), album = Ui.Text("", 13, brush: Look.Secondary);
    private readonly ArtistLink artist = new(15, FontWeight.Medium);
    private readonly Control star = Ui.Icon(Icons.StarFill, 18, Look.Secondary);
    private readonly WrapRow chips = new() { Spacing = 6, LineSpacing = 6 };
    private readonly StereoMeter meter;
    private readonly Progress progress = new(40, true);
    private readonly Transport transport = new(true);
    private readonly Control info;
    private readonly Border shadow;
    private string chipKey = "";
    private const double InfoWidth = 400, Space = 56;

    public PlayerPage()
    {
        Background = Look.Backdrop;
        meter = new((InfoWidth - 0.01) / (StereoMeter.FaceWidth * 2 + StereoMeter.Gap));
        title.MaxLines = 2;
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        var name = new DockPanel { Children = { star.Margin(0, 6, 10), title } };
        DockPanel.SetDock(star, Dock.Left);
        star.VerticalAlignment = VerticalAlignment.Center;
        artist.Foreground = Look.Secondary;
        info = Ui.Column(0, name, artist.Margin(0, 4), album.Margin(0, 2), chips.Margin(0, 14), meter.Margin(0, 20), progress.Margin(0, 22), transport.Margin(0, 14)).With(p => { p.Width = InfoWidth; p.VerticalAlignment = VerticalAlignment.Center; });
        shadow = new() { CornerRadius = new(14), BoxShadow = BoxShadows.Parse("0 18 60 0 #44000000"), Child = art, VerticalAlignment = VerticalAlignment.Center };
        var close = Keys.Round(Icons.ChevronDown, 32, 16, () => App.Window.ShowsPlayer = false, L.T("關閉播放視窗"), 0.08).Tip(L.T("回到音樂庫（Esc）")).At(HorizontalAlignment.Right, VerticalAlignment.Top).Margin(0, 44, 16);
        var drag = new Panel { Height = 40, VerticalAlignment = VerticalAlignment.Top, Background = Brushes.Transparent };
        Avalonia.Controls.Chrome.WindowDecorationProperties.SetElementRole(drag, WindowDecorationsElementRole.TitleBar);
        Children.AddRange([backdrop, drag, Ui.Row(Space, shadow, info).At(HorizontalAlignment.Center), close]);
        SizeChanged += (_, e) => art.Resize(Math.Clamp(Math.Min(e.NewSize.Width - InfoWidth - Space - 96, e.NewSize.Height - 120), 160, 600));
        this.Context(Display.Menu);
    }

    public void Update()
    {
        var m = App.Model;
        if (m.Player.Current is not { } item) { if (App.Window.ShowsPlayer) App.Window.ShowsPlayer = false; return; }
        var c = Cover.Of(item);
        art.Show(c);
        backdrop.Show(c);
        title.Text = item.Title;
        artist.Text = item.Artist;
        album.Text = m.Player.Message ?? item.Album;
        star.IsVisible = m.IsFavorite(item);
        meter.IsVisible = !m.Settings.NoVUMeter && m.Levels() != null;
        meter.Reference = VUZero.Label(m.Settings.VUZero);
        transport.Update();
        progress.Update();
        meter.Wake();
        Chips(item);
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
        if (key == chipKey) return;
        chipKey = key;
        chips.Children.Clear();
        chips.Children.Add(Tags.Route(item.Route));
        foreach (var (text, dot) in list) chips.Children.Add(Tags.Chip(text, dot == null ? null : Tags.Dot(dot)));
    }

    public void Tick() => progress.Tick();
}
