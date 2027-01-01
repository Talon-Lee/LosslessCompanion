using System.Buffers.Binary;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;

namespace LosslessCompanion.Tests;

public class CoreTests
{
    [Fact] public void MissingValuesSortLastInBothDirections()
    {
        LibraryTrack[] t = [new() { Path = "a", Title = "B", Year = 2001 }, new() { Path = "b", Title = "", Year = 0 }, new() { Path = "c", Title = "A", Year = 1990 }];
        string Order(TrackSort s) => string.Concat(TrackSorter.Sorted(t, s, x => SortFields.Of(x, 0, 0)).Select(x => x.Path));
        Assert.Equal("cab", Order(new(TrackSortKey.Title, true)));
        Assert.Equal("acb", Order(new(TrackSortKey.Title, false)));
        Assert.Equal("acb", Order(new(TrackSortKey.Year, false)));
        Assert.Equal("cab", Order(new(TrackSortKey.Year, true)));
        Assert.Equal("cba", Order(new(TrackSortKey.Original, false)));
    }

    [Fact] public void SettingsSurviveTheDisk()
    {
        var file = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"), "s.json");
        var s = AppSettings.Load(file);
        s.Outputs["dac"] = new() { IsExclusive = false, BufferMs = 50 };
        s.Outputs["other"] = new();
        s.SetSort("songs", new(TrackSortKey.Plays, false));
        s.PlaylistPreferences["p"] = RoutePreference.AppleMusicOnly;
        s.Theme = ColorTheme.Harbour;
        s.Flush();
        var r = AppSettings.Load(file);
        Assert.False(r.Output("dac").IsExclusive);
        Assert.Equal(new OutputOptions(), r.Output("other"));
        Assert.Equal(new TrackSort(TrackSortKey.Plays, false), r.Sort("songs"));
        Assert.Equal(RoutePreference.AppleMusicOnly, r.Preference("p"));
        Assert.Equal(ColorTheme.Harbour, r.Theme);
    }

    [Fact] public void BridgeMessagesHaveTheSizeAMExclusiveExpects()
    {
        var m = BridgeProtocol.Encode(BridgeProtocol.Kind.SetEnabled, enabled: true);
        Assert.Equal(1680, m.Length);
        Assert.Equal(0x50494D41u, BinaryPrimitives.ReadUInt32LittleEndian(m));
        Assert.Equal(3, BinaryPrimitives.ReadUInt16LittleEndian(m.AsSpan(8)));
        Assert.Equal(4, BinaryPrimitives.ReadUInt16LittleEndian(m.AsSpan(10)));
        Assert.Equal((uint)Environment.ProcessId, BinaryPrimitives.ReadUInt32LittleEndian(m.AsSpan(40)));
        Assert.Equal(1, m[72]);

        m = BridgeProtocol.Encode(BridgeProtocol.Kind.TransportIntent, detail: "release_endpoint");
        Assert.Equal(9, BinaryPrimitives.ReadUInt16LittleEndian(m.AsSpan(8)));
        Assert.Equal("release_endpoint\0", Encoding.Unicode.GetString(m.AsSpan(1680 - 512, 34)));

        BinaryPrimitives.WriteUInt16LittleEndian(m.AsSpan(8), 5);
        BinaryPrimitives.WriteUInt16LittleEndian(m.AsSpan(60), 6);
        BinaryPrimitives.WriteUInt32LittleEndian(m.AsSpan(76), 96000);
        Encoding.Unicode.GetBytes("USB DAC").CopyTo(m.AsSpan(80 + 512));
        var s = BridgeProtocol.Decode(m)!;
        Assert.Equal((BridgeState.Active, 96000, "USB DAC", true), (s.State, s.SampleRate, s.Endpoint, s.HoldsDevice));
        Assert.Null(BridgeProtocol.Decode(m.AsSpan(0, 100)));
    }

    [Fact] public void CatalogOnlyKeepsLinksToApple()
    {
        const string json = """{"results":[{"trackId":5,"trackName":"A","artistName":"B","collectionName":"C","trackTimeMillis":61000,"trackNumber":7,"trackViewUrl":"https://music.apple.com/tw/album/x/1?i=5","artworkUrl100":"https://is1-ssl.mzstatic.com/a/100x100bb.jpg"},{"trackId":6,"trackName":"Bad","trackViewUrl":"https://apple.com.evil.test/x"}]}""";
        var items = CatalogSearch.Decode(Encoding.UTF8.GetBytes(json), CatalogKind.Song);
        var i = Assert.Single(items);
        Assert.Equal("music://music.apple.com/tw/album/x/1?i=5", i.MusicLink);
        Assert.Equal((61, 7, 1), (i.Duration, i.Number, i.AlbumId));
        Assert.Contains("600x600", i.Artwork);
        Assert.Empty(CatalogSearch.Decode("nonsense"u8.ToArray(), CatalogKind.Song));
    }

    private sealed class Answers(Func<string, string> of) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage r, CancellationToken cancel) => Task.FromResult(new HttpResponseMessage { Content = new StringContent(of(r.RequestUri!.ToString())) });
    }

    [Fact] public async Task ASongIsFoundByItsIdBeforeItsTitle()
    {
        var asked = new List<string>();
        var search = new CatalogSearch(new(new Answers(u =>
        {
            asked.Add(u);
            return u.Contains("/lookup?id=5&") ? """{"results":[{"trackId":5,"trackName":"T","trackNumber":7,"trackTimeMillis":242000,"trackViewUrl":"https://music.apple.com/tw/album/x/1?i=5"}]}""" : """{"results":[]}""";
        })));
        var e = new MusicEntry { TrackId = "x", Title = "08. T", Duration = 243.8, CatalogId = 5 };
        var i = (await search.FindAsync(e, default))!;
        Assert.Equal(("T", 7, 242, 1), (i.Title, i.Number, i.Duration, i.AlbumId));
        await search.FindAsync(e, default);
        Assert.Single(asked);
        // An id that this country does not have.
        Assert.Null(await search.FindAsync(new() { Title = "Other", CatalogId = 6 }, default));
        Assert.Contains("/search?", asked[^1]);
    }

    [Theory]
    [InlineData("由「Brahms」所作 — Orchestra — Symphonies", "Orchestra — Symphonies")]
    [InlineData("By Johannes Brahms — Orchestra — Symphonies", "Orchestra — Symphonies")]
    [InlineData("Orchestra — Symphonies", "Orchestra — Symphonies")]
    [InlineData("Orchestra — Symphonies — Live", "Orchestra — Symphonies — Live")]
    public void TheComposerIsNotTheArtist(string shown, string expected) => Assert.Equal(expected, StreamNowPlaying.WithoutComposer(shown));

    [Fact] public void ASongMatchesWhateverStandsBeforeItsArtist()
    {
        var e = Make.Entry("Symphony: II. Adagio", artist: "Orchestra", album: "Symphonies", seconds: 553.9);
        Assert.True(new StreamNowPlaying(e.Title, "Orchestra", "Symphonies", 553, 0, true, false).Matches(e));
        Assert.True(new StreamNowPlaying(e.Title, "Musik: Brahms", "Orchestra — Symphonies", 553, 0, true, false).Matches(e));
        Assert.False(new StreamNowPlaying(e.Title, "Another", "Symphonies", 553, 0, true, false).Matches(e));
    }

    // MARK: Library.musicdb

    private static byte[] Section(string sig, int size, Action<byte[]> fill)
    {
        var b = new byte[size];
        Encoding.ASCII.GetBytes(sig).CopyTo(b, 0);
        BinaryPrimitives.WriteUInt32LittleEndian(b.AsSpan(4), (uint)size);
        fill(b);
        return b;
    }

    private static byte[] Boma(uint kind, int size, Action<byte[]> fill) => Section("boma", size, b =>
    {
        BinaryPrimitives.WriteUInt32LittleEndian(b.AsSpan(4), 0x14);
        BinaryPrimitives.WriteUInt32LittleEndian(b.AsSpan(8), (uint)size);
        BinaryPrimitives.WriteUInt32LittleEndian(b.AsSpan(12), kind);
        fill(b);
    });

    private static byte[] Wide(uint kind, string text) => Boma(kind, 36 + text.Length * 2, b =>
    {
        BinaryPrimitives.WriteUInt32LittleEndian(b.AsSpan(24), (uint)text.Length * 2);
        Encoding.Unicode.GetBytes(text).CopyTo(b, 36);
    });

    private static byte[] Song(ulong id, ushort number, bool favourite) => Section("itma", 300, b =>
    {
        BinaryPrimitives.WriteUInt64LittleEndian(b.AsSpan(16), id);
        b[62] = favourite ? (byte)2 : (byte)0;
        BinaryPrimitives.WriteUInt16LittleEndian(b.AsSpan(160), number);
        BinaryPrimitives.WriteUInt32LittleEndian(b.AsSpan(168), 2019);
    });

    private static byte[] Facts(uint added, uint ms) => Boma(1, 200, b => { BinaryPrimitives.WriteUInt32LittleEndian(b.AsSpan(112), added); BinaryPrimitives.WriteUInt32LittleEndian(b.AsSpan(176), ms); });
    private static byte[] Member(ulong id) => Boma(0xCE, 60, b => { "ipfa"u8.CopyTo(b.AsSpan(20)); BinaryPrimitives.WriteUInt64LittleEndian(b.AsSpan(40), id); });

    public static byte[] MusicDbFile()
    {
        byte[][] parts =
        [
            Section("hfma", 160, _ => { }),
            Song(1, 3, true), Facts(3_000_000_000, 201_500), Wide(2, "夜の歌"), Wide(4, "ヨル"), Wide(3, "Night"), Wide(0x1B, "ヨル"),
            Song(2, 4, false), Facts(3_000_000_100, 180_000), Wide(2, "Second"), Wide(4, "ヨル"), Wide(3, "Night"),
            Section("lpma", 100, b => BinaryPrimitives.WriteUInt64LittleEndian(b.AsSpan(30), 50)), Wide(0xC8, "####!####"), Member(1), Member(2),
            Section("lpma", 100, b => BinaryPrimitives.WriteUInt64LittleEndian(b.AsSpan(30), 51)), Wide(0xC8, "喜歡的歌"), Member(2), Member(99), Member(1),
            Section("lpma", 100, b => BinaryPrimitives.WriteUInt64LittleEndian(b.AsSpan(30), 52)), Wide(0xC8, "新的格式"), Boma(0xDA, 60, b => BinaryPrimitives.WriteUInt64LittleEndian(b.AsSpan(36), 2)),
        ];
        var packed = new MemoryStream();
        using (var z = new ZLibStream(packed, CompressionLevel.Optimal, true)) foreach (var p in parts) z.Write(p);
        var payload = packed.ToArray();
        var crypt = payload.Length / 16 * 16;
        using var aes = Aes.Create();
        aes.Key = "BHUILuilfghuila3"u8.ToArray();
        aes.EncryptEcb(payload.AsSpan(0, crypt), PaddingMode.None).CopyTo(payload, 0);
        var header = Section("hfma", 160, b => { BinaryPrimitives.WriteUInt32LittleEndian(b.AsSpan(4), 160); BinaryPrimitives.WriteUInt32LittleEndian(b.AsSpan(84), (uint)crypt); });
        return [.. header, .. payload];
    }

    [Fact] public void ReadsSongsAndPlaylistsOfAppleMusic()
    {
        var m = MusicDb.Parse(MusicDb.Inflate(MusicDbFile()));
        Assert.Equal(["夜の歌", "Second"], m.Library.Select(e => e.Title));
        var e = m.Library[0];
        Assert.Equal(("ヨル", "Night", 201.5, 3, 2019, true), (e.Artist, e.Album, e.Duration, e.TrackNumber, e.Year, e.IsFavorite));
        Assert.True(e.DateAdded > 900_000_000);
        var p = m.Playlists[1];
        Assert.Equal("喜歡的歌", p.Name);
        Assert.Equal(["Second", "夜の歌"], p.Entries.Select(x => x.Title));
        Assert.Equal([MusicDb.FavoritesId, "喜歡的歌", "新的格式"], [m.Playlists[0].Id, m.Playlists[1].Name, m.Playlists[2].Name]);
        Assert.Equal(3, m.Playlists.Count);
        Assert.Equal("Second", Assert.Single(m.Playlists[2].Entries).Title);
    }

    // Four songs, the first two of them favourites (the second added later), and the library as a list of its own.
    private static MusicSnapshot Favourites(bool flags, params byte[][] lists) => MusicDb.Parse(Lists(flags, lists));

    private static byte[] Lists(bool flags, params byte[][] lists) =>
    [
        .. Song(1, 1, flags), .. Facts(3_000_000_000, 1000), .. Wide(2, "A"),
        .. Song(2, 2, flags), .. Facts(3_000_000_100, 1000), .. Wide(2, "B"),
        .. Song(3, 3, false), .. Wide(2, "C"), .. Song(4, 4, false), .. Wide(2, "D"),
        .. Playlist(10, 1, "Library", false, 1, 2, 3, 4), .. Playlist(11, 4, "Music", true, 1, 2, 3, 4),
        .. lists.SelectMany(l => l),
    ];

    private static byte[] Playlist(ulong id, byte kind, string name, bool smart, params ulong[] songs) =>
    [
        .. Section("lpma", 100, b => { BinaryPrimitives.WriteUInt64LittleEndian(b.AsSpan(30), id); b[79] = kind; }),
        .. name.Length > 0 ? Wide(0xC8, name) : [], .. smart ? Boma(0xC9, 24, _ => { }) : [], .. songs.SelectMany(Member),
    ];

    [Fact] public void TheFavouritesListIsKeptWhateverItsKind()
    {
        var p = Assert.Single(Favourites(true, Playlist(20, 0, "Mine", false, 3), Playlist(21, 77, "Loved", false, 1, 2)).Playlists, x => x.IsFavorites);
        Assert.Equal(("0000000000000015", "Loved", true), (p.Id, p.Name, p.IsSmart));
        Assert.Equal(["A", "B"], p.Entries.Select(e => e.Title));
        var all = Favourites(true, Playlist(20, 0, "Mine", false, 3), Playlist(21, 77, "Loved", false, 1, 2)).Playlists;
        Assert.Equal(["Loved", "Mine"], all.Select(x => x.Name));
    }

    [Fact] public void WithoutAStoredListTheFavouritesComeFromTheFlags()
    {
        var p = Assert.Single(Favourites(true, Playlist(21, 77, "Loved", false)).Playlists);
        Assert.Equal((MusicDb.FavoritesId, true, true), (p.Id, p.IsSmart, p.IsFavorites));
        Assert.Equal(["B", "A"], p.Entries.Select(e => e.Title));
        Assert.Equal([1, 2], p.Entries.Select(e => e.Position));
    }

    [Fact] public void TheFavouritesAreNotShownTwiceAndNotWithoutAny()
    {
        var own = Assert.Single(Favourites(true, Playlist(20, 0, "My loved", true, 1, 2), Playlist(21, 77, "Loved", false, 1, 2)).Playlists);
        Assert.Equal(("My loved", false), (own.Name, own.IsFavorites));
        Assert.Empty(Favourites(false, Playlist(21, 77, "Loved", false, 1, 2)).Playlists);
    }

    [Fact] public void TheLibraryIsNoPlaylistEvenWhenSomeSongsOnlyStandInOne()
    {
        var names = MusicDb.Parse([.. Song(1, 1, false), .. Wide(2, "A"), .. Song(2, 2, false), .. Wide(2, "B"),
            .. Playlist(10, 0, "####!####", false, 1), .. Playlist(20, 0, "Mine", false, 1, 2)]).Playlists.Select(p => p.Name);
        Assert.Equal(["Mine"], names);
    }

    [Fact] public void DescribingTheListsKeepsTheNamesOfTheUsersOwn()
    {
        var r = MusicDb.Describe(Lists(true, Playlist(20, 0, "Mine", false, 1), Playlist(21, 77, "Loved", false, 1, 2)));
        Assert.Equal((2, "list 4"), (r.FavoriteSongs, r.Favourites));
        Assert.Equal([null, "Loved"], r.Lists.Skip(2).Select(l => l.Name));
        Assert.Equal((77, 2, 2, true), (r.Lists[3].Kind, r.Lists[3].Songs, r.Lists[3].Favorites, r.Lists[3].Chosen));
    }

    [Fact] public void ADamagedMusicDbIsAnErrorAndNotACrash()
    {
        Assert.Throws<InvalidDataException>(() => MusicDb.Inflate(new byte[400]));
        var cut = MusicDb.Inflate(MusicDbFile())[..700];
        Assert.True(MusicDb.Parse(cut).Library.Count <= 1);
    }

    [Fact] public void AMusicDbThatIsStillBeingWrittenIsNotReadAsASmallerLibrary()
    {
        var f = MusicDbFile();
        BinaryPrimitives.WriteUInt32LittleEndian(f.AsSpan(8), (uint)f.Length);
        Assert.Equal(2, MusicDb.Parse(MusicDb.Inflate(f)).Library.Count);
        Assert.Throws<InvalidDataException>(() => MusicDb.Inflate(f[..161]));
        Assert.Throws<InvalidDataException>(() => MusicDb.Inflate(f[..^5]));
    }

    [Fact] public void TwoListsWithOneIdAreOne()
    {
        var m = Favourites(false, Playlist(20, 0, "Mine", false, 1), Playlist(20, 0, "Again", false, 2));
        Assert.Equal("Mine", Assert.Single(m.Playlists).Name);
    }

    private static string Json(string text)
    {
        var file = Path.Combine(Directory.CreateTempSubdirectory().FullName, "store.json");
        File.WriteAllText(file, text);
        return file;
    }

    [Fact] public void NullsInAStoreAreLeftOut()
    {
        Assert.Empty(new MatchReviewStore(Json("""{"links":null,"localOnly":null}""")).Decisions.Links);
        Assert.Empty(new MatchReviewStore(Json("""{"links":{"a":null}}""")).Decisions.Links);
        Assert.Empty(new AlbumMergeStore(Json("""{"merges":{"a":{}}}""")).Merges.Owners());
        Assert.Empty(new FolderPlaylistStore(Json("[null,{}]")).Playlists);
        var plays = new PlayCountStore(Json("""{"a":null}"""));
        plays.Record("a", DateTime.UtcNow);
        Assert.Equal(1, plays.Count("a"));
        Assert.Empty(new LocalLibrary(Json("[null,{}]")).AllTracks);
        var s = AppSettings.Load(Json("""{"libraryFolders":null,"outputs":null,"trackSorts":null,"playlistPreferences":null,"deviceId":null}"""));
        Assert.Empty(s.LibraryFolders);
        Assert.NotNull(s.Output(s.DeviceId));
        Assert.Equal(TrackSort.Original, s.Sort("x"));
    }

    [Fact] public void AStoreHeldForAMomentIsWaitedFor()
    {
        var file = Json("""{"/a.flac":{"count":5,"lastPlayed":"2026-01-01T00:00:00Z"}}""");
        var held = new FileStream(file, FileMode.Open, FileAccess.ReadWrite, FileShare.None);
        var release = new Thread(() => { Thread.Sleep(250); held.Dispose(); });
        release.Start();
        var plays = new PlayCountStore(file);
        release.Join();
        Assert.Equal(5, plays.Count("/a.flac"));
    }

    [Fact] public void ASaveThatCannotBeWrittenStopsNothing()
    {
        // A folder in the place of the file fails like a full disk or a held file does.
        var folder = Directory.CreateTempSubdirectory().FullName;
        AppSettings.Load(folder).Flush();
        var plays = new PlayCountStore(folder);
        plays.Record("/a.flac", DateTime.UtcNow);
        Assert.Equal(1, plays.Count("/a.flac"));
    }

    [Fact] public void SavingSettingsWhileTheyChangeDoesNotThrow()
    {
        var s = AppSettings.Load(Json("{}"));
        for (var i = 0; i < 2000; i++) s.TrackSorts["k" + i] = "x";
        var stop = false;
        var ui = new Thread(() => { for (var i = 0; !Volatile.Read(ref stop); i++) { s.TrackSorts["n" + i % 50000] = "y"; s.TrackSorts.Remove("n" + (i - 100) % 50000); } });
        ui.Start();
        try { for (var i = 0; i < 100; i++) s.Flush(); }
        finally { Volatile.Write(ref stop, true); ui.Join(); }
    }

    // A second of silence, small enough to write hundreds.
    private static byte[] Wave()
    {
        var m = new MemoryStream();
        var w = new BinaryWriter(m);
        const int bytes = 44_100 * 4;
        w.Write("RIFF"u8); w.Write(36 + bytes); w.Write("WAVEfmt "u8); w.Write(16); w.Write((short)1); w.Write((short)2); w.Write(44_100); w.Write(44_100 * 4);
        w.Write((short)4); w.Write((short)16); w.Write("data"u8); w.Write(bytes); w.Write(new byte[bytes]);
        return m.ToArray();
    }

    [Fact] public void SongsLostWithTheirDriveDuringAScanComeBack()
    {
        var root = Directory.CreateTempSubdirectory().FullName;
        var music = Path.Combine(root, "music");
        Directory.CreateDirectory(music);
        for (var i = 0; i < 100; i++) File.WriteAllBytes(Path.Combine(music, $"{i}.wav"), Wave());
        var library = new LocalLibrary(Path.Combine(root, "library.json"));
        var once = new Lock();
        var gone = false;
        // Windows does not move a folder while a file in it is open, which another thread of the scan may have just then.
        library.Progress += (_, _) =>
        {
            lock (once)
                while (!gone)
                    try { Directory.Move(music, music + "-away"); gone = true; }
                    catch (IOException) { Thread.Sleep(1); }
        };
        library.Scan([music]);
        Assert.True(library.Tracks.Count < 100);
        Directory.Move(music + "-away", music);
        library.Scan([music]);
        Assert.Equal(100, library.Tracks.Count);
    }

    [Fact] public void ALinkBackToAFolderAboveIsNotFollowed()
    {
        var music = Directory.CreateTempSubdirectory().FullName;
        var album = Path.Combine(music, "album");
        Directory.CreateDirectory(album);
        File.WriteAllBytes(Path.Combine(album, "song.wav"), Wave());
        // Windows lets only some users make links.
        try { Directory.CreateSymbolicLink(Path.Combine(album, "back"), music); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return; }
        var library = new LocalLibrary(Path.Combine(Directory.CreateTempSubdirectory().FullName, "library.json"));
        library.Scan([music]);
        Assert.Single(library.Tracks);
    }

    [Fact] public void AScanShowsWhatItFoundEvenWhenItCannotBeSaved()
    {
        var music = Directory.CreateTempSubdirectory().FullName;
        File.WriteAllBytes(Path.Combine(music, "song.wav"), Wave());
        var library = new LocalLibrary(Directory.CreateTempSubdirectory().FullName);
        library.Scan([music]);
        Assert.Single(library.Tracks);
    }
}
