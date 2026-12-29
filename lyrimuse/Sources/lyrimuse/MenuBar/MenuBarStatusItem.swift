import AppKit
import Combine
import LyrimuseCore
import os
import SwiftUI

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "menubar-item")

// 菜单栏那一项的总控:自建 NSStatusItem,不用 MenuBarExtra —— 后者把 label 快照成一张图塞进
// 状态栏按钮,视图侧没有活的图层,滚动只能逐帧换图,顺滑度受主线程调度摆布(见 MenuBarScrollingLabel
// 头注、06 章决策 1)。没在显示歌词时那枚图标的款式与选型标准在 MenuBarIconStyle。
//
// **没有计时器**:只在订阅的状态(换句、相关设置、播放状态…)变化时算一次该显示什么,然后交给
// 三条互斥的展示路径之一。滚动那条路装完动画就撒手。
//
// 生命周期自持:靠 Combine 订阅 AppSettings/PlaybackCoordinator,不依赖任何视图的
// onAppear —— 状态栏这一项从 App 启动到退出一直都在。
/// 图标旁那一格放不放得下歌词,给设置页读(06 章决策 114)。
@MainActor
final class MenuBarStatusItemFitStatus: ObservableObject {
    @Published fileprivate(set) var lyricsWithdrawn = false
}

@MainActor
final class MenuBarStatusItem: NSObject {
    static let shared = MenuBarStatusItem()

    private var statusItem: NSStatusItem?
    private let scrollingLabel = MenuBarScrollingLabel()
    private let menuController = MenuBarStatusMenu()
    private var cancellables: [AnyCancellable] = []
    private var started = false
    /// 上一次用过的透明占位图(见 spacerImage)。只存一张:按钮上同一时刻只挂一张,尺寸没变就复用。
    /// 别改成按尺寸缓存的字典:NSSize 直到 macOS 15 才 Hashable,拿它当字典键会在 14 上报警告。
    private var spacer: (size: NSSize, image: NSImage)?
    /// 图标的"活体"渲染层(播放时所有款式都能动,见 MenuBarLiveIconView 头注)。
    /// 何时动/停由这里的展示状态决定,怎么动全在视图里 —— 全部 CA 驱动,
    /// 这个类保住了"没有计时器"的承诺。
    private let liveIconView = MenuBarLiveIconView()
    /// 左键面板(「控制中心风」,见 MenuBarPanel.swift)。右键仍是完整菜单。
    private let panelController = MenuBarPanelController()
    /// 首次启动的一次性「⌘+拖拽可以挪位置」提示(见 MenuBarPositionHint.swift
    /// 头注的调研背景)。
    private let positionHintController = MenuBarPositionHintController()
    /// 悬停三键那一层(见 MenuBarHoverControlsView 头注)。默认隐藏,
    /// 只在接管时露出来;它同时是 hover 事件的收口(tracking area 的 owner)。
    private let hoverControls = MenuBarHoverControlsView()
    /// 下好的更新放满一天还没装时右上角的小圆点。
    private let updateDot = MenuBarUpdateDot()
    /// 「菜单栏正中」那一档的窗口(见 MenuBarCenterLyrics 头注)。用着时状态栏这一格只留图标。
    private let centerLyrics = MenuBarCenterLyrics()

    /// 设置页「歌词位置」那一行读:图标旁那一格放不下歌词、此刻只留图标。
    let fitStatus = MenuBarStatusItemFitStatus()

    private override init() { super.init() }

    /// AppDelegate 启动时调一次。
    func start() {
        guard !started else { return }
        started = true

        // 这里**不**预建状态栏项:末尾那次 refresh() 会让它以正确的形态+宽度出生
        // (macOS 26 只认出生宽度,见 present 头注)。先建一个、再让 refresh 拆掉重建,
        // 启动就白白多一次邻居重排。
        panelController.onVisibilityChange = { [weak self] on in
            guard let self else { return }
            // 挂在「菜单栏正中」那一扇下面时状态栏这一格不反白:点的不是它。隐身开的也不反白:用户看不见面板。
            let highlighted = on && !self.panelController.isInvisible && self.panelController.isAnchored(to: self.statusItem?.button)
            self.setButtonHighlighted(highlighted)
            self.scrollingLabel.setHighlighted(highlighted)
            self.liveIconView.setHighlighted(highlighted)
            self.hoverControls.setHighlighted(highlighted)
            self.setPanelOpen(on)
        }
        hoverControls.onHoverChange = { [weak self] inside in self?.handleHoverChange(inside) }
        // 收掉之后重算一次:不再有东西要摆,两侧就不用读了。
        centerLyrics.onHidden = { [weak self] in self?.scheduleRefresh() }
        centerLyrics.onHoverChange = { [weak self] _ in self?.evaluateCenterHoverEngagement() }
        centerLyrics.onClick = { [weak self] click, view, point in self?.centerLyricsClicked(click, view: view, at: point) }
        centerLyrics.isAnchoringPanel = { [weak self] view in self?.panelController.isAnchored(to: view) ?? false }
        positionHintController.onVisibilityChange = { [weak self] open in
            self?.positionHintIsOpen = open
            if !open { self?.refresh() }
        }

        // 看不见就冻住常驻动画(见 MenuBarAnimation):锁屏 / 熄屏 / 切到别的用户,或者状态项所在的窗口
        // 不可见(别的 App 全屏把菜单栏收起、菜单栏自动隐藏)。@Published 在 willSet 时发布,用参数值。
        ScreenVisibility.shared.$isHidden.removeDuplicates()
            .sink { [weak self] hidden in
                self?.screensHiddenChanged(hidden)
                self?.applyAnimationPause()
                self?.scheduleRefresh()
            }.store(in: &cancellables)
        // 跟随系统强调色的染色:换了强调色,状态栏这一格和正中那几扇都按新色重排。
        NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                for label in [self.scrollingLabel] + self.centerLyrics.labels { label.systemColorsDidChange() }
            }.store(in: &cancellables)
        SoftwareUpdateBadge.shared.$reminderDue.removeDuplicates()
            .sink { [weak self] due in self?.updateDot.isHidden = !due }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)
            .sink { [weak self] note in
                guard let self, let window = note.object as? NSWindow,
                      window === self.statusItem?.button?.window
                        || self.centerLyrics.windows.contains(where: { $0 === window }) else { return }
                self.applyAnimationPause()
            }.store(in: &cancellables)
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .sink { [weak self] _ in self?.applyAnimationPause() }.store(in: &cancellables)

        let settings = AppSettings.shared
        let coordinator = PlaybackCoordinator.shared
        // 每一条订阅都必须 .receive(on: DispatchQueue.main)(或 debounce),不能直接 sink:@Published 在
        // **willSet** 时机发射,回调执行时属性本身还是**旧值**。下面这些回调都不用发射值、而是转头去读
        // AppSettings/PlaybackCoordinator 的当前状态(refresh() 内部这么做),直接 sink 会读到旧值 ——
        // isPlayingNow 从 false 变 true 时 refresh() 读到的仍是 false,菜单栏永远不显示歌词(06 章决策 2)。
        // 挂主队列、别挂 RunLoop.main:RunLoop.main 只在默认模式投递,App 自己的菜单开着、拖滑杆、拖窗口时
        // 主线程在事件跟踪模式里转,换句、播放态、对表全停在打开那一刻,关了才一起跳(见 06 章决策 56)。
        // 宽度滑杆那条 debounce 例外,故意留在 RunLoop.main(见下面那段与 01 章决策 11)。
        // 这里订阅的是 compactLine(决定**显示哪一句**);填色使用显示句自己的逐字时间轴,
        // 提前量窗口里边界保持为 0。下面另有一条 currentLine 的订阅,等真的开唱时
        // 重画一次把跟唱滚动挂上。
        // 两个事件在短间隙里相差不到一秒,文本相同 → 槽宽相同 → 不触发状态项重建。
        // 菜单栏这一面的「要显示的那一句 / 当前句 / 下一句」都取它自己那一份(按这一面的宽度断句,见
        // LocalPlaybackSource.menuBarLyrics),别混用逐行的 compactLine / currentLine / nextLineText。
        coordinator.$menuBarLyrics.map(\.compactLine)
            // 同一句内部会因为逐字之外的原因被重新赋值(译文/罗马音中途补上),去重掉 ——
            // 不去重的话滚动会被反复打回开头。去重键是「首词时间戳#纯文本」,不能只看
            // 纯文本:副歌里相邻两行**同词不同时**,只看文本的话第二行的换行事件会被吞掉,
            // 菜单栏挂着第一行的填色路径 —— 第一行唱完动画停在全填,
            // 第二行一出场就整句强调色。同理「先无逐字、解析中途补上」(words nil→非 nil)
            // 也必须算换句,否则这句到换行前都不会开始染色。
            .map { line -> String in
                guard let line else { return "" }
                return "\(line.words?.first?.startMs ?? -1)#\(line.plainText ?? "")"
            }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }
            .store(in: &cancellables)
        // 开唱那一刻重画,接上当前演唱句的跟唱滚动;副行开着时也靠这条流更新显示内容。
        coordinator.$menuBarLyrics.map(\.line)
            // 键里多了纯文本和译文 / 罗马音:副行开着时菜单栏显示的就是 currentLine(见
            // refresh 头那段),换句、译文中途补上都要重画;单行模式下这些多出来的事件到 present() 都是
            // 同参数空操作,滚动不会被打回开头(scrollUnchanged 不看副行文字)。
            .map { line -> String in
                guard let line else { return "" }
                return "\(line.words?.first?.startMs ?? -1)#\(line.plainText ?? "")#\(line.translation ?? "")#\(line.romanization ?? "")"
            }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }
            .store(in: &cancellables)
        settings.$showLyricsInMenuBar.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 宽度改了可能从"要滚"变成"装得下"(或者反过来)。订阅的必须是现在真正在用的那个设置
        // (06 章决策 3)。
        //
        // debounce 而不是 receive(on:):宽度变化会触发状态栏项**重建**(macOS 26
        // 原地改 length 不给邻居重排,见 present 头注),拖滑杆时每个中间值都
        // 重建一次就是一场重排风暴。停手 250ms 后按最终值重建一次。
        // (debounce 本身也把回调推迟到了下一个 runloop 之后,willSet 旧值坑照样躲开。)
        // 调度器故意是 RunLoop.main:拖滑杆时主线程在事件跟踪模式里,默认模式的计时器不走,
        // 拖动中一次都不重建,松手回到默认模式才按最终值落地(01 章决策 11)。
        settings.$menuBarLyricsWidth.dropFirst()
            .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.widthSettingChanged() }.store(in: &cancellables)
        // 同理:切固定/自适应会改变**当前这一句**该走哪条显示路径,不能等下一次换句
        // 才生效 —— 那样用户在设置里点一下,菜单栏上看着像没反应。
        settings.$menuBarLyricsWidthMode.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.widthSettingChanged() }.store(in: &cancellables)
        // 「对齐模式」跟宽度模式同一条路,必须走 refresh() 而不是
        // refreshColors():后者只重排位图 + 重放填色,**不碰 position** —— 而对齐改的正是
        // position。refresh 会一路走到 present(),Plan 里带着 alignment、比出不同,静止分支
        // 就会按新对齐重新落位(见 MenuBarScrollingLabel.restartAnimation)。
        settings.$menuBarLyricsAlignment.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 换图标样式要立刻看到 —— 用户是在设置里一个个点着挑的,等下次换歌才生效
        // 等于挑不了。
        settings.$menuBarIconStyle.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 「图标动画」开关拨动要立刻生效 —— 用户就是盯着菜单栏拨的。
        settings.$menuBarIconAnimates.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 「封面当图标」:开关本身,以及开着时封面到货 / 换图(高清替代是换歌后异步到的,三份都要订)。
        settings.$menuBarIconShowsArtwork.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 「App 图标」读好、进出节日:占位不变,只换画的那张。
        MenuBarAppIcon.shared.changes.filter { AppSettings.shared.menuBarIconStyle == .appIcon }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 「图标大小」改的是槽宽,同样走 refresh 重建。
        settings.$menuBarIconSize.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        Publishers.Merge3(coordinator.$artworkImage.map { _ in () }, coordinator.$highResArtworkImage.map { _ in () },
                          coordinator.$highResArtworkThumbnail.map { _ in () })
            .dropFirst(3).filter { AppSettings.shared.menuBarIconShowsArtwork }.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 「显示内容」歌词 / 歌名 / 歌名和歌手;带歌手那一档还要跟着歌手名换(同一首歌歌手名可能晚一拍到)。
        settings.$menuBarLyricsContent.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        coordinator.$displayArtist.dropFirst().removeDuplicates()
            .filter { _ in AppSettings.shared.menuBarLyricsContent == .titleArtist }.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 歌词旁那枚带进度的图标:开/关/换边要立刻看到(用户就是盯着菜单栏点的)。
        // 必须走 refresh():它改的是这一项的**槽宽**(多让出 图标宽 + 5pt),而槽宽只在
        // 项出生那一刻算数 —— refreshColors 那条只重画不重建,换过去菜单栏上会是"图标画出来
        // 了但格子没变宽",歌词右边被挤出去(见 present 头注两条铁律)。
        settings.$menuBarLyricsIconPosition.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 「菜单栏正中」:位置本身、能不能用(插拔显示器)、两侧让多少(前台 App 的菜单、
        // 状态栏图标)变了都要重摆。
        settings.$menuBarLyricsPlacement.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.resetSlotFit()
                self?.scheduleRefresh()
            }.store(in: &cancellables)
        settings.$menuBarCenterScreen.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.resetSlotFit()
                // 屏幕排列 / 分辨率变了,两侧读到的坐标也跟着变:补读一次,别等下一轮轮询。
                MenuBarOccupancy.shared.rescanSoon()
                self?.scheduleRefresh()
            }.store(in: &cancellables)
        MenuBarOccupancy.shared.onChange = { [weak self] in
            self?.scheduleRefresh()
            self?.recheckFitForNeighbors()
        }
        coordinator.$isPlayingNow.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 暂停、恢复播放时菜单栏两侧读不读跟着变。直接改、不等 `refresh`:悬停三键接管着时它早退。取观感层:
        // 换歌那一瞬的停顿不算暂停,不然每换一首都要停了又全量读一轮。
        coordinator.$isPlayingSmoothed.dropFirst().removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateCenterWatch()
                self?.updateNeighborWatch()
            }.store(in: &cancellables)
        // 「♪ 歌名」兜底:连续两首都没歌词时 compactLine 一直是 nil,不订歌名就换不了字;
        // 广告开始 / 结束也要重算(广告态不显示广告标题);开关本身切换立刻生效。
        coordinator.$title.dropFirst().removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        coordinator.$isCurrentTrackAdBreak.dropFirst().removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 换歌后等歌词时槽保持原样(`MenuBarSlotFloor.holdsForPendingLyrics`):歌词解析出来、或确定没有,
        // 「♪ 歌名」那段字都不变,得订这两项才知道该按真实宽度建了。
        Publishers.Merge(coordinator.$hasLyricsContent.removeDuplicates(), coordinator.$currentTrackLacksLyrics.removeDuplicates())
            .dropFirst(2).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        settings.$menuBarShowsTitleWhenNoLyrics.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        settings.$menuBarKeepsLyricsWhenPaused.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 悬停三键。两条订阅:
        //
        // ① 开关本身 —— 拨掉的时候如果正接管着,要立刻把歌词放回来(用户就是盯着菜单栏拨的)。
        settings.$menuBarHoverShowsControls.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.evaluateHoverEngagement()
                self?.evaluateCenterHoverEngagement()
                // 「菜单栏正中」的格宽要给三个键留位置(`MenuBarSlotPolicy.centerWidth`)。
                self?.scheduleRefresh()
            }.store(in: &cancellables)
        // ② 中间那个键画 ⏸ 还是 ▶。用**观感层** isPlayingSmoothed 而不是 isPlayingNow:
        // 这三个键最典型的用法就是"点一下暂停",而真实链路(命令→播放器切状态→分布式通知→
        // poll→apply)实测 0.5~1s,等真值回读图标才翻,手指还压在键上却看着像没生效
        // (见 PlaybackCoordinator.userTogglePlayPause 的乐观回声)。
        // 这条**不能**走 refresh():接管期间 refresh 是早退的(见它开头那道 guard),
        // 图标要在接管期间照样跟得上,所以直接推给那一层自己重画。
        coordinator.$isPlayingSmoothed.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] on in
                self?.hoverControls.setPlaying(on)
                self?.centerLyrics.setHoverPlaying(on)
            }.store(in: &cancellables)
        // 播放控制此刻会被拦下就把那三个字形画淡(见 PlaybackCoordinator.playbackControlsWithheldReason)。
        coordinator.$playbackControlsWithheldReason.map { $0 != nil }.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] on in
                self?.hoverControls.setWithheld(on)
                self?.centerLyrics.setHoverWithheld(on)
            }.store(in: &cancellables)
        // 播放器自己标成不可用的上一首 / 下一首单独画淡。
        coordinator.$blockedCommands.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] commands in
                self?.hoverControls.setBlocked(commands)
                self?.centerLyrics.setHoverBlocked(commands)
            }.store(in: &cancellables)
        // 逐字染色开关:用户就是盯着菜单栏拨的,当前句要立刻上色/褪色。
        settings.$menuBarLyricsKaraoke.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 粗细:字重一变文字宽度就变(拉丁字 heavy 比 regular 宽约 9%),自适应模式下
        // 槽宽跟着变 —— 所以必须走 refresh()(重排、必要时重建槽位),不能像颜色那样只
        // refreshColors。图层那条路的位图与滚动距离由 Plan.fontWeight 参与 present 判定来保证重排。
        settings.$menuBarLyricsFontWeight.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 字号:除了宽度,行高也变 —— 固定宽度模式下槽宽不变、present(class:length:) 不重建,
        // 但 render 闭包照样跑,showFixedWidth 里那张占位图会按新的 lineHeight 重画;图层那条路由
        // Plan.fontSize 保证重排。
        settings.$menuBarLyricsFontSize.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 字体族:同粗细,宽度和位图都跟着变(删掉一款自定义字体时它会被重置成空串,也走这里)。
        // 图层那条路由 Plan.fontFamily 参与 present 判定与位图缓存键。
        settings.$menuBarLyricsFontFamily.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 副行(双排):档位一变,主行字体、显示哪一句(currentLine / compactLine)、槽宽都变 ——
        // 必须走 refresh()。下一句文本只在副行选「下一句」时有用,其余档位到 present() 是同参数空操作。
        settings.$menuBarSecondaryLine.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        settings.$menuBarTranslationInline.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 「注音位置」:副行是读音时它决定读音排在主行上面还是下面(`LyricSecondaryLine.readingSitsAboveMain`)。
        // 位图和槽宽都不变,但 Plan 里那一位要翻过来,得走一次 present —— 别的档位到 present() 是同参数空操作。
        settings.$perWordReadingPosition.dropFirst().removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 「无译文时 / 无读音时」和整首歌词(译文后到也算)决定这首实际排几行(`shownSecondaryLine`),同副行档位走 refresh()。
        coordinator.shownSecondaryLinePublisher(setting: settings.$menuBarSecondaryLine, fallback: settings.$menuBarSecondaryFallback)
            .dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        coordinator.$menuBarLyrics.map(\.nextText).dropFirst().removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        coordinator.$menuBarSongRowWidth.dropFirst().removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
        // 两个自定义颜色:refreshColors 管图层渲染那条路(只换位图,不打断滚动/填色动画),
        // refresh 管自适应模式 button.title 那条路(颜色进的是 attributedTitle,
        // 得重画标题;对图层路径它是 present 同参数空操作,无副作用)。
        settings.$menuBarLyricsTextColorHex.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scrollingLabel.refreshColors()
                self?.centerLyrics.labels.forEach { $0.refreshColors() }
                self?.scheduleRefresh()
            }.store(in: &cancellables)
        settings.$menuBarLyricsFillColorHex.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scrollingLabel.refreshColors()
                self?.centerLyrics.labels.forEach { $0.refreshColors() }
            }.store(in: &cancellables)
        // 彩虹:换色之外还可能换绘制路径(按钮自己画的短句彩虹时改走图层,`adaptiveDrawsWithLayers`),所以也排一次 refresh。
        settings.$menuBarLyricsRainbow.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scrollingLabel.refreshColors()
                self?.centerLyrics.labels.forEach { $0.refreshColors() }
                self?.scheduleRefresh()
            }.store(in: &cancellables)
        // 逐字染色的对表通道:锚点(每次 poll ~2s 重发一次 + seek/暂停/恢复)、暂停位置、
        // 时间轴偏移任一变化都重新对一次表。这条**不走 refresh**(不涉及槽位/内容,只是
        // 时钟),标签内部有 250ms 漂移门,逐 poll 的锚点更新几乎都被无声吸收,不会打断
        // 正在跑的填色动画。偏移微调(默认步长 200ms)在漂移门之下,必须 force 立即生效。
        // 锚点/暂停位置这两条同时喂**两条**对表通道:逐字染色(对歌词时间轴)和进度图标
        // (对播放位置)。两者的位置口径差一个歌词时间轴偏移,见 syncProgressClock 头注。
        coordinator.$anchor.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncKaraokeClock()
                self?.syncProgressClock()
            }.store(in: &cancellables)
        coordinator.$pausedPositionMs.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncKaraokeClock()
                self?.syncProgressClock()
            }.store(in: &cancellables)
        // 歌词时间轴偏移**只**喂染色那条:它挪的是歌词,歌本身放到第几秒没变。
        coordinator.$currentLyricsOffsetMs.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncKaraokeClock(force: true) }.store(in: &cancellables)
        // 曲长**只**喂进度那条(染色的终点是这一行唱完,不看曲长)。换歌、或者播放器晚一步
        // 才报出时长,都要按新曲长重算 —— force 是因为曲长一变,旧动画描述的整段行程就作废了,
        // 而位置可能一点没动(过不了漂移门)。
        coordinator.$currentDurationMs.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncProgressClock(force: true) }.store(in: &cancellables)

        refresh()

        // 首次启动的一次性「⌘+拖拽可以挪位置」提示(见 MenuBarPositionHint.swift 头注)。
        // 上面这次 refresh() 是同步的(见 present() 的"没有旧项就无条件重建"分支),此刻
        // statusItem?.button 已经是真的按钮了。延迟 1.5s 只是让图标先在视觉上落定,不在
        // 启动的第一帧就糊用户一脸提示。标记在"决定要展示"这一刻就置真,不等用户点「知道了」:
        // 提示消失前就退出 App,下次启动也不会再弹(展示过一次就永远不再显示)。
        //
        // **引导还没走完时整个不弹,也不置真**,留到下一次启动:引导窗口在启动后约 0.5s 打开,
        // 气泡若照常在 1.5s 弹出、8 秒后自动消失,正好在用户读引导第一屏时一闪而过,标记却已烧掉。
        // 判据用 hasCompletedOnboarding 而不是"引导窗口现在开着没有":用户把引导关掉当"稍后再说"时
        // 它下次启动还会再弹,气泡照样会跟它撞上。引导完成页(OnboardingView.doneStep)本身也写了
        // 图标位置和 ⌘+拖拽,两条路互为兜底而不是互相等待。
        if !AppSettings.shared.hasShownMenuBarPositionHint,
           AppSettings.shared.hasCompletedOnboarding {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, let button = self.statusItem?.button else { return }
                AppSettings.shared.hasShownMenuBarPositionHint = true
                self.positionHintController.show(relativeTo: button)
            }
        }
    }

    private var screensHidden = false
    private var labelAnimationsPaused = false

    /// 按钮此刻反白没有(右键菜单或面板开着)。只有「自定义文字色 + 文字直接画在按钮上」那条路要知道它,
    /// 图层那条路自己有 setHighlighted。
    private var buttonHighlighted = false
    /// 按钮自己画的那段字此刻怎么画的(`debug/state` 的 `statusItem.buttonText`):`title` = AppKit 按系统外观上色,
    /// `attributed` = 富文本里写死颜色;走图层或只剩图标时为 nil。
    private var buttonTextKind: String?

    private func setButtonHighlighted(_ on: Bool) {
        guard on != buttonHighlighted else { return }
        buttonHighlighted = on
        if !AppSettings.shared.menuBarLyricsTextColorHex.isEmpty { scheduleRefresh() }
    }

    /// 常驻动画该不该冻住。滚动歌词只看「看不看得见」;活体图标是纯装饰,系统开了「减弱动态效果」也冻住,
    /// 停在当前一帧。冻住过的染色 / 进度图标恢复时强制对一次表 —— 冻结期间它们落后了多久就差多久。
    private func applyAnimationPause() {
        let windowVisible = statusItem?.button?.window?.occlusionState.contains(.visible) ?? true
        let paused = screensHidden || !windowVisible
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        liveIconView.setAnimationsPaused(paused || reduceMotion)
        scrollingLabel.setIconAnimationsPaused(paused || reduceMotion)
        // 正中那几扇窗口各看各的(各在各的屏上),有一扇恢复时同样强制对一次表。
        if centerLyrics.applyAnimationPause(screensHidden: screensHidden, reduceMotion: reduceMotion) {
            syncKaraokeClock(force: true)
            syncProgressClock(force: true)
        }
        guard paused != labelAnimationsPaused else { return }
        labelAnimationsPaused = paused
        scrollingLabel.setAnimationsPaused(paused)
        if !paused {
            syncKaraokeClock(force: true)
            syncProgressClock(force: true)
        }
    }

    /// 把播放时钟(外推位置 + 歌词时间轴校准)喂给标签的填色动画。位置公式与歌词窗口
    /// KaraokeWordText 逐字填色完全同一条:anchor 外推 ?? 暂停位置,再加偏移校准。
    private func syncKaraokeClock(force: Bool = false) {
        let coordinator = PlaybackCoordinator.shared
        let raw: Int?
        if let anchor = coordinator.anchor {
            raw = anchor.extrapolatedPositionMs(now: Date())
        } else {
            raw = coordinator.pausedPositionMs
        }
        for label in [scrollingLabel] + centerLyrics.labels {
            label.updateKaraokeClock(
                positionMs: raw.map { $0 + coordinator.currentLyricsOffsetMs },
                rate: coordinator.anchor?.rate ?? 0,
                playing: coordinator.isPlayingNow,
                force: force)
        }
    }

    /// 把播放时钟喂给歌词旁那枚进度图标。跟 `syncKaraokeClock` 是**两条**通道,差别只有
    /// 一处,但那一处正是这个功能对不对的关键:
    ///
    /// **这里不加 `currentLyricsOffsetMs`**。那个偏移是把歌词往前/往后挪(让字跟得上
    /// 人声),歌本身放到第几秒并没有变 —— 加上去的话,用户把歌词调快 2 秒,进度图标也跟着
    /// 虚报 2 秒。染色那条**必须**加(它对的是歌词时间轴),这条**必须**不加(它对的是
    /// 播放位置)。两个函数长得像,改其中一个之前先看清是哪一条。
    ///
    /// 曲长优先取在放那一版的(`currentDurationMs`),没有时退回锚点里那份(`ProgressAnchor.shownDurationMs`,
    /// 05 章决策 186);两个都没有就传 nil —— 标签那边会整枚只画基础色,不假装有进度。
    private func syncProgressClock(force: Bool = false) {
        let coordinator = PlaybackCoordinator.shared
        let anchor = coordinator.anchor
        let raw: Int? = anchor.map { $0.extrapolatedPositionMs(now: Date()) }
            ?? coordinator.pausedPositionMs
        let duration = ProgressAnchor.shownDurationMs(anchor: anchor, playingDurationMs: coordinator.currentDurationMs)
        for label in [scrollingLabel] + centerLyrics.labels {
            label.updateProgressClock(
                positionMs: raw, durationMs: duration,
                rate: anchor?.rate ?? 0, playing: coordinator.isPlayingNow, force: force)
        }
    }

    /// 歌词旁那枚带播放进度的图标(nil = 设置里关着)。
    ///
    /// 款式跟"图标独占那一格"时用的是**同一个** `menuBarIconStyle`(「封面当图标」也一起跟)—— 那本来就是这个 App
    /// 在菜单栏上的脸,没有理由在两个地方各挑一款。这个函数只回答"要不要画、画哪款、摆哪边";
    /// 进度画到哪儿由 syncProgressClock 那条通道管。
    private func lyricsIconBadge() -> MenuBarScrollingLabel.IconBadge? {
        MenuBarScrollingLabel.IconBadge.current(position: AppSettings.shared.menuBarLyricsIconPosition)
    }

    /// 副行这一首实际按哪一档排(`PlaybackCoordinator.shownSecondaryLine`):两行的译文 / 读音整首都没有时按
    /// 「无译文时 / 无读音时」换成下一句,或只排主行(主行改取提前亮出的那一句、字号照「字号」)。显示哪一句、几行、
    /// 字体、配速、三点窗口都认它。
    private var shownSecondaryLine: LyricSecondaryLine {
        let settings = AppSettings.shared
        return PlaybackCoordinator.shared.shownSecondaryLine(settings.menuBarLayoutSecondaryLine,
                                                            fallback: settings.menuBarSecondaryFallback)
    }

    /// 跟唱滚动只接当前演唱句。相邻两行同词不同时,提前显示下一句也不能沿用上句的路径,
    /// 所以按首词时间戳认是不是同一行。
    private func displayedLineIsCurrent(_ current: SyncedLyricLine) -> Bool {
        let coordinator = PlaybackCoordinator.shared
        let displayed = shownSecondaryLine.displayedLine(
            compactLine: coordinator.menuBarLyrics.compactLine, currentLine: coordinator.menuBarLyrics.line)
        return displayed?.words?.first?.startMs == current.words?.first?.startMs
    }

    /// 显示句的逐字填色路径。提前量期间也保留路径,由播放时钟让边界保持为 0。
    /// nil = 不染:开关关着、这句没有逐字数据、或标签文本跟逐字
    /// 数据对不上号(理论上 plainText 就是 words 拼接,这层守卫防的是两者在换句瞬间
    /// 读到不同代的数据 —— 对不上宁可不染,染错位置比不染难看得多)。
    ///
    /// 同一行接着译文时标签上是「原文 + 分隔符 + 译文」:开头是这一句的原文就染,逐字边界都落在原文那段,译文停在未唱的颜色。
    private func karaokeFillPath(for text: String) -> [MenuBarMarquee.KaraokeFillPoint]? {
        guard AppSettings.shared.menuBarLyricsKaraoke else { return nil }
        let coordinator = PlaybackCoordinator.shared
        guard let line = shownSecondaryLine.displayedLine(
                  compactLine: coordinator.menuBarLyrics.compactLine, currentLine: coordinator.menuBarLyrics.line),
              let words = line.words, !words.isEmpty, let plain = line.plainText,
              rowState.inlineTranslationStart == nil
                  ? plain == text : text.hasPrefix(plain + MenuBarLyricText.inlineSeparator) else { return nil }
        let path = MenuBarMarquee.karaokeFillPath(
            words: words, wordEndXs: MenuBarMarqueeRenderer.wordEndXs(for: words, font: rowState.mainFont))
        return path.isEmpty ? nil : path
    }

    /// 跟唱滚动用的阅读位置路径。仍取当前演唱句,并验证它就是显示句;
    /// **不看**卡拉OK开关:染色是"画什么",跟唱是"滚到哪",
    /// 不染色也要跟着唱到的位置滚。两条路径的差别见 MenuBarMarquee.followReadingPath 头注。
    /// 同一行接着译文时不给(文字跟原文不全等):跟唱只滚到原文末尾,后面的译文露不出来;改按这一句的时长匀速滚完整串。
    private func followReadingPath(for text: String) -> [MenuBarMarquee.KaraokeFillPoint]? {
        guard let line = PlaybackCoordinator.shared.menuBarLyrics.line,
              let words = line.words, !words.isEmpty,
              line.plainText == text, displayedLineIsCurrent(line) else { return nil }
        let path = MenuBarMarquee.followReadingPath(
            words: words, wordEndXs: MenuBarMarqueeRenderer.wordEndXs(for: words, font: rowState.mainFont))
        return path.isEmpty ? nil : path
    }

    /// 状态栏项 autosaveName 的基名。第 0 代就是它本身(兼容既有的存位,包括 27 上系统
    /// MenuBarAgent 里已经记着的那条);老机制(27 以前)上每次重建换一代:`<基名>-g<N>`,见
    /// `rebuildStatusItem` 头注。
    private static let statusItemAutosaveBaseName = "lyrimuse-status-item"
    private static let autosaveGenerationDefaultsKey = "np:menuBarAutosaveGeneration"

    /// 当前这一代的 autosaveName(跨启动持久,这样重启后首次建项用的还是上次那个名字、
    /// 能读到用户最后拖过的位置)。
    private static var currentAutosaveName: String {
        let gen = UserDefaults.standard.integer(forKey: autosaveGenerationDefaultsKey)
        return gen <= 0 ? statusItemAutosaveBaseName : "\(statusItemAutosaveBaseName)-g\(gen)"
    }

    /// macOS 27 以前(本 App 支持的 14 / 15 / 26 全在内)AppKit 记这一项位置用的 UserDefaults
    /// 键,值 = 项右边缘到屏幕右缘的距离(pt,见 06 章决策 30)。macOS 27 起位置改由系统
    /// MenuBarAgent 集中管理(`com.apple.MenuBarAgent` → `TrailingItemPreferredPositions`),
    /// 这个键不再出现。
    private static func preferredPositionDefaultsKey(for autosaveName: String) -> String {
        "NSStatusItem Preferred Position \(autosaveName)"
    }

    /// 这台机器记状态栏项位置用的是不是老机制(App 自有 defaults 键)。按**机制**判、不按版本号
    /// 判:读得到系统 MenuBarAgent 的那份 dict 就是新机制(27+),读不到就是老机制(26.x 及
    /// 更早,直到本 App 的最低支持版本 14)。不用 `operatingSystemVersion` 硬编码 27 这个数——
    /// 万一哪个小版本把机制挪了,按机制判仍然是对的。
    /// 这个判断只做一次缓存:同一进程里机制不会变,而每次重建都去读一遍别的 App 的 defaults
    /// 没有必要。
    private static let usesLegacyPositionDefaults: Bool = {
        CFPreferencesCopyAppValue(
            "TrailingItemPreferredPositions" as CFString,
            "com.apple.MenuBarAgent" as CFString) == nil
    }()

    /// 把按钮的全套装配(autosaveName / 字体 / 三层自绘子视图 / hover 追踪 / 点击路由)应用到新建的
    /// 状态栏项上,rebuildStatusItem() 每次建项都走这里。
    private func attachButtonChrome(to item: NSStatusItem) {
        // 位置要在系统的状态栏排序记忆里保持同一身份,重建后才不会跳位。
        item.autosaveName = Self.currentAutosaveName
        guard let button = item.button else { return }
        // 按钮自己画文字(showStaticText)时的字体,跟图层那条路画图用的是
        // 同一个 —— 两条路之间切换时字号不能跳。
        button.font = MenuBarMarqueeRenderer.font
        scrollingLabel.removeFromSuperview()
        scrollingLabel.frame = button.bounds
        scrollingLabel.autoresizingMask = [.width, .height]
        scrollingLabel.isHidden = true
        button.addSubview(scrollingLabel)
        liveIconView.removeFromSuperview()
        liveIconView.frame = button.bounds
        liveIconView.autoresizingMask = [.width, .height]
        button.addSubview(liveIconView)
        updateDot.attach(to: button)
        // 悬停三键那一层**加在最后** = z 序最上。前两层是互斥的歌词层/图标层,这一层跟它们
        // 不是同一维度:接管时那两层被 clear 掉,它自己露出来画三个键。
        hoverControls.removeFromSuperview()
        hoverControls.frame = button.bounds
        hoverControls.autoresizingMask = [.width, .height]
        button.addSubview(hoverControls)
        // hover 的 tracking area 装在**按钮**身上(owner 是上面那一层,理由见
        // MenuBarHoverControlsView 头注),所以必须在这里跟着重装:按钮每次重建都是新的,
        // 旧按钮身上的区域跟它一起没了 —— 漏了这一行的症状是"重建过一次之后悬停再没反应"。
        hoverControls.installTracking(on: button)
        // 不把菜单常挂在 item.menu 上(挂着=任何点击都弹菜单):
        // 左键弹「控制中心风」面板,右键(或 ⌃左键)才弹完整菜单 —— 弹菜单时临时挂上、
        // 弹完摘掉(见 popUpFullMenu)。
        button.target = self
        button.action = #selector(statusButtonClicked)
        // 左键**按下**就弹面板:按下到松开本身就有 ~100ms,等松开再弹,叠上弹出动画和首帧大图解码就是
        // 可感知的一拍(系统控制中心/原生状态栏菜单也都是按下即出)。右键和 ⌃左键仍走松开:那条是
        // popUpFullMenu 用 performClick 借原生菜单弹出,在真实按下的追踪循环里再合成一次
        // 点击,行为没实测过,不冒这个险。松开事件也要收——⌃左键的菜单就靠它,普通左键的
        // 松开在 statusButtonClicked 里直接忽略(按下那一下已经处理过)。
        button.sendAction(on: [.leftMouseDown, .leftMouseUp, .rightMouseUp])
    }

    /// 当前槽位的形态("icon"/"text"/"fixed"),在重建或"长度没变、就地换画法"时更新。重建只看槽宽
    /// (见 present),这个值给落定窗、过渡渲染、悬停三键和快捷键回声判断"现在是不是歌词槽"用。
    private var displayClass = ""

    /// **歌词态**的槽宽 = 内容宽 + 这个数。
    ///
    /// 歌词态不像图标态那样靠 AppKit 居中:内容贴按钮前缘、图层由我们自己摆,多留的宽度会整块落到
    /// 尾部,高亮态(鼠标按住时那个圆角块)下一眼就能看到歌词右边空一截。所以只留一点防裁边的余量:
    /// 4pt ≈ 文字宽度测量与实际绘制之间的取整误差量级。反推内容宽的地方
    /// (`currentLyricsSlot` / `usableLyricsWidth`)必须用**同一个**常量,否则歌词格
    /// 算出来的宽度跟真实槽宽差一截,悬停三键的点击会落到隔壁键上。
    private static let lyricsSlotPadding: CGFloat = 4

    /// 图标态的槽宽:系统标准方形宽(`NSStatusBar.system.thickness`),图标或封面比它宽时按实际图宽撑开。
    /// 项与项之间的间距由系统在项外面加,槽里不留边(见 06 章决策 81)。
    private var iconSlotLength: CGFloat {
        let settings = AppSettings.shared
        let footprint = MenuBarIconArtwork.footprint(style: settings.menuBarIconStyle,
                                                    showsArtwork: settings.menuBarIconShowsArtwork,
                                                    size: settings.menuBarIconSize)
        return max(NSStatusBar.system.thickness, ceil(footprint.width))
    }

    /// 两次重建之间的最小静默间隔(见 present 头注铁律 2):实测相隔 1.1s 的两次重建就会排坏,取 3s
    /// 留余量。「短命行不改槽宽」的时长门槛也是它(MenuBarSlotPolicy.skipsResize 的 quietSecs)。
    private static let rebuildQuietSecs: TimeInterval = 3
    /// 歌词消失之后,**槽宽**还替它留多久。跟下面「内容」的保持时长是**两件事**,别共用同一个数。
    ///
    /// 媒体层会凭空报几秒的假暂停(音乐没停,播放位置照样前进),实测最长 6.53 秒。只要槽宽没缩,
    /// 恢复那一刻目标宽度跟原来相同 → `needsRebuild` 为假 → 整个假暂停期间零重建,邻居一个像素都
    /// 不动。所以几何这一半取 8 秒,内容那一半仍是 3 秒:真暂停时照样 3 秒后看到图标,只是画在
    /// 还没缩的宽槽里。代价是真暂停后这一项多占 8 秒宽度才缩回去。见 06 章决策 11。
    private static let slotReleaseSecs: TimeInterval = 8
    /// 歌词消失之后,**内容**还留多久才换成图标(见 present 里推迟分支那段)。
    private static let iconContentHoldSecs: TimeInterval = 3
    /// 建槽之前先给「该显示哪一句 / 多宽」多少时间落定(见 present 里落定窗那段)。
    ///
    /// 歌词那一拍在播放状态变化的同一次 poll 里紧跟着补(`LocalPlaybackSource.apply`),实测只晚
    /// 17~46ms;取 120ms 留余量。代价只是首句最多晚 120ms 出现,远小于"先按错的行建一次、
    /// 正确宽度再等 3 秒才落地"。
    private static let iconExitSettleSecs: TimeInterval = 0.12
    private var lastRebuildAt = Date.distantPast
    private var pendingRefresh: DispatchWorkItem?

    /// 左键面板(popover)开着没有。开着期间**一律不重建**状态栏项 —— 详见 present()
    /// 里那段分支。收起时补一次 refresh(),把期间挡下来的几何变化一次性落地。
    private var panelIsOpen = false
    /// 给 `debug/state` 和 `debug/restore` 读。
    var isPanelOpen: Bool { panelIsOpen }
    /// 更新提醒的圆点此刻挂在按钮上、没隐藏(`debug/state` 用)。
    var updateDotShown: Bool { !updateDot.isHidden && updateDot.superview != nil }
    /// 右键菜单 / 首次「⌘ 拖拽」提示气泡开着没有。跟面板同一个理由:它们都锚在状态栏按钮上,开着期间
    /// 重建会把锚拆掉。右键菜单借 performClick 弹出、追踪循环里 GCD 主队列照样会跑,推迟的重建
    /// (pendingRefresh 走 asyncAfter)不挡就会在菜单开着时落地。
    private var statusMenuIsOpen = false
    private var positionHintIsOpen = false
    /// 面板开着、而且用户看得见(不是隐身开的)。重建闸和悬停三键看它:隐身那扇用户看不见,开着期间菜单栏照常重排、悬停照常接管,
    /// 锚点被重建拆掉时面板留在原处。
    private var panelShown: Bool { panelIsOpen && !panelController.isInvisible }
    /// 状态栏按钮此刻有东西锚在上面,不许重建(present() 里那道闸)。
    private var anchorIsBusy: Bool { panelShown || statusMenuIsOpen || positionHintIsOpen }

    /// lyrimuse://menubar-panel:开 / 关左键面板,跟普通左键按下同一个结果(不认控制键、不走悬停三键)。
    /// 带 `quick` 时打开就翻到那一格的快捷设置,`editing` 时打开就进编辑;这两种面板开着也不关:收起再按那一页重新打开
    /// (自动化要的是「打开并翻到那一页」,不是开关)。
    /// 带 `invisible=1` 时隐身打开(`MenuBarPanelController.isInvisible`);用户自己开着的面板原样不动。
    func togglePanelFromDeepLink(quick: PanelQuickTarget? = nil, editing: Bool = false) {
        guard let button = statusItem?.button, !panelController.yieldsToShownPanel else { return }
        if quick != nil || editing, panelIsOpen { panelController.close() }
        panelController.toggle(relativeTo: button, quick: quick, editing: editing)
    }

    /// 灵动岛上那颗「打开菜单栏面板」:开 / 关面板,开的话挂在 `anchor` 给的屏幕矩形下面(那颗键正下方、卡片下沿下面),
    /// 不挂状态栏按钮,状态栏这一格不反白。返回此刻面板开没开。见 05 章决策 167。
    @discardableResult
    func togglePanel(below anchor: @escaping () -> (rect: NSRect, visible: NSRect)?, onClose: @escaping () -> Void) -> Bool {
        panelController.toggle(below: anchor, onClose: onClose)
        return panelIsOpen
    }

    /// 面板挂着的那块屏幕矩形变了(灵动岛卡片换了高度):按新位置重摆。
    func repositionPanel() { panelController.reposition() }

    /// `debug/state` 的 `menuBarPanel.anchor`。
    var panelDebugAnchor: [String: Any]? { panelController.debugAnchor }

    /// `debug/position-hint`:弹出 / 收起首次启动那条「⌘ 拖移图标」提示。不读也不写 `hasShownMenuBarPositionHint`。
    func setDebugPositionHint(_ on: Bool) {
        guard on else { return positionHintController.close() }
        guard let button = statusItem?.button else { return }
        positionHintController.show(relativeTo: button)
    }

    /// 隐身开着的面板收掉(`debug/restore`);没开或用户看得见的不动。
    func closeInvisiblePanel() {
        if panelController.isInvisible { panelController.close() }
    }

    /// lyrimuse://menubar-menu:弹出右键菜单,同右键点状态栏图标;面板开着先收起。
    /// 用 `.common` 模式的一次性定时器推迟到链接处理返回之后再弹,别换成 `DispatchQueue.main.async`:
    /// 弹出是同步的,菜单跟踪整段会嵌在那个主队列任务里,开着期间排到主队列的别的任务全都轮不到(04 章决策 60)。
    func popUpMenuFromDeepLink() {
        guard !statusMenuIsOpen else { return }
        if panelIsOpen { panelController.close() }
        let timer = Timer(timeInterval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.popUpFullMenu() }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private func setPanelOpen(_ open: Bool) {
        panelIsOpen = open
        // notice 级:面板开合要能跟上面那些 slot rebuild 日志对到同一条时间线上 ——
        // "面板自己消失了"这类问题只有对上时间线才看得出是谁拆了锚点。
        logger.notice("panel \(open ? "opened" : "closed", privacy: .public)")
        if !open { refresh() }
        // 面板开 = 退出悬停接管(面板自己就有三键,而且这一项正是它的锚点视图);
        // 面板收 = 指针大概率还停在这一项上,补一次判定把三键接回来。
        // 顺序在 refresh() 之后:接管态的进/出各自要一次内容重画,合在一起会互相盖。
        evaluateHoverEngagement()
        evaluateCenterHoverEngagement()
    }
    /// 这一轮收缩观察窗的起点。必须记住起点而不是每次给满窗:推迟的重跑走的还是
    /// refresh() → present(),不记起点的话每次重算都重新发满一个观察窗,收缩被无限
    /// 顺延 —— 暂停后槽永远缩不回去。内容的保持时长(iconContentHoldSecs)也从它起算。
    /// 目标不再是收缩(歌词回来了 / 几何已一致 / 用户手动关开关)时清零。
    private var collapseObserveBegan: Date?
    /// 「离开图标槽」的落定窗起点。见 present() 里那段。
    private var iconExitSettleBegan: Date?
    /// 自适应模式下「同一首歌内只涨不缩」的地板。判据与代价见 MenuBarSlotFloor。
    private var slotFloor = MenuBarSlotFloor()
    /// 地板到 `nextDecisionAt` 那一刻自己醒一次重算:窄句连着满时长、等歌词到点时不一定有别的订阅触发 refresh。
    private var slotFloorWake: DispatchWorkItem?

    private func scheduleSlotFloorWake() {
        slotFloorWake?.cancel()
        slotFloorWake = nil
        guard let due = slotFloor.nextDecisionAt else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.slotFloorWake = nil
            self?.refresh()
        }
        slotFloorWake = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, due.timeIntervalSinceNow) + 0.05, execute: work)
    }

    /// 把"形态 cls、槽宽 length、内容 render"呈现到状态栏上。macOS 26 菜单栏的两条铁律:
    ///
    /// 1. **只在项出生那一刻**按当时的宽度给邻居排位 —— 事后换 image、原地改 length、
    ///    重踢 length,邻居一概不让位(加宽=歌词压到别家图标头上,收窄=留个空椭圆)。
    ///    所以槽宽的**任何**变化都整项重建,且出生就带显式 length,不留原地改宽度的捷径。
    /// 2. **重建不能连发**:两次重建相隔 ~1s(实测 1.1s 的歌词间隙收放、或用户连着改几项设置)
    ///    会把**邻居的像素**晾在旧位置上不动 —— AX 账面已是新位置,屏幕像素却是旧布局,歌词
    ///    画在新槽里正好压到邻居的残影头上,且**不自愈**,直到下一次从容的重排才恢复。
    ///    验证这条只能靠**截图像素**,AX 会说谎(06 章决策 13)。
    ///
    /// 所以这里对几何变化做节流:距上次重建不足 rebuildQuietSecs 就先换内容、把几何
    /// 变化推迟到静默窗之后(推迟期间目标又变了就合并成最新目标);歌词间隙/暂停的
    /// 收缩额外等一个观察窗(collapseDelay)—— 间隙常在 1~2s 内结束,歌词回来时
    /// 几何目标恢复原样,"缩了又扩"的那对重建就整个省掉了。
    ///
    /// 观察窗只省下**重建**,画面另有保持时长:歌词消失满 iconContentHoldSecs 才换成图标,在那之前
    /// 一笔都不画、上一句留在原地,不然屏幕上照样看到歌词被图标顶掉、过一两秒又回来。代价是真按下
    /// 暂停时歌词会在原地冻约 3 秒才收回图标,广告插播开头同理会多挂 ≤3s 上一句(06 章决策 11)。
    ///
    /// 重建、锚点占着时挡下重建各落一条 notice 级日志(info 不落盘,事后取不到现场),推迟 / 跳过 /
    /// 落定是 debug 级。再出错位,`/usr/bin/log show --predicate 'subsystem == "me.yudaotor.lyrimuse"
    /// && category == "menubar-item"'` 能对出重建的时间线。
    /// - Parameter targetIsProvisional: 这一刻算出来的目标宽度**还不作数**(内容是占位 ——「♪ 歌名」
    ///   或间奏那三点 —— 或者刚换歌、槽宽地板刚重置)。见下面落定窗那段:占位那一刻新歌的第一句
    ///   往往还没解析出来,几十毫秒后才知道,现在就建等于建错一次。
    private func present(class cls: String, length: CGFloat, collapseDelay: TimeInterval,
                         dwellSeconds: TimeInterval? = nil,
                         targetIsProvisional: Bool = false,
                         interim: ((NSStatusBarButton) -> Void)? = nil,
                         render: (NSStatusBarButton) -> Void) {
        // 每次都从最新状态重算目标,历史挂起的目标一律作废。
        pendingRefresh?.cancel()
        pendingRefresh = nil

        // 短命行不改槽宽,**收缩和加宽都管**。为一句活不过静默窗的短句改槽宽,
        // 花掉的是一次重建配额 —— 下一句(往往活得久得多)的几何因此撞进静默窗,被推迟到
        // **句中**才落地,槽宽当着用户的面跳一下。
        //
        // 加宽不能豁免:实测落在静默窗地板上的句中重建大多是加宽。判据与统计都在 MenuBarSlotPolicy
        // 的声明处(06 章决策 22)。
        //
        // 只在**两个歌词槽之间**成立(text/fixed 互相之间也算,不要求同态):图标与歌词
        // 那次重建跟"这一句活多久"无关,而且收进图标槽走的是收缩观察窗(collapseDelay)
        // 自己的节奏,不受这条影响。跨态放行是刻意的 —— 「装不下要滚」的 fixed 槽恒等于
        // 最大宽度,长短句交替时 fixed 与 text 正是幅度最大的那种跳(实测 268 与 100),把它
        // 排除在外等于把最该管的一种漏掉。跳过期间 displayClass 停在旧态没关系:新旧都是歌词槽,
        // 读它的地方只关心这一点;内容由 interim 按**当前槽宽**重新排版。
        let lyricSlotClasses: Set<String> = ["text", "fixed"]
        if let item = statusItem, let button = item.button, let interim,
           lyricSlotClasses.contains(cls), lyricSlotClasses.contains(displayClass),
           item.length <= fitCap ?? .infinity,
           MenuBarSlotPolicy.skipsResize(currentLength: item.length, targetLength: length,
                                         dwellSeconds: dwellSeconds,
                                         quietSecs: Self.rebuildQuietSecs)
        {
            let direction = length > item.length ? "widen" : "shrink"
            logger.debug("""
                slot resize skipped (\(direction, privacy: .public), dwell \
                \(dwellSeconds ?? -1, privacy: .public)s): \
                \(item.length, privacy: .public) -> \(length, privacy: .public)
                """)
            // 跟这条早退之外的每一条路径口径一致:歌词还在(collapseDelay 恒为 0),
            // 收缩观察窗就该清零。漏了这一句的话,"间隙里刚起了一个观察窗 → 歌词回来但
            // 全是短句 → 一路走这条早退"时,那个起点会一直挂着;等下次真要收进图标槽时
            // observeRemaining 已经被算成 0,收缩当场就发生 —— 观察窗(专治"缩了又扩"
            // 那对重建)等于白设。
            collapseObserveBegan = nil
            // 内容照常实时画进当前这个(偏宽的)槽里 —— 收缩跳过的只是几何。
            interim(button)
            return
        }

        // 只看**长度**,不看形态。铁律 1 说的是"只在项出生那一刻按当时的宽度给邻居排位"——
        // 邻居关心的只有 length。长度一模一样时重建一次,邻居前后位置完全相同,对布局零收益,
        // 却实打实花掉一次重建配额、把下一句的几何推进静默窗。自适应下文字宽顶到上限的句子,
        // `.text`(槽宽 = 文字宽)与 `.fixed`(槽宽 = 最大宽度)两边算出来就是同一个数(分界只差
        // `MenuBarMarqueeRenderer.presentation` 的 0.5pt 容差),这种纯形态翻转会成簇出现。
        //
        // 不重建 **≠** 不换画法:形态变化照旧走 `render`,三条渲染路径(`showIcon` /
        // `showStaticText` / `showFixedWidth`)各自显式清掉另外两条的残留(title、image、
        // imagePosition、scrollingLabel、liveIconView)。不重建对 popover 锚点也更安全(重建 = 把锚连根拔掉)。
        let needsRebuild: Bool
        if let item = statusItem {
            needsRebuild = item.length != length
        } else {
            needsRebuild = true
        }
        guard needsRebuild else {
            collapseObserveBegan = nil
            // 形态变了但没重建时也要把缓存键跟上:`displayClass` 还被 renderInterimLyrics、
            // 悬浮控件门控等处当"屏幕上现在是歌词槽还是图标槽"读(见那几处的 guard),停在
            // 旧值会误判。这里更新它只会让它更准 —— 上面那条 skipsResize 早退里刻意保留的
            // 陈旧是另一回事(那条连内容都还没按新形态画)。
            let classChanged = displayClass != cls
            displayClass = cls
            if let button = statusItem?.button { render(button) }
            // 图标槽 ↔ 歌词槽:悬停接管的第 4 条条件变了,指针没动也要重判一次。
            if classChanged { scheduleHoverResync() }
            return
        }

        // 按钮上锚着东西(面板 / 右键菜单 / 首次位置提示气泡)时把几何变化整个挡下来。这个按钮**就是
        // 它们的锚点视图**,而重建 = removeStatusItem + 新建一项,等于把锚连根拔掉:轻则面板当场自己
        // 消失(用户手还在上面),重则内容按新槽宽画出去、槽却还是旧宽度,歌词压到左边邻居
        // 的图标上。自适应宽度模式下**每换一句**都改槽宽,歌词间隙/暂停的收缩也改,开着期间都会踩到。
        //
        // 不排期补做,交给收起那一刻的 refresh()(setPanelOpen(false)、popUpFullMenu 返回、提示气泡
        // 关闭)—— 开着就重建这件事本身没有安全的时机。
        if anchorIsBusy, statusItem != nil {
            logger.notice("slot rebuild suppressed (anchor busy): \(self.displayClass, privacy: .public) -> \(cls, privacy: .public)(\(length, privacy: .public))")
            // 内容不等几何:目标是图标就地画;目标是歌词就按当前(被锚住不许动的)槽宽画一版过渡
            // —— renderInterimLyrics 只改 button 内容、零重建零碰锚点,开着期间调用同样安全。
            //
            // 这条**刻意不跟**下面推迟分支那道「内容保持期内不画图标」:那条要靠
            // collapseObserveBegan 计时,而这条路径在计时开始前就 return 了,没有"窗口走完"这回事
            // —— 照搬过来就变成"面板开着期间歌词一直挂着",面板开多久挂多久,比闪一下更糟。
            // 面板开着本身就是用户正在操作的几秒钟,不是那个要保护的间隙。
            if let button = statusItem?.button {
                if cls == "icon" { render(button) } else { interim?(button) }
            }
            return
        }

        // 放行之后、节流之前记一行**决策现场**:上面那条 `slot resize skipped` 只记被挡下的,
        // 这条记被放行的 —— 一行活不过静默窗却拿到了几何配额时,看 dwell 才分得清是时长预测偏大,
        // 还是它压根是 nil(`skipsResize` 对 nil 直接放行,不过时长判据)。
        // debug 级(不落盘,要现场就 `log stream --level debug`),只记长度和秒数、**不记歌词正文**。
        if let item = statusItem {
            logger.debug("""
                slot decide: \(self.displayClass, privacy: .public)(\(item.length, privacy: .public)) \
                -> \(cls, privacy: .public)(\(length, privacy: .public)) \
                dwell=\(dwellSeconds ?? -1, privacy: .public) \
                sinceRebuild=\(Date().timeIntervalSince(self.lastRebuildAt), privacy: .public)
                """)
        }

        // ---- 离开图标槽、或目标还不作数时:先让「该显示哪一句 / 多宽」落定,再建 ----
        //
        // 播放状态一变 `refresh()` 立刻就跑(@Published 直通),而"现在该显示第几句"要等歌词那一拍
        // (`fastTick`),所以边界上的第一次重建常按**还没换过来的那一行**建,几十毫秒后才发现建错 ——
        // 那时 3 秒配额已经花掉,正确的宽度只能推迟落地、正好落在句中,还会把节流起点往后拖、连累
        // 后面几次。换歌那一下同理:「♪ 歌名」占位那一刻新歌的歌词还没解析出来,`upcomingW` 拿不到值。
        // 所以离开图标槽、或目标还不作数(targetIsProvisional)时先压一个落定窗:窗内什么都不建、
        // 也不画(38pt 的图标槽里塞歌词只会闪成一条缝),到点按**当时最新**的目标建一次。见 06 章决策 11。
        //
        // 收进图标槽有它自己的收缩观察窗(collapseDelay),两者目的不同:那个是"别为一段
        // 一两秒的间隙白收一次",这个是"别按还没落定的目标建"。
        // 窗口**不因目标变化重新计时**:那样目标一直在变就永远建不出来。固定窗 + 到点取
        // 最新值,既没有饿死的可能,也正好拿到落定后的那个值。
        // 窗口**一旦开了就粘住**(`iconExitSettleBegan != nil`):开窗的那一拍目标是"不作数"的,
        // 下一拍算出来的往往已经作数了 —— 只看当拍的 provisional 的话,窗口会在第二拍当场失效、
        // 立刻建一次,等于没等。
        let settleOpen = iconExitSettleBegan != nil
        if statusItem != nil, displayClass == "icon" || targetIsProvisional || settleOpen,
           lyricSlotClasses.contains(cls) {
            let now = Date()
            let began = iconExitSettleBegan ?? now
            iconExitSettleBegan = began
            let remaining = Self.iconExitSettleSecs - now.timeIntervalSince(began)
            if remaining > 0 {
                logger.debug("""
                    slot icon-exit settling \(remaining, privacy: .public)s: \
                    -> \(cls, privacy: .public)(\(length, privacy: .public))
                    """)
                let work = DispatchWorkItem { [weak self] in self?.refresh() }
                pendingRefresh = work
                DispatchQueue.main.asyncAfter(deadline: .now() + remaining + 0.01, execute: work)
                return
            }
        }
        iconExitSettleBegan = nil

        if statusItem != nil {
            let now = Date()
            let observeRemaining: TimeInterval
            // 已经是图标槽、只是图标宽度变了(换款式 / 大小 / 封面开关):没有要等的歌词间隙,不开收缩观察窗,
            // 只受重建节流约束。
            if collapseDelay > 0, displayClass != "icon" {
                let began = collapseObserveBegan ?? now
                collapseObserveBegan = began
                observeRemaining = max(0, collapseDelay - now.timeIntervalSince(began))
            } else {
                collapseObserveBegan = nil
                observeRemaining = 0
            }
            let delay = max(observeRemaining, Self.rebuildQuietSecs - now.timeIntervalSince(lastRebuildAt))
            if delay > 0 {
                // debug 级(降噪):推迟是自适应模式的**常态**节流路径,每换一句
                // 都走到,notice 级会让它逐句落盘。错位排查真正要对时间线的是"重建何时
                // 执行"(下面那条,3s 至多一次,保持 notice);推迟细节要看时开 debug 采集。
                logger.debug("slot rebuild deferred \(delay, privacy: .public)s: \(self.displayClass, privacy: .public) -> \(cls, privacy: .public)(\(length, privacy: .public))")
                // 推迟的只是**几何**,内容不等(自适应模式逐句都是几何变化,内容若跟着
                // 几何一起等,就会逐句都可能晚 3s):目标是图标就在内容保持期满后把图标画进还没变的槽里(图标在
                // 任意槽宽下都居中,见 showIcon);目标是歌词就按**当前槽宽**先画一版
                // 过渡(interim,装得下居中静止、装不下就地滚),槽宽跟上后 refresh
                // 会按目标重画。
                if let button = statusItem?.button {
                    if cls == "icon" {
                        // 歌词消失之后,**内容**和**几何**各有各的保持时长(取值理由见两个常量的声明处):
                        //   · 内容:满 iconContentHoldSecs(3s)才换成图标 —— 在那之前
                        //     一笔都不画,上一句留在原地,一两秒的间隙 / 假暂停整个看不出来;
                        //   · 几何:满 collapseDelay(slotReleaseSecs 8s)才缩窄 —— 中间这 5 秒里
                        //     图标画在**还没缩的宽槽**里。
                        //
                        // 判据只认观察窗已开多久,不认 delay:delay 还含重建静默节流那一半,
                        // 跟"这到底是不是一段间隙"无关。调用方压根没给窗口时(用户手动关掉
                        // 「菜单栏歌词」,collapseDelay 传 0)立刻画图标也立刻缩 —— 那不是间隙,是结论。
                        let heldFor = collapseObserveBegan.map { now.timeIntervalSince($0) } ?? .infinity
                        if heldFor >= Self.iconContentHoldSecs { render(button) }
                    } else {
                        interim?(button)
                    }
                }
                // 目标是图标、内容还没保持满 iconContentHoldSecs:在「满了」那一刻先醒一次把图标画上,
                // 别等到几何那一半(slotReleaseSecs,8 秒)才一起醒 —— 那样暂停后要 8 秒才换图标;悬停三键
                // 接管时歌词层已经清空,这 8 秒里槽位就是一块空白。
                var wake = delay
                if cls == "icon", let began = collapseObserveBegan {
                    let holdLeft = Self.iconContentHoldSecs - now.timeIntervalSince(began)
                    if holdLeft > 0 { wake = min(wake, holdLeft) }
                }
                let work = DispatchWorkItem { [weak self] in self?.refresh() }
                pendingRefresh = work
                DispatchQueue.main.asyncAfter(deadline: .now() + wake + 0.05, execute: work)
                return
            }
        }

        collapseObserveBegan = nil
        logger.notice("slot rebuild: \(self.displayClass, privacy: .public)(\(self.statusItem?.length ?? -1, privacy: .public)) -> \(cls, privacy: .public)(\(length, privacy: .public))")
        displayClass = cls
        lastRebuildAt = Date()
        rebuildStatusItem(length: length)
        if let button = statusItem?.button { render(button) }
        // 旧按钮连着追踪区域一起拆了,不会补发「离开」,新区域装上也不报「进入」:按指针此刻的位置重判一次。
        scheduleHoverResync()
        // 「菜单栏正中」用着时,两侧读数里自己这一格的位置也变了(从歌词槽缩回图标),补读一次。
        MenuBarOccupancy.shared.rescanSoon()
    }

    /// 槽位重建 / 换形态之后按指针此刻的位置重算「在不在这一项上」,再重判要不要接管。
    /// 排到下一拍:系统要先把新按钮摆进菜单栏,按钮窗口的位置才作数。
    private func scheduleHoverResync() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let button = self.statusItem?.button, let window = button.window {
                let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
                self.hoverInside = rect.contains(NSEvent.mouseLocation)
            } else {
                self.hoverInside = false
            }
            self.evaluateHoverEngagement()
        }
    }

    /// 整项销毁重建(为什么必须重建而不能原地改宽度,见 present() 头注)。
    ///
    /// ## macOS 27 以前(14 / 15 / 26):重建会把这一项"记住的位置"抹掉,必须自己保住
    ///
    /// 27 以前记位置用的是 AppKit 老式的 App 自有 UserDefaults 键
    /// `NSStatusItem Preferred Position <autosaveName>`;27 起改由系统 MenuBarAgent 集中管理
    /// (`com.apple.MenuBarAgent` → `TrailingItemPreferredPositions`),App 这边的键不再出现。
    /// 老机制下,这个键在重建时会被删掉(删键时机是**旧项 dealloc**,不是 `removeStatusItem`
    /// 当场),新项设 autosaveName 时因此查不到任何记住的位置 → 按默认插入点放到最左。
    ///
    /// 所以不去猜 AppKit 什么时候删、删几次,让新旧两项**不同名**:老机制下每次重建换
    /// 一代 autosaveName(`<基名>-g<N>`,N 持久化,重启后首次建项沿用),并在建新项**之前**把
    /// 位置写到新名字的键下——旧项 dealloc 删的是自己那条,碰不到新项的;新项第一次登记这个
    /// 名字,系统一定去 defaults 里读。写的是 App 自己的 defaults,不碰私有 API。
    /// 27+(MenuBarAgent 机制)不换代:位置在系统 plist 里、按固定名字管,换名字只会往那里多
    /// 登记垃圾、App 自己清不掉,而且 27 上没有这个 bug。老机制下键还不存在(装完还没
    /// 拖过)时没什么可带,也不换代,等用户拖过一次就有了。
    ///
    /// 跨机型 / 跨系统版本的证据见 06 章决策 30。
    private func rebuildStatusItem(length: CGFloat) {
        let defaults = UserDefaults.standard
        let preservedPosition = Self.usesLegacyPositionDefaults
            ? defaults.object(forKey: Self.preferredPositionDefaultsKey(for: Self.currentAutosaveName))
            : nil
        if preservedPosition != nil {
            let gen = defaults.integer(forKey: Self.autosaveGenerationDefaultsKey) + 1
            defaults.set(gen, forKey: Self.autosaveGenerationDefaultsKey)
            defaults.set(preservedPosition, forKey: Self.preferredPositionDefaultsKey(for: Self.currentAutosaveName))
        }
        if let old = statusItem { NSStatusBar.system.removeStatusItem(old) }
        let item = NSStatusBar.system.statusItem(withLength: length)
        statusItem = item
        attachButtonChrome(to: item) // 用的是换代后的 currentAutosaveName
        // 新的状态项挂在新的窗口上,可见性按它重新判一次(之后靠遮挡通知跟着变)。
        applyAnimationPause()
        // 系统放不下这一项时什么都不报,只能盯着窗口落在哪(06 章决策 114)。
        watchPlacement(of: item)
        // 上一代及更早的键过几秒清掉(旧项 dealloc 多半已经删了自己那条,这里兜底),别让每次
        // 重建都往 plist 里多留一条。当前代的键不动。
        if preservedPosition != nil {
            let prefix = Self.preferredPositionDefaultsKey(for: Self.statusItemAutosaveBaseName)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                // 「当前代」在执行时才取:这 3 秒里可能又重建过一次,捕获重建当时的那一代会把新一代的键删掉,
                // 状态项下次重建就跳到最左。
                let keep = Self.preferredPositionDefaultsKey(for: Self.currentAutosaveName)
                for key in UserDefaults.standard.dictionaryRepresentation().keys
                where key.hasPrefix(prefix) && key != keep {
                    UserDefaults.standard.removeObject(forKey: key)
                }
            }
        }
    }

    // MARK: - 点击路由

    @objc private func statusButtonClicked() {
        guard let button = statusItem?.button, let event = NSApp.currentEvent else { return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.type {
        case .rightMouseUp:
            popUpFullMenu()
        case .leftMouseUp:
            // ⌃左键 = 右键(松开时弹菜单,理由见 attachButtonChrome)。普通左键的松开忽略——
            // 面板在按下那一下已经弹了/收了。
            if flags.contains(.control) { popUpFullMenu() }
        case .leftMouseDown:
            // ⌘按下是系统的「拖动状态栏图标换位置」手势(见 MenuBarPositionHint),不能在
            // 拖的起点先弹一个面板出来;⌃按下是菜单的前半段,等松开。
            guard !flags.contains(.command), !flags.contains(.control) else { return }
            // 悬停三键接管着、且这一下正落在某个键上:走播放控制,不弹面板。
            //
            // 分派放在这里(而不是让那一层自己收 mouseDown)是为了不动上面那三条既有手势:
            // ⌘拖拽换位置、右键/⌃左键弹完整菜单、普通左键按下即弹面板,全都靠"整项只有
            // 一个点击目标"成立(自绘层都 hitTest -> nil)。落在三个键之外照旧弹面板:
            // 槽比三个键宽,两侧那块空地本来就是"点开面板"的语义,让它变成死区只会让人
            // 以为点坏了。开着「歌词旁的图标」时点那枚图标同样落在这条兜底上 —— 三个键
            // 只占歌词那一格(见 evaluateHoverEngagement 里 setSlot 那一行),不用为它单开分支。
            //
            // 点击位置**必须**从屏幕坐标换算,**不能**用 `event.locationInWindow`:macOS 26 起菜单栏由
            // MenuBarAgent 托管,那个坐标根本不在 button.window 的坐标系里(实测差约 11.5pt,而每个键
            // 只有 24pt 宽,正好够把"点暂停"判成"上一首";见 06 章决策 20)。悬浮歌词那排按钮的命中
            // 用的也是屏幕坐标(LyricsOverlayWindowController:`window.convertPoint(fromScreen: NSEvent.mouseLocation)`)。
            // 拿不到 window 就不认这一下的控制键,落回下面弹面板 —— 按钮不在窗口里本来也点不着。
            let pointInButton = button.window.map {
                button.convert($0.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
            }
            if let point = pointInButton, let control = hoverControls.control(at: point) {
                performTransportControl(control)
                return
            }
            panelController.toggle(relativeTo: button)
        default:
            break
        }
    }

    /// 点了「菜单栏正中」那一扇:手势跟状态栏那一格一样 —— 左键弹面板(挂在这一扇下面),悬停三键接管着时点在键上
    /// 是播放控制;右键 / ⌃左键弹完整菜单。
    private func centerLyricsClicked(_ click: MenuBarCenterLyrics.Click, view: NSView, at point: NSPoint) {
        switch click {
        case .menu:
            popUpFullMenu(in: view, at: point)
        case .primary:
            if let control = centerLyrics.hoverControl(in: view, at: point) {
                performTransportControl(control)
                return
            }
            panelController.toggle(relativeTo: view)
        }
    }

    /// 完整菜单在「菜单栏正中」那一扇上弹出:左上角落在点击处、菜单栏下沿,跟菜单栏里别的菜单一样往下展开。
    /// 不反白:那一扇没有菜单栏那种选中底色,换成选中文字色反而看不清。
    private func popUpFullMenu(in view: NSView, at point: NSPoint) {
        guard !statusMenuIsOpen else { return }
        if panelIsOpen { panelController.close() }
        let menu = menuController.makeMenu(onHighlightChange: { _ in })
        centerMenu = menu
        statusMenuIsOpen = true
        // 落点是第一项的上沿,菜单窗口顶上还有一圈留白;不扣掉的话顶边伸进菜单栏,被截掉一截、出滚动箭头(06 章决策 64)。
        menu.popUp(positioning: nil, at: NSPoint(x: point.x, y: view.bounds.minY - Self.menuTopInset), in: view) // 菜单追踪期间阻塞在这里
        statusMenuIsOpen = false
        refresh()
    }

    private static let menuTopInset: CGFloat = 6

    /// 把完整菜单按老样子弹出来:临时挂到 item.menu 上借 performClick 的原生弹出
    /// (位置/反白/键盘导航都是系统行为),弹完立刻摘掉,不然下次左键也变成菜单。
    private func popUpFullMenu() {
        guard let item = statusItem else { return }
        // 面板开着时右键 / ⌃左键同一个图标:面板的收起监听按按钮的位置放过了这一下,这里先收,别让菜单叠在面板上。
        if panelIsOpen { panelController.close() }
        let menu = menuController.makeMenu(
            onHighlightChange: { [weak self] on in
                self?.setButtonHighlighted(on)
                self?.scrollingLabel.setHighlighted(on)
                self?.liveIconView.setHighlighted(on)
                // 右键菜单是**可以**跟悬停接管同时在场的(指针停在这一项上按右键):反白
                // 蓝底上那三个字形也得跟着换成选中色,不然跟旁边的系统菜单项对不上。
                self?.hoverControls.setHighlighted(on)
            })
        item.menu = menu
        statusMenuIsOpen = true
        item.button?.performClick(nil) // 菜单追踪期间一直阻塞在这里,关掉才返回
        statusMenuIsOpen = false
        item.menu = nil
        // 菜单开着时挡下来的几何变化,收起这一刻一次性落地(同面板收起)。
        refresh()
    }

    // MARK: - 悬停三键

    /// 指针在不在这一项上(由 MenuBarHoverControlsView 的 tracking area 上报)。
    private var hoverInside = false
    /// 正在接管中:歌词收掉、三个键画着、refresh() 早退。
    private var hoverControlsEngaged = false
    /// 快捷键回声(`flashHint`)占着歌词槽的这段时间 `refresh()` 早退,到点补一次。
    private var hintActive = false
    private var hintTask: Task<Void, Never>?

    /// 进出都**不等**:指针一进来当场换成三个键,一离开当场变回歌词。
    ///
    /// 进入这一侧**别加延时**(像灵动岛 `hoverEnterDelay` 那样防"横穿菜单栏时闪一下"):手感上
    /// 慢半拍比偶尔闪一下更难受。横穿时会闪一下是这条取舍换来的,别当 bug 修回去
    /// (见 06 章「悬停显示播放控制」)。
    private func handleHoverChange(_ inside: Bool) {
        hoverInside = inside
        evaluateHoverEngagement()
    }

    /// 现在到底该不该接管。所有进出接管态的路径都收口在这里(hover 进出、开关拨动、
    /// 面板开合),各自算一遍完整条件而不是各改一半状态。
    ///
    /// 五个条件缺一不可:
    ///  1. 指针在这一项上(不等待,见 handleHoverChange);
    ///  2. 用户开了这个开关;
    ///  3. 面板没开 —— 面板自己就有三键,而且状态栏这一项**就是那张 popover 的锚点视图**;
    ///  4. 当前是歌词形态(text/fixed)。图标形态不接管:那个槽只有 38pt 上下,三个键画不下,
    ///     而且那时候本来就没在放歌;
    ///  5. **歌词那一格**装得下三个键(见 MenuBarHoverControls.layout —— 自适应宽度模式下
    ///     一句 ♪ 的槽宽只有二三十点)。开着「歌词旁的图标」时这一格比整个按钮窄一截
    ///     (图标宽 + 5pt 间距),门槛按窄的那个算。
    ///
    /// 第 4、5 条合起来还有一个副作用:**暂停之后歌词槽会收成图标槽**(refresh() 里那道
    /// lyricsActive guard,等收缩观察窗走完才缩;开着「暂停时保留歌词」时不收),所以"暂停 → 想再点播放"这条路只在指针
    /// 一直停在这一项上时才走得通 —— 接管期间 refresh() 早退,那次收缩根本不会发生,三个
    /// 键就停在原地等着。指针一离开,收缩才照旧进行。
    private func evaluateHoverEngagement() {
        // 先把"三个键该落在哪一格"喂进去,再判装不装得下 —— 顺序反了就是拿整个按钮的宽度去
        // 过门槛、结果画出一排压在图标上的键。**只在没接管时取**:接管期间几何是冻住的,
        // 没有重算的理由。
        if !hoverControlsEngaged { hoverControls.setSlot(currentLyricsSlot()) }
        let want = hoverInside
            && AppSettings.shared.menuBarHoverShowsControls
            && !panelShown
            && (displayClass == "text" || displayClass == "fixed")
            && hoverControls.fitsControls
        guard want != hoverControlsEngaged else { return }
        hoverControlsEngaged = want
        // notice 级:跟上面那些 slot rebuild / panel 日志对同一条时间线 —— "歌词莫名不见了"
        // 这类反馈只有对上时间线才分得清是接管、是收缩、还是重建错位。
        logger.notice("hover controls \(want ? "engaged" : "released", privacy: .public) (class=\(self.displayClass, privacy: .public))")
        if want {
            hoverControls.setPlaying(PlaybackCoordinator.shared.isPlayingSmoothed)
            hideLyricsForHoverControls()
            hoverControls.setEngaged(true)
        } else {
            hoverControls.setEngaged(false)
            hoverControls.setSlot(nil)
            // 接管期间 refresh() 一直早退,歌词和几何都停在接管那一刻。这里补一次,把这段
            // 时间里换过的句子、被挡下来的槽宽变化一次性落地 —— 跟面板收起那一刻补一次
            // refresh() 是同一个模型(见 present 头注的 panelIsOpen 分支)。
            refresh()
        }
    }

    /// 「菜单栏正中」那几扇的悬停三键。条件同状态栏那一格(`evaluateHoverEngagement`):指针在某一扇上、开关开着、
    /// 面板没开、那一扇的歌词格装得下三个键。接管期间 `refresh()` 早退、窗口不动,退出时补一次。
    private func evaluateCenterHoverEngagement() {
        let want = centerLyrics.isHovered && AppSettings.shared.menuBarHoverShowsControls && !panelShown
        guard want != centerLyrics.hoverEngaged else { return }
        if want {
            let coordinator = PlaybackCoordinator.shared
            guard centerLyrics.engageHoverControls(
                icon: lyricsIconBadge(), slotPadding: Self.lyricsSlotPadding,
                playing: coordinator.isPlayingSmoothed, withheld: coordinator.playbackControlsWithheldReason != nil,
                blocked: coordinator.blockedCommands)
            else { return }
            logger.notice("center hover controls engaged")
        } else {
            centerLyrics.releaseHoverControls()
            logger.notice("center hover controls released")
            refresh()
        }
    }

    /// 正中那一扇上弹着的完整菜单(给调试点击到点收起用)。
    private weak var centerMenu: NSMenu?

    /// `debug/menubar-center?hover=…&click=…`:当作指针进出、点了正中第一扇。右键那一下推迟到链接处理返回之后再弹
    /// (同 `popUpMenuFromDeepLink`),菜单 `debugMenuSeconds` 秒后自己收,验证时不用去点。
    func debugCenterInput(hover: Bool?, click: MenuBarCenterLyrics.Click?) {
        if let hover { centerLyrics.debugHover(hover) }
        guard let click else { return }
        guard click == .menu else {
            centerLyrics.debugClick(click)
            return
        }
        let open = Timer(timeInterval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                let close = Timer(timeInterval: Self.debugMenuSeconds, repeats: false) { _ in
                    MainActor.assumeIsolated { self?.centerMenu?.cancelTracking() }
                }
                RunLoop.main.add(close, forMode: .common)
                self?.centerLyrics.debugClick(.menu)
            }
        }
        RunLoop.main.add(open, forMode: .common)
    }

    private static let debugMenuSeconds: TimeInterval = 3

    /// 歌词那一格在按钮里的位置(纵向给满)。三个键就排在这一格里。
    ///
    /// **从槽宽 `item.length` 反推,别问歌词层要**:歌词层那份几何按 `plan` 算,而 `plan` 是易失的
    /// (悬停接管时被清一次、暂停收成图标那条路又清一次),`displayClass` 却可能因为重建节流还停在
    /// `"fixed"` —— "该不该接管"说是、"歌词格在哪"却答不上来,三个键的位置就在两套之间跳,
    /// 差 12.5pt 正好够点到隔壁键(06 章决策 21)。槽宽是这一项的硬事实,只有重建才变,而重建
    /// 期间本来就不接管。算式与歌词层摆图层共用一份,在 `MenuBarHoverControls.lyricsSlot`。
    ///
    /// `item.length - lyricsSlotPadding` 这个反推口径跟 `usableLyricsWidth` 一致。
    private func currentLyricsSlot() -> CGRect? {
        guard let item = statusItem, let button = item.button else { return nil }
        let icon = lyricsIconBadge()
        guard let slot = MenuBarHoverControls.lyricsSlot(
            buttonWidth: button.bounds.width,
            contentWidth: item.length - Self.lyricsSlotPadding,
            reservedIconWidth: MenuBarProgressIcon.reservedWidth(for: icon),
            iconLeading: icon?.position == .leading)
        else { return nil }
        // 纵向给满:22pt 高的菜单栏里再按行高抠掉上下各 2pt,只会让人觉得"边上点不中"。
        return CGRect(x: slot.x, y: button.bounds.minY,
                      width: slot.width, height: button.bounds.height)
    }

    /// 接管那一刻把歌词收掉。**只碰内容,一点不碰几何**:槽宽(item.length)、按钮上那张
    /// 撑宽度的透明占位图都原样留着 —— 否则 hover 一进一出就是连发两次状态栏项重建,正撞
    /// present 头注第 2 条铁律(两次重建相隔 ~1s 会把邻居的**像素**晾在旧位置且不自愈)。
    private func hideLyricsForHoverControls() {
        // 开着「歌词旁的图标」时只收歌词、**把图标留在原地**。那枚图标画在 scrollingLabel 自己的
        // 图层上,`clear()` 会连它一起抹掉。判据读**这一层的实际状态**而不是设置值:设置刚改完、
        // 还没走到重画时两者会短暂不一致。
        if scrollingLabel.showsIconBadge {
            scrollingLabel.clearLyricsKeepingIcon()
        } else {
            scrollingLabel.clear()
        }
        liveIconView.clear()
        // showStaticText 那条路的文字是**按钮自己**画的,不清掉会跟三个键叠在一起。
        // 两条都要清:attributedTitle 是自定义文字色那一支设的,title 是没设自定义色那一支。
        statusItem?.button?.attributedTitle = NSAttributedString(string: "")
        statusItem?.button?.title = ""
        // toolTip 刻意不动:它挂的是完整这一行歌词,"想读全文就悬停"这条出路照旧;而且
        // NSView.toolTip 的 setter 会自己偷偷装一个 tracking area(见
        // MenuBarPanelQuickSettings 里那段实测),在 hover 这条高频路径上反复置空再设回来
        // 等于反复动 tracking 机制,不值当。
    }

    /// 悬停三键点下去干什么。跟悬浮歌词那排按钮逐字同一套语义:
    ///  - 播放/暂停走 PlaybackCoordinator 的**乐观回声版**(见 userTogglePlayPause),不直接
    ///    调 MusicPlaybackController.playPause();
    ///  - 三个动作都套"点了才校验权限"的守卫。
    private func performTransportControl(_ control: MenuBarTransportControl) {
        switch control {
        case .previous: Self.withMusicPermission { MusicPlaybackController.previousTrack() }
        case .playPause: Self.withMusicPermission { PlaybackCoordinator.shared.userTogglePlayPause() }
        case .next: Self.withMusicPermission { MusicPlaybackController.nextTrack() }
        }
    }

    /// "点了才校验权限":没问过就顺手弹一次系统授权对话框,已经拒绝过就 NSSound.beep() 给
    /// 一个"没有生效"的听觉反馈。必须用异步版 checkForCurrentPlayerSafely(同步版可能永久
    /// 挂起主线程,坑在它定义处)。面板里的三个播放键也走这一份(MenuBarPanel)。
    ///
    /// 同样的守卫另有三份:LyricsOverlayWindowController.withMusicPermission、
    /// NotchLyricsView.controlButton、LyrimuseActionRunner.perform(全局快捷键和
    /// lyrimuse://action 走它),改判据时一起改。
    static func withMusicPermission(_ action: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            guard await MusicAutomationPermission.checkForCurrentPlayerSafely(askIfNeeded: true) else {
                NSSound.beep()
                return
            }
            action()
        }
    }

    // MARK: - 决定现在该显示什么

    /// 这一刻的双排状态:`refresh()` 算一次,`showFixedWidth` / `renderInterimLyrics` / 两条
    /// 填色路径都读它 —— 主行字体、副行文字、副行档位三样必须出自同一次判定,各处现读设置会在
    /// 「♪ 歌名」兜底(按单行画)与歌词句(按双排画)之间对不上号。
    private struct RowState {
        /// `.off` = 单行(含副行开着、但此刻显示的是「♪ 歌名」兜底的情况)。
        var kind: LyricSecondaryLine
        var secondaryText: String?
        /// 主行长图 / 测宽 / 逐字边界共用的字体,由 `MenuBarMarqueeRenderer.mainFont(for:twoRows:)` 算。
        var mainFont: NSFont
        /// 同一行接着译文时,译文那段(含分隔符)从第几个 UTF-16 单元起(`MenuBarLyricText.text`);其余 nil。
        var inlineTranslationStart: Int? = nil
        /// 主行这一句在展示面里的下标(跟 `displayedLine` 取的同一句);兜底、回声、占位为 nil。
        var lineIndex: Int? = nil
        var twoRows: Bool { kind.showsSecondaryRow }
    }
    private var rowState = RowState(kind: .off, secondaryText: nil, mainFont: NSFont.menuBarFont(ofSize: 0))

    /// 这一刻显示的是「♪ 歌名」兜底而不是歌词句(见 MenuBarSlotPolicy.displayText):配速与中间态渲染
    /// 据此不按歌词时长算(dwellSeconds 传 nil 走固定速度那条退路)。
    private var titleFallbackActive = false

    /// 同一个 runloop 回合里被订阅打醒多次时只跑一次:一次换行会同时惊动好几条订阅(compactLine、
    /// currentLine、rowState 相关的那几条…),不合并的话 `refresh()` 一回合要跑 3~4 遍,每遍都重新量
    /// 文字宽、重算 `presentation`、重建卡拉OK填色路径,结果相同。
    ///
    /// **只有订阅走这条,直接调用点一律保持同步**,因为有两处依赖同步语义:
    /// ① `start()` 末尾那次 —— 紧接着就要读 `statusItem?.button`(见那里的注释);
    /// ② `setPanelOpen(false)` 那次 —— `evaluateHoverEngagement()` 必须看到 refresh 已经画完的内容,
    ///    否则两次内容重画互相盖。`pendingRefresh` 的延迟重跑本身已经是异步的,再包一层没意义。
    private func scheduleRefresh() {
        guard started, !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.refresh()
        }
    }

    private var refreshScheduled = false

    private func refresh() {
        guard started else { return }
        // 悬停三键接管期间**什么都不动**。下面三条展示路径(showIcon / showStaticText /
        // showFixedWidth)都会无条件把另一个子层 clear 掉、重设 button.image/title ——
        // 而 refresh() 被十几条订阅高频调用(换句、开关、颜色、字重字号、播放状态…),
        // 不早退的话换一句歌词就把三个键冲掉了。
        //
        // 歌词和几何都停在接管那一刻,退出接管时 evaluateHoverEngagement 补一次 refresh()
        // 把这段时间的变化一次性落地(跟面板开着期间挡下几何变化同一个模型)。
        // 中间那个键的 ⏸/▶ 不靠这条路更新 —— 它有自己的订阅(isPlayingSmoothed)。
        // 快捷键回声占着歌词槽时同理,到点 `flashHint` 那边补一次。
        guard !hoverControlsEngaged, !centerLyrics.hoverEngaged, !hintActive else { return }
        let settings = AppSettings.shared
        let coordinator = PlaybackCoordinator.shared
        // 单行展示面取 compactLine(唱完就切走,见 CompactLyricLead)。
        //
        // 长间奏中段 compactLine 是 nil,这里**必须**给一个非空的占位而不是空串:空串会
        // 落进下面那条 `guard ... lyricsActive` 把整个歌词槽收回成小图标(一次状态项重建),
        // 而长间奏动辄十几秒 —— 表现就是菜单栏歌词塌掉、过一会儿又弹回来(06 章决策 11)。
        //
        // 副行(双排):开着时主行改取 **currentLine**(唱到哪句显示哪句,悬浮歌词语义),不按
        // 提前量抢先切到下一句 —— 跟灵动岛副行同一条决策(05 章决策 24 / 06 章决策 27):副行要显示的
        // 译文 / 罗马音是"这一句"的、下一句是"这一句的下一句",主行若还抢跑,提前量窗口里主行已经是下一句、
        // 副行「下一句」却还是同一句。配速(lineDwellSeconds)与提前量(恒 0)随之切成 currentLine
        // 那套 —— 跟设置页预览(它一直镜像 currentLine)同一口径。
        //
        // 「显示内容」选译文、副行选「译文(同一行)」时主行换成译文 / 原文接着译文,都按单行排(`MenuBarLyricText`)。
        let textMode = settings.menuBarLyricTextMode
        let secondaryKind = shownSecondaryLine
        // 「显示内容」选了歌名(带不带歌手):这一格只显示歌名,不按下一句歌词定宽、不用整首的起步宽度。
        let songTitleOnly = settings.menuBarLyricsContent.showsSongTitle
        let line = secondaryKind.displayedLine(compactLine: coordinator.menuBarLyrics.compactLine, currentLine: coordinator.menuBarLyrics.line)
        // 前奏/间奏占位给的是三点那个**记号串**,不是音符 —— 记号串在 scrollingLabel 那边
        // 会被换成三颗 CALayer 圆点(跟悬浮歌词/灵动岛/歌词窗口同一条 GapDotsCurve)。
        // 别顺手把下面 MenuBarSlotPolicy 那个「♪ 歌名」兜底也换掉:那说的是"这首歌没词",
        // 跟"有词、只是此刻在间奏"是两件事。
        let composed = line?.plainText.map {
            MenuBarLyricText.text(plainText: $0, translation: line?.translation, mode: textMode)
        }
        let lyricText = composed?.text
            ?? (coordinator.menuBarLyrics.compactPlaceholder ? MenuBarMarqueeRenderer.gapDotsToken : "")
        // 压根没有可显示的行(整首没歌词 / 还在搜)时按开关用歌名占槽,不塌回图标 ——
        // 判据与三条边界(暂停不占宽 / 广告不显示 / 没歌名不兜底)都在 Core 的 MenuBarSlotPolicy.displayText,
        // 这里只消费。nil = 照旧收回图标。歌词旁那枚图标开着时兜底文字不带 ♪ 前缀(理由见那个函数)。
        // 「暂停时保留歌词」开着时暂停照样返回这一句,下面状态栏那一格和正中那几扇都按在显示歌词走,槽宽不变。
        let display = MenuBarSlotPolicy.displayText(
            lyricText: lyricText, title: coordinator.displayTitle,
            isPlaying: coordinator.isPlayingNow, isAdBreak: coordinator.isCurrentTrackAdBreak,
            showsTitleWhenNoLyrics: settings.menuBarShowsTitleWhenNoLyrics,
            placeholderGlyph: MenuBarMarqueeRenderer.placeholderGlyph,
            iconBesideLyrics: settings.menuBarLyricsIconPosition != .off,
            songTitleOnly: songTitleOnly,
            artist: settings.menuBarLyricsContent == .titleArtist ? coordinator.displayArtist : "",
            keepsLyricsWhenPaused: settings.menuBarKeepsLyricsWhenPaused)
        let text = display?.text ?? ""
        titleFallbackActive = display?.isFallback ?? false
        // 「♪ 歌名」兜底不是歌词句,没有副行可言,照旧按单行(13pt)画。
        let twoRows = secondaryKind.showsSecondaryRow && !titleFallbackActive
        // 兜底文字不是歌词句,没有"这一句会显示多久"可言:配速走固定速度那条既有退路。
        let dwell: Double? = titleFallbackActive ? nil
            : (twoRows ? coordinator.menuBarLyrics.lineDwellSeconds : coordinator.menuBarLyrics.compactDwellSeconds)
        // 提前量窗口里这一句已经显示、但还没开唱(所以也还没染色)——滚动得等它走完才准起步,
        // 否则表现就是"还没染色就已经在滚"。双排取的是正在唱的那一句,出现即开唱,恒 0。
        let leadIn = twoRows ? 0 : coordinator.menuBarLyrics.compactLeadInSeconds
        rowState = RowState(
            kind: twoRows ? secondaryKind : .off,
            secondaryText: twoRows
                ? secondaryKind.secondaryText(currentLine: line, nextLineText: coordinator.menuBarLyrics.nextText) : nil,
            mainFont: MenuBarMarqueeRenderer.mainFont(for: text, twoRows: twoRows),
            inlineTranslationStart: display?.isFallback == false && text == lyricText ? composed?.translationStart : nil,
            lineIndex: display?.isFallback == false && line != nil
                ? (secondaryKind.showsSecondaryRow ? coordinator.menuBarLyrics.lineIndex : coordinator.menuBarLyrics.compactLineIndex)
                : nil)
        let lyricsActive = display != nil
        // 占位态(「♪ 歌名」兜底 / 间奏 ♪)按**即将到来的那一句**定宽。
        // 判据见 `upcomingLineSlotWidth`;非占位态恒 0,对正常歌词句零影响。
        let placeholderNow = !songTitleOnly && (titleFallbackActive || MenuBarMarqueeRenderer.isPlaceholder(text))
        let upcomingW = upcomingLineSlotWidth(isPlaceholder: placeholderNow)

        // 「菜单栏正中」:有能用的屏时歌词画进那几块屏正中的窗口,状态栏这一格只留图标(那一格的槽宽规则、节流都不涉及)。
        // 一块能用的屏都没有(菜单栏不常驻)时整段跳过,照旧走下面状态栏那一格。
        let centerable = settings.menuBarLyricsPlacement == .screenCenter ? MenuBarCenterLyrics.targetScreens() : []
        // 换回状态栏那一格时,下面要用的整首起步槽宽在这一句里当场补量。菜单栏歌词关着时照样报:开关打开那一刻先问量不量宽、
        // 后刷新这里,关着时报成没在用会白量一次。
        if MenuBarCenterLyrics.inUse.value == centerable.isEmpty { MenuBarCenterLyrics.inUse.send(!centerable.isEmpty) }
        let centerScreens = settings.showLyricsInMenuBar ? centerable : []
        // 两侧读数只在真有屏要放、有词要显示(或还摆着)时才要。停下时读数留着,再开就按它先摆、后台补读一轮再校正。
        centerWanted = !centerScreens.isEmpty && (lyricsActive || centerLyrics.isShowing)
        updateCenterWatch()
        if !centerScreens.isEmpty {
            present(class: "icon", length: iconSlotLength, collapseDelay: 0) {
                showIcon($0)
            }
            // 首轮还没读完(刚授权、刚打开)时当场补一轮,别等下一次轮询。
            if lyricsActive { MenuBarOccupancy.shared.scanIfNotReady() }
            if lyricsActive, MenuBarOccupancy.shared.isReady || centerLyrics.isShowing {
                // 已经摆着的不因为补读收回去(晚授权那一刻 isReady 会先变假),按手上的读数接着画。
                presentCenter(text: text, on: centerScreens, dwell: dwell, leadIn: leadIn,
                              icon: lyricsIconBadge(), karaoke: true)
            } else if lyricsActive {
                // 两侧还没读全(刚打开、第一轮扫描约 3 秒),先不出来,扫完那一下 onChange 会补一次重算。
                centerLyrics.keep(only: [])
            } else {
                // 歌词间隙 / 暂停先留一会儿,跟状态栏那一格同一个保持时长。
                centerLyrics.keep(only: centerScreens)
                centerLyrics.hide(after: Self.iconContentHoldSecs)
            }
            return
        }
        centerLyrics.keep(only: [])

        // 没开菜单栏歌词 / 没在播放 / 当前句为空:收回图标槽。
        // iconSlotLength 给出系统标准方形宽度,并为大图标保留足够空间;出生就带显式宽度,
        // 避免 variableLength 出生、图片事后再设导致的邻居不重排和收缩缺口。
        //
        // 收缩观察窗只给"开关开着但此刻没词"(歌词间隙/暂停/广告,常在 1~2s 内结束);
        // 用户手动关开关是明确意图,立刻缩回(仍受重建静默节流保护)。
        let wantsLyrics = settings.showLyricsInMenuBar && lyricsActive
        // 从图标换成歌词之前读一次那颗按钮和胶囊,`capAhead` 按此刻的样子估(图标槽可能很久没判过)。
        if wantsLyrics, !lyricsWanted, fitCap == nil, !fitIconOnly { readMenuBarAgent {} }
        // 只留图标时图标槽不重建、窗口不挪,歌词回来(暂停后继续、间隙结束)时补一次判定,地方够就放宽。
        if wantsLyrics, !lyricsWanted, fitIconOnly { schedulePlacementCheck() }
        lyricsWanted = wantsLyrics
        updateNeighborWatch()
        guard settings.showLyricsInMenuBar, lyricsActive else {
            present(class: "icon", length: iconSlotLength,
                    collapseDelay: settings.showLyricsInMenuBar ? Self.slotReleaseSecs : 0) {
                showIcon($0)
            }
            return
        }
        // 图标旁那一格收窄过仍被系统藏掉:只留图标、立刻收,停稳后地方够了再放宽(`widenIfRoom`)。
        guard !fitIconOnly else {
            present(class: "icon", length: iconSlotLength, collapseDelay: 0) {
                showIcon($0)
            }
            return
        }
        // 收窄过时「最大宽度」夹到收窄后的那一格里,装不下的句子在里面滚。
        let maxWidth = MenuBarStatusItemFit.lyricsWidth(
            maxWidth: MenuBarMarqueeRenderer.lyricsMaxWidth(settings), cap: fitCap,
            reserved: MenuBarProgressIcon.reservedWidth(for: lyricsIconBadge()) + Self.lyricsSlotPadding)
        // 地板(`MenuBarSlotFloor`)按歌名+歌手认换歌,按「第几句 + 这段字」认换句。
        let slotTrackKey = coordinator.title + "\u{1F}" + coordinator.artist
        let slotLineKey = (rowState.lineIndex.map(String.init) ?? "-") + "\u{1F}" + text
        let slotNow = Date()
        let floorBefore = slotFloor
        // 「♪ 歌名」兜底时这首的歌词已经有了:歌名最多占到第一句歌词要的槽宽,更长的在里面滚(`MenuBarSlotPolicy.titleFallbackWidth`)。
        let presentWidth = titleFallbackActive && !songTitleOnly && textMode == .original
            && settings.menuBarLyricsWidthMode == .adaptive
            ? MenuBarSlotPolicy.titleFallbackWidth(
                maxWidth: maxWidth, songRowWidth: coordinator.menuBarSongRowWidth, upcomingWidth: upcomingW,
                lyricsKnown: coordinator.hasLyricsContent)
            : maxWidth
        // "装得下还是要滚"这个判定跟设置页那条预览共用同一个函数,两边不可能漂 ——
        // 见 MenuBarMarqueeRenderer.Presentation。
        switch MenuBarMarqueeRenderer.presentation(
            for: text,
            windowWidth: presentWidth,
            // 让长句子在换到下一句之前滚完,而不是永远按固定速度爬。
            // 单行用 compactDwellSeconds 而不是 lineDwellSeconds:显示窗口不同(唱完就切走),
            // 用后者会把 dwell 算大 —— 长句后面接长间奏时按偏大的 dwell 配速,句子会在只滚出
            // 开头一小截时就被换掉。见 CompactLyricLead.displayDurationMs。双排显示的就是
            // currentLine,用它自己的时长。
            dwellSeconds: dwell,
            leadInSeconds: leadIn,
            widthMode: settings.menuBarLyricsWidthMode,
            font: rowState.mainFont
        ) {
        case .text(let visible):
            // 自适应态:槽宽跟着这一句的文字宽走 —— 每次变宽都是一次重建
            // (macOS 26 下这是唯一能让邻居让位的做法,见 present 头注)。
            //
            // visible != text 只发生在 windowWidth<=0 的截断退化路径 —— 那里既不染色也不
            // 画图标(格子小到画不出来),所以 icon 直接跟着这个条件取 nil,槽宽自然也不会
            // 白让出一块空地。
            let icon = visible == text ? lyricsIconBadge() : nil
            let reserved = MenuBarProgressIcon.reservedWidth(for: icon)
            let mainW = MenuBarMarqueeRenderer.width(of: visible, font: rowState.mainFont)
            // 双排:格宽取两行里宽的那个(副行比主行宽是常态 —— 译文往往更长),上限仍是「最大宽度」;
            // 超过上限的副行在格里尾部渐隐。单行:就是主行宽。
            let secondaryW = rowState.secondaryText.map {
                MenuBarMarqueeRenderer.width(of: $0, font: MenuBarMarqueeRenderer.doubleRowSecondaryFont,
                                             translation: secondaryKind == .translation)
            } ?? 0
            // 副行是「下一句」时不许它撑宽槽位,译文 / 罗马音照旧撑 —— 取舍见 `MenuBarSlotPolicy.naturalWidth`,
            // 设置页预览调的是同一个函数。装不下就走尾部渐隐,那条路本来就有。
            let naturalW = MenuBarSlotPolicy.naturalWidth(
                mainWidth: mainW, secondaryWidth: secondaryW, twoRows: rowState.twoRows,
                secondaryKind: secondaryKind, maxWidth: maxWidth)
            // 槽宽从整首定的起步宽度起(不超过「最大宽度」),比它宽的句子照旧撑宽:槽宽每变一次都要等静默窗才重建,
            // 等的时候新的一句画在旧槽里就会滚(见 present 头注)。按宽度断句开着时起步宽度是整首最宽的一行,一首之内
            // 不变;没开时是 `MenuBarSlotPolicy.songRowQuantile` 那一行。起步宽度按原文量,主行换成译文 / 接着译文时不用,
            // 逐句撑宽,同一首里不回缩(`MenuBarSlotFloor`)。
            let songW = MenuBarSlotPolicy.songSlotWidth(
                naturalWidth: naturalW,
                songRowWidth: songTitleOnly || textMode != .original ? 0 : coordinator.menuBarSongRowWidth,
                maxWidth: maxWidth)
            // 占位态给槽宽兜个底:让它现在就有即将到来那一句要的宽度,那一句出现时几何
            // 已经到位、不必再改一次。判据是 Core 的纯函数(有 selftest),这里只喂数 ——
            // "下一句"怎么量在 `upcomingLineSlotWidth`,"该不该用它"在 `MenuBarSlotPolicy.slotWidth`。
            let textW = MenuBarSlotPolicy.slotWidth(
                naturalWidth: songW, upcomingWidth: upcomingW,
                isPlaceholder: placeholderNow, maxWidth: maxWidth)
            // 同一首歌内小幅回缩不缩槽、撑宽后连着窄够了才缩(MenuBarSlotFloor),判据、代价与"为什么是换歌而不是
            // 换行重置"都在它的声明处。下面 .fixed 那条在自适应下同样记进地板,两条共用一个地板。
            let naturalSlotW = textW + reserved + Self.lyricsSlotPadding
            // 换歌后新歌的歌词还在路上:先保持原来的歌词槽、地板不重置,歌词出来按真实宽度只建一次;
            // 确定没有歌词或是纯音乐时照旧收成占位宽度(`MenuBarSlotPolicy.waitsForLyrics`)。
            let waiting = MenuBarSlotPolicy.waitsForLyrics(
                isPlaceholder: placeholderNow, upcomingWidth: upcomingW,
                hasLyricsContent: coordinator.hasLyricsContent, lacksLyrics: coordinator.currentTrackLacksLyrics,
                onLyricSlot: displayClass == "text" || displayClass == "fixed")
            let heldLength = slotFloor.holdsForPendingLyrics(trackKey: slotTrackKey, waiting: waiting, now: slotNow)
                ? statusItem?.length : nil
            // 缩回之前往后看、换歌起步取后面最宽那句(地板头注);这一句菜单栏不会为它改槽宽时地板先不缩。
            let aheadPeak = heldLength == nil
                ? lookaheadPeakWidth(secondaryKind: secondaryKind, maxWidth: maxWidth).map { $0 + reserved + Self.lyricsSlotPadding }
                : nil
            let floored = heldLength ?? slotFloor.width(
                target: naturalSlotW, trackKey: slotTrackKey, lineKey: slotLineKey, now: slotNow,
                aheadPeak: aheadPeak, dwellSeconds: dwell, quietSecs: Self.rebuildQuietSecs)
            scheduleSlotFloorWake()
            if let heldLength {
                logger.debug("slot held for pending lyrics: \(heldLength, privacy: .public) natural=\(naturalSlotW, privacy: .public)")
            }
            // 地板是收窄之前记下的,也要夹进收窄后的上限。
            let w = MenuBarStatusItemFit.slotLength(floored, debugMinimum: debugMinSlotLength, cap: fitCap)
            // 收了上限要按收窄后的宽度重排;地板退回这一次之前,同一刻不记两遍。
            if capAhead(of: w) {
                slotFloor = floorBefore
                refresh()
                return
            }
            // 地板到底有没有在撑着 —— 差值就是槽里多出来的那块空白。只记宽度,不记歌词正文。
            if floored != naturalSlotW {
                logger.debug("""
                    slot floor holding: natural=\(naturalSlotW, privacy: .public) \
                    floored=\(floored, privacy: .public) main=\(mainW, privacy: .public) \
                    secondary=\(secondaryW, privacy: .public)
                    """)
            }
            // 换歌重置那一刻的目标同样"还不作数" —— 理由见 MenuBarSlotFloor.didResetOnLastCall。
            let provisional = placeholderNow || slotFloor.didResetOnLastCall
            let fillPath = visible == text ? karaokeFillPath(for: text) : nil
            // 歌词格宽按槽宽反推,别用 textW:地板撑着时多出来的那截要算进歌词格,「对齐方式」才是在整格里落位,
            // 否则靠右也会在右边空出一截(06 章决策 75);槽比这段文字窄时(换歌后先保持旧槽)按槽里真有的宽排,
            // 装不下就滚,别按文字全宽画、被槽边切掉半个字(06 章决策 148)。
            let slotRoom = w - reserved - Self.lyricsSlotPadding
            let slotTextW = slotRoom > 0 ? slotRoom : textW
            var slotPacing: MenuBarMarquee.ScrollPacing?
            if case .fixed(_, _, let pacing) = MenuBarMarqueeRenderer.presentation(
                for: text, windowWidth: slotTextW, dwellSeconds: dwell, leadInSeconds: leadIn,
                widthMode: .fixed, font: rowState.mainFont) {
                slotPacing = pacing
            }
            // 判据跟设置页预览共用(`MenuBarSlotPolicy.adaptiveDrawsWithLayers`)。
            if slotPacing != nil || MenuBarSlotPolicy.adaptiveDrawsWithLayers(
                hasFillPath: fillPath != nil, hasIcon: icon != nil, twoRows: rowState.twoRows,
                windowWidth: slotTextW, textWidth: mainW,
                inlineTranslation: rowState.inlineTranslationStart != nil, rainbow: settings.menuBarLyricsRainbow) {
                // 逐字染色画不进 button.title(那条路是 AppKit 自绘的单色文字,没有图层
                // 可以叠强调色),所以走图层渲染,窗口宽取歌词格宽 slotTextW:槽宽公式跟上面
                // 完全一致,footprint 不变,只是画的人是 scrollingLabel 而不是按钮。
                // **进度图标也走这条岔路**,理由一样:要按进度半染色的图标同样塞不进
                // button.title/image 那条 AppKit 自绘的路。**双排也走**:button.title 只能画一行。
                // **格子比文字宽时也走**:button.title 恒居中,短句在格里的落点要跟图层那条路是同一个
                // (自适应一律贴左,见 MenuBarScrollingLabel.restingAlignment 与 06 章决策 56)。
                present(class: "text", length: w, collapseDelay: 0,
                        dwellSeconds: dwell, targetIsProvisional: provisional,
                        interim: { [weak self] in self?.renderInterimLyrics($0, text: text) }) {
                    showFixedWidth($0, text: text, windowWidth: slotTextW,
                                   pacing: slotPacing, fillPath: fillPath,
                                   followPath: slotPacing == nil ? nil : followReadingPath(for: text),
                                   clockPaced: slotPacing != nil && dwell != nil, icon: icon,
                                   gapWindow: gapWindow(for: text), holdsStill: lyricHoldsStill)
                }
            } else {
                present(class: "text", length: w, collapseDelay: 0,
                        dwellSeconds: dwell, targetIsProvisional: provisional,
                        interim: { [weak self] in self?.renderInterimLyrics($0, text: text) }) {
                    showStaticText($0, visible: visible, full: text)
                }
            }
        case .fixed(let lineText, let windowWidth, let pacing):
            let icon = lyricsIconBadge()
            let fixedLength = windowWidth + MenuBarProgressIcon.reservedWidth(for: icon) + Self.lyricsSlotPadding
            // 自适应下要滚的长句同样记进这首歌的地板(夹上限之前的长度):槽此刻就是这么宽,下一句装得下、
            // 只窄了不到收缩容差时不缩回。固定宽度模式的槽宽恒定,不用记。见 06 章决策 126。
            var fixedProvisional = false
            if capAhead(of: fixedLength) {
                refresh()
                return
            }
            if settings.menuBarLyricsWidthMode == .adaptive {
                _ = slotFloor.width(target: fixedLength, trackKey: slotTrackKey, lineKey: slotLineKey, now: slotNow)
                fixedProvisional = slotFloor.didResetOnLastCall
                scheduleSlotFloorWake()
            }
            present(class: "fixed",
                    length: MenuBarStatusItemFit.slotLength(fixedLength, debugMinimum: debugMinSlotLength, cap: fitCap),
                    collapseDelay: 0,
                    dwellSeconds: dwell,
                    targetIsProvisional: fixedProvisional,
                    interim: { [weak self] in self?.renderInterimLyrics($0, text: text) }) {
                showFixedWidth($0, text: lineText, windowWidth: windowWidth, pacing: pacing,
                               fillPath: karaokeFillPath(for: lineText),
                               followPath: followReadingPath(for: lineText), clockPaced: dwell != nil, icon: icon,
                               gapWindow: gapWindow(for: lineText), holdsStill: lyricHoldsStill)
            }
        }
    }

    /// 把这一句画进「菜单栏正中」那几扇窗口,每块屏一扇。窗口宽跟着内容走(不超过「最大宽度」,也不超过那块屏两侧之间那一段),
    /// 以屏幕中线居中(有刘海时紧挨着刘海);装不下就在这个宽里滚 —— 断句、配速、提前量、染色、副行都跟状态栏那一格同一套。
    /// 两侧挤得放不下的屏不放。`karaoke`:要不要挂逐字填色和跟唱滚动(快捷键回声不挂)。
    private func presentCenter(text: String, on screens: [NSScreen], dwell: Double?, leadIn: Double,
                               icon: MenuBarScrollingLabel.IconBadge?, karaoke: Bool) {
        let reserved = MenuBarProgressIcon.reservedWidth(for: icon)
        let mainW = MenuBarMarqueeRenderer.width(of: text, font: rowState.mainFont)
        let secondaryW = rowState.secondaryText.map {
            MenuBarMarqueeRenderer.width(of: $0, font: MenuBarMarqueeRenderer.doubleRowSecondaryFont,
                                         translation: rowState.kind == .translation)
        } ?? 0
        let fillPath = karaoke ? karaokeFillPath(for: text) : nil
        let followPath = karaoke ? followReadingPath(for: text) : nil
        let gap = gapWindow(for: text)
        // 没有逐字时间轴的长句按播放时钟配速(暂停就停、倍速跟着变);快捷键回声、「♪ 歌名」兜底没有显示时长,照旧循环。
        let clockPaced = karaoke && dwell != nil
        let spoken = spokenText(for: text)
        var placed: [NSScreen] = []
        for screen in screens {
            guard let span = centerLyrics.span(on: screen) else { continue }
            let cap = min(MenuBarMarqueeRenderer.lyricsMaxWidth(AppSettings.shared),
                          span.upperBound - span.lowerBound - reserved - Self.lyricsSlotPadding)
            guard cap > 0 else { continue }
            let centerW = MenuBarSlotPolicy.centerWidth(
                mainWidth: mainW, secondaryWidth: secondaryW, twoRows: rowState.twoRows,
                fitsHoverControls: AppSettings.shared.menuBarHoverShowsControls, maxWidth: cap)
            guard case .fixed(let lineText, let win, let pacing) = MenuBarMarqueeRenderer.presentation(
                for: text, windowWidth: centerW, dwellSeconds: dwell,
                leadInSeconds: leadIn, widthMode: .fixed, font: rowState.mainFont)
            else { continue }
            placed.append(screen)
            let label = centerLyrics.show(on: screen, span: span, contentWidth: win + reserved + Self.lyricsSlotPadding,
                                          spoken: spoken)
            label.present(text: lineText, windowWidth: win, pacing: pacing,
                          fillPath: fillPath, followPath: followPath, clockPaced: clockPaced,
                          lineIndex: rowState.lineIndex, icon: icon,
                          secondaryText: rowState.secondaryText, secondaryKind: rowState.kind,
                          inlineTranslationStart: rowState.inlineTranslationStart,
                          gapWindow: gap, holdsStill: karaoke && !PlaybackCoordinator.shared.isPlayingNow)
        }
        centerLyrics.keep(only: placed)
        // 同 showFixedWidth 末尾:换句后立刻按真实播放位置对一次表。
        if fillPath != nil || followPath != nil || gap != nil || clockPaced { syncKaraokeClock(force: true) }
        if icon != nil { syncProgressClock(force: true) }
    }

    /// 设置页、深链改了跟这一项有关但不走订阅的东西(调试用的「当作没有刘海」)之后补一次重算。
    func setNeedsRefresh() { scheduleRefresh() }

    // MARK: - 这一格被系统藏掉(06 章决策 114)

    /// 收窄后整格的上限;nil = 没收窄过。
    private var fitCap: CGFloat?
    /// 收窄时减过一次半(估长不可信、或收窄后的那一格也被藏掉),再藏掉就只留图标。
    private var fitHalved = false
    /// 收窄过仍放不下(或估不出还能放多宽),只留图标。
    private var fitIconOnly = false {
        didSet { if fitStatus.lyricsWithdrawn != fitIconOnly { fitStatus.lyricsWithdrawn = fitIconOnly } }
    }
    /// 上一次判成在菜单栏上时,内容那一段的屏幕坐标。
    private var lastPlacedContent: CGRect?
    /// 上一次放宽:放宽前的上限和只留图标、排的长度、在哪块屏上估出能放多长、当时左边让给别家多宽。之后又被藏掉
    /// 就退回放宽前,并记进 `widenBlock`。`owners` 是放宽前有状态栏图标的那几家:放宽后被收起的几家辅助功能读不到。
    private var lastWiden: (cap: CGFloat?, iconOnly: Bool, length: CGFloat, room: CGFloat, neighbors: CGFloat, owners: Set<pid_t>,
                            rightEdge: CGFloat, screen: CGRect)?
    /// 这块屏上放不下过(`MenuBarStatusItemFit.WidenFailure`):筛掉差不多长的再试。当时在场的哪家退出、或重新试时清掉。
    private var widenBlock: (failure: MenuBarStatusItemFit.WidenFailure, screen: CGRect)?
    /// 记过放不下之后,到了能再试的时刻补一次判定(`scheduleWidenRetry`)。
    private var widenRetry: DispatchWorkItem?
    /// 胶囊占着放不宽时连着补看了几次,决定下一次隔多久;放得宽或放不下的记录清掉时归零。
    private var liveActivityChecks = 0
    /// 上次看到「显示隐藏菜单栏项目」按钮时,按钮右边、自己左边那几家(进程号)和在哪块屏。没有按钮时估长只扣它们。
    private var keptNeighbors: (owners: Set<Int32>, screen: CGRect)?
    /// 最近一次估长扣掉的别家宽度(含胶囊),和其中胶囊占的,给失败记录、日志和 `debug/state`。
    private var lastNeighborWidth: CGFloat?
    private var lastLiveActivityWidth: CGFloat = 0
    /// 头一次判成藏掉时 `MenuBarOccupancy` 读完过几轮:再判时要等它多读完一轮,别家的项按藏掉之后的样子数。
    private var neighborScanMark = 0
    /// 为等那一轮读数已经多等了几个稳定窗。
    private var neighborWaits = 0
    private static let maxNeighborWaits = 3
    /// 在 `MenuBarOccupancy` 登记的使用方:收窄过、只留图标或正判着藏没藏时要别家状态栏项的读数。
    private static let neighborClient = ObjectIdentifier(MenuBarStatusItemFit.self)
    /// 这一刻有歌词要放进状态栏那一格(开着菜单栏歌词、有当前句),由 `refresh` 写。
    private var lyricsWanted = false
    /// 这一刻「菜单栏正中」有屏要放、有词要显示(或还摆着),由 `refresh` 写。
    private var centerWanted = false
    private static let centerClient = ObjectIdentifier(MenuBarCenterLyrics.self)
    /// 状态栏那一格此刻在 `MenuBarOccupancy` 登记着要读什么,nil = 没在读。
    private var neighborNeed: MenuBarOccupancyReads.Need?
    /// 上一次从不读变成要读时读完过几轮:放宽要等之后读完的一轮,停着那段时间的读数不作数。
    private var neighborResumeMark = 0
    /// 屏幕看不见时排的判定留到看得见再做:判一次要经辅助功能读那颗按钮。
    private var placementCheckDeferred = false
    /// 只留图标时图标那一格也判成藏掉:收起歌词什么也没省下,也可能是判错了。歌词放回去,判成在菜单栏上或重新试之前不再收。
    private var withdrawHeld = false
    /// 「显示隐藏菜单栏项目」按钮此刻的 frame(AppKit 坐标),每次排判定时在后台读一次;没有、读不到(没有辅助功能权限、
    /// 系统不用 MenuBarAgent 排菜单栏)是 nil。
    private var overflowButtonFrame: CGRect?
    /// 跟那颗按钮同一次读到的实时活动胶囊(AppKit 坐标);读不到是 nil,这时用 `MenuBarOccupancy` 那一轮的。
    /// 那一轮全量扫完要好几秒,藏掉那一刻多半还没读回来。
    private var agentLiveActivities: [CGRect]?
    private var lastPlacement: MenuBarStatusItemFit.Placement = .pending
    /// 头一次判成藏掉时的窗口 frame:再等一个稳定窗、frame 没变才算数。
    private var hiddenCandidate: CGRect?
    private var placementObservers: [NSObjectProtocol] = []
    private var placementCheck: DispatchWorkItem?
    /// 每排一次判定加一,在后台读按钮期间又排了新的一次,旧的那次读完不判。
    private var placementGeneration = 0
    private var placementChecks = 0
    /// 窗口一直没排好(高 0)时最多再看几次。
    private var pendingRechecks = 0
    /// 按钮窗口最后一次挪动之后等多久再判。系统摆新项一路发移动通知:先在屏外、再到最左、再到位。
    private static let placementSettleSecs: TimeInterval = 1.5
    private static let maxPendingRechecks = 8
    /// `debug/menubar-slot?min-width=`:歌词那一格至少这么长,只在内存里,0 = 不撑。
    private var debugMinSlotLength: CGFloat = 0
    /// `debug/menubar-slot?room=`:当作估出来还能放这么长,只在内存里。
    private var debugAssumedRoom: CGFloat?
    /// `debug/menubar-slot?taller=`:判位置时当作按钮窗口比实际高这么多(上下各一半),只在内存里,0 = 不加。
    private var debugTaller: CGFloat = 0
    /// `debug/menubar-slot?raise=`:判位置时当作按钮窗口往上挪这么多,只在内存里,0 = 不挪。
    private var debugRaise: CGFloat = 0

    /// 拿来判位置的按钮窗口 frame:实际的 frame 加上 `debugTaller`、再往上挪 `debugRaise`。
    private func judgedFrame(_ frame: CGRect) -> CGRect {
        (debugTaller > 0 ? frame.insetBy(dx: 0, dy: -debugTaller / 2) : frame).offsetBy(dx: 0, dy: debugRaise)
    }

    /// 盯住新建那一项的按钮窗口:每挪一次、改一次尺寸、换一次屏都重新等它停稳。
    private func watchPlacement(of item: NSStatusItem) {
        placementObservers.forEach(NotificationCenter.default.removeObserver)
        placementObservers = []
        hiddenCandidate = nil
        pendingRechecks = 0
        lastPlacement = .pending
        guard let window = item.button?.window else { return }
        let names = [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification]
        placementObservers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.schedulePlacementCheck() }
            }
        }
        schedulePlacementCheck()
    }

    private func schedulePlacementCheck() {
        placementCheck?.cancel()
        placementCheck = nil
        placementGeneration += 1
        placementCheckDeferred = screensHidden
        guard !screensHidden else { return }
        let generation = placementGeneration
        let work = DispatchWorkItem { [weak self] in
            // 那颗按钮停稳之后才读:窗口刚挪时读到的还是它挪之前的位置。
            self?.readMenuBarAgent { [weak self] in
                guard let self, self.placementGeneration == generation else { return }
                self.checkPlacement()
            }
        }
        placementCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.placementSettleSecs, execute: work)
    }

    /// 在后台读一次「显示隐藏菜单栏项目」按钮和实时活动胶囊在哪,写回之后接着 `then`(读不了时当场接着)。
    private func readMenuBarAgent(then: @escaping @MainActor () -> Void) {
        guard !Self.usesLegacyPositionDefaults, AccessibilityAccess.allows("com.apple.MenuBarAgent"),
              let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first?.processIdentifier
        else {
            overflowButtonFrame = nil
            agentLiveActivities = nil
            then()
            return
        }
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let read = Self.menuBarAgentItems(pid: pid)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // 辅助功能的坐标原点在主屏左上角、y 向下。
                    func flipped(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: primaryMaxY - r.maxY, width: r.width, height: r.height) }
                    self?.overflowButtonFrame = read?.button.map(flipped)
                    self?.agentLiveActivities = read?.liveActivities.map(flipped)
                    then()
                }
            }
        }
    }

    /// MenuBarAgent 状态栏那一串里唯一的按钮就是「显示隐藏菜单栏项目」,没有被藏的项时它不在;子角色 `AXLiveActivity` 的是
    /// 实时活动胶囊,别的是分组。读不到那一串时 nil。
    nonisolated private static func menuBarAgentItems(pid: pid_t) -> (button: CGRect?, liveActivities: [CGRect])? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXExtrasMenuBarAttribute as CFString, &bar) == .success,
              let bar, CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        let barElement = bar as! AXUIElement
        AXUIElementSetMessagingTimeout(barElement, 0.1)
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(barElement, kAXChildrenAttribute as CFString, &children) == .success,
              let items = children as? [AXUIElement] else { return nil }
        var button: CGRect?
        var liveActivities: [CGRect] = []
        for item in items {
            AXUIElementSetMessagingTimeout(item, 0.1)
            var role: CFTypeRef?
            var subrole: CFTypeRef?
            var position: CFTypeRef?
            var size: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, kAXRoleAttribute as CFString, &role) == .success else { continue }
            let isButton = button == nil && role as? String == kAXButtonRole as String
            let isLiveActivity = AXUIElementCopyAttributeValue(item, kAXSubroleAttribute as CFString, &subrole) == .success
                && subrole as? String == "AXLiveActivity"
            guard isButton || isLiveActivity,
                  AXUIElementCopyAttributeValue(item, kAXPositionAttribute as CFString, &position) == .success,
                  AXUIElementCopyAttributeValue(item, kAXSizeAttribute as CFString, &size) == .success,
                  let position, let size,
                  CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { continue }
            var point = CGPoint.zero
            var extent = CGSize.zero
            guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
                  AXValueGetValue(size as! AXValue, .cgSize, &extent) else { continue }
            let frame = CGRect(origin: point, size: extent)
            if isLiveActivity { liveActivities.append(frame) } else { button = frame }
        }
        return (button, liveActivities)
    }

    private static func fitScreens() -> [MenuBarStatusItemFit.Screen] {
        NSScreen.screens.map { MenuBarStatusItemFit.Screen(frame: $0.frame, notch: MenuBarCenterLyrics.notchRange(of: $0)) }
    }

    /// 按钮窗口停稳之后判一次在不在菜单栏上。歌词那一格被藏掉、再等一个稳定窗 frame 没变,就退一步(`withdrawHiddenSlot`)。
    private func checkPlacement() {
        placementCheck = nil
        guard let item = statusItem, let window = item.button?.window else { return }
        placementChecks += 1
        let frame = judgedFrame(window.frame)
        let screens = Self.fitScreens()
        let placement = MenuBarStatusItemFit.placement(window: frame, length: item.length, screens: screens,
                                                       overflowButton: overflowButtonFrame,
                                                       expandsLeftOfNotch: !Self.usesLegacyPositionDefaults)
        if placement != lastPlacement {
            let frameText = "\(frame.minX),\(frame.minY),\(frame.width),\(frame.height)"
            logger.notice("status item placement \(placement.rawValue, privacy: .public): \(self.displayClass, privacy: .public)(\(item.length, privacy: .public)) window=\(frameText, privacy: .public)")
        }
        lastPlacement = placement
        switch placement {
        case .pending:
            hiddenCandidate = nil
            guard pendingRechecks < Self.maxPendingRechecks else { return }
            pendingRechecks += 1
            schedulePlacementCheck()
        case .onMenuBar:
            hiddenCandidate = nil
            withdrawHeld = false
            let content = MenuBarStatusItemFit.contentRect(window: frame, length: item.length)
            lastPlacedContent = content
            // 放宽后的那一格已经排上、比放宽前长,就算放宽成了;之后再被藏掉照常收窄。
            if let widen = lastWiden, item.length > (widen.iconOnly ? iconSlotLength : widen.cap ?? .infinity) {
                lastWiden = nil
                fitHalved = false
            }
            updateNeighborWatch()
            widenIfRoom(content: content)
        case .offScreen, .underNotch, .overflowed:
            // 那颗按钮展开着、又没记过摆好的位置,估不出放多长:等收回去窗口挪了再判。
            if lastPlacedContent == nil,
               MenuBarStatusItemFit.isLeftOfNotch(MenuBarStatusItemFit.contentRect(window: frame, length: item.length), screens: screens) {
                hiddenCandidate = nil
                break
            }
            guard hiddenCandidate == frame else {
                hiddenCandidate = frame
                neighborScanMark = MenuBarOccupancy.shared.completedScans
                neighborWaits = 0
                updateNeighborWatch()
                MenuBarOccupancy.shared.rescanSoon()
                schedulePlacementCheck()
                return
            }
            // 别家的项要按藏掉之后的样子数(哪几家收进了那颗按钮):还没读回来就再等一个稳定窗。
            if lyricsWanted, !MenuBarOccupancy.shared.hasReadings(since: neighborScanMark), neighborWaits < Self.maxNeighborWaits {
                neighborWaits += 1
                schedulePlacementCheck()
                return
            }
            hiddenCandidate = nil
            let content = MenuBarStatusItemFit.hiddenContent(MenuBarStatusItemFit.contentRect(window: frame, length: item.length),
                                                             lastPlaced: lastPlacedContent, screens: screens)
            if revertWiden(length: item.length, hiddenContent: content) { return }
            withdrawHiddenSlot(length: item.length, hiddenContent: content)
        }
        updateNeighborWatch()
    }

    /// 报「图标旁」此刻要不要读别家的状态栏项(`MenuBarOccupancyReads.neighbors`)。重新开始读时补一次判定,放不放宽等读完再定。
    private func updateNeighborWatch() {
        let adjusted = fitCap != nil || fitIconOnly
        let need = MenuBarOccupancyReads.neighbors(
            lyricsWanted: lyricsWanted, adjusted: adjusted, judging: hiddenCandidate != nil,
            screensHidden: screensHidden, isPlaying: PlaybackCoordinator.shared.isPlayingSmoothed,
            hasUnnotchedScreen: Self.fitScreens().contains { $0.notch == nil })
        let resumed = neighborNeed == nil && need != nil
        neighborNeed = need
        if resumed { neighborResumeMark = MenuBarOccupancy.shared.completedScans }
        MenuBarOccupancy.shared.setNeed(need, client: Self.neighborClient)
        if resumed, adjusted { schedulePlacementCheck() }
    }

    /// 报「菜单栏正中」此刻要不要读两侧(`MenuBarOccupancyReads.center`)。
    private func updateCenterWatch() {
        MenuBarOccupancy.shared.setNeed(
            MenuBarOccupancyReads.center(wanted: centerWanted, screensHidden: screensHidden,
                                         isPlaying: PlaybackCoordinator.shared.isPlayingSmoothed),
            client: Self.centerClient)
    }

    /// 锁屏、熄屏时两侧都不读、判定往后放;判到一半的藏没藏作废,看得见之后从头连判两次。
    private func screensHiddenChanged(_ hidden: Bool) {
        screensHidden = hidden
        if hidden {
            hiddenCandidate = nil
            if placementCheck != nil { schedulePlacementCheck() }
        }
        updateCenterWatch()
        updateNeighborWatch()
        if !hidden, placementCheckDeferred { schedulePlacementCheck() }
    }

    /// 别家的项读数变了(有项退出、变窄、被收起):收窄过或只留图标时按此刻的读数再判一次,地方够就放宽。
    private func recheckFitForNeighbors() {
        guard neighborNeed != nil, fitCap != nil || fitIconOnly else { return }
        schedulePlacementCheck()
    }

    /// 整格最长多长:「最大宽度」排满(加上歌词旁图标和余量),调试撑宽时取大的。
    private var fullSlotLength: CGFloat {
        max(MenuBarMarqueeRenderer.lyricsMaxWidth(AppSettings.shared) + reservedSlotWidth, debugMinSlotLength)
    }

    /// 歌词那一格里歌词以外的部分:歌词旁图标和余量。
    private var reservedSlotWidth: CGFloat {
        MenuBarProgressIcon.reservedWidth(for: lyricsIconBadge()) + Self.lyricsSlotPadding
    }

    /// 估还能放多长:`content` 是此刻(或上一次)内容那一段,扣掉左边要让给别家的 `neighbors`;
    /// `debug/menubar-slot?room=` 设过时用它。
    private func fittingLength(content: CGRect, screens: [MenuBarStatusItemFit.Screen], neighbors: CGFloat) -> CGFloat? {
        if let debugAssumedRoom { return debugAssumedRoom }
        let menusMaxX = MenuBarOccupancy.shared.frontMenuFrames.isEmpty ? nil
            : MenuBarCenterLayout.menusMaxX(menuFrames: MenuBarOccupancy.shared.frontMenuFrames,
                                            screenFrames: screens.map(\.frame),
                                            target: NSScreen.screens.first?.frame ?? .zero)
        return MenuBarStatusItemFit.fittingLength(content: content, screens: screens, menusMaxX: menusMaxX,
                                                  reservesOverflowButton: !Self.usesLegacyPositionDefaults,
                                                  neighbors: neighbors)
    }

    /// 内容摆在 `content` 时左边要让给别家多宽(`MenuBarStatusItemFit.neighbors`):按 `MenuBarOccupancy` 此刻的读数
    /// 和那颗按钮;看到按钮时把按钮右边那几家记进 `keptNeighbors`。实时活动胶囊另算,总是扣。见 06 章决策 119、136。
    private func neighborWidth(content: CGRect, screens: [MenuBarStatusItemFit.Screen]) -> CGFloat {
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        let own = getpid()
        var items: [Int32: [CGRect]] = [:]
        // 辅助功能的坐标原点在主屏左上角、y 向下,换成 AppKit 全局坐标。
        func flipped(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: primaryMaxY - r.maxY, width: r.width, height: r.height) }
        let pills = MenuBarOccupancy.shared.liveActivityFrames
        for (pid, frames) in MenuBarOccupancy.shared.statusItemFrames where pid != own {
            items[pid] = frames.filter { !pills.contains($0) }.map(flipped)
        }
        let screen = MenuBarStatusItemFit.screen(of: content, in: screens)?.frame
        let remembered = keptNeighbors.flatMap { $0.screen == screen ? $0.owners : nil }
        let result = MenuBarStatusItemFit.neighbors(itemsByOwner: items, content: content, screens: screens,
                                                    overflowButton: overflowButtonFrame, remembered: remembered)
        if let kept = result.kept, let screen { keptNeighbors = (kept, screen) }
        lastLiveActivityWidth = MenuBarStatusItemFit.liveActivityWidth(agentLiveActivities ?? pills.map(flipped), content: content,
                                                                       screens: screens)
        let width = result.width + lastLiveActivityWidth
        lastNeighborWidth = width
        return width
    }

    /// 在这块屏上排 `length` 放不下,记进 `widenBlock`;同一块屏上已有记录就累加,到了能再试的时刻补一次判定。
    /// `owners` 是这一次放宽之前就在的那几家,此刻读得到的一并记下;`rightEdge` 是内容那一段排到的右缘。
    private func recordFitFailure(length: CGFloat, owners: Set<pid_t> = [], rightEdge: CGFloat, screen: CGRect) {
        let next = MenuBarStatusItemFit.WidenFailure(length: length, liveActivities: lastLiveActivityWidth,
                                                     owners: owners.union(neighborOwners), rightEdge: rightEdge, at: Date())
        let failure = widenBlock.flatMap { $0.screen == screen ? $0.failure.adding(next) : nil } ?? next
        clearFitFailure()
        widenBlock = (failure, screen)
        let wait = failure.wait(attempt: length, liveActivities: lastLiveActivityWidth, rightEdge: rightEdge, at: Date())
        scheduleWidenRetry(after: MenuBarStatusItemFit.retryWait(base: wait, liveActivities: lastLiveActivityWidth, failures: failure.failures))
    }

    /// `secs` 之后补一次判定,同一时刻只排一个。到点时在暂停、锁屏,由 `widenIfRoom`、`schedulePlacementCheck` 自己挡住。
    private func scheduleWidenRetry(after secs: TimeInterval) {
        widenRetry?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.widenRetry = nil
            self?.schedulePlacementCheck()
        }
        widenRetry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + secs + 0.1, execute: work)
    }

    private func clearFitFailure() {
        widenBlock = nil
        widenRetry?.cancel()
        widenRetry = nil
        liveActivityChecks = 0
    }

    /// 此刻读得到有状态栏图标的别家。
    private var neighborOwners: Set<pid_t> { Set(MenuBarOccupancy.shared.statusItemFrames.keys).subtracting([getpid()]) }

    /// 这个进程退出了没有。
    private static func hasExited(_ pid: pid_t) -> Bool { kill(pid, 0) == -1 && errno == ESRCH }

    /// 收窄过或只留图标时,停稳在菜单栏上就按此刻的位置重估:别的项让出地方、换到宽的那块屏上,就放宽或撤掉上限。见 06 章决策 117。
    /// 没在读别家(暂停)、或重新开始读之后还没读完一轮时先不放宽,读完由 `recheckFitForNeighbors` 再判。
    private func widenIfRoom(content: CGRect) {
        guard neighborNeed != nil, fitCap != nil || fitIconOnly,
              MenuBarOccupancy.shared.hasReadings(since: neighborResumeMark) else { return }
        let screens = Self.fitScreens()
        guard let screen = MenuBarStatusItemFit.screen(of: content, in: screens)?.frame else { return }
        let neighbors = neighborWidth(content: content, screens: screens)
        let room = fittingLength(content: content, screens: screens, neighbors: neighbors)
        let full = fullSlotLength
        let minimum = MenuBarStatusItemFit.minimumLyricsWidth + reservedSlotWidth
        guard let widening = MenuBarStatusItemFit.widening(room: room, cap: fitCap, iconOnly: fitIconOnly, fullLength: full,
                                                           minimumLength: minimum), let room else {
            if widenRetry == nil, MenuBarStatusItemFit.waitsForLiveActivities(
                lastLiveActivityWidth, room: room, cap: fitCap, iconOnly: fitIconOnly, fullLength: full, minimumLength: minimum) {
                liveActivityChecks += 1
                scheduleWidenRetry(after: MenuBarStatusItemFit.roomBackoff(failures: liveActivityChecks))
            }
            return
        }
        liveActivityChecks = 0
        let length = MenuBarStatusItemFit.attemptLength(widening, fullLength: full)
        if let block = widenBlock, block.screen == screen {
            if block.failure.isStale(exited: Self.hasExited) {
                clearFitFailure()
            } else {
                let wait = block.failure.wait(attempt: length, liveActivities: lastLiveActivityWidth, rightEdge: content.maxX, at: Date())
                guard wait <= 0 else {
                    return scheduleWidenRetry(after: MenuBarStatusItemFit.retryWait(
                        base: wait, liveActivities: lastLiveActivityWidth, failures: block.failure.failures))
                }
            }
        }
        lastWiden = (fitCap, fitIconOnly, length, room, neighbors, neighborOwners, content.maxX, screen)
        switch widening {
        case .uncap:
            logger.notice("status item room \(room, privacy: .public) (neighbors \(neighbors, privacy: .public)) at \(content.maxX, privacy: .public), lyrics back uncapped")
            fitCap = nil
            fitHalved = false
        case .cap(let cap):
            logger.notice("status item room \(room, privacy: .public) (neighbors \(neighbors, privacy: .public)) at \(content.maxX, privacy: .public), widening to \(cap, privacy: .public)")
            fitCap = cap
        }
        fitIconOnly = false
        refresh()
    }

    /// 放宽之后又被藏掉:退回放宽前的上限 / 只留图标。藏在放宽时那块屏上(或看不出在哪块屏)就记进 `widenBlock`:
    /// 多久之后再试由 `MenuBarStatusItemFit.WidenFailure.wait` 定。退回了返回 true。
    /// 这一刻顺带按藏掉时的读数数一遍别家(`neighborWidth`),记下按钮右边那几家,下一次估长扣掉它们。
    /// 排的 `length` 没超过放宽前的上限(这一句短)时不是放宽惹的,退回去一点没变窄:不退,交给收窄那一步。
    private func revertWiden(length: CGFloat, hiddenContent: CGRect) -> Bool {
        guard let widen = lastWiden else { return false }
        lastWiden = nil
        guard length > (widen.iconOnly ? iconSlotLength : widen.cap ?? .infinity) else { return false }
        let screens = Self.fitScreens()
        let hiddenOn = MenuBarStatusItemFit.screen(of: hiddenContent, in: screens)?.frame
        if hiddenOn != nil { _ = neighborWidth(content: hiddenContent, screens: screens) }
        if hiddenOn == nil || hiddenOn == widen.screen {
            recordFitFailure(length: min(length, widen.length), owners: widen.owners, rightEdge: widen.rightEdge, screen: widen.screen)
            let failures = widenBlock?.failure.failures ?? 0
            logger.notice("status item hidden after widening to \(widen.length, privacy: .public) at \(length, privacy: .public) (room \(widen.room, privacy: .public), neighbors \(widen.neighbors, privacy: .public), now \(self.lastNeighborWidth ?? -1, privacy: .public)), failures \(failures, privacy: .public)")
        } else {
            logger.notice("status item hidden on another screen after widening, back to the previous fit")
        }
        fitCap = widen.cap
        fitIconOnly = widen.iconOnly
        refresh()
        return true
    }

    /// 歌词那一格被系统藏掉:按此刻的位置估出还能放多宽(窗口还在菜单栏那一行上时它的右缘就是排到的位置;被挪出屏外时
    /// 用上一次在菜单栏上的位置),收窄一次;收窄过、估不出或不够放最窄的歌词格,就只留图标。只留图标时图标也判成藏掉,
    /// 就把歌词放回去、先不再收(`withdrawHeld`)。见 06 章决策 118。
    private func withdrawHiddenSlot(length: CGFloat, hiddenContent: CGRect) {
        if fitIconOnly, lyricsWanted {
            logger.notice("status item hidden as icon only too, lyrics back, holding off until it is seen on the menu bar")
            withdrawHeld = true
            fitCap = nil
            fitIconOnly = false
            refresh()
            return
        }
        guard displayClass == "text" || displayClass == "fixed", !fitIconOnly, !withdrawHeld else { return }
        let screens = Self.fitScreens()
        let at = MenuBarStatusItemFit.screen(of: hiddenContent, in: screens) != nil ? hiddenContent : lastPlacedContent
        let neighbors = at.map { neighborWidth(content: $0, screens: screens) } ?? 0
        let room = at.flatMap { fittingLength(content: $0, screens: screens, neighbors: neighbors) }
        let narrowed = fitCap != nil
        switch MenuBarStatusItemFit.fallback(hiddenLength: length, fittingLength: room, narrowedBefore: narrowed,
                                             halvedBefore: fitHalved,
                                             minimumLength: MenuBarStatusItemFit.minimumLyricsWidth + reservedSlotWidth) {
        case .narrow(let cap):
            logger.notice("status item hidden at \(length, privacy: .public) (room \(room ?? -1, privacy: .public), neighbors \(neighbors, privacy: .public)), narrowing to \(cap, privacy: .public)")
            if cap != room { fitHalved = true }
            fitCap = cap
        case .iconOnly:
            logger.notice("status item hidden at \(length, privacy: .public) (room \(room ?? -1, privacy: .public), neighbors \(neighbors, privacy: .public)), icon only")
            fitIconOnly = true
        }
        // 估长也说放不下、或收窄后的那一格又放不下,算这个长度失败一次:之后不马上按差不多的长度放宽回去。
        // 头一次藏掉而估长说放得下的不记:多半是刚启动时系统还没排好。
        if narrowed || (room ?? .infinity) < length, let at, let screen = MenuBarStatusItemFit.screen(of: at, in: screens)?.frame {
            recordFitFailure(length: length, rightEdge: at.maxX, screen: screen)
        }
        refresh()
    }

    /// 要把歌词那一格排成 `length`、比此刻摆着的长、又没收窄过:估出来放不下就先把上限收到估长(`MenuBarStatusItemFit.capAhead`),
    /// 返回 true 时调用方按新上限重排。只扣胶囊:别家的项没在读,手上的读数可能是旧的。调试撑宽是为了造放不下,不先收。见 06 章决策 137。
    private func capAhead(of length: CGFloat) -> Bool {
        guard fitCap == nil, !fitIconOnly, !withdrawHeld, debugMinSlotLength == 0, lastPlacement == .onMenuBar,
              let item = statusItem, length > item.length, let window = item.button?.window else { return false }
        let screens = Self.fitScreens()
        let content = MenuBarStatusItemFit.contentRect(window: judgedFrame(window.frame), length: item.length)
        let pills = MenuBarStatusItemFit.liveActivityWidth(agentLiveActivities ?? [], content: content, screens: screens)
        let room = fittingLength(content: content, screens: screens, neighbors: pills)
        guard let cap = MenuBarStatusItemFit.capAhead(length: length, room: room, content: content, overflowButton: overflowButtonFrame,
                                                      screens: screens,
                                                      minimumLength: MenuBarStatusItemFit.minimumLyricsWidth + reservedSlotWidth)
        else { return false }
        logger.notice("status item would not fit at \(length, privacy: .public) (live activities \(pills, privacy: .public)), capped to \(cap, privacy: .public) before building")
        fitCap = cap
        return true
    }

    /// 宽度模式、「最大宽度」变了:菜单栏能放多长跟这两个设置无关,收窄的上限和放不下的记录都留着,只重算格宽。
    /// 别在这里 `resetSlotFit`:那一格会先按整格排、被系统藏掉几秒再收回来。见 06 章决策 137。
    private func widthSettingChanged() {
        if fitCap != nil || fitIconOnly { schedulePlacementCheck() }
        readMenuBarAgent { [weak self] in self?.scheduleRefresh() }
    }

    /// 屏幕参数、歌词位置变了:放不放得下要重新试,收窄和只留图标都撤掉。
    private func resetSlotFit() {
        lastWiden = nil
        clearFitFailure()
        withdrawHeld = false
        keptNeighbors = nil
        fitHalved = false
        defer { updateNeighborWatch() }
        guard fitCap != nil || fitIconOnly else { return }
        logger.notice("status item fit reset")
        fitCap = nil
        fitIconOnly = false
    }

    /// `debug/menubar-slot`:歌词那一格至少多长、当作还能放多长、判位置时窗口当作高出多少、往上挪多少(都只在内存里,
    /// 0 = 撤掉),`reset` 撤掉收窄和只留图标。
    func debugSlot(minWidth: Double?, room: Double?, reset: Bool, taller: Double? = nil, raise: Double? = nil) {
        if let minWidth { debugMinSlotLength = CGFloat(max(0, minWidth)) }
        if let room { debugAssumedRoom = room > 0 ? CGFloat(room) : nil }
        if let taller { debugTaller = CGFloat(max(0, taller)) }
        if let raise { debugRaise = CGFloat(max(0, raise)) }
        if reset { resetSlotFit() }
        scheduleRefresh()
        // 只留图标时图标槽不重建,调试值变了补一次判定。
        schedulePlacementCheck()
    }

    /// `debug/state` 里状态栏那一格:长度、窗口、在不在菜单栏上、收窄和只留图标。
    var statusItemDebugState: [String: Any] {
        func rect(_ r: CGRect) -> [CGFloat] { [r.minX, r.minY, r.width, r.height] }
        var out: [String: Any] = [
            "class": displayClass,
            "placement": lastPlacement.rawValue,
            "checks": placementChecks,
            "fitCap": fitCap.map { $0 as Any } ?? NSNull(),
            "iconOnly": fitIconOnly,
            "withdrawHeld": withdrawHeld,
            "debugMinWidth": debugMinSlotLength,
            "debugRoom": debugAssumedRoom.map { $0 as Any } ?? NSNull(),
            "debugTaller": debugTaller,
            "debugRaise": debugRaise,
            "lastPlacedContent": lastPlacedContent.map { rect($0) as Any } ?? NSNull(),
            "lastWidenRoom": lastWiden.map { $0.room as Any } ?? NSNull(),
            "widenBlock": widenBlock.map { block in
                ["length": block.failure.length, "liveActivities": block.failure.liveActivities, "failures": block.failure.failures,
                 "owners": block.failure.owners.count, "rightEdge": block.failure.rightEdge, "age": Date().timeIntervalSince(block.failure.at), "retryPending": widenRetry != nil] as Any
            } ?? NSNull(),
            "liveActivityWidth": lastLiveActivityWidth,
            "neighbors": lastNeighborWidth.map { $0 as Any } ?? NSNull(),
            "keptNeighborApps": keptNeighbors.map { $0.owners.count as Any } ?? NSNull(),
            "overflowButton": overflowButtonFrame.map { rect($0) as Any } ?? NSNull(),
            "accessibilityTrusted": AccessibilitySkipPress.isTrusted,
            "autosaveName": Self.currentAutosaveName,
            "buttonText": buttonTextKind.map { $0 as Any } ?? NSNull(),
            "highlighted": buttonHighlighted,
        ]
        if let item = statusItem {
            out["length"] = item.length
            out["isVisible"] = item.isVisible
            if let frame = item.button?.window?.frame {
                out["windowFrame"] = rect(frame)
                out["placementNow"] = MenuBarStatusItemFit.placement(window: judgedFrame(frame), length: item.length,
                                                                     screens: Self.fitScreens(),
                                                                     overflowButton: overflowButtonFrame,
                                                                     expandsLeftOfNotch: !Self.usesLegacyPositionDefaults).rawValue
            }
        }
        return out
    }

    /// `debug/state` 里「菜单栏正中」那一段:用没用上、窗口在哪、两侧读到哪。
    var centerDebugState: [String: Any] {
        var out: [String: Any] = [
            "placement": AppSettings.shared.menuBarLyricsPlacement.rawValue,
            "showing": centerLyrics.isShowing,
            "ignoresNotch": MenuBarCenterLyrics.ignoresNotchForDebug,
            "statusItemClass": displayClass,
            // 这一格此刻按哪一档副行排(`.off` = 单行)、副行的字、主行字号。
            "rowKind": rowState.kind.rawValue,
            "rowSecondaryText": rowState.secondaryText.map { $0 as Any } ?? NSNull(),
            "rowMainFontSize": rowState.mainFont.pointSize,
        ]
        out["screenSetting"] = AppSettings.shared.menuBarCenterScreen
        out["targetScreens"] = MenuBarCenterLyrics.targetScreens().map { ScreenIdentity.id(of: $0) ?? "" }
        out["slots"] = centerLyrics.debugSlots
        out["hovered"] = centerLyrics.isHovered
        out["hoverEngaged"] = centerLyrics.hoverEngaged
        out["panelAnchoredHere"] = centerLyrics.windows.contains { panelController.isAnchored(to: $0.contentView) }
        return out
    }

    /// 往后 `MenuBarSlotPolicy.lookaheadSecs` 秒里开始的句子,最宽那句要的歌词格宽(不含图标与边距);不往后看时 nil。
    /// 只在显示原文、没开按宽度断句、「显示内容」是歌词时看:`allLines` 是没断开的原句,断开或换成译文后量出来的
    /// 跟菜单栏真显示的对不上。每句按它显示时的排法量(双排主行 10pt、译文 / 罗马音副行撑宽,同 `refresh`)。
    private func lookaheadPeakWidth(secondaryKind: LyricSecondaryLine, maxWidth: CGFloat) -> CGFloat? {
        let settings = AppSettings.shared
        let coordinator = PlaybackCoordinator.shared
        guard settings.menuBarLyricTextMode == .original, !settings.menuBarLyricsContent.showsSongTitle,
              !settings.splitLongLyricLines, !settings.mergeShortLyricLines, coordinator.hasLyricsContent
        else { return nil }
        let lines = coordinator.allLines
        let twoRows = secondaryKind.showsSecondaryRow
        return MenuBarSlotPolicy.lookaheadPeakWidth(
            startsMs: lines.map(\.timeMs), nowMs: coordinator.lyricsTimelineMs(),
            songRowWidth: coordinator.menuBarSongRowWidth, maxWidth: maxWidth
        ) { i in
            let line = lines[i].line
            guard let text = line.plainText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            let mainW = MenuBarMarqueeRenderer.width(of: text, font: MenuBarMarqueeRenderer.mainFont(for: text, twoRows: twoRows))
            let secondaryW = (twoRows && secondaryKind.isPerLineText
                ? secondaryKind.secondaryText(currentLine: line, nextLineText: nil) : nil).map {
                MenuBarMarqueeRenderer.width(of: $0, font: MenuBarMarqueeRenderer.doubleRowSecondaryFont,
                                             translation: secondaryKind == .translation)
            } ?? 0
            return MenuBarSlotPolicy.naturalWidth(
                mainWidth: mainW, secondaryWidth: secondaryW, twoRows: twoRows,
                secondaryKind: secondaryKind, maxWidth: maxWidth)
        }
    }

    /// 占位态时,**即将到来的那一句**需要多宽(非占位态恒 0)。
    ///
    /// 占位文字(「♪ 歌名」或间奏那三点)的宽度跟即将到来的歌词毫无关系,所以从占位切到歌词时
    /// 槽宽必然要改一次。改在歌词出现之后,那一句就先按占位槽画一版、槽宽跟上再画一版,同一句变两次;
    /// 所以改在之前:占位期间就把槽撑到位,歌词一出现几何已经对了,只渲染一次。
    /// 这是 `MenuBarSlotPolicy` 那条不变式管不到的一半:它只在两个**歌词槽**之间生效,
    /// 图标与占位与歌词这几跳不受它管。
    ///
    /// 代价:占位期间这一项比它自己需要的宽,「♪ 歌名」画在一个按下一句尺寸开出来的槽里;
    /// 换来的是邻居少挪一次(icon → 宽槽,而不是 icon → 窄槽 → 宽槽)和歌词只渲染一次。
    /// 要回退,把这个函数恒返回 0 即可,其余代码不用动(06 章「宽度模式与占位」)。
    ///
    /// 上限仍是「最大宽度」(在 `MenuBarSlotPolicy.slotWidth` 里夹):下一句超出上限时
    /// 槽就等于最大宽度,而那一句到时候会是 `.fixed`(槽宽也是最大宽度)—— 两边算出同一个数,
    /// 配合"长度相同不重建"那条,连形态翻转那次重建都省掉了。
    ///
    /// 首句之前也拿得到:`LyricsSyncEngine.tickQuery` 里 `next = nextAt(idx + 1)`,而首句之前
    /// 活动下标是 -1,所以下一句就是第一句。歌词还没解析出来时它是 nil,此时返回 0、
    /// 按占位文字自己的宽度走(等解析完成,槽会在占位期间加宽一次,那一次看不到文字变化)。
    private func upcomingLineSlotWidth(isPlaceholder: Bool) -> CGFloat {
        // 下一句只拿得到原文,主行换成译文 / 接着译文时量不准,不预撑。
        guard isPlaceholder, AppSettings.shared.menuBarLyricTextMode == .original,
              let next = PlaybackCoordinator.shared.menuBarLyrics.nextText?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !next.isEmpty
        else { return 0 }
        // 按这一刻的排法量:双排时主行是 10pt,按单行的 13pt 量会把槽撑大,歌词一来又缩回去,多一次重建。
        return MenuBarMarqueeRenderer.width(
            of: next, font: MenuBarMarqueeRenderer.mainFont(for: next, twoRows: rowState.twoRows))
    }

    /// 快捷键回声(灵动岛、悬浮歌词都没开时,见 `GlobalHotkeys.flashHint`):歌词槽此刻在显示歌词时,按此刻的槽宽单行画
    /// 这一行,`seconds` 秒后 refresh 换回歌词。不改槽宽:为一条一秒多的提示重建状态项不值,还会占掉重建配额(见 `present`
    /// 头注)。槽此刻是图标(没在显示歌词)、悬停三键接管着时不画(14 章决策 60)。
    func flashHint(_ text: String, seconds: TimeInterval) {
        // 「菜单栏正中」正显示着歌词时回声画在那里(状态栏那一格此刻只有图标)。
        if centerLyrics.isShowing, case let screens = MenuBarCenterLyrics.targetScreens(), !screens.isEmpty {
            guard !centerLyrics.hoverEngaged else { return }
            hintActive = true
            rowState = RowState(kind: .off, secondaryText: nil,
                                mainFont: MenuBarMarqueeRenderer.mainFont(for: text, twoRows: false))
            presentCenter(text: text, on: screens, dwell: nil, leadIn: 0, icon: nil, karaoke: false)
            scheduleHintEnd(after: seconds)
            return
        }
        guard started, !hoverControlsEngaged, displayClass == "text" || displayClass == "fixed",
              let item = statusItem, let button = item.button else { return }
        let icon = lyricsIconBadge()
        let usable = usableLyricsWidth(item, icon: icon)
        guard usable > 0 else { return }
        let font = MenuBarMarqueeRenderer.mainFont(for: text, twoRows: false)
        guard case .fixed(let lineText, let win, let pacing) = MenuBarMarqueeRenderer.presentation(
            for: text, windowWidth: usable, dwellSeconds: nil, leadInSeconds: 0, widthMode: .fixed, font: font)
        else { return }
        hintActive = true
        rowState = RowState(kind: .off, secondaryText: nil, mainFont: font)
        showFixedWidth(button, text: lineText, windowWidth: win, pacing: pacing, icon: icon)
        scheduleHintEnd(after: seconds)
    }

    private func scheduleHintEnd(after seconds: TimeInterval) {
        hintTask?.cancel()
        hintTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            self.hintActive = false
            self.refresh()
        }
    }

    /// 此刻这个歌词槽里文字能用的宽:当前槽宽扣掉内边距和图标那一块(`renderInterimLyrics`、`flashHint` 共用)。
    private func usableLyricsWidth(_ item: NSStatusItem, icon: MenuBarScrollingLabel.IconBadge?) -> CGFloat {
        item.length - Self.lyricsSlotPadding - MenuBarProgressIcon.reservedWidth(for: icon)
    }

    /// 几何变化被推迟期间的过渡渲染:把**最新**这句歌词按当前(还没变的)槽宽画出来,
    /// 让内容永远实时、只有槽宽在等静默窗。装得下→居中静止;装不下→在当前槽里滚。
    /// 只在当前已是歌词槽(text/fixed)时有意义 —— 当前是图标槽(38pt)时不硬塞:
    /// 20pt 的窗里滚歌词只会闪成一条缝,保持图标到重建(首句最多晚一个静默窗,只发生
    /// 在"收缩后 3s 内歌词又回来"的边缘场景)。
    private func renderInterimLyrics(_ button: NSStatusBarButton, text: String) {
        guard displayClass == "text" || displayClass == "fixed", let item = statusItem else { return }
        // 图标占的那一块要先扣掉:item.length 是**当前**(还没让改的)槽宽,歌词能用的只有
        // 剩下那截。扣错的方向是安全的那一侧 —— 用户刚打开这个开关时当前槽还没让出图标的
        // 位置,这里扣了之后歌词只是画窄一点点,总比画出格子外压到邻居头上强。
        let icon = lyricsIconBadge()
        let usable = usableLyricsWidth(item, icon: icon)
        guard usable > 0 else { return }
        // widthMode 固定传 .fixed:过渡期间槽宽就是钉死的(它正是"还没让改"的那个宽),
        // 按固定宽语义排版;等重建后 refresh 会按用户真实的模式/宽度重画。
        // 双排 / 单行的配速与提前量口径跟 refresh() 那段一致(currentLine 那套 vs compactLine 那套),
        // 字体也读同一份 rowState —— 过渡渲染画的是同一句。
        let coordinator = PlaybackCoordinator.shared
        let dwell: Double? = titleFallbackActive ? nil
            : (rowState.twoRows ? coordinator.menuBarLyrics.lineDwellSeconds : coordinator.menuBarLyrics.compactDwellSeconds)
        switch MenuBarMarqueeRenderer.presentation(
            for: text, windowWidth: usable,
            dwellSeconds: dwell,
            // 过渡渲染画的是同一句,提前量口径也必须同一份 —— 这里给 0 的话,几何推迟期间
            // (自适应模式下逐句都有,最多 3s)那一句又会在开唱前先滚起来。双排取正在唱的那一句,恒 0。
            leadInSeconds: rowState.twoRows ? 0 : coordinator.menuBarLyrics.compactLeadInSeconds,
            widthMode: .fixed, font: rowState.mainFont
        ) {
        case .text(let visible):
            showStaticText(button, visible: visible, full: text)
        case .fixed(let lineText, let win, let pacing):
            // 过渡渲染同样带上填色和图标 —— 自适应模式逐句都有一段几何推迟窗(最多 3s),
            // 不带的话每句开头 3 秒都没有染色/没有图标,槽宽落地那一刻才突然冒出来。
            showFixedWidth(button, text: lineText, windowWidth: win, pacing: pacing,
                           fillPath: karaokeFillPath(for: lineText),
                           followPath: followReadingPath(for: lineText), clockPaced: dwell != nil, icon: icon,
                           gapWindow: gapWindow(for: lineText), holdsStill: lyricHoldsStill)
        }
    }

    /// 没开菜单栏歌词 / 没在播放 / 还没解析出这一句:图标(槽位由 present 管,
    /// 这里只管内容)。静态图靠按钮自己居中,活体渲染靠 MenuBarLiveIconView.layout()
    /// 按 bounds 居中,两条路都天然适应槽宽。
    /// 「图标动画」开着且正在播放时走活体渲染:按钮里只放一张撑尺寸的透明占位图
    /// (footprint 跟静态款逐像素一致),真身画在 liveIconView 的图层上,动画全部
    /// 交给 Core Animation(见 MenuBarLiveIconView 头注)。其余情况就是一张静态图。
    private func showIcon(_ button: NSStatusBarButton) {
        var changed = scrollingLabel.clear()
        let settings = AppSettings.shared
        let style = settings.menuBarIconStyle
        let size = settings.menuBarIconSize
        let staticImage = MenuBarIconStyle.cachedImage(for: style, size: size)
        let image: NSImage
        // 「封面当图标」:有封面就贴封面(不做动画),没封面、广告期间照旧是所选款式。
        if let source = MenuBarIconArtwork.currentSource(),
           let cover = MenuBarIconArtwork.iconImage(source: source, style: style, size: size) {
            changed = liveIconView.clear() || changed
            image = cover
        } else if settings.menuBarIconAnimates, style.hasAnimation, PlaybackCoordinator.shared.isPlayingNow {
            image = spacerImage(width: staticImage.size.width,
                                height: staticImage.size.height)
            liveIconView.frame = button.bounds
            changed = liveIconView.present(style: style, size: size) || changed
        } else {
            changed = liveIconView.clear() || changed
            image = staticImage
        }
        showImageOnly(button, image: image, contentChanged: changed)
        if button.toolTip != nil { button.toolTip = nil }
        button.setAccessibilityLabel(L10n.t("Lyrimuse"))
    }

    /// 按钮只放一张图、不放字。图没换、叠在上面的图层内容也没变时一个属性都不碰:给 `button.image` 赋值(哪怕是同一张)
    /// 会让 AppKit 给每块屏的菜单栏各重拍一遍状态项快照,而换句、开唱时这里每次都会走到。`contentChanged` 为真时必须照赋:
    /// 图层内容变了 AppKit 不知道,其它屏的快照要靠这一下重拍。见 06 章决策 151。
    /// 摆法只能拿 `.noImage` 判:`NSStatusBarButton` 把设进去的 `.imageOnly` 读出来是 `.imageOverlaps`,跟 `.imageOnly` 比恒不等。
    private func showImageOnly(_ button: NSStatusBarButton, image: NSImage, contentChanged: Bool) {
        guard MenuBarSlotPolicy.redrawsButton(contentChanged: contentChanged, sameImage: button.image === image,
                                              imageOnly: button.imagePosition != .noImage,
                                              hasTitle: !button.title.isEmpty) else { return }
        button.image = image
        button.imagePosition = .imageOnly
        button.title = ""
        buttonTextKind = nil
        staticTextFace = nil
    }

    /// 按钮自己画的那几个字由哪些输入决定(见 `showStaticText`)。
    private struct StaticTextFace: Equatable {
        var visible: String
        var font: NSFont
        var colorHex: String
        var highlighted: Bool
        var language: String?
    }

    /// 按钮上正画着的那几个字;换成图片那一态时为 nil。
    private var staticTextFace: StaticTextFace?

    /// 按钮自己画文字(button.title):自适应模式下装得下、又用不着图层的句子(没有逐字染色、
    /// 没有进度图标、不是双排、歌词格正好等于文字宽),以及宽度被设成 0 或更小时的截断文字(滑杆下限 80pt,
    /// 正常 UI 到不了)。button.title 恒在按钮里居中、不认对齐,所以格子比文字宽的句子不走这里
    /// (见 `MenuBarSlotPolicy.adaptiveDrawsWithLayers`)。
    private func showStaticText(_ button: NSStatusBarButton, visible: String, full: String) {
        let labelCleared = scrollingLabel.clear()
        let iconCleared = liveIconView.clear()
        // tooltip 始终给完整这一行:"想看全文就悬停"这条出路在三种模式下都在。
        let spoken = spokenText(for: full)
        if button.toolTip != spoken { button.toolTip = spoken }
        button.setAccessibilityLabel(spoken)
        // 跟 `showImageOnly` 同一个道理:这几个字已经画着、画法也没变时不重赋。
        let face = StaticTextFace(visible: visible, font: MenuBarMarqueeRenderer.font(for: visible),
                                  colorHex: AppSettings.shared.menuBarLyricsTextColorHex, highlighted: buttonHighlighted,
                                  language: LyricTypesetting.language(for: visible))
        guard MenuBarSlotPolicy.redrawsButton(contentChanged: labelCleared || iconCleared || face != staticTextFace,
                                              sameImage: button.image == nil, imageOnly: button.imagePosition == .noImage,
                                              hasTitle: button.title.isEmpty) else { return }
        staticTextFace = face
        button.image = nil
        // imagePosition 是按钮上的**持久**属性,滚动那条路会把它设成 .imageOnly(那边挂一张
        // 透明占位图、文字画在图层上),这里显式改回来,让"这一模式只有文字"这件事写在代码里,
        // 而不是靠别处的残留值(image 为 nil 时 AppKit 其实会无视 .imageOnly 照样画 title)。
        button.imagePosition = .noImage
        // 自定义文字颜色走 attributedTitle(button.title 由 AppKit 按系统外观自动上色,
        // 塞不进自定义色);没自定义就设 title —— 它会顺带清掉之前可能设过的富文本,
        // 两种写法互相收拾干净,不靠遗留状态。
        // 字重随设置走,且按这段文字取(占位符 ♪ 恒默认字重,见 MenuBarMarqueeRenderer.font(for:));
        // attachButtonChrome 里那一次赋值只是出生值,这里每次显示都重设,换粗细才能立刻生效。
        button.font = MenuBarMarqueeRenderer.font(for: visible)
        let textHex = AppSettings.shared.menuBarLyricsTextColorHex
        // 右键菜单 / 面板开着(按钮反白)时交给 AppKit 画选中色,跟图层那条路「高亮优先」同一口径 ——
        // 富文本里写死的自定义色在蓝底上不会自己换。
        // 要标排字语言(`LyricTypesetting`)时也得走富文本:纯文字标题带不了语言,日文会画成中文字形。
        // 反白时仍交给 AppKit 画选中色,这一刻的字形不纠。
        let language = LyricTypesetting.language(for: visible)
        if buttonHighlighted || (textHex.isEmpty && language == nil) {
            button.title = visible
            buttonTextKind = "title"
        } else {
            buttonTextKind = "attributed"
            let color = textHex.isEmpty
                ? NSColor.labelColor
                : NSColor(Color(hexWithAlpha: textHex, fallback: Color(nsColor: .labelColor)))
            button.attributedTitle = NSAttributedString(string: visible, attributes: LyricTypesetting.attributes(
                [.font: MenuBarMarqueeRenderer.font(for: visible), .foregroundColor: color], for: visible))
        }
    }

    /// 悬停提示和读屏念的整段文字:双排时两行都给(副行同样是图层上的字,读屏读不到)。间奏那三点是记号串,
    /// 不念,换成副行;没有副行就给歌名。状态栏那一格和「菜单栏正中」共用。
    private func spokenText(for text: String) -> String {
        let main = text == MenuBarMarqueeRenderer.gapDotsToken ? nil : text
        let rows = [main, rowState.secondaryText].compactMap { $0 }.filter { !$0.isEmpty }
        return rows.isEmpty ? PlaybackCoordinator.shared.displayTitle : rows.joined(separator: "\n")
    }

    /// 暂停时保留的那句歌词不装墙钟循环(「♪ 歌名」兜底照旧)。
    private var lyricHoldsStill: Bool {
        !titleFallbackActive && !PlaybackCoordinator.shared.isPlayingNow
    }

    /// 图层那条路:这一格恒占 windowWidth,文字画在图层上。装得下就静止(pacing == nil),
    /// 装不下就交给 Core Animation 滚。
    ///
    /// 固定宽度模式下装得下的句子**也**走这里,不走 button.title:button.title 那条路的宽度跟着
    /// 文字走,长短句来回切时菜单栏项就会伸缩、把右边的图标顶得左右晃。
    private func showFixedWidth(_ button: NSStatusBarButton, text: String, windowWidth: CGFloat,
                                pacing: MenuBarMarquee.ScrollPacing?,
                                fillPath: [MenuBarMarquee.KaraokeFillPoint]? = nil,
                                followPath: [MenuBarMarquee.KaraokeFillPoint]? = nil,
                                clockPaced: Bool = false,
                                icon: MenuBarScrollingLabel.IconBadge? = nil,
                                gapWindow: MenuBarScrollingLabel.GapWindow? = nil,
                                holdsStill: Bool = false) {
        let iconCleared = liveIconView.clear()
        // 这张**全透明**的占位图是整个固定宽度方案的支点,不是残留:variableLength 的
        // 状态栏项按 button.image 的尺寸算自己该占多宽。给它一张宽度恒为 windowWidth 的
        // 空图,这一项的 footprint 就跟内容彻底脱钩了,而且不用去猜系统给状态栏按钮留了
        // 多少内边距(那是算不出来的,只能让 AppKit 自己算)。
        // 图本身没有任何像素,画上去什么都看不见,真正的文字在 scrollingLabel 那一层。
        // 图标占的那一块也算进占位图:这一项的可视内容是"图标 + 间距 + 歌词格"整块,
        // 占位图要跟它一样宽,才不会在按钮里画偏(槽宽那边加的是同一个数,见 refresh)。
        let spacer = spacerImage(
            width: windowWidth + MenuBarProgressIcon.reservedWidth(for: icon),
            height: MenuBarMarqueeRenderer.lineHeight)
        let spoken = spokenText(for: text)
        if button.toolTip != spoken { button.toolTip = spoken }
        // 图层上的文字读屏软件读不到,这里显式补上这一行歌词。
        button.setAccessibilityLabel(spoken)

        scrollingLabel.frame = button.bounds
        let lineChanged = scrollingLabel.present(
            text: text, windowWidth: windowWidth, pacing: pacing,
            fillPath: fillPath, followPath: followPath, clockPaced: clockPaced,
            lineIndex: rowState.lineIndex, icon: icon,
            secondaryText: rowState.secondaryText, secondaryKind: rowState.kind,
            inlineTranslationStart: rowState.inlineTranslationStart,
            gapWindow: gapWindow, holdsStill: holdsStill)
        showImageOnly(button, image: spacer, contentChanged: iconCleared || lineChanged)
        // 换句后立刻对一次表,填色 / 跟唱滚动 / 按时钟配速的滚动从此刻的真实播放位置起步,不等下一次锚点更新(~2s)。
        if fillPath != nil || followPath != nil || (clockPaced && pacing != nil) { syncKaraokeClock(force: true) }
        // 三点那一档没有 fillPath/followPath,上面那条对不到它;它同样要立刻起步,
        // 否则整段间奏都停在静止帧上,直到下一次锚点更新才开始呼吸。
        if gapWindow != nil { syncKaraokeClock(force: true) }
        // 进度图标同理:重排位图会把裁剪层的几何重设,不立刻对表的话它会停在 0 直到下一次
        // 锚点更新。force 是因为位置往往一点没变(换句而已),过不了漂移门。
        if icon != nil { syncProgressClock(force: true) }
    }

    /// 这一格画的是三点时,那段间奏的起止(给点亮进度用);其余一律 nil。
    ///
    /// 口径跟悬浮歌词/灵动岛同一个 `rawGapWindow`(**不设门槛**那一份):菜单栏同样没有
    /// "沿用上一行"的退路,占位一出现就得画点什么,套上 `GapRule` 的 5s/6s 门槛的话短前奏、
    /// 短句间静默全都拿不到窗口。拿不到时三颗点只呼吸、不推进点亮,不会开天窗。
    /// 单行时下一句会提前亮出来,点要在那一刻走完,终点同灵动岛按 `gapDotsWindow` 提前(05 章决策 48)。
    private func gapWindow(for text: String) -> MenuBarScrollingLabel.GapWindow? {
        let coordinator = PlaybackCoordinator.shared
        guard text == MenuBarMarqueeRenderer.gapDotsToken, let raw = coordinator.rawGapWindow else { return nil }
        let window = shownSecondaryLine.gapDotsWindow(
            raw, compactPlaceholder: coordinator.menuBarLyrics.compactPlaceholder)
        return MenuBarScrollingLabel.GapWindow(startMs: window.startMs, endMs: window.endMs)
    }

    private func spacerImage(width: CGFloat, height: CGFloat) -> NSImage {
        let size = NSSize(width: ceil(width), height: ceil(height))
        if let spacer, spacer.size == size { return spacer.image }
        // drawingHandler 里什么都不画,只 return true —— 得到的是一张有正确尺寸、
        // 但完全透明的图。
        let image = NSImage(size: size, flipped: false) { _ in true }
        image.isTemplate = true
        spacer = (size, image)
        return image
    }
}
