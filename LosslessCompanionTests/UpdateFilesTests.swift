//
//  UpdateFilesTests.swift
//  LosslessCompanionTests
//
//  更新用到的檔案操作：交換、暫存資料夾、簽章檢查、磁碟映像與系統工具。只在暫存資料夾裡做。
//

import XCTest
@testable import LosslessCompanion

/// 編一個只會睡覺的小程式。複製 /bin/sleep 在 Apple 晶片上會被系統直接結束，不能用
func makeSleeper(at url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".c")
    defer { try? FileManager.default.removeItem(at: source) }
    try Data("#include <unistd.h>\nint main(void) { sleep(60); return 0; }\n".utf8).write(to: source)
    try Tool.run("/usr/bin/xcrun", ["clang", "-o", url.path, source.path])
}

func startProcess(_ url: URL) throws -> Process {
    let process = Process()
    process.executableURL = url
    try process.run()
    return process
}

func stop(_ process: Process?) {
    guard let process, process.isRunning else { return }
    process.terminate()
    process.waitUntilExit()
}

final class UpdateFilesTests: XCTestCase {
    private var root: URL!
    private let files = FileManager.default

    override func setUpWithError() throws {
        root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? files.removeItem(at: root)
    }

    private func write(_ text: String, to url: URL) throws {
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    // MARK: - 交換

    func testExchange() throws {
        let staged = root.appendingPathComponent("bundle"), app = root.appendingPathComponent("Test.app")
        try write("new", to: staged.appendingPathComponent("Contents/v"))
        try write("old", to: app.appendingPathComponent("Contents/v"))
        try BundleSwap.exchange(staged, app)
        XCTAssertEqual(read(app.appendingPathComponent("Contents/v")), "new")
        XCTAssertEqual(read(staged.appendingPathComponent("Contents/v")), "old")
        try BundleSwap.exchange(staged, app)
        XCTAssertEqual(read(app.appendingPathComponent("Contents/v")), "old")
        XCTAssertEqual(read(staged.appendingPathComponent("Contents/v")), "new")
    }

    func testExchangeWithoutStagedLeavesBundle() throws {
        let app = root.appendingPathComponent("Test.app")
        try write("old", to: app.appendingPathComponent("Contents/v"))
        XCTAssertThrowsError(try BundleSwap.exchange(root.appendingPathComponent("bundle"), app))
        XCTAssertEqual(read(app.appendingPathComponent("Contents/v")), "old")
        XCTAssertEqual(try files.contentsOfDirectory(atPath: root.path), ["Test.app"])
    }

    // MARK: - 程序

    func testRunningProcesses() throws {
        let bundle = root.appendingPathComponent("My App 中文")
        let executable = bundle.appendingPathComponent("Contents/MacOS/sleeper")
        try makeSleeper(at: executable)
        let process = try startProcess(executable)
        defer { stop(process) }
        let pid = process.processIdentifier
        XCTAssertTrue(BundleProcesses.running(from: bundle).contains(pid))
        XCTAssertTrue(BundleProcesses.isRunning(pid, from: bundle))

        let prefix = root.appendingPathComponent("My App")
        try files.createDirectory(at: prefix, withIntermediateDirectories: true)
        XCTAssertFalse(BundleProcesses.running(from: prefix).contains(pid))
        XCTAssertFalse(BundleProcesses.isRunning(pid, from: prefix))

        stop(process)
        XCTAssertFalse(BundleProcesses.running(from: bundle).contains(pid))
        XCTAssertFalse(BundleProcesses.isRunning(pid, from: bundle))
    }

    // MARK: - 暫存資料夾

    private func journal(_ id: UUID, staging: String) -> UpdateJournal {
        UpdateJournal(id: id, from: AppVersion("0.3")!, to: AppVersion("0.4")!, bundle: root.path, staging: staging)
    }

    func testStagingCreateAndRemove() throws {
        let app = root.appendingPathComponent("Test.app")
        try files.createDirectory(at: app, withIntermediateDirectories: true)
        let staging = try UpdateStaging.create(id: UUID(), for: app)
        defer { staging.remove() }
        var own = stat(), target = stat()
        XCTAssertEqual(stat(staging.folder.path, &own), 0)
        XCTAssertEqual(stat(app.path, &target), 0)
        XCTAssertEqual(own.st_dev, target.st_dev)
        XCTAssertEqual(own.st_mode & 0o777, 0o700)
        for url in [staging.folder, staging.image, staging.mount, staging.expanded, staging.bundle] {
            XCTAssertFalse(url.pathComponents.contains { $0.hasSuffix(".app") }, url.path)
        }
        try write("x", to: staging.bundle.appendingPathComponent("f"))
        XCTAssertTrue(staging.remove())
        XCTAssertFalse(files.fileExists(atPath: staging.folder.path))
        XCTAssertTrue(staging.remove())
    }

    func testStagingFromJournal() {
        let id = UUID()
        let name = "LosslessCompanionUpdate-\(id.uuidString)"
        XCTAssertEqual(UpdateStaging(journal: journal(id, staging: "/tmp/a/\(name)"))?.folder.path, "/tmp/a/\(name)")
        for path in ["/tmp/a/other", "/tmp/a/LosslessCompanionUpdate-\(UUID().uuidString)", "tmp/a/\(name)",
                     "/tmp/a/../\(name)", "/tmp/a/\(name)/sub", ""] {
            XCTAssertNil(UpdateStaging(journal: journal(id, staging: path)), path)
        }
    }

    // MARK: - 失敗原因

    func testFailureMapping() {
        func nested(_ error: NSError) -> NSError { NSError(domain: "test", code: 1, userInfo: [NSUnderlyingErrorKey: error]) }
        XCTAssertEqual(UpdateFailure(UpdateFailure.untrusted), .untrusted)
        XCTAssertEqual(UpdateFailure(URLError(.networkConnectionLost)), .network)
        XCTAssertEqual(UpdateFailure(POSIXError(.ENOSPC)), .noSpace)
        XCTAssertEqual(UpdateFailure(POSIXError(.EPERM)), .noPermission)
        XCTAssertEqual(UpdateFailure(CocoaError(.fileWriteOutOfSpace)), .noSpace)
        XCTAssertEqual(UpdateFailure(nested(nested(NSError(domain: NSURLErrorDomain, code: -1005)))), .network)
        XCTAssertEqual(UpdateFailure(nested(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)))), .noPermission)
        XCTAssertEqual(UpdateFailure(CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC) as NSError])), .noSpace)
        XCTAssertEqual(UpdateFailure(NSError(domain: "test", code: 1)), .unreadable)
        for failure in UpdateFailure.allCases { XCTAssertFalse(failure.message.isEmpty, failure.rawValue) }
    }

    func testFailureFromErrno() {
        for code in [EPERM, EACCES, EROFS] { XCTAssertEqual(UpdateFailure(errno: code), .noPermission) }
        for code in [ENOSPC, EDQUOT] { XCTAssertEqual(UpdateFailure(errno: code), .noSpace) }
        XCTAssertEqual(UpdateFailure(errno: ENOENT), .cannotReplace)
    }

    // MARK: - 簽章檢查

    private func makeSignedBundle() throws -> URL {
        let bundle = root.appendingPathComponent("Test.app")
        let contents = bundle.appendingPathComponent("Contents")
        try files.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleExecutable": "tool", "CFBundleIdentifier": "test.update.bundle",
                                   "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "0.4"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        try files.copyItem(atPath: "/usr/bin/true", toPath: contents.appendingPathComponent("MacOS/tool").path)
        try write("resource", to: contents.appendingPathComponent("Resources/r.txt"))
        try Tool.run("/usr/bin/codesign", ["-f", "-s", "-", bundle.path])
        return bundle
    }

    private func assertRejected(_ bundle: URL, _ expected: UpdateFailure, line: UInt = #line) {
        var verifier = UpdateVerifier()
        verifier.identifier = "test.update.bundle"
        XCTAssertThrowsError(try verifier.check(bundle, expected: AppVersion("0.4")!, newerThan: AppVersion("0.3")!), line: line) {
            XCTAssertEqual($0 as? UpdateFailure, expected, line: line)
        }
    }

    func testVerifierRejections() throws {
        let bundle = try makeSignedBundle()
        assertRejected(bundle, .untrusted)
        let link = root.appendingPathComponent("link")
        try files.createSymbolicLink(at: link, withDestinationURL: bundle)
        assertRejected(link, .unreadable)
        assertRejected(root.appendingPathComponent("missing"), .unreadable)
        try write("changed", to: bundle.appendingPathComponent("Contents/Resources/r.txt"))
        assertRejected(bundle, .damaged)
    }

    // MARK: - 安裝位置

    func testInstallLocation() throws {
        let app = root.appendingPathComponent("Test.app")
        try write("x", to: app.appendingPathComponent("Contents/f"))
        XCTAssertNil(InstallLocation(bundle: app).problem)
        XCTAssertFalse(InstallLocation(bundle: app).needsOwnership)
        XCTAssertEqual(InstallLocation(bundle: root.appendingPathComponent("AppTranslocation/x/Test.app")).problem, .temporaryLocation)

        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path) }
        XCTAssertEqual(InstallLocation(bundle: app).problem, .readOnlyFolder)
    }

    // MARK: - 磁碟映像

    private func makeImage() throws -> URL {
        let source = root.appendingPathComponent("source")
        try write("x", to: source.appendingPathComponent("f"))
        let image = root.appendingPathComponent("test.dmg")
        try Tool.run("/usr/bin/hdiutil", ["create", "-srcfolder", source.path, "-format", "UDZO", "-volname", "LCUpdateTest", image.path])
        return image
    }

    func testAttachAndDetach() throws {
        let image = try makeImage()
        let mount = root.appendingPathComponent("mount")
        XCTAssertFalse(DiskImage.isMounted(mount))
        try DiskImage.attach(image, at: mount)
        defer { DiskImage.detach(mount) }
        XCTAssertTrue(DiskImage.isMounted(mount))
        XCTAssertEqual(read(mount.appendingPathComponent("f")), "x")
        DiskImage.detach(mount)
        XCTAssertFalse(DiskImage.isMounted(mount))
    }

    func testRemoveStagingWithMountedImage() throws {
        let image = try makeImage()
        let app = root.appendingPathComponent("Test.app")
        try files.createDirectory(at: app, withIntermediateDirectories: true)
        let staging = try UpdateStaging.create(id: UUID(), for: app)
        defer { staging.remove() }
        try files.copyItem(at: image, to: staging.image)
        try DiskImage.attach(staging.image, at: staging.mount)
        XCTAssertTrue(DiskImage.isMounted(staging.mount))
        XCTAssertTrue(staging.remove())
        XCTAssertFalse(DiskImage.isMounted(staging.mount))
        XCTAssertFalse(files.fileExists(atPath: staging.folder.path))
    }

    // MARK: - 系統工具

    func testToolOutputAndFailure() throws {
        XCTAssertEqual(try Tool.run("/bin/echo", ["a b", "$HOME"]), "a b $HOME\n")
        XCTAssertThrowsError(try Tool.run("/bin/sh", ["-c", "echo oops >&2; exit 3"])) {
            let failure = $0 as? Tool.Failure
            XCTAssertEqual(failure?.status, 3)
            XCTAssertEqual(failure?.output, "oops\n")
        }
    }

    func testToolTimeout() {
        let start = Date()
        XCTAssertThrowsError(try Tool.run("/bin/sleep", ["30"], timeout: 0.5)) { XCTAssertTrue($0 is Tool.Failure, "\($0)") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    // MARK: - 正在改檔案

    func testFileWorkCount() {
        let work = FileWork()
        work.end()
        XCTAssertEqual(work.count, 0)
        XCTAssertFalse(work.isRunning)
        work.begin()
        work.begin()
        work.end()
        XCTAssertTrue(work.isRunning)
        work.end()
        work.end()
        XCTAssertEqual(work.count, 0)
        work.begin()
        XCTAssertEqual(work.count, 1)
    }
}
