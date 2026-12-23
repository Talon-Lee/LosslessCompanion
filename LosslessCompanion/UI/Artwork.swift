//
//  Artwork.swift
//  LosslessCompanion
//
//  封面在背景讀取並縮圖，存在記憶體與磁碟快取；捲動清單時不解碼大圖。
//  本地封面取自檔案，Apple Music 的封面向 Music 要，一次只問一張。
//

import AppKit
import CryptoKit
import ImageIO
import os
import SwiftUI

enum ArtworkSource: Hashable {
    case local(LibraryTrack)
    case stream(StreamReference)
    /// 不是每個本地檔案都有封面，沒有時改向 Music 要
    case localThenStream(LibraryTrack, StreamReference)
    /// Music 資料庫裡不一定在任何歌單中的歌曲
    case musicLibrary(trackID: String)
    /// 自動播放接上的歌：不一定在資料庫裡，向 Music 要目前這首的封面，要不到再查 Apple Music 目錄
    case nowPlaying(trackID: String, title: String, artist: String)
    case none

    /// 同一張專輯共用一張圖；同一個資料夾可能混放不同專輯，所以連專輯名稱一起算
    fileprivate var cacheKey: String? {
        switch self {
        case .local(let track), .localThenStream(let track, _): return "local:\(track.folder)\n\(track.album)"
        case .stream(let reference): return "stream:" + reference.trackID
        case .musicLibrary(let trackID), .nowPlaying(let trackID, _, _): return "stream:" + trackID
        case .none: return nil
        }
    }
}

struct ArtworkRequest: Hashable {
    let source: ArtworkSource
    let generation: Int
}

extension QueueItem {
    var artworkSource: ArtworkSource {
        if isAutoplay, let stream { return .nowPlaying(trackID: stream.trackID, title: title, artist: artist) }
        switch (local, stream) {
        case (let local?, let stream?): return .localThenStream(local, stream)
        case (let local?, nil): return .local(local)
        case (nil, let stream?): return .stream(stream)
        case (nil, nil): return .none
        }
    }
}

final class ArtworkStore: ObservableObject {
    static let shared = ArtworkStore()

    /// 清除快取後遞增，畫面上的封面才會重新讀取
    @Published private(set) var generation = 0

    private let memory = NSCache<NSString, NSImage>()
    /// 記憶體裡有過哪些尺寸，由大到小。圖在背景執行緒存進來
    private let sides = OSAllocatedUnfairLock(initialState: [Int]())
    /// 確定找不到封面的本地專輯，捲動時不必一直重新翻檔案
    private let absent = NSCache<NSString, NSNumber>()
    private let diskQueue = DispatchQueue(label: "ArtworkStore.disk", qos: .userInitiated, attributes: .concurrent)
    private let limiter = DispatchSemaphore(value: 4)
    private let fileManager = FileManager.default

    /// 磁碟只存一種尺寸，顯示時由系統縮放
    private static let storedSide: CGFloat = 600

    init() {
        memory.countLimit = 600
        try? fileManager.removeItem(at: AppPaths.legacyArtworkCache)
        try? fileManager.createDirectory(at: AppPaths.artworkCache, withIntermediateDirectories: true)
    }

    func image(for source: ArtworkSource, side: CGFloat) async -> NSImage? {
        guard let key = source.cacheKey else { return nil }
        let memoryKey = "\(key)#\(Int(side))" as NSString
        if let cached = memory.object(forKey: memoryKey) { return cached }
        if absent.object(forKey: key as NSString) != nil { return nil }

        let file = cacheFile(for: key)
        let stored = await read(file)
        let data: Data?
        if let stored {
            data = stored
        }
        else {
            data = await fetch(source)
            if let data { await write(data, to: file) }
            else if case .local = source { absent.setObject(true, forKey: key as NSString) }
        }
        guard let data, let image = Self.thumbnail(from: data, side: side) else { return nil }
        keep(image, for: source, side: side)
        return image
    }

    func keep(_ image: NSImage, for source: ArtworkSource, side: CGFloat) {
        guard let key = source.cacheKey else { return }
        let side = Int(side)
        memory.setObject(image, forKey: "\(key)#\(side)" as NSString)
        sides.withLock { sides in
            let index = sides.firstIndex { $0 <= side } ?? sides.endIndex
            if index == sides.endIndex || sides[index] != side { sides.insert(side, at: index) }
        }
    }

    /// 已經在記憶體裡的圖，不用等
    func cached(_ source: ArtworkSource, side: CGFloat) -> NSImage? {
        source.cacheKey.flatMap { memory.object(forKey: "\($0)#\(Int(side))" as NSString) }
    }

    /// 第一格就要畫的圖：沒有這個尺寸，先借同一張封面在別的頁面用過的尺寸。夠大的裡面挑最小的，都不夠大就挑最大的，
    /// 正確的尺寸一兩格之後就換上來
    func instant(_ source: ArtworkSource, side: CGFloat) -> NSImage? {
        guard let key = source.cacheKey else { return nil }
        if let exact = memory.object(forKey: "\(key)#\(Int(side))" as NSString) { return exact }
        var best: NSImage?
        for other in sides.withLock({ $0 }) {
            guard let image = memory.object(forKey: "\(key)#\(other)" as NSString) else { continue }
            if best == nil || CGFloat(other) >= side { best = image }
        }
        return best
    }

    /// 確定沒有封面，不必等
    func hasNoPicture(_ source: ArtworkSource) -> Bool {
        source.cacheKey.map { absent.object(forKey: $0 as NSString) != nil } ?? true
    }

    /// 換過檔案裡的封面後，已快取的圖不會自己更新
    func clearCache() {
        memory.removeAllObjects()
        absent.removeAllObjects()
        let fileManager = self.fileManager
        diskQueue.async(flags: .barrier) { [weak self] in
            try? fileManager.removeItem(at: AppPaths.artworkCache)
            try? fileManager.createDirectory(at: AppPaths.artworkCache, withIntermediateDirectories: true)
            DispatchQueue.main.async { self?.generation += 1 }
        }
    }

    private func fetch(_ source: ArtworkSource) async -> Data? {
        switch source {
        case .local(let track):
            return await withCheckedContinuation { continuation in
                diskQueue.async { [limiter] in
                    limiter.wait()
                    defer { limiter.signal() }
                    let data = TrackArtwork.data(for: track).flatMap { Self.stored(from: $0) }
                    continuation.resume(returning: data)
                }
            }
        case .stream(let reference):
            return await readFromMusic(try? MusicScripts.artwork(playlistID: reference.playlistID, trackID: reference.trackID))
        case .localThenStream(let track, let reference):
            if let data = await fetch(.local(track)) { return data }
            return await fetch(.stream(reference))
        case .musicLibrary(let trackID):
            return await readFromMusic(try? MusicScripts.libraryArtwork(trackID: trackID))
        case .nowPlaying(let trackID, let title, let artist):
            if let data = await readFromMusic(try? MusicScripts.currentArtwork(trackID: trackID)) { return data }
            if let data = await readFromMusic(try? MusicScripts.libraryArtwork(trackID: trackID)) { return data }
            return await catalogArtwork(title: title, artist: artist)
        case .none:
            return nil
        }
    }

    /// 只採用歌名與歌手都相同的結果，寧可沒有封面也不要放錯
    private func catalogArtwork(title: String, artist: String) async -> Data? {
        guard AppRuntime.current.isLive, !title.isEmpty, !artist.isEmpty,
              let request = CatalogSearch.request(term: artist + " " + title, kind: .song,
                                                  country: CatalogSearchService.defaultCountry),
              let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let match = CatalogSearch.decode(data, kind: .song).first {
            $0.title.localizedCaseInsensitiveCompare(title) == .orderedSame
                && $0.subtitle.localizedCaseInsensitiveCompare(artist) == .orderedSame
        }
        guard let url = match?.artworkURL, let (image, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return Self.stored(from: image)
    }

    private func readFromMusic(_ script: String?) async -> Data? {
        guard AppRuntime.current.canReadMusic, MusicScriptRunner.shared.isMusicRunning, let script else { return nil }
        return await withCheckedContinuation { continuation in
            MusicScriptRunner.shared.run(script) { result in
                let data = (try? result.get())?.data
                continuation.resume(returning: data.flatMap { Self.stored(from: $0) })
            }
        }
    }

    private func read(_ file: URL) async -> Data? {
        await withCheckedContinuation { continuation in
            diskQueue.async { continuation.resume(returning: try? Data(contentsOf: file)) }
        }
    }

    private func write(_ data: Data, to file: URL) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            diskQueue.async {
                try? data.write(to: file, options: .atomic)
                continuation.resume()
            }
        }
    }

    private func cacheFile(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return AppPaths.artworkCache.appendingPathComponent(digest + ".jpg")
    }

    /// 重新編碼成固定大小的 JPEG，內嵌的大圖不必每次重新解碼
    private static func stored(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = centerCropped(source, side: storedSide) else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: image)
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.86])
    }

    private static func thumbnail(from data: Data, side: CGFloat) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = centerCropped(source, side: side * 2) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: side, height: side))
    }

    private static func centerCropped(_ source: CGImageSource, side: CGFloat) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let edge = min(image.width, image.height)
        return image.cropping(to: CGRect(x: (image.width - edge) / 2, y: (image.height - edge) / 2, width: edge, height: edge))
    }
}

struct ArtworkView: View {
    let source: ArtworkSource
    let side: CGFloat
    var radius: CGFloat = Theme.smallArtworkRadius
    var showsPlaceholder = true
    /// 同一個位置會換歌（播放列、播放頁）：舊的封面留到新的好了，新的才蓋上來
    var crossfades = false

    @ObservedObject private var store = ArtworkStore.shared
    @State private var image: NSImage?
    /// 讀過了，沒有封面
    @State private var isMissing = false
    @State private var order = 0

    /// 佔位圖已經看得到了，圖才算晚到
    private static let lateAfter: TimeInterval = 0.1

    var body: some View {
        ZStack {
            // 第一格就有圖可用時直接畫，不先閃一下佔位圖
            if let image = image ?? store.instant(source, side: side) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .id(ObjectIdentifier(image))
                    .coverLayer(order)
            }
            else if showsPlaceholder {
                ZStack {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(Theme.ink.opacity(0.07))
                    LateSymbol(waits: !isMissing && !store.hasNoPicture(source)) {
                        Image(systemName: "music.note")
                            .font(.system(size: side * 0.34, weight: .medium))
                            .foregroundStyle(Theme.tertiaryInk)
                    }
                }
                .coverLayer(order)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay {
            if showsPlaceholder {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Theme.ink.opacity(0.08), lineWidth: 0.5)
            }
        }
        .task(id: ArtworkRequest(source: source, generation: store.generation)) {
            await load()
        }
    }

    /// 快取裡的直接畫。讀檔或下載晚到的淡入，捲動中的不淡，不然一路都在閃
    private func load() async {
        let began = CACurrentMediaTime(), isKeyboard = Motion.isKeyboard
        let wasEmpty = image == nil && store.instant(source, side: side) == nil
        let new = await store.image(for: source, side: side)
        guard !Task.isCancelled else { return }
        if isMissing != (new == nil) { isMissing = new == nil }
        guard new !== image else { return }
        let fades = crossfades ? image != nil && !isKeyboard
            : wasEmpty && CACurrentMediaTime() - began > Self.lateAfter && !ScrollActivity.isScrolling
        guard fades else {
            image = new
            return
        }
        order += 1
        withAnimation(crossfades ? Motion.swap : Motion.content) { image = new }
    }
}

/// 播放列表封面：取前四張不同的封面拼成一張
struct PlaylistCover: View {
    let sources: [ArtworkSource]
    let side: CGFloat

    var body: some View {
        Group {
            if sources.count >= 4 {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        tile(0)
                        tile(1)
                    }
                    HStack(spacing: 0) {
                        tile(2)
                        tile(3)
                    }
                }
            }
            else {
                ArtworkView(source: sources.first ?? .none, side: side, radius: 0)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: Theme.artworkRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.artworkRadius, style: .continuous)
                .strokeBorder(Theme.ink.opacity(0.08), lineWidth: 0.5)
        }
    }

    private func tile(_ index: Int) -> some View {
        ArtworkView(source: sources[index], side: side / 2, radius: 0)
    }
}

extension AppModel {
    /// 優先用本地封面，取得快又不必詢問 Music
    func coverSources(for playlist: MusicPlaylist, limit: Int = 4) -> [ArtworkSource] {
        let localFirst = playlist.entries.filter { match(for: $0) != nil } + playlist.entries.filter { match(for: $0) == nil }
        var seenAlbums = Set<String>()
        var sources = [ArtworkSource]()
        for entry in localFirst {
            guard seenAlbums.insert(TrackMatcher.albumKey(entry.album)).inserted else { continue }
            sources.append(artworkSource(for: entry, in: playlist))
            if sources.count == limit { break }
        }
        return sources
    }

    func artworkSource(for entry: MusicPlaylistEntry, in playlist: MusicPlaylist) -> ArtworkSource {
        let reference = StreamReference(playlistID: playlist.id, trackID: entry.trackID)
        if let track = match(for: entry)?.track { return .localThenStream(track, reference) }
        return .stream(reference)
    }
}
