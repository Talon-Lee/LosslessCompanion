namespace LosslessCompanion.Interface;

/// <summary>Where the bars of the waveform stand. Bars and gaps are whole pixels of the screen, all the same: rounding each bar for itself
/// makes some gaps wider than others, which shows as a pattern that is not in the music.</summary>
public readonly record struct WaveLayout(int Count, double Pitch, double BarWidth, double Left)
{
    private const double Bar = 2, Gap = 2;

    public static WaveLayout For(double width, double scale)
    {
        double bar = Math.Max(1, Math.Round(Bar * scale)), pitch = bar + Math.Max(1, Math.Round(Gap * scale)), pixels = Math.Floor(width * scale);
        var count = Math.Max(1, (int)((pixels + pitch - bar) / pitch));
        // What is left over goes to both sides.
        var left = Math.Max(0, Math.Floor((pixels - (count * pitch - pitch + bar)) / 2));
        return new(count, pitch / scale, bar / scale, left / scale);
    }

    public double X(int bar) => Left + bar * Pitch;

    /// <summary>A bar counts as played when its middle lies left of the position.</summary>
    public int Played(double x) => Math.Clamp((int)Math.Floor((x - Left - BarWidth / 2) / Pitch) + 1, 0, Count);

    /// <summary>The same number of pixels above and below the middle, so that the bars do not jump up and down by one.</summary>
    public static double Height(double level, double full, double scale) => Math.Max(Math.Round(2 * scale / 2) * 2, Math.Round(level * full * scale / 2) * 2) / scale;
}
