//
//  RootView.swift
//  LosslessCompanion
//

import SwiftUI

enum SidebarItem: Hashable {
    case home
    case recentlyAdded
    case artists
    case albums
    case songs
    case genres
    case composers
    case compilations
    case unmatched
    case localOnly
    case inbox
    case musicRecent
    case folderPlaylist(String)
    case playlist(String)
    case settings
}

enum Destination: Hashable {
    case album(AlbumGroup)
    case artist(ArtistGroup)
    case category(CategoryGroup)
    case musicAlbum(MusicAlbum)
    /// Apple Music 資料庫裡的歌手，硬碟上沒有他的檔案
    case streamArtist(String)
}

extension EnvironmentValues {
    /// 子頁面疊在上面時，底下的頁面只是隱藏，回到它時不會重新出現
    @Entry var isPageOnTop = true
    /// 外層已經畫好頁首背景，頁面只要回報封面
    @Entry var hostsPageBackdrop = false
}

struct PlaylistReveal: Equatable {
    let playlistID: String
    let trackID: String
}

final class NavigationModel: ObservableObject {
    @Published var selection: SidebarItem? = .home
    @Published var path = [Destination]()
    @Published var showsQueue = false
    @Published var reviewRequest: MatchReviewRequest?
    @Published var localMatchRequest: LocalMatchRequest?
    @Published var organizeRequest: OrganizeSheetRequest?
    @Published var mergeRequest: AlbumMergeSheetRequest?
    @Published var exportRequest: ExportSheetRequest?
    @Published var showsPlayer = false
    @Published var revealRequest: PlaylistReveal?
    /// 設定頁上次看的分類，App 開著的期間都記得
    @Published var settingsCategory = SettingsCategory.library
    @Published var searchText = "" {
        didSet { if !searchText.isEmpty { path = [] } }
    }

    func open(_ item: SidebarItem) {
        selection = item
        path = []
        searchText = ""
    }

    func open(_ destination: Destination) {
        searchText = ""
        // 歌手頁裡的專輯卡片也有歌手連結，已經在這一頁就不用再疊一層
        guard path.last != destination else { return }
        withAnimation(Motion.navigate) { path.append(destination) }
    }

    /// 打開播放列表並捲到這首歌
    func reveal(trackID: String, in playlistID: String) {
        open(.playlist(playlistID))
        revealRequest = PlaylistReveal(playlistID: playlistID, trackID: trackID)
    }

    func review(_ tracks: [LibraryTrack]) {
        guard !tracks.isEmpty else { return }
        reviewRequest = MatchReviewRequest(tracks: tracks)
    }

    /// 播放頁蓋著時先收起它，否則回上一頁。直接切換，不做動畫
    func goBack() {
        if showsPlayer { showsPlayer = false }
        else if !path.isEmpty { path.removeLast() }
    }

    var canGoBack: Bool { showsPlayer || !path.isEmpty }

    /// 替這首 Apple Music 歌曲挑一個本地檔案
    func matchLocal(_ entry: MusicPlaylistEntry) {
        localMatchRequest = LocalMatchRequest(entry: entry)
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var navigation = AppModel.shared.navigation
    @EnvironmentObject private var settings: AppSettings
    @State private var sidebarVisibility = NavigationSplitViewVisibility.all
    @State private var isFullScreen = false
    @State private var tips = TipCenter()
    @State private var panels = MorphPanelCenter()
    @State private var flight = CoverFlight()
    /// 開啟時先顯示標誌。預覽與測試不顯示，LC_PREVIEW_SPLASH 可以強制顯示來截圖
    @State private var showsSplash = AppRuntime.current.isLive || ProcessInfo.processInfo.environment["LC_PREVIEW_SPLASH"] != nil
    private static let splashDuration: TimeInterval = 1.6

    /// 右邊這一欄在視窗裡的左右緣。側欄滑動時播放列跟著它一起走
    @State private var detail = DetailEdges()

    var body: some View {
        NavigationSplitView(columnVisibility: $sidebarVisibility) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 236, max: 300)
                // 播放視窗蓋住整個視窗，側欄按鈕卻還浮在標題列上，按了只會切換底下看不到的側欄。
                // 全螢幕時工具列是另一個視窗，側欄按鈕會疊在傳輸鍵上，改由播放列放在傳輸鍵左邊
                .toolbar(removing: navigation.showsPlayer || isFullScreen ? .sidebarToggle : nil)
                .columnInk()
        } detail: {
            VStack(spacing: 0) {
                NowPlayingBar(showsQueue: $navigation.showsQueue,
                              // 全螢幕時視窗按鈕不在視窗裡，不用讓
                              detail: isFullScreen ? nil : detail,
                              showsSidebar: isFullScreen ? showsSidebar : nil)
                Divider()
                BannerStack {
                    PageStack()
                        // 頁面再窄也不能撐開視窗：撐開時側欄和待播清單會一起被推出視窗外
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .clipped()
                        .inspector(isPresented: $navigation.showsQueue) {
                            QueueView()
                                .themedBackground()
                                .inspectorColumnWidth(min: 280, ideal: 320, max: 380)
                        }
                        // 減少動態效果時面板直接出現，不滑
                        .transaction(value: navigation.showsQueue) { if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { $0.disablesAnimations = true } }
                        // 面板出現的途中會比視窗寬，整個視窗（連側欄和播放列）會被推向左邊再彈回來。
                        // 寬度固定用分到的，靠左對齊：頁面留在原地，面板從右緣進來。不能再加 clipped，頁面會鑽到側欄底下
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
            }
            // 側欄進來的途中這一欄有一部分在視窗外，內容只排在看得到的寬度裡，右邊的按鍵與待播清單才不會被推出去
            .modifier(FitsWindow(detail: detail))
            .onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
                let frame = proxy.frame(in: .global)
                return frame.minX...max(frame.minX, frame.maxX)
            } action: { detail.frame = $0 }
            // 標題列的高度會被保留，播放列要貼齊視窗頂端
            .ignoresSafeArea(.container, edges: .top)
            .themedBackground()
            .columnInk()
        }
        .windowButtonInk()
        // 側欄進來的途中整體會比視窗寬，置中的話側欄只走一半就跳到位。靠左對齊，側欄從頭滑到尾
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detail.windowWidth = $0 }
        .environment(\.isCovered, navigation.showsPlayer)
        .background(FullScreenReader { isFullScreen = $0 })
        .sheet(item: $navigation.reviewRequest) { MatchReviewSheet(request: $0).themedBackground() }
        .sheet(item: $navigation.localMatchRequest) { LocalMatchPickerSheet(request: $0).themedBackground() }
        .sheet(item: $navigation.organizeRequest) { OrganizeSheet(request: $0).themedBackground() }
        .sheet(item: $navigation.mergeRequest) { AlbumMergeSheet(request: $0).themedBackground() }
        .sheet(item: $navigation.exportRequest) { ExportSheet(request: $0).themedBackground() }
        .updateSheet()
        .overlay {
            // 蓋住整個視窗：另開視窗在全螢幕時會跳到別的桌面
            if navigation.showsPlayer {
                PlayerPage()
                    .ignoresSafeArea()
                    .transition(.opacity)
            }
        }
        .animation(Motion.page, value: navigation.showsPlayer)
        .overlay { CoverFlightHost(flight: flight).ignoresSafeArea() }
        .overlay { MorphPanelHost(center: panels).ignoresSafeArea() }
        .overlay { GooeyTipHost(center: tips).ignoresSafeArea() }
        .environment(\.tipCenter, tips)
        .environment(\.morphPanels, panels)
        .environment(\.coverFlight, flight)
        .onChange(of: navigation.showsPlayer) { flight.sync(showsPlayer: navigation.showsPlayer) }
        // 換頁後指標底下已經是別的東西
        .onChange(of: PageState(navigation)) {
            tips.dismiss()
            panels.close(fades: true)
        }
        .onAppear {
            panels.onChange = { [tips] in tips.isBlocked = $0 }
            ScrollActivity.watch()
        }
        .appTheme()
        .overlay {
            if showsSplash {
                LaunchSplash()
                    .transition(.opacity)
                    .onTapGesture { showsSplash = false }
            }
        }
        .animation(.easeOut(duration: 0.45), value: showsSplash)
        .task {
            guard showsSplash, ProcessInfo.processInfo.environment["LC_PREVIEW_SPLASH"] == nil else { return }
            try? await Task.sleep(for: .seconds(Self.splashDuration))
            showsSplash = false
        }
        .environmentObject(navigation)
        .frame(minWidth: 1040, minHeight: 640)
    }

    private var showsSidebar: Binding<Bool> {
        Binding {
            sidebarVisibility != .detailOnly
        } set: { shows in
            withAnimation(Motion.moving(Motion.panel)) { sidebarVisibility = shows ? .all : .detailOnly }
        }
    }
}

private struct FitsWindow: ViewModifier {
    let detail: DetailEdges

    func body(content: Content) -> some View { content.padding(.trailing, detail.overflow) }
}

/// 目前看的是哪一頁，改變時收起播放列的提示
private struct PageState: Equatable {
    let selection: SidebarItem?
    let path: [Destination]
    let isSearching: Bool
    let showsPlayer: Bool

    init(_ navigation: NavigationModel) {
        selection = navigation.selection
        path = navigation.path
        isSearching = !navigation.searchText.isEmpty
        showsPlayer = navigation.showsPlayer
    }
}

/// SwiftUI 沒有全螢幕的環境值，從視窗的通知讀。一開始進入就回報，過場動畫裡才不會同時有兩顆側欄按鈕
private struct FullScreenReader: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.onChange = onChange
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) {
        probe.onChange = onChange
    }

    final class Probe: NSView {
        var onChange: ((Bool) -> Void)?
        private var tokens = [NSObjectProtocol]()

        deinit {
            tokens.forEach { NotificationCenter.default.removeObserver($0) }
        }

        // 墊在整個視窗後面，不能擋到拖曳視窗與點擊
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // 視窗一開，系統會把焦點放進側欄的搜尋欄，空白鍵就變成打字而不是播放與暫停
            DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(nil) }
            tokens.forEach { NotificationCenter.default.removeObserver($0) }
            tokens = []
            guard let window else { return }
            // 離開時要等動畫結束才回報：過場中把側欄按鈕放回工具列，視窗會卡在全螢幕大小，App 也停止回應計時器
            let states: [(Notification.Name, Bool?)] = [
                (NSWindow.willEnterFullScreenNotification, true),
                // 進出失敗時，以結束後視窗實際的狀態為準
                (NSWindow.didEnterFullScreenNotification, nil),
                (NSWindow.didExitFullScreenNotification, nil),
            ]
            tokens = states.map { name, state in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                    self?.onChange?(state ?? window?.styleMask.contains(.fullScreen) ?? false)
                }
            }
            // 還原成全螢幕啟動時不會收到通知。不能在更新畫面途中改狀態，排到下一輪
            DispatchQueue.main.async { [weak self, weak window] in
                guard let window else { return }
                self?.onChange?(window.styleMask.contains(.fullScreen))
            }
        }
    }
}

private extension AnyTransition {
    /// 舊頁會立刻讓開，從全透明開始淡入的話第一格是一片空白，看起來像閃了一下，所以從六成開始
    static let pageFade = AnyTransition.modifier(active: PageOpacity(value: 0.6), identity: PageOpacity(value: 1))
}

private struct PageOpacity: ViewModifier {
    let value: Double

    func body(content: Content) -> some View { content.opacity(value) }
}

/// 子頁面疊在主頁上，只顯示最上面一層，底下的頁面留著才能保留捲動位置。
/// 不用 NavigationStack：推入頁面時它會把同一欄的播放列一起換掉，工具列還會多一個返回鍵
struct PageStack: View {
    @EnvironmentObject private var navigation: NavigationModel

    var body: some View {
        ZStack {
            layer(isTop: navigation.path.isEmpty) {
                // 進出搜尋各淡一次；打字過程中結果直接換
                MainPage().fadesIn(on: MainPageKey(navigation), evenFromKeyboard: !navigation.searchText.isEmpty)
            }
            ForEach(Array(navigation.path.enumerated()), id: \.offset) { index, destination in
                layer(isTop: index == navigation.path.count - 1) { DestinationPage(destination: destination) }
                    // 新的一頁淡入；返回時底下那一頁已經在那裡，直接露出來
                    .transition(.asymmetric(insertion: .pageFade, removal: .identity))
            }
        }
    }

    private func layer<Content: View>(isTop: Bool, @ViewBuilder content: () -> Content) -> some View {
        content()
            .environment(\.isPageOnTop, isTop)
            .opacity(isTop ? 1 : 0)
            // 舊頁立刻讓開，兩頁的文字才不會疊在一起
            .animation(nil, value: isTop)
            .allowsHitTesting(isTop)
            .accessibilityHidden(!isTop)
    }
}

/// 子頁面沒有系統的返回鍵，自己放一個
struct BackButton: View {
    @EnvironmentObject private var navigation: NavigationModel

    var body: some View {
        Button(action: navigation.goBack) {
            Label("返回", systemImage: "chevron.left")
        }
        .buttonStyle(QuietButtonStyle())
        .keyboardShortcut("[", modifiers: .command)
        .help("返回（⌘[）")
    }
}

/// 提示列淡入，底下的頁面平順讓開。
/// 要自己觀察 model：分欄的內容在另一個 host 裡，動畫寫在 RootView 的話，提示列先換好、動畫才到，就會直接跳出來
private struct BannerStack<Page: View>: View {
    @EnvironmentObject private var model: AppModel
    @ViewBuilder let page: Page

    var body: some View {
        VStack(spacing: 0) {
            StallBanner()
            FolderAccessBanner()
            OrganizeBanner()
            page
        }
        .animation(Motion.moving(Motion.page), value: BannerState(model))
    }
}

/// 目前有哪些提示列，改變時才做動畫
private struct BannerState: Equatable {
    let isStalled: Bool
    let isDenied: Bool
    let notice: OrganizeRecord.ID?

    init(_ model: AppModel) {
        isStalled = model.isMusicStalled
        isDenied = model.folderAccessDenied
        notice = model.organizeNotice?.id
    }
}

/// 提示列右端的關閉鍵
struct BannerCloseButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.secondaryInk)
        }
        .buttonStyle(IconButtonStyle())
        .help(title)
        .accessibilityLabel(title)
    }
}

/// 本地音檔讀不到：每次換新組建，系統的「文件」授權都會消失
struct FolderAccessBanner: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if model.folderAccessDenied {
            HStack(spacing: 10) {
                Image(systemName: "lock.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text("沒有讀取「文件」資料夾的權限，本地音檔無法播放。").font(.system(size: 13, weight: .semibold))
                    Text("在系統設定的「檔案和檔案夾」允許這個 App 存取「文件」，回到這裡就會自動恢復。")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryInk)
                }
                Spacer()
                Button("打開系統設定") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(PrimaryPillStyle(isCompact: true))
                BannerCloseButton(title: "關閉") { model.dismissFolderAccess() }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Theme.ink.opacity(0.05))
            .transition(.row)
        }
    }
}

struct StallBanner: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if model.isMusicStalled {
            HStack(spacing: 10) {
                Image(systemName: "speaker.slash.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Apple Music 沒有聲音").font(.system(size: 13, weight: .semibold))
                    Text("自動重新開啟之後還是卡住。可以再手動重開一次，Music 自己的播放佇列會被清空。")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryInk)
                }
                Spacer()
                Button("稍後") { model.dismissStall() }
                    .buttonStyle(SecondaryPillStyle(isCompact: true))
                Button("重新開啟 Apple Music") { model.restartMusic() }
                    .buttonStyle(PrimaryPillStyle(isCompact: true))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Theme.ink.opacity(0.05))
            .transition(.row)
        }
    }
}

/// 主頁目前是哪一頁。搜尋中不管打了什麼都算同一頁
enum MainPageKey: Equatable {
    case search
    case page(SidebarItem)

    init(_ navigation: NavigationModel) {
        self = navigation.searchText.isEmpty ? .page(navigation.selection ?? .home) : .search
    }
}

struct MainPage: View {
    @EnvironmentObject private var navigation: NavigationModel
    @EnvironmentObject private var playlists: PlaylistStore
    @EnvironmentObject private var folderPlaylists: FolderPlaylistStore

    var body: some View {
        if !navigation.searchText.isEmpty {
            SearchResultsView(query: navigation.searchText)
        }
        else {
            switch navigation.selection ?? .home {
            case .home: HomeView()
            case .recentlyAdded: RecentlyAddedView()
            case .artists: ArtistsView()
            case .albums: AlbumsView()
            case .songs: SongsView()
            case .genres: GenresView()
            case .composers: ComposersView()
            case .compilations: CompilationsView()
            case .unmatched: UnmatchedView()
            case .localOnly: LocalOnlyView()
            case .inbox: InboxView()
            case .musicRecent: MusicRecentView()
            case .folderPlaylist(let id):
                if let playlist = folderPlaylists.playlist(id: id) {
                    FolderPlaylistView(playlist: playlist).id(id)
                }
                else {
                    ContentUnavailableView("找不到這張播放列表", systemImage: "folder").emptyInk()
                }
            case .playlist(let id):
                if let playlist = playlists.playlist(id: id) {
                    PlaylistDetailView(playlist: playlist).id(id)
                }
                else {
                    ContentUnavailableView("找不到這張播放列表", systemImage: "music.note.list").emptyInk()
                }
            case .settings: SettingsView()
            }
        }
    }
}

struct DestinationPage: View {
    let destination: Destination

    @EnvironmentObject private var model: AppModel
    @State private var backdrop: ArtworkSource?

    /// 捲上去的內容在返回列下緣淡出，不會壓到返回鍵
    private static let scrollFade: CGFloat = 14

    /// 開著的頁面要跟著索引更新，改名與合併之後才不會還拿著舊路徑
    private func current(_ category: CategoryGroup) -> CategoryGroup {
        (model.index.genres + model.index.composers).first { $0.id == category.id } ?? category
    }

    /// 返回列放在頁面上方而不是疊在捲動內容上，封面捲上去只會在返回列下緣消失；
    /// 頁首背景由這裡畫，連返回列後面一起鋪，才不會在返回列下方切出一條邊
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                BackButton()
                Spacer()
            }
            .padding(.horizontal, Theme.pagePadding)
            .padding(.vertical, 8)
            page
                .environment(\.hostsPageBackdrop, true)
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                            .frame(height: Self.scrollFade)
                        Color.black
                    }
                }
        }
        .background(alignment: .top) {
            if let backdrop { ArtworkBackdrop(source: backdrop) }
        }
        .onPreferenceChange(PageBackdropKey.self) { backdrop = $0 }
    }

    private var page: some View {
        Group {
            switch destination {
            case .album(let album): AlbumDetailView(album: model.index.albumsByID[album.id] ?? model.index.albumsByID[album.folder] ?? album)
            case .artist(let artist): ArtistDetailView(artist: model.index.artistsByName[artist.name] ?? artist)
            case .category(let category):
                let category = current(category)
                AlbumCollectionView(title: category.name, albums: category.albums)
            case .musicAlbum(let album): PlaylistDetailView(playlist: album.playlist, album: album)
            case .streamArtist(let name): StreamArtistView(name: name)
            }
        }
    }
}

struct SidebarView: View {
    @EnvironmentObject private var navigation: NavigationModel
    @EnvironmentObject private var playlists: PlaylistStore
    @EnvironmentObject private var folderPlaylists: FolderPlaylistStore
    @EnvironmentObject private var library: LocalLibrary
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var inbox: InboxModel
    /// 側欄頂端被標題列佔去的高度。全螢幕時是 0，搜尋欄會直接貼在側欄圓角面板的上緣
    @State private var topSafeArea: CGFloat = 0
    /// 列表和底部的「設定」共用一塊選取底色
    @State private var light = SelectionLight(lightsEdge: true)
    @State private var folderArrivals = RowArrivals<String>()

    /// 分組標題列比內容列往右延伸得多，+ 要往內收這麼多才會和右邊的數字對齊
    private static let headerTrailingInset: CGFloat = 17
    /// 系統 badge 的右緣離列的右緣這麼遠
    private static let countTrailingInset: CGFloat = 4.5
    /// 底部的狀態文字和分組標題的文字對齊
    private static let footerTextLeading: CGFloat = 6

    var body: some View {
        let _ = folderArrivals.follow(folderPlaylists.playlists.map(\.id), animates: Motion.unlessKeyboard(Motion.reveal).flatMap(Motion.moving) != nil)
        List(selection: selectionBinding) {
            Label("首頁", systemImage: "house")
                .selectableRow(SidebarItem.home, selection: navigation.selection)

            Section {
                Label("最近加入", systemImage: "clock")
                    .selectableRow(SidebarItem.recentlyAdded, selection: navigation.selection)
                Label("歌手", systemImage: "music.microphone")
                    .selectableRow(SidebarItem.artists, selection: navigation.selection)
                Label("專輯", systemImage: "square.stack")
                    .selectableRow(SidebarItem.albums, selection: navigation.selection)
                Label("歌曲", systemImage: "music.note")
                    .selectableRow(SidebarItem.songs, selection: navigation.selection)
                Label("類型", systemImage: "guitars")
                    .selectableRow(SidebarItem.genres, selection: navigation.selection)
                Label("作曲者", systemImage: "music.quarternote.3")
                    .selectableRow(SidebarItem.composers, selection: navigation.selection)
                Label("合輯", systemImage: "person.2")
                    .selectableRow(SidebarItem.compilations, selection: navigation.selection)
                counted(Label("未匹配曲目／專輯", systemImage: "questionmark.circle"), model.index.unmatchedTracks.count, of: .unmatched)
                    .selectableRow(SidebarItem.unmatched, selection: navigation.selection)
                counted(Label("僅本地", systemImage: "internaldrive"), model.localOnlyTracks.count, of: .localOnly)
                    .selectableRow(SidebarItem.localOnly, selection: navigation.selection)
                counted(Label("收件匣", systemImage: "tray.and.arrow.down"), inbox.reviewCount, of: .inbox)
                    .selectableRow(SidebarItem.inbox, selection: navigation.selection)
                ForEach(folderPlaylists.playlists) { playlist in
                    Label(playlist.name, systemImage: "folder")
                        .lineLimit(1)
                        .arrives(folderArrivals.isNew(playlist.id))
                        .selectableRow(SidebarItem.folderPlaylist(playlist.id), selection: navigation.selection)
                        .contextMenu {
                            Button("移除播放列表") { model.removeFolderPlaylist(playlist) }
                        }
                }
            } header: {
                HStack {
                    Text("本地音樂庫")
                    Spacer()
                    Button(action: chooseFolderPlaylist) {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    // 系統的分組標題列只有 19 點高，圓形再大上下就會被切平
                    .buttonStyle(IconButtonStyle(side: 18))
                    // 點擊區往外多出來，不把標題列撐高，+ 的位置也不變
                    .padding(-8)
                    .help("把資料夾加入成播放列表")
                    .accessibilityLabel("把資料夾加入成播放列表")
                }
                // 標題列比內容列寬，右緣幾乎貼著側欄；+ 收回到和右邊的數字同一條線
                .padding(.trailing, Self.headerTrailingInset)
                .foregroundStyle(Theme.sidebarHeading)
            }

            Section {
                Label("最近加入", systemImage: "clock")
                    .selectableRow(SidebarItem.musicRecent, selection: navigation.selection)
                ForEach(playlists.playlists) { playlist in
                    Label(playlist.name, systemImage: playlist.isSmart ? "gearshape" : "music.note.list")
                        .lineLimit(1)
                        .selectableRow(SidebarItem.playlist(playlist.id), selection: navigation.selection)
                }
            } header: {
                Text("Apple Music").foregroundStyle(Theme.sidebarHeading)
            }
        }
        .listStyle(.sidebar)
        // 只有使用者自己加入或移除的才展開收合；同步 Apple Music 帶來的直接到位
        .animation(Motion.unlessKeyboard(Motion.reveal).flatMap(Motion.moving), value: folderPlaylists.playlists.map(\.id))
        // 上下都用 Bar 而不是 Inset：列表捲到搜尋欄和底部文字後面時，系統會在邊緣把它淡掉，字才不會疊在一起
        .safeAreaBar(edge: .top, spacing: 0) {
            // 左右和列表的選取底色、設定鍵對齊；上面沒有標題列時，離面板上緣也留同樣的距離
            SidebarSearchField(text: $navigation.searchText)
                .padding(.horizontal, Theme.selectionInset)
                .padding(.top, topSafeArea < 1 ? Theme.selectionInset : 0)
                .padding(.bottom, 6)
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topSafeArea = $0 }
        .safeAreaBar(edge: .bottom, spacing: 0) { footer }
        .selectionLight(light, follows: navigation.selection)
        // 主題的側欄是由上到下的漸層，像參考色票的色條；預設主題保留系統的側欄材質
        .scrollContentBackground(Theme.isThemed ? .hidden : .automatic)
        .background {
            if Theme.isThemed { Theme.sidebarGradient.ignoresSafeArea() }
        }
    }

    private func chooseFolderPlaylist() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = String(localized: "建立播放列表")
        panel.message = String(localized: "選擇音樂庫裡的資料夾")
        panel.directoryURL = library.folders.first.map { URL(fileURLWithPath: $0) }
        guard panel.runModal() == .OK, let folder = panel.url?.path else { return }
        let prefix = LocalLibrary.pathPrefix(of: folder)
        if library.folders.contains(where: { prefix.hasPrefix(LocalLibrary.pathPrefix(of: $0)) }) {
            model.openFolderPlaylist(for: folder)
        }
        else {
            let alert = NSAlert()
            alert.messageText = String(localized: "這個資料夾不在音樂庫裡")
            alert.informativeText = String(localized: "請先到設定把它加入本地音樂資料夾。")
            alert.runModal()
        }
    }

    /// 右邊帶數字的一列。不用系統的 badge：它換數字時直接跳，不理會 contentTransition，
    /// 顏色又是分隔線的濃度，淡到看不清楚。大小和位置照系統的畫。選取底上的字一律用 ink
    private func counted(_ label: some View, _ count: Int, of item: SidebarItem) -> some View {
        HStack(spacing: 4) {
            label.lineLimit(1)
            Spacer(minLength: 0)
            if count > 0 {
                Text(count, format: .number)
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(navigation.selection == item ? Theme.ink : Theme.secondaryInk)
                    .rollsNumber(count)
                    .fixedSize()
                    .padding(.trailing, Self.countTrailingInset)
                    .transition(.opacity)
            }
        }
        .animation(Motion.unlessKeyboard(Motion.hover), value: count > 0)
        .accessibilityElement(children: .combine)
    }

    private var selectionBinding: Binding<SidebarItem?> {
        Binding {
            navigation.selection
        } set: { item in
            guard let item else { return }
            // 換頁要花一點時間，底色先出發
            light.press(item)
            navigation.open(item)
        }
    }

    private enum FooterStatus: Hashable {
        case scanning, syncing, failed(String), count
    }

    private var footerStatus: FooterStatus {
        if library.isScanning { return .scanning }
        if playlists.syncState == .syncing { return .syncing }
        if case .failed(let reason) = playlists.syncState { return .failed(reason) }
        return .count
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            settingsButton
                .overlay(alignment: .trailing) { UpdatePill() }
            HStack(spacing: 6) {
                switch footerStatus {
                case .scanning:
                    ProgressView().controlSize(.mini)
                    Text("正在掃描本地音檔")
                case .syncing:
                    ProgressView().controlSize(.mini)
                    Text("正在同步 Apple Music")
                case .failed(let reason):
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(reason).lineLimit(2)
                case .count:
                    Text("\(library.tracks.count) 首本地音檔").rewords(on: library.tracks.count)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .swaps(on: footerStatus, alignment: .leading)
            .font(.system(size: 11))
            .foregroundStyle(Theme.secondaryInk)
            .padding(.horizontal, Self.footerTextLeading)
        }
        .padding(.horizontal, Theme.selectionInset)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    /// 和列表選到的列同一個底色、高度與內距
    private var settingsButton: some View {
        let isSelected = navigation.selection == .settings
        return Button {
            light.press(SidebarItem.settings)
            navigation.open(.settings)
        } label: {
            Label("設定", systemImage: "gearshape")
                .labelStyle(SidebarLabelStyle())
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink)
                .padding(.leading, Theme.sidebarIconLeading)
                .frame(maxWidth: .infinity, minHeight: Theme.selectionHeight, alignment: .leading)
                .background { LightSpot(SidebarItem.settings) }
                .background { LightField(watchesPointer: true) }
                .contentShape(Rectangle())
        }
        .buttonStyle(BareButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 側欄列表外的圖示加文字：圖示放在固定寬的欄裡，和列表的列對齊
struct SidebarLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Theme.sidebarIconSpacing) {
            configuration.icon
                .frame(width: Theme.sidebarIconWidth)
            configuration.title
        }
    }
}

/// 工具列隱藏後系統的搜尋欄不一定還在，自己畫一個行為才固定。設定頁的目錄也用它
struct SidebarSearchField: View {
    @Binding var text: String
    var prompt: LocalizedStringKey = "搜尋"
    /// ⌘F 只能給一個搜尋欄，留給側欄
    var focusesOnCommandF = true
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: Theme.sidebarIconSpacing) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryInk)
                .frame(width: Theme.sidebarIconWidth)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($isFocused)
                .onExitCommand {
                    text = ""
                    isFocused = false
                }
            SearchClearButton(text: $text)
        }
        .padding(.leading, Theme.sidebarIconLeading)
        .padding(.trailing, 4)
        .fieldSurface(isFocused: isFocused)
        .contentShape(Rectangle())
        // 點到放大鏡或邊緣也能開始輸入
        .onTapGesture { isFocused = true }
        .background {
            if focusesOnCommandF {
                Button("") { isFocused = true }
                    .keyboardShortcut("f", modifiers: .command)
                    .opacity(0)
            }
        }
    }
}
