//
//  SettingsDirectoryTests.swift
//  LosslessCompanionTests
//
//  設定目錄的搜尋，以及側欄選取底色的對比。查詢字串取自項目本身的文字，系統語言是哪一種都能跑
//

import XCTest
@testable import LosslessCompanion

final class SettingsDirectoryTests: XCTestCase {
    private func ids(_ query: String, hasOutputDevice: Bool = true) -> [String] {
        SettingsCatalog.search(query, hasOutputDevice: hasOutputDevice).map(\.id)
    }

    func testEveryCategoryHasEntriesAndIDsAreUnique() {
        let entries = SettingsCatalog.entries
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)
        for category in SettingsCategory.allCases {
            XCTAssertFalse(entries.filter { $0.category == category }.isEmpty, "\(category) has no settings")
        }
        for entry in entries {
            XCTAssertFalse(entry.title.isEmpty, entry.id)
            XCTAssertEqual(SettingsCatalog.entry(id: entry.id)?.category, entry.category)
        }
        XCTAssertEqual(entries.filter { $0.category == .shortcuts }.count, SettingsCatalog.shortcuts.count)
    }

    func testFindsTitlesDescriptionsAndOptionNames() throws {
        XCTAssertTrue(ids(SettingsItem.keepsRunning.title).contains(SettingsItem.keepsRunning.rawValue))

        // 只出現在說明裡的一段
        let detail = try XCTUnwrap(SettingsItem.verifiesStream.detail)
        let fragment = String(detail.suffix(8))
        XCTAssertFalse(SettingsItem.verifiesStream.title.contains(fragment))
        XCTAssertTrue(ids(fragment).contains(SettingsItem.verifiesStream.rawValue))

        // 選項名稱：主題的名字找得到「主題」
        XCTAssertTrue(ids(ColorTheme.harborDawn.title).contains(SettingsItem.theme.rawValue))
    }

    func testFindsShortcutsByTheirKeys() {
        let index = SettingsCatalog.shortcuts.firstIndex { String(localized: $0.keys) == "⌘L" }
        XCTAssertNotNil(index)
        XCTAssertEqual(ids("⌘L"), index.map { [SettingsCatalog.shortcutID($0)] })
    }

    func testMatchingIgnoresCaseAndNeedsEveryWord() {
        XCTAssertTrue(ids("hog").contains(SettingsItem.hogMode.rawValue))
        XCTAssertTrue(ids("HOG").contains(SettingsItem.hogMode.rawValue))
        XCTAssertEqual(ids("hog zzzzqq"), [])
        XCTAssertEqual(ids("   "), [])
        XCTAssertEqual(ids(""), [])
    }

    func testDeviceSettingsOnlyWithAnOutputDevice() {
        let lockIn = SettingsItem.lockIn
        XCTAssertTrue(ids(lockIn.title, hasOutputDevice: true).contains(lockIn.rawValue))
        XCTAssertFalse(ids(lockIn.title, hasOutputDevice: false).contains(lockIn.rawValue))
    }

    func testCategoryNameMatchesItsSettingsInDirectoryOrder() {
        let results = SettingsCatalog.search(SettingsCategory.appleMusic.title, hasOutputDevice: true)
        let appleMusic = results.filter { $0.category == .appleMusic }.map(\.id)
        XCTAssertEqual(appleMusic, [SettingsItem.sync, .musicPlayback, .autoplay, .hogMode, .verifiesStream].map(\.rawValue))
        let order = results.map { SettingsCategory.allCases.firstIndex(of: $0.category)! }
        XCTAssertEqual(order, order.sorted())
    }

    // MARK: - 選取底色

    private func luminance(_ hex: UInt32) -> Double {
        func channel(_ value: UInt32) -> Double {
            let c = Double(value) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(hex >> 16 & 0xFF) + 0.7152 * channel(hex >> 8 & 0xFF) + 0.0722 * channel(hex & 0xFF)
    }

    private func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let (l1, l2) = (luminance(a), luminance(b))
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    func testSelectedRowsAreReadableAndVisibleInEveryTheme() throws {
        for theme in ColorTheme.allCases where theme != .standard {
            for isDark in [false, true] {
                let palette = try XCTUnwrap(theme.palette(isDark: isDark))
                let name = "\(theme) \(isDark ? "dark" : "light")"
                XCTAssertGreaterThanOrEqual(contrast(palette.ink, palette.selection), 4.5, "\(name): text on selection")
                XCTAssertGreaterThanOrEqual(contrast(palette.selection, palette.sidebarTop), 1.1, "\(name): selection vs sidebar top")
                XCTAssertGreaterThanOrEqual(contrast(palette.selection, palette.sidebarBottom), 1.1, "\(name): selection vs sidebar bottom")
            }
        }
    }
}

final class OrganizeHistoryListTests: XCTestCase {
    private func records(_ count: Int) -> [OrganizeRecord] {
        (0..<count).map { OrganizeRecord(id: UUID(), date: Date(timeIntervalSince1970: Double($0) * 60), title: "Record \($0)", moves: [], tags: []) }
    }

    func testOnlyTheLatestSixShowAtFirst() {
        let history = Array(records(30).reversed())

        XCTAssertEqual(OrganizeHistoryList.visible(history, showsAll: false).map(\.title), (24...29).reversed().map { "Record \($0)" })
        XCTAssertEqual(OrganizeHistoryList.visible(history, showsAll: true), history)
    }

    func testNothingIsHiddenUpToSix() {
        for count in 0...6 {
            let history = records(count)
            XCTAssertEqual(OrganizeHistoryList.visible(history, showsAll: false), history)
        }
        XCTAssertEqual(OrganizeHistoryList.visible(records(7), showsAll: false).count, 6)
    }

    func testNewestRecordComesFirst() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let organizer = LibraryOrganizer(directory: directory)
        records(9).forEach { organizer.finish($0) }

        XCTAssertEqual(OrganizeHistoryList.visible(organizer.history, showsAll: false).first?.title, "Record 8")
        XCTAssertEqual(LibraryOrganizer(directory: directory).history.map(\.title), organizer.history.map(\.title))
    }
}
