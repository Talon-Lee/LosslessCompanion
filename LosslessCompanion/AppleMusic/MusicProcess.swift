//
//  MusicProcess.swift
//  LosslessCompanion
//
//  Music 目前的程序。別的程式剛好啟動的那一刻，系統的執行中清單會短暫找不到 Music：實測一邊不斷啟動程式一邊查 18 萬次，
//  有 248 次是空的，Music 都還活著。每秒查一次的輪詢遲早會碰上，2026-12-31 就因此把播放中的 Music 當成已經關掉。
//

import AppKit
import Synchronization

/// 清單是空的時候，再看上次找到的那一個是不是真的結束了
final class ProcessLookup<App: AnyObject & Sendable>: Sendable {
    private let find: @Sendable () -> App?
    private let isAlive: @Sendable (App) -> Bool
    private let known = Mutex<App?>(nil)

    init(find: @escaping @Sendable () -> App?, isAlive: @escaping @Sendable (App) -> Bool) {
        self.find = find
        self.isAlive = isAlive
    }

    var current: App? {
        let found = find()
        return known.withLock { known in
            if let found { known = found }
            else if let last = known, !isAlive(last) { known = nil }
            return known
        }
    }
}

enum MusicProcess {
    static let bundleID = "com.apple.Music"

    private static let lookup = ProcessLookup<NSRunningApplication>(
        find: { NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first },
        // isTerminated 要等主執行緒跑過一輪才更新，所以也直接問核心
        isAlive: { !$0.isTerminated && (kill($0.processIdentifier, 0) == 0 || errno == EPERM) }
    )

    static var current: NSRunningApplication? { lookup.current }
}
