using Avalonia.Animation;

namespace LosslessCompanion.UI;

public sealed class QueueRow : Panel
{
    private readonly Border fill = new() { CornerRadius = new(Look.SelectionRadius) };
    /// <summary>Solid under a song that is carried, so nothing shows through it.</summary>
    private readonly Border lifted = new() { CornerRadius = new(Look.SelectionRadius), Background = Look.Lifted, BoxShadow = BoxShadows.Parse("0 2 12 0 #33000000"), Opacity = 0 };
    private readonly Grid body;
    private readonly ArtworkView art = new(36, Look.SmallArtworkRadius);
    private readonly Border veil;
    private readonly PlayingBars bars = new() { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock title = Ui.Text("", 13), artist = Ui.Text("", 12, brush: Look.Secondary);
    private readonly Control star = Ui.Icon(Icons.StarFill, 12, Look.Secondary);
    private readonly Panel route = new();
    private readonly Key remove;
    public int Index { get; private set; }
    private bool isCurrent, isPast;
    public Action<QueueRow>? Removed;

    public QueueRow()
    {
        Height = 48;
        Background = Brushes.Transparent;
        Margin = new(8, 0);
        veil = new() { CornerRadius = new(Look.SmallArtworkRadius), Background = new SolidColorBrush(Colors.Black, 0.46), Child = bars, Width = 36, Height = 36 };
        remove = Keys.Round(Icons.Dismiss, 28, 13, () => Removed?.Invoke(this), L.T("從待播清單移除"), brush: Look.Secondary);
        remove.Opacity = 0;
        remove.IsHitTestVisible = false;
        Children.Add(lifted);
        Children.Add(fill);
        body = Ui.Columns("Auto,9,*,6,Auto", Ui.Layers(art, veil), null, Ui.Column(0, title, artist).With(s => s.VerticalAlignment = VerticalAlignment.Center), null, Ui.Layers(Ui.Row(6, route, star).At(HorizontalAlignment.Right), remove)).Margin(8, 0, 8);
        Children.Add(body);
        PointerEntered += (_, _) => Paint();
        PointerExited += (_, _) => Paint();
        this.Context(() => App.Model.Player.Queue.ElementAtOrDefault(Index) is { } i ? Menu(i) : []);
    }

    private IEnumerable<Control> Menu(QueueItem i)
    {
        var m = App.Model;
        if (m.LocalAlbum(i) is { } a) yield return Menus.Item(L.T("前往本地專輯"), () => App.Nav.Open(new Destination.Album(a.Id)));
        if (m.MusicAlbum(i) is { } b) yield return Menus.Item(L.T("前往 Apple Music 專輯"), () => App.Nav.Open(new Destination.MusicAlbum(b.Id)));
        yield return Menus.Line;
        foreach (var c in Commands.Pairing(i)) yield return c;
        if (!isCurrent) yield return Menus.Item(L.T("從待播清單移除"), () => Removed?.Invoke(this));
    }

    public void Show(int index, QueueItem i, int current)
    {
        Index = index;
        artist.Foreground = index == current ? Look.InkAt(0.9) : Look.Secondary;
        (isCurrent, isPast) = (index == current, index < current);
        art.Show(Cover.Of(i));
        title.Text = i.Title;
        artist.Text = i.Artist;
        title.FontWeight = isCurrent ? FontWeight.SemiBold : FontWeight.Medium;
        star.IsVisible = App.Model.IsFavorite(i);
        route.Children.Clear();
        if (i.Route == PlaybackRoute.AppleMusic) route.Children.Add(Tags.Route(i.Route));
        veil.IsVisible = isCurrent;
        bars.Moves = isCurrent && App.Model.Player.Status == PlaybackStatus.Playing;
        this.Named($"{i.Title}, {i.Artist}");
        Paint();
    }

    /// <summary>Lifts off at once; comes down only when the row has landed.</summary>
    public void Lift(bool on)
    {
        lifted.Transitions = on ? null : [new DoubleTransition { Property = OpacityProperty, Duration = Motion.Hover, Delay = Motion.Ms(160) }];
        lifted.Opacity = on ? 1 : 0;
    }

    private void Paint()
    {
        // The row that plays has the surface of the selection under it. Its own fill stays until the light has arrived.
        fill.Transitions = isCurrent && Hand.Moves ? [new DoubleTransition { Property = OpacityProperty, Duration = Motion.Hover, Delay = Motion.Ms(200) }] : null;
        if (!isCurrent && IsPointerOver) fill.Background = Look.InkAt(0.06);
        fill.Opacity = !isCurrent && IsPointerOver ? 1 : 0;
        body.Opacity = isPast ? 0.7 : 1;
        var shows = IsPointerOver && !isCurrent;
        remove.Opacity = shows ? 1 : 0;
        remove.IsHitTestVisible = shows;
        route.Opacity = star.Opacity = shows ? 0 : 1;
    }
}
