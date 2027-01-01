using System.Diagnostics;
using Windows.Management.Deployment;
using Windows.Media.Control;

namespace LosslessCompanion.UI;

/// <summary>Follows and controls Apple Music for Windows: the media session of the system says what plays, its window starts a certain song.</summary>
public sealed class AppleMusicTransport : IStreamTransport, IDisposable
{
    // A released AMExclusive without our change needs three and a half seconds after a pause.
    private const double ReleaseTime = 6, PlayTime = 25, PrepareTime = 15;

    private readonly ExclusiveBridge bridge;
    private readonly CatalogSearch catalog = new();
    private readonly StreamClock clock = new();
    private readonly SemaphoreSlim starting = new(1, 1);
    private readonly Lock gate = new();
    private GlobalSystemMediaTransportControlsSessionManager? manager;
    private GlobalSystemMediaTransportControlsSession? session;
    private string title = "", artist = "", album = "";
    private double duration;
    private GlobalSystemMediaTransportControlsSessionPlaybackStatus status;
    /// <summary>The song that was started from here and how Apple Music calls it, which is not always as in the library.</summary>
    private (string TrackId, string Title, string Artist, double At)? started;
    /// <summary>Counts the songs that were shown.</summary>
    private int shown;
    private const double SettleTime = 6, VagueTime = 1.5;
    private double vagueSince;
    private bool? fromPlaylist;
    /// <summary>The song whose page is open, and whether that is its playlist.</summary>
    private (string TrackId, bool FromPlaylist)? ready;
    /// <summary>What a prepared song needed lately until it played.</summary>
    private double startTime = 0.8;
    /// <summary>How much later than Apple Music says so its sound lately came. A lossless song takes a second or more to load, any other next to nothing.</summary>
    private double loadTime = 1;
    /// <summary>The song that is being told to play in the window, until it plays. That cannot be stopped halfway, a menu would stay open.</summary>
    private Task<AppleMusicWindow.Started?>? pressing;
    /// <summary>Apple Music was told to play in another way, and does not yet.</summary>
    private bool isTold;
    /// <summary>Counts what Apple Music was told to play or to go on with.</summary>
    private int orders;
    /// <summary>When a song was last told to play in the window, and when Apple Music last began to play.</summary>
    private long pressedAt, playingAt;
    /// <summary>The count of shown songs when it was told.</summary>
    private int pressedFrom;
    /// <summary>How often the place in the song went on since the start of the app although it was said to rest.</summary>
    private int moves;
    private double reported;
    /// <summary>A pause that was not obeyed is being repeated, which needs a play before it.</summary>
    private bool isRepeating;
    private Task repeating = Task.CompletedTask;
    public event Action? Changed;

    public AppleMusicTransport(ExclusiveBridge bridge)
    {
        this.bridge = bridge;
        _ = Begin();
    }

    private static double Now => Stopwatch.GetTimestamp() / (double)Stopwatch.Frequency;

    // MARK: Following

    private async Task Begin()
    {
        try
        {
            manager = await GlobalSystemMediaTransportControlsSessionManager.RequestAsync();
            manager.SessionsChanged += (_, _) => Attach();
            Attach();
        }
        catch (Exception e) { Log.Error("Media sessions", e); }
    }

    private void Attach()
    {
        try
        {
            var found = manager?.GetSessions().FirstOrDefault(s => s.SourceAppUserModelId.Contains("AppleMusic", StringComparison.OrdinalIgnoreCase));
            lock (gate)
            {
                if (session != null)
                {
                    session.MediaPropertiesChanged -= OnMedia;
                    session.PlaybackInfoChanged -= OnPlayback;
                    session.TimelinePropertiesChanged -= OnTimeline;
                }
                session = found;
                if (found != null)
                {
                    found.MediaPropertiesChanged += OnMedia;
                    found.PlaybackInfoChanged += OnPlayback;
                    found.TimelinePropertiesChanged += OnTimeline;
                }
            }
            if (found != null) { ReadPlayback(found); ReadTimeline(found); _ = ReadMedia(found); }
            Changed?.Invoke();
        }
        catch (Exception e) { Log.Error("Media session", e); }
    }

    private void OnMedia(GlobalSystemMediaTransportControlsSession s, object e) => _ = ReadMedia(s);
    private void OnPlayback(GlobalSystemMediaTransportControlsSession s, object e) { ReadPlayback(s); Changed?.Invoke(); }
    private void OnTimeline(GlobalSystemMediaTransportControlsSession s, object e) { ReadTimeline(s); Changed?.Invoke(); }

    private async Task ReadMedia(GlobalSystemMediaTransportControlsSession s)
    {
        try
        {
            var m = await s.TryGetMediaPropertiesAsync();
            // Apple Music writes "Artist — Album" into the artist and leaves the album empty.
            var text = StreamNowPlaying.WithoutComposer(m.Artist ?? "");
            var cut = text.IndexOf(" — ", StringComparison.Ordinal);
            var (t, a, b) = (m.Title ?? "", cut < 0 ? text : text[..cut], m.AlbumTitle is { Length: > 0 } own ? own : cut < 0 ? "" : text[(cut + 3)..]);
            lock (gate)
            {
                // While it loads, also after a jump, Apple Music shows a title of its own without an artist. That is not another song.
                if (t.Length == 0 || title.Length == 0 || text.Length > 0 || b.Length > 0) vagueSince = 0;
                else
                {
                    if (vagueSince == 0) vagueSince = Now;
                    if (Now - vagueSince < VagueTime) { _ = Task.Delay(TimeSpan.FromSeconds(VagueTime)).ContinueWith(_ => ReadMedia(s), TaskScheduler.Default); return; }
                }
                if ((t, a, b) == (title, artist, album)) return;
                // A song that has just begun gets its texts in several steps, and that is not another song.
                var isSame = started is { } s0 && s0.Title == title && s0.Artist == artist && Now - s0.At < SettleTime && t.Length > 0 && (t == title || TitleFingerprint.Of(t).Core == TitleFingerprint.Of(title).Core);
                (title, artist, album) = (t, a, b);
                if (isSame) started = started!.Value with { Title = t, Artist = a };
                else { shown++; clock.Restart(Now, IsPlaying); }
            }
            Changed?.Invoke();
        }
        catch (Exception e) { Log.Error("Media properties", e); }
    }

    private void ReadPlayback(GlobalSystemMediaTransportControlsSession s)
    {
        try
        {
            var i = s.GetPlaybackInfo();
            lock (gate)
            {
                var played = IsPlaying;
                status = i.PlaybackStatus;
                if (IsPlaying && !played) playingAt = Environment.TickCount64;
                clock.SetRunning(IsPlaying, Now);
            }
        }
        catch (Exception e) { Log.Error("Playback info", e); }
    }

    private void ReadTimeline(GlobalSystemMediaTransportControlsSession s)
    {
        try
        {
            var t = s.GetTimelineProperties();
            var age = (DateTimeOffset.Now - t.LastUpdatedTime).TotalSeconds;
            lock (gate)
            {
                duration = (t.EndTime - t.StartTime).TotalSeconds;
                if (!IsPlaying && t.Position.TotalSeconds > reported + 0.2) moves++;
                reported = t.Position.TotalSeconds;
                // Old reports of a paused song have no use for their time, only for the place.
                clock.Report(t.Position.TotalSeconds, Now - (IsPlaying && age is > 0 and < 5 ? age : 0));
            }
        }
        catch (Exception e) { Log.Error("Timeline", e); }
    }

    private bool IsPlaying => status == GlobalSystemMediaTransportControlsSessionPlaybackStatus.Playing;

    public StreamNowPlaying? Current
    {
        get
        {
            lock (gate)
            {
                if (session == null || title.Length == 0 || status == GlobalSystemMediaTransportControlsSessionPlaybackStatus.Closed) return null;
                var at = clock.At(Now);
                return new(title, artist, album, duration, duration > 0 ? Math.Min(at, duration) : at, IsPlaying && !isRepeating, status == GlobalSystemMediaTransportControlsSessionPlaybackStatus.Stopped)
                    { TrackId = started is { } s && s.Title == title && s.Artist == artist ? s.TrackId : null };
            }
        }
    }

    private static async Task<bool> Until(Func<bool> done, double seconds, CancellationToken cancel = default)
    {
        for (var w = Stopwatch.StartNew(); !done(); await Task.Delay(20, cancel)) if (w.Elapsed.TotalSeconds > seconds) return false;
        return true;
    }

    // MARK: Starting a song

    public static bool IsInstalled { get; } = Installed();
    private static bool Installed()
    {
        try { return new PackageManager().FindPackagesForUser("", AppleMusicWindow.Family).Any(); }
        catch (Exception e) { Log.Error("Packages", e); return true; }
    }

    /// <summary>Album and playlist go on by themselves, as long as nobody has chosen shuffle in Apple Music; the player checks what really follows.</summary>
    public bool Continues(QueueItem from, QueueItem to) => (fromPlaylist, from.Stream, to.Stream) switch
    {
        (true, { } a, { } b) => from.PlaylistId.Length > 0 && from.PlaylistId == to.PlaylistId && a.Position > 0 && b.Position == a.Position + 1,
        (false, { CatalogAlbumId: not 0 } a, { } b) => a.CatalogAlbumId == b.CatalogAlbumId && a.DiscNumber == b.DiscNumber && a.TrackNumber > 0 && b.TrackNumber == a.TrackNumber + 1,
        _ => false,
    };

    private bool Shows(MusicEntry e) => Current is { } c && (c with { Duration = 0 }).Matches(e);

    public async Task PlayAsync(QueueItem item, QueueItem? from, SongChange change, CancellationToken cancel)
    {
        orders++;
        // First of all, because another song may still be looked for.
        var (isPressed, isStale) = (false, false);
        if (change != SongChange.Cut) isStale = await Silence(item.Stream!, change == SongChange.Over, () => isPressed, cancel);
        // Asked for the DAC a moment ago, AMExclusive would let this song wait as well, unless there was a pause before it.
        else if (PlaysOut && Now - announcedAt < RequestTime && IsPlaying && session is { } s) await Do("Pause", async () => await s.TryPauseAsync());
        await starting.WaitAsync(cancel);
        if (bridge is { WaitsForDevice: true, Status.HoldsDevice: false }) _ = Learn(Environment.TickCount64, cancel);
        try
        {
            if (!IsInstalled) throw new StreamException(L.T("這台電腦沒有 Apple Music"), true);
            if (pressing is { IsCompleted: false } old) await Task.WhenAny(old, Task.Delay(4000, cancel));
            var isLoading = IsLoading || (playingAt < pressedAt && Environment.TickCount64 - pressedAt < SettleTime * 1000);
            (pressing, isTold, pressedAt) = (null, false, 0);
            await StartAsync(item, from, change, isStale, isLoading, cancel);
            (pressing, isTold) = (null, false);
        }
        catch (Exception x) when (x is not (StreamException or OperationCanceledException)) { Log.Error("Apple Music", x); throw new StreamException(L.T("無法在 Apple Music 播放這首歌")); }
        finally { isPressed = true; starting.Release(); }
    }

    /// <summary>
    /// Apple Music goes on to a song of its own about a second before the end of this one is heard, and the song of the queue takes as long to start. Asked for
    /// the DAC, AMExclusive plays this one to its end and keeps the other one silent. Paused after that, it gives the DAC to the next song that plays at once,
    /// which otherwise waits for a second and a half too. Before Apple Music has gone on, a pause would cut off the end, so that is waited for.
    /// </summary>
    /// <returns>Whether Apple Music has gone on, but still shows the song before.</returns>
    private async Task<bool> Silence(MusicEntry wanted, bool isOver, Func<bool> isPressed, CancellationToken cancel)
    {
        if (!PlaysOut || session is not { } s || !IsPlaying) return false;
        var (before, place) = (shown, reported);
        // The place can go back to the start before the title changes.
        bool IsGone() => isOver || shown != before || reported < place - 5;
        await KeepOff(() => IsGone() || !IsPlaying || cancel.IsCancellationRequested, GoOnTime);
        cancel.ThrowIfCancellationRequested();
        if (!IsPlaying) return false;
        await bridge.AskForDevice();
        var waited = Stopwatch.StartNew();
        if (IsGone())
        {
            await Do("Pause", async () => await s.TryPauseAsync());
            await Until(() => !IsPlaying, 0.5, cancel);
            Log.Write($"Apple Music: its own next song is kept silent, {(IsPlaying ? "still playing" : "paused")} after {waited.ElapsedMilliseconds} ms");
        }
        else Log.Write("Apple Music: has not gone on at the end");
        _ = Stay();
        return IsGone() && shown == before;

        // For as long as the wanted song is looked for: a pause in the first moments of a song is not always obeyed.
        async Task Stay()
        {
            for (var total = Stopwatch.StartNew(); total.Elapsed.TotalSeconds < SettleTime && !cancel.IsCancellationRequested;)
            {
                if (await Until(() => isPressed() || Shows(wanted) || cancel.IsCancellationRequested, RequestTime - 0.3)) return;
                await bridge.AskForDevice();
            }
        }
    }
    /// <summary>How long AMExclusive keeps the DAC free after it was asked, and how long the next song of Apple Music is waited for.</summary>
    private const double RequestTime = 1.5, GoOnTime = 1;
    private double announcedAt = double.MinValue;

    private async Task StartAsync(QueueItem item, QueueItem? from, SongChange change, bool isStale, bool isLoading, CancellationToken cancel)
    {
        var e = item.Stream!;
        var watch = Stopwatch.StartNew();
        var place = ready;
        ready = null;
        var before = shown;
        var s = session;
        if (s != null && !isStale && (place?.TrackId != e.TrackId || change != SongChange.Cut) && Shows(e) && Current is { IsStopped: false } same)
        {
            if (same.Position > 0.5) await SeekAsync(0);
            await SliderLetsGo(cancel);
            isTold = true;
            await s.TryPlayAsync();
            if (!await Until(() => IsPlaying, 2, cancel)) throw new StreamException(L.T("Apple Music 沒有開始播放"));
            Log.Write($"Apple Music: same song again after {watch.ElapsedMilliseconds} ms");
            return;
        }
        if (s != null && from != null && change == SongChange.Cut && Continues(from, item) && Shows(from.Stream!))
        {
            isTold = true;
            await s.TrySkipNextAsync();
            if (await Until(() => Shows(e), 1.5, cancel))
            {
                if (!IsPlaying) await s.TryPlayAsync();
                if (await Until(() => IsPlaying, 1.5, cancel)) { Log.Write($"Apple Music: next song after {watch.ElapsedMilliseconds} ms"); return; }
            }
            isTold = false;
        }
        (pressedAt, pressedFrom) = (Environment.TickCount64, before);
        if (place is { } p && p.TrackId == e.TrackId && await Ask(w => AppleMusicWindow.Press(w, p.FromPlaylist), item, looked.GetValueOrDefault(e.TrackId), PlayTime, cancel) is { } pressed)
        {
            await Follow(e, pressed, before, cancel);
            startTime = Math.Clamp(startTime * 0.5 + watch.Elapsed.TotalSeconds * 0.5, 0.2, 2);
            Log.Write($"Apple Music: prepared song started after {watch.ElapsedMilliseconds} ms");
            return;
        }
        // The song before would otherwise go on, or the one that Apple Music has after it, while this one is looked for.
        // While that one is still loading it cannot be paused, but it can be kept from the DAC.
        var isPressed = false;
        if (isLoading) _ = KeepOff(() => isPressed, SettleTime);
        else if (s != null && IsPlaying) await s.TryPauseAsync();
        AppleMusicWindow.Started? result;
        try { result = await Ask(AppleMusicWindow.Play, item, await Find(e, cancel), PlayTime, cancel); }
        finally { isPressed = true; }
        if (result == null) throw new StreamException(L.T("在 Apple Music 找不到這首歌"));
        await Follow(e, result, before, cancel);
        Log.Write($"Apple Music: song started after {watch.ElapsedMilliseconds} ms, from {(fromPlaylist == true ? "playlist" : "album")}");
    }

    public bool PlaysOut => bridge.WaitsForDevice;
    public double StartLead => bridge.WaitsForDevice ? Math.Clamp(startTime + loadTime + 0.3, 0.6, 4) : 0;

    private async Task Learn(long start, CancellationToken cancel)
    {
        try
        {
            if (!await Until(() => bridge.ReadyAt >= start && playingAt >= start, PlayTime, cancel)) return;
            var late = Math.Max(0, (bridge.ReadyAt - playingAt) / 1000.0);
            loadTime = Math.Min(2, (loadTime + late) / 2);
            Log.Write($"Apple Music: sound {late:0.00} s after the start, lead {StartLead:0.00} s");
        }
        catch (OperationCanceledException) { }
    }

    public async Task PrepareAsync(QueueItem item, CancellationToken cancel)
    {
        try
        {
            await starting.WaitAsync(cancel);
            try
            {
                ready = null;
                var e = item.Stream!;
                if (!IsInstalled) return;
                var watch = Stopwatch.StartNew();
                if (await Ask(AppleMusicWindow.Prepare, item, await Find(e, cancel), PrepareTime, cancel) is not { } from) { Log.Write("Apple Music: next song not found yet"); return; }
                ready = (e.TrackId, from);
                Log.Write($"Apple Music: next song ready after {watch.ElapsedMilliseconds} ms");
            }
            finally { starting.Release(); }
        }
        catch (Exception e) when (e is OperationCanceledException or StreamException) { }
        catch (Exception e) { Log.Error("Apple Music, next song", e); }
    }

    /// <summary>The page of a song, and how the catalogue calls it where that had to be looked up.</summary>
    private readonly record struct Page(long Song, long Album, MusicEntry? Listed = null);
    private readonly Dictionary<string, Page> looked = [];

    /// <summary>The ids in the catalogue, which the library does not have for every song. Those are often a listener's own files, with other titles and lengths.</summary>
    private async Task<Page> Find(MusicEntry e, CancellationToken cancel)
    {
        if (e.CatalogId != 0 && e.CatalogAlbumId != 0) return new(e.CatalogId, e.CatalogAlbumId);
        if (looked.TryGetValue(e.TrackId, out var known)) return known;
        try
        {
            if (await catalog.FindAsync(e, cancel) is { AlbumId: not 0 } c)
                return looked[e.TrackId] = new(c.Id, c.AlbumId, new() { TrackId = e.TrackId, Title = c.Title, Artist = c.Subtitle, Album = c.Detail, Duration = c.Duration, TrackNumber = c.Number });
        }
        catch (HttpRequestException x) { Log.Error("Catalogue", x); }
        return new(e.CatalogId, e.CatalogAlbumId);
    }

    /// <summary>Every question to another program can hang, so this has a thread of its own and an end.</summary>
    private async Task<T?> Ask<T>(Func<AppleMusicWindow.Request, T?> question, QueueItem item, Page page, double seconds, CancellationToken cancel)
    {
        var limit = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        limit.CancelAfter(TimeSpan.FromSeconds(seconds));
        var request = new AppleMusicWindow.Request(item.Stream!, item.PlaylistId, page.Album, page.Song, page.Listed, limit.Token, bridge.IsReady);
        var work = Task.Factory.StartNew(() => question(request), CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);
        _ = work.ContinueWith(w => { _ = w.Exception; limit.Dispose(); }, TaskScheduler.Default);
        if (work is Task<AppleMusicWindow.Started?> press) pressing = press;
        if (await Task.WhenAny(work, Task.Delay(TimeSpan.FromSeconds(seconds + 3), cancel)) != work) { cancel.ThrowIfCancellationRequested(); throw new StreamException(L.T("Apple Music 沒有回應")); }
        try { return await work; }
        catch (OperationCanceledException) when (!cancel.IsCancellationRequested) { throw new StreamException(L.T("Apple Music 沒有回應")); }
    }

    /// <summary>
    /// Waits for the song that was told to play. For a moment another one can still be shown. Apple Music does not always call a song there as it does
    /// on the page, so a new song that stays, or has the right length, is the right one too: nothing else was pressed.
    /// </summary>
    private async Task Follow(MusicEntry e, AppleMusicWindow.Started result, int before, CancellationToken cancel)
    {
        fromPlaylist = result.FromPlaylist;
        double since = 0;
        bool Began()
        {
            lock (gate)
            {
                if (!IsPlaying) return false;
                if (title == result.Title || Shows(e)) return true;
                if (shown == before) return false;
                if (since == 0) since = Now;
                return (Math.Abs(duration - e.Duration) < 2 && Now - since > 0.3) || Now - since > 1.5;
            }
        }
        if (!await Until(Began, SettleTime, cancel))
        {
            Log.Write($"Apple Music: did not start, {status}, {shown - before} new, {Current?.Difference(e) ?? "nothing shown"}");
            throw new StreamException(L.T("Apple Music 沒有開始播放"));
        }
        lock (gate)
        {
            started = (e.TrackId, title, artist, Now);
            if (playingAt < pressedAt) playingAt = Environment.TickCount64;
            // The same song once more: until Apple Music says so, its place is the old one.
            if (shown == before) clock.Seek(0, Now);
        }
        if (title != e.Title) Log.Write($"Apple Music: shown in another way, {(Current! with { TrackId = null }).Difference(e)}, row {(title == result.Title ? "same" : "other")}");
    }

    // MARK: Controls

    /// <summary>
    /// In the first moment of a song, before its sound is loaded, Apple Music takes a pause for the media session only: that says "paused" from then on,
    /// while the window plays the song. So this waits for the sound, which may not have the DAC meanwhile, and looks afterwards whether the pause was obeyed.
    /// </summary>
    public async Task PauseAsync()
    {
        wishes++;
        // Told to go on a moment ago, it may not do so yet, and would take no notice of a pause.
        var order = orders;
        if (!IsPlaying && resumedAt + ResumeTime - Now is > 0 and var wait) await Until(() => IsPlaying || orders != order, wait);
        if (session is not { } s || !IsPlaying || orders != order) return;
        var isNew = pressedAt != 0 && playingAt >= pressedAt && Environment.TickCount64 - playingAt < NewTime;
        if (IsLoading)
        {
            await KeepOff(() => !IsLoading || orders != order || !IsPlaying, LoadLimit / 1000.0);
            if (orders != order) return;
            await bridge.AskForDevice();
        }
        await Do("Pause", async () => await s.TryPauseAsync());
        await Until(() => !IsPlaying, 2);
        if (isNew) repeating = MakeSure(s, order);
    }
    /// <summary>Counts pauses and resumes, so that the latest one counts.</summary>
    private int wishes;
    private double resumedAt = double.MinValue;
    private const double ResumeTime = 1;
    private const long NewTime = 3000, LoadLimit = 1600;
    private bool IsLoading => bridge.WaitsForDevice && pressedAt != 0 && playingAt >= pressedAt && bridge.ReadyAt < pressedAt && Environment.TickCount64 - playingAt < LoadLimit;

    /// <summary>Asks for the DAC again and again, so that a song which is just coming does not get it.</summary>
    private async Task KeepOff(Func<bool> done, double seconds)
    {
        for (var w = Stopwatch.StartNew(); !done() && w.Elapsed.TotalSeconds < seconds;)
        {
            await bridge.AskForDevice();
            await Until(done, 0.25);
        }
    }

    private async Task MakeSure(GlobalSystemMediaTransportControlsSession s, int order)
    {
        for (var tries = 0; tries < 3; tries++)
        {
            var (since, before) = (Environment.TickCount64, moves);
            if (!await Until(() => orders != order || IsPlaying || moves - before >= (bridge.ReadyAt > since ? 1 : 2), 3) || orders != order || IsPlaying) return;
            Log.Write("Apple Music: paused, but it plays on, so once more");
            isRepeating = true;
            await Do("Pause again", async () =>
            {
                await s.TryPlayAsync();
                await Until(() => IsPlaying, 1);
                await Task.Delay(100);
                if (orders == order) await s.TryPauseAsync();
            });
            await Until(() => !IsPlaying || orders != order, 2);
            isRepeating = false;
        }
    }

    public async Task WithdrawAsync()
    {
        var (order, told, before, isSure) = (orders, isTold, moves, true);
        // The song before can still play while the other one is being pressed. Left alone, it would be taken for that one below.
        if (pressing != null && IsPlaying && shown == pressedFrom && session is { } s)
        {
            await Do("Pause", async () => await s.TryPauseAsync());
            await Until(() => !IsPlaying || orders != order, 0.5);
            isSure = false;
        }
        if (pressing is { } press) told |= await Task.WhenAny(press, Task.Delay(4000)) != press || (press.IsCompletedSuccessfully && press.Result != null);
        if (told) await KeepOff(() => IsPlaying || orders != order || moves - before > 1, SettleTime);
        if (orders != order) return;
        // Or it was the other one already, which takes a pause in its first moment only for show.
        if (!IsPlaying && !isSure && session is { } now) await MakeSure(now, order);
        if (IsPlaying) Log.Write("Apple Music: a start that is not wanted any more is taken back");
        await PauseAsync();
        await repeating;
    }

    public bool HoldsDevice => Current is { IsPlaying: true } || bridge.Status is { HoldsDevice: true };

    public async Task ReleaseAsync(bool atEnd)
    {
        if (atEnd) await bridge.AskForDevice();
        var wasPlaying = IsPlaying;
        await PauseAsync();
        // Asked before it knows of the pause, AMExclusive takes this for the end of the song and plays what it has left.
        if (!atEnd && wasPlaying) await Task.Delay(50);
        await bridge.Release(ReleaseTime);
    }

    public Task AnnounceAsync()
    {
        announcedAt = Now;
        return bridge.AskForDevice();
    }

    /// <summary>For half a second after a jump Apple Music holds its slider. Then it is as it was before the jump, playing or paused, whatever it was told in between.</summary>
    private const double SliderTime = 0.7;
    private double jumpedAt = double.MinValue;
    private async Task SliderLetsGo(CancellationToken cancel = default)
    {
        if (!IsPlaying && jumpedAt + SliderTime - Now is > 0 and var wait) await Task.Delay(TimeSpan.FromSeconds(wait), cancel);
    }

    public Task SeekAsync(double seconds)
    {
        lock (gate) { clock.Seek(seconds, Now); reported = seconds; }
        jumpedAt = Now;
        return Task.Run(() =>
        {
            if (UiElement.FromWindow(AppleMusicWindow.Find())?.ById("LCDScrubber")?.SetRange(seconds) != true) Log.Write("Seek: no scrubber");
        });
    }

    public Task ResumeAsync() => Do("Resume", async () =>
    {
        var (order, wish) = (++orders, ++wishes);
        if (session is not { } s) return;
        await SliderLetsGo();
        // Another song may have been chosen meanwhile. Apple Music would load the old one first and be seconds late with the new one.
        if (orders != order || wishes != wish) return;
        resumedAt = Now;
        await s.TryPlayAsync();
    });
    public Task NextAsync() => Do("Next", async () => { orders++; if (session is { } s) await s.TrySkipNextAsync(); });
    public Task PreviousAsync() => Do("Previous", async () => { orders++; if (session is { } s) await s.TrySkipPreviousAsync(); });
    private static async Task Do(string what, Func<Task> act) { try { await act(); } catch (Exception e) { Log.Error(what, e); } }

    public void Dispose() { lock (gate) session = null; }
}
