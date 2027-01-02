//
//  UpdateDebug.swift
//  LosslessCompanion
//
//  端對端測試用（Tools/update-test.sh），只在 Debug 組建有作用：
//  LC_UPDATE_FEED   換掉 release 清單的網址，可以是 file://
//  LC_UPDATE_RUN    打開後自動做的事：check、install、mash（連點）、cancel（取消後再更新一次）、
//                   menu（關掉主視窗後按選單的「檢查更新…」）、othersheet（別的對話框開著時檢查，關掉它，再更新）
//  LC_UPDATE_LOG    把經過寫進這個檔案
//  LC_UPDATE_FAULT  故意出錯，用逗號分開：
//                   crash@0.5（這一版一打開就結束）、late@0.5（打開一秒後結束）、hang@0.5（不回報）、stay（收到要求卻不結束）、
//                   linger=4（留一個從 App 執行的程序 4 秒）、beforeswap=5、afterswap=5（停幾秒，用來中途殺掉輔助程序）、
//                   quit=3（最多等 App 幾秒）、noswap（不用 RENAME_SWAP）、nospacecheck（不先看剩餘空間）、
//                   front（重新打開時和正式的 App 一樣來到最前面，而不是留在背景）
//

import AppKit

enum UpdateDebug {
    #if DEBUG
    private static var environment: [String: String] { ProcessInfo.processInfo.environment }
    private static var faults: [Substring] { (environment["LC_UPDATE_FAULT"] ?? "").split(separator: ",") }

    static var feed: URL? { environment["LC_UPDATE_FEED"].flatMap(URL.init(string:)) }
    static var script: String? { environment["LC_UPDATE_RUN"] }
    /// 測試用的 App 在預覽模式裡也要走完整的更新流程
    static var isTesting: Bool { feed != nil }

    static func has(_ fault: String) -> Bool { faults.contains { $0 == fault } }

    static func seconds(_ fault: String) -> Double? {
        faults.first { $0.hasPrefix(fault + "=") }.flatMap { Double($0.dropFirst(fault.count + 1)) }
    }

    /// 重新打開的 App 也要留在測試環境裡
    static func passOn(to configuration: NSWorkspace.OpenConfiguration) {
        configuration.environment = environment.filter { $0.key.hasPrefix("LC_") || $0.key == "CFFIXED_USER_HOME" }
        configuration.activates = !isTesting || has("front")
    }

    private static let lingerFlag = "--update-linger"

    /// 在 SwiftUI 啟動前呼叫。用 exit 而不是真的當掉，才不會跳出系統的當機視窗
    static func runFaults() {
        if let index = CommandLine.arguments.firstIndex(of: lingerFlag) {
            sleep(UInt32(CommandLine.arguments[index + 1]) ?? 1)
            exit(0)
        }
        if has("crash@\(AppVersion.current)") {
            log("crashing")
            exit(3)
        }
    }

    /// 模擬還沒把 DAC 交還的輔助程序
    static func startLinger() {
        guard let seconds = seconds("linger") else { return }
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = [lingerFlag, String(Int(seconds))]
        try? process.run()
    }

    @MainActor
    private static var mainWindows: [NSWindow] { NSApp.windows.filter { $0.canBecomeMain && $0.isVisible && $0.sheetParent == nil } }

    /// 在背景打開的預覽沒有主視窗，更新視窗就不會出現。開一個，移到畫面外
    @MainActor
    private static func openWindow() async {
        if mainWindows.isEmpty { MainWindow.bringForward() }
        for _ in 0..<50 where mainWindows.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        mainWindows.forEach { $0.setFrameOrigin(NSPoint(x: -3000, y: 200)) }
        try? await Task.sleep(for: .milliseconds(500))
        log("ready windows=\(mainWindows.count)")
    }

    /// 預覽模式下的測試入口，照 LC_UPDATE_RUN 操作，走的是和按鍵相同的方法
    @MainActor
    static func start(_ updates: UpdateManager) {
        log("launched")
        if has("late@\(AppVersion.current)") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { log("crashing late"); exit(3) } }
        // 更新後或還原後重新打開的，不再做一次
        let isFresh = UpdateStore.standard.load() == nil
        updates.start(checksAutomatically: script == "auto")
        guard isFresh, let script else {
            Task {
                try? await Task.sleep(for: .seconds(3))
                log("reopened windows=\(mainWindows.count) sheets=\(mainWindows.filter { $0.attachedSheet != nil }.count)")
            }
            return
        }
        Task {
            try? await Task.sleep(for: .seconds(1))
            await openWindow()
            switch script {
            case "check": await updates.checkNow(showing: .window)
            case "install":
                await updates.checkNow(showing: .window)
                updates.install()
            case "mash":
                await withTaskGroup(of: Void.self) { group in
                    for index in 0..<40 { group.addTask { await updates.checkNow(showing: index % 2 == 0 ? .window : .inline) } }
                }
                for _ in 0..<20 { updates.install() }
                for _ in 0..<10 { await updates.checkNow(showing: .window); updates.install() }
            case "cancel":
                await updates.checkNow(showing: .window)
                for round in 0..<6 {
                    updates.install()
                    try? await Task.sleep(for: .milliseconds(40 * round * round))
                    updates.cancel()
                    while updates.isInstalling { try? await Task.sleep(for: .milliseconds(20)) }
                    log("cancelled phase=\(updates.phase) journal=\(UpdateStore.standard.load() != nil)")
                }
                updates.install()
            case "menu":
                NSApp.windows.filter(\.canBecomeMain).forEach { $0.close() }
                try? await Task.sleep(for: .seconds(1))
                log("closed windows=\(mainWindows.count)")
                let menu = NSApp.mainMenu?.items.first?.submenu
                let index = menu?.items.firstIndex { $0.title == String(localized: "檢查更新…") } ?? -1
                log("menu index=\(index) enabled=\(index >= 0 && menu?.items[index].isEnabled == true)")
                if index >= 0 { menu?.performActionForItem(at: index) }
                try? await Task.sleep(for: .seconds(3))
                log("reopened windows=\(mainWindows.count) sheets=\(mainWindows.filter { $0.attachedSheet != nil }.count)")
            case "othersheet":
                let navigation = AppModel.shared.navigation
                navigation.exportRequest = ExportSheetRequest(title: "Test", albums: [])
                try? await Task.sleep(for: .seconds(1))
                let other = mainWindows.first?.attachedSheet
                await updates.checkNow(showing: .window)
                try? await Task.sleep(for: .seconds(1))
                log("other first=\(other != nil && mainWindows.first?.attachedSheet === other)")
                navigation.exportRequest = nil
                try? await Task.sleep(for: .seconds(2))
                log("update next=\(mainWindows.first?.attachedSheet.map { $0 !== other } ?? false) window=\(updates.isWindowShown)")
                navigation.exportRequest = ExportSheetRequest(title: "Test", albums: [])
                updates.install()
            default: break
            }
            log("result phase=\(updates.phase) available=\(updates.available?.version.description ?? "none") window=\(updates.isWindowShown) installer=\(updates.installerReason.map { "\($0)" } ?? "none") open=\(NSApp.windows.contains { $0.attachedSheet != nil })")
        }
    }
    #endif

    static func log(_ text: @autoclosure () -> String) {
        #if DEBUG
        guard let path = environment["LC_UPDATE_LOG"], let file = fopen(path, "a") else { return }
        fputs("\(getpid()) v\(AppVersion.current) \(text())\n", file)
        fclose(file)
        #endif
    }

    static func pause(_ fault: String) {
        #if DEBUG
        guard let seconds = seconds(fault) else { return }
        log("paused \(fault)")
        usleep(useconds_t(seconds * 1_000_000))
        #endif
    }
}
