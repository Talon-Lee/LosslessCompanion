//
//  AppleMusicTransportTests.swift
//  LosslessCompanionTests
//
//  等橋接開好的這段時間裡，後來的播放指令要取代先前的。
//

import XCTest
@testable import LosslessCompanion

final class AppleMusicTransportTests: XCTestCase {
    private var scripts: [String]!
    private var waiting: [() -> Void]!
    private var startsAtOnce: [Bool]!
    private var transport: AppleMusicTransport!

    override func setUp() {
        scripts = []
        waiting = []
        startsAtOnce = []
        transport = AppleMusicTransport(send: { [unowned self] script, completion in
            self.scripts.append(script)
            completion(.success(NSAppleEventDescriptor.null()))
        })
        transport.prepare = { [unowned self] startsAtOnce, start in
            self.startsAtOnce.append(startsAtOnce)
            self.waiting.append(start)
        }
    }

    private func bridgeIsReady() {
        let starts = waiting!
        waiting = []
        starts.forEach { $0() }
    }

    private func play(_ trackID: String, completion: @escaping (Error?) -> Void = { _ in }) {
        transport.play(StreamReference(playlistID: "AA", trackID: trackID), completion: completion)
    }

    func testResumeIsDroppedWhenAnotherTrackIsChosenWhileTheBridgeOpens() throws {
        transport.resume()
        play("4E")
        bridgeIsReady()

        XCTAssertEqual(scripts, [try MusicScripts.play(playlistID: "AA", trackID: "4E")])
    }

    /// 已經載入的歌一接到指令就出聲，橋接要先鎖定好；換別首時 Music 自己要載入，不用多等
    func testOnlyALoadedSongWaitsForTheLock() {
        play("4E")
        XCTAssertEqual(startsAtOnce, [true], "還不知道 Music 載入了哪一首")
        transport.playerChanged(["Player State": "Playing", "PersistentID": NSNumber(value: 0x4E)])
        play("000000000000004E")
        play("000000000000005F")
        transport.resume()
        XCTAssertEqual(startsAtOnce, [true, true, false, true])
        transport.playerChanged(["Player State": "Stopped"])
        play("000000000000004E")
        XCTAssertEqual(startsAtOnce.last, false)
    }

    func testStopWhileTheBridgeOpensDropsThePlay() {
        play("4E")
        transport.cancelPendingPlay()
        bridgeIsReady()
        transport.resume()
        transport.cancelPendingPlay()
        bridgeIsReady()

        XCTAssertEqual(scripts, [])
    }

    func testOnlyTheLastTrackChosenWhileTheBridgeOpensIsPlayed() throws {
        var finished = [String]()
        play("A1") { _ in finished.append("A1") }
        play("B1") { _ in finished.append("B1") }
        bridgeIsReady()

        XCTAssertEqual(scripts, [try MusicScripts.play(playlistID: "AA", trackID: "B1")])
        XCTAssertEqual(finished, ["B1"])
    }

    func testResumeAfterChoosingATrackDoesNotReplaceIt() throws {
        play("4E")
        transport.resume()
        bridgeIsReady()

        XCTAssertEqual(scripts, [try MusicScripts.play(playlistID: "AA", trackID: "4E"), MusicScripts.resume])
    }

    func testResumeAloneIsSentOnceTheBridgeIsReady() {
        transport.resume()
        XCTAssertTrue(scripts.isEmpty)

        bridgeIsReady()

        XCTAssertEqual(scripts, [MusicScripts.resume])
    }

    /// 跳之前就問的位置，答案一定是舊的
    func testAnswersAskedForBeforeASeekAreDropped() {
        var answers = [(Result<NSAppleEventDescriptor, MusicScriptError>, Date) -> Void]()
        transport = AppleMusicTransport(send: { [unowned self] script, _ in self.scripts.append(script) },
                                        ask: { answers.append($0) }, isMusicRunning: { true })
        var positions = [TimeInterval]()
        transport.onProgress = { position, _ in positions.append(position) }
        func answer(_ position: Double) {
            let list = NSAppleEventDescriptor.list()
            list.insert(NSAppleEventDescriptor(double: position), at: 1)
            list.insert(NSAppleEventDescriptor(string: "00000000000000AA"), at: 2)
            answers.removeFirst()(.success(list), Date())
        }
        transport.setPositionPolling(true)
        defer { transport.setPositionPolling(false) }
        // 沒帶歌曲的通知會馬上問一次
        transport.playerChanged(["Player State": "Playing"])
        transport.seek(to: 90)
        XCTAssertEqual(scripts, [MusicScripts.seek(to: 90)])
        transport.playerChanged(["Player State": "Playing"])
        answer(12)
        answer(90.2)
        XCTAssertEqual(positions, [90.2])
    }

    /// 漏掉通知而以為 Music 停著：位置在往前走就照樣送暫停；真的停著就不送
    func testPausingWorksWhenANotificationWasMissed() {
        var answers = [(Result<NSAppleEventDescriptor, MusicScriptError>, Date) -> Void](), pauses = 0
        transport = AppleMusicTransport(send: { _, _ in }, ask: { answers.append($0) }, isMusicRunning: { true },
                                        pauseMusic: { pauses += 1; return true })
        func answer(_ position: Double, ago: TimeInterval) {
            transport.playerChanged(["Player State": "Playing"])
            let list = NSAppleEventDescriptor.list()
            list.insert(NSAppleEventDescriptor(double: position), at: 1)
            list.insert(NSAppleEventDescriptor(string: "00000000000000AA"), at: 2)
            answers.removeFirst()(.success(list), Date().addingTimeInterval(-ago))
        }
        transport.setPositionPolling(true)
        defer { transport.setPositionPolling(false) }
        answer(12, ago: 1.5)
        answer(12, ago: 0.5)
        transport.playerChanged(["Player State": "Paused", "PersistentID": NSNumber(value: 0xAA)])
        transport.pauseIfPlaying {}
        XCTAssertEqual(pauses, 0)
        answer(13, ago: 0)
        transport.playerChanged(["Player State": "Paused", "PersistentID": NSNumber(value: 0xAA)])
        transport.pauseIfPlaying {}
        XCTAssertEqual(pauses, 1)
    }

    /// 問了 Music 在播什麼，答案回來之前又拖到別處：位置用拖到的地方
    func testASongReadBeforeASeekUsesTheNewPlace() {
        var replies = [(Result<NSAppleEventDescriptor, MusicScriptError>) -> Void]()
        transport = AppleMusicTransport(send: { replies.append($1) }, isMusicRunning: { true })
        var positions = [TimeInterval]()
        func answer(_ position: Double) {
            let list = NSAppleEventDescriptor.list()
            list.insert(NSAppleEventDescriptor(string: "00000000000000AA"), at: 1)
            for index in 2...4 { list.insert(NSAppleEventDescriptor(string: "a"), at: index) }
            list.insert(NSAppleEventDescriptor(double: 200), at: 5)
            list.insert(NSAppleEventDescriptor(double: position), at: 6)
            list.insert(NSAppleEventDescriptor(boolean: true), at: 7)
            replies.removeFirst()(.success(list))
        }
        transport.readCurrentTrack { positions.append($0?.position ?? -1) }
        transport.seek(to: 90)
        answer(6.7)
        replies.removeAll()
        transport.readCurrentTrack { positions.append($0?.position ?? -1) }
        answer(91)
        XCTAssertEqual(positions, [90, 91])
    }
}
