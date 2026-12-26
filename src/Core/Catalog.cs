using System.Text.Json;

namespace LosslessCompanion;

public enum CatalogKind { Song, Album, Artist }

/// <summary>A result from the public Apple Music catalogue.</summary>
public sealed record CatalogItem(CatalogKind Kind, long Id, string Title, string Subtitle, string Detail, double Duration, string? Artwork, string Link)
{
    /// <summary>The place of a song on its album.</summary>
    public int Number { get; init; }
    /// <summary>Opens in Apple Music without a stop in the browser.</summary>
    public string MusicLink => "music" + Link["https".Length..];
    /// <summary>The album in the link of a song or an album; 0 when it has none.</summary>
    public long AlbumId => Uri.TryCreate(Link, UriKind.Absolute, out var u) && u.AbsolutePath.Contains("/album/") && long.TryParse(u.Segments[^1].Trim('/'), out var id) ? id : 0;
}

public sealed record CatalogResults(List<CatalogItem> Songs, List<CatalogItem> Albums, List<CatalogItem> Artists)
{
    public bool IsEmpty => Songs.Count + Albums.Count + Artists.Count == 0;
}

/// <summary>Apple's public search service, which needs no account. Only what the user looks for is sent.</summary>
public sealed class CatalogSearch(HttpClient? client = null)
{
    private readonly HttpClient http = client ?? new() { Timeout = TimeSpan.FromSeconds(10) };
    private readonly Dictionary<string, CatalogResults> cache = [];
    private readonly Dictionary<string, List<CatalogItem>> lookups = [];
    public static string Country => System.Globalization.RegionInfo.CurrentRegion.TwoLetterISORegionName is { Length: 2 } r && char.IsLetter(r[0]) && r != "IV" ? r : "TW";

    public async Task<CatalogResults> SearchAsync(string term, CancellationToken cancel)
    {
        term = term.Trim();
        if (term.Length == 0) return new([], [], []);
        var key = Country + "|" + term.ToLowerInvariant();
        lock (cache) if (cache.TryGetValue(key, out var known)) return known;
        var parts = await Task.WhenAll(Fetch(term, CatalogKind.Song, 12, cancel), Fetch(term, CatalogKind.Album, 8, cancel), Fetch(term, CatalogKind.Artist, 6, cancel));
        var result = new CatalogResults(parts[0], parts[1], parts[2]);
        lock (cache) { if (cache.Count > 24) cache.Clear(); cache[key] = result; }
        return result;
    }

    /// <summary>The catalogue page of a song in the library: by its id, otherwise with the same title, artist and length, or nothing.</summary>
    public async Task<CatalogItem?> FindAsync(MusicEntry e, CancellationToken cancel)
    {
        List<CatalogItem>? found;
        if (e.CatalogId != 0)
        {
            var id = $"id {e.CatalogId}";
            lock (lookups) lookups.TryGetValue(id, out found);
            if (found == null)
            {
                found = Decode(await http.GetByteArrayAsync($"https://itunes.apple.com/lookup?id={e.CatalogId}&entity=song&country={Country}", cancel), CatalogKind.Song);
                Remember(id, found);
            }
            if (found.FirstOrDefault(i => i.Id == e.CatalogId) is { } same) return same;
        }
        var term = $"{e.Title} {e.Artist}";
        lock (lookups) lookups.TryGetValue(term, out found);
        if (found == null)
        {
            found = await Fetch(term, CatalogKind.Song, 25, cancel);
            Remember(term, found);
        }
        var title = TitleFingerprint.Of(e.Title).Core;
        return found.Where(i => TitleFingerprint.Of(i.Title).Core == title && (e.Duration <= 0 || Math.Abs(i.Duration - e.Duration) < 3))
            .OrderByDescending(i => TrackMatcher.AlbumKey(i.Detail) == TrackMatcher.AlbumKey(e.Album)).ThenBy(i => Math.Abs(i.Duration - e.Duration)).FirstOrDefault();
    }

    private void Remember(string key, List<CatalogItem> found) { lock (lookups) { if (lookups.Count > 200) lookups.Clear(); lookups[key] = found; } }

    private async Task<List<CatalogItem>> Fetch(string term, CatalogKind kind, int limit, CancellationToken cancel)
    {
        var entity = kind switch { CatalogKind.Song => "song", CatalogKind.Album => "album", _ => "musicArtist" };
        var url = $"https://itunes.apple.com/search?term={Uri.EscapeDataString(term)}&media=music&entity={entity}&limit={limit}&country={Country}";
        return Decode(await http.GetByteArrayAsync(url, cancel), kind);
    }

    /// <summary>Only Apple's own pages, whatever the answer says.</summary>
    public static string? SafeLink(string? link) => Uri.TryCreate(link, UriKind.Absolute, out var u) && u.Scheme == "https" && (u.Host == "apple.com" || u.Host.EndsWith(".apple.com", StringComparison.OrdinalIgnoreCase)) ? link : null;
    private static string? SafeImage(string? link) => Uri.TryCreate(link, UriKind.Absolute, out var u) && u.Scheme == "https" && u.Host.EndsWith(".mzstatic.com", StringComparison.OrdinalIgnoreCase) ? link!.Replace("100x100", "600x600") : null;

    public static List<CatalogItem> Decode(byte[] json, CatalogKind kind)
    {
        var items = new List<CatalogItem>();
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (!doc.RootElement.TryGetProperty("results", out var results) || results.ValueKind != JsonValueKind.Array) return items;
            foreach (var r in results.EnumerateArray())
            {
                string S(string n) => r.TryGetProperty(n, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString()! : "";
                double N(string n) => r.TryGetProperty(n, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetDouble() : 0;
                var (id, title, link) = kind switch
                {
                    CatalogKind.Song => ((long)N("trackId"), S("trackName"), S("trackViewUrl")),
                    CatalogKind.Album => ((long)N("collectionId"), S("collectionName"), S("collectionViewUrl")),
                    _ => ((long)N("artistId"), S("artistName"), S("artistLinkUrl")),
                };
                if (id == 0 || title.Length == 0 || SafeLink(link) is not { } safe) continue;
                var year = S("releaseDate");
                items.Add(kind switch
                {
                    CatalogKind.Song => new(kind, id, title, S("artistName"), S("collectionName"), N("trackTimeMillis") / 1000, SafeImage(S("artworkUrl100")), safe) { Number = (int)N("trackNumber") },
                    CatalogKind.Album => new(kind, id, title, S("artistName"), year.Length >= 4 ? year[..4] : "", 0, SafeImage(S("artworkUrl100")), safe),
                    _ => new(kind, id, title, S("primaryGenreName"), "", 0, null, safe),
                });
            }
        }
        catch (JsonException) { }
        return items;
    }

    public async Task<byte[]?> ImageAsync(string url, CancellationToken cancel)
    {
        try { return await http.GetByteArrayAsync(url, cancel); }
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException) { return null; }
    }
}
