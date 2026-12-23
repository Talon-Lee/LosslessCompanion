//
//  MotionFrames.swift
//  LosslessCompanion
//
//  僅 Debug 組建：把動畫固定在某個進度，用真正的時間曲線以每秒 60 格、2 倍解析度存成 PNG，
//  逐格檢查形狀、對齊與節奏。由 DebugControl 的 frames 指令呼叫，畫面用的是 App 裡同一批元件。
//

#if DEBUG
import AppKit
import SwiftUI

@MainActor
enum MotionFrames {
    static let rate = 60.0
    private static let scale: CGFloat = 2
    private static var model: AppModel { .shared }

    /// 名稱、輸出資料夾；完成後回報每一段有幾格
    static func render(_ name: String, to directory: String, reply: @escaping ([String: Any]) -> Void) {
        switch name {
        case "tip": Task { reply(await tip(to: directory)) }
        case "panel": Task { reply(await panel(to: directory)) }
        case "queue": Task { reply(await queue(to: directory)) }
        case "cover": Task { reply(await cover(to: directory)) }
        default: reply(["error": "unknown \(name)"])
        }
    }

    // MARK: 共用

    private static func dressed<Content: View>(_ content: Content, size: CGSize, tips: TipCenter? = nil, panels: MorphPanelCenter? = nil) -> some View {
        content
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(Theme.isThemed ? Theme.background : Color(nsColor: .windowBackgroundColor))
            .overlay { if let panels { MorphPanelHost(center: panels) } }
            .overlay { if let tips { GooeyTipHost(center: tips) } }
            .environment(\.tipCenter, tips)
            .environment(\.morphPanels, panels)
            .environment(\.colorScheme, NSApp.effectiveAppearance.name == .darkAqua ? .dark : .light)
            .environmentObject(model.navigation)
            .environmentObject(model)
            .environmentObject(model.settings)
            .environmentObject(model.library)
            .environmentObject(model.playlists)
            .environmentObject(model.player)
            .environmentObject(model.player.clock)
            .environmentObject(model.musicVolume)
            .appTheme(Theme.current)
    }

    /// 同一個 renderer 從頭用到尾，元件的狀態與識別才會延續
    private static func renderer<Content: View>(_ content: Content) async -> ImageRenderer<Content> {
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        // 先畫幾次，等版面回報位置、封面讀完
        for _ in 0..<6 {
            _ = renderer.cgImage
            try? await Task.sleep(for: .milliseconds(60))
        }
        return renderer
    }

    /// 狀態改變要等下一輪才會進到畫面
    private static func snapshot<Content: View>(_ renderer: ImageRenderer<Content>, crop: CGRect, to directory: String, index: Int) async {
        try? await Task.sleep(for: .milliseconds(12))
        write(renderer.cgImage, crop: crop, to: directory, index: index)
    }

    private static func write(_ image: CGImage?, crop: CGRect, to directory: String, index: Int) {
        let pixels = CGRect(x: crop.minX * scale, y: crop.minY * scale, width: crop.width * scale, height: crop.height * scale)
        guard let image = image?.cropping(to: pixels) else { return }
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let url = URL(fileURLWithPath: directory).appendingPathComponent(String(format: "%04d.png", index))
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    }

    // MARK: 提示

    private static func tip(to directory: String) async -> [String: Any] {
        let tips = TipCenter()
        let size = CGSize(width: 1044, height: 200)
        let bar = VStack(spacing: 0) {
            NowPlayingBar(showsQueue: .constant(false))
            Divider()
            Spacer()
        }
        let renderer = await renderer(dressed(bar, size: size, tips: tips))
        let crop = CGRect(x: 0, y: 14, width: 250, height: 106)
        guard let play = tips.debugAnchor(titled: ["暫停", "播放", "Pause", "Play"]),
              let next = tips.debugAnchor(titled: ["下一首", "Next"]) else {
            write(renderer.cgImage, crop: CGRect(origin: .zero, size: size), to: directory + "/failed", index: 1)
            return ["error": "no anchors", "anchors": tips.debugTitles]
        }
        var report = [String: Any]()

        // 出現：0.32 秒，最後停幾格
        var index = 0
        for frame in 0...22 {
            index += 1
            tips.debugShow(tips.debugScene(for: play.anchor, progress: min(1, Double(frame) / rate / 0.32)), lifted: play.id)
            await snapshot(renderer, crop: crop, to: directory + "/tip-appear", index: index)
        }
        report["appear"] = index

        // 滑到下一顆：彈簧 0.28 秒，沒有回彈
        index = 0
        let spring = Spring(duration: 0.28, bounce: 0)
        for frame in 0...22 {
            index += 1
            let amount = spring.value(target: 1.0, time: Double(frame) / rate)
            tips.debugShow(tips.debugGlide(from: play.anchor, to: next.anchor, amount: amount), lifted: next.id)
            await snapshot(renderer, crop: crop, to: directory + "/tip-glide", index: index)
        }
        report["glide"] = index

        // 收回：0.16 秒
        index = 0
        for frame in 0...11 {
            index += 1
            let amount = UnitCurve.easeOut.value(at: min(1, Double(frame) / rate / 0.16))
            tips.debugShow(frame < 10 ? tips.debugScene(for: next.anchor, progress: 1 - amount) : nil, lifted: frame < 10 ? next.id : nil)
            await snapshot(renderer, crop: crop, to: directory + "/tip-leave", index: index)
        }
        report["leave"] = index
        return report
    }

    // MARK: 訊號路徑

    private static func panel(to directory: String) async -> [String: Any] {
        let panels = MorphPanelCenter()
        let size = CGSize(width: 1044, height: 420)
        let bar = VStack(spacing: 0) {
            NowPlayingBar(showsQueue: .constant(false))
            Divider()
            Spacer()
        }
        let renderer = await renderer(dressed(bar, size: size, panels: panels))
        guard let source = panels.debugPanels["\(SignalStatus.radius)"] else {
            write(renderer.cgImage, crop: CGRect(origin: .zero, size: size), to: directory + "/failed", index: 1)
            return ["error": "no chip"]
        }
        // 先讓面板量到自己的高度
        panels.debugShow(source, progress: 0)
        for _ in 0..<4 {
            try? await Task.sleep(for: .milliseconds(40))
            _ = renderer.cgImage
        }
        let left = source.source.maxX - MorphPanelView.width - 32
        // 右邊只留到音量之前：ImageRenderer 畫不出系統的滑桿
        let crop = CGRect(x: left.rounded(), y: 0, width: (source.source.maxX + 16 - left).rounded(), height: 280)
        var report: [String: Any] = ["source": "\(source.source)", "size": "\(panels.size ?? .zero)"]
        for (name, spring, isOpening) in [("panel-open", Spring(duration: MorphPanelCenter.openingTime, bounce: 0), true),
                                          ("panel-close", Spring(duration: 0.22, bounce: 0), false)] {
            let count = isOpening ? 26 : 20
            for frame in 0..<count {
                let amount = spring.value(target: 1.0, time: Double(frame) / rate)
                panels.debugShow(source, progress: isOpening ? amount : 1 - amount)
                await snapshot(renderer, crop: crop, to: directory + "/" + name, index: frame + 1)
            }
            report[name] = count
        }
        return report
    }

    // MARK: 封面

    private struct CoverSample: View {
        let flight: CoverFlight
        let page: Amount
        var body: some View {
            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    NowPlayingBar(showsQueue: .constant(false))
                    Divider()
                    Spacer()
                }
                // ImageRenderer 畫不出系統的滑桿，會變成黃色方塊，蓋掉
                .overlay(alignment: .topTrailing) {
                    Rectangle().fill(Theme.isThemed ? Theme.background : Color(nsColor: .windowBackgroundColor))
                        .frame(width: 92, height: 24).padding(.top, 36).padding(.trailing, 56)
                }
                PlayerPage().opacity(page.value)
                CoverFlightHost(flight: flight)
            }
            .environment(\.coverFlight, flight)
        }
    }

    private static func cover(to directory: String) async -> [String: Any] {
        let flight = CoverFlight(), page = Amount()
        let size = CGSize(width: 1040, height: 640)
        guard let source = model.player.currentItem?.artworkSource else { return ["error": "nothing playing"] }
        for side in [CoverFlight.barSide, PlayerPage.coverFrame(in: size).width] { _ = await ArtworkStore.shared.image(for: source, side: side) }
        let renderer = await renderer(dressed(CoverSample(flight: flight, page: page), size: size))
        let crop = CGRect(origin: .zero, size: size)
        var report: [String: Any] = ["bar": "\(flight.barFrame)", "page": "\(PlayerPage.coverFrame(in: size))"]
        for (name, spring, isOpening) in [("cover-open", Spring(duration: 0.36, bounce: 0), true), ("cover-close", Spring(duration: 0.28, bounce: 0), false)] {
            let count = isOpening ? 32 : 26
            for frame in 0..<count {
                let time = Double(frame) / rate
                let amount = spring.value(target: 1.0, time: time), faded = UnitCurve.easeOut.value(at: min(1, time / 0.18))
                page.value = isOpening ? faded : 1 - faded
                guard flight.debugShow(source, progress: isOpening ? amount : 1 - amount, carriesHint: isOpening) else { return ["error": "no artwork"] }
                await snapshot(renderer, crop: crop, to: directory + "/" + name, index: frame + 1)
            }
            report[name] = count
        }
        // 兩端各畫一張「還在飛」和「已經落地」的，應該分不出來
        for (index, isPage) in [(1, true), (3, false)] {
            page.value = isPage ? 1 : 0
            _ = flight.debugShow(source, progress: isPage ? 1 : 0, carriesHint: false)
            await snapshot(renderer, crop: crop, to: directory + "/cover-landing", index: index)
            flight.debugLand()
            await snapshot(renderer, crop: crop, to: directory + "/cover-landing", index: index + 1)
        }
        return report
    }

    // MARK: 清除待播

    @Observable final class Amount { var value: CGFloat = 0 }

    private struct QueueSample: View {
        let amount: Amount
        var body: some View {
            QueueHeader(upcoming: 24, cleared: 24, onClear: {}, onUndo: {})
                .environment(\.clearUndoProgress, amount.value)
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private static func queue(to directory: String) async -> [String: Any] {
        let amount = Amount()
        let size = CGSize(width: 320, height: 52)
        let renderer = await renderer(dressed(QueueSample(amount: amount), size: size))
        var report = [String: Any]()
        for (name, spring, isOpening) in [("queue-clear", Spring(duration: 0.28, bounce: 0), true), ("queue-return", Spring(duration: 0.22, bounce: 0), false)] {
            let count = isOpening ? 24 : 20
            for frame in 0..<count {
                let value = spring.value(target: 1.0, time: Double(frame) / rate)
                amount.value = isOpening ? value : 1 - value
                await snapshot(renderer, crop: CGRect(origin: .zero, size: size), to: directory + "/" + name, index: frame + 1)
            }
            report[name] = count
        }
        return report
    }
}
#endif
