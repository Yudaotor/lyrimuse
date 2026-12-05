import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// Serato DJ 开播那一刻的两个读数,`SeratoPlayerInfo` 拿它们定位置:
/// - **起播点**:载上台时播放头停在节拍网格的第一个标记(分析出的第一拍),不在 0,开头的静音和第一拍之前的声音都跳过。
///   本地文件的网格只存在音频文件自己的标签里(ID3 的 GEOB 帧 `Serato Tempo Map`,旧版写 `Serato BeatGrid`),`master.sqlite` 里没有。
///   只读 MP3 开头的 ID3 标签和 WAV / AIFF 里的 ID3 块;FLAC、M4A 等不读,起播点按 0。Apple Music 流媒体曲目的网格在
///   `_Serato_/Metadata/AppleMusic/<目录 id>.xml` 的 `<TempoMap>`(同一格式,base64),曲目换下台时才写(`streamGridStart`)。
/// - **按播放的时刻**:它的运行日志(glog)里按播放那一下记一行 `CSongWriterManager::WriteSongInfoMetadata()`,时刻到微秒;
///   库里曲目的 `time_modified` 只到整秒,有时紧接着下一秒再写一次,放着时还每约 5 秒改写一次。日志按 glog 的缓冲落盘,
///   可能晚几十秒才读得到。流媒体曲目(`streaming://…`)的写法不同,见 `streamPressTime`。
/// 见 02 章决策 301、310。
public enum SeratoTrackStart {
    // MARK: 起播点

    /// 起播点超过这么多秒不用:没有对照过这么长的前奏,宁可按 0。
    public static let maxLoadPoint: Double = 30

    /// 偏好里开了「载入时从第一个 cue 点放」(`play_from_first_cue_point_on_load`)或关了「从头放」(`play_from_start_on_load`)
    /// 时播放头停在哪没核过,按 0。两项没写进偏好(默认)时按网格起点。纯函数,selftest 覆盖。
    public static func loadsToGridStart(playFromFirstCue: Bool?, playFromStart: Bool?) -> Bool {
        playFromFirstCue != true && playFromStart != false
    }

    /// 本机 Serato 的偏好。偏好文件里的键带 `playback_` 前缀(`playback_play_from_start_on_load`),遥控 ACI 里的名字不带,两种都认。
    public static func loadsToGridStartNow() -> Bool {
        func flag(_ key: String) -> Bool? {
            let value = CFPreferencesCopyAppValue(key as CFString, PlaybackPlayer.seratoDJ.bundleIdentifier as CFString)
            if let number = value as? NSNumber { return number.boolValue }
            if let text = value as? String { return ["1", "true", "yes"].contains(text.lowercased()) }
            return nil
        }
        return loadsToGridStart(playFromFirstCue: flag("playback_play_from_first_cue_point_on_load") ?? flag("play_from_first_cue_point_on_load"),
                                playFromStart: flag("playback_play_from_start_on_load") ?? flag("play_from_start_on_load"))
    }

    /// 起播点能不能用:有限、大于 0、不超过 `maxLoadPoint`、不超过时长的一半。纯函数,selftest 覆盖。
    public static func usableLoadPoint(_ seconds: Double?, duration: Double?) -> Double? {
        guard let seconds, seconds.isFinite, seconds > 0, seconds <= maxLoadPoint else { return nil }
        if let duration, duration > 0, seconds > duration / 2 { return nil }
        return seconds
    }

    /// `Serato Tempo Map` 的内容 → 第一个标记的秒数:版本字节 2、第 2～3 字节是标记数(大端)、第 4 字节起是第一个标记的
    /// 位置(大端 64 位浮点)。不是这个格式、没有标记为 nil。纯函数,selftest 覆盖。
    public static func tempoMapStart(_ data: [UInt8]) -> Double? {
        guard data.count >= 12, data[0] == 2, (Int(data[2]) << 8 | Int(data[3])) >= 1 else { return nil }
        let bits = data[4..<12].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let value = Double(bitPattern: bits)
        return value.isFinite ? value : nil
    }

    /// `Serato BeatGrid` 的内容 → 第一个标记的秒数:头 `01 00`、标记数(大端 32 位)、第 6 字节起是第一个标记的位置(大端 32 位浮点)。
    /// 同 Holzhaus/serato-tags 的 beatgrid 格式说明。纯函数,selftest 覆盖。
    public static func beatGridStart(_ data: [UInt8]) -> Double? {
        guard data.count >= 10, data[0] == 1, data[1] == 0,
              data[2..<6].reduce(UInt32(0), { $0 << 8 | UInt32($1) }) >= 1 else { return nil }
        let value = Double(Float(bitPattern: data[6..<10].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }))
        return value.isFinite ? value : nil
    }

    /// 一个 ID3v2 标签(头 10 字节 + 标签区)里 Serato 网格的起点:先认 `Serato Tempo Map`,没有再认 `Serato BeatGrid`。
    /// 纯函数,selftest 覆盖。
    public static func gridStart(id3Tag tag: [UInt8]) -> Double? {
        guard tag.count >= 10, let length = LocalAudioFileArtwork.id3TagLength(Array(tag[0..<10])),
              tag.count >= 10 + length else { return nil }
        let version = tag[3], flags = tag[5]
        guard version == 3 || version == 4 else { return nil }
        var body = Array(tag[10..<(10 + length)])
        if version == 3, flags & 0x80 != 0 { body = LocalAudioFileArtwork.resynchronized(body[...]) }
        func read(_ pos: Int, _ count: Int) -> [UInt8]? {
            pos >= 0 && count >= 0 && pos + count <= body.count ? Array(body[pos..<(pos + count)]) : nil
        }
        var pos = 0
        if flags & 0x40 != 0 {
            guard let size = read(0, 4) else { return nil }
            pos = version == 4 ? size.reduce(0) { $0 << 7 | Int($1 & 0x7F) } : size.reduce(0) { $0 << 8 | Int($1) } + 4
        }
        var tempoMap: Double?, beatGrid: Double?
        while pos + 10 <= body.count, let head = read(pos, 10), head[0] != 0 {
            let size = version == 4 ? LocalAudioFileArtwork.v24FrameSize(head, at: pos, length: body.count, read: read)
                : head[4..<8].reduce(0) { $0 << 8 | Int($1) }
            let start = pos + 10
            guard size >= 0, start + size <= body.count else { break }
            pos = start + size
            guard head[0..<4].elementsEqual(Array("GEOB".utf8)), head[9] & (version == 4 ? 0x4F : 0xE0) == 0,
                  let frame = read(start, size), let object = geobObject(frame) else { continue }
            switch object.description {
            case "Serato Tempo Map": tempoMap = tempoMap ?? tempoMapStart(object.data)
            case "Serato BeatGrid": beatGrid = beatGrid ?? beatGridStart(object.data)
            default: break
            }
        }
        return tempoMap ?? beatGrid
    }

    /// GEOB 帧:编码 1 字节、MIME(以 0 结尾)、文件名、描述(按编码以 0 或 00 00 结尾)、数据。
    static func geobObject(_ frame: [UInt8]) -> (description: String, data: [UInt8])? {
        guard let encoding = frame.first, let mimeEnd = frame[1...].firstIndex(of: 0) else { return nil }
        let wide = encoding == 1 || encoding == 2
        func terminated(from start: Int) -> (text: ArraySlice<UInt8>, next: Int)? {
            if wide {
                var i = start
                while i + 1 < frame.count, !(frame[i] == 0 && frame[i + 1] == 0) { i += 2 }
                return i + 1 < frame.count ? (frame[start..<i], i + 2) : nil
            }
            guard start <= frame.count, let end = frame[start...].firstIndex(of: 0) else { return nil }
            return (frame[start..<end], end + 1)
        }
        guard let name = terminated(from: mimeEnd + 1), let description = terminated(from: name.next) else { return nil }
        let text = switch encoding {
        case 1: String(bytes: description.text, encoding: .utf16) ?? ""
        case 2: String(bytes: description.text, encoding: .utf16BigEndian) ?? ""
        default: String(decoding: description.text, as: UTF8.self)
        }
        return (text, Array(frame[min(description.next, frame.count)...]))
    }

    /// 文件里的 ID3 标签:MP3 等开头就是 `ID3` 的读开头那个;WAV(`RIFF`,块长小端)、AIFF(`FORM`,块长大端)读 `id3 ` / `ID3 ` 块。
    /// 标签区超过 `LocalAudioFileArtwork.maxBytes` 的不读。
    static func id3Tag(path: String) -> [UInt8]? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        func read(_ offset: UInt64, _ count: Int) -> [UInt8]? {
            guard count >= 0, (try? handle.seek(toOffset: offset)) != nil,
                  let data = try? handle.read(upToCount: count), data.count == count else { return nil }
            return [UInt8](data)
        }
        guard let head = read(0, 12) else { return nil }
        if let length = LocalAudioFileArtwork.id3TagLength(Array(head[0..<10])) {
            guard length <= LocalAudioFileArtwork.maxBytes else { return nil }
            return read(0, 10 + length)
        }
        let riff = head[0..<4].elementsEqual(Array("RIFF".utf8)), form = head[0..<4].elementsEqual(Array("FORM".utf8))
        guard riff || form, let size = try? handle.seekToEnd() else { return nil }
        var offset: UInt64 = 12
        var chunks = 0
        while offset + 8 <= size, chunks < 256, let chunk = read(offset, 8) {
            chunks += 1
            let id = String(decoding: chunk[0..<4], as: UTF8.self)
            let length = riff ? chunk[4..<8].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                : chunk[4..<8].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            if id == "id3 " || id == "ID3 " {
                guard length <= UInt64(LocalAudioFileArtwork.maxBytes) else { return nil }
                return read(offset + 8, Int(length))
            }
            offset += 8 + length + (length & 1)
        }
        return nil
    }

    private static let gridCache = OSAllocatedUnfairLock<[String: (stamp: [Int64], start: Double?)]>(initialState: [:])

    /// 文件标签里的网格起点(秒);没有、读不出为 nil。读的前后文件变了(Serato 正在往里写标签)也为 nil,`stable` 置 false,下一拍再读。
    /// 同一个文件(大小、修改时刻不变)只解析一次。会读盘,别在主线程调。
    public static func gridStart(path: String) -> (start: Double?, stable: Bool) {
        cachedGridStart(path: path) { id3Tag(path: $0).flatMap { gridStart(id3Tag: $0) } }
    }

    /// 它存流媒体曲目分析结果的目录(Apple Music 那一家)。
    public static var appleMusicMetadataDirectory: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/_Serato_/Metadata/AppleMusic").path
    }

    /// 流媒体曲目分析结果(`<SSLMetadata>` 那份 xml)里的网格起点:`<TempoMap>` 的 base64 解开后按 `tempoMapStart` 读。
    /// 没有这一项、解不开为 nil。纯函数,selftest 覆盖。
    public static func tempoMapStart(metadataXML text: String) -> Double? {
        guard let open = text.range(of: "<TempoMap>"),
              let close = text.range(of: "</TempoMap>", range: open.upperBound..<text.endIndex),
              let data = Data(base64Encoded: String(text[open.upperBound..<close.lowerBound]), options: .ignoreUnknownCharacters)
        else { return nil }
        return tempoMapStart([UInt8](data))
    }

    /// Apple Music 流媒体曲目的网格起点:读 `<目录 id>.xml`。这份只在曲目换下台时写,第一次载入、同一台上重新载入
    /// (中间没换过别的)时还没有,为 nil;读的前后文件变了同 `gridStart(path:)`。会读盘,别在主线程调。见 02 章决策 311。
    public static func streamGridStart(appleMusicID: Int64, directory: String = appleMusicMetadataDirectory)
        -> (start: Double?, stable: Bool) {
        cachedGridStart(path: (directory as NSString).appendingPathComponent("\(appleMusicID).xml")) { path in
            (try? String(contentsOfFile: path, encoding: .utf8)).flatMap { tempoMapStart(metadataXML: $0) }
        }
    }

    private static func cachedGridStart(path: String, parse: (String) -> Double?) -> (start: Double?, stable: Bool) {
        func stamp() -> [Int64]? {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            return [Int64(info.st_size), Int64(info.st_mtimespec.tv_sec), Int64(info.st_mtimespec.tv_nsec), Int64(info.st_ino)]
        }
        guard let before = stamp() else { return (nil, true) }
        if let hit = gridCache.withLock({ $0[path] }), hit.stamp == before { return (hit.start, true) }
        let start = parse(path)
        guard stamp() == before else { return (nil, false) }
        gridCache.withLock { cache in
            if cache.count >= 8 { cache.removeAll() }
            cache[path] = (before, start)
        }
        return (start, true)
    }

    // MARK: 按播放的时刻

    /// 它的运行日志目录。
    public static var logDirectory: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/_Serato_/Logs").path
    }

    /// glog 指向当前那份日志的链接:只指向最后启动的那个 Serato(Lite、Pro 能同时开,各写各的)。
    public static var logPath: String { logDirectory + "/DJ.INFO" }

    /// 在跑的几个 Serato 各自的日志:目录里 `<启动时刻>.<pid>.log`,每个在跑的 pid 取启动时刻最晚的那份(pid 会被重用);
    /// 一份都对不上时用 `DJ.INFO`。纯函数,selftest 覆盖。
    public static func liveLogNames(_ names: [String], pids: [Int32]) -> [String] {
        let picked = pids.compactMap { pid in names.filter { $0.hasSuffix(".\(pid).log") }.max() }
        return picked.isEmpty ? ["DJ.INFO"] : Array(Set(picked)).sorted()
    }

    /// 在跑的几个 Serato 各自的日志路径(`liveLogNames`)。会读目录,别在主线程调。
    public static func liveLogPaths(pids: [Int32], directory: String = SeratoTrackStart.logDirectory) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        return liveLogNames(names, pids: pids).map { directory + "/" + $0 }
    }

    /// 日志只读末尾这么多字节。
    static let logTailBytes = 256 << 10

    static let metadataWriteMarker = "] [Library] CSongWriterManager::WriteSongInfoMetadata(), Writing metadata for "

    /// 一行日志 → 写元数据的曲目和时刻:本地文件(`file://…`)交绝对路径,流媒体曲目(`streaming://<服务>/<id>`)原样交。
    /// 行首是 glog 的 `IYYYYMMDD HH:MM:SS.UUUUUU`(本地时间)。不是这一类行为 nil。纯函数,selftest 覆盖。
    public static func metadataWrite(line: Substring, timeZone: TimeZone = .current) -> (path: String, at: Date)? {
        guard line.hasPrefix("I"), let marker = line.range(of: metadataWriteMarker) else { return nil }
        let target = String(line[marker.upperBound...]).trimmingCharacters(in: .newlines)
        let path: String
        if target.hasPrefix("file://") {
            let relative = target.dropFirst("file://".count).drop { $0 == "/" }
            guard !relative.isEmpty else { return nil }
            path = "/" + relative
        } else if SeratoStreaming.track(target) != nil {
            path = target
        } else {
            return nil
        }
        let digits = Array(line.utf8.prefix(25))
        guard digits.count == 25 else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for byte in digits[range] {
                guard (0x30...0x39).contains(byte) else { return nil }
                value = value * 10 + Int(byte - 0x30)
            }
            return value
        }
        guard digits[9] == 0x20, digits[12] == 0x3A, digits[15] == 0x3A, digits[18] == 0x2E,
              let year = number(1..<5), let month = number(5..<7), let day = number(7..<9), let hour = number(10..<12),
              let minute = number(13..<15), let second = number(16..<18), let micros = number(19..<25) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let base = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute,
                                                            second: second)) else { return nil }
        return (path, base.addingTimeInterval(TimeInterval(micros) / 1_000_000))
    }

    private static let logCache = OSAllocatedUnfairLock<[String: (stamp: [Int64], writes: [(path: String, at: Date)])]>(initialState: [:])

    /// 几份日志末尾里所有写元数据的行,按时刻排。读不到的那份算空。会读盘,别在主线程调。
    public static func metadataWrites(logPaths: [String]) -> [(path: String, at: Date)] {
        logPaths.flatMap { metadataWrites(logPath: $0) }.sorted { $0.at < $1.at }
    }

    /// 日志末尾里所有写元数据的行(按日志顺序)。日志大小、修改时刻没变时用上一次的结果。读不到为空。会读盘,别在主线程调。
    public static func metadataWrites(logPath: String = SeratoTrackStart.logPath) -> [(path: String, at: Date)] {
        var info = stat()
        guard stat(logPath, &info) == 0 else { return [] }
        let stamp = [Int64(info.st_size), Int64(info.st_mtimespec.tv_sec), Int64(info.st_mtimespec.tv_nsec), Int64(info.st_ino)]
        if let hit = logCache.withLock({ $0[logPath] }), hit.stamp == stamp { return hit.writes }
        guard let handle = FileHandle(forReadingAtPath: logPath) else { return [] }
        defer { try? handle.close() }
        let size = UInt64(max(0, info.st_size))
        let from = size > UInt64(logTailBytes) ? size - UInt64(logTailBytes) : 0
        guard (try? handle.seek(toOffset: from)) != nil, let data = try? handle.readToEnd() else { return [] }
        var lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true)
        if from > 0, !lines.isEmpty { lines.removeFirst() }
        let writes = lines.compactMap { metadataWrite(line: $0) }
        logCache.withLock { cache in
            if cache.count >= 4 { cache.removeAll() }
            cache[logPath] = (stamp, writes)
        }
        return writes
    }

    /// 看到开播之后这么久以内,日志里出现按播放那一行就改用它;过了就不再改。要盖住 glog 的缓冲(默认攒 30 秒,
    /// 到点之后的下一行才落盘,它每 30 秒记一次渲染统计)。
    public static let pressLogWindow: TimeInterval = 75

    /// 日志里按播放那一行比 Serato 真正离开 cue 点晚,晚多少随机器负载变;用上那一行时开播时刻往前挪这么多,
    /// 只取各次实测都够减的那一截(不超过实测最小的那次):多减了歌词会早于出声。见 02 章决策 301。
    public static let pressLogLag: TimeInterval = 0.1

    /// 这一条按播放的时刻:日志里这个文件写元数据的行,落在加载之后、第一次读到开播之前、不晚于开播时读到的曲目改写时刻那一秒;
    /// 几行都对得上取最晚的。下限:
    /// - 看到了翻转(`lastSeenUnplayed` 非 nil):不早于前一次读 1 秒。不看曲目改写时刻的下限:Serato 放着时每约 5 秒改写一次
    ///   `time_modified`,第一次读到开播时它可能已是周期改写那一秒,按播放那一行比它早好几秒。
    /// - 没看到翻转:跟曲目改写时刻同一秒或早一秒(库里那次写跟这一行同一刻,有时下一秒再写一次)。没有前一次读当下限,
    ///   放宽了会认成加载后分析完的那次写元数据。
    /// 没有对得上的为 nil。纯函数,selftest 覆盖。见 02 章决策 301。
    public static func pressTime(writes: [(path: String, at: Date)], path: String, loadTime: Int64, lastSeenUnplayed: Date?,
                                 firstSeenPlayed: Date, modifiedAtPlay: Int64?) -> Date? {
        guard let modifiedAtPlay else { return nil }
        let load = Date(timeIntervalSince1970: TimeInterval(loadTime))
        let earliest = lastSeenUnplayed?.addingTimeInterval(-1) ?? Date(timeIntervalSince1970: TimeInterval(modifiedAtPlay - 1))
        let latest = Date(timeIntervalSince1970: TimeInterval(modifiedAtPlay + 1))
        return writes.filter { write in
            write.path == path && write.at >= load && write.at <= firstSeenPlayed && write.at >= earliest && write.at < latest
        }.map(\.at).max()
    }

    // MARK: 流媒体曲目按播放的时刻

    /// 流媒体曲目同一首写元数据的行:音频下完连写两行(相隔不到 1 毫秒);分析完一行(载入时没分析过的才有);按播放一行。
    /// 分析可能在按播放之前完成,也可能在之后;曲目的 `time_modified` 记的是后写的那一行那一秒(或再晚一秒),不周期改写。
    /// 两行隔得比这还近算下完那一对。
    public static let streamPairGap: TimeInterval = 0.01

    /// 按播放那一行最多比开播时读到的曲目改写时刻早这么多秒。
    public static let streamPressLead: TimeInterval = 15

    /// 流媒体曲目按播放那一行比 Serato 离开 cue 点晚几十毫秒,用上它时不往前挪。见 02 章决策 310。
    public static let streamPressLogLag: TimeInterval = 0

    /// 流媒体曲目这一条按播放的时刻:这首写元数据的行里去掉下完那一对,落在加载之后、第一次读到开播之前、
    /// 曲目改写时刻往前 `streamPressLead` 到那一秒之内。
    /// - 看到了翻转(`lastSeenUnplayed` 非 nil):不早于前一次读 1 秒,取最早的(之后那行是按播放后才分析完的那次)。
    /// - 没看到翻转:取最晚的。分不出另一行是按播放之前还是之后分析完的,取最早的会认成分析那行、早出整段等待;
    ///   取最晚的最多晚到分析写完那一刻,歌词不会早于出声。
    /// 没有对得上的为 nil。纯函数,selftest 覆盖。见 02 章决策 310。
    public static func streamPressTime(writes: [(path: String, at: Date)], stream: String, loadTime: Int64,
                                       lastSeenUnplayed: Date?, firstSeenPlayed: Date, modifiedAtPlay: Int64?) -> Date? {
        guard let modifiedAtPlay else { return nil }
        let load = Date(timeIntervalSince1970: TimeInterval(loadTime))
        let lines = writes.filter { $0.path == stream && $0.at >= load }.map(\.at).sorted()
        var earliest = Date(timeIntervalSince1970: TimeInterval(modifiedAtPlay) - streamPressLead)
        if let lastSeenUnplayed { earliest = max(earliest, lastSeenUnplayed.addingTimeInterval(-1)) }
        let latest = Date(timeIntervalSince1970: TimeInterval(modifiedAtPlay + 1))
        let picked = lines.indices.filter { i in
            let at = lines[i]
            let paired = (i > 0 && at.timeIntervalSince(lines[i - 1]) < streamPairGap)
                || (i + 1 < lines.count && lines[i + 1].timeIntervalSince(at) < streamPairGap)
            return !paired && at >= earliest && at < latest && at <= firstSeenPlayed
        }.map { lines[$0] }
        return lastSeenUnplayed == nil ? picked.last : picked.first
    }
}
