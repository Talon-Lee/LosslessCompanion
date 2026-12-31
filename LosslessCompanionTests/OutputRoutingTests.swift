//
//  OutputRoutingTests.swift
//  LosslessCompanionTests
//

import XCTest
@testable import LosslessCompanion

private let bridge = StreamBridgeConstants.bridgeUID

final class StreamOutputSituationTests: XCTestCase {
    private func need(_ playback: StreamOutputSituation.Playback, _ bridge: StreamOutputSituation.Bridge, selected: String? = "DAC") -> StreamOutputNeed {
        StreamOutputSituation(playback: playback, bridge: bridge, selectedUID: selected).need
    }

    func testStreamingHoldsTheSelectedDACOrTheBridge() {
        XCTAssertEqual(need(.playing, .off), .hold("DAC"))
        XCTAssertEqual(need(.playing, .running), .hold(bridge))
        XCTAssertEqual(need(.playing, .running, selected: nil), .hold(bridge))
    }

    func testNothingIsHeldWithoutASelectedDACOrAStream() {
        // 跟隨系統預設，或 DAC 沒接上
        XCTAssertEqual(need(.playing, .off, selected: nil), .release)
        XCTAssertEqual(need(.stopped, .off), .release)
        // Music 自己在播、這裡沒有串流時只有橋接，不和使用者搶
        XCTAssertEqual(need(.stopped, .running), .keep)
    }

    func testPausingOrSwitchingTheBridgeLeavesTheOutputAlone() {
        XCTAssertEqual(need(.paused, .off), .keep)
        XCTAssertEqual(need(.paused, .running), .keep)
        XCTAssertEqual(need(.playing, .changing), .keep)
        XCTAssertEqual(need(.stopped, .changing), .keep)
    }
}

final class OutputHoldTests: XCTestCase {
    private var hold = OutputHold()

    private func step(_ need: StreamOutputNeed, current: String, at now: TimeInterval = 0, missing: String? = nil) -> OutputHold.Step {
        hold.step(need, current: current, now: now) { $0 != missing }
    }

    func testClaimsAndGivesBack() {
        XCTAssertEqual(step(.hold("DAC"), current: "Speakers"), .set("DAC"))
        XCTAssertEqual(step(.hold("DAC"), current: "DAC"), .none)
        XCTAssertEqual(step(.release, current: "DAC"), .restore)
        XCTAssertEqual(step(.release, current: "Speakers"), .none)
    }

    func testReclaimsWhenTheOutputIsChangedDuringPlayback() {
        _ = step(.hold("DAC"), current: "Speakers")
        XCTAssertEqual(step(.hold("DAC"), current: "Headphones", at: 5), .set("DAC"))
    }

    func testGivesUpAfterTooManyClaims() {
        _ = step(.hold("DAC"), current: "Speakers")
        for second in 1...OutputHold.claimLimit {
            XCTAssertEqual(step(.hold("DAC"), current: "Speakers", at: Double(second)), .set("DAC"))
        }
        XCTAssertEqual(step(.hold("DAC"), current: "Speakers", at: 10), .yield)
        XCTAssertEqual(step(.hold("DAC"), current: "Speakers", at: 100), .none, "放棄之後不再搶")
        XCTAssertEqual(step(.release, current: "Speakers", at: 101), .none)

        // 停下來再播、或使用者又按了播放，就重新開始
        XCTAssertEqual(step(.hold("DAC"), current: "Speakers", at: 102), .set("DAC"))
    }

    func testOccasionalChangesNeverReachTheLimit() {
        _ = step(.hold("DAC"), current: "Speakers")
        for change in 1...10 {
            XCTAssertEqual(step(.hold("DAC"), current: "Speakers", at: Double(change) * OutputHold.claimWindow), .set("DAC"))
        }
    }

    func testPressingPlayAgainTriesOnceMore() {
        _ = step(.hold("DAC"), current: "Speakers")
        for second in 1...4 { _ = step(.hold("DAC"), current: "Speakers", at: Double(second)) }
        hold.forgiveYield()
        XCTAssertEqual(step(.hold("DAC"), current: "Speakers", at: 5), .set("DAC"))
    }

    func testAnotherDACIsNotAffectedByGivingUp() {
        _ = step(.hold("DAC"), current: "Speakers")
        for second in 1...4 { _ = step(.hold("DAC"), current: "Speakers", at: Double(second)) }
        XCTAssertEqual(step(.hold("Other DAC"), current: "Speakers", at: 5), .set("Other DAC"))
    }

    func testChangeDuringAPauseIsAccepted() {
        _ = step(.hold("DAC"), current: "Speakers")
        XCTAssertEqual(step(.keep, current: "Headphones"), .none)
        XCTAssertEqual(step(.release, current: "Headphones"), .none)
    }

    func testMissingDACIsNotChased() {
        _ = step(.hold("DAC"), current: "Speakers")
        XCTAssertEqual(step(.release, current: "Speakers", missing: "DAC"), .restore)
        XCTAssertNil(hold.targetUID)
    }
}

final class OutputRoutingTests: XCTestCase {
    private final class FakeSystem {
        var current: String?
        var devices: Set<String> = ["DAC", "Speakers", "Headphones", "Other DAC", bridge]
        var changes = [String]()
        var isStubborn = false

        init(_ current: String) { self.current = current }

        var output: SystemOutput {
            SystemOutput(defaultUID: { self.current },
                         setDefault: { uid in
                             self.changes.append(uid)
                             if !self.isStubborn { self.current = uid }
                         },
                         exists: { self.devices.contains($0) },
                         fallbackUID: { "Speakers" })
        }
    }

    private var defaults: UserDefaults!
    private var suite = ""
    private var selected: String?
    private var system: FakeSystem!
    private var routing: OutputRouting!
    private var situation = StreamOutputSituation()
    private var isMusicRunning = true
    private var isExclusive = false

    override func setUp() {
        suite = "OutputRoutingTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        selected = "DAC"
        start(output: "Speakers")
    }

    override func tearDown() {
        routing = nil
        defaults.removePersistentDomain(forName: suite)
    }

    private func start(output: String) {
        system = FakeSystem(output)
        routing = OutputRouting(selection: { [unowned self] in selected }, system: system.output, defaults: defaults)
        routing.situation = { [unowned self] in
            var next = situation
            next.selectedUID = routing.selectedUID
            return next
        }
        routing.isMusicOutputRunning = { [unowned self] in isMusicRunning }
        routing.isExclusive = { [unowned self] in isExclusive }
    }

    /// 使用者（或 macOS）換了輸出，系統隨後通知；通知常常重複
    private func change(to uid: String) {
        system.current = uid
        routing.defaultDeviceChanged()
        routing.defaultDeviceChanged()
    }

    /// 開始播放；回傳時輸出已經換好，通知也送到了
    private func play(line: UInt = #line) {
        let started = expectation(description: "started")
        routing.prepareForStream {
            XCTAssertEqual(self.system.current, self.situation.bridge == .running ? bridge : "DAC", "Music 開始之前就要換好", line: line)
            started.fulfill()
        }
        wait(for: [started], timeout: 2)
        situation.playback = .playing
        routing.defaultDeviceChanged()
    }

    private func stop() {
        situation.playback = .stopped
        routing.update()
        routing.defaultDeviceChanged()
    }

    private func waitForClaim() {
        let done = expectation(description: "claim")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { done.fulfill() }
        wait(for: [done], timeout: 2)
        routing.defaultDeviceChanged()
    }

    // MARK: - 直接輸出（Hog 關閉）

    func testStreamPlaysOnTheSelectedDACWhateverTheSystemOutputIs() {
        play()
        XCTAssertEqual(system.changes, ["DAC"])
        XCTAssertEqual(routing.userUID, "Speakers", "自己改的不算使用者的選擇")

        stop()
        XCTAssertEqual(system.current, "Speakers")
    }

    func testChangeDuringPlaybackIsRememberedAndTheSoundStaysOnTheDAC() {
        play()
        change(to: "Headphones")
        waitForClaim()
        XCTAssertEqual(system.current, "DAC")
        XCTAssertEqual(routing.userUID, "Headphones")

        stop()
        XCTAssertEqual(system.current, "Headphones", "還原的是最後選的，不是開始播放時的那台")
    }

    func testReclaimWaitsUntilMusicIsPlayingAgain() {
        play()
        isMusicRunning = false
        change(to: "Headphones")
        waitForClaim()
        XCTAssertEqual(system.current, "Headphones", "Music 的輸出還在啟動，這時換有機率讓它卡死")

        isMusicRunning = true
        waitForClaim()
        XCTAssertEqual(system.current, "DAC")
    }

    func testDoesNotFightForever() {
        play()
        for _ in 0...OutputHold.claimLimit {
            change(to: "Headphones")
            waitForClaim()
        }
        XCTAssertTrue(routing.hasYielded)
        XCTAssertEqual(system.current, "Headphones")
        XCTAssertEqual(routing.actualUID(bridgedTo: nil), "Headphones")
        XCTAssertEqual(routing.currentUID, "DAC")

        play()
        XCTAssertFalse(routing.hasYielded)
    }

    func testSystemOutputIsUntouchedWhenNotStreaming() {
        change(to: "Headphones")
        routing.update()
        XCTAssertEqual(system.changes, [])
        XCTAssertEqual(system.current, "Headphones")
    }

    func testFollowingTheSystemNeverChangesTheOutput() {
        selected = nil
        situation.playback = .playing
        change(to: "Headphones")
        waitForClaim()
        XCTAssertEqual(system.changes, [])
        XCTAssertEqual(routing.currentUID, "Headphones")
    }

    func testChoosingAnotherDACInTheAppMovesTheStream() {
        play()
        selected = "Other DAC"
        routing.update()
        waitForClaim()
        XCTAssertEqual(system.current, "Other DAC")
        stop()
        XCTAssertEqual(system.current, "Speakers")
    }

    func testChoosingToFollowTheSystemGivesTheOutputBack() {
        play()
        selected = nil
        routing.update()
        XCTAssertEqual(system.current, "Speakers")
    }

    func testChangeWhilePausedIsAcceptedUntilPlaybackResumes() {
        play()
        situation.playback = .paused
        change(to: "Headphones")
        waitForClaim()
        XCTAssertEqual(system.current, "Headphones")

        play()
        XCTAssertEqual(system.current, "DAC")
        stop()
        XCTAssertEqual(system.current, "Headphones")
    }

    func testUnpluggedDACReturnsToTheUsersOutput() {
        change(to: "Headphones")
        play()
        system.devices.remove("DAC")
        change(to: "Speakers")
        waitForClaim()
        XCTAssertEqual(system.current, "Headphones", "macOS 挑的喇叭不是使用者選的")
        XCTAssertEqual(routing.currentUID, "Headphones")
        XCTAssertEqual(system.changes, ["DAC", "Headphones"], "不對拔掉的 DAC 硬搶")
    }

    func testUnpluggedDACThatWasAlsoTheSystemOutputFollowsTheSystem() {
        start(output: "DAC")
        play()
        system.devices.remove("DAC")
        change(to: "Speakers")
        XCTAssertEqual(system.changes, [])
        XCTAssertEqual(routing.currentUID, "Speakers")
    }

    func testMissingDACLeavesTheOutputAlone() {
        system.devices.remove("DAC")
        var isStarted = false
        routing.prepareForStream { isStarted = true }
        XCTAssertTrue(isStarted)
        XCTAssertEqual(system.changes, [])
    }

    func testPlaybackStartsEvenWhenTheOutputCannotBeChanged() {
        system.isStubborn = true
        let started = expectation(description: "started")
        routing.prepareForStream { started.fulfill() }
        wait(for: [started], timeout: 3)
        XCTAssertEqual(routing.actualUID(bridgedTo: nil), "Speakers")
    }

    func testLocalPlaybackGetsTheOutputBackFirst() {
        play()
        routing.releaseNow()
        XCTAssertEqual(system.current, "Speakers")
        XCTAssertNil(routing.heldUID)
    }

    // MARK: - 橋接（Hog 開啟）

    func testBridgeIsReclaimedAndTheUsersChoiceIsPassedOn() {
        var restores = [String?]()
        routing.onUserChoice = { restores.append($0) }
        // 獨佔 DAC 時 macOS 先把輸出移走，輔助程序再設成 Bridge
        situation.bridge = .changing
        change(to: "Other DAC")
        change(to: bridge)
        situation.bridge = .running
        play()
        XCTAssertEqual(restores, [])
        XCTAssertEqual(routing.userUID, "Speakers")

        change(to: "Headphones")
        waitForClaim()
        XCTAssertEqual(system.current, bridge)
        XCTAssertEqual(restores, ["Headphones"])
    }

    func testResumingOnARunningBridgeTakesTheOutputBack() {
        situation.bridge = .running
        system.current = bridge
        play()
        situation.playback = .paused
        change(to: "Headphones")
        play()
        XCTAssertEqual(system.current, bridge)
        XCTAssertEqual(routing.userUID, "Headphones")
    }

    func testTurningTheBridgeOffKeepsTheStreamOnTheDAC() {
        situation.bridge = .running
        system.current = bridge
        play()
        situation.bridge = .changing
        change(to: "Speakers")
        situation.bridge = .off
        routing.update()
        waitForClaim()
        XCTAssertEqual(system.current, "DAC")
        stop()
        XCTAssertEqual(system.current, "Speakers")
    }

    // MARK: - 本地獨佔與異常結束

    func testMoveDuringExclusivePlaybackIsNotAChoice() {
        start(output: "DAC")
        isExclusive = true
        change(to: "Speakers")
        XCTAssertEqual(routing.userUID, "DAC")
        isExclusive = false
        change(to: "DAC")
        XCTAssertEqual(routing.userUID, "DAC")
    }

    func testChoiceMadeDuringExclusivePlaybackIsNoticedAfterwards() {
        isExclusive = true
        change(to: "Headphones")
        routing.settle()
        routing.settle()
        XCTAssertEqual(routing.userUID, "Speakers")
        isExclusive = false
        routing.settle()
        XCTAssertEqual(routing.userUID, "Speakers", "剛放開時還可能是 macOS 移的")
        routing.settle()
        XCTAssertEqual(routing.userUID, "Headphones")
    }

    func testRestartAfterACrashGivesTheOutputBack() {
        play()
        change(to: "Headphones")
        waitForClaim()
        XCTAssertEqual(system.current, "DAC")

        // 沒有機會還原就結束，重開之後
        start(output: "DAC")
        routing.recover(fallback: "DAC")
        XCTAssertEqual(system.current, "Headphones")
        XCTAssertEqual(routing.userUID, "Headphones")
        XCTAssertNil(defaults.data(forKey: OutputRouting.recordKey))
    }

    func testRestartNeverLeavesTheOutputOnTheBridge() {
        start(output: bridge)
        XCTAssertNil(routing.userUID, "Bridge 不是使用者的選擇")
        system.devices.remove("DAC")
        routing.recover(fallback: "DAC")
        XCTAssertEqual(system.current, "Speakers")
    }

    func testNormalRestartChangesNothing() {
        play()
        stop()
        let changes = system.changes
        start(output: "Speakers")
        routing.recover(fallback: "DAC")
        XCTAssertEqual(system.changes, [])
        XCTAssertEqual(changes, ["DAC", "Speakers"])
    }
}

final class StrayStreamTests: XCTestCase {
    func testWarningNamesBothDevices() {
        var path = StreamPathStatus()
        XCTAssertNil(path.firstProblem(deviceName: "Speakers", sampling: .off))
        path.missedDevice = "Desk DAC"

        let problem = path.firstProblem(deviceName: "Speakers", sampling: .off)
        XCTAssertTrue(problem?.contains("Speakers") == true && problem?.contains("Desk DAC") == true)
        XCTAssertEqual(path.verdict(deviceName: "Speakers", sampling: .off), .processed)
    }
}
