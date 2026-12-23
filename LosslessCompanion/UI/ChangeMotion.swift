//
//  ChangeMotion.swift
//  LosslessCompanion
//
//  內容改變時的動畫，全 App 共用：文字換掉、列出現與離開、圖晚一點才到。
//  離開比進來快，兩份內容不會重疊著看不清楚；從鍵盤來的改變直接換，捲動中也不動。
//

import AppKit
import Observation
import SwiftUI

extension Motion {
    /// 文字與圖換成另一份：前三分之一舊的淡掉，之後新的才進來
    static let swap = Animation.easeOut(duration: 0.2)
    /// 整頁內容換掉：只有新的淡入，舊的立刻讓開
    static let content = Animation.easeOut(duration: contentTime)
    static let contentTime: TimeInterval = 0.14
    /// 列出現或離開，旁邊的讓開或補上
    static let reveal = Animation.easeOut(duration: 0.18)
    /// 系統列表多一列：列用 `reveal` 讓開，讓出一半多才開始淡入
    static let arrive = Animation.easeOut(duration: 0.14).delay(0.07)
    /// 幾列離開，下面的補上：起步慢，離開的列淡得差不多了位置才合起來，補上來的字不會和它疊在一起
    static let collapse = Animation.timingCurve(0.55, 0, 0.25, 1, duration: 0.24)

    /// 排序箭頭轉半圈
    static let turn = Animation.easeOut(duration: 0.16)

    /// 剛發生的事是不是從鍵盤來的，包括選單的快捷鍵。鍵盤一天上百次，直接到位。
    /// 換歌、同步這些事可能過了很久才發生，那時最後一個事件還是舊的，不能算
    static var isKeyboard: Bool {
        guard let event = NSApp?.currentEvent else { return false }
        return isKeyboard(event.type, at: event.timestamp, now: ProcessInfo.processInfo.systemUptime)
    }

    static let keyboardMemory: TimeInterval = 0.6

    static func isKeyboard(_ type: NSEvent.EventType, at time: TimeInterval, now: TimeInterval) -> Bool {
        [.keyDown, .keyUp].contains(type) && now - time < keyboardMemory
    }

    /// 給會被鍵盤觸發的改變：滑鼠用這個動畫，鍵盤直接到位
    static func unlessKeyboard(_ animation: Animation) -> Animation? { isKeyboard ? nil : animation }
}

// MARK: - 換掉

/// 往哪個方向換。畫面更新時就要知道，所以放在參考型別裡，舊的那一份離開時讀到的也是最新的方向
final class SwapDirection {
    private(set) var sign: CGFloat = 0
    private var index: Int?

    /// 待播清單裡往後是 1、往前是 -1；換成另一份清單時不移動
    func follow(_ index: Int?) {
        defer { self.index = index }
        guard let index, let old = self.index, old != index else { return }
        sign = abs(index - old) == 1 ? CGFloat(index - old) : 0
    }

    static let distance: CGFloat = 6

    /// 進來的從要去的那一側來，離開的往另一側去。「減少動態效果」時只淡不移動
    static func offset(_ progress: CGFloat, sign: CGFloat, side: CGFloat, reduceMotion: Bool) -> CGFloat {
        reduceMotion ? 0 : sign * side * distance * (1 - progress)
    }
}

/// 一份內容進來或離開的樣子。progress 從 0 到 1，visible 是哪一段在淡
private struct SwapFade: ViewModifier, Animatable {
    var progress: CGFloat
    let visible: ClosedRange<CGFloat>
    var direction: SwapDirection?
    /// 離開的往另一邊走
    var side: CGFloat = 0
    /// 大於 1 時一開始就淡得快，尾巴拖長
    var falloff: CGFloat = 1

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content
            .opacity(pow(MorphGeometry.ramp(progress, visible.lowerBound, visible.upperBound), falloff))
            .offset(x: SwapDirection.offset(progress, sign: direction?.sign ?? 0, side: side,
                                            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
    }
}

extension AnyTransition {
    /// 換成另一份：舊的先走，新的再來
    static func swap(_ direction: SwapDirection? = nil) -> AnyTransition {
        .asymmetric(insertion: fade(0.4...1, direction, side: 1), removal: fade(0.6...1, direction, side: -1))
    }

    /// 一列出現或離開。放在會動的容器裡，旁邊的列同時讓開或補上：位置讓出來才淡入；離開的邊淡邊讓位置合起來，
    /// 用 `Motion.collapse` 時大約 0.12 秒淡完。更快的話只看得到列一下子不見，然後一塊空白在縮
    static var row: AnyTransition { .asymmetric(insertion: fade(0.4...1), removal: fade(0.4...1, falloff: 2)) }

    /// 新的圖蓋在舊的上面淡入，舊的等它差不多蓋滿才走，中途不會透出底色
    fileprivate static var cover: AnyTransition { .asymmetric(insertion: fade(0...1), removal: fade(0...0.4)) }

    private static func fade(_ visible: ClosedRange<CGFloat>, _ direction: SwapDirection? = nil, side: CGFloat = 0, falloff: CGFloat = 1) -> AnyTransition {
        .modifier(active: SwapFade(progress: 0, visible: visible, direction: direction, side: side, falloff: falloff),
                  identity: SwapFade(progress: 1, visible: visible, direction: direction, side: side, falloff: falloff))
    }
}

extension View {
    /// key 換了就是另一份內容，用淡入淡出換過去；鍵盤造成的直接換
    func swaps<Key: Hashable>(on key: Key, direction: SwapDirection? = nil, alignment: Alignment = .center) -> some View {
        SwapOnChange(content: self, key: key, direction: direction, alignment: alignment)
    }

    /// 數字用滾動的方式換。第一次出現不動。只給單獨的數字與很短的標籤：
    /// 句子裡的數字一滾，後面沒變的字也會跟著模糊，句子用 `rewords(on:)`
    func rollsNumber<Value: Equatable>(_ value: Value) -> some View {
        contentTransition(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .opacity : .numericText())
            .animation(Motion.unlessKeyboard(Motion.swap), value: value)
    }
}

extension View {
    /// 句子裡只有幾個字變了：原地淡過去，沒變的字看起來沒動
    func rewords<Value: Equatable>(on value: Value) -> some View {
        // 等寬數字：後面的字不會因為數字寬窄不同而移動
        monospacedDigit().contentTransition(.opacity).animation(Motion.unlessKeyboard(Motion.swap), value: value)
    }
}

/// 內容存成值，不用 ViewModifier 的 content：那個會跟著更新，正在離開的那一份會變成新的字
private struct SwapOnChange<Content: View, Key: Hashable>: View {
    let content: Content
    let key: Key
    let direction: SwapDirection?
    let alignment: Alignment

    var body: some View {
        // 換掉的那一刻兩份都在，疊在一起，不會互相擠開
        ZStack(alignment: alignment) {
            content
                .id(key)
                .transition(.swap(direction))
        }
        .animation(Motion.unlessKeyboard(Motion.swap), value: key)
    }
}

// MARK: - 清單少了幾列

/// 處理掉幾列時收合，其他列補上。同步或重新掃描一次換掉幾百列，直接到位。
/// 列數不變（排序）與打字篩選都不算：給它的是沒篩選過的總數
final class RowChange {
    static let limit = 20
    private var count: Int?
    private var list: AnyHashable?
    private var animation: Animation?

    /// 換到另一份清單（分段選擇）時列數也會變，不算
    func animation(for count: Int, in list: AnyHashable) -> Animation? {
        guard count != self.count || list != self.list else { return animation }
        defer { (self.count, self.list) = (count, list) }
        guard let old = self.count, list == self.list, abs(count - old) <= Self.limit else {
            animation = nil
            return nil
        }
        animation = Motion.moving(count < old ? Motion.collapse : Motion.reveal)
        return animation
    }
}

private struct CollapseRows: ViewModifier {
    let total: Int
    let list: AnyHashable
    @State private var change = RowChange()

    func body(content: Content) -> some View { content.animation(change.animation(for: total, in: list), value: total) }
}

extension View {
    /// total 少了幾列時，離開的列先淡掉、下面的補上。列要加 `.transition(.row)`。list 是現在顯示哪一份清單
    func collapsesRows<List: Hashable>(total: Int, in list: List) -> some View {
        modifier(CollapseRows(total: total, list: AnyHashable(list)))
    }
}

// MARK: - 系統列表多了一列

/// 哪幾列是剛加進來的。系統的 `List` 插入一列時，字一開始就全部畫出來，疊在還沒讓開的下一列上面，
/// 也不理會 `.transition`，所以新的列要自己等位置讓出來才淡入。放在 `@State`，畫面更新時就要知道
final class RowArrivals<ID: Hashable> {
    private static var memory: TimeInterval { 0.5 }
    private var known: Set<ID>?
    private var arrived = [ID: TimeInterval]()

    /// 第一次出現、一次換掉一整批、鍵盤造成的都不算
    func follow(_ ids: [ID], animates: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let new = Set(ids)
        defer { known = new }
        guard let known, new != known else { return }
        let added = new.subtracting(known)
        arrived = animates && added.count <= RowChange.limit ? Dictionary(uniqueKeysWithValues: added.map { ($0, now) }) : [:]
    }

    func isNew(_ id: ID, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        arrived[id].map { now - $0 < Self.memory } ?? false
    }
}

private struct ArrivingRow: ViewModifier {
    @State private var isShown: Bool

    init(isNew: Bool) { _isShown = State(initialValue: !isNew) }

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
            .onAppear {
                guard !isShown else { return }
                withAnimation(Motion.arrive) { isShown = true }
            }
    }
}

extension View {
    /// 給系統 `List` 裡會一列一列加進來的項目：剛加的等位置讓出來才淡入
    func arrives(_ isNew: Bool) -> some View { modifier(ArrivingRow(isNew: isNew)) }
}

// MARK: - 整塊內容換掉

extension View {
    /// 這一塊的內容換成另一批時淡入。舊的立刻讓開，新的從六成開始：從全透明開始的話，第一格是一片空白，像閃了一下。
    /// 只動外層的透明度，裡面有幾千列也一樣快，也不會讓列跟著移動。第一次出現不動
    func fadesIn<Key: Equatable>(on key: Key, evenFromKeyboard: Bool = false) -> some View {
        modifier(FadeOnChange(key: key, start: evenFromKeyboard || !Motion.isKeyboard ? 0.6 : 1))
    }

    /// 出現時自己淡入：空狀態、晚一點才到的結果。鍵盤造成的直接出現
    func fadesInOnAppear() -> some View { modifier(FadeOnAppear()) }

    /// 頁面中間的空狀態
    func emptyState() -> some View { emptyInk().frame(maxWidth: .infinity).fadesInOnAppear() }
}

/// 用狀態驅動。之前用 keyframeAnimator，換頁時有效，分段選擇底下的內容卻一格都沒淡（數值有跑，原因沒查到）。
/// 改這裡時要拍下來量亮度，看程式與數值都看不出來
private struct FadeOnChange<Key: Equatable>: ViewModifier {
    let key: Key
    let start: Double
    @State private var settled: Key

    init(key: Key, start: Double) {
        self.key = key
        self.start = start
        _settled = State(initialValue: key)
    }

    func body(content: Content) -> some View {
        let isSettled = settled == key
        content
            // 換掉的那一刻直接變淡，接著才淡入。動畫只給透明度，裡面的列不會跟著算
            .animation(isSettled ? Motion.content : nil) { $0.opacity(isSettled ? 1 : start) }
            .onChange(of: key) { settled = key }
    }
}

private struct FadeOnAppear: ViewModifier {
    @State private var isShown = Motion.isKeyboard

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
            .animation(Motion.content, value: isShown)
            .onAppear { isShown = true }
    }
}

/// 一疊圖裡新的在上面。換圖時才加一
private struct CoverLayer: ViewModifier {
    let order: Int

    func body(content: Content) -> some View { content.zIndex(Double(order)).transition(.cover) }
}

extension View {
    /// 換圖時新的蓋上來，見 `AnyTransition.cover`
    func coverLayer(_ order: Int) -> some View { modifier(CoverLayer(order: order)) }
}

// MARK: - 晚一點才出現

/// 超過一段時間才算數：很快就好的事不閃一下轉圈
@Observable
final class LateFlag {
    static let spinnerDelay: TimeInterval = 0.2

    private(set) var isOn = false
    @ObservationIgnored private let delay: TimeInterval
    @ObservationIgnored private var waiting: Task<Void, Never>?

    init(delay: TimeInterval = LateFlag.spinnerDelay) { self.delay = delay }

    func update(_ value: Bool) {
        waiting?.cancel()
        waiting = nil
        guard value else {
            if isOn { isOn = false }
            return
        }
        guard !isOn else { return }
        waiting = Task { @MainActor [weak self, delay] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.isOn = true
        }
    }
}

/// 封面上的轉圈，等了 0.2 秒還沒載入好才淡入
struct LateSpinner: View {
    let isLoading: Bool
    let isOnCover: Bool
    @State private var flag = LateFlag()

    init(isLoading: Bool, isOnCover: Bool = true) {
        self.isOnCover = isOnCover
        #if DEBUG
        self.isLoading = isLoading || DebugFlags.shared.isLoading
        #else
        self.isLoading = isLoading
        #endif
    }

    var body: some View {
        ZStack {
            if flag.isOn {
                // 封面可能很花，先壓暗一點才看得到
                ZStack {
                    if isOnCover {
                        Rectangle().fill(.black.opacity(0.4))
                        ProgressView().controlSize(.small).environment(\.colorScheme, .dark)
                    }
                    else { ProgressView().controlSize(.small) }
                }
                .transition(.opacity)
            }
        }
        .animation(Motion.hover, value: flag.isOn)
        .onChange(of: isLoading, initial: true) { flag.update(isLoading) }
    }
}

/// 網路上的圖，一定比列晚到：疊在佔位圖上面淡入，捲動中直接出現
struct LateRemoteImage: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url, transaction: Transaction(animation: Motion.content)) { phase in
            if let image = phase.image { image.resizable().scaledToFill().transition(.opacity) }
        }
        .transaction { if ScrollActivity.isScrolling { $0.animation = nil } }
    }
}

/// 佔位圖上的圖示：圖很快就到的話只看到素色的底，不會先閃一下圖示。確定沒有圖的不用等，一開始就畫
struct LateSymbol<Symbol: View>: View {
    static var delay: TimeInterval { 0.2 }

    let waits: Bool
    @ViewBuilder let symbol: Symbol
    @State private var isLate = false

    var body: some View {
        ZStack {
            if isLate || !waits { symbol.transition(.opacity) }
        }
        .task {
            try? await Task.sleep(for: .seconds(Self.delay))
            guard !Task.isCancelled else { return }
            withAnimation(ScrollActivity.isScrolling ? nil : Motion.content) { isLate = true }
        }
    }
}

// MARK: - 捲動

/// 正在捲動時，跟著捲進來的東西直接是最後的樣子
enum ScrollActivity {
    private static var last = -TimeInterval.infinity
    private static var isWatching = false
    private static let quiet: TimeInterval = 0.15

    /// 第一個視窗出現時開始看
    static func watch() {
        guard !isWatching else { return }
        isWatching = true
        NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            last = event.timestamp
            return event
        }
        // 拖捲軸沒有滾輪事件
        for name in [NSScrollView.didLiveScrollNotification, NSScrollView.didEndLiveScrollNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                last = ProcessInfo.processInfo.systemUptime
            }
        }
    }

    static var isScrolling: Bool { ProcessInfo.processInfo.systemUptime - last < quiet }
}

// MARK: - 加入待播

/// 剛加了幾首到待播清單，待播鍵上短暫顯示「+n」。接著又加的合在一起算
@Observable
final class QueueAdditions {
    static let stay: TimeInterval = 1.2

    /// nil 是沒有東西要顯示
    private(set) var count: Int?
    /// 每加一次就換，按鍵跟著脹一下
    private(set) var stamp = 0
    @ObservationIgnored private let stay: TimeInterval
    @ObservationIgnored private var leaving: Task<Void, Never>?
    @ObservationIgnored var announce: (Int) -> Void = { count in
        AccessibilityNotification.Announcement(String(localized: "已加入 \(count) 首到待播清單")).post()
    }

    init(stay: TimeInterval = QueueAdditions.stay) { self.stay = stay }

    /// 按鍵只有 28 點寬
    var text: String? { count.map { $0 > 999 ? "999+" : "+\($0)" } }

    func add(_ added: Int) {
        guard added > 0 else { return }
        count = (count ?? 0) + added
        stamp += 1
        announce(added)
        leaving?.cancel()
        leaving = Task { @MainActor [weak self, stay] in
            try? await Task.sleep(for: .seconds(stay))
            guard !Task.isCancelled else { return }
            self?.count = nil
        }
    }
}
