namespace LosslessCompanion.Tests;

public class StrayOutputTests
{
    private const string Dac = "{0.0.0.00000000}.{1f2e3d4c-0000-1111-2222-333344445555}", Speakers = "{0.0.0.00000000}.{aaaaaaaa-0000-1111-2222-333344445555}";

    [Fact]
    public void WarnsOnlyAfterTheDelay()
    {
        var s = new StrayOutput();
        Assert.False(s.Warns(Dac, Speakers, true, 10_000));
        Assert.False(s.Warns(Dac, Speakers, true, 11_499));
        Assert.True(s.Warns(Dac, Speakers, true, 11_500));
    }

    [Fact]
    public void GoesAtOnceAndWaitsAgain()
    {
        var s = new StrayOutput();
        s.Warns(Dac, Speakers, true, 0);
        Assert.True(s.Warns(Dac, Speakers, true, 2000));
        Assert.False(s.Warns(Dac, Dac, true, 2001));
        Assert.False(s.Warns(Dac, Speakers, true, 2002));
        Assert.True(s.Warns(Dac, Speakers, true, 3502));
        Assert.False(s.Warns(Dac, Speakers, false, 3503));
        Assert.False(s.Warns(Dac, Speakers, true, 3504));
    }

    [Theory]
    [InlineData("", Speakers)]
    [InlineData(Dac, "")]
    [InlineData("null", Speakers)]
    [InlineData(Dac, "Speakers")]
    public void NeverWarnsWithoutTwoComparableIds(string selected, string playing)
    {
        var s = new StrayOutput();
        s.Warns(selected, playing, true, 0);
        Assert.False(s.Warns(selected, playing, true, 60_000));
    }

    [Fact]
    public void CaseDoesNotMakeAnotherDevice()
    {
        var s = new StrayOutput();
        s.Warns(Dac, Dac.ToUpperInvariant(), true, 0);
        Assert.False(s.Warns(Dac, Dac.ToUpperInvariant(), true, 60_000));
    }

    private static readonly List<AudioDevice> Outputs = [new(Speakers, "Speakers", true), new(Dac, "USB DAC", false)];

    [Fact]
    public void NameComesFromTheDeviceList()
    {
        Assert.Equal("USB DAC", StrayOutput.Name(Dac.ToUpperInvariant(), "", Outputs));
        Assert.Equal("USB DAC", StrayOutput.Name(Dac, "Reported", Outputs));
        Assert.Equal("Speakers", StrayOutput.Name(Speakers, "", Outputs));
    }

    [Theory]
    [InlineData("")]
    [InlineData("null")]
    [InlineData("{0.0.0.00000000}.{bbbbbbbb-0000-1111-2222-333344445555}")]
    public void UnknownIdFallsBackToTheReportedName(string id)
    {
        Assert.Equal("Reported", StrayOutput.Name(id, "Reported", Outputs));
        Assert.Null(StrayOutput.Name(id, "", Outputs));
    }

    [Fact]
    public void BridgeReportsTheEndpointId()
    {
        // The id follows the fixed fields of the wire format; a message of our own is turned into a status report.
        var m = BridgeProtocol.Encode(BridgeProtocol.Kind.StatusChanged);
        System.Text.Encoding.Unicode.GetBytes(Dac).CopyTo(m, IdOffset);
        Assert.Equal(Dac, BridgeProtocol.Decode(m)!.EndpointId);
    }

    // Magic to Override24 and SampleRate.
    private const int IdOffset = 80;
}
