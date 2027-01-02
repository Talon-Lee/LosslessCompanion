//
//  UpdateManager.swift
//  LosslessCompanion
//
//  檢查 GitHub 上有沒有新版、下載、替換自己並重新打開。
//  檢查是自動的，更新不是：重新打開會中斷播放、清空待播清單，所以一定要使用者按下才開始。
//

import AppKit
import Combine

/// 進度一秒變二十次，獨立出來，側欄與整個更新視窗才不會跟著重算
@MainActor
final class UpdateDownloadProgress: ObservableObject {
    @Published fileprivate(set) var received: Int64 = 0
    @Published fileprivate(set) var total: Int64 = 0

    var fraction: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }
}

extension UpdateStore {
    static let standard = UpdateStore(folder: AppPaths.support.appendingPathComponent("Update"))
}

/// 對外面做的事。測試時換成假的
struct UpdateServices {
    var current = AppVersion.current
    var now: () -> Date = Date.init
    var location = InstallLocation.current
    var store = UpdateStore.standard
    var fetch: () async throws -> [GitHubRelease] = { try await UpdateFeed.fetch() }
    var trusts: (URL) -> Bool = UpdateFeed.isTrusted
    /// 下載、解開並檢查，完成後新版在 staging.bundle
    var prepare: (AvailableUpdate, UpdateStaging, @escaping @Sendable (UpdateProgress) -> Void) async throws -> Void = { update, staging, progress in
        try await UpdatePackage.prepare(update, in: staging, verifier: UpdateVerifier(), current: .current, progress: progress)
    }
    /// 收件匣、整理與輸出正在改檔案
    var isChangingFiles: @MainActor () -> Bool = { AppModel.shared.inbox.isWorking || FileWork.shared.isRunning }
    /// 啟動輔助程序並結束 App。正常的話不會返回；返回或丟出錯誤都代表沒有結束
    var restart: @MainActor (UpdateStore) async throws -> Void = { try await UpdateRestart.perform(store: $0) }
    var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
}

@MainActor
final class UpdateManager: ObservableObject {
    static let shared = UpdateManager()

    enum Phase: Equatable {
        /// 視窗裡顯示找到的新版
        case idle
        case checking
        case upToDate
        case checkFailed(UpdateCheckError)
        case downloading
        case verifying
        case waitingForFiles
        case restarting
        case failed(UpdateFailure)
    }

    /// 手動檢查的結果要顯示在哪裡
    enum Presentation { case window, inline }

    private enum Key {
        static let lastCheck = "LC.Update.LastCheckDate"
        static let skipped = "LC.Update.SkippedVersion"
        static let available = "LC.Update.AvailableRelease"
    }

    private static let launchDelay: Duration = .seconds(3)
    private static let cooldown: TimeInterval = 12 * 60 * 60
    /// App 會在背景開好幾天，隔一陣子看一次冷卻到期了沒
    private static let tick: Duration = .seconds(30 * 60)
    private static let updatedNoticeTime: Duration = .seconds(10)

    @Published private(set) var available: AvailableUpdate?
    @Published private(set) var isChecking = false
    @Published private(set) var phase = Phase.idle
    @Published var isWindowShown = false { didSet { if !isWindowShown, oldValue { clearResult() } } }
    /// 剛更新完，側欄短暫顯示「已更新到 vX」
    @Published private(set) var updatedTo: AppVersion?

    /// 取消之後還要幾秒收拾，這段時間不能再按一次
    @Published private(set) var isInstalling = false

    let progress = UpdateDownloadProgress()
    var current: AppVersion { services.current }

    private let defaults: UserDefaults
    private let services: UpdateServices
    private var checksAutomatically = false
    private var schedule: Task<Void, Never>?
    private var installation: Task<Void, Never>? { didSet { isInstalling = installation != nil } }
    /// 剛更新完的新版還沒回報自己跑起來了
    private var unreportedStart: UUID?

    init(defaults: UserDefaults = .standard, services: UpdateServices? = nil) {
        self.defaults = defaults
        var services = services ?? UpdateServices()
        #if DEBUG
        if let feed = UpdateDebug.feed {
            services.fetch = { try await UpdateFeed.fetch(from: feed) }
            services.trusts = { _ in true }
        }
        #endif
        self.services = services
    }

    // MARK: - 啟動與結束

    /// App 打開後呼叫一次：先處理上一次更新留下的事，再開始自動檢查
    func start(checksAutomatically: Bool) {
        finishLastUpdate()
        self.checksAutomatically = checksAutomatically
        guard checksAutomatically else { return }
        restoreAvailable()
        startSchedule(after: Self.launchDelay)
    }

    /// 設定裡的開關
    func setChecksAutomatically(_ isOn: Bool) {
        guard isOn != checksAutomatically else { return }
        checksAutomatically = isOn
        schedule?.cancel()
        schedule = nil
        if isOn { startSchedule(after: .zero) }
        else {
            defaults.removeObject(forKey: Key.available)
            if installation == nil { available = nil }
        }
    }

    private func startSchedule(after delay: Duration) {
        schedule = Task { [weak self] in
            try? await Task.sleep(for: delay)
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: Self.tick)
            }
        }
    }

    func applicationWillTerminate() {
        // 打開後馬上被使用者結束，也算跑起來過，輔助程序才不會換回舊版
        reportStart()
    }

    // MARK: - 檢查

    /// 背景檢查：還在冷卻、正在更新時不查，失敗了什麼都不顯示
    func check() async {
        guard installation == nil, !isWindowShown, isCheckDue else { return }
        _ = await runCheck(ignoresSkipped: false)
    }

    /// 使用者要求的檢查：不管冷卻與略過的版本，一定顯示結果
    func checkNow(showing presentation: Presentation) async {
        // 背景正在查就讓它查完，不打開一個什麼都沒有的視窗
        guard installation != nil || !isChecking else { return }
        if presentation == .window { isWindowShown = true }
        guard installation == nil else { return }
        phase = .checking
        let result = await runCheck(ignoresSkipped: true)
        guard phase == .checking else { return }
        switch result {
        case .success(let update):
            phase = update == nil ? .upToDate : .idle
            if update != nil { isWindowShown = true }
        case .failure(let error):
            phase = .checkFailed(error)
        }
    }

    var isCheckDue: Bool {
        guard let last = defaults.object(forKey: Key.lastCheck) as? Date else { return true }
        // 時鐘被往回調過的話，上次檢查會在未來
        return !(0..<Self.cooldown).contains(services.now().timeIntervalSince(last))
    }

    private func runCheck(ignoresSkipped: Bool) async -> Result<AvailableUpdate?, UpdateCheckError> {
        guard !isChecking else { return .success(available) }
        isChecking = true
        defer { isChecking = false }
        do {
            let releases = try await services.fetch()
            // 失敗不記時間，下次再試
            defaults.set(services.now(), forKey: Key.lastCheck)
            let update = UpdateFeed.latest(in: releases, after: current, trusts: services.trusts)
            // 查的途中已經開始更新了，不要換掉正在裝的那一版
            guard installation == nil else { return .success(available) }
            setAvailable(update.flatMap { !ignoresSkipped && $0.version == skippedVersion ? nil : $0 })
            return .success(available)
        }
        catch { return .failure(error as? UpdateCheckError ?? .unreachable) }
    }

    private var skippedVersion: AppVersion? { defaults.string(forKey: Key.skipped).flatMap(AppVersion.init) }

    private func setAvailable(_ update: AvailableUpdate?) {
        if available != update { available = update }
        if let update { defaults.set(try? JSONEncoder().encode(update), forKey: Key.available) }
        else { defaults.removeObject(forKey: Key.available) }
    }

    /// 還在冷卻時重開 App，上次找到的新版照樣顯示
    private func restoreAvailable() {
        guard available == nil, let data = defaults.data(forKey: Key.available) else { return }
        guard let update = try? JSONDecoder().decode(AvailableUpdate.self, from: data), update.version > current,
              update.version != skippedVersion, services.trusts(update.downloadURL), services.trusts(update.pageURL) else {
            defaults.removeObject(forKey: Key.available)
            return
        }
        available = update
    }

    // MARK: - 更新視窗

    /// 側欄的膠囊
    func showAvailable() {
        clearResult()
        isWindowShown = true
    }

    func skip() {
        guard installation == nil, let version = available?.version else { return }
        defaults.set(version.description, forKey: Key.skipped)
        setAvailable(nil)
        isWindowShown = false
    }

    func openPage() { if let update = available { services.open(update.pageURL) } }
    func openInstaller() { if let update = available { services.open(update.downloadURL) } }

    /// 不能在程式裡更新的原因，有的話主按鈕改成下載安裝檔
    var installerReason: InstallerReason? { available?.needsInstaller == true ? .release : services.location.problem }

    /// 關掉視窗或離開設定頁就回到平常的樣子，下次打開不會還停在上次的結果
    func clearResult() {
        if installation == nil, phase != .idle { phase = .idle }
    }

    // MARK: - 更新

    /// 取消之後、做完之前又按一次都不會重複開始
    func install() {
        guard installation == nil, let update = available, installerReason == nil, !services.isChangingFiles() else { return }
        UpdateDebug.log("install \(update.version)")
        progress.received = 0
        progress.total = update.size
        phase = .downloading
        installation = Task {
            let result: Phase
            do { try await perform(update) }
            catch is CancellationError { result = .idle }
            catch { result = .failed(UpdateFailure(error)) }
            UpdateDebug.log("install ended \(result)")
            installation = nil
            phase = result
        }
    }

    /// 已經在替換的話就不能取消了
    var canCancel: Bool { isInstalling && phase != .restarting }

    func cancel() {
        guard canCancel else { return }
        installation?.cancel()
        phase = .idle
    }

    /// 順利的話 App 會在這裡結束，所以能返回的只有錯誤
    private func perform(_ update: AvailableUpdate) async throws -> Never {
        let bundle = services.location.bundle
        let id = UUID()
        let staging = try UpdateStaging.create(id: id, for: bundle)
        UpdateDebug.log("staging \(staging.folder.path)")
        let store = services.store
        do {
            var journal = UpdateJournal(id: id, from: current, to: update.version, bundle: bundle.path, staging: staging.folder.path)
            try store.save(journal)
            try await services.prepare(update, staging) { [weak self] in self?.report($0) }
            phase = .verifying
            if services.location.needsOwnership {
                let location = services.location
                try await Task.detached { try location.takeOwnership() }.value
            }
            // 收件匣隨時可能自己開始處理新檔案。從這次看完到 App 結束都在主執行緒上，不會再有新的開始
            while services.isChangingFiles() {
                phase = .waitingForFiles
                try await Task.sleep(for: .milliseconds(300))
            }
            try Task.checkCancellation()
            phase = .restarting
            journal.phase = .waiting
            journal.appPID = getpid()
            try store.save(journal)
            try await services.restart(store)
            throw store.load()?.failure ?? UpdateFailure.appDidNotQuit
        }
        catch {
            staging.remove()
            store.clear()
            throw error
        }
    }

    private nonisolated func report(_ value: UpdateProgress) {
        Task { @MainActor in
            guard installation != nil, phase == .downloading else { return }
            switch value {
            case .downloading(let received, _): progress.received = max(progress.received, received)
            case .verifying: phase = .verifying
            }
        }
    }

    // MARK: - 上一次更新

    private func finishLastUpdate() {
        guard let journal = services.store.load() else { return }
        guard journal.bundle == services.location.bundle.path else {
            // 別處的另一份 App 留下的。它的輔助程序已經不在了才清
            if !isHelperRunning(journal) { discard(journal) }
            return
        }
        UpdateDebug.log("found journal \(journal.phase.rawValue)")
        switch journal.phase {
        case .preparing:
            // 下載途中 App 結束了，沒有動到任何東西
            discard(journal)
        case .waiting, .replaced:
            if journal.to == current { confirmUpdate(journal) }
            else { waitForHelper(journal) }
        case .abandoned, .restored:
            show(journal.failure ?? .interrupted, of: journal)
        }
    }

    /// 這就是剛換上的新版。跑了兩秒都沒事才回報，一打開就當掉的版本不會來到這裡
    private func confirmUpdate(_ journal: UpdateJournal) {
        guard !services.store.hasStarted(journal.id) else { discard(journal); return }
        unreportedStart = journal.id
        setAvailable(nil)
        Task {
            try? await Task.sleep(for: .seconds(2))
            #if DEBUG
            if UpdateDebug.has("hang@\(current)") { return }
            #endif
            reportStart()
            updatedTo = journal.to
            UpdateDebug.log("updated")
            await waitUntilHelperEnds(journal)
            discard(journal)
            UpdateDebug.log("settled")
            try? await Task.sleep(for: Self.updatedNoticeTime)
            updatedTo = nil
        }
    }

    private func reportStart() {
        guard let id = unreportedStart else { return }
        unreportedStart = nil
        services.store.markStarted(id)
    }

    /// 還是舊版，輔助程序卻還沒說結果：使用者在它等待的時候自己打開了 App，或是它中途不見了
    private func waitForHelper(_ journal: UpdateJournal) {
        Task {
            await waitUntilHelperEnds(journal)
            let latest = services.store.load() ?? journal
            show(latest.failure ?? .interrupted, of: latest)
        }
    }

    private func isHelperRunning(_ journal: UpdateJournal) -> Bool {
        guard let pid = journal.helperPID else { return false }
        // 換過之後，它的執行檔在暫存資料夾裡
        return BundleProcesses.isRunning(pid, from: URL(fileURLWithPath: journal.bundle))
            || BundleProcesses.path(of: pid)?.contains(journal.id.uuidString) == true
    }

    private func waitUntilHelperEnds(_ journal: UpdateJournal) async {
        for _ in 0..<600 where isHelperRunning(services.store.load() ?? journal) {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private func discard(_ journal: UpdateJournal) {
        UpdateStaging(journal: journal)?.remove()
        services.store.clear()
    }

    private func show(_ failure: UpdateFailure, of journal: UpdateJournal) {
        discard(journal)
        restoreAvailable()
        phase = .failed(failure)
        isWindowShown = true
        UpdateDebug.log("showing failure \(failure.rawValue)")
    }
}

#if DEBUG
extension UpdateManager {
    /// 截圖用：pill、ready、installer、downloading、verifying、restarting、failed、restored、updated、checking、latest、offline
    func injectPreview(_ state: String) {
        let environment = ProcessInfo.processInfo.environment
        let notes = environment["LC_PREVIEW_UPDATE_NOTES"].flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
        let page = URL(string: "https://github.com/\(UpdateFeed.repository)/releases")!
        if !["checking", "latest", "offline", "updated"].contains(state) {
            available = AvailableUpdate(version: AppVersion("0.4")!, notes: notes, pageURL: page, downloadURL: page, size: 10_131_375,
                                        sha256: nil, needsInstaller: state == "installer")
        }
        progress.total = 10_131_375
        progress.received = 4_210_000
        switch state {
        case "downloading": phase = .downloading
        case "verifying": phase = .verifying
        case "restarting": phase = .restarting
        case "failed": phase = .failed(.network)
        case "restored": phase = .failed(.crashed)
        case "updated": updatedTo = current
        case "checking": phase = .checking
        case "latest": phase = .upToDate
        case "offline": phase = .checkFailed(.unreachable)
        default: break
        }
        isInstalling = ["downloading", "verifying", "restarting"].contains(state)
        isWindowShown = !["pill", "updated"].contains(state)
    }
}
#endif

// MARK: - 結束並重新打開

@MainActor
enum UpdateRestart {
    private nonisolated static let readyTimeout: TimeInterval = 20

    /// 輔助程序說準備好了才結束 App。沒有結束成功就停掉它，什麼都不會被替換
    static func perform(store: UpdateStore) async throws {
        guard let executable = Bundle.main.executableURL else { throw UpdateFailure.helperDidNotStart }
        let helper = Process()
        helper.executableURL = executable
        helper.arguments = [UpdateHelper.launchFlag]
        helper.standardInput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        helper.standardOutput = pipe
        do { try helper.run() } catch { throw UpdateFailure.helperDidNotStart }
        let isReady = await Task.detached { waitForReady(pipe.fileHandleForReading, of: helper) }.value
        guard isReady else {
            helper.terminate()
            throw UpdateFailure.helperDidNotStart
        }
        UpdateDebug.log("quitting sheet=\(NSApp.windows.contains { $0.attachedSheet != nil })")
        // 開著對話框時系統會擋下結束的要求，更新視窗自己就是一個
        NSApp.windows.forEach { $0.preventsApplicationTerminationWhenModal = false }
        #if DEBUG
        UpdateDebug.startLinger()
        if UpdateDebug.has("stay") {
            await Task.detached { helper.waitUntilExit() }.value
            return
        }
        #endif
        NSApp.terminate(nil)
        // 還能執行到這裡，代表結束的要求被擋下來了
        helper.terminate()
        await Task.detached { helper.waitUntilExit() }.value
    }

    private nonisolated static func waitForReady(_ output: FileHandle, of helper: Process) -> Bool {
        let limit = DispatchWorkItem { helper.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + readyTimeout, execute: limit)
        defer { limit.cancel() }
        return String(decoding: output.availableData, as: UTF8.self).hasPrefix(UpdateHelper.ready)
    }
}
