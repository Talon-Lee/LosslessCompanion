using Avalonia.Animation;
using Avalonia.Controls.Primitives;
using Avalonia.Input;

namespace LosslessCompanion.UI;

public sealed class Sidebar : Panel
{
    private sealed record Item(Destination To, Key Row, TextBlock Label, IconView Icon, RollingText? Count);
    private readonly List<Item> items = [];
    private readonly StackPanel rows = new();
    private readonly SelectionLight light = new(lightsEdge: true), below = new();
    private SelectionLight? lit;
    private readonly ScrollViewer list;
    private HashSet<string>? folders;
    private readonly TextBlock status = Ui.Digits("", 11);
    private readonly Key update;
    private TextBlock updateText = null!;
    private readonly SearchField search;
    private readonly Key back;
    private readonly Item settings;
    private string signature = "";
    private Destination? shown;
    private int statusKind = -1;
    private Destination before = new Destination.Section(Place.Home);

    public Sidebar()
    {
        Background = Look.Sidebar;
        search = new(L.T("搜尋"), Search);
        back = Keys.Round(Icons.ChevronLeft, 28, 15, App.Nav.Back, L.T("返回"), brush: Look.Secondary).Tip(L.Hint(L.T("返回"), "Alt+←"));
        settings = Row(new Destination.Section(Place.Settings), L.T("設定"), Icons.Settings);
        settings.Row.Margin = new(Look.SelectionInset, 0);
        // Only there when a new version waits; it leads to where it can be installed.
        update = Keys.Quiet("", null, SettingsPage.OpenUpdates, false, t => { updateText = t; t.FontSize = 11; });
        update.Margin = new(10, 0, 10, 0);
        update.HorizontalAlignment = HorizontalAlignment.Left;
        update.IsVisible = false;
        var top = new Panel { Height = 44, Background = Brushes.Transparent, Children = { Ui.Row(4, back, Ui.Text("Lossless Companion", 12, FontWeight.Medium, Look.Secondary)).Margin(10, 6, 0) } };
        Avalonia.Controls.Chrome.WindowDecorationProperties.SetElementRole(top, WindowDecorationsElementRole.TitleBar);
        Avalonia.Controls.Chrome.WindowDecorationProperties.SetElementRole(back, WindowDecorationsElementRole.User);
        list = new() { Content = Ui.Layers(light, rows), HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, Padding = new(0, 2, 0, 12) };
        Children.Add(Ui.Rows("Auto,Auto,*,Auto", top, search.Margin(8, 2, 8, 8), list,
            Ui.Column(2, Ui.Layers(below, settings.Row), status.Margin(18, 2, 12, 4), update).Margin(0, 6, 0, 8)));
        rows.LayoutUpdated += (_, _) => Light(false);
        settings.Row.LayoutUpdated += (_, _) => Light(false);
    }

    private Item Row(Destination to, string name, string icon, Func<IEnumerable<Control>>? menu = null, bool counts = false)
    {
        var i = (IconView)Ui.Icon(icon, 18, Look.Secondary);
        var label = Ui.Text(name, 13, brush: Look.Secondary);
        var count = counts ? new RollingText() : null;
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
        var kind = m.IsScanning ? 0 : m.MusicSync == SyncState.Working ? 1 : 2;
        var line = m.IsScanning ? L.T("正在掃描本地音檔") + (m.ScanProgress.Total > 0 ? $" {Format.Count(m.ScanProgress.Done)} / {Format.Count(m.ScanProgress.Total)}" : "")
            : m.MusicSync == SyncState.Working ? L.T("正在同步 Apple Music") : L.T("{0} 首本地音檔", Format.Count(m.Library.Tracks.Count));
        // The count of a scan runs on by itself; only another kind of news changes over.
        if (kind == 0 && statusKind == 0) status.Text = line; else Change.Reword(status, line);
        statusKind = kind;
        status.Tip(m.MusicProblem);
        update.IsVisible = App.Updates.Ready != null;
        if (App.Updates.Ready is { } ready) { updateText.Text = L.T("新版本 {0} 已下載", ready.Version); update.Named(updateText.Text); }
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
            foreach (var p in m.Folders.Playlists)
            {
                var item = Row(new Destination.Folder(p.Id), p.Name, Icons.Folder, () => FolderPage.Actions(p));
                Add(item);
                if (folders?.Contains(p.Id) == false && Hand.Moves) Grow(item.Row);
            }
            folders = m.Folders.Playlists.Select(p => p.Id).ToHashSet();
            rows.Children.Add(Section("Apple Music").Margin(18, 16, 10, 5));
            Add(Row(new Destination.Section(Place.MusicRecent), L.T("最近加入"), Icons.Clock));
            foreach (var p in m.Music.Playlists) Add(Row(new Destination.Playlist(p.Id), p.Name, p.IsSmart ? Icons.Settings : Icons.PlaylistIcon));
        }
        void Count(Place p, int n) { var i = items.FirstOrDefault(i => i.To == new Destination.Section(p)); if (i?.Count != null) i.Count.Text = n > 0 ? Format.Count(n) : ""; }
        Count(Place.Unmatched, m.HasMusicLibrary ? m.Index.UnmatchedTracks.Count - m.Index.Duplicates.Count : 0);
        Count(Place.LocalOnly, m.Index.LocalOnlyTracks.Count);
        var slides = shown != null && !Equals(shown, App.Nav.Root) && !Hand.IsKeyboard;
        var changed = !Equals(shown, App.Nav.Root);
        shown = App.Nav.Root;
        if (changed) Light(slides, true);
        foreach (var i in items.Append(settings))
        {
            var on = Equals(i.To, shown);
            Transitions? Ink(AvaloniaProperty p) => slides ? [new BrushTransition { Property = p, Duration = Motion.Ms(150) }] : null;
            (i.Label.Transitions, i.Icon.Transitions) = (Ink(TextBlock.ForegroundProperty), Ink(IconView.FillProperty));
            i.Label.Foreground = i.Icon.Fill = on ? Look.Ink : Look.Secondary;
            i.Label.FontWeight = on ? FontWeight.Medium : FontWeight.Normal;
            // The row that was pressed stays lit until the surface has come over it.
            if (changed || !on) i.Row.Cover(on, slides && on && lit != null ? lit.Arrival : TimeSpan.Zero);
        }
        if (!changed) Light(false);
    }

    /// <summary>A new playlist of a folder: the rows below make room first, then it fades in.</summary>
    private static void Grow(Key row)
    {
        Change.Animate(row, HeightProperty, 0, Look.SelectionHeight, 180);
        Change.Animate(row, OpacityProperty, 0, 1, 140, delay: 70);
    }

    /// <summary>The list and "Settings" below lie on two panels: between them the surface fades and only the light walks over.</summary>
    private void Light(bool slides, bool chooses = false)
    {
        var item = items.Append(settings).FirstOrDefault(i => Equals(i.To, shown));
        if (item == null) { if (chooses) { light.Hide(!Hand.IsKeyboard); below.Hide(!Hand.IsKeyboard); lit = null; } return; }
        var r = item.Row.Bounds;
        if (r.Height <= 0 || r.Width <= 0) return;
        var on = item == settings ? below : light;
        var old = lit;
        lit = on;
        if (!chooses && old == on) { on.Carry(r); return; }
        var other = on == light ? below : light;
        if (!slides) { other.Hide(false); on.Jump(r); return; }
        if (Motion.Reduced || old == null || old == light && !Seen(old.Target)) { other.Hide(true); on.Fade(r); return; }
        if (old == on) { if (Seen(r)) on.Slide(r); else on.Fade(r); return; }
        var down = on == below ? 1 : -1;
        old.Leave(down);
        on.Arrive(r, -down);
    }

    /// <summary>A row out of sight is not slid from: the surface would shoot out of the edge.</summary>
    private bool Seen(Rect r) => r.Center.Y > list.Offset.Y - r.Height / 2 && r.Center.Y < list.Offset.Y + list.Viewport.Height + r.Height / 2;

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
