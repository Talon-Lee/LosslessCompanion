//
//  UpdateFeed.swift
//  LosslessCompanion
//
//  從 GitHub 的 release 清單挑出可以更新的版本。Windows 版的 release 也在同一個清單裡，
//  所以只看 mac-v 開頭的 tag，而且安裝檔要已經上傳完成。
//

import Foundation

struct GitHubRelease: Decodable, Equatable {
    struct Asset: Decodable, Equatable {
        let name: String
        let state: String?
        let size: Int64
        /// 「sha256:…」，2025 年中以前上傳的檔案沒有
        let digest: String?
        let downloadURL: URL

        enum CodingKeys: String, CodingKey {
            case name, state, size, digest
            case downloadURL = "browser_download_url"
        }
    }

    let tagName: String
    let body: String?
    let pageURL: URL
    let isDraft: Bool
    let isPrerelease: Bool
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case body, assets
        case tagName = "tag_name"
        case pageURL = "html_url"
        case isDraft = "draft"
        case isPrerelease = "prerelease"
    }
}

/// 一個可以更新過去的版本。會存起來，重開 App 後不必再查一次
struct AvailableUpdate: Codable, Equatable {
    let version: AppVersion
    /// release 的內文，原樣保存，顯示前由 `ReleaseNotes` 整理
    let notes: String
    let pageURL: URL
    let downloadURL: URL
    let size: Int64
    let sha256: String?
    /// 從目前的版本到這一版之間，有一版連 Bridge 也要換新，只能用安裝檔更新
    let needsInstaller: Bool
}

enum UpdateCheckError: Error, Equatable {
    case unreachable
    /// 沒有登入的查詢，每個網路位址一小時 60 次
    case rateLimited
}

enum UpdateFeed {
    static let repository = "Talon-Lee/LosslessCompanion"
    static let address = URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=100")!
    static let tagPrefix = "mac-v"
    /// 寫在 release 內文裡、看不見的註解
    private static let installerMark = /<!--\s*lc:needs-installer\s*-->/

    static func fileName(for version: AppVersion) -> String { "LosslessCompanion-\(version).dmg" }

    static func version(of release: GitHubRelease) -> AppVersion? {
        guard !release.isDraft, !release.isPrerelease, release.tagName.hasPrefix(tagPrefix) else { return nil }
        return AppVersion(String(release.tagName.dropFirst(tagPrefix.count)))
    }

    /// 比 current 新的版本裡最高的一個。舊分支補發的 release 排在清單前面也不會選到它
    static func latest(in releases: [GitHubRelease], after current: AppVersion, trusts: (URL) -> Bool = isTrusted) -> AvailableUpdate? {
        let newer = releases.compactMap { release in version(of: release).map { (version: $0, release: release) } }
            .filter { $0.version > current }
            .sorted { $0.version > $1.version }
        for (version, release) in newer {
            guard let asset = release.assets.first(where: { $0.name == fileName(for: version) }),
                  asset.state ?? "uploaded" == "uploaded", asset.size > 0,
                  trusts(asset.downloadURL), trusts(release.pageURL) else { continue }
            let needsInstaller = newer.contains { $0.version <= version && ($0.release.body ?? "").contains(installerMark) }
            return AvailableUpdate(version: version, notes: release.body ?? "", pageURL: release.pageURL, downloadURL: asset.downloadURL,
                                   size: asset.size, sha256: asset.digest.flatMap(sha256), needsInstaller: needsInstaller)
        }
        return nil
    }

    /// 只打開與下載這個專案在 GitHub 上的網址
    static func isTrusted(_ url: URL) -> Bool {
        url.scheme == "https" && url.host() == "github.com" && url.path.hasPrefix("/\(repository)/")
    }

    private static func sha256(_ digest: String) -> String? {
        let prefix = "sha256:"
        guard digest.hasPrefix(prefix) else { return nil }
        let value = digest.dropFirst(prefix.count).lowercased()
        return value.count == 64 && value.allSatisfy(\.isHexDigit) ? value : nil
    }

    static func fetch(from address: URL = address) async throws -> [GitHubRelease] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("LosslessCompanion-macOS", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            try check(response)
            return try JSONDecoder().decode([GitHubRelease].self, from: data)
        }
        catch let error as UpdateCheckError { throw error }
        catch { throw UpdateCheckError.unreachable }
    }

    static func check(_ response: URLResponse) throws {
        // 測試用的 file:// 清單沒有狀態碼
        guard let status = (response as? HTTPURLResponse)?.statusCode else { return }
        if status == 403 || status == 429 { throw UpdateCheckError.rateLimited }
        guard (200...299).contains(status) else { throw UpdateCheckError.unreachable }
    }
}
