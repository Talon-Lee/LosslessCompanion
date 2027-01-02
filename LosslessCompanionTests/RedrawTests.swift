//
//  RedrawTests.swift
//  LosslessCompanionTests
//
//  播放中一直在變的東西，不能讓整頁跟著重算
//

import Combine
import SwiftUI
import XCTest
@testable import LosslessCompanion

final class RedrawTests: XCTestCase {
    // MARK: - 橋接與訊號路徑的回報

    /// 橋接每半秒回報一次。AppModel 發布的話，正在看的整頁都會重算
    func testBridgeReportsDoNotPublishTheWholeModel() {
        let model = AppModel.shared
        model.bridgeReported(StreamBridgeStatus(sampleRate: 96000, sourceBits: 24))
        defer { model.bridgeReported(nil) }
        var pages = 0, details = 0
        let tokens = [model.objectWillChange.sink { pages += 1 }, model.stream.objectWillChange.sink { details += 1 }]
        for step in 1...4 { model.bridgeReported(StreamBridgeStatus(sampleRate: 96000, sourceBits: 24, phaseError: Double(step) / 10)) }
        XCTAssertEqual(pages, 0)
        XCTAssertEqual(details, 4)
        XCTAssertEqual(model.bridgeStatus?.phaseError, 0.4)
        withExtendedLifetime(tokens) {}
    }

    func testTheSameBridgeReportPublishesNothing() {
        let model = AppModel.shared, status = StreamBridgeStatus(sampleRate: 44100, sourceBits: 16)
        model.bridgeReported(status)
        defer { model.bridgeReported(nil) }
        var details = 0
        let token = model.stream.objectWillChange.sink { details += 1 }
        model.bridgeReported(status)
        XCTAssertEqual(details, 0)
        withExtendedLifetime(token) {}
    }

    // MARK: - VU 錶的指針

    private func needleTip(of vu: Float) -> CGPoint {
        let angle = VUDial.needleAngle(forVU: vu)
        let reach = VUDial.radius(height: StereoVUMeter.faceSize.height, scale: 1) + VUDial.needleOvershoot
        return CGPoint(x: sin(angle) * reach, y: cos(angle) * reach)
    }

    func testTheNeedleStopsAtBothEnds() {
        XCTAssertEqual(VUDial.needleAngle(forVU: -.infinity) * 180 / .pi, -40, accuracy: 0.001)
        XCTAssertEqual(VUDial.needleAngle(forVU: 3) * 180 / .pi, 40, accuracy: 0.001)
        XCTAssertEqual(VUDial.needleAngle(forVU: 20) * 180 / .pi, 42.4, accuracy: 0.001)
    }

    /// 裁切的框是矩形：指針從頭到尾都碰不到錶面的上緣與左右兩邊，只會穿過下緣
    func testTheNeedleOnlyCrossesTheBottomEdge() {
        let face = StereoVUMeter.faceSize
        for vu in stride(from: Float(-40), through: 20, by: 0.5) {
            let tip = needleTip(of: vu)
            XCTAssertLessThan(abs(tip.x) + VUDial.needleWidth, face.width / 2)
            XCTAssertLessThan(tip.y + VUDial.needleWidth, face.height + VUDial.pivotDepth)
        }
    }

    func testPlayingKeepsTheNeedlesGoingAndPausingLetsThemRest() {
        let movement = VUMovement(), start = Date()
        movement.source = .waiting
        XCTAssertTrue(movement.isAtRest)
        movement.report(elapsed: 10, duration: 200, isPlaying: true, at: start)
        XCTAssertFalse(movement.isAtRest)
        movement.report(elapsed: 10.5, duration: 200, isPlaying: false, at: start)
        XCTAssertTrue(movement.isAtRest)
    }

    /// 暫停後指針自己落回原位，落到底才停止計算
    func testTheNeedlesFallBeforeTheyStop() {
        let movement = VUMovement(), start = Date()
        movement.source = .live
        LiveLevelMeter.accumulator.reset()
        LiveLevelMeter.accumulator.record(left: 0.04 * 512, right: 0.02 * 512, frames: 512)
        defer { LiveLevelMeter.accumulator.reset() }
        movement.report(elapsed: 10, duration: 200, isPlaying: true, at: start)
        let playing = movement.angles(at: start)
        XCTAssertGreaterThan(playing.left, playing.right)
        movement.report(elapsed: 10, duration: 200, isPlaying: false, at: start)
        XCTAssertFalse(movement.isAtRest)
        var frames = 0, last = playing.left
        while !movement.isAtRest, frames < 300 {
            frames += 1
            last = movement.angles(at: start.addingTimeInterval(Double(frames) / 60)).left
        }
        XCTAssertEqual(last, VUDial.angle(fraction: 0), accuracy: 0.001)
        XCTAssertLessThan(frames, 120, "指針落回原位後要停下來")
        XCTAssertGreaterThan(frames, 10)
    }

    // MARK: - 波形

    /// 和逐根比較中心位置的結果相同
    func testPlayedBarsMatchTheirCentres() {
        for count in [1, 7, 133] {
            for step in 0...997 {
                let fraction = Double(step) / 997
                let expected = (0..<count).filter { (Double($0) + 0.5) / Double(count) <= fraction }.count
                XCTAssertEqual(Waveform.played(fraction: fraction, count: count), expected, "\(count) \(fraction)")
            }
        }
        XCTAssertEqual(Waveform.played(fraction: -1, count: 10), 0)
        XCTAssertEqual(Waveform.played(fraction: 2, count: 10), 10)
    }

    /// 一根長條要播一兩秒，不必每秒看三十次；很短的歌也不超過每秒三十次
    func testTheWaveformIsNotCheckedMoreOftenThanItChanges() {
        XCTAssertEqual(Waveform.interval(width: 300, duration: 240, scale: 2, isActive: false), 0.6, accuracy: 0.001)
        XCTAssertEqual(Waveform.interval(width: 300, duration: 240, scale: 2, isActive: true), 0.1, accuracy: 0.001)
        XCTAssertEqual(Waveform.interval(width: 900, duration: 2, scale: 2, isActive: true), 1.0 / 30, accuracy: 0.001)
        XCTAssertEqual(Waveform.interval(width: 300, duration: 0, scale: 2, isActive: false), 1)
    }

    func testTheWaveformRedrawsOnlyWhenABarChanges() {
        func wave(_ fraction: Double) -> Waveform {
            Waveform(id: id, bars: bars, played: Waveform.played(fraction: fraction, count: bars.count), playhead: nil, scale: 2, ink: .black)
        }
        let id = UUID(), bars = [Float](repeating: 0.5, count: 100)
        XCTAssertEqual(wave(0.500), wave(0.504))
        XCTAssertNotEqual(wave(0.500), wave(0.516))
    }

    /// 串流邊聽邊記，長條數不變、內容會變
    func testTheWaveformRedrawsWhenABarsContentChanges() {
        let id = UUID(), unknown = LoudnessProfile.unknownBar
        func wave(_ bars: [Float]) -> Waveform { Waveform(id: id, bars: bars, played: 0, playhead: nil, scale: 2, ink: .black) }
        XCTAssertEqual(wave([0.5, unknown]), wave([0.5, unknown]))
        XCTAssertNotEqual(wave([0.5, 0.5]), wave([0.5, 0.6]))
        XCTAssertNotEqual(wave([0.5, unknown]), wave([0.5, 0.04]))
    }

    @MainActor
    func testUnheardStretchesAreDrawnAsAThinLine() throws {
        // 100 根、寬 300：前 40 根聽過，後面沒聽過；播到第 60 根
        let bars = (0..<100).map { $0 < 40 ? Float(0.8) : LoudnessProfile.unknownBar }
        let wave = Waveform(id: UUID(), bars: bars, played: 60, playhead: nil, scale: 2, ink: .black).frame(width: 300, height: 14)
        let renderer = ImageRenderer(content: wave)
        renderer.scale = 2
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        /// x 這一欄畫了幾個像素高、最深多深
        func column(_ x: CGFloat) -> (height: Int, alpha: CGFloat) {
            let alphas = (0..<bitmap.pixelsHigh).map { bitmap.colorAt(x: Int(x * 2), y: $0)?.alphaComponent ?? 0 }
            return (alphas.filter { $0 > 0.01 }.count, alphas.max() ?? 0)
        }
        let heard = column(16), playedLine = column(150), unplayedLine = column(250)
        XCTAssertEqual(unplayedLine.height, 6, "細線是 3 pt")
        XCTAssertEqual(playedLine.height, 6)
        XCTAssertGreaterThan(heard.height, 16)
        XCTAssertEqual(unplayedLine.alpha, 0.14, accuracy: 0.02)
        XCTAssertGreaterThan(playedLine.alpha, 0.7)
        // 長條之間有縫，沒聽過的段落是連著的
        XCTAssertTrue((120..<140).allSatisfy { column(CGFloat($0) + 0.5).height == 6 })
    }

    /// 只有一根沒聽過的長條比細線的圓角還窄，播到哪裡、有沒有懸停都要畫得出來
    @MainActor
    func testSingleUnheardBarsAreDrawnAtEveryPosition() throws {
        let bars = (0..<20).map { $0.isMultiple(of: 2) ? Float(0.8) : LoudnessProfile.unknownBar }
        for (played, playhead) in (0...20).flatMap({ [($0, nil), ($0, CGFloat($0) * 3)] as [(Int, CGFloat?)] }) {
            let wave = Waveform(id: UUID(), bars: bars, played: played, playhead: playhead, scale: 2, ink: .black).frame(width: 60, height: 14)
            let renderer = ImageRenderer(content: wave)
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            // 第 11 根（x 33–36 的中間）
            let alpha = bitmap.colorAt(x: 69, y: bitmap.pixelsHigh / 2)?.alphaComponent ?? 0
            XCTAssertGreaterThan(alpha, played > 11 ? 0.7 : 0.1, "\(played)")
        }
    }

    // MARK: - 對 Music 的查詢

    /// 重複使用編譯好的腳本，每一次都要重新執行，不能拿到舊的結果
    func testPolledScriptsRunEveryTime() {
        let runner = MusicScriptRunner()
        let source = "property n : 0\nset n to n + 1\nreturn n"
        var values = [Int32]()
        for _ in 0..<3 {
            let done = expectation(description: "poll")
            runner.poll(source) { result in
                if case .success(let value) = result { values.append(value.int32Value) }
                done.fulfill()
            }
            wait(for: [done], timeout: 10)
        }
        XCTAssertEqual(values, [1, 2, 3])
    }

    /// 失敗的要丟掉重新編譯：Music 重開之後，舊的可能還指著已經結束的那一個
    func testAFailedPollStartsAfresh() {
        let runner = MusicScriptRunner()
        let source = "property n : 0\nset n to n + 1\nif n is 2 then error \"gone\" number -609\nreturn n"
        var results = [String]()
        for _ in 0..<3 {
            let done = expectation(description: "poll")
            runner.poll(source) { result in
                switch result {
                case .success(let value): results.append("\(value.int32Value)")
                case .failure(let error): results.append("\(error)")
                }
                done.fulfill()
            }
            wait(for: [done], timeout: 10)
        }
        XCTAssertEqual(results, ["1", "notRunning", "1"])
    }
}
