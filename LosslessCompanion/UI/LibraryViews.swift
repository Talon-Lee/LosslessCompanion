//
//  LibraryViews.swift
//  LosslessCompanion
//

import SwiftUI

let albumGridColumns = [GridItem(.adaptive(minimum: 158, maximum: 210), spacing: 22, alignment: .topLeading)]

struct AlbumCard: View {
    let album: AlbumGroup

    @EnvironmentObject private var navigation: NavigationModel
    @EnvironmentObject private var model: AppModel
    @State private var isHovering = false

    private static let side: CGFloat = 170

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                ArtworkView(source: .local(album.representative), side: Self.side, radius: Theme.artworkRadius)
                if isHovering {
                    Button {
                        model.play(tracks: album.tracks)
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.onAccent)
                            .frame(width: 32, height: 32)
                            .background(Theme.accent, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(9)
                }
            }
            .frame(width: Self.side, height: Self.side)
            .shadow(color: .black.opacity(0.14), radius: 6, y: 3)

            Text(album.title)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
            ArtistLink(name: album.artist)
        }
        .frame(width: Self.side, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture { navigation.open(.album(album)) }
        .contextMenu {
            Button("下一首播放") { model.playNext(tracks: album.tracks) }
            Button("加入待播清單") { model.enqueue(tracks: album.tracks) }
            let pending = album.tracks.filter { model.index.unmatchedPaths.contains($0.path) }
            if !pending.isEmpty {
                Button("校閱 \(pending.count) 首未匹配曲目") { navigation.review(pending) }
            }
            Divider()
            AlbumFileActions(album: album)
        }
    }
}

struct PlaylistCard: View {
    let playlist: MusicPlaylist

    @EnvironmentObject private var navigation: NavigationModel
    @EnvironmentObject private var model: AppModel

    private static let side: CGFloat = 170

    var body: some View {
        let coverage = model.coverage(of: playlist)
        VStack(alignment: .leading, spacing: 6) {
            PlaylistCover(sources: model.coverSources(for: playlist), side: Self.side)
                .shadow(color: .black.opacity(0.14), radius: 6, y: 3)
            Text(playlist.name)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
            Text(coverage.matched > 0 ? "本地 \(coverage.matched) / \(coverage.total) 首" : "\(coverage.total) 首歌曲")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: Self.side, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { navigation.open(.playlist(playlist.id)) }
    }
}

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var playlists: PlaylistStore
    @EnvironmentObject private var library: LocalLibrary

    private static let recentLimit = 14

    private var recentAlbums: [AlbumGroup] {
        Array(model.index.recent.prefix(Self.recentLimit))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                PageTitle(title: String(localized: "首頁"))

                HomeCoverage()

                if !playlists.playlists.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeading(title: String(localized: "你的 Apple Music 播放列表"))
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 22) {
                                ForEach(playlists.playlists) { PlaylistCard(playlist: $0) }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    SectionHeading(title: String(localized: "最近加入的本地專輯"))
                    AlbumGrid(albums: recentAlbums, fixedTileWidth: 170)
                }
            }
            .padding(Theme.pagePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 全部曲目排第一，接著是自己的播放列表，由左往右。完全沒有本地檔案的不顯示
private struct HomeCoverage: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var playlists: PlaylistStore

    private var rings: [(id: String, title: String, coverage: PlaylistCoverage)] {
        let own = playlists.playlists.filter { !$0.isSubscription }
        let all = [(id: "all", title: String(localized: "全部曲目"), coverage: model.libraryCoverage)]
        return (all + own.map { (id: $0.id, title: $0.name, coverage: model.coverage(of: $0)) }).filter { $0.coverage.matched > 0 }
    }

    var body: some View {
        let rings = rings
        if !rings.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading(title: String(localized: "已配對曲目"))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 22) {
                        ForEach(rings, id: \.id) { ring in
                            VStack(spacing: 8) {
                                CoverageRing(coverage: ring.coverage, title: nil)
                                Text(ring.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                                    .frame(width: CoverageRing.side)
                            }
                        }
                    }
                }
            }
        }
    }
}

struct AlbumsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @State private var filter = FormatFilter.all
    @State private var query = PreviewQuery.initial

    var body: some View {
        let albums = settings.albumSort.sorted(model.searching(model.albums.filter { filter.matches($0) }, query))
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.pageSpacing) {
                PageHeader(title: String(localized: "專輯")) {
                    PlaylistSearchField(text: $query, prompt: "在專輯中搜尋")
                    ExportPageButton(title: filter == .all ? String(localized: "全部專輯") : String(localized: "專輯 \(filter.title)"), albums: albums)
                    FormatFilterMenu(filter: $filter)
                    Menu {
                        Picker("排序方式", selection: $settings.albumSort) {
                            ForEach(AlbumSortKey.allCases) { key in
                                Text(key.title).tag(key)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } label: {
                        PageMenuLabel(title: settings.albumSort.title, systemImage: "arrow.up.arrow.down")
                    }
                    .pageMenuStyle()
                    .help("排序方式")
                    .accessibilityLabel("排序方式")
                }
                if albums.isEmpty && !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .frame(maxWidth: .infinity)
                }
                else if albums.isEmpty && filter != .all {
                    NoFormatMatches(filter: filter)
                }
                else if settings.albumSort == .sampleRate {
                    AlbumRateSections(albums: albums)
                }
                else {
                    AlbumGrid(albums: albums)
                }
            }
            .padding(Theme.pagePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 依取樣率分段顯示專輯
struct AlbumRateSections: View {
    let albums: [AlbumGroup]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 30) {
            ForEach(LibraryBrowser.rateGroups(from: albums)) { group in
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        SectionHeading(title: group.title)
                        Text("\(group.albums.count) 張")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    AlbumGrid(albums: group.albums)
                }
            }
        }
    }
}

/// 選項取自音樂庫裡實際有的規格，不列出用不到的。
/// 選單點一下就會關上，複選要連續勾好幾項，所以用浮動視窗
struct FormatFilterMenu: View {
    @Binding var filter: FormatFilter

    @EnvironmentObject private var library: LocalLibrary
    @State private var showsOptions = false

    private static let columns = [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)]

    private var label: String {
        switch filter.titles.count {
        case 0: return String(localized: "全部規格")
        case 1: return filter.title
        default: return String(localized: "已選 \(filter.titles.count) 項規格")
        }
    }

    var body: some View {
        Button {
            showsOptions.toggle()
        } label: {
            PageMenuLabel(title: label, systemImage: "line.3.horizontal.decrease")
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(filter == .all ? String(localized: "依規格篩選") : filter.title)
        .accessibilityLabel("依規格篩選")
        .popover(isPresented: $showsOptions, arrowEdge: .bottom) { options }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("依規格篩選")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("清除") { filter = .all }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .disabled(filter == .all)
            }
            section("等級", FormatFilter.Tier.allCases, in: \.tiers) { $0.title }
            section("取樣率", Set(library.tracks.map(\.sampleRate)).sorted(), in: \.sampleRates) { Format.sampleRate($0) }
            section("位元深度", Set(library.tracks.map(\.bitsPerSample)).sorted(), in: \.bitDepths, title: FormatFilter.title(bits:))
            section("檔案類型", Set(library.tracks.map(FormatFilter.fileType)).sorted(), in: \.fileTypes) { $0 }
        }
        .padding(14)
        .frame(width: 270)
    }

    private func section<Value: Hashable>(_ heading: LocalizedStringKey, _ values: [Value],
                                          in selection: WritableKeyPath<FormatFilter, Set<Value>>,
                                          title: @escaping (Value) -> String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(heading)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 6) {
                ForEach(values, id: \.self) { value in
                    Toggle(title(value), isOn: isSelected(value, in: selection))
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12))
                }
            }
        }
    }

    private func isSelected<Value: Hashable>(_ value: Value, in selection: WritableKeyPath<FormatFilter, Set<Value>>) -> Binding<Bool> {
        Binding {
            filter[keyPath: selection].contains(value)
        } set: { isOn in
            if isOn { filter[keyPath: selection].insert(value) }
            else { filter[keyPath: selection].remove(value) }
        }
    }
}

struct NoFormatMatches: View {
    let filter: FormatFilter

    var body: some View {
        ContentUnavailableView("沒有符合「\(filter.title)」的檔案", systemImage: "line.3.horizontal.decrease")
            .frame(maxWidth: .infinity)
    }
}

struct AlbumGrid: View {
    let albums: [AlbumGroup]
    /// 固定欄寬：首頁要和上面一排播放列表卡片對齊同樣的欄
    var fixedTileWidth: CGFloat?

    var body: some View {
        LazyVGrid(columns: fixedTileWidth.map { [GridItem(.adaptive(minimum: $0, maximum: $0), spacing: 22, alignment: .topLeading)] } ?? albumGridColumns,
                  alignment: .leading, spacing: 24) {
            ForEach(albums) { AlbumCard(album: $0) }
        }
    }
}

/// 歌手、類型、作曲者點進去都是一組專輯
struct AlbumCollectionView: View {
    let title: String
    let albums: [AlbumGroup]

    @EnvironmentObject private var model: AppModel
    @State private var query = PreviewQuery.initial

    private var tracks: [LibraryTrack] { albums.flatMap(\.tracks) }

    var body: some View {
        let shown = model.searching(albums, query)
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.pageSpacing) {
                PageHeader(title: title) {
                    PlaylistSearchField(text: $query, prompt: "在專輯中搜尋")
                    ExportPageButton(title: title, albums: albums)
                }
                HStack(spacing: 10) {
                    Button {
                        model.play(tracks: tracks)
                    } label: {
                        Label("播放", systemImage: "play.fill")
                    }
                    .buttonStyle(PrimaryPillStyle())
                    .fixedSize()
                    Button {
                        model.play(tracks: tracks, shuffled: true)
                    } label: {
                        Label("隨機播放", systemImage: "shuffle")
                    }
                    .buttonStyle(SecondaryPillStyle())
                    .fixedSize()
                    Text("\(albums.count) 張專輯，\(tracks.count) 首歌曲")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                }
                if shown.isEmpty, !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .frame(maxWidth: .infinity)
                }
                else {
                    AlbumGrid(albums: shown)
                }
            }
            .padding(Theme.pagePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct RecentlyAddedView: View {
    @EnvironmentObject private var model: AppModel
    @State private var query = PreviewQuery.initial

    var body: some View {
        let albums = model.searching(model.index.recent, query)
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.pageSpacing) {
                PageHeader(title: String(localized: "最近加入")) {
                    PlaylistSearchField(text: $query, prompt: "在專輯中搜尋")
                    ExportPageButton(title: String(localized: "最近加入"), albums: albums)
                }
                if albums.isEmpty, !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .frame(maxWidth: .infinity)
                }
                else {
                    AlbumGrid(albums: albums)
                }
            }
            .padding(Theme.pagePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Music 資料庫最近加入的專輯，串流歌曲也在內；有本地檔案的播放時走獨佔
struct MusicRecentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.pageSpacing) {
                PageTitle(title: String(localized: "Apple Music 最近加入"))
                if model.index.recentMusic.isEmpty {
                    ContentUnavailableView("還沒有同步 Apple Music 資料庫", systemImage: "clock")
                        .frame(maxWidth: .infinity)
                }
                else {
                    LazyVGrid(columns: albumGridColumns, alignment: .leading, spacing: 24) {
                        ForEach(model.index.recentMusic) { MusicAlbumCard(album: $0) }
                    }
                }
            }
            .padding(Theme.pagePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct MusicAlbumCard: View {
    let album: MusicAlbum

    @EnvironmentObject private var navigation: NavigationModel
    @EnvironmentObject private var model: AppModel
    @State private var isHovering = false

    private static let side: CGFloat = 170

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                ArtworkView(source: model.coverSources(for: album.playlist, limit: 1).first ?? .none,
                            side: Self.side, radius: Theme.artworkRadius)
                if isHovering {
                    Button {
                        model.play(album.playlist)
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.onAccent)
                            .frame(width: 32, height: 32)
                            .background(Theme.accent, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(9)
                }
            }
            .frame(width: Self.side, height: Self.side)
            .shadow(color: .black.opacity(0.14), radius: 6, y: 3)

            Text(album.title)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
            Text(album.artist)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: Self.side, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture { navigation.open(.musicAlbum(album)) }
        .contextMenu {
            Button("下一首播放") { model.playNext(album.playlist.entries, in: album.playlist) }
            Button("加入待播清單") { model.enqueue(album.playlist.entries, in: album.playlist) }
            if let local = album.playlist.entries.lazy.compactMap({ model.localAlbum(for: $0) }).first {
                Divider()
                Button("前往本地專輯") { navigation.open(.album(local)) }
            }
        }
    }
}

struct CompilationsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var query = PreviewQuery.initial

    var body: some View {
        let albums = model.searching(model.index.compilations, query)
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.pageSpacing) {
                PageHeader(title: String(localized: "合輯")) {
                    PlaylistSearchField(text: $query, prompt: "在專輯中搜尋")
                    ExportPageButton(title: String(localized: "合輯"), albums: albums)
                }
                if model.index.compilations.isEmpty {
                    ContentUnavailableView("沒有合輯", systemImage: "person.2")
                        .frame(maxWidth: .infinity)
                }
                else if albums.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .frame(maxWidth: .infinity)
                }
                else {
                    AlbumGrid(albums: albums)
                }
            }
            .padding(Theme.pagePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct GroupRow: View {
    let artwork: ArtworkSource
    let title: String
    let subtitle: String
    let index: Int
    var artworkRadius: CGFloat = 6

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(source: artwork, side: 40, radius: artworkRadius)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .frame(height: 54)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(index.isMultiple(of: 2) ? Theme.ink.opacity(0.035) : .clear)
        }
        .contentShape(Rectangle())
    }
}

/// 類型與作曲者清單
struct CategoryListView: View {
    let title: String
    let groups: [CategoryGroup]
    let emptyMessage: String

    /// 搜尋框的提示文字，類型與作曲者不同
    var searchPrompt: LocalizedStringKey = "在類型中搜尋"

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: NavigationModel
    @State private var query = PreviewQuery.initial

    var body: some View {
        let shown = model.searching(groups, query)
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.pageSpacing) {
                PageHeader(title: title) {
                    PlaylistSearchField(text: $query, prompt: searchPrompt)
                }
                if groups.isEmpty {
                    ContentUnavailableView(emptyMessage, systemImage: "music.note.list")
                        .frame(maxWidth: .infinity)
                }
                else if shown.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .frame(maxWidth: .infinity)
                }
                LazyVStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, group in
                        Button {
                            navigation.open(.category(group))
                        } label: {
                            GroupRow(artwork: .local(group.albums[0].representative), title: group.name,
                                     subtitle: String(localized: "\(group.albums.count) 張專輯，\(group.trackCount) 首歌曲"), index: index)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(Theme.pagePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct GenresView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        CategoryListView(title: String(localized: "類型"), groups: model.index.genres, emptyMessage: String(localized: "沒有類型資料"))
    }
}

struct ComposersView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        CategoryListView(title: String(localized: "作曲者"), groups: model.index.composers, emptyMessage: String(localized: "沒有作曲者資料"),
                         searchPrompt: "在作曲者中搜尋")
    }
}

/// 在 Music 資料庫裡找不到對應歌曲的本地檔案，可以在這裡手動校閱
struct UnmatchedView: View {
    private enum Mode: CaseIterable, Identifiable {
        case albums
        case tracks
        case duplicates
        case reviewed

        var id: Self { self }

        var title: String {
            switch self {
            case .albums: return String(localized: "專輯")
            case .tracks: return String(localized: "曲目")
            case .duplicates: return String(localized: "重複檔案")
            case .reviewed: return String(localized: "已校閱")
            }
        }
    }

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var playlists: PlaylistStore
    @EnvironmentObject private var navigation: NavigationModel
    @State private var mode = Mode.albums

    @State private var query = PreviewQuery.initial

    private var tracks: [LibraryTrack] { model.index.unmatchedTracks }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.pageSpacing) {
                PageTitle(title: String(localized: "未匹配曲目／專輯"))
                Text(summary)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Picker("檢視方式", selection: $mode) {
                        ForEach(Mode.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    if mode == .albums || mode == .tracks {
                        PlaylistSearchField(text: $query, prompt: "在此頁搜尋")
                    }
                    Spacer()
                    if mode == .albums {
                        ExportPageButton(title: String(localized: "未匹配專輯"), albums: model.index.unmatchedAlbums)
                    }
                    if mode == .tracks { LocalTrackSortMenu(sortKey: Self.sortKey) }
                    Button {
                        navigation.review(model.reviewQueue)
                    } label: {
                        Label("開始校閱", systemImage: "checklist")
                    }
                    .buttonStyle(PrimaryPillStyle())
                    .fixedSize()
                    .disabled(model.reviewQueue.isEmpty || playlists.library.isEmpty)
                }

                switch mode {
                case .albums:
                    let albums = model.searching(model.index.unmatchedAlbums, query)
                    if albums.isEmpty, !query.isEmpty { searchEmpty }
                    else { AlbumGrid(albums: AlbumSortKey.title.sorted(albums)) }
                case .tracks:
                    let shown = model.searching(tracks, query)
                    if shown.isEmpty, !query.isEmpty { searchEmpty }
                    else { LocalTrackList(tracks: shown, sortKey: Self.sortKey, showsSortMenu: false) }
                case .duplicates:
                    DuplicateList()
                case .reviewed:
                    ReviewedList()
                }
            }
            .padding(Theme.pagePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private static let sortKey = "local.unmatched"

    private var searchEmpty: some View {
        ContentUnavailableView.search(text: query)
            .frame(maxWidth: .infinity)
    }

    private var summary: String {
        if playlists.library.isEmpty { return String(localized: "同步 Apple Music 資料庫後才能比對。請開啟 Apple Music。") }
        let suggested = model.reviewScores.keys.filter { model.duplicates[$0] == nil }.count
        var parts = [String(localized: "\(tracks.count) 首、\(model.index.unmatchedAlbums.count) 張專輯在 Apple Music 資料庫裡找不到相同的歌曲")]
        if suggested > 0 { parts.append(String(localized: "\(suggested) 首有相近的候選")) }
        if !model.duplicates.isEmpty { parts.append(String(localized: "\(model.duplicates.count) 首是重複檔案")) }
        return parts.joined(separator: String(localized: "，")) + String(localized: "。")
    }
}

/// Apple Music 裡找不到相近歌曲的本地音樂，以及使用者標記為僅本地的歌
struct LocalOnlyView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("localOnly.viewMode") private var mode = Mode.tracks
    @State private var query = PreviewQuery.initial

    private enum Mode: String, CaseIterable, Identifiable {
        case tracks
        case albums

        var id: Self { self }

        var title: String {
            switch self {
            case .tracks: return String(localized: "歌曲")
            case .albums: return String(localized: "專輯")
            }
        }
    }

    private var marked: [String] {
        model.localOnlyTracks.map(\.path).filter { model.review.decisions.localOnly.contains($0) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.pageSpacing) {
                PageTitle(title: String(localized: "僅本地"))
                HStack(alignment: .firstTextBaseline) {
                    Text("Apple Music 裡找不到相近歌曲的本地音樂，以及你標記為僅本地的歌。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if !model.localOnlyTracks.isEmpty {
                        PlaylistSearchField(text: $query, prompt: "在此頁搜尋")
                    }
                    Picker("檢視方式", selection: $mode) {
                        ForEach(Mode.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    if !marked.isEmpty {
                        Button("取消全部標記（\(marked.count)）") { model.review.undo(marked) }
                            .controlSize(.small)
                    }
                    if mode == .tracks, !model.localOnlyTracks.isEmpty { LocalTrackSortMenu(sortKey: "local.localOnly") }
                }
                if model.localOnlyTracks.isEmpty {
                    ContentUnavailableView("沒有僅本地的曲目", systemImage: "internaldrive")
                        .frame(maxWidth: .infinity)
                }
                else if mode == .albums {
                    let albums = model.searching(model.localOnlyAlbums, query)
                    if albums.isEmpty, !query.isEmpty { ContentUnavailableView.search(text: query).frame(maxWidth: .infinity) }
                    else { AlbumGrid(albums: AlbumSortKey.title.sorted(albums)) }
                }
                else {
                    let shown = model.searching(model.localOnlyTracks, query)
                    if shown.isEmpty, !query.isEmpty { ContentUnavailableView.search(text: query).frame(maxWidth: .infinity) }
                    else { LocalTrackList(tracks: shown, sortKey: "local.localOnly", showsSortMenu: false) }
                }
            }
            .padding(Theme.pagePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 同一首歌的另一份檔案。Apple Music 歌單只會用已配對的那一份，這裡的檔案仍然可以直接播放
struct DuplicateList: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: NavigationModel

    private var tracks: [LibraryTrack] {
        model.index.unmatchedTracks.filter { model.duplicates[$0.path] != nil }
    }

    var body: some View {
        if tracks.isEmpty {
            ContentUnavailableView("沒有重複檔案", systemImage: "doc.on.doc")
                .frame(maxWidth: .infinity)
        }
        else {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("歌單已經使用另一份檔案。要改用這一份，請按「校閱」。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("全部標記為僅本地") { model.review.markLocalOnly(tracks) }
                }
                LazyVStack(spacing: 0) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        if let kept = model.duplicates[track.path] {
                            DuplicateRow(track: track, kept: kept, index: index)
                        }
                    }
                }
            }
        }
    }
}

private struct DuplicateRow: View {
    let track: LibraryTrack
    let kept: LibraryTrack
    let index: Int

    @EnvironmentObject private var navigation: NavigationModel

    private func spec(_ track: LibraryTrack) -> String {
        Format.quality(rate: track.sampleRate, bits: track.bitsPerSample)
    }

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(source: .local(track), side: 38)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(track.title)（\(spec(track))）")
                    .font(.system(size: 13))
                    .lineLimit(1)
                Text("使用中：\(kept.url.lastPathComponent)（\(spec(kept))）")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([track.url])
            } label: {
                Image(systemName: "arrow.up.forward.app")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("在 Finder 中顯示")
            .accessibilityLabel("在 Finder 中顯示")
            Button("校閱") { navigation.review([track]) }
                .controlSize(.small)
        }
        .padding(.horizontal, TrackColumns.horizontalPadding)
        .frame(height: Theme.rowHeight)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(index.isMultiple(of: 2) ? Theme.ink.opacity(0.035) : .clear)
        }
    }
}

/// 手動連結與標記為僅本地的曲目，每一筆都可以復原
private struct ReviewedList: View {
    @EnvironmentObject private var model: AppModel

    private var tracks: [LibraryTrack] { model.index.linkedTracks + model.index.localOnlyTracks }

    var body: some View {
        if tracks.isEmpty {
            ContentUnavailableView("還沒有校閱過的曲目", systemImage: "checklist")
                .frame(maxWidth: .infinity)
        }
        else {
            LazyVStack(spacing: 0) {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    ReviewedRow(track: track, index: index)
                }
            }
        }
    }
}

private struct ReviewedRow: View {
    let track: LibraryTrack
    let index: Int

    @EnvironmentObject private var model: AppModel

    private var detail: String {
        if case .linked(let link) = model.reviewStatus(of: track) {
            return String(localized: "已連結到 \(link.title) — \(link.artist)")
        }
        return String(localized: "僅本地")
    }

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(source: .local(track), side: 38)
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button("復原") { model.review.undo(track.path) }
                .controlSize(.small)
        }
        .padding(.horizontal, TrackColumns.horizontalPadding)
        .frame(height: Theme.rowHeight)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(index.isMultiple(of: 2) ? Theme.ink.opacity(0.035) : .clear)
        }
    }
}

struct AlbumDetailView: View {
    let album: AlbumGroup

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: NavigationModel

    @State private var totalBytes: Int64?

    private var pendingReview: [LibraryTrack] {
        album.tracks.filter { model.index.unmatchedPaths.contains($0.path) }
    }

    private var footerText: String? {
        let years = Set(album.tracks.compactMap(\.year).filter { $0 > 0 })
        var parts = [String]()
        if let first = years.min(), let last = years.max() {
            parts.append(first == last ? String(first) : "\(first)–\(last)")
        }
        if let totalBytes { parts.append(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    nonisolated private static func fileSize(of tracks: [LibraryTrack]) -> Int64 {
        tracks.reduce(into: Int64(0)) { sum, track in
            sum += Int64((try? track.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.pageSpacing) {
                DetailHeader(title: album.title) {
                    ArtworkView(source: .local(album.representative), side: Theme.coverSide, radius: Theme.artworkRadius)
                } details: {
                    ArtistLink(name: album.artist, font: .system(size: 15, weight: .medium))
                    Text("\(album.tracks.count) 首歌曲，\(Format.longDuration(album.totalDuration))，\(Format.sampleRates(album.sampleRates)) / \(album.bestFormat.bits)-bit")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                } actions: {
                    Button {
                        model.play(tracks: album.tracks)
                    } label: {
                        Label("播放", systemImage: "play.fill")
                    }
                    .buttonStyle(PrimaryPillStyle())
                    .fixedSize()
                    Button {
                        model.play(tracks: album.tracks, shuffled: true)
                    } label: {
                        Label("隨機播放", systemImage: "shuffle")
                    }
                    .buttonStyle(SecondaryPillStyle())
                    .fixedSize()
                    MoreMenu {
                        Button("下一首播放") { model.playNext(tracks: album.tracks) }
                        Button("加入待播清單") { model.enqueue(tracks: album.tracks) }
                        if !pendingReview.isEmpty {
                            Button("校閱 \(pendingReview.count) 首未匹配曲目") { navigation.review(pendingReview) }
                        }
                        if let musicAlbum = album.tracks.lazy.compactMap({ model.musicAlbum(for: $0) }).first {
                            Button("前往 Apple Music 專輯") { navigation.open(.musicAlbum(musicAlbum)) }
                        }
                        Divider()
                        AlbumFileActions(album: album)
                        Button("在 Finder 中顯示") {
                            NSWorkspace.shared.activateFileViewerSelecting(Array(Set(album.tracks.map(\.folder))).map { URL(fileURLWithPath: $0) })
                        }
                    }
                }

                LocalTrackList(tracks: album.tracks)
                if let footerText {
                    Text(footerText)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(Theme.pagePadding)
        }
        .task(id: album.id) {
            let tracks = album.tracks
            totalBytes = nil
            totalBytes = await Task.detached(priority: .utility) { Self.fileSize(of: tracks) }.value
        }
        .pageBackdrop(.local(album.representative))
    }
}

struct ArtistsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: NavigationModel
    @State private var query = PreviewQuery.initial

    var body: some View {
        let artists = model.searching(model.artists, query)
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.pageSpacing) {
                PageHeader(title: String(localized: "歌手")) {
                    PlaylistSearchField(text: $query, prompt: "在歌手中搜尋")
                }
                if artists.isEmpty, !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .frame(maxWidth: .infinity)
                }
                LazyVStack(spacing: 0) {
                    ForEach(Array(artists.enumerated()), id: \.element.id) { index, artist in
                        Button {
                            navigation.open(.artist(artist))
                        } label: {
                            GroupRow(artwork: .local(artist.albums[0].representative), title: artist.name,
                                     subtitle: String(localized: "\(artist.albums.count) 張專輯，\(artist.trackCount) 首歌曲"), index: index, artworkRadius: 20)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(Theme.pagePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct SongsView: View {
    @EnvironmentObject private var library: LocalLibrary
    @EnvironmentObject private var model: AppModel
    @State private var filter = FormatFilter.all
    @State private var query = PreviewQuery.initial

    private static let sortKey = "local.songs"

    var body: some View {
        let tracks = model.searching(library.tracks.filter { filter.matches($0) }, query)
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.pageSpacing) {
                PageHeader(title: String(localized: "歌曲")) {
                    PlaylistSearchField(text: $query, prompt: "在歌曲中搜尋")
                    LocalTrackSortMenu(sortKey: Self.sortKey)
                    FormatFilterMenu(filter: $filter)
                }
                if tracks.isEmpty && !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .frame(maxWidth: .infinity)
                }
                else if tracks.isEmpty && filter != .all {
                    NoFormatMatches(filter: filter)
                }
                else {
                    LocalTrackList(tracks: tracks, sortKey: Self.sortKey, showsSortMenu: false)
                }
            }
            .padding(Theme.pagePadding)
        }
    }
}

/// 放在頁面控制列的本地曲目排序選單，和 LocalTrackList 共用同一個設定
struct LocalTrackSortMenu: View {
    let sortKey: String

    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        TrackSortMenu(sort: Binding(get: { settings.trackSort(for: sortKey) },
                                    set: { settings.setTrackSort($0, for: sortKey) }),
                      originalTitle: String(localized: "專輯順序"), keys: TrackSortKey.localSelectable)
    }
}

/// 本地歌曲列表；雙擊或點封面從該首開始播放整份清單。傳入 sortKey 才能排序
struct LocalTrackList: View {
    let tracks: [LibraryTrack]
    var sortKey: String?
    /// 頁面自己在控制列放排序選單時關掉
    var showsSortMenu = true

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var navigation: NavigationModel
    @EnvironmentObject private var playCounts: PlayCountStore

    private var sort: Binding<TrackSort>? {
        sortKey.map { key in
            Binding(get: { settings.trackSort(for: key) }, set: { settings.setTrackSort($0, for: key) })
        }
    }

    var body: some View {
        let ordered = sort.map { model.sortedTracks(tracks, by: $0.wrappedValue) } ?? tracks
        TrackListView(rows: rows(ordered), showsSortMenu: showsSortMenu, sort: sort, sortKeys: TrackSortKey.localSelectable) { row in
            model.play(tracks: ordered, from: ordered[row.index])
        } menu: { row in
            Button("播放") { model.play(tracks: ordered, from: ordered[row.index]) }
            Button("下一首播放") { model.playNext(tracks: [ordered[row.index]]) }
            Button("加入待播清單") { model.enqueue(tracks: [ordered[row.index]]) }
            if let musicAlbum = model.musicAlbum(for: ordered[row.index]) {
                Button("前往 Apple Music 專輯") { navigation.open(.musicAlbum(musicAlbum)) }
            }
            Divider()
            Button("整理檔案…") {
                let track = ordered[row.index]
                navigation.organizeRequest = OrganizeSheetRequest(title: track.title, tracks: [track])
            }
            Button("在 Finder 中顯示") {
                NSWorkspace.shared.activateFileViewerSelecting([ordered[row.index].url])
            }
            reviewItems(for: ordered[row.index])
        }
    }

    @ViewBuilder
    private func reviewItems(for track: LibraryTrack) -> some View {
        switch model.reviewStatus(of: track) {
        case .automatic:
            EmptyView()
        case .unmatched:
            Divider()
            Button("校閱配對…") { navigation.review([track]) }
            Button("標記為僅本地") { model.review.markLocalOnly(track) }
        case .linked, .localOnly:
            Divider()
            Button("復原校閱") { model.review.undo(track.path) }
        }
    }

    private func rows(_ tracks: [LibraryTrack]) -> [TrackRowModel] {
        tracks.enumerated().map { index, track in
            TrackRowModel(id: track.path, index: index, title: track.title, artist: track.artist, album: track.album,
                          duration: track.duration, artwork: .local(track),
                          quality: (track.sampleRate, track.bitsPerSample), isStreamOnly: false, isDimmed: false,
                          isFavorite: model.favoritePaths.contains(track.path),
                          playCount: playCounts.count(for: track.path))
        }
    }
}
