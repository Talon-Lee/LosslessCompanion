//
//  CatalogSearch.swift
//  LosslessCompanion
//
//  搜尋頁的「Apple Music 目錄」：查 Apple 公開的 iTunes Search API，不需要登入。
//  解碼與對應是純函式，測試用固定的 JSON；網路只在 CatalogSearchService。
//

import Foundation

struct CatalogItem: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable {
        case song, album, artist

        /// iTunes Search API 的 entity 參數
        var entity: String {
            switch self {
            case .song: return "song"
            case .album: return "album"
            case .artist: return "musicArtist"
            }
        }

        var limit: Int {
            switch self {
            case .song: return 12
            case .album: return 8
            case .artist: return 6
            }
        }
    }

    let kind: Kind
    let id: String
    let title: String
    /// 歌曲與專輯是歌手，歌手是類型
    let subtitle: String
    /// 歌曲是專輯名稱，專輯是發行年份
    let detail: String
    let duration: TimeInterval
    let artworkURL: URL?
    /// 網頁連結，拷貝連結用這個
    let link: URL

    /// 交給 Music 開啟：music:// 會直接進 Music，不會先跳到瀏覽器
    var musicURL: URL {
        var components = URLComponents(url: link, resolvingAgainstBaseURL: false)
        components?.scheme = "music"
        return components?.url ?? link
    }
}

struct CatalogResults: Equatable, Sendable {
    var songs = [CatalogItem]()
    var albums = [CatalogItem]()
    var artists = [CatalogItem]()

    var isEmpty: Bool { songs.isEmpty && albums.isEmpty && artists.isEmpty }
}

enum CatalogSearch {
    private struct Envelope: Decodable {
        let results: [Raw]
    }

    private struct Raw: Decodable {
        let wrapperType: String?
        let kind: String?
        let trackId: Int?
        let collectionId: Int?
        let artistId: Int?
        let trackName: String?
        let collectionName: String?
        let artistName: String?
        let trackViewUrl: String?
        let collectionViewUrl: String?
        let artistLinkUrl: String?
        let artworkUrl100: String?
        let trackTimeMillis: Double?
        let primaryGenreName: String?
        let releaseDate: String?
    }

    /// 把 100x100 的封面網址放大
    static func upscaled(_ artwork: String?) -> URL? {
        artwork.flatMap { URL(string: $0.replacingOccurrences(of: "100x100", with: "300x300")) }
    }

    /// 只收 Apple 自己的 https 連結，API 回傳什麼都不會被拿去開別的網站
    static func safeLink(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text), url.scheme == "https",
              let host = url.host?.lowercased(), host == "apple.com" || host.hasSuffix(".apple.com") else { return nil }
        return url
    }

    static func decode(_ data: Data, kind: CatalogItem.Kind) -> [CatalogItem] {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { return [] }
        return envelope.results.compactMap { item(from: $0, kind: kind) }
    }

    private static func item(from raw: Raw, kind: CatalogItem.Kind) -> CatalogItem? {
        switch kind {
        case .song:
            guard raw.kind == nil || raw.kind == "song", let id = raw.trackId, let title = raw.trackName,
                  let link = safeLink(raw.trackViewUrl ?? raw.collectionViewUrl) else { return nil }
            return CatalogItem(kind: kind, id: "song-\(id)", title: title, subtitle: raw.artistName ?? "",
                               detail: raw.collectionName ?? "", duration: (raw.trackTimeMillis ?? 0) / 1000,
                               artworkURL: upscaled(raw.artworkUrl100), link: link)
        case .album:
            guard let id = raw.collectionId, let title = raw.collectionName, let link = safeLink(raw.collectionViewUrl) else { return nil }
            let year = raw.releaseDate.map { String($0.prefix(4)) } ?? ""
            return CatalogItem(kind: kind, id: "album-\(id)", title: title, subtitle: raw.artistName ?? "",
                               detail: Int(year) == nil ? "" : year, duration: 0,
                               artworkURL: upscaled(raw.artworkUrl100), link: link)
        case .artist:
            guard let id = raw.artistId, let name = raw.artistName, let link = safeLink(raw.artistLinkUrl) else { return nil }
            return CatalogItem(kind: kind, id: "artist-\(id)", title: name, subtitle: raw.primaryGenreName ?? "",
                               detail: "", duration: 0, artworkURL: upscaled(raw.artworkUrl100), link: link)
        }
    }

    static func request(term: String, kind: CatalogItem.Kind, country: String) -> URLRequest? {
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: kind.entity),
            URLQueryItem(name: "limit", value: String(kind.limit)),
            URLQueryItem(name: "country", value: country),
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        return request
    }
}

/// 三種結果各查一次，放在記憶體裡的快取讓退格重打同一個字不必再連線
actor CatalogSearchService {
    static let shared = CatalogSearchService()

    private let session: URLSession
    private let capacity: Int
    private var cache = [String: CatalogResults]()
    private var order = [String]()

    init(session: URLSession = .shared, capacity: Int = 24) {
        self.session = session
        self.capacity = capacity
    }

    static var defaultCountry: String { Locale.current.region?.identifier ?? "TW" }

    static func cacheKey(term: String, country: String) -> String {
        country + "|" + term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func cached(term: String, country: String = defaultCountry) -> CatalogResults? {
        cache[Self.cacheKey(term: term, country: country)]
    }

    func search(term: String, country: String = defaultCountry) async throws -> CatalogResults {
        let key = Self.cacheKey(term: term, country: country)
        if let hit = cache[key] { return hit }
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return CatalogResults() }

        async let songs = fetch(trimmed, .song, country)
        async let albums = fetch(trimmed, .album, country)
        async let artists = fetch(trimmed, .artist, country)
        let results = try await CatalogResults(songs: songs, albums: albums, artists: artists)

        cache[key] = results
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > capacity { cache[order.removeFirst()] = nil }
        return results
    }

    private func fetch(_ term: String, _ kind: CatalogItem.Kind, _ country: String) async throws -> [CatalogItem] {
        guard let request = CatalogSearch.request(term: term, kind: kind, country: country) else { throw URLError(.badURL) }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return CatalogSearch.decode(data, kind: kind)
    }
}
