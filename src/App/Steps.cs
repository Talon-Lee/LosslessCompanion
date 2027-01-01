using System.Globalization;
using Avalonia.Media.Imaging;

namespace LosslessCompanion.UI;

/// <summary>The app driven by a list of steps, for screenshots here and for trying it out on a PC: size=1040x640 theme=Moon dark light en zh go=Albums
/// album=0 playlist=0 play=0 jump=2 repeat=Album seek=60 queue=on player=on scroll=300 review pick merge export close</summary>
public static class Steps
{
    private static AppModel M => App.Model;
    public static double Number(string s) => double.Parse(s, CultureInfo.InvariantCulture);

    /// <summary>False when there is no such step.</summary>
    public static bool Do(string name, string value)
    {
        var n = int.TryParse(value, out var i) ? i : 0;
        var on = value != "off";
        switch (name)
        {
            case "size": var s = value.Split('x'); (App.Window.Width, App.Window.Height) = (int.Parse(s[0]), int.Parse(s[1])); break;
            case "theme": M.Settings.Theme = Enum.Parse<ColorTheme>(value); App.ApplyTheme(); break;
            case "dark" or "light": M.Settings.Appearance = name == "dark" ? AppearanceMode.Dark : AppearanceMode.Light; App.ApplyTheme(); break;
            case "en" or "zh": M.Settings.Language = name == "en" ? AppLanguage.English : AppLanguage.Chinese; App.ApplyLanguage(); break;
            case "go": App.Nav.Go(new Destination.Section(Enum.Parse<Place>(value))); break;
            case "album": App.Nav.Open(new Destination.Album(M.Index.Albums[n].Id)); break;
            case "musicalbum": App.Nav.Open(new Destination.MusicAlbum(M.Index.MusicAlbums[n].Id)); break;
            case "artist": App.Nav.Open(new Destination.Artist(M.Index.Artists[n].Name)); break;
            case "playlist": App.Nav.Go(new Destination.Playlist(M.Music.Playlists[n].Id)); break;
            case "play": var p = M.Music.Playlists[n]; M.Play(p.Entries.Select(e => new AlbumSong(e, null)), null, p.Id); break;
            case "playalbum": M.Play(M.Index.Albums[n].Tracks); break;
            case "jump": M.Player.Jump(n); break;
            case "repeat": M.Player.Repeat = Enum.Parse<RepeatMode>(value); break;
            case "seek": M.Player.Seek(Number(value)); break;
            case "queue": App.Window.ShowsQueue = on; break;
            case "sidebar": App.Window.ShowsSidebar = on; break;
            case "player": App.Window.ShowsPlayer = on; break;
            case "scroll": App.Nav.Top.Scroll.Offset = new(0, Number(value)); break;
            case "review": ReviewDialog.Show(M.ReviewQueue); break;
            case "pick": PickerDialog.Show(M.Music.Library.First(e => M.Match(e) != null)); break;
            case "merge": MergeDialog.Show(M.Index.Albums[0]); break;
            case "export": ExportDialog.Show(M.Index.Artists[0].Name, M.Index.Artists[0].Albums); break;
            case "close": App.Window.Sheets.Close(); break;
            default: return false;
        }
        return true;
    }

    /// <summary>What the window would show, drawn into a file.</summary>
    public static void Draw(string file)
    {
        var w = App.Window;
        var scale = w.RenderScaling;
        using var image = new RenderTargetBitmap(new((int)Math.Ceiling(w.ClientSize.Width * scale), (int)Math.Ceiling(w.ClientSize.Height * scale)), new(96 * scale, 96 * scale));
        image.Render(w);
        image.Save(file, PngBitmapEncoderOptions.Default);
    }
}
