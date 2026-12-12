import Foundation

/// 「更新源」的纯逻辑:三档偏好、镜像上的 appcast 地址、自动档先试哪个源、什么算取 appcast 失败(该换源重查)。
/// 接 Sparkle 的那一半在 App 侧 `SparkleUpdaterManager`,被 selftest update-channel 组钉住的是这里。
///
/// 镜像是 Cloudflare R2 上的一份拷贝,release.yml 在 GitHub Release 发布之后上传:
///   - `latest/appcast.xml`:最新正式版,跟 GitHub `releases/latest/download/appcast.xml` 同一份内容,只把 enclosure 换成镜像地址;
///   - `beta/appcast.xml`:版本最高的那一版(含预发布),跟测试版开关在 GitHub 上挑的那一份(`UpdateChannel.betaFeedURL`)对应;
///   - `v<版本>/Lyrimuse-v<版本>-macos[-intel].tar.xz`:更新包,字节跟 GitHub 上的一样,EdDSA 签名和长度原样沿用。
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
    /// 没读到时 1000(拿到的不是 appcast,镜像或代理回了一张网页)、1002 / 1004 和 2001 都算:Sparkle 2.9 取 appcast
    /// 连不上报的就是 2001(`SUAppcastDriver` 的 `downloadDriverDidFailToDownloadFileWithError`),跟下载更新包失败同一个码,
    /// 只能靠 `appcastLoaded` 分开。错误码见 Sparkle `SUErrors.h`;`sparkleDomain` 由 App 传进来,Core 不链接 Sparkle。
    public static func isAppcastFetchFailure(_ error: NSError?, sparkleDomain: String, appcastLoaded: Bool) -> Bool {
        guard let error, !appcastLoaded, error.domain == sparkleDomain else { return false }
        return appcastFetchErrorCodes.contains(error.code)
    }

    public static let appcastFetchErrorCodes: Set<Int> = [1000, 1002, 1004, 2001]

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
}
