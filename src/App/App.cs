using System.Diagnostics;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Avalonia.Styling;
using Avalonia.Themes.Fluent;
using Avalonia.Threading;

namespace LosslessCompanion.UI;

public sealed class App : Application
{
    public static AppModel Model { get; set; } = null!;
    public static Navigation Nav { get; set; } = null!;
    public static MainWindow Window { get; set; } = null!;
    public static Updater Updates { get; private set; } = null!;
    /// <summary>Restarts into the downloaded version; set by the platform.</summary>
    public static Action? Install { get; set; }
    /// <summary>Started after an update in the background: nothing is shown until it is asked for.</summary>
    public static bool StartsHidden { get; set; }
    /// <summary>There is an icon in the notification area to come back from.</summary>
    public static bool CanHide { get; set; }
    private static readonly Stopwatch Clock = Stopwatch.StartNew();
    public static double Now => Clock.Elapsed.TotalSeconds;

    public static Stream AssetStream(string name) => AssetLoader.Open(new Uri("avares://LosslessCompanion/Assets/" + name));
    public static Bitmap Asset(string name) { using var s = AssetStream(name); return new(s); }

    public override void Initialize()
    {
        Name = "Lossless Companion";
        Styles.Add(new FluentTheme());
        // Menus and tips as in the rest of the app: 7 px corners and 13 pt text.
        Resources["OverlayCornerRadius"] = new CornerRadius(8);
        Resources["ControlCornerRadius"] = new CornerRadius(6);
        Resources["ToolTipContentThemeFontSize"] = 12.0;
        Resources["MenuFlyoutItemThemePadding"] = new Thickness(11, 6, 11, 7);
        Resources["FlyoutContentPadding"] = new Thickness(0);
        Resources["FlyoutContentThemePadding"] = new Thickness(0);
        Resources["ContentControlThemeFontFamily"] = Look.Font;
        Styles.Add(new Style(x => x.OfType<ToolTip>()) { Setters = { new Setter(ToolTip.FontFamilyProperty, Look.Font), new Setter(ToolTip.PaddingProperty, new Thickness(9, 6)) } });
        Styles.Add(new Style(x => x.OfType<MenuItem>()) { Setters = { new Setter(MenuItem.FontFamilyProperty, Look.Font), new Setter(MenuItem.FontSizeProperty, 13.0) } });
        Styles.Add(new Style(x => x.OfType<FlyoutPresenter>()) { Setters = { new Setter(FlyoutPresenter.PaddingProperty, new Thickness(0)), new Setter(FlyoutPresenter.FontFamilyProperty, Look.Font) } });
    }

    /// <summary>Set before the start by the platform: what plays Apple Music, and what else belongs to Windows.</summary>
    public static Func<AppModel, IStreamTransport> Stream { get; set; } = _ => new InertStream();
    public static Action<App, IClassicDesktopStyleApplicationLifetime>? Started { get; set; }
    public static Action? LanguageChanged { get; set; }

    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            Launch(post => Dispatcher.UIThread.Post(post));
            // The lifetime shows the main window it has when it starts; one given later stays unseen.
            if (StartsHidden) Dispatcher.UIThread.Post(() => desktop.MainWindow = Window);
            else desktop.MainWindow = Window;
            desktop.ShutdownMode = ShutdownMode.OnMainWindowClose;
            desktop.ShutdownRequested += (_, _) => Window.Quits = true;
            desktop.Exit += (_, _) => Model.Dispose();
            Started?.Invoke(this, desktop);
            Model.Start();
        }
        base.OnFrameworkInitializationCompleted();
    }

    /// <summary>Makes the model and the window, and ties them together. The preview does the same without starting the scans.</summary>
    public static void Launch(Action<Action> post, Func<string?>? findMusic = null)
    {
        Model = new(post, Stream, () => Now, findMusic);
        Updates = new(AppPaths.Updates, AppPaths.File("update-v1.json"), typeof(App).Assembly.GetName().Version!);
        ApplyTheme();
        if (Current!.PlatformSettings is { } platform) platform.ColorValuesChanged += (_, _) => { if (Model.Settings.Appearance == AppearanceMode.System) ApplyTheme(); };
        Window = new();
        Window.Build();
        Model.IndexChanged += () => { Nav.Invalidate(); Window.Update(); TidyUp(); };
        Model.StatusChanged += () => Window.StatusChanged();
        Model.Player.Changed += () => Window.Update();
        Model.Loudness.Changed += () => Window.Update();
        Model.Folders.Changed += () => Nav.Invalidate();
        Model.Settings.Changed += () => Window.Update();
        Updates.Changed += () => post(() => Window.StatusChanged());
        var timer = new DispatcherTimer(DispatcherPriority.Normal) { Interval = TimeSpan.FromMilliseconds(100) };
        var fine = new DispatcherTimer(DispatcherPriority.Send) { Interval = TimeSpan.FromMilliseconds(10) };
        fine.Tick += (_, _) => { Model.Player.Tick(); if (!Model.Player.IsHandingOver) fine.Stop(); };
        timer.Tick += (_, _) => { Model.Tick(); Window.Tick(); if (Model.Player.IsHandingOver) fine.Start(); };
        timer.Start();
    }

    public static bool AppleMusicPlays => Model.Stream.Current is { IsPlaying: true };
    public static InstallFacts InstallFacts(bool busy = false, double away = 0) =>
        new(Updates.Ready != null, !Model.Settings.NoAutoUpdate, Updates.Attempts, Model.Player.Status, AppleMusicPlays, busy, away);

    private static DispatcherTimer? tidy;
    /// <summary>Reading a library leaves far more behind than the app needs afterwards, and nothing else would ask for its return. So that is done once it has come to rest.</summary>
    public static void TidyUp()
    {
        if (tidy == null)
        {
            tidy = new() { Interval = TimeSpan.FromSeconds(4) };
            tidy.Tick += (_, _) => { if (Model.IsLoading || Model.MusicSync == SyncState.Working) return; tidy.Stop(); Task.Run(() => GC.Collect(2, GCCollectionMode.Aggressive, true, true)); };
        }
        tidy.Stop();
        tidy.Start();
    }

    public static void ApplyTheme()
    {
        var system = Current!.PlatformSettings?.GetColorValues().ThemeVariant == PlatformThemeVariant.Dark;
        var (theme, dark) = (Model.Settings.Theme, Model.Settings.Appearance switch { AppearanceMode.Light => false, AppearanceMode.Dark => true, _ => system });
        if (Window is { IsVisible: true } w && (theme != Look.Current || dark != Look.IsDark)) ThemeReveal.Run(w, () => Look.Apply(theme, dark));
        else Look.Apply(theme, dark);
    }

    public static void ApplyLanguage()
    {
        L.IsEnglish = Model.Settings.Language switch { AppLanguage.English => true, AppLanguage.Chinese => false, _ => !System.Globalization.CultureInfo.CurrentUICulture.Name.StartsWith("zh", StringComparison.OrdinalIgnoreCase) };
        Window.Build();
        Nav.Go(new Destination.Section(Place.Settings));
        LanguageChanged?.Invoke();
    }
}
