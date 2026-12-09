//
//  Theme.swift
//  LosslessCompanion
//
//  版面節奏以 Apple Music 為藍本：大標題、圓角封面、低對比的列表。
//  預設只用帶一點暖調的中性色，畫面上的色彩留給專輯封面；另有三套低飽和的主題色。
//

import AppKit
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
                                selection: 0xC9C2B6)
        case (.moonHaze, true):
            return ThemePalette(background: 0x232836, sidebarTop: 0x343A49, sidebarBottom: 0x292E3C, ink: 0xE2D8C7,
                                accent: 0xE2D8C7, onAccent: 0x232836, backdropTop: 0x3A404E, backdropBottom: 0x1C202B,
                                selection: 0x4F5464)
        // 港灣黎明：深海軍藍，往下透出黎明的玫瑰色
        case (.harborDawn, false):
            return ThemePalette(background: 0xF8F0EC, sidebarTop: 0xF2E5E0, sidebarBottom: 0xE6CCC2, ink: 0x0F1A30,
                                accent: 0x263953, onAccent: 0xF8F0EC, backdropTop: 0xF1E2DC, backdropBottom: 0xE0BFB4,
                                selection: 0xD9B6AB)
        case (.harborDawn, true):
            return ThemePalette(background: 0x0F1A30, sidebarTop: 0x17253E, sidebarBottom: 0x38344F, ink: 0xF1E3DC,
                                accent: 0xD9AB9E, onAccent: 0x0F1A30, backdropTop: 0x0F1A30, backdropBottom: 0x3B3550,
                                selection: 0x524A5E)
        // 雪國：帶一點藍的冷灰
        case (.snowCountry, false):
            return ThemePalette(background: 0xF1F3F5, sidebarTop: 0xE7EAEE, sidebarBottom: 0xD6DADF, ink: 0x252A32,
                                accent: 0x2F353F, onAccent: 0xF1F3F5, backdropTop: 0xEBEEF1, backdropBottom: 0xD2D7DD,
                                selection: 0xBFC5CD)
        case (.snowCountry, true):
            return ThemePalette(background: 0x1F232A, sidebarTop: 0x2C313A, sidebarBottom: 0x252A32, ink: 0xD6DADF,
                                accent: 0xC7CDD4, onAccent: 0x1F232A, backdropTop: 0x2C313A, backdropBottom: 0x171A1F,
                                selection: 0x454C57)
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
}

enum Theme {
    /// 目前的主題。AppSettings 讀取與修改時更新；換主題時根視圖用 id 重建，所有顏色重新取值
    static var current: ColorTheme = .standard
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
    /// 不帶鮮明效果的文字色。側欄樣式的列表放在內容區時底下沒有材質，預設主題的 .primary 會畫得很淡
    static var solidInk: Color { isThemed ? colors.ink : Color(nsColor: .labelColor) }
    static var solidSecondaryInk: Color { isThemed ? colors.secondaryInk : Color(nsColor: .secondaryLabelColor) }
    static var sidebarGradient: LinearGradient {
        LinearGradient(colors: [colors.sidebarTop, colors.sidebarBottom], startPoint: .top, endPoint: .bottom)
    }
    static var backdropGradient: LinearGradient {
        LinearGradient(colors: [colors.backdropTop, colors.backdropBottom], startPoint: .top, endPoint: .bottom)
    }
    /// 側欄、設定目錄選取的列與「設定」鍵的底色。上面的文字與圖示一律用 ink
    static var selection: Color { Color(nsColor: colors.selection) }
    /// 列表的選取底色畫在 AppKit 的列裡，要 NSColor
    static var selectionNSColor: NSColor { colors.selection }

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
    static let rowHeight: CGFloat = 50

    fileprivate static func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    static func swiftUIColor(_ hex: UInt32) -> Color { Color(nsColor: color(hex)) }
}

/// 一套主題的顏色，每個都隨深淺色外觀變化。預先建好，換主題時只換用哪一套，顏色物件不會每次重畫都重建
private struct ThemeColors {
    let accent, onAccent, background, ink, secondaryInk: Color
    let sidebarTop, sidebarBottom, backdropTop, backdropBottom: Color
    let selection: NSColor

    init(_ theme: ColorTheme) {
        func dynamic(_ value: KeyPath<ThemePalette, UInt32>, alpha: CGFloat = 1, standard: @escaping (Bool) -> NSColor) -> NSColor {
            NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                guard let palette = theme.palette(isDark: isDark) else { return standard(isDark) }
                return Theme.color(palette[keyPath: value]).withAlphaComponent(alpha)
            }
        }
        func token(_ value: KeyPath<ThemePalette, UInt32>, alpha: CGFloat = 1, standard: @escaping (Bool) -> NSColor) -> Color {
            Color(nsColor: dynamic(value, alpha: alpha, standard: standard))
        }
        accent = token(\.accent) { Theme.color($0 ? 0xECE9E3 : 0x2A2A2C) }
        onAccent = token(\.onAccent) { Theme.color($0 ? 0x1B1B1D : 0xF7F5F1) }
        background = token(\.background) { _ in .windowBackgroundColor }
        ink = token(\.ink) { _ in .labelColor }
        secondaryInk = token(\.ink, alpha: 0.6) { _ in .secondaryLabelColor }
        sidebarTop = token(\.sidebarTop) { _ in .clear }
        sidebarBottom = token(\.sidebarBottom) { _ in .clear }
        backdropTop = token(\.backdropTop) { _ in .windowBackgroundColor }
        backdropBottom = token(\.backdropBottom) { _ in .windowBackgroundColor }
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

    /// 根視圖用：強調色與文字顏色。換主題時整棵視圖重建，所有顏色才會重新取值
    func appTheme(_ theme: ColorTheme) -> some View {
        modifier(AppThemeModifier(theme: theme))
    }
}

private struct AppThemeModifier: ViewModifier {
    let theme: ColorTheme

    func body(content: Content) -> some View {
        Group {
            // 預設主題不設文字顏色：系統的 .primary 在側欄有半透明的鮮明效果
            if theme == .standard { content }
            else { content.foregroundStyle(Theme.ink) }
        }
        .tint(Theme.accent)
        .id(theme)
    }
}

/// 設定頁的主題色塊：照參考色票由上到下畫五個色標
struct ThemeSwatch: View {
    let theme: ColorTheme
    let isSelected: Bool
    let action: () -> Void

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
                            .opacity(isSelected ? 1 : 0)
                    }
                Text(theme.title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

/// 膠囊主要按鈕，頁面上最重的元素，對應 Apple Music 的「播放」
struct PrimaryPillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 22)
            .frame(height: 32)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.75 : 1), in: Capsule())
    }
}

struct SecondaryPillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 22)
            .frame(height: 32)
            .background(Theme.ink.opacity(configuration.isPressed ? 0.14 : 0.07), in: Capsule())
    }
}

extension View {
    /// 頁首按鈕列上的次要控制項：和「隨機播放」同高同底色
    func secondaryPillSurface(isCircle: Bool = false) -> some View {
        frame(minWidth: isCircle ? 32 : nil, minHeight: 32, maxHeight: 32)
            .background(Theme.ink.opacity(0.07), in: Capsule())
            .contentShape(Capsule())
    }
}

/// 歌曲的來源與規格標籤
struct QualityBadge: View {
    let rate: Double
    let bits: Int

    private var isHiRes: Bool { Format.isHiRes(rate: rate, bits: bits) }

    var body: some View {
        Text(isHiRes ? "Hi-Res" : "無損")
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(isHiRes ? .primary : .secondary)
            .padding(.horizontal, 5)
            .frame(height: 15)
            .overlay {
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(Theme.ink.opacity(isHiRes ? 0.42 : 0.2), lineWidth: 0.7)
            }
            .help(Format.quality(rate: rate, bits: bits))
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
        HStack(spacing: 16) {
            PageTitle(title: title)
            Spacer(minLength: 16)
            controls()
        }
    }
}

/// 專輯、歌單與歌手頁共用的頁首，三種頁面的節奏才會一致
struct DetailHeader<Cover: View, Details: View, Actions: View, Accessory: View>: View {
    let title: String
    @ViewBuilder var cover: () -> Cover
    @ViewBuilder var details: () -> Details
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .bottom, spacing: 26) {
            cover()
                .shadow(color: .black.opacity(0.2), radius: 16, y: 7)
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 32, weight: .bold))
                    .lineLimit(2)
                details()
                // 待播清單打開時頁面變窄，按鈕排不下就換成兩行，不要把整個視窗撐開
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { actions() }
                    VStack(alignment: .leading, spacing: 8) { actions() }
                }
                .padding(.top, 12)
            }
            Spacer(minLength: 12)
            // 比封面矮的內容要貼在頁首右上角，不是跟著按鈕排在底部
            accessory()
                .frame(height: Theme.coverSide, alignment: .top)
        }
    }
}

extension DetailHeader where Accessory == EmptyView {
    init(title: String, @ViewBuilder cover: @escaping () -> Cover, @ViewBuilder details: @escaping () -> Details,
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
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
    }
}

/// 頁首按鈕列最後的 ⋯
struct MoreMenu<Items: View>: View {
    @ViewBuilder var items: () -> Items

    var body: some View {
        Menu(content: items) {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 32, height: 32)
                .background(Theme.ink.opacity(0.07), in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("更多動作")
    }
}
