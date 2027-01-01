using Avalonia.Threading;

namespace LosslessCompanion.UI;

public sealed class SettingsPage : Page
{
    private enum Category { Library, Appearance, Playback, Meters, AppleMusic, Review, Shortcuts, About }
    /// <summary>One line of a page, and one entry of the directory.</summary>
    private sealed record Item(Category In, string Title, string? Detail, Func<Control?> Control, bool IsWide = false, string Words = "");
    private static Category current = Category.Library;

    private readonly StackPanel directory = new() { Spacing = 2 };
    private readonly SelectionLight light = new();
    private bool isLit;
    private readonly StackPanel form = new() { Spacing = 18, };
    private readonly SearchField search;
    private readonly Key pick;
    private readonly TextBlock picked = Ui.Text("", 20, FontWeight.SemiBold);
    private readonly Dictionary<Category, Control> rows = [];
    private List<Item> items = [];
    private string? flash;

    private new static string Name(Category c) => L.T(c switch
    {
        Category.Library => "音樂庫", Category.Appearance => "外觀與語言", Category.Playback => "播放與輸出", Category.Meters => "波形與 VU 錶", Category.AppleMusic => "Apple Music", Category.Review => "校閱與整理", Category.Shortcuts => "快捷鍵", _ => "關於",
    });
    private static string Icon(Category c) => c switch
    {
        Category.Library => Icons.Folder, Category.Appearance => Icons.Color, Category.Playback => Icons.Speaker, Category.Meters => Icons.Wave, Category.AppleMusic => Icons.Note, Category.Review => Icons.Checklist, Category.Shortcuts => Icons.Keyboard, _ => Icons.Info,
    };

    public SettingsPage()
    {
        search = new(L.T("搜尋設定"), _ => Directory());
        var side = Ui.Column(10, search, Ui.Layers(light, directory));
        side.Width = 204;
        side.VerticalAlignment = VerticalAlignment.Top;
        // With the queue open in a small window there is no room for two columns: the directory folds into the heading.
        pick = new Key(Ui.Row(6, picked, Ui.Icon(Icons.ChevronUpDown, 14, Look.Secondary)).Margin(8, 0), Look.SelectionRadius) { Height = 32, Margin = new(-8, 0), HorizontalAlignment = HorizontalAlignment.Left, IsVisible = false }
            .Named(L.T("設定")).Menu(() => Enum.GetValues<Category>().Select(c => Menus.Choice(Name(c), c == current, () => Show(c))));
        var columns = Ui.Columns("Auto,36,*", side, null, Ui.Column(18, pick, form)).With(g => g.ColumnDefinitions[2].MaxWidth = 640);
        Fill(Title(L.T("設定")), columns);
        columns.SizeChanged += (_, e) =>
        {
            var narrow = e.NewSize.Width < 560;
            if (pick.IsVisible == narrow) return;
            (pick.IsVisible, side.IsVisible) = (narrow, !narrow);
            columns.ColumnDefinitions[1].Width = new(narrow ? 0 : 36);
            Form();
        };
        Model.StatusChanged += OnStatus;
        Model.Player.Changed += OnPlayer;
        App.Updates.Changed += OnUpdate;
        DetachedFromVisualTree += (_, _) => { Model.StatusChanged -= OnStatus; Model.Player.Changed -= OnPlayer; App.Updates.Changed -= OnUpdate; };
        directory.LayoutUpdated += (_, _) => Light(false);
    }

    private void OnStatus() { if (current is Category.AppleMusic or Category.Playback or Category.Library && !IsPointerOver) Refresh(); else if (current is Category.AppleMusic or Category.Library) Refresh(); }

    // The button to restart waits for the music to end.
    private void OnPlayer() { if (current == Category.About) Refresh(); }
    private void OnUpdate() => Dispatcher.UIThread.Post(OnPlayer);

    /// <summary>The next settings page, or the one on screen, opens at the updates.</summary>
    public static void OpenUpdates()
    {
        current = Category.About;
        if (App.Nav.Top is SettingsPage page) page.Show(Category.About);
        else App.Nav.Go(new Destination.Section(Place.Settings));
    }

    protected override void Refresh() { items = Items().ToList(); Directory(); Form(); }

    private static AppSettings S => Model.Settings;
    private static void Save() => S.Save();

    private void Directory()
    {
        directory.Children.Clear();
        rows.Clear();
        var words = SearchText.Tokens(search.Text);
        Control Row(string icon, string name, Action act) { var k = Keys.Surface(Ui.Columns("20,8,*", Ui.Icon(icon, 17, Look.Secondary), null, Ui.Text(name, 13)).Margin(10, 0), act, name, Look.SelectionRadius); k.Height = Look.SelectionHeight; return k; }
        if (words.Length == 0)
        {
            foreach (var c in Enum.GetValues<Category>()) directory.Children.Add(rows[c] = Row(Icon(c), Name(c), () => Show(c)));
            isLit = false;
            Light(false);
            return;
        }
        light.Hide(false);
        isLit = false;
        var found = items.Where(i => SearchText.Normalize(string.Join('\n', i.Title, i.Detail, i.Words, Name(i.In))) is var k && words.All(w => k.Contains(w, StringComparison.Ordinal))).ToList();
        foreach (var i in found) directory.Children.Add(Row(Icon(i.In), i.Title, () => { flash = i.Title; Show(i.In); }));
        if (found.Count == 0) directory.Children.Add(Ui.Text(L.T("沒有符合的設定"), 12, brush: Look.Secondary).Margin(10, 6));
    }

    private void Light(bool chooses)
    {
        if (search.Text.Length != 0 || rows.GetValueOrDefault(current) is not Key { Bounds.Height: > 0 } row) return;
        if (!chooses && isLit) light.Carry(row.Bounds);
        else if (!isLit || Hand.IsKeyboard) light.Jump(row.Bounds);
        else if (Motion.Reduced) light.Fade(row.Bounds);
        else light.Slide(row.Bounds);
        isLit = true;
        foreach (var (c, k) in rows) ((Key)k).Cover(c == current, chooses && c == current && Hand.Moves ? light.Arrival : TimeSpan.Zero);
    }

    private void Show(Category c)
    {
        var changes = c != current;
        current = c;
        Light(true);
        Form();
        if (changes) Change.FadeIn(form);
    }

    private void Form()
    {
        form.Children.Clear();
        picked.Text = Name(current);
        if (!pick.IsVisible) form.Children.Add(Heading(Name(current)));
        if (current == Category.Shortcuts) { form.Children.Add(Shortcuts()); return; }
        var group = Group();
        foreach (var i in items.Where(i => i.In == current))
        {
            var control = i.Control();
            var text = Ui.Column(3, Ui.Text(i.Title, 13, wraps: true), i.Detail == null ? null : Ui.Text(i.Detail, 12, brush: Look.Secondary, wraps: true)).With(s => s.VerticalAlignment = VerticalAlignment.Center);
            Control row = i.IsWide ? Ui.Column(10, text, control) : Ui.Columns("*,16,Auto", text, null, control);
            row.Margin = new(14, 11);
            var box = new Border { Child = row, MinHeight = 44, Transitions = [new Avalonia.Animation.BrushTransition { Property = Border.BackgroundProperty, Duration = Motion.Ms(400) }] };
            if (flash == i.Title) { box.Background = Look.InkAt(0.1); DispatcherTimer.RunOnce(() => box.Background = Brushes.Transparent, TimeSpan.FromSeconds(1.2)); }
            Add(group, box);
        }
        flash = null;
        form.Children.Add(group);
        if (current == Category.About) form.Children.Add(About());
    }

    private static Border Group() => new() { Background = Look.InkAt(0.035), CornerRadius = new(Look.ArtworkRadius), ClipToBounds = true, Child = new StackPanel() };
    private static void Add(Border group, Control row)
    {
        var p = (StackPanel)group.Child!;
        if (p.Children.Count > 0) p.Children.Add(Ui.Line().Margin(14, 0));
        p.Children.Add(row);
    }

    private static Key Choice<T>(string name, IEnumerable<T> values, Func<T> value, Func<T, string> title, Action<T> set) where T : notnull
    {
        TextBlock label = null!;
        var k = new Key(Ui.Row(6, Ui.Text(title(value()), 13).With(t => { label = t; t.MaxWidth = 280; }), Ui.Icon(Icons.ChevronUpDown, 12, Look.Secondary)).Margin(12, 0, 10), Look.SelectionRadius, 0.07) { Height = Look.SelectionHeight, VerticalAlignment = VerticalAlignment.Center };
        return k.Named(name).Menu(() => values.Select(v => Menus.Choice(title(v), v.Equals(value()), () => { set(v); label.Text = title(v); })));
    }

    private static Switch Toggle(string name, bool on, Action<bool> set) => new(on, name, v => { set(v); Save(); });

    private IEnumerable<Item> Items()
    {
        var m = Model;
        yield return new(Category.Library, L.T("本地音樂資料夾"), L.T("會讀取這些資料夾與裡面所有子資料夾的音檔。不能以 Bit-Perfect 播放的檔案會隱藏。"), FolderList, true, L.T("加入資料夾…") + L.T("重新掃描"));
        yield return new(Category.Library, L.T("重新讀取所有封面"), L.T("更換過檔案裡的封面後使用"), () => Keys.Pill(L.T("重新讀取"), Icons.Sync, ArtworkStore.Clear, compact: true));

        yield return new(Category.Appearance, L.T("主題"), L.T("每個主題都有淺色與深色版本，用「配色」切換。"), Themes, true, string.Join(' ', Enum.GetValues<ColorTheme>().Select(Look.Title)));
        yield return new(Category.Appearance, L.T("配色"), null, () => new Segmented<AppearanceMode>(L.T("配色"), Enum.GetValues<AppearanceMode>(), S.Appearance, a => L.T(a switch { AppearanceMode.System => "跟隨系統", AppearanceMode.Light => "淺色", _ => "深色" }), a => { S.Appearance = a; Save(); App.ApplyTheme(); }));
        yield return new(Category.Appearance, L.T("語言"), null, () => new Segmented<AppLanguage>(L.T("語言"), Enum.GetValues<AppLanguage>(), S.Language, a => a switch { AppLanguage.System => L.T("跟隨系統"), AppLanguage.Chinese => "繁體中文", _ => "English" }, a => { S.Language = a; Save(); Dispatcher.UIThread.Post(App.ApplyLanguage); }), Words: "Language English");

        var o = m.Output;
        yield return new(Category.Playback, L.T("獨佔輸出裝置"), Capability(), () => Choice(L.T("獨佔輸出裝置"), m.Devices.Select(d => d.Id).Prepend("").ToList(), () => S.DeviceId,
            id => id.Length == 0 ? L.T("跟隨系統預設") + (m.Devices.FirstOrDefault(d => d.IsDefault) is { } d ? (L.IsEnglish ? $" ({d.Name})" : $"（{d.Name}）") : "") : m.Devices.FirstOrDefault(d => d.Id == id)?.Name ?? L.T("找不到輸出裝置"), m.SetDevice));
        yield return new(Category.Playback, L.T("獨佔模式"), L.T("由本 App 直接把原始樣本交給 DAC，不經過 Windows 混音，取樣率跟著每首歌切換。關閉後改用共用模式，可以和其他聲音同時播放，但不再是 Bit-Perfect。"),
            () => Toggle(L.T("獨佔模式"), o.IsExclusive, v => { m.SetOutput(m.Output with { IsExclusive = v }); Dispatcher.UIThread.Post(Refresh); }), Words: "WASAPI Exclusive Hog");
        yield return new(Category.Playback, L.T("切換取樣率後等待"), L.T("歌曲開頭被切掉時調長。這段靜音送在音樂之前，不影響 Bit-Perfect。"),
            () => Choice(L.T("切換取樣率後等待"), OutputOptions.SilenceChoices, () => m.Output.FormatChangeSilence, s => s == 0.25 ? L.T("{0} 秒（預設）", s) : L.T("{0} 秒", s), s => m.SetOutput(m.Output with { FormatChangeSilence = s })));
        yield return new(Category.Playback, L.T("緩衝長度"), L.T("聲音斷續時調長。長度不影響音質。"), () => Choice(L.T("緩衝長度"), OutputOptions.BufferChoices, () => m.Output.BufferMs, b => b == 100 ? L.T("{0} ms（預設）", b) : $"{b} ms", b => m.SetOutput(m.Output with { BufferMs = b })));
        yield return new(Category.Playback, L.T("預設播放來源"), S.DefaultPreference.Detail(), () => Choice(L.T("預設播放來源"), Enum.GetValues<RoutePreference>(), () => S.DefaultPreference, p => p.Title(), p => { S.DefaultPreference = p; Save(); Dispatcher.UIThread.Post(Refresh); }));
        yield return new(Category.Playback, L.T("關閉視窗後繼續在背景執行"), L.T("開啟時，關掉視窗後音樂照常播放，可以從工作列右下角的圖示回來。"), () => Toggle(L.T("關閉視窗後繼續在背景執行"), !S.NoBackground, v => S.NoBackground = !v));
        yield return new(Category.Playback, L.T("背景播放時顯示歌曲通知"), L.T("App 不在前景時，每換一首歌就在螢幕右下角顯示歌名、歌手與專輯封面，點一下回到 App。"), () => Toggle(L.T("背景播放時顯示歌曲通知"), !S.NoNotifications, v => S.NoNotifications = !v));

        yield return new(Category.Meters, L.T("顯示響度波形"), L.T("本地歌曲第一次播放時會在背景讀檔分析響度，不影響播放，結果存在快取。Apple Music 串流沒有波形。"), () => Toggle(L.T("顯示響度波形"), !S.NoWaveform, v => S.NoWaveform = !v));
        yield return new(Category.Meters, L.T("顯示 VU 錶"), L.T("獨佔輸出的串流由新版 AMExclusive 測量。沒有新版時，有配對本地檔案的歌會照那份檔案的響度走。"), () => Toggle(L.T("顯示 VU 錶"), !S.NoVUMeter, v => S.NoVUMeter = !v));
        yield return new(Category.Meters, L.T("VU 錶 0 VU 基準"), L.T("依歌曲校準時，0 VU 對在每首歌副歌的音量再高 2 dB，看得出一首歌裡的起伏，但不能比較歌與歌。固定基準時，指針代表實際電平。"),
            () => Choice(L.T("VU 錶 0 VU 基準"), VUZero.Choices, () => S.VUZero, VUZero.Title, v => { S.VUZero = v; Save(); }));

        yield return new(Category.AppleMusic, L.T("Apple Music 資料庫"), m.MusicProblem ?? (m.HasMusicLibrary ? L.T("{0} 首歌曲，{1} 份播放列表。只讀取，不會更動。", Format.Count(m.Music.Library.Count), m.Music.Playlists.Count) : L.T("還沒有同步 Apple Music 資料庫")),
            () => Keys.Pill(L.T(m.MusicSync == SyncState.Working ? "同步中" : "立即同步"), Icons.Sync, () => m.SyncMusic(true), compact: true).With(k => k.IsEnabled = m.MusicSync != SyncState.Working));
        var b = m.Bridge.Status;
        yield return new(Category.AppleMusic, L.T("Apple Music 獨佔輸出"), b != null ? b.Text + (b is { State: BridgeState.Active, SampleRate: > 0 } ? L.Comma + Format.SampleRate(b.SampleRate) : "") + (L.IsEnglish ? "." : "。")
                : ExclusiveBridge.IsInstalled ? L.T("已安裝 AMExclusive，開啟 Apple Music 後就會連上。") : L.T("需要先安裝 AMExclusive，串流才能不經過 Windows 混音。"),
            () => b != null ? Toggle(L.T("Apple Music 獨佔輸出"), b.IsEnabled, v => _ = m.Bridge.SetEnabled(v)) : ExclusiveBridge.IsInstalled ? null : Keys.Pill(L.T("下載頁面"), Icons.Open, () => Explorer.OpenLink("https://github.com/AntiOblivionis/AMExclusive/releases"), compact: true), Words: "AMExclusive Hog WASAPI");
        if (b != null) yield return new(Category.AppleMusic, L.T("Apple Music 緩衝長度"), L.T("由 AMExclusive 使用，下一首歌開始生效。"), () => Choice(L.T("Apple Music 緩衝長度"), [5, 10, 20, 50, 100], () => m.Bridge.Status?.BufferMs ?? 20, v => $"{v} ms", v => _ = m.Bridge.SetBuffer(v)));
        yield return new(Category.AppleMusic, L.T("顯示直接在 Apple Music 播放的歌"), L.T("開啟時，你在 Apple Music 選的歌會顯示在播放列與播放視窗，換歌、暫停與進度都會同步。只影響顯示，不影響音質：開或關，聲音走的路徑都一樣。"), () => Toggle(L.T("顯示直接在 Apple Music 播放的歌"), !S.NoMusicPlayback, v => S.NoMusicPlayback = !v));
        yield return new(Category.AppleMusic, L.T("跟隨 Apple Music 自動播放"), L.T("開啟時，佇列的最後一首播完後，Apple Music 自動接著播的歌會顯示在播放列。關閉時，最後一首播完就暫停 Apple Music。"), () => Toggle(L.T("跟隨 Apple Music 自動播放"), !S.NoAutoplay, v => S.NoAutoplay = !v), Words: "Autoplay");

        yield return new(Category.About, L.T("自動更新"), L.T("在背景下載 GitHub 上的新版本。結束 App 時，或沒有播放又放在背景 10 分鐘後安裝，不打斷音樂。"), () => Toggle(L.T("自動更新"), !S.NoAutoUpdate, v => S.NoAutoUpdate = !v), Words: "Update GitHub");
        yield return new(Category.About, L.T("目前版本 {0}", App.Updates.Running), UpdateDetail(), UpdateKeys, true, L.T("檢查更新") + " Update Version");

        var d = m.Review.Decisions;
        yield return new(Category.Review, L.T("未匹配校閱"), $"{L.T("手動連結")} {L.T("{0} 首", d.Links.Count)}{L.Comma}{L.T("標記為僅本地")} {L.T("{0} 首", d.LocalOnly.Count)}", () => Keys.Pill(L.T("前往校閱"), null, () => App.Nav.Go(new Destination.Section(Place.Unmatched)), compact: true));
        if (!d.IsEmpty) yield return new(Category.Review, L.T("清除所有校閱…"), L.T("這些曲目會回到未匹配清單。音檔與 Apple Music 資料庫都不受影響。"), () => Keys.Pill(L.T("清除"), null, () => Dialogs.Ask(L.T("清除所有手動連結與「僅本地」標記？"), L.T("這些曲目會回到未匹配清單。音檔與 Apple Music 資料庫都不受影響。"), L.T("清除"), () => { m.Review.ClearAll(); Refresh(); }, true), compact: true));
    }

    private static Control UpdateKeys()
    {
        var u = App.Updates;
        var busy = u.State is UpdateState.Checking or UpdateState.Downloading;
        var check = Keys.Pill(L.T("檢查更新"), Icons.Sync, () => _ = Task.Run(u.CheckAsync), compact: true).With(k => k.IsEnabled = !busy);
        if (u.Ready == null) return check;
        var restart = Keys.Pill(L.T("重新啟動並更新"), null, () => App.Install?.Invoke(), true, true).With(k => k.IsEnabled = UpdateRules.Installs(InstallMoment.Pressed, App.InstallFacts()));
        return Ui.Row(8, check, restart);
    }

    private static string UpdateDetail()
    {
        var u = App.Updates;
        var text = u.Describe();
        if (u.Ready == null || UpdateRules.Installs(InstallMoment.Pressed, App.InstallFacts())) return text;
        return text + (L.IsEnglish ? " " : "") + L.T("停止播放後就能重新啟動。");
    }

    private static string? Capability()
    {
        if (!Model.Output.IsExclusive) return L.T("共用模式不限制規格，Windows 會自動轉換。");
        if (Model.Capabilities is not { } c || (c.Rates16 | c.Rates24 | c.Rates32) == 0) return null;
        var rates = AudioFiles.Rates.Where((_, i) => ((c.Rates16 | c.Rates24 | c.Rates32) >> i & 1) != 0).ToList();
        var bits = c.Rates32 != 0 ? 32 : c.Rates24 != 0 ? 24 : 16;
        return L.T("這台裝置可以獨佔 {0} 到 {1}，最高 {2}-bit。", Format.SampleRate(rates[0]), Format.SampleRate(rates[^1]), bits);
    }

    private static Control FolderList()
    {
        var m = Model;
        var list = new StackPanel { Spacing = 4 };
        foreach (var f in S.LibraryFolders)
        {
            var n = m.Library.Tracks.Count(t => Paths.IsInside(t.Path, f));
            var there = System.IO.Directory.Exists(f);
            list.Children.Add(Ui.Columns("20,8,*,12,Auto,8,Auto", Ui.Icon(Icons.Folder, 17, Look.Secondary), null, Ui.Column(1, Ui.Text(f, 13).Tip(f), there ? null : Ui.Text(L.T("目前無法讀取，保留上次的索引"), 12, brush: Look.Orange)).With(c => c.VerticalAlignment = VerticalAlignment.Center), null, Ui.Digits(L.T("{0} 首", Format.Count(n)), 12), null,
                Keys.Quiet(L.T("移除"), null, () => { m.SetFolders(S.LibraryFolders.Where(x => x != f)); (App.Nav.Top as SettingsPage)?.Refresh(); }, hangs: false)).With(g => g.MinHeight = 32));
        }
        return Ui.Column(12, list, WrapRow.Of(10, Keys.Pill(L.T("加入資料夾…"), Icons.Add, () => _ = Dialogs.AddLibraryFolder(), compact: true), Keys.Pill(L.T("重新掃描"), Icons.Sync, m.Scan, compact: true).With(k => k.IsEnabled = !m.IsScanning),
            Ui.Digits(m.IsScanning ? L.T("正在掃描本地音檔") : L.T("{0} 首可播放，{1} 個檔案已隱藏", Format.Count(m.Library.Tracks.Count), Format.Count(m.Library.HiddenCount)), 12)));
    }

    private Control Themes()
    {
        var wrap = new WrapRow { Spacing = 14 };
        foreach (var t in Enum.GetValues<ColorTheme>())
        {
            var on = S.Theme == t;
            var stops = new GradientStops();
            var c = Look.Swatch(t);
            for (var i = 0; i < 5; i++) stops.Add(new(Look.Rgb(c[i]), i / 4.0));
            var swatch = new Border { Width = 64, Height = 40, CornerRadius = new(7), Background = new LinearGradientBrush { StartPoint = new(0, 0, RelativeUnit.Relative), EndPoint = new(0, 1, RelativeUnit.Relative), GradientStops = stops }, BorderBrush = Look.InkAt(0.15), BorderThickness = new(on ? 0 : 1) };
            var ring = new Border { CornerRadius = new(10), Padding = new(3), BorderThickness = new(2), BorderBrush = on ? Look.Accent : Brushes.Transparent, Child = swatch };
            var k = new Key(Ui.Column(5, ring, Ui.Text(Look.Title(t), 12, on ? FontWeight.Medium : FontWeight.Normal, on ? Look.Ink : Look.Secondary).At(HorizontalAlignment.Center)).Margin(0, 0, 0, 4), 10);
            ((Panel)k.Content!).Children[1].IsVisible = false;
            k.Click += (_, _) => { S.Theme = t; Save(); App.ApplyTheme(); Dispatcher.UIThread.Post(Refresh); };
            wrap.Children.Add(k.Named(Look.Title(t)));
        }
        return wrap;
    }

    public static readonly (string Keys, string Name)[] ShortcutList =
    [
        ("空白鍵", "播放／暫停"), ("Ctrl + →", "下一首"), ("Ctrl + ←", "上一首"), ("Ctrl + Alt + →", "快轉 10 秒"), ("Ctrl + Alt + ←", "倒轉 10 秒"), ("Ctrl + .", "停止"), ("Ctrl + R", "切換重複模式"), ("Ctrl + L", "打開播放視窗"),
        ("Ctrl + Alt + U", "顯示／隱藏佇列"), ("Ctrl + B", "顯示側邊欄"), ("Ctrl + F", "搜尋"), ("Alt + ←", "返回"), ("Ctrl + J", "前往目前歌曲"), ("Ctrl + 1 … 5", "前往首頁、最近加入、歌手、專輯、歌曲"), ("Ctrl + ,", "設定"),
    ];

    private static Control Shortcuts()
    {
        var group = Group();
        foreach (var (keys, name) in ShortcutList) Add(group, Ui.Columns("*,Auto", Ui.Text(L.T(name)), new Border { Background = Look.InkAt(0.07), CornerRadius = new(5), Padding = new(8, 3), Child = Ui.Digits(L.T(keys), 12, Look.Ink) }).Margin(14, 8, 14, 8));
        return Ui.Column(12, group, Ui.Text(L.T("鍵盤上的媒體鍵也可以用。"), 12, brush: Look.Secondary));
    }

    private static Control About()
    {
        var brand = new Image { Source = App.Asset("brand.jpg"), Stretch = Stretch.UniformToFill };
        var version = typeof(App).Assembly.GetName().Version!;
        Control Link(string text, string to) => Keys.Quiet(text, Icons.Open, () => Explorer.OpenLink(to), false);
        return Ui.Column(18, new Border { CornerRadius = new(11), ClipToBounds = true, MaxHeight = 340, Child = brand },
            Ui.Column(4, Ui.Text($"Lossless Companion {version.ToString(3)}", 15, FontWeight.SemiBold), Ui.Text(L.T("Windows 版，GPL-3.0 授權。"), 12, brush: Look.Secondary)),
            Ui.Column(4, Ui.Text(L.T("使用的元件"), 11, FontWeight.SemiBold, Look.Secondary),
                Ui.Text("FFmpeg (LGPL-2.1+), Avalonia (MIT), .NET (MIT), Fluent System Icons (MIT), OpenCC (Apache-2.0)", 12, brush: Look.Secondary, wraps: true),
                Ui.Text(L.T("Apple Music 的獨佔輸出由 AMExclusive（MIT）提供，另外安裝。"), 12, brush: Look.Secondary, wraps: true)),
            Ui.Row(4, Link("FFmpeg", "https://ffmpeg.org"), Link("AMExclusive", "https://github.com/AntiOblivionis/AMExclusive")).Margin(-8, 0));
    }
}
