import Foundation

// 悬浮歌词窗那排播放控制按钮的**命中测试**。
//
// 为什么这层纯逻辑要下沉到 LyrimuseCore:悬浮窗常年 ignoresMouseEvents=true(理由见
// LyricsOverlayWindowController 里「点击穿透 + 悬停热区 + 长按拖动」那一节),按钮点击不由
// SwiftUI 处理,而是控制器把鼠标监听器看到的指针位置换成窗口本地坐标,去比对各按钮上报的矩形。
// 那段判定是这条链路上唯一可以脱离窗口/事件系统单独验证的部分,而 lyrimuse-selftest 只依赖
// LyrimuseCore(app 是可执行 target,导不进来),所以放这里才测得到。

/// 胶囊里的按钮,外加锁定态下的"解锁"提示(`unlockPill`)。`unlockPill` 不在胶囊里,只在锁定态 hover 时
/// 占据控制排那一格,同样借这套 `[OverlayControlID: CGRect]` 矩形上报 + 点击分发,只是显示条件不同
/// (见 LyricsOverlayView 的对应视图)。
public enum OverlayControlID: String, Hashable, CaseIterable, Sendable {
    case previous
    case playPause
    case next
    case favorite
    case lock
    case expandToLyricsWindow
    case settingsMenu
    case closeOverlay
    case unlockPill
    /// 「调整宽度」模式开关(`LyricsOverlayWindowController.setAdjustingWidth`)。
    case adjustWidth
}

public enum OverlayControlHitTest {
    /// SwiftUI 内容坐标(左上原点、y 向下)→ AppKit 窗口本地坐标(左下原点、y 向上)。
    ///
    /// 抽出来是因为这套换算在三处(按钮矩形/控制热区/歌词热区)都要用同一套规则。
    ///
    /// 换算结果**不能存成屏幕坐标**——窗口一移动,SwiftUI 布局没变、PreferenceKey 不
    /// 重发,存的屏幕坐标就还停在旧位置,按钮和热区会失效。只存**窗口本地坐标**、判定时
    /// 把鼠标点转进来——窗口本地坐标不随窗口移动改变。
    ///
    /// `contentTopInset`:内容块顶边离窗口顶边多远。上报的矩形都是**内容块自己**的坐标空间
    /// (`overlayContent`,原点在内容块左上角),直接拿 `windowHeight - rect.maxY` 换算隐含"内容块顶边 ==
    /// 窗口顶边"—— 内容贴顶时成立(见 `LyricsOverlayView` 根部那条 `.frame(alignment:)` 的注释),内容贴底
    /// (「底部居中」)时内容块顶边在窗口顶边下方 `windowHeight - contentHeight`,不扣掉的话整排按钮的命中区
    /// 会整体上偏这么多。默认 0 = 贴顶。
    public static func windowLocalRect(
        swiftUI rect: CGRect, windowHeight: CGFloat, contentTopInset: CGFloat = 0
    ) -> CGRect {
        CGRect(x: rect.minX, y: windowHeight - contentTopInset - rect.maxY, width: rect.width, height: rect.height)
    }

    /// 内容块顶边离窗口顶边多远(给上面那个换算用)。贴顶恒为 0;贴底 = 窗高 − 内容高(内容比
    /// 窗还高、被顶部裁掉时为负 —— SwiftUI 的 `.frame(alignment: .bottom)` 对超高的子视图正是
    /// 对齐底边、从顶上溢出,负值换算出来的位置才是真的)。
    public static func contentTopInset(
        anchorsBottom: Bool, windowHeight: CGFloat, contentHeight: CGFloat
    ) -> CGFloat {
        anchorsBottom ? windowHeight - contentHeight : 0
    }

    /// 指针的窗口本地坐标换成跟上报矩形同一套。矩形按窗口的目标高度换算(`rectsHeight`),高度动画途中窗口还没到那么高:
    /// 内容贴顶时左下原点跟内容之间差着这一截,要补上;贴底时内容跟着底边走,不差。x 两边一样。
    ///
    /// 别改成拿目标 frame 减屏幕坐标:调宽度、换位置的动画里 x 也在变,画面上的内容还在中间帧那儿。
    public static func pointMatchingRects(
        _ point: CGPoint, windowHeight: CGFloat, rectsHeight: CGFloat, anchorsBottom: Bool
    ) -> CGPoint {
        anchorsBottom ? point : CGPoint(x: point.x, y: point.y + rectsHeight - windowHeight)
    }

    /// 窗口本地坐标的这个点落在哪个按钮上;没落在任何按钮上返回 nil。
    ///
    /// 重叠时取**面积最小**的那个 —— 按钮矩形理论上互不重叠(HStack 排开的),真出现重叠
    /// (布局改动、圆角误差、或者以后往胶囊里塞嵌套控件)时,命中更小的那个比命中更大的
    /// 那个更符合直觉。字典遍历顺序不确定,所以不能"取第一个命中的":那会让重叠情形下的
    /// 结果随机,是最难查的一类 bug。
    public static func control(
        at point: CGPoint, in rects: [OverlayControlID: CGRect]
    ) -> OverlayControlID? {
        rects
            .filter { $0.value.contains(point) }
            .min { $0.value.width * $0.value.height < $1.value.width * $1.value.height }?
            .key
    }

    /// 指针此刻**该高亮哪一颗**按钮。nil = 不高亮任何一颗。
    ///
    /// 跟 `control(at:in:)` 分成两个函数,因为它们回答的是两个问题:那个是"这一下点击该派给
    /// 谁"(点击本来就只在按钮显示时才分发,调用点自己守着可见性);这个是"现在该把哪一颗画亮",
    /// 会在**每一次鼠标移动**上求值,所以可见性必须由它自己兜住 —— 画亮一颗其实没显示的按钮
    /// 是"看得见的 bug",画错方向比少画更糟。
    ///
    /// 它同时决定这扇窗要不要**收回点击穿透**(`LyricsOverlayWindowController.setControlCapture`):
    /// 返回非 nil 时整扇窗不再穿透,这一下点击归悬浮窗。所以"按钮此刻画没画出来"必须在这里判死 ——
    /// 按钮矩形是无条件上报的(槽位常驻),只比矩形的话,一排看不见的按钮槽位压在别的窗口上,那块
    /// 位置就点不到下层窗口了。
    ///
    /// 几道闸:
    ///  ① 指针不在窗口里就不高亮。窗口常年点击穿透,监听器是**全局**的,指针早跑到别的 App
    ///     上去了照样有事件进来;只比矩形的话,窗口边上那颗按钮会在指针离开之后一直亮着。
    ///  ② 锁定态只认 `unlockPill`。那一格此刻只画得出解锁这一颗(见 `LyricsOverlayView`
    ///     的 `unlockPill` / `playbackControls` 两个分支),别的矩形要么压根没上报、要么是上
    ///     一轮布局的残留 —— 残留矩形亮起来就是"高亮浮在一颗看不见的按钮上"。
    ///  ③ 按钮得真的露着:未锁定时过 `controlsShown`,锁定时过 `unlockPillShown`(两者都含
    ///     `hoverControlsEnabled` 和"正在悬停"),跟视图决定画不画用的是同一个判据。没悬停时
    ///     控制排是藏着的,矩形却照样上报,不拦住就是"看不见却挡手"。
    public static func hoveredControl(
        at point: CGPoint, in rects: [OverlayControlID: CGRect],
        insideWindow: Bool, hovering: Bool, positionLocked: Bool, hoverControlsEnabled: Bool,
        adjustingWidth: Bool = false
    ) -> OverlayControlID? {
        guard insideWindow, let id = control(at: point, in: rects) else { return nil }
        if positionLocked {
            let shown = unlockPillShown(
                hovering: hovering, positionLocked: true, hoverControlsEnabled: hoverControlsEnabled)
            return id == .unlockPill && shown ? id : nil
        }
        let shown = controlsShown(
            hovering: hovering, positionLocked: false, hoverControlsEnabled: hoverControlsEnabled,
            adjustingWidth: adjustingWidth)
        return shown ? id : nil
    }

    /// 控制排「该不该露出来」的命中区域:不是整扇窗,而是歌词文字矩形 ∪ 控制排胶囊热区 ∪ 各按钮矩形,
    /// 取**包围盒**。窗口比字大得多(上下有卡片内边距和控制排槽位、左右是 `WrapLayout` 撑满留下的空白),
    /// 拿整扇窗判的话,指针从窗口边缘那圈空白扫过就会把整排按钮叫出来(背景透明时的
    /// 「悬停时淡化」同理,见 `OverlayHoverFade.isHovering`)。三件事都要:
    ///  ① 按钮矩形/胶囊热区必须并进来。按钮在歌词**外面**(卡片内边距 + 槽位那 4+4pt),只留
    ///     歌词矩形的话,指针一往按钮挪就离开了区域 —— 控制排在指针抵达之前先消失,整排按钮
    ///     从此点不到。
    ///  ② 取包围盒、而不是"命中其中任一个矩形",是为了把歌词与按钮之间那道缝包进去:分开判
    ///     的话指针穿过缝的那一两拍两边都不命中,控制排会闪一下再回来。
    ///  ③ 按钮矩形**单独**并(不只并胶囊热区)是给**锁定态**的:那一格只画得出"🔒 解锁"一颗,
    ///     胶囊热区(`ControlsFramePreferenceKey`)压根不上报,不并按钮矩形的话锁定之后就再也
    ///     没有解锁出路了。
    ///
    /// 三份都没有(刚显示、或这一轮没有任何文字)时返回 nil,调用点退回整窗判定 —— 别让功能
    /// 整个失灵,至少按钮还点得到。
    ///
    /// `.zero`(以及任何空矩形)= "这一轮没有人报告位置",按缺席处理,不能让它把包围盒拉到
    /// 内容块左上角 —— 那会在窗口角上留下一块看不见的命中区。
    public static func chromeHoverZone(
        lyrics: CGRect?, controlsPill: CGRect?, controlRects: [OverlayControlID: CGRect]
    ) -> CGRect? {
        var zone: CGRect?
        // 字典遍历顺序不确定,但并集可交换、与顺序无关,结果稳定(有 selftest 守着)。
        for rect in [lyrics, controlsPill].compactMap({ $0 }) + Array(controlRects.values) {
            guard !rect.isEmpty else { continue }
            zone = zone.map { $0.union(rect) } ?? rect
        }
        return zone
    }

    /// 控制排此刻该不该露出来 —— 在 `chromeHoverZone` 之上再加一道滞后:进入严、退出宽。`nil` = 这一轮谁都没上报位置,
    /// 调用点退回整窗判定。
    ///
    /// 只有一档判据不够:控制排槽位常驻、矩形无条件上报(见 `LyricsOverlayView.controlsSlot` 的注释),包围盒恒被
    /// 那排按钮的胶囊撑到胶囊自己的宽度。歌词越短,白送进命中区的空白越多;「暂无歌词」这种占位文案下包围盒几乎
    /// 就是整扇窗,鼠标停在字两侧的空白处也会叫出整排按钮。
    ///
    /// 两档回答的是两个不同的问题,不能共用一个区域:
    ///  - 还没露出来时问"是不是在看这行字" → 只认歌词文字矩形,指针从窗口空白处扫过不叫出按钮。
    ///  - 已经露出来时问"是不是还在跟这排按钮打交道" → 用包围盒。按钮在歌词外面(隔着卡片内边距和槽位的留白),
    ///    路上还隔着那道缝;这一档但凡收紧,指针挪向按钮的半路上控制排就先消失,整排按钮从此点不到 ——
    ///    `chromeHoverZone` 注释里那三条全部只作用在这一档。
    ///
    /// 不会在边界上抖:严格档 ⊆ 宽松档(包围盒由并集得来、恒含歌词矩形),所以不存在"严格判 true 而宽松判 false"的点 ——
    /// 那种点会让状态每帧翻转。
    ///
    /// 歌词矩形这一轮没上报(刚显示、或者真的一个字都没有)时严格档退回宽松档,而不是直接放行整窗:宁可宽一点,
    /// 也别让按钮整个叫不出来 —— 跟调用点的 nil 兜底是同一条取舍。
    public static func chromeHoverHit(
        at point: CGPoint, lyrics: CGRect?, chrome: CGRect?, alreadyShowing: Bool
    ) -> Bool? {
        // `.zero`(以及任何空矩形)= 没人报告过位置,按缺席处理,同 chromeHoverZone。
        let strict = lyrics.flatMap { $0.isEmpty ? nil : $0 }
        guard let zone = alreadyShowing ? chrome : (strict ?? chrome) else { return nil }
        return zone.contains(point)
    }

    /// 播放控制排此刻该不该露出来。
    ///
    /// 抽成纯函数是因为这条判据有**两处调用**,分别决定两件必须一致的事:
    ///   - `LyricsOverlayView.controlsVisible` —— opacity / allowsHitTesting;
    ///   - `LyricsOverlayWindowController.handleMouseEvent` 里的 `controlsShown` ——
    ///     收不收回点击穿透(`insideHotZone`)、要不要把 `.leftMouseDown` 分发到按钮。
    /// 两处一旦长歪,表现就是「看不见却挡手」或「看得见点不动」。
    ///
    /// **解锁提示(`unlockPill`)不走这条判据**,它有自己的 `unlockPillShown`(见下)——
    /// 两者的条件互斥(`positionLocked` 取反),合并成一个分支容易写反。
    ///
    /// `adjustingWidth`:「调整宽度」模式开着时不看悬停、一直露出来 —— 指针要去拖窗口边缘,
    /// 离开歌词之后按钮排还得在,那颗「调整宽度」键就是退出这个模式的地方。
    public static func controlsShown(
        hovering: Bool, positionLocked: Bool, hoverControlsEnabled: Bool, adjustingWidth: Bool = false
    ) -> Bool {
        hoverControlsEnabled && (hovering || adjustingWidth) && !positionLocked
    }

    /// 锁定态 hover 时"解锁"提示该不该露出来:跟 `controlsShown` 一样接
    /// `hoverControlsEnabled` 这个开关——开关关掉时,锁定态在悬浮窗上什么控制类 UI 都不露。
    ///
    /// 解锁在悬浮窗**之外**还有三条路,都不经过这个开关:菜单栏「控制中心风」面板
    /// (`MenuBarPanelQuickSettings`)、菜单栏右键完整菜单(`MenuBarStatusMenu`)、以及全局
    /// 热键(`GlobalHotkeys`),三处都直接读写 `AppSettings.lockPosition`。这颗图标不需要
    /// 单独兜底,靠上面那三条路。
    public static func unlockPillShown(
        hovering: Bool, positionLocked: Bool, hoverControlsEnabled: Bool
    ) -> Bool {
        hoverControlsEnabled && hovering && positionLocked
    }

    /// 按下这一点时,悬浮窗是不是被别的窗口盖着(别的 App 的菜单、Spotlight、自己的设置窗…)。
    /// 鼠标监听器只给坐标:被盖住时用户点的是上面那扇窗,不该同时当成点了悬浮窗上的按钮、开始长按拖动。
    ///
    /// `hitWindow`:这一点上最上层、会接住点击的那扇窗(`NSWindow.windowNumber(at:belowWindowWithWindowNumber: 0)`)。
    /// 悬浮窗点击穿透时它会跳过悬浮窗、报下面那扇,所以不能拿「命中的是不是自己」判,要看命中的那扇在不在
    /// `windowsAbove`(叠在悬浮窗上方的窗口)里。
    public static func isCovered(hitWindow: Int, ownWindow: Int, windowsAbove: Set<Int>) -> Bool {
        hitWindow > 0 && hitWindow != ownWindow && windowsAbove.contains(hitWindow)
    }
}
