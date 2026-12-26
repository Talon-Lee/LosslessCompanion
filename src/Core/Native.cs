using System.Runtime.InteropServices;
using System.Text;

namespace LosslessCompanion;

public enum CodecKind { LosslessInteger, LosslessFloat, Lossy, Dsd }
public enum EngineState { Stopped, Opening, Playing, Paused, Failed }
public enum EngineError { None, File, NoDevice, DeviceInUse, ExclusiveDenied, Format, DeviceLost, Output }

/// <summary>P/Invoke surface of lcaudio. The layouts mirror native/src/lcengine.h.</summary>
public static unsafe partial class Native
{
    private const string Lib = "lcaudio";

    [StructLayout(LayoutKind.Sequential, Pack = 8)]
    public struct Info
    {
        public double Duration;
        public long TotalFrames;
        public int SampleRate, Bits, Channels, Kind, Bitrate, HasCover;
        public fixed byte Codec[24];
        public fixed byte Container[24];
    }

    [StructLayout(LayoutKind.Sequential, Pack = 8)]
    public struct State
    {
        public int PlayState, Error;
        public long Token, EndedToken;
        public double Position, Duration;
        public int SrcRate, SrcBits, SrcKind, SrcChannels;
        public int OutRate, OutValidBits, OutContainerBits, OutExclusive;
        public int Resampled, BitPerfect, BufferFrames, Underruns, HResult, DeviceGeneration, NextQueued, Reserved;
        public fixed byte Device[256];
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct Levels { public float RmsL, RmsR, PeakL, PeakR; }

    [StructLayout(LayoutKind.Sequential)]
    public struct Device
    {
        public fixed byte Id[512];
        public fixed byte Name[256];
        public int IsDefault, Reserved;
    }

    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] public static partial int lc_probe(string path, out Info info, delegate* unmanaged[Cdecl]<nint, byte*, byte*, void> tags, nint ctx);
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] public static partial int lc_cover(string path, byte* buffer, int cap);
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] public static partial int lc_check(string path);
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] public static partial int lc_loudness(string path, byte* planes, int cap, int* cancel);
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] public static partial long lc_md5(string path, byte* md5, byte* stored, int* cancel);
    [LibraryImport(Lib)] public static partial int lc_devices(Device* list, int cap);
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] public static partial int lc_device_rates(string id, int bits);
    [LibraryImport(Lib)] public static partial nint lc_create();
    [LibraryImport(Lib)] public static partial void lc_destroy(nint e);
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] public static partial void lc_set_output(nint e, string device, int exclusive, int bufferMs, int allowConversion, int leadInMs);
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] public static partial void lc_play(nint e, string path, double start, long token, int paused);
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] public static partial void lc_set_next(nint e, string path, long token);
    [LibraryImport(Lib)] public static partial void lc_pause(nint e);
    [LibraryImport(Lib)] public static partial void lc_resume(nint e);
    [LibraryImport(Lib)] public static partial void lc_seek(nint e, double seconds);
    [LibraryImport(Lib)] public static partial void lc_stop(nint e);
    [LibraryImport(Lib)] public static partial void lc_release(nint e);
    [LibraryImport(Lib)] public static partial void lc_set_volume(nint e, float linear);
    [LibraryImport(Lib)] public static partial void lc_state(nint e, out State s);
    [LibraryImport(Lib)] public static partial void lc_levels(nint e, out Levels v);

    public static string Text(byte* p, int cap)
    {
        var span = new ReadOnlySpan<byte>(p, cap);
        var end = span.IndexOf((byte)0);
        return Encoding.UTF8.GetString(end < 0 ? span : span[..end]);
    }
}

public sealed record FileInfoResult(double Duration, long Frames, int SampleRate, int Bits, int Channels, CodecKind Kind, string Codec, bool HasCover, Dictionary<string, string> Tags);
public sealed record AudioDevice(string Id, string Name, bool IsDefault);

public static unsafe class AudioFiles
{
    public static readonly int[] Rates = [44100, 48000, 88200, 96000, 176400, 192000, 352800, 384000, 705600, 768000];

    [UnmanagedCallersOnly(CallConvs = [typeof(System.Runtime.CompilerServices.CallConvCdecl)])]
    private static void OnTag(nint ctx, byte* key, byte* value)
    {
        var tags = (Dictionary<string, string>)GCHandle.FromIntPtr(ctx).Target!;
        var k = Marshal.PtrToStringUTF8((nint)key);
        var v = Marshal.PtrToStringUTF8((nint)value);
        if (!string.IsNullOrEmpty(k) && !string.IsNullOrWhiteSpace(v)) tags.TryAdd(k, v.Trim());
    }

    public static FileInfoResult? Probe(string path)
    {
        var tags = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var handle = GCHandle.Alloc(tags);
        try
        {
            if (Native.lc_probe(path, out var i, &OnTag, GCHandle.ToIntPtr(handle)) != 0) return null;
            return new(i.Duration, i.TotalFrames, i.SampleRate, i.Bits, i.Channels, (CodecKind)i.Kind, Native.Text(i.Codec, 24), i.HasCover != 0, tags);
        }
        finally { handle.Free(); }
    }

    /// <summary>The embedded cover, or null.</summary>
    public static byte[]? Cover(string path)
    {
        var size = Native.lc_cover(path, null, 0);
        if (size <= 0) return null;
        var data = new byte[size];
        fixed (byte* p = data) return Native.lc_cover(path, p, size) == size ? data : null;
    }

    /// <summary>MD5 of the decoded samples, and the one stored in the FLAC header when there is one.</summary>
    public static (string? Computed, string? Stored) Md5(string path)
    {
        byte* a = stackalloc byte[16], b = stackalloc byte[16];
        if (Native.lc_md5(path, a, b, null) < 0) return (null, null);
        var stored = Convert.ToHexString(new ReadOnlySpan<byte>(b, 16));
        return (Convert.ToHexString(new ReadOnlySpan<byte>(a, 16)), stored.Trim('0').Length == 0 ? null : stored);
    }

    public static List<AudioDevice> Devices()
    {
        var list = new Native.Device[32];
        var result = new List<AudioDevice>();
        fixed (Native.Device* p = list)
        {
            var n = Math.Min(Native.lc_devices(p, list.Length), list.Length);
            for (var i = 0; i < n; i++)
            {
                var id = Native.Text(p[i].Id, 512);
                if (id.Length > 0) result.Add(new(id, Native.Text(p[i].Name, 256), p[i].IsDefault != 0));
            }
        }
        return result;
    }
}
