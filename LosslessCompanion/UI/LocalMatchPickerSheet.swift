//
//  LocalMatchPickerSheet.swift
//  LosslessCompanion
//
//  從 Apple Music 歌曲挑一個本地檔案連結，和逐首校閱的方向相反。
//  連結存進 MatchReviewStore，AppModel 會跟著重建對應。
//

import SwiftUI

struct LocalMatchRequest: Identifiable {
    let id = UUID()
    let entry: MusicPlaylistEntry
}

struct LocalMatchPickerSheet: View {
    let request: LocalMatchRequest

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var review: MatchReviewStore
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var results = [LibraryTrack]()

    private var entry: MusicPlaylistEntry { request.entry }
    private var current: LocalMatch? { model.match(for: entry) }

    /// 搜尋欄一開始留空，先列出同歌名或同歌手、長度最接近的檔案：要手動配對的多半是歌名寫法不同
    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let current { currentLine(current) }
            searchField
            resultList
            Divider()
            footer
        }
        .frame(width: 680, height: 600)
        .onAppear(perform: refresh)
        .onChange(of: query) { refresh() }
    }

    private func refresh() {
        results = LocalMatchCandidates.rank(entry: entry, tracks: model.library.tracks, query: query, limit: 50)
    }

    private var header: some View {
        HStack(spacing: 14) {
            ArtworkView(source: .musicLibrary(trackID: entry.trackID), side: 72, radius: Theme.artworkRadius)
            VStack(alignment: .leading, spacing: 3) {
                Text("Apple Music")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(entry.title)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                Text("\(entry.artist) — \(entry.album)")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(Format.time(entry.duration))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 8)
        }
        .padding(16)
    }

    private func currentLine(_ match: LocalMatch) -> some View {
        HStack(spacing: 8) {
            Text("目前配對")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Text(match.track.title)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
            Text("\(match.track.artist) — \(match.track.album)")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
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
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            TextField("搜尋本地音樂", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(Theme.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private var resultList: some View {
        if results.isEmpty {
            ContentUnavailableView("找不到符合的本地音樂", systemImage: "music.note.list")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        else {
            let currentPath = current?.track.path
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(results) { track in
                        LocalCandidateRow(track: track, isCurrent: track.path == currentPath) {
                            review.link(track, to: entry)
                            dismiss()
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Spacer()
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .controlSize(.regular)
        .padding(14)
    }
}

private struct LocalCandidateRow: View {
    let track: LibraryTrack
    let isCurrent: Bool
    let onLink: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(source: .local(track), side: 44)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(track.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    if isCurrent {
                        Text("目前配對")
                            .font(.system(size: 9.5, weight: .medium))
                            .padding(.horizontal, 5)
                            .frame(height: 15)
                            .overlay {
                                RoundedRectangle(cornerRadius: 3)
                                    .strokeBorder(Theme.ink.opacity(0.42), lineWidth: 0.7)
                            }
                    }
                }
                Text("\(track.artist) — \(track.album)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            QualityBadge(rate: track.sampleRate, bits: track.bitsPerSample)
            Text(Format.time(track.duration))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Button("連結", action: onLink)
                .disabled(isCurrent)
                .accessibilityLabel("連結到 \(track.title)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovering ? Theme.ink.opacity(0.06) : .clear)
        }
        .onHover { isHovering = $0 }
    }
}
