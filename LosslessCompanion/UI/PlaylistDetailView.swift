//
//  PlaylistDetailView.swift
//  LosslessCompanion
//

import SwiftUI

struct PlaylistDetailView: View {
    let playlist: MusicPlaylist
    /// Music 資料庫的專輯也用這一頁，標題下方改顯示歌手，硬碟上多出來的歌也一起列出
    var album: MusicAlbum?

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var navigation: NavigationModel
    @State private var query = ""
    @State private var highlightedID: String?

    /// 從搜尋跳過來時標出那首歌的時間
    private static let highlightTime: TimeInterval = 2.5

    private var preference: RoutePreference {
        settings.preference(for: playlist.id)
    }

    private var originalSortTitle: String {
        album == nil ? String(localized: "播放列表順序") : String(localized: "專輯順序")
    }

    private var sort: Binding<TrackSort> {
        Binding(get: { settings.trackSort(for: playlist.id) },
                set: { settings.setTrackSort($0, for: playlist.id) })
    }

    private var songs: [AlbumSong] {
        album.map(model.songs(of:)) ?? playlist.entries.map(AlbumSong.apple)
    }

    var body: some View {
        let sorted = model.sorted(songs, for: playlist)
        let songs = filtered(sorted)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.pageSpacing) {
                    header(sorted)
                    HStack {
                        if album == nil {
                            PlaylistSearchField(text: $query)
                        }
                        Spacer(minLength: 16)
                        TrackSortMenu(sort: sort, originalTitle: originalSortTitle)
                    }
                    if songs.isEmpty, !query.isEmpty {
                        ContentUnavailableView.search(text: query).emptyState()
                    }
                    else {
                        TrackListView(rows: rows(songs), showsSortMenu: false, sort: sort,
                                      originalSortTitle: originalSortTitle,
                                      highlightedID: highlightedID) { row in
                            play(songs[row.index], in: sorted)
                        } menu: { row in
                            switch songs[row.index] {
                            case .apple(let entry): rowMenu(entry, in: sorted)
                            case .local(let track): localRowMenu(track, in: sorted)
                            }
                        }
                    }
                }
                .padding(Theme.pagePadding)
            }
            .onAppear { reveal(proxy) }
            .onChange(of: navigation.revealRequest) { reveal(proxy) }
        }
        .pageBackdrop(model.coverSources(for: playlist, limit: 1).first ?? .none)
    }

    private func filtered(_ songs: [AlbumSong]) -> [AlbumSong] {
        let tokens = SearchText.tokens(of: query)
        guard !tokens.isEmpty else { return songs }
        return songs.filter { song in
            let key = switch song {
            case .apple(let entry): model.searchKey(for: entry)
            case .local(let track): track.searchKey
            }
            return tokens.allSatisfy(key.contains)
        }
    }

    private func rowID(_ entry: MusicPlaylistEntry) -> String {
        "\(playlist.id)-\(entry.id)"
    }

    /// 捲到要找的歌並標出來一下。頁面剛建立時列表還沒排好，晚一點才捲得到
    private func reveal(_ proxy: ScrollViewProxy) {
        guard let request = navigation.revealRequest, request.playlistID == playlist.id, album == nil,
              let entry = playlist.entries.first(where: { $0.trackID == request.trackID }) else { return }
        navigation.revealRequest = nil
        query = ""
        let id = rowID(entry)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            withAnimation(Motion.moving(Motion.panel)) { proxy.scrollTo(id, anchor: .center) }
            highlightedID = id
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.highlightTime) {
                if highlightedID == id { withAnimation(.easeOut(duration: 0.4)) { highlightedID = nil } }
            }
        }
    }

    private func header(_ songs: [AlbumSong]) -> some View {
        let coverage = model.coverage(of: songs)
        let localOnly = songs.filter(\.isLocalOnly).count
        let duration = Format.longDuration(songs.reduce(0) { $0 + model.duration(of: $1) })
        return DetailHeader(title: playlist.name) { side in
            PlaylistCover(sources: model.coverSources(for: playlist), side: side)
        } details: {
            // Apple Music 專輯頁的歌手名稱可以點，和本地專輯頁一樣前往歌手頁
            if let album {
                ArtistLink(name: album.artist, font: .system(size: 15, weight: .medium))
            }
            else {
                Text(playlist.isSubscription ? String(localized: "Apple Music 精選") : String(localized: "Apple Music 播放列表"))
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.secondaryInk)
            }
            Text(localOnly == 0 ? String(localized: "\(songs.count) 首歌曲，\(duration)")
                                : String(localized: "\(songs.count) 首歌曲，\(duration)，其中 \(localOnly) 首僅本地"))
                .rewords(on: songs.count + localOnly)
                // 換到另一份播放列表是換頁，不是數字變了
                .id(playlist.id)
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryInk)
        } actions: {
            Button {
                model.play(songs, in: playlist)
            } label: {
                Label("播放", systemImage: "play.fill")
            }
            .buttonStyle(PrimaryPillStyle())
            .fixedSize()

            Button {
                model.play(songs, in: playlist, shuffled: true)
            } label: {
                Label("隨機播放", systemImage: "shuffle")
            }
            .buttonStyle(SecondaryPillStyle())
            .fixedSize()

            routePicker

            if let album {
                MoreMenu {
                    Button("循環播放專輯") { model.loop(album) }
                    Button("下一首播放") { model.playNext(album) }
                    Button("加入待播清單") { model.enqueue(album) }
                }
            }
        } accessory: {
            if coverage.matched > 0 { CoverageRing(coverage: coverage) }
        }
    }

    private var routePicker: some View {
        Menu {
            Picker("播放來源", selection: Binding(get: { preference }, set: { settings.setPreference($0, for: playlist.id) })) {
                ForEach(RoutePreference.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 6) {
                Text(preference.title)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.secondaryInk)
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 16)
            .frame(height: 32)
            .modifier(ControlSurface(shape: Capsule(), resting: 0.07))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("播放來源")
        .accessibilityLabel("播放來源")
    }

    private func rows(_ songs: [AlbumSong]) -> [TrackRowModel] {
        songs.enumerated().map { index, song in
            guard case .apple(let entry) = song else { return localRow(song, index: index) }
            let match = model.match(for: entry)
            return TrackRowModel(id: rowID(entry),
                                 index: index,
                                 title: entry.title,
                                 artist: entry.artist,
                                 album: entry.album,
                                 duration: model.duration(of: song),
                                 artwork: model.artworkSource(for: entry, in: playlist),
                                 quality: preference == .appleMusicOnly ? nil : match.map { ($0.track.sampleRate, $0.track.bitsPerSample) },
                                 isStreamOnly: match == nil,
                                 isDimmed: !isPlayable(entry, match: match),
                                 isFavorite: entry.isFavorite == true)
        }
    }

    /// 播放時佇列用檔案路徑當 id，這裡也要一樣，才看得出正在播哪一首
    private func localRow(_ song: AlbumSong, index: Int) -> TrackRowModel {
        guard case .local(let track) = song else { preconditionFailure("只用在本地檔案") }
        let isPlayable = preference != .appleMusicOnly
        return TrackRowModel(id: track.path, index: index, title: track.title, artist: track.artist, album: track.album, duration: track.duration,
                             artwork: .local(track), quality: isPlayable ? (track.sampleRate, track.bitsPerSample) : nil,
                             isStreamOnly: false, isDimmed: !isPlayable, isFavorite: false, isLocalOnly: true)
    }

    private func isPlayable(_ entry: MusicPlaylistEntry, match: LocalMatch?) -> Bool {
        switch preference {
        case .preferLocal: return match != nil || entry.isStreamable
        case .localOnly: return match != nil
        case .appleMusicOnly: return entry.isStreamable
        }
    }

    private func play(_ song: AlbumSong, in songs: [AlbumSong]) {
        let canPlay = switch song {
        case .apple(let entry): isPlayable(entry, match: model.match(for: entry))
        case .local: preference != .appleMusicOnly
        }
        if canPlay { model.play(songs, in: playlist, from: song) }
    }

    @ViewBuilder
    private func localRowMenu(_ track: LibraryTrack, in songs: [AlbumSong]) -> some View {
        if preference != .appleMusicOnly {
            Button("播放") { model.play(songs, in: playlist, from: .local(track)) }
            Button("下一首播放") { model.playNext(tracks: [track]) }
            Button("加入待播清單") { model.enqueue(tracks: [track]) }
            Divider()
        }
        if let localAlbum = model.index.albumsByPath[track.path] {
            Button("前往本地專輯") { navigation.open(.album(localAlbum)) }
        }
        Button("在 Finder 中顯示") { NSWorkspace.shared.activateFileViewerSelecting([track.url]) }
        TrackReviewItems(track: track)
    }

    @ViewBuilder
    private func rowMenu(_ entry: MusicPlaylistEntry, in songs: [AlbumSong]) -> some View {
        if model.match(for: entry) != nil {
            Button("以本地獨佔播放") { model.play(songs, in: playlist, from: .apple(entry), forcedRoute: .local) }
        }
        if entry.isStreamable {
            Button("以 Apple Music 播放") { model.play(songs, in: playlist, from: .apple(entry), forcedRoute: .appleMusic) }
        }
        if isPlayable(entry, match: model.match(for: entry)) {
            Button("下一首播放") { model.playNext([entry], in: playlist) }
            Button("加入待播清單") { model.enqueue([entry], in: playlist) }
        }
        let localAlbum = model.localAlbum(for: entry)
        // 已經在這張專輯頁就不用再列
        let musicAlbum = album == nil ? model.musicAlbum(forTrackID: entry.trackID) : nil
        if localAlbum != nil || musicAlbum != nil { Divider() }
        if let localAlbum {
            Button("前往本地專輯") { navigation.open(.album(localAlbum)) }
        }
        if let musicAlbum {
            Button("前往 Apple Music 專輯") { navigation.open(.musicAlbum(musicAlbum)) }
        }
        Divider()
        Button("配對本地音樂…") { navigation.matchLocal(entry) }
    }
}

/// 只篩選這張播放列表裡的歌
struct PlaylistSearchField: View {
    @Binding var text: String
    var prompt: LocalizedStringKey = "在播放列表中搜尋"
    /// nil 填滿可用的寬度，對話框用
    var width: CGFloat? = 260
    /// 對話框裡 Esc 要留給關閉視窗
    var clearsOnEscape = true

    @FocusState private var isFocused: Bool

    private func clear() {
        text = ""
        // 放掉焦點，空白鍵才會回到播放與暫停
        isFocused = false
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryInk)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($isFocused)
                .onExitCommand(perform: clearsOnEscape ? clear : nil)
            SearchClearButton(text: $text)
        }
        .padding(.leading, 9)
        .padding(.trailing, text.isEmpty ? 9 : 4)
        .frame(width: width)
        .fieldSurface(isFocused: isFocused)
        .contentShape(Rectangle())
        // 點到放大鏡或邊緣也能開始輸入
        .onTapGesture { isFocused = true }
    }
}

/// 歌單裡有幾首能用本地無損播放。進入頁面時從 0% 長到實際比例
struct CoverageRing: View {
    let coverage: PlaylistCoverage
    /// 圓心最上面的字；首頁把名稱放在圓環下方，這裡就不用
    var title: String? = String(localized: "本地無損")

    @Environment(\.isPageOnTop) private var isPageOnTop
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = 0.0

    static let side: CGFloat = 96
    private static let lineWidth: CGFloat = 6
    private static let fillDuration: TimeInterval = 0.9

    private func fill() {
        guard !reduceMotion else {
            shown = coverage.fraction
            return
        }
        withAnimation(.easeOut(duration: Self.fillDuration)) { shown = coverage.fraction }
    }

    var body: some View {
        ZStack {
            // 線寬一半會超出外框，首頁放在捲動區裡會被裁掉，所以往內縮
            Circle()
                .inset(by: Self.lineWidth / 2)
                .stroke(Theme.ink.opacity(0.1), lineWidth: Self.lineWidth)
            Circle()
                .inset(by: Self.lineWidth / 2)
                .trim(from: 0, to: shown)
                .stroke(Theme.accent, style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 1) {
                if let title {
                    Text(title)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.secondaryInk)
                }
                CoveragePercent(fraction: shown)
                Text("\(coverage.matched.formatted()) / \(coverage.total.formatted())")
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.horizontal, Self.lineWidth + 4)
        }
        .frame(width: Self.side, height: Self.side)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title ?? String(localized: "已配對")) \(coverage.matched) 首，共 \(coverage.total) 首")
        .onAppear { if isPageOnTop { fill() } }
        // 比對完成或歌單更新時接著往上長
        .onChange(of: coverage.fraction) { fill() }
        // 底下的頁面一直留著，onAppear 不會再跑一次。離開時先歸零，回來才看得到動畫
        .onChange(of: isPageOnTop) { _, isOnTop in
            if isOnTop { fill() }
            else { shown = 0 }
        }
    }
}

/// 動畫的每一格都要重算文字，所以把數值做成可以內插的
private struct CoveragePercent: View, Animatable {
    var fraction: Double

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    var body: some View {
        Text("\(PlaylistCoverage.percent(fraction))%")
            .font(.system(size: 15, weight: .semibold))
            .monospacedDigit()
    }
}

struct PageBackdropKey: PreferenceKey {
    static var defaultValue: ArtworkSource? { nil }

    static func reduce(value: inout ArtworkSource?, nextValue: () -> ArtworkSource?) {
        value = value ?? nextValue()
    }
}

extension View {
    /// 頁首背景。子頁面由外層連返回列一起畫，這裡只回報封面
    func pageBackdrop(_ source: ArtworkSource) -> some View {
        modifier(PageBackdrop(source: source))
    }
}

private struct PageBackdrop: ViewModifier {
    let source: ArtworkSource
    @Environment(\.hostsPageBackdrop) private var isHosted

    func body(content: Content) -> some View {
        if isHosted {
            content.preference(key: PageBackdropKey.self, value: source)
        }
        else {
            content.background(alignment: .top) { ArtworkBackdrop(source: source) }
        }
    }
}

/// 封面取樣成 3×3 的顏色鋪成網格漸層。漸層本身沒有細節，視窗再寬也只是更舒展，不會像放大縮圖那樣拉出色塊
struct ArtworkBackdrop: View {
    enum Style {
        /// 詳細頁頁首，往下淡出到視窗背景
        case header
        /// 播放頁整頁鋪滿
        case fullPage
    }

    let source: ArtworkSource
    var style: Style = .header

    @ObservedObject private var store = ArtworkStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var palette: ArtworkPalette?

    private static let headerHeight: CGFloat = 460

    var body: some View {
        ZStack {
            if let palette {
                MeshGradient(width: 3, height: 3, points: ArtworkPalette.points, colors: palette.colors, colorSpace: .perceptual)
                    .opacity(opacity)
                    .mask { fade }
                    .transition(.opacity)
            }
        }
        .frame(height: style == .header ? Self.headerHeight : nil)
        .animation(.easeInOut(duration: 0.8), value: palette)
        .allowsHitTesting(false)
        .task(id: ArtworkRequest(source: source, generation: store.generation)) {
            let image = await store.image(for: source, side: ArtworkPalette.sampleSide)
            palette = image.flatMap(ArtworkPalette.init)
        }
    }

    private var opacity: Double {
        switch (style, colorScheme) {
        case (.header, .dark): 0.5
        case (.header, _): 0.42
        case (.fullPage, .dark): 0.42
        case (.fullPage, _): 0.34
        }
    }

    @ViewBuilder private var fade: some View {
        switch style {
        case .header:
            // 前段慢、後段快的淡出，頁首和清單之間看不出邊界
            LinearGradient(stops: [
                .init(color: .black, location: 0),
                .init(color: .black.opacity(0.6), location: 0.45),
                .init(color: .black.opacity(0.18), location: 0.75),
                .init(color: .clear, location: 1),
            ], startPoint: .top, endPoint: .bottom)
        case .fullPage:
            Color.black
        }
    }
}

/// 封面九宮格的平均色。先往整體平均色拉近一些，黑白對比強的封面才不會在中間留下一塊深色
struct ArtworkPalette: Equatable {
    static let sampleSide: CGFloat = 64
    /// 中心點稍微偏移，漸層看起來比較自然
    static let points: [SIMD2<Float>] = [
        [0, 0], [0.5, 0], [1, 0],
        [0, 0.5], [0.54, 0.46], [1, 0.5],
        [0, 1], [0.5, 1], [1, 1],
    ]
    private static let gridSide = 24
    private static let contrast = 0.7
    private static let saturationBoost = 1.15

    let colors: [Color]

    init?(_ image: NSImage) {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let side = Self.gridSide
        let cell = side / 3
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }

        // 點陣緩衝區第一列是圖片頂端，順序和 points 一樣由上而下
        var averages: [SIMD3<Double>] = []
        for row in 0..<3 {
            for column in 0..<3 {
                var sum = SIMD3<Double>(repeating: 0)
                for y in row * cell..<(row + 1) * cell {
                    for x in column * cell..<(column + 1) * cell {
                        let offset = (y * side + x) * 4
                        sum += SIMD3(Double(pixels[offset]), Double(pixels[offset + 1]), Double(pixels[offset + 2]))
                    }
                }
                averages.append(sum / Double(cell * cell * 255))
            }
        }
        let mean = averages.reduce(SIMD3<Double>(repeating: 0), +) / Double(averages.count)
        colors = averages.map { value in
            let softened = mean + (value - mean) * Self.contrast
            let color = NSColor(srgbRed: softened.x, green: softened.y, blue: softened.z, alpha: 1)
            return Color(nsColor: NSColor(hue: color.hueComponent,
                                          saturation: min(1, color.saturationComponent * Self.saturationBoost),
                                          brightness: color.brightnessComponent, alpha: 1))
        }
    }
}
