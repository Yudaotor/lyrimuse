import Foundation
import LyrimuseCore

/// 读引擎落盘的 Last.fm 镜像状态文件(lyrimuse-lastfm-status.json)。
///
/// 只报写入(scrobble、正在播放)这条线的凭据级致命错误,分两类(`reason`):授权失效(session key 被撤销,error 4/9)和 key 被拒
/// (error 10/26、认不出的 403 等,见 `LastfmErrorClassifier`)。引擎写入熔断时写这个文件(见 lyrimuse-engine/lastfm.go 的
/// writeLastfmMirrorStatus),之后提交成功会把它删掉。只读请求被拒不在这里:统计类接口要 key 的所有者订 Pro、scrobble 免 Pro,
/// 那条线看 lyrimuse-lastfm-keys.json(`LastfmMirrorStatusWatcher.keyHealth`)。旧版引擎读取路径写的那份(`by` 是 `read`)不认。
/// App 侧读到它就把账号卡渲染成红标,文案按 `keyRejected` 分 —— 没有这条通道的话,scrobble 全停时界面照样一片绿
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
        /// 谁写的:`writer`;旧版引擎的读取路径写 `read`(不认)。
        var by: String?

        /// key 被拒(要订阅 Last.fm Pro),不是授权失效。没有 `reason` 的旧文件按 error 码判。
        var keyRejected: Bool {
            LastfmErrorClassifier.statusFileKeyRejected(reason: reason, error: error, status: status, message: message)
        }

        /// 被拒的是内置 key。
        var builtinKeyRejected: Bool { keyRejected && key == LastfmAppKeys.builtinSource }

        /// 写入用的个人 key 被拒、构建里有内置 key:重新登录(用内置 key 换 session)就能继续写。
        var ownKeyNeedsRelogin: Bool { keyRejected && !builtinKeyRejected && LastfmAppKeys.builtin != nil }

        /// by 是它的状态文件不认:老版本引擎读取路径留下的(引擎启动时也会撤掉)。
        static let legacyReadTag = "read"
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
        let mtime = FileIO.modificationDate(url)
        guard let mtime else {
            cachedMTime = nil
            cached = nil
            return nil
        }
        if mtime == cachedMTime { return cached }
        cachedMTime = mtime
        let decoded = FileIO.decodeJSON(Info.self, from: url)
        cached = decoded?.by == Info.legacyReadTag ? nil : decoded
        return cached
    }

    private static let retryURL = LyrimusePaths.configFile(LastfmRetryQueue.fileName)
    nonisolated(unsafe) private static var retryMTime: Date?
    nonisolated(unsafe) private static var retryCached: [LastfmRetryQueue.Entry] = []

    /// 引擎待重发队列里的条目;文件不在(常态)是空。按 mtime 缓存,同 `current`,只由观察器在后台读。
    static var retryEntries: [LastfmRetryQueue.Entry] {
        lock.lock()
        defer { lock.unlock() }
        let mtime = FileIO.modificationDate(retryURL)
        guard let mtime else {
            retryMTime = nil
            retryCached = []
            return []
        }
        if mtime == retryMTime { return retryCached }
        retryMTime = mtime
        retryCached = LastfmRetryQueue.decode(FileIO.read(retryURL))
        return retryCached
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
    /// 侧栏提示判积压用的待重发队列:有调试覆盖时是覆盖值,否则是引擎队列文件里读到的。
    @Published private(set) var retryQueue: [LastfmRetryQueue.Entry] = []
    private var fileRetryQueue: [LastfmRetryQueue.Entry] = []
    /// 当前账号名下积压的待重发条数(`LastfmRetryQueue.backlog`:最早一条排了 30 分钟以上时是全部条数,否则 0)。侧栏提示
    /// (`LastfmAccountAlertStore`)和页头 / 菜单栏底栏的状态(`destinationStatus` 的 `lastfmBacklog`)读这同一份。
    var scrobbleBacklog: Int {
        LastfmRetryQueue.backlog(retryQueue, user: lastfmDisplayName(config: ConfigStore.shared), now: Date())
    }
    /// `debug/lastfm-retry` 盖上去的那一份;nil = 没盖。不落盘,App 重启即撤。
    private(set) var retryDebugOverride: [LastfmRetryQueue.Entry]?

    /// 内置 key 能不能用来登录(auth.getToken / getSession,跟 scrobble 同在免 Pro 的那组方法里),账号页按它给「登录 Last.fm」
    /// 还是「使用自己的 API Key」。不另外探:登录第一步就是 auth.getToken,点「登录」被拒时当场报错、记成 `rejected`,
    /// `builtinLoginRecheck` 之后回到 `unknown` 再给登录按钮。只读接口被拒不算(那条线是 `keyHealth`)。见 12 章决策 110。
    enum BuiltinKeyState: Equatable { case absent, unknown, ok, rejected }
    @Published private(set) var builtinKeyState: BuiltinKeyState = LastfmAppKeys.builtin == nil ? .absent : .unknown
    /// 最近一次用内置 key 登录的结论(`noteBuiltinLogin`)。
    private var builtinLogin: (rejected: Bool, at: Date)?
    /// `debug/lastfm-builtin` 盖上去的:true = 当作被拒,false = 当作能用,nil = 没盖。
    private var builtinDebugOverride: Bool?
    /// 登录被拒的结论多久之后不再算数。
    static let builtinLoginRecheck: TimeInterval = 600

    /// 引擎写的 lyrimuse-lastfm-keys.json:每把 key 只读请求的结论。统计类功能处的「需要 Pro」说明、账号卡的 Pro 状态读它。
    @Published private(set) var keyHealth: [String: LastfmKeyHealth] = [:]
    /// `debug/lastfm-reads` 盖上去的只读请求结论;nil = 没盖。
    @Published private(set) var readsDebugOverride: LastfmKeyPolicy.ReadBlock?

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
    /// `debug/lastfm-link?state=disconnected` 盖上去的:Last.fm 页当作没连接来画(不动配置、不断开,打卡照常)。
    @Published private(set) var connectionDebugHidden = false
    static let builtinProDefaultsKey = "np:lastfmBuiltinPro"

    /// 内置 key 已开通 Pro 时页头写的到期日(镜像上的发布文件,`LastfmBuiltinProTerm`);调试覆盖盖着时是它。nil = 没有。
    @Published private(set) var builtinProTerm: LastfmBuiltinProTerm.Term?
    /// 读到的那份,落在偏好里跨启动沿用;上次读(读到或确认没有)的时刻、上次没读成的时刻。
    private var fetchedBuiltinProTerm: LastfmBuiltinProTerm.Term?
    private var builtinProTermFetchedAt: Date?
    private var builtinProTermFailedAt: Date?
    private var builtinProTermInFlight = false
    /// `debug/lastfm-builtin-pro?state=pro&until=…` 盖上去的到期日;nil = 没盖。
    private var builtinProTermDebugOverride: LastfmBuiltinProTerm.Term?
    static let builtinProTermDefaultsKey = "np:lastfmBuiltinProTerm"

    /// 用个人 key 时已连接账号开没开通 Pro,问到的结论(跟内置 key 所属账号那份分开存,`ownProDefaultsKey`);账号卡按
    /// 现在的账号和 key 用 `ownPro(account:ownKey:)` 认。
    @Published private(set) var ownProVerdict: LastfmAccountPro.Verdict?
    /// 上一次没问成的是哪个账号、哪把 key、什么时候;换了账号或 key 不用等重试间隔。
    private var ownProFailed: (fp: String, account: String, at: Date)?
    private var ownProInFlight = false
    /// `debug/lastfm-own-pro` 盖上去的:true = 当作已开通,false = 当作未开通,nil = 没盖。
    @Published private(set) var ownProDebugOverride: Bool?
    static let ownProDefaultsKey = "np:lastfmOwnPro"

    private lazy var poller = HiddenAwarePoller(.lastfmMirror) { [weak self] in self?.refresh() }
    /// 派出的那次后台读还没回来;没回来就不再派(磁盘卡住时不堆积)。
    private var readInFlight = false
    /// 每次后台读按派出顺序编号,只采用比已采用的更新的那次;`noteCleared` 把还在飞的那次作废。
    private var readsIssued = 0
    private var readsApplied = 0

    private init() {
        poller.start()
        if let data = UserDefaults.standard.data(forKey: Self.builtinProDefaultsKey) {
            builtinProVerdict = try? JSONDecoder().decode(LastfmAccountPro.Verdict.self, from: data)
        }
        publishBuiltinPro()
        if let data = UserDefaults.standard.data(forKey: Self.builtinProTermDefaultsKey),
           let term = try? JSONDecoder().decode(LastfmBuiltinProTerm.Term.self, from: data) {
            fetchedBuiltinProTerm = term
            builtinProTermFetchedAt = Date(timeIntervalSince1970: term.fetchedAt)
        }
        publishBuiltinProTerm()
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
            let retry = LastfmMirrorStatus.retryEntries
            await self?.finishRead(latest, keys: keys, retry: retry, read: read)
        }
    }

    private func finishRead(_ latest: LastfmMirrorStatus.Info?, keys: [String: LastfmKeyHealth],
                            retry: [LastfmRetryQueue.Entry], read: Int) {
        readInFlight = false
        guard read > readsApplied else { return }
        readsApplied = read
        if latest != fileInfo { fileInfo = latest }
        fileRetryQueue = retry
        publishRetryQueue()
        if keys != keyHealth {
            let wasRejected = engineBuiltinReadRejected
            keyHealth = keys
            // 内置 key 的只读请求从被拒恢复(多半是刚开通 Pro):下一次不管缓存先问一次 Pro 状态。
            if wasRejected, !engineBuiltinReadRejected { builtinProForce = true }
        }
        publishBuiltinKeyState()
        publishInfo()
        if !loaded { loaded = true }
    }

    /// 引擎记的内置 key 只读请求被拒。
    private var engineBuiltinReadRejected: Bool {
        guard let b = LastfmAppKeys.builtin else { return false }
        return LastfmKeyPolicy.readRejected(b.key, role: LastfmKeyPolicy.builtinRole, health: keyHealth)
    }

    private func publishBuiltinKeyState() {
        let state: BuiltinKeyState
        if LastfmAppKeys.builtin == nil {
            state = .absent
        } else if let forced = builtinDebugOverride {
            state = forced ? .rejected : .ok
        } else if let v = builtinLogin, !v.rejected || Date().timeIntervalSince(v.at) < Self.builtinLoginRecheck {
            state = v.rejected ? .rejected : .ok
        } else {
            state = .unknown
        }
        if state != builtinKeyState { builtinKeyState = state }
    }

    /// 用内置 key 登录的结论:`LastfmConnectController` 在 auth.getToken / getSession 回来时调,被拒的是 key 才记 `rejected`。
    func noteBuiltinLogin(rejected: Bool) {
        builtinLogin = (rejected, Date())
        publishBuiltinKeyState()
    }

    /// 只读请求此刻有没有能用的 key(`LastfmKeyPolicy.readBlock`),`debug/lastfm-reads` 盖着时用它。`ownKey` 是只读请求先用的
    /// 个人 key(同 `LastfmStatsService` 挑 key 那一处)。
    func readBlock(ownKey: String) -> LastfmKeyPolicy.ReadBlock {
        readsDebugOverride ?? LastfmKeyPolicy.readBlock(own: ownKey, builtin: LastfmAppKeys.builtin?.key, health: keyHealth)
    }

    /// 内置 key / 个人 key 的只读请求被拒(账号卡当作未开通 Pro)。`debug/lastfm-reads` 盖着时按它说的那一把。
    var builtinReadsRejected: Bool {
        if let forced = readsDebugOverride { return forced.blocked && (forced.builtin || forced.builtinAlsoRejected) }
        return engineBuiltinReadRejected
    }

    func ownReadsRejected(ownKey: String) -> Bool {
        if let forced = readsDebugOverride { return (forced.blocked && !forced.builtin) || forced.fallback }
        return LastfmKeyPolicy.readRejected(ownKey, role: LastfmKeyPolicy.ownRole, health: keyHealth)
    }

    /// 本机验证用(`debug/lastfm-reads`):当作只读请求全被拒(`builtin` 说是哪一把)/ 个人 key 被拒改用内置的 / 都能用;
    /// nil = 撤掉、交还引擎的结论。
    func setReadsDebugOverride(_ block: LastfmKeyPolicy.ReadBlock?) {
        readsDebugOverride = block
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

    /// 账号卡标着「内置 API Key」时调:Pro 结论没有、旧过 `LastfmAccountPro.ttl`、或内置 key 的只读请求刚从被拒恢复,
    /// 就问 Last.fm 一次(`LastfmAppKeys.checkBuiltinPro`)。被拒记成未开通 Pro。见 12 章决策 104、110。
    func refreshBuiltinProIfStale() {
        refreshBuiltinProTermIfStale()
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
            case .rejected:
                // user.getInfo 是统计类接口,被拒说明内置 key 所属账号没开通 Pro;记成未开通,不当成 key 不能登录。
                self.builtinProForce = false
                self.builtinProFailedAt = nil
                let verdict = LastfmAccountPro.Verdict(pro: false, at: now.timeIntervalSince1970, fp: fp, account: account)
                self.builtinProVerdict = verdict
                if let data = try? JSONEncoder().encode(verdict) {
                    UserDefaults.standard.set(data, forKey: Self.builtinProDefaultsKey)
                }
            case nil:
                self.builtinProFailedAt = now
            }
            self.publishBuiltinKeyState()
            self.publishBuiltinPro()
            self.refreshBuiltinProTermIfStale()
        }
    }

    /// 内置 key 已开通 Pro 时读一次镜像上的到期日文件,跟 Pro 查询同频(`LastfmBuiltinProTerm.due`)。只发一个不带任何
    /// 用户信息的 GET。读到落偏好;文件没有或格式不对清掉旧的;没读成沿用旧的,10 分钟后再试。见 12 章决策 205。
    private func refreshBuiltinProTermIfStale() {
        guard builtinPro == true, builtinProTermDebugOverride == nil, !builtinProTermInFlight,
              LastfmBuiltinProTerm.due(lastFetch: builtinProTermFetchedAt, lastFailure: builtinProTermFailedAt, now: Date())
        else { return }
        builtinProTermInFlight = true
        Task { [weak self] in
            let answer = await LastfmAppKeys.fetchBuiltinProTerm()
            guard let self else { return }
            self.builtinProTermInFlight = false
            let now = Date()
            switch answer {
            case let .published(term):
                self.builtinProTermFailedAt = nil
                self.builtinProTermFetchedAt = now
                self.fetchedBuiltinProTerm = term
                if let data = try? JSONEncoder().encode(term) {
                    UserDefaults.standard.set(data, forKey: Self.builtinProTermDefaultsKey)
                }
            case .absent:
                self.builtinProTermFailedAt = nil
                self.builtinProTermFetchedAt = now
                self.fetchedBuiltinProTerm = nil
                UserDefaults.standard.removeObject(forKey: Self.builtinProTermDefaultsKey)
            case nil:
                self.builtinProTermFailedAt = now
            }
            self.publishBuiltinProTerm()
        }
    }

    private func publishBuiltinProTerm() {
        let shown = builtinProTermDebugOverride ?? fetchedBuiltinProTerm
        if shown != builtinProTerm { builtinProTerm = shown }
    }

    /// 本机验证用(`debug/lastfm-builtin-pro`):true = 当作已开通 Pro,false = 当作未开通,nil = 撤掉、交还查到的结论。
    /// `term` 是同一条链接带的到期日(只跟 true 一起来),nil = 用读到的那份。
    func setBuiltinProDebugOverride(pro: Bool?, term: LastfmBuiltinProTerm.Term? = nil) {
        builtinProDebugOverride = pro
        builtinProTermDebugOverride = pro == true ? term : nil
        publishBuiltinPro()
        publishBuiltinProTerm()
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

    /// 本机验证用(`debug/lastfm-link`):true = Last.fm 页当作没连接,false = 交还。
    func setConnectionDebugHidden(_ hidden: Bool) {
        connectionDebugHidden = hidden
    }

    /// 什么时候问的 Pro 结论(Unix 秒);没有就 nil。`debug/state` 用。
    var builtinProCheckedAt: Double? { builtinProVerdict?.at }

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

    private func publishRetryQueue() {
        let shown = retryDebugOverride ?? fileRetryQueue
        if shown != retryQueue { retryQueue = shown }
    }

    /// 本机验证用(`debug/lastfm-retry`):当作当前账号名下有 `count` 首、最早一首 `minutes` 分钟前入队的待重发收听;nil = 撤掉、
    /// 交还引擎的队列文件。只改 App 内存里那一份,不写队列文件、不碰引擎。
    func setRetryDebugOverride(count: Int?, minutes: Int = 0) {
        retryDebugOverride = count.map { n in
            let user = lastfmDisplayName(config: ConfigStore.shared)
            let queued = Int64(Date().timeIntervalSince1970) - Int64(minutes) * 60
            return (0..<n).map { i in LastfmRetryQueue.Entry(user: user, queuedAt: queued + Int64(i)) }
        }
        publishRetryQueue()
    }

    /// `LastfmMirrorStatus.clear()` 删掉状态文件之后:当场发布「没有错误」,还在飞的那次读(可能读到删之前的文件)作废。
    func noteCleared() {
        readsApplied = readsIssued
        if fileInfo != nil { fileInfo = nil }
        publishInfo()
        if !loaded { loaded = true }
    }
}
