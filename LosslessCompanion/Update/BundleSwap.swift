//
//  BundleSwap.swift
//  LosslessCompanion
//

import Darwin
import Foundation

enum BundleSwap {
    /// 把兩個資料夾對調。做完後 staged 的位置是原本的 App；再呼叫一次就換回來。
    /// APFS 可以一次換完，任何時候看都有一個完整的 App 在那裡。其他格式分兩步改名，第二步失敗就還原
    static func exchange(_ staged: URL, _ bundle: URL) throws {
        #if DEBUG
        let usesSwap = !UpdateDebug.has("noswap")
        #else
        let usesSwap = true
        #endif
        if usesSwap {
            if renamex_np(staged.path, bundle.path, UInt32(RENAME_SWAP)) == 0 { return }
            guard errno == ENOTSUP || errno == EINVAL else { throw UpdateFailure(errno: errno) }
        }
        let aside = staged.appendingPathExtension("aside")
        guard rename(bundle.path, aside.path) == 0 else { throw UpdateFailure(errno: errno) }
        guard rename(staged.path, bundle.path) == 0 else {
            let code = errno
            rename(aside.path, bundle.path)
            throw UpdateFailure(errno: code)
        }
        // 位置已經換好了，這一步只是把舊版收回暫存資料夾原來的名稱
        rename(aside.path, staged.path)
    }
}

/// 從某個 App 的 bundle 執行的程序：App 自己、獨佔輸出與橋接的輔助程序
enum BundleProcesses {
    static func running(from bundle: URL) -> [pid_t] {
        let prefix = bundle.resolvedPath + "/"
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        return pids.prefix(Int(max(0, count))).filter { $0 != getpid() && path(of: $0)?.hasPrefix(prefix) == true }
    }

    /// 程序編號可能已經給了別人，所以要連執行檔一起看
    static func isRunning(_ pid: pid_t, from bundle: URL) -> Bool {
        path(of: pid)?.hasPrefix(bundle.resolvedPath + "/") == true
    }

    static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }
}

extension URL {
    /// 連結都解開後的路徑，和系統回報的程序路徑寫法相同
    var resolvedPath: String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
