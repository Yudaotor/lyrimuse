import CoreGraphics
import Foundation
import LyrimuseCore

/// 「菜单栏正中」的格宽、主行滚动时两头淡出,以及跟它们一起守的几条接线。
func runMenuBarCenterFitTests() {
    // ---- 格宽 ----
    func center(main: CGFloat, secondary: CGFloat = 0, twoRows: Bool = true, controls: Bool = false, cap: CGFloat = 260) -> CGFloat {
        MenuBarSlotPolicy.centerWidth(
            mainWidth: main, secondaryWidth: secondary, twoRows: twoRows, fitsHoverControls: controls, maxWidth: cap)
    }
    expectEqual(center(main: 80, secondary: 150), 150, "正中格宽: 双排取两行里宽的那行,下一句也算")
    expectEqual(center(main: 180, secondary: 150), 180, "正中格宽: 主行更宽就按主行")
    expectEqual(center(main: 80, secondary: 400), 260, "正中格宽: 封顶最大宽度")
    expectEqual(center(main: 80, secondary: 150, twoRows: false), 80, "正中格宽: 单行只看主行")
    expectEqual(center(main: 30, twoRows: false, controls: true), MenuBarHoverControls.minimumWidth, "正中格宽: 悬停键开着时短句也放得下三个键")
    expectEqual(center(main: 30, twoRows: false), 30, "正中格宽: 悬停键关着时短句按自己的宽")
    expectEqual(center(main: 30, twoRows: false, controls: true, cap: 60), 60, "正中格宽: 三个键也不超过最大宽度")
    expectEqual(center(main: 80.2, twoRows: false), 81, "正中格宽: 向上取整,不切掉末尾那点")

    // ---- 两头淡出 ----
    func fade(_ offset: CGFloat, max: CGFloat = 100) -> [Double] {
        let share = MenuBarMarquee.edgeFade(offset: offset, maxOffset: max, fade: 14)
        return [share.leading, share.trailing]
    }
    expectEqual(fade(0), [0, 1], "两头淡出: 停在句首只淡右端")
    expectEqual(fade(100), [1, 0], "两头淡出: 停在句尾只淡左端")
    expectEqual(fade(50), [1, 1], "两头淡出: 滚到中间两端都淡")
    expectEqual(fade(7), [0.5, 1], "两头淡出: 刚离开句首时左端淡一半")
    expectEqual(fade(0, max: 7), [0, 0.5], "两头淡出: 只藏了一点字时只淡一点")
    expectEqual(fade(0, max: 0), [0, 0], "两头淡出: 装得下就不淡")

    let round = MenuBarMarquee.edgeFadeKeyframes(offsets: [0, 0, 100, 100], keyTimes: [0, 0.2, 0.7, 1], maxOffset: 100, fade: 14)
    expectEqual(round.leading, [0, 0, 1, 1, 1, 1], "淡出关键帧: 左端离开句首 14 点就淡满")
    expectEqual(round.trailing, [1, 1, 1, 1, 0, 0], "淡出关键帧: 右端到离句尾 14 点才开始收")
    expectEqual(round.keyTimes.map { ($0 * 1000).rounded() }, [0, 200, 270, 630, 700, 1000], "淡出关键帧: 折点落在滚到那两处的时刻")
    let back = MenuBarMarquee.edgeFadeKeyframes(offsets: [100, 0], keyTimes: [0, 1], maxOffset: 100, fade: 14)
    expectEqual([back.leading, back.trailing], [[1, 1, 1, 0], [0, 1, 1, 1]], "淡出关键帧: 往回滚时折点按经过的先后排")
    expectEqual(back.keyTimes, back.keyTimes.sorted(), "淡出关键帧: 时刻只增不减")
    let short = MenuBarMarquee.edgeFadeKeyframes(offsets: [0, 10], keyTimes: [0, 1], maxOffset: 10, fade: 14)
    expectEqual(short.keyTimes, [0, 1], "淡出关键帧: 藏得比淡出还窄时不补折点")

    // ---- 接线 ----
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let app = root.appendingPathComponent("lyrimuse")
    func source(_ rel: String) -> String { (try? String(contentsOf: app.appendingPathComponent(rel), encoding: .utf8)) ?? "" }

    var tinted: [String] = []
    for case let rel as String in FileManager.default.enumerator(atPath: app.path) ?? .init() where rel.hasSuffix(".swift") {
        if sourceBytes(source(rel), contain: "using: .sourceAtop") { tinted.append(rel) }
    }
    expectEqual(tinted, [], "图标上色: 不用 .sourceAtop 压半透明的系统色,黑色原图会透出来")

    let item = source("MenuBar/MenuBarStatusItem.swift")
    let centerSource = source("MenuBar/MenuBarCenterLyrics.swift")
    let label = source("MenuBar/MenuBarScrollingLabel.swift")
    expectEqual(sourceHas(item, "let centerW = MenuBarSlotPolicy.centerWidth(")
                && sourceHas(source("UI/SectionPreviewBars.swift"), "let centerW = MenuBarSlotPolicy.centerWidth("), true,
                "正中格宽(契约): 本体和设置页预览同一个算式")
    expectEqual(sourceHas(item, "self?.evaluateCenterHoverEngagement()\n// 「菜单栏正中」的格宽要给三个键留位置(`MenuBarSlotPolicy.centerWidth`)。\nself?.scheduleRefresh()"), true,
                "正中格宽(契约): 拨「悬停显示播放控制」当场重算")
    expectEqual(sourceHas(item, "if slotPacing != nil || MenuBarSlotPolicy.adaptiveDrawsWithLayers("), true,
                "槽比字窄(契约): 等歌词时歌名装不下就走图层滚起来")
    expectEqual(sourceHas(centerSource, "slot.content.setSpokenText(spoken)")
                && sourceHas(centerSource, "slot.content.setSpokenText(nil)")
                && sourceHas(centerSource, "panel.allowsToolTipsWhenApplicationIsInactive = true"), true,
                "正中悬停提示(契约): 换句更新、收起清掉、App 在后台也弹")
    expectEqual(sourceCount(item, "spokenText(for:"), 3, "悬停提示(契约): 两处状态栏和正中共用同一段文字")
    expectEqual(sourceCount(label, "contentLayer.add(") == sourceCount(label, "animateEdgeFade(offsets:") - 1
                && sourceCount(label, "removeEdgeFade()") == 3, true,
                "两头淡出(契约): 每条滚动动画都配一条淡出,清空时摘掉遮罩")
}
