namespace LosslessCompanion;

/// <summary>
/// Owns the queue. The engine plays local files and gets the following one early, which is how they join without a gap. Apple Music gets
/// one song at a time. Before the source changes, one side lets go of the DAC and only then does the other begin.
/// Everything here runs on the UI thread; <see cref="Tick"/> is called about ten times a second.
/// </summary>
public sealed class Player(ILocalTransport local, IStreamTransport stream, Func<double> now)
{
    public PlaybackStatus Status { get; private set; }
    public IReadOnlyList<QueueItem> Queue => queue;
    public int Index { get; private set; } = -1;
    public QueueItem? Current => Index >= 0 && Index < queue.Count ? queue[Index] : null;
    public PlaybackRoute? Route => Status == PlaybackStatus.Idle ? null : Current?.Route;
    public RepeatMode Repeat { get => repeat; set { repeat = value; SyncNext(); Changed?.Invoke(); } }
    public SourceFormat? Source { get; private set; }
    public OutputPath? Output { get; private set; }
    public string? Message { get; private set; }
    public double Duration { get; private set; }

    /// <summary>Queue, song, status or message changed. Not raised for the position.</summary>
    public event Action? Changed;
    public Func<bool> FollowsAutoplay { get; set; } = () => true;
    /// <summary>Whether songs started in Apple Music itself are shown. Without it nothing is said about them at all.</summary>
    public Func<bool>? FollowsMusic { get; set; }
    /// <summary>The queue item for such a song, with what the library knows about it.</summary>
    public Func<StreamNowPlaying, QueueItem> Describe { get; set; } = s => QueueItem.Followed(s, null, null);
    public Action<LibraryTrack>? PlayCounted { get; set; }
    /// <summary>How a song would be played now. Songs matched after they were queued use the file when their turn comes.</summary>
    public Func<QueueItem, QueueItem> CurrentSource { get; set; } = i => i;

    private readonly List<QueueItem> queue = [];
    private RepeatMode repeat;
    private int generation;
    private long tokens;
    private long currentToken, nextToken;
    private QueueItem? nextItem;
    private bool engineActive, streamActive, streamConfirmed, streamReminded, streamAnnounced, skipsAutoplay;
    private double ignoreStreamUntil, streamStartedAt, pausedAt, position, positionAt;
    private int streamFailures, wrongTurns;
    private double runsOnSince, returnedSince, strangeSince, overSince;
    /// <summary>Apple Music has just given the DAC back, and can take it once more until its pause has reached every part of it.</summary>
    private double contestedUntil;
    /// <summary>A jump in a file. Until the engine is there, it still tells the old place, which can be the end of the song.</summary>
    private (double Target, double Until)? jump;
    private CancellationTokenSource cancel = new();
    private double listened, lastPosition = -1;
    private bool counted, released;
    private (double Until, List<QueueItem> Queue, string? Finished)? autoplayWatch;
    private QueueItem? prepared;
    /// <summary>The followed song, the one about to be followed, and the one that was stopped here and may still be heard for a moment.</summary>
    private string? followedKey, candidate, blocked;
    private double candidateSince, stoppedSince;
    private (QueueItem Item, Task Play, CancellationTokenSource Cancel)? handover;
    /// <summary>Apple Music waits for the end of a file. Then every moment counts, and Tick should come more often.</summary>
    public bool IsHandingOver => handover != null;
    /// <summary>Apple Music is being kept from a song that was already told to play.</summary>
    private int withdrawing;

    private const double RestartThreshold = 3, StreamSettleTime = 2, EndMargin = 4, PlayLead = 0.45, PauseLead = 0.25, AnnounceLead = 1, OverdueEnd = 0.7, AutoplayWatchTime = 8, StreamStartGrace = 12,
        MaximumStep = 3, ReleaseAfter = 30, RunOnGrace = 4, StrangeGrace = 1, SkippedWithin = 5, PrepareAhead = 12, ContestTime = 3, JumpTime = 1.5,
        // Apple Music tells a new song in several steps; without artist and album it is most likely not there yet.
        FollowSettle = 0.6, VagueSettle = 3;
    private const int MaximumStreamFailures = 3, MaximumWrongTurns = 2;

    /// <summary>Smooth between two reports, so the needle of the progress bar does not hop.</summary>
    public double Elapsed
    {
        get
        {
            var p = Status == PlaybackStatus.Playing ? position + Math.Clamp(now() - positionAt, 0, 1.5) : position;
            return Duration > 0 ? Math.Clamp(p, 0, Duration) : Math.Max(0, p);
        }
    }

    // MARK: Commands

    public void Play(IReadOnlyList<QueueItem> items, int start)
    {
        if (start < 0 || start >= items.Count) return;
        queue.Clear();
        queue.AddRange(items);
        streamFailures = 0;
        Start(start);
    }

    public void PlayNext(IReadOnlyList<QueueItem> items) => Insert(items, Index + 1);
    public void Enqueue(IReadOnlyList<QueueItem> items) => Insert(items, queue.Count);

    private void Insert(IReadOnlyList<QueueItem> items, int at)
    {
        if (items.Count == 0) return;
        if (Status == PlaybackStatus.Idle) { Play(items, 0); return; }
        queue.InsertRange(at, items);
        SyncNext();
        Changed?.Invoke();
    }

    /// <summary>What is playing goes on, and what has been played stays.</summary>
    public void ClearUpcoming()
    {
        if (Status == PlaybackStatus.Idle) queue.Clear();
        else queue.RemoveRange(Index + 1, queue.Count - Index - 1);
        SyncNext();
        Changed?.Invoke();
    }

    public void Remove(int at)
    {
        if (at < 0 || at >= queue.Count || at == Index) return;
        queue.RemoveAt(at);
        if (at < Index) Index--;
        SyncNext();
        Changed?.Invoke();
    }

    public void MoveUpcoming(int from, int to)
    {
        if (from == to || from <= Index || to <= Index || from >= queue.Count || to >= queue.Count) return;
        var item = queue[from];
        queue.RemoveAt(from);
        queue.Insert(to, item);
        SyncNext();
        Changed?.Invoke();
    }

    /// <summary>After matching changed. What is playing is not interrupted.</summary>
    public void RefreshSources()
    {
        var changed = false;
        for (var i = 0; i < queue.Count; i++)
        {
            if (i == Index) continue;
            var item = CurrentSource(queue[i]);
            if (!ReferenceEquals(item, queue[i])) { queue[i] = item; changed = true; }
        }
        // A followed song only shows what the library knows, so that may follow at once: it may have been paired, or the library just read.
        if (Current is { IsFollowed: true } f && stream.Current is { } s && KeyOf(s) == followedKey && Describe(s) is var fresh && (!ReferenceEquals(fresh.Stream, f.Stream) || !Equals(fresh.Local, f.Local)))
        {
            queue[Index] = fresh;
            changed = true;
        }
        if (!changed) return;
        SyncNext();
        Changed?.Invoke();
    }

    public void TogglePause()
    {
        if (Status == PlaybackStatus.Playing) SetPaused(true);
        else if (Status == PlaybackStatus.Paused) SetPaused(false);
    }

    public void Next()
    {
        if (Index < 0) return;
        if (Index + 1 < queue.Count) Start(Index + 1);
        else if (repeat == RepeatMode.All && queue.Count > 0 && Current?.IsFollowed != true) Start(0);
        else if (Current?.IsFollowed == true) { if (streamActive) _ = stream.NextAsync(); }
        else if (Current?.IsAutoplay == true && streamActive) { skipsAutoplay = true; _ = stream.NextAsync(); }
    }

    public void Previous()
    {
        if (Index < 0) return;
        if (Current?.IsFollowed == true && Elapsed <= RestartThreshold) _ = stream.PreviousAsync();
        else if (Elapsed > RestartThreshold || Index == 0) Seek(0);
        else Start(Index - 1);
    }

    public void Jump(int index) { if (index >= 0 && index < queue.Count) Start(index); }

    public void Seek(double seconds)
    {
        if (Current == null || Status is not (PlaybackStatus.Playing or PlaybackStatus.Paused)) return;
        var target = Math.Max(0, Duration > 0 ? Math.Min(seconds, Duration) : seconds);
        SetPosition(target);
        lastPosition = target;
        Abandon();
        if (Current.Route == PlaybackRoute.Local) { jump = (target, now() + JumpTime); local.Seek(target); }
        else { ignoreStreamUntil = now() + 0.8; _ = stream.SeekAsync(target); }
    }

    public void Stop()
    {
        var wasStream = streamActive;
        Reset(null);
        if (wasStream) { Block(); ignoreStreamUntil = now() + StreamSettleTime; _ = stream.PauseAsync(); }
        Changed?.Invoke();
    }

    /// <summary>When the app ends, Apple Music goes on with its song, as on the Mac. Only one that was waiting for the end of a file must not begin.</summary>
    public async Task ShutDownAsync()
    {
        var (isLocal, isWaiting) = (engineActive, handover != null);
        handover?.Cancel.Cancel();
        cancel.Cancel();
        (handover, engineActive, streamActive) = (null, false, false);
        generation++;
        if (isLocal) await local.StopAsync();
        if (isWaiting) await stream.WithdrawAsync();
    }

    // MARK: Starting

    private void Renew()
    {
        Abandon();
        prepared = null;
        generation++;
        cancel.Cancel();
        cancel = new();
    }

    private void Start(int index, bool goesOn = false)
    {
        // What Apple Music plays by the user's own choice cannot be started from here.
        if (queue[index].IsFollowed) return;
        var from = streamActive && streamConfirmed && Current?.IsFollowed != true ? Current : null;
        // Songs that Apple Music added by itself are in no playlist and cannot be started again from here.
        var target = queue[index];
        queue.RemoveAll(i => i.IsAutoplay && i != target);
        index = queue.IndexOf(target);
        queue[index] = CurrentSource(target);
        Renew();
        autoplayWatch = null;
        skipsAutoplay = false;
        Select(index);
        Output = null;
        Status = PlaybackStatus.Preparing;
        Changed?.Invoke();
        if (queue[index].Route == PlaybackRoute.Local) BeginLocal(queue[index], goesOn, generation);
        else _ = BeginStream(queue[index], from, generation);
    }

    private void Select(int index)
    {
        Index = index;
        var item = queue[index];
        Duration = item.Duration;
        SetPosition(0);
        Source = item.Route == PlaybackRoute.Local && item.Local is { } t ? new(t.SampleRate, t.Bits) : null;
        Message = null;
        (listened, lastPosition, counted) = (0, -1, false);
        (runsOnSince, returnedSince, strangeSince, overSince) = (0, 0, 0, 0);
        (streamReminded, streamAnnounced) = (false, false);
    }

    private void SetPosition(double p) { position = p; positionAt = now(); }

    private void BeginLocal(QueueItem item, bool goesOn, int token)
    {
        if (item.Local == null) { Reset(L.T("找不到本地檔案")); Changed?.Invoke(); return; }
        var streaming = streamActive || stream.HoldsDevice;
        // A song that Apple Music was told to play and has not begun yet may still come, and must not end the file then.
        var isComing = streamActive && !streamConfirmed;
        streamActive = false;
        ignoreStreamUntil = now() + StreamSettleTime;
        // While the engine already holds the device there is nobody to wait for, and going to another song has to be immediate.
        if (streaming && !engineActive) _ = Wait();
        else Go();

        async Task Wait()
        {
            await stream.ReleaseAsync(goesOn);
            if (generation != token) return;
            contestedUntil = now() + ContestTime;
            Go();
            if (isComing) await TakeBack();
        }
        void Go() => StartEngine(item.Local, 0);
    }

    private void StartEngine(LibraryTrack file, double from)
    {
        engineActive = true;
        released = false;
        currentToken = ++tokens;
        (nextToken, nextItem, jump) = (0, null, null);
        local.Play(file.Path, from, currentToken);
        SyncNext();
    }

    private async Task BeginStream(QueueItem item, QueueItem? from, int token)
    {
        if (item.Stream == null) { Reset(L.T("這首歌沒有對應的 Apple Music 項目")); Changed?.Invoke(); return; }
        ignoreStreamUntil = now() + StreamSettleTime;
        streamConfirmed = false;
        if (engineActive)
        {
            engineActive = false;
            await local.StopAsync();
            if (generation != token) return;
        }
        streamActive = true;
        streamStartedAt = now();
        await Follow(stream.PlayAsync(item, from, cancel.Token), token);
    }

    private async Task Follow(Task play, int token)
    {
        try
        {
            await play;
            if (generation != token) return;
            streamStartedAt = now();
            Status = PlaybackStatus.Playing;
            Changed?.Invoke();
        }
        catch (OperationCanceledException) { }
        catch (StreamException e) { if (generation == token) StreamFailed(e); }
    }

    private void StreamFailed(StreamException e)
    {
        streamActive = false;
        streamFailures++;
        // Do not run through a whole playlist that cannot be streamed.
        if (e.IsPermanent || streamFailures >= MaximumStreamFailures || Index + 1 >= queue.Count) Reset(e.Message);
        else { Start(Index + 1); Message = e.Message; }
        // The reason stays on the bar, rather than the song that Apple Music went on to before it was paused.
        if (Status == PlaybackStatus.Idle) { Block(); ignoreStreamUntil = now() + StreamSettleTime; }
        Changed?.Invoke();
    }

    // MARK: The next local song

    private QueueItem? Following()
    {
        if (Current == null) return null;
        if (repeat == RepeatMode.One) return Current;
        if (Index + 1 < queue.Count) return queue[Index + 1];
        return repeat == RepeatMode.All ? queue[0] : null;
    }

    private void SyncNext()
    {
        if (!engineActive) return;
        var next = Following();
        if (next is not { Route: PlaybackRoute.Local, Local: not null }) next = null;
        if (ReferenceEquals(next, nextItem) && (next == null) == (nextToken == 0)) return;
        nextItem = next;
        nextToken = next == null ? 0 : ++tokens;
        local.SetNext(next?.Local!.Path, nextToken);
    }

    // MARK: From a file to Apple Music and back

    /// <summary>Finding a song in Apple Music takes a second or two, so that is done while the one before still plays.</summary>
    private void PrepareNext(double remaining)
    {
        if (Status != PlaybackStatus.Playing || remaining > PrepareAhead || Following() is not { } next || ReferenceEquals(next, Current) || ReferenceEquals(next, prepared)) return;
        if (next is { Route: PlaybackRoute.Local, Local: { } file })
        {
            if (!streamActive) return;
            prepared = next;
            local.Prepare(file.Path);
        }
        else if (next.Stream != null && (engineActive || RunsOnTo() == null))
        {
            prepared = next;
            _ = stream.PrepareAsync(next, cancel.Token);
        }
    }

    /// <summary>Starts the song in Apple Music while the file plays out, so that it takes the device the moment the file is done.</summary>
    private void HandOver(double remaining)
    {
        if (handover is { } h && !ReferenceEquals(h.Item, Following())) Abandon();
        if (handover != null || Status != PlaybackStatus.Playing || prepared is not { Route: PlaybackRoute.AppleMusic } next || !ReferenceEquals(next, Following())) return;
        if (stream.StartLead is var lead && (lead <= 0 || remaining > lead)) return;
        var source = new CancellationTokenSource();
        handover = (next, stream.PlayAsync(next, null, source.Token), source);
    }

    private void TakeOver()
    {
        var (item, play, source) = handover!.Value;
        handover = null;
        Renew();
        cancel = source;
        engineActive = false;
        _ = local.StopAsync();
        Select(queue.IndexOf(item));
        Output = null;
        Status = PlaybackStatus.Preparing;
        (streamActive, streamConfirmed, streamStartedAt) = (true, false, now());
        ignoreStreamUntil = now() + StreamSettleTime;
        Changed?.Invoke();
        _ = Follow(play, generation);
    }

    /// <summary>Something else was wanted before the file came to its end.</summary>
    private void Abandon()
    {
        if (handover is not { } h) return;
        (handover, prepared) = (null, null);
        h.Cancel.Cancel();
        ignoreStreamUntil = now() + StreamSettleTime;
        _ = Quiet();

        async Task Quiet()
        {
            try { await h.Play; } catch (Exception e) when (e is OperationCanceledException or StreamException) { }
            // The song may already have been told to play.
            if (streamActive) return;
            await TakeBack();
        }
    }

    /// <summary>Apple Music was told to play something that is not wanted any more. Until that is settled, what it plays is not the user's doing.</summary>
    private async Task TakeBack()
    {
        withdrawing++;
        await stream.WithdrawAsync();
        withdrawing--;
        if (!streamActive) ignoreStreamUntil = now() + StreamSettleTime;
    }

    // MARK: Regular checks

    public void Tick()
    {
        if (engineActive) TickLocal();
        else if (streamActive && Current?.IsFollowed == true) TickFollowed();
        else if (streamActive) TickStream();
        else if (autoplayWatch != null) WatchAutoplay();
        else WatchMusic();
    }

    private void TickLocal()
    {
        var s = local.State;
        if (s.Token != 0 && s.Token == nextToken && nextItem != null)
        {
            // The engine has gone on to the next song without a gap.
            currentToken = nextToken;
            jump = null;
            var index = repeat == RepeatMode.One ? Index : queue.IndexOf(nextItem);
            (nextToken, nextItem) = (0, null);
            if (index >= 0) Select(index);
            SyncNext();
            ReadLocal(s);
            Changed?.Invoke();
            return;
        }
        if (s.EndedToken != 0 && (s.EndedToken == currentToken || s.EndedToken == nextToken))
        {
            if (handover != null && s.EndedToken == currentToken && ReferenceEquals(handover.Value.Item, Following())) { TakeOver(); return; }
            if (s.EndedToken == nextToken && nextItem != null && repeat != RepeatMode.One) Index = Math.Max(Index, queue.IndexOf(nextItem));
            engineActive = false;
            _ = local.StopAsync();
            Advance();
            return;
        }
        if (s.Token != currentToken) return;
        if (s.State == EngineState.Failed) { LocalFailed(s); return; }
        if (s.State == EngineState.Opening && !released) return;
        if (jump is { } j)
        {
            if (now() < j.Until && Math.Abs(s.Position - j.Target) > JumpTime) return;
            jump = null;
        }
        if (Status == PlaybackStatus.Preparing && s.State == EngineState.Playing) { ReadLocal(s); Status = PlaybackStatus.Playing; Changed?.Invoke(); }
        else ReadLocal(s);
        if (s.Duration > 0)
        {
            PrepareNext(s.Duration - s.Position);
            HandOver(s.Duration - s.Position);
        }

        if (Status == PlaybackStatus.Paused && !released && now() - pausedAt >= ReleaseAfter)
        {
            released = true;
            local.Release();
        }
    }

    private void ReadLocal(LocalState s)
    {
        var changed = Output != s.Output || (s.Source != null && Source != s.Source);
        if (s.Source != null) Source = s.Source;
        if (s.Output != null) Output = s.Output;
        if (s.Duration > 0) Duration = s.Duration;
        SetPosition(s.Position);
        NotePosition(s.Position);
        if (changed && Status != PlaybackStatus.Preparing) Changed?.Invoke();
    }

    /// <summary>Half the song or four minutes count as a play; parts skipped by dragging do not.</summary>
    private void NotePosition(double p)
    {
        if (lastPosition >= 0 && p > lastPosition && p - lastPosition <= MaximumStep) listened += p - lastPosition;
        lastPosition = p;
        if (counted || Current?.Local is not { } t || listened < (Duration > 0 ? Math.Min(Duration / 2, 240) : 240)) return;
        counted = true;
        PlayCounted?.Invoke(t);
    }

    private void LocalFailed(LocalState s)
    {
        engineActive = false;
        _ = local.StopAsync();
        if (s.Error == EngineError.DeviceInUse && now() < contestedUntil && Current?.Local is { } file) { _ = TryAgain(file, generation); return; }
        var reason = EngineText.Describe(s.Error, s.HResult);
        // Another source for the same song keeps the music going.
        if (Current is { Stream.IsStreamable: true } item && s.Error == EngineError.File)
        {
            queue[Index] = item.With(PlaybackRoute.AppleMusic, null);
            var index = Index;
            var keep = CurrentSource;
            CurrentSource = i => i;
            Start(index);
            CurrentSource = keep;
            Message = L.T("本地播放失敗，改用 Apple Music：{0}", reason);
        }
        else Reset(reason);
        Changed?.Invoke();
    }

    private async Task TryAgain(LibraryTrack file, int token)
    {
        Log.Write("The DAC is taken again right after Apple Music gave it back");
        Status = PlaybackStatus.Preparing;
        ignoreStreamUntil = now() + StreamSettleTime;
        Changed?.Invoke();
        await stream.ReleaseAsync(false);
        if (generation == token) StartEngine(file, position);
    }

    private void SetPaused(bool paused)
    {
        if (Current == null) return;
        SetPosition(Elapsed);
        Status = paused ? PlaybackStatus.Paused : PlaybackStatus.Playing;
        ignoreStreamUntil = now() + StreamSettleTime;
        if (Current.Route == PlaybackRoute.Local)
        {
            if (paused) { Abandon(); pausedAt = now(); local.Pause(); }
            else if (released && stream.HoldsDevice) _ = ResumeAfterStream(generation);
            else { released = false; local.Resume(); }
        }
        else if (paused) _ = stream.PauseAsync();
        else _ = stream.ResumeAsync();
        Changed?.Invoke();
    }

    private async Task ResumeAfterStream(int token)
    {
        await stream.ReleaseAsync(false);
        if (generation != token || Status != PlaybackStatus.Playing) return;
        (released, contestedUntil) = (false, now() + ContestTime);
        local.Resume();
    }

    private void Advance()
    {
        if (repeat == RepeatMode.One) Start(Index, true);
        else if (Index + 1 < queue.Count) Start(Index + 1, true);
        else if (repeat == RepeatMode.All && queue.Count > 0) Start(0, true);
        else EndQueue();
        Changed?.Invoke();
    }

    private void EndQueue()
    {
        var finished = Current;
        var list = queue.ToList();
        var wasStream = finished?.Route == PlaybackRoute.AppleMusic;
        if (wasStream && !FollowsAutoplay()) _ = stream.PlaysOut ? stream.ReleaseAsync(true) : stream.PauseAsync();
        Reset(null);
        queue.Clear();
        if (wasStream) autoplayWatch = (now() + AutoplayWatchTime, list, stream.Current?.Key);
    }

    private void Reset(string? message)
    {
        Renew();
        if (engineActive) { engineActive = false; _ = local.StopAsync(); }
        streamActive = false;
        Status = PlaybackStatus.Idle;
        Index = -1;
        queue.RemoveAll(i => i.IsFollowed);
        Source = null;
        Output = null;
        Duration = 0;
        SetPosition(0);
        autoplayWatch = null;
        skipsAutoplay = false;
        Message = message;
    }

    // MARK: Apple Music

    private bool HasNext => repeat != RepeatMode.Off || Index + 1 < queue.Count;

    /// <summary>The next song of the queue when Apple Music will come to it by itself. Then it is left alone, and the two join as on the album.</summary>
    private QueueItem? RunsOnTo() => wrongTurns < MaximumWrongTurns && repeat != RepeatMode.One && Current is { IsAutoplay: false } c && Following() is { Route: PlaybackRoute.AppleMusic, Stream: not null } n && stream.Continues(c, n) ? n : null;

    private void TickStream()
    {
        if (Status == PlaybackStatus.Preparing || Current is not { } item) return;
        var s = stream.Current;
        var settled = now() >= ignoreStreamUntil;
        if (s == null)
        {
            if (settled && now() - streamStartedAt > StreamStartGrace) { Reset(L.T("Apple Music 已停止播放")); Changed?.Invoke(); }
            return;
        }
        var isOurs = item.IsAutoplay ? autoplayKey == s.Key : item.Stream != null && s.Matches(item.Stream);
        if (!isOurs)
        {
            if (!settled || (!streamConfirmed && now() - streamStartedAt < StreamStartGrace)) return;
            var nearEnd = item.ListedDuration <= 0 || runsOnSince > 0 || Elapsed >= item.ListedDuration - EndMargin;
            var next = nearEnd ? RunsOnTo() : null;
            // The length still belongs to the song before for a moment.
            if (next != null && (s with { Duration = 0 }).Matches(next.Stream!))
            {
                Select(queue.IndexOf(next));
                SetPosition(s.Position);
                (streamConfirmed, streamStartedAt) = (true, now());
                Status = s.IsPlaying ? PlaybackStatus.Playing : PlaybackStatus.Paused;
                Changed?.Invoke();
                return;
            }
            // Before a song, and after a jump, Apple Music shows a title of its own for a moment, without an artist. At the end it means the next song.
            if ((s.IsVague && item.ListedDuration <= 0) || next != null || !nearEnd)
            {
                if (strangeSince == 0) strangeSince = now();
                if (now() - strangeSince < StrangeGrace) return;
            }
            var strangeAfter = strangeSince - streamStartedAt;
            strangeSince = 0;
            if (next != null) wrongTurns++;
            if (skipsAutoplay || (nearEnd && !HasNext && FollowsAutoplay())) FollowAutoplay(s, queue);
            else if (nearEnd) { streamActive = false; Advance(); }
            // The user picked another song there. The queue stays, to be taken up again.
            else if ((item.IsAutoplay || strangeAfter >= SkippedWithin) && !s.IsVague && FollowsMusic?.Invoke() == true) Adopt(s);
            else if (!item.IsAutoplay && strangeAfter < SkippedWithin)
            {
                Log.Write($"Apple Music skipped the song after {strangeAfter:0.0} s: {(item.Stream is { } x ? s.Difference(x) : "")}");
                StreamFailed(new(L.T("Apple Music 跳過了這首歌。如果它的設定開著杜比全景聲，請把它關掉")));
                // Otherwise it goes on from song to song.
                if (Status == PlaybackStatus.Idle) _ = stream.PauseAsync();
            }
            else
            {
                Log.Write($"Apple Music plays something else at {Elapsed:0.0} of {item.ListedDuration:0.0} s: {(item.Stream is { } e ? s.Difference(e) : "autoplay")}");
                Reset(L.T("Apple Music 正在播放其他歌曲"));
                Changed?.Invoke();
            }
            return;
        }

        strangeSince = 0;
        if (s.IsPlaying) streamConfirmed = true;
        if (s.IsPlaying && now() - streamStartedAt > SkippedWithin + StrangeGrace) streamFailures = 0;
        // The place of the next song can come before its title.
        var isBack = runsOnSince > 0 && s.Position < item.ListedDuration - EndMargin;
        if (!isBack) SetPosition(s.Position);
        if (s.Duration > 0 && item.ListedDuration <= 0) Duration = s.Duration;
        if (settled && !streamConfirmed && Status == PlaybackStatus.Playing)
        {
            // It was told to play, and has stopped again before it was ever seen playing here.
            Log.Write($"Apple Music is paused {now() - streamStartedAt:0.0} s after the start");
            if (streamReminded) { StreamFailed(new(L.T("Apple Music 沒有開始播放"))); return; }
            streamReminded = true;
            ignoreStreamUntil = now() + StreamSettleTime;
            _ = stream.ResumeAsync();
        }
        if (settled && streamConfirmed)
        {
            var status = s.IsPlaying ? PlaybackStatus.Playing : PlaybackStatus.Paused;
            if (!s.IsPlaying && Elapsed >= item.ListedDuration - 1 && item.ListedDuration > 0) { streamActive = false; Advance(); return; }
            if (status != Status) { Status = status; Changed?.Invoke(); }
        }
        // The song of the queue takes a moment to start, so ask a little before the end or one hears what Apple Music would play next.
        if (Status == PlaybackStatus.Playing && streamConfirmed && item.ListedDuration > 0)
        {
            var remaining = item.ListedDuration - Elapsed;
            // A file starts at once, so that song may play out: until Apple Music goes on, where the end is still heard then.
            if (remaining > 0.05) overSince = 0; else if (overSince == 0) overSince = now();
            var isOver = stream.PlaysOut ? overSince > 0 && now() - overSince > OverdueEnd : remaining <= PauseLead;
            PrepareNext(remaining);
            if (stream.PlaysOut && !streamAnnounced && remaining <= AnnounceLead && (HasNext ? RunsOnTo() == null : !FollowsAutoplay()))
            {
                streamAnnounced = true;
                _ = stream.AnnounceAsync();
            }
            if (runsOnSince > 0 || (HasNext && remaining <= PlayLead && RunsOnTo() != null))
            {
                if (runsOnSince == 0) runsOnSince = now();
                if (!isBack) returnedSince = 0; else if (returnedSince == 0) returnedSince = now();
                // Still the same song, or the same one from its beginning: Apple Music repeats it or has stopped.
                if (now() - runsOnSince > RunOnGrace || (isBack && now() - returnedSince > StrangeGrace)) { wrongTurns++; Advance(); }
            }
            else if (HasNext && (Following() is { Route: PlaybackRoute.Local } ? isOver : remaining <= PlayLead)) Advance();
            else if (!HasNext && !FollowsAutoplay() && isOver) { EndQueue(); Changed?.Invoke(); }
        }
    }

    private string? autoplayKey;

    private void FollowAutoplay(StreamNowPlaying s, List<QueueItem> before)
    {
        var list = before.Where(i => !i.IsAutoplay).ToList();
        Renew();
        autoplayWatch = null;
        skipsAutoplay = false;
        queue.Clear();
        queue.AddRange(list);
        queue.Add(new() { Title = s.Title, Artist = s.Artist.Split(" — ")[0], Album = s.Album, ListedDuration = s.Duration, Route = PlaybackRoute.AppleMusic, IsAutoplay = true });
        Select(queue.Count - 1);
        autoplayKey = s.Key;
        SetPosition(s.Position);
        (streamActive, streamConfirmed, streamStartedAt) = (true, true, now());
        Status = s.IsPlaying ? PlaybackStatus.Playing : PlaybackStatus.Paused;
        Changed?.Invoke();
    }

    private void WatchAutoplay()
    {
        var watch = autoplayWatch!.Value;
        if (now() >= watch.Until || Status != PlaybackStatus.Idle) { autoplayWatch = null; return; }
        if (stream.Current is not { IsPlaying: true } s || s.Key == watch.Finished) return;
        if (FollowsAutoplay()) FollowAutoplay(s, watch.Queue);
        else _ = stream.PauseAsync();
    }

    // MARK: Following Apple Music

    private static string KeyOf(StreamNowPlaying s) => s.Key + "\n" + s.Album;
    private static string OtherSong => L.T("Apple Music 正在播放其他歌曲");
    private void Block() => blocked = stream.Current is { } s ? KeyOf(s) : null;

    /// <summary>The same song has been shown long enough to be believed.</summary>
    private bool IsSteady(StreamNowPlaying s)
    {
        var key = KeyOf(s);
        if (candidate != key) (candidate, candidateSince) = (key, now());
        return now() - candidateSince >= (s.IsVague ? VagueSettle : FollowSettle);
    }

    /// <summary>Nothing plays here. What Apple Music plays is shown, and only shown.</summary>
    private void WatchMusic()
    {
        if (FollowsMusic == null || Status != PlaybackStatus.Idle || withdrawing > 0 || now() < ignoreStreamUntil) return;
        var s = stream.Current;
        if (s is not { IsPlaying: true })
        {
            (blocked, candidate) = (null, null);
            if (Message == OtherSong) { Message = null; Changed?.Invoke(); }
            return;
        }
        if (KeyOf(s) == blocked) return;
        if (!FollowsMusic())
        {
            if (Message == null) { Message = OtherSong; Changed?.Invoke(); }
        }
        else if (IsSteady(s)) Adopt(s);
    }

    private void Adopt(StreamNowPlaying s)
    {
        var item = Describe(s);
        var replaces = Current?.IsFollowed == true;
        Renew();
        autoplayWatch = null;
        skipsAutoplay = false;
        // Songs queued here while following keep their place behind it.
        if (replaces) queue[Index] = item;
        else
        {
            queue.RemoveAll(i => i.IsAutoplay);
            queue.Add(item);
        }
        Select(replaces ? Index : queue.Count - 1);
        Output = null;
        SetPosition(s.Position);
        if (s.Duration > 0) Duration = s.Duration;
        (streamActive, streamConfirmed, streamStartedAt) = (true, true, now());
        (followedKey, candidate, stoppedSince) = (KeyOf(s), null, 0);
        Status = s.IsPlaying ? PlaybackStatus.Playing : PlaybackStatus.Paused;
        Changed?.Invoke();
    }

    /// <summary>Lets go without touching Apple Music.</summary>
    private void Release(string? message)
    {
        streamActive = false;
        Reset(message);
        Changed?.Invoke();
    }

    private void TickFollowed()
    {
        var s = stream.Current;
        var settled = now() >= ignoreStreamUntil;
        if (FollowsMusic?.Invoke() != true) { Release(Status == PlaybackStatus.Playing ? OtherSong : null); return; }
        if (s == null) { if (settled) Release(null); return; }
        var hasQueued = Index + 1 < queue.Count;
        var nearEnd = Duration > 0 && Elapsed >= Duration - EndMargin;
        if (KeyOf(s) != followedKey)
        {
            if (!settled || !IsSteady(s)) return;
            // What was queued here comes after this song; otherwise Apple Music's choice is shown.
            if (hasQueued && nearEnd) Start(Index + 1, true);
            else Adopt(s);
            return;
        }
        candidate = null;
        if (s.IsStopped)
        {
            // Choosing another song there stops first, so the bar does not go blank at once.
            if (!settled) return;
            if (stoppedSince == 0) stoppedSince = now();
            if (hasQueued && nearEnd) Start(Index + 1, true);
            else if (now() - stoppedSince >= StreamSettleTime) Release(null);
            else if (Status != PlaybackStatus.Paused) { Status = PlaybackStatus.Paused; Changed?.Invoke(); }
            return;
        }
        stoppedSince = 0;
        SetPosition(s.Position);
        if (s.Duration > 0) Duration = s.Duration;
        if (!settled) return;
        if (hasQueued && !s.IsPlaying && Duration > 0 && s.Position >= Duration - 1) { Start(Index + 1, true); return; }
        var status = s.IsPlaying ? PlaybackStatus.Playing : PlaybackStatus.Paused;
        if (status != Status) { Status = status; Changed?.Invoke(); }
        if (!hasQueued || !s.IsPlaying || Duration <= 0) return;
        var remaining = Duration - Elapsed;
        if (remaining > 0.05) overSince = 0; else if (overSince == 0) overSince = now();
        var isOver = stream.PlaysOut ? overSince > 0 && now() - overSince > OverdueEnd : remaining <= PauseLead;
        PrepareNext(remaining);
        if (Following() is { Route: PlaybackRoute.Local } ? isOver : remaining <= PlayLead) Start(Index + 1, true);
    }

    /// <summary>Someone pressed play in Apple Music while a file is playing here: it gets the DAC.</summary>
    public void StreamStartedByUser()
    {
        if (!engineActive || handover != null || withdrawing > 0 || now() < ignoreStreamUntil || Status == PlaybackStatus.Preparing) return;
        Reset(L.T("已交還給 Apple Music"));
        Changed?.Invoke();
    }
}

public static class EngineText
{
    public static string Describe(EngineError e, int hresult) => e switch
    {
        EngineError.File => L.T("無法讀取這個檔案"),
        EngineError.NoDevice => L.T("找不到輸出裝置"),
        EngineError.DeviceInUse => L.T("輸出裝置正被其他程式獨佔"),
        EngineError.ExclusiveDenied => L.T("Windows 不允許獨佔這個裝置，請在音效裝置的「進階」設定允許應用程式獨佔控制"),
        EngineError.Format => L.T("這台 DAC 不支援這個檔案的規格"),
        EngineError.DeviceLost => L.T("輸出裝置已中斷連線"),
        _ => L.T("音訊輸出發生錯誤（0x{0}）", hresult.ToString("X8")),
    };
}
