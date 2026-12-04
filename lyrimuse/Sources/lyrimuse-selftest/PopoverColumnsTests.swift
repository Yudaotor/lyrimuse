import CoreGraphics
import Foundation
import LyrimuseCore

private typealias Plan = PopoverColumnPlan

/// 编辑台浮层一列放不下时分列:`PopoverColumnPlan` 的切法,以及 App 侧接线契约。见 14 章决策 248。
func runPopoverColumnsTests() {

    // MARK: 切法

    let fits = Plan.make(heights: [40, 40, 30], spacing: 10, maxHeight: 200, maxColumns: 3)
    expectEqual(fits.columns, [0..<3], "分列: 一列放得下就一列")
    expectEqual(fits.tallest, 130, "分列: 一列的高度 = 各组之和 + 组间距")

    let ear = Plan.make(heights: [38, 120, 80], spacing: 10, maxHeight: 124, maxColumns: 3)
    expectEqual(ear.columns, [0..<1, 1..<2, 2..<3], "分列: 两列放不下才排三列")
    let two = Plan.make(heights: [60, 60, 60, 60], spacing: 10, maxHeight: 140, maxColumns: 3)
    expectEqual(two.columns, [0..<2, 2..<4], "分列: 两列放得下就停在两列,不多排")
    expectEqual(two.tallest, 130, "分列: 两列时最高那列的高度")

    let capped = Plan.make(heights: [60, 60, 60, 60], spacing: 10, maxHeight: 50, maxColumns: 2)
    expectEqual(capped.columns.count, 2, "分列: 不超过给的最多列数")
    expectEqual(capped.tallest, 130, "分列: 几列都放不下时取最高那列最矮的切法")
    expectEqual(Plan.make(heights: [300], spacing: 10, maxHeight: 100, maxColumns: 3).columns, [0..<1],
                "分列: 只有一组时放不下也只能一列(组不拆)")
    expectEqual(Plan.make(heights: [], spacing: 10, maxHeight: 100, maxColumns: 3).columns, [0..<0], "分列: 没有组时一列空的")
    expectEqual(Plan.make(heights: [50, 50, 50], spacing: 10, maxHeight: 100, maxColumns: 1).columns, [0..<3],
                "分列: 最多一列时不分")
    expectEqual(Plan.make(heights: [50, 50, 50], spacing: 10, maxHeight: 115, maxColumns: 3).columns, [0..<2, 2..<3],
                "分列: 并列时前面的列装得多,读起来先满左列")

    expectEqual(Plan.maxColumns(columnWidth: 320, maxWidth: 1438), 3, "分列: 最多三列")
    expectEqual(Plan.maxColumns(columnWidth: 600, maxWidth: 1438), 2, "分列: 总宽不超过屏幕可用宽")
    expectEqual(Plan.maxColumns(columnWidth: 840, maxWidth: 1438), 1, "分列: 两列就出屏的浮层不分列")
    expectEqual(Plan.maxColumns(columnWidth: 0, maxWidth: 1438), 1, "分列: 列宽没量出来时按一列")

    // 随机对拍:按原顺序、每组恰好一次;跟穷举所有切法比,列数和最高那列都对得上。
    var rng = SeededGenerator(seed: 0x0C01)
    var mismatches: [String] = []
    for _ in 0..<400 {
        let n = Int.random(in: 1...7, using: &rng)
        let heights = (0..<n).map { _ in CGFloat(Int.random(in: 20...160, using: &rng)) }
        let maxH = CGFloat(Int.random(in: 60...400, using: &rng))
        let maxC = Int.random(in: 1...3, using: &rng)
        let plan = Plan.make(heights: heights, spacing: 10, maxHeight: maxH, maxColumns: maxC)
        if plan.columns.flatMap({ Array($0) }) != Array(0..<n) || plan.columns.contains(where: \.isEmpty) && n > 0 {
            mismatches.append("顺序 \(heights) \(plan.columns)")
            continue
        }
        func colH(_ r: Range<Int>) -> CGFloat { heights[r].reduce(0, +) + 10 * CGFloat(r.count - 1) }
        var bestByCount: [Int: CGFloat] = [:]
        func walk(_ start: Int, _ cols: Int, _ tallest: CGFloat) {
            if start == n { bestByCount[cols] = min(bestByCount[cols] ?? .infinity, tallest); return }
            guard cols < maxC else { return }
            for end in (start + 1)...n { walk(end, cols + 1, max(tallest, colH(start..<end))) }
        }
        walk(0, 0, 0)
        let expectedCount = (1...maxC).first { (bestByCount[$0] ?? .infinity) <= maxH + 0.5 }
            ?? (1...maxC).min { (bestByCount[$0] ?? .infinity, $0) < (bestByCount[$1] ?? .infinity, $1) }!
        if plan.columns.count != expectedCount || abs(plan.tallest - bestByCount[expectedCount]!) > 0.5 {
            mismatches.append("\(heights) maxH \(maxH) maxC \(maxC): \(plan.columns.count) 列 \(plan.tallest),穷举 \(expectedCount) 列 \(bestByCount[expectedCount]!)")
        }
    }
    expectEqual(mismatches.prefix(3).joined(separator: "; "), "", "分列: 随机对拍,顺序不乱、列数最少、最高那列最矮")

    // MARK: 接线

    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lyrimuse")
    func code(_ path: String) -> String {
        guard let text = try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) else { return "" }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
    }
    let design = code("Settings/SettingsDesignSystem.swift")
    let stack = sourceBody("struct SettingsRowGroupStack<Content: View>: View", in: design)
    expectEqual(sourceHas(stack, "if let budget { SettingsPopoverColumns(budget: budget, spacing: spacing, content: content) }"), true,
                "分列接线: 编辑台浮层里的 SettingsRowGroupStack 走分列布局")
    expectEqual(sourceHas(design, ".environment(\\.settingsPopoverColumnBudget, nil)"), true,
                "分列接线: 分过一次就对里面清掉预算,嵌套的组不再分列")
    expectEqual(sourceHas(design, "PopoverColumnPlan.make(heights: heights, spacing: spacing, maxHeight: maxHeight, maxColumns: maxColumns)"), true,
                "分列接线: 布局按 Core 的切法排")
    let shell = sourceBody("struct SettingsPopoverShell<Content: View>: View", in: design)
    expectEqual(sourceHas(shell, ".frame(width: max(width, contentWidth))"), true, "分列接线: 外壳按分列后的总宽撑开浮层")
    expectEqual(sourceHas(shell, ".environment(\\.settingsPopoverColumnBudget, columnBudget)"), true, "分列接线: 外壳把预算发给内容")
    expectEqual(sourceHas(shell, "guard let hostMaxWidth else { return nil }"), true,
                "分列接线: 宿主没给最大宽(侧边弹的浮层)就不分列")

    let hosts: [(String, String)] = [
        ("UI/OverlayEditorStage.swift", "悬浮歌词"), ("UI/NotchEditorStage.swift", "灵动岛"), ("UI/MenuBarEditorStage.swift", "菜单栏"),
        ("UI/TouchBarSettingsRows.swift", "触控栏"), ("SettingsView.swift", "歌词窗口"),
    ]
    for (path, name) in hosts {
        let src = code(path)
        expectEqual(sourceCount(src, ".environment(\\.settingsPopoverMaxWidth,"), 1,
                    "分列接线: \(name)编辑台工具栏那一处浮层给最大宽(只此一处,从预览上点开的侧边浮层不给)")
        expectEqual(sourceHas(src, "popoverMaxWidth()"), true, "分列接线: \(name)点开那一刻按浮层所在屏幕现量最大宽")
    }
    expectEqual(sourceHas(code("UI/OverlayEditorStage.swift"), "return screen.visibleFrame.width - 2 * Self.screenMargin"), true,
                "分列接线: 最大宽按浮层所在屏幕的可用区算,不出屏")

    // 单框拆成几框:同一件事的行留在同一框(左耳「显示内容」和它的说明)。
    let notchRows = code("UI/NotchSettingsRows.swift")
    let earModule = sourceBody("@ViewBuilder private var moduleRows: some View", in: notchRows)
    expectEqual(sourceHas(earModule, "SettingsNote { Text(note) }"), true, "拆框: 左耳「显示内容」和它下面的说明同一框")
    expectEqual(sourceHas(notchRows, "SettingsRowGroup { equalizerRow } SettingsRowGroup { VStack(spacing: 0) { moduleRows } }"), true,
                "拆框: 左右耳浮层里音浪、显示内容各一框")
    expectEqual(sourceHas(notchRows, "SettingsRowGroup { VStack(spacing: 0) { backgroundRows } } SettingsRowGroup { VStack(spacing: 0) { cornerRows } } SettingsRowGroup { progressLineRow }"), true,
                "拆框: 灵动岛风格浮层里背景、圆角、进度线各一框")
    let settingsView = code("SettingsView.swift")
    expectEqual(sourceHas(settingsView, "SettingsRowGroup { VStack(spacing: 0) { lookRows(reach) } }\n SettingsRowGroup { VStack(spacing: 0) { secondaryRows(reach) } }"), true, "拆框: 灵动岛歌词行浮层把大框拆开")
    expectEqual(sourceCount(settingsView, "SettingsRowGroup { VStack(spacing: 0) { familyRows } } SettingsRowGroup { sizeRow }"), 1,
                "拆框: 灵动岛字体浮层里字号单独一框")
    expectEqual(sourceHas(code("UI/OverlayStyleSettingsRows.swift"), "SettingsRowGroup { VStack(spacing: 0) { familyRows } } SettingsRowGroup { sizeRow }"), true,
                "拆框: 悬浮歌词字体浮层里字号单独一框")
    expectEqual(sourceHas(code("UI/MenuBarEditorStage.swift"), "SettingsRowGroup { MenuBarFontSizeRow() }"), true,
                "拆框: 菜单栏字体浮层里字号单独一框")
}
