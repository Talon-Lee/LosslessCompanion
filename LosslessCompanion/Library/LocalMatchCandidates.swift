//
//  LocalMatchCandidates.swift
//  LosslessCompanion
//
//  從 Apple Music 歌曲反過來找本地檔案：依歌名、歌手、長度排序，也可以用關鍵字篩選。
//

import Foundation

enum LocalMatchCandidates {
    /// 最相近的在最前面。`query` 為空時回傳建議（只留歌名或歌手相同的）；有關鍵字時只做篩選與排序
    static func rank(entry: MusicPlaylistEntry, tracks: [LibraryTrack], query: String, limit: Int = 50) -> [LibraryTrack] {
        guard limit > 0 else { return [] }
        let tokens = SearchText.tokens(of: query)
        let title = SearchText.normalize(entry.title)
        let artist = SearchText.normalize(entry.artist)

        var scored = [(track: LibraryTrack, score: Int, gap: TimeInterval)]()
        for track in tracks {
            if !tokens.isEmpty, !tokens.allSatisfy({ track.searchKey.contains($0) }) { continue }
            var score = 0
            if !title.isEmpty, track.titleKey == title { score += 2 }
            if !artist.isEmpty, track.artistKey == artist || SearchText.normalize(track.artist) == artist { score += 1 }
            if tokens.isEmpty, score == 0 { continue }
            scored.append((track, score, abs(track.duration - entry.duration)))
        }
        scored.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.gap != $1.gap { return $0.gap < $1.gap }
            return $0.track.path < $1.track.path
        }
        return scored.prefix(limit).map(\.track)
    }
}
