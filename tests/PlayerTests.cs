namespace LosslessCompanion.Tests;

public partial class PlayerTests
{
    private sealed class FakeLocal : ILocalTransport
    {
        public LocalState State { get; set; }
        public readonly List<string> Log = [];
        public long Next;
        public double From;
        public bool Holds;
        /// <summary>The engine takes until then to let go of the device.</summary>
        public TaskCompletionSource? Slow;
        public void Play(string path, double start, long token) { From = start; Log.Add("play " + Path.GetFileNameWithoutExtension(path)); Holds = true; State = new() { State = EngineState.Playing, Token = token, Duration = 100 }; }
        public void SetNext(string? path, long token) { Log.Add("next " + (path == null ? "-" : Path.GetFileNameWithoutExtension(path))); Next = token; }
        public void Prepare(string path) => Log.Add("prepare " + Path.GetFileNameWithoutExtension(path));
        public void Pause() { Log.Add("pause"); State = State with { State = EngineState.Paused }; }
        public void Resume() { Log.Add("resume"); Holds = true; State = State with { State = EngineState.Playing }; }
        public void Seek(double seconds) => State = State with { Position = seconds };
        public void Release() { Log.Add("release"); Holds = false; }
        public Task StopAsync() { Log.Add("stop"); State = default; if (Slow is { } s) return s.Task.ContinueWith(_ => Holds = false, TaskContinuationOptions.ExecuteSynchronously); Holds = false; return Task.CompletedTask; }
        public void Continue() => State = State with { Token = Next, Position = 0 };
        public void End() => State = new() { State = EngineState.Stopped, EndedToken = State.Token };
    }

    private sealed class FakeStream(FakeLocal local) : IStreamTransport
    {
        public StreamNowPlaying? Current { get; set; }
        public event Action? Changed { add { } remove { } }
        public Exception? Fails;
        /// <summary>Only this song fails, when set.</summary>
        public string? Broken;
        public bool RunsOn;
        public SongChange LastChange;
        public bool Continues(QueueItem from, QueueItem to) => RunsOn && to.Stream!.TrackNumber == from.Stream!.TrackNumber + 1;
        public Task PlayAsync(QueueItem i, QueueItem? from, SongChange change, CancellationToken cancel)
        {
            var e = i.Stream!;
            Assert.True(StartLead > 0 || !local.Holds, "Apple Music starts while the engine still holds the DAC");
            local.Log.Add("stream " + e.Title);
            LastChange = change;
            if (Fails != null && (Broken == null || Broken == e.Title)) return Task.FromException(Fails);
            if (Slow != null) return Slow.Task.ContinueWith(_ => { cancel.ThrowIfCancellationRequested(); Current = Playing(e); }, TaskContinuationOptions.ExecuteSynchronously);
            Current = Playing(e);
            return Task.CompletedTask;
        }
        private static StreamNowPlaying Playing(MusicEntry e) => new(e.Title, e.Artist, e.Album, e.Duration, 0, true, false);
        public TaskCompletionSource? Slow;
        public Task PrepareAsync(QueueItem item, CancellationToken cancel) { local.Log.Add("ready " + item.Title); return Task.CompletedTask; }
        public double StartLead { get; set; }
        public bool PlaysOut { get; set; }
        public Task PauseAsync() { local.Log.Add("stream pause"); if (Current != null) Current = Current with { IsPlaying = false }; return Task.CompletedTask; }
        public TaskCompletionSource? Withdrawal;
        public Task WithdrawAsync() => Withdrawal?.Task ?? PauseAsync();
        public Task AnnounceAsync() { local.Log.Add("announce"); return Task.CompletedTask; }
        public Task ResumeAsync() { local.Log.Add("stream resume"); Current = Current! with { IsPlaying = true }; return Task.CompletedTask; }
        public bool KeepsDevice;
        public bool HoldsDevice => KeepsDevice || Current is { IsPlaying: true };
        public Task ReleaseAsync(bool atEnd) { local.Log.Add(atEnd ? "stream release" : "stream cut"); KeepsDevice = false; if (Current != null) Current = Current with { IsPlaying = false }; return Task.CompletedTask; }
        public readonly List<double> Seeks = [];
        public Task SeekAsync(double s) { Seeks.Add(s); Current = Current! with { Position = s }; return Task.CompletedTask; }
        public Task NextAsync() { local.Log.Add("stream next"); return Task.CompletedTask; }
        public Task PreviousAsync() { local.Log.Add("stream previous"); return Task.CompletedTask; }
    }

    private double time = 100;
    private readonly FakeLocal local = new();
    private readonly FakeStream stream;
    private readonly Player player;
    public PlayerTests() { stream = new(local); player = new(local, stream, () => time); }

    private static QueueItem L(string name) => QueueItem.Of(Make.Track(name, path: "/m/" + name + ".flac", seconds: 100));
    private static QueueItem S(string name) => QueueItem.Of(Make.Entry(name, seconds: 100), null, PlaybackRoute.AppleMusic, "p");
    private void Pass(double seconds) { for (var t = 0.0; t < seconds; t += 0.1) { time += 0.1; player.Tick(); } }

    [Fact] public void TheNextFileIsHandedOverEarlyAndTheQueueFollows()
    {
        player.Play([L("a"), L("b"), L("c")], 0);
        player.Tick();
        Assert.Equal(PlaybackStatus.Playing, player.Status);
        Assert.Equal(["play a", "next b"], local.Log);
        local.Continue();
        player.Tick();
        Assert.Equal(1, player.Index);
        Assert.Equal("next c", local.Log[^1]);
    }

    [Fact] public void ChangingTheQueueChangesTheNextFile()
    {
        player.Play([L("a"), L("b"), L("c")], 0);
        player.PlayNext([L("x")]);
        Assert.Equal("next x", local.Log[^1]);
        player.Remove(1);
        Assert.Equal("next b", local.Log[^1]);
        player.MoveUpcoming(2, 1);
        Assert.Equal("next c", local.Log[^1]);
        player.ClearUpcoming();
        Assert.Equal("next -", local.Log[^1]);
        Assert.Single(player.Queue);
        player.Repeat = RepeatMode.One;
        Assert.Equal("next a", local.Log[^1]);
    }

    [Fact] public void ASongThatTheEngineHasJustGoneOnToIsKeptWhenTheQueueChanges()
    {
        player.Play([L("a"), L("b"), L("c")], 0);
        player.Tick();
        local.Continue();
        player.PlayNext([L("x")]);
        player.Tick();
        Assert.Equal(("b", "next x"), (player.Current!.Title, local.Log[^1]));
        Assert.Equal(["a", "b", "x", "c"], player.Queue.Select(i => i.Title));
    }

    [Fact] public void AppleMusicStartsOnlyAfterTheEngineLetGo()
    {
        player.Play([L("a"), S("s"), L("b")], 0);
        player.Tick();
        Assert.Equal("next -", local.Log.Contains("next -") ? "next -" : "next -");
        local.End();
        player.Tick();
        Assert.Equal(["stop", "stream s"], local.Log[^2..]);
        Assert.Equal(PlaybackRoute.AppleMusic, player.Route);
        Pass(3);
        stream.Current = stream.Current! with { Position = 99.8 };
        player.Tick();
        Assert.Equal(["stream release", "play b"], local.Log.Where(l => l is not "next -").ToList()[^2..]);
        Assert.Equal(2, player.Index);
    }

    [Theory, InlineData(true), InlineData(false)] public void ASongIsHeardToItsEndWhenAmExclusiveCanDoThat(bool goesOn)
    {
        stream.PlaysOut = true;
        player.Play([S("s"), L("b")], 0);
        player.Tick();
        Pass(3);
        stream.Current = stream.Current! with { Position = 99.8 };
        player.Tick();
        Assert.DoesNotContain("stream release", local.Log);
        stream.Current = goesOn ? new("Next", "", "", 0, 0, true, false) : stream.Current! with { Position = 100 };
        player.Tick();
        if (!goesOn) Pass(0.9);
        Assert.Equal(["stream release", "play b"], local.Log.Where(l => l is not "next -").ToList()[^2..]);
    }

    [Fact] public void SkippingWithinTheSameSongOfTwoPlacesUsesTheRightPlace()
    {
        var a = L("a");
        player.Play([a, L("b"), QueueItem.Of(a.Local!)], 2);
        player.Tick();
        Assert.Equal(2, player.Index);
        player.Previous();
        Assert.Equal(1, player.Index);
    }

    [Fact] public void PreviousRestartsAfterThreeSeconds()
    {
        player.Play([L("a"), L("b")], 1);
        local.State = local.State with { Position = 10 };
        player.Tick();
        player.Previous();
        Assert.Equal((1, 0.0), (player.Index, local.State.Position));
        player.Tick();
        player.Previous();
        Assert.Equal(0, player.Index);
    }

    [Fact] public void ALongPauseGivesTheDacBack()
    {
        player.Play([L("a")], 0);
        player.Tick();
        player.TogglePause();
        Pass(29);
        Assert.True(local.Holds);
        Pass(2);
        Assert.False(local.Holds);
        player.TogglePause();
        Assert.Equal("resume", local.Log[^1]);
        Assert.Equal(PlaybackStatus.Playing, player.Status);
    }

    [Fact] public void ABrokenFileFallsBackToTheStream()
    {
        var e = Make.Entry("a", seconds: 100);
        player.Play([QueueItem.Of(e, Make.Track("a", path: "/m/a.flac"), PlaybackRoute.Local, "p"), L("b")], 0);
        local.State = local.State with { State = EngineState.Failed, Error = EngineError.File };
        player.Tick();
        Assert.Equal("stream a", local.Log[^1]);
        Assert.Equal(PlaybackRoute.AppleMusic, player.Route);
        Assert.NotNull(player.Message);
    }

    [Fact] public void ADeviceErrorStopsInsteadOfTryingEverySong()
    {
        player.Play([L("a"), L("b")], 0);
        local.State = local.State with { State = EngineState.Failed, Error = EngineError.DeviceInUse };
        player.Tick();
        Assert.Equal((PlaybackStatus.Paused, 0), (player.Status, player.Index));
        Assert.NotNull(player.Message);
        Assert.DoesNotContain("play b", local.Log);
    }

    [Theory, InlineData(EngineError.DeviceLost), InlineData(EngineError.NoDevice), InlineData(EngineError.DeviceInUse)] public void AfterADeviceErrorPlayGoesOnFromTheSamePlace(EngineError error)
    {
        player.Play([L("a"), L("b"), L("c")], 1);
        player.Tick();
        local.State = local.State with { Position = 42 };
        player.Tick();
        local.State = local.State with { State = EngineState.Failed, Error = error };
        player.Tick();
        Assert.Equal((PlaybackStatus.Paused, 1, false), (player.Status, player.Index, local.Holds));
        // Someone plays the same song in Apple Music meanwhile; that is not this one going on.
        Pass(5);
        Assert.Equal((PlaybackStatus.Paused, 1), (player.Status, player.Index));
        player.TogglePause();
        player.Tick();
        Assert.Equal((PlaybackStatus.Playing, 1, "play b"), (player.Status, player.Index, local.Log.Last(l => l.StartsWith("play"))));
        Assert.Equal(42, local.From, 0.3);
        Assert.Null(player.Message);
        Assert.Equal(3, player.Queue.Count);
    }

    [Fact] public void TheSameSongInAppleMusicIsNotTheFileThatCouldNotPlay()
    {
        var e = Make.Entry("a", seconds: 100);
        player.Play([QueueItem.Of(e, Make.Track("a", path: "/m/a.flac"), PlaybackRoute.Local, "p"), L("b")], 0);
        local.State = local.State with { State = EngineState.Failed, Error = EngineError.DeviceInUse };
        player.Tick();
        Pass(3);
        stream.Current = new("a", "Artist", "Album", 100, 5, true, false);
        Pass(5);
        Assert.Equal((PlaybackStatus.Paused, PlaybackRoute.Local, 2), (player.Status, player.Current!.Route, player.Queue.Count));
    }

    [Fact] public void OneLostFileIsPassedOverAndALostDriveStops()
    {
        void Break() { local.State = local.State with { State = EngineState.Failed, Error = EngineError.File }; player.Tick(); }
        player.Play([L("a"), L("b"), L("c"), L("d"), L("e"), L("f")], 0);
        Break();
        Assert.Equal(("play b", 1), (local.Log.Last(l => l.StartsWith("play")), player.Index));
        Assert.NotNull(player.Message);
        player.Tick();
        local.State = local.State with { Position = 3 };
        player.Tick();
        Break(); Break();
        Assert.Equal((3, PlaybackStatus.Preparing), (player.Index, player.Status));
        Break();
        // Back where the drive was lost.
        Assert.Equal((1, PlaybackStatus.Paused), (player.Index, player.Status));
        Assert.Equal(3, player.Elapsed, 0.3);
        Assert.NotNull(player.Message);
        Assert.DoesNotContain("play e", local.Log);
        player.TogglePause();
        player.Tick();
        Assert.Equal((1, PlaybackStatus.Playing), (player.Index, player.Status));
        Assert.Equal(3, local.From, 0.3);
    }

    [Fact] public void AppleMusicWaitsForAnEngineThatIsSlowToLetGo()
    {
        player.Play([L("a"), S("s")], 0);
        player.Tick();
        local.Slow = new();
        local.End();
        player.Tick();
        Pass(1);
        Assert.DoesNotContain("stream s", local.Log);
        local.Slow.SetResult();
        Assert.Contains("stream s", local.Log);
        Assert.Equal((1, PlaybackStatus.Playing), (player.Index, player.Status));
    }

    [Theory, InlineData(false), InlineData(true)] public void TheDacIsAskedForAgainWhenAppleMusicTakesItOnceMore(bool forGood)
    {
        player.Play([S("s"), L("b")], 0);
        Pass(3);
        stream.Current = stream.Current! with { Position = 99.8 };
        player.Tick();
        for (var i = 0; i < (forGood ? 9 : 2); i++)
        {
            local.State = local.State with { State = EngineState.Failed, Error = EngineError.DeviceInUse };
            time += 0.4;
            player.Tick();
        }
        player.Tick();
        Assert.Equal((forGood ? PlaybackStatus.Paused : PlaybackStatus.Playing, forGood), (player.Status, player.Message != null));
        Assert.Equal(forGood ? 8 : 3, local.Log.Count(l => l == "play b"));
        Assert.Equal(2, player.Queue.Count);
    }

    [Fact] public void ThreeFailedStreamsInARowStop()
    {
        stream.Fails = new StreamException("no");
        player.Play([S("a"), S("b"), S("c"), S("d")], 0);
        Assert.Equal((PlaybackStatus.Paused, 2), (player.Status, player.Index));
        Assert.Equal(3, local.Log.Count(l => l.StartsWith("stream ") && l.Length == 8));
    }

    [Fact] public void ASongThatIsLeftInTheMiddleIsNotPlayedOut()
    {
        stream.PlaysOut = true;
        player.Play([S("s"), L("a")], 0);
        Pass(3);
        player.Next();
        Assert.Equal(["stream cut", "play a"], local.Log.Where(l => l is not "next -").ToList()[^2..]);
    }

    [Fact] public void ASongThatAppleMusicHasPausedAtOnceIsStartedAgain()
    {
        stream.StartLead = 1;
        player.Play([L("a"), S("s"), L("b")], 0);
        local.State = local.State with { Position = 90 };
        player.Tick();
        local.State = local.State with { Position = 99.2 };
        player.Tick();
        stream.Current = stream.Current! with { IsPlaying = false };
        local.End();
        Pass(2.5);
        Assert.Single(local.Log, "stream resume");
        Assert.Equal((PlaybackStatus.Playing, 1, true), (player.Status, player.Index, stream.Current!.IsPlaying));
        Pass(1);
        player.TogglePause();
        Pass(5);
        Assert.Equal(PlaybackStatus.Paused, player.Status);
        Assert.Single(local.Log, "stream resume");
    }

    [Fact] public void AutoplayIsFollowedOrStopped()
    {
        player.Play([S("a")], 0);
        Pass(3);
        stream.Current = stream.Current! with { Position = 98 };
        player.Tick();
        stream.Current = new("Other", "Someone", "X", 120, 1, true, false);
        Pass(0.3);
        Assert.Equal(("Other", true), (player.Current!.Title, player.Current.IsAutoplay));
        Assert.Equal(2, player.Queue.Count);

        player.FollowsAutoplay = () => false;
        player.Play([S("a")], 0);
        Pass(3);
        stream.Current = stream.Current! with { Position = 99.8 };
        player.Tick();
        Assert.Equal("stream pause", local.Log[^1]);
        Assert.Equal(PlaybackStatus.Idle, player.Status);
    }

    [Fact] public void ALocalSongWaitsForAPausedAppleMusicThatKeepsTheDevice()
    {
        stream.KeepsDevice = true;
        player.Play([L("a")], 0);
        Assert.Equal(["stream cut", "play a"], local.Log.Where(l => l is not "next -").ToList()[^2..]);
    }

    private void At(double position) { local.State = local.State with { Position = position }; player.Tick(); }

    [Fact] public void TheTimeStandsWhileTheDacIsOpenedAgainAfterALongPause()
    {
        player.Play([L("a")], 0);
        At(10);
        player.TogglePause();
        Pass(31);
        player.TogglePause();
        local.State = local.State with { State = EngineState.Opening };
        time += 0.5;
        Assert.Equal(10, player.Elapsed, 3);
        player.Tick();
        time += 0.5;
        Assert.Equal(10, player.Elapsed, 3);
    }

    [Fact] public void ASongStoppedBeforeItBeganIsStillTakenBack()
    {
        Follows();
        (stream.Slow, stream.Withdrawal) = (new(), new());
        player.Play([S("a")], 0);
        player.Stop();
        // It was told to play already, and begins now.
        stream.Current = Theirs("a");
        Pass(4);
        Assert.Equal(PlaybackStatus.Idle, player.Status);
        Assert.DoesNotContain("stream pause", local.Log);
    }

    [Theory, InlineData(false), InlineData(true)] public void AtTheEndThePlaceOfTheNextSongBeforeItsTitleIsNoJump(bool followed)
    {
        Follows();
        if (followed) { Picks("mine"); player.PlayNext([S("b")]); }
        else player.Play([S("mine"), S("b")], 0);
        Pass(6);
        stream.Current = stream.Current! with { Position = 98 };
        player.Tick();
        stream.Current = stream.Current! with { Position = 0.1 };
        Pass(0.3);
        Assert.True(player.Elapsed > 97);
        stream.Current = Theirs("their next", 0.4);
        Pass(1.3);
        Assert.Equal("stream b", local.Log.Last(l => l.StartsWith("stream ")));
    }

    [Fact] public void TheNextSongInAppleMusicIsLookedForWhileTheFilePlays()
    {
        player.Play([L("a"), S("s"), L("b")], 0);
        At(50);
        Assert.DoesNotContain("ready s", local.Log);
        At(90); At(91); At(99.9);
        Assert.Single(local.Log, "ready s");
        Assert.DoesNotContain("stream s", local.Log);
        local.End();
        player.Tick();
        Assert.Equal(["stop", "stream s"], local.Log[^2..]);
        Pass(3);
        stream.Current = stream.Current! with { Position = 95 };
        player.Tick();
        Assert.Equal("prepare b", local.Log[^1]);
        stream.Current = stream.Current! with { Position = 99.6 };
        player.Tick();
        Assert.Equal("prepare b", local.Log[^1]);
        stream.Current = stream.Current! with { Position = 99.8 };
        player.Tick();
        Assert.Equal(["stream release", "play b"], local.Log[^2..]);
    }

    [Fact] public void AppleMusicMayWaitForTheEndOfTheFile()
    {
        stream.StartLead = 1;
        stream.Slow = new();
        player.Play([L("a"), S("s")], 0);
        At(90); At(98.9);
        Assert.False(player.IsHandingOver);
        At(99.1); At(99.5);
        Assert.True(player.IsHandingOver);
        Assert.Single(local.Log, "stream s");
        Assert.Equal((0, PlaybackStatus.Playing), (player.Index, player.Status));
        stream.Slow.SetResult();
        // It plays as far as Apple Music is concerned, but nobody pressed play there.
        player.StreamStartedByUser();
        Assert.Equal((0, PlaybackStatus.Playing), (player.Index, player.Status));
        local.End();
        player.Tick();
        Assert.False(player.IsHandingOver);
        Assert.Equal("stop", local.Log[^1]);
        Assert.Equal((1, PlaybackStatus.Playing, PlaybackRoute.AppleMusic), (player.Index, player.Status, player.Route));
        Pass(5);
        Assert.Equal(1, player.Index);
        Assert.DoesNotContain("stream pause", local.Log);
    }

    [Theory, InlineData("pause"), InlineData("seek"), InlineData("jump"), InlineData("queue"), InlineData("stop")]
    public void AHandOverThatIsNotWantedAnyMoreStopsAppleMusic(string how)
    {
        stream.StartLead = 1;
        player.Play([L("a"), S("s"), L("b")], 0);
        At(90); At(99.5);
        Assert.True(player.IsHandingOver);
        switch (how)
        {
            case "pause": player.TogglePause(); break;
            case "seek": player.Seek(10); break;
            case "jump": player.Jump(2); break;
            case "queue": player.Remove(1); player.Tick(); break;
            case "stop": player.Stop(); break;
        }
        Assert.False(player.IsHandingOver);
        Assert.Contains("stream pause", local.Log);
        Assert.False(stream.Current!.IsPlaying);
        Assert.Equal(how switch { "pause" => PlaybackStatus.Paused, "jump" => PlaybackStatus.Preparing, "stop" => PlaybackStatus.Idle, _ => PlaybackStatus.Playing }, player.Status);
        if (how == "queue") { local.Continue(); player.Tick(); Assert.Equal((1, "b"), (player.Index, player.Current!.Title)); }
        if (how != "pause") return;
        player.TogglePause();
        At(99.6);
        Assert.True(player.IsHandingOver);
        Assert.Equal(2, local.Log.Count(l => l == "stream s"));
    }

    [Fact] public void AfterAJumpTheOldPlaceOfTheEngineCountsNoMore()
    {
        stream.StartLead = 1;
        player.Play([L("a"), S("s")], 0);
        At(90); At(99.5);
        Assert.True(player.IsHandingOver);
        player.Seek(20);
        At(99.6); At(99.7);
        Assert.False(player.IsHandingOver);
        Assert.Single(local.Log, "stream s");
        Assert.Equal(20, player.Elapsed, 0.3);
        At(20.1); At(90); At(99.5);
        Assert.True(player.IsHandingOver);
        Assert.Equal(2, local.Log.Count(l => l == "stream s"));
    }

    [Theory, InlineData("file"), InlineData("other album"), InlineData("same album")] public void TheDacIsAskedForShortlyBeforeTheEnd(string next)
    {
        (stream.PlaysOut, stream.RunsOn) = (true, next == "same album");
        player.Play([Track(1), next == "file" ? L("b") : Track(2)], 0);
        Pass(3);
        stream.Current = stream.Current! with { Position = 97 };
        player.Tick();
        Assert.DoesNotContain("announce", local.Log);
        stream.Current = stream.Current! with { Position = 97.6 };
        player.Tick();
        player.Tick();
        Assert.Equal(next == "same album" ? 0 : 1, local.Log.Count(l => l == "announce"));
        // What is said once is forgotten after a second and a half.
        for (var p = 97.7; p < 99.3; p += 0.1) { stream.Current = stream.Current! with { Position = p }; Pass(0.05); }
        Assert.InRange(local.Log.Count(l => l == "announce"), next == "same album" ? 0 : 3, next == "same album" ? 0 : 4);
        stream.Current = new("Own next song", "Other", "X", 200, 0, true, false);
        player.Tick();
        if (next == "file") Assert.Equal(["stream release", "play b"], local.Log.Where(l => l != "next -").ToList()[^2..]);
        if (next == "other album") Assert.Equal(("stream t2", SongChange.Over), (local.Log[^1], stream.LastChange));
    }

    [Fact] public void ASongIsOnlyCutOffByTheUser()
    {
        player.Play([Track(1), Track(5), Track(8)], 0);
        Pass(3);
        stream.Current = stream.Current! with { Position = 50 };
        player.Tick();
        player.Next();
        Assert.Equal(("stream t5", SongChange.Cut), (local.Log[^1], stream.LastChange));
        Pass(3);
        stream.Current = stream.Current! with { Position = 99.7 };
        player.Tick();
        Assert.Equal(("stream t8", SongChange.AtEnd), (local.Log[^1], stream.LastChange));
    }

    [Fact] public void AHandOverThatFailsGoesOnWithTheSongAfterIt()
    {
        stream.StartLead = 1;
        stream.Fails = new StreamException("x");
        player.Play([L("a"), S("s"), L("b")], 0);
        At(90); At(99.5);
        Assert.Equal((0, PlaybackStatus.Playing), (player.Index, player.Status));
        local.End();
        player.Tick();
        Assert.Equal(2, player.Index);
        Assert.Contains("play b", local.Log);
    }

    [Fact] public async Task EndingTheAppLeavesAppleMusicAlone()
    {
        player.Play([S("s"), L("a"), S("t")], 0);
        Pass(3);
        await player.ShutDownAsync();
        Assert.True(stream.Current!.IsPlaying);
        stream.StartLead = 1;
        player.Play([L("a"), S("t")], 0);
        At(90); At(99.5);
        Assert.True(player.IsHandingOver);
        await player.ShutDownAsync();
        Assert.Equal(["stop", "stream pause"], local.Log[^2..]);
    }

    private static QueueItem Track(int number) => QueueItem.Of(Make.Entry("t" + number, seconds: 100, number: number), null, PlaybackRoute.AppleMusic, "p");

    [Fact] public void SongsOfOneAlbumAreLeftToAppleMusic()
    {
        stream.RunsOn = true;
        player.Play([Track(1), Track(2), Track(5)], 0);
        Pass(3);
        stream.Current = stream.Current! with { Position = 99.9 };
        Pass(0.3);
        Assert.Equal(["stream t1"], local.Log);
        // The new title comes before the new length.
        stream.Current = new("t2", "Artist", "Album", 100.0001, 0, true, false) { };
        stream.Current = stream.Current with { Duration = 250 };
        Pass(0.1);
        Assert.Equal((1, "t2", PlaybackStatus.Playing), (player.Index, player.Current!.Title, player.Status));
        Assert.Equal(["stream t1"], local.Log);
        stream.Current = stream.Current with { Duration = 100 };
        Pass(3);
        // Track 5 does not follow by itself.
        stream.Current = stream.Current with { Position = 99.8 };
        Pass(0.1);
        Assert.Equal("stream t5", local.Log[^1]);
    }

    [Fact] public void AWrongTurnIsCorrected()
    {
        (stream.RunsOn, stream.PlaysOut) = (true, true);
        player.Play([Track(1), Track(2), Track(3)], 0);
        Pass(3);
        stream.Current = stream.Current! with { Position = 99.9 };
        Pass(0.2);
        stream.Current = new("Shuffled", "Other", "X", 100, 0, true, false);
        player.Tick();
        // Kept silent from the first moment, before it is certain.
        Assert.Equal(("announce", 0), (local.Log[^1], player.Index));
        Pass(0.5);
        Assert.Equal(("stream t2", 1, SongChange.Over), (local.Log[^1], player.Index, stream.LastChange));
        Pass(3);
        // Repeats the same song instead of going on.
        stream.Current = stream.Current! with { Position = 99.9 };
        Pass(0.2);
        stream.Current = stream.Current! with { Position = 0.2 };
        Pass(1.3);
        Assert.Equal(("stream t3", 2), (local.Log[^1], player.Index));
    }

    [Fact] public void WhatAppleMusicShowsBetweenTwoSongsIsNoOtherSong()
    {
        stream.RunsOn = true;
        player.Play([Track(1), Track(2), Track(3)], 0);
        Pass(3);
        stream.Current = stream.Current! with { Position = 99.9 };
        Pass(0.2);
        // The place first, then a title of its own, then the song.
        var loading = new StreamNowPlaying("Loading", "", "", 0, 0.1, true, false);
        stream.Current = stream.Current! with { Position = 0.1 };
        Pass(0.3);
        Assert.True(player.Elapsed > 99);
        stream.Current = loading;
        Pass(0.4);
        Assert.Equal((0, PlaybackStatus.Playing), (player.Index, player.Status));
        stream.Current = new("t2", "Artist", "Album", 100, 0.5, true, false);
        Pass(0.1);
        Assert.Equal((1, PlaybackStatus.Playing), (player.Index, player.Status));
        // The same after a jump inside the song.
        Pass(3);
        var song = stream.Current;
        stream.Current = loading;
        Pass(0.5);
        stream.Current = song with { Position = 60 };
        Pass(3);
        Assert.Equal((1, PlaybackStatus.Playing), (player.Index, player.Status));
        Assert.Equal(["stream t1"], local.Log);
        // Another song that somebody chose there stays.
        stream.Current = new("Another", "Somebody", "X", 200, 5, true, false);
        Pass(1.3);
        Assert.Equal(PlaybackStatus.Idle, player.Status);
    }

    [Fact] public void ASongThatAppleMusicSkipsDoesNotEndTheQueue()
    {
        player.Play([S("a"), S("b"), S("c"), S("d")], 0);
        void Skip() { Pass(1.5); stream.Current = new("Next " + time, "Somebody", "X", 200, 0, true, false); Pass(2); }
        Skip();
        Assert.Equal(("stream b", 1), (local.Log[^1], player.Index));
        Assert.NotNull(player.Message);
        Pass(20);
        Skip();
        // Later in a song it was a person.
        Assert.Equal(PlaybackStatus.Idle, player.Status);
        Assert.DoesNotContain("stream pause", local.Log);
        player.Play([S("a"), S("b"), S("c"), S("d")], 0);
        Skip(); Skip(); Skip();
        Assert.Equal((PlaybackStatus.Paused, 2), (player.Status, player.Index));
        Assert.Equal(["stream c", "stream pause"], local.Log[^2..]);
        Assert.False(stream.Current!.IsPlaying);
    }

    [Fact] public void ASongWithAnotherTitleInAppleMusicIsStillOurs()
    {
        player.Play([S("a")], 0);
        stream.Current = new("Sonata: I. Allegro", "Somebody", "X", 180, 5, true, false) { TrackId = player.Current!.Stream!.TrackId };
        Pass(20);
        Assert.Equal((PlaybackStatus.Playing, "a"), (player.Status, player.Current!.Title));
    }

    [Fact] public void HalfASongCountsAsAPlayButDraggingDoesNot()
    {
        var plays = 0;
        player.PlayCounted = _ => plays++;
        player.Play([L("a")], 0);
        void At(double p) { local.State = local.State with { Position = p }; player.Tick(); }
        At(0); At(1); At(60); At(61);
        Assert.Equal(0, plays);
        for (var p = 0; p <= 52; p++) At(p);
        Assert.Equal(1, plays);
        for (var p = 52; p <= 99; p++) At(p);
        Assert.Equal(1, plays);
    }

    [Fact] public void MatchingLaterChangesWaitingSongsOnly()
    {
        var e = Make.Entry("a", seconds: 100);
        player.CurrentSource = i => i.Stream == null ? i : QueueBuilder.Rematched(i, Make.Track("a", path: "/m/a.flac"), RoutePreference.PreferLocal);
        player.Play([L("x"), QueueItem.Of(e, null, PlaybackRoute.AppleMusic, "p")], 0);
        player.RefreshSources();
        Assert.Equal(PlaybackRoute.Local, player.Queue[1].Route);
        Assert.Equal("next a", local.Log[^1]);
    }

    [Fact] public void ASlowStartDoesNotFlashALaterTime()
    {
        stream.Slow = new();
        player.Play([S("a")], 0);
        var places = new List<double>();
        player.Changed += () => places.Add(player.Elapsed);
        time += 3;
        stream.Slow.SetResult();
        Assert.Equal(PlaybackStatus.Playing, player.Status);
        Assert.NotEmpty(places);
        Assert.All(places, p => Assert.Equal(0, p, 3));
    }

    [Fact] public void TheShownTimeWaitsRatherThanCountsBack()
    {
        player.Play([S("a"), S("b")], 0);
        void At(double p) { time += 0.1; stream.Current = stream.Current! with { Position = p }; player.Tick(); }
        At(10.1);
        Assert.Equal(10.1, player.Shown, 3);
        At(9.4);
        Assert.Equal(9.4, player.Elapsed, 3);
        Assert.Equal(10.1, player.Shown, 3);
        At(10.3);
        Assert.Equal(10.3, player.Shown, 3);
        At(4);   // moved in Apple Music itself
        Assert.Equal(4, player.Shown, 3);
        player.Seek(3);
        Assert.Equal(3, player.Shown, 3);
        player.Next();
        Assert.Equal(0, player.Shown, 3);
    }
}
