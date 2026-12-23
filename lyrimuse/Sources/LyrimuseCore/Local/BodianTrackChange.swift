import Foundation

/// 波点音乐此刻是不是正在换歌。它换歌时先向系统报「没在放」、换上新歌,等新歌出了声才又报在放,中间零点几秒到几秒;
/// 系统会话里这一段跟真暂停一模一样,分得开的只有它自己的运行日志:换歌写一行 `play: name: …, id: <曲目 id>`,跟那一下「没在放」同时到,
/// 按暂停没有这一行。在换歌时这一份快照照旧算在放、位置停住(`MediaControlSnapshot.changingTrack`)。
///
/// 日志里认七种行:
/// - `play: name:`:换到这一首。原先在放(或者正换着)才算换歌;冷启动时它也写这一行、却不出声,停着时点别的歌同样不算;
/// - `mpv playing event=true / false`:内核开始放、停下。自然放完时先停、`stopNearChange` 秒内才写换歌行;换歌行之后的停(紧跟着的、出声前跳的那一下)不作数;
/// - `mpv completed event=true`:这一首自然放完了,跟那一下停同时到。`endGap` 秒内没有换歌行就是放完停住;
/// - `togglePlay current playing=true`、`isPlaying===true=`:在放时按了暂停(它自己的键、系统的播放暂停键;系统的暂停键)。加载途中按暂停
///   写的是 false,它照样接着放;
/// - `_playSongInPlayer failed return!!! … id:<曲目 id>`:这一首放不出来(收费的弹了浮层)。连着切歌时跳过的那几首也写,认 id;
/// - `initLogger init finish`:它重新启动了。
///
/// 日志里有登录令牌:只认上面几种行,原文不留、不打。见 02 章决策 392。
public enum BodianTrackChange {
    /// 换歌行之后最多算这么久:加载慢的实测 6～8 秒才出声。真按了暂停、放不出来、重新启动都有自己的日志行,当场就不算,不靠它收尾。
    public static let loadLimit: TimeInterval = 10
    /// 自然放完那一下停到换歌行最多隔这么久。
    static let stopNearChange: TimeInterval = 0.2
    /// 自然放完到换歌行最多等这么久。实测 52～124 毫秒。
    static let endGap: TimeInterval = 0.5
    /// 只看日志末尾这么多:一首歌写 8～30 KB,要看得到上一首的开播。
    static let tailBytes = 128 << 10

    public static var logDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/\(BodianPlayhead.bundleID)/bdlog", isDirectory: true)
    }

    /// 日志末尾这一段说它正在换歌。纯函数,selftest 覆盖。
    public static func isChanging(log: Data, now: Date) -> Bool {
        let formatter = Self.formatter()
        /// 最后一处 `marker` 那一行离现在不到 `limit` 秒。
        func recent(_ marker: String, _ limit: TimeInterval) -> Bool {
            guard let last = log.range(of: Data(marker.utf8), options: .backwards) else { return false }
            let lineStart = log[..<last.lowerBound].lastIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? log.startIndex
            return time(log[lineStart...], formatter).map { (-1..<limit).contains(now.timeIntervalSince($0)) } ?? false
        }
        let changed = recent("] play: name: ", loadLimit), justEnded = recent("] mpv completed event=true", endGap)
        guard changed || justEnded else { return false }

        var playing = false
        var stoppedAt: Date?
        var change: Substring?
        var ended = false
        for raw in log.split(separator: UInt8(ascii: "\n")) {
            guard let event = event(raw), let at = time(raw, formatter) else { continue }
            switch event {
            case .started:
                playing = true
                ended = false
            case .ended:
                ended = playing || stoppedAt != nil
            case .stopped:
                if playing { stoppedAt = at }
                playing = false
            case .change(let id):
                let wasPlaying = playing || change != nil || stoppedAt.map { at.timeIntervalSince($0) <= stopNearChange } == true
                change = wasPlaying ? id : nil
                playing = false
                stoppedAt = nil
                ended = false
            case .paused:
                change = nil
                playing = false
                stoppedAt = nil
                ended = false
            case .failed(let id):
                if change == id { change = nil }
            case .launched:
                change = nil
                playing = false
                stoppedAt = nil
                ended = false
            }
        }
        return changed && change != nil || justEnded && ended
    }

    enum Event: Equatable {
        case started, stopped, ended, paused, launched
        case change(id: Substring)
        case failed(id: Substring)
    }

    /// 一行日志是哪一种;都不是为 nil。
    static func event(_ line: Data) -> Event? {
        func has(_ text: String) -> Bool { line.range(of: Data(text.utf8)) != nil }
        if has("] mpv playing event=") { return has("event=true") ? .started : .stopped }
        if has("] mpv completed event=true") { return .ended }
        if has("togglePlay current playing=true") || has("isPlaying===true=") { return .paused }
        if has("] play: name: ") {
            return playLine(line).map { .change(id: $0.id) }
        }
        if has("_playSongInPlayer failed return!!!") {
            guard let text = String(data: line, encoding: .utf8), let at = text.range(of: ", id:") else { return nil }
            return .failed(id: text[at.upperBound...].prefix(while: \.isNumber))
        }
        return has("initLogger init finish") ? .launched : nil
    }

    /// 换歌行 `play: name: <列表>, index: <序号>, total: <总数>, name: <歌名>, id: <曲目 id>, fsig: …` 里的曲目 id 和歌名;不是这个样子为 nil。
    private static func playLine(_ line: Data) -> (id: Substring, title: Substring)? {
        guard let text = String(data: line, encoding: .utf8), let idAt = text.range(of: ", id: ", options: .backwards),
              let total = text.range(of: ", total: "),
              let nameAt = text.range(of: ", name: ", range: total.upperBound..<text.endIndex),
              nameAt.upperBound <= idAt.lowerBound else { return nil }
        let id = text[idAt.upperBound...].prefix(while: \.isNumber)
        return id.isEmpty ? nil : (id, text[nameAt.upperBound..<idAt.lowerBound])
    }

    /// 日志末尾这一段里最后换到的那首。纯函数,selftest 覆盖。
    public static func lastPlayed(log: Data) -> (id: Int64, title: String)? {
        guard let last = log.range(of: Data("] play: name: ".utf8), options: .backwards) else { return nil }
        let start = log[..<last.lowerBound].lastIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? log.startIndex
        let end = log[last.upperBound...].firstIndex(of: UInt8(ascii: "\n")) ?? log.endIndex
        return playLine(log[start..<end]).flatMap { played in Int64(played.id).map { ($0, String(played.title)) } }
    }

    /// 它最后换到的那首,换歌那一刻就写进日志(历史库要晚零点几秒到几秒)。读不到日志、末尾 `lastPlayedTailBytes` 里没有为 nil。会读盘,别在主线程调。
    public static func lastPlayed(directory: URL = logDirectory) -> (id: Int64, title: String)? {
        tail(logs(directory), bytes: lastPlayedTailBytes).flatMap(lastPlayed(log:))
    }

    /// 同一首歌暂停着、单曲循环着也一直写日志,往回看得比 `tailBytes` 远。
    static let lastPlayedTailBytes = 2 << 20

    /// 它的运行日志,最近写过的在前。
    private static func logs(_ directory: URL) -> [(url: URL, modified: Date)] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("log_") && $0.pathExtension == "log" }
            .compactMap { url in (try? url.resourceValues(forKeys: keys))?.contentModificationDate.map { (url, $0) } }
            .sorted { $0.1 > $1.1 }
    }

    /// 日志末尾 `bytes` 这么多。它写满 10 MB 换一份新的,新的不够长时前面接上一份的末尾。
    private static func tail(_ logs: [(url: URL, modified: Date)], bytes: Int) -> Data? {
        guard let latest = logs.first, let recent = tail(latest.url, bytes: bytes) else { return nil }
        guard recent.count < bytes, logs.count > 1, let before = tail(logs[1].url, bytes: bytes - recent.count) else { return recent }
        return before + Data("\n".utf8) + recent
    }

    private static func tail(_ url: URL, bytes: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        try? handle.seek(toOffset: size > UInt64(bytes) ? size - UInt64(bytes) : 0)
        return try? handle.readToEnd()
    }

    private static func formatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }

    /// 行首的本地时刻,到毫秒。
    private static func time(_ line: Data, _ formatter: DateFormatter) -> Date? {
        String(data: line.prefix(23), encoding: .utf8).flatMap(formatter.date(from:))
    }

    /// 读它的日志判此刻是不是在换歌。日志 `loadLimit` 秒没动过就不读。会读盘,别在主线程调。
    public static func isChanging(now: Date, directory: URL = logDirectory) -> Bool {
        let logs = logs(directory)
        guard let latest = logs.first, now.timeIntervalSince(latest.modified) < loadLimit,
              let log = tail(logs, bytes: tailBytes) else { return false }
        return isChanging(log: log, now: now)
    }

    /// 波点没在放、或者报在放却没出声的那一份,日志说它在换歌就换成「还在放、位置停住」的副本;别的原样交回。
    /// 换歌途中隔 `BodianPlayhead.waitingRecheckSecs` 再读一次:放不出来、加载过了头时要及时落回没在放。会读盘,别在主线程调。
    public static func applied(to snapshot: MediaControlSnapshot, now: Date, directory: URL = logDirectory) -> MediaControlSnapshot {
        guard snapshot.bundleIdentifier == BodianPlayhead.bundleID, snapshot.playing != true, isChanging(now: now, directory: directory) else { return snapshot }
        var out = snapshot.changingTrack()
        let recheck = now.addingTimeInterval(BodianPlayhead.waitingRecheckSecs)
        out.republishDueBy = min(snapshot.republishDueBy ?? recheck, recheck)
        return out
    }
}
