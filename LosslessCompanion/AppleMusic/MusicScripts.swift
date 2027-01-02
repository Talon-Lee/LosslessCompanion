//
//  MusicScripts.swift
//  LosslessCompanion
//
//  和 Music 溝通的 AppleScript。NSAppleScript 不能同時在多條執行緒使用，全部排進同一個序列佇列；
//  Music 忙碌時腳本會等好幾秒，所以不能在主執行緒執行。大量讀取放到獨立程序，不會擋住播放指令。
//

import AppKit
import Foundation

enum MusicScriptError: LocalizedError, Equatable {
    case notAuthorized
    case notRunning
    case invalidIdentifier
    case failed(Int, String)

    var errorDescription: String? {
        switch self {
        case .notAuthorized:
            return String(localized: "尚未允許控制 Apple Music。請到 系統設定 › 隱私權與安全性 › 自動化 開啟。")
        case .notRunning:
            return String(localized: "Apple Music 沒有開啟。")
        case .invalidIdentifier:
            return String(localized: "歌曲識別碼不正確。")
        case .failed(_, let message):
            return String(localized: "Apple Music 回報錯誤：\(message)")
        }
    }
}

final class MusicScriptRunner {
    static let shared = MusicScriptRunner()

    private let queue = DispatchQueue(label: "MusicScriptRunner", qos: .userInitiated)
    /// 編譯好的查詢，只在 queue 上存取
    private var compiled = [String: NSAppleScript]()

    private static let notAuthorizedCode = -1743
    private static let notRunningCodes = [-600, -609]

    var isMusicRunning: Bool { MusicProcess.current != nil }

    /// 每隔一兩秒就問一次的查詢。編譯一次留著用：每次編譯，系統都會把 XProtect 的規則重新載入來掃描，
    /// 一次要幾十毫秒的 CPU。失敗時丟掉，下一次重新編譯（Music 重開之後，舊的可能還指著已經結束的那一個）
    func poll(_ source: String, completion: @escaping (Result<NSAppleEventDescriptor, MusicScriptError>) -> Void) {
        run(source, keeps: true) { result, _ in completion(result) }
    }

    /// 同 poll，另外告訴你幾時拿到答案：主執行緒忙的時候，回呼會晚到
    func timedPoll(_ source: String, completion: @escaping (Result<NSAppleEventDescriptor, MusicScriptError>, Date) -> Void) {
        run(source, keeps: true, completion: completion)
    }

    func run(_ source: String, completion: @escaping (Result<NSAppleEventDescriptor, MusicScriptError>) -> Void) {
        run(source, keeps: false) { result, _ in completion(result) }
    }

    private func run(_ source: String, keeps: Bool, completion: @escaping (Result<NSAppleEventDescriptor, MusicScriptError>, Date) -> Void) {
        queue.async { [self] in
            var failure: NSDictionary?
            let script = compiled[source] ?? NSAppleScript(source: source)
            let result = script?.executeAndReturnError(&failure)
            let date = Date()
            if keeps { compiled[source] = failure == nil ? script : nil }
            let outcome: Result<NSAppleEventDescriptor, MusicScriptError>
            if let result, failure == nil {
                outcome = .success(result)
            }
            else {
                outcome = .failure(Self.error(from: failure))
            }
            DispatchQueue.main.async { completion(outcome, date) }
        }
    }

    /// 回呼在背景執行緒。App 從 Finder 啟動時沒有語系環境變數，要指定才不會弄壞非 ASCII 文字
    func runInSubprocess(_ source: String, completion: @escaping (Result<String, MusicScriptError>) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-"]
            process.environment = ProcessInfo.processInfo.environment.merging(["LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8"]) { _, new in new }
            let input = Pipe()
            let output = Pipe()
            let errors = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = errors
            do {
                try process.run()
            }
            catch {
                completion(.failure(.failed(0, error.localizedDescription)))
                return
            }
            input.fileHandleForWriting.write(Data(source.utf8))
            try? input.fileHandleForWriting.close()
            // 輸出可能比管線緩衝大，要先讀完才等程序結束
            let result = output.fileHandleForReading.readDataToEndOfFile()
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()

            if process.terminationStatus == 0 {
                completion(.success(String(decoding: result, as: UTF8.self)))
            }
            else if message.contains("\(Self.notAuthorizedCode)") {
                completion(.failure(.notAuthorized))
            }
            else {
                completion(.failure(.failed(Int(process.terminationStatus), message.trimmingCharacters(in: .whitespacesAndNewlines))))
            }
        }
    }

    private static func error(from dictionary: NSDictionary?) -> MusicScriptError {
        let code = dictionary?[NSAppleScript.errorNumber] as? Int ?? 0
        if code == notAuthorizedCode { return .notAuthorized }
        if notRunningCodes.contains(code) { return .notRunning }
        return .failed(code, dictionary?[NSAppleScript.errorMessage] as? String ?? String(localized: "未知錯誤"))
    }
}

/// 控制 Music 需要「自動化」授權。這個授權綁在 App 的簽署上，每次重新建置（ad-hoc 簽署）都會失效，
/// 系統提示若沒被回答，之後的播放指令會直接失敗。所以啟動時就主動要求一次，讓提示在使用者面前出現。
enum MusicAutomation {
    static func requestAccessIfNeeded() {
        DispatchQueue.global(qos: .utility).async {
            let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.Music")
            let status = AEDeterminePermissionToAutomateTarget(UnsafePointer(target.aeDesc), AEEventClass(typeWildCard),
                                                               AEEventID(typeWildCard), true)
            NSLog("LosslessCompanion: Music automation permission status %d", status)
        }
    }
}

enum MusicScripts {
    /// 一次取回整欄資料，比逐首讀取快得多。資料庫放在最後，只有它讀取加入日期：
    /// 日期要在腳本裡逐筆換算，歌單再讀一次只會變慢
    static let readLibrary = #"""
    on joined(values, separator)
        set saved to AppleScript's text item delimiters
        set AppleScript's text item delimiters to separator
        set merged to values as text
        set AppleScript's text item delimiters to saved
        return merged
    end joined

    on secondsFrom(dateList, baseDate)
        set offsets to {}
        repeat with d in dateList
            set end of offsets to ((contents of d) - baseDate)
        end repeat
        return offsets
    end secondsFrom

    on describe(p, isSmart, kindName, baseDate)
        set us to character id 31
        tell application "Music"
            set n to count of tracks of p
            set parts to {my joined({persistent ID of p, name of p, isSmart as text, kindName, n as text}, us)}
            if n > 0 then
                set columns to {persistent ID, name, artist, album artist, album, duration, track number, disc number, year, cloud status, genre, composer, favorited} of tracks of p
                repeat with c in columns
                    set end of parts to my joined(contents of c, us)
                end repeat
                if kindName is "library" then
                    set addedDates to date added of tracks of p
                    set end of parts to my joined(my secondsFrom(addedDates, baseDate), us)
                end if
            end if
        end tell
        return my joined(parts, character id 30)
    end describe

    set baseDate to current date
    set groups to {}
    tell application "Music"
        repeat with p in (every user playlist whose special kind is none)
            set end of groups to my describe(p, smart of p, "user", baseDate)
        end repeat
        repeat with p in (every subscription playlist)
            set end of groups to my describe(p, false, "subscription", baseDate)
        end repeat
        set end of groups to my describe(library playlist 1, false, "library", baseDate)
    end tell
    return my joined(groups, character id 29)
    """#

    /// Music 資料庫裡的本機檔案，一行一個路徑。檔案已經找不到的歌曲讀位置會出錯，略過
    static let fileTrackLocations = #"""
    set paths to {}
    tell application "Music"
        repeat with t in (file tracks of library playlist 1)
            try
                set end of paths to POSIX path of (location of t as alias)
            end try
        end repeat
    end tell
    set AppleScript's text item delimiters to linefeed
    return paths as text
    """#

    /// 代表整個資料庫。真正的 persistent ID 是 16 位數，不會和這個值相同
    static let libraryPlaylistID = "0"

    private static func playlistReference(_ id: String) -> String {
        id == libraryPlaylistID ? "library playlist 1" : "(first playlist whose persistent ID is \"\(id)\")"
    }

    static func play(playlistID: String, trackID: String) throws -> String {
        guard isIdentifier(playlistID), isIdentifier(trackID) else { throw MusicScriptError.invalidIdentifier }
        return """
        tell application "Music"
            set theTrack to first track of \(playlistReference(playlistID)) whose persistent ID is "\(trackID)"
            play theTrack
        end tell
        """
    }

    static func artwork(playlistID: String, trackID: String) throws -> String {
        guard isIdentifier(playlistID), isIdentifier(trackID) else { throw MusicScriptError.invalidIdentifier }
        return """
        tell application "Music"
            return raw data of artwork 1 of (first track of \(playlistReference(playlistID)) whose persistent ID is "\(trackID)")
        end tell
        """
    }

    static func libraryArtwork(trackID: String) throws -> String {
        guard isIdentifier(trackID) else { throw MusicScriptError.invalidIdentifier }
        return """
        tell application "Music"
            return raw data of artwork 1 of (first track of library playlist 1 whose persistent ID is "\(trackID)")
        end tell
        """
    }

    /// 自動播放的串流歌曲不在資料庫裡，封面只能從目前的歌讀。先確認 Music 還在播同一首，否則會拿到下一首的封面
    static func currentArtwork(trackID: String) throws -> String {
        guard isIdentifier(trackID) else { throw MusicScriptError.invalidIdentifier }
        return """
        tell application "Music"
            if persistent ID of current track is not "\(trackID)" then error number -1728
            return raw data of artwork 1 of current track
        end tell
        """
    }

    static func seek(to seconds: TimeInterval) -> String {
        "tell application \"Music\" to set player position to \(String(format: "%.3f", max(0, seconds)))"
    }

    static func setVolume(_ volume: Int) -> String {
        "tell application \"Music\" to set sound volume to \(max(0, min(100, volume)))"
    }

    static let resume = "tell application \"Music\" to play"
    /// 換取樣率暫停後接回：歌曲還在開頭附近就倒回 0 再播，被吃掉的部分才會重新聽到。
    /// 先把位置讀進變數；位置遠超過視窗代表不是換歌，只繼續播放
    static func resumeFromStart(rewindWindow: TimeInterval = RateSwitchTiming.rewindWindow) -> String {
        """
        tell application "Music"
            set currentPosition to player position
            if currentPosition < \(String(format: "%.1f", rewindWindow)) then set player position to 0
            play
        end tell
        """
    }
    static let isPlaying = "tell application \"Music\" to get player state is playing"
    static let playerPosition = "tell application \"Music\" to get player position"
    /// 只看通知不夠：自動播放接上的歌曲，通知裡沒有 PersistentID
    static let playerProgress = "tell application \"Music\" to get {player position, persistent ID of current track}"
    /// 自動播放接上的歌只能從 current track 讀。不是每種歌曲都有歌手、專輯或長度，讀不到就留空
    static let currentTrack = """
    tell application "Music"
        if player state is stopped then return {}
        set theTrack to current track
        set trackArtist to ""
        set trackAlbum to ""
        set trackDuration to 0
        try
            set trackArtist to artist of theTrack
        end try
        try
            set trackAlbum to album of theTrack
        end try
        try
            set trackDuration to duration of theTrack
        end try
        set currentPosition to player position
        set isPlaying to player state is playing
        return {persistent ID of theTrack, name of theTrack, trackArtist, trackAlbum, trackDuration, currentPosition, isPlaying}
    end tell
    """
    static let nextTrack = "tell application \"Music\" to next track"
    static let previousTrack = "tell application \"Music\" to previous track"
    static let volume = "tell application \"Music\" to get sound volume"
    /// 沒有目前歌曲時單曲欄位讀不到，要分開處理
    static let processing = """
    tell application "Music"
        set adjustment to 0
        set trackEQ to ""
        try
            set adjustment to volume adjustment of current track
            set trackEQ to EQ of current track
        end try
        return {sound volume, mute, EQ enabled, AirPlay enabled, adjustment, trackEQ}
    end tell
    """

    /// 識別碼會嵌進腳本，只接受 Music 使用的十六進位字串
    static func isIdentifier(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 16 && text.allSatisfy(\.isHexDigit)
    }

    /// 通知裡的 PersistentID 是有號整數，腳本用的是 16 位十六進位字串
    static func hexIdentifier(from number: NSNumber) -> String {
        String(format: "%016llX", UInt64(bitPattern: number.int64Value))
    }
}
