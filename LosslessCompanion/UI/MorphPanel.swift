//
//  MorphPanel.swift
//  LosslessCompanion
//
//  按鍵自己長成面板：同一塊底色從按鍵的位置展開，按鍵裡的字一個接一個落下，中途是空的，面板的內容再浮出來。
//  收起來是同一條路走回去，任何時候都能打斷。只給播放列與播放頁的訊號路徑用，其他地方用系統的 popover。
//

import AppKit
import Observation
import SwiftUI

// MARK: - 幾何

enum MorphGeometry {
    static let windowMargin: CGFloat = 8
    static let panelRadius: CGFloat = 14

    /// 面板停在哪裡：上緣與一側對齊按鍵，往另一側和下面長出去，不超出視窗
    static func target(source: CGRect, size: CGSize, edge: HorizontalEdge, in window: CGRect) -> CGRect {
        let limits = window.insetBy(dx: windowMargin, dy: windowMargin)
        let x = edge == .leading ? source.minX : source.maxX - size.width
        return CGRect(x: max(limits.minX, min(x, limits.maxX - size.width)),
                      y: max(limits.minY, min(source.minY, limits.maxY - size.height)), width: size.width, height: size.height)
    }

    static func mix(_ a: CGRect, _ b: CGRect, _ amount: CGFloat) -> CGRect {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * amount }
        return CGRect(x: mix(a.minX, b.minX), y: mix(a.minY, b.minY), width: max(0, mix(a.width, b.width)), height: max(0, mix(a.height, b.height)))
    }

    static func ramp(_ value: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGFloat {
        min(1, max(0, (value - start) / (end - start)))
    }

    /// 按鍵裡第幾塊字走了幾成。彈簧前段走得快，這個間隔大約是 25 毫秒，0.15 秒內全部離開
    static func departure(_ index: Int, at progress: CGFloat) -> CGFloat {
        let start = 0.04 + 0.13 * CGFloat(min(index, 4))
        return UnitCurve.easeInOut.value(at: ramp(progress, start, start + 0.32))
    }

    /// 面板第幾列出現了幾成。面板差不多到位才開始，一列接一列
    static func arrival(_ index: Int, at progress: CGFloat) -> CGFloat {
        let start = 0.72 + 0.028 * CGFloat(min(index, 6))
        return UnitCurve.easeOut.value(at: ramp(progress, start, start + 0.1))
    }
}

// MARK: - 狀態

/// 整個視窗同時只有一個面板
@Observable
final class MorphPanelCenter {
    static let opening = Animation.spring(duration: openingTime, bounce: 0)
    static let closing = Animation.spring(duration: 0.22, bounce: 0)
    static let openingTime = 0.32

    struct Panel {
        let id: UUID
        var source: CGRect
        let radius: CGFloat
        let edge: HorizontalEdge
        let title: String
        var style = LiftedStyle.standard
        let label: AnyView
        let content: AnyView
    }

    /// 指標停在按鍵上時就先排好版，這時還看不到
    private(set) var panel: Panel?
    /// 看得到：打開著，或正在收
    private(set) var isVisible = false
    private(set) var isOpen = false
    /// 0 是按鍵，1 是面板
    private(set) var progress: CGFloat = 0
    /// 「減少動態效果」與換頁時只淡入淡出
    private(set) var opacity: CGFloat = 1
    private(set) var size: CGSize?

    @ObservationIgnored fileprivate(set) var window = CGRect.zero
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var hovered: UUID?
    /// 停一下才排版，指標只是經過時不做事
    private static let prepareDelay = 0.08
    /// 打開或收起時通知，提示要跟著讓開
    @ObservationIgnored var onChange: ((Bool) -> Void)?

    private var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    deinit { monitor.map(NSEvent.removeMonitor) }

    // MARK: 先排好版

    /// 指標停在按鍵上：把內容放進畫面排好、量好高度，但是看不到。按下去就只剩移動，第一格不用等排版
    func enter(_ id: UUID, _ panel: @escaping () -> Panel) {
        hovered = id
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.prepareDelay) { [weak self] in
            guard let self, self.hovered == id, self.panel == nil else { return }
            self.mount(panel())
        }
    }

    /// 指標離開又沒有打開，就整個拿掉，平常不多留一份
    func leave(_ id: UUID) {
        guard hovered == id else { return }
        hovered = nil
        if !isVisible, panel?.id == id { panel = nil }
    }

    private func mount(_ panel: Panel) {
        self.panel = panel
        size = nil
        progress = 0
        opacity = 1
    }

    // MARK: 開關

    func toggle(_ panel: Panel) {
        if self.panel?.id == panel.id, isVisible {
            isOpen ? close() : reopen()
            return
        }
        if self.panel?.id != panel.id { mount(panel) }
        isVisible = true
        isOpen = true
        watchInput()
        onChange?(true)
        // 還沒排好的，等知道高度之後才開始長，見 measured
        if size != nil { grow() }
    }

    private func grow() {
        if reducesMotion {
            progress = 1
            opacity = 0
            withAnimation(Motion.hover) { opacity = 1 }
        }
        else {
            withAnimation(Self.opening) { progress = 1 }
        }
    }

    /// 收到一半又按一次：從現在的位置長回去
    private func reopen() {
        isOpen = true
        onChange?(true)
        withAnimation(reducesMotion ? Motion.hover : Self.opening) {
            progress = 1
            opacity = 1
        }
    }

    func measured(_ size: CGSize) {
        guard panel != nil, self.size != size else { return }
        guard self.size != nil else {
            self.size = size
            if isOpen { grow() }
            return
        }
        // 開著的時候多一列或少一列
        withAnimation(isVisible ? Motion.moving(Motion.panel) : nil) { self.size = size }
    }

    /// 換了一首歌，按鍵的寬度與封面的顏色會變
    func update(_ id: UUID, source: CGRect, style: LiftedStyle) {
        guard panel?.id == id else { return }
        if panel?.source != source { panel?.source = source }
        if panel?.style != style { panel?.style = style }
    }

    /// fades：按鍵已經看不到（換頁），沒有地方可以縮回去
    func close(fades: Bool = false) {
        guard isOpen else { return }
        isOpen = false
        onChange?(false)
        withAnimation(fades || reducesMotion ? Motion.hover : Self.closing) {
            if fades || reducesMotion { opacity = 0 }
            else { progress = 0 }
        } completion: { [weak self] in
            guard let self, !self.isOpen else { return }
            self.stopWatchingInput()
            self.isVisible = false
            // 指標還在按鍵上：內容留著，再按一次一樣快
            if self.hovered == self.panel?.id, !fades {
                self.progress = 0
                self.opacity = 1
            }
            else { self.panel = nil }
        }
    }

    func remove(_ id: UUID) {
        leave(id)
        guard panel?.id == id else { return }
        close(fades: true)
    }

    private var frame: CGRect? {
        guard let panel, let size else { return panel?.source }
        return MorphGeometry.target(source: panel.source, size: size, edge: panel.edge, in: window)
    }

    /// 按面板外面、再按一次按鍵原本的位置、Esc 都會收起來。外面的那一下照常作用，不用按兩次。
    /// 還在收的時候按鍵本身是透明的，收不到點按，所以也由這裡接
    private func watchInput() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, self.isVisible, let window = event.window, window.canBecomeMain, window.attachedSheet == nil else { return event }
            if event.type == .keyDown {
                guard event.keyCode == 53, self.isOpen else { return event }
                self.close()
                return nil
            }
            guard let height = window.contentView?.superview?.bounds.height else { return event }
            let point = CGPoint(x: event.locationInWindow.x, y: height - event.locationInWindow.y)
            if self.panel?.source.contains(point) == true {
                self.isOpen ? self.close() : self.reopen()
                return nil
            }
            if self.isOpen, self.frame?.contains(point) != true { self.close() }
            return event
        }
    }

    private func stopWatchingInput() {
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
    }

    #if DEBUG
    func debugShow(_ panel: Panel?, progress: CGFloat) {
        self.panel = panel
        self.progress = progress
        isOpen = panel != nil
        isVisible = isOpen
    }

    func debugMeasured(_ size: CGSize) { self.size = size }
    @ObservationIgnored fileprivate(set) var debugPanels = [String: Panel]()
    #endif
}

// MARK: - 按鍵

extension EnvironmentValues {
    @Entry var morphPanels: MorphPanelCenter?
    /// 面板裡的字用它決定自己離開或出現了幾成；放在別的地方時是 nil，照常顯示
    @Entry var morphProgress: CGFloat?
    /// 面板已經排好版但還看不到時是 false，裡面不用更新資料
    @Entry var isMorphPanelVisible = true
}

/// 按下去自己長成面板的按鍵。label 與 panel 自己讀環境，開著的時候內容才會跟著更新
struct MorphButton<Label: View, Content: View>: View {
    let title: LocalizedStringResource
    let radius: CGFloat
    let edge: HorizontalEdge
    @ViewBuilder let label: () -> Label
    @ViewBuilder let panel: () -> Content

    @Environment(\.morphPanels) private var center
    @Environment(\.liftedStyle) private var style
    @Environment(\.isCovered) private var isCovered
    @State private var id = UUID()
    @State private var frame = CGRect.zero

    private var isShown: Bool { center?.isVisible == true && center?.panel?.id == id }

    var body: some View {
        Button {
            center?.toggle(source)
        } label: {
            label()
        }
        .buttonStyle(SurfaceButtonStyle(radius: radius))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        .onHover { isInside in
            // 播放頁蓋住時底下的播放列仍收得到滑過的通知
            if isInside, !isCovered { center?.enter(id) { source } }
            else { center?.leave(id) }
        }
        .opacity(isShown ? 0 : 1)
        .background {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill((style ?? .standard).fill)
                // 面板展開著時不畫，圓角不同會露出來；收回來的那一刻留在這裡淡掉
                .opacity(isShown && center?.isOpen == false && center?.opacity == 1 ? 1 : 0)
                .animation(isShown ? nil : Motion.hover, value: isShown)
        }
        .onChange(of: frame) {
            center?.update(id, source: frame, style: style ?? .standard)
            #if DEBUG
            center?.debugPanels["\(radius)"] = source
            #endif
        }
        .onChange(of: style) { center?.update(id, source: frame, style: style ?? .standard) }
        .onDisappear { center?.remove(id) }
        .accessibilityLabel(Text(title))
    }

    private var source: MorphPanelCenter.Panel {
        MorphPanelCenter.Panel(id: id, source: frame, radius: radius, edge: edge, title: String(localized: title), style: style ?? .standard,
                               label: AnyView(label()), content: AnyView(panel()))
    }
}

extension View {
    /// 按鍵裡的一塊字，面板長出來時依序落下
    func morphPiece(_ index: Int) -> some View { modifier(MorphPiece(index: index)) }

    /// 面板裡的一列，依序浮出來
    func morphRow(_ index: Int) -> some View { modifier(MorphRow(index: index)) }
}

private struct MorphPiece: ViewModifier {
    let index: Int
    @Environment(\.morphProgress) private var progress

    func body(content: Content) -> some View {
        let departure = progress.map { MorphGeometry.departure(index, at: $0) } ?? 0
        content
            .opacity(1 - departure)
            .offset(y: departure * 6)
    }
}

private struct MorphRow: ViewModifier {
    let index: Int
    @Environment(\.morphProgress) private var progress

    func body(content: Content) -> some View {
        let arrival = progress.map { MorphGeometry.arrival(index, at: $0) } ?? 1
        content
            .blur(radius: (1 - arrival) * 4)
            .opacity(arrival)
    }
}

// MARK: - 畫面

/// 放在頁面與播放頁上面、提示下面
struct MorphPanelHost: View {
    let center: MorphPanelCenter

    var body: some View {
        GeometryReader { geometry in
            let window = geometry.frame(in: .global)
            Color.clear
                .allowsHitTesting(false)
                .overlay(alignment: .topLeading) {
                    if let panel = center.panel {
                        MorphPanelView(panel: panel, size: center.size, window: window, progress: center.progress) { center.measured($0) }
                            .opacity(center.isVisible ? center.opacity : 0)
                            .offset(x: -window.minX, y: -window.minY)
                            // 收回去的途中不擋底下的按鍵
                            .allowsHitTesting(center.isOpen)
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel(panel.title)
                            .accessibilityAddTraits(.isModal)
                            .accessibilityAction(.escape) { center.close() }
                            .accessibilityAction(named: "關閉") { center.close() }
                            .accessibilityHidden(!center.isVisible)
                            .environment(\.isMorphPanelVisible, center.isVisible)
                            .id(panel.id)
                    }
                }
                .onChange(of: window, initial: true) { center.window = window }
        }
    }
}

struct MorphPanelView: View, Animatable {
    let panel: MorphPanelCenter.Panel
    var size: CGSize?
    let window: CGRect
    var progress: CGFloat
    let onMeasure: (CGSize) -> Void

    @Environment(\.colorScheme) private var scheme

    static var width: CGFloat { 320 }

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(progress, size?.height ?? 0) }
        set {
            progress = newValue.first
            if let size { self.size = CGSize(width: size.width, height: newValue.second) }
        }
    }

    var body: some View {
        let target = MorphGeometry.target(source: panel.source, size: size ?? panel.source.size, edge: panel.edge, in: window)
        // 彈簧打斷時可能差一點點超過，形狀不能跟著超過
        let progress = min(1, max(0, progress))
        let rect = MorphGeometry.mix(panel.source, target, progress)
        let shape = RoundedRectangle(cornerRadius: panel.radius + (MorphGeometry.panelRadius - panel.radius) * progress, style: .continuous)
        ZStack(alignment: .topLeading) {
            shape
                .fill(panel.style.fill)
                .shadow(color: .black.opacity((scheme == .dark ? 0.4 : 0.2) * progress), radius: 18, y: 8)
            ZStack(alignment: .topLeading) {
                panel.label
                    .fixedSize()
                    .frame(width: panel.source.width, height: panel.source.height)
                    .offset(x: panel.source.minX - rect.minX, y: panel.source.minY - rect.minY)
                    .accessibilityHidden(true)
                panel.content
                    .frame(width: Self.width, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { onMeasure($0) }
                    // 橫向貼著底色的左緣一起走：停在終點等的話，左邊的字會被還沒長到的邊切掉
                    .offset(y: target.minY - rect.minY)
            }
            .environment(\.morphProgress, progress)
            .environment(\.liftedStyle, panel.style)
            .frame(width: rect.width, height: rect.height, alignment: .topLeading)
            .clipShape(shape)
        }
        .frame(width: rect.width, height: rect.height, alignment: .topLeading)
        .contentShape(shape)
        .onTapGesture {}
        .offset(x: rect.minX, y: rect.minY)
    }
}
