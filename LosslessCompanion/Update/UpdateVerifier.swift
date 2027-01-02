//
//  UpdateVerifier.swift
//  LosslessCompanion
//
//  只有用專案自己的憑證簽過、而且就是這個 App 的新版本，才准換上去。
//  憑證是自簽的，不需要在每台 Mac 上設成信任：比對的是憑證本身，不是誰替它背書。
//

import Foundation
import Security

struct UpdateVerifier {
    /// 簽署憑證的 SHA-1。要換憑證時，先發一版同時列出新舊兩個，之後才改用新的簽
    static let certificates = ["00952883734BEE0911FC2F206467FEB6074BBD1A"]

    var certificates = Self.certificates
    var identifier = Bundle.main.bundleIdentifier ?? ""
    var system = ProcessInfo.processInfo.operatingSystemVersion

    /// 通過的條件：簽章完整、憑證相符、bundle ID 相符、版本正好是 expected 而且比 current 新、這台 Mac 的系統夠新
    func check(_ bundle: URL, expected: AppVersion, newerThan current: AppVersion) throws {
        let info = try signedInfo(of: bundle)
        guard let text = info["CFBundleShortVersionString"] as? String, let version = AppVersion(text),
              version == expected, version > current else { throw UpdateFailure.wrongVersion }
        if let minimum = (info["LSMinimumSystemVersion"] as? String).flatMap(AppVersion.init) {
            let own = AppVersion("\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)")!
            guard minimum <= own else { throw UpdateFailure.needsNewerSystem }
        }
    }

    /// 簽章通過後，從簽章裡讀出來的 Info.plist
    private func signedInfo(of bundle: URL) throws -> [String: Any] {
        // 不跟著符號連結走到別的地方
        guard (try? FileManager.default.attributesOfItem(atPath: bundle.path)[.type] as? FileAttributeType) == .typeDirectory else {
            throw UpdateFailure.unreadable
        }
        var created: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &created) == errSecSuccess, let code = created else {
            throw UpdateFailure.damaged
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSRestrictSymlinks)
        // 先看檔案有沒有被動過，再看是誰簽的，失敗時才說得出是哪一種
        guard SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else { throw UpdateFailure.damaged }
        let signer = "(" + certificates.map { "certificate leaf = H\"\($0)\"" }.joined(separator: " or ") + ")"
        guard SecStaticCodeCheckValidity(code, flags, try requirement(signer)) == errSecSuccess,
              SecStaticCodeCheckValidity(code, flags, try requirement("identifier \"\(identifier)\" and \(signer)")) == errSecSuccess else {
            throw UpdateFailure.untrusted
        }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let info = (information as? [String: Any])?[kSecCodeInfoPList as String] as? [String: Any] else { throw UpdateFailure.damaged }
        return info
    }

    private func requirement(_ text: String) throws -> SecRequirement {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw UpdateFailure.untrusted
        }
        return requirement
    }
}
