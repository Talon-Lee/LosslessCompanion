//
//  ProgressTests.swift
//  LosslessCompanionTests
//
//  歌曲長度與進度條。Music 有些歌（例如自己上傳、配對過的專輯）回報的長度是 0，
//  這時進度條沒有已播放的部分，也拖不動，右邊顯示 -0:00。
//

import AppKit
import SwiftUI
import XCTest
@testable import LosslessCompanion

final class ProgressTests: XCTestCase {
    private var local: FakeLocal!
    private var stream: FakeStream!
    private var timers: [TimeInterval]!
    private var player: PlaybackCoordinator!
    private var date: TestClock!

    private let rate = 44_100.0

    override func setUp() {
        local = FakeLocal()
        stream = FakeStream()
        timers = []
        let date = TestClock()
        self.date = date
        player = PlaybackCoordinator(local: local, stream: stream, deviceUID: { "DAC" }, now: { date.date },
                                     schedule: { [unowned self] delay, _ in self.timers.append(delay) })
    }

    private func format(seconds: Double) -> AudioSourceFormat {
        AudioSourceFormat(sampleRate: rate, bitsPerSample: 16, channels: 2, frameCount: Int64(seconds * rate))
    }

    /// Music 沒有回報長度、硬碟上有檔案的歌
    private func unreported(_ title: String = "勇敢的人", seconds: Double = 220, route: PlaybackRoute = .local) -> QueueItem {
        QueueItem(entry: makeEntry(title: title, seconds: 0), playlistID: "P", match: makeTrack(title: title, seconds: seconds), route: route)
    }

    private func play(_ items: [QueueItem], at index: Int = 0) {
        player.play(items: items, startIndex: index)
        local.finishPlay()
    }

    // MARK: 長度

    func testLocalFileGivesTheLengthMusicDoesNotReport() {
        play([unreported()])

        // 引擎回報之前就要對
        XCTAssertEqual(player.clock.duration, 220, accuracy: 0.01)
        XCTAssertEqual(player.currentItem?.duration ?? 0, 220, accuracy: 0.01)
    }

    func testLocalPlaybackUsesTheFilesLengthNotMusics() {
        let item = QueueItem(entry: makeEntry(title: "a", seconds: 200), playlistID: "P", match: makeTrack(title: "a", seconds: 202), route: .local)
        XCTAssertEqual(item.duration, 202, accuracy: 0.01)
    }

    func testStreamingKeepsMusicsLengthAndFallsBackToTheFile() {
        let known = QueueItem(entry: makeEntry(title: "a", seconds: 200), playlistID: "P", match: makeTrack(title: "a", seconds: 202), route: .appleMusic)
        XCTAssertEqual(known.duration, 200, accuracy: 0.01)
        XCTAssertEqual(unreported(route: .appleMusic).duration, 220, accuracy: 0.01)
        XCTAssertEqual(QueueItem(entry: makeEntry(title: "a", seconds: 0), playlistID: "P", match: nil, route: .appleMusic).duration, 0)
    }

    func testNextSongInTheSameRunHasItsLength() {
        play([localItem("a", seconds: 100), unreported()])
        local.onTrackStarted?(0, format(seconds: 100), .directInteger)
        local.onTrackStarted?(1, format(seconds: 220), .directInteger)

        XCTAssertEqual(player.currentIndex, 1)
        XCTAssertEqual(player.clock.duration, 220, accuracy: 0.01)
    }

    func testEngineCorrectsAnOutdatedLength() {
        play([localItem("a", seconds: 100)])
        local.onTrackStarted?(0, format(seconds: 131), .directInteger)
        XCTAssertEqual(player.clock.duration, 131, accuracy: 0.01)
    }

    func testPairingAQueuedSongTakesTheFilesLength() {
        let streamed = QueueItem(entry: makeEntry(title: "a", seconds: 0), playlistID: "P", match: nil, route: .appleMusic)
        let paired = QueueBuilder.rematched(streamed, match: makeTrack(title: "a", seconds: 220), isStreamable: true, preference: .preferLocal)
        XCTAssertEqual(paired.route, .local)
        XCTAssertEqual(paired.duration, 220, accuracy: 0.01)

        // 取消配對後回到 Music 的長度，不能留著檔案的
        let item = QueueItem(entry: makeEntry(title: "a", seconds: 200), playlistID: "P", match: makeTrack(title: "a", seconds: 207), route: .local)
        let unpaired = QueueBuilder.rematched(item, match: nil, isStreamable: true, preference: .preferLocal)
        XCTAssertEqual(unpaired.route, .appleMusic)
        XCTAssertEqual(unpaired.duration, 200, accuracy: 0.01)
    }

    func testFallingBackToStreamingKeepsALength() {
        player.play(items: [unreported()], startIndex: 0)
        local.finishPlay(BitPerfectError.deviceNotFound)

        XCTAssertEqual(player.currentItem?.route, .appleMusic)
        XCTAssertEqual(player.clock.duration, 220, accuracy: 0.01)
    }

    // MARK: 跳到別的位置

    func testSeekingWorksWhenMusicReportsNoLength() {
        play([unreported()])
        local.onTrackStarted?(0, format(seconds: 220), .directInteger)
        player.seek(to: 100)

        XCTAssertEqual(local.seeks, [Int64(100 * rate)])
        XCTAssertEqual(player.clock.elapsed, 100, accuracy: 0.01)
    }

    func testSeekingAnUnknownLengthDoesNotJumpToTheStart() {
        play([QueueItem(entry: makeEntry(title: "a", seconds: 0), playlistID: "P", match: nil, route: .appleMusic)])
        stream.finishPlay()
        player.seek(to: 50)

        XCTAssertEqual(stream.seeks, [50])
        XCTAssertEqual(player.clock.elapsed, 50, accuracy: 0.01)
    }

    func testSeekStaysInsideTheSong() {
        play([localItem("a", seconds: 100)])
        local.onTrackStarted?(0, format(seconds: 100), .directInteger)
        player.seek(to: 500)
        player.seek(to: -5)

        XCTAssertEqual(local.seeks, [Int64(100 * rate) - 1, 0])
    }

    /// 什麼時候換歌仍由 Music 決定：它的版本可能和硬碟上的檔案不一樣長
    func testTheFilesLengthDoesNotEndAStreamedSong() {
        play([unreported(route: .appleMusic), localItem("b")])
        stream.finishPlay()
        date.advance(10)
        timers = []
        stream.onProgress?(219, nil)
        XCTAssertEqual(player.clock.duration, 220, accuracy: 0.01)
        XCTAssertEqual(timers.count, 0)

        // Music 自己播到下一首時，佇列跟著往下，不當成使用者換歌
        stream.onProgress?(3, "FFFFFFFFFFFFFFFF")
        XCTAssertEqual(player.currentIndex, 1)
    }

    // MARK: 播放次數

    func testPlayIsNotCountedBeforeHalfTheSong() {
        var counted = 0
        player.onLocalPlayCounted = { _ in counted += 1 }
        play([unreported(seconds: 100)])
        local.onTrackStarted?(0, format(seconds: 100), .directInteger)
        for second in 0...49 { local.onPosition?(0, Int64(Double(second) * rate)) }
        XCTAssertEqual(counted, 0)
        for second in 50...55 { local.onPosition?(0, Int64(Double(second) * rate)) }
        XCTAssertEqual(counted, 1)
    }

    // MARK: 顯示

    func testRemainingTimeIsNotFakedWhenTheLengthIsUnknown() {
        XCTAssertEqual(Format.remaining(after: 99, of: 0), "--:--")
        XCTAssertEqual(Format.remaining(after: 99, of: 220), "-2:01")
        XCTAssertEqual(Format.remaining(after: 230, of: 220), "-0:00")
    }

    // MARK: 真的拖曳

    /// 按下、拖曳、放開都是真的滑鼠事件，經過 App 與視窗送到進度條
    private func drag(_ item: QueueItem, from start: CGFloat, to end: CGFloat, dropping: CGFloat = 0, escapes: Bool = false) -> (seeks: [Int64], elapsed: TimeInterval, moved: Bool) {
        play([item])
        local.onTrackStarted?(0, item.local.map(\.format) ?? format(seconds: 0), .directInteger)
        let view = Scrubber(preview: .constant(nil)).frame(width: 200, height: 40)
            .environmentObject(player.clock).environmentObject(player!).environmentObject(AppSettings.shared)
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 200, height: 40), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.contentView = FirstMouseHost(rootView: view)
        window.setFrame(NSRect(x: 200, y: 200, width: 200, height: 40), display: true)
        window.orderBack(nil)
        defer { window.close() }
        pump(0.2)
        let origin = window.frame.origin
        func send(_ kind: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
            guard let event = NSEvent.mouseEvent(with: kind, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            NSApp.postEvent(event, atStart: false)
            pump(0.03)
        }
        send(.leftMouseDown, start, 20)
        for step in 1...8 { send(.leftMouseDragged, start + (end - start) * CGFloat(step) / 8, 20 - dropping * CGFloat(step) / 8) }
        XCTAssertEqual(local.seeks, [], "放開之前不跳")
        if escapes {
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                       isARepeat: false, keyCode: 53)
            key.map { NSApp.postEvent($0, atStart: false) }
            pump(0.03)
            send(.leftMouseDragged, end - 10, 20)
        }
        send(.leftMouseUp, end, 20 - dropping)
        pump(0.1)
        return (local.seeks, player.clock.elapsed, window.frame.origin != origin)
    }

    private func pump(_ seconds: TimeInterval) {
        let end = Date(timeIntervalSinceNow: seconds)
        while Date() < end {
            if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.005), inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
        }
    }

    func testDraggingSeeksOnceWhereItIsReleased() {
        let result = drag(localItem("a", seconds: 200), from: 50, to: 150)
        XCTAssertEqual(result.seeks, [Int64(150 * rate)])
        XCTAssertEqual(result.elapsed, 150, accuracy: 0.01)
        XCTAssertFalse(result.moved)
    }

    func testDraggingWorksWhenMusicReportsNoLength() {
        let result = drag(unreported(seconds: 200), from: 50, to: 150)
        XCTAssertEqual(result.seeks, [Int64(150 * rate)])
        XCTAssertEqual(result.elapsed, 150, accuracy: 0.01)
    }

    func testEscapeCancelsTheDrag() {
        let result = drag(localItem("a", seconds: 200), from: 50, to: 150, escapes: true)
        XCTAssertEqual(result.seeks, [])
        XCTAssertEqual(result.elapsed, 0, accuracy: 0.01)
    }

    /// 指標離開進度條、超過頭尾都還跟著
    func testDraggingKeepsGoingOutsideTheBar() {
        XCTAssertEqual(drag(localItem("a", seconds: 200), from: 100, to: -80, dropping: 300).seeks, [0])
    }
}

/// 測試時 App 不一定在前景，第一下就要收到
private final class FirstMouseHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
