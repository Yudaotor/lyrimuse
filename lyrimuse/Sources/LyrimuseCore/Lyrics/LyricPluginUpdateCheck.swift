import Foundation

// 自定义歌词来源的自动检查更新:查完得出什么结论、记在哪、什么时候轮到哪个来源。下载和比对跟手动「检查更新」是同一条路
// (LyricPluginFetcher、LyricPluginUpdate.outcome);这里只有结果的记账和日程,都不碰网络。见 14 章决策 270。

/// 一次检查更新查出来的结论。
public enum LyricPluginUpdateFinding: Equatable, Sendable {
    case upToDate
    /// 有新版,核对和签名都过了:新版本号、新内容的校验值。
    case available(version: String, sha256: String)
    /// 新内容的签名过不去(签名不对、换了公钥、去掉了公钥)。
    case rejected(LyricPluginSigning.Reason)
    /// 新内容没过核对(清单不合规、不是来源脚本)。
    case invalid
    /// 更新地址上的脚本是别的来源的。
    case differentSource
    /// 没取到。
    case failed(LyricPluginFetchFailure)
    /// 核对用的引擎没跑起来。
    case couldNotCheck

    /// 取到的新内容经 `LyricPluginUpdate.outcome` 判过之后的结论。
    public static func of(_ outcome: LyricPluginUpdate.Outcome, validation: LyricPluginValidation) -> LyricPluginUpdateFinding {
        switch outcome {
        case .upToDate: return .upToDate
        case .invalid: return .invalid
        case .differentSource: return .differentSource
        case .rejected(let reason): return .rejected(reason)
        case .ready: return .available(version: validation.manifest?.version ?? "", sha256: validation.sha256?.lowercased() ?? "")
        }
    }
}

/// 一个来源上一次检查更新的记录:存在它目录里的 `update-check.json`,App 自己读写,引擎不读;来源移除时跟着目录一起删。
/// 时刻都是 unix 秒。
public struct LyricPluginUpdateRecord: Codable, Equatable, Sendable {
    public enum Result: String, Codable, Sendable {
        case upToDate, available, rejected, invalid, differentSource, failed, couldNotCheck
    }

    /// 上一次动手去查的时刻,查没查成都记:一天一次的闸按它算。
    public var attemptedAt: Int64
    /// 最近一次查完的时刻;一次都没查完过时没有,下面几项也没有。
    public var checkedAt: Int64?
    public var result: Result?
    /// `rejected` 时是签名过不去的原因(`LyricPluginSigning.Reason`),`failed` 时是没取到的原因(不带地址)。
    public var detail: String?
    /// `failed` 且对方应答了别的状态码时是那个码。
    public var status: Int?
    /// 查的时候装着的那份的校验值:跟现在装着的不一样,这条结果就不作数了。
    public var installedSHA256: String?
    /// 已知等着装的新版:最近一次查到的那一个。之后没取到(断网、对方出错)的几次不清它;查到已是最新、或者那边的
    /// 内容过不了核对和签名时清掉。
    public var available: Available?

    public struct Available: Codable, Equatable, Sendable {
        public var version: String
        /// 新内容的校验值。
        public var sha256: String
        /// 查到它的时候装着的那份的校验值。
        public var installedSHA256: String

        public init(version: String, sha256: String, installedSHA256: String) {
            self.version = version
            self.sha256 = sha256
            self.installedSHA256 = installedSHA256
        }
    }

    public init(attemptedAt: Int64) { self.attemptedAt = attemptedAt }

    public var attemptedDate: Date { Date(timeIntervalSince1970: TimeInterval(attemptedAt)) }
    public var checkedDate: Date? { checkedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) } }

    /// 动手去查之前先记一笔:只改 `attemptedAt`,上一次的结果留着。
    public static func attempting(previous: LyricPluginUpdateRecord?, now: Date) -> LyricPluginUpdateRecord {
        var record = previous ?? LyricPluginUpdateRecord(attemptedAt: 0)
        record.attemptedAt = Int64(now.timeIntervalSince1970)
        return record
    }

    /// 查完了:把结论记下,连同这时装着的那份的校验值。这一次没取到时,`previous` 里已知等着装的新版留着。
    public static func finished(_ finding: LyricPluginUpdateFinding, previous: LyricPluginUpdateRecord?, installedSHA256: String?,
                                now: Date) -> LyricPluginUpdateRecord {
        let at = Int64(now.timeIntervalSince1970)
        let installed = installedSHA256?.lowercased() ?? ""
        var record = LyricPluginUpdateRecord(attemptedAt: at)
        record.checkedAt = at
        record.installedSHA256 = installed
        switch finding {
        case .upToDate: record.result = .upToDate
        case .available(let version, let sha256):
            record.result = .available
            record.available = Available(version: version, sha256: sha256, installedSHA256: installed)
        case .rejected(let reason):
            record.result = .rejected
            record.detail = reason.rawValue
        case .invalid: record.result = .invalid
        case .differentSource: record.result = .differentSource
        case .failed(let failure):
            record.result = .failed
            record.detail = failure.recordLabel
            if case .status(let code) = failure { record.status = code }
            record.available = previous?.available
        case .couldNotCheck:
            record.result = .couldNotCheck
            record.available = previous?.available
        }
        return record
    }

    /// 这条结果说的还是不是现在装着的那一份(之后装过别的内容就不是了)。
    public func describes(installedSHA256: String?) -> Bool {
        guard result != nil, let then = installedSHA256?.lowercased(), !then.isEmpty else { return false }
        return self.installedSHA256 == then
    }

    /// 记着的结论,只在它说的还是现在装着的那一份时有。
    public func finding(installedSHA256: String?) -> LyricPluginUpdateFinding? {
        guard describes(installedSHA256: installedSHA256), let result else { return nil }
        switch result {
        case .upToDate: return .upToDate
        case .available: return .available(version: available?.version ?? "", sha256: available?.sha256 ?? "")
        case .rejected: return .rejected(LyricPluginSigning.Reason(rawValue: detail ?? "") ?? .badSignature)
        case .invalid: return .invalid
        case .differentSource: return .differentSource
        case .failed: return .failed(LyricPluginFetchFailure(recordLabel: detail ?? "", status: status))
        case .couldNotCheck: return .couldNotCheck
        }
    }

    /// 等着用户去装的那个新版;它是对着现在装着的这一份查到的才算。
    public func pendingUpdate(installedSHA256: String?) -> Available? {
        guard let available, let now = installedSHA256?.lowercased(), !now.isEmpty, available.installedSHA256 == now else { return nil }
        return available
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) -> LyricPluginUpdateRecord? {
        try? JSONDecoder().decode(LyricPluginUpdateRecord.self, from: data)
    }
}

extension LyricPluginFetchFailure {
    /// 记进 `update-check.json` 的写法,不带地址。
    var recordLabel: String { auditLabel }

    init(recordLabel: String, status: Int?) {
        switch recordLabel {
        case "not-https": self = .notHTTPS
        case "malformed": self = .malformed
        case "redirected-elsewhere": self = .redirectedElsewhere
        case "too-large": self = .tooLarge
        case "bad-status": self = .status(status ?? 0)
        default: self = .unreachable
        }
    }
}

extension LyricPluginDirectory {
    public static let updateCheckName = "update-check.json"

    private func updateCheckFile(_ id: String) -> URL { directory(id).appendingPathComponent(Self.updateCheckName) }

    /// 这个来源上一次检查更新的记录;没查过、读不出来时为 nil。
    public func updateRecord(_ id: String) -> LyricPluginUpdateRecord? {
        guard LyricPluginSource.isValidID(id) else { return nil }
        let file = updateCheckFile(id)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return FileIO.read(file).flatMap(LyricPluginUpdateRecord.decode)
    }

    /// 记下这个来源的检查记录。来源的目录不在(已移除)时不写,返回 false。
    @discardableResult
    public func setUpdateRecord(_ record: LyricPluginUpdateRecord, for id: String) -> Bool {
        guard LyricPluginSource.isValidID(id) else { return false }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory(id).path, isDirectory: &isDir), isDir.boolValue,
              let data = try? record.encoded() else { return false }
        return FileIO.write(data, to: updateCheckFile(id))
    }
}

/// 自动检查的日程:哪个来源此刻该查。一次只查一个,几个来源错开。
public enum LyricPluginUpdateSchedule {
    /// 同一个来源两次检查之间至少隔这么久(手动查的也算)。
    public static let interval: TimeInterval = 24 * 60 * 60
    /// App 启动后过这么久才开始自动检查。
    public static let launchDelay: TimeInterval = 3 * 60
    /// 两个来源的自动检查之间隔这么久(检查器那只表的周期)。
    public static let spacing: TimeInterval = 5 * 60
    /// 调试深链能把间隔临时调成的秒数范围(`debug/lyric-plugin-update-spacing`)。
    public static let debugSpacingRange = 5...3600

    /// 检查器那只表的容差:周期的五分之一,最多 30 秒。
    public static func timerTolerance(_ period: TimeInterval) -> TimeInterval { min(30, period / 5) }

    /// 表按 `period` 响时交给 `next` 的 `spacing`:周期减去容差。表两次响之间最少隔这么久;别按周期原数卡,
    /// 晚响的一次后面跟一次准点的会差一点不满周期,那一轮就白过了。见 14 章决策 272。
    public static func timerSpacing(_ period: TimeInterval) -> TimeInterval { period - timerTolerance(period) }

    public struct Source: Equatable, Sendable {
        public var id: String
        /// 它自己的开关(名单里开没开)。
        public var isOn: Bool
        /// 检查更新用的地址(`LyricPluginUpdate.address`),没有时为 nil。
        public var address: String?
        /// 上一次动手去查的时刻,没查过为 nil。
        public var attemptedAt: Date?

        public init(id: String, isOn: Bool, address: String?, attemptedAt: Date?) {
            self.id = id
            self.isOn = isOn
            self.address = address
            self.attemptedAt = attemptedAt
        }
    }

    /// 这个来源此刻该不该自动查:「自动检查更新」和自定义歌词来源的总开关都开着,它自己开着、有更新地址,而且离上一次
    /// 动手去查已满 `interval`。记着的时刻比现在还晚(系统时钟往回拨过)时当作没查过。
    public static func isDue(_ source: Source, now: Date, autoCheck: Bool, masterEnabled: Bool) -> Bool {
        guard autoCheck, masterEnabled, source.isOn, source.address != nil else { return false }
        guard let last = source.attemptedAt, last <= now else { return true }
        return now.timeIntervalSince(last) >= interval
    }

    /// 此刻该查的那一个:该查的里面最久没查的(没查过的最先,同样久按 id)。还在启动后的 `launchDelay` 里、离上一个
    /// 自动检查不到 `spacing`、没有该查的,都返回 nil。
    public static func next(_ sources: [Source], now: Date, autoCheck: Bool, masterEnabled: Bool,
                            launchedAt: Date, lastRunAt: Date?, launchDelay: TimeInterval = Self.launchDelay,
                            spacing: TimeInterval = Self.spacing) -> String? {
        guard now.timeIntervalSince(launchedAt) >= launchDelay else { return nil }
        if let lastRunAt, lastRunAt <= now, now.timeIntervalSince(lastRunAt) < spacing { return nil }
        let due = sources.filter { isDue($0, now: now, autoCheck: autoCheck, masterEnabled: masterEnabled) }
        return due.min { a, b in
            let ta = a.attemptedAt.map { $0 <= now ? $0 : .distantPast } ?? .distantPast
            let tb = b.attemptedAt.map { $0 <= now ? $0 : .distantPast } ?? .distantPast
            return ta == tb ? a.id.utf8.lexicographicallyPrecedes(b.id.utf8) : ta < tb
        }?.id
    }
}
