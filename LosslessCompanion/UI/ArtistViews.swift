//
//  ArtistViews.swift
//  LosslessCompanion
//
//  歌手頁檢視與管理一位歌手在硬碟上的所有檔案，包含別人專輯裡的客串與合輯歌曲。
//

import AppKit
import SwiftUI

/// 歌手名稱。合輯的「群星」不是一位歌手，沒有歌手頁，只顯示文字
struct ArtistLink: View {
    let name: String
    var font = Font.system(size: 12)
    var color = Theme.secondaryInk

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: NavigationModel
    @State private var isHovering = false

    private var label: some View {
        Text(name)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
    }

    /// 本地有這位歌手就去本地歌手頁；只在 Apple Music 資料庫裡有，去串流歌手頁
    private var destination: Destination? {
        if let artist = model.localArtist(named: name) { return .artist(artist) }
        return model.streamArtist(named: name) == nil ? nil : .streamArtist(name)
    }

    var body: some View {
        if let destination {
            Button {
                // 播放頁也用這個連結，先收起來才看得到歌手頁
                navigation.showsPlayer = false
                navigation.open(destination)
            } label: {
                label.underline(isHovering)
            }
            .buttonStyle(.plain)
            .tracksHover($isHovering)
            .help("前往歌手頁面")
            .accessibilityLabel("前往歌手 \(name)")
        }
        else {
            label
        }
    }
}

private enum ArtistPageMode: String, CaseIterable, Identifiable {
    case albums, tracks, folders, appleMusic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .albums: return String(localized: "專輯")
        case .tracks: return String(localized: "歌曲")
        case .folders: return String(localized: "檔案位置")
        case .appleMusic: return String(localized: "Apple Music")
        }
    }
}

/// 歌手頁專輯的排序。年份不明的排在最後
enum ArtistAlbumSort: String, CaseIterable, Identifiable {
    case newest, oldest, name

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newest: return String(localized: "依年份（新到舊）")
        case .oldest: return String(localized: "依年份（舊到新）")
        case .name: return String(localized: "依名稱")
        }
    }

    func sorted(_ albums: [AlbumGroup]) -> [AlbumGroup] {
        sorted(albums, year: \.year, title: \.title, id: \.id)
    }

    func sorted(_ albums: [MusicAlbum]) -> [MusicAlbum] {
        sorted(albums, year: \.year, title: \.title, id: \.id)
    }

    private func sorted<Album>(_ albums: [Album], year: (Album) -> Int, title: (Album) -> String,
                               id: (Album) -> String) -> [Album] {
        albums.sorted { lhs, rhs in
            switch self {
            case .name:
                break
            case .newest, .oldest:
                let (first, second) = (year(lhs), year(rhs))
                if first != second {
                    if first == 0 || second == 0 { return first != 0 }
                    return self == .newest ? first > second : first < second
                }
            }
            let order = title(lhs).localizedStandardCompare(title(rhs))
            return order != .orderedSame ? order == .orderedAscending : id(lhs) < id(rhs)
        }
    }
}

struct ArtistDetailView: View {
    let artist: ArtistGroup

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: NavigationModel
    @AppStorage("artist.mode") private var storedMode = ArtistPageMode.albums
    @AppStorage("artist.albumSort") private var albumSort = ArtistAlbumSort.newest
    @State private var filter = FormatFilter.all
    @State private var query = PreviewQuery.initial

    private static let sortKey = "local.artist"

    private var tracks: [LibraryTrack] { model.searching(artist.allTracks.filter(filter.matches), query) }
    /// 輸出打包等動作用，不受搜尋影響
    private var albums: [AlbumGroup] { artist.albums.filter { filter.matches($0) } }
    private var shownAlbums: [AlbumGroup] { model.searching(albums, query) }
    private var guestTracks: [LibraryTrack] { model.searching(artist.guestTracks.filter(filter.matches), query) }

    /// Apple Music 資料庫裡、硬碟上沒有檔案的歌曲
    private var streamItems: [StreamIndex.Item] { model.streamOnlyItems(forLocalArtist: artist.name) }

    /// Apple Music 的專輯沒有檔案格式，篩選格式時整段不顯示
    private var libraryAlbums: [MusicAlbum] {
        guard filter == .all else { return [] }
        return albumSort.sorted(model.searching(model.libraryAlbums(forLocalArtist: artist.name), query))
    }

    private var pendingReview: [LibraryTrack] {
        artist.allTracks.filter { model.index.unmatchedPaths.contains($0.path) }
    }

    private var folders: [String] {
        Array(Set(tracks.map(\.folder))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var body: some View {
        let streamItems = self.streamItems
        // 記住的檢視方式不適用時（例如這位歌手沒有 Apple Music 歌曲）改用專輯
        let mode = storedMode == .appleMusic && streamItems.isEmpty ? .albums : storedMode
        let modes = ArtistPageMode.allCases.filter { $0 != .appleMusic || !streamItems.isEmpty }
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.pageSpacing) {
                header
                ControlRow {
                    SegmentedPicker("檢視方式", selection: Binding(get: { mode }, set: { storedMode = $0 }), options: modes, label: \.title)
                    if mode != .appleMusic { PlaylistSearchField(text: $query, prompt: "在此頁搜尋") }
                } trailing: {
                    if mode == .albums { albumSortMenu }
                    if mode == .tracks, !tracks.isEmpty { LocalTrackSortMenu(sortKey: Self.sortKey) }
                    if mode != .appleMusic { FormatFilterMenu(filter: $filter) }
                }
                VStack(alignment: .leading, spacing: Theme.pageSpacing) { content(mode, streamItems: streamItems) }
                    .fadesIn(on: mode)
            }
            .padding(Theme.pagePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var albumSortMenu: some View {
        Menu {
            Picker("專輯排序", selection: $albumSort) {
                ForEach(ArtistAlbumSort.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            PageMenuLabel(title: albumSort.title, systemImage: "arrow.up.arrow.down")
        }
        .pageMenuStyle()
        .help("專輯排序")
        .accessibilityLabel("專輯排序")
    }

    private var header: some View {
        DetailHeader(title: artist.name) { side in
            ArtworkView(source: .local(artist.albums[0].representative), side: side, radius: side / 2)
                .clipShape(Circle())
        } details: {
            Text(summary)
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryInk)
            Text(formatSummary)
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryInk)
        } actions: {
            actions
        }
    }

    private var summary: String {
        let all = artist.allTracks
        var parts = [String(localized: "\(artist.albums.count) 張專輯"), String(localized: "\(all.count) 首歌曲")]
        if !artist.guestTracks.isEmpty { parts.append(String(localized: "其中 \(artist.guestTracks.count) 首在其他專輯")) }
        parts.append(Format.longDuration(all.reduce(0) { $0 + $1.duration }))
        return parts.joined(separator: String(localized: "，"))
    }

    private var formatSummary: String {
        let all = artist.allTracks
        let hiRes = all.filter { FormatFilter(tiers: [.hiRes]).matches($0) }.count
        return String(localized: "Hi-Res \(hiRes) 首，CD 規格以下 \(all.count - hiRes) 首")
    }

    @ViewBuilder
    private var actions: some View {
        Button {
            model.play(tracks: artist.allTracks)
        } label: {
            Label("播放", systemImage: "play.fill")
        }
        .buttonStyle(PrimaryPillStyle())
        .fixedSize()
        Button {
            model.play(tracks: artist.allTracks, shuffled: true)
        } label: {
            Label("隨機播放", systemImage: "shuffle")
        }
        .buttonStyle(SecondaryPillStyle())
        .fixedSize()
        MoreMenu {
            Button("下一首播放") { model.playNext(tracks: artist.allTracks) }
            Button("加入待播清單") { model.enqueue(tracks: artist.allTracks) }
            Divider()
            Button("輸出打包 \(albums.count) 張專輯…") {
                navigation.exportRequest = ExportSheetRequest(title: artist.name, albums: albums)
            }
            Button("在 Finder 中顯示所有資料夾") {
                let folders = Set(artist.allTracks.map(\.folder)).map { URL(fileURLWithPath: $0) }
                NSWorkspace.shared.activateFileViewerSelecting(folders)
            }
            if !pendingReview.isEmpty {
                Divider()
                Button("校閱 \(pendingReview.count) 首未匹配曲目") { navigation.review(pendingReview) }
            }
        }
    }

    @ViewBuilder
    private func content(_ mode: ArtistPageMode, streamItems: [StreamIndex.Item]) -> some View {
        switch mode {
        case .albums:
            let libraryAlbums = self.libraryAlbums
            if shownAlbums.isEmpty && guestTracks.isEmpty && libraryAlbums.isEmpty {
                if query.isEmpty { NoFormatMatches(filter: filter) }
                else { ContentUnavailableView.search(text: query).emptyState() }
            }
            else {
                if !shownAlbums.isEmpty { AlbumGrid(albums: albumSort.sorted(shownAlbums)) }
                if !libraryAlbums.isEmpty { LibraryAlbumSection(albums: libraryAlbums) }
                if !guestTracks.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeading(title: String(localized: "其他專輯中的歌曲"))
                        LocalTrackList(tracks: guestTracks)
                    }
                }
            }
        case .tracks:
            if tracks.isEmpty && !query.isEmpty { ContentUnavailableView.search(text: query).emptyState() }
            else if tracks.isEmpty { NoFormatMatches(filter: filter) }
            else { LocalTrackList(tracks: tracks, sortKey: Self.sortKey, showsSortMenu: false) }
        case .appleMusic:
            StreamTrackList(items: streamItems)
        case .folders:
            if tracks.isEmpty {
                if query.isEmpty { NoFormatMatches(filter: filter) }
                else { ContentUnavailableView.search(text: query).emptyState() }
            }
            else {
                let tracks = self.tracks
                LazyVStack(spacing: 0) {
                    ForEach(folders, id: \.self) { folder in
                        ArtistFolderRow(folder: folder, tracks: tracks.filter { $0.folder == folder })
                    }
                }
            }
        }
    }
}

/// 歌手頁上使用者加進 Apple Music 資料庫的專輯，本地與 Apple Music 歌手頁共用
struct LibraryAlbumSection: View {
    let albums: [MusicAlbum]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: String(localized: "Apple Music 資料庫"))
            LazyVGrid(columns: albumGridColumns, alignment: .leading, spacing: 24) {
                ForEach(albums) { MusicAlbumCard(album: $0, notesLocalFiles: true) }
            }
        }
    }
}

/// 一個資料夾一列，點一下到專輯頁
private struct ArtistFolderRow: View {
    let folder: String
    let tracks: [LibraryTrack]

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: NavigationModel

    private var pendingCount: Int {
        tracks.filter { model.index.unmatchedPaths.contains($0.path) }.count
    }

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(source: .local(tracks[0]), side: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text(tracks[0].album)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(folder)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)
            if pendingCount > 0 {
                Text("\(pendingCount) 首未匹配")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryInk)
            }
            Text("\(tracks.count) 首")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryInk)
                .monospacedDigit()
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)])
            } label: {
                Image(systemName: "arrow.up.forward.app")
            }
            .buttonStyle(IconButtonStyle())
            .foregroundStyle(Theme.secondaryInk)
            .help("在 Finder 中顯示")
            .accessibilityLabel("在 Finder 中顯示")
        }
        .padding(.horizontal, 10)
        .frame(height: 56)
        .hoverRow()
        .onTapGesture(perform: open)
        .accessibilityAction(named: "前往專輯", open)
        .contextMenu { FolderPlaylistMenu(folder: folder) }
    }

    private func open() {
        if let album = model.index.albumsByPath[tracks[0].path] { navigation.open(.album(album)) }
    }
}
