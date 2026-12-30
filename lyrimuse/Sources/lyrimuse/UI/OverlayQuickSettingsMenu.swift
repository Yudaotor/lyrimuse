import AppKit
import Combine
import LyrimuseCore

// 悬浮歌词 ⚙ 按钮弹出的快捷设置菜单(参考 QQ 音乐悬浮歌词的设置菜单)。
//
// 为什么是真正的 NSMenu,不是 SwiftUI 自绘的圆角气泡:悬浮窗常年 `ignoresMouseEvents = true`、
// 点击靠 LyricsOverlayWindowController 自己按坐标分发(见该文件「点击穿透 + 悬停热区」那节),
// 这套机制不支持弹出一个能接收自己鼠标事件的浮层。NSMenu 完全独立于父窗口的
// ignoresMouseEvents——弹出、多级子菜单、勾选态、键盘导航全部是 AppKit 免费给的,风险和工作量
// 都远小于在这套点击穿透架构里再搭一套"浮层自己的命中测试"。
//
// 写法照抄 MenuBar/MenuBarStatusMenu.swift(同一个仓库已有的两处 NSMenu 范本之一,另一处是
// MenuBar/DockMenu.swift):纯 target/action(NSMenuItem 不支持闭包)、每次弹出前
// menuNeedsUpdate 里整棵 removeAllItems() 重建(保证勾选态永远是最新的,菜单项十几个、重建
// 代价可以忽略)、autoenablesItems = false(这里每一项都常驻可点,没有需要变灰的场景)。
//
// 排法(04 章决策 60):最上面「歌词偏移」「字号」两行是嵌在菜单里的 − / + 控件,点了菜单不关、
// 可以连着调;下面依次是译文 / 读音 / 下一句,繁简 / 配色 / 位置,搜索歌词 / 更多设置,要署名的歌词最后还有两个署名链接。
//
// 同 MenuBarStatusMenu 的那条不变量:构建菜单时只读 AppSettings/PlaybackCoordinator,
// 不碰其它 `static let shared` 单例的构造路径——不过这个类本身就是
// LyricsOverlayWindowController 的属性,被弹出这一刻悬浮窗控制器早已存在,不存在"构建菜单时
// 意外把窗口建出来"这个风险,跟菜单栏那边要专门绕的坑不是同一个场景。
@MainActor
final class OverlayQuickSettingsMenu: NSObject, NSMenuDelegate {
    private let menu: NSMenu = {
        let menu = NSMenu()
        menu.autoenablesItems = false
        return menu
    }()

    override init() {
        super.init()
        menu.delegate = self
    }

    /// 在当前鼠标位置弹出——不需要把 SwiftUI 上报的按钮矩形换算成屏幕坐标,鼠标点击这一刻
    /// 本来就落在按钮上。
    func popUp() {
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild(menu)
    }

    // MARK: - 构建

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()
        let settings = AppSettings.shared

        // 这三项跟设置页「歌词显示 › 悬浮歌词」的「内容」浮层同名、同图标、写同一个值(悬浮歌词自己那份,
        // 不连带歌词窗口,见 04 章决策 42)。
        menu.addItem(toggle(L10n.t("译文"), symbol: "text.bubble",
                            on: settings.overlayShowTranslation,
                            action: #selector(toggleShowTranslation)))
        menu.addItem(toggle(L10n.t("读音"), symbol: "textformat.alt",
                            on: settings.overlayShowRomanization,
                            action: #selector(toggleShowRomanization)))
        menu.addItem(toggle(L10n.t("下一句"), symbol: "rectangle.grid.1x2",
                            on: settings.showNextLinePreview,
                            action: #selector(toggleNextLinePreview)))
        menu.addItem(.separator())

        // 「简繁转换」只在**这首歌的歌词真的会被转换**时才给("只有中文歌
        // 时才出现这个选项")。跟下面「搜索歌词…」按当前曲目决定显隐是同一个模式 —— 右键菜单
        // 本来就是上下文菜单,每次弹出都重建(见 menuNeedsUpdate)。
        //
        // 判据故意**不是**"这首歌是不是中文歌"(`Romanizer.songScript`),而是
        // `ChineseVariant.affects` —— 也就是 `converted(_:)` 自己用的那一个。理由见它的
        // 注释:按 songScript 判会在韩文歌含汉字时"隐藏了菜单、汉字却照转",而那正是
        // SettingsView 那条「只要它还在起作用,就一定看得见」要防的最坏状态。共用判据之后
        // **菜单显示 ⟺ 转换真的会发生**,所以这里不需要再加一条
        // 「|| 已经不是默认值」的兜底(设置页那条仍然需要,它的判据是粘性的、宽得多)。
        if LocalPlaybackSource.shared.currentLyricsSupportsChineseVariant {
            menu.addItem(submenu(L10n.t("繁简转换"), symbol: "character.bubble", menu: chineseVariantMenu(settings)))
        }
        // 「悬停时显示播放控制」不放这里:这个菜单只能从播放控制上的 ⚙ 打开,在这里关掉它,菜单自己也就打不开了。
        menu.addItem(submenu(L10n.t("主题"), symbol: "paintpalette", menu: colorThemeMenu(settings)))
        // 「位置」:自由 / 顶部居中 / 底部居中。放在这里是因为预设模式下
        // 想拖窗口只会得到一条「🔒 已固定为…，在 ⚙ 菜单里可改」+ 抖一下,用户下一步最可能就是想切模式 —— 就近给出口,
        // 不必去设置页翻「行为」浮层。写的是同一个 AppSettings 值,控制器订阅它自己落位。
        menu.addItem(submenu(L10n.t("位置"), symbol: "dock.rectangle", menu: placementMenu(settings)))
        menu.addItem(.separator())
        // 没歌在播时不给这一项——跟 LyricsWindowView 的「⋯」菜单同一条件
        // (`if !playback.title.isEmpty`),搜索面板本身就是按"当前播放的这首歌"算的,
        // 没有曲目信息搜什么都没意义。词只来自文字稿的(播客单集、听书)搜到了也不显示,同样不给。
        if !PlaybackCoordinator.shared.title.isEmpty, !PlaybackCoordinator.shared.currentTrackUsesTranscript {
            menu.addItem(action(L10n.t("搜索歌词…"), symbol: "magnifyingglass",
                               selector: #selector(searchLyrics)))
        }
        menu.addItem(action(L10n.t("更多设置…"), symbol: "gearshape",
                           selector: #selector(openMoreSettings)))
        // 要署名的歌词(LyricsCredit):悬浮歌词上那行署名点不到,两个链接放这里。
        if let credit = PlaybackCoordinator.shared.currentLyricsCredit {
            menu.addItem(.separator())
            for row in credit.rows {
                let item = makeItem(row.text, symbol: row.url == nil ? "person" : "link", selector: row.url == nil ? nil : #selector(openCreditLink))
                item.representedObject = row.url
                item.isEnabled = row.url != nil
                menu.addItem(item)
            }
        }

        // 最上面两行自己画,图标和标题要对齐系统画的那些项;有没有勾选列要等上面几项都放好才知道,所以最后才插进来。
        let column: MenuStepperRowView.IconColumn = menu.items.contains { $0.state == .on } ? .quickSettingsChecked : .quickSettings
        for (index, item) in [stepperItem(offsetRow(column)), stepperItem(fontSizeRow(column)), .separator()].enumerated() {
            menu.insertItem(item, at: index)
        }
    }

    /// 「简繁转换」子菜单——lyrimuse 是三态(不转换/简体/繁体),跟参考图里看起来的单行不一样,
    /// 三态放不进一个可勾选行,做成子菜单。三项都是取值,不配图标(「位置」同)。
    private func chineseVariantMenu(_ settings: AppSettings) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        let current = settings.lyricsChineseVariant
        m.addItem(toggle(L10n.t("不转换"), symbol: "", on: current == .off,
                         action: #selector(setChineseVariantOff)))
        m.addItem(toggle(L10n.t("简体"), symbol: "", on: current == .simplified,
                         action: #selector(setChineseVariantSimplified)))
        m.addItem(toggle(L10n.t("繁体"), symbol: "", on: current == .traditional,
                         action: #selector(setChineseVariantTraditional)))
        return m
    }

    /// 「位置」子菜单:三态,同「简繁转换」做成子菜单里的三个可勾选行。标签跟设置页那个分段控件
    /// 同一份(`OverlayPlacementSegmentedControl.label`),两处一个口径。
    private func placementMenu(_ settings: AppSettings) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        let current = settings.overlayPlacementMode
        m.addItem(toggle(OverlayPlacementSegmentedControl.label(for: .free), symbol: "", on: current == .free,
                         action: #selector(setPlacementFree)))
        m.addItem(toggle(OverlayPlacementSegmentedControl.label(for: .topCenter), symbol: "", on: current == .topCenter,
                         action: #selector(setPlacementTopCenter)))
        m.addItem(toggle(OverlayPlacementSegmentedControl.label(for: .bottomCenter), symbol: "",
                         on: current == .bottomCenter, action: #selector(setPlacementBottomCenter)))
        return m
    }

    /// 「主题」子菜单:内置主题 → 用户自存主题,每项左边一张四段色条。跟设置页「主题」预览卡
    /// 同一张清单、同一条选中判据(`ColorTheme.hasSameColors`,含两处「跟随封面」开关)。
    ///
    /// 这里不单独放「跟随封面」:它是「文字颜色」「未唱颜色」各自的取值(设置页「文字」浮层),一个菜单项
    /// 表达不了两处各自的开关;想回到跟随封面就选「默认」这类带跟随封面的主题。
    private func colorThemeMenu(_ settings: AppSettings) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        let current = ColorTheme.current(settings)
        for theme in ColorTheme.builtInPresets {
            m.addItem(colorThemeItem(theme, checked: theme.hasSameColors(as: current)))
        }
        if !settings.customColorThemes.isEmpty {
            m.addItem(.separator())
            for theme in settings.customColorThemes {
                m.addItem(colorThemeItem(theme, checked: theme.hasSameColors(as: current)))
            }
        }
        return m
    }

    /// 每个主题条目携带自己的 `ColorTheme`(NSMenuItem.representedObject)——不像别处的
    /// action 都是零参数的固定 selector,这里同一个 selector 要服务任意多个主题,只能靠
    /// representedObject 区分点的是哪一个。
    private func colorThemeItem(_ theme: ColorTheme, checked: Bool) -> NSMenuItem {
        let item = makeItem(theme.name, symbol: "", selector: #selector(applyColorTheme(_:)))
        item.representedObject = theme
        item.image = theme.swatchImage()
        // 两态就够,不用第三态(`.mixed` 那个短横是明确不要的)。
        item.state = checked ? .on : .off
        return item
    }

    private func offsetRow(_ column: MenuStepperRowView.IconColumn) -> MenuStepperRowView { .lyricsOffset(column: column) }

    /// 「字号」一行:悬浮歌词主歌词行字号,每下 ±2pt,范围跟设置页那根滑杆同一份(`overlayFontSizeRange`)。
    private func fontSizeRow(_ column: MenuStepperRowView.IconColumn) -> MenuStepperRowView {
        let range = AppSettings.overlayFontSizeRange
        return MenuStepperRowView(
            title: L10n.t("字号"),
            icon: "textformat.size",
            column: column,
            minus: ("textformat.size.smaller", L10n.t("缩小字号")),
            plus: ("textformat.size.larger", L10n.t("放大字号")),
            resetHelp: nil,
            state: AppSettings.shared.$fontSize
                .map { size in
                    MenuStepperRowView.State(text: "\(Int(size.rounded()))", canReset: false,
                                             canDecrease: size > range.lowerBound, canIncrease: size < range.upperBound)
                }
                .eraseToAnyPublisher(),
            onStep: { direction in
                let settings = AppSettings.shared
                let next = AppSettings.steppedOverlayFontSize(from: settings.fontSize, direction: direction)
                guard next != settings.fontSize else { return }
                settings.fontSize = next
            },
            onReset: nil)
    }

    private func stepperItem(_ view: MenuStepperRowView) -> NSMenuItem {
        let item = NSMenuItem()
        item.view = view
        return item
    }

    // MARK: - 菜单项工厂(同 MenuBarStatusMenu 的写法)

    private func makeItem(_ title: String, symbol: String, selector: Selector?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        item.isEnabled = true
        item.image = .menuIcon(symbol)
        item.showImageAlways()
        return item
    }

    private func action(_ title: String, symbol: String, selector: Selector) -> NSMenuItem {
        makeItem(title, symbol: symbol, selector: selector)
    }

    private func toggle(_ title: String, symbol: String, on: Bool, action: Selector) -> NSMenuItem {
        let item = makeItem(title, symbol: symbol, selector: action)
        item.state = on ? .on : .off
        return item
    }

    private func submenu(_ title: String, symbol: String, menu: NSMenu) -> NSMenuItem {
        let item = makeItem(title, symbol: symbol, selector: nil)
        item.submenu = menu
        return item
    }

    // MARK: - 动作

    @objc private func toggleNextLinePreview() {
        AppSettings.shared.showNextLinePreview.toggle()
    }

    /// 悬浮歌词自己那份译文,歌词窗口不跟着变。
    @objc private func toggleShowTranslation() {
        AppSettings.shared.overlayShowTranslation.toggle()
    }

    /// 同上,悬浮歌词自己那份读音。
    @objc private func toggleShowRomanization() {
        AppSettings.shared.overlayShowRomanization.toggle()
    }

    /// 中文繁简要双写(跟 SettingsView.swift 那个 Picker 完全一致):AppSettings 负责持久化,
    /// LocalPlaybackSource 负责让**当前正在播的这首歌**立刻按新设置重新解析——只写前者的话
    /// 要等切下一首歌才会生效,像是这一项点了没反应。
    private func setChineseVariant(_ variant: ChineseVariant) {
        AppSettings.shared.lyricsChineseVariant = variant
        LocalPlaybackSource.shared.chineseVariant = variant
    }
    @objc private func setChineseVariantOff() { setChineseVariant(.off) }
    @objc private func setChineseVariantSimplified() { setChineseVariant(.simplified) }
    @objc private func setChineseVariantTraditional() { setChineseVariant(.traditional) }

    // 位置模式只写 AppSettings:控制器订阅它自己落位、视图订阅它切贴顶/贴底,这里不用再调谁。
    @objc private func setPlacementFree() { AppSettings.shared.overlayPlacementMode = .free }
    @objc private func setPlacementTopCenter() { AppSettings.shared.overlayPlacementMode = .topCenter }
    @objc private func setPlacementBottomCenter() { AppSettings.shared.overlayPlacementMode = .bottomCenter }

    @objc private func applyColorTheme(_ sender: NSMenuItem) {
        guard let theme = sender.representedObject as? ColorTheme else { return }
        theme.applyKeepingUnsaved(to: AppSettings.shared)
    }

    /// 「搜索歌词…」——**不**跟 ⤢ 共用「展开到歌词窗口」那个入口:点了只弹
    /// 搜索页面本身,不需要连带拉起完整的歌词窗口。走它自己独立的一扇
    /// `Window(id: "lyrics-quick-search")`(`LyricsQuickSearchWindow`,App.swift),
    /// 曲目快照/写回逻辑全在那扇窗口自己的 `.task` 里,这里只管把窗口叫出来。
    @objc private func searchLyrics() {
        AppActions.shared.openLyricsQuickSearch?()
    }

    @objc private func openCreditLink(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        LyricsSourceLinkOpener.open(url)
    }

    /// 「更多设置…」——跳到设置页「悬浮歌词」子段,照抄
    /// MenuBar/MenuBarPanelQuickSettings.swift 的「全部设置…」那三行:先把
    /// LyricsSurface.appearanceSectionStorageKey 写成 .overlay 对应的值(设置页那边是
    /// @AppStorage,窗口已经开着也会立刻跟着翻),再请求侧边栏停在「歌词显示」分类,最后
    /// 才真正打开设置窗口。
    @objc private func openMoreSettings() {
        UserDefaults.standard.set(LyricsSurface.overlay.appearanceSectionRawValue,
                                  forKey: LyricsSurface.appearanceSectionStorageKey)
        AppActions.shared.requestSettings(.tab(.appearance))
        AppActions.shared.openSettings?()
    }
}

/// 菜单里一行「标题  [−] 数值 [+] ↺」。−/+ 是 NSButton,点击由按钮自己收走,NSMenu 不当它选中了一项,所以菜单不关、
/// 可以连着调。数值订阅外面给的 `state`:菜单开着时主线程跑在 event tracking 模式,@Published 的 sink 是同步回调,
/// 不经 runloop 调度,照样实时刷新。每次弹出整棵重建,这一行跟着菜单项一起释放、订阅随之取消。
@MainActor
final class MenuStepperRowView: NSView {
    struct State {
        var text: String
        var canReset: Bool
        var canDecrease = true
        var canIncrease = true
    }

    /// 图标和标题摆在哪:要跟同一个菜单里系统画的那些项对齐。系统按菜单里最宽的那枚图标定图标列的宽,有打勾的项时整体再往右让出
    /// 勾选列,所以各个菜单不一样(macOS 27 上实测)。改了菜单里的图标要重新量。
    struct IconColumn {
        /// 图标的中线离左边多远。
        let iconCenter: CGFloat
        /// 标题离左边多远。
        let titleInset: CGFloat

        /// 菜单栏右键菜单的顶层,没有打勾的项。
        static let statusMenu = IconColumn(iconCenter: 22.5, titleInset: 37)
        /// ⚙ 菜单,译文、读音、下一句都没打勾。最宽的是「读音」那枚。
        static let quickSettings = IconColumn(iconCenter: 23, titleInset: 38)
        /// ⚙ 菜单,那三项里有打勾的。
        static let quickSettingsChecked = IconColumn(iconCenter: 37, titleInset: 52)
    }

    private let iconView: NSImageView
    private let titleLabel: NSTextField
    private let valueLabel = NSTextField(labelWithString: "")
    private let minusButton: MenuStepButton
    private let plusButton: MenuStepButton
    private let resetButton: MenuStepButton
    private let onStep: (Int) -> Void
    private let onReset: (() -> Void)?
    private var subscription: AnyCancellable?

    /// `minus` / `plus`:SF Symbol 名 + 悬停提示(也是读屏标签)。`resetHelp` 为 nil 时没有归零键,位置仍空出来,
    /// 两行的 − / + 上下对齐。`icon`:标题前面的 SF Symbol;它和标题的位置见 `IconColumn`。
    init(title: String, icon: String, column: IconColumn, minus: (symbol: String, help: String),
         plus: (symbol: String, help: String), resetHelp: String?, state: AnyPublisher<State, Never>,
         onStep: @escaping (Int) -> Void, onReset: (() -> Void)?) {
        self.onStep = onStep
        self.onReset = onReset
        titleLabel = NSTextField(labelWithString: title)
        minusButton = MenuStepButton(symbol: minus.symbol, help: minus.help, filled: true)
        plusButton = MenuStepButton(symbol: plus.symbol, help: plus.help, filled: true)
        resetButton = MenuStepButton(symbol: "arrow.counterclockwise", help: resetHelp, filled: false)
        iconView = NSImageView(image: .menuIcon(icon, pointSize: Self.iconPointSize) ?? NSImage())
        // 宽度按标题算:定死 260 时按钮区占掉 158,英文「Lyrics Offset」被截成「Lyrics Off…」,读起来像「歌词已关」。
        // 菜单会撑到最宽那一项,这里只保证标题放得下。
        let titleWidth = ceil((title as NSString).size(withAttributes: [.font: NSFont.menuFont(ofSize: 0)]).width)
        let width = max(260, column.titleInset + titleWidth + 12 + Self.controlsWidth)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 30))
        autoresizingMask = [.width]

        titleLabel.font = .menuFont(ofSize: 0)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        valueLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        valueLabel.alignment = .center
        valueLabel.textColor = .labelColor
        valueLabel.lineBreakMode = .byClipping

        minusButton.target = self
        minusButton.action = #selector(stepDown)
        plusButton.target = self
        plusButton.action = #selector(stepUp)
        resetButton.target = self
        resetButton.action = #selector(reset)
        resetButton.isHidden = true

        let views: [NSView] = [iconView, titleLabel, minusButton, valueLabel, plusButton, resetButton]
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // 数值定宽:「0.0s」变「+10.5s」时两侧按钮不跟着挪。
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: leadingAnchor, constant: column.iconCenter),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: column.titleInset),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            minusButton.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 12),
            minusButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            minusButton.widthAnchor.constraint(equalToConstant: 30),
            minusButton.heightAnchor.constraint(equalToConstant: 22),
            valueLabel.leadingAnchor.constraint(equalTo: minusButton.trailingAnchor, constant: 4),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            valueLabel.widthAnchor.constraint(equalToConstant: 54),
            plusButton.leadingAnchor.constraint(equalTo: valueLabel.trailingAnchor, constant: 4),
            plusButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            plusButton.widthAnchor.constraint(equalToConstant: 30),
            plusButton.heightAnchor.constraint(equalToConstant: 22),
            resetButton.leadingAnchor.constraint(equalTo: plusButton.trailingAnchor, constant: 4),
            resetButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            resetButton.widthAnchor.constraint(equalToConstant: 22),
            resetButton.heightAnchor.constraint(equalToConstant: 22),
            resetButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ])

        subscription = state.sink { [weak self] in self?.apply($0) }
    }

    /// macOS 27 的菜单把图标缩小一号画,这一行自己画的跟着小一号,不然比别的项大一圈。
    private static let iconPointSize: CGFloat = {
        if #available(macOS 27.0, *) { return 11 }
        return 14
    }()

    /// 标题右边那一截(间距 + − / 数值 / ＋ / 归零 + 右边距)的宽度,跟下面的约束一一对应。
    private static let controlsWidth: CGFloat = 30 + 4 + 54 + 4 + 30 + 4 + 22 + 10

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func apply(_ state: State) {
        valueLabel.stringValue = state.text
        resetButton.isHidden = onReset == nil || !state.canReset
        minusButton.isEnabled = state.canDecrease
        plusButton.isEnabled = state.canIncrease
        // 两头都调不了 = 这一行此刻没有对象,整行一起变灰。
        let usable = state.canDecrease || state.canIncrease
        titleLabel.textColor = usable ? .labelColor : .disabledControlTextColor
        valueLabel.textColor = titleLabel.textColor
        iconView.contentTintColor = titleLabel.textColor
    }

    @objc private func stepDown() { onStep(-1) }
    @objc private func stepUp() { onStep(1) }
    @objc private func reset() { onReset?() }
}

/// 菜单里那一行的 − / + / ↺。菜单开着时系统不给按钮画悬停态,这里自己画:指针移上去底色加深、按下再深一档,
/// 跟菜单项的高亮一样告诉人「这里能点」。底色用 labelColor 调透明度,浅色深色菜单各自深一档、浅一档。
@MainActor
final class MenuStepButton: NSButton {
    /// true:平时就带一层浅底(− / +);false:平时透明、只在悬停和按下时出底(↺)。
    private let filled: Bool
    private var hoverArea: NSTrackingArea?
    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            updateTint()
            needsDisplay = true
        }
    }

    init(symbol: String, help: String?, filled: Bool) {
        self.filled = filled
        super.init(frame: .zero)
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: help)?.withSymbolConfiguration(config)
        imagePosition = .imageOnly
        isBordered = false
        toolTip = help
        updateTint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }

    // 只放图标的无边框按钮会把 SF Symbol 自带的对齐边距当成自己的,约束管的是扣掉边距之后的那块:
    // minus 和 plus 两枚符号的边距不同,同样 30×22 的约束画出来一矮一高。归零后约束多大底色就多大。
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    // ↺ 平时是次要色,指针移上去换成正文色;− / + 一直是正文色,变灰交给 NSButton 自己的禁用态。
    private func updateTint() {
        contentTintColor = filled || hovering ? .labelColor : .secondaryLabelColor
    }

    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat
        if !isEnabled {
            alpha = filled ? 0.04 : 0
        } else if cell?.isHighlighted == true {
            alpha = 0.24
        } else if hovering {
            alpha = 0.16
        } else {
            alpha = filled ? 0.07 : 0
        }
        if alpha > 0 {
            NSColor.labelColor.withAlphaComponent(alpha).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
        super.draw(dirtyRect)
    }
}

extension MenuStepperRowView {
    /// 「歌词偏移」一行,⚙ 菜单和菜单栏右键菜单共用:值是**这首歌**那一部分(同灵动岛的偏移控件,不含设置里的
    /// 全局基准),− 延后、+ 提前,步长读设置里的「步长」;不为 0 时右边出 ↺ 归零。没有歌词可调时(`offersLyricsTimeline`,
    /// 跟菜单栏面板、灵动岛同一条规则)整行变灰、点不动。
    static func lyricsOffset(column: IconColumn) -> MenuStepperRowView {
        let seconds = AppSettings.stepSeconds(ms: AppSettings.shared.lyricsOffsetStepMs)
        return MenuStepperRowView(
            title: L10n.t("歌词偏移"),
            icon: "timer",
            column: column,
            minus: ("minus", "\(L10n.t("延后")) \(seconds)"),
            plus: ("plus", "\(L10n.t("提前")) \(seconds)"),
            resetHelp: L10n.t("重置"),
            state: PlaybackCoordinator.shared.$trackLyricsOffsetMs
                .combineLatest(PlaybackCoordinator.shared.offersLyricsTimeline)
                .map { ms, usable in
                    MenuStepperRowView.State(text: "\(AppSettings.signedSeconds(ms: ms))s", canReset: usable && ms != 0,
                                             canDecrease: usable, canIncrease: usable)
                }
                .eraseToAnyPublisher(),
            onStep: { direction in
                _ = PlaybackCoordinator.shared.nudgeLyricsOffset(by: direction * AppSettings.shared.lyricsOffsetStepMs)
            },
            onReset: { PlaybackCoordinator.shared.resetLyricsOffset() })
    }
}
