namespace LosslessCompanion;

public sealed record OutputOptions
{
    /// <summary>Silence sent after the DAC changes its rate, so the first notes are not lost while it locks.</summary>
    public double FormatChangeSilence { get; init; } = 0.25;
    public int BufferMs { get; init; } = 100;
    [System.Text.Json.Serialization.JsonIgnore(Condition = System.Text.Json.Serialization.JsonIgnoreCondition.Never)] public bool IsExclusive { get; init; } = true;
    public static readonly double[] SilenceChoices = [0.1, 0.25, 0.5, 1, 2];
    public static readonly int[] BufferChoices = [20, 50, 100, 200];
}

/// <summary>The native engine. It owns every thread that touches audio; nothing here can hold it up.</summary>
public sealed class LocalEngine : ILocalTransport, IDisposable
{
    private nint engine = Native.lc_create();

    public void SetOutput(string deviceId, OutputOptions o) =>
        Native.lc_set_output(engine, deviceId, o.IsExclusive ? 1 : 0, o.BufferMs, o.IsExclusive ? 0 : 1, (int)(o.FormatChangeSilence * 1000));

    public LocalState State
    {
        get
        {
            Native.lc_state(engine, out var s);
            var open = s.OutRate > 0;
            string device;
            unsafe { device = open ? Native.Text(s.Device, 256) : ""; }
            return new((EngineState)s.PlayState, (EngineError)s.Error, s.Token, s.EndedToken, s.Position, s.Duration, s.SrcRate > 0 ? new(s.SrcRate, s.SrcBits) : null,
                open ? new(device, s.OutRate, s.OutValidBits, s.OutContainerBits, s.OutExclusive != 0, s.Resampled != 0, s.BitPerfect != 0, s.BufferFrames * 1000.0 / s.OutRate, s.Underruns) : null,
                s.HResult, s.DeviceGeneration);
        }
    }

    public Native.Levels Levels { get { Native.lc_levels(engine, out var v); return v; } }
    public void Play(string path, double start, long token) => Native.lc_play(engine, path, start, token, 0);
    public void SetNext(string? path, long token) => Native.lc_set_next(engine, path ?? "", token);
    public void Prepare(string path) => _ = Task.Run(() =>
    {
        try
        {
            using var f = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 0);
            var piece = new byte[1 << 18];
            for (var left = 8; left > 0 && f.Read(piece) > 0; left--) { }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    });
    public void Pause() => Native.lc_pause(engine);
    public void Resume() => Native.lc_resume(engine);
    public void Seek(double seconds) => Native.lc_seek(engine, seconds);
    public void Release() => Native.lc_release(engine);
    public void SetVolume(float v) => Native.lc_set_volume(engine, v);

    public async Task StopAsync()
    {
        Native.lc_stop(engine);
        // Apple Music can only take the device once this one has let go.
        for (var i = 0; i < 200; i++)
        {
            Native.lc_state(engine, out var s);
            if ((EngineState)s.PlayState == EngineState.Stopped && s.OutRate == 0) return;
            await Task.Delay(10);
        }
    }

    public void Dispose()
    {
        if (engine != 0) Native.lc_destroy(engine);
        engine = 0;
    }
}
