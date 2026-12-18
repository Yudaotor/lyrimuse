import Foundation
import LyrimuseCoreBase
import os

/// Firefox 系浏览器(`GeckoBrowsers`)里的网页播放器:浏览器没有脚本接口(AppleScript 字典里没有执行 JavaScript 的命令),
/// App 进不了标签页,页面读数改由 Lyrimuse 扩展(仓库 `browser-extension/firefox/`)送过来。
///
/// 通道:App 在 `127.0.0.1:port` 开 WebSocket 服务(`BrowserExtensionServer`),扩展后台连上来、按标签页推报告。
/// 只收 `Origin` 以 `moz-extension://` 开头的连接:网页发起的 WebSocket 带的是网页自己的源,改不了这个头。
/// 扩展的源每次安装是随机 UUID,所以不按具体值认。
///
/// 报告进 `BrowserExtensionStore`,广告探针、进度探针遇到这些浏览器时不跑 AppleScript,改读这里按标题对上的那份;
/// 别的要在页面上做的事(网页控制、跳广告、队列、切标签页)发命令给扩展(`BrowserExtensionStore.run`)。见 02 章决策 365、373。
public enum BrowserExtensionBridge {
    /// 扩展写死同一个端口(`browser-extension/firefox/background.js` 的 `PORT`),两处一起改。
    public static let port: UInt16 = 47317
    public static let path = "/bridge"
    public static let protocolVersion = 1

    public static let firefoxBundleID = GeckoBrowsers.firefoxBundleID
    public static let zenBundleID = GeckoBrowsers.zenBundleID

    /// 走扩展的浏览器:本机装着的全部 Firefox 系浏览器(`GeckoBrowsers`),按设置页展示顺序。
    public static func browserBundleIDs() -> [String] {
        GeckoBrowsers.installed().map(\.bundleID)
    }

    /// 扩展在 Firefox 扩展商店的页面。
    public static let addonPageURL = URL(string: "https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/")!

    /// 扩展读得了的网站(`content.js`、`content-spotify.js` 注入的这两个)。别的平台的卡片里不列 Firefox 系浏览器。
    public static let supportedPlatformIDs: Set<String> = ["youtubeMusic", "spotifyWeb"]
    public static let youTubeMusicPlatformID = "youtubeMusic"

    public static func supports(platformID: String) -> Bool { supportedPlatformIDs.contains(platformID) }

    public static func isExtensionBrowser(_ bundleID: String?) -> Bool {
        GeckoBrowsers.isFirefoxCompatible(bundleID)
    }

    /// 网页发起的连接带网页自己的源;只认扩展页的源。
    public static func acceptsOrigin(_ origin: String?) -> Bool {
        guard let origin else { return false }
        return origin.lowercased().hasPrefix("moz-extension://")
    }

    /// 连上来的是本机哪个 Firefox 系浏览器:先按发起连接的进程(`peerPort` 是连接对方的端口,`GeckoBrowsers.peerOwner`),
    /// 是别的程序开的就拒(nil);找不到那个进程才按 `hello` 自报的名字、版本(`GeckoBrowsers.resolve`)。
    public static func bundleID(for hello: Hello, peerPort: UInt16?) -> String? {
        if let peerPort {
            switch GeckoBrowsers.peerOwner(localPort: peerPort, serverPort: port) {
            case .browser(let id): return id
            case .other: return nil
            case .unknown: break
            }
        }
        return GeckoBrowsers.bundleID(helloName: hello.browserName, zen: hello.zen, version: hello.browserVersion)
    }

    /// 报告最多用多久:扩展播放中每秒推一次,超过这个数就当标签页没了。
    public static let reportMaxAge: TimeInterval = 5

    /// 设置页那一格的状态:此刻连着、近期连上过(装着扩展,只是此刻没连着)、没连上过。
    public enum ExtensionStatus: Equatable, Sendable {
        case connected
        case installed
        case missing
    }

    /// 最近一次连上之后多久以内仍算装着扩展。Firefox 会挂起空闲约 30 秒的 MV3 后台、连接随之断开,
    /// 到浏览器下次启动或打开 YouTube Music 才重连,所以此刻没连着不等于没装。见 02 章决策 371。
    public static let installedWindow: TimeInterval = 30 * 24 * 3600

    /// 各浏览器最近一次连上的时刻,存 JSON 字符串(bundle id → Unix 秒)。这台机器的状态,不随配置搬家。
    public static let lastSeenDefaultsKey = "np:browserExtensionLastSeen"

    /// 提醒过装扩展的浏览器 bundle id(字符串数组)。这台机器的状态,不随配置搬家。
    public static let installHintedDefaultsKey = "np:browserExtensionInstallHinted"
    /// 同一个浏览器连着报正在播放这么久才提醒装扩展。
    public static let installHintStableSeconds: TimeInterval = 6
    /// 正在播放的观察超过这么久就算旧了,不据它提醒。
    public static let installHintFreshWindow: TimeInterval = 30

    /// 要不要提醒给这个浏览器装扩展(`BrowserExtensionNotifier`):Firefox 系浏览器在报正在播放(有歌手、观察够新),
    /// 这台 Mac 上没见过它的扩展,也还没提醒过。纯函数。
    public static func shouldHintInstall(isExtensionBrowser: Bool, artist: String, observedAt: Date, now: Date,
                                         status: ExtensionStatus, alreadyHinted: Bool) -> Bool {
        guard isExtensionBrowser, !alreadyHinted, status == .missing else { return false }
        guard !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return abs(now.timeIntervalSince(observedAt)) < installHintFreshWindow
    }

    public static func status(connected: Bool, lastSeen: Date?, now: Date = Date()) -> ExtensionStatus {
        if connected { return .connected }
        guard let lastSeen else { return .missing }
        return now.timeIntervalSince(lastSeen) <= installedWindow ? .installed : .missing
    }

    public static func encodeLastSeen(_ seen: [String: Date]) -> String {
        let seconds = seen.mapValues { $0.timeIntervalSince1970.rounded() }
        guard let data = SafeSerialization.jsonData(seconds, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    public static func decodeLastSeen(_ text: String?) -> [String: Date] {
        guard let data = text?.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: Date] = [:]
        for (bundleID, value) in object {
            guard let seconds = (value as? NSNumber)?.doubleValue, seconds.isFinite else { continue }
            out[bundleID] = Date(timeIntervalSince1970: seconds)
        }
        return out
    }

    public struct Hello: Equatable, Sendable {
        public let version: Int
        public let browserName: String
        public let zen: Bool
        /// `runtime.getBrowserInfo().version`,同名的几个浏览器(Firefox 和开发者版)靠它分。
        public let browserVersion: String
        /// 扩展自己的版本(manifest 的 `version`;1.0.3 起才带)。
        public let extensionVersion: String

        public init(version: Int, browserName: String, zen: Bool, browserVersion: String = "", extensionVersion: String = "") {
            self.version = version
            self.browserName = browserName
            self.zen = zen
            self.browserVersion = browserVersion
            self.extensionVersion = extensionVersion
        }
    }

    /// 一个标签页此刻的读数。字段名跟扩展 `content.js` 的 `report()` 一一对应。
    public struct Report: Equatable, Sendable {
        public let tab: Int
        /// 哪个网站的页面:`youtubeMusic`(`content.js`)或 `spotifyWeb`(`content-spotify.js`);1.0.2 之前的扩展不带,按 YouTube Music。
        public let platform: String
        /// 页面经 Media Session 报的标题、歌手、专辑;拿不到标题时同 `YouTubeMusicAdProbe.titleGuardJS` 退回网页标题去后缀。
        public let title: String
        public let artist: String
        public let album: String
        /// 跟 `YouTubeMusicAdProbe.probeJS` 同形的五段:ad-showing|徽章|裸标题|计数|页面专辑。
        public let probe: String
        /// `<video>.currentTime`。电台 / 续播模式下是整个会话的累计时间,只有跟 `elapsed` 对得上时才算这首的位置。
        public let position: Double
        /// 页面进度文字里的已播秒数(整秒);读不到是 -1。
        public let elapsed: Double
        /// 页面进度文字里的总时长(秒);读不到是 0。
        public let duration: Double
        public let paused: Bool
        /// 读数时刻,毫秒时间戳(扩展的 `Date.now()`)。
        public let at: Double
        public let artwork: String
        /// 同 `BrowserPositionProbe.youtubeMusicScript` 第五段:`#视频ID,类型`,读不到是空串。
        public let ident: String

        public init(tab: Int, platform: String = BrowserExtensionBridge.youTubeMusicPlatformID, title: String, artist: String,
                    album: String, probe: String, position: Double, elapsed: Double = -1, duration: Double, paused: Bool,
                    at: Double, artwork: String, ident: String) {
            self.tab = tab
            self.platform = platform
            self.title = title
            self.artist = artist
            self.album = album
            self.probe = probe
            self.position = position
            self.elapsed = elapsed
            self.duration = duration
            self.paused = paused
            self.at = at
            self.artwork = artwork
            self.ident = ident
        }

        public var readAt: Date { Date(timeIntervalSince1970: at / 1000) }
    }

    public enum Message: Equatable, Sendable {
        case hello(Hello)
        case report(Report)
        /// 标签页关了、离开了这个网站。
        case gone(tab: Int)
        /// App 发的命令(`BrowserExtensionStore.run`)执行完的结果,跟那段注入的 JS 回的同一种字符串。
        case result(id: Int, value: String)
    }

    /// 解一条文本帧。形状不认识就是 nil,连接照留(扩展比 App 新时多出来的消息类型不该断线)。
    public static func decode(_ data: Data) -> Message? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return nil }
        func string(_ key: String) -> String { (object[key] as? String) ?? "" }
        func number(_ key: String) -> Double? { (object[key] as? NSNumber)?.doubleValue }
        // 整数字段别直接 `Int(Double)`:1e300、NaN 会让转换当场崩溃,本机任何进程都发得出这种消息。
        func integer(_ key: String) -> Int? {
            guard let value = number(key), value.isFinite else { return nil }
            return Int(exactly: value.rounded())
        }
        switch type {
        case "hello":
            guard let version = integer("v"), !string("browser").isEmpty else { return nil }
            return .hello(Hello(version: version, browserName: string("browser"), zen: (object["zen"] as? Bool) ?? false,
                                browserVersion: string("version"), extensionVersion: string("ext")))
        case "report":
            guard let tab = integer("tab"), let position = number("position"), let at = number("at"),
                  position.isFinite, at.isFinite else { return nil }
            let duration = number("duration") ?? 0
            let elapsed = number("elapsed") ?? -1
            let platform = string("platform")
            return .report(Report(tab: tab, platform: platform.isEmpty ? youTubeMusicPlatformID : platform, title: string("title"), artist: string("artist"), album: string("album"),
                                  probe: string("probe"), position: max(0, position),
                                  elapsed: elapsed.isFinite && elapsed >= 0 ? elapsed : -1,
                                  duration: duration.isFinite ? max(0, duration) : 0,
                                  paused: (object["paused"] as? Bool) ?? false, at: at,
                                  artwork: string("artwork"), ident: string("ident")))
        case "gone":
            guard let tab = integer("tab") else { return nil }
            return .gone(tab: tab)
        case "result":
            guard let id = integer("id") else { return nil }
            return .result(id: id, value: string("value"))
        default:
            return nil
        }
    }

    /// 同 `YouTubeMusicAdProbe.titleGuardJS` 的比法:去首尾空白、NFC、大小写不敏感。
    public static func normalizedTitle(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping.lowercased()
    }

    /// 几个 YouTube Music 标签页里挑放着这一首的那一个:标题对得上、报告够新;快照在放时只认没暂停的(同 `probeJS` 的
    /// `PAUSED:STALE`),快照暂停时暂停的也认。纯函数。
    public static func matchingReport(_ reports: [Report], title: String, playing: Bool, now: Date) -> Report? {
        let want = normalizedTitle(title)
        guard !want.isEmpty else { return nil }
        let candidates = reports.filter {
            $0.platform == youTubeMusicPlatformID && normalizedTitle($0.title) == want
                && abs(now.timeIntervalSince($0.readAt)) <= reportMaxAge
                && (!playing || !$0.paused)
        }
        return candidates.max { $0.at < $1.at }
    }

    /// 进度探针挑 YouTube Music 标签页:在放、够新、总时长对得上(两边都读得到时);对得上的不止一个就是 nil。纯函数。
    public static func playingReport(_ reports: [Report], expectedDuration: Double, now: Date) -> Report? {
        let candidates = reports.filter {
            $0.platform == youTubeMusicPlatformID && !$0.paused && abs(now.timeIntervalSince($0.readAt)) <= reportMaxAge
                && (expectedDuration <= 0 || $0.duration <= 0
                    || abs($0.duration - expectedDuration) <= BrowserPositionProbe.pageDurationToleranceSecs)
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    /// 这个浏览器此刻放着这一首的是哪个网站:标题对得上、报告够新的那些里,在放的优先、再取最新的。对不上是 nil。纯函数。
    public static func platformPlaying(_ reports: [Report], title: String, now: Date) -> String? {
        let want = normalizedTitle(title)
        guard !want.isEmpty else { return nil }
        let fresh = reports.filter { normalizedTitle($0.title) == want && abs(now.timeIntervalSince($0.readAt)) <= reportMaxAge }
        let pool = fresh.contains(where: { !$0.paused }) ? fresh.filter { !$0.paused } : fresh
        return pool.max { $0.at < $1.at }?.platform
    }

    /// 报告当成广告探针的一次读数。暂停中的读数照样解(快照也是暂停时要用)。
    public static func adReading(_ report: Report) -> YouTubeMusicAdProbe.Reading? {
        YouTubeMusicAdProbe.parse(report.probe)
    }

    /// 报告当成进度探针的一次读数:页面在放、总时长跟快照对得上(同 `BrowserPositionProbe.pageDurationToleranceSecs`),
    /// 读数时刻不在将来。精不精确同 `BrowserPositionProbe.youtubeMusicScript`:`currentTime` 比进度文字的秒数多出
    /// `[0, currentTimeSlackSecs)` 才算这首的精确位置,否则(电台 / 续播的累计时间)退回文字的整秒。
    /// 读不到进度文字(`elapsed` < 0)就不用。拿不准就是 nil。
    public static func positionReading(_ report: Report, expectedDuration: Double, now: Date)
        -> (seconds: Double, readAt: Date, isPrecise: Bool)? {
        guard !report.paused, report.elapsed >= 0 else { return nil }
        if expectedDuration > 0, report.duration > 0,
           abs(report.duration - expectedDuration) > BrowserPositionProbe.pageDurationToleranceSecs {
            return nil
        }
        let readAt = report.readAt
        guard readAt <= now.addingTimeInterval(1), now.timeIntervalSince(readAt) <= reportMaxAge else { return nil }
        let lead = report.position - report.elapsed
        if lead >= 0, lead < BrowserPositionProbe.currentTimeSlackSecs {
            return (report.position, min(readAt, now), true)
        }
        return (report.elapsed, min(readAt, now), false)
    }
}

/// 扩展送来的报告,按浏览器、标签页存最新一份。线程安全:网络回调在主线程写,探针在轮询线程读。
public final class BrowserExtensionStore: @unchecked Sendable {
    public static let shared = BrowserExtensionStore()

    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "browserext")
    private let lock = NSLock()
    private var reports: [String: [Int: BrowserExtensionBridge.Report]] = [:]
    private var connections: [String: Int] = [:]
    private var lastReportAt: [String: Date] = [:]
    /// 新报告进来时的回调:`LocalPlaybackSource` 挂上「立刻 poll 一次」,广告边界、换歌不等下一拍。
    private var reportSink: (@Sendable () -> Void)?

    public init() {}

    /// 把一条命令(JSON)交给这个浏览器的连接发出去。App 侧服务端设(`BrowserExtensionServer`),在主线程上发。
    public typealias CommandSender = @Sendable (_ bundleID: String, _ payload: Data) -> Void

    /// 一条在等的命令。发给了这个浏览器的每条连接(开着几个配置时各一条),哪条答了不含 NOTFOUND 的就用它,
    /// 都答完(或连接断了)还没有就用答过的那条;调用方持锁改。
    private final class Pending: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        let bundleID: String
        var expected: Int
        var answered = 0
        var value: String?
        var finished = false

        init(bundleID: String, expected: Int) {
            self.bundleID = bundleID
            self.expected = expected
        }

        /// 该收尾了就标上并回 true(只回一次)。
        func finishIfDone(found: Bool) -> Bool {
            guard !finished, found || answered >= expected else { return false }
            finished = true
            return true
        }
    }

    private var commandSender: CommandSender?
    private var nextCommandID = 1
    private var pending: [Int: Pending] = [:]

    public func setCommandSender(_ sender: @escaping CommandSender) {
        lock.lock()
        commandSender = sender
        lock.unlock()
    }

    /// 在这个浏览器里匹配 `host` 的标签页上执行扩展里的命令 `action`,等结果(扩展按 `BrowserTabProbeScript.build` 同一套规则挑
    /// 标签页、合并结果;发给这个浏览器的每条连接,见 `Pending`)。回的字符串跟 App 那段注入的 JS 同形,没连着、超时、连接断了是 nil。
    /// 会阻塞,主线程上调直接 nil(结果从主线程上的连接回来)。
    public func run(bundleID: String, host: String, action: String, args: [String: Any] = [:],
                    timeout: TimeInterval = 4) -> String? {
        guard !Thread.isMainThread else { return nil }
        lock.lock()
        guard let sender = commandSender, let open = connections[bundleID], open > 0 else {
            lock.unlock()
            return nil
        }
        let id = nextCommandID
        nextCommandID += 1
        let waiter = Pending(bundleID: bundleID, expected: open)
        pending[id] = waiter
        lock.unlock()
        let message: [String: Any] = ["type": "command", "id": id, "host": host, "action": action, "args": args]
        guard let payload = SafeSerialization.jsonData(message) else {
            lock.lock()
            pending[id] = nil
            lock.unlock()
            return nil
        }
        sender(bundleID, payload)
        let answered = waiter.done.wait(timeout: .now() + timeout) == .success
        lock.lock()
        pending[id] = nil
        waiter.finished = true
        let value = waiter.value
        lock.unlock()
        if !answered { Self.logger.notice("extension command \(action, privacy: .public) timed out (browser=\(bundleID, privacy: .public))") }
        return value
    }

    private var debugCommand: (action: String, value: String?, at: Date)?

    /// `debug/browser-ext-command` 跑完的那一条,`debug/state` 读。
    public func noteDebugCommand(action: String, value: String?) {
        lock.lock()
        debugCommand = (action, value, Date())
        lock.unlock()
    }

    public func lastDebugCommand() -> (action: String, value: String?, at: Date)? {
        lock.lock()
        defer { lock.unlock() }
        return debugCommand
    }

    /// 命令结果回来了。只收发给了那个浏览器的(`bundleID` 是回结果那条连接认出的浏览器)。
    public func resolve(id: Int, value: String, bundleID: String) {
        lock.lock()
        guard let waiter = pending[id], waiter.bundleID == bundleID, !waiter.finished else {
            lock.unlock()
            return
        }
        waiter.answered += 1
        let found = !value.contains("NOTFOUND")
        if found || waiter.value == nil { waiter.value = value }
        let finish = waiter.finishIfDone(found: found)
        lock.unlock()
        if finish { waiter.done.signal() }
    }

    /// 这个浏览器少了一条连接:在等它回话的命令少等一份,一份都不用等了就放手。调用方持锁。
    private func releaseWaiters(bundleID: String) -> [DispatchSemaphore] {
        var released: [DispatchSemaphore] = []
        for waiter in pending.values where waiter.bundleID == bundleID && !waiter.finished {
            waiter.expected -= 1
            if waiter.finishIfDone(found: false) { released.append(waiter.done) }
        }
        return released
    }

    public func setReportSink(_ sink: @escaping @Sendable () -> Void) {
        lock.lock()
        reportSink = sink
        lock.unlock()
    }

    public func connectionOpened(bundleID: String) {
        lock.lock()
        connections[bundleID, default: 0] += 1
        lock.unlock()
        Self.logger.notice("extension connected (browser=\(bundleID, privacy: .public))")
    }

    /// 连接断了:这个浏览器还有别的连接就留着报告(Firefox 开着多个配置时各连一条)。
    public func connectionClosed(bundleID: String) {
        lock.lock()
        let left = max(0, (connections[bundleID] ?? 0) - 1)
        connections[bundleID] = left == 0 ? nil : left
        if left == 0 { reports[bundleID] = nil }
        let released = releaseWaiters(bundleID: bundleID)
        lock.unlock()
        released.forEach { $0.signal() }
        Self.logger.notice("extension disconnected (browser=\(bundleID, privacy: .public))")
    }

    public func isConnected(bundleID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return (connections[bundleID] ?? 0) > 0
    }

    public func ingest(_ report: BrowserExtensionBridge.Report, bundleID: String, now: Date = Date()) {
        lock.lock()
        let previous = reports[bundleID]?[report.tab]
        reports[bundleID, default: [:]][report.tab] = report
        lastReportAt[bundleID] = now
        let sink = reportSink
        lock.unlock()
        // 只有页面状态真的变了才唤醒补查:播放中每秒一份,只有进度在走的报告不值得多跑一次 poll。
        if previous.map({ !Self.sameState($0, report) }) ?? true { sink?() }
    }

    public func remove(tab: Int, bundleID: String) {
        lock.lock()
        reports[bundleID]?[tab] = nil
        lock.unlock()
    }

    public func report(forBundleID bundleID: String, title: String?, playing: Bool, now: Date = Date())
        -> BrowserExtensionBridge.Report? {
        lock.lock()
        let tabs = Array((reports[bundleID] ?? [:]).values)
        lock.unlock()
        return BrowserExtensionBridge.matchingReport(tabs, title: title ?? "", playing: playing, now: now)
    }

    public func playingReport(forBundleID bundleID: String, expectedDuration: Double, now: Date = Date())
        -> BrowserExtensionBridge.Report? {
        lock.lock()
        let tabs = Array((reports[bundleID] ?? [:]).values)
        lock.unlock()
        return BrowserExtensionBridge.playingReport(tabs, expectedDuration: expectedDuration, now: now)
    }

    /// 这个浏览器里有没有这个网站的页面此刻在放(报告够新、没暂停)。
    public func hasPlayingReport(bundleID: String, platform: String, now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return (reports[bundleID] ?? [:]).values.contains {
            $0.platform == platform && !$0.paused
                && abs(now.timeIntervalSince($0.readAt)) <= BrowserExtensionBridge.reportMaxAge
        }
    }

    /// 这个浏览器此刻放着这一首的是哪个网站(`BrowserExtensionBridge.platformPlaying`)。
    public func platformPlaying(forBundleID bundleID: String, title: String, now: Date = Date()) -> String? {
        lock.lock()
        let tabs = Array((reports[bundleID] ?? [:]).values)
        lock.unlock()
        return BrowserExtensionBridge.platformPlaying(tabs, title: title, now: now)
    }

    /// 全部报告,按浏览器分;`debug/state` 用。
    public func allReports() -> [String: [BrowserExtensionBridge.Report]] {
        lock.lock()
        defer { lock.unlock() }
        return reports.mapValues { $0.values.sorted { $0.tab < $1.tab } }
    }

    public func lastReportTime(bundleID: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return lastReportAt[bundleID]
    }

    /// 除了进度、读数时刻,别的都一样。
    static func sameState(_ a: BrowserExtensionBridge.Report, _ b: BrowserExtensionBridge.Report) -> Bool {
        a.platform == b.platform && a.title == b.title && a.artist == b.artist && a.album == b.album && a.probe == b.probe
            && a.paused == b.paused && a.duration == b.duration && a.artwork == b.artwork && a.ident == b.ident
    }
}
