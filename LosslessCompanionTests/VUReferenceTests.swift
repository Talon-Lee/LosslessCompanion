//
//  VUReferenceTests.swift
//  LosslessCompanionTests
//

import XCTest
@testable import LosslessCompanion

final class VUReferenceTests: XCTestCase {
    func testStoredValueRoundTrips() {
        for choice in VUReference.allChoices {
            XCTAssertEqual(VUReference(storedValue: choice.storedValue), choice)
        }
    }

    func testMissingOrUnknownValueFallsBackToPerSong() {
        XCTAssertEqual(VUReference(storedValue: nil), .perSong)
        XCTAssertEqual(VUReference(storedValue: -17), .perSong)
    }

    func testFaceLabelOnlyForFixedReference() {
        XCTAssertNil(VUReference.perSong.faceLabel)
        XCTAssertEqual(VUReference.fixed(dBFS: -18).faceLabel, "−18 dBFS")
    }

    func testFixedReferenceIgnoresSongCalibration() {
        // -18 dBFS 的正弦波 RMS 在固定 -18 基準下就是 0 VU
        let rms = powf(10, -18 / 20)
        XCTAssertEqual(VUScale.vu(fromLinear: rms, zeroVU: -18), 0, accuracy: 0.001)
    }

    // MARK: - 換歌

    /// 兩首的 0 VU 差 6 dB：指針在錶面上的位置接得起來，之後才照新歌走
    func testTheNeedleStaysWhereItIsWhenTheNextSongHasAnotherZero() {
        let needles = VUBallistics(), now = Date()
        needles.calibrate(to: -14, song: "first")
        let before = needles.step(to: (0.2, 0.1), at: now)
        needles.calibrate(to: -8, song: "second")
        let after = needles.step(to: (0, 0), at: now)
        XCTAssertEqual(VUScale.vu(fromLinear: after.left, zeroVU: -8), VUScale.vu(fromLinear: before.left, zeroVU: -14), accuracy: 0.001)
        XCTAssertEqual(VUScale.vu(fromLinear: after.right, zeroVU: -8), VUScale.vu(fromLinear: before.right, zeroVU: -14), accuracy: 0.001)
    }

    /// Apple Music 的基準邊播邊估，一直在變，指針的模型不能跟著改
    func testTheNeedleIsNotRescaledWithinOneSong() {
        let needles = VUBallistics(), now = Date()
        needles.calibrate(to: -14, song: VUSource.live.song)
        _ = needles.step(to: (0.2, 0.1), at: now)
        needles.calibrate(to: -8, song: VUSource.live.song)
        XCTAssertEqual(needles.step(to: (0.2, 0.1), at: now).left, 0.2, accuracy: 0.0001)
        XCTAssertEqual(needles.zeroVU, -8)
    }

    /// 等下一首的資料時落到底，不是跳到底
    func testTheNeedleFallsToRestWhileWaiting() {
        let needles = VUBallistics(), now = Date()
        needles.calibrate(to: -14, song: "first")
        _ = needles.step(to: (0.2, 0.2), at: now)
        needles.calibrate(to: -14, song: VUSource.waiting.song)
        XCTAssertGreaterThan(needles.step(to: (0, 0), at: now.addingTimeInterval(1.0 / 60)).left, 0.19)
        for frame in 2...60 { _ = needles.step(to: (0, 0), at: now.addingTimeInterval(Double(frame) / 60)) }
        XCTAssertTrue(needles.isAtRest)
    }
}
