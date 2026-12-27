//
//  TrackChangeNotifier.swift
//  LosslessCompanion
//
//  App 不在前景時換歌，螢幕右上角跳出通知顯示開始播放的歌，和 Apple Music 一樣。
//  只觀察播放佇列的狀態；封面在背景縮圖寫檔，不碰播放引擎，也不在音訊執行緒上做事。
//

import AppKit
import Combine
import ImageIO
import OSLog
import UniformTypeIdentifiers
import UserNotifications

/// 什麼時候該跳通知。沒有副作用，可以直接測試
struct TrackChangeGate {
    /// 佇列目前這首，以及它被選到的那一刻 App 是否在背景
    private var currentID: String?
    private var selectedInBackground = false
    /// 上一首確實開始播的歌。暫停後繼續、拖動進度、換取樣率時的暫停都還是同一首，不會再跳
    private var startedID: String?

    /// 歌曲或播放狀態改變時呼叫。回傳 true 代表這首剛開始播，而且從換歌到開始播 App 都在背景
    mutating func update(itemID: String?, status: PlaybackCoordinator.Status, isAppActive: Bool) -> Bool {
        guard let itemID, status != .idle else {
            currentID = nil
            startedID = nil
            return false
        }
        if itemID != currentID {
            currentID = itemID
            // 在前景點了歌才切到別的 App，串流晚幾秒才開始播，這首仍是使用者自己選的
            selectedInBackground = !isAppActive
        }
        guard status == .playing, itemID != startedID else { return false }
        startedID = itemID
        return selectedInBackground && !isAppActive
    }
}

/// 觀察播放佇列，在背景換成新的一首並開始播時回報
final class TrackChangeWatcher {
    private var gate = TrackChangeGate()
    private var cancellable: AnyCancellable?

    init(player: PlaybackCoordinator, isAppActive: @escaping () -> Bool, onTrackStarted: @escaping (QueueItem) -> Void) {
        // @Published 在值改變之前送出，延到主執行緒的下一輪再讀，才是改變後的狀態
        cancellable = Publishers.Merge3(player.$status.map { _ in () },
                                        player.$currentIndex.map { _ in () },
                                        player.$queue.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak player] in
                guard let self, let player else { return }
                // 使用者在 Music 播的歌，Music 自己會通知
                let item = player.status == .idle || player.isFollowingMusic ? nil : player.currentItem
                if self.gate.update(itemID: item?.id, status: player.status, isAppActive: isAppActive()), let item {
                    onTrackStarted(item)
                }
            }
    }
}

/// 背景換歌通知。同一個識別碼，新的歌取代上一則，不會在通知中心堆成一串
final class TrackChangeNotifier: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    /// 由 App delegate 在啟動時建立；單元測試不建立，不碰系統通知
    private(set) static var shared: TrackChangeNotifier?

    static let requestIdentifier = "now-playing"

    /// 使用者在系統設定關掉了本 App 的通知，設定頁要提示
    @Published private(set) var isDenied = false
    @Published private(set) var authorization = UNAuthorizationStatus.notDetermined

    private let settings: AppSettings
    private let center = UNUserNotificationCenter.current()
    private var watcher: TrackChangeWatcher?
    private var cancellables = Set<AnyCancellable>()
    /// 每則通知遞增；封面讀回來時已經換了下一首，就不再送出這則
    private var postGeneration = 0
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "LosslessCompanion", category: "notifications")

    /// 通知上的縮圖很小，256 px 就夠清楚
    private static let artworkSide: CGFloat = 128
    /// 封面通常在快取裡；串流的封面要向 Music 要，等太久通知就晚了，這時先不附封面
    private static let artworkTimeout: TimeInterval = 1.5

    static func start(player: PlaybackCoordinator, settings: AppSettings, requestsAuthorization: Bool) {
        guard shared == nil else { return }
        let notifier = TrackChangeNotifier(player: player, settings: settings)
        shared = notifier
        if requestsAuthorization, settings.notifiesTrackChanges { notifier.requestAuthorization() }
        else { notifier.refreshAuthorization() }
    }

    private init(player: PlaybackCoordinator, settings: AppSettings) {
        self.settings = settings
        super.init()
        center.delegate = self
        watcher = TrackChangeWatcher(player: player, isAppActive: { NSApp.isActive }) { [weak self] item in
            self?.trackStarted(item)
        }
        // 打開開關時才需要問；在系統設定改過權限的話，回到 App 時重新讀
        settings.$notifiesTrackChanges.dropFirst().removeDuplicates()
            .sink { [weak self] isOn in
                if isOn { self?.requestAuthorization() }
                else { self?.removeDelivered() }
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.refreshAuthorization() }
            .store(in: &cancellables)
    }

    // MARK: - Authorization

    /// 只要橫幅，不要聲音與標記。第一次會跳出系統的允許詢問，之後直接傳回已決定的結果
    func requestAuthorization() {
        center.requestAuthorization(options: [.alert]) { [weak self] granted, error in
            if let error {
                self?.logger.error("authorization request failed: \(error.localizedDescription, privacy: .public) (\((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public))")
            }
            else {
                self?.logger.info("authorization granted=\(granted, privacy: .public)")
            }
            self?.refreshAuthorization()
        }
    }

    func refreshAuthorization() {
        center.getNotificationSettings { [weak self] notificationSettings in
            let status = notificationSettings.authorizationStatus
            DispatchQueue.main.async { self?.note(status) }
        }
    }

    private func note(_ status: UNAuthorizationStatus) {
        if authorization != status {
            authorization = status
            logger.info("authorization status=\(status.rawValue, privacy: .public)")
        }
        let isDenied = status == .denied
        if self.isDenied != isDenied { self.isDenied = isDenied }
    }

    // MARK: - Posting

    private func trackStarted(_ item: QueueItem) {
        guard settings.notifiesTrackChanges, let content = Self.content(for: item) else { return }
        postGeneration &+= 1
        let generation = postGeneration
        let source = item.artworkSource
        Task { @MainActor [weak self] in
            // 每次都問系統：在系統設定打開通知時 App 可能一直在背景，記住的狀態還是舊的
            guard let status = await self?.center.notificationSettings().authorizationStatus else { return }
            self?.note(status)
            guard status == .authorized || status == .provisional else { return }
            let artwork = await Self.artworkFile(for: source, timeout: Self.artworkTimeout)
            guard let self, generation == self.postGeneration, self.settings.notifiesTrackChanges else {
                if let artwork { try? FileManager.default.removeItem(at: artwork) }
                return
            }
            self.post(content, artwork: artwork)
        }
    }

    /// 標題是歌名，副標題是「歌手 — 專輯」，缺的部分省略。沒有聲音
    static func content(for item: QueueItem) -> UNMutableNotificationContent? {
        guard let caption = TrackCaption(item) else { return nil }
        let content = UNMutableNotificationContent()
        content.title = caption.title
        if let detail = caption.detail { content.subtitle = detail }
        content.sound = nil
        content.threadIdentifier = requestIdentifier
        return content
    }

    /// 給 Debug 指令用：不管 App 在不在前景，直接送出這首的通知
    func post(_ item: QueueItem) {
        guard let content = Self.content(for: item) else { return }
        postGeneration &+= 1
        let generation = postGeneration
        let source = item.artworkSource
        Task { @MainActor [weak self] in
            let artwork = await Self.artworkFile(for: source, timeout: Self.artworkTimeout)
            guard let self, generation == self.postGeneration else { return }
            self.post(content, artwork: artwork)
        }
    }

    private func post(_ content: UNMutableNotificationContent, artwork: URL?) {
        if let artwork {
            do {
                // 系統會把檔案搬進自己的資料夾，送出後暫存檔就不在了
                content.attachments = [try UNNotificationAttachment(identifier: "artwork", url: artwork,
                                                                    options: [UNNotificationAttachmentOptionsTypeHintKey: UTType.jpeg.identifier])]
            }
            catch {
                try? FileManager.default.removeItem(at: artwork)
                logger.error("artwork attachment failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        removeDelivered()
        let request = UNNotificationRequest(identifier: Self.requestIdentifier, content: content, trigger: nil)
        center.add(request) { [weak self] error in
            if let error {
                self?.logger.error("post failed: \(error.localizedDescription, privacy: .public) (\((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public))")
            }
        }
    }

    private func removeDelivered() {
        center.removePendingNotificationRequests(withIdentifiers: [Self.requestIdentifier])
        center.removeDeliveredNotifications(withIdentifiers: [Self.requestIdentifier])
    }

    // MARK: - Artwork

    /// 在背景讀縮圖並寫成暫存的 JPEG；逾時就傳回 nil，讀到一半的檔案之後自己刪掉
    private static func artworkFile(for source: ArtworkSource, timeout: TimeInterval) async -> URL? {
        if case .none = source { return nil }
        return await withCheckedContinuation { continuation in
            let once = ResumeOnce()
            Task.detached(priority: .utility) {
                let url = await writeArtwork(for: source)
                if once.claim() { continuation.resume(returning: url) }
                else if let url { try? FileManager.default.removeItem(at: url) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                if once.claim() { continuation.resume(returning: nil) }
            }
        }
    }

    private static func writeArtwork(for source: ArtworkSource) async -> URL? {
        guard let image = await ArtworkStore.shared.image(for: source, side: artworkSide),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NowPlaying-\(UUID().uuidString).jpg")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? url : nil
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// 在前景時不顯示：視窗上已經看得到正在播的歌
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([])
    }

    /// 點通知回到 App
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        DispatchQueue.main.async {
            MainWindow.bringForward()
            completionHandler()
        }
    }
}

/// 逾時與讀完兩邊只有先到的一方可以接續
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var isClaimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isClaimed { return false }
        isClaimed = true
        return true
    }
}
