namespace LosslessCompanion.Tests;

public static class Make
{
    static Make()
    {
        // Windows has a dictionary for this; the few words that the tests need are enough here.
        var readings = new Dictionary<string, string> { ["夏灯篭"] = "なつとうろう", ["再会"] = "さいかい", ["神様になった日"] = "かみさまになったひ", ["満ちてゆく"] = "みちてゆく", ["蜜蜂"] = "みつばち" };
        TitleFingerprint.JapaneseReader = t => readings.GetValueOrDefault(t);
        TitleFingerprint.ResetReadings();
    }
    public static void Ready() { }

    public static LibraryTrack Track(string title, string artist = "Artist", string album = "Album", int number = 1, double seconds = 200, double rate = 44_100, int bits = 16, string? path = null) => new()
    {
        Path = path ?? $"/music/{artist}/{album}/{number} {title}.flac", Title = title, Artist = artist, Album = album, TrackNumber = number, DiscNumber = 1,
        SampleRate = (int)rate, Bits = bits, Frames = (long)(seconds * rate), Codec = "flac",
    };

    public static MusicEntry Entry(string title, string artist = "Artist", string album = "Album", int number = 1, double seconds = 200, string? id = null) => new()
        { TrackId = id ?? title + "|" + artist + "|" + album, Title = title, Artist = artist, Album = album, Duration = seconds, TrackNumber = number, DiscNumber = 1, Year = 2020 };

    public static LibraryTrack Track2(string title, string artist, string album, double seconds, int number = 0, string? folder = null, int year = 0) => new()
    {
        Path = $"/Music/{folder ?? album}/{number} {title}.flac", Title = title, Artist = artist, Album = album, TrackNumber = number, Year = year,
        SampleRate = 44100, Bits = 16, Frames = (long)(seconds * 44100), Codec = "flac",
    };

    public static MusicEntry Entry2(string title, string artist, string album, double seconds, int number = 0, string? id = null, int year = 0) => new()
        { TrackId = id ?? $"{title}|{artist}|{album}", Title = title, Artist = artist, Album = album, Duration = seconds, TrackNumber = number, DiscNumber = 1, Year = year };

    public static Dictionary<string, string> Resolve(List<LibraryTrack> tracks, List<MusicEntry> entries) =>
        MatchResolver.Resolve(tracks, entries, new()).Matches.ToDictionary(m => m.Key, m => m.Value.Track.Title);
}

public static class Check
{
    public static void Equal<T>(T expected, T actual) => Assert.Equal(expected, actual);
    public static void NotEqual<T>(T expected, T actual) => Assert.NotEqual(expected, actual);
}
