//
//  FolderAccess.swift
//  LosslessCompanion
//
//  音樂資料夾的讀取權限（macOS 隱私權：文件、桌面等）。每次換新的組建，系統都當成新 App，
//  授權會消失，在使用者重新允許之前，開檔都會因為權限失敗。
//

import AudioToolbox
import Foundation

enum FolderAccess {
    /// OSStatus（Core Audio 開檔）或 errno 是不是權限不足：
    /// permErr (-54)、kAudioFilePermissionsError、EPERM、EACCES
    static func isPermissionDenied(status: Int) -> Bool {
        status == -54 || status == Int(kAudioFilePermissionsError) || status == Int(EPERM) || status == Int(EACCES)
    }

    /// Foundation 讀檔的錯誤：Cocoa 的沒有讀取權限（257）、POSIX 的 EPERM／EACCES，或底層錯誤是這些
    static func isPermissionDenied(error: Error) -> Bool {
        let nsError = error as NSError
        switch nsError.domain {
        case NSCocoaErrorDomain where nsError.code == NSFileReadNoPermissionError || nsError.code == NSFileWriteNoPermissionError:
            return true
        case NSPOSIXErrorDomain where isPermissionDenied(status: nsError.code):
            return true
        case NSOSStatusErrorDomain where isPermissionDenied(status: nsError.code):
            return true
        default:
            break
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error { return isPermissionDenied(error: underlying) }
        return false
    }

    /// 真的讀幾個位元組。沒有權限時，這一步會觸發系統的授權詢問。
    /// 只在權限被拒時回傳 true；檔案不存在等其他錯誤不算。同步執行，請在背景佇列呼叫
    static func isDenied(filePath: String?, folders: [String]) -> Bool {
        if let filePath {
            do {
                let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: filePath))
                defer { try? handle.close() }
                _ = try handle.read(upToCount: 16)
                return false
            }
            catch {
                if isPermissionDenied(error: error) { return true }
            }
        }
        for folder in folders {
            do { _ = try FileManager.default.contentsOfDirectory(atPath: folder); return false }
            catch { if isPermissionDenied(error: error) { return true } }
        }
        return false
    }
}
