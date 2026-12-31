//
//  StreamReleaseTests.swift
//  LosslessCompanionTests
//
//  串流停下來之後什麼時候收掉橋接、把系統輸出還給使用者，不管通知用什麼順序到都要一樣。
//

import XCTest
@testable import LosslessCompanion

private let bridgeUID = StreamBridgeConstants.bridgeUID

final class StreamReleaseTests: XCTestCase {
    private var release = StreamRelease()
    private var bridge = StreamOutputSituation.Bridge.running
    private var isOutputTaken = false
    private var isMusicOpen = true
    private var now: TimeInterval = 1000

    /// 回傳這一次有沒有收掉橋接；收掉之後橋接就是關的
    @discardableResult
    private func update(_ player: StreamRelease.Player, music: Bool, after seconds: TimeInterval = 0.05) -> Bool {
        now += seconds
        let stops = release.update(.init(player: player, isMusicPlaying: music, bridge: bridge, isOutputTaken: isOutputTaken,
                                         isMusicOpen: isMusicOpen), at: now)
        if stops {
            bridge = .off
            isOutputTaken = false
        }
        return stops
    }

    private func play() {
        bridge = .running
        update(.playing, music: true)
        update(.playing, music: true, after: 60)
    }

    private func stop() {
        release.ended(at: now)
        update(.idle, music: true)
        update(.idle, music: false)
    }

    /// 停止後馬上再播，不能因為橋接要重新鎖定而少掉開頭
    func testStoppingKeepsTheBridgeForTenMinutes() {
        play()
        stop()
        XCTAssertEqual(bridge, .running)
        XCTAssertFalse(update(.idle, music: false, after: StreamRelease.idleLimit - 1))
        XCTAssertTrue(update(.idle, music: false, after: 2))
    }

    func testPlayingAgainStartsTheTenMinutesOver() {
        play()
        stop()
        update(.idle, music: false, after: StreamRelease.idleLimit - 1)
        play()
        stop()
        XCTAssertFalse(update(.idle, music: false, after: StreamRelease.idleLimit - 1))
    }

    func testChangingTheOutputAfterStopReleasesAtOnce() {
        play()
        stop()
        XCTAssertFalse(update(.idle, music: false, after: 30))
        isOutputTaken = true
        XCTAssertTrue(update(.idle, music: false))
    }

    func testChangingTheOutputWhilePausedReleasesAtOnce() {
        play()
        XCTAssertFalse(update(.paused, music: false))
        isOutputTaken = true
        XCTAssertTrue(update(.paused, music: false))
    }

    /// 停止的瞬間換輸出：Music 還在送聲音，等它停了才收，不管通知用什麼順序到
    func testOutputChangedWhileMusicIsStillStopping() {
        play()
        isOutputTaken = true
        XCTAssertFalse(update(.idle, music: true, after: 0.001))
        release.ended(at: now)
        XCTAssertFalse(update(.idle, music: true, after: 0.001))
        for _ in 0..<6 { XCTAssertFalse(update(.idle, music: true, after: 2)) }
        XCTAssertTrue(update(.idle, music: false))
    }

    /// 播放中換輸出是由 OutputRouting 搶回來，不收橋接
    func testChangingTheOutputDuringPlaybackKeepsTheBridge() {
        play()
        isOutputTaken = true
        XCTAssertFalse(update(.playing, music: true))
        XCTAssertFalse(update(.playing, music: false))
    }

    /// 自然換歌、下一首、換取樣率時 Music 都會先停一下，載入慢時還會停好幾秒
    func testNothingIsReleasedBetweenSongs() {
        play()
        for gap in [0.05, 0.5, 4, 30, StreamRelease.idleLimit + 60] {
            XCTAssertFalse(update(.playing, music: false))
            XCTAssertFalse(update(.playing, music: false, after: gap))
            XCTAssertFalse(update(.playing, music: true))
            XCTAssertEqual(release.playback(.playing, isMusicPlaying: false, at: now), .playing)
        }
    }

    func testReleaseIsRetriedUntilTheBridgeIsOff() {
        play()
        stop()
        now += StreamRelease.idleLimit
        for (phase, expected) in [(StreamOutputSituation.Bridge.running, true), (.changing, false), (.running, true), (.off, false)] {
            now += 1
            XCTAssertEqual(release.update(.init(bridge: phase), at: now), expected)
        }
    }

    func testMusicQuittingReleasesAtOnce() {
        play()
        isMusicOpen = false
        XCTAssertFalse(update(.playing, music: false), "Music 正要重開")
        XCTAssertTrue(update(.paused, music: false))
        play()
        XCTAssertTrue(update(.idle, music: false))
    }

    func testPauseKeepsTheDACForTenMinutes() {
        play()
        XCTAssertFalse(update(.paused, music: false))
        XCTAssertFalse(update(.paused, music: false, after: StreamRelease.idleLimit - 1))
        XCTAssertEqual(release.playback(.paused, isMusicPlaying: false, at: now), .paused)
        XCTAssertTrue(update(.paused, music: false, after: 2))
        XCTAssertEqual(release.playback(.paused, isMusicPlaying: false, at: now), .stopped)
    }

    /// 暫停很久再按播放，Music 還沒開始播，剛打開的橋接不能被收掉
    func testResumingAfterALongPauseKeepsTheNewBridge() {
        play()
        update(.paused, music: false)
        XCTAssertTrue(update(.paused, music: false, after: StreamRelease.idleLimit + 1))
        bridge = .running
        XCTAssertFalse(update(.playing, music: false))
        XCTAssertFalse(update(.paused, music: false))
    }

    /// 直接在 Music 播、這裡沒有顯示的歌：停下來 10 分鐘才交還
    func testMusicsOwnSongsReleaseAfterTenMinutes() {
        update(.idle, music: true)
        XCTAssertFalse(update(.idle, music: true, after: 3600))
        isOutputTaken = true
        XCTAssertFalse(update(.idle, music: true), "Music 還在播就不動")
        isOutputTaken = false
        XCTAssertFalse(update(.idle, music: false))
        XCTAssertFalse(update(.idle, music: false, after: StreamRelease.idleLimit - 1))
        XCTAssertTrue(update(.idle, music: false, after: 2))
    }

    func testStoppingHereLeavesASongMusicIsPlayingAlone() {
        play()
        release.ended(at: now)
        XCTAssertFalse(update(.idle, music: true, after: 30))
        XCTAssertEqual(release.playback(.idle, isMusicPlaying: true, at: now), .stopped)
    }

    func testLocalPlaybackGetsTheDAC() {
        play()
        XCTAssertEqual(release.playback(.local, isMusicPlaying: true, at: now), .stopped)
        XCTAssertFalse(update(.local, music: true))
        XCTAssertTrue(update(.local, music: false))
    }

    /// Hog 關閉時：Music 還在送聲音就先不還原，否則最後那一小段會從別的喇叭出來
    func testOutputStaysUntilMusicIsQuiet() {
        play()
        release.ended(at: now)
        XCTAssertEqual(release.playback(.idle, isMusicPlaying: true, at: now), .paused)
        XCTAssertEqual(release.playback(.idle, isMusicPlaying: false, at: now), .stopped)
    }
}

/// 橋接開著時使用者把系統輸出換走，要認得出來才能馬上交還 DAC
final class BridgeLeftTests: XCTestCase {
    private var current: String?
    private var defaults: UserDefaults!
    private var suite = ""
    private var routing: OutputRouting!
    private var situation = StreamOutputSituation()
    private var isExclusive = false
    private var leaves = 0

    override func setUp() {
        suite = "BridgeLeftTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        current = "Speakers"
        let system = SystemOutput(defaultUID: { [unowned self] in current }, setDefault: { [unowned self] in current = $0 },
                                  exists: { _ in true }, fallbackUID: { "Built-in" })
        routing = OutputRouting(selection: { "DAC" }, system: system, defaults: defaults)
        routing.situation = { [unowned self] in situation }
        routing.isExclusive = { [unowned self] in isExclusive }
        routing.onBridgeLeft = { [unowned self] in leaves += 1 }
        situation.bridge = .changing
        change(to: bridgeUID)
        situation.bridge = .running
    }

    override func tearDown() {
        routing = nil
        defaults.removePersistentDomain(forName: suite)
    }

    private func change(to uid: String) {
        current = uid
        routing.defaultDeviceChanged()
    }

    func testAnotherOutputCountsAsLeaving() {
        change(to: "Headphones")
        XCTAssertTrue(routing.isBridgeLeft)
        XCTAssertEqual(leaves, 1)
        XCTAssertEqual(routing.userUID, "Headphones")
    }

    /// 換回橋接打開前的那一台，記著的裝置沒有變，也算
    func testTheOutputUsedBeforeTheBridgeCountsToo() {
        change(to: "Speakers")
        XCTAssertTrue(routing.isBridgeLeft)
        XCTAssertEqual(leaves, 1)
    }

    func testReturningToTheBridgeClearsIt() {
        change(to: "Headphones")
        change(to: bridgeUID)
        XCTAssertFalse(routing.isBridgeLeft)
    }

    func testAClosedBridgeClearsIt() {
        change(to: "Headphones")
        situation.bridge = .off
        change(to: "Speakers")
        XCTAssertFalse(routing.isBridgeLeft)
    }

    /// 開關橋接或本地獨佔時，輸出是 macOS 移走的
    func testChangesMadeByTheSystemDoNotCount() {
        situation.bridge = .changing
        change(to: "Speakers")
        XCTAssertFalse(routing.isBridgeLeft)
        situation.bridge = .running
        change(to: bridgeUID)
        isExclusive = true
        change(to: "Speakers")
        XCTAssertFalse(routing.isBridgeLeft)
        XCTAssertEqual(leaves, 0)
    }
}

/// 沒有人讀的 Bridge 會吃掉所有聲音，不管怎麼停在那裡的都要改回來
final class StrandedBridgeTests: XCTestCase {
    private var current: String?
    private var defaults: UserDefaults!
    private var suite = ""
    private var routing: OutputRouting!
    private var situation = StreamOutputSituation()
    private var isExclusive = false

    override func setUp() {
        suite = "StrandedBridgeTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        current = "Speakers"
        let system = SystemOutput(defaultUID: { [unowned self] in current }, setDefault: { [unowned self] in current = $0 },
                                  exists: { _ in true }, fallbackUID: { "Built-in" })
        routing = OutputRouting(selection: { "DAC" }, system: system, defaults: defaults)
        routing.situation = { [unowned self] in situation }
        routing.isExclusive = { [unowned self] in isExclusive }
        current = bridgeUID
        routing.defaultDeviceChanged()
    }

    override func tearDown() {
        routing = nil
        defaults.removePersistentDomain(forName: suite)
    }

    func testOutputLeftOnTheBridgeGoesBackToTheUsersDevice() {
        routing.rescueFromBridge()
        XCTAssertEqual(current, bridgeUID, "一次還不算，可能剛好在開關")
        routing.rescueFromBridge()
        XCTAssertEqual(current, "Speakers")
    }

    func testARunningOrChangingBridgeIsLeftAlone() {
        for phase in [StreamOutputSituation.Bridge.running, .changing] {
            situation.bridge = phase
            for _ in 0..<3 { routing.rescueFromBridge() }
            XCTAssertEqual(current, bridgeUID)
        }
    }

    func testLocalExclusivePlaybackIsLeftAlone() {
        isExclusive = true
        for _ in 0..<3 { routing.rescueFromBridge() }
        XCTAssertEqual(current, bridgeUID)
    }

    func testTwoChecksMustBeInARow() {
        routing.rescueFromBridge()
        situation.bridge = .changing
        routing.rescueFromBridge()
        situation.bridge = .off
        routing.rescueFromBridge()
        XCTAssertEqual(current, bridgeUID)
        routing.rescueFromBridge()
        XCTAssertEqual(current, "Speakers")
    }
}

/// 按了停止就要真的停下來：換取樣率或還在載入的歌不能讓 Music 又播起來
final class StopWhileStreamingTests: XCTestCase {
    private var local: FakeLocal!
    private var stream: FakeStream!
    private var clock: TestClock!
    private var player: PlaybackCoordinator!

    override func setUp() {
        local = FakeLocal()
        stream = FakeStream()
        clock = TestClock()
        let testClock = clock!
        player = PlaybackCoordinator(local: local, stream: stream, deviceUID: { "DAC" }, now: { testClock.date }, schedule: { _, _ in })
        player.followsMusic = { true }
    }

    private func start(confirmed: Bool = true) {
        player.play(items: [streamItem("a", trackID: "A", seconds: 100)], startIndex: 0)
        stream.finishPlay()
        guard confirmed else { return }
        stream.onEvent?(.playing(trackID: "A"))
        clock.advance(3)
        stream.onProgress?(2, "A")
    }

    /// 橋接要不要收只看這裡的狀態：換歌途中不管 Music 回報什麼，都不能變成停止
    func testChangingSongsNeverLooksLikeAStop() {
        var statuses = [PlaybackCoordinator.Status]()
        player.play(items: ["A", "B", "C", "D"].map { streamItem($0, trackID: $0, seconds: 100) }, startIndex: 0)
        let watch = player.$status.sink { statuses.append($0) }
        defer { watch.cancel() }
        func begin(_ id: String) {
            stream.finishPlay()
            stream.onEvent?(.stopped)
            stream.onEvent?(.playing(trackID: id))
            clock.advance(3)
            stream.onProgress?(2, id)
        }
        begin("A")
        // 播到底自然換歌
        clock.advance(97)
        stream.onProgress?(100, "A")
        stream.onEvent?(.paused(trackID: "A"))
        stream.onEvent?(.stopped)
        player.next()
        begin("C")
        // 換取樣率
        player.setRateSwitchHold(true)
        stream.onEvent?(.paused(trackID: "C"))
        player.setRateSwitchHold(false)
        stream.onEvent?(.playing(trackID: "C"))
        player.previous()
        begin("B")
        XCTAssertFalse(statuses.contains(.idle))
        XCTAssertEqual(player.activeRoute, .appleMusic)
        player.stop()
        XCTAssertEqual(statuses.last, .idle)
    }

    /// 2026-12-31 實測：停止後 0.2 秒才認出歌曲規格，換完取樣率 Music 又播起來
    func testRateSwitchThatBeginsAfterStopDoesNotResume() {
        start()
        player.stop()
        XCTAssertTrue(player.isEndingStream)
        stream.onEvent?(.playing(trackID: "A"))
        player.setRateSwitchHold(true)
        stream.onEvent?(.paused(trackID: "A"))
        XCTAssertFalse(player.canResumeAfterRateSwitch)
        clock.advance(4)
        XCTAssertFalse(player.canResumeAfterRateSwitch)
    }

    func testStoppingAFollowedSongDuringARateSwitchDoesNotResume() {
        stream.onEvent?(.playing(trackID: "M"))
        stream.finishRead(MusicCurrentTrack(trackID: "M", title: "song M", artist: "artist", album: "album", duration: 100, position: 1, isPlaying: true))
        XCTAssertTrue(player.isFollowingMusic)
        player.setRateSwitchHold(true)
        stream.onEvent?(.paused(trackID: "M"))
        player.stop()
        XCTAssertFalse(player.canResumeAfterRateSwitch)
    }

    /// 先暫停再馬上按停止：暫停的回報還沒到，那一次「播放」不是使用者按的
    func testStopRightAfterPauseIgnoresTheEcho() {
        start()
        player.togglePause()
        player.stop()
        stream.onEvent?(.playing(trackID: "A"))
        XCTAssertFalse(player.canResumeAfterRateSwitch)
    }

    /// 停下來之後使用者自己在 Music 按播放，換取樣率照樣接回
    func testSongStartedInMusicAfterStopStillResumes() {
        start()
        player.stop()
        stream.onEvent?(.playing(trackID: "A"))
        stream.onEvent?(.paused(trackID: "A"))
        clock.advance(1)
        stream.onEvent?(.playing(trackID: "M"))
        XCTAssertFalse(player.isEndingStream)
        player.setRateSwitchHold(true)
        XCTAssertTrue(player.canResumeAfterRateSwitch)
    }

    func testEndingExpiresByItself() {
        start()
        player.stop()
        clock.advance(7)
        XCTAssertFalse(player.isEndingStream)
        player.setRateSwitchHold(true)
        XCTAssertTrue(player.canResumeAfterRateSwitch)
    }

    func testPlayingAgainEndsTheStop() {
        start()
        player.stop()
        player.play(items: [streamItem("b", trackID: "B")], startIndex: 0)
        XCTAssertFalse(player.isEndingStream)
    }

    func testStopCancelsAPlayStillWaitingForTheBridge() {
        player.play(items: [streamItem("a", trackID: "A")], startIndex: 0)
        let cancels = stream.pendingPlayCancels
        player.stop()
        XCTAssertEqual(stream.pendingPlayCancels, cancels + 1)
    }

    func testSwitchingToALocalSongCancelsAPlayStillWaitingForTheBridge() {
        player.play(items: [streamItem("a", trackID: "A")], startIndex: 0)
        let cancels = stream.pendingPlayCancels
        player.play(items: [localItem("b")], startIndex: 0)
        XCTAssertEqual(stream.pendingPlayCancels, cancels + 1)
    }

    /// 播放指令已經送出、歌還在載入時按停止：當下的暫停沒有作用，它開始播時再暫停一次
    func testSongThatStartsAfterStopIsPausedOnce() {
        var pauses = 0
        stream.log = { if $0 == "stream.pause" { pauses += 1 } }
        start(confirmed: false)
        player.stop()
        XCTAssertEqual(pauses, 1)
        stream.onEvent?(.playing(trackID: "A"))
        XCTAssertEqual(pauses, 2)
        stream.onEvent?(.playing(trackID: "A"))
        stream.onEvent?(.paused(trackID: "A"))
        XCTAssertEqual(pauses, 2)
        XCTAssertEqual(player.status, .idle)
    }

    func testStoppingAConfirmedSongPausesOnlyOnce() {
        var pauses = 0
        start()
        stream.log = { if $0 == "stream.pause" { pauses += 1 } }
        player.stop()
        stream.onEvent?(.playing(trackID: "A"))
        stream.onEvent?(.paused(trackID: "A"))
        XCTAssertEqual(pauses, 1)
    }
}
