namespace LosslessCompanion;

public enum PlaybackRoute
{
    /// <summary>Decoded here and sent to the DAC in exclusive mode, bit for bit.</summary>
    Local,
    /// <summary>Played by Apple Music, exclusively when AMExclusive is active.</summary>
    AppleMusic,
}

public enum RoutePreference { PreferLocal, LocalOnly, AppleMusicOnly }
public enum RepeatMode { Off, All, Album, One }
public enum PlaybackStatus { Idle, Preparing, Playing, Paused }

public static class RouteText
{
    public static string Title(this RoutePreference p) => p switch
    {
        RoutePreference.PreferLocal => L.T("本地優先"),
        RoutePreference.LocalOnly => L.T("只播本地"),
        _ => L.T("只用 Apple Music"),
    };
    public static string Detail(this RoutePreference p) => p switch
    {
        RoutePreference.PreferLocal => L.T("有本地檔案就走獨佔，其餘串流；切換來源時會短暫停頓"),
        RoutePreference.LocalOnly => L.T("只播有本地檔案的歌曲，全程獨佔，同規格可無縫接續"),
        _ => L.T("全部交給 Apple Music 播放"),
    };
}

/// <summary>One place in the queue. The same song twice makes two items.</summary>
public sealed class QueueItem
{
    private static long last;
    public long Id { get; } = Interlocked.Increment(ref last);
    public required string Title { get; init; }
    public required string Artist { get; init; }
    public required string Album { get; init; }
    /// <summary>What Apple Music or the file says; 0 when unknown. Apple Music decides when its songs end, so only that uses this value.</summary>
    public double ListedDuration { get; init; }
    public PlaybackRoute Route { get; init; }
    public LibraryTrack? Local { get; init; }
    public MusicEntry? Stream { get; init; }
    public string PlaylistId { get; init; } = "";
    /// <summary>Apple Music went on by itself after the queue ended. Only there while it plays.</summary>
    public bool IsAutoplay { get; init; }
    /// <summary>A song that the user started in Apple Music itself. It is only mirrored: Apple Music decides when it ends and what follows.</summary>
    public bool IsFollowed { get; init; }

    public double Duration => Local is { Duration: > 0 } t && (Route == PlaybackRoute.Local || ListedDuration <= 0) ? t.Duration : ListedDuration;

    public static QueueItem Of(LibraryTrack t, MusicEntry? entry = null) => new() { Title = t.Title, Artist = t.Artist, Album = t.Album, ListedDuration = t.Duration, Route = PlaybackRoute.Local, Local = t, Stream = entry };
    public static QueueItem Of(MusicEntry e, LibraryTrack? match, PlaybackRoute route, string playlist) => new()
        { Title = e.Title, Artist = e.Artist, Album = e.Album, ListedDuration = e.Duration, Route = route, Local = match, Stream = e, PlaylistId = playlist };
    /// <summary>Like autoplay it is in no playlist, so it is in the queue only while it plays.</summary>
    public static QueueItem Followed(StreamNowPlaying s, MusicEntry? e, LibraryTrack? match) => new()
        { Title = e?.Title ?? s.Title, Artist = e?.Artist ?? s.Artist.Split(" — ")[0], Album = e?.Album ?? s.Album, ListedDuration = s.Duration > 0 ? s.Duration : e?.Duration ?? 0,
          Route = PlaybackRoute.AppleMusic, Local = match, Stream = e, IsAutoplay = true, IsFollowed = true };
    public QueueItem With(PlaybackRoute route, LibraryTrack? local) => new()
        { Title = Title, Artist = Artist, Album = Album, ListedDuration = ListedDuration, Route = route, Local = local, Stream = Stream, PlaylistId = PlaylistId };
}

public static class QueueBuilder
{
    public static PlaybackRoute? Route(bool hasLocal, bool isStreamable, RoutePreference preference)
    {
        PlaybackRoute? stream = isStreamable ? PlaybackRoute.AppleMusic : null;
        return preference switch
        {
            RoutePreference.PreferLocal => hasLocal ? PlaybackRoute.Local : stream,
            RoutePreference.LocalOnly => hasLocal ? PlaybackRoute.Local : null,
            _ => stream,
        };
    }

    public static (List<QueueItem> Items, int Index) Items(IEnumerable<AlbumSong> songs, AlbumSong? start, RoutePreference preference, PlaybackRoute? forced, string playlist, Func<MusicEntry, LibraryTrack?> match)
    {
        var items = new List<QueueItem>();
        var index = 0;
        foreach (var s in songs)
        {
            var isStart = s == start;
            if (s.Apple is not { } e)
            {
                if (preference == RoutePreference.AppleMusicOnly) continue;
                if (isStart) index = items.Count;
                items.Add(QueueItem.Of(s.Local!));
                continue;
            }
            var local = match(e);
            var route = Route(local != null, e.IsStreamable, preference);
            if (isStart && forced != null) route = forced == PlaybackRoute.Local ? local == null ? route : PlaybackRoute.Local : e.IsStreamable ? PlaybackRoute.AppleMusic : route;
            if (route == null) continue;
            if (isStart) index = items.Count;
            items.Add(QueueItem.Of(e, local, route.Value, playlist));
        }
        return (items, index);
    }

    /// <summary>After matching changed. A song keeps its source while its match is the same, so a choice to stream it stays.</summary>
    public static QueueItem Rematched(QueueItem item, LibraryTrack? match, RoutePreference preference)
    {
        if (item.Stream == null || item.IsAutoplay || Equals(item.Local, match)) return item;
        return Route(match != null, item.Stream.IsStreamable, preference) is { } route ? item.With(route, match) : item;
    }
}

public sealed record SourceFormat(int SampleRate, int Bits);
/// <summary>What the device was really opened with.</summary>
public sealed record OutputPath(string Device, int SampleRate, int ValidBits, int ContainerBits, bool IsExclusive, bool IsResampled, bool IsBitPerfect, double BufferMs, int Underruns);

/// <summary>What the audio engine reports, read from its threads without a lock on them.</summary>
public readonly record struct LocalState(EngineState State, EngineError Error, long Token, long EndedToken, double Position, double Duration, SourceFormat? Source, OutputPath? Output, int HResult, int DeviceGeneration);

public interface ILocalTransport
{
    LocalState State { get; }
    void Play(string path, double start, long token);
    void SetNext(string? path, long token);
    /// <summary>Gets the beginning of a file into memory: a sleeping disk or a file that is only in the cloud takes its time.</summary>
    void Prepare(string path);
    void Pause();
    void Resume();
    void Seek(double seconds);
    /// <summary>Lets go of the device but keeps the place.</summary>
    void Release();
    Task StopAsync();
}

public sealed partial record StreamNowPlaying(string Title, string Artist, string Album, double Duration, double Position, bool IsPlaying, bool IsStopped)
{
    private string? key;
    /// <summary>The song that was started from here, when the transport has seen it begin. Apple Music can write its title differently.</summary>
    public string? TrackId { get; init; }
    public string Key => key ??= SearchText.Normalize(Title) + "\n" + SearchText.Normalize(Artist.Split(" — ")[0]);
    public bool IsVague => Artist.Length == 0 && Album.Length == 0;

    /// <summary>Classical music has its composer in front: "由「Composer」所作 — Artist — Album".</summary>
    public static string WithoutComposer(string text) => Composer().Replace(text, "");
    [System.Text.RegularExpressions.GeneratedRegex("^(?:由「[^」]+」所作|(?:Composed |Written )?[Bb]y .+?|.+?作曲) — (?=.+ — )")] private static partial System.Text.RegularExpressions.Regex Composer();
    /// <summary>Windows tells the title, the artist and sometimes the length, but no id.</summary>
    public bool Matches(MusicEntry e) => TrackId != null ? TrackId == e.TrackId : TitleFingerprint.Of(Title).Core == TitleFingerprint.Of(e.Title).Core &&
        (Duration <= 0 || e.Duration <= 0 || Math.Abs(Duration - e.Duration) < 3) && (Artist.Length == 0 || IsBy(Artist, e) || (Album.Contains(" — ") && IsBy(Album, e)));
    // In a language whose words for the composer are not known here, the artist is still in front of the album.
    private static bool IsBy(string text, MusicEntry e) => TrackMatcher.Overlaps(TrackMatcher.ArtistSet(text.Split(" — ")[0]), TrackMatcher.Artists(e));

    /// <summary>For the log: in what way this is not the expected song, without naming either.</summary>
    public string Difference(MusicEntry e)
    {
        var title = Title == e.Title ? "same" : TitleFingerprint.Of(Title).Core == TitleFingerprint.Of(e.Title).Core ? "alike" : $"other ({Title.Length}/{e.Title.Length} characters)";
        var artist = Artist.Length == 0 ? "none" : IsBy(Artist, e) ? "same" : "other";
        return $"title {title}, artist {artist}, length {Duration:0.0}/{e.Duration:0.0}, started here {TrackId != null}";
    }
}

public static class StreamLookup
{
    /// <summary>The song of the library that Apple Music shows. Windows tells no id, so title, artist, album and length have to say it.</summary>
    public static MusicEntry? Find(StreamNowPlaying s, IEnumerable<MusicEntry> entries)
    {
        var title = TitleFingerprint.Of(s.Title);
        var album = TrackMatcher.AlbumKey(s.Album);
        var shown = s with { TrackId = null };
        bool SameAlbum(MusicEntry e) => album.Length > 0 && TrackMatcher.SameAlbum(album, TrackMatcher.AlbumKey(e.Album));
        return entries.Where(e => shown.Matches(e) && TitleFingerprint.Of(e.Title).Versions.Equals(title.Versions) && (s.Artist.Length > 0 || SameAlbum(e)))
            .OrderByDescending(SameAlbum).ThenByDescending(e => e.Title == s.Title).ThenBy(e => Math.Abs(e.Duration - s.Duration)).FirstOrDefault();
    }
}

/// <summary>What becomes of the song before: it is cut off, it is heard to its end, or that too and Apple Music has already gone on to one of its own.</summary>
public enum SongChange { Cut, AtEnd, Over }

public interface IStreamTransport
{
    /// <summary>The song in Apple Music now, or null when it is closed.</summary>
    StreamNowPlaying? Current { get; }
    event Action? Changed;
    /// <summary>Starts this song in Apple Music, coming from another one that it plays now or from nothing. Throws <see cref="StreamException"/> with a message for the user.</summary>
    Task PlayAsync(QueueItem item, QueueItem? from, SongChange change, CancellationToken cancel);
    /// <summary>Whether Apple Music goes on from one song to the other by itself, without a gap: they follow each other in the album or playlist it plays from.</summary>
    bool Continues(QueueItem from, QueueItem to);
    /// <summary>Finds a song that comes next, so that it starts at once when asked. What plays goes on. It never fails.</summary>
    Task PrepareAsync(QueueItem item, CancellationToken cancel);
    /// <summary>So many seconds before a file ends a song may already be started, because Apple Music waits for the device. 0 when it does not.</summary>
    double StartLead { get; }
    /// <summary>Whether <see cref="ReleaseAsync"/> lets a song that is over be heard to its last moment. Apple Music goes on to the next one a little earlier.</summary>
    bool PlaysOut { get; }
    Task PauseAsync();
    /// <summary>After a start was cancelled: Apple Music may have been told to play already and begin a moment later. Then this pauses it.</summary>
    Task WithdrawAsync();
    Task ResumeAsync();
    /// <summary>Whether Apple Music plays, or has paused and still keeps the audio device to itself.</summary>
    bool HoldsDevice { get; }
    /// <summary>Pauses, and returns when the audio device is free for a local file. At the end of a song that is after its last moment, otherwise at once.</summary>
    Task ReleaseAsync(bool atEnd);
    /// <summary>Says shortly before a song ends that something else follows, or the next one of Apple Music would be heard for a moment. Holds for a second and a half.</summary>
    Task AnnounceAsync();
    Task SeekAsync(double seconds);
    Task NextAsync();
    Task PreviousAsync();
}

public sealed class StreamException(string message, bool isPermanent = false) : Exception(message) { public bool IsPermanent { get; } = isPermanent; }

public sealed class InertStream : IStreamTransport
{
    public StreamNowPlaying? Current { get; set; }
    public event Action? Changed;
    public void Raise() => Changed?.Invoke();
    public bool Continues(QueueItem from, QueueItem to) => false;
    public Task PlayAsync(QueueItem item, QueueItem? from, SongChange change, CancellationToken cancel) => throw new StreamException(L.T("這台電腦沒有 Apple Music"), true);
    public Task PrepareAsync(QueueItem item, CancellationToken cancel) => Task.CompletedTask;
    public double StartLead => 0;
    public bool PlaysOut => false;
    public Task PauseAsync() => Task.CompletedTask;
    public Task WithdrawAsync() => Task.CompletedTask;
    public Task ResumeAsync() => Task.CompletedTask;
    public bool HoldsDevice => Current is { IsPlaying: true };
    public Task ReleaseAsync(bool atEnd) => Task.CompletedTask;
    public Task AnnounceAsync() => Task.CompletedTask;
    public Task SeekAsync(double seconds) => Task.CompletedTask;
    public Task NextAsync() => Task.CompletedTask;
    public Task PreviousAsync() => Task.CompletedTask;
}
