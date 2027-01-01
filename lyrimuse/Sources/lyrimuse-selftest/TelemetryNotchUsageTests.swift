import Foundation
import LyrimuseCore

private typealias Bands = TelemetryNotchBands
private typealias Tally = NotchExpansionTally
private final class Surface {}

/// 灵动岛的宽度、字号分档和展开次数(14 章决策 406),由 `runTelemetryTests` 接着跑。
func telemetryNotchUsageChecks() {
    print("\n== 遥测:灵动岛宽度字号分档、展开次数 ==")
    func bands(_ setting: String, _ values: [Double]) -> [String?] { values.map { Bands.label(setting: setting, value: $0) } }

    expectEqual(bands("notchContentWidth", [200, 202, 250, 252, 254, 298, 300, 350, 478, 480, 482, 800]),
                ["200", "201-251", "201-251", "252", "253-299", "253-299", "300-349", "350-479", "350-479", "480", "481-800", "481-800"],
                "分档: 平时宽度,极简的 200、出厂 252、贴顶的 480 各自一档")
    expectEqual(bands("notchExpandedContentWidth", [200, 398, 400, 480, 482, 484, 580, 582, 584, 698, 700, 800]),
                ["200-399", "200-399", "400-481", "400-481", "482", "483-581", "483-581", "582", "583-699", "583-699", "700-800", "700-800"],
                "分档: 展开宽度,出厂 482、预设 582 跟自己拖的分得开")
    expectEqual(bands("notchFontSize", [11, 12, 13, 14, 15, 16, 17]), ["11-12", "11-12", "13", "14-15", "14-15", "16-17", "16-17"],
                "分档: 字号,出厂 13 单独一档")
    expectEqual(bands("notchFontSize", [3, 40, .nan, .infinity]) + bands("overlayWidth", [488]), ["11-12", "24-32", nil, nil, nil],
                "分档: 手改过的越界值归到两头,不是有限数的不报,别的宽度不分档")
    expectEqual(bands("notchContentWidth", [359, 360, 361]), ["350-479", "360", "350-479"],
                "分档: 两套居中预设的宽度单独统计，前后仍归原档")
    expectEqual(bands("notchFontSize", [18, 23, 24, 32]), ["18-23", "18-23", "24-32", "24-32"],
                "分档: 大字号不归入 16-17")
    // 单独成档的几个数就是出厂值和内置预设会写下的宽度:改了预设,这里跟着红。
    let factory = (steady: 252.0, expanded: 482.0)
    let presetWidths = NotchStylePreset.builtIns.map { $0.appliedWidths(steady: factory.steady, expanded: factory.expanded) ?? factory }
    expectEqual(presetWidths.map { "\(Int($0.steady))" }.filter { !Bands.labels(setting: "notchContentWidth").contains($0) }
                    + presetWidths.map { "\(Int($0.expanded))" }.filter { !Bands.labels(setting: "notchExpandedContentWidth").contains($0) }, [],
                "分档: 全部内置预设写下的宽度各自单独一档")
    expectEqual(TelemetrySettingSnapshot([("notchContentWidth", 263.0), ("notchExpandedContentWidth", 582.0), ("notchFontSize", 13.0),
                                          ("overlayWidth", 488.0)]).choices(),
                ["notchContentWidth": "253-299", "notchExpandedContentWidth": "582", "notchFontSize": "13"],
                "分档: 快照里只带档位,不带确切数值,别的连续数值照旧不报")

    // 展开次数。
    let main = Surface(), second = Surface()
    let a = ObjectIdentifier(main), b = ObjectIdentifier(second)
    /// 展开、收回各一次,返回记下的动作。
    func once(_ tally: inout Tally, _ surface: ObjectIdentifier, by cause: Tally.Cause, from: TimeInterval, to: TimeInterval) -> [TelemetryAction] {
        tally.opened(surface, by: cause, at: from)
        return tally.closed(surface, at: to)
    }
    var plain = Tally()
    expectEqual([once(&plain, a, by: .user, from: 100, to: 103), once(&plain, a, by: .user, from: 110, to: 111),
                 once(&plain, a, by: .finger, from: 200, to: 205)],
                [[.notchExpanded], [.notchExpanded], [.notchExpanded, .notchExpandedTouch]], "展开次数: 隔开的每次算一次,手指点开的另计一项")

    var jitter = Tally()
    let shaking = (0..<40).flatMap { once(&jitter, a, by: .user, from: 100 + Double($0) * 0.5, to: 100.3 + Double($0) * 0.5) }
    expectEqual(shaking, [.notchExpanded], "展开次数: 指针在边上来回蹭 40 下只算一次")
    expectEqual([once(&jitter, a, by: .user, from: 119.8 + Tally.mergeWindow - 0.1, to: 122), once(&jitter, a, by: .user, from: 122 + Tally.mergeWindow, to: 130)],
                [[], [.notchExpanded]], "展开次数: 收回两秒以内又展开算同一次,过了两秒重新算")
    var tapped = Tally()
    expectEqual([once(&tapped, a, by: .user, from: 10, to: 11), once(&tapped, a, by: .finger, from: 12, to: 13), once(&tapped, a, by: .finger, from: 14, to: 15)],
                [[.notchExpanded], [.notchExpandedTouch], []], "展开次数: 并成同一次的,手指那项也最多记一次")

    expectEqual([Tally.Cause(byUser: false, finger: false, debug: false), .init(byUser: true, finger: false, debug: true),
                 .init(byUser: true, finger: true, debug: true), .init(byUser: true, finger: false, debug: false), .init(byUser: true, finger: true, debug: false)],
                [.ignored, .ignored, .ignored, .user, .finger], "展开次数: 自己弹出的、调试造出来的都不算")
    var ignored = Tally()
    expectEqual([once(&ignored, a, by: .ignored, from: 10, to: 14), once(&ignored, a, by: .user, from: 14.5, to: 16), ignored.closed(a, at: 20)],
                [[], [.notchExpanded], []], "展开次数: 不算的那次不影响紧接着的一次;没展开过就收回什么都不记")

    var finger = Tally()
    finger.opened(a, by: .user, at: 10)
    finger.touched(a, at: 10.2)
    var late = Tally()
    late.opened(a, by: .user, at: 10)
    late.touched(a, at: 15)
    expectEqual([finger.closed(a, at: 12), late.closed(a, at: 16)], [[.notchExpanded, .notchExpandedTouch], [.notchExpanded]],
                "展开次数: 指针被手指带过来先按悬停展开的改算手指点开;鼠标展开了一阵再碰的不改")
    var swept = Tally()
    swept.opened(a, by: .user, at: 10)
    swept.discard(a)
    expectEqual(swept.closed(a, at: 10.3), [], "展开次数: 指针横扫路过的不算")
    var screens = Tally()
    screens.opened(a, by: .user, at: 10)
    screens.opened(b, by: .user, at: 10)
    expectEqual(screens.closed(a, at: 14) + screens.closed(b, at: 14), [.notchExpanded], "展开次数: 快捷键让几块屏一起展开只算一次")

    // 记进活动:先只加内存里的次数,一串合成一次写盘。
    let defaults = InMemoryUserDefaults.make()!
    let activity = TelemetryActivity(defaults: defaults, recording: .on)
    for _ in 0..<5 { activity.noteAction(.notchExpanded, deferWrite: true) }
    activity.noteAction(.notchExpandedTouch, deferWrite: true)
    let writesWhileCounting = activity.queuedWrites
    activity.waitForPendingWrites()
    expectEqual(TelemetryActivity(defaults: defaults, recording: .on).completedDays(before: "9999-12-31").map(\.actions),
                [["notch_expanded": 5, "notch_expanded_touch": 1]], "展开次数: 两个键各自计数、落得了盘")
    expectEqual([writesWhileCounting, activity.queuedWrites], [0, 1], "展开次数: 计数时不写盘,攒着写一次")

    // 接线。
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let controller = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/UI/NotchLyricsWindowController.swift"), encoding: .utf8)) ?? ""
    let tally = sourceBody("private func tallyExpansion(at now: TimeInterval)", in: controller)
    expectEqual([sourceHas(sourceBody("private func refreshExpanded()", in: controller), "isExpanded = next\n tallyExpansion(at: now)"),
                 sourceCount(controller, "isExpanded = next") == 1,
                 sourceHas(tally, "TelemetryActivity.shared.noteAction(action, deferWrite: true)"),
                 sourceHas(tally, "let byUser = expandedByUser || peekHold || quickEditing || menuBarPanelHold || soundPanelOpen"),
                 sourceHas(tally, "now < debugInputUntil || simulatedHoverPointer != nil || passThrough?.simulatesPointer == true"),
                 sourceHas(tally, "byUser: shown && byUser, finger: tapExpanded && touch.isActive, debug: debug"),
                 !tally.contains("alertHold") && !tally.contains("milestoneHold")],
                Array(repeating: true, count: 7), "展开次数接线: 只在展开、收回那一刻记;提醒、报喜撑开的和藏着的卡片不算")
    expectEqual([sourceHas(sourceBody("func simulateTap(at cardPoint: CGPoint)", in: controller), "noteDebugInput()"),
                 sourceHas(sourceBody("func enterQuickEdit(_ source: NotchQuickEdit.Source)", in: controller), "if source == .debug { noteDebugInput() }"),
                 sourceHas(sourceBody("func collapseAfterSweep()", in: controller), "Self.expansionTally.discard(ObjectIdentifier(self))\napplyHoverIntent(immediately: true)"),
                 sourceHas(sourceBody("private func touchPressed(", in: controller), "Self.expansionTally.touched(ObjectIdentifier(self), at: now)")],
                [true, true, true, true], "展开次数接线: 调试送进来的操作打上记号,横扫收回前去掉这一次,认出手指时改算")
}
