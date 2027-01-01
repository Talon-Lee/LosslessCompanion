using System.Diagnostics;
using System.Text;
using LosslessCompanion;
using LosslessCompanion.UI;

Console.OutputEncoding = Encoding.UTF8;
var what = args.FirstOrDefault() ?? "";
var clock = Stopwatch.StartNew();
switch (what)
{
    case "db": Database(); break;
    case "lists": Lists(); break;
    case "import": Import(); break;
    case "dac": await Dac(); break;
    case "bridge": await Bridge(); break;
    case "play": await Play(args.Length > 1 ? int.Parse(args[1]) : 3, args.Length > 2 ? int.Parse(args[2]) : 1); break;
    case "watch": await Watch(args.Length > 1 ? double.Parse(args[1]) : 10); break;
    default: Console.WriteLine("Check db | lists | dac | bridge | play [songs] [seed] | watch [seconds] | import <macFolder> <macRoot> <windowsRoot> <dataFolder> [--write]"); break;
}

void Say(string text) => Console.WriteLine($"{clock.Elapsed.TotalSeconds,7:0.000}  {text}");

void Database()
{
    if (MusicDb.Find() is not { } file) { Say("no database"); return; }
    var w = Stopwatch.StartNew();
    var s = MusicDb.Read(file);
    Say($"read in {w.ElapsedMilliseconds} ms: {s.Library.Count} songs, {s.Playlists.Count} playlists with {s.Playlists.Sum(p => p.Entries.Count)} entries");
    var all = s.Library.Concat(s.Playlists.SelectMany(p => p.Entries)).DistinctBy(e => e.TrackId).ToList();
    Say($"distinct {all.Count}; no title {all.Count(e => e.Title.Length == 0)}, no artist {all.Count(e => e.Artist.Length == 0)}, no album {all.Count(e => e.Album.Length == 0)}, no length {all.Count(e => e.Duration <= 0)}, favourites {all.Count(e => e.IsFavorite)}");
    Say($"catalogue id {all.Count(e => e.CatalogId != 0)}, album id {all.Count(e => e.CatalogAlbumId != 0)}, streamable {all.Count(e => e.IsStreamable)}, length over 20 min {all.Count(e => e.Duration > 1200)}");
    using var art = new AppleArtwork(MusicDb.Find);
    w.Restart();
    var found = all.Count(e => art.Find(e.TrackId) is { } f && File.Exists(f));
    Say($"covers {found} in {w.ElapsedMilliseconds} ms");
}

// The Mac app's matching records, brought to this computer. Without --write it only tells what would happen.
void Import()
{
    var write = args.Contains("--write");
    var a = args.Skip(1).Where(x => x != "--write").ToList();
    if (a.Count != 4) { Say("import <macFolder> <macRoot> <windowsRoot> <dataFolder> [--write]"); Environment.ExitCode = 1; return; }
    // The app keeps these files in memory and would write over what is imported.
    if (write && new[] { "LosslessCompanion", "Lossless Companion" }.Any(n => Process.GetProcessesByName(n).Length > 0)) { Say("Lossless Companion is running. Quit it first."); Environment.ExitCode = 1; return; }
    try
    {
        MusicSnapshot? music = MusicDb.Find() is { } db ? MusicDb.Read(db) : Store.Read<MusicSnapshot>(Path.Combine(a[3], "music-library-v1.json"));
        if (music == null) Say("no Apple Music library: links are kept by their text only");
        var result = MacImport.Run(a[0], a[1], a[2], a[3], music ?? new());
        foreach (var line in result.Report()) Console.WriteLine(line);
        if (!write) { Say("nothing written; add --write to import"); return; }
        Say(MacImport.Write(a[3], result, DateTime.Now) is { } backup ? $"written; the files from before are in {backup}" : "nothing to change");
    }
    catch (Exception e) when (e is IOException or InvalidDataException or UnauthorizedAccessException) { Say(e.Message); Environment.ExitCode = 1; }
}

// How the playlists are stored, for when Apple changes it. Sizes, kinds and ids; names only of Apple's own lists.
void Lists()
{
    if (MusicDb.Find() is not { } file) { Say("no database"); return; }
    using var f = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
    var raw = new byte[f.Length]; f.ReadExactly(raw);
    var d = MusicDb.Inflate(raw);
    uint U(int at) => BitConverter.ToUInt32(d, at);
    var songs = new HashSet<ulong>();
    var lists = new List<(int At, int Size, List<(uint Kind, int At, int Size)> Parts)>();
    var inList = false;
    for (var at = 0; at + 16 <= d.Length;)
    {
        var name = System.Text.Encoding.ASCII.GetString(d, at, 4);
        var size = (int)U(at + (name == "boma" ? 8 : 4));
        if (size < 8 || size > d.Length - at) { Say($"stopped at {at} of {d.Length}: {name} {size}"); break; }
        if (name == "boma") { if (inList) lists[^1].Parts.Add((U(at + 12), at, size)); }
        else
        {
            if (name == "itma") songs.Add(BitConverter.ToUInt64(d, at + 16));
            if (inList = name == "lpma") lists.Add((at, size, []));
        }
        at += size;
    }
    Say($"{songs.Count} songs, {lists.Count} lists");
    var report = MusicDb.Describe(d);
    foreach (var (l, i) in report.Lists.Select((l, i) => (l, i)))
        Say($"list {i + 1}: kind {l.Kind}, {(l.HasParent ? "in a folder" : "top level")}, smart {(l.Smart ? "yes" : "no")}, songs {l.Songs}, favourites {l.Favorites}, name length {l.NameLength}"
            + (l.Name == null ? "" : $", name \"{l.Name}\"") + (l.Chosen ? "  <- favourites" : ""));
    Say($"favourite songs {report.FavoriteSongs}; favourites list: {report.Favourites}");
    foreach (var (l, i) in lists.Select((l, i) => (l, i)))
        Say($"list {i + 1}: {l.Size} bytes, " + string.Join(", ", l.Parts.GroupBy(p => p.Kind).Select(g => $"kind {g.Key} x{g.Count()} of {string.Join('/', g.Select(p => p.Size).Distinct().Take(4))}")) + " | " + Convert.ToHexString(d, l.At + 16, Math.Min(l.Size - 16, 96)));
    foreach (var g in lists.SelectMany(l => l.Parts).Where(p => p.Kind is not (200 or 201 or 202)).GroupBy(p => p.Kind))
    {
        var hits = Enumerable.Range(12, Math.Max(0, g.Min(p => p.Size) - 20)).Select(o => (o, g.Count(p => songs.Contains(BitConverter.ToUInt64(d, p.At + o))))).Where(h => h.Item2 > 0).ToList();
        if (hits.Count > 0) Say($"kind {g.Key}: song ids at " + string.Join(", ", hits.Select(h => $"{h.o} in {h.Item2} of {g.Count()}")) + " | first " + Convert.ToHexString(d, g.First().At, Math.Min(g.First().Size, 80)));
    }
}

// A sine at -70 dBFS: far below any music, enough to see that samples move.
string Tone(string folder, int rate, int bits, double seconds, double from = 0)
{
    var path = Path.Combine(folder, $"tone-{rate}-{bits}-{from}.wav");
    int bytes = bits / 8, frames = (int)(rate * seconds);
    using var w = new BinaryWriter(File.Create(path));
    w.Write("RIFF"u8); w.Write(36 + frames * 2 * bytes); w.Write("WAVEfmt "u8); w.Write(16); w.Write((short)1); w.Write((short)2);
    w.Write(rate); w.Write(rate * 2 * bytes); w.Write((short)(2 * bytes)); w.Write((short)bits); w.Write("data"u8); w.Write(frames * 2 * bytes);
    var peak = Math.Pow(10, -70 / 20.0) * (1L << (bits - 1));
    for (var i = 0; i < frames; i++)
    {
        var v = (int)Math.Round(peak * Math.Sin(2 * Math.PI * 440 * (i + from * rate) / rate));
        for (var c = 0; c < 2; c++) for (var b = 0; b < bytes; b++) w.Write((byte)(v >> (8 * b)));
    }
    return path;
}

async Task Dac()
{
    foreach (var d in AudioFiles.Devices())
        Say($"{(d.IsDefault ? "*" : " ")} {d.Name}: 16-bit rates {Rates(d.Id, 16)}, 24-bit {Rates(d.Id, 24)}");
    var folder = Directory.CreateTempSubdirectory("lc-check-").FullName;
    using var engine = new LocalEngine();
    engine.SetOutput("", new());
    var token = 0L;
    try
    {
        foreach (var (rate, bits) in new[] { (44100, 16), (48000, 16), (48000, 24), (88200, 24), (96000, 24), (176400, 24), (192000, 24), (352800, 24), (384000, 24), (44100, 24) })
        {
            var path = Tone(folder, rate, bits, 2.5);
            var w = Stopwatch.StartNew();
            engine.Play(path, 0, ++token);
            var started = await Until(() => engine.State is { State: EngineState.Playing, Position: > 0 } or { State: EngineState.Failed }, 5);
            var opened = w.ElapsedMilliseconds;
            var s = engine.State;
            if (!started || s.State == EngineState.Failed) { Say($"{rate}/{bits}: {s.State} {s.Error} 0x{s.HResult:X8}"); continue; }
            var p0 = s.Position; w.Restart();
            await Task.Delay(1200);
            s = engine.State;
            Say($"{rate}/{bits}: first sound after {opened} ms; out {s.Output?.SampleRate}/{s.Output?.ValidBits} in {s.Output?.ContainerBits}, exclusive {s.Output?.IsExclusive}, bit-perfect {s.Output?.IsBitPerfect}, buffer {s.Output?.BufferMs:0.#} ms, underruns {s.Output?.Underruns}, speed {(s.Position - p0) / w.Elapsed.TotalSeconds:0.000}");
        }
        // Two files that are one tone: the second has to follow without the device closing.
        string a = Tone(folder, 96000, 24, 2), b = Tone(folder, 96000, 24, 2, 2);
        engine.Play(a, 0, ++token);
        engine.SetNext(b, ++token);
        var joined = await Until(() => engine.State.Token == token, 5);
        Say($"gapless: went on {joined}, underruns {engine.State.Output?.Underruns}, position {engine.State.Position:0.000}");
        engine.Pause(); await Task.Delay(300);
        var held = engine.State;
        await Task.Delay(300);
        Say($"pause: {held.State}, moved {engine.State.Position - held.Position:0.000} s");
        var r = Stopwatch.StartNew();
        engine.Seek(0.5); engine.Resume();
        await Until(() => engine.State is { State: EngineState.Playing, Position: > 0.5 }, 3);
        Say($"seek and resume: {r.ElapsedMilliseconds} ms, position {engine.State.Position:0.000}");
        engine.Release();
        r.Restart(); await Until(() => engine.State.Output == null, 3);
        Say($"release: {r.ElapsedMilliseconds} ms, state {engine.State.State}");
        r.Restart(); engine.Resume(); await Until(() => engine.State is { State: EngineState.Playing, Output: not null }, 3);
        Say($"resume after release: {r.ElapsedMilliseconds} ms, position {engine.State.Position:0.000}");
        r.Restart(); await engine.StopAsync();
        Say($"stop: {r.ElapsedMilliseconds} ms");
        engine.SetOutput("", new() { IsExclusive = false });
        engine.Play(a, 0, ++token);
        await Until(() => engine.State is { State: EngineState.Playing, Position: > 0 } or { State: EngineState.Failed }, 5);
        var h = engine.State;
        Say($"shared: {h.State} {h.Error}, out {h.Output?.SampleRate}/{h.Output?.ValidBits}, resampled {h.Output?.IsResampled}");
        await engine.StopAsync();
    }
    finally { Directory.Delete(folder, true); }
}

static string Rates(string id, int bits)
{
    var mask = Native.lc_device_rates(id, bits);
    return mask <= 0 ? mask.ToString() : string.Join(" ", AudioFiles.Rates.Where((_, i) => (mask >> i & 1) != 0).Select(r => r / 1000.0));
}

async Task Bridge()
{
    using var bridge = new ExclusiveBridge();
    bridge.Changed += () => Say(Describe(bridge.Status));
    bridge.Start();
    await Task.Delay(4000);
    Say($"installed {ExclusiveBridge.IsInstalled}, last {Describe(bridge.Status)}");
}

static string Describe(BridgeStatus? b) => b == null ? "no bridge" : $"{b.State}, on {b.IsEnabled}, {b.Format} {b.SampleRate} Hz, buffer {b.BufferMs} ms, resampling {b.AllowsResampling}, 0x{b.HResult:X8}";

async Task Watch(double seconds)
{
    using var bridge = new ExclusiveBridge();
    bridge.Start();
    using var music = new AppleMusicTransport(bridge);
    music.Changed += () => { var c = music.Current; Say(c == null ? "nothing" : $"playing {c.IsPlaying}, stopped {c.IsStopped}, at {c.Position:0.00} of {c.Duration:0.00}"); };
    await Task.Delay(TimeSpan.FromSeconds(seconds));
}

async Task Play(int count, int seed)
{
    if (MusicDb.Find() is not { } file) { Say("no database"); return; }
    using var bridge = new ExclusiveBridge();
    bridge.Changed += () => Say("    bridge " + Describe(bridge.Status));
    bridge.Start();
    using var music = new AppleMusicTransport(bridge);
    await Task.Delay(1500);
    if (music.Current is { IsPlaying: true }) { Say("Apple Music is playing already, so nothing was tried"); return; }
    var random = new Random(seed);
    var songs = MusicDb.Read(file).Library.Where(e => e.IsStreamable).OrderBy(_ => random.Next()).Take(count).ToList();
    foreach (var (e, i) in songs.Select((e, i) => (e, i)))
    {
        var w = Stopwatch.StartNew();
        try
        {
            using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(30));
            await music.PlayAsync(QueueItem.Of(e, null, PlaybackRoute.AppleMusic, ""), null, SongChange.Cut, limit.Token);
            var c = music.Current;
            Say($"song {i + 1}: started after {w.ElapsedMilliseconds} ms, right song {c?.Matches(e)}, at {c?.Position:0.00}, length {c?.Duration:0.00} for {e.Duration:0.00}");
            await Task.Delay(2500);
            var target = Math.Min(60, e.Duration / 2);
            w.Restart(); await music.SeekAsync(target);
            await Task.Delay(1000);
            Say($"song {i + 1}: seek to {target:0.0} took {w.ElapsedMilliseconds - 1000} ms, now {music.Current?.Position:0.00}, playing {music.Current?.IsPlaying}");
        }
        catch (Exception x) when (x is StreamException or OperationCanceledException) { Say($"song {i + 1}: {x.GetType().Name} {x.Message}"); }
        w.Restart(); await music.ReleaseAsync(true);
        Say($"song {i + 1}: paused and free after {w.ElapsedMilliseconds} ms, bridge {Describe(bridge.Status)}");
    }
}

static async Task<bool> Until(Func<bool> done, double seconds)
{
    for (var w = Stopwatch.StartNew(); !done(); await Task.Delay(5)) if (w.Elapsed.TotalSeconds > seconds) return false;
    return true;
}
