//
//  FileWork.swift
//  LosslessCompanion
//

import Combine
import Foundation

/// 正在改動使用者檔案的工作：改名與寫標籤、復原、輸出打包。更新要結束 App，得等這些做完。
/// 收件匣有自己的 `isWorking`，不算在這裡。都在主執行緒呼叫
final class FileWork: ObservableObject {
    static let shared = FileWork()

    @Published private(set) var count = 0
    var isRunning: Bool { count > 0 }

    func begin() { count += 1 }
    func end() { count = max(0, count - 1) }
}
