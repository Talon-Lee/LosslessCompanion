using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;

namespace LosslessCompanion;

public enum BridgeState : ushort { Off, Requested, WaitingForStream, Probing, Initializing, AlignRetry, Active, DisablePending, Failed }

/// <summary>What AMExclusive reports about the output of Apple Music.</summary>
public sealed record BridgeStatus(BridgeState State, bool IsEnabled, int HResult, int BufferMs, bool AllowsResampling, int SampleRate, string Endpoint, string Format, string Detail)
{
    /// <summary>Its part inside the audio process of Apple Music is connected. Only our changed AMExclusive says so before the first song.</summary>
    public bool IsAttached { get; init; }
    /// <summary>The id Windows has for the device Apple Music opened, as <see cref="Endpoint"/> is only its name.</summary>
    public string EndpointId { get; init; } = "";
    public bool HoldsDevice => State is BridgeState.Initializing or BridgeState.AlignRetry or BridgeState.Active or BridgeState.DisablePending;
    public string Text => State switch
    {
        BridgeState.Active => L.T("Apple Music 獨佔輸出中"),
        BridgeState.Failed => L.T("Apple Music 無法獨佔這台裝置"),
        BridgeState.Off when !IsEnabled => L.T("Apple Music 獨佔已關閉"),
        BridgeState.Probing or BridgeState.Initializing or BridgeState.AlignRetry => L.T("Apple Music 正在取得裝置"),
        BridgeState.DisablePending => L.T("Apple Music 正在釋放裝置"),
        _ => L.T("等待 Apple Music 播放"),
    };
}

/// <summary>Version 2.3 of the AMExclusive wire format: one fixed message of 1680 bytes, little endian and without padding.</summary>
public static class BridgeProtocol
{
    public enum Kind : ushort { Hello = 1, HelloAck = 2, SetEnabled = 3, GetStatus = 4, StatusChanged = 5, Goodbye = 8, TransportIntent = 9, SetHardwareBuffer = 10, SetAllowResampling = 11 }
    public const int Size = 1680;
    private const uint Magic = 0x50494D41;
    private const ushort Major = 2, Minor = 3, Controller = 4;

    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    private unsafe struct Message
    {
        public uint Magic; public ushort Major, Minor, Type, Role; public uint Bytes; public Guid Request; public long Time;
        public uint SenderPid, UiPid, AgentPid; public ulong Generation; public ushort State, Error; public int HResult; public uint BufferMs;
        public byte Enabled, Resampling, Override16, Override24; public uint SampleRate;
        public fixed char EndpointId[256]; public fixed char EndpointName[128]; public fixed char Format[160]; public fixed char Detail[256];
    }

    public static unsafe byte[] Encode(Kind kind, bool enabled = false, int bufferMs = 0, bool resampling = false, string detail = "")
    {
        System.Diagnostics.Debug.Assert(sizeof(Message) == Size);
        Message m = default;
        m.Magic = Magic; m.Major = Major; m.Minor = Minor; m.Type = (ushort)kind; m.Role = Controller; m.Bytes = Size;
        m.Request = Guid.NewGuid(); m.Time = DateTime.UtcNow.ToFileTimeUtc(); m.SenderPid = (uint)Environment.ProcessId;
        m.Enabled = enabled ? (byte)1 : (byte)0; m.BufferMs = (uint)bufferMs; m.Resampling = resampling ? (byte)1 : (byte)0;
        detail.AsSpan().CopyTo(new Span<char>(m.Detail, 255));
        return MemoryMarshal.AsBytes(new ReadOnlySpan<Message>(in m)).ToArray();
    }

    public static unsafe BridgeStatus? Decode(ReadOnlySpan<byte> data)
    {
        if (data.Length != Size) return null;
        var m = MemoryMarshal.Read<Message>(data);
        if (m.Magic != Magic || m.Major != Major || m.Type is not ((ushort)Kind.StatusChanged or (ushort)Kind.HelloAck)) return null;
        static string Text(char* p, int max) { var s = new ReadOnlySpan<char>(p, max); var end = s.IndexOf('\0'); return new(end < 0 ? s : s[..end]); }
        return new((BridgeState)m.State, m.Enabled != 0, m.HResult, (int)m.BufferMs, m.Resampling != 0, (int)m.SampleRate, Text(m.EndpointName, 128), Text(m.Format, 160), Text(m.Detail, 256)) { IsAttached = m.AgentPid != 0, EndpointId = Text(m.EndpointId, 256) };
    }

    public static string PipeName(string sid) => "AppleMusicExclusive.v1." + sid;
}

/// <summary>Talks to AMExclusive inside Apple Music. It answers only while Apple Music runs, so this keeps looking for it.</summary>
public sealed class ExclusiveBridge : IDisposable
{
    public BridgeStatus? Status { get; private set; }
    /// <summary>When Apple Music last had the first moments of a song ready for the DAC, by Environment.TickCount64. It says so also while it waits for the DAC.</summary>
    public long ReadyAt => Interlocked.Read(ref readyAt);
    private long readyAt;
    /// <summary>Raised on a background thread.</summary>
    public event Action? Changed;
    public const string InstallFolder = @"C:\Users\Public\AMExclusive";
    public static bool IsInstalled => OperatingSystem.IsWindows() && Directory.Exists(InstallFolder);

    private readonly CancellationTokenSource stop = new();
    private volatile NamedPipeClientStream? pipe;
    private readonly SemaphoreSlim writing = new(1);

    public void Start() { if (OperatingSystem.IsWindows()) _ = Task.Run(Run); }

    private async Task Run()
    {
        if (!OperatingSystem.IsWindows()) return;
        var name = BridgeProtocol.PipeName(WindowsIdentity.GetCurrent().User!.Value);
        var buffer = new byte[BridgeProtocol.Size];
        while (!stop.IsCancellationRequested)
        {
            try
            {
                await using var p = new NamedPipeClientStream(".", name, PipeDirection.InOut, PipeOptions.Asynchronous);
                await p.ConnectAsync(10, stop.Token);
                p.ReadMode = PipeTransmissionMode.Message;
                pipe = p;
                waits = ReadWaits();
                await Send(BridgeProtocol.Encode(BridgeProtocol.Kind.Hello));
                await Send(BridgeProtocol.Encode(BridgeProtocol.Kind.GetStatus));
                while (await p.ReadAsync(buffer, stop.Token) is var n && n > 0)
                    if (BridgeProtocol.Decode(buffer.AsSpan(0, n)) is { } s && s != Status)
                    {
                        if (s.State == BridgeState.Probing) Interlocked.Exchange(ref readyAt, Environment.TickCount64);
                        Status = s;
                        Changed?.Invoke();
                    }
            }
            catch (OperationCanceledException) when (stop.IsCancellationRequested) { return; }
            catch (Exception e) when (e is TimeoutException or IOException or UnauthorizedAccessException or InvalidOperationException or OperationCanceledException) { }
            pipe = null;
            if (Status != null) { Status = null; Changed?.Invoke(); }
            try { await Task.Delay(700, stop.Token); } catch (OperationCanceledException) { return; }
        }
    }

    private async Task Send(byte[] message)
    {
        if (pipe is not { IsConnected: true } p) return;
        await writing.WaitAsync();
        try { await p.WriteAsync(message, stop.Token); }
        catch (Exception e) when (e is IOException or ObjectDisposedException or OperationCanceledException) { }
        finally { writing.Release(); }
    }

    public Task SetEnabled(bool on) => Send(BridgeProtocol.Encode(BridgeProtocol.Kind.SetEnabled, enabled: on));
    public Task SetBuffer(int ms) => Send(BridgeProtocol.Encode(BridgeProtocol.Kind.SetHardwareBuffer, bufferMs: Math.Clamp(ms, 1, 100)));
    public Task SetResampling(bool on) => Send(BridgeProtocol.Encode(BridgeProtocol.Kind.SetAllowResampling, resampling: on));

    /// <summary>
    /// Asks for the DAC. It is given as soon as Apple Music is paused, when that is so within a second and a half, and until then Apple Music does not take it
    /// either. So this is also said when it is free: the next song of Apple Music can be on its way to it. AMExclusive up to 1.92 does not know this.
    /// </summary>
    public Task AskForDevice() => Status is { IsEnabled: true } ? Send(BridgeProtocol.Encode(BridgeProtocol.Kind.TransportIntent, detail: "release_endpoint")) : Task.CompletedTask;

    /// <summary>
    /// The same changed AMExclusive also waits while another program has the DAC, and when it is asked for the DAC between two songs, it plays the first
    /// one to its end. Older ones fail at once, so a song may only start when it is free, and cut the end off.
    /// </summary>
    public bool WaitsForDevice => waits && Status is { IsEnabled: true };
    private volatile bool waits;

    /// <summary>
    /// A song that starts right after Apple Music itself can come before AMExclusive has reached it, and then plays through the mixer to its end.
    /// </summary>
    public bool IsReady(double secondsSinceStart) => !IsInstalled || secondsSinceStart > 20 || Status is { IsAttached: true } || (Status != null && !waits && secondsSinceStart > 5);
    private static bool ReadWaits()
    {
        try { return File.ReadLines(Path.Combine(InstallFolder, "am-exclusive.ini")).Any(l => l.StartsWith("pause_release_ms", StringComparison.OrdinalIgnoreCase)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }

    /// <summary>Returns when a paused Apple Music has let go of the DAC, at most this long after.</summary>
    public async Task Release(double seconds)
    {
        await AskForDevice();
        for (var end = Environment.TickCount64 + (long)(seconds * 1000); Status is { HoldsDevice: true } && Environment.TickCount64 < end;) await Task.Delay(5);
    }

    public void Dispose() => stop.Cancel();
}
