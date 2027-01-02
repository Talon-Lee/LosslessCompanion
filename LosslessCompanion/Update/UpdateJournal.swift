//
//  UpdateJournal.swift
//  LosslessCompanion
//
//  一次更新的紀錄與暫存資料夾。下載的 App、更新輔助程序和重新打開的 App 是三個程序，靠這份紀錄交接；
//  任何一個中途不見了，下次打開時也知道做到哪裡、還有什麼要清掉。
//
//  舊版的輔助程序會等新版的 App 寫記號，所以這幾件事不能改：檔名、id、to、started-<id>。
//

import Foundation

struct UpdateJournal: Codable, Equatable {
    enum Phase: String, Codable {
        /// 下載與檢查中
        case preparing
        /// 輔助程序在等 App 結束
        case waiting
        /// 已經換上新版，在等它回報
        case replaced
        /// 沒有替換，仍是舊版
        case abandoned
        /// 換過又換回舊版
        case restored
    }

    let id: UUID
    let from: AppVersion
    let to: AppVersion
    let bundle: String
    let staging: String
    var phase = Phase.preparing
    var failure: UpdateFailure?
    var appPID: Int32?
    var helperPID: Int32?
}

/// 紀錄檔放的地方
struct UpdateStore {
    let folder: URL

    private var file: URL { folder.appendingPathComponent("journal.json") }
    private func startedMark(_ id: UUID) -> URL { folder.appendingPathComponent("started-\(id.uuidString)") }

    func load() -> UpdateJournal? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(UpdateJournal.self, from: $0) }
    }

    func save(_ journal: UpdateJournal) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(journal).write(to: file, options: .atomic)
    }

    /// 新版回報自己跑起來了
    func markStarted(_ id: UUID) {
        try? Data().write(to: startedMark(id))
    }

    func hasStarted(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: startedMark(id).path) }

    /// 紀錄與記號一起拿掉
    func clear() {
        try? FileManager.default.removeItem(at: folder)
    }
}

/// 下載、解開與交換用的暫存資料夾，和 App 在同一個磁碟區，才能一次換過去。
/// 裡面的名稱都不以 .app 結尾：Launch Services 看到會多登記一個同樣的 App，Dock 的圖示就會認錯
struct UpdateStaging: Equatable {
    private static let prefix = "LosslessCompanionUpdate-"

    let folder: URL

    var image: URL { folder.appendingPathComponent("download") }
    /// 掛載點放在一般的暫存資料夾：系統不讓任何程式讀取掛載在 TemporaryItems 裡面的磁碟（macOS 26 實測）
    var mount: URL { FileManager.default.temporaryDirectory.appendingPathComponent(folder.lastPathComponent) }
    var expanded: URL { folder.appendingPathComponent("package") }
    /// 換上去之前是新版，交換之後是舊版
    var bundle: URL { folder.appendingPathComponent("bundle") }

    static func create(id: UUID, for bundle: URL) throws -> UpdateStaging {
        let parent = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: bundle, create: true)
        let folder = parent.appendingPathComponent(prefix + id.uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return UpdateStaging(folder: folder)
    }

    /// 紀錄檔裡寫的路徑：名稱要對得上這一次更新才算，避免刪到別的東西
    init?(journal: UpdateJournal) {
        let url = URL(fileURLWithPath: journal.staging)
        guard journal.staging.hasPrefix("/"), !journal.staging.contains("/../"),
              url.lastPathComponent == Self.prefix + journal.id.uuidString else { return nil }
        folder = url
    }

    private init(folder: URL) { self.folder = folder }

    /// 安裝檔還掛載著就先卸載，再整個刪掉
    @discardableResult
    func remove() -> Bool {
        DiskImage.detach(mount)
        rmdir(mount.path)
        let files = FileManager.default
        try? files.removeItem(at: folder)
        // 外面那一層是系統給的，空了才刪
        rmdir(folder.deletingLastPathComponent().path)
        return !files.fileExists(atPath: folder.path)
    }
}
