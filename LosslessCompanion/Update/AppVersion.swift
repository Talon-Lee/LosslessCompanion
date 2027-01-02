//
//  AppVersion.swift
//  LosslessCompanion
//

import Foundation

/// 「0.4」「1.2.1」這種只有數字的版本號。0.10 比 0.9 新，1.0 和 1.0.0 相同。
/// 帶其他字（0.4-beta）就不是版本號：寧可看不到那一版，也不要猜
struct AppVersion: Hashable, Comparable, Codable, CustomStringConvertible {
    let description: String
    private let numbers: [Int]

    init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 4 else { return nil }
        var numbers = [Int]()
        for part in parts {
            guard (1...9).contains(part.count), part.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
                  let number = Int(part) else { return nil }
            numbers.append(number)
        }
        while numbers.count > 1, numbers.last == 0 { numbers.removeLast() }
        description = text
        self.numbers = numbers
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let version = AppVersion(text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "不是版本號：\(text)")
        }
        self = version
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }

    static func == (lhs: AppVersion, rhs: AppVersion) -> Bool { lhs.numbers == rhs.numbers }
    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool { lhs.numbers.lexicographicallyPrecedes(rhs.numbers) }
    func hash(into hasher: inout Hasher) { hasher.combine(numbers) }

    /// 這個 App 的版本
    static let current = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init) ?? AppVersion("0")!
}
