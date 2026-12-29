import LyrimuseCore
import Foundation

// 更新频道:版本号解析 / 构建号映射(与 lyrimuse/scripts/build-version.sh 交叉校验)/ Release 列表解析 /
// 「接收测试版更新」该读哪份 appcast。由 main.swift 的注册表按组调用。

private typealias F = SoftwareUpdateFlow
private typealias R = SoftwareUpdateCheckRules
private typealias V = ReleaseVersion
private typealias CS = UpdateSource.CheckState
private typealias RA = UpdateSource.RetryAction
private typealias S = UpdateCheckSender

/// 「版本列表」几条里走一遍检查的结果:每一轮读的地址(nil = 默认地址)、最后记下的结果、记给遥测的源。
private struct Round: Equatable {
    var feeds: [String?]
    var result: String?
    var source: String
}
private typealias L = SoftwareUpdateIdleLine

@MainActor
func runUpdateChannelTests() {
    // ---- ReleaseVersion(「接收测试版」开关)----
    //
    // 为什么正式版是 X.Y.Z.1000、预发布是分区第四段:Sparkle 的 SUStandardVersionComparator 实测把 "-" 之后全部
    // 忽略("1.6.0-beta.1" == "1.6.0","beta.2" == "beta.1"),构建号必须是纯数字四段。这一组钉的是 Swift 镜像;
    // 真源是 shell 脚本,下面用一张表交叉校验两边一致。
    do {
        print("\n== 版本号与构建号 ==")
        expectEqual(V(tag: "v1.6.0")?.buildNumberString, "1.6.0.1000", "构建号: 正式版第四段 1000")
        expectEqual(V(tag: "1.6.0")?.displayString, "1.6.0", "解析: 不带 v 也认")
        expectEqual(V(tag: "v1.6.0-alpha.3")?.buildNumberString, "1.6.0.3", "构建号: alpha.N → N")
        expectEqual(V(tag: "v1.6.0-beta.2")?.buildNumberString, "1.6.0.102", "构建号: beta.N → 100+N")
        expectEqual(V(tag: "v1.6.0-rc.1")?.buildNumberString, "1.6.0.501", "构建号: rc.N → 500+N")
        expectEqual(V(tag: "v1.6.0-beta.2")?.displayString, "1.6.0-beta.2", "展示版本: tag 去 v 原文")
        expectEqual(V(tag: "v1.6.0-beta.2")?.isPrerelease, true, "预发布判定: 带后缀")
        expectEqual(V(tag: "v1.6.0")?.isPrerelease, false, "预发布判定: 不带后缀")
        expectEqual(V(tag: "v1.0.99999999999999999999") == nil, true, "解析: 数字段超出 Int 范围 → nil,不崩")
        expectEqual(V(tag: "v0.0.0")?.buildNumberString, "0.0.0.1000", "构建号: 0.0.0 占位版也合法")
        for bad in ["v1.6", "v1.6.0.1", "v1.6.0-beta", "v1.6.0-beta.0", "v1.6.0-foo.1", "v1.6.0-beta.400",
                    "v1.6.0-rc.500", "v1.6.0-alpha.100", "v01.6.0", "v1.6.0-beta.01", "1.6.0-", "", "dev-abc1234",
                    "v1.6.0-beta.1-extra", "v1.6.0 ", "v1.6.0-BETA.1", "v1.6.0-beta.1000"] {
            expectEqual(V(tag: bad) == nil, true, "解析: 拒绝 \(bad.isEmpty ? "空串" : bad)")
        }
        // 大小:alpha < beta < rc < 正式 < 下一补丁;跨段按数字不按字符串(1.10 > 1.6)。
        let order = ["v1.5.0", "v1.6.0-alpha.1", "v1.6.0-alpha.99", "v1.6.0-beta.1", "v1.6.0-beta.10",
                     "v1.6.0-rc.1", "v1.6.0", "v1.6.1-alpha.1", "v1.10.0"]
        let parsed = order.compactMap { V(tag: $0) }
        expectEqual(parsed.count, order.count, "大小: 样本全部能解析")
        expectEqual(parsed.sorted().map(\.displayString), parsed.map(\.displayString),
                    "大小: alpha < beta < rc < 正式 < 下一补丁,跨段按数字不按字符串")
        expectEqual(V(tag: "v1.6.0-beta.10")! > V(tag: "v1.6.0-beta.9")!, true, "大小: beta.10 > beta.9(Sparkle 自己比不出来,构建号替它比)")
        expectEqual(V(tag: "v1.6.0")! > V(tag: "v1.6.0-rc.1")!, true, "大小: 正式版压过 rc")
        expectEqual(V(tag: "v1.6.0") == V(tag: "1.6.0"), true, "相等: v 前缀不影响")

        // 与 scripts/build-version.sh 交叉校验:那份 shell 是构建时的真源(build.sh 写 Info.plist、release.yml 生成
        // appcast),这里的 Swift 只是运行时镜像。任何一边改了映射,这一组当场红。
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let script = repoRoot.appendingPathComponent("lyrimuse/scripts/build-version.sh").path
        expectEqual(FileManager.default.isExecutableFile(atPath: script), true, "交叉校验: build-version.sh 在且可执行")
        let accepted = order + ["v0.0.0", "v2.0.0-rc.499", "v2.0.0-beta.399", "v2.0.0-alpha.99", "1.6.0-beta.2"]
        let rejected = ["v1.6", "v1.6.0-beta", "v1.6.0-foo.1", "v1.6.0-beta.400", "v01.6.0", "v1.6.0-beta.01",
                        "1.6.0.1000", "v1.6.0-BETA.1", ""]
        // 每个 tag 起一次 bash,各次互不相干:并发跑,串行要一秒多。
        let tags = accepted + rejected
        let results = UpdateChannelScriptResults(count: tags.count)
        DispatchQueue.concurrentPerform(iterations: tags.count) { i in
            results.slots[i] = ProcessRunner.run("/bin/bash", [script, tags[i]], timeout: 10)
        }
        for (i, tag) in accepted.enumerated() {
            let result = results.slots[i]
            expectEqual(result?.succeeded, true, "交叉校验: 脚本接受 \(tag)")
            expectEqual(result?.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines), V(tag: tag)?.buildNumberString,
                        "交叉校验: \(tag) 两边构建号一致")
        }
        for (i, bad) in rejected.enumerated() {
            let result = results.slots[accepted.count + i]
            expectEqual(result?.succeeded, false, "交叉校验: 脚本同样拒绝 \(bad.isEmpty ? "空串" : bad)")
        }
    }

    // ---- UpdateChannel(Release 列表 → 该读哪份 appcast)----
    do {
        print("\n== 测试版频道 ==")
        let json = """
        [
          {"tag_name":"v1.6.0-beta.2","prerelease":true,"draft":false},
          {"tag_name":"v1.6.0-beta.3","prerelease":true,"draft":true},
          {"tag_name":"v1.5.0","prerelease":false,"draft":false},
          {"tag_name":"nightly","prerelease":true,"draft":false},
          {"tag_name":"v1.4.0","prerelease":false,"draft":false}
        ]
        """
        let releases = UpdateChannel.parseReleases(Data(json.utf8))
        expectEqual(releases?.count, 5, "解析: 五条都读到(含 draft 与不合形态的 tag)")
        expectEqual(releases?.first, UpdateChannel.Release(tag: "v1.6.0-beta.2", prerelease: true, draft: false), "解析: 三个字段")
        expectEqual(UpdateChannel.newestRelease(releases ?? [])?.tag, "v1.6.0-beta.2",
                    "挑选: 非 draft、能解析里版本最高的 → beta.2(draft 的 beta.3 不算,nightly 解析不了跳过)")
        expectEqual(UpdateChannel.betaFeedURL(releases: releases ?? [])?.absoluteString,
                    "https://github.com/Yudaotor/lyrimuse/releases/download/v1.6.0-beta.2/appcast.xml",
                    "挑选: appcast 在它自己的 tag 目录下,不是 latest")
        let after = [UpdateChannel.Release(tag: "v1.6.0-beta.2", prerelease: true, draft: false),
                     UpdateChannel.Release(tag: "v1.6.0", prerelease: false, draft: false)]
        expectEqual(UpdateChannel.newestRelease(after)?.tag, "v1.6.0", "挑选: 同号正式版压过 beta(beta 用户也被带回正式版)")
        expectEqual(UpdateChannel.betaFeedURL(releases: []), nil, "挑选: 空列表 → nil(退回默认 latest)")
        expectEqual(UpdateChannel.betaFeedURL(releases: [UpdateChannel.Release(tag: "nightly", prerelease: true, draft: false)]), nil,
                    "挑选: 全是解析不了的 tag → nil")
        expectEqual(UpdateChannel.parseReleases(Data("{\"tag_name\":\"v1\"}".utf8)) == nil, true, "解析: 顶层不是数组 → nil")
        expectEqual(UpdateChannel.parseReleases(Data("[{\"prerelease\":true}]".utf8)) == nil, true, "解析: 缺 tag_name → 整份不信")
        expectEqual(UpdateChannel.parseReleases(Data("[]".utf8))?.isEmpty, true, "解析: 空数组 → 空列表(不是 nil)")
        let now = Date()
        expectEqual(UpdateChannel.shouldRefresh(now: now, fetchedAt: nil, retryNotBefore: nil), true, "刷新: 从没取过 → 取")
        expectEqual(UpdateChannel.shouldRefresh(now: now, fetchedAt: now.addingTimeInterval(-600), retryNotBefore: nil), false, "刷新: 10 分钟前取过 → 不取")
        expectEqual(UpdateChannel.shouldRefresh(now: now, fetchedAt: now.addingTimeInterval(-7200), retryNotBefore: nil), true, "刷新: 超过 1 小时 → 取")
        expectEqual(UpdateChannel.shouldRefresh(now: now, fetchedAt: now.addingTimeInterval(600), retryNotBefore: nil), true, "刷新: 取数时间在未来(时钟回拨)→ 当过期")
        expectEqual(UpdateChannel.shouldRefresh(now: now, fetchedAt: nil, retryNotBefore: now.addingTimeInterval(60)), false, "刷新: 退避期内连首次也不发")
        expectEqual(UpdateChannel.releasesAPIURL.host, "api.github.com", "地址: 只打 api.github.com(01 章对外请求表已登记这个 host)")
        expectEqual(UpdateChannel.appcastURL(forTag: "v1.6.0").absoluteString.hasPrefix("https://github.com/Yudaotor/lyrimuse/releases/download/v1.6.0/"), true,
                    "地址: appcast 目录与 release.yml 里 enclosure 的目录同形")

        // 真网核对(默认不跑):LYRIMUSE_LIVE_GITHUB=1 时真的拉一次 Release 列表,断言解析得动、挑出来的是个合法版本。
        if ProcessInfo.processInfo.environment["LYRIMUSE_LIVE_GITHUB"] == "1" {
            print("\n== 测试版频道真网核对 ==")
            let sem = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var payload: Data?
            var request = URLRequest(url: UpdateChannel.releasesAPIURL)
            request.timeoutInterval = 15
            request.setValue("Lyrimuse-selftest", forHTTPHeaderField: "User-Agent")
            URLSession.shared.dataTask(with: request) { data, _, _ in payload = data; sem.signal() }.resume()
            _ = sem.wait(timeout: .now() + 20)
            let live = payload.flatMap(UpdateChannel.parseReleases)
            expectEqual((live?.count ?? 0) > 0, true, "真网: Release 列表拉得到且解析得动(\(live?.count ?? 0) 条)")
            let newest = UpdateChannel.newestRelease(live ?? [])
            expectEqual(newest != nil, true, "真网: 挑得出版本最高的 Release(\(newest?.tag ?? "-"))")
        }
    }

    // ---- 发版说明按原文缓存(契约) ----
    do {
        let page = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/Settings/SoftwareUpdatePage.swift"),
            encoding: .utf8)) ?? ""
        expectEqual(page.contains("if let hit = cache.first(where: { $0.html == html }) { return hit.rendered }")
                    && page.contains("private static func parse(html: String) -> AttributedString?"), true,
                    "发版说明(契约): 同一份 HTML 只在主线程上解一次")
        expectEqual(!page.contains("notesCollapsedHeight") && !page.contains("LinearGradient")
                    && page.contains("ScrollView(.vertical)") && page.contains("ChangelogLink(version: item.version)"), true,
                    "发版说明(契约): 不截断不渐隐、在卡里滚动看全,卡头右侧是「更新日志」")
    }

    // ---- 「软件更新」页发起检查:会话正给用户看着时 Sparkle 只回 showUpdateInFocus ----
    do {
        print("\n== 软件更新页:再查一次不卡在「正在检查」 ==")
        expectEqual(R.startsCheck(flow: .idle, holdingReply: true, canCheck: true), false,
                    "发起检查: 已查到新版、攥着「找到了」没答时不再发(Sparkle 只会拉到前面)")
        expectEqual(R.startsCheck(flow: .readyToInstall, holdingReply: true, canCheck: true), false,
                    "发起检查: 下完待装时不再发")
        expectEqual(R.startsCheck(flow: .idle, holdingReply: false, canCheck: true), true, "发起检查: 没有会话照常发")
        expectEqual(R.startsCheck(flow: .failed(SoftwareUpdateFailure(stage: .update, reason: .system("x"))), holdingReply: false, canCheck: true), true, "发起检查: 失败后重试照常发")
        expectEqual(R.startsCheck(flow: .idle, holdingReply: false, canCheck: false), false, "发起检查: Sparkle 不接受时不发")
        for busy: F in [.checking, .downloading(received: 1, expected: 2), .extracting(progress: 0.5),
                        .installing(applicationTerminated: false)] {
            expectEqual(R.startsCheck(flow: busy, holdingReply: false, canCheck: true), false,
                        "发起检查: \(busy) 时不发、进度不被「正在检查」盖掉")
        }
        expectEqual([R.flowAfterFailedInstall(current: .installing(applicationTerminated: false), holdingReply: false),
                     R.flowAfterFailedInstall(current: .readyToInstall, holdingReply: false),
                     R.flowAfterFailedInstall(current: .readyToInstall, holdingReply: true),
                     R.flowAfterFailedInstall(current: .failed(SoftwareUpdateFailure(stage: .update, reason: .system("x"))), holdingReply: false),
                     R.flowAfterFailedInstall(current: .downloading(received: 1, expected: 2), holdingReply: false)],
                    [.idle, .idle, .readyToInstall, .failed(SoftwareUpdateFailure(stage: .update, reason: .system("x"))), .downloading(received: 1, expected: 2)],
                    "装了没成: 正在安装、答过 install 后停在「下完待装」而手里没有答复的回空闲;还攥着答复、失败、下载中的不动")
        let stuck = R.flowAfterFailedInstall(current: .readyToInstall, holdingReply: false)
        expectEqual(R.startsCheck(flow: stuck, holdingReply: false, canCheck: true), true,
                    "装了没成: 回空闲之后「立即重启」能重新发起检查(停在「下完待装」时点了没反应)")
        expectEqual(R.flowAfterFocusRequest(current: .checking, flowBeforeCheck: .idle), .idle,
                    "拉到前面: 页面刚进的「正在检查」退回发起前")
        expectEqual(R.flowAfterFocusRequest(current: .checking, flowBeforeCheck: .downloading(received: 5, expected: 9)),
                    .downloading(received: 5, expected: 9), "拉到前面: 下载中被盖掉的进度退回来")
        expectEqual(R.flowAfterFocusRequest(current: .checking, flowBeforeCheck: nil), .checking,
                    "拉到前面: Sparkle 已开始的那次检查不动")
        expectEqual(R.flowAfterFocusRequest(current: .readyToInstall, flowBeforeCheck: .idle), .readyToInstall,
                    "拉到前面: 不在「正在检查」时不动")
        expectEqual(R.flowAfterFocusRequest(current: .checking, flowBeforeCheck: .checking), .idle,
                    "拉到前面: 发起前也是「正在检查」时回到空闲,不留在原地")

        let sparkle = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/Settings/SparkleUpdaterManager.swift"),
            encoding: .utf8)) ?? ""
        let gate = "guard SoftwareUpdateCheckRules.startsCheck(flow: flow, holdingReply: holdingReply, canCheck: canCheckForUpdates)"
        expectEqual(sourceHas(sourceBody("func checkForUpdates()", in: sparkle), gate)
                    && sourceHas(sourceBody("func installPendingUpdate()", in: sparkle), gate), true,
                    "软件更新页(契约): 「检查更新」与「立即更新」发起检查前都过同一道判断")
        // ---- updater 启动时机:不在启动阶段 start(15 章决策 180) ----
        let managerInit = sourceBody("private init()", in: sparkle)
        expectEqual(managerInit.contains("updater.start()") || managerInit.contains("startUpdaterIfNeeded("), false,
                    "Sparkle 启动时机(契约): init 里不 start,只排延后的那次")
        expectEqual(sourceHas(managerInit, "scheduleDeferredStart()"), true, "Sparkle 启动时机(契约): init 排延后 start")
        let deferred = sourceBody("private func scheduleDeferredStart()", in: sparkle)
        expectEqual(sourceHas(deferred, "DispatchQueue.main.asyncAfter(deadline: .now() + Self.deferredStartDelay)")
                        && sourceHas(deferred, "guard !LaunchPhase.isLaunching else { scheduleDeferredStart() return }")
                        && sourceHas(deferred, "startUpdaterIfNeeded(reason: \"deferred\")"), true,
                    "Sparkle 启动时机(契约): 到点还在启动阶段就再等一轮,过了才 start")
        expectEqual(sourceHas(sparkle, "static let deferredStartDelay: TimeInterval = 60"), true,
                    "Sparkle 启动时机(契约): 启动后 60 秒才 start,躲开启动那一阵磁盘和加载锁")
        let starter = sourceBody("private func startUpdaterIfNeeded(reason: String)", in: sparkle)
        expectEqual(sourceHas(starter, "guard updaterStartedAt == nil else { return } updaterStartedAt = Date()")
                        && sourceHas(starter, "try updater.start()")
                        && sparkle.components(separatedBy: "try updater.start()").count == 2, true,
                    "Sparkle 启动时机(契约): 只有 startUpdaterIfNeeded 一处 start,只 start 一次")
        expectEqual(sourceHas(sourceBody("private func sendCheck(", in: sparkle), "startUpdaterIfNeeded(reason: \"check\")")
                        && sourceHas(sourceBody("private func fireCheck(", in: sparkle), "startUpdaterIfNeeded(reason: \"check\")"), true,
                    "Sparkle 启动时机(契约): 发检查前就地 start,手动检查、换源、开测试版不等那 60 秒")
        expectEqual(sourceHas(sparkle, "var canCheckForUpdates: Bool { updaterStartedAt == nil || updater.canCheckForUpdates }"), true,
                    "Sparkle 启动时机(契约): 还没 start 时「检查更新」照样可点")
        let afterLaunch = sourceBody("private func afterLaunch()", in: sparkle)
        expectEqual(afterLaunch.contains("checkForUpdatesInBackground") || !sourceHas(afterLaunch, "recheckAfterStart = true"), false,
                    "Sparkle 启动时机(契约): 装好重启的补查不在 afterLaunch 里直接发(那时还没 start),记下来")
        expectEqual(sourceHas(starter, "guard reason == \"deferred\", automaticallyChecksForUpdates else { return }")
                        && sourceHas(starter, "updater.checkForUpdatesInBackground()"), true,
                    "Sparkle 启动时机(契约): 延后 start 那一刻补查;被检查请求就地 start 的不再补")
        expectEqual(sourceHas(sparkle, "case .focusRequested: let restored = SoftwareUpdateCheckRules.flowAfterFocusRequest("), true,
                    "软件更新页(契约): 收到 showUpdateInFocus 时退回发起前的进行态")
        expectEqual(sourceHas(sourceBody("private func beginPageCheck(", in: sparkle), "flowBeforeCheck = flow"), true,
                    "软件更新页(契约): 发起检查时记下之前的进行态")

        print("\n== 软件更新页:后台检查查成了,页面上的「更新失败」让位 ==")
        let failed = F.failed(SoftwareUpdateFailure(stage: .update, reason: .system("x")))
        let ok = [TelemetryUpdateStatus.upToDate, TelemetryUpdateStatus.osTooOld, TelemetryUpdateStatus.available]
        expectEqual(ok.map { R.flowAfterCheckResult(current: failed, result: $0) }, [.idle, .idle, .idle],
                    "失败让位: 已是最新、系统太旧、找到新版都把「更新失败」换成空闲(页面按待装项 / 上次检查时间显示)")
        let failures = [TelemetryUpdateStatus.errorAppcast, TelemetryUpdateStatus.errorDownload, TelemetryUpdateStatus.errorNetwork,
                        TelemetryUpdateStatus.errorSignature, TelemetryUpdateStatus.errorInstall, TelemetryUpdateStatus.errorOther]
        expectEqual(failures.map { R.flowAfterCheckResult(current: failed, result: $0) }, failures.map { _ in failed },
                    "失败让位: 后台那一轮又失败了,页面照旧显示「更新失败」")
        expectEqual(R.flowAfterCheckResult(current: failed, result: nil), failed, "失败让位: 用户取消(结果 nil)不动")
        expectEqual(R.resultsClearingFailure.isSubset(of: Set(TelemetryUpdateStatus.lastCheckResults))
                        && R.resultsClearingFailure.isDisjoint(with: UpdateSource.retryableResults), true,
                    "失败让位: 让位的结果都是遥测名单里的取值,跟会排补查的网络失败不重叠")
        let others: [F] = [.checking, .downloading(received: 1, expected: 2), .extracting(progress: 0.5), .readyToInstall,
                           .installing(applicationTerminated: false), .idle]
        let overwritten = others.flatMap { flow in (ok + failures + [nil]).compactMap { result -> String? in
            R.flowAfterCheckResult(current: flow, result: result) == flow ? nil : "\(flow) <- \(result ?? "nil")"
        } }
        expectEqual(overwritten, [], "失败让位: 正在检查、下载、解包、待装、安装中、空闲时,后台哪一种结果都不改页面状态")
        let bridge = sourceBody("private func handle(_ event: UpdaterDelegateBridge.Event)", in: sparkle)
        let cycle = bridge.components(separatedBy: "case .cycleFinished(").dropFirst().first?
            .components(separatedBy: "case .appcastLoaded:").first ?? ""
        expectEqual(sourceHas(cycle, "flow = SoftwareUpdateCheckRules.flowAfterCheckResult(current: flow, result: result) resetSourceForNextCheck()"),
                    true, "失败让位(契约): 一轮检查结束(含补查)按这一轮的结果收回页面上的「更新失败」")
        let notFound = bridge.components(separatedBy: "case .notFound, .skipped:").dropFirst().first?
            .components(separatedBy: "case .cycleFinished(").first ?? ""
        let clearAt = notFound.range(of: "flow = SoftwareUpdateCheckRules.flowAfterCheckResult(current: flow, result: TelemetryUpdateStatus.upToDate)")
        let withdrawAt = notFound.range(of: "if case .notFound = event, !holdingReply, flow == .idle {")
        expectEqual(clearAt != nil && withdrawAt != nil && clearAt!.lowerBound < withdrawAt!.lowerBound, true,
                    "失败让位(契约): 后台没查到新版时先收回「更新失败」,再按空闲撤掉先前查到、还没下的那版")
    }

    // ---- 已下好的更新:自己挑时机装、提醒(UpdateAutoInstall,15 章决策 137)----
    do {
        print("\n== 已下好的更新自己装 ==")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let quiet = now.addingTimeInterval(-UpdateAutoInstall.quietAfterPlayback)
        func c(enabled: Bool = true, playing: Bool = false, since: Date? = quiet, locked: Bool = false,
               saver: Bool = false, wake: Date? = nil, idle: TimeInterval = 0, window: Bool = false,
               unsaved: Bool = false) -> UpdateAutoInstall.Conditions {
            UpdateAutoInstall.Conditions(autoInstallEnabled: enabled, isPlaying: playing, notPlayingSince: since, screenLocked: locked,
                         screenSaverRunning: saver, lastWake: wake, userIdleSeconds: idle,
                         blockingWindowOpen: window, unsavedEdits: unsaved)
        }
        expectEqual(UpdateAutoInstall.verdict(c(enabled: false, locked: true), now: now), .wait(.disabled), "自己装: 「自动下载并安装」关着不装")
        expectEqual(UpdateAutoInstall.verdict(c(playing: true, since: nil, locked: true, idle: 3600), now: now), .wait(.playing),
                    "自己装: 放歌时锁屏、闲置都不装")
        expectEqual(UpdateAutoInstall.verdict(c(since: now.addingTimeInterval(-UpdateAutoInstall.quietAfterPlayback + 1), locked: true), now: now),
                    .wait(.recentlyPlayed), "自己装: 停播差一秒满时长不装")
        expectEqual(UpdateAutoInstall.verdict(c(since: nil, locked: true), now: now), .wait(.recentlyPlayed), "自己装: 不知道停了多久当刚停")
        expectEqual(UpdateAutoInstall.verdict(c(locked: true), now: now), .install(.screenLocked), "自己装: 停满时长 + 锁屏 → 装")
        expectEqual(UpdateAutoInstall.verdict(c(saver: true), now: now), .install(.screenSaver), "自己装: 停满时长 + 屏保 → 装")
        expectEqual(UpdateAutoInstall.verdict(c(wake: now.addingTimeInterval(-60)), now: now), .install(.wake), "自己装: 刚唤醒一分钟 → 装")
        expectEqual(UpdateAutoInstall.verdict(c(wake: now.addingTimeInterval(-UpdateAutoInstall.wakeWindow)), now: now), .install(.wake), "自己装: 唤醒窗口含边界")
        expectEqual(UpdateAutoInstall.verdict(c(wake: now.addingTimeInterval(-UpdateAutoInstall.wakeWindow - 1)), now: now), .wait(.userActive),
                    "自己装: 唤醒超过窗口不算刚唤醒")
        expectEqual(UpdateAutoInstall.verdict(c(wake: now.addingTimeInterval(30)), now: now), .wait(.userActive), "自己装: 唤醒时刻在将来不算")
        expectEqual(UpdateAutoInstall.verdict(c(idle: UpdateAutoInstall.userIdleThreshold), now: now), .install(.idle), "自己装: 闲置满时长 → 装")
        expectEqual(UpdateAutoInstall.verdict(c(idle: UpdateAutoInstall.userIdleThreshold - 1), now: now), .wait(.userActive), "自己装: 闲置差一秒、没锁屏 → 不装")
        expectEqual(UpdateAutoInstall.verdict(c(locked: true, unsaved: true), now: now), .wait(.unsavedEdits), "自己装: 锁屏但有没存的修改不装")
        expectEqual(UpdateAutoInstall.verdict(c(locked: true, window: true), now: now), .wait(.blockingWindow), "自己装: 锁屏但设置 / 歌词管理开着不装")
        expectEqual(UpdateAutoInstall.verdict(c(idle: 3600, window: true, unsaved: true), now: now), .wait(.unsavedEdits),
                    "自己装: 没存的修改先于窗口报")
        expectEqual(UpdateAutoInstall.verdict(c(locked: true, saver: true, wake: now, idle: 3600), now: now), .install(.screenLocked),
                    "自己装: 几种时机同时成立时报锁屏")
        expectEqual(UpdateAutoInstall.verdict(c(playing: true, since: nil).simulating(.locked, now: now), now: now), .wait(.playing),
                    "自己装(模拟): 模拟锁屏照样挡在放歌")
        expectEqual(UpdateAutoInstall.verdict(c().simulating(.locked, now: now), now: now), .install(.screenLocked), "自己装(模拟): 锁屏")
        expectEqual(UpdateAutoInstall.verdict(c().simulating(.screensaver, now: now), now: now), .install(.screenSaver), "自己装(模拟): 屏保")
        expectEqual(UpdateAutoInstall.verdict(c().simulating(.wake, now: now), now: now), .install(.wake), "自己装(模拟): 刚唤醒")
        expectEqual(UpdateAutoInstall.verdict(c().simulating(.idle, now: now), now: now), .install(.idle), "自己装(模拟): 闲置")
        expectEqual(UpdateAutoInstall.verdict(c(window: true).simulating(.idle, now: now), now: now), .wait(.blockingWindow),
                    "自己装(模拟): 模拟闲置照样挡在窗口")
        expectEqual(c().simulating(nil, now: now), c(), "自己装(模拟): 不模拟时输入原样")

        expectEqual(UpdateAutoInstall.blocksRestart(windowIdentifiers: ["com_apple_SwiftUI_Settings_window"], panelOpen: false, modalOpen: false),
                    true, "挡重启: 设置窗口")
        for id in ["lyrics-manager-AppWindow-1", "lyrics-quick-search-AppWindow-1", "lyrics-share-AppWindow-1", "onboarding-AppWindow-1"] {
            expectEqual(UpdateAutoInstall.blocksRestart(windowIdentifiers: [id], panelOpen: false, modalOpen: false), true, "挡重启: \(id)")
        }
        expectEqual(UpdateAutoInstall.blocksRestart(windowIdentifiers: ["lyrics-window-AppWindow-1", "menubar-center-lyrics", ""],
                                    panelOpen: false, modalOpen: false), false, "挡重启: 歌词窗口、菜单栏正中不挡(重启后恢复)")
        expectEqual(UpdateAutoInstall.blocksRestart(windowIdentifiers: [], panelOpen: true, modalOpen: false), true, "挡重启: 菜单栏面板开着")
        expectEqual(UpdateAutoInstall.blocksRestart(windowIdentifiers: [], panelOpen: false, modalOpen: true), true, "挡重启: 模态框开着")

        let earlier = now.addingTimeInterval(-7200)
        expectEqual(UpdateAutoInstall.pendingSince(version: "1.15.0", storedVersion: "1.15.0", storedSince: earlier, now: now), earlier,
                    "待装时刻: 同一版沿用最早那次")
        expectEqual(UpdateAutoInstall.pendingSince(version: "1.15.1", storedVersion: "1.15.0", storedSince: earlier, now: now), now,
                    "待装时刻: 换了版本从现在算")
        expectEqual(UpdateAutoInstall.pendingSince(version: "1.15.0", storedVersion: "1.15.0", storedSince: now.addingTimeInterval(60), now: now), now,
                    "待装时刻: 存的时刻在将来不认")
        expectEqual(UpdateAutoInstall.pendingSince(version: "1.15.0", storedVersion: nil, storedSince: nil, now: now), now, "待装时刻: 没存过从现在算")
        expectEqual(UpdateAutoInstall.reminderDue(pendingSince: nil, now: now), false, "提醒: 没有待装不提醒")
        expectEqual(UpdateAutoInstall.reminderDue(pendingSince: now.addingTimeInterval(-UpdateAutoInstall.reminderDelay + 1), now: now), false, "提醒: 差一秒满一天不提醒")
        expectEqual(UpdateAutoInstall.reminderDue(pendingSince: now.addingTimeInterval(-UpdateAutoInstall.reminderDelay), now: now), true, "提醒: 满一天出圆点")
        let day = now.addingTimeInterval(-UpdateAutoInstall.reminderDelay)
        expectEqual(UpdateAutoInstall.shouldNotify(version: "1.15.0", pendingSince: day, notifiedVersion: nil, now: now), true, "提醒通知: 到点没发过 → 发")
        expectEqual(UpdateAutoInstall.shouldNotify(version: "1.15.0", pendingSince: day, notifiedVersion: "1.15.0", now: now), false,
                    "提醒通知: 同一版只发一条")
        expectEqual(UpdateAutoInstall.shouldNotify(version: "1.15.1", pendingSince: day, notifiedVersion: "1.15.0", now: now), true,
                    "提醒通知: 换了版本再发")
        expectEqual(UpdateAutoInstall.shouldNotify(version: "1.15.0", pendingSince: now, notifiedVersion: nil, now: now), false, "提醒通知: 没到点不发")
        expectEqual(UpdateAutoInstall.availableNotice(version: "1.15.0", downloaded: false, autoDownload: false, notifiedVersion: nil), .dotAndNotify,
                    "有新版提醒: 没开自动下载、没下、没告诉过 → 圆点加通知")
        expectEqual(UpdateAutoInstall.availableNotice(version: "1.15.0", downloaded: false, autoDownload: false, notifiedVersion: "1.15.0"), .dot,
                    "有新版提醒: 同一版告诉过了只留圆点、不再发通知")
        expectEqual(UpdateAutoInstall.availableNotice(version: "1.15.1", downloaded: false, autoDownload: false, notifiedVersion: "1.15.0"), .dotAndNotify,
                    "有新版提醒: 换了版本再发")
        expectEqual(UpdateAutoInstall.availableNotice(version: "1.15.0", downloaded: false, autoDownload: true, notifiedVersion: nil), .none,
                    "有新版提醒: 开着自动下载不提醒(下好后走放满一天那套)")
        expectEqual(UpdateAutoInstall.availableNotice(version: "1.15.0", downloaded: true, autoDownload: false, notifiedVersion: nil), .none,
                    "有新版提醒: 已经下好在等装的不提醒")
        expectEqual([UpdateAutoInstall.launchWithdrawsAvailableNotice(notifiedVersion: "1.15.0", pendingVersion: nil, currentVersion: "1.15.0"),
                     UpdateAutoInstall.launchWithdrawsAvailableNotice(notifiedVersion: "1.15.0", pendingVersion: nil, currentVersion: "1.15.2"),
                     UpdateAutoInstall.launchWithdrawsAvailableNotice(notifiedVersion: "1.16.0", pendingVersion: nil, currentVersion: "1.15.2"),
                     UpdateAutoInstall.launchWithdrawsAvailableNotice(notifiedVersion: nil, pendingVersion: nil, currentVersion: "1.15.2"),
                     UpdateAutoInstall.launchWithdrawsAvailableNotice(notifiedVersion: "1.15.0", pendingVersion: "1.16.0", currentVersion: "1.15.0"),
                     UpdateAutoInstall.launchWithdrawsAvailableNotice(notifiedVersion: "1.15.0", pendingVersion: "1.15.0", currentVersion: "1.15.0"),
                     UpdateAutoInstall.launchWithdrawsAvailableNotice(notifiedVersion: "nightly", pendingVersion: nil, currentVersion: "1.15.0")],
                    [true, true, false, false, false, true, false],
                    "有新版提醒: 启动时告诉过的那版已不比现在新(App 外装上了)就撤通知;那版更新、有更新的已下好待装、版本认不出时不撤")
        expectEqual([UpdateAutoInstall.notFoundWithdrawsNotice(pendingDownloaded: nil, pendingVersion: nil, currentVersion: "1.15.0"),
                     UpdateAutoInstall.notFoundWithdrawsNotice(pendingDownloaded: false, pendingVersion: nil, currentVersion: "1.15.0"),
                     UpdateAutoInstall.notFoundWithdrawsNotice(pendingDownloaded: true, pendingVersion: "1.16.0", currentVersion: "1.15.0"),
                     UpdateAutoInstall.notFoundWithdrawsNotice(pendingDownloaded: true, pendingVersion: nil, currentVersion: "1.15.0"),
                     UpdateAutoInstall.notFoundWithdrawsNotice(pendingDownloaded: nil, pendingVersion: "1.16.0", currentVersion: "1.15.0"),
                     UpdateAutoInstall.notFoundWithdrawsNotice(pendingDownloaded: nil, pendingVersion: "1.15.0", currentVersion: "1.15.0")],
                    [true, true, false, false, false, true],
                    "有新版提醒: 后台查到「已是最新」时没有已下好待装的就撤(重启后内存里没有待装项也撤);内存里已下好的不撤")

        let settingsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func read(_ path: String) -> String {
            (try? String(contentsOf: settingsDir.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let sparkle = read("Settings/SparkleUpdaterManager.swift")
        let driverBody = sourceBody("private func handleDriver(", in: sparkle)
        expectEqual(sourceHas(driverBody, "if downloaded { let run: () -> Void = debugPretendOlder ? { logger.notice(\"pretend-older: not installing the resumed update\") } : { reply(.install) } hold(InstallHandle(version: next.version, kind: .reply, run: run)) } else { noticeAvailable(version: next.version) reply(.dismiss) }"),
                    true, "自己装(契约): 周期检查交来已下好的更新不 dismiss,答复攥着当把手(当成旧版时把手不装);只有还没下的才 dismiss,dismiss 前先看要不要提醒")
        let checkCase = driverBody.components(separatedBy: "case .check:").dropFirst().first?
            .components(separatedBy: "case .none:").first ?? ""
        let installCase = driverBody.components(separatedBy: "case .install:").dropFirst().first?
            .components(separatedBy: "case .check:").first ?? ""
        expectEqual(sourceHas(checkCase, "markAvailableSeen(next.version)") && sourceHas(installCase, "markAvailableSeen(next.version)")
                    && !sourceHas(checkCase, "noticeAvailable(") && !sourceHas(installCase, "noticeAvailable(")
                    && sourceHas(sourceBody("private func markAvailableSeen(", in: sparkle),
                                 "UserDefaults.standard.set(version, forKey: UpdateKeys.availableNotifiedVersion)"),
                    true, "有新版提醒(契约): 用户在「软件更新」页上自己查到的不提醒,记成告诉过了")
        let notice = sourceBody("private func noticeAvailable(", in: sparkle)
        expectEqual(sourceHas(notice, "autoDownload: automaticallyDownloadsUpdates, notifiedVersion: availableNotifiedVersion)")
                    && sourceHas(notice, "guard notice == .dotAndNotify else { return }")
                    && sourceHas(notice, "UserDefaults.standard.set(version, forKey: UpdateKeys.availableNotifiedVersion) Task { await SoftwareUpdateReminder.deliver(version: version, kind: .available)"),
                    true, "有新版提醒(契约): 按「自动下载并安装」的现值判,先记下发过的版本再发通知(跨重启同一版不再发)")
        expectEqual(sourceHas(sourceBody("private func refreshDot()", in: sparkle), "let dot = reminderDue || availableNoticeDue")
                    && sourceHas(sourceBody("private func refreshBadge()", in: sparkle), "refreshDot()")
                    && sourceHas(sourceBody("private func refreshReminder()", in: sparkle), "refreshDot()"),
                    true, "有新版提醒(契约): 菜单栏圆点 = 下好放满一天 或 没开自动下载时查到新版;待装版本一变就重算")
        let bridgeNotFound = sourceBody("private func handle(_ event: UpdaterDelegateBridge.Event)", in: sparkle)
            .components(separatedBy: "case .notFound, .skipped:").dropFirst().first?
            .components(separatedBy: "case .cycleFinished(").first ?? ""
        expectEqual(sourceHas(bridgeNotFound, "if case .notFound = event, !holdingReply, flow == .idle { if pendingItem?.downloaded == false { pendingItem = nil } if UpdateAutoInstall.notFoundWithdrawsNotice(pendingDownloaded: pendingItem?.downloaded,"),
                    true, "有新版提醒(契约): 后台检查没查到时收掉先前查到、还没下的那版(侧栏、圆点),没有已下好待装的就撤通知")
        expectEqual(sourceHas(sourceBody("private func afterLaunch()", in: sparkle),
                              "if UpdateAutoInstall.launchWithdrawsAvailableNotice(notifiedVersion: availableNotifiedVersion,"),
                    true, "有新版提醒(契约): 启动时按告诉过的版本和现在的版本判要不要撤通知(App 外装上的)")
        expectEqual(sourceHas(sparkle, "func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool { MainActor.assumeIsolated { installOnQuitHandler?(item, immediateInstallHandler) ?? false } }"),
                    true, "自己装(契约): 桥实现 willInstallUpdateOnQuit,答管理器的决定")
        expectEqual(sourceHas(sourceBody("private func takeOverInstall(", in: sparkle),
                              "let run: () -> Void = debugPretendOlder ? { logger.notice(\"pretend-older: not installing the taken-over update\") } : install hold(InstallHandle(version: next.version, kind: .immediate, run: run)) return true"),
                    true, "自己装(契约): 接管安装、攥着 Sparkle 给的 block(当成旧版时接管的是已装的这一版,把手不装)")
        let foundCase = sourceBody("private func handle(_ event: UpdaterDelegateBridge.Event)", in: sparkle)
            .components(separatedBy: "case .found(let version):").dropFirst().first?.components(separatedBy: "case ").first ?? ""
        expectEqual(sourceHas(foundCase, "recordCheckResult(TelemetryUpdateStatus.available, version: version) retryPlan.cancel() flow = SoftwareUpdateCheckRules.flowAfterCheckResult(current: flow, result: TelemetryUpdateStatus.available)"),
                    true, "失败让位(契约): 找到新版时就收回「更新失败」、收掉排着的补查——自动下载并安装时后台那一轮下好被接管后不结束,等不到一轮结束")
        expectEqual(sourceHas(sourceBody("func installPendingUpdate()", in: sparkle), "if installHandle != nil { install(trigger: .manual) return }"),
                    true, "自己装(契约): 「立即更新 / 立即重启」手里有把手就直接装")
        let readyCase = driverBody.components(separatedBy: "case .readyToInstall(let reply):").dropFirst().first?
            .components(separatedBy: "case .installing(").first ?? ""
        expectEqual(sourceHas(readyCase, "if let trigger = installTriggerWhenReady {")
                    && sourceHas(readyCase, "if !isInstallingUpdate, let version = pendingItem?.version { recordInstall(version: version, trigger: trigger) } reply(.install) return }"),
                    true, "自己装(契约): 已经答过 install 的,下完 / 解包完直接装、不停在「下完待装」,先记下这次安装")
        let pageInstall = sourceBody("private func installFromPage(", in: sparkle)
        expectEqual(sourceHas(pageInstall, "if installsNow { if let version = pendingItem?.version { recordInstall(version: version, trigger: .manual) } } else { installTriggerWhenReady = .manual } reply(.install)")
                    && sourceHas(driverBody, "installFromPage(reply, installsNow: state.stage == .installing)")
                    && sourceHas(driverBody, "foundReply = reply foundInstallsNow = state.stage == .installing")
                    && sourceHas(sourceBody("func installPendingUpdate()", in: sparkle), "installFromPage(reply, installsNow: foundInstallsNow)"),
                    true, "自己装(契约): 页面上的「立即更新」不看下没下好,当场装的先记、还要下载或解包的到「下完待装」直接装")
        expectEqual(sourceHas(sourceBody("func installPendingUpdate()", in: sparkle),
                              "readyReply = nil if let version = pendingItem?.version { recordInstall(version: version, trigger: .manual) } reply(.install)")
                    && sourceHas(sourceBody("private func install(trigger:", in: sparkle), "recordInstall(version: handle.version, trigger: trigger)")
                    && sourceHas(sourceBody("private func install(trigger:", in: sparkle), "installHandle = nil installTriggerWhenReady = trigger"),
                    true, "自己装(契约): 每一处真去装的 install 答复之前都记下这次安装(重启后补查、翻回设置页靠它)")
        let launch = sourceBody("private func afterLaunch()", in: sparkle)
        expectEqual(sourceHas(launch, "if defaults.bool(forKey: UpdateKeys.recheckOnLaunch) {")
                    && sourceHas(launch, "if installedNow, automaticallyChecksForUpdates { recheckAfterStart = true }")
                    && sourceHas(sourceBody("private func startUpdaterIfNeeded(reason: String)", in: sparkle), "updater.checkForUpdatesInBackground()"), true,
                    "自己装(契约): 装好重启后在后台再查一次(updater start 那一刻发),接上更新的版本")
        expectEqual(sourceHas(launch, "reopenSettings(mode: mode, attempt: 0)")
                    && sourceHas(sourceBody("private func reopenSettings(", in: sparkle), "if shown, !LaunchPhase.isLaunching { return }")
                    && sourceHas(sourceBody("private func reopenSettings(", in: sparkle), "self?.reopenSettings(mode: mode, attempt: attempt + 1)"),
                    true, "自己装(契约): 重启后翻回设置页一直试到设置窗口真开出来(启动头几秒开窗会落空)")
        expectEqual(sourceHas(sparkle, "return self.installHandle != nil && !self.autoInstallFailed && !self.isInstallingUpdate"), true,
                    "自己装(契约): 没把手、装过没成、正在装时不再自己装")
        let installBody = sourceBody("private func install(trigger:", in: sparkle)
        let failedCase = driverBody.components(separatedBy: "case .failed(let error, let acknowledge):").dropFirst().first?
            .components(separatedBy: "case .downloadStarted(").first ?? ""
        expectEqual(sourceHas(installBody, "guard let self, self.isInstallingUpdate, self.installAttempt == attempt else { return }")
                    && !installBody.contains("self.installHandle?.version")
                    && sourceHas(installBody, "self.installDidNotHappen()")
                    && sourceHas(failedCase, "if isInstallingUpdate { installDidNotHappen() }")
                    && sourceHas(sourceBody("private func installDidNotHappen()", in: sparkle),
                                 "flow = SoftwareUpdateCheckRules.flowAfterFailedInstall(current: flow, holdingReply: holdingReply)"),
                    true, "自己装(契约): 装了没重启的兜底按这次安装的代次认(.reply 把手一用就清掉);Sparkle 报失败时同样收回「正在安装」")
        let monitor = read("Settings/UpdateAutoInstallMonitor.swift")
        expectEqual(sourceHas(monitor, "let conditions = currentConditions(now: now).simulating(simulation, now: now) let verdict = UpdateAutoInstall.verdict(conditions, now: now)")
                    && sourceHas(monitor, "guard case let .install(trigger) = verdict, canInstall() else { return } onInstall?(trigger)"),
                    true, "自己装(契约): 真值和模拟走同一个判决函数,判到装才装")
        expectEqual(sourceHas(sourceBody("func currentConditions(now: Date)", in: monitor), "isPlaying: coordinator.isPlayingNow || coordinator.isWaitingToPlay || notPlayingSince == nil,"),
                    true, "自己装(契约): 放歌按 App 自己的播放状态判(含等出声),停播事件当场判时属性还是旧值,另认订阅记下的停播时刻")
        let statusItem = read("MenuBar/MenuBarStatusItem.swift")
        expectEqual(sourceHas(statusItem, "SoftwareUpdateBadge.shared.$reminderDue.removeDuplicates() .sink { [weak self] due in self?.updateDot.isHidden = !due }")
                    && sourceHas(sourceBody("private func attachButtonChrome(", in: statusItem), "updateDot.attach(to: button)"),
                    true, "提醒(契约): 菜单栏按钮每次重建都挂上圆点,跟着 reminderDue 显隐")
        let notifier = read("Settings/UnknownPlayerNotifier.swift")
        expectEqual(sourceHas(notifier, "if response.notification.request.content.categoryIdentifier == SoftwareUpdateReminder.categoryID { if response.actionIdentifier == UNNotificationDefaultActionIdentifier { await MainActor.run { NSApp.activate(ignoringOtherApps: true) SparkleUpdaterManager.shared.showUpdatePage() } } return }"),
                    true, "提醒(契约): 点通知打开「软件更新」页")
    }

    // ---- 更新源(镜像 / GitHub)----
    do {
        print("\n== 更新源 ==")
        expectEqual([UpdateSource.primary(.auto, regionCode: "CN"), UpdateSource.primary(.auto, regionCode: "cn"), UpdateSource.primary(.auto, regionCode: "HK"),
                     UpdateSource.primary(.auto, regionCode: "US"), UpdateSource.primary(.auto, regionCode: nil), UpdateSource.primary(.mirror, regionCode: "US"),
                     UpdateSource.primary(.github, regionCode: "CN")],
                    [.mirror, .mirror, .github, .github, .github, .mirror, .github],
                    "首选: 自动档系统地区是中国先试镜像,别处和读不到地区先试 GitHub;另两档就是自己")
        expectEqual([UpdateSource.shouldFallBack(.auto, alreadyFellBack: false), UpdateSource.shouldFallBack(.auto, alreadyFellBack: true),
                     UpdateSource.shouldFallBack(.mirror, alreadyFellBack: false), UpdateSource.shouldFallBack(.github, alreadyFellBack: false)],
                    [true, false, false, false], "换源: 只有自动档换,每次检查最多换一次")
        let domain = "SUSparkleErrorDomain"
        func fetchFailed(_ code: Int, _ d: String = "SUSparkleErrorDomain", loaded: Bool = false) -> Bool {
            UpdateSource.isAppcastFetchFailure(NSError(domain: d, code: code), sparkleDomain: domain, appcastLoaded: loaded)
        }
        expectEqual([fetchFailed(1000), fetchFailed(1002), fetchFailed(2001), fetchFailed(1001), fetchFailed(3001), fetchFailed(1004),
                     fetchFailed(1002, NSURLErrorDomain), UpdateSource.isAppcastFetchFailure(nil, sparkleDomain: domain, appcastLoaded: false)],
                    [true, true, true, false, false, false, false, false],
                    "换源: 这一轮没读到 appcast 时取不下(Sparkle 2.9 连不上报 2001)、拿到的不是 appcast 才换;没有新版、验签失败、续装拿不到更新项(1004)、别的域不换")
        expectEqual([fetchFailed(2001, loaded: true), fetchFailed(1002, loaded: true), fetchFailed(1000, loaded: true)],
                    [false, false, false], "换源: 读到 appcast 之后的错误(下载更新包失败)不换,包地址跟着 appcast 走")
        let sparkleSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings/SparkleUpdaterManager.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(sparkleSource, "func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) { emit(.appcastLoaded) }")
                        && sourceHas(sparkleSource, "case .appcastLoaded: sourceState.appcastLoaded = true")
                        && sourceHas(sourceBody("private func resetSourceForNextCheck()", in: sparkleSource),
                                     "sourceState.reset(preference: AppSettings.shared.updateSource, regionCode: regionCode)")
                        && sourceHas(sourceBody("private func retryWithOtherSource(error: NSError?)", in: sparkleSource), "let failure = sourceState.prepare(reason, after: error, sparkleDomain: SUSparkleErrorDomain)"),
                    true, "换源(契约): 读到 appcast 时记下,新一轮检查和换源重查前清掉(行为见下面 CheckState 几条)")
        let sendCheck = sourceBody("private func sendCheck(_ intent: PageIntent, failure: SoftwareUpdateFailure? = nil, refreshBeta: Bool = true)", in: sparkleSource)
        expectEqual(sourceHas(sourceBody("private func retryWithOtherSource(error: NSError?)", in: sparkleSource), "sendCheck(intent, failure: failure)")
                        && sourceHas(sendCheck, "checkSender.send(.background, failure: failure, refreshBeta: refreshBeta)")
                        && sourceHas(sendCheck, "pendingPageIntent = intent checkSender.send(.page(generation: checkGeneration), failure: failure, refreshBeta: refreshBeta)")
                        && sourceHas(sourceBody("private func beginPageCheck(_ intent: PageIntent)", in: sparkleSource), "sendCheck(intent)")
                        && sourceHas(sparkleSource, "check: { [weak self] in self?.sendCheck(.none) },")
                        && sourceHas(sourceBody("func betaChannelPreferenceChanged(", in: sparkleSource), "sendCheck(.none, refreshBeta: false)"),
                    true, "换源(契约): 回调之外发的检查(换源重查、页面检查、补查、开测试版)都交给 Core UpdateCheckSender(行为见下面「回调之外发的检查」)")
        expectEqual(sourceHas(sparkleSource, "return UpdateCheckSender.busy(request, sessionInProgress: updater.sessionInProgress, canCheck: updater.canCheckForUpdates)")
                        && sourceHas(sparkleSource, "return UpdateCheckSender.readsGitHubBeta(request, receiveBeta: AppSettings.shared.receiveBetaUpdates, preference: AppSettings.shared.updateSource, active: sourceState.active)")
                        && sourceHas(sparkleSource, "return UpdateCheckSender.PageState(generation: checkGeneration, checking: flow == .checking)")
                        && sourceHas(sparkleSource, "await self?.refreshBetaFeed(force: false) done()")
                        && sourceHas(sparkleSource, "drop: { [weak self] request, pageLive, failure in self?.dropCheck(request, pageLive: pageLive, failure: failure) }"),
                    true, "回调之外发的检查(契约): 忙不忙、刷不刷测试版、页面代次都按 Sparkle 和页面此刻的状态交给 Core 判")
        let fire = sourceBody("private func fireCheck(_ dispatch: UpdateCheckSender.Dispatch)", in: sparkleSource)
        expectEqual(sourceHas(fire, "case .background: updater.checkForUpdatesInBackground()")
                        && sourceHas(fire, "case .page: pageIntent = pendingPageIntent updater.checkForUpdates()")
                        && sourceHas(fire, "case .abandon: resetSourceForNextCheck()"),
                    true, "回调之外发的检查(契约): 到点按 Core 给的 Dispatch 发;页面「取消」过的不发、源回到首选")
        let startBody = sourceBody("private func startUpdaterIfNeeded(reason: String)", in: sparkleSource)
        let directChecks = fire.isEmpty ? sparkleSource : sparkleSource.replacingOccurrences(of: fire, with: "")
        expectEqual([directChecks.components(separatedBy: "updater.checkForUpdates").count - 1,
                     startBody.components(separatedBy: "updater.checkForUpdates").count - 1],
                    [1, 1], "回调之外发的检查(契约): 除了 fireCheck 只有装好重启的那一次补查直接调 Sparkle 的检查(在 start 之后马上调)")
        expectEqual(sourceHas(startBody, "guard recheckAfterStart else { return } recheckAfterStart = false")
                        && sourceHas(startBody, "guard reason == \"deferred\", automaticallyChecksForUpdates else { return }"),
                    true, "回调之外发的检查(契约): 补查只在装好重启、自动检查开着、延后 start 时调")
        let pageDrop = sourceBody("private func dropCheck(_ request: UpdateCheckSender.Request, pageLive: Bool, failure: SoftwareUpdateFailure?)", in: sparkleSource)
        expectEqual(sourceHas(pageDrop, "guard pageLive else { return }")
                        && sourceHas(pageDrop, "flow = failure.map { .failed($0) } ?? .idle")
                        && !sourceBytes(pageDrop, contain: "resetSourceForNextCheck"),
                    true, "换源(契约): 等不到会话清掉时还在等的页面退出「正在检查」,不 reset 源(会话还在跑,它那一轮结束时 reset)")
        let preferenceChanged = sourceBody("func updateSourcePreferenceChanged()", in: sparkleSource)
        expectEqual(sourceHas(preferenceChanged, "guard UpdateSource.restartsCheckOnPreferenceChange(sessionInProgress: updater.sessionInProgress, retryPending: fallbackRetry != nil)")
                        && !sourceBytes(preferenceChanged, contain: "canCheckForUpdates"),
                    true, "换档(契约): 按 Sparkle 有没有会话判,不看 canCheckForUpdates(显示「有新版本」、下载中时它也是真)")
        expectEqual(sourceHas(preferenceChanged, "resetSourceForNextCheck() guard automaticallyChecksForUpdates else {")
                        && sourceHas(sourceBody("func betaChannelPreferenceChanged(", in: sparkleSource),
                                     "await refreshBetaFeed(force: true) guard automaticallyChecksForUpdates else {"),
                    true, "换档(契约): 自动检查关着时换更新源、开测试版只换地址,不在后台查")
        let buildScript = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("build.sh"), encoding: .utf8)) ?? ""
        expectEqual([buildScript.isEmpty, sourceBytes(buildScript, contain: "SUAllowsAutomaticUpdates")], [false, false],
                    "自动下载(契约): Info.plist 不设 SUAllowsAutomaticUpdates,关掉自动检查时 Sparkle 不自动下载(设置页置灰那一项、遥测 auto_download 读的有效值都靠它)")

        // 一次检查里换源的状态(行为)
        let sd = "SUSparkleErrorDomain"
        let e2001 = NSError(domain: sd, code: 2001), e1002 = NSError(domain: sd, code: 1002)
        var st = CS(preference: .auto, regionCode: "CN")
        expectEqual([st.active == .mirror, st.fellBack, st.appcastLoaded, st.found, st.downloadFailed, st.downloadFellBack],
                    [true, false, false, false, false, false], "CheckState: 从首选的源开始,记录全空")
        expectEqual([st.retry(after: e2001, sparkleDomain: sd, preference: .auto, lastFailedDownload: nil),
                     st.retry(after: e1002, sparkleDomain: sd, preference: .auto, lastFailedDownload: nil),
                     st.retry(after: e2001, sparkleDomain: sd, preference: .mirror, lastFailedDownload: nil)],
                    [.appcast, .appcast, nil], "CheckState: 没读到 appcast 时 2001 / 1002 换 appcast 的源,手动档不换")
        st.prepare(.appcast)
        expectEqual([st.active == .github, st.fellBack, st.retry(after: e1002, sparkleDomain: sd, preference: .auto, lastFailedDownload: nil) == nil],
                    [true, true, true], "CheckState: 换过一次 appcast 的源就不再换")
        // 读到 appcast、找到新版、下载失败:换下载源,不换 appcast 的源
        st.appcastLoaded = true
        st.found = true
        st.downloadFailed = true
        var reset = st
        expectEqual(st.retry(after: e2001, sparkleDomain: sd, preference: .auto, lastFailedDownload: .mirror), .download,
                    "CheckState: 读到 appcast 之后的 2001 是包没下下来,换下载源")
        expectEqual([st.retry(after: e2001, sparkleDomain: sd, preference: .auto, lastFailedDownload: nil) == nil,
                     st.checkResult(error: e2001, sparkleDomain: sd, noUpdateReasonKey: "k") == "error_download"],
                    [true, true], "CheckState: 下载地址认不出(没记下失败的源)不换;结果记下载失败")
        reset.reset(preference: .auto, regionCode: "CN")
        expectEqual([reset.retry(after: e2001, sparkleDomain: sd, preference: .auto, lastFailedDownload: .mirror) == .appcast,
                     reset.checkResult(error: e2001, sparkleDomain: sd, noUpdateReasonKey: "k") == "error_appcast"],
                    [true, true], "CheckState(对照): 会话中途 reset 会把下载失败误判成取 appcast 失败、换错源、记错结果——会话在跑时别 reset")
        st.prepare(.download)
        expectEqual([st.downloadFellBack, st.appcastLoaded, st.found, st.downloadFailed, st.active == .github, st.fellBack],
                    [true, false, false, false, true, true], "CheckState: 下载换源重查是新的一轮,清掉这一轮的记录,读的源和换过的标记留着")
        st.appcastLoaded = true
        st.downloadFailed = true
        expectEqual(st.retry(after: e2001, sparkleDomain: sd, preference: .auto, lastFailedDownload: .github), nil,
                    "CheckState: 下载源每次检查最多换一次")
        // Release 列表没查成(15 章决策 185):一轮检查从开始到记结果走一遍。`feeds` = 各地址上最新那版,取不到的不列;
        // `settles: false` = 不在一轮开始时判(对照)。返回每一轮读的地址(nil = 默认地址)、最后记下的结果、记给遥测的源。
        let mirrorBeta = "https://dl.yudaotor.me/lyrimuse/beta/appcast.xml"
        let cachedOld = "https://github.com/Yudaotor/lyrimuse/releases/download/v1.15.1/appcast.xml"
        let noUpdate = NSError(domain: sd, code: 1001, userInfo: ["k": 1])
        func check(_ preference: UpdateSource.Preference, region: String?, beta: Bool = true, listFailed: Bool, cached: String? = cachedOld,
                   feeds: [String: String], installed: String, settles: Bool = true) -> Round {
            var state = CS(preference: preference, regionCode: region)
            var read: [String?] = []
            while true {
                if settles { _ = state.beginCycle(preference: preference, receiveBeta: beta, betaListCurrent: !listFailed) }
                let feed = UpdateSource.feedURLString(for: state.active, receiveBeta: beta, cachedBetaFeed: cached)
                read.append(feed)
                let newest = feeds[feed ?? "default"].flatMap { ReleaseVersion(tag: $0) }
                state.appcastLoaded = newest != nil
                if let newest, let current = ReleaseVersion(tag: installed) { state.found = current < newest }
                let error = newest == nil ? e2001 : state.found ? nil : noUpdate
                if let retry = state.retry(after: error, sparkleDomain: sd, preference: preference, lastFailedDownload: nil) {
                    state.prepare(retry)
                    continue
                }
                return Round(feeds: read, result: state.checkResult(error: error, sparkleDomain: sd, noUpdateReasonKey: "k"),
                             source: UpdateSource.telemetryValue(kind: state.active, fellBack: state.fellBack))
            }
        }
        let online = [cachedOld: "1.15.1", "default": "1.15.1", mirrorBeta: "1.16.0-beta.1"]
        let mirrorDown = [cachedOld: "1.15.1", "default": "1.15.1"]
        expectEqual([check(.auto, region: "US", listFailed: true, feeds: online, installed: "1.15.1", settles: false),
                     check(.auto, region: "US", listFailed: true, cached: nil, feeds: online, installed: "1.15.1", settles: false)],
                    [Round(feeds: [cachedOld], result: "up_to_date", source: "github"), Round(feeds: [nil], result: "up_to_date", source: "github")],
                    "版本列表(对照): 列表没查成还读缓存地址或默认地址,最新就是已装的正式版,记成已是最新、也不换源")
        expectEqual([check(.auto, region: "US", listFailed: true, feeds: online, installed: "1.15.1"),
                     check(.auto, region: "US", listFailed: true, cached: nil, feeds: online, installed: "1.15.1")],
                    [Round(feeds: [mirrorBeta], result: "available", source: "mirror_fallback"),
                     Round(feeds: [mirrorBeta], result: "available", source: "mirror_fallback")],
                    "版本列表: 自动档列表没查成(含从没查成过)这一轮改读镜像的测试版,查到新版")
        expectEqual(check(.auto, region: "US", listFailed: true, feeds: mirrorDown, installed: "1.15.1"),
                    Round(feeds: [mirrorBeta], result: "error_appcast", source: "mirror_fallback"),
                    "版本列表: 镜像也取不到就记取 appcast 失败(照网络失败补查),不退回缓存地址报已是最新")
        expectEqual([check(.auto, region: "CN", listFailed: true, feeds: online, installed: "1.15.1"),
                     check(.auto, region: "CN", listFailed: true, feeds: mirrorDown, installed: "1.15.1")],
                    [Round(feeds: [mirrorBeta], result: "available", source: "mirror"),
                     Round(feeds: [mirrorBeta, cachedOld], result: "error_appcast", source: "github_fallback")],
                    "版本列表: 先试镜像的照旧读镜像;镜像先失败才来读 GitHub 的不再换回去,没有新版作不得数")
        expectEqual([check(.github, region: "US", listFailed: true, feeds: online, installed: "1.15.1"),
                     check(.github, region: "US", listFailed: true, feeds: [cachedOld: "1.16.0-beta.1"], installed: "1.15.1"),
                     check(.mirror, region: "US", listFailed: true, feeds: online, installed: "1.15.1")],
                    [Round(feeds: [cachedOld], result: "error_appcast", source: "github"), Round(feeds: [cachedOld], result: "available", source: "github"),
                     Round(feeds: [mirrorBeta], result: "available", source: "mirror")],
                    "版本列表: 手动选 GitHub 的不换源,没有新版记成没检查成;缓存地址上真有新版照样算查到")
        expectEqual([check(.auto, region: "US", listFailed: true, feeds: online, installed: "1.16.0-beta.2"),
                     check(.auto, region: "US", listFailed: true, feeds: online, installed: "1.16.0")].map(\.result),
                    ["up_to_date", "up_to_date"], "版本列表: 已装的比镜像上的测试版新,不当成有新版")
        let fresh = [cachedOld: "1.16.0-beta.1", mirrorBeta: "1.16.0-beta.1", "default": "1.15.1"]
        expectEqual([check(.auto, region: "US", listFailed: false, feeds: fresh, installed: "1.15.1"),
                     check(.auto, region: "US", listFailed: false, feeds: fresh, installed: "1.16.0-beta.1")],
                    [Round(feeds: [cachedOld], result: "available", source: "github"), Round(feeds: [cachedOld], result: "up_to_date", source: "github")],
                    "版本列表: 查成了照旧读 GitHub,没有新版照旧记已是最新")
        for preference in UpdateSource.Preference.allCases {
            for region in ["US", "CN"] {
                let on = check(preference, region: region, beta: false, listFailed: true, feeds: online.merging(["https://dl.yudaotor.me/lyrimuse/latest/appcast.xml": "1.15.1"]) { a, _ in a }, installed: "1.15.1")
                let off = check(preference, region: region, beta: false, listFailed: true, feeds: online.merging(["https://dl.yudaotor.me/lyrimuse/latest/appcast.xml": "1.15.1"]) { a, _ in a }, installed: "1.15.1", settles: false)
                expectEqual([on == off, on.result == "up_to_date"], [true, true], "版本列表: 没开测试版的不受影响(\(preference.rawValue)、\(region))")
            }
        }
        var systemTooOld = CS(preference: .github, regionCode: nil)
        _ = systemTooOld.beginCycle(preference: .github, receiveBeta: true, betaListCurrent: false)
        systemTooOld.appcastLoaded = true
        let tooOldError = NSError(domain: sd, code: 1001, userInfo: ["k": 3])
        let unconfirmed = systemTooOld.checkResult(error: tooOldError, sparkleDomain: sd, noUpdateReasonKey: "k")
        _ = systemTooOld.beginCycle(preference: .github, receiveBeta: true, betaListCurrent: true)
        expectEqual([unconfirmed, systemTooOld.checkResult(error: tooOldError, sparkleDomain: sd, noUpdateReasonKey: "k"),
                     CS(preference: .github, regionCode: nil).checkResult(error: nil, sparkleDomain: sd, noUpdateReasonKey: "k")],
                    ["error_appcast", "os_too_old", nil], "版本列表: 系统太旧同样作不得数;下一轮列表查成了就清掉;用户取消照旧不记")
        let checkTime = Date(timeIntervalSince1970: 1_798_000_000)
        func current(_ age: TimeInterval?, backoff: TimeInterval? = nil) -> Bool {
            UpdateChannel.listIsCurrent(now: checkTime, fetchedAt: age.map { checkTime.addingTimeInterval(-$0) },
                                        retryNotBefore: backoff.map { checkTime.addingTimeInterval($0) })
        }
        expectEqual([current(5), current(UpdateChannel.refreshTTL + UpdateChannel.prefetchLead - 1), current(8 * 3600), current(-10), current(nil),
                     current(nil, backoff: 600), current(5, backoff: 600), current(5, backoff: -600)],
                    [true, true, false, false, false, false, false, false],
                    "版本列表: 最近查成的才作数(提前刷新时离上次不到一小时、没重查的也算);睡过了点醒来还没刷新完的、从没查成过的、限流或失败退避期间和退避过了还没查成的都不算")
        let beginBody = sourceBody("private func beginCheckCycle()", in: sparkleSource)
        expectEqual(sourceHas(sparkleSource, "func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws { MainActor.assumeIsolated { onCheckStart?() } }")
                        && sourceHas(sparkleSource, "bridge.onCheckStart = { [weak self] in self?.beginCheckCycle() }")
                        && sourceHas(beginBody, "sourceState.beginCycle(preference: AppSettings.shared.updateSource, receiveBeta: AppSettings.shared.receiveBetaUpdates, betaListCurrent: betaListCurrent)")
                        && sourceHas(sparkleSource, "UpdateChannel.listIsCurrent(now: Date(), fetchedAt: betaFeedFetchedAt, retryNotBefore: betaRetryNotBefore)")
                        && sourceHas(sourceBody("private func currentFeedURLString() -> String?", in: sparkleSource),
                                     "return UpdateSource.feedURLString(for: sourceState.active, receiveBeta: AppSettings.shared.receiveBetaUpdates,"),
                    true, "版本列表(契约): 每一轮检查(含 Sparkle 自己的周期检查)开始前判一次,早于 Sparkle 来问地址")
        let fetchBody = sourceBody("private func fetchReleases() async", in: sparkleSource)
        expectEqual([fetchBody.components(separatedBy: "betaRetryNotBefore = ").count - 1, fetchBody.components(separatedBy: "betaRetryNotBefore = nil").count - 1],
                    [4, 1], "版本列表(契约): 限流、状态码不对或解析不了、连不上三条失败路都记退避,查成才清")


        var cancelled = CS(preference: .github, regionCode: nil)
        expectEqual(cancelled.checkResult(error: nil, sparkleDomain: sd, noUpdateReasonKey: "k"), nil, "CheckState: 没找到新版就结束(用户取消检查)不记")
        cancelled.found = true
        expectEqual(cancelled.checkResult(error: nil, sparkleDomain: sd, noUpdateReasonKey: "k"), "available", "CheckState: 找到新版后结束(含取消下载)记有新版")

        // 换档、等会话(行为)
        expectEqual([UpdateSource.restartsCheckOnPreferenceChange(sessionInProgress: false, retryPending: false),
                     UpdateSource.restartsCheckOnPreferenceChange(sessionInProgress: true, retryPending: false),
                     UpdateSource.restartsCheckOnPreferenceChange(sessionInProgress: false, retryPending: true)],
                    [true, false, false], "换档: 只有没有会话、没有排着的换源重查时当场从新源重来")
        func poll(busyFor: Int) -> (ran: Bool, gaveUp: Bool, polls: Int, waited: TimeInterval) {
            var calls = 0, ran = false, gaveUp = false, waited: TimeInterval = 0
            var queue: [() -> Void] = []
            UpdateSource.whenSessionEnds(busy: { calls += 1; return calls <= busyFor },
                                         after: { delay, next in waited += delay; queue.append(next) },
                                         body: { ran = true }, giveUp: { gaveUp = true })
            while !queue.isEmpty { queue.removeFirst()() }
            return (ran, gaveUp, calls, waited)
        }
        let idle = poll(busyFor: 0), busy3 = poll(busyFor: 3), stuck = poll(busyFor: 1000)
        expectEqual([idle.ran, idle.gaveUp, busy3.ran, busy3.gaveUp, stuck.ran, stuck.gaveUp], [true, false, true, false, false, true],
                    "等会话: 不忙当场发;忙几次等到清掉再发;一直忙就放弃、不发")
        expectEqual([idle.polls, busy3.polls, stuck.polls], [1, 4, UpdateSource.sessionPollAttempts + 1], "等会话: 每次只看一眼,放弃前看满次数")
        expectEqual(abs(stuck.waited - Double(UpdateSource.sessionPollAttempts) * UpdateSource.sessionPollInterval) < 1e-9, true,
                    "等会话: 最多等 10 秒")
        expectEqual([UpdateSource.mirrorAppcastURL(beta: false).absoluteString, UpdateSource.mirrorAppcastURL(beta: true).absoluteString],
                    ["https://dl.yudaotor.me/lyrimuse/latest/appcast.xml", "https://dl.yudaotor.me/lyrimuse/beta/appcast.xml"],
                    "地址: 镜像上正式版、测试版各一份固定地址")
        expectEqual([UpdateSource.telemetryValue(kind: .mirror, fellBack: false), UpdateSource.telemetryValue(kind: .github, fellBack: true)],
                    ["mirror", "github_fallback"], "遥测: 换过源的带 _fallback")
        expectEqual(UpdateSource.Preference.allCases.map(\.rawValue), ["auto", "mirror", "github"], "偏好: 三档原始值落盘,别改")

        // 下载更新包换源
        let mirrorPkg = URL(string: "https://dl.yudaotor.me/lyrimuse/v1.15.1/Lyrimuse-v1.15.1-macos.tar.xz")!
        let githubPkg = URL(string: "https://github.com/Yudaotor/lyrimuse/releases/download/v1.15.1/Lyrimuse-v1.15.1-macos.tar.xz")!
        let betaPkg = URL(string: "https://github.com/Yudaotor/lyrimuse/releases/download/v1.16.0-beta.2/Lyrimuse-v1.16.0-beta.2-macos-intel.tar.xz")!
        expectEqual([UpdateSource.downloadKind(of: mirrorPkg), UpdateSource.downloadKind(of: githubPkg), UpdateSource.downloadKind(of: betaPkg)],
                    [.mirror, .github, .github], "下载换源: 认得出两个源上的包地址(含测试版 tag)")
        let odd = ["https://dl.yudaotor.me/lyrimuse/latest/appcast.xml", "https://dl.yudaotor.me/lyrimuse/v1.15.1/a/b.tar.xz",
                   "https://dl.yudaotor.me/lyrimuse/v1.15.1/", "https://dl.yudaotor.me/lyrimuse/1.15.1/x.tar.xz",
                   "https://dl.yudaotor.me/lyrimuse/v1.15.1/x.tar.xz?sig=1", "https://github.com/someone/lyrimuse/releases/download/v1.15.1/x.tar.xz",
                   "https://example.com/lyrimuse/v1.15.1/x.tar.xz", "http://dl.yudaotor.me/lyrimuse/v1.15.1/x.tar.xz"]
        expectEqual(odd.map { UpdateSource.downloadKind(of: URL(string: $0)!) }, Array(repeating: nil, count: odd.count),
                    "下载换源: 不是 <根>/v<版本>/<文件名>、带查询串、别的仓库或主机、http 都认不出,认不出就照 appcast 写的下")
        expectEqual([UpdateSource.downloadURL(mirrorPkg, on: .github), UpdateSource.downloadURL(githubPkg, on: .mirror),
                     UpdateSource.downloadURL(mirrorPkg, on: .mirror), UpdateSource.downloadURL(URL(string: odd[0])!, on: .github)],
                    [githubPkg, mirrorPkg, mirrorPkg, nil], "下载换源: 只换根,tag 和文件名原样;认不出的不改")
        let appleSilicon = "v1.17.0/Lyrimuse-v1.17.0-macos-apple-silicon.tar.xz"
        expectEqual(UpdateSource.downloadURL(URL(string: "https://dl.yudaotor.me/lyrimuse/" + appleSilicon)!, on: .github),
                    URL(string: "https://github.com/Yudaotor/lyrimuse/releases/download/" + appleSilicon), "下载换源: 不认文件名,包改名不影响")
        // 增量包只在镜像上,同一条规则换源:换到 GitHub 拼出的地址 404,Sparkle 退回整包(15 章决策 169、170)
        let mirrorDelta = URL(string: "https://dl.yudaotor.me/lyrimuse/v1.16.0/Lyrimuse-v1.16.0-macos-intel-from-v1.15.1.delta")!
        let githubDelta = URL(string: "https://github.com/Yudaotor/lyrimuse/releases/download/v1.16.0/Lyrimuse-v1.16.0-macos-intel-from-v1.15.1.delta")!
        expectEqual([UpdateSource.downloadKind(of: mirrorDelta), UpdateSource.downloadKind(of: githubDelta)], [.mirror, .github],
                    "下载换源: 认得出两个源上的增量包地址")
        expectEqual([UpdateSource.downloadURL(mirrorDelta, on: .github), UpdateSource.downloadURL(githubDelta, on: .mirror)],
                    [githubDelta, mirrorDelta], "下载换源: 增量包同样只换根")
        expectEqual([UpdateSource.downloadSource(enclosure: .mirror, preference: .auto, lastFailed: nil),
                     UpdateSource.downloadSource(enclosure: .mirror, preference: .auto, lastFailed: .mirror),
                     UpdateSource.downloadSource(enclosure: .mirror, preference: .auto, lastFailed: .github),
                     UpdateSource.downloadSource(enclosure: .github, preference: .auto, lastFailed: .github),
                     UpdateSource.downloadSource(enclosure: .mirror, preference: .mirror, lastFailed: .mirror),
                     UpdateSource.downloadSource(enclosure: .github, preference: .github, lastFailed: .github)],
                    [.mirror, .github, .mirror, .mirror, .mirror, .github],
                    "下载换源: 自动档上次在这个源上没下下来就换另一个,两个源轮着来;手动两档不换")

        // 网络失败后补查
        expectEqual([UpdateSource.retryDelay(unit: 0), UpdateSource.retryDelay(unit: 0.5), UpdateSource.retryDelay(unit: 1),
                     UpdateSource.retryDelay(unit: -3), UpdateSource.retryDelay(unit: 9)],
                    [1800, 2700, 3600, 1800, 3600], "补查: 间隔在 30～60 分钟里取,随机数越界夹回来")
        func retries(_ result: String?, auto: Bool = true, recent: Int = 0) -> Bool {
            UpdateSource.shouldScheduleRetry(result: result, autoCheck: auto, recentRetries: recent)
        }
        expectEqual([retries("error_appcast"), retries("error_download"), retries("error_network"), retries("error_network", recent: 3)],
                    [true, true, true, true], "补查: 两个源都取不到 appcast、包没下下来、网络错误都补查,24 小时内第 4 次照样排")
        expectEqual([retries("error_network", recent: 4), retries("error_appcast", auto: false), retries("up_to_date"), retries("available"),
                     retries("error_signature"), retries("error_install"), retries("error_other"), retries(nil)],
                    [false, false, false, false, false, false, false, false],
                    "补查: 24 小时满 4 次、自动检查关着、查成了、验签 / 安装 / 其他错误、用户取消都不补查")
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        expectEqual(UpdateSource.recentRetries([now.addingTimeInterval(-86_400), now.addingTimeInterval(-86_399), now.addingTimeInterval(-60),
                                                now, now.addingTimeInterval(30)], now: now).count,
                    3, "补查: 只数 24 小时窗口里的,比现在还晚的(时钟往回拨过)不算")

        func action(_ result: String?, auto: Bool = true, recent: Int = 0) -> RA {
            UpdateSource.retryAction(result: result, autoCheck: auto, recentRetries: recent)
        }
        expectEqual([action("error_network"), action("error_appcast"), action("error_download")], [RA.schedule, .schedule, .schedule],
                    "补查: 网络类失败排补查")
        expectEqual([action("up_to_date"), action("available"), action("os_too_old"), action("error_network", recent: 4), action("error_appcast", auto: false)],
                    [RA.cancel, .cancel, .cancel, .cancel, .cancel], "补查: 查成了、次数用完、自动检查关着收掉排着的")
        expectEqual([action(nil), action("error_signature"), action("error_install"), action("error_other")], [RA.keep, .keep, .keep, .keep],
                    "补查: 用户取消(一轮结束 error 是 nil)和验签 / 安装 / 其他错误不动排着的")
        expectEqual([UpdateSource.retriesAtLaunch(lastResult: "error_network", autoCheck: true, recentRetries: 0), UpdateSource.retriesAtLaunch(lastResult: "error_appcast", autoCheck: true, recentRetries: 0),
                     UpdateSource.retriesAtLaunch(lastResult: "error_download", autoCheck: true, recentRetries: 0), UpdateSource.retriesAtLaunch(lastResult: "error_network", autoCheck: false, recentRetries: 0),
                     UpdateSource.retriesAtLaunch(lastResult: "up_to_date", autoCheck: true, recentRetries: 0), UpdateSource.retriesAtLaunch(lastResult: "error_install", autoCheck: true, recentRetries: 0),
                     UpdateSource.retriesAtLaunch(lastResult: nil, autoCheck: true, recentRetries: 0)],
                    [true, true, true, false, false, false, false],
                    "补查: 上次记下网络类失败、自动检查开着,启动时排一次(Sparkle 失败那一轮也写了上次检查时刻,不补要等一天)")
        expectEqual([UpdateSource.retriesAtLaunch(lastResult: "error_network", autoCheck: true, recentRetries: 3),
                     UpdateSource.retriesAtLaunch(lastResult: "error_network", autoCheck: true, recentRetries: 4)],
                    [true, false], "补查: 启动时同样算 24 小时内已补查的次数,满 4 次不排")

        let manager = sparkleSource
        expectEqual(sourceHas(sourceBody("func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest)", in: manager),
                              "if let replaced = downloadURLProvider?(url) { request.url = replaced }")
                        && sourceHas(sourceBody("private func downloadURL(for original: URL) -> URL?", in: manager),
                                     "UpdateSource.downloadSource(enclosure: enclosure, preference: AppSettings.shared.updateSource, lastFailed: lastFailedDownloadSource)")
                        && sourceHas(manager, "case .downloadFailed(let error): sourceState.downloadFailed = true lastFailedDownloadSource = downloadSourceThisCycle")
                        && sourceHas(manager, "case .downloaded(let version): lastFailedDownloadSource = nil"),
                    true, "下载换源(契约): 下载前按上次失败的源改写地址,失败记下源,下好清掉")
        expectEqual(sourceHas(sourceBody("private func sourceRetry(for error: NSError?) -> UpdateSource.Retry?", in: manager),
                              "sourceState.retry(after: error, sparkleDomain: SUSparkleErrorDomain, preference: AppSettings.shared.updateSource, lastFailedDownload: lastFailedDownloadSource)"),
                    true, "下载换源(契约): 换不换、换什么由 CheckState 判(行为见上面)")
        let cycleBody = sourceBody("private func handle(_ event: UpdaterDelegateBridge.Event)", in: manager)
        expectEqual(sourceHas(sourceBody("private func afterLaunch()", in: manager), "retryPlan.afterLaunch(lastResult: defaults.string(forKey: UpdateKeys.lastCheckResult))")
                        && sourceHas(cycleBody, "recordCheckResult(result) retryPlan.afterCycle(result: result)")
                        && sourceHas(manager, "static let retryDates = \"settings:updateRetryDates\"")
                        && sourceHas(manager, "loadDates: { UserDefaults.standard.array(forKey: UpdateKeys.retryDates) as? [Date] ?? [] },")
                        && sourceHas(manager, "UserDefaults.standard.set(dates, forKey: UpdateKeys.retryDates)")
                        && sourceHas(manager, "autoCheck: { [weak self] in self?.automaticallyChecksForUpdates ?? false },"),
                    true, "补查(契约): 启动时、一轮结束时交给 Core UpdateRetryPlan;补查时刻落盘在 settings: 键(不进配置导出)")
        let readyCase = manager.range(of: "case .readyToInstall(let reply):").map { String(manager[$0.upperBound...].prefix(1200)) } ?? ""
        expectEqual(sourceHas(readyCase, "if debugPretendOlder {") && sourceHas(readyCase, "reply(.skip) return }")
                        && (readyCase.range(of: "reply(.skip)")?.lowerBound ?? readyCase.endIndex) < (readyCase.range(of: "installTriggerWhenReady {")?.lowerBound ?? readyCase.startIndex)
                        && sourceHas(sourceBody("func updater(_ updater: SPUUpdater, shouldProceedWithUpdate updateItem: SUAppcastItem, updateCheck: SPUUpdateCheck) throws", in: manager),
                                     "guard updateCheck == .updatesInBackground, pretendsOlder, !MainActor.assumeIsolated({ pretendBackgroundProvider?() ?? false }) else { return }"),
                    true, "当成旧版(契约): 下好一律答 skip、排在「已答过 install」之前;后台检查一律拦下,只有页面上点的会下")
        let failDownloadCase = manager.range(of: "case let .failDownload(kinds):").map { String(manager[$0.upperBound...].prefix(400)) } ?? ""
        expectEqual(sourceHas(failDownloadCase, "debugFailingDownloads.contains(failed), !kinds.contains(failed) { lastFailedDownloadSource = nil }"),
                    true, "下载换源(契约): 收掉调试失败时清掉它造成的「上次没下下来」,下一次真下载不白换源")
    }

    // ---- 回调之外发的检查(Core UpdateCheckSender,15 章决策 175)----
    do {
        print("\n== 回调之外发的检查 ==")

        let plain = SenderRig()
        plain.sender.send(.background)
        expectEqual([plain.fired == [.background], plain.sender.waiting, plain.refreshes.isEmpty], [true, false, true],
                    "回调之外: 不忙、不读测试版地址时当场发后台检查")

        let beta = SenderRig()
        beta.beta = true
        beta.sender.send(.background)
        let beforeRefresh = beta.fired
        let refreshCount = beta.refreshes.count
        beta.refreshes.forEach { $0() }
        expectEqual([[S.Dispatch](repeating: .background, count: refreshCount), beforeRefresh, beta.fired], [[.background], [], [.background]],
                    "回调之外: 要读 GitHub 测试版地址的后台检查先刷地址、刷完才发")
        let noRefresh = SenderRig()
        noRefresh.beta = true
        noRefresh.sender.send(.background, refreshBeta: false)
        expectEqual([noRefresh.refreshes.count, noRefresh.fired.count], [0, 1], "回调之外: 调用方已经刷过(refreshBeta: false)就不再刷")

        let dedupe = SenderRig()
        dedupe.busyFor = 2
        dedupe.sender.send(.background)
        dedupe.sender.send(.background)
        dedupe.sender.send(.background)
        let chainsWhileBusy = dedupe.queue.count
        dedupe.drain()
        expectEqual([chainsWhileBusy, dedupe.fired.count, dedupe.sender.waiting ? 1 : 0], [1, 1, 0],
                    "回调之外: 等会话期间连发几次只开一条轮询,清掉后只发一次")

        let keepPage = SenderRig()
        keepPage.busyFor = 1
        keepPage.sender.send(.page(generation: 1))
        keepPage.sender.send(.background)
        keepPage.drain()
        let pageOverBg = SenderRig()
        pageOverBg.busyFor = 1
        pageOverBg.sender.send(.background)
        pageOverBg.sender.send(.page(generation: 1))
        pageOverBg.drain()
        expectEqual([keepPage.fired, pageOverBg.fired], [[.page], [.page]], "回调之外: 还在等的页面检查不被后台检查顶掉;页面检查顶掉排着的后台检查")

        let cancelled = SenderRig()
        cancelled.busyFor = 1
        cancelled.sender.send(.page(generation: 1))
        cancelled.page = S.PageState(generation: 2, checking: true)
        cancelled.drain()
        let leftChecking = SenderRig()
        leftChecking.busyFor = 1
        leftChecking.sender.send(.page(generation: 1))
        leftChecking.page = S.PageState(generation: 1, checking: false)
        leftChecking.drain()
        expectEqual([cancelled.fired, leftChecking.fired], [[.abandon], [.abandon]],
                    "回调之外: 等的这段时间页面点了「取消」(代次变了)或已不在「正在检查」,到点不发")
        let stalePage = SenderRig()
        stalePage.busyFor = 1
        stalePage.sender.send(.page(generation: 1))
        stalePage.page = S.PageState(generation: 2, checking: true)
        stalePage.sender.send(.background)
        stalePage.drain()
        expectEqual(stalePage.fired, [.background], "回调之外: 已作废的页面检查被后来的后台检查顶掉")

        let stuckPage = SenderRig()
        stuckPage.busyFor = 1000
        stuckPage.sender.send(.page(generation: 1), failure: SoftwareUpdateFailure(stage: .update, reason: .downloadFailed))
        stuckPage.drain()
        let stuckStale = SenderRig()
        stuckStale.busyFor = 1000
        stuckStale.sender.send(.page(generation: 1))
        stuckStale.page = S.PageState(generation: 2, checking: true)
        stuckStale.drain()
        let stuckBg = SenderRig()
        stuckBg.busyFor = 1000
        stuckBg.sender.send(.background)
        stuckBg.drain()
        expectEqual([stuckPage.dropped, stuckStale.dropped, stuckBg.dropped, stuckPage.fired.map { "\($0)" }],
                    [["page live=true err=update"], ["page live=false err=-"], ["bg live=false err=-"], []],
                    "回调之外: 等满还没清掉就不发;只有代次没变、还在等的页面检查算还作数(带上换源重查的错误)")

        expectEqual([S.busy(.background, sessionInProgress: false, canCheck: false), S.busy(.page(generation: 0), sessionInProgress: false, canCheck: false),
                     S.busy(.background, sessionInProgress: true, canCheck: true), S.busy(.page(generation: 0), sessionInProgress: true, canCheck: true),
                     S.busy(.page(generation: 0), sessionInProgress: true, canCheck: false)],
                    [false, false, true, false, true],
                    "回调之外: 后台检查有会话就等;页面检查只在会话在跑且不能检查时等(正给用户看着更新时直接发,Sparkle 回 showUpdateInFocus)")
        func reads(_ request: S.Request, beta: Bool = true, _ preference: UpdateSource.Preference, _ active: UpdateSource.Kind) -> Bool {
            S.readsGitHubBeta(request, receiveBeta: beta, preference: preference, active: active)
        }
        expectEqual([reads(.background, beta: false, .github, .github), reads(.page(generation: 0), beta: false, .github, .github),
                     reads(.background, .auto, .mirror), reads(.background, .github, .github), reads(.background, .mirror, .github),
                     reads(.page(generation: 0), .auto, .github), reads(.page(generation: 0), .github, .mirror)],
                    [false, false, true, true, false, true, false],
                    "回调之外: 没开测试版不刷;后台检查看首选(只设镜像的不读 GitHub),页面检查看这一刻读的源")
    }

    // ---- 网络失败后的补查(Core UpdateRetryPlan,15 章决策 168、173、175)----
    do {
        print("\n== 补查计划 ==")
        let launch = RetryPlanRig()
        launch.plan.afterLaunch(lastResult: TelemetryUpdateStatus.errorNetwork)
        expectEqual([launch.timers.count == 1, launch.plan.scheduledAt == launch.now.addingTimeInterval(1800)], [true, true],
                    "补查计划: 启动时上次是网络失败就排一次")
        let spent = RetryPlanRig()
        spent.stored = (1...4).map { spent.now.addingTimeInterval(TimeInterval(-600 * $0)) }
        spent.plan.afterLaunch(lastResult: TelemetryUpdateStatus.errorNetwork)
        spent.plan.afterCycle(result: TelemetryUpdateStatus.errorAppcast)
        expectEqual([spent.timers.count, spent.plan.recentCount()], [0, 4], "补查计划: 落盘的 24 小时内已有 4 次时,启动和一轮结束都不再排")
        let fired = RetryPlanRig()
        fired.plan.afterCycle(result: TelemetryUpdateStatus.errorNetwork)
        fired.timers.first?.fire()
        let relaunched = RetryPlanRig()
        relaunched.now = fired.now
        relaunched.stored = fired.stored
        expectEqual([fired.checks, fired.stored.count, relaunched.plan.recentCount(), fired.plan.scheduledAt == nil ? 1 : 0], [1, 1, 1, 1],
                    "补查计划: 到点发一次后台检查、把这次记进落盘的窗口,重启后(新实例读同一份存储)照样算上")
        let off = RetryPlanRig()
        off.plan.afterCycle(result: TelemetryUpdateStatus.errorNetwork)
        off.auto = false
        off.timers.first?.fire()
        expectEqual([off.checks, off.stored.count], [0, 0], "补查计划: 到点时自动检查关了就不查、不记次数")
        let prune = RetryPlanRig()
        prune.stored = [prune.now.addingTimeInterval(-90_000), prune.now.addingTimeInterval(-60)]
        expectEqual([prune.plan.recentCount(), prune.stored.count], [1, 1], "补查计划: 数次数时把 24 小时外的清出存储")
        let cancel = RetryPlanRig()
        cancel.plan.afterCycle(result: TelemetryUpdateStatus.errorNetwork)
        cancel.plan.afterCycle(result: nil)
        let keptAfterNil = cancel.plan.scheduledAt != nil
        cancel.plan.afterCycle(result: TelemetryUpdateStatus.upToDate)
        expectEqual([keptAfterNil, cancel.plan.scheduledAt == nil, cancel.cancels == 1], [true, true, true],
                    "补查计划: 用户取消那一轮不动排着的,查成了收掉")
        let reset = RetryPlanRig()
        reset.stored = [reset.now]
        reset.plan.afterCycle(result: TelemetryUpdateStatus.errorNetwork)
        reset.plan.reset()
        expectEqual([reset.stored.count, reset.plan.scheduledAt == nil ? 1 : 0], [0, 1], "补查计划: reset 收掉排着的、清空记下的时刻")
    }

    // ---- 「软件更新」页空闲时第二行(Core SoftwareUpdateIdleLine,15 章决策 175)----
    do {
        print("\n== 软件更新页空闲那一行 ==")
        let t = Date(timeIntervalSince1970: 1_900_000_000)
        func line(_ result: String?, updated: String? = nil, version: String? = nil, downloaded: Bool = false, last: Date? = t) -> L {
            L.resolve(updatedTo: updated, availableVersion: version, availableDownloaded: downloaded, lastResult: result, lastCheck: last)
        }
        expectEqual([line("error_download", version: "2.0"), line("available", version: "2.0"), line("error_download", version: "2.0", downloaded: true),
                     line("up_to_date", version: "2.0")],
                    [.downloadFailed(version: "2.0"), .downloading(version: "2.0"), .downloaded(version: "2.0"), .available(version: "2.0")],
                    "空闲那一行: 后台查到新版(含页面上的「更新失败」让位之后)写有新版本,下载失败、正在下、已下好分开写,不说「已是最新版本」")
        expectEqual([line("error_appcast"), line("error_network"), line("error_other")], [.checkFailed(lastCheck: t), .checkFailed(lastCheck: t), .checkFailed(lastCheck: t)],
                    "空闲那一行: 上次没查成(appcast、网络、其他错误)写无法检查更新")
        expectEqual([line("up_to_date"), line("os_too_old"), line(nil), line("error_signature"), line("error_download"), line("available")],
                    [.upToDate(lastCheck: t), .upToDate(lastCheck: t), .upToDate(lastCheck: t), .lastChecked(t), .lastChecked(t), .lastChecked(t)],
                    "空闲那一行: 查成了、没记过结果写已是最新;验签 / 下载失败、查到过但已不在内存里只写上次检查时间")
        expectEqual([line("error_download", updated: "1.9", version: "2.0"), line("up_to_date", last: nil)], [.updatedTo("1.9"), .neverChecked],
                    "空闲那一行: 装好重启那一次写已更新到;没检查过写尚未检查")
        expectEqual(L.checkFailureResults.isDisjoint(with: [TelemetryUpdateStatus.upToDate, TelemetryUpdateStatus.osTooOld, TelemetryUpdateStatus.available])
                        && L.checkFailureResults.isSubset(of: Set(TelemetryUpdateStatus.lastCheckResults)),
                    true, "空闲那一行: 没查成的结果都在遥测名单里,跟查成了的不重叠")
        func appSource(_ name: String) -> String {
            (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("lyrimuse/Settings/\(name)"), encoding: .utf8)) ?? ""
        }
        let page = appSource("SoftwareUpdatePage.swift")
        let manager = appSource("SparkleUpdaterManager.swift")
        expectEqual(sourceHas(page, "} else { SoftwareUpdateIdleLineView(line: updater.idleLine) }")
                        && sourceHas(page, "case .downloadFailed(let version): Self.secondary(String(format: L10n.t(\"有新版本 %@\"), version) + \" · \" + L10n.t(\"下载失败\"))")
                        && sourceHas(page, "case .checkFailed(let date): dotLine(.orange, L10n.t(\"无法检查更新\")")
                        && sourceHas(manager, "lastResult: UserDefaults.standard.string(forKey: UpdateKeys.lastCheckResult),")
                        && sourceHas(manager, "availableVersion: availableUpdate?.version,"),
                    true, "空闲那一行(契约): 页面按 Core 判的那一行渲染,结果读落盘的上次检查结果")

        print("\n== 上次检查读的源 ==")
        func records(_ result: String, _ loaded: Bool) -> Bool { UpdateSource.recordsCheckSource(result: result, appcastLoaded: loaded) }
        expectEqual([records("available", true), records("up_to_date", true), records("error_appcast", false), records("error_network", false),
                     records("available", false), records("error_install", false), records("error_download", false)],
                    [true, true, true, true, false, false, false],
                    "检查源: 读过 appcast 或取 appcast 失败的一轮才记读的源;续装上一轮留下的更新(没读 appcast)不记")
        expectEqual(sourceHas(sourceBody("private func recordCheckResult(_ result: String?, version: String? = nil)", in: manager),
                              "if UpdateSource.recordsCheckSource(result: result, appcastLoaded: sourceState.appcastLoaded) {"),
                    true, "检查源(契约): 记结果时按 recordsCheckSource 决定写不写源")
    }
}

/// 并发跑脚本时各自写自己那一格,互不重叠。
private final class UpdateChannelScriptResults: @unchecked Sendable {
    let slots: UnsafeMutableBufferPointer<ProcessRunner.Result?>
    init(count: Int) {
        slots = .allocate(capacity: count)
        slots.initialize(repeating: nil)
    }
    deinit {
        slots.deinitialize()
        slots.deallocate()
    }
}

/// 「回调之外发的检查」那段的假 hooks:busy 前 busyFor 次答忙,after 排进 queue 由 drain 手动推进。
private final class SenderRig {
    var busyFor = 0, busyCalls = 0, pollChains = 0
    var queue: [() -> Void] = []
    var refreshes: [() -> Void] = []
    var beta = false
    var page = S.PageState(generation: 1, checking: true)
    var fired: [S.Dispatch] = []
    var dropped: [String] = []
    lazy var sender = S(hooks: .init(
        busy: { [unowned self] _ in self.busyCalls += 1; return self.busyCalls <= self.busyFor },
        after: { [unowned self] _, next in self.queue.append(next) },
        readsGitHubBeta: { [unowned self] _ in self.beta },
        refreshBeta: { [unowned self] done in self.refreshes.append(done) },
        page: { [unowned self] in self.page },
        fire: { [unowned self] in self.fired.append($0) },
        drop: { [unowned self] request, live, failure in self.dropped.append("\(request.isPage ? "page" : "bg") live=\(live) err=\(failure.map { "\($0.stage)" } ?? "-")") }))
    func drain() { while !queue.isEmpty { queue.removeFirst()() } }
}

/// 「补查计划」那段的假时钟、假存储、假定时器。
private final class RetryPlanRig {
    var auto = true
    var now = Date(timeIntervalSince1970: 2_000_000_000)
    var stored: [Date] = []
    var timers: [(delay: TimeInterval, fire: () -> Void)] = []
    var cancels = 0, checks = 0
    var logs: [String] = []
    lazy var plan = UpdateRetryPlan(hooks: .init(
        autoCheck: { [unowned self] in self.auto }, now: { [unowned self] in self.now }, delay: { 1800 },
        schedule: { [unowned self] delay, fire in
            self.timers.append((delay, fire))
            return { [unowned self] in self.cancels += 1 }
        },
        check: { [unowned self] in self.checks += 1 },
        loadDates: { [unowned self] in self.stored }, saveDates: { [unowned self] in self.stored = $0 },
        log: { [unowned self] in self.logs.append($0) }))
}
