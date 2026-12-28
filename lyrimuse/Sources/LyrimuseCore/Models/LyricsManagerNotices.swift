import Foundation

/// 歌词管理列表一行都没有时说哪一句(11 章决策 218)。
public enum LyricsManagerEmptyState: Equatable, Sendable {
    /// 记录文件在、却读不出来(内容坏了、没有读的权限)。
    case unreadable
    /// 在选着的那一类里没搜到,全部歌曲里有。
    case foundElsewhere
    case filtered
    /// 真的一条记录都没有。
    case noRecords

    /// 读不出来排最前:这时列表是空的,跟筛选、关键词都没关系。
    public static func resolve(unreadable: Bool, foundElsewhere: Bool, filtering: Bool) -> Self {
        if unreadable { return .unreadable }
        if foundElsewhere { return .foundElsewhere }
        return filtering ? .filtered : .noRecords
    }
}

/// 记录文件读出来是什么结果。
public enum LyricsLibraryReadOutcome: Equatable, Sendable {
    case loaded
    /// 文件不存在:新装、还没写过,是空库不是读失败。
    case absent
    case unreadable
    case damaged

    /// `parses`:读到的内容解得开。文件不在时后两项不看。
    public static func resolve(exists: Bool, read: Bool, parses: Bool) -> Self {
        guard exists else { return .absent }
        guard read else { return .unreadable }
        return parses ? .loaded : .damaged
    }

    public var isFailure: Bool { self == .unreadable || self == .damaged }

    /// 从自动备份恢复修得好:内容坏了的,引擎会挪开原文件、重新写一份。读不了的恢复不了——引擎启动时同样读不了,这一场什么都
    /// 不写(`refuseEnrichSavesThisRun`),铺回去的歌词文件也收不进去。
    public var isRestorable: Bool { self == .damaged }

    /// 之后又读得到了,要重启引擎才接得回来:它这一场是从空库跑的,不会自己再读一遍。
    public var needsEngineRestartOnceReadable: Bool { self == .unreadable }
}

/// 删除确认框要说哪几件事(11 章决策 220)。`manual` 是这批里人工修正过的条数,`backup` 是删之前会不会自动备份。
public struct LyricsDeletionNotice: Equatable, Sendable {
    public enum Manual: Equatable, Sendable {
        case none
        /// 删的就是这一条手改过的:`recoverable` 为真时会先备份。
        case thisOne(recoverable: Bool)
        case some(Int)
    }

    public let manual: Manual
    /// 确认框里答应了会先备份,删的时候要照做。
    public let promisesBackup: Bool

    public init(manual: Manual, promisesBackup: Bool) {
        self.manual = manual
        self.promisesBackup = promisesBackup
    }

    public static func resolve(count: Int, manual: Int, backup: Bool) -> Self {
        if count == 1 {
            // 没手改过的单条不提备份:再放一次就重新匹配,不算答应过。
            guard manual > 0 else { return .init(manual: .none, promisesBackup: false) }
            return .init(manual: .thisOne(recoverable: backup), promisesBackup: backup)
        }
        return .init(manual: manual > 0 ? .some(manual) : .none, promisesBackup: backup)
    }
}
