import Foundation
import OSLog
import LyrimuseCoreBase

/// 「所有对外请求」审计日志的统一出口——"所有软件发出的对外
/// 请求全部都给我记录下日志"。App 侧真正发起网络请求的地方只有 7 处、分布在 6 个
/// 文件(`LastfmStatsService.request`/`LastfmAuthFlow` 的两处/`ListenBrainzTokenCheck.
/// validate`/`CachedImage.load`/`MusicCatalogSearch` 的两处/`GitHubStarsService.fetch`
/// ——最后这处加,是「关于」页那个 star 数),规模远小于引擎
/// (Go 侧),不需要一个像 `doHTTPTracked` 那样的运行期包装层——每个调用点各自在发起
/// 请求前后调一次 `record(...)` 就够了。
///
/// 安全设计跟引擎侧 `networkobs.go` 的 `doHTTPTracked` 同一个原则:**日志行
/// 从源头就不含敏感参数**,不是"记完整 URL 再指望脱敏兜底"。调用方只传 `host`(不含
/// query string/path 的域名部分)和一个语义化的 `operation` 标签(调用方自己早就知道
/// 这次是要做什么——比如 Last.fm 的 `method` 参数名、或者"validate-token"这种自造的
/// 标签),从不接收也不记录完整 URL、请求头、请求体或响应体。`LogRedactor.swift`(同
/// 目录)是给已经存在的、可能带着敏感信息的旧日志正文在导出那一刻做的第二道兜底,这里
/// 的新日志行设计上不需要依赖它就是安全的。
///
/// 用一个独立的 os.Logger category("network-audit"),跟 `LastfmStatsService`(分类
/// "lastfm-stats")、`LastfmConnectController`(分类 "lastfm-connect")等现有分类分开,
/// 方便单独筛选;`DiagnosticsExporter.recentAppLogLines()` 按 subsystem(不按
/// category)查询,这个新分类的日志会自动出现在导出的诊断报告里,不需要额外接线。
public enum NetworkAuditLog {
    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "network-audit")

    /// 记一次对外请求的结果。
    ///
    /// - Parameters:
    ///   - service: 大类,比如 "lastfm"/"listenbrainz"/"itunes"/"image"——给日志分组用。
    ///   - operation: 具体在做什么,调用方自己起的语义化标签(比如 Last.fm 的 API
    ///     方法名 "track.getinfo",或者 "validate-token")。**绝不能是完整 URL**。
    ///   - host: 请求打到的域名(比如 "ws.audioscrobbler.com"),不含 path/query。
    ///   - statusCode: 成功拿到响应时的 HTTP 状态码;传输层失败(连不上/超时)时为 nil。
    ///   - durationMs: 从发起请求到拿到结果(或失败)经过的毫秒数。
    ///   - error: 失败时的错误;只用它的 `localizedDescription`(系统/URLSession 的
    ///     传输层错误文案,比如"连接超时",不会带出请求 URL 或凭据)。
    public static func record(service: String, operation: String, host: String,
                               statusCode: Int?, durationMs: Double, error: Error?) {
        if let error {
            logger.notice("\(service, privacy: .public) \(operation, privacy: .public) host=\(host, privacy: .public) FAILED after \(durationMs, privacy: .public)ms: \(error.localizedDescription, privacy: .public)")
        } else {
            logger.notice("\(service, privacy: .public) \(operation, privacy: .public) host=\(host, privacy: .public) -> \(statusCode ?? -1, privacy: .public) (\(durationMs, privacy: .public)ms)")
        }
    }

    /// 高频来源(图片)用:**成功**的请求按「来源 + 操作 + 域名」每分钟汇总成一行 `summary`,失败照旧逐条记。
    /// 图片大多从 URLCache 出、几毫秒就返回,逐条记一个页面就是几百行,把别的审计行淹掉。
    /// 一个窗口在下一次同键调用时结算(过了 60 秒才结算),所以最后一个窗口要等下一次调用才出现。
    public static func recordSummarized(service: String, operation: String, host: String,
                                        statusCode: Int?, durationMs: Double, error: Error?) {
        if error != nil || statusCode.map({ !(200..<400).contains($0) }) == true {
            record(service: service, operation: operation, host: host,
                   statusCode: statusCode, durationMs: durationMs, error: error)
            return
        }
        let key = "\(service) \(operation) host=\(host)"
        summaryLock.lock()
        var window = summaryWindows[key] ?? AuditSummaryWindow(start: Date())
        let flushed = window.add(durationMs: durationMs, now: Date())
        summaryWindows[key] = window
        summaryLock.unlock()
        if let flushed {
            logger.notice("\(key, privacy: .public) summary \(flushed, privacy: .public)")
        }
    }

    private static let summaryLock = NSLock()
    nonisolated(unsafe) private static var summaryWindows: [String: AuditSummaryWindow] = [:]
}

/// `recordSummarized` 的一个汇总窗口。纯值类型,selftest 直接覆盖。
public struct AuditSummaryWindow: Equatable {
    public static let length: TimeInterval = 60
    public private(set) var start: Date
    public private(set) var durations: [Double] = []

    public init(start: Date) { self.start = start }

    /// 记一次成功请求。窗口开了满 `length` 时,先结算旧窗口(返回汇总文字),这一次记进新窗口;否则返回 nil。
    public mutating func add(durationMs: Double, now: Date) -> String? {
        var flushed: String?
        if now.timeIntervalSince(start) >= Self.length, !durations.isEmpty {
            flushed = Self.summary(durations, span: now.timeIntervalSince(start))
            durations = []
            start = now
        } else if durations.isEmpty {
            start = now
        }
        durations.append(durationMs)
        return flushed
    }

    /// 「count=N p50_ms=… max_ms=… span_s=…」,口径跟引擎的 api call summary 一致。
    public static func summary(_ durations: [Double], span: TimeInterval) -> String {
        let sorted = durations.sorted()
        let p50 = sorted[sorted.count / 2]
        return "count=\(sorted.count) p50_ms=\(Int(p50.rounded())) max_ms=\(Int((sorted.last ?? 0).rounded())) span_s=\(Int(span.rounded()))"
    }
}
