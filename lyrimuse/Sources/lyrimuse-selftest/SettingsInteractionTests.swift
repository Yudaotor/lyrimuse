import AppKit
import LyrimuseCore
import Foundation

// 设置页交互的纯逻辑:「顺序优先」歌词源列表的把手拖拽排序(滞回 / 让位 / 写回)。
// 由 main.swift 的注册表按组调用;往这一组加断言就写进下面这个函数体里。

private typealias C = NotificationChannel
private typealias F = CustomFontFile
private typealias G = ChipFlowGeometry
private typealias LB = ListenBrainzSubmitStatus
private typealias M = ConfigExportMetadata
private typealias MC = MediaControlClient
private typealias N = NotificationPlatformRegion
private typealias PT = DigestPushTime
private typealias Retired = RetiredLyricsSources
private typealias TPL = DigestTemplate
private typealias W = SettingsSidebarWidth

private typealias StringNavigationHistory = NavigationHistory<String>

private struct Loc: Hashable {
    let panel: String
    let section: String?
}

@MainActor
func runSettingsInteractionTests() {
    runPermissionGuideContracts()
    runSettingsWindowResizeContracts()
    runClosedWindowContentContracts()
    runListenBrainzLinkChecks()
    // ---- EditorToolbarWidths:编辑台工具栏一行按内容分宽(04 章决策 80) ----
    do {
        func fill(_ ideals: [CGFloat], _ floors: [CGFloat], _ room: CGFloat) -> [CGFloat] {
            EditorToolbarWidths.fill(ideals: ideals, floors: floors, room: room).map { ($0 * 100).rounded() / 100 }
        }
        expectEqual(fill([50, 60], [40, 40], 200), [95, 105], "工具栏分宽: 放得下时富余均分给每一颗,整行撑满")
        expectEqual(fill([50, 60], [40, 40], 110), [50, 60], "工具栏分宽: 刚好放下就各拿理想宽度")
        expectEqual(fill([50, 100, 120], [40, 50, 50], 230), [50, 90, 90], "工具栏分宽: 短的拿满,亏空摊给最长的几颗")
        expectEqual(fill([50, 150, 150], [40, 120, 60], 250), [50, 120, 80], "工具栏分宽: 压到底线就不再压,剩下的亏空给别的")
        expectEqual(fill([100, 100], [80, 120], 90), [40, 50], "工具栏分宽: 底线都放不下按底线比例缩(底线超过理想宽度按理想宽度算)")
        expectEqual(fill([100, 60], [80], 150), [90, 60], "工具栏分宽: 没给底线的那颗不压")
        expectEqual(fill([100, 60], [0, 0], -5), [0, 0], "工具栏分宽: 没有空间时都是 0")
    }
    // ---- EditorToolbarSummary:工具栏摘要放不下时按整段取舍(04 章决策 87) ----
    do {
        expectEqual(EditorToolbarSummary.candidates("Tự động"), ["Tự động"], "工具栏摘要: 只有一个值就只有整句一档")
        expectEqual(EditorToolbarSummary.candidates("Theo ảnh bìa · Trong suốt"), ["Theo ảnh bìa · Trong suốt", "Theo ảnh bìa…"],
                    "工具栏摘要: 两个值时第二档只留第一个值加省略号")
        expectEqual(EditorToolbarSummary.candidates("A · B · C"), ["A · B · C", "A · B…", "A…"], "工具栏摘要: 由长到短逐个少掉末尾的值")
        expectEqual(EditorToolbarSummary.candidates(""), [""], "工具栏摘要: 空串照原样")
        expectEqual(EditorToolbarSummary.parts("PingFang SC 较粗 31pt"), ["PingFang SC 较粗 31pt"], "工具栏摘要: 空格不算分段")
    }
    // ---- EditorToolbarSummaryHold:浮层开着时工具栏摘要量宽停住,这一行不重排、浮层不挪(04 章决策 101、119) ----
    do {
        let before = ["默认", "较粗 30pt", "跟随封面 · 透明"]
        let dragged = ["默认", "较粗 30pt", "跟随封面 · 透明 · 95%"]
        func xs(_ summaries: [String]) -> [CGFloat] {
            let font = NSFont.systemFont(ofSize: 12)
            let ideals = summaries.map { 60 + ($0 as NSString).size(withAttributes: [.font: font]).width.rounded(.up) }
            let widths = EditorToolbarWidths.fill(ideals: ideals, floors: ideals, room: 480)
            return widths.indices.map { i in widths[..<i].reduce(0, +) + CGFloat(i) * 8 }
        }
        expectEqual(xs(before) == xs(dragged), false, "工具栏摘要停住: 前提——摘要多出一截时整行重新分宽,按钮挪位")
        var holds = before.map { _ in EditorToolbarSummaryHold() }
        for i in holds.indices { holds[i].update(holding: false, live: before[i]) }
        expectEqual(holds.indices.map { holds[$0].measured(live: before[$0]) }, before, "工具栏摘要停住: 浮层关着时按现值量宽")
        for i in holds.indices { holds[i].update(holding: true, live: before[i]) }
        let measuredWhileOpen = holds.indices.map { holds[$0].measured(live: dragged[$0]) }
        expectEqual(measuredWhileOpen, before, "工具栏摘要停住: 浮层开着时设置变了,量宽仍按打开那一刻的摘要")
        expectEqual(xs(measuredWhileOpen), xs(before), "工具栏摘要停住: 浮层开着时各按钮的 x 不变")
        for i in holds.indices { holds[i].update(holding: false, live: dragged[i]) }
        expectEqual(holds.indices.map { holds[$0].measured(live: dragged[$0]) }, dragged, "工具栏摘要停住: 浮层关掉后按现值量宽")
        holds[2].update(holding: true, live: dragged[2])
        expectEqual(holds[2].measured(live: "跟随封面 · 透明 · 20%"), dragged[2], "工具栏摘要停住: 再打开时停在新的那一句")
    }
    do {
        func snap(_ widths: [CGFloat], _ steps: [[CGFloat]]) -> [CGFloat] {
            EditorToolbarWidths.snap(widths, steps: steps).map { ($0 * 100).rounded() / 100 }
        }
        expectEqual(snap([90, 90, 90], [[120, 60], [120, 60], [120, 60]]), [130, 70, 70],
                    "工具栏落档: 三颗都画不全时,省下的宽度先补满一颗,剩下的均分")
        expectEqual(snap([100, 100], [[150, 110, 70], [105, 70]]), [82.5, 117.5],
                    "工具栏落档: 露出摘要的颗数一样时,整句的颗数多的那种优先")
        expectEqual(snap([100, 100], [[140, 60], [90, 60]]), [140, 60],
                    "工具栏落档: 同样只能露出一颗时,挑用满宽度的那颗(不是升档花得最少的那颗)")
        expectEqual(snap([110, 110], [[150, 110, 60], [150, 110, 60]]), [110, 110],
                    "工具栏落档: 先让露出摘要的颗数最多,宁可两颗都只露前半截,不让一颗整句、一颗藏掉")
        expectEqual(snap([100, 100, 100], [[150, 110, 60], [150, 120, 60], [130, 60]]), [110, 60, 130],
                    "工具栏落档: 三颗只能露两颗时,挑整句多的那种")
        expectEqual(snap([80, 80], [[], [100, 50]]), [95, 65], "工具栏落档: 不分档的那颗宽度照旧,只分到均分的余量")
        expectEqual(snap([120, 60], [[120, 60], [60, 40]]), [120, 60], "工具栏落档: 刚好落在档上就不动")
        expectEqual(snap([30, 30], [[120, 60], [120, 60]]), [30, 30], "工具栏落档: 比最窄一档还窄照旧")
        expectEqual(snap([100.3], [[100, 60]]), [100.3], "工具栏落档: 差不到半 pt 当作已在档上")
    }
    // ---- RelayPushStatus:网页推送健康度(样例与引擎 relaystatus_test.go 共用) ----
    do {
        let start: Int64 = 1_800_000_000
        let soon = Date(timeIntervalSince1970: TimeInterval(start) + 60)
        let late = Date(timeIntervalSince1970: TimeInterval(start) + RelayPushStatus.transientGrace)
        func info(_ kind: String, _ status: Int? = nil) -> RelayPushStatus.Info {
            RelayPushStatus.Info(schema: RelayPushStatus.currentSchema, kind: kind, status: status, since: start)
        }
        expectEqual(RelayPushStatus.verdict(nil, now: soon), .ok, "网页推送状态: 没有状态文件就是正常")
        expectEqual(RelayPushStatus.verdict(info("auth", 401), now: soon), .misconfigured(.token), "网页推送状态: 令牌被拒立刻报红")
        expectEqual(RelayPushStatus.verdict(info("not_found", 404), now: soon), .misconfigured(.address), "网页推送状态: 地址不对立刻报红")
        expectEqual(RelayPushStatus.verdict(info("rejected", 413), now: soon), .misconfigured(.rejected(413)), "网页推送状态: 其它被拒带上状态码")
        expectEqual(RelayPushStatus.verdict(info("network"), now: soon), .ok, "网页推送状态: 刚连不上先不报(引擎自己退避重试)")
        expectEqual(RelayPushStatus.verdict(info("server", 503), now: late.addingTimeInterval(-1)), .ok, "网页推送状态: 中继出错不到 10 分钟不报")
        expectEqual(RelayPushStatus.verdict(info("server", 503), now: late), .unreachable(.server(503)), "网页推送状态: 中继一直出错报橙")
        expectEqual(RelayPushStatus.verdict(info("network"), now: late), .unreachable(.network), "网页推送状态: 一直连不上报橙")
        let quotaUntil: Int64 = start + 8 * 3600
        let quota = RelayPushStatus.Info(schema: RelayPushStatus.currentSchema, kind: "quota", status: 503, since: start, until: quotaUntil)
        let resumeAt = Date(timeIntervalSince1970: TimeInterval(quotaUntil))
        expectEqual(RelayPushStatus.verdict(quota, now: soon), .unreachable(.quota(until: resumeAt)), "网页推送状态: 额度用完一出现就报橙,带上恢复时刻")
        expectEqual(RelayPushStatus.verdict(quota, now: resumeAt), .ok, "网页推送状态: 到了恢复时刻不再报额度用完")
        expectEqual(RelayPushStatus.verdict(RelayPushStatus.Info(schema: RelayPushStatus.currentSchema, kind: "quota", status: 503, since: start), now: late),
                    .unreachable(.network), "网页推送状态: 额度用完却没带恢复时刻,按暂时出错的老规矩")
        expectEqual(RelayPushStatus.parse(Data(#"{"schema":2,"kind":"auth","status":401,"since":1}"#.utf8)) == nil, true,
                    "网页推送状态: 版本不认识当作没有")
        let samples = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("shared/testdata/relay-status")
        func sample(_ name: String) -> RelayPushStatus.Info? {
            (try? Data(contentsOf: samples.appendingPathComponent(name))).flatMap(RelayPushStatus.parse)
        }
        expectEqual(sample("auth.json"), info("auth", 401), "网页推送状态: 读得懂共用样例(令牌被拒)")
        expectEqual(sample("network.json"), info("network"), "网页推送状态: 读得懂共用样例(连不上,没有状态码)")
        expectEqual(sample("quota.json"), RelayPushStatus.Info(schema: RelayPushStatus.currentSchema, kind: "quota", status: 503, since: start, until: start + 8 * 3600),
                    "网页推送状态: 读得懂共用样例(额度用完,带恢复时刻)")
        // 媒体信息通道坏了时谁受影响:只勾了通道坏了也读得到的那几家才不弹通知。
        expectEqual(MC.channelOutageAffects(selected: [.appleMusic]), false, "媒体通道: 只勾 Apple Music 不受影响")
        expectEqual(MC.channelOutageAffects(selected: [.appleMusic, .spotify, .kaset]), false, "媒体通道: 只勾有替代路径的几家不受影响")
        expectEqual(MC.channelOutageAffects(selected: [.auto]), true, "媒体通道: 自动识别算受影响")
        expectEqual(MC.channelOutageAffects(selected: [.appleMusic, .qqMusic]), true, "媒体通道: 勾了没有替代路径的就受影响")
        // ListenBrainz 令牌被拒的状态文件,同一套做法(引擎 lbstatus.go)。
        let lbSample = (try? Data(contentsOf: samples.deletingLastPathComponent().appendingPathComponent("lb-status/auth.json"))).flatMap(LB.parse)
        expectEqual(lbSample, LB.Info(schema: 1, kind: "auth", status: 401, since: 1_800_000_000), "ListenBrainz 令牌状态: 读得懂共用样例")
        expectEqual(LB.parse(Data(#"{"schema":2,"kind":"auth","status":401,"since":1}"#.utf8)) == nil, true,
                    "ListenBrainz 令牌状态: 版本不认识当作没有")
        expectEqual(LB.parse(Data(#"{"schema":1,"kind":"other","status":500,"since":1}"#.utf8)) == nil, true,
                    "ListenBrainz 令牌状态: 不是令牌被拒当作没有")
    }

    // ---- ReorderDrag----
    //
    // 数值都按真实的设置行来:行高约 35 + 分隔线 1 = 槛距 36;五行的静止中线 17.5 / 53.5 / 89.5 / 125.5 / 161.5。
    do {
        print("\n== 顺序优先列表拖拽排序 ==")
        let mids: [CGFloat] = (0..<5).map { 17.5 + 36 * CGFloat($0) }

        // 滞回:被拖第 1 行(中线 53.5)往下,越过第 2 行中线 89.5 还不换位,再多 6 才换;换位后往回抖 6 以内不退。
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 1, current: 1, draggedMidY: 53.5), 1, "滞回: 没动 → 原位")
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 1, current: 1, draggedMidY: 89.5 + 5.9), 1, "滞回: 越过邻行中线 5.9pt 还不换位")
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 1, current: 1, draggedMidY: 89.5 + 6.1), 2, "滞回: 越过邻行中线 6.1pt 换位")
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 1, current: 2, draggedMidY: 89.5 - 5.9), 2, "滞回: 换位后回抖 5.9pt 不退回(死区 2h)")
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 1, current: 2, draggedMidY: 89.5 - 6.1), 1, "滞回: 回抖超过 6pt 才退回")
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 3, current: 3, draggedMidY: 89.5 - 5.9), 3, "滞回: 往上越过 5.9pt 不换")
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 3, current: 3, draggedMidY: 89.5 - 6.1), 2, "滞回: 往上越过 6.1pt 换位")
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 1, current: 1, draggedMidY: 500), 4, "滞回: 一帧连越多行到末位并夹住")
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 3, current: 3, draggedMidY: -100), 0, "滞回: 往上连越到首位并夹住")
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 1, current: 1, draggedMidY: 89.5 + 0.1, hysteresis: 0), 2, "滞回: h=0 退化成过中线即换")
        expectEqual(ReorderDrag.targetIndex(rowMidYs: [10], source: 0, current: 0, draggedMidY: 999), 0, "滞回: 单行列表原地")
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 9, current: 1, draggedMidY: 999), 1, "滞回: source 越界 → 保持 current")
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 1, current: 42, draggedMidY: 53.5), 1, "滞回: current 越界先夹进范围再按位置判(没动就回原位)")
        // 单向推进:一帧里只朝一个方向走。从 0 甩到底再在同一帧里不可能又退回。
        var t = 0
        for y in stride(from: 17.5, through: 200, by: 7) { t = ReorderDrag.targetIndex(rowMidYs: mids, source: 0, current: t, draggedMidY: CGFloat(y)) }
        expectEqual(t, 4, "滞回: 逐帧往下推进到底")
        var back = t
        for y in stride(from: 200, through: 0, by: -7) { back = ReorderDrag.targetIndex(rowMidYs: mids, source: 0, current: back, draggedMidY: CGFloat(y)) }
        expectEqual(back, 0, "滞回: 逐帧往上推进回顶")

        // 让位:被拖第 1 行去了 3,第 2、3 行各往上补一格(挪到上一行原中线,含分隔线),其余不动。
        expectEqual(ReorderDrag.displacement(row: 2, source: 1, target: 3, rowMidYs: mids), CGFloat(-36), "让位: 被越过的行往上挪一个槛距(含分隔线)")
        expectEqual(ReorderDrag.displacement(row: 3, source: 1, target: 3, rowMidYs: mids), CGFloat(-36), "让位: 目标位那行也往上")
        expectEqual(ReorderDrag.displacement(row: 4, source: 1, target: 3, rowMidYs: mids), CGFloat(0), "让位: 目标位之后的行不动")
        expectEqual(ReorderDrag.displacement(row: 0, source: 1, target: 3, rowMidYs: mids), CGFloat(0), "让位: 被拖行之前的行不动")
        expectEqual(ReorderDrag.displacement(row: 1, source: 1, target: 3, rowMidYs: mids), CGFloat(0), "让位: 被拖行自己不归这里管")
        expectEqual(ReorderDrag.displacement(row: 2, source: 3, target: 1, rowMidYs: mids), CGFloat(36), "让位: 往上拖时中间行往下挪")
        expectEqual(ReorderDrag.displacement(row: 1, source: 3, target: 1, rowMidYs: mids), CGFloat(36), "让位: 往上拖到的目标位那行往下")
        expectEqual(ReorderDrag.displacement(row: 2, source: 2, target: 2, rowMidYs: mids), CGFloat(0), "让位: 没换位一律 0")
        expectEqual(ReorderDrag.displacement(row: 7, source: 2, target: 4, rowMidYs: mids), CGFloat(0), "让位: 行下标越界 → 0")
        let uneven: [CGFloat] = [10, 50, 70]
        expectEqual(ReorderDrag.displacement(row: 1, source: 0, target: 2, rowMidYs: uneven), CGFloat(-40), "让位: 非均匀槛距按真实中线差(第一格)")
        expectEqual(ReorderDrag.displacement(row: 2, source: 0, target: 2, rowMidYs: uneven), CGFloat(-20), "让位: 非均匀槛距按真实中线差(第二格)")
        // 按被拖行跨度让位(翻译来源列表:一行下面挂着密钥区、下载入口,各段高矮不一)。
        expectEqual([2, 3, 4, 0, 1].map { ReorderDrag.displacement(row: $0, source: 1, target: 3, sourceSpan: 120) },
                    [-120, -120, 0, 0, 0], "让位(跨度): 往下拖,越过的各段往上挪被拖那段的高度,其余不动")
        expectEqual([1, 2, 3, 0].map { ReorderDrag.displacement(row: $0, source: 3, target: 1, sourceSpan: 36) },
                    [36, 36, 0, 0], "让位(跨度): 往上拖,越过的各段往下挪")
        expectEqual(ReorderDrag.displacement(row: 2, source: 2, target: 2, sourceSpan: 36), CGFloat(0), "让位(跨度): 没换位一律 0")
        expectEqual((0..<5).map { ReorderDrag.displacement(row: $0, source: 1, target: 3, sourceSpan: mids[2] - mids[1]) },
                    (0..<5).map { ReorderDrag.displacement(row: $0, source: 1, target: 3, rowMidYs: mids) },
                    "让位(跨度): 行高一样时跟按中线差挪的结果相同")

        // 夹住 + 滞回叠加(漏测的表现是「拖不到第一个前面」):位移夹在首尾中线之间后,
        // 首 / 末位必须仍然到得了。
        let toTop = ReorderDrag.clampedTranslation(-1000, source: 3, rowMidYs: mids)
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 3, current: 3, draggedMidY: mids[3] + toTop), 0,
                    "首尾: 夹到顶之后要落到首位(原来差 6pt 永远到不了)")
        let toBottom = ReorderDrag.clampedTranslation(1000, source: 1, rowMidYs: mids)
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 1, current: 1, draggedMidY: mids[1] + toBottom), 4,
                    "首尾: 夹到底之后要落到末位")
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 3, current: 3, draggedMidY: mids[0] + 0.3), 0, "首尾: 边界半点容差内算到顶")
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 3, current: 3, draggedMidY: mids[0] + 1), 1, "首尾: 离顶 1pt 仍按滞回算(越过了第 2、1 行到第 1 位,还没到首位)")
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 3, current: 0, draggedMidY: mids[0] + 1), 0, "首尾: 到过顶之后回抖 1pt 留在首位(死区)")
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 0, current: 0, draggedMidY: mids[0]), 0, "首尾: 首行静止在原位")
        expectEqual(ReorderDrag.targetIndex(rowMidYs: mids, source: 4, current: 4, draggedMidY: mids[4]), 4, "首尾: 末行静止在原位")
        // 逐帧从第 4 行拖到顶(每帧位移都先夹住):最终必须是 0。
        var top = 3
        for raw in stride(from: 0.0, through: -300, by: -5) {
            let tr = ReorderDrag.clampedTranslation(CGFloat(raw), source: 3, rowMidYs: mids)
            top = ReorderDrag.targetIndex(rowMidYs: mids, source: 3, current: top, draggedMidY: mids[3] + tr)
        }
        expectEqual(top, 0, "首尾: 逐帧夹住 + 滞回一路拖到顶必须落到首位")

        // 夹住:被拖行不出列表首尾。
        expectEqual(ReorderDrag.clampedTranslation(-1000, source: 2, rowMidYs: mids), mids[0] - mids[2], "夹住: 不出列表顶")
        expectEqual(ReorderDrag.clampedTranslation(1000, source: 2, rowMidYs: mids), mids[4] - mids[2], "夹住: 不出列表底")
        expectEqual(ReorderDrag.clampedTranslation(10, source: 2, rowMidYs: mids), CGFloat(10), "夹住: 范围内原样")
        expectEqual(ReorderDrag.clampedTranslation(10, source: 9, rowMidYs: mids), CGFloat(10), "夹住: source 越界原样返回")

        // 写回完整排列:x / y 是禁用源,槽位不动;可见顺序正是拖出来的顺序。
        let order = ["A", "x", "B", "C", "y", "D"]
        let enabled: Set<String> = ["A", "B", "C", "D"]
        let vis: (String) -> Bool = { enabled.contains($0) }
        expectEqual(ReorderDrag.moved(order, isVisible: vis, from: 3, to: 0), ["D", "x", "A", "B", "y", "C"], "写回: D 拖到首位,x/y 槽位不动")
        expectEqual(ReorderDrag.moved(order, isVisible: vis, from: 0, to: 3), ["B", "x", "C", "D", "y", "A"], "写回: A 拖到末位")
        expectEqual(ReorderDrag.moved(order, isVisible: vis, from: 1, to: 2), ["A", "x", "C", "B", "y", "D"], "写回: 相邻一步 = 箭头 swap 的结果")
        expectEqual(ReorderDrag.moved(order, isVisible: vis, from: 2, to: 2), order, "写回: 原地不动原样返回")
        expectEqual(ReorderDrag.moved(order, isVisible: vis, from: 7, to: 0), order, "写回: from 越界原样返回")
        expectEqual(ReorderDrag.moved(order, isVisible: vis, from: 0, to: 4), order, "写回: to 越界(可见只有 4 个)原样返回")
        expectEqual(ReorderDrag.moved(order, isVisible: vis, from: 3, to: 0).filter(vis), ["D", "A", "B", "C"], "写回: 可见顺序正是拖出来的顺序")
        expectEqual(Set(ReorderDrag.moved(order, isVisible: vis, from: 3, to: 0)), Set(order), "写回: 不丢不多")
        expectEqual(ReorderDrag.moved([1, 2, 3, 4], isVisible: { _ in true }, from: 3, to: 1), [1, 4, 2, 3], "写回: 全部可见 = 普通 move")
        var stepwise = order
        for (f, to) in [(3, 2), (2, 1), (1, 0)] { stepwise = ReorderDrag.moved(stepwise, isVisible: vis, from: f, to: to) }
        expectEqual(stepwise, ReorderDrag.moved(order, isVisible: vis, from: 3, to: 0), "写回: 三次相邻 swap 与一次拖拽结果一致(箭头与把手不打架)")
    }

    // ---- ProportionBar(「歌词 → 管理」歌词库统计的分段比例条)----
    //
    // 数据用本机真实分布:3,325 / 232 / 9 / 38 / 65(逐字 / 逐行 / 纯文本 / 纯音乐 / 暂无),可用宽 540、缝 1.5、下限 3。
    // 这个算法改错了完全不报错 —— 只是某一段消失或整条长出几 pt 被裁掉尾巴,肉眼未必看得出,所以钉在这里。
    do {
        print("\n== 比例条分段宽度 ==")
        let real = [3325, 232, 9, 38, 65]
        let w = ProportionBar.widths(values: real, available: 540, gap: 1.5, minWidth: 3)
        expectEqual(w.count, 5, "比例条: 一段一个宽度")
        expectEqual(abs(w.reduce(0, +) + 1.5 * 4 - 540) < 0.001, true, "比例条: 各段 + 缝隙恒等于可用宽度(不溢出不留尾)")
        expectEqual(w.allSatisfy { $0 >= 3 - 0.001 }, true, "比例条: 非零段不小于下限")
        expectEqual(w[2], 3, "比例条: 9/3669 ≈ 1.3pt 被抬到下限 3pt")
        expectEqual(w[0] < 540 * 3325 / 3669, true, "比例条: 抬下限多占的宽度从最宽的一段扣")
        expectEqual(w[1] > w[4] && w[4] > w[3] && w[3] > w[2], true, "比例条: 没碰下限的段仍按比例排序")

        expectEqual(ProportionBar.widths(values: [], available: 540, gap: 1.5, minWidth: 3), [], "比例条: 空输入空输出")
        expectEqual(ProportionBar.widths(values: [0, 0], available: 540, gap: 1.5, minWidth: 3), [0, 0], "比例条: 全 0 不画(不抬下限)")
        expectEqual(ProportionBar.widths(values: [7], available: 540, gap: 1.5, minWidth: 3), [540], "比例条: 单段铺满,没有缝")
        expectEqual(ProportionBar.widths(values: [1, 1], available: 0, gap: 1.5, minWidth: 3), [0, 0], "比例条: 可用宽 0(首帧还没量到)全 0,不报 nan")
        // 段数多到"每段给下限"都装不下:下限退化成均分,不硬撑到溢出。
        let crowded = ProportionBar.widths(values: Array(repeating: 1, count: 100), available: 100, gap: 0, minWidth: 3)
        expectEqual(abs(crowded.reduce(0, +) - 100) < 0.001, true, "比例条: 段数太多时总宽仍等于可用宽度")
        expectEqual(crowded.allSatisfy { abs($0 - 1) < 0.001 }, true, "比例条: 段数太多时退化成均分")
        // 最宽的一段扣到下限还不够时继续扣次宽的:三个小段各抬到 12(亏空 33),40 那段最多只能让 28、
        // 剩下 5 从 30 那段扣 → [12, 25, 12, 12, 12]。
        let cascade = ProportionBar.widths(values: [40, 30, 1, 1, 1], available: 73, gap: 0, minWidth: 12)
        expectEqual(cascade.map { ($0 * 1000).rounded() / 1000 }, [12, 25, 12, 12, 12], "比例条: 亏空跨段扣回")
        expectEqual(abs(cascade.reduce(0, +) - 73) < 0.001, true, "比例条: 亏空跨段扣回后总宽仍守恒")
    }

    // ---- 芯片换行(ChipFlowGeometry)----
    // Last.fm 卡「Scrobble 的播放器」那一排:内置播放器 + 信任列表里的浏览器摆同一排,个数由用户决定。
    // 真机尺寸:芯片 22pt 图标 + 左右各 3pt 内衬 = 28,间距 6,尾部槽位上限 320(见 PlayerChipMetrics)。
    do {
        let chip: CGFloat = 28, gap: CGFloat = 6, limit: CGFloat = 320
        func widths(_ n: Int) -> [CGFloat] { Array(repeating: chip, count: n) }

        // 用户当天的真实候选:五个内置 + Safari / Chrome / Edge / Arc = 9 枚,必须仍是一行
        // (9×28 + 8×6 = 300 ≤ 320)—— 这正是"把四行开关收拢成一排"要保住的东西。
        let nine = G.rows(widths: widths(9), spacing: gap, limit: limit)
        expectEqual(nine.count, 1, "芯片换行: 9 枚(5 内置 + 4 浏览器)仍排成一行")
        expectEqual(nine.first?.width, 300, "芯片换行: 9 枚一行宽 300pt")
        expectEqual(G.size(rows: nine, rowHeight: chip, spacing: gap), CGSize(width: 300, height: 28),
                    "芯片换行: 一行时整块就是芯片高,行高不涨")

        // 第 10 枚开始换行:上限 320 装不下 10×28+9×6=334。
        let ten = G.rows(widths: widths(10), spacing: gap, limit: limit)
        expectEqual(ten.count, 2, "芯片换行: 第 10 枚换到第二行")
        expectEqual(ten.map(\.indices.count), [9, 1], "芯片换行: 换行按顺序装箱,前一行装满才换")
        expectEqual(G.size(rows: ten, rowHeight: chip, spacing: gap).height, 62, "芯片换行: 两行 = 28×2 + 6")

        // 边界:恰好装满不换行。
        expectEqual(G.rows(widths: [100, 100, 100], spacing: 10, limit: 320).count, 1, "芯片换行: 恰好装满(320)不换行")
        expectEqual(G.rows(widths: [100, 100, 100], spacing: 10, limit: 319).count, 2, "芯片换行: 差 1pt 就换行")

        // 单枚比上限还宽:独占一行、照画,不丢也不压缩 —— 少画一枚会让用户以为那个播放器不在候选里。
        let oversize = G.rows(widths: [400, 28], spacing: gap, limit: limit)
        expectEqual(oversize.map(\.indices), [[0], [1]], "芯片换行: 超宽的一枚独占一行,后面的照常换行")
        expectEqual(oversize.first?.width, 400, "芯片换行: 超宽的一枚宽度不被压缩")

        // 首帧还没量到宽度(limit ≤ 0)不能炸成每枚一行 —— 那会把行高撑成九倍。
        expectEqual(G.rows(widths: widths(9), spacing: gap, limit: 0).count, 1, "芯片换行: 还没量到宽度时全塞一行")
        expectEqual(G.rows(widths: [], spacing: gap, limit: limit), [], "芯片换行: 没有候选 → 空")
        expectEqual(G.size(rows: [], rowHeight: chip, spacing: gap), .zero, "芯片换行: 没有候选时不占高")

        // 比整行还宽的那一项按整行宽度再问一次(能收窄的换短写法,见 11 章决策 184);问最窄 / 不限 / 首帧时照理想宽度。
        expectEqual(G.narrowedWidth(ideal: 427, available: 264), 264, "芯片换行: 超宽项按整行宽度再问")
        expectEqual(G.narrowedWidth(ideal: 264, available: 264), nil, "芯片换行: 恰好放得下不再问")
        expectEqual(G.narrowedWidth(ideal: 200, available: 264), nil, "芯片换行: 放得下的照理想宽度")
        expectEqual(G.narrowedWidth(ideal: 427, available: nil), nil, "芯片换行: 不限宽时照理想宽度")
        expectEqual(G.narrowedWidth(ideal: 427, available: 0), nil, "芯片换行: 父布局问最窄(0)时照理想宽度")
        expectEqual(G.narrowedWidth(ideal: 427, available: .infinity), nil, "芯片换行: 无穷宽照理想宽度")
        expectEqual(G.narrowedWidth(ideal: 427, available: .greatestFiniteMagnitude), nil, "芯片换行: 最大有限数按不限处理")
        // 左边内容 + 右上角按钮:并排的判据。歌词管理控制行 428pt、按钮 141pt、间距 28 → 内容最多 259。
        expectEqual(G.fitsBeside(content: 259, accessory: 141, spacing: 28, available: 428), true, "按钮并排: 恰好放得下并排")
        expectEqual(G.fitsBeside(content: 259.5, accessory: 141, spacing: 28, available: 428), false, "按钮并排: 差 0.5pt 按钮单占一行")
    }

    // 「歌词来源」卡的排列:中文用户中文源在前,其余国外源在前;组内顺序不变。
    do {
        let all = ["kugou", "netease", "qq", "lrclib", "amll", "lyricfind", "kuwo", "migu", "deezer", "applemusic", "soda"]
        expectEqual(LyricsSourceRegion.displayOrder(all, chineseFirst: true),
                    ["kugou", "netease", "qq", "kuwo", "migu", "soda", "lrclib", "amll", "lyricfind", "deezer", "applemusic"],
                    "来源排列: 中文用户中文源在前,两组内保持原顺序")
        expectEqual(LyricsSourceRegion.displayOrder(all, chineseFirst: false),
                    ["lrclib", "amll", "lyricfind", "deezer", "applemusic", "kugou", "netease", "qq", "kuwo", "migu", "soda"],
                    "来源排列: 其余用户国外源在前")
        expectEqual(LyricsSourceRegion.prefersChineseSources(appLanguageOverride: "en", preferredLanguages: ["zh-Hans-CN"]), false,
                    "来源排列: 设置里明确选了英文界面,按非中文")
        expectEqual(LyricsSourceRegion.prefersChineseSources(appLanguageOverride: "zh-hant", preferredLanguages: ["en-US"]), true,
                    "来源排列: 设置里明确选了中文界面,按中文")
        expectEqual(LyricsSourceRegion.prefersChineseSources(appLanguageOverride: "system", preferredLanguages: ["zh-Hant-TW"]), true,
                    "来源排列: 跟随系统时,繁体中文系统算中文")
        expectEqual(LyricsSourceRegion.prefersChineseSources(appLanguageOverride: nil, preferredLanguages: ["ja-JP"]), false,
                    "来源排列: 跟随系统时,日语系统算非中文")
        expectEqual([LyricsSourceRegion.prefersChineseSources(appLanguageOverride: nil, preferredLanguages: ["yue-Hant-HK"]),
                     LyricsSourceRegion.prefersChineseSources(appLanguageOverride: "system", preferredLanguages: ["yue-Hans-CN"])], [true, true],
                    "歌词来源排列: 系统首选是粤语算中文用户")
        expectEqual(LyricsSourceRegion.prefersChineseSources(appLanguageOverride: nil, preferredLanguages: []), false,
                    "来源排列: 读不到系统语言时按非中文")
    }

    // 界面语言优先:手动选了界面语言按它判,跟随系统才看系统首选语言;只管没改过的默认值和自动排列(14 章决策 344)。
    do {
        expectEqual([LyricsSourceRegion.prefersChineseSources(appLanguageOverride: "ja", preferredLanguages: ["zh-Hans-CN"]),
                     LyricsSourceRegion.prefersChineseSources(appLanguageOverride: "ko", preferredLanguages: ["zh-Hant-TW"])], [false, false],
                    "界面语言优先: 来源排列,界面选了日语 / 韩语、系统是中文,按非中文")
        expectEqual([LyricsSourceRegion.prefersChineseSources(appLanguageOverride: "system", preferredLanguages: ["zh-Hans-CN"]),
                     LyricsSourceRegion.prefersChineseSources(appLanguageOverride: "xx", preferredLanguages: ["zh-Hans-CN"])], [true, true],
                    "界面语言优先: 来源排列,跟随系统(或存的不是现有语言包)+ 系统中文,按中文")
        expectEqual([UserLanguagePreference.readsChinese(appLanguageOverride: "ja", preferredLanguages: ["zh-Hans-CN"]),
                     UserLanguagePreference.readsChinese(appLanguageOverride: "en", preferredLanguages: ["en-US", "zh-Hans-CN"])], [false, false],
                    "界面语言优先: 显示译文默认值,界面选了日语 / 英文、系统有中文,按不读中文")
        expectEqual([UserLanguagePreference.readsChinese(appLanguageOverride: "system", preferredLanguages: ["zh-Hans-CN"]),
                     UserLanguagePreference.readsChinese(appLanguageOverride: nil, preferredLanguages: ["en-US", "zh-Hans-CN"]),
                     UserLanguagePreference.readsChinese(appLanguageOverride: "zh-hant", preferredLanguages: ["en-US"])], [true, true, true],
                    "界面语言优先: 显示译文默认值,跟随系统看整个首选语言列表、界面选了中文按读中文")
        expectEqual(UserLanguagePreference.readsChinese(appLanguageOverride: nil, preferredLanguages: ["en-US", "ja-JP"]), false,
                    "界面语言优先: 显示译文默认值,跟随系统、列表里没中文,按不读中文")
        expectEqual([UserLanguagePreference.prefersSimplifiedChinese(appLanguageOverride: "ja", preferredLanguages: ["zh-Hans-CN"]),
                     UserLanguagePreference.prefersSimplifiedChinese(appLanguageOverride: "zh-hant", preferredLanguages: ["zh-Hans-CN"]),
                     UserLanguagePreference.prefersSimplifiedChinese(appLanguageOverride: "zh-hans", preferredLanguages: ["en-US"])], [false, false, true],
                    "界面语言优先: 播放器排序,界面选了日语 / 繁体按非简体,选了简体按简体")
        expectEqual([UserLanguagePreference.prefersSimplifiedChinese(appLanguageOverride: "system", preferredLanguages: ["zh-Hans-CN"]),
                     UserLanguagePreference.prefersSimplifiedChinese(appLanguageOverride: nil, preferredLanguages: ["zh-Hant-TW"]),
                     UserLanguagePreference.prefersSimplifiedChinese(appLanguageOverride: nil, preferredLanguages: [])], [true, false, false],
                    "界面语言优先: 播放器排序,跟随系统看系统第一项的简繁")
        // 第一项没有语言包(阿拉伯语)时界面协商成后面的中文包,排列、播放器排序跟着界面走(同 L10n.current、小牛翻译收起)。
        expectEqual([UserLanguagePreference.uiPack(appLanguageOverride: nil, preferredLanguages: ["ar-SA", "zh-Hans-CN"]),
                     UserLanguagePreference.uiPack(appLanguageOverride: "system", preferredLanguages: ["ar", "zh-Hant-TW"]),
                     UserLanguagePreference.uiPack(appLanguageOverride: "xx", preferredLanguages: ["fa-IR", "he-IL", "zh-Hans"]),
                     UserLanguagePreference.uiPack(appLanguageOverride: "ja", preferredLanguages: ["ar", "zh-Hans"]),
                     UserLanguagePreference.uiPack(appLanguageOverride: nil, preferredLanguages: [])],
                    ["zh-hans", "zh-hant", "zh-hans", "ja", "en"],
                    "界面语言优先: 界面语言包跟随系统时跳过没有语言包的首选语言,手动选了按它,什么都没有是英文")
        expectEqual([LyricsSourceRegion.prefersChineseSources(appLanguageOverride: nil, preferredLanguages: ["ar-SA", "zh-Hans-CN"]),
                     UserLanguagePreference.prefersSimplifiedChinese(appLanguageOverride: nil, preferredLanguages: ["ar-SA", "zh-Hans-CN"]),
                     UserLanguagePreference.prefersSimplifiedChinese(appLanguageOverride: "system", preferredLanguages: ["ar", "zh-Hant-TW"]),
                     LyricsSourceRegion.prefersChineseSources(appLanguageOverride: "system", preferredLanguages: ["ar", "zh-Hant-TW"])],
                    [true, true, false, true],
                    "界面语言优先: 系统首选 [阿拉伯语, 中文] 界面是中文,来源排列按中文、播放器排序按简繁")
        expectEqual([LyricsSourceRegion.prefersChineseSources(appLanguageOverride: nil, preferredLanguages: ["en-US", "zh-Hans-CN"]),
                     UserLanguagePreference.prefersSimplifiedChinese(appLanguageOverride: nil, preferredLanguages: ["en-US", "zh-Hans-CN"]),
                     UserLanguagePreference.readsChinese(appLanguageOverride: nil, preferredLanguages: ["en-US", "zh-Hans-CN"])],
                    [false, false, true],
                    "界面语言优先: 系统首选 [英文, 中文] 界面是英文,排列按非中文;显示译文默认值照旧看整个列表")
        expectEqual(UserLanguagePreference.pinnedLegacyDefault(stored: nil, completedOnboarding: true, migrated: false, legacy: true, current: false), true,
                    "界面语言优先: 老用户没碰过显示译文、新旧默认值不同,补存只看系统的那个值")
        expectEqual([UserLanguagePreference.pinnedLegacyDefault(stored: false, completedOnboarding: true, migrated: false, legacy: true, current: false),
                     UserLanguagePreference.pinnedLegacyDefault(stored: nil, completedOnboarding: false, migrated: false, legacy: true, current: false),
                     UserLanguagePreference.pinnedLegacyDefault(stored: nil, completedOnboarding: true, migrated: true, legacy: true, current: false),
                     UserLanguagePreference.pinnedLegacyDefault(stored: nil, completedOnboarding: true, migrated: false, legacy: true, current: true)],
                    [nil, nil, nil, nil],
                    "界面语言优先: 改过的、新装没走完引导的、补存过的、新旧默认值相同的都不写")
        expectEqual([UserLanguagePreference.legacyReadsChinese(preferredLanguages: ["en-US", "yue-Hant-HK"]), UserLanguagePreference.legacyReadsChinese(preferredLanguages: ["ja"])],
                    [true, false], "界面语言优先: 补存用的旧默认值只看系统首选语言列表里有没有中文")
    }

    // 「歌词 › 语言」的「繁简」卡:系统语言、界面语言、听过中文歌、已开转换,任一成立就出现。
    do {
        func shown(_ reads: Bool, _ ui: String, _ seen: Bool = false, _ v: ChineseVariant = .off) -> Bool {
            ChineseVariant.settingsCardShown(readsChinese: reads, uiLanguage: ui, hasSeenChineseLyrics: seen, current: v)
        }
        expectEqual([shown(false, "en"), shown(false, "ja"), shown(false, "uk")], [false, false, false],
                    "繁简卡: 系统和界面都不是中文、没听过中文歌、没开转换时收起")
        expectEqual([shown(false, "zh-hans"), shown(false, "zh-hant")], [true, true],
                    "繁简卡: 界面是简体或繁体中文时出现,系统语言里没有中文也一样")
        expectEqual([shown(true, "en"), shown(false, "en", true), shown(false, "en", false, .traditional)], [true, true, true],
                    "繁简卡: 系统首选语言有中文、听过中文歌、已经在转换,任一成立都出现")
    }

    // 老设置文件里已下线的源名:读的时候剔掉,其余源名和顺序原样;写回不再带它,但更新的版本加的未知源名照旧保留。
    do {
        let retired = Retired.names.sorted()
        expectEqual(retired.isEmpty, false, "下线源名: 名单不为空")
        let legacy = #"{"lyrics_sources":["kugou","lrclib","\#(retired[0])","netease","futuresource"],"#
            + #""lyrics_source_order":["qq","\#(retired[0])","kugou","player_local","futuresource"]}"#
        let parsed = (try? JSONSerialization.jsonObject(with: Data(legacy.utf8))) as? [String: Any]
        let sources = Retired.dropping(parsed?["lyrics_sources"] as? [String])
        let order = Retired.dropping(parsed?["lyrics_source_order"] as? [String])
        expectEqual(sources, ["kugou", "lrclib", "netease", "futuresource"], "下线源名: 启用列表剔掉它,其余原样(含未知的新源名)")
        expectEqual(order, ["qq", "kugou", "player_local", "futuresource"], "下线源名: 顺序表剔掉它,其余顺序不变")
        expectEqual(Retired.dropping(nil), nil, "下线源名: 文件里没写这个键时仍是 nil(按全部启用 / 默认顺序)")
        expectEqual(Retired.dropping(retired), [], "下线源名: 只剩下线源时是空列表(读设置时按全部启用)")
        let written = try? JSONSerialization.data(withJSONObject: ["lyrics_sources": sources ?? [], "lyrics_source_order": order ?? []],
                                                  options: [.sortedKeys])
        expectEqual(written.map { String(decoding: $0, as: UTF8.self).contains(retired[0]) }, false, "下线源名: 写回的内容里不再有它")

        let settingsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings")
        let store = (try? String(contentsOf: settingsDir.appendingPathComponent("FeatureSettingsStore.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(store, "var lyricsSources: [String]?") && sourceHas(store, "var lyricsSourceOrder: [String]?"), true,
                    "下线源名: 设置文件里的源名按字符串解码,认不得的名字不会让整份设置解码失败")
        expectEqual(sourceHas(store, "let storedSources = RetiredLyricsSources.dropping(f.lyricsSources)")
                    && sourceHas(store, "let storedOrder = RetiredLyricsSources.dropping(f.lyricsSourceOrder)")
                    && sourceHas(store, "(storedOrder ?? []).compactMap(LyricsPriorityEntry.init(rawValue:)))")
                    && !sourceHas(store, "(f.lyricsSources ?? []).compactMap(")
                    && !sourceHas(store, "(f.lyricsSourceOrder ?? []).compactMap("), true,
                    "下线源名: 读设置时启用列表、顺序表、未知名字都按剔过的那份算")
    }

    // 添加渠道时平台的排列:不分组,中文用户国内平台在前,其余用户国外平台在前;通用 Webhook 排最后。加上 generic 必须
    // 正好是 App 侧 NotificationPlatform 的全部 rawValue(跟引擎 notify.go 的平台常量逐字对应),漏一个就从表单里消失。
    do {
        expectEqual(N.displayOrder(chineseFirst: true),
                    ["bark", "feishu", "dingtalk", "wecom", "serverchan", "telegram", "discord", "slack", "ntfy"],
                    "通知平台排列: 中文用户国内平台在前")
        expectEqual(N.displayOrder(chineseFirst: false),
                    ["telegram", "discord", "slack", "ntfy", "bark", "feishu", "dingtalk", "wecom", "serverchan"],
                    "通知平台排列: 其余用户国外平台在前")
        let all: Set<String> = ["bark", "dingtalk", "wecom", "discord", "feishu", "serverchan", "telegram", "slack", "ntfy", "webhook"]
        expectEqual(Set(N.displayOrder(chineseFirst: true) + N.generic), all, "通知平台排列: 加上通用 Webhook 覆盖全部平台")
        expectEqual(N.displayOrder(chineseFirst: true).count + N.generic.count, all.count, "通知平台排列: 没有重复")
        // App 侧枚举在 selftest 链不到的 target 里,按源码对一遍 case 列表。
        let store = (try? String(contentsOfFile: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/Settings/ConfigStore.swift").path,
            encoding: .utf8)) ?? ""
        let caseLine = store.split(separator: "\n").first { $0.contains("enum NotificationPlatform") }
            .flatMap { _ in store.split(separator: "\n").first { $0.trimmingCharacters(in: .whitespaces).hasPrefix("case bark") } }
        let cases = Set((caseLine ?? "").replacingOccurrences(of: "case", with: "")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        expectEqual(cases, all, "通知平台排列: NotificationPlatform 的 case 跟排列对得上(加了平台要同步进 NotificationPlatformRegion)")
        // 每个有品牌图的平台,资源文件都在。
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Resources")
        let iconNames = ["BarkIcon", "FeishuIcon", "DingTalkIcon", "WeComIcon", "ServerChanIcon", "TelegramIcon", "DiscordIcon", "SlackIcon", "NtfyIcon"]
        expectEqual(iconNames.filter { !FileManager.default.fileExists(atPath: resources.appendingPathComponent($0 + ".png").path) }, [],
                    "通知平台图标: 品牌图资源都在")
        expectEqual(iconNames.allSatisfy { store.contains("return \"\($0)\"") }, true, "通知平台图标: NotificationPlatform.iconResource 用的就是这几张")
        // 引擎的平台常量也对一遍。
        let notifyGo = (try? String(contentsOfFile: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse-engine/notify.go").path, encoding: .utf8)) ?? ""
        let engine = Set(notifyGo.split(separator: "\n").compactMap { line -> String? in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("platform"), let q = t.range(of: "= \"") else { return nil }
            return String(t[q.upperBound...].dropLast())
        })
        expectEqual(engine, all, "通知平台排列: 引擎 notify.go 的平台常量跟 App 一致")
    }

    // ---- 账号页没存成之后什么时候再存(14 章决策 394)----
    do {
        // 照账号页那一套走:输入停下来就自动保存;没存成时报错那一下又算一次「有变化」。
        var gate = FailedSaveGate<String>()
        var typed = "token", stored = "", broken = true, saves = 0
        func save(_ now: TimeInterval) {
            saves += 1
            if broken { gate.saveFailed(typed, message: "只读", now: now) } else { gate.saved(); stored = typed }
        }
        func settle(_ now: TimeInterval) { if gate.allowsAutosave(typed, dirty: typed != stored) { save(now) } }
        func turnPage(_ now: TimeInterval) { if gate.allowsRetry(dirty: typed != stored, now: now) { save(now) } }
        expectEqual([gate.allowsAutosave("", dirty: false), gate.allowsRetry(dirty: true, now: 0)], [false, false],
                    "没存成再存: 没改动不存;没失败过,翻页不多存一次")
        for now in stride(from: 10.0, to: 40, by: 1.2) { settle(now) }
        expectEqual([saves, gate.failedMessage == "只读" ? 1 : 0], [1, 1], "没存成再存: 内容没变,后台不重存")
        turnPage(12)
        expectEqual(saves, 1, "没存成再存: 刚失败过,翻页那两下(旧页收起、新页打开)不连着试")
        turnPage(20)
        settle(21)
        expectEqual(saves, 2, "没存成再存: 翻页、关窗、回到 App 再试一次,又没成也不循环")
        broken = false
        settle(30)
        expectEqual([saves, stored == typed ? 1 : 0], [2, 0], "没存成再存: 外面修好了,光等着不会存")
        turnPage(31)
        expectEqual([saves, stored == typed ? 1 : 0, gate.failedMessage == nil ? 1 : 0], [3, 1, 1], "没存成再存: 修好之后翻页就存上了")
        broken = true
        typed = "token2"
        settle(40)
        typed = "token3"
        settle(42)
        expectEqual(saves, 5, "没存成再存: 失败之后用户又改了内容,照常自动保存")

        let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let store = (try? String(contentsOf: base.appendingPathComponent("lyrimuse/Settings/ConfigStore.swift"), encoding: .utf8)) ?? ""
        let tab = (try? String(contentsOf: base.appendingPathComponent("lyrimuse/AccountLinkingTab.swift"), encoding: .utf8)) ?? ""
        let saveBody = sourceBody("public func save() async -> Bool {", in: store)
        expectEqual([saveBody.contains("lastError = ConfigFileSaveError") || saveBody.contains("lastError = String"),
                     sourceCount(saveBody, "return saveFailed(") == 4, sourceCount(saveBody, "return false") == 0,
                     sourceHas(sourceBody("public func commitSnapshot() {", in: store), "saveGate.saved()"),
                     sourceHas(sourceBody("private func performAutoSave() async {", in: tab), "guard config.autoSaveHasFreshChanges, !isSaving else { return }"),
                     sourceHas(tab, "await performAutoSave()\nawait config.retryFailedSave()"),
                     sourceHas(tab, "config.reloadIfVaultWasUnreadable()\nTask { await config.retryFailedSave() }"),
                     sourceHas(store, "forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in\nTask { @MainActor in await ConfigStore.shared.retryFailedSave() }"),
                     sourceHas(sourceBody("public func reloadIfVaultWasUnreadable() {", in: store), "Task { await retryFailedSave(force: true) }"),
                     sourceHas(sourceBody("public func retryFailedSave(force: Bool = false) async {", in: store), "} else if dismissed, lastError == before {\nlastError = nil\n}")],
                    [false, true, true, true, true, true, true, true, true, true],
                    "没存成再存(接线): 四种失败都记下,输入停下、翻页、关窗、回到 App、钥匙串解锁各走各的判据,关掉的提示同样的原因不再弹")
    }

    // ---- 保存时的键差分(EngineRestartPolicy.changedKeys,只给日志用)----
    do {
        // 键差分:值变了 / 键被删 / 键新增都算变,值没变不算。
        expectEqual(EngineRestartPolicy.changedKeys(from: ["a": 1, "b": "x"], to: ["a": 1, "b": "x"]), [], "键差分: 完全相同 → 空")
        expectEqual(EngineRestartPolicy.changedKeys(from: ["a": 1], to: ["a": 2]), ["a"], "键差分: 值变了")
        expectEqual(EngineRestartPolicy.changedKeys(from: ["a": 1], to: [:]), ["a"], "键差分: 键被删掉也算变")
        expectEqual(EngineRestartPolicy.changedKeys(from: [:], to: ["a": 1]), ["a"], "键差分: 新增的键")
        // 数组 / 字典靠 NSObject.isEqual 深比较,不需要自己递归 —— 这一项正是「Scrobble 的播放器」的形状。
        expectEqual(EngineRestartPolicy.changedKeys(from: ["l": ["x", "y"]], to: ["l": ["x", "y"]]), [], "键差分: 内容相同的数组不算变")
        expectEqual(EngineRestartPolicy.changedKeys(from: ["l": ["x", "y"]], to: ["l": ["y", "x"]]), ["l"], "键差分: 顺序不同的数组算变")
        expectEqual(EngineRestartPolicy.changedKeys(from: ["m": ["k": "v"]], to: ["m": ["k": "v"]]), [], "键差分: 内容相同的字典不算变")
        expectEqual(EngineRestartPolicy.changedKeys(from: ["m": ["k": "v"]], to: ["m": ["k": "w"]]), ["m"], "键差分: 字典里的值变了")
    }

    // ---- NavigationHistory: 设置窗那对前进 / 后退键 ----
    //
    // 语义对着 macOS「系统设置」抄,而它的坑全在边界上(截断、去重、起点、封顶),所以整块
    // 逻辑放在 Core 的纯值类型里、这里钉死;界面那半只剩两颗按钮的 disabled 与 action。
    do {

        // 起点:窗口刚打开那一页是"打开就在这儿",不是一次跳转 —— 后退键此刻必须是灰的。
        // 种早了(或者把它当成一次 record)就会变成"刚打开就能后退,退回一个没露过面的页面"。
        var h = StringNavigationHistory()
        expectEqual(h.canGoBack, false, "历史: 空历史退不动")
        expectEqual(h.canGoForward, false, "历史: 空历史进不动")
        expectEqual(h.current, nil, "历史: 空历史没有当前项")
        h.seed("歌词")
        expectEqual(h.current, "歌词", "历史: 种下的起点就是当前项")
        expectEqual(h.canGoBack, false, "历史: 只有起点时后退键是灰的")
        expectEqual(h.canGoForward, false, "历史: 只有起点时前进键也是灰的")

        // 走两步再退两步、前进两步 —— 前后必须能原路来回。
        h.record("播放器")
        h.record("快捷键")
        expectEqual(h.canGoBack, true, "历史: 走过两步之后可以后退")
        expectEqual(h.goBack(), "播放器", "历史: 后退一格回到上一个面板")
        expectEqual(h.goBack(), "歌词", "历史: 再退一格回到起点")
        expectEqual(h.canGoBack, false, "历史: 退到起点就退不动了")
        expectEqual(h.goBack(), nil, "历史: 退不动时返回 nil(调用方据此不动 selection)")
        expectEqual(h.goForward(), "播放器", "历史: 前进走回来")
        expectEqual(h.goForward(), "快捷键", "历史: 再进一格回到最新")
        expectEqual(h.canGoForward, false, "历史: 到头就进不动了")
        expectEqual(h.goForward(), nil, "历史: 进不动时返回 nil")

        // **从历史中间跳去一个新面板 → 前面那一截被截断**(同浏览器,也是系统设置的行为)。
        // 少了这一条,后退两步再点侧栏另一页,前进键会把你送回一条早就作废的路线。
        var t = StringNavigationHistory()
        t.seed("歌词")
        t.record("播放器")
        t.record("快捷键")
        _ = t.goBack()                      // 停在「播放器」
        expectEqual(t.canGoForward, true, "历史: 退一格之后前进键是亮的")
        t.record("通用")                      // 从中间跳去新面板
        expectEqual(t.canGoForward, false, "历史: 从中间跳去新面板,前面那一截被截断")
        expectEqual(t.items, ["歌词", "播放器", "通用"], "历史: 被截断的是「快捷键」那一截")
        expectEqual(t.goBack(), "播放器", "历史: 截断之后仍能正常后退")

        // 重复进入当前这一页不记 —— 点侧栏里已经亮着的那一行不该产生一条后退记录。
        var d = StringNavigationHistory()
        d.seed("歌词")
        expectEqual(d.record("歌词"), false, "历史: 重复选中当前页不记")
        expectEqual(d.canGoBack, false, "历史: 重复选中之后后退键仍是灰的")
        expectEqual(d.record("播放器"), true, "历史: 换了一页才记")
        // 只去重「当前这一项」,不去重整条历史:A → B → A 是真的走了三步,
        // 后退应该回到 B 而不是直接跳过去。
        expectEqual(d.record("歌词"), true, "历史: A→B→A 的第二次 A 照记(不是全局去重)")
        expectEqual(d.goBack(), "播放器", "历史: A→B→A 后退回到 B")

        // 封顶:砍掉队头之后游标要跟着往前挪,不能指到别人身上。
        var c = StringNavigationHistory(capacity: 3)
        c.seed("1")
        c.record("2")
        c.record("3")
        c.record("4")
        expectEqual(c.items, ["2", "3", "4"], "历史: 超出上限时从队头砍")
        expectEqual(c.current, "4", "历史: 砍完之后当前项还是最新那个")
        expectEqual(c.goBack(), "3", "历史: 砍完之后后退一格不会指错")

        // 种一次起点等于把历史整个重置(窗口重开是一次新会话,不该继承上次的路线)。
        var r = StringNavigationHistory()
        r.seed("歌词")
        r.record("播放器")
        r.seed("通用")
        expectEqual(r.items, ["通用"], "历史: 重新种起点会清掉旧路线")
        expectEqual(r.canGoBack, false, "历史: 重新种起点之后退不动")
    }

    // ---- 位置 = 顶层面板 + 页内二级分段 ----
    //
    // 设置窗记到"分段"这一层(SettingsView 的 `SettingsLocation` / `section(of:)` / `applySection`),
    // 因为页内换段在用户眼里跟换页是同一件事。这里钉的是带分段的位置在同一套历史语义下的行为:
    // 同一页换段算一次跳转、后退要把分段一起带回去、没有分段的面板(section = nil)照旧去重。
    do {
        var h = NavigationHistory<Loc>()
        h.seed(Loc(panel: "歌词", section: "fetch"))
        expectEqual(h.canGoBack, false, "历史(分段): 起点仍然退不动")
        expectEqual(h.record(Loc(panel: "歌词", section: "translation")), true, "历史(分段): 同一页换分段算一次跳转")
        expectEqual(h.canGoBack, true, "历史(分段): 换过分段之后后退键是亮的")
        expectEqual(h.record(Loc(panel: "歌词", section: "translation")), false, "历史(分段): 点已经选中的那一段不记")

        // 换页之后再后退,回到的是"那一页 + 它当时停的那一段",不是那一页的默认段 —— 只记面板的话
        // 这一条就退成了"回到歌词页的获取段",用户在页内走过的那一步凭空消失。
        expectEqual(h.record(Loc(panel: "播放器", section: nil)), true, "历史(分段): 换去没有分段的面板照记")
        expectEqual(h.record(Loc(panel: "播放器", section: nil)), false, "历史(分段): 没有分段的面板重复进入不记")
        expectEqual(h.goBack(), Loc(panel: "歌词", section: "translation"), "历史(分段): 后退把分段一起带回去")
        expectEqual(h.goBack(), Loc(panel: "歌词", section: "fetch"), "历史(分段): 再退一格回到起点那一段")
        expectEqual(h.goForward(), Loc(panel: "歌词", section: "translation"), "历史(分段): 前进走回去")
    }

    // ---- 推送渠道(NotificationChannel)----
    do {
        print("\n== 推送渠道 ==")
        // 旧的单渠道配置:正在用的平台迁成启用的渠道(id 跟引擎拼出来的那个一样,推送记录对得上);
        // 别的平台存过的地址迁成停用的渠道,不突然开始往那边推、也不丢。
        let legacy: [String: Any] = [
            "notification_platform": "dingtalk", "bark_url": " https://oapi.dingtalk.com/robot/send?access_token=a \n",
            "dingtalk_sign_secret": "SEC1", "feishu_sign_secret": "FS",
            "notification_webhook_urls": ["bark": "https://api.day.app/K", "dingtalk": "https://old", "telegram": "123:abc"],
            "telegram_chat_id": "42",
        ]
        let migrated = C.migrated(fromLegacy: legacy)
        expectEqual(migrated.map(\.id), ["legacy", "legacy-bark", "legacy-telegram"], "推送渠道迁移: 正在用的排第一,其余按平台名")
        expectEqual(migrated[0], C(id: "legacy", platform: "dingtalk", url: "https://oapi.dingtalk.com/robot/send?access_token=a",
                                   secret: "SEC1", enabled: true),
                    "推送渠道迁移: 正在用的那个取 bark_url(不是另存的旧地址)、带上钉钉的加签密钥")
        expectEqual(migrated[1].enabled || migrated[2].enabled, false, "推送渠道迁移: 别的平台迁过来是停用的")
        expectEqual(migrated[2].chatID, "42", "推送渠道迁移: Telegram 带上 Chat ID")
        expectEqual(C.migrated(fromLegacy: [:]), [], "推送渠道迁移: 什么都没填就没有渠道")
        expectEqual(C.migrated(fromLegacy: ["bark_url": "https://api.day.app/K"]).first?.platform, "bark",
                    "推送渠道迁移: 没有平台字段按 Bark")
        expectEqual(C.list(fromConfig: legacy) == nil, true, "推送渠道: 没有 notification_channels 键时算旧配置")
        expectEqual(C.list(fromConfig: ["notification_channels": [Any]()]), [], "推送渠道: 删光了是 [],不是旧配置")
        let ch = C(id: "x", name: "我的 Telegram", platform: "telegram", url: " 123:abc ", secret: "", chatID: "42", enabled: true)
        expectEqual(C(jsonObject: ch.jsonObject), C(id: "x", name: "我的 Telegram", platform: "telegram", url: "123:abc", chatID: "42", enabled: true),
                    "推送渠道: 落盘再读回来一样(地址去掉首尾空白)")
        expectEqual(ch.jsonObject["secret"] == nil && ch.jsonObject["default"] == nil, true, "推送渠道: 空的密钥、非默认不写")
        expectEqual(C(id: "t", platform: "telegram", url: "123:abc").isComplete, false, "推送渠道: Telegram 缺 Chat ID 不算填齐")
        // 引擎读得懂 App 写的形状:共用样例两边各读一遍。
        let samples = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("shared/testdata/notify")
        let channelsSample = (try? Data(contentsOf: samples.appendingPathComponent("channels.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        expectEqual(C.list(fromConfig: channelsSample)?.map(\.platform), ["telegram", "ntfy"], "推送渠道: 读得懂共用样例")
        expectEqual(C.list(fromConfig: channelsSample)?.map { $0.resolvedDigest(legacy: DigestTemplate()).style }, [.brief, .custom],
                    "报告内容: 读得懂共用样例里每个渠道选的那一套")

        // 报告内容(15 章决策 90):每个渠道选一套,自定义时模板存在渠道里;没选过的沿用 features.json 那份(同引擎 digestStyle)。
        let styled = C(id: "s", platform: "bark", url: "https://api.day.app/K", digestStyle: "custom",
                       digestTemplate: DigestTemplate(title: "", body: "嗨 {plays}"))
        expectEqual(C(jsonObject: styled.jsonObject), styled, "报告内容: 选的那一套和模板落盘再读回来一样")
        expectEqual(styled.jsonObject["digest_template"] as? [String: String], ["body": "嗨 {plays}"], "报告内容: 模板里没改的那一段不写")
        let oldTpl = DigestTemplate(title: "", body: "旧的 {plays}")
        let plain = C(id: "p", platform: "bark")
        expectEqual([plain.resolvedDigest(legacy: DigestTemplate()).style, plain.resolvedDigest(legacy: oldTpl).style,
                     C(id: "f", platform: "bark", digestStyle: "full").resolvedDigest(legacy: oldTpl).style,
                     C(id: "c", platform: "bark", digestStyle: "custom").resolvedDigest(legacy: oldTpl).style,
                     C(id: "u", platform: "bark", digestStyle: "fancy").resolvedDigest(legacy: oldTpl).style],
                    [.full, .custom, .full, .full, .full],
                    "报告内容: 没选过沿用旧模板;选了完整不再沿用;自定义没写模板、认不出的值按完整")
        expectEqual(plain.resolvedDigest(legacy: oldTpl).template, oldTpl, "报告内容: 沿用时用的是旧模板")
        let pinned = plain.pinningDigestStyle(legacy: oldTpl)
        expectEqual([pinned.digestStyle, pinned.digestTemplate.body, plain.pinningDigestStyle(legacy: DigestTemplate()).digestStyle,
                     styled.pinningDigestStyle(legacy: oldTpl).digestTemplate.body],
                    ["custom", "旧的 {plays}", "full", "嗨 {plays}"], "报告内容: 编辑弹窗把沿用的那一套写明,选过的不动")
        // 三套预设写成模板(15 章决策 91):跟共用样例 presets.json 一字不差;编辑器里按内容认是哪一套。
        let presetsSample = (try? Data(contentsOf: samples.appendingPathComponent("presets.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        for style in [DigestStyle.full, .brief, .overview] {
            let s = presetsSample[style.rawValue] as? [String: String] ?? [:]
            expectEqual(DigestTemplate.preset(style), DigestTemplate(title: s["title"] ?? "?", body: s["body"] ?? "?"),
                        "报告内容: \(style.rawValue) 的模板同引擎")
        }
        expectEqual(DigestTemplate.preset(.custom) == nil, true, "报告内容: 自定义没有预设模板")
        let briefTpl = DigestTemplate.preset(.brief) ?? DigestTemplate()
        expectEqual([DigestStyle.matching(DigestTemplate()), .matching(DigestTemplate(title: "{title}", body: "{body}")),
                     .matching(briefTpl), .matching(DigestTemplate(title: "{title}", body: briefTpl.body + "\r\n")),
                     .matching(DigestTemplate(title: "嗨", body: briefTpl.body)), .matching(DigestTemplate(body: "{plays}"))],
                    [.full, .full, .brief, .brief, .custom, .custom],
                    "报告内容: 没改默认算完整,跟预设一样(换行写法不同也算)就是那一套,改了标题或正文就是自定义")

        // 粘贴地址认平台
        let cases: [(String, String?)] = [
            ("https://api.day.app/abcDEF123/", "bark"),
            ("https://oapi.dingtalk.com/robot/send?access_token=x", "dingtalk"),
            ("https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=x", "wecom"),
            ("https://discord.com/api/webhooks/1/x", "discord"),
            ("https://ptb.discordapp.com/api/webhooks/1/x", "discord"),
            ("https://open.feishu.cn/open-apis/bot/v2/hook/x", "feishu"),
            ("https://open.larksuite.com/open-apis/bot/v2/hook/x", "feishu"),
            ("https://sctapi.ftqq.com/SCT1.send", "serverchan"),
            ("https://1234.push.ft07.com/send/sctp1.send", "serverchan"),
            ("https://hooks.slack.com/services/T/B/x", "slack"),
            ("https://ntfy.sh/my-topic", "ntfy"),
            ("  123456789:AAHfakeTokenFakeTokenFakeTokenFake12 \n", "telegram"),
            ("https://example.com/hook", nil),
            ("https://discord.com/channels/1/2", nil),
            ("not a url", nil),
        ]
        for (text, want) in cases {
            expectEqual(NotificationPlatformDetector.detect(text)?.platform, want, "粘贴认平台: \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        expectEqual(NotificationPlatformDetector.detect("https://api.telegram.org/bot1:x/sendMessage?chat_id=-1001")?.chatID, "-1001",
                    "粘贴认平台: Telegram 地址里带着的 Chat ID 一起拆出来")

        // 推送记录:新的在前,每个渠道取最近一次;版本不认识当作没有记录。
        let logSample = (try? Data(contentsOf: samples.appendingPathComponent("log.json"))).map(NotificationDeliveryLog.parse) ?? []
        expectEqual(logSample.map(\.id), ["e3", "e2", "e1"], "推送记录: 读得懂共用样例,新的在前")
        let latest = NotificationDeliveryLog.latestByChannel(logSample)
        expectEqual(latest["c1"]?.id, "e3", "推送记录: 每个渠道取最近一次")
        expectEqual(latest["c2"]?.failure, NotificationFailure(kind: "auth", status: 200, code: "19021", detail: "sign match fail"),
                    "推送记录: 没推成的带原因")
        expectEqual(NotificationDeliveryLog.parse(Data(#"{"schema":2,"entries":[]}"#.utf8)), [], "推送记录: 版本不认识当作没有")
        expectEqual(NotificationFailure(kind: "brand_new", status: 0, code: "", detail: "").kind, .rejected,
                    "推送记录: 认不出的类别按拒收说;空的状态码、错误码当没有")

        // 测一下:请求的形状、按 id 找结果。
        let body = (try? JSONSerialization.jsonObject(with: NotificationTest.testBody(id: "r1", channel: ch))) as? [String: Any]
        expectEqual(body?["id"] as? String, "r1", "测一下: 请求带 id")
        expectEqual((body?["channel"] as? [String: Any])?["chat_id"] as? String, "42", "测一下: 请求带完整渠道")
        let resend = (try? JSONSerialization.jsonObject(with: NotificationTest.resendBody(id: "r2", entryID: "e2"))) as? [String: Any]
        expectEqual(resend?["resend"] as? String, "e2", "重发: 请求带推送记录 id")
        let resultSample = (try? Data(contentsOf: samples.appendingPathComponent("test-result.json"))) ?? Data()
        expectEqual(NotificationTest.result(id: "r1", in: resultSample)?.ok, true, "测一下: 读得懂共用样例")
        expectEqual(NotificationTest.result(id: "r1", in: resultSample)?.sample, true, "测一下: 读得懂推的是示例报告")
        expectEqual(NotificationTest.result(id: "r2", in: resultSample)?.sample, nil, "测一下: 没写 sample 当不是示例")
        expectEqual(NotificationTest.result(id: "r1", in: resultSample)?.sampleNeedsLastfmPro, true, "测一下: 推示例的原因是 Last.fm 要 Pro")
        let fetchSample = Data(#"{"results":[{"id":"r3","ok":true,"kind":"ok","elapsed_ms":1,"at":1,"sample":true,"sample_reason":"fetch"},{"id":"r4","ok":true,"kind":"ok","elapsed_ms":1,"at":1,"sample_reason":"lastfm_rejected"}]}"#.utf8)
        expectEqual([NotificationTest.result(id: "r3", in: fetchSample)?.sampleNeedsLastfmPro, NotificationTest.result(id: "r4", in: fetchSample)?.sampleNeedsLastfmPro],
                    [false, false], "测一下: 别的原因、不是示例都不说要 Pro")
        let channelsSrc = (try? String(contentsOfFile: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings/NotificationChannelsSection.swift").path, encoding: .utf8)) ?? ""
        expectEqual(sourceHas(sourceBody("static func outcome(_ result: NotificationTest.Result) -> Outcome", in: channelsSrc),
                              "needsLastfmPro: result.sampleNeedsLastfmPro")
                    && sourceHas(channelsSrc, ": needsLastfmPro ? L10n.t(\"已送达（%.1f 秒），读取 Last.fm 数据需要 Pro，推的是示例报告\")"), true,
                    "测一下(契约): 示例是因为 Last.fm 要 Pro 时照直说")
        expectEqual(NotificationTest.result(id: "r2", in: resultSample)?.failure?.kind, .notFound, "测一下: 按 id 找到自己的那次")
        expectEqual(NotificationTest.result(id: "zz", in: resultSample) == nil, true, "测一下: 别人的结果不算")
        expectEqual(NotificationRouting.routes(fromConfig: channelsSample), ["weekly_digest": ["c1"], "daily_digest": ["c1", "c2"]],
                    "按事件选渠道: 读得懂共用样例的 notification_routes")

        // 渠道预览:假数据、标题、正文跟引擎逐字一样(共用样例 preview.json,引擎 notifypreview_test.go 读同一份)。
        let preview = (try? Data(contentsOf: samples.appendingPathComponent("preview.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        func tallies(_ raw: Any?) -> [NotificationPreview.Tally] {
            ((raw as? [[String: Any]]) ?? []).map { NotificationPreview.Tally($0["name"] as? String ?? "", $0["sub"] as? String ?? "", $0["count"] as? Int ?? 0) }
        }
        let previewSamples = preview["samples"] as? [String: [String: Any]] ?? [:]
        for kind in NotificationPreview.Kind.allCases {
            let s = previewSamples[kind.rawValue] ?? [:]
            let stats = NotificationPreview.Stats(totalPlays: s["total_plays"] as? Int ?? 0, totalDurationMs: s["total_duration_ms"] as? Int ?? 0,
                                artists: tallies(s["artists"]), albums: tallies(s["albums"]), tracks: tallies(s["tracks"]),
                                prevPlays: s["prev_plays"] as? Int ?? 0, prevLabel: s["prev_label"] as? String ?? "",
                                newArtists: s["new_artists"] as? Int ?? 0, newArtistNames: s["new_artist_names"] as? [String] ?? [])
            expectEqual(NotificationPreview.sample(kind), stats, "渠道预览: \(kind.rawValue) 假数据同共用样例")
        }
        let bodies = preview["bodies"] as? [[String: Any]] ?? []
        expectEqual(bodies.count >= 4, true, "渠道预览: 共用样例里有正文")
        for b in bodies {
            let kind = NotificationPreview.Kind(rawValue: b["kind"] as? String ?? "") ?? .daily
            let n = b["top_n"] as? Int ?? 0
            let style = DigestStyle(rawValue: b["style"] as? String ?? "") ?? .full
            expectEqual(NotificationPreview.body(NotificationPreview.sample(kind), topN: n, style: style), b["body"] as? String ?? "",
                        "渠道预览: \(kind.rawValue) 每类 \(n) 条的\(style.rawValue)正文同引擎")
        }
        let nowParts = preview["now"] as? [String: Int] ?? [:]
        let previewNow = Calendar.current.date(from: DateComponents(
            year: nowParts["year"], month: nowParts["month"], day: nowParts["day"], hour: nowParts["hour"], minute: nowParts["minute"])) ?? Date()
        expectEqual(NotificationPreview.title(.daily, now: previewNow), preview["daily_title"] as? String ?? "", "渠道预览: 日报标题同引擎")
        expectEqual(NotificationPreview.title(.weekly, now: previewNow), preview["weekly_title"] as? String ?? "", "渠道预览: 周报标题同引擎")
        let sunday = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 18, hour: 9)) ?? Date()
        expectEqual(NotificationPreview.title(.weekly, now: sunday), "🎵 上周听歌小结（10-05~10-11）", "渠道预览: 周日看的上周是再往前那一周")

        // 报告语言(15 章决策 98):用语表、三种语言拼出来的样子都跟引擎一字不差(共用样例 words.json、report-lang.json)。
        let wordsJSON = (try? Data(contentsOf: samples.appendingPathComponent("words.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [String: String]] } ?? [:]
        for lang in ReportLanguage.allCases {
            expectEqual(ReportWords.table[lang] ?? [:], wordsJSON[lang.rawValue] ?? ["": "缺"], "报告语言: \(lang.rawValue) 用语表同引擎")
        }
        expectEqual([ReportLanguage(""), ReportLanguage(" ZH-HANT "), ReportLanguage("en"), ReportLanguage("ja"), ReportLanguage("ko"), ReportLanguage("es"),
                     ReportLanguage("fr"), ReportLanguage("de"), ReportLanguage("it"), ReportLanguage("pt-br"), ReportLanguage(" PT-BR "), ReportLanguage("vi"), ReportLanguage(" RU "), ReportLanguage(" UK "), ReportLanguage(" TH "), ReportLanguage(" TR "), ReportLanguage(" HI "), ReportLanguage("pl")],
                    [.zhHans, .zhHant, .en, .ja, .ko, .es, .fr, .de, .it, .ptBR, .ptBR, .vi, .ru, .uk, .th, .tr, .hi, .zhHans],
                    "报告语言: 认得的几种,其余按简体")
        expectEqual(ReportLanguage.featuresKey, "report_language", "报告语言: 键名同引擎 features.go 的 json 标签")
        expectEqual([ReportLanguage.featuresValue(ui: "th", pinned: nil), ReportLanguage.featuresValue(ui: "th", pinned: ""),
                     ReportLanguage.featuresValue(ui: "th", pinned: "zh-hans"), ReportLanguage.featuresValue(ui: "en", pinned: "Weird ")],
                    ["th", "th", "zh-hans", "Weird "], "报告语言: 没钉住写界面语言,钉住了原样写钉住的值")
        expectEqual(ReportLanguage.debugPinKey, "np:debugPinReportLanguage", "报告语言: 钉住用的键名同验证脚本")
        expectEqual(ReportLanguage.zhHans.words.f("item", [("i", "1"), ("name", "Song {n} {name}"), ("n", "4")]), "1. Song {n} {name}（4）",
                    "报告语言: 换进去的歌名里带 {n} 原样留着(同引擎 TestDigestWordsFillOnce)")
        let langResult = Data(#"{"results":[{"id":"p1","kind":"daily","ok":false,"reason":"empty","lang":"en","at":1}]}"#.utf8)
        expectEqual(NotificationTest.previewResult(id: "p1", in: langResult)?.lang, "en", "报告语言: 预览结果读得出引擎按哪种语言算的")
        let langCases = (try? Data(contentsOf: samples.appendingPathComponent("report-lang.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["cases"] as? [[String: Any]] ?? []
        expectEqual(langCases.count, ReportLanguage.allCases.count * 2 * 3, "报告语言: 共用样例每种语言 × 日报周报 × 三套")
        for c in langCases {
            let lang = ReportLanguage(c["lang"] as? String ?? "")
            let kind = NotificationPreview.Kind(rawValue: c["kind"] as? String ?? "") ?? .daily
            let style = DigestStyle(rawValue: c["style"] as? String ?? "") ?? .full
            let n = c["top_n"] as? Int ?? 3
            let st = NotificationPreview.sample(kind, lang: lang)
            let label = "报告语言: \(lang.rawValue) \(kind.rawValue) \(style.rawValue)"
            expectEqual(NotificationPreview.title(kind, now: previewNow, lang: lang), c["title"] as? String ?? "", "\(label) 标题同引擎")
            expectEqual(NotificationPreview.summaryLine(st, lang: lang), c["summary"] as? String ?? "", "\(label) 第一行同引擎")
            expectEqual(NotificationPreview.body(st, topN: n, style: style, lang: lang), c["body"] as? String ?? "", "\(label) 正文同引擎")
            let wantSections = (c["sections"] as? [[String: Any]] ?? []).map {
                NotificationPreview.RichSection(heading: $0["heading"] as? String ?? "", title: $0["title"] as? String, lines: $0["lines"] as? [String] ?? [])
            }
            expectEqual(NotificationPreview.richSections(st, topN: n, style: style, lang: lang), wantSections, "\(label) 排版各段同引擎")
            expectEqual(NotificationPreview.newArtistsLine(st, style: style, lang: lang), c["new_line"] as? String ?? "", "\(label) 新歌手那句同引擎")
        }
        expectEqual(ReportLanguage.es.words.month("title_month", year: 2026, month: 10), "📅 Resumen de escucha de octubre de 2026",
                    "报告语言: 表里有 month_names 的语言用自己的月名(同引擎 digestWords.monthName)")
        expectEqual(ReportLanguage.fr.words.month("title_month", year: 2026, month: 10), "📅 Récap d’écoute\u{00A0}: octobre 2026",
                    "报告语言: 法语月报标题")
        expectEqual([0, 1, 2].map { ReportLanguage.fr.words.count("plays", $0) } + [0, 1].map { ReportLanguage.es.words.count("plays", $0) },
                    ["0 écoute", "1 écoute", "2 écoutes", "0 reproducciones", "1 reproducción"],
                    "报告语言: 法语 0 也用单数(同引擎 digestWords.count),别的语言只有 1")
        expectEqual([0, 1, 2].map { ReportLanguage.th.words.count("plays", $0) } + [ReportLanguage.th.words.month("title_month", year: 2026, month: 10)],
                    ["เล่น 0 ครั้ง", "เล่น 1 ครั้ง", "เล่น 2 ครั้ง", "📅 รายงานการฟังประจำเดือนตุลาคม 2026"],
                    "报告语言: 泰语不分单复数,月名照 month_names,年份公历")
        expectEqual([0, 1, 2].map { ReportLanguage.tr.words.count("plays", $0) } + [ReportLanguage.tr.words.month("title_month", year: 2026, month: 10)],
                    ["0 dinleme", "1 dinleme", "2 dinleme", "📅 Ekim 2026 Dinleme Raporu"],
                    "报告语言: 土耳其语不分单复数,月名照 month_names")
        expectEqual([0, 1, 2].map { ReportLanguage.hi.words.count("new_artists", $0) } + [ReportLanguage.hi.words.month("title_month", year: 2026, month: 10)],
                    ["0 नया कलाकार", "1 नया कलाकार", "2 नए कलाकार", "📅 अक्तूबर 2026 की सुनने की रिपोर्ट"],
                    "报告语言: 印地语 0 和 1 都是 one,月名照 month_names")
        expectEqual([0, 1, 2].map { ReportLanguage.vi.words.count("plays", $0) } + [ReportLanguage.vi.words.month("title_month", year: 2026, month: 10)],
                    ["0 lượt phát", "1 lượt phát", "2 lượt phát", "📅 Tổng kết nghe nhạc tháng 10/2026"],
                    "报告语言: 越南语不分单复数(同日韩,表里没有 _one),月份写数字")
        expectEqual([0, 1, 2, 5, 11, 21, 22, 25, 111].map { ReportLanguage.ru.words.count("plays", $0) }.joined(separator: "|")
                        + "|" + ReportLanguage.ru.words.month("title_month", year: 2026, month: 10),
                    "0 прослушиваний|1 прослушивание|2 прослушивания|5 прослушиваний|11 прослушиваний|21 прослушивание|22 прослушивания|25 прослушиваний|111 прослушиваний|📅 Итоги прослушиваний за октябрь 2026",
                    "报告语言: 俄语按 one / few / many 选(同引擎),月报标题月名用主格")
        expectEqual([0, 1, 2, 5, 11, 12, 14, 21, 22, 25, 104, 111].map { ReportLanguage.uk.words.count("plays", $0) }.joined(separator: "|")
                        + "|" + ReportLanguage.uk.words.count("new_artists", 22) + "|" + ReportLanguage.uk.words.month("title_month", year: 2026, month: 10),
                    "0 прослуховувань|1 прослуховування|2 прослуховування|5 прослуховувань|11 прослуховувань|12 прослуховувань|14 прослуховувань|21 прослуховування|22 прослуховування|25 прослуховувань|104 прослуховування|111 прослуховувань|22 нові виконавці|📅 Підсумки прослуховувань за жовтень 2026",
                    "报告语言: 乌克兰语按 one / few / many 选(同俄语规则、同引擎),月报标题月名用主格")
        let pluralCounts = [0, 1, 2, 5, 11, 21, 22, 25, 111, 12, 14, 104]
        let pluralTable = ["plays": "{n} other", "plays_one": "{n} one", "plays_few": "{n} few", "plays_many": "{n} many"]
        expectEqual(pluralCounts.map { ReportWords(table: pluralTable.merging(["plural_rule": "ru"]) { $1 }).count("plays", $0) }.joined(separator: "|"),
                    "0 many|1 one|2 few|5 many|11 many|21 one|22 few|25 many|111 many|12 many|14 many|104 few",
                    "报告语言: plural_rule 为 ru 的按俄语分 one / few / many(同引擎 TestDigestWordsPluralForm)")
        expectEqual(pluralCounts.map { ReportWords(table: pluralTable.merging(["plural_rule": "uk"]) { $1 }).count("plays", $0) }.joined(separator: "|"),
                    "0 many|1 one|2 few|5 many|11 many|21 one|22 few|25 many|111 many|12 many|14 many|104 few",
                    "报告语言: plural_rule 为 uk 的跟俄语同一套 one / few / many")
        expectEqual(pluralCounts.map { ReportWords(table: pluralTable).count("plays", $0) }.joined(separator: "|"),
                    "0 other|1 one|2 other|5 other|11 other|21 other|22 other|25 other|111 other|12 other|14 other|104 other",
                    "报告语言: 没有 plural_rule 的只有 1 用单数")
        expectEqual(ReportLanguage.en.words.month("title_month", year: 2026, month: 10), "📅 October 2026 Listening Digest",
                    "报告语言: 没有 month_names 的用英文月名")
        expectEqual(DigestStyle.matching(DigestTemplate.preset(.brief, lang: .en) ?? DigestTemplate(), lang: .en), .brief,
                    "报告语言: 英文的精简预设认得出是精简")
        let langRoot = samples.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let featureStore = (try? String(contentsOf: langRoot.appendingPathComponent("lyrimuse/Sources/lyrimuse/Settings/FeatureSettingsStore.swift"),
                                        encoding: .utf8)) ?? ""
        let appSettingsSrc = (try? String(contentsOf: langRoot.appendingPathComponent("lyrimuse/Sources/lyrimuse/Settings/AppSettings.swift"),
                                          encoding: .utf8)) ?? ""
        expectEqual(sourceHas(featureStore, "case reportLanguage = \"report_language\"") && sourceHas(featureStore, "reportLanguage = ReportLanguage.featuresValue")
                    && sourceHas(sourceBody("public func followReportLanguage() {", in: featureStore), "let next = ReportLanguage.featuresValue")
                    && sourceHas(sourceBody("@Published var appLanguage: String {", in: appSettingsSrc), "FeatureSettingsStore.shared.followReportLanguage()"),
                    true, "报告语言(契约): 加载时按界面语言写 report_language,切换界面语言时跟着改写")
        let portabilitySrc = (try? String(contentsOf: langRoot.appendingPathComponent("lyrimuse/Sources/lyrimuse/Settings/ConfigPortability.swift"),
                                          encoding: .utf8)) ?? ""
        expectEqual(sourceHas(portabilitySrc, "        ReportLanguage.debugPinKey,\n"), true, "报告语言(契约): 验证脚本的钉住键算机器状态,不进配置包")
        let json = NotificationPreview.webhookJSON(event: "daily_digest", title: "a<b>", body: "x\n\"y\"", sentAt: Date(timeIntervalSince1970: 0))
        let decoded = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: String]
        expectEqual(decoded, ["app": "lyrimuse", "event": "daily_digest", "title": "a<b>", "body": "x\n\"y\"", "sent_at": "1970-01-01T00:00:00Z"],
                    "渠道预览: Webhook JSON 读回来字段齐全")
        expectEqual(json.contains(#""title": "a\u003cb\u003e""#), true, "渠道预览: Webhook JSON 转义同 Go(< > 写成 \\u003c)")

        // 按平台排版(15 章决策 75):第一行、每类各行、新听的歌手同引擎 richSections;Webhook 的 data 同引擎 webhookDigestData。
        let richCases = preview["rich"] as? [[String: Any]] ?? []
        expectEqual(richCases.count >= 2, true, "按平台排版: 共用样例里有排版")
        for r in richCases {
            let kind = NotificationPreview.Kind(rawValue: r["kind"] as? String ?? "") ?? .daily
            let n = r["top_n"] as? Int ?? 0
            let style = DigestStyle(rawValue: r["style"] as? String ?? "") ?? .full
            expectEqual(NotificationPreview.summaryLine(NotificationPreview.sample(kind)), r["summary"] as? String ?? "", "按平台排版: \(kind.rawValue) 第一行同引擎")
            expectEqual(NotificationPreview.newArtistsLine(NotificationPreview.sample(kind), style: style), r["new_line"] as? String ?? "",
                        "按平台排版: \(kind.rawValue) \(style.rawValue) 新听的歌手同引擎")
            let want = (r["sections"] as? [[String: Any]] ?? []).map {
                NotificationPreview.RichSection(heading: $0["heading"] as? String ?? "", title: $0["title"] as? String, lines: $0["lines"] as? [String] ?? [])
            }
            expectEqual(NotificationPreview.richSections(NotificationPreview.sample(kind), topN: n, style: style), want,
                        "按平台排版: \(kind.rawValue) \(style.rawValue) 每类 \(n) 条各行同引擎")
        }
        let wh = preview["webhook_weekly"] as? [String: Any] ?? [:]
        let whJSON = NotificationPreview.webhookJSON(event: "weekly_digest", title: preview["weekly_title"] as? String ?? "",
                                   body: NotificationPreview.body(NotificationPreview.sample(.weekly), topN: wh["top_n"] as? Int ?? 3), sentAt: Date(timeIntervalSince1970: 0),
                                   data: NotificationPreview.sample(.weekly),
                                   period: NotificationPreview.WebhookPeriod(from: wh["from"] as? String ?? "", to: wh["to"] as? String ?? "", topN: wh["top_n"] as? Int ?? 3))
        let mine = (try? JSONSerialization.jsonObject(with: Data(whJSON.utf8))) as? NSDictionary
        let engine = ((wh["json"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }) as? NSDictionary
        expectEqual(mine != nil && mine == engine, true, "按平台排版: Webhook 预览(含 data)读回来同引擎那一行")
        expectEqual(NotificationPreview.period(.weekly, now: previewNow).from, "2026-10-12", "按平台排版: data 里的起止日期同标题那一周")

        // 预览用真实数据:引擎 digestpreview.go 写的结果(共用样例 preview-result.json,引擎 digestpreview_test.go 读同一份)。
        let previewResultSample = (try? Data(contentsOf: samples.appendingPathComponent("preview-result.json"))) ?? Data()
        let realResult = NotificationTest.previewResult(id: "p1", in: previewResultSample)
        expectEqual(realResult?.title, "🎵 上周听歌小结（10-11~10-18）", "预览真实数据: 读得懂引擎的结果(标题)")
        expectEqual(realResult?.stats?.artists.prefix(2).map(\.name), ["方大同", "周杰伦"], "预览真实数据: 榜单")
        expectEqual(realResult?.stats?.coverURL.hasPrefix("https://"), true, "预览真实数据: 封面地址")
        expectEqual(realResult?.stats?.sourceName, "Last.fm", "预览真实数据: 数据源")
        expectEqual(realResult.map { NotificationPreview.summaryLine($0.stats!) }, "共播放 286 次（前一周 241，↑19%） · 约 17 小时 52 分", "预览真实数据: 第一行同引擎")
        // Bark 第一行进副标题:同引擎 TestRichBarkAndNtfyKeepPlainBody 的几种情况。
        expectEqual(NotificationPreview.barkSplit("共播放 3 次\n\nTop 歌手：\n1. A · 2", summary: "共播放 3 次").map { [$0.subtitle, $0.rest] },
                    ["共播放 3 次", "Top 歌手：\n1. A · 2"], "Bark 副标题: 第一行拆出去、去掉空行")
        expectEqual(NotificationPreview.barkSplit("共播放 3 次", summary: "共播放 3 次") == nil, true, "Bark 副标题: 只有一行不拆")
        expectEqual(NotificationPreview.barkSplit("别的开头\n共播放 3 次", summary: "共播放 3 次") == nil, true, "Bark 副标题: 第一行不是报告第一行不拆")
        expectEqual(NotificationTest.previewResult(id: "p-old", in: previewResultSample)?.reason, .empty, "预览真实数据: 取不到时读出原因")
        expectEqual(NotificationTest.previewResult(id: "zz", in: previewResultSample) == nil, true, "预览真实数据: 别人的结果不算")
        let rejectedResult = Data(#"{"results":[{"id":"p2","kind":"weekly","ok":false,"reason":"lastfm_rejected","at":1}]}"#.utf8)
        expectEqual(NotificationTest.previewResult(id: "p2", in: rejectedResult)?.reason, .lastfmRejected,
                    "预览真实数据: Last.fm 读接口被拒同引擎 digestPreviewLastfmRejected")
        let previewGo = (try? String(contentsOf: samples.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse-engine/digestpreview.go"), encoding: .utf8)) ?? ""
        expectEqual(sourceBytes(previewGo, contain: #"digestPreviewLastfmRejected = "lastfm_rejected""#), true,
                    "预览真实数据: 引擎那一档原因的取值没变")
        let realJSON = NotificationPreview.webhookJSON(event: "weekly_digest", title: "t", body: "b", sentAt: Date(timeIntervalSince1970: 0),
                                     data: realResult?.stats, period: NotificationPreview.WebhookPeriod(from: "x", to: "y", topN: 3))
        let realData = ((try? JSONSerialization.jsonObject(with: Data(realJSON.utf8))) as? [String: Any])?["data"] as? [String: Any]
        expectEqual([realData?["from"] as? String, realData?["source"] as? String], ["2026-10-11", "lastfm"], "预览真实数据: Webhook data 用这一期的日期")
        expectEqual(realData?["cover_url"] != nil && realData?["link"] != nil && realData?["duration_estimated"] as? Bool == true, true,
                    "预览真实数据: Webhook data 带封面、链接、估算标记")
        let previewReq = (try? JSONSerialization.jsonObject(with: NotificationTest.previewBody(id: "q", kind: .weekly))) as? [String: String]
        expectEqual(previewReq, ["id": "q", "preview": "weekly"], "预览真实数据: 请求格式同引擎 notifyTestRequest.Preview")
        var cut = NotificationPreview.sample(.weekly)
        cut.truncated = true
        expectEqual(NotificationPreview.summaryLine(cut), "共播放 286 次以上（记录太多，只统计了最近这些） · 约 17 小时 52 分", "预览真实数据: 记录被截断时同引擎")

        // 自定义推送内容(15 章决策 84):同一份模板渲染出来跟引擎逐字一样(共用样例 template.json,引擎 digesttemplate_test.go 读同一份)。
        let templateSample = (try? Data(contentsOf: samples.appendingPathComponent("template.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let templateCases = templateSample["cases"] as? [[String: Any]] ?? []
        expectEqual(templateCases.count >= 4, true, "推送内容: 共用样例里有用例")
        for c in templateCases {
            let kind = NotificationPreview.Kind(rawValue: c["kind"] as? String ?? "") ?? .daily
            let n = c["top_n"] as? Int ?? 3
            let name = c["name"] as? String ?? ""
            let defTitle = kind == .daily ? preview["daily_title"] as? String ?? "" : preview["weekly_title"] as? String ?? ""
            let tpl = DigestTemplate.resolved(title: c["title"] as? String, body: c["body"] as? String)
            let out = tpl.render(defaultTitle: defTitle, defaultBody: NotificationPreview.body(NotificationPreview.sample(kind), topN: n), stats: NotificationPreview.sample(kind), topN: n)
            expectEqual(out.title, c["want_title"] as? String ?? "", "推送内容: \(name) 标题同引擎")
            expectEqual(out.body, c["want_body"] as? String ?? "", "推送内容: \(name) 正文同引擎")
        }
        expectEqual(DigestTemplate.resolved(title: " {title} ", body: "{body}\r\n").isCustom, false, "推送内容: 跟默认一样不算自定义")
        expectEqual(DigestTemplate.resolved(title: "{title}", body: "嗨\n{body}"), DigestTemplate(title: "", body: "嗨\n{body}"),
                    "推送内容: 只改正文时标题存空")
        expectEqual(DigestTemplate.renderText("{{plays}} {Plays} {plays", values: ["plays": "3"]), "{3} {Plays} {plays",
                    "推送内容: 只认 {小写字母和下划线},别的原样")
        let repoRoot = samples.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let goTemplate = (try? String(contentsOf: repoRoot.appendingPathComponent("lyrimuse-engine/digesttemplate.go"), encoding: .utf8)) ?? ""
        let goNames = goTemplate.components(separatedBy: "var digestPlaceholderNames = []string{").dropFirst().first?
            .components(separatedBy: "}").first ?? ""
        let goList = goNames.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            .filter { !$0.isEmpty }
        expectEqual(goList, DigestTemplate.placeholders, "推送内容: 占位符两边一致、顺序一致")
        // 编辑器(15 章决策 89):拆开默认正文、插到光标处、认不出的占位符。
        let daily = NotificationPreview.sample(.daily)
        expectEqual(DigestTemplate(body: DigestTemplate.expandedDefaultBody())
                        .render(defaultTitle: "t", defaultBody: NotificationPreview.body(daily, topN: 3), stats: daily, topN: 3).body,
                    NotificationPreview.body(daily, topN: 3), "推送内容编辑器: 拆开默认正文渲染出来跟默认正文一样(日报样例)")
        expectEqual([TPL.insertionText(for: "plays", before: "}", after: nil), TPL.insertionText(for: "plays", before: "a", after: nil),
                     TPL.insertionText(for: "plays", before: "了", after: nil), TPL.insertionText(for: "plays", before: nil, after: nil),
                     TPL.insertionText(for: "plays", before: " ", after: "x")],
                    [" {plays}", " {plays}", "{plays}", "{plays}", "{plays}"],
                    "推送内容编辑器: 行内占位符跟在英文、数字或别的占位符后面补空格,中文后面不补")
        expectEqual([TPL.insertionText(for: "top_artists", before: "x", after: nil), TPL.insertionText(for: "top_artists", before: "\n", after: "\n"),
                     TPL.insertionText(for: "body", before: nil, after: "x")],
                    ["\n{top_artists}\n", "{top_artists}", "{body}\n"],
                    "推送内容编辑器: 多行占位符单独占一行,插完光标在新的一行")
        expectEqual(TPL.tokens(in: "嗨{plays}{Plays}{play}🎧{top_artist}").map { [$0.name, $0.known ? "1" : "0", "\($0.range.location)"] },
                    [["plays", "1", "1"], ["play", "0", "15"], ["top_artist", "1", "23"]],
                    "推送内容编辑器: 找占位符的位置按 UTF-16 算(给 NSTextView 上色),大写的不算")
        expectEqual(TPL.unknownPlaceholders(in: "{play} {plays} {play} {abc}"), ["play", "abc"], "推送内容编辑器: 认不出的去重、按顺序")

        // 真实预览缓存:数据源、每类列几名、每日报告推哪一天任一样变了就换键,不拿旧结果(引擎缓存键同一组输入)。
        let base = NotificationPreview.previewCacheKey(.daily, source: "", topN: 3, pushMinutes: 22 * 60)
        expectEqual(base == NotificationPreview.previewCacheKey(.daily, source: "", topN: 3, pushMinutes: 13 * 60), true,
                    "预览缓存: 同是推当天的两个推送时间共用一份")
        expectEqual(base == NotificationPreview.previewCacheKey(.daily, source: "", topN: 5, pushMinutes: 22 * 60), false, "预览缓存: 每类列几名进键")
        expectEqual(base == NotificationPreview.previewCacheKey(.daily, source: "lastfm", topN: 3, pushMinutes: 22 * 60), false, "预览缓存: 数据源进键")
        expectEqual(base == NotificationPreview.previewCacheKey(.daily, source: "", topN: 3, pushMinutes: 8 * 60), false,
                    "预览缓存: 推当天还是前一天进键")
        expectEqual(base == NotificationPreview.previewCacheKey(.weekly, source: "", topN: 3, pushMinutes: 22 * 60), false, "预览缓存: 日报周报分开")
        expectEqual(NotificationPreview.previewCacheKey(.weekly, source: "", topN: 3, pushMinutes: 8 * 60)
                    == NotificationPreview.previewCacheKey(.weekly, source: "", topN: 3, pushMinutes: 22 * 60), true, "预览缓存: 周报不看推送时间")
        let previewCard = (try? String(contentsOf: repoRoot.appendingPathComponent("lyrimuse/Sources/lyrimuse/Settings/NotificationPreviewCard.swift"),
                                       encoding: .utf8)) ?? ""
        let loader = sourceBody("enum NotificationPreviewLoader {", in: previewCard)
        expectEqual(sourceHas(loader, "cache[cacheKey(kind)]") && sourceHas(loader, "cache[key] = (Date(), state)")
                    && sourceHas(loader, "NotificationPreview.previewCacheKey(kind, source: source, topN: features.digestTopN, pushMinutes: features.digestPushMinutes, lang: .ui)")
                    && !sourceHas(loader, "cache[kind]"), true,
                    "预览缓存(契约): App 侧按 previewCacheKey 取、存")
        // 12 章决策 120:封面先同步查解码缓存,命中时第一帧就是封面;AsyncImage 每次出现都从空白开始,会先闪渐变占位。
        let coverView = sourceBody("private struct NotificationCoverImage", in: previewCard)
        expectEqual(!sourceHas(previewCard, "AsyncImage(")
                    && sourceHas(sourceBody("fileprivate func cover(", in: previewCard), "NotificationCoverImage(url: URL(string: stats.coverURL)")
                    && sourceHas(coverView, "_image = State(initialValue: url.flatMap { ImageMemoryCache.shared.image(for: $0, variant: .original) })"), true,
                    "推送预览封面(契约): 构造时同步取内存缓存,不用 AsyncImage")
        expectEqual(sourceHas(coverView, "let loaded = await ImageMemoryCache.shared.load(url, variant: .original)\n"
                              + "guard !Task.isCancelled else { return }\nif image !== loaded { image = loaded }")
                    && !sourceHas(coverView, "guard let loaded"), true,
                    "推送预览封面(契约): 换了一种通知、新封面取不到时换回占位,不留着上一种的封面(见 03 章决策 75)")
    }

    // ---- 推送提醒第二期:按档选渠道、推送时间、每类列出(15 章决策 72;默认渠道已去掉,见 15 章决策 76;静默时段换成推送时间,见 15 章决策 77)----
    do {
        print("\n== 推送提醒第二期 ==")
        let a = C(id: "a", platform: "telegram", url: "1:x", chatID: "1")
        let b = C(id: "b", platform: "bark", url: "https://api.day.app/k")
        let c = C(id: "c", platform: "ntfy", url: "https://ntfy.sh/t")
        expectEqual(NotificationRouting.digestEvents, ["daily_digest", "weekly_digest", "monthly_digest", "yearly_digest"], "按事件选渠道: 四档事件名")

        // 加渠道:新渠道四档都推。没选过渠道的几档(没有键 = 全部)不用写;选过的几档把它加到末尾。
        var step = NotificationRouting.adding(a, to: [], routes: [:])
        expectEqual(step.routes, [:], "加渠道: 第一个渠道不写路由(没有键 = 全部)")
        step = NotificationRouting.adding(b, to: step.channels, routes: ["weekly_digest": ["a"]])
        expectEqual(step.routes, ["weekly_digest": ["a", "b"]], "加渠道: 选过渠道的那一档加上新渠道,没选过的几档不动(本来就是全部)")
        expectEqual(step.channels.map(\.id), ["a", "b"], "加渠道: 排在最后")
        let explicit: NotificationRouting.Routes = ["daily_digest": ["b"], "weekly_digest": ["a"], "monthly_digest": ["a", "b"], "yearly_digest": ["a"]]
        step = NotificationRouting.adding(c, to: step.channels, routes: explicit)
        expectEqual(step.routes, ["daily_digest": ["b", "c"], "weekly_digest": ["a", "c"], "monthly_digest": ["a", "b", "c"], "yearly_digest": ["a", "c"]],
                    "加渠道: 四档都选过渠道时,新渠道加进每一档")
        var aRenamed = step.channels[0]
        aRenamed.name = "改名"
        expectEqual(NotificationRouting.updating(aRenamed, in: step.channels).map(\.name), ["改名", "", ""], "改渠道: 原地替换")

        // 删渠道:从各档拿掉,空了的档删掉键(回到全部渠道)。
        let removed = NotificationRouting.removing(id: "b", from: step.channels, routes: ["daily_digest": ["b"], "weekly_digest": ["a", "b"], "milestone": ["b", "c"]])
        expectEqual(removed.routes, ["weekly_digest": ["a"], "milestone": ["c"]], "删渠道: 拿掉它的 id,空了的那档删掉键")
        expectEqual(removed.channels.map(\.id), ["a", "c"], "删渠道: 渠道列表里去掉")

        // 下拉:没有键 = 全选;至少留一个;勾满了删掉键;列表按渠道顺序。
        let chs = [a, b, c]
        expectEqual(NotificationRouting.selectedIDs(event: "daily_digest", channels: chs, routes: [:]), ["a", "b", "c"], "下拉: 没有键 = 全部勾着")
        expectEqual(NotificationRouting.selectedIDs(event: "daily_digest", channels: chs, routes: ["daily_digest": ["c", "gone"]]), ["c"],
                    "下拉: 已删除的 id 不算勾着")
        var routes = NotificationRouting.toggling("b", event: "daily_digest", channels: chs, routes: [:])
        expectEqual(routes, ["daily_digest": ["a", "c"]], "下拉: 从全部里取消一个")
        routes = NotificationRouting.toggling("a", event: "daily_digest", channels: chs, routes: routes)
        expectEqual(NotificationRouting.toggling("c", event: "daily_digest", channels: chs, routes: routes), routes, "下拉: 最后一个勾着的取消不了")
        routes = NotificationRouting.toggling("b", event: "daily_digest", channels: chs, routes: routes)
        expectEqual(routes, ["daily_digest": ["b", "c"]], "下拉: 勾上的按渠道顺序写")
        expectEqual(NotificationRouting.toggling("a", event: "daily_digest", channels: chs, routes: routes), [:], "下拉: 勾满了删掉键(= 全部渠道)")
        expectEqual(NotificationRouting.showsChoice(channelCount: 1), false, "下拉 / 默认: 一个渠道时不出现")

        // 全局快捷键暂停:菜单跟踪、录制快捷键各管各的,都撤了才恢复。
        var pause = HotkeyPause()
        pause.set(.recording, paused: true)
        pause.set(.menuTracking, paused: true)
        pause.set(.menuTracking, paused: false)
        expectEqual(pause.enabled, false, "快捷键暂停: 录制中开关一次菜单,菜单收起不提前恢复快捷键")
        pause.set(.recording, paused: false)
        expectEqual(pause.enabled, true, "快捷键暂停: 录制也结束了才恢复")
        var bOff = b
        bOff.enabled = false
        expectEqual(NotificationRouting.noneDeliverable(event: "daily_digest", channels: [a, bOff], routes: ["daily_digest": ["b"]]), true,
                    "下拉: 勾着的渠道都停用了 → 这一档实际不推,要提示")
        expectEqual(NotificationRouting.noneDeliverable(event: "daily_digest", channels: [a, bOff], routes: [:]), false,
                    "下拉: 全部渠道里还有启用且填齐的就照常")
        expectEqual(NotificationRouting.showsChoice(channelCount: 2), true, "下拉 / 默认: 两个渠道起出现")

        // 下拉上的字。
        expectEqual(NotificationRouting.label(selectedNames: ["Telegram", "Bark"], total: 2), .all, "下拉文字: 全选写「全部渠道」")
        expectEqual(NotificationRouting.label(selectedNames: [], total: 2), .all, "下拉文字: 没勾(没有键)写「全部渠道」")
        expectEqual(NotificationRouting.label(selectedNames: ["Telegram"], total: 2), .names("Telegram"), "下拉文字: 一个写名字")
        expectEqual(NotificationRouting.label(selectedNames: ["TG", "Bark"], total: 3), .names("TG、Bark"), "下拉文字: 放得下用「、」连")
        expectEqual(NotificationRouting.label(selectedNames: ["Telegram", "Bark · 我的 iPhone"], total: 3), .firstOfMany(first: "Telegram", count: 2),
                    "下拉文字: 放不下写「X 等 N 个」")
        expectEqual(NotificationRouting.label(selectedNames: ["一个特别特别特别长的渠道名字"], total: 3), .names("一个特别特别特别长的渠道名字"),
                    "下拉文字: 只有一个时照写名字(界面上截尾)")

        // 推送时间:缺失、写坏按 22:00;时刻解析跟引擎 parseClockMinutes 同一口径;中午以后推当天、之前推前一天;时区写法。
        expectEqual([nil, "", "7:30", "22:00", "24:00", "8:5x", "١٢:٠٠"].map(PT.resolved), [1320, 1320, 450, 1320, 1320, 1320, 1320],
                    "推送时间: HH:MM 解析,缺失和写坏的按 22:00")
        expectEqual([PT.clockText(450), PT.clockText(-1), PT.clockText(1440 + 61)], ["07:30", "23:59", "01:01"], "推送时间: 落盘写 HH:MM 补零")
        expectEqual([11 * 60 + 59, 12 * 60, 22 * 60].map(PT.dailyCoversSameDay), [false, true, true], "推送时间: 中午以后推当天,之前推前一天")
        let probe = Date(timeIntervalSince1970: 1_800_000_000)
        expectEqual([TimeZone(identifier: "Asia/Shanghai")!, TimeZone(identifier: "Asia/Kolkata")!, TimeZone(identifier: "America/New_York")!]
                        .map { PT.timeZoneText($0, at: probe) },
                    ["GMT+8 · Asia/Shanghai", "GMT+5:30 · Asia/Kolkata", "GMT-5 · America/New_York"], "推送时间: 时区写成 GMT 偏移 + 时区名(冬令时)")

        // 每类列出:缺失 3,越界夹回 1～10(同引擎 resolveDigestTopN)。
        expectEqual([nil, 0, -3, 1, 7, 10, 11, 99].map(DigestTopN.resolved), [3, 1, 1, 1, 7, 10, 10, 10], "每类列出: 缺失 3、夹回 1～10")
    }

    // ---- 导入字体(CustomFontFile)----
    do {
        for (name, want) in [("a.ttf", true), ("B.OTF", true), ("c.Ttf", true), ("d.ttc", false),
                             ("e.txt", false), ("noext", false), ("f.ttf.zip", false)] {
            expectEqual(F.isSupported(URL(fileURLWithPath: "/tmp/\(name)")), want, "导入字体: \(name) 收不收")
        }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrimuse-selftest-font-\(ProcessInfo.processInfo.processIdentifier).ttf")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try? Data("not a font".utf8).write(to: tmp)
        expectEqual(F.familyName(ofFontAt: tmp), nil, "导入字体: 改了扩展名的非字体文件认不出族名(导入时报「不是有效字体」)")
        let arial = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Arial.ttf")
        if FileManager.default.fileExists(atPath: arial.path) {
            expectEqual(F.familyName(ofFontAt: arial), "Arial", "导入字体: 真字体读得出族名(只读文件、不注册)")
        }
        expectEqual(F.importSummary(failed: 0, total: 3), .allImported, "导入字体: 全部成功不提示")
        expectEqual(F.importSummary(failed: 3, total: 3), .allFailed, "导入字体: 全部失败说「不是有效字体」")
        expectEqual(F.importSummary(failed: 1, total: 1), .allFailed, "导入字体: 只选一个且失败也算全部失败")
        expectEqual(F.importSummary(failed: 2, total: 5), .someFailed(2), "导入字体: 部分失败报失败个数")
        expectEqual(F.importSummary(failed: 2, total: 2, unreadable: 2), .allUnreadable, "导入字体: 全是读不到文件时说读不到,不说「不是字体」")
        expectEqual(F.importSummary(failed: 2, total: 2, unreadable: 1), .allFailed, "导入字体: 混着不是字体的,仍说「不是有效字体」")
        expectEqual(F.importSummary(failed: 1, total: 3, unreadable: 1), .someFailed(1), "导入字体: 部分失败照旧报个数")

        // 选中的字体此刻在不在
        expectEqual(F.isMissing("", available: []), false, "字体未安装: 跟随系统字体永远可用")
        expectEqual(F.isMissing("Lato", available: ["Lato", "Arial"]), false, "字体未安装: 在可用列表里")
        expectEqual(F.isMissing("Lato", available: ["Arial"]), true, "字体未安装: 换机后没带过来 / 删掉了")
        expectEqual(F.availableFamilyNames().contains("Helvetica"), true, "字体未安装: 实时族名列表里有系统字体")

        // 同一族几个文件归成一行
        let grouped = F.groupByFamily([(fileName: "Lato-Bold.ttf", family: "Lato"), (fileName: "b.otf", family: "abc"),
                                       (fileName: "Lato-Regular.ttf", family: "Lato")])
        expectEqual(grouped.map(\.family), ["abc", "Lato"], "导入字体: 按族名归并、不区分大小写排序")
        expectEqual(grouped.last?.fileNames, ["Lato-Bold.ttf", "Lato-Regular.ttf"], "导入字体: 同族文件归在一行")

        // 导入与删除的源码契约
        let settingsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        let store = (try? String(contentsOf: settingsDir.appendingPathComponent("Settings/CustomFontStore.swift"), encoding: .utf8)) ?? ""
        let picker = (try? String(contentsOf: settingsDir.appendingPathComponent("UI/FontFamilyPicker.swift"), encoding: .utf8)) ?? ""
        expectEqual(store.isEmpty || picker.isEmpty, false, "导入字体(契约): 读到源码")
        let importBody = store.components(separatedBy: "func importFont(from url: URL) throws {").dropFirst().first ?? ""
        let copyAt = importBody.range(of: "try fm.copyItem(at: url, to: staging)")?.lowerBound
        let unregisterAt = importBody.range(of: "unregister(dest)")?.lowerBound
        expectEqual(copyAt != nil && unregisterAt != nil && copyAt! < unregisterAt!, true,
                    "导入字体(契约): 先复制到临时文件并校验,通过后才动旧的那份")
        for field in ["fontFamilyName", "notchFontFamilyName", "menuBarLyricsFontFamily",
                      "lyricsWindowFontFamily", "lyricsWindowMiniFontFamily"] {
            expectEqual(store.contains("if settings.\(field) == font.familyName { settings.\(field) = \"\" }"), true,
                        "删除字体(契约): \(field) 仍指向删掉的族时退回系统字体")
        }
        // 歌词窗口读音 / 译文的空串是跟随正文(`LyricsWindowSubLineStyle.fontFamily`)。
        for field in ["lyricsWindowRomanizationFontFamily", "lyricsWindowTranslationFontFamily"] {
            expectEqual(store.contains("if settings.\(field) == font.familyName { settings.\(field) = \"\" }"), true,
                        "删除字体(契约): \(field) 仍指向删掉的族时退回跟随正文")
        }
        let removeBody = sourceBody("func remove(_ font: ImportedFont)", in: store)
        let reimportAt = removeBody.range(of: "if self?.isImported(font.familyName) == true {")?.lowerBound
        let resetAt = removeBody.range(of: "settings.fontFamilyName = \"\"")?.lowerBound
        expectEqual(reimportAt != nil && resetAt != nil && reimportAt! < resetAt!, true,
                    "删除字体(契约): 名单读回来之前又导入了同一族,不退五处设置(04 章决策 110)")
        expectEqual(picker.contains("!customFonts.isImported($0) && customFonts.isAvailable($0)"), true,
                    "字体选择器(契约): 系统字体区不重复列导入字体、不列已删掉的族")
        expectEqual(sourceBody("private func refresh(then done:", in: store).contains("Task.detached(priority: .utility)")
                    && store.components(separatedBy: "CustomFontFile.availableFamilyNames()").count == 2
                    && sourceBody("private func refresh(then done:", in: store).contains("CustomFontFile.availableFamilyNames()"), true,
                    "导入字体(契约): 可用族名只在 refresh 的后台任务里读,不在主线程上等 fontd")
        // 「未安装」收在 displayName(for:) 里:几处摘要(编辑台工具栏、菜单栏)跟选择器按钮说同一句话。
        expectEqual(picker.contains("CustomFontStore.shared.isAvailable(family) ? family : String(format: L10n.t(\"%@（未安装）\"), family)"), true,
                    "字体选择器(契约): 选中的族不在时标「未安装」")
        expectEqual(picker.contains("private var currentLabel: String { Self.displayName(for: selection) }"), true,
                    "字体选择器(契约): 按钮文字跟各处摘要走同一个 displayName")
    }

    // ---- Apple Music 令牌文件:到期、被拒、老文件 ----
    do {
        let fileDate = Date(timeIntervalSince1970: 1_700_000_000)
        func parse(_ json: String) -> AppleMusicTokenFile.Info? { AppleMusicTokenFile.parse(Data(json.utf8), fileDate: fileDate) }
        let base = parse(#"{"media_user_token":"t","storefront":"cn","saved_at":1800000000}"#)
        expectEqual(base?.storefront, "cn", "Apple Music 令牌: 店面")
        expectEqual(base?.expiresAt, Date(timeIntervalSince1970: 1_800_000_000 + AppleMusicTokenFile.tokenLifetime), "Apple Music 令牌: 没有 cookie 过期时刻时按保存时间 + 6 个月")
        expectEqual(base?.rejected, false, "Apple Music 令牌: 没被拒")
        expectEqual(parse(#"{"media_user_token":"t","saved_at":1800000000,"expires_at":1801000000}"#)?.expiresAt,
                    Date(timeIntervalSince1970: 1_801_000_000), "Apple Music 令牌: cookie 自带的过期时刻优先")
        expectEqual(parse(#"{"media_user_token":"t"}"#)?.savedAt, fileDate,
                    "Apple Music 令牌: 老文件没有 saved_at 时用文件修改时间,不按「现在」起算")
        expectEqual(parse(#"{"media_user_token":"t","saved_at":1800000000,"rejected_at":1800000500}"#)?.rejected, true,
                    "Apple Music 令牌: 保存之后被拒过 = 失效")
        expectEqual(parse(#"{"media_user_token":"t","saved_at":1800000000,"rejected_at":1799999000}"#)?.rejected, false,
                    "Apple Music 令牌: 被拒早于这次保存(重连之前的事)不算")
        expectEqual(parse(#"{"media_user_token":"  "}"#) == nil && parse("oops") == nil, true, "Apple Music 令牌: 没有令牌 = 未连接")
        // 引擎的观察记在它自己的状态文件里,按令牌指纹认;令牌文件只由 App 写。
        expectEqual(AppleMusicTokenFile.fingerprint(" test-token\n"), "4c5dc9b7708905f7",
                    "Apple Music 令牌: 指纹跟引擎 applemusicTokenFingerprint 一致")
        expectEqual(AppleMusicTokenFile.engineStatusFileName, "lyrimuse-applemusic-status.json", "Apple Music 令牌: 状态文件名跟引擎一致")
        let fp = AppleMusicTokenFile.fingerprint("t")
        let noSF = #"{"media_user_token":"t","storefront":"","saved_at":1800000000}"#
        func merged(_ token: String, _ status: String) -> AppleMusicTokenFile.Info? {
            AppleMusicTokenFile.parse(Data(token.utf8), fileDate: fileDate, engineStatus: Data(status.utf8))
        }
        expectEqual(merged(noSF, #"{"token_fp":"\#(fp)","storefront":"jp"}"#)?.storefront, "jp",
                    "Apple Music 令牌: 令牌文件没记店面时用引擎问到的")
        expectEqual(merged(noSF, #"{"token_fp":"0000000000000000","storefront":"jp"}"#)?.storefront, "",
                    "Apple Music 令牌: 别的令牌的观察不算")
        expectEqual(merged(#"{"media_user_token":"t","storefront":"cn","saved_at":1800000000}"#,
                           #"{"token_fp":"\#(fp)","storefront":"jp"}"#)?.storefront, "cn",
                    "Apple Music 令牌: 令牌文件里有店面以它为准")
        expectEqual(merged(noSF, #"{"token_fp":"\#(fp)","rejected_at":1800000500}"#)?.rejected, true,
                    "Apple Music 令牌: 引擎在这次登录之后被拒 = 失效")
        expectEqual(merged(noSF, #"{"token_fp":"\#(fp)","rejected_at":1799999000}"#)?.rejected, false,
                    "Apple Music 令牌: 被拒早于这次登录(同一份令牌重新登录过)不算")
        expectEqual(merged(noSF, #"{"token_fp":"0000000000000000","rejected_at":1800000500}"#)?.rejected, false,
                    "Apple Music 令牌: 别的令牌被拒不算")
        expectEqual(merged(noSF, "oops")?.storefront, "", "Apple Music 令牌: 状态文件坏了当没有")
        let payload = AppleMusicTokenFile.payload(token: "t", storefront: "", savedAt: Date(timeIntervalSince1970: 10), expiresAt: nil)
        expectEqual(payload["expires_at"] == nil && payload["saved_at"] as? Int == 10, true, "Apple Music 令牌: cookie 没带过期时刻就不写 expires_at")

        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings/AppleMusicConnection.swift")
        let conn = (try? String(contentsOf: src, encoding: .utf8)) ?? ""
        let connectBody = conn.components(separatedBy: "public func connect() {").dropFirst().first ?? ""
        let clearAt = connectBody.range(of: "Self.clearAppleWebsiteData {")?.lowerBound
        let controllerAt = connectBody.range(of: "AppleMusicLoginWindowController(tokenURL:")?.lowerBound
        expectEqual(clearAt != nil && controllerAt != nil && clearAt! < controllerAt!, true,
                    "Apple Music 连接(契约): 先清掉旧登录态、清完才开登录窗(不然重连读回旧令牌)")
        expectEqual(conn.contains("attributes: [.posixPermissions: 0o600]") && conn.contains("rename(tmp.path, url.path)"), true,
                    "Apple Music 连接(契约): 凭据文件从创建起就是 0600")
        expectEqual(conn.contains("expiresAt: tokenCookie.expiresDate"), true, "Apple Music 连接(契约): 记下 cookie 自带的过期时刻")
        expectEqual(conn.contains("engineStatus: FileIO.read(Self.engineStatusURL)"), true,
                    "Apple Music 连接(契约): 读令牌时把引擎的状态文件一起读进来")
    }

    // ---- Last.fm 响应在后台线程解析(源码契约) ----
    // 上一期周榜不限条数,近一年能有几 MB;LastfmStatsService 在主线程上,解析不能留在 requestDetailed 里。
    do {
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings/LastfmStatsService.swift")
        let service = (try? String(contentsOf: src, encoding: .utf8)) ?? ""
        let body = sourceBody("private func requestDetailed(method:", in: service)
        expectEqual(body.isEmpty, false, "Last.fm 解析(契约): 读到 requestDetailed")
        expectEqual(body.contains("try await Self.decodeJSONObject(data)")
                    && !body.contains("JSONSerialization.jsonObject(with: data)"), true,
                    "Last.fm 解析(契约): 响应交给后台线程解析,不在主线程上解")
        expectEqual(service.contains("private nonisolated static func decodeJSONObject(_ data: Data) async throws")
                    && service.contains("Task.detached(priority: .userInitiated)"), true,
                    "Last.fm 解析(契约): decodeJSONObject 在 detached 任务里解")
    }

    // ---- 配置包自报的导出时间 / 机器名(ConfigExportMetadata)----
    do {
        let at = Date(timeIntervalSince1970: 1_790_000_000)
        let bundle: [String: Any] = [M.exportedAtKey: M.exportedAtString(at), M.deviceNameKey: "我的 MacBook", "version": 3]
        let data = (try? JSONSerialization.data(withJSONObject: bundle)) ?? Data()
        let back = M.read(data)
        expectEqual(back.exportedAt, at, "配置包信息: 写出去的导出时间原样读得回来")
        expectEqual(back.deviceName, "我的 MacBook", "配置包信息: 机器名原样读回")
        let noMeta = M.read(Data(#"{"version":3}"#.utf8))
        expectEqual(noMeta.exportedAt == nil && noMeta.deviceName == nil, true, "配置包信息: 老包没有这两个字段就都是空")
        expectEqual(M.read(Data(#"{"exportedAt":"昨天"}"#.utf8)).exportedAt, nil, "配置包信息: 时间格式不对读成空,不抛错")
        expectEqual(M.read(Data(#"{"exportedAt":123}"#.utf8)).exportedAt, nil, "配置包信息: 类型不对读成空")
        let junk = M.read(Data("not json".utf8))
        expectEqual(junk.exportedAt == nil && junk.deviceName == nil, true, "配置包信息: 不是 JSON 也不抛错")
        expectEqual(M.read(Data(#"["exportedAt"]"#.utf8)).deviceName, nil, "配置包信息: 顶层不是对象读成空")
    }

    // ---- 系统语言(SystemLanguage):AppleLocale 取法与引擎共用样例 / 退路 / 配置包进出 / 接线 ----
    do {
        let samplesURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("shared/testdata/system-language.json")
        let samples = (try? Data(contentsOf: samplesURL))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: String]] } ?? []
        expectEqual(samples.count >= 8, true, "系统语言: 读得到 shared/testdata/system-language.json")
        for s in samples {
            let raw = s["apple_locale"] ?? "", want = s["want"] ?? ""
            expectEqual(SystemLanguage.appleLocaleLanguage(raw), want, "系统语言(与引擎共用样例): \(raw.debugDescription) → \(want)")
        }
        expectEqual(SystemLanguage.featuresKey, "system_language", "系统语言: 键名与引擎 features.go 的 json 标签一致")
        expectEqual(SystemLanguage.code(appleLocale: "zh_CN", preferredLanguages: ["en-US"]), "zh", "系统语言: AppleLocale 优先于首选语言")
        expectEqual(SystemLanguage.code(appleLocale: nil, preferredLanguages: ["ja-JP", "en"]), "ja", "系统语言: 没有 AppleLocale 退回首选语言第一项")
        expectEqual(SystemLanguage.code(appleLocale: " ", preferredLanguages: ["zh-Hans-CN"]), "zh", "系统语言: AppleLocale 是空白同样退回首选语言")
        expectEqual(SystemLanguage.code(appleLocale: nil, preferredLanguages: []), "en", "系统语言: 都没有兜底 en")
        expectEqual([SystemLanguage.code(appleLocale: nil, preferredLanguages: ["yue-Hant-HK"]), SystemLanguage.code(appleLocale: nil, preferredLanguages: ["yue-Hans-CN"]),
                     SystemLanguage.code(appleLocale: "yue-Hant_HK", preferredLanguages: ["en"])], ["zh-hant", "zh-hans", "zh-hant"],
                    "系统语言: 粤语按写的汉字归中文(首选语言退路与 AppleLocale 同一套)")
        expectEqual(SystemLanguage.current().isEmpty, false, "系统语言: 本机读得出一个值")
        let features: [String: Any] = ["lyrics_translation_language": "auto", SystemLanguage.featuresKey: "ja", "players": ["auto"]]
        let exported = SystemLanguage.strippingForExport(features) as? [String: Any]
        expectEqual(exported?[SystemLanguage.featuresKey] == nil && exported?["players"] != nil, true, "系统语言: 导出配置包时去掉,别的键留着")
        expectEqual((SystemLanguage.localizingForImport(features, local: "de") as? [String: Any])?[SystemLanguage.featuresKey] as? String, "de",
                    "系统语言: 导入时换成本机的值")
        expectEqual((SystemLanguage.localizingForImport(["players": ["auto"]], local: "de") as? [String: Any])?[SystemLanguage.featuresKey] as? String, "de",
                    "系统语言: 老配置包没有这个键,导入时补上本机的值")
        expectEqual(SystemLanguage.strippingForExport("x") as? String, "x", "系统语言: features 段不是对象原样返回")

        let settingsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings")
        func source(_ name: String) -> String {
            (try? String(contentsOf: settingsDir.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        let store = source("FeatureSettingsStore.swift")
        let portability = source("ConfigPortability.swift")
        let packRow = source("LanguagePackRow.swift")
        // 语言包读数复查:全零、比上次发布的少都先不发布、过几秒再读;进程里头一次读先发布再复查;别的直接发布。
        expectEqual(LanguagePackRecheck.plan(listed: 0, installed: 0, lastPublishedInstalled: nil), .publish,
                    "翻译语言包: 一个都没列出来时照实发布")
        expectEqual(LanguagePackRecheck.plan(listed: 19, installed: 0, lastPublishedInstalled: 10), .recheckWithoutPublishing,
                    "翻译语言包: 全零先不信")
        expectEqual(LanguagePackRecheck.plan(listed: 19, installed: 0, lastPublishedInstalled: nil), .recheckWithoutPublishing,
                    "翻译语言包: 头一次读就全零同样先不信")
        expectEqual(LanguagePackRecheck.plan(listed: 19, installed: 4, lastPublishedInstalled: nil), .publishThenRecheck,
                    "翻译语言包: 进程里头一次读(冷启动可能少报)先发布、再复查")
        expectEqual(LanguagePackRecheck.plan(listed: 19, installed: 4, lastPublishedInstalled: 10), .recheckWithoutPublishing,
                    "翻译语言包: 比上次发布的少先不发布,复查")
        expectEqual(LanguagePackRecheck.plan(listed: 19, installed: 10, lastPublishedInstalled: 10), .publish,
                    "翻译语言包: 跟上次一样直接发布")
        expectEqual(LanguagePackRecheck.plan(listed: 19, installed: 11, lastPublishedInstalled: 10), .publish,
                    "翻译语言包: 刚下载完多了一个直接发布")
        expectEqual(LanguagePackRecheck.plan(listed: 18, installed: 3, lastPublishedInstalled: 9, sameTarget: false), .publishThenRecheck,
                    "翻译语言包: 换了目标语言,上一个目标的已装数不拿来比,先发布这一轮")
        expectEqual(sourceHas(packRow, "LanguagePackRecheck.plan(")
                    && sourceHas(packRow, "sameTarget: last?.target == targetCode")
                    && sourceHas(packRow, "if #available(macOS 26.4, *) { return LanguageAvailability(preferredStrategy: .lowLatency) }")
                    && sourceHas(packRow, "await availability().status(from: source, to: target)")
                    && sourceHas(packRow, "let availability = Self.availability()")
                    && !sourceHas(packRow, "await LanguageAvailability().status(from: source, to: target)")
                    && !sourceHas(packRow, ".isReady"), true,
                    "翻译语言包: 读数按复查规则发布,列语言和读状态只看低延迟那一档(同系统设置「翻译语言」),不按编译 SDK 决定的默认档")
        expectEqual(sourceHas(packRow, "if let last = lastPublished, last.target != (targetCode ?? \"\") {\n codes = []\n statuses = [:]\n hasLoaded = false"), true,
                    "翻译语言包: 换了目标语言先收掉旧目标那张表")
        // 回到前台时 refresh 是异步的:转圈要等状态发布出来再收,不在调完 refresh 的同一拍里读旧值。
        expectEqual(sourceHas(packRow, ".onChange(of: downloading.flatMap { store.statuses[$0] }) { _, status in\n if status == .installed {")
                    && !sourceHas(packRow, "store.refresh(target: target)\n if let code = downloading, store.statuses[code] == .installed {"), true,
                    "翻译语言包: 回到前台装好了的语言,等刷新发布之后收掉下载转圈")
        let settingsView = (try? String(contentsOf: settingsDir.deletingLastPathComponent().appendingPathComponent("SettingsView.swift"),
                                        encoding: .utf8)) ?? ""
        expectEqual(sourceHas(packRow, "SettingsEqualColumns(columns: SettingsLanguageTile.columns, spacing: 6)")
                    && sourceHas(packRow, "SettingsLanguageTile(title: name, mark: isDownloading ? .progress : .download)")
                    && sourceHas(settingsView, "SettingsEqualColumns(columns: SettingsLanguageTile.columns, spacing: 6)")
                    && sourceHas(settingsView, "SettingsLanguageTile(title: language.title, mark: on ? .on : .off, detail: language.example)"), true,
                    "语言网格: 「标注读音的语言」(其他文字那几组)和「翻译语言包」用同一个格子、同样的列数")
        expectEqual(store.contains("case systemLanguage = \"\(SystemLanguage.featuresKey)\""), true,
                    "系统语言(契约): features.json 的键名用 SystemLanguage.featuresKey")
        expectEqual(store.contains("systemLanguage = SystemLanguage.current()")
                    && store.contains("systemLanguage: systemLanguage.isEmpty ? nil : systemLanguage"), true,
                    "系统语言(契约): 每次加载读本机,随整份快照写回")
        // 引擎只认文件、不再自己补默认值和跑迁移:加载完跟盘上不一样就当场整份写回,文件不存在也写。
        expectEqual(store.contains("if currentSnapshot != f { writeBack("), true,
                    "功能开关(契约): 加载时缺项 / 旧写法当场整份写回")
        expectEqual(store.contains("if case .missing = document.state {")
                    && store.contains("writeBack(reason: \"missing\")"), true,
                    "功能开关(契约): 文件不存在时把默认值整份写出")
        // 遗留键只读不写:整份写回时它们从文件里删掉。
        if let r = store.range(of: "private var currentSnapshot: FeatureFlagsFile {"),
           let e = store.range(of: "public func syncBrowserPlatformPairs", range: r.upperBound..<store.endIndex) {
            let body = store[r.upperBound..<e.lowerBound]
            expectEqual(["player:", "launchLyrimuseOnMusicOpen:", "lastfmScrobbleArtistMode:", "lastfmScrobbleFirstArtistOnly:"]
                .filter { body.contains($0) }, [], "功能开关(契约): 遗留字段不再写回文件")
        } else {
            expectEqual(true, false, "功能开关(契约): 读不到 currentSnapshot(改名了?)")
        }
        expectEqual(portability.contains("SystemLanguage.strippingForExport(")
                    && portability.contains("SystemLanguage.localizingForImport("), true,
                    "系统语言(契约): 配置包导出时去掉、导入时换成本机的值")
        expectEqual(packRow.contains("raw = features.systemLanguage") && !packRow.contains("Locale.current.language"), true,
                    "系统语言(契约): 语言包那一行按同一个系统语言算目标")
    }

    // ---- SettingsDeepLink ----
    do {
        print("\n== 设置深链 lyrimuse://settings/<路径> ==")
        expectEqual(SettingsDeepLink(path: "/lyrics"), .tab("lyrics"), "设置深链: 顶层分类")
        expectEqual(SettingsDeepLink(path: "/About"), .tab("about"), "设置深链: 大小写不敏感")
        expectEqual(SettingsDeepLink(path: "/account/lastfm"), .account(.lastfm), "设置深链: 账号页")
        expectEqual(SettingsDeepLink(path: "/account/relay/"), .account(.relay), "设置深链: 末尾斜杠照认")
        expectEqual(SettingsDeepLink(path: "/account/discord"), .account(.discord), "设置深链: Discord 页")
        expectEqual(SettingsDeepLink(path: "/software-update"), .softwareUpdate, "设置深链: 软件更新页")
        expectEqual(SettingsDeepLink(path: "/lastfm-suggestions"), .lastfmSuggestions, "设置深链: Last.fm 账号建议页")
        expectEqual(SettingsDeepLink(path: "/labs"), .labs, "设置深链: 实验室总览页")
        expectEqual(SettingsDeepLink(path: "/labs/lyric-plugins"), .lyricPlugins(.list), "设置深链: 自定义歌词来源列表页")
        expectEqual(SettingsDeepLink(path: "/labs/lyric-plugins/add"), .lyricPlugins(.add), "设置深链: 自定义歌词来源添加面板")
        expectEqual(SettingsDeepLink(path: "/labs/lyric-plugins/add-url"), .lyricPlugins(.addAddress), "设置深链: 自定义歌词来源粘贴地址的面板,不带地址")
        expectEqual(SettingsDeepLink.pagePath(of: "/labs/lyric-plugins/add-url"), "/labs/lyric-plugins/add-url", "设置深链: 粘贴地址那一段不当成分段剥掉")
        expectEqual(SettingsDeepLink(path: "/labs/lyric-plugins/com.example.lyrics"), .lyricPlugins(.detail(id: "com.example.lyrics")),
                    "设置深链: 自定义歌词来源详情面板")
        expectEqual(SettingsDeepLink(path: "/labs/lyric-plugins/nodot"), nil, "设置深链: 不像插件 id 的段 → nil")
        expectEqual(SettingsDeepLink.pagePath(of: "/labs/lyric-plugins/com.example.lyrics"), "/labs/lyric-plugins/com.example.lyrics",
                    "设置深链: 详情面板的插件 id 不当分段剥掉")
        expectEqual(SettingsDeepLink(path: ""), nil, "设置深链: 没有路径 → nil(只开窗口)")
        expectEqual(SettingsDeepLink(path: "/account"), nil, "设置深链: 只有 account → nil")
        expectEqual(SettingsDeepLink(path: "/account/spotify"), nil, "设置深链: 不存在的账号 → nil")
        expectEqual(SettingsDeepLink(path: "/lyrics/extra"), nil, "设置深链: 多出来的段 → nil")

        let appDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func appSource(_ name: String) -> String {
            (try? String(contentsOf: appDir.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        let settingsView = appSource("SettingsView.swift")
        expectEqual(settingsView.contains("case " + SettingsDeepLink.tabNames.joined(separator: ", ") + "\n"), true,
                    "设置深链(契约): tabNames 与 SettingsTab 的 case 逐个一致、顺序相同")
        expectEqual(SettingsDeepLink.Account.allCases.allSatisfy { settingsView.contains("case .\($0.rawValue): self = .account(") }, true,
                    "设置深链(契约): 每个账号路径在 App 侧都映射到一个账号页")
        expectEqual(sourceBody("func requestSettings(path: String) {", in: appSource("Settings/AppActions.swift")).contains("SettingsDeepLink(path: SettingsDeepLink.pagePath(of: path)).flatMap(SettingsSidebarItem.init(deepLink:))")
                    && appSource("Settings/DeepLinkRouter.swift").contains("AppActions.shared.openSettings(path: path)"), true,
                    "设置深链(契约): URL 回调按路径翻页(带分段时先去掉分段)")
    }

    // ---- 侧栏「关联平台」:ListenBrainz、Discord 并成一行,点哪个圆标进哪个平台页,点别处进上次停留的那个(见 14 章决策 317、318) ----
    do {
        print("\n== 侧栏「关联平台」 ==")
        expectEqual(LinkedPlatforms.alertIndex([.connected, .notConnected]), nil, "关联平台提示: 连着或没连都不挂")
        expectEqual(LinkedPlatforms.alertIndex([]), nil, "关联平台提示: 没有平台不挂")
        expectEqual(LinkedPlatforms.alertIndex([.degraded, .notConnected]), 0, "关联平台提示: 只有 ListenBrainz 积压就报它(橙)")
        expectEqual(LinkedPlatforms.alertIndex([.connected, .actionNeeded]), 1, "关联平台提示: 只有 Discord 出问题就报它")
        expectEqual(LinkedPlatforms.alertIndex([.degraded, .actionNeeded]), 1, "关联平台提示: 两个都有时取更严重的(红压过橙,不管谁排前面)")
        expectEqual(LinkedPlatforms.alertIndex([.actionNeeded, .degraded]), 0, "关联平台提示: 红在前面也是报红")
        expectEqual(LinkedPlatforms.alertIndex([.degraded, .degraded]), 0, "关联平台提示: 一样严重取排在前面的")
        expectEqual(LinkedPlatforms.alertIndex([.actionNeeded, .actionNeeded]), 0, "关联平台提示: 都是红也取排在前面的")
        // ListenBrainz 网站上的音乐服务连接造成重复记录:连着、正常时报橙,红和积压照旧,没连不报。
        expectEqual([.notConnected, .connected, .degraded, .actionNeeded].map { LinkedPlatforms.listenBrainzState($0, duplicateHints: 1) },
                    [.notConnected, .degraded, .degraded, .actionNeeded], "关联平台提示: 重复记录只把「连着、正常」降成橙,令牌被拒仍报红")
        expectEqual(LinkedPlatforms.listenBrainzState(.connected, duplicateHints: 0), .connected, "关联平台提示: 没有重复记录照旧绿")
        expectEqual(LinkedPlatforms.alertIndex([LinkedPlatforms.listenBrainzState(.connected, duplicateHints: 2), .actionNeeded]), 1,
                    "关联平台提示: ListenBrainz 重复记录(橙)和 Discord 拒绝连接(红)同时有时报红")
        expectEqual(LinkedPlatforms.alertIndex([LinkedPlatforms.listenBrainzState(.connected, duplicateHints: 1), .connected]), 0,
                    "关联平台提示: 只有 ListenBrainz 重复记录时报它")
        expectEqual(LinkedPlatformState.allCases.filter(\.raisesAlert), [.degraded, .actionNeeded],
                    "关联平台提示: 只有降级(橙)和要动手(红)挂提示,没连不算问题")
        expectEqual(LinkedPlatforms.summary(name: "ListenBrainz", account: "@rob", state: "已连接"), "ListenBrainz · @rob · 已连接",
                    "关联平台悬停说明: 平台 · 账号 · 状态")
        expectEqual([LinkedPlatforms.summary(name: "Discord", account: nil, state: "未连接"), LinkedPlatforms.summary(name: "Discord", account: "", state: "未连接")],
                    ["Discord · 未连接", "Discord · 未连接"], "关联平台悬停说明: 没有账号时省掉中间那段")
        expectEqual(LinkedPlatforms.spacing(expanded: false) < 0 && LinkedPlatforms.spacing(expanded: true) > 0, true, "叠放圆标: 平时互相压一点,弹开时留缝")
        expectEqual(LinkedPlatforms.stackWidth(count: 2, expanded: false), 34, "叠放圆标: 两个 20pt 圆标平时压掉 30%")
        expectEqual(LinkedPlatforms.iconSlotWidth(count: 2), LinkedPlatforms.stackWidth(count: 2, expanded: true), "叠放圆标: 图标位按弹开时留,弹开前后文字不挪")
        expectEqual([LinkedPlatforms.iconSlotWidth(count: 1), LinkedPlatforms.iconSlotWidth(count: 0)], [20, 20], "叠放圆标: 只有一个平台时跟别的行的图标一样宽")
        expectEqual([LinkedPlatforms.slotLeading(count: 1), LinkedPlatforms.slotLeading(count: 2) + LinkedPlatforms.stackInset(count: 2, expanded: false)],
                    [LinkedPlatforms.labelIconInset, LinkedPlatforms.labelIconInset], "叠放圆标: 平时最左边那个圆标跟别的行的图标左对齐")
        expectEqual([LinkedPlatforms.stackInset(count: 2, expanded: true), LinkedPlatforms.stackInset(count: 1, expanded: false)], [0, 0],
                    "叠放圆标: 弹开时贴着图标位左边;只有一个平台时不缩进")
        expectEqual(LinkedPlatforms.slotLeading(count: 2), LinkedPlatforms.labelIconInset - LinkedPlatforms.maxLeftReach,
                    "叠放圆标: 弹开时往左最多伸 maxLeftReach(选中环不碰侧栏选中底色左边),多出来的往右")
        expectEqual(LinkedPlatforms.stackInset(count: 2, expanded: false) + LinkedPlatforms.stackWidth(count: 2, expanded: false) <= LinkedPlatforms.iconSlotWidth(count: 2),
                    true, "叠放圆标: 平时叠着的圆标整个落在图标位里")
        let ringReach = LinkedPlatforms.selectionRingGap + LinkedPlatforms.selectionRingWidth
        let hoverGrowth = LinkedPlatforms.circleSize * (LinkedPlatforms.hoverScale - 1) / 2
        expectEqual(LinkedPlatforms.expandedGap - ringReach - hoverGrowth >= 1, true,
                    "叠放圆标: 弹开间距容得下选中环和相邻那个悬停放大,还留缝(不贴、状态点不压环)")
        expectEqual(LinkedPlatforms.textOffset(count: 2), LinkedPlatforms.slotLeading(count: 2) + LinkedPlatforms.iconSlotWidth(count: 2) + LinkedPlatforms.textGap, "叠放圆标: 文字接在按弹开时留的图标位后面")
        let lists = ["listenbrainz", "discord"]
        expectEqual(LinkedPlatforms.rowTarget(current: nil, remembered: nil, platforms: lists), "listenbrainz",
                    "关联平台点行: 没有记录时进 ListenBrainz(名单第一个)")
        expectEqual(LinkedPlatforms.rowTarget(current: nil, remembered: "discord", platforms: lists), "discord",
                    "关联平台点行: 进上次停留的平台页")
        expectEqual(LinkedPlatforms.rowTarget(current: "listenbrainz", remembered: "discord", platforms: lists), "listenbrainz",
                    "关联平台点行: 正停在平台页时就是这一页(点别处不换页)")
        expectEqual([LinkedPlatforms.rowTarget(current: "lastfm", remembered: "discord", platforms: lists),
                     LinkedPlatforms.rowTarget(current: "lastfm", remembered: nil, platforms: lists)], ["discord", "listenbrainz"],
                    "关联平台点行: 停在名单外的页(Last.fm)不算当前平台")
        expectEqual(LinkedPlatforms.rowTarget(current: nil, remembered: "spotify", platforms: lists), "listenbrainz",
                    "关联平台点行: 记的平台已不在名单里时退回 ListenBrainz")
        expectEqual(LinkedPlatforms.rowTarget(current: nil, remembered: "discord", platforms: [String]()), nil, "关联平台点行: 名单为空时没有去处")
        expectEqual(LinkedPlatforms.lastPlatformKey.hasPrefix("settings:"), true, "关联平台点行: 上次停留的平台是界面状态(settings: 前缀,不进配置导出)")
        let still = LinkedPlatforms.emphasis(index: 0, hovered: nil, selected: false)
        let target = LinkedPlatforms.emphasis(index: 1, hovered: 1, selected: false)
        let other = LinkedPlatforms.emphasis(index: 0, hovered: 1, selected: false)
        expectEqual([still.scale, target.scale, other.scale], [1, LinkedPlatforms.hoverScale, 1], "关联平台圆标: 指针下那个放大,别的不放大")
        expectEqual([still.opacity, target.opacity, other.opacity], [1, 1, LinkedPlatforms.dimmedOpacity], "关联平台圆标: 指针下那个不淡,别的淡下去")
        let selectedTarget = LinkedPlatforms.emphasis(index: 1, hovered: 1, selected: true)
        let selectedOther = LinkedPlatforms.emphasis(index: 0, hovered: 1, selected: true)
        let selectedStill = LinkedPlatforms.emphasis(index: 0, hovered: nil, selected: true)
        expectEqual([selectedTarget.scale, selectedOther.scale, selectedStill.scale], [LinkedPlatforms.hoverScale, 1, 1],
                    "关联平台圆标: 停在平台页时指针下那个照样放大")
        expectEqual([selectedTarget.opacity, selectedOther.opacity, selectedStill.opacity], [1, 1, 1],
                    "关联平台圆标: 停在平台页时另一个圆标不淡,直接点得过去")
        expectEqual([LinkedPlatforms.expanded(selected: true, hovering: false, reduceMotion: false),
                     LinkedPlatforms.expanded(selected: true, hovering: true, reduceMotion: false),
                     LinkedPlatforms.expanded(selected: true, hovering: false, reduceMotion: true)], [true, true, true],
                    "关联平台圆标: 停在平台页(这一行选中)时散开,减弱动态效果开着也散开")
        expectEqual([LinkedPlatforms.expanded(selected: false, hovering: false, reduceMotion: false),
                     LinkedPlatforms.expanded(selected: false, hovering: false, reduceMotion: true)], [false, false],
                    "关联平台圆标: 没停在平台页、指针也不在这一行上时叠放")
        expectEqual([LinkedPlatforms.expanded(selected: false, hovering: true, reduceMotion: false),
                     LinkedPlatforms.expanded(selected: false, hovering: true, reduceMotion: true)], [true, false],
                    "关联平台圆标: 没停在平台页时悬停弹开,减弱动态效果开着时不因悬停弹开")
        expectEqual(LinkedPlatforms.hoverScale > 1 && LinkedPlatforms.dimmedOpacity < 1, true, "关联平台圆标: 放大和变淡都看得出来")
        expectEqual(SettingsDeepLink(path: "/linked-platforms"), .linkedPlatforms, "设置深链: 关联平台照认")
        expectEqual(SettingsDeepLink(path: "/Linked-Platforms/"), .linkedPlatforms, "设置深链: 关联平台大小写不敏感、末尾斜杠照认")
        expectEqual(SettingsDeepLink.pagePath(of: "/linked-platforms/whatever"), "/linked-platforms", "设置深链: 关联平台后面多一段照样认")
        expectEqual(SettingsDeepLink(path: "/account/listenbrainz"), .account(.listenbrainz), "设置深链: ListenBrainz 页的路径不变")

        let appDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func appSource(_ name: String) -> String {
            (try? String(contentsOf: appDir.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        let view = appSource("SettingsView.swift")
        let accounts = appSource("AccountLinkingTab.swift")
        let linked = appSource("Settings/LinkedPlatformsRow.swift")
        let rows = sourceBody("@ViewBuilder private var sidebarSections: some View", in: view)
        expectEqual(!rows.isEmpty && rows.components(separatedBy: "LinkedPlatformsRow(").count - 1 == 1
                        && !sourceBytes(rows, contain: ".listenBrainz") && !sourceBytes(rows, contain: ".discord"), true,
                    "关联平台(契约): 侧栏只剩一行「关联平台」,ListenBrainz、Discord 没有自己的行")
        expectEqual(sourceHas(rows, "LinkedPlatformsRow(current: currentLinkedPlatform, rowTarget: linkedPlatformTarget) { selection = .account($0) } .tag(SettingsSidebarItem.account(linkedPlatformTarget))"),
                    true, "关联平台(契约): 圆标点了进它那一页;这一行的 tag 是点别处进的那一页,停在平台页时这一行亮")
        expectEqual(sourceHas(sourceBody("private var currentLinkedPlatform: AccountDestination?", in: view),
                              "if case .account(let destination)? = selection, destination.livesInLinkedPlatforms { return destination } return nil")
                        && sourceHas(sourceBody("private var linkedPlatformTarget: AccountDestination", in: view),
                                     ".linkedPlatformTarget(current: currentLinkedPlatform, remembered: lastLinkedPlatform)")
                        && sourceHas(view, "@AppStorage(LinkedPlatforms.lastPlatformKey) private var lastLinkedPlatform = \"\"")
                        && sourceHas(view, "if case .account(let destination)? = item, destination.livesInLinkedPlatforms { lastLinkedPlatform = destination.linkedPlatformKey }"),
                    true, "关联平台(契约): 停在哪个平台页就记下它,点别处进记下的那个")
        expectEqual(sourceHas(accounts, "let rememberedPlatform = linkedPlatforms.first { $0.linkedPlatformKey == remembered }")
                        && sourceHas(accounts, "return LinkedPlatforms.rowTarget(current: current, remembered: rememberedPlatform, platforms: linkedPlatforms) ?? .listenBrainz")
                        && sourceHas(accounts, "var linkedPlatformKey: String { SettingsSidebarItem.account(self).deepLinkPath }"),
                    true, "关联平台(契约): 点别处进哪一页按 Core 的 rowTarget 算,记的是平台页的深链路径")
        expectEqual(sourceHas(view, "case .linkedPlatforms: self = .account(.linkedPlatformTarget(current: nil, remembered: UserDefaults.standard.string(forKey: LinkedPlatforms.lastPlatformKey)))"),
                    true, "关联平台(契约): 深链 settings/linked-platforms 进上次停留的平台页,同点那一行")
        let sidebarItem = sourceBody("enum SettingsSidebarItem: Hashable {", in: view)
        let appFiles = (FileManager.default.enumerator(atPath: appDir.path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".swift") }
        expectEqual(!sidebarItem.isEmpty && !sourceBytes(sidebarItem, contain: "linkedPlatforms")
                        && !sourceBytes(sourceBody("var deepLinkPath: String {", in: view), contain: "linkedPlatforms")
                        && !appFiles.isEmpty && appFiles.filter { appSource($0).contains("LinkedPlatformsPage") }.isEmpty
                        && !FileManager.default.fileExists(atPath: appDir.appendingPathComponent("Settings/LinkedPlatformsPage.swift").path),
                    true, "关联平台(契约): 没有总览页(侧栏目的地、深链路径、页面视图都没有)")
        expectEqual(sourceHas(sourceBody("private var sidebarSelection: Binding<SettingsSidebarItem?>", in: view), "livesInLinkedPlatforms"),
                    false, "关联平台(契约): 停在平台页时选中不用换成上一级,那一行的 tag 就是当前平台页")
        expectEqual(sourceHas(view, "case .listenbrainz: self = .account(.listenBrainz)")
                        && sourceHas(view, "case .discord: self = .account(.discord)"), true,
                    "关联平台(契约): ListenBrainz、Discord 的深链照旧直达各自的页")
        expectEqual(sourceHas(view, "case .account(let destination) where destination.livesInLinkedPlatforms: return LinkedPlatformsRow.title + \" › \" + destination.title"),
                    true, "关联平台(契约): 平台页的标题栏写「关联平台 › 平台」")
        expectEqual(sourceHas(view, "case .account(let destination) where destination.livesInLabs: return L10n.t(\"实验室\") + \" › \" + destination.title")
                        && sourceHas(view, "case .lyricPlugins: return L10n.t(\"实验室\") + \" › \" + L10n.t(\"自定义歌词来源\")"),
                    true, "标题栏(契约): 实验室的子页同样带上一级「实验室 › …」")
        let directEntries: [(String, String, Int)] = [("MenuBar/MenuBarPanel.swift", "requestSettings(.account(.listenBrainz))", 2),
                                                      ("MenuBar/MenuBarPanel.swift", "requestSettings(.account(.discord))", 1),
                                                      ("Settings/UnknownPlayerNotifier.swift", "requestSettings(.account(.listenBrainz))", 1)]
        for (file, call, count) in directEntries {
            expectEqual(appSource(file).components(separatedBy: call).count - 1 >= count, true,
                        "关联平台(契约): \(file) 照旧直达平台页(\(call))")
        }
        let row = sourceBody("struct LinkedPlatformsRow: View {", in: linked)
        let stack = sourceBody("struct LinkedPlatformsStack: View {", in: linked)
        expectEqual(sourceHas(row, "let alert = LinkedPlatforms.alertIndex(platforms.map(\\.state)).map { platforms[$0] }")
                        && sourceHas(row, "LinkedPlatformsStack(platforms: platforms, expanded: LinkedPlatforms.expanded(selected: spreadForPage, hovering: hovering || debugHovering, reduceMotion: reduceMotion), animated: !reduceMotion, current: current, hovered: hoveredPlatform ?? debugHoveredPlatform, open: open)")
                        && sourceHas(row, ".help(summary)"), true,
                    "关联平台(契约): 行尾提示取最严重的,停在平台页时散开、减弱动态效果时悬停不弹开,悬停说明逐个写平台")
        expectEqual(sourceHas(stack, "static let spreadAnimation = Animation.spring(response: 0.34, dampingFraction: 0.58)")
                        && sourceHas(stack, ".animation(animated ? Self.spreadAnimation : nil, value: expanded)")
                        && sourceHas(row, "_spreadForPage = State(initialValue: current != nil)")
                        && sourceHas(row, ".onChange(of: current != nil) { _, selected in withAnimation(reduceMotion ? nil : LinkedPlatformsStack.spreadAnimation) { spreadForPage = selected } }")
                        && sourceHas(stack, "let spacing = LinkedPlatforms.spacing(expanded: expanded)")
                        && sourceHas(stack, ".padding(.leading, LinkedPlatforms.stackInset(count: platforms.count, expanded: expanded)) .frame(width: LinkedPlatforms.iconSlotWidth(count: platforms.count), height: Self.size, alignment: .leading)"), true,
                    "关联平台(契约): 进出平台页的散开 / 叠放跟悬停走同一个弹簧(进平台页那次在 onChange 里显式 withAnimation,List 选中那次更新不认隐式动画;减弱动态效果时不动画),图标位按散开宽度留、文字不挪")
        expectEqual(sourceHas(row, "Button { open(rowTarget) } label: {")
                        && sourceHas(row, ".buttonStyle(.plain) .overlay(alignment: .leading) { LinkedPlatformsStack(")
                        && sourceHas(stack, "Button { open?(platform.destination) } label: { circle(platform, index: index, spacing: spacing)"), true,
                    "关联平台(契约): 点圆标进那个平台(圆标按钮叠在整行按钮上面,不嵌在它的 label 里),点别处进 rowTarget")
        expectEqual(sourceHas(stack, "let emphasis = LinkedPlatforms.emphasis(index: index, hovered: hoveredIndex, selected: current != nil)")
                        && sourceHas(stack, "circle(platform, index: index, spacing: spacing) .scaleEffect(emphasis.scale)")
                        && sourceHas(stack, ".buttonStyle(.plain) .opacity(emphasis.opacity) .onHover { onHover?(platform.destination, $0) }")
                        && sourceHas(row, "if inside { hoveredPlatform = destination } else if hoveredPlatform == destination { hoveredPlatform = nil }"), true,
                    "关联平台(契约): 指针停在哪个圆标上,哪个放大、另一个变淡")
        expectEqual(sourceHas(stack, "if platform.destination == current { Circle() .strokeBorder(backgroundProminence == .increased ? Color.white : Color.accentColor, lineWidth: LinkedPlatforms.selectionRingWidth)"),
                    true, "关联平台(契约): 停在平台页时那个平台的圆标带选中环(行选中铺强调色底时换白色)")
        expectEqual(sourceHas(row, ".accessibilityElement(children: .combine) .accessibilityAddTraits(.isButton) .accessibilityValue(summary) .accessibilityAction { open(rowTarget) } .modifier(LinkedPlatformAccessibilityActions(platforms: AccountDestination.linkedPlatforms, open: open))")
                        && sourceHas(linked, "AnyView(view.accessibilityAction(named: Text(String(format: L10n.t(\"打开 %@\"), destination.title))) { open(destination) })")
                        && !sourceBytes(row, contain: "children: .contain"), true,
                    "关联平台(契约): 旁白动作挂在合并的整行上:默认进 rowTarget,每个平台一个「打开 …」")
        expectEqual(sourceBytes(linked, contain: "LastfmStatsService.shared"), false, "关联平台(契约): 不碰 Last.fm 统计服务")
        expectEqual(sourceHas(linked, "guard destination == .listenBrainz else { return snapshot } if LinkedPlatforms.listenBrainzState(snapshot.state, duplicateHints: lbHints.count) != snapshot.state {")
                        && sourceHas(linked, #"status: .warning(lbHints.map(\.sidebarText).joined(separator: " · ")),"#)
                        && sourceHas(row, "lbHints: lbServices.hints,")
                        && sourceHas(appSource("Settings/DebugDeepLinks.swift"), "lbHints: ListenBrainzServicesMonitor.shared.hints,"), true,
                    "关联平台(契约): ListenBrainz 的重复记录提示进行尾提示,悬停写是哪一种,debug/state 同一份")
    }

    // ---- 编辑台工具栏单独一层玻璃容器:整页容器里的玻璃共享取色,不隔开会染上预览的颜色(见 14 章决策 115) ----
    do {
        let appDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func appSource(_ name: String) -> String {
            (try? String(contentsOf: appDir.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        let design = appSource("Settings/SettingsDesignSystem.swift")
        expectEqual(design.contains("func editorToolbarGlassGroup() -> some View {")
                    && design.contains("GlassEffectContainer(spacing: 0) { self }"), true,
                    "编辑台工具栏(契约): editorToolbarGlassGroup 在 macOS 26 上单独套一层 GlassEffectContainer")
        let uses: [(String, Int)] = [("UI/OverlayEditorStage.swift", 2), ("UI/NotchEditorStage.swift", 2),
                                     ("UI/MenuBarEditorStage.swift", 1), ("UI/TouchBarSettingsRows.swift", 1),
                                     ("SettingsView.swift", 1)]
        for (file, count) in uses {
            expectEqual(appSource(file).components(separatedBy: ".editorToolbarGlassGroup()").count - 1, count,
                        "编辑台工具栏(契约): \(file) 的工具栏都套了 editorToolbarGlassGroup")
        }
    }

    // ---- 设置窗侧栏:宽度放得下当前语言最长的那一行、收不起来(见 14 章决策 58) ----
    do {
        let zh: [W.Row] = [.label("歌词"), .labelWithBadge("播放器"), .label("歌词显示"), .label("快捷键"), .label("通用"),
                           .label("关于"), .linkedPlatforms("关联平台", count: 2), .account("网页推送"),
                           .account("推送提醒"), .badge("有软件更新可用"), .badge("Last.fm 账号建议"),
                           .identityTitle("连接 Last.fm"), .identitySubtitle("同步播放记录"),
                           .identitySubtitle("Last.fm 账号")]
        let en: [W.Row] = [.label("Lyrics"), .labelWithBadge("Player"), .label("Lyrics Display"),
                           .label("Keyboard Shortcuts"), .label("General"), .label("About"),
                           .linkedPlatforms("Linked Platforms", count: 2), .account("Web Push"), .account("Push Alerts"),
                           .badge("Software Update Available"), .badge("Last.fm Account Suggestions"),
                           .identityTitle("Connect Last.fm"), .identitySubtitle("Scrobble your listens"),
                           .identitySubtitle("Last.fm Account")]
        func width(_ text: String, _ size: CGFloat) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width
        }
        expectEqual(W.fitting([], sizeMode: 0), W.designWidth, "设置侧栏宽度: 没有行时是设计宽度")
        expectEqual(W.fitting(zh, sizeMode: 0), W.designWidth, "设置侧栏宽度: 中文每行都放得下,照旧 205")
        let enWidth = W.fitting(en, sizeMode: 0)
        expectEqual(enWidth > W.designMaxWidth, true, "设置侧栏宽度: 英文最长那行比原来能拖到的最宽还宽")
        // 图标行:文字从 40pt 起、右边留 16pt;带徽标的行:文字从 16pt 起,后面 8 + 4 + 8 + 18 + 16。另留 2pt 再取整。
        let long = "Experimental Feature Toggles"
        expectEqual(W.fitting([.label(long)], sizeMode: 0), (40 + width(long, 13) + 16 + 2).rounded(.up),
                    "设置侧栏宽度: 图标行 = 40 + 文字 + 16")
        expectEqual(W.fitting([.badge("Last.fm Account Suggestions")], sizeMode: 0),
                    (16 + width("Last.fm Account Suggestions", 13) + 38 + 16 + 2).rounded(.up),
                    "设置侧栏宽度: 带徽标的行 = 16 + 文字 + 38 + 16")
        expectEqual(enWidth, W.fitting([.badge("Last.fm Account Suggestions")], sizeMode: 0),
                    "设置侧栏宽度: 英文由最长那行(Last.fm Account Suggestions)定")
        expectEqual(W.fitting([.linkedPlatforms(long, count: 2)], sizeMode: 0),
                    (16 + LinkedPlatforms.textOffset(count: 2) + width(long, 13) + 34 + 16 + 2).rounded(.up),
                    "设置侧栏宽度: 「关联平台」= 16 + 文字起点(按弹开时的图标位)+ 文字 + 行尾提示 34 + 16")
        expectEqual(W.fitting([.linkedPlatforms(long, count: 2)], sizeMode: 0) > W.fitting([.linkedPlatforms(long, count: 1)], sizeMode: 0),
                    true, "设置侧栏宽度: 「关联平台」多一个平台就宽一点")
        expectEqual(W.fitting([.label(long)], sizeMode: 3), (44 + width(long, 15) + 16 + 2).rounded(.up),
                    "设置侧栏宽度: 侧栏「大」档图标行文字 15pt、从 44pt 起")
        expectEqual(W.fitting([.label(long)], sizeMode: 1), W.fitting([.label(long)], sizeMode: 0),
                    "设置侧栏宽度: 小档按中档算")
        expectEqual(W.fitting(en + [.label("Lyrics Display and Everything Else")], sizeMode: 0) >= enWidth, true,
                    "设置侧栏宽度: 多一行只会更宽")
        expectEqual(W.maxWidth(W.designWidth), W.designMaxWidth, "设置侧栏宽度: 中文最宽拖到 240")
        expectEqual(W.maxWidth(enWidth), enWidth, "设置侧栏宽度: 英文比 240 宽,最宽就是它本身(拖不动)")
        expectEqual(W.windowMinWidth(W.designWidth), 780, "设置窗最窄: 中文 = 侧栏最宽 240 + 540")
        expectEqual(W.windowMinWidth(enWidth), enWidth + 540, "设置窗最窄: 英文 = 侧栏 + 540")
        expectEqual([W.designWidth, enWidth].allSatisfy { W.windowMinWidth($0) - W.maxWidth($0) - 40 >= 499 }, true,
                    "设置窗最窄: 侧栏拉到最宽时灵动岛编辑台的舞台仍有 499")
        expectEqual(["fr", "es", "FR"].map { W.windowMinWidth(enWidth, language: $0) - W.maxWidth(enWidth) }
                        + ["en", "zh-hans", "zh-hant", "ja", "ko"].map { W.windowMinWidth(enWidth, language: $0) - W.maxWidth(enWidth) },
                    [640, 640, 640, 540, 540, 540, 540, 540],
                    "设置窗最窄: 西语、法语内容区按 640(卡片列撑满 600),别的语言 540")
        expectEqual(["de", "it", "pt-br", "vi", "ru", "uk"].map { W.windowMinWidth(enWidth, language: $0) - W.maxWidth(enWidth) }, [640, 640, 640, 640, 640, 640], "设置窗最窄: 德语、意大利语、巴西葡语、越南语、俄语、乌克兰语同样按 640")
        expectEqual(W.widthToRestore(lastDefault: nil, currentDefault: W.designWidth), nil,
                    "设置侧栏宽度: 没记过上次的默认宽度时不动")
        expectEqual(W.widthToRestore(lastDefault: W.designWidth, currentDefault: W.designWidth), nil,
                    "设置侧栏宽度: 默认宽度没变时不动,用户拖出来的宽度照旧")
        expectEqual(W.widthToRestore(lastDefault: enWidth, currentDefault: W.designWidth), W.designWidth,
                    "设置侧栏宽度: 英文切回中文放回 205,不停在 240")
        expectEqual(W.widthToRestore(lastDefault: W.designWidth, currentDefault: enWidth), enWidth,
                    "设置侧栏宽度: 中文切到英文放回英文的默认宽度")
        expectEqual(W.lastDefaultWidthKey.hasPrefix("np:"), false,
                    "设置侧栏宽度: 上次的默认宽度不跟着配置导出(不用 np: 前缀)")

        let appDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func appSource(_ name: String) -> String {
            (try? String(contentsOf: appDir.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        let settingsView = appSource("SettingsView.swift")
        let toolbarAt = settingsView.range(of: ".toolbar(removing: .sidebarToggle)")?.lowerBound
        let widthAt = settingsView.range(of: ".navigationSplitViewColumnWidth(min: sidebarWidth, ideal: sidebarWidth,")?.lowerBound
        expectEqual(toolbarAt.flatMap { t in widthAt.map { t < $0 } }, true,
                    "设置侧栏宽度(契约): 宽度修饰符排在 .toolbar(removing: .sidebarToggle) 后面,排在前面整个失效")
        expectEqual(settingsView.contains("minWidth: windowMinWidth, idealWidth: max(860 + sidebarExtraWidth, windowMinWidth)")
                        && settingsView.contains("SettingsSidebarWidth.windowMinWidth(sidebarWidth, language: L10n.current)"),
                    true, "设置侧栏宽度(契约): 窗口最窄 = 侧栏最宽 + 这种语言的内容区下限、默认宽度跟着侧栏加宽")
        expectEqual(settingsView.contains("max: SettingsSidebarWidth.maxWidth(sidebarWidth))"), true,
                    "设置侧栏宽度(契约): 侧栏最宽跟窗口最窄用同一个 maxWidth")
        expectEqual(settingsView.contains("sidebarGuard.attach(to: window)"), true, "设置侧栏(契约): 窗口挂上来时装上「收不起来」")
        let chrome = appSource("Settings/SettingsSidebarChrome.swift")
        expectEqual(chrome.contains("item.canCollapse = false") && chrome.contains("item?.isCollapsed = false")
                        && chrome.contains("NSSplitView.didResizeSubviewsNotification"), true,
                    "设置侧栏(契约): 不能收起、收着的展开、分栏每次重新布局再设一遍")
        expectEqual(settingsView.contains("SettingsWindowConfigurator(surface: windowSurface, sidebarDefaultWidth: sidebarWidth)")
                        && settingsView.contains("(nsView as? WindowHookView)?.setSidebarDefaultWidth(sidebarDefaultWidth)"), true,
                    "设置侧栏(契约): 侧栏的默认宽度每次更新都交给守卫")
        expectEqual(chrome.contains("SettingsSidebarWidth.widthToRestore(lastDefault: last, currentDefault: width)")
                        && chrome.contains("split.setPosition(target, ofDividerAt: 0)"), true,
                    "设置侧栏(契约): 默认宽度变了就把侧栏放回新的默认宽度")
    }
}

/// 设置窗口能拖边框改大小(14 章决策 193):SwiftUI 每次更新内容尺寸上下限都摘掉 `.resizable`,
/// `WindowStyleMaskKeeper` 在下一拍补回;窗口不上屏(`defer: true`),不碰窗口服务器。
@MainActor
private func runSettingsWindowResizeContracts() {
    func makeWindow() -> NSWindow {
        NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled, .closable],
                 backing: .buffered, defer: true)
    }
    let required: NSWindow.StyleMask = [.resizable, .miniaturizable]
    do {
        var queued: [() -> Void] = []
        let keeper = WindowStyleMaskKeeper(required: required, schedule: { queued.append($0) })
        let window = makeWindow()
        keeper.attach(to: window)
        expectEqual(window.styleMask.isSuperset(of: required), true, "设置窗缩放: 挂上时插上 .resizable 和 .miniaturizable")
        window.styleMask.remove(.resizable)
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        expectEqual(window.styleMask.contains(.resizable), false, "设置窗缩放: 被摘掉时不当场补(摘位发生在约束更新中途)")
        expectEqual(queued.count, 1, "设置窗缩放: 同一拍里被摘几次只排一次补回")
        queued.forEach { $0() }
        queued.removeAll()
        expectEqual(window.styleMask.isSuperset(of: required) && window.styleMask.contains(.fullSizeContentView), true,
                    "设置窗缩放: 下一拍补回缺的位,别的位照 SwiftUI 写的留着")
        window.styleMask.insert(.utilityWindow)
        expectEqual(queued.count, 0, "设置窗缩放: 两位都在时改别的位不排补回")
        window.styleMask.remove(.miniaturizable)
        queued.forEach { $0() }
        expectEqual(window.styleMask.contains(.miniaturizable), true, "设置窗缩放: .miniaturizable 被摘同样补回")
        let other = makeWindow()
        keeper.attach(to: other)
        queued.removeAll()
        window.styleMask.remove(.resizable)
        expectEqual(queued.count, 0, "设置窗缩放: 换了窗之后不再管旧窗")
        other.styleMask.remove(.resizable)
        queued.forEach { $0() }
        expectEqual(other.styleMask.contains(.resizable), true, "设置窗缩放: 换了窗之后盯新的那扇")
    }
    do {
        let keeper = WindowStyleMaskKeeper(required: required)
        let window = makeWindow()
        keeper.attach(to: window)
        window.styleMask.remove(.resizable)
        let deadline = Date().addingTimeInterval(0.2)
        while !window.styleMask.contains(.resizable), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        expectEqual(window.styleMask.contains(.resizable), true, "设置窗缩放: 默认在主队列下一拍补回")
    }
    let appDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lyrimuse")
    let settingsView = (try? String(contentsOf: appDir.appendingPathComponent("SettingsView.swift"), encoding: .utf8)) ?? ""
    let hook = sourceBody("private final class WindowHookView", in: settingsView)
    expectEqual(sourceHas(hook, "private let styleKeeper = WindowStyleMaskKeeper(required: [.resizable, .miniaturizable])")
                    && sourceHas(hook, "configured = window\nstyleKeeper.attach(to: window)"), true,
                "设置窗缩放(契约): 设置窗口挂上来时交给 WindowStyleMaskKeeper 守 .resizable / .miniaturizable")
}

/// 「完全磁盘访问」「辅助功能」没授权时的说明(14 章决策 67):授权过又失效时说「授权已失效」、讲删掉再加回来;
/// 设置页、引导页、「歌词来源」卡的锁说明用同一份步骤;授权过的记录是机器状态,不随配置导出。
private func runPermissionGuideContracts() {
    let appDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lyrimuse")
    func read(_ path: String) -> String {
        (try? String(contentsOf: appDir.appendingPathComponent(path), encoding: .utf8)) ?? ""
    }
    let memory = read("Settings/PermissionGrantMemory.swift")
    let portability = read("Settings/ConfigPortability.swift")
    let ax = read("Settings/AccessibilityPermission.swift")
    let fda = read("Settings/FullDiskAccessPermission.swift")
    let onboarding = read("OnboardingView.swift")
    let lockHelp = read("Settings/LocalCacheAccessHelp.swift")
    let settings = read("SettingsView.swift")
    let appDelegate = read("AppDelegate.swift")
    expectEqual([memory, portability, ax, fda, onboarding, lockHelp, settings, appDelegate].allSatisfy { !$0.isEmpty }, true,
                "权限说明(契约): 读不到源码(路径挪了?)")
    expectEqual(sourceHas(appDelegate, "AccessibilityPermission.shared.refresh()\n        FullDiskAccessPermission.shared.refresh()"), true,
                "权限说明(契约): 启动时就记授权成功过,不等设置页打开")
    for key in ["np:fullDiskAccessEverGranted", "np:accessibilityEverGranted"] {
        expectEqual(memory.contains("\"\(key)\"") && portability.contains("\"\(key)\","), true,
                    "权限说明(契约): \(key) 是机器状态,导出配置时排除")
    }
    expectEqual(ax.contains("guard trusted else { return everGranted ? L10n.t(\"授权已失效\") : L10n.t(\"未获授权\") }")
                && ax.contains("} else if prompted || everGranted {")
                && ax.contains("if !prompted, !revoked { request(need) }")
                && ax.contains("guard trusted, !everGranted else { return }"), true,
                "权限说明(契约): 辅助功能授权过又没了 → 「授权已失效」、按钮直接开系统设置")
    let steps = sourceBody("func steps(_ need: Need, listedAbove: Bool = false) -> String", in: ax)
    expectEqual(sourceHas(steps, "AccessibilityAccess.guidance(trusted: trusted, everGranted: everGranted, scoped: AccessibilityAccess.isScoped)")
                && sourceHas(steps, """
                    case .readdWithScope:
                    return String(format: L10n.t("授权已失效。请在「%@」中移除旧条目，重新添加当前运行的 Lyrimuse.app，选择「覆盖系统保护」，然后重启 Lyrimuse"), settingsPath)
                    """)
                && sourceHas(steps, """
                    case .readd:
                    return String(format: L10n.t("授权已失效。请在「%@」中移除旧条目，重新添加当前运行的 Lyrimuse.app，然后重启 Lyrimuse"), settingsPath)
                    """), true,
                "权限说明(契约): 辅助功能失效时,27.3 起多讲一步选「覆盖系统保护」,旧系统照旧")
    expectEqual(fda.contains("case .denied: return everGranted ? L10n.t(\"授权已失效\")")
                && fda.contains("guard !everGranted, let state, !state.readable.isEmpty else { return }"), true,
                "权限说明(契约): 完全磁盘访问被拒且授权过 → 「授权已失效」;引擎读得到任意一家就记授权过")
    expectEqual(ax.contains("Text(model.steps(need, listedAbove: listedAbove))") && fda.contains("Text(model.steps(players))")
                && !ax.contains("showsReason") && !fda.contains("showsReason"), true,
                "权限说明(契约): 设置页那段只讲怎么补,用途在「?」里不重复")
    expectEqual(onboarding.contains("Text(accessibility.steps(.players(missing)))")
                && onboarding.contains("showsPermissionSteps(look, asked: accessibility.prompted)")
                && onboarding.contains("Text(fullDiskAccess.steps(targets))")
                && onboarding.contains("Text(fullDiskAccess.stillDeniedNote)")
                && lockHelp.contains("Text(fullDiskAccess.steps(denied: true))")
                && lockHelp.contains("Text(fullDiskAccess.stillDeniedNote)"), true,
                "权限说明(契约): 引导页与锁说明用同一份步骤文案")
    expectEqual(fda.contains("LocalCacheAccess.isRevoked(denied ? .denied : .unknown, everGranted: everGranted)")
                && fda.contains("LocalCacheAccess.needsGrant($0, state: state)"), true,
                "权限说明(契约): 只在确实被拒时讲「更新后原有授权已失效」;引擎说不用授权的来源不列进那一行")
    expectEqual([ax, fda, onboarding, lockHelp, settings].contains { $0.contains("取消勾选后重新勾选") }, false,
                "权限说明(契约): 失效的授权关了再开不管用,别再这么教")
    let health = read("Settings/PlayerHealthMonitor.swift")
    expectEqual(!health.isEmpty
                && sourceCount(fda, "LocalCacheAccess.current") == 1
                && sourceHas(sourceBody("private nonisolated static func readState()", in: fda),
                             "Task.detached(priority: .utility) { LocalCacheAccess.current }")
                && sourceHas(sourceBody("func refresh()", in: fda), "guard !refreshInFlight else { return }")
                && !sourceHas(sourceBody("private init()", in: fda), "LocalCacheAccess.current")
                && [settings, lockHelp, health].allSatisfy { !sourceHas($0, "LocalCacheAccess.current") }
                && !sourceHas(health, "fullDisk.refresh()"), true,
                "完全磁盘访问(契约): 状态文件只在后台读,refresh / 歌词页的锁 / 锁说明 / 权限体检都不在主线程上 stat(14 章决策 194)")

    // ---- 悬停弹说明的三处共用一份时序 ----
    do {
        let help = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/HelpButton.swift"), encoding: .utf8)) ?? ""
        expectEqual(help.components(separatedBy: "HoverPopoverTiming.delay(entering: inside)").count - 1, 3,
                    "悬停说明(契约): QuickHelpLabel、GlassInfoButton、HoverNote 都走 HoverPopoverTiming")
        expectEqual(help.components(separatedBy: ".milliseconds(500)").count - 1, 1,
                    "悬停说明(契约): 弹出延时只写在 HoverPopoverTiming 一处")
        // 弹层继承挂它的视图的 lineLimit(按钮常跟标签排在一行、整行限一行),四处说明都自己放开。
        expectEqual(help.components(separatedBy: ".popover(").count - 1, 4, "悬停说明(契约): 一共四处弹层")
        expectEqual(help.components(separatedBy: ".lineLimit(nil)").count - 1, 4,
                    "悬停说明(契约): 四处弹层的说明都放开行数,不被挂它那一行的 lineLimit(1) 截成一行")
    }

    // ---- 全 App 的弹层:按竖向理想高度换行的说明都放开行数 ----
    do {
        let scan = popoverWrapScan()
        expectEqual(scan.offenders, [],
                    "弹层说明(契约): 弹层里写了 .fixedSize(horizontal: false, vertical: true) 的说明也写 .lineLimit(nil),"
                    + "不被挂它那一排的 lineLimit(1) 截成一行(11 章决策 183)")
        expectEqual(["LyricsManager/LyricsManagerParts.swift", "Settings/PlayerPicker.swift"].allSatisfy(scan.checked.contains), true,
                    "弹层说明(契约): 扫描认得出内联的弹层内容和只写一个名字、定义在同一文件里的弹层内容")
    }

    runSettingsAuditContracts()
    runSettingsCellSegmentContracts()
    runSettingsWritePressureContracts()
}

/// `Sources/lyrimuse` 里每个 `.popover(…) { … }` 的内容:尾随闭包本身;闭包里只有一个名字(`foo` / `foo()`)时换成同一文件里
/// `var foo: some View` / `func foo(` 的定义体。去掉整行注释后,内容里有几处竖向 fixedSize 就至少要有几处 `.lineLimit(nil)`,
/// 不够的记「相对路径:行号」。checked 是含竖向 fixedSize 的弹层所在文件。
private func popoverWrapScan() -> (offenders: [String], checked: Set<String>) {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lyrimuse")
    guard let walker = FileManager.default.enumerator(atPath: root.path) else { return (["读不到 Sources/lyrimuse"], []) }
    let marker = Array(".popover(".utf8)
    let fixedV = ".fixedSize(horizontal: false, vertical: true)"
    func closing(_ b: [UInt8], _ open: Int, _ o: UInt8, _ c: UInt8) -> Int? {
        var depth = 0
        for i in open..<b.count {
            if b[i] == o { depth += 1 } else if b[i] == c {
                depth -= 1
                if depth == 0 { return i }
            }
        }
        return nil
    }
    func code(_ s: String) -> String {
        strippingCommentLines(s)
    }
    var offenders: [String] = []
    var checked: Set<String> = []
    for case let rel as String in walker where rel.hasSuffix(".swift") {
        guard let text = try? String(contentsOfFile: root.appendingPathComponent(rel).path, encoding: .utf8),
              sourceBytes(text, contain: ".popover(") else { continue }
        let b = Array(text.utf8)
        var i = 0
        while i + marker.count <= b.count {
            guard b[i] == marker[0], Array(b[i..<(i + marker.count)]) == marker else { i += 1; continue }
            defer { i += marker.count }
            guard let paren = closing(b, i + marker.count - 1, UInt8(ascii: "("), UInt8(ascii: ")")) else { continue }
            var j = paren + 1
            while j < b.count, [UInt8(ascii: " "), UInt8(ascii: "\n")].contains(b[j]) { j += 1 }
            guard j < b.count, b[j] == UInt8(ascii: "{"),
                  let brace = closing(b, j, UInt8(ascii: "{"), UInt8(ascii: "}")) else { continue }
            var content = code(String(decoding: b[(j + 1)..<brace], as: UTF8.self))
            let name = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "(" || $0 == ")" }) {
                let bare = name.hasSuffix("()") ? String(name.dropLast(2)) : name
                let definition = sourceBody("var \(bare): some View", in: text)
                content = code(definition.isEmpty ? sourceBody("func \(bare)(", in: text) : definition)
            }
            let wraps = sourceCount(content, fixedV)
            guard wraps > 0 else { continue }
            checked.insert(rel)
            if sourceCount(content, ".lineLimit(nil)") < wraps {
                offenders.append("\(rel):\(b[0..<i].filter { $0 == UInt8(ascii: "\n") }.count + 1)")
            }
        }
    }
    return (offenders.sorted(), checked)
}
