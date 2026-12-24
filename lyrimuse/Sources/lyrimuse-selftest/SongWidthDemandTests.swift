import Combine
import Foundation
import LyrimuseCore

private typealias A = OverlayNextLineArrangement

private func idleEnvironment() -> PlaybackPositionEnvironment {
    PlaybackPositionEnvironment(
        defaults: InMemoryUserDefaults.make()!, readPositionBias: { nil }, writePositionBias: { _ in }, outputRoute: { nil },
        browserProbeTrackChanged: { _, _ in }, browserProbeKick: { _, _, _ in }, browserProbeConsume: { _, _, _ in nil },
        browserProbeReopenAfterResume: { _ in }, spotifyProbeTrackChanged: { _, _ in }, spotifyProbeConsume: { _, _, _ in nil },
        spotifyProbeRequestConfirmation: { _ in }, latestAnchorPublishedWhilePaused: { false })
}

private func sourceText(_ path: String) -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
}

/// 整首量宽(悬浮歌词交错那一块的宽、菜单栏自适应槽宽)只在有人用时才量。见 04 章决策 136。
@MainActor
func checkSongWidthDemand() {
    print("\n== 整首量宽只在用得上时才量 ==")
    expectEqual([A.needsSongWidth(surfaceShown: true, arrangement: .alternate, showsNextLine: true),
                 A.needsSongWidth(surfaceShown: false, arrangement: .alternate, showsNextLine: true),
                 A.needsSongWidth(surfaceShown: true, arrangement: .below, showsNextLine: true),
                 A.needsSongWidth(surfaceShown: true, arrangement: .alternate, showsNextLine: false)],
                [true, false, false, false], "整首量宽: 只有摆着、交错、显示下一句三样都成立才用得上")

    let source = LocalPlaybackSource.makeForPositionReplay(environment: idleEnvironment())
    var measured = 0
    let measure: (String) -> CGFloat = { measured += 1; return CGFloat($0.count) * 10 }
    func budget(_ key: String) -> LineLayoutBudget { LineLayoutBudget(key: key, main: .init(maxWidth: 400, measure: measure)) }
    func took(_ body: () -> Void) -> Int {
        measured = 0
        body()
        return measured
    }
    let first = "[1000,900](1000,300,0)ab(1300,300,0)cd(1600,300,0)ef\n[3000,300](3000,300,0)xyz\n"
    let second = "[1000,900](1000,300,0)abcd(1300,300,0)efgh\n"

    let shown = CurrentValueSubject<Bool, Never>(false)
    let arrangement = CurrentValueSubject<A, Never>(.below)
    let nextLine = CurrentValueSubject<Bool, Never>(false)
    var overlay: AnyCancellable? = source.trackSongWidth(
        .overlayBlock, while: Publishers.CombineLatest3(shown, arrangement, nextLine)
            .map { A.needsSongWidth(surfaceShown: $0, arrangement: $1, showsNextLine: $2) })
    let menuBarShown = CurrentValueSubject<Bool, Never>(false)
    let menuBar = source.trackSongWidth(.menuBarSlot, while: menuBarShown)

    expectEqual(took {
        source.setLineLayoutBudget(budget("a"), for: .overlay)
        source.setLineLayoutBudget(budget("a"), for: .menuBar)
        source.replayLyrics("", wordLyrics: first)
        source.setLineLayoutBudget(budget("b"), for: .overlay)
    }, 0, "整首量宽: 没人用时,换歌、改版面都一次不量")
    expectEqual([source.overlayWidestMainRow, source.menuBarSongRowWidth], [nil, nil], "整首量宽: 没人用时没有值")

    // 三样里最后一样由不成立变成立时当场补量,变回去就清掉。
    let switches: [(name: String, on: () -> Void, off: () -> Void)] = [
        ("悬浮歌词摆出来", { shown.send(true) }, { shown.send(false) }),
        ("换成交错", { arrangement.send(.alternate) }, { arrangement.send(.below) }),
        ("打开下一句", { nextLine.send(true) }, { nextLine.send(false) }),
    ]
    for (k, last) in switches.enumerated() {
        for (n, other) in switches.enumerated() where n != k { other.on() }
        expectEqual(source.overlayWidestMainRow, nil, "整首量宽(\(last.name)): 差这一样时没有值")
        let count = took(last.on)
        expectEqual([source.overlayWidestMainRow, count > 0 ? 1 : 0], [60, 1], "整首量宽(\(last.name)): 当场补量")
        expectEqual(took(last.off), 0, "整首量宽(\(last.name)): 关掉时不量")
        expectEqual(source.overlayWidestMainRow, nil, "整首量宽(\(last.name)): 关掉就清空")
        for other in switches { other.off() }
    }

    for item in switches { item.on() }
    expectEqual(took { source.replayLyrics("", wordLyrics: second) } > 0, true, "整首量宽: 用着时换歌照量")
    expectEqual(source.overlayWidestMainRow, 80, "整首量宽: 换歌后是新歌的值")
    expectEqual(source.menuBarSongRowWidth, nil, "整首量宽: 悬浮歌词在用,不连带量菜单栏那份")

    // 真窗口和编辑台预览各登记一份:一处不用了,另一处还在用就留着。
    let preview = CurrentValueSubject<Bool, Never>(true)
    let previewUse = source.trackSongWidth(.overlayBlock, while: preview)
    shown.send(false)
    expectEqual(source.overlayWidestMainRow, 80, "整首量宽: 两处登记,一处关了另一处照用")
    previewUse.cancel()
    expectEqual(source.overlayWidestMainRow, nil, "整首量宽: 凭据取消就算不用了")
    shown.send(true)
    expectEqual(source.overlayWidestMainRow, 80, "整首量宽: 重新用上时补量")
    overlay = nil
    expectEqual([source.overlayWidestMainRow, overlay == nil ? 1 : 0], [nil, 1], "整首量宽: 用它的视图没了(凭据放掉)就清空")

    expectEqual(took { menuBarShown.send(true) } > 0, true, "整首量宽: 打开菜单栏歌词当场量起步槽宽")
    expectEqual(source.menuBarSongRowWidth, 80, "整首量宽: 起步槽宽的值")
    menuBarShown.send(false)
    expectEqual(took { source.replayLyrics("", wordLyrics: first) }, 0, "整首量宽: 菜单栏歌词关掉后换歌不量")
    menuBar.cancel()

    let view = sourceText("lyrimuse/UI/LyricsOverlayView.swift")
    expectEqual(sourceHas(view, ".overlayBlock, while: Publishers.CombineLatest3(live, s.$overlayNextLineArrangement, s.$showNextLinePreview) .map { OverlayNextLineArrangement.needsSongWidth(surfaceShown: $0, arrangement: $1, showsNextLine: $2) })"),
                true, "整首量宽(契约): 悬浮歌词按窗口摆没摆着、排法、下一句三样登记")
    let controller = sourceBody("private func updateActualVisibility(isPlayingNow: Bool)", in: sourceText("lyrimuse/UI/LyricsOverlayWindowController.swift"))
    expectEqual(sourceHas(controller, "surfaceFeed.set(true) window?.orderFront(nil)"), true, "整首量宽(契约): 上屏之前先补量,第一帧就是定好的宽")
    expectEqual([sourceHas(sourceText("lyrimuse/PlaybackCoordinator.swift"), "while: Publishers.CombineLatest3(shown, s.$menuBarLyricsWidthMode, s.$menuBarLyricsContent) .combineLatest(s.$menuBarSecondaryLine, s.$menuBarTranslationInline)"),
                 sourceHas(sourceText("lyrimuse/UI/LineLayoutBudgets.swift"), "p.trackMenuBarSlotWidth(while: s.$showLyricsInMenuBar.combineLatest(MenuBarCenterLyrics.inUse).map { $0 && !$1 })"),
                 sourceHas(sourceText("lyrimuse/MenuBar/MenuBarStatusItem.swift"), "let centerable = settings.menuBarLyricsPlacement == .screenCenter ? MenuBarCenterLyrics.targetScreens() : []")
                    && sourceHas(sourceText("lyrimuse/MenuBar/MenuBarStatusItem.swift"), "if MenuBarCenterLyrics.inUse.value == centerable.isEmpty { MenuBarCenterLyrics.inUse.send(!centerable.isEmpty) } let centerScreens = settings.showLyricsInMenuBar ? centerable : []"),
                 sourceHas(sourceText("lyrimuse/UI/SectionPreviewBars.swift"), ".onAppear { songWidthUse = PlaybackCoordinator.shared.trackMenuBarSlotWidth(while: Just(true)) }")],
                [true, true, true, true], "整首量宽(契约): 菜单栏起步槽宽只在歌词开着(不在正中的窗口里)或设置页预览摆着时登记")
    let needs = { MenuBarSlotPolicy.needsSongWidth(shown: $0, adaptiveWidth: $1, showsSongTitle: $2, textMode: $3) }
    expectEqual([needs(true, true, false, .original), needs(false, true, false, .original), needs(true, false, false, .original),
                 needs(true, true, true, .original), needs(true, true, false, .translationOnly),
                 needs(true, true, false, .inlineTranslation)],
                [true, false, false, false, false, false], "整首量宽: 菜单栏起步槽宽只在自适应、显示原文歌词时量")
}
