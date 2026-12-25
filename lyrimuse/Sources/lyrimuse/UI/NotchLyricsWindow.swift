import AppKit

// 灵动岛/刘海样式悬浮歌词窗口本体——跟 LyricsOverlayWindow 平行的独立实现(不改造
// 那个类去兼容两种形态,复杂度和风险都更高,见 NotchLyricsWindowController 顶部
// 注释)。NSPanel 技术方案逐项照抄 LyricsOverlayWindow(无边框+常驻置顶+跨 Space/
// 全屏应用可见+不抢焦点),唯一差异:isMovableByWindowBackground = false——灵动岛
// 的位置是算出来的、贴死在屏幕顶部居中,不像经典悬浮窗那样允许用户拖拽换位置,
// "锁定位置"这个概念对这个新样式不适用(没有可拖拽的位置需要锁,也没有位置持久化)。
// 改帧入口先夹在屏幕内(ScreenClampedPanel,崩溃 C12,05 章决策 208)。
final class NotchLyricsWindow: ScreenClampedPanel {
    /// 灵动岛窗口的 `collectionBehavior`。切桌面后换出来的窗口还不在当前桌面时,控制器去掉再加上这一套(05 章决策 188)。
    static let spaceCollectionBehavior: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle
    ]

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        // hasShadow=true 会导致顶边有一小条不是纯黑:AppKit 给无边框透明窗口自动算
        // 阴影时,会在窗口内容的最外沿采样出一圈很淡的灰色(跟具体卡片颜色无关,固定
        // 在纯黑背景上尤其扎眼,磨砂玻璃因为本身半透明才不明显),这条窗口贴死在屏幕
        // 物理最顶边、这一圈阴影没有地方可以画到窗口外面,于是内嵌到了可见区域里。
        // 这个卡片设计上就是要"从刘海里长出来"、跟屏幕边缘融为一体,本来就不需要经典
        // 悬浮窗那种浮在桌面上方的阴影观感,直接关掉阴影,而不是想办法把阴影完全画到
        // 窗口外面。
        hasShadow = false
        // 磨砂玻璃背景(.thickMaterial)本身会跟随当前 NSAppearance 在浅色/深色两套
        // 材质之间切换——这个悬浮窗设计上任何时候都该是深色磨砂(白字), 不该因为用户
        // 系统外观是浅色模式就跟着变成一块刺眼的白色玻璃。固定成 .darkAqua。
        appearance = NSAppearance(named: .darkAqua)
        // 经典悬浮窗用 .floating 就够了,因为它平时待在屏幕中段,从没需要跟系统菜单栏
        // 抢那一条像素。这个新样式恰恰要贴到菜单栏/刘海所在的那一整条——.floating(3)和
        // .statusBar(25,仅比 .mainMenu=24 高一级)都不够,frame 就算顶到了 y=0、
        // CGWindowListCopyWindowInfo 也报告 isOnscreen/alpha 都正常,肉眼看依然"什么也
        // 不显示"——CGWindowListCopyWindowInfo 的 layer 只反映请求的 window level,不
        // 代表真的绕过了系统菜单栏/刘海自己那条专属渲染层,同 level 或更低的东西会被
        // 那条专属层直接盖住,截图工具目前也测不出这层遮挡关系(截图能看到但肉眼看
        // 不到)。要用 .screenSaver(比 .statusBar 还高好几级)才贴得进刘海那一条,
        // NSPanel + .nonactivatingPanel 在这个级别不需要任何私有 API。
        level = .screenSaver
        // 跟 LyricsOverlayWindow 同一套 flag,含义见那个文件的注释:.fullScreenAuxiliary
        // 让它能显示在"某个 App 已全屏"那个 Space 上面,.canJoinAllSpaces 跟着切 Space
        // 走不用每次重新显示。
        collectionBehavior = Self.spaceCollectionBehavior
        isMovableByWindowBackground = false
        // isMovable = false 是为了避开 macOS(Sequoia 起)窗口平铺(Window Tiling)
        // 拖拽时的"可平铺目标"高亮提示:拖动任意窗口经过屏幕顶部时,系统会判断这个
        // 位置上是否有"可以平铺"的窗口、给它蒙一层蓝色高亮,这份判断依据之一是
        // NSWindow.isMovable。这个窗口本来就不允许用户以任何方式移动(位置永远是
        // recomputeGeometry() 算出来贴死在刘海上的,连 isMovableByWindowBackground
        // 都是 false),显式把 isMovable 也关掉——只影响"用户能不能移动这个窗口"
        // (拖标题栏/Option-拖/窗口菜单的"移动"命令),不影响 recomputeGeometry() 里
        // 用的 setFrame(_:display:animate:) 这类程序化定位,把它标成"不可移动"让
        // 系统平铺功能的高亮探测跳过它。
        isMovable = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
    }

    // 经典悬浮窗(LyricsOverlayWindow)把这两个都锁 false,因为它没有必要跟系统菜单栏
    // 抢渲染层级。这个样式要贴进刘海那一条,canBecomeKey 放开成 true。.nonactivatingPanel
    // 本身已经保证"能变成 key 窗口"这件事不会连带激活/抢占整个 App(不会有 Dock 图标
    // 跳动、不会切菜单栏),所以放开 canBecomeKey 不等于开始抢别的 App 的焦点。
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    // 能成为 key,但只在点到真正要键盘的控件时才成为(NSPanel.becomesKeyOnlyIfNeeded)。灵动岛里的按钮都不要键盘:
    // 默认行为下点一下播放键这扇窗就成了 key 窗口,用户在别的 App 里接着敲的字全落到这里丢掉。

    // AppKit 默认会把窗口的 setFrame 请求"夹"回 visibleFrame 以内,不让普通窗口盖住
    // 菜单栏那一条——哪怕这个窗口的 level 是 .floating、哪怕算出来的目标位置正是刘海
    // 本身的真实坐标。不覆盖这个方法的话,NotchLyricsWindowController.
    // recomputeGeometry() 算出来"贴着刘海"的 frame 会被系统悄悄下移一整个菜单栏高度,
    // 实际效果是胶囊浮在刘海下方一小段距离、跟真刘海视觉上明显脱节(不是"看起来像从
    // 刘海里长出来",而是"刘海下面多了一个不知道哪来的黑胶囊")。返回传入的 frameRect
    // 本身、不做任何调整,这个窗口就能真正贴到 recomputeGeometry() 算出来的坐标,包括
    // 刘海所在的那一整条。
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    /// 滚动事件交给控制器认手势(`NotchLyricsWindowController.handleScrollWheel`)。卡片外的透明区收不到事件(点击、滚动
    /// 都穿到下层窗口),落到这里的都在卡片上;照常往下发,卡片里没有会滚的东西。
    var onScrollWheel: ((NSEvent) -> Void)?

    /// 左键按下 / 拖动 / 松手、右键按下先交给控制器认快捷操作的就地编辑(长按、右键进,点别处、再右键退)和声音面板的
    /// 点别处收回(`NotchLyricsWindowController.handlePointerButton`);返回 true 的那一下不往下发。
    var onPointerButton: ((NSEvent) -> Bool)?

    /// 快捷操作那一排、编辑时那颗「+」、顶行音浪命中区底下垫的标记视图(`NotchQuickEditMarker`)在窗口坐标里的矩形:认按在那排 /
    /// 音浪上没有,「+」列表和声音面板按它摆。用到时现找:编辑进出时 SwiftUI 换掉一份、留下一份的先后不定,记引用会记成已经拆掉的那份。
    func quickMarkerRects(_ kind: NotchQuickEditMarker.Kind) -> [NSRect] {
        var rects: [NSRect] = []
        var stack = contentView.map { [$0] } ?? []
        while let view = stack.popLast() {
            if let marker = view as? NotchQuickEditMarker.MarkerView, marker.kind == kind, !marker.isHiddenOrHasHiddenAncestor {
                let rect = marker.convert(marker.bounds, to: nil)
                if !rect.isEmpty { rects.append(rect) }
            }
            stack.append(contentsOf: view.subviews)
        }
        return rects
    }

    /// 窗口坐标里这一点在不在快捷操作那一排上(含编辑时的 × 和「+」)。
    func quickRowContains(_ point: NSPoint) -> Bool {
        quickMarkerRects(.row).contains { $0.contains(point) }
    }

    /// 编辑时那颗「+」在屏幕上的矩形;没有为 nil。
    var quickAddScreenRect: NSRect? {
        quickMarkerRects(.add).first.map { convertToScreen($0) }
    }

    /// 窗口坐标里这一点在不在顶行音浪的命中区上(声音面板开着时按在这里由音浪自己收回)。
    func waveContains(_ point: NSPoint) -> Bool {
        quickMarkerRects(.wave).contains { $0.contains(point) }
    }

    /// 顶行音浪命中区在屏幕上的矩形;此刻没画音浪为 nil。
    var waveScreenRect: NSRect? {
        quickMarkerRects(.wave).first.map { convertToScreen($0) }
    }

    /// 左键按下 / 松手、触摸事件都先报给控制器认手指(`NotchLyricsWindowController.noteTouch`),只听不拦。
    var onTouchCandidate: ((NSEvent) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel { onScrollWheel?(event) }
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .directTouch, .gesture, .beginGesture, .endGesture:
            onTouchCandidate?(event)
        default:
            break
        }
        switch event.type {
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown:
            if onPointerButton?(event) == true { return }
        default:
            break
        }
        super.sendEvent(event)
    }
}

/// 灵动岛窗口的 contentView:只是 SwiftUI 宿主外面的一层普通容器,让宿主不当 contentView、SwiftUI 不装窗口尺寸桥
/// (崩溃 C12,见 `NotchLyricsWindowController` 建宿主那段)。点中它自己(宿主没接的透明处)时返回 nil,
/// 命中结果跟宿主直接做 contentView 时一样。
final class NotchHostContainerView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}
