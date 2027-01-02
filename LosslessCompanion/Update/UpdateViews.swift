//
//  UpdateViews.swift
//  LosslessCompanion
//
//  側欄「設定」旁邊的膠囊、更新視窗、選單與設定頁的檢查鍵。
//

import SwiftUI

// MARK: - 膠囊

/// 有新版才出現，疊在「設定」那一列的右邊，出現與消失都不會動到版面。剛更新完短暫換成「已更新到 vX」
struct UpdatePill: View {
    @ObservedObject private var updates = UpdateManager.shared

    var body: some View {
        ZStack(alignment: .trailing) {
            if let version = updates.updatedTo {
                Text("已更新到 v\(version.description)")
                    .modifier(PillLabel())
                    .padding(.trailing, PillLabel.trailing)
                    .transition(.opacity)
            }
            else if let update = updates.available {
                Button { updates.showAvailable() } label: {
                    HStack(spacing: 6) {
                        Circle().fill(Theme.accent).frame(width: 6, height: 6)
                        Text("v\(update.version.description) 可用")
                    }
                }
                .buttonStyle(UpdatePillStyle())
                .help("查看 v\(update.version.description) 的更新內容")
                .transition(.opacity)
            }
        }
        .animation(Motion.unlessKeyboard(Motion.hover), value: updates.updatedTo)
        .animation(Motion.unlessKeyboard(Motion.hover), value: updates.available?.version)
    }
}

private struct PillLabel: ViewModifier {
    /// 看得到的膠囊離那一列右緣的距離，和側欄的計數對齊
    static let trailing: CGFloat = 5

    func body(content: Content) -> some View {
        content
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Theme.ink)
            .lineLimit(1)
            .fixedSize()
    }
}

private struct UpdatePillStyle: ButtonStyle {
    private static let height: CGFloat = 20

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(PillLabel())
            .padding(.horizontal, 8)
            .frame(height: Self.height)
            .overlay { Capsule().strokeBorder(Theme.ink.opacity(0.14), lineWidth: 0.5) }
            // 膠囊高 20，點擊區和「設定」那一列一樣高
            .modifier(ControlSurface(shape: Capsule(), resting: 0.06, isPressed: configuration.isPressed,
                                     hitOutset: (Theme.selectionHeight - Self.height) / 2))
            .modifier(PressScale(isPressed: configuration.isPressed))
            .padding(.trailing, PillLabel.trailing - (Theme.selectionHeight - Self.height) / 2)
    }
}

// MARK: - 更新視窗

extension View {
    /// 更新的狀態常變，由這個 modifier 自己觀察，主視窗才不會跟著重算
    func updateSheet() -> some View { modifier(UpdateSheetPresenter()) }
}

private struct UpdateSheetPresenter: ViewModifier {
    @ObservedObject private var updates = UpdateManager.shared

    func body(content: Content) -> some View {
        content.sheet(isPresented: $updates.isWindowShown) {
            UpdateSheet()
                .themedBackground()
                .interactiveDismissDisabled(updates.isInstalling)
        }
    }
}

struct UpdateSheet: View {
    @ObservedObject private var updates = UpdateManager.shared
    @ObservedObject private var fileWork = FileWork.shared
    @EnvironmentObject private var inbox: InboxModel
    @EnvironmentObject private var player: PlaybackCoordinator

    private static let width: CGFloat = 460

    private var showsUpdate: Bool {
        switch updates.phase {
        case .checking, .upToDate, .checkFailed: return false
        default: return updates.available != nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsUpdate, let update = updates.available {
                header(title, detail: "v\(updates.current) → v\(update.version)")
                    .padding(18)
                Divider()
                ReleaseNotesView(notes: update.notes)
                Divider()
                footer
                    .padding(18)
            }
            else {
                checkResult
                    .padding(18)
            }
        }
        .frame(width: Self.width)
    }

    private var title: String {
        if case .failed = updates.phase { return String(localized: "更新沒有完成") }
        return String(localized: "有新版本")
    }

    private func header(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .swaps(on: title, alignment: .leading)
            Text(detail)
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(Theme.secondaryInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 說明與按鍵

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let notice {
                notice
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.row)
            }
            // 進度和按鍵在同一列，開始、取消與失敗都不會改變視窗的高度
            HStack(spacing: 14) {
                leading
                    .frame(maxWidth: .infinity, minHeight: Theme.selectionHeight, alignment: .leading)
                    .swaps(on: stage, alignment: .leading)
                HStack(spacing: 8) { buttons }
                    .fixedSize()
                    .swaps(on: buttonSet, alignment: .trailing)
            }
        }
        .animation(Motion.unlessKeyboard(Motion.reveal).flatMap(Motion.moving), value: noticeKey)
    }

    private var isChangingFiles: Bool { inbox.isWorking || fileWork.isRunning }

    /// 關掉 App 會失去什麼，或是為什麼現在不能更新
    private var noticeKey: Int {
        if case .failed = updates.phase { return 1 }
        if updates.installerReason != nil { return 2 }
        if isChangingFiles { return 3 }
        return player.status != .idle || !player.queue.isEmpty ? 4 : 0
    }

    private var notice: AnyView? {
        switch noticeKey {
        case 1:
            guard case .failed(let failure) = updates.phase else { return nil }
            return AnyView(FailureLabel(failure: failure, current: updates.current))
        case 2: return AnyView(Text(updates.installerReason?.message ?? "").foregroundStyle(Theme.secondaryInk))
        case 3:
            return AnyView(Text(inbox.isWorking ? "收件匣正在處理檔案，做完才能更新。" : "正在改動音樂檔案，做完才能更新。")
                .foregroundStyle(Theme.secondaryInk))
        case 4: return AnyView(Text("重新啟動時會停止播放，待播清單也會清空。").foregroundStyle(Theme.secondaryInk))
        default: return nil
        }
    }

    private enum Stage: Hashable { case ready, failed, downloading, verifying, waiting, restarting }

    private var stage: Stage {
        switch updates.phase {
        case .downloading: return .downloading
        case .verifying: return .verifying
        case .waitingForFiles: return .waiting
        case .restarting: return .restarting
        case .failed: return .failed
        default: return .ready
        }
    }

    private var buttonSet: Int {
        switch stage {
        case .ready: return updates.installerReason == nil ? 0 : 1
        case .failed: return 2
        default: return 3
        }
    }

    @ViewBuilder
    private var leading: some View {
        switch stage {
        case .ready:
            HStack(spacing: 18) {
                Button("略過此版本") { updates.skip() }
                Button("GitHub 頁面") { updates.openPage() }
            }
            .buttonStyle(QuietButtonStyle())
            .disabled(updates.isInstalling)
        case .failed:
            Button("下載安裝檔") { updates.openInstaller() }
                .buttonStyle(QuietButtonStyle())
        case .downloading: DownloadStatus(progress: updates.progress)
        case .verifying: working("正在檢查下載的檔案")
        case .waiting: working("等檔案處理完就重新啟動")
        case .restarting: working("正在重新啟動")
        }
    }

    private func working(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.system(size: 13))
        }
    }

    @ViewBuilder
    private var buttons: some View {
        switch stage {
        case .ready:
            Button("稍後") { updates.isWindowShown = false }
                .keyboardShortcut(.cancelAction)
            if updates.installerReason == nil {
                DefaultActionButton("更新並重新啟動") { updates.install() }
                    .disabled(isChangingFiles || updates.isInstalling)
            }
            else { DefaultActionButton("下載安裝檔") { updates.openInstaller() } }
        case .failed:
            Button("關閉") { updates.isWindowShown = false }
                .keyboardShortcut(.cancelAction)
            DefaultActionButton("重試") { updates.install() }
                .disabled(isChangingFiles || updates.isInstalling)
        default:
            Button("取消") { updates.cancel() }
                .keyboardShortcut(.cancelAction)
                .disabled(!updates.canCancel)
        }
    }

    // MARK: 檢查的結果

    private var checkResult: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isFailure ? "更新沒有完成" : "檢查更新")
                .font(.system(size: 15, weight: .semibold))
            HStack(spacing: 12) {
                Group {
                    if case .failed(let failure) = updates.phase { FailureLabel(failure: failure, current: updates.current) }
                    else { UpdateCheckStatus(phase: updates.phase, current: updates.current) }
                }
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .swaps(on: "\(updates.phase)", alignment: .leading)
                if updates.phase == .checking {
                    Button("取消") { updates.isWindowShown = false }
                        .keyboardShortcut(.cancelAction)
                }
                else { DefaultActionButton("好") { updates.isWindowShown = false } }
            }
        }
    }

    private var isFailure: Bool {
        if case .failed = updates.phase { return true }
        return false
    }
}

/// 失敗的原因。換過新版又換回來的，先說目前是哪一版
private struct FailureLabel: View {
    let failure: UpdateFailure
    let current: AppVersion

    var body: some View {
        Label {
            if failure.wasRestored { Text("\(failure.message)已還原到 v\(current.description)。") }
            else { Text(failure.message) }
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .foregroundStyle(.orange)
    }
}

private struct DownloadStatus: View {
    @ObservedObject var progress: UpdateDownloadProgress

    var body: some View {
        HStack(spacing: 8) {
            ProgressCheck(fraction: progress.fraction, isDone: false)
            Text("\(size(progress.received)) / \(size(progress.total))")
                .font(.system(size: 13))
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("正在下載更新")
        .accessibilityValue(Text(progress.fraction, format: .percent.precision(.fractionLength(0))))
    }

    /// 單位與小數位固定，數字變的時候後面的字不會移動
    private func size(_ bytes: Int64) -> String {
        (Double(bytes) / 1_000_000).formatted(.number.precision(.fractionLength(1))) + " MB"
    }
}

/// release 的內文。短的照內容的高度，長的可以捲
private struct ReleaseNotesView: View {
    let notes: String
    @State private var height: CGFloat = 0

    private static let maxHeight: CGFloat = 300
    private static let isChinese = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") ?? false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                let blocks = ReleaseNotes.blocks(notes, chinese: Self.isChinese)
                if blocks.isEmpty { Text("這次更新包含功能改善與問題修正。") }
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in view(for: block) }
            }
            .font(.system(size: 13))
            .lineSpacing(3)
            .tint(Theme.link)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(max(height, 60), Self.maxHeight))
    }

    @ViewBuilder
    private func view(for block: ReleaseNotes.Block) -> some View {
        switch block {
        case .heading(let text):
            Text(text).fontWeight(.semibold).padding(.top, 6)
        case .paragraph(let text):
            Text(text)
        case .item(let marker, let depth, let text):
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(marker)
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondaryInk)
                    .frame(minWidth: 14, alignment: .leading)
                Text(text)
            }
            .padding(.leading, CGFloat(depth) * 14)
        case .code(let text):
            Text(text).font(.system(size: 12).monospaced())
        }
    }
}

// MARK: - 選單與設定

/// 檢查的狀態。設定頁與更新視窗用同一句話
struct UpdateCheckStatus: View {
    let phase: UpdateManager.Phase
    let current: AppVersion

    var body: some View {
        switch phase {
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在檢查…")
            }
        case .upToDate: Text("目前使用的是最新版本（v\(current.description)）。")
        case .checkFailed(.unreachable): Text("無法連線至 GitHub 檢查更新，請稍後再試。")
        case .checkFailed(.rateLimited): Text("GitHub 暫時限制查詢次數，請一小時後再試。")
        default: EmptyView()
        }
    }
}

/// App 選單「關於」後面
struct UpdateMenuButton: View {
    @ObservedObject private var updates = UpdateManager.shared

    var body: some View {
        Button("檢查更新…") {
            // 關掉視窗後 App 還留在背景，更新視窗要有主視窗才放得上去
            MainWindow.bringForward()
            Task { await updates.checkNow(showing: .window) }
        }
        .disabled(updates.isChecking)
    }
}

/// 設定 › 關於。結果直接寫在按鍵旁邊，找到新版才打開更新視窗
struct UpdateCheckRow: View {
    @ObservedObject private var updates = UpdateManager.shared

    var body: some View {
        ControlRow {
            Button("檢查更新…") { Task { await updates.checkNow(showing: .inline) } }
                .disabled(updates.isChecking)
        } trailing: {
            UpdateCheckStatus(phase: updates.phase, current: updates.current)
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryInk)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .swaps(on: "\(updates.phase)", alignment: .trailing)
        }
        .onDisappear { updates.clearResult() }
    }
}
