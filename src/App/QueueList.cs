using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Threading;

namespace LosslessCompanion.UI;

/// <summary>
/// The lines of the queue at places computed here. Only what can be seen exists. When the queue changes, layout goes to the new places at once and
/// each line then travels there by its own offset, all on one clock with the light.
/// </summary>
public sealed class QueueList : Panel
{
    private sealed class Line(QueueRow row)
    {
        public readonly QueueRow Row = row;
        public readonly TranslateTransform Offset = new();
        public readonly Glide Y = new(), Alpha = new(1);
        public QueueItem Item = null!;
        public double Top;
        public bool Leaves;
    }

    private readonly Dictionary<long, Line> lines = [];
    private readonly Stack<Line> spare = [];
    private readonly SelectionLight light = new(LightShape.Queue);
    private readonly TextBlock[] heads;
    private readonly Frames frames;
    private readonly ScrollViewer scroll;
    private IReadOnlyList<QueueItem> items = [];
    private long[] ids = [];
    private int current = -1;
    private double clock, reach, top;
    private QueueLayout layout = new(0, -1, 0);
    private long? held, landing;
    private Point grabbed;
    private int drop = -1;
    private static Player P => App.Model.Player;

    public QueueList(ScrollViewer scroll)
    {
        this.scroll = scroll;
        frames = new(this, Step);
        TextBlock Head(string t) => Ui.Text(L.T(t), 11, FontWeight.SemiBold, Look.Secondary);
        heads = [Head("已播放"), Head("正在播放"), Head("接下來")];
        Children.Add(light);
        Children.AddRange(heads);
        scroll.ScrollChanged += (_, _) => Scrolled(scroll.Offset.Y);
        scroll.SizeChanged += (_, _) => { layout = layout with { Viewport = scroll.Bounds.Height }; InvalidateMeasure(); };
    }

    private void Scrolled(double at)
    {
        // A new layout only when another line comes into view.
        var was = layout.Rows(top - 200 - reach, top + layout.Viewport + 200 + reach);
        top = at;
        if (layout.Rows(top - 200 - reach, top + layout.Viewport + 200 + reach) != was) InvalidateMeasure();
    }

    public double CurrentTop => layout.CurrentTop;

    /// <summary>Takes the queue as it is now and gets there the way that fits the change. time is how long an edit takes.</summary>
    public void Show(IReadOnlyList<QueueItem> queue, int at, bool jumps, double time = 0.18, bool together = false)
    {
        var next = queue.ToArray();
        var nextIds = next.Select(i => i.Id).ToArray();
        var viewport = scroll.Bounds.Height;
        var change = ListChanges.Queue(ids, current, nextIds, at, viewport);
        if (change == QueueChange.None) { foreach (var l in lines.Values) Bind(l); return; }
        Release(false);
        var was = layout;
        var after = new QueueLayout(next.Length, at, viewport);
        double from = scroll.Offset.Y, to = from, limit = Math.Max(0, after.Height - viewport);
        if (change == QueueChange.Edit && from - limit > viewport / 2) change = QueueChange.Replaced;
        if (jumps || change == QueueChange.Replaced) { to = Math.Min(after.CurrentTop, limit); change = QueueChange.Replaced; }
        else if (change == QueueChange.Song) to = Math.Min(after.CurrentTop, limit);
        else to = Math.Clamp(from + ListChanges.Shift(ids, was, nextIds, after, from), 0, limit);

        var moves = Hand.Moves && change != QueueChange.Replaced;
        var oldIds = ids;
        var oldPlace = new Dictionary<long, int>();
        for (var i = 0; i < oldIds.Length; i++) oldPlace[oldIds[i]] = i;
        var newPlace = new Dictionary<long, int>();
        for (var i = 0; i < nextIds.Length; i++) newPlace[nextIds[i]] = i;
        (items, ids, current, layout, top) = (next, nextIds, at, after, to);
        reach = moves ? Math.Abs(to - from) : 0;
        var duration = change == QueueChange.Song ? 0.42 : time;

        foreach (var (id, l) in lines.ToList())
        {
            if (change != QueueChange.Replaced && newPlace.TryGetValue(id, out var n))
            {
                var y = after.RowTop(n);
                var d = moves ? l.Top - from - (y - to) : -l.Y.Value(clock);
                l.Y.Shift(d);
                l.Y.HeadTo(0, moves ? id == landing ? 0.26 : duration : 0, clock);
                l.Top = y;
                l.Leaves = false;
                l.Alpha.HeadTo(1, 0.14, clock);
            }
            else if (moves && change == QueueChange.Edit)
            {
                // It stays where it was seen and fades.
                l.Top += to - from;
                l.Leaves = true;
                l.Row.IsHitTestVisible = false;
                l.Alpha.HeadTo(0, together ? time : 0.08, clock);
            }
            else Recycle(id, l);
        }
        // What comes into view: from where it was in the old queue, or new.
        var (first, end) = after.Rows(to - 200 - reach, to + viewport + 200 + reach);
        for (var i = first; i < end; i++)
        {
            if (lines.ContainsKey(ids[i])) continue;
            var l = Take(i);
            if (change == QueueChange.Replaced) continue;
            if (oldPlace.TryGetValue(ids[i], out var o)) { if (moves) { l.Y.Jump(was.RowTop(o) - from - (l.Top - to)); l.Y.HeadTo(0, duration, clock); } }
            else if (change == QueueChange.Edit && !Hand.IsKeyboard)
            {
                // It waits for the place to be free.
                l.Alpha.Jump(0);
                l.Alpha.HeadTo(1, together ? time : 0.14, clock, together ? 0 : 0.06);
            }
        }
        foreach (var l in lines.Values) Bind(l);

        InvalidateMeasure();
        scroll.UpdateLayout();
        scroll.Offset = new(0, to);
        scroll.UpdateLayout();

        if (current < 0) light.Hide(false);
        else
        {
            var row = RowRect(current);
            if (!moves) light.Jump(row);
            // The surface was seen at a place of the screen; the list jumped under it.
            else { light.Shift(to - from); light.Slide(row, change == QueueChange.Song ? 0.34 : duration); }
        }
        // Headings stay where they are and the songs pass under them: out of the way first, then back.
        if (change == QueueChange.Song && moves) foreach (var h in heads) Change.FadeIn(h, 0, 180, 200);
        if (change == QueueChange.Replaced && !jumps && oldIds.Length > 0) Change.FadeIn(this, 0, 180);
        Step(0);
        frames.Wake();
    }

    private Rect RowRect(int i) => new(8, layout.RowTop(i), Math.Max(0, Bounds.Width - 16), QueueLayout.Row);

    private Line Take(int i)
    {
        if (!spare.TryPop(out var l))
        {
            var row = new QueueRow { Removed = r => P.Remove(r.Index) };
            l = new(row);
            row.RenderTransform = l.Offset;
            Wire(row);
            Children.Add(row);
        }
        l.Item = items[i];
        l.Top = layout.RowTop(i);
        (l.Leaves, l.Row.IsVisible, l.Row.IsHitTestVisible, l.Row.Opacity, l.Offset.Y, l.Row.ZIndex) = (false, true, true, 1, 0, 0);
        l.Y.Jump(0);
        l.Alpha.Jump(1);
        lines[ids[i]] = l;
        Bind(l);
        return l;
    }

    private void Bind(Line l)
    {
        var i = Array.IndexOf(ids, l.Item.Id);
        if (i >= 0) l.Row.Show(i, l.Item, current);
    }

    private void Recycle(long id, Line l)
    {
        lines.Remove(id);
        l.Row.IsVisible = false;
        l.Row.Lift(false);
        spare.Push(l);
    }

    private bool Step(double passed)
    {
        clock += passed;
        var moving = false;
        foreach (var (id, l) in lines.ToList())
        {
            l.Offset.Y = l.Y.Value(clock);
            l.Row.Opacity = Math.Clamp(l.Alpha.Value(clock), 0, 1);
            var rests = l.Y.IsSettled(clock) && l.Alpha.IsSettled(clock, 0.01);
            moving |= !rests;
            if (!rests) continue;
            l.Offset.Y = l.Y.Target;
            l.Row.Opacity = l.Alpha.Target;
            if (id == landing) { landing = null; l.Row.ZIndex = 0; }
            if (l.Leaves) Recycle(id, l);
        }
        if (!moving) reach = 0;
        return moving;
    }

    protected override Size MeasureOverride(Size available)
    {
        var width = double.IsInfinity(available.Width) ? 320 : available.Width;
        var (first, end) = layout.Rows(top - 200 - reach, top + Math.Max(layout.Viewport, 600) + 200 + reach);
        foreach (var (id, l) in lines.ToList())
        {
            var i = Array.IndexOf(ids, id);
            if (!l.Leaves && id != held && id != landing && (i < first || i >= end)) Recycle(id, l);
        }
        for (var i = first; i < end; i++) if (!lines.ContainsKey(ids[i])) Take(i);
        foreach (var l in lines.Values) l.Row.Measure(new(width, QueueLayout.Row));
        foreach (var h in heads) h.Measure(new(width - 32, QueueLayout.Heading));
        light.Measure(new(width, layout.Height));
        return new(width, layout.Height);
    }

    protected override Size ArrangeOverride(Size final)
    {
        light.Arrange(new(final));
        if (current >= 0 && light.IsShown) light.Carry(RowRect(current));
        bool[] has = [current >= 0 && layout.Played > 0, current >= 0, current >= 0 && layout.Upcoming > 0];
        double[] at = [0, layout.CurrentTop, layout.UpcomingTop];
        for (var i = 0; i < 3; i++)
        {
            heads[i].IsVisible = has[i];
            heads[i].Arrange(new(16, at[i] + 12, Math.Max(0, final.Width - 32), 15));
        }
        foreach (var l in lines.Values) l.Row.Arrange(new(0, l.Top, final.Width, QueueLayout.Row));
        return final;
    }

    /// <summary>Double click plays; pressing and moving takes a song along.</summary>
    private void Wire(QueueRow r)
    {
        Line? pressed = null;
        r.PointerPressed += (_, e) =>
        {
            if (!e.GetCurrentPoint(r).Properties.IsLeftButtonPressed) return;
            if (e.ClickCount == 2) { pressed = null; P.Jump(r.Index); return; }
            pressed = r.Index > current && r.Index < ids.Length ? lines.GetValueOrDefault(ids[r.Index]) : null;
            grabbed = e.GetPosition(this);
            if (pressed != null) e.Pointer.Capture(r);
        };
        r.PointerMoved += (_, e) =>
        {
            if (pressed == null) return;
            var p = e.GetPosition(this);
            if (held == null)
            {
                if (Math.Abs(p.Y - grabbed.Y) < 5) return;
                held = pressed.Item.Id;
                pressed.Row.ZIndex = 2;
                pressed.Row.Lift(true);
            }
            Drag(pressed, p.Y - grabbed.Y);
            var inView = e.GetPosition(scroll).Y;
            if (inView < 40) scroll.Offset -= new Vector(0, 14); else if (inView > scroll.Bounds.Height - 40) scroll.Offset += new Vector(0, 14);
        };
        // Letting go of the capture counts as losing it, so the move comes first.
        r.PointerReleased += (_, e) => { pressed = null; Release(true); e.Pointer.Capture(null); };
        r.PointerCaptureLost += (_, _) => { pressed = null; Release(false); };
    }

    /// <summary>The song follows the hand exactly; the others make room.</summary>
    private void Drag(Line carried, double by)
    {
        var from = carried.Row.Index;
        var target = Math.Clamp(from + (int)Math.Round(by / QueueLayout.Row), current + 1, ids.Length - 1);
        carried.Y.Jump(by);
        carried.Offset.Y = by;
        if (target == drop) return;
        drop = target;
        foreach (var l in lines.Values)
        {
            if (l == carried || l.Leaves) continue;
            var i = l.Row.Index;
            var shift = i > from && i <= target ? -QueueLayout.Row : i < from && i >= target ? QueueLayout.Row : 0;
            l.Y.HeadTo(shift, Motion.Reduced ? 0 : 0.12, clock);
        }
        frames.Wake();
    }

    private void Release(bool moves)
    {
        if (held is not { } id) return;
        held = null;
        var target = drop;
        drop = -1;
        if (!lines.TryGetValue(id, out var carried)) return;
        landing = id;
        carried.Row.ZIndex = 1;
        carried.Row.Lift(false);
        var from = carried.Row.Index;
        // The queue changes only now, and the engine is not asked to rearrange for every line passed.
        if (moves && target >= 0 && target != from) { P.MoveUpcoming(from, target); return; }
        foreach (var l in lines.Values) l.Y.HeadTo(0, Motion.Reduced ? 0 : 0.26, clock);
        frames.Wake();
    }
}

public sealed class QueuePanel : Panel
{
    private readonly QueueList list;
    private readonly ScrollViewer scroll = new() { HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
    private readonly Control empty;
    private readonly ClearUndo clear;
    private List<QueueItem>? undo;
    private DispatcherTimer? undoTimer;
    private long? song;
    private static Player P => App.Model.Player;

    public QueuePanel()
    {
        Background = Look.Background;
        list = new(scroll);
        scroll.Content = list;
        clear = new(Clear, Undo);
        empty = Ui.Text(L.T("目前沒有歌曲"), 13, brush: Look.Secondary).At(HorizontalAlignment.Center, VerticalAlignment.Top).Margin(0, 60).FadesIn();
        var head = new Panel { Height = 54, Children = { Ui.Columns("*,12,Auto", Ui.Text(L.T("待播清單"), 15, FontWeight.SemiBold), null, clear).Margin(16, 0, 8) } };
        Children.Add(Ui.Rows("Auto,*", head, Ui.Layers(scroll, empty)));
    }

    /// <summary>How long the next change takes, and whether all its lines go and come together.</summary>
    private (double Time, bool Together) pace = (0.18, false);

    public void Update()
    {
        // Songs cleared before another one started would be put back in the wrong place.
        if (P.Current?.Id != song) { song = P.Current?.Id; Forget(); }
        var upcoming = P.Current == null ? 0 : P.Queue.Count - P.Index - 1;
        if (empty.IsVisible != (P.Current == null)) empty.IsVisible = P.Current == null;
        list.Show(P.Current == null ? [] : P.Queue, P.Current == null ? -1 : P.Index, !App.Window.ShowsQueue, pace.Time, pace.Together);
        clear.Show(upcoming, undo?.Count ?? 0);
    }

    private void Forget() { undo = null; undoTimer?.Stop(); }

    private void Clear()
    {
        var cleared = P.Queue.Skip(P.Index + 1).ToList();
        Forget();
        undo = P.Status == PlaybackStatus.Idle ? null : cleared;
        undoTimer = new() { Interval = TimeSpan.FromSeconds(8) };
        undoTimer.Tick += (_, _) => { Forget(); Update(); };
        undoTimer.Start();
        // The lines go and come with the capsule of the heading.
        pace = (0.28, true);
        P.ClearUpcoming();
        pace = (0.18, false);
    }

    private void Undo()
    {
        var items = undo;
        Forget();
        pace = (0.22, true);
        if (items != null && P.Current != null) P.Enqueue(items);
        pace = (0.18, false);
        Update();
    }

    /// <summary>What has been played stays above, out of sight, when the panel opens.</summary>
    public void ShowCurrent() => Dispatcher.UIThread.Post(() => scroll.Offset = new(0, list.CurrentTop), DispatcherPriority.Loaded);
}
