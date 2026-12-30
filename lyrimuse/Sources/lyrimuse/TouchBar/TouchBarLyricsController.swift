import AppKit
import Combine
import KeyboardShortcuts
import LyrimuseCore
import OSLog

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "touchbar")

/// 触控栏歌词(默认关,设置 › 歌词显示 › 触控栏)。
///
/// 开着时功能栏里常驻一枚图标(菜单栏图标当前选的那一款),轻点展开成整条触控栏:封面(按下去打开歌词窗口)、上一首 / 播放暂停 /
/// 下一首(旁边一颗设置键,打开设置里这一段)、这一句歌词,封面和三键各自摆在歌词哪一边听它们各自的「位置」(Core `TouchBarSlot.order`);广告期间封面那一格
/// 换成喇叭(`TouchBarLyricsCell.artworkTile`)。展开态是系统
/// 模态条,不管哪个 App 在前台都显示,左端的 ✕ 收回成图标;系统不给 ✕ 的时候 —— 开了「展开时隐藏功能栏」(展开条占满
/// 整条触控栏)、或者本 App 在前台 —— 左端换成 App 自己那颗样子相同的收起键(`TouchBarSlot.showsCollapseKey`)。
/// 1st generation 触控栏(左端是一颗虚拟 Esc 键)上,展开条会占掉系统的 Esc,左端那一格放回一颗自己的 esc 键
/// (`TouchBarEscapeKey`,见 17 章决策 36),收起键跟在它后面。
/// 在设置里打开开关的那一下直接展开,App 启动时只放图标。「行为」里的三个开关(默认都关)按播放状态自动展开 / 收起,
/// 怎么判在 Core `TouchBarAutoPresent`,这里只执行(`autoUpdate` / `performAuto`,见 17 章决策 45)。
/// 全局快捷键「展开/收起触控栏歌词」照此刻看不看得见来展开 / 收起,关着时先打开(`toggleFromHotkey`)。
/// 系统入口见 `TouchBarPrivateAPI`。这台 Mac 此刻没有触控栏时(`TouchBarAvailability`)开关开着也不启用,
/// 触控栏出现 / 消失时跟着启停。
///
/// 歌词那一格就是悬浮歌词的图层行 `OverlayLyricScrollView`:逐字填色、跟唱滚动、按显示时长配速、尾部渐隐都是它的,
/// 这里只喂规格和时钟。显示哪一档由 Core `TouchBarLyricsContent` 定,规格怎么拼在 `TouchBarLyricsCell`(设置页那块
/// 预览也用它)。开了「副行」时这一格里叠两行(主行在上、副行在下,落点见 `TouchBarLyricsStyle` 的两行那一节),
/// 关着时只有主行、在 30pt 里垂直居中。系统开了「减弱动态效果」时不滚动、不逐字填色(17 章决策 43)。触控栏看不见时(收着、没有触控栏的 Mac)只记状态,不画位图、不装动画,
/// 看得见了再补上。
///
/// 「⋯」键(最右端,默认显示)把整条换成「更多」那一页:播放进度、歌词校准、喜欢、随机 / 循环、音量(`TouchBarMorePageBar`);
/// 点返回、8 秒没有操作、收起、换歌时回到歌词那一页(17 章决策 47)。那一页除了返回没有别的项时(没在放歌,播放器又没有喜欢、
/// 随机、循环、音量),「⋯」键不放,正停在那一页就回到歌词(17 章决策 76)。
///
/// 设置(同一段里):卡拉OK效果、跟随封面、字号、显示封面 / 播放控制 / 「⋯」键(连同各自的位置)、对齐方式、副行、
/// 展开时隐藏功能栏、自动展开 / 收起、在指定 App 中收起,改了当场生效;自动展开 / 收起从下一次播放状态变化起算。
@MainActor
final class TouchBarLyricsController: NSObject, NSTouchBarDelegate {
    static let shared = TouchBarLyricsController()

    private enum Item {
        static let tray = NSTouchBarItem.Identifier("me.yudaotor.lyrimuse.touchbar.tray")
        static let collapse = NSTouchBarItem.Identifier("me.yudaotor.lyrimuse.touchbar.collapse")
        static let artwork = NSTouchBarItem.Identifier("me.yudaotor.lyrimuse.touchbar.artwork")
        static let controls = NSTouchBarItem.Identifier("me.yudaotor.lyrimuse.touchbar.controls")
        static let lyrics = NSTouchBarItem.Identifier("me.yudaotor.lyrimuse.touchbar.lyrics")
        static let more = NSTouchBarItem.Identifier("me.yudaotor.lyrimuse.touchbar.more")
        /// 1st generation 上放进左端 Esc 那一格的 esc 键(`escapeKeyReplacementItemIdentifier`),不在 `TouchBarSlot` 的排法里。
        static let escape = NSTouchBarItem.Identifier("me.yudaotor.lyrimuse.touchbar.escape")

        static func identifier(for slot: TouchBarSlot) -> NSTouchBarItem.Identifier {
            switch slot {
            case .collapse: return collapse
            case .artwork: return artwork
            case .controls: return controls
            case .lyrics: return lyrics
            case .more: return more
            }
        }
    }

    /// 展开态的排法:歌词那一页从左到右排哪几项,展开条占不占满整条(开了「展开时隐藏功能栏」、系统入口也在),左端 Esc 那一格
    /// 放不放自己的 esc 键(1st generation 触控栏、收得起来时),「隐藏收起键」生效没有(歌词那一页不放收起键,「更多」页照旧放)。
    private struct Layout: Equatable {
        var slots: [TouchBarSlot]
        var fullWidth: Bool
        var escapeKey: Bool
        var hidesCollapseKey = false

        /// 「更多」那一页左端放不放收起键:歌词那一页放着,或者只是被「隐藏收起键」藏了。
        var morePageCollapseKey: Bool { slots.contains(.collapse) || hidesCollapseKey }

        /// 这种排法下歌词那一格分到的宽(估算)。收起键(系统的 ✕ 或自己那一颗)算在 `TouchBarLyricsStyle.firstItemX` 里,不另进账,
        /// 藏了就不扣;esc 键那一格另算。
        var estimatedLyricsWidth: Double {
            TouchBarLyricsStyle.lyricsWidth(showsArtwork: slots.contains(.artwork),
                                            showsControls: slots.contains(.controls), hidesControlStrip: fullWidth,
                                            escapeKey: escapeKey, showsMoreKey: slots.contains(.more),
                                            hidesCollapseKey: hidesCollapseKey)
        }
    }

    private var started = false
    private var enabled = false
    private var settingsObservers: [AnyCancellable] = []
    private var playbackObservers: [AnyCancellable] = []
    private var visibilityObservation: NSKeyValueObservation?
    private var widthObserver: AnyCancellable?
    private var refreshScheduled = false
    /// 展开态此刻的排法(`setLayout` 记下)。按估算报歌词那一格的宽时读它:在 sink 里回读 AppSettings 拿到的是旧值。
    private var layout = Layout(slots: [], fullWidth: false, escapeKey: false)
    /// 量到的宽是在哪种排法下量的(那时的估算宽)。收着的时候系统不重排,这一格的 frame 停在上次摆着时的宽,
    /// 排法变了(估算宽对不上)就先不认它,见 `reportLyricsWidth`。
    private var measuredUnderEstimate: Double?
    /// 这一次展开是不是占满整条(隐藏功能栏)的。这种展开收起后要把功能栏图标重新露一次面,见 `visibilityChanged`。
    private var presentedFullWidth = false
    /// 开始放歌、换曲目后系统「正在播放」会占掉功能栏那一格:等它出现之后重新露一次面的计时;到点时展开着就记在
    /// `trayDisplaced` 上,收起时再露(17 章决策 46)。
    private var trayReassertTask: Task<Void, Never>?
    private var trayDisplaced = false
    private static let trayReassertDelayMs = 2_500
    /// 快捷键回声(`flashHint`):这一行和它从歌词时间轴哪一刻起显示;nil = 没有。
    private var hint: (text: String, startMs: Int)?
    private var hintTask: Task<Void, Never>?
    /// 自动展开 / 收起(`TouchBarAutoPresent`)的状态、三个开关此刻的值,和暂停满时长再收起的那一次计时。
    private var autoPresent = TouchBarAutoPresent()
    private var autoOptions = TouchBarAutoPresent.Options(expandOnPlay: false, collapseWhenPaused: false,
                                                          collapseWhenNoLyrics: false)
    private var pauseCollapseTask: Task<Void, Never>?
    /// 开始播放触发的展开等着再确认的那一次计时(`TouchBarAutoPresent.settleExpandDelayMs`)。
    private var settleExpandTask: Task<Void, Never>?
    /// 「输入时收起」:盯键盘焦点在不在输入框里(开着这一项、触控栏歌词也开着时才在跑),读到的值,防抖那一次计时,
    /// 和调试深链指定的值(nil = 照读到的)。
    private var typingMonitor: FocusedTextInputMonitor?
    private var detectedTyping = false
    private var typingDebounceTask: Task<Void, Never>?
    private var typingOverride: Bool?
    /// 「在指定 App 中收起」:名单,盯前台 App 的那一个(名单非空、触控栏歌词也开着时才在),读到的前台 App,换 App 之后等一下
    /// 再判的那一次计时,和调试深链指定的前台(nil = 照读到的)。
    private var collapseApps: Set<String> = []
    private var frontAppMonitor: FrontAppMonitor?
    private var frontApp: String?
    private var frontAppTask: Task<Void, Never>?
    private var frontAppOverride: String?
    /// 拨开开关当场展开的那一次:第一次读到前台时已经展开着的算用户自己打开的,不收。
    private var keepsShownAtFirstFrontApp = false
    /// 切到名单里的 App 等这么久收起。切走等得比 `typingDebounceMs` 长:切到一个焦点就在输入框里的 App 时先等「输入时收起」认出来,
    /// 不先展开再收起。
    private static let frontAppEnterDelayMs = 150
    private static let frontAppLeaveDelayMs = 600
    /// 调试深链指定自动展开 / 收起当作在放 / 停了(nil = 照播放器的)。只影响自动展开 / 收起,歌词照常跟播放器走。
    private var playingOverride: Bool?
    /// 焦点进出输入框防抖这么久:在几个控件之间连着跳(按 Tab、点开下拉)时不来回收、展。
    private static let typingDebounceMs = 300
    /// 自己发起的展开 / 收起等着哪个可见状态、什么时候发起的:`visibilityChanged` 看到的变化跟它对得上、又在
    /// `expectedVisibilityTimeout` 之内,就是自己做的,否则是用户动的(功能栏图标、✕、收起键、快捷键)。有时限是因为
    /// 系统不一定报这次变化(比如被别的 App 的展开条盖着),留着不清的话,用户下一次手动收起会被当成自动的。
    private var expectedVisibility: (visible: Bool, at: Date)?
    private static let expectedVisibilityTimeout: TimeInterval = 3
    /// 上一次看到的可见状态:KVO 同一个值报两次时不当成又变了一次。
    private var lastVisible = false
    /// 此刻是歌词那一页还是「更多」那一页,和「更多」页没有操作多久回到歌词的计时。
    private var showingMorePage = false
    private var moreReturnTask: Task<Void, Never>?
    private lazy var morePage: TouchBarMorePageBar = {
        let page = TouchBarMorePageBar()
        page.onBack = { [weak self] in self?.showLyricsPage(reason: "back") }
        page.onInteraction = { [weak self] in self?.restartMoreReturn() }
        page.onItemsChanged = { [weak self] in self?.morePageItemsChanged() }
        return page
    }()

    private let bar = NSTouchBar()
    private let trayItem = NSCustomTouchBarItem(identifier: Item.tray)
    private lazy var trayButton = NSButton(
        image: MenuBarIconStyle.cachedImage(for: AppSettings.shared.menuBarIconStyle),
        target: self, action: #selector(trayTapped))
    /// 系统不给 ✕ 时左端那颗收起键(`TouchBarSlot.showsCollapseKey`):样子同系统的 ✕,按下去收回成功能栏图标。
    private lazy var collapseButton: NSButton = {
        let button = NSButton(image: TouchBarLyricsCell.collapseImage(), target: self, action: #selector(collapseTapped))
        button.isBordered = false
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()
    /// 1st generation 上左端那颗 esc 键:展开条占掉了系统的 Esc,放回同样的一颗(`TouchBarEscapeKey`)。
    private lazy var escapeButton = TouchBarEscapeKey.makeButton(target: self, action: #selector(escapeTapped))
    /// 封面那一格:按下去打开歌词窗口(同灵动岛的封面键)。图跟着 `updateArtwork` 换,广告期间是喇叭、没曲目时是音符,照样能按。
    private lazy var artworkButton: NSButton = {
        let button = NSButton(image: TouchBarLyricsCell.placeholderArtwork, target: self, action: #selector(artworkTapped))
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyUpOrDown
        button.wantsLayer = true
        button.layer?.cornerRadius = TouchBarLyricsCell.artworkCornerRadius
        button.layer?.masksToBounds = true
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()
    /// 三键 + 一颗设置键,同一个分段控件:设置键跟着三键出没、跟着它的「位置」挪。图标带着旁白读的名字,在 `applyLabels` 里给。
    private lazy var controls = NSSegmentedControl(
        images: Array(repeating: NSImage(), count: 4),
        trackingMode: .momentary, target: self, action: #selector(controlTapped(_:)))
    /// 「⋯」键:定宽(`TouchBarLyricsStyle.moreKeyWidth`),估算歌词那一格的宽时扣得准。
    private lazy var moreButton: NSButton = {
        let symbol = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)
        let button = NSButton(image: symbol?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .regular))
                                  ?? symbol ?? NSImage(),
                              target: self, action: #selector(moreTapped))
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: CGFloat(TouchBarLyricsStyle.moreKeyWidth)).isActive = true
        return button
    }()
    /// 歌词那一项的视图:主行、副行两个图层行叠在里面。
    private let lyricsContainer = NSView()
    private let lyricsView = OverlayLyricScrollView()
    private let secondaryView = OverlayLyricScrollView()
    /// 主行那一格的上缘和高:一行时占满整条高,两行时挪到两格里的一格(`setRowLayout`)。
    private lazy var mainRowTop = lyricsView.topAnchor.constraint(equalTo: lyricsContainer.topAnchor)
    private lazy var mainRowHeight = lyricsView.heightAnchor.constraint(equalToConstant: TouchBarLyricsCell.barHeight)
    /// 副行那一格的上缘:平时在主行下面,副行是读音、「注音位置」选上方时跟主行对调(`setRowLayout`)。
    private lazy var secondaryRowTop = secondaryView.topAnchor.constraint(
        equalTo: lyricsContainer.topAnchor, constant: CGFloat(TouchBarLyricsStyle.twoRowSecondaryTop))
    /// 「文字颜色」选「跟随封面」时歌词的颜色(`TouchBarLyricsCell.coverAccent(hex:)`);取不到封面主色时 nil,退回白色。
    private var coverAccent: NSColor?
    /// 展开态那三项,建一次留着(触控栏重新展开时会再问代理要)。
    private var items: [NSTouchBarItem.Identifier: NSTouchBarItem] = [:]
    private var playPauseImageName: NSImage.Name?
    private var transportEnabled = [true, true, true]
    /// 屏幕看不见、歌词那一格已经停住了(`refresh`)。
    private var heldForHiddenScreen = false
    /// 正在显示的那一档从哪一刻起显示。
    private var displayStart = TouchBarDisplayStart()

    private override init() {
        super.init()
        bar.delegate = self
        bar.defaultItemIdentifiers = [Item.artwork, Item.controls, Item.lyrics]
        configureViews()
    }

    private static var waitingForTouchBar: AnyCancellable?

    /// App 启动时调一次。先只盯这台 Mac 有没有触控栏,有了才建控制器:没有触控栏时那一整套控件和订阅用不上。
    static func startWhenTouchBarPresent() {
        let availability = TouchBarAvailability.shared
        // 放到下一拍:@Published 在 willSet 时发布,控制器启动时要读到新值。
        waitingForTouchBar = availability.$isPresent.first { $0 }.receive(on: DispatchQueue.main)
            .sink { _ in shared.start() }
        availability.start()
    }

    /// 开关开着、这台 Mac 也有触控栏,就把图标放进功能栏,不自动展开。
    private func start() {
        guard !started else { return }
        started = true
        let settings = AppSettings.shared
        let availability = TouchBarAvailability.shared
        // 歌词那一格的宽变了(系统重排、隐藏功能栏、封面 / 三键出没)就重报给按宽度断句。
        lyricsContainer.postsFrameChangedNotifications = true
        widthObserver = NotificationCenter.default
            .publisher(for: NSView.frameDidChangeNotification, object: lyricsContainer)
            .sink { [weak self] _ in self?.reportLyricsWidth() }
        // sink 里只用收到的值:@Published 在 willSet 时发布,这时回读发布方自己的属性还是旧值(另一个对象的照读)。
        settingsObservers = [
            // 用户拨开开关的那一下直接展开。
            settings.$showLyricsInTouchBar.dropFirst().removeDuplicates()
                .sink { [weak self] on in
                    self?.setEnabled(on && TouchBarAvailability.shared.isPresent, presentNow: on)
                },
            // 触控栏出现 / 消失(模拟器开关、系统重连触控栏):跟着启停,不自动展开。
            availability.$isPresent.dropFirst().removeDuplicates()
                .sink { [weak self] present in
                    self?.setEnabled(present && AppSettings.shared.showLyricsInTouchBar, presentNow: false)
                },
            settings.$menuBarIconStyle.dropFirst().removeDuplicates()
                .sink { [weak self] in self?.trayButton.image = MenuBarIconStyle.cachedImage(for: $0) },
            MenuBarAppIcon.shared.changes.filter { AppSettings.shared.menuBarIconStyle == .appIcon }
                .sink { [weak self] in self?.trayButton.image = MenuBarIconStyle.cachedImage(for: .appIcon) },
            Publishers.CombineLatest4(
                Publishers.CombineLatest4(settings.$touchBarShowsArtwork, settings.$touchBarArtworkSide,
                                          settings.$touchBarShowsControls, settings.$touchBarControlsSide),
                settings.$touchBarHidesControlStrip.combineLatest(settings.$touchBarShowsMoreKey
                                                                      .combineLatest(morePage.offersActions()) { $0 && $1 },
                                                                  settings.$touchBarHidesCollapseKey,
                                                                  TouchBarCollapseHotkey.recordedPublisher()),
                Self.appIsActive(), availability.$hasEscapeKey)
                // 隐藏功能栏只在系统入口在时才算数,不然左端会同时有系统的 ✕ 和这颗收起键。
                .map { items, strip, active, hasEscapeKey in
                    let (hides, showsMore, hideCollapseRequested, hotkeyRecorded) = strip
                    let fullWidth = hides && TouchBarPrivateAPI.supportsHidingControlStrip
                    // 1st generation:左端 Esc 那一格放自己的 esc 键,系统的 ✕ 跟着没了、收起靠自己那一颗,所以收不起来
                    // (入口缺了)时不放。
                    let escapeKey = hasEscapeKey && TouchBarPrivateAPI.supportsHidingControlStrip
                    let collapse = TouchBarSlot.showsCollapseKey(
                        fullWidth: fullWidth, appIsActive: active, replacesEscapeKey: escapeKey,
                        canMinimize: TouchBarPrivateAPI.supportsHidingControlStrip)
                    // 「隐藏收起键」:只藏歌词那一页的,还得有别的收起入口(「⋯」键或快捷键),见 17 章决策 67。
                    let hidesCollapse = collapse && TouchBarSlot.hidesCollapseKey(
                        requested: hideCollapseRequested, fullWidth: fullWidth, showsMoreKey: showsMore,
                        hotkeyRecorded: hotkeyRecorded)
                    return Layout(slots: TouchBarSlot.order(artworkSide: items.1, controlsSide: items.3,
                                                            showsArtwork: items.0, showsControls: items.2,
                                                            showsCollapseKey: collapse && !hidesCollapse,
                                                            showsMoreKey: showsMore),
                                  fullWidth: fullWidth, escapeKey: escapeKey, hidesCollapseKey: hidesCollapse)
                }
                .removeDuplicates()
                .sink { [weak self] in self?.setLayout($0) },
            // 展开着的时候切换「展开时隐藏功能栏」:按新的方式重新展开一次,当场生效。
            settings.$touchBarHidesControlStrip.dropFirst().removeDuplicates()
                .sink { [weak self] hides in self?.representIfVisible(hidingControlStrip: hides) },
            // 这几项在 refresh 里现读:攒到下一拍才读,那时已经是新值。
            settings.$touchBarLyricsFontSize.dropFirst().removeDuplicates()
                .sink { [weak self] _ in self?.scheduleRefresh() },
            settings.$touchBarLyricsKaraoke.dropFirst().removeDuplicates()
                .sink { [weak self] _ in self?.scheduleRefresh() },
            settings.$touchBarLyricsColorMode.dropFirst().removeDuplicates()
                .sink { [weak self] _ in self?.scheduleRefresh() },
            settings.$touchBarLyricsColorHex.dropFirst().removeDuplicates()
                .sink { [weak self] _ in self?.scheduleRefresh() },
            settings.$touchBarLyricsDimLevel.dropFirst().removeDuplicates()
                .sink { [weak self] _ in self?.scheduleRefresh() },
            settings.$touchBarSecondaryLine.dropFirst().removeDuplicates()
                .sink { [weak self] _ in self?.scheduleRefresh() },
            settings.$touchBarSecondaryFallback.dropFirst().removeDuplicates()
                .sink { [weak self] _ in self?.scheduleRefresh() },
            // 「注音位置」:副行是读音时它决定两格哪一格在上(`LyricSecondaryLine.readingSitsAboveMain`)。
            settings.$perWordReadingPosition.dropFirst().removeDuplicates()
                .sink { [weak self] _ in self?.scheduleRefresh() },
            settings.$touchBarLyricsAlignment.dropFirst().removeDuplicates()
                .sink { [weak self] _ in self?.scheduleRefresh() },
            // 换界面语言:控件的名字是建的时候取的,重设一遍;「广告中」「未在播放」这类字在 refresh 里现取。等到下一拍,
            // 那时 `L10n` 读到的已经是新语言。
            settings.$appLanguage.dropFirst().removeDuplicates().receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.relocalize() },
            // 自动展开 / 收起的四个开关:只换判据用的值,从下一次播放状态变化起算;关掉「暂停时自动收起」时作废等着的那一次;
            // 「输入时收起」开 / 关时起停盯焦点的那一个。逐项改,别整个重建 `Options`:暂停等多久由下面那条订阅单独写。
            Publishers.CombineLatest4(settings.$touchBarExpandOnPlay, settings.$touchBarCollapseWhenPaused,
                                      settings.$touchBarCollapseWhenNoLyrics, settings.$touchBarCollapseWhileTyping)
                .sink { [weak self] expand, pause, noLyrics, typing in
                    guard let self else { return }
                    self.autoOptions.expandOnPlay = expand
                    self.autoOptions.collapseWhenPaused = pause
                    self.autoOptions.collapseWhenNoLyrics = noLyrics
                    self.autoOptions.collapseWhileTyping = typing
                    if !pause { self.cancelPauseCollapse() }
                    self.updateTypingMonitor()
                },
            // 暂停多久收起:从下一次暂停起用新的一档,已经在等的那一次照旧(17 章决策 63)。
            settings.$touchBarPauseCollapseDelaySecs
                .sink { [weak self] in self?.autoOptions.pauseCollapseDelaySecs = $0 },
            // 指定 App 的名单:加进、移除此刻在前台的那个当场生效。
            settings.$touchBarCollapseInApps
                .sink { [weak self] in
                    self?.collapseApps = $0
                    self?.updateFrontAppMonitor()
                },
        ]
        setEnabled(settings.showLyricsInTouchBar && availability.isPresent, presentNow: false)
    }

    /// 本 App 在不在前台:订阅那一刻的,之后跟着激活 / 失活变。
    private static func appIsActive() -> AnyPublisher<Bool, Never> {
        let center = NotificationCenter.default
        return Publishers.Merge(
            center.publisher(for: NSApplication.didBecomeActiveNotification).map { _ in true },
            center.publisher(for: NSApplication.didResignActiveNotification).map { _ in false })
            .prepend(NSApp.isActive)
            .eraseToAnyPublisher()
    }

    /// 展开态的排法。展开着的时候改了,系统当场重排,让出来的宽度歌词那一格自己填上,frame 一变就重报宽;
    /// 收着时系统不重排,按新排法的估算宽先报上(`reportLyricsWidth`)。
    private func setLayout(_ new: Layout) {
        layout = new
        bar.escapeKeyReplacementItemIdentifier = new.escapeKey ? Item.escape : nil
        if showingMorePage, !new.slots.contains(.more) { showLyricsPage(reason: "more key off") }
        applyItems()
        if !bar.isVisible { reportLyricsWidth() }
        // 居中偏移按排法算(`TouchBarLyricsStyle.centerShift`),排法变了要重给一次规格。
        scheduleRefresh()
    }

    /// 按此刻是哪一页排展开条:歌词那一页照 `layout`;「更多」那一页左端收起键照旧(有的话,「隐藏收起键」藏的只是歌词那一页的),
    /// 后面是这一页的几项。
    private func applyItems() {
        if showingMorePage {
            morePage.placement = (fullWidth: layout.fullWidth, escapeKey: layout.escapeKey)
            bar.defaultItemIdentifiers = (layout.morePageCollapseKey ? [Item.collapse] : []) + morePage.identifiers()
        } else {
            bar.defaultItemIdentifiers = layout.slots.map(Item.identifier(for:))
        }
    }

    /// 「更多」页放哪几项变了:还有别的项就重排,只剩返回就回到歌词那一页(「⋯」键随后自己拿掉)。
    private func morePageItemsChanged() {
        if morePage.hasActions { applyItems() } else { showLyricsPage(reason: "nothing to show") }
    }

    @objc private func moreTapped() {
        guard !showingMorePage, morePage.hasActions else { return }
        showingMorePage = true
        PlaybackCoordinator.shared.refreshExtendedControls()
        morePage.refreshStates()
        morePage.setActive(true)
        applyItems()
        restartMoreReturn()
        logger.notice("[TouchBarLyricsController.moreTapped] showing more page")
    }

    /// 回到歌词那一页。
    private func showLyricsPage(reason: String) {
        moreReturnTask?.cancel()
        moreReturnTask = nil
        guard showingMorePage else { return }
        showingMorePage = false
        morePage.setActive(false)
        applyItems()
        logger.notice("[TouchBarLyricsController.showLyricsPage] \(reason, privacy: .public)")
    }

    /// 调试深链 `debug/touchbar-more`:换到「更多」页(`allItems` 时七项全放)或回到歌词页。
    func debugShowMorePage(_ open: Bool, allItems: Bool) {
        guard open else { return showLyricsPage(reason: "debug") }
        morePage.forcesAllItems = allItems
        if showingMorePage { applyItems() } else { moreTapped() }
    }

    /// `debug/state` 里的一段:启用没有、展开着没有、占不占满整条、哪一页、此刻排着哪几项,歌词那一格挂着几条动画、
    /// 「更多」页跟进度的定时器在不在跑。没有画面的虚拟触控栏上
    /// 系统不重排换上去的那一页,放不放得下看 `debug/touchbar-more-layout`。
    var debugState: [String: Any] {
        ["enabled": enabled, "visible": bar.isVisible, "fullWidth": layout.fullWidth,
         "hidesCollapseKey": layout.hidesCollapseKey, "page": showingMorePage ? "more" : "lyrics",
         "watchesFrontApp": frontAppMonitor != nil, "autoCollapsed": autoPresent.autoCollapsed.map { String(describing: $0) } ?? "",
         "animations": Self.animationCount(in: lyricsContainer.layer), "followsProgress": morePage.followsProgress,
         "items": bar.defaultItemIdentifiers.map { TouchBarMorePageLayoutProbe.shortName($0) }]
    }

    private static func animationCount(in layer: CALayer?) -> Int {
        guard let layer else { return 0 }
        return (layer.animationKeys()?.count ?? 0) + animationCount(in: layer.mask)
            + (layer.sublayers ?? []).reduce(0) { $0 + animationCount(in: $1) }
    }

    /// 「更多」页每有一次操作就重新计时,`TouchBarMorePage.autoReturnDelayMs` 没有操作就回到歌词那一页。
    private func restartMoreReturn() {
        moreReturnTask?.cancel()
        moreReturnTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(TouchBarMorePage.autoReturnDelayMs))
            guard !Task.isCancelled else { return }
            self?.showLyricsPage(reason: "idle")
        }
    }

    /// 一行 / 两行:主行那一格占满整条高(位图垂直居中),或者挪进两格里的一格(`TouchBarLyricsStyle.twoRowTops`)。
    /// `readingOnTop` = 副行是读音、「注音位置」选上方:两格对调,读音在上、歌词在下。一行时副行藏着,它那一格
    /// 仍按两行档摆着,下一次拨开关不用等重排。
    private func setRowLayout(twoRows: Bool, readingOnTop: Bool) {
        let tops = TouchBarLyricsStyle.twoRowTops(readingOnTop: readingOnTop)
        let top = twoRows ? CGFloat(tops.main) : 0
        let height = twoRows ? CGFloat(TouchBarLyricsStyle.twoRowMainHeight) : TouchBarLyricsCell.barHeight
        if mainRowTop.constant != top { mainRowTop.constant = top }
        if mainRowHeight.constant != height { mainRowHeight.constant = height }
        if secondaryRowTop.constant != CGFloat(tops.secondary) {
            secondaryRowTop.constant = CGFloat(tops.secondary)
        }
    }

    private func configureViews() {
        trayItem.view = trayButton
        for segment in 0..<controls.segmentCount {
            controls.setWidth(TouchBarLyricsCell.controlSegmentWidth, forSegment: segment)
        }

        lyricsContainer.translatesAutoresizingMaskIntoConstraints = false
        // 横向最不抗拉伸:填满前面几项之后剩下的宽度(见 `TouchBarLyricsCell.lyricsMinWidth`)。
        lyricsContainer.setContentHuggingPriority(.init(1), for: .horizontal)
        for row in [lyricsView, secondaryView] {
            row.translatesAutoresizingMaskIntoConstraints = false
            row.nowProvider = { PlaybackCoordinator.shared.lyricsTimelineMs() }
            lyricsContainer.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: lyricsContainer.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: lyricsContainer.trailingAnchor),
            ])
        }
        secondaryView.isHidden = true
        NSLayoutConstraint.activate([
            collapseButton.widthAnchor.constraint(equalToConstant: CGFloat(TouchBarLyricsStyle.collapseItemWidth)),
            collapseButton.heightAnchor.constraint(equalToConstant: TouchBarLyricsCell.barHeight),
            artworkButton.widthAnchor.constraint(equalToConstant: TouchBarLyricsCell.barHeight),
            artworkButton.heightAnchor.constraint(equalToConstant: TouchBarLyricsCell.barHeight),
            lyricsContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: TouchBarLyricsCell.lyricsMinWidth),
            lyricsContainer.heightAnchor.constraint(equalToConstant: TouchBarLyricsCell.barHeight),
            mainRowTop,
            mainRowHeight,
            secondaryRowTop,
            secondaryView.heightAnchor.constraint(equalToConstant: CGFloat(TouchBarLyricsStyle.twoRowSecondaryHeight)),
        ])
        updateArtwork(TouchBarLyricsCell.placeholderArtwork)
        applyLabels()
    }

    /// 旁白读的名字,都在这里设:建的时候一次,换界面语言时再来一次。
    private func applyLabels() {
        trayButton.setAccessibilityLabel(L10n.t("触控栏歌词"))
        collapseButton.setAccessibilityLabel(L10n.t("收起"))
        artworkButton.setAccessibilityLabel(L10n.t("打开歌词窗口"))
        moreButton.setAccessibilityLabel(L10n.t("更多"))
        controls.setImage(Self.controlImage(NSImage.touchBarSkipToStartTemplateName, label: L10n.t("上一首")), forSegment: 0)
        controls.setImage(Self.controlImage(NSImage.touchBarSkipToEndTemplateName, label: L10n.t("下一首")), forSegment: 2)
        controls.setImage(Self.settingsImage(), forSegment: 3)
        let playing = playPauseImageName == NSImage.touchBarPauseTemplateName
        playPauseImageName = nil
        updatePlayPause(playing: playing)
    }

    private func relocalize() {
        applyLabels()
        morePage.applyLabels()
        morePage.refreshStates()
        scheduleRefresh()
    }

    private func setEnabled(_ on: Bool, presentNow: Bool) {
        guard on != enabled else { return }
        guard !on || TouchBarPrivateAPI.isAvailable else {
            logger.error("[TouchBarLyricsController.setEnabled] system touch bar entry points unavailable, staying off")
            return
        }
        enabled = on
        if on {
            // 前台时左端的收起键由 App 自己放(`TouchBarSlot.showsCollapseKey`)。这个开关实测传什么都不给 ✕,
            // 明确传 false:万一哪一版系统上它管用,也不会跟自己那一颗同时出现。
            TouchBarPrivateAPI.showCloseBoxWhenFrontmost(false)
            TouchBarPrivateAPI.setInControlStrip(trayItem, true)
            lastVisible = bar.isVisible
            startAuto(presentingNow: presentNow)
            observePlayback()
            updateTypingMonitor()
            keepsShownAtFirstFrontApp = presentNow && !collapseApps.isEmpty
            updateFrontAppMonitor()
            visibilityObservation = bar.observe(\.isVisible, options: [.new]) { _, _ in
                DispatchQueue.main.async { TouchBarLyricsController.shared.visibilityChanged() }
            }
            reportLyricsWidth()
            refresh()
            if presentNow { presentLyrics(hidingControlStrip: AppSettings.shared.touchBarHidesControlStrip) }
        } else {
            visibilityObservation = nil
            playbackObservers = []
            presentedFullWidth = false
            trayReassertTask?.cancel()
            trayReassertTask = nil
            trayDisplaced = false
            showLyricsPage(reason: "disabled")
            hintTask?.cancel()
            hint = nil
            cancelPauseCollapse()
            cancelSettleExpand()
            updateTypingMonitor()
            updateFrontAppMonitor()
            autoPresent = TouchBarAutoPresent()
            expectedVisibility = nil
            TouchBarPrivateAPI.dismissSystemModal(bar)
            TouchBarPrivateAPI.setInControlStrip(trayItem, false)
            displayStart = TouchBarDisplayStart()
            reportLyricsWidth()
        }
        logger.notice("[TouchBarLyricsController.setEnabled] enabled=\(on) presentNow=\(presentNow)")
    }

    /// 歌词那一格的宽报给按宽度断句(`LineLayoutBudgets.setTouchBarWidth`)。真触控栏上这个宽由系统按功能栏此刻占多宽
    /// 来分,只能量:摆在触控栏上(看得见、在它的窗口里)时量到的就是此刻的。收起时这一格从窗口里拿下来,frame 停在
    /// 上次摆着时的宽,收着时排法变了(封面 / 三键出没、隐藏功能栏)它就不对了 —— 还没摆上过(宽是 0)、或者量的时候
    /// 不是这种排法,先报这种排法的估算宽(`Layout.estimatedLyricsWidth`),摆上之后换成量到的。没启用时报 0,
    /// 不按这一格断句。
    private func reportLyricsWidth() {
        guard enabled else {
            LineLayoutBudgets.shared.setTouchBarWidth(0)
            return
        }
        let estimate = layout.estimatedLyricsWidth
        let measured = lyricsContainer.frame.width
        if measured > 0, bar.isVisible, lyricsContainer.window != nil { measuredUnderEstimate = estimate }
        let width = measured > 0 && measuredUnderEstimate == estimate ? measured : CGFloat(estimate)
        LineLayoutBudgets.shared.setTouchBarWidth(width)
    }

    private func presentLyrics(hidingControlStrip: Bool) {
        presentedFullWidth = hidingControlStrip && TouchBarPrivateAPI.supportsHidingControlStrip
        TouchBarPrivateAPI.presentSystemModal(bar, trayIdentifier: Item.tray, hidingControlStrip: hidingControlStrip)
    }

    /// 「展开时隐藏功能栏」改了:展开着就先收起、再按新的方式展开;收着时什么都不用做,下次展开自然按新的来。
    private func representIfVisible(hidingControlStrip: Bool) {
        guard enabled, bar.isVisible else { return }
        TouchBarPrivateAPI.dismissSystemModal(bar)
        presentLyrics(hidingControlStrip: hidingControlStrip)
        logger.notice("[TouchBarLyricsController.representIfVisible] hidingControlStrip=\(hidingControlStrip)")
    }

    @objc private func trayTapped() {
        presentLyrics(hidingControlStrip: AppSettings.shared.touchBarHidesControlStrip)
    }

    @objc private func collapseTapped() {
        TouchBarPrivateAPI.minimizeSystemModal(bar)
    }

    /// 全局快捷键「展开/收起触控栏歌词」:照 `TouchBarHotkeyAction` 做一件,做了哪一件交给调用方回声。
    func toggleFromHotkey() -> TouchBarHotkeyAction {
        let settings = AppSettings.shared
        let action = TouchBarHotkeyAction.resolve(
            touchBarPresent: TouchBarAvailability.shared.isPresent, entryPointsAvailable: TouchBarPrivateAPI.isAvailable,
            switchOn: settings.showLyricsInTouchBar, visible: bar.isVisible)
        switch action {
        case .noTouchBar, .unavailable:
            break
        case .turnOn:
            // 盯着开关的那条订阅启用控制器,打开那一下当场展开。
            settings.showLyricsInTouchBar = true
        case .expand:
            presentLyrics(hidingControlStrip: settings.touchBarHidesControlStrip)
        case .collapse:
            collapseBar()
        }
        logger.notice("[TouchBarLyricsController.toggleFromHotkey] \(String(describing: action), privacy: .public)")
        return action
    }

    /// 收回成功能栏图标,同 ✕ 和自己那颗收起键;收起的入口缺了的系统上只能撤掉展开条。
    private func collapseBar() {
        if TouchBarPrivateAPI.supportsHidingControlStrip {
            TouchBarPrivateAPI.minimizeSystemModal(bar)
        } else {
            TouchBarPrivateAPI.dismissSystemModal(bar)
        }
    }

    /// 快捷键回声(灵动岛、悬浮歌词都没开时,见 `GlobalHotkeys.flashHint`):展开着时歌词那一格换成这一行,副行藏起来,
    /// `seconds` 秒后换回歌词。收着时不画。
    func flashHint(_ text: String, seconds: TimeInterval) {
        guard enabled, bar.isVisible else { return }
        hint = (text, PlaybackCoordinator.shared.lyricsTimelineMs())
        hintTask?.cancel()
        hintTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            // 被下一条提示顶掉时 sleep 照样返回,别让旧的这条把新提示清掉。
            guard !Task.isCancelled else { return }
            self?.hint = nil
            self?.refresh()
        }
        refresh()
    }

    @objc private func escapeTapped() {
        TouchBarEscapeKey.press()
    }

    /// 封面那一格:打开歌词窗口,跟灵动岛的封面键、菜单栏菜单和快捷键同一个入口。
    @objc private func artworkTapped() {
        AppActions.shared.openLyricsWindow?()
    }

    /// 同悬浮歌词那排按钮:播放 / 暂停走乐观回声版,三个动作都先过「点了才校验权限」。第四格是设置键。
    @objc private func controlTapped(_ sender: NSSegmentedControl) {
        switch sender.selectedSegment {
        case 0: MenuBarStatusItem.withMusicPermission { MusicPlaybackController.previousTrack() }
        case 1: MenuBarStatusItem.withMusicPermission { PlaybackCoordinator.shared.userTogglePlayPause() }
        case 2: MenuBarStatusItem.withMusicPermission { MusicPlaybackController.nextTrack() }
        case 3: openTouchBarSettings()
        default: break
        }
    }

    /// 打开设置,翻到「歌词显示 › 触控栏」这一段(同灵动岛展开态的「设置…」:先把那一页停的分段写好,再叫窗口)。
    private func openTouchBarSettings() {
        UserDefaults.standard.set(SettingsSearchCatalog.touchBarSectionValue,
                                  forKey: LyricsSurface.appearanceSectionStorageKey)
        AppActions.shared.requestSettings(.tab(.appearance))
        AppActions.shared.openSettings?()
    }

    private func visibilityChanged() {
        guard enabled else { return }
        let visible = bar.isVisible
        logger.notice("[TouchBarLyricsController.visibilityChanged] visible=\(visible)")
        if visible != lastVisible {
            lastVisible = visible
            let expected = expectedVisibility
            expectedVisibility = nil
            if let expected, expected.visible == visible,
               Date().timeIntervalSince(expected.at) < Self.expectedVisibilityTimeout {
                // 自己发起的那一次。
            } else {
                autoPresent.userChangedVisibility(visible: visible)
                cancelPauseCollapse()
                cancelSettleExpand()
            }
        }
        guard visible else {
            showLyricsPage(reason: "collapsed")
            // 占满整条的展开收起后功能栏重新排,放歌时 Lyrimuse 那一格会给系统的「正在播放」、图标点不回来;
            // 重新露一次面就排回去。普通方式展开的收起后图标还在,不动(17 章决策 42)。展开期间开始放歌、换了曲目的,
            // 那一格也可能已经被占掉,同样露一次(决策 46)。
            if presentedFullWidth || trayDisplaced {
                presentedFullWidth = false
                trayDisplaced = false
                reassertTray()
            }
            return
        }
        // 展开时系统先发「看得见了」、再把这一格放回窗口重排(frame 一变还会再报);这一拍要是已经排好了,量到的
        // 宽就此作数 —— 收着时排法变过、排好后宽又碰巧没变的话,不会再有 frame 变化来换掉估算宽。
        reportLyricsWidth()
        displayStart.restartIfNotLyric(nowMs: PlaybackCoordinator.shared.lyricsTimelineMs())
        refresh()
    }

    /// 播放状态变了 `trayReassertDelayMs` 之后(连着变只算最后一次):收着就把功能栏图标重新露一次面,展开着就等收起时再露。
    private func scheduleTrayReassert() {
        trayReassertTask?.cancel()
        trayReassertTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Self.trayReassertDelayMs))
            guard !Task.isCancelled, let self, self.enabled else { return }
            self.trayReassertTask = nil
            if self.bar.isVisible {
                self.trayDisplaced = true
            } else {
                self.reassertTray()
            }
        }
    }

    /// 屏幕看不见(锁屏、熄屏)时不登记,记下来,重新看得见时补(`trayDisplaced`):锁着屏没人看功能栏,
    /// 而登记是跟触控栏服务的同步往返,对方没醒时主线程跟着等。见 17 章决策 70。
    private func reassertTray() {
        guard !ScreenVisibility.shared.isHidden else {
            trayDisplaced = true
            return
        }
        trayDisplaced = false
        TouchBarPrivateAPI.reassertInControlStrip(trayItem)
    }

    /// 锁屏、熄屏时把歌词那一格停住,重新看得见时接着走(`refresh`);等着补的功能栏图标也在这时补。
    private func screenVisibilityChanged() {
        scheduleRefresh()
        guard trayDisplaced, !bar.isVisible, !ScreenVisibility.shared.isHidden else { return }
        scheduleTrayReassert()
    }

    // MARK: - 自动展开 / 收起

    private static func trackKey(_ title: String?, _ artist: String?) -> String {
        "\(title ?? "")\u{1F}\(artist ?? "")"
    }

    private static func nowMs() -> Int { Int(ProcessInfo.processInfo.systemUptime * 1000) }

    /// 启用那一刻:从此刻的播放状态记起。设置里拨开开关那一下已经在展开,不再自动展开一次。
    private func startAuto(presentingNow: Bool) {
        let p = PlaybackCoordinator.shared
        performAuto(autoPresent.start(isPlaying: autoIsPlaying, lacksLyrics: p.currentTrackLacksLyrics,
                                      trackKey: Self.trackKey(p.title, p.artist), nowMs: Self.nowMs(),
                                      visible: presentingNow || bar.isVisible, options: autoOptions))
    }

    private func autoUpdate(isPlaying: Bool, lacksLyrics: Bool, trackKey: String) {
        guard enabled else { return }
        if isPlaying { cancelPauseCollapse() } else { cancelSettleExpand() }
        performAuto(autoPresent.update(isPlaying: isPlaying, lacksLyrics: lacksLyrics, trackKey: trackKey,
                                       nowMs: Self.nowMs(), visible: bar.isVisible, options: autoOptions))
    }

    private func performAuto(_ action: TouchBarAutoPresent.Action) {
        switch action {
        case .none:
            return
        case .expand:
            guard !bar.isVisible else { return }
            expectedVisibility = (true, Date())
            presentLyrics(hidingControlStrip: AppSettings.shared.touchBarHidesControlStrip)
        case .collapse:
            guard bar.isVisible else { return }
            cancelPauseCollapse()
            expectedVisibility = (false, Date())
            collapseBar()
        case .expandAfterSettle:
            cancelSettleExpand()
            settleExpandTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(TouchBarAutoPresent.settleExpandDelayMs))
                guard !Task.isCancelled, let self, self.enabled else { return }
                self.settleExpandTask = nil
                let p = PlaybackCoordinator.shared
                self.performAuto(self.autoPresent.settleElapsed(
                    isPlaying: self.autoIsPlaying, lacksLyrics: p.currentTrackLacksLyrics, nowMs: Self.nowMs(),
                    visible: self.bar.isVisible, options: self.autoOptions))
            }
        case let .schedulePauseCollapse(afterMs):
            cancelPauseCollapse()
            pauseCollapseTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(afterMs))
                guard !Task.isCancelled, let self, self.enabled else { return }
                self.pauseCollapseTask = nil
                self.performAuto(self.autoPresent.pauseDelayElapsed(
                    isPlaying: self.autoIsPlaying, visible: self.bar.isVisible,
                    options: self.autoOptions))
            }
        }
        logger.notice("[TouchBarLyricsController.performAuto] \(String(describing: action), privacy: .public)")
    }

    private func cancelPauseCollapse() {
        pauseCollapseTask?.cancel()
        pauseCollapseTask = nil
    }

    // MARK: - 输入时收起(17 章决策 59)

    /// 开着「输入时收起」、触控栏歌词也开着时盯焦点,否则停掉;停掉时当作离开了输入框(自己收的展开回来)。
    private func updateTypingMonitor() {
        let wanted = enabled && autoOptions.collapseWhileTyping
        if wanted, typingMonitor == nil {
            typingMonitor = FocusedTextInputMonitor { [weak self] typing, role in
                logger.notice("[TouchBarLyricsController.typing] focused text input=\(typing) role=\(role ?? "nil", privacy: .public)")
                self?.detectedTyping = typing
                self?.scheduleTypingChange()
            }
        } else if !wanted, let monitor = typingMonitor {
            monitor.stop()
            typingMonitor = nil
            detectedTyping = false
            if enabled { scheduleTypingChange() } else { typingDebounceTask?.cancel() }
        }
    }

    /// 调试深链:当作焦点在 / 不在输入框里;nil = 交还给读到的值。
    func setTypingOverride(_ value: Bool?) {
        typingOverride = value
        scheduleTypingChange()
    }

    private func scheduleTypingChange() {
        typingDebounceTask?.cancel()
        typingDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Self.typingDebounceMs))
            guard !Task.isCancelled, let self, self.enabled else { return }
            self.typingDebounceTask = nil
            let p = PlaybackCoordinator.shared
            let typing = self.typingOverride ?? self.detectedTyping
            if typing { self.cancelPauseCollapse() }
            self.performAuto(self.autoPresent.typingChanged(
                isTyping: typing, isPlaying: self.autoIsPlaying, lacksLyrics: p.currentTrackLacksLyrics,
                visible: self.bar.isVisible, options: self.autoOptions))
        }
    }

    // MARK: - 在指定 App 中收起(17 章决策 71)

    /// 名单非空、触控栏歌词也开着时盯前台 App,否则停掉;名单变了、停掉时都重判一次(停掉当作切走了,自己收的展开回来)。
    private func updateFrontAppMonitor() {
        let wanted = enabled && !collapseApps.isEmpty
        if wanted, frontAppMonitor == nil {
            frontAppMonitor = FrontAppMonitor { [weak self] bundleID in
                self?.frontApp = bundleID
                self?.scheduleFrontAppChange()
            }
            return
        }
        if !wanted, let monitor = frontAppMonitor {
            monitor.stop()
            frontAppMonitor = nil
            frontApp = nil
        } else if !wanted {
            return
        }
        if enabled { scheduleFrontAppChange() } else { frontAppTask?.cancel() }
    }

    /// 前台是名单里的哪个 App;没在盯(名单空、没启用)时 nil。
    private var chosenFrontApp: String? {
        guard frontAppMonitor != nil, let front = frontAppOverride ?? frontApp, collapseApps.contains(front) else { return nil }
        return front
    }

    /// 调试深链:前台当作是这个 App;nil = 交还给读到的。
    func setFrontAppOverride(_ bundleID: String?) {
        frontAppOverride = bundleID
        if frontAppMonitor != nil { scheduleFrontAppChange() }
    }

    private func scheduleFrontAppChange() {
        frontAppTask?.cancel()
        let delay = chosenFrontApp == nil ? Self.frontAppLeaveDelayMs : Self.frontAppEnterDelayMs
        frontAppTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled, let self, self.enabled else { return }
            self.frontAppTask = nil
            let keepsShown = self.keepsShownAtFirstFrontApp
            self.keepsShownAtFirstFrontApp = false
            let action = self.autoPresent.frontAppChanged(
                chosenApp: self.chosenFrontApp, isPlaying: self.autoIsPlaying,
                lacksLyrics: PlaybackCoordinator.shared.currentTrackLacksLyrics, visible: self.bar.isVisible,
                keepsShown: keepsShown, options: self.autoOptions)
            logger.notice("[TouchBarLyricsController.frontApp] chosen=\(self.chosenFrontApp != nil) action=\(String(describing: action), privacy: .public)")
            self.performAuto(action)
        }
    }

    private func cancelSettleExpand() {
        settleExpandTask?.cancel()
        settleExpandTask = nil
    }

    /// 自动展开 / 收起认的「在不在放」:调试深链指定了就用它,否则照播放器的。
    private var autoIsPlaying: Bool { playingOverride ?? PlaybackCoordinator.shared.isPlayingNow }

    /// 调试深链:自动展开 / 收起当作在放 / 停了;nil = 交还给播放器的状态。当场按一次播放状态变化处理,不碰播放器、不动歌词。
    func setPlayingOverride(_ value: Bool?) {
        playingOverride = value
        let p = PlaybackCoordinator.shared
        autoUpdate(isPlaying: autoIsPlaying, lacksLyrics: p.currentTrackLacksLyrics, trackKey: Self.trackKey(p.title, p.artist))
    }

    // MARK: - 跟播放状态

    private func observePlayback() {
        let p = PlaybackCoordinator.shared
        playbackObservers = morePage.observations() + [
            Publishers.MergeMany(TouchBarLyricsCell.playbackChanges(p)).sink { [weak self] in self?.scheduleRefresh() },
            p.$playbackControlsWithheldReason.map { $0 != nil }.removeDuplicates()
                .sink { [weak self] _ in self?.scheduleRefresh() },
            p.$blockedCommands.removeDuplicates().sink { [weak self] _ in self?.scheduleRefresh() },
            Publishers.CombineLatest(LocalPlaybackSource.shared.$artworkAverageHex, p.$highResAverageHex)
                .map { system, highRes in TouchBarLyricsCell.coverAccent(hex: highRes ?? system) }
                .removeDuplicates()
                .sink { [weak self] in
                    self?.coverAccent = $0
                    self?.scheduleRefresh()
                },
            // 换歌时「更多」那一页回到歌词。
            p.$title.combineLatest(p.$artist).map { "\($0)\u{1F}\($1)" }.removeDuplicates().dropFirst()
                .sink { [weak self] _ in self?.showLyricsPage(reason: "track changed") },
            // 开始放歌、换曲目:系统「正在播放」随后会占掉功能栏那一格(17 章决策 46)。
            Publishers.CombineLatest3(p.$isPlayingNow, p.$title, p.$artist)
                .map { "\($0)\u{1F}\($1)\u{1F}\($2)" }
                .removeDuplicates()
                .dropFirst()
                .sink { [weak self] _ in self?.scheduleTrayReassert() },
            ScreenVisibility.shared.changes.sink { [weak self] in self?.screenVisibilityChanged() },
            // 自动展开 / 收起:四项一起防抖 300ms。没歌词那一项自己防抖过 50ms,歌名先到的话换歌那一刻会带着上一首的结论。
            Publishers.CombineLatest4(p.$isPlayingNow, p.$currentTrackLacksLyrics, p.$title, p.$artist)
                .dropFirst()
                .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
                .sink { [weak self] playing, lacks, title, artist in
                    self?.autoUpdate(isPlaying: self?.playingOverride ?? playing, lacksLyrics: lacks,
                                     trackKey: Self.trackKey(title, artist))
                },
            // 系统的「减弱动态效果」:refresh 里现读,拨了当场换成静止 / 恢复滚动。
            NSWorkspace.shared.notificationCenter
                .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
                .sink { [weak self] _ in self?.scheduleRefresh() },
        ]
    }

    /// 一次换行会同时惊动好几条订阅,攒到下一拍只算一次;到那时 @Published 的属性也都已经是新值。
    private func scheduleRefresh() {
        guard enabled, !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.refresh()
        }
    }

    private func refresh() {
        guard enabled else { return }
        let p = PlaybackCoordinator.shared
        let settings = AppSettings.shared
        let secondary = TouchBarLyricsCell.secondary(p, setting: settings.touchBarSecondaryLine,
                                                     fallback: settings.touchBarSecondaryFallback)
        updatePlayPause(playing: p.isPlayingNow)
        updateTransportEnabled(p.playbackControlsWithheldReason == nil, blocked: p.blockedCommands)
        setRowLayout(twoRows: secondary.showsSecondaryRow,
                     readingOnTop: secondary.readingSitsAboveMain(settings.perWordReadingPosition))
        let content = TouchBarLyricsCell.content(p, secondary: secondary)
        updateArtwork(TouchBarLyricsCell.artworkTile(p, content: content))
        let nowMs = p.lyricsTimelineMs()
        displayStart.update(content: content, lineIndex: TouchBarLyricsCell.displayedLineIndex(p, secondary: secondary),
                            nowMs: nowMs)
        guard bar.isVisible else { return }
        // 锁屏、熄屏时 `bar.isVisible` 照旧是 true(系统只是把解锁提示盖在上面):停住动画,之后换句也不重画,看得见时再接上。
        let screenHidden = ScreenVisibility.shared.isHidden
        if screenHidden, heldForHiddenScreen { return }
        heldForHiddenScreen = screenHidden
        let inputs = TouchBarLyricsCell.Inputs(
            startMs: displayStart.sinceMs, dwellMs: TouchBarLyricsCell.dwellMs(p, secondary: secondary),
            isPlaying: p.lyricsClockRunning && !screenHidden,
            timingEpoch: LyricsTimingEpoch.of(anchor: p.anchor, pausedPositionMs: p.pausedPositionMs,
                                              offsetMs: p.currentLyricsOffsetMs),
            rate: p.anchor?.rate ?? 1,
            font: TouchBarLyricsCell.mainFont(fontSize: settings.touchBarLyricsFontSize, secondary: secondary),
            color: TouchBarLyricsCell.lyricColor(mode: settings.touchBarLyricsColorMode, coverAccent: coverAccent,
                                                 customHex: settings.touchBarLyricsColorHex),
            dimLevel: TouchBarLyricsStyle.clampedDimLevel(settings.touchBarLyricsDimLevel),
            karaoke: settings.touchBarLyricsKaraoke,
            alignment: settings.touchBarLyricsAlignment,
            still: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            rainbow: settings.touchBarLyricsColorMode == .rainbow,
            centerShift: TouchBarLyricsStyle.centerShift(slots: layout.slots, escapeKey: layout.escapeKey,
                                                         fullWidth: layout.fullWidth,
                                                         hidesCollapseKey: layout.hidesCollapseKey))
        if let hint {
            var row = inputs
            row.startMs = hint.startMs
            lyricsView.isHidden = false
            lyricsView.apply(spec: TouchBarLyricsCell.hintSpec(hint.text, row), nowMs: nowMs)
            secondaryView.isHidden = true
            return
        }
        lyricsView.isHidden = false
        lyricsView.apply(spec: TouchBarLyricsCell.spec(for: content, inputs), nowMs: nowMs)
        // 副行这一刻没字时那一行藏起来,主行不挪位置。
        guard let row = TouchBarLyricsCell.secondarySpec(for: content, kind: secondary,
                                                         nextLineText: p.touchBarLyrics.nextText,
                                                         nextLineSide: p.touchBarLyrics.nextSide, inputs) else {
            secondaryView.isHidden = true
            return
        }
        secondaryView.isHidden = false
        secondaryView.apply(spec: row, nowMs: nowMs)
    }

    /// 播放控制此刻会被拦下时,三键那三段设成不可用(触控栏没有悬停,说明不了原因;设置键照常);播放器自己标成不可用的
    /// 上一首 / 下一首单独那一段不可用。
    private func updateTransportEnabled(_ enabled: Bool, blocked: Set<PlayerCommand>) {
        let next = [enabled && !blocked.contains(.previous), enabled, enabled && !blocked.contains(.next)]
        guard next != transportEnabled else { return }
        transportEnabled = next
        for (segment, on) in next.enumerated() { controls.setEnabled(on, forSegment: segment) }
    }

    private func updatePlayPause(playing: Bool) {
        let name = playing ? NSImage.touchBarPauseTemplateName : NSImage.touchBarPlayTemplateName
        guard name != playPauseImageName else { return }
        playPauseImageName = name
        controls.setImage(Self.controlImage(name, label: L10n.t("播放/暂停")), forSegment: 1)
    }

    private func updateArtwork(_ image: NSImage) {
        guard artworkButton.image !== image else { return }
        artworkButton.image = image
    }

    /// 三键的图标带上无障碍描述(旁白读它,触控栏不显示 tooltip)。系统图是进程内共享的实例,拷一份再改。
    private static func controlImage(_ name: NSImage.Name, label: String) -> NSImage {
        let image = (NSImage(named: name)?.copy() as? NSImage) ?? NSImage()
        image.accessibilityDescription = label
        return image
    }

    /// 设置键的图标:系统没有触控栏专用的齿轮模板图,用 SF Symbol,字号照三键的图标大小。
    private static func settingsImage() -> NSImage {
        let symbol = NSImage(systemSymbolName: "gearshape", accessibilityDescription: L10n.t("设置…"))
        return symbol?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .regular))
            ?? symbol ?? NSImage()
    }

    // MARK: - NSTouchBarDelegate

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        if let cached = items[identifier] { return cached }
        let item = NSCustomTouchBarItem(identifier: identifier)
        switch identifier {
        case Item.collapse:
            item.view = collapseButton
        case Item.escape:
            item.view = escapeButton
        case Item.artwork:
            item.view = artworkButton
            item.visibilityPriority = .low
        case Item.controls:
            item.view = controls
        case Item.lyrics:
            item.view = lyricsContainer
            item.visibilityPriority = .high
        case Item.more:
            item.view = moreButton
        default:
            return morePage.makeItem(for: identifier)
        }
        items[identifier] = item
        return item
    }
}

/// 全局快捷键「展开/收起触控栏歌词」录了没有。「隐藏收起键」要它或「⋯」键兜底(`TouchBarSlot.hasOtherCollapseRoute`),
/// 控制器和设置页读同一份。
@MainActor
enum TouchBarCollapseHotkey {
    static var isRecorded: Bool {
        KeyboardShortcuts.getShortcut(for: KeyboardShortcuts.Name(LyrimuseAction.toggleTouchBarLyricsHotkey)) != nil
    }

    /// KeyboardShortcuts 录制 / 清掉任何一个快捷键都发这条通知,收到就重读。
    static let changeNotification = Notification.Name("KeyboardShortcuts_shortcutByNameDidChange")

    /// 订阅那一刻的值,之后快捷键一变就重读。
    static func recordedPublisher() -> AnyPublisher<Bool, Never> {
        NotificationCenter.default.publisher(for: changeNotification)
            .map { _ in isRecorded }
            .prepend(isRecorded)
            .removeDuplicates()
            .eraseToAnyPublisher()
    }
}
