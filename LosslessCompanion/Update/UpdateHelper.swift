//
//  UpdateHelper.swift
//  LosslessCompanion
//
//  App 不能替換正在執行的自己，所以由同一個執行檔的另一個程序來做：等 App 結束、DAC 交還之後換上新版、
//  重新打開，等新版回報跑起來了才刪掉舊版。新版打不開就換回舊版。
//  用同一個執行檔，macOS 看到的是同一個 App，原本允許過的權限才用得上。
//
//  這裡不顯示任何文字：換完之後，同一個路徑上已經是另一版的 App 了。
//

import AppKit

enum UpdateHelper {
    static let launchFlag = "--update-helper"
    /// 準備好了才寫出這一行，App 收到才會結束。不然輔助程序沒跑起來，App 就一去不回
    static let ready = "ready"

    struct Timing {
        /// App 收到結束的要求後最多等多久。平常不到一秒，交還 DAC 最慢約十秒
        var quit: TimeInterval = 60
        var output: TimeInterval = 20
        /// 新版打開後多久沒有回報就不等了。程序還在就當作成功
        var start: TimeInterval = 60
    }

    /// 以 launchFlag 啟動時取代 App 主程式
    static func run() -> Never {
        signal(SIGHUP, SIG_IGN)
        signal(SIGPIPE, SIG_IGN)
        setsid()
        var timing = Timing()
        #if DEBUG
        if let seconds = UpdateDebug.seconds("quit") { timing.quit = seconds }
        #endif
        guard let job = UpdateJob(store: .standard, bundle: InstallLocation.current.bundle, timing: timing) else {
            UpdateDebug.log("helper refused \(InstallLocation.current.bundle.path) \(String(describing: UpdateStore.standard.load()))")
            exit(1)
        }
        FileHandle.standardOutput.write(Data((ready + "\n").utf8))
        try? FileHandle.standardOutput.close()
        job.perform()
        exit(0)
    }
}

final class UpdateJob {
    private let store: UpdateStore
    private let bundle: URL
    private let staging: UpdateStaging
    private let appPID: pid_t
    private let verifier: UpdateVerifier
    private let timing: UpdateHelper.Timing
    private var journal: UpdateJournal
    private static let poll: useconds_t = 50_000

    /// 紀錄要是這個 App 自己寫的，而且新版還在原處、簽章正確
    init?(store: UpdateStore, bundle: URL, verifier: UpdateVerifier = UpdateVerifier(), timing: UpdateHelper.Timing = .init()) {
        guard let journal = store.load(), journal.phase == .waiting, journal.bundle == bundle.path, let appPID = journal.appPID,
              let staging = UpdateStaging(journal: journal),
              (try? verifier.check(staging.bundle, expected: journal.to, newerThan: journal.from)) != nil else { return nil }
        self.store = store
        self.bundle = bundle
        self.staging = staging
        self.appPID = appPID
        self.verifier = verifier
        self.timing = timing
        self.journal = journal
        self.journal.helperPID = getpid()
        guard (try? store.save(self.journal)) != nil else { return nil }
    }

    func perform() {
        do {
            try waitForExit()
            UpdateDebug.pause("beforeswap")
            // 等的時候檔案可能被動過，換上去之前再看一次
            try verifier.check(staging.bundle, expected: journal.to, newerThan: journal.from)
            // 使用者可能剛好又打開了 App，不能在它執行時換掉
            guard BundleProcesses.running(from: bundle).isEmpty else { throw UpdateFailure.interrupted }
            try BundleSwap.exchange(staging.bundle, bundle)
        }
        catch {
            abandon(UpdateFailure(error))
            return
        }
        UpdateDebug.pause("afterswap")
        journal.phase = .replaced
        try? store.save(journal)
        LSRegisterURL(bundle as CFURL, true)
        if let failure = openAndWait() { restore(failure) }
        else {
            // 新版在等這個程序結束才清掉紀錄，所以先刪舊版
            staging.remove()
            UpdateDebug.log("helper finished")
        }
    }

    // MARK: - 等 App 結束

    private func waitForExit() throws {
        guard wait(timing.quit, until: { !BundleProcesses.isRunning(self.appPID, from: self.bundle) }) else { throw UpdateFailure.appDidNotQuit }
        // 獨佔輸出的輔助程序結束時才把 DAC 還原。使用者自己又打開 App 也會停在這裡
        guard wait(timing.output, until: { BundleProcesses.running(from: self.bundle).isEmpty }) else { throw UpdateFailure.outputStillInUse }
    }

    private func wait(_ limit: TimeInterval, until isDone: () -> Bool) -> Bool {
        let end = ContinuousClock.now + .seconds(limit)
        while !isDone() {
            guard ContinuousClock.now < end else { return false }
            usleep(Self.poll)
        }
        return true
    }

    // MARK: - 打開新版

    /// 回傳 nil 代表新版跑起來了
    private func openAndWait() -> UpdateFailure? {
        guard let pid = open() else { return .cannotOpen }
        var hasEnded = false
        let isSettled = wait(timing.start) {
            if store.hasStarted(journal.id) { return true }
            hasEnded = !BundleProcesses.isRunning(pid, from: bundle)
            return hasEnded
        }
        // 寫完記號馬上被使用者結束，也算跑起來過
        if store.hasStarted(journal.id) { return nil }
        return isSettled && hasEnded ? .crashed : nil
    }

    /// 別的地方還有一份同樣的 App 在執行時，系統只會把那一份叫到前面，這時要指定開新的
    private func open() -> pid_t? {
        let pid = launch(asNewInstance: false)
        if let pid, pid > 0, BundleProcesses.path(of: pid) != nil, !BundleProcesses.isRunning(pid, from: bundle) {
            return launch(asNewInstance: true)
        }
        return pid
    }

    private func launch(asNewInstance: Bool) -> pid_t? {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = asNewInstance
        #if DEBUG
        UpdateDebug.passOn(to: configuration)
        #endif
        let opened = DispatchSemaphore(value: 0)
        var pid: pid_t?
        NSWorkspace.shared.openApplication(at: bundle, configuration: configuration) { app, error in
            UpdateDebug.log("open pid=\(app?.processIdentifier ?? 0) error=\(error.map { "\($0)" } ?? "none")")
            pid = error == nil ? app?.processIdentifier : nil
            opened.signal()
        }
        guard opened.wait(timeout: .now() + 60) == .success else { return BundleProcesses.running(from: bundle).first }
        // 打開後馬上結束的程序，系統給的編號是 -1
        if let found = pid, found <= 0 { return BundleProcesses.running(from: bundle).first ?? found }
        return pid
    }

    // MARK: - 沒有完成

    /// 還沒替換，舊版沒有動過。App 已經結束了就再打開它
    private func abandon(_ failure: UpdateFailure) {
        UpdateDebug.log("helper abandoned \(failure.rawValue)")
        staging.remove()
        journal.phase = .abandoned
        journal.failure = failure
        try? store.save(journal)
        if BundleProcesses.running(from: bundle).isEmpty { _ = open() }
    }

    private func restore(_ failure: UpdateFailure) {
        UpdateDebug.log("helper restoring \(failure.rawValue)")
        // 新版可能留下自己的輔助程序，等它們結束
        _ = wait(timing.output) { BundleProcesses.running(from: bundle).isEmpty }
        do { try BundleSwap.exchange(staging.bundle, bundle) }
        catch {
            // 換不回去的話，舊版就還在暫存資料夾裡，不能刪
            UpdateDebug.log("restore failed \(error)")
            return
        }
        LSRegisterURL(bundle as CFURL, true)
        staging.remove()
        journal.phase = .restored
        journal.failure = failure
        try? store.save(journal)
        _ = open()
    }
}
