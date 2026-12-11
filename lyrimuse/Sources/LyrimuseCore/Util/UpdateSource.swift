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

    /// 取 appcast 失败后要不要换另一个源立刻再查一次:只有自动档,而且这一次检查还没换过。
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
    public static func telemetryValue(kind: Kind, fellBack: Bool) -> String {
        fellBack ? kind.rawValue + "_fallback" : kind.rawValue
    }
}
