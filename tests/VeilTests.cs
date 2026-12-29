using LosslessCompanion.Interface;

namespace LosslessCompanion.Tests;

public class VeilTests
{
    [Theory]
    // While the song is being started.
    [InlineData(false, false, false, false, 0, VeilStep.Watch)]
    [InlineData(true, false, false, false, 1, VeilStep.PushBack)]
    [InlineData(true, false, true, false, 3, VeilStep.PushBack)]
    [InlineData(true, false, true, false, 4, VeilStep.LetUser)]
    [InlineData(true, false, true, true, 1, VeilStep.LetUser)]
    [InlineData(false, false, true, true, 0, VeilStep.Watch)]
    // Nobody is there, so it is Apple Music itself.
    [InlineData(true, false, false, true, 1, VeilStep.PushBack)]
    [InlineData(true, false, false, false, 9, VeilStep.PushBack)]
    // Opened again after it was put away.
    [InlineData(false, true, true, false, 0, VeilStep.PushBack)]
    [InlineData(false, true, true, true, 0, VeilStep.LetUser)]
    public void WhoWantsItInFront(bool inFront, bool restored, bool touched, bool atTaskbar, int times, VeilStep expected) =>
        Assert.Equal(expected, VeilMath.Decide(inFront, restored, touched, atTaskbar, times, true, 100_000, 99_000, 0, 0));

    [Theory]
    [InlineData(105_999, 100_000, 101_000, 0, VeilStep.Watch)]
    [InlineData(106_000, 100_000, 101_000, 0, VeilStep.Done)]
    [InlineData(102_499, 0, 101_000, 0, VeilStep.Watch)]
    [InlineData(102_500, 0, 101_000, 0, VeilStep.Done)]
    [InlineData(111_499, 100_000, 110_000, 0, VeilStep.Watch)]
    [InlineData(107_999, 100_000, 101_000, 106_000, VeilStep.Watch)]
    [InlineData(108_000, 100_000, 101_000, 106_000, VeilStep.Done)]
    public void WatchesLongEnough(long now, long linkAt, long endAt, long frontAt, VeilStep expected) =>
        Assert.Equal(expected, VeilMath.Decide(false, false, false, false, 0, false, now, linkAt, endAt, frontAt));

    [Fact]
    public void NeverEndsWhileTheSongIsBeingStarted() => Assert.Equal(VeilStep.Watch, VeilMath.Decide(false, false, false, false, 0, true, 100_000, 0, 0, 0));
}
