namespace LosslessCompanion.Tests;

/// <summary>Repeating an album: after its last song in the queue it goes back to its first, and the other songs stay where they are.</summary>
public partial class PlayerTests
{
    private static QueueItem LA(string title, string album = "X", string artist = "Artist") =>
        QueueItem.Of(Make.Track(title, artist, album, path: $"/m/{artist}/{album}/{title}.flac", seconds: 100));
    private static QueueItem SA(string title, string album = "X", int number = 1) =>
        QueueItem.Of(Make.Entry(title, album: album, number: number, seconds: 100), null, PlaybackRoute.AppleMusic, "p");

    private void Loop(IReadOnlyList<QueueItem> items, int at = 0)
    {
        player.Repeat = RepeatMode.Album;
        player.Play(items, at);
        player.Tick();
    }

    /// <summary>The engine goes on to the song it was given.</summary>
    private void Gapless() { local.Continue(); player.Tick(); }

    private void FinishStream()
    {
        Pass(3);
        stream.Current = stream.Current! with { Position = 99.8 };
        player.Tick();
    }

    private string? NextFile => local.Log.LastOrDefault(l => l.StartsWith("next ", StringComparison.Ordinal))?[5..];
    private IEnumerable<string> Streamed => local.Log.Where(l => l.StartsWith("stream ", StringComparison.Ordinal) && l is not ("stream pause" or "stream release" or "stream cut")).Select(l => l[7..]);

    [Fact] public void AnAlbumAloneLoopsWithoutAGap()
    {
        Loop([LA("1"), LA("2"), LA("3")]);
        Gapless();
        Gapless();
        Assert.Equal((2, "1"), (player.Index, NextFile));
        Gapless();
        Assert.Equal((0, PlaybackStatus.Playing, 3), (player.Index, player.Status, player.Queue.Count));
        Assert.Single(local.Log, l => l.StartsWith("play ", StringComparison.Ordinal));
        Assert.DoesNotContain("stop", local.Log);
    }

    [Fact] public void TheLoopNeverRunsOut()
    {
        Loop([LA("1"), LA("2"), LA("3")]);
        for (var i = 1; i <= 20; i++)
        {
            Gapless();
            Assert.Equal((i % 3, ((i + 1) % 3 + 1).ToString()), (player.Index, NextFile));
        }
    }

    [Fact] public void OtherSongsInTheQueueStayAndNeverReachTheEngine()
    {
        QueueItem[] queue = [LA("0", "Before"), LA("1"), LA("2"), LA("9", "After")];
        Loop(queue, 1);
        for (var i = 0; i < 6; i++) Gapless();
        Assert.DoesNotContain("next 0", local.Log);
        Assert.DoesNotContain("next 9", local.Log);
        Assert.Equal(queue.Select(i => i.Title), player.Queue.Select(i => i.Title));
        Assert.Equal(1, player.Index);
    }

    [Fact] public void AnAlbumScatteredThroughTheQueue()
    {
        Loop([LA("1"), LA("9", "Y"), LA("2"), LA("8", "Y"), LA("3")]);
        var visited = new List<int> { player.Index };
        for (var i = 0; i < 3; i++) { Gapless(); visited.Add(player.Index); }
        Assert.Equal([0, 2, 4, 0], visited);
    }

    [Fact] public void StartingInTheMiddleReturnsToTheFirstSong()
    {
        Loop([LA("1"), LA("2"), LA("3")], 1);
        Gapless();
        Assert.Equal("1", NextFile);
        Gapless();
        Assert.Equal(0, player.Index);
    }

    [Fact] public void AShuffledQueueLoopsInQueueOrder()
    {
        Loop([LA("3"), LA("7", "Y"), LA("1"), LA("2")]);
        var titles = new List<string>();
        for (var i = 0; i < 3; i++) { Gapless(); titles.Add(player.Current!.Title); }
        Assert.Equal(["1", "2", "3"], titles);
    }

    [Fact] public void ASingleSongRepeatsItself()
    {
        Loop([LA("1"), LA("9", "Y")]);
        Assert.Equal("1", NextFile);
        local.State = local.State with { Position = 80 };
        player.Tick();
        Gapless();
        Assert.Equal((0, "1"), (player.Index, NextFile));
        Assert.Equal(0, player.Elapsed);
    }

    [Fact] public void TheSameNameByAnotherArtistIsAnotherAlbum()
    {
        Loop([LA("1", "Hits", "Alpha"), LA("2", "Hits", "Alpha"), LA("1b", "Hits", "Beta")]);
        for (var i = 0; i < 4; i++) Gapless();
        Assert.DoesNotContain("next 1b", local.Log);
    }

    [Fact] public void SwitchingModesWhilePlaying()
    {
        player.Play([LA("1"), LA("2"), LA("9", "Y")], 0);
        player.Tick();
        Gapless();
        Assert.Equal("9", NextFile);
        player.Repeat = RepeatMode.Album;
        Assert.Equal("1", NextFile);
        Gapless();
        Assert.Equal(0, player.Index);
        player.Repeat = RepeatMode.Off;
        Assert.Equal("2", NextFile);
        Gapless();
        Gapless();
        Assert.Equal("9", player.Current!.Title);
        Assert.Single(local.Log, l => l.StartsWith("play ", StringComparison.Ordinal));
    }

    [Fact] public void SwitchingToRepeatOneWhilePlaying()
    {
        Loop([LA("1"), LA("2")]);
        player.Repeat = RepeatMode.One;
        Assert.Equal("1", NextFile);
    }

    [Fact] public void NextOnTheLastSongReturnsToTheFirst()
    {
        Loop([LA("1"), LA("2"), LA("9", "Y")]);
        player.Next();
        Assert.Equal(1, player.Index);
        player.Next();
        Assert.Equal((0, "play 1"), (player.Index, local.Log[^2]));
    }

    [Fact] public void PreviousStillFollowsTheQueue()
    {
        Loop([LA("9", "Y"), LA("1"), LA("2")], 1);
        player.Previous();
        Assert.Equal((0, "Y"), (player.Index, player.Current!.Album));
    }

    [Fact] public void ChoosingASongOfAnotherAlbumLoopsThatAlbum()
    {
        Loop([LA("1"), LA("2"), LA("8", "Y"), LA("9", "Y")]);
        player.Jump(3);
        player.Tick();
        Assert.Equal("8", NextFile);
        Gapless();
        Assert.Equal((2, "9"), (player.Index, NextFile));
    }

    [Fact] public void EditingTheQueueDuringALaterLap()
    {
        Loop([LA("1"), LA("2"), LA("3"), LA("9", "Y")]);
        for (var i = 0; i < 4; i++) Gapless();
        Assert.Equal("2", player.Current!.Title);
        player.Remove(0);
        Assert.Equal(("2", "3"), (player.Current!.Title, NextFile));
        Gapless();
        player.PlayNext([LA("4")]);
        Assert.Equal("4", NextFile);
        Gapless();
        Assert.Equal(("4", "2"), (player.Current!.Title, NextFile));
    }

    [Fact] public void RemovingTheRestOfTheAlbumLeavesOneSongLooping()
    {
        Loop([LA("1"), LA("2"), LA("9", "Y")]);
        player.Remove(1);
        Assert.Equal("1", NextFile);
        Gapless();
        Assert.Equal((0, 2), (player.Index, player.Queue.Count));
    }

    /// <summary>The engine can be at the end of the first song again before a tick has seen it begin.</summary>
    [Theory, InlineData(RepeatMode.Album), InlineData(RepeatMode.All)] public void AWrapThatWasMissedGoesOnFromTheFirstSong(RepeatMode mode)
    {
        player.Repeat = mode;
        player.Play([LA("1"), LA("2")], 1);
        player.Tick();
        local.State = new() { State = EngineState.Stopped, EndedToken = local.Next };
        player.Tick();
        Assert.Equal(1, player.Index);
    }

    [Fact] public void AStreamedAlbumReturnsToItsFirstSong()
    {
        Loop([SA("0", "Before"), SA("1"), SA("2"), SA("9", "Y")], 1);
        FinishStream();
        Assert.Equal(2, player.Index);
        FinishStream();
        Assert.Equal(1, player.Index);
        Assert.Equal(["1", "2", "1"], Streamed);
    }

    /// <summary>The bridge watches the state: a loop that looked like a stop would give the DAC back and open it again.</summary>
    [Fact] public void LoopingAStreamNeverLooksLikeAStop()
    {
        var statuses = new List<PlaybackStatus>();
        Loop([SA("1"), SA("2")]);
        player.Changed += () => statuses.Add(player.Status);
        for (var i = 0; i < 4; i++) FinishStream();
        Assert.DoesNotContain(PlaybackStatus.Idle, statuses);
        Assert.Equal((0, PlaybackRoute.AppleMusic), (player.Index, player.Route));
    }

    [Fact] public void ASingleStreamedSongRepeatsItself()
    {
        stream.RunsOn = true;
        Loop([SA("1"), SA("9", "Y", 2)]);
        FinishStream();
        Assert.Equal(["1", "1"], Streamed);
    }

    /// <summary>Apple Music goes on to the song after the last one by itself, never back to the first.</summary>
    [Fact] public void ALoopIsNeverLeftToAppleMusic()
    {
        stream.RunsOn = true;
        // By their numbers the transport would say that the first song follows the last.
        Loop([SA("1", number: 2), SA("0", number: 1)]);
        stream.Current = stream.Current! with { Position = 0 };
        Pass(3);
        stream.Current = stream.Current! with { Position = 99.8 };
        player.Tick();
        FinishStream();
        Assert.Equal(["1", "0", "1"], Streamed);
    }

    [Fact] public void AnAlbumOfFilesAndStreams()
    {
        Loop([LA("1"), LA("2"), SA("3"), LA("9", "Y")]);
        Gapless();
        Assert.DoesNotContain("next 9", local.Log);
        local.End();
        player.Tick();
        Assert.Equal(2, player.Index);
        FinishStream();
        Assert.Equal((0, "2"), (player.Index, NextFile));
        Assert.NotEqual(PlaybackStatus.Idle, player.Status);
    }

    [Fact] public void AStreamThatCannotPlayIsPassedOverWithinTheAlbum()
    {
        stream.Fails = new StreamException("x");
        stream.Broken = "2";
        Loop([SA("9", "Y"), SA("1"), SA("2")], 2);
        Assert.Equal((1, PlaybackStatus.Playing, "x"), (player.Index, player.Status, player.Message));
        Assert.Equal(["2", "1"], Streamed);
    }

    /// <summary>A failure must neither leave the album nor go round it again and again.</summary>
    [Theory, InlineData(1), InlineData(2), InlineData(5)] public void AnAlbumThatCannotPlayStopsAfterEachSongOnce(int songs)
    {
        stream.Fails = new StreamException("x");
        Loop([.. Enumerable.Range(1, songs).Select(i => SA(i.ToString())), SA("9", "Y")]);
        Pass(5);
        Assert.Equal(Math.Min(songs, 3), Streamed.Count());
        Assert.DoesNotContain("9", Streamed);
        Assert.Equal((PlaybackStatus.Paused, "X", "x"), (player.Status, player.Current!.Album, player.Message));
    }

    [Fact] public void ASongThatBeginsLateAfterTheWrapIsTakenUp()
    {
        stream.Slow = new();
        stream.Fails = new StreamException("x");
        stream.Broken = "2";
        Loop([SA("1"), SA("2")], 1);
        Assert.Equal(0, player.Index);
        stream.Slow = null;
        stream.Fails = new StreamException("x", true);
        stream.Broken = "1";
        player.Jump(0);
        Pass(3);
        stream.Current = new("2", "Artist", "X", 100, 1, true, false);
        Pass(1);
        Assert.Equal((1, PlaybackStatus.Playing), (player.Index, player.Status));
    }

    [Fact] public void AutoplayIsNotLooped()
    {
        player.Play([S("a")], 0);
        FinishStream();
        stream.Current = new("Q", "Artist", "X", 100, 0, true, false);
        Pass(3);
        Assert.True(player.Current!.IsAutoplay);
        player.Repeat = RepeatMode.Album;
        Assert.False(player.LoopsAlbum);
        FinishStream();
        stream.Current = new("R", "Artist", "X", 100, 0, true, false);
        Pass(3);
        Assert.Equal("R", player.Current!.Title);
    }

    [Fact] public void ASongFollowedInAppleMusicIsNoPartOfTheLoop()
    {
        Follows();
        player.Repeat = RepeatMode.Album;
        player.Play([SA("a", "Album")], 0);
        Pass(8);
        stream.Current = Theirs("mine");
        Pass(3);
        Assert.True(player.Current!.IsFollowed);
        Assert.False(player.LoopsAlbum);
        player.Enqueue([LA("c", "Album")]);
        stream.Current = Theirs("mine", 99.9);
        Pass(1);
        player.Next();
        Assert.Equal("a", player.Current!.Title);
        player.Next();
        Assert.Equal("c", player.Current!.Title);
        player.Next();
        Assert.Equal("a", player.Current!.Title);
    }
}

public class QueueAlbumsTests
{
    private static QueueAlbums Albums(List<LibraryTrack> tracks, List<MusicEntry> entries) =>
        LibraryIndex.Build(tracks, new Dictionary<string, double>(), entries, MatchResolver.Resolve(tracks, entries, new()), new(), new()).QueueAlbums;

    private static MusicEntry Entry(string title, string album, string artist = "Artist", string albumArtist = "", int disc = 1, int number = 1, double seconds = 200) => new()
        { TrackId = title + artist + album, Title = title, Artist = artist, AlbumArtist = albumArtist, Album = album, Duration = seconds, TrackNumber = number, DiscNumber = disc };

    private static QueueItem Item(MusicEntry e) => QueueItem.Of(e, null, PlaybackRoute.AppleMusic, "p");

    private static List<int> Members(IEnumerable<QueueItem> items, int index, QueueAlbums albums) => AlbumLoop.Members(index, items.Select(albums.Ids).ToList());

    [Fact] public void EveryDiscIsTheSameAlbum()
    {
        var tracks = new[] { 1, 2 }.SelectMany(disc => new[] { 1, 2 }.Select(i => Make.Track($"Disc {disc} Song {i}", album: $"Long Album (Disc {disc})", number: i,
            seconds: 200 + disc * 10 + i, path: $"/m/Long Album/CD{disc}/{i}.flac"))).ToList();
        Assert.Equal([0, 1, 2, 3], Members(tracks.Select(t => QueueItem.Of(t)), 3, Albums(tracks, [])));

        List<MusicEntry> entries = [Entry("One", "Long Album (Disc 1)", albumArtist: "Artist"), Entry("Two", "Long Album (Disc 2)", albumArtist: "Artist", disc: 2)];
        Assert.Equal([0, 1], Members(entries.Select(Item), 0, Albums([], entries)));
    }

    [Fact] public void TheSameNameByAnotherArtist()
    {
        var tracks = new[] { "Alpha", "Beta" }.SelectMany(a => new[] { 1, 2 }.Select(i => Make.Track($"{a} {i}", a, "Greatest Hits", i, path: $"/m/{a}/Greatest Hits/{i}.flac"))).ToList();
        Assert.Equal([0, 1], Members(tracks.Select(t => QueueItem.Of(t)), 0, Albums(tracks, [])));

        List<MusicEntry> entries = [Entry("One", "Greatest Hits", "Alpha", "Alpha"), Entry("Two", "Greatest Hits", "Alpha", "Alpha"), Entry("One", "Greatest Hits", "Beta", "Beta")];
        Assert.Equal([0, 1], Members(entries.Select(Item), 0, Albums([], entries)));
    }

    /// <summary>Apple Music has two songs and the rest are files: the completed album page plays one album.</summary>
    [Fact] public void ACompletedAlbumIsOneAlbum()
    {
        var tracks = new[] { "One", "Two", "Three", "Four" }.Select((t, i) => Make.Track(t, number: i + 1, seconds: 200 + i * 10, path: $"/m/album/{i + 1}.flac")).ToList();
        List<MusicEntry> entries = [Entry("Two", "Album", number: 2, seconds: 210), Entry("Four", "Album", number: 4, seconds: 230)];
        List<QueueItem> items = [QueueItem.Of(tracks[0]), Item(entries[0]), QueueItem.Of(tracks[2]), Item(entries[1])];
        var albums = Albums(tracks, entries);
        for (var i = 0; i < items.Count; i++) Assert.Equal([0, 1, 2, 3], Members(items, i, albums));
    }

    [Fact] public void GuestsDoNotSplitAnAlbum()
    {
        List<MusicEntry> entries = [Entry("One", "Album", "Artist", "Artist"), Entry("Two", "Album", "Artist & Guest", "Artist")];
        Assert.Equal([0, 1], Members(entries.Select(Item), 0, Albums([], entries)));
        // Without an album artist only the artist is left to go by.
        List<QueueItem> loose = [Item(Entry("One", "Album")), Item(Entry("Two", "Album", "Artist & Guest"))];
        Assert.Equal([0, 1], Members(loose, 0, new()));
        Assert.Equal([0, 1], Members(loose, 1, new()));
    }

    [Fact] public void ASongWithoutAnAlbumStandsAlone() => Assert.Equal([1], Members([Item(Entry("a", "")), Item(Entry("b", ""))], 1, new()));

    [Fact] public void TheNeighboursDecideBetweenTwoAlbums()
    {
        IReadOnlyList<string>[] ids = [["single", "full"], ["full"], ["full"], ["other"], ["single"]];
        Assert.Equal([0, 1, 2], AlbumLoop.Members(0, ids));
        Assert.Equal([0, 4], AlbumLoop.Members(4, ids));
        Assert.Equal(0, AlbumLoop.Next(2, [0, 1, 2]));
        Assert.Equal(4, AlbumLoop.Next(0, [0, 4]));
        Assert.Equal(3, AlbumLoop.Next(3, [3]));
    }
}
