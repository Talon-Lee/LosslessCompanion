using System.Security;
using Avalonia.Threading;
using Windows.Data.Xml.Dom;
using Windows.Media;
using Windows.Storage.Streams;
using Windows.UI.Notifications;

namespace LosslessCompanion.UI;

/// <summary>Shows a local song in the media panel of Windows, takes the media keys, and tells about a new song while another app is in front.
/// Apple Music does the first two for its own songs.</summary>
public sealed class MediaControls : IDisposable
{
    private SystemMediaTransportControls? controls;
    private QueueItem? shown, told;
    private PlaybackStatus status;
    private double toldElapsed;
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(4) };

    public void Attach(nint window)
    {
        if (controls != null || window == 0) return;
        try
        {
            controls = SystemMediaTransportControlsInterop.GetForWindow(window);
            controls.IsEnabled = false;
            controls.IsPlayEnabled = controls.IsPauseEnabled = controls.IsNextEnabled = controls.IsPreviousEnabled = controls.IsStopEnabled = true;
            controls.ButtonPressed += (_, e) => { var b = e.Button; Dispatcher.UIThread.Post(() => Press(b)); };
            controls.PlaybackPositionChangeRequested += (_, e) => { var at = e.RequestedPlaybackPosition.TotalSeconds; Dispatcher.UIThread.Post(() => App.Model.Player.Seek(at)); };
            timer.Tick += (_, _) => Timeline();
            timer.Start();
            Update();
        }
        catch (Exception e) { Log.Error("Media controls", e); }
    }

    private static void Press(SystemMediaTransportControlsButton b)
    {
        var p = App.Model.Player;
        switch (b)
        {
            case SystemMediaTransportControlsButton.Play when p.Status == PlaybackStatus.Paused:
            case SystemMediaTransportControlsButton.Pause when p.Status == PlaybackStatus.Playing: p.TogglePause(); break;
            case SystemMediaTransportControlsButton.Next: p.Next(); break;
            case SystemMediaTransportControlsButton.Previous: p.Previous(); break;
            case SystemMediaTransportControlsButton.Stop: p.Stop(); break;
        }
    }

    public void Update()
    {
        var p = App.Model.Player;
        var item = p.Current;
        if (controls is { } c)
            try
            {
                var isOurs = item?.Route == PlaybackRoute.Local;
                if (c.IsEnabled != isOurs) c.IsEnabled = isOurs;
                if (isOurs)
                {
                    if (p.Status != status || !ReferenceEquals(item, shown))
                        c.PlaybackStatus = p.Status switch { PlaybackStatus.Playing => MediaPlaybackStatus.Playing, PlaybackStatus.Paused => MediaPlaybackStatus.Paused, _ => MediaPlaybackStatus.Changing };
                    if (!ReferenceEquals(item, shown)) _ = Show(c, item!);
                    Timeline();
                }
                (shown, status) = (isOurs ? item : null, p.Status);
            }
            catch (Exception e) { Log.Error("Media controls", e); }

        if (item == null) told = null;
        else if (p.Status == PlaybackStatus.Playing && !Same(item, told))
        {
            var isFirst = told == null;
            told = item;
            if (!isFirst && !item.IsFollowed && App.Window is not { IsActive: true, WindowState: not Avalonia.Controls.WindowState.Minimized } && !App.Model.Settings.NoNotifications) _ = Tell(item);
        }
    }

    private static bool Same(QueueItem a, QueueItem? b) => b != null && (ReferenceEquals(a, b) || a.Title == b.Title && a.Artist == b.Artist && a.Album == b.Album);

    private void Timeline()
    {
        if (controls is not { IsEnabled: true } c) return;
        var p = App.Model.Player;
        if (p.Duration <= 0 || Math.Abs(p.Elapsed - toldElapsed) < 0.01) return;
        toldElapsed = p.Elapsed;
        c.UpdateTimelineProperties(new() { StartTime = default, MinSeekTime = default, Position = TimeSpan.FromSeconds(p.Elapsed), MaxSeekTime = TimeSpan.FromSeconds(p.Duration), EndTime = TimeSpan.FromSeconds(p.Duration) });
    }

    private async Task Show(SystemMediaTransportControls c, QueueItem item)
    {
        try
        {
            var d = c.DisplayUpdater;
            d.ClearAll();
            d.Type = MediaPlaybackType.Music;
            d.MusicProperties.Title = item.Title;
            d.MusicProperties.Artist = item.Artist;
            d.MusicProperties.AlbumTitle = item.Album;
            d.Update();
            if (await CoverFile(item) is not { } file || !ReferenceEquals(App.Model.Player.Current, item)) return;
            d.Thumbnail = RandomAccessStreamReference.CreateFromFile(await global::Windows.Storage.StorageFile.GetFileFromPathAsync(file));
            d.Update();
        }
        catch (Exception e) { Log.Error("Media display", e); }
    }

    private int coverNumber;

    /// <summary>Windows reads the picture from a file. Two names in turn, because the last one may still be open.</summary>
    private async Task<string?> CoverFile(QueueItem item)
    {
        if (await ArtworkStore.Load(Cover.Of(item), 400) is not { } image) return null;
        Directory.CreateDirectory(AppPaths.Artwork);
        var file = Path.Combine(AppPaths.Artwork, $"now-{coverNumber++ % 4}.png");
        await Task.Run(() => image.Save(file, Avalonia.Media.Imaging.PngBitmapEncoderOptions.Default));
        return file;
    }

    private NotificationSetting? lastSetting;

    /// <summary>Windows has to know the app before the first notification comes.</summary>
    private readonly Task registered = Task.Run(() =>
    {
        try
        {
            var icon = AppPaths.File("icon.png");
            using (var from = App.AssetStream("icon.png")) using (var to = File.Create(icon)) from.CopyTo(to);
            Platform.Register(icon);
        }
        catch (Exception e) { Log.Error("Registration", e); }
    });

    private async Task Tell(QueueItem item)
    {
        try
        {
            await registered;
            var cover = await CoverFile(item);
            if (!ReferenceEquals(told, item)) return;
            static string X(string s) => SecurityElement.Escape(s) ?? "";
            var xml = new XmlDocument();
            // Without a sound: it would come over the music, or not at all while the DAC is taken. In the list of notifications it stays for as long as the song.
            xml.LoadXml($"<toast><visual><binding template=\"ToastGeneric\"><text>{X(item.Title)}</text><text>{X(item.Artist)}</text>" +
                (item.Album.Length > 0 ? $"<text>{X(item.Album)}</text>" : "") + (cover == null ? "" : $"<image placement=\"appLogoOverride\" src=\"{X(cover)}\"/>") + "</binding></visual><audio silent=\"true\"/></toast>");
            var toast = new ToastNotification(xml) { Tag = "song", Group = "song", ExpirationTime = DateTimeOffset.Now.AddSeconds(Math.Clamp(item.Duration, 20, 600)) };
            toast.Activated += (_, _) => Dispatcher.UIThread.Post(() => App.Window.Reveal());
            toast.Failed += (_, e) => Log.Write($"Notification refused: 0x{e.ErrorCode.HResult:X8}");
            var notifier = ToastNotificationManager.CreateToastNotifier(Platform.AppId);
            // Nothing but "Enabled" means that the user, a policy or a wrong entry keeps it from being shown.
            if (notifier.Setting is var setting && setting != lastSetting) { lastSetting = setting; Log.Write("Notifications: " + setting); }
            notifier.Show(toast);
        }
        catch (Exception e) { Log.Error("Notification", e); }
    }

    public void Dispose()
    {
        timer.Stop();
        if (controls != null) try { controls.IsEnabled = false; } catch (Exception) { }
        if (lastSetting != null) try { ToastNotificationManager.History.Clear(Platform.AppId); } catch (Exception) { }
    }
}
