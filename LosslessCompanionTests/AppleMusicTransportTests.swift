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
    private var transport: AppleMusicTransport!

    override func setUp() {
        scripts = []
        waiting = []
        transport = AppleMusicTransport(send: { [unowned self] script, completion in
            self.scripts.append(script)
            completion(.success(NSAppleEventDescriptor.null()))
        })
        transport.prepare = { [unowned self] start in self.waiting.append(start) }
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
}
