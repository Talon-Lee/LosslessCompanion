namespace LosslessCompanion.Tests;

/// <summary>Finding the file of a song of Apple Music: order, filter, place.</summary>
public class LocalMatchCandidatesTests
{
    public LocalMatchCandidatesTests() => Make.Ready();

    private static LibraryTrack T(string title, string artist = "Me", double seconds = 200, string? name = null) => Make.Track(title, artist, "Album", 0, seconds, path: $"/m/{name ?? artist + " " + title}.flac");
    private static LibraryTrack At(string path, string title = "Song") => Make.Track(title, "Me", path: path);
    private static MusicEntry Song(string title = "Song", string artist = "Me", double seconds = 200) => Make.Entry(title, artist, "Other album", 0, seconds);
    private static LocalMatchCandidates Of(MusicEntry e, params LibraryTrack[] tracks) => new(e, new LocalMatchIndex(tracks));
    private static IEnumerable<string> Paths(List<LocalMatchCandidates.Candidate> c) => c.Select(x => x.Track.Path);

    [Fact] public void ExactArtistThenCloserLengthComeFirst()
    {
        LibraryTrack other = T("Song", "Other"), exact = T("Song", seconds: 230);
        Assert.Equal([exact.Path, other.Path], Paths(Of(Song(), other, exact).Suggestions()));
        LibraryTrack far = T("Song", seconds: 260, name: "far"), near = T("Song", seconds: 201, name: "near");
        Assert.Equal([near.Path, far.Path], Paths(Of(Song(), far, near).Suggestions()));
    }

    [Fact] public void SuggestionsLeaveOutUnrelatedSongsButSearchFindsThem()
    {
        var unrelated = T("Other", "Nobody", 300);
        var found = Of(Song(), unrelated);
        Assert.Empty(found.Suggestions());
        Assert.Equal([unrelated.Path], Paths(found.Search("ＯＴＨＥＲ nobody")));
        var many = Enumerable.Range(0, 10).Select(i => T("Song", seconds: 200 + i, name: "n" + i)).ToArray();
        Assert.Equal(many.Take(3).Select(t => t.Path), Paths(Of(Song(), many).Search("song", 3)));
    }

    private static IEnumerable<string> Locate(string text, LibraryTrack[] tracks, MusicEntry? entry = null) =>
        FileLocation.Parse(text, "/Users/me") is { } place ? Paths(Of(entry ?? Song("Another", "Nobody", 10), tracks).Search(place)) : [];

    [Fact] public void WordsAndPastedPathsFindFiles()
    {
        LibraryTrack a = At("/Users/me/Music/Blue Album/01 One.flac"), b = At("/Users/me/Music/Blue Album/02 Two.flac"), c = At("/Users/me/Music/日本/Red/01 One.flac");
        LibraryTrack[] all = [a, b, c];
        Assert.Equal([c.Path], Locate("red 日本", all));
        Assert.Equal([a.Path], Locate("blue/01", all));
        Assert.Equal([a.Path], Locate($"  \"{a.Path}\"\n", all));
        Assert.Equal([a.Path, b.Path], Locate("~/music/blue album", all));
        Assert.Equal([a.Path, b.Path], Locate(@"\Users\me\Music\Blue Album\", all));
        Assert.Equal([a.Path], Locate("file:///Users/me/Music/Blue%20Album/01%20One.flac", all));
        Assert.Empty(Locate("Yorushika", all));
        Assert.Equal(@"c:/music/x.flac", FileLocation.Parse(@"C:\Music\X.flac")!.PathStart);
        Assert.Null(FileLocation.Parse("  "));
        Assert.Null(FileLocation.Parse("\"\""));
    }

    [Fact] public void DecomposedNamesAreFoundAndLikelyOnesComeFirst()
    {
        var kana = At("/Users/me/Music/がぎ/01.flac".Normalize(System.Text.NormalizationForm.FormD));
        Assert.Equal([kana.Path], Locate("/Users/me/Music/がぎ", [kana]));
        Assert.Equal([kana.Path], Locate("がぎ", [kana]));
        LibraryTrack[] tracks = [At("/m/A/10 J.flac", "J"), At("/m/A/2 B.flac", "B"), At("/m/A/3 Song.flac")];
        Assert.Equal(["/m/A/3 Song.flac", "/m/A/2 B.flac", "/m/A/10 J.flac"], Locate("/m/A", tracks, Song()));
    }

    [Fact] public void DisplayedPathStartsInsideTheMusicFolder()
    {
        var root = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "Music");
        var inside = System.IO.Path.Combine(root, "Ado", "1.flac");
        Assert.Equal(System.IO.Path.Combine("Ado", "1.flac"), FileLocation.DisplayPath(inside, [System.IO.Path.GetTempPath(), root]));
        Assert.Equal("/elsewhere/1.flac", FileLocation.DisplayPath("/elsewhere/1.flac", [root]));
    }
}
