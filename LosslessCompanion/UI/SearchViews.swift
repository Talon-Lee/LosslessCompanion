//
//  SearchViews.swift
//  LosslessCompanion
//
//  搜尋頁。「本地」只看硬碟上的音樂庫；「Apple Music」看 Music 資料庫與 Apple Music 目錄。
//

import AppKit
import SwiftUI

enum SearchScope: String, CaseIterable, Identifiable {
    case local, appleMusic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .local: return String(localized: "本地")
        case .appleMusic: return String(localized: "Apple Music")
        }
    }
}

struct SearchResultsView: View {
    let query: String

    @AppStorage("search.scope") private var scope = SearchScope.local

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.pageSpacing) {
                PageHeader(title: String(localized: "搜尋結果")) {
                    Picker("搜尋範圍", selection: $scope) {
                        ForEach(SearchScope.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                switch scope {
                case .local: LocalSearchResults(query: query)
                case .appleMusic: AppleMusicSearchResults(query: query)
                }
            }
            .padding(Theme.pagePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 一個區段：標題加上一排橫向捲動的卡片
private struct CardSection<Content: View>: View {
    let title: String
    var isLoading = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                SectionHeading(title: title)
                if isLoading { ProgressView().controlSize(.small) }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 22) { content() }
                    .padding(.vertical, 2)
            }
        }
    }
}

private struct ListSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: title)
            content()
        }
    }
}

// MARK: - 本地

private struct LocalSearchResults: View {
    let query: String

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LocalLibrary
    @EnvironmentObject private var navigation: NavigationModel

    private static let songLimit = 24
    private static let cardLimit = 12

    var body: some View {
        let tokens = SearchText.tokens(of: query)
        let artists = model.streamIndex.localArtistNames(matching: tokens, limit: Self.cardLimit)
            .compactMap { model.index.artistsByName[$0] }
        let albums = Array(model.albums.filter { album in
            let key = SearchText.normalize(album.title + "\n" + album.artist)
            return tokens.allSatisfy(key.contains)
        }.prefix(Self.cardLimit))
        let tracks = library.search(query, limit: Self.songLimit)

        if !artists.isEmpty {
            CardSection(title: String(localized: "歌手")) {
                ForEach(artists) { artist in
                    ArtistCard(artwork: .local(artist.albums[0].representative), title: artist.name,
                               subtitle: String(localized: "\(artist.albums.count) 張專輯，\(artist.trackCount) 首歌曲")) {
                        navigation.open(.artist(artist))
                    }
                }
            }
        }
        if !albums.isEmpty {
            CardSection(title: String(localized: "專輯")) {
                ForEach(albums) { AlbumCard(album: $0) }
            }
        }
        if !tracks.isEmpty {
            ListSection(title: String(localized: "歌曲")) {
                LocalTrackList(tracks: tracks)
            }
        }
        if artists.isEmpty, albums.isEmpty, tracks.isEmpty {
            ContentUnavailableView.search(text: query)
                .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Apple Music

private struct AppleMusicSearchResults: View {
    let query: String

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var playlists: PlaylistStore
    @EnvironmentObject private var navigation: NavigationModel

    private enum Phase { case loading, done, failed }

    @State private var catalog: CatalogResults?
    @State private var phase = Phase.loading

    private static let songLimit = 24
    private static let cardLimit = 12
    private static let debounce = Duration.milliseconds(350)

    /// 只有播放列表裡才有的串流歌曲；已有本地檔案的不重複列出
    private func streamMatches(_ tokens: [String]) -> [StreamIndex.Item] {
        var seen = Set<String>()
        var results = [StreamIndex.Item]()
        for playlist in playlists.playlists {
            for entry in playlist.entries where model.match(for: entry) == nil {
                guard tokens.allSatisfy(model.searchKey(for: entry).contains), seen.insert(entry.trackID).inserted else { continue }
                results.append(StreamIndex.Item(playlist: playlist, entry: entry))
                if results.count == Self.songLimit { return results }
            }
        }
        return results
    }

    var body: some View {
        let tokens = SearchText.tokens(of: query)
        let artists = model.streamIndex.artists(matching: tokens, limit: Self.cardLimit)
        let albums = model.streamIndex.albums(matching: tokens, limit: Self.cardLimit)
        let songs = streamMatches(tokens)
        let matchingPlaylists = playlists.playlists.filter { playlist in
            let name = SearchText.normalize(playlist.name)
            return tokens.allSatisfy(name.contains)
        }
        let hasLibraryResults = !(artists.isEmpty && albums.isEmpty && songs.isEmpty && matchingPlaylists.isEmpty)

        Group {
            if !artists.isEmpty {
                CardSection(title: String(localized: "歌手")) {
                    ForEach(artists) { artist in
                        ArtistCard(artwork: model.artworkSource(for: artist.items[0].entry, in: artist.items[0].playlist),
                                   title: artist.name, subtitle: String(localized: "\(artist.items.count) 首歌曲")) {
                            open(artist)
                        }
                    }
                }
            }
            if !albums.isEmpty {
                CardSection(title: String(localized: "專輯")) {
                    ForEach(albums) { MusicAlbumCard(album: $0) }
                }
            }
            if !songs.isEmpty {
                ListSection(title: String(localized: "歌曲")) {
                    StreamTrackList(items: songs, playsPlaylist: true)
                }
            }
            if !matchingPlaylists.isEmpty {
                CardSection(title: String(localized: "播放列表")) {
                    ForEach(matchingPlaylists) { PlaylistCard(playlist: $0) }
                }
            }
            catalogSections
            if !hasLibraryResults, catalog?.isEmpty ?? true, phase != .loading {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity)
            }
        }
        .task(id: query) { await loadCatalog() }
    }

    private func open(_ artist: StreamIndex.Artist) {
        if let local = model.localArtist(named: artist.name) {
            navigation.open(.artist(local))
        }
        else {
            navigation.open(.streamArtist(artist.name))
        }
    }

    // MARK: 目錄

    @ViewBuilder
    private var catalogSections: some View {
        let hasResults = !(catalog?.isEmpty ?? true)
        if hasResults || phase != .done || catalog == nil {
            VStack(alignment: .leading, spacing: Theme.pageSpacing) {
                HStack(spacing: 8) {
                    SectionHeading(title: String(localized: "Apple Music 目錄"))
                    if phase == .loading { ProgressView().controlSize(.small) }
                }
                if phase == .failed {
                    Text("無法連上 Apple Music 目錄，稍後再試。")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                if let catalog {
                    if !catalog.songs.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            subheading(String(localized: "歌曲"))
                            LazyVStack(spacing: 0) {
                                ForEach(catalog.songs) { CatalogSongRow(item: $0) }
                            }
                        }
                    }
                    if !catalog.albums.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            subheading(String(localized: "專輯"))
                            catalogCards(catalog.albums)
                        }
                    }
                    if !catalog.artists.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            subheading(String(localized: "歌手"))
                            catalogCards(catalog.artists)
                        }
                    }
                }
            }
        }
    }

    private func subheading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func catalogCards(_ items: [CatalogItem]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 22) {
                ForEach(items) { CatalogCard(item: $0) }
            }
            .padding(.vertical, 2)
        }
    }

    /// 停止打字 350 毫秒後才連線；換了搜尋字，上一個任務會被取消
    private func loadCatalog() async {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        let service = CatalogSearchService.shared
        if let hit = await service.cached(term: term) {
            catalog = hit
            phase = .done
            return
        }
        phase = .loading
        do {
            try await Task.sleep(for: Self.debounce)
            catalog = try await service.search(term: term)
            phase = .done
        }
        catch {
            guard !Task.isCancelled else { return }
            catalog = nil
            phase = .failed
        }
    }
}

// MARK: - 目錄項目

private func openInMusic(_ item: CatalogItem) {
    if !NSWorkspace.shared.open(item.musicURL) { NSWorkspace.shared.open(item.link) }
}

private func copyLink(_ item: CatalogItem) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(item.link.absoluteString, forType: .string)
}

private struct CatalogMenu: View {
    let item: CatalogItem

    var body: some View {
        Button("在 Apple Music 中打開") { openInMusic(item) }
        Button("拷貝連結") { copyLink(item) }
    }
}

private struct CatalogArtwork: View {
    let url: URL?
    let side: CGFloat
    let radius: CGFloat
    var symbol = "music.note"

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            ZStack {
                Theme.ink.opacity(0.08)
                Image(systemName: symbol)
                    .font(.system(size: side * 0.3))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

private struct CatalogCard: View {
    let item: CatalogItem

    private static let side: CGFloat = 170

    var body: some View {
        if item.kind == .artist {
            ArtistCard(artwork: nil, remoteArtwork: item.artworkURL, title: item.title, subtitle: item.subtitle) {
                openInMusic(item)
            }
            .contextMenu { CatalogMenu(item: item) }
        }
        else {
            VStack(alignment: .leading, spacing: 6) {
                CatalogArtwork(url: item.artworkURL, side: Self.side, radius: Theme.artworkRadius)
                    .shadow(color: .black.opacity(0.14), radius: 6, y: 3)
                Text(item.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                Text([item.subtitle, item.detail].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: Self.side, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { openInMusic(item) }
            .contextMenu { CatalogMenu(item: item) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
        }
    }
}

private struct CatalogSongRow: View {
    let item: CatalogItem

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            CatalogArtwork(url: item.artworkURL, side: 40, radius: 5)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text([item.subtitle, item.detail].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            if item.duration > 0 {
                Text(Format.time(item.duration))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 56)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovering ? Theme.ink.opacity(0.06) : .clear)
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture { openInMusic(item) }
        .contextMenu { CatalogMenu(item: item) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
