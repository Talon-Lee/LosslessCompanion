using Avalonia.Animation;
using Avalonia.Input;
using Avalonia.Input.Platform;
using Avalonia.Platform.Storage;
using Avalonia.Threading;

namespace LosslessCompanion.UI;

/// <summary>Sheets lie in the window itself: they darken what is behind and close with Esc.</summary>
public sealed class SheetHost : Panel
{
    private Action? closed;
    private Control? before;
    public bool IsOpen => Children.Count > 0;

    public SheetHost() { IsVisible = false; }

    public void Show(Control content, Action? onClose = null)
    {
        // The next step of the same task changes inside the sheet; closing and opening again would flash.
        if (IsOpen && Children[1] is Border { Child: Border inside })
        {
            closed?.Invoke();
            closed = onClose;
            inside.Child = content;
            Dispatcher.UIThread.Post(() => (Find(content) ?? content).Focus(), DispatcherPriority.Loaded);
            return;
        }
        before = TopLevel.GetTopLevel(this)?.FocusManager?.GetFocusedElement() as Control;
        closed = onClose;
        var shade = new Border { Background = new SolidColorBrush(Colors.Black, Look.IsDark ? 0.5 : 0.3), Opacity = 0, Transitions = [Ui.Fade(OpacityProperty, Motion.Page)] };
        shade.PointerPressed += (_, _) => Close();
        var sheet = new Border
        {
            Background = Look.Background, CornerRadius = new(11), ClipToBounds = false, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Margin = new(24, 48, 24, 24),
            BoxShadow = BoxShadows.Parse("0 12 48 0 #55000000"), BorderBrush = Look.InkAt(0.12), BorderThickness = new(Look.IsDark ? 1 : 0), Child = new Border { CornerRadius = new(11), ClipToBounds = true, Child = content },
            Opacity = 0, Transitions = [Ui.Fade(OpacityProperty, Motion.Page)],
        };
        KeyboardNavigation.SetTabNavigation(sheet, KeyboardNavigationMode.Cycle);
        Children.Add(shade);
        Children.Add(sheet);
        IsVisible = true;
        Dispatcher.UIThread.Post(() => { shade.Opacity = 1; sheet.Opacity = 1; (Find(content) ?? content).Focus(); }, DispatcherPriority.Loaded);
    }

    private static Control? Find(Control c) => c is TextBox or Key { IsEffectivelyEnabled: true } ? c : c switch
    {
        Panel p => p.Children.Select(Find).FirstOrDefault(x => x != null), Decorator d => d.Child == null ? null : Find(d.Child), _ => null,
    };

    public void Close()
    {
        if (!IsOpen) return;
        Children.Clear();
        IsVisible = false;
        before?.Focus();
        before = null;
        var c = closed;
        closed = null;
        c?.Invoke();
    }

    protected override void OnKeyDown(KeyEventArgs e) { base.OnKeyDown(e); if (e.Key == Avalonia.Input.Key.Escape && !e.Handled) { Close(); e.Handled = true; } }
}

public static class Dialogs
{
    private static SheetHost Host => App.Window.Sheets;
    public static void Close() => Host.Close();

    public static async Task<string?> PickFolder(string title)
    {
        var start = App.Model.Settings.LibraryFolders.FirstOrDefault(Directory.Exists);
        var storage = App.Window.StorageProvider;
        var from = start == null ? null : await storage.TryGetFolderFromPathAsync(start);
        var picked = await storage.OpenFolderPickerAsync(new() { Title = title, SuggestedStartLocation = from });
        return picked.Count > 0 ? picked[0].TryGetLocalPath() : null;
    }

    public static async Task AddLibraryFolder()
    {
        if (await PickFolder(L.T("選擇要加入音樂庫的資料夾")) is not { } folder) return;
        var m = App.Model;
        // The folder that was only a guess gives way to the first real choice.
        var kept = m.Library.Tracks.Count == 0 && m.Settings.LibraryFolders.Count == 1 ? [] : m.Settings.LibraryFolders;
        m.SetFolders([.. kept, folder]);
    }

    public static async Task AddFolderPlaylist()
    {
        if (await PickFolder(L.T("選擇音樂庫裡的資料夾")) is not { } folder) return;
        var m = App.Model;
        if (!m.Settings.LibraryFolders.Any(r => Paths.Same(r, folder) || Paths.IsInside(folder, r))) { Say(L.T("這個資料夾不在音樂庫裡"), L.T("請先到設定把它加入本地音樂資料夾。")); return; }
        App.Nav.Go(new Destination.Folder(m.Folders.Add(folder).Id));
    }

    private static Control Frame(string title, Control? body, double width, params Control[] buttons)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, HorizontalAlignment = HorizontalAlignment.Right };
        row.Children.AddRange(buttons);
        return Ui.Column(16, Ui.Text(title, 15, FontWeight.SemiBold, wraps: true), body, row).With(p => { p.Width = width; p.Margin = new(22); });
    }

    public static void Say(string title, string text) => Host.Show(Frame(title, Ui.Text(text, 13, brush: Look.Secondary, wraps: true), 380, Keys.Pill(L.T("完成"), null, Close, true)));

    public static void Ask(string title, string text, string action, Action act, bool destroys = false)
    {
        var go = Keys.Pill(action, null, () => { Close(); act(); }, !destroys);
        if (destroys) foreach (var t in ((Panel)((Panel)go.Content!).Children[2]).Children.OfType<TextBlock>()) t.Foreground = Look.Of(Slot.Red);
        Host.Show(Frame(title, Ui.Text(text, 13, brush: Look.Secondary, wraps: true), 400, Keys.Pill(L.T("取消"), null, Close), go));
    }

    public static Task Rename(string title, string value, Action<string> done)
    {
        var field = new SearchField(L.T("名稱"), _ => { }) { Text = value };
        ((Grid)field.Child!).ColumnDefinitions[0].Width = new(10);
        ((Grid)field.Child!).Children[0].IsVisible = false;
        void Save() { var name = field.Text.Trim(); if (name.Length == 0) return; Close(); done(name); }
        field.Box.KeyDown += (_, e) => { if (e.Key == Avalonia.Input.Key.Enter) { e.Handled = true; Save(); } };
        Host.Show(Frame(title, field, 380, Keys.Pill(L.T("取消"), null, Close), Keys.Pill(L.T("儲存"), null, Save, true)));
        field.Box.SelectAll();
        return Task.CompletedTask;
    }

    public static async Task Copy(string text) { if (App.Window.Clipboard is { } c) await c.SetTextAsync(text); }
}

/// <summary>Head, search field, candidates and buttons: the form that both matching sheets share.</summary>
file static class MatchSheet
{
    public const double Width = 680, Height = 600;

    public static Control Make(Control head, Control? note, Control search, Control list, Control foot)
    {
        search.Margin = new(16, 12, 16, 6);
        var g = Ui.Rows("Auto,1,Auto,Auto,*,1,Auto", head.Margin(16, 16, 16, 16), Ui.Line(), note, search, list, Ui.Line(), foot.Margin(14, 14, 14, 14));
        g.Width = Width;
        g.Height = Height;
        return g;
    }

    public static Control Head(Cover cover, string kind, string title, string line, string facts, string? count = null)
    {
        var art = new ArtworkView(72, Look.ArtworkRadius);
        art.Show(cover);
        return Ui.Columns("Auto,14,*,8,Auto", art, null, Ui.Column(3, Ui.Text(kind, 11, FontWeight.Medium, Look.Secondary), Ui.Text(title, 15, FontWeight.SemiBold), Ui.Text(line, 12, brush: Look.Secondary), Ui.Digits(facts, 11)).With(s => s.VerticalAlignment = VerticalAlignment.Center),
            null, count == null ? null : Ui.Digits(count, 12));
    }

    public static Control Candidate(Cover cover, string title, string? tag, string line, string? reasons, string? warning, double seconds, LibraryTrack? quality, bool canLink, Action link)
    {
        var art = new ArtworkView(44, Look.SmallArtworkRadius);
        art.Show(cover);
        var text = Ui.Column(2, Ui.Row(6, Ui.Text(title, 13, FontWeight.Medium).With(t => t.MaxWidth = 360), tag == null ? null : Tags.Outline(tag, false)), Ui.Text(line, 12, brush: Look.Secondary),
            reasons is { Length: > 0 } ? Ui.Text(reasons, 11, brush: Look.Secondary) : null, warning == null ? null : Ui.Text(warning, 11, brush: Look.Orange));
        text.VerticalAlignment = VerticalAlignment.Center;
        var go = Keys.Pill(L.T("連結"), null, link, compact: true).Named(L.T("連結到 {0}", title));
        go.IsEnabled = canLink;
        return new Rowed(Ui.Columns("Auto,12,*,8,Auto,12,Auto,12,Auto", art, null, text, null, quality == null ? null : Tags.Quality(quality), null, Ui.Digits(Format.Time(seconds), 12), null, go).Margin(8, 8, 8, 8));
    }

    public static ScrollViewer Scrolled(IEnumerable<Control> rows) { var s = new StackPanel { Margin = new(10, 0, 10, 8) }; s.Children.AddRange(rows); return new() { Content = s }; }
}

public static class ReviewDialog
{
    public static void Show(IReadOnlyList<LibraryTrack> tracks)
    {
        var m = App.Model;
        if (tracks.Count == 0) return;
        if (!m.HasMusicLibrary) { Dialogs.Say(L.T("還沒有同步 Apple Music 資料庫"), L.T("同步 Apple Music 資料庫後才能比對。請開啟 Apple Music。")); return; }
        var at = 0;
        var toward = 0;

        void Move(int to) { toward = Math.Sign(to - at); at = to; Render(); }
        void Next() { if (at + 1 < tracks.Count) Move(at + 1); else Dialogs.Close(); }

        void Render()
        {
            var t = tracks[at];
            var list = new Panel();
            void Fill(string query)
            {
                var found = query.Length == 0 ? m.Suggester.Suggestions(t) : m.Suggester.Search(query, t);
                list.Children.Clear();
                if (found.Count == 0)
                {
                    list.Children.Add(Ui.Column(6, Ui.Icon(Icons.PlaylistIcon, 30, Look.Tertiary), Ui.Text(L.T(query.Length == 0 ? "沒有相近的歌曲" : "找不到符合的歌曲"), 15, FontWeight.SemiBold).At(HorizontalAlignment.Center),
                        Ui.Text(L.T(query.Length == 0 ? "可以用歌名或歌手搜尋，或標記為僅本地。" : "換個歌名或歌手試試。"), 12, brush: Look.Secondary).At(HorizontalAlignment.Center)).At(HorizontalAlignment.Center));
                    return;
                }
                list.Children.Add(MatchSheet.Scrolled(found.Select(s =>
                {
                    var other = m.Match(s.Entry) is { } x && !x.Track.Equals(t) ? L.T("目前對應 {0}，連結後改用這個檔案", System.IO.Path.GetFileName(x.Track.Path)) : null;
                    return MatchSheet.Candidate(Cover.Of(s.Entry), s.Entry.Title, s.IsLikely ? L.T("很可能") : null, $"{s.Entry.Artist} — {s.Entry.Album}", MatchReason.Summary(s.Evaluation.Reasons), other, s.Entry.Duration, null, true, () => { m.Review.Link((t, s.Entry)); Next(); });
                })));
            }
            var search = new SearchField(L.T("搜尋 Apple Music 資料庫"), Fill);
            Fill("");
            var certain = m.CertainLinks(tracks.Skip(at).Where(x => m.ReviewOf(x) == ReviewKind.Unmatched));
            var left = Ui.Row(10, Keys.Pill(L.T("僅本地，不再提示"), null, () => { m.Review.MarkLocalOnly([t.Path]); Next(); }),
                certain.Count < 2 ? null : Keys.Pill(L.T("連結全部相符（{0} 首）", certain.Count), null, () => Dialogs.Ask(L.T("一次連結 {0} 首？", certain.Count),
                    L.T("這些曲目的歌名、歌手、專輯與長度都和 Apple Music 的歌曲相符。之後可以在「已校閱」逐一復原。"), L.T("全部連結"), () => m.Review.Link([.. certain]))));
            var back = Keys.Pill(L.T("上一首"), null, () => Move(at - 1));
            back.IsEnabled = at > 0;
            var head = MatchSheet.Head(Cover.Of(t), L.T("本地音檔"), t.Title, $"{t.Artist} — {t.Album}", $"{Format.Time(t.Duration)}{L.Comma}{Format.Spec(t.SampleRate, t.Bits)}{L.Comma}{System.IO.Path.GetFileName(t.Path)}", tracks.Count > 1 ? L.T("第 {0} / {1} 首", at + 1, tracks.Count) : null);
            App.Window.Sheets.Show(MatchSheet.Make(head, null, search, list, Ui.Columns("*,Auto", left, Ui.Row(10, back, Keys.Pill(L.T("略過"), null, Next), Keys.Pill(L.T("完成"), null, Dialogs.Close, true)))));
            // The next song comes in from the right, the one before from the left.
            if (toward != 0) foreach (var part in new[] { head, list }) { Change.FadeIn(part, 0, 200); Change.Slide(part, toward * 6, 200); }
            toward = 0;
        }
        Render();
    }
}

public static class PickerDialog
{
    public static void Show(MusicEntry e)
    {
        var m = App.Model;
        var current = m.Match(e);
        var byPlace = false;
        var closed = false;
        LocalMatchCandidates? all = null;
        var list = new Panel();
        var notice = new Panel();
        SearchField search = null!;
        Segmented<bool> mode = null!;
        void Link(LibraryTrack t) { m.Review.Link((t, e)); Dialogs.Close(); }

        void Fill()
        {
            if (all == null) return;
            var query = search.Text;
            var location = byPlace ? FileLocation.Parse(query) : null;
            var found = !byPlace ? all.Search(query) : location == null ? [] : all.Search(location);
            // A translated title has nothing alike; the file is usually beside the other songs of the album.
            var folders = found.Count == 0 && query.Trim().Length == 0;
            if (folders) found = all.Files(m.LocalFolders(e));
            list.Children.Clear();
            if (found.Count == 0)
            {
                var (title, text) = !byPlace ? ("找不到符合的本地音樂", "換個歌名或歌手試試，或改用檔案位置找。")
                    : query.Length == 0 ? ("用檔案位置找", "輸入資料夾或檔名的一部分，或貼上完整路徑。") : ("音樂資料夾裡沒有這個位置", "檔案在別的地方時，可以從檔案總管選擇。");
                list.Children.Add(Ui.Column(6, Ui.Icon(byPlace ? Icons.Open : Icons.PlaylistIcon, 30, Look.Tertiary), Ui.Text(L.T(title), 15, FontWeight.SemiBold).At(HorizontalAlignment.Center),
                    Ui.Text(L.T(text), 12, brush: Look.Secondary).At(HorizontalAlignment.Center)).At(HorizontalAlignment.Center).With(c => c.VerticalAlignment = VerticalAlignment.Center));
                return;
            }
            var rows = found.Select(c =>
            {
                var isCurrent = c.Track.Equals(current?.Track);
                // A file holds one link by hand, so say so before it is taken away from another song.
                var other = m.Review.Decisions.Links.GetValueOrDefault(c.Track.Path) is { } l && l.TrackId != e.TrackId ? L.T("已連結到「{0}」，連結後改給這首歌", l.Title) : null;
                // Say what was searched by: why it is alike, or where the file is.
                var detail = !byPlace && !folders ? MatchReason.Summary(c.Evaluation.Reasons) : FileLocation.DisplayPath(c.Track.Path, m.Settings.LibraryFolders);
                return MatchSheet.Candidate(Cover.Of(c.Track), c.Track.Title, isCurrent ? L.T("目前配對") : c.Evaluation.IsLikely ? L.T("很可能") : null, $"{c.Track.Artist} — {c.Track.Album}", detail, other, c.Track.Duration, c.Track, !isCurrent, () => Link(c.Track))
                    .Tip(c.Track.Path).Context(() => [Menus.Item(L.T("在檔案總管中顯示"), () => Explorer.Reveal(c.Track.Path))]);
            });
            if (folders) rows = rows.Prepend(Ui.Text(L.T("這張專輯其他歌曲所在的資料夾"), 11, FontWeight.Medium, Look.Secondary).Margin(8, 4, 8, 4));
            list.Children.Add(MatchSheet.Scrolled(rows));
        }

        void Mode(bool place)
        {
            byPlace = place;
            search.Box.PlaceholderText = L.T(place ? "輸入資料夾、檔名，或貼上路徑" : "搜尋本地音樂");
            Fill();
        }
        search = new(L.T("搜尋本地音樂"), query =>
        {
            // A whole path was pasted: that can only mean the place.
            if (!byPlace && FileLocation.Parse(query)?.PathStart != null) { mode.Set(true); Mode(true); }
            else Fill();
        });
        mode = new(L.T("搜尋方式"), [false, true], false, x => L.T(x ? "檔案位置" : "歌曲資訊"), Mode);

        // A file picked in File Explorer that cannot be linked yet.
        string? chosen = null;
        var waits = false;
        void Choose(string path)
        {
            var status = m.Library.Status(path, m.Settings.LibraryFolders);
            if (status.Track is { } t) { Link(t); return; }
            chosen = path;
            Notice(status);
        }
        void Notice(FileStatus status)
        {
            notice.Children.Clear();
            if (chosen is not { } path) return;
            var name = System.IO.Path.GetFileName(path);
            Control text = waits ? Ui.Text(L.T("正在掃描「{0}」，完成後會自動連結", name), 12, wraps: true)
                : Ui.Column(2, Ui.Text(name, 12, FontWeight.Medium), Ui.Text(status.State switch
                {
                    FileState.Outside => L.T("檔案不在音樂資料夾裡。加入它所在的資料夾並掃描後，就能連結。"),
                    FileState.Unscanned => L.T("音樂庫還沒有這個檔案，重新掃描後就能連結。"),
                    _ => L.T("這個檔案不能以 Bit-Perfect 播放：{0}", status.Reason ?? ""),
                }, 12, brush: Look.Orange, wraps: true));
            var go = waits || status.State == FileState.Unplayable ? null : Keys.Pill(L.T(status.State == FileState.Outside ? "加入這個資料夾" : "重新掃描"), null, () =>
            {
                waits = true;
                Notice(status);
                if (status.State == FileState.Outside) m.SetFolders([.. m.Settings.LibraryFolders, System.IO.Path.GetDirectoryName(path)!]); else m.Scan();
            }, compact: true);
            notice.Children.Add(new Border { Background = Look.InkAt(0.04), Padding = new(16, 8), Child = Ui.Columns("*,8,Auto,8,Auto", text, null, go, null, Keys.Round(Icons.Dismiss, 20, 11, () => { chosen = null; waits = false; notice.Children.Clear(); }, L.T("關閉"), brush: Look.Secondary)) });
        }
        void Scanned()
        {
            if (closed || !waits || m.IsScanning || chosen is not { } path) return;
            waits = false;
            Choose(path);
        }
        async Task PickFile()
        {
            var storage = App.Window.StorageProvider;
            var start = m.LocalFolders(e).Order(NaturalOrder.Shared).FirstOrDefault() ?? m.Settings.LibraryFolders.FirstOrDefault(Directory.Exists);
            var picked = await storage.OpenFilePickerAsync(new()
            {
                Title = L.T("選擇「{0}」的本地檔案", e.Title), SuggestedStartLocation = start == null ? null : await storage.TryGetFolderFromPathAsync(start),
                FileTypeFilter = [new(L.T("音檔")) { Patterns = ["*.flac", "*.m4a", "*.wav", "*.aif", "*.aiff", "*.caf", "*.alac"] }, new(L.T("全部")) { Patterns = ["*"] }],
            });
            if (!closed && picked.Count > 0 && picked[0].TryGetLocalPath() is { } path) { waits = false; Choose(path); }
        }

        Control? note = null;
        if (current != null)
            note = new Border { Background = Look.InkAt(0.04), Padding = new(16, 8), Child = Ui.Columns("Auto,8,*,8,Auto,8,Auto", Ui.Text(L.T("目前配對"), 11, FontWeight.Medium, Look.Secondary), null, Ui.Text($"{current.Track.Title} — {current.Track.Album}", 12), null, Tags.Quality(current.Track), null,
                current.Confidence == MatchConfidence.Manual ? Keys.Pill(L.T("取消連結"), null, () => { m.Review.Undo(current.Track.Path); Dialogs.Close(); }, compact: true) : null) }.Tip(current.Track.Path);
        m.StatusChanged += Scanned;
        var line = Ui.Columns("Auto,10,*", mode, null, search);
        App.Window.Sheets.Show(MatchSheet.Make(MatchSheet.Head(Cover.Of(e), "Apple Music", e.Title, $"{e.Artist} — {e.Album}", Format.Time(e.Duration)), note, line, Ui.Rows("*,Auto", list, notice),
            Ui.Columns("Auto,*,Auto", Keys.Pill(L.T("從檔案總管選擇…"), null, () => _ = PickFile()), null, Keys.Pill(L.T("取消"), null, Dialogs.Close))), () => { closed = true; m.StatusChanged -= Scanned; });
        _ = Load();

        async Task Load()
        {
            all = await m.LocalCandidates(e);
            if (!closed) Fill();
        }
    }
}

/// <summary>Several folders shown as one album. Only the display changes.</summary>
public static class MergeDialog
{
    public static void Show(AlbumGroup album)
    {
        var m = App.Model;
        var all = AlbumMergePlanner.Candidates(album, m.Index.Albums);
        var chosen = new HashSet<string>(Paths.Comparer);
        var name = new SearchField(L.T("合併後的名稱"), _ => { }) { Text = album.Title };
        ((Grid)name.Child!).ColumnDefinitions[0].Width = new(10);
        ((Grid)name.Child!).Children[0].IsVisible = false;
        var warning = Ui.Text("", 12, brush: Look.Orange, wraps: true);
        var go = Keys.Pill(L.T("合併專輯"), null, () => { Dialogs.Close(); var others = all.Where(a => chosen.Contains(a.Id)).ToList(); m.Merges.Merge(album.Id, others.Select(a => a.Id), name.Text.Trim() is { Length: > 0 } n && n != album.Title ? n : null, MergedContents.Of(others.Prepend(album).SelectMany(a => a.Tracks))); }, true);
        List<AlbumGroup> shown = [];
        var grid = new LazyGrid<Panel>(() => new Panel(), (p, i) =>
        {
            var a = shown[i];
            var art = new ArtworkView(40, Look.SmallArtworkRadius);
            art.Show(Cover.Of(a.Representative));
            var check = new Check("", chosen.Contains(a.Id), on => { if (on) chosen.Add(a.Id); else chosen.Remove(a.Id); Update(); });
            var row = Ui.Columns("Auto,12,Auto,12,*,12,Auto", check, null, art, null, Ui.Column(1, Ui.Text(a.Title, 13, FontWeight.Medium), Ui.Text($"{a.Artist} · {a.Folder}", 12, brush: Look.Secondary)).With(s => s.VerticalAlignment = VerticalAlignment.Center), null, Ui.Digits(L.T("{0} 首", a.Tracks.Count), 12));
            row.Height = 54;
            var line = new Rowed(row.Margin(10, 0));
            line.PointerPressed += (_, _) => check.IsChecked = check.IsChecked != true;
            p.Children.Clear();
            p.Children.Add(line);
        }) { CellHeight = 54 };
        void Update()
        {
            go.IsEnabled = chosen.Count > 0;
            var twice = AlbumMergePlanner.DuplicateCount(all.Where(a => chosen.Contains(a.Id)).Prepend(album));
            warning.IsVisible = chosen.Count > 0 && twice > 0;
            warning.Text = L.T("有 {0} 首歌名重複，可能是同一張專輯的另一個版本，合併後會出現兩次", twice);
        }
        void Fill(string query)
        {
            var words = SearchText.Tokens(query);
            shown = all.Where(a => words.Length == 0 || SearchText.Normalize(string.Join('\n', a.Title, a.Artist, a.Folder)) is var k && words.All(w => k.Contains(w, StringComparison.Ordinal))).ToList();
            grid.Show(shown.Count);
        }
        var search = new SearchField(L.T("搜尋專輯、歌手或資料夾"), Fill);
        Fill("");
        Update();
        var body = Ui.Rows("Auto,Auto,*,1,Auto", Ui.Column(8, Ui.Text(L.T("合併《{0}》", album.Title), 15, FontWeight.SemiBold), Ui.Text(L.T("只改變 App 裡的顯示，檔案留在原位，隨時可以取消合併。"), 12, brush: Look.Secondary, wraps: true), name).Margin(16, 16, 16, 12), search.Margin(16, 0, 16, 8),
            new ScrollViewer { Content = grid, Padding = new(10, 0) }, Ui.Line(), Ui.Columns("*,12,Auto", warning, null, Ui.Row(10, Keys.Pill(L.T("取消"), null, Dialogs.Close), go)).Margin(14, 14, 14, 14));
        body.Width = 620;
        body.Height = 580;
        App.Window.Sheets.Show(body);
    }
}

/// <summary>Says what goes into the archive before anything is written, and shows how far it is.</summary>
public static class ExportDialog
{
    public static void Show(string title, IReadOnlyList<AlbumGroup> albums)
    {
        var plays = App.Model.Plays;
        var records = albums.SelectMany(a => a.Tracks).Select(t => t.Path).Distinct(Paths.Comparer).ToDictionary(p => p, plays.Of, Paths.Comparer);
        var stop = new CancellationTokenSource();
        List<ExportEntry> entries = [];
        var text = Ui.Text(" ", 13, brush: Look.Secondary, wraps: true);
        var state = new Panel { MinHeight = 18 };
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, HorizontalAlignment = HorizontalAlignment.Right };
        void Buttons(params Control[] keys) { buttons.Children.Clear(); buttons.Children.AddRange(keys); }
        void State(Control? c) { state.Children.Clear(); if (c != null) state.Children.Add(c); }
        Key go = null!;
        go = Keys.Pill(L.T("選擇位置並開始"), null, () => _ = Start(), true);
        go.IsEnabled = false;
        void Ready() => Buttons(Keys.Pill(L.T("取消"), null, Dialogs.Close), go);

        async Task Start()
        {
            var picked = await App.Window.StorageProvider.SaveFilePickerAsync(new() { SuggestedFileName = FileNames.Sanitized(title), DefaultExtension = "zip", FileTypeChoices = [new("ZIP") { Patterns = ["*.zip"] }], ShowOverwritePrompt = true });
            if (picked?.TryGetLocalPath() is not { } target || stop.IsCancellationRequested) return;
            var bar = new ProgressBar { Minimum = 0, Maximum = 1, Height = 4, MinHeight = 4, Foreground = Look.Accent, Background = Look.InkAt(0.12), VerticalAlignment = VerticalAlignment.Center };
            State(bar);
            Buttons(Keys.Pill(L.T("取消"), null, () => { stop.Cancel(); stop = new(); }));
            var cancel = stop.Token;
            var shown = 0.0;
            try
            {
                await Task.Run(() => AlbumExport.Write(entries, target, f => { if (f - shown < 0.005 && f < 1) return; shown = f; Dispatcher.UIThread.Post(() => bar.Value = f); }, cancel));
                var tick = new DrawnCheck(false, 17, round: true, outline: false);
                State(Ui.Row(7, tick, Ui.Text(Path.GetFileName(target), 13)));
                Dispatcher.UIThread.Post(() => tick.Set(true, true), DispatcherPriority.Loaded);
                Buttons(Keys.Pill(L.T("在檔案總管中顯示"), null, () => Explorer.Reveal(target)), Keys.Pill(L.T("完成"), null, Dialogs.Close, true));
            }
            catch (OperationCanceledException) { State(null); Ready(); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { State(Ui.Text(e.Message, 12, brush: Look.Orange, wraps: true)); Ready(); }
        }

        Ready();
        App.Window.Sheets.Show(Ui.Column(14, Ui.Column(3, Ui.Text(L.T("輸出打包"), 15, FontWeight.SemiBold), Ui.Text(title, 12, brush: Look.Secondary)), text, state, buttons).With(p => { p.Width = 420; p.Margin = new(22); }), () => stop.Cancel());
        _ = Prepare();

        async Task Prepare()
        {
            entries = await Task.Run(() => AlbumExport.Plan(albums, records.GetValueOrDefault));
            text.Text = L.T("{0} 張專輯，{1} 首歌曲，共 {2}。音檔不壓縮也不轉檔，封面圖一起打包，並附上播放次數清單。", albums.Count, albums.Sum(a => a.Tracks.Count), AlbumExport.ByteText(entries.Sum(e => e.Size)));
            go.IsEnabled = true;
        }
    }
}
