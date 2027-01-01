using System.Diagnostics;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Threading;

namespace LosslessCompanion.UI;

public enum Place { Home, Recent, Artists, Albums, Songs, Genres, Composers, Compilations, Unmatched, LocalOnly, MusicRecent, Settings }

/// <summary>Where a page is. Albums and artists are named by id, so a page survives a new index.</summary>
public abstract record Destination
{
    public sealed record Section(Place Place) : Destination;
    public sealed record Playlist(string Id) : Destination;
    public sealed record Folder(string Id) : Destination;
    public sealed record Album(string Id) : Destination;
    public sealed record MusicAlbum(string Id) : Destination;
    public sealed record Artist(string Name) : Destination;
    public sealed record StreamArtist(string Name) : Destination;
    public sealed record Genre(string Name) : Destination;
    public sealed record Composer(string Name) : Destination;
    public sealed record Search(string Query) : Destination;

    public Page Make() => this switch
    {
        Section s => s.Place switch
        {
            Place.Home => new HomePage(), Place.Recent => new RecentPage(), Place.Artists => new ArtistsPage(), Place.Albums => new AlbumsPage(), Place.Songs => new SongsPage(),
            Place.Genres => new CategoriesPage(false), Place.Composers => new CategoriesPage(true), Place.Compilations => new CompilationsPage(), Place.Unmatched => new UnmatchedPage(),
            Place.LocalOnly => new LocalOnlyPage(), Place.MusicRecent => new MusicRecentPage(), _ => new SettingsPage(),
        },
        Playlist p => new PlaylistPage(p.Id),
        Folder f => new FolderPage(f.Id),
        Album a => new AlbumPage(a.Id),
        MusicAlbum a => new MusicAlbumPage(a.Id),
        Artist a => new ArtistPage(a.Name),
        StreamArtist a => new StreamArtistPage(a.Name),
        Genre g => new CategoryPage(g.Name, false),
        Composer c => new CategoryPage(c.Name, true),
        Search s => new SearchPage(s.Query),
        _ => throw new UnreachableException(),
    };
}

/// <summary>The pages one can go back through. Each keeps its place while another lies on top.</summary>
public sealed class Navigation : Panel
{
    private readonly List<(Destination Where, Page Page)> stack = [];
    public event Action? Changed;
    public Destination Current => stack[^1].Where;
    public Destination Root => stack[0].Where;
    public Page Top => stack[^1].Page;
    public bool CanGoBack => stack.Count > 1;

    public Navigation() => ClipToBounds = true;

    /// <summary>From the sidebar: a new beginning.</summary>
    public void Go(Destination d)
    {
        if (stack.Count == 1 && d == Current) return;
        var old = stack.ToList();
        stack.Clear();
        stack.Add((d, d.Make()));
        foreach (var o in old.SkipLast(1)) Children.Remove(o.Page);
        Swap(old.Count > 0 ? old[^1].Page : null, Top, true);
    }

    public void Open(Destination d)
    {
        App.Window.ShowsPlayer = false;
        if (stack.Count > 0 && d == Current) return;
        var below = Top;
        stack.Add((d, d.Make()));
        Swap(below, Top, false);
    }

    public void Back()
    {
        if (!CanGoBack) return;
        var gone = Top;
        stack.RemoveAt(stack.Count - 1);
        Swap(gone, Top, true, returns: true);
    }

    private void Swap(Page? from, Page to, bool discards, bool returns = false)
    {
        to.EnsureFresh();
        if (!Children.Contains(to)) Children.Add(to);
        to.IsVisible = true;
        if (from != null)
        {
            from.IsHitTestVisible = false;
            // What comes in is on top and clear of what goes: two pages of text must never be read through each other.
            if (discards) Children.Remove(from); else from.IsVisible = false;
            from.IsHitTestVisible = true;
            // Going back, typing and the keyboard are simply there.
            if (!returns) Change.FadeIn(to);
            PlayingBars.WakeAll();
        }
        Changed?.Invoke();
    }

    /// <summary>The data changed. Pages below the top follow when they come back.</summary>
    public void Invalidate()
    {
        foreach (var (_, p) in stack) p.IsStale = true;
        if (stack.Count > 0) Top.EnsureFresh();
        Changed?.Invoke();
    }

    public void PlayerChanged() { if (stack.Count > 0) Top.PlayerChanged(); }

    /// <summary>After the language or a page's data are gone for good.</summary>
    public void Rebuild()
    {
        if (stack.Count == 0) return;
        var d = Root;
        Children.Clear();
        stack.Clear();
        Go(d);
    }
}

/// <summary>A scrolling page with the margins of the design guide and, if it has a cover, that cover's colours behind its head.</summary>
public abstract class Page : Panel
{
    protected static AppModel Model => App.Model;
    protected StackPanel Body { get; } = new() { Spacing = Look.PageSpacing, Margin = new(Look.PagePadding) };
    public ScrollViewer Scroll { get; }
    private BackdropView? backdrop;
    public bool IsStale { get; set; } = true;

    protected Page()
    {
        Background = Look.Background;
        Scroll = new() { Content = Body, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        Children.Add(Scroll);
    }

    public void EnsureFresh() { if (!IsStale) return; IsStale = false; Refresh(); }
    /// <summary>Takes the present state of the model.</summary>
    protected abstract void Refresh();
    public virtual void PlayerChanged() { }

    protected void Backdrop(Cover c)
    {
        if (backdrop == null) Children.Insert(0, backdrop = new(false));
        backdrop.Show(c);
    }

    protected void Fill(params Control?[] parts)
    {
        Body.Children.Clear();
        foreach (var p in parts) if (p != null) Body.Children.Add(p);
    }

    protected static TextBlock Title(string text) => Ui.Text(text, 30, FontWeight.Bold);
    protected static TextBlock Heading(string text) => Ui.Text(text, 20, FontWeight.SemiBold);
    protected static WrapRow Head(string title, params Control?[] controls)
    {
        var row = new WrapRow { Spreads = true };
        row.Children.Add(Title(title));
        var right = WrapRow.Of(16, controls);
        if (right.Children.Count > 0) row.Children.Add(right);
        return row;
    }

    protected static Control NoResults(string query) => Ui.Empty(L.T("找不到符合的歌曲") + (query.Length > 0 ? (L.IsEnglish ? $": “{query}”" : $"「{query}」") : ""), Icons.Search);
}

public static class Explorer
{
    public static void Reveal(string path) { if (OperatingSystem.IsWindows()) Start("explorer.exe", $"/select,\"{path}\""); }
    public static void OpenFolder(string path) { if (OperatingSystem.IsWindows()) Start("explorer.exe", $"\"{path}\""); }
    /// <summary>Only addresses of Apple's own pages and of Windows settings come here.</summary>
    public static void OpenLink(string link) { try { Process.Start(new ProcessStartInfo(link) { UseShellExecute = true })?.Dispose(); } catch (System.ComponentModel.Win32Exception) { } }
    private static void Start(string exe, string args) { try { Process.Start(new ProcessStartInfo(exe, args) { UseShellExecute = false })?.Dispose(); } catch (System.ComponentModel.Win32Exception) { } }
}

/// <summary>What many lists offer for the same thing.</summary>
public static class Commands
{
    private static AppModel M => App.Model;

    public static IEnumerable<Control> Queueing(Func<List<QueueItem>> items) =>
    [
        Menus.Item(L.T("下一首播放"), () => Add(items(), M.Player.PlayNext)),
        Menus.Item(L.T("加入待播清單"), () => Add(items(), M.Player.Enqueue)),
    ];

    /// <summary>Songs added while another plays show as "+n" on the queue key; when nothing plays they simply start.</summary>
    private static void Add(List<QueueItem> items, Action<IReadOnlyList<QueueItem>> add)
    {
        var waits = M.Player.Status != PlaybackStatus.Idle;
        add(items);
        if (waits) QueueAdditions.Show(items.Count);
    }

    public static IEnumerable<Control> Album(AlbumGroup a)
    {
        yield return Menus.Item(L.T("播放"), () => M.Play(a.Tracks));
        yield return Menus.Item(L.T("隨機播放"), () => M.Play(a.Tracks, shuffled: true));
        yield return Menus.Item(L.T("循環播放專輯"), () => M.Loop(a.Tracks));
        yield return Menus.Line;
        foreach (var i in Queueing(() => M.Items(a.Tracks))) yield return i;
        yield return Menus.Line;
        var pending = Pending(a.Tracks);
        if (pending.Count > 0) yield return Menus.Item(L.T("校閱 {0} 首未匹配曲目", pending.Count), () => ReviewDialog.Show(pending));
        if (a.Tracks.Select(t => M.Apple(t)).FirstOrDefault(e => e != null) is { } e && M.Index.MusicAlbumsByTrack.GetValueOrDefault(e.TrackId) is { } apple)
            yield return Menus.Item(L.T("前往 Apple Music 專輯"), () => App.Nav.Open(new Destination.MusicAlbum(apple.Id)));
        yield return Menus.Line;
        yield return Menus.Item(L.T("合併專輯…"), () => MergeDialog.Show(a));
        if (M.Merges.Merges.Merges.ContainsKey(a.Id)) yield return Menus.Item(L.T("取消合併"), () => M.Merges.Split(a.Id));
        yield return Menus.Item(L.T("輸出打包…"), () => ExportDialog.Show(a.Title, [a]));
        yield return Menus.Line;
        yield return Menus.Item(L.T("在檔案總管中顯示"), () => Explorer.Reveal(a.Tracks[0].Path));
    }

    public static List<LibraryTrack> Pending(IEnumerable<LibraryTrack> tracks) => tracks.Where(t => M.ReviewOf(t) == ReviewKind.Unmatched && !M.Index.Duplicates.ContainsKey(t.Path)).ToList();

    public static IEnumerable<Control> Track(LibraryTrack t, Action play)
    {
        yield return Menus.Item(L.T("播放"), play);
        foreach (var i in Queueing(() => M.Items([t]))) yield return i;
        yield return Menus.Line;
        if (M.LocalAlbum(t) is { } album) yield return Menus.Item(L.T("前往專輯"), () => App.Nav.Open(new Destination.Album(album.Id)));
        if (M.Apple(t) is { } e && M.Index.MusicAlbumsByTrack.GetValueOrDefault(e.TrackId) is { } apple) yield return Menus.Item(L.T("前往 Apple Music 專輯"), () => App.Nav.Open(new Destination.MusicAlbum(apple.Id)));
        yield return Menus.Item(L.T("在檔案總管中顯示"), () => Explorer.Reveal(t.Path));
        yield return Menus.Line;
        yield return Menus.Item(L.T("校閱配對…"), () => ReviewDialog.Show([t]));
        var kind = M.ReviewOf(t);
        if (kind is ReviewKind.Linked or ReviewKind.LocalOnly) yield return Menus.Item(L.T("復原校閱"), () => M.Review.Undo(t.Path));
        else yield return Menus.Item(L.T("標記為僅本地"), () => M.Review.MarkLocalOnly([t.Path]));
    }

    public static IEnumerable<Control> Entry(MusicEntry e, Action<PlaybackRoute?> play, Func<List<QueueItem>> items, bool showsAlbum = true)
    {
        var match = M.Match(e);
        if (match != null) yield return Menus.Item(L.T("以本地獨佔播放"), () => play(PlaybackRoute.Local));
        if (e.IsStreamable) yield return Menus.Item(L.T("以 Apple Music 播放"), () => play(PlaybackRoute.AppleMusic));
        foreach (var i in Queueing(items)) yield return i;
        yield return Menus.Line;
        if (match != null && M.LocalAlbum(match.Track) is { } local) yield return Menus.Item(L.T("前往本地專輯"), () => App.Nav.Open(new Destination.Album(local.Id)));
        if (showsAlbum && M.Index.MusicAlbumsByTrack.GetValueOrDefault(e.TrackId) is { } apple) yield return Menus.Item(L.T("前往 Apple Music 專輯"), () => App.Nav.Open(new Destination.MusicAlbum(apple.Id)));
        yield return Menus.Line;
        yield return Menus.Item(L.T("配對本地音樂…"), () => PickerDialog.Show(e));
    }

    /// <summary>For the song that plays and those waiting: choose its file, or its song in Apple Music.</summary>
    public static IEnumerable<Control> Pairing(QueueItem i)
    {
        if (M.AppleEntry(i) is { } e) yield return Menus.Item(L.T("配對本地音樂…"), () => PickerDialog.Show(e));
        else if (i.Stream == null && i.Local is { } t) yield return Menus.Item(L.T("校閱配對…"), () => ReviewDialog.Show([t]));
    }

    /// <summary>To the artist's page: with files if there are any, otherwise what Apple Music has.</summary>
    public static Destination? Artist(string name) => name.Length == 0 ? null : M.LocalArtist(name) is { } a ? new Destination.Artist(a.Name) : M.Streams.Named(name) != null ? new Destination.StreamArtist(name) : null;
}
