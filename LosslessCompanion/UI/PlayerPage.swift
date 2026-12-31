//
//  PlayerPage.swift
//  LosslessCompanion
//
//  播放視窗：只顯示目前這首歌。版面沿用 LosslessSwitcher 的播放卡片，
//  封面、規格小標籤、進度與圓形暫停鍵，放大成整頁。
//

import CoreImage
import SwiftUI

struct PlayerPage: View {
    @EnvironmentObject private var player: PlaybackCoordinator
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: NavigationModel
    @ObservedObject private var artwork = ArtworkStore.shared
    @Environment(\.colorScheme) private var scheme
    @Environment(\.coverFlight) private var flight
    /// 右半邊封面色塊的平均，按鍵都在那裡
    @State private var tint: NSColor?
    @State private var direction = SwapDirection()

    private static let infoWidth: CGFloat = 400
    private static let columnSpacing: CGFloat = 56
    private static let maxArtwork: CGFloat = 600
    private static let minArtwork: CGFloat = 260
    private static let verticalMargin: CGFloat = 170
    private static let horizontalMargin: CGFloat = 120

    private static func artworkSide(in size: CGSize) -> CGFloat {
        let available = min(size.height - verticalMargin, size.width - infoWidth - columnSpacing - horizontalMargin)
        return max(minArtwork, min(available, maxArtwork))
    }

    /// 封面在頁面上的位置：和資訊欄一起置中。封面從播放列飛過來時，頁面還沒排好就要知道終點
    static func coverFrame(in size: CGSize) -> CGRect {
        let side = artworkSide(in: size)
        return CGRect(x: (size.width - side - columnSpacing - infoWidth) / 2, y: (size.height - side) / 2, width: side, height: side)
    }

    var body: some View {
        let _ = direction.follow(player.currentIndex)
        GeometryReader { geometry in
            ZStack {
                // 主題的底色是由上往下的漸層，封面的色塊疊在上面
                Group {
                    if Theme.isThemed { Rectangle().fill(Theme.backdropGradient) }
                    else { Color(nsColor: .windowBackgroundColor) }
                }
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                if let item = player.currentItem {
                    ArtworkBackdrop(source: item.artworkSource, style: .fullPage)
                    HStack(spacing: Self.columnSpacing) {
                        let side = Self.artworkSide(in: geometry.size)
                        ArtworkView(source: item.artworkSource, side: side, radius: CoverFlight.pageRadius, crossfades: true)
                            .shadow(color: .black.opacity(0.3), radius: 28, y: 14)
                            .hiddenInFlight()
                            .onChange(of: item.artworkSource, initial: true) { flight?.pageSide = side }
                            .contextMenu { NowPlayingMenu() }
                        info(for: item)
                            .frame(width: Self.infoWidth, alignment: .leading)
                            // 空白的地方可以拖動視窗，控制項旁邊不行
                            .holdsWindow(margin: WindowDrag.controlMargin)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .overlay(alignment: .topTrailing) {
            Button {
                if let flight { flight.close(player.currentItem?.artworkSource, navigation) }
                else { navigation.showsPlayer = false }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.secondaryInk)
            }
            .buttonStyle(IconButtonStyle(side: 32, resting: 0.08))
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("關閉播放視窗")
            .barTip("回到音樂庫", shortcut: "Esc", resting: 0.08)
            .padding(22)
            .holdsWindow(top: WindowDrag.stripHeight)
        }
        .environment(\.liftedStyle, tint.map { LiftedStyle.over($0, opacity: scheme == .dark ? 0.42 : 0.34, isDark: scheme == .dark) })
        .task(id: player.currentItem.map { ArtworkRequest(source: $0.artworkSource, generation: artwork.generation) }) {
            guard let item = player.currentItem else { return }
            let image = await artwork.image(for: item.artworkSource, side: ArtworkPalette.sampleSide)
            tint = image.flatMap(ArtworkPalette.init).map(Self.tint)
        }
        .onChange(of: player.currentItem == nil) { _, isEmpty in
            if isEmpty { navigation.showsPlayer = false }
        }
    }

    /// 封面在傳輸鍵那一帶的顏色：右下四格，依傳輸鍵在頁面上的位置加權
    private static func tint(of palette: ArtworkPalette) -> NSColor {
        let colors = [(4, 0.2), (5, 0.25), (7, 0.2), (8, 0.35)].compactMap { index, weight in
            NSColor(palette.colors[index]).usingColorSpace(.sRGB).map { ($0, weight) }
        }
        func mean(_ channel: (NSColor) -> CGFloat) -> CGFloat { colors.map { channel($0) * $1 }.reduce(0, +) }
        return NSColor(srgbRed: mean(\.redComponent), green: mean(\.greenComponent), blue: mean(\.blueComponent), alpha: 1)
    }

    private func info(for item: QueueItem) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if model.isFavorite(item) { FavoriteStar(size: 15).transition(.opacity) }
                    Text(item.title)
                        .font(.system(size: 30, weight: .bold))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .animation(Motion.swap, value: model.isFavorite(item))
                // 寬度固定，新歌名才不會在換過去的途中照舊的寬度折行
                .frame(maxWidth: .infinity, alignment: .leading)
                .swaps(on: item.title, direction: direction, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    if !item.artist.isEmpty { ArtistLink(name: item.artist, font: .system(size: 15, weight: .medium)) }
                    if !item.album.isEmpty { AlbumLink(item: item) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .swaps(on: [item.artist, item.album], direction: direction, alignment: .leading)
            }
            specButton(for: item)
            // 兩個錶面約 1.57 倍，剛好填滿資訊欄寬度，左右和波形、標籤對齊；單色半透明底，疊在封面色漸層上也讀得清楚
            LCDVUSlot(scale: Self.infoWidth / StereoVUMeter.size.width, trailingPadding: 0)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            PlayerProgress()
                .padding(.top, 6)
            PlayerTransport()
            if let message = player.message {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .swaps(on: message, alignment: .leading)
                    .transition(.row)
            }
        }
        // 歌名從一行變兩行、多了一行說明時，其他東西平順讓開
        .animation(Motion.unlessKeyboard(Motion.swap).flatMap(Motion.moving), value: [item.title, item.artist, item.album, player.message ?? ""])
        .modifier(MeterGlide())
    }

    /// 點一下整排展開成完整的訊號路徑
    private func specButton(for item: QueueItem) -> some View {
        MorphButton(title: "訊號路徑", radius: 15, edge: .leading) {
            SpecChips()
        } panel: {
            SignalPathView()
        }
        // 底色往外多 6 點，標籤仍和歌名對齊
        .padding(-6)
        .help("訊號路徑")
    }
}

/// 規格小標籤。播放頁與展開中的面板各畫一份，都自己讀狀態
private struct SpecChips: View {
    @EnvironmentObject private var player: PlaybackCoordinator
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let item = player.currentItem {
            let specs = specs(for: item)
            HStack(spacing: 6) {
                RouteChip(route: item.route).morphPiece(0)
                ForEach(Array(specs.enumerated()), id: \.offset) { index, spec in
                    SpecChip(text: spec).morphPiece(index + 1)
                }
                if item.route == .local, let path = player.outputPath { PathChip(path: path).morphPiece(specs.count + 1) }
            }
            // 標籤的寬度各不相同，整排一起換，不逐個變寬變窄
            .swaps(on: specs + [item.route.rawValue, player.outputPath?.rawValue ?? ""], alignment: .leading)
            .padding(6)
        }
    }

    private func specs(for item: QueueItem) -> [String] {
        if item.route == .local, let format = player.sourceFormat {
            var specs = [Format.sampleRate(format.sampleRate), "\(format.bitsPerSample)-bit"]
            if let track = item.local { specs.append(Format.codec(of: track.url)) }
            return specs
        }
        if let format = model.streamFormat {
            return [Format.sampleRate(format.sampleRate), "\(format.bitDepth)-bit", "ALAC"]
        }
        return []
    }
}

private struct SpecChip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .monospacedDigit()
            .fixedSize()
            .padding(.horizontal, 7)
            .frame(height: 18)
            .background(Theme.ink.opacity(0.07), in: Capsule())
    }
}

private struct PathChip: View {
    let path: OutputPath

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(path == .directInteger ? Theme.accent : Color.orange)
                .frame(width: 6, height: 6)
            Text(path == .directInteger ? "整數直通" : "Float32")
                .font(.system(size: 10.5, weight: .medium))
                .fixedSize()
        }
        .padding(.horizontal, 7)
        .frame(height: 18)
        .background(Theme.ink.opacity(0.07), in: Capsule())
    }
}

/// 位置更新很頻繁，獨立出來，其他文字才不會跟著重算
private struct PlayerProgress: View {
    @EnvironmentObject private var clock: PlaybackClock
    @State private var preview: TimeInterval?

    var body: some View {
        let elapsed = preview ?? clock.elapsed
        VStack(spacing: 3) {
            Scrubber(preview: $preview, waveformHeight: 40)
            HStack {
                Text(Format.time(elapsed))
                Spacer()
                Text(Format.remaining(after: elapsed, of: clock.duration))
            }
            .font(.system(size: 11))
            .monospacedDigit()
            // 換歌時整欄一起移動，時間直接換
            .contentTransition(.identity)
            .foregroundStyle(preview == nil ? Theme.secondaryInk : Theme.ink)
        }
    }
}

private struct PlayerTransport: View {
    @EnvironmentObject private var player: PlaybackCoordinator

    /// 播放鍵半徑 29，再空 10 點
    private static let tipDistance: CGFloat = 39

    var body: some View {
        HStack(spacing: 14) {
            Spacer()
            control("backward.fill", label: String(localized: "上一首"), size: 20, nudge: -2) { player.previous() }
                .barTip("上一首", shortcut: "⌘←", distance: Self.tipDistance)
            PlayPauseButton(side: 58, symbolSize: 24, weight: .semibold, resting: 0.1, tipDistance: Self.tipDistance)
            control("forward.fill", label: String(localized: "下一首"), size: 20, nudge: 2) { player.next() }
                .disabled(!player.canGoNext)
                .barTip("下一首", shortcut: "⌘→", distance: Self.tipDistance)
            Spacer()
        }
        .sharesHoverSurface()
        .overlay(alignment: .leading) {
            RepeatButton(side: 36, symbolSize: 14, tipDistance: Self.tipDistance)
        }
        .overlay(alignment: .trailing) {
            control("stop.fill", label: String(localized: "停止"), size: 13, side: 36) { player.stop() }
                .foregroundStyle(Theme.secondaryInk)
                .barTip("停止並交還 DAC", shortcut: "⌘.", distance: Self.tipDistance)
        }
    }

    private func control(_ symbol: String, label: String, size: CGFloat, side: CGFloat = 44, nudge: CGFloat = 0,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size))
        }
        .buttonStyle(IconButtonStyle(side: side, nudge: nudge))
        .accessibilityLabel(label)
    }
}

/// 專輯名稱：有本地專輯就去本地專輯頁，否則去 Apple Music 專輯頁，都沒有時只是文字
private struct AlbumLink: View {
    let item: QueueItem

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: NavigationModel
    @State private var isHovering = false

    private var destination: Destination? {
        if let album = model.localAlbum(for: item) { return .album(album) }
        return item.stream.flatMap { model.musicAlbum(forTrackID: $0.trackID) }.map { .musicAlbum($0) }
    }

    private var label: some View {
        Text(item.album)
            .font(.system(size: 13))
            .foregroundStyle(Theme.secondaryInk)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        if let destination {
            Button {
                navigation.showsPlayer = false
                navigation.open(destination)
            } label: {
                label.underline(isHovering)
            }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }
            .help("前往專輯")
        }
        else {
            label
        }
    }
}
