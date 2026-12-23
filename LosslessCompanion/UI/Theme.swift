//
//  Theme.swift
//  LosslessCompanion
//
//  版面節奏以 Apple Music 為藍本：大標題、圓角封面、低對比的列表。
//  預設只用帶一點暖調的中性色，畫面上的色彩留給專輯封面；另有三套低飽和的主題色。
//

import AppKit
import Observation
import SwiftUI

/// 介面主題。預設是原本的中性色；其他三套取自參考色票，各有淺色與深色版本，深淺照「配色」設定
enum ColorTheme: String, CaseIterable, Identifiable {
    case standard
    case moonHaze
    case harborDawn
    case snowCountry

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return String(localized: "預設")
        case .moonHaze: return String(localized: "月霧")
        case .harborDawn: return String(localized: "港灣黎明")
        case .snowCountry: return String(localized: "雪國")
        }
    }

    /// 參考色票由上到下的五個色標，設定頁的色塊照這個畫
    var swatch: [UInt32] {
        switch self {
        case .standard: return [0xF7F5F1, 0xE6E3DE, 0xBDBAB5, 0x6F6D6A, 0x2A2A2C]
        case .moonHaze: return [0x3A404E, 0xA19D98, 0xE2D8C7, 0x747883, 0x232836]
        case .harborDawn: return [0x0F1A30, 0x263953, 0x62687C, 0xB28887, 0xD9AB9E]
        case .snowCountry: return [0xD6DADF, 0xC7CDD4, 0x9BA2AC, 0x59606B, 0x252A32]
        }
    }

    /// 預設主題沿用系統顏色，回傳 nil
    func palette(isDark: Bool) -> ThemePalette? {
        switch (self, isDark) {
        case (.standard, _): return nil
        // 月霧：石板藍灰配月光米白
        case (.moonHaze, false):
            return ThemePalette(background: 0xF2EEE7, sidebarTop: 0xEAE4D9, sidebarBottom: 0xDFD6C6, ink: 0x232836,
                                accent: 0x3A404E, onAccent: 0xF2EEE7, backdropTop: 0xEDE7DD, backdropBottom: 0xD9D1C3,
                                selection: 0xC9C2B6, light: LightLevel(spill: 0.42, glint: 0.85, trail: 0.30))
        case (.moonHaze, true):
            return ThemePalette(background: 0x232836, sidebarTop: 0x343A49, sidebarBottom: 0x292E3C, ink: 0xE2D8C7,
                                accent: 0xE2D8C7, onAccent: 0x232836, backdropTop: 0x3A404E, backdropBottom: 0x1C202B,
                                selection: 0x4F5464, light: LightLevel(spill: 0.06, glint: 0.24, trail: 0.10))
        // 港灣黎明：深海軍藍，往下透出黎明的玫瑰色
        case (.harborDawn, false):
            return ThemePalette(background: 0xF8F0EC, sidebarTop: 0xF2E5E0, sidebarBottom: 0xE6CCC2, ink: 0x0F1A30,
                                accent: 0x263953, onAccent: 0xF8F0EC, backdropTop: 0xF1E2DC, backdropBottom: 0xE0BFB4,
                                selection: 0xD9B6AB, light: LightLevel(spill: 0.42, glint: 0.85, trail: 0.30))
        case (.harborDawn, true):
            return ThemePalette(background: 0x0F1A30, sidebarTop: 0x17253E, sidebarBottom: 0x38344F, ink: 0xF1E3DC,
                                accent: 0xD9AB9E, onAccent: 0x0F1A30, backdropTop: 0x0F1A30, backdropBottom: 0x3B3550,
                                selection: 0x524A5E, light: LightLevel(spill: 0.10, glint: 0.24, trail: 0.10))
        // 雪國：帶一點藍的冷灰
        case (.snowCountry, false):
            return ThemePalette(background: 0xF1F3F5, sidebarTop: 0xE7EAEE, sidebarBottom: 0xD6DADF, ink: 0x252A32,
                                accent: 0x2F353F, onAccent: 0xF1F3F5, backdropTop: 0xEBEEF1, backdropBottom: 0xD2D7DD,
                                selection: 0xBFC5CD, light: LightLevel(spill: 0.42, glint: 0.85, trail: 0.30))
        case (.snowCountry, true):
            return ThemePalette(background: 0x1F232A, sidebarTop: 0x2C313A, sidebarBottom: 0x252A32, ink: 0xD6DADF,
                                accent: 0xC7CDD4, onAccent: 0x1F232A, backdropTop: 0x2C313A, backdropBottom: 0x171A1F,
                                selection: 0x454C57, light: LightLevel(spill: 0.10, glint: 0.24, trail: 0.10))
        }
    }
}

struct ThemePalette {
    /// 內容區、播放列、待播清單與對話框的底色
    let background: UInt32
    /// 側欄由上到下的漸層
    let sidebarTop: UInt32
    let sidebarBottom: UInt32
    /// 文字與淡色填色的基底，取代系統的黑與白，灰階才會帶著主題的色調
    let ink: UInt32
    let accent: UInt32
    let onAccent: UInt32
    /// 播放頁封面色塊底下的漸層
    let backdropTop: UInt32
    let backdropBottom: UInt32
    /// 側欄與設定目錄的選取底色，介於側欄漸層和強調色之間。上面的文字與圖示用 ink，對比至少 4.5:1
    let selection: UInt32
    /// 選取底色上緣的光。加上光之後，文字的對比仍要在 4.5:1 以上
    let light: LightLevel
}

/// 目前的主題放在可觀察的物件裡：畫面在 body 裡讀了 Theme 的顏色，換主題時就只重算那些 body，
/// 列表、捲動位置與打開的頁面都留在原地。以前用 id 把整個視窗重建，要等六百多毫秒
@Observable
private final class ThemeState {
    static let shared = ThemeState()
    var theme = ColorTheme.standard
}

enum Theme {
    /// 目前的主題。AppSettings 讀取與修改時更新
    static var current: ColorTheme {
        get { ThemeState.shared.theme }
        set {
            guard newValue != ThemeState.shared.theme else { return }
            ThemeState.shared.theme = newValue
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }
    /// 不是 SwiftUI 畫的東西（選取底色的圖層）聽這個，同一格就換色
    static let didChange = Notification.Name("Theme.didChange")
    static var isThemed: Bool { current != .standard }

    private static let colorSets = Dictionary(uniqueKeysWithValues: ColorTheme.allCases.map { ($0, ThemeColors($0)) })
    private static var colors: ThemeColors { colorSets[current] ?? colorSets[.standard]! }

    /// 主要按鈕與進度的填色。預設主題淺色模式近黑、深色模式近白
    static var accent: Color { colors.accent }
    /// 放在 accent 上的文字與圖示
    static var onAccent: Color { colors.onAccent }
    /// 只在套用主題時使用；預設主題保留系統原本的視窗底色
    static var background: Color { colors.background }
    /// 取代 Theme.ink：淡色填色、框線與需要明確顏色的文字
    static var ink: Color { isThemed ? colors.ink : .primary }
    /// 取代 Theme.secondaryInk
    static var secondaryInk: Color { isThemed ? colors.secondaryInk : .secondary }
    /// 選取底色上的次要文字。底色比頁面深（或淺），平常的次要文字在上面不到 4.5:1，要濃一點
    static var selectedSecondaryInk: Color { isThemed ? colors.ink.opacity(selectedSecondaryInkAlpha) : Color(nsColor: .labelColor).opacity(secondaryInkAlpha) }
    static let selectedSecondaryInkAlpha: CGFloat = 0.9
    /// 不帶鮮明效果的文字色。側欄樣式的列表放在內容區時底下沒有材質，預設主題的 .primary 會畫得很淡
    static var solidInk: Color { isThemed ? colors.ink : Color(nsColor: .labelColor) }
    static var solidSecondaryInk: Color { isThemed ? colors.secondaryInk : Color(nsColor: .secondaryLabelColor) }
    /// 只給不必讀的裝飾：箭頭、佔位圖示。要讀的文字用 secondaryInk
    static var tertiaryInk: Color { isThemed ? colors.tertiaryInk : Color(nsColor: .tertiaryLabelColor) }
    // 以下幾種在預設主題裡是系統自己的顏色，見 `InkLayers`。分組標題與側欄按鈕沒有對應的系統顏色，深淺是量出來的
    static var sidebarHeading: Color { isThemed ? colors.ink : Color(nsColor: sidebarHeadingColor) }
    private static let sidebarHeadingColor = NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.28) : NSColor(white: 0, alpha: 0.305)
    }
    static var windowButton: Color { isThemed ? colors.ink : Color(nsColor: windowButtonColor) }
    private static let windowButtonColor = NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .labelColor : NSColor(white: 0, alpha: 0.7)
    }
    static var formValue: Color { isThemed ? colors.ink : .secondary }
    fileprivate static var emptyText: Color { isThemed ? colors.ink : Color(nsColor: .secondaryLabelColor) }
    fileprivate static var emptySymbol: AnyShapeStyle { isThemed ? pageLines : AnyShapeStyle(Color(nsColor: .tertiaryLabelColor)) }
    static var link: Color { isThemed ? colors.ink : Color(nsColor: .linkColor) }
    fileprivate static var pageLines: AnyShapeStyle { isThemed ? AnyShapeStyle(colors.ink.opacity(0.18)) : AnyShapeStyle(.separator) }
    fileprivate static var formLines: AnyShapeStyle { isThemed ? AnyShapeStyle(colors.ink.opacity(0.18)) : AnyShapeStyle(Color(nsColor: .quinaryLabel)) }
    static var sidebarGradient: LinearGradient {
        LinearGradient(colors: [colors.sidebarTop, colors.sidebarBottom], startPoint: .top, endPoint: .bottom)
    }
    static var backdropGradient: LinearGradient {
        LinearGradient(colors: [colors.backdropTop, colors.backdropBottom], startPoint: .top, endPoint: .bottom)
    }
    /// 側欄、設定目錄選取的列與「設定」鍵的底色。上面的文字與圖示一律用 ink
    static var selection: Color { Color(nsColor: colors.selection) }
    /// 從播放列拉起來的一塊：按鍵的提示與訊號路徑面板。和滑過時的底色同一個深淺，但是不透明，浮在頁面上也讀得清楚
    static var lifted: Color { colors.lifted }
    static let liftedLevel: CGFloat = 0.08
    /// 選取底色畫在 AppKit 的圖層裡，要 NSColor
    static var selectionNSColor: NSColor { colors.selection }
    /// 清單的列滑過與按下多深（文字色的比例）。一定要比選取底淺：預設主題淺色的選取底只有 8%，其他主題的選取底深得多
    static func rowLevel(isDark: Bool) -> (hover: Double, press: Double) {
        isThemed || isDark ? (ControlLevel.hover, ControlLevel.press) : (0.045, 0.065)
    }
    /// 內容區的列滑過的底色
    static var rowHover: Color { isThemed ? ink.opacity(0.08) : Color(nsColor: rowHoverColor) }
    private static let rowHoverColor = NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.08) : NSColor(white: 0, alpha: 0.055)
    }
    /// 分段選擇的選取框。主題用同一個選取色；預設主題沿用系統的樣子：淺色是白、深色是淡白
    static var segmentThumbNSColor: NSColor { isThemed ? colors.selection : colors.segmentThumbColor }
    static var inkNSColor: NSColor { colors.inkColor }
    static func light(isDark: Bool) -> LightLevel {
        current.palette(isDark: isDark)?.light ?? (isDark ? LightLevel(spill: 0.10, glint: 0.24, trail: 0.10) : LightLevel(spill: 0.5, glint: 0.9, trail: 0.3))
    }

    /// 次要文字是 ink 的幾成。0.7 時六套主題在內容區、面板與側欄上都有 4.5:1
    static let secondaryInkAlpha: CGFloat = 0.7

    /// 側欄的搜尋欄、選取底色與「設定」鍵離列表左右邊緣的距離，三者要一樣寬
    static let selectionInset: CGFloat = 8
    static let selectionRadius: CGFloat = 7
    static let selectionHeight: CGFloat = 28
    /// 搜尋欄與「設定」鍵自己排圖示和文字，要和列表的列對齊：圖示欄寬 20 點、離底色左緣 10 點，文字再隔 8 點
    static let sidebarIconLeading: CGFloat = 10
    static let sidebarIconWidth: CGFloat = 20
    static let sidebarIconSpacing: CGFloat = 8

    static let artworkRadius: CGFloat = 8
    static let smallArtworkRadius: CGFloat = 4
    static let pagePadding: CGFloat = 32
    static let pageSpacing: CGFloat = 22
    static let coverSide: CGFloat = 220
    /// 頁面窄時頁首的封面
    static let compactCoverSide: CGFloat = 128
    static let rowHeight: CGFloat = 50

    static func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    /// 和半透明疊色的結果一樣。NSColor.blended 在別的色彩空間裡混，深色會偏亮
    static func mix(_ base: NSColor, _ ink: NSColor, _ amount: CGFloat) -> NSColor {
        guard let base = base.usingColorSpace(.sRGB), let ink = ink.usingColorSpace(.sRGB) else { return base }
        func channel(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * amount }
        return NSColor(srgbRed: channel(base.redComponent, ink.redComponent), green: channel(base.greenComponent, ink.greenComponent),
                       blue: channel(base.blueComponent, ink.blueComponent), alpha: 1)
    }

    static func luminance(_ color: NSColor) -> CGFloat {
        guard let color = color.usingColorSpace(.sRGB) else { return 0 }
        func linear(_ value: CGFloat) -> CGFloat { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
    }

    /// WCAG 的對比
    static func contrast(_ a: NSColor, _ b: NSColor) -> CGFloat {
        let first = luminance(a), second = luminance(b)
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    static func swiftUIColor(_ hex: UInt32) -> Color { Color(nsColor: color(hex)) }
}

/// 從按鍵拉起來的一塊（提示、訊號路徑面板）用什麼底色，上面的次要文字多深
struct LiftedStyle: Equatable {
    let fill: Color
    let secondary: Color
    /// 底色加深之後（depth 大於 0）用的次要文字，濃一點才夠清楚
    let deepSecondary: Color

    /// 平常就有底色的按鍵裡最深的一顆
    static let deepestResting = 0.1

    /// 平常就有底色的按鍵（播放頁的播放鍵、開著待播清單的按鍵），滑過時比 liftedLevel 深。
    /// 拉起來的一塊再疊上這麼多墨色，才和它滑過時一樣深，否則提示一出來按鍵反而變淡
    static func depth(resting: Double) -> Double {
        max(0, 1 - (1 - resting - ControlLevel.hover) / (1 - Theme.liftedLevel))
    }

    /// 預設主題淺色時，系統的次要文字色在這塊底色上只有 3.8:1，所以從主要文字色淡下來
    static var standard: LiftedStyle {
        LiftedStyle(fill: Theme.lifted,
                    secondary: Theme.isThemed ? Theme.secondaryInk : Color(nsColor: .labelColor).opacity(Theme.secondaryInkAlpha),
                    deepSecondary: Theme.ink.opacity(0.85))
    }

    /// 播放頁鋪著封面的顏色，拉起來的一塊也要帶著它，否則按鍵會在提示出現時突然變成另一個顏色。
    /// opacity 是封面色塊在頁面上的濃度
    static func over(_ artwork: NSColor, opacity: CGFloat, isDark: Bool) -> LiftedStyle {
        let (base, ink) = surroundings(isDark: isDark)
        let page = Theme.mix(base, artwork, opacity)

        /// 封面的顏色留多少時，兩種深度上的字都夠清楚；不夠就是 nil
        func style(tint: CGFloat, faintest: CGFloat) -> (style: LiftedStyle, fills: [NSColor])? {
            let fill = Theme.mix(Theme.mix(base, artwork, tint), ink, Theme.liftedLevel)
            let deepFill = Theme.mix(fill, ink, depth(resting: deepestResting))
            func alpha(on fill: NSColor, upTo last: CGFloat) -> CGFloat? {
                [Theme.secondaryInkAlpha, 0.8, 0.9, 1].first { $0 <= last && Theme.contrast(Theme.mix(fill, ink, $0), fill) >= 4.5 }
            }
            guard let normal = alpha(on: fill, upTo: faintest), let deep = alpha(on: deepFill, upTo: 1) else { return nil }
            return (LiftedStyle(fill: Color(nsColor: fill), secondary: Color(nsColor: ink.withAlphaComponent(normal)),
                                deepSecondary: Color(nsColor: ink.withAlphaComponent(deep))), [fill, deepFill])
        }

        // 和滑過時一樣往文字的顏色靠。寧可讓次要文字和主要文字一樣濃，也不犧牲封面的顏色
        for tint in [opacity, opacity - 0.03, opacity - 0.06] {
            if let result = style(tint: max(0, tint), faintest: 1), isVisible(result.fills, on: page) { return result.style }
        }
        // 封面太亮（深色模式）或太暗（淺色模式），再靠過去字就看不清楚：改成往另一邊沉下去，但不能和頁面一樣深
        var tint = opacity - 0.09
        while tint > 0 {
            if let result = style(tint: tint, faintest: 0.9), isVisible(result.fills, on: page) { return result.style }
            tint -= 0.03
        }
        return style(tint: 0, faintest: 1)?.style ?? .standard
    }

    /// 頁面在傳輸鍵那個高度的底色，還沒疊上封面
    static func surroundings(isDark: Bool) -> (base: NSColor, ink: NSColor) {
        if let palette = Theme.current.palette(isDark: isDark) {
            return (Theme.mix(Theme.color(palette.backdropTop), Theme.color(palette.backdropBottom), 0.75), Theme.color(palette.ink))
        }
        var base = NSColor.windowBackgroundColor
        NSAppearance(named: isDark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            base = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) ?? base
        }
        return (base, isDark ? .white : .black)
    }

    /// 和頁面差多少才看得出是一塊
    static let visibleContrast: CGFloat = 1.06

    /// 兩種深度要在頁面的同一邊，否則介於中間的深度會剛好和頁面一樣
    private static func isVisible(_ fills: [NSColor], on page: NSColor) -> Bool {
        let lighter = fills.filter { Theme.luminance($0) > Theme.luminance(page) }
        return (lighter.isEmpty || lighter.count == fills.count) && fills.allSatisfy { Theme.contrast($0, page) >= visibleContrast }
    }
}

/// 一套主題的顏色，每個都隨深淺色外觀變化。預先建好，換主題時只換用哪一套，顏色物件不會每次重畫都重建
private struct ThemeColors {
    let accent, onAccent, background, ink, secondaryInk, tertiaryInk, lifted: Color
    let sidebarTop, sidebarBottom, backdropTop, backdropBottom: Color
    let selection, segmentThumbColor, inkColor: NSColor

    init(_ theme: ColorTheme) {
        // 系統開了「增加對比」時，半透明的文字色加深
        func dynamic(_ value: KeyPath<ThemePalette, UInt32>, alpha: CGFloat = 1, standard: @escaping (Bool) -> NSColor) -> NSColor {
            NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                guard let palette = theme.palette(isDark: isDark) else { return standard(isDark) }
                let boost: CGFloat = alpha < 1 && NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.15 : 0
                return Theme.color(palette[keyPath: value]).withAlphaComponent(min(1, alpha + boost))
            }
        }
        func token(_ value: KeyPath<ThemePalette, UInt32>, alpha: CGFloat = 1, standard: @escaping (Bool) -> NSColor) -> Color {
            Color(nsColor: dynamic(value, alpha: alpha, standard: standard))
        }
        accent = token(\.accent) { Theme.color($0 ? 0xECE9E3 : 0x2A2A2C) }
        onAccent = token(\.onAccent) { Theme.color($0 ? 0x1B1B1D : 0xF7F5F1) }
        background = token(\.background) { _ in .windowBackgroundColor }
        inkColor = dynamic(\.ink) { _ in .labelColor }
        ink = Color(nsColor: inkColor)
        secondaryInk = token(\.ink, alpha: Theme.secondaryInkAlpha) { _ in .secondaryLabelColor }
        tertiaryInk = token(\.ink, alpha: 0.45) { _ in .tertiaryLabelColor }
        segmentThumbColor = dynamic(\.selection) { NSColor(white: 1, alpha: $0 ? 0.2 : 1) }
        sidebarTop = token(\.sidebarTop) { _ in .clear }
        sidebarBottom = token(\.sidebarBottom) { _ in .clear }
        backdropTop = token(\.backdropTop) { _ in .windowBackgroundColor }
        backdropBottom = token(\.backdropBottom) { _ in .windowBackgroundColor }
        lifted = Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            var blended = NSColor.windowBackgroundColor
            appearance.performAsCurrentDrawingAppearance {
                let palette = theme.palette(isDark: isDark)
                let base = palette.map { Theme.color($0.background) } ?? .windowBackgroundColor
                let ink = palette.map { Theme.color($0.ink) } ?? (isDark ? .white : .black)
                blended = Theme.mix(base, ink, Theme.liftedLevel)
            }
            return blended
        })
        // 預設主題的側欄是系統材質，用半透明的文字色，淺色時是淡灰、深色時是淡白
        selection = dynamic(\.selection) { NSColor(white: $0 ? 1 : 0, alpha: $0 ? 0.12 : 0.08) }
    }
}

extension View {
    /// 套用主題時鋪上主題底色；預設主題什麼都不做，保留系統原本的底色與材質
    func themedBackground() -> some View {
        background {
            if Theme.isThemed { Theme.background.ignoresSafeArea() }
        }
    }

    /// 根視圖用：強調色與文字顏色
    func appTheme() -> some View {
        modifier(InkLayers(primary: Theme.isThemed ? AnyShapeStyle(Theme.ink) : AnyShapeStyle(.primary), lines: Theme.pageLines)).tint(Theme.accent)
    }

    /// 給 `NavigationSplitView`：標題列的側欄按鈕是系統放的，跟著這一層的顏色走
    func windowButtonInk() -> some View { modifier(InkLayers(primary: AnyShapeStyle(Theme.windowButton), lines: Theme.pageLines)) }

    /// 側欄與右邊那一欄：換回文字的顏色
    func columnInk() -> some View { modifier(InkLayers(primary: AnyShapeStyle(Theme.ink), lines: Theme.pageLines)) }

    /// 系統的設定表單：分隔線比頁面上的淡
    func formInk() -> some View { modifier(InkLayers(primary: AnyShapeStyle(Theme.ink), lines: Theme.formLines)) }

    /// `ContentUnavailableView`：預設主題的字與圖示比頁面上的淡
    func emptyInk() -> some View { modifier(InkLayers(primary: AnyShapeStyle(Theme.emptyText), lines: Theme.emptySymbol)) }
}

/// 文字的三層顏色。預設主題也照樣給，值就是系統自己的那些：只有預設不給的話，在它和其他主題之間切換時整個畫面會重建。
/// 給了之後，本來會自己挑顏色的系統元件都改跟著這三層走，所以預設主題要把它們原本的顏色另外寫明：
/// 分隔線（`pageLines`、`formLines`）、側欄的分組標題（`sidebarHeading`）、設定裡的數值（`formValue`）、
/// 連結（`link`）、側欄按鈕（`windowButton`）、空狀態（`emptyInk()`）
private struct InkLayers: ViewModifier {
    let primary: AnyShapeStyle
    /// 第三層是分隔線的深淺，不是 tertiaryInk
    let lines: AnyShapeStyle

    func body(content: Content) -> some View {
        // 第二層要給，系統元件用的 .secondary 才不會自己淡到 50%
        content.foregroundStyle(primary, Theme.isThemed ? AnyShapeStyle(Theme.secondaryInk) : AnyShapeStyle(.secondary), lines)
    }
}

/// 設定頁的主題色塊：照參考色票由上到下畫五個色標
struct ThemeSwatch: View {
    let theme: ColorTheme
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false
    @State private var isPressed = false

    /// 整個介面重建要一點時間，按下去框就先亮，等的時候才知道按到了
    private var ring: Double { isSelected ? 1 : isPressed ? 0.7 : isHovering ? 0.3 : 0 }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom))
                    .frame(width: 64, height: 40)
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Theme.ink.opacity(0.14), lineWidth: 0.5)
                    }
                    .padding(3)
                    .overlay {
                        RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                            .strokeBorder(Theme.accent, lineWidth: 2)
                            .opacity(ring)
                            .animation(isHovering || isPressed ? nil : Motion.hover, value: ring)
                    }
                Text(theme.title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Theme.ink : Theme.secondaryInk)
            }
        }
        .buttonStyle(CoverButtonStyle(isPressed: $isPressed))
        .onHover { isHovering = $0 }
        .accessibilityLabel(theme.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var stops: [Gradient.Stop] {
        let colors = theme.swatch
        return colors.enumerated().map { index, hex in
            Gradient.Stop(color: Theme.swiftUIColor(hex), location: CGFloat(index) / CGFloat(max(1, colors.count - 1)))
        }
    }
}

extension AppearanceMode {
    /// 設在 NSApp 上：側欄材質與對話框都會跟著變，nil 代表跟隨系統
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

enum Format {
    static func time(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// 還剩多久。長度不明時不假裝已經播完
    static func remaining(after elapsed: TimeInterval, of duration: TimeInterval) -> String {
        duration > 0 ? "-" + time(max(0, duration - elapsed)) : "--:--"
    }

    static func longDuration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds) / 60
        if minutes >= 60 {
            return String(localized: "\(minutes / 60) 小時 \(minutes % 60) 分鐘")
        }
        return String(localized: "\(minutes) 分鐘")
    }

    static func sampleRate(_ rate: Double) -> String {
        let khz = rate / 1000
        return khz.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f kHz", khz) : String(format: "%.1f kHz", khz)
    }

    static func quality(rate: Double, bits: Int) -> String {
        "\(sampleRate(rate)) / \(bits)-bit"
    }

    /// 同一張專輯混用幾種取樣率時寫成 48/96 kHz
    static func sampleRates(_ rates: [Double]) -> String {
        let numbers = rates.sorted().map { rate -> String in
            let khz = rate / 1000
            return khz.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", khz) : String(format: "%.1f", khz)
        }
        return numbers.joined(separator: "/") + " kHz"
    }

    static func isHiRes(rate: Double, bits: Int) -> Bool {
        rate > 48_000 || bits > 24
    }

    static func codec(of url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "flac": return "FLAC"
        case "aif", "aiff", "aifc": return "AIFF"
        case "m4a": return "ALAC"
        case "wav", "wave", "caf": return "PCM"
        default: return url.pathExtension.uppercased()
        }
    }

    static func deviceVolume(_ volume: Float?) -> String {
        volume.map { "\(Int(($0 * 100).rounded()))%" } ?? String(localized: "裝置沒有音量控制")
    }
}

/// 歌曲的來源與規格標籤
struct QualityBadge: View {
    let rate: Double
    let bits: Int

    private var isHiRes: Bool { Format.isHiRes(rate: rate, bits: bits) }

    var body: some View {
        OutlineTag(text: isHiRes ? String(localized: "Hi-Res") : String(localized: "無損"), isStrong: isHiRes)
            .help(Format.quality(rate: rate, bits: bits))
    }
}

/// 列表裡的小標籤：只有細框，不填色
struct OutlineTag: View {
    let text: String
    var isStrong = true

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(isStrong ? Theme.ink : Theme.secondaryInk)
            .fixedSize()
            .padding(.horizontal, 5)
            .frame(height: 16)
            .overlay {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Theme.ink.opacity(isStrong ? 0.42 : 0.2), lineWidth: 0.7)
            }
    }
}

/// 上緣受光的細邊。只給工藝焦點用：播放列的中央面板
struct MachinedEdge: ViewModifier {
    let radius: CGFloat

    @Environment(\.pixelLength) private var pixel
    @Environment(\.colorScheme) private var scheme

    private var colors: [Color] {
        scheme == .dark ? [.white.opacity(0.16), .white.opacity(0.04)] : [Theme.ink.opacity(0.06), Theme.ink.opacity(0.16)]
    }

    func body(content: Content) -> some View {
        content.overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom), lineWidth: pixel)
                .allowsHitTesting(false)
        }
    }
}

struct SectionHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 20, weight: .bold))
    }
}

struct PageTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 30, weight: .bold))
    }
}

/// 頁面標題列：左邊標題，右邊是這一頁的控制項
struct PageHeader<Controls: View>: View {
    let title: String
    @ViewBuilder var controls: () -> Controls

    var body: some View {
        // 待播清單打開、視窗又窄時一行放不下，控制項移到標題下面，標題才不會被擠成直排
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                PageTitle(title: title)
                Spacer(minLength: 16)
                controls()
            }
            VStack(alignment: .leading, spacing: 12) {
                PageTitle(title: title)
                WrappingRow { controls() }
            }
        }
    }
}

/// 列表上方的控制列：左右各一組。一行放不下就靠左換行，不把整頁撐開，標題和按鈕才不會被切掉
struct ControlRow<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                leading()
                Spacer(minLength: 16)
                trailing()
            }
            WrappingRow {
                leading()
                trailing()
            }
        }
    }
}

/// 由左往右排，放不下就換到下一行；同一行的元件垂直置中
struct WrappingRow: Layout {
    var spacing: CGFloat = 16
    var lineSpacing: CGFloat = 10

    static func frames(of sizes: [CGSize], width: CGFloat, spacing: CGFloat, lineSpacing: CGFloat) -> [CGRect] {
        var frames = [CGRect]()
        var lineStart = 0, x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0
        func centerLine() {
            for index in lineStart..<frames.count { frames[index].origin.y = y + (lineHeight - frames[index].height) / 2 }
        }
        for size in sizes {
            // 半點的容差：排版時的寬度會對齊像素，可能比量的時候少一點
            if frames.count > lineStart, x + size.width > width + 0.5 {
                centerLine()
                y += lineHeight + lineSpacing
                lineStart = frames.count
                x = 0
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        centerLine()
        return frames
    }

    private func frames(of subviews: Subviews, width: CGFloat) -> [CGRect] {
        let sizes = subviews.map { subview in
            let ideal = subview.sizeThatFits(.unspecified)
            return ideal.width <= width ? ideal : subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
        }
        return Self.frames(of: sizes, width: width, spacing: spacing, lineSpacing: lineSpacing)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(of: subviews, width: proposal.width ?? .infinity)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(of: subviews, width: bounds.width)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}

/// 專輯、歌單與歌手頁共用的頁首，三種頁面的節奏才會一致
struct DetailHeader<Cover: View, Details: View, Actions: View, Accessory: View>: View {
    let title: String
    /// 參數是封面的邊長，頁面窄時會小一號
    @ViewBuilder var cover: (CGFloat) -> Cover
    @ViewBuilder var details: () -> Details
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder var accessory: () -> Accessory

    /// 文字欄至少要這麼寬，標題與按鈕才不會擠成一直排
    private static var minimumTextWidth: CGFloat { 270 }

    var body: some View {
        // 待播清單打開、視窗又窄時，封面縮小，按鈕移到封面下面用整頁的寬度
        ViewThatFits(in: .horizontal) {
            regular
            compact
        }
    }

    private var regular: some View {
        HStack(alignment: .bottom, spacing: 26) {
            artwork(Theme.coverSide)
            VStack(alignment: .leading, spacing: 5) {
                text
                buttons.padding(.top, 12)
            }
            .frame(minWidth: 0, idealWidth: Self.minimumTextWidth, maxWidth: .infinity, alignment: .leading)
            // 比封面矮的內容要貼在頁首右上角，不是跟著按鈕排在底部
            accessory()
                .frame(height: Theme.coverSide, alignment: .top)
        }
    }

    private var compact: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .bottom, spacing: 16) {
                artwork(Theme.compactCoverSide)
                VStack(alignment: .leading, spacing: 5) { text }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 16) {
                buttons.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                accessory()
            }
        }
    }

    private func artwork(_ side: CGFloat) -> some View {
        cover(side).shadow(color: .black.opacity(0.2), radius: 16, y: 7)
    }

    @ViewBuilder
    private var text: some View {
        Text(title)
            .font(.system(size: 30, weight: .bold))
            .lineLimit(2)
        details()
    }

    private var buttons: some View {
        WrappingRow(spacing: 10, lineSpacing: 8) { actions() }
    }
}

extension DetailHeader where Accessory == EmptyView {
    init(title: String, @ViewBuilder cover: @escaping (CGFloat) -> Cover, @ViewBuilder details: @escaping () -> Details,
         @ViewBuilder actions: @escaping () -> Actions) {
        self.init(title: title, cover: cover, details: details, actions: actions) { EmptyView() }
    }
}

extension View {
    /// 頁面上的篩選與排序：不加外框，不和播放鍵搶視線
    func pageMenuStyle() -> some View {
        menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
    }
}

/// 頁面選單的文字，和其他次要控制項同一個大小
struct PageMenuLabel: View {
    let title: String
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .quietSurface()
    }
}

/// 頁首按鈕列最後的 ⋯
struct MoreMenu<Items: View>: View {
    @ViewBuilder var items: () -> Items

    var body: some View {
        Menu(content: items) {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: 32, height: 32)
                .modifier(ControlSurface(shape: Circle(), resting: 0.07))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多動作")
        .accessibilityLabel("更多動作")
    }
}
