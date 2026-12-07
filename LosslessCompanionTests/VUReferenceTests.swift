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
}
