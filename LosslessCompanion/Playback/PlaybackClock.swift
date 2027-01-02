//
//  PlaybackClock.swift
//  LosslessCompanion
//
//  播放位置，和畫面上的時間怎麼走。串流的位置要排隊問 Music，每兩秒還有一次狀態查詢排在同一條佇列，
//  它慢的時候位置就晚到，照回報顯示的話，秒數會半秒、一秒半輪流跳。所以回報只用來對時，整秒由這裡自己跳。
//

import Foundation

/// 播放位置更新很頻繁，獨立出來才不會讓整個歌單畫面跟著重算
final class PlaybackClock: ObservableObject {
    /// 最後回報的位置，判斷播到哪裡用這個。直接寫入代表跳到那裡（換歌、拖曳），播放中的回報要走 report
    @Published var elapsed: TimeInterval = 0 {
        didSet { if !isReporting { jump(to: elapsed) } }
    }
    @Published var duration: TimeInterval = 0
    /// 顯示用的位置：播放中每秒變一次，回報的抖動不會讓它倒退
    @Published private(set) var shown: TimeInterval = 0

    /// 在播放中。暫停時停在當下的位置，不退回上一次的回報
    var isRunning = false {
        didSet {
            guard isRunning != oldValue else { return }
            interpolator.anchor(current, at: now())
            restart(from: elapsed)
        }
    }

    /// 推算的現在位置
    var current: TimeInterval { interpolator.position(at: now(), isPlaying: isMoving, duration: duration) }

    /// Music 忙的時候回報會晚好幾秒，聲音還是在走
    private static let maxExtrapolation: TimeInterval = 3
    /// 誤差在這以內慢慢修正，秒數才不會忽長忽短
    private static let snapThreshold: TimeInterval = 0.75
    /// 回報落後畫面不到這麼多時，停在原地等它追上；再多就是真的往回跳了
    private static let holdLimit: TimeInterval = 2
    /// 兩次回報至少隔這麼久，才看得出有沒有在往前播
    private static let minimumGap: TimeInterval = 0.3
    /// 前進得比這個速度慢，就是停著或還在緩衝
    private static let stalledSpeed = 0.25
    /// 剛跳到別處時，路上還有跳之前的回報
    private static let settleTime: TimeInterval = 1.5
    private static let settleTolerance: TimeInterval = 1

    private let now: () -> Date
    /// 過一段時間後執行，回傳取消的方法
    private let schedule: (TimeInterval, @escaping () -> Void) -> () -> Void
    private let interpolator = PositionInterpolator(maxExtrapolation: maxExtrapolation, snapThreshold: snapThreshold)
    private var last: (position: TimeInterval, date: Date)
    /// 跳過去或開始播之後，還沒收到新的回報
    private var isFresh = true
    /// 確定在往前走才推算，載入時不會自己先跑
    private var isMoving = false
    private var isReporting = false
    private var cancelTick: (() -> Void)?

    init(now: @escaping () -> Date = Date.init, schedule: @escaping (TimeInterval, @escaping () -> Void) -> () -> Void = PlaybackClock.afterDelay) {
        self.now = now
        self.schedule = schedule
        last = (0, now())
        interpolator.anchor(0, at: last.date)
    }

    deinit { cancelTick?() }

    /// 播放中收到的位置。date 是 Music 回答的時間，不是收到的時間
    func report(_ position: TimeInterval, at date: Date? = nil) {
        isReporting = true
        elapsed = position
        isReporting = false
        let date = date ?? now()
        guard isRunning else {
            // 暫停前的最後一筆：畫面不動
            if abs(position - shown) > Self.holdLimit { jump(to: position) }
            return
        }
        let gap = date.timeIntervalSince(last.date), advance = position - last.position
        if isFresh, gap < Self.settleTime, advance < -Self.settleTolerance || advance > gap + Self.settleTolerance { return }

        let wasMoving = isMoving
        if isFresh { isMoving = advance > 0.02 }
        // 往回是使用者在 Music 裡拖曳，還在播
        else if gap >= Self.minimumGap { isMoving = advance < 0 || advance > gap * Self.stalledSpeed }
        last = (position, date)
        isFresh = false
        if wasMoving, isMoving { interpolator.report(position, at: date, duration: duration) }
        else { interpolator.anchor(position, at: date) }
        refresh()
    }

    private func jump(to position: TimeInterval) {
        interpolator.anchor(position, at: now())
        shown = position
        restart(from: position)
    }

    private func restart(from position: TimeInterval) {
        last = (position, now())
        isFresh = true
        isMoving = false
        cancelTick?()
        cancelTick = nil
    }

    /// 顯示現在的整秒，並排好下一次
    private func refresh() {
        cancelTick?()
        cancelTick = nil
        let position = current
        // 計時器可能早一點點醒來
        let second = (position + 0.01).rounded(.down)
        let isBehind = second < shown.rounded(.down)
        if second != shown.rounded(.down), !isBehind || shown - position > Self.holdLimit { shown = second }
        guard isRunning, isMoving else { return }
        let next = max(second, shown.rounded(.down)) + 1
        guard duration <= 0 || next <= duration else { return }
        cancelTick = schedule(max(0.02, next - position)) { [weak self] in self?.refresh() }
    }

    /// 要準時：一般的計時器為了省電可以晚一成，一秒就是 0.1 秒
    private static func afterDelay(_ delay: TimeInterval, _ work: @escaping () -> Void) -> () -> Void {
        let timer = Timer(timeInterval: delay, repeats: false) { _ in work() }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        return { timer.invalidate() }
    }
}
