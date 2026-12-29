namespace LosslessCompanion.Interface;

public enum VeilStep { Watch, PushBack, LetUser, Done }

/// <summary>What to do about the window of Apple Music while it is kept out of sight, without a window, so that it can be tested.</summary>
public static class VeilMath
{
    /// <summary>After a link Apple Music can still push itself forward seconds later.</summary>
    public const long AfterLink = 6000, AfterEnd = 1500, AfterFront = 2000;

    /// <summary>
    /// Restored is a window that is open again after it was put away. Touched: someone has just used the mouse or the keys, and at the taskbar with the pointer there.
    /// Times are how often it has come to the front since the last link. All moments are in milliseconds, 0 for a link that was never opened.
    /// </summary>
    public static VeilStep Decide(bool inFront, bool restored, bool touched, bool atTaskbar, int times, bool working, long now, long linkAt, long endAt, long frontAt)
    {
        // Without a touch it can only be Apple Music itself, however often.
        if (touched && ((atTaskbar && (inFront || restored)) || (inFront && times > 3))) return VeilStep.LetUser;
        if (!working && now >= Math.Max(endAt + AfterEnd, Math.Max(linkAt == 0 ? 0 : linkAt + AfterLink, frontAt == 0 ? 0 : frontAt + AfterFront))) return VeilStep.Done;
        return inFront || restored ? VeilStep.PushBack : VeilStep.Watch;
    }
}
