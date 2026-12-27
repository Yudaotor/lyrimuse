import Foundation
import LyrimuseCore

private typealias C = PlayerVersionCompare
private typealias S = PlayerVersionStatus

/// 每家都在识别、没关任何版本时该提示的。只验版本比较和忽略的用例用它。
private func staleAll(installedVersions: [String: String], ignoredMajors: [String: String]) -> [StalePlayerVariant] {
    S.staleVariants(installedVersions: installedVersions, ignoredMajors: ignoredMajors, players: [.auto], variantsOff: [])
}

/// 该提示的 bundle id,按登记表次序。
private func staleIDs(_ installed: [String: String], ignored: [String: String] = [:], players: Set<PlaybackPlayer>,
                      off: Set<String> = []) -> [String] {
    S.staleVariants(installedVersions: installed, ignoredMajors: ignored, players: players, variantsOff: off).map(\.bundleID)
}

/// 登记表里这个 bundle id 实测到的最高大版本往上加 `by` 的版本号。
private func newer(_ bundleID: String, by step: Int = 1) -> String {
    let row = PlayerTestedVersions.byBundleID[bundleID]
    return "\((C.major(row?.testedHighest ?? "", parts: 1).first ?? 0) + step).0"
}

/// 「装的大版本比实测新」提示:只比主版本号、读不出不提示、按 bundle id 各记各的、忽略到更高才再提示、0.x 边界,
/// 没在识别的播放器和关掉的版本不提示,登记表无本机路径且覆盖 players.json,邮件正文,界面接线契约。见 02 章决策 443、14 章决策 386。
@MainActor
func runPlayerVersionPromptTests() {
    // ---- 最高实测版本只算真放过歌的 ----
    do {
        let root = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let json = (try? Data(contentsOf: root.appendingPathComponent("shared/player-versions.json"))).flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
        let rows = json?["versions"] as? [[String: Any]] ?? []
        var wrong: [String] = []
        for row in rows {
            let tested = row["tested"] as? [[String: Any]] ?? []
            let played = Set(tested.filter { $0["how"] as? String == "played" }.compactMap { $0["version"] as? String })
            let highest = PlayerTestedVersions.byBundleID[row["bundleID"] as? String ?? ""]?.testedHighest ?? "没有这一行"
            if played.isEmpty ? !highest.isEmpty : !played.contains(highest) { wrong.append("\(row["bundleID"] ?? "") \(highest)") }
        }
        expectEqual([rows.isEmpty, rows.contains { ($0["tested"] as? [[String: Any]] ?? []).contains { $0["how"] as? String != "played" } }], [false, true],
                    "登记表: 读得到,里面有只核对过文件、没放过歌的版本")
        expectEqual(wrong, [], "登记表: 最高实测版本不拿没放过歌的版本充数,一次都没放过的为空")
    }

    // ---- 只比主版本号 ----
    do {
        expectEqual(C.numericSegments("1.3.14.3042"), [1, 3, 14, 3042], "比较: 取出全部数字段")
        expectEqual(C.majorLabel("2.1.0", parts: 1), "2", "比较: reAMP 只看第一段")
        expectEqual(C.majorLabel("1.4.9", parts: 2), "1.4", "比较: Spotify 看前两段")
        expectEqual(C.isStale(installed: "2.1.0", testedHighest: "1.7.0", parts: 1), true, "比较: 2.x 比实测的 1.x 新")
        expectEqual(C.isStale(installed: "1.9.0", testedHighest: "1.7.0", parts: 1), false, "比较: 同主版本只是小版本更高不算")
        expectEqual(C.isStale(installed: "1.7.0", testedHighest: "1.7.0", parts: 1), false, "比较: 装的就是实测版本不算")
        expectEqual(C.isStale(installed: "1.5.14.100", testedHighest: "1.4.9", parts: 2), true, "比较: Spotify 1.5 比 1.4 新")
        expectEqual(C.majorLabelGreater("3", than: "2"), true, "比较: 大版本 3 > 2")
        expectEqual(C.majorLabelGreater("1.10", than: "1.9"), true, "比较: 1.10 > 1.9 按数值")
        expectEqual(C.majorLabelGreater("2", than: "2"), false, "比较: 相等不算更大")
    }

    // ---- 读不出版本号一律不提示 ----
    do {
        expectEqual(C.isStale(installed: "", testedHighest: "1.7.0", parts: 1), false, "读不出: 装的版本为空不提示")
        expectEqual(C.isStale(installed: "beta", testedHighest: "1.7.0", parts: 1), false, "读不出: 认不出数字不提示")
        expectEqual(C.isStale(installed: "2.0", testedHighest: "", parts: 1), false, "读不出: 实测版本为空不提示")
        expectEqual(C.majorLabel("nightly", parts: 1), "", "读不出: 展示文字为空串,不写「未知」")
    }

    // ---- 0.x 边界:到 1.0 才提示 ----
    do {
        expectEqual(C.isStale(installed: "0.9.0", testedHighest: "0.5.0", parts: 1), false, "边界: 0.9 相对 0.5 仍是 0.x,不提示")
        expectEqual(C.isStale(installed: "1.0.0", testedHighest: "0.5.0", parts: 1), true, "边界: 到 1.0 才算大版本更新")
    }

    // ---- 按 bundle id 各记各的 + 忽略语义 ----
    // 不钉死某个具体播放器(实测版本会随真机测试上移):取登记表里一个可提示的实测行,
    // 造一个比它高一个大版本的安装版本来验状态逻辑和忽略语义。
    do {
        if let row = PlayerTestedVersions.all.first(where: { $0.promptable && !$0.testedHighest.isEmpty }),
           let base = C.major(row.testedHighest, parts: row.majorParts).first {
            let id = row.bundleID
            let hi = "\(base + 1).0"
            let higher = "\(base + 2).0"
            let hiLabel = C.majorLabel(hi, parts: row.majorParts)
            let one = staleAll(installedVersions: [id: hi], ignoredMajors: [:])
            expectEqual(one.count, 1, "状态: 装的大版本比实测高一条,落后一条")
            expectEqual(one.first?.majorLabel, hiLabel, "状态: 落后条的大版本标为装的大版本")
            expectEqual(one.first?.installed, hi, "状态: 带上真装的完整版本")
            expectEqual(one.first?.testedTo, row.testedHighest, "状态: 带上实测到的版本")

            expectEqual(staleAll(installedVersions: [id: hi], ignoredMajors: [id: hiLabel]).isEmpty, true,
                        "忽略: 忽略当前大版本后同大版本不再提示")
            expectEqual(staleAll(installedVersions: [id: higher], ignoredMajors: [id: hiLabel]).count, 1,
                        "忽略: 忽略后再升一个大版本又提示")
            expectEqual(staleAll(installedVersions: [id: hi], ignoredMajors: ["com.other.absent": hiLabel]).count, 1,
                        "忽略: 别的 bundle id 的忽略不影响这一个")
        }
        expectEqual(staleAll(installedVersions: [:], ignoredMajors: [:]).isEmpty, true, "状态: 没装的不提示")
    }

    // ---- 没在识别的播放器、关掉的版本不提示 ----
    do {
        let reamp = PlaybackPlayer.reamp.bundleIdentifier
        let one = [reamp: newer(reamp)]
        expectEqual(staleIDs(one, players: [.appleMusic]), [], "识别: 手动勾选下没勾的播放器不提示")
        expectEqual(staleIDs(one, players: [.appleMusic, .reamp]), [reamp], "识别: 手动勾选下勾了的提示")
        expectEqual(staleIDs(one, players: [.auto]), [reamp], "识别: 自动识别开着,没单独勾也算在识别")
        expectEqual(staleIDs(one, players: [.auto, .appleMusic]), [reamp], "识别: 自动识别加别家的勾选,仍算在识别")
        expectEqual(staleIDs(one, players: []), [], "识别: 一家都没勾不提示")

        let mac = PlaybackPlayer.foobar2000.bundleIdentifier
        let pad = "com.foobar2000.mobile"
        let both = [mac: newer(mac), pad: newer(pad)]
        expectEqual(staleIDs(both, players: [.foobar2000]), [mac, pad], "版本开关: 都开着,两个版本各提示各的")
        expectEqual(staleIDs(both, players: [.foobar2000], off: [pad]), [mac], "版本开关: 关掉 iPad 版,同一格的 Mac 版照旧")
        expectEqual(staleIDs(both, players: [.auto], off: [mac]), [pad], "版本开关: 自动识别下关掉 Mac 版,iPad 版照旧")
        expectEqual(staleIDs([mac: newer(mac)], players: [.auto], off: [mac]), [], "版本开关: 落后的那个关掉了,这一格没有标记")
        expectEqual(staleIDs(both, players: [.reamp]), [], "版本开关: 整款没勾,两个版本都不提示")
        expectEqual(S.isRecognized(bundleID: "x", player: "no_such_player", players: [.auto], variantsOff: []), false,
                    "识别: 登记表里认不出的播放器不提示")

        let ignored = [mac: C.majorLabel(newer(mac), parts: 1)]
        expectEqual(staleIDs(both, ignored: ignored, players: [.auto]), [pad], "忽略: 只忽略 Mac 版,同一格的 iPad 版照旧")
        expectEqual(staleIDs([mac: newer(mac, by: 2)], ignored: ignored, players: [.auto]), [mac], "忽略: 忽略后升到更高的大版本再出现")
        expectEqual(staleIDs([mac: newer(mac, by: 2)], ignored: ignored, players: [.auto], off: [mac]), [],
                    "忽略: 升到更高但这个版本关着,仍不出现")

        let grouped = S.staleByPlayer(installedVersions: both.merging(one) { a, _ in a }, ignoredMajors: [:],
                                      players: [.foobar2000], variantsOff: [pad])
        expectEqual(grouped.mapValues { $0.map(\.bundleID) }, [PlaybackPlayer.foobar2000.rawValue: [mac]],
                    "分组: 按格子分,识别范围和版本开关都带过去")
    }

    // ---- 登记表跟播放器、版本目录对得上:多版本的说明写在版本浮层对应那一行下面,目录里没有那一行就没处写 ----
    do {
        expectEqual(PlayerTestedVersions.all.filter { PlaybackPlayer(rawValue: $0.player) == nil }.map(\.bundleID), [],
                    "登记表: 每一行的 player 都是认得的播放器")
        let rows = Dictionary(grouping: PlayerTestedVersions.all, by: \.player)
        let orphans = rows.flatMap { player, versions -> [String] in
            let listed = PlaybackPlayer(rawValue: player).map { PlayerVariants.variants(of: $0).map(\.bundleID) } ?? []
            return versions.count == 1 && listed.isEmpty ? [] : versions.map(\.bundleID).filter { !listed.contains($0) }
        }
        expectEqual(orphans, [], "登记表: 有几个版本的播放器,每个版本在版本浮层里都有一行")
    }

    // ---- 反馈邮件 ----
    do {
        let url = FeedbackLinks.playerVersionEmailURL(subject: "Report a problem with reAMP 3.0", player: "reAMP 3.0", testedTo: "2.1.0",
                                                      appVersion: "1.16.0 (Apple Silicon)", macOSVersion: "27.3.1")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let body = items.first { $0.name == "body" }?.value ?? ""
        expectEqual(url.absoluteString.hasPrefix("mailto:\(FeedbackLinks.feedbackEmail)?"), true, "邮件: 写给反馈邮箱")
        expectEqual(items.first { $0.name == "subject" }?.value, "Report a problem with reAMP 3.0", "邮件: 标题用传进来的")
        expectEqual(body, "\n\n—\nLyrimuse 1.16.0 (Apple Silicon) · macOS 27.3.1 · reAMP 3.0 (tested 2.1.0)",
                    "邮件: 正文带 Lyrimuse、系统、播放器和已测试到")
        expectEqual(body.contains { "（），：".contains($0) }, false, "邮件: 正文没有全角标点")
        let reporter = sourceBody("static func openPlayerVersionEmail(", in: sourceFile("lyrimuse/Settings/FeedbackReporter.swift"))
        expectEqual(sourceHas(reporter, "FeedbackLinks.playerVersionEmailURL("), true, "邮件: App 走同一个拼法")
        expectEqual(reporter.contains("（") || reporter.contains("已测试到\")"), false, "邮件: App 侧不自己拼括号和译文")
    }

    // ---- 登记表:单一事实源、无本机路径、覆盖 players.json ----
    do {
        let text = (try? String(contentsOfFile: registryPath, encoding: .utf8)) ?? ""
        expectEqual(text.isEmpty, false, "登记表: shared/player-versions.json 读得到")
        for leak in ["/Users/", "~/.config", "chenyuhao"] {
            expectEqual(text.contains(leak), false, "登记表: 不含本机路径 / 用户名「\(leak)」")
        }
        // 每个 promptable 行都能被状态逻辑用上:大版本更高就提示,证明生成物接得通。
        let fresh = PlayerTestedVersions.all.first { $0.promptable && !$0.testedHighest.isEmpty }
        expectEqual(fresh != nil, true, "登记表: 至少一个可提示的实测行")
        if let row = fresh {
            let bumped = C.major(row.testedHighest, parts: row.majorParts).first.map { "\($0 + 1).0" } ?? ""
            expectEqual(staleAll(installedVersions: [row.bundleID: bumped], ignoredMajors: [:]).count, 1,
                        "登记表: \(row.name) 主版本 +1 会提示")
        }
        // 同款播放器的两个变体(酷狗 Mac / 概念版 …)各记各的:只给其中一个塞高版本,不会连累 testedHighest 更低的另一个。
        let siblings = Dictionary(grouping: PlayerTestedVersions.all.filter { $0.promptable && !$0.testedHighest.isEmpty },
                                  by: \.player).first { $0.value.count > 1 }?.value
        if let pair = siblings, let high = pair.max(by: { C.majorLabelGreater(($1).testedHighest, than: ($0).testedHighest) }) {
            let others = pair.filter { $0.bundleID != high.bundleID }
            let bumpedHigh = C.major(high.testedHighest, parts: high.majorParts).first.map { "\($0 + 1).0" } ?? ""
            let flagged = staleAll(installedVersions: [high.bundleID: bumpedHigh], ignoredMajors: [:])
            expectEqual(flagged.contains { $0.bundleID != high.bundleID }, false,
                        "登记表: 只给 \(high.name) 塞高版本,不连累同款别的变体")
            _ = others
        }
    }

    // ---- 界面接线契约 ----
    do {
        let picker = sourceFile("lyrimuse/Settings/PlayerPicker.swift")
        expectEqual(sourceHas(picker, "PlayerVersionPrompt.staleByPlayer(features: features)"), true, "接线: 按 player 分组落后版本")
        // 多版本的格子,标记和「Mac · iPad」那一行开同一个版本浮层;单版本的标记自己弹。
        let cell = sourceBody("private struct CompactPlayerTileCell", in: picker)
        expectEqual(sourceHas(cell, "PlayerVersionMarker(player: player, variants: staleVariants, presentsPopover: !hasVariants, isOpen: isOpen(hasVariants ? $variantsOpen : $markerOpen), hovered: $markerHovered)"),
                    true, "接线: 多版本的标记开版本浮层,单版本的自己弹")
        expectEqual(sourceHas(cell, "stale: staleVariants, faded: tile.faded, isPresented: isOpen($variantsOpen))"), true,
                    "接线: 版本行跟标记共用开合,也拿到落后版本")
        let variantsPopover = sourceFile("lyrimuse/Settings/PlayerVariantsPopover.swift")
        expectEqual(sourceHas(variantsPopover, "PlayerVariantsPopover(player: player, features: features, stale: stale)"), true,
                    "接线: 版本浮层拿到落后版本")
        expectEqual(sourceHas(variantsPopover, "let outdated = stale.first { $0.bundleID == variant.bundleID }"), true,
                    "接线: 说明写在对应那个版本下面")
        expectEqual(sourceHas(variantsPopover, "PlayerVersionFeedbackPage(variant: variant)"), true, "接线: 版本浮层里翻到反馈页")
        expectEqual(sourceBody("private func compactGrid(", in: picker).contains("PlayerVersionStatus."), false,
                    "接线: 网格不自己拼识别范围")
        expectEqual(sourceHas(picker, "suppressNote: markerHovered"), true, "接线: 标记悬停时压住格子说明")

        // 读版本按精确 bundle id,不走会把别名(iPad 版、概念版、Spotube 5.x)折叠成本体的 applicationURL,
        // 否则会把本体的高版本号记到别名行、跟别名行自己的 testedHighest 比就恒判过时。
        let prompt = sourceFile("lyrimuse/Settings/PlayerVersionPrompt.swift")
        expectEqual(sourceHas(prompt, "exactAppURL(forBundleID: id)"), true, "接线: 读版本用精确 bundle id")
        expectEqual(sourceHas(prompt, "PlayerBundleAliases.applicationURL"), false,
                    "接线: 读版本不走会折叠别名的 applicationURL")

        let judge = sourceBody("static func staleByPlayer(features:", in: prompt)
        expectEqual(sourceHas(judge, "players: features.players, variantsOff: features.effectivePlayerVariantsOff"), true,
                    "接线: 识别范围用勾选集合和生效的版本排除表")
        expectEqual(sourceHas(picker, "installedVersions.watchInstalls {"), true, "接线: 页面开着时装卸了 App 重读版本")
        expectEqual(sourceHas(picker, ".onDisappear { if compact { installedVersions.stopWatchingInstalls() } }"), true,
                    "接线: 页面关掉就不盯文件夹")

        let marker = sourceFile("lyrimuse/Settings/PlayerVersionMarker.swift")
        expectEqual(sourceHas(marker, "Button(L10n.t(\"发送邮件\")) { PlayerVersionPrompt.sendEmail(variant) }"), true,
                    "接线: 反馈页「发送邮件」")
        expectEqual(sourceHas(marker, "Button(L10n.t(\"前往 GitHub\")) { PlayerVersionPrompt.openIssue(variant) }"), true,
                    "接线: 反馈页「前往 GitHub」")
        expectEqual(sourceHas(marker, "{ PlayerVersionPrompt.ignore(variant) }"), true, "接线: 「忽略 N.x」")
        // 点邮件 / GitHub 也按忽略处理。
        for (name, open) in [("sendEmail", "FeedbackReporter.openPlayerVersionEmail("), ("openIssue", "FeedbackReporter.openPlayerVersionIssue(")] {
            let body = sourceBody("static func \(name)(", in: prompt)
            expectEqual(sourceHas(body, open) && sourceHas(body, "ignore(variant)"), true, "接线: \(name) 打开反馈并记忽略")
        }
    }
}

/// 从 selftest 源文件往上数到工作树根,再拼 shared/player-versions.json。
private var registryPath: String {
    repoRoot.appendingPathComponent("shared/player-versions.json").path
}

private let repoRoot: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func sourceFile(_ relative: String) -> String {
    let url = repoRoot.appendingPathComponent("lyrimuse/Sources").appendingPathComponent(relative)
    return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
}
