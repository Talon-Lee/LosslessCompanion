//
//  StreamArtistViews.swift
//  LosslessCompanion
//
//  Apple Music 資料庫裡的歌手頁：硬碟上沒有這位歌手的檔案，歌曲來自各個播放列表。
//  也提供歌手卡片與串流歌曲清單，搜尋頁和本地歌手頁共用。
//

import SwiftUI

/// 圓形頭像的歌手卡片。沒有封面時（目錄裡的歌手）放一個人像圖示
struct ArtistCard: View {
    let artwork: ArtworkSource?
    var remoteArtwork: URL?
    let title: String
    let subtitle: String
    let action: () -> Void

    @State private var isHovering = false

    private static let side: CGFloat = 170

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                portrait
                    .frame(width: Self.side, height: Self.side)
                    .clipShape(Circle())
                    .shadow(color: .black.opacity(0.14), radius: 6, y: 3)
                    .overlay {
                        Circle()
                            .strokeBorder(Theme.ink.opacity(isHovering ? 0.22 : 0), lineWidth: 2)
                            .animation(isHovering ? nil : Motion.hover, value: isHovering)
                    }
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                if !subtitle.isEmpty { CardSubtitle(text: subtitle) }
            }
            .frame(width: Self.side)
        }
        .buttonStyle(CoverButtonStyle())
        .tracksHover($isHovering)
    }

    @ViewBuilder
    private var portrait: some View {
        if let artwork {
            ArtworkView(source: artwork, side: Self.side, radius: Self.side / 2)
        }
        else if let remoteArtwork {
            ZStack {
                placeholder
                LateRemoteImage(url: remoteArtwork)
            }
        }
        else {
            placeholder
        }
    }

    private var placeholder: some View {
        ZStack {
            Theme.ink.opacity(0.08)
            Image(systemName: "person.fill")
                .font(.system(size: 52))
                .foregroundStyle(Theme.secondaryInk)
        }
    }
}

/// 歌曲的選單，搜尋結果與歌手頁都用同一份
struct StreamEntryMenu: View {
    let playlist: MusicPlaylist
    let entry: MusicPlaylistEntry

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: NavigationModel

    var body: some View {
        Button("以 Apple Music 播放") {
            model.play(playlist, from: entry, forcedRoute: .appleMusic)
        }
        Button("下一首播放") { model.playNext([entry], in: playlist) }
        Button("加入待播清單") { model.enqueue([entry], in: playlist) }
        Divider()
        if let album = model.musicAlbum(forTrackID: entry.trackID) {
            Button("前往 Apple Music 專輯") { navigation.open(.musicAlbum(album)) }
        }
        // 同一首歌可能在好幾張播放列表裡，讓使用者選要看哪一張
        let containing = model.playlists(containing: entry.trackID)
        if containing.count > 1 {
            Menu("在播放列表中顯示") {
                ForEach(containing) { playlist in
                    Button(playlist.name) { navigation.reveal(trackID: entry.trackID, in: playlist.id) }
                }
            }
        }
        else {
            Button("在「\(playlist.name)」中顯示") {
                navigation.reveal(trackID: entry.trackID, in: playlist.id)
            }
        }
        Divider()
        Button("配對本地音樂…") { navigation.matchLocal(entry) }
    }
}

/// Apple Music 歌曲清單。點一下從這首開始播整份清單；搜尋結果則是只播那一首所在的播放列表
struct StreamTrackList: View {
    let items: [StreamIndex.Item]
    /// 搜尋結果：點一下沿用播放列表的播放方式
    var playsPlaylist = false

    @EnvironmentObject private var model: AppModel

    var body: some View {
        TrackListView(rows: rows) { row in
            let item = items[row.index]
            if playsPlaylist {
                model.play(item.playlist, from: item.entry, forcedRoute: .appleMusic)
            }
            else {
                model.play(streamItems: items, from: item)
            }
        } menu: { row in
            StreamEntryMenu(playlist: items[row.index].playlist, entry: items[row.index].entry)
        }
    }

    private var rows: [TrackRowModel] {
        items.enumerated().map { index, item in
            TrackRowModel(id: "\(item.playlist.id)-\(item.entry.id)", index: index,
                          title: item.entry.title, artist: item.entry.artist, album: item.entry.album,
                          duration: item.entry.duration,
                          artwork: .stream(StreamReference(playlistID: item.playlist.id, trackID: item.entry.trackID)),
                          quality: nil, isStreamOnly: model.match(for: item.entry) == nil, isDimmed: false,
                          isFavorite: item.entry.isFavorite == true)
        }
    }
}

private enum StreamArtistMode: String, CaseIterable, Identifiable {
    case albums, tracks

    var id: String { rawValue }

    var title: String {
        switch self {
        case .albums: return String(localized: "專輯")
        case .tracks: return String(localized: "歌曲")
        }
    }
}

/// 同一張專輯的歌曲。對得到 Music 資料庫的專輯就能點進去
private struct StreamAlbumBucket: Identifiable {
    let id: String
    let title: String
    let album: MusicAlbum?
    let items: [StreamIndex.Item]
    let year: Int
}

struct StreamArtistView: View {
    let name: String

    @EnvironmentObject private var model: AppModel
    @AppStorage("streamArtist.mode") private var mode = StreamArtistMode.albums

    var body: some View {
        if let artist = model.streamArtist(named: name) {
            content(artist)
        }
        else {
            ContentUnavailableView(name, systemImage: "person.crop.circle",
                                   description: Text("Apple Music 資料庫裡沒有這位歌手的歌曲。"))
                .emptyInk()
        }
    }

    private func content(_ artist: StreamIndex.Artist) -> some View {
        let items = artist.items
        let buckets = Self.buckets(of: items) { model.musicAlbum(forTrackID: $0) }
        let loose = items.filter { $0.entry.album.isEmpty }
        return ScrollView {
            VStack(alignment: .leading, spacing: Theme.pageSpacing) {
                header(artist, items: items, albumCount: buckets.count)
                SegmentedPicker("檢視方式", selection: $mode, options: StreamArtistMode.allCases, label: \.title)
                VStack(alignment: .leading, spacing: Theme.pageSpacing) {
                    switch mode {
                    case .albums:
                        LazyVGrid(columns: albumGridColumns, alignment: .leading, spacing: 24) {
                            ForEach(buckets) { bucket in
                                if let album = bucket.album { MusicAlbumCard(album: album) }
                                else { StreamAlbumCard(bucket: bucket) }
                            }
                        }
                        if !loose.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                SectionHeading(title: String(localized: "沒有專輯的歌曲"))
                                StreamTrackList(items: loose)
                            }
                        }
                    case .tracks:
                        StreamTrackList(items: items)
                    }
                }
                .fadesIn(on: mode)
            }
            .padding(Theme.pagePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func header(_ artist: StreamIndex.Artist, items: [StreamIndex.Item], albumCount: Int) -> some View {
        DetailHeader(title: artist.name) { side in
            ArtworkView(source: model.artworkSource(for: items[0].entry, in: items[0].playlist),
                        side: side, radius: side / 2)
        } details: {
            Text(String(localized: "\(albumCount) 張專輯") + String(localized: "，") + String(localized: "\(items.count) 首歌曲")
                 + String(localized: "，") + Format.longDuration(items.reduce(0) { $0 + $1.entry.duration }))
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryInk)
            Text("這位歌手在你的硬碟上沒有檔案")
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryInk)
        } actions: {
            // 跨播放列表的清單：每首歌仍照它所在播放列表的來源設定播放
            Button {
                model.play(streamItems: items)
            } label: {
                Label("播放", systemImage: "play.fill")
            }
            .buttonStyle(PrimaryPillStyle())
            .fixedSize()
            Button {
                model.play(streamItems: items, shuffled: true)
            } label: {
                Label("隨機播放", systemImage: "shuffle")
            }
            .buttonStyle(SecondaryPillStyle())
            .fixedSize()
            MoreMenu {
                Button("下一首播放") { model.playNext(streamItems: items) }
                Button("加入待播清單") { model.enqueue(streamItems: items) }
            }
        }
    }

    /// 依專輯分組：Music 資料庫的專輯優先，其次是專輯名稱；沒有專輯名稱的不分組。新的在前
    private static func buckets(of items: [StreamIndex.Item], album: (String) -> MusicAlbum?) -> [StreamAlbumBucket] {
        var order = [String]()
        var groups = [String: (title: String, album: MusicAlbum?, items: [StreamIndex.Item])]()
        for item in items where !item.entry.album.isEmpty {
            let music = album(item.entry.trackID)
            let key = music.map { "m:" + $0.id } ?? "a:" + item.entry.album
            if groups[key] == nil {
                order.append(key)
                groups[key] = (music?.title ?? item.entry.album, music, [])
            }
            groups[key]?.items.append(item)
        }
        return order.compactMap { key in
            groups[key].map { group in
                StreamAlbumBucket(id: key, title: group.title, album: group.album, items: group.items,
                                  year: group.items.map(\.entry.year).max() ?? 0)
            }
        }
        .sorted { $0.year != $1.year ? $0.year > $1.year : $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

/// Music 資料庫裡找不到專輯的歌曲組。點一下到收錄它的播放列表
private struct StreamAlbumCard: View {
    let bucket: StreamAlbumBucket

    @EnvironmentObject private var navigation: NavigationModel
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let first = bucket.items[0]
        CoverCard(title: bucket.title, play: { model.play(streamItems: bucket.items) }) {
            navigation.reveal(trackID: first.entry.trackID, in: first.playlist.id)
        } cover: {
            ArtworkView(source: model.artworkSource(for: first.entry, in: first.playlist),
                        side: CoverCardMetrics.side, radius: Theme.artworkRadius)
        } subtitle: {
            CardSubtitle(text: String(localized: "\(bucket.items.count) 首歌曲"))
        }
        .contextMenu {
            Button("播放") { model.play(streamItems: bucket.items) }
            Button("下一首播放") { model.playNext(streamItems: bucket.items) }
            Button("加入待播清單") { model.enqueue(streamItems: bucket.items) }
        }
    }
}
