namespace LosslessCompanion;

/// <summary>
/// AMExclusive plays Apple Music on the default output of Windows, which need not be the device chosen in the app. This says when to warn of that:
/// only after it has lasted, so that changing devices does not flash a warning.
/// </summary>
public sealed class StrayOutput
{
    public const long DelayMs = 1500;
    private long? since;

    /// <summary>The selected id is empty when the app follows the system default. <paramref name="now"/> is in milliseconds.</summary>
    public bool Warns(string selected, string playing, bool isPlaying, long now)
    {
        if (!isPlaying || Key(selected) is not { } a || Key(playing) is not { } b || a == b) { since = null; return false; }
        since ??= now;
        return now - since >= DelayMs;
    }

    /// <summary>
    /// AMExclusive says only the id of its device, so the name comes from the list of outputs. <paramref name="reported"/> is the name it gave, if it ever does.
    /// </summary>
    public static string? Name(string playing, string reported, IReadOnlyList<AudioDevice> devices) =>
        Key(playing) is { } key && devices.FirstOrDefault(d => Key(d.Id) == key)?.Name is { Length: > 0 } name ? name : reported.Length > 0 ? reported : null;

    /// <summary>
    /// The native engine and AMExclusive both pass on IMMDevice::GetId of an output, "{0.0.0.00000000}.{guid}". Anything else cannot be compared,
    /// and the case of the digits says nothing.
    /// </summary>
    public static string? Key(string id) => id.StartsWith("{0.0.0.", StringComparison.Ordinal) ? id.ToUpperInvariant() : null;
}
