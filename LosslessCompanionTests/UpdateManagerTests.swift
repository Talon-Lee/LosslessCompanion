//
//  UpdateManagerTests.swift
//  LosslessCompanionTests
//
//  檢查、略過、安裝、取消，以及重開後處理上一次更新。下載、重新啟動都換成假的。
//

import Combine
import XCTest
@testable import LosslessCompanion

private let repo = "https://github.com/Talon-Lee/LosslessCompanion"

@MainActor
private final class Fake {
    let clock = TestClock()
    var releases = [GitHubRelease]()
    var fetchError: UpdateCheckError?
    var holdsFetch = false
    var fetches = 0

    var holdsPrepare = false
    var prepareError: Error?
    var prepares = 0
    var staging: UpdateStaging?
    var reportsVerifying = true

    var isChangingFiles = false
    var changesFilesDuringPrepare = false

    var restarts = 0
    var atRestart: (UpdateStore) -> Void = { _ in }

    var opened = [URL]()

    func fetch() async throws -> [GitHubRelease] {
        fetches += 1
        while holdsFetch { try await Task.sleep(for: .milliseconds(10)) }
        if let fetchError { throw fetchError }
        return releases
    }

    func prepare(_ staging: UpdateStaging, progress: @Sendable (UpdateProgress) -> Void) async throws {
        prepares += 1
        self.staging = staging
        progress(.downloading(received: 1, total: 1_000))
        while holdsPrepare { try await Task.sleep(for: .milliseconds(10)) }
        if let prepareError { throw prepareError }
        try FileManager.default.createDirectory(at: staging.bundle, withIntermediateDirectories: true)
        if changesFilesDuringPrepare { isChangingFiles = true }
        if reportsVerifying { progress(.verifying) }
    }
}

private func releases(_ version: String, body: String = "notes") throws -> [GitHubRelease] {
    let file = "LosslessCompanion-\(version).dmg"
    let json: [[String: Any]] = [["tag_name": "mac-v\(version)", "body": body, "html_url": "\(repo)/releases/tag/mac-v\(version)",
                                  "draft": false, "prerelease": false,
                                  "assets": [["name": file, "state": "uploaded", "size": 1_000,
                                              "browser_download_url": "\(repo)/releases/download/mac-v\(version)/\(file)"]]]]
    return try JSONDecoder().decode([GitHubRelease].self, from: JSONSerialization.data(withJSONObject: json))
}

@MainActor
final class UpdateManagerTests: XCTestCase {
    private var root: URL!
    private var app: URL!
    private var store: UpdateStore!
    private var suite: String!
    private var defaults: UserDefaults!
    private var fake: Fake!
    private var stagings = [UpdateStaging]()
    private var processes = [Process]()
    private let files = FileManager.default

    override func setUp() async throws {
        root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        app = root.appendingPathComponent("apps/Test.app")
        try files.createDirectory(at: app, withIntermediateDirectories: true)
        store = UpdateStore(folder: root.appendingPathComponent("store"))
        // 用完整路徑當名稱，設定檔寫在暫存資料夾裡，不會留在 ~/Library/Preferences
        suite = root.appendingPathComponent("defaults").path
        defaults = UserDefaults(suiteName: suite)
        fake = Fake()
        fake.releases = try releases("0.4")
    }

    override func tearDown() async throws {
        fake.holdsFetch = false
        fake.holdsPrepare = false
        processes.forEach { stop($0) }
        processes = []
        stagings.forEach { $0.remove() }
        stagings = []
        fake.staging?.remove()
        defaults.removePersistentDomain(forName: suite)
        try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app.deletingLastPathComponent().path)
        try? files.removeItem(at: root)
    }

    private func makeManager(current: String = "0.3") -> UpdateManager {
        let fake = fake!
        var services = UpdateServices()
        services.current = AppVersion(current)!
        services.now = { fake.clock.date }
        services.location = InstallLocation(bundle: app)
        services.store = store
        services.fetch = { try await fake.fetch() }
        services.trusts = UpdateFeed.isTrusted
        services.prepare = { _, staging, progress in try await fake.prepare(staging, progress: progress) }
        services.isChangingFiles = { fake.isChangingFiles }
        services.restart = { store in
            fake.restarts += 1
            fake.atRestart(store)
        }
        services.open = { url in MainActor.assumeIsolated { fake.opened.append(url) } }
        return UpdateManager(defaults: defaults, services: services)
    }

    private func waitUntil(_ what: String = "", file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        let end = ContinuousClock.now + .seconds(5)
        while !condition() {
            if ContinuousClock.now > end { return XCTFail("等不到：\(what)", file: file, line: line) }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(100)) }

    private var lastCheck: Date? { defaults.object(forKey: "LC.Update.LastCheckDate") as? Date }
    private var stored: Data? { defaults.data(forKey: "LC.Update.AvailableRelease") }
    private let halfDay: TimeInterval = 12 * 60 * 60

    // MARK: - 檢查

    func testCheckFindsAndStores() async {
        let manager = makeManager()
        await manager.check()
        XCTAssertEqual(manager.available?.version.description, "0.4")
        XCTAssertNotNil(stored)
        XCTAssertEqual(lastCheck, fake.clock.date)
        XCTAssertFalse(manager.isWindowShown)
        XCTAssertEqual(manager.phase, .idle)
    }

    func testCooldown() async {
        let manager = makeManager()
        await manager.check()
        fake.clock.advance(halfDay - 1)
        await manager.check()
        XCTAssertEqual(fake.fetches, 1)
        fake.clock.advance(1)
        await manager.check()
        XCTAssertEqual(fake.fetches, 2)
    }

    func testLastCheckInTheFutureIsDue() async {
        let manager = makeManager()
        defaults.set(fake.clock.date.addingTimeInterval(60), forKey: "LC.Update.LastCheckDate")
        XCTAssertTrue(manager.isCheckDue)
        await manager.check()
        XCTAssertEqual(fake.fetches, 1)
    }

    func testFailedBackgroundCheckChangesNothing() async {
        fake.fetchError = .unreachable
        let manager = makeManager()
        await manager.check()
        XCTAssertNil(manager.available)
        XCTAssertEqual(manager.phase, .idle)
        XCTAssertFalse(manager.isWindowShown)
        XCTAssertNil(lastCheck)
        XCTAssertFalse(manager.isChecking)
    }

    func testSkippedVersionHiddenFromBackgroundCheck() async {
        defaults.set("0.4", forKey: "LC.Update.SkippedVersion")
        let manager = makeManager()
        await manager.check()
        XCTAssertEqual(fake.fetches, 1)
        XCTAssertNil(manager.available)
        XCTAssertNil(stored)
    }

    func testManualWindowCheckIgnoresCooldownAndSkip() async {
        defaults.set("0.4", forKey: "LC.Update.SkippedVersion")
        defaults.set(fake.clock.date, forKey: "LC.Update.LastCheckDate")
        fake.holdsFetch = true
        let manager = makeManager()
        let task = Task { await manager.checkNow(showing: .window) }
        await waitUntil("fetch") { fake.fetches == 1 }
        XCTAssertTrue(manager.isWindowShown)
        XCTAssertTrue(manager.isChecking)
        XCTAssertEqual(manager.phase, .checking)
        fake.holdsFetch = false
        await task.value
        XCTAssertEqual(manager.available?.version.description, "0.4")
        XCTAssertEqual(manager.phase, .idle)
        XCTAssertTrue(manager.isWindowShown)
    }

    func testManualCheckUpToDate() async {
        let manager = makeManager(current: "0.4")
        await manager.checkNow(showing: .window)
        XCTAssertEqual(manager.phase, .upToDate)
        XCTAssertNil(manager.available)
        manager.isWindowShown = false
        XCTAssertEqual(manager.phase, .idle)
    }

    func testManualCheckFailures() async {
        for error in [UpdateCheckError.unreachable, .rateLimited] {
            fake.fetchError = error
            let manager = makeManager()
            await manager.checkNow(showing: .window)
            XCTAssertEqual(manager.phase, .checkFailed(error))
            XCTAssertNil(lastCheck)
        }
    }

    func testInlineCheck() async throws {
        let upToDate = makeManager(current: "0.4")
        await upToDate.checkNow(showing: .inline)
        XCTAssertFalse(upToDate.isWindowShown)
        XCTAssertEqual(upToDate.phase, .upToDate)
        let manager = makeManager()
        await manager.checkNow(showing: .inline)
        XCTAssertTrue(manager.isWindowShown)
        XCTAssertEqual(manager.phase, .idle)
    }

    func testClosingWindowWhileChecking() async {
        fake.holdsFetch = true
        let manager = makeManager()
        let task = Task { await manager.checkNow(showing: .window) }
        await waitUntil("fetch") { fake.fetches == 1 }
        manager.isWindowShown = false
        fake.holdsFetch = false
        await task.value
        XCTAssertFalse(manager.isWindowShown)
        XCTAssertEqual(manager.phase, .idle)
        XCTAssertFalse(manager.isChecking)
    }

    func testFiftyConcurrentChecksFetchOnce() async {
        fake.holdsFetch = true
        let manager = makeManager()
        var called = 0
        let tasks = (0..<50).map { index in
            Task { @MainActor in
                called += 1
                if index % 2 == 0 { await manager.check() }
                else { await manager.checkNow(showing: .inline) }
            }
        }
        await waitUntil("all calls") { called == 50 && fake.fetches >= 1 }
        await settle()
        fake.holdsFetch = false
        for task in tasks { await task.value }
        XCTAssertEqual(fake.fetches, 1)
        XCTAssertFalse(manager.isChecking)
    }

    // MARK: - 上次找到的新版

    func testStoredUpdateShownWithoutFetching() async {
        await makeManager().check()
        let manager = makeManager()
        manager.start(checksAutomatically: true)
        XCTAssertEqual(manager.available?.version.description, "0.4")
        XCTAssertEqual(fake.fetches, 1)
        manager.setChecksAutomatically(false)
    }

    func testStoredUpdateNotShown() async {
        await makeManager().check()
        let data = stored

        let off = makeManager()
        off.start(checksAutomatically: false)
        XCTAssertNil(off.available)

        for current in ["0.4", "0.5"] {
            defaults.set(data, forKey: "LC.Update.AvailableRelease")
            let newer = makeManager(current: current)
            newer.start(checksAutomatically: true)
            XCTAssertNil(newer.available, current)
            XCTAssertNil(stored, current)
            newer.setChecksAutomatically(false)
        }

        defaults.set(data, forKey: "LC.Update.AvailableRelease")
        defaults.set("0.4", forKey: "LC.Update.SkippedVersion")
        let skipped = makeManager()
        skipped.start(checksAutomatically: true)
        XCTAssertNil(skipped.available)
        skipped.setChecksAutomatically(false)
    }

    func testCorruptedStoredUpdateIsRemoved() {
        defaults.set(Data("junk".utf8), forKey: "LC.Update.AvailableRelease")
        let manager = makeManager()
        manager.start(checksAutomatically: true)
        XCTAssertNil(manager.available)
        XCTAssertNil(stored)
        manager.setChecksAutomatically(false)
    }

    func testTurningChecksOffAndOn() async {
        let manager = makeManager()
        await manager.check()
        manager.start(checksAutomatically: true)
        manager.setChecksAutomatically(false)
        XCTAssertNil(manager.available)
        XCTAssertNil(stored)
        fake.clock.advance(halfDay)
        manager.setChecksAutomatically(true)
        await waitUntil("fetch again") { fake.fetches == 2 && manager.available != nil }
        manager.setChecksAutomatically(false)
    }

    func testSkip() async throws {
        let manager = makeManager()
        await manager.check()
        manager.showAvailable()
        manager.skip()
        XCTAssertEqual(defaults.string(forKey: "LC.Update.SkippedVersion"), "0.4")
        XCTAssertNil(manager.available)
        XCTAssertNil(stored)
        XCTAssertFalse(manager.isWindowShown)
        fake.releases = try releases("0.5")
        fake.clock.advance(halfDay)
        await manager.check()
        XCTAssertEqual(manager.available?.version.description, "0.5")
    }

    // MARK: - 安裝

    private func foundUpdate() async -> UpdateManager {
        let manager = makeManager()
        await manager.checkNow(showing: .window)
        XCTAssertNotNil(manager.available)
        return manager
    }

    private func assertCleanedUp(line: UInt = #line) {
        if let staging = fake.staging { XCTAssertFalse(files.fileExists(atPath: staging.folder.path), "staging", line: line) }
        XCTAssertFalse(files.fileExists(atPath: store.folder.path), "store", line: line)
    }

    func testInstallHappyPath() async throws {
        let manager = await foundUpdate()
        var phases = [UpdateManager.Phase]()
        let watching = manager.$phase.sink { phases.append($0) }
        defer { watching.cancel() }
        var journal: UpdateJournal?
        var stagingExisted = false
        var phaseAtRestart: UpdateManager.Phase?
        var canCancel: Bool?
        fake.atRestart = { store in
            journal = store.load()
            stagingExisted = journal.map { FileManager.default.fileExists(atPath: $0.staging) } ?? false
            canCancel = manager.canCancel
            manager.cancel()
            phaseAtRestart = manager.phase
        }
        manager.install()
        XCTAssertTrue(manager.isInstalling)
        await waitUntil("install end") { !manager.isInstalling }

        XCTAssertEqual(fake.restarts, 1)
        XCTAssertEqual(canCancel, false)
        XCTAssertEqual(phaseAtRestart, .restarting)
        let order = phases.reduce(into: [UpdateManager.Phase]()) { if $0.last != $1 { $0.append($1) } }
        XCTAssertEqual(order, [.idle, .downloading, .verifying, .restarting, .failed(.appDidNotQuit)])
        XCTAssertEqual(journal?.phase, .waiting)
        XCTAssertEqual(journal?.appPID, getpid())
        XCTAssertEqual(journal?.from.description, "0.3")
        XCTAssertEqual(journal?.to.description, "0.4")
        XCTAssertEqual(journal?.bundle, app.path)
        XCTAssertEqual(journal?.staging, fake.staging?.folder.path)
        XCTAssertTrue(stagingExisted)
        XCTAssertFalse(URL(fileURLWithPath: journal?.staging ?? "x.app").lastPathComponent.hasSuffix(".app"))
        assertCleanedUp()
    }

    func testHelperFailureInJournalIsShown() async {
        let manager = await foundUpdate()
        fake.atRestart = { store in
            var journal = store.load()!
            journal.failure = .noPermission
            try! store.save(journal)
        }
        manager.install()
        await waitUntil("install end") { !manager.isInstalling }
        XCTAssertEqual(manager.phase, .failed(.noPermission))
        assertCleanedUp()
    }

    func testRepeatedInstallPreparesOnce() async {
        let manager = await foundUpdate()
        fake.holdsPrepare = true
        for _ in 0..<20 { manager.install() }
        await waitUntil("prepare") { fake.prepares == 1 }
        for _ in 0..<20 { manager.install() }
        await settle()
        XCTAssertEqual(fake.prepares, 1)
        fake.holdsPrepare = false
        await waitUntil("install end") { !manager.isInstalling }
        XCTAssertEqual(fake.prepares, 1)
        XCTAssertEqual(fake.restarts, 1)
    }

    func testPrepareFailures() async {
        let cases: [(Error, UpdateFailure)] = [(UpdateFailure.damaged, .damaged), (URLError(.networkConnectionLost), .network),
                                               (POSIXError(.ENOSPC), .noSpace), (CocoaError(.fileWriteOutOfSpace), .noSpace)]
        let manager = await foundUpdate()
        for (error, failure) in cases {
            fake.prepareError = error
            manager.install()
            await waitUntil("install end") { !manager.isInstalling }
            XCTAssertEqual(manager.phase, .failed(failure))
            assertCleanedUp()
        }
        XCTAssertEqual(fake.prepares, cases.count)
        XCTAssertEqual(fake.restarts, 0)
        fake.prepareError = nil
        manager.install()
        await waitUntil("install end") { !manager.isInstalling }
        XCTAssertEqual(fake.restarts, 1)
    }

    func testCancelDuringDownload() async {
        let manager = await foundUpdate()
        fake.holdsPrepare = true
        manager.install()
        await waitUntil("prepare") { fake.prepares == 1 }
        XCTAssertTrue(manager.canCancel)
        manager.cancel()
        XCTAssertEqual(manager.phase, .idle)
        await waitUntil("cancelled") { !manager.isInstalling }
        XCTAssertEqual(manager.phase, .idle)
        XCTAssertEqual(fake.restarts, 0)
        assertCleanedUp()
        fake.holdsPrepare = false
        manager.install()
        await waitUntil("install end") { !manager.isInstalling }
        XCTAssertEqual(fake.prepares, 2)
        XCTAssertEqual(fake.restarts, 1)
    }

    func testNoInstallWhileChangingFiles() async {
        let manager = await foundUpdate()
        fake.isChangingFiles = true
        manager.install()
        XCTAssertFalse(manager.isInstalling)
        XCTAssertEqual(manager.phase, .idle)
        await settle()
        XCTAssertEqual(fake.prepares, 0)
    }

    func testWaitsForFilesBeforeRestart() async {
        let manager = await foundUpdate()
        fake.changesFilesDuringPrepare = true
        manager.install()
        await waitUntil("waiting") { manager.phase == .waitingForFiles }
        try? await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(manager.phase, .waitingForFiles)
        XCTAssertEqual(fake.restarts, 0)
        XCTAssertTrue(manager.canCancel)
        fake.isChangingFiles = false
        await waitUntil("install end") { !manager.isInstalling }
        XCTAssertEqual(fake.restarts, 1)
    }

    func testCancelWhileWaitingForFiles() async {
        let manager = await foundUpdate()
        fake.changesFilesDuringPrepare = true
        manager.install()
        await waitUntil("waiting") { manager.phase == .waitingForFiles }
        manager.cancel()
        await waitUntil("cancelled") { !manager.isInstalling }
        XCTAssertEqual(manager.phase, .idle)
        XCTAssertEqual(fake.restarts, 0)
        assertCleanedUp()
    }

    private func assertNeedsInstaller(_ manager: UpdateManager, _ reason: InstallerReason) async {
        XCTAssertEqual(manager.installerReason, reason)
        manager.install()
        XCTAssertFalse(manager.isInstalling)
        await settle()
        XCTAssertEqual(fake.prepares, 0)
        manager.openInstaller()
        manager.openPage()
        XCTAssertEqual(fake.opened.map(\.absoluteString), ["\(repo)/releases/download/mac-v0.4/LosslessCompanion-0.4.dmg",
                                                           "\(repo)/releases/tag/mac-v0.4"])
    }

    func testReleaseThatNeedsInstaller() async throws {
        fake.releases = try releases("0.4", body: "<!-- lc:needs-installer -->")
        await assertNeedsInstaller(await foundUpdate(), .release)
    }

    func testReadOnlyFolderNeedsInstaller() async throws {
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: app.deletingLastPathComponent().path)
        await assertNeedsInstaller(await foundUpdate(), .readOnlyFolder)
    }

    func testBackgroundCheckDuringInstallDoesNotFetch() async {
        let manager = await foundUpdate()
        manager.isWindowShown = false
        fake.holdsPrepare = true
        manager.install()
        await waitUntil("prepare") { fake.prepares == 1 }
        fake.clock.advance(halfDay)
        await manager.check()
        XCTAssertEqual(fake.fetches, 1)
        manager.cancel()
        await waitUntil("cancelled") { !manager.isInstalling }
    }

    // MARK: - 上一次更新

    private func makeJournal(phase: UpdateJournal.Phase, to: String = "0.4", failure: UpdateFailure? = nil,
                             bundle: URL? = nil) throws -> (UpdateJournal, UpdateStaging) {
        let id = UUID()
        let staging = try UpdateStaging.create(id: id, for: app)
        stagings.append(staging)
        var journal = UpdateJournal(id: id, from: AppVersion("0.3")!, to: AppVersion(to)!, bundle: (bundle ?? app).path,
                                    staging: staging.folder.path)
        journal.phase = phase
        journal.failure = failure
        return (journal, staging)
    }

    private func exists(_ staging: UpdateStaging) -> Bool { files.fileExists(atPath: staging.folder.path) }

    private func startHelper() throws -> Process {
        let executable = app.appendingPathComponent("Contents/MacOS/sleeper")
        try makeSleeper(at: executable)
        let process = try startProcess(executable)
        processes.append(process)
        return process
    }

    func testPreparingJournalIsCleanedSilently() throws {
        let (journal, staging) = try makeJournal(phase: .preparing)
        try store.save(journal)
        let manager = makeManager()
        manager.start(checksAutomatically: false)
        XCTAssertNil(store.load())
        XCTAssertFalse(exists(staging))
        XCTAssertEqual(manager.phase, .idle)
        XCTAssertFalse(manager.isWindowShown)
    }

    func testAbandonedAndRestoredShowFailure() throws {
        for (phase, failure) in [(UpdateJournal.Phase.abandoned, UpdateFailure.outputStillInUse), (.restored, .crashed)] {
            let (journal, staging) = try makeJournal(phase: phase, failure: failure)
            try store.save(journal)
            let manager = makeManager()
            manager.start(checksAutomatically: false)
            XCTAssertEqual(manager.phase, .failed(failure))
            XCTAssertTrue(manager.isWindowShown)
            XCTAssertNil(store.load())
            XCTAssertFalse(exists(staging))
        }
    }

    func testConfirmsNewVersion() async throws {
        for phase in [UpdateJournal.Phase.waiting, .replaced] {
            var (journal, staging) = try makeJournal(phase: phase)
            // 輔助程序還在的時候，紀錄和記號要留著給它看
            let helper = try startHelper()
            journal.helperPID = helper.processIdentifier
            try store.save(journal)
            let manager = makeManager(current: "0.4")
            let start = ContinuousClock.now
            manager.start(checksAutomatically: false)
            XCTAssertFalse(store.hasStarted(journal.id), "一打開就回報了")
            await waitUntil("mark") { store.hasStarted(journal.id) }
            XCTAssertGreaterThan(ContinuousClock.now - start, .milliseconds(1_800))
            await waitUntil("updatedTo") { manager.updatedTo?.description == "0.4" }
            XCTAssertNotNil(store.load())
            stop(helper)
            await waitUntil("cleanup") { !files.fileExists(atPath: store.folder.path) }
            XCTAssertFalse(exists(staging))
            XCTAssertFalse(manager.isWindowShown)
        }
    }

    func testTerminateRightAfterStartWritesMark() throws {
        var (journal, _) = try makeJournal(phase: .replaced)
        journal.helperPID = try startHelper().processIdentifier
        try store.save(journal)
        let manager = makeManager(current: "0.4")
        manager.start(checksAutomatically: false)
        manager.applicationWillTerminate()
        XCTAssertTrue(store.hasStarted(journal.id))
    }

    func testOldVersionWithoutHelperIsInterrupted() async throws {
        let (journal, staging) = try makeJournal(phase: .waiting)
        try store.save(journal)
        let manager = makeManager()
        manager.start(checksAutomatically: false)
        await waitUntil("failure") { manager.phase == .failed(.interrupted) }
        XCTAssertTrue(manager.isWindowShown)
        XCTAssertNil(store.load())
        XCTAssertFalse(exists(staging))
    }

    func testJournalOfAnotherCopyShowsNothing() async throws {
        let (journal, _) = try makeJournal(phase: .restored, failure: .crashed, bundle: root.appendingPathComponent("Other.app"))
        try store.save(journal)
        let manager = makeManager()
        manager.start(checksAutomatically: false)
        await settle()
        XCTAssertFalse(manager.isWindowShown)
        XCTAssertEqual(manager.phase, .idle)
    }

    func testForeignStagingPathIsNotDeleted() throws {
        let folder = root.appendingPathComponent("keep")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        for phase in [UpdateJournal.Phase.preparing, .abandoned] {
            var journal = UpdateJournal(id: UUID(), from: AppVersion("0.3")!, to: AppVersion("0.4")!, bundle: app.path,
                                        staging: folder.path)
            journal.phase = phase
            try store.save(journal)
            makeManager().start(checksAutomatically: false)
            XCTAssertNil(store.load())
            XCTAssertTrue(files.fileExists(atPath: folder.path))
        }
    }

    /// 舊版的輔助程序和新版的 App 靠這份紀錄交接，格式不能改
    func testJournalFormatOnDisk() throws {
        let id = "11111111-2222-3333-4444-555555555555"
        let fixture = """
        {"id":"\(id)","from":"0.3","to":"0.4","bundle":"/Applications/Example.app",\
        "staging":"/tmp/x/LosslessCompanionUpdate-\(id)","phase":"restored","failure":"crashed","appPID":11,"helperPID":12}
        """
        try files.createDirectory(at: store.folder, withIntermediateDirectories: true)
        try Data(fixture.utf8).write(to: store.folder.appendingPathComponent("journal.json"))
        let journal = try XCTUnwrap(store.load())
        XCTAssertEqual(journal.id.uuidString, id)
        XCTAssertEqual(journal.from.description, "0.3")
        XCTAssertEqual(journal.to.description, "0.4")
        XCTAssertEqual(journal.bundle, "/Applications/Example.app")
        XCTAssertEqual(journal.staging, "/tmp/x/LosslessCompanionUpdate-\(id)")
        XCTAssertEqual(journal.phase, .restored)
        XCTAssertEqual(journal.failure, .crashed)
        XCTAssertEqual(journal.appPID, 11)
        XCTAssertEqual(journal.helperPID, 12)
        XCTAssertEqual([UpdateJournal.Phase.preparing, .waiting, .replaced, .abandoned, .restored].map(\.rawValue),
                       ["preparing", "waiting", "replaced", "abandoned", "restored"])
        store.markStarted(journal.id)
        XCTAssertTrue(files.fileExists(atPath: store.folder.appendingPathComponent("started-\(id)").path))
    }
}
