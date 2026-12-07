//
//  TrackMatcher.swift
//  LosslessCompanion
//
//  把 Apple Music 的歌曲對應到本地無損檔案。Music 的腳本介面沒有 ISRC，只能比對文字與長度，
//  所以規則偏保守：版本不同或沒有足夠證據就不配對，寧可退回串流也不要播錯版本。
//

import Foundation

struct LocalMatch: Hashable {
    enum Confidence: Int, Comparable {
        /// 歌手與長度相符，或專輯與長度相符
        case strong
        /// 歌名、歌手、專輯與長度都相符
        case exact
        /// 使用者手動確認
        case manual

        static func < (lhs: Confidence, rhs: Confidence) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    let track: LibraryTrack
    let confidence: Confidence
}

/// 歌名拆成主體與版本標記，例如 "Song (Live) [Remastered]" → Song + {live, remaster}
struct TitleFingerprint: Equatable {
    let core: String
    let versions: Set<String>
    /// 括號裡的完整文字，不含客串歌手。兩首都是 Remix 不代表是同一個 Remix，校閱時用這個分辨
    let details: Set<String>
    /// 古典與歌劇的曲名常帶作品名稱，例如 "Symphony No. 8 in G Major, Op. 88: IV. Allegro ma non troppo"，
    /// 另一邊只寫 "4. Allegro ma non troppo"。這是冒號後面、去掉樂章編號的部分
    let movement: String?
    /// 日文歌名的羅馬拼音，或拉丁字母歌名整理成同樣寫法，兩邊一樣時就是同一個歌名（夏灯篭 與 Natsutourou）
    let romanized: Romanized?

    struct Romanized: Equatable {
        let key: String
        let isJapanese: Bool
    }

    private static let dashSuffixPattern = try! NSRegularExpression(pattern: #"\s[-–—~]\s.+$"#)
    /// 有些檔案把音軌號寫進歌名，例如 "01. 不知反省"
    private static let leadingNumberPattern = try! NSRegularExpression(pattern: #"^\d{1,3}\s*[.．、]\s*"#)
    private static let featurePattern = try! NSRegularExpression(pattern: #"(^|\s)(feat|ft|featuring|with)[\.\s]"#)
    /// 沒有括號的客串歌手，例如 "Suzume feat. Toaka"
    private static let featureSuffixPattern = try! NSRegularExpression(pattern: #"\s(feat|ft|featuring)[\.\s].+$"#)
    /// 「ver」要是獨立的字：「(Overflowing)」「(To Your New Lover)」「(Forever)」只是括號裡剛好有這三個字母，不是另一個版本
    private static let versionPattern = try! NSRegularExpression(pattern: #"((?<![a-z])ver(?![a-z])|(?<![a-z])version|版)"#)
    /// 「(《某某》影集版插曲)」說的是這首歌用在哪裡，不是另一個版本
    private static let annotationPattern = try! NSRegularExpression(pattern: #"《|插曲|主题曲|片尾曲|片头曲|主题歌|挿入歌"#)
    private static let movementNumberPattern = try! NSRegularExpression(pattern: #"^\s*(?:[ivx]{1,5}|\d{1,2})\s*[.．]\s*"#)
    private static let minimumMovementLength = 4
    private static let minimumRomanizedLength = 4

    /// 比對對象都先經過 SearchText.normalize，所以這裡用簡體與片假名
    private static let versionWords: [(tag: String, pattern: NSRegularExpression)] = [
        ("live", #"\blive\b|现场|ライブ|演唱会"#),
        ("acoustic", #"acoustic|不插电|アコースティック"#),
        ("remix", #"\bremix\b|\brmx\b|\bmix\b"#),
        ("instrumental", #"instrumental|\binst\b|off vocal|伴奏|カラオケ|karaoke"#),
        ("remaster", #"remaster"#),
        ("demo", #"\bdemo\b"#),
        ("edit", #"\bedit\b"#),
        ("mono", #"\bmono\b"#),
        // 以前靠「ver」三個字母碰巧擋下來的版本（Cover、Slowed + Reverb），現在要明確列出
        ("cover", #"\bcover(ed)?\b|翻唱"#),
        ("tempo", #"\bslowed\b|\breverb\b|\bsped\b|\bspeed\s?up\b|\bnightcore\b|\blo-?fi\b|\b8d\b"#),
    ].map { ($0.0, try! NSRegularExpression(pattern: $0.1)) }

    private static let cacheLock = NSLock()
    private static var cache = [String: TitleFingerprint]()

    /// 同一個歌名在一次比對裡會用到很多次，拆解又要跑十幾個正規表示式，算過就記下來
    init(title: String) {
        Self.cacheLock.lock()
        let cached = Self.cache[title]
        Self.cacheLock.unlock()
        if let cached {
            self = cached
            return
        }
        self.init(title: title, findsMovement: true)
        Self.cacheLock.lock()
        if Self.cache.count > 60_000 { Self.cache.removeAll() }
        Self.cache[title] = self
        Self.cacheLock.unlock()
    }

    /// 文字裡的版本標記，例如專輯名稱「Dusk Till Dawn (Radio Edit)」裡的 edit
    static func versionTags(in text: String) -> Set<String> {
        let normalized = TrackMatcher.fold(text)
        return Set(versionWords.filter { matches($0.pattern, normalized) }.map(\.tag))
    }

    private init(title: String, findsMovement: Bool) {
        let folded = TrackMatcher.fold(Self.repairedFileName(title))
        let normalized = Self.leadingNumberPattern.stringByReplacingMatches(in: folded, range: NSRange(folded.startIndex..., in: folded), withTemplate: "")
        var versions = Set<String>()
        for word in Self.versionWords where Self.matches(word.pattern, normalized) {
            versions.insert(word.tag)
        }

        var body = normalized
        // 最外層的括號整段拿掉，括號裡還有括號時（例如「(戲劇《某某》插曲)」）也不會剩下半截
        var removable = Self.outerSegments(of: body)
        let range = NSRange(body.startIndex..., in: body)
        for pattern in [Self.dashSuffixPattern, Self.featureSuffixPattern] {
            for match in pattern.matches(in: body, range: range) {
                guard let swiftRange = Range(match.range, in: body) else { continue }
                removable.append(String(body[swiftRange]))
            }
        }
        var details = Set<String>()
        for segment in removable {
            let isFeature = Self.matches(Self.featurePattern, segment.trimmingCharacters(in: Self.segmentEdges))
            if !isFeature, versions.isEmpty, Self.matches(Self.versionPattern, segment), !Self.matches(Self.annotationPattern, segment) {
                // 「Orchestra Ver.」和「Orchestra Version」是同一個版本
                versions.insert("ver:" + Self.compact(segment.replacingOccurrences(of: "version", with: "ver")))
            }
            if !isFeature { details.insert(Self.compact(segment)) }
            body = body.replacingOccurrences(of: segment, with: " ")
        }

        let core = Self.compact(body)
        self.core = core.isEmpty ? Self.compact(normalized) : core
        self.versions = versions
        self.details = details
        self.romanized = Self.romanized(body: core.isEmpty ? normalized : body, core: self.core)

        // 冒號後面是樂章或詠嘆調的名稱；只取最後一段，前面的作品名稱兩邊寫法差很多
        if findsMovement, let colon = normalized.range(of: ": ", options: .backwards) {
            var rest = String(normalized[colon.upperBound...])
            rest = Self.movementNumberPattern.stringByReplacingMatches(in: rest, range: NSRange(rest.startIndex..., in: rest), withTemplate: "")
            let key = TitleFingerprint(title: rest, findsMovement: false).core
            movement = key.count >= Self.minimumMovementLength && key != self.core ? key : nil
        }
        else {
            movement = nil
        }
    }

    // MARK: Romanization

    private static let romanizationLock = NSLock()
    private static var romanizationCache = [String: String]()

    private static func romanized(body: String, core: String) -> Romanized? {
        var hasJapanese = false
        var isLatin = true
        for scalar in core.unicodeScalars {
            switch scalar.value {
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0x4E00...0x9FFF, 0x3400...0x4DBF: hasJapanese = true
            default: break
            }
            if !scalar.isASCII { isLatin = false }
        }
        if hasJapanese {
            let key = romanKey(japaneseReading(of: body))
            return key.count >= minimumRomanizedLength ? Romanized(key: key, isJapanese: true) : nil
        }
        guard isLatin, core.contains(where: \.isLetter) else { return nil }
        let key = romanKey(core)
        return key.count >= minimumRomanizedLength ? Romanized(key: key, isJapanese: false) : nil
    }

    /// 系統的日文斷詞可以給出每個詞的讀音。漢字是中文時讀音沒有意義，但也不會和任何拉丁字母歌名相同
    private static func japaneseReading(of text: String) -> String {
        romanizationLock.lock()
        if let cached = romanizationCache[text] {
            romanizationLock.unlock()
            return cached
        }
        romanizationLock.unlock()

        let string = text as CFString
        var reading = ""
        if let tokenizer = CFStringTokenizerCreate(nil, string, CFRangeMake(0, CFStringGetLength(string)), kCFStringTokenizerUnitWord,
                                                   Locale(identifier: "ja") as CFLocale) {
            while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
                if let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String {
                    reading += latin + " "
                }
            }
        }
        romanizationLock.lock()
        romanizationCache[text] = reading
        romanizationLock.unlock()
        return reading
    }

    private static let sokuonPattern = try! NSRegularExpression(pattern: #"~tsu\s*([a-z])"#)

    /// 長音的寫法很多（tourou、tōrō、toro），促音在系統的讀音裡寫成 "~tsu"，都整理成同一種
    static func romanKey(_ text: String) -> String {
        var key = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        key = sokuonPattern.stringByReplacingMatches(in: key, range: NSRange(key.startIndex..., in: key), withTemplate: "$1$1")
        key = compact(key)
        for (long, short) in [("ou", "o"), ("oo", "o"), ("uu", "u")] { key = key.replacingOccurrences(of: long, with: short) }
        return key
    }

    private static let openers: Set<Character> = ["(", "[", "（", "【", "〔", "<", "《", "「", "『"]
    private static let closers: Set<Character> = [")", "]", "）", "】", "〕", ">", "》", "」", "』"]

    /// 最外層的括號段落，裡面可以再有括號
    private static func outerSegments(of text: String) -> [String] {
        var segments = [String]()
        var depth = 0
        var start: String.Index?
        for index in text.indices {
            let character = text[index]
            if openers.contains(character) {
                if depth == 0 { start = index }
                depth += 1
            }
            else if closers.contains(character), depth > 0 {
                depth -= 1
                if depth == 0, let begin = start { segments.append(String(text[begin...index])) }
            }
        }
        return segments
    }

    /// 沒有標籤的檔案，歌名來自把空白與括號換成連字號的檔名，例如 "Til-We-Die--Feat--Vian-Izak-"
    static func repairedFileName(_ title: String) -> String {
        guard !title.contains(where: \.isWhitespace), title.filter({ $0 == "-" }).count >= 2 else { return title }
        var parts = title.components(separatedBy: "--")
        let main = parts.removeFirst().replacingOccurrences(of: "-", with: " ").trimmingCharacters(in: .whitespaces)
        let rest = parts.joined(separator: " ").replacingOccurrences(of: "-", with: " ").trimmingCharacters(in: .whitespaces)
        guard !main.isEmpty else { return title }
        return rest.isEmpty ? main : "\(main) (\(rest))"
    }

    static func compact(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    private static let segmentEdges = CharacterSet.whitespaces
        .union(.punctuationCharacters).union(.symbols)

    private static func matches(_ pattern: NSRegularExpression, _ text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}

final class TrackMatcher {
    /// 串流與 CD 版本常差一兩秒的靜音；差更多通常是另一個版本
    static let durationTolerance: TimeInterval = 2.5
    /// 歌手與專輯都相同時，長度差多一點也不會是別首歌
    static let sameReleaseTolerance: TimeInterval = 4
    /// 只有專輯可依靠時（例如古典樂歌手是譯名），長度要更接近
    static let albumOnlyTolerance: TimeInterval = 1.5

    private struct Candidate {
        let track: LibraryTrack
        let versions: Set<String>
        /// 單曲的版本有時只寫在專輯名稱裡
        let albumVersions: Set<String>
        let artists: Set<String>
        let album: String
        let isLiveAlbum: Bool
    }

    /// 歌名怎麼對上的。樂章名稱很短又常重複（Allegro、Largo），只有專輯也相同時才算數
    private enum TitleEvidence {
        case full
        case movement
    }

    private var byTitle = [String: [Candidate]]()
    /// 帶作品名稱的曲名，以樂章名稱為索引
    private var byMovement = [String: [Candidate]]()
    private var byJapaneseReading = [String: [Candidate]]()
    private var byLatinSpelling = [String: [Candidate]]()

    private static let suffixPattern = try! NSRegularExpression(pattern: #"\s-\s(single|ep)$"#)
    private static let bracketPattern = try! NSRegularExpression(pattern: #"[(\[（【][^)\]）】]*[)\]）】]"#)
    /// 現場專輯的歌名常常不標 Live，要從專輯名稱判斷
    private static let editionPattern = try! NSRegularExpression(pattern: #"[(\[（【][^)\]）】]*(edition|bonus|deluxe|expanded|anniversary)[^)\]）】]*[)\]）】]"#)
    private static let liveAlbumPattern = try! NSRegularExpression(pattern: #"\blive\b|\bconcert\b|\btour\b|现场|演唱会|ライブ"#)
    private static let camelCasePattern = try! NSRegularExpression(pattern: #"(?<=[a-z])(?=[A-Z])"#)
    private static let artistSeparators = try! NSRegularExpression(pattern: #"\s*(,|、|&|/|／|;|；|×|\||\sx\s|\sand\s|\sfeat\.?\s|\sft\.?\s|\swith\s|和)\s*"#)

    init(tracks: [LibraryTrack]) {
        for track in tracks {
            let fingerprint = TitleFingerprint(title: track.title)
            guard !fingerprint.core.isEmpty else { continue }
            let album = Self.albumKey(track.album)
            let candidate = Candidate(track: track,
                                      versions: fingerprint.versions,
                                      albumVersions: Self.albumVersions(track.album, key: album, title: fingerprint),
                                      artists: Self.artistSet(track.artist).union(Self.artistSet(track.albumArtist ?? "")),
                                      album: album,
                                      isLiveAlbum: Self.isLiveAlbum(track.album))
            byTitle[fingerprint.core, default: []].append(candidate)
            if let movement = fingerprint.movement { byMovement[movement, default: []].append(candidate) }
            if let romanized = fingerprint.romanized {
                if romanized.isJapanese { byJapaneseReading[romanized.key, default: []].append(candidate) }
                else { byLatinSpelling[romanized.key, default: []].append(candidate) }
            }
        }
    }

    /// aliases：已經確定是同一位歌手的其他寫法（例如 André Rieu 與 安德烈・瑞歐），以這首歌的歌手名稱查
    func match(_ entry: MusicPlaylistEntry, aliases: [String: Set<String>] = [:]) -> LocalMatch? {
        let fingerprint = TitleFingerprint(title: entry.title)
        var artists = Self.artistSet(entry.artist).union(Self.artistSet(entry.albumArtist))
        for name in artists { artists.formUnion(aliases[name] ?? []) }
        let album = Self.albumKey(entry.album)
        let isLive = Self.isLiveAlbum(entry.album)
        let albumVersions = Self.albumVersions(entry.album, key: album, title: fingerprint)

        var pools = [(candidates: [Candidate], evidence: TitleEvidence)]()
        if let candidates = byTitle[fingerprint.core] { pools.append((candidates, .full)) }
        if let romanized = fingerprint.romanized,
           let candidates = romanized.isJapanese ? byLatinSpelling[romanized.key] : byJapaneseReading[romanized.key] {
            pools.append((candidates, .full))
        }
        if let movement = fingerprint.movement {
            pools.append(((byTitle[movement] ?? []) + (byMovement[movement] ?? []), .movement))
        }
        if let candidates = byMovement[fingerprint.core] { pools.append((candidates, .movement)) }

        var best: (candidate: Candidate, confidence: LocalMatch.Confidence, difference: TimeInterval)?
        // 兩邊歌名都標了 Live 時，專輯是不是現場專輯就不重要了
        let ignoresAlbumLiveness = fingerprint.versions.contains("live")
        for pool in pools {
            for candidate in pool.candidates where candidate.isLiveAlbum == isLive || ignoresAlbumLiveness {
                let sameAlbum = !album.isEmpty && Self.sameAlbum(album, candidate.album)
                guard candidate.versions == fingerprint.versions
                        || candidate.versions.union(candidate.albumVersions) == fingerprint.versions.union(albumVersions)
                        || Self.differOnlyByLiveTag(candidate.versions, fingerprint.versions, liveAlbums: isLive && candidate.isLiveAlbum && sameAlbum)
                else { continue }
                let sameArtist = Self.overlaps(artists, candidate.artists)

                // Music 沒有回報長度的歌（例如尚未上架的曲目）只能靠文字，歌名、歌手、專輯都要相同
                guard entry.duration > 0 else {
                    if pool.evidence == .full, sameArtist, sameAlbum {
                        if let current = best, !Self.isBetter(candidate, .strong, 0, than: current) { continue }
                        best = (candidate, .strong, 0)
                    }
                    continue
                }
                let difference = abs(candidate.track.duration - entry.duration)
                guard difference <= Self.sameReleaseTolerance else { continue }

                let confidence: LocalMatch.Confidence
                switch pool.evidence {
                case .full:
                    if sameArtist && sameAlbum { confidence = .exact }
                    else if sameArtist && difference <= Self.durationTolerance { confidence = .strong }
                    else if sameAlbum && difference <= Self.albumOnlyTolerance { confidence = .strong }
                    else { continue }
                case .movement:
                    // 同名的專輯很多（Vivaldi: The Four Seasons），樂章名稱又會重複（Allegro），
                    // 這裡要求歌手與專輯都相同；歌手是譯名的留給整張專輯對齊
                    guard sameAlbum, sameArtist, difference <= Self.albumOnlyTolerance else { continue }
                    let number = candidate.track.trackNumber
                    guard number == 0 || entry.trackNumber == 0 || number == entry.trackNumber else { continue }
                    confidence = .strong
                }

                if let current = best {
                    guard Self.isBetter(candidate, confidence, difference, than: current) else { continue }
                }
                best = (candidate, confidence, difference)
            }
            // 完整歌名對得上就不必再看比較寬鬆的對法
            if best != nil { break }
        }
        return best.map { LocalMatch(track: $0.candidate.track, confidence: $0.confidence) }
    }

    /// 歌手是譯名、只有樂章名稱對得上的候選：專輯、曲序與長度都要相同。是否採用由 MatchFallback 決定
    func movementCandidates(for entry: MusicPlaylistEntry, excluding taken: Set<String>) -> (key: String, tracks: [LibraryTrack])? {
        let fingerprint = TitleFingerprint(title: entry.title)
        guard entry.duration > 0, entry.trackNumber > 0 else { return nil }
        var pools = [(key: String, candidates: [Candidate])]()
        if let candidates = byMovement[fingerprint.core] { pools.append((fingerprint.core, candidates)) }
        if let movement = fingerprint.movement {
            pools.append((movement, (byTitle[movement] ?? []) + (byMovement[movement] ?? [])))
        }
        let album = Self.albumKey(entry.album)
        guard !album.isEmpty else { return nil }
        let isLive = Self.isLiveAlbum(entry.album)
        for pool in pools {
            var found = [String: LibraryTrack]()
            for candidate in pool.candidates where candidate.versions == fingerprint.versions && candidate.isLiveAlbum == isLive {
                guard !taken.contains(candidate.track.path), candidate.track.trackNumber == entry.trackNumber,
                      Self.sameAlbum(album, candidate.album),
                      abs(candidate.track.duration - entry.duration) <= Self.albumOnlyTolerance else { continue }
                found[candidate.track.path] = candidate.track
            }
            if !found.isEmpty { return (pool.key, Array(found.values)) }
        }
        return nil
    }

    /// 兩邊是同一張現場專輯時，一邊的歌名有 (Live)、另一邊沒有，說的還是同一場演出
    /// （「Oscar Winning Tears.」與「Oscar Winning Tears. (Live at the Royal Albert Hall)」）。其他版本標記仍然要一樣
    static func differOnlyByLiveTag(_ lhs: Set<String>, _ rhs: Set<String>, liveAlbums: Bool) -> Bool {
        liveAlbums && lhs.subtracting(["live"]) == rhs.subtracting(["live"])
    }

    /// 單曲的專輯名稱就是歌名，上面的版本標記（Radio Edit、Live）說的就是這首歌
    private static func albumVersions(_ album: String, key: String, title: TitleFingerprint) -> Set<String> {
        key == title.core ? TitleFingerprint.versionTags(in: album) : []
    }

    /// 歌名與版本相同的本地檔案，給 MatchResolver 的後備比對用
    func tracks(matching fingerprint: TitleFingerprint) -> [LibraryTrack] {
        (byTitle[fingerprint.core] ?? []).filter { $0.versions == fingerprint.versions }.map(\.track)
    }

    /// 比對前的共同處理：相容字元（例如康熙部首「⼭」）換成一般寫法，再忽略大小寫、繁簡與假名
    static func fold(_ text: String) -> String {
        SearchText.normalize(text.precomposedStringWithCompatibilityMapping)
    }

    private static func isBetter(_ candidate: Candidate, _ confidence: LocalMatch.Confidence, _ difference: TimeInterval,
                                 than current: (candidate: Candidate, confidence: LocalMatch.Confidence, difference: TimeInterval)) -> Bool {
        if confidence != current.confidence { return confidence > current.confidence }
        let lhs = candidate.track.sampleRate * Double(candidate.track.bitsPerSample)
        let rhs = current.candidate.track.sampleRate * Double(current.candidate.track.bitsPerSample)
        if lhs != rhs { return lhs > rhs }
        return difference < current.difference
    }

    /// 每位歌手一個名稱。兩個以上的拉丁字母單字另外加一個不分順序的寫法（開頭是 ~），
    /// 日本歌手的姓名順序兩邊常相反，例如 "TakaseToya" 與 "Toya Takase"
    static func artistSet(_ text: String) -> Set<String> {
        if text.isEmpty { return [] }
        cacheLock.lock()
        let cached = artistCache[text]
        cacheLock.unlock()
        if let cached { return cached }
        let names = parsedArtists(text)
        cacheLock.lock()
        if artistCache.count > 60_000 { artistCache.removeAll() }
        artistCache[text] = names
        cacheLock.unlock()
        return names
    }

    private static let cacheLock = NSLock()
    private static var artistCache = [String: Set<String>]()
    private static var albumCache = [String: String]()

    private static func parsedArtists(_ text: String) -> Set<String> {
        let spaced = camelCasePattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
        let normalized = fold(spaced)
        let range = NSRange(normalized.startIndex..., in: normalized)
        let marked = artistSeparators.stringByReplacingMatches(in: normalized, range: range, withTemplate: "\u{1F}")
        var names = Set<String>()
        for part in marked.components(separatedBy: "\u{1F}") {
            let name = TitleFingerprint.compact(part)
            guard !name.isEmpty else { continue }
            names.insert(name)
            let words = part.split(whereSeparator: \.isWhitespace).map { TitleFingerprint.compact(String($0)) }.filter { !$0.isEmpty }
            if words.count >= 2, words.count <= 4, words.allSatisfy({ $0.count >= 2 && $0.unicodeScalars.allSatisfy(\.isASCII) }) {
                names.insert("~" + words.sorted().joined(separator: "~"))
            }
        }
        return names
    }

    /// 一邊是另一邊的一部分也算相同，例如 "鄧紫棋" 與 "G.E.M. 鄧紫棋"；太短的名字容易誤判
    static func overlaps(_ lhs: Set<String>, _ rhs: Set<String>) -> Bool {
        for left in lhs {
            for right in rhs {
                if left == right { return true }
                let (shorter, longer) = left.count < right.count ? (left, right) : (right, left)
                if shorter.count >= 2, longer.contains(shorter) { return true }
            }
        }
        return false
    }

    static func isLiveAlbum(_ text: String) -> Bool {
        var normalized = fold(text)
        // 「AM (Live EP Bonus Edition)」是錄音室專輯附贈現場曲目，不是現場專輯
        normalized = editionPattern.stringByReplacingMatches(in: normalized, range: NSRange(normalized.startIndex..., in: normalized), withTemplate: " ")
        return liveAlbumPattern.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)) != nil
    }

    static func albumKey(_ text: String) -> String {
        if text.isEmpty { return "" }
        cacheLock.lock()
        let cached = albumCache[text]
        cacheLock.unlock()
        if let cached { return cached }
        var key = fold(text)
        key = suffixPattern.stringByReplacingMatches(in: key, range: NSRange(key.startIndex..., in: key), withTemplate: "")
        key = bracketPattern.stringByReplacingMatches(in: key, range: NSRange(key.startIndex..., in: key), withTemplate: "")
        key = TitleFingerprint.compact(key)
        cacheLock.lock()
        if albumCache.count > 60_000 { albumCache.removeAll() }
        albumCache[text] = key
        cacheLock.unlock()
        return key
    }

    static func sameAlbum(_ lhs: String, _ rhs: String) -> Bool {
        guard !rhs.isEmpty else { return false }
        return lhs == rhs || (min(lhs.count, rhs.count) >= 4 && (lhs.contains(rhs) || rhs.contains(lhs)))
    }
}
