namespace LosslessCompanion;

public enum SyncState { Idle, Working, Failed }
public enum ReviewKind { Automatic, Linked, LocalOnly, Unmatched }
public sealed record Coverage(int Matched, int Total) { public int Percent => Total == 0 ? 0 : Matched == Total ? 100 : Math.Min(99, (int)Math.Round(Matched * 100.0 / Total)); }

/// <summary>Joins the library, Apple Music, matching and playback for the interface. Used from the UI thread; long work runs elsewhere and comes back through post.</summary>
public sealed class AppModel : IDisposable
{
    public AppSettings Settings { get; }
    public LocalLibrary Library { get; }
    public MatchReviewStore Review { get; }
    public PlayCountStore Plays { get; }
    public AlbumMergeStore Merges { get; }
    public FolderPlaylistStore Folders { get; }
    public LoudnessStore Loudness { get; }
    public LocalEngine Engine { get; } = new();
    public ExclusiveBridge Bridge { get; } = new();
    private readonly StreamLevels streamLevels = new();
    public CatalogSearch Catalog { get; } = new();
    public AppleArtwork AppleArtwork { get; }
    public Player Player { get; }
    public IStreamTransport Stream { get; }

    public LibraryIndex Index { get; private set; } = new();
    public StreamIndex Streams { get; private set; } = new();
    public MusicSnapshot Music { get; private set; } = new();
    public Dictionary<string, MusicPlaylist> PlaylistsById { get; private set; } = [];
    public IReadOnlyDictionary<string, int> ReviewScores { get; private set; } = new Dictionary<string, int>();
    public MatchSuggester Suggester { get; private set; } = new();
    public HashSet<string> FavoriteIds { get; private set; } = [];
    public Coverage Coverage { get; private set; } = new(0, 0);
    public List<AudioDevice> Devices { get; private set; } = [];
    public DeviceCapabilities? Capabilities { get; private set; }

    public bool IsScanning { get; private set; }
    /// <summary>The library is not complete yet: files are being read, or what was read is being put in order.</summary>
    public bool IsLoading => IsScanning || builtFor != wantedBuilds;
    private int wantedBuilds, builtFor;
    public (int Done, int Total) ScanProgress { get; private set; }
    public SyncState MusicSync { get; private set; }
    public string? MusicProblem { get; private set; }
    public bool HasMusicLibrary => Music.Library.Count > 0;

    /// <summary>Songs, albums or matches changed.</summary>
    public event Action? IndexChanged;
    /// <summary>Scanning, syncing, devices or the state of Apple Music changed.</summary>
    public event Action? StatusChanged;

    private readonly Action<Action> post;
    private readonly Func<string?> findMusic;
    private readonly MatchSuggestionCache suggestions = new();
    private readonly SemaphoreSlim building = new(1), scanning = new(1);
    private readonly Lock timerGate = new();
    private Timer? rebuildTimer;
    private int buildNumber;
    private DateTime musicModified;
    private CancellationTokenSource scanCancel = new();
    private int deviceGeneration = -1;
    private string openSignature = "";

    public AppModel(Action<Action> post, Func<AppModel, IStreamTransport> stream, Func<double> now, Func<string?>? findMusic = null)
    {
        this.post = post;
        this.findMusic = findMusic ?? MusicDb.Find;
        AppleArtwork = new(this.findMusic);
        Settings = AppSettings.Load(AppPaths.File("settings-v1.json"));
        L.IsEnglish = Settings.Language switch { AppLanguage.English => true, AppLanguage.Chinese => false, _ => !System.Globalization.CultureInfo.CurrentUICulture.Name.StartsWith("zh", StringComparison.OrdinalIgnoreCase) };
        if (Settings.LibraryFolders.Count == 0) Settings.LibraryFolders = [DefaultFolder()];
        Library = new(AppPaths.File("library-v1.json"));
        Review = new(AppPaths.File("match-review-v1.json"));
        Plays = new(AppPaths.File("play-counts-v1.json"));
        Merges = new(AppPaths.File("album-merges-v1.json"));
        Folders = new(AppPaths.File("folder-playlists-v1.json"));
        Loudness = new(post);
        if (Store.Read<MusicSnapshot>(AppPaths.File("music-library-v1.json")) is { Library: not null, Playlists: not null } saved) Music = saved;
        Stream = stream(this);
        Player = new(Engine, Stream, now)
        {
            FollowsAutoplay = () => !Settings.NoAutoplay,
            FollowsMusic = () => !Settings.NoMusicPlayback,
            Describe = s =>
            {
                var e = StreamLookup.Find(s, Music.Library.Concat(Music.Playlists.SelectMany(p => p.Entries)));
                return QueueItem.Followed(s, e, e == null ? null : Match(e)?.Track);
            },
            PlayCounted = t => Plays.Record(t.Path, DateTime.UtcNow),
            CurrentSource = i => QueueBuilder.Rematched(i, i.Stream is { } e ? Match(e)?.Track : i.Local, Settings.Preference(i.PlaylistId)),
        };
        Player.AlbumIds = i => Index.QueueAlbums.Ids(i);
        Player.Changed += () => Loudness.Want(Wanted());
        Library.Changed += Rebuild;
        Library.Progress += (d, t) => post(() => { ScanProgress = (d, t); StatusChanged?.Invoke(); });
        Review.Changed += Rebuild;
        Merges.Changed += Rebuild;
        Bridge.Changed += () => post(() => { if (Bridge.Status == null) streamLevels.Close(); StatusChanged?.Invoke(); });
        Stream.Changed += () => post(() =>
        {
            if (Stream.Current is { IsPlaying: true }) Player.StreamStartedByUser();
            Player.Tick();
        });
    }

    private static string DefaultFolder()
    {
        var music = Environment.GetFolderPath(Environment.SpecialFolder.MyMusic);
        return music.Length > 0 ? music : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Music");
    }

    /// <summary>First what is known from last time, then a look at the disks and at Apple Music.</summary>
    public void Start()
    {
        RefreshDevices();
        Bridge.Start();
        Rebuild();
        Scan();
        SyncMusic();
    }

    // MARK: Library

    public void Scan()
    {
        scanCancel.Cancel();
        var cancel = (scanCancel = new()).Token;
        IsScanning = true;
        ScanProgress = (0, 0);
        StatusChanged?.Invoke();
        var folders = Settings.LibraryFolders.ToList();
        _ = Task.Run(async () =>
        {
            await scanning.WaitAsync();
            try { if (!cancel.IsCancellationRequested) Library.Scan(folders, cancel); }
            catch (OperationCanceledException) { }
            finally
            {
                scanning.Release();
                post(() => { if (cancel.IsCancellationRequested) return; IsScanning = false; StatusChanged?.Invoke(); });
            }
        });
    }

    public void SetFolders(IEnumerable<string> folders)
    {
        // A folder inside another would only be scanned twice.
        var list = folders.Distinct(Paths.Comparer).ToList();
        Settings.LibraryFolders = list.Where(f => !list.Any(o => !Paths.Same(o, f) && Paths.IsInside(f, o))).ToList();
        Settings.Save();
        Scan();
    }

    public void SyncMusic(bool force = false)
    {
        if (MusicSync == SyncState.Working) return;
        MusicSync = SyncState.Working;
        StatusChanged?.Invoke();
        _ = Task.Run(() =>
        {
            MusicSnapshot? read = null;
            string? problem = null;
            DateTime modified = default;
            try
            {
                if (findMusic() is not { } file) problem = L.T("找不到 Apple Music 資料庫");
                else
                {
                    modified = File.GetLastWriteTimeUtc(file);
                    if (force || modified != musicModified || Music.Library.Count == 0)
                    {
                        read = MusicDb.Read(file);
                        Store.TryWrite(AppPaths.File("music-library-v1.json"), read);
                    }
                }
            }
            catch (Exception e) when (e is IOException or InvalidDataException or UnauthorizedAccessException or System.Security.Cryptography.CryptographicException or ArgumentException or IndexOutOfRangeException)
            {
                problem = L.T("無法讀取 Apple Music 資料庫");
            }
            post(() =>
            {
                MusicSync = problem == null ? SyncState.Idle : SyncState.Failed;
                MusicProblem = problem;
                if (read != null) { Music = read; musicModified = modified; Rebuild(); }
                StatusChanged?.Invoke();
            });
        });
    }

    /// <summary>Several things change at once after a scan or a decision; one rebuild a moment later covers them all.</summary>
    private void Rebuild()
    {
        lock (timerGate)
        {
            wantedBuilds++;
            rebuildTimer ??= new(_ => _ = BuildAsync());
            rebuildTimer.Change(200, Timeout.Infinite);
        }
    }

    public async Task BuildAsync()
    {
        var number = Interlocked.Increment(ref buildNumber);
        await building.WaitAsync();
        try
        {
            if (number != buildNumber) return;
            var wanted = wantedBuilds;
            var tracks = Library.Tracks;
            var all = Library.AllTracks;
            var added = Library.AddedAt;
            var music = Music;
            var decisions = Review.Decisions;
            var merges = Merges.Merges;
            // Songs that are only in a playlist count too.
            var known = new HashSet<string>(StringComparer.Ordinal);
            var entries = music.Library.Concat(music.Playlists.SelectMany(p => p.Entries)).Where(e => known.Add(e.TrackId)).ToList();
            var matches = MatchResolver.Resolve(tracks, entries, decisions);
            var index = LibraryIndex.Build(tracks, added, music.Library, matches, decisions, merges, all);
            suggestions.Update(music.Library, tracks, matches.Aliases);
            var scores = suggestions.Scores(index.UnmatchedTracks);
            index.Duplicates = MatchResolver.Duplicates(index.UnmatchedTracks, scores, suggestions.Suggester, matches.Matches);
            index.LocalOnlyTracks = MatchResolver.LocalOnly(tracks.Where(t => !matches.Apple.ContainsKey(t.Path)), scores, index.Duplicates, decisions, music.Library.Count > 0);
            var streams = StreamIndex.Build(entries, index.Artists, index.MusicAlbums, matches.Aliases);
            var coverage = new Coverage(entries.Count(e => matches.Matches.ContainsKey(e.TrackId)), entries.Count);
            var favorites = entries.Where(e => e.IsFavorite).Select(e => e.TrackId).ToHashSet(StringComparer.Ordinal);
            var suggester = suggestions.Suggester;
            post(() =>
            {
                if (number != buildNumber) return;
                (Index, Streams, ReviewScores, Suggester, Coverage, FavoriteIds) = (index, streams, scores, suggester, coverage, favorites);
                PlaylistsById = music.Playlists.ToDictionary(p => p.Id);
                builtFor = wanted;
                // Merges of earlier versions get their songs once the library has been read.
                if (!IsLoading) Merges.LearnContents(all);
                IndexChanged?.Invoke();
                Player.RefreshSources();
            });
        }
        finally { building.Release(); }
    }

    // MARK: Output device

    private readonly StrayOutput stray = new();
    private string? lastStray;
    /// <summary>The stream is heard on another device than the one chosen here: which two, otherwise null.</summary>
    public string? StrayWarning
    {
        get
        {
            var b = Bridge.Status;
            var plays = b?.State == BridgeState.Active && Player is { Status: PlaybackStatus.Playing, Current.Route: PlaybackRoute.AppleMusic };
            return stray.Warns(Settings.DeviceId, b?.EndpointId ?? "", plays, Environment.TickCount64) && Device is { } d ? L.T("{0}，不是所選的 {1}", BridgeDevice ?? "Apple Music", d.Name) : null;
        }
    }

    /// <summary>The device Apple Music has opened, when its name is known.</summary>
    public string? BridgeDevice => Bridge.Status is { } b ? StrayOutput.Name(b.EndpointId, b.Endpoint, Devices) : null;

    public AudioDevice? Device => Devices.FirstOrDefault(d => Settings.DeviceId.Length == 0 ? d.IsDefault : d.Id == Settings.DeviceId);
    public string DeviceName => Player.Output?.Device is { Length: > 0 } open ? open : Device?.Name ?? L.T("找不到輸出裝置");
    public OutputOptions Output => Settings.Output(Settings.DeviceId);

    public void RefreshDevices()
    {
        Devices = AudioFiles.Devices();
        ApplyOutput();
        var id = Device?.Id;
        _ = Task.Run(() =>
        {
            var caps = id == null || !Settings.Output(Settings.DeviceId).IsExclusive ? null : DeviceCapabilities.Read(id);
            post(() => { Capabilities = caps; Library.SetCapabilities(caps); StatusChanged?.Invoke(); });
        });
    }

    private void ApplyOutput()
    {
        var signature = Settings.DeviceId + Output;
        if (signature == openSignature) return;
        openSignature = signature;
        Engine.SetOutput(Settings.DeviceId, Output);
        Engine.SetVolume(Output.IsExclusive ? 1 : (float)(Settings.SharedVolume is 0 ? 1 : Settings.SharedVolume));
    }

    public void SetDevice(string id) { Settings.DeviceId = id; Settings.Save(); RefreshDevices(); }
    public void SetOutput(OutputOptions o) { Settings.Outputs[Settings.DeviceId] = o; Settings.Save(); RefreshDevices(); }
    public void SetSharedVolume(double v) { Settings.SharedVolume = Math.Clamp(v, 0.001, 1); Engine.SetVolume((float)Settings.SharedVolume); Settings.Save(); }

    /// <summary>About ten times a second.</summary>
    public void Tick()
    {
        Player.Tick();
        // Nothing else happens when the delay of the warning is over.
        if (StrayWarning is var warning && warning != lastStray) { lastStray = warning; StatusChanged?.Invoke(); }
        var generation = Engine.State.DeviceGeneration;
        if (generation == deviceGeneration) return;
        if (deviceGeneration >= 0) RefreshDevices();
        deviceGeneration = generation;
    }

    // MARK: Lookups

    public LocalMatch? Match(MusicEntry e) => Index.Matches.Matches.GetValueOrDefault(e.TrackId);
    public AlbumGroup? LocalAlbum(LibraryTrack? t) => t == null ? null : Index.AlbumsByPath.GetValueOrDefault(t.Path);
    public AlbumGroup? LocalAlbum(QueueItem i) => LocalAlbum(i.Local ?? (i.Stream is { } e ? Match(e)?.Track : null));
    public MusicEntry? Apple(LibraryTrack t) => Index.Matches.Apple.GetValueOrDefault(t.Path);
    public MusicAlbum? MusicAlbum(QueueItem i) => (i.Stream ?? (i.Local is { } t ? Apple(t) : null)) is { } e ? Index.MusicAlbumsByTrack.GetValueOrDefault(e.TrackId) : null;
    public ArtistGroup? LocalArtist(string name) => Index.ArtistsByName.GetValueOrDefault(name) ?? (Streams.Named(name) is { } a && Streams.LocalName(a) is { } local ? Index.ArtistsByName.GetValueOrDefault(local) : null);
    public bool IsFavorite(QueueItem i) => (i.Local != null && Index.Matches.Favorites.Contains(i.Local.Path)) || (i.Stream != null && FavoriteIds.Contains(i.Stream.TrackId));
    public bool IsFavorite(LibraryTrack t) => Index.Matches.Favorites.Contains(t.Path);

    public List<LibraryTrack> Sorted(IReadOnlyList<LibraryTrack> tracks, TrackSort sort) => TrackSorter.Sorted(tracks, sort, t => SortFields.Of(t, Library.AddedAt.GetValueOrDefault(t.Path), Plays.Count(t.Path)));
    public List<AlbumSong> Sorted(IReadOnlyList<AlbumSong> songs, TrackSort sort) => TrackSorter.Sorted(songs, sort, s => s.Apple is { } e ? SortFields.Of(e) : SortFields.Of(s.Local!, Library.AddedAt.GetValueOrDefault(s.Local!.Path), 0));
    public Coverage CoverageOf(IReadOnlyCollection<MusicEntry> entries) => new(entries.Count(e => Match(e) != null), entries.Count);

    private (IReadOnlyList<LibraryTrack> Tracks, LocalMatchIndex Index)? matchIndex;

    /// <summary>All local candidates of a song. Preparing the titles takes a moment, so it is done off the UI thread and kept.</summary>
    public async Task<LocalMatchCandidates> LocalCandidates(MusicEntry entry)
    {
        var tracks = Library.Tracks;
        var aliases = Index.Matches.Aliases;
        var known = matchIndex is { } m && ReferenceEquals(m.Tracks, tracks) ? m.Index : null;
        var (index, found) = await Task.Run(() => { var i = known ?? new LocalMatchIndex(tracks); return (i, new LocalMatchCandidates(entry, i, aliases)); });
        matchIndex = (tracks, index);
        return found;
    }

    /// <summary>Where the other songs of the same album are; the wanted file is most likely there too.</summary>
    public HashSet<string> LocalFolders(MusicEntry entry) => (Index.MusicAlbumsByTrack.GetValueOrDefault(entry.TrackId)?.Entries ?? [])
        .Prepend(entry).Select(e => Match(e)?.Track.Folder).OfType<string>().ToHashSet(Paths.Comparer);

    /// <summary>The song of the library behind a queue item, for choosing its file. Autoplay songs that are not in the library have none.</summary>
    public MusicEntry? AppleEntry(QueueItem i) => i.Stream is { } e ? Index.MusicAlbumsByTrack.ContainsKey(e.TrackId) || PlaylistsById.Values.Any(p => p.Entries.Any(x => x.TrackId == e.TrackId)) ? e : null
        : i.Local is { } t ? Apple(t) : null;

    /// <summary>On disk, but not in the Apple Music library. A second copy does not count: its twin is matched.</summary>
    public bool IsLocalOnly(LibraryTrack t) => Apple(t) == null && !Index.Duplicates.ContainsKey(t.Path);

    public ReviewKind ReviewOf(LibraryTrack t) => Review.Decisions.Links.ContainsKey(t.Path) ? ReviewKind.Linked : Review.Decisions.LocalOnly.Contains(t.Path) ? ReviewKind.LocalOnly
        : Index.Matches.Apple.ContainsKey(t.Path) ? ReviewKind.Automatic : ReviewKind.Unmatched;

    /// <summary>Unmatched files, the most promising first. Second copies of a matched song lack nothing.</summary>
    public List<LibraryTrack> ReviewQueue => Index.UnmatchedTracks.Where(t => !Index.Duplicates.ContainsKey(t.Path)).OrderByDescending(t => ReviewScores.GetValueOrDefault(t.Path)).ToList();

    /// <summary>Safe to link in one go: everything agrees and the song has no file yet.</summary>
    public List<(LibraryTrack Track, MusicEntry Entry)> CertainLinks(IEnumerable<LibraryTrack> tracks)
    {
        var used = new HashSet<string>(StringComparer.Ordinal);
        var result = new List<(LibraryTrack, MusicEntry)>();
        foreach (var t in tracks.Where(t => ReviewScores.GetValueOrDefault(t.Path) >= MatchSuggester.CertainScore))
            if (Suggester.Suggestions(t, 1).FirstOrDefault() is { IsCertain: true } best && Match(best.Entry) == null && used.Add(best.Entry.TrackId)) result.Add((t, best.Entry));
        return result;
    }

    // MARK: Playing

    private List<LibraryTrack> Wanted()
    {
        var list = new List<LibraryTrack>(2);
        if (Player.Current is { } c && (c.Local ?? (c.Stream is { } e ? Match(e)?.Track : null)) is { } t) list.Add(t);
        if (Player.Upcoming?.Local is { } n && !list.Contains(n)) list.Add(n);
        return list;
    }

    public List<QueueItem> Items(IEnumerable<AlbumSong> songs, string playlist) => QueueBuilder.Items(songs, null, Settings.Preference(playlist), null, playlist, e => Match(e)?.Track).Items;

    public void Play(IEnumerable<AlbumSong> songs, AlbumSong? from, string playlist, PlaybackRoute? forced = null, bool shuffled = false)
    {
        var (items, index) = QueueBuilder.Items(songs, from, Settings.Preference(playlist), forced, playlist, e => Match(e)?.Track);
        if (items.Count == 0) return;
        if (shuffled) Player.Play(Shuffled(items), 0);
        else Player.Play(items, index);
    }

    public void Play(IReadOnlyList<LibraryTrack> tracks, LibraryTrack? from = null, bool shuffled = false)
    {
        if (tracks.Count == 0) return;
        var items = tracks.Select(t => QueueItem.Of(t, Apple(t))).ToList();
        if (shuffled) Player.Play(Shuffled(items), 0);
        else Player.Play(items, from == null ? 0 : Math.Max(0, tracks.ToList().IndexOf(from)));
    }

    /// <summary>The whole album from its first song, over and over.</summary>
    public void Loop(IReadOnlyList<LibraryTrack> tracks)
    {
        if (tracks.Count == 0) return;
        Player.Repeat = RepeatMode.Album;
        Play(tracks);
    }

    public void Loop(IReadOnlyList<AlbumSong> songs, string playlist)
    {
        if (Items(songs, playlist).Count == 0) return;
        Player.Repeat = RepeatMode.Album;
        Play(songs, null, playlist);
    }

    public List<QueueItem> Items(IEnumerable<LibraryTrack> tracks) => tracks.Select(t => QueueItem.Of(t, Apple(t))).ToList();

    private static List<QueueItem> Shuffled(List<QueueItem> items) { var a = items.ToArray(); Random.Shared.Shuffle(a); return [.. a]; }

    /// <summary>Levels between 0 and 1 for the meters, and what counts as 0 VU in dBFS. Null when the sound cannot be measured.</summary>
    public (float Left, float Right, double Zero)? Levels()
    {
        if (Player.Current is not { } item) return null;
        var profile = Loudness.Profile(item.Local?.Path ?? (item.Stream is { } e ? Match(e)?.Track.Path : null));
        var zero = Settings.VUZero != 0 ? Settings.VUZero : (profile?.Reference ?? -18) + 2;
        if (item.Route == PlaybackRoute.Local)
        {
            if (Player.Status != PlaybackStatus.Playing) return (0, 0, zero);
            var v = Engine.Levels;
            return (v.RmsL, v.RmsR, zero);
        }
        // Measured on its way to the DAC, when AMExclusive can do that.
        if (Bridge is { WaitsForDevice: true, Status: { } b } && b.State != BridgeState.Failed)
        {
            streamLevels.Reference.Follow(item.Stream?.TrackId ?? item.Title + "\n" + item.Artist);
            if (streamLevels.Now() is { } heard)
            {
                if (Settings.VUZero == 0 && profile == null) zero = streamLevels.Reference.Value + 2;
                return Player.Status == PlaybackStatus.Playing ? (heard.Left, heard.Right, zero) : (0, 0, zero);
            }
        }
        // Nobody else can hear an exclusive stream, but the matched file is the same recording.
        if (profile == null) return null;
        if (Player.Status != PlaybackStatus.Playing) return (0, 0, zero);
        var (l, r) = profile.LevelsAt(Player.Elapsed);
        return (l, r, zero);
    }

    public void Dispose()
    {
        // Away from the interface's thread, which waits here and could not go on with it.
        Task.Run(Player.ShutDownAsync).Wait(2500);
        Settings.Flush();
        Bridge.Dispose();
        streamLevels.Dispose();
        AppleArtwork.Dispose();
        Engine.Dispose();
    }
}
