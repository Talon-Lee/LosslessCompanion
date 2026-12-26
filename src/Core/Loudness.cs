using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;

namespace LosslessCompanion;

/// <summary>RMS and peak of a song every 50 ms, for the waveform, the VU meters of streamed songs and the reference of 0 VU.</summary>
public sealed class LoudnessProfile
{
    public const double Window = 0.05;
    private const float Floor = -90;
    private readonly byte[] planes;
    public int Count { get; }
    public double Duration => Count * Window;

    private LoudnessProfile(byte[] data, int count) { planes = data; Count = count; }

    private static float Decibels(byte b) => b == 0 ? float.NegativeInfinity : Floor + (b - 1) * -Floor / 254;
    public float Rms(int channel, int i) => Decibels(planes[channel * Count + i]);
    public float Peak(int channel, int i) => Decibels(planes[(channel + 2) * Count + i]);

    public static unsafe LoudnessProfile? Analyze(string path, double duration, CancellationToken cancel)
    {
        var cap = (int)(duration / Window) + 400;
        var data = new byte[cap * 4];
        var stop = 0;
        int n;
        fixed (byte* p = data)
        {
            var flag = &stop;
            using var _ = cancel.Register(() => Volatile.Write(ref *flag, 1));
            n = Native.lc_loudness(path, p, cap, flag);
        }
        if (n <= 0 || cancel.IsCancellationRequested) return null;
        n = Math.Min(n, cap);
        var packed = new byte[n * 4];
        for (var c = 0; c < 4; c++) data.AsSpan(c * cap, n).CopyTo(packed.AsSpan(c * n));
        return new(packed, n);
    }

    public static LoudnessProfile? Load(string path, double duration, CancellationToken cancel)
    {
        FileInfo f = new(path);
        if (!f.Exists) return null;
        // A changed file gets another name in the cache.
        var key = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes($"{path}|{f.LastWriteTimeUtc.Ticks}|{f.Length}")).AsSpan(0, 16));
        var cache = Path.Combine(AppPaths.Loudness, key + ".loud");
        try
        {
            if (File.Exists(cache) && File.ReadAllBytes(cache) is { Length: > 8 } saved && saved.AsSpan(0, 4).SequenceEqual("LUF1"u8))
            {
                var n = BinaryPrimitives.ReadInt32LittleEndian(saved.AsSpan(4));
                if (n > 0 && saved.Length == 8 + n * 4) return new(saved[8..], n);
            }
        }
        catch (IOException) { }
        if (Analyze(path, duration, cancel) is not { } p) return null;
        try
        {
            Directory.CreateDirectory(AppPaths.Loudness);
            var data = new byte[8 + p.planes.Length];
            "LUF1"u8.CopyTo(data);
            BinaryPrimitives.WriteInt32LittleEndian(data.AsSpan(4), p.Count);
            p.planes.CopyTo(data, 8);
            File.WriteAllBytes(cache, data);
        }
        catch (IOException) { }
        return p;
    }

    private float? reference;
    /// <summary>How loud the loud parts are, in dBFS: the 90th percentile of all audible windows. The meters set 0 VU 2 dB above it.</summary>
    public float Reference => reference ??= FindReference();

    private float FindReference()
    {
        var levels = new List<double>(Count);
        for (var i = 0; i < Count; i++)
        {
            var power = (Power(0, i) + Power(1, i)) / 2;
            if (power > 1e-6) levels.Add(10 * Math.Log10(power));
        }
        if (levels.Count == 0) return -18;
        levels.Sort();
        return (float)levels[Math.Min(levels.Count - 1, levels.Count * 9 / 10)];
    }

    private double Power(int channel, int i) { var b = planes[channel * Count + i]; return b == 0 ? 0 : Math.Pow(10, Decibels(b) / 10); }

    /// <summary>Levels at a moment, linear, for songs whose samples cannot be read while they play.</summary>
    public (float Left, float Right) LevelsAt(double seconds)
    {
        var i = (int)(seconds / Window);
        if (i < 0 || i >= Count) return (0, 0);
        return (MathF.Pow(10, Rms(0, i) / 20), MathF.Pow(10, Rms(1, i) / 20));
    }

    /// <summary>Heights between 0 and 1. The mean energy of each part, spread over the dynamic range of the song itself:
    /// with peaks, every bar of a compressed pop song would reach the top.</summary>
    public float[] Bars(int count)
    {
        if (count <= 0 || Count == 0) return [];
        var levels = new double[count];
        for (var b = 0; b < count; b++)
        {
            int from = (int)((long)b * Count / count), to = Math.Min(Count, Math.Max(from + 1, (int)((long)(b + 1) * Count / count)));
            double sum = 0;
            for (var i = from; i < to; i++) sum += (Power(0, i) + Power(1, i)) / 2;
            levels[b] = sum > 0 ? Math.Max(Floor, 10 * Math.Log10(sum / (to - from))) : Floor;
        }
        var top = levels.Max();
        if (top <= Floor) return Enumerable.Repeat(0.04f, count).ToArray();
        var audible = levels.Where(l => l > Floor).Order().ToArray();
        var quiet = audible.Length == 0 ? top : audible[audible.Length / 10];
        var range = Math.Clamp(top - quiet + 3, 8, 30);
        return levels.Select(l => (float)Math.Clamp(1 - (top - l) / range, 0.04, 1)).ToArray();
    }
}

/// <summary>Prepares the song that plays and the one after it: from memory, then from disk, and only then by reading the file.</summary>
public sealed class LoudnessStore(Action<Action> post)
{
    private readonly Dictionary<string, LoudnessProfile> memory = new(Paths.Comparer);
    private readonly List<string> recent = [];
    private readonly HashSet<string> failed = new(Paths.Comparer);
    private CancellationTokenSource cancel = new();
    private string wanted = "";
    public event Action? Changed;

    public LoudnessProfile? Profile(string? path) => path != null && memory.TryGetValue(path, out var p) ? p : null;
    public bool HasFailed(string path) => failed.Contains(path);

    public void Want(IReadOnlyList<LibraryTrack> tracks)
    {
        var key = string.Join('\n', tracks.Select(t => t.Path));
        if (key == wanted) return;
        wanted = key;
        cancel.Cancel();
        cancel = new();
        var token = cancel.Token;
        var pending = tracks.Where(t => !memory.ContainsKey(t.Path) && !failed.Contains(t.Path)).ToList();
        if (pending.Count == 0) return;
        new Thread(() =>
        {
            foreach (var t in pending)
            {
                var p = LoudnessProfile.Load(t.Path, t.Duration, token);
                if (token.IsCancellationRequested) return;
                post(() => Finish(t.Path, p));
            }
        }) { IsBackground = true, Priority = ThreadPriority.BelowNormal, Name = "Loudness" }.Start();
    }

    private void Finish(string path, LoudnessProfile? p)
    {
        if (p == null) failed.Add(path);
        else
        {
            memory[path] = p;
            recent.Remove(path);
            recent.Add(path);
            while (recent.Count > 6) { memory.Remove(recent[0]); recent.RemoveAt(0); }
        }
        Changed?.Invoke();
    }
}
