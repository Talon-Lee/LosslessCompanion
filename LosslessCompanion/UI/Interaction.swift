//
//  Interaction.swift
//  LosslessCompanion
//
//  全 App 共用的互動回饋：滑過、按下、選取、停用與鍵盤焦點都從這裡來，同一種控制項在每一頁的反應才會一樣。
//  原則是來得快、走得緩：碰到的瞬間直接變，離開才慢慢退。鍵盤觸發的動作不做動畫。
//

import AppKit
import SwiftUI

enum Motion {
    /// 滑過的底色退場
    static let hover = Animation.easeOut(duration: 0.12)
    /// 放開按鈕
    static let release = Animation.easeOut(duration: 0.14)
    /// 打開子頁面：一天很多次，短到不會等它
    static let navigate = Animation.easeOut(duration: 0.12)
    /// 播放頁與提示列的淡入淡出
    static let page = Animation.easeOut(duration: 0.18)
    /// 面板與選取框的移動，沒有回彈
    static let panel = Animation.spring(duration: 0.3, bounce: 0)

    /// 會改變位置或大小的動畫都經過這裡：系統開了「減少動態效果」就直接到位
    static func moving(_ animation: Animation) -> Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : animation
    }
}

extension EnvironmentValues {
    /// 播放頁蓋住整個視窗時，底下的播放列與列表看不到，逐格重畫要停下來
    @Entry var isCovered = false
}

// MARK: - 滑過

extension View {
    /// 滑過狀態。捲動時指標沒有動，系統不會通知已經離開，底色會留在被捲走的那一列；
    /// 滑過期間跟著看自己的位置，離開指標底下就清掉
    func tracksHover(_ isHovering: Binding<Bool>) -> some View {
        modifier(HoverTracking(isHovering: isHovering))
    }
}

private struct HoverTracking: ViewModifier {
    /// 指標每動一下都會更新，不能因此重畫，所以放在參考型別裡
    private final class Pointer { var location = CGPoint.zero }

    @Binding var isHovering: Bool
    @State private var pointer = Pointer()

    func body(content: Content) -> some View {
        content
            .onContinuousHover(coordinateSpace: .global) { phase in
                switch phase {
                case .active(let location):
                    pointer.location = location
                    if !isHovering { isHovering = true }
                case .ended:
                    isHovering = false
                }
            }
            .background {
                if isHovering {
                    Color.clear
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                            // 一點的容差：指標剛好在邊緣時不要閃
                            if !frame.insetBy(dx: -1, dy: -1).contains(pointer.location) { isHovering = false }
                        }
                }
            }
    }
}

// MARK: - 底色

/// 滑過與按下時疊在平常的底色上多深
enum ControlLevel {
    static let hover = 0.06
    static let press = 0.1
}

/// 控制項的底色。base 是實色底（膠囊、播放鈕），resting 是平常就有的深度，滑過與按下再疊一層 tint
struct ControlSurface<S: Shape>: ViewModifier {
    let shape: S
    var base = Color.clear
    var tint = Theme.ink
    var resting = 0.0
    var isPressed = false
    /// 點擊區比看得到的形狀往外多出多少
    var hitOutset: CGFloat = 0

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isTipLifted) private var isLifted
    @Environment(\.tipCenter) private var tips
    @Environment(\.liftedStyle) private var liftedStyle
    @Environment(\.hoverGroup) private var group
    @State private var isHovering = false
    @State private var id = UUID()
    @State private var frame = CGRect.zero

    /// 滑過或按下時，在平常的底色上再疊多少
    private var added: Double {
        guard isEnabled else { return 0 }
        // 按下的顏色由按鍵自己畫，共用的底色還沒滑到也一樣深
        let level = isPressed ? ControlLevel.press : isHovering && group == nil ? ControlLevel.hover : 0
        // 疊在 resting 上面之後，合起來正好是 resting + level
        return level / (1 - resting)
    }

    /// 提示拉出來的那塊不透明底色還剩幾成
    private var lift: Double { isLifted && !isPressed ? tips?.lift ?? 1 : 0 }

    private var member: HoverGroup.Member {
        HoverGroup.Member(frame: frame, isHovering: isHovering && isEnabled, isLifted: isLifted, isPressed: isPressed && isEnabled,
                          depth: LiftedStyle.depth(resting: resting))
    }

    func body(content: Content) -> some View {
        content
            .background {
                shape
                    .fill(base)
                    .overlay {
                        // 共用的底色在按鍵後面，已經含著平常的深度。它淡掉多少，這裡就補回多少，兩塊才不會疊在一起變亮
                        shape
                            .fill(tint.opacity(resting))
                            .animation(Motion.unlessKeyboard(Motion.hover), value: resting)
                            .opacity(group == nil ? 1 : 1 - lift)
                            .animation(isPressed ? nil : Motion.hover, value: isLifted)
                            .animation(nil, value: isPressed)
                    }
                    .overlay {
                        shape
                            .fill(tint.opacity(added))
                            .animation(added > 0 ? nil : Motion.hover, value: added)
                    }
                    .overlay {
                        // 提示從這裡拉出來時，按鍵、頸部與提示要是同一個顏色
                        shape
                            .fill((liftedStyle ?? .standard).fill)
                            .overlay { shape.fill(Theme.ink.opacity(LiftedStyle.depth(resting: resting))) }
                            .opacity(group == nil ? lift : 0)
                            .animation(isPressed ? nil : Motion.hover, value: isLifted)
                            .animation(nil, value: isPressed)
                    }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(HoverGroup.space)) } action: { if group != nil { frame = $0 } }
            .padding(hitOutset)
            .contentShape(shape)
            .tracksHover($isHovering)
            .onChange(of: member) { group?.update(id, member) }
    }
}

/// 列的底色：隔列淡色、滑過、選取、從別處跳來時的標記
struct RowFill: View {
    var isStriped = false
    var isHovering = false
    var isSelected = false
    /// 列表有鍵盤焦點時選取色才是主題色，和 macOS 的列表相同
    var hasFocus = true
    var isHighlighted = false

    private var fill: Color {
        if isHighlighted { return Theme.accent.opacity(0.22) }
        if isSelected { return hasFocus ? Theme.selection : Theme.ink.opacity(0.12) }
        if isHovering { return Theme.rowHover }
        return isStriped ? Theme.ink.opacity(0.03) : .clear
    }

    var body: some View {
        RoundedRectangle(cornerRadius: Theme.selectionRadius, style: .continuous)
            .fill(fill)
            .animation(isHovering ? nil : Motion.hover, value: isHovering)
    }
}

extension View {
    /// 不能整列做成按鈕的列（裡面還有別的按鈕）用這個得到滑過的底色
    func hoverRow(isStriped: Bool = false) -> some View {
        modifier(HoverRow(isStriped: isStriped))
    }
}

private struct HoverRow: ViewModifier {
    let isStriped: Bool
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .background(RowFill(isStriped: isStriped, isHovering: isHovering))
            .contentShape(Rectangle())
            .tracksHover($isHovering)
    }
}

// MARK: - 按鈕

/// 按下立即縮一點，放開才緩回。「減少動態效果」時不縮，仍有底色變化
struct PressScale: ViewModifier {
    let isPressed: Bool
    var scale: CGFloat = 0.97

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(isPressed && !reduceMotion ? scale : 1)
            .animation(isPressed ? nil : Motion.release, value: isPressed)
    }
}

/// 只有圖示的按鈕：圖示與圓形底色可以小，點擊區至少 28 點，滑過時畫出圓形範圍。
/// 按鈕只收得到自己範圍內的點擊，所以一定佔 28 點；版面要它小一點時，在按鈕外面用負的邊距收回來
struct IconButtonStyle: ButtonStyle {
    static let minimumHitSide: CGFloat = 28

    var side = minimumHitSide
    /// 開著的開關、浮在封面色塊上的按鈕平常就有底色
    var resting = 0.0
    /// 按住時圖示往哪邊推、推多少。上一首往左、下一首往右
    var nudge: CGFloat = 0

    func makeBody(configuration: Configuration) -> some View {
        IconButtonBody(configuration: configuration, side: side, resting: resting, nudge: nudge)
    }
}

private struct IconButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let side: CGFloat
    let resting: Double
    let nudge: CGFloat

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .opacity(isEnabled ? 1 : 0.35)
            .animation(Motion.unlessKeyboard(Motion.hover), value: isEnabled)
            .offset(x: configuration.isPressed && !reduceMotion ? nudge : 0)
            .animation(configuration.isPressed ? nil : Motion.release, value: configuration.isPressed)
            .frame(width: side, height: side)
            .modifier(ControlSurface(shape: Circle(), resting: resting, isPressed: configuration.isPressed,
                                     hitOutset: max(0, IconButtonStyle.minimumHitSide - side) / 2))
            .modifier(PressScale(isPressed: configuration.isPressed))
    }
}

/// 浮在封面上的播放鈕
struct CoverPlayButtonStyle: ButtonStyle {
    static let side: CGFloat = 32

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13))
            .foregroundStyle(Theme.onAccent)
            .frame(width: Self.side, height: Self.side)
            .modifier(ControlSurface(shape: Circle(), base: Theme.accent, tint: Theme.onAccent, isPressed: configuration.isPressed))
            // 封面可能和強調色一樣深淺，靠陰影分開
            .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
            .modifier(PressScale(isPressed: configuration.isPressed))
    }
}

/// 膠囊主要按鈕，頁面上最重的元素，對應 Apple Music 的「播放」。提示列與對話框用小一號的 isCompact
struct PrimaryPillStyle: ButtonStyle {
    var isCompact = false

    func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, base: Theme.accent, tint: Theme.onAccent, isCompact: isCompact)
    }
}

struct SecondaryPillStyle: ButtonStyle {
    var isCompact = false

    func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, base: Theme.ink.opacity(0.07), tint: Theme.ink, isCompact: isCompact)
    }
}

private struct PillBody: View {
    let configuration: ButtonStyleConfiguration
    let base: Color
    /// 文字，也是滑過與按下時疊上去的顏色
    let tint: Color
    let isCompact: Bool

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .font(.system(size: isCompact ? 12 : 13, weight: .semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, isCompact ? 14 : 22)
            .frame(height: isCompact ? 26 : 32)
            .modifier(ControlSurface(shape: Capsule(), base: base, tint: tint, isPressed: configuration.isPressed))
            .opacity(isEnabled ? 1 : 0.4)
            .animation(Motion.unlessKeyboard(Motion.hover), value: isEnabled)
            .modifier(PressScale(isPressed: configuration.isPressed))
    }
}

/// 頁面上的次要文字按鈕：平常只有文字，不和播放鍵搶視線；滑過時才看得到範圍
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.quietSurface(isPressed: configuration.isPressed)
    }
}

extension View {
    /// 次要文字控制項的外觀，選單的標籤直接套用。底色往左右多出 8 點，文字的位置不變
    func quietSurface(isPressed: Bool = false) -> some View {
        modifier(QuietSurface(isPressed: isPressed))
    }
}

private struct QuietSurface: ViewModifier {
    let isPressed: Bool

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    private static let overhang: CGFloat = 8

    func body(content: Content) -> some View {
        content
            .font(.system(size: 12))
            .foregroundStyle(isHovering && isEnabled ? Theme.ink : Theme.secondaryInk)
            .lineLimit(1)
            .padding(.horizontal, Self.overhang)
            .frame(height: Theme.selectionHeight)
            .modifier(ControlSurface(shape: RoundedRectangle(cornerRadius: Theme.selectionRadius, style: .continuous), isPressed: isPressed))
            .opacity(isEnabled ? 1 : 0.4)
            .tracksHover($isHovering)
            .padding(.horizontal, -Self.overhang)
    }
}

/// 整塊可以按的區域，例如播放列右側的訊號摘要
struct SurfaceButtonStyle: ButtonStyle {
    var radius: CGFloat = 8

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(ControlSurface(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), isPressed: configuration.isPressed))
    }
}

/// 滑過、按下與選取都由背後的 LightStage 畫的按鈕：側欄的「設定」、分段選擇
struct BareButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// 整列是一顆按鈕：歌手、類型、作曲者清單
struct RowButtonStyle: ButtonStyle {
    var isStriped = false

    func makeBody(configuration: Configuration) -> some View {
        RowButtonBody(configuration: configuration, isStriped: isStriped)
    }
}

private struct RowButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isStriped: Bool
    @State private var isHovering = false

    var body: some View {
        configuration.label
            .background {
                RowFill(isStriped: isStriped, isHovering: isHovering, isSelected: configuration.isPressed)
            }
            .contentShape(Rectangle())
            .tracksHover($isHovering)
    }
}

/// 可以排序的欄位標題：沒有底色也沒有外框，滑過時只有文字變深，版面不動
struct ColumnHeaderButtonStyle: ButtonStyle {
    /// 目前依這一欄排序，文字本來就是深的
    let isActive: Bool
    let alignment: Alignment

    func makeBody(configuration: Configuration) -> some View {
        ColumnHeaderButtonBody(configuration: configuration, isActive: isActive, alignment: alignment)
    }
}

private struct ColumnHeaderButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isActive: Bool
    let alignment: Alignment
    @State private var isHovering = false

    /// 文字只有 14 點高，點擊區往上下多出來，湊到 28 點
    private static let hitMargin = EdgeInsets(top: 10, leading: 0, bottom: 4, trailing: 0)

    var body: some View {
        configuration.label
            .foregroundStyle(isActive || isHovering ? Theme.ink : Theme.secondaryInk)
            .animation(isHovering ? nil : Motion.hover, value: isHovering)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .modifier(PressScale(isPressed: configuration.isPressed))
            .frame(maxWidth: .infinity, alignment: alignment)
            .padding(Self.hitMargin)
            .contentShape(Rectangle())
            .tracksHover($isHovering)
            .padding(EdgeInsets(top: -Self.hitMargin.top, leading: 0, bottom: -Self.hitMargin.bottom, trailing: 0))
    }
}

/// 封面卡片：按下時整張縮一點點，封面本身不加濾鏡
struct CoverButtonStyle: ButtonStyle {
    /// 按鈕自己還要畫別的按下狀態時用
    var isPressed: Binding<Bool>?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .modifier(PressScale(isPressed: configuration.isPressed, scale: 0.98))
            .onChange(of: configuration.isPressed) { isPressed?.wrappedValue = $1 }
    }
}

// MARK: - 分段選擇

/// 分段選擇。系統的樣式是強調色配白字，深色主題的強調色很淺，白字看不見；
/// 這裡和側欄一樣用選取色配 ink。選取框滑過去，內容直接換，不跟著做動畫
struct SegmentedPicker<Value: Hashable>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let options: [Value]
    let label: (Value) -> String

    @State private var light = SelectionLight()
    @State private var hovered: Value?

    private static var inset: CGFloat { 2 }
    private static var radius: CGFloat { 8 }

    init(_ title: LocalizedStringKey, selection: Binding<Value>, options: [Value], label: @escaping (Value) -> String) {
        self.title = title
        _selection = selection
        self.options = options
        self.label = label
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self, content: segment)
        }
        .padding(Self.inset)
        // 和軌道一樣大，光留在軌道裡
        .background { LightField(look: .segment) }
        .selectionLight(light, follows: selection)
        .background(Theme.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .fixedSize()
        .accessibilityRepresentation {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.self) { Text(label($0)).tag($0) }
            }
        }
    }

    private func segment(_ option: Value) -> some View {
        let isSelected = option == selection
        return Button {
            light.press(option)
            selection = option
        } label: {
            Text(label(option))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isSelected || hovered == option ? Theme.ink : Theme.secondaryInk)
                .animation(LightMotion.ink, value: isSelected)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: Theme.selectionHeight - Self.inset * 2)
                .background { LightSpot(option) }
                .contentShape(Rectangle())
        }
        .buttonStyle(BareButtonStyle())
        .onHover { hovered = $0 ? option : (hovered == option ? nil : hovered) }
    }
}

// MARK: - 搜尋欄

extension View {
    /// 搜尋欄的底色與焦點框
    func fieldSurface(isFocused: Bool) -> some View {
        frame(height: Theme.selectionHeight)
            .background(Theme.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: Theme.selectionRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.selectionRadius, style: .continuous)
                    .strokeBorder(Theme.accent.opacity(isFocused ? 0.55 : 0), lineWidth: 1.5)
                    .animation(Motion.unlessKeyboard(Motion.hover), value: isFocused)
                    .allowsHitTesting(false)
            }
    }
}

/// 搜尋欄右邊的清除鍵，有字才出現
struct SearchClearButton: View {
    @Binding var text: String

    var body: some View {
        ZStack {
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryInk)
                }
                .buttonStyle(IconButtonStyle(side: 20))
                .padding(-4)
                .accessibilityLabel("清除搜尋")
                .transition(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .animation(Motion.hover, value: text.isEmpty)
    }
}

// MARK: - 拖曳進度

/// 拖曳進度：一比一跟手，按住 Option 時移動量剩十分之一，中途切換不會跳
struct ScrubTracker {
    static let fineScale = 0.1

    private struct Anchor {
        let x: CGFloat
        let fraction: Double
        let isFine: Bool
    }

    private var anchor: Anchor?
    private var fraction = 0.0

    /// 回傳 0 到 1 的位置。第一次呼叫直接對到按下的地方
    mutating func update(x: CGFloat, width: CGFloat, isFine: Bool) -> Double {
        guard width > 0 else { return fraction }
        if anchor == nil {
            fraction = Self.clamped(Double(x / width))
            anchor = Anchor(x: x, fraction: fraction, isFine: isFine)
        }
        else if let current = anchor, current.isFine != isFine {
            anchor = Anchor(x: x, fraction: fraction, isFine: isFine)
        }
        guard let anchor else { return fraction }
        fraction = Self.clamped(anchor.fraction + Double((x - anchor.x) / width) * (isFine ? Self.fineScale : 1))
        return fraction
    }

    mutating func end() { anchor = nil }

    private static func clamped(_ value: Double) -> Double { min(1, max(0, value)) }
}

// MARK: - 列表的鍵盤操作

enum ListKeyboard {
    /// 方向鍵移動選取：到頭尾停住；還沒選取時往下從第一列開始，往上從最後一列開始
    static func moved(from current: Int?, by step: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return step > 0 ? 0 : count - 1 }
        return min(max(current + step, 0), count - 1)
    }
}

/// 放在選取的那一列背後：用鍵盤移動時把它捲進可視範圍，上下多留一列，下一列才已經排好
struct ScrollIntoView: NSViewRepresentable {
    let isEnabled: Bool

    func makeNSView(context: Context) -> NSView {
        let view = PassthroughView()
        guard isEnabled else { return view }
        // 這一輪版面排好才有正確的位置
        DispatchQueue.main.async { [weak view] in
            guard let view, view.window != nil else { return }
            view.scrollToVisible(view.bounds.insetBy(dx: 0, dy: -Theme.rowHeight))
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class PassthroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

// MARK: - 滑鼠的上一頁鍵

/// 滑鼠側鍵與三指左右滑動回上一頁，和 Finder、Safari 相同
final class BackGestureMonitor {
    private static let backButton = 3

    private var monitor: Any?
    private let navigation: NavigationModel

    init(navigation: NavigationModel) {
        self.navigation = navigation
    }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseUp, .swipe]) { [weak self] event in
            guard let self, Self.isBack(event), let window = event.window, window.canBecomeMain,
                  window.attachedSheet == nil, self.navigation.canGoBack else { return event }
            self.navigation.goBack()
            return nil
        }
    }

    private static func isBack(_ event: NSEvent) -> Bool {
        switch event.type {
        case .otherMouseUp: return event.buttonNumber == backButton
        case .swipe: return event.deltaX > 0
        default: return false
        }
    }
}

// MARK: - 對話框

/// 對話框的預設鍵。系統只會挑黑字或白字，港灣黎明深色的強調色會配到白字，對比只有 2，所以自己指定
struct DefaultActionButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: LocalizedStringKey, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            // 視窗不在前景或按鍵停用時，系統不畫強調色的底
            Text(title).foregroundStyle(appearsActive && isEnabled ? Theme.onAccent : Theme.ink)
        }
        .keyboardShortcut(.defaultAction)
    }
}
