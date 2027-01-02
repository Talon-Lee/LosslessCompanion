//
//  StreamHearing.swift
//  LosslessCompanion
//
//  VU 錶聽不聽得到 Apple Music，聽不到是為什麼。沒有錄音權限時 tap 照樣建得起來，只是送來的全是 0，
//  系統也不會說，只能從「Music 在出聲，這裡卻一直是靜音」看出來。
//

import Foundation

enum StreamHearing: Equatable {
    case unknown
    case heard
    /// Music 在這台 Mac 上出聲，收到的卻一直是靜音
    case silent
    /// 播放中，但是 Music 沒有用這台 Mac 的輸出
    case noOutput
}

/// 從每次檢查的結果判斷，時間由呼叫端提供
struct HearingWatch {
    /// 歌曲開頭本來就可能安靜幾秒
    static let timeout: TimeInterval = 5
    /// 之前聽得到，就不是權限的問題，多半是歌曲本身有一段靜音
    static let quietTimeout: TimeInterval = 20

    private(set) var state = StreamHearing.unknown
    private var waiting: (for: StreamHearing, since: Date)?

    /// hasSound：目前的 tap 收到過不是 0 的樣本
    mutating func update(hasSound: Bool, isOutputRunning: Bool?, at date: Date) {
        // 聽到過的 tap 不會變聾，但是 Music 可能改用 AirPlay，這台 Mac 就沒有聲音可以量了
        guard !hasSound || isOutputRunning == false else {
            state = .heard
            waiting = nil
            return
        }
        let next = isOutputRunning == true ? StreamHearing.silent : .noOutput
        guard let waiting, waiting.for == next else {
            waiting = (next, date)
            return
        }
        let limit = next == .silent && state == .heard ? Self.quietTimeout : Self.timeout
        if date.timeIntervalSince(waiting.since) >= limit { state = next }
    }

    /// 換了 tap，重新計時；結論留著，等新的聽到了才改
    mutating func restart() { waiting = nil }
}

enum TapTarget {
    /// 聲音實際從哪裡出來就聽哪裡。expected 是照設定應該用的那台，actual 查不到時才靠它
    static func uid(expected: String?, actual: [String]) -> String? {
        guard let first = actual.first else { return expected }
        return expected.map(actual.contains) == true ? expected : first
    }
}

/// 為什麼沒有電平可以顯示，以及怎麼解決
enum StreamSilence: Equatable {
    case permission
    case muted
    case airPlay

    /// isBridging：Hog 模式的輔助程序正在收 Music 的聲音，沒有系統錄音權限時改由它量
    static func reason(hearing: StreamHearing, music: MusicProcessing?, isBridging: Bool = false) -> StreamSilence? {
        switch hearing {
        case .unknown, .heard: return nil
        case .silent:
            if let music, music.isMuted || music.volume == 0 { return .muted }
            if music?.isAirPlay == true { return .airPlay }
            return isBridging ? nil : .permission
        // 不是 AirPlay 就是 Music 還在載入或卡住，那有別的提示
        case .noOutput: return music?.isAirPlay == true ? .airPlay : nil
        }
    }

    var title: String {
        switch self {
        case .permission: return String(localized: "VU 錶收不到 Apple Music 的聲音")
        case .muted: return String(localized: "Apple Music 的音量是 0")
        case .airPlay: return String(localized: "聲音由 AirPlay 送出")
        }
    }

    var advice: String {
        switch self {
        case .permission: return String(localized: "請在「僅限系統錄音」打開 LosslessCompanion。已經打開的話，先移除再加回來。")
        case .muted: return String(localized: "在 Apple Music 裡調高音量，VU 錶就會動。")
        case .airPlay: return String(localized: "這台 Mac 量不到 AirPlay 的音量。改用這台 Mac 的輸出，VU 錶就會動。")
        }
    }

    var settingsURL: URL? {
        self == .permission ? URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") : nil
    }
}
