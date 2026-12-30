import AppKit
import Combine
import LyrimuseCore

/// 触控栏「更多」那一页的几项(Core `TouchBarMorePage`):返回、播放进度(占满整条时两边带时间)、歌词校准、喜欢、随机、循环、音量。放哪几项、每项的状态
/// 都跟灵动岛展开区读同一份播放状态(`PlaybackCoordinator`),动作也走同一组入口。换页由 `TouchBarLyricsController`
/// 管,这里只建键、刷新状态,有操作时叫 `onInteraction`(重新计「没有操作多久回到歌词」),这一页显示着、放哪几项
/// 变了时叫 `onItemsChanged`(控制器重排这一页)。
///
/// 每颗键定宽 `TouchBarMorePage.keyWidth`、滑杆能缩到 `TouchBarMorePage.minimumWidth` 算的那么窄,七项在不占满整条时
/// 也放得下。显示优先级:时间最低、进度次低、音量再高一档、返回最高:系统放不下时把最低的那一档整档藏掉,进度和音量不能同一档,
/// 不然两条一起没(17 章决策 48、62)。
@MainActor
final class TouchBarMorePageBar {
    private enum ID {
        static let back = NSTouchBarItem.Identifier("me.yudaotor.lyrimuse.touchbar.more.back")
        static let progress = NSTouchBarItem.Identifier("me.yudaotor.lyrimuse.touchbar.more.progress")
        static let elapsed = NSTouchBarItem.Identifier("me.yudaotor.lyrimuse.touchbar.more.elapsed")
        static let remaining = NSTouchBarItem.Identifier("me.yudaotor.lyrimuse.touchbar.more.remaining")
        static let offset = NSTouchBarItem.Identifier("me.yudaotor.lyrimuse.touchbar.more.offset")
        static let favorite = NSTouchBarItem.Identifier("me.yudaotor.lyrimuse.touchbar.more.favorite")
        static let shuffle = NSTouchBarItem.Identifier("me.yudaotor.lyrimuse.touchbar.more.shuffle")
        static let `repeat` = NSTouchBarItem.Identifier("me.yudaotor.lyrimuse.touchbar.more.repeat")
        static let volume = NSTouchBarItem.Identifier("me.yudaotor.lyrimuse.touchbar.more.volume")
    }

    var onInteraction: () -> Void = {}
    var onBack: () -> Void = {}
    var onItemsChanged: () -> Void = {}

    private var cache: [NSTouchBarItem.Identifier: NSTouchBarItem] = [:]
    /// 这一页此刻排着的几项(`identifiers()` 记下),状态变了跟它比,不一样才重排。
    private var shown: [TouchBarMorePage.Item] = []
    /// 这一页此刻显示着没有(`setActive`):没显示时状态变了不重排、不跟进度。
    private var active = false
    /// 调试深链 `debug/touchbar-more?items=all`:七项全放,不看播放器支持哪几项;离开这一页时清掉。
    var forcesAllItems = false
    /// 这一页摆在占满整条的展开条里没有、左端有没有自己的 esc 键(控制器排这一页之前给):决定放不放时间。
    var placement = (fullWidth: false, escapeKey: false)
    /// 用户最近一次拖音量的时刻:拖着的时候不拿回读的值去盖滑杆。
    private var lastVolumeDrag: Date = .distantPast
    /// 进度和时间:这一页显示着、在放、屏幕也看得见时每 `progressTickSeconds` 跟一次播放位置(`syncProgressTimer`);拖着的时候(和松手后一小会儿)不去盖滑杆,
    /// 松手 `seekSettleSeconds` 之后才发一次跳转(拖动时滑杆连着报值,每一下都跳会连发几十条指令)。
    private var progressTimer: Timer?
    private var lastProgressDrag: Date = .distantPast
    private var pendingSeek: DispatchWorkItem?
    private static let progressTickSeconds: TimeInterval = 0.5
    private static let seekSettleSeconds: TimeInterval = 0.3
    /// 进度的显示优先级:比音量(`.low`)再低一档,放不下时先藏进度、留着音量。
    private static let progressPriority = NSTouchBarItem.Priority(rawValue: NSTouchBarItem.Priority.low.rawValue - 1)
    /// 时间再低一档:万一系统给的宽比估的窄,先没的是时间,不挤掉别的键。
    private static let timePriority = NSTouchBarItem.Priority(rawValue: NSTouchBarItem.Priority.low.rawValue - 2)
    private lazy var progressItem: NSSliderTouchBarItem = {
        let item = NSSliderTouchBarItem(identifier: ID.progress)
        item.slider.minValue = 0
        item.slider.maxValue = 1
        item.target = self
        item.action = #selector(progressChanged(_:))
        item.minimumSliderWidth = CGFloat(TouchBarMorePage.progressMinWidth)
        item.maximumSliderWidth = 260
        item.visibilityPriority = Self.progressPriority
        Self.letSliderShrink(item)
        return item
    }()
    private let elapsedLabel = TouchBarMorePageBar.timeLabel()
    private let remainingLabel = TouchBarMorePageBar.timeLabel()
    private lazy var timeWidths = [elapsedLabel, remainingLabel].map { $0.widthAnchor.constraint(equalToConstant: 0) }

    private lazy var offsetLabel: NSTextField = {
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(equalToConstant: CGFloat(TouchBarMorePage.offsetReadoutWidth)).isActive = true
        return label
    }()
    private lazy var backButton: NSButton = {
        let image = (NSImage(named: NSImage.touchBarGoBackTemplateName)?.copy() as? NSImage) ?? NSImage()
        let button = NSButton(image: image, target: self, action: #selector(backTapped))
        Self.fixWidth(button)
        return button
    }()
    private lazy var delayButton = Self.button(symbol: "minus", target: self, action: #selector(delayTapped))
    private lazy var advanceButton = Self.button(symbol: "plus", target: self, action: #selector(advanceTapped))
    private lazy var favoriteButton = Self.button(symbol: "heart", target: self, action: #selector(favoriteTapped))
    private lazy var shuffleButton = Self.button(symbol: "shuffle", target: self, action: #selector(shuffleTapped))
    private lazy var repeatButton = Self.button(symbol: "repeat", target: self, action: #selector(repeatTapped))
    private lazy var volumeItem: NSSliderTouchBarItem = {
        let item = NSSliderTouchBarItem(identifier: ID.volume)
        item.slider.minValue = 0
        item.slider.maxValue = 100
        item.target = self
        item.action = #selector(volumeChanged(_:))
        item.minimumSliderWidth = CGFloat(TouchBarMorePage.volumeMinWidth)
        item.maximumSliderWidth = 200
        item.visibilityPriority = .low
        Self.letSliderShrink(item)
        if let low = NSImage(systemSymbolName: "speaker.fill", accessibilityDescription: nil) {
            item.minimumValueAccessory = NSSliderAccessory(image: low)
        }
        if let high = NSImage(systemSymbolName: "speaker.wave.3.fill", accessibilityDescription: nil) {
            item.maximumValueAccessory = NSSliderAccessory(image: high)
        }
        return item
    }()

    init() {
        NSLayoutConstraint.activate(timeWidths)
        applyLabels()
    }

    /// 旁白读的名字,都在这里设:建的时候一次,换界面语言时控制器再叫一次。喜欢那颗的名字跟着状态走,在 `refreshStates`。
    func applyLabels() {
        backButton.setAccessibilityLabel(L10n.t("返回"))
        progressItem.customizationLabel = L10n.t("播放进度")
        progressItem.slider.setAccessibilityLabel(L10n.t("播放进度"))
        elapsedLabel.setAccessibilityLabel(L10n.t("已播时长"))
        remainingLabel.setAccessibilityLabel(L10n.t("剩余时长"))
        delayButton.setAccessibilityLabel(L10n.t("延后"))
        advanceButton.setAccessibilityLabel(L10n.t("提前"))
        shuffleButton.setAccessibilityLabel(L10n.t("随机播放"))
        repeatButton.setAccessibilityLabel(L10n.t("循环播放"))
        volumeItem.customizationLabel = L10n.t("音量")
        volumeItem.slider.setAccessibilityLabel(L10n.t("音量"))
    }

    /// 除了返回还有没有别的项。
    var hasActions: Bool { TouchBarMorePage.offersActions(currentItems()) }

    /// `hasActions` 的变化,决定「⋯」键放不放:先报此刻的;有了当场报,没了等 `TouchBarMorePage.emptySettleMs` 还是没有才报。
    func offersActions() -> AnyPublisher<Bool, Never> {
        let initial = hasActions
        return Self.itemSignals()
            .receive(on: DispatchQueue.main)
            .map { [weak self] in self?.hasActions ?? false }
            .prepend(initial)
            .removeDuplicates()
            .map { has in
                has ? Just(true).eraseToAnyPublisher()
                    : Just(false).delay(for: .milliseconds(TouchBarMorePage.emptySettleMs), scheduler: DispatchQueue.main)
                        .eraseToAnyPublisher()
            }
            .switchToLatest()
            .prepend(initial)
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    /// 此刻这一页该放哪几项,并记下来。
    func identifiers() -> [NSTouchBarItem.Identifier] {
        shown = currentItems()
        return shown.map(Self.identifier(for:))
    }

    private func currentItems() -> [TouchBarMorePage.Item] {
        let items: [TouchBarMorePage.Item]
        if forcesAllItems {
            items = TouchBarMorePage.items(hasDuration: true, offersOffset: true, supportsFavorite: true, canShuffle: true,
                                           canRepeat: true, supportsVolume: true)
        } else {
            let p = PlaybackCoordinator.shared
            items = TouchBarMorePage.items(hasDuration: (p.currentDurationMs ?? 0) > 0,
                                           offersOffset: Self.offersOffset(p),
                                           supportsFavorite: p.isFavorited != nil,
                                           canShuffle: p.playbackModeOptions.contains(.shuffle),
                                           canRepeat: p.playbackModeOptions.canRepeat,
                                           supportsVolume: p.soundVolume != nil)
        }
        return TouchBarMorePage.addingTimes(to: items, durationMs: durationMs, fullWidth: placement.fullWidth,
                                            escapeKey: placement.escapeKey)
    }

    /// 有曲目、也有歌词时间轴可调(`LyricsLineDisplay.offersTimelineControls`,同灵动岛和两处菜单)。没有曲目时那条规则仍算有,
    /// 所以另看歌名。
    private static func offersOffset(_ p: PlaybackCoordinator) -> Bool {
        !p.title.isEmpty && LyricsLineDisplay.offersTimelineControls(
            isAdBreak: p.isCurrentTrackAdBreak, isRadioTalk: p.isRadioTalkBreak,
            isInstrumental: p.isCurrentTrackInstrumental, hasNoLyrics: p.currentTrackHasNoLyrics)
    }

    /// 这首的时长;七项全放而此刻没有曲目时按 9 分 59 秒排版。
    private var durationMs: Int {
        let known = PlaybackCoordinator.shared.currentDurationMs ?? 0
        return known > 0 || !forcesAllItems ? known : 599_000
    }

    private static func identifier(for item: TouchBarMorePage.Item) -> NSTouchBarItem.Identifier {
        switch item {
        case .back: return ID.back
        case .progress: return ID.progress
        case .elapsed: return ID.elapsed
        case .remaining: return ID.remaining
        case .offset: return ID.offset
        case .favorite: return ID.favorite
        case .shuffle: return ID.shuffle
        case .repeat: return ID.repeat
        case .volume: return ID.volume
        }
    }

    /// 喜欢、播放模式、音量、这首的偏移一变就刷新这一页;放哪几项变了交给控制器重排。`receive(on:)` 推到下一拍再读:
    /// @Published 在 willSet 时发布,当场回读还是旧值。
    func observations() -> [AnyCancellable] {
        let p = PlaybackCoordinator.shared
        return [
            Publishers.Merge3(Self.itemSignals(), TouchBarLyricsCell.signal(p.$playbackMode),
                              TouchBarLyricsCell.signal(p.$trackLyricsOffsetMs))
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.stateChanged() },
            // 暂停时没有定时器,停在哪、拖到哪靠这几条跟;屏幕重新看得见时当场跟上。
            Publishers.MergeMany(TouchBarLyricsCell.signal(p.$isPlayingNow), TouchBarLyricsCell.signal(p.$anchor),
                                 TouchBarLyricsCell.signal(p.$pausedPositionMs),
                                 TouchBarLyricsCell.signal(ScreenVisibility.shared.changes))
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.positionChanged() },
        ]
    }

    /// 放哪几项看的那几样变了(`currentItems`)。
    private static func itemSignals() -> AnyPublisher<Void, Never> {
        let p = PlaybackCoordinator.shared
        return Publishers.MergeMany(TouchBarLyricsCell.signal(p.$isFavorited), TouchBarLyricsCell.signal(p.$playbackModeOptions),
                                    TouchBarLyricsCell.signal(p.$soundVolume), TouchBarLyricsCell.signal(p.$currentDurationMs),
                                    TouchBarLyricsCell.signal(p.offersLyricsTimeline), TouchBarLyricsCell.signal(p.$title))
            .eraseToAnyPublisher()
    }

    private func stateChanged() {
        guard active else { return }
        refreshStates()
        if currentItems() != shown { onItemsChanged() }
    }

    private func positionChanged() {
        guard active else { return }
        refreshProgress()
        syncProgressTimer()
    }

    /// 各项的样子跟着此刻的状态:偏移读数、心是不是实心、随机 / 循环亮没亮、音量。
    func refreshStates() {
        let p = PlaybackCoordinator.shared
        offsetLabel.stringValue = "\(L10n.t("歌词")) \(AppSettings.signedSeconds(ms: p.trackLyricsOffsetMs))s"
        let favorited = p.isFavorited == true
        favoriteButton.image = Self.symbol(favorited ? "heart.fill" : "heart")
        favoriteButton.setAccessibilityLabel(favorited ? L10n.t("取消喜欢") : L10n.t("喜欢"))
        let mode = p.playbackMode ?? .list
        Self.setActive(shuffleButton, mode == .shuffle)
        Self.setActive(repeatButton, mode == .repeatOne || mode == .repeatAll)
        repeatButton.image = Self.symbol(mode == .repeatOne ? "repeat.1" : "repeat")
        if let volume = p.soundVolume, Date().timeIntervalSince(lastVolumeDrag) > 1.5 {
            volumeItem.slider.doubleValue = Double(volume)
        }
        refreshProgress()
    }

    /// 这一页显示着 / 离开了。
    func setActive(_ active: Bool) {
        self.active = active
        if active { refreshProgress() } else { forcesAllItems = false }
        syncProgressTimer()
    }

    /// 调试读数:跟进度的定时器此刻在不在跑。
    var followsProgress: Bool { progressTimer != nil }

    /// 这一页显示着、在放、屏幕看得见时才每 `progressTickSeconds` 跟一次播放位置。
    private func syncProgressTimer() {
        let wanted = active && PlaybackCoordinator.shared.isPlayingNow && !ScreenVisibility.shared.isHidden
        guard wanted != (progressTimer != nil) else { return }
        progressTimer?.invalidate()
        progressTimer = nil
        guard wanted else { return }
        let timer = Timer(timeInterval: Self.progressTickSeconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshProgress() }
        }
        RunLoop.main.add(timer, forMode: .common)
        progressTimer = timer
    }

    /// 进度滑杆和时间跟着播放位置(锚点外推 ?? 暂停冻结的位置,不叠歌词偏移,同灵动岛的进度条);播放器不接受跳转时只显示、
    /// 不能拖(`PlaybackCoordinator.acceptsSeek`)。
    private func refreshProgress() {
        let p = PlaybackCoordinator.shared
        progressItem.slider.isEnabled = p.acceptsSeek
        let timeWidth = CGFloat(TouchBarMorePage.timeLabelWidth(durationMs: durationMs))
        for constraint in timeWidths where constraint.constant != timeWidth { constraint.constant = timeWidth }
        guard let duration = p.currentDurationMs, duration > 0,
              Date().timeIntervalSince(lastProgressDrag) > 1.5 else { return }
        let position = p.anchor?.extrapolatedPositionMs(now: Date()) ?? p.pausedPositionMs ?? 0
        progressItem.slider.doubleValue = min(1, max(0, Double(position) / Double(duration)))
        let times = TouchBarMorePage.timeTexts(positionMs: position, durationMs: duration)
        if elapsedLabel.stringValue != times.elapsed { elapsedLabel.stringValue = times.elapsed }
        if remainingLabel.stringValue != times.remaining { remainingLabel.stringValue = times.remaining }
    }

    func makeItem(for identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        if let cached = cache[identifier] { return cached }
        let item: NSTouchBarItem
        switch identifier {
        case ID.back:
            let custom = NSCustomTouchBarItem(identifier: identifier)
            custom.view = backButton
            custom.visibilityPriority = .high
            item = custom
        case ID.progress:
            item = progressItem
        case ID.elapsed, ID.remaining:
            let custom = NSCustomTouchBarItem(identifier: identifier)
            custom.view = identifier == ID.elapsed ? elapsedLabel : remainingLabel
            custom.visibilityPriority = Self.timePriority
            item = custom
        case ID.offset:
            let custom = NSCustomTouchBarItem(identifier: identifier)
            let stack = NSStackView(views: [delayButton, offsetLabel, advanceButton])
            stack.spacing = CGFloat(TouchBarMorePage.offsetStackSpacing)
            custom.view = stack
            item = custom
        case ID.favorite:
            let custom = NSCustomTouchBarItem(identifier: identifier)
            custom.view = favoriteButton
            item = custom
        case ID.shuffle:
            let custom = NSCustomTouchBarItem(identifier: identifier)
            custom.view = shuffleButton
            item = custom
        case ID.repeat:
            let custom = NSCustomTouchBarItem(identifier: identifier)
            custom.view = repeatButton
            item = custom
        case ID.volume:
            item = volumeItem
        default:
            return nil
        }
        cache[identifier] = item
        return item
    }

    // MARK: - 动作(同灵动岛展开区那几颗键)

    @objc private func backTapped() {
        onBack()
    }

    @objc private func delayTapped() {
        _ = PlaybackCoordinator.shared.nudgeLyricsOffset(by: -AppSettings.shared.lyricsOffsetStepMs)
        onInteraction()
    }

    @objc private func advanceTapped() {
        _ = PlaybackCoordinator.shared.nudgeLyricsOffset(by: AppSettings.shared.lyricsOffsetStepMs)
        onInteraction()
    }

    @objc private func favoriteTapped() {
        PlaybackCoordinator.shared.toggleFavorited()
        onInteraction()
    }

    /// 随机:点亮 = shuffle,再点回列表;跟循环键互斥(同灵动岛 `shuffleButton`)。
    @objc private func shuffleTapped() {
        let mode = PlaybackCoordinator.shared.playbackMode ?? .list
        PlaybackCoordinator.shared.setPlaybackMode(mode == .shuffle ? .list : .shuffle)
        onInteraction()
    }

    /// 循环:关 → 列表循环 → 单曲循环 → 关,播放器够不到的那一档跳过(同灵动岛 `repeatButton`)。
    @objc private func repeatTapped() {
        let p = PlaybackCoordinator.shared
        let mode = p.playbackMode ?? .list
        p.setPlaybackMode(mode.nextRepeat(allowsRepeatOne: p.playbackModeOptions.contains(.repeatOne),
                                          allowsRepeatAll: p.playbackModeOptions.contains(.repeatAll)))
        onInteraction()
    }

    @objc private func progressChanged(_ sender: NSSliderTouchBarItem) {
        lastProgressDrag = Date()
        onInteraction()
        guard let duration = PlaybackCoordinator.shared.currentDurationMs, duration > 0 else { return }
        let target = Int(sender.slider.doubleValue * Double(duration))
        pendingSeek?.cancel()
        let work = DispatchWorkItem { PlaybackCoordinator.shared.seek(toMs: target) }
        pendingSeek = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.seekSettleSeconds, execute: work)
    }

    @objc private func volumeChanged(_ sender: NSSliderTouchBarItem) {
        lastVolumeDrag = Date()
        PlaybackCoordinator.shared.setVolume(Int(sender.slider.doubleValue.rounded()))
        onInteraction()
    }

    // MARK: - 样子

    private static func symbol(_ name: String) -> NSImage {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        return image?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .regular))
            ?? image ?? NSImage()
    }

    private static func timeLabel() -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private static func button(symbol name: String, target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(image: symbol(name), target: target, action: action)
        fixWidth(button)
        return button
    }

    /// 滑杆的横向抗压降到最低,只由 `minimumSliderWidth` 兜底:新系统上滑杆按自然宽度(约 100pt)抗压
    /// (macOS 27 离屏排版实测),设了更小的最窄宽度也缩不下去。
    private static func letSliderShrink(_ item: NSSliderTouchBarItem) {
        item.slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    private static func fixWidth(_ button: NSButton) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: CGFloat(TouchBarMorePage.keyWidth)).isActive = true
    }

    /// 随机 / 循环点亮时键底换成强调色,熄灭时用触控栏默认的灰底。
    private static func setActive(_ button: NSButton, _ active: Bool) {
        button.bezelColor = active ? .controlAccentColor : nil
        button.setAccessibilitySelected(active)
    }
}
