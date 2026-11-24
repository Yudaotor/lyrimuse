import Foundation
import LyrimuseCore

/// 读引擎落盘的 Last.fm 镜像状态文件(lyrimuse-lastfm-status.json)。
///
/// 只有一种内容:凭据级致命错误,分两类(`reason`):授权失效(session key 被撤销,error 4/9)和 key 被拒
/// (Last.fm 要求 key 的持有人订阅 Last.fm Pro,error 10/26、认不出的 403 等,见 `LastfmErrorClassifier`)。
/// 引擎写入熔断时写这个文件(见 lyrimuse-engine/lastfm.go 的 writeLastfmMirrorStatus),读取路径撞上 key 被拒也写;
/// 之后提交成功会把它删掉。App 侧读到它就把账号卡渲染成红标,文案按 `keyRejected` 分 —— 没有这条通道的话,scrobble 全停时界面照样一片绿
/// ("已连接"只看本地 session key 非空,信息页走只读 API 照常出数据),用户从任何
/// 地方都发现不了。
enum LastfmMirrorStatus {
    struct Info: Decodable, Equatable {
        let error: Int
        let message: String
        let at: Int64
        /// `key_rejected` / `session`;旧版引擎写的文件没有这个字段。
        var reason: String?
        /// 应答的 HTTP 状态;旧版引擎写的文件没有。
        var status: Int?
        /// 撞上的是哪把 key:`builtin` = 内置的,其余(含旧文件没有这个字段)= 用户自己的。
        var key: String?

        /// key 被拒(要订阅 Last.fm Pro),不是授权失效。没有 `reason` 的旧文件按 error 码判。
        var keyRejected: Bool {
            LastfmErrorClassifier.statusFileKeyRejected(reason: reason, error: error, status: status, message: message)
        }

        /// 被拒的是内置 key。
        var builtinKeyRejected: Bool { keyRejected && key == LastfmAppKeys.builtinSource }

        /// 用户自己的 key 被拒、内置的能用:重新登录(用内置 key 换 session)就能继续写,只读请求已经换到内置的。
        var ownKeyNeedsRelogin: Bool { keyRejected && !builtinKeyRejected && LastfmAppKeys.builtinUsable }

        /// 只读请求(统计、喜欢列表)也会被拒。自己的 key 被拒而内置的能用时不会:只读请求已经换过去了。
        var blocksReads: Bool { keyRejected && !ownKeyNeedsRelogin }
    }

    private static let url = LyrimusePaths.configFile("lyrimuse-lastfm-status.json")

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cachedMTime: Date?
    nonisolated(unsafe) private static var cached: Info?

    /// 当前的致命错误;文件不存在/解析失败都是 nil。按 mtime 缓存,文件没变时只是一次 stat。
    /// 只由 `LastfmMirrorStatusWatcher` 在后台读;界面一律读观察器发布的 `info`,主线程上不碰这里。
    static var current: Info? {
        lock.lock()
        defer { lock.unlock() }
        let mtime = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        guard let mtime else {
            cachedMTime = nil
            cached = nil
            return nil
        }
        if mtime == cachedMTime { return cached }
        cachedMTime = mtime
        cached = FileIO.decodeJSON(Info.self, from: url)
        return cached
    }

    /// 重新连接成功/主动断开时清掉 —— 旧错误描述的是上一把钥匙,留着会让新连接顶着
    /// 一个不属于它的红标(引擎侧也会在下次成功提交时删,这里是即时反馈)。
    /// 不碰 mtime 缓存(那把锁可能正被后台那次读握着):文件没了,下一次读按 mtime 为空自己清掉。
    @MainActor
    static func clear() {
        FileIO.remove(url)
        // 红标即时消失,不等观察器的下一跳。
        LastfmMirrorStatusWatcher.shared.noteCleared()
    }
}

/// 让"授权已失效"红标能**自愈**的观察器。引擎恢复后(重启进程 + 首次提交成功)
/// 会把状态文件删掉,但"文件被删"不在 SwiftUI 的观察体系里 —— 徽标所在的行没有任何
/// 被观察对象变化就不重渲染,红标滞留(实测:Last.fm 误报 error 4 → 熔断
/// 落文件 → 引擎重启自愈删了文件,侧边栏红标继续挂着)。反方向同样成立:App
/// 开着设置页时引擎熔断落了文件,红标也该自己冒出来,不用重开窗口。
///
/// 每 5 秒重读一次(LastfmMirrorStatus.current 按 mtime 缓存,常态代价是一次 stat),
/// 值真变了才发布 —— 订阅的视图只在红标该出现/消失的那一刻各重算一次,其余时间
/// objectWillChange 完全安静。App 启动时由 `LastfmMirrorNotifier` 订阅,从那一刻起就在跳(熔断要弹系统通知)。
///
/// 读文件在后台,回到主线程才发布:主线程上 stat 碰上磁盘卡住就是几秒的卡顿(14 章决策 194)。第一次读完之前
/// `info` 是 nil、`loaded` 是 false;要区分「没读到」和「读过、没有错误」的(系统通知)看 `loaded`。
///
/// 界面读 `info`;系统通知读 `fileInfo`(状态文件本身)。两者只在本机验证用的 `debug/lastfm-status` 盖着时不同,
/// 盖上去的那一份只给界面看,不弹通知、不记「弹过」。
@MainActor
final class LastfmMirrorStatusWatcher: ObservableObject {
    static let shared = LastfmMirrorStatusWatcher()

    /// 界面显示的结论:有调试覆盖时是覆盖值,否则同 `fileInfo`。
    @Published private(set) var info: LastfmMirrorStatus.Info?
    /// 状态文件里读到的结论。
    @Published private(set) var fileInfo: LastfmMirrorStatus.Info?
    /// `debug/lastfm-status` 盖上去的那一份;nil = 没盖。不落盘,App 重启即撤。
    private(set) var debugOverride: LastfmMirrorStatus.Info?
    /// 第一次后台读已经落下。
    @Published private(set) var loaded = false

    /// 内置 key 现在能不能用,账号页按它给「登录 Last.fm」还是「暂未开通 Pro」。
    enum BuiltinKeyState: Equatable { case absent, unknown, ok, rejected }
    @Published private(set) var builtinKeyState: BuiltinKeyState = LastfmAppKeys.builtin == nil ? .absent : .unknown
    /// 引擎写的 lyrimuse-lastfm-keys.json 里内置 key 那一条(跟现在这把对得上的)。
    private var engineBuiltinHealth: LastfmKeyHealth?
    /// App 自己探测内置 key 的结论(`probeBuiltinKeyIfStale`)。
    private var probedBuiltin: (rejected: Bool, at: Date)?
    private var builtinProbeInFlight = false
    /// `debug/lastfm-builtin` 盖上去的:true = 当作被拒,false = 当作能用,nil = 没盖。
    private var builtinDebugOverride: Bool?
    /// 结论多久之后才再探一次。
    static let builtinProbeInterval: TimeInterval = 600

    /// 内置 key 所属账号开没开通 Last.fm Pro;nil = 还没问到(或这次构建没有内置 key)。账号卡副标题读它。
    @Published private(set) var builtinPro: Bool?
    /// 问到的结论,落在偏好里跨启动沿用(`LastfmAccountPro.ttl` 之内不重问)。
    private var builtinProVerdict: LastfmAccountPro.Verdict?
    private var builtinProFailedAt: Date?
    private var builtinProInFlight = false
    /// 内置 key 刚从被拒恢复:下一次不管缓存先问一次(多半是刚开通了 Pro)。
    private var builtinProForce = false
    /// `debug/lastfm-builtin-pro` 盖上去的:true = 当作已开通,false = 当作未开通,nil = 没盖。
    private(set) var builtinProDebugOverride: Bool?
    /// `debug/lastfm-key-source` 盖上去的账号卡标注:true = 当作内置 key 换的 session,false = 当作自己的 key,nil = 没盖。
    @Published private(set) var keySourceDebugOverride: Bool?
    static let builtinProDefaultsKey = "np:lastfmBuiltinPro"

    /// 用个人 key 时已连接账号开没开通 Pro,问到的结论(跟内置 key 所属账号那份分开存,`ownProDefaultsKey`);账号卡按
    /// 现在的账号和 key 用 `ownPro(account:ownKey:)` 认。
    @Published private(set) var ownProVerdict: LastfmAccountPro.Verdict?
    /// 上一次没问成的是哪个账号、哪把 key、什么时候;换了账号或 key 不用等重试间隔。
    private var ownProFailed: (fp: String, account: String, at: Date)?
    private var ownProInFlight = false
    /// `debug/lastfm-own-pro` 盖上去的:true = 当作已开通,false = 当作未开通,nil = 没盖。
    @Published private(set) var ownProDebugOverride: Bool?
    static let ownProDefaultsKey = "np:lastfmOwnPro"
    /// 已连接页账号卡下面那段 Pro 与赞助说明点过「隐藏」(账号页 `@AppStorage` 读写,机器专属)。
    static let sponsorNoteDismissedDefaultsKey = "np:lastfmSponsorNoteDismissed"

    private var timer: Timer?
    /// 派出的那次后台读还没回来;没回来就不再派(磁盘卡住时不堆积)。
    private var readInFlight = false
    /// 每次后台读按派出顺序编号,只采用比已采用的更新的那次;`noteCleared` 把还在飞的那次作废。
    private var readsIssued = 0
    private var readsApplied = 0

    private init() {
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        // 差几秒无所谓,让系统合并唤醒。
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        timer = t
        if let data = UserDefaults.standard.data(forKey: Self.builtinProDefaultsKey) {
            builtinProVerdict = try? JSONDecoder().decode(LastfmAccountPro.Verdict.self, from: data)
        }
        publishBuiltinPro()
        if let data = UserDefaults.standard.data(forKey: Self.ownProDefaultsKey) {
            ownProVerdict = try? JSONDecoder().decode(LastfmAccountPro.Verdict.self, from: data)
        }
        refresh()
    }

    /// 在后台重读一次,读完发布;上一次还没读完就什么都不做。
    func refresh() {
        guard !readInFlight else { return }
        readInFlight = true
        readsIssued += 1
        let read = readsIssued
        Task.detached(priority: .utility) { [weak self] in
            let latest = LastfmMirrorStatus.current
            let keys = LastfmAppKeys.reload()
            await self?.finishRead(latest, keys: keys, read: read)
        }
    }

    private func finishRead(_ latest: LastfmMirrorStatus.Info?, keys: [String: LastfmKeyHealth], read: Int) {
        readInFlight = false
        guard read > readsApplied else { return }
        readsApplied = read
        if latest != fileInfo { fileInfo = latest }
        let builtinHealth = LastfmAppKeys.builtin.flatMap { b in
            keys[LastfmKeyPolicy.builtinRole].flatMap { $0.fp == LastfmKeyPolicy.fingerprint(b.key) ? $0 : nil }
        }
        if builtinHealth != engineBuiltinHealth {
            engineBuiltinHealth = builtinHealth
            publishBuiltinKeyState()
        }
        publishInfo()
        if !loaded { loaded = true }
    }

    /// 内置 key 的结论取最近的那一次:引擎的(它在用内置 key 时每次请求都记)或 App 自己探的。
    private var latestBuiltinVerdict: (rejected: Bool, at: Date)? {
        let engine = engineBuiltinHealth.map { (rejected: $0.rejected, at: Date(timeIntervalSince1970: TimeInterval($0.checked))) }
        switch (engine, probedBuiltin) {
        case let (e?, p?): return e.at >= p.at ? e : p
        case let (e?, nil): return e
        case let (nil, p?): return p
        default: return nil
        }
    }

    private func publishBuiltinKeyState() {
        let state: BuiltinKeyState
        if LastfmAppKeys.builtin == nil {
            state = .absent
        } else if let forced = builtinDebugOverride {
            state = forced ? .rejected : .ok
        } else if let v = latestBuiltinVerdict {
            state = v.rejected ? .rejected : .ok
        } else {
            state = .unknown
        }
        if builtinKeyState == .rejected, state == .ok { builtinProForce = true }
        if state != builtinKeyState { builtinKeyState = state }
    }

    /// 内置 key 的指纹;没有内置 key 时 nil。
    private var builtinFingerprint: String? { LastfmAppKeys.builtin.map { LastfmKeyPolicy.fingerprint($0.key) } }

    private func publishBuiltinPro() {
        let shown: Bool?
        if let forced = builtinProDebugOverride {
            shown = forced
        } else if let fp = builtinFingerprint, let v = builtinProVerdict, v.matches(fp: fp, account: LastfmAppKeys.builtinAccount) {
            shown = v.pro
        } else {
            shown = nil
        }
        if shown != builtinPro { builtinPro = shown }
    }

    /// 账号卡标着「内置 API Key」时调:Pro 结论没有、旧过 `LastfmAccountPro.ttl`、或内置 key 刚从被拒恢复,就问 Last.fm 一次
    /// (`LastfmAppKeys.checkBuiltinPro`)。应答顺带当一次内置 key 的探测结论。见 12 章决策 104。
    func refreshBuiltinProIfStale() {
        guard let fp = builtinFingerprint, builtinProDebugOverride == nil, !builtinProInFlight else { return }
        let account = LastfmAppKeys.builtinAccount
        guard LastfmAccountPro.due(cached: builtinProVerdict, fp: fp, account: account, lastFailure: builtinProFailedAt,
                                   force: builtinProForce, now: Date()) else { return }
        builtinProInFlight = true
        Task { [weak self] in
            let answer = await LastfmAppKeys.checkBuiltinPro()
            guard let self else { return }
            self.builtinProInFlight = false
            let now = Date()
            switch answer {
            case let .accepted(pro):
                self.builtinProForce = false
                self.builtinProFailedAt = nil
                let verdict = LastfmAccountPro.Verdict(pro: pro, at: now.timeIntervalSince1970, fp: fp, account: account)
                self.builtinProVerdict = verdict
                if let data = try? JSONEncoder().encode(verdict) {
                    UserDefaults.standard.set(data, forKey: Self.builtinProDefaultsKey)
                }
                self.probedBuiltin = (false, now)
            case .rejected:
                self.builtinProFailedAt = now
                self.probedBuiltin = (true, now)
            case nil:
                self.builtinProFailedAt = now
            }
            self.publishBuiltinKeyState()
            self.publishBuiltinPro()
        }
    }

    /// 本机验证用(`debug/lastfm-builtin-pro`):true = 当作已开通 Pro,false = 当作未开通,nil = 撤掉、交还查到的结论。
    func setBuiltinProDebugOverride(pro: Bool?) {
        builtinProDebugOverride = pro
        publishBuiltinPro()
    }

    /// 用个人 key 时已连接账号开没开通 Pro:调试覆盖优先,其次是跟这个账号、这把 key 对得上的结论;nil = 还没问到。
    func ownPro(account: String, ownKey: String) -> Bool? {
        if let forced = ownProDebugOverride { return forced }
        guard let v = ownProVerdict, v.matches(fp: LastfmKeyPolicy.fingerprint(ownKey), account: account) else { return nil }
        return v.pro
    }

    /// 账号卡标着「个人 API Key」时调:这个账号、这把 key 的 Pro 结论没有或旧过 `LastfmAccountPro.ttl`,就问 Last.fm 一次
    /// (`LastfmAppKeys.checkAccountPro`,个人 key 被拒时改用内置 key 问)。换了账号或 key 旧结论不认、马上重问。见 12 章决策 104。
    func refreshOwnProIfStale(account: String, ownKey: String) {
        guard !account.isEmpty, !ownKey.isEmpty, ownProDebugOverride == nil, !ownProInFlight else { return }
        let fp = LastfmKeyPolicy.fingerprint(ownKey)
        let failedAt = ownProFailed.flatMap { $0.fp == fp && $0.account.caseInsensitiveCompare(account) == .orderedSame ? $0.at : nil }
        guard LastfmAccountPro.due(cached: ownProVerdict, fp: fp, account: account, lastFailure: failedAt,
                                   force: false, now: Date()) else { return }
        ownProInFlight = true
        Task { [weak self] in
            let pro = await LastfmAppKeys.checkAccountPro(account: account, ownKey: ownKey)
            guard let self else { return }
            self.ownProInFlight = false
            let now = Date()
            guard let pro else {
                self.ownProFailed = (fp, account, now)
                return
            }
            self.ownProFailed = nil
            let verdict = LastfmAccountPro.Verdict(pro: pro, at: now.timeIntervalSince1970, fp: fp, account: account)
            self.ownProVerdict = verdict
            if let data = try? JSONEncoder().encode(verdict) {
                UserDefaults.standard.set(data, forKey: Self.ownProDefaultsKey)
            }
        }
    }

    /// 本机验证用(`debug/lastfm-own-pro`):true = 当作已开通 Pro,false = 当作未开通,nil = 撤掉、交还查到的结论。
    func setOwnProDebugOverride(pro: Bool?) {
        ownProDebugOverride = pro
    }

    /// 本机验证用(`debug/lastfm-key-source`):只换账号卡上标的是哪把 key,不改写入用的 key。
    func setKeySourceDebugOverride(builtin: Bool?) {
        keySourceDebugOverride = builtin
    }

    /// 什么时候问的 Pro 结论(Unix 秒);没有就 nil。`debug/state` 用。
    var builtinProCheckedAt: Double? { builtinProVerdict?.at }

    /// 账号页开着时调:内置 key 的结论没有、或旧过 `builtinProbeInterval`,就问 Last.fm 一次。没登录的用户引擎不用内置 key,
    /// 只有这里会去探;探测只在页面开着时发,不在后台按时跑。
    func probeBuiltinKeyIfStale() {
        guard LastfmAppKeys.builtin != nil, builtinDebugOverride == nil, !builtinProbeInFlight else { return }
        if let v = latestBuiltinVerdict, Date().timeIntervalSince(v.at) < Self.builtinProbeInterval { return }
        builtinProbeInFlight = true
        Task { [weak self] in
            let rejected = await LastfmAppKeys.probeBuiltin()
            guard let self else { return }
            self.builtinProbeInFlight = false
            if let rejected { self.probedBuiltin = (rejected, Date()) }
            self.publishBuiltinKeyState()
        }
    }

    /// 本机验证用(`debug/lastfm-builtin`):true = 内置 key 当作被拒,false = 当作能用,nil = 撤掉。
    func setBuiltinDebugOverride(rejected: Bool?) {
        builtinDebugOverride = rejected
        publishBuiltinKeyState()
    }

    private func publishInfo() {
        let shown = debugOverride ?? fileInfo
        if shown != info { info = shown }
    }

    /// 本机验证用(`debug/lastfm-status`):true = 当作 key 被拒,false = 当作授权失效,nil = 撤掉、交还状态文件。
    /// `key` 是被拒的那把(`own` / `builtin`,nil 同旧文件)。
    func setDebugOverride(keyRejected: Bool?, key: String? = nil) {
        debugOverride = keyRejected.map {
            $0 ? LastfmMirrorStatus.Info(error: 10, message: "Invalid API key - You must be granted a valid key by last.fm", at: 0,
                                         reason: "key_rejected", status: 403, key: key)
               : LastfmMirrorStatus.Info(error: 9, message: "Invalid session key - Please re-authenticate", at: 0,
                                         reason: "session", status: 200)
        }
        publishInfo()
    }

    /// `LastfmMirrorStatus.clear()` 删掉状态文件之后:当场发布「没有错误」,还在飞的那次读(可能读到删之前的文件)作废。
    func noteCleared() {
        readsApplied = readsIssued
        if fileInfo != nil { fileInfo = nil }
        publishInfo()
        if !loaded { loaded = true }
    }
}
