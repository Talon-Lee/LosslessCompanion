//
//  UpdateFeedTests.swift
//  LosslessCompanionTests
//
//  版本號比較、從 release 清單挑更新版本、release 內文整理。
//

import SwiftUI
import XCTest
@testable import LosslessCompanion

private let repo = "https://github.com/Talon-Lee/LosslessCompanion"
private let installerMark = "<!-- lc:needs-installer -->"

private func asset(_ version: String, name: String? = nil, state: String? = "uploaded", size: Int = 1_000,
                   digest: String? = nil, url: String? = nil) -> [String: Any] {
    let file = name ?? "LosslessCompanion-\(version).dmg"
    var json: [String: Any] = ["name": file, "size": size,
                               "browser_download_url": url ?? "\(repo)/releases/download/mac-v\(version)/\(file)"]
    if let state { json["state"] = state }
    if let digest { json["digest"] = digest }
    return json
}

private func ghRelease(_ version: String, tag: String? = nil, body: String? = "notes", draft: Bool = false, prerelease: Bool = false,
                     page: String? = nil, assets: [[String: Any]]? = nil) -> [String: Any] {
    var json: [String: Any] = ["tag_name": tag ?? "mac-v\(version)", "html_url": page ?? "\(repo)/releases/tag/mac-v\(version)",
                               "draft": draft, "prerelease": prerelease, "assets": assets ?? [asset(version)]]
    json["body"] = body ?? NSNull()
    return json
}

private func decode(_ releases: [[String: Any]]) throws -> [GitHubRelease] {
    try JSONDecoder().decode([GitHubRelease].self, from: JSONSerialization.data(withJSONObject: releases))
}

private func latest(_ releases: [[String: Any]], after current: String = "0.3") throws -> AvailableUpdate? {
    UpdateFeed.latest(in: try decode(releases), after: AppVersion(current)!)
}

final class UpdateFeedTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - AppVersion

    private func v(_ text: String) -> AppVersion { AppVersion(text)! }

    func testVersionOrderingAndEquality() {
        XCTAssertGreaterThan(v("0.10"), v("0.9"))
        XCTAssertGreaterThan(v("0.3.1"), v("0.3"))
        XCTAssertEqual(v("1.0"), v("1.0.0"))
        XCTAssertEqual(v("1.0").hashValue, v("1.0.0").hashValue)
        XCTAssertEqual(Set([v("1"), v("1.0"), v("1.0.0.0")]).count, 1)
        XCTAssertEqual(v("1.0.0").description, "1.0.0")
    }

    func testVersionRejectsOtherText() {
        for text in ["", "0.4-beta", "v0.4", "1..2", ".5", "1.", "１.２", "-1", "1.2.3.4.5", "1234567890", " 1.0", "+1"] {
            XCTAssertNil(AppVersion(text), "「\(text)」不該是版本號")
        }
        XCTAssertNotNil(AppVersion("1.2.3.4"))
        XCTAssertNotNil(AppVersion("123456789"))
    }

    func testVersionCodable() throws {
        let data = try JSONEncoder().encode([v("1.0.0")])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "[\"1.0.0\"]")
        XCTAssertEqual(try JSONDecoder().decode([AppVersion].self, from: data).first?.description, "1.0.0")
        XCTAssertThrowsError(try JSONDecoder().decode([AppVersion].self, from: Data("[\"abc\"]".utf8)))
    }

    // MARK: - 挑版本

    func testPicksHighestNotFirst() throws {
        XCTAssertEqual(try latest([ghRelease("0.4"), ghRelease("0.6"), ghRelease("0.5")])?.version.description, "0.6")
        XCTAssertEqual(try latest([ghRelease("0.9"), ghRelease("0.10")])?.version.description, "0.10")
    }

    func testIgnoresOtherReleases() throws {
        let releases = [ghRelease("0.9", tag: "windows-v0.9"), ghRelease("0.8", draft: true), ghRelease("0.7", prerelease: true),
                        ghRelease("0.5", tag: "mac-v0.5-beta"), ghRelease("0.9", tag: "v0.9"), ghRelease("0.4")]
        XCTAssertEqual(try latest(releases)?.version.description, "0.4")
    }

    func testNothingNewer() throws {
        XCTAssertNil(try latest([ghRelease("0.3"), ghRelease("0.2"), ghRelease("0.3.0")]))
        XCTAssertNil(try latest([]))
    }

    func testFallsBackPastUnusableAssets() throws {
        let bad: [(String, [[String: Any]])] = [
            ("沒有檔案", []),
            ("starter", [asset("0.5", state: "starter")]),
            ("open", [asset("0.5", state: "open")]),
            ("大小 0", [asset("0.5", size: 0)]),
            ("別的名稱", [asset("0.5", name: "Other-0.5.dmg")]),
        ]
        for (label, assets) in bad {
            XCTAssertEqual(try latest([ghRelease("0.5", assets: assets), ghRelease("0.4")])?.version.description, "0.4", label)
            XCTAssertNil(try latest([ghRelease("0.5", assets: assets)]), label)
        }
    }

    func testAssetWithoutStateOrDigest() throws {
        let update = try XCTUnwrap(latest([ghRelease("0.4", body: nil, assets: [asset("0.4", state: nil)])]))
        XCTAssertNil(update.sha256)
        XCTAssertEqual(update.notes, "")
        XCTAssertEqual(update.size, 1_000)
        XCTAssertEqual(update.downloadURL.absoluteString, "\(repo)/releases/download/mac-v0.4/LosslessCompanion-0.4.dmg")
        XCTAssertEqual(update.pageURL.absoluteString, "\(repo)/releases/tag/mac-v0.4")
        XCTAssertFalse(update.needsInstaller)
    }

    func testDigest() throws {
        func sha(_ digest: String) throws -> String? {
            try XCTUnwrap(latest([ghRelease("0.4", assets: [asset("0.4", digest: digest)])])).sha256
        }
        let hex = String(repeating: "AB12", count: 16)
        XCTAssertEqual(try sha("sha256:\(hex)"), hex.lowercased())
        XCTAssertNil(try sha("md5:\(String(repeating: "a", count: 32))"))
        XCTAssertNil(try sha("sha256:\(hex.dropLast())"))
        XCTAssertNil(try sha("sha256:\(hex)0"))
        XCTAssertNil(try sha("sha256:\(String(repeating: "z", count: 64))"))
    }

    func testRefusesForeignAddresses() throws {
        let urls = ["http://github.com/Talon-Lee/LosslessCompanion/releases/download/x/LosslessCompanion-0.4.dmg",
                    "https://example.com/Talon-Lee/LosslessCompanion/releases/download/x/LosslessCompanion-0.4.dmg",
                    "https://github.com.example.com/Talon-Lee/LosslessCompanion/x/LosslessCompanion-0.4.dmg",
                    "https://github.com/Other/LosslessCompanion/releases/download/x/LosslessCompanion-0.4.dmg",
                    "https://github.com/Talon-Lee/LosslessCompanion-Fork/releases/download/x/LosslessCompanion-0.4.dmg"]
        for url in urls {
            XCTAssertNil(try latest([ghRelease("0.4", assets: [asset("0.4", url: url)])]), url)
            XCTAssertNil(try latest([ghRelease("0.4", page: url)]), url)
        }
    }

    func testNeedsInstaller() throws {
        let marked = "text\n\(installerMark)\nmore"
        XCTAssertEqual(try latest([ghRelease("0.4", body: marked)])?.needsInstaller, true)
        XCTAssertEqual(try latest([ghRelease("0.5"), ghRelease("0.4", body: marked)])?.needsInstaller, true)
        XCTAssertEqual(try latest([ghRelease("0.5"), ghRelease("0.3", body: marked), ghRelease("0.2", body: marked)])?.needsInstaller, false)
        // 比選到的版本還新、但檔案還沒傳好的那一版不算
        XCTAssertEqual(try latest([ghRelease("0.5", body: marked, assets: []), ghRelease("0.4")])?.needsInstaller, false)
    }

    func testExtraKeysAreFine() throws {
        var json = ghRelease("0.4")
        json["id"] = 12
        json["author"] = ["login": "someone"]
        var file = asset("0.4")
        file["download_count"] = 3
        json["assets"] = [file]
        XCTAssertEqual(try latest([json])?.version.description, "0.4")
    }

    // MARK: - 取得清單

    private func file(_ text: String) throws -> URL {
        let url = folder.appendingPathComponent(UUID().uuidString)
        try Data(text.utf8).write(to: url)
        return url
    }

    func testFetchFromFile() async throws {
        let data = try JSONSerialization.data(withJSONObject: [ghRelease("0.4")])
        let releases = try await UpdateFeed.fetch(from: file(String(decoding: data, as: UTF8.self)))
        XCTAssertEqual(releases.map(\.tagName), ["mac-v0.4"])
    }

    func testFetchFailures() async throws {
        let addresses = [try file("<!DOCTYPE html><html></html>"), try file("{}"), folder.appendingPathComponent("missing")]
        for address in addresses {
            do {
                _ = try await UpdateFeed.fetch(from: address)
                XCTFail("應該失敗")
            }
            catch { XCTAssertEqual(error as? UpdateCheckError, .unreachable) }
        }
    }

    func testStatusCodes() throws {
        func check(_ status: Int) throws {
            try UpdateFeed.check(HTTPURLResponse(url: UpdateFeed.address, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        XCTAssertNoThrow(try check(200))
        for (status, expected) in [(403, UpdateCheckError.rateLimited), (429, .rateLimited), (404, .unreachable), (500, .unreachable)] {
            XCTAssertThrowsError(try check(status)) { XCTAssertEqual($0 as? UpdateCheckError, expected, "\(status)") }
        }
    }

    // MARK: - release 內文

    private func text(_ block: ReleaseNotes.Block) -> String {
        switch block {
        case .heading(let value), .paragraph(let value): return String(value.characters)
        case .item(_, _, let value): return String(value.characters)
        case .code(let value): return value
        }
    }

    private func texts(_ body: String, chinese: Bool = false) -> [String] {
        ReleaseNotes.blocks(body, chinese: chinese).map(text)
    }

    func testEnglishFirstThenChinese() {
        let body = "English text\n\n## 繁體中文\n\n中文\n\n### 小節\n\n更多\n\n---\n\nfooter"
        XCTAssertEqual(texts(body), ["English text"])
        XCTAssertEqual(texts(body, chinese: true), ["中文", "小節", "更多"])
    }

    func testChineseEndsAtSameOrHigherHeading() {
        for heading in ["## Other", "# Other"] {
            XCTAssertEqual(texts("en\n\n## 繁體中文\n\n中文\n\n\(heading)\n\ntail", chinese: true), ["中文"], heading)
        }
    }

    func testBothHeadings() {
        let body = "## 繁體中文\n\n中文\n\n## English\n\nEnglish text"
        XCTAssertEqual(texts(body), ["English text"])
        XCTAssertEqual(texts(body, chinese: true), ["中文"])
    }

    func testNoChineseHeading() {
        let body = "## English\n\nonly"
        XCTAssertEqual(texts(body), ["English", "only"])
        XCTAssertEqual(texts(body, chinese: true), ["English", "only"])
    }

    /// 英文段落後面、中文標題前面的分隔線不能變成一行破折號
    func testSeparatorsAreNotShown() {
        let body = "### New\n\n- one\n\n---\n\n## 繁體中文\n\n中文\n\n***\n\nafter"
        XCTAssertEqual(texts(body), ["New", "one"])
        XCTAssertEqual(texts(body, chinese: true), ["中文"])
        XCTAssertEqual(texts("a\n\n---\n\nb"), ["a", "b"])
    }

    func testCommentsAndWebOnlyRemoved() {
        let body = "a <!-- hidden --> b\n\n<!--\nmulti\nline\n-->\n\n<!-- lc:web-only -->\nweb step\n\nmore web\n<!-- /lc:web-only -->\n\nc"
        let joined = texts(body).joined(separator: "|")
        for hidden in ["hidden", "multi", "web", "<!--"] { XCTAssertFalse(joined.contains(hidden), joined) }
        XCTAssertEqual(texts(body).count, 2, joined)
        XCTAssertEqual(texts(body).last, "c")
    }

    func testStructure() {
        let body = "# Title\n\n- one\n\n  second paragraph\n- two\n    - nested\n\n1. first\n2. next\n"
        let blocks = ReleaseNotes.blocks(body, chinese: false)
        guard case .heading = blocks.first else { return XCTFail("\(blocks)") }
        let items = blocks.compactMap { block -> String? in
            if case .item(let marker, let depth, let value) = block { return "\(marker)|\(depth)|\(String(value.characters))" }
            return nil
        }
        XCTAssertEqual(items, ["•|0|one", "|0|second paragraph", "•|0|two", "•|1|nested", "1.|0|first", "2.|0|next"])
    }

    func testInlineAttributesKept() throws {
        let blocks = ReleaseNotes.blocks("**bold** `code` [link](https://github.com/)", chinese: false)
        guard case .paragraph(let value) = try XCTUnwrap(blocks.first) else { return XCTFail("\(blocks)") }
        XCTAssertTrue(value.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        XCTAssertTrue(value.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
        XCTAssertEqual(value.runs.compactMap(\.link).map(\.absoluteString), ["https://github.com/"])
        // 有主題時連結和內文同色，要有底線才認得出來
        XCTAssertTrue(value.runs.allSatisfy { ($0.link != nil) == ($0.swiftUI.underlineStyle != nil) })
    }

    func testOnlyHTTPSLinks() throws {
        for address in ["http://example.com", "javascript:alert(1)", "file:///etc/hosts"] {
            let blocks = ReleaseNotes.blocks("see [here](\(address)) now", chinese: false)
            guard case .paragraph(let value) = try XCTUnwrap(blocks.first) else { return XCTFail("\(blocks)") }
            XCTAssertEqual(String(value.characters), "see here now", address)
            XCTAssertTrue(value.runs.allSatisfy { $0.link == nil }, address)
        }
    }

    func testPercentSignsSurvive() {
        XCTAssertEqual(texts("100% and %@ %d"), ["100% and %@ %d"])
    }

    func testCRLF() {
        let body = "English\r\n\r\n## 繁體中文\r\n\r\n- 甲\r\n- 乙\r\n"
        XCTAssertEqual(texts(body), ["English"])
        XCTAssertEqual(texts(body, chinese: true), ["甲", "乙"])
    }

    func testEmptyBodies() {
        for body in ["", "   \n\n", "<!-- only a comment -->", "<!--\nlines\n-->\n"] {
            XCTAssertEqual(ReleaseNotes.blocks(body, chinese: false), [], body)
        }
    }

    func testCodeBlock() {
        XCTAssertEqual(ReleaseNotes.blocks("```\nlet a = 1\n```", chinese: false), [.code("let a = 1")])
    }
}
