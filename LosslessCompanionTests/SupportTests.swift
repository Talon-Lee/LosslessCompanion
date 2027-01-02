//
//  SupportTests.swift
//  LosslessCompanionTests
//
//  設定 › 支援：每一題都有兩種語言的內容、用日常的詞找得到，回報的文字只有列出的那幾項
//

import XCTest
@testable import LosslessCompanion

final class SupportTests: XCTestCase {
    private func found(_ query: String) -> Set<String> {
        Set(SettingsCatalog.search(query, hasOutputDevice: true).map(\.id))
    }

    func testEveryTopicHasStepsAReasonAndAnEntry() {
        for topic in SupportTopic.allCases {
            XCTAssertTrue((2...4).contains(topic.steps.count), topic.rawValue)
            XCTAssertFalse(topic.reason.isEmpty, topic.rawValue)
            XCTAssertEqual(SettingsCatalog.entry(id: topic.id)?.title, topic.title)
            XCTAssertEqual(SettingsCatalog.entry(id: topic.id)?.category, .support)
        }
        XCTAssertEqual(SettingsCatalog.entries.filter { $0.category == .support }.map(\.id), SupportTopic.allCases.map(\.id))
        XCTAssertEqual(SupportGroup.allCases.flatMap(\.topics), SupportTopic.allCases, "目錄的順序要和畫面相同")
        XCTAssertEqual(SettingsCategory.allCases.suffix(2), [.support, .about])
    }

    /// 英文介面不能露出中文。原始字串是中文，所以中文介面一定有內容
    func testEveryTextIsTranslated() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "en", ofType: "lproj"))
        let english = try XCTUnwrap(Bundle(path: path))
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("LosslessCompanion/UI/SupportTopics.swift"), encoding: .utf8)
        let keys = source.matches(of: /String\(localized: "([^"]+)"\)/).map { String($0.1) }
        XCTAssertGreaterThan(keys.count, SupportTopic.allCases.count * 4)
        for key in keys + [StreamSilence.permission.title] where key.unicodeScalars.contains(where: { $0.value >= 0x4E00 }) {
            let text = english.localizedString(forKey: key, value: "", table: nil)
            XCTAssertFalse(text.isEmpty, key)
            XCTAssertNil(text.unicodeScalars.first { (0x4E00...0x9FFF).contains($0.value) }, key)
        }
    }

    func testOrdinaryWordsFindTheTopics() {
        let isChinese = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true
        let words: [(String, SupportTopic)] = [
            ("VU", .vuMeter), ("bridge", .bridgeFailed), ("bridge", .hogDisabled), ("dac", .deviceHeld), ("airplay", .vuMeter),
            (isChinese ? "麥克風" : "microphone", .bridgeFailed), (isChinese ? "簽章" : "signature", .permissionLost),
            (isChinese ? "播放列表" : "playlists", .playlists), (isChinese ? "掃描" : "scanning", .scanning),
            (isChinese ? "喇叭" : "speakers", .wrongDevice), (isChinese ? "其他 App" : "other apps", .otherApps),
            (isChinese ? "開頭" : "start", .startCut), (isChinese ? "取樣率" : "sample rate", .formatDiffers),
            (isChinese ? "波形" : "waveform", .streamWaveform), (isChinese ? "回報" : "report", .report),
        ]
        for (word, topic) in words { XCTAssertTrue(found(word).contains(topic.id), "\(word) → \(topic)") }
        XCTAssertEqual(Set(words.map(\.1)), Set(SupportTopic.allCases), "每一題都要試過一個詞")
    }

    /// VU 錶旁邊的說明和支援頁是同一份文字、同一個系統設定頁
    func testTheMeterMessageIsWrittenOnce() {
        XCTAssertEqual(SupportTopic.vuMeter.steps.first, StreamSilence.permission.advice)
        XCTAssertEqual(SupportTopic.vuMeter.systemSettings, StreamSilence.permission.settingsURL)
    }

    // MARK: - 回報

    private func device(_ transport: String, isPhysical: Bool) -> StreamDeviceState {
        StreamDeviceState(sampleRate: 96000, bitDepth: 24, isInteger: true, isPhysical: isPhysical, transport: transport, volume: 1)
    }

    func testTheReportNamesOnlyWiredDevices() {
        XCTAssertEqual(SupportReport.output(name: "USB DAC", device: device("USB", isPhysical: true), people: ["Sample Person"]), "USB DAC · USB")
        XCTAssertEqual(SupportReport.output(name: "Sample Person’s Headphones", device: device("Bluetooth", isPhysical: false), people: []), "Bluetooth")
        XCTAssertEqual(SupportReport.output(name: "sample person's DAC", device: device("USB", isPhysical: true), people: ["Sample Person", ""]), "USB")
        XCTAssertFalse(SupportReport.output(name: "Gone", device: nil).contains("Gone"))
    }

    /// 真的收集一次：只有這 11 行，而且認不出是誰
    @MainActor
    func testTheReportHoldsNothingPersonal() {
        let model = AppModel.shared
        let report = SupportReport(model: model, settings: model.settings, hasLocalTracks: true)
        XCTAssertEqual(report.text.split(separator: "\n").count, 11)
        XCTAssertEqual(report.rows.map(\.title).prefix(4), ["LosslessCompanion", "macOS", report.rows[2].title, "Bridge"])
        XCTAssertFalse(report.app.isEmpty)
        XCTAssertFalse(report.chip.isEmpty)
        for secret in [NSUserName(), NSFullUserName(), NSHomeDirectory(), ProcessInfo.processInfo.hostName, "/Users", "@"] where !secret.isEmpty {
            XCTAssertFalse(report.text.localizedCaseInsensitiveContains(secret))
        }
        for folder in model.library.folders { XCTAssertFalse(report.text.contains(folder)) }
    }
}
