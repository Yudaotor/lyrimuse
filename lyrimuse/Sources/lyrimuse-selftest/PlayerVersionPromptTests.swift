import Foundation
import LyrimuseCore

private typealias C = PlayerVersionCompare
private typealias S = PlayerVersionStatus

/// 「装的大版本比实测新」提示:只比主版本号、读不出不提示、按 bundle id 各记各的、忽略到更高才再提示、0.x 边界,
/// 登记表无本机路径且覆盖 players.json,界面接线契约。见 02 章决策 397 下一条。
@MainActor
func runPlayerVersionPromptTests() {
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
            let one = S.staleVariants(installedVersions: [id: hi], ignoredMajors: [:])
            expectEqual(one.count, 1, "状态: 装的大版本比实测高一条,落后一条")
            expectEqual(one.first?.majorLabel, hiLabel, "状态: 落后条的大版本标为装的大版本")
            expectEqual(one.first?.installed, hi, "状态: 带上真装的完整版本")
            expectEqual(one.first?.testedTo, row.testedHighest, "状态: 带上实测到的版本")

            expectEqual(S.staleVariants(installedVersions: [id: hi], ignoredMajors: [id: hiLabel]).isEmpty, true,
                        "忽略: 忽略当前大版本后同大版本不再提示")
            expectEqual(S.staleVariants(installedVersions: [id: higher], ignoredMajors: [id: hiLabel]).count, 1,
                        "忽略: 忽略后再升一个大版本又提示")
            expectEqual(S.staleVariants(installedVersions: [id: hi], ignoredMajors: ["com.other.absent": hiLabel]).count, 1,
                        "忽略: 别的 bundle id 的忽略不影响这一个")
        }
        expectEqual(S.staleVariants(installedVersions: [:], ignoredMajors: [:]).isEmpty, true, "状态: 没装的不提示")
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
            expectEqual(S.staleVariants(installedVersions: [row.bundleID: bumped], ignoredMajors: [:]).count, 1,
                        "登记表: \(row.name) 主版本 +1 会提示")
        }
        // 同款播放器的两个变体(酷狗 Mac / 概念版 …)各记各的:只给其中一个塞高版本,不会连累 testedHighest 更低的另一个。
        let siblings = Dictionary(grouping: PlayerTestedVersions.all.filter { $0.promptable && !$0.testedHighest.isEmpty },
                                  by: \.player).first { $0.value.count > 1 }?.value
        if let pair = siblings, let high = pair.max(by: { C.majorLabelGreater(($1).testedHighest, than: ($0).testedHighest) }) {
            let others = pair.filter { $0.bundleID != high.bundleID }
            let bumpedHigh = C.major(high.testedHighest, parts: high.majorParts).first.map { "\($0 + 1).0" } ?? ""
            let flagged = S.staleVariants(installedVersions: [high.bundleID: bumpedHigh], ignoredMajors: [:])
            expectEqual(flagged.contains { $0.bundleID != high.bundleID }, false,
                        "登记表: 只给 \(high.name) 塞高版本,不连累同款别的变体")
            _ = others
        }
    }

    // ---- 界面接线契约 ----
    do {
        let picker = sourceFile("lyrimuse/Settings/PlayerPicker.swift")
        expectEqual(sourceHas(picker, "PlayerVersionMarker(player: player, variants: staleVariants, hovered: $markerHovered)"), true,
                    "接线: 格子右上角挂版本落后标记")
        expectEqual(sourceHas(picker, "PlayerVersionStatus.staleByPlayer"), true, "接线: 按 player 分组落后版本")
        expectEqual(sourceHas(picker, "suppressNote: markerHovered"), true, "接线: 标记悬停时压住格子说明")

        // 读版本按精确 bundle id,不走会把别名(iPad 版、概念版、Spotube 5.x)折叠成本体的 applicationURL,
        // 否则会把本体的高版本号记到别名行、跟别名行自己的 testedHighest 比就恒判过时。
        let prompt = sourceFile("lyrimuse/Settings/PlayerVersionPrompt.swift")
        expectEqual(sourceHas(prompt, "exactAppURL(forBundleID: id)"), true, "接线: 读版本用精确 bundle id")
        expectEqual(sourceHas(prompt, "PlayerBundleAliases.applicationURL"), false,
                    "接线: 读版本不走会折叠别名的 applicationURL")

        let marker = sourceFile("lyrimuse/Settings/PlayerVersionMarker.swift")
        expectEqual(sourceHas(marker, "FeedbackReporter.openPlayerVersionEmail(name: variant.name, installed: variant.installed, testedTo: variant.testedTo)"), true,
                    "接线: 反馈页「发送邮件」走 FeedbackReporter")
        expectEqual(sourceHas(marker, "FeedbackReporter.openPlayerVersionIssue(name: variant.name, installed: variant.installed, testedTo: variant.testedTo)"), true,
                    "接线: 反馈页「前往 GitHub」走 FeedbackReporter")
        // 点邮件 / GitHub 也按忽略处理。
        expectEqual(sourceCount(marker, "PlayerVersionIgnoreStore.shared.ignore(bundleID: variant.bundleID, major: variant.majorLabel)"), 3,
                    "接线: 忽略 / 发邮件 / 去 GitHub 三处都记忽略")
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
