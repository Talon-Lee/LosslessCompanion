//
//  SupportSettings.swift
//  LosslessCompanion
//
//  設定 › 支援。一題一列，按整列在原地展開答案；從搜尋過來的那一題直接展開。
//

import SwiftUI

struct SupportSections: View {
    /// 從搜尋或別的地方指到的那一項，每指一次 revealCount 加一
    let revealed: String?
    let revealCount: Int
    let onOpen: (SettingsItem) -> Void

    @State private var expanded = Set(PreviewSettings.showsAllHistory ? SupportTopic.allCases : [])

    var body: some View {
        ForEach(SupportGroup.allCases, id: \.self) { group in
            Section(group.title) {
                ForEach(group.topics) { topic in
                    SupportRow(topic: topic, isExpanded: expanded.contains(topic), onToggle: { toggle(topic) }, onOpen: onOpen)
                        .settingsAnchor(topic.id)
                }
            }
        }
        // 先展開好，設定頁接著才量位置、捲過去
        .onChange(of: revealCount, initial: true) {
            if let topic = SupportTopic.allCases.first(where: { $0.id == revealed }) { expanded.insert(topic) }
        }
    }

    private func toggle(_ topic: SupportTopic) {
        withAnimation(Motion.unlessKeyboard(Motion.reveal).flatMap(Motion.moving)) { expanded.formSymmetricDifference([topic]) }
    }
}

private struct SupportRow: View {
    let topic: SupportTopic
    let isExpanded: Bool
    let onToggle: () -> Void
    let onOpen: (SettingsItem) -> Void

    /// 滑過的底色比文字寬一點，文字仍然和其他設定對齊
    private static let overhang: CGFloat = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onToggle) {
                HStack(spacing: 8) {
                    Text(topic.title)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.secondaryInk)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, Self.overhang)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: IconButtonStyle.minimumHitSide)
                .contentShape(Rectangle())
            }
            .buttonStyle(SurfaceButtonStyle(radius: Theme.selectionRadius))
            .padding(.horizontal, -Self.overhang)
            .padding(.vertical, -4)
            .accessibilityValue(isExpanded ? Text("已展開") : Text("已收合"))
            if isExpanded {
                answer
                    .transition(.row)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // 展開途中答案比讓出來的位置高，不能蓋到下一題。按鈕滑過的底色超出文字，要留給它
        .padding(.horizontal, Self.overhang)
        .padding(.vertical, 4)
        .clipped()
        .padding(.horizontal, -Self.overhang)
        .padding(.vertical, -4)
    }

    private var answer: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(topic.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: "\(index + 1).")
                            .monospacedDigit()
                            .foregroundStyle(Theme.secondaryInk)
                        Text(step)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.system(size: 12))
            Text(topic.reason)
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            if topic == .report { SupportReportView() }
            else if topic.systemSettings != nil || topic.setting != nil {
                WrappingRow(spacing: 8) {
                    if let url = topic.systemSettings {
                        Button("打開系統設定") { NSWorkspace.shared.open(url) }
                    }
                    if let setting = topic.setting {
                        Button("前往「\(setting.title)」") { onOpen(setting) }
                    }
                }
            }
        }
        .padding(.bottom, 4)
    }
}

/// 會複製的文字整段列出來，看得到的就是全部
private struct SupportReportView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var library: LocalLibrary

    @State private var report: SupportReport?
    @State private var copies = 0
    @State private var isCopied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let report {
                Text(verbatim: report.text)
                    .font(.system(size: 11))
                    .lineSpacing(2)
                    .textSelection(.enabled)
            }
            WrappingRow(spacing: 8) {
                Button(isCopied ? "已複製" : "複製") { copy() }
                    .disabled(report == nil)
                Link(SettingsView.contactEmail, destination: URL(string: "mailto:\(SettingsView.contactEmail)")!)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.link)
            }
        }
        .task {
            var report = SupportReport(model: model, settings: settings, hasLocalTracks: !library.tracks.isEmpty)
            await report.readSystemPermissions()
            self.report = report
        }
        .task(id: copies) {
            guard copies > 0 else { return }
            isCopied = true
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            isCopied = false
        }
    }

    private func copy() {
        guard let report else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report.text, forType: .string)
        copies += 1
    }
}
