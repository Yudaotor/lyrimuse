import Foundation
import LyrimuseCore

private typealias Layout = DockProgress.Layout

// Dock 图标上的播放进度:画到第几格、多久后再算、什么时候撤(Core `DockProgress`),跟节日图标共用图块的先后(`DockTileLayers`),
// 以及 App 一侧的接线契约。见 14 章决策 373。

func runDockProgressTests() {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    let steps = DockProgress.steps
    // 每格正好 1 秒的歌,数字好对。
    let songMs = steps * 1000
    func playing(_ ms: Int?, duration: Int? = nil, rate: Double = 1, hidden: Bool = false, lowPower: Bool = false) -> DockProgress.Input {
        .init(hasTrack: true, isPlaying: true, positionMs: ms, durationMs: duration ?? songMs, rate: rate, isHidden: hidden, isLowPower: lowPower)
    }
    func paused(_ ms: Int?) -> DockProgress.Input {
        .init(hasTrack: true, isPlaying: false, positionMs: ms, durationMs: songMs, rate: 0)
    }
    let nothing = DockProgress.Input(hasTrack: false, isPlaying: false, positionMs: nil, durationMs: nil, rate: 0)

    do {
        print("\n== Dock 播放进度:画多长、何时重画 ==")
        var bar = DockProgress()
        expectEqual(bar.update(playing(0), now: t0), .init(change: .draw(0), wakeAfter: 1), "Dock 播放进度: 开头画第 0 格,下一格到了再看")
        expectEqual(bar.update(playing(400), now: t0), .init(change: .none, wakeAfter: 0.6), "Dock 播放进度: 不到一格不重画,只等剩下的时间")
        expectEqual(bar.update(playing(1000), now: t0), .init(change: .draw(1), wakeAfter: 1), "Dock 播放进度: 走满一格重画一次")
        expectEqual(bar.update(playing(1000, rate: 2), now: t0), .init(change: .none, wakeAfter: 0.5), "Dock 播放进度: 倍速播放按倍速定时")
        expectEqual(bar.update(playing(30_500), now: t0).change, .draw(30), "Dock 播放进度: 往后拖当场对上")
        expectEqual(bar.update(playing(2_500), now: t0).change, .draw(2), "Dock 播放进度: 往回拖当场对上")
        expectEqual(bar.update(playing(songMs + 5000), now: t0), .init(change: .draw(steps), wakeAfter: nil), "Dock 播放进度: 放到头停在满格,不再定时")
        expectEqual(bar.update(playing(-50), now: t0).change, .draw(0), "Dock 播放进度: 位置是负的按开头画")
        expectEqual(bar.update(playing(5000, rate: 0), now: t0), .init(change: .draw(5), wakeAfter: nil), "Dock 播放进度: 位置不会自己走时不定时")
        expectEqual(bar.update(playing(0, duration: 1000), now: t0).wakeAfter, DockProgress.minimumWake, "Dock 播放进度: 很短的曲目不刷得更勤")

        // 整首放完,重画次数就是格数。
        var whole = DockProgress()
        var position = 0.0, draws = 0, wakes = 0
        while wakes < 10_000 {
            let update = whole.update(playing(Int(position), duration: 210_000), now: t0)
            if case .draw = update.change { draws += 1 }
            guard let delay = update.wakeAfter else { break }
            wakes += 1
            position += (delay * 1000).rounded(.up)
        }
        expectEqual(draws, steps + 1, "Dock 播放进度: 一首歌从头放到尾,每格只画一次")
        expectEqual(wakes <= steps + 2, true, "Dock 播放进度: 定时不空转")
    }

    do {
        print("\n== Dock 播放进度:暂停、停播、看不见、低电量 ==")
        var bar = DockProgress()
        _ = bar.update(playing(10_000), now: t0)
        expectEqual(bar.update(paused(10_300), now: t0), .init(change: .none, wakeAfter: nil), "Dock 播放进度: 暂停停在原处,不撤、不定时")
        expectEqual(bar.update(paused(40_000), now: t0).change, .draw(40), "Dock 播放进度: 暂停中拖进度照样对上")
        expectEqual(bar.update(nothing, now: t0), .init(change: .none, wakeAfter: DockProgress.blankGrace), "Dock 播放进度: 没歌了先等宽限")
        expectEqual(bar.update(playing(0), now: t0.addingTimeInterval(0.3)).change, .draw(0), "Dock 播放进度: 宽限内新歌接上,不闪回原图标")
        _ = bar.update(nothing, now: t0.addingTimeInterval(1))
        expectEqual(bar.update(nothing, now: t0.addingTimeInterval(1.2)).change, .none, "Dock 播放进度: 宽限按第一次变空算")
        expectEqual(bar.update(nothing, now: t0.addingTimeInterval(1.7)), .init(change: .remove, wakeAfter: nil), "Dock 播放进度: 停播恢复原图标,不再定时")
        expectEqual(bar.update(nothing, now: t0.addingTimeInterval(9)), .init(change: .none, wakeAfter: nil), "Dock 播放进度: 只撤一次")

        var live = DockProgress()
        expectEqual([live.update(playing(5000, duration: 0), now: t0), live.update(playing(nil), now: t0),
                     live.update(.init(hasTrack: true, isPlaying: true, positionMs: 5000, durationMs: nil, rate: 1), now: t0)],
                    Array(repeating: .init(change: .none, wakeAfter: nil), count: 3), "Dock 播放进度: 没有总时长或位置时一直不画、不定时")

        var hidden = DockProgress()
        _ = hidden.update(playing(3000), now: t0)
        expectEqual(hidden.update(playing(20_000, hidden: true), now: t0), .init(change: .none, wakeAfter: nil), "Dock 播放进度: 看不见时不画、不定时")
        expectEqual(hidden.update(playing(25_000), now: t0).change, .draw(25), "Dock 播放进度: 重新看得见时当场对上")

        var low = DockProgress()
        expectEqual(low.update(playing(6000, lowPower: true), now: t0), .init(change: .draw(4), wakeAfter: 2), "Dock 播放进度: 低电量模式几格才画一次")
        expectEqual(low.update(playing(6000), now: t0).change, .draw(6), "Dock 播放进度: 关掉低电量模式当场补上")

        var off = DockProgress()
        expectEqual(off.stop(), .none, "Dock 播放进度: 没画过,关掉开关不碰图标")
        _ = off.update(playing(6000), now: t0)
        expectEqual([off.stop(), off.stop()], [.remove, .none], "Dock 播放进度: 画着时关掉当场撤,只撤一次")
        expectEqual(off, DockProgress(), "Dock 播放进度: 关掉后不留状态")
    }

    do {
        print("\n== Dock 播放进度:几何 ==")
        expectEqual(Layout.fillWidth(step: 0), Layout.fillHeight, "Dock 播放进度: 第 0 格是一个圆点")
        expectEqual([Layout.fillWidth(step: steps), Layout.fillWidth(step: steps + 9)], [Layout.fillMaxWidth, Layout.fillMaxWidth],
                    "Dock 播放进度: 满格正好填满,不超出底槽")
        expectEqual(Layout.barX * 2 + Layout.barWidth == Layout.tileSide && Layout.barY > 0 && Layout.barY + Layout.barHeight < Layout.tileSide / 4, true,
                    "Dock 播放进度: 左右居中,整条在图块里、只占底下一条")
    }

    do {
        print("\n== Dock 图块:节日图标跟播放进度叠加 ==")
        var plain = DockTileLayers()
        expectEqual([plain.update(festival: nil, overlay: false), plain.tileAppeared()], [nil, nil], "Dock 图块: 两样都没有时什么都不碰")
        expectEqual([plain.update(festival: nil, overlay: true), plain.update(festival: nil, overlay: true)], [.showOverlay(base: nil), nil],
                    "Dock 图块: 装上进度条只装一次")
        expectEqual(plain.tileAppeared(), .showOverlay(base: nil), "Dock 图块: 新图块上重画进度条")
        expectEqual([plain.update(festival: nil, overlay: false), plain.update(festival: nil, overlay: false)], [.removeOverlay, nil],
                    "Dock 图块: 撤掉进度条只清自绘内容,不设 applicationIconImage")

        var both = DockTileLayers()
        expectEqual(both.update(festival: .christmas, overlay: false), .setIcon(.christmas), "Dock 图块: 节日图照旧设")
        expectEqual(both.update(festival: .christmas, overlay: true), .showOverlay(base: .christmas), "Dock 图块: 进度条画在节日图上")
        expectEqual(both.update(festival: .christmas, overlay: false), .setIcon(.christmas), "Dock 图块: 撤掉进度条后节日图要重设")
        expectEqual(both.tileAppeared(), .setIcon(.christmas), "Dock 图块: 新图块上重设节日图")
        _ = both.update(festival: .christmas, overlay: true)
        expectEqual(both.update(festival: nil, overlay: true), .showOverlay(base: nil), "Dock 图块: 放歌时节日过了,底图换回原图标,进度条留着")
        expectEqual(both.update(festival: nil, overlay: false), .setIcon(nil), "Dock 图块: 之后撤掉进度条,把设过的节日图一起还原")
        expectEqual([both.update(festival: nil, overlay: false), both.tileAppeared()], [nil, nil], "Dock 图块: 还原之后不再碰")

        var during = DockTileLayers()
        _ = during.update(festival: nil, overlay: true)
        expectEqual(during.update(festival: .newYear, overlay: true), .showOverlay(base: .newYear), "Dock 图块: 放歌时进节日,只换底图")
        expectEqual(during.icon, nil, "Dock 图块: 有进度条时不设 applicationIconImage,它会顶掉进度条")
        expectEqual(during.update(festival: .newYear, overlay: false), .setIcon(.newYear), "Dock 图块: 撤掉进度条后露出节日图")
        expectEqual(during.update(festival: nil, overlay: false), .setIcon(nil), "Dock 图块: 节日过了还原")
    }

    do {
        print("\n== Dock 播放进度:接线 ==")
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ rel: String) -> String {
            strippingCommentLines((try? String(contentsOf: sources.appendingPathComponent("lyrimuse/\(rel)"), encoding: .utf8)) ?? "")
        }
        let controller = code("Settings/DockProgressController.swift")
        let start = sourceBody("func start()", in: controller)
        expectEqual([sourceHas(start, "settings.$showsDockProgress.combineLatest(settings.$showInDock) { $0 && $1 }"),
                     sourceHas(start, "subscribe()"), sourceHas(start, "loadIcon()")], [true, false, false],
                    "Dock 播放进度: 两个开关都开着才起来,关着时启动只订阅设置")
        let setActive = sourceBody("private func setActive(_ on: Bool)", in: controller)
        expectEqual([sourceHas(setActive, "subscriptions = []"), sourceHas(setActive, "timer?.invalidate()"),
                     sourceHas(setActive, "apply(state.stop())")], [true, true, true], "Dock 播放进度: 关掉时订阅、定时器、图块内容一起收")
        let sync = sourceBody("private func sync()", in: controller)
        expectEqual([sourceHas(sync, "anchor?.shownPositionMs(now: now, playingDurationMs: duration) ?? playback.pausedPositionMs"),
                     sourceHas(sync, "ProgressAnchor.shownDurationMs(anchor: anchor, playingDurationMs: duration)"),
                     sourceHas(sync, "isHidden: ScreenVisibility.shared.isHidden || screenSaverRunning")], [true, true, true],
                    "Dock 播放进度: 位置和时长跟别的进度条同一份,看不见时停")
        expectEqual(sourceHas(sourceBody("private func loadIcon()", in: controller), "Self.iconQueue.async {\nlet icon = AppIconResolver.dockTileIcon()"), true,
                    "Dock 播放进度: 底图在后台取")
        expectEqual(Set(appCodeOccurrences(of: "dockTile.contentView =")), ["lyrimuse/Settings/FestivalDockIconController.swift"],
                    "Dock 播放进度: 图块内容只在一处设,不跟节日图标互相冲掉")
        expectEqual(sourceHas(code("SettingsView.swift"),
                              "if settings.showInDock {\nCardDivider()\nSettingsRow(icon: \"slider.horizontal.below.rectangle\", title: L10n.t(\"在图标上显示播放进度\")) {\nSettingsSwitch(isOn: $settings.showsDockProgress)"), true,
                    "Dock 播放进度: 「在 Dock 中显示」开着才有这一行")
        expectEqual(sourceHas(code("Settings/SettingsSearch.swift"),
                              "(showsDockProgressRow || $0.entry.titleKey != SettingsSearchCatalog.dockProgressTitleKey)"), true,
                    "Dock 播放进度: 没有这一行时搜不到")
        expectEqual(sourceHas(code("Settings/AppSettings.swift"), "showsDockProgress = (defaults.object(forKey: Keys.showsDockProgress) as? Bool) ?? false"), true,
                    "Dock 播放进度: 默认关")
    }
}
