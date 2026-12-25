import Combine
import LyrimuseCore
import SwiftUI

// 真窗口里装 NotchLyricsView 的那一层壳。
//
// 窗口常驻最大尺寸(展开宽 × 展开高,左右和下方再各留 `NotchCardEdge.windowMargin` 给卡片的投影,见控制器 recomputeGeometry),
// 卡片在里面自己变大变小:这一层把卡片钉成当前该有的尺寸、贴顶居中摆好,并给尺寸变化配弹簧动画(形态切换不走 NSWindow.setFrame)。
//
// 卡片以外的透明区域**绝对不能**加任何 background/contentShape:窗口 level 是 .screenSaver(在系统菜单栏之上),透明区正压着
// 菜单栏和用户的窗口。纯透明区域的点击会穿透到下面;哪怕加一层完全透明的 Color.clear.contentShape(Rectangle()),点击就会被
// 这扇窗吞掉,用户点不动被盖住的那一段菜单栏(拿同样 flag 的探针窗口实测过)。
struct NotchWindowRoot: View {
    /// 「暂停/无播放时隐藏」的退场动画:整卡以刘海中心为锚 scale→0 并透明,
    /// 缩进刘海里。 别做成"先播收起弹簧再走"——不要经过暂停收起态,直接从
    /// 正常大小缩到无;时长按"半秒太久、砍一半"的口径取 0.2s,ease-in(加速冲进刘海)。
    static let vanishDuration: TimeInterval = 0.2
    /// 控制器等这么久再 orderOut——比 vanishDuration 略长,让最后一帧真的落到 0。改动画时长
    /// 要连着改这里。
    static let vanishSettleDelay: TimeInterval = 0.25
    @ObservedObject var controller: NotchLyricsWindowController
    /// 逐帧时钟,挂在这扇灵动岛窗口上(`FrameClockHost`),迷你进度条从环境里取。
    @State private var frameClock = FrameClock()
    /// 光标上一次是不是在卡片上 —— 只为了让触觉反馈在"进入"那一下触发一次,不是状态源。
    @State private var hoveringCard = false
    /// 上一次 `.active` 给的点:认指针是不是被系统从刘海一侧挪到了另一侧(`NotchHoverHit.crossesNotch`)。
    @State private var lastHoverPoint: CGPoint?
    /// 最近一次横着过刘海:往哪边、什么时候。见 `NotchHoverHit.sweptPastSteadyCard`。
    @State private var notchCrossing: (rightward: Bool, at: Date)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 弹簧按"正在做哪件事"选:
    ///
    ///  - **收起**(播放停了,歌词行卷回顶行):`dampingFraction 1.0` —— 临界阻尼、**不回弹**。
    ///    收起时哪怕一点点回弹,看着都像"没收干净又弹出来一截",特别扎眼。
    ///  - **展开**(hover 进来):`interactiveSpring 0.38 / 0.8` —— 对鼠标的直接反馈,要跟手。
    ///  - **hover 移开**(收回稳态):`0.38 / 0.9`,不下探,理由见下。
    ///  - **换歌翻牌**(关着歌词行时卡片为掉出来的歌名长一截 / 缩回去):跟歌名条同一对弹簧
    ///    (`NotchTrackDropStrip.revealAnimation` / `retractAnimation`),字的下沿才一直贴着卡片下沿;
    ///    缩回去那一下靠 `wasDropping` 认,跟 hover 移开同一个办法。
    ///  - **其余**(开始播放弹出):`0.42 / 0.8`,留一点点过冲。
    ///
    /// **hover 移开**(单独一档):`.animation(_:value)` 是在值**变化后**用新状态
    /// 求值,所以这一档跑到这里时 isExpanded 已经是 false,单看当前状态区分不出"刚从收起弹出"
    /// 和"hover 移开" —— 视图里那份 `wasExpanded`(上一次 body 见到的 isExpanded,由 onChange
    /// 在 body 之后回写)就是为了区分这两种情况。之前没这份状态,hover 移开落在
    /// 下面那条 0.42 / 0.8 上;SCK 逐帧探针实测(hover 移开 20 余次)收起弹簧每次都**下探**
    /// 到稳态尺寸以下 2px 再爬回来,尾巴上是 3～4 帧 1px 的亚像素蠕动、跨 150～200ms,肉眼是
    /// 「快收完了又抖一下」。跟「收起」那档同一个理由(收回去的东西不该回弹),改成不下探的
    /// `spring(response: 0.38, dampingFraction: 0.9)`:ζ=0.9 的过冲量是 exp(−πζ/√(1−ζ²)) ≈ 0.15%,
    /// 228px 的行程上不到 0.4px —— 落在一个设备像素以内,肉眼等于没有;不取 1.0 是因为临界阻尼
    /// 的尾巴是渐近逼近,同一探针实测最后 11px 要 1px 一步爬 170ms,看着像收不干净。response
    /// 跟展开那条 0.38 对齐,来回手感对称。
    ///
    /// reduceMotion 下返回 nil(直接跳到终态)。这不只是"少点花哨":收起/弹出是**尺寸**动画,
    /// 前庭敏感的人对这类大面积位移最不适应,而跳变不损失任何信息。跟进度条那处
    /// (NotchLyricsView.scrubberHeight)的取舍不同 —— 那边变粗是**功能反馈**,必须保留,
    /// 只去掉补间;这边整段动画本身就是纯观感,可以整个跳过。
    private var cardAnimation: Animation? {
        if reduceMotion { return nil }
        if controller.isCollapsed {
            return .spring(response: 0.45, dampingFraction: 1.0)
        }
        if controller.isExpanded {
            return .interactiveSpring(response: 0.38, dampingFraction: 0.8)
        }
        if wasExpanded {
            return .spring(response: 0.38, dampingFraction: 0.9)
        }
        if controller.trackDrop != nil {
            return NotchTrackDropStrip.revealAnimation
        }
        if wasDropping {
            return NotchTrackDropStrip.retractAnimation
        }
        return .spring(response: 0.42, dampingFraction: 0.8)
    }

    /// 上一次 body 见到的 `controller.isExpanded`,只给 cardAnimation 区分「hover 移开」用。
    /// 依赖的时序:isExpanded 翻 false → objectWillChange → 本视图 body 重估(此时这份
    /// 还是 true,cardAnimation 据此选临界阻尼那条)→ body 之后 onChange 才把它写成 false
    /// (那次写入只改这个 @State,cardHeight/cardWidth 没变,不会再起一条动画)。
    @State private var wasExpanded = false
    /// 上一次 body 见到的「有没有掉出来的歌名」,只给 cardAnimation 认「歌名条刚收回去」用(同 `wasExpanded`)。
    @State private var wasDropping = false

    /// 卡片宽度,公式在 `NotchChromeSource.cardWidth`(控制器算卡片在屏幕上的矩形也读它):收起态缩到「刘海 + 左右各一小段耳朵」
    /// (`collapsedEarWidth`,+20 对应 topRow 的水平 padding,min 兜底刘海比内容宽度还宽的配置);稳态全宽(歌词行需要空间);
    /// 展开态取展开宽(`expandedCardWidth`,≥ 稳态宽)。宽度变化跟高度同一条弹簧(cardAnimation)。
    /// 命中判定跟着当前卡片矩形走:**触发**展开的是稳态卡片,展开后光标停在多撑出来的两截上仍算在卡片上,不会"进了又出"。
    private var cardWidth: CGFloat { controller.cardWidth }

    /// 卡片当前高度。收起态只留顶行那一条,稳态多一行歌词(用户关掉「显示歌词」时也不留),
    /// 展开再多一块。
    ///
    /// 公式本体在 `NotchChromeSource` 的协议扩展里 —— 设置页编辑台读的是同一份。
    /// 之前这里和那边各写了一遍,而入参已经涨到四个;本章设计决策里那条
    /// "两处各自判断必然漂"说的就是这种地方。
    private var cardHeight: CGFloat { controller.cardHeight }

    /// 退场/回场动画:缩进刘海用 ease-in(vanishDuration);**回场瞬时,不做动画**。
    /// 按变化后的新值求值,所以 isVanished 刚翻 true 走前者、刚翻 false 走后者。reduceMotion 下一律 nil
    /// (控制器那边也不会进这条路)。只套在缩放和透明度这两个修饰符上(`.animation(_:body:)`):回场常和卡片尺寸
    /// 同一拍变(从收起态缩进去、恢复播放时卡片撑回稳态),写成整棵子树的 `.animation(_:value:)` 的话,
    /// 外层尺寸弹簧会接管这次缩放,带过冲地从 0.001 长到 1。
    ///
    /// **回场不能用 spring 驱动的 `scaleEffect`**:`.coverArt` 风格的卡片背景是
    /// 封面模糊图,spring 缩放期间封面会跟着卡片一起被重新缩放/裁切,观感是"封面平移
    /// 过来"而不是直接切换外观。
    ///
    /// **退场与回场不必对称**:退场是"东西要走了",给一点动画是交代;回场是
    /// "新歌来了",要的是立刻看到新外观。退场走 ease-in,回场瞬时。
    ///
    /// 回场由出场动画(下面 body 里的 keyframeAnimator,裁剪撑开、不缩放)负责,这里的
    /// nil 仍然正确、而且必须是 nil:scale 要瞬时回 1,渐显交给裁剪去做,两者叠加就又回到"封面被缩放"。
    private var vanishAnimation: Animation? {
        if reduceMotion { return nil }
        return controller.isVanished ? .easeIn(duration: Self.vanishDuration) : nil
    }

    /// 退场缩进刘海的锚点:刘海中心(卡片顶边上、卡片中心往左 `cardOffset` 处)。两耳等宽时就是 `.top`。
    private var vanishAnchor: UnitPoint {
        // 悬空圆角岛往孔的中心收。
        if controller.island.floats, cardWidth > 0, cardHeight > 0 {
            return UnitPoint(x: 0.5 - controller.cardOffset / cardWidth, y: controller.contentTopInset / 2 / cardHeight)
        }
        let offset = controller.cardOffset
        guard offset != 0, cardWidth > 0 else { return .top }
        return UnitPoint(x: 0.5 - offset / cardWidth, y: 0)
    }

    /// 出场动画的起始几何:从真刘海两侧撑开、只露顶行。按当前卡片尺寸换算成比例(裁剪形状按比例画,
    /// 卡片在动画中途变尺寸也不会算错)。纯函数在 LyrimuseCore.NotchReveal,selftest 钉着边界。
    private var revealStartWidth: CGFloat {
        NotchReveal.startWidthFraction(notchWidth: controller.notchWidth, cardWidth: cardWidth)
    }
    private var revealStartHeight: CGFloat {
        NotchReveal.startHeightFraction(topRowHeight: controller.contentTopInset, cardHeight: cardHeight)
    }

    var body: some View {
        // prompt 只有真窗口传 `.shared`(「发现新播放器」提示);编辑台预览拿默认的惰性替身。广告门槛轮询也只有真窗口登记。
        // 「按宽度断句」的宽度只让主实例报:副本在别的屏上卡片宽可能不同,几份会互相覆盖,副本拆掉后也撤不回。
        // 别写成跟 `NotchLyricsWindowController.shared` 比身份:这个视图在 `.shared` 自己的 init 里就会求值,回头读它是递归初始化,启动即崩。
        NotchLyricsView(controller: controller, prompt: .shared,
                        reportsLineLayout: controller.reportsLineLayoutWidth, drivesAdSkipGate: true,
                        offersQuickActionsTip: true)
            // 卡片外形的裁剪由下面 keyframeAnimator 里那道 NotchRevealShape 统一负责(终态与
            // NotchHangingShape.card 重合,见 NotchRevealShape 头注),NotchLyricsView 自己那道
            // 就不再裁了 —— 两道 clipShape 是两层 mask,尺寸动画期间每帧都要各重设一次路径
            // (Time Profiler:mask/clip 更新约占动画期间主线程忙时的 10%)。
            // 设置页编辑台在预览卡片上挂同一个 NotchRevealClip(比例取终态),同样关掉卡片自己那道。
            .environment(\.notchHostClipsCard, true)
            // 窗口看不见时整卡停表(见 controller.isSurfaceVisible);cardBodyLayer 里每层再与自己的可见性取与。
            .environment(\.notchCardLayerActive, controller.isSurfaceVisible)
            .environment(\.frameClock, frameClock)
            .background(FrameClockHost(clock: frameClock).frame(width: 0, height: 0))
            .frame(width: cardWidth, height: cardHeight)
            // 出场动画「从刘海撑开」:卡片「从无到有」露面时(冷启动 / 手动打开 /
            // 从刘海回场,由控制器的 revealGeneration 计数触发)播一遍 —— 裁剪区从真刘海宽、顶行高起,横向
            // 0.20s 撑到全宽,纵向按住 0.06s 后 0.24s 长到全高,内容 0.10s 后 0.16s 淡入,总 0.30s。
            //
            // 只裁剪、不缩放:scaleEffect(0.001 → 1) 会让封面模糊底一起被重新缩放
            // 裁切;裁剪路线内容始终在终态位置,封面一个像素都不动。
            // initialValue 是终态:keyframeAnimator 首次出现时停在 initialValue、trigger 变了才动,
            // 若 initialValue 写成起始态,视图第一次出现会永远卡在一条细缝上。每条轨用 MoveKeyframe
            // 先跳到起始态再长满。reduceMotion 时 trigger 恒为 0,永不播,卡片始终是终态。
            .keyframeAnimator(initialValue: NotchRevealState.settled,
                              trigger: reduceMotion ? 0 : controller.revealGeneration) { card, state in
                card
                    .environment(\.notchRevealContentOpacity, state.contentOpacity)
                    .modifier(NotchRevealClip(widthFraction: state.widthFraction,
                                              heightFraction: state.heightFraction,
                                              outline: controller.cardOutline,
                                              showsEdge: controller.showsCardEdge,
                                              startWidthFraction: revealStartWidth))
            } keyframes: { _ in
                KeyframeTrack(\.widthFraction) {
                    MoveKeyframe(revealStartWidth)
                    SpringKeyframe(1, duration: NotchReveal.widthDuration,
                                   spring: Spring(response: 0.22, dampingRatio: 0.9))
                }
                KeyframeTrack(\.heightFraction) {
                    MoveKeyframe(revealStartHeight)
                    LinearKeyframe(revealStartHeight, duration: NotchReveal.heightDelay)
                    SpringKeyframe(1, duration: NotchReveal.heightDuration,
                                   spring: Spring(response: 0.26, dampingRatio: 0.85))
                }
                KeyframeTrack(\.contentOpacity) {
                    MoveKeyframe(0)
                    LinearKeyframe(0, duration: NotchReveal.contentDelay)
                    CubicKeyframe(1, duration: NotchReveal.contentDuration)
                }
            }
            // 收听里程碑和彩蛋链接的碎屑:挂在裁剪外面,从卡片下沿落进窗口下方那片透明区;不吃点击(见 NotchMilestoneConfetti)。
            .overlay(alignment: .top) {
                NotchMilestoneConfetti(milestone: controller.milestone, cardWidth: cardWidth, cardHeight: cardHeight,
                                       extraBursts: controller.confettiBursts)
            }
            // 「暂停/无播放时隐藏」的退场态:整卡以顶边中点(=刘海中心)为锚缩到无、同时透明,
            // 看起来是被吸进刘海;不取 0 而取 0.001,避开退化变换。尺寸(frame)不参与——
            // isCollapsed 在这个开关开着时不算暂停,卡片保持稳态尺寸,只有这个缩放在动。
            .animation(vanishAnimation) {
                $0.scaleEffect(controller.isVanished ? 0.001 : 1, anchor: vanishAnchor)
                    .opacity(controller.isVanished ? 0 : 1)
            }
            // 命中形状显式钉成卡片这个矩形,hover 判定就挂在**卡片本身**上。
            //
            // 两条都是实测出来的,别改回去:
            // 1. 挂在外层那个撑满窗口的容器上**收不到 hover** —— 那个容器自己没有任何
            //    可命中的内容,SwiftUI 不会给它装跟踪区域,光标压在卡片上也一个事件都不来。
            // 2. 不加 contentShape 而直接用 NotchLyricsView 自带的 .onHover,触发范围会比
            //    卡片大一圈——卡片下面是一大片透明区,大一圈就等于"鼠标还在用户自己的窗口上,
            //    灵动岛自己展开了"。
            // contentShape 不碰透明区,所以不影响那片区域的点击穿透。
            // 但它**只管住了横向** —— 真机探针实测:纵向的命中区仍是整扇窗
            //    (卡片 77pt 高,hover 的进入事件 y 给到 177),所以下面那个 .active 分支必须
            //    自己再拿坐标比一次,不能把"收到 .active"当成"在卡片上"。
            // 悬空圆角岛(`NotchIslandPlacement`)离屏幕顶边的那条缝垫在命中形状里面,指针顶到屏幕边也算在卡片上;不悬空时是 0。
            .padding(.top, controller.island.topMargin)
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                guard case .active(let point) = phase else { return handleHover(phase) }
                handleHover(.active(controller.island.cardPoint(CGPoint(x: point.x, y: point.y - controller.island.topMargin))))
            }
            .onReceive(NotchDebugHover.phases) { handleHover($0) }
            // 挂在最外层:里面的按钮、歌词行、进度条自己接的点按优先,只有空白处的到这里。
            .onTapGesture { controller.handleBlankTap() }
            // 两耳不等宽时稳态卡片偏到宽的那一侧(`cardOffset`,跟宽度同一条弹簧);悬停的局部坐标、命中仍以卡片自身为准。
            .modifier(NotchCardOffsetEffect(offset: controller.cardOffset))
            // 贴顶 + 水平居中。窗口本身是按刘海中心点摆的,所以"在窗口里居中"就等于
            // "对齐刘海中心"(再加上面那段偏移)。
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .top) { notchCatchStrip }
            // 三种形态切换用三条**不同**的弹簧,理由见 cardAnimation。
            .animation(cardAnimation, value: cardHeight)
            .animation(cardAnimation, value: cardWidth)
            .animation(cardAnimation, value: controller.cardOffset)
            // 收起/弹出时内容整块淡入淡出,由同一条弹簧驱动,跟尺寸变化同步。
            .animation(cardAnimation, value: controller.isCollapsed)
            .onChange(of: controller.isExpanded) { _, expanded in wasExpanded = expanded }
            // 指针没动、卡片变了(展开、广告开始、行高变了):穿透中的话按指针此刻的位置复查。
            .onChange(of: controller.passThroughBandTop) { _, _ in controller.refreshLyricPassThrough() }
            .onChange(of: cardHeight) { _, _ in controller.refreshLyricPassThrough() }
            .onChange(of: cardWidth) { _, _ in controller.refreshLyricPassThrough() }
            .onChange(of: controller.trackDrop != nil) { _, dropping in wasDropping = dropping }
            // 窗口收走(看不见)时把边沿记忆也清掉,跟控制器那边的 resetHoverAfterHide 配对:不清的话下次露面
            // 指针正好在卡片上,移动时不再有「进入」这条边沿,卡片就一直不展开。
            .onChange(of: controller.isSurfaceVisible) { _, visible in
                if !visible { hoveringCard = false }
            }
    }

    /// 刘海正下方那一条接指针的区域(`NotchHoverHit.notchCatchDepth`):卡片收起、底边就是刘海下沿时,指针从下面推上来停在
    /// 刘海下沿外面,碰不到卡片;卡片矩形以外 SwiftUI 不给悬停事件,所以单独放一块跟刘海一样宽的透明接收区。只在这种时候出现,
    /// 展开后撤掉(卡片盖住它时两边的悬停会来回打架)。它会接住落在这一小条上的点击,别加高。见 05 章决策 140。
    @ViewBuilder private var notchCatchStrip: some View {
        if let notch = controller.hoverNotch, !controller.isExpanded, controller.isSurfaceVisible, !controller.isVanished,
           cardHeight <= notch.bottom + 0.5 {
            Color.clear
                .frame(width: notch.width, height: NotchHoverHit.notchCatchDepth)
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case .active(let point):
                        updateHover(inside: true, point: CGPoint(x: (cardWidth - notch.width) / 2 - notch.offset + point.x,
                                                                 y: notch.bottom + point.y))
                    case .ended:
                        updateHover(inside: false, point: nil)
                    }
                }
                .offset(y: cardHeight)
        }
    }

    /// 卡片的悬停:真指针(`onContinuousHover`)和 `debug/notch-hover` 的模拟指针都走这里。
    private func handleHover(_ phase: HoverPhase) {
        switch phase {
        // **不能**把 .active 直接当"在卡片上":local 的原点是卡片左上角、
        // x 被约束在卡片宽内,但 y 覆盖整扇窗(191pt,为容纳展开态常驻最大尺寸,
        // 卡片下面全是透明区,卡片本身只有 77pt 高)——body 里卡片上那道 contentShape
        // 只管住了横向,纵向的命中区仍是整扇窗。判据与实测数据见 NotchHoverHit。
        //
        // 稳态顶行以下那一截只显示、不接指针:落在那里不算进卡片,交给控制器切穿透(见 NotchLyricRowPassThrough)。
        case .active(let point):
            let notch = controller.hoverNotch
            let region = NotchHoverHit.region(point: point, cardWidth: cardWidth, cardHeight: cardHeight,
                                              passThroughBelow: controller.passThroughBandTop, notch: notch)
            updateHover(inside: region == .card, point: point)
            if region == .passThrough { controller.beginLyricPassThrough() }
            if region == .card { controller.pointerMovedOnCard() } else { controller.pointerLeftCard() }
            if region == .card, let notch, let last = lastHoverPoint,
               NotchHoverHit.crossesNotch(from: last, to: point, cardWidth: cardWidth, notch: notch) {
                controller.expandFromNotchCrossing()
                notchCrossing = (point.x > last.x, Date())
            } else if let crossing = notchCrossing {
                if Date().timeIntervalSince(crossing.at) > NotchHoverHit.sweepWindowSecs {
                    notchCrossing = nil
                } else if NotchHoverHit.sweptPastSteadyCard(rightward: crossing.rightward, x: point.x, cardWidth: cardWidth,
                                                            steadyWidth: controller.steadyCardWidth,
                                                            offset: controller.cardOffset) {
                    notchCrossing = nil
                    controller.collapseAfterSweep()
                }
            }
            lastHoverPoint = point
        case .ended:
            lastHoverPoint = nil
            notchCrossing = nil
            updateHover(inside: false, point: nil)
            controller.pointerLeftCard()
        }
    }

    /// `point` 是 `.active` 给的卡片局部坐标,`.ended` 时为 nil;只进边沿日志。
    private func updateHover(inside: Bool, point: CGPoint?) {
        // 触觉反馈只在 NotchLyricsWindowController.setExpandedFromWindow 里卡片**真正
        // 展开**的那一刻才给(不在这里一进卡片边界就发)——反馈要跟视觉展开同步,提前于
        // hoverEnterDelay 会让震动跟展开动作脱节;反馈模式是更柔和的 .generic。
        //
        // setExpandedFromWindow 只在**边沿**上叫:onContinuousHover 的
        // .active 对卡片内每次指针移动都回调,若每个事件都调过去,而那边第一行无条件
        // cancel 掉还没兑现的 0.12s 展开意图再重排 —— 就会导致"进入延迟"实际从「指针停下」
        // 起算而不是「进入」起算(hoverEnterDelay 的调校注释按后者理解),指针在卡片上
        // 持续移动就一直不展开,顺带每个事件白做一次 WorkItem 取消+分配。边沿触发后
        // "进了又出净效果为零"的 cancel 语义不受影响(exit 边沿照样撤掉未兑现的 enter)。
        //
        // 边沿按控制器那份对账:控制器单方面清掉过悬停(`resetHoverAfterHide`,窗口收走时)而这里还记着
        // 「在卡片上」,下一次指针在卡片上移动就不再是边沿,卡片一直不展开。
        let stale = inside && hoveringCard && !controller.isCardHovered
        let changed = inside != hoveringCard || stale
        hoveringCard = inside
        guard changed else { return }
        let local = point.map { String(format: "%.1f,%.1f", $0.x, $0.y) } ?? "ended"
        let mouse = NSEvent.mouseLocation
        let win = controller.window?.frame ?? .zero
        NotchLyricsWindowController.hoverLog.notice(
            "hover \(inside ? "enter" : "exit", privacy: .public)\(stale ? " (re-armed)" : "", privacy: .public) local=\(local, privacy: .public) card=\(Int(cardWidth), privacy: .public)x\(Int(cardHeight), privacy: .public) mouse=\(Int(mouse.x), privacy: .public),\(Int(mouse.y), privacy: .public) win=\(Int(win.minX), privacy: .public),\(Int(win.minY), privacy: .public),\(Int(win.width), privacy: .public)x\(Int(win.height), privacy: .public)")
        controller.setExpandedFromWindow(inside)
    }
}
