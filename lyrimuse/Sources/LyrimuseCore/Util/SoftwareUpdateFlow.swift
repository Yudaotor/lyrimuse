import Foundation

/// 「软件更新」页的进行态。只描述"正在发生什么";"有没有查到新版本"另看 `SparkleUpdaterManager.pendingItem`。
public enum SoftwareUpdateFlow: Equatable, Sendable {
    case idle
    case checking
    /// expected 为 nil = Sparkle 还没报总长度,画不定长进度条。
    case downloading(received: UInt64, expected: UInt64?)
    case extracting(progress: Double)
    case readyToInstall
    case installing(applicationTerminated: Bool)
    case failed(message: String)

    /// 窗口关掉也该继续跑的阶段(下载 / 解包 / 安装),关窗时不动它。
    public var isBusyInBackground: Bool {
        switch self {
        case .downloading, .extracting, .installing: return true
        case .idle, .checking, .readyToInstall, .failed: return false
        }
    }
}

/// 页面发起检查时的两条规则。Sparkle 的 `checkForUpdates` 在这一轮会话正给用户看着时(攥着「找到了 / 下完待装」
/// 没答、下载解包中)不开新检查,只回一次 `showUpdateInFocus`,之后不会再有 `showUserInitiatedUpdateCheck`、
/// 找到 / 没找到这些回调;页面先进了「正在检查」就再也出不来。见 14 章决策 233。
public enum SoftwareUpdateCheckRules {
    /// 页面要不要发起检查(进「正在检查」并调 Sparkle)。holdingReply = 手里攥着 Sparkle 在等答复的闭包。
    public static func startsCheck(flow: SoftwareUpdateFlow, holdingReply: Bool, canCheck: Bool) -> Bool {
        guard canCheck, !holdingReply else { return false }
        switch flow {
        case .idle, .failed: return true
        case .checking, .downloading, .extracting, .readyToInstall, .installing: return false
        }
    }

    /// 用把手装了没装成(两分钟没重启,或 Sparkle 报了失败)之后页面回到哪:「正在安装」回空闲;`.reply` 把手答过 install 后停在
    /// 「下完待装」、手里已经没有 Sparkle 在等的答复时同样回空闲,不然「立即重启」过不了 `startsCheck`、点了没反应。别的不动。
    public static func flowAfterFailedInstall(current: SoftwareUpdateFlow, holdingReply: Bool) -> SoftwareUpdateFlow {
        switch current {
        case .installing: return .idle
        case .readyToInstall where !holdingReply: return .idle
        default: return current
        }
    }

    /// 后台检查、补查有了这些结果时,页面上那次检查留下的「更新失败」让位给新结果。
    public static let resultsClearingFailure: Set<String> = [TelemetryUpdateStatus.upToDate, TelemetryUpdateStatus.osTooOld,
                                                             TelemetryUpdateStatus.available]

    /// 一轮检查有了结果(`TelemetryUpdateStatus.checkResult` 的取值;nil = 用户取消)之后页面的进行态:停在「更新失败」、
    /// 这一轮查成了的回空闲,页面按 `pendingItem` / 上次检查时间显示新结果;又失败了、取消了的不动。只动「更新失败」:
    /// 正在检查、下载、解包、待装、安装中是用户正在看的进行态,后台那一轮的结果不盖掉它们。见 15 章决策 171。
    public static func flowAfterCheckResult(current: SoftwareUpdateFlow, result: String?) -> SoftwareUpdateFlow {
        guard case .failed = current, let result, resultsClearingFailure.contains(result) else { return current }
        return .idle
    }

    /// 收到 `showUpdateInFocus` 时页面该回到的进行态。flowBeforeCheck = 页面发起、Sparkle 还没开始的那次检查
    /// 之前的进行态(nil = 没有这样一次检查)。
    public static func flowAfterFocusRequest(current: SoftwareUpdateFlow,
                                             flowBeforeCheck: SoftwareUpdateFlow?) -> SoftwareUpdateFlow {
        guard let before = flowBeforeCheck, current == .checking else { return current }
        return before == .checking ? .idle : before
    }
}

/// 「软件更新」页空闲、手里没有待装项(`pendingItem`)时第二行写什么。上次检查时刻是 Sparkle 那份,失败的一轮照样写,
/// 只看时刻会把失败说成「已是最新版本」;「自动下载并安装」开着时后台查到的新版直到下好被接管前都没有待装项,
/// 要看菜单栏那份 `availableUpdate`。见 15 章决策 175。
public enum SoftwareUpdateIdleLine: Equatable, Sendable {
    /// 「已更新到 X」:装好重启后这一次。
    case updatedTo(String)
    /// 「新版本 X 已下载好」
    case downloaded(version: String)
    /// 「有新版本 X · 正在下载…」:这一轮查到、还在下(上次结果是 `available`)。
    case downloading(version: String)
    /// 「有新版本 X · 下载失败」
    case downloadFailed(version: String)
    /// 「有新版本 X」
    case available(version: String)
    /// 「无法检查更新 · 上次检查:…」:上次没取到 appcast、网络或别的错误。
    case checkFailed(lastCheck: Date)
    /// 「上次检查:…」:上次的结果说明不了是不是最新(验签、安装失败,查到过新版但已不在内存里)。
    case lastChecked(Date)
    /// 「已是最新版本 · 上次检查:…」
    case upToDate(lastCheck: Date)
    /// 「尚未检查更新」
    case neverChecked

    /// 没检查成的结果:页面不说「已是最新版本」。
    public static let checkFailureResults: Set<String> = [TelemetryUpdateStatus.errorAppcast, TelemetryUpdateStatus.errorNetwork,
                                                          TelemetryUpdateStatus.errorOther]

    /// availableVersion / availableDownloaded = `availableUpdate`;lastResult = 落盘的上次检查结果(`TelemetryUpdateStatus.checkResult`
    /// 的取值,nil = 没记过);lastCheck = Sparkle 的上次检查时刻。
    public static func resolve(updatedTo: String?, availableVersion: String?, availableDownloaded: Bool,
                               lastResult: String?, lastCheck: Date?) -> SoftwareUpdateIdleLine {
        if let updatedTo { return .updatedTo(updatedTo) }
        if let version = availableVersion {
            if availableDownloaded { return .downloaded(version: version) }
            switch lastResult {
            case TelemetryUpdateStatus.available: return .downloading(version: version)
            case TelemetryUpdateStatus.errorDownload: return .downloadFailed(version: version)
            default: return .available(version: version)
            }
        }
        guard let lastCheck else { return .neverChecked }
        guard let lastResult else { return .upToDate(lastCheck: lastCheck) }
        if checkFailureResults.contains(lastResult) { return .checkFailed(lastCheck: lastCheck) }
        if lastResult == TelemetryUpdateStatus.upToDate || lastResult == TelemetryUpdateStatus.osTooOld { return .upToDate(lastCheck: lastCheck) }
        return .lastChecked(lastCheck)
    }
}
