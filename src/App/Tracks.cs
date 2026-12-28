using Avalonia.Animation;
using Avalonia.Controls.Shapes;
using Avalonia.Input;
using Avalonia.Threading;

namespace LosslessCompanion.UI;

/// <summary>What one line shows.</summary>
public sealed record RowInfo(string Title, string Artist, string Album, double Duration, Cover Cover, LibraryTrack? Quality, bool IsStreamOnly = false, bool IsDimmed = false, bool IsFavorite = false, int? Plays = null, bool IsLocalOnly = false);

/// <summary>The columns of heads and lines alike, so they cannot drift apart.</summary>
public sealed class TrackColumns : Panel
{
    public const double Star = 12, StarGap = 5, Art = 38, Source = 58, Time = 48, Count = 36, Gap = 12, Pad = 10;
    public bool ShowsPlays { get; set; }

    private double[] Widths(double width)
    {
        var plays = ShowsPlays ? Count : 0;
        var flexible = Math.Max(0, width - Pad * 2 - Source - Time - plays - Gap * (ShowsPlays ? 5 : 4));
        // In a narrow window the album goes first: it is the least of the three.
        var hidesAlbum = width < 620;
        if (hidesAlbum) flexible += Gap;
        return hidesAlbum ? [flexible * 0.62, flexible * 0.38, 0, Source, plays, Time] : [flexible * 0.46, flexible * 0.24, flexible * 0.30, Source, plays, Time];
    }

    protected override Size MeasureOverride(Size available)
    {
        var w = Widths(double.IsInfinity(available.Width) ? 900 : available.Width);
        double h = 0;
        for (var i = 0; i < Children.Count; i++) { Children[i].Measure(new(w[i], available.Height)); h = Math.Max(h, Children[i].DesiredSize.Height); }
        return new(double.IsInfinity(available.Width) ? 900 : available.Width, h);
    }

    protected override Size ArrangeOverride(Size final)
    {
        var w = Widths(final.Width);
        double x = Pad;
        for (var i = 0; i < Children.Count; i++)
        {
            Children[i].Arrange(new(x, 0, w[i], final.Height));
            if (w[i] > 0) x += w[i] + Gap;
        }
        return final;
    }
}

/// <summary>Four bars that move while the song plays.</summary>
public sealed class PlayingBars : Control
{
    private static readonly (double Speed, double Phase)[] Bars = [(5.3, 0), (7.1, 1.7), (4.4, 3.1), (6.2, 0.9)];
    private bool moves;
    private double time;
    public IBrush Fill { get; set; } = Brushes.White;
    public PlayingBars()
    {
        (Width, Height, IsHitTestVisible) = (16, 14, false);
        // Scrolled away or in a panel that is shut: no frames are asked for.
        EffectiveViewportChanged += (_, e) => { clipped = !e.EffectiveViewport.Intersects(new(0, 0, 16, 14)); Next(); };
    }
    private bool clipped;
    /// <summary>Something that hid them is gone again.</summary>
    public static void WakeAll() => Woken?.Invoke();
    private static event Action? Woken;
    public bool Moves { get => moves; set { if (moves == value) return; moves = value; InvalidateVisual(); Next(); } }

    // One clock for all of them, at their own pace: asking for every frame of the screen costs ten times as much.
    private static readonly HashSet<PlayingBars> Moving = [];
    private static readonly DispatcherTimer Clock = new(DispatcherPriority.Background) { Interval = TimeSpan.FromMilliseconds(40) };
    static PlayingBars() => Clock.Tick += (_, _) => { foreach (var b in Moving.ToList()) { b.time = App.Now; b.InvalidateVisual(); b.Next(); } };

    private void Next()
    {
        if (moves && !clipped && !Motion.Reduced && IsEffectivelyVisible && TopLevel.GetTopLevel(this) != null) { if (Moving.Add(this)) Clock.Start(); }
        else if (Moving.Remove(this) && Moving.Count == 0) Clock.Stop();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e) { base.OnAttachedToVisualTree(e); Woken += Next; Next(); }
    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e) { base.OnDetachedFromVisualTree(e); Woken -= Next; Moving.Remove(this); }
    protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs e) { base.OnPropertyChanged(e); if (e.Property == IsVisibleProperty) Next(); }

    public override void Render(DrawingContext c)
    {
        for (var i = 0; i < 4; i++)
        {
            var b = Bars[i];
            var wave = Math.Sin(time * b.Speed + b.Phase) * 0.6 + Math.Sin(time * b.Speed * 0.37 + b.Phase * 2) * 0.4;
            var h = !moves ? 4 : Motion.Reduced ? new[] { 8, 14, 6, 11 }[i] : 4 + 10 * (wave + 1) / 2;
            c.DrawRectangle(Fill, null, new RoundedRect(new Rect(i * 4.5, 14 - h, 2.5, h), 1.25));
        }
    }
}

/// <summary>The name of an artist, and a way to the artist's page if there is one.</summary>
public sealed class ArtistLink : TextBlock
{
    protected override Type StyleKeyOverride => typeof(TextBlock);
    private Destination? to;

    public ArtistLink(double size = 12, FontWeight weight = FontWeight.Normal)
    {
        FontSize = size;
        FontWeight = weight;
        Foreground = Look.Secondary;
        TextTrimming = TextTrimming.CharacterEllipsis;
        VerticalAlignment = VerticalAlignment.Center;
        HorizontalAlignment = HorizontalAlignment.Left;
        PointerEntered += (_, _) => { if ((to = Commands.Artist(Text ?? "")) != null) { TextDecorations = Avalonia.Media.TextDecorations.Underline; Foreground = Look.Ink; } };
        PointerExited += (_, _) => { TextDecorations = null; Foreground = Look.Secondary; };
        PointerPressed += (_, e) => { if (to != null && e.GetCurrentPoint(this).Properties.IsLeftButtonPressed) { e.Handled = true; App.Nav.Open(to); } };
    }
}

public sealed class TrackRow : Panel
{
    private readonly Border fill, veil;
    private readonly TrackColumns columns = new();
    private readonly Control star;
    private readonly ArtworkView art = new(TrackColumns.Art, Look.SmallArtworkRadius);
    private readonly PlayingBars bars = new() { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    private readonly IconView symbol = (IconView)Ui.Icon(Icons.Play, 15, Brushes.White);
    private readonly TextBlock title = Ui.Text("", 13), album = Ui.Text("", 12, brush: Look.Secondary), plays = Ui.Digits("", 12), time = Ui.Digits("", 12);
    private readonly ArtistLink artist = new();
    private readonly Panel source = new(), mark = new();
    private RowInfo? info;
    public int Index { get; private set; } = -1;
    public Action<TrackRow>? Pressed, Played, Tapped2;
    public Func<TrackRow, IEnumerable<Control>>? Menu;
    private bool isCurrent, isPlaying, isSelected, isFlashing;

    public TrackRow()
    {
        Background = Brushes.Transparent;
        fill = new() { CornerRadius = new(Look.SelectionRadius), IsHitTestVisible = false };
        veil = new() { CornerRadius = new(Look.SmallArtworkRadius), Background = new SolidColorBrush(Colors.Black, 0.46), Opacity = 0, Child = Ui.Layers(bars, symbol) };
        star = Ui.Icon(Icons.StarFill, 11, Look.Secondary);
        star.Width = TrackColumns.Star;
        var button = new Panel { Width = TrackColumns.Art, Height = TrackColumns.Art, Background = Brushes.Transparent, Children = { art, veil }, VerticalAlignment = VerticalAlignment.Center };
        button.PointerPressed += (_, e) => { if (!e.GetCurrentPoint(button).Properties.IsLeftButtonPressed || info is not { IsDimmed: false }) return; e.Handled = true; Pressed?.Invoke(this); Played?.Invoke(this); };
        plays.HorizontalAlignment = time.HorizontalAlignment = HorizontalAlignment.Right;
        columns.Children.AddRange([Ui.Columns($"{TrackColumns.Star},{TrackColumns.StarGap},{TrackColumns.Art},10,*", star, null, button, null, TitleLine()), artist, album, source, plays, time]);
        Children.Add(fill);
        Children.Add(columns);
        PointerEntered += (_, _) => Paint();
        PointerExited += (_, _) => Paint();
        PointerPressed += (_, e) =>
        {
            Pressed?.Invoke(this);
            if (e.ClickCount == 2 && e.GetCurrentPoint(this).Properties.IsLeftButtonPressed && info is { IsDimmed: false }) Tapped2?.Invoke(this);
        };
        this.Context(() => { Pressed?.Invoke(this); return Menu?.Invoke(this) ?? []; });
    }

    // The mark sits right behind the title, and a long title is cut before it.
    private Control TitleLine()
    {
        DockPanel.SetDock(mark, Dock.Right);
        return new DockPanel { HorizontalAlignment = HorizontalAlignment.Left, Children = { mark, title } };
    }

    public void Show(int index, RowInfo i)
    {
        Index = index;
        if (info == i) { Paint(); return; }
        info = i;
        columns.ShowsPlays = i.Plays != null;
        star.Opacity = i.IsFavorite ? 1 : 0;
        art.Show(i.Cover);
        title.Text = i.Title;
        mark.Children.Clear();
        if (i.IsLocalOnly) mark.Children.Add(Tags.Outline(L.T("僅本地"), false).Margin(6, 0, 0));
        artist.Text = i.Artist;
        album.Text = i.Album;
        time.Text = Format.Time(i.Duration);
        plays.Text = i.Plays is > 0 and var n ? n.ToString() : "";
        source.Children.Clear();
        if (i.Quality is { } t) source.Children.Add(Tags.Quality(t));
        else if (i.IsDimmed) source.Children.Add(Ui.Icon(Icons.CloudOff, 14, Look.Secondary).Tip(L.T("這首歌目前無法播放")));
        else if (i.IsStreamOnly) source.Children.Add(Ui.Icon(Icons.Cloud, 14, Look.Secondary).Tip(L.T("只有 Apple Music 串流")));
        columns.Opacity = i.IsDimmed ? 0.4 : 1;
        this.Named($"{i.Title}, {i.Artist}");
        Paint();
    }

    public void Mark(bool current, bool playing, bool selected, bool flashing = false)
    {
        if ((isCurrent, isPlaying, isSelected, isFlashing) == (current, playing, selected, flashing)) return;
        (isCurrent, isPlaying, isSelected, isFlashing) = (current, playing, selected, flashing);
        Paint();
    }

    private void Paint()
    {
        var hovers = IsPointerOver;
        title.FontWeight = isCurrent ? FontWeight.SemiBold : FontWeight.Normal;
        fill.Background = isSelected || isFlashing ? Look.Selection : hovers ? Look.InkAt(0.07) : Index % 2 == 0 ? Look.InkAt(0.03) : null;
        album.Foreground = plays.Foreground = time.Foreground = isSelected ? Look.Ink : Look.Secondary;
        veil.Opacity = isCurrent || (hovers && info is { IsDimmed: false }) ? 1 : 0;
        symbol.IsVisible = hovers;
        symbol.Data = isCurrent && isPlaying ? Icons.Pause : Icons.Play;
        bars.IsVisible = isCurrent && !hovers;
        bars.Moves = isCurrent && isPlaying;
    }
}

public sealed class ColumnHeads : Panel
{
    private readonly TrackColumns columns = new();
    private readonly Func<TrackSort>? sort;
    private readonly Action<TrackSort>? change;
    private TrackSort? before;

    public ColumnHeads(Func<TrackSort>? sort, Action<TrackSort>? change) { this.sort = sort; this.change = change; Height = 24; Children.Add(columns); }

    public void Show(bool showsPlays)
    {
        columns.Children.Clear();
        columns.ShowsPlays = showsPlays;
        columns.Children.AddRange([
            Head(L.Field("歌曲"), TrackSortKey.Title, false).Margin(TrackColumns.Star + TrackColumns.StarGap), Head(L.Field("歌手"), TrackSortKey.Artist, false), Head(L.Field("專輯"), TrackSortKey.Album, false),
            new Panel(), showsPlays ? Head(L.T("次數"), TrackSortKey.Plays, true) : new Panel(), Head(L.T("時長"), TrackSortKey.Duration, true)]);
        before = sort?.Invoke();
    }

    private Control Head(string text, TrackSortKey key, bool right)
    {
        var side = right ? HorizontalAlignment.Right : HorizontalAlignment.Left;
        var active = sort?.Invoke() is { } s && s.Key == key;
        var label = Ui.Text(text, 11, FontWeight.Medium, active ? Look.Ink : Look.Secondary);
        if (sort == null) return label.At(side);
        var arrow = active ? Ui.Icon(sort().Ascending ? Icons.ChevronUp : Icons.ChevronDown, 9) : null;
        // The arrow turns half a circle when the order flips, and fades over to another column.
        if (arrow != null && before is { } was && was != sort())
            if (was.Key == key) arrow.AttachedToVisualTree += (_, _) => Change.Turn(arrow, -180, 160);
            else arrow.AttachedToVisualTree += (_, _) => Change.FadeIn(arrow, 0, 120);
        var row = Ui.Row(3, label, arrow);
        var k = new Key(row, 4) { HorizontalAlignment = side, Height = 24 };
        k.Resting = 0;
        k.Hovering = h => label.Foreground = h || active ? Look.Ink : Look.Secondary;
        k.Click += (_, _) => { change!(sort().Tapped(key)); Show(columns.ShowsPlays); };
        return k.Named(L.T("依{0}排序", text));
    }
}

/// <summary>A list of songs of any kind: heads, lines, keyboard, selection.</summary>
public sealed class TrackList<T> : StackPanel where T : class
{
    private readonly LazyGrid<TrackRow> grid;
    private readonly ColumnHeads? heads;
    private readonly Func<T, RowInfo> describe;
    private readonly Func<T, QueueItem, bool> isCurrent;
    private readonly Action<T> play;
    private IReadOnlyList<T> items = [];
    private T[] snapshot = [];
    private T? selected, flashing;
    private readonly bool showsPlays;

    public TrackList(Func<T, RowInfo> describe, Func<T, QueueItem, bool> isCurrent, Action<T> play, Func<T, IEnumerable<Control>> menu, bool showsHeads = true, Func<TrackSort>? sort = null, Action<TrackSort>? changeSort = null, bool showsPlays = false)
    {
        (this.describe, this.isCurrent, this.play, this.showsPlays) = (describe, isCurrent, play, showsPlays);
        Spacing = 4;
        Focusable = true;
        FocusAdorner = null;
        // A click gives the list the focus, and the page would then scroll until its upper edge is in view.
        AddHandler(RequestBringIntoViewEvent, (_, e) => { if (e.TargetObject == this) e.Handled = true; });
        if (showsHeads) Children.Add(heads = new(sort, changeSort));
        grid = new(() => new TrackRow
        {
            Pressed = r => { Select(r.Index); Focus(NavigationMethod.Pointer); },
            Tapped2 = r => play(items[r.Index]),
            Played = r => { if (App.Model.Player.Current is { } c && isCurrent(items[r.Index], c)) App.Model.Player.TogglePause(); else play(items[r.Index]); },
            Menu = r => menu(items[r.Index]),
        }, (r, i) => { r.Show(i, describe(items[i])); Mark(r, i); }) { CellHeight = Look.RowHeight };
        Children.Add(grid);
    }

    public void Show(IReadOnlyList<T> list)
    {
        // A few lines gone, as after matching: those below close up. Sorting, typing and whole scans are simply there.
        var came = Hand.Moves && IsEffectivelyVisible ? ListChanges.Removals(snapshot, list) : null;
        items = list;
        snapshot = [.. list];
        if (selected != null && !list.Contains(selected)) selected = null;
        heads?.Show(showsPlays);
        if (came != null) grid.Collapse(list.Count, i => came[i]); else grid.Show(list.Count);
    }

    private void Mark(TrackRow r, int i)
    {
        var p = App.Model.Player;
        var current = p.Current is { } c && isCurrent(items[i], c);
        r.Mark(current, current && p.Status == PlaybackStatus.Playing, items[i] == selected, items[i] == flashing);
    }

    public void PlayerChanged() { foreach (var (i, r) in grid.Shown) Mark(r, i); }

    private void Select(int i) { selected = i >= 0 && i < items.Count ? items[i] : null; PlayerChanged(); }

    /// <summary>Scrolls to a line and marks it for a moment.</summary>
    public void Reveal(Predicate<T> which, ScrollViewer scroll)
    {
        var i = items.ToList().FindIndex(which);
        if (i < 0) return;
        flashing = items[i];
        Dispatcher.UIThread.Post(() =>
        {
            var y = grid.TranslatePoint(new(0, grid.CellAt(i).Center.Y), (Visual)scroll.Content!)?.Y ?? 0;
            scroll.Offset = new(0, Math.Max(0, y - scroll.Viewport.Height / 2));
            PlayerChanged();
        }, DispatcherPriority.Loaded);
        DispatcherTimer.RunOnce(() => { flashing = null; PlayerChanged(); }, TimeSpan.FromSeconds(2.5));
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (e.Handled || e.KeyModifiers != KeyModifiers.None) return;
        var at = selected == null ? -1 : items.ToList().IndexOf(selected);
        switch (e.Key)
        {
            case Avalonia.Input.Key.Up or Avalonia.Input.Key.Down when items.Count > 0:
                at = Math.Clamp(at + (e.Key == Avalonia.Input.Key.Up ? -1 : 1), 0, items.Count - 1);
                Select(at);
                grid.BringIntoView(grid.CellAt(at).Inflate(new Thickness(0, Look.RowHeight)));
                e.Handled = true;
                break;
            case Avalonia.Input.Key.Enter when at >= 0 && !describe(items[at]).IsDimmed: play(items[at]); e.Handled = true; break;
            case Avalonia.Input.Key.Escape when selected != null: Select(-1); e.Handled = true; break;
        }
    }
}

/// <summary>The lists that pages use again and again.</summary>
public static class Lists
{
    private static AppModel M => App.Model;

    public static TrackList<LibraryTrack> Files(Func<IReadOnlyList<LibraryTrack>> all, Func<TrackSort>? sort = null, Action<TrackSort>? change = null, bool showsPlays = true, bool showsHeads = true, Func<LibraryTrack, bool>? marks = null)
    {
        void Play(LibraryTrack t) => M.Play(all(), t);
        return new(t => new(t.Title, t.Artist, t.Album, t.Duration, Cover.Of(t), t, IsFavorite: M.IsFavorite(t), Plays: showsPlays ? M.Plays.Count(t.Path) : null, IsLocalOnly: marks?.Invoke(t) == true),
            (t, q) => q.Route == PlaybackRoute.Local && t.Equals(q.Local), Play, t => Commands.Track(t, () => Play(t)), showsHeads, sort, change, showsPlays);
    }

    /// <summary>Songs of Apple Music, with files where there are any.</summary>
    public static TrackList<AlbumSong> Songs(string id, Func<IReadOnlyList<AlbumSong>> all, Func<TrackSort>? sort = null, Action<TrackSort>? change = null, bool isAlbum = false)
    {
        void Play(AlbumSong s, PlaybackRoute? forced = null) => M.Play(all(), s, id, forced);
        RowInfo Describe(AlbumSong s)
        {
            if (s.Apple is not { } e)
            {
                var plays = M.Settings.Preference(id) != RoutePreference.AppleMusicOnly;
                return new(s.Local!.Title, s.Local.Artist, s.Local.Album, s.Local.Duration, Cover.Of(s.Local), plays ? s.Local : null, IsDimmed: !plays, IsFavorite: M.IsFavorite(s.Local), IsLocalOnly: true);
            }
            var match = M.Match(e);
            var preference = M.Settings.Preference(id);
            // Apple Music does not report every length; the file knows it.
            return new(e.Title, e.Artist, e.Album, e.Duration > 0 ? e.Duration : match?.Track.Duration ?? 0, Cover.Of(e), preference == RoutePreference.AppleMusicOnly ? null : match?.Track, match == null, QueueBuilder.Route(match != null, e.IsStreamable, preference) == null, e.IsFavorite);
        }
        return new(Describe, (s, q) => s.Apple is { } e ? q.Stream?.Id == e.Id && q.PlaylistId == id : q.PlaylistId.Length == 0 && s.Local!.Equals(q.Local), s => Play(s),
            s => s.Apple is { } e ? Commands.Entry(e, r => Play(s, r), () => M.Items([s], id), !isAlbum) : Commands.Track(s.Local!, () => Play(s)), true, sort, change);
    }

    public static Key SortMenu(Func<TrackSort> sort, Action<TrackSort> change, string original, bool showsPlays = false)
    {
        TextBlock? label = null;
        void Name() => label!.Text = sort().Key == TrackSortKey.Original ? original : TrackSort.Title(sort().Key);
        var k = Keys.Quiet("", Icons.Sort, label: t => label = t).Tip(L.T("排序方式")).Named(L.T("排序方式"));
        Name();
        void Set(TrackSort s) { change(s); Name(); }
        return k.Menu(() =>
        [
            Menus.Choice(original, sort().Key == TrackSortKey.Original, () => Set(TrackSort.Original)),
            .. TrackSort.Selectable.Concat(showsPlays ? [TrackSortKey.Plays] : []).Select(x => Menus.Choice(TrackSort.Title(x), sort().Key == x, () => Set(new(x, TrackSort.DefaultAscending(x))))),
            Menus.Line,
            Menus.Choice(L.T("遞增"), sort().Ascending, () => Set(sort() with { Ascending = true })),
            Menus.Choice(L.T("遞減"), !sort().Ascending, () => Set(sort() with { Ascending = false })),
        ]);
    }
}
