//
//  MotionFrames.swift
//  LosslessCompanion
//
//  僅 Debug 組建：把動畫固定在某個進度，用真正的時間曲線以每秒 60 格、2 倍解析度存成 PNG，
//  逐格檢查形狀、對齊與節奏。由 DebugControl 的 frames 指令呼叫，畫面用的是 App 裡同一批元件。
//

#if DEBUG
import AppKit
import Metal
import QuartzCore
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
        case "tipplayer": Task { reply(await tipOnPlayerPage(to: directory)) }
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
    private static func snapshot<Content: View>(_ renderer: ImageRenderer<Content>, crop: CGRect, to directory: String, index: Int,
                                                hovering: Bool? = nil, hoverFrame: CGRect? = nil) async {
        try? await Task.sleep(for: .milliseconds(12))
        if let hovering {
            // 按鍵先回報自己被提示拉起來，之後才指定滑過的樣子，否則會被蓋掉
            _ = renderer.cgImage
            try? await Task.sleep(for: .milliseconds(4))
            HoverGroup.debugCurrent?.debugSet(isHovering: hovering, frame: hoverFrame)
            try? await Task.sleep(for: .milliseconds(4))
        }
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

    /// 出現後 time 秒的樣子：滑過的底色早就在那裡，提示的那一塊在它上面淡入
    private static func showAppearing(_ tips: TipCenter, _ button: (id: UUID, anchor: TipAnchor), at time: Double) {
        tips.debugShow(tips.debugScene(for: button.anchor, progress: min(1, time / TipCenter.appearTime)), lifted: button.id,
                       lift: UnitCurve.easeOut.value(at: min(1, time / 0.12)))
    }

    /// 開始收回後 time 秒的樣子，時間和 TipCenter.hide 用同一個算法
    private static func showLeaving(_ tips: TipCenter, _ button: (id: UUID, anchor: TipAnchor), at time: Double) {
        let full = tips.debugScene(for: button.anchor, progress: 1)
        let progress = 1 - UnitCurve.easeOut.value(at: min(1, time / TipCenter.disappearTime))
        let faded = UnitCurve.easeOut.value(at: min(1, max(0, time - TipCenter.releaseDelay(full.geometry, from: 1)) / 0.14))
        tips.debugShow(time < TipCenter.disappearTime ? tips.debugScene(for: button.anchor, progress: progress) : nil,
                       lifted: faded < 1 ? button.id : nil, lift: 1 - faded)
    }

    private static func tipOnPlayerPage(to directory: String) async -> [String: Any] {
        let tips = TipCenter(), size = CGSize(width: 1040, height: 640)
        guard let source = model.player.currentItem?.artworkSource else { return ["error": "nothing playing"] }
        for side in [ArtworkPalette.sampleSide, PlayerPage.coverFrame(in: size).width] { _ = await ArtworkStore.shared.image(for: source, side: side) }
        let page = PlayerPage().transaction { $0.disablesAnimations = true }
        let renderer = await renderer(dressed(page, size: size, tips: tips))
        guard let play = tips.debugAnchor(titled: ["暫停", "播放", "Pause", "Play"]) else { return ["error": "no anchors", "anchors": tips.debugTitles] }
        let crop = CGRect(x: (play.anchor.frame.midX - 125).rounded(), y: (play.anchor.frame.midY - 36).rounded(), width: 250, height: 106)
        var index = 0
        let appearing = 26, leaving = 30
        for frame in 0..<appearing {
            index += 1
            showAppearing(tips, play, at: Double(frame) / rate)
            await snapshot(renderer, crop: crop, to: directory + "/tip-player", index: index, hovering: true)
        }
        for frame in 0..<leaving {
            index += 1
            showLeaving(tips, play, at: Double(frame) / rate)
            await snapshot(renderer, crop: crop, to: directory + "/tip-player", index: index, hovering: false)
        }
        return ["tip-player": index, "leaves at": appearing + 1, "anchor": "\(play.anchor.frame)"]
    }

    private static func tip(to directory: String) async -> [String: Any] {
        let tips = TipCenter()
        let size = CGSize(width: 1044, height: 200)
        let bar = VStack(spacing: 0) {
            NowPlayingBar(showsQueue: .constant(false))
            Divider()
            Spacer()
        }
        // 動畫由這裡逐格指定，元件自己的不能再跑
        let renderer = await renderer(dressed(bar.transaction { $0.disablesAnimations = true }, size: size, tips: tips))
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
            showAppearing(tips, play, at: Double(frame) / rate)
            await snapshot(renderer, crop: crop, to: directory + "/tip-appear", index: index, hovering: true)
        }
        report["appear"] = index

        // 滑到下一顆：彈簧 0.28 秒，沒有回彈。滑過的底色自己走，快一倍
        index = 0
        let spring = Spring(duration: 0.28, bounce: 0), slide = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.23, y: 1), endControlPoint: UnitPoint(x: 0.32, y: 1))
        let from = HoverGroup.debugCurrent?.spot.frame ?? .zero
        let to = CGRect(x: from.midX + next.anchor.frame.midX - play.anchor.frame.midX - next.anchor.frame.width / 2,
                        y: from.midY - next.anchor.frame.height / 2, width: next.anchor.frame.width, height: next.anchor.frame.height)
        for frame in 0...22 {
            index += 1
            let time = Double(frame) / rate
            tips.debugShow(tips.debugGlide(from: play.anchor, to: next.anchor, amount: spring.value(target: 1.0, time: time)), lifted: next.id)
            await snapshot(renderer, crop: crop, to: directory + "/tip-glide", index: index, hovering: true,
                           hoverFrame: MorphGeometry.mix(from, to, slide.value(at: min(1, time / 0.14))))
        }
        report["glide"] = index

        // 收回：0.16 秒。水滴一收進按鍵，底色就用 0.14 秒淡掉，之後再停幾格
        index = 0
        for frame in 0..<30 {
            index += 1
            showLeaving(tips, next, at: Double(frame) / rate)
            await snapshot(renderer, crop: crop, to: directory + "/tip-leave", index: index, hovering: false)
        }
        report["leave"] = index
        report["fadeStarts"] = TipCenter.releaseDelay(tips.debugScene(for: next.anchor, progress: 1).geometry, from: 1)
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
            }
            .environment(\.coverFlight, flight)
        }
    }

    /// 按下去之後多久頁面才開始淡：主執行緒在排版，這段時間只有封面在動。2026-12-23 在 M1 上錄真的視窗量到的，開關都一樣
    private static let pageDelay = 0.12

    private static func cover(to directory: String) async -> [String: Any] {
        let flight = CoverFlight(), page = Amount()
        let size = CGSize(width: 1040, height: 640)
        flight.window = size
        guard let source = model.player.currentItem?.artworkSource else { return ["error": "nothing playing"] }
        for side in [CoverFlight.barSide, PlayerPage.coverFrame(in: size).width] { _ = await ArtworkStore.shared.image(for: source, side: side) }
        let renderer = await renderer(dressed(CoverSample(flight: flight, page: page), size: size))
        let crop = CGRect(origin: .zero, size: size)
        // 兩端的封面先藏起來。飛行中的那一張和 App 用同一個圖層、同一段動畫，在指定的時間畫出來
        guard flight.debugHold(source), let small = flight.small, let large = flight.large, let stage = Stage(size: size, scale: scale) else {
            return ["error": "no artwork"]
        }
        let cover = FlyingCoverLayer()
        let ink = NSColor(Theme.ink).withAlphaComponent(0.08).cgColor
        cover.setImages(small: small, large: large, ink: ink, scale: scale)
        stage.add(cover.root)

        func path(opens: Bool) -> FlightPath {
            FlightPath(legs: [CoverFlight.Leg(opens: opens, start: opens ? 0 : 1, beganAt: CACurrentMediaTime() + 1000)], bar: flight.barFrame,
                       page: PlayerPage.coverFrame(in: size), carriesHint: opens, largeArrivedAt: 0)
        }
        func shoot(_ path: FlightPath, at time: Double, to directory: String, index: Int) async {
            try? await Task.sleep(for: .milliseconds(12))
            write(stage.image(over: renderer.cgImage, at: path.beganAt + time), crop: crop, to: directory, index: index)
        }

        var report: [String: Any] = ["bar": "\(flight.barFrame)", "page": "\(PlayerPage.coverFrame(in: size))"]
        for (name, opens, count) in [("cover-open", true, 36), ("cover-close", false, 30)] {
            let path = path(opens: opens)
            cover.fly(path) {}
            for frame in 0..<count {
                let time = Double(frame) / rate
                let faded = UnitCurve.easeOut.value(at: min(1, max(0, time - pageDelay) / 0.18))
                page.value = opens ? faded : 1 - faded
                await shoot(path, at: time, to: directory + "/" + name, index: frame + 1)
            }
            report[name] = count
            // 「還在飛」和「已經落地」各一張，應該分不出來
            let landing = directory + "/cover-landing", index = opens ? 1 : 3
            await shoot(path, at: path.duration - 0.001, to: landing, index: index)
            flight.debugLand()
            await snapshot(renderer, crop: crop, to: landing, index: index + 1)
            _ = flight.debugHold(source)
        }
        return report
    }

    /// 在指定的時間把圖層畫成圖：和畫面伺服器同一套繪製，動畫也照時間走
    private final class Stage {
        private let size: CGSize
        private let scale: CGFloat
        private let texture: MTLTexture
        private let queue: MTLCommandQueue
        private let renderer: CARenderer
        private let space = CALayer()

        init?(size: CGSize, scale: CGFloat) {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(size.width * scale),
                                                                      height: Int(size.height * scale), mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .shared
            guard let device = MTLCreateSystemDefaultDevice(), let texture = device.makeTexture(descriptor: descriptor),
                  let queue = device.makeCommandQueue(), let color = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            self.size = size
            self.scale = scale
            self.texture = texture
            self.queue = queue
            renderer = CARenderer(mtlTexture: texture, options: [kCARendererColorSpace: color, kCARendererMetalCommandQueue: queue])
            let root = CALayer()
            root.bounds = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
            root.position = CGPoint(x: root.bounds.midX, y: root.bounds.midY)
            space.anchorPoint = .zero
            space.bounds = CGRect(origin: .zero, size: size)
            space.isGeometryFlipped = true
            space.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
            root.addSublayer(space)
            renderer.layer = root
            renderer.bounds = root.bounds
        }

        func add(_ layer: CALayer) { space.addSublayer(layer) }

        func image(over background: CGImage?, at time: CFTimeInterval) -> CGImage? {
            CATransaction.flush()
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            if let buffer = queue.makeCommandBuffer() {
                buffer.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
                buffer.commit()
            }
            renderer.beginFrame(atTime: time, timeStamp: nil)
            renderer.addUpdate(renderer.bounds)
            renderer.render()
            renderer.endFrame()
            if let buffer = queue.makeCommandBuffer() {
                buffer.commit()
                buffer.waitUntilCompleted()
            }
            let width = texture.width, height = texture.height
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            texture.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: Data(bytes) as CFData),
                  let layer = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            let full = CGRect(x: 0, y: 0, width: width, height: height)
            if let background { context.draw(background, in: full) }
            // CARenderer 的第一列是最下面那一列
            context.translateBy(x: 0, y: full.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(layer, in: full)
            return context.makeImage()
        }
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
