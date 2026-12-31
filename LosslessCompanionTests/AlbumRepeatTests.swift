//
//  AlbumRepeatTests.swift
//  LosslessCompanionTests
//
//  「重複：專輯」：播完待播清單裡這張專輯的最後一首，回到同一張的第一首，其他歌不動。
//

import XCTest
@testable import LosslessCompanion

private func song(_ title: String, _ album: String, artist: String = "Artist", trackID: String? = nil, seconds: Double = 200) -> QueueItem {
    let track = trackID == nil ? makeTrack(title: title, artist: artist, album: album, seconds: seconds) : nil
    return QueueItem(id: album + title, title: title, artist: artist, album: album, duration: seconds, route: track == nil ? .appleMusic : .local,
                     local: track, stream: trackID.map { StreamReference(playlistID: "AA", trackID: $0) })
}

final class AlbumRepeatTests: XCTestCase {
    private var local: FakeLocal!
    private var stream: FakeStream!
    private var clock: TestClock!
    private var player: PlaybackCoordinator!
    private var events: [String]!
    private var timers: [DispatchWorkItem]!

    private let format = AudioSourceFormat(sampleRate: 44_100, bitsPerSample: 16, channels: 2, frameCount: 8_820_000)

    override func setUp() {
        local = FakeLocal()
        stream = FakeStream()
        clock = TestClock()
        events = []
        timers = []
        local.log = { [unowned self] in self.events.append($0) }
        stream.log = { [unowned self] in self.events.append($0) }
        let testClock = clock!
        player = PlaybackCoordinator(local: local, stream: stream, deviceUID: { "DAC" }, now: { testClock.date },
                                     schedule: { [unowned self] _, item in self.timers.append(item) })
        player.repeatMode = .album
    }

    private func start(_ items: [QueueItem], at index: Int = 0) {
        player.play(items: items, startIndex: index)
        guard items[index].route == .local else { return }
        local.finishPlay()
        local.onTrackStarted?(0, format, .directInteger)
    }

    /// 引擎自己播到清單裡的第幾首
    private func engineReaches(_ position: Int) {
        local.onTrackStarted?(position, format, .directInteger)
    }

    /// 目前這首串流播到最後，換歌計時器到了
    private func finishStream(_ trackID: String, seconds: Double = 200) {
        stream.finishPlay()
        stream.onEvent?(.playing(trackID: trackID))
        clock.advance(3)
        stream.onProgress?(seconds - 1, trackID)
        guard let timer = timers.last, !timer.isCancelled else { return XCTFail("沒有排定換歌") }
        timer.perform()
    }

    /// 引擎現在排好的所有歌，用它收到的指令重組出來
    private var engineTitles: [String] {
        local.upcoming.reduce(local.playedRuns.last ?? []) { Array($0[...$1.after]) + $1.titles }
    }

    // MARK: - 本地檔案

    func testAnAlbumAloneLoopsInOneEngineRun() {
        start([song("1", "X"), song("2", "X"), song("3", "X")])
        XCTAssertEqual(local.playedRuns, [["1", "2", "3", "1"]], "回到第一首也先交給引擎，才能無縫接上")
        engineReaches(1)
        engineReaches(2)
        XCTAssertEqual(player.currentIndex, 2)
        engineReaches(3)
        XCTAssertEqual(player.currentIndex, 0)
        XCTAssertEqual(player.status, .playing)
        XCTAssertEqual(player.queue.count, 3)
        XCTAssertEqual(local.playedRuns.count, 1, "中間沒有停過")
    }

    /// 每換一首補上一首，轉再多圈都不會播完
    func testTheLoopNeverRunsOut() {
        start([song("1", "X"), song("2", "X"), song("3", "X")])
        for position in 1...20 {
            engineReaches(position)
            XCTAssertEqual(player.currentIndex, position % 3)
            XCTAssertGreaterThanOrEqual(engineTitles.count, position + 4)
        }
        XCTAssertEqual(engineTitles, (0..<engineTitles.count).map { String($0 % 3 + 1) })
        XCTAssertEqual(local.playedRuns.count, 1)
        XCTAssertTrue(local.skips.isEmpty)
    }

    func testOtherSongsInTheQueueStayAndNeverReachTheEngine() {
        let queue = [song("0", "Before"), song("1", "X"), song("2", "X"), song("9", "After")]
        start(queue, at: 1)
        for position in 1...6 { engineReaches(position) }
        XCTAssertFalse(engineTitles.contains("0"))
        XCTAssertFalse(engineTitles.contains("9"), "引擎不能預先解碼到別張專輯")
        XCTAssertEqual(player.queue, queue)
        XCTAssertEqual(player.currentIndex, 1)
    }

    func testAnAlbumScatteredThroughTheQueue() {
        start([song("1", "X"), song("9", "Y"), song("2", "X"), song("8", "Y"), song("3", "X")])
        XCTAssertEqual(local.playedRuns, [["1", "2", "3", "1"]])
        var visited = [player.currentIndex]
        for position in 1...3 {
            engineReaches(position)
            visited.append(player.currentIndex)
        }
        XCTAssertEqual(visited, [0, 2, 4, 0])
    }

    /// 從中間的歌開始，播完最後一首還是回到第一首
    func testStartingInTheMiddleReturnsToTheFirstSong() {
        start([song("1", "X"), song("2", "X"), song("3", "X")], at: 1)
        XCTAssertEqual(local.playedRuns, [["2", "3", "1", "2"]])
        engineReaches(2)
        XCTAssertEqual(player.currentIndex, 0)
    }

    /// 照清單目前的順序，不照音軌
    func testAShuffledQueueLoopsInQueueOrder() {
        start([song("3", "X"), song("7", "Y"), song("1", "X"), song("2", "X")])
        XCTAssertEqual(local.playedRuns, [["3", "1", "2", "3"]])
    }

    func testASingleSongRepeatsItself() {
        start([song("1", "X"), song("9", "Y")])
        XCTAssertEqual(Set(local.playedRuns[0]), ["1"])
        local.onPosition?(0, 44_100 * 150)
        XCTAssertGreaterThan(player.clock.elapsed, 100)
        engineReaches(1)
        XCTAssertEqual(player.currentIndex, 0)
        XCTAssertEqual(player.clock.elapsed, 0, "同一首重新開始，進度也要歸零")
        XCTAssertTrue(player.canGoNext)
    }

    func testSameNameByAnotherArtistIsAnotherAlbum() {
        start([song("1", "Greatest Hits", artist: "Alpha"), song("2", "Greatest Hits", artist: "Alpha"),
               song("1b", "Greatest Hits", artist: "Beta")])
        for position in 1...4 { engineReaches(position) }
        XCTAssertFalse(engineTitles.contains("1b"))
    }

    // MARK: - 換模式與操作

    /// 引擎可能已經排好別張專輯的歌，換模式要馬上換掉，正在播的不中斷
    func testSwitchingModesWhilePlaying() {
        player.repeatMode = .off
        start([song("1", "X"), song("2", "X"), song("9", "Y")])
        XCTAssertEqual(engineTitles, ["1", "2", "9"])
        player.repeatMode = .album
        XCTAssertEqual(engineTitles, ["1", "2", "1", "2"])
        engineReaches(1)
        engineReaches(2)
        XCTAssertEqual(player.currentIndex, 0)
        player.repeatMode = .off
        XCTAssertEqual(Array(engineTitles.dropFirst(2)), ["1", "2", "9"], "關閉後照原本的清單往下播")
        engineReaches(3)
        engineReaches(4)
        XCTAssertEqual(player.currentItem?.title, "9")
        XCTAssertEqual(local.playedRuns.count, 1)
        XCTAssertTrue(local.skips.isEmpty)
    }

    func testSwitchingToRepeatOneWhilePlaying() {
        player.repeatMode = .off
        start([song("1", "X"), song("2", "X")])
        player.repeatMode = .one
        XCTAssertEqual(engineTitles, ["1"])
    }

    func testNextOnTheLastSongReturnsToTheFirst() {
        start([song("1", "X"), song("2", "X"), song("9", "Y")])
        player.next()
        XCTAssertEqual(player.currentIndex, 1)
        player.next()
        XCTAssertEqual(player.currentIndex, 0)
        XCTAssertEqual(local.skips, [1, 2], "在同一段播放裡跳")
        XCTAssertEqual(local.playedRuns.count, 1)
    }

    func testPreviousStillFollowsTheQueue() {
        start([song("9", "Y"), song("1", "X"), song("2", "X")], at: 1)
        player.previous()
        XCTAssertEqual(player.currentIndex, 0)
        XCTAssertEqual(player.currentItem?.album, "Y")
    }

    func testChoosingASongFromAnotherAlbumLoopsThatAlbum() {
        start([song("1", "X"), song("2", "X"), song("8", "Y"), song("9", "Y")])
        player.jump(to: 3)
        XCTAssertEqual(local.playedRuns.last?.prefix(3), ["9", "8", "9"])
        local.finishPlay()
        engineReaches(0)
        engineReaches(1)
        XCTAssertEqual(player.currentIndex, 2)
    }

    /// 轉過一圈之後改動清單，引擎接下來的歌與畫面仍然對得上
    func testEditingTheQueueDuringALaterLap() {
        start([song("1", "X"), song("2", "X"), song("3", "X"), song("9", "Y")])
        for position in 1...4 { engineReaches(position) }
        XCTAssertEqual(player.currentItem?.title, "2")
        player.remove(at: 0)
        XCTAssertEqual(player.currentItem?.title, "2")
        XCTAssertEqual(Array(engineTitles.dropFirst(5).prefix(2)), ["3", "2"])
        engineReaches(5)
        XCTAssertEqual(player.currentItem?.title, "3")
        player.playNext([song("4", "X")])
        XCTAssertEqual(engineTitles[6], "4")
        engineReaches(6)
        XCTAssertEqual(player.currentItem?.title, "4")
        engineReaches(7)
        XCTAssertEqual(player.currentItem?.title, "2")
        XCTAssertEqual(local.playedRuns.count, 1)
    }

    func testRemovingTheRestOfTheAlbumLeavesOneSongLooping() {
        start([song("1", "X"), song("2", "X"), song("9", "Y")])
        player.remove(at: 1)
        XCTAssertEqual(Set(engineTitles), ["1"])
        XCTAssertEqual(player.queue.count, 2)
    }

    // MARK: - Apple Music

    func testAStreamedAlbumReturnsToItsFirstSong() {
        start([song("0", "Before", trackID: "Z"), song("1", "X", trackID: "A"), song("2", "X", trackID: "B"), song("9", "Y", trackID: "C")], at: 1)
        finishStream("A")
        XCTAssertEqual(player.currentIndex, 2)
        finishStream("B")
        XCTAssertEqual(player.currentIndex, 1)
        XCTAssertEqual(stream.played.map(\.trackID), ["A", "B", "A"])
    }

    /// 橋接看的是這裡的狀態：循環時不能變成停止，不然 DAC 會交還再重開
    func testLoopingAStreamNeverLooksLikeAStop() {
        var statuses = [PlaybackCoordinator.Status]()
        start([song("1", "X", trackID: "A"), song("2", "X", trackID: "B")])
        let watch = player.$status.sink { statuses.append($0) }
        defer { watch.cancel() }
        for id in ["A", "B", "A", "B"] { finishStream(id) }
        XCTAssertFalse(statuses.contains(.idle))
        XCTAssertEqual(player.activeRoute, .appleMusic)
        XCTAssertEqual(player.currentIndex, 0)
    }

    func testASingleStreamedSongRepeatsItself() {
        start([song("1", "X", trackID: "A"), song("9", "Y", trackID: "C")])
        finishStream("A")
        XCTAssertEqual(stream.played.map(\.trackID), ["A", "A"])
    }

    func testAnAlbumOfFilesAndStreams() {
        start([song("1", "X"), song("2", "X"), song("3", "X", trackID: "C"), song("9", "Y")])
        XCTAssertEqual(local.playedRuns, [["1", "2"]], "串流前面的本地歌曲仍是一段")
        engineReaches(1)
        local.onFinished?(1)
        XCTAssertEqual(player.currentIndex, 2)
        finishStream("C")
        XCTAssertEqual(player.currentIndex, 0)
        XCTAssertEqual(local.playedRuns.last, ["1", "2"])
        XCTAssertNotEqual(player.status, .idle)
    }

    /// 專輯裡有歌不能串流時跳到同一張的下一首；整張只有一首時停下來，不會一直重試
    func testAStreamThatCannotPlay() {
        let failure = NSError(domain: "Test", code: 1)
        start([song("9", "Y", trackID: "C"), song("1", "X", trackID: "A"), song("2", "X", trackID: "B")], at: 2)
        stream.finishPlay(failure)
        XCTAssertEqual(player.currentIndex, 1)
        start([song("1", "X", trackID: "A"), song("9", "Y", trackID: "C")])
        let plays = stream.played.count
        stream.finishPlay(failure)
        XCTAssertEqual(stream.played.count, plays)
    }

    // MARK: - 不套用的時候

    func testAutoplayIsNotLooped() {
        let track = MusicCurrentTrack(trackID: "Q", title: "Q", artist: "Artist", album: "X", duration: 200, position: 0, isPlaying: true)
        let autoplay = QueueItem(autoplay: track)
        player.play(items: [autoplay], startIndex: 0)
        XCTAssertFalse(player.canGoNext)
        XCTAssertFalse(player.loopsAlbum)
    }
}

// MARK: - 哪些歌是同一張專輯

final class QueueAlbumsTests: XCTestCase {
    /// 走一遍 App 的流程，得到的就是播放時用的那一份
    private func albums(_ tracks: [LibraryTrack], _ entries: [MusicPlaylistEntry]) -> QueueAlbums {
        let resolution = MatchResolver.resolve(tracks: tracks, entries: entries, decisions: MatchDecisions())
        let index = LibraryIndex.build(tracks: tracks, addedAt: [:], apple: resolution.apple)
        let musicAlbums = MusicRecents.allAlbums(from: entries)
        let owners = AlbumCompletion.owners(albums: musicAlbums, localAlbums: index.albums, matches: resolution.matches, apple: resolution.apple)
        let completed = AlbumCompletion.songs(albums: musicAlbums, localAlbums: index.albums, matches: resolution.matches, apple: resolution.apple,
                                              merged: { _ in false }, owners: owners)
        return QueueAlbums(localAlbums: index.albums, entries: entries, musicAlbums: musicAlbums, owners: owners, completed: completed)
    }

    private func entry(_ position: Int, _ title: String, album: String, artist: String = "Artist", albumArtist: String = "", disc: Int = 1,
                       number: Int = 1, seconds: Double = 200) -> MusicPlaylistEntry {
        MusicPlaylistEntry(position: position, trackID: "T\(position)", title: title, artist: artist, albumArtist: albumArtist, album: album,
                           duration: seconds, trackNumber: number, discNumber: disc, year: 2020, cloudStatus: "subscription")
    }

    private func item(_ entry: MusicPlaylistEntry) -> QueueItem { QueueItem(entry: entry, playlistID: "P", match: nil, route: .appleMusic) }

    private func members(_ items: [QueueItem], around index: Int, in albums: QueueAlbums) -> [Int] {
        AlbumLoop.members(around: index, in: items.map(albums.ids))
    }

    func testEveryDiscIsTheSameAlbum() {
        let tracks = [1, 2].flatMap { disc in
            (1...2).map { makeTrack(title: "Disc \(disc) Song \($0)", album: "Long Album (Disc \(disc))", number: $0,
                                    seconds: 200 + Double(disc * 10 + $0), path: "/m/Long Album/CD\(disc)/\($0).flac") }
        }
        let items = tracks.map { QueueItem(track: $0) }
        XCTAssertEqual(members(items, around: 3, in: albums(tracks, [])), [0, 1, 2, 3])

        let entries = [entry(0, "One", album: "Long Album (Disc 1)", albumArtist: "Artist"),
                       entry(1, "Two", album: "Long Album (Disc 2)", albumArtist: "Artist", disc: 2)]
        XCTAssertEqual(members(entries.map(item), around: 0, in: albums([], entries)), [0, 1])
    }

    func testSameNameByAnotherArtist() {
        let tracks = ["Alpha", "Beta"].flatMap { artist in
            (1...2).map { makeTrack(title: "\(artist) \($0)", artist: artist, album: "Greatest Hits", number: $0, path: "/m/\(artist)/Greatest Hits/\($0).flac") }
        }
        XCTAssertEqual(members(tracks.map { QueueItem(track: $0) }, around: 0, in: albums(tracks, [])), [0, 1])

        let entries = [entry(0, "One", album: "Greatest Hits", artist: "Alpha", albumArtist: "Alpha"),
                       entry(1, "Two", album: "Greatest Hits", artist: "Alpha", albumArtist: "Alpha"),
                       entry(2, "One", album: "Greatest Hits", artist: "Beta", albumArtist: "Beta")]
        XCTAssertEqual(members(entries.map(item), around: 0, in: albums([], entries)), [0, 1])
    }

    /// Apple Music 只有兩首、其他是本地檔案的完整專輯頁：全部是同一張
    func testACompletedAlbumIsOneAlbum() {
        let titles = ["One", "Two", "Three", "Four"]
        let tracks = titles.enumerated().map {
            makeTrack(title: $1, number: $0 + 1, seconds: 200 + Double($0) * 10, path: "/m/album/\($0 + 1).flac")
        }
        let entries = [entry(0, "Two", album: "Album", number: 2, seconds: 210), entry(1, "Four", album: "Album", number: 4, seconds: 230)]
        let items = [QueueItem(track: tracks[0]), item(entries[0]), QueueItem(track: tracks[2]), item(entries[1])]
        for index in items.indices { XCTAssertEqual(members(items, around: index, in: albums(tracks, entries)), [0, 1, 2, 3]) }
    }

    /// 專輯歌手相同就是同一張，客串的歌手不同沒關係
    func testGuestsDoNotSplitAnAlbum() {
        let entries = [entry(0, "One", album: "Album", artist: "Artist", albumArtist: "Artist"),
                       entry(1, "Two", album: "Album", artist: "Artist & Guest", albumArtist: "Artist")]
        XCTAssertEqual(members(entries.map(item), around: 0, in: albums([], entries)), [0, 1])
        // 不在資料庫裡、又沒有專輯歌手的歌只能看歌手欄位
        let loose = entries.map { QueueItem(id: $0.trackID, title: $0.title, artist: $0.artist, album: $0.album, duration: 200, route: .appleMusic,
                                            local: nil, stream: StreamReference(playlistID: "P", trackID: "gone" + $0.trackID)) }
        XCTAssertEqual(members(loose, around: 0, in: QueueAlbums()), [0, 1])
        XCTAssertEqual(members(loose, around: 1, in: QueueAlbums()), [0, 1])
    }

    func testASongWithoutAnAlbumStandsAlone() {
        let items = (0..<2).map { QueueItem(id: "\($0)", title: "\($0)", artist: "Artist", album: "", duration: 200, route: .appleMusic, local: nil,
                                            stream: StreamReference(playlistID: "P", trackID: "\($0)")) }
        XCTAssertEqual(members(items, around: 1, in: QueueAlbums()), [1])
    }

    /// 一首歌同時算在兩張裡時，看它前後連著的是哪一張
    func testTheNeighboursDecideBetweenTwoAlbums() {
        let ids = [["single", "full"], ["full"], ["full"], ["other"], ["single"]]
        XCTAssertEqual(AlbumLoop.members(around: 0, in: ids), [0, 1, 2])
        XCTAssertEqual(AlbumLoop.members(around: 4, in: ids), [0, 4])
        XCTAssertEqual(AlbumLoop.next(after: 2, in: [0, 1, 2]), 0)
        XCTAssertEqual(AlbumLoop.next(after: 0, in: [0, 4]), 4)
        XCTAssertEqual(AlbumLoop.next(after: 3, in: [3]), 3)
    }
}
