using LosslessCompanion.Interface;

namespace LosslessCompanion.UI;

/// <summary>
/// The shape between a button and its tip for one value of progress, always reckoned downwards: 0 lies inside the button, 1 is the resting tip.
/// The two sides of the neck are arcs that touch both the button and the drop, so the joins are always smooth.
/// </summary>
public readonly struct GooeyShape(Box source, double sourceRadius, Box bubble, double bubbleRadius, double progress, double detach)
{
    public const double BreakPoint = 0.6, SettlePoint = 0.78;
    /// <summary>Nothing is painted this far inside the button, so the symbol stays clear.</summary>
    private const double Rim = 4, Seed = 5, Widest = 60, MaxWaist = 16, Lap = 2;

    public readonly record struct Part(Box Box, double Radius)
    {
        public double Corner => Math.Max(0, Math.Min(Radius, Math.Min(Box.Width, Box.Height) / 2));
    }

    private double Time => Math.Clamp(progress, 0, 1);
    private double Drop => BarMath.Bezier(0.3, 0.1, 0.25, 1, BarMath.Ramp(Time, 0, 0.7));
    private double Widen => BarMath.Bezier(0.3, 0, 0.15, 1, BarMath.Ramp(Time, 0.34, 1));
    public double Shadow => BarMath.EaseInOut(BarMath.Ramp(Time, 0.35, 0.85));
    public double TextOpacity => BarMath.EaseInOut(BarMath.Ramp(Time, 0.45, 0.85));

    /// <summary>1 is as thick as the drop, 0 is broken. It thins faster the thinner it is, like a real drop.</summary>
    private double Neck { get { var c = Math.Max(BarMath.Ramp(Time, 0, BreakPoint), Math.Clamp(detach, 0, 1)); return 1 - c * c; } }
    /// <summary>How much of the two points is left after the neck broke.</summary>
    private double Spike => Neck > 0 ? 1 : 1 - BarMath.EaseOut(Math.Max(BarMath.Ramp(Time, BreakPoint, SettlePoint), BarMath.Ramp(detach, 1, 2)));

    private Part Source => new(source, sourceRadius);

    public Part Blob
    {
        get
        {
            var seed = Math.Min(Seed, source.Height / 4);
            var halfHeight = BarMath.Mix(seed, bubble.Height / 2, Drop);
            var halfWidth = BarMath.Mix(halfHeight, bubble.Width / 2, Widen);
            var y = BarMath.Mix(source.Bottom - seed - 1, bubble.MidY, Drop);
            // It moves sideways only while widening, so a tip near the edge of the window still falls straight from its button.
            var x = BarMath.Mix(source.MidX, bubble.MidX, Widen);
            return new(new(x - halfWidth, y - halfHeight, halfWidth * 2, halfHeight * 2), BarMath.Mix(halfHeight, bubbleRadius, Widen));
        }
    }

    /// <summary>Where on the way back the drop is wholly inside the button.</summary>
    public double HiddenProgress()
    {
        double low = 0, high = BreakPoint;
        for (var i = 0; i < 16; i++)
        {
            var m = (low + high) / 2;
            if (new GooeyShape(source, sourceRadius, bubble, bubbleRadius, m, detach).Blob.Box.Bottom <= source.Bottom) low = m; else high = m;
        }
        return low;
    }

    private static Rect Rectangle(Box b) => new(b.X, b.Y, b.Width, b.Height);

    /// <summary>Drop and neck as one geometry, without what lies under the symbol of the button.</summary>
    public Geometry? Geometry()
    {
        if (Time <= 0) return null;
        var blob = Blob;
        Geometry shape = new RectangleGeometry(Rectangle(blob.Box), blob.Corner, blob.Corner);
        if (NeckGeometry(blob) is { } neck) shape = new CombinedGeometry(GeometryCombineMode.Union, shape, neck);
        var core = new Box(source.X + Rim, source.Y + Rim, Math.Max(0, source.Width - 2 * Rim), Math.Max(0, source.Height - 2 * Rim));
        var corner = Math.Max(0, sourceRadius - Rim);
        return new CombinedGeometry(GeometryCombineMode.Exclude, shape, new RectangleGeometry(Rectangle(core), corner, corner));
    }

    private readonly record struct Fillet(Point Centre, double Radius, Point Upper, Point Lower)
    {
        // Reaching a little into button and drop, or a pale seam shows at the join.
        private Point Inward(Point p) => Radius <= 0 ? p : p + (p - Centre) * (Lap / Radius);
        public Point UpperLap => Inward(Upper);
        public Point LowerLap => Inward(Lower);
    }

    private static void Arc(StreamGeometryContext o, Point centre, double radius, Point from, Point to)
    {
        Point a = from - centre, b = to - centre;
        o.ArcTo(to, new(radius, radius), 0, false, a.X * b.Y - a.Y * b.X > 0 ? SweepDirection.Clockwise : SweepDirection.CounterClockwise);
    }

    private StreamGeometry? NeckGeometry(Part blob)
    {
        if (Spike <= 0) return null;
        Side right = new(Source, blob, source.MidX, 1), left = new(Source, blob, source.MidX, -1);
        var g = new StreamGeometry();
        using var o = g.Open();
        o.SetFillRule(FillRule.NonZero);
        if (Neck > 0)
        {
            if (right.Fillet(Neck) is not { } r || left.Fillet(Neck) is not { } l) return null;
            o.BeginFigure(r.UpperLap, true);
            o.LineTo(r.Upper);
            Arc(o, r.Centre, r.Radius, r.Upper, r.Lower);
            o.LineTo(r.LowerLap);
            o.LineTo(l.LowerLap);
            o.LineTo(l.Lower);
            Arc(o, l.Centre, l.Radius, l.Lower, l.Upper);
            o.LineTo(l.UpperLap);
            o.EndFigure(true);
            return g;
        }
        var any = false;
        foreach (var upper in new[] { true, false })
        {
            if (right.Spike(upper, Spike) is not { } r || left.Spike(upper, Spike) is not { } l) continue;
            any = true;
            var (from, to) = upper ? (r.Upper, l.Upper) : (r.Lower, l.Lower);
            o.BeginFigure(upper ? r.UpperLap : r.LowerLap, true);
            o.LineTo(from);
            Arc(o, r.Centre, r.Radius, from, r.Centre - new Point(r.Radius, 0));
            Arc(o, l.Centre, l.Radius, l.Centre + new Point(l.Radius, 0), to);
            o.LineTo(upper ? l.UpperLap : l.LowerLap);
            o.EndFigure(true);
        }
        return any ? g : null;
    }

    /// <summary>One side of the neck. Across is always measured from the axis towards this side.</summary>
    private readonly struct Side(Part source, Part blob, double axis, double direction)
    {
        private static double Bisect(double low, double high, Func<double, bool> isPast)
        {
            for (var i = 0; i < 32; i++) { var m = (low + high) / 2; if (isPast(m)) high = m; else low = m; }
            return high;
        }

        private double Flat(Part p) => (p.Box.MidX - axis) * direction + p.Box.Width / 2 - p.Corner;

        /// <summary>A length along the line parallel to the button's lower edge: the straight part, then round the corner.</summary>
        private Point Along(double length, double radius)
        {
            double flat = Flat(source), bottom = source.Box.Bottom - source.Corner, total = source.Corner + radius;
            if (length <= flat || total <= 0) return new(length, bottom + total);
            var a = (length - flat) / total;
            return new(flat + Math.Sin(a) * total, bottom + Math.Cos(a) * total);
        }

        private Point At(double x, double radius)
        {
            double flat = Flat(source), total = source.Corner + radius;
            return x <= flat || total <= 0 ? Along(x, radius) : Along(flat + Math.Asin(Math.Min(1, (x - flat) / total)) * total, radius);
        }

        private Point Anchor(Point p)
        {
            var centre = (blob.Box.MidX - axis) * direction;
            double iw = blob.Box.Width / 2 - blob.Corner, ih = blob.Box.Height / 2 - blob.Corner;
            return new(Math.Min(Math.Max(p.X, centre - iw), centre + iw), Math.Min(Math.Max(p.Y, blob.Box.MidY - ih), blob.Box.MidY + ih));
        }

        private static double Length(Point p) => Math.Sqrt(p.X * p.X + p.Y * p.Y);
        private double Distance(Point p) => Length(p - Anchor(p)) - blob.Corner;

        /// <summary>The arc that leaves a waist of this width, or 0 when the two already overlap there.</summary>
        private double Radius(double waist)
        {
            var me = this;
            if (Distance(At(waist, 0)) <= 0) return 0;
            bool Touches(double r) => me.Distance(me.At(waist + r, r)) <= r;
            // The smallest one. A much larger arc can miss again, so look upwards step by step first.
            double low = 0, high = 0.5;
            while (!Touches(high))
            {
                if (high >= 400) return high;
                (low, high) = (high, high * 1.2);
            }
            return Bisect(low, high, Touches);
        }

        public Fillet? Fillet(double neck)
        {
            if (Flat(blob) + blob.Corner <= 0) return null;
            var me = this;
            var radius = Radius(0) + Widest * neck * neck * neck;
            if (radius <= 0.05 || Distance(Along(0, radius)) >= radius) return null;
            var length = Bisect(0, Flat(source) + (source.Corner + radius) * Math.PI / 2, s => me.Distance(me.Along(s, radius)) >= radius);
            var centre = Along(length, radius);
            var limit = MaxWaist * neck;
            if (centre.X - radius <= limit) return Touching(centre, radius);
            var limited = Radius(limit);
            return limited > 0.05 ? Touching(At(limit + limited, limited), limited) : Touching(centre, radius);
        }

        public Fillet? Spike(bool upper, double scale)
        {
            var radius = Radius(0) * scale;
            var part = upper ? source : blob;
            if (radius <= 0.05 || Flat(part) + part.Corner <= radius) return null;
            if (upper) return Touching(At(radius, radius), radius);
            double over = Math.Max(0, radius - Flat(blob)), total = blob.Corner + radius;
            return Touching(new(radius, blob.Box.Y + blob.Corner - Math.Sqrt(Math.Max(0, total * total - over * over))), radius);
        }

        private Fillet Touching(Point p, double radius)
        {
            var me = this;
            var upper = new Point(Math.Min(p.X, Flat(source)), source.Box.Bottom - source.Corner);
            Point Foot(Point anchor, double corner)
            {
                var d = Math.Max(0.001, Length(p - anchor));
                return me.OnScreen(anchor + (p - anchor) * (corner / d));
            }
            return new(OnScreen(p), radius, Foot(upper, source.Corner), Foot(Anchor(p), blob.Corner));
        }

        private Point OnScreen(Point p) => new(axis + p.X * direction, p.Y);
    }
}
