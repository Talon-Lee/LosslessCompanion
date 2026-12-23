//
//  LocalMatchCandidates.swift
//  LosslessCompanion
//
//  從 Apple Music 歌曲反過來找本地檔案：依相似程度列出建議，也可以用歌曲資訊或檔案位置搜尋。
//  整理歌名很慢，全部先在背景算好，輸入搜尋字時只做篩選。
//

import Foundation

struct LocalMatchCandidate: Identifiable, Equatable {
    let track: LibraryTrack
    let reasons: [MatchReason]
    let isLikely: Bool

    var id: String { track.path }
}

/// 整個音樂庫整理成可以比對的樣子。只和本地檔案有關，換一首歌配對不必重算
struct LocalMatchIndex {
    fileprivate struct Item {
        let track: LibraryTrack
        let subject: MatchSuggester.Subject
        let location: String
    }

    fileprivate let items: [Item]

    init(tracks: [LibraryTrack] = []) {
        items = tracks.map { Item(track: $0, subject: .init($0), location: FileLocation.searchKey($0.path)) }
            .sorted { $0.track.path.localizedStandardCompare($1.track.path) == .orderedAscending }
    }
}

/// 一首 Apple Music 歌曲的所有本地候選
struct LocalMatchCandidates {
    private struct Scored {
        let item: LocalMatchIndex.Item
        let evaluation: MatchSuggester.Evaluation
        let difference: TimeInterval

        var candidate: LocalMatchCandidate {
            LocalMatchCandidate(track: item.track, reasons: evaluation.reasons, isLikely: evaluation.isLikely)
        }
    }

    /// 最相近的在最前面
    private let ranked: [Scored]
    /// 依檔案位置排列，和 Finder 的順序相同
    private let located: [Scored]

    /// aliases：這位歌手在本地用的其他寫法
    init(entry: MusicPlaylistEntry, index: LocalMatchIndex, aliases: [String: Set<String>] = [:]) {
        let subject = MatchSuggester.Subject(entry, aliases: aliases)
        located = index.items.map { item in
            Scored(item: item, evaluation: MatchSuggester.evaluate(apple: subject, local: item.subject),
                   difference: abs(item.track.duration - entry.duration))
        }
        ranked = located.enumerated().sorted { lhs, rhs in
            let left = lhs.element, right = rhs.element
            if left.evaluation.score != right.evaluation.score { return left.evaluation.score > right.evaluation.score }
            let artists = (left.evaluation.reasons.contains(.sameArtist), right.evaluation.reasons.contains(.sameArtist))
            if artists.0 != artists.1 { return artists.0 }
            if left.difference != right.difference { return left.difference < right.difference }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// 還沒輸入搜尋字時的建議：歌名或歌手至少有一項對得上，不然專輯與長度要相同
    func suggestions(limit: Int = 50) -> [LocalMatchCandidate] {
        let hints: Set<MatchReason> = [.sameTitle, .similarTitle, .sameArtist]
        return ranked.lazy.filter { scored in
            scored.evaluation.score >= MatchSuggester.minimumScore || scored.evaluation.reasons.contains(where: hints.contains)
        }.prefix(limit).map(\.candidate)
    }

    /// 歌名、歌手、專輯或檔名含有每個搜尋詞
    func search(_ query: String, limit: Int = 50) -> [LocalMatchCandidate] {
        let tokens = SearchText.tokens(of: query)
        guard !tokens.isEmpty else { return suggestions(limit: limit) }
        return ranked.lazy.filter { scored in tokens.allSatisfy(scored.item.track.searchKey.contains) }.prefix(limit).map(\.candidate)
    }

    /// 檔案位置符合的檔案。很可能是這首的排在前面，其餘照位置排列，同一個資料夾的才會在一起
    func search(location: FileLocation, limit: Int = 200) -> [LocalMatchCandidate] {
        let found = located.filter { location.matches(path: $0.item.track.path, key: $0.item.location) }
        return Array((found.filter(\.evaluation.isLikely) + found.filter { !$0.evaluation.isLikely }).prefix(limit).map(\.candidate))
    }

    /// 這些資料夾裡的檔案，照位置排列
    func files(in folders: Set<String>, limit: Int = 200) -> [LocalMatchCandidate] {
        guard !folders.isEmpty else { return [] }
        return located.lazy.filter { folders.contains($0.item.track.folder) }.prefix(limit).map(\.candidate)
    }
}

/// 使用者輸入的檔案位置：貼上的完整路徑，或是資料夾與檔名裡的幾個字
enum FileLocation: Equatable {
    case path(String)
    case words([String])

    /// 接受從 Finder 複製的路徑、拖到終端機會出現的反斜線寫法、引號、~ 與 file:// 網址
    init?(_ text: String, home: String = NSHomeDirectory()) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count >= 2, let first = text.first, first == text.last, "'\"".contains(first) { text = String(text.dropFirst().dropLast()) }
        guard !text.isEmpty else { return nil }

        if text.lowercased().hasPrefix("file://") {
            guard let url = URL(string: text), url.isFileURL else { return nil }
            self = .path(Self.pathKey(url.path))
            return
        }
        if text == "~" || text.hasPrefix("~/") { text = home + text.dropFirst() }
        if text.hasPrefix("/") {
            let path = text.replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
            self = .path(Self.pathKey(path))
            return
        }
        let words = Self.searchKey(text).split { $0.isWhitespace || $0 == "/" }.map(String.init)
        guard !words.isEmpty else { return nil }
        self = .words(words)
    }

    /// key 是 searchKey(path)，整個音樂庫先算好才不會每打一個字都重做一次
    func matches(path: String, key: String) -> Bool {
        switch self {
        // 路徑可以只貼到資料夾，或還沒打完
        case .path(let prefix): Self.pathKey(path).hasPrefix(prefix)
        case .words(let words): words.allSatisfy(key.contains)
        }
    }

    static func searchKey(_ path: String) -> String {
        SearchText.normalize(path)
    }

    /// 檔案系統不分大小寫，組合字元也有兩種寫法
    private static func pathKey(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// 顯示用：去掉音樂資料夾前面那一段，只留看得出差別的部分
    static func displayPath(_ path: String, folders: [String]) -> String {
        let prefix = folders.map(LocalLibrary.pathPrefix).filter(path.hasPrefix).max { $0.count < $1.count }
        return prefix.map { String(path.dropFirst($0.count)) } ?? path
    }
}
