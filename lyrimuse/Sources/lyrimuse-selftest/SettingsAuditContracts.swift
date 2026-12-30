import Foundation
import LyrimuseCore

private typealias Spacing = MixedScriptSpacing

/// 设置与配置整模块审计(14 章决策 135)那一轮修复的源码契约。挂在 settings-ui 组末尾。
func runSettingsAuditContracts() {
    let appDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lyrimuse")
    func app(_ name: String) -> String {
        (try? String(contentsOf: appDir.appendingPathComponent(name), encoding: .utf8)) ?? ""
    }
    let coreDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("LyrimuseCore")
    func core(_ name: String) -> String {
        (try? String(contentsOf: coreDir.appendingPathComponent(name), encoding: .utf8)) ?? ""
    }

    // ---- 配置与持久化 ----
    let portability = app("Settings/ConfigPortability.swift")
    let clear = sourceBody("static func clearAllConfig()", in: portability)
    expectEqual(sourceHas(clear, "FeatureSettingsStore.shared.suspendWritesForReset()\nAppSettingsMirror.writesSuspended = true")
                && !clear.contains("FeatureSettingsStore.shared.load()"), true,
                "清除所有设置: 先停住功能开关和镜像的写盘,不再 load()(文件不在时会把内存旧值整份写回)")
    let features = app("Settings/FeatureSettingsStore.swift")
    expectEqual(sourceHas(sourceBody("public func persistFile()", in: features), "guard !writesSuspendedForReset else { return }"), true,
                "清除所有设置: 停写之后 features.json 一个字节不写")
    let mirror = app("Settings/AppSettingsMirror.swift")
    let mirrorWrite = sourceBody("private static func writeOnQueue()", in: mirror)
    expectEqual(sourceHas(mirrorWrite, "guard !writesSuspended else { return }"), true,
                "清除所有设置: 停写之后镜像不写(退出时那一次也不写)")
    // 14 章决策 251:镜像文件只在 ioQueue 上打开,主线程只投递。
    expectEqual(sourceHas(mirrorWrite, "dispatchPrecondition(condition: .onQueue(ioQueue))")
                && sourceHas(mirrorWrite, "FileIO.read(fileURL)")
                && sourceHas(sourceBody("static func write()", in: mirror), "ioQueue.sync { writeOnQueue() }")
                && sourceHas(sourceBody("static func scheduleWrite()", in: mirror), "ioQueue.async { writeOnQueue() }")
                && sourceHas(sourceBody("static func remove()", in: mirror), "ioQueue.sync { guard FileManager.default.fileExists(atPath: fileURL.path)"), true,
                "设置镜像: 读盘比对、写盘、删除都在串行队列上")
    let observing = sourceBody("static func startObserving()", in: mirror)
    expectEqual(sourceHas(observing, "scheduleWrite()") && !sourceHas(observing, "write()"), true,
                "设置镜像: 偏好变化防抖后只投递写盘,不在主线程上同步写")
    expectEqual(sourceHas(sourceBody("func applicationDidFinishLaunching", in: app("AppDelegate.swift")), "AppSettingsMirror.scheduleWrite()"), true,
                "设置镜像: 启动时那一次只投递写盘")
    expectEqual(appCodeOccurrences(of: "AppSettingsMirror.write()"),
                ["lyrimuse/AppDelegate.swift", "lyrimuse/Settings/ConfigPortability.swift"],
                "设置镜像: 同步写只在退出前和导入后(主线程上新增的写镜像走 scheduleWrite)")
    expectEqual(sourceHas(core("Local/PlaybackPositionEnvironment.swift"), "writePositionBias: { PositionBiasFile.writeInBackground($0) },")
                && sourceHas(sourceBody("public static func writeInBackground(_ record: PositionBiasRecord)", in: core("Local/PositionBiasFile.swift")),
                             "writeQueue.async { write(record) }"), true,
                "位置偏置: 播放轮询落盘排到串行队列,主线程不写")
    expectEqual(sourceHas(portability, "dict[\"lyrics_dir\"] = nil"), true,
                "导入: 别的机器的歌词文件夹在本机建不出来就退回默认位置")
    expectEqual(features.contains("knownKeys: FeatureFlagsFile.knownFileKeys, secure: true)"), true,
                "features.json 按 0600 写(手动代理可带账号密码)")
    expectEqual(sourceHas(features, "players: (players.map(\\.rawValue) + unknownPlayers).sorted(),")
                && sourceHas(features, "launchLyrimuseOnPlayers: (launchLyrimuseOnPlayers.map(\\.rawValue) + unknownLaunchPlayers).sorted(),"), true,
                "功能开关: 这个版本不认识的播放器名写回时原样带上")
    expectEqual(sourceHas(features, "public var effectivePreferLocalFileLyrics: Bool { preferLocalFileLyrics ?? (lyricsSourceMode == .priority) }"),
                true, "优先用歌曲文件自带的歌词: 没碰过开关时顺序优先为开、智能算法为关(跟引擎 resolvePreferLocalFileLyrics 一致)")
    let lyricsView = app("SettingsView.swift")
    expectEqual(sourceHas(sourceBody("private var preferLocalFileRow: some View", in: lyricsView),
                          "get: { features.effectivePreferLocalFileLyrics },\nset: { features.preferLocalFileLyrics = $0; Task { await features.save() } }"),
                true, "优先用歌曲文件自带的歌词: 开关读按匹配算法补齐的值,写进文件")
    let settings = app("Settings/AppSettings.swift")
    expectEqual(sourceHas(settings, "if storedObs == nil { defaults.set(obsEnabled, forKey: Keys.obsLyricsEnabled) }"), true,
                "OBS 开关: 继承网页歌词开关的值当场落盘")
    expectEqual(sourceHas(settings, "if storedUnsungFollows == nil { defaults.set(unsungFollows, forKey: Keys.karaokeUnsungFollowsCoverArt) }"), true,
                "未唱色跟随封面: 推出来的默认值当场落盘")
    expectEqual(sourceHas(settings, "lyricsOffsetStepMs = min(max((defaults.object(forKey: Keys.lyricsOffsetStepMs) as? Int) ?? 200, 50), 2000)"), true,
                "偏移步长: 读盘夹进 0.05~2 秒")
    expectEqual(sourceHas(settings, ".flatMap { $0 == \"system\" || UILanguage.packs.contains($0) ? $0 : nil } ?? \"system\""), true,
                "界面语言: 读盘只认「跟随系统」和有语言包的几种")
    let delegate = app("AppDelegate.swift")
    expectEqual(sourceHas(delegate, "LoginItemManager.shared.syncAtLaunch {\nif launchAtLoginStored { AppSettings.shared.syncLaunchAtLoginFromSystem() }\nreturn AppSettings.shared.launchAtLoginEnabled"), true,
                "开机启动: 存过时先按系统实际状态对账,再注册(系统设置里移除了不会被注册回去)")
    expectEqual(sourceHas(delegate, "cached.target == nil || cached.target?.window === win {"), true,
                "滚轮兜底转发: 复用缓存前核对目标还在这扇窗里")
    expectEqual(sourceHas(core("Util/JSONConfigDocument.swift"), "let target = url.resolvingSymlinksInPath()"), true,
                "配置文件原子写: 写到软链接指向的那份,不把链接换成普通文件")
    expectEqual(sourceHas(core("Util/CredentialVault.swift"),
                          "if NSDictionary(dictionary: contents).isEqual(to: loaded.filter { !CredentialVault.isBlank($0.value) }) {"), true,
                "钥匙串保险箱: 内容没变就不写(账号页自动保存不再每次起 security 子进程)")

    // ---- 设置窗口与各页 ----
    let view = app("SettingsView.swift")
    expectEqual(sourceHas(view, "let base = follows ? offsets.globalOffsetMs : storedOffsetMs(scope)")
                && sourceHas(view, "Button { setOffset(max(-limit, base - step), scope: scope) } label: {")
                && sourceHas(view, "Button { setOffset(min(limit, base + step), scope: scope) } label: {"), true,
                "按播放器偏移: 跟随「全部」时 ± 从全局值起步")
    expectEqual(sourceHas(view, "lyricsRestoreFailed = restored == nil || (restored?.failed ?? 0) > 0")
                && sourceHas(view, "let failed = ConfigPortability.lastImportFailures + (lyricsRestoreFailed ? [L10n.t(\"歌词\")] : [])"), true,
                "导入: 歌词恢复失败也算没导全、不重启")
    let sidebarGet = sourceBody("private var sidebarSelection: Binding<SettingsSidebarItem?>", in: view)
    expectEqual(sourceHas(sidebarGet, "case .softwareUpdate? where !updateBadge.isVisible: return .tab(.about)")
                && sourceHas(sidebarGet, "case .lastfmSuggestions? where suggestions.items.isEmpty: return .account(.lastfm)")
                && sourceHas(sidebarGet, "case .account(let destination)? where destination.livesInLabs: return .labs"), true,
                "侧栏: 停在没有自己那一行的页面时亮上一级(实验室子页 / 软件更新 / 账号建议)")
    expectEqual(sourceHas(view, "Button { selection = .tab(.about) } label: {")
                && sourceHas(view, "Button { selection = .account(.lastfm) } label: {")
                && sourceHas(view, "Button { selection = .labs } label: {"), true,
                "侧栏: 会被当成上一级亮着的三行包在按钮里,亮着时点它照样回到它自己那一页")
    let sidebarRows = sourceBody("@ViewBuilder private var sidebarSections: some View", in: view)
    expectEqual(sourceHas(app("AccountLinkingTab.swift"), "case .stateRelay: return true\n        case .listenBrainz, .lastfm, .discord, .bark: return false")
                && sourceHas(sidebarRows, "sidebarLabel(.shortcuts)\n            AccountSidebarRow(destination: .bark)\n                .tag(SettingsSidebarItem.account(.bark))\n            sidebarLabel(.general)"), true,
                "侧栏: 推送提醒不在实验室,是分类组里「通用」前面的一行")
    let deleteCopies = sourceBody("private func confirmDeleteLyricsWordFormatCopies()", in: view)
    expectEqual(sourceHas(deleteCopies, "guard alert.runModal() == .alertFirstButtonReturn else { return }")
                && (deleteCopies.range(of: "runModal")?.lowerBound ?? deleteCopies.endIndex)
                    < (deleteCopies.range(of: "applyLyricsWordFormats(")?.lowerBound ?? deleteCopies.startIndex)
                && sourceHas(view, "LyricsWordFormatDeleteCopiesButton { confirmDeleteLyricsWordFormatCopies() }"), true,
                "逐字歌词副本: 删除副本先确认再删")
    expectEqual(sourceHas(sourceBody("private struct LyricsWordFormatDeleteCopiesButton: View", in: view), ".disabled(monitor.isBusy)")
                && sourceHas(sourceBody("private func applyLyricsWordFormats(", in: view), "guard !monitor.isBusy else { return }"), true,
                "逐字歌词副本: 换格式那一趟没做完时删不了副本、也不起第二趟")
    expectEqual(sourceHas(view, "let consequence = automation.unauthorizedHelp([player])")
                && sourceHas(view, "help: needsAttention ? nil : consequence"), true,
                "自动化权限: 每一行的说明只说这一家,要处理的写进副标题,别处放「?」")
    let iCloud = sourceBody("private func importFromICloud()", in: view)
    expectEqual(sourceHas(iCloud, "} else {\npendingImportLyrics = nil\n}")
                && sourceHas(iCloud, "guard iCloudSnapshot?.url == snap.url else { return }"), true,
                "从 iCloud 恢复: 歌词包解不开当作不带;等下载期间换了文件夹不弹旧的确认框")
    expectEqual(sourceHas(view, "SettingsGlassActionMenu(title: L10n.t(\"备份文件夹…\"), entries: backupFolderMenuEntries)")
                && sourceHas(view, ".disabled(iCloudBusy)"), true,
                "备份文件夹菜单: 正在从 iCloud 读备份时禁用")
    expectEqual(sourceHas(view, "\"\\(Int(expandedWidthThrottle.value(or: NotchEditorStage.effectiveExpandedWidth("), true,
                "灵动岛展开宽度: 读数跟滑块同一个值")
    expectEqual(sourceHas(sourceBody("private var appleMusicConnectionSubtitle: String", in: view), "formatter.locale = L10n.locale"), true,
                "Apple Music 连接: 到期日按界面语言排")
    expectEqual(sourceHas(app("Settings/WebLyricsSettingsCard.swift"), "if armToken == token { armed = false }"), true,
                "重置访问密钥: 4 秒复原带令牌")
    let coverage = app("UI/WindowCoverageMonitor.swift")
    expectEqual(sourceHas(sourceBody("private func tick()", in: coverage), "guard let window, window.isVisible, !WindowSurfaceState.screenHidden(window) else {")
                && sourceHas(sourceBody("private func resumeTimerIfNeeded()", in: coverage), "!WindowSurfaceState.screenHidden(window) else { return }")
                && sourceHas(coverage, "WindowSurfaceState.screenChanges.sink { [weak self] in\nMainActor.assumeIsolated {\nself?.resumeTimerIfNeeded()\nself?.tick()"), true,
                "遮挡检测: 窗口收起、屏幕看不见就停补查的计时器,再露面 / 解锁接上")
    let recomputeBody = sourceBody("private func recompute()", in: coverage)
    expectEqual(sourceHas(recomputeBody, "Self.windowServerQueue.async") && !sourceHas(recomputeBody, "CGWindowListCopyWindowInfo")
                && sourceHas(sourceBody("private nonisolated static func coveredByWindowsAbove(_ id: CGWindowID) -> Bool", in: coverage),
                             "CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], id)"), true,
                "遮挡检测: 窗口清单在后台队列上问 WindowServer,主线程不同步等")
    expectEqual(sourceHas(recomputeBody, "if asking { askAgain = true }\napply(covered)\nreturn"), true,
                "遮挡检测: 后台查询没回来时快速判定定了(窗口刚成焦点),回来的旧结果不覆盖它")

    // ---- 全局件 ----
    let recorder = app("Settings/ShortcutRecorder.swift")
    expectEqual(sourceHas(sourceBody("override func viewDidMoveToWindow()", in: recorder), "guard let window else {\nstopRecording()\nreturn\n}"), true,
                "快捷键录制: 移出窗口时收尾,撤掉暂停全局快捷键")
    expectEqual(sourceHas(sourceBody("private func startRecording()", in: recorder), "clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown])")
                && sourceHas(sourceBody("private func stopRecording()", in: recorder), "NSEvent.removeMonitor(clickMonitor)"), true,
                "快捷键录制: 点在别处就收尾")
    // updateNSView 每次刷新都调 refreshTitle:标题没变不重设、不作废固有尺寸,不然每次刷新外层都再排一遍布局(15 章决策 109)。
    let refresh = sourceBody("func refreshTitle()", in: recorder)
    if let guardAt = refresh.range(of: "guard title != next else { return }"), let invalidateAt = refresh.range(of: "invalidateIntrinsicContentSize()") {
        expectEqual(guardAt.upperBound <= invalidateAt.lowerBound
                    && refresh.components(separatedBy: "invalidateIntrinsicContentSize()").count == 2
                    && sourceHas(refresh, "if let clearButton, clearButton.isHidden != hidesClear { clearButton.isHidden = hidesClear }"), true,
                    "快捷键录制: 标题真变了才重设、作废固有尺寸,「×」显隐真变了才改")
    } else {
        expectEqual(false, true, "快捷键录制: refreshTitle 里先比标题、再作废固有尺寸")
    }
    let names = sourceBody("func setAccessibilityNames(action: String?)", in: recorder)
    expectEqual(sourceHas(names, "button.toolTip = clear") && sourceHas(names, "button.setAccessibilityLabel(clearName)")
                    && sourceHas(recorder, "nsView.setAccessibilityNames(action: context.environment.settingsControlName)")
                    && strippingCommentLines(recorder).components(separatedBy: "\"清除快捷键\"").count == 2, true,
                "快捷键录制: 「×」的提示和读屏名跟着界面语言走,不只在创建时取一次")
    let unknown = app("Settings/UnknownPlayerNotifier.swift")
    let unknownTick = sourceBody("private func tick()", in: unknown)
    expectEqual(unknownTick.components(separatedBy: "TrustedPlayers.isAccepted($0, trusted: features.trustedPlayers)").count - 1 == 3
                && !unknownTick.contains("TrustedPlayers.isAccepted($0) }")
                && view.contains("isAccepted: { TrustedPlayers.isAccepted($0, trusted: FeatureSettingsStore.shared.trustedPlayers) }"), true,
                "信任播放器: 未知播放器每拍判定、设置页那张卡用设置仓库里的信任名单,主线程不读 features.json")
    let trust = sourceBody("static func trust(_ bundleID: String) async", in: unknown)
    expectEqual(!trust.isEmpty
                && trust.range(of: "dismissDelivered")!.lowerBound < trust.range(of: "guard !TrustedPlayers.isAccepted")!.lowerBound, true,
                "信任播放器: 先撤通知再查重")
    expectEqual(view.contains("Task { await UnknownPlayerNotifier.trust(seen.bundleID) }")
                && view.contains("Task { await UnknownPlayerNotifier.trust(bundleID) }")
                && !view.contains("FeatureSettingsStore.shared.trust(bundleID:"), true,
                "信任播放器: 设置页两处走同一个入口(会撤通知)")
    expectEqual(sourceHas(unknown, "guard !announcing.contains(seen.bundleID) else { return }"), true,
                "新播放器提醒: 上一次还没走完不再发")
    expectEqual(sourceHas(unknown, "languageSink = AppSettings.shared.$appLanguage.dropFirst().removeDuplicates()"), true,
                "新播放器提醒: 换界面语言重注册通知按钮")
    expectEqual(sourceHas(app("Settings/NowPlayingNotifier.swift"), "guard !Task.isCancelled else {\ndiscardAttachments()\nreturn\n}"), true,
                "换歌通知: 没投出去的封面临时文件删掉")
    expectEqual(sourceHas(sourceBody("public static var state: LaunchdJobState", in: app("Settings/EngineServiceManager.swift")),
                          "LaunchdPrintParser.query(label: label)")
                && sourceHas(core("Local/LaunchdJobState.swift"),
                             "ProcessRunner.run(\"/bin/launchctl\", [\"print\", \"gui/\\(getuid())/\\(label)\"], timeout: timeout)"), true,
                "引擎服务状态: launchctl print 带超时")
    expectEqual(sourceHas(app("OnboardingView.swift"), "!refreshingEngineRunning {"), true,
                "引导页: 上一次查询没回来不再叠一次")
    let onboardingBody = sourceBody("var body: some View", in: app("OnboardingView.swift"))
    expectEqual(sourceHas(onboardingBody, ".scrollBounceBehavior(.basedOnSize)\n.frame(maxHeight: .infinity)\n.clipped()")
                && !app("Settings/PlayerChoiceCard.swift").contains("没有 ScrollView"), true,
                "引导页: 滚动区裁在标题栏下沿,选播放器那一步往下滚不压到红绿灯和标题(14 章决策 225)")
    expectEqual(sourceHas(onboardingBody, "askedOnThisPage: askedForPermissionOnThisPage")
                && sourceHas(onboardingBody, "if new != .welcome, introStart != nil { skipIntro() }\naskedForPermissionOnThisPage = false")
                && app("OnboardingView.swift").components(separatedBy: "askedForPermissionOnThisPage = true").count - 1 == 3, true,
                "引导页: 授权完带回前台只认这一页点过的三种权限按钮,翻页清掉;翻进权限页不抢前台(14 章决策 225)")
    let chip = sourceBody("private struct PlayerChip<Icon: View>: View", in: app("Settings/PlayerLinkageRow.swift"))
    expectEqual(sourceHas(chip, ".hoverNote(label)") && !chip.contains(".help(")
                && sourceHas(chip, "if selected {\nImage(systemName: \"checkmark.circle.fill\")")
                && sourceHas(chip, ".accessibilityAddTraits(selected ? .isSelected : [])"), true,
                "播放器芯片: 悬停用自绘气泡弹名字(不用 .help),勾上的带对号(02 章决策 280)")
    expectEqual(sourceHas(app("Settings/DiagnosticsExporter.swift"), "} else if let current = try? OSLogStore(scope: .currentProcessIdentifier) {"), true,
                "诊断导出: 系统日志库打不开时退到本次启动的记录")

    // ---- 名字填进中文句子时的中英文间距 ----
    expectEqual(Spacing.format("自动化权限可提高%@播放进度的准确性", ["Apple Music"]), "自动化权限可提高 Apple Music 播放进度的准确性",
                "中英文间距: 拉丁名两侧挨着汉字都补空格")
    expectEqual(Spacing.format("自动化权限可提高%@播放进度的准确性", ["网易云音乐"]), "自动化权限可提高网易云音乐播放进度的准确性",
                "中英文间距: 中文名不补")
    expectEqual(Spacing.format("提高%@播放", ["QQ音乐"]), "提高 QQ音乐播放", "中英文间距: 只看名字首尾那个字符")
    expectEqual(Spacing.format("%1$@拒收：%2$@", ["Telegram", "HTTP 400"]), "Telegram 拒收：HTTP 400",
                "中英文间距: 句首的名字只补后面;挨着标点的一侧不补")
    expectEqual(Spacing.format("已识别为%@，平台已自动切换", ["Bark"]), "已识别为 Bark，平台已自动切换", "中英文间距: 后面是全角标点不补")
    expectEqual(Spacing.format("以提高%@自动连播，并显示%@的按钮", ["Apple Music", "Spotify"]), "以提高 Apple Music 自动连播，并显示 Spotify 的按钮",
                "中英文间距: 多个参数各自处理")
    expectEqual(Spacing.format("%2$@ · %1$@", ["A", "B"]), "B · A", "中英文间距: 按位置取参数")
    expectEqual(Spacing.format("Accessibility keeps %@’s position accurate", ["Apple Music"]), "Accessibility keeps Apple Music’s position accurate",
                "中英文间距: 英文句子原样")
    expectEqual(Spacing.format("让%@直接使用", [""]), "让直接使用", "中英文间距: 空名字不留空格")
    let onboarding = app("OnboardingView.swift")
    expectEqual(["private func fullDiskAccessPurpose(", "private func accessibilityPurpose("].map {
        sourceHas(sourceBody($0, in: onboarding), "return L10n.formatNames(template, ")
    } + [sourceHas(onboarding, "L10n.formatNames(L10n.t(\"请在系统设置的「自动化」中允许 Lyrimuse 控制%@\")"),
         sourceHas(onboarding, "L10n.formatNames(L10n.t(\"未开启时，%@可能无法正常显示歌词\")")],
                [true, true, true, true], "中英文间距: 引导页权限说明里贴着汉字的播放器名都走 formatNames")
    let channels = app("Settings/NotificationChannelsSection.swift")
    expectEqual(sourceHas(channels, "return L10n.formatNames(L10n.t(\"%1$@拒收：%2$@\"), name, head)")
                && sourceHas(channels, "L10n.formatNames(L10n.t(\"这个地址看起来是%@的。要换平台，请删除这个渠道后重新添加\"), mismatch.displayName)")
                && sourceHas(channels, "L10n.formatNames(L10n.t(\"已识别为%@，平台已自动切换\"), detected.displayName)"), true,
                "中英文间距: 推送渠道里贴着汉字的平台名走 formatNames")

    // ---- 卡片里的整行自定义内容:SettingsRawRow(insetToText:) 跟上下行标题对齐 ----
    let designSource = app("Settings/SettingsDesignSystem.swift")
    let rawRow = sourceBody("struct SettingsRawRow<Content: View>: View {", in: designSource)
    expectEqual(sourceHas(designSource, "static var textLeadingInset: CGFloat { horizontalPadding + iconWidth + iconTextSpacing }")
                && sourceHas(rawRow, "insetToText && !hasIcon ? SettingsRowMetrics.textLeadingInset : SettingsRowMetrics.horizontalPadding")
                && sourceHas(rawRow, ".padding(.leading, Self.leadingPadding(insetToText: insetToText, hasIcon: icon != nil))"), true,
                "SettingsRawRow: insetToText 不给图标时内边距直接补到 textLeadingInset,给图标时图标列 + 间距补足(14 章决策 203)")
    expectEqual(sourceHas(rawRow, "if insetToText, let icon {\nSymbolImage(name: icon, size: 13)")
                && sourceHas(rawRow, ".frame(width: SettingsRowMetrics.iconWidth, alignment: .center)")
                && !rawRow.contains("Group {"), true,
                "SettingsRawRow: 图标列只在有图标时画、自带定宽,不写成没有子视图就塌掉的 Group(14 章决策 203)")
    let settingsPage = app("SettingsView.swift")
    expectEqual(sourceHas(settingsPage, "SettingsRawRow {\nsourceGrid(LyricsSource.settingsDisplayOrder, plugins: lyricPluginStore.installed)")
                && sourceHas(settingsPage, "SettingsRawRow {\nVStack(alignment: .leading, spacing: 6) {\nText(L10n.t(\"未启用的来源\"))")
                && sourceHas(settingsPage, "SettingsRawRow {\nLyricsTextSample(")
                && sourceHas(settingsPage, "SettingsRawRow {\nVStack(alignment: .leading, spacing: 6) {\nreadingGroupTitle(L10n.t(\"汉字与韩文\"))\nSettingsEqualColumns(columns: 2, spacing: 6) {")
                && sourceHas(sourceBody("private func readingGroupBlock(_ group: ReadingGroup) -> some View {", in: settingsPage), "return SettingsRawRow {")
                && sourceHas(sourceBody("private func priorityRow(index: Int, source: LyricsPriorityEntry, visible: [LyricsPriorityEntry]) -> some View {", in: settingsPage),
                             "return SettingsRawRow {")
                && sourceHas(app("Settings/LanguagePackRow.swift"), "SettingsRawRow { packGrid }"), true,
                "SettingsRawRow: 来源格子、读音示例与格子(连同组名,14 章决策 333)、语言包格子、顺序列表按整张卡宽排,不带 insetToText(14 章决策 203)")
    expectEqual(sourceHas(sourceBody("struct SettingsNote<Content: View>: View {", in: designSource),
                          ".fixedSize(horizontal: false, vertical: true)"), true,
                "SettingsNote: 整块按理想高度排,文字 + 按钮的说明里文字不被外层压成一行截尾(14 章决策 204)")
    let toggleTile = sourceBody("struct SettingsToggleTile<Accessory: View>: View {", in: designSource)
    expectEqual(sourceHas(toggleTile, ".settingsTitleFit(title)\n.lineLimit(3)\n.fixedSize(horizontal: false, vertical: true)")
                && sourceHas(toggleTile, ".font(.system(size: 10.5))\n.foregroundStyle(isEnabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))\n.lineLimit(2)"), true,
                "SettingsToggleTile: 名字最多三行(设置窗口最窄时两列小块里长语言要三行),detail 仍两行(17 章决策 64)")
    expectEqual(sourceHas(toggleTile, "HStack(alignment: .toggleTileTitleRow, spacing: 6) {\nViewThatFits(in: .horizontal) {\nHStack(spacing: 6) {\niconView\ntitleStack(measuresDetail: false)")
                && sourceHas(toggleTile, "VStack(alignment: .trailing, spacing: 4) {\nHStack(spacing: 6) {\niconView\ntitleStack(measuresDetail: true)")
                && sourceHas(toggleTile, ".alignmentGuide(.toggleTileTitleRow) { $0[VerticalAlignment.center] }\naccessory()\n.fixedSize()")
                && sourceHas(toggleTile, ".frame(idealWidth: measuresDetail ? nil : 0)"), true,
                "SettingsToggleTile: 附加控件跟名字、开关排不下一行时换到名字下面靠右;开关在 ViewThatFits 外、两行时对齐名字那一行;detail 不参与判断(17 章决策 65)")

    // ---- 编辑台工具栏胶囊:摘要读得完(悬浮歌词 / 灵动岛) ----
    let designSystem = app("Settings/SettingsDesignSystem.swift")
    let toggleText = sourceBody("static func text(_ entries: [(title: String, isOn: Bool)]) -> String", in: designSystem)
    expectEqual(sourceHas(toggleText, "return String(format: L10n.t(\"%@ 项开启\"), \"\\(onCount)\")") && !toggleText.contains("L10n.list"), true,
                "工具栏摘要: 开关类部分开着时只报开了几项,不列标题")
    expectEqual(sourceHas(sourceBody("static func detail(_ entries: [(title: String, isOn: Bool)]) -> String", in: designSystem),
                          "return L10n.list(onTitles)"), true, "工具栏摘要: 开着的是哪几项放进悬停说明")
    expectEqual(sourceHas(app("UI/EditorToolbarButtonLabel.swift"), ".help(title + \" · \" + (detail ?? summary))"), true,
                "工具栏摘要: 悬停说明优先用整句")
    let styleRows = app("UI/OverlayStyleSettingsRows.swift")
    expectEqual(sourceHas(sourceBody("static func fontText(family: String, weight: OverlayFontWeight, size: Int) -> String", in: styleRows),
                          "guard !family.isEmpty else { return \"\\(weight.displayName) \\(sizeText)\" }"), true,
                "工具栏摘要: 系统字体(空串)不报字体名")
    let layoutBody = sourceBody("static var layout: String", in: styleRows)
    expectEqual(sourceHas(layoutBody, "OverlayAlignmentSegmentedControl.label(for: AppSettings.shared.overlayDuetAlignmentOverride)")
                && !layoutBody.contains("OverlayLineOverflowLabel"), true, "工具栏摘要: 排版只报对齐方式")
    let overlayStage = app("UI/OverlayEditorStage.swift")
    let notchStage = app("UI/NotchEditorStage.swift")
    expectEqual(sourceHas(overlayStage, "detail: SettingsToggleSummary.detail(behaviorEntries),")
                && sourceHas(overlayStage, "detail: OverlayStyleSummary.contentDetail,")
                && sourceHas(notchStage, "detail: SettingsToggleSummary.detail(expandedEntries),")
                && sourceHas(notchStage, "detail: SettingsToggleSummary.detail(behaviorEntries),"), true,
                "工具栏摘要: 报数量的几颗按钮都带悬停整句")
    // 胶囊上每截摘要约 55pt(中文 600pt 卡片列),固定文案得在这个量级里:中文 ≤5 字、英文 ≤13 个字符、繁体 ≤5 字。
    let packageDir = coreDir.deletingLastPathComponent().deletingLastPathComponent()
    var localized: [String: [String: String]] = [:]
    if let data = try? Data(contentsOf: packageDir.appendingPathComponent("Localization/Localizable.xcstrings")),
       let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let strings = root["strings"] as? [String: Any] {
        for (key, entry) in strings {
            guard let locs = (entry as? [String: Any])?["localizations"] as? [String: Any] else { continue }
            for lang in ["en", "zh-Hant"] {
                if let value = ((locs[lang] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String {
                    localized[key, default: [:]][lang] = value
                }
            }
        }
    }
    expectEqual(localized.isEmpty, false, "工具栏摘要: 读到了 Localizable.xcstrings")
    let summaryKeys = ["全部开启", "全部关闭", "%@ 项开启", "自动", "居中", "左对齐", "右对齐", "自由", "顶部居中", "底部居中",
                       "已开启", "未开启", "无副行", "自动对齐", "默认", "极简", "贴顶", "完整", "自定义"]
    let tooLong = summaryKeys.filter { key in
        guard let en = localized[key]?["en"], let hant = localized[key]?["zh-Hant"] else { return true }
        let filled = { (s: String) in s.replacingOccurrences(of: "%@", with: "9") }
        return filled(key).count > 5 || filled(hant).count > 5 || filled(en).count > 13
    }
    expectEqual(tooLong, [], "工具栏摘要: 固定文案中文 / 繁体 ≤5 字、英文 ≤13 个字符")
    expectEqual(sourceHas(app("SettingsView.swift"), "Button(allOn ? L10n.t(\"关闭全部\") : L10n.t(\"开启全部\"))"), true,
                "按钮用「开启全部 / 关闭全部」,「全部开启 / 全部关闭」只当状态摘要(法、西、韩两种语法形式不同)")

    // ---- 悬浮歌词 / 灵动岛设置的排版 ----
    let gallery = app("UI/OverlayThemeGallery.swift")
    expectEqual(sourceHas(gallery, "return Self.fitted(sung + unsung)") && !sourceBody("private func sample(", in: gallery).contains("HStack"), true,
                "主题卡: 示例字两半拼成一个 Text,整串一起缩放")
    expectEqual(sourceHas(sourceBody("private var totalHeight: CGFloat", in: notchStage), "(Self.toolbarHeight + Self.toolbarSpacing) * 2 + stageHeight")
                && !notchStage.contains("caption(stageWidth:"), true,
                "灵动岛编辑台: 舞台底下不留说明行,缩放提示在舞台里(到总开关卡的间距同悬浮歌词)")
    let notchBehavior = sourceBody("struct NotchBehaviorSettingsRows: View", in: app("SettingsView.swift"))
    expectEqual(sourceHas(notchBehavior, "SettingsTileGrid(title: L10n.t(\"收起与隐藏\"), columns: 3) { collapseAndHideTiles }")
                && sourceHas(notchBehavior, "SettingsTileGrid(title: L10n.t(\"提示\"), columns: 3) { notificationTiles }")
                && sourceHas(notchBehavior, "if inPopover {"), true,
                "灵动岛「行为」: 抽屉里分三组,浮层里平铺")
    let overlayBehavior = app("UI/OverlayBehaviorSettingsRows.swift")
    expectEqual(sourceHas(overlayBehavior, "case .dragNeedsLongPress: return AppSettings.shared.overlayPlacementMode == .free")
                && sourceHas(overlayBehavior, ".disabled(!item.isApplicable)"), true,
                "悬浮歌词「长按拖动」: 位置不是「自由」时置灰")

    // ---- 歌词窗口 / 菜单栏 / 触控栏:跨形态同名、同序 ----
    expectEqual(sourceHas(toggleText, "if entries.count == 1 { return onCount == 1 ? L10n.t(\"已开启\") : L10n.t(\"未开启\") }"), true,
                "工具栏摘要: 只有一项的开关报已开启 / 未开启,不报全部开启")
    expectEqual(OverlayDuetAlignmentOverride.allCases, [.automatic, .leading, .center, .trailing],
                "对齐方式: 悬浮歌词几档的顺序同另外几个形态(自动 / 左对齐 / 居中 / 右对齐)")
    let menuBarStage = app("UI/MenuBarEditorStage.swift")
    let menuBarColors = sourceBody("struct MenuBarColorRows: View {", in: menuBarStage)
    expectEqual(!menuBarColors.contains("SettingsTileGrid") && !menuBarColors.contains("SettingsToggleTile")
                && sourceHas(menuBarColors, "icon: \"sparkles\",\ntitle: L10n.t(\"卡拉OK效果\"),")
                && sourceHas(menuBarColors, "icon: settings.menuBarLyricsKaraoke ? \"circle.lefthalf.filled\" : \"paintpalette\","), true,
                "菜单栏「颜色」: 两颗开关和颜色行同一块行组,卡拉OK效果图标同另外几个形态,颜色行图标跟着标题换")
    expectEqual(sourceHas(menuBarStage, "settings.menuBarLyricsWidthMode == .fixed && !MenuBarPlacementRow.centerInUse(settings)\n? L10n.t(\"宽度\") : L10n.t(\"最大宽度\")")
                && sourceHas(menuBarStage, "SettingsRow(icon: \"arrow.left.and.right\", title: Self.title(settings)) {")
                && sourceHas(menuBarStage, ".accessibilityLabel(MenuBarWidthRow.title(settings))"), true,
                "菜单栏宽度滑杆: 固定宽度时叫「宽度」,自适应或放正中时叫「最大宽度」,读屏名同一个")
    expectEqual(sourceHas(menuBarStage, "parts.append(choice == .off ? L10n.t(\"无副行\") : choice.displayName)")
                && !sourceBody("private var contentSummary: String {", in: menuBarStage).contains("L10n.t(\"副行\")"), true,
                "菜单栏「内容」摘要: 副行只报档名(关掉报「无副行」),不带「副行 ·」前缀")
    expectEqual(sourceHas(notchStage, "parts.append(settings.notchSecondaryLine == .off ? L10n.t(\"无副行\") : settings.notchSecondaryLine.displayName)"),
                true, "灵动岛「歌词行」摘要: 副行只报档名,不带「副行 ·」前缀")
    let touchBarRows = app("UI/TouchBarSettingsRows.swift")
    expectEqual(sourceHas(touchBarRows, "case .content: return L10n.t(\"内容\")\ncase .color: return L10n.t(\"颜色\")")
                && sourceHas(touchBarRows, "case .layout: return \"rectangle.split.1x2\"")
                && sourceHas(touchBarRows, "SettingsRow(icon: \"paintpalette\", title: L10n.t(\"文字颜色\"),")
                && sourceHas(touchBarRows, "if settings.touchBarLyricsKaraoke { parts.append(L10n.t(\"卡拉OK效果\")) }"), true,
                "触控栏: 组名「内容 / 颜色 / 布局 / 行为」,颜色那一行叫文字颜色,布局图标同另外几个形态")
    let settingsRowBody = sourceBody("struct SettingsRow<Trailing: View>: View {", in: designSystem)
    expectEqual(sourceHas(touchBarRows, "? L10n.t(\"歌词使用封面主色；无法获取时为白色\") : nil,\ntrailingWrapsBelow: true) {")
                && sourceHas(settingsRowBody, "ViewThatFits(in: .horizontal) {\ninlineRow(measuringTitleOnly: !subtitleKeepsLine)\nstackedRow\n}")
                && sourceHas(settingsRowBody, "var subtitleKeepsLine = false")
                && sourceHas(settingsRowBody, ".frame(minWidth: 0, idealWidth: 0, alignment: .leading)"), true,
                "触控栏「文字颜色」: 四档跟标题排不下一行时换到标题下面,判据只拿标题单行宽去比(17 章决策 57)")
    expectEqual(sourceHas(app("SettingsView.swift"), "SettingsRow(icon: \"character.bubble\", title: L10n.t(\"繁简转换\"), trailingWrapsBelow: true) {"), true,
                "设置「繁简转换」: 三选一跟行名排不下一行时换到行名下面(14 章决策 213)")
    expectEqual(sourceHas(menuBarStage, "icon: \"rectangle.split.1x2\",\ntitle: L10n.t(\"布局\"),"), true,
                "菜单栏: 「布局」入口图标同歌词窗口、触控栏")
    let readout = app("UI/StableReadout.swift")
    let panelQuick = app("MenuBar/MenuBarPanelQuickSettings.swift")
    expectEqual(sourceHas(overlayStage, "StableReadout(text: widthValueText,\nwidest: String(format: L10n.t(\"%@pt\"), \"\\(Int(Self.widthRange.upperBound))\"))")
                && sourceHas(menuBarStage, "StableReadout(text: widthValueText,\nwidest: String(format: L10n.t(\"%@pt\"), \"\\(Int(AppSettings.menuBarLyricsWidthRange.upperBound))\"))")
                && sourceHas(readout, "ZStack(alignment: .trailing) {\nColor.clear.frame(width: minWidth, height: 0)\nText(widest).hidden()\nText(text)\n}")
                && sourceHas(readout, ".lineLimit(1)\n.fixedSize()")
                && sourceHas(panelQuick, "private static var readoutWidest: String { String(format: L10n.t(\"%@pt\"), \"0000\") }")
                && panelQuick.components(separatedBy: "widest: Self.readoutWidest, font: .system(size: 10))").count == 3
                && !sourceHas(panelQuick, ".frame(width: 38, alignment: .trailing)"), true,
                "滑杆读数: 编辑台宽度条按最大值那一串、菜单栏面板各滑杆一律按四位数留宽(滑杆逐行对齐),不折行,不写定宽(俄语「1270 пт」放不进 44pt / 38pt)")
    // 滑杆读数一律走 StableReadout:按最大值留宽、单行、`minWidth` 只当下限。定宽 `.frame(width: N, alignment: .trailing)`
    // 放不下时折成两行(13pt 的「100%」要 37pt)。见 14 章决策 220。
    let opacityCell = sourceBody("struct OverlayTextOpacityCell: View {", in: app("UI/OverlayStyleSettingsRows.swift"))
    expectEqual(sourceHas(opacityCell, "StableReadout(text: OverlayTextOpacity.percentText(value),\nwidest: OverlayTextOpacity.percentText(OverlayTextOpacity.range.upperBound), font: nil, minWidth: 36)")
                && sourceHas(readout, ".font(font ?? inheritedFont)")
                && sourceHas(readout, "static func points(_ upperBound: Double) -> String {\nString(format: L10n.t(\"%@pt\"), \"\\(Int(upperBound))\")"), true,
                "滑杆读数: 悬浮歌词「文字不透明度」按「100%」留宽、单行,字号沿用外面")
    let fixedReadout = try! NSRegularExpression(pattern:
        #"\.monospacedDigit\(\)\)?(?: //[^.]*)?(?: \.[A-Za-z]+\([^()]*\))*(?: //[^.]*)? \.frame\(width: [0-9.]+, alignment: \.trailing\)"#)
    var fixedReadouts: [String] = []
    for rel in (FileManager.default.enumerator(atPath: appDir.path)?.allObjects as? [String] ?? []).sorted() where rel.hasSuffix(".swift") {
        let text = app(rel)
        guard sourceBytes(text, contain: "Slider(") else { continue }
        let flat = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression) as NSString
        for m in fixedReadout.matches(in: flat as String, range: NSRange(location: 0, length: flat.length)) {
            let head = flat.substring(with: NSRange(location: max(0, m.range.location - 80), length: min(80, m.range.location)))
            if rel == "UI/LyricsWindowView.swift" && head.contains("Text(\"\\(entry.rank)\")") { continue }
            fixedReadouts.append(rel)
        }
    }
    expectEqual(fixedReadouts, [],
                "滑杆读数: 带滑杆的文件里没有定宽的数字读数(`.monospacedDigit()` 接 `.frame(width: N, alignment: .trailing)`),一律用 StableReadout")
    let panelRow = sourceBody("struct PanelQuickRow<Control: View>: View {", in: panelQuick)
    let controlCell = sourceBody("struct SettingsControlCell<Control: View>: View {", in: designSystem)
    expectEqual(sourceHas(panelRow, "ViewThatFits(in: .horizontal) {\ninline(titleSize: 11.5)\ninline(titleSize: 11.5 * 0.9)\nVStack(alignment: .leading, spacing: 4) {")
                && sourceHas(controlCell, "ViewThatFits(in: .horizontal) {\nHStack(spacing: 6) {\nlabel(fits: true)")
                && sourceHas(controlCell, "Text(title).font(.system(size: 12.5)).lineLimit(1).fixedSize()"), true,
                "面板行 / 控件小格: 名字跟控件排不下一行时控件换到名字下面,不截名字")
    let toolbarLabel = sourceBody("private func summaryView(_ summary: String) -> some View {", in: app("UI/EditorToolbarButtonLabel.swift"))
    expectEqual(sourceHas(toolbarLabel, "let candidates = EditorToolbarSummary.candidates(summary)\nreturn ViewThatFits(in: .horizontal) {")
                && sourceHas(toolbarLabel, "summaryLine(candidates[index]).fixedSize()")
                && sourceHas(toolbarLabel, "hideBelow: Self.allowsTailTruncation(summary) ? EditorToolbarSummarySlot.hideBelow : .infinity"), true,
                "编辑台工具栏摘要: 整句、少掉末尾的值几档逐个试,都放不下就整截藏掉,只有放不全的长名字才截断(04 章决策 87)")
    let toolbarLabelFile = app("UI/EditorToolbarButtonLabel.swift")
    let heldSummary = sourceBody("struct EditorToolbarHeldSummary<Content: View>: View {", in: toolbarLabelFile)
    expectEqual(sourceHas(heldSummary, "let measured = hold.measured(live: summary)\ncontent(measured)")
                && sourceHas(heldSummary, ".onChange(of: holding, initial: true) { _, now in hold.update(holding: now, live: summary) }")
                && sourceHas(heldSummary, ".editorToolbarSummarySlack(measured)")
                && sourceHas(toolbarLabelFile, "private extension View {\n/// 告诉 `EditorToolbarContentWidthRow`"), true,
                "编辑台工具栏摘要停住: 包装层交给标签占宽的、分宽量的都是停住的那一句,量宽的布局值只能经它挂(04 章决策 101)")
    let labelBody = sourceBody("struct EditorToolbarButtonLabel: View {", in: toolbarLabelFile)
    let summarySlot = sourceBody("private var summarySlot: some View {", in: toolbarLabelFile)
    expectEqual(sourceHas(labelBody, "summarySlot\n.clipped()\n.layoutPriority(-1)")
                && sourceHas(summarySlot, "if let measuredSummary, measuredSummary != summary {\nsummaryFrame(summaryView(measuredSummary))\n.hidden()\n.overlay(alignment: .leading) {\nsummaryLine(summary)\n.frame(maxWidth: .infinity, alignment: .leading)")
                && sourceHas(summarySlot, "} else {\nsummaryFrame(summaryView(summary))")
                && sourceHas(labelBody, ".help(title + \" · \" + (detail ?? summary))"), true,
                "编辑台工具栏摘要: 浮层开着时按停住的那句占宽、藏着,上面画现值(放不下尾部截断、不藏),按钮上的字当场换、宽度不变(04 章决策 119)")
    let heldHosts: [(name: String, source: String, holding: String, rows: Int)] = [
        ("悬浮歌词", app("UI/OverlayEditorStage.swift"), "popover != nil", 2),
        ("灵动岛", app("UI/NotchEditorStage.swift"), "popover != nil", 2),
        ("歌词窗口", app("SettingsView.swift"), "lyricsWindowPopover != nil", 1),
    ]
    let contentWidthHosts = (FileManager.default.enumerator(atPath: appDir.path)?.allObjects as? [String] ?? [])
        .filter { $0.hasSuffix(".swift") && $0 != "UI/EditorToolbarButtonLabel.swift" && sourceBytes(app($0), contain: "EditorToolbarContentWidthRow(") }
        .sorted()
    expectEqual(contentWidthHosts, ["SettingsView.swift", "UI/NotchEditorStage.swift", "UI/OverlayEditorStage.swift"],
                "编辑台工具栏摘要停住: 按内容分宽的工具栏都要接上 EditorToolbarHeldSummary,新加一段就补进下面的名单(04 章决策 101)")
    for host in heldHosts {
        expectEqual(sourceHas(host.source, "EditorToolbarHeldSummary(summary:")
                    && sourceHas(host.source, ".measuring(measured)")
                    && !host.source.contains("withSummary(")
                    && host.source.components(separatedBy: ".environment(\\.editorToolbarHoldsSummaries, \(host.holding))").count - 1 == host.rows,
                    true, "编辑台工具栏摘要停住: \(host.name)工具栏按钮包在 EditorToolbarHeldSummary 里,标签按停住那句量宽、画现值,每行按有没有浮层开着设停住(04 章决策 101、119)")
    }
    expectEqual(sourceHas(toolbarLabelFile, "min(textWidth(text) - summaryFloor, summaryWidth)")
                && sourceHas(toolbarLabelFile, "let full = summaryLineWidth(summary)")
                && sourceHas(toolbarLabelFile, ".map { max(full - summaryLineWidth($0) - 1, 0) }"), true,
                "编辑台工具栏摘要: 落档按「间隔点 + 文字」那一截的宽算、夹在上限里,长摘要不多估能让出的宽")
    let overlayColors = sourceBody("struct OverlayColorSettingsRows: View {", in: styleRows)
    expectEqual(sourceHas(overlayColors, "title: pairedKaraokeColors ? L10n.t(\"已唱颜色\") : L10n.t(\"文字颜色\")) {")
                && sourceHas(overlayColors, "label: { $0 ? L10n.t(\"跟随封面\") : L10n.t(\"自定义\") },"), true,
                "悬浮歌词「颜色」: 开着卡拉OK时文字颜色那一格叫已唱颜色,下拉选项叫「自定义」")
    expectEqual(sourceHas(app("Settings/WebLyricsSettingsCard.swift"),
                          "note: settings.webLyricsAllowLAN ? L10n.t(\"更改后需重新扫码连接\") : L10n.t(\"更改后需重新打开本机地址\"))"),
                true, "网页歌词「端口」: 说明按局域网开没开写")
    let pageScroll = sourceBody("private struct FixedWidthScrollView<Content: View>: View {", in: app("Settings/SettingsDesignSystem.swift"))
    expectEqual(sourceHas(pageScroll, "SettingsPageColumnLayout {\nColor.clear\n.containerRelativeFrame(.horizontal)")
                && !sourceHas(pageScroll, "content()\n.containerRelativeFrame")
                && !pageScroll.contains("onGeometryChange") && !pageScroll.contains("GeometryReader"), true,
                "设置页滚动: 容器宽只当探针量,内容宽交给 SettingsPageColumnLayout 定,不直接按容器宽排")
    let columnLayout = sourceBody("private struct SettingsPageColumnLayout: Layout {", in: app("Settings/SettingsDesignSystem.swift"))
    expectEqual(sourceHas(columnLayout, "SettingsPageContentWidth.resolve(")
                && sourceHas(columnLayout, "return CGSize(width: proposal.width ?? width, height: height)")
                && !columnLayout.contains("@State"), true,
                "设置页滚动: 内容宽经 SettingsPageContentWidth 判定,报给 ScrollView 的仍是提议宽,不存状态")
    // 常驻滚动条 17pt。提议宽 = ScrollView 给内容的宽,容器宽 = containerRelativeFrame 量到的宽。
    let pageWidthCases: [(visible: CGFloat, container: CGFloat, want: CGFloat, label: String)] = [
        (881, 898, 898, "常驻滚动条占了 17pt: 按容器宽排,卡片列不左移"),
        (898, 898, 898, "没有滚动条: 两者相等"),
        (693, 898, 693, "容器把 205pt 浮动侧栏也算进来: 只按可见区宽排,不往右溢出"),
        (676, 898, 676, "浮动侧栏 + 常驻滚动条: 只按可见区宽排"),
        (0, 898, 0, "最小尺寸查询(提议宽 0): 不拿容器宽撑开"),
        (700, 690, 700, "容器比提议还窄: 按提议宽"),
    ]
    // 歌词源「测试」:用完每日额度的源报 daily_quota_exhausted,带上引擎给的恢复时刻,按本机时区、界面语言写成时刻(09 章决策 387)。
    let failureReason = app("LyricSourceFailureReason.swift")
    expectEqual(sourceHas(sourceBody("static func text(forCode code: String, resumeAt: Date?) -> String", in: failureReason), """
                    if code == "daily_quota_exhausted", let resumeAt {
                    return String(format: L10n.t("今日请求额度已用完，%@ 恢复"),
                    resumeAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.locale)))
                    }
                    return text(forCode: code)
                    """)
                && sourceHas(failureReason, "case \"daily_quota_exhausted\":"), true,
                "歌词源测试: 额度用完报恢复时刻,没带时刻只说用完")
    let testService = app("Settings/LyricSourceTestService.swift")
    expectEqual(sourceHas(testService, "let resumeAt: Double?")
                && sourceHas(testService, "resumeAt: raw.resumeAt.map { Date(timeIntervalSince1970: $0) })")
                && sourceHas(testService, "LyricSourceFailureReason.text(forCode: reasonCode, resumeAt: resumeAt)"), true,
                "歌词源测试: 读引擎结果行的 resumeAt(unix 秒)交给原因文案")
    expectEqual(lyricsView.components(separatedBy: "detail: result.reasonText)").count - 1, 2,
                "歌词源测试: 单测和全部测试两处都按结果行(带恢复时刻)出原因")
    // 「搜索候选歌词」弹窗的源可用情况:额度用完的源同样带恢复时刻,复用同一条文案(09 章决策 387)。
    let searchSheet = app("LyricsManager/LyricsSearchSheet.swift")
    let searchService = app("LyricsManager/LyricsSearchService.swift")
    expectEqual(sourceHas(searchService, "sourceResumeAt: raw.sourceResumeAt ?? [:],")
                && sourceHas(searchService, "let sourceResumeAt: [String: Double]?")
                && sourceHas(searchSheet, "sourceResumeAt = update.sourceResumeAt")
                && sourceHas(searchSheet, "LyricSourceFailureReason.text(forCode: $0, resumeAt: sourceResumeAt[source].map { Date(timeIntervalSince1970: $0) })"),
                true, "搜索候选: 额度用完的源读引擎的 sourceResumeAt,经同一条文案显示恢复时刻")
    expectEqual(sourceHas(sourceBody("private func sourceTestAccessory(_ source: LyricsSource) -> some View", in: lyricsView), """
                    .onReceive(NotificationCenter.default.publisher(for: DebugDeepLinks.hoverNoteNotification)) { note in
                    let query = note.object as? String ?? ""
                    if !query.isEmpty, tooltip?.contains(query) == true {
                    accessoryHoverSource = source
                    """), true,
                "歌词源测试: debug/hover-note 能弹出测试结果的原因气泡(不提前台验文案)")
    for c in pageWidthCases {
        expectEqual(SettingsPageContentWidth.resolve(visible: c.visible, container: c.container, scrollerWidth: 17), c.want,
                    "设置页内容宽: \(c.label)")
    }
}
