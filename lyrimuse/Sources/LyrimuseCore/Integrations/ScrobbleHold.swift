import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 测试期开关的租约表(数据目录下 `lyrimuse-scrobble-hold.json`),`debug/scrobble-hold` 写,引擎 scrobblehold.go 读:
/// 任一条没到期,测试播放就不发 Last.fm / ListenBrainz、不记本地收听日志、不推网页中继。字段名、`since` 封顶的算法跟引擎那边一致,
/// 两处一起改。App 这边按同一套判定(租约 + 测试曲名单)挡 Discord「正在听」和「上次在听」(`np:lastTrack*`)。见 12 章决策 98、99、102。
public enum ScrobbleHold {
    public static let fileName = "lyrimuse-scrobble-hold.json"
    /// 引擎那份停着的测试曲(scrobblehold.go `parkedTestTracks`),App 只读。
    public static let parkedFileName = "lyrimuse-scrobble-hold-parked.json"
    /// 请引擎放掉某些播放器停着的测试曲:`{"bundles":[…]}`,引擎下一拍读走、删掉(`debug/scrobble-hold-parked?drop=`)。
    public static let unparkRequestFileName = "lyrimuse-scrobble-hold-unpark-request.json"
    /// 推送暂停的租约表(`debug/push-hold` 写,引擎 pushhold.go 读):格式、上限、增删算法跟测试期开关同一套,
    /// 任一条没到期,引擎除「发送测试」外不推任何消息。见 15 章决策 163。
    public static let pushHoldFileName = "lyrimuse-push-hold.json"

    public struct Lease: Codable, Equatable, Sendable {
        public var id: String
        /// 写入时刻(Unix 秒)。引擎按它封顶:`until` 最晚算到 `since` 加上限。
        public var since: Int64
        public var until: Int64
        /// 为空挡所有播放器(封顶 `maxGlobalScrobbleHoldMinutes`),写了就只挡这个播放器(bundle id,封顶 `maxScrobbleHoldMinutes`);
        /// 推送暂停的租约不写。引擎 `scrobbleHoldLease.Bundle` 同义。
        public var bundle: String

        public init(id: String, since: Int64, until: Int64, bundle: String = "") {
            self.id = id
            self.since = since
            self.until = until
            self.bundle = bundle
        }

        enum CodingKeys: String, CodingKey { case id, since, until, bundle }

        // bundle 缺省当空(旧租约文件、推送暂停都没这个键);为空不写回,跟引擎的 omitempty 对齐。
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            since = try c.decode(Int64.self, forKey: .since)
            until = try c.decode(Int64.self, forKey: .until)
            bundle = try c.decodeIfPresent(String.self, forKey: .bundle) ?? ""
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(since, forKey: .since)
            try c.encode(until, forKey: .until)
            if !bundle.isEmpty { try c.encode(bundle, forKey: .bundle) }
        }
    }

    struct File: Codable {
        var holds: [Lease]
    }

    /// 没带 id 的租约记在这个名下。
    public static let defaultID = "manual"

    /// 读出来的租约;读不了、解析不了当没有。
    public static func leases(from data: Data?) -> [Lease] {
        guard let data, let file = try? JSONDecoder().decode(File.self, from: data) else { return [] }
        return file.holds
    }

    /// 在 `current` 上处理一次深链:`minutes > 0` 加上或换掉 `id` 那一条,0 收掉 `id` 那一条(`id` 为 nil 时全部收掉)。
    /// `player` 非空时那一条只挡那个播放器。顺带丢掉已到期的。
    public static func updated(_ current: [Lease], minutes: Int, id: String?, player: String? = nil, now: Date) -> [Lease] {
        let nowSecs = Int64(now.timeIntervalSince1970)
        var kept = current.filter { $0.until > nowSecs }
        if minutes <= 0 {
            guard let id else { return [] }
            kept.removeAll { $0.id == id }
            return kept
        }
        let key = id ?? defaultID
        kept.removeAll { $0.id == key }
        // 写回时按绝对上限收;读的时候(activeUntil、引擎 scrobbleHoldUntil)再按挡所有 / 挡单个各自封顶。
        let span = Int64(min(minutes, LyrimuseDeepLink.DebugCommand.maxScrobbleHoldMinutes)) * 60
        kept.append(Lease(id: key, since: nowSecs, until: nowSecs + span, bundle: player ?? ""))
        return kept
    }

    /// `bundle` 这个播放器此刻被测试期开关挡到什么时候;没挡为 nil。跟引擎 `scrobbleHoldUntil` 同一个算法:没写 `since`、
    /// `since` 在一分钟以后的不认;挡所有播放器(bundle 为空)的租约封顶 `maxGlobalScrobbleHoldMinutes`,挡单个播放器的封顶
    /// `maxScrobbleHoldMinutes`,只认挡所有的和正好挡 `bundle` 的。两侧跑 `shared/testdata/scrobble-hold` 的同一批样例。
    public static func activeUntil(_ leases: [Lease], bundle: String, now: Date) -> Date? {
        let nowSecs = now.timeIntervalSince1970
        let globalMax = Int64(LyrimuseDeepLink.DebugCommand.maxGlobalScrobbleHoldMinutes) * 60
        let scopedMax = Int64(LyrimuseDeepLink.DebugCommand.maxScrobbleHoldMinutes) * 60
        var latest: Int64?
        for lease in leases where lease.since > 0 && Double(lease.since) <= nowSecs + 60 {
            if !lease.bundle.isEmpty && !heldBundleMatches(lease.bundle, bundle) { continue }
            let maxSecs = lease.bundle.isEmpty ? globalMax : scopedMax
            let until = min(lease.until, lease.since + maxSecs)
            if nowSecs < Double(until), until > (latest ?? .min) { latest = until }
        }
        return latest.map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }

    /// 写着 `wanted` 的租约(或放掉请求)管不管 `bundle` 这个播放器:`wanted` 是它自己、它的本体、它的宿主都算,所以写
    /// `com.apple.Safari` 管得到报会话的 `com.apple.WebKit.GPU`,写浏览器管得到它的网页应用。反过来只有媒体进程当宿主看;
    /// 写一个网页应用的只管它自己,别放宽成「宿主相同就算」,那会连同一个浏览器里别的页面一起挡。跟引擎 `heldBundleMatches`
    /// 同一套。纯函数,selftest 覆盖。
    public static func heldBundleMatches(_ wanted: String, _ bundle: String) -> Bool {
        guard !wanted.isEmpty, !bundle.isEmpty else { return false }
        let target = PlayerBundleAliases.canonical(TrustedPlayers.mediaProxyOwners[wanted] ?? wanted)
        return target == PlayerBundleAliases.canonical(bundle) || target == TrustedPlayers.mediaProxyOwner(of: bundle)
    }

    /// `a`、`b` 是同一个播放器的两种报法(Safari 与它的媒体进程、浏览器与它的网页应用、同一家的几个版本)。跟引擎 `sameHeldPlayer` 同一套。
    static func sameHeldPlayer(_ a: String, _ b: String) -> Bool {
        a == b || heldBundleMatches(a, b) || heldBundleMatches(b, a)
    }

    /// 歌手是合成测试曲专用的写法(名单 `testArtistPrefixes` / `testArtists`,生成自 `shared/test-tracks.json`),
    /// 或者歌手为空、歌名整串等于没写歌手标签的测试素材(`testUntaggedTitles`)。
    /// 去首尾空白、不分大小写,前缀或整串比对,不做子串;跟引擎 `isTestTrack` 同一口径。
    public static func isTestTrack(artist: String, title: String) -> Bool {
        let a = normalized(artist)
        guard !a.isEmpty else {
            let t = normalized(title)
            return !t.isEmpty && normalizedUntaggedTitles.contains(t)
        }
        return normalizedPrefixes.contains { !$0.isEmpty && a.hasPrefix($0) } || normalizedArtists.contains(a)
    }

    static func normalized(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private static let normalizedPrefixes = testArtistPrefixes.map(normalized)
    private static let normalizedArtists = Set(testArtists.map(normalized))
    private static let normalizedUntaggedTitles = Set(testUntaggedTitles.map(normalized))

    /// 各播放器停着的测试曲:开关开着、那个播放器正在放时认上的那一首,开关收掉之后那个播放器只要还停在这首,App 重启、
    /// 播放器重启之后照旧算测试播放;那个播放器报出别的歌、或 `debug/scrobble-hold-parked?drop=` 才放掉。一个播放器(bundle id)记一首,按歌手 + 歌名认(去首尾空白、不分大小写,
    /// 不看专辑)。跟引擎 `parkedTestTracks` 同一套规则,两侧各记一份。见 12 章决策 164。
    public struct ParkedTracks: Codable, Equatable, Sendable {
        public struct Entry: Codable, Equatable, Sendable {
            public var artist: String
            public var title: String
            public var at: Int64
        }

        /// 最多记几个播放器,多了丢记得最早的。跟引擎 `parkedTestTracksMax` 相同。
        public static let maxPlayers = 32

        public private(set) var byBundle: [String: Entry] = [:]

        public init() {}

        /// 从 `json` 读回;没有、读不了当一首都没记。
        public init(json: String?) {
            guard let data = json?.data(using: .utf8), let decoded = try? JSONDecoder().decode(Self.self, from: data) else { return }
            self = decoded
        }

        /// 存进 UserDefaults 的写法(字符串,`np:` 键不存 Data)。
        public var json: String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        }

        private static func identity(_ artist: String, _ title: String) -> String {
            ScrobbleHold.normalized(artist) + "\u{1F}" + ScrobbleHold.normalized(title)
        }

        public func holds(bundle: String, artist: String, title: String) -> Bool {
            guard let entry = byBundle[bundle] else { return false }
            return Self.identity(entry.artist, entry.title) == Self.identity(artist, title)
        }

        public mutating func park(bundle: String, artist: String, title: String, now: Date) {
            guard !holds(bundle: bundle, artist: artist, title: title) else { return }
            if byBundle[bundle] == nil, byBundle.count >= Self.maxPlayers,
               let oldest = byBundle.min(by: { $0.value.at < $1.value.at })?.key {
                byBundle[oldest] = nil
            }
            byBundle[bundle] = Entry(artist: artist, title: title, at: Int64(now.timeIntervalSince1970))
        }

        /// `bundle` 那个播放器报出了这一首;跟它停着的测试曲不是同一首就放掉。歌手歌名都空的读数不算换歌。
        public mutating func moveOn(bundle: String, artist: String, title: String) {
            guard let entry = byBundle[bundle], !(ScrobbleHold.normalized(artist).isEmpty && ScrobbleHold.normalized(title).isEmpty),
                  Self.identity(entry.artist, entry.title) != Self.identity(artist, title) else { return }
            byBundle[bundle] = nil
        }

        /// 放掉 `bundle` 管得到的播放器(`heldBundleMatches`)停着的测试曲;一首都没有返回 false。
        @discardableResult
        public mutating func drop(bundle: String) -> Bool {
            let dropped = byBundle.keys.filter { ScrobbleHold.heldBundleMatches(bundle, $0) }
            for key in dropped { byBundle[key] = nil }
            return !dropped.isEmpty
        }
    }

    /// 按曲目棘轮的判定,跟引擎按会话的 `heldForTest` 同一个形状:这一首第一次判成测试播放(名单命中,或开关开着时正在放)
    /// 之后一直算,开关中途到期或被收掉也不回落;换了一首重新判。开关开着、这一拍停着的歌只挡这一拍,不棘轮、不记成停着的
    /// 测试曲:开关打开前就停在那里、开关期间一直没放的歌是用户的。开关开着时放过的那一首另记进 `parked`,换一首之后再回到它、
    /// App 重启之后,那个播放器只要还停在这首照旧算(`ParkedTracks`);调用方把 `parked` 落盘、启动时传回来。见 12 章决策 175。
    public struct TrackGate: Sendable {
        public private(set) var heldTrack: String?
        public private(set) var parked: ParkedTracks
        /// `heldTrack` 是因为这个播放器停着的测试曲认上的:`dropParked` 放掉它时一起放掉。
        private var heldViaParkedBundle: String?
        /// 认上 `heldTrack` 那一刻的播放器。曲目键不含 bundle,同一首歌换到别的播放器时据此重判。
        private var heldBundle: String?

        public init(parked: ParkedTracks = ParkedTracks()) {
            self.parked = parked
        }

        public mutating func isHeld(track: String, bundle: String, artist: String, title: String, playing: Bool,
                                    leases: [Lease], now: Date) -> Bool {
            if heldTrack == track, let heldBundle, ScrobbleHold.sameHeldPlayer(heldBundle, bundle) { return true }
            heldTrack = nil
            heldBundle = nil
            heldViaParkedBundle = nil
            parked.moveOn(bundle: bundle, artist: artist, title: title)
            if !ScrobbleHold.isTestTrack(artist: artist, title: title) {
                if ScrobbleHold.activeUntil(leases, bundle: bundle, now: now) != nil {
                    guard playing else { return true }
                    parked.park(bundle: bundle, artist: artist, title: title, now: now)
                    // 开关挡着又记成停着的,也让放掉请求能放掉(dropParked):开关收掉之后不必等它换歌。
                    heldViaParkedBundle = bundle
                } else if parked.holds(bundle: bundle, artist: artist, title: title) {
                    heldViaParkedBundle = bundle
                } else {
                    return false
                }
            }
            heldTrack = track
            heldBundle = bundle
            return true
        }

        /// 放掉 `bundle` 停着的测试曲;此刻正因为它挡着的那一首一起放掉。原来没记返回 false。
        @discardableResult
        public mutating func dropParked(bundle: String) -> Bool {
            if let held = heldViaParkedBundle, ScrobbleHold.heldBundleMatches(bundle, held) {
                heldTrack = nil
                heldBundle = nil
                heldViaParkedBundle = nil
            }
            return parked.drop(bundle: bundle)
        }
    }

    /// App 侧落盘前问「这一首能不能记下来」:租约表加 `TrackGate`。租约还没读回来时一律不放行(App 刚启动那几拍
    /// 赶上测试期开关开着,不能先写进去),读回来之后按 `TrackGate` 判。见 12 章决策 102。
    public struct RecordGate: Sendable {
        public private(set) var leases: [Lease] = []
        public private(set) var leasesKnown = false
        private var hold: TrackGate

        public init(parked: ParkedTracks = ParkedTracks()) {
            hold = TrackGate(parked: parked)
        }

        public var parked: ParkedTracks { hold.parked }

        public mutating func leasesChanged(_ leases: [Lease]) {
            self.leases = leases
            leasesKnown = true
        }

        public mutating func allows(track: String, bundle: String, artist: String, title: String, playing: Bool, now: Date) -> Bool {
            guard leasesKnown else { return false }
            return !hold.isHeld(track: track, bundle: bundle, artist: artist, title: title, playing: playing, leases: leases, now: now)
        }

        @discardableResult
        public mutating func dropParked(bundle: String) -> Bool {
            hold.dropParked(bundle: bundle)
        }
    }

    public static func encode(_ leases: [Lease]) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(File(holds: leases))
    }
}
