using System.Security.Cryptography;
using System.Text;
using Avalonia.Animation;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Avalonia.Threading;
using SkiaSharp;

namespace LosslessCompanion.UI;

/// <summary>Where a cover comes from: a file, or an album in Apple Music that is looked up in the catalogue.</summary>
public sealed record Cover(LibraryTrack? Local, MusicEntry? Stream)
{
    /// <summary>Songs of one album share a picture. A folder can hold several albums, so its name counts too.</summary>
    public string Key => Local is { } t ? "local:" + t.Folder + "\n" + t.Album : Stream is { } e ? "stream:" + e.Album + "\n" + e.Owner : "";
    public static readonly Cover None = new(null, null);
    public static Cover Of(LibraryTrack t) => new(t, null);
    public static Cover Of(QueueItem i) => new(i.Local ?? (i.Stream is { } e ? App.Model.Match(e)?.Track : null), i.Stream);
    public static Cover Of(MusicEntry e) => new(App.Model.Match(e)?.Track, e);
}

public static class ArtworkStore
{
    private sealed record Entry(Bitmap? Image, int Width) { public long Used; public long Bytes => Weight(Image); }
    private static long Weight(Bitmap? b) => b == null ? 200 : (long)b.PixelSize.Width * b.PixelSize.Height * 4;

    /// <summary>The pixels are outside the managed memory, where the collector does not see them and would leave them for minutes.</summary>
    private sealed class Pressure
    {
        private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<Bitmap, Pressure> All = [];
        private readonly long bytes;
        private Pressure(long bytes) { this.bytes = bytes; GC.AddMemoryPressure(bytes); }
        ~Pressure() => GC.RemoveMemoryPressure(bytes);
        public static Bitmap Of(Bitmap b) { All.Add(b, new(Weight(b))); return b; }
    }

    private static readonly Dictionary<string, Entry> Memory = [];
    private static readonly Dictionary<string, Task<byte[]?>> Reading = [];
    private static readonly SemaphoreSlim Disk = new(4), Net = new(2);
    private static readonly string[] Names = ["cover", "folder", "front", "albumart"], Extensions = [".jpg", ".jpeg", ".png", ".webp"];
    private static long clock;
    private const long Limit = 96 << 20;
    public static long Size { get; private set; }

    /// <summary>Set by the preview and tests, which must not ask the network.</summary>
    public static bool IsOffline { get; set; }

    private static string Slot(Cover c, int width) => width + "|" + c.Key;
    private static int Step(double pixels) => pixels <= 90 ? 90 : pixels <= 200 ? 200 : pixels <= 400 ? 400 : pixels <= 700 ? 700 : 1300;

    public static bool TryGet(Cover c, double pixels, out Bitmap? image)
    {
        image = null;
        if (c.Key.Length == 0) return true;
        if (Memory.TryGetValue(Slot(c, Step(pixels)), out var e)) { e.Used = ++clock; image = e.Image; return true; }
        return false;
    }

    /// <summary>Any size that is already here, to show something while the right one is read.</summary>
    public static Bitmap? Borrow(Cover c) => new[] { 200, 400, 90, 700, 1300 }.Select(w => Memory.GetValueOrDefault(Slot(c, w))?.Image).FirstOrDefault(i => i != null);

    public static async Task<Bitmap?> Load(Cover c, double pixels)
    {
        if (TryGet(c, pixels, out var known)) return known;
        var width = Step(pixels);
        if (!Reading.TryGetValue(c.Key, out var data)) Reading[c.Key] = data = Task.Run(() => Data(c));
        var bytes = await data;
        Reading.Remove(c.Key);
        var image = bytes == null ? null : await Task.Run(() => Decode(bytes, width));
        var entry = new Entry(image, width) { Used = ++clock };
        if (Memory.Remove(Slot(c, width), out var twice)) Size -= twice.Bytes;
        if ((Size += entry.Bytes) > Limit)
            foreach (var (k, old) in Memory.OrderBy(e => e.Value.Used).ToList())
            {
                if (Size <= Limit * 3 / 4) break;
                Memory.Remove(k);
                Size -= old.Bytes;
            }
        Memory[Slot(c, width)] = entry;
        return image;
    }

    /// <summary>
    /// The picture at this width, in the colours of the screen. Reading it through a stream, as <see cref="Bitmap"/> does, leaves copies as large as
    /// the files in a pool that nobody empties: hundreds of megabytes after a look through the albums.
    /// </summary>
    public static unsafe Bitmap? Decode(byte[] bytes, int width)
    {
        try
        {
            fixed (byte* p = bytes)
            {
                using var data = SKData.Create((nint)p, bytes.Length);
                using var codec = SKCodec.Create(data);
                if (codec == null) return null;
                var full = codec.Info;
                // A JPEG can be read at some smaller sizes at once. The nearest one may be too small.
                var size = full.Size;
                for (var step = 1; step < 8 && size.Width == full.Width; step++) if (codec.GetScaledDimensions(step / 8f) is var s && s.Width >= width) size = s;
                using var srgb = SKColorSpace.CreateSrgb();
                SKImageInfo Info(int w, int h) => new(w, h, SKColorType.Bgra8888, full.IsOpaque ? SKAlphaType.Opaque : SKAlphaType.Premul, srgb);
                using var read = new SKBitmap(Info(size.Width, size.Height));
                if (codec.GetPixels(read.Info, read.GetPixels()) is not (SKCodecResult.Success or SKCodecResult.IncompleteInput or SKCodecResult.ErrorInInput)) return null;
                var wanted = Info(width, Math.Max(1, (int)Math.Round((double)width * full.Height / full.Width)));
                using var scaled = read.Width == wanted.Width ? null : read.Resize(wanted, read.Width < wanted.Width ? new SKSamplingOptions(SKCubicResampler.Mitchell) : new SKSamplingOptions(SKFilterMode.Linear, SKMipmapMode.Linear));
                var result = scaled ?? read;
                return Pressure.Of(new(PixelFormat.Bgra8888, full.IsOpaque ? AlphaFormat.Opaque : AlphaFormat.Premul, result.GetPixels(), new(result.Width, result.Height), new(96, 96), result.RowBytes));
            }
        }
        catch (Exception) { return null; }   // whatever is wrong with a picture, the page has to go on without it
    }

    private static async Task<byte[]?> Data(Cover c)
    {
        if (c.Local is { } t)
        {
            await Disk.WaitAsync();
            try
            {
                if (AudioFiles.Cover(t.Path) is { } embedded) return embedded;
                foreach (var folder in new[] { t.Folder, Path.GetDirectoryName(t.Folder) })
                    if (folder != null && Directory.Exists(folder))
                        foreach (var f in Directory.EnumerateFiles(folder))
                            if (Names.Contains(Path.GetFileNameWithoutExtension(f), StringComparer.OrdinalIgnoreCase) && Extensions.Contains(Path.GetExtension(f), StringComparer.OrdinalIgnoreCase)) return await File.ReadAllBytesAsync(f);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
            finally { Disk.Release(); }
        }
        // Apple Music has the cover of nearly every song of its library on this computer.
        if (c.Stream is { } mine && App.Model.AppleArtwork.Find(mine.TrackId) is { } cached)
            try { return await File.ReadAllBytesAsync(cached); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        if (c.Stream is not { Album.Length: > 0 } entry || IsOffline) return null;
        var file = Path.Combine(AppPaths.Artwork, Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(entry.Album + "\n" + entry.Owner)).AsSpan(0, 16)) + ".img");
        if (File.Exists(file)) return await File.ReadAllBytesAsync(file) is { Length: > 0 } saved ? saved : null;
        await Net.WaitAsync();
        try
        {
            var item = await App.Model.Catalog.FindAsync(entry, default);
            var bytes = item?.Artwork is { } url ? await App.Model.Catalog.ImageAsync(url, default) : null;
            Directory.CreateDirectory(AppPaths.Artwork);
            // An empty file says that there is none, so nobody asks again.
            await File.WriteAllBytesAsync(file, bytes ?? []);
            return bytes;
        }
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException or IOException) { return null; }
        finally { Net.Release(); }
    }

    public static void Clear()
    {
        Memory.Clear();
        Size = 0;
        try { if (Directory.Exists(AppPaths.Artwork)) Directory.Delete(AppPaths.Artwork, true); } catch (IOException) { }
        Cleared?.Invoke();
    }
    public static event Action? Cleared;

    /// <summary>The cover as nine soft patches of colour, a little calmer and a little fuller than the picture.</summary>
    public static unsafe Bitmap? Soften(Bitmap source)
    {
        const int cells = 3, cell = 8, n = cells * cell, size = 48;
        var pixels = new uint[n * n];
        bool isRgba;
        using (var small = source.CreateScaledBitmap(new(n, n), BitmapInterpolationMode.HighQuality))
        {
            isRgba = small.Format == PixelFormat.Rgba8888;
            fixed (uint* p = pixels) small.CopyPixels(new(0, 0, n, n), (nint)p, n * n * 4, n * 4);
        }
        var patches = new System.Numerics.Vector3[cells * cells];
        for (var y = 0; y < n; y++)
            for (var x = 0; x < n; x++)
            {
                var v = pixels[y * n + x];
                var (low, high) = ((float)(v & 255), (float)(v >> 16 & 255));
                patches[y / cell * cells + x / cell] += new System.Numerics.Vector3(isRgba ? low : high, v >> 8 & 255, isRgba ? high : low) / (cell * cell);
            }
        var mean = patches.Aggregate((a, b) => a + b) / patches.Length;
        for (var i = 0; i < patches.Length; i++)
        {
            var c = mean + (patches[i] - mean) * 0.7f;
            var top = Math.Max(c.X, Math.Max(c.Y, c.Z));
            patches[i] = System.Numerics.Vector3.Clamp(new System.Numerics.Vector3(top) + (c - new System.Numerics.Vector3(top)) * 1.15f, default, new(255));
        }
        var target = new WriteableBitmap(new(size, size), new(96, 96), PixelFormat.Bgra8888, AlphaFormat.Opaque);
        using var b = target.Lock();
        for (var y = 0; y < size; y++)
            for (var x = 0; x < size; x++)
            {
                static (int, float) At(int i) { var f = i * (cells - 1f) / (size - 1); var k = Math.Min((int)f, cells - 2); f -= k; return (k, f * f * (3 - 2 * f)); }
                var ((cx, fx), (cy, fy)) = (At(x), At(y));
                var c = System.Numerics.Vector3.Lerp(System.Numerics.Vector3.Lerp(patches[cy * cells + cx], patches[cy * cells + cx + 1], fx),
                    System.Numerics.Vector3.Lerp(patches[(cy + 1) * cells + cx], patches[(cy + 1) * cells + cx + 1], fx), fy);
                ((uint*)(b.Address + y * b.RowBytes))[x] = 0xFF000000 | (uint)c.X << 16 | (uint)c.Y << 8 | (uint)c.Z;
            }
        return target;
    }
}

/// <summary>A cover in a square. Pictures from the cache are there at once; a late one fades in, and only then does the note appear while waiting.</summary>
public sealed class ArtworkView : Panel
{
    private readonly Border frame;
    private readonly Image image = new() { Stretch = Stretch.UniformToFill };
    private readonly Control symbol;
    private Cover? cover;
    private double side;
    public Bitmap? Current => image.Source as Bitmap;
    public event Action? Arrived;

    public ArtworkView(double side, double radius)
    {
        this.side = side;
        Width = Height = side;
        symbol = Ui.Icon(Icons.Note, Math.Clamp(side * 0.34, 14, 72), Look.Tertiary);
        frame = new() { CornerRadius = new(radius), ClipToBounds = true, Background = Look.InkAt(0.06), Child = Ui.Layers(symbol, image) };
        Children.Add(frame);
    }

    // The store lives as long as the app, so only a view on the screen may be known to it.
    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e) { base.OnAttachedToVisualTree(e); ArtworkStore.Cleared += Again; }
    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e) { base.OnDetachedFromVisualTree(e); ArtworkStore.Cleared -= Again; }
    private void Again() { var c = cover; cover = null; if (c != null) Show(c); }

    public void Resize(double newSide)
    {
        if (Math.Abs(newSide - side) < 0.5) return;
        side = newSide;
        Width = Height = side;
        if (cover is { } c) { cover = null; Show(c); }
    }

    public void Show(Cover c)
    {
        if (cover?.Key == c.Key) return;
        cover = c;
        var pixels = side * (TopLevel.GetTopLevel(this)?.RenderScaling ?? 1.5);
        if (ArtworkStore.TryGet(c, pixels, out var known)) { Set(known, false); return; }
        var borrowed = ArtworkStore.Borrow(c);
        Set(borrowed, false);
        if (borrowed == null) symbol.Opacity = 0;
        _ = Load(c, pixels, borrowed == null);
    }

    private async Task Load(Cover c, double pixels, bool fades)
    {
        var started = Environment.TickCount64;
        var loaded = await ArtworkStore.Load(c, pixels);
        if (cover?.Key != c.Key) return;
        Set(loaded, fades && Environment.TickCount64 - started > 100);
    }

    private void Set(Bitmap? b, bool fades)
    {
        symbol.Opacity = b == null ? 1 : 0;
        image.Transitions = null;
        if (fades && b != null)
        {
            image.Opacity = 0;
            image.Transitions = [Ui.Fade(OpacityProperty, Motion.Release)];
        }
        image.Source = b;
        image.Opacity = 1;
        Arrived?.Invoke();
    }
}

/// <summary>Four covers of a playlist, or one when there are fewer than four albums.</summary>
public sealed class MosaicView : Panel
{
    private readonly double side, radius;
    private string key = "";
    public MosaicView(double side, double radius) { this.side = side; this.radius = radius; Width = Height = side; }

    public void Show(IReadOnlyList<Cover> covers)
    {
        var k = string.Join('|', covers.Select(c => c.Key));
        if (k == key && Children.Count > 0) return;
        key = k;
        Children.Clear();
        if (covers.Count < 4) { var one = new ArtworkView(side, radius); one.Show(covers.Count > 0 ? covers[0] : Cover.None); Children.Add(one); return; }
        var grid = new Avalonia.Controls.Primitives.UniformGrid { Rows = 2, Columns = 2 };
        foreach (var c in covers.Take(4)) { var v = new ArtworkView(side / 2, 0); v.Show(c); grid.Children.Add(v); }
        Children.Add(new Border { CornerRadius = new(radius), ClipToBounds = true, Child = grid });
    }

    public static List<Cover> Covers(IEnumerable<MusicEntry> entries, int limit = 4)
    {
        // Covers of files first: they are here already and need no look into the catalogue.
        var seen = new HashSet<string>();
        List<Cover> local = [], stream = [];
        foreach (var e in entries)
        {
            var c = Cover.Of(e);
            if (!seen.Add(c.Key)) continue;
            (c.Local != null ? local : stream).Add(c);
            if (local.Count >= limit) break;
        }
        return [.. local, .. stream.Take(limit - local.Count)];
    }
}

/// <summary>The colours of a cover behind the head of a page, or behind the whole player.</summary>
public sealed class BackdropView : Panel
{
    private readonly bool isFull;
    private string key = "";
    public BackdropView(bool full)
    {
        isFull = full;
        IsHitTestVisible = false;
        ClipToBounds = true;
        if (!full)
        {
            Height = 460;
            VerticalAlignment = VerticalAlignment.Top;
            OpacityMask = new LinearGradientBrush { StartPoint = new(0, 0, RelativeUnit.Relative), EndPoint = new(0, 1, RelativeUnit.Relative), GradientStops = { new(Colors.Black, 0), new(Look.WithAlpha(Colors.Black, 0.6), 0.45), new(Look.WithAlpha(Colors.Black, 0.18), 0.75), new(Colors.Transparent, 1) } };
        }
    }

    public async void Show(Cover c)
    {
        if (key == c.Key) return;
        key = c.Key;
        var bitmap = ArtworkStore.Borrow(c) ?? await ArtworkStore.Load(c, 200);
        if (key != c.Key) return;
        var colours = bitmap == null ? null : ArtworkStore.Soften(bitmap);
        var old = Children.ToList();
        if (colours != null)
        {
            var strength = isFull ? Look.IsDark ? 0.42 : 0.34 : Look.IsDark ? 0.5 : 0.42;
            var i = new Image { Source = colours, Stretch = Stretch.Fill, Opacity = old.Count == 0 ? strength : 0 };
            RenderOptions.SetBitmapInterpolationMode(i, BitmapInterpolationMode.HighQuality);
            Children.Add(i);
            if (old.Count > 0)
            {
                i.Transitions = [new DoubleTransition { Property = OpacityProperty, Duration = Motion.Backdrop }];
                Dispatcher.UIThread.Post(() => i.Opacity = strength, DispatcherPriority.Loaded);
            }
        }
        foreach (var o in old) { o.Transitions = [new DoubleTransition { Property = OpacityProperty, Duration = Motion.Backdrop }]; o.Opacity = 0; }
        if (old.Count > 0) DispatcherTimer.RunOnce(() => { foreach (var o in old) Children.Remove(o); }, Motion.Backdrop);
    }
}
