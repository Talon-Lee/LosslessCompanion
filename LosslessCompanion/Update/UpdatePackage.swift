//
//  UpdatePackage.swift
//  LosslessCompanion
//
//  下載安裝檔，從裡面取出新版的 App 並檢查。只是把檔案解開，不執行安裝程式，所以不需要密碼。
//

import CryptoKit
import Foundation

enum UpdateProgress: Equatable {
    case downloading(received: Int64, total: Int64)
    case verifying
}

enum UpdatePackage {
    /// 安裝檔、解開的套件與取出的 App 同時存在時，大約是安裝檔的六倍
    private static let spaceFactor: Int64 = 6

    /// 取出來的新版放在 staging.bundle，其他的都清掉
    static func prepare(_ update: AvailableUpdate, in staging: UpdateStaging, verifier: UpdateVerifier, current: AppVersion,
                        progress: @escaping @Sendable (UpdateProgress) -> Void) async throws {
        try checkSpace(for: update, at: staging.folder)
        progress(.downloading(received: 0, total: update.size))
        try await UpdateDownload.run(update, to: staging.image) { progress(.downloading(received: $0, total: update.size)) }
        try Task.checkCancellation()
        progress(.verifying)
        // 掛載與解開要幾秒，放到背景做；做到一半不中斷，掛上去的才一定卸得掉
        try await Task.detached(priority: .userInitiated) {
            try unpack(staging)
            try verifier.check(staging.bundle, expected: update.version, newerThan: current)
            flush(staging.bundle)
        }.value
        try Task.checkCancellation()
    }

    private static func checkSpace(for update: AvailableUpdate, at folder: URL) throws {
        #if DEBUG
        if UpdateDebug.has("nospacecheck") { return }
        #endif
        let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // 外接磁碟沒有「可清除空間」的概念，前一個值會是 0
        let available = max(free?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(free?.volumeAvailableCapacity ?? 0))
        if free != nil, available < update.size * spaceFactor { throw UpdateFailure.noSpace }
    }

    static func unpack(_ staging: UpdateStaging) throws {
        let files = FileManager.default
        try DiskImage.attach(staging.image, at: staging.mount)
        do {
            defer { DiskImage.detach(staging.mount) }
            let package = staging.mount.appendingPathComponent("LosslessCompanion.pkg")
            try Tool.run("/usr/sbin/pkgutil", ["--expand-full", package.path, staging.expanded.path])
        }
        try? files.removeItem(at: staging.image)
        rmdir(staging.mount.path)
        let app = staging.expanded.appendingPathComponent("app.pkg/Payload/LosslessCompanion.app")
        guard rename(app.path, staging.bundle.path) == 0 else { throw UpdateFailure.unreadable }
        try? files.removeItem(at: staging.expanded)
    }

    /// 換上去之後舊版馬上刪掉，所以新版要真的寫進磁碟了才換，突然斷電時才不會兩個都壞
    private static func flush(_ bundle: URL) {
        let paths = FileManager.default.enumerator(atPath: bundle.path)?.compactMap { $0 as? String } ?? []
        for path in paths {
            let descriptor = open(bundle.appendingPathComponent(path).path, O_RDONLY | O_NOFOLLOW)
            guard descriptor >= 0 else { continue }
            fsync(descriptor)
            if path == paths.last { _ = fcntl(descriptor, F_FULLFSYNC) }
            close(descriptor)
        }
    }
}

// MARK: - 下載

/// 邊下載邊寫檔、邊算雜湊，同時確認不會比說好的大
private final class UpdateDownload: NSObject, URLSessionDataDelegate {
    private let update: AvailableUpdate
    private let file: FileHandle
    private let onProgress: @Sendable (Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var hasher = SHA256()
    private var received: Int64 = 0
    private var lastReport = Date.distantPast
    private var failure: Error?

    static func run(_ update: AvailableUpdate, to url: URL, onProgress: @escaping @Sendable (Int64) -> Void) async throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw UpdateFailure(errno: errno) }
        let download = try UpdateDownload(update, file: FileHandle(forWritingTo: url), onProgress: onProgress)
        let configuration = URLSessionConfiguration.ephemeral
        // 30 秒沒有收到任何資料才算中斷，慢慢下載沒關係
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60 * 60
        let session = URLSession(configuration: configuration, delegate: download, delegateQueue: nil)
        let task = session.dataTask(with: URLRequest(url: update.downloadURL, cachePolicy: .reloadIgnoringLocalCacheData))
        defer { session.invalidateAndCancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                download.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private init(_ update: AvailableUpdate, file: FileHandle, onProgress: @escaping @Sendable (Int64) -> Void) {
        self.update = update
        self.file = file
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let status = (response as? HTTPURLResponse)?.statusCode, !(200...299).contains(status) {
            failure = UpdateFailure.network
            completionHandler(.cancel)
        }
        else { completionHandler(.allow) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        received += Int64(data.count)
        do {
            guard received <= update.size else { throw UpdateFailure.damaged }
            try file.write(contentsOf: data)
        }
        catch {
            failure = error
            dataTask.cancel()
            return
        }
        hasher.update(data: data)
        let now = Date()
        guard now.timeIntervalSince(lastReport) > 0.05 || received == update.size else { return }
        lastReport = now
        onProgress(received)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? file.close()
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let result: Result<Void, Error>
        if let failure { result = .failure(failure) }
        else if let error { result = .failure((error as? URLError)?.code == .cancelled ? CancellationError() : error) }
        else if received != update.size || update.sha256.map({ $0 != digest }) ?? false { result = .failure(UpdateFailure.damaged) }
        else { result = .success(()) }
        continuation?.resume(with: result)
        continuation = nil
    }
}

// MARK: - 系統工具

enum DiskImage {
    static func attach(_ image: URL, at mount: URL) throws {
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)
        try Tool.run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, image.path])
    }

    /// 沒有掛載時什麼都不做。剛用完時檔案可能還沒全部關掉，多試幾次，最後才強制
    static func detach(_ mount: URL) {
        for attempt in 0..<5 where isMounted(mount) {
            let options = attempt < 3 ? [] : ["-force"]
            if (try? Tool.run("/usr/bin/hdiutil", ["detach", mount.path] + options)) == nil { usleep(300_000) }
        }
    }

    static func isMounted(_ mount: URL) -> Bool {
        var volume = stat(), parent = stat()
        guard lstat(mount.path, &volume) == 0, lstat(mount.deletingLastPathComponent().path, &parent) == 0 else { return false }
        return volume.st_dev != parent.st_dev
    }
}

enum Tool {
    struct Failure: Error { let status: Int32, output: String }

    /// 執行系統工具並等它結束。不經過 shell，路徑裡的空白與符號都不用處理
    @discardableResult
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval? = 120) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let limit = timeout.map { seconds in
            let item = DispatchWorkItem { process.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: item)
            return item
        }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        limit?.cancel()
        if process.terminationStatus != 0, output.contains("No space left on device") { throw UpdateFailure.noSpace }
        guard process.terminationStatus == 0 else { throw Failure(status: process.terminationStatus, output: output) }
        return output
    }
}
