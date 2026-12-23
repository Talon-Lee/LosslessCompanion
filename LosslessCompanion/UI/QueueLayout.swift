//
//  QueueLayout.swift
//  LosslessCompanion
//
//  待播清單每一列在哪裡。位置全部自己算：換歌、移除、放開拖曳的歌時，同一首歌才能從原來的地方移過去，
//  只畫看得到的那一段，幾百首也一樣快。這裡只有計算，畫面在 QueueView。
//

import Foundation

/// 畫面上的佇列。每一首帶著自己的號碼，換了位置還認得出是同一首；同一首歌在佇列裡可以不只一次
struct QueueSnapshot: Equatable {
    private(set) var items = [QueueItem]()
    private(set) var serials = [Int]()
    private(set) var current: Int?
    private var nextSerial = 0

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.serials == rhs.serials && lhs.current == rhs.current && lhs.items == rhs.items }

    var sections: QueueSections { QueueSections(count: items.count, currentIndex: current) }
    var currentSerial: Int? { current.map { serials[$0] } }

    /// 和實際的佇列一樣就不必動
    func shows(_ queue: [QueueItem], current: Int?) -> Bool { self.current == Self.valid(current, queue) && items == queue }

    /// 佇列變了。頭尾沒動的照舊，中間的依歌曲認回來，其他的是新加入的
    func updated(to queue: [QueueItem], current: Int?) -> QueueSnapshot {
        var next = self
        next.items = queue
        next.current = Self.valid(current, queue)
        guard queue.map(\.id) != items.map(\.id) else { return next }

        let shared = min(items.count, queue.count)
        var head = 0
        while head < shared, items[head].id == queue[head].id { head += 1 }
        var tail = 0
        while tail < shared - head, items[items.count - 1 - tail].id == queue[queue.count - 1 - tail].id { tail += 1 }

        var known = [String: [Int]]()
        for index in (head..<(items.count - tail)).reversed() { known[items[index].id, default: []].append(serials[index]) }
        var middle = [Int]()
        for index in head..<(queue.count - tail) {
            if let serial = known[queue[index].id]?.popLast() { middle.append(serial) }
            else {
                middle.append(next.nextSerial)
                next.nextSerial += 1
            }
        }
        next.serials = Array(serials[..<head]) + middle + Array(serials[(serials.count - tail)...])
        return next
    }

    private static func valid(_ current: Int?, _ queue: [QueueItem]) -> Int? { current.flatMap { queue.indices.contains($0) ? $0 : nil } }
}

/// 佇列變了之後，畫面該怎麼過去
enum QueueChange: Equatable {
    /// 換歌：清單往上捲到新的歌，光從舊的那一列移過去
    case song
    /// 移除、加入、換順序：其他列補上或讓開
    case edit
    /// 整份換掉，或跳到很遠的歌：捲過去什麼都看不清楚，淡過去就好
    case replaced

    init(from old: QueueSnapshot, to new: QueueSnapshot, viewport: CGFloat) {
        guard old.currentSerial != new.currentSerial else {
            // 沒有一首留下來就是另一份佇列；清空與第一次加入也算
            self = Set(old.serials).isDisjoint(with: new.serials) ? .replaced : .edit
            return
        }
        guard let before = old.currentSerial, let after = new.currentSerial, new.serials.contains(before),
              let previous = old.serials.firstIndex(of: after), let position = old.current else {
            self = .replaced
            return
        }
        self = CGFloat(abs(previous - position)) * QueueLayout.rowHeight <= viewport ? .song : .replaced
    }
}

struct QueueLayout: Equatable {
    static let rowHeight: CGFloat = 48
    /// 段落標題，連同底下的 2 點
    static let headingHeight: CGFloat = 32

    enum Heading: Hashable { case played, current, upcoming }

    enum Element: Identifiable, Equatable {
        case heading(Heading)
        case row(index: Int, serial: Int)

        enum ID: Hashable {
            case heading(Heading)
            case row(Int)
        }

        /// 列只認號碼：換了位置還是同一列，才會移過去
        var id: ID {
            switch self {
            case .heading(let heading): .heading(heading)
            case .row(_, let serial): .row(serial)
            }
        }
    }

    let sections: QueueSections
    let viewport: CGFloat

    private var playedHeading: CGFloat { sections.played.isEmpty ? 0 : Self.headingHeight }
    /// 「正在播放」標題的位置，也是打開時與換歌後捲到的地方
    var currentTop: CGFloat { playedHeading + CGFloat(sections.played.count) * Self.rowHeight }
    private var currentHeight: CGFloat { sections.current == nil ? 0 : Self.headingHeight + Self.rowHeight }

    func y(of heading: Heading) -> CGFloat {
        switch heading {
        case .played: 0
        case .current: currentTop
        case .upcoming: currentTop + currentHeight
        }
    }

    func y(ofRow index: Int) -> CGFloat {
        if index < sections.played.upperBound { return playedHeading + CGFloat(index) * Self.rowHeight }
        if index == sections.current { return currentTop + Self.headingHeight }
        return currentTop + currentHeight + Self.headingHeight + CGFloat(index - sections.upcoming.lowerBound) * Self.rowHeight
    }

    /// 捲到 top 時看到的第一首，在新的佇列裡挪了多遠。上面看不到的列被移除時，捲動位置跟著挪，畫面上的才不會動
    func shift(of old: QueueSnapshot, to new: QueueSnapshot, in next: QueueLayout, from top: CGFloat) -> CGFloat {
        let positions = Dictionary(uniqueKeysWithValues: new.serials.enumerated().map { ($1, $0) })
        for (index, serial) in old.serials.enumerated() where y(ofRow: index) >= top {
            if let position = positions[serial] { return next.y(ofRow: position) - y(ofRow: index) }
        }
        return 0
    }

    /// 後面的歌不夠一頁時下面留白，「正在播放」才捲得到最上面
    var height: CGFloat {
        let rows = sections.upcoming.isEmpty ? currentTop + currentHeight : y(ofRow: sections.upcoming.upperBound)
        return max(rows, currentTop + viewport)
    }

    /// 捲到哪裡以幾點為單位，捲不到一段就不必重算
    static let step = rowHeight * 4

    /// 上下固定多畫這麼遠，換到下一首時不必再多畫
    static let slack = rowHeight * 2

    static func snapped(_ offset: CGFloat) -> CGFloat { (offset / step).rounded(.down) * step }

    /// 捲到 top（已經取整）時要畫的部分。reach 是上下還要多畫多遠：清單正在捲過去時，走過的那一段也要在
    func elements(from top: CGFloat, serials: [Int], reach: CGFloat = 0) -> [Element] {
        let count = sections.upcoming.upperBound, start = top - Self.slack - reach, end = top + Self.step + viewport + reach
        // 標題最多三個，寬鬆地算，多畫兩列沒有關係
        let first = max(0, Int((start - Self.headingHeight * 3) / Self.rowHeight))
        let last = min(count, max(0, Int((end / Self.rowHeight).rounded(.up))))
        var elements = [Element]()
        func add(_ heading: Heading, _ range: Range<Int>) {
            guard !range.isEmpty else { return }
            let y = y(of: heading)
            if y > start, y < end { elements.append(.heading(heading)) }
            guard first < last else { return }
            for index in range.clamped(to: first..<last) { elements.append(.row(index: index, serial: serials[index])) }
        }
        add(.played, sections.played)
        if let current = sections.current { add(.current, current..<(current + 1)) }
        add(.upcoming, sections.upcoming)
        return elements
    }
}
