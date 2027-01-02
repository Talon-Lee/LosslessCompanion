//
//  InstallLocation.swift
//  LosslessCompanion
//

import Foundation

/// 不能在程式裡更新、要改用安裝檔的原因
enum InstallerReason: Equatable {
    /// 這次連 Bridge 也要換新
    case release
    /// 從下載資料夾或磁碟映像直接打開，macOS 給的是一個唯讀的臨時位置
    case temporaryLocation
    case readOnlyFolder

    var message: String {
        switch self {
        case .release: return String(localized: "這次連 LosslessCompanion Bridge 也要換新，請下載安裝檔更新。")
        case .temporaryLocation: return String(localized: "App 不在固定的位置，macOS 不讓它更新自己。請下載安裝檔，裝到「應用程式」。")
        case .readOnlyFolder: return String(localized: "App 所在的資料夾不能寫入，請下載安裝檔更新。")
        }
    }
}

/// App 放在哪裡、能不能換掉
struct InstallLocation {
    let bundle: URL

    /// 由 Launch Services 打開和由 Process 打開時，系統給的路徑寫法可能不同（/tmp 與 /private/tmp），所以解開連結再用
    static let current = InstallLocation(bundle: URL(fileURLWithPath: Bundle.main.bundleURL.resolvedPath, isDirectory: true))

    var problem: InstallerReason? {
        if bundle.path.contains("/AppTranslocation/") { return .temporaryLocation }
        let folder = bundle.deletingLastPathComponent().path
        var volume = statfs()
        if statfs(folder, &volume) == 0, volume.f_flags & UInt32(MNT_RDONLY) != 0 {
            return bundle.path.hasPrefix("/Volumes/") ? .temporaryLocation : .readOnlyFolder
        }
        return access(folder, W_OK) == 0 ? nil : .readOnlyFolder
    }

    /// 用安裝程式裝的 App 屬於 root：上層資料夾能寫入，但換下來的舊版搬不動也刪不掉
    var needsOwnership: Bool {
        let paths = [bundle.path] + (FileManager.default.enumerator(atPath: bundle.path)?.compactMap { ($0 as? String).map { bundle.path + "/" + $0 } } ?? [])
        return paths.contains { path in
            var info = stat()
            return lstat(path, &info) == 0 && info.st_uid != getuid()
        }
    }

    /// 用系統的管理員密碼視窗把 App 改成自己的。只做這一件事，密碼由 macOS 處理，App 看不到。
    /// 使用者按了取消就丟出 CancellationError
    func takeOwnership() throws {
        let script = """
        on run {owner, target, reason}
        do shell script "/usr/sbin/chown -RhP " & quoted form of owner & " " & quoted form of target with prompt reason with administrator privileges
        end run
        """
        do {
            // 等使用者輸入密碼，不設時限
            try Tool.run("/usr/bin/osascript", ["-e", script, "\(getuid()):\(getgid())", bundle.path,
                                                String(localized: "LosslessCompanion 要更新自己，需要取得這個 App 的擁有權。只需要這一次。")], timeout: nil)
        }
        catch let failure as Tool.Failure {
            if failure.output.contains("-128") { throw CancellationError() }
            throw UpdateFailure.noPermission
        }
        if needsOwnership { throw UpdateFailure.noPermission }
    }
}
