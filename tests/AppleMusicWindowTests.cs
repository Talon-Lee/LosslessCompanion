using LosslessCompanion.UI;

namespace LosslessCompanion.Tests;

public class AppleMusicWindowTests
{
    [Theory]
    [InlineData("播放「夜に駆ける」", "夜に駆ける", true)]
    [InlineData("Play “Yellow”", "Yellow", true)]
    [InlineData("「Yellow」を再生", "Yellow", true)]
    [InlineData("接下來播放", "夜に駆ける", false)]
    [InlineData("從資料庫中刪除", "夜に駆ける", false)]
    [InlineData("從資料庫中刪除", "刪除", false)]
    [InlineData("刪除「播放」", "播放", false)]
    [InlineData("從播放列表中刪除「A」", "A", false)]
    [InlineData("最後播放「A」", "A", false)]
    [InlineData("播放「夜に駆ける」", "", false)]
    [InlineData("播放「夜に駆ける (Live)」", "夜に駆ける", false)]
    public void OnlyPlayIsEverChosen(string item, string title, bool expected) => Assert.Equal(expected, AppleMusicWindow.IsPlay(item, title));

    private static AppleMusicWindow.Row Row(params string[] texts) => AppleMusicWindow.Row.Make(texts, null!);

    [Fact]
    public void ARowIsReadAndCompared()
    {
        var row = Row("3", "夏色", "Artist", "Album", "4:05");
        Assert.Equal(("夏色", 245.0, 3), (row.Title, row.Duration, row.Number));
        Assert.True(row.Fits(Make.Entry("夏色", seconds: 245.4, number: 3)) >= AppleMusicWindow.Row.Enough);
        // Another version of the song, and another song of the same length.
        Assert.True(row.Fits(Make.Entry("夏色 (Live)", seconds: 301, number: 9)) < AppleMusicWindow.Row.Enough);
        Assert.True(row.Fits(Make.Entry("Other", seconds: 245, number: 9)) < AppleMusicWindow.Row.Enough);
        // Classical titles differ, number and length agree.
        Assert.True(Row("2", "II. Adagio", "1:02:03").Fits(Make.Entry("Symphony No. 9: II. Adagio", seconds: 3723, number: 2)) >= AppleMusicWindow.Row.Enough);
        Assert.True(Row("“Winter”: I. Allegro", "3:20").Fits(Make.Entry("Seasons: Winter: I. Allegro", seconds: 200, number: 10)) >= AppleMusicWindow.Row.Enough);
        Assert.True(Row("I. Allegro", "3:20").Fits(Make.Entry("Seasons: Winter: I. Allegro", seconds: 230, number: 10)) < AppleMusicWindow.Row.Enough);
        // The loaded song has its number only in the name of the row.
        var loaded = AppleMusicWindow.Row.Make(["II. Poco adagio", "9:14"], null!, "音軌 2 II. Poco adagio 9 分鐘，14 秒");
        Assert.Equal(("II. Poco adagio", 554, 2), (loaded.Title, loaded.Duration, loaded.Number));
        loaded = AppleMusicWindow.Row.Make(["99", "6:15"], null!, "音軌 5 99 6 分鐘，15 秒");
        Assert.Equal(("99", 5), (loaded.Title, loaded.Number));
        // A song called by a number, and one without a number in front.
        Assert.Equal(("1999", 5), (Row("5", "1999", "6:15").Title, Row("5", "1999", "6:15").Number));
        Assert.Equal("Yellow", Row("Yellow", "Coldplay", "4:26").Title);
        // The library can have the name of a file, with the number in front. A number alone is a title.
        Assert.True(Row("7", "Yellow", "4:26").Fits(Make.Entry("08. Yellow", seconds: 266, number: 8)) >= AppleMusicWindow.Row.Enough);
        Assert.True(Row("7", "Luftballons", "4:26").Fits(Make.Entry("99 Luftballons", seconds: 100, number: 7)) < 3);
    }
}
