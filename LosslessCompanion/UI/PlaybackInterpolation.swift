//
//  PlaybackInterpolation.swift
//  LosslessCompanion
//
//  播放位置每半秒左右才更新一次，波形與 VU 錶需要更細的時間：
//  以最後一次更新為起點，播放中用實際經過的時間往前推。
//

import SwiftUI

final class PositionInterpolator {
    /// 更新間隔以外的保險：超過就不再往前推，避免位置回報中斷時指針跑掉
    private static let maxExtrapolation: TimeInterval = 1.2

    /// 回報和推算差這麼多以內，當成回報本身的抖動，慢慢修正；超過才當成跳轉直接對齊
    private static let snapThreshold: TimeInterval = 0.35
    /// 每次回報只修正誤差的這個比例。直接對齊時位置每半秒跳一下，VU 指針和波形播放線就會跟著抖
    private static let correctionFraction = 0.25

    private var anchorElapsed: TimeInterval = 0
    private var anchorDate = Date()
    private var hasAnchor = false

    func anchor(_ elapsed: TimeInterval, at date: Date = Date()) {
        anchorElapsed = elapsed
        anchorDate = date
        hasAnchor = true
    }

    /// 播放中收到新的位置回報
    func report(_ elapsed: TimeInterval, at date: Date = Date(), duration: TimeInterval) {
        guard hasAnchor else { return anchor(elapsed, at: date) }
        let predicted = position(at: date, isPlaying: true, duration: duration)
        let error = elapsed - predicted
        guard abs(error) < Self.snapThreshold else { return anchor(elapsed, at: date) }
        anchor(predicted + error * Self.correctionFraction, at: date)
    }

    func position(at date: Date, isPlaying: Bool, duration: TimeInterval) -> TimeInterval {
        let advance = isPlaying ? min(max(0, date.timeIntervalSince(anchorDate)), Self.maxExtrapolation) : 0
        let position = anchorElapsed + advance
        return duration > 0 ? min(position, duration) : position
    }
}

/// 播放中每個畫面更新都重畫內容，暫停或被播放頁蓋住時停下。keepsRunning 為 true 時即使暫停也繼續（讓指針慢慢落回）
struct InterpolatedPlayback<Content: View>: View {
    let minimumInterval: TimeInterval?
    let keepsRunning: Bool
    let content: (_ position: TimeInterval, _ date: Date, _ isPlaying: Bool) -> Content

    @EnvironmentObject private var clock: PlaybackClock
    @EnvironmentObject private var player: PlaybackCoordinator
    @Environment(\.isCovered) private var isCovered
    @State private var interpolator = PositionInterpolator()

    init(minimumInterval: TimeInterval? = nil, keepsRunning: Bool = false,
         @ViewBuilder content: @escaping (_ position: TimeInterval, _ date: Date, _ isPlaying: Bool) -> Content) {
        self.minimumInterval = minimumInterval
        self.keepsRunning = keepsRunning
        self.content = content
    }

    private var isPlaying: Bool { player.status == .playing }

    var body: some View {
        TimelineView(.animation(minimumInterval: minimumInterval, paused: isCovered || (!isPlaying && !keepsRunning))) { timeline in
            // 暫停時直接用時鐘的值，拖曳或跳轉後才不會慢一個畫面
            content(isPlaying ? interpolator.position(at: timeline.date, isPlaying: true, duration: clock.duration) : clock.elapsed,
                    timeline.date, isPlaying)
        }
        .onAppear { interpolator.anchor(clock.elapsed) }
        .onChange(of: clock.elapsed) { _, elapsed in
            if isPlaying { interpolator.report(elapsed, duration: clock.duration) }
            else { interpolator.anchor(elapsed) }
        }
        // 暫停再繼續時舊的起點已經過時，要重設
        .onChange(of: player.status) { _, _ in interpolator.anchor(clock.elapsed) }
    }
}
