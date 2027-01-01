using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace LosslessCompanion.Tests;

public sealed class UpdateTests : IDisposable
{
    private readonly string folder = Path.Combine(Path.GetTempPath(), "lc-update-" + Guid.NewGuid().ToString("N"));
    private string Downloads => Path.Combine(folder, "Updates");
    private string State => Path.Combine(folder, "update.json");
    private DateTime time = new(2027, 1, 1, 12, 0, 0, DateTimeKind.Utc);
    private static readonly byte[] Setup = Encoding.ASCII.GetBytes("pretend this is a setup program");
    private static string Digest(byte[] b) => "sha256:" + Convert.ToHexStringLower(SHA256.HashData(b));
    public void Dispose() { if (Directory.Exists(folder)) Directory.Delete(folder, true); }

    private static object Release(string tag, string? url = null, string? digest = "good", long? size = null, bool draft = false, bool prerelease = false, string name = "LosslessCompanion-x-Setup.exe") => new
    {
        tag_name = tag, draft, prerelease,
        assets = new[] { new { name, size = size ?? Setup.Length, browser_download_url = url ?? $"https://github.com/Talon-Lee/LosslessCompanion/releases/download/{tag}/{name}", digest = digest == "good" ? Digest(Setup) : digest } },
    };
    private static byte[] Feed(params object[] releases) => JsonSerializer.SerializeToUtf8Bytes(releases);

    private sealed class Server : HttpMessageHandler
    {
        public byte[] Feed = [];
        public byte[] File = Setup;
        public string? Redirect = "https://objects.githubusercontent.com/file";
        public bool Offline;
        public readonly List<HttpRequestMessage> Asked = [];
        public int FileRequests => Asked.Count(r => r.RequestUri!.Host != "api.github.com");

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage r, CancellationToken cancel)
        {
            Asked.Add(r);
            if (Offline) throw new HttpRequestException("offline");
            HttpResponseMessage answer;
            if (r.RequestUri!.Host == "api.github.com")
            {
                answer = r.Headers.Contains("If-None-Match") ? new(HttpStatusCode.NotModified) : new(HttpStatusCode.OK) { Content = new ByteArrayContent(Feed) };
                answer.Headers.ETag = new("\"one\"");
            }
            else if (r.RequestUri.Host == "github.com" && Redirect != null) { answer = new(HttpStatusCode.Redirect); answer.Headers.Location = new(Redirect); }
            else answer = new(HttpStatusCode.OK) { Content = new ByteArrayContent(File) };
            return Task.FromResult(answer);
        }
    }

    private Updater Make(Server server, string running = "0.1.4") => new(Downloads, State, new Version(running), server, () => time);
    private string[] Files => Directory.Exists(Downloads) ? Directory.GetFiles(Downloads).Select(f => Path.GetFileName(f)).ToArray() : [];

    [Fact]
    public void PicksTheHighestWindowsRelease()
    {
        var feed = Feed(Release("mac-v0.9.0"), Release("windows-v0.1.9"), Release("windows-v0.1.10"), Release("windows-v0.3.0", draft: true), Release("windows-v0.4.0", prerelease: true),
            Release("windows-v0.5.0", name: "notes.zip"), Release("windows-v0.6"), Release("windows-v0.7.0-beta"));
        Assert.Equal("0.1.10", ReleaseFeed.Pick(feed, new("0.1.4"))!.Version);
        Assert.Null(ReleaseFeed.Pick(feed, new("0.1.10")));
        Assert.Null(ReleaseFeed.Pick(Feed(Release("mac-v0.4"), Release("mac-v9.9.9")), new("0.1.4")));
    }

    [Theory]
    [InlineData("0.1.5", "0.2.0")]
    [InlineData("0.2.0", "0.10.0")]
    [InlineData("0.9.9", "1.0.0")]
    public void VersionsAreComparedAsNumbers(string older, string newer)
    {
        Assert.Equal(newer, ReleaseFeed.Pick(Feed(Release("windows-v" + newer), Release("windows-v" + older)), new(older))!.Version);
        Assert.Null(ReleaseFeed.Pick(Feed(Release("windows-v" + older)), new(newer)));
    }

    [Fact]
    public async Task DownloadsAndVerifies()
    {
        var server = new Server { Feed = Feed(Release("windows-v0.1.5")) };
        var u = Make(server);
        await u.CheckAsync();
        Assert.Equal(UpdateState.Ready, u.State);
        Assert.Equal(["LosslessCompanion-0.1.5-Setup.exe"], Files);
        Assert.Equal("LosslessCompanion/0.1.4", server.Asked[0].Headers.UserAgent.ToString());
        Assert.All(server.Asked, r => Assert.Null(r.Headers.Authorization));
        using (var s = u.OpenVerified()) Assert.NotNull(s);
        // The next start knows it without asking.
        Assert.Equal("0.1.5", Make(server).Ready!.Version);
    }

    [Fact]
    public async Task AsksOnceADayAndHourlyAfterAFailure()
    {
        var server = new Server { Feed = Feed() };
        var u = Make(server);
        Assert.True(u.IsDue);
        await u.CheckAsync();
        Assert.Equal(UpdateState.UpToDate, u.State);
        time = time.AddHours(23);
        Assert.False(Make(server).IsDue);
        time = time.AddHours(1);
        Assert.True(u.IsDue);
        await u.CheckAsync();
        Assert.Equal("\"one\"", server.Asked[^1].Headers.GetValues("If-None-Match").Single());
        server.Offline = true;
        await u.CheckAsync();
        Assert.Equal((UpdateState.Failed, UpdateFailure.Offline), (u.State, u.Failure));
        time = time.AddMinutes(59);
        Assert.False(u.IsDue);
        time = time.AddMinutes(1);
        Assert.True(u.IsDue);
        // Another version must not trust an "unchanged" that was meant for this one.
        server.Offline = false;
        await Make(server, "0.1.3").CheckAsync();
        Assert.False(server.Asked[^1].Headers.Contains("If-None-Match"));
    }

    [Theory]
    [InlineData(null)]
    [InlineData("md5:abc")]
    [InlineData("sha256:1234")]
    public async Task WithoutADigestNothingIsFetched(string? digest)
    {
        var server = new Server { Feed = Feed(Release("windows-v0.1.5", digest: digest)) };
        var u = Make(server);
        await u.CheckAsync();
        Assert.Equal(UpdateFailure.NoDigest, u.Failure);
        Assert.Null(u.Ready);
        Assert.Equal(0, server.FileRequests);
    }

    [Fact]
    public async Task AWrongFileIsDeleted()
    {
        var wrong = (byte[])Setup.Clone();
        wrong[0] ^= 1;
        foreach (var (file, why) in new[] { (wrong, UpdateFailure.WrongHash), (Setup[..10], UpdateFailure.Incomplete), ([.. Setup, 0], UpdateFailure.WrongHash) })
        {
            var u = Make(new Server { Feed = Feed(Release("windows-v0.1.5")), File = file });
            await u.CheckAsync();
            Assert.Equal((UpdateState.Failed, why), (u.State, u.Failure));
            Assert.Null(u.Ready);
            Assert.Null(u.OpenVerified());
            Assert.Empty(Files);
            File.Delete(State);
        }
    }

    [Fact]
    public async Task AChangedFileIsNotRun()
    {
        var u = Make(new Server { Feed = Feed(Release("windows-v0.1.5")) });
        await u.CheckAsync();
        var bytes = (byte[])Setup.Clone();
        bytes[0] ^= 1;
        File.WriteAllBytes(u.SetupPath(u.Ready!), bytes);
        Assert.Null(u.OpenVerified());
        Assert.Null(u.Ready);
        Assert.Empty(Files);
    }

    [Theory]
    [InlineData("http://github.com/Talon-Lee/LosslessCompanion/releases/download/windows-v0.1.5/a-Setup.exe")]
    [InlineData("https://example.com/Talon-Lee/LosslessCompanion/releases/download/windows-v0.1.5/a-Setup.exe")]
    [InlineData("https://github.com/Someone/LosslessCompanion/releases/download/windows-v0.1.5/a-Setup.exe")]
    [InlineData("https://github.com/Talon-Lee/LosslessCompanion/releases/download/../../../../evil/x/releases/download/a-Setup.exe")]
    [InlineData("https://github.com.example.com/Talon-Lee/LosslessCompanion/releases/download/windows-v0.1.5/a-Setup.exe")]
    public async Task ForeignAddressesAreNotAsked(string url)
    {
        var server = new Server { Feed = Feed(Release("windows-v0.1.5", url)) };
        var u = Make(server);
        await u.CheckAsync();
        Assert.Equal(UpdateFailure.ForeignAddress, u.Failure);
        Assert.Equal(0, server.FileRequests);
    }

    [Theory]
    [InlineData("https://example.com/file")]
    [InlineData("http://objects.githubusercontent.com/file")]
    public async Task RedirectsStayWithGitHub(string to)
    {
        var server = new Server { Feed = Feed(Release("windows-v0.1.5")), Redirect = to };
        var u = Make(server);
        await u.CheckAsync();
        Assert.Equal(UpdateFailure.ForeignAddress, u.Failure);
        Assert.Equal(1, server.FileRequests);
    }

    [Fact]
    public async Task ATooLargeFileIsNotFetched()
    {
        var server = new Server { Feed = Feed(Release("windows-v0.1.5", size: Updater.MaximumSize + 1)) };
        var u = Make(server);
        await u.CheckAsync();
        Assert.Equal(UpdateFailure.TooLarge, u.Failure);
        Assert.Equal(0, server.FileRequests);
    }

    [Fact]
    public async Task TwoAttemptsThenOnlyByHand()
    {
        var server = new Server { Feed = Feed(Release("windows-v0.1.5")) };
        var u = Make(server);
        await u.CheckAsync();
        u.Attempted();
        u = Make(server);
        Assert.Equal(1, u.Attempts);
        u.Attempted();
        u = Make(server);
        InstallFacts facts = new(u.Ready != null, true, u.Attempts, PlaybackStatus.Idle, false, AwaySeconds: 700);
        Assert.False(UpdateRules.Installs(InstallMoment.Away, facts));
        Assert.False(UpdateRules.Installs(InstallMoment.Quit, facts));
        Assert.True(UpdateRules.Installs(InstallMoment.Pressed, facts));
        // Once the version runs, its file and count go.
        var updated = Make(server, "0.1.5");
        Assert.Null(updated.Ready);
        Assert.Empty(Files);
        await updated.CheckAsync();
        Assert.DoesNotContain("\"0.1.5\":", File.ReadAllText(State));
    }

    [Fact]
    public void MusicIsNeverInterrupted()
    {
        InstallFacts quiet = new(true, true, 0, PlaybackStatus.Idle, false, AwaySeconds: 600);
        Assert.True(UpdateRules.Installs(InstallMoment.Away, quiet));
        Assert.True(UpdateRules.Installs(InstallMoment.Pressed, quiet));
        Assert.True(UpdateRules.Installs(InstallMoment.Quit, quiet));
        foreach (var status in new[] { PlaybackStatus.Playing, PlaybackStatus.Preparing, PlaybackStatus.Paused })
        {
            Assert.False(UpdateRules.Installs(InstallMoment.Away, quiet with { Player = status }));
            Assert.False(UpdateRules.Installs(InstallMoment.Pressed, quiet with { Player = status }));
        }
        foreach (var moment in new[] { InstallMoment.Away, InstallMoment.Pressed, InstallMoment.Quit })
        {
            Assert.False(UpdateRules.Installs(moment, quiet with { AppleMusicPlays = true }));
            Assert.False(UpdateRules.Installs(moment, quiet with { Ready = false }));
        }
        Assert.False(UpdateRules.Installs(InstallMoment.Called, quiet));
        Assert.False(UpdateRules.Installs(InstallMoment.Away, quiet with { AwaySeconds = 599 }));
        Assert.False(UpdateRules.Installs(InstallMoment.Away, quiet with { IsBusy = true }));
        Assert.False(UpdateRules.Installs(InstallMoment.Away, quiet with { Automatic = false }));
        Assert.False(UpdateRules.Installs(InstallMoment.Quit, quiet with { Automatic = false }));
    }
}
