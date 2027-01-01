using System.Net;
using System.Security.Cryptography;
using System.Text.Json;

namespace LosslessCompanion;

/// <summary>A Windows release on GitHub that has a setup program.</summary>
public sealed record Release(string Version, long Size, string Url, string? Digest);

public static class ReleaseFeed
{
    private const string Repository = "Talon-Lee/LosslessCompanion";
    public const string Url = "https://api.github.com/repos/" + Repository + "/releases?per_page=30";
    private const string Downloads = "/" + Repository + "/releases/download/";

    /// <summary>The highest Windows version above the running one. Mac releases share the repository, so "latest" says nothing.</summary>
    public static Release? Pick(byte[] json, Version running)
    {
        using var doc = JsonDocument.Parse(json);
        if (doc.RootElement.ValueKind != JsonValueKind.Array) throw new JsonException("not a list");
        (Version Version, Release Release)? best = null;
        foreach (var r in doc.RootElement.EnumerateArray())
        {
            if (Flag(r, "draft") || Flag(r, "prerelease") || Text(r, "tag_name") is not { } tag || !tag.StartsWith("windows-v", StringComparison.Ordinal)) continue;
            if (Parse(tag["windows-v".Length..]) is not { } v || v <= running || (best is { } b && v <= b.Version)) continue;
            if (!r.TryGetProperty("assets", out var assets) || assets.ValueKind != JsonValueKind.Array) continue;
            foreach (var a in assets.EnumerateArray())
            {
                if (Text(a, "name")?.EndsWith("-Setup.exe", StringComparison.Ordinal) != true) continue;
                var size = a.TryGetProperty("size", out var s) && s.TryGetInt64(out var n) ? n : 0;
                best = (v, new(v.ToString(3), size, Text(a, "browser_download_url") ?? "", Text(a, "digest")));
                break;
            }
        }
        return best?.Release;
    }

    private static bool Flag(JsonElement e, string name) => e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.True;
    private static string? Text(JsonElement e, string name) => e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
    /// <summary>Exactly major.minor.patch, compared as numbers.</summary>
    public static Version? Parse(string? text) => text?.Split('.') is { Length: 3 } && Version.TryParse(text, out var v) ? v : null;

    private static bool IsSecure(Uri u) => u.Scheme == Uri.UriSchemeHttps && u.IsDefaultPort && u.UserInfo.Length == 0;
    /// <summary>Where an asset of this repository lives; nothing else is asked for.</summary>
    public static bool IsAsset(Uri u) => IsSecure(u) && u.Host == "github.com" && u.AbsolutePath.StartsWith(Downloads, StringComparison.Ordinal);
    /// <summary>GitHub sends downloads on to hosts of its own.</summary>
    public static bool IsRedirect(Uri u) => IsAsset(u) || (IsSecure(u) && u.Host.EndsWith(".githubusercontent.com", StringComparison.Ordinal));

    /// <summary>The 64 hex digits of "sha256:…", or null.</summary>
    public static string? Sha256(string? digest) => digest is { Length: 71 } && digest.StartsWith("sha256:", StringComparison.Ordinal) && digest.AsSpan(7).IndexOfAnyExcept("0123456789abcdefABCDEF") < 0 ? digest[7..] : null;
}

public enum InstallMoment
{
    /// <summary>The user asks to restart and update.</summary>
    Pressed,
    /// <summary>The user really quits the app.</summary>
    Quit,
    /// <summary>The app is ended by --quit (setup, uninstall) or by Windows shutting down.</summary>
    Called,
    /// <summary>Nothing has played and nobody has looked for a while.</summary>
    Away,
}

public sealed record InstallFacts(bool Ready, bool Automatic, int Attempts, PlaybackStatus Player, bool AppleMusicPlays, bool IsBusy = false, double AwaySeconds = 0);

public static class UpdateRules
{
    public const int MaximumAttempts = 2;
    public const double AwayLongEnough = 600;

    /// <summary>Whether this is the moment to start the setup. Music is never interrupted for it.</summary>
    public static bool Installs(InstallMoment moment, InstallFacts f) => f.Ready && moment switch
    {
        InstallMoment.Pressed => f.Player == PlaybackStatus.Idle && !f.AppleMusicPlays,
        // Quitting ends what plays here; Apple Music playing by itself goes on and is left alone.
        InstallMoment.Quit => f.Automatic && f.Attempts < MaximumAttempts && !(f.AppleMusicPlays && f.Player == PlaybackStatus.Idle),
        InstallMoment.Away => f.Automatic && f.Attempts < MaximumAttempts && f.Player == PlaybackStatus.Idle && !f.AppleMusicPlays && !f.IsBusy && f.AwaySeconds >= AwayLongEnough,
        _ => false,
    };
}

public enum UpdateState { Unchecked, Checking, UpToDate, Downloading, Ready, Failed }
public enum UpdateFailure { None, Offline, Incomplete, WrongHash, NoDigest, ForeignAddress, TooLarge, Disk }

/// <summary>Looks for a newer release, downloads its setup and proves it is the file GitHub lists. Starting it is the platform's part.
/// <see cref="CheckAsync"/> runs away from the UI thread; <see cref="Changed"/> comes from there.</summary>
public sealed class Updater
{
    public const long MaximumSize = 300L * 1024 * 1024;
    private sealed class Saved
    {
        public DateTime LastCheck { get; set; }
        public bool Failed { get; set; }
        public string? ETag { get; set; }
        /// <summary>The version that asked; an answer of "unchanged" only holds for that one.</summary>
        public string? CheckedBy { get; set; }
        public Release? Found { get; set; }
        public Dictionary<string, int> Attempts { get; set; } = [];
    }

    private readonly string folder, stateFile;
    private readonly Version running;
    private readonly HttpClient http;
    private readonly Func<DateTime> clock;
    private readonly Saved saved;
    private int working;

    public UpdateState State { get; private set; }
    public UpdateFailure Failure { get; private set; }
    /// <summary>Downloaded and checked; null when there is nothing to install.</summary>
    public Release? Ready { get; private set; }
    public string Running => running.ToString(3);
    public int Attempts => Ready is { } r ? saved.Attempts.GetValueOrDefault(r.Version) : 0;
    public event Action? Changed;

    /// <param name="handler">Must not follow redirects by itself: every address is looked at first.</param>
    public Updater(string folder, string stateFile, Version running, HttpMessageHandler? handler = null, Func<DateTime>? clock = null)
    {
        (this.folder, this.stateFile, this.running) = (folder, stateFile, new(running.Major, running.Minor, Math.Max(0, running.Build)));
        this.clock = clock ?? (() => DateTime.UtcNow);
        http = new(handler ?? new SocketsHttpHandler { AllowAutoRedirect = false }) { Timeout = TimeSpan.FromSeconds(30) };
        http.DefaultRequestHeaders.UserAgent.ParseAdd("LosslessCompanion/" + Running);
        saved = Store.Read<Saved>(stateFile) ?? new();
        saved.Attempts ??= [];
        // These arrived: their counts and files have done their work.
        foreach (var v in saved.Attempts.Keys.Where(v => !IsNewer(v)).ToList()) saved.Attempts.Remove(v);
        if (saved.Found is { } f && !IsNewer(f.Version)) saved.Found = null;
        if (saved.Found is { } found && new FileInfo(SetupPath(found)) is { Exists: true } file && file.Length == found.Size) (Ready, State) = (found, UpdateState.Ready);
        else if (saved is { Found: null, Failed: false } && saved.CheckedBy == Running) State = UpdateState.UpToDate;
        RemoveAllBut(Ready);
    }

    private bool IsNewer(string version) => ReleaseFeed.Parse(version) is { } v && v > running;
    public string SetupPath(Release r) => Path.Combine(folder, $"LosslessCompanion-{ReleaseFeed.Parse(r.Version)?.ToString(3)}-Setup.exe");

    /// <summary>Once a day, an hour after a failure. A found release whose file has gone is fetched at once.</summary>
    public bool IsDue
    {
        get
        {
            var since = clock() - saved.LastCheck;
            return since < TimeSpan.Zero || since >= (saved.Failed ? TimeSpan.FromHours(1) : TimeSpan.FromHours(24)) || (!saved.Failed && saved.Found != null && Ready == null);
        }
    }

    public async Task CheckAsync()
    {
        if (Interlocked.Exchange(ref working, 1) != 0) return;
        try
        {
            Set(UpdateState.Checking);
            await Ask();
            if (saved.Found is { } found) await Download(found);
            else { Ready = null; RemoveAllBut(null); }
            saved.Failed = false;
            Write();
            Set(Ready != null ? UpdateState.Ready : UpdateState.UpToDate);
        }
        catch (Exception e)
        {
            // A connection that breaks in the middle of the file is an IOException too.
            var why = e is Refused r ? r.Why : e is UnauthorizedAccessException or DirectoryNotFoundException ? UpdateFailure.Disk
                : e is IOException && State == UpdateState.Downloading ? UpdateFailure.Incomplete : e is IOException ? UpdateFailure.Disk : UpdateFailure.Offline;
            Log.Write($"Update: {why} ({e.GetType().Name}: {e.Message})");
            (saved.LastCheck, saved.Failed) = (clock(), true);
            Write();
            Set(UpdateState.Failed, why);
        }
        finally { Volatile.Write(ref working, 0); }
    }

    private async Task Ask()
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, ReleaseFeed.Url);
        request.Headers.Accept.ParseAdd("application/vnd.github+json");
        if (saved.ETag is { } tag && saved.CheckedBy == Running) request.Headers.TryAddWithoutValidation("If-None-Match", tag);
        using var answer = await http.SendAsync(request).ConfigureAwait(false);
        if (answer.StatusCode != HttpStatusCode.NotModified)
        {
            answer.EnsureSuccessStatusCode();
            saved.Found = ReleaseFeed.Pick(await answer.Content.ReadAsByteArrayAsync().ConfigureAwait(false), running);
            (saved.ETag, saved.CheckedBy) = (answer.Headers.ETag?.ToString(), Running);
        }
        saved.LastCheck = clock();
    }

    private sealed class Refused(UpdateFailure why, string what) : Exception(what) { public UpdateFailure Why => why; }

    private async Task Download(Release r)
    {
        var target = SetupPath(r);
        var hash = ReleaseFeed.Sha256(r.Digest);
        if (hash != null && Matches(target, r.Size, hash)) { Ready = r; RemoveAllBut(r); return; }
        if (Ready?.Version == r.Version) Ready = null;
        Directory.CreateDirectory(folder);
        File.Delete(target);
        if (hash == null) throw new Refused(UpdateFailure.NoDigest, $"{r.Version} has no digest");
        if (r.Size <= 0 || r.Size > MaximumSize) throw new Refused(UpdateFailure.TooLarge, $"{r.Version} says {r.Size} bytes");
        if (!Uri.TryCreate(r.Url, UriKind.Absolute, out var url) || !ReleaseFeed.IsAsset(url)) throw new Refused(UpdateFailure.ForeignAddress, $"{r.Version} points elsewhere");

        Set(UpdateState.Downloading);
        var part = target + ".part";
        try
        {
            // Reset by every piece that arrives, so only a stalled connection runs out.
            using var stall = new CancellationTokenSource(TimeSpan.FromSeconds(60));
            using var answer = await Follow(url, stall.Token).ConfigureAwait(false);
            await using (var from = await answer.Content.ReadAsStreamAsync(stall.Token).ConfigureAwait(false))
            await using (var to = File.Create(part))
            {
                var buffer = new byte[128 * 1024];
                long total = 0;
                int n;
                while ((n = await from.ReadAsync(buffer, stall.Token).ConfigureAwait(false)) > 0)
                {
                    if ((total += n) > r.Size) throw new Refused(UpdateFailure.WrongHash, "longer than listed");
                    await to.WriteAsync(buffer.AsMemory(0, n), stall.Token).ConfigureAwait(false);
                    stall.CancelAfter(TimeSpan.FromSeconds(60));
                }
                if (total < r.Size) throw new Refused(UpdateFailure.Incomplete, $"{total} of {r.Size} bytes");
            }
            if (!Matches(part, r.Size, hash)) throw new Refused(UpdateFailure.WrongHash, "SHA-256 differs");
            File.Move(part, target, true);
        }
        finally { try { File.Delete(part); } catch (IOException) { } }
        Ready = r;
        RemoveAllBut(r);
        Log.Write($"Update: {r.Version} is ready");
    }

    private async Task<HttpResponseMessage> Follow(Uri url, CancellationToken cancel)
    {
        for (var hop = 0; hop < 5; hop++)
        {
            var answer = await http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, cancel).ConfigureAwait(false);
            if ((int)answer.StatusCode is not (301 or 302 or 303 or 307 or 308)) { answer.EnsureSuccessStatusCode(); return answer; }
            var next = answer.Headers.Location is { } l ? new Uri(url, l) : null;
            answer.Dispose();
            if (next == null || !ReleaseFeed.IsRedirect(next)) throw new Refused(UpdateFailure.ForeignAddress, "redirected elsewhere");
            url = next;
        }
        throw new HttpRequestException("too many redirects");
    }

    private static bool Matches(string file, long size, string hash)
    {
        if (!File.Exists(file)) return false;
        using var s = File.OpenRead(file);
        return s.Length == size && Convert.ToHexString(SHA256.HashData(s)).Equals(hash, StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>The last look before running the setup. While the stream is held, nobody can change the file. Null when it is not the right one any more.</summary>
    public FileStream? OpenVerified()
    {
        if (Ready is not { } r) return null;
        FileStream? s = null;
        try
        {
            s = new(SetupPath(r), FileMode.Open, FileAccess.Read, FileShare.Read);
            if (s.Length == r.Size && ReleaseFeed.Sha256(r.Digest) is { } hash && Convert.ToHexString(SHA256.HashData(s)).Equals(hash, StringComparison.OrdinalIgnoreCase)) return s;
        }
        // Held by someone else, a virus scanner for one: not run now, but nothing says it is wrong.
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Log.Write($"Update: {e.GetType().Name}: {e.Message}"); s?.Dispose(); return null; }
        s?.Dispose();
        Log.Write($"Update: the setup of {r.Version} changed and was removed");
        try { File.Delete(SetupPath(r)); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        Ready = null;
        Set(UpdateState.Failed, UpdateFailure.WrongHash);
        return null;
    }

    /// <summary>Counted before the setup starts: if this version is not running afterwards, it did not work.</summary>
    public void Attempted()
    {
        if (Ready is not { } r) return;
        saved.Attempts[r.Version] = Attempts + 1;
        Write();
    }

    private void RemoveAllBut(Release? keep)
    {
        if (!Directory.Exists(folder)) return;
        var kept = keep == null ? null : Path.GetFileName(SetupPath(keep));
        foreach (var f in Directory.EnumerateFiles(folder, "LosslessCompanion-*").ToList())
            // A setup that is still running cannot be deleted; the next start does it.
            if (Path.GetFileName(f) != kept) try { File.Delete(f); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    private void Write()
    {
        try { Store.Write(stateFile, saved); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Log.Write($"Update: {e.Message}"); }
    }

    private void Set(UpdateState state, UpdateFailure failure = UpdateFailure.None) { (State, Failure) = (state, failure); Changed?.Invoke(); }

    public string Describe() => State switch
    {
        UpdateState.Checking => L.T("正在檢查更新"),
        UpdateState.Downloading => L.T("正在下載新版本"),
        _ when Ready is { } r && Attempts >= UpdateRules.MaximumAttempts => L.T("安裝 {0} 兩次都沒有成功，不再自動安裝。", r.Version),
        _ when Ready is { } r => L.T("{0} 已下載，可以安裝。", r.Version),
        UpdateState.UpToDate => L.T("已經是最新版本。"),
        UpdateState.Failed => L.T("檢查失敗：") + Failure switch
        {
            UpdateFailure.Incomplete => L.T("下載不完整"),
            UpdateFailure.WrongHash => L.T("下載的檔案和 GitHub 的校驗值不符，沒有保留"),
            UpdateFailure.NoDigest => L.T("新版本沒有校驗值，不會安裝"),
            UpdateFailure.ForeignAddress => L.T("下載網址不是這個專案的"),
            UpdateFailure.TooLarge => L.T("新版本的檔案大小不合理"),
            UpdateFailure.Disk => L.T("無法寫入檔案"),
            _ => L.T("無法連線到 GitHub"),
        },
        _ => L.T("還沒有檢查過"),
    };
}
