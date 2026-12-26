namespace LosslessCompanion;

public enum TrackSortKey { Original, Title, Artist, Album, Genre, Year, Duration, DateAdded, Plays }

public readonly record struct TrackSort(TrackSortKey Key, bool Ascending)
{
    public static readonly TrackSort Original = new(TrackSortKey.Original, true);
    public static readonly TrackSortKey[] Selectable = [TrackSortKey.Title, TrackSortKey.Artist, TrackSortKey.Album, TrackSortKey.Genre, TrackSortKey.Year, TrackSortKey.Duration, TrackSortKey.DateAdded];

    public static string Title(TrackSortKey k) => k switch
    {
        TrackSortKey.Original => L.T("原始順序"),
        TrackSortKey.Title => L.T("歌名"),
        TrackSortKey.Artist => L.Field("歌手"),
        TrackSortKey.Album => L.Field("專輯"),
        TrackSortKey.Genre => L.T("類型"),
        TrackSortKey.Year => L.T("年份"),
        TrackSortKey.Duration => L.T("時長"),
        TrackSortKey.DateAdded => L.T("加入日期"),
        _ => L.T("播放次數"),
    };

    /// <summary>Dates, years and counts begin with the largest.</summary>
    public static bool DefaultAscending(TrackSortKey k) => k is not (TrackSortKey.DateAdded or TrackSortKey.Year or TrackSortKey.Plays);
    public TrackSort Tapped(TrackSortKey k) => k == Key ? new(k, !Ascending) : new(k, DefaultAscending(k));
}

public sealed record SortFields(string Title, string Artist, string Album, string Genre, int Year, double Duration, double DateAdded, int Disc, int Number, int Plays = 0)
{
    public static SortFields Of(MusicEntry e) => new(e.Title, e.Owner, e.Album, e.Genre ?? "", e.Year, e.Duration, e.DateAdded, e.DiscNumber, e.TrackNumber);
    public static SortFields Of(LibraryTrack t, double added, int plays) => new(t.Title, t.AlbumArtist ?? t.Artist, t.Album, t.Genre ?? "", t.Year, t.Duration, added, t.DiscNumber, t.TrackNumber, plays);
}

public static class TrackSorter
{
    /// <summary>Ties go by artist, album, disc and track. What is missing comes last in either direction.</summary>
    public static List<T> Sorted<T>(IReadOnlyList<T> items, TrackSort sort, Func<T, SortFields> fields)
    {
        if (sort.Key == TrackSortKey.Original) return sort.Ascending ? [.. items] : [.. items.Reverse()];
        var rows = items.Select((item, i) => (Item: item, Offset: i, F: fields(item))).ToList();
        var keys = new Dictionary<string, System.Globalization.SortKey>(StringComparer.Ordinal);
        System.Globalization.SortKey Key(string s) => keys.TryGetValue(s, out var k) ? k : keys[s] = NaturalOrder.Shared.Key(s);
        foreach (var r in rows) { Key(r.F.Artist); Key(r.F.Album); if (sort.Key == TrackSortKey.Title) Key(r.F.Title); else if (sort.Key == TrackSortKey.Genre) Key(r.F.Genre); }

        int Text(string a, string b, bool ascending)
        {
            if ((a.Length == 0) != (b.Length == 0)) return a.Length == 0 ? 1 : -1;
            var r = System.Globalization.SortKey.Compare(Key(a), Key(b));
            return ascending ? r : -r;
        }
        int Number(double a, double b)
        {
            if (a == b) return 0;
            if ((a == 0) != (b == 0)) return a == 0 ? 1 : -1;
            return sort.Ascending ? a.CompareTo(b) : b.CompareTo(a);
        }
        rows.Sort((a, b) =>
        {
            SortFields x = a.F, y = b.F;
            var r = sort.Key switch
            {
                TrackSortKey.Title => Text(x.Title, y.Title, sort.Ascending),
                TrackSortKey.Artist => Text(x.Artist, y.Artist, sort.Ascending),
                TrackSortKey.Album => Text(x.Album, y.Album, sort.Ascending),
                TrackSortKey.Genre => Text(x.Genre, y.Genre, sort.Ascending),
                TrackSortKey.Year => Number(x.Year, y.Year),
                TrackSortKey.Duration => Number(x.Duration, y.Duration),
                TrackSortKey.DateAdded => Number(x.DateAdded, y.DateAdded),
                _ => Number(x.Plays, y.Plays),
            };
            if (r == 0 && sort.Key != TrackSortKey.Artist) r = Text(x.Artist, y.Artist, true);
            if (r == 0 && sort.Key != TrackSortKey.Album) r = Text(x.Album, y.Album, true);
            if (r == 0) r = x.Disc.CompareTo(y.Disc);
            if (r == 0) r = x.Number.CompareTo(y.Number);
            return r != 0 ? r : a.Offset.CompareTo(b.Offset);
        });
        return rows.Select(r => r.Item).ToList();
    }
}

public enum AlbumSortKey { Title, Artist, Year, DateAdded, SampleRate }

public static class AlbumSorter
{
    public static string Title(this AlbumSortKey k) => k switch
    {
        AlbumSortKey.Title => L.T("標題"),
        AlbumSortKey.Artist => L.Field("歌手"),
        AlbumSortKey.Year => L.T("年份"),
        AlbumSortKey.DateAdded => L.T("加入日期"),
        _ => L.T("取樣率"),
    };

    /// <summary>The index already lists albums by title.</summary>
    public static List<AlbumGroup> Sorted(this AlbumSortKey k, IEnumerable<AlbumGroup> albums) => k switch
    {
        AlbumSortKey.Artist => albums.OrderBy(a => a.Artist, NaturalOrder.Shared).ThenBy(a => a.Title, NaturalOrder.Shared).ToList(),
        AlbumSortKey.Year => albums.OrderByDescending(a => a.Year).ThenBy(a => a.Title, NaturalOrder.Shared).ToList(),
        AlbumSortKey.DateAdded => albums.OrderByDescending(a => a.AddedAt).ToList(),
        _ => albums.ToList(),
    };
}
