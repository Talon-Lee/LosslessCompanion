//
//  ReleaseNotes.swift
//  LosslessCompanion
//
//  把 release 的 Markdown 整理成更新視窗要畫的段落。內文是遠端來的文字，只當資料看：
//  不經過 LocalizedStringKey（會把裡面的 % 當成格式），連結只留 https。
//

import SwiftUI

enum ReleaseNotes {
    enum Block: Equatable {
        case heading(AttributedString)
        case paragraph(AttributedString)
        /// marker 是「•」或「1.」，depth 從 0 開始
        case item(marker: String, depth: Int, AttributedString)
        case code(String)
    }

    private static let comment = /<!--(?s:.*?)-->/
    /// 只給網頁看的段落，例如第一次安裝的步驟：App 自己更新時用不到
    private static let webOnly = /<!--\s*lc:web-only\s*-->(?s:.*?)<!--\s*\/lc:web-only\s*-->/

    static func blocks(_ body: String, chinese: Bool) -> [Block] {
        var text = body.replacingOccurrences(of: "\r\n", with: "\n")
        text.replace(webOnly, with: "")
        text.replace(comment, with: "")
        return parse(section(of: text, chinese: chinese))
    }

    /// release 內文先英文再中文，中間用「## 繁體中文」分開；也有兩邊都有標題的。只留介面語言的那一半，找不到就全部顯示
    static func section(of text: String, chinese: Bool) -> String {
        let lines = text.components(separatedBy: "\n")
        func heading(_ name: String) -> Int? {
            lines.firstIndex { $0.hasPrefix("#") && $0.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) == name }
        }
        guard let middle = heading("繁體中文") else { return text }
        let level = lines[middle].prefix { $0 == "#" }.count
        func rest(after start: Int) -> String {
            let body = lines[(start + 1)...]
            let end = body.firstIndex { line in
                let marks = line.prefix { $0 == "#" }.count
                return (1...level).contains(marks) || ["---", "***", "___"].contains(line.trimmingCharacters(in: .whitespaces))
            }
            return body[..<(end ?? lines.endIndex)].joined(separator: "\n")
        }
        if chinese { return rest(after: middle) }
        if let english = heading("English") { return rest(after: english) }
        let before = lines[..<middle].joined(separator: "\n")
        return before.contains { !$0.isWhitespace } ? before : text
    }

    private static func parse(_ text: String) -> [Block] {
        guard let document = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .full)) else {
            return text.contains { !$0.isWhitespace } ? [.paragraph(AttributedString(text))] : []
        }
        var blocks = [Block]()
        /// 同一個清單項目的第二段不再加一次記號
        var markedItem: Int?
        for (intent, range) in document.runs[\.presentationIntent] {
            var content = AttributedString(document[range])
            content.presentationIntent = nil
            for run in content.runs {
                // 有主題時連結和內文同色，要靠底線認
                if let link = run.link {
                    if link.scheme == "https" { content[run.range].swiftUI.underlineStyle = .single }
                    else { content[run.range].link = nil }
                }
                if run.imageURL != nil { content[run.range].imageURL = nil }
            }
            guard content.characters.contains(where: { !$0.isWhitespace }) else { continue }
            var item: (id: Int, ordinal: Int, isOrdered: Bool)?
            var depth = -1
            var isHeading = false, isCode = false, isRule = false
            // 由內往外：第一個遇到的清單項目是最裡面那一層
            for component in intent?.components ?? [] {
                switch component.kind {
                case .header: isHeading = true
                case .codeBlock: isCode = true
                case .thematicBreak: isRule = true
                case .listItem(let ordinal): if item == nil { item = (component.identity, ordinal, false) }
                case .orderedList:
                    if depth < 0 { item?.isOrdered = true }
                    depth += 1
                case .unorderedList: depth += 1
                default: break
                }
            }
            // 分隔線會變成一串破折號
            if isRule || content.runs.allSatisfy({ $0.inlinePresentationIntent?.contains(.blockHTML) == true }) { continue }
            if isHeading { blocks.append(.heading(content)) }
            else if isCode { blocks.append(.code(String(content.characters).trimmingCharacters(in: .newlines))) }
            else if let item {
                let marker = markedItem == item.id ? "" : item.isOrdered ? "\(item.ordinal)." : "•"
                markedItem = item.id
                blocks.append(.item(marker: marker, depth: max(0, depth), content))
            }
            else { blocks.append(.paragraph(content)) }
        }
        return blocks
    }
}
