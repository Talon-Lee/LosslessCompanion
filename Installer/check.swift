//  用和 App 更新自己時相同的程式檢查做好的安裝檔。由 build.sh 編譯執行，不放進 App。
//  用法：check <dmg> <bundle ID> <版本>

import Foundation

@main
enum Check {
    static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count == 4, let version = AppVersion(arguments[3]) else { print("用法：check <dmg> <bundle ID> <版本>"); exit(2) }
        let folder = FileManager.default.temporaryDirectory
        do {
            let staging = try UpdateStaging.create(id: UUID(), for: folder)
            defer { staging.remove() }
            try FileManager.default.copyItem(at: URL(fileURLWithPath: arguments[1]), to: staging.image)
            try UpdatePackage.unpack(staging)
            try UpdateVerifier(identifier: arguments[2]).check(staging.bundle, expected: version, newerThan: AppVersion("0")!)
            print("可以用於程式內更新：\(arguments[2]) \(version)")
        }
        catch {
            print("不能用於程式內更新：\(error)")
            exit(1)
        }
    }
}
