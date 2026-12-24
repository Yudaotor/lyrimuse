import Foundation
import LyrimuseCore

// 「辅助功能」授权放行到哪一步的判定(Core `AccessibilityAccess`)。由 runOpsDiagnosticsTests 调用。
// 全部用假的系统回答,不读本机的真实授权。
private typealias Access = AccessibilityAccess

func accessibilityAccessChecks() {
    print("\n== 辅助功能授权范围 ==")
    let amazon = "com.amazon.music", soda = "com.soda.music"
    /// 27.3 起的系统:放行了 `allowed` 这几个;nil 为全部。
    func scoped(_ allowed: Set<String>?) -> Access.Probe {
        Access.Probe(trusted: { allowed.map { !$0.isEmpty } ?? true },
                     targeted: { ids in allowed.map { Set(ids).isSubset(of: $0) } ?? true },
                     allApps: { allowed == nil })
    }

    // ---- 判定 ----
    expectEqual([Access.scope(scoped(nil)), Access.scope(scoped([soda])), Access.scope(scoped([]))], [.full, .partial, .none],
                "授权范围: 全部 / 部分 / 没放行")
    expectEqual([Access.allows(soda, scoped(nil)), Access.allows(soda, scoped([soda])), Access.allows(amazon, scoped([soda])),
                 Access.allows(soda, scoped([]))], [true, true, false, false],
                "授权范围: 目标在名单里才算放行,名单外的不算")
    expectEqual(Access.snapshot(of: [soda, amazon], scoped([soda])), .init(scope: .partial, allowed: [soda]), "授权范围: 一次问几家")
    let snapshot = Access.Snapshot(scope: .partial, allowed: [soda])
    expectEqual([snapshot.allows(soda), snapshot.allows(amazon), Access.Snapshot(scope: .full).allows(amazon)], [true, false, true],
                "授权范围: 全部放行时不看名单")

    // ---- 旧系统只有总开关 ----
    let oldOn = Access.Probe(trusted: { true }), oldOff = Access.Probe(trusted: { false })
    expectEqual([Access.scope(oldOn), Access.scope(oldOff)], [.full, .none], "授权范围: 旧系统只有给了和没给")
    expectEqual([Access.allows(amazon, oldOn), Access.allows(amazon, oldOff)], [true, false], "授权范围: 旧系统按总开关答")

    // ---- 没授权时讲哪一套步骤 ----
    expectEqual(Access.guidance(trusted: false, everGranted: true, scoped: true), .readdWithScope,
                "授权步骤: 27.3 起授权失效,加回来时还要选放行范围")
    expectEqual(Access.guidance(trusted: false, everGranted: false, scoped: true), .add, "授权步骤: 27.3 起从没授权过,讲添加")
    expectEqual(Access.guidance(trusted: false, everGranted: true, scoped: false), .readd, "授权步骤: 旧系统授权失效,只讲移除再加")
    expectEqual([Access.guidance(trusted: false, everGranted: false, scoped: false), Access.guidance(trusted: true, everGranted: true, scoped: true)],
                [.turnOn, .widen], "授权步骤: 旧系统没授权过讲打开;27.3 起放行了一部分讲改范围,不当成失效")

    // ---- 新进程的结论 ----
    let stale = Access.FreshAnswer(asked: [soda, amazon], inProcess: .init(scope: .full, allowed: [soda, amazon]),
                                   fresh: .init(scope: .partial, allowed: [soda]))
    expectEqual(Access.scope(inProcess: .full, fresh: stale), .partial, "授权范围: 本进程还拿着旧答案时信新进程")
    expectEqual([Access.allows(soda, inProcess: true, fresh: stale), Access.allows(amazon, inProcess: true, fresh: stale)], [true, false],
                "授权范围: 逐家也信新进程")
    expectEqual([Access.scope(inProcess: .none, fresh: stale), Access.scope(inProcess: .full, fresh: nil)], [.none, .full],
                "授权范围: 本进程的答案变了就信本进程,没查过新进程也是")
    expectEqual([Access.allows(amazon, inProcess: false, fresh: stale), Access.allows("com.other", inProcess: true, fresh: stale)], [false, true],
                "授权范围: 逐家的答案变了、或没问过这一家时信本进程")

    // ---- 新进程那一行输出 ----
    for one in [Access.Snapshot(scope: .none), .init(scope: .full, allowed: [soda, amazon]), .init(scope: .partial, allowed: [soda])] {
        expectEqual(Access.decode(Access.encode(one) + "\n"), one, "授权范围: 输出往返 \(one.scope.rawValue)")
    }
    expectEqual([Access.decode(""), Access.decode("denied com.a"), Access.decode("\n")], [nil, nil, nil], "授权范围: 认不出的输出不算结论")

    // ---- 注入 ----
    Access.simulate(.init(scope: .partial, allowed: [soda]))
    expectEqual([Access.scope() == .partial, Access.allows(soda), Access.allows(amazon), Access.refuses(bundleID: amazon),
                 Access.refuses(bundleID: soda)], [true, true, false, true, false], "授权范围: 注入的状态各处都按它答")
    Access.simulate(nil)
    expectEqual(Access.simulated, nil, "授权范围: 注入撤掉")

    accessibilityAccessContracts()
}

/// 源码契约:只看总开关的地方登记在册,有原因可报的出口要把「没放行这个 App」认成没授权。
private func accessibilityAccessContracts() {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func text(_ path: String) -> String { (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    let general = Data("AXIsProcessTrusted()".utf8), alias = Data("AccessibilitySkipPress.isTrusted".utf8)
    var users: Set<String> = []
    for target in ["LyrimuseCore", "lyrimuse"] {
        let base = root.appendingPathComponent(target)
        for case let path as String in FileManager.default.enumerator(atPath: base.path) ?? .init() where path.hasSuffix(".swift") {
            guard let data = try? Data(contentsOf: base.appendingPathComponent(path), options: .mappedIfSafe) else { continue }
            if data.range(of: general) != nil || data.range(of: alias) != nil { users.insert("\(target)/\(path)") }
        }
    }
    // 只读、读不到就当没有的那些(系统拒绝时本来就回空),和下面单独核对的几个出口。
    let local = ["AccessibilityAccess", "AccessibilitySkipPress", "AmazonMusicFavoriteControl", "AmazonMusicModeControl", "AmazonMusicUIProbe",
                 "AnyListenControls", "AudirvanaControls", "BodianControls", "CogControls", "CogPlayhead", "CogStream", "FoobarMenuControl",
                 "IINAControls", "IINAPlayhead", "KuwoModeControl", "MenuTitleFavorite", "PinePlayhead", "PineVolume", "PlaybackMenuControl",
                 "ProgressBarDuration", "ReampVolume", "SodaMusicControl"].map { "LyrimuseCore/Local/\($0).swift" }
    let registered = Set(local + ["lyrimuse/TouchBar/FocusedTextInputMonitor.swift", "lyrimuse/MenuBar/MenuBarStatusItem.swift"])
    expectEqual(users.subtracting(registered).sorted(), [],
                "授权范围(契约): 新的地方别只看 AXIsProcessTrusted,它放行过任意一个 App 就为真;按目标问 AccessibilityAccess.allows,要看所有 App 的问 scope() == .full")
    for path in ["SodaMusicControl", "IINAControls", "AnyListenControls", "BodianControls", "PlaybackMenuControl"] {
        let source = text("LyrimuseCore/Local/\(path).swift")
        expectEqual(sourceHas(source, "guard AXIsProcessTrusted() else { return .notTrusted }\nif AccessibilityAccess.refuses(bundleID:"), true,
                    "授权范围(契约): \(path) 把「没放行这个 App」回成没授权,不混进没在跑、菜单读不到")
    }
    expectEqual([text("LyrimuseCore/Local/AmazonMusicUIProbe.swift").contains("!AccessibilityAccess.refuses(pid: pid) else { return .failure(.init(.notTrusted"),
                 text("LyrimuseCore/Local/AccessibilitySkipPress.swift").contains("if AccessibilityAccess.refuses(pid: app.processIdentifier) { return .notTrusted }"),
                 text("lyrimuse/MenuBar/MenuBarCenterLyrics.swift").contains("mayReadEveryApp: Bool { AccessibilityAccess.scope() == .full }")],
                [true, true, true], "授权范围(契约): 读进度、跳过广告认得出被拒,菜单栏正中要全部放行")
    expectEqual([sourceHas(text("lyrimuse/OnboardingView.swift"), "trailing()\n.fixedSize(horizontal: true, vertical: false)"),
                 text("lyrimuse/Settings/SettingsDesignSystem.swift").contains(".minimumScaleFactor(0.7).fixedSize(horizontal: false, vertical: true)")],
                [true, true], "授权范围(契约): 没放行的名字列得长时,引导页右侧按钮不截断、设置里单个单词的标题不缩小")
}
