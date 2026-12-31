//
//  OrganizeViews.swift
//  LosslessCompanion
//
//  本地檔案整理：改檔名與套用 Apple Music 資料、合併專輯、打包匯出。
//  都先列出會發生什麼，按下去才動到檔案，做完可以從提示或設定頁復原。
//

import AppKit
import SwiftUI

struct OrganizeSheetRequest: Identifiable {
    let id = UUID()
    let title: String
    let tracks: [LibraryTrack]
}

struct AlbumMergeSheetRequest: Identifiable {
    let id = UUID()
    let album: AlbumGroup
}

struct ExportSheetRequest: Identifiable {
    let id = UUID()
    let title: String
    let albums: [AlbumGroup]
}

/// 專輯右鍵與 ⋯ 選單共用
struct AlbumFileActions: View {
    let album: AlbumGroup

    @EnvironmentObject private var navigation: NavigationModel
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Button("整理檔案…") { navigation.organizeRequest = OrganizeSheetRequest(title: album.title, tracks: album.tracks) }
        Button("合併專輯…") { navigation.mergeRequest = AlbumMergeSheetRequest(album: album) }
        if model.albumMerges.merges.merge(containing: album.id) != nil {
            Button("取消合併") { model.albumMerges.split(target: album.id) }
        }
        Button("輸出打包…") { navigation.exportRequest = ExportSheetRequest(title: album.title, albums: [album]) }
        FolderPlaylistMenu(folder: album.folder)
    }
}

/// 列出這個資料夾與上面幾層，例如專輯資料夾、歌手資料夾
struct FolderPlaylistMenu: View {
    let folder: String

    @EnvironmentObject private var model: AppModel

    var body: some View {
        let choices = model.folderChoices(for: folder)
        if choices.count == 1 {
            Button("建立資料夾播放列表") { model.openFolderPlaylist(for: choices[0]) }
        }
        else if choices.count > 1 {
            Menu("建立資料夾播放列表") {
                ForEach(choices, id: \.self) { choice in
                    Button(URL(fileURLWithPath: choice).lastPathComponent) { model.openFolderPlaylist(for: choice) }
                }
            }
        }
    }
}

/// 頁面上的打包鍵，範圍就是這一頁正在顯示的專輯
struct ExportPageButton: View {
    let title: String
    let albums: [AlbumGroup]

    @EnvironmentObject private var navigation: NavigationModel

    var body: some View {
        Button {
            navigation.exportRequest = ExportSheetRequest(title: title, albums: albums)
        } label: {
            Label("輸出打包", systemImage: "shippingbox")
        }
        .buttonStyle(QuietButtonStyle())
        .disabled(albums.isEmpty)
        .help("把這一頁的 \(albums.count) 張專輯打包成 ZIP")
    }
}

private struct SheetHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryInk)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Music 記的是檔案位置，改名或搬移後它可能會顯示找不到檔案
private struct MusicFileWarning: View {
    let paths: [String]

    @EnvironmentObject private var model: AppModel

    var body: some View {
        let count = model.musicFileCount(in: paths)
        if count > 0 {
            Label("有 \(count) 個檔案也在 Apple Music 資料庫裡，改名或搬移後 Music 可能會找不到它們", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
                .transition(.row)
        }
    }
}

// MARK: - Rename and tags

struct OrganizeSheet: View {
    let request: OrganizeSheetRequest

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var source = OrganizeSource.appleMusic
    @State private var template: FileNameTemplate
    @State private var writesTags = true
    @State private var excluded = Set<String>()
    @State private var editedNames = [String: String]()
    @State private var progress: (done: Int, total: Int)?
    @State private var errorMessage: String?
    @State private var failures = [String]()

    init(request: OrganizeSheetRequest) {
        self.request = request
        _template = State(initialValue: OrganizePlanner.defaultTemplate(for: request.tracks))
    }

    private var matchedCount: Int {
        request.tracks.filter { model.appleEntries[$0.path] != nil }.count
    }

    private var rows: [OrganizeRow] {
        OrganizePlanner.rows(for: request.tracks, apple: model.appleEntries, source: source, template: template)
    }

    private func name(of row: OrganizeRow) -> String {
        editedNames[row.id] ?? row.stem
    }

    private func moves(_ rows: [OrganizeRow]) -> [FileMove] {
        OrganizePlanner.moves(for: rows.filter { !excluded.contains($0.id) }, names: editedNames)
    }

    private func tags(_ rows: [OrganizeRow]) -> [(path: String, update: TagUpdate)] {
        guard writesTags, source == .appleMusic else { return [] }
        return OrganizePlanner.tags(for: rows.filter { !excluded.contains($0.id) })
    }

    var body: some View {
        let rows = self.rows
        let moves = self.moves(rows)
        let tags = self.tags(rows)
        // 開始之後檔案一個一個改名，原來的計畫當然對不上了
        let planError = progress == nil ? self.planError(moves) : nil
        let notices = [errorMessage ?? planError ?? "", "\(model.musicFileCount(in: moves.map(\.from)) > 0)", "\(failures.count)", "\(source)"]
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                SheetHeader(title: String(localized: "整理檔案"), subtitle: request.title)
                controls
            }
            .padding(16)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        rowView(row, index: index)
                    }
                }
                .padding(.vertical, 6)
                // 列不跟著下面的提示一起移動
                .transaction { $0.animation = nil }
            }
            // 換資料來源時檔名整份換掉，用淡的
            .fadesIn(on: source)
            Divider()
            footer(moves: moves, tags: tags, planError: planError)
        }
        .animation(Motion.unlessKeyboard(Motion.reveal).flatMap(Motion.moving), value: notices)
        .frame(width: 780, height: 620)
        .disabled(progress != nil)
        .onAppear {
            if matchedCount == 0 { source = .fileTags }
            model.refreshMusicFiles()
        }
    }

    private func planError(_ moves: [FileMove]) -> String? {
        if model.isInQueue(Set(request.tracks.map(\.path))) { return OrganizeError.inQueue.errorDescription }
        do {
            _ = try MovePlan(moves: moves)
            return nil
        }
        catch {
            return error.localizedDescription
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            HStack(spacing: 8) {
                Text("資料來源")
                SegmentedPicker("資料來源", selection: $source, options: OrganizeSource.allCases, label: \.title)
            }
            .disabled(matchedCount == 0)
            .opacity(matchedCount == 0 ? 0.5 : 1)
            Picker("檔名格式", selection: $template) {
                ForEach(FileNameTemplate.allCases) { Text($0.label).tag($0) }
            }
            .fixedSize()
            Text(source == .appleMusic ? "\(matchedCount) / \(request.tracks.count) 首有 Apple Music 資料" : "用檔案標籤組成檔名")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryInk)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .swaps(on: source, alignment: .trailing)
        }
        .onChange(of: source) { editedNames = [:] }
        .onChange(of: template) { editedNames = [:] }
    }

    private func rowView(_ row: OrganizeRow, index: Int) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("套用", isOn: Binding(
                get: { !excluded.contains(row.id) },
                set: { isOn in
                    if isOn { excluded.remove(row.id) }
                    else { excluded.insert(row.id) }
                }))
                .toggleStyle(DrawnCheckboxStyle(showsLabel: false))
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.track.url.lastPathComponent)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 2) {
                    TextField("檔名", text: Binding(get: { name(of: row) }, set: { editedNames[row.id] = $0 }))
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                    Text("." + row.track.url.pathExtension)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondaryInk)
                }
                if source == .appleMusic, writesTags, !row.changes.isEmpty {
                    Text(row.changes.joined(separator: "　"))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondaryInk)
                        .lineLimit(1)
                        .help(row.changes.joined(separator: "\n"))
                }
            }
            .opacity(excluded.contains(row.id) ? 0.4 : 1)
            .animation(Motion.unlessKeyboard(Motion.hover), value: excluded.contains(row.id))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(index.isMultiple(of: 2) ? Theme.ink.opacity(0.03) : .clear)
    }

    private func footer(moves: [FileMove], tags: [(path: String, update: TagUpdate)], planError: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if source == .appleMusic {
                Toggle("同時把 Apple Music 的資料寫入檔案標籤", isOn: $writesTags)
                    .toggleStyle(DrawnCheckboxStyle())
                    .font(.system(size: 13))
                    .transition(.row)
            }
            if let message = errorMessage ?? planError {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .transition(.row)
            }
            MusicFileWarning(paths: moves.map(\.from))
            if !failures.isEmpty {
                ScrollView {
                    Text(failures.joined(separator: "\n"))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryInk)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 70)
                .transition(.row)
            }
            HStack {
                ZStack(alignment: .leading) {
                    if let progress {
                        ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                            .frame(width: 180)
                    }
                    else {
                        Text(summary(moves: moves, tags: tags))
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.secondaryInk)
                            .rewords(on: summary(moves: moves, tags: tags))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // 只有數字變時原地淡過去；句子多了或少了一段時整句換掉，長短不同的句子疊在一起看不清楚
                .swaps(on: [progress != nil, moves.isEmpty, tags.isEmpty], alignment: .leading)
                Button(failures.isEmpty ? "取消" : "關閉") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                DefaultActionButton("套用") { apply(moves: moves, tags: tags) }
                    .disabled(planError != nil || (moves.isEmpty && tags.isEmpty))
            }
        }
        .padding(16)
    }

    private func summary(moves: [FileMove], tags: [(path: String, update: TagUpdate)]) -> String {
        var parts = [String]()
        if !moves.isEmpty { parts.append(String(localized: "改名 \(moves.count) 個檔案")) }
        if !tags.isEmpty { parts.append(String(localized: "寫入 \(tags.count) 首標籤")) }
        return parts.isEmpty ? String(localized: "沒有需要改動的項目") : parts.joined(separator: String(localized: "，")) + String(localized: "。音訊內容不變，可以復原。")
    }

    private func apply(moves: [FileMove], tags: [(path: String, update: TagUpdate)]) {
        errorMessage = nil
        failures = []
        progress = (0, moves.count + tags.count)
        var request = OrganizeRequest(title: String(localized: "整理《\(request.title)》"))
        request.moves = moves
        request.tags = tags
        model.organize(request, progress: { done, total in progress = (done, total) }) { result in
            switch result {
            case .success(let outcome) where outcome.failures.isEmpty:
                // 進度留著：退場的途中不要再換回按下之前的說明
                dismiss()
            case .success(let outcome):
                progress = nil
                failures = outcome.failures
            case .failure(let error):
                progress = nil
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Merge

struct AlbumMergeSheet: View {
    let request: AlbumMergeSheetRequest

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var query = ""
    @State private var selected = Set<String>()
    @State private var movesFiles = false
    @State private var isRunning = false
    @State private var errorMessage: String?

    private static let rowLimit = 80

    init(request: AlbumMergeSheetRequest) {
        self.request = request
        _title = State(initialValue: request.album.title)
    }

    private var candidates: [AlbumGroup] {
        let all = AlbumMergePlanner.candidates(for: request.album, in: model.albums)
        let tokens = SearchText.tokens(of: query)
        guard !tokens.isEmpty else { return Array(all.prefix(Self.rowLimit)) }
        return Array(all.filter { album in
            let key = SearchText.normalize(album.title + "\n" + album.artist + "\n" + album.folder)
            return tokens.allSatisfy(key.contains)
        }.prefix(Self.rowLimit))
    }

    private var chosen: [AlbumGroup] {
        model.albums.filter { selected.contains($0.id) }
    }

    private var duplicates: Int {
        AlbumMergePlanner.duplicateCount(in: [request.album] + chosen)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                SheetHeader(title: String(localized: "合併專輯"), subtitle: request.album.folder)
                LabeledContent("合併後的名稱") {
                    TextField("專輯名稱", text: $title)
                        .textFieldStyle(.roundedBorder)
                }
                .font(.system(size: 13))
                PlaylistSearchField(text: $query, prompt: "搜尋專輯、歌手或資料夾", width: nil, clearsOnEscape: false)
            }
            .padding(16)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(candidates) { album in
                        candidateRow(album)
                    }
                }
            }
            Divider()
            footer
        }
        .animation(Motion.unlessKeyboard(Motion.reveal).flatMap(Motion.moving), value: notices)
        .frame(width: 620, height: 600)
        .disabled(isRunning)
        .onAppear { model.refreshMusicFiles() }
    }

    private func candidateRow(_ album: AlbumGroup) -> some View {
        Button {
            if selected.remove(album.id) == nil { selected.insert(album.id) }
        } label: {
            HStack(spacing: 11) {
                DrawnCheck(isOn: selected.contains(album.id), isRound: true, side: 17)
                ArtworkView(source: .local(album.representative), side: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text(album.title)
                        .font(.system(size: 13))
                        .lineLimit(1)
                    Text("\(album.artist)，\(album.tracks.count) 首，\(URL(fileURLWithPath: album.folder).lastPathComponent)")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 52)
        }
        .buttonStyle(RowButtonStyle())
        .padding(.horizontal, 8)
        .accessibilityAddTraits(selected.contains(album.id) ? .isSelected : [])
    }

    /// 哪些提示正在顯示。出現與消失時展開收合，列表讓出位置
    private var notices: [String] {
        ["\(duplicates > 0 && !selected.isEmpty)", errorMessage ?? "",
         "\(movesFiles && model.musicFileCount(in: chosen.flatMap(\.tracks).map(\.path)) > 0)"]
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("同時把檔案搬到這張專輯的資料夾", isOn: $movesFiles)
                .toggleStyle(DrawnCheckboxStyle())
                .font(.system(size: 13))
                // 搬進去的檔案會和資料夾裡的其他專輯混在一起
                .disabled(request.album.sharesFolder)
            Text(request.album.sharesFolder ? "這個資料夾裡還有別張專輯，所以只合併 App 裡的顯示，檔案留在原位。"
                 : movesFiles ? "音軌或檔名重複時會放進 Disc 2 這類子資料夾，封面圖留在原處，不會刪除任何檔案。"
                            : "只改變 App 裡的顯示，檔案留在原位，隨時可以取消合併。")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryInk)
                .frame(maxWidth: .infinity, alignment: .leading)
                .swaps(on: movesFiles, alignment: .leading)
            if duplicates > 0, !selected.isEmpty {
                Label("有 \(duplicates) 首歌名重複，可能是同一張專輯的另一個版本，合併後會出現兩次", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .rewords(on: duplicates)
                    .transition(.row)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .transition(.row)
            }
            if movesFiles {
                MusicFileWarning(paths: chosen.flatMap(\.tracks).map(\.path))
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                DefaultActionButton("合併 \(selected.count) 張專輯", action: merge)
                    .rewords(on: selected.count)
                    .disabled(selected.isEmpty || title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
    }

    private func merge() {
        errorMessage = nil
        isRunning = true
        let name = title.trimmingCharacters(in: .whitespaces)
        model.merge(chosen, into: request.album, title: name == request.album.title ? nil : name, movesFiles: movesFiles) { result in
            isRunning = false
            switch result {
            case .success: dismiss()
            case .failure(let error): errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Export

struct ExportSheet: View {
    let request: ExportSheetRequest

    @EnvironmentObject private var playCounts: PlayCountStore
    @Environment(\.dismiss) private var dismiss
    @State private var job: ExportJob?

    var body: some View {
        Group {
            if let job {
                ExportPanel(job: job, request: request) { dismiss() }
                    .fadesInOnAppear()
            }
            else {
                LateSpinner(isLoading: true, isOnCover: false)
                    .frame(maxWidth: .infinity, minHeight: 150)
            }
        }
        .frame(width: 460)
        .task {
            let albums = request.albums
            let records = playCounts.records
            let entries = await Task.detached(priority: .userInitiated) {
                ExportPlanner.entries(for: albums, playCounts: records)
            }.value
            job = ExportJob(entries: entries)
        }
    }
}

private struct ExportPanel: View {
    @ObservedObject var job: ExportJob
    let request: ExportSheetRequest
    let onClose: () -> Void

    private var trackCount: Int {
        request.albums.reduce(0) { $0 + $1.tracks.count }
    }

    private var size: String {
        ByteCountFormatter.string(fromByteCount: Int64(job.totalSize), countStyle: .file)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetHeader(title: String(localized: "輸出打包"), subtitle: request.title)
            Text("\(request.albums.count) 張專輯，\(trackCount) 首歌曲，共 \(size)。音檔不壓縮也不轉檔，封面圖一起打包，並附上播放次數清單。")
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            // 進度和按鍵在同一列，開始、做完與失敗都不會改變面板的高度
            HStack(spacing: 12) {
                status
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                    .swaps(on: stage, alignment: .leading)
                HStack { buttons }
                    .fixedSize()
                    .swaps(on: buttonSet, alignment: .trailing)
            }
        }
        .padding(18)
    }

    /// 進行中與做完是同一個環，中途不換掉，才能從環收成勾
    private enum Stage: Hashable { case ready, progress, failed(String) }

    private var stage: Stage {
        switch job.state {
        case .ready: return .ready
        case .running, .finished: return .progress
        case .failed(let reason): return .failed(reason)
        }
    }

    private var buttonSet: Int {
        switch job.state {
        case .running: return 1
        case .finished: return 2
        case .ready, .failed: return 0
        }
    }

    @ViewBuilder
    private var status: some View {
        switch stage {
        case .progress:
            HStack(spacing: 8) {
                ProgressCheck(fraction: job.fraction, isDone: finishedFile != nil)
                Group {
                    if let finishedFile { Text(finishedFile).lineLimit(1).truncationMode(.middle).help(finishedFile) }
                    else { Text(job.fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit() }
                }
                .font(.system(size: 13))
                .frame(maxWidth: .infinity, alignment: .leading)
                .swaps(on: finishedFile, alignment: .leading)
            }
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        case .ready:
            Color.clear.frame(height: 1)
        }
    }

    private var finishedFile: String? {
        if case .finished(let url) = job.state { return url.lastPathComponent }
        return nil
    }

    @ViewBuilder
    private var buttons: some View {
        switch job.state {
        case .running:
            Button("取消") { job.cancel() }
                .keyboardShortcut(.cancelAction)
        case .finished(let url):
            Button("在 Finder 中顯示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            DefaultActionButton("完成", action: onClose)
        case .ready, .failed:
            Button("取消", action: onClose)
                .keyboardShortcut(.cancelAction)
            DefaultActionButton("選擇位置並開始", action: start)
        }
    }

    private func start() {
        #if DEBUG
        // 預覽用：不開儲存面板，直接寫到這裡
        if let path = ProcessInfo.processInfo.environment["LC_PREVIEW_EXPORT"] { return job.start(destination: URL(fileURLWithPath: path)) }
        #endif
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = FileNamer.fileName(stem: request.title, extension: "zip")
        panel.prompt = String(localized: "export.save", defaultValue: "輸出")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        job.start(destination: url)
    }
}

// MARK: - Notice and history

/// 剛做完的整理，隨時可以一鍵退回去
struct OrganizeBanner: View {
    @EnvironmentObject private var model: AppModel
    @State private var errorMessage: String?

    var body: some View {
        if let record = model.organizeNotice {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle")
                    .foregroundStyle(Theme.secondaryInk)
                let message = errorMessage ?? "\(record.title)：\(record.summary)"
                Text(message)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .swaps(on: message, alignment: .leading)
                Button("復原") {
                    model.undo(record) { error in errorMessage = error?.localizedDescription }
                }
                .buttonStyle(SecondaryPillStyle(isCompact: true))
                BannerCloseButton(title: "關閉提示") {
                    errorMessage = nil
                    model.organizeNotice = nil
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Theme.ink.opacity(0.05))
            .transition(.row)
        }
    }
}

/// 整理紀錄先列最近的幾筆。紀錄最多保留 30 筆，所以按一次「更多」就全部列出來
enum OrganizeHistoryList {
    static let recentCount = 6

    static func visible(_ history: [OrganizeRecord], showsAll: Bool) -> [OrganizeRecord] {
        showsAll ? history : Array(history.prefix(recentCount))
    }
}

/// 設定頁的整理紀錄，提示關掉之後還能從這裡復原
struct OrganizeHistorySection: View {
    @EnvironmentObject private var organizer: LibraryOrganizer
    @EnvironmentObject private var model: AppModel
    @State private var errorMessage: String?
    /// 離開這個分類再回來時又從最近的幾筆開始
    @State private var showsAll = PreviewSettings.showsAllHistory

    var body: some View {
        let records = OrganizeHistoryList.visible(organizer.history, showsAll: showsAll)
        let hiddenCount = organizer.history.count - records.count
        Section(SettingsItem.organizeHistory.title) {
            if organizer.history.isEmpty {
                Text("還沒有整理過檔案")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryInk)
                    .settingsAnchor(.organizeHistory)
            }
            ForEach(records) { record in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(record.title)
                            .lineLimit(1)
                        Text("\(record.date.formatted(date: .abbreviated, time: .shortened))，\(record.summary)")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.secondaryInk)
                    }
                    Spacer()
                    Button("復原") {
                        model.undo(record) { error in errorMessage = error?.localizedDescription }
                    }
                }
                // 搜尋「檔案整理紀錄」時捲到第一筆
                .settingsAnchor(record.id == organizer.history.first?.id ? SettingsItem.organizeHistory.rawValue : "organize.\(record.id)")
            }
            if hiddenCount > 0 {
                ControlRow {
                    Button("更多") {
                        withAnimation(Motion.unlessKeyboard(Motion.reveal).flatMap(Motion.moving)) { showsAll = true }
                    }
                } trailing: {
                    Text("還有 \(hiddenCount) 筆")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondaryInk)
                }
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
            }
        }
    }
}
