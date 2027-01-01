using Avalonia.Animation;
using Avalonia.Controls.Chrome;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Threading;

namespace LosslessCompanion.UI;

public sealed class MainWindow : Window
{
    private Sidebar side = null!;
    private NowPlayingBar bar = null!;
    private QueuePanel queue = null!;
    private PlayerPage player = null!;
    private Grid library = null!;
    private Border queueSlot = null!, sideSlot = null!;
    public SheetHost Sheets { get; private set; } = null!;
    public TipLayer Tips { get; private set; } = null!;
    public MorphLayer Panels { get; private set; } = null!;
    private FlightLayer flight = null!;
    private bool showsPlayer, showsQueue, showsSidebar = true;
    private const double SideWidth = 236, QueueWidth = 320, DragStrip = 12;
    /// <summary>Close means quit, not hide.</summary>
    public bool Quits { get; set; }

    public MainWindow()
    {
        Title = "Lossless Companion";
        var s = App.Model.Settings;
        (Width, Height) = (s.WindowWidth is 0 ? 1360 : Math.Max(1040, s.WindowWidth), s.WindowHeight is 0 ? 860 : Math.Max(640, s.WindowHeight));
        (MinWidth, MinHeight) = (1040, 640);
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        if (s.IsMaximized) WindowState = WindowState.Maximized;
        ExtendClientAreaToDecorationsHint = true;
        ExtendClientAreaTitleBarHeightHint = 32;
        WindowDrawnDecorations.SetTitleBarDecorations(this, TitleBarDecorations.MinimizeButton | TitleBarDecorations.MaximizeButton | TitleBarDecorations.CloseButton);
        FontFamily = Look.Font;
        FontSize = 13;
        Background = Look.Background;
        Foreground = Look.Ink;
        Icon = new(App.AssetStream("app.ico"));
        TextOptions.SetTextRenderingMode(this, TextRenderingMode.Antialias);
        AddHandler(KeyDownEvent, OnKey, RoutingStrategies.Bubble);
        Hand.Watch(this);
        // The layers are made again with everything else; the window listens for the ones that are there now.
        Tips = new();
        Panels = new();
        Tips.Watch(this);
        Panels.Watch(this);
        Panels.Toggled += open => Tips.IsBlocked = open;
        // Where a flying cover starts and ends was measured for the old size.
        SizeChanged += (_, _) => flight?.Land();
        Closing += (_, e) => { if (!Quits && !App.Model.Settings.NoBackground && App.CanHide) { e.Cancel = true; Hide(); App.TidyUp(); } };
        SizeChanged += (_, _) => { if (WindowState == WindowState.Normal && IsVisible) (s.WindowWidth, s.WindowHeight) = (Width, Height); };
        PropertyChanged += (_, e) => { if (e.Property != WindowStateProperty) return; if (WindowState != WindowState.Minimized) { s.IsMaximized = WindowState == WindowState.Maximized; s.Save(); } else return; Fit(); };
    }

    /// <summary>A maximised window reaches a few pixels over the edges of the screen.</summary>
    private void Fit() => Padding = WindowState == WindowState.Maximized ? OffScreenMargin : default;

    /// <summary>Everything again, for a new language.</summary>
    public void Build()
    {
        App.Nav = new();
        side = new();
        bar = new();
        queue = new();
        player = new() { IsVisible = false, Opacity = 0 };
        Sheets = new();
        // Only the strip above the controls moves the window: a press that misses the volume by a little must not drag it.
        // The bar has to claim the rest itself, or Windows takes its upper 32 px for the title bar.
        WindowDecorationProperties.SetElementRole(bar, WindowDecorationsElementRole.User);
        var strip = new Border { Height = DragStrip, VerticalAlignment = VerticalAlignment.Top, Background = Brushes.Transparent };
        WindowDecorationProperties.SetElementRole(strip, WindowDecorationsElementRole.TitleBar);
        sideSlot = new() { Child = side, Width = showsSidebar ? SideWidth : 0, ClipToBounds = true };
        side.Width = SideWidth;
        side.HorizontalAlignment = HorizontalAlignment.Right;
        queueSlot = new() { Width = showsQueue ? QueueWidth : 0, ClipToBounds = true, Child = Ui.Columns("1,*", Ui.Line(true), queue).With(g => { g.Width = QueueWidth; g.HorizontalAlignment = HorizontalAlignment.Left; }) };
        var right = Ui.Rows("Auto,1,*", Ui.Layers(bar, strip), Ui.Line(), Ui.Columns("*,Auto", App.Nav, queueSlot));
        library = Ui.Columns("Auto,Auto,*", sideSlot, Ui.Line(true), right);
        flight = new();
        flight.Flying += on => { bar.HidesCover = on; player.HidesCover = on; };
        (Panels.Parent as Panel)?.Children.Remove(Panels);
        (Tips.Parent as Panel)?.Children.Remove(Tips);
        Content = Ui.Layers(library, player, flight, Panels, Tips, Sheets);
        App.Nav.Changed += () => { Tips.Dismiss(); Panels.Close(true); };
        App.Nav.Changed += side.Refresh;
        App.Nav.Go(new Destination.Section(Place.Home));
        Fit();
        Update();
    }

    private static void Slide(Border b, double width)
    {
        b.Transitions = Motion.Reduced ? null : [new DoubleTransition { Property = WidthProperty, Duration = Motion.Panel, Easing = Motion.Settle }];
        b.Width = width;
    }

    public bool ShowsQueue { get => showsQueue; set { if (showsQueue == value) return; showsQueue = value; Slide(queueSlot, value ? QueueWidth : 0); queue.Update(); if (value) queue.ShowCurrent(); bar.Update(); } }
    public bool ShowsSidebar { get => showsSidebar; set { if (showsSidebar == value) return; showsSidebar = value; Slide(sideSlot, value ? SideWidth : 0); bar.Update(); } }

    public bool ShowsPlayer
    {
        get => showsPlayer;
        set
        {
            value &= App.Model.Player.Current != null;
            if (showsPlayer == value) return;
            showsPlayer = value;
            Tips.Dismiss();
            Panels.Close(true);
            flight.Turn(value);
            player.Transitions = [Ui.Fade(OpacityProperty, value ? Motion.Page : Motion.Content)];
            if (value)
            {
                player.Update();
                player.IsVisible = true;
                Dispatcher.UIThread.Post(() => { if (showsPlayer) player.Opacity = 1; }, DispatcherPriority.Loaded);
                DispatcherTimer.RunOnce(() => { if (showsPlayer) library.IsVisible = false; }, Motion.Page);
            }
            else
            {
                library.IsVisible = true;
                PlayingBars.WakeAll();
                bar.Update();
                // The library is laid out again first, which can take longer than the whole fade.
                RequestAnimationFrame(_ => RequestAnimationFrame(_ =>
                {
                    if (showsPlayer) return;
                    player.Opacity = 0;
                    DispatcherTimer.RunOnce(() => { if (!showsPlayer) player.IsVisible = false; }, Motion.Content);
                }));
            }
        }
    }

    /// <summary>By a click on the cover or on the close button: the cover flies between the bar and the page.</summary>
    public void FlyPlayer(bool opens)
    {
        if (opens == showsPlayer || (opens && App.Model.Player.Current == null)) return;
        // The bar has to be laid out to know where its cover is.
        if (!opens) { library.IsVisible = true; UpdateLayout(); }
        flight.Start(opens, opens ? bar.Cover : player.Cover, bar.CoverBox(flight), player.CoverBox(flight.Bounds.Size));
        ShowsPlayer = opens;
    }

    /// <summary>The colours of a tip or panel that grows out of this control.</summary>
    public Lifted LiftedFor(Visual v)
    {
        for (var p = v; p != null; p = Avalonia.VisualTree.VisualExtensions.GetVisualParent(p)) if (p is PlayerPage page) return page.Lifted;
        return Lifted.Standard;
    }

    /// <summary>The queue, the song or the way of playing changed.</summary>
    public void Update()
    {
        bar.Update();
        queue.Update();
        if (showsPlayer) player.Update();
        if (App.Model.Player.Current is { } now) flight.Change(Cover.Of(now)); else flight.Land();
        Panels.Refresh();
        App.Nav.PlayerChanged();
    }

    public void StatusChanged() { side.Refresh(); bar.Update(); if (showsPlayer) player.Update(); Panels.Refresh(); }
    public void Tick() { if (!IsVisible || WindowState == WindowState.Minimized) return; if (showsPlayer) player.Tick(); else bar.Tick(); }

    public void Reveal() { Show(); if (WindowState == WindowState.Minimized) WindowState = App.Model.Settings.IsMaximized ? WindowState.Maximized : WindowState.Normal; Activate(); }

    private void OnKey(object? sender, KeyEventArgs e)
    {
        if (e.Handled) return;
        var p = App.Model.Player;
        var writes = e.Source is TextBox || (e.Source as Visual)?.TemplatedParentText() == true;
        void Go(Place place) { ShowsPlayer = false; App.Nav.Go(new Destination.Section(place)); }
        Action? act = (e.KeyModifiers, e.Key) switch
        {
            (KeyModifiers.None, Avalonia.Input.Key.Space) when !writes => p.TogglePause,
            (KeyModifiers.None, Avalonia.Input.Key.Escape) when showsPlayer => () => ShowsPlayer = false,
            (KeyModifiers.Control, Avalonia.Input.Key.Right) when !writes => p.Next,
            (KeyModifiers.Control, Avalonia.Input.Key.Left) when !writes => p.Previous,
            (KeyModifiers.Control | KeyModifiers.Alt, Avalonia.Input.Key.Right) => () => p.Seek(p.Elapsed + 10),
            (KeyModifiers.Control | KeyModifiers.Alt, Avalonia.Input.Key.Left) => () => p.Seek(p.Elapsed - 10),
            (KeyModifiers.Control, Avalonia.Input.Key.OemPeriod) => p.Stop,
            (KeyModifiers.Control, Avalonia.Input.Key.R) => Transport.Cycle,
            (KeyModifiers.Control, Avalonia.Input.Key.L) => () => ShowsPlayer = !ShowsPlayer,
            (KeyModifiers.Control, Avalonia.Input.Key.J) => GoToCurrent,
            (KeyModifiers.Control, Avalonia.Input.Key.B) => () => ShowsSidebar = !ShowsSidebar,
            (KeyModifiers.Control | KeyModifiers.Alt, Avalonia.Input.Key.U) => () => ShowsQueue = !ShowsQueue,
            (KeyModifiers.Control, Avalonia.Input.Key.F) => () => { ShowsPlayer = false; ShowsSidebar = true; side.FocusSearch(); },
            (KeyModifiers.Alt, Avalonia.Input.Key.Left) or (KeyModifiers.Control, Avalonia.Input.Key.OemOpenBrackets) => () => { if (ShowsPlayer) ShowsPlayer = false; else App.Nav.Back(); },
            (KeyModifiers.Control, Avalonia.Input.Key.OemComma) => () => Go(Place.Settings),
            (KeyModifiers.Control, Avalonia.Input.Key.D1) => () => Go(Place.Home),
            (KeyModifiers.Control, Avalonia.Input.Key.D2) => () => Go(Place.Recent),
            (KeyModifiers.Control, Avalonia.Input.Key.D3) => () => Go(Place.Artists),
            (KeyModifiers.Control, Avalonia.Input.Key.D4) => () => Go(Place.Albums),
            (KeyModifiers.Control, Avalonia.Input.Key.D5) => () => Go(Place.Songs),
            _ => null,
        };
        if (act == null || Sheets.IsOpen) return;
        act();
        e.Handled = true;
    }

    protected override void OnPointerPressed(PointerPressedEventArgs e)
    {
        base.OnPointerPressed(e);
        // The thumb button of a mouse goes back, as in a browser.
        if (e.GetCurrentPoint(this).Properties.IsXButton1Pressed) { if (ShowsPlayer) ShowsPlayer = false; else App.Nav.Back(); e.Handled = true; }
    }

    /// <summary>The page the song was started from, with the song in view; otherwise its album.</summary>
    public static void GoToCurrent()
    {
        var m = App.Model;
        if (m.Player.Current is not { } i) return;
        if (i.Stream is { } e && m.PlaylistsById.ContainsKey(i.PlaylistId))
        {
            App.Nav.Open(new Destination.Playlist(i.PlaylistId));
            (App.Nav.Top as EntryPage)?.Reveal(e.TrackId);
        }
        else if (m.LocalAlbum(i) is { } a) App.Nav.Open(new Destination.Album(a.Id));
        else if (m.MusicAlbum(i) is { } b) App.Nav.Open(new Destination.MusicAlbum(b.Id));
    }
}

file static class Find
{
    public static bool TemplatedParentText(this Visual v)
    {
        for (var p = v; p != null; p = Avalonia.VisualTree.VisualExtensions.GetVisualParent(p)) if (p is TextBox) return true;
        return false;
    }
}
