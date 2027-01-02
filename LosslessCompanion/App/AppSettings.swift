//
//  AppSettings.swift
//  LosslessCompanion
//

import Combine
import Foundation

enum AppPaths {
    static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LosslessCompanionHog")
    static let legacyArtworkCache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LosslessCompanionHog/Artwork")
    static let artworkCache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LosslessCompanionHog/Artwork-v2")
    /// 響度分析結果。檔案內容有變時 key 也會變，舊檔留著不影響，清掉快取資料夾即可
    static let loudnessCache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LosslessCompanionHog/Loudness-v1")
    /// Apple Music 串流邊聽邊記下的響度
    static let streamLoudnessCache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LosslessCompanionHog/StreamLoudness-v1")
    static let losslessSwitcherLibraryCache = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LosslessSwitcher/library-v1.json")
}

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return String(localized: "跟隨系統")
        case .light: return String(localized: "淺色")
        case .dark: return String(localized: "深色")
        }
    }
}

/// 介面語言。macOS「語言與地區」裡的 App 語言也是這個設定，只在啟動時讀取，改了要重新開啟 App
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case traditionalChinese = "zh-Hant"
    case english = "en"

    var id: String { rawValue }

    /// macOS 寫入的值可能帶地區，例如 zh-Hant-TW
    init(code: String?) {
        self = Self.allCases.first { $0 != .system && code?.hasPrefix($0.rawValue) == true } ?? .system
    }

    var title: String {
        switch self {
        case .system: return String(localized: "跟隨系統")
        case .traditionalChinese: return "繁體中文"
        case .english: return "English"
        }
    }
}

/// VU 錶的 0 VU 對在哪裡。依歌曲校準看得到一首歌裡的起伏，固定基準才能比較不同歌曲的實際電平
enum VUReference: Hashable, Identifiable {
    case perSong
    case fixed(dBFS: Float)

    /// -18 是錄音室常用的對齊電平（EBU R68）；-10 給母帶很大聲的流行樂，不然指針一直頂在 +3
    static let fixedChoices: [Float] = [-18, -14, -10]
    static var allChoices: [VUReference] { [.perSong] + fixedChoices.map { .fixed(dBFS: $0) } }

    var id: String {
        switch self {
        case .perSong: return "perSong"
        case .fixed(let dBFS): return "fixed\(Int(dBFS))"
        }
    }

    var title: String {
        switch self {
        case .perSong: return String(localized: "依歌曲校準")
        case .fixed(let dBFS):
            let value = "−\(Int(-dBFS)) dBFS"
            switch Int(dBFS) {
            case -18: return String(localized: "固定 \(value)（錄音室標準）")
            case -10: return String(localized: "固定 \(value)（大聲母帶）")
            default: return String(localized: "固定 \(value)")
            }
        }
    }

    /// 錶面右下角印的基準，像實體錶面上印的「0 VU = +4 dBu」；依歌曲校準時不印
    var faceLabel: String? {
        guard case .fixed(let dBFS) = self else { return nil }
        return "−\(Int(-dBFS)) dBFS"
    }

    /// 存成 UserDefaults 的數字，nil 代表依歌曲校準
    var storedValue: Double? {
        guard case .fixed(let dBFS) = self else { return nil }
        return Double(dBFS)
    }

    init(storedValue: Double?) {
        if let value = storedValue.map(Float.init), Self.fixedChoices.contains(value) { self = .fixed(dBFS: value) }
        else { self = .perSong }
    }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private enum Key {
        static let libraryFolders = "libraryFolders"
        static let deviceUID = "deviceUID"
        static let defaultPreference = "defaultPreference"
        static let playlistPreferences = "playlistPreferences"
        static let trackSorts = "trackSorts"
        static let albumSort = "albumSort"
        static let appearance = "appearance"
        static let languages = "AppleLanguages"
        static let keepsRunningInBackground = "keepsRunningInBackground"
        static let outputOptions = "outputOptions"
        static let verifiesStreamSamples = "verifiesStreamSamples"
        static let followsMusicAutoplay = "followsMusicAutoplay"
        static let showsMusicPlayback = "showsMusicPlayback"
        static let notifiesTrackChanges = "notifiesTrackChanges"
        static let usesHogBridge = "usesHogBridge"
        static let processesInbox = "processesInbox"
        static let showsVUMeter = "showsVUMeter"
        static let showsWaveform = "showsWaveform"
        static let vuFixedZeroDBFS = "vuFixedZeroDBFS"
        static let colorTheme = "colorTheme"
        static let checksForUpdates = "LC.Update.ChecksAutomatically"
    }

    private let defaults = UserDefaults.standard

    @Published var libraryFolders: [String] {
        didSet { defaults.set(libraryFolders, forKey: Key.libraryFolders) }
    }

    /// nil 代表跟隨系統預設輸出
    @Published var deviceUID: String? {
        didSet { defaults.set(deviceUID, forKey: Key.deviceUID) }
    }

    @Published var defaultPreference: RoutePreference {
        didSet { defaults.set(defaultPreference.rawValue, forKey: Key.defaultPreference) }
    }

    @Published private var playlistPreferences: [String: String] {
        didSet { defaults.set(playlistPreferences, forKey: Key.playlistPreferences) }
    }

    @Published private var trackSorts: [String: String] {
        didSet { defaults.set(trackSorts, forKey: Key.trackSorts) }
    }

    @Published var albumSort: AlbumSortKey {
        didSet { defaults.set(albumSort.rawValue, forKey: Key.albumSort) }
    }

    @Published var appearance: AppearanceMode {
        didSet { defaults.set(appearance.rawValue, forKey: Key.appearance) }
    }

    /// 介面主題，深淺色仍由 appearance 決定
    @Published var colorTheme: ColorTheme {
        didSet {
            Theme.current = colorTheme
            if colorTheme == .standard { defaults.removeObject(forKey: Key.colorTheme) }
            else { defaults.set(colorTheme.rawValue, forKey: Key.colorTheme) }
        }
    }

    @Published var language: AppLanguage {
        didSet {
            if language == .system { defaults.removeObject(forKey: Key.languages) }
            else { defaults.set([language.rawValue], forKey: Key.languages) }
        }
    }

    /// 這次啟動實際使用的語言，和 language 不同時介面還沒換過去
    let launchLanguage: AppLanguage

    /// 關掉視窗後仍切換串流取樣率，和 Apple Music 一樣留在背景
    @Published var keepsRunningInBackground: Bool {
        didSet { defaults.set(keepsRunningInBackground, forKey: Key.keepsRunningInBackground) }
    }

    /// App 不在前景時，每換一首歌就跳出系統通知，和 Apple Music 一樣
    @Published var notifiesTrackChanges: Bool {
        didSet { defaults.set(notifiesTrackChanges, forKey: Key.notifiesTrackChanges) }
    }

    /// 佇列播完後 Apple Music 接上的自動播放：開啟時跟著顯示，關閉時暫停 Music。預設和 Music 本身的行為一樣繼續播
    @Published var followsMusicAutoplay: Bool {
        didSet { defaults.set(followsMusicAutoplay, forKey: Key.followsMusicAutoplay) }
    }

    /// 使用者直接在 Music 播的歌要不要顯示在播放列。只管顯示：不論開或關，聲音都一樣經過橋接
    @Published var showsMusicPlayback: Bool {
        didSet { defaults.set(showsMusicPlayback, forKey: Key.showsMusicPlayback) }
    }

    /// 需要系統音訊錄音權限，所以預設關閉
    @Published var verifiesStreamSamples: Bool {
        didSet { defaults.set(verifiesStreamSamples, forKey: Key.verifiesStreamSamples) }
    }

    /// Hog 模式：Apple Music 輸出到 LosslessCompanion Bridge，由本 App 獨佔 DAC 轉送。需要安裝 Bridge 驅動
    @Published var usesHogBridge: Bool {
        didSet { defaults.set(usesHogBridge, forKey: Key.usesHogBridge) }
    }

    /// 收件匣：放進去的歌自動轉成 FLAC、依 Apple Music 補標籤並分類
    @Published var processesInbox: Bool {
        didSet { defaults.set(processesInbox, forKey: Key.processesInbox) }
    }

    /// 播放列的 VU 錶，只在本地歌曲且響度資料備妥時顯示
    @Published var showsVUMeter: Bool {
        didSet { defaults.set(showsVUMeter, forKey: Key.showsVUMeter) }
    }

    @Published var vuReference: VUReference {
        didSet {
            if let value = vuReference.storedValue { defaults.set(value, forKey: Key.vuFixedZeroDBFS) }
            else { defaults.removeObject(forKey: Key.vuFixedZeroDBFS) }
        }
    }

    /// VU 錶和串流的波形都要量 Music 的電平，開著一個就要聽
    var showsLevels: Bool { showsVUMeter || showsWaveform }

    /// 進度條畫成響度波形：本地歌曲讀檔分析，串流邊聽邊記，沒有資料時是細線
    @Published var showsWaveform: Bool {
        didSet { defaults.set(showsWaveform, forKey: Key.showsWaveform) }
    }

    /// 到 GitHub 看有沒有新版。只有檢查是自動的，更新要使用者按下才開始
    @Published var checksForUpdates: Bool {
        didSet { defaults.set(checksForUpdates, forKey: Key.checksForUpdates) }
    }

    /// 以裝置 UID 為索引，每台 DAC 的鎖定時間不同
    @Published private var deviceOutputOptions: [String: OutputOptions] {
        didSet { defaults.set(try? JSONEncoder().encode(deviceOutputOptions), forKey: Key.outputOptions) }
    }

    private init() {
        if let folders = defaults.stringArray(forKey: Key.libraryFolders), !folders.isEmpty {
            libraryFolders = folders
        }
        else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let hiRes = home.appendingPathComponent("Documents/HI-RES").path
            libraryFolders = [FileManager.default.fileExists(atPath: hiRes) ? hiRes : home.appendingPathComponent("Music").path]
        }
        deviceUID = defaults.string(forKey: Key.deviceUID)
        defaultPreference = defaults.string(forKey: Key.defaultPreference).flatMap(RoutePreference.init(rawValue:)) ?? .preferLocal
        playlistPreferences = defaults.dictionary(forKey: Key.playlistPreferences) as? [String: String] ?? [:]
        trackSorts = defaults.dictionary(forKey: Key.trackSorts) as? [String: String] ?? [:]
        albumSort = defaults.string(forKey: Key.albumSort).flatMap(AlbumSortKey.init(rawValue:)) ?? .title
        appearance = defaults.string(forKey: Key.appearance).flatMap(AppearanceMode.init(rawValue:)) ?? .system
        colorTheme = defaults.string(forKey: Key.colorTheme).flatMap(ColorTheme.init(rawValue:)) ?? .standard
        // 沒有設定時 defaults 會傳回系統的語言清單，要只看 App 自己的
        let languages = defaults.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[Key.languages] as? [String]
        launchLanguage = AppLanguage(code: languages?.first)
        language = launchLanguage
        keepsRunningInBackground = defaults.object(forKey: Key.keepsRunningInBackground) as? Bool ?? true
        verifiesStreamSamples = defaults.bool(forKey: Key.verifiesStreamSamples)
        followsMusicAutoplay = defaults.object(forKey: Key.followsMusicAutoplay) as? Bool ?? true
        showsMusicPlayback = defaults.object(forKey: Key.showsMusicPlayback) as? Bool ?? true
        notifiesTrackChanges = defaults.object(forKey: Key.notifiesTrackChanges) as? Bool ?? true
        usesHogBridge = defaults.object(forKey: Key.usesHogBridge) as? Bool ?? true
        processesInbox = defaults.object(forKey: Key.processesInbox) as? Bool ?? true
        showsVUMeter = defaults.object(forKey: Key.showsVUMeter) as? Bool ?? true
        showsWaveform = defaults.object(forKey: Key.showsWaveform) as? Bool ?? true
        checksForUpdates = defaults.object(forKey: Key.checksForUpdates) as? Bool ?? true
        vuReference = VUReference(storedValue: defaults.object(forKey: Key.vuFixedZeroDBFS) as? Double)
        #if DEBUG
        if ProcessInfo.processInfo.environment["LC_STREAM_VERIFY"] != nil { verifiesStreamSamples = true }
        // 預覽用，init 裡設定不會觸發 didSet，不寫進真的偏好設定
        if let value = ProcessInfo.processInfo.environment["LC_PREVIEW_VUREF"] { vuReference = VUReference(storedValue: Double(value)) }
        if let value = ProcessInfo.processInfo.environment["LC_PREVIEW_THEME"] { colorTheme = ColorTheme(rawValue: value) ?? .standard }
        #endif
        deviceOutputOptions = defaults.data(forKey: Key.outputOptions)
            .flatMap { try? JSONDecoder().decode([String: OutputOptions].self, from: $0) } ?? [:]
        // init 裡設定不會觸發 didSet
        Theme.current = colorTheme
    }

    var outputOptionsChanged: AnyPublisher<Void, Never> {
        $deviceOutputOptions.map { _ in () }.eraseToAnyPublisher()
    }

    func outputOptions(for deviceUID: String) -> OutputOptions {
        deviceOutputOptions[deviceUID] ?? OutputOptions()
    }

    func setOutputOptions(_ options: OutputOptions, for deviceUID: String) {
        deviceOutputOptions[deviceUID] = options
    }

    func preference(for playlistID: String) -> RoutePreference {
        playlistPreferences[playlistID].flatMap(RoutePreference.init(rawValue:)) ?? defaultPreference
    }

    func setPreference(_ preference: RoutePreference, for playlistID: String) {
        playlistPreferences[playlistID] = preference.rawValue
    }

    /// key 是歌單 ID，或本地清單的固定名稱
    func trackSort(for key: String) -> TrackSort {
        trackSorts[key].flatMap(TrackSort.init(storage:)) ?? .original
    }

    func setTrackSort(_ sort: TrackSort, for key: String) {
        trackSorts[key] = sort.storage
    }
}
