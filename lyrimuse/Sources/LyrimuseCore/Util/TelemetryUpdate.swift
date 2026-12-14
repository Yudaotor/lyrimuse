import Foundation

/// 软件更新的现状(心跳功能快照里的 `update`):两个开关、已下好的更新等了多久、上次检查的结果、App 放在哪、这次运行了多久、
/// 更新源设的哪一档、上次检查读的哪个源、上次下载更新包用的哪个源。
/// 只发开关和分档,不发路径、版本号以外的任何东西。各档名单跟 Worker(telemetry-worker/src/index.js 的 `UPDATE_PENDING`
/// `UPDATE_LAST_CHECK` `UPDATE_LOCATIONS` `UPDATE_UPTIME` `UPDATE_SOURCES` `UPDATE_SOURCE_SETTINGS`)逐字一致,selftest telemetry 组核对。
/// 见 14 章决策 257、15 章决策 167。
public struct TelemetryUpdateStatus: Codable, Equatable, Sendable {
    /// Sparkle「自动检查更新」。
    public var autoCheck: Bool
    /// Sparkle「自动下载并安装」。
    public var autoDownload: Bool
    /// 已下好、还没装的更新等了多久,`pendingBuckets` 之一;没有待装的为 `none`。
    public var pending: String
    /// 上次检查的结果,`lastCheckResults` 之一。
    public var lastCheck: String
    /// App 放在哪,`locations` 之一。
    public var location: String
    /// 这次运行了多久(墙钟,含睡眠),`uptimeBuckets` 之一。
    public var uptime: String
    /// 上次检查读的源,`sources` 之一。
    public var source: String
    /// 「更新源」设的哪一档,`sourceSettings` 之一。
    public var sourceSetting: String
    /// 上次下载更新包用的源,`sources` 之一(`*_fallback` = 另一个源上没下下来、换到这个源);没下过为 `none`。
    public var downloadSource: String

    public init(autoCheck: Bool, autoDownload: Bool, pending: String, lastCheck: String, location: String, uptime: String,
                source: String = noSource, sourceSetting: String = UpdateSource.Preference.auto.rawValue,
                downloadSource: String = noSource) {
        self.autoCheck = autoCheck
        self.autoDownload = autoDownload
        self.pending = Self.pendingBuckets.contains(pending) ? pending : Self.noPending
        self.lastCheck = Self.lastCheckResults.contains(lastCheck) ? lastCheck : Self.unknown
        self.location = Self.locations.contains(location) ? location : Self.otherLocation
        self.uptime = Self.uptimeBuckets.contains(uptime) ? uptime : Self.uptimeBuckets[0]
        self.source = Self.sources.contains(source) ? source : Self.noSource
        self.sourceSetting = Self.sourceSettings.contains(sourceSetting) ? sourceSetting : UpdateSource.Preference.auto.rawValue
        self.downloadSource = Self.sources.contains(downloadSource) ? downloadSource : Self.noSource
    }

    enum CodingKeys: String, CodingKey {
        case autoCheck = "auto_check", autoDownload = "auto_download", pending, lastCheck = "last_check", location, uptime
        case source, sourceSetting = "source_setting", downloadSource = "download_source"
    }

    // MARK: - 已下好待装

    public static let noPending = "none"
    public static let pendingBuckets = [noPending, "<1d", "1-3d", "3-7d", "7-30d", "30d+"]

    /// 待装的那版就是现在跑的这版(装好了、记录还没收)或更旧的,不算待装;版本号认不出时只要不同就算。
    public static func pendingBucket(pendingVersion: String?, currentVersion: String, pendingSince: Date?, now: Date) -> String {
        guard let pendingVersion, let pendingSince, pendingVersion != currentVersion else { return noPending }
        if let pending = ReleaseVersion(tag: pendingVersion), let current = ReleaseVersion(tag: currentVersion), !(current < pending) {
            return noPending
        }
        let days = max(0, now.timeIntervalSince(pendingSince)) / 86_400
        switch days {
        case ..<1: return "<1d"
        case ..<3: return "1-3d"
        case ..<7: return "3-7d"
        case ..<30: return "7-30d"
        default: return "30d+"
        }
    }

    // MARK: - 上次检查的结果

    public static let never = "never"
    /// 查过,但结果是这一版开始记之前的。
    public static let unknown = "unknown"
    public static let upToDate = "up_to_date"
    /// 没有能装的新版:appcast 里最新那版要求的系统比这台高。
    public static let osTooOld = "os_too_old"
    public static let available = "available"
    /// 没拿到能用的 appcast(取不下来,或拿到的不是 appcast);换过源的是两个源都没拿到。
    public static let errorAppcast = "error_appcast"
    /// 更新包没下下来。
    public static let errorDownload = "error_download"
    /// 别的环节出错、下层是网络错误。
    public static let errorNetwork = "error_network"
    public static let errorSignature = "error_signature"
    public static let errorInstall = "error_install"
    public static let errorOther = "error_other"
    public static let lastCheckResults = [never, unknown, upToDate, osTooOld, available, errorNetwork, errorSignature, errorInstall, errorOther,
                                          errorAppcast, errorDownload]

    /// Sparkle 一轮检查结束(`didFinishUpdateCycle`)时的 error → 记下的结果;nil = 这一轮不记(用户取消)。
    /// error 为 nil 不等于查到了:Sparkle 2.10.1 用户取消检查或下载时也是 nil,只有这一轮报过找到新版(`found`)才记 `available`。
    /// `sparkleDomain` / `noUpdateReasonKey` 由 App 传 Sparkle 的常量进来,Core 不链接 Sparkle。
    /// 错误码见 Sparkle `SUErrors.h`:1001 没有新版(带 `SPUNoUpdateFoundReason`,3 = 系统太旧);1000 / 1002 取 appcast
    /// (`UpdateSource.appcastFetchErrorCodes`);2001 在这一轮读到 appcast(`appcastLoaded`)之后是下载更新包,之前是取 appcast;
    /// 1 / 2 / 3001 / 3002 签名与校验;1003(从磁盘映像运行)、1004(续装已下好的更新时拿不到更新项)和 4000 段安装;
    /// 其余的下层错误链里有 NSURLErrorDomain 的算网络。
    public static func checkResult(error: NSError?, sparkleDomain: String, noUpdateReasonKey: String, appcastLoaded: Bool,
                                   found: Bool) -> String? {
        guard let error else { return found ? available : nil }
        if error.domain == NSCocoaErrorDomain, error.code == NSUserCancelledError { return nil }
        if error.domain == sparkleDomain {
            switch error.code {
            case 1001:
                let reason = (error.userInfo[noUpdateReasonKey] as? NSNumber)?.intValue
                return reason == 3 ? osTooOld : upToDate
            case 1, 2, 3001, 3002: return errorSignature
            case 1003, 1004, 4000..<5000: return errorInstall
            case 2001: return appcastLoaded ? errorDownload : errorAppcast
            case let code where UpdateSource.appcastFetchErrorCodes.contains(code): return errorAppcast
            default: break
            }
        }
        return hasNetworkCause(error) ? errorNetwork : errorOther
    }

    static func hasNetworkCause(_ error: NSError) -> Bool {
        var current: NSError? = error
        for _ in 0..<8 {
            guard let e = current else { return false }
            if e.domain == NSURLErrorDomain { return true }
            current = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// 发出去的那一项:记过就用记下的;没记过看 Sparkle 有没有查过。记下的 `available` 指的那版不比现在新(已经装上了、
    /// 装好后还没再查过)算 `unknown`;`availableVersion` 为 nil(没记版本)时照旧用记下的。见 14 章决策 287。
    public static func lastCheck(recorded: String?, everChecked: Bool, availableVersion: String? = nil,
                                 currentVersion: String? = nil) -> String {
        if let recorded, lastCheckResults.contains(recorded) {
            if recorded == available, let availableVersion, let currentVersion, availableIsStale(availableVersion, current: currentVersion) {
                return unknown
            }
            return recorded
        }
        return everChecked ? unknown : never
    }

    /// 查到的那版已经不比现在跑的这版新;版本号认不出时只认字面相同。
    static func availableIsStale(_ availableVersion: String, current currentVersion: String) -> Bool {
        if availableVersion == currentVersion { return true }
        guard let found = ReleaseVersion(tag: availableVersion), let current = ReleaseVersion(tag: currentVersion) else { return false }
        return !(current < found)
    }

    // MARK: - 更新源

    /// 还没记下过读的哪个源(没查过,或记下之前那一版查的)。
    public static let noSource = "none"
    public static let sources = [noSource, UpdateSource.Kind.mirror.rawValue, UpdateSource.Kind.github.rawValue,
                                 UpdateSource.telemetryValue(kind: .mirror, fellBack: true),
                                 UpdateSource.telemetryValue(kind: .github, fellBack: true)]
    public static let sourceSettings = UpdateSource.Preference.allCases.map(\.rawValue)

    // MARK: - App 放在哪

    public static let otherLocation = "other"
    /// `/Applications`、`~/Applications`、被系统隔离转移(Gatekeeper App Translocation,在只读的随机路径里跑)、`/Volumes` 下
    /// (磁盘映像或外置盘)、别处。
    public static let locations = ["applications", "user_applications", "translocated", "volume", otherLocation]

    public static func location(bundlePath: String, homeDirectory: String) -> String {
        if bundlePath.contains("/AppTranslocation/") { return "translocated" }
        if bundlePath.hasPrefix("/Applications/") { return "applications" }
        let home = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        if !home.isEmpty, bundlePath.hasPrefix(home + "/Applications/") { return "user_applications" }
        if bundlePath.hasPrefix("/Volumes/") { return "volume" }
        return otherLocation
    }

    // MARK: - 这次运行了多久

    public static let uptimeBuckets = ["<1h", "1-24h", "1-3d", "3-7d", "7-30d", "30d+"]

    public static func uptimeBucket(seconds: TimeInterval) -> String {
        switch seconds / 3600 {
        case ..<1: return "<1h"
        case ..<24: return "1-24h"
        case ..<72: return "1-3d"
        case ..<168: return "3-7d"
        case ..<720: return "7-30d"
        default: return "30d+"
        }
    }
}
