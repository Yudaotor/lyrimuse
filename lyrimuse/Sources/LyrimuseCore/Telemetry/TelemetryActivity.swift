import Foundation
import LyrimuseCoreBase

/// 心跳里「之前几天的活动」的记账:放过哪些播放器、主线程卡住几次(前几次带概况)、几个动作各做了几次、放过的歌各拿到哪档歌词、显示的那份来自哪个源、是什么语言、
/// 各播放器上歌词时间轴偏移的分档、手动把歌词写进歌曲文件的结论,按本地自然日一天一格,存在 UserDefaults。
/// 播放源换播放器、看门狗报卡住时各记一笔;`isRecording` 为假(遥测关着)时一律不记。心跳发出去之后
/// `remove(days:)` 删掉发过的那几天。最多留 `maxStoredDays` 天,多了丢最早的。早于 `sentBefore`(已随心跳发出)、
/// 或比今天晚一天以上(系统日期往前调过)的日子不记也不留。
///
/// App 里的这份启动时开关还没定(`Recording.undecided`):这段里只记卡顿,记进内存、不写盘;定下来时开着就写盘、关着就丢
/// (`isRecording` 的 setter)。App 在看门狗起来之前就按偏好定下(`decideFromPreferences`),启动那几步卡住记下的卡顿当场落盘,
/// 这时被强杀也不丢;`undecided` 只剩没定的那一小段和不是正式身份的进程。见 14 章决策 231、232。
public final class TelemetryActivity: @unchecked Sendable {
    public static let shared = TelemetryActivity(defaults: .standard, recording: .undecided)

    /// 遥测开没开:`undecided` 是 App 启动后、还没读到设置的那一段。
    public enum Recording: Sendable { case undecided, on, off }

    /// `noteHang` 给的回执:这一次卡顿记在哪一天、是本进程第几次,有没有占到当天的概况名额(占到了,看门狗就该采栈)。
    /// 恢复补时长、采样补栈、后来才看到被压着补标记,都按回执补到这一次,连着两次卡顿时不会补错。
    public struct HangTicket: Equatable, Sendable {
        public let day: String
        public let serial: Int
        public let detailed: Bool
    }

    public static let storageKey = "np:telemetryActivity"
    /// 性能累计的原始读数(`TelemetryPerformanceTally`,只在本机、不随心跳发出),跟活动按同一套日子留、同一次清空。
    public static let performanceKey = "np:telemetryPerformance"
    public static let maxStoredDays = 3
    /// 每天最多记几次卡顿的概况(次数照记);心跳带最多 `maxStoredDays` 天,负载要在 Worker 的 MAX_BODY 以内。
    /// 停顿期间主线程被系统压着的(`TelemetryHang.throttled`)另算名额,不挤掉没被压着的。Worker 的两个同名常量一起改。
    public static let maxHangDetailsPerDay = 3
    public static let maxThrottledHangDetailsPerDay = 1
    /// 每天最多记几种窗口布局超限(按窗口 + 类名 + pass 分;同一种只加次数)。
    public static let maxLayoutLimitsPerDay = 5
    /// 每天每项计数的上限,跟 Worker 收的上限(`int(v, …, 10_000)`)一致,超了 Worker 判这一项不合法。两处一起改。
    public static let maxCount = 10_000

    private let defaults: UserDefaults
    private let key: String
    private let performanceKey: String
    /// 性能累计的内存副本;nil = 还没从磁盘读过。
    private var tallies: [TelemetryPerformanceTally]?
    private var sampler = TelemetryPerformanceSampler()
    private var windowClock = TelemetryWindowTime.Clock()
    private let lock = NSLock()
    /// 写盘走这条串行队列,不持 `lock`:UserDefaults 写入会同步等主线程上的观察者处理完,持着 `lock` 写的话,主线程这时来拿
    /// `lock`(读 `isRecording`)就互相等死,主线程看门狗记卡顿时就是这样卡死的(14 章决策 175)。别把写盘挪回锁里。
    private let writeQueue = DispatchQueue(label: "me.yudaotor.lyrimuse.telemetry-activity-write")
    /// 记下的几天的内存副本,读都走它;nil = 还没从磁盘读过。
    private var cache: [TelemetryActivityDay]?
    /// 有一次延后的写盘排着(`store(_:deferred:)`)。
    private var deferredWritePending = false
    private var queuedWriteCount = 0
    /// 写盘队列已经写完的次数;跟 `queuedWriteCount` 不等就还有排着没写完的。
    private var finishedWriteCount = 0
    /// 延后写盘等多久:布局超限振荡时每帧都来一次,同一种只加次数的那些攒到这么久写一次。
    static let deferredWriteDelay: TimeInterval = 5
    private var recording: Recording
    /// `undecided` 期间改过内存副本、还没写盘。
    private var heldWhileUndecided = false
    private var sentDay: String?
    private let clock: @Sendable () -> Date
    private var trusted: Set<String> = []
    /// 上一次记下的播放器,同一个播放器连着报不重复写盘。
    private var lastPlayer: (day: String, tag: String)?
    /// 最近几次卡顿(按 `HangTicket.serial`)记在哪一天、概况是第几条(没占到名额为 nil)、算没算进被压着的次数、是不是模拟的:
    /// 恢复时补时长、采样完补调用栈、后来才看到被压着时补标记,按回执找到它。只在内存里,留最近 `maxOpenHangs` 次。
    private var openHangs: [Int: OpenHang] = [:]
    private var hangSerial = 0
    static let maxOpenHangs = 8

    private struct OpenHang {
        var day: String
        var index: Int?
        var throttled: Bool
        var simulated: Bool
    }
    /// 今天记过歌词结果的歌(曲目键 → 记下的那一笔)。只在内存里,不写盘、不上报;换天清空。
    private var lyricsNoted: (day: String, songs: [String: LyricsNote]) = ("", [:])

    private struct LyricsNote: Equatable {
        var result: TelemetryLyricsResult
        var language: TelemetrySongLanguage?
        /// `lyric_sources` 里记到的键;纯音乐、没找到为 nil。
        var sourceKey: String?
        /// 同一首另记的本机 / 联网那个键(`TelemetryLyricSource.originKey`);不知道从哪来为 nil。
        var originKey: String?
        /// 没找到时另记的原因那个键(`TelemetryLyricsMiss.key`);找到了、判不出原因为 nil。
        var missKey: String?
    }

    /// 今天见过的带时间轴歌词的歌(播放器标签 + 曲目键 → 这首的偏移)和各播放器记下的基准那一档。只在内存里,不写盘、不上报;换天清空。
    private var offsetsNoted: (day: String, songs: [String: OffsetNote], bases: [String: String]) = ("", [:], [:])

    private struct OffsetNote: Equatable {
        /// 当天手调之前最后见到的值(之前存下的校准值);手调之后不再变。
        var firstMs: Int
        var currentMs: Int
        var touched: Bool
        /// `lyrics_offsets` 里记到的键;值为 0 为 nil。
        var key: String?
    }

    public init(defaults: UserDefaults, key: String = TelemetryActivity.storageKey, recording: Recording = .off,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.key = key
        performanceKey = key == Self.storageKey ? Self.performanceKey : key + ".performance"
        self.recording = recording
        self.clock = clock
    }

    /// 排给写盘队列的写入次数(不含还在等的延后写)。selftest 按它判「振荡时不每帧写盘」。
    public var queuedWrites: Int { lock.withLock { queuedWriteCount } }

    /// 遥测开着。从 `undecided` 定下来时:开着就把这期间记下的卡顿写盘,关着就丢掉。
    public var isRecording: Bool {
        get { lock.withLock { recording == .on } }
        set { lock.withLock { decide(newValue) } }
    }

    /// 还没定开关时,按偏好里存的先定下来:`enabledKey` 没存过按开(跟设置的默认值一致),`lastHeartbeatDayKey` 同步给
    /// `sentBefore`。App 在看门狗起来之前调,不等 `TelemetryService` 读设置;定过的不动,之后 `TelemetryService` 照常再定一次。
    public func decideFromPreferences(enabledKey: String, lastHeartbeatDayKey: String) {
        let enabled = (defaults.object(forKey: enabledKey) as? Bool) ?? true
        let sent = defaults.string(forKey: lastHeartbeatDayKey)
        lock.withLock {
            guard recording == .undecided else { return }
            sentDay = sent
            decide(enabled)
        }
    }

    /// 上次发心跳的那天(App 从 `TelemetryService.Keys.lastHeartbeatDay` 同步):更早的日子已随心跳发出,不再记、存着的也丢。
    /// 系统日期往回调后接着记的话,下一条心跳会拿半截数据把服务器上那天已收的整行盖掉(14 章决策 230)。
    public var sentBefore: String? {
        get { lock.withLock { sentDay } }
        set { lock.withLock { sentDay = newValue } }
    }

    /// 用户信任的第三方播放器与浏览器(bundle id):放过歌时记 bundle id,不记 `other`。
    public var trustedBundleIDs: Set<String> {
        get { lock.withLock { trusted } }
        set { lock.withLock { trusted = newValue } }
    }

    public func notePlayer(bundleID: String?, now: Date = Date()) {
        guard let tag = Telemetry.playerTag(forBundleID: bundleID, trusted: trustedBundleIDs) else { return }
        let day = Telemetry.day(now)
        lock.withLock {
            guard recording == .on, lastPlayer?.day != day || lastPlayer?.tag != tag else { return }
            lastPlayer = (day, tag)
            update(day: day) { if !$0.playersPlayed.contains(tag) { $0.playersPlayed.append(tag); $0.playersPlayed.sort() } }
        }
    }

    /// `deferWrite`:一天里会记很多次的动作,先只加内存里的次数,攒到 `deferredWriteDelay` 后写一次盘。
    public func noteAction(_ action: TelemetryAction, deferWrite: Bool = false, now: Date = Date()) {
        let day = Telemetry.day(now)
        lock.withLock {
            guard recording == .on else { return }
            update(day: day, deferWrite: deferWrite) { Self.increment(&$0.actions, action.rawValue) }
        }
    }

    /// 歌词管理里手动写一次歌曲文件的结论(`TelemetryLyricsWriteback.manualKeys`),记进当天 `writeback["manual"]`;名单外的键不记。
    /// 自动写入由引擎记,发心跳时并进来(`TelemetryLyricsWriteback.merging`)。
    public func noteManualWriteback(_ keys: [String], now: Date = Date()) {
        let known = keys.filter(TelemetryLyricsWriteback.knownKeys.contains)
        guard !known.isEmpty else { return }
        let day = Telemetry.day(now)
        lock.withLock {
            guard recording == .on else { return }
            update(day: day) { d in
                var counts = d.writeback["manual"] ?? [:]
                for key in known { Self.increment(&counts, key) }
                d.writeback["manual"] = counts
            }
        }
    }

    /// 一首歌的歌词落定了。`source` 是显示的那份的来源(条目的 `lyrics_source` 这类原值,`TelemetryLyricSource.tag` 归一),
    /// `origin` 是那份正文从哪来(`TelemetryLyricSource.origins`,别的值和 nil 都当不知道)。
    /// `miss` 是没找到的原因,只在 `result` 为没找到时记。
    /// 同一首一天只算一次;结果、来源或原因变了(补出了逐字、手动换了一份)就把这首那一笔挪到新的那一档。
    /// App 重启后内存里的记录没了,同一天再放到会再算一次。
    /// 返回记完之后那天各档的首数(`lyrics`),装机当天小结拿它算首数;遥测关着、那天不再记时为 nil。
    @discardableResult
    public func noteLyricsResult(track: String, result: TelemetryLyricsResult, source: String?, origin: String? = nil,
                                 miss: TelemetryLyricsMiss? = nil, language: TelemetrySongLanguage?, now: Date = Date()) -> [String: Int]? {
        let day = Telemetry.day(now)
        let note = LyricsNote(result: result, language: language,
                              sourceKey: TelemetryLyricSource.key(source: source, result: result),
                              originKey: TelemetryLyricSource.originKey(source: source, result: result, origin: origin),
                              missKey: result == .none ? miss?.key : nil)
        return lock.withLock {
            guard recording == .on else { return nil }
            func counts() -> [String: Int]? { load().first { $0.day == day }?.lyrics }
            if lyricsNoted.day != day { lyricsNoted = (day, [:]) }
            let previous = lyricsNoted.songs[track]
            guard previous != note else { return counts() }
            lyricsNoted.songs[track] = note
            update(day: day) { d in
                if let previous {
                    Self.decrement(&d.lyrics, previous.result.rawValue)
                    if let old = previous.language { Self.decrement(&d.languages, old.rawValue) }
                    if let old = previous.sourceKey { Self.decrement(&d.lyricSources, old) }
                    if let old = previous.originKey { Self.decrement(&d.lyricSources, old) }
                    if let old = previous.missKey { Self.decrement(&d.lyrics, old) }
                }
                Self.increment(&d.lyrics, result.rawValue)
                if let language { Self.increment(&d.languages, language.rawValue) }
                if let key = note.sourceKey { Self.increment(&d.lyricSources, key) }
                if let key = note.originKey { Self.increment(&d.lyricSources, key) }
                if let key = note.missKey { Self.increment(&d.lyrics, key) }
            }
            return counts()
        }
    }

    /// 一首带时间轴歌词的歌此刻用的偏移(换歌、换歌词、调偏移、改基准时都来一次)。`songMs` 是这首歌那一层(单曲 + 电台),
    /// `userChanged` 为真表示这一下是用户刚调过这首;`baseMs` 是基准那一层,`playerBase` 为真表示它是单独给这个播放器设的。
    /// 每首每天按最后的值只算一笔(`TelemetryLyricsOffset.songKey`),值变了挪档、回到 0 撤掉;同一首第一次见到时 `songs` 加一。
    /// 基准那一档每个播放器当天只留最后的值。播放器超过 `TelemetryLyricsOffset.maxPlayers` 个的不记。
    /// App 重启后内存里的记录没了,同一天再放到会再算一次。见 14 章决策 311。
    public func noteLyricsOffset(track: String, bundleID: String?, songMs: Int, radio: Bool, userChanged: Bool,
                                 baseMs: Int, playerBase: Bool, now: Date = Date()) {
        guard let tag = Telemetry.playerTag(forBundleID: bundleID, trusted: trustedBundleIDs) else { return }
        let day = Telemetry.day(now)
        lock.withLock {
            guard recording == .on else { return }
            if offsetsNoted.day != day { offsetsNoted = (day, [:], [:]) }
            let id = tag + "\u{1}" + (radio ? "radio\u{1}" : "") + track
            let previous = offsetsNoted.songs[id]
            if offsetsNoted.bases[tag] == nil, offsetsNoted.bases.count >= TelemetryLyricsOffset.maxPlayers { return }
            // 头一回见到就是用户在调(App 重启后接着调):调之前的值不知道,按手调记。
            var note = previous ?? OffsetNote(firstMs: userChanged ? Int.min : songMs, currentMs: songMs, touched: false, key: nil)
            if userChanged { note.touched = true } else if !note.touched { note.firstMs = songMs }
            note.currentMs = songMs
            note.key = TelemetryLyricsOffset.songKey(firstMs: note.firstMs, currentMs: note.currentMs, touched: note.touched, radio: radio)
            let base = TelemetryLyricsOffset.baseKey(ms: baseMs, playerBase: playerBase) ?? ""
            let oldBase = offsetsNoted.bases[tag]
            guard previous != note || oldBase != base else { return }
            offsetsNoted.songs[id] = note
            offsetsNoted.bases[tag] = base
            update(day: day) { d in
                var counts = d.lyricsOffsets[tag] ?? [:]
                if previous == nil { Self.increment(&counts, TelemetryLyricsOffset.songsKey) }
                if let old = previous?.key { Self.decrement(&counts, old) }
                if let key = note.key { Self.increment(&counts, key) }
                if let oldBase, !oldBase.isEmpty { Self.decrement(&counts, oldBase) }
                if !base.isEmpty { Self.increment(&counts, base) }
                d.lyricsOffsets[tag] = counts.isEmpty ? nil : counts
            }
        }
    }

    private static func increment(_ counts: inout [String: Int], _ key: String) {
        counts[key] = min((counts[key] ?? 0) + 1, maxCount)
    }

    private static func decrement(_ counts: inout [String: Int], _ key: String) {
        let left = (counts[key] ?? 0) - 1
        counts[key] = left > 0 ? left : nil
    }

    /// 主线程卡住一次。`detail` 带了 `throttled` 的同时记进被压着的次数。`detail` 给了且当天同一类(被压着 / 没被压着)
    /// 还有名额,记下概况(播放器填最近一次放歌的那个)。`detail` 带 `simulated`(调试造的停顿)时只记概况、
    /// 不计进 `hangs` / `throttledHangs`,后补节流标记时同样不计。返回回执,之后的 `finishHang` / `attachHangStack` /
    /// `markHangThrottled` 带着它补到这一次;遥测关着时不记、返回 nil。
    /// 没占到概况名额、只加次数的(锁屏一夜被压着的那一串)攒到 `deferredWriteDelay` 后写一次。
    @discardableResult
    public func noteHang(_ detail: TelemetryHang? = nil, now: Date = Date()) -> HangTicket? {
        let day = Telemetry.day(now)
        return lock.withLock {
            guard recording != .off else { return nil }
            let throttled = detail?.throttled != nil
            let simulated = detail?.simulated == true
            let takesSlot = detail != nil
                && Self.hasDetailSlot(load().first { $0.day == day }?.hangDetails ?? [], throttled: throttled)
            var index: Int?
            update(day: day, deferWrite: !takesSlot) { d in
                if !simulated {
                    d.hangs = min(d.hangs + 1, Self.maxCount)
                    if throttled { d.throttledHangs = min(d.throttledHangs + 1, d.hangs) }
                }
                guard takesSlot, var detail else { return }
                if detail.player == nil { detail.player = lastPlayer?.tag }
                d.hangDetails.append(detail)
                index = d.hangDetails.count - 1
            }
            hangSerial += 1
            openHangs[hangSerial] = OpenHang(day: day, index: index, throttled: throttled, simulated: simulated)
            if openHangs.count > Self.maxOpenHangs, let oldest = openHangs.keys.min() { openHangs[oldest] = nil }
            return HangTicket(day: day, serial: hangSerial, detailed: index != nil)
        }
    }

    /// 此刻记一次卡顿的话,当天同一类还有没有概况名额(看门狗卡满 `MainThreadWatchdog.sampleAfter` 起采前问;遥测关着为否)。
    public func hasHangDetailSlot(throttled: Bool, now: Date = Date()) -> Bool {
        let day = Telemetry.day(now)
        return lock.withLock {
            recording != .off && Self.hasDetailSlot(load().first { $0.day == day }?.hangDetails ?? [], throttled: throttled)
        }
    }

    /// 当天的概况里,同一类(被压着 / 没被压着)还有没有名额;两类合起来也不超过两个上限之和。
    static func hasDetailSlot(_ details: [TelemetryHang], throttled: Bool) -> Bool {
        let sameKind = details.filter { ($0.throttled != nil) == throttled }.count
        return sameKind < (throttled ? maxThrottledHangDetailsPerDay : maxHangDetailsPerDay)
            && details.count < maxHangDetailsPerDay + maxThrottledHangDetailsPerDay
    }

    /// App 与引擎各一次读数(`TelemetryPerformance.read`;引擎没在跑为 nil),折进读数那一天的累计,当天活动的 `performance`
    /// 换成新的分档。累计照写盘(App 重启后接着加),活动只在分档变了时写盘。遥测关着不记。见 14 章决策 310。
    /// 两扇窗到此刻为止的可见时长(`noteWindow`)一起折进去,跨过零点的那段归前一天的累计。
    public func notePerformance(app: TelemetryPerformance.Reading?, engine: TelemetryPerformance.Reading?, now: Date = Date()) {
        let day = Telemetry.day(now)
        lock.withLock {
            var windows = windowClock.drain(ticks: app?.nowTicks ?? mach_absolute_time(), date: now)
            guard recording == .on, acceptsDay()(day) else { return }
            var all = loadTallies()
            var tally = all.first { $0.day == day } ?? TelemetryPerformanceTally(day: day, windowSeconds: [:])
            sampler.fold(app: app, engine: engine, into: &tally)
            tally.add(windows.removeValue(forKey: day) ?? [:])
            all.removeAll { $0.day == day }
            all.append(tally)
            // 剩下的是跨过零点的那段;前一天没有累计(没读过数、已随心跳发出)就不为它新开一天。
            let earlier = all.indices.filter { windows[all[$0].day] != nil }
            for i in earlier { all[i].add(windows[all[i].day] ?? [:]) }
            storeTallies(all)
            for changed in earlier.map({ all[$0] }) + [tally] { update(day: changed.day) { $0.performance = changed.report } }
        }
    }

    /// 歌词窗口 / 设置窗口露出来了、看不见了各记一次(`ticks` 是 `mach_absolute_time`)。只改内存,写盘跟着下一次
    /// `notePerformance`(每 10 分钟、退出时):中途被强杀最多丢这一截,跟 CPU 的读数一样。见 14 章决策 356。
    public func noteWindow(_ kind: TelemetryWindowTime.Kind, visible: Bool, ticks: UInt64 = mach_absolute_time(), now: Date = Date()) {
        lock.withLock { windowClock.set(kind, visible: visible, ticks: ticks, date: now) }
    }

    /// 本机存着的性能累计(selftest、`debug/telemetry-first-day` 之外别处不读)。
    public var performanceTallies: [TelemetryPerformanceTally] {
        lock.withLock { loadTallies() }
    }

    /// `hang` 那次卡顿记下之后才看到主线程被系统压着(`reasons` 是并起来的全部):这一次补进被压着的次数(只补一次),
    /// 概况补上标记。那一天已经随心跳发出、删掉了的不补。
    public func markHangThrottled(_ reasons: [String], for hang: HangTicket) {
        guard !reasons.isEmpty else { return }
        lock.withLock {
            guard recording != .off, let open = openHangs[hang.serial] else { return }
            var days = load()
            guard let i = days.firstIndex(where: { $0.day == open.day }) else { return }
            let before = days[i]
            if !open.throttled && !open.simulated { days[i].throttledHangs = min(days[i].throttledHangs + 1, days[i].hangs) }
            if let index = open.index, index < days[i].hangDetails.count { days[i].hangDetails[index].throttled = reasons }
            openHangs[hang.serial]?.throttled = true
            if days[i] != before { store(days) }
        }
    }

    /// 窗口布局轮数超限被接住一次(`DisplayCycleLimit`)。同一种(窗口、类名、pass 都一样)只加次数,
    /// 当天已经记满 `maxLayoutLimitsPerDay` 种时新的一种不记、不写盘(`update` 见到没变化就不写)。振荡时每帧都超一次:只加次数的不当场写盘,
    /// 攒到 `deferredWriteDelay` 后写一次,不然每帧在主线程上编码一遍、再让 UserDefaults 发一次全域变更通知(见 14 章决策 209)。
    public func noteLayoutLimit(window: String?, windowClass: String, pass: String, now: Date = Date()) {
        let day = Telemetry.day(now)
        lock.withLock {
            guard recording == .on else { return }
            let known = load().first { $0.day == day }?.layoutLimits
                .contains { $0.window == window && $0.windowClass == windowClass && $0.pass == pass } ?? false
            update(day: day, deferWrite: known) { d in
                if let i = d.layoutLimits.firstIndex(where: { $0.window == window && $0.windowClass == windowClass && $0.pass == pass }) {
                    d.layoutLimits[i].count = min(d.layoutLimits[i].count + 1, Self.maxCount)
                } else if d.layoutLimits.count < Self.maxLayoutLimitsPerDay {
                    d.layoutLimits.append(TelemetryLayoutLimit(window: window, windowClass: windowClass, pass: pass, count: 1))
                }
            }
        }
    }

    /// `hang` 那次卡顿恢复了,一共卡了 `seconds` 秒。`memoryPressure` 是整段停顿里看到的最紧的一档(跟记下时的取紧的),
    /// `pageins` 是整段的换页次数(换掉记下时到报卡顿为止的那个数);nil(读不到、扣不出采栈那几秒的)不改。
    /// `mainCPUMilliseconds` 是整段停顿里主线程用掉的 CPU 时间,同样换掉记下时的那个数,nil 不改。
    /// `settingsLayouts` 是整段停顿里设置页列布局跑的次数,同样换掉记下时的那个数,nil 不改。
    /// `scheduling` 是整段停顿里攒下的主线程运行状态、优先级和看门狗晚醒(`TelemetryHang.note`),读到了的才换。
    /// 别的线程的栈(`otherThreads`)只给没恢复的卡顿,恢复了就清掉。
    public func finishHang(_ hang: HangTicket, seconds: TimeInterval, memoryPressure: String? = nil, pageins: Int? = nil,
                           mainCPUMilliseconds: Int? = nil, settingsLayouts: Int? = nil,
                           scheduling: HangScheduling = .init()) {
        changeOpenHang(hang) {
            $0.duration = TelemetryHang.durationBucket(seconds: seconds)
            $0.memoryPressure = HangMemory.tighter($0.memoryPressure, memoryPressure)
            if let pageins { $0.pageins = pageins }
            if let mainCPUMilliseconds { $0.mainCPUMilliseconds = mainCPUMilliseconds }
            if let settingsLayouts { $0.settingsLayouts = settingsLayouts }
            $0.note(scheduling)
            $0.otherThreads = nil
        }
    }

    /// `hang` 那次卡顿采到了调用栈(只补一次)。采样在报卡顿之后好几秒才跑完,这期间可能已经又卡了一次。
    /// 同一份采样里别的线程的栈(`otherThreads`)跟着补,只在这次卡顿此刻还没恢复时补(恢复了的 `finishHang` 已经定了时长)。
    public func attachHangStack(_ stack: [TelemetryCrash.Frame], otherThreads: [TelemetryHang.OtherThread] = [], to hang: HangTicket) {
        guard !stack.isEmpty else { return }
        changeOpenHang(hang) {
            guard $0.stack.isEmpty else { return }
            $0.stack = stack
            if $0.duration == TelemetryHang.unrecovered && !otherThreads.isEmpty { $0.otherThreads = otherThreads }
        }
    }

    private func changeOpenHang(_ hang: HangTicket, _ change: (inout TelemetryHang) -> Void) {
        lock.withLock {
            guard recording != .off, let open = openHangs[hang.serial], let index = open.index else { return }
            var days = load()
            guard let i = days.firstIndex(where: { $0.day == open.day }), index < days[i].hangDetails.count else { return }
            let before = days[i].hangDetails[index]
            change(&days[i].hangDetails[index])
            if days[i].hangDetails[index] != before { store(days) }
        }
    }

    /// 今天之前记下的几天,按日期升序。
    public func completedDays(before today: String) -> [TelemetryActivityDay] {
        lock.withLock {
            let accepts = acceptsDay()
            return load().filter { $0.day < today && accepts($0.day) }
        }
    }

    public func remove(days: [String]) {
        lock.withLock {
            let drop = Set(days)
            store(load().filter { !drop.contains($0.day) })
        }
    }

    /// 遥测关掉、清除所有设置时清空记下的全部活动。清除所有设置时先把 `isRecording` 置假再删偏好键、删完再调这里:
    /// 不然删键之后到重启之间记的一笔会把内存里清除前的活动整份写回(14 章决策 230)。
    public func clear() {
        lock.withLock {
            lastPlayer = nil
            openHangs = [:]
            lyricsNoted = ("", [:])
            offsetsNoted = ("", [:], [:])
            sampler = TelemetryPerformanceSampler()
            windowClock.restart(ticks: mach_absolute_time())
            storeTallies([])
            store([])
        }
    }

    /// 等排着的写盘都落地(测试读磁盘前用);排着的延后写当场写。主线程上别调:写 UserDefaults 要等主线程上的观察者,
    /// 主线程在这里同步等写盘队列会互相等死(14 章决策 175),退出时用 `flushPendingWrites(timeout:notifying:_:)`。
    public func waitForPendingWrites() {
        lock.withLock { if deferredWritePending { store(load()) } }
        writeQueue.sync {}
    }

    /// 还有没落盘的记账:排着的延后写,或排进写盘队列还没写完的。
    public var hasPendingWrites: Bool {
        lock.withLock { deferredWritePending || finishedWriteCount < queuedWriteCount }
    }

    /// 退出前调:排着的延后写当场排进写盘队列,队列把这之前的写都写完、或过了 `timeout` 秒(先到的那个)时在 `queue` 上调一次
    /// `done`。调用线程不等,主线程上调也不会跟写盘互相等死。见 14 章决策 214。
    public func flushPendingWrites(timeout: TimeInterval, notifying queue: DispatchQueue = .main,
                                   _ done: @escaping @Sendable () -> Void) {
        lock.withLock { if deferredWritePending { store(load()) } }
        let once = FlushOnce()
        writeQueue.async { if once.claim() { queue.async(execute: done) } }
        queue.asyncAfter(deadline: .now() + timeout) { if once.claim() { done() } }
    }

    // 以下都在锁里调。

    private func decide(_ on: Bool) {
        let was = recording
        recording = on ? .on : .off
        if on, was == .off { windowClock.restart(ticks: mach_absolute_time()) }
        guard was == .undecided else { return }
        let held = heldWhileUndecided
        heldWhileUndecided = false
        if on {
            if held { store(load()) }
        } else {
            cache = nil
            tallies = nil
            openHangs = [:]
        }
    }

    /// 这一天的数据没变就不写盘:布局超限当天记满几种、次数封顶之后,振荡时每帧还会来一次。
    private func update(day: String, deferWrite: Bool = false, _ change: (inout TelemetryActivityDay) -> Void) {
        guard acceptsDay()(day) else { return }
        var days = load()
        if let i = days.firstIndex(where: { $0.day == day }) {
            let before = days[i]
            change(&days[i])
            guard days[i] != before else { return }
        } else {
            var fresh = TelemetryActivityDay(day: day)
            change(&fresh)
            guard fresh != TelemetryActivityDay(day: day) else { return }
            days.append(fresh)
        }
        store(days, deferred: deferWrite)
    }

    /// 还记、还留的日子:不早于 `sentBefore`,也不晚于明天。
    private func acceptsDay() -> (String) -> Bool {
        let latest = Telemetry.day(clock().addingTimeInterval(86_400))
        let sentDay = self.sentDay
        return { day in day <= latest && !(sentDay.map { day < $0 } ?? false) }
    }

    private func load() -> [TelemetryActivityDay] {
        if let cache { return cache }
        let days = defaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([TelemetryActivityDay].self, from: $0) } ?? []
        cache = days
        return days
    }

    private func loadTallies() -> [TelemetryPerformanceTally] {
        if let tallies { return tallies }
        let loaded = defaults.data(forKey: performanceKey)
            .flatMap { try? JSONDecoder().decode([TelemetryPerformanceTally].self, from: $0) } ?? []
        tallies = loaded
        return loaded
    }

    /// 跟活动同一套留法(`acceptsDay`、最多 `maxStoredDays` 天),写盘同样交给 `writeQueue`。
    private func storeTallies(_ all: [TelemetryPerformanceTally]) {
        let accepts = acceptsDay()
        let kept = Array(all.filter { accepts($0.day) }.sorted { $0.day < $1.day }.suffix(Self.maxStoredDays))
        tallies = kept
        guard recording != .undecided else { return }
        enqueueWrite(kept.isEmpty ? nil : try? JSONEncoder().encode(kept), forKey: performanceKey)
    }

    /// 改内存副本,写盘交给 `writeQueue`(见它的注释)。`deferred`:过 `deferredWriteDelay` 再写当时的副本,
    /// 已经排着一次就不再排;这期间有一次当场写就把延后的那次一起带走。
    private func store(_ days: [TelemetryActivityDay], deferred: Bool = false) {
        let accepts = acceptsDay()
        let kept = Array(days.filter { accepts($0.day) }.sorted { $0.day < $1.day }.suffix(Self.maxStoredDays))
        cache = kept
        if recording == .undecided {
            heldWhileUndecided = true
            return
        }
        if deferred {
            guard !deferredWritePending else { return }
            deferredWritePending = true
            writeQueue.asyncAfter(deadline: .now() + Self.deferredWriteDelay) { [weak self] in
                guard let self else { return }
                self.lock.withLock { if self.deferredWritePending { self.store(self.load()) } }
            }
            return
        }
        deferredWritePending = false
        enqueueWrite(kept.isEmpty ? nil : try? JSONEncoder().encode(kept), forKey: key)
    }

    /// 写盘的唯一出口:排进 `writeQueue`,不在锁里写(见它的注释);nil 删键。
    private func enqueueWrite(_ data: Data?, forKey key: String) {
        queuedWriteCount += 1
        let defaults = self.defaults
        writeQueue.async { [weak self] in
            if let data {
                defaults.set(data, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
            if let self { self.lock.withLock { self.finishedWriteCount += 1 } }
        }
    }
}

/// `flushPendingWrites` 的写完与超时两条路只有先到的那条调 `done`。
private final class FlushOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.withLock {
            if claimed { return false }
            claimed = true
            return true
        }
    }
}
