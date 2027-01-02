//
//  UpdateFailure.swift
//  LosslessCompanion
//

import Foundation

/// 更新沒有完成的原因。輔助程序會把它寫進紀錄檔，重新打開的 App 再顯示出來，所以存的是代號，不是文字
enum UpdateFailure: String, Codable, Error, CaseIterable {
    // 還沒結束 App
    case network
    case noSpace
    case damaged
    case unreadable
    case untrusted
    case wrongVersion
    case needsNewerSystem
    case helperDidNotStart
    // 已經要結束 App，還沒替換
    case appDidNotQuit
    case outputStillInUse
    case noPermission
    case cannotReplace
    case interrupted
    // 已經替換，又換回來
    case cannotOpen
    case crashed

    var message: String {
        switch self {
        case .network: return String(localized: "下載中斷了。檢查網路連線後再試一次。")
        case .noSpace: return String(localized: "磁碟空間不足。清出一些空間後再試一次。")
        case .damaged: return String(localized: "下載的檔案不完整或已經損壞，沒有安裝。")
        case .unreadable: return String(localized: "無法讀取下載的安裝檔，沒有安裝。")
        case .untrusted: return String(localized: "下載的檔案沒有通過簽章檢查，沒有安裝。")
        case .wrongVersion: return String(localized: "下載的檔案和這一版的資訊不符，沒有安裝。")
        case .needsNewerSystem: return String(localized: "新版需要比較新的 macOS，請先更新系統。")
        case .helperDidNotStart: return String(localized: "無法啟動更新程序，沒有安裝。")
        case .appDidNotQuit: return String(localized: "App 沒有順利結束，所以沒有替換。關掉其他對話框後再試一次。")
        case .outputStillInUse: return String(localized: "音訊輸出還沒有交還，所以沒有替換。停止播放後再試一次。")
        case .noPermission:
            return String(localized: "macOS 不允許替換 App。到「系統設定 › 隱私權與安全性 › App 管理」允許 LosslessCompanion，或用安裝檔更新。")
        case .cannotReplace: return String(localized: "無法替換 App。可以再試一次，或用安裝檔更新。")
        case .interrupted: return String(localized: "更新的途中被中斷了。")
        case .cannotOpen: return String(localized: "macOS 打不開新版。")
        case .crashed: return String(localized: "新版一打開就結束了。")
        }
    }

    /// 已經換成新版，又把舊版換回來
    var wasRestored: Bool { self == .cannotOpen || self == .crashed }

    /// 檔案操作的錯誤碼
    init(errno code: Int32) {
        switch code {
        case EPERM, EACCES, EROFS: self = .noPermission
        case ENOSPC, EDQUOT: self = .noSpace
        default: self = .cannotReplace
        }
    }

    /// 下載與解開途中的錯誤
    init(_ error: Error) {
        if let failure = error as? UpdateFailure { self = failure; return }
        var current: NSError? = error as NSError
        while let candidate = current {
            if candidate.domain == NSURLErrorDomain { self = .network; return }
            if candidate.domain == NSCocoaErrorDomain, candidate.code == NSFileWriteOutOfSpaceError { self = .noSpace; return }
            if candidate.domain == NSPOSIXErrorDomain { self = UpdateFailure(errno: Int32(candidate.code)); return }
            current = candidate.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        self = .unreadable
    }
}
