//
//  QueueView.swift
//  LosslessCompanion
//
//  待播清單分成已播放、正在播放、接下來。打開時第一列就是正在播放的歌，已播放的在上面，往上捲才看得到。
//  接下來的歌可以拖曳排序：放開才真的改動佇列，引擎才不會每移動一格就重排一次。
//  換歌時清單往上捲，光從播完的那一列移到新的歌；位置怎麼算在 QueueLayout，底色在 Flashlight。
//

import AppKit
import SwiftUI

struct QueueView: View {
    @EnvironmentObject private var player: PlaybackCoordinator
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: NavigationModel
    /// 畫面上的佇列。實際的佇列一變就跟上，換的時候才決定要怎麼移過去
    @State private var shown = QueueSnapshot()
    @State private var light = RowLight()
    @State private var position = ScrollPosition(edge: .top)
    /// 捲到哪裡，以幾列為單位，不必每捲一點就重算
    @State private var top: CGFloat = 0
    @State private var viewport: CGFloat = 0
    /// 清單現在捲到哪裡、有多長。每一格都在變，改了不必重畫
    @State private var scroll = ScrollState()
    /// 清單自己捲了多遠、底色被列帶走多遠，見 Travel
    @State private var travel: CGFloat = 0
    @State private var lightTravel: CGFloat = 0
    /// 正在走的這一段有多遠，走完就歸零
    @State private var reach: CGFloat = 0
    /// 換了幾首歌、整份換掉幾次，標題與清單依它閃一下
    @State private var songChanges = 0
    @State private var replacements = 0
    @GestureState(resetTransaction: Transaction(animation: QueueMotion.settle)) private var drag: QueueDrag?
    /// 放開之後還在回到格子裡的那一列，留在最上面
    @State private var settling: Int?
    /// 剛清掉的歌，短時間內可以放回去
    @State private var cleared = [QueueItem]()

    private static let undoTime = Duration.seconds(8)
    private static let margin: CGFloat = 8

    var body: some View {
        let sections = shown.sections
        VStack(alignment: .leading, spacing: 0) {
            QueueHeader(upcoming: sections.upcoming.count, cleared: cleared.count, onClear: clearUpcoming, onUndo: undoClear)
                .task(id: cleared.map(\.id)) {
                    guard !cleared.isEmpty else { return }
                    do { try await Task.sleep(for: Self.undoTime) } catch { return }
                    cleared = []
                }

            if shown.items.isEmpty {
                ContentUnavailableView("目前沒有歌曲", systemImage: "list.bullet")
                    .emptyInk()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            else {
                list
            }
        }
        // 已經換成別的歌，再把清掉的接上去就接錯地方了
        .onChange(of: player.currentItem?.id) { cleared = [] }
        .onChange(of: LiveQueue(items: player.queue, current: player.currentIndex), initial: true) { sync() }
        // 收起來的時候不跟，打開時直接是最新的
        .onChange(of: navigation.showsQueue) { sync(jumps: true) }
    }

    // MARK: 跟上佇列

    private func layout(of queue: QueueSnapshot) -> QueueLayout { QueueLayout(sections: queue.sections, viewport: viewport) }

    /// 只改畫面，不碰佇列
    private func sync(editing time: TimeInterval = QueueMotion.edit, jumps: Bool = false) {
        guard navigation.showsQueue, !shown.shows(player.queue, current: player.currentIndex) else { return }
        #if DEBUG
        let began = CACurrentMediaTime()
        defer { DebugControl.shared.log(String(format: "queue sync %.1f ms, body %d", (CACurrentMediaTime() - began) * 1000, QueueRow.debugBodies)) }
        #endif
        let old = layout(of: shown), next = shown.updated(to: player.queue, current: player.currentIndex), layout = layout(of: next)
        let frame = next.current.map { CGRect(x: 0, y: layout.y(ofRow: $0), width: light.width, height: QueueLayout.rowHeight) }
        // 清單變短，現在捲到的地方已經不在清單裡
        let overflow = scroll.top - max(0, layout.height - viewport)
        var change = QueueChange(from: shown, to: next, viewport: viewport)
        if jumps || change == .edit && overflow > viewport / 2 { change = .replaced }
        switch change {
        case .song:
            songChanges += 1
            move(to: layout.currentTop, QueueMotion.song)
            if light.canSlide, let from = shown.current, let frame {
                // 底色在清單上走的路，比清單快一點，先到新的那一列
                withAnimation(QueueMotion.light) { lightTravel -= frame.minY - old.y(ofRow: from) }
            }
            light.move(to: frame, .slide)
            withAnimation(QueueMotion.song) { shown = next }
        case .edit:
            let shift = old.shift(of: shown, to: next, in: layout, from: scroll.top)
            var transaction = Transaction(animation: .spring(duration: time, bounce: 0))
            transaction.fadesTogether = time != QueueMotion.edit
            if shift != 0 {
                // 上面看不到的列變了：捲動位置跟著挪，看得到的都留在原地
                transaction.animation = nil
                position.scrollTo(y: max(0, scroll.top + shift))
            }
            else if overflow > 0 { move(to: scroll.top - overflow, .spring(duration: time, bounce: 0)) }
            if let from = shown.current, let to = next.current, shift == 0 {
                withTransaction(transaction) { lightTravel -= layout.y(ofRow: to) - old.y(ofRow: from) }
            }
            withTransaction(transaction) { shown = next }
            light.move(to: frame, .carry)
        case .replaced:
            if !shown.items.isEmpty, !jumps { replacements += 1 }
            shown = next
            // 一次就畫在新的位置，不先在舊的位置畫一輪
            top = QueueLayout.snapped(layout.currentTop)
            showCurrent()
            light.move(to: frame, .jump)
        }
    }

    /// 捲過去。清單馬上到位，看到的路程由 Travel 走
    private func move(to top: CGFloat, _ animation: Animation) {
        let distance = top - scroll.top
        if abs(distance) > QueueLayout.slack { reach = max(reach, abs(distance)) }
        withAnimation(Motion.moving(animation)) { travel += distance } completion: { if reach != 0 { reach = 0 } }
        self.top = QueueLayout.snapped(top)
        withTransaction(Transaction(animation: nil)) { position.scrollTo(y: top) }
    }

    private func showCurrent() {
        #if DEBUG
        // 說明文件的圖片要拍到已播放那一段
        if ProcessInfo.processInfo.environment["LC_PREVIEW_QUEUE_TOP"] != nil { return }
        #endif
        position.scrollTo(y: layout(of: shown).currentTop)
        // 剛出現時版面還沒排好，那時候捲不過去，排好再捲一次
        DispatchQueue.main.async { position.scrollTo(y: layout(of: shown).currentTop) }
    }

    /// 清除不先問，做錯了可以放回去。停止播放時整份佇列都沒了，沒有地方可以接，就不提供。
    /// 列和標題列的底色一起收、一起回來
    private func clearUpcoming() {
        let removed = shown.sections.upcoming.map { shown.items[$0] }
        player.clearUpcoming()
        cleared = player.status == .idle ? [] : removed
        sync(editing: QueueMotion.clear)
    }

    private func undoClear() {
        if player.status != .idle { player.enqueue(cleared) }
        cleared = []
        sync(editing: QueueMotion.undo)
    }

    /// 這一列現在排第幾。畫面和佇列差了一步時不做，不能動到別首歌
    private func perform(_ serial: Int, _ action: (Int) -> Void) {
        guard shown.shows(player.queue, current: player.currentIndex), let index = shown.serials.firstIndex(of: serial) else { return }
        action(index)
    }

    // MARK: 清單

    private var list: some View {
        GeometryReader { geometry in
            let layout = layout(of: shown), width = max(0, geometry.size.width - Self.margin * 2)
            ScrollView {
                // 變長要馬上夠長，才捲得到新的歌；變短跟著列一起收，捲在下面時才不會跳
                Color.clear
                    .frame(width: width, height: layout.height)
                    .transaction(value: layout.height) { [height = scroll.height] in
                        if layout.height > height { $0.animation = nil }
                    }
                    .onChange(of: layout.height, initial: true) { scroll.height = layout.height }
                    .overlay(alignment: .topLeading) {
                        ZStack(alignment: .topLeading) {
                            RowLightField(light: light, look: .queue).modifier(Travel(total: lightTravel))
                            ForEach(layout.elements(from: top, serials: shown.serials, reach: reach)) { element in
                                switch element {
                                case .heading(let heading):
                                    QueueHeading(title: title(of: heading), songChanges: songChanges, waits: reach > 0)
                                        .modifier(Placed(y: layout.y(of: heading)))
                                case .row(let index, let serial):
                                    row(index, serial: serial, layout: layout)
                                }
                            }
                        }
                        .modifier(Travel(total: travel))
                    }
                .padding(.horizontal, Self.margin)
            }
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self, of: \.contentOffset.y) { _, new in scroll.top = new }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                QueueLayout.snapped(geometry.contentOffset.y)
            } action: { _, new in
                withTransaction(Transaction(animation: nil)) { top = new }
            }
            .sensoryFeedback(.alignment, trigger: dropTarget) { old, new in old != nil && new != nil }
            .keyframeAnimator(initialValue: 1.0, trigger: replacements) { view, opacity in
                view.opacity(opacity)
            } keyframes: { _ in
                MoveKeyframe(0)
                CubicKeyframe(1, duration: 0.18)
            }
            .onAppear(perform: showCurrent)
            .onChange(of: width, initial: true) { light.resize(to: width) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0 }
    }

    private func title(of heading: QueueLayout.Heading) -> String {
        switch heading {
        case .played: String(localized: "已播放")
        case .current: String(localized: "正在播放")
        case .upcoming: String(localized: "接下來")
        }
    }

    private func row(_ index: Int, serial: Int, layout: QueueLayout) -> some View {
        let item = shown.items[index], isCurrent = index == shown.current
        let isDragged = drag?.serial == serial
        let y = layout.y(ofRow: index)
        return QueueRow(item: item, isCurrent: isCurrent, isPlaying: isCurrent && player.status == .playing && navigation.showsQueue,
                        isFavorite: model.isFavorite(item), isDragging: drag != nil) { hover(serial, $0) } onRemove: {
            perform(serial, player.remove)
        } onPlay: {
            perform(serial, player.jump)
        } onArtwork: {
            if serial == shown.currentSerial { player.togglePause() }
            else { perform(serial, player.jump) }
        }
        // 捲動、換歌與拖曳時整份清單會重算好幾次，內容沒變的列不必跟著重畫
        .equatable()
        .background {
            if isDragged {
                RoundedRectangle(cornerRadius: Theme.selectionRadius, style: .continuous)
                    .fill(Theme.lifted)
                    .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
                    .transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(QueueMotion.land)))
            }
        }
        // 歌名變粗、播放動畫出現都在列裡面，跟著整列一起走
        .geometryGroup()
        .opacity(index < layout.sections.played.upperBound ? 0.7 : 1)
        .modifier(Placed(y: y + dragOffset(of: index, serial: serial), shifts: drag != nil && !isDragged))
        .zIndex(isDragged ? 2 : settling == serial ? 1 : 0)
        .pointerStyle(isDragged ? .grabActive : nil)
        .gesture(reorderGesture(serial), isEnabled: layout.sections.upcoming.contains(index))
        .transition(QueueRowTransition())
    }

    /// 正在播放的那一列已經有底色了
    private func hover(_ serial: Int, _ isHovering: Bool) {
        guard isHovering, serial != shown.currentSerial, let index = shown.serials.firstIndex(of: serial) else { return light.endHover(serial) }
        light.hover(serial, at: CGRect(x: 0, y: layout(of: shown).y(ofRow: index), width: light.width, height: QueueLayout.rowHeight))
    }

    // MARK: 拖曳

    private var dragIndex: Int? { drag.flatMap { drag in shown.serials.firstIndex(of: drag.serial) } }

    /// 拖曳時每越過一列，觸控板給一下
    private var dropTarget: Int? { drag.flatMap { drag in dragIndex.flatMap { dropIndex(from: $0, offset: drag.offset) } } }

    private func dropIndex(from index: Int, offset: CGFloat) -> Int? {
        let sections = shown.sections
        guard sections.upcoming.contains(index) else { return nil }
        return sections.dropIndex(from: index, offset: offset, rowHeight: QueueLayout.rowHeight)
    }

    private func dragOffset(of index: Int, serial: Int) -> CGFloat {
        guard let drag, let source = dragIndex, let target = dropTarget else { return 0 }
        if serial == drag.serial { return drag.offset }
        return CGFloat(QueueSections.shift(of: index, draggingFrom: source, to: target)) * QueueLayout.rowHeight
    }

    private func reorderGesture(_ serial: Int) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .updating($drag) { value, state, _ in
                state = QueueDrag(serial: serial, offset: value.translation.height)
            }
            .onEnded { value in
                settling = serial
                perform(serial) { index in
                    guard let target = dropIndex(from: index, offset: value.translation.height) else { return }
                    player.moveUpcoming(from: index, to: target)
                }
                let next = shown.updated(to: player.queue, current: player.currentIndex)
                // 其他列已經讓到新的位置，只有這一列從放開的地方回到格子裡
                withAnimation(Motion.moving(QueueMotion.settle)) { shown = next } completion: {
                    if settling == serial { settling = nil }
                }
            }
    }
}

enum QueueMotion {
    /// 換歌：清單捲上去，比底色慢一點，光先到新的那一列
    static let song = Animation.spring(duration: 0.42, bounce: 0)
    static let light = Animation.spring(duration: LightMotion.pill, bounce: 0)
    /// 放開拖曳的歌
    static let settle = Animation.spring(duration: 0.26, bounce: 0)
    /// 拿起來的底色等那一列落定才淡，不然底下那一列的字會透出來
    static let land = Animation.easeOut(duration: 0.14).delay(0.16)
    /// 走的那一列，與新加入的那一列
    static let leave = Animation.easeOut(duration: 0.08)
    static let enter = Animation.easeOut(duration: 0.14).delay(0.06)
    /// 移除與加入，其他列補上或讓開
    static let edit = 0.18
    /// 和標題列的底色展開、收回一樣長
    static let clear = 0.28
    static let undo = 0.22
}

private final class ScrollState {
    var top: CGFloat = 0
    var height: CGFloat = 0
}

/// 清單自己捲過去的路程。清單一次捲到位，內容先退回原來的地方再走過去：和每一列的移動用同一條彈簧，
/// 標題才會留在原地，走到一半又換一首也從現在的地方接下去
private struct Travel: GeometryEffect {
    let total: CGFloat
    private var travelled: CGFloat

    init(total: CGFloat) {
        self.total = total
        travelled = total
    }

    /// 只有這個數值在動。用 .offset 的話，它自己也會再做一次動畫，兩個疊在一起就抵消了
    var animatableData: CGFloat {
        get { travelled }
        set { travelled = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 0, y: total - travelled))
    }
}

private extension Transaction {
    /// 清除與復原：整批列和標題列的底色一起收、一起回來
    @Entry var fadesTogether = false
}

/// 一兩列的進出：走的先淡掉，新的等其他列讓開才出現，字才不會疊在一起
private struct QueueRowTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.transaction { transaction in
            guard transaction.animation != nil, !transaction.fadesTogether else { return }
            transaction.animation = phase == .didDisappear ? QueueMotion.leave : QueueMotion.enter
        } body: { $0.opacity(phase.isIdentity ? 1 : 0) }
    }
}

private struct LiveQueue: Equatable {
    let items: [QueueItem]
    let current: Int?
}

private struct QueueDrag: Equatable {
    let serial: Int
    let offset: CGFloat
}

/// 一列的位置。「減少動態效果」時直接到位；拖曳時其他列讓開用比較短的動畫
private struct Placed: ViewModifier {
    let y: CGFloat
    var shifts = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .offset(y: y)
            .transaction(value: y) { transaction in
                if reduceMotion { transaction.animation = nil }
                else if shifts { transaction.animation = Motion.hover }
            }
    }
}

/// 換歌時標題留在原地，歌從它們底下經過：先讓開，歌過去了再回來，字才不會疊在一起
private struct QueueHeading: View {
    let title: String
    let songChanges: Int
    /// 一次跳過好幾首，經過的歌比較多，晚一點再回來
    let waits: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.secondaryInk)
            .padding(.horizontal, 8)
            .padding(.bottom, 2)
            .frame(height: QueueLayout.headingHeight, alignment: .bottomLeading)
            .keyframeAnimator(initialValue: 1.0, trigger: reduceMotion ? 0 : songChanges) { view, opacity in
                view.opacity(opacity)
            } keyframes: { _ in
                LinearKeyframe(0, duration: 0.06)
                LinearKeyframe(0, duration: waits ? 0.3 : 0.14)
                CubicKeyframe(1, duration: 0.18)
            }
            .accessibilityAddTraits(.isHeader)
    }
}

private struct QueueRow: View, Equatable {
    let item: QueueItem
    let isCurrent: Bool
    let isPlaying: Bool
    let isFavorite: Bool
    /// 有一列正在被拖曳，其他列不要跟著亮
    let isDragging: Bool
    /// 滑過的底色整份清單共用一塊，由清單畫
    let onHover: (Bool) -> Void
    let onRemove: () -> Void
    let onPlay: () -> Void
    let onArtwork: () -> Void

    @State private var isHovering = false

    /// 動作只認歌的號碼，舊的也照樣做得對，不必比較
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.isCurrent == rhs.isCurrent && lhs.isPlaying == rhs.isPlaying && lhs.isFavorite == rhs.isFavorite
            && lhs.isDragging == rhs.isDragging
    }

    private var showsHover: Bool { isHovering && !isDragging }

    #if DEBUG
    static var debugBodies = 0
    #endif

    var body: some View {
        #if DEBUG
        let _ = Self.debugBodies += 1
        #endif
        HStack(spacing: 9) {
            TrackArtworkButton(source: item.artworkSource, side: 36, title: item.title, isCurrent: isCurrent,
                               isPlaying: isPlaying, isHovering: showsHover, action: onArtwork)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(item.artist)
                    .font(.system(size: 12))
                    .foregroundStyle(isCurrent ? Theme.selectedSecondaryInk : Theme.secondaryInk)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            trailing
        }
        .padding(.horizontal, 8)
        .frame(height: 48)
        .contentShape(Rectangle())
        .tracksHover($isHovering)
        .onChange(of: showsHover) { onHover(showsHover) }
        .onTapGesture(count: 2, perform: onPlay)
        .contextMenu { QueueRowMenu(item: item, onRemove: isCurrent ? nil : onRemove) }
    }

    /// 滑過時換成移除鍵。兩者疊在同一個位置，歌名的寬度不會跟著變
    private var trailing: some View {
        // 正在播放的歌不能移除
        let showsRemove = showsHover && !isCurrent
        return HStack(spacing: 6) {
            if isFavorite { FavoriteStar() }
            // 本地是常態，只標出串流，列表才不會滿是重複的標籤
            if item.route != .local { RouteChip(route: item.route, isSelected: isCurrent) }
        }
        .frame(minWidth: 24, alignment: .trailing)
        .opacity(showsRemove ? 0 : 1)
        .overlay(alignment: .trailing) {
            if showsRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.secondaryInk)
                }
                .buttonStyle(IconButtonStyle(side: 24))
                .padding(-2)
                .help("從待播清單移除")
                .accessibilityLabel("從待播清單移除")
            }
        }
    }
}

/// 打開選單時才去找檔案在哪裡
private struct QueueRowMenu: View {
    let item: QueueItem
    let onRemove: (() -> Void)?

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: NavigationModel

    var body: some View {
        if let album = model.localAlbum(for: item) {
            Button("前往本地音檔") {
                navigation.showsPlayer = false
                navigation.open(.album(album))
            }
            if let file = album.tracks.first(where: { $0.path == item.local?.path }) ?? item.local {
                Button("在 Finder 中顯示") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
            }
        }
        QueuePairingItem(item: item)
        if let onRemove {
            Divider()
            Button("從待播清單移除", action: onRemove)
        }
    }
}
