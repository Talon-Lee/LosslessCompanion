namespace LosslessCompanion;

/// <summary>
/// Where Apple Music is in the song. It reports whole seconds about once a second, so each report only says that the place is between
/// n and n + 1. Several reports together narrow this down to a few hundredths, which is what a change of songs needs.
/// Times are seconds of any steady clock.
/// </summary>
public sealed class StreamClock
{
    private const int Kept = 12;
    // A little more than one, for the time a report takes to arrive.
    private const double Width = 1.05;
    private readonly List<double> starts = [];
    private double held, heldAt, ignoreUntil = double.MinValue;
    private bool isRunning;
    /// <summary>A song from its start that has not been reported past its first second. It may still be loading, so the time is not counted on.</summary>
    private bool isStarting;

    /// <summary>Another song: nothing known before counts.</summary>
    public void Restart(double at, bool playing) { starts.Clear(); (held, heldAt, isRunning, ignoreUntil, isStarting) = (0, at, playing, double.MinValue, true); }

    /// <summary>After a jump Apple Music shows the old place for a moment.</summary>
    public void Seek(double to, double at) { starts.Clear(); (held, heldAt, ignoreUntil, isStarting) = (to, at, at + 1.2, to <= 0); }

    public void SetRunning(bool playing, double at)
    {
        if (playing == isRunning) return;
        held = At(at);
        heldAt = at;
        isRunning = playing;
        starts.Clear();
    }

    public void Report(double position, double at)
    {
        if (at < ignoreUntil) return;
        if (position >= 1) isStarting = false;
        if (!isRunning)
        {
            // Paused: the finer place from before the pause is kept as long as it agrees.
            if (held < position || held >= position + Width) held = position;
            heldAt = at;
            return;
        }
        starts.Add(position - at);
        if (starts.Count > Kept) starts.RemoveAt(0);
        // Reports that cannot all be true: the song halted or jumped in between, and the newest is right.
        while (starts.Max() - starts.Min() >= Width) starts.RemoveAt(0);
    }

    public double At(double now)
    {
        if (!isRunning) return held;
        var place = starts.Count == 0 ? held + Math.Max(0, now - heldAt) : Math.Max(0, now + (starts.Max() + starts.Min() + 1) / 2);
        return isStarting ? Math.Min(place, 0.99) : place;
    }
}
