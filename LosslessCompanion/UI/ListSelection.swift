//
//  ListSelection.swift
//  LosslessCompanion
//
//  側欄與設定目錄的選取外觀。系統的選取底色是強調色配白字，深色主題的強調色很淺，白字幾乎看不見；
//  這裡關掉系統的底色，改用會滑動的選取底色，文字與圖示用 ink。選取本身仍是 List(selection:)，
//  方向鍵與輔助使用的「已選取」都照舊。
//

import AppKit
import SwiftUI

extension View {
    /// 列表裡可以選取的一列：設定 tag，選到時選取底色滑過來。iconTint 是沒選到時圖示的顏色，nil 用強調色。
    /// 外面要有 selectionLight，底色才知道要去哪裡
    func selectableRow<Tag: Hashable>(_ tag: Tag, selection: Tag?, iconTint: Color? = nil) -> some View {
        self.tag(tag)
            .labelStyle(SelectableLabelStyle(isSelected: selection == tag, iconTint: iconTint ?? Theme.accent))
            .listRowBackground(SelectionFill(item: tag))
    }
}

/// 圖示在側欄預設是強調色，選到時和文字一樣用 ink，對比才夠。底色滑過來的同時淡過去
private struct SelectableLabelStyle: LabelStyle {
    let isSelected: Bool
    let iconTint: Color

    func makeBody(configuration: Configuration) -> some View {
        Label {
            configuration.title
        } icon: {
            configuration.icon
                .foregroundStyle(isSelected ? Theme.solidInk : iconTint)
                .animation(LightMotion.ink, value: isSelected)
        }
    }
}

/// 一列的選取底色在哪裡，左右離列表邊緣 Theme.selectionInset，和側欄搜尋欄、「設定」鍵一樣寬。
/// 底色本身只有一塊，畫在所有列的後面，見 Flashlight.swift
struct SelectionFill<Item: Hashable>: View {
    let item: Item

    var body: some View {
        LightSpot(item)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ListAppearanceAdjuster())
            .accessibilityHidden(true)
    }
}

enum SelectionRow {
    /// 一般的列高 32 點，底色 28 點，和搜尋欄、「設定」鍵同高；兩行的搜尋結果跟著變高
    static let verticalInset: CGFloat = 2
}

/// 調整背後的 NSTableView：關掉系統的選取底色；捲軸固定浮在內容上，
/// 接上滑鼠時系統會改用佔位的捲軸，列表比可視範圍長時列就少了右邊一截，選取底色會比搜尋欄短。
/// 放在每一列的背景裡：列會被重複使用，SwiftUI 更新列表時也可能把設定改回來，所以找到表格後持續盯著
private struct ListAppearanceAdjuster: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ probe: Probe, context: Context) { probe.apply() }

    final class Probe: NSView {
        private weak var table: NSTableView?
        private var observations = [NSKeyValueObservation]()

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            guard window != nil else { return }
            var view = superview
            while let current = view, !(current is NSTableView) { view = current.superview }
            guard let found = view as? NSTableView else { return }
            if found !== table {
                table = found
                observations = [found.observe(\.selectionHighlightStyle) { table, _ in Self.adjust(table) }]
                if let scrollView = found.enclosingScrollView {
                    observations.append(scrollView.observe(\.scrollerStyle) { [weak found] _, _ in found.map(Self.adjust) })
                }
            }
            Self.adjust(found)
        }

        private static func adjust(_ table: NSTableView) {
            if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
            if let scrollView = table.enclosingScrollView, scrollView.scrollerStyle != .overlay {
                scrollView.scrollerStyle = .overlay
            }
        }
    }
}
