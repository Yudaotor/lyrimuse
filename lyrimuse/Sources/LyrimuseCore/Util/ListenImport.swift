import Foundation

/// ListenBrainz 页「规则」段「从文件导入」那一行(App `ListenImportService`,引擎 `sync-listens -dir lfm2lb -file`,listenimportfile.go):
/// 读用户自己从 Last.fm 导出的收听记录文件(lastfm.ghan.nl、lastfmstats.com 导出的 JSON 或 CSV),只把 ListenBrainz 上还没有的补交过去,判重同「从 Last.fm 同步」。
/// 见 12 章决策 171。

/// 引擎读不了文件时报的原因(`fileError`)。认不出的码按 `unrecognized`。
public enum ListenImportFileError: String, Sendable, CaseIterable {
    case unreadable
    case tooLarge = "too_large"
    case unrecognized
    case lovedTracks = "loved_tracks"
    case empty

    public init(code: String) {
        self = ListenImportFileError(rawValue: code) ?? .unrecognized
    }
}

/// 预览(空跑)的结果。`already`:ListenBrainz 上已有的(同一秒或近邻认领上的)加本机交过、台账里记着的。
public struct ListenImportPreview: Equatable, Sendable {
    public var listens: Int
    public var eligible: Int
    public var already: Int
    public var oldest: Int64
    public var newest: Int64
    public var blocked: String?
    public var fileError: ListenImportFileError?
    public var aborted: String?
    public var servicesUnknown: Bool

    public init(listens: Int = 0, eligible: Int = 0, already: Int = 0, oldest: Int64 = 0, newest: Int64 = 0, blocked: String? = nil,
                fileError: ListenImportFileError? = nil, aborted: String? = nil, servicesUnknown: Bool = false) {
        self.listens = listens
        self.eligible = eligible
        self.already = already
        self.oldest = oldest
        self.newest = newest
        self.blocked = blocked
        self.fileError = fileError
        self.aborted = aborted
        self.servicesUnknown = servicesUnknown
    }
}

public enum ListenImportRowState: Equatable, Sendable {
    /// 还没选文件。
    case idle
    /// 预览中:解析文件、读 ListenBrainz 那一段(`read` = 已读到的条数)、判重。
    case reading(read: Int)
    /// 预览没跑成;`reason` 是引擎的英文短句(读 ListenBrainz 失败、历史太长),nil = 子命令没跑起来或输出解不开。
    case loadFailed(reason: String?)
    case fileError(ListenImportFileError)
    /// ListenBrainz 网站开着 Last.fm 导入:不补交,同「从 Last.fm 同步」。
    case importing
    /// 文件里的收听 ListenBrainz 上都有了。
    case nothing(listens: Int)
    case pending(count: Int, already: Int, oldest: Int64, newest: Int64, servicesUnknown: Bool)
    case running(done: Int, total: Int)
    /// 补交中、交之前还在读 ListenBrainz 那一段(`read` = 已读到的条数,还没算出要交几条)。
    case runningRead(read: Int)
    case finished(ListenSyncRunResult)
    case runFailed
}

public enum ListenImportRules {
    /// 选文件时只给选这两种。
    public static let fileExtensions = ["json", "csv"]
    /// 用户点「停止」时引擎报的中断原因。
    public static let cancelledReason = "cancelled"
    /// ListenBrainz 上这段时间的收听翻页读不完时引擎报的中断原因(重跑一轮也读不完)。跟 listenimportfile.go 同步改。
    public static let historyTooLongReason = "listenbrainz history too long"

    /// 判据依次:正在补交(还没有交的进度、读 ListenBrainz 读到了条数时报读到几条)、补交的结果、正在预览、预览没跑成、预览结果。
    /// `readCount` 是这一轮(预览或补交)读 ListenBrainz 读到的条数。
    public static func rowState(previewing: Bool, readCount: Int, preview: ListenImportPreview?, previewFailed: Bool, running: Bool,
                                progress: (done: Int, total: Int)?, lastRun: ListenSyncRunResult?, runFailed: Bool) -> ListenImportRowState {
        if running {
            if (progress?.total ?? 0) == 0, readCount > 0 { return .runningRead(read: readCount) }
            return .running(done: progress?.done ?? 0, total: progress?.total ?? 0)
        }
        if runFailed { return .runFailed }
        if let lastRun { return .finished(lastRun) }
        if previewing { return .reading(read: readCount) }
        if previewFailed { return .loadFailed(reason: nil) }
        guard let p = preview else { return .idle }
        if let e = p.fileError { return .fileError(e) }
        if p.blocked == ListenSyncBlock.listenBrainzImportsLastfm.rawValue { return .importing }
        if let reason = p.aborted?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty { return .loadFailed(reason: reason) }
        if p.blocked != nil { return .loadFailed(reason: nil) }
        if p.eligible == 0 { return .nothing(listens: p.listens) }
        return .pending(count: p.eligible, already: p.already, oldest: p.oldest, newest: p.newest, servicesUnknown: p.servicesUnknown)
    }

    /// 那一行要不要补一句「N 次没有日期,无法导入」,交回 N:预览、补交的结果和「文件里没有收听记录」写,读的时候、补交中、
    /// 停手和没跑成的不写。
    public static func undatedNote(_ state: ListenImportRowState, undated: Int) -> Int? {
        guard undated > 0 else { return nil }
        switch state {
        case .pending, .nothing, .finished, .fileError(.empty): return undated
        default: return nil
        }
    }

    /// 「补交」点得动:只在预览出了要补交的条数时。
    public static func canImport(_ state: ListenImportRowState) -> Bool {
        if case .pending = state { return true }
        return false
    }

    /// 补交被停下或中断、还有剩下的:给「继续」(重跑一轮;交过的由台账和 ListenBrainz 上的同一秒排除)。
    /// 读 ListenBrainz 时就停下的,引擎还没算出剩几条,同样给;读不完历史的不给。
    public static func canResume(_ state: ListenImportRowState) -> Bool {
        guard case let .finished(run) = state, !(run.aborted ?? "").isEmpty else { return false }
        return run.remaining > 0 || (stoppedBeforeSending(run) && run.aborted != historyTooLongReason)
    }

    /// 中断在读 ListenBrainz 这一步,一条都还没交(四个数全是 0)。
    public static func stoppedBeforeSending(_ run: ListenSyncRunResult) -> Bool {
        !(run.aborted ?? "").isEmpty && run.accepted == 0 && run.rejected == 0 && run.unknown == 0 && run.remaining == 0
    }

    /// 是不是用户点了停止。
    public static func stoppedByUser(_ run: ListenSyncRunResult) -> Bool {
        run.aborted == cancelledReason
    }
}

/// `debug/listen-import` 的动作。
public enum ListenImportDebugAction: Equatable, Sendable {
    /// 当作选了这个文件(绝对路径),马上预览。
    case open(path: String)
    /// 开 / 关「查看…」浮层。
    case list(Bool)
    /// 当作点了「补交」(结果里有剩下的时是「继续」)。
    case start
    /// 当作点了「停止」。
    case stop
    /// 回到没选文件。
    case reset
}
