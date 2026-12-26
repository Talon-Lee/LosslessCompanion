using System.Diagnostics;
using Avalonia.Threading;

namespace LosslessCompanion.UI;

/// <summary>
/// Goes through the steps in the file that LC_STEPS names, one on each line, and notes what the player did in a file beside it. Besides those of
/// <see cref="Steps"/>: folder=D:\Music ready mix=LSL,7 near=6 until=playing until=index:1 until=idle toggle next previous stop devices exclusive=off state memory wait=500
/// shot=C:\a.png quit. L is a local song and S one from Apple Music, G two of one local album and A two of one album in Apple Music. No names are written.
/// </summary>
public static class Rehearsal
{
    private static readonly Stopwatch clock = Stopwatch.StartNew();
    private static string log = "";
    private static string last = "";
    private static double beat;
    private static AppModel M => App.Model;

    public static void Begin()
    {
        if (Environment.GetEnvironmentVariable("LC_STEPS") is not { Length: > 0 } file || !File.Exists(file)) return;
        log = file + ".log";
        File.WriteAllText(log, "");
        var timer = new DispatcherTimer(DispatcherPriority.Normal) { Interval = TimeSpan.FromMilliseconds(15) };
        timer.Tick += (_, _) => Watch();
        beat = clock.Elapsed.TotalMilliseconds;
        timer.Start();
        _ = Run(File.ReadAllLines(file));
    }

    private static void Say(string text) => File.AppendAllText(log, $"{clock.Elapsed.TotalSeconds,9:0.000}  {text}{Environment.NewLine}");

    /// <summary>Every change of what plays, and every moment in which the window could not have answered.</summary>
    private static void Watch()
    {
        var t = clock.Elapsed.TotalMilliseconds;
        if (t - beat > 120) Say($"interface busy for {t - beat:0} ms");
        beat = t;
        var (p, e, c, b) = (M.Player, M.Engine.State, M.Stream.Current, M.Bridge.Status);
        var now = $"player {p.Status} {p.Route} {p.Index + 1}/{p.Queue.Count}{(p.IsHandingOver ? " handing over" : "")} | engine {e.State} {(e.Error == default ? "" : $"{e.Error} 0x{e.HResult:X8} ")}{(e.Output is { } o ? $"{o.SampleRate}/{o.ValidBits} exclusive {o.IsExclusive} exact {o.IsBitPerfect} underruns {o.Underruns}" : "closed")}"
            + $" | music {(c == null ? "-" : c.IsPlaying ? "plays" : "rests")} right {(c != null && p.Current?.Stream is { } s ? c.Matches(s) : null)} | bridge {(b == null ? "-" : $"{b.State} {b.SampleRate}")}{(p.Message is { } m ? " | " + m : "")}";
        if (now == last) return;
        last = now;
        Say($"{now} | at {p.Elapsed:0.00}, engine {e.Position:0.00}, music {c?.Position:0.00}");
    }

    private static async Task Run(string[] lines)
    {
        foreach (var line in lines.Select(l => l.Trim()).Where(l => l.Length > 0 && l[0] != '#'))
        {
            var (name, value) = line.Split('=', 2) is [var n, var v] ? (n, v) : (line, "");
            Say("> " + name + (name is "folder" or "shot" || value.Length == 0 ? "" : "=" + value));
            try
            {
                switch (name)
                {
                    case "folder": M.SetFolders([value]); break;
                    case "ready": await Ready(); break;
                    case "mix": Mix(value.Split(',')); break;
                    case "near": M.Player.Seek(Math.Max(0, M.Player.Duration - Steps.Number(value))); break;
                    case "until": await Until(value); break;
                    case "toggle": M.Player.TogglePause(); break;
                    case "next": M.Player.Next(); break;
                    case "previous": M.Player.Previous(); break;
                    case "stop": M.Player.Stop(); break;
                    case "devices": M.RefreshDevices(); Say($"{M.Devices.Count} devices, exclusive {M.Output.IsExclusive}, rates for 16 bit 0x{M.Capabilities?.Rates16:X} and 24 bit 0x{M.Capabilities?.Rates24:X}"); break;
                    case "exclusive": M.SetOutput(M.Output with { IsExclusive = value != "off" }); break;
                    case "state": last = ""; Watch(); break;
                    case "memory": Memory(); break;
                    case "wait": await Task.Delay(int.Parse(value)); break;
                    case "shot": Steps.Draw(value); break;
                    case "quit": if (M.Player.Route == PlaybackRoute.AppleMusic) await M.Stream.PauseAsync(); Platform.Quit(); break;
                    default: if (!Steps.Do(name, value)) Say("no such step"); break;
                }
            }
            catch (Exception e) { Say($"{e.GetType().Name}: {e.Message}"); Log.Error("Rehearsal", e); }
            await Task.Delay(50);
        }
        Say("done");
    }

    private static void Memory()
    {
        using var p = Process.GetCurrentProcess();
        var g = GC.GetGCMemoryInfo();
        Say($"memory {p.WorkingSet64 >> 20} MB, private {p.PrivateMemorySize64 >> 20}, managed {GC.GetTotalMemory(false) >> 20} of {g.TotalCommittedBytes >> 20}, in use {GC.GetTotalMemory(true) >> 20}, collections {GC.CollectionCount(0)}/{GC.CollectionCount(1)}/{GC.CollectionCount(2)}, covers {ArtworkStore.Size >> 20}; processor {p.TotalProcessorTime.TotalSeconds:0.0} s, {p.Threads.Count} threads");
    }

    private static async Task Ready()
    {
        var w = Stopwatch.StartNew();
        await Task.Delay(500);
        while ((M.IsLoading || M.MusicSync == SyncState.Working) && w.Elapsed.TotalSeconds < 600) await Task.Delay(50);
        Say($"ready after {w.Elapsed.TotalSeconds:0.0} s: {M.Library.Tracks.Count} local songs, {M.Index.Albums.Count} albums; Apple Music {M.MusicSync}: {M.Music.Library.Count} songs, "
            + $"{M.Music.Playlists.Count} playlists with {M.Music.Playlists.Sum(p => p.Entries.Count)} entries, {M.Music.Library.Count(e => e.IsStreamable)} to stream; {M.Coverage.Matched} of {M.Coverage.Total} matched");
    }

    private static async Task Until(string what)
    {
        var w = Stopwatch.StartNew();
        bool Done() => what switch
        {
            "playing" => M.Player.Status == PlaybackStatus.Playing,
            "paused" => M.Player.Status == PlaybackStatus.Paused,
            "idle" => M.Player.Status == PlaybackStatus.Idle,
            _ => M.Player.Index + 1 == int.Parse(what.Split(':')[1]) && M.Player.Status == PlaybackStatus.Playing,
        };
        while (!Done()) { if (w.Elapsed.TotalSeconds > 60) { Say("not within a minute"); return; } await Task.Delay(10); }
        Say($"reached after {w.ElapsedMilliseconds} ms");
    }

    private static void Mix(string[] value)
    {
        var random = new Random(value.Length > 1 ? int.Parse(value[1]) : 1);
        T Any<T>(IReadOnlyList<T> from) => from[random.Next(from.Count)];
        var streams = M.Music.Library.Where(e => e.IsStreamable && e.Duration > 60).ToList();
        var local = M.Library.Tracks.Where(t => t.Duration > 60).ToList();
        var items = new List<QueueItem>();
        foreach (var c in value[0])
            switch (c)
            {
                case 'L': items.Add(QueueItem.Of(Any(local))); break;
                case 'G': items.AddRange(Any(M.Index.Albums.Where(a => a.Tracks.Count > 1).ToList()).Tracks.Take(2).Select(t => QueueItem.Of(t))); break;
                case 'S': items.Add(Streamed(Any(streams))); break;
                case 'A': items.AddRange(Any(M.Index.MusicAlbums.Where(a => a.Entries.Count(e => e.IsStreamable) > 1).ToList()).Entries.Where(e => e.IsStreamable).Take(2).Select(Streamed)); break;
            }
        M.Player.Play(items, 0);
        static QueueItem Streamed(MusicEntry e) => QueueItem.Of(e, M.Match(e)?.Track, PlaybackRoute.AppleMusic, "");
    }
}
