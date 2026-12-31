//
//  PlaybackModels.swift
//  LosslessCompanion
//

import Combine
import Foundation

enum PlaybackRoute: String, Codable {
    /// 自己解碼並獨佔 DAC，Bit-Perfect
    case local
    /// 由 Apple Music 播放，只做取樣率匹配
    case appleMusic
}

/// 播放列表要怎麼選擇來源。混合模式在本地與串流之間切換時要交接 DAC，會有數秒空檔
enum RoutePreference: String, Codable, CaseIterable, Identifiable {
    case preferLocal
    case localOnly
    case appleMusicOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .preferLocal: return String(localized: "本地優先")
        case .localOnly: return String(localized: "只播本地")
        case .appleMusicOnly: return String(localized: "只用 Apple Music")
        }
    }

    var detail: String {
        switch self {
        case .preferLocal: return String(localized: "有本地檔案就走獨佔，其餘串流；來源切換時會有數秒空檔")
        case .localOnly: return String(localized: "只播有本地檔案的歌曲，全程獨佔，同規格可無縫接續")
        case .appleMusicOnly: return String(localized: "全部交給 Apple Music 串流，不使用獨佔")
        }
    }
}

enum RepeatMode: String, CaseIterable {
    case off, all, album, one

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .album
        case .album: return .one
        case .one: return .off
        }
    }

    /// 專輯的外圈像一張唱片，小圖示也能一眼和全部、單曲分開
    var symbol: String {
        switch self {
        case .off, .all: return "repeat"
        case .album: return "repeat.circle"
        case .one: return "repeat.1"
        }
    }
}

struct StreamReference: Hashable {
    let playlistID: String
    let trackID: String
}

struct QueueItem: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    let album: String
    /// Music 或檔案列出的長度。Music 有些歌（自己上傳、配對過的）不回報，是 0。
    /// 什麼時候換歌由 Music 決定，跟它有關的判斷用這個，其他地方用 duration
    let listedDuration: TimeInterval
    let route: PlaybackRoute
    let local: LibraryTrack?
    let stream: StreamReference?
    /// Music 自己播的歌：佇列播完後接上的自動播放，或使用者直接在 Music 播的。
    /// 不在任何歌單裡，只有正在播時才留在佇列中
    let isAutoplay: Bool
    /// 使用者直接在 Music 播的歌。這裡只跟著顯示，什麼時候結束、接什麼都由 Music 決定
    let isFollowed: Bool

    init(id: String, title: String, artist: String, album: String, duration: TimeInterval, route: PlaybackRoute,
         local: LibraryTrack?, stream: StreamReference?, isAutoplay: Bool = false, isFollowed: Bool = false) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        listedDuration = duration
        self.route = route
        self.local = local
        self.stream = stream
        self.isAutoplay = isAutoplay
        self.isFollowed = isFollowed
    }

    /// 播本地檔案就是那個檔案的長度；串流用 Music 回報的，沒有回報時用配對到的檔案。都沒有是 0
    var duration: TimeInterval {
        if let file = local?.duration, file > 0, route == .local || listedDuration <= 0 { return file }
        return listedDuration
    }
}

/// Music 目前在播的歌。自動播放接上的串流歌曲不在任何歌單裡，只能這樣讀到
struct MusicCurrentTrack: Equatable {
    let trackID: String
    let title: String
    let artist: String
    let album: String
    /// 讀不到長度時是 0
    let duration: TimeInterval
    let position: TimeInterval
    let isPlaying: Bool
}

extension QueueItem {
    init(track: LibraryTrack, id: String? = nil) {
        self.init(id: id ?? track.path, title: track.title, artist: track.artist, album: track.album,
                  duration: track.duration, route: .local, local: track, stream: nil)
    }

    init(entry: MusicPlaylistEntry, playlistID: String, match: LibraryTrack?, route: PlaybackRoute) {
        self.init(id: "\(playlistID)-\(entry.id)", title: entry.title, artist: entry.artist, album: entry.album,
                  duration: entry.duration, route: route, local: match,
                  stream: StreamReference(playlistID: playlistID, trackID: entry.trackID))
    }

    init(autoplay track: MusicCurrentTrack) {
        self.init(id: "autoplay:" + track.trackID,
                  title: track.title.isEmpty ? String(localized: "Apple Music 自動播放") : track.title,
                  artist: track.artist, album: track.album, duration: track.duration, route: .appleMusic, local: nil,
                  stream: StreamReference(playlistID: MusicScripts.libraryPlaylistID, trackID: track.trackID),
                  isAutoplay: true)
    }

    init(followed track: MusicCurrentTrack) {
        self.init(id: "autoplay:" + track.trackID, title: track.title.isEmpty ? "Apple Music" : track.title,
                  artist: track.artist, album: track.album, duration: track.duration, route: .appleMusic, local: nil,
                  stream: StreamReference(playlistID: MusicScripts.libraryPlaylistID, trackID: track.trackID),
                  isAutoplay: true, isFollowed: true)
    }
}

/// 待播清單的三段。沒有正在播的歌時，全部都算接下來
struct QueueSections: Equatable {
    let played: Range<Int>
    let current: Int?
    let upcoming: Range<Int>

    init(count: Int, currentIndex: Int?) {
        if let currentIndex, (0..<count).contains(currentIndex) {
            played = 0..<currentIndex
            current = currentIndex
            upcoming = (currentIndex + 1)..<count
        }
        else {
            played = 0..<0
            current = nil
            upcoming = 0..<count
        }
    }

    /// 拖曳放開時落在哪一列：每移動一列高度換一格，只能落在接下來這一段
    func dropIndex(from index: Int, offset: Double, rowHeight: Double) -> Int {
        let steps = Int((offset / rowHeight).rounded())
        return min(max(index + steps, upcoming.lowerBound), upcoming.upperBound - 1)
    }

    /// 拖曳中其他列要往哪邊讓開一列：-1 往上，1 往下
    static func shift(of index: Int, draggingFrom source: Int, to target: Int) -> Int {
        if index > source && index <= target { return -1 }
        if index < source && index >= target { return 1 }
        return 0
    }
}

enum QueueBuilder {
    /// 回傳佇列與起始位置；「只播本地」時沒有本地檔案的歌曲不會進佇列
    static func items(for playlist: MusicPlaylist, entries: [MusicPlaylistEntry]? = nil, startingAt start: MusicPlaylistEntry?,
                      preference: RoutePreference, forcedRoute: PlaybackRoute? = nil,
                      match: (MusicPlaylistEntry) -> LibraryTrack?) -> (items: [QueueItem], index: Int) {
        Self.items(for: playlist, songs: (entries ?? playlist.entries).map(AlbumSong.apple), startingAt: start.map(AlbumSong.apple),
                   preference: preference, forcedRoute: forcedRoute, match: match)
    }

    /// 專輯頁的歌可能只有本地檔案，「只用 Apple Music」時不進佇列
    static func items(for playlist: MusicPlaylist, songs: [AlbumSong], startingAt start: AlbumSong?,
                      preference: RoutePreference, forcedRoute: PlaybackRoute? = nil,
                      match: (MusicPlaylistEntry) -> LibraryTrack?) -> (items: [QueueItem], index: Int) {
        var items = [QueueItem]()
        var startIndex = 0
        for song in songs {
            guard case .apple(let entry) = song else {
                if case .local(let track) = song, preference != .appleMusicOnly {
                    if song == start { startIndex = items.count }
                    items.append(QueueItem(track: track))
                }
                continue
            }
            let local = match(entry)
            var route = route(hasLocal: local != nil, isStreamable: entry.isStreamable, preference: preference)
            if song == start, let forcedRoute {
                route = forcedRoute == .local ? (local == nil ? route : .local) : (entry.isStreamable ? .appleMusic : route)
            }
            guard let route else { continue }
            if song == start { startIndex = items.count }
            items.append(QueueItem(entry: entry, playlistID: playlist.id, match: local, route: route))
        }
        return (items, startIndex)
    }

    /// 這首歌該從哪裡播；照這個來源設定不能播的是 nil
    static func route(hasLocal: Bool, isStreamable: Bool, preference: RoutePreference) -> PlaybackRoute? {
        let stream: PlaybackRoute? = isStreamable ? .appleMusic : nil
        switch preference {
        case .preferLocal: return hasLocal ? .local : stream
        case .localOnly: return hasLocal ? .local : nil
        case .appleMusicOnly: return stream
        }
    }

    /// 配對改變之後，佇列裡的歌改從新的來源播。配對沒有變的不動，使用者指定過「以 Apple Music 播放」的才會留著
    static func rematched(_ item: QueueItem, match: LibraryTrack?, isStreamable: Bool, preference: RoutePreference) -> QueueItem {
        guard item.stream != nil, !item.isAutoplay, item.local?.path != match?.path,
              let route = route(hasLocal: match != nil, isStreamable: isStreamable, preference: preference) else { return item }
        return QueueItem(id: item.id, title: item.title, artist: item.artist, album: item.album, duration: item.listedDuration,
                         route: route, local: match, stream: item.stream)
    }
}

/// 播放位置更新很頻繁，獨立出來才不會讓整個歌單畫面跟著重算
final class PlaybackClock: ObservableObject {
    @Published var elapsed: TimeInterval = 0
    @Published var duration: TimeInterval = 0
}

struct TrackVerification: Equatable {
    let title: String
    let passed: Bool
    /// 也和 FLAC 檔案內建的 MD5 相符，代表解碼結果就是原始音訊
    let matchedFile: Bool
}

// MARK: - Transports

/// 回呼一律在主執行緒執行，索引是相對於 play 傳入的曲目
protocol LocalTransport: AnyObject {
    var onTrackStarted: ((Int, AudioSourceFormat, OutputPath) -> Void)? { get set }
    var onPosition: ((Int, Int64) -> Void)? { get set }
    var onVerified: ((Int, TrackResult) -> Void)? { get set }
    /// 參數是引擎實際播到的最後一首
    var onFinished: ((Int) -> Void)? { get set }
    var onInterrupted: ((String) -> Void)? { get set }

    func play(tracks: [LibraryTrack], deviceUID: String, completion: @escaping (Error?) -> Void)
    func setPaused(_ paused: Bool)
    func seek(toFrame frame: Int64)
    func skip(toIndex index: Int)
    /// 換掉 index 之後的曲目，正在播的歌不受影響
    func replaceUpcoming(after index: Int, with tracks: [LibraryTrack])
    func stop(completion: @escaping () -> Void)
    /// App 結束時用，返回時 DAC 已還原
    func stopAndWait()
}

enum StreamEvent: Equatable {
    case playing(trackID: String?)
    case paused(trackID: String?)
    case stopped

    var trackID: String? {
        switch self {
        case .playing(let trackID), .paused(let trackID): return trackID
        case .stopped: return nil
        }
    }

    var isPlaying: Bool {
        if case .playing = self { return true }
        return false
    }
}

protocol StreamTransport: AnyObject {
    /// 主執行緒回呼
    var onEvent: ((StreamEvent) -> Void)? { get set }
    /// 位置與 Music 目前的歌曲
    var onProgress: ((TimeInterval, String?) -> Void)? { get set }
    /// Music 最後回報的狀態是已停止
    var isStopped: Bool { get }

    func play(_ reference: StreamReference, completion: @escaping (Error?) -> Void)
    func resume()
    /// 還在等橋接或 DAC 的播放指令不送了
    func cancelPendingPlay()
    /// 確定 Music 已停止輸出才回呼，之後才能接手 DAC
    func pauseIfPlaying(completion: @escaping () -> Void)
    func seek(to seconds: TimeInterval)
    func setPositionPolling(_ enabled: Bool)
    /// 讀 Music 目前的歌；沒有在播或讀不到時是 nil
    func readCurrentTrack(completion: @escaping (MusicCurrentTrack?) -> Void)
    /// 讓 Music 自己換到下一首。自動播放的歌沒有佇列可以跳
    func skipToNextTrack()
    /// 讓 Music 回到它自己的上一首
    func skipToPreviousTrack()
}
