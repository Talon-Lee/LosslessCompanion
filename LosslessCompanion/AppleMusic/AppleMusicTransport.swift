//
//  AppleMusicTransport.swift
//  LosslessCompanion
//
//  讓 Music 在背景播放。腳本指令不會把它帶到前景，只有 Music 沒開時才會被啟動。
//  腳本播放的歌曲不帶歌單順序，once 參數對串流也沒有作用，播完 Music 會接上自動播放的電台，
//  所以換歌由 PlaybackCoordinator 負責，這裡回報目前的歌曲與位置。
//

import AppKit
import Foundation

final class AppleMusicTransport: NSObject, StreamTransport {
    var onEvent: ((StreamEvent) -> Void)?
    var onProgress: ((TimeInterval, String?) -> Void)?
    var onSeek: (() -> Void)?

    private let runner: MusicScriptRunner
    /// 送出播放指令；測試時換掉，才不會真的控制 Music
    private let send: (String, @escaping (Result<NSAppleEventDescriptor, MusicScriptError>) -> Void) -> Void
    /// 問現在的位置。測試時換掉
    private let ask: (@escaping (Result<NSAppleEventDescriptor, MusicScriptError>, Date) -> Void) -> Void
    private let isMusicRunning: () -> Bool
    /// 送出暫停，回傳有沒有送成。測試時換掉
    private let pauseMusic: () -> Bool
    /// 每要求播一首就加一，等橋接時被取代的指令就不送了
    private var playRequest = 0
    /// 每跳一次就加一。查詢和跳轉排在同一條佇列，跳之前就問的位置，答案一定是舊的
    private var seekRequest = 0
    private var soughtPosition: TimeInterval = 0
    private var playerState: String?
    private var loadedTrackID: String?
    private var pollTimer: Timer?
    private var isPolling = false
    private(set) var progressAge: TimeInterval = 0
    /// 上一次問到的位置，和它是不是在往前走
    private var lastAnswer: (position: TimeInterval, date: Date, isAdvancing: Bool)?

    var isStopped: Bool { playerState == "Stopped" }

    /// Music 腳本字典裡 pause 指令的事件代碼 'hook' / 'Paus'
    private static let eventClass: AEEventClass = 0x686F_6F6B
    private static let pauseEvent: AEEventID = 0x5061_7573
    /// 串流時 Music 可能要四秒多才真的停下
    private static let pauseTimeout: TimeInterval = 6
    private static let pollInterval: TimeInterval = 1
    /// 兩次位置在這之內才能拿來比
    private static let answerLifetime: TimeInterval = 3

    init(runner: MusicScriptRunner = .shared,
         send: ((String, @escaping (Result<NSAppleEventDescriptor, MusicScriptError>) -> Void) -> Void)? = nil,
         ask: ((@escaping (Result<NSAppleEventDescriptor, MusicScriptError>, Date) -> Void) -> Void)? = nil,
         isMusicRunning: (() -> Bool)? = nil,
         pauseMusic: (() -> Bool)? = nil) {
        self.runner = runner
        self.send = send ?? { runner.run($0, completion: $1) }
        self.ask = ask ?? { runner.timedPoll(MusicScripts.playerProgress, completion: $0) }
        self.isMusicRunning = isMusicRunning ?? { runner.isMusicRunning }
        self.pauseMusic = pauseMusic ?? Self.sendPauseEvent
        super.init()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(playerInfoChanged(_:)),
            name: Notification.Name("com.apple.Music.playerInfo"), object: nil, suspensionBehavior: .deliverImmediately
        )
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
        pollTimer?.invalidate()
    }

    /// Music 開始播放前呼叫，做完再呼叫第二個參數。Hog 模式用來先把橋接開好。
    /// 第一個參數代表歌已經載入，指令一到就會出聲；換別首要載入，會慢一秒左右
    var prepare: ((Bool, @escaping () -> Void) -> Void)?

    func play(_ reference: StreamReference, completion: @escaping (Error?) -> Void) {
        playRequest &+= 1
        let request = playRequest
        guard let prepare else { return start(reference, completion: completion) }
        // 不知道載入的是哪一首時（還沒收過通知，或通知沒帶歌曲），當成就是這首
        prepare(!isStopped && (loadedTrackID == nil || loadedTrackID == reference.trackID)) { [weak self] in
            guard let self, self.playRequest == request else { return }
            self.start(reference, completion: completion)
        }
    }

    private func start(_ reference: StreamReference, completion: @escaping (Error?) -> Void) {
        do {
            let script = try MusicScripts.play(playlistID: reference.playlistID, trackID: reference.trackID)
            send(script) { result in
                if case .failure(let error) = result { completion(error) }
                else { completion(nil) }
            }
        }
        catch {
            completion(error)
        }
    }

    /// 開橋接要一秒左右，這段時間使用者可能已經選了別首。接回舊歌的指令若還是送出，
    /// Music 會先把舊歌載入完才換，新歌要多等好幾秒
    func resume() {
        let request = playRequest
        guard let prepare else { return send(MusicScripts.resume) { _ in } }
        prepare(true) { [weak self] in
            guard let self, self.playRequest == request else { return }
            self.send(MusicScripts.resume) { _ in }
        }
    }

    func cancelPendingPlay() { playRequest &+= 1 }

    /// 換取樣率的橋接重設完成後接回播放；橋接已經就緒，不需要再 prepare
    func resumeFromStart(completion: @escaping () -> Void) {
        runner.run(MusicScripts.resumeFromStart()) { _ in completion() }
    }

    func seek(to seconds: TimeInterval) {
        onSeek?()
        seekRequest &+= 1
        soughtPosition = seconds
        send(MusicScripts.seek(to: seconds)) { _ in }
    }

    func setVolume(_ volume: Int) {
        runner.run(MusicScripts.setVolume(volume)) { _ in }
    }

    func readVolume(completion: @escaping (Int?) -> Void) {
        guard runner.isMusicRunning else { return completion(nil) }
        runner.run(MusicScripts.volume) { result in
            if case .success(let descriptor) = result { completion(Int(descriptor.int32Value)) }
            else { completion(nil) }
        }
    }

    func readProcessing(completion: @escaping (MusicProcessing?) -> Void) {
        guard runner.isMusicRunning else { return completion(nil) }
        runner.poll(MusicScripts.processing) { result in
            guard case .success(let list) = result, list.numberOfItems == 6 else { return completion(nil) }
            completion(MusicProcessing(volume: Int(list.atIndex(1)?.int32Value ?? 100),
                                       isMuted: list.atIndex(2)?.booleanValue ?? false,
                                       isEQEnabled: list.atIndex(3)?.booleanValue ?? false,
                                       isAirPlay: list.atIndex(4)?.booleanValue ?? false,
                                       trackAdjustment: Int(list.atIndex(5)?.int32Value ?? 0),
                                       trackEQ: list.atIndex(6)?.stringValue ?? ""))
        }
    }

    func pauseIfPlaying(completion: @escaping () -> Void) {
        guard isMusicRunning() else { return completion() }
        if let playerState {
            guard playerState == "Playing" || isHeardPlaying else { return completion() }
            sendPause(completion: completion)
            return
        }
        // App 剛啟動時還沒收過通知，要先問一次
        runner.run(MusicScripts.isPlaying) { [weak self] result in
            guard let self else { return completion() }
            if case .success(let descriptor) = result, descriptor.booleanValue {
                self.sendPause(completion: completion)
            }
            else {
                completion()
            }
        }
    }

    /// 送出後不等回覆，改等狀態通知並設上限：已經不在播放的 Music 不會再回報
    private func sendPause(completion: @escaping () -> Void) {
        guard pauseMusic() else { return completion() }

        let deadline = Date().addingTimeInterval(Self.pauseTimeout)
        func check() {
            if playerState != "Playing" && playerState != nil || Date() >= deadline {
                completion()
            }
            else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: check)
            }
        }
        check()
    }

    func setPositionPolling(_ enabled: Bool) {
        guard enabled != isPolling else { return }
        isPolling = enabled
        pollTimer?.invalidate()
        pollTimer = nil
        guard enabled else { return }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    func readCurrentTrack(completion: @escaping (MusicCurrentTrack?) -> Void) {
        guard isMusicRunning() else { return completion(nil) }
        let request = seekRequest
        send(MusicScripts.currentTrack) { [weak self] result in
            guard case .success(let list) = result, list.numberOfItems == 7,
                  let trackID = list.atIndex(1)?.stringValue, MusicScripts.isIdentifier(trackID) else { return completion(nil) }
            let duration = max(0, list.atIndex(5)?.doubleValue ?? 0)
            var position = max(0, list.atIndex(6)?.doubleValue ?? 0)
            // 問了之後又拖到別處：答案裡的位置是拖之前的
            if let self, self.seekRequest != request { position = duration > 0 ? min(self.soughtPosition, duration) : self.soughtPosition }
            completion(MusicCurrentTrack(trackID: trackID,
                                         title: list.atIndex(2)?.stringValue ?? "",
                                         artist: list.atIndex(3)?.stringValue ?? "",
                                         album: list.atIndex(4)?.stringValue ?? "",
                                         duration: duration,
                                         position: position,
                                         isPlaying: list.atIndex(7)?.booleanValue ?? true))
        }
    }

    func skipToNextTrack() {
        runner.run(MusicScripts.nextTrack) { _ in }
    }

    func skipToPreviousTrack() {
        runner.run(MusicScripts.previousTrack) { _ in }
    }

    /// 通知可能漏掉：以為它停著，位置卻一直在往前走。這時照樣要送暫停，否則怎麼按都沒有反應
    private var isHeardPlaying: Bool {
        guard let lastAnswer, lastAnswer.isAdvancing else { return false }
        return Date().timeIntervalSince(lastAnswer.date) < Self.answerLifetime
    }

    private static func sendPauseEvent() -> Bool {
        let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.Music")
        let event = NSAppleEventDescriptor(eventClass: eventClass, eventID: pauseEvent,
                                           targetDescriptor: target,
                                           returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        return (try? event.sendEvent(options: [.noReply], timeout: 1)) != nil
    }

    private func poll() {
        // Music 被關掉時不會送出通知
        guard isMusicRunning() else {
            setPositionPolling(false)
            onEvent?(.stopped)
            return
        }
        let request = seekRequest
        ask { [weak self] result, date in
            guard let self, self.isPolling, self.seekRequest == request, case .success(let descriptor) = result,
                  descriptor.numberOfItems == 2, let position = descriptor.atIndex(1)?.doubleValue else { return }
            self.progressAge = max(0, Date().timeIntervalSince(date))
            let isAdvancing = self.lastAnswer.map { position > $0.position && date.timeIntervalSince($0.date) < Self.answerLifetime } ?? false
            self.lastAnswer = (position, date, isAdvancing)
            self.onProgress?(position, descriptor.atIndex(2)?.stringValue)
        }
    }

    @objc private func playerInfoChanged(_ notification: Notification) {
        playerChanged(notification.userInfo ?? [:])
    }

    func playerChanged(_ info: [AnyHashable: Any]) {
        let state = info["Player State"] as? String
        playerState = state
        let trackID = (info["PersistentID"] as? NSNumber).map(MusicScripts.hexIdentifier(from:))
        loadedTrackID = trackID
        switch state {
        case "Playing":
            onEvent?(.playing(trackID: trackID))
            // 通知沒帶歌曲時要馬上確認，否則要等下一次輪詢才知道換歌了
            if trackID == nil, isPolling { poll() }
        case "Paused": onEvent?(.paused(trackID: trackID))
        case "Stopped": onEvent?(.stopped)
        default: break
        }
    }
}
