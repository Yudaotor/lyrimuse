import Foundation

/// 「更新源」的纯逻辑:三档偏好、镜像上的 appcast 地址、自动档先试哪个源、什么算取 appcast 失败(该换源重查)。
/// 接 Sparkle 的那一半在 App 侧 `SparkleUpdaterManager`,被 selftest update-channel 组钉住的是这里。
///
/// 镜像是 Cloudflare R2 上的一份拷贝,release.yml 在 GitHub Release 发布之后上传:
///   - `latest/appcast.xml`:最新正式版,跟 GitHub `releases/latest/download/appcast.xml` 同一份内容,只把 enclosure 换成镜像地址;
///   - `beta/appcast.xml`:版本最高的那一版(含预发布),跟测试版开关在 GitHub 上挑的那一份(`UpdateChannel.betaFeedURL`)对应;
///   - `v<版本>/Lyrimuse-v<版本>-macos-apple-silicon|-intel.tar.xz`:更新包,字节跟 GitHub 上的一样,EdDSA 签名和长度原样沿用。
/// 换源只换下载地址,验签用的仍是 App 里嵌的公钥,镜像被人换了包也装不上。见 15 章决策 167。
public enum UpdateSource {
    /// 设置里的三档。原始值落盘(`np:updateSource`),别改。
    public enum Preference: String, CaseIterable, Sendable {
        case auto, mirror, github
    }

    /// 一次检查实际读的是哪个源。
    public enum Kind: String, Sendable {
        case mirror, github

        public var other: Kind { self == .mirror ? .github : .mirror }
    }

    /// 镜像的根。子域名只给下载用,路径带上 App 名,以后别的项目也能放。
    public static let mirrorBase = "https://dl.yudaotor.me/lyrimuse"

    /// 镜像上该读的 appcast:测试版开关开着读 `beta/`,关着读 `latest/`。
    public static func mirrorAppcastURL(beta: Bool) -> URL {
        URL(string: mirrorBase + (beta ? "/beta/appcast.xml" : "/latest/appcast.xml"))!
    }

    /// 这一轮让 Sparkle 读哪份 appcast;nil = Info.plist 的默认地址(GitHub 上最新正式版)。
    /// `cachedBetaFeed` = 上一次查成 GitHub 的 Release 列表时挑出来的那份(`UpdateChannel.betaFeedURL`),没查成过为 nil。
    public static func feedURLString(for kind: Kind, receiveBeta: Bool, cachedBetaFeed: String?) -> String? {
        switch kind {
        case .mirror: return mirrorAppcastURL(beta: receiveBeta).absoluteString
        case .github: return receiveBeta ? cachedBetaFeed : nil
        }
    }

    /// 自动档先试镜像的系统地区。
    public static let mirrorFirstRegions: Set<String> = ["CN"]

    /// 这一次检查先读哪个源。自动档按系统地区挑,另两档就是自己。
    public static func primary(_ preference: Preference, regionCode: String?) -> Kind {
        switch preference {
        case .mirror: return .mirror
        case .github: return .github
        case .auto: return regionCode.map { mirrorFirstRegions.contains($0.uppercased()) } == true ? .mirror : .github
        }
    }

    /// 取 appcast 失败(或下载更新包失败)后要不要换另一个源立刻再查一次:只有自动档,而且这一次检查还没因为同一类失败换过。
    public static func shouldFallBack(_ preference: Preference, alreadyFellBack: Bool) -> Bool {
        preference == .auto && !alreadyFellBack
    }

    /// Sparkle 的这个错误是不是「没拿到能用的 appcast」。`appcastLoaded` = 这一轮 Sparkle 已经回调过
    /// `didFinishLoadingAppcast`:读到之后的错误(下载更新包、验签、安装)都不算,换源也只换 appcast,包地址跟着 appcast 走。
    /// 没读到时 1000(拿到的不是 appcast,镜像或代理回了一张网页)、1002 和 2001 都算:Sparkle 2.9 取 appcast
    /// 连不上报的就是 2001(`SUAppcastDriver` 的 `downloadDriverDidFailToDownloadFileWithError`),跟下载更新包失败同一个码,
    /// 只能靠 `appcastLoaded` 分开。1004(`SUResumeAppcastError`)不算:它只在续装已下好的更新、拿不到更新项时报,
    /// 这一轮根本不读 appcast,换源没有用。错误码见 Sparkle `SUErrors.h`;`sparkleDomain` 由 App 传进来,Core 不链接 Sparkle。
    public static func isAppcastFetchFailure(_ error: NSError?, sparkleDomain: String, appcastLoaded: Bool) -> Bool {
        guard let error, !appcastLoaded, error.domain == sparkleDomain else { return false }
        return appcastFetchErrorCodes.contains(error.code)
    }

    public static let appcastFetchErrorCodes: Set<Int> = [1000, 1002, 2001]

    /// 这一轮结束时要不要记「上次检查读的源」:读到了 appcast,或者是取 appcast 那一步失败的(`error_appcast` / `error_network`)。
    /// 续装已下好的更新那一轮(Sparkle 不读 appcast,`resumeUpdate` / `resumeInstallingUpdate`)不记,免得把首选源记成读过的源。
    public static func recordsCheckSource(result: String, appcastLoaded: Bool) -> Bool {
        appcastLoaded || result == TelemetryUpdateStatus.errorAppcast || result == TelemetryUpdateStatus.errorNetwork
    }

    /// 心跳里「上次检查读的源」(`TelemetryUpdateStatus.source`):`*_fallback` = 先试的另一个源取 appcast 失败,换到这个源才查成。
    /// 「上次下载用的源」(`downloadSource`)同一套写法:`*_fallback` = 另一个源上的包没下下来,换到这个源下。
    public static func telemetryValue(kind: Kind, fellBack: Bool) -> String {
        fellBack ? kind.rawValue + "_fallback" : kind.rawValue
    }

    // MARK: - 下载更新包

    /// GitHub 上更新包的根,跟 appcast enclosure 的写法一致:`<根>/v<版本>/<文件名>`;镜像上是 `mirrorBase/v<版本>/<文件名>`。
    public static let githubDownloadBase = "https://github.com/Yudaotor/lyrimuse/releases/download"

    /// 更新包地址在哪个源上;认不出(别的主机、不是 `<根>/v<版本>/<文件名>`、带查询串)为 nil。
    public static func downloadKind(of url: URL) -> Kind? {
        downloadParts(url)?.kind
    }

    /// 同一个包在另一个源上的地址:tag 和文件名原样,只换根。两边文件名相同,EdDSA 签名在 appcast 里,换源不影响验签。认不出为 nil。
    public static func downloadURL(_ url: URL, on kind: Kind) -> URL? {
        guard let parts = downloadParts(url) else { return nil }
        return URL(string: downloadBase(kind) + "/" + parts.tag + "/" + parts.file)
    }

    /// 这次从哪个源下包:自动档里上一次下载失败的(`lastFailed`)正是 appcast 指的这个源就换另一个;手动两档不换,只等补查。
    /// 增量包也走这条:它只放镜像,换到 GitHub 的地址 404,Sparkle 当场退回整包、整包照样换源,别给增量另开不换源的分支(15 章决策 170)。
    public static func downloadSource(enclosure: Kind, preference: Preference, lastFailed: Kind?) -> Kind {
        preference == .auto && lastFailed == enclosure ? enclosure.other : enclosure
    }

    private static func downloadBase(_ kind: Kind) -> String {
        kind == .mirror ? mirrorBase : githubDownloadBase
    }

    private static func downloadParts(_ url: URL) -> (kind: Kind, tag: String, file: String)? {
        guard url.query == nil, url.fragment == nil else { return nil }
        let text = url.absoluteString
        for kind in [Kind.mirror, .github] {
            let prefix = downloadBase(kind) + "/"
            guard text.hasPrefix(prefix) else { continue }
            let rest = text.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
            guard rest.count == 2, rest[0].count > 1, rest[0].hasPrefix("v"), !rest[1].isEmpty else { return nil }
            return (kind, String(rest[0]), String(rest[1]))
        }
        return nil
    }

    // MARK: - 失败后补查

    /// 一轮检查网络失败后隔多久在后台再查一次:30～60 分钟里随机取,一批机器不在同一刻一起来。
    /// Sparkle 自己要等一个检查周期(一天)才再查,下载也不续传。见 15 章决策 168。
    public static let retryDelayRange: ClosedRange<TimeInterval> = (30 * 60)...(60 * 60)
    /// 24 小时里最多补查几次(`retryWindow` 内按补查发出的时刻数)。
    public static let retryLimitPerDay = 4
    public static let retryWindow: TimeInterval = 24 * 3600
    /// 算网络失败、值得补查的检查结果(`TelemetryUpdateStatus.checkResult` 的取值):两个源都没取到 appcast、包没下下来、
    /// 别的环节下层是网络错误。验签、安装、没有新版不补查。
    public static let retryableResults: Set<String> = [TelemetryUpdateStatus.errorAppcast, TelemetryUpdateStatus.errorDownload,
                                                       TelemetryUpdateStatus.errorNetwork]

    /// 这一轮的结果要不要排一次补查。`autoCheck` = 「自动检查更新」开着(关着的不替用户在后台查);`recentRetries` = 窗口内已经补查过几次。
    public static func shouldScheduleRetry(result: String?, autoCheck: Bool, recentRetries: Int) -> Bool {
        guard let result, autoCheck else { return false }
        return retryableResults.contains(result) && recentRetries < retryLimitPerDay
    }

    /// 补查间隔。`unit` 是 0～1 的随机数(App 传 `Double.random(in: 0...1)`),越界的夹回来。
    public static func retryDelay(unit: Double) -> TimeInterval {
        let u = min(max(unit, 0), 1)
        return retryDelayRange.lowerBound + (retryDelayRange.upperBound - retryDelayRange.lowerBound) * u
    }

    /// 记着的补查时刻里还在窗口内的;比现在还晚的(时钟往回拨过)不算。
    public static func recentRetries(_ dates: [Date], now: Date) -> [Date] {
        dates.filter { $0 <= now && now.timeIntervalSince($0) < retryWindow }
    }

    /// 一轮检查结束后排着的补查怎么办。
    public enum RetryAction: Equatable, Sendable { case schedule, cancel, keep }

    /// `schedule` = 排一次(替掉排着的);`cancel` = 收掉:查成了(`SoftwareUpdateCheckRules.resultsClearingFailure`)、
    /// 网络失败但自动检查关着或 24 小时次数用完;`keep` = 不动:用户取消(nil),以及验签、安装、其他错误——它们说明不了网络通没通。
    public static func retryAction(result: String?, autoCheck: Bool, recentRetries: Int) -> RetryAction {
        guard let result else { return .keep }
        if shouldScheduleRetry(result: result, autoCheck: autoCheck, recentRetries: recentRetries) { return .schedule }
        if retryableResults.contains(result) || SoftwareUpdateCheckRules.resultsClearingFailure.contains(result) { return .cancel }
        return .keep
    }

    /// 启动时要不要排一次补查:上次记下的结果是网络失败、自动检查开着、窗口内补查次数没用完(`recentRetries` 落盘,跨重启算)。
    /// 排着的那次计时只在内存里,Sparkle 失败那一轮结束时照样写 `SULastCheckTime`,不补的话重启后要等满一个周期(一天)才再查。
    /// 见 15 章决策 173。
    public static func retriesAtLaunch(lastResult: String?, autoCheck: Bool, recentRetries: Int) -> Bool {
        guard let lastResult else { return false }
        return shouldScheduleRetry(result: lastResult, autoCheck: autoCheck, recentRetries: recentRetries)
    }

    // MARK: - 一次检查里换源

    /// 换源重查换的是什么:取 appcast 失败换 appcast 的源;更新包没下下来,appcast 照旧、下一次下载换源。
    public enum Retry: Equatable, Sendable { case appcast, download }

    /// 一次检查(含换源重查)里判换源要用的状态。App 侧 `SparkleUpdaterManager` 持有一份,在 Sparkle 的回调里改;
    /// 一轮结束、或没有会话时换了档才 `reset`,会话进行中别 reset:这一轮读到 appcast 的记录一丢,之后的下载失败会被当成取 appcast 失败。
    public struct CheckState: Equatable, Sendable {
        /// 这一次检查正在读的源。
        public var active: Kind
        /// 这一次检查已经因为取 appcast 失败换过源。
        public var fellBack = false
        /// 这一轮 Sparkle 已经读到 appcast(`didFinishLoadingAppcast`)。Sparkle 取 appcast 连不上和下载更新包失败报同一个码,只能靠它分开。
        public var appcastLoaded = false
        /// 这一轮 Sparkle 报过找到新版(`didFindValidUpdate`)。用户取消时一轮结束的 error 是 nil,靠它分「查到了」和「取消了」。
        public var found = false
        /// 这一轮更新包没下下来(`failedToDownloadUpdate`)。
        public var downloadFailed = false
        /// 这一次检查已经因为下载失败换过一次下载源。
        public var downloadFellBack = false
        /// 这一轮读的是 GitHub 上缓存的测试版地址(或默认地址),而 Release 列表不是最近查成的、又换不了源:
        /// 读到的可能不是最新那一版,「没有新版」作不得数(`checkResult`)。
        public var betaListUnconfirmed = false

        public init(preference: Preference, regionCode: String?) {
            active = UpdateSource.primary(preference, regionCode: regionCode)
        }

        /// 一次新检查从首选的源开始。
        public mutating func reset(preference: Preference, regionCode: String?) {
            self = CheckState(preference: preference, regionCode: regionCode)
        }

        /// 一轮检查开始、Sparkle 来问 appcast 地址之前调。测试版开着、要读 GitHub,而 Release 列表不是最近查成的
        /// (`betaListCurrent` 为假,`UpdateChannel.listIsCurrent`):缓存的地址指着查成那时的最高版,之后发的都看不到。自动档还没换过源就当场换到镜像的 `beta/`,算这次检查的
        /// 那一次换源,镜像也取不到时不再退回缓存地址;手动选 GitHub 的、镜像先失败才来读 GitHub 的不换,记下这一轮的「没有新版」作不得数。
        /// 返回 true = 换到了镜像。见 15 章决策 185。
        public mutating func beginCycle(preference: Preference, receiveBeta: Bool, betaListCurrent: Bool) -> Bool {
            betaListUnconfirmed = false
            guard receiveBeta, !betaListCurrent, active == .github else { return false }
            guard shouldFallBack(preference, alreadyFellBack: fellBack) else {
                betaListUnconfirmed = true
                return false
            }
            active = .mirror
            fellBack = true
            return true
        }

        /// 这一轮要换源重查的话换什么;nil = 不换。取 appcast 回落和下载换源各算各的,每次检查各最多一次,只有自动档换。
        /// `lastFailedDownload` = 上一次没下下来的源(认不出地址的下载失败为 nil,不换)。
        public func retry(after error: NSError?, sparkleDomain: String, preference: Preference, lastFailedDownload: Kind?) -> Retry? {
            if isAppcastFetchFailure(error, sparkleDomain: sparkleDomain, appcastLoaded: appcastLoaded),
               shouldFallBack(preference, alreadyFellBack: fellBack) {
                return .appcast
            }
            if downloadFailed, lastFailedDownload != nil, shouldFallBack(preference, alreadyFellBack: downloadFellBack) { return .download }
            return nil
        }

        /// 这个错误在这一轮里算哪种失败。
        public func failure(for error: NSError, sparkleDomain: String) -> SoftwareUpdateFailure {
            SoftwareUpdateFailure.classify(error, sparkleDomain: sparkleDomain, appcastLoaded: appcastLoaded)
        }

        /// 换源重查前:取 appcast 失败换到另一个源;下载失败 appcast 照旧、记下换过下载源。重查是新的一轮,这一轮的记录清掉。
        /// 交回这一轮的错误归好的类,重查没发出去时页面用它:清掉之后就分不出是没查成还是没下成。
        @discardableResult
        public mutating func prepare(_ retry: Retry, after error: NSError? = nil, sparkleDomain: String = "") -> SoftwareUpdateFailure? {
            let failure = error.map { self.failure(for: $0, sparkleDomain: sparkleDomain) }
            switch retry {
            case .appcast:
                active = active.other
                fellBack = true
            case .download:
                downloadFellBack = true
            }
            appcastLoaded = false
            found = false
            downloadFailed = false
            return failure
        }

        /// 一轮结束时记下的结果(`TelemetryUpdateStatus.checkResult`),这一轮读没读到 appcast、找没找到新版一起带上。
        /// 测试版列表作不得数时的「没有新版」记成取 appcast 失败:页面写「无法检查更新」,照网络失败排补查。
        public func checkResult(error: NSError?, sparkleDomain: String, noUpdateReasonKey: String) -> String? {
            let result = TelemetryUpdateStatus.checkResult(error: error, sparkleDomain: sparkleDomain, noUpdateReasonKey: noUpdateReasonKey,
                                                           appcastLoaded: appcastLoaded, found: found)
            guard betaListUnconfirmed, result == TelemetryUpdateStatus.upToDate || result == TelemetryUpdateStatus.osTooOld else { return result }
            return TelemetryUpdateStatus.errorAppcast
        }
    }

    /// 改了更新源这一档时要不要当场从新的首选源重来、在后台查一次:Sparkle 没有会话在跑、也没有排着的换源重查才做。
    /// 用户发起的会话显示「有新版本」、下载中时 `canCheckForUpdates` 仍是真,不能拿它判;会话在跑的等它一轮结束自己 reset。
    public static func restartsCheckOnPreferenceChange(sessionInProgress: Bool, retryPending: Bool) -> Bool {
        !sessionInProgress && !retryPending
    }

    /// 等 Sparkle 的会话清掉再发检查:它占着会话时 `checkForUpdates*` 会被直接丢掉(只打一行 sessionInProgress 的错误日志)。
    /// 一轮结束的回调之后它马上为下一次周期检查探一次安装状态,这期间也算占着;`await` 过的检查(先刷测试版地址)
    /// 回来时正好撞上,所以所有在回调之外发的检查都要过这一道。
    public static let sessionPollInterval: TimeInterval = 0.1
    public static let sessionPollAttempts = 100

    /// 每 `sessionPollInterval` 看一次 `busy`,不忙就跑 `body`;`sessionPollAttempts` 次还在忙就 `giveUp`。
    /// `after` 由 App 传主线程延时,selftest 传假时钟。
    public static func whenSessionEnds(busy: @escaping () -> Bool, after: @escaping (TimeInterval, @escaping () -> Void) -> Void,
                                       attempt: Int = 0, body: @escaping () -> Void, giveUp: @escaping () -> Void) {
        guard busy() else {
            body()
            return
        }
        guard attempt < sessionPollAttempts else {
            giveUp()
            return
        }
        after(sessionPollInterval) {
            whenSessionEnds(busy: busy, after: after, attempt: attempt + 1, body: body, giveUp: giveUp)
        }
    }
}
