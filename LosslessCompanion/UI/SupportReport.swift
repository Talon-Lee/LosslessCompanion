//
//  SupportReport.swift
//  LosslessCompanion
//
//  回報問題時附上的資訊。只有這裡列出的項目，畫面上看到的就是會複製的全部：
//  沒有姓名、路徑、音樂庫內容或帳號。要加項目之前先想想會不會認出是誰。
//

import AVFoundation
import Foundation
import UserNotifications

struct SupportReport: Equatable {
    enum Permission {
        case allowed, denied, notAsked, maybeDenied, unknown

        var title: String {
            switch self {
            case .allowed: return String(localized: "已允許")
            case .denied: return String(localized: "沒有允許")
            case .notAsked: return String(localized: "還沒詢問")
            case .maybeDenied: return String(localized: "可能沒有允許")
            case .unknown: return String(localized: "未知")
            }
        }
    }

    enum Bridge: Equatable {
        case missing
        /// 檔案在，但 macOS 沒有載入
        case notLoaded(String)
        case loaded(String)

        var title: String {
            switch self {
            case .missing: return String(localized: "沒有安裝")
            case .notLoaded(let version): return String(localized: "\(version)，沒有載入")
            case .loaded(let version): return version
            }
        }
    }

    var app = ""
    var system = ""
    var chip = ""
    var bridge = Bridge.missing
    var isHogOn = false
    var output = ""
    var microphone = Permission.unknown
    var automation = Permission.unknown
    var files = Permission.unknown
    var audioCapture = Permission.unknown
    var notifications = Permission.unknown

    var rows: [(title: String, value: String)] {
        [("LosslessCompanion", app), ("macOS", system), (String(localized: "晶片"), chip), ("Bridge", bridge.title),
         (String(localized: "Hog 模式"), isHogOn ? String(localized: "已開啟") : String(localized: "已關閉")),
         (String(localized: "輸出裝置"), output), (String(localized: "麥克風"), microphone.title),
         (String(localized: "自動化"), automation.title), (String(localized: "檔案和檔案夾"), files.title),
         (String(localized: "僅限系統錄音"), audioCapture.title), (String(localized: "通知"), notifications.title)]
    }

    var text: String { rows.map { String(localized: "\($0.title)：\($0.value)") }.joined(separator: "\n") }

    /// 藍牙、AirPlay 與自己組的聚集裝置，名稱常常帶著人名，只寫連接方式
    static func output(name: String, device: StreamDeviceState?, people: [String] = [NSFullUserName(), NSUserName()]) -> String {
        guard let device else { return String(localized: "未知") }
        let isPersonal = people.contains { !$0.isEmpty && name.localizedCaseInsensitiveContains($0) }
        return device.isPhysical && !isPersonal ? "\(name) · \(device.transport)" : device.transport
    }
}

// MARK: - 收集

extension SupportReport {
    private static let bridgeInfo = "/Library/Audio/Plug-Ins/HAL/LosslessCompanionBridge.driver/Contents/Info.plist"

    /// 主執行緒上就有的部分
    @MainActor
    init(model: AppModel, settings: AppSettings, hasLocalTracks: Bool) {
        let info = Bundle.main.infoDictionary
        app = [info?["CFBundleShortVersionString"], info?["CFBundleVersion"].map { "(\($0))" }].compactMap { $0 as? String }.joined(separator: " ")
        let version = ProcessInfo.processInfo.operatingSystemVersion
        system = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        chip = Self.chipName
        bridge = Self.installedBridge
        isHogOn = settings.usesHogBridge
        if let uid = model.routing.currentUID { output = Self.output(name: model.outputDeviceName, device: StreamPathProbe.device(uid: uid)) }
        else { output = String(localized: "未知") }
        microphone = switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
        files = model.folderAccessDenied ? .denied : hasLocalTracks ? .allowed : .unknown
        audioCapture = model.audioCapturePermission
    }

    /// 要問系統的部分。都不會跳出詢問視窗
    mutating func readSystemPermissions() async {
        automation = await MusicAutomation.permission()
        notifications = switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .denied: .denied
        case .notDetermined: .notAsked
        default: .allowed
        }
    }

    private static var chipName: String {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else { return String(localized: "未知") }
        var name = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &name, &size, nil, 0) == 0 else { return String(localized: "未知") }
        return String(cString: name)
    }

    private static var installedBridge: Bridge {
        let info = NSDictionary(contentsOfFile: bridgeInfo)
        let version = info?["CFBundleShortVersionString"] as? String
        if StreamBridgeClient.isInstalled { return .loaded(version ?? String(localized: "未知")) }
        return version.map(Bridge.notLoaded) ?? .missing
    }
}

private extension AppModel {
    /// 系統音訊錄音沒有可以查的狀態，只能從聽不聽得到判斷
    var audioCapturePermission: SupportReport.Permission {
        if hearing == .heard { return .allowed }
        return StreamSilence.reason(hearing: hearing, music: streamPath.music) == .permission ? .maybeDenied : .unknown
    }
}

private extension MusicAutomation {
    /// 只看狀態，不詢問。Music 沒有打開時系統不回答
    static func permission() async -> SupportReport.Permission {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.Music")
                let status = AEDeterminePermissionToAutomateTarget(UnsafePointer(target.aeDesc), AEEventClass(typeWildCard),
                                                                   AEEventID(typeWildCard), false)
                let permission: SupportReport.Permission = switch status {
                case noErr: .allowed
                case OSStatus(errAEEventNotPermitted): .denied
                case OSStatus(errAEEventWouldRequireUserConsent): .notAsked
                default: .unknown
                }
                continuation.resume(returning: permission)
            }
        }
    }
}
