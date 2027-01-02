//
//  SupportTopics.swift
//  LosslessCompanion
//
//  設定 › 支援的常見問題。標題、步驟與原因只寫在這裡，畫面和設定搜尋共用同一份文字。
//  裡面提到的按鈕、設定與系統設定的名稱，要和畫面上看到的一模一樣。
//

import Foundation

enum SupportGroup: CaseIterable {
    case permissions, dac, playback, report

    var title: String {
        switch self {
        case .permissions: return String(localized: "權限")
        case .dac: return String(localized: "Hog 模式與 DAC")
        case .playback: return String(localized: "播放與音質")
        case .report: return String(localized: "還是沒有解決")
        }
    }

    var topics: [SupportTopic] { SupportTopic.allCases.filter { $0.group == self } }
}

/// 系統設定 › 隱私權與安全性 的各個頁面
enum PrivacyPane: String {
    case all = "Privacy"
    case microphone = "Privacy_Microphone"
    case automation = "Privacy_Automation"
    case files = "Privacy_FilesAndFolders"

    var url: URL? { URL(string: "x-apple.systempreferences:com.apple.preference.security?\(rawValue)") }
}

enum SupportTopic: String, CaseIterable, Identifiable {
    case vuMeter, permissionLost, playlists, scanning
    case hogDisabled, bridgeFailed, wrongDevice, deviceHeld, otherApps
    case streamWaveform, startCut, formatDiffers
    case report

    /// 設定搜尋與捲動用的識別碼
    var id: String { "support.\(rawValue)" }

    var group: SupportGroup {
        switch self {
        case .vuMeter, .permissionLost, .playlists, .scanning: return .permissions
        case .hogDisabled, .bridgeFailed, .wrongDevice, .deviceHeld, .otherApps: return .dac
        case .streamWaveform, .startCut, .formatDiffers: return .playback
        case .report: return .report
        }
    }

    var title: String {
        switch self {
        case .vuMeter: return String(localized: "播放 Apple Music 時 VU 錶不動")
        case .permissionLost: return String(localized: "更新後權限失效，設定裡卻顯示打開")
        case .playlists: return String(localized: "播放列表是空的，或無法控制 Apple Music")
        case .scanning: return String(localized: "一直停在「正在掃描本地音檔」")
        case .hogDisabled: return String(localized: "「Hog 模式」是灰色的")
        case .bridgeFailed: return String(localized: "顯示「橋接沒有啟動」")
        case .wrongDevice: return String(localized: "聲音從別的裝置出來")
        case .deviceHeld: return String(localized: "停止播放後 DAC 還是被佔用")
        case .otherApps: return String(localized: "其他 App 的聲音混進音樂")
        case .streamWaveform: return String(localized: "Apple Music 的歌沒有波形")
        case .startCut: return String(localized: "歌曲開頭被切掉")
        case .formatDiffers: return String(localized: "取樣率或位元深度和歌曲不同")
        case .report: return String(localized: "回報問題")
        }
    }

    /// 照順序做的步驟
    var steps: [String] {
        switch self {
        case .vuMeter:
            return [StreamSilence.permission.advice,
                    String(localized: "重新打開 LosslessCompanion，再播放一首歌。"),
                    String(localized: "系統完整保護（SIP）關閉時，VU 錶也不會動。要打開它，進入 macOS 復原，從「工具程式」打開「終端機」，執行「csrutil enable」，再重新啟動。")]
        case .permissionLost:
            return [String(localized: "在「隱私權與安全性」找到失效的權限，把 LosslessCompanion 關掉再打開。"),
                    String(localized: "「僅限系統錄音」要先移除，再加回來。"),
                    String(localized: "重新打開 LosslessCompanion。")]
        case .playlists:
            return [String(localized: "在「自動化」打開 LosslessCompanion 底下的「音樂」。"),
                    String(localized: "打開 Apple Music，再按「立即同步播放列表」。")]
        case .scanning:
            return [String(localized: "離開全螢幕，看看有沒有詢問「文件」檔案夾的視窗，按「允許」。"),
                    String(localized: "沒有看到的話，在「檔案和檔案夾」打開 LosslessCompanion 的「文件檔案夾」。")]
        case .hogDisabled:
            return [String(localized: "重新啟動 Mac。"),
                    String(localized: "還是灰色的話，再執行一次安裝程式，勾選「LosslessCompanion Bridge」。")]
        case .bridgeFailed:
            return [String(localized: "在「麥克風」打開 LosslessCompanion。"),
                    String(localized: "重新打開 LosslessCompanion，再播放一首歌。"),
                    String(localized: "還是不行的話，看「Hog 模式」下面寫的原因。")]
        case .wrongDevice:
            return [String(localized: "在「獨佔輸出裝置」選擇你的 DAC。"),
                    String(localized: "播放列提示輸出一直被換掉時，關掉那個會換輸出的 App。")]
        case .deviceHeld:
            return [String(localized: "停止播放後，在 macOS 換一個聲音輸出裝置，DAC 就會交還。"),
                    String(localized: "也可以關閉「Hog 模式」，或結束 LosslessCompanion。")]
        case .otherApps:
            return [String(localized: "把其他 App 調成靜音，或在它們的設定裡選別的輸出裝置。"),
                    String(localized: "想完全隔開就播放本地檔案，這時 LosslessCompanion 獨佔 DAC。")]
        case .streamWaveform:
            return [String(localized: "從頭播一次。波形是邊聽邊記的，還沒聽過的部分是細線。"),
                    String(localized: "播過還是細線的話，在「僅限系統錄音」打開 LosslessCompanion。")]
        case .startCut:
            return [String(localized: "把「切換取樣率後等待」調長一點。"),
                    String(localized: "播放一首取樣率不同的本地歌曲，聽聽看開頭是否完整。")]
        case .formatDiffers:
            return [String(localized: "在 Apple Music 的「設定 › 播放」勾選「啟用保真壓縮音訊」，「串流」選最高的一項。"),
                    String(localized: "按播放列右邊的規格，打開訊號路徑，照橘色的項目調整。")]
        case .report:
            return [String(localized: "按「複製」，貼進電子郵件。"),
                    String(localized: "寫下你做了什麼、看到或聽到什麼。")]
        }
    }

    /// 為什麼會這樣
    var reason: String {
        switch self {
        case .vuMeter:
            return String(localized: "Hog 模式播放時，沒有這個權限 VU 錶也會動，只是要等幾秒。Apple Music 的音量是 0，或使用 AirPlay 時不會動。")
        case .permissionLost:
            return String(localized: "macOS 用簽章辨認 App。更新後簽章不同，之前的允許就不算數。")
        case .playlists:
            return String(localized: "播放列表與播放控制都要經過 Apple Music，macOS 需要你先允許。")
        case .scanning:
            return String(localized: "詢問視窗可能被全螢幕的 App 擋住。檔案很多時，第一次掃描也會比較久。")
        case .hogDisabled:
            return String(localized: "Hog 模式需要 Bridge 虛擬裝置。macOS 沒有載入它時，開關就是灰色的。")
        case .bridgeFailed:
            return String(localized: "macOS 把讀取 Bridge 當成錄音，所以需要這個權限。不會用到真正的麥克風，也不儲存音訊。")
        case .wrongDevice:
            return String(localized: "播放 Apple Music 時輸出被換掉，App 會自動換回你選的裝置。30 秒內超過 3 次就不再換回，改在播放列提示。")
        case .deviceHeld:
            return String(localized: "Hog 模式停止後會保留 DAC 10 分鐘，馬上再播時開頭才不會少一段。本地檔案停止時就交還，暫停則是 30 秒後。")
        case .otherApps:
            return String(localized: "播放 Apple Music 時，使用系統預設輸出的 App 會和音樂走同一條路。")
        case .streamWaveform:
            return String(localized: "Apple Music 的歌不能事先分析，下次播放才有完整的波形。Hog 模式沒有這個權限也會記，只是會少幾秒。")
        case .startCut:
            return String(localized: "有些 DAC 換取樣率後，要等一下才會出聲。每台 DAC 分開記住，只影響本地檔案。")
        case .formatDiffers:
            return String(localized: "橘色代表聲音可能被改動，例如有損格式、取樣率不同、音量不是 100%、開了等化器、AirPlay 或藍牙。")
        case .report:
            return String(localized: "只會複製下面這些字，沒有姓名、檔案路徑、音樂庫內容或帳號。")
        }
    }

    /// 問題在系統設定裡解決時，直接打開那一頁
    var systemSettings: URL? {
        switch self {
        case .vuMeter, .streamWaveform: return StreamSilence.permission.settingsURL
        case .permissionLost: return PrivacyPane.all.url
        case .playlists: return PrivacyPane.automation.url
        case .scanning: return PrivacyPane.files.url
        case .bridgeFailed: return PrivacyPane.microphone.url
        default: return nil
        }
    }

    /// 問題在本 App 的設定裡解決時，跳到那一項
    var setting: SettingsItem? {
        switch self {
        case .playlists: return .sync
        case .hogDisabled, .bridgeFailed, .deviceHeld: return .hogMode
        case .wrongDevice: return .outputDevice
        case .streamWaveform: return .waveform
        case .startCut: return .lockIn
        default: return nil
        }
    }

    /// 步驟裡沒寫到、但會拿來搜尋的詞
    private var keywords: [String] {
        switch self {
        case .vuMeter: return [String(localized: "音量錶、指針、權限")]
        case .permissionLost: return [String(localized: "允許、授權、失效")]
        case .playlists: return [String(localized: "歌單、同步、權限")]
        case .scanning: return [String(localized: "音樂庫、卡住、權限")]
        case .hogDisabled: return [String(localized: "不能打開、驅動程式")]
        case .bridgeFailed: return ["Bridge", String(localized: "Hog 模式、權限")]
        case .wrongDevice: return [String(localized: "喇叭、耳機、沒有聲音")]
        case .deviceHeld: return [String(localized: "獨佔、放開、其他 App 沒有聲音")]
        case .otherApps: return [String(localized: "通知音效、瀏覽器、影片")]
        case .streamWaveform: return [String(localized: "細線、響度、權限")]
        case .startCut: return [String(localized: "前奏、少一段、延遲")]
        case .formatDiffers: return [String(localized: "無損、Hi-Res、音質、訊號路徑")]
        case .report: return [String(localized: "聯絡、客服、錯誤、版本")]
        }
    }

    /// 每一行各自是一個關鍵字，搜尋結果下面才會顯示真正符合的那一行
    var entry: SettingsEntry {
        SettingsEntry(id: id, category: .support, title: title, detail: nil, keywords: steps + [reason] + keywords)
    }
}
