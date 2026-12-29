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
    var rects: [OverlayControlID: CGRect] = [:]
    var locked = false

    var chrome: CGRect? { H.chromeHoverZone(lyrics: lyrics, controlsPill: pill, controlRects: rects) }

    func hit(_ trigger: Trigger, _ point: CGPoint, showing: Bool, pending: Bool = false) -> Bool? {
        H.controlsHoverHit(trigger: trigger, at: point, positionLocked: locked, lyrics: lyrics, controlsPill: pill,
                           controlRects: rects, chrome: chrome, alreadyShowing: showing, layoutPending: pending)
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
    let locked = HoverScene(name: "锁定", pill: nil, rects: [.unlockPill: CGRect(x: 270, y: 134, width: 60, height: 22)], locked: true)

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

    // ---- 锁定 ----
    let unlock = locked.rects[.unlockPill]!
    for showing in [false, true] {
        expectEqual([locked.hit(.controlsOnly, CGPoint(x: 300, y: 70), showing: showing),
                     locked.hit(.controlsOnly, CGPoint(x: unlock.midX, y: unlock.midY), showing: showing),
                     locked.hit(.controlsOnly, CGPoint(x: unlock.minX - 12, y: unlock.midY), showing: showing)],
                    [false, true, false], "触发区域/锁定: 仅按钮,碰歌词不露解锁键,移到解锁键上才露(露着=\(showing))")
    }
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
                let drawn = scene.locked ? scene.rects[.unlockPill] : scene.pill
                if enters != (drawn?.contains(point) ?? false) { tooWide += 1 }
            }
        }
    }
    expectEqual([count > 50_000, differs == 0, unstable == 0, tooWide == 0], [true, true, true, true],
                "触发区域: 铺网 —— 默认档跟原来逐点一致,仅按钮进入区就是画出来的那一块、边界不抖")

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
    expectEqual([sourceHas(mouse, "trigger: hoverControlsTrigger, at: localPoint, positionLocked: isPositionLocked,"),
                 sourceHas(mouse, "alreadyShowing: isHoveringForControls, layoutPending: awaitingFlippedLayout) ?? true)"),
                 sourceHas(mouse, "chromeHoverHit(")],
                [true, true, false], "触发区域接线: 鼠标移动按当前这一档判,只走这一个入口")
    expectEqual([sourceHas(controller, "self.hoverControlsTrigger = newValue self.rejudgeHover()"),
                 sourceHas(sourceBody("private func layoutReported() {", in: controller),
                           "hoverControlsTrigger == .controlsOnly, isHoveringForControls else { return } rejudgeHover()")],
                [true, true], "触发区域接线: 换档当场重判,换边报完新矩形再判")
}
