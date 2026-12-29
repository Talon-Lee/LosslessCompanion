using System.Runtime.InteropServices;
using LosslessCompanion.Interface;

namespace LosslessCompanion.UI;

/// <summary>
/// Keeps Apple Music out of sight while it is made to play a song. A link brings it to the front whoever asks, sometimes once more seconds later.
/// So its windows are made fully transparent, which its automation does not mind, the front is given back, and it is watched until it keeps quiet.
/// A veil lasts from <see cref="Begin"/> until a while after <see cref="End"/>, and has a thread of its own.
/// </summary>
internal static partial class AppleMusicVeil
{
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool EnumThreadWindows(uint thread, AppleMusicWindow.WindowVisitor visit, nint state);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool IsWindow(nint window);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool IsIconic(nint window);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool ShowWindow(nint window, int how);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool ShowWindowAsync(nint window, int how);
    [LibraryImport("user32.dll")] private static partial nint GetForegroundWindow();
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool SetForegroundWindow(nint window);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool LockSetForegroundWindow(uint how);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool SetWindowPos(nint window, nint after, int x, int y, int width, int height, uint how);
    [LibraryImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] private static partial nint GetWindowLong(nint window, int index);
    [LibraryImport("user32.dll", EntryPoint = "SetWindowLongPtrW")] private static partial nint SetWindowLong(nint window, int index, nint value);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool GetLayeredWindowAttributes(nint window, out uint key, out byte alpha, out uint flags);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool SetLayeredWindowAttributes(nint window, uint key, byte alpha, uint flags);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool GetCursorPos(out Point point);
    [LibraryImport("user32.dll")] private static partial nint WindowFromPoint(Point point);
    [LibraryImport("user32.dll")] private static partial nint GetAncestor(nint window, uint which);
    [LibraryImport("user32.dll", EntryPoint = "GetClassNameW", StringMarshalling = StringMarshalling.Utf16)] private static partial int GetClassName(nint window, [Out] char[] name, int length);
    [LibraryImport("user32.dll")] private static partial uint SendInput(uint count, in Input input, int size);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool GetLastInputInfo(ref LastInput info);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool FlashWindowEx(in Flash flash);
    [StructLayout(LayoutKind.Sequential)] private struct Point { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] private struct LastInput { public uint Size, Time; }
    [StructLayout(LayoutKind.Sequential)] private struct Input { public uint Type, Padding; public int X, Y; public uint Data, Flags, Time; public nint Extra; }
    [StructLayout(LayoutKind.Sequential)] private struct Flash { public int Size; public nint Window; public uint Flags, Count, Timeout; }
    private const int ShowNoActivate = 4, Minimize = 6, ShowMinimizedNoActivate = 7, ExtendedStyle = -20;
    private const nint Layered = 0x80000, Bottom = 1;
    private const uint UseAlpha = 2, OnlyOrder = 0x4013;   // no move, no size, no activation, and no waiting for Apple Music, which is busy with its page
    private const uint Away = 60_000;

    /// <summary>Guards everything here.</summary>
    private static readonly Lock Gate = new();
    private static readonly ManualResetEventSlim Quit = new();
    private static Veil? veil;
    private static Thread? watcher;
    /// <summary>Begins without their end. A song that was given up on can still be at work when the next one begins.</summary>
    private static int calls;
    private static bool locked;
    /// <summary>When an empty movement of the mouse was last sent from here, which counts as input too.</summary>
    private static uint sent;

    /// <summary>
    /// Before Apple Music is asked for anything; the window is 0 while it does not run. False when the user is working in it: then it is
    /// left as it is, and <see cref="End"/> is not to be called.
    /// </summary>
    public static bool Begin(nint window)
    {
        lock (Gate)
        {
            if (Quit.IsSet) return false;
            var front = GetForegroundWindow();
            var inFront = window != 0 && IsOfThread(front, ThreadOf(window));
            if (veil == null && inFront && !IsIconic(window)) return false;
            calls++;
            AppleMusicWindow.GetWindowThreadProcessId(front, out var owner);
            // While this app is in front it may forbid others to push themselves forward.
            if (!locked) locked = owner == (uint)Environment.ProcessId && LockSetForegroundWindow(1);
            var isNew = veil == null;
            veil ??= new();
            if (!inFront && front != 0) veil.Front = front;
            veil.Take(window);
            // The menu of a row only opens in a window that is not minimised.
            if (window != 0) Show(window);
            if (isNew)
            {
                watcher = new Thread(veil.Watch) { IsBackground = true, Name = "Veil" };
                watcher.Start();
            }
            return true;
        }
    }

    /// <summary>Right before a link is opened.</summary>
    public static void Opened()
    {
        lock (Gate) veil?.Opened();
    }

    /// <summary>Puts Apple Music away. The veil stays on for a while, in case it comes back.</summary>
    public static void End()
    {
        lock (Gate)
        {
            if (--calls > 0) return;
            if (locked)
            {
                LockSetForegroundWindow(2);
                // A button in the taskbar that asked for attention meanwhile stops doing so.
                if (veil is { Window: not 0 and var window }) StopFlashing(window);
                locked = false;
            }
            veil?.Ended();
        }
    }

    /// <summary>Restores a window that has no alpha, which a veil leaves behind when this app ends in the middle of it.</summary>
    public static void Restore()
    {
        var window = AppleMusicWindow.Find();
        if (window == 0 || !Gate.TryEnter(500)) return;
        try
        {
            if (veil == null) EnumThreadWindows(ThreadOf(window), (w, _) => { if (IsClear(w)) Unveil(w, true); return true; }, 0);
        }
        finally { Gate.Exit(); }
    }

    /// <summary>When this app ends: Apple Music is left minimised and opaque.</summary>
    public static void Stop()
    {
        Quit.Set();
        watcher?.Join(1000);
        Restore();
    }

    /// <summary>Opens a minimised window behind all others, without giving it the front.</summary>
    public static void Show(nint window)
    {
        if (!IsIconic(window)) return;
        ShowWindow(window, ShowNoActivate);
        ToBottom(window);
    }

    /// <summary>An open menu goes away with the window.</summary>
    public static void CloseMenu(nint window)
    {
        ShowWindow(window, ShowMinimizedNoActivate);
        Thread.Sleep(80);
        ShowWindow(window, ShowNoActivate);
    }

    private static void ToBottom(nint window) => SetWindowPos(window, Bottom, 0, 0, 0, 0, OnlyOrder);
    private static uint ThreadOf(nint window) => AppleMusicWindow.GetWindowThreadProcessId(window, out _);
    private static bool IsOfThread(nint window, uint thread) => window != 0 && thread != 0 && ThreadOf(window) == thread;
    private static bool IsClear(nint window) => (GetWindowLong(window, ExtendedStyle) & Layered) != 0 && GetLayeredWindowAttributes(window, out _, out var alpha, out var flags) && flags == UseAlpha && alpha == 0;

    private static void Unveil(nint window, bool added)
    {
        SetLayeredWindowAttributes(window, 0, 255, UseAlpha);
        if (added) SetWindowLong(window, ExtendedStyle, GetWindowLong(window, ExtendedStyle) & ~Layered);
    }

    private static uint LastInputAt() { var last = new LastInput { Size = 8 }; return GetLastInputInfo(ref last) ? last.Time : 0; }
    /// <summary>Milliseconds since someone has touched the keyboard or the mouse.</summary>
    private static uint Idle => unchecked((uint)Environment.TickCount - LastInputAt());

    /// <summary>Whether someone has just touched the keyboard or the mouse, other than this app.</summary>
    private static bool IsTouched => Idle < 700 && Math.Abs(unchecked((int)(LastInputAt() - sent))) > 50;

    /// <summary>Whether the pointer is on a taskbar, which is where a window is asked for.</summary>
    private static bool IsAtTaskbar()
    {
        if (!GetCursorPos(out var at)) return false;
        var name = new char[64];
        var n = GetClassName(GetAncestor(WindowFromPoint(at), 2), name, name.Length);
        return name.AsSpan(0, n) is "Shell_TrayWnd" or "Shell_SecondaryTrayWnd";
    }

    private static void StopFlashing(nint window) => FlashWindowEx(new Flash { Size = Marshal.SizeOf<Flash>(), Window = window });

    /// <summary>
    /// Gives the front back to whoever had it. Windows lets the program do that which has sent the last input, and an empty movement of the mouse counts.
    /// That would also wake the screen, so it is not done while nobody is there.
    /// </summary>
    private static bool Return(nint front)
    {
        if (!IsWindow(front)) return false;
        if (Idle < Away)
        {
            sent = unchecked((uint)Environment.TickCount);
            SendInput(1, default(Input), Marshal.SizeOf<Input>());
        }
        SetForegroundWindow(front);
        if (GetForegroundWindow() == front) return true;
        // Where that is refused, the button in the taskbar begins to flash.
        StopFlashing(front);
        return false;
    }

    /// <summary>One veil. Everything in it happens under the gate.</summary>
    private sealed class Veil
    {
        /// <summary>Apple Music's window, 0 while there is none.</summary>
        public nint Window { get; private set; }
        /// <summary>Who gets the front back.</summary>
        public nint Front;
        private uint thread;
        /// <summary>The windows that have been made transparent, and whether they were made layered for it.</summary>
        private readonly Dictionary<nint, bool> veiled = [];
        private long linkAt, endAt, frontAt, nextFind, nextTry, longest;
        private int times, sinceLink, tries;
        private bool isFront, dropped, wasSet, wasMinimized;

        public void Take(nint window)
        {
            if (window == 0) return;
            (Window, thread) = (window, ThreadOf(window));
            Cover();
        }

        public void Opened() => (linkAt, sinceLink) = (Environment.TickCount64, 0);

        public void Ended()
        {
            endAt = Environment.TickCount64;
            PutAway();
        }

        public void Watch()
        {
            try
            {
                while (!Quit.Wait(8))
                    lock (Gate)
                        if (!Look()) return;
                lock (Gate)
                {
                    PutAway();
                    Lift("put away");
                }
            }
            catch (Exception e)
            {
                Log.Error("Apple Music, veil", e);
                lock (Gate) Lift("given up");
            }
        }

        /// <summary>False when the veil is over.</summary>
        private bool Look()
        {
            var now = Environment.TickCount64;
            if (Window != 0 && !IsWindow(Window))
            {
                Window = 0;
                thread = 0;
                veiled.Clear();
            }
            // The link starts Apple Music when it does not run.
            if (Window == 0 && now >= nextFind)
            {
                nextFind = now + 30;
                Take(AppleMusicWindow.Find());
            }
            // The menu of a row is a window of its own.
            Cover();
            var front = GetForegroundWindow();
            var inFront = IsOfThread(front, thread);
            // The user may have gone on to another window since the beginning.
            if (!inFront && !isFront && front != 0) Front = front;
            if (inFront && !isFront)
            {
                times++;
                sinceLink++;
                (frontAt, nextTry, tries) = (now, 0, 0);
                ToBottom(Window);
            }
            else if (!inFront && isFront) longest = Math.Max(longest, now - frontAt);
            isFront = inFront;
            var working = calls > 0;
            var restored = !working && Window != 0 && !IsIconic(Window);
            var isTouched = (inFront || restored) && IsTouched;
            switch (VeilMath.Decide(inFront, restored, isTouched, isTouched && IsAtTaskbar(), sinceLink, working, now, linkAt, endAt, frontAt))
            {
                case VeilStep.LetUser:
                    Lift("left to the user");
                    return false;
                case VeilStep.Done:
                    PutAway();
                    Lift("put away");
                    return false;
                case VeilStep.PushBack when now >= nextTry:
                    nextTry = now + 50;
                    PushBack(inFront, working);
                    break;
            }
            if (dropped && working && !inFront && IsIconic(Window))
            {
                Show(Window);
                dropped = false;
            }
            return true;
        }

        private void PushBack(bool inFront, bool working)
        {
            var isBack = false;
            if (inFront && tries++ < 2 && (isBack = Return(Front))) wasSet = true;
            if (inFront && !isBack)
            {
                if (tries <= 2 && IsWindow(Front)) return;
                // Windows gives the front to the next window then.
                ShowWindowAsync(Window, Minimize);
                (wasMinimized, dropped) = (true, true);
            }
            else if (working) ToBottom(Window);
            else ShowWindowAsync(Window, ShowMinimizedNoActivate);
        }

        private void PutAway()
        {
            if (Window == 0) Take(AppleMusicWindow.Find());
            if (Window == 0 || !IsWindow(Window)) return;
            var inFront = IsOfThread(GetForegroundWindow(), thread);
            if (inFront && Return(Front)) (wasSet, inFront) = (true, false);
            // Without activation it would stay the active window.
            if (inFront) wasMinimized = true;
            ShowWindow(Window, inFront ? Minimize : ShowMinimizedNoActivate);
        }

        private void Cover()
        {
            if (thread == 0) return;
            EnumThreadWindows(thread, (w, _) =>
            {
                if (!AppleMusicWindow.IsWindowVisible(w)) return true;
                // One that is clear already was left so by a veil before, and is restored with the rest.
                if (IsClear(w))
                {
                    veiled.TryAdd(w, true);
                    return true;
                }
                var style = GetWindowLong(w, ExtendedStyle);
                if ((style & Layered) == 0)
                {
                    SetWindowLong(w, ExtendedStyle, style | Layered);
                    veiled[w] = true;
                }
                else veiled.TryAdd(w, false);
                SetLayeredWindowAttributes(w, 0, 0, UseAlpha);
                return true;
            }, 0);
        }

        private void Lift(string how)
        {
            foreach (var (w, added) in veiled)
                if (IsOfThread(w, thread)) Unveil(w, added);
            veil = null;
            if (isFront) longest = Math.Max(longest, Environment.TickCount64 - frontAt);
            var back = (wasSet, wasMinimized) switch { (true, true) => "set and minimised", (true, false) => "set", (false, true) => "minimised", _ => "not by us" };
            Log.Write($"Apple Music came to the front {times} times, at most {longest} ms, front given back: {back}, {how}");
        }
    }
}
