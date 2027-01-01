namespace LosslessCompanion.Tests;

/// <summary>When Apple Music cannot go on, the queue keeps its place. Ported from the Mac's MusicStopTests.</summary>
public partial class PlayerTests
{
    private static string Stopped => LosslessCompanion.L.T("Apple Music 已停止播放");
    private static StreamException Timeout => new("timed out");

    /// <summary>Like <see cref="Pass"/>, with the song of Apple Music moving on while it plays.</summary>
    private void Listen(double seconds)
    {
        for (var t = 0.0; t < seconds - 0.05; t += 0.1)
        {
            if (stream.Current is { IsPlaying: true } s) stream.Current = s with { Position = s.Position + 0.1 };
            time += 0.1;
            player.Tick();
        }
    }

    /// <summary>A file and four songs; the third song has been heard for 20 seconds.</summary>
    private void PlayIntoTheThirdSong()
    {
        player.Play([L("a"), S("s"), S("t"), S("u"), S("v")], 3);
        Listen(20);
        Assert.Equal(3, player.Index);
    }

    private void Quit() { stream.Current = null; Pass(2.5); }

    private void AssertHeld(int index, int count)
    {
        Assert.Equal((PlaybackStatus.Paused, index, count), (player.Status, player.Index, player.Queue.Count));
        Assert.NotNull(player.Message);
    }

    private void AssertResumesAt(double place)
    {
        Assert.Empty(stream.Seeks);
        Assert.Equal(place, player.Elapsed, 0.01);
        Listen(5);
        Assert.Equal(place, Assert.Single(stream.Seeks), 0.01);
        Assert.Equal(PlaybackStatus.Playing, player.Status);
    }

    [Fact] public void AMomentWithoutAppleMusicChangesNothing()
    {
        PlayIntoTheThirdSong();
        var song = stream.Current!;
        stream.Current = null;
        Pass(1.5);
        stream.Current = song;
        Listen(1);
        stream.Current = null;
        Pass(1.5);
        stream.Current = song with { Position = 22 };
        Pass(0.1);
        Assert.Equal((PlaybackStatus.Playing, 3, null), (player.Status, player.Index, player.Message));
        Assert.Single(local.Log, "stream u");
    }

    [Fact] public void ARealStopKeepsThePlaceInTheQueue()
    {
        PlayIntoTheThirdSong();
        var place = player.Elapsed;
        Quit();
        AssertHeld(3, 5);
        Assert.Equal(Stopped, player.Message);
        Assert.InRange(player.Elapsed, place, place + 1.6);
    }

    [Fact] public void PlayAfterARealStopContinuesTheSameSongFromThere()
    {
        PlayIntoTheThirdSong();
        Quit();
        var place = player.Elapsed;
        player.TogglePause();
        Assert.DoesNotContain("stream resume", local.Log);
        Assert.Equal("stream u", local.Log[^1]);
        Assert.Null(player.Message);
        AssertResumesAt(place);
        Listen(10);
        Assert.Single(stream.Seeks);
        Assert.True(player.Elapsed > place + 5);
    }

    [Fact] public void SeekingWhileStoppedOnlyMovesTheStartingPoint()
    {
        PlayIntoTheThirdSong();
        Quit();
        player.Seek(70);
        Assert.Empty(stream.Seeks);
        Assert.Equal(70, player.Elapsed);
        player.TogglePause();
        AssertResumesAt(70);
    }

    [Fact] public void AKeptPlaceNearTheEndDoesNotEndTheSongBeforeItIsThere()
    {
        PlayIntoTheThirdSong();
        Quit();
        player.Seek(99.8);
        player.TogglePause();
        Pass(1);
        stream.Current = stream.Current! with { IsPlaying = false };
        Pass(3);
        Assert.Equal(3, player.Index);
    }

    [Fact] public void TheQueueCanBeUsedAfterARealStop()
    {
        PlayIntoTheThirdSong();
        Quit();
        player.Enqueue([L("b")]);
        player.PlayNext([L("c")]);
        player.Remove(0);
        Assert.Equal((2, 6), (player.Index, player.Queue.Count));
        player.Previous();
        Assert.Equal((2, 0.0), (player.Index, player.Elapsed));
        player.ClearUpcoming();
        Assert.Equal(3, player.Queue.Count);
        player.Enqueue([S("w")]);
        player.Next();
        Assert.Equal((3, "stream w"), (player.Index, local.Log[^1]));
        Listen(5);
        Quit();
        player.Jump(0);
        Assert.Equal((0, "stream s"), (player.Index, local.Log[^1]));
        Listen(15);
        Quit();
        player.Stop();
        Assert.Equal((PlaybackStatus.Idle, -1), (player.Status, player.Index));
        Assert.Empty(stream.Seeks);
    }

    [Fact] public void PlayingTheSameSongInAppleMusicTakesItUpAgain()
    {
        PlayIntoTheThirdSong();
        var song = stream.Current!;
        Quit();
        Pass(60);
        stream.Current = song with { Position = 5 };
        Pass(0.2);
        Assert.Equal((PlaybackStatus.Playing, 3, null), (player.Status, player.Index, player.Message));
        Assert.Equal(5, player.Elapsed, 0.2);
        Assert.Single(local.Log, "stream u");
    }

    [Fact] public void PausedHereThenQuitStartsTheSongAgain()
    {
        PlayIntoTheThirdSong();
        player.TogglePause();
        Pass(600);
        Quit();
        player.TogglePause();
        Assert.DoesNotContain("stream resume", local.Log);
        Assert.Equal(2, local.Log.Count(l => l == "stream u"));
        Assert.Equal(3, player.Index);
    }

    /// <summary>Playing the third of eight songs, then the three after it fail one after another.</summary>
    private void FailThreeSongsInARow()
    {
        player.Play([.. Enumerable.Range(0, 8).Select(i => S("s" + i))], 2);
        Listen(10);
        stream.Fails = Timeout;
        player.Next();
    }

    [Fact] public void ThreeFailuresInARowKeepThePlaceInTheQueue()
    {
        FailThreeSongsInARow();
        AssertHeld(5, 8);
        Assert.Equal("timed out", player.Message);
    }

    [Fact] public void PlayAfterThreeFailuresTriesTheSameSong()
    {
        FailThreeSongsInARow();
        stream.Fails = null;
        player.TogglePause();
        Assert.Equal("stream s5", local.Log[^1]);
        Listen(8);
        Assert.Equal((PlaybackStatus.Playing, 5, null), (player.Status, player.Index, player.Message));
        Assert.Empty(stream.Seeks);
    }

    [Fact] public void PlayingAgainWhileItStillFailsStaysOnTheSameSong()
    {
        FailThreeSongsInARow();
        for (var i = 0; i < 3; i++)
        {
            player.TogglePause();
            Assert.Equal("stream s5", local.Log[^1]);
            AssertHeld(5, 8);
        }
    }

    [Theory, InlineData(false), InlineData(true)] public void AfterOneFailureThatCannotBeRetriedPlayStaysOnTheSong(bool permanent)
    {
        stream.Fails = new StreamException("no", permanent);
        player.Play([S("a"), S("b"), S("c")], permanent ? 0 : 2);
        var index = player.Index;
        // Songs after it must not tempt it on.
        player.Enqueue([S("d")]);
        stream.Fails = Timeout;
        player.TogglePause();
        AssertHeld(index, 4);
    }

    [Fact] public void OneFailureAfterRecoveringStillSkipsAhead()
    {
        FailThreeSongsInARow();
        stream.Fails = null;
        player.TogglePause();
        Listen(10);
        // Only this one fails.
        stream.Fails = Timeout;
        player.Next();
        Assert.Equal(["stream s6", "stream s7"], local.Log.Where(l => l.StartsWith("stream s")).ToList()[^2..]);
        Assert.Equal(7, player.Index);
    }

    [Fact] public void TimeAloneDoesNotForgiveFailures()
    {
        player.Play([.. Enumerable.Range(0, 8).Select(i => S("s" + i))], 0);
        stream.Fails = Timeout;
        player.Next();
        stream.Fails = null;
        player.Jump(4);
        // It says it plays, and does not move.
        Pass(10);
        stream.Fails = Timeout;
        player.Next();
        AssertHeld(5, 8);
    }

    [Fact] public void AcceptedSongsThatNeverStartCountAsFailures()
    {
        player.Play([.. Enumerable.Range(0, 8).Select(i => S("s" + i))], 0);
        for (var i = 0; i < 300; i++)
        {
            stream.Current = stream.Current! with { IsPlaying = false };
            Pass(0.1);
        }
        AssertHeld(2, 8);
    }

    [Fact] public void AFailedResumeKeepsThePosition()
    {
        PlayIntoTheThirdSong();
        Quit();
        var place = player.Elapsed;
        stream.Fails = new StreamException("not allowed", true);
        player.TogglePause();
        AssertHeld(3, 5);
        Assert.Equal(place, player.Elapsed, 0.01);
        stream.Fails = null;
        player.TogglePause();
        AssertResumesAt(place);
    }

    [Fact] public void QuitBeforeTheResumeHasJumpedKeepsTheOldPosition()
    {
        PlayIntoTheThirdSong();
        Quit();
        var place = player.Elapsed;
        player.TogglePause();
        stream.Current = null;
        Pass(16);
        AssertHeld(3, 5);
        Assert.Equal(place, player.Elapsed, 0.01);
    }

    [Fact] public void AResumedSongThatIsAFileNowStartsThere()
    {
        PlayIntoTheThirdSong();
        Quit();
        var place = player.Elapsed;
        player.CurrentSource = _ => L("u");
        player.TogglePause();
        Assert.Contains("play u", local.Log);
        Assert.Equal(place, local.From, 0.01);
        Assert.Empty(stream.Seeks);
    }

    [Theory, InlineData("s5", 5), InlineData("s3", 3), InlineData("s4", 4)] public void ASongThatStartsLateIsTakenUpWhereItIsInTheQueue(string title, int index)
    {
        Follows();
        FailThreeSongsInARow();
        stream.Current = new(title, "Artist", "Album", 100, 0, true, false);
        Pass(3);
        Assert.Equal((PlaybackStatus.Playing, index, 8, null), (player.Status, player.Index, player.Queue.Count, player.Message));
    }

    [Fact] public void WhatPlayedWhenItWasGivenUpIsNotAdopted()
    {
        Follows();
        FailThreeSongsInARow();
        // s2 still plays there.
        Pass(10);
        AssertHeld(5, 8);
    }

    [Theory, InlineData(true), InlineData(false)] public void PickingAnotherSongAfterARealStop(bool following)
    {
        Follows();
        follows = following;
        PlayIntoTheThirdSong();
        Quit();
        Picks("mine");
        if (following)
        {
            Assert.Equal((PlaybackStatus.Playing, "mine", true, null), (player.Status, player.Current?.Title, player.Current?.IsFollowed, player.Message));
            Assert.Equal(6, player.Queue.Count);
        }
        else Assert.Equal((PlaybackStatus.Idle, L10n("Apple Music 正在播放其他歌曲")), (player.Status, player.Message));
    }

    [Fact] public void AnAutoplaySongCannotBeKept()
    {
        player.Play([S("a")], 0);
        Pass(3);
        stream.Current = stream.Current! with { Position = 98 };
        player.Tick();
        stream.Current = new("Other", "Someone", "X", 120, 1, true, false);
        Pass(15);
        Quit();
        Assert.Equal((PlaybackStatus.Idle, -1, Stopped), (player.Status, player.Index, player.Message));
    }
}
