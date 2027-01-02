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
    private let maxExtrapolation: TimeInterval
    /// 回報和推算差這麼多以內，當成回報本身的抖動，慢慢修正；超過才當成跳轉直接對齊
    private let snapThreshold: TimeInterval
    /// 每次回報只修正誤差的這個比例。直接對齊時位置每半秒跳一下，VU 指針和波形播放線就會跟著抖
    private static let correctionFraction = 0.25

    private var anchorElapsed: TimeInterval = 0
    private var anchorDate = Date()
    private var hasAnchor = false

    init(maxExtrapolation: TimeInterval = 1.2, snapThreshold: TimeInterval = 0.35) {
        self.maxExtrapolation = maxExtrapolation
        self.snapThreshold = snapThreshold
    }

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
        guard abs(error) < snapThreshold else { return anchor(elapsed, at: date) }
        anchor(predicted + error * Self.correctionFraction, at: date)
    }

    func position(at date: Date, isPlaying: Bool, duration: TimeInterval) -> TimeInterval {
        let advance = isPlaying ? min(max(0, date.timeIntervalSince(anchorDate)), maxExtrapolation) : 0
        let position = anchorElapsed + advance
        return duration > 0 ? min(position, duration) : position
    }
}

/// 播放中每隔一段時間用推算的位置重算內容，暫停或被播放頁蓋住時停下。
/// 每一格都要動的東西不要用這個，那會讓 SwiftUI 每一格重算一次；像 `VUNeedleView` 那樣直接改圖層
struct InterpolatedPlayback<Content: View>: View {
    let minimumInterval: TimeInterval
    @ViewBuilder let content: (_ position: TimeInterval) -> Content

    @EnvironmentObject private var clock: PlaybackClock
    @EnvironmentObject private var player: PlaybackCoordinator
    @Environment(\.isCovered) private var isCovered
    @State private var interpolator = PositionInterpolator()

    private var isPlaying: Bool { player.status == .playing }

    var body: some View {
        TimelineView(.animation(minimumInterval: minimumInterval, paused: isCovered || !isPlaying)) { timeline in
            // 暫停時直接用時鐘的值，拖曳或跳轉後才不會慢一個畫面
            content(isPlaying ? interpolator.position(at: timeline.date, isPlaying: true, duration: clock.duration) : clock.elapsed)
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
