using Avalonia.Animation;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Shapes;
using Avalonia.Input;
using Avalonia.Interactivity;

namespace LosslessCompanion.UI;

/// <summary>A cover with a name and a line below. Play appears under the pointer.</summary>
public sealed class CoverCard : Panel
{
    private readonly Panel cover = new();
    private readonly TextBlock title = Ui.Text("", 13, FontWeight.Medium), subtitle = Ui.Text("", 12, brush: Look.Secondary);
    private readonly Key open, play;
    private readonly double side;
    private Control? picture;
    public Action? Open, Play;
    public Func<IEnumerable<Control>>? Menu;

    public CoverCard(double side = Look.CardSide)
    {
        this.side = side;
        Width = side;
        HorizontalAlignment = HorizontalAlignment.Left;
        cover.Width = cover.Height = side;
        title.HorizontalAlignment = subtitle.HorizontalAlignment = HorizontalAlignment.Left;
        open = new(Ui.Column(6, cover, title), Look.ArtworkRadius, scale: 0.98) { Focusable = true };
        // A card is its picture: no grey surface behind it.
        ((Panel)open.Content!).Children[1].IsVisible = false;
        open.Click += (_, _) => Open?.Invoke();
        play = new(Ui.Icon(Icons.Play, 15, Look.OnAccent).Margin(1), 16, surface: Look.Accent, tint: Look.OnAccent)
            { Width = 32, Height = 32, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top, Margin = new(8, side - 40, 0, 0), Opacity = 0, IsHitTestVisible = false, Focusable = false };
        play.Transitions = [Ui.Fade(OpacityProperty, Motion.Hover)];
        play.Click += (_, _) => Play?.Invoke();
        Children.Add(Ui.Column(2, open, subtitle));
        Children.Add(play);
        PointerEntered += (_, _) => Hover(true);
        PointerExited += (_, _) => Hover(false);
        this.Context(() => Menu?.Invoke() ?? []);
    }

    private void Hover(bool on) { play.Opacity = on && Play != null ? 1 : 0; play.IsHitTestVisible = on && Play != null; }

    private T Picture<T>(Func<T> make) where T : Control
    {
        if (picture is T known) return known;
        cover.Children.Clear();
        var p = make();
        cover.Children.Add(new Border { CornerRadius = new(Look.ArtworkRadius), BoxShadow = BoxShadows.Parse("0 3 12 0 #24000000"), Child = p });
        picture = p;
        return p;
    }

    public CoverCard Show(string name, string line, Cover c) { Picture(() => new ArtworkView(side, Look.ArtworkRadius)).Show(c); return Named(name, line); }
    public CoverCard Show(string name, string line, IReadOnlyList<Cover> covers) { Picture(() => new MosaicView(side, Look.ArtworkRadius)).Show(covers); return Named(name, line); }
    private CoverCard Named(string name, string line) { title.Text = name; subtitle.Text = line; open.Named(name + ", " + line); return this; }

    public CoverCard Show(AlbumGroup a)
    {
        Show(a.Title, a.Artist, Cover.Of(a.Representative));
        (Open, Play, Menu) = (() => App.Nav.Open(new Destination.Album(a.Id)), () => App.Model.Play(a.Tracks), () => Commands.Album(a));
        return this;
    }

    /// <param name="notesLocalFiles">On a local artist's page the artist says nothing new; that it is on disk too does.</param>
    public CoverCard Show(MusicAlbum a, bool notesLocalFiles = false)
    {
        Show(a.Title, notesLocalFiles && a.Entries.Any(e => App.Model.Match(e) != null) ? L.T("本地也有") : a.Artist, Cover.Of(a.Entries[0]));
        var songs = App.Model.Index.CompletedAlbums.GetValueOrDefault(a.Id) ?? a.Entries.Select(e => new AlbumSong(e, null)).ToList();
        (Open, Play) = (() => App.Nav.Open(new Destination.MusicAlbum(a.Id)), () => App.Model.Play(songs, null, a.Id));
        Menu = () => [Menus.Item(L.T("播放"), Play!), Menus.Item(L.T("循環播放專輯"), () => App.Model.Loop(songs, a.Id)), .. Commands.Queueing(() => App.Model.Items(songs, a.Id))];
        return this;
    }

    public CoverCard Show(MusicPlaylist p)
    {
        var c = App.Model.CoverageOf(p.Entries);
        Show(p.Name, c.Matched > 0 ? L.T("本地 {0} / {1} 首", c.Matched, c.Total) : L.T("{0} 首歌曲", c.Total), MosaicView.Covers(p.Entries));
        List<AlbumSong> Songs() => p.Entries.Select(e => new AlbumSong(e, null)).ToList();
        (Open, Play) = (() => App.Nav.Open(new Destination.Playlist(p.Id)), () => App.Model.Play(Songs(), null, p.Id));
        Menu = () => [Menus.Item(L.T("播放"), Play!), Menus.Item(L.T("隨機播放"), () => App.Model.Play(Songs(), null, p.Id, shuffled: true)), Menus.Line, .. Commands.Queueing(() => App.Model.Items(Songs(), p.Id))];
        return this;
    }
}

public static class Cards
{
    /// <summary>One line that scrolls sideways. A mouse wheel goes on scrolling the page.</summary>
    public static Control Strip(IEnumerable<Control> cards)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 22, Margin = new(0, 2, 0, 10) };
        foreach (var c in cards) row.Children.Add(c);
        var s = new ScrollViewer { Content = row, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled, ClipToBounds = false, Margin = new(-Look.PagePadding, 0), Padding = new(Look.PagePadding, 0) };
        s.AddHandler(InputElement.PointerWheelChangedEvent, (_, e) =>
        {
            if (e.Delta.X != 0 || e.KeyModifiers.HasFlag(KeyModifiers.Shift)) return;
            // The strip would swallow the wheel although it cannot move up or down.
            e.Handled = true;
            if (s.FindAncestorOfType2<ScrollViewer>() is { } page) page.Offset = new(0, Math.Clamp(page.Offset.Y - e.Delta.Y * 60, 0, Math.Max(0, page.Extent.Height - page.Viewport.Height)));
        }, RoutingStrategies.Tunnel);
        // For a mouse without a sideways wheel: a key at each end while the pointer is over the strip.
        Key Turn(string icon, string name, int way) => Keys.Round(icon, 32, 15, () => Slide(s, way * Math.Max(200, s.Viewport.Width - Look.CardSide)), name).With(k =>
        {
            k.HorizontalAlignment = way < 0 ? HorizontalAlignment.Left : HorizontalAlignment.Right;
            k.VerticalAlignment = VerticalAlignment.Top;
            k.Margin = new(-10, 2 + (Look.CardSide - 32) / 2, -10, 0);
            ((Panel)k.Content!).Children.Insert(0, new Border { CornerRadius = new(16), Background = Look.Lifted, BorderBrush = Look.Edge, BorderThickness = new(1) });
            k.Focusable = false;
            k.IsVisible = false;
        });
        Key back = Turn(Icons.ChevronLeft, L.T("往左捲動"), -1), on = Turn(Icons.ChevronRight, L.T("往右捲動"), 1);
        var all = Ui.Layers(s, back, on);
        all.Background = Brushes.Transparent;
        void Show()
        {
            back.IsVisible = all.IsPointerOver && s.Offset.X > 1;
            on.IsVisible = all.IsPointerOver && s.Offset.X < s.Extent.Width - s.Viewport.Width - 1;
        }
        all.PointerEntered += (_, _) => Show();
        all.PointerExited += (_, _) => Show();
        s.ScrollChanged += (_, _) => Show();
        return all;
    }

    private static readonly AttachedProperty<double> AtProperty = AvaloniaProperty.RegisterAttached<ScrollViewer, double>("At", typeof(Cards));
    static Cards() => AtProperty.Changed.AddClassHandler<ScrollViewer>((s, e) => s.Offset = new((double)e.NewValue!, 0));

    private static void Slide(ScrollViewer s, double by)
    {
        s.Transitions = null;
        s.SetValue(AtProperty, s.Offset.X);
        if (!Motion.Reduced) s.Transitions = [new DoubleTransition { Property = AtProperty, Duration = Motion.Panel, Easing = Motion.Settle }];
        s.SetValue(AtProperty, Math.Clamp(s.Offset.X + by, 0, Math.Max(0, s.Extent.Width - s.Viewport.Width)));
    }

    private static T? FindAncestorOfType2<T>(this Visual v) where T : class
    {
        for (var p = Avalonia.VisualTree.VisualExtensions.GetVisualParent(v); p != null; p = Avalonia.VisualTree.VisualExtensions.GetVisualParent(p)) if (p is T t) return t;
        return null;
    }

    public static LazyGrid<CoverCard> Grid(Action<CoverCard, int> bind) => new(() => new CoverCard(), bind) { MinCell = Look.CardSide, CellHeight = 212, Gap = 22, RowGap = 24 };
}

/// <summary>Cover, name, facts and actions at the head of an album, an artist or a playlist.</summary>
public sealed class DetailHeader : Panel
{
    private readonly Func<double, Control> cover;
    private readonly Control text;
    private readonly WrapRow actions;
    private readonly Control? accessory;
    private readonly Panel slot = new();
    private bool? compact;

    public DetailHeader(string title, Func<double, Control> cover, IEnumerable<Control?> details, IEnumerable<Control?> actions, Control? accessory = null)
    {
        this.cover = cover;
        this.accessory = accessory;
        var lines = new StackPanel { Spacing = 4, VerticalAlignment = VerticalAlignment.Bottom };
        lines.Children.Add(Ui.Text(title, 30, FontWeight.Bold, wraps: true).With(t => { t.MaxLines = 2; t.TextTrimming = TextTrimming.CharacterEllipsis; }));
        foreach (var d in details) if (d != null) lines.Children.Add(d);
        this.actions = WrapRow.Of(10, [.. actions]);
        this.actions.Margin = new(0, 12, 0, 0);
        lines.Children.Add(this.actions);
        text = lines;
        Children.Add(slot);
        Children.Add(text);
        if (accessory != null) Children.Add(accessory);
    }

    protected override Size MeasureOverride(Size available)
    {
        var small = available.Width < 620;
        if (compact != small)
        {
            compact = small;
            slot.Children.Clear();
            slot.Children.Add(cover(small ? Look.CompactCoverSide : Look.CoverSide));
            if (accessory != null) accessory.IsVisible = !small;
        }
        slot.Measure(Size.Infinity);
        accessory?.Measure(Size.Infinity);
        var side = slot.DesiredSize.Width;
        text.Measure(new(Math.Max(0, available.Width - side - 26 - (accessory == null || small ? 0 : accessory.DesiredSize.Width + 16)), double.PositiveInfinity));
        return new(available.Width, Math.Max(slot.DesiredSize.Height, text.DesiredSize.Height));
    }

    protected override Size ArrangeOverride(Size final)
    {
        var side = slot.DesiredSize.Width;
        var extra = accessory == null || compact == true ? 0 : accessory.DesiredSize.Width + 16;
        slot.Arrange(new(0, 0, side, slot.DesiredSize.Height));
        text.Arrange(new(side + 26, Math.Max(0, final.Height - text.DesiredSize.Height), Math.Max(0, final.Width - side - 26 - extra), text.DesiredSize.Height));
        accessory?.Arrange(compact == true ? default : new(final.Width - accessory.DesiredSize.Width, 0, accessory.DesiredSize.Width, accessory.DesiredSize.Height));
        return final;
    }

    public static Control Shadowed(Control c, double radius) => new Border { CornerRadius = new(radius), BoxShadow = BoxShadows.Parse("0 6 24 0 #38000000"), Child = c };
    public static TextBlock Line(string text, double size = 13, FontWeight weight = FontWeight.Normal) => Ui.Text(text, size, weight, Look.Secondary, true);
}

/// <summary>How much of a playlist is there without loss.</summary>
public sealed class CoverageRing : Decorator
{
    public static readonly StyledProperty<double> ShownProperty = AvaloniaProperty.Register<CoverageRing, double>("Shown");
    private readonly TextBlock percent = Ui.Digits("", 15, Look.Ink, FontWeight.SemiBold);
    private readonly Coverage coverage;

    public CoverageRing(Coverage c, string? title)
    {
        coverage = c;
        Width = Height = 96;
        percent.HorizontalAlignment = HorizontalAlignment.Center;
        var lines = new StackPanel { Spacing = 0, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };
        if (title != null) lines.Children.Add(Ui.Text(title, 10.5, FontWeight.Medium, Look.Secondary, wraps: true).With(t => { t.MaxWidth = 64; t.TextAlignment = TextAlignment.Center; }).At(HorizontalAlignment.Center));
        lines.Children.Add(percent);
        lines.Children.Add(Ui.Digits($"{Format.Count(c.Matched)} / {Format.Count(c.Total)}", 10.5).At(HorizontalAlignment.Center));
        Child = lines;
        this.Named($"{title ?? L.T("已配對")} {c.Matched} / {c.Total}");
        AttachedToVisualTree += (_, _) =>
        {
            Transitions = Motion.Reduced ? null : [new DoubleTransition { Property = ShownProperty, Duration = Motion.Ms(900), Easing = Motion.Out }];
            Avalonia.Threading.Dispatcher.UIThread.Post(() => SetValue(ShownProperty, c.Total == 0 ? 0 : (double)c.Matched / c.Total), Avalonia.Threading.DispatcherPriority.Loaded);
        };
    }

    protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs e)
    {
        base.OnPropertyChanged(e);
        if (e.Property != ShownProperty) return;
        var f = GetValue(ShownProperty);
        percent.Text = f * coverage.Total >= coverage.Matched - 0.01 ? $"{coverage.Percent}%" : $"{f * 100:0}%";
        InvalidateVisual();
    }

    public override void Render(DrawingContext c)
    {
        const double line = 6, r = 48 - line / 2;
        c.DrawEllipse(null, new Pen(Look.InkAt(0.1), line), new Point(48, 48), r, r);
        var f = GetValue(ShownProperty);
        if (f <= 0.001) return;
        var pen = new Pen(Look.Accent, line, lineCap: PenLineCap.Round);
        if (f >= 0.999) { c.DrawEllipse(null, pen, new Point(48, 48), r, r); return; }
        var a = f * Math.PI * 2;
        var g = new StreamGeometry();
        using (var o = g.Open()) { o.BeginFigure(new(48, 48 - r), false); o.ArcTo(new(48 + Math.Sin(a) * r, 48 - Math.Cos(a) * r), new(r, r), 0, f > 0.5, SweepDirection.Clockwise); }
        c.DrawGeometry(null, pen, g);
    }
}

/// <summary>A line for an artist, a genre or a composer.</summary>
public sealed class GroupRow : Panel
{
    private readonly ArtworkView art;
    private readonly TextBlock title = Ui.Text("", 13, FontWeight.Medium), detail = Ui.Text("", 12, brush: Look.Secondary);
    private readonly Key key;
    public Action? Open;

    public GroupRow(bool isRound)
    {
        art = new(40, isRound ? 20 : Look.SmallArtworkRadius);
        key = Keys.Surface(Ui.Columns("Auto,12,*,Auto", art, null, Ui.Column(1, title, detail).With(s => s.VerticalAlignment = VerticalAlignment.Center), Ui.Icon(Icons.ChevronRight, 13, Look.Tertiary)).Margin(10, 0, 14), () => Open?.Invoke(), "", Look.SelectionRadius);
        Children.Add(key);
    }

    public void Show(string name, string line, Cover c, Action open) { art.Show(c); title.Text = name; detail.Text = line; Open = open; key.Named(name); }
}

// MARK: Home

public sealed class HomePage : Page
{
    protected override void Refresh()
    {
        var m = Model;
        var parts = new List<Control?> { Title(L.T("首頁")) };
        if (m.Index.Albums.Count == 0 && !m.HasMusicLibrary)
        {
            parts.Add(m.IsLoading ? Ui.Empty(L.T("正在掃描本地音檔"), Icons.Drive) : Welcome());
            Fill([.. parts]);
            return;
        }
        if (m.Coverage.Matched > 0)
        {
            var rings = new WrapRow { Spacing = 28, LineSpacing = 16 };
            Control Ring(string name, Coverage c, Action open)
            {
                var k = Keys.Surface(Ui.Column(8, new CoverageRing(c, null), Ui.Text(name, 12, FontWeight.Medium).With(t => { t.MaxWidth = 110; t.HorizontalAlignment = HorizontalAlignment.Center; })).Margin(6, 6, 6, 6), open, name);
                return k;
            }
            rings.Children.Add(Ring(L.T("全部曲目"), m.Coverage, () => App.Nav.Go(new Destination.Section(Place.Unmatched))));
            foreach (var p in m.Music.Playlists) if (m.CoverageOf(p.Entries) is { Matched: > 0 } c) rings.Children.Add(Ring(p.Name, c, () => App.Nav.Open(new Destination.Playlist(p.Id))));
            parts.Add(Ui.Column(12, Heading(L.T("已配對曲目")), rings.Margin(-6)));
        }
        if (m.Music.Playlists.Count > 0) parts.Add(Ui.Column(12, Heading(L.T("你的 Apple Music 播放列表")), Cards.Strip(m.Music.Playlists.Select(p => new CoverCard().Show(p)))));
        if (m.Index.Recent.Count > 0)
        {
            var recent = m.Index.Recent.Take(14).ToList();
            var grid = Cards.Grid((c, i) => c.Show(recent[i]));
            grid.Show(recent.Count);
            parts.Add(Ui.Column(12, Heading(L.T("最近加入的本地專輯")), grid));
        }
        Fill([.. parts]);
    }

    private static Control Welcome() => Ui.Column(14, Ui.Icon(Icons.Folder, 34, Look.Tertiary), Ui.Text(L.T("選擇放無損音樂的資料夾"), 15, FontWeight.SemiBold).At(HorizontalAlignment.Center),
        Ui.Text(L.T("FLAC、ALAC、WAV 與 AIFF 會直接以原始規格送到 DAC。"), 13, brush: Look.Secondary).At(HorizontalAlignment.Center), Keys.Pill(L.T("加入資料夾…"), Icons.Add, () => _ = Dialogs.AddLibraryFolder(), true).At(HorizontalAlignment.Center))
        .With(p => { p.Margin = new(0, 90); p.HorizontalAlignment = HorizontalAlignment.Center; });
}

// MARK: Albums

public abstract class AlbumListPage : Page
{
    private readonly SearchField search;
    private readonly Key filterKey;
    private readonly FormatFilter filter = new();
    private readonly LazyGrid<CoverCard> grid;
    private readonly Panel empty = new();
    protected List<AlbumGroup> Shown = [];
    private TextBlock filterLabel = null!;

    protected new abstract string Name { get; }
    protected abstract IReadOnlyList<AlbumGroup> Albums();
    protected virtual bool Sorts => true;
    protected virtual string EmptyText => L.T("這個資料夾目前沒有可播放的音檔");

    protected AlbumListPage()
    {
        search = new(L.T("在專輯中搜尋"), _ => Update(), 220);
        filterKey = Keys.Quiet(L.T("全部規格"), Icons.Filter, label: t => filterLabel = t).Tip(L.T("依規格篩選"));
        filterKey.Click += (_, _) => Menus.Popover(filterKey, FilterPanel.Make(filter, Albums().SelectMany(a => a.Tracks), Update));
        grid = Cards.Grid((c, i) => c.Show(Shown[i]));
        TextBlock sortLabel = null!;
        var sort = Keys.Quiet(Model.Settings.AlbumSort.Title(), Icons.Sort, label: t => sortLabel = t).Tip(L.T("專輯排序")).Menu(() => Enum.GetValues<AlbumSortKey>().Select(k =>
            Menus.Choice(k.Title(), k == Model.Settings.AlbumSort, () => { Model.Settings.AlbumSort = k; Model.Settings.Save(); sortLabel.Text = k.Title(); Update(); })));
        Fill(Head(Name, search, filterKey, Sorts ? sort : null), Ui.Layers(grid, empty));
    }

    protected override void Refresh() => Update();

    private void Update()
    {
        var words = SearchText.Tokens(search.Text);
        Shown = Albums().Where(a => filter.Matches(a) && (words.Length == 0 || SearchText.Normalize(a.Title + "\n" + a.Artist) is var k && words.All(w => k.Contains(w, StringComparison.Ordinal)))).ToList();
        var byRate = Sorts && Model.Settings.AlbumSort == AlbumSortKey.SampleRate;
        if (Sorts && !byRate) Shown = Model.Settings.AlbumSort.Sorted(Shown);
        var count = filter.Tiers.Count + filter.SampleRates.Count + filter.BitDepths.Count + filter.FileTypes.Count;
        filterLabel.Text = count == 0 ? L.T("全部規格") : count == 1 ? filter.Title : L.T("已選 {0} 項規格", count);
        filterKey.Resting = count == 0 ? 0 : 0.07;
        grid.Show(byRate ? 0 : Shown.Count);
        empty.Children.Clear();
        if (byRate && Shown.Count > 0)
        {
            var groups = new StackPanel { Spacing = 32 };
            foreach (var g in Browser.RateGroups(Shown))
            {
                var part = Cards.Grid((c, i) => c.Show(g.Albums[i]));
                part.Show(g.Albums.Count);
                groups.Children.Add(Ui.Column(12, Ui.Row(10, Heading(g.Title), Ui.Digits(L.T("{0} 張", g.Albums.Count), 13)), part));
            }
            empty.Children.Add(groups);
        }
        if (Shown.Count == 0) empty.Children.Add(search.Text.Length > 0 || !filter.IsAll ? NoResults(search.Text) : Ui.Empty(Model.IsLoading ? L.T("正在掃描本地音檔") : EmptyText, Icons.Album));
    }
}

public static class FilterPanel
{
    public static Control Make(FormatFilter f, IEnumerable<LibraryTrack> tracks, Action changed)
    {
        var all = tracks.ToList();
        var body = new StackPanel { Spacing = 14, Width = 250, Margin = new(14) };
        void Build()
        {
            body.Children.Clear();
            var clear = Keys.Quiet(L.T("清除"), null, () => { f.Tiers.Clear(); f.SampleRates.Clear(); f.BitDepths.Clear(); f.FileTypes.Clear(); changed(); Build(); });
            clear.IsVisible = !f.IsAll;
            body.Children.Add(Ui.Columns("*,Auto", Ui.Text(L.T("依規格篩選"), 13, FontWeight.SemiBold), clear).With(g => g.MinHeight = 28));
            void Group<T>(string title, IEnumerable<T> values, HashSet<T> chosen, Func<T, string> name)
            {
                var list = values.ToList();
                if (list.Count == 0) return;
                var wrap = new WrapPanel { ItemWidth = 118 };
                foreach (var v in list) wrap.Children.Add(new Check(name(v), chosen.Contains(v), on => { if (on) chosen.Add(v); else chosen.Remove(v); changed(); clear.IsVisible = !f.IsAll; }));
                body.Children.Add(Ui.Column(5, Ui.Text(title, 11, FontWeight.Medium, Look.Secondary), wrap));
            }
            Group(L.T("等級"), all.Select(t => Format.IsHiRes(t.SampleRate, t.Bits) ? FormatTier.HiRes : FormatTier.Standard).Distinct().Order(), f.Tiers, FormatFilter.TitleOf);
            Group(L.T("取樣率"), all.Select(t => t.SampleRate).Distinct().Order(), f.SampleRates, r => Format.SampleRate(r));
            Group(L.T("位元深度"), all.Select(t => t.Bits).Distinct().Order(), f.BitDepths, b => $"{b}-bit");
            Group(L.T("檔案類型"), all.Select(t => t.FileType).Distinct().Order(StringComparer.Ordinal), f.FileTypes, t => t);
        }
        Build();
        return body;
    }
}

public sealed class AlbumsPage : AlbumListPage { protected override string Name => L.T("專輯"); protected override IReadOnlyList<AlbumGroup> Albums() => Model.Index.Albums; }
public sealed class RecentPage : AlbumListPage { protected override string Name => L.T("最近加入"); protected override bool Sorts => false; protected override IReadOnlyList<AlbumGroup> Albums() => Model.Index.Recent; }
public sealed class CompilationsPage : AlbumListPage { protected override string Name => L.T("合輯"); protected override string EmptyText => L.T("沒有合輯"); protected override IReadOnlyList<AlbumGroup> Albums() => Model.Index.Compilations; }

public sealed class CategoryPage(string name, bool isComposer) : AlbumListPage
{
    // The base constructor asks for the name before ours is set, so it reads the parameter.
    protected override string Name => name;
    protected override IReadOnlyList<AlbumGroup> Albums() => (isComposer ? Model.Index.Composers : Model.Index.Genres).FirstOrDefault(g => g.Name == name)?.Albums ?? [];
}

public sealed class MusicRecentPage : Page
{
    private List<MusicAlbum> albums = [];
    private readonly LazyGrid<CoverCard> grid;
    public MusicRecentPage() { grid = Cards.Grid((c, i) => c.Show(albums[i])); }
    protected override void Refresh()
    {
        albums = Model.Index.MusicAlbums.Take(MusicRecents.AlbumLimit).ToList();
        grid.Show(albums.Count);
        Fill(Title(L.T("Apple Music 最近加入")), albums.Count > 0 ? grid : Ui.Empty(Model.MusicProblem ?? L.T("還沒有同步 Apple Music 資料庫"), Icons.Clock));
    }
}

// MARK: Artists, genres, composers

public abstract class GroupListPage : Page
{
    protected sealed record Group(string Name, string Detail, Cover Cover, Destination To);
    private List<Group> all = [], shown = [];
    private readonly SearchField search;
    private readonly LazyGrid<GroupRow> grid;
    private readonly Panel empty = new();
    private readonly string emptyText;
    protected abstract IEnumerable<Group> Groups();

    protected GroupListPage(string title, string prompt, string emptyText, bool isRound)
    {
        this.emptyText = emptyText;
        search = new(prompt, _ => Update(), 220);
        grid = new(() => new GroupRow(isRound), (r, i) => { var g = shown[i]; r.Show(g.Name, g.Detail, g.Cover, () => App.Nav.Open(g.To)); }) { CellHeight = 54, MinCell = 340, Gap = 22 };
        Fill(Head(title, search), Ui.Layers(grid, empty));
    }

    protected override void Refresh() { all = Groups().ToList(); Update(); }

    private void Update()
    {
        var words = SearchText.Tokens(search.Text);
        shown = words.Length == 0 ? all : all.Where(g => SearchText.Normalize(g.Name) is var k && words.All(w => k.Contains(w, StringComparison.Ordinal))).ToList();
        grid.Show(shown.Count);
        empty.Children.Clear();
        if (shown.Count == 0) empty.Children.Add(search.Text.Length > 0 ? NoResults(search.Text) : Ui.Empty(Model.IsLoading ? L.T("正在掃描本地音檔") : emptyText, Icons.Note));
    }
    protected static string Counts(int albums, int songs) => L.T("{0} 張專輯，{1} 首歌曲", albums, Format.Count(songs));
}

public sealed class ArtistsPage() : GroupListPage(L.T("歌手"), L.T("在歌手中搜尋"), L.T("這個資料夾目前沒有可播放的音檔"), true)
{
    protected override IEnumerable<Group> Groups() => Model.Index.Artists.Select(a => new Group(a.Name, Counts(a.Albums.Count, a.TrackCount), Cover.Of(a.Albums[0].Representative), new Destination.Artist(a.Name)));
}

public sealed class CategoriesPage(bool composers) : GroupListPage(L.T(composers ? "作曲者" : "類型"), L.T(composers ? "在作曲者中搜尋" : "在類型中搜尋"), L.T(composers ? "沒有作曲者資料" : "沒有類型資料"), false)
{
    protected override IEnumerable<Group> Groups() => (composers ? Model.Index.Composers : Model.Index.Genres).Select(g =>
        new Group(g.Name, Counts(g.Albums.Count, g.TrackCount), Cover.Of(g.Albums[0].Representative), composers ? new Destination.Composer(g.Name) : new Destination.Genre(g.Name)));
}

// MARK: Songs

public sealed class SongsPage : Page
{
    private const string Key = "local.songs";
    private List<LibraryTrack> shown = [];
    private readonly SearchField search;
    private readonly TrackList<LibraryTrack> list;
    private readonly Panel empty = new();

    public SongsPage()
    {
        search = new(L.T("在歌曲中搜尋"), _ => Update(), 220);
        void Sort(TrackSort s) { Model.Settings.SetSort(Key, s); Update(); }
        list = Lists.Files(() => shown, () => Model.Settings.Sort(Key), Sort);
        Fill(Head(L.T("歌曲"), search, Lists.SortMenu(() => Model.Settings.Sort(Key), Sort, L.T("專輯順序"), true)), Ui.Layers(list, empty));
    }

    protected override void Refresh() => Update();
    private void Update()
    {
        var words = SearchText.Tokens(search.Text);
        IEnumerable<LibraryTrack> all = Model.Index.Albums.SelectMany(a => a.Tracks);
        if (words.Length > 0) all = all.Where(t => words.All(w => t.SearchKey.Contains(w, StringComparison.Ordinal)));
        shown = Model.Sorted(all.ToList(), Model.Settings.Sort(Key));
        list.Show(shown);
        list.IsVisible = shown.Count > 0;
        empty.Children.Clear();
        if (shown.Count == 0) empty.Children.Add(search.Text.Length > 0 ? NoResults(search.Text) : Ui.Empty(Model.IsLoading ? L.T("正在掃描本地音檔") : L.T("這個資料夾目前沒有可播放的音檔"), Icons.Note));
    }
    public override void PlayerChanged() => list.PlayerChanged();
}

// MARK: Details

public sealed class AlbumPage(string id) : Page
{
    private TrackList<LibraryTrack>? list;
    private List<LibraryTrack> shown = [];

    /// <summary>The folder may hold one album again, or several since the page was opened.</summary>
    private AlbumGroup? Find() => Model.Index.AlbumsById.GetValueOrDefault(id) ?? Model.Index.AlbumsById.GetValueOrDefault(AlbumGrouping.Folder(id));

    protected override void Refresh()
    {
        if (Find() is not { } a) { Fill(Ui.Empty(L.T("這個資料夾目前沒有可播放的音檔"), Icons.Album)); return; }
        Backdrop(Cover.Of(a.Representative));
        var key = "album:" + a.Id;
        void Sort(TrackSort s) { Model.Settings.SetSort(key, s); Update(); }
        void Update() { shown = Model.Sorted(a.Tracks, Model.Settings.Sort(key)); list!.Show(shown); }
        // Marks only make sense on an album that is partly in Apple Music.
        list ??= Lists.Files(() => shown, () => Model.Settings.Sort(key), Sort, marks: t => Model.IsLocalOnly(t) && Find()?.Tracks.Any(x => Model.Apple(x) != null) == true);
        var facts = L.T("{0} 首歌曲，{1}，{2} / {3}-bit", a.Tracks.Count, Format.LongDuration(a.TotalDuration), Format.SampleRates(a.SampleRates), a.BestFormat.Bits);
        var artist = new ArtistLink(15, FontWeight.Medium) { Text = a.Artist };
        Fill(new DetailHeader(a.Title, side => { var v = new ArtworkView(side, Look.ArtworkRadius); v.Show(Cover.Of(a.Representative)); return DetailHeader.Shadowed(v, Look.ArtworkRadius); },
                [artist, DetailHeader.Line(string.Join(L.T("，"), new[] { a.Year > 0 ? a.Year.ToString() : "", a.Genre == GenreName.Unclassified ? "" : a.Genre }.Where(s => s.Length > 0))).With(t => t.IsVisible = t.Text!.Length > 0), DetailHeader.Line(facts)],
                [Keys.Pill(L.T("播放"), Icons.Play, () => Model.Play(shown), true), Keys.Pill(L.T("隨機播放"), Icons.Shuffle, () => Model.Play(shown, shuffled: true)), More(() => Commands.Album(a).Skip(2))]),
            Lists.SortMenu(() => Model.Settings.Sort(key), Sort, L.T("專輯順序"), true).At(HorizontalAlignment.Right), list);
        Update();
    }

    public static Key More(Func<IEnumerable<Control>> items) => new Key(Ui.Icon(Icons.More, 17), 16, 0.07) { Width = 32, Height = 32 }.Named(L.T("更多動作")).Tip(L.T("更多動作")).Menu(items);
    public override void PlayerChanged() => list?.PlayerChanged();
}

/// <summary>A playlist of Apple Music, or one of its albums with everything of it that is on disk.</summary>
public abstract class EntryPage : Page
{
    private readonly SearchField? search;
    private readonly TrackList<AlbumSong> list;
    private readonly Panel empty = new();
    private List<AlbumSong> all = [], shown = [];
    protected readonly string Id;
    private readonly bool isAlbum;
    private string? reveals;

    protected EntryPage(string id, bool isAlbum)
    {
        (Id, this.isAlbum) = (id, isAlbum);
        list = Lists.Songs(Id, () => shown, () => Model.Settings.Sort(Id), Sort, isAlbum);
        if (!isAlbum) search = new(L.T("在播放列表中搜尋"), _ => Update(), 260);
    }

    protected abstract (string Name, Control Subtitle, List<AlbumSong> Songs, IReadOnlyList<Cover> Covers)? Content();
    private void Sort(TrackSort s) { Model.Settings.SetSort(Id, s); Update(); }
    public void Reveal(string trackId) { reveals = trackId; if (!IsStale) RevealNow(); }
    private void RevealNow() { if (reveals is not { } r) return; reveals = null; list.Reveal(s => s.Apple?.TrackId == r, Scroll); }

    protected override void Refresh()
    {
        if (Content() is not { } c) { Fill(Ui.Empty(L.T("找不到這張播放列表"), Icons.PlaylistIcon)); return; }
        all = c.Songs;
        Backdrop(c.Covers.Count > 0 ? c.Covers[0] : Cover.None);
        // A song that is only a file plays locally too.
        var coverage = new Coverage(all.Count(s => s.Apple is not { } e || Model.Match(e) != null), all.Count);
        var localOnly = all.Count(s => s.IsLocalOnly);
        var length = Format.LongDuration(all.Sum(s => s.Duration > 0 ? s.Duration : Model.Match(s.Apple!)?.Track.Duration ?? 0));
        TextBlock label = null!;
        var source = new Key(Ui.Row(6, Ui.Text(Model.Settings.Preference(Id).Title(), 13, FontWeight.Medium).With(t => label = t), Ui.Icon(Icons.ChevronUpDown, 12, Look.Secondary)).Margin(16, 0, 14), 16, 0.07) { Height = 32 }
            .Named(L.T("播放來源")).Tip(L.T("播放來源")).Menu(() => Enum.GetValues<RoutePreference>().Select(p => Menus.Choice(p.Title(), p == Model.Settings.Preference(Id), () =>
            {
                Model.Settings.PlaylistPreferences[Id] = p;
                Model.Settings.Save();
                label.Text = p.Title();
                Update();
            })));
        var order = L.T(isAlbum ? "專輯順序" : "播放列表順序");
        Fill(new DetailHeader(c.Name, side => { var v = new MosaicView(side, Look.ArtworkRadius); v.Show(c.Covers); return DetailHeader.Shadowed(v, Look.ArtworkRadius); },
                [c.Subtitle, DetailHeader.Line(localOnly == 0 ? L.T("{0} 首歌曲，{1}", Format.Count(all.Count), length) : L.T("{0} 首歌曲，{1}，其中 {2} 首僅本地", Format.Count(all.Count), length, localOnly))],
                [Keys.Pill(L.T("播放"), Icons.Play, () => Model.Play(shown, null, Id), true), Keys.Pill(L.T("隨機播放"), Icons.Shuffle, () => Model.Play(shown, null, Id, shuffled: true)), source],
                coverage.Matched > 0 ? new CoverageRing(coverage, L.T("本地無損")) : null),
            Ui.Columns("Auto,*,Auto", search, null, Lists.SortMenu(() => Model.Settings.Sort(Id), Sort, order)), Ui.Layers(list, empty));
        Update();
        RevealNow();
    }

    private void Update()
    {
        var words = SearchText.Tokens(search?.Text ?? "");
        var songs = words.Length == 0 ? all : all.Where(s => (s.Apple is { } e ? SearchText.Normalize(string.Join('\n', e.Title, e.Artist, e.AlbumArtist, e.Album)) : s.Local!.SearchKey) is var k && words.All(w => k.Contains(w, StringComparison.Ordinal))).ToList();
        shown = Model.Sorted(songs, Model.Settings.Sort(Id));
        list.Show(shown);
        list.IsVisible = shown.Count > 0;
        empty.Children.Clear();
        if (shown.Count == 0 && words.Length > 0) empty.Children.Add(NoResults(search!.Text));
    }

    public override void PlayerChanged() => list.PlayerChanged();
}

public sealed class PlaylistPage(string id) : EntryPage(id, false)
{
    protected override (string, Control, List<AlbumSong>, IReadOnlyList<Cover>)? Content() => Model.PlaylistsById.GetValueOrDefault(Id) is not { } p ? null
        : (p.Name, DetailHeader.Line(L.T("Apple Music 播放列表"), 15, FontWeight.Medium), p.Entries.Select(e => new AlbumSong(e, null)).ToList(), MosaicView.Covers(p.Entries));
}

public sealed class MusicAlbumPage(string id) : EntryPage(id, true)
{
    protected override (string, Control, List<AlbumSong>, IReadOnlyList<Cover>)? Content()
    {
        if (Model.Index.MusicAlbums.FirstOrDefault(a => a.Id == Id) is not { } a) return null;
        var songs = Model.Index.CompletedAlbums.GetValueOrDefault(Id) ?? a.Entries.Select(e => new AlbumSong(e, null)).ToList();
        return (a.Title, new ArtistLink(15, FontWeight.Medium) { Text = a.Artist }, songs, [Cover.Of(a.Entries[0])]);
    }
}

public sealed class FolderPage(string id) : Page
{
    private TrackList<LibraryTrack>? list;
    private List<LibraryTrack> all = [], shown = [];
    private SearchField? search;

    protected override void Refresh()
    {
        if (Model.Folders.Playlists.FirstOrDefault(p => p.Id == id) is not { } p) { Fill(Ui.Empty(L.T("找不到這張播放列表"), Icons.Folder)); return; }
        all = FolderPlaylistStore.Tracks(p.Folder, Model.Library.Tracks);
        var key = "folder:" + id;
        void Sort(TrackSort s) { Model.Settings.SetSort(key, s); Update(); }
        void Update()
        {
            var words = SearchText.Tokens(search!.Text);
            shown = Model.Sorted(words.Length == 0 ? all : all.Where(t => words.All(w => t.SearchKey.Contains(w, StringComparison.Ordinal))).ToList(), Model.Settings.Sort(key));
            list!.Show(shown);
        }
        list ??= Lists.Files(() => shown, () => Model.Settings.Sort(key), Sort);
        search ??= new(L.T("在播放列表中搜尋"), _ => Update(), 260);
        var covers = all.DistinctBy(t => (t.Folder, t.Album)).Take(4).Select(Cover.Of).ToList();
        if (covers.Count > 0) Backdrop(covers[0]);
        Fill(new DetailHeader(p.Name, side => { var v = new MosaicView(side, Look.ArtworkRadius); v.Show(covers); return DetailHeader.Shadowed(v, Look.ArtworkRadius); },
                [DetailHeader.Line(L.T("本地資料夾"), 15, FontWeight.Medium), DetailHeader.Line(L.T("{0} 首歌曲，{1}", Format.Count(all.Count), Format.LongDuration(all.Sum(t => t.Duration)))), DetailHeader.Line(p.Folder, 12)],
                [Keys.Pill(L.T("播放"), Icons.Play, () => Model.Play(shown), true), Keys.Pill(L.T("隨機播放"), Icons.Shuffle, () => Model.Play(shown, shuffled: true)), AlbumPage.More(() => [.. Commands.Queueing(() => Model.Items(shown)), Menus.Line, .. Actions(p)])]),
            all.Count == 0 ? Ui.Empty(L.T("這個資料夾目前沒有可播放的音檔"), Icons.Folder) : Ui.Columns("Auto,*,Auto", search, null, Lists.SortMenu(() => Model.Settings.Sort(key), Sort, L.T("專輯順序"), true)), all.Count == 0 ? null : list);
        Update();
    }

    public static IEnumerable<Control> Actions(FolderPlaylist p) =>
    [
        Menus.Item(L.T("重新命名…"), () => _ = Dialogs.Rename(L.T("重新命名播放列表"), p.Name, n => App.Model.Folders.Rename(p.Id, n))),
        Menus.Item(L.T("在檔案總管中顯示"), () => Explorer.OpenFolder(p.Folder)),
        Menus.Line,
        Menus.Item(L.T("移除播放列表"), () => { if (App.Nav.Root is Destination.Folder f && f.Id == p.Id) App.Nav.Go(new Destination.Section(Place.Home)); App.Model.Folders.Remove(p.Id); }),
    ];

    public override void PlayerChanged() => list?.PlayerChanged();
}

public sealed class ArtistPage(string name) : Page
{
    private enum Mode { Albums, Tracks, Folders, AppleMusic }
    private static Mode mode = Mode.Albums;
    private static int order;
    private readonly Panel content = new();
    private TrackList<LibraryTrack>? list;
    private TrackList<AlbumSong>? streams;
    private SearchField? search;
    private Action? update;
    private List<LibraryTrack> shown = [];

    private static string OrderName(int o) => L.T(o switch { 0 => "依年份（新到舊）", 1 => "依年份（舊到新）", _ => "依名稱" });

    protected override void Refresh()
    {
        if (Model.LocalArtist(name) is not { } a) { Fill(Ui.Empty(L.T("找不到符合的本地音樂"), Icons.Mic)); return; }
        var all = a.AllTracks.ToList();
        var stream = Model.Streams.StreamOnly(a.Name, e => Model.Match(e) != null).Select(e => new AlbumSong(e, null)).ToList();
        if (mode == Mode.AppleMusic && stream.Count == 0) mode = Mode.Albums;
        var hiRes = all.Count(t => Format.IsHiRes(t.SampleRate, t.Bits));
        var facts = new List<string> { L.T("{0} 張專輯", a.Albums.Count), L.T("{0} 首歌曲", all.Count) };
        if (a.Guests.Count > 0) facts.Add(L.T("其中 {0} 首在其他專輯", a.Guests.Count));
        facts.Add(Format.LongDuration(all.Sum(t => t.Duration)));
        search ??= new(L.T("在此頁搜尋"), _ => update?.Invoke(), 220);
        Key orderKey = null!;
        TextBlock orderLabel = null!;
        orderKey = Keys.Quiet(OrderName(order), Icons.Sort, label: t => orderLabel = t).Tip(L.T("專輯排序")).Menu(() => Enumerable.Range(0, 3).Select(o => Menus.Choice(OrderName(o), o == order, () => { order = o; orderLabel.Text = OrderName(o); Update(); })));

        update = Update;
        void Update()
        {
            var words = SearchText.Tokens(search.Text);
            bool Fits(LibraryTrack t) => words.Length == 0 || words.All(w => t.SearchKey.Contains(w, StringComparison.Ordinal));
            search.IsVisible = mode != Mode.AppleMusic;
            orderKey.IsVisible = mode == Mode.Albums;
            content.Children.Clear();
            switch (mode)
            {
                case Mode.Albums:
                    var albums = ArtistAlbumOrder.Sorted(a.Albums.Where(x => x.Tracks.Any(Fits)), order, x => x.Year, x => x.Title);
                    var grid = Cards.Grid((c, i) => c.Show(albums[i]));
                    grid.Show(albums.Count);
                    var music = ArtistAlbumOrder.Sorted(ArtistAlbumOrder.Matching(Model.Streams.LibraryAlbums(a.Name), words), order);
                    var musicGrid = Cards.Grid((c, i) => c.Show(music[i], notesLocalFiles: true));
                    musicGrid.Show(music.Count);
                    var guests = a.Guests.Where(Fits).ToList();
                    shown = guests;
                    list = Lists.Files(() => shown);
                    list.Show(guests);
                    content.Children.Add(albums.Count + music.Count + guests.Count == 0 ? NoResults(search.Text) : Ui.Column(Look.PageSpacing, albums.Count > 0 ? grid : null,
                        music.Count > 0 ? Ui.Column(10, Heading(L.T("Apple Music 資料庫")), musicGrid) : null, guests.Count > 0 ? Ui.Column(10, Heading(L.T("其他專輯中的歌曲")), list) : null));
                    break;
                case Mode.Tracks:
                    const string key = "local.artist";
                    void Sort(TrackSort s) { Model.Settings.SetSort(key, s); Fresh(); }
                    void Fresh() { shown = Model.Sorted(all.Where(Fits).ToList(), Model.Settings.Sort(key)); list!.Show(shown); }
                    list = Lists.Files(() => shown, () => Model.Settings.Sort(key), Sort);
                    Fresh();
                    content.Children.Add(shown.Count == 0 ? NoResults(search.Text) : list);
                    break;
                case Mode.Folders:
                    var rows = new StackPanel();
                    foreach (var g in all.Where(Fits).GroupBy(t => t.Folder, Paths.Comparer).OrderBy(g => g.Key, NaturalOrder.Shared)) rows.Children.Add(FolderRow(g.Key, g.ToList()));
                    content.Children.Add(rows.Children.Count == 0 ? NoResults(search.Text) : rows);
                    break;
                case Mode.AppleMusic:
                    streams = Lists.Songs("artist:" + a.Name, () => stream);
                    streams.Show(stream);
                    content.Children.Add(streams);
                    break;
            }
        }

        var modes = Enum.GetValues<Mode>().Where(m => m != Mode.AppleMusic || stream.Count > 0);
        var bar = WrapRow.Of(16, WrapRow.Of(16, new Segmented<Mode>(L.T("檢視方式"), modes, mode, m => L.T(m switch { Mode.Albums => "專輯", Mode.Tracks => "歌曲", Mode.Folders => "檔案位置", _ => "Apple Music" }), m => { mode = m; Update(); foreach (var c in Body.Children.Skip(2)) Change.FadeIn(c); }), search), orderKey);
        bar.Spreads = true;
        var pending = Commands.Pending(all);
        Fill(new DetailHeader(a.Name, side => { var v = new ArtworkView(side, side / 2); v.Show(Cover.Of(a.Albums[0].Representative)); return DetailHeader.Shadowed(v, side / 2); },
                [DetailHeader.Line(string.Join(L.T("，"), facts)), DetailHeader.Line(L.T("Hi-Res {0} 首，CD 規格以下 {1} 首", hiRes, all.Count - hiRes))],
                [Keys.Pill(L.T("播放"), Icons.Play, () => Model.Play(all), true), Keys.Pill(L.T("隨機播放"), Icons.Shuffle, () => Model.Play(all, shuffled: true)),
                    AlbumPage.More(() => [.. Commands.Queueing(() => Model.Items(all)), Menus.Line, Menus.Item(L.T("輸出打包 {0} 張專輯…", a.Albums.Count), () => ExportDialog.Show(a.Name, a.Albums)), .. pending.Count == 0 ? Array.Empty<Control>() : [Menus.Line, Menus.Item(L.T("校閱 {0} 首未匹配曲目", pending.Count), () => ReviewDialog.Show(pending))]])]),
            bar, content);
        Update();
    }

    private static Control FolderRow(string folder, List<LibraryTrack> tracks)
    {
        var art = new ArtworkView(40, Look.SmallArtworkRadius);
        art.Show(Cover.Of(tracks[0]));
        var pending = Commands.Pending(tracks).Count;
        var row = Ui.Columns("Auto,12,*,16,Auto,16,Auto,10,Auto", art, null, Ui.Column(1, Ui.Text(tracks[0].Album, 13, FontWeight.Medium), Ui.Text(folder, 12, brush: Look.Secondary)).With(s => s.VerticalAlignment = VerticalAlignment.Center), null,
            pending > 0 ? Ui.Text(L.T("{0} 首未匹配", pending), 12, brush: Look.Secondary) : null, null, Ui.Digits(L.T("{0} 首", tracks.Count), 12), null, Keys.Round(Icons.Open, 28, 16, () => Explorer.OpenFolder(folder), L.T("在檔案總管中顯示"), brush: Look.Secondary));
        row.Height = 54;
        return new Rowed(row.Margin(10, 0));
    }

    public override void PlayerChanged() { list?.PlayerChanged(); streams?.PlayerChanged(); }
}

/// <summary>A line of its own that shows the pointer.</summary>
public sealed class Rowed : Border
{
    public Rowed(Control c) { Child = c; CornerRadius = new(Look.SelectionRadius); Background = Brushes.Transparent; PointerEntered += (_, _) => Background = Look.InkAt(0.06); PointerExited += (_, _) => Background = Brushes.Transparent; }
}

public sealed class StreamArtistPage(string name) : Page
{
    private bool showsSongs;
    private TrackList<AlbumSong>? list;
    private readonly Panel content = new();

    protected override void Refresh()
    {
        if (Model.Streams.Named(name) is not { } a) { Fill(Ui.Empty(L.T("Apple Music 資料庫裡沒有這位歌手的歌曲。"), Icons.Mic)); return; }
        var playlists = Model.Music.Playlists;
        var listed = playlists.SelectMany(p => p.Entries).Select(e => e.TrackId).ToHashSet(StringComparer.Ordinal);
        var albums = new StreamArtistAlbums(a.Entries, Model.Streams.LibraryAlbumsOf(name), Model.Index.MusicAlbumsByTrack.GetValueOrDefault, listed.Contains);
        var songs = albums.Songs.Select(e => new AlbumSong(e, null)).ToList();
        var id = "artist:" + a.Name;
        Control Grid<T>(List<T> items, Action<CoverCard, T> show)
        {
            var grid = Cards.Grid((c, i) => show(c, items[i]));
            grid.Show(items.Count);
            return grid;
        }
        void Show(CoverCard c, StreamArtistAlbums.Bucket b)
        {
            if (b.Album is { } music) { c.Show(music); return; }
            // No album page to open: the song is shown in the first playlist that holds it.
            var first = b.Entries[0];
            var playlist = playlists.FirstOrDefault(p => p.Entries.Any(e => e.TrackId == first.TrackId));
            var own = b.Entries.Select(e => new AlbumSong(e, null)).ToList();
            c.Show(b.Title, L.T("{0} 首歌曲", own.Count), Cover.Of(first));
            c.Open = () => { if (playlist == null) return; App.Nav.Open(new Destination.Playlist(playlist.Id)); (App.Nav.Top as EntryPage)?.Reveal(first.TrackId); };
            c.Play = () => Model.Play(own, null, id);
            c.Menu = () => [Menus.Item(L.T("播放"), c.Play), .. Commands.Queueing(() => Model.Items(own, id))];
        }
        Control? Section(string title, int count, Func<Control> grid) => count > 0 ? Ui.Column(10, Heading(title), grid()) : null;
        void Update()
        {
            content.Children.Clear();
            if (showsSongs || albums.Count == 0) { list = Lists.Songs(id, () => songs); list.Show(songs); content.Children.Add(list); return; }
            // Headings only tell something when there are albums of the artist's own to set apart.
            if (albums.Library.Count == 0) { content.Children.Add(Grid(albums.Others.Concat(albums.PlaylistOnly).OrderByDescending(b => b.Year).ThenBy(b => b.Title, NaturalOrder.Shared).ToList(), Show)); return; }
            content.Children.Add(Ui.Column(Look.PageSpacing,
                Section(L.T("Apple Music 資料庫"), albums.Library.Count, () => Grid(albums.Library, (c, x) => c.Show(x))),
                Section(L.T("其他專輯"), albums.Others.Count, () => Grid(albums.Others, Show)),
                Section(L.T("只在播放列表裡"), albums.PlaylistOnly.Count, () => Grid(albums.PlaylistOnly, Show))));
        }
        Fill(new DetailHeader(a.Name, side => { var v = new ArtworkView(side, side / 2); v.Show(Cover.Of(a.Entries[0])); return DetailHeader.Shadowed(v, side / 2); },
                [DetailHeader.Line(L.T("{0} 張專輯", albums.Count) + L.T("，") + L.T("{0} 首歌曲", songs.Count)), DetailHeader.Line(L.T("這位歌手在你的硬碟上沒有檔案"))],
                [Keys.Pill(L.T("播放"), Icons.Play, () => Model.Play(songs, null, id), true), Keys.Pill(L.T("隨機播放"), Icons.Shuffle, () => Model.Play(songs, null, id, shuffled: true)), AlbumPage.More(() => [Menus.Item(L.T("循環播放專輯"), () => Model.Loop(songs, id)), Menus.Line, .. Commands.Queueing(() => Model.Items(songs, id))])]),
            new Segmented<bool>(L.T("檢視方式"), [false, true], showsSongs, s => L.T(s ? "歌曲" : "專輯"), s => { showsSongs = s; Update(); Change.FadeIn(content); }), content);
        Update();
    }
    public override void PlayerChanged() => list?.PlayerChanged();
}

// MARK: Matching

public sealed class UnmatchedPage : Page
{
    private enum Mode { Albums, Tracks, Duplicates, Reviewed }
    private static Mode mode = Mode.Tracks;
    private TrackList<LibraryTrack>? list;
    private readonly Panel content = new();
    private IReadOnlyList<LibraryTrack> listed = [];

    protected override void Refresh()
    {
        var m = Model;
        var queue = m.ReviewQueue;
        var ids = queue.Select(t => t.Path).ToHashSet(Paths.Comparer);
        var albums = m.Index.Albums.Where(a => a.Tracks.Any(t => ids.Contains(t.Path))).ToList();
        string Line()
        {
            if (!m.HasMusicLibrary) return m.MusicProblem ?? L.T("同步 Apple Music 資料庫後才能比對。請開啟 Apple Music。");
            var parts = new List<string> { L.T("{0} 首、{1} 張專輯在 Apple Music 資料庫裡找不到相同的歌曲", Format.Count(queue.Count), Format.Count(albums.Count)) };
            var suggested = queue.Count(t => m.ReviewScores.GetValueOrDefault(t.Path) >= MatchSuggester.LikelyScore);
            if (suggested > 0) parts.Add(L.T("{0} 首有相近的候選", suggested));
            if (m.Index.Duplicates.Count > 0) parts.Add(L.T("{0} 首是重複檔案", m.Index.Duplicates.Count));
            return string.Join(L.T("，"), parts) + L.T("。");
        }
        Control Content()
        {
            if (mode != Mode.Tracks || queue.Count == 0) list = null;
            switch (mode)
            {
                case Mode.Albums when albums.Count > 0:
                    var grid = Cards.Grid((c, i) => c.Show(albums[i]));
                    grid.Show(albums.Count);
                    return grid;
                case Mode.Tracks when queue.Count > 0:
                    // The same list for as long as it is shown, so that a matched song can leave it visibly.
                    listed = queue;
                    return list ??= Lists.Files(() => listed, showsPlays: false);
                case Mode.Duplicates:
                    if (m.Index.Duplicates.Count == 0) return Ui.Empty(L.T("沒有重複檔案"), Icons.Copy);
                    var pairs = m.Index.UnmatchedTracks.Where(t => m.Index.Duplicates.ContainsKey(t.Path)).ToList();
                    var rows = new LazyGrid<Panel>(() => new Panel(), (p, i) => { p.Children.Clear(); p.Children.Add(Duplicate(pairs[i], m.Index.Duplicates[pairs[i].Path])); }) { CellHeight = 54 };
                    rows.Show(pairs.Count);
                    return Ui.Column(12, Ui.Columns("*,16,Auto", DetailHeader.Line(L.T("歌單已經使用另一份檔案。要改用這一份，請按「校閱」。")), null, Keys.Pill(L.T("全部標記為僅本地"), null, () => m.Review.MarkLocalOnly(pairs.Select(t => t.Path)), compact: true)), rows);
                case Mode.Reviewed:
                    var done = m.Index.LinkedTracks.Concat(m.Index.LocalOnlyTracks.Where(t => m.ReviewOf(t) == ReviewKind.LocalOnly)).ToList();
                    if (done.Count == 0) return Ui.Empty(L.T("還沒有校閱過的曲目"), Icons.Checklist);
                    var lines = new LazyGrid<Panel>(() => new Panel(), (p, i) => { p.Children.Clear(); p.Children.Add(Reviewed(done[i])); }) { CellHeight = 54 };
                    lines.Show(done.Count);
                    return lines;
                default: return Ui.Empty(L.T(m.HasMusicLibrary ? "沒有需要確認的歌。" : "還沒有同步 Apple Music 資料庫"), Icons.Checkmark);
            }
        }
        void Put()
        {
            var c = Content();
            if (content.Children.Count != 1 || content.Children[0] != c) { content.Children.Clear(); content.Children.Add(c); }
            if (c == list) list!.Show(listed);
        }
        Put();
        var pick = new Segmented<Mode>(L.T("檢視方式"), Enum.GetValues<Mode>(), mode, x => L.T(x switch { Mode.Albums => "專輯", Mode.Tracks => "曲目", Mode.Duplicates => "重複檔案", _ => "已校閱" }), x => { mode = x; list = null; Put(); Change.FadeIn(content); });
        var bar = WrapRow.Of(16, pick, queue.Count > 0 && m.HasMusicLibrary ? Keys.Pill(L.T("開始校閱"), Icons.Checklist, () => ReviewDialog.Show(queue), true) : null);
        bar.Spreads = true;
        Fill(Ui.Column(8, Title(L.T("未匹配曲目／專輯")), DetailHeader.Line(Line())), bar, content);
    }

    private static Control Line(LibraryTrack t, string title, string detail, params Control?[] right)
    {
        var art = new ArtworkView(40, Look.SmallArtworkRadius);
        art.Show(Cover.Of(t));
        var g = Ui.Columns("Auto,12,*,16,Auto", art, null, Ui.Column(1, Ui.Text(title, 13, FontWeight.Medium), Ui.Text(detail, 12, brush: Look.Secondary)).With(s => s.VerticalAlignment = VerticalAlignment.Center), null, Ui.Row(8, right));
        g.Height = 54;
        return new Rowed(g.Margin(10, 0));
    }

    private static Control Duplicate(LibraryTrack t, LibraryTrack kept)
    {
        string Spec(LibraryTrack x) => x.FileType + ", " + Format.Spec(x.SampleRate, x.Bits);
        return Line(t, L.T("{0}（{1}）", t.Title, Spec(t)), L.T("使用中：{0}（{1}）", System.IO.Path.GetFileName(kept.Path), Spec(kept)),
            Keys.Round(Icons.Open, 28, 16, () => Explorer.Reveal(t.Path), L.T("在檔案總管中顯示"), brush: Look.Secondary), Keys.Pill(L.T("校閱"), null, () => ReviewDialog.Show([t]), compact: true));
    }

    private static Control Reviewed(LibraryTrack t)
    {
        var link = App.Model.Review.Decisions.Links.GetValueOrDefault(t.Path);
        return Line(t, t.Title, link != null ? L.T("已連結到 {0} — {1}", link.Title, link.Artist) : L.T("僅本地"), Keys.Pill(L.T("復原"), null, () => App.Model.Review.Undo(t.Path), compact: true));
    }

    public override void PlayerChanged() => list?.PlayerChanged();
}

public sealed class LocalOnlyPage : Page
{
    private static bool showsAlbums;
    private TrackList<LibraryTrack>? list;

    protected override void Refresh()
    {
        var tracks = Model.Index.LocalOnlyTracks;
        var content = new Panel();
        void Update()
        {
            content.Children.Clear();
            list = null;
            if (tracks.Count == 0) { content.Children.Add(Ui.Empty(L.T("沒有僅本地的曲目"), Icons.Drive)); return; }
            if (showsAlbums)
            {
                var ids = tracks.Select(t => t.Path).ToHashSet(Paths.Comparer);
                var albums = Model.Index.Albums.Where(a => a.Tracks.Any(t => ids.Contains(t.Path))).ToList();
                var grid = Cards.Grid((c, i) => c.Show(albums[i]));
                grid.Show(albums.Count);
                content.Children.Add(grid);
                return;
            }
            list = Lists.Files(() => tracks);
            list.Show(tracks);
            content.Children.Add(list);
        }
        var marked = tracks.Where(t => Model.ReviewOf(t) == ReviewKind.LocalOnly).Select(t => t.Path).ToArray();
        var bar = WrapRow.Of(16, new Segmented<bool>(L.T("檢視方式"), [false, true], showsAlbums, a => L.T(a ? "專輯" : "歌曲"), a => { showsAlbums = a; Update(); Change.FadeIn(content); }),
            marked.Length > 0 ? Keys.Quiet(L.T("取消全部標記（{0}）", marked.Length), null, () => Model.Review.Undo(marked)) : null);
        bar.Spreads = true;
        Fill(Ui.Column(8, Title(L.T("僅本地")), DetailHeader.Line(L.T("Apple Music 裡找不到相近歌曲的本地音樂，以及你標記為僅本地的歌。"))), tracks.Count > 0 ? bar : null, content);
        Update();
    }
    public override void PlayerChanged() => list?.PlayerChanged();
}
