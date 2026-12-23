//
//  DebugControl.swift
//  LosslessCompanion
//
//  僅 Debug 組建：設定 LC_DEBUG_DIR 後，從該資料夾的 cmd 檔接收指令，並把狀態變化與 Music 的
//  原始通知寫進 events.log，用來實測播放流程。Release 不包含這段程式。
//

#if DEBUG
import AppKit
import Combine
import ImageIO

final class DebugControl: NSObject {
    static let shared = DebugControl()
    private static var keptMusic: MusicSnapshot?

    private var directory: URL?
    private var timer: Timer?
    private var model: AppModel { .shared }
    private var cancellables = Set<AnyCancellable>()
    private var logHandle: FileHandle?

    func start() {
        guard let path = ProcessInfo.processInfo.environment["LC_DEBUG_DIR"] else { return }
        let directory = URL(fileURLWithPath: path)
        self.directory = directory
        let logURL = directory.appendingPathComponent("events.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        logHandle = try? FileHandle(forWritingTo: logURL)

        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        observe()
    }

    private func observe() {
        let player = model.player
        player.$status.removeDuplicates().sink { [weak self] in self?.log("status \($0)") }.store(in: &cancellables)
        player.$currentIndex.removeDuplicates().sink { [weak self] in self?.log("index \($0.map(String.init) ?? "nil")") }.store(in: &cancellables)
        player.$outputPath.removeDuplicates().sink { [weak self] in self?.log("path \($0?.rawValue ?? "nil")") }.store(in: &cancellables)
        player.$message.removeDuplicates().sink { [weak self] in self?.log("message \($0 ?? "nil")") }.store(in: &cancellables)
        player.$lastVerification.removeDuplicates().sink { [weak self] value in
            guard let value else { return }
            self?.log("verified \(value.title) passed=\(value.passed) file=\(value.matchedFile)")
        }.store(in: &cancellables)
        model.$streamFormat.removeDuplicates().sink { [weak self] in
            self?.log("streamFormat \($0.map { "\($0.sampleRate)/\($0.bitDepth)" } ?? "nil")")
        }.store(in: &cancellables)
        model.$isMusicStalled.removeDuplicates().sink { [weak self] in self?.log("stalled \($0)") }.store(in: &cancellables)

        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(playerInfo(_:)),
            name: Notification.Name("com.apple.Music.playerInfo"), object: nil, suspensionBehavior: .deliverImmediately
        )
    }

    @objc private func playerInfo(_ notification: Notification) {
        let info = notification.userInfo ?? [:]
        let id = (info["PersistentID"] as? NSNumber).map(MusicScripts.hexIdentifier(from:)) ?? "-"
        let total = info["Total Time"] as? NSNumber
        log("music \(info["Player State"] as? String ?? "?") id=\(id) name=\(info["Name"] as? String ?? "-") total=\(total?.stringValue ?? "-")")
    }

    func log(_ text: String) {
        let line = String(format: "%.3f ", Date().timeIntervalSince1970) + text + "\n"
        logHandle?.write(Data(line.utf8))
    }

    private func poll() {
        guard let directory else { return }
        let url = directory.appendingPathComponent("cmd")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: url)
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").map(String.init)
        guard let command = parts.first else { return }
        log("cmd \(parts.joined(separator: " "))")
        run(command, Array(parts.dropFirst()))
    }

    private func run(_ command: String, _ arguments: [String]) {
        let player = model.player
        switch command {
        case "summary":
            reply(summary())
            return
        case "streamcheck":
            model.refreshStreamPath()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
                let rows = model.streamRows.map { "\($0.title): \($0.value) [\($0.state)]" }
                reply(["verdict": model.streamVerdict.title, "sampling": "\(model.streamSampling)", "rows": rows])
            }
            return
        case "page":
            open(page: arguments[0], argument: arguments.count > 1 ? arguments[1] : "")
        case "sort":
            let playlist = model.playlists.playlists[Int(arguments[0]) ?? 0]
            if let key = TrackSortKey(rawValue: arguments[1]) {
                model.settings.setTrackSort(TrackSort(key: key, ascending: arguments[2] == "asc"), for: playlist.id)
            }
        case "rows":
            let playlist = model.playlists.playlists[Int(arguments[0]) ?? 0]
            let rows = model.sortedEntries(of: playlist).prefix(Int(arguments[1]) ?? 8).map {
                "\($0.isFavorite == true ? "*" : " ") \($0.title) | \($0.artist) | \($0.album) | \($0.genre ?? "") | \($0.year)"
            }
            reply(["rows": Array(rows)])
            return
        case "list":
            reply(list(playlist: Int(arguments[0]) ?? 0, from: Int(arguments[1]) ?? 0, count: Int(arguments[2]) ?? 20))
            return
        case "pl":
            let playlist = model.playlists.playlists[Int(arguments[0]) ?? 0]
            let entry = playlist.entries[Int(arguments[1]) ?? 0]
            let route = arguments.count > 2 ? PlaybackRoute(rawValue: arguments[2]) : nil
            model.play(playlist, from: entry, forcedRoute: route)
        case "custom":
            let playlist = model.playlists.playlists[Int(arguments[0]) ?? 0]
            let items = arguments[1].split(separator: ",").compactMap { position -> QueueItem? in
                guard let position = Int(position) else { return nil }
                let entry = playlist.entries[position]
                let local = model.match(for: entry)?.track
                return QueueItem(entry: entry, playlistID: playlist.id, match: local, route: local == nil ? .appleMusic : .local)
            }
            player.play(items: items, startIndex: 0)
        case "pref":
            let playlist = model.playlists.playlists[Int(arguments[0]) ?? 0]
            if let preference = RoutePreference(rawValue: arguments[1]) { model.settings.setPreference(preference, for: playlist.id) }
        case "pause": player.togglePause()
        case "next": player.next()
        case "prev": player.previous()
        case "seek": player.seek(to: Double(arguments[0]) ?? 0)
        case "seekend": player.seek(to: player.clock.duration - (Double(arguments[0]) ?? 8))
        case "jump": player.jump(to: Int(arguments[0]) ?? 0)
        case "stop": player.stop()
        case "repeat": player.repeatMode = RepeatMode(rawValue: arguments[0]) ?? .off
        case "volume": model.musicVolume.set(Double(arguments[0]) ?? 100)
        case "appearance":
            model.settings.appearance = AppearanceMode(rawValue: arguments[0]) ?? .system
        case "theme":
            // theme <standard|moonHaze|harborDawn|snowCountry>：在哪一頁都可以換主題，走和設定頁同一條路
            ThemeReveal.shared.perform { model.settings.colorTheme = ColorTheme(rawValue: arguments[0]) ?? .standard }
        case "chromeappearance":
            // chromeappearance <light|dark>：不經過設定直接換，像系統換了深淺色
            NSApp.appearance = NSAppearance(named: arguments[0] == "dark" ? .darkAqua : .aqua)
        case "artcheck":
            checkArtwork()
            return
        case "suggest":
            reply(suggestions(from: Int(arguments[0]) ?? 0, count: Int(arguments[1]) ?? 10))
            return
        case "rebuildtime":
            measureRebuild()
            return
        case "tagcheck":
            checkTags()
            return
        case "playfile":
            model.play(tracks: arguments.compactMap { try? LibraryInspector.inspect(url: URL(fileURLWithPath: $0)) })
        case "enqueuefile":
            model.enqueue(tracks: arguments.compactMap { try? LibraryInspector.inspect(url: URL(fileURLWithPath: $0)) })
        case "nextfile":
            model.playNext(tracks: arguments.compactMap { try? LibraryInspector.inspect(url: URL(fileURLWithPath: $0)) })
        case "addqueue":
            // addqueue <首數> [next]：把音樂庫的前幾首加進待播，和右鍵選單走同一條路
            let tracks = Array(model.library.tracks.prefix(Int(arguments[0]) ?? 1))
            if arguments.contains("next") { model.playNext(tracks: tracks) }
            else { model.enqueue(tracks: tracks) }
        case "search":
            // search [字]：側欄的搜尋文字，不給字就清掉
            model.navigation.searchText = arguments.joined(separator: " ")
        case "option":
            // option <名稱> <值>：設定頁裡會讓列出現或消失的那幾個
            switch arguments[0] {
            case "language": model.settings.language = arguments[1] == "other" ? (model.settings.launchLanguage == .english ? .traditionalChinese : .english)
                : model.settings.launchLanguage
            case "source": model.settings.defaultPreference = RoutePreference.allCases[Int(arguments[1]) ?? 0]
            default: break
            }
        case "loading":
            // loading <0|1>：假裝正在載入這首歌，看轉圈怎麼出現
            DebugFlags.shared.isLoading = arguments.first == "1"
        case "localalbum":
            let playlist = model.playlists.playlists[Int(arguments[0]) ?? 0]
            reply(["rows": model.sortedEntries(of: playlist).compactMap { entry in
                model.localAlbum(for: entry).map { "\(entry.title) -> \($0.title) | \($0.artist)" }
            }.prefix(Int(arguments[1]) ?? 5).map { $0 }])
            return
        case "where":
            reply(["path": model.navigation.path.count, "top": model.navigation.path.last.map { "\($0)".prefix(40) }.map(String.init) ?? "main",
                   "showsPlayer": model.navigation.showsPlayer, "repeat": model.player.repeatMode.rawValue])
            return
        case "playrecent":
            model.play(model.index.recentMusic[Int(arguments[0]) ?? 0].playlist)
        case "musicrecent":
            reply(["albums": model.index.recentMusic.prefix(Int(arguments[0]) ?? 10).map {
                "\(Date(timeIntervalSince1970: $0.addedAt)) \($0.title) | \($0.artist) | \($0.playlist.entries.count)"
            }, "count": model.index.recentMusic.count])
            return
        case "addfolder":
            model.library.setFolders(model.library.folders + [arguments[0]])
        case "removefolder":
            model.library.setFolders(model.library.folders.filter { $0 != arguments[0] })
        case "mark", "unmark":
            // mark <n>：把前 n 首未匹配的歌標記為僅本地；unmark <n> 復原。只寫這份測試資料夾的紀錄
            let count = Int(arguments[0]) ?? 1
            if command == "mark" { model.review.markLocalOnly(Array(model.index.unmatchedTracks.prefix(count))) }
            else { model.review.undo(Array(model.index.localOnlyTracks.prefix(count).map(\.path))) }
        case "folderlist":
            // folderlist add <資料夾> | remove <n>
            if arguments[0] == "add" { model.openFolderPlaylist(for: arguments.dropFirst().joined(separator: " ")) }
            else { model.removeFolderPlaylist(model.folderPlaylists.playlists[Int(arguments[1]) ?? 0]) }
        case "sheet":
            // sheet organize|merge|export <專輯的位置> | sheet pick <第幾首未匹配>：打開對話框
            let index = Int(arguments.dropFirst().first ?? "") ?? 0
            guard let album = model.albums.dropFirst(index).first ?? model.albums.first else { return }
            switch arguments[0] {
            case "organize": model.navigation.organizeRequest = OrganizeSheetRequest(title: album.title, tracks: album.tracks)
            case "merge": model.navigation.mergeRequest = AlbumMergeSheetRequest(album: album)
            case "export": model.navigation.exportRequest = ExportSheetRequest(title: album.title, albums: [album])
            case "pick": model.playlists.library.dropFirst(index).first.map { model.navigation.matchLocal($0) }
            case "notice": model.organizeNotice = model.organizer.history.first
            case "close": NSApp.windows.first(where: \.canBecomeMain).map { window in window.sheets.forEach { window.endSheet($0) } }
                model.navigation.organizeRequest = nil
                model.navigation.mergeRequest = nil
                model.navigation.exportRequest = nil
                model.navigation.localMatchRequest = nil
            default: break
            }
        case "inboxfake":
            showFakeInbox(step: Int(arguments[0]) ?? 0)
        case "library":
            reply(["folders": model.library.folders, "tracks": model.library.tracks.count, "scanning": model.library.isScanning,
                   "counts": model.library.folders.map { model.library.trackCount(in: $0) }])
            return
        case "scan":
            model.library.rescan { [weak self] in self?.reply(self?.albumList() ?? [:]) }
            return
        case "albums":
            reply(albumList())
            return
        case "musicfiles":
            model.refreshMusicFiles()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self else { return }
                self.reply(["count": self.model.musicFilePaths.count, "sample": Array(self.model.musicFilePaths.prefix(3)),
                            // 參數可以傳一個路徑，檢查它是否被當成 Music 資料庫裡的檔案
                            "inMusic": arguments.first.map { self.model.musicFileCount(in: [$0]) } ?? 0])
            }
            return
        case "organize":
            organize(albumIndex: Int(arguments[0]) ?? 0)
            return
        case "merge":
            merge(target: Int(arguments[0]) ?? 0, source: Int(arguments[1]) ?? 1, movesFiles: arguments.count > 2)
            return
        case "undolast":
            guard let record = model.organizer.history.first else { return reply(["error": "no history"]) }
            model.undo(record) { [weak self] error in self?.reply(["undone": record.title, "error": error?.localizedDescription ?? ""]) }
            return
        case "addplay":
            model.albums[Int(arguments[0]) ?? 0].tracks.forEach { model.playCounts.recordPlay(of: $0.path) }
        case "exportalbum":
            exportAlbum(index: Int(arguments[0]) ?? 0, to: arguments[1])
            return
        case "fullscreen":
            toggleFullScreen(output: arguments.first)
            return
        case "chrome":
            reply(windowChrome(output: arguments.first))
            return
        case "scroll":
            scroll(x: Double(arguments[0]) ?? 0, fromTop: Double(arguments[1]) ?? 0, by: Double(arguments[2]) ?? 0)
            return
        case "burst":
            // burst <圖片路徑開頭> back，或 burst <圖片路徑開頭> <頁面> <參數>：換頁過程逐格存圖，看有沒有閃白
            burst(output: arguments[0]) { [self] in
                if arguments[1] == "back" { model.navigation.goBack() }
                else { open(page: arguments[1], argument: arguments.count > 2 ? arguments[2] : "") }
            }
            return
        case "inspector":
            reply(["size": inspectorImage(output: arguments[0])])
            return
        case "capture":
            reply(["captured": captureWindows(output: arguments[0])])
            return
        case "frames":
            // frames <名稱> <資料夾>：把動畫逐格存圖
            MainActor.assumeIsolated { MotionFrames.render(arguments[0], to: arguments[1]) { [weak self] in self?.reply($0) } }
            return
        case "sweep":
            // sweep <x0> <x1> <y> <毫秒> <資料夾>
            sweep(from: Double(arguments[0]) ?? 0, to: Double(arguments[1]) ?? 0, fromTop: Double(arguments[2]) ?? 0,
                  milliseconds: Double(arguments[3]) ?? 100, output: arguments[4])
            return
        case "film":
            // film <動作> <毫秒> <資料夾>：做一件事，之後每一格拍下視窗。動作用 + 連起來，中間等 120 毫秒
            film(arguments[0].split(separator: "+").map(String.init), milliseconds: Double(arguments[1]) ?? 400, output: arguments[2])
            return
        case "watch":
            // watch <動作> <毫秒> <資料夾>：和 film 一樣，但在背景拍，主執行緒卡住時也看得到畫面有沒有在動
            watch(arguments[0].replacingOccurrences(of: ",", with: " "), milliseconds: Double(arguments[1]) ?? 600, output: arguments[2])
            return
        case "lists":
            // lists <數量>：側欄最前面多幾張假的播放列表，0 拿掉。只在記憶體裡
            let kept = model.playlists.playlists.filter { !$0.id.hasPrefix("debug-") }
            let fakes = (0..<(Int(arguments[0]) ?? 0)).map {
                MusicPlaylist(id: "debug-\($0)", name: "測試播放列表 \($0 + 1)", isSmart: false, isSubscription: false, entries: [])
            }
            model.playlists.debugReplace(MusicSnapshot(playlists: fakes + kept, library: model.playlists.library))
        case "music":
            // music <0|1>：假裝還沒同步過 Apple Music，1 換回來。只在記憶體裡
            if arguments[0] == "0" {
                Self.keptMusic = MusicSnapshot(playlists: model.playlists.playlists, library: model.playlists.library)
                model.playlists.debugReplace(MusicSnapshot(playlists: [], library: []))
            }
            else if let kept = Self.keptMusic { model.playlists.debugReplace(kept) }
        case "divider":
            // divider <第幾個分割畫面> <位置>：拖不到分隔線（視窗不在前景），直接移動它
            guard let window = NSApp.windows.first(where: \.canBecomeMain), let frame = window.contentView?.superview else { return }
            var splits = [NSSplitView](), waiting = [frame]
            while !waiting.isEmpty {
                let view = waiting.removeFirst()
                waiting.append(contentsOf: view.subviews)
                if let split = view as? NSSplitView { splits.append(split) }
            }
            if arguments.count > 1, let index = Int(arguments[0]), splits.indices.contains(index) {
                splits[index].setPosition(Double(arguments[1]) ?? 0, ofDividerAt: 0)
            }
            return reply(["splits": splits.map { "\($0.frame) \($0.arrangedSubviews.map { Int($0.frame.width) })" }])
        case "spots":
            // spots：每個選取標記記得的列，和它現在真正所在的列
            guard let window = NSApp.windows.first(where: \.canBecomeMain), let frame = window.contentView?.superview else { return }
            var spots = [String](), waiting = [frame]
            while let view = waiting.popLast() {
                waiting.append(contentsOf: view.subviews)
                guard let spot = view as? LightSpotView else { continue }
                let real = sequence(first: view, next: \.superview).lazy.compactMap { $0 as? NSTableRowView }.first
                let table = real?.superview as? NSTableView
                spots.append("\(spot.item.map { "\($0)" } ?? "nil") real=\(real.flatMap { table?.row(for: $0) } ?? -9) y=\(Int(real?.frame.minY ?? -1)) kept=\(Int(spot.row?.frame.minY ?? -1)) hidden=\(view.isHiddenOrHasHiddenAncestor)")
            }
            return reply(["spots": spots])
        case "table":
            // table <x> <y> <毫秒> <指令,參數>：指標下的表格裡有哪些 view；0.1 秒後執行指令，記下每一輪各列實際畫在哪裡
            watchTable(x: Double(arguments[0]) ?? 0, fromTop: Double(arguments[1]) ?? 0, milliseconds: Double(arguments[2]) ?? 0,
                       action: arguments.count > 3 ? arguments[3].split(separator: ",").map(String.init) : [])
            return
        case "wheel":
            // 在指標的位置送出真的捲動事件
            if let scroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -20, wheel2: 0, wheel3: 0),
               let event = NSEvent(cgEvent: scroll) {
                NSApp.postEvent(event, atStart: false)
            }
        case "tap":
            // tap <x> <y>：直接交給指標下的 view。視窗不在前景時，點按手勢收不到第一下
            tap(x: Double(arguments[0]) ?? 0, fromTop: Double(arguments[1]) ?? 0)
        case "row":
            // row <x> <y>：按一下側欄的列。視窗不在前景時表格不理會點按，所以直接改它的選取
            frameTimer.mark()
            pressRow(x: Double(arguments[0]) ?? 0, fromTop: Double(arguments[1]) ?? 0)
        case "flight":
            fly(arguments[0])
            if let flight = CoverFlight.debugCurrent {
                reply(flight.debugState(model.player.currentItem?.artworkSource))
                return
            }
        case "frametime":
            // frametime start 開始計時，frametime stop 回報主執行緒兩次畫面更新之間最長隔了多久
            reply(frameTimer.run(arguments.first ?? "stop"))
            return
        case "postkey":
            // 排進事件佇列，才會成為 NSApp.currentEvent：封面用鍵盤開關時不飛，看的就是它
            postKey(code: UInt16(arguments[0]) ?? 0, characters: arguments.dropFirst().first ?? "\u{1b}")
        case "appkey":
            // 經過 NSApp，事件監看才看得到
            appKey(code: UInt16(arguments[0]) ?? 0)
            return
        case "click":
            click(x: Double(arguments[0]) ?? 0, fromTop: Double(arguments[1]) ?? 0)
            return
        case "hover":
            hover(x: Double(arguments[0]) ?? 0, fromTop: Double(arguments[1]) ?? 0)
            return
        case "press", "dragto", "release":
            // 分開按下、移動與放開，才拍得到按住時的樣子
            guard let window = NSApp.windows.first(where: \.canBecomeMain), let frame = window.contentView?.superview else { return }
            let location = NSPoint(x: Double(arguments[0]) ?? 0, y: frame.bounds.height - (Double(arguments[1]) ?? 0))
            post(command == "press" ? .leftMouseDown : command == "dragto" ? .leftMouseDragged : .leftMouseUp, at: location, in: window)
        case "key":
            key(code: UInt16(arguments[0]) ?? 0)
            return
        case "drag":
            drag(x: Double(arguments[0]) ?? 0, fromTop: Double(arguments[1]) ?? 0, by: Double(arguments[2]) ?? 0)
            return
        case "scrub":
            // scrub <x> <y> <水平移動> [垂直移動] [按住不放]：按下、分段拖曳、放開，回報每一步的位置、視窗有沒有跟著動
            scrub(x: Double(arguments[0]) ?? 0, fromTop: Double(arguments[1]) ?? 0, by: Double(arguments[2]) ?? 0,
                  vertically: arguments.count > 3 ? Double(arguments[3]) ?? 0 : 0, ending: arguments.count > 4 ? arguments[4] : "release")
            return
        case "windows":
            reply(["windows": NSApp.windows.map { "\(type(of: $0)) visible=\($0.isVisible) level=\($0.level.rawValue)" }])
            return
        case "bridge":
            let status = model.bridgeStatus
            reply(["active": StreamBridgeClient.isActive, "installed": StreamBridgeClient.isInstalled,
                   "enabled": model.settings.usesHogBridge,
                   "rate": status?.sampleRate ?? 0, "bits": status?.sourceBits ?? 0,
                   "phase": status?.phaseError ?? 0, "underruns": status?.underruns ?? 0, "gaps": status?.gaps ?? 0,
                   "problem": model.bridgeProblem ?? "", "default": AudioDeviceLookup.defaultOutputUID() ?? "",
                   "exclusive": BitPerfectClient.isExclusive])
            return
        case "queuelist":
            reply(["titles": player.queue.map(\.title), "current": player.currentIndex ?? -1])
            return
        case "queueremove":
            player.remove(at: Int(arguments[0]) ?? -1)
            reply(["titles": player.queue.map(\.title), "current": player.currentIndex ?? -1])
            return
        case "rightclick":
            reply(["ok": true])
            // 右鍵選單會卡住主執行緒直到關閉，先回覆，選單由輔助使用介面操作
            DispatchQueue.main.async { [weak self] in self?.rightClick(x: Double(arguments[0]) ?? 0, fromTop: Double(arguments[1]) ?? 0) }
            return
        case "dockmenu":
            // 走 Dock 實際呼叫的路徑：SwiftUI 的 delegate 轉給 CompanionDelegate
            let menu = NSApp.delegate?.applicationDockMenu?(NSApp)
            reply(["items": menu.map(Self.describe) ?? ["<nil>"]])
            return
        case "dockpress":
            // 參數是以 / 分隔的標題路徑，例如 重複/單曲
            let path = arguments.joined(separator: " ").split(separator: "/").map(String.init)
            var menu = NSApp.delegate?.applicationDockMenu?(NSApp)
            var found: NSMenuItem?
            for title in path {
                found = menu?.items.first { $0.title == title }
                menu = found?.submenu
            }
            if let found, let action = found.action, found.isEnabled {
                NSApp.sendAction(action, to: found.target, from: found)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
                reply(["pressed": found?.title ?? "<not found>", "enabled": found?.isEnabled ?? false,
                       "repeat": player.repeatMode.rawValue, "status": "\(player.status)", "showsPlayer": model.navigation.showsPlayer,
                       "items": NSApp.delegate?.applicationDockMenu?(NSApp).map(Self.describe) ?? ["<nil>"]])
            }
            return
        case "notifystatus":
            TrackChangeNotifier.shared?.refreshAuthorization()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
                let notifier = TrackChangeNotifier.shared
                reply(["exists": notifier != nil, "authorization": notifier?.authorization.rawValue ?? -1,
                       "denied": notifier?.isDenied ?? false, "enabled": model.settings.notifiesTrackChanges,
                       "appActive": NSApp.isActive])
            }
            return
        case "notifytest":
            let title = arguments.isEmpty ? "LosslessCompanion 測試通知" : arguments.joined(separator: " ")
            let item = player.currentItem ?? QueueItem(id: "debug-notification", title: title, artist: "LosslessCompanion",
                                                       album: "Debug", duration: 0, route: .local, local: nil, stream: nil)
            TrackChangeNotifier.shared?.post(item)
            reply(["posted": item.title, "subtitle": TrackChangeNotifier.content(for: item)?.subtitle ?? ""])
            return
        case "bringforward":
            MainWindow.bringForward()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                self.reply(["windows": NSApp.windows.map { "\(type(of: $0)) main=\($0.canBecomeMain) visible=\($0.isVisible)" },
                            "active": NSApp.isActive])
            }
            return
        case "closemain":
            NSApp.windows.filter(\.canBecomeMain).forEach { $0.performClose(nil) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.reply(["windows": NSApp.windows.map { "\(type(of: $0)) main=\($0.canBecomeMain) visible=\($0.isVisible)" }])
            }
            return
        case "quit":
            NSApp.terminate(nil)
            return
        default:
            break
        }
        reply(state())
    }

    private func albumList() -> [String: Any] {
        ["albums": model.albums.map { album -> [String: Any] in
            ["id": album.id, "title": album.title, "artist": album.artist,
             "tracks": album.tracks.map { track -> String in
                 let matched = model.appleEntries[track.path].map { "matched:\($0.title)" } ?? "unmatched"
                 return "\(track.path) | \(track.title) | \(track.artist) | \(track.album) | \(track.discNumber)-\(track.trackNumber) | plays=\(model.playCounts.count(for: track.path)) | \(matched)"
             }]
        }, "history": model.organizer.history.map { "\($0.title): \($0.summary)" }, "queue": model.player.queue.count]
    }

    private func organize(albumIndex: Int) {
        let album = model.albums[albumIndex]
        let rows = OrganizePlanner.rows(for: album.tracks, apple: model.appleEntries, source: .appleMusic,
                                        template: OrganizePlanner.defaultTemplate(for: album.tracks))
        var request = OrganizeRequest(title: "整理《\(album.title)》")
        request.moves = OrganizePlanner.moves(for: rows)
        request.tags = OrganizePlanner.tags(for: rows)
        let changes = rows.map { "\($0.stem): \($0.changes.joined(separator: " / "))" }
        model.organize(request) { [weak self] result in
            switch result {
            case .success(let outcome): self?.reply(["summary": outcome.record.summary, "failures": outcome.failures, "changes": changes])
            case .failure(let error): self?.reply(["error": error.localizedDescription, "changes": changes])
            }
        }
    }

    private func merge(target: Int, source: Int, movesFiles: Bool) {
        model.merge([model.albums[source]], into: model.albums[target], title: "合併測試", movesFiles: movesFiles) { [weak self] result in
            switch result {
            case .success(let outcome): self?.reply(["summary": outcome.record.summary, "failures": outcome.failures])
            case .failure(let error): self?.reply(["error": error.localizedDescription])
            }
        }
    }

    private var exportJob: ExportJob?
    private var exportObserver: AnyCancellable?

    private func exportAlbum(index: Int, to path: String) {
        let job = ExportJob(entries: ExportPlanner.entries(for: [model.albums[index]], playCounts: model.playCounts.records))
        exportJob = job
        exportObserver = job.$state.sink { [weak self] state in
            switch state {
            case .finished(let url): self?.reply(["exported": url.path, "size": job.totalSize])
            case .failed(let reason): self?.reply(["error": reason])
            default: break
            }
        }
        job.start(destination: URL(fileURLWithPath: path))
    }

    /// 把滑鼠事件直接送進視窗，不移動使用者的游標，用來確認標題列有沒有擋住底下的按鈕。
    /// App 不在前景時 (active=false) 這一下只算啟用視窗，按鈕有反應，點按手勢不會觸發
    /// 開著對話框時是對話框，否則是主視窗
    private var frontWindow: NSWindow? {
        NSApp.windows.first(where: \.canBecomeMain).map { $0.sheets.last ?? $0 }
    }

    private func click(x: Double, fromTop: Double) {
        guard let window = frontWindow, let frame = window.contentView?.superview else { return }
        let location = NSPoint(x: x, y: frame.bounds.height - fromTop)
        let hit = frame.hitTest(location).map { "\(type(of: $0))" } ?? "nil"
        post(.leftMouseDown, at: location, in: window)
        // 同一瞬間按下放開時，點按手勢不會觸發
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in self?.post(.leftMouseUp, at: location, in: window) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.reply(["hit": hit, "active": NSApp.isActive, "repeat": self.model.player.repeatMode.rawValue, "showsQueue": self.model.navigation.showsQueue])
        }
    }

    /// 游標目前在哪些追蹤區域裡
    private let hoverOwners = NSHashTable<NSResponder>.weakObjects()

    /// 直接通知追蹤區域的擁有者，不移動使用者的游標。和真的滑鼠一樣，進入與離開各只通知一次：
    /// SwiftUI 沒收到進入就不理會移動，重複收到進入則會忘記前一個滑過的元件
    private func hover(x: Double, fromTop: Double) {
        let owners = moveHover(x: x, fromTop: fromTop)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.reply(["owners": owners]) }
    }

    private func moveHover(x: Double, fromTop: Double) -> [String] {
        guard let window = NSApp.windows.first(where: \.canBecomeMain), let frame = window.contentView?.superview else { return [] }
        let location = NSPoint(x: x, y: frame.bounds.height - fromTop)
        let time = ProcessInfo.processInfo.systemUptime
        func crossing(_ kind: NSEvent.EventType, _ area: NSTrackingArea) -> NSEvent? {
            NSEvent.enterExitEvent(with: kind, location: location, modifierFlags: [], timestamp: time, windowNumber: window.windowNumber,
                                   context: nil, eventNumber: 0, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()),
                                   userData: nil)
        }
        guard let moved = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [], timestamp: time,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return [] }
        var owners = [String]()
        func visit(_ view: NSView) {
            for area in view.trackingAreas where area.options.contains([.mouseMoved, .mouseEnteredAndExited]) {
                guard let owner = area.owner as? NSResponder else { continue }
                let rect = area.options.contains(.inVisibleRect) ? view.visibleRect : area.rect
                if rect.contains(view.convert(location, from: nil)) {
                    if !hoverOwners.contains(owner) {
                        hoverOwners.add(owner)
                        crossing(.mouseEntered, area).map(owner.mouseEntered)
                    }
                    owner.mouseMoved(with: moved)
                    owners.append("\(type(of: owner))")
                }
                else if hoverOwners.contains(owner) {
                    hoverOwners.remove(owner)
                    crossing(.mouseExited, area).map(owner.mouseExited)
                }
            }
            view.subviews.forEach(visit)
        }
        visit(frame)
        return owners
    }

    private func watchTable(x: Double, fromTop: Double, milliseconds: Double, action: [String]) {
        guard let window = NSApp.windows.first(where: \.canBecomeMain), let frame = window.contentView?.superview else { return }
        var view = frame.hitTest(NSPoint(x: x, y: frame.bounds.height - fromTop))
        while let current = view, !(current is NSTableView) { view = current.superview }
        guard let table = view as? NSTableView else { return reply(["error": "no table"]) }
        func describe() -> [String] {
            table.subviews.prefix(40).map { row in
                let shown = row.layer?.presentation()?.frame ?? .zero
                return "\(type(of: row)) row=\(table.row(for: row)) y=\(Int(row.frame.minY)) shown=\(Int(shown.minY)) h=\(Int(row.frame.height)) w=\(Int(row.frame.width))"
            }
        }
        var report: [String: Any] = ["class": "\(type(of: table))", "layer": table.layer != nil, "flipped": table.isFlipped, "before": describe(),
                                     "chain": sequence(first: table as NSView, next: \.superview).prefix(14).map { "\(type(of: $0)) \($0.frame)" }]
        guard milliseconds > 0 else { return reply(report) }
        let began = CACurrentMediaTime()
        var lines = [String]()
        isWatching = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            if let command = action.first { self?.run(command, Array(action.dropFirst())) }
        }
        sweepTimer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            let elapsed = (CACurrentMediaTime() - began) * 1000
            lines.append("\(Int(elapsed)): " + table.subviews.prefix(24).map { row in
                "\(table.row(for: row)):\(Int(row.frame.minY))/\(Int(row.layer?.presentation()?.frame.minY ?? -1))"
            }.joined(separator: " "))
            guard elapsed > milliseconds else { return }
            timer.invalidate()
            report["over time"] = lines
            self?.isWatching = false
            self?.reply(report)
        }
        sweepTimer.map { RunLoop.main.add($0, forMode: .common) }
    }

    private func tap(x: Double, fromTop: Double) {
        guard let window = NSApp.windows.first(where: \.canBecomeMain), let frame = window.contentView?.superview else { return }
        let location = NSPoint(x: x, y: frame.bounds.height - fromTop)
        guard let view = frame.hitTest(frame.convert(location, from: nil)) else { return }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
        }
    }

    private func pressRow(x: Double, fromTop: Double) {
        guard let window = NSApp.windows.first(where: \.canBecomeMain), let frame = window.contentView?.superview else { return }
        let location = NSPoint(x: x, y: frame.bounds.height - fromTop)
        var view = frame.hitTest(location)
        while let current = view, !(current is NSTableView) { view = current.superview }
        guard let table = view as? NSTableView else { return }
        let stage = table.subviews.lazy.compactMap { $0 as? LightStage }.first
        stage?.setPressed(location)
        // 表格收到按下之後走的也是這一步：改選取，再通知 SwiftUI
        table.selectRowIndexes(IndexSet(integer: table.row(at: table.convert(location, from: nil))), byExtendingSelection: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { stage?.setPressed(nil) }
    }

    private func fly(_ action: String) {
        guard let flight = CoverFlight.debugCurrent else { return }
        CoverFlight.debugIgnoresEvent = true
        frameTimer.mark()
        switch action {
        case "open": model.player.currentItem.map { flight.open($0.artworkSource, model.navigation) }
        case "close": flight.close(model.player.currentItem?.artworkSource, model.navigation)
        case "prepare": model.player.currentItem.map { flight.prepare($0.artworkSource) }
        case "toggle": model.navigation.showsPlayer.toggle()
        case "next": model.player.next()
        default: break
        }
    }

    private func film(_ actions: [String], milliseconds: Double, output: String) {
        guard let window = NSApp.windows.first(where: \.canBecomeMain) else { return }
        for (index, action) in actions.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12 * Double(index)) { [weak self] in self?.fly(action) }
        }
        let began = CACurrentMediaTime()
        var shots = [(time: Int, image: NSBitmapImageRep)]()
        sweepTimer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            let elapsed = (CACurrentMediaTime() - began) * 1000
            if let image = Self.capture(window) { shots.append((Int(elapsed), image)) }
            guard elapsed > milliseconds else { return }
            timer.invalidate()
            for (index, shot) in shots.enumerated() {
                try? shot.image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output + String(format: "/%04d.png", index + 1)))
            }
            self?.reply(["times": shots.map(\.time)])
        }
        sweepTimer.map { RunLoop.main.add($0, forMode: .common) }
    }

    /// 動作是 flight、hover、press、page 等指令，用逗號隔開參數、用 + 連接，「wait,毫秒」是中間等多久。時間從第一個動作算起
    private func watch(_ script: String, milliseconds: Double, output: String) {
        guard let window = frontWindow else { return }
        let number = UInt32(window.windowNumber)
        let began = CACurrentMediaTime() + 0.1
        isWatching = true
        var delay = 0.1
        for step in script.split(separator: "+") {
            let words = step.split(separator: " ").map(String.init)
            if words[0] == "wait" { delay += (Double(words[1]) ?? 0) / 1000 }
            else { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.run(words[0], Array(words.dropFirst())) } }
        }
        Thread.detachNewThread { [weak self] in
            var shots = [(time: Double, image: CGImage)]()
            while (CACurrentMediaTime() - began) * 1000 < milliseconds {
                // 拍完才記時間：到這時候，畫面一定已經是這個樣子
                if let image = WindowPicture.take(number) { shots.append(((CACurrentMediaTime() - began) * 1000, image)) }
                usleep(2000)
            }
            for (index, shot) in shots.enumerated() {
                try? NSBitmapImageRep(cgImage: shot.image).representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: output + String(format: "/%04d.png", index + 1)))
            }
            let times = shots.map { ($0.time * 10).rounded() / 10 }
            DispatchQueue.main.async {
                self?.isWatching = false
                self?.reply(["times": times])
            }
        }
    }

    /// 指標從 x0 等速滑到 x1，同時每一格拍下視窗，看滑過的底色跟不跟得上
    private var sweepTimer: Timer?

    private func sweep(from start: Double, to end: Double, fromTop: Double, milliseconds: Double, output: String) {
        guard let window = NSApp.windows.first(where: \.canBecomeMain) else { return }
        let began = CACurrentMediaTime()
        var shots = [(time: Int, x: Int, image: NSBitmapImageRep)]()
        sweepTimer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { return }
            let elapsed = (CACurrentMediaTime() - began) * 1000
            let x = start + (end - start) * min(1, elapsed / milliseconds)
            // 先拍現在的樣子，再移動指標，圖上標的就是這一格的指標位置
            if let image = Self.capture(window) { shots.append((Int(elapsed), Int(x), image)) }
            _ = self.moveHover(x: x, fromTop: fromTop)
            guard elapsed > milliseconds + 260 else { return }
            timer.invalidate()
            for (index, shot) in shots.enumerated() {
                try? shot.image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output + String(format: "/%04d.png", index + 1)))
            }
            self.reply(["times": shots.map { "\($0.time)ms x=\($0.x)" }])
        }
        sweepTimer.map { RunLoop.main.add($0, forMode: .common) }
    }

    /// 送一個按鍵，回報之前的焦點在哪裡，用來確認空白鍵和方向鍵會到對的地方
    private func key(code: UInt16) {
        guard let window = NSApp.windows.first(where: \.canBecomeMain) else { return }
        let characters: [UInt16: String] = [0: "a", 36: "\r", 49: " ", 53: "\u{1b}", 125: "\u{F701}", 126: "\u{F700}"]
        let text = characters[code] ?? ""
        let responder = window.firstResponder
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: code > 120 ? [.function, .numericPad] : [],
                                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                         context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
            // 直接交給視窗：App 不在前景時 postEvent 的按鍵沒有視窗可以收
            if let event { window.sendEvent(event) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.reply(["responder": responder.map { "\(type(of: $0))" } ?? "nil", "isKey": window.isKeyWindow,
                        "consumesSpace": SpaceKeyMonitor.consumesSpace(responder),
                        "status": "\(self.model.player.status)", "title": self.model.player.currentItem?.title ?? ""])
        }
    }

    private let frameTimer = FrameTimer()

    /// 帶字的是 ⌘ 快捷鍵，沒帶的是 Esc
    private func postKey(code: UInt16, characters: String) {
        // 125 下、126 上：直接給列表，才看得到方向鍵換列
        let arrows: [UInt16: String] = [125: "\u{F701}", 126: "\u{F700}"]
        let characters = arrows[code] ?? characters
        guard let window = NSApp.windows.first(where: \.canBecomeMain),
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                                           modifierFlags: arrows[code] != nil ? [.function, .numericPad] : characters == "\u{1b}" ? [] : .command,
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                           characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return }
        CoverFlight.debugIgnoresEvent = false
        if arrows[code] != nil, let table = window.contentView.flatMap(Self.firstTable) { window.makeFirstResponder(table) }
        NSApp.postEvent(event, atStart: false)
    }

    private static func firstTable(in view: NSView) -> NSTableView? {
        view as? NSTableView ?? view.subviews.lazy.compactMap(firstTable).first
    }

    private func appKey(code: UInt16) {
        guard let window = NSApp.windows.first(where: \.canBecomeMain),
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                           charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: code) else { return }
        NSApp.sendEvent(event)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.reply(["showsPlayer": self?.model.navigation.showsPlayer ?? false])
        }
    }

    /// 走 postEvent 才會成為 NSApp.currentEvent，SwiftUI 的手勢要靠它
    private func post(_ kind: NSEvent.EventType, at location: NSPoint, in window: NSWindow) {
        let event = NSEvent.mouseEvent(with: kind, location: location, modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        if let event { NSApp.postEvent(event, atStart: false) }
    }

    /// 按下、分段移動、放開，中間隔一點時間手勢才認得出是拖曳
    private func drag(x: Double, fromTop: Double, by distance: Double) {
        guard let window = NSApp.windows.first(where: \.canBecomeMain), let frame = window.contentView?.superview else { return }
        let start = NSPoint(x: x, y: frame.bounds.height - fromTop)
        let steps = 10
        frame.hitTest(start).map(takeFirstClick)
        post(.leftMouseDown, at: start, in: window)
        for step in 1...steps {
            let offset = distance * Double(step) / Double(steps)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04 * Double(step)) { [weak self] in
                self?.post(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y - offset), in: window)
            }
        }
        let end = NSPoint(x: start.x, y: start.y - distance)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04 * Double(steps + 1)) { [weak self] in
            self?.post(.leftMouseUp, at: end, in: window)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04 * Double(steps + 1) + 0.4) { [weak self] in
            guard let self else { return }
            self.reply(["titles": self.model.player.queue.map(\.title), "current": self.model.player.currentIndex ?? -1])
        }
    }

    /// App 不在前景時第一下只算啟用視窗。測試不該搶走使用者的前景，所以讓這個 view 收第一下，其餘照平常的路徑走
    private func takeFirstClick(_ view: NSView) {
        let accepts: @convention(block) (AnyObject, NSEvent?) -> Bool = { _, _ in true }
        class_replaceMethod(type(of: view), #selector(NSView.acceptsFirstMouse(for:)), imp_implementationWithBlock(accepts), "B@:@")
    }

    private func scrub(x: Double, fromTop: Double, by distance: Double, vertically drop: Double, ending: String) {
        guard let window = NSApp.windows.first(where: \.canBecomeMain), let frame = window.contentView?.superview else { return }
        let start = NSPoint(x: x, y: frame.bounds.height - fromTop), origin = window.frame.origin
        let view = frame.hitTest(start), hit = view.map { "\(type(of: $0))" } ?? "nil"
        if let view {
            takeFirstClick(view)
        }
        let steps = 10
        var trail = [Double]()
        post(.leftMouseDown, at: start, in: window)
        for step in 1...steps {
            let part = Double(step) / Double(steps)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04 * Double(step)) { [weak self] in
                self?.post(.leftMouseDragged, at: NSPoint(x: start.x + distance * part, y: start.y - drop * part), in: window)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04 * Double(step) + 0.03) { trail.append(Scrubber.debugFraction ?? -1) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04 * Double(steps + 1)) { [weak self] in
            guard let self else { return }
            if ending == "escape" { self.postKey(code: 53, characters: "\u{1b}") }
            DispatchQueue.main.asyncAfter(deadline: .now() + (ending == "release" ? 0 : 0.1)) {
                self.post(.leftMouseUp, at: NSPoint(x: start.x + distance, y: start.y - drop), in: window)
            }
        }
        let before = model.player.clock.elapsed
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04 * Double(steps + 1) + 0.4) { [weak self] in
            guard let self else { return }
            self.reply(["hit": hit, "active": NSApp.isActive, "key": window.isKeyWindow, "before": before, "after": self.model.player.clock.elapsed,
                        "duration": self.model.player.clock.duration, "showsPlayer": self.model.navigation.showsPlayer,
                        "moved": [window.frame.minX - origin.x, window.frame.minY - origin.y], "trail": trail, "seeks": Scrubber.debugSeeks])
        }
    }

    private func rightClick(x: Double, fromTop: Double) {
        guard let window = NSApp.windows.first(where: \.canBecomeMain), let frame = window.contentView?.superview else { return }
        let location = NSPoint(x: x, y: frame.bounds.height - fromTop)
        post(.rightMouseDown, at: location, in: window)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in self?.post(.rightMouseUp, at: location, in: window) }
    }

    /// 全螢幕時工具列在獨立的視窗裡，主視窗的圖片看不到，要逐一列出
    private func toggleFullScreen(output: String?) {
        guard let window = NSApp.windows.first(where: \.canBecomeMain) else { return reply(["error": "no window"]) }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.toggleFullScreen(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self else { return }
            var report = self.windowReport(main: window)
            if let output {
                for (index, other) in NSApp.windows.enumerated() where "\(type(of: other))".contains("Toolbar") {
                    guard let frame = other.contentView?.superview ?? other.contentView,
                          let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { continue }
                    frame.cacheDisplay(in: frame.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(output)-\(index).png"))
                    report["image"] = "\(output)-\(index).png"
                }
            }
            self.reply(report)
        }
    }

    private func windowReport(main: NSWindow) -> [String: Any] {
        func tree(_ view: NSView, depth: Int) -> [String] {
            let line = String(repeating: "  ", count: depth) + "\(type(of: view)) hidden=\(view.isHidden) alpha=\(view.alphaValue) frame=\(view.frame)"
            return [line] + (depth < 3 ? view.subviews.flatMap { tree($0, depth: depth + 1) } : [])
        }
        let options = NSApp.currentSystemPresentationOptions
        return ["windows": NSApp.windows.map { "\(type(of: $0)) visible=\($0.isVisible) alpha=\($0.alphaValue) frame=\($0.frame) level=\($0.level.rawValue)" },
                "fullScreen": main.styleMask.contains(.fullScreen),
                "autoHideToolbar": options.contains(.autoHideToolbar),
                "fullScreenOption": options.contains(.fullScreen),
                "toolbarVisible": main.toolbar?.isVisible ?? false,
                "layout": "\(main.contentLayoutRect)",
                "toolbarWindows": NSApp.windows.filter { "\(type(of: $0))".contains("Toolbar") }.flatMap { window in
                    (window.contentView?.superview ?? window.contentView).map { tree($0, depth: 0) } ?? []
                }]
    }

    /// 捲動指定位置底下的捲動區，回報捲到哪裡；距離給 0 只回報
    private func scroll(x: Double, fromTop: Double, by distance: Double) {
        guard let window = NSApp.windows.first(where: \.canBecomeMain), let frame = window.contentView?.superview else { return }
        var view = frame.hitTest(NSPoint(x: x, y: frame.bounds.height - fromTop))
        while let current = view, !(current is NSScrollView) { view = current.superview }
        guard let scrollView = view as? NSScrollView else { return reply(["error": "no scroll view"]) }
        let clip = scrollView.contentView
        if distance != 0 {
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + distance))
            scrollView.reflectScrolledClipView(clip)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.reply(["y": Double(clip.bounds.minY)]) }
    }

    private func burst(output: String, action: @escaping () -> Void) {
        guard let frame = NSApp.windows.first(where: \.canBecomeMain)?.contentView?.superview else { return }
        let start = Date()
        var frames = [(TimeInterval, NSBitmapImageRep)]()
        func capture() {
            if let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
                frame.cacheDisplay(in: frame.bounds, to: bitmap)
                frames.append((Date().timeIntervalSince(start), bitmap))
            }
            guard frames.count < 10 else {
                for (index, item) in frames.enumerated() {
                    try? item.1.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(output)-\(index).png"))
                }
                return reply(["times": frames.map { Int($0.0 * 1000) }])
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.008, execute: capture)
        }
        action()
        DispatchQueue.main.async(execute: capture)
    }

    /// 待播清單那一欄在整個視窗的圖片裡是一片白，要單獨畫。底色由視窗提供，這裡是透明的
    private func inspectorImage(output: String) -> String {
        func find(_ view: NSView) -> NSView? {
            if "\(type(of: view))".contains("InspectorStyleContext") { return view }
            return view.subviews.lazy.compactMap(find).first
        }
        guard let view = NSApp.windows.first(where: \.canBecomeMain)?.contentView.flatMap(find),
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return "none" }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output))
        return "\(view.convert(view.bounds, to: nil))"
    }

    static func capture(_ window: NSWindow) -> NSBitmapImageRep? {
        WindowPicture.take(UInt32(window.windowNumber)).map(NSBitmapImageRep.init(cgImage:))
    }

    /// 主視窗存成 output，上面的對話框另外存成 -sheet1、-sheet2
    private func captureWindows(output: String) -> [String] {
        guard let main = NSApp.windows.first(where: \.canBecomeMain) else { return ["no window"] }
        return ([main] + main.sheets).enumerated().compactMap { index, window in
            guard let bitmap = Self.capture(window) else { return nil }
            let path = index == 0 ? output : output.replacingOccurrences(of: ".png", with: "-sheet\(index).png")
            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            return "\(path) \(bitmap.pixelsWide)x\(bitmap.pixelsHigh)"
        }
    }

    /// 從關閉鈕往上列出每一層的顯示狀態，找出視窗按鈕被誰藏起來
    private func windowChrome(output: String?) -> [String: Any] {
        guard let window = NSApp.windows.first(where: \.canBecomeMain),
              let close = window.standardWindowButton(.closeButton) else { return ["error": "no window"] }
        func describe(_ view: NSView) -> String {
            "\(type(of: view)) hidden=\(view.isHidden) alpha=\(view.alphaValue) frame=\(view.frame)"
        }
        var chain = [String]()
        var view: NSView? = close
        while let current = view {
            chain.append(describe(current))
            view = current.superview
        }
        if let output, let frame = window.contentView?.superview,
           let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
            frame.cacheDisplay(in: frame.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output))
        }
        return ["chain": chain,
                "themeSubviews": window.contentView?.superview?.subviews.map(describe) ?? [],
                "style": window.styleMask.rawValue,
                "transparentTitlebar": window.titlebarAppearsTransparent,
                "titleVisibility": window.titleVisibility.rawValue,
                "toolbar": window.toolbar != nil,
                "toolbarVisible": window.toolbar?.isVisible ?? false]
    }

    /// 假的收件匣，一步一步走：0 兩首處理中、一首要確認；1 換下一個步驟；2 一首處理好了；3 要確認的也歸檔了
    private func showFakeInbox(step: Int) {
        func item(_ name: String, _ status: InboxModel.Item.Status) -> InboxModel.Item {
            InboxModel.Item(path: "/preview/收件匣/\(name)", status: status, plan: nil, note: "已轉成 FLAC，和原檔逐樣本相同", size: 1, modified: 0)
        }
        func entry(_ index: Int, _ name: String) -> InboxModel.LogEntry {
            InboxModel.LogEntry(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(index)")!, date: .now.addingTimeInterval(-3600),
                                name: name, destination: "/preview/日文/\(name)", note: nil)
        }
        var items = [item("a.m4a", .working(step == 0 ? "轉成 FLAC" : "比對 Apple Music")), item("b.flac", .waiting), item("c.flac", .review), item("d.flac", .failed("無法讀取檔案"))]
        var log = [entry(1, "x.flac"), entry(2, "y.flac")]
        if step >= 2 { log.insert(entry(3, "a.flac"), at: 0); items.removeFirst() }
        if step >= 3 { log.insert(entry(4, "c.flac"), at: 0); items.removeAll { $0.name == "c.flac" } }
        model.inbox.debugShow(items: items, log: log)
    }

    private func open(page: String, argument: String) {
        let navigation = model.navigation
        switch page {
        case "playlist": navigation.open(.playlist(model.playlists.playlists[Int(argument) ?? 0].id))
        case "unmatched": navigation.open(.unmatched)
        case "musicrecent": navigation.open(.musicRecent)
        case "artist":
            let name = argument.replacingOccurrences(of: "_", with: " ")
            if let artist = model.index.artistsByName[name] { navigation.open(.artist(artist)) }
        case "musicalbum": navigation.open(.musicAlbum(model.index.recentMusic[Int(argument) ?? 0]))
        case "togglesidebar": NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
        case "settings": navigation.open(.settings)
        case "review": navigation.review(model.reviewQueue)
        case "reviewclose": navigation.reviewRequest = nil
        case "genres": navigation.open(.genres)
        case "artists": navigation.open(.artists)
        case "player": navigation.showsPlayer.toggle()
        case "export": navigation.exportRequest = model.albums.first.map { ExportSheetRequest(title: $0.title, albums: [$0]) }
        case "recent": navigation.open(.recentlyAdded)
        case "localonly": navigation.open(.localOnly)
        case "inbox": navigation.open(.inbox)
        case "songs": navigation.open(.songs)
        case "albums": navigation.open(.albums)
        case "album": navigation.open(.album(model.albums[Int(argument) ?? 0]))
        case "queue": navigation.showsQueue.toggle()
        default: navigation.open(.home)
        }
    }

    /// 每一首都實際找封面並解碼，回報找不到或解不開的檔案
    private func checkArtwork() {
        let tracks = model.library.tracks
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let lock = NSLock()
            var found = 0
            var missing = [String]()
            var undecodable = [String]()
            DispatchQueue.concurrentPerform(iterations: tracks.count) { index in
                let track = tracks[index]
                let data = TrackArtwork.data(for: track)
                let source = data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
                let decoded = source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } != nil
                lock.lock()
                if data == nil { missing.append(track.path) }
                else if !decoded { undecodable.append(track.path) }
                else { found += 1 }
                lock.unlock()
            }
            self?.reply(["tracks": tracks.count, "found": found, "missing": missing, "undecodable": undecodable])
        }
    }

    private func suggestions(from start: Int, count: Int) -> [String: Any] {
        let scored = model.reviewScores.values
        let queue = model.reviewQueue
        let rows = queue.dropFirst(start).prefix(count).map { track -> String in
            let top = model.suggester.suggestions(for: track, limit: 1).first
            let target = top.map { "\($0.score) \($0.entry.title) | \($0.entry.artist) | \($0.entry.album) | \(MatchReason.summary($0.reasons))" } ?? "-"
            let taken = top.flatMap { model.match(for: $0.entry) }.map { " TAKEN " + $0.track.path } ?? ""
            return "\(track.path) -> \(target)\(taken)"
        }
        let likely = queue.compactMap { model.suggester.suggestions(for: $0, limit: 1).first }.filter(\.isLikely)
        return ["suggested": scored.count,
                "likely": likely.count,
                "likelyTaken": likely.filter { model.match(for: $0.entry) != nil }.count,
                "certain": model.certainLinks(in: queue).count,
                "rows": Array(rows)]
    }

    /// 用新的標籤重算一次索引，和目前的結果比較；只計算，不寫入任何東西
    private func checkTags() {
        let tracks = model.library.tracks
        let addedAt = model.library.addedAt
        let decisions = model.review.decisions
        let before = model.index
        var seen = Set<String>()
        let entries = (model.playlists.library + model.playlists.playlists.flatMap(\.entries)).filter { seen.insert($0.trackID).inserted }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let updated = tracks.map { $0.updating(with: TrackMetadata.tags(for: $0.url)) }
            let pairs = zip(tracks, updated)
            let resolution = MatchResolver.resolve(tracks: updated, entries: entries, decisions: decisions)
            let index = LibraryIndex.build(tracks: updated, addedAt: addedAt, apple: resolution.apple, decisions: decisions)
            let names = Set(before.artists.map(\.name))
            let multiDisc = index.albums.filter { Set($0.tracks.map(\.discNumber)).count > 1 && $0.tracks.contains { !$0.path.hasSuffix(".flac") } }
            self?.reply([
                "discGained": pairs.filter { $0.discNumber != $1.discNumber }.count,
                "albumArtistGained": pairs.filter { $0.albumArtist != $1.albumArtist }.count,
                "artistFilled": pairs.filter { $0.artist.isEmpty && !$1.artist.isEmpty }.count,
                "flacChanged": pairs.filter { $0.path.hasSuffix(".flac") && ($0.artist != $1.artist || $0.discNumber != $1.discNumber || $0.albumArtist != $1.albumArtist) }.count,
                "stillNoArtist": updated.filter { $0.artist.isEmpty }.count,
                "multiLine": updated.filter { ($0.albumArtist ?? "").contains(where: \.isNewline) }.count,
                "albums": [before.albums.count, index.albums.count],
                "artists": [before.artists.count, index.artists.count],
                "compilations": [before.compilations.count, index.compilations.count],
                "unmatched": [before.unmatchedTracks.count, index.unmatchedTracks.count],
                "matches": resolution.matches.count,
                "newArtists": index.artists.map(\.name).filter { !names.contains($0) }.prefix(16).map { $0 },
                "multiDiscAlbums": multiDisc.prefix(8).map { album in
                    "\(album.title) | " + album.tracks.prefix(3).map { "\($0.discNumber)-\($0.trackNumber)" }.joined(separator: " ") + " … "
                        + album.tracks.suffix(2).map { "\($0.discNumber)-\($0.trackNumber)" }.joined(separator: " ")
                },
                "multiDiscCount": multiDisc.count
            ])
        }
    }

    private func measureRebuild() {
        let tracks = model.library.tracks
        let addedAt = model.library.addedAt
        let decisions = model.review.decisions
        var seen = Set<String>()
        let entries = (model.playlists.library + model.playlists.playlists.flatMap(\.entries)).filter { seen.insert($0.trackID).inserted }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let start = Date()
            let resolution = MatchResolver.resolve(tracks: tracks, entries: entries, decisions: decisions)
            let resolved = Date()
            let index = LibraryIndex.build(tracks: tracks, addedAt: addedAt, apple: resolution.apple, decisions: decisions)
            let indexed = Date()
            let cache = MatchSuggestionCache()
            cache.update(entries: entries, tracks: tracks)
            let first = cache.scores(for: index.unmatchedTracks)
            let scored = Date()
            cache.update(entries: entries, tracks: tracks)
            _ = cache.scores(for: index.unmatchedTracks)
            self?.reply(["resolve": resolved.timeIntervalSince(start),
                         "index": indexed.timeIntervalSince(resolved),
                         "suggestFirst": scored.timeIntervalSince(indexed),
                         "suggestRepeat": Date().timeIntervalSince(scored),
                         "scores": first.count])
        }
    }

    private func list(playlist index: Int, from start: Int, count: Int) -> [String: Any] {
        let playlist = model.playlists.playlists[index]
        let rows = playlist.entries.dropFirst(start).prefix(count).map { entry -> String in
            let match = model.match(for: entry)
            let local = match.map { "\($0.track.sampleRate)/\($0.track.bitsPerSample) \($0.confidence)" } ?? "-"
            return "\(entry.position) | \(entry.title) | \(Int(entry.duration))s | local=\(local) | \(entry.cloudStatus)"
        }
        return ["name": playlist.name, "rows": Array(rows)]
    }

    private func summary() -> [String: Any] {
        let index = model.index
        return [
            "tracks": model.library.tracks.count,
            "albums": index.albums.count,
            "artists": index.artists.count,
            "genres": index.genres.map { "\($0.name) \($0.albums.count)/\($0.trackCount)" },
            "composers": index.composers.count,
            "compilations": index.compilations.count,
            "recent": index.recent.count,
            "unmatchedTracks": index.unmatchedTracks.count,
            "unmatchedAlbums": index.unmatchedAlbums.count,
            "favoritesLocal": model.favoritePaths.count,
            "musicLibrary": model.playlists.library.count,
            "favoritesMusic": model.playlists.library.filter { $0.isFavorite == true }.count,
            "matches": model.matches.count,
            "unmatchedSample": index.unmatchedTracks.prefix(40).map { "\($0.title) | \($0.artist) | \($0.album)" }
        ]
    }

    private func state() -> [String: Any] {
        let player = model.player
        return [
            "status": "\(player.status)",
            "route": player.activeRoute?.rawValue ?? "",
            "index": player.currentIndex ?? -1,
            "queue": player.queue.count,
            "title": player.currentItem?.title ?? "",
            "elapsed": player.clock.elapsed,
            "duration": player.clock.duration,
            "path": player.outputPath?.rawValue ?? "",
            "format": player.sourceFormat?.description ?? "",
            "message": player.message ?? "",
            "verification": player.lastVerification.map { "\($0.title) passed=\($0.passed) file=\($0.matchedFile)" } ?? "",
            "exclusive": BitPerfectClient.isExclusive,
            "device": model.routing.currentUID.flatMap(OutputDeviceInfo.name(uid:)) ?? "",
            "playlists": model.playlists.playlists.count,
            "matches": model.matches.count,
            "stream": model.streamFormat.map { "\($0.sampleRate)/\($0.bitDepth)" } ?? "",
            "deviceName": model.outputDeviceName,
            "sync": "\(model.playlists.syncState)",
            "appearance": NSApp.effectiveAppearance.name.rawValue,
            "deviceVolume": model.deviceVolume.map(Double.init) ?? -1,
            "duplicates": model.duplicates.count,
            "sheets": NSApp.windows.compactMap(\.attachedSheet).map { NSStringFromSize($0.frame.size) },
            "selection": "\(model.navigation.selection.map(String.init(describing:)) ?? "nil")"
        ]
    }

    /// 選單項目一行一個，子選單縮排；不能按的標 (disabled)，打勾的標 ✓
    private static func describe(_ menu: NSMenu) -> [String] {
        menu.items.flatMap { item -> [String] in
            if item.isSeparatorItem { return ["----"] }
            let line = (item.state == .on ? "✓ " : "") + item.title + (item.isEnabled ? "" : " (disabled)")
            return [line] + (item.submenu.map { describe($0).map { "    " + $0 } } ?? [])
        }
    }

    /// watch 結束前，中間那些指令的回覆不寫出去
    private var isWatching = false

    private func reply(_ object: [String: Any]) {
        guard !isWatching, let directory, let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: directory.appendingPathComponent("out"), options: .atomic)
    }
}

/// 只在 Debug 組建：靜音的預覽不會真的載入，用這個看那些畫面
@Observable
final class DebugFlags {
    static let shared = DebugFlags()
    var isLoading = false
}

/// 量動畫期間主執行緒最長停了多久
private final class FrameTimer: NSObject {
    private var link: CADisplayLink?
    private var times = [CFTimeInterval]()
    private var ticksAtStart = 0
    private var began: CFTimeInterval = 0
    private var tookOff: CFTimeInterval?
    /// 每一格側欄右緣在哪裡，才知道畫面真的每一格都有動，而不只是主執行緒沒停
    private var edges = [CGFloat]()
    private weak var sidebar: NSView?

    private static func sidebarPane() -> NSView? {
        var waiting = NSApp.windows.compactMap { $0.canBecomeMain ? $0.contentView?.superview : nil }
        while !waiting.isEmpty {
            let view = waiting.removeFirst()
            if let split = view as? NSSplitView, split.isVertical, let first = split.arrangedSubviews.first ?? split.subviews.first { return first }
            waiting += view.subviews
        }
        return nil
    }

    /// 封面起飛後的那一段另外算：起飛前那一格在切換頁面，本來就久
    func mark() { began = CACurrentMediaTime() }

    func run(_ command: String) -> [String: Any] {
        guard command == "stop" else {
            link?.invalidate()
            times = []
            ticksAtStart = VUNeedleDriver.debugTicks
            tookOff = nil
            edges = []
            sidebar = Self.sidebarPane()
            CoverFlight.debugOnTakeOff = { [weak self] in self?.tookOff = CACurrentMediaTime() }
            link = NSScreen.main?.displayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
            return ["started": link != nil]
        }
        link?.invalidate()
        link = nil
        let gaps = zip(times.dropFirst(), times).map { ($0 - $1) * 1000 }
        var report: [String: Any] = ["needleTicks": VUNeedleDriver.debugTicks - ticksAtStart, "frames": times.count, "longest": gaps.max() ?? 0, "over20": gaps.filter { $0 > 20 }.count]
        // 掉格發生在開始後幾毫秒、停了多久
        report["slow"] = zip(times, gaps).filter { $1 > 20 }.map { "\(Int(($0 - times[0]) * 1000))+\(Int($1))" }.joined(separator: " ")
        if let first = edges.first, let from = edges.firstIndex(where: { $0 != first }), let to = edges.lastIndex(where: { $0 != edges[edges.count - 1] }) {
            let moving = edges[max(0, from - 1)...min(edges.count - 1, to + 1)]
            report["sidebarFrames"] = moving.count - 1
            report["sidebarStill"] = zip(moving, moving.dropFirst()).filter { $0 == $1 }.count
            report["sidebarPath"] = moving.map { String(Int($0.rounded())) }.joined(separator: " ")
        }
        if let tookOff {
            let flight = zip(times.dropFirst(), times).filter { $0.1 >= tookOff }.map { ($0 - $1) * 1000 }
            report["flightLongest"] = flight.max() ?? 0
            report["waited"] = (tookOff - began) * 1000
        }
        return report
    }

    @objc private func tick() {
        times.append(CACurrentMediaTime())
        // 還沒放進視窗伺服器的樹裡就沒有 presentation，那時讀模型的值
        guard let sidebar, let layer = sidebar.layer else { return }
        edges.append((layer.presentation() ?? layer).frame.maxX)
    }
}
#endif
