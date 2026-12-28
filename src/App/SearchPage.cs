using Avalonia.Media.Imaging;

namespace LosslessCompanion.UI;

public sealed class SearchPage : Page
{
    private static bool isApple;
    private string query;
    private readonly StackPanel results = new() { Spacing = Look.PageSpacing };
    private TrackList<LibraryTrack>? files;
    private TrackList<AlbumSong>? songs;
    private CancellationTokenSource cancel = new();

    public SearchPage(string query)
    {
        this.query = query;
        Fill(Head(L.T("搜尋結果"), new Segmented<bool>(L.T("搜尋範圍"), [false, true], isApple, a => a ? "Apple Music" : L.T("本地"), a => { isApple = a; Refresh(); Change.FadeIn(results); })), results);
    }

    public void SetQuery(string q) { if (q == query) return; query = q; Scroll.Offset = default; Refresh(); }

    private static Control Section(string title, Control content, double gap = 12) => Ui.Column(gap, Heading(title), content);
    private static Control ArtistCard(string name, string line, Cover cover, Action open)
    {
        var art = new ArtworkView(130, 65);
        art.Show(cover);
        return Keys.Surface(Ui.Column(6, art, Ui.Text(name, 13, FontWeight.Medium).At(HorizontalAlignment.Center), Ui.Text(line, 12, brush: Look.Secondary).At(HorizontalAlignment.Center)).With(p => { p.Width = 130; p.Margin = new(6); }), open, name);
    }

    protected override void Refresh()
    {
        cancel.Cancel();
        cancel = new();
        results.Children.Clear();
        (files, songs) = (null, null);
        var words = SearchText.Tokens(query);
        if (words.Length == 0) return;
        if (isApple) Apple(words); else Local(words);
    }

    private void Local(string[] words)
    {
        var artists = Model.Streams.LocalArtists(words, 12).Select(n => Model.Index.ArtistsByName.GetValueOrDefault(n)).OfType<ArtistGroup>().ToList();
        var albums = Model.Index.Albums.Where(a => SearchText.Normalize(a.Title + "\n" + a.Artist) is var k && words.All(w => k.Contains(w, StringComparison.Ordinal))).Take(12).ToList();
        var tracks = Model.Library.Search(query, 24);
        if (artists.Count > 0) results.Children.Add(Section(L.T("歌手"), Cards.Strip(artists.Select(a => ArtistCard(a.Name, L.T("{0} 張專輯", a.Albums.Count), Cover.Of(a.Albums[0].Representative), () => App.Nav.Open(new Destination.Artist(a.Name)))))));
        if (albums.Count > 0) results.Children.Add(Section(L.T("專輯"), Cards.Strip(albums.Select(a => new CoverCard().Show(a)))));
        if (tracks.Count > 0)
        {
            files = Lists.Files(() => tracks);
            files.Show(tracks);
            results.Children.Add(Section(L.T("歌曲"), files, 10));
        }
        if (results.Children.Count == 0) results.Children.Add(NoResults(query));
    }

    private void Apple(string[] words)
    {
        var artists = Model.Streams.Artists(words, 12);
        var albums = Model.Streams.Albums(words, 12);
        var known = new HashSet<string>();
        bool Fits(MusicEntry e) => SearchText.Normalize(string.Join('\n', e.Title, e.Artist, e.Album)) is var k && words.All(w => k.Contains(w, StringComparison.Ordinal));
        var found = Model.Music.Library.Concat(Model.Music.Playlists.SelectMany(p => p.Entries)).Where(e => Model.Match(e) == null && Fits(e) && known.Add(e.TrackId)).Take(24).Select(e => new AlbumSong(e, null)).ToList();
        var playlists = Model.Music.Playlists.Where(p => SearchText.Normalize(p.Name) is var k && words.All(w => k.Contains(w, StringComparison.Ordinal))).ToList();
        if (artists.Count > 0) results.Children.Add(Section(L.T("歌手"), Cards.Strip(artists.Select(a => ArtistCard(a.Name, L.T("{0} 首歌曲", a.Entries.Count), Cover.Of(a.Entries[0]), () => { if (Commands.Artist(a.Name) is { } d) App.Nav.Open(d); })))));
        if (albums.Count > 0) results.Children.Add(Section(L.T("專輯"), Cards.Strip(albums.Select(a => new CoverCard().Show(a)))));
        if (found.Count > 0)
        {
            songs = Lists.Songs("search", () => found);
            songs.Show(found);
            results.Children.Add(Section(L.T("歌曲"), songs, 10));
        }
        if (playlists.Count > 0) results.Children.Add(Section(L.T("播放列表"), Cards.Strip(playlists.Select(p => new CoverCard().Show(p)))));
        var slot = new Panel();
        results.Children.Add(slot);
        _ = Catalogue(slot, results.Children.Count == 1, cancel.Token);
    }

    private async Task Catalogue(Panel slot, bool isAlone, CancellationToken token)
    {
        slot.Children.Add(Ui.Row(10, Heading(L.T("Apple Music 目錄")), new PlayingBars { Fill = Look.Secondary, Moves = true }.At(HorizontalAlignment.Left)));
        CatalogResults? r = null;
        try
        {
            // While typing only the last word is worth a question to the network.
            await Task.Delay(350, token);
            if (!ArtworkStore.IsOffline) r = await Model.Catalog.SearchAsync(query, token);
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { return; }
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException) { }
        if (token.IsCancellationRequested) return;
        slot.Children.Clear();
        if (r == null) { slot.Children.Add(Section(L.T("Apple Music 目錄"), DetailHeader.Line(L.T("無法連上 Apple Music 目錄，稍後再試。")))); return; }
        if (r.IsEmpty) { if (isAlone) slot.Children.Add(NoResults(query)); return; }
        var parts = Ui.Column(Look.PageSpacing, Heading(L.T("Apple Music 目錄")));
        void Part(string title, Control c) => parts.Children.Add(Ui.Column(8, Ui.Text(title, 15, FontWeight.SemiBold, Look.Secondary), c));
        if (r.Songs.Count > 0) Part(L.T("歌曲"), Ui.Column(0, [.. r.Songs.Select(Song)]));
        if (r.Albums.Count > 0) Part(L.T("專輯"), Cards.Strip(r.Albums.Select(a => Card(a, 150))));
        if (r.Artists.Count > 0) Part(L.T("歌手"), WrapRow.Of(10, [.. r.Artists.Select(a => (Control)Keys.Pill(a.Title, null, () => Explorer.OpenLink(a.MusicLink), compact: true).Context(() => Menu(a)))]));
        slot.Children.Add(parts);
    }

    private static IEnumerable<Control> Menu(CatalogItem i) =>
    [
        Menus.Item(L.T("在 Apple Music 中打開"), () => Explorer.OpenLink(i.MusicLink)),
        Menus.Item(L.T("拷貝連結"), () => _ = Dialogs.Copy(i.Link)),
    ];

    private static Control Song(CatalogItem i)
    {
        var g = Ui.Columns("Auto,12,3*,12,2*,12,Auto,12,Auto", new RemoteImage(i.Artwork, 38, Look.SmallArtworkRadius), null, Ui.Column(1, Ui.Text(i.Title), Ui.Text(i.Subtitle, 12, brush: Look.Secondary)).With(s => s.VerticalAlignment = VerticalAlignment.Center), null,
            Ui.Text(i.Detail, 12, brush: Look.Secondary), null, Ui.Digits(Format.Time(i.Duration), 12), null, Ui.Icon(Icons.Open, 15, Look.Secondary));
        g.Height = Look.RowHeight;
        g.Margin = new(10, 0);
        return Keys.Surface(g, () => Explorer.OpenLink(i.MusicLink), i.Title, Look.SelectionRadius).Tip(L.T("在 Apple Music 中打開")).Context(() => Menu(i));
    }

    private static Control Card(CatalogItem i, double side)
    {
        var k = new Key(Ui.Column(4, new RemoteImage(i.Artwork, side, Look.ArtworkRadius), Ui.Text(i.Title, 13, FontWeight.Medium), Ui.Text(string.Join(" · ", new[] { i.Subtitle, i.Detail }.Where(s => s.Length > 0)), 12, brush: Look.Secondary)).With(p => p.Width = side), Look.ArtworkRadius, scale: 0.98);
        ((Panel)k.Content!).Children[1].IsVisible = false;
        k.Click += (_, _) => Explorer.OpenLink(i.MusicLink);
        return k.Named(i.Title).Tip(L.T("在 Apple Music 中打開")).Context(() => Menu(i));
    }

    public override void PlayerChanged() { files?.PlayerChanged(); songs?.PlayerChanged(); }
}

public sealed class RemoteImage : Panel
{
    public RemoteImage(string? url, double side, double radius)
    {
        Width = Height = side;
        var image = new Image { Stretch = Stretch.UniformToFill, Opacity = 0, Transitions = [Ui.Fade(OpacityProperty, Motion.Release)] };
        Children.Add(new Border { CornerRadius = new(radius), ClipToBounds = true, Background = Look.InkAt(0.06), Child = Ui.Layers(Ui.Icon(Icons.Note, Math.Clamp(side * 0.34, 14, 60), Look.Tertiary), image) });
        if (url != null) _ = Load(url, image, side);
    }

    private static async Task Load(string url, Image image, double side)
    {
        if (await App.Model.Catalog.ImageAsync(url, default) is not { } data) return;
        var bitmap = await Task.Run(() => ArtworkStore.Decode(data, (int)(side * 2)));
        if (bitmap == null) return;
        image.Source = bitmap;
        image.Opacity = 1;
    }
}
