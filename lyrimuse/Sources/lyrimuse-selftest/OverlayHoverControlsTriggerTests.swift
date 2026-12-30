import CoreGraphics
import Foundation
import LyrimuseCore

private typealias H = OverlayControlHitTest
private typealias Trigger = OverlayHoverControlsTrigger

/// 一屏布局,窗口本地坐标(左下原点)。
private struct HoverScene {
    var name: String
    var window = CGRect(x: 0, y: 0, width: 600, height: 160)
    var lyrics: CGRect? = CGRect(x: 250, y: 50, width: 100, height: 40)
    var card = CGRect(x: 0, y: 0, width: 600, height: 130)
    var pill: CGRect?
    var row: CGRect?
    var rects: [OverlayControlID: CGRect] = [:]
    var locked = false

    var chrome: CGRect? { H.chromeHoverZone(lyrics: lyrics, controlsPill: pill, controlRects: rects) }

    var layout: OverlayControlsLayout {
        .init(lyrics: lyrics, controlsPill: pill, lockedRow: row, controlRects: rects, chrome: chrome)
    }

    func hit(_ trigger: Trigger, _ point: CGPoint, showing: Bool, pending: Bool = false) -> Bool? {
        H.controlsHoverHit(trigger: trigger, at: point, positionLocked: locked, layout: layout,
                           alreadyShowing: showing, layoutPending: pending)
    }
}

/// 悬浮歌词「播放控制触发区域」:两档各自什么时候露出、什么时候收、取值、接线(04 章决策 149)。在 `overlay` 组里跑。
func checkOverlayHoverControlsTrigger() {
    func buttons(y: CGFloat) -> [OverlayControlID: CGRect] {
        [.previous: CGRect(x: 206, y: y, width: 22, height: 18), .playPause: CGRect(x: 238, y: y, width: 22, height: 18),
         .settingsMenu: CGRect(x: 370, y: y, width: 22, height: 18)]
    }
    // 控制排在卡片上方 / 下方;胶囊离卡片 4pt、比歌词宽。
    let above = HoverScene(name: "上方", pill: CGRect(x: 200, y: 134, width: 200, height: 22), rects: buttons(y: 136))
    let below = HoverScene(name: "下方", lyrics: CGRect(x: 250, y: 80, width: 100, height: 40),
                      card: CGRect(x: 0, y: 30, width: 600, height: 130),
                      pill: CGRect(x: 200, y: 4, width: 200, height: 22), rects: buttons(y: 6))
    let locked = HoverScene(name: "锁定", pill: nil, row: CGRect(x: 200, y: 134, width: 200, height: 22),
                            rects: [.unlockPill: CGRect(x: 289, y: 134, width: 22, height: 22)], locked: true)

    // ---- 「仅按钮」:逐点 ----
    for scene in [above, below] {
        let pill = scene.pill!, lyrics = scene.lyrics!
        let onLyrics = CGPoint(x: lyrics.midX, y: lyrics.midY)
        let seam = CGPoint(x: pill.midX, y: pill.midY > scene.card.midY ? pill.minY - 3.5 : pill.maxY + 3.5)
        let sides = [CGPoint(x: pill.minX - 12, y: pill.midY), CGPoint(x: pill.maxX + 12, y: pill.midY)]
        let gap = CGPoint(x: 233, y: pill.midY)
        expectEqual(H.control(at: gap, in: scene.rects), nil, "触发区域/\(scene.name): 取的那一点确实在两颗按钮之间")
        for showing in [false, true] {
            expectEqual(scene.hit(.controlsOnly, onLyrics, showing: showing), false,
                        "触发区域/\(scene.name): 仅按钮,碰到歌词不露、露着也收(露着=\(showing))")
            expectEqual([scene.hit(.controlsOnly, CGPoint(x: 249, y: pill.midY), showing: showing), scene.hit(.controlsOnly, gap, showing: showing)],
                        [true, true], "触发区域/\(scene.name): 仅按钮,按钮上和按钮之间都露(露着=\(showing))")
            expectEqual(sides.map { scene.hit(.controlsOnly, $0, showing: showing) }, [false, false],
                        "触发区域/\(scene.name): 仅按钮,胶囊两侧空白不露(露着=\(showing))")
            expectEqual(scene.hit(.controlsOnly, seam, showing: showing), false,
                        "触发区域/\(scene.name): 仅按钮,贴着卡片的缝不露(露着=\(showing))")
        }
        let edges = [CGPoint(x: pill.minX - 2, y: pill.midY), CGPoint(x: pill.maxX + 2, y: pill.midY),
                     CGPoint(x: pill.midX, y: pill.minY - 2), CGPoint(x: pill.midX, y: pill.maxY + 2)]
        expectEqual(edges.map { scene.hit(.controlsOnly, $0, showing: false) }, [false, false, false, false],
                    "触发区域/\(scene.name): 进入不比画出来的胶囊大")
        expectEqual(edges.map { scene.hit(.controlsOnly, $0, showing: true) }, [true, true, true, true],
                    "触发区域/\(scene.name): 露着时四边各多留一点,压着边沿不闪")
        expectEqual([scene.hit(.lyricsAndControls, onLyrics, showing: false), scene.hit(.lyricsAndControls, gap, showing: false),
                     scene.hit(.lyricsAndControls, seam, showing: true)],
                    [true, false, true], "触发区域/\(scene.name): 默认档照旧由歌词叫出来,露着时缝里不收")
    }
    expectEqual(H.controlsOnlyExitMargin > 0 && H.controlsOnlyExitMargin < 4, true, "触发区域: 退出余量小于胶囊到卡片的缝")

    // ---- 锁定:认没锁定时那一整排,露的、点得到的只有解锁键 ----
    let unlock = locked.rects[.unlockPill]!, row = locked.row!
    for showing in [false, true] {
        expectEqual([CGPoint(x: 300, y: 70), CGPoint(x: 300, y: row.minY - 3.5), CGPoint(x: row.minX - 12, y: row.midY),
                     CGPoint(x: row.maxX + 12, y: row.midY)].map { locked.hit(.controlsOnly, $0, showing: showing) },
                    [false, false, false, false], "触发区域/锁定: 仅按钮,歌词、缝、那一排两侧都不露解锁键(露着=\(showing))")
        expectEqual([row.minX + 1, unlock.midX, row.maxX - 1].map { locked.hit(.controlsOnly, CGPoint(x: $0, y: row.midY), showing: showing) },
                    [true, true, true], "触发区域/锁定: 仅按钮,那一整排的任意位置都露解锁键(露着=\(showing))")
    }
    func state(_ scene: HoverScene, _ trigger: Trigger, _ point: CGPoint, showing: Bool, inside: Bool = true,
               enabled: Bool = true) -> OverlayControlsState {
        H.controlsState(at: point, insideWindow: inside, layout: scene.layout, trigger: trigger, positionLocked: scene.locked,
                        hoverControlsEnabled: enabled, adjustingWidth: false, alreadyShowing: showing, sidePending: false,
                        lockSwitch: .init(), now: 0)
    }
    let blank = CGPoint(x: row.minX + 30, y: row.midY)
    expectEqual([state(locked, .controlsOnly, blank, showing: false), state(locked, .controlsOnly, CGPoint(x: unlock.midX, y: unlock.midY), showing: true)],
                [.init(showing: true, hovered: nil, takesClicks: false), .init(showing: true, hovered: .unlockPill, takesClicks: true)],
                "触发区域/锁定: 那一排的空白处露着解锁键、点击照旧穿透,只有解锁键自己接点击")
    var noRow = locked; noRow.row = nil
    expectEqual(noRow.hit(.controlsOnly, CGPoint(x: unlock.midX, y: unlock.midY), showing: false), false,
                "触发区域/锁定: 那一排没上报就不露,不拿解锁键顶替")
    // 默认档不认那一排:有没有上报都一样。
    var changed = 0
    for x in stride(from: 0.0, through: 600, by: 5) { for y in stride(from: 0.0, through: 160, by: 4) { for showing in [false, true] {
        let point = CGPoint(x: x, y: y)
        if state(locked, .lyricsAndControls, point, showing: showing) != state(noRow, .lyricsAndControls, point, showing: showing) { changed += 1 }
    } } }
    expectEqual(changed, 0, "触发区域/锁定: 默认档不受那一整排影响")
    // 露着 = 判据,接点击 = 压着看得见的键:两档各场景逐点对拍。
    var mismatched = 0
    for scene in [above, below, locked] { for trigger in Trigger.allCases { for enabled in [false, true] { for showing in [false, true] { for inside in [false, true] {
        for x in stride(from: 0.0, through: 600, by: 7) { for y in stride(from: 0.0, through: 160, by: 5) {
            let point = CGPoint(x: x, y: y), got = state(scene, trigger, point, showing: showing, inside: inside, enabled: enabled)
            let shows = inside && (scene.hit(trigger, point, showing: showing) ?? true)
            let key = H.hoveredControl(at: point, in: scene.rects, insideWindow: inside, hovering: shows, positionLocked: scene.locked, hoverControlsEnabled: enabled)
            if got != .init(showing: shows, hovered: key, takesClicks: key != nil) { mismatched += 1 }
        } }
    } } } } }
    expectEqual(mismatched, 0, "触发区域: 平时露不露看触发区域,接不接点击只看压没压着看得见的键")
    expectEqual(locked.hit(.lyricsAndControls, CGPoint(x: 300, y: 70), showing: false), true, "触发区域/锁定: 默认档碰歌词照旧露解锁键")
    // 刚锁定、刚解锁的那一拍:手里还是另一种状态的矩形,不拿它顶替。
    var justLocked = above; justLocked.locked = true
    var justUnlocked = locked; justUnlocked.locked = false
    expectEqual([justLocked.hit(.controlsOnly, CGPoint(x: 300, y: 145), showing: false),
                 justUnlocked.hit(.controlsOnly, CGPoint(x: 300, y: 145), showing: false)],
                [false, false], "触发区域/锁定: 只认当前这种状态自己的矩形")
    // 两档 × 锁不锁:露出来之后,那一颗键都点得到。
    for trigger in Trigger.allCases {
        for scene in [above, below, locked] {
            let id: OverlayControlID = scene.locked ? .unlockPill : .playPause
            let at = CGPoint(x: scene.rects[id]!.midX, y: scene.rects[id]!.midY)
            let shows = trigger == .controlsOnly ? scene.hit(trigger, at, showing: false) : scene.hit(trigger, at, showing: true)
            expectEqual(H.hoveredControl(at: at, in: scene.rects, insideWindow: true, hovering: shows ?? true,
                                         positionLocked: scene.locked, hoverControlsEnabled: true),
                        id, "触发区域: \(trigger.rawValue) \(scene.name),露出来的键点得到")
        }
    }

    // ---- 没上报、换边 ----
    for missing in [nil, CGRect(x: 249, y: 145, width: 0, height: 0)] as [CGRect?] {
        var scene = above; scene.pill = missing
        expectEqual([false, true].map { scene.hit(.controlsOnly, CGPoint(x: 249, y: 145), showing: $0) }, [false, false],
                    "触发区域: 仅按钮,胶囊没上报就不露,不退回按钮矩形或整窗")
    }
    let empty = HoverScene(name: "空", lyrics: nil, pill: nil)
    expectEqual([empty.hit(.controlsOnly, CGPoint(x: 300, y: 80), showing: false), empty.hit(.lyricsAndControls, CGPoint(x: 300, y: 80), showing: false)],
                [false, nil], "触发区域: 什么都没上报时,仅按钮不露,默认档照旧交回整窗判定")
    let probes = [CGPoint(x: 300, y: 145), CGPoint(x: 300, y: 15), CGPoint(x: 300, y: 70)]
    expectEqual([false, true].map { showing in probes.map { above.hit(.controlsOnly, $0, showing: showing, pending: true) } },
                [[false, false, false], [true, true, true]], "触发区域: 仅按钮,换边等新矩形时维持原样")
    expectEqual([above.hit(.lyricsAndControls, probes[2], showing: false, pending: true),
                 above.hit(.lyricsAndControls, probes[1], showing: true, pending: true)],
                [true, false], "触发区域: 默认档换边时照旧当场判")

    // ---- 铺网:默认档跟滞后闸逐点一致;仅按钮进得去的点,露着时也在里面 ----
    var noPill = above; noPill.pill = nil
    var noLyrics = above; noLyrics.lyrics = nil
    var differs = 0, unstable = 0, tooWide = 0, count = 0
    for scene in [above, below, locked, noPill, noLyrics, empty] {
        for x in stride(from: -10.0, through: 610, by: 3) {
            for y in stride(from: -10.0, through: 170, by: 2) {
                let point = CGPoint(x: x, y: y)
                count += 1
                for showing in [false, true] {
                    for pending in [false, true]
                    where scene.hit(.lyricsAndControls, point, showing: showing, pending: pending)
                        != H.chromeHoverHit(at: point, lyrics: scene.lyrics, chrome: scene.chrome, alreadyShowing: showing) {
                        differs += 1
                    }
                }
                let enters = scene.hit(.controlsOnly, point, showing: false) == true
                if enters, scene.hit(.controlsOnly, point, showing: true) != true { unstable += 1 }
                let drawn = scene.locked ? scene.row : scene.pill
                if enters != (drawn?.contains(point) ?? false) { tooWide += 1 }
            }
        }
    }
    expectEqual([count > 50_000, differs == 0, unstable == 0, tooWide == 0], [true, true, true, true],
                "触发区域: 铺网 —— 默认档跟原来逐点一致,仅按钮进入区就是那一整排、边界不抖")

    // ---- 取值与接线 ----
    expectEqual([Trigger.stored(nil), .stored(""), .stored("nope"), .stored("lyricsAndControls"), .stored("controlsOnly")],
                [.lyricsAndControls, .lyricsAndControls, .lyricsAndControls, .lyricsAndControls, .controlsOnly],
                "触发区域: 没存过、不认得都是「歌词和按钮」")
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lyrimuse")
    func app(_ path: String) -> String { (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    let settings = app("Settings/AppSettings.swift")
    expectEqual([sourceHas(settings, "overlayHoverControlsTrigger = .stored(defaults.string(forKey: Keys.overlayHoverControlsTrigger))"),
                 sourceCount(settings, "forKey: Keys.overlayHoverControlsTrigger)") == 2,
                 sourceBytes(app("Settings/ColorTheme.swift"), contain: "overlayHoverControlsTrigger")],
                [true, true, false], "触发区域: 启动只读不写回,只有改了才存;配色主题不带")
    let rows = app("UI/OverlayBehaviorSettingsRows.swift")
    expectEqual([sourceHas(rows, "if item == .showHoverControls, showsControls { OverlayHoverControlsTriggerCell() }"),
                 sourceHas(rows, "let showsControls = settings.overlayShowHoverControls")],
                [true, true], "触发区域: 只在「悬停时显示播放控制」开着时出现,紧跟在它后面")
    let controller = app("UI/LyricsOverlayWindowController.swift")
    let mouse = sourceBody("private func handleMouseEvent(type: NSEvent.EventType,", in: controller)
    expectEqual([sourceHas(mouse, "trigger: hoverControlsTrigger, positionLocked: isPositionLocked,"),
                 sourceHas(mouse, "alreadyShowing: isHoveringForControls, sidePending: awaitingFlippedLayout,"),
                 sourceHas(mouse, "controlsPill: controlsHotZoneLocal, lockedRow: lockedRowLocal,"),
                 sourceHas(mouse, "chromeHoverHit("), sourceHas(mouse, "controlsHoverHit(")],
                [true, true, true, false, false], "触发区域接线: 鼠标移动按当前这一档判,只走这一个入口")
    expectEqual([sourceHas(controller, "self.hoverControlsTrigger = newValue self.rejudgeHover()"),
                 sourceHas(sourceBody("private func layoutReported() {", in: controller),
                           "hoverControlsTrigger == .controlsOnly, isHoveringForControls else { return } rejudgeHover()")],
                [true, true], "触发区域接线: 换档当场重判,换边报完新矩形再判")
}

/// 照控制器的接法把一串鼠标事件喂给 Core:点一下就地换按钮、新矩形晚一拍报来、连击还在继续。
private struct LockSwitchRun {
    var trigger: Trigger
    var unlocked: HoverScene
    var locked: HoverScene
    var isLocked: Bool
    var point: CGPoint
    var now: TimeInterval = 100
    var interval: TimeInterval = 0.5
    var pendingLayout: Bool?
    var laidOutLocked: Bool
    var shown = false
    var takes = false
    var lock = OverlayLockSwitch()
    var log: [String] = []

    init(_ trigger: Trigger, unlocked: HoverScene, locked: HoverScene, startLocked: Bool, at point: CGPoint) {
        self.trigger = trigger
        self.unlocked = unlocked
        self.locked = locked
        isLocked = startLocked
        laidOutLocked = startLocked
        self.point = point
    }

    var scene: HoverScene { laidOutLocked ? locked : unlocked }

    mutating func judge() {
        lock.pointerMoved(to: point)
        let state = H.controlsState(
            at: point, insideWindow: true, layout: scene.layout, trigger: trigger, positionLocked: isLocked,
            hoverControlsEnabled: true, adjustingWidth: false, alreadyShowing: shown, sidePending: false,
            lockSwitch: lock, now: now)
        shown = state.showing
        takes = state.takesClicks
    }

    /// 先经过歌词(默认档靠它露出来)再停到那颗键上。
    mutating func approach() {
        let target = point
        point = CGPoint(x: scene.lyrics!.midX, y: scene.lyrics!.midY); judge()
        point = target; judge()
    }

    mutating func press() {
        if !takes { log.append("漏"); return }
        if lock.swallowsPress(at: point, now: now, interval: interval) { log.append("吞"); return }
        let id = H.hoveredControl(at: point, in: scene.rects, insideWindow: true, hovering: shown, positionLocked: isLocked,
                                  hoverControlsEnabled: true)
        log.append(id?.rawValue ?? "空")
        guard id == .lock || id == .unlockPill else { return }
        lock.clicked(at: point, now: now, interval: interval)
        isLocked = id == .lock
        lock.switched(now: now)
        takes = lock.holdsClicks(now: now)
        if isLocked { shown = false }
    }

    mutating func layoutArrives() {
        laidOutLocked = isLocked
        if lock.layoutReported(hasUnlockPill: scene.rects[.unlockPill] != nil, positionLocked: isLocked), shown || takes { judge() }
    }

    mutating func wait(_ seconds: TimeInterval) {
        now += seconds
        if !lock.holdsClicks(now: now) { lock.release(); if shown || takes { judge() } }
    }
}

/// 点「锁定」「解锁」后鼠标不动、接着连点:后面几下归这扇窗、不触发换上来的按钮;连击断了按指针此刻的位置重判(04 章决策 151)。
func checkOverlayLockSwitch() {
    // 三种对齐下解锁键落在那一排的左端、正中、右端,底下分别是上一首、展开、关闭。
    let row = CGRect(x: 200, y: 134, width: OverlayControlsRow.width(hasFavorite: false), height: 22)
    var x = row.minX + OverlayControlsRow.horizontalPadding, rects: [OverlayControlID: CGRect] = [:]
    for id in [.previous, .playPause, .next, nil, .expandToLyricsWindow, .adjustWidth, .settingsMenu, .lock, .closeOverlay] as [OverlayControlID?] {
        let size = id == nil ? OverlayControlsRow.dividerWidth : id == .playPause ? OverlayControlsRow.primaryButtonSize : OverlayControlsRow.buttonSize
        if let id { rects[id] = CGRect(x: x, y: row.midY - size / 2, width: size, height: size) }
        x += size + OverlayControlsRow.spacing
    }
    expectEqual([x - OverlayControlsRow.spacing + OverlayControlsRow.horizontalPadding, OverlayControlsRow.width(hasFavorite: true) - row.width],
                [row.maxX, OverlayControlsRow.buttonSize + OverlayControlsRow.spacing], "锁定切换: 算出来的排宽就是一颗颗排出来的宽")
    let unlocked = HoverScene(name: "没锁定", pill: row, rects: rects)
    for (name, keyX, under) in [("靠左", row.minX + 2, OverlayControlID.previous), ("居中", row.midX - 11, .expandToLyricsWindow),
                                ("靠右", row.maxX - 24, .closeOverlay)] {
        let key = CGRect(x: keyX, y: 134, width: 22, height: 22), at = CGPoint(x: key.midX, y: key.midY)
        let locked = HoverScene(name: "锁定", pill: nil, row: row, rects: [.unlockPill: key], locked: true)
        for trigger in Trigger.allCases {
            for layoutLate in [false, true] {
                let what = "锁定切换/解锁 \(name) \(trigger.rawValue) 新矩形\(layoutLate ? "晚于" : "早于")第二下"
                var run = LockSwitchRun(trigger, unlocked: unlocked, locked: locked, startLocked: true, at: at)
                run.approach()
                expectEqual([run.shown, run.takes], [true, true], "\(what): 起点露着、接住")
                run.press()
                if !layoutLate { run.now += 0.02; run.layoutArrives() }
                run.now += 0.15; run.press()
                if layoutLate { run.now += 0.02; run.layoutArrives() }
                run.now += 0.15; run.press()
                expectEqual(run.log, ["unlockPill", "吞", "吞"], "\(what): 后两下吞掉,不触发、不漏到下层")
                run.wait(0.6)
                expectEqual([run.isLocked, run.shown, run.takes], [false, true, true], "\(what): 停下来之后按钮排露着、照旧接住")
                run.press()
                expectEqual(run.log.last, under.rawValue, "\(what): 停下来之后再点才算点新按钮")
            }
            // 点一下就停:不动鼠标也恢复接住。
            var once = LockSwitchRun(trigger, unlocked: unlocked, locked: locked, startLocked: true, at: at)
            once.approach(); once.press(); once.now += 0.02; once.layoutArrives(); once.wait(0.6)
            expectEqual([once.shown, once.takes], [true, true], "锁定切换/解锁 \(name) \(trigger.rawValue): 只点一下、鼠标不动,恢复接住")
        }
    }
    // 锁定:后几下也不漏;停下来之后那里没有按钮,放回穿透。
    let center = CGRect(x: row.midX - 11, y: 134, width: 22, height: 22)
    let locked = HoverScene(name: "锁定", pill: nil, row: row, rects: [.unlockPill: center], locked: true)
    let onLock = CGPoint(x: rects[.lock]!.midX, y: row.midY)
    for trigger in Trigger.allCases {
        var run = LockSwitchRun(trigger, unlocked: unlocked, locked: locked, startLocked: false, at: onLock)
        run.approach(); run.press(); run.now += 0.15; run.press(); run.now += 0.02; run.layoutArrives(); run.now += 0.15; run.press()
        expectEqual(run.log, ["lock", "吞", "吞"], "锁定切换/锁定 \(trigger.rawValue): 连点不漏到下层")
        run.wait(0.6)
        expectEqual([run.isLocked, run.shown, run.takes], [true, trigger == .controlsOnly, false],
                    "锁定切换/锁定 \(trigger.rawValue): 停下来之后放回穿透,仅按钮档露着解锁键")
    }

    // ---- 这一小段本身 ----
    let spot = CGPoint(x: 50, y: 50)
    var hold = OverlayLockSwitch()
    expectEqual([hold.holdsClicks(now: 0), hold.layoutPending(now: 0), hold.swallowsPress(at: spot, now: 0, interval: 0.5)],
                [false, false, false], "锁定切换: 平时不吞点击")
    hold.clicked(at: spot, now: 10, interval: 0.5)
    expectEqual([hold.holdsClicks(now: 10.49), hold.holdsClicks(now: 10.5)], [true, false], "锁定切换: 过了双击间隔就放手")
    expectEqual(hold.swallowsPress(at: spot, now: 10.4, interval: 0.5), true, "锁定切换: 间隔之内的后一下吞掉")
    expectEqual([hold.holdsClicks(now: 10.89), hold.holdsClicks(now: 10.9)], [true, false], "锁定切换: 每吞一下从头计时")
    expectEqual(hold.swallowsPress(at: spot, now: 11, interval: 0.5), false, "锁定切换: 间隔过了的按下不吞,哪怕还没轮到放手")
    hold.clicked(at: spot, now: 20, interval: 5)
    expectEqual([hold.holdsClicks(now: 20.99), hold.holdsClicks(now: 21)], [true, false], "锁定切换: 双击间隔调得很长也最多留一秒")
    hold.clicked(at: spot, now: 30, interval: 0.5)
    hold.pointerMoved(to: CGPoint(x: 53, y: 50))
    expectEqual(hold.holdsClicks(now: 30.1), true, "锁定切换: 手抖不算挪开")
    hold.pointerMoved(to: CGPoint(x: 55, y: 50))
    expectEqual(hold.holdsClicks(now: 30.1), false, "锁定切换: 挪开就放手")
    hold.clicked(at: spot, now: 40, interval: 0.5)
    expectEqual(hold.swallowsPress(at: CGPoint(x: 60, y: 50), now: 40.1, interval: 0.5), false, "锁定切换: 点在别处不吞")
    hold.switched(now: 50)
    expectEqual([hold.layoutPending(now: 50.4), hold.layoutPending(now: 50.5), hold.holdsClicks(now: 50.1)], [true, false, false],
                "锁定切换: 从菜单、快捷键切的只等新矩形、不留点击;一直没报来就不再等")
    expectEqual([hold.layoutReported(hasUnlockPill: false, positionLocked: true), hold.layoutReported(hasUnlockPill: true, positionLocked: true),
                 hold.layoutReported(hasUnlockPill: true, positionLocked: true)], [false, true, false],
                "锁定切换: 另一种状态的矩形不算报来,报来只算一次")
    // 从快捷键解锁、指针压着解锁键:等矩形的那一拍不认按钮也不接点击,报来之后按指针位置重判。
    var fromKeyboard = OverlayLockSwitch()
    fromKeyboard.switched(now: 0)
    func afterSwitch(_ scene: HoverScene) -> OverlayControlsState {
        H.controlsState(at: CGPoint(x: center.midX, y: center.midY), insideWindow: true, layout: scene.layout, trigger: .controlsOnly,
                        positionLocked: false, hoverControlsEnabled: true, adjustingWidth: false, alreadyShowing: true,
                        sidePending: false, lockSwitch: fromKeyboard, now: 0.1)
    }
    expectEqual(afterSwitch(locked), .init(showing: true, hovered: nil, takesClicks: false), "锁定切换: 新矩形报来之前不认旧按钮")
    _ = fromKeyboard.layoutReported(hasUnlockPill: false, positionLocked: false)
    expectEqual(afterSwitch(unlocked), .init(showing: true, hovered: .expandToLyricsWindow, takesClicks: true),
                "锁定切换: 报来之后压着哪颗接哪颗")

    // 控制排换了边、新矩形还没报来:指针在旧胶囊外也维持原样。
    for pending in [false, true] {
        let state = H.controlsState(
            at: CGPoint(x: row.midX, y: row.minY - 40), insideWindow: true, layout: unlocked.layout, trigger: .controlsOnly,
            positionLocked: false, hoverControlsEnabled: true, adjustingWidth: false, alreadyShowing: true,
            sidePending: pending, lockSwitch: OverlayLockSwitch(), now: 0)
        expectEqual([state.showing, state.takesClicks], [pending, false], "触发区域: 换边等新矩形=\(pending),露着的\(pending ? "先不收" : "收起")")
    }

    // ---- 高度动画途中的指针 ----
    let content = CGRect(x: 40, y: 4, width: 22, height: 22)
    for (from, to) in [(298.0, 204.0), (204, 298)] as [(CGFloat, CGFloat)] {
        var topOff = 0, bottomOff = 0, rawOff = 0
        for step in 0...20 {
            let height = from + (to - from) * CGFloat(step) / 20
            let spot = CGPoint(x: 51, y: 15)
            // 贴顶:内容离窗顶不变。贴底:内容(高 180)跟着窗底。
            let top = CGPoint(x: spot.x, y: height - spot.y)
            let topRect = H.windowLocalRect(swiftUI: content, windowHeight: to)
            if !topRect.contains(H.pointMatchingRects(top, windowHeight: height, rectsHeight: to, anchorsBottom: false)) { topOff += 1 }
            if !topRect.contains(top) { rawOff += 1 }
            let bottomRect = H.windowLocalRect(swiftUI: content, windowHeight: to,
                                               contentTopInset: H.contentTopInset(anchorsBottom: true, windowHeight: to, contentHeight: 180))
            if !bottomRect.contains(H.pointMatchingRects(CGPoint(x: spot.x, y: 180 - spot.y), windowHeight: height, rectsHeight: to, anchorsBottom: true)) { bottomOff += 1 }
        }
        expectEqual([topOff, bottomOff, rawOff > 10 ? 1 : 0], [0, 0, 1], "高度动画 \(from)→\(to): 指针停在键上,每一帧都命中(不补的话大半程落空)")
    }
    expectEqual(H.pointMatchingRects(CGPoint(x: 7, y: 9), windowHeight: 120, rectsHeight: 120, anchorsBottom: false), CGPoint(x: 7, y: 9),
                "高度动画: 没在动画里就是原样")

    // ---- 跟不跟歌词块走 ----
    for alignment in OverlayDuetAlignmentOverride.allCases {
        expectEqual([Trigger.lyricsAndControls, .controlsOnly].map { $0.controlsFollowLyrics(backgroundVisible: false, alignment: alignment) },
                    [true, alignment != .automatic], "触发区域/对齐 \(alignment.rawValue): 背景透明时,只有仅按钮加自动固定居中")
        expectEqual(Trigger.allCases.map { $0.controlsFollowLyrics(backgroundVisible: true, alignment: alignment) }, [false, false],
                    "触发区域/对齐 \(alignment.rawValue): 有背景时都不跟")
    }

    // ---- 接线 ----
    let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lyrimuse/UI")
    func app(_ name: String) -> String { (try? String(contentsOf: ui.appendingPathComponent(name), encoding: .utf8)) ?? "" }
    let controller = app("LyricsOverlayWindowController.swift"), view = app("LyricsOverlayView.swift")
    let mouse = sourceBody("private func handleMouseEvent(type: NSEvent.EventType,", in: controller)
    let setLocked = sourceBody("func setLocked(_ locked: Bool) {", in: controller)
    expectEqual([sourceHas(mouse, "lockSwitch.swallowsPress(at: pointerLocation, now: uptime, interval: NSEvent.doubleClickInterval) { scheduleLockSwitchEnd() return }"),
                 sourceHas(mouse, "clickControl(.unlockPill, at: NSEvent.mouseLocation)"), sourceHas(mouse, "clickControl(id, at: loc)"),
                 sourceHas(mouse, "performControlAction("), sourceHas(mouse, "setControlCapture(controls.takesClicks)"),
                 sourceHas(mouse, "lockSwitch: lockSwitch, now: uptime)")],
                [true, true, true, false, true, true], "锁定切换接线: 按下先看是不是连击,点按钮都走 clickControl,接管点击跟着判定走")
    expectEqual([sourceHas(setLocked, "if locked != isPositionLocked { lockSwitch.switched(now: uptime) } isPositionLocked = locked"),
                 sourceHas(setLocked, "controlCaptured = lockSwitch.holdsClicks(now: uptime)"),
                 sourceHas(setLocked, "window?.ignoresMouseEvents = !controlCaptured || debugPointer != nil"),
                 sourceHas(setLocked, "clearControlsHoverState()")],
                [true, true, true, false], "锁定切换接线: 切换时按连击断没断决定放不放回穿透")
    expectEqual([sourceHas(sourceBody("private func updateControlRects(", in: controller), "self?.rejudgeHover()"),
                 sourceHas(sourceBody("private func scheduleLockSwitchEnd() {", in: controller), "self?.lockSwitch.release() self?.rejudgeHover()"),
                 sourceHas(sourceBody("private func yieldPointerCaptureToScroll() {", in: controller), "lockSwitch.release()"),
                 sourceHas(sourceBody("private func clearControlsHoverState() {", in: controller), "lockSwitch.release()")],
                [true, true, true, true], "锁定切换接线: 新矩形报来、连击断了都重判;滚动和窗口藏起来当场放手")
    let hitPoint = sourceBody("private func hitPoint(", in: controller)
    expectEqual([sourceHas(hitPoint, "rectsHeight: baseFrame(of: window).height, anchorsBottom: placementMode.anchorsBottom)"),
                 sourceCount(controller, "convertPoint(fromScreen:") == 2 + sourceCount(controller, "`convertPoint(fromScreen:"),
                 sourceHas(mouse, "let localPoint = hitPoint(loc, in: window)"), sourceHas(mouse, "OverlayWidthDrag.edge(at: localPoint")],
                [true, true, true, false], "高度动画接线: 比矩形的点都走 hitPoint,只有比窗口边缘用没补过的")
    let row_ = sourceBody("private var playbackControls: some View {", in: view)
    expectEqual([sourceCount(row_, "iconButton(."), sourceCount(row_, "iconButton(.favorite"), sourceCount(row_, "Rectangle()")],
                [OverlayControlsRow.plainButtonCount + 2, 1, 1], "锁定切换: 那一排的件数跟 OverlayControlsRow 对得上")
    expectEqual([sourceHas(view, ".frame(width: OverlayControlsRow.width(hasFavorite: playback.isFavorited != nil), alignment: controlsFrameAlignment)"),
                 sourceHas(view, "key: LockedControlsRowPreferenceKey.self"),
                 sourceHas(view, "s.$overlayHoverControlsTrigger.removeDuplicates().sink { [weak self] in self?.hoverControlsTrigger = $0 }")],
                [true, true, true], "触发区域接线: 锁定时照整排的宽和方向上报,视图跟着设置里那一档定居中")
}
