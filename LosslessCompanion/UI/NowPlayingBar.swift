//
//  NowPlayingBar.swift
//  LosslessCompanion
//
//  視窗頂端的播放列：左邊傳輸鍵、中間顯示目前歌曲與訊號資訊、右邊音量與待播清單。
//  系統工具列的高度放不下三行資訊，所以自己排，版面對應 Apple Music 的 LCD。
//

import SwiftUI

struct NowPlayingBar: View {
    @Binding var showsQueue: Bool
    /// 側欄收起時，左邊要讓開視窗按鈕
    var detail: DetailEdges?
    /// 有值時在傳輸鍵左邊放側欄按鈕。全螢幕時系統的側欄按鈕在另一個工具列視窗裡，會疊在傳輸鍵上
    var showsSidebar: Binding<Bool>?

    private static let height: CGFloat = 96

    var body: some View {
        NowPlayingBarLayout(gap: 18) {
            HStack(spacing: 12) {
                if let showsSidebar {
                    BarToggleButton(isOn: showsSidebar, symbol: "sidebar.left", title: showsSidebar.wrappedValue ? "隱藏側邊欄" : "顯示側邊欄",
                                    shortcut: "⌃⌘S", marksOn: false)
                }
                TransportControls()
            }
            NowPlayingDisplay()
            HStack(spacing: 14) {
                SignalStatus()
                VolumeControl()
                QueueToggleButton(showsQueue: $showsQueue, additions: AppModel.shared.queueAdditions)
            }
        }
        .modifier(SignalGlide())
        // 兩端都是 28 點的圖示鍵，邊距一樣
        .padding(.leading, showsSidebar == nil ? 12 : 14)
        .padding(.trailing, 14)
        .frame(height: Self.height)
        // 控制項與它們之間都不拖動視窗，只留最上面一條。側欄收起時，視窗按鈕那一塊空白也還可以拖
        .holdsWindow(top: WindowDrag.stripHeight)
        .modifier(WindowButtonsInset(detail: detail))
    }
}

/// 右邊這一欄在視窗裡從哪裡開始、超出視窗多少。側欄滑動時每一格都在變，
/// 所以只讓用到的兩個小地方讀，整個視窗的內容不必每一格都重算一次
@Observable
final class DetailEdges {
    /// 側欄收起時，視窗按鈕與側欄按鈕會落在播放列左邊
    private static let windowButtons: CGFloat = 130

    private(set) var buttonsInset: CGFloat = 0
    private(set) var overflow: CGFloat = 0
    @ObservationIgnored var frame: ClosedRange<CGFloat> = windowButtons...windowButtons { didSet { update() } }
    @ObservationIgnored var windowWidth: CGFloat = .infinity { didSet { update() } }

    private func update() {
        let inset = max(0, Self.windowButtons - frame.lowerBound), extra = max(0, frame.upperBound - max(windowWidth, frame.lowerBound))
        if inset != buttonsInset { buttonsInset = inset }
        if extra != overflow { overflow = extra }
    }
}

private struct WindowButtonsInset: ViewModifier {
    let detail: DetailEdges?

    func body(content: Content) -> some View { content.padding(.leading, detail?.buttonsInset ?? 0) }
}

/// 播放列兩端的開關：左邊的側欄、右邊的待播清單。打開時圖示變深並留著底色，不只靠顏色分辨
private struct BarToggleButton: View {
    @Binding var isOn: Bool
    let symbol: String
    let title: LocalizedStringResource
    let shortcut: String
    /// 側欄平常就是開的，不用一直標出來
    var marksOn = true
    /// 暫時代替圖示的字，例如「+3」
    var note: String?
    /// 換了就脹一下
    var pulse = 0

    private var resting: Double { (isOn && marksOn) || note != nil ? 0.08 : 0 }

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            ZStack {
                if note == nil {
                    Image(systemName: symbol)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(isOn ? Theme.ink : Theme.secondaryInk)
                        .animation(Motion.unlessKeyboard(Motion.hover), value: isOn)
                        .transition(.swap())
                }
                else if let note {
                    Text(note)
                        .font(.system(size: note.count > 3 ? 9.5 : 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.ink)
                        .fixedSize()
                        .contentTransition(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .opacity : .numericText())
                        .transition(.swap())
                }
            }
            .animation(Motion.unlessKeyboard(Motion.swap), value: note)
            .modifier(Pulse(trigger: pulse))
        }
        .buttonStyle(IconButtonStyle(resting: resting))
        .barTip(title, shortcut: shortcut, resting: resting)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isOn && marksOn ? .isSelected : [])
    }
}

/// 待播清單的開關。加入歌曲時圖示換成「+n」一下，面板關著也知道加進去了
private struct QueueToggleButton: View {
    @Binding var showsQueue: Bool
    let additions: QueueAdditions

    var body: some View {
        BarToggleButton(isOn: $showsQueue, symbol: "list.bullet", title: "待播清單", shortcut: "⌥⌘U",
                        note: additions.text, pulse: additions.stamp)
    }
}

/// 脹一下就回來，沒有回彈。「減少動態效果」與鍵盤操作時不脹
private struct Pulse: ViewModifier {
    let trigger: Int

    func body(content: Content) -> some View {
        let peak = Motion.isKeyboard || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 1.16
        content.keyframeAnimator(initialValue: 1.0, trigger: trigger) { content, scale in
            content.scaleEffect(scale)
        } keyframes: { _ in
            CubicKeyframe(peak, duration: 0.1)
            CubicKeyframe(1, duration: 0.18)
        }
    }
}

/// 訊號摘要變寬變窄時，中央面板平順讓開，不跳一下。自己讀狀態，播放列其他部分不跟著重算
private struct SignalGlide: ViewModifier {
    @EnvironmentObject private var player: PlaybackCoordinator
    @EnvironmentObject private var model: AppModel

    private struct Key: Equatable {
        let route: PlaybackRoute?
        let quality, device: String
        let isWarning: Bool
        let isEmpty: Bool
    }

    func body(content: Content) -> some View {
        let item = player.currentItem
        content.animation(Motion.moving(Motion.swap),
                          value: Key(route: item?.route, quality: model.signalQuality, device: model.playingDeviceName,
                                     isWarning: model.isDeviceAttenuated || model.streamWarning != nil, isEmpty: item == nil))
    }
}

/// 播放列的版面：左右兩組各取自然寬度，中間的 LCD 盡量落在播放列正中央，
/// 與任一側相撞時就貼著那一側往另一邊讓開（至少留 `gap`）
private struct NowPlayingBarLayout: Layout {
    var gap: CGFloat
    private static let maxDisplayWidth: CGFloat = 1080

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 900, height: proposal.height ?? 96)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let left = subviews[0].sizeThatFits(.unspecified)
        let right = subviews[2].sizeThatFits(.unspecified)
        let space = max(0, bounds.width - left.width - right.width - gap * 2)
        let displayWidth = min(Self.maxDisplayWidth, space)

        let minX = left.width + gap
        let maxX = bounds.width - right.width - gap - displayWidth
        let centred = (bounds.width - displayWidth) / 2
        let displayX = min(max(centred, minX), max(minX, maxX))

        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(width: left.width, height: bounds.height))
        subviews[1].place(at: CGPoint(x: bounds.minX + displayX, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(width: displayWidth, height: bounds.height))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
                          proposal: ProposedViewSize(width: right.width, height: bounds.height))
    }
}

struct TransportControls: View {
    @EnvironmentObject private var player: PlaybackCoordinator

    private var isIdle: Bool { player.status == .idle }

    var body: some View {
        HStack(spacing: 2) {
            RepeatButton(side: 28, symbolSize: 13)

            Button {
                player.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 15))
            }
            .buttonStyle(IconButtonStyle(side: 32, nudge: -1.5))
            .accessibilityLabel("上一首")
            .disabled(isIdle)
            .barTip("上一首", shortcut: "⌘←")

            PlayPauseButton(side: 40, symbolSize: 22)

            Button {
                player.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 15))
            }
            .buttonStyle(IconButtonStyle(side: 32, nudge: 1.5))
            .accessibilityLabel("下一首")
            .disabled(!player.canGoNext)
            .barTip("下一首", shortcut: "⌘→")
        }
        .sharesHoverSurface()
    }
}

/// 播放列與播放頁共用。用滑鼠按時圖示換過去，空白鍵則直接換：一天按上百次的動作不能等動畫
struct PlayPauseButton: View {
    let side: CGFloat
    let symbolSize: CGFloat
    var weight = Font.Weight.regular
    var resting = 0.0
    var tipDistance = BarTip.barDistance

    @EnvironmentObject private var player: PlaybackCoordinator

    private var isPlaying: Bool { player.status == .playing }

    var body: some View {
        Button {
            withAnimation(Motion.moving(Motion.release)) { player.togglePause() }
        } label: {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: symbolSize, weight: weight))
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(IconButtonStyle(side: side, resting: resting))
        .accessibilityLabel(isPlaying ? "暫停" : "播放")
        .disabled(player.status == .idle || player.status == .preparing)
        .barTip(isPlaying ? "暫停" : "播放", shortcut: String(localized: "空白鍵"), distance: tipDistance, resting: resting)
    }
}

/// 重複模式。開著時留著底色，提示文字寫出目前是哪一種
struct RepeatButton: View {
    let side: CGFloat
    let symbolSize: CGFloat
    var tipDistance = BarTip.barDistance

    @EnvironmentObject private var player: PlaybackCoordinator

    private var isOn: Bool { player.repeatMode != .off }

    var body: some View {
        Button {
            withAnimation(Motion.moving(Motion.release)) { player.cycleRepeatMode() }
        } label: {
            Image(systemName: player.repeatMode.symbol)
                .font(.system(size: symbolSize))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(isOn ? Theme.ink : Theme.secondaryInk)
        }
        .buttonStyle(IconButtonStyle(side: side, resting: isOn ? 0.08 : 0))
        .accessibilityLabel("重複播放")
        .accessibilityValue(player.repeatMode.menuTitle)
        .barTip(verbatim: player.repeatMode.menuTitle, shortcut: "⌘R", distance: tipDistance, resting: isOn ? 0.08 : 0)
    }
}

struct NowPlayingDisplay: View {
    @EnvironmentObject private var player: PlaybackCoordinator
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: NavigationModel
    @Environment(\.coverFlight) private var flight
    @State private var width: CGFloat = 0
    @State private var isHovering = false
    @State private var direction = SwapDirection()

    private static let height = CoverFlight.barSide
    private static let radius = CoverFlight.barRadius
    /// 太窄時文字會被擠壞，VU 錶就不顯示
    private static let minimumWidthForVU: CGFloat = 600

    var body: some View {
        let _ = direction.follow(player.currentIndex)
        HStack(spacing: 0) {
            if let item = player.currentItem {
                ArtworkView(source: item.artworkSource, side: Self.height, radius: 0, crossfades: true)
                    .overlay {
                        CoverExpandHint()
                            .opacity(isHovering && player.status != .preparing ? 1 : 0)
                            .animation(Motion.hover, value: isHovering && player.status != .preparing)
                    }
                    .overlay { LateSpinner(isLoading: player.status == .preparing) }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { flight?.barFrame = $0 }
                    .hiddenInFlight()
                VStack(spacing: 5) {
                    HStack(spacing: 5) {
                        if model.isFavorite(item) { FavoriteStar(size: 10).transition(.opacity) }
                        Text(item.title)
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                    }
                    .animation(Motion.swap, value: model.isFavorite(item))
                    .swaps(on: item.title, direction: direction)
                    Text(subtitle(for: item))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryInk)
                        .lineLimit(1)
                        .swaps(on: subtitle(for: item), direction: direction)
                    PlaybackProgress()
                        .padding(.top, 3)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity)
                LCDVUSlot(isWideEnough: width >= Self.minimumWidthForVU)
            }
            else {
                VStack(spacing: 6) {
                    Image(systemName: "music.note")
                        .font(.system(size: 18))
                        .accessibilityHidden(true)
                        .foregroundStyle(Theme.tertiaryInk)
                    // 不是使用者自己停的，要說為什麼停，不能只剩一塊空白
                    if let message = player.message {
                        Text(message)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.secondaryInk)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity)
            }
        }
        .modifier(MeterGlide())
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(Theme.ink.opacity(0.055))
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .modifier(MachinedEdge(radius: Self.radius))
        .contentShape(Rectangle())
        .onHover {
            isHovering = $0
            if $0, let item = player.currentItem { flight?.prepare(item.artworkSource) }
        }
        .onChange(of: player.currentItem?.artworkSource) { flight?.change(to: player.currentItem?.artworkSource) }
        .onTapGesture(perform: openPlayer)
        .help(player.currentItem == nil ? "" : "打開播放視窗（⌘L）")
        .contextMenu { NowPlayingMenu() }
        .accessibilityAction(named: "打開播放視窗", openPlayer)
    }

    private func openPlayer() {
        guard let item = player.currentItem else { return }
        if let flight { flight.open(item.artworkSource, navigation) }
        else { navigation.showsPlayer = true }
    }

    private func subtitle(for item: QueueItem) -> String {
        if let message = player.message { return message }
        return [item.artist, item.album].filter { !$0.isEmpty }.joined(separator: " — ")
    }
}

/// 從選單打開或關掉 VU 錶時，旁邊的內容平順讓開
struct MeterGlide: ViewModifier {
    @EnvironmentObject private var settings: AppSettings

    func body(content: Content) -> some View { content.animation(Motion.moving(Motion.swap), value: settings.showsVUMeter) }
}

/// LCD 右側的 VU 錶。獨立成一個視圖，響度資料備妥時只有這裡重算。
/// 從頭到尾是同一組錶：換歌、等資料、本地與 Apple Music 之間切換時錶面都留在原地，只有指針在動
struct LCDVUSlot: View {
    var isWideEnough = true
    var scale: CGFloat = 1
    var trailingPadding: CGFloat = 12

    @EnvironmentObject private var player: PlaybackCoordinator
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var loudness = LoudnessStore.shared

    var body: some View {
        if isWideEnough, settings.showsVUMeter, let item = player.currentItem {
            let source = source(for: item)
            ZStack {
                if let source { StereoVUMeter(source: source, scale: scale, reference: settings.vuReference).transition(.opacity) }
                else if isLive(item), let silence = model.streamSilence { VUSilenceNote(silence: silence, scale: scale).transition(.opacity) }
            }
            .animation(Motion.unlessKeyboard(Motion.content), value: source != nil)
            .frame(width: StereoVUMeter.size.width * scale, height: StereoVUMeter.size.height * scale)
            .padding(.trailing, trailingPadding)
            .transition(.row)
        }
    }

    /// 不會有東西可以顯示就是 nil：沒有錄音權限收不到聲音，或檔案讀不出來
    private func source(for item: QueueItem) -> VUSource? {
        if isLive(item) { return model.streamSilence == nil ? .live : nil }
        guard item.route == .local, let path = item.local?.path, !loudness.hasFailed(path) else { return nil }
        return loudness.profile(for: path).map(VUSource.profile) ?? .waiting
    }

    private func isLive(_ item: QueueItem) -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["LC_PREVIEW_VULIVE"] != nil { return true }
        #endif
        return item.route == .appleMusic
    }
}

/// 收不到 Apple Music 的聲音時，在錶面的位置說明原因與解法
struct VUSilenceNote: View {
    let silence: StreamSilence
    var scale: CGFloat = 1

    /// 播放頁的位置比較大，字只大一點
    private var size: CGFloat { scale > 1.2 ? 12 : 10.5 }

    var body: some View {
        VStack(alignment: .leading, spacing: scale > 1.2 ? 4 : 0) {
            Text(silence.title)
                .font(.system(size: size + 0.5, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            Text(silence.advice)
                .font(.system(size: size))
                .foregroundStyle(Theme.secondaryInk)
                .lineLimit(2)
                .minimumScaleFactor(0.9)
                .fixedSize(horizontal: false, vertical: true)
            if let url = silence.settingsURL {
                Button("打開系統設定") { NSWorkspace.shared.open(url) }
                    .buttonStyle(QuietButtonStyle())
                    .font(.system(size: size, weight: .semibold))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(silence.advice)
    }
}

/// 正在播放的歌曲的右鍵選單，播放列與播放視窗共用
struct NowPlayingMenu: View {
    @EnvironmentObject private var player: PlaybackCoordinator
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: NavigationModel

    var body: some View {
        if let album = player.currentItem.flatMap(model.localAlbum(for:)) {
            Button("前往本地專輯") {
                navigation.showsPlayer = false
                navigation.open(.album(album))
            }
        }
        if let album = player.currentItem?.stream.flatMap({ model.musicAlbum(forTrackID: $0.trackID) })
            ?? player.currentItem?.local.flatMap(model.musicAlbum(for:)) {
            Button("前往 Apple Music 專輯") {
                navigation.showsPlayer = false
                navigation.open(.musicAlbum(album))
            }
        }
        if let item = player.currentItem { QueuePairingItem(item: item) }
        Divider()
        Toggle("顯示響度波形", isOn: $settings.showsWaveform)
        Toggle("顯示 VU 錶", isOn: $settings.showsVUMeter)
        Picker("VU 錶基準", selection: $settings.vuReference) {
            ForEach(VUReference.allChoices) { choice in
                Text(choice.title).tag(choice)
            }
        }
        .disabled(!settings.showsVUMeter)
    }
}

struct FavoriteStar: View {
    var size: CGFloat = 9

    var body: some View {
        Image(systemName: "star.fill")
            .font(.system(size: size))
            .foregroundStyle(Theme.secondaryInk)
            .accessibilityLabel("喜好項目")
            .help("喜好項目")
    }
}

/// 播放列右側、音量旁的訊號摘要：第一行是本地／串流與取樣規格，第二行是輸出裝置。
/// 點一下整塊展開成完整的訊號路徑
struct SignalStatus: View {
    @EnvironmentObject private var player: PlaybackCoordinator
    @EnvironmentObject private var model: AppModel

    static let radius: CGFloat = 8

    /// 警告圖示太小，滑過整塊都說明原因
    private func tip(for item: QueueItem) -> String {
        let warning = item.route == .appleMusic ? model.streamWarning : model.isDeviceAttenuated ? String(localized: "DAC 音量未達 100%") : nil
        return warning.map { String(localized: "訊號路徑：\($0)") } ?? String(localized: "訊號路徑")
    }

    var body: some View {
        if let item = player.currentItem {
            HStack(spacing: 10) {
                // 靠右邊長出去，不蓋住音量
                MorphButton(title: "訊號路徑", radius: Self.radius, edge: .trailing) {
                    SignalChip()
                } panel: {
                    SignalPathView()
                }
                .accessibilityValue("\(item.route == .local ? String(localized: "本地") : String(localized: "串流"))，\(model.signalQuality)，\(model.playingDeviceName)")
                .barTip(verbatim: tip(for: item), radius: Self.radius)
                Rectangle()
                    .fill(Theme.ink.opacity(0.14))
                    .frame(width: 1, height: 26)
            }
        }
    }
}

extension AppModel {
    /// 目前播放的取樣規格
    var signalQuality: String {
        if player.activeRoute == .local, let format = player.sourceFormat {
            return Format.quality(rate: format.sampleRate, bits: format.bitsPerSample)
        }
        if let format = streamFormat {
            return Format.quality(rate: format.sampleRate, bits: format.bitDepth)
        }
        return String(localized: "規格未知")
    }
}

/// 訊號摘要的內容。播放列與展開中的面板各畫一份，都自己讀狀態。內容改變才重算，播放位置更新不會影響這裡
private struct SignalChip: View {
    @EnvironmentObject private var player: PlaybackCoordinator
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let item = player.currentItem {
            SignalStatusLabel(route: item.route, quality: model.signalQuality, device: model.playingDeviceName,
                              attenuated: item.route == .local && model.isDeviceAttenuated,
                              streamWarning: item.route == .appleMusic ? model.streamWarning : nil)
                .equatable()
                .padding(.horizontal, 8)
                .frame(height: 40)
        }
    }
}

private struct SignalStatusLabel: View, Equatable {
    let route: PlaybackRoute
    let quality: String
    let device: String
    let attenuated: Bool
    let streamWarning: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(route == .local ? Theme.accent : Color.clear)
                        .strokeBorder(route == .local ? Color.clear : Theme.secondaryInk, lineWidth: 1)
                        .frame(width: 6, height: 6)
                    Text(route == .local ? "本地" : "串流")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(route == .local ? Theme.ink : Theme.secondaryInk)
                        .contentTransition(.opacity)
                }
                .animation(Motion.unlessKeyboard(Motion.swap), value: route)
                Text(quality)
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .fixedSize()
                    .rollsNumber(quality)
            }
            .morphPiece(0)
            HStack(spacing: 4) {
                Text(device)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if attenuated {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .accessibilityLabel("DAC 音量未達 100%")
                }
                if let streamWarning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .accessibilityLabel(streamWarning)
                }
            }
            .morphPiece(1)
        }
        .frame(maxWidth: 165, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct RouteChip: View {
    let route: PlaybackRoute
    /// 放在選取底色上
    var isSelected = false

    private var ink: Color { isSelected ? Theme.ink : Theme.secondaryInk }

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(route == .local ? Theme.accent : Color.clear)
                .strokeBorder(route == .local ? Color.clear : ink, lineWidth: 1)
                .frame(width: 6, height: 6)
            Text(route == .local ? "本地" : "串流")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(route == .local ? Theme.ink : ink)
        }
        .padding(.horizontal, 7)
        .frame(height: 18)
        .background(Theme.ink.opacity(0.07), in: Capsule())
    }
}

/// 時間與進度線。播放位置更新很頻繁，獨立成一個視圖，其他文字才不會跟著重算
struct PlaybackProgress: View {
    @EnvironmentObject private var clock: PlaybackClock
    /// 拖曳中的位置，兩側的時間跟著走，放開之前就知道會跳到哪裡
    @State private var preview: TimeInterval?

    var body: some View {
        let elapsed = preview ?? clock.shown
        HStack(spacing: 8) {
            Text(Format.time(elapsed))
                .frame(minWidth: 38, alignment: .trailing)
            Scrubber(preview: $preview)
            Text(Format.remaining(after: elapsed, of: clock.duration))
                .frame(minWidth: 42, alignment: .leading)
        }
        .font(.system(size: 11))
        .monospacedDigit()
        .foregroundStyle(preview == nil ? Theme.secondaryInk : Theme.ink)
    }
}

/// 波形的長條資料依寬度重新取樣，換歌、改變寬度或串流聽到新的段落才重算。
/// 沒變時回傳同一個陣列，`Waveform` 比對起來不花時間
private final class EnvelopeCache {
    private var key: (id: UUID, revision: Int, bars: Int)?
    private var values = [Float]()

    func bars(id: UUID, revision: Int, count: Int, make: (Int) -> [Float]) -> [Float] {
        if let key, key.id == id, key.revision == revision, key.bars == count { return values }
        values = make(count)
        key = (id, revision, count)
        return values
    }
}

/// 拖曳時攔下 Esc，不讓它順便關掉播放頁
private final class EscapeWatcher {
    private var monitor: Any?

    func start(_ cancel: @escaping () -> Void) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return event }
            cancel()
            return nil
        }
    }

    func stop() {
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
    }

    deinit { stop() }
}

/// 進度條，可拖曳，按住 Option 微調。有響度資料時畫成響度波形（本地歌曲讀檔分析，串流邊聽邊記），否則是細線，懸停時變粗
struct Scrubber: View {
    /// 拖曳中的時間，沒有在拖是 nil
    @Binding var preview: TimeInterval?
    /// 波形的高度；細線模式固定 10
    var waveformHeight: CGFloat = 14

    @EnvironmentObject private var clock: PlaybackClock
    @EnvironmentObject private var player: PlaybackCoordinator
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject private var loudness = LoudnessStore.shared
    /// 只有進度條看它：每秒更新一次，別的畫面不必跟著重算
    @ObservedObject private var streams = StreamLoudnessStore.shared
    @State private var dragFraction: Double?
    @State private var tracker = ScrubTracker()
    @State private var isHovering = false
    /// 拖曳被系統中斷時不會有 onEnded，只有它會自己歸零
    @GestureState private var isDragging = false
    /// 拖到一半按了 Esc：手還沒放開，但不跟了，放開也不跳
    @State private var isCancelled = false
    @State private var escape = EscapeWatcher()
    @State private var envelopes = EnvelopeCache()
    @Environment(\.displayScale) private var displayScale

    #if DEBUG
    static var debugFraction: Double?
    static var debugSeeks = [Double]()
    #endif

    /// 上下多出來的點擊範圍。進度條只有 10 到 14 點高，差一點就會按到面板而打開播放頁
    private static let hitMargin: CGFloat = 7

    /// 資料還沒到時也先留好波形的高度，到了版面才不會跳動
    private var reservesWaveform: Bool {
        guard settings.showsWaveform, let item = player.currentItem else { return false }
        return item.waveformFile != nil || item.route == .appleMusic && item.duration > 0
    }

    var body: some View {
        let item = settings.showsWaveform ? player.currentItem : nil
        let profile = loudness.profile(for: item?.waveformFile?.path)
        let stream = profile == nil ? streams.loudness(for: item) : nil
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Color.clear
                if let profile {
                    waveform(id: profile.id, revision: 0, width: geometry.size.width) { profile.envelope(bars: $0) }
                }
                else if let stream {
                    waveform(id: stream.id, revision: stream.revision, width: geometry.size.width) { stream.envelope(bars: $0) }
                }
                else {
                    line(width: geometry.size.width)
                }
            }
            .padding(.vertical, Self.hitMargin)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDragging) { _, state, _ in state = true }
                    .onChanged { drag(to: $0.location.x, width: geometry.size.width) }
                    .onEnded { value in
                        guard !isCancelled else { return }
                        drag(to: value.location.x, width: geometry.size.width)
                        if let dragFraction {
                            player.seek(to: dragFraction * clock.duration)
                            #if DEBUG
                            Self.debugSeeks.append(dragFraction * clock.duration)
                            #endif
                        }
                        endDrag()
                    }
            )
            .onChange(of: isDragging) { _, isDragging in
                guard !isDragging else { return }
                endDrag()
                isCancelled = false
            }
            .padding(.vertical, -Self.hitMargin)
        }
        .frame(height: reservesWaveform ? waveformHeight : 10)
        .animation(isHovering ? nil : Motion.hover, value: isHovering)
        .accessibilityElement()
        .accessibilityLabel("播放位置")
        .accessibilityValue(clock.duration > 0 ? "\(Format.time(clock.shown)) / \(Format.time(clock.duration))" : Format.time(clock.shown))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: player.seek(by: PlaybackCoordinator.seekStep)
            case .decrement: player.seek(by: -PlaybackCoordinator.seekStep)
            @unknown default: break
            }
        }
    }

    private func drag(to x: CGFloat, width: CGFloat) {
        guard clock.duration > 0, !isCancelled else { return }
        escape.start {
            isCancelled = true
            endDrag()
        }
        let fraction = tracker.update(x: x, width: width, isFine: NSEvent.modifierFlags.contains(.option))
        dragFraction = fraction
        preview = fraction * clock.duration
        #if DEBUG
        Self.debugFraction = fraction
        #endif
    }

    private func endDrag() {
        tracker.end()
        escape.stop()
        #if DEBUG
        Self.debugFraction = nil
        #endif
        dragFraction = nil
        preview = nil
    }

    private func line(width: CGFloat) -> some View {
        let fraction = dragFraction ?? (clock.duration > 0 ? min(1, clock.shown / clock.duration) : 0)
        // 拖出範圍外也維持粗的，放開才縮回去
        let height: CGFloat = isHovering || dragFraction != nil ? 5 : 3
        return ZStack(alignment: .leading) {
            Capsule()
                .fill(Theme.ink.opacity(0.14))
                .frame(height: height)
            Capsule()
                .fill(Theme.ink.opacity(0.75))
                .frame(width: max(0, width * fraction), height: height)
        }
    }

    private func waveform(id: UUID, revision: Int, width: CGFloat, envelope: (Int) -> [Float]) -> some View {
        let bars = envelopes.bars(id: id, revision: revision, count: Waveform.count(width: width), make: envelope)
        let isActive = isHovering || dragFraction != nil
        let ink = Theme.ink
        return InterpolatedPlayback(minimumInterval: Waveform.interval(width: width, duration: clock.duration, scale: displayScale, isActive: isActive)) { position in
            let fraction = dragFraction ?? (clock.duration > 0 ? min(1, position / clock.duration) : 0)
            Waveform(id: id, bars: bars, played: Waveform.played(fraction: fraction, count: bars.count),
                     playhead: isActive ? ((width * fraction - 0.5) * displayScale).rounded() / displayScale : nil,
                     scale: displayScale, ink: ink)
                .equatable()
        }
    }
}

/// 響度波形。串流還沒聽過的段落（`LoudnessProfile.unknownBar`）畫成細線，才不會和安靜的段落混在一起。播過的長條比較深，懸停或拖曳時多一條播放線。
/// 畫面上的東西一兩秒才變一次（下一根長條變深），所以只在真的變了才重畫，也不必每一格都去看
struct Waveform: View, Equatable {
    let id: UUID
    let bars: [Float]
    /// 前面幾根已經播過
    let played: Int
    /// 播放線的位置，沒有懸停或拖曳時是 nil
    let playhead: CGFloat?
    let scale: CGFloat
    let ink: Color

    private static let barPitch: CGFloat = 3
    private static let barWidth: CGFloat = 2

    static func == (a: Waveform, b: Waveform) -> Bool {
        a.id == b.id && a.bars == b.bars && a.played == b.played && a.playhead == b.playhead && a.scale == b.scale && a.ink == b.ink
    }

    static func count(width: CGFloat) -> Int { max(1, Int(width / barPitch)) }

    /// 中心在播放位置左邊的長條算播過
    static func played(fraction: Double, count: Int) -> Int {
        min(count, max(0, Int((fraction * Double(count) + 0.5).rounded(.down))))
    }

    /// 多久看一次播放位置：下一次變化（一根長條，或播放線移動一個像素）所需時間的四分之一
    static func interval(width: CGFloat, duration: TimeInterval, scale: CGFloat, isActive: Bool) -> TimeInterval {
        guard duration > 0, width > 0 else { return 1 }
        let steps = isActive ? Double(width * scale) : Double(count(width: width))
        return min(1, max(1.0 / 30, duration / steps / 4))
    }

    var body: some View {
        Canvas { context, size in
            // 懸停時長條長高。直接改高度重畫，不用 scaleEffect（那會把畫好的點陣圖拉伸，長條邊緣變糊）
            let grow: CGFloat = playhead == nil ? 0.82 : 1
            // 對齊螢幕像素，2 pt 寬的長條才不會跨在兩個像素之間而發虛
            func snap(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
            var playedPath = Path()
            var unplayedPath = Path()
            // 還沒聽過的段落和沒有波形時的細線同一個樣子
            var linePath = Path()
            var playedLinePath = Path()
            func barX(_ index: Int) -> CGFloat {
                snap((CGFloat(index) + 0.5) * size.width / CGFloat(bars.count) - Self.barWidth / 2)
            }
            let lineHeight: CGFloat = playhead == nil ? 3 : 5
            let lineY = snap((size.height - lineHeight) / 2)
            let playedEdge = snap(CGFloat(played) * size.width / CGFloat(bars.count))
            var unknownStart: Int?
            for (index, level) in bars.enumerated() {
                if level == LoudnessProfile.unknownBar {
                    let first = unknownStart ?? index
                    unknownStart = first
                    // 連著的沒聽過的長條畫成一段
                    if index + 1 < bars.count, bars[index + 1] == LoudnessProfile.unknownBar { continue }
                    unknownStart = nil
                    let left = first == 0 ? 0 : barX(first)
                    let right = index == bars.count - 1 ? snap(size.width) : barX(index) + Self.barWidth
                    func capsule(to end: CGFloat) -> Path {
                        Path(roundedRect: CGRect(x: left, y: lineY, width: end - left, height: lineHeight), cornerRadius: lineHeight / 2)
                    }
                    linePath.addPath(capsule(to: right))
                    let end = min(right, playedEdge)
                    if end > left { playedLinePath.addPath(capsule(to: end)) }
                    continue
                }
                let height = snap(max(2, CGFloat(level) * size.height * grow))
                let rect = CGRect(x: barX(index), y: snap((size.height - height) / 2), width: Self.barWidth, height: height)
                let bar = Path(roundedRect: rect, cornerRadius: Self.barWidth / 2)
                if index < played { playedPath.addPath(bar) } else { unplayedPath.addPath(bar) }
            }
            context.fill(unplayedPath, with: .color(ink.opacity(0.2)))
            context.fill(playedPath, with: .color(ink.opacity(0.75)))
            context.fill(linePath, with: .color(ink.opacity(0.14)))
            context.fill(playedLinePath, with: .color(ink.opacity(0.75)))
            if let playhead {
                context.fill(Path(CGRect(x: playhead, y: 0, width: 1, height: size.height)), with: .color(ink.opacity(0.9)))
            }
        }
    }
}

struct VolumeControl: View {
    @EnvironmentObject private var player: PlaybackCoordinator
    @EnvironmentObject private var volume: MusicVolume
    @State private var isAdjusting = false

    /// 提示的底色往兩邊多出來的部分，版面不變
    private static let surfaceMargin: CGFloat = 6

    private var isExclusive: Bool { player.activeRoute == .local }

    private var symbol: String {
        if isExclusive { return "lock.fill" }
        switch volume.value {
        case ..<0.5: return "speaker.slash.fill"
        case ..<34: return "speaker.wave.1.fill"
        case ..<67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }

    /// 轉到底的位置，中間是 nil
    private var stop: Int? {
        volume.value <= 0 ? 0 : (volume.value >= 100 ? 100 : nil)
    }

    var body: some View {
        HStack(spacing: 6) {
            // 圖示寬度會變，固定欄寬並靠左，滑桿才不會跟著動
            Image(systemName: symbol)
                .font(.system(size: 11))
                .contentTransition(.symbolEffect(.replace))
                // 只在用手拖的時候換得柔和，從 Music 那邊改音量時直接換
                .animation(isAdjusting ? Motion.moving(Motion.release) : nil, value: symbol)
                .foregroundStyle(Theme.secondaryInk)
                .frame(width: 20, alignment: isExclusive ? .center : .leading)
            Slider(value: Binding(get: { isExclusive ? 100 : volume.value }, set: { volume.set($0) }), in: 0...100) {
                Text("Apple Music 音量")
            } onEditingChanged: {
                isAdjusting = $0
            }
            .labelsHidden()
            .controlSize(.mini)
            .frame(width: 78)
            .disabled(isExclusive)
        }
        .frame(height: IconButtonStyle.minimumHitSide)
        .padding(.horizontal, Self.surfaceMargin)
        .background { LiftedSurface(radius: 8) }
        // 觸控板在兩端給一下，像旋鈕碰到底。只在用手拖的時候
        .sensoryFeedback(.levelChange, trigger: stop) { _, new in isAdjusting && new != nil }
        .barTip(verbatim: isExclusive ? String(localized: "獨佔輸出不經過軟體音量，請用 DAC 或耳擴調整")
                                      : String(localized: "Apple Music 音量 \(Int(volume.value.rounded()))%"), radius: 8)
        .padding(.horizontal, -Self.surfaceMargin)
    }
}

struct SignalPathView: View {
    @EnvironmentObject private var player: PlaybackCoordinator
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var stream = AppModel.shared.stream
    @Environment(\.liftedStyle) private var style
    @Environment(\.isMorphPanelVisible) private var isVisible

    private var secondary: Color { style?.secondary ?? Theme.secondaryInk }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if player.activeRoute == .local {
                if model.isDeviceAttenuated {
                    header(String(localized: "獨佔輸出，DAC 音量未達 100%"), color: .orange, symbol: "exclamationmark.triangle.fill")
                }
                else {
                    header(String(localized: "Bit-Perfect 獨佔輸出"), color: Theme.ink, symbol: "checkmark.seal.fill")
                }
                step(1, String(localized: "音訊規格"), localSource)
                step(2, String(localized: "解碼"), player.currentItem?.local.map { Format.codec(of: $0.url) } ?? "PCM")
                step(3, String(localized: "輸出"), player.outputPath == .directInteger ? String(localized: "非混音整數格式，直接交給驅動程式") : String(localized: "32 位元浮點，由 HAL 轉為硬體格式"))
                step(4, String(localized: "系統混音"), String(localized: "已略過"))
                step(5, String(localized: "裝置"), model.playingDeviceName)
                step(6, String(localized: "DAC 音量"), model.isDeviceAttenuated ? String(localized: "\(Format.deviceVolume(model.deviceVolume))，DAC 可能會縮放訊號") : Format.deviceVolume(model.deviceVolume))
            }
            else {
                let verdict = model.streamVerdict
                header(verdict.title, color: verdict == .processed ? .orange : verdict == .unknown ? secondary : Theme.ink,
                       symbol: verdict == .processed ? "exclamationmark.triangle.fill" : verdict == .unknown ? "dot.radiowaves.left.and.right" : "checkmark.seal")
                ForEach(Array(model.streamRows.enumerated()), id: \.element.id) { index, row in
                    checkRow(row).morphRow(index + 1)
                }
            }
        }
        .padding(16)
        .frame(width: 320, alignment: .leading)
        // 先排好版、還沒打開時不讀；面板收起來時跟著取消。在排版之後才跑，打開的第一格不用等它
        .task(id: isVisible) {
            guard isVisible else { return }
            model.refreshDeviceVolume()
            model.refreshStreamPath()
            while true {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                if player.activeRoute != .local { model.refreshStreamPath() }
            }
        }
    }

    private var localSource: String {
        guard let format = player.sourceFormat else { return String(localized: "準備中") }
        return Format.quality(rate: format.sampleRate, bits: format.bitsPerSample)
    }

    private func header(_ title: String, color: Color, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(color)
            .morphRow(0)
    }

    private func checkRow(_ row: StreamCheckRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(row.title)
                .foregroundStyle(secondary)
                .frame(width: 64, alignment: .leading)
            Text(row.value)
                .foregroundStyle(row.state == .warning ? .orange : Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if row.state != .unknown {
                Image(systemName: row.state == .ok ? "checkmark" : "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(row.state == .ok ? secondary : Color.orange)
            }
        }
        .font(.system(size: 12))
    }

    private func step(_ index: Int, _ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .foregroundStyle(secondary)
                .frame(width: 64, alignment: .leading)
            Text(value)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12))
        .morphRow(index)
    }
}
