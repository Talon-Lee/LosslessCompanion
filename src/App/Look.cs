using Avalonia.Media.TextFormatting;
using Avalonia.Styling;

namespace LosslessCompanion.UI;

public enum Slot { Background, SidebarTop, SidebarBottom, Ink, Accent, OnAccent, BackdropTop, BackdropBottom, Selection, Lifted, Thumb, Red, Orange }

/// <summary>All colours and measures. The brushes stay the same objects for the life of the app: changing the theme changes their colour, and everything that uses them follows.</summary>
public static class Look
{
    public static ColorTheme Current { get; private set; }
    public static bool IsDark { get; private set; }
    /// <summary>For what draws itself and keeps the result.</summary>
    public static event Action? Changed;

    public const double SelectionInset = 8, SelectionRadius = 7, SelectionHeight = 28, IconLeading = 10, IconWidth = 20, IconSpacing = 8,
        ArtworkRadius = 8, SmallArtworkRadius = 4, PagePadding = 32, PageSpacing = 22, CoverSide = 220, CompactCoverSide = 128, CardSide = 170, RowHeight = 50, SecondaryAlpha = 0.7;

    public static readonly FontFamily Font = new("Segoe UI Variable Text, Segoe UI, Microsoft JhengHei UI, Yu Gothic UI, Malgun Gothic, Inter, Noto Sans CJK TC");
    public static readonly FontFeatureCollection Digits = FontFeatureCollection.Parse("tnum");

    public static string Title(ColorTheme t) => t switch { ColorTheme.Standard => L.T("預設"), ColorTheme.Moon => L.T("月霧"), ColorTheme.Harbour => L.T("港灣黎明"), _ => L.T("雪國") };
    /// <summary>The five steps of the reference swatch, from the top down.</summary>
    public static uint[] Swatch(ColorTheme t) => t switch
    {
        ColorTheme.Standard => [0xF7F5F1, 0xE6E3DE, 0xBDBAB5, 0x6F6D6A, 0x2A2A2C],
        ColorTheme.Moon => [0x3A404E, 0xA19D98, 0xE2D8C7, 0x747883, 0x232836],
        ColorTheme.Harbour => [0x0F1A30, 0x263953, 0x62687C, 0xB28887, 0xD9AB9E],
        _ => [0xD6DADF, 0xC7CDD4, 0x9BA2AC, 0x59606B, 0x252A32],
    };

    private static uint[] Palette(ColorTheme t, bool dark) => (t, dark) switch
    {
        // Background, sidebar top and bottom, ink, accent, on accent, backdrop top and bottom, selection
        (ColorTheme.Standard, false) => [0xFAF9F7, 0xF0EFEC, 0xECEBE8, 0x1E1E20, 0x2A2A2C, 0xF7F5F1, 0xFAF9F7, 0xF0EEEA, 0xDBD9D5],
        (ColorTheme.Standard, true) => [0x1E1E1F, 0x29292A, 0x262627, 0xEFEDE9, 0xECE9E3, 0x1B1B1D, 0x232324, 0x1A1A1B, 0x424243],
        (ColorTheme.Moon, false) => [0xF2EEE7, 0xEAE4D9, 0xDFD6C6, 0x232836, 0x3A404E, 0xF2EEE7, 0xEDE7DD, 0xD9D1C3, 0xC9C2B6],
        (ColorTheme.Moon, true) => [0x232836, 0x343A49, 0x292E3C, 0xE2D8C7, 0xE2D8C7, 0x232836, 0x3A404E, 0x1C202B, 0x4F5464],
        (ColorTheme.Harbour, false) => [0xF8F0EC, 0xF2E5E0, 0xE6CCC2, 0x0F1A30, 0x263953, 0xF8F0EC, 0xF1E2DC, 0xE0BFB4, 0xD9B6AB],
        (ColorTheme.Harbour, true) => [0x0F1A30, 0x17253E, 0x38344F, 0xF1E3DC, 0xD9AB9E, 0x0F1A30, 0x0F1A30, 0x3B3550, 0x524A5E],
        (_, false) => [0xF1F3F5, 0xE7EAEE, 0xD6DADF, 0x252A32, 0x2F353F, 0xF1F3F5, 0xEBEEF1, 0xD2D7DD, 0xBFC5CD],
        (_, true) => [0x1F232A, 0x2C313A, 0x252A32, 0xD6DADF, 0xC7CDD4, 0x1F232A, 0x2C313A, 0x171A1F, 0x454C57],
    };

    private static readonly Dictionary<(Slot, double), SolidColorBrush> Brushes = [];
    private static readonly GradientStop Side0 = new(default, 0), Side1 = new(default, 1), Back0 = new(default, 0), Back1 = new(default, 1), Edge0 = new(default, 0), Edge1 = new(default, 1);
    private static LinearGradientBrush Down(GradientStop a, GradientStop b) => new() { StartPoint = new(0, 0, RelativeUnit.Relative), EndPoint = new(0, 1, RelativeUnit.Relative), GradientStops = { a, b } };
    public static readonly LinearGradientBrush Sidebar = Down(Side0, Side1), Backdrop = Down(Back0, Back1);
    /// <summary>The upper edge catches the light. Only for the panel in the player bar.</summary>
    public static readonly LinearGradientBrush Edge = Down(Edge0, Edge1);

    /// <summary>How bright the light on a selection is: spread over it, the line on its upper edge, and what falls behind while it moves.</summary>
    public static (double Spill, double Glint, double Trail) Light => !IsDark ? Current == ColorTheme.Standard ? (0.5, 0.9, 0.3) : (0.42, 0.85, 0.30)
        : (Current == ColorTheme.Moon ? 0.06 : 0.10, 0.24, 0.10);

    public static Color Color(Slot s)
    {
        if (s == Slot.Red) return Avalonia.Media.Color.FromRgb(219, 77, 66);
        if (s == Slot.Orange) return Rgb(IsDark ? 0xF0A03Cu : 0xC26A00u);
        var p = Palette(Current, IsDark);
        return s switch
        {
            Slot.Lifted => IsDark ? Mix(Rgb(p[0]), Rgb(p[3]), 0.09) : Mix(Rgb(p[0]), Colors.White, Current == ColorTheme.Standard ? 0.8 : 0.45),
            Slot.Thumb => Current != ColorTheme.Standard ? Rgb(p[8]) : IsDark ? Avalonia.Media.Color.FromArgb(51, 255, 255, 255) : Colors.White,
            _ => Rgb(p[(int)s]),
        };
    }

    public static Color Rgb(uint v) => Avalonia.Media.Color.FromRgb((byte)(v >> 16), (byte)(v >> 8), (byte)v);
    public static Color Mix(Color a, Color b, double t) => Avalonia.Media.Color.FromRgb((byte)(a.R + (b.R - a.R) * t), (byte)(a.G + (b.G - a.G) * t), (byte)(a.B + (b.B - a.B) * t));

    public static SolidColorBrush Of(Slot s, double alpha = 1)
    {
        if (Brushes.TryGetValue((s, alpha), out var b)) return b;
        return Brushes[(s, alpha)] = new(Color(s), alpha);
    }

    public static SolidColorBrush Ink => Of(Slot.Ink);
    public static SolidColorBrush Secondary => Of(Slot.Ink, SecondaryAlpha);
    /// <summary>Only for decoration that nobody has to read.</summary>
    public static SolidColorBrush Tertiary => Of(Slot.Ink, 0.45);
    public static SolidColorBrush Accent => Of(Slot.Accent);
    public static SolidColorBrush OnAccent => Of(Slot.OnAccent);
    public static SolidColorBrush Background => Of(Slot.Background);
    public static SolidColorBrush Selection => Of(Slot.Selection);
    public static SolidColorBrush Lifted => Of(Slot.Lifted);
    public static SolidColorBrush Orange => Of(Slot.Orange);
    public static SolidColorBrush InkAt(double alpha) => Of(Slot.Ink, alpha);

    public static void Apply(ColorTheme theme, bool dark)
    {
        (Current, IsDark) = (theme, dark);
        foreach (var ((slot, _), brush) in Brushes) brush.Color = Color(slot);
        Side0.Color = Color(Slot.SidebarTop); Side1.Color = Color(Slot.SidebarBottom);
        Back0.Color = Color(Slot.BackdropTop); Back1.Color = Color(Slot.BackdropBottom);
        Edge0.Color = dark ? Avalonia.Media.Color.FromArgb(41, 255, 255, 255) : WithAlpha(Color(Slot.Ink), 0.06);
        Edge1.Color = dark ? Avalonia.Media.Color.FromArgb(10, 255, 255, 255) : WithAlpha(Color(Slot.Ink), 0.16);
        if (Application.Current is { } app)
        {
            app.RequestedThemeVariant = dark ? ThemeVariant.Dark : ThemeVariant.Light;
            Resources(app);
        }
        Changed?.Invoke();
    }

    public static Color WithAlpha(Color c, double a) => new((byte)(a * 255), c.R, c.G, c.B);

    /// <summary>Menus, text fields and scroll bars come from the Fluent theme and take our colours.</summary>
    private static void Resources(Application app)
    {
        void Set(Slot s, double a, params string[] keys) { foreach (var k in keys) app.Resources[k] = Of(s, a); }
        Set(Slot.Lifted, 1, "MenuFlyoutPresenterBackground", "FlyoutPresenterBackground", "ToolTipBackground", "ComboBoxDropDownBackground");
        Set(Slot.Ink, 0.12, "MenuFlyoutPresenterBorderBrush", "FlyoutBorderThemeBrush", "ToolTipBorderBrush", "MenuFlyoutSeparatorBackground", "MenuFlyoutSeparatorThemeBrush");
        Set(Slot.Ink, 1, "MenuFlyoutItemForeground", "MenuFlyoutItemForegroundPointerOver", "MenuFlyoutItemForegroundPressed", "MenuFlyoutSubItemChevron", "MenuFlyoutSubItemChevronPointerOver", "MenuFlyoutSubItemChevronSubMenuOpened",
            "ToolTipForeground", "TextControlForeground", "TextControlForegroundFocused", "TextControlForegroundPointerOver");
        Set(Slot.Ink, 0.08, "MenuFlyoutItemBackgroundPointerOver");
        Set(Slot.Ink, 0.12, "MenuFlyoutItemBackgroundPressed");
        Set(Slot.Ink, 0.4, "MenuFlyoutItemForegroundDisabled");
        Set(Slot.Ink, 0.7, "TextControlPlaceholderForeground", "TextControlPlaceholderForegroundFocused", "TextControlPlaceholderForegroundPointerOver", "MenuFlyoutItemKeyboardAcceleratorTextForeground");
        Set(Slot.Accent, 0.35, "TextControlSelectionHighlightColor");
        Set(Slot.Ink, 0.28, "ScrollBarPanningThumbBackground");
        Set(Slot.Ink, 0.42, "ScrollBarThumbFillPointerOver", "ScrollBarButtonArrowForeground", "ScrollBarButtonArrowForegroundPointerOver");
        Set(Slot.Ink, 0.56, "ScrollBarThumbFillPressed", "ScrollBarButtonArrowForegroundPressed");
        Set(Slot.Ink, 0.04, "ScrollBarTrackFillPointerOver");
        Set(Slot.Ink, 0, "ScrollBarTrackFill", "ScrollBarTrackStroke", "ScrollBarTrackStrokePointerOver", "ScrollBarButtonBackground", "ScrollBarButtonBackgroundPointerOver", "ScrollBarButtonBackgroundPressed");
    }
}

/// <summary>Durations of the design guide.</summary>
public static class Motion
{
    public static bool Reduced { get; set; }
    public static readonly TimeSpan Hover = Ms(120), Release = Ms(140), Content = Ms(140), Page = Ms(180), Panel = Ms(300), Backdrop = Ms(800);
    public static TimeSpan Ms(int v) => TimeSpan.FromMilliseconds(v);
    /// <summary>For what changes place or size.</summary>
    public static TimeSpan Moving(TimeSpan t) => Reduced ? TimeSpan.Zero : t;
    public static readonly Avalonia.Animation.Easings.Easing Out = new Avalonia.Animation.Easings.CubicEaseOut();
    /// <summary>A spring without bounce, closely: fast at first, long and soft at the end.</summary>
    public static readonly Avalonia.Animation.Easings.Easing Settle = new Avalonia.Animation.Easings.SplineEasing(0.22, 1, 0.36, 1);
}
