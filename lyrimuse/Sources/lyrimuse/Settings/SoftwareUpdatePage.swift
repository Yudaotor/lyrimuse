import AppKit
import LyrimuseCore
import os
import SwiftUI

private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "updates")

/// 设置 → 「软件更新」页(仿系统设置「软件更新」那页,见 14 章决策 #25、78)。
///
/// 从上到下:状态卡(App 图标 + 「Lyrimuse 1.11.0」+ 当前版本 / 大小 / 日期,或检查 / 下载 / 解包进度,或
/// 「已是最新版本 · 上次检查」+ 右侧动作);有新版本时一张发版说明卡(说明在卡里滚动、全部看得到,右上角「更新日志」去落地页),
/// 没有时一行「本版更新内容」;最后「更新设置」卡(自动检查 / 自动下载并安装 / 测试版更新)。
/// 数据与动作全在 `SparkleUpdaterManager`(`flow` 状态机 + `pendingItem`),这里只画。
///
/// 页面从三处进:侧栏「有软件更新可用」那一行(只在有新版本时存在)、「关于 › 更新与帮助 › 软件更新」、以及任何
/// 「检查更新」动作(菜单栏右键菜单 / 面板底栏)—— 检查的过程与结果都显示在这里,没有 Sparkle 的弹窗。
struct SoftwareUpdatePage: View {
    @ObservedObject private var updater = SparkleUpdaterManager.shared
    /// 只为「测试版更新」那一个开关订阅。
    @ObservedObject private var settings = AppSettings.shared

    private var item: SoftwareUpdateItem? { updater.shownItem }
    private var appName: String { LyrimuseIdentity.displayName }
    private var currentVersion: String { SparkleUpdaterManager.appVersionString }

    /// 发版说明那一块最多这么高(约十五行 13pt),更长的在块里滚动。
    private static let notesMaxHeight: CGFloat = 240

    /// 卡片右上角「更新日志」打开的地址:落地页 changelog/ 按界面语言选那一份,正式版带这一版的锚点。
    static func changelogURL(version: String, language: String = L10n.current) -> URL {
        FeedbackLinks.changelogURL(language: language, version: version)
    }

    var body: some View {
        // 窗口副标题已经写着「软件更新」,页内不再画大标题(跟「歌词显示」页同一个理由)。
        SettingsPage(title: L10n.t("软件更新"), showsHeader: false) {
            VStack(spacing: 14) {
                statusCard
                if let item {
                    notesCard(item)
                } else {
                    currentReleaseCard
                }
                settingsCard
            }
            .background { LastfmGlassGlow() }
        }
        // 语言切换时整页重建,理由见 AboutSettingsTab 那处注释。
        .id(L10n.current)
    }

    // MARK: 状态卡

    private var statusCard: some View {
        SettingsCard(cornerRadius: 18) {
            HStack(alignment: .center, spacing: 14) {
                LyrimuseFestivalAppIcon(side: 52)
                if case .readyToInstall = updater.flow {
                    // 两颗按钮并排,有的语言在窄窗口里放不下:放不下就换到文字下面,不截字。
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 0) {
                            statusText
                            Spacer(minLength: 16)
                            actions.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            statusText
                            actions.fixedSize()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    statusText
                    Spacer(minLength: 16)
                    actions.fixedSize()
                }
            }
            .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
            .padding(.vertical, 14)
            if case .failed(let failure) = updater.flow {
                CardDivider()
                Text(Self.failureText(failure.reason))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
                    .padding(.vertical, 10)
            }
        }
    }

    private var statusText: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(headline)
                .font(.system(size: 15, weight: .semibold))
            subline
        }
    }

    static func failureTitle(_ stage: SoftwareUpdateFailure.Stage) -> String {
        switch stage {
        case .check: return L10n.t("无法检查更新")
        case .update: return L10n.t("更新失败")
        }
    }

    static func failureText(_ reason: SoftwareUpdateFailure.Reason) -> String {
        switch reason {
        case .offline: return L10n.t("网络连接失败")
        case .serverUnreachable: return L10n.t("无法连接更新服务器")
        case .feedUnreadable: return L10n.t("无法读取更新信息")
        case .signature: return L10n.t("新版本的签名验证未通过")
        case .diskFull: return L10n.t("磁盘空间不足")
        case .notInApplications: return L10n.t("请先将 Lyrimuse 移到「应用程序」文件夹")
        case .notPermitted: return L10n.t("没有安装更新的权限")
        case .downloadFailed: return L10n.t("下载失败")
        case .archiveDamaged: return L10n.t("更新包无法解压")
        case .system(let message): return message
        }
    }

    private var headline: String {
        if let item { return "\(appName) \(item.version)" }
        return "\(appName) \(currentVersion)"
    }

    @ViewBuilder private var subline: some View {
        switch updater.flow {
        case .checking:
            spinnerLine(L10n.t("正在检查更新…"))
        case .downloading(let received, let expected):
            VStack(alignment: .leading, spacing: 4) {
                if let expected, expected > 0 {
                    ProgressView(value: Double(received), total: Double(expected))
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                Text(downloadProgressText(received: received, expected: expected))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .frame(maxWidth: 260)
        case .extracting(let progress):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: progress)
                Text(L10n.t("正在准备安装…"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: 260)
        case .readyToInstall:
            secondaryLine(L10n.t("已下载，可安装"))
        case .installing:
            spinnerLine(L10n.t("正在安装…"))
        case .failed(let failure):
            Text(Self.failureTitle(failure.stage))
                .font(.system(size: 12))
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        case .idle:
            if let item {
                if updater.autoInstallArmed {
                    secondaryLine(L10n.t("将在空闲时自动安装"))
                } else if updater.installOnQuit {
                    secondaryLine(L10n.t("将在退出 Lyrimuse 时安装"))
                } else if item.downloaded {
                    secondaryLine(L10n.t("已下载，可安装"))
                } else {
                    secondaryLine(itemMeta(item))
                }
            } else {
                SoftwareUpdateIdleLineView(line: updater.idleLine)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        switch updater.flow {
        case .checking, .downloading:
            Button(L10n.t("取消")) { updater.cancel() }
                .settingsGlassButtons()
                .buttonBorderShape(.capsule)
        case .extracting:
            EmptyView()
        case .readyToInstall:
            HStack(spacing: 8) {
                Button(L10n.t("退出时安装")) { updater.installOnQuitInstead() }
                    .settingsGlassButtons()
                    .buttonBorderShape(.capsule)
                Button(L10n.t("立即重启")) { updater.installPendingUpdate() }
                    .settingsProminentGlassButton(tint: .accentColor)
            }
        case .installing(let applicationTerminated):
            if !applicationTerminated {
                Button(L10n.t("重试退出")) { updater.retryTerminatingForInstall() }
                    .settingsGlassButtons()
                    .buttonBorderShape(.capsule)
            }
        case .failed:
            Button(L10n.t("重试")) { updater.checkForUpdates() }
                .settingsGlassButtons()
                .buttonBorderShape(.capsule)
        case .idle:
            if let item {
                if item.downloaded || updater.installOnQuit {
                    Button(L10n.t("立即重启")) { updater.installPendingUpdate() }
                        .settingsProminentGlassButton(tint: .accentColor)
                } else {
                    Button(L10n.t("立即更新")) { updater.installPendingUpdate() }
                        .settingsProminentGlassButton(tint: .accentColor)
                }
            } else {
                Button(L10n.t("检查更新…")) { updater.checkForUpdates() }
                    .settingsGlassButtons()
                    .buttonBorderShape(.capsule)
                    .disabled(!updater.canCheckForUpdates)
            }
        }
    }

    private func spinnerLine(_ text: String) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

    private func secondaryLine(_ text: String) -> some View {
        SoftwareUpdateIdleLineView.secondary(text)
    }

    /// 「当前 1.10.0 · 12.3 MB · 发布于 2026年9月13日」;appcast 没写大小 / 日期的那一半就不出现。
    /// 页上没有单独的「已安装」一行,当前版本只在这里出现。
    private func itemMeta(_ item: SoftwareUpdateItem) -> String {
        var parts = [String(format: L10n.t("当前 %@"), currentVersion)]
        if item.contentLength > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(item.contentLength), countStyle: .file))
        }
        if let date = item.date {
            parts.append(String(format: L10n.t("发布于 %@"), Self.dateText(date)))
        }
        return parts.joined(separator: " · ")
    }

    private func downloadProgressText(received: UInt64, expected: UInt64?) -> String {
        let got = ByteCountFormatter.string(fromByteCount: Int64(received), countStyle: .file)
        guard let expected, expected > 0 else { return L10n.t("正在下载…") }
        return "\(got) / \(ByteCountFormatter.string(fromByteCount: Int64(expected), countStyle: .file))"
    }

    // MARK: 发版说明

    /// 新版本的发版说明,全部放进卡里、超过 `notesMaxHeight` 就在块里滚动;卡头右侧「更新日志」去落地页(14 章决策 328)。
    /// appcast 没带说明时卡里只有卡头。
    private func notesCard(_ item: SoftwareUpdateItem) -> some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: String(format: L10n.t("%@ 更新内容"), item.version)) {
                ChangelogLink(version: item.version)
            }
            if let notes = item.notesHTML, !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ReleaseNotesView(source: notes, plainText: item.notesArePlainText, maxHeight: Self.notesMaxHeight)
                    .padding(.bottom, 12)
            }
        }
    }

    /// 没有新版本时的一行:打开「本次更新」窗口,装完新版后回头看改了什么。测试版开它的 GitHub Release 页。
    private var currentReleaseCard: some View {
        let onGitHub = WhatsNew.releasePage(version: currentVersion) != nil
        return SettingsCard(cornerRadius: 18) {
            SettingsLinkRow(icon: "sparkles",
                            title: String(format: L10n.t("%@ 更新内容"), currentVersion),
                            subtitle: onGitHub ? L10n.t("前往 GitHub") : L10n.t("查看这一版改了什么"),
                            opensExternally: onGitHub) {
                AppActions.shared.openWhatsNew?()
            }
        }
    }

    // MARK: 更新设置

    private var settingsCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("更新设置"))
            // 「每天」是 Sparkle 默认的检查间隔(Info.plist 没设 SUScheduledCheckInterval);改了间隔要同步改这句。
            SettingsRow(icon: "arrow.triangle.2.circlepath", title: L10n.t("自动检查"),
                        subtitle: L10n.t("每天检查一次新版本")) {
                SettingsSwitch(isOn: Binding(
                    get: { updater.automaticallyChecksForUpdates },
                    set: { updater.automaticallyChecksForUpdates = $0 }
                ))
            }
            CardDivider()
            // 自动下好的包由 SparkleUpdaterManager 挑空闲时装好重启,退出时 Sparkle 也会装(见那边「自己挑时机装」)。
            SettingsRow(icon: "arrow.down.circle", title: L10n.t("自动下载并安装"),
                        subtitle: L10n.t("在后台下载，空闲时自动安装")) {
                SettingsSwitch(isOn: Binding(
                    get: { updater.automaticallyDownloadsUpdates },
                    set: { updater.automaticallyDownloadsUpdates = $0 }
                ))
                // 关掉自动检查后这一项不起作用:Info.plist 不设 SUAllowsAutomaticUpdates,Sparkle 读到的自动下载是
                // 「允许自动更新(随自动检查)」与这一项相与,存着的值留着。置灰而不是藏起来。
                .disabled(!updater.automaticallyChecksForUpdates)
            }
            CardDivider()
            // 语义与落盘见 SparkleUpdaterManager 头注与 15 章决策 11(机器专属键 np:receiveBetaUpdates)。
            SettingsRow(icon: "flask", title: L10n.t("测试版更新"), subtitle: L10n.t("预发布版本，可能不稳定")) {
                SettingsSwitch(isOn: Binding(
                    get: { settings.receiveBetaUpdates },
                    set: { settings.receiveBetaUpdates = $0 }
                ))
            }
            CardDivider()
            // 取值语义、自动档按地区挑与失败换源见 UpdateSource 与 SparkleUpdaterManager 头注(15 章决策 167)。
            SettingsRow(icon: "server.rack", title: L10n.t("更新源"),
                        subtitle: Self.updateSourceSubtitle(settings.updateSource)) {
                SettingsGlassMenuPicker(
                    selection: Binding(
                        get: { settings.updateSource },
                        set: { value in
                            guard settings.updateSource != value else { return }
                            settings.updateSource = value
                        }),
                    options: UpdateSource.Preference.allCases,
                    label: Self.updateSourceLabel,
                    compact: true)
            }
        }
    }

    static func updateSourceLabel(_ value: UpdateSource.Preference) -> String {
        switch value {
        case .auto: return L10n.t("自动")
        // 跟 GitHub 一样写服务商名,各语言都不翻;偏好、遥测、日志里仍叫 mirror(15 章决策 177)。
        case .mirror: return "Cloudflare"
        case .github: return "GitHub"
        }
    }

    static func updateSourceSubtitle(_ value: UpdateSource.Preference) -> String {
        switch value {
        case .auto: return L10n.t("自动切换更新源")
        case .mirror: return L10n.t("Cloudflare 上的镜像，适合访问 GitHub 较慢的网络")
        case .github: return L10n.t("直接从 GitHub 获取更新")
        }
    }

    // MARK: 格式化

    private static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    static func dateTimeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        // 跟界面语言走,不跟系统 Locale(理由见 L10n.locale 的注释)。
        formatter.locale = L10n.locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: date)
    }
}

// MARK: - 发版日志

/// appcast `<description>` 的 HTML(release.yml 用 split_release_notes.py 把 markdown 渲染成标题 / 列表 / 加粗 /
/// 链接的真 HTML,按 xml:lang 放两份,Sparkle 已按系统语言挑好一份)→ SwiftUI `Text`。
///
/// 走 `NSAttributedString(html:)` 解析,再把字体统一压成 13pt 系统字(标题与加粗 = semibold)、正文用
/// secondaryLabelColor、标题与加粗用 labelColor(系统「设置 → 软件更新」那块说明就是这个层次:说明文字
/// 比标题浅一档;HTML 默认的黑字则在深色模式下直接看不见)、链接保留。段落样式(列表缩进 / 段距)SwiftUI Text 不认,
/// 列表项靠转换时生成的「•⇥」字符仍能看出层次。转换只能在主线程做,结果按原文缓存,同一份说明只解一次。
///
/// 高度跟着内容走,最多 `maxHeight`,超出的在这一块里滚动(滚动条贴着卡片右边)。不截断、不渐隐。
private struct ReleaseNotesView: View {
    let source: String
    let plainText: Bool
    let maxHeight: CGFloat
    @State private var rendered: AttributedString?
    @State private var contentHeight: CGFloat = 0

    private static let topID = "release-notes-top"
    private static let bottomID = "release-notes-bottom"

    private var scrolls: Bool { contentHeight > maxHeight + 1 }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id(Self.topID)
                    notesText
                        .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
                        .padding(.top, 2)
                    Color.clear.frame(height: 0).id(Self.bottomID)
                }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                    contentHeight = height
                    SoftwareUpdateNotesDebug.contentHeight = height
                }
            }
            .frame(height: min(max(contentHeight, 1), maxHeight))
            .scrollIndicators(scrolls ? .automatic : .never)
            .scrollDisabled(!scrolls)
            .modifier(ReleaseNotesScrollProbe())
            .onReceive(NotificationCenter.default.publisher(for: SoftwareUpdateNotesDebug.scrollNotification)) { note in
                let toBottom = (note.object as? Bool) ?? true
                proxy.scrollTo(toBottom ? Self.bottomID : Self.topID, anchor: toBottom ? .bottom : .top)
            }
        }
        .onAppear { SoftwareUpdateNotesDebug.maxHeight = maxHeight }
        .task(id: source) {
            guard !plainText else { return }
            rendered = ReleaseNotesRenderer.render(html: source)
        }
    }

    private var notesText: some View {
        Group {
            if plainText {
                Text(source)
            } else if let rendered {
                Text(rendered)
            } else {
                Text(ReleaseNotesRenderer.strippedFallback(source))
            }
        }
        .font(.system(size: 13))
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// 把发版说明那一块滚到哪儿了交给 `debug/state` 的 `updateNotes`。`onScrollGeometryChange` 要 macOS 15,旧系统只报内容高度。
private struct ReleaseNotesScrollProbe: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.onScrollGeometryChange(for: [CGFloat].self) { geometry in
                [geometry.contentOffset.y, geometry.containerSize.height, geometry.contentSize.height]
            } action: { _, value in
                SoftwareUpdateNotesDebug.offset = value[0]
                SoftwareUpdateNotesDebug.visibleHeight = value[1]
            }
        } else {
            content
        }
    }
}

/// 「更新日志 ↗」:去落地页 changelog/ 的这一版(14 章决策 328)。软件更新页的说明卡和「本次更新」窗口底部共用,文案和地址只在这里定。
struct ChangelogLink: View {
    let version: String
    var size: CGFloat = 12

    var body: some View {
        Button {
            let url = SoftwareUpdatePage.changelogURL(version: version)
            SoftwareUpdateNotesDebug.lastChangelogURL = url.absoluteString
            logger.notice("opening changelog \(url.absoluteString, privacy: .public)")
            ExternalOpener.open(url)
        } label: {
            HStack(spacing: 3) {
                Text(L10n.t("更新日志"))
                Image(systemName: "arrow.up.right")
                    .font(.system(size: size - 2, weight: .semibold))
            }
        }
        .buttonStyle(.link)
        .font(.system(size: size))
        .fixedSize()
    }
}

/// `debug/update-notes` 与 `debug/state` 的 `updateNotes` 一节:发版说明块的高度、滚到哪儿、「更新日志」上次算出的地址。
@MainActor
enum SoftwareUpdateNotesDebug {
    static let scrollNotification = Notification.Name("lyrimuse.debug.updateNotesScroll")
    static var contentHeight: CGFloat = 0
    static var maxHeight: CGFloat = 0
    static var offset: CGFloat?
    static var visibleHeight: CGFloat?
    static var lastChangelogURL: String?

    static var state: [String: Any] {
        ["contentHeight": Double(contentHeight), "maxHeight": Double(maxHeight),
         "scrollable": contentHeight > maxHeight + 1,
         "offset": offset.map { Double($0) } as Any? ?? NSNull(),
         "visibleHeight": visibleHeight.map { Double($0) } as Any? ?? NSNull(),
         "atBottom": offset.flatMap { y in visibleHeight.map { y + $0 >= contentHeight - 1 } } as Any? ?? NSNull(),
         "lastChangelogURL": lastChangelogURL as Any? ?? NSNull()]
    }
}

enum ReleaseNotesRenderer {
    /// 解过的说明按原文留着,进页面、视图重建都不再在主线程上重解一遍 HTML。页面上同时只有一两份说明,留最近几份就够。
    @MainActor private static var cache: [(html: String, rendered: AttributedString?)] = []
    private static let cacheLimit = 4

    @MainActor
    static func render(html: String) -> AttributedString? {
        if let hit = cache.first(where: { $0.html == html }) { return hit.rendered }
        let rendered = parse(html: html)
        cache.append((html, rendered))
        if cache.count > cacheLimit { cache.removeFirst() }
        return rendered
    }

    @MainActor
    private static func parse(html: String) -> AttributedString? {
        guard let data = html.data(using: .utf8) else { return nil }
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue,
        ]
        guard let parsed = try? NSMutableAttributedString(data: data, options: options, documentAttributes: nil) else {
            return nil
        }
        let full = NSRange(location: 0, length: parsed.length)
        parsed.enumerateAttribute(.font, in: full) { value, range, _ in
            let old = value as? NSFont
            let traits = old?.fontDescriptor.symbolicTraits ?? []
            // HTML 里比正文大的(h2/h3)和 <strong> 都归成 semibold;其余一律 13pt regular。
            let emphasized = traits.contains(.bold) || (old?.pointSize ?? 13) > 13.5
            var font = NSFont.systemFont(ofSize: 13, weight: emphasized ? .semibold : .regular)
            if traits.contains(.italic) {
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            parsed.addAttribute(.font, value: font, range: range)
            // 颜色跟字重一起定:正文次要色、标题与加粗主色。 别再在这之后统一刷一遍 labelColor,
            // 那会把这层层次抹平。
            parsed.addAttribute(.foregroundColor,
                                value: emphasized ? NSColor.labelColor : NSColor.secondaryLabelColor,
                                range: range)
        }
        parsed.enumerateAttribute(.link, in: full) { value, range, _ in
            if value != nil { parsed.addAttribute(.foregroundColor, value: NSColor.linkColor, range: range) }
        }
        // 解析器在末尾留的空行去掉,卡片底边才不会多出一截空白。
        while parsed.length > 0, let last = parsed.string.last, last.isNewline {
            parsed.deleteCharacters(in: NSRange(location: parsed.length - 1, length: 1))
        }
        return try? AttributedString(parsed, including: \.appKit)
    }

    /// 解析失败时的兜底:把标签剥掉当纯文本显示,总比一屏 HTML 源码强。
    static func strippedFallback(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "&nbsp;", with: " ")
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        text = text.replacingOccurrences(of: "&lt;", with: "<")
        text = text.replacingOccurrences(of: "&gt;", with: ">")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 状态卡空闲、没有待装项时的第二行(Core `SoftwareUpdateIdleLine`)。上次检查时间放在这里而不是页脚:紧挨着「检查更新」按钮,
/// 一眼看得出自动检查是不是真的在跑。
struct SoftwareUpdateIdleLineView: View {
    let line: SoftwareUpdateIdleLine

    var body: some View {
        switch line {
        case .updatedTo(let version):
            Self.secondary(String(format: L10n.t("已更新到 %@"), version))
        case .downloaded(let version):
            Self.secondary(String(format: L10n.t("新版本 %@ 已下载好"), version))
        case .downloading(let version):
            Self.secondary(String(format: L10n.t("有新版本 %@"), version) + " · " + L10n.t("正在下载…"))
        case .downloadFailed(let version):
            Self.secondary(String(format: L10n.t("有新版本 %@"), version) + " · " + L10n.t("下载失败"))
        case .available(let version):
            Self.secondary(String(format: L10n.t("有新版本 %@"), version))
        case .checkFailed(let date):
            dotLine(.orange, L10n.t("无法检查更新") + " · " + String(format: L10n.t("上次检查：%@"), SoftwareUpdatePage.dateTimeText(date)))
        case .lastChecked(let date):
            Self.secondary(String(format: L10n.t("上次检查：%@"), SoftwareUpdatePage.dateTimeText(date)))
        case .upToDate(let date):
            dotLine(.green, L10n.t("已是最新版本") + " · " + String(format: L10n.t("上次检查：%@"), SoftwareUpdatePage.dateTimeText(date)))
        case .neverChecked:
            Self.secondary(L10n.t("尚未检查更新"))
        }
    }

    static func secondary(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func dotLine(_ color: Color, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                // 圆心对着第一行小写字母的正中,文字折行时圆点留在第一行。
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                .accessibilityHidden(true)
            Self.secondary(text)
        }
    }
}
