//
//  StreamRelease.swift
//  LosslessCompanion
//
//  串流停下來之後，什麼時候把橋接收掉、把系統輸出還給使用者。
//  橋接在停止後保留 10 分鐘：重開要兩秒多才鎖定時脈，馬上再播同一首會少掉開頭 1.2 到 1.4 秒（2027-01-01 實測），
//  而且每次開關都要換兩次系統輸出，Music 有機率卡住。這段時間使用者自己換了系統輸出，就代表要給別的 App 用，立刻放手。
//  每次都從目前的狀態重新判斷，不靠通知的先後：按停止時 Music 會先回報一次播放、再回報暫停，
//  第一個通知可能比這裡知道自己停了還早到。
//

import Foundation

struct StreamRelease: Equatable {
    /// 這裡的播放狀態。local 是播本地檔案，也包括它暫停中
    enum Player { case idle, playing, paused, local }

    struct Situation: Equatable {
        var player = Player.idle
        var isMusicPlaying = false
        var bridge = StreamOutputSituation.Bridge.off
        /// 使用者在橋接開著時把系統輸出換到別台
        var isOutputTaken = false
        var isMusicOpen = true
    }

    /// 按停止後 Music 還會再送幾秒聲音，等它停下才還原預設輸出，最多等這麼久
    static let windDownLimit: TimeInterval = 6
    /// 沒有聲音這麼久就交還 DAC，其他 App 才能直接使用
    static let idleLimit: TimeInterval = 600

    private var endedAt: TimeInterval?
    private var quietSince: TimeInterval?

    /// 這裡停止播放的當下就要呼叫，不能等下一輪
    mutating func ended(at now: TimeInterval) { endedAt = now }

    func playback(_ player: Player, isMusicPlaying: Bool, at now: TimeInterval) -> StreamOutputSituation.Playback {
        switch player {
        case .playing: .playing
        case .paused: hasIdled(at: now) ? .stopped : .paused
        case .idle: isMusicPlaying && endedAt.map { now - $0 < Self.windDownLimit } == true ? .paused : .stopped
        case .local: .stopped
        }
    }

    /// 狀態有變化時和定期都要呼叫。回傳 true 代表該收掉橋接；沒收成的話下一次還是 true
    mutating func update(_ now: Situation, at time: TimeInterval) -> Bool {
        if now.player == .playing || now.isMusicPlaying { quietSince = nil }
        else if quietSince == nil { quietSince = time }

        // 換歌與換取樣率途中 Music 會短暫停下，player 一直是 playing，不能在這時收掉
        guard now.bridge == .running, now.player != .playing else { return false }
        guard now.isMusicOpen else { return true }
        // Music 還在送聲音（剛按停止，或它自己在播別的歌）就等它停
        return !now.isMusicPlaying && (now.player == .local || now.isOutputTaken || hasIdled(at: time))
    }

    private func hasIdled(at now: TimeInterval) -> Bool {
        quietSince.map { now - $0 >= Self.idleLimit } ?? false
    }
}
