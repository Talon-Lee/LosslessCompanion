using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;

namespace LosslessCompanion.UI;

/// <summary>
/// Starts one certain song in the window of Apple Music, which has no other way in: open the album by its link or the playlist in the sidebar,
/// find the row, and choose "Play" from the menu of the row. Nothing else in that menu is ever touched.
/// All of it blocks, so it runs on a thread of its own.
/// </summary>
internal sealed partial class AppleMusicWindow
{
    public const string Family = "AppleInc.AppleMusicWin_nzyj5cx40ttqa";
    private const string WindowClass = "WinUIDesktopWin32WindowClass", RowClass = "ListViewItem", MenuClass = "MenuFlyoutItem";

    private delegate bool WindowVisitor(nint window, nint state);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool EnumWindows(WindowVisitor visit, nint state);
    [LibraryImport("user32.dll", EntryPoint = "GetClassNameW", StringMarshalling = StringMarshalling.Utf16)] private static partial int GetClassName(nint window, [Out] char[] name, int length);
    [LibraryImport("user32.dll")] private static partial uint GetWindowThreadProcessId(nint window, out uint process);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool IsWindowVisible(nint window);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool IsIconic(nint window);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool ShowWindow(nint window, int how);
    [LibraryImport("user32.dll")] private static partial nint GetForegroundWindow();
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool SetForegroundWindow(nint window);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool LockSetForegroundWindow(uint how);
    [LibraryImport("user32.dll")] private static partial nint GetWindow(nint window, uint relation);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool SetWindowPos(nint window, nint after, int x, int y, int width, int height, uint how);
    [LibraryImport("user32.dll")] private static partial uint SendInput(uint count, in Input input, int size);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool GetLastInputInfo(ref LastInput info);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool FlashWindowEx(in Flash flash);
    [StructLayout(LayoutKind.Sequential)] private struct LastInput { public uint Size, Time; }
    [StructLayout(LayoutKind.Sequential)] private struct Input { public uint Type, Padding; public int X, Y; public uint Data, Flags, Time; public nint Extra; }
    [StructLayout(LayoutKind.Sequential)] private struct Flash { public int Size; public nint Window; public uint Flags, Count, Timeout; }
    private const int ShowNoActivate = 4, ShowMinimizedNoActivate = 7;
    private const uint Above = 3, OnlyOrder = 0x4013;   // GW_HWNDPREV; no move, no size, no activation, and no waiting for Apple Music, which is busy with its page
    private const nint Bottom = 1;

    public static nint Find()
    {
        nint found = 0;
        var name = new char[64];
        EnumWindows((w, _) =>
        {
            if (!IsWindowVisible(w) || GetClassName(w, name, name.Length) is var n && !name.AsSpan(0, n).SequenceEqual(WindowClass)) return true;
            GetWindowThreadProcessId(w, out var id);
            try { using var p = Process.GetProcessById((int)id); if (p.ProcessName.Equals("AppleMusic", StringComparison.OrdinalIgnoreCase)) { found = w; return false; } }
            catch (ArgumentException) { }
            return true;
        }, 0);
        return found;
    }

    /// <summary>What the caller wants to hear. Playlist is one in the sidebar, or nothing. Listed is the same song as the catalogue has it, where that is known.</summary>
    public sealed record Request(MusicEntry Entry, string Playlist, long Album, long Song, MusicEntry? Listed, CancellationToken Cancel, Func<double, bool> IsReady);
    /// <summary>The song has been told to play. The title is the one Apple Music shows, and the source is what it goes on with afterwards.</summary>
    public sealed record Started(string Title, bool FromPlaylist);

    private readonly CancellationToken cancel;
    private readonly Request wanted;
    private nint window;

    private AppleMusicWindow(Request wanted) { this.wanted = wanted; cancel = wanted.Cancel; }

    /// <summary>Null when the song could not be found.</summary>
    public static Started? Play(Request wanted) => new AppleMusicWindow(wanted).Quietly(w => w.Play());

    /// <summary>Opens the page with the song and leaves it there. Whether that is a playlist, or null when the song could not be found.</summary>
    public static bool? Prepare(Request wanted) => new AppleMusicWindow(wanted).Quietly(w => w.Open()?.FromPlaylist);

    /// <summary>Plays the song from the page that <see cref="Prepare"/> has opened. Null when someone has gone to another page since.</summary>
    public static Started? Press(Request wanted, bool fromPlaylist) => new AppleMusicWindow(wanted).Quietly(w =>
        w.Here(fromPlaylist) is { } p && w.Start(p) ? new Started(p.Row.Title, fromPlaylist) : null);

    private T Quietly<T>(Func<AppleMusicWindow, T> act)
    {
        window = Find();
        var front = GetForegroundWindow();
        // From the song before, while nobody was there.
        if (owed != 0 && front == window) front = owed;
        owed = 0;
        GetWindowThreadProcessId(front, out var owner);
        // While this app is in front it may forbid others to push themselves forward.
        var locked = owner == (uint)Environment.ProcessId && LockSetForegroundWindow(1);
        var wasMinimized = window == 0 || IsIconic(window);
        var above = window == 0 || wasMinimized ? 0 : GetWindow(window, Above);
        using var done = new ManualResetEventSlim();
        int times = 0, tries = 0;
        waiting++;
        // A link brings Apple Music to the front whoever asks. It goes back at once, not when the song has been found.
        var guard = front == 0 || front == window ? null : new Thread(() =>
        {
            var isFront = false;
            long next = 0;
            while (!done.Wait(8))
            {
                if (window == 0 || GetForegroundWindow() != window) { isFront = false; continue; }
                if (!isFront)
                {
                    isFront = true;
                    // Someone who keeps clicking on Apple Music wants to see it.
                    if (++times > 3) return;
                    (next, tries) = (0, 0);
                    SetWindowPos(window, wasMinimized || above == 0 ? Bottom : above, 0, 0, 0, 0, OnlyOrder);
                }
                if (Environment.TickCount64 < next || tries >= (Idle < Away ? 8 : 2)) continue;
                tries++;
                next = Environment.TickCount64 + 50;
                if (Return(front)) SetWindowPos(window, wasMinimized || above == 0 ? Bottom : above, 0, 0, 0, 0, OnlyOrder);
            }
        }) { IsBackground = true, Name = "Front" };
        guard?.Start();
        try
        {
            // The menu of a row only opens in a window that is not minimised.
            if (window != 0 && wasMinimized) { ShowWindow(window, ShowNoActivate); SetWindowPos(window, Bottom, 0, 0, 0, 0, OnlyOrder); }
            return act(this);
        }
        finally
        {
            done.Set();
            guard?.Join(200);
            if (locked)
            {
                LockSetForegroundWindow(2);
                // Its button in the taskbar asks for attention instead.
                if (window != 0) FlashWindowEx(new Flash { Size = Marshal.SizeOf<Flash>(), Window = window });
            }
            if (window != 0)
            {
                if (times <= 3 && front != 0 && front != window && GetForegroundWindow() == window && !Return(front)) ReturnLater(front, window, waiting);
                if (wasMinimized) ShowWindow(window, ShowMinimizedNoActivate);
            }
            if (times > 0) Log.Write($"Apple Music came to the front {times} times, {tries} tries to send it back, now {(GetForegroundWindow() == window ? "still there" : "gone")}, last input {Idle / 1000} s ago");
        }
    }

    private sealed record Place(Row Row, UiElement Root, bool FromPlaylist);

    private Started? Play()
    {
        if (InPlaylist() is { } a && Start(a)) return new(a.Row.Title, true);
        var wait = window == 0 ? 15000 : 8000;
        if (!OpenAlbum()) return null;
        for (var attempt = 0; attempt < 2; attempt++) if (InAlbum(wait) is { } b && Start(b)) return new(b.Row.Title, false);
        return null;
    }

    private Place? Open()
    {
        if (InPlaylist() is { } a) return a;
        var wait = window == 0 ? 15000 : 8000;
        return OpenAlbum() ? InAlbum(wait) : null;
    }

    private Place? Here(bool fromPlaylist)
    {
        Place? place = null;
        Until(() =>
        {
            if (UiElement.FromWindow(window)?.ById("NavView") is not { } root) return false;
            var rows = root.OfClass(RowClass);
            var row = fromPlaylist ? rows.Where(r => r.Position == wanted.Entry.Position).Select(Row.Read).FirstOrDefault(r => r?.Fits(wanted.Entry) >= Row.Enough) : Best(rows);
            place = row == null ? null : new(row, root, fromPlaylist);
            return place != null;
        }, 500);
        return place;
    }

    private Row? Best(List<UiElement> rows) => rows.Select(Row.Read).OfType<Row>().Select(r => (Row: r, Fit: Math.Max(r.Fits(wanted.Entry), wanted.Listed is { } l ? r.Fits(l) : 0))).Where(r => r.Fit >= Row.Enough).OrderByDescending(r => r.Fit).FirstOrDefault().Row;

    /// <summary>Milliseconds since someone has touched the keyboard or the mouse.</summary>
    private static uint Idle { get { var last = new LastInput { Size = 8 }; return GetLastInputInfo(ref last) ? unchecked((uint)Environment.TickCount - last.Time) : 0; } }
    private const uint Away = 60_000;

    /// <summary>
    /// Gives the front back to whoever had it. Windows lets the program do that which has sent the last input, and an empty movement of the mouse counts.
    /// That would also wake the screen, so it is not done while nobody is there.
    /// </summary>
    private static bool Return(nint front)
    {
        if (Idle < Away) SendInput(1, default(Input), Marshal.SizeOf<Input>());
        SetForegroundWindow(front);
        if (GetForegroundWindow() == front) return true;
        // Where that is refused, the button in the taskbar begins to flash.
        FlashWindowEx(new Flash { Size = Marshal.SizeOf<Flash>(), Window = front });
        return false;
    }

    private static volatile int waiting;
    private static nint owed;

    /// <summary>Nobody is there to see it, so the front goes back with the first touch, before anything is typed into the wrong window.</summary>
    private static void ReturnLater(nint front, nint window, int number)
    {
        owed = front;
        new Thread(() =>
        {
            for (; number == waiting && GetForegroundWindow() == window; Thread.Sleep(100))
                if (Idle < 1000) { for (var i = 0; i < 5 && !Return(front); i++) Thread.Sleep(30); break; }
            if (number == waiting) owed = 0;
        }) { IsBackground = true, Name = "Front, later" }.Start();
    }

    private bool Until(Func<bool> done, int ms)
    {
        for (var w = Stopwatch.StartNew(); !done(); Thread.Sleep(30))
        {
            cancel.ThrowIfCancellationRequested();
            if (w.ElapsedMilliseconds > ms) return false;
        }
        return true;
    }

    private Place? InPlaylist()
    {
        if (window == 0 || wanted.Playlist.Length == 0) return null;
        if (UiElement.FromWindow(window)?.ById("NavView") is not { } root) return null;
        var mark = $"-PID:0x{wanted.Playlist.ToLowerInvariant()}-";
        if (root.OfType(UiElement.ListItem).FirstOrDefault(i => i.Id.Contains(mark, StringComparison.OrdinalIgnoreCase)) is not { } entry || !entry.Select()) return null;
        Row? row = null;
        var scrolled = false;
        // The rows of the page before are still there for a moment, so only a row with the right song counts.
        Until(() =>
        {
            var rows = root.OfClass(RowClass).Where(r => r.Position > 0).ToList();
            if (rows.FirstOrDefault(r => r.Position == wanted.Entry.Position) is { } r0 && Row.Read(r0) is { } found && found.Fits(wanted.Entry) >= Row.Enough) { row = found; return true; }
            if (rows.Count > 0 && rows[0].Total is var total && total >= wanted.Entry.Position && !scrolled && rows.All(r => r.Position != wanted.Entry.Position))
                scrolled = rows[0].Parent is { } list && list.ScrollTo(100.0 * (wanted.Entry.Position - 1) / Math.Max(1, total));
            else scrolled = false;
            return false;
        }, 3500);
        return row != null ? new(row, root, true) : null;
    }

    private bool OpenAlbum()
    {
        if (wanted.Album == 0) return false;
        var country = CatalogSearch.Country.ToLowerInvariant();
        try { Process.Start(new ProcessStartInfo($"music://music.apple.com/{country}/album/x/{wanted.Album}?i={wanted.Song}") { UseShellExecute = true })?.Dispose(); }
        catch (System.ComponentModel.Win32Exception) { return false; }
        return window != 0 || Until(() => (window = Find()) != 0, 20000);
    }

    private Place? InAlbum(int wait)
    {
        Row? row = null;
        UiElement? root = null;
        var step = 0;
        Until(() =>
        {
            root ??= UiElement.FromWindow(window)?.ById("NavView");
            if (root == null) return false;
            var rows = root.OfClass(RowClass);
            row = Best(rows);
            if (row != null) return true;
            // Long albums only have the rows near the window. The page may also not be there yet, so this waits a little first.
            if (++step > 40 && step % 8 == 0 && rows.LastOrDefault()?.Parent is { Scroll: { } s } list) list.ScrollTo(s.At >= 99 ? 0 : s.At + Math.Max(4, s.View * 0.8));
            return false;
        }, wait);
        return row != null ? new(row, root!, false) : null;
    }

    /// <summary>From here on nothing may stop it: a menu that stays open would be in the user's way.</summary>
    private bool Start(Place place)
    {
        var (row, root, _) = place;
        cancel.ThrowIfCancellationRequested();
        Until(() => wanted.IsReady(Age()), 8000);
        if (IsIconic(window)) ShowWindow(window, ShowNoActivate);
        if (!row.More.Invoke()) return false;
        var all = UiElement.FromWindow(window) ?? root;
        for (var w = Stopwatch.StartNew(); w.ElapsedMilliseconds < 2500; Thread.Sleep(25))
        {
            var items = all.OfClass(MenuClass);
            if (items.Count == 0) continue;
            if (items.FirstOrDefault(i => IsPlay(i.Name, row.Title)) is { } play && play.Invoke()) return true;
            // The items come one after another.
            if (w.ElapsedMilliseconds > 1500) break;
        }
        // An open menu goes away with the window.
        ShowWindow(window, ShowMinimizedNoActivate);
        Thread.Sleep(80);
        ShowWindow(window, ShowNoActivate);
        return false;
    }

    /// <summary>Seconds since Apple Music was started.</summary>
    private double Age()
    {
        GetWindowThreadProcessId(window, out var id);
        try { using var p = Process.GetProcessById((int)id); return (DateTime.Now - p.StartTime).TotalSeconds; }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception) { return double.MaxValue; }
    }

    /// <summary>「播放「title」」 and nothing else: the same menu can delete the song.</summary>
    internal static bool IsPlay(string item, string title)
    {
        var at = item.IndexOf(title, StringComparison.Ordinal);
        if (title.Length == 0 || at < 0) return false;
        var rest = Quotes().Replace(item.Remove(at, title.Length), "");
        return rest is "播放" or "Play" or "再生" or "を再生" or "재생";
    }

    [GeneratedRegex("[\\s\"'“”‘’「」『』《》〈〉«»„]")] private static partial Regex Quotes();
    [GeneratedRegex(@"(?<!\d)\d{1,3}(?=\s*$)")] private static partial Regex LastNumber();
    [GeneratedRegex(@"^\d{1,3}\.\s+")] private static partial Regex Numbered();
    [GeneratedRegex(@"^(?:(\d+):)?(\d{1,3}):(\d\d)$")] private static partial Regex Clock();

    /// <summary>A row in a list of songs: its texts, and the button that opens its menu.</summary>
    internal sealed record Row(string Title, string[] Texts, double Duration, int Number, UiElement More)
    {
        public const int Enough = 4;

        public static Row? Read(UiElement e)
        {
            var texts = e.OfType(UiElement.Text).Select(t => t.Name.Trim()).Where(t => t.Length > 0).ToArray();
            if (texts.Length == 0 || e.OfType(UiElement.Button).LastOrDefault() is not { } more) return null;
            return Make(texts, more, e.Name);
        }

        /// <summary>The song that Apple Music has loaded shows moving bars instead of its number, which is then only in the name of the row: "音軌 2 Title 3 分鐘，4 秒".</summary>
        internal static Row Make(string[] texts, UiElement more, string name = "")
        {
            var time = texts.Select(t => Clock().Match(t)).LastOrDefault(m => m.Success);
            int N(int g) => time!.Groups[g].Success ? int.Parse(time.Groups[g].Value) : 0;
            var number = texts.Length > 1 && int.TryParse(texts[0], out var n) && n < 1000 && !Clock().IsMatch(texts[1]) ? n : 0;
            var title = texts.Skip(number > 0 ? 1 : 0).FirstOrDefault(t => !Clock().IsMatch(t)) ?? "";
            if (number == 0 && title.Length > 0 && name.IndexOf(title, StringComparison.Ordinal) is > 0 and var at && LastNumber().Match(name[..at]) is { Success: true } last) number = int.Parse(last.Value);
            return new(title, texts, time == null ? 0 : N(1) * 3600 + N(2) * 60 + N(3), number, more);
        }

        // Some titles in a library are the names of files, with the number in front.
        private bool HasTitle(MusicEntry e) => Title.Length > 0 && (Title == e.Title || TitleFingerprint.Of(Title).Core is var core && (core == TitleFingerprint.Of(e.Title).Core ||
            (Numbered().Match(e.Title) is { Success: true } n && core == TitleFingerprint.Of(e.Title[n.Length..]).Core)));

        /// <summary>Under the heading of a work the rows only have the names of its movements.</summary>
        private bool IsPartOf(MusicEntry e)
        {
            string whole = Quotes().Replace(e.Title, ""), part = Quotes().Replace(Title, "");
            return part.Length > 2 && whole.Length > part.Length + 1 && whole.EndsWith(part, StringComparison.OrdinalIgnoreCase) && whole[^(part.Length + 1)] is ':' or '：' or '-' or '–';
        }

        /// <summary>The title and the length, or the number and the length: classical albums write titles in another way than the library.</summary>
        public int Fits(MusicEntry e)
        {
            var isSame = HasTitle(e);
            var isLong = Duration > 0 && e.Duration > 0 && Math.Abs(Duration - e.Duration) <= 1.6;
            return (isSame ? 3 : IsPartOf(e) ? 2 : 0) + (isLong ? 3 : 0) + (Number > 0 && Number == e.TrackNumber ? 1 : 0) + (Title == e.Title ? 1 : 0);
        }
    }
}
