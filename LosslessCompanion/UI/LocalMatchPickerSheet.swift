//
//  LocalMatchPickerSheet.swift
//  LosslessCompanion
//
//  從 Apple Music 歌曲挑一個本地檔案連結，和逐首校閱的方向相反。可以用歌曲資訊或檔案位置找，也可以直接從 Finder 選檔。
//  連結存進 MatchReviewStore，AppModel 會跟著重建對應。
//

import SwiftUI
import UniformTypeIdentifiers

struct LocalMatchRequest: Identifiable {
    let id = UUID()
    let entry: MusicPlaylistEntry
}

/// 要找的檔案用什麼找
enum LocalMatchSearchMode: CaseIterable {
    case song
    case location

    static var initial: LocalMatchSearchMode {
        #if DEBUG
        // 預覽用：直接打開檔案位置
        if ProcessInfo.processInfo.environment["LC_PREVIEW_MATCH_LOCATION"] != nil { return .location }
        #endif
        return .song
    }

    var title: String {
        switch self {
        case .song: String(localized: "歌曲資訊")
        case .location: String(localized: "檔案位置")
        }
    }

    var prompt: LocalizedStringKey {
        switch self {
        case .song: "搜尋本地音樂"
        case .location: "輸入資料夾、檔名，或貼上路徑"
        }
    }
}

struct LocalMatchPickerSheet: View {
    let request: LocalMatchRequest

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LocalLibrary
    @EnvironmentObject private var review: MatchReviewStore
    @Environment(\.dismiss) private var dismiss

    @State private var mode = LocalMatchSearchMode.initial
    @State private var query = PreviewQuery.initial
    @State private var candidates: LocalMatchCandidates?
    @State private var results = [LocalMatchCandidate]()
    /// 列出來的是同一張專輯的資料夾，不是找到的結果
    @State private var showsAlbumFolders = false
    @State private var chosen: ChosenFile?

    /// 從 Finder 選了還不能連結的檔案
    private struct ChosenFile {
        let url: URL
        var status: LocalLibrary.FileStatus
        /// 使用者同意掃描了，掃描到就直接連結
        var isWaiting = false
    }

    private var entry: MusicPlaylistEntry { request.entry }
    private var current: LocalMatch? { model.match(for: entry) }

    /// 搜尋欄一開始留空，先列出最相近的檔案：要手動配對的多半是歌名寫法不同
    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let current { currentLine(current).transition(.row) }
            searchRow
            resultList.fadesIn(on: mode)
            if let chosen { notice(chosen).transition(.row) }
            Divider()
            footer
        }
        .animation(Motion.unlessKeyboard(Motion.reveal).flatMap(Motion.moving), value: [current?.track.path, chosen?.url.path])
        .frame(width: 680, height: 600)
        .task { await load() }
        .onChange(of: query) {
            // 貼上完整路徑時一定是要找檔案位置
            if case .path = FileLocation(query) { mode = .location }
            refresh()
        }
        .onChange(of: mode) { refresh() }
        .onChange(of: library.tracks) {
            Task { await load() }
            linkIfScanned()
        }
        .onChange(of: library.isScanning) { _, isScanning in
            if !isScanning { linkIfScanned() }
        }
    }

    private func load() async {
        candidates = await model.localCandidates(for: entry)
        refresh()
    }

    private func refresh() {
        guard let candidates else { return }
        switch mode {
        case .song: results = candidates.search(query)
        case .location: results = FileLocation(query).map { candidates.search(location: $0) } ?? []
        }
        // 歌名翻譯過就沒有相近的候選，要找的檔案多半和同一張專輯的其他歌放在一起
        showsAlbumFolders = results.isEmpty && query.trimmingCharacters(in: .whitespaces).isEmpty
        if showsAlbumFolders { results = candidates.files(in: model.localFolders(near: entry)) }
    }

    private func link(_ track: LibraryTrack) {
        review.link(track, to: entry)
        dismiss()
    }

    // MARK: Finder

    private func chooseFile() {
        #if DEBUG
        // 預覽用：不開 Finder，直接當成選了這個檔案
        if let path = ProcessInfo.processInfo.environment["LC_PREVIEW_CHOOSE"] {
            let url = URL(fileURLWithPath: path)
            chosen = ChosenFile(url: url, status: library.status(ofFile: url))
            return
        }
        #endif
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.audio]
        panel.prompt = String(localized: "連結")
        panel.message = String(localized: "選擇「\(entry.title)」的本地檔案")
        let folder = model.localFolders(near: entry).sorted().first ?? library.folders.first
        panel.directoryURL = folder.map { URL(fileURLWithPath: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let status = library.status(ofFile: url)
        if case .playable(let track) = status { link(track) }
        else { chosen = ChosenFile(url: url, status: status) }
    }

    private func scanForChosenFile() {
        guard var file = chosen else { return }
        file.isWaiting = true
        chosen = file
        if file.status == .outside { library.setFolders(library.folders + [file.url.deletingLastPathComponent().path]) }
        else { library.rescan() }
    }

    private func linkIfScanned() {
        guard let file = chosen, file.isWaiting else { return }
        let status = library.status(ofFile: file.url)
        if case .playable(let track) = status { link(track) }
        // 掃描中先不下結論
        else if !library.isScanning { chosen = ChosenFile(url: file.url, status: status) }
    }

    // MARK: Layout

    private var header: some View {
        HStack(spacing: 14) {
            ArtworkView(source: .musicLibrary(trackID: entry.trackID), side: 72, radius: Theme.artworkRadius)
            VStack(alignment: .leading, spacing: 3) {
                Text("Apple Music")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.secondaryInk)
                Text(entry.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Text("\(entry.artist) — \(entry.album)")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryInk)
                    .lineLimit(1)
                Text(Format.time(entry.duration))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondaryInk)
            }
            Spacer(minLength: 8)
        }
        .padding(16)
    }

    private func currentLine(_ match: LocalMatch) -> some View {
        HStack(spacing: 8) {
            Text("目前配對")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.secondaryInk)
            Text(match.track.title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
            Text("\(match.track.artist) — \(match.track.album)")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryInk)
                .lineLimit(1)
            QualityBadge(rate: match.track.sampleRate, bits: match.track.bitsPerSample)
            Spacer(minLength: 8)
            if match.confidence == .manual {
                Button("取消連結") { review.undo(match.track.path) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Theme.ink.opacity(0.04))
        .help(match.track.path)
    }

    private var searchRow: some View {
        HStack(spacing: 10) {
            SegmentedPicker("搜尋方式", selection: $mode, options: LocalMatchSearchMode.allCases, label: \.title)
            PlaylistSearchField(text: $query, prompt: mode.prompt, width: nil, clearsOnEscape: false)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private var resultList: some View {
        if candidates == nil {
            // 不到一秒就好，先留白，不要閃一下轉圈
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        else if results.isEmpty {
            emptyState.emptyInk().frame(maxWidth: .infinity, maxHeight: .infinity).fadesInOnAppear()
        }
        else {
            let currentPath = current?.track.path
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if showsAlbumFolders {
                        Text("這張專輯其他歌曲所在的資料夾")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.secondaryInk)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                    }
                    ForEach(results) { candidate in
                        LocalCandidateRow(candidate: candidate, detail: detail(candidate), otherSong: otherSong(linkedTo: candidate.track),
                                          isCurrent: candidate.track.path == currentPath) { link(candidate.track) }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
            .fadesInOnAppear()
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        switch mode {
        case .song:
            ContentUnavailableView("找不到符合的本地音樂", systemImage: "music.note.list",
                                   description: Text("換個歌名或歌手試試，或改用檔案位置找。"))
        case .location where query.isEmpty:
            ContentUnavailableView("用檔案位置找", systemImage: "folder",
                                   description: Text("輸入資料夾或檔名的一部分，或貼上完整路徑。"))
        case .location:
            ContentUnavailableView("音樂資料夾裡沒有這個位置", systemImage: "folder",
                                   description: Text("檔案在別的地方時，可以從 Finder 選擇。"))
        }
    }

    /// 用什麼找就說明什麼：為什麼像，或檔案在哪裡
    private func detail(_ candidate: LocalMatchCandidate) -> String {
        switch mode {
        case .song where !showsAlbumFolders: MatchReason.summary(candidate.reasons)
        case .song, .location: FileLocation.displayPath(candidate.track.path, folders: library.folders)
        }
    }

    /// 一個檔案只能手動連結一首歌，改連結之前要先講清楚
    private func otherSong(linkedTo track: LibraryTrack) -> String? {
        guard let link = review.decisions.links[track.path], link.trackID != entry.trackID else { return nil }
        return link.title
    }

    private func notice(_ file: ChosenFile) -> some View {
        HStack(spacing: 10) {
            noticeText(file)
                .frame(maxWidth: .infinity, alignment: .leading)
                .swaps(on: "\(file.isWaiting) \(file.status)", alignment: .leading)
            Button {
                chosen = nil
            } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(IconButtonStyle(side: 20))
            .accessibilityLabel("關閉")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Theme.ink.opacity(0.04))
    }

    /// 開始掃描、掃描完還是不能連結時換過去
    private func noticeText(_ file: ChosenFile) -> some View {
        HStack(spacing: 10) {
            if file.isWaiting {
                ProgressView().controlSize(.small)
                Text("正在掃描「\(file.url.lastPathComponent)」，完成後會自動連結")
            }
            else {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.url.lastPathComponent)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(explanation(file.status))
                        .foregroundStyle(Theme.secondaryInk)
                }
            }
            Spacer(minLength: 8)
            if !file.isWaiting {
                switch file.status {
                case .outside: Button("加入這個資料夾") { scanForChosenFile() }
                case .unscanned: Button("重新掃描") { scanForChosenFile() }
                case .playable, .unplayable: EmptyView()
                }
            }
        }
    }

    private func explanation(_ status: LocalLibrary.FileStatus) -> String {
        switch status {
        case .outside: String(localized: "檔案不在音樂資料夾裡。加入它所在的資料夾並掃描後，就能連結。")
        case .unscanned: String(localized: "音樂庫還沒有這個檔案，重新掃描後就能連結。")
        case .unplayable(let reason): String(localized: "這個檔案不能以 Bit-Perfect 播放：\(reason)")
        case .playable: ""
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button("從 Finder 選擇…", action: chooseFile)
            Spacer()
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .controlSize(.regular)
        .padding(14)
    }
}

private struct LocalCandidateRow: View {
    let candidate: LocalMatchCandidate
    let detail: String
    /// 這個檔案已經手動連結到別首歌
    let otherSong: String?
    let isCurrent: Bool
    let onLink: () -> Void

    private var track: LibraryTrack { candidate.track }

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(source: .local(track), side: 44)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(track.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    if isCurrent {
                        OutlineTag(text: String(localized: "目前配對"))
                    }
                    else if candidate.isLikely {
                        OutlineTag(text: String(localized: "很可能"))
                    }
                }
                Text("\(track.artist) — \(track.album)")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryInk)
                    .lineLimit(1)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let otherSong {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("已連結到「\(otherSong)」，連結後改給這首歌")
                            .foregroundStyle(Theme.secondaryInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(.system(size: 11))
                }
            }
            Spacer(minLength: 8)
            QualityBadge(rate: track.sampleRate, bits: track.bitsPerSample)
            Text(Format.time(track.duration))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(Theme.secondaryInk)
            Button("連結", action: onLink)
                .buttonStyle(SecondaryPillStyle(isCompact: true))
                .disabled(isCurrent)
                .accessibilityLabel("連結到 \(track.title)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .hoverRow()
        .help(track.path)
        .contextMenu {
            Button("在 Finder 中顯示") { NSWorkspace.shared.activateFileViewerSelecting([track.url]) }
        }
    }
}
