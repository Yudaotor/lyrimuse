import AppKit
import LyrimuseCore

/// 反馈入口(设置「关于」页、菜单栏右键菜单、歌词搜索面板、选播放器弹层)都走这里:收集版本、系统和播放器,打开 GitHub 的
/// issue 表单或写邮件(链接怎么拼见 `FeedbackLinks`)。只读本机现成的状态,不带账号;歌名只在歌词类表单里带,那一类本来就是
/// 问这首歌。
@MainActor
enum FeedbackReporter {
    static func openNewIssue() {
        ExternalOpener.open(FeedbackLinks.newIssueURL(environment()))
    }

    static func openLyricsIssue(_ report: FeedbackLinks.LyricsReport) {
        ExternalOpener.open(FeedbackLinks.lyricsIssueURL(report, environment: environment()))
    }

    static func openEmail() {
        ExternalOpener.open(FeedbackLinks.emailURL(subject: L10n.t("Lyrimuse 反馈"), environment: environment()))
    }

    static func copyEmailAddress() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(FeedbackLinks.feedbackEmail, forType: .string)
    }

    /// 「播放器大版本比实测新」浮层的「前往 GitHub」:打开版本反馈表单,带上播放器名+版本、实测到的版本、Lyrimuse 和系统版本。
    static func openPlayerVersionIssue(name: String, installed: String, testedTo: String) {
        ExternalOpener.open(FeedbackLinks.playerVersionIssueURL(
            player: "\(name) \(installed)", testedTo: testedTo,
            appVersion: appVersion(), macOSVersion: macOSVersion()))
    }

    /// 同一浮层的「发送邮件」:标题「反馈 <名字> <版本> 的问题」,正文附上播放器(含已测试到)、Lyrimuse、系统。
    static func openPlayerVersionEmail(name: String, installed: String, testedTo: String) {
        let subject = String(format: L10n.t("反馈 %1$@ %2$@ 的问题"), name, installed)
        let player = "\(name) \(installed)（\(L10n.t("已测试到")) \(testedTo)）"
        ExternalOpener.open(FeedbackLinks.emailURL(
            subject: subject,
            environment: FeedbackLinks.Environment(appVersion: appVersion(), macOSVersion: macOSVersion(), player: player)))
    }

    /// 「X.Y.Z」这样的系统版本串。
    static func macOSVersion() -> String {
        FeedbackLinks.macOSVersionString(ProcessInfo.processInfo.operatingSystemVersion)
    }

    static func environment() -> FeedbackLinks.Environment {
        FeedbackLinks.Environment(
            appVersion: appVersion(),
            macOSVersion: FeedbackLinks.macOSVersionString(ProcessInfo.processInfo.operatingSystemVersion),
            player: playerName())
    }

    /// 「1.9.0 (Apple Silicon)」这样的版本串。
    static func appVersion() -> String {
        "\(SparkleUpdaterManager.appVersionString) (\(FeedbackLinks.architectureName))"
    }

    /// 最近认出的那个播放器;还没认出过就留空,由用户在表单里填。网页播放器报的是浏览器的媒体进程,换回浏览器本身。
    /// 名字跟界面语言走:内置播放器用 App 自己的叫法,别的 App 取它自己在这种语言下的名字(`LocalizedAppName`)。
    private static func playerName() -> String {
        guard let bundleID = PlaybackCoordinator.shared.resolvedPlayerBundleID, !bundleID.isEmpty else { return "" }
        if let player = PlaybackPlayer.builtin(forBundleID: bundleID) { return player.displayName }
        let host = TrustedPlayers.mediaProxyOwner(of: bundleID) ?? bundleID
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: host),
           let name = LocalizedAppName.name(bundleURL: url, uiLanguage: L10n.current) {
            return name
        }
        return host
    }
}
