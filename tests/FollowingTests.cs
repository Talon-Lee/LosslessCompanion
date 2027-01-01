namespace LosslessCompanion.Tests;

/// <summary>Songs started in Apple Music itself are shown, and only shown.</summary>
public partial class PlayerTests
{
    private bool follows = true;
    private void Follows() => player.FollowsMusic = () => follows;

    private static StreamNowPlaying Theirs(string title, double position = 10, bool playing = true, bool stopped = false) => new(title, "Artist", "Album", 100, position, playing, stopped);
    private void Picks(string title, double position = 10) { stream.Current = Theirs(title, position); Pass(1); }
    private bool Untouched => !local.Log.Any(l => l.StartsWith("stream", StringComparison.Ordinal));

    [Fact] public void TheSongPickedInAppleMusicIsShownAndMirrored()
    {
        Follows();
        Picks("mine");
        Assert.Equal((PlaybackStatus.Playing, "mine", true), (player.Status, player.Current?.Title, player.Current?.IsFollowed));
        stream.Current = Theirs("mine", 30, false);
        Pass(0.5);
        Assert.Equal((PlaybackStatus.Paused, 30.0), (player.Status, player.Elapsed));
        Picks("other");
        Assert.Equal("other", Assert.Single(player.Queue).Title);
        stream.Current = Theirs("other", 99.9);
        Pass(1);
        Assert.True(Untouched);
    }

    [Fact] public void WhatIsPausedOrNotYetLoadedIsNotShownWhileIdle()
    {
        Follows();
        stream.Current = Theirs("paused", playing: false);
        Pass(2);
        stream.Current = Theirs("loading") with { Artist = "", Album = "" };
        Pass(1);
        Assert.Equal(PlaybackStatus.Idle, player.Status);
    }

    [Fact] public void StoppingBetweenTwoSongsKeepsTheDisplayAndStoppingForGoodClearsIt()
    {
        Follows();
        Picks("mine");
        stream.Current = Theirs("mine", 0, false, true);
        Pass(1);
        Assert.Equal("mine", player.Current?.Title);
        Pass(2);
        Assert.Equal((PlaybackStatus.Idle, 0), (player.Status, player.Queue.Count));
        Assert.True(Untouched);
    }

    [Fact] public void NextAndPreviousAreLeftToAppleMusic()
    {
        Follows();
        player.Repeat = RepeatMode.All;
        Picks("mine", 1);
        player.Next();
        player.Previous();
        Assert.Equal(["stream next", "stream previous"], local.Log);
    }

    [Fact] public void TheQueueStaysAndSongsQueuedWhileFollowingComeAfter()
    {
        Follows();
        player.Play([S("a"), S("b")], 0);
        Pass(8);
        stream.Current = Theirs("mine");
        Pass(3);
        Assert.Equal(["a", "b", "mine"], player.Queue.Select(i => i.Title));
        Assert.Equal(2, player.Index);
        player.Enqueue([L("c")]);
        local.Log.Clear();
        stream.Current = Theirs("mine", 99.9);
        Pass(1);
        Assert.Contains("play c", local.Log);
        Assert.Equal(["a", "b", "c"], player.Queue.Select(i => i.Title));
    }

    [Fact] public void TurnedOffOnlyAMessageSaysWhereTheSoundComesFrom()
    {
        Follows();
        follows = false;
        Picks("mine");
        Assert.Equal((PlaybackStatus.Idle, L10n("Apple Music 正在播放其他歌曲")), (player.Status, player.Message));
        stream.Current = Theirs("mine", playing: false);
        Pass(0.5);
        Assert.Null(player.Message);
        follows = true;
        Picks("mine");
        follows = false;
        Pass(0.5);
        Assert.Equal(PlaybackStatus.Idle, player.Status);
        Assert.True(Untouched);
    }

    private static string L10n(string s) => LosslessCompanion.L.T(s);

    [Fact] public void WhatIsQueuedBehindAFollowedSongComesBeforeAppleMusicsOwnNextOne()
    {
        Follows();
        stream.PlaysOut = true;
        stream.Current = Theirs("mine");
        Pass(1);
        player.PlayNext([S("queued")]);
        Assert.DoesNotContain("announce", local.Log);
        stream.Current = stream.Current! with { Position = stream.Current.Duration - 2 };
        Pass(0.3);
        Assert.Contains("announce", local.Log);
        stream.Current = Theirs("their next");
        player.Tick();
        Assert.Equal(("stream queued", SongChange.Over), (local.Log[^1], stream.LastChange));
    }

    [Fact] public void AFilePlayingHereHandsTheDacBackAndThenFollows()
    {
        Follows();
        player.Play([L("a")], 0);
        Pass(3);
        stream.Current = Theirs("mine");
        player.StreamStartedByUser();
        Pass(1);
        Assert.Equal("mine", player.Current?.Title);
    }

    [Fact] public void StoppedHereIsNotFollowedBeforeAppleMusicHasStopped()
    {
        Follows();
        Picks("mine");
        player.Stop();
        stream.Current = Theirs("mine");
        Pass(4);
        Assert.Equal(PlaybackStatus.Idle, player.Status);
        stream.Current = Theirs("mine", playing: false);
        Pass(0.5);
        Picks("mine");
        Assert.Equal(PlaybackStatus.Playing, player.Status);
    }

    /// <summary>A song was asked for, then a file, and Apple Music comes with that song seconds later.</summary>
    [Fact] public async Task ALateStartFromAppleMusicDoesNotEndTheFile()
    {
        Follows();
        // The real transport answers only when the song it was told to play has been caught.
        (stream.Slow, stream.Withdrawal) = (new(), new());
        player.Play([S("slow")], 0);
        player.Play([L("a")], 0);
        Pass(3);
        stream.Current = Theirs("slow");
        player.StreamStartedByUser();
        player.Tick();
        stream.Slow.SetResult();
        stream.Current = stream.Current! with { IsPlaying = false };
        stream.Withdrawal.SetResult();
        await Task.Delay(50);
        Assert.Equal((PlaybackStatus.Playing, "a"), (player.Status, player.Current?.Title));
    }

    [Fact] public void TheLibraryNamesTheSongByTitleArtistAlbumAndLength()
    {
        Make.Ready();
        MusicEntry single = Make.Entry("Song", album: "Song - Single", seconds: 200, id: "1"), album = Make.Entry("Song", seconds: 200, id: "2"), live = Make.Entry("Song (Live)", seconds: 200, id: "3");
        var shown = new StreamNowPlaying("Song", "Artist", "Album", 201, 0, true, false);
        Assert.Equal(album, StreamLookup.Find(shown, [single, live, album]));
        Assert.Null(StreamLookup.Find(shown with { Artist = "Else" }, [album]));
        Assert.Null(StreamLookup.Find(shown with { Duration = 230 }, [album]));
    }

    [Fact] public void ALengthThatAppleMusicDoesNotReportComesFromTheFile()
    {
        var item = QueueItem.Of(Make.Entry("x", seconds: 0), Make.Track("x", seconds: 100), PlaybackRoute.Local, "p");
        Assert.Equal(100, item.Duration);
        Assert.Equal(100, QueueItem.Followed(Theirs("x") with { Duration = 0 }, item.Stream, item.Local).Duration);
    }
}
