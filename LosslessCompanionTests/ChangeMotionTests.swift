//
//  ChangeMotionTests.swift
//  LosslessCompanionTests
//
//  內容改變時的動畫：什麼時候要動、什麼時候直接換、數字怎麼合併。畫面本身用 watch 逐格看。
//

import SwiftUI
import XCTest
@testable import LosslessCompanion

@MainActor
final class ChangeMotionTests: XCTestCase {
    // MARK: - 播放中的長條

    func testPlayingBarsLoopWithoutASeamAndStayInside() {
        for index in PlayingBars.waves.indices {
            XCTAssertEqual(PlayingBars.height(of: index, at: 0), PlayingBars.height(of: index, at: PlayingBars.period), accuracy: 0.001)
            let step = 1.0 / 60
            XCTAssertEqual(PlayingBars.height(of: index, at: step) - PlayingBars.height(of: index, at: 0),
                           PlayingBars.height(of: index, at: PlayingBars.period + step) - PlayingBars.height(of: index, at: PlayingBars.period), accuracy: 0.001)
            let heights = stride(from: 0, to: PlayingBars.period, by: 0.05).map { PlayingBars.height(of: index, at: $0) }
            XCTAssertGreaterThanOrEqual(heights.min()!, PlayingBars.restingHeight - 0.001)
            XCTAssertLessThanOrEqual(heights.max()!, PlayingBars.maxHeight + 0.001)
            XCTAssertGreaterThan(heights.max()! - heights.min()!, 6, "看得出在動")
        }
    }

    // MARK: - 側欄

    /// 側欄收起時播放列讓開視窗按鈕；側欄進來的途中，這一欄超出視窗的部分不排內容
    func testTheDetailColumnMakesRoomForTheWindowButtonsAndStaysInTheWindow() {
        let edges = DetailEdges()
        edges.windowWidth = 1180
        edges.frame = 236...1180
        XCTAssertEqual(edges.buttonsInset, 0)
        XCTAssertEqual(edges.overflow, 0)
        edges.frame = 0...1180
        XCTAssertEqual(edges.buttonsInset, 130)
        edges.frame = 100...1280
        XCTAssertEqual(edges.buttonsInset, 30)
        XCTAssertEqual(edges.overflow, 100)
    }
}
