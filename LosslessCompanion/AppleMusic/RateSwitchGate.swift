//
//  RateSwitchGate.swift
//  LosslessCompanion
//
//  Music 換到不同取樣率的歌時，橋接要重設（停 IO、換 Bridge 與 DAC 的格式、重新鎖相），
//  這段時間 Music 若繼續播，歌曲開頭就被吃掉。所以改成：靜音 → 暫停 Music → 重設橋接 →
//  等緩衝流動 → 把 Music 倒回開頭再繼續。這裡只放不依賴系統的決策，方便測試。
//

import Foundation

struct RateSwitchTarget: Equatable {
    let deviceUID: String
    let rate: Double
    let bits: Int
}

/// 一次只處理一個切換；切換途中又來了新規格就先記著，做完再看是否還需要再切
struct RateSwitchGate {
    enum Phase: Equatable {
        case idle
        /// 已偵測到要換取樣率，等 Music 的輸出跑起來才動作（輸出啟動中切換會讓 Music 卡死）
        case waitingForOutput
        /// Music 已被暫停，橋接重設中
        case inProgress
    }

    enum Request: Equatable {
        /// 開始新的切換
        case begin
        /// 還在等輸出，改用新的目標重新等
        case retarget
        /// 已經暫停並重設中，做完再處理
        case queued
    }

    private(set) var phase = Phase.idle
    private(set) var target: RateSwitchTarget?
    private(set) var pending: RateSwitchTarget?

    var isBusy: Bool { phase != .idle }

    mutating func request(_ new: RateSwitchTarget) -> Request {
        switch phase {
        case .idle:
            phase = .waitingForOutput
            target = new
            return .begin
        case .waitingForOutput:
            target = new
            return .retarget
        case .inProgress:
            pending = new
            return .queued
        }
    }

    /// Music 輸出已啟動，回傳要切換的目標；不在等待狀態時回傳 nil
    mutating func outputStarted() -> RateSwitchTarget? {
        guard phase == .waitingForOutput, let target else { return nil }
        phase = .inProgress
        return target
    }

    /// 等不到輸出就放棄（尚未暫停 Music）
    mutating func abandon() {
        guard phase == .waitingForOutput else { return }
        phase = .idle
        target = nil
        pending = nil
    }

    /// 重設完成（或中止）。若途中又來了不同的目標，回傳它並回到等待輸出狀態
    mutating func finish(isConfigured: (RateSwitchTarget) -> Bool) -> RateSwitchTarget? {
        let next = pending
        pending = nil
        target = nil
        guard let next, !isConfigured(next) else {
            phase = .idle
            return nil
        }
        phase = .waitingForOutput
        target = next
        return next
    }
}

enum RateSwitchTiming {
    /// 等 Music 輸出啟動的上限；超過就放棄這次切換，下一次播放會重新判斷
    static let outputStartTimeout: TimeInterval = 6
    /// 橋接重設後等相位鎖定的上限（鎖定約需 2.5 秒）
    static let flowTimeout: TimeInterval = 8
    /// 暫停當下的位置在這個範圍內才倒回開頭：歌曲才剛開始，被吃掉的就是開頭。
    /// 超過代表使用者已經拖動或這不是換歌，不要亂動位置
    static let rewindWindow: TimeInterval = 20
}
