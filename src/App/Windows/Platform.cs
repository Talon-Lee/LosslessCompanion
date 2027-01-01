using System.Runtime.InteropServices;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Threading;
using Microsoft.Win32;
using Windows.Devices.Enumeration;
using Windows.Globalization;
using Windows.Media.Devices;

namespace LosslessCompanion.UI;

/// <summary>What only Windows has: one running copy, the icon in the notification area, media keys, notifications and news about devices.</summary>
public static partial class Platform
{
    public const string AppId = "LosslessCompanion";
    private static TrayIcon? tray;
    private static MediaControls? controls;
    private static DeviceWatcher? watcher;
    private static DispatcherTimer? devicesChanged;

    [LibraryImport("shell32.dll", StringMarshalling = StringMarshalling.Utf16)] private static partial int SetCurrentProcessExplicitAppUserModelID(string id);
    [LibraryImport("user32.dll", EntryPoint = "SystemParametersInfoW")] private static partial int SystemParametersInfo(uint action, uint parameter, out int value, uint update);

    public static int Start(string[] args, Func<int> run)
    {
        switch (args.FirstOrDefault())
        {
            case "--shortcut": return Shortcut.Create();
            case "--remove-shortcut": return Shortcut.Remove();
        }
        var quits = args.Contains("--quit");
        using var mine = new Mutex(true, @"Local\" + AppId, out var isFirst);
        using var call = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\" + AppId + ".Show");
        using var end = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\" + AppId + ".Quit");
        if (quits) return isFirst ? 0 : AskToQuit(mine, end);
        var commands = TaskbarMenu.Commands.Select(c => new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\" + AppId + c)).ToArray();
        if (Array.IndexOf(TaskbarMenu.Commands, args.FirstOrDefault()) is >= 0 and var command)
        {
            // Without a running copy there is nothing to control, and a command must not start the app.
            if (!isFirst) commands[command].Set();
            return 0;
        }
        // Started after an update in the background: a copy that is already there stays where it is.
        App.StartsHidden = args.Contains("--hidden");
        if (!isFirst) { if (!App.StartsHidden) call.Set(); return 0; }
        // The setup is replacing the files and starts the app itself when it is done.
        if (Updating.IsInstalling) return 0;
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Log.Write("Unhandled: " + e.ExceptionObject);
        TaskScheduler.UnobservedTaskException += (_, e) => { Log.Error("Task", e.Exception); e.SetObserved(); };
        Log.Write($"Start {typeof(Platform).Assembly.GetName().Version} on {Environment.OSVersion.Version}");
        _ = SetCurrentProcessExplicitAppUserModelID(AppId);
        // SPI_GETCLIENTAREAANIMATION: "Animation effects" in the accessibility settings.
        if (SystemParametersInfo(0x1042, 0, out var animates, 0) != 0) Motion.Reduced = animates == 0;
        TitleFingerprint.JapaneseReader = Read;
        App.Stream = m => new AppleMusicTransport(m.Bridge);
        App.Started = (app, desktop) => Begin(app, desktop, [call, end, .. commands]);
        var code = run();
        Updating.AfterRun();
        return code;
    }

    /// <summary>The setup program has to replace the files, which only works once the running copy has gone. 0 when it has.</summary>
    private static int AskToQuit(Mutex running, EventWaitHandle end)
    {
        end.Set();
        try { return running.WaitOne(8000) ? 0 : 1; }
        catch (AbandonedMutexException) { return 0; }
    }

    /// <summary>Kana for Japanese titles, from the dictionary of Windows. It gives nothing when Japanese is not there.</summary>
    private static string? Read(string text)
    {
        try
        {
            var words = JapanesePhoneticAnalyzer.GetWords(text);
            return words.Count == 0 ? null : string.Concat(words.Select(w => w.YomiText));
        }
        catch (Exception) { return null; }
    }

    private static void Begin(App app, IClassicDesktopStyleApplicationLifetime desktop, EventWaitHandle[] calls)
    {
        // A mistake in one page must not stop the music.
        Dispatcher.UIThread.UnhandledException += (_, e) => { Log.Error("Interface", e.Exception); e.Handled = true; };
        new Thread(() =>
        {
            try
            {
                while (true)
                {
                    Action act = WaitHandle.WaitAny(calls) switch
                    {
                        0 => () => App.Window.Reveal(),
                        1 => () => { Updating.Called(); Quit(); },
                        2 => () => App.Model.Player.TogglePause(),
                        3 => () => App.Model.Player.Next(),
                        4 => () => App.Model.Player.Previous(),
                        _ => Quit,
                    };
                    Dispatcher.UIThread.Post(act);
                }
            }
            catch (ObjectDisposedException) { }
        }) { IsBackground = true, Name = "Calls" }.Start();
        MakeTray(app);
        Updating.Begin(desktop);
        controls = new();
        App.Window.Opened += (_, _) => controls.Attach(App.Window.TryGetPlatformHandle()?.Handle ?? 0);
        App.Model.Player.Changed += controls.Update;
        App.Model.Player.Changed += UpdateTray;
        desktop.Exit += (_, _) => { TaskbarMenu.Clear(); controls.Dispose(); tray?.Dispose(); (App.Model.Stream as IDisposable)?.Dispose(); AppleMusicVeil.Stop(); };
        // A run that ended in the middle of a song's start has left Apple Music invisible.
        _ = Task.Run(AppleMusicVeil.Restore);

        // A DAC that is plugged in sends several messages at once; one look a moment later covers them all.
        devicesChanged = new() { Interval = TimeSpan.FromMilliseconds(600) };
        devicesChanged.Tick += (_, _) => { devicesChanged.Stop(); App.Model.RefreshDevices(); };
        static void Changed() => Dispatcher.UIThread.Post(() => { devicesChanged!.Stop(); devicesChanged.Start(); });
        try
        {
            MediaDevice.DefaultAudioRenderDeviceChanged += (_, _) => Changed();
            watcher = DeviceInformation.CreateWatcher(DeviceClass.AudioRender);
            watcher.Added += (_, _) => Changed();
            watcher.Removed += (_, _) => Changed();
            watcher.Updated += (_, _) => Changed();
            watcher.Start();
        }
        catch (Exception e) { Log.Error("Devices", e); }
        Rehearsal.Begin();
    }

    private static NativeMenuItem? song, toggle, next, previous, open, quit;

    private static void MakeTray(App app)
    {
        static NativeMenuItem Item(string text, Action act) { var i = new NativeMenuItem(text); i.Click += (_, _) => act(); return i; }
        song = new("") { IsEnabled = false, IsVisible = false };
        toggle = Item("", () => App.Model.Player.TogglePause());
        next = Item("", () => App.Model.Player.Next());
        previous = Item("", () => App.Model.Player.Previous());
        open = Item("", () => App.Window.Reveal());
        quit = Item("", Quit);
        var menu = new NativeMenu();
        foreach (var i in new NativeMenuItemBase[] { song, toggle, next, previous, new NativeMenuItemSeparator(), open, quit }) menu.Add(i);
        tray = new() { Icon = new(App.AssetStream("app.ico")), ToolTipText = "Lossless Companion", Menu = menu, IsVisible = true };
        tray.Clicked += (_, _) => App.Window.Reveal();
        TrayIcon.SetIcons(app, [tray]);
        App.CanHide = true;
        App.LanguageChanged = UpdateTray;
        UpdateTray();
    }

    internal static void Quit() { App.Window.Quits = true; App.Window.Close(); }

    private static void UpdateTray()
    {
        if (tray == null) return;
        var p = App.Model.Player;
        var item = p.Current;
        song!.IsVisible = item != null;
        song.Header = item == null ? "" : $"{item.Title} — {item.Artist}";
        toggle!.Header = L.T(p.Status == PlaybackStatus.Playing ? "暫停" : "播放");
        (next!.Header, previous!.Header, open!.Header, quit!.Header) = (L.T("下一首"), L.T("上一首"), L.T("打開 Lossless Companion"), L.T("結束"));
        toggle.IsEnabled = next.IsEnabled = previous.IsEnabled = item != null;
        // The system cuts longer texts in the middle of a character.
        var tip = item == null ? "Lossless Companion" : $"{item.Title} — {item.Artist}";
        TaskbarMenu.Update(p.Status, item != null);
        tray.ToolTipText = tip.Length > 120 ? tip[..119] + "…" : tip;
    }

    /// <summary>Notifications of an app without a package need its name and picture under this key.</summary>
    public static void Register(string icon)
    {
        using var key = Registry.CurrentUser.CreateSubKey(@"Software\Classes\AppUserModelId\" + AppId);
        key.SetValue("DisplayName", "Lossless Companion");
        key.SetValue("IconUri", icon);
    }
}
