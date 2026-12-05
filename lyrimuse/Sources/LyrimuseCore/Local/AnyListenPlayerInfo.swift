import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// any-listen 自己存下的状态,只读:设置在 `AnyListenDatas/config.json`(`setting` 里的播放顺序、音量、静音、速度),播放队列、列表和
/// 「我喜欢」在 `anylisten.data.db`(SQLite,WAL)。它没有脚本接口、不让系统开着在放的本机文件,模式、音量、喜欢、正在放的本机文件都从
/// 这两处读;写入按它网页界面上的键(`AnyListenControls`)。引擎读同一份库(`lyrimuse-engine/anylistenqueue.go`)。见 02 章决策 327。
///
/// - 队列 `play_list_music_info` 按 `position` 排;`metadata` 表 `play_info` 的 `index` 是正在放的那一条的下标,换歌后约 0.5 秒写盘,只当提示。
/// - 队列行存的是加进队列那一刻的歌名歌手:本机文件没解析过时是文件名、歌手空,它开播时解析标签写回列表(`my_list_music_info`),
///   不写回队列。所以认当前这首时队列行和它所在列表那一行(同 `id`、`list_id`)的歌名歌手都比。
/// - 「喜欢」= 那一首的 `id` 在 `list_id = 'love'` 的列表里。
public enum AnyListenPlayerInfo {
    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "anylisten")
    public static let bundleID = PlaybackPlayer.anyListen.bundleIdentifier

    public static var dataDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/any-listen/AnyListenDatas")
    }
    public static var configURL: URL { dataDirectory.appendingPathComponent("config.json") }
    public static var databasePath: String { dataDirectory.appendingPathComponent("anylisten.data.db").path }

    // MARK: 设置

    /// config.json 里用得上的几项。读不到的项为 nil(静音读不到按没静音)。
    public struct Settings: Equatable, Sendable {
        public var mode: MusicPlaybackController.MusicPlaybackMode?
        /// 0~100。
        public var volume: Int?
        public var muted: Bool
        public var rate: Double?

        public init(mode: MusicPlaybackController.MusicPlaybackMode?, volume: Int?, muted: Bool, rate: Double?) {
            self.mode = mode
            self.volume = volume
            self.muted = muted
            self.rate = rate
        }

        /// 界面上显示的音量:静音时 0。
        public var effectiveVolume: Int? { muted ? 0 : volume }
    }

    /// 播放顺序那颗键能切的档:五档里除了「禁用歌曲切换」都对得上。
    public static let modeOptions: MusicPlaybackController.PlaybackModeOptions = .all

    /// `player.togglePlayMethod` → 播放模式。「禁用歌曲切换」(none,放完这首就停)没有对口的档,按不随机、不循环的列表算。纯函数,selftest 覆盖。
    public static func mode(playMethod: String) -> MusicPlaybackController.MusicPlaybackMode? {
        switch playMethod {
        case "listLoop": return .repeatAll
        case "random": return .shuffle
        case "list", "none": return .list
        case "singleLoop": return .repeatOne
        default: return nil
        }
    }

    /// 播放模式 → 它的 `player.togglePlayMethod`。纯函数,selftest 覆盖。
    public static func playMethod(for mode: MusicPlaybackController.MusicPlaybackMode) -> String {
        switch mode {
        case .list: return "list"
        case .shuffle: return "random"
        case .repeatAll: return "listLoop"
        case .repeatOne: return "singleLoop"
        }
    }

    /// config.json 内容 → 设置;不是 JSON、没有 `setting` 为 nil。纯函数,selftest 覆盖。
    public static func settings(in data: Data?) -> Settings? {
        guard let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let setting = object["setting"] as? [String: Any] else { return nil }
        let volume = (setting["player.volume"] as? NSNumber)?.doubleValue
        let rate = (setting["player.playbackRate"] as? NSNumber)?.doubleValue
        return Settings(mode: (setting["player.togglePlayMethod"] as? String).flatMap(mode(playMethod:)),
                        volume: volume.flatMap { $0.isFinite ? Int((min(1, max(0, $0)) * 100).rounded()) : nil },
                        muted: (setting["player.isMute"] as? Bool) ?? false,
                        rate: rate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
    }

    private static let settingsCache = OSAllocatedUnfairLock<(modified: Date, settings: Settings?)?>(initialState: nil)

    /// 此刻的设置;文件修改时间没变不重读。读不到为 nil。会读盘,别在主线程调。
    public static func currentSettings(configURL: URL = configURL) -> Settings? {
        guard let modified = FileIO.modificationDate(configURL) else {
            settingsCache.withLock { $0 = nil }
            return nil
        }
        if let hit = settingsCache.withLock({ $0?.modified == modified ? $0 : nil }) { return hit.settings }
        let parsed = settings(in: FileIO.read(configURL))
        settingsCache.withLock { $0 = (modified, parsed) }
        return parsed
    }

    /// 最近一次 `currentSettings` 读到的,不读盘(主线程上的位置状态机用;读快照的后台线程每拍经 `note` 重读)。见 02 章决策 333。
    public static func cachedSettings() -> Settings? { settingsCache.withLock { $0?.settings } }

    // MARK: 队列里正在放的这一首

    /// 队列里的一行,连同它所在列表那一行的歌名歌手(列表里没有为空)。
    public struct QueueRow: Equatable, Sendable {
        public var itemID: String
        public var name: String
        public var singer: String
        public var listName: String
        public var listSinger: String

        public init(itemID: String, name: String, singer: String, listName: String = "", listSinger: String = "") {
            self.itemID = itemID
            self.name = name
            self.singer = singer
            self.listName = listName
            self.listSinger = listSinger
        }
    }

    /// 在队列里认出正在放的这首,认不出为 nil。规则同引擎 `anyListenCurrentIndex`:「歌手|歌名」整串对上的优先,其次歌名对上、歌手
    /// 至少一位对上;同一档里 `hint`(play_info 的 index)优先,其次最靠前的。队列行和列表行两套歌名歌手哪套对上都算。都认不出、
    /// 两边有一边歌手空着时只比歌名(`titleOnlyMatch`),同名的行要唯一或就是 `hint` 那一行:提示换歌后约 0.5 秒才写盘,可能还指着
    /// 上一首,两条同名不同歌手的不能挑前面那条。纯函数,selftest 覆盖。见 02 章决策 333。
    public static func currentIndex(rows: [QueueRow], hint: Int?, title: String, artist: String) -> Int? {
        guard !EnrichCacheKeys.looseKey(title).isEmpty else { return nil }
        func level(_ i: Int) -> Int { matchLevel(rows[i], title: title, artist: artist) }
        var best: Int?
        var bestLevel = 0
        if let hint, rows.indices.contains(hint) {
            let l = level(hint)
            if l == 2 { return hint }
            if l > 0 { (best, bestLevel) = (hint, l) }
        }
        for i in rows.indices where i != hint {
            let l = level(i)
            if l == 2 { return i }
            if l > bestLevel { (best, bestLevel) = (i, l) }
        }
        if let best { return best }
        if let hint, rows.indices.contains(hint), titleOnlyMatch(rows[hint], title: title, artist: artist) { return hint }
        let titleOnly = rows.indices.filter { titleOnlyMatch(rows[$0], title: title, artist: artist) }
        return titleOnly.count == 1 ? titleOnly[0] : nil
    }

    /// 歌名对上、这一行或报的歌手有一边空着(它解析不出单个歌手、按文件标签补上了会话里的歌手;WebDAV 刚开播会话报空歌手、
    /// 列表那条已解析出歌手)。队列行和列表行哪套对上都算。纯函数,selftest 覆盖(经 `currentIndex`)。
    static func titleOnlyMatch(_ row: QueueRow, title: String, artist: String) -> Bool {
        let wantTitle = EnrichCacheKeys.looseKey(title)
        let blankArtist = artist.trimmingCharacters(in: .whitespaces).isEmpty
        func match(_ singer: String, _ name: String) -> Bool {
            (blankArtist || singer.trimmingCharacters(in: .whitespaces).isEmpty) && EnrichCacheKeys.looseKey(name) == wantTitle
        }
        return !wantTitle.isEmpty && (match(row.singer, row.name) || (!row.listName.isEmpty && match(row.listSinger, row.listName)))
    }

    /// 一行跟正在放的这首对得上几分:2 =「歌手|歌名」整串对上,1 = 歌名对上、歌手至少一位对上,0 = 对不上。队列行和列表行哪套高算哪套。
    /// 纯函数,selftest 覆盖(经 `currentIndex`)。
    public static func matchLevel(_ row: QueueRow, title: String, artist: String) -> Int {
        let wantTitle = EnrichCacheKeys.looseKey(title)
        guard !wantTitle.isEmpty else { return 0 }
        let want = EnrichCacheKeys.looseKey(artist + "|" + title)
        let wantArtists = Set(EnrichCacheKeys.looseKey(artist).split(separator: "&").map(String.init))
        func level(_ singer: String, _ name: String) -> Int {
            if EnrichCacheKeys.looseKey(singer + "|" + name) == want { return 2 }
            guard EnrichCacheKeys.looseKey(name) == wantTitle else { return 0 }
            return EnrichCacheKeys.looseKey(singer).split(separator: "&").contains { wantArtists.contains(String($0)) } ? 1 : 0
        }
        return max(level(row.singer, row.name), row.listName.isEmpty ? 0 : level(row.listSinger, row.listName))
    }

    /// 队列一行(`is_local`、`meta`)对应的本机文件:本机文件、绝对路径、不是 `.strm`(里面写的是网络地址)、这台机器上真有的普通文件
    /// (目录、FIFO、设备文件不算:读标签、读封面会一直阻塞);不是为 nil。同引擎 `anyListenQueueRow.localFilePath`。会查文件在不在。
    public static func localFilePath(isLocal: Bool, meta: String) -> String? {
        guard isLocal, let data = meta.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = object["filePath"] as? String, raw.hasPrefix("/") else { return nil }
        let path = (raw as NSString).standardizingPath
        guard (path as NSString).pathExtension.lowercased() != "strm" else { return nil }
        guard (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeRegular else { return nil }
        return path
    }

    /// 认出的这一首:曲目 id(本机文件是它的路径,在线歌曲是来源平台的 id)、本机文件路径、在不在「我喜欢」。
    public struct Entry: Equatable, Sendable {
        public var id: String
        public var path: String?
        public var loved: Bool

        public init(id: String, path: String?, loved: Bool) {
            self.id = id
            self.path = path
            self.loved = loved
        }
    }

    /// 读一次库,认出正在放的这一首。库不在、读不动、队列里没有它为 nil。会起 sqlite3 子进程,别在主线程调。
    public static func lookup(title: String, artist: String, databasePath: String = databasePath) -> Entry? {
        guard let itemID = currentItemID(title: title, artist: artist, databasePath: databasePath) else { return nil }
        let entryQuery = "SELECT q.id, q.is_local, q.meta, EXISTS(SELECT 1 FROM my_list_music_info v WHERE v.list_id = 'love' "
            + "AND v.id = q.id) AS loved FROM play_list_music_info q WHERE q.item_id = \(sqlString(itemID))"
        guard let row = query(entryQuery, databasePath: databasePath)?.first, let id = row["id"] as? String else { return nil }
        return Entry(id: id,
                     path: localFilePath(isLocal: (row["is_local"] as? NSNumber)?.intValue == 1, meta: (row["meta"] as? String) ?? ""),
                     loved: (row["loved"] as? NSNumber)?.intValue == 1)
    }

    /// 队列行连同它所在列表那一行的歌名歌手。
    private static let queueRowsSQL = "SELECT q.item_id, q.name, q.singer, ifnull(l.name, '') AS lname, ifnull(l.singer, '') AS lsinger "
        + "FROM play_list_music_info q LEFT JOIN my_list_music_info l ON l.id = q.id AND l.list_id = q.list_id"

    /// 认出的那一行的 `item_id`。play_info 指的那一行整串对上(常态)就只读这一行;对不上再读整份队列按 `currentIndex` 认。
    private static func currentItemID(title: String, artist: String, databasePath: String) -> String? {
        func row(_ object: [String: Any]) -> QueueRow {
            QueueRow(itemID: (object["item_id"] as? String) ?? "", name: (object["name"] as? String) ?? "",
                     singer: (object["singer"] as? String) ?? "", listName: (object["lname"] as? String) ?? "",
                     listSinger: (object["lsinger"] as? String) ?? "")
        }
        let hint = "WITH h AS (SELECT CAST(json_extract(field_value, '$.index') AS INTEGER) AS i FROM metadata WHERE field_name = 'play_info') "
        let hinted = hint + queueRowsSQL + " WHERE (SELECT i FROM h) >= 0 ORDER BY q.position LIMIT 1 OFFSET ifnull((SELECT i FROM h), 0)"
        if let first = query(hinted, databasePath: databasePath)?.first.map(row), matchLevel(first, title: title, artist: artist) == 2 {
            return first.itemID
        }
        let all = "SELECT (SELECT i FROM h) AS hint, * FROM (" + queueRowsSQL + " ORDER BY q.position)"
        guard let raw = query(hint + all, databasePath: databasePath) else { return nil }
        let rows = raw.map(row)
        let index = currentIndex(rows: rows, hint: (raw.first?["hint"] as? NSNumber)?.intValue, title: title, artist: artist)
        return index.map { rows[$0].itemID }
    }

    /// 这一首(按 `id`)在不在「我喜欢」;读不动为 nil。会起 sqlite3 子进程。
    public static func isLoved(id: String, databasePath: String = databasePath) -> Bool? {
        let q = "SELECT count(*) AS n FROM my_list_music_info WHERE list_id = 'love' AND id = \(sqlString(id))"
        guard let row = query(q, databasePath: databasePath)?.first, let n = (row["n"] as? NSNumber)?.intValue else { return nil }
        return n > 0
    }

    /// 读一次库最多等这么久(库被锁、磁盘卡住时不能一直挂着)。
    static let queryTimeout: TimeInterval = 2

    /// 只读跑一条查询,`-json` 的每一行。先按 `mode=ro` 开(读得到还没并回主库的改动);它退出时删了 -wal 的话只读连接打不开,
    /// 改用 `mode=ro&immutable=1`(同引擎 anyListenSQL)。空结果是空数组;库不在、读不动为 nil。
    static func query(_ sql: String, databasePath: String) -> [[String: Any]]? {
        guard FileManager.default.fileExists(atPath: databasePath) else { return nil }
        func run(_ mode: String) -> [[String: Any]]? {
            // 路径里的空格、#、? 要转义,不然 sqlite 按 URI 拆开,打开的是别的文件。
            var c = URLComponents()
            c.scheme = "file"
            c.host = ""
            c.path = databasePath
            c.percentEncodedQuery = mode
            // 不读 ~/.sqliterc:用户在里面开了 .headers 或换了输出格式就解析不出来。
            guard let uri = c.string,
                  let r = ProcessRunner.run("/usr/bin/sqlite3", ["-init", "/dev/null", "-batch", "-json", uri, sql], timeout: queryTimeout),
                  r.succeeded else { return nil }
            let text = r.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { return [] }
            return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [[String: Any]]
        }
        if let rows = run("mode=ro") { return rows }
        guard !FileManager.default.fileExists(atPath: databasePath + "-wal") else {
            logger.notice("any-listen library: read-only query failed")
            return nil
        }
        return run("mode=ro&immutable=1")
    }

    static func sqlString(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "''") + "'" }

    // MARK: 这一拍在放的那首(按快照记)

    private struct Memo {
        var title: String
        var artist: String
        var duration: Int
        var entry: Entry?
        var checkedAt: Date
        /// 报空歌手、放的是本机文件时,换上的文件标签里的歌手(`fileArtist`);别的情况、认出得太晚(`fileArtistWindow`)为 nil。
        var fileArtist: String? = nil
        /// 这一首(歌名歌手整秒时长)第一次看到的时刻,同一首重查时不变。
        var firstSeen: Date
        /// 查库那一刻库的改写标记(`databaseStamp`)。
        var stamp: String
        /// 换了这一首时真的查过库(不是「标题栏歌词」那种只换了歌名、按重查间隔没查的):`awaitingFileArtist` 只等这种。
        var looked: Bool = false
    }

    private static let memo = OSAllocatedUnfairLock<Memo?>(initialState: nil)
    /// 没认出的那一首隔多久再查一次库(刚加进队列、play_info 还没写盘)。
    static let lookupRetry: TimeInterval = 3
    /// 报空歌手、还没认出时(它开播时才解析标签、写回列表,第一拍常常还对不上)开播后 `blankArtistFastWindow` 秒内隔这么久查一次。
    static let blankArtistRetry: TimeInterval = 0.5
    static let blankArtistFastWindow: TimeInterval = 3
    /// 按文件标签补的歌手只在这首开播后这么久内认出才换上;更晚才认出的这一首不再改歌手:歌手一变就是换了一首(歌词重新解析、
    /// 收听记录、换歌动画各来一次)。一首里换上过的照旧换。这段时间里报空歌手、还没认出的那几拍不交(`awaitingFileArtist`),
    /// 认出或到点再一次交齐,空歌手那一份不先露出来。见 02 章决策 331、333。
    static let fileArtistWindow: TimeInterval = 2

    /// 没认出时隔多久再查。纯函数,selftest 覆盖。
    public static func retryInterval(reportedArtist: String, sinceFirstSeen: TimeInterval) -> TimeInterval {
        reportedArtist.isEmpty && sinceFirstSeen < blankArtistFastWindow ? blankArtistRetry : lookupRetry
    }

    /// 这一拍要不要查库。同一首(歌名歌手整秒时长):认出过的库改写过(换歌后 play_info 写盘,同名同标签的另一份文件、在线版接着放)才再查,
    /// 没认出的库改写过或到了重查间隔再查。换了歌名:上一次没认出、库没改写、时长没变(它的「标题栏歌词」每句换一次歌名)时也按重查间隔,
    /// 不每句读一遍库;别的照查。纯函数,selftest 覆盖。
    public static func needsLookup(sameTrack: Bool, sameDuration: Bool, previouslyFound: Bool, stampChanged: Bool,
                                   sinceChecked: TimeInterval, retry: TimeInterval) -> Bool {
        if stampChanged { return true }
        if sameTrack { return !previouslyFound && sinceChecked >= retry }
        return previouslyFound || !sameDuration || sinceChecked >= retry
    }

    /// 库的改写标记:主文件和 -wal 的修改时间、大小。读不到的部分为空。
    static func databaseStamp(_ databasePath: String) -> String {
        [databasePath, databasePath + "-wal"].map { path -> String in
            guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return "-" }
            return "\((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)/\((a[.size] as? NSNumber)?.int64Value ?? -1)"
        }.joined(separator: ";")
    }

    /// 每拍读到的快照经过这里:在报的是 any-listen 时先让它的网页树建起来(`AnyListenControls.prepareTree`,每个进程一次),
    /// 换了一首(歌名歌手整秒时长)时查一次库,记下这首的 id 和本机文件。什么时候再查见 `needsLookup`。
    /// `SourceKnockout` 关掉 `playerFile` 时不查、清掉。
    /// 在读快照的后台线程上调。
    /// `preparesTree` 只给自测关掉(别去动真的 any-listen)。
    public static func note(_ snapshot: MediaControlSnapshot?, now: Date = Date(), databasePath: String = databasePath,
                            preparesTree: Bool = true,
                            readTags: (String) -> LocalAudioFileTags? = LocalAudioFileTags.read(path:)) {
        guard let snapshot, snapshot.bundleIdentifier == bundleID else { return }
        if preparesTree {
            AnyListenControls.prepareTree()
            AnyListenControls.refreshTreeState(now: now)
            _ = currentSettings()
        }
        guard let title = snapshot.title, !title.isEmpty else { return }
        guard !SourceKnockout.isOut(.playerFile) else {
            memo.withLock { $0 = nil }
            return
        }
        let artist = snapshot.artist ?? ""
        let duration = Int((snapshot.duration ?? 0).rounded())
        let previous = memo.withLock { $0 }
        let stamp = databaseStamp(databasePath)
        let sameTrack = previous.map { $0.title == title && $0.artist == artist && $0.duration == duration } ?? false
        let firstSeen = sameTrack ? previous!.firstSeen : now
        if let previous, !needsLookup(sameTrack: sameTrack, sameDuration: previous.duration == duration, previouslyFound: previous.entry != nil,
                                      stampChanged: previous.stamp != stamp, sinceChecked: now.timeIntervalSince(previous.checkedAt),
                                      retry: retryInterval(reportedArtist: artist, sinceFirstSeen: now.timeIntervalSince(firstSeen))) {
            if !sameTrack {
                memo.withLock { $0 = Memo(title: title, artist: artist, duration: duration, entry: nil, checkedAt: previous.checkedAt,
                                          firstSeen: firstSeen, stamp: stamp) }
            }
            return
        }
        let entry = lookup(title: title, artist: artist, databasePath: databasePath)
        var filled = fileArtist(reportedArtist: artist, path: entry?.path, readTags: readTags)
        if sameTrack, let kept = previous?.fileArtist {
            filled = kept
        } else if let late = filled, now.timeIntervalSince(firstSeen) > fileArtistWindow {
            logger.notice("any-listen: the file's tag says \(late, privacy: .public), found too late, keeping the reported blank artist for this track")
            filled = nil
        }
        let looked = sameTrack ? previous?.looked ?? true : true
        memo.withLock { $0 = Memo(title: title, artist: artist, duration: duration, entry: entry, checkedAt: now, fileArtist: filled,
                                  firstSeen: firstSeen, stamp: stamp, looked: looked) }
        if let filled, previous?.title != title || previous?.fileArtist != filled {
            logger.notice("any-listen: reported no artist, the file's tag says \(filled, privacy: .public)")
        }
        if previous?.title != title || previous?.artist != artist || entry?.path != previous?.entry?.path {
            let file = entry?.path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "none"
            logger.notice("any-listen: \(entry == nil ? "not in its queue" : "queue entry found", privacy: .public), local file \(file, privacy: .public)")
        }
    }

    /// 换过之后的这首(歌手、歌名)对上最近记下的那首时,它的本机文件(不读盘)。写播放状态(`local_file`)、取文件封面用。
    /// 歌手是按文件标签补上的那位时也算对上(`withFileArtist`)。
    public static func currentFilePath(artist: String, title: String) -> String? {
        memo.withLock { m in
            guard let m, !title.isEmpty, m.title == title,
                  m.artist == artist || (!artist.isEmpty && m.fileArtist == artist) else { return nil }
            return m.entry?.path
        }
    }

    /// 0.10.1 解析本机文件只认多值歌手栏,单个歌手的文件报空歌手:放的是本机文件、报的歌手空着时,用文件标签里的歌手
    /// (只看歌手这一栏:还原乱码按 `PlayerTitleSplit.repairingCJKMojibake`、收「乱码;正文」按 `RepeatedTagValues`,有没有歌名都一样)。
    /// 别的情况为 nil。纯函数,selftest 覆盖。
    /// 引擎补待播那几首按同一套规则(`lyrimuse-engine/anylistenfileartist.go` 的 `anyListenTagArtist`),两边对拍。见 02 章决策 328、333。
    public static func fileArtist(reportedArtist: String, path: String?,
                                  readTags: (String) -> LocalAudioFileTags?) -> String? {
        guard reportedArtist.trimmingCharacters(in: .whitespaces).isEmpty, let path, let tags = readTags(path) else { return nil }
        let repaired = PlayerTitleSplit.repairingCJKMojibake([tags.artist])[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = RepeatedTagValues.collapsing(artist: repaired, title: "", album: "").artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return artist.isEmpty ? nil : artist
    }

    /// 这一份报空歌手、`note` 刚记下的就是它(歌名、整秒时长对上)、换歌时查过库还没认出、开播还不到 `fileArtistWindow`:可能是
    /// 本机文件、标签里的歌手马上就补得上,这一拍先别交(调用方按「在加载」处理,留着上一首)。在读快照的后台线程上调,紧跟 `note`。
    /// 纯读记忆,selftest 覆盖。
    public static func awaitingFileArtist(_ snapshot: MediaControlSnapshot?, now: Date = Date()) -> Bool {
        guard let snapshot, snapshot.bundleIdentifier == bundleID, (snapshot.artist ?? "").isEmpty,
              let title = snapshot.title, !title.isEmpty else { return false }
        let duration = Int((snapshot.duration ?? 0).rounded())
        return memo.withLock { m in
            guard let m, m.title == title, m.artist.isEmpty, m.duration == duration, m.entry == nil, m.looked else { return false }
            return now.timeIntervalSince(m.firstSeen) < fileArtistWindow
        }
    }

    /// 报空歌手的这一份换上 `note` 记下的文件标签歌手(同一首:歌名、整秒时长对上);别的原样。在读快照的后台线程上调,紧跟 `note`。
    public static func withFileArtist(_ snapshot: MediaControlSnapshot?) -> MediaControlSnapshot? {
        guard let snapshot, snapshot.bundleIdentifier == bundleID, (snapshot.artist ?? "").isEmpty,
              let title = snapshot.title, !title.isEmpty else { return snapshot }
        let duration = Int((snapshot.duration ?? 0).rounded())
        let filled = memo.withLock { m -> String? in
            guard let m, m.title == title, m.artist.isEmpty, m.duration == duration else { return nil }
            return m.fileArtist
        }
        guard let filled else { return snapshot }
        return snapshot.withArtist(filled)
    }

    /// 最近记下的那首(歌名、歌手),没有为 nil。
    static func currentTrack() -> (title: String, artist: String)? { memo.withLock { $0.map { ($0.title, $0.artist) } } }

    /// 正在放的这首在不在「我喜欢」:按最近记下的那首当场查库(用户可能刚在它里面点了收藏);认不出、读不动为 nil。
    /// 会起 sqlite3 子进程,别在主线程调。
    public static func readFavorited(databasePath: String = databasePath) -> Bool? {
        guard let now = currentTrack() else { return nil }
        if let id = memo.withLock({ $0?.entry?.id }) { return isLoved(id: id, databasePath: databasePath) }
        return lookup(title: now.title, artist: now.artist, databasePath: databasePath)?.loved
    }
}
