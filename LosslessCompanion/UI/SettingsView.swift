//
//  SettingsView.swift
//  LosslessCompanion
//
//  設定是主視窗裡的一頁：全螢幕時另開視窗會跳到別的桌面。
//  左邊是分類目錄，上面的搜尋欄可以跨分類找設定；右邊是選到的分類。
//

import AppKit
import Combine
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var library: LocalLibrary
    @EnvironmentObject private var playlists: PlaylistStore
    @EnvironmentObject private var review: MatchReviewStore
    @EnvironmentObject private var navigation: NavigationModel
    @EnvironmentObject private var model: AppModel

    @State private var devices = [OutputDeviceInfo]()
    @State private var isConfirmingClear = false
    @State private var query = PreviewSettings.query
    /// 目錄裡選到的搜尋結果
    @State private var revealed: String?
    /// 正在短暫標出的那一列
    @State private var highlighted: String?
    @State private var revealCount = 0
    @State private var isNarrow = false
    @State private var light = SelectionLight()
    @State private var notificationsDenied = false

    private static let directoryWidth: CGFloat = 220
    /// 待播清單打開、視窗又窄時，目錄讓一點寬度給右邊的內容
    private static let narrowDirectoryWidth: CGFloat = 164
    /// 頁面比這個窄時，主題色塊與分段選擇和標題排不進同一行
    private static let narrowPageWidth: CGFloat = 710
    private static let contentMaxWidth: CGFloat = 640
    /// 分組表單的卡片離表單邊緣的距離，分類標題要和卡片對齊
    private static let formInset: CGFloat = 20
    private static let highlightDuration: Duration = .seconds(1.6)
    static let contactEmail = "talonlee218@gmail.com"

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    private var category: SettingsCategory { navigation.settingsCategory }
    private var hasOutputDevice: Bool { model.routing.currentUID != nil }
    private var isSearching: Bool { !SearchText.tokens(of: query).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageTitle(title: String(localized: "設定"))
                .padding([.horizontal, .top], Theme.pagePadding)
            HStack(alignment: .top, spacing: 8) {
                directory
                    .frame(width: isNarrow ? Self.narrowDirectoryWidth : Self.directoryWidth)
                content
                    .frame(maxWidth: Self.contentMaxWidth, alignment: .leading)
            }
            // 目錄選取底色的左緣要和頁面標題對齊
            .padding(.leading, Theme.pagePadding - Theme.selectionInset)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: Bool.self) { $0.size.width < Self.narrowPageWidth } action: { isNarrow = $0 }
        .onAppear {
            devices = OutputDeviceInfo.all()
            model.refreshDeviceVolume()
            if let id = PreviewSettings.revealed, let entry = SettingsCatalog.entry(id: id) { reveal(entry) }
        }
    }

    // MARK: - 目錄

    private var directory: some View {
        VStack(spacing: 6) {
            SidebarSearchField(text: $query, prompt: "搜尋設定", focusesOnCommandF: false)
                .padding(.horizontal, Theme.selectionInset)
            // 搜尋時整份換掉，淡過去；打字過程中只換結果，不做動畫
            ZStack {
                if isSearching { resultList.transition(Self.exchange) }
                else { categoryList.transition(Self.exchange) }
            }
            .animation(.easeOut(duration: 0.14), value: isSearching)
            .listStyle(.sidebar)
            .selectionLight(light, follows: directorySelection.wrappedValue)
            .scrollContentBackground(.hidden)
            // 這裡不在側欄的材質上，文字要用實色，預設主題才不會淡掉
            .foregroundStyle(Theme.solidInk)
        }
    }

    /// 舊的先讓開，兩份的字才不會疊在一起
    private static let exchange = AnyTransition.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.05)),
                                                           removal: .opacity.animation(.easeOut(duration: 0.08)))

    private var categoryList: some View {
        List(selection: directorySelection) {
            ForEach(SettingsCategory.allCases) { category in
                Label(category.title, systemImage: category.systemImage)
                    .selectableRow(SettingsDirectoryItem.category(category), selection: directorySelection.wrappedValue,
                                   iconTint: Theme.accent)
            }
        }
    }

    private var resultList: some View {
        List(selection: directorySelection) {
            if results.isEmpty {
                Text("沒有符合的設定")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.solidSecondaryInk)
                    .selectionDisabled()
            }
            ForEach(resultGroups, id: \.category) { group in
                Section(group.category.title) {
                    ForEach(group.entries) { entry in
                        SettingsResultRow(entry: entry, query: query)
                            .selectableRow(SettingsDirectoryItem.entry(entry.id), selection: directorySelection.wrappedValue)
                    }
                }
            }
        }
    }

    private var results: [SettingsEntry] {
        SettingsCatalog.search(query, hasOutputDevice: hasOutputDevice)
    }

    private var resultGroups: [(category: SettingsCategory, entries: [SettingsEntry])] {
        let results = results
        return SettingsCategory.allCases.compactMap { category in
            let entries = results.filter { $0.category == category }
            return entries.isEmpty ? nil : (category, entries)
        }
    }

    private var directorySelection: Binding<SettingsDirectoryItem?> {
        Binding {
            if isSearching { return revealed.map { .entry($0) } }
            return .category(category)
        } set: { item in
            if let item { light.press(item) }
            switch item {
            case .category(let category):
                // 從「支援」跳到別的分類時，列表會把新的選取再寫回來一次，那不是使用者選的
                if category != self.category { revealed = nil }
                navigation.settingsCategory = category
            case .entry(let id):
                if let entry = SettingsCatalog.entry(id: id) { reveal(entry) }
            case nil:
                break
            }
        }
    }

    /// 打開這一項所在的分類，捲到那一列並短暫標出
    private func reveal(_ entry: SettingsEntry) {
        revealed = entry.id
        navigation.settingsCategory = entry.category
        revealCount += 1
    }

    // MARK: - 內容

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(category.title)
                .font(.system(size: 20, weight: .bold))
                .frame(height: Theme.selectionHeight)
                .padding(.horizontal, Self.formInset)
            ScrollViewReader { proxy in
                Form {
                    sections(for: category)
                }
                .formStyle(.grouped)
                .formInk()
                .scrollContentBackground(.hidden)
                .environment(\.settingsHighlight, highlighted)
                .animation(Motion.unlessKeyboard(Motion.reveal).flatMap(Motion.moving), value: conditionalRows)
                // 換分類時從頂端開始
                .id(category)
                .task(id: revealCount) {
                    guard revealCount > 0, let id = revealed else { return }
                    // 新分類的列要先排好才捲得到。又選了另一項時這一輪會被取消，不能再動標記
                    do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                    withAnimation(Motion.moving(Motion.panel)) { proxy.scrollTo(id, anchor: .center) }
                    withAnimation(.easeOut(duration: 0.15)) { highlighted = id }
                    guard !PreviewSettings.keepsHighlight else { return }
                    do { try await Task.sleep(for: Self.highlightDuration) } catch { return }
                    withAnimation(.easeOut(duration: 0.6)) { highlighted = nil }
                }
            }
        }
        .fadesIn(on: category)
        .onReceive(TrackChangeNotifier.shared?.$isDenied.eraseToAnyPublisher() ?? Just(false).eraseToAnyPublisher()) { notificationsDenied = $0 }
    }

    /// 會出現或消失的列、會變長變短的說明。改變時展開或收起，下面的列一起讓開
    private var conditionalRows: [String] {
        var failure = ""
        if case .failed(let reason) = playlists.syncState { failure = reason }
        return ["\(settings.language != settings.launchLanguage)", "\(settings.notifiesTrackChanges && notificationsDenied)", failure,
                model.bridgeSummary ?? "", settings.defaultPreference.detail, model.routing.currentUID ?? "", "\(library.folders.count)",
                "\(playlists.lastSynced == nil)", "\(library.isScanning)"]
    }

    @ViewBuilder
    private func sections(for category: SettingsCategory) -> some View {
        switch category {
        case .library:
            foldersSection
            artworkSection
        case .appearance:
            appearanceSection
        case .playback:
            outputSection
            deviceSection
        case .meters:
            metersSection
        case .appleMusic:
            appleMusicSection
        case .review:
            reviewSection
            OrganizeHistorySection()
        case .shortcuts:
            shortcutsSection
        case .support:
            SupportSections(revealed: revealed, revealCount: revealCount) { reveal(SettingsCatalog.entry(for: $0)) }
        case .about:
            aboutSection
        }
    }

    private var foldersSection: some View {
        Section {
            ForEach(library.folders, id: \.self) { folder in
                FolderRow(folder: folder, canRemove: library.folders.count > 1) {
                    library.setFolders(library.folders.filter { $0 != folder })
                }
            }
            ControlRow {
                HStack {
                    Button("加入資料夾…", action: addFolders)
                    Button("重新掃描") { library.rescan() }
                        .disabled(library.isScanning)
                    if library.isScanning {
                        ProgressView().controlSize(.small)
                    }
                }
            } trailing: {
                Text("\(library.tracks.count) 首可播放，\(library.hiddenCount) 個檔案已隱藏")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryInk)
            }
            .settingsAnchor(.folders)
        } header: {
            Text(SettingsItem.folders.title)
        } footer: {
            Text(SettingsItem.folders.detail ?? "")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryInk)
        }
    }

    private var artworkSection: some View {
        Section("封面") {
            ControlRow {
                Button(SettingsItem.artwork.title) { ArtworkStore.shared.clearCache() }
            } trailing: {
                Text(SettingsItem.artwork.detail ?? "")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryInk)
            }
            .settingsAnchor(.artwork)
        }
    }

    private var appearanceSection: some View {
        Section {
            labeled(SettingsItem.theme.title) {
                WrappingRow(spacing: 14) {
                    ForEach(ColorTheme.allCases) { theme in
                        ThemeSwatch(theme: theme, isSelected: settings.colorTheme == theme) {
                            guard settings.colorTheme != theme else { return }
                            ThemeReveal.shared.perform { settings.colorTheme = theme }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .settingsAnchor(.theme)
            labeled(SettingsItem.colorScheme.title, height: Theme.selectionHeight) {
                SegmentedPicker("配色", selection: appearance, options: AppearanceMode.allCases, label: \.title)
            }
            .settingsAnchor(.colorScheme)
            Text(SettingsItem.theme.detail ?? "")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryInk)
            labeled(SettingsItem.language.title, height: Theme.selectionHeight) {
                SegmentedPicker("語言", selection: $settings.language, options: AppLanguage.allCases, label: \.title)
            }
            .settingsAnchor(.language)
            if settings.language != settings.launchLanguage {
                HStack {
                    Text("重新開啟 App 後才會換成新的語言，目前的播放會停止。")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondaryInk)
                    Spacer()
                    Button("重新開啟") { model.relaunch() }
                }
            }
        }
    }

    private var appearance: Binding<AppearanceMode> {
        Binding {
            settings.appearance
        } set: { mode in
            guard settings.appearance != mode else { return }
            ThemeReveal.shared.perform { settings.appearance = mode }
        }
    }

    /// 標題在左、控制項在右；頁面窄時控制項移到標題下面。
    /// 表單把標題靠上對齊，height 給控制項的高度，標題才會和控制項裡的字同一條線
    @ViewBuilder
    private func labeled<Content: View>(_ title: String, height: CGFloat? = nil, @ViewBuilder content: () -> Content) -> some View {
        if isNarrow {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        else {
            LabeledContent(content: content) { Text(title).frame(height: height) }
        }
    }

    private var outputSection: some View {
        Section {
            Picker(SettingsItem.outputDevice.title, selection: $settings.deviceUID) {
                Text("跟隨系統預設").tag(String?.none)
                ForEach(devices) { device in
                    Text(device.name).tag(String?.some(device.uid))
                }
            }
            .settingsAnchor(.outputDevice)
            Picker(SettingsItem.defaultSource.title, selection: $settings.defaultPreference) {
                ForEach(RoutePreference.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .settingsAnchor(.defaultSource)
            Text(settings.defaultPreference.detail)
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryInk)
                .frame(maxWidth: .infinity, alignment: .leading)
                .swaps(on: settings.defaultPreference.detail, alignment: .leading)
            Toggle(SettingsItem.keepsRunning.title, isOn: $settings.keepsRunningInBackground)
                .settingsAnchor(.keepsRunning)
            Text(SettingsItem.keepsRunning.detail ?? "")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryInk)
            Toggle(SettingsItem.trackNotifications.title, isOn: $settings.notifiesTrackChanges)
                .settingsAnchor(.trackNotifications)
            Text(SettingsItem.trackNotifications.detail ?? "")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryInk)
            if settings.notifiesTrackChanges, notificationsDenied { NotificationPermissionHint() }
        }
    }

    /// 每台 DAC 鎖定時鐘的速度不同，所以這些設定跟著裝置走
    @ViewBuilder
    private var deviceSection: some View {
        if let uid = model.routing.currentUID {
            Section("\(model.outputDeviceName) 的獨佔設定") {
                Picker(SettingsItem.lockIn.title, selection: option(\.lockInSeconds, uid: uid)) {
                    ForEach(OutputOptions.lockInChoices, id: \.self) { seconds in
                        Text(seconds == OutputOptions.defaultLockIn ? "\(seconds.formatted()) 秒（預設）" : "\(seconds.formatted()) 秒")
                            .tag(seconds)
                    }
                }
                .settingsAnchor(.lockIn)
                Text(SettingsItem.lockIn.detail ?? "")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryInk)

                LabeledContent(SettingsItem.dacVolume.title) { FormValue(Format.deviceVolume(model.deviceVolume)) }
                    .settingsAnchor(.dacVolume)
                Toggle(SettingsItem.forcesMaxVolume.title, isOn: option(\.forcesMaxVolume, uid: uid))
                    .disabled(model.deviceVolume == nil)
                    .settingsAnchor(.forcesMaxVolume)
                Text(SettingsItem.forcesMaxVolume.detail ?? "")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryInk)
            }
        }
    }

    private func option<Value>(_ keyPath: WritableKeyPath<OutputOptions, Value>, uid: String) -> Binding<Value> {
        Binding {
            settings.outputOptions(for: uid)[keyPath: keyPath]
        } set: { value in
            var options = settings.outputOptions(for: uid)
            options[keyPath: keyPath] = value
            settings.setOutputOptions(options, for: uid)
        }
    }

    private var metersSection: some View {
        Section {
            Toggle(SettingsItem.waveform.title, isOn: $settings.showsWaveform)
                .settingsAnchor(.waveform)
            Toggle(SettingsItem.vuMeter.title, isOn: $settings.showsVUMeter)
                .settingsAnchor(.vuMeter)
            Text(SettingsItem.waveform.detail ?? "")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryInk)
            Picker(SettingsItem.vuReference.title, selection: $settings.vuReference) {
                ForEach(VUReference.allChoices) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            .disabled(!settings.showsVUMeter)
            .settingsAnchor(.vuReference)
            Text(SettingsItem.vuReference.detail ?? "")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryInk)
        }
    }

    private var reviewSection: some View {
        Section(SettingsItem.review.title) {
            LabeledContent("手動連結") { FormValue(String(localized: "\(review.decisions.links.count) 首")) }
            LabeledContent("標記為僅本地") { FormValue(String(localized: "\(review.decisions.localOnly.count) 首")) }
            HStack {
                Button("前往校閱") { navigation.open(.unmatched) }
                Button("清除所有校閱…") { isConfirmingClear = true }
                    .disabled(review.decisions.isEmpty)
            }
            .settingsAnchor(.review)
            .confirmationDialog("清除所有手動連結與「僅本地」標記？", isPresented: $isConfirmingClear) {
                Button("清除", role: .destructive) { review.clearAll() }
            } message: {
                Text("這些曲目會回到未匹配清單。音檔與 Apple Music 資料庫都不受影響。")
            }
        }
    }

    private var appleMusicSection: some View {
        Section {
            HStack {
                Button(SettingsItem.sync.title) { playlists.sync() }
                    .disabled(playlists.syncState == .syncing)
                Spacer()
                if let lastSynced = playlists.lastSynced {
                    Text("上次同步 \(lastSynced.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondaryInk)
                }
            }
            .settingsAnchor(.sync)
            if case .failed(let reason) = playlists.syncState {
                Text(reason)
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
            }
            Toggle(SettingsItem.musicPlayback.title, isOn: $settings.showsMusicPlayback)
                .settingsAnchor(.musicPlayback)
            Text(SettingsItem.musicPlayback.detail ?? "")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryInk)
            Toggle(SettingsItem.autoplay.title, isOn: $settings.followsMusicAutoplay)
                .settingsAnchor(.autoplay)
            Text(SettingsItem.autoplay.detail ?? "")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryInk)
            Toggle(SettingsItem.hogMode.title, isOn: $settings.usesHogBridge)
                .disabled(!StreamBridgeClient.isInstalled)
                .settingsAnchor(.hogMode)
            HogModeDetail()
            if StreamRateMatcher.isLosslessSwitcherRunning {
                Text("LosslessSwitcher 正在執行，串流的取樣率切換交給它處理。")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryInk)
            }
            Toggle(SettingsItem.verifiesStream.title, isOn: $settings.verifiesStreamSamples)
                .settingsAnchor(.verifiesStream)
            Text(SettingsItem.verifiesStream.detail ?? "")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryInk)
        }
    }

    private var shortcutsSection: some View {
        Section {
            ForEach(Array(SettingsCatalog.shortcuts.enumerated()), id: \.offset) { index, shortcut in
                LabeledContent(String(localized: shortcut.title)) {
                    Text(String(localized: shortcut.keys)).foregroundStyle(Theme.secondaryInk).monospaced()
                }
                .settingsAnchor(SettingsCatalog.shortcutID(index))
            }
        }
    }

    private var aboutSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                BrandBanner()
                    .clipShape(RoundedRectangle(cornerRadius: Theme.artworkRadius, style: .continuous))
                Text("LosslessCompanion \(version)")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryInk)
                Link(Self.contactEmail, destination: URL(string: "mailto:\(Self.contactEmail)")!)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.link)
            }
            .settingsAnchor(.about)
            Toggle(SettingsItem.updates.title, isOn: $settings.checksForUpdates)
                .settingsAnchor(.updates)
                .onChange(of: settings.checksForUpdates) { UpdateManager.shared.setChecksAutomatically(settings.checksForUpdates) }
            Text(SettingsItem.updates.detail ?? "")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryInk)
            UpdateCheckRow()
        }
    }

    private func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "加入")
        panel.message = String(localized: "選擇要加入音樂庫的資料夾")
        guard panel.runModal() == .OK else { return }
        let added = panel.urls.map(\.path).filter { !library.folders.contains($0) }
        if !added.isEmpty { library.setFolders(library.folders + added) }
    }
}

// MARK: - 目錄與搜尋

/// 設定的分類，順序就是目錄的順序
enum SettingsCategory: String, CaseIterable, Identifiable {
    case library
    case appearance
    case playback
    case meters
    case appleMusic
    case review
    case shortcuts
    case support
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library: return String(localized: "音樂庫")
        case .appearance: return String(localized: "外觀與語言")
        case .playback: return String(localized: "播放與輸出")
        case .meters: return String(localized: "波形與 VU 錶")
        case .appleMusic: return String(localized: "Apple Music")
        case .review: return String(localized: "校閱與整理")
        case .shortcuts: return String(localized: "快捷鍵")
        case .support: return String(localized: "支援")
        case .about: return String(localized: "關於")
        }
    }

    var systemImage: String {
        switch self {
        case .library: return "music.note.house"
        case .appearance: return "paintpalette"
        case .playback: return "hifispeaker"
        case .meters: return "waveform"
        case .appleMusic: return "music.note"
        case .review: return "checklist"
        case .shortcuts: return "keyboard"
        case .support: return "questionmark.circle"
        case .about: return "info.circle"
        }
    }
}

/// 可以搜尋、可以捲到的設定。標題與說明只寫在這裡，畫面和搜尋共用同一份文字
enum SettingsItem: String, CaseIterable {
    case folders, artwork
    case theme, colorScheme, language
    case outputDevice, defaultSource, keepsRunning, trackNotifications, lockIn, dacVolume, forcesMaxVolume
    case waveform, vuMeter, vuReference
    case sync, musicPlayback, autoplay, hogMode, verifiesStream
    case review, organizeHistory
    case about, updates

    var category: SettingsCategory {
        switch self {
        case .folders, .artwork: return .library
        case .theme, .colorScheme, .language: return .appearance
        case .outputDevice, .defaultSource, .keepsRunning, .trackNotifications, .lockIn, .dacVolume, .forcesMaxVolume:
            return .playback
        case .waveform, .vuMeter, .vuReference: return .meters
        case .sync, .musicPlayback, .autoplay, .hogMode, .verifiesStream: return .appleMusic
        case .review, .organizeHistory: return .review
        case .about, .updates: return .about
        }
    }

    var title: String {
        switch self {
        case .folders: return String(localized: "本地音樂資料夾")
        case .artwork: return String(localized: "重新讀取所有封面")
        case .theme: return String(localized: "主題")
        case .colorScheme: return String(localized: "配色")
        case .language: return String(localized: "語言")
        case .outputDevice: return String(localized: "獨佔輸出裝置")
        case .defaultSource: return String(localized: "預設播放來源")
        case .keepsRunning: return String(localized: "關閉視窗後繼續在背景執行")
        case .trackNotifications: return String(localized: "背景播放時顯示歌曲通知")
        case .lockIn: return String(localized: "切換取樣率後等待")
        case .dacVolume: return String(localized: "DAC 音量")
        case .forcesMaxVolume: return String(localized: "播放時固定為 100%")
        case .waveform: return String(localized: "顯示響度波形")
        case .vuMeter: return String(localized: "顯示 VU 錶")
        case .vuReference: return String(localized: "VU 錶 0 VU 基準")
        case .sync: return String(localized: "立即同步播放列表")
        case .musicPlayback: return String(localized: "顯示直接在 Apple Music 播放的歌")
        case .autoplay: return String(localized: "跟隨 Apple Music 自動播放")
        case .hogMode: return String(localized: "Hog 模式")
        case .verifiesStream: return String(localized: "驗證串流樣本")
        case .review: return String(localized: "未匹配校閱")
        case .organizeHistory: return String(localized: "檔案整理紀錄")
        case .about: return String(localized: "關於")
        case .updates: return String(localized: "自動檢查更新")
        }
    }

    /// 畫面上寫在這一項下面的說明
    var detail: String? {
        switch self {
        case .folders:
            return String(localized: "會讀取這些資料夾與裡面所有子資料夾的音檔。不能以 Bit-Perfect 播放的檔案會隱藏。")
        case .artwork:
            return String(localized: "更換過檔案裡的封面後使用")
        case .theme:
            return String(localized: "每個主題都有淺色與深色版本，用「配色」切換。")
        case .keepsRunning:
            return String(localized: "開啟時，Apple Music 播放串流仍會自動切換 DAC 取樣率。關閉後，關掉視窗就會結束 App。")
        case .trackNotifications:
            return String(localized: "App 不在前景時，每換一首歌就在螢幕右上角顯示歌名、歌手與專輯封面，點一下回到 App。")
        case .lockIn:
            return String(localized: "歌曲開頭被切掉時調長。這段靜音送在音樂之前，不影響 Bit-Perfect。")
        case .forcesMaxVolume:
            return String(localized: "macOS 音量滑桿控制的是 DAC 自己的音量，不是 100% 時 DAC 可能會縮放數位訊號。開啟後本地與 Apple Music 播放時都拉到最大，停止時還原；串流的大小聲用播放列的滑桿調整。DAC 直接推耳機或主動喇叭時聲音會突然變大，請先確認後級音量。")
        case .waveform, .vuMeter:
            return String(localized: "本地歌曲第一次播放時會在背景讀檔分析響度，不影響播放。Apple Music 串流沒辦法事先分析，波形會邊聽邊記下來，還沒聽過的部分是細線，下次播放直接顯示。結果存在快取。串流的波形與 VU 錶需要「僅限系統錄音」權限。Hog 模式沒有這個權限也能用，只是要等幾秒。")
        case .vuReference:
            return String(localized: "依歌曲校準：0 VU 對在每首歌副歌的音量再高 2 dB，看得出一首歌裡的起伏，但不能比較歌與歌。固定基準：指針代表實際電平，可以比較不同歌曲哪首比較大聲；母帶很大聲的歌在 −18 dBFS 會常頂到 +3。")
        case .musicPlayback:
            return String(localized: "開啟時，你在 Apple Music 選的歌會顯示在播放列、播放視窗與 Dock 選單，換歌、暫停與進度都會同步。只影響顯示，不影響音質：開或關，聲音走的路徑都一樣。")
        case .autoplay:
            return String(localized: "開啟時，佇列的最後一首播完後，Apple Music 自動接著播的歌會顯示在播放列，DAC 取樣率照樣跟著每首歌切換。關閉時，最後一首播完就暫停 Apple Music。")
        case .hogMode:
            return String(localized: "Apple Music 輸出到虛擬裝置，由本 App 獨佔 DAC 原樣轉送，取樣率跟著每首歌切換。Music 停止 10 分鐘後交還 DAC。")
        case .verifiesStream:
            return String(localized: "檢查 Music 的輸出有沒有被改動。需要系統音訊錄音權限，只計算，不儲存音訊。")
        case .updates:
            return String(localized: "每 12 小時向 GitHub 讀取一次公開的版本清單。有新版時，側邊欄的「設定」旁邊會出現版本號；按下更新才會下載與重新啟動。")
        case .colorScheme, .language, .outputDevice, .defaultSource, .dacVolume, .sync, .review, .organizeHistory, .about:
            return nil
        }
    }

    /// 不顯示在說明裡、但搜尋得到的文字：選項名稱、按鈕與只在特定情況出現的提示
    var keywords: [String] {
        switch self {
        case .folders: return [String(localized: "加入資料夾…"), String(localized: "重新掃描")]
        case .artwork: return [String(localized: "封面")]
        case .theme: return ColorTheme.allCases.map(\.title)
        case .colorScheme: return AppearanceMode.allCases.map(\.title)
        case .language:
            return AppLanguage.allCases.map(\.title) + [String(localized: "重新開啟 App 後才會換成新的語言，目前的播放會停止。")]
        case .outputDevice: return [String(localized: "跟隨系統預設")]
        case .defaultSource: return RoutePreference.allCases.flatMap { [$0.title, $0.detail] }
        case .vuReference: return VUReference.allChoices.map(\.title)
        case .hogMode:
            return [String(localized: "需要先安裝 LosslessCompanion Bridge 虛擬裝置。"),
                    String(localized: "LosslessSwitcher 正在執行，串流的取樣率切換交給它處理。")]
        case .review:
            return [String(localized: "手動連結"), String(localized: "標記為僅本地"), String(localized: "前往校閱"),
                    String(localized: "清除所有校閱…")]
        case .organizeHistory: return [String(localized: "復原")]
        case .about: return ["LosslessCompanion"]
        case .updates: return [String(localized: "檢查更新…"), "GitHub"]
        case .autoplay: return ["Autoplay"]
        case .trackNotifications: return [String(localized: "macOS 的通知設定關閉了 LosslessCompanion，要先在系統設定中允許。")]
        case .keepsRunning, .lockIn, .dacVolume, .forcesMaxVolume, .waveform, .vuMeter, .sync, .musicPlayback, .verifiesStream:
            return []
        }
    }

    /// 獨佔設定跟著目前的輸出裝置，沒有裝置時這幾列不存在
    var needsOutputDevice: Bool {
        [.lockIn, .dacVolume, .forcesMaxVolume].contains(self)
    }
}

/// 目錄搜尋的一筆結果，也是設定頁捲動的目標
struct SettingsEntry: Identifiable, Hashable {
    let id: String
    let category: SettingsCategory
    let title: String
    let detail: String?
    let keywords: [String]
    let needsOutputDevice: Bool
    /// 標題、說明、關鍵字與分類名稱正規化後的文字
    let searchKey: String
    let titleKey: String

    init(id: String, category: SettingsCategory, title: String, detail: String?, keywords: [String] = [],
         needsOutputDevice: Bool = false) {
        self.id = id
        self.category = category
        self.title = title
        self.detail = detail
        self.keywords = keywords
        self.needsOutputDevice = needsOutputDevice
        titleKey = SearchText.normalize(title)
        searchKey = SearchText.normalize(([title, detail ?? "", category.title] + keywords).joined(separator: "\n"))
    }
}

enum SettingsDirectoryItem: Hashable {
    case category(SettingsCategory)
    case entry(String)
}

enum SettingsCatalog {
    static let shortcuts: [(title: String.LocalizationValue, keys: String.LocalizationValue)] = [
        ("播放／暫停", "空白鍵"), ("下一首", "⌘→"), ("上一首", "⌘←"),
        ("快轉 10 秒", "⌥⌘→"), ("倒轉 10 秒", "⌥⌘←"), ("停止", "⌘."),
        ("切換重複模式", "⌘R"), ("前往目前歌曲", "⌘L"), ("顯示／隱藏佇列", "⌥⌘U"),
        ("首頁", "⌘1"), ("歌手", "⌘2"), ("專輯", "⌘3"), ("歌曲", "⌘4"), ("收件匣", "⌘5"),
        ("搜尋", "⌘F"), ("返回", "⌘["), ("設定", "⌘,"),
    ]

    static func shortcutID(_ index: Int) -> String { "shortcut.\(index)" }

    /// 依目錄順序排好。語言要重新開啟 App 才會換，文字算一次就好
    static let entries: [SettingsEntry] = SettingsCategory.allCases.flatMap { category -> [SettingsEntry] in
        let items = SettingsItem.allCases.filter { $0.category == category }.map { item in
            SettingsEntry(id: item.rawValue, category: category, title: item.title, detail: item.detail,
                          keywords: item.keywords, needsOutputDevice: item.needsOutputDevice)
        }
        if category == .support { return SupportTopic.allCases.map(\.entry) }
        guard category == .shortcuts else { return items }
        return items + shortcuts.enumerated().map { index, shortcut in
            let keys = String(localized: shortcut.keys)
            return SettingsEntry(id: shortcutID(index), category: .shortcuts, title: String(localized: shortcut.title),
                                 detail: nil, keywords: [keys])
        }
    }

    private static let entriesByID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })

    static func entry(id: String) -> SettingsEntry? { entriesByID[id] }

    static func entry(for item: SettingsItem) -> SettingsEntry { entriesByID[item.rawValue]! }

    /// 每個詞都要出現在標題、說明、關鍵字或分類名稱裡，規則和側欄搜尋相同。結果依目錄順序
    static func search(_ query: String, hasOutputDevice: Bool) -> [SettingsEntry] {
        let tokens = SearchText.tokens(of: query)
        guard !tokens.isEmpty else { return [] }
        return entries.filter { entry in
            (hasOutputDevice || !entry.needsOutputDevice) && tokens.allSatisfy(entry.searchKey.contains)
        }
    }
}

/// 搜尋結果的一列：標題沒有包含所有詞時，下面多一行說明，看得出是哪裡符合
private struct SettingsResultRow: View {
    let entry: SettingsEntry
    let query: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(entry.title)
                .lineLimit(1)
            if let context {
                Text(context)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.solidSecondaryInk)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, context == nil ? 0 : 3)
    }

    private var context: String? {
        let tokens = SearchText.tokens(of: query)
        guard !tokens.allSatisfy(entry.titleKey.contains) else { return nil }
        let candidates = [entry.detail].compactMap { $0 } + entry.keywords
        return candidates.first { text in
            let key = SearchText.normalize(text)
            return tokens.contains(where: key.contains)
        }
    }
}

extension EnvironmentValues {
    /// 設定頁正在短暫標出的那一列
    @Entry var settingsHighlight: String? = nil
}

extension View {
    /// 設定頁的一列：搜尋結果捲到這裡，並短暫畫上選取底色
    func settingsAnchor(_ item: SettingsItem) -> some View {
        settingsAnchor(item.rawValue)
    }

    func settingsAnchor(_ id: String) -> some View {
        modifier(SettingsAnchor(id: id))
    }
}

private struct SettingsAnchor: ViewModifier {
    let id: String

    @Environment(\.settingsHighlight) private var highlighted

    func body(content: Content) -> some View {
        content
            .id(id)
            .background {
                RoundedRectangle(cornerRadius: Theme.selectionRadius, style: .continuous)
                    .fill(Theme.selection)
                    .padding(.horizontal, -6)
                    .padding(.vertical, -4)
                    .opacity(highlighted == id ? 1 : 0)
            }
    }
}

/// Debug 預覽用：LC_PREVIEW_SETTINGS_QUERY 預先填入設定搜尋，LC_PREVIEW_SETTINGS_REVEAL 捲到並標出某一項，
/// LC_PREVIEW_SETTINGS_ALLHISTORY 直接展開全部的整理紀錄與支援的答案。正式版沒有作用
enum PreviewSettings {
    static var query: String { value("LC_PREVIEW_SETTINGS_QUERY") ?? "" }
    static var revealed: String? { value("LC_PREVIEW_SETTINGS_REVEAL") }
    static var showsAllHistory: Bool { value("LC_PREVIEW_SETTINGS_ALLHISTORY") != nil }
    /// 截圖要在標記淡出前拍到
    static var keepsHighlight: Bool { revealed != nil }

    private static func value(_ name: String) -> String? {
        #if DEBUG
        return ProcessInfo.processInfo.environment[name]
        #else
        return nil
        #endif
    }
}

private struct FolderRow: View {
    let folder: String
    let canRemove: Bool
    let onRemove: () -> Void

    @EnvironmentObject private var library: LocalLibrary

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder")
                .foregroundStyle(Theme.secondaryInk)
            VStack(alignment: .leading, spacing: 1) {
                Text(folder)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Group {
                    if library.isReachable(folder) {
                        Text("\(library.trackCount(in: folder)) 首")
                    }
                    else {
                        Text("目前無法讀取，保留上次的索引")
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryInk)
            }
            Spacer()
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)])
            } label: {
                Image(systemName: "arrow.up.forward.app")
            }
            .buttonStyle(IconButtonStyle())
            .foregroundStyle(Theme.secondaryInk)
            .help("在 Finder 中顯示")
            .accessibilityLabel("在 Finder 中顯示")
            Button("移除", action: onRemove)
                .disabled(!canRemove)
        }
    }
}

/// 開關打開了，但 macOS 的通知設定擋掉了本 App：說明原因並帶到系統設定
private struct NotificationPermissionHint: View {
    var body: some View {
        HStack {
            Text("macOS 的通知設定關閉了 LosslessCompanion，要先在系統設定中允許。")
                .font(.system(size: 11))
                .foregroundStyle(Color.orange)
            Spacer()
            Button("打開通知設定") {
                let id = Bundle.main.bundleIdentifier ?? ""
                if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }
}

/// 設定列右邊的數值
private struct FormValue: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View { Text(text).foregroundStyle(Theme.formValue) }
}

/// 橋接的狀態每半秒變一次，獨立出來，整頁設定才不會跟著重算
private struct HogModeDetail: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var stream = AppModel.shared.stream

    var body: some View {
        let text = model.bridgeSummary ?? SettingsItem.hogMode.detail ?? ""
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(model.bridgeProblem == nil ? Theme.secondaryInk : Color.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .swaps(on: text, alignment: .leading)
    }
}
