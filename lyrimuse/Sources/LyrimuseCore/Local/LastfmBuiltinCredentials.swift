import CryptoKit
import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 发版构建放进 .app 的内置 Last.fm API key(`Contents/Resources/lastfm-app.dat`,lyrimuse/scripts/lastfm-app-blob.py 写)。
/// 文件是轻度混淆、不是加密:base64 的「v1\n<key>\n<secret>[\n<account>]」异或一段 SHA-256 密钥流,`account` 是这把 key
/// 所属的 Last.fm 账号(可省)。三处解码要一致:这里、引擎 lastfmbuiltin.go、生成脚本(两边单测解同一组向量)。见 12 章决策 104。
public enum LastfmBuiltinCredentials {
    public static let resourceName = "lastfm-app"
    public static let resourceExtension = "dat"
    static let maskSeed = "me.yudaotor.lyrimuse/lastfm-app"
    /// 文件里没写账号时,内置 key 所属的 Last.fm 账号。账号名不是秘密。
    public static let defaultAccount = "KhalilChan3"

    public struct Pair: Equatable, Sendable {
        public let key: String
        public let secret: String
        /// key 所属的 Last.fm 账号;只有内置 key 文件里写了才有。
        public let account: String?
        public init(key: String, secret: String, account: String? = nil) {
            self.key = key
            self.secret = secret
            self.account = account
        }
    }

    static func mask(_ count: Int) -> [UInt8] {
        var out: [UInt8] = []
        var i = 0
        while out.count < count {
            out.append(contentsOf: SHA256.hash(data: Data("\(maskSeed):\(i)".utf8)))
            i += 1
        }
        return Array(out.prefix(count))
    }

    /// 解不出来(格式不对、被截断、没混淆的明文)返回 nil。
    public static func decode(_ data: Data) -> Pair? {
        guard let text = String(data: data, encoding: .utf8),
              let decoded = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        var raw = [UInt8](decoded)
        let m = mask(raw.count)
        for i in raw.indices { raw[i] ^= m[i] }
        guard let plain = String(bytes: raw, encoding: .utf8) else { return nil }
        let parts = plain.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 || parts.count == 4, parts[0] == "v1", parts[1...].allSatisfy({ !$0.isEmpty }),
              !parts[1...].joined().contains(where: \.isWhitespace) else { return nil }
        return Pair(key: parts[1], secret: parts[2], account: parts.count == 4 ? parts[3] : nil)
    }

    /// 单测造文件用,跟生成脚本的 encode 同一个算法。
    public static func encode(key: String, secret: String, account: String? = nil) -> String {
        var plain = [UInt8]("v1\n\(key)\n\(secret)\(account.map { "\n\($0)" } ?? "")".utf8)
        let m = mask(plain.count)
        for i in plain.indices { plain[i] ^= m[i] }
        return Data(plain).base64EncodedString()
    }
}

/// lyrimuse-lastfm-keys.json(引擎写,lastfmkeystate.go)里一把 key 的结论,键是 `own` / `builtin`。
public struct LastfmKeyHealth: Decodable, Equatable, Sendable {
    public let state: String
    public let at: Int64
    public let checked: Int64
    public var error: Int?
    public var status: Int?
    /// key 的 SHA-256 前 8 位十六进制;跟现在这把对不上的结论不认。
    public var fp: String?

    public init(state: String, at: Int64, checked: Int64, error: Int? = nil, status: Int? = nil, fp: String? = nil) {
        self.state = state
        self.at = at
        self.checked = checked
        self.error = error
        self.status = status
        self.fp = fp
    }

    public var rejected: Bool { state == "rejected" }
}

/// 只读请求用哪把 key:用户自己的 key 优先;它被拒、内置的没被拒就用内置的,内置的也在被拒就仍用自己的。写入不走这里:
/// session 只能配换它的那把 key 签名。App 侧(`readKey`)只看结论、不看歇了多久:结论文件只有引擎写,个人 key 恢复没恢复
/// 由引擎到点那一次真实请求去探,App 自己不探;引擎 lastfmReadKey 歇满 `recheck` 就再试个人 key。判据跟 `readBlock` 的
/// `fallback` 一致,统计页「已改用内置 Key」说的就是 App 实际用的那把。见 12 章决策 117。
public enum LastfmKeyPolicy {
    public static let ownRole = "own"
    public static let builtinRole = "builtin"
    /// 同引擎 lastfmKeyRecheck。
    public static let recheck: TimeInterval = 3600

    public static func fingerprint(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    public static func readKey(own: String, builtin: String?, health: [String: LastfmKeyHealth]) -> String {
        guard let builtin, !builtin.isEmpty else { return own }
        if own.isEmpty || own == builtin { return builtin }
        if readRejected(own, role: ownRole, health: health), !readRejected(builtin, role: builtinRole, health: health) {
            return builtin
        }
        return own
    }

    /// App 自己的只读请求撞上个人 key 被拒(`rejectedAt`,key 指纹 `fp`)叠到结论上:那一次比结论里个人 key 的结论新、又没过
    /// `recheck`,就当个人 key 被拒。结论文件只有引擎写,引擎没发只读请求时它不知道。纯函数。
    public static func overlayOwnRejection(_ health: [String: LastfmKeyHealth], own: String,
                                           rejectedAt: (fp: String, at: Date)?, now: Date) -> [String: LastfmKeyHealth] {
        // 指纹(一次 SHA-256)最后算:每次挑 key 都走这里,绝大多数时候根本没有被拒的记录。
        guard !own.isEmpty, let r = rejectedAt, now.timeIntervalSince(r.at) < recheck, r.fp == fingerprint(own) else { return health }
        let fp = r.fp
        let at = Int64(r.at.timeIntervalSince1970)
        if let h = health[ownRole], h.fp == fp, h.checked >= at { return health }
        var out = health
        out[ownRole] = LastfmKeyHealth(state: "rejected", at: at, checked: at, fp: fp)
        return out
    }

    /// 结论里会改变「哪把 key 能读」的部分:各角色的 state 和指纹。`checked` 每隔一阵刷新一次,不算变。
    /// 设置页 Last.fm 那张卡按它重算「N 条收听状态未知」。
    public static func verdictSignature(_ health: [String: LastfmKeyHealth]) -> [String: String] {
        health.mapValues { "\($0.state)|\($0.fp ?? "")" }
    }

    /// App 的只读请求被拒、要不要换内置 key 重发一次:被拒的不是内置那把、这一次还没换过、有能换的内置 key
    /// (`builtinFallback`,结论里它没被拒)、没盖 `debug/lastfm-reads`(`overridden`)。交回要换的那把,nil = 不换。
    /// 统计请求和喜欢状态 / 喜欢列表共用,两边口径一致。见 12 章决策 117。
    public static func readRetryKey(rejectedKey: String, builtinFallback: String?, alreadyRetried: Bool, overridden: Bool) -> String? {
        guard !alreadyRetried, !overridden, let b = builtinFallback, !b.isEmpty, rejectedKey != b else { return nil }
        return b
    }

    /// 引擎记的结论里这把 key 的只读请求被拒(不看歇了多久,只读请求成功一次才撤)。
    public static func readRejected(_ key: String, role: String, health: [String: LastfmKeyHealth]) -> Bool {
        guard !key.isEmpty, let h = health[role], h.fp == fingerprint(key) else { return false }
        return h.rejected
    }

    /// 只读请求(统计、榜单、最近记录、喜欢列表、简介兜底)此刻是不是没有能用的 key。`builtin`:只读请求只走内置 key
    /// (没填个人 key,或个人 key 就是内置那把),说明写内置 key 未开通 Pro;否则写个人 key。写入不看这里:scrobble 那组方法
    /// 免 Pro,写入那条线看状态文件。见 12 章决策 110、115。
    public struct ReadBlock: Equatable, Sendable {
        public let blocked: Bool
        public let builtin: Bool
        /// 个人 key 被拒、内置的没被拒:没停,只读请求改用内置 key。
        public let fallback: Bool
        /// 个人 key 被拒、构建里的内置 key 也被拒(`blocked` 且不是只走内置 key 时):换回内置 key 同样读不通。
        public let builtinAlsoRejected: Bool

        public init(blocked: Bool, builtin: Bool, fallback: Bool = false, builtinAlsoRejected: Bool = false) {
            self.blocked = blocked
            self.builtin = builtin
            self.fallback = fallback
            self.builtinAlsoRejected = builtinAlsoRejected
        }

        public static let clear = ReadBlock(blocked: false, builtin: false)
    }

    /// 能用的 key(个人的、内置的)在结论里都是被拒才算没有能用的:个人 key 被拒而内置的没被拒时,引擎下一次只读请求就换内置的(`fallback`)。
    public static func readBlock(own: String, builtin: String?, health: [String: LastfmKeyHealth]) -> ReadBlock {
        let builtinKey = builtin.flatMap { $0.isEmpty ? nil : $0 }
        if own.isEmpty || own == builtinKey {
            guard let b = builtinKey else { return .clear }
            return ReadBlock(blocked: readRejected(b, role: builtinRole, health: health), builtin: true)
        }
        let ownRejected = readRejected(own, role: ownRole, health: health)
        guard let b = builtinKey else { return ReadBlock(blocked: ownRejected, builtin: false) }
        let builtinRejected = readRejected(b, role: builtinRole, health: health)
        return ReadBlock(blocked: ownRejected && builtinRejected, builtin: false,
                         fallback: ownRejected && !builtinRejected, builtinAlsoRejected: ownRejected && builtinRejected)
    }

    /// 统计这边的只读请求此刻歇着、一个都不发:引擎结论里能用的 key 都被拒(`engineBlocked`;引擎歇满 `recheck` 自己去探,读通就撤),
    /// 或这边的请求被拒(`rejectedByRequestAt`)还不到 `recheck`,到点放出去的那一个就是探测,还被拒就从那一刻再歇一轮。
    /// 盖着 `debug/lastfm-reads`(`overridden`)时这边请求的真实结果不算。时钟回拨(那一刻在未来)按没歇算。见 12 章决策 168。纯函数。
    public static func readsPaused(engineBlocked: Bool, rejectedByRequestAt: Date?, overridden: Bool, now: Date) -> Bool {
        if engineBlocked { return true }
        guard !overridden, let at = rejectedByRequestAt else { return false }
        let age = now.timeIntervalSince(at)
        return age >= 0 && age < recheck
    }

    /// 一轮只读请求(那年今日、历史同步、热力图上点开的那一天)没拿全时算什么:`answered` 个回来了、计划 `planned` 个。
    /// 没回来的赶上只读请求被拒(`readsRejected`,要 Pro)是 `paused`:不记失败、不占 TTL,界面写要 Pro 的说明,读通后照常再取;
    /// 否则是 `failed`(界面写未响应、给重试)。见 12 章决策 168。纯函数。
    public enum ReadRound: Equatable, Sendable {
        case complete, paused, failed

        public static func classify(answered: Int, planned: Int, readsRejected: Bool) -> ReadRound {
            if answered >= planned { return .complete }
            return readsRejected ? .paused : .failed
        }
    }

    /// 统计这边按首发的只读请求(`track.getinfo` 取收听次数、封面)在 key 被拒后歇多久(只在内存):被拒就歇 `recheck`,
    /// 期间不发;问成了(有应答或明确没有)撤掉。按「账号|key」认:换了账号或 key 的请求不算歇着,它被拒时改记它。
    /// 别的失败(超时、限速重试用完)不在这里记,调用处照旧下一轮重问。见 12 章决策 119。纯值类型,selftest 覆盖。
    public struct RejectionHold: Sendable {
        private var holder = ""
        private var until: Date?

        public init() {}

        public func held(_ holder: String, now: Date) -> Bool {
            guard holder == self.holder, let until else { return false }
            return now < until
        }

        public mutating func noteRejected(_ holder: String, now: Date) {
            self.holder = holder
            until = now.addingTimeInterval(recheck)
        }

        public mutating func noteAnswered(_ holder: String) {
            guard holder == self.holder else { return }
            until = nil
        }
    }
}

/// 一个 Last.fm 账号有没有订阅 Pro:查 `user.getInfo`(只读、不签名),看应答里的 `subscriber`。账号卡查两份、分开缓存:
/// 内置 key 所属账号,和用自己 key 的用户自己的账号(key 的所有者不是 Pro 就停用)。结论缓存 `ttl`,没问成的
/// `retryAfterFailure` 之后再问。见 12 章决策 104。
public enum LastfmAccountPro {
    public struct Verdict: Codable, Equatable, Sendable {
        public let pro: Bool
        /// 问到的时刻(Unix 秒)。
        public let at: Double
        /// 这把 key 的指纹(`LastfmKeyPolicy.fingerprint`)和查的账号;换了 key 或账号的旧结论不认。
        public let fp: String
        public let account: String

        public init(pro: Bool, at: Double, fp: String, account: String) {
            self.pro = pro
            self.at = at
            self.fp = fp
            self.account = account
        }

        public func matches(fp: String, account: String) -> Bool {
            self.fp == fp && self.account.caseInsensitiveCompare(account) == .orderedSame
        }
    }

    public static let ttl: TimeInterval = 6 * 3600
    public static let retryAfterFailure: TimeInterval = 600

    /// `user.getInfo` 应答里的 `subscriber`(`"1"` / `"0"`,也认数字和布尔);没有这个字段返回 nil。
    public static func subscriber(fromUserInfo data: Data) -> Bool? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let user = root["user"] as? [String: Any] else { return nil }
        switch user["subscriber"] {
        case let s as String: return s == "1" ? true : s == "0" ? false : nil
        case let n as NSNumber: return n.intValue != 0
        default: return nil
        }
    }

    /// 该不该再问一次:对得上的结论没有或旧过 `ttl`,且离上一次没问成已过 `retryAfterFailure`。`force` 跳过 `ttl`(内置 key 刚从被拒恢复)。
    public static func due(cached: Verdict?, fp: String, account: String, lastFailure: Date?, force: Bool, now: Date) -> Bool {
        if let lastFailure, now.timeIntervalSince(lastFailure) < retryAfterFailure { return false }
        guard !force, let cached, cached.matches(fp: fp, account: account) else { return true }
        return now.timeIntervalSince1970 - cached.at >= ttl
    }
}

/// 已连接账号卡副标题里标的那把 key 和它的 Pro 状态:「个人 API Key」或「内置 API Key」。内置的看 key 所属账号,
/// 个人的看已连接的账号。
public enum LastfmKeyBadge: Equatable, Sendable {
    case own(Pro)
    case builtin(Pro)

    public enum Pro: Equatable, Sendable {
        /// 这把 key 被拒:页头已有状态,这里不再写 Pro 状态。
        case rejected
        case pro
        case notPro
        /// 还没问到。
        case unknown
    }

    public var pro: Pro {
        switch self {
        case let .own(p), let .builtin(p): return p
        }
    }

    /// session 是内置 key 换的(`builtin`),或自己填的 key 就是内置的那把,算内置。`builtinRejected` / `ownRejected` 是写入那条线
    /// 被拒(页头已有状态)。`builtinReadsRejected` / `ownReadsRejected` 是这把 key 的只读请求被拒:统计类接口要 key 的所有者订 Pro,
    /// 被拒就当未开通,压过缓存里问到的结论。
    public static func current(sessionSource: String, ownKey: String, builtinKey: String?,
                               builtinRejected: Bool, builtinPro: Bool?,
                               ownRejected: Bool, ownPro: Bool?,
                               builtinReadsRejected: Bool = false, ownReadsRejected: Bool = false) -> LastfmKeyBadge {
        let isBuiltin = sessionSource == LastfmKeyPolicy.builtinRole
            || (!ownKey.isEmpty && builtinKey.map { $0 == ownKey } == true)
        return isBuiltin ? .builtin(pro(rejected: builtinRejected, builtinReadsRejected ? false : builtinPro))
            : .own(pro(rejected: ownRejected, ownReadsRejected ? false : ownPro))
    }

    /// 页头 key 那行小字带不带「赞助」:标的是内置 key 且它没开通 Pro(只读被拒或写入 / 登录被拒),或已开通
    /// (有没有到期日都带),统计、榜单两段顶部又没有要 Pro 的说明卡(`statsNeedPro`,
    /// 赞助入口在卡上)。个人 key 查的是已连接账号自己,不带。见 12 章决策 104、174 和 12 章决策 207。
    public func showsSponsorLink(statsNeedPro: Bool) -> Bool {
        !statsNeedPro && (self == .builtin(.notPro) || self == .builtin(.rejected) || self == .builtin(.pro))
    }

    /// 页头「赞助」前那颗 ⓘ 的浮层写哪一种说明:跟「赞助」同进同出(`showsSponsorLink`),不带「赞助」时为 nil。
    /// 已开通写赞助付的订阅和到期后怎样,未开通写还没开通,写入被拒写 Last.fm 暂停接收。见 12 章决策 208。
    public func sponsorNote(statsNeedPro: Bool) -> SponsorNote? {
        guard showsSponsorLink(statsNeedPro: statsNeedPro) else { return nil }
        switch pro {
        case .pro: return .pro
        case .rejected: return .rejected
        case .notPro, .unknown: return .notPro
        }
    }

    public enum SponsorNote: Equatable, Sendable {
        case pro
        case notPro
        case rejected
    }

    private static func pro(rejected: Bool, _ pro: Bool?) -> Pro {
        if rejected { return .rejected }
        switch pro {
        case true?: return .pro
        case false?: return .notPro
        case nil: return .unknown
        }
    }
}
