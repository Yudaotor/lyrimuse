import Foundation

/// 反馈要打开的链接。issue 表单在仓库 `.github/ISSUE_TEMPLATE/`,链接里的查询参数名就是表单字段的 `id`,GitHub 把它们
/// 填进表单;两边一起改(selftest contracts 组「反馈链接」核对两边的名字)。表单只在默认分支 main 上生效。环境信息由 App
/// 侧 `FeedbackReporter` 收集,见 14 章决策 57、59。
public enum FeedbackLinks {
    /// 填进表单的环境信息。`player` 为空时链接里不带这一项。
    public struct Environment: Equatable, Sendable {
        public var appVersion: String
        public var macOSVersion: String
        public var player: String

        public init(appVersion: String, macOSVersion: String, player: String = "") {
            self.appVersion = appVersion
            self.macOSVersion = macOSVersion
            self.player = player
        }
    }

    /// 歌词类表单要的那首歌。空的项链接里不带。
    public struct LyricsReport: Equatable, Sendable {
        public var song: String
        public var artist: String
        public var album: String
        /// 现在用的歌词来源(显示名)。
        public var source: String
        /// 这一轮返回了候选的来源(显示名,已经用顿号或逗号连好)。
        public var answered: String

        public init(song: String, artist: String, album: String = "", source: String = "", answered: String = "") {
            self.song = song
            self.artist = artist
            self.album = album
            self.source = source
            self.answered = answered
        }
    }

    /// 歌词类表单的文件名,链接里用它直接打开这一类,不经选择页。
    public static let lyricsTemplate = "2-lyrics.yml"
    /// 歌词类 issue 的标题前缀,不跟界面语言走;表单文件里的默认标题是同一串。
    public static let lyricsTitlePrefix = "[Lyrics] "
    /// 仓库页,点 star 的入口都开它。
    public static let repositoryURL = URL(string: LegalNoticeLinks.repo)!
    /// 没有 GitHub 账号时用的邮箱。
    public static let feedbackEmail = "yudaotor@qq.com"
    /// 「使用求助」:讨论区的问答分类。
    public static let helpURL = URL(string: LegalNoticeLinks.repo + "/discussions/categories/q-a")!
    /// 「Discord 社区」:服务器的永久邀请链接(不过期、不限次数)。三语 README「反馈」一节和徽章用的是同一条,换链接时一起改。
    public static let discordInviteURL = URL(string: "https://discord.gg/N7gVy66Gp3")!
    /// 「Telegram 群组」:公开群 @lyrimuse 的链接。三语 README 的徽章和「反馈」一节用的是同一条,换链接时一起改。
    public static let telegramInviteURL = URL(string: "https://t.me/lyrimuse")!
    /// 「QQ 群」:群 791558369 的入群链接(群里「分享」生成的那条)。三语 README 的徽章和「反馈」一节用的是同一条,换链接时一起改。
    public static let qqGroupURL = URL(string: "https://qm.qq.com/q/Nb4TlwfnQy")!

    /// 「功能清单」:落地页的 features/ 页,按界面语言(`L10n.current` 的取值)开对应的那一份,认不出的值当英文。
    /// 页面由 `scripts/gen-feature-list.py` 的数据生成,跟 GitHub 上的 docs/feature-list*.md 是同一份,见 14 章决策 68。
    public static func featureListURL(language: String) -> URL {
        URL(string: websiteURL(language: language).absoluteString + "features/")!
    }

    /// 「软件更新」页发版说明卡右上角的「更新日志」:落地页 changelog/ 按界面语言开那一份,跟官网同一张语言表。
    /// 正式版(只有数字和点)带 `#v<版本>` 锚点跳到那一节;测试版不在落地页上,只开页面顶部。
    public static func changelogURL(language: String, version: String) -> URL {
        let base = websiteURL(language: language).absoluteString + "changelog/"
        let isRelease = !version.isEmpty && version.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") }
            && !version.hasPrefix(".") && !version.hasSuffix(".")
        return URL(string: base + (isRelease ? "#v" + version : ""))!
    }

    /// 「关于」页的「官网」:落地页按界面语言开那一份,认不出的语言开英文。日、韩、西、法、德、意、葡、越、俄、乌、泰、土、印地十三种页面跟带这几种界面语言的版本同一次
    /// 上线(落地页源文件的 `langs.LIVE`),用这几种界面的人拿到的版本里官网一定已经有对应那一页。
    public static func websiteURL(language: String) -> URL {
        let dir: String
        switch language.lowercased() {
        case "zh-hans": dir = "zh/"
        case "zh-hant": dir = "zh-Hant/"
        case "ja": dir = "ja/"
        case "ko": dir = "ko/"
        case "es": dir = "es/"
        case "fr": dir = "fr/"
        case "de": dir = "de/"
        case "it": dir = "it/"
        case "pt-br": dir = "pt-BR/"
        case "vi": dir = "vi/"
        case "ru": dir = "ru/"
        case "uk": dir = "uk/"
        case "th": dir = "th/"
        case "tr": dir = "tr/"
        case "hi": dir = "hi/"
        default: dir = ""
        }
        return URL(string: "https://yudaotor.github.io/lyrimuse/" + dir)!
    }

    /// 捐赠页(独立仓库 Yudaotor/donate 的 GitHub Pages)按 `?lang=` 选语言,这里是它认得的全部代码,跟 `UILanguage.packs`
    /// 一一对应。页面的语言表在那个仓库 `index.html` 的字典里,加界面语言时两边一起加,见 14 章决策 249。
    public static let donatePageLanguages = ["zh-Hans", "zh-Hant", "en", "ja", "ko", "es", "fr", "de", "it", "pt-BR", "vi", "ru",
                                             "uk", "th", "tr", "hi"]

    /// 「请作者喝杯咖啡」与 Last.fm 那段说明里的「赞助」:按界面语言(`L10n.current` 的取值)打开捐赠页,认不出的值当英文。
    public static func donatePageURL(language: String) -> URL {
        let pack = language.lowercased()
        let code = donatePageLanguages.first { $0.lowercased() == pack } ?? "en"
        return URL(string: "https://yudaotor.github.io/donate/?lang=" + code)!
    }

    /// issue 模板选择页,版本、系统、播放器带在参数里,用户选哪一类都已经填好。
    public static func newIssueURL(_ environment: Environment) -> URL {
        url(LegalNoticeLinks.repo + "/issues/new/choose", [
            ("version", environment.appVersion), ("macos", environment.macOSVersion), ("player", environment.player),
        ])
    }

    /// 直接打开歌词类表单,标题和歌曲信息已经填好。标题是「[Lyrics] Title: 歌名 · Artist: 歌手 · Album: 专辑」,空的那一段不带。
    public static func lyricsIssueURL(_ report: LyricsReport, environment: Environment) -> URL {
        let parts = [("Title", report.song), ("Artist", report.artist), ("Album", report.album)]
            .filter { !$0.1.isEmpty }
            .map { "\($0.0): \($0.1)" }
        let title = lyricsTitlePrefix + parts.joined(separator: " · ")
        return url(LegalNoticeLinks.repo + "/issues/new", [
            ("template", lyricsTemplate), ("title", title),
            ("song", report.song), ("artist", report.artist), ("album", report.album), ("player", environment.player),
            ("source", report.source), ("answered", report.answered), ("version", environment.appVersion),
        ])
    }

    /// 播放器请求表单的文件名。
    public static let playerRequestTemplate = "3-player.yml"

    /// 直接打开播放器请求表单,带上版本(表单里只有这一项要 App 填)。
    public static func playerRequestURL(appVersion: String) -> URL {
        url(LegalNoticeLinks.repo + "/issues/new", [("template", playerRequestTemplate), ("version", appVersion)])
    }

    /// 播放器版本落后反馈表单的文件名。
    public static let playerVersionTemplate = "5-player-version.yml"

    /// 直接打开「播放器新版本有问题」表单。`player` 是「名字 + 已安装版本」(如 reAMP 2.1.0),`testedTo` 是实测过的最高版本。
    public static func playerVersionIssueURL(player: String, testedTo: String, appVersion: String, macOSVersion: String) -> URL {
        url(LegalNoticeLinks.repo + "/issues/new", [
            ("template", playerVersionTemplate), ("player", player),
            ("tested", testedTo), ("version", appVersion), ("macos", macOSVersion),
        ])
    }

    /// 同一浮层的「发送邮件」。标题由 App 按界面语言给;正文那一行各语言写法一样,只用半角标点。
    public static func playerVersionEmailURL(subject: String, player: String, testedTo: String, appVersion: String,
                                             macOSVersion: String) -> URL {
        emailURL(subject: subject, environment: Environment(appVersion: appVersion, macOSVersion: macOSVersion,
                                                            player: "\(player) (tested \(testedTo))"))
    }

    /// 写给 `feedbackEmail` 的邮件,正文末尾带一行版本、系统和播放器。
    public static func emailURL(subject: String, environment: Environment) -> URL {
        var footer = "Lyrimuse \(environment.appVersion) · macOS \(environment.macOSVersion)"
        if !environment.player.isEmpty { footer += " · \(environment.player)" }
        return url("mailto:" + feedbackEmail, [("subject", subject), ("body", "\n\n—\n" + footer)])
    }

    /// 芯片架构的产品名(不本地化:Apple 自己的界面里这几个词也不翻)。兼容包在两种机器上跑的是各自原生那一半;
    /// Intel 包装到 Apple Silicon 上(或者兼容包勾了「使用 Rosetta 打开」)跑的是 Intel 代码,这时写成「Apple Silicon, Rosetta」。
    public static var architectureName: String {
        #if arch(arm64)
        let nativeArm64 = true
        #else
        let nativeArm64 = false
        #endif
        return architectureName(nativeArm64: nativeArm64, translated: !nativeArm64 && runsUnderRosetta)
    }

    /// `architectureName` 的判断本体:编译出的是不是 arm64 那一半,这个进程是不是经 Rosetta 转译在跑。
    public static func architectureName(nativeArm64: Bool, translated: Bool) -> String {
        if nativeArm64 { return "Apple Silicon" }
        return translated ? "Apple Silicon, Rosetta" : "Intel"
    }

    /// 读 `sysctl.proc_translated`;Intel 机器上没有这个键,读不到按没有转译。
    static var runsUnderRosetta: Bool {
        var translated: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("sysctl.proc_translated", &translated, &size, nil, 0) == 0 && translated == 1
    }

    /// 「27.0.1」这样的系统版本号。
    public static func macOSVersionString(_ version: OperatingSystemVersion) -> String {
        "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    /// 值为空的参数不带。URLComponents 不编码「+」,查询串里的「+」会被当成空格,这里编成 %2B。
    private static func url(_ base: String, _ params: [(String, String)]) -> URL {
        var components = URLComponents(string: base)!
        components.queryItems = params.filter { !$0.1.isEmpty }.map { URLQueryItem(name: $0.0, value: $0.1) }
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }
}
