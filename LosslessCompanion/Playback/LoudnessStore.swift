//
//  LoudnessStore.swift
//  LosslessCompanion
//
//  替目前這首與下一首本地歌曲（以及配到同長度本地檔的串流）備妥響度資料：先查記憶體，再查磁碟快取，都沒有才在背景分析。
//  整個流程只讀檔案，不經過播放引擎。
//

import Combine
import CryptoKit
import Foundation

@MainActor
final class LoudnessStore: ObservableObject {
    static let shared = LoudnessStore()

    /// 目前這首的路徑與資料。資料還沒備妥或分析失敗時 profile 是 nil。比播放狀態晚一輪才更新，畫面用 `profile(for:)`
    @Published private(set) var currentPath: String?
    @Published private(set) var currentProfile: LoudnessProfile?

    private static let memoryLimit = 6

    private var memory = [String: LoudnessProfile]()
    private var recency = [String]()
    @Published private var failed = Set<String>()
    private var chain: Task<Void, Never>?
    private var wanted = [String]()
    private var subscriptions = Set<AnyCancellable>()

    /// 這首的資料，還沒備妥就是 nil。下一首通常已經先備好，剛換歌的那一格就拿得到，波形與 VU 錶不會空一下
    func profile(for path: String?) -> LoudnessProfile? {
        guard let path else { return nil }
        return (path == currentPath ? currentProfile : nil) ?? memory[path]
    }

    /// 讀不出來的檔案，不會有資料了
    func hasFailed(_ path: String) -> Bool { failed.contains(path) }

    /// 訂閱播放狀態與設定，只在兩個顯示都關閉時不分析
    func attach(to player: PlaybackCoordinator, settings: AppSettings) {
        subscriptions.removeAll()
        let refresh: () -> Void = { [weak self, weak player] in
            guard let self, let player else { return }
            self.refresh(player: player, settings: settings)
        }
        // 發布在值改變之前，延到下一輪再讀才是新值
        player.objectWillChange.receive(on: DispatchQueue.main).sink { _ in refresh() }.store(in: &subscriptions)
        settings.$showsVUMeter.combineLatest(settings.$showsWaveform)
            .receive(on: DispatchQueue.main).sink { _ in refresh() }.store(in: &subscriptions)
    }

    private func refresh(player: PlaybackCoordinator, settings: AppSettings) {
        var paths = [String]()
        // 串流只有波形用得到檔案，VU 錶聽的是 tap
        func path(of item: QueueItem) -> String? {
            item.route == .local || settings.showsWaveform ? item.waveformFile?.path : nil
        }
        var current: String?
        if settings.showsVUMeter || settings.showsWaveform, player.status != .idle {
            current = player.currentItem.flatMap(path)
            if let current { paths.append(current) }
            if let index = player.currentIndex, player.queue.indices.contains(index + 1),
               let next = path(of: player.queue[index + 1]), !paths.contains(next) { paths.append(next) }
        }
        if current != currentPath {
            currentPath = current
            currentProfile = current.flatMap { memory[$0] }
        }
        guard paths != wanted else { return }
        wanted = paths
        chain?.cancel()
        let pending = paths.filter { memory[$0] == nil && !failed.contains($0) }
        guard !pending.isEmpty else { return }
        chain = Task.detached(priority: .utility) { [weak self] in
            // 先目前這首，再下一首
            for path in pending {
                if Task.isCancelled { return }
                let url = URL(fileURLWithPath: path)
                let profile = Self.loadOrAnalyze(url: url)
                if Task.isCancelled { return }
                await self?.finish(path: path, profile: profile)
            }
        }
    }

    private func finish(path: String, profile: LoudnessProfile?) {
        guard let profile else {
            failed.insert(path)
            return
        }
        memory[path] = profile
        recency.removeAll { $0 == path }
        recency.append(path)
        while recency.count > Self.memoryLimit { memory[recency.removeFirst()] = nil }
        if path == currentPath { currentProfile = profile }
    }

    // MARK: Disk cache (runs on a background task)

    /// key 含路徑、修改時間與檔案大小，檔案被改過就會重新分析
    nonisolated static func cacheFile(for url: URL) -> URL? {
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let modified = values.contentModificationDate, let size = values.fileSize else { return nil }
        let key = "\(url.path)|\(modified.timeIntervalSince1970)|\(size)"
        let hash = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return AppPaths.loudnessCache.appendingPathComponent(hash + ".loud")
    }

    nonisolated static func loadOrAnalyze(url: URL) -> LoudnessProfile? {
        let cache = cacheFile(for: url)
        if let cache, let data = try? Data(contentsOf: cache), let profile = LoudnessProfile(serialized: data) { return profile }
        guard let profile = LoudnessAnalyzer.analyze(url: url, isCancelled: { Task.isCancelled }) else { return nil }
        if let cache {
            try? FileManager.default.createDirectory(at: AppPaths.loudnessCache, withIntermediateDirectories: true)
            try? profile.serialized.write(to: cache, options: .atomic)
        }
        return profile
    }
}
