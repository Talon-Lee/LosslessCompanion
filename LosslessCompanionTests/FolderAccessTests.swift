//
//  FolderAccessTests.swift
//  LosslessCompanionTests
//
//  權限不足的錯誤要和其他開檔失敗分開，才能提示使用者去允許資料夾存取。
//

import AudioToolbox
import XCTest
@testable import LosslessCompanion

final class FolderAccessTests: XCTestCase {
    func testPermissionStatusesAreClassified() {
        for status in [-54, Int(kAudioFilePermissionsError), Int(EPERM), Int(EACCES)] {
            XCTAssertTrue(FolderAccess.isPermissionDenied(status: status), "\(status)")
        }
        for status in [-43, Int(kAudioFileUnsupportedFileTypeError), 0] {
            XCTAssertFalse(FolderAccess.isPermissionDenied(status: status), "\(status)")
        }
    }

    func testOpenErrorMapsToDistinctCase() {
        guard case BitPerfectError.noFolderAccess = BitPerfectError.opening(-54) else { return XCTFail("-54 should be noFolderAccess") }
        guard case BitPerfectError.cannotOpen(-43) = BitPerfectError.opening(-43) else { return XCTFail("-43 should stay cannotOpen") }
    }

    func testFoundationErrors() {
        XCTAssertTrue(FolderAccess.isPermissionDenied(error: CocoaError(.fileReadNoPermission)))
        XCTAssertTrue(FolderAccess.isPermissionDenied(error: POSIXError(.EPERM)))
        XCTAssertTrue(FolderAccess.isPermissionDenied(error: POSIXError(.EACCES)))
        XCTAssertFalse(FolderAccess.isPermissionDenied(error: CocoaError(.fileReadNoSuchFile)))
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
                              userInfo: [NSUnderlyingErrorKey: POSIXError(.EACCES) as NSError])
        XCTAssertTrue(FolderAccess.isPermissionDenied(error: wrapped))
    }

    func testMissingFileIsNotDenied() {
        XCTAssertFalse(FolderAccess.isDenied(filePath: "/nonexistent/\(UUID().uuidString).flac", folders: []))
    }
}
