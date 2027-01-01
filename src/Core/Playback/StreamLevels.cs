using System.Buffers.Binary;
using System.Diagnostics;
using System.IO.MemoryMappedFiles;

namespace LosslessCompanion;

/// <summary>
/// How loud Apple Music is on the DAC. An exclusive stream passes by the mixer of Windows, so nobody can measure it but AMExclusive, which writes one entry
/// for every 10 ms into a small shared block. One without our change does not, and then there is nothing to read.
/// </summary>
public sealed class StreamLevels(Func<byte[], bool>? read = null, Func<long>? clock = null) : IDisposable
{
    public const string Name = @"Local\AppleMusicExclusive.Levels.v1";
    public const int Header = 32, Entries = 64, EntrySize = 16, Size = Header + Entries * EntrySize;
    public const uint Magic = 0x564C4D41, Version = 1;
    /// <summary>After this long without sound the needles fall.</summary>
    private const double Stale = 0.15, TryAgain = 2;

    private readonly byte[] block = new byte[Size];
    private readonly Func<long> clock = clock ?? Stopwatch.GetTimestamp;
    private MemoryMappedFile? file;
    private MemoryMappedViewAccessor? view;
    private long triedAt = long.MinValue, seen = -1;
    private double power;
    private int parts;
    /// <summary>Said once each, so that a meter that lies still can be told from levels that do not come.</summary>
    private bool saidMissing, saidHeard;
    public LoudnessReference Reference { get; } = new();

    private bool ReadShared(byte[] into)
    {
        if (!OperatingSystem.IsWindows()) return false;
        if (view == null)
        {
            var now = clock();
            if (triedAt != long.MinValue && now - triedAt < TryAgain * Stopwatch.Frequency) return false;
            triedAt = now;
            try
            {
                file = MemoryMappedFile.OpenExisting(Name, MemoryMappedFileRights.Read);
                view = file.CreateViewAccessor(0, Size, MemoryMappedFileAccess.Read);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException)
            {
                if (!saidMissing) Log.Write($"Levels of Apple Music: not shared ({e.GetType().Name})");
                saidMissing = true;
                Close();
                return false;
            }
            Log.Write("Levels of Apple Music: shared");
            saidHeard = false;
        }
        return view.ReadArray(0, into, 0, Size) == Size;
    }

    /// <summary>What is heard now, linear. Silence while nothing plays, null when AMExclusive does not say.</summary>
    public (float Left, float Right)? Now()
    {
        if (!(read ?? ReadShared)(block)) return null;
        ReadOnlySpan<byte> b = block;
        if (BinaryPrimitives.ReadUInt32LittleEndian(b) != Magic || BinaryPrimitives.ReadUInt32LittleEndian(b[4..]) != Version
            || BinaryPrimitives.ReadUInt32LittleEndian(b[8..]) != Entries || BinaryPrimitives.ReadUInt32LittleEndian(b[12..]) != EntrySize) return null;
        var written = BinaryPrimitives.ReadInt64LittleEndian(b[16..]);
        var now = clock();
        // One slot is left out: it may be written over just now.
        var oldest = Math.Max(0, written - Entries + 1);
        if (seen > written) seen = -1;
        // The latest entry whose time has come, and the one before it: 20 ms, as for local files.
        var last = written - 1;
        while (last >= oldest && At(b, last) > now) last--;
        for (var n = Math.Max(oldest, seen + 1); n <= last; n++) Learn(b, n);
        seen = Math.Max(seen, last);
        if (last < oldest || now - At(b, last) > Stale * Stopwatch.Frequency) return (0, 0);
        double l = 0, r = 0;
        var count = 0;
        for (var n = last; n >= oldest && count < 2; n--, count++) { var (x, y) = Level(b, n); l += x * x; r += y * y; }
        if (!saidHeard && l + r > 0)
        {
            saidHeard = true;
            Log.Write($"Levels of Apple Music: first one {10 * Math.Log10((l + r) / 2 / count):0.0} dB, {written} written, {(now - At(b, last)) * 1000.0 / Stopwatch.Frequency:0} ms old");
        }
        return ((float)Math.Sqrt(l / count), (float)Math.Sqrt(r / count));
    }

    private static int Offset(long n) => Header + (int)(n % Entries) * EntrySize;
    private static long At(ReadOnlySpan<byte> b, long n) => BinaryPrimitives.ReadInt64LittleEndian(b[Offset(n)..]);
    private static (double, double) Level(ReadOnlySpan<byte> b, long n)
    {
        static double Sane(float v) => float.IsFinite(v) ? Math.Clamp(v, 0, 1) : 0;
        return (Sane(BinaryPrimitives.ReadSingleLittleEndian(b[(Offset(n) + 8)..])), Sane(BinaryPrimitives.ReadSingleLittleEndian(b[(Offset(n) + 12)..])));
    }

    /// <summary>In the same windows of 50 ms as the files, so that both come to the same 0 VU.</summary>
    private void Learn(ReadOnlySpan<byte> b, long n)
    {
        var (l, r) = Level(b, n);
        power += (l * l + r * r) / 2;
        if (++parts < 5) return;
        Reference.Add(power / parts);
        (power, parts) = (0, 0);
    }

    /// <summary>After Apple Music has ended, a new one makes a new block.</summary>
    public void Close()
    {
        view?.Dispose();
        file?.Dispose();
        (view, file, seen) = (null, null, -1);
    }

    public void Dispose() => Close();
}

/// <summary>
/// How loud the loud parts of a song are, for a song that cannot be read beforehand: found while it plays, as the 90th percentile of all audible moments.
/// It starts from the song before, which is mostly of the same kind, and moves so slowly that the needles do not show it.
/// </summary>
public sealed class LoudnessReference
{
    private const int Floor = -60;
    /// <summary>A level of today's records, until a first song has been heard. What is assumed for a song fades within half a minute.</summary>
    private const double Start = -14, Assumed = 100, Fade = 200, Ease = 0.03;
    private readonly int[] counts = new int[-Floor + 1];
    private string? song;
    private double assumed = Start;
    private int total;
    public double Value { get; private set; } = Start;

    public void Follow(string? key)
    {
        if (key == song) return;
        song = key;
        Array.Clear(counts);
        (assumed, total) = (Value, 0);
    }

    public void Add(double power)
    {
        if (power <= 1e-6) return;
        counts[(int)Math.Round(Math.Clamp(10 * Math.Log10(power), Floor, 0)) - Floor]++;
        total++;
        var (i, above) = (counts.Length - 1, 0);
        while (i > 0 && (above + counts[i]) * 10 < total) above += counts[i--];
        var weight = Assumed * Math.Exp(-total / Fade);
        Value += ((assumed * weight + (i + Floor) * total) / (weight + total) - Value) * Ease;
    }
}
