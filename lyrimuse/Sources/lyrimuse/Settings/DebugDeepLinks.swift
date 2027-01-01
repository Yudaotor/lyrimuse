import AppKit
import CryptoKit
import LyrimuseCore
import LyrimuseOrnament
import os

/// `lyrimuse://debug/…`:本机验证时不打扰用户的几样工具(状态快照、窗口快照、记下 / 恢复、模拟播放、喜欢与音量、关掉一条来源)。见 14 章决策 98。
///
/// **只在本机偏好 `debug:deepLinks` 为真时执行**(`defaults write me.yudaotor.lyrimuse debug:deepLinks -bool true`):
/// 任何网页都能拉起 `lyrimuse://`,而这里会把正在听什么、开着哪些窗口写到盘上,还能关窗、改开关。网页改不了本机偏好;
/// 键不带 `np:` 前缀,导出配置不会把它带到别的机器上(ConfigPortability 只导 `np:` / `KeyboardShortcuts_`)。
///
/// 输出都写在 `~/Library/Caches/<bundle id>/debug/`,不碰数据目录里的用户数据。
@MainActor
enum DebugDeepLinks {
    static let enabledKey = "debug:deepLinks"
    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "deep-link")

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    /// `debug/settings-search` 的搜索词,设置窗口收到后按搜索结果的第一条跳过去。
    static let settingsSearchNotification = Notification.Name("lyrimuse.debug.settingsSearch")
    /// `debug/lyrics-writeback` 的步骤(open / confirm / cancel),歌词管理收到后对正显示的那首照做。
    static let lyricsWritebackNotification = Notification.Name("lyrimuse.debug.lyricsWriteback")
    /// `debug/hover-note` 的匹配文字(空串 = 收回),悬停气泡收到后按自己的说明文案比对。
    static let hoverNoteNotification = Notification.Name("lyrimuse.debug.hoverNote")
    /// 最近一次 `debug/hover-note` 的匹配文字,晚于它出现的气泡锚点挂载时也按它比对。
    static var hoverNoteQuery = ""
    /// `debug/force-hover` 改了强制悬停的样式,玻璃悬停按钮收到后按 `forcedHoverStyle` 重比一次自己的样式。
    static let forceHoverNotification = Notification.Name("lyrimuse.debug.forceHover")
    /// 最近一次 `debug/force-hover` 的样式(nil = 不强制),晚于它挂上的按钮也照它画。
    static var forcedHoverStyle: LyrimuseDeepLink.ForcedHoverStyle?
    /// `debug/notch-popover`:object 是浮层名(String,nil = 收起),灵动岛编辑台收到后从工具栏打开那个浮层。
    static let notchPopoverNotification = Notification.Name("lyrimuse.debug.notchPopover")
    static let menuBarPopoverNotification = Notification.Name("lyrimuse.debug.menuBarPopover")
    /// `debug/player-variants`:object 是播放器 rawValue(String,nil = 收起),设置「音乐 App」网格收到后打开那一格的版本浮层。
    static let playerVariantsNotification = Notification.Name("lyrimuse.debug.playerVariants")
    /// `debug/player-version-popover` 的开合和翻页:object 是 bundle id(String,nil = 收起),userInfo 的 `action` 是 `open`(网格收)
    /// 或 `feedback`(开着的浮层收)。
    static let playerVersionPopoverNotification = Notification.Name("lyrimuse.debug.playerVersionPopover")
    /// `debug/browser-popover`:object 是 bundle id(String,nil = 收起),userInfo 的 `platform` 是平台 id;带平台的由「网页版」卡接,
    /// 不带的由「其他 App」卡接。
    static let browserPopoverNotification = Notification.Name("lyrimuse.debug.browserPopover")
    /// `debug/notify-channel` 的渠道 id(空串 = 第一个),推送渠道卡收到后打开那个渠道的编辑弹窗。
    static let editNotifyChannelNotification = Notification.Name("lyrimuse.debug.editNotifyChannel")
    /// `debug/notify-preview`:object 是渠道 id(String,空串 = 第一个,nil = 收起),推送渠道卡收到后打开那一行的预览浮层。
    static let notifyPreviewNotification = Notification.Name("lyrimuse.debug.notifyPreview")
    /// 最近一次 `debug/notify-preview` 要翻到的那一档,预览卡出现时取走。
    static var notifyPreviewKind: NotificationPreview.Kind?
    /// `debug/notify-test-result`:object 是结果 id(String,nil = 清掉),开着的渠道编辑弹窗收到后照那一次的结论显示。
    static let notifyTestResultNotification = Notification.Name("lyrimuse.debug.notifyTestResult")
    /// `debug/manager-visibility`:object 是 NSNumber(true = 当作露出来,false = 当作挡住),nil = 交还给遮挡状态。
    static let managerVisibilityNotification = Notification.Name("lyrimuse.debug.managerVisibility")
    /// `debug/manager-list`:object 是动作原文(String),歌词管理收(`LyricsManagerDebugOp`)。
    static let managerListNotification = Notification.Name("lyrimuse.debug.managerList")
    /// `debug/settings-visibility`:同上,对设置窗口。
    static let settingsVisibilityNotification = Notification.Name("lyrimuse.debug.settingsVisibility")
    /// `debug/onboarding-step`:object 是 `OnboardingStep`,引导窗口收到后翻到那一步。
    static let onboardingStepNotification = Notification.Name("lyrimuse.debug.onboardingStep")

    /// 屏上露着的那扇歌词窗口(迷你面板或完整窗口)。`LyricsWindowSession.window` 是最近 attach 的那扇、弱引用,
    /// 启动时直接开成迷你那次读到的是空,它不在屏上时按窗口类型找。完整窗口按场景 id 前缀认:有的系统上标识是
    /// `lyrics-window-AppWindow-N`。
    private static var visibleLyricsWindow: NSWindow? {
        if let window = LyricsWindowSession.window, window.isVisible { return window }
        return NSApp.windows.first {
            $0.isVisible && ($0 is LyricsMiniPanel || $0.identifier?.rawValue.hasPrefix("lyrics-window") == true)
        }
    }

    /// 窗口里的图层歌词列表(完整尺寸一份,迷你「多行」一份)。
    private static func layerLists(in window: NSWindow) -> [LyricsLayerListView] {
        var out: [LyricsLayerListView] = []
        var stack = [window.contentView].compactMap { $0 }
        while let v = stack.popLast() {
            if let list = v as? LyricsLayerListView { out.append(list) } else { stack += v.subviews }
        }
        return out
    }

    /// `debug/lyrics-window-resize`:改外框尺寸(左上角不动),再对各图层列表补发拖完松手那一下。
    private static func resizeLyricsWindow(width: Double?, height: Double?) {
        guard let window = visibleLyricsWindow else {
            logger.notice("debug lyrics window resize: no lyrics window")
            return
        }
        var frame = window.frame
        let size = CGSize(width: width.map { CGFloat($0) } ?? frame.width, height: height.map { CGFloat($0) } ?? frame.height)
        frame.origin.y += frame.height - size.height
        frame.size = size
        if frame != window.frame { window.setFrame(frame, display: true) }
        let lists = layerLists(in: window)
        for list in lists { list.viewDidEndLiveResize() }
        let repaints = lists.map { String($0.lastRestRepaints) }.joined(separator: ",")
        logger.notice("debug lyrics window resize frame=\(NSStringFromRect(window.frame), privacy: .public) lists=\(lists.count, privacy: .public) restRepaints=\(repaints, privacy: .public)")
    }

    /// `debug/lyrics-window-traffic-hover`:当作指针停在歌词窗口红绿灯附近 `point`(窗口坐标,左上原点;nil = 离开)。
    private static func trafficHover(at point: CGPoint?) {
        guard let window = visibleLyricsWindow else {
            logger.notice("debug lyrics window traffic hover: no lyrics window")
            return
        }
        let inside = TitlebarButtonPlacement.simulateGroupHover(in: window, at: point)
        let area = TitlebarButtonPlacement.hoverGeometry(in: window)?.hoverArea.map { NSStringFromRect($0) } ?? "-"
        logger.notice("debug lyrics window traffic hover at=\(point.map { "\($0.x),\($0.y)" } ?? "off", privacy: .public) inside=\(inside.map { String($0) } ?? "no-area", privacy: .public) area=\(area, privacy: .public)")
    }

    /// 带 `expect` 的控制深链:当前播放器不是那一家就不发、记一行(`DebugCommand.expectAllows`)。
    private static func controlAllowed(_ name: String, expect: String?) -> Bool {
        let current = PlaybackCoordinator.shared.currentPlayerID
        guard LyrimuseDeepLink.DebugCommand.expectAllows(expect, currentPlayerID: current) else {
            logger.notice("debug \(name, privacy: .public) refused: the current player is \(current ?? "none", privacy: .public), expect=\(expect ?? "", privacy: .public)")
            return false
        }
        return true
    }

    /// `debug/notch-preset`:套用、存为我的预设、删我的预设、套回「之前的自定义」,各走界面上同一条路
    /// (`applyKeepingUnsaved` / `PresetLibrarySection` 的存与删,当前对得上某一套时不存 / 「之前的自定义」卡)。
    private static func notchPreset(apply: String?, save: String?, delete: String?, restore: Bool) {
        let settings = AppSettings.shared
        if let apply {
            if let preset = NotchStylePreset.known(settings).first(where: { $0.id == apply }) {
                preset.applyKeepingUnsaved(to: settings)
            }
        } else if let save, NotchStylePreset.currentMatch(settings) == nil {
            settings.customNotchPresets.append(NotchStylePreset.current(settings, name: save))
        } else if let delete {
            settings.customNotchPresets.removeAll { $0.id == delete }
        } else if restore, UnsavedNotchPresetSnapshot.restorable(settings) != nil {
            UnsavedNotchPresetSnapshot.restore(settings)
        }
        logger.notice("debug notch preset apply=\(apply ?? "-", privacy: .public) save=\(save != nil, privacy: .public) delete=\(delete ?? "-", privacy: .public) restore=\(restore, privacy: .public) now=\(NotchStylePreset.currentMatch(settings)?.id ?? "custom", privacy: .public)")
    }

    static var outputDir: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "lyrimuse").appendingPathComponent("debug")
    }

    static func handle(_ command: LyrimuseDeepLink.DebugCommand) {
        guard isEnabled else {
            logger.notice("debug deep link ignored: \(enabledKey, privacy: .public) is off")
            return
        }
        switch command {
        case let .snapshot(window): snapshot(window)
        case let .dragRegion(window): writeDragRegion(window)
        case .state: writeState()
        case .screenGeometry: writeScreenGeometry()
        case let .telemetryPreview(today): writeTelemetryPreview(includingToday: today)
        case let .telemetryFirstDay(rehearsal): writeTelemetryFirstDay(rehearsal: rehearsal)
        case let .windowTime(countHidden):
            if let countHidden { WindowTimeObserver.countsHidden = countHidden }
            TelemetryService.shared.samplePerformanceAtQuit()
            logger.notice("debug window-time sampled, countsHidden=\(WindowTimeObserver.countsHidden, privacy: .public)")
        case .crash:
            logger.notice("debug crash: terminating on purpose")
            SimulatedCrash.record(in: LogFiles.crashNotes)
            fatalError("debug/crash")
        case let .playCountFamily(artist, title, counts): writePlayCountFamily(artist: artist, title: title, counts: counts)
        case let .appMove(source, destination, answer): appMove(source: source, destination: destination, answer: answer)
        case .diagnostics: writeDiagnostics()
        case .checkpoint: checkpoint()
        case .restore: restore()
        case let .simulate(title, artist, album, duration, position, playing, ad, artworkPath, localFile, localFilePlayer, volume,
                           playingDuration, rate, lyricsPath):
            // 歌词文件限 1MB,读不到就照常从缓存找。
            let lyrics = lyricsPath.flatMap { path -> String? in
                let url = URL(fileURLWithPath: path)
                guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= 1_000_000 else { return nil }
                return FileIO.read(url).flatMap { String(data: $0, encoding: .utf8) }
            }
            // 封面只读本机文件,限 20MB;读不到就当没有封面。
            let artwork = artworkPath.flatMap { path -> Data? in
                let url = URL(fileURLWithPath: path)
                guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= 20_000_000 else { return nil }
                return FileIO.read(url)
            }
            PlaybackSimulation.begin(PlaybackSimulation(
                title: title, artist: artist, album: album, duration: duration, position: position, playing: playing, ad: ad,
                artwork: artwork, volume: volume, playingDuration: playingDuration, rate: rate ?? 1, lyrics: lyrics))
            NowPlayingLocalFileModel.shared.update(localFile.map {
                NowPlayingLocalFile(player: localFilePlayer ?? PlaybackSimulation.bundleIdentifier, path: $0)
            })
            LocalPlaybackSource.shared.simulationChanged()
            PlaybackCoordinator.shared.refreshVolume()
            logger.notice("debug simulate on ad=\(ad, privacy: .public)")
        case .simulateIdle:
            PlaybackSimulation.begin(.nothingPlaying())
            NowPlayingLocalFileModel.shared.update(nil)
            LocalPlaybackSource.shared.simulationChanged()
            logger.notice("debug simulate idle")
        case .simulateOff:
            endSimulation()
        case .openPlayer:
            PlaybackCoordinator.shared.openResolvedPlayer()
            logger.notice("debug open player")
        case let .toggleFavorite(expect):
            guard controlAllowed("favorite", expect: expect) else { return }
            PlaybackCoordinator.shared.toggleFavorited()
            logger.notice("debug favorite toggle")
        case let .seek(seconds, expect):
            guard controlAllowed("seek", expect: expect) else { return }
            PlaybackCoordinator.shared.seek(toMs: Int(saturating: seconds * 1000))
            logger.notice("debug seek \(seconds, privacy: .public)")
        case let .idleResume(expect):
            let player = IdlePlaybackActions.player
            guard player.rawValue == expect else {
                logger.notice("debug idle resume refused: the idle page points at \(player.rawValue, privacy: .public), expect=\(expect ?? "", privacy: .public)")
                return
            }
            guard IdlePlaybackActions.canResume(player) else {
                logger.notice("debug idle resume: \(player.rawValue, privacy: .public) has no resume")
                return
            }
            IdlePlaybackActions.resume(player: player)
            logger.notice("debug idle resume \(player.rawValue, privacy: .public)")
        case let .volume(percent, expect):
            guard controlAllowed("volume", expect: expect) else { return }
            PlaybackCoordinator.shared.setVolume(percent)
            logger.notice("debug volume \(percent, privacy: .public)")
        case let .notchVolume(up):
            VolumeMonitor.adjustSystemVolume(by: up ? NotchScrollGesture.wheelStep : -NotchScrollGesture.wheelStep)
            logger.notice("debug notch volume \(up ? "up" : "down", privacy: .public)")
        case let .settingsSearch(query, hold):
            NotificationCenter.default.post(name: settingsSearchNotification, object: query, userInfo: hold.map { ["hold": $0] })
            logger.notice("debug settings search \(query, privacy: .public)")
        case let .hoverNote(query):
            hoverNoteQuery = query ?? ""
            NotificationCenter.default.post(name: hoverNoteNotification, object: hoverNoteQuery)
            logger.notice("debug hover note \(query ?? "off", privacy: .public)")
        case let .forceHover(style):
            forcedHoverStyle = style
            NotificationCenter.default.post(name: forceHoverNotification, object: nil)
            logger.notice("debug force hover \(style?.rawValue ?? "off", privacy: .public)")
        case let .editNotifyChannel(id):
            NotificationCenter.default.post(name: editNotifyChannelNotification, object: id ?? "")
            logger.notice("debug edit notify channel")
        case let .notifyPreview(id, kind):
            notifyPreviewKind = kind
            NotificationCenter.default.post(name: notifyPreviewNotification, object: kind == nil ? nil : (id ?? ""))
            logger.notice("debug notify preview \(kind?.rawValue ?? "off", privacy: .public)")
        case let .notifyTestResult(id):
            NotificationCenter.default.post(name: notifyTestResultNotification, object: id)
            logger.notice("debug notify test result \(id ?? "off", privacy: .public)")
        case let .stall(ms):
            logger.notice("debug stall: blocking main thread \(ms, privacy: .public) ms")
            usleep(UInt32(ms) * 1000)
        case let .notchBehavior(collapse, hide, progressLine, allScreens, showLyrics, lyricRowFade, volumeKeyBanner, realAudio,
                                placement, ignoreNotch, leftEar, rightEar, width, expandedWidth, earLyricsAlignment, lyricsLocation,
                                showsEqualizer, equalizerEar, lyricsAlignment, quickActions):
            if let quickActions { AppSettings.shared.notchExpandedShowsQuickActions = quickActions }
            if let earLyricsAlignment { AppSettings.shared.notchEarLyricsAlignment = earLyricsAlignment }
            if let alignment = lyricsAlignment.flatMap(LyricsRestingAlignment.init(rawValue:)) {
                AppSettings.shared.notchLyricsAlignment = alignment
            }
            if let showsEqualizer { AppSettings.shared.notchShowsEqualizer = showsEqualizer }
            if let side = equalizerEar.flatMap(NotchEqualizerEar.init(rawValue:)) { AppSettings.shared.notchEqualizerEar = side }
            if let module = leftEar.flatMap(NotchEarModule.init(rawValue:)) { AppSettings.shared.setNotchEarModule(module, left: true) }
            if let module = rightEar.flatMap(NotchEarModule.init(rawValue:)) { AppSettings.shared.setNotchEarModule(module, left: false) }
            if width != nil || expandedWidth != nil {
                let range = NotchWidthBounds.storageRange
                NotchEditorStage.commitWidths(steady: width.map { min(max($0, range.lowerBound), range.upperBound) },
                                              expanded: expandedWidth.map { min(max($0, range.lowerBound), range.upperBound) })
            }
            if let volumeKeyBanner { AppSettings.shared.notchVolumeBannerForVolumeKeys = volumeKeyBanner }
            if let realAudio { AppSettings.shared.notchEqualizerFollowsAudio = realAudio }
            if let showLyrics {
                AppSettings.shared.setNotchLyricsPlacement(
                    NotchLyricsPlacement(showsLyrics: showLyrics, inTopRow: AppSettings.shared.notchLyricsInTopRow))
            }
            if let placement { AppSettings.shared.setNotchLyricsPlacement(placement) }
            if let lyricsLocation { AppSettings.shared.notchLyricsLocation = lyricsLocation }
            if let ignoreNotch, ignoreNotch != NotchLyricsWindowController.ignoresNotchForDebug {
                NotchLyricsWindowController.ignoresNotchForDebug = ignoreNotch
                NotificationCenter.default.post(name: NotchLyricsWindowController.debugGeometryChanged, object: nil)
            }
            if let lyricRowFade { AppSettings.shared.notchFadeLyricRowOnHover = lyricRowFade }
            if let collapse { AppSettings.shared.notchCollapsesWhenPaused = collapse }
            if let allScreens { AppSettings.shared.notchAllScreens = allScreens }
            if let hide { AppSettings.shared.notchHideWhenNotPlaying = hide }
            if let progressLine {
                if let style = progressLine.style { AppSettings.shared.notchProgressLineStyle = style }
                AppSettings.shared.notchShowsProgressLine = progressLine.shows
            }
            logger.notice("debug notch behavior collapse=\(String(describing: collapse), privacy: .public) hide=\(String(describing: hide), privacy: .public) progressLine=\(progressLine?.rawValue ?? "nil", privacy: .public) allScreens=\(String(describing: allScreens), privacy: .public) showLyrics=\(String(describing: showLyrics), privacy: .public) lyricRowFade=\(String(describing: lyricRowFade), privacy: .public) placement=\(placement?.rawValue ?? "nil", privacy: .public) ignoreNotch=\(String(describing: ignoreNotch), privacy: .public) leftEar=\(leftEar ?? "nil", privacy: .public) rightEar=\(rightEar ?? "nil", privacy: .public) width=\(String(describing: width), privacy: .public) expandedWidth=\(String(describing: expandedWidth), privacy: .public) lyricsAt=\(lyricsLocation?.rawValue ?? "nil", privacy: .public) equalizer=\(String(describing: showsEqualizer), privacy: .public) equalizerEar=\(equalizerEar ?? "nil", privacy: .public) volumeKeyBanner=\(String(describing: volumeKeyBanner), privacy: .public) realAudio=\(String(describing: realAudio), privacy: .public) quickActions=\(String(describing: quickActions), privacy: .public)")
        case let .moveWindow(title, x, y, width, height):
            // 全局坐标的原点是主屏左上角;NSWindow 的原点在左下角、y 朝上。
            guard let window = NSApp.windows.first(where: { $0.title == title && $0.isVisible }),
                  let mainHeight = NSScreen.screens.first?.frame.height else {
                logger.notice("debug move window: no visible window titled \(title, privacy: .public)")
                return
            }
            let size = NSSize(width: max(width ?? window.frame.width, window.minSize.width),
                              height: max(height ?? window.frame.height, window.minSize.height))
            window.setFrame(NSRect(x: x, y: mainHeight - y - size.height, width: size.width, height: size.height), display: true)
            logger.notice("debug move window \(title, privacy: .public) to \(x, privacy: .public),\(y, privacy: .public) size=\(size.width, privacy: .public)x\(size.height, privacy: .public)")
        case let .windowAppearance(title, mode):
            // 面板(sheet)跟着父窗口一起设,只按标题找父窗口。
            guard let window = NSApp.windows.first(where: { $0.title == title && $0.isVisible && !$0.isSheet }) else {
                logger.notice("debug window appearance: no visible window titled \(title, privacy: .public)")
                return
            }
            let appearance = mode == "dark" ? NSAppearance(named: .darkAqua) : mode == "light" ? NSAppearance(named: .aqua) : nil
            // SwiftUI 管的窗口会把 NSWindow.appearance 写回去,内容视图上也设一份才留得住。
            for w in [window] + window.sheets + (window.childWindows ?? []) {
                w.appearance = appearance
                w.contentView?.appearance = appearance
            }
            logger.notice("debug window appearance \(title, privacy: .public) mode=\(mode, privacy: .public)")
        case let .windowScroll(title, to):
            guard let window = NSApp.windows.first(where: { $0.title == title && $0.isVisible && !$0.isSheet }),
                  let scroll = largestVerticalScrollView(in: window), let document = scroll.documentView else {
                logger.notice("debug window scroll: no scrollable area in a visible window titled \(title, privacy: .public)")
                return
            }
            // 翻转的文档视图 y 朝下、顶在小的那头;没翻转的反过来。两头都算上滚动区的内容边距。
            let clip = scroll.contentView
            let insets = scroll.contentInsets
            let flipped = document.isFlipped
            let low = -(flipped ? insets.top : insets.bottom)
            let high = max(low, document.frame.height - clip.bounds.height + (flipped ? insets.bottom : insets.top))
            let y = low + (high - low) * (flipped ? to : 1 - to)
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
            scroll.reflectScrolledClipView(clip)
            logger.notice("debug window scroll \(title, privacy: .public) to=\(to, privacy: .public) y=\(y, privacy: .public) range=\(high - low, privacy: .public)")
        case let .overlayLayout(width, lineChange, nextLine, overflow, arrangement, showNext, romanizationGap, translationGap, nextGap):
            if let width {
                let snapped = OverlayEditorStage.snappedWidth(width)
                AppSettings.shared.overlayWidth = snapped
                // 同抽屉那根宽度滑杆:开着时窗口当场跟着变,关着时不碰 `.shared`(读一下就会建出窗口)。
                if AppSettings.shared.classicOverlayEnabled { LyricsOverlayWindowController.shared.setWidth(snapped) }
            }
            if let lineChange { AppSettings.shared.overlayLineChangeAnimation = lineChange }
            if let nextLine {
                AppSettings.shared.overlayNextLineScale = OverlayRowFontScale.clamped(nextLine, item: .nextLine)
            }
            if let overflow { AppSettings.shared.overlayLineOverflow = overflow }
            if let arrangement { AppSettings.shared.overlayNextLineArrangement = arrangement }
            if let showNext { AppSettings.shared.showNextLinePreview = showNext }
            if let romanizationGap {
                AppSettings.shared.overlayRomanizationSpacing = OverlayRowSpacing.clamped(romanizationGap, to: OverlayRowSpacing.romanizationRange)
            }
            if let translationGap {
                AppSettings.shared.overlayTranslationSpacing = OverlayRowSpacing.clamped(translationGap, to: OverlayRowSpacing.range)
            }
            if let nextGap { AppSettings.shared.overlayNextLineSpacing = OverlayRowSpacing.clamped(nextGap, to: OverlayRowSpacing.range) }
            logger.notice("debug overlay layout gaps=\(String(describing: romanizationGap), privacy: .public)/\(String(describing: translationGap), privacy: .public)/\(String(describing: nextGap), privacy: .public) showNext=\(showNext.map { String($0) } ?? "nil", privacy: .public) width=\(width.map { String($0) } ?? "nil", privacy: .public) lineChange=\(String(describing: lineChange), privacy: .public) nextLine=\(nextLine.map { String($0) } ?? "nil", privacy: .public) overflow=\(overflow?.rawValue ?? "nil", privacy: .public) nextArrangement=\(arrangement?.rawValue ?? "nil", privacy: .public)")
        case let .overlayText(opacity, color, stroke, strokeWidth):
            if let opacity { AppSettings.shared.overlayTextOpacity = OverlayTextOpacity.clamped(opacity) }
            // 同设置页「文字颜色」那颗下拉(`OverlayColorSettingsRows.textColorSource`)。
            if let color {
                AppSettings.shared.overlayRainbow = color == "rainbow"
                if color != "rainbow" { AppSettings.shared.followsCoverArt = color == "cover" }
            }
            if let stroke { AppSettings.shared.textStrokeEnabled = stroke }
            if let strokeWidth { AppSettings.shared.textStrokeWidth = strokeWidth }
            logger.notice("debug overlay text opacity=\(opacity.map { String($0) } ?? "nil", privacy: .public) color=\(color ?? "nil", privacy: .public) stroke=\(stroke.map { String($0) } ?? "nil", privacy: .public) strokeWidth=\(strokeWidth?.rawValue ?? "nil", privacy: .public)")
        case let .overlayControls(options):
            if let follow = options.follow { AppSettings.shared.overlayToolbarFollowsTheme = follow }
            if let theme = options.theme {
                guard let preset = ColorTheme.builtInPresets.first(where: { $0.id == "builtin-" + theme }) else {
                    logger.notice("debug overlay controls: no built-in theme named \(theme, privacy: .public)")
                    return
                }
                preset.apply(to: AppSettings.shared)
            }
            if let backdrop = options.backdrop {
                LyricsOverlayWindowController.debugBackdrop = backdrop == .off ? nil : backdrop == .light ? .white : .black
            }
            if let favorite = options.favorite { LyricsOverlayWindowController.debugFavorited.send(favorite == .auto ? nil : favorite == .on) }
            // 关着时不碰 `.shared`:一读就会建出窗口。
            if AppSettings.shared.classicOverlayEnabled {
                let overlay = LyricsOverlayWindowController.shared
                if options.backdrop != nil { overlay.applyDebugBackdrop() }
                if options.hover != nil || options.show != nil {
                    overlay.setDebugControls(options.hover != nil || options.show == true, hover: options.hover)
                }
                if let adjust = options.adjust {
                    overlay.setAdjustingWidth(adjust)
                    overlayAdjusting = adjust
                }
                if options.notice { overlay.showDebugPlacementNotice() }
            }
            logger.notice("debug overlay controls show=\(String(describing: options.show), privacy: .public) hover=\(options.hover?.rawValue ?? "nil", privacy: .public) adjust=\(String(describing: options.adjust), privacy: .public) backdrop=\(options.backdrop?.rawValue ?? "nil", privacy: .public) favorite=\(options.favorite?.rawValue ?? "nil", privacy: .public) follow=\(String(describing: options.follow), privacy: .public) theme=\(options.theme ?? "nil", privacy: .public)")
        case let .overlayHover(spot, fade, opacity, keep, trigger):
            let settings = AppSettings.shared
            if let opacity { settings.overlayHoverOpacity = OverlayHoverFade.clamped(opacity) }
            if let trigger { settings.overlayHoverControlsTrigger = trigger }
            // 跟设置页那颗开关同一条路(`OverlayBehaviorItem.fadeOnHover`)。
            if let fade { OverlayBehaviorItem.fadeOnHover.binding.wrappedValue = fade }
            // 没建出窗口时不碰 `.shared`:一读就会建出来。建过、此刻藏着的照放:验「摆出来时指针已经在卡片里」。
            if let spot, settings.classicOverlayEnabled || LyricsOverlayWindowController.isCreated {
                LyricsOverlayWindowController.shared.setDebugPointer(spot == .off ? nil : spot, keep: keep)
            }
            logger.notice("debug overlay hover at=\(spot?.rawValue ?? "nil", privacy: .public) fade=\(String(describing: fade), privacy: .public) opacity=\(opacity.map { String($0) } ?? "nil", privacy: .public) keep=\(keep, privacy: .public) trigger=\(trigger?.rawValue ?? "nil", privacy: .public)")
        case let .overlayPlace(mode, nextScreen):
            if AppSettings.shared.classicOverlayEnabled {
                LyricsOverlayWindowController.shared.debugPlace(mode: mode, nextScreen: nextScreen)
            } else if let mode {
                AppSettings.shared.overlayPlacementMode = mode
            }
            logger.notice("debug overlay place mode=\(mode?.rawValue ?? "nil", privacy: .public) nextScreen=\(nextScreen, privacy: .public)")
        case let .overlayDrag(step, dx, dy, movesPointer):
            guard AppSettings.shared.classicOverlayEnabled else { return }
            LyricsOverlayWindowController.shared.debugDrag(step, dx: dx, dy: dy, movesPointer: movesPointer)
            logger.notice("debug overlay drag \(step.rawValue, privacy: .public) dx=\(dx, privacy: .public) dy=\(dy, privacy: .public) pointer=\(movesPointer, privacy: .public)")
        case let .notchStyle(style, expanded):
            if let style, let parsed = NotchCardStyle(rawValue: style) { AppSettings.shared.notchCardStyle = parsed }
            if let expanded {
                if expanded == "same" {
                    AppSettings.shared.notchExpandedCardStyle = nil
                } else if let parsed = NotchCardStyle(rawValue: expanded) {
                    AppSettings.shared.notchExpandedCardStyle = parsed
                }
            }
            logger.notice("debug notch style style=\(style ?? "nil", privacy: .public) expanded=\(expanded ?? "nil", privacy: .public)")
        case let .notchQuickActions(layout):
            AppSettings.shared.notchQuickSlots = layout == "default" ? .default
                : NotchQuickSlots.fromStored(layout.split(separator: "|", omittingEmptySubsequences: false)
                    .map { $0.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) } },
                                             legacy: nil)
            logger.notice("debug notch quick slots=\(AppSettings.shared.notchQuickSlots.stored.map { $0.joined(separator: ",") }.joined(separator: "|"), privacy: .public)")
        case let .notchHeader(artwork, title, artist, album):
            let s = AppSettings.shared
            if let artwork { s.notchExpandedShowsArtwork = artwork }
            if let title { s.notchExpandedShowsTrackTitle = title }
            if let artist { s.notchExpandedShowsArtist = artist }
            if let album { s.notchExpandedShowsAlbum = album }
            logger.notice("debug notch header artwork=\(s.notchExpandedShowsArtwork, privacy: .public) title=\(s.notchExpandedShowsTrackTitle, privacy: .public) artist=\(s.notchExpandedShowsArtist, privacy: .public) album=\(s.notchExpandedShowsAlbum, privacy: .public)")
        case let .notchIdleLast(state):
            NotchIdleLastTrack.setDebug(NotchIdleLastTrack.DebugState(rawValue: state))
            logger.notice("debug notch idle last=\(state, privacy: .public)")
        case let .notchQuickEdit(command):
            // 跟长按 / 右键、×、「+」列表、拖动开始 / 松手调同一个入口;没在编辑时 remove / add / move / add-panel / drag-preview=1
            // 什么都不做,同真手势。
            let notch = NotchLyricsWindowController.shared
            switch command {
            case .enter: notch.enterQuickEdit(.debug)
            case .exit: notch.exitQuickEdit(.debug)
            case let .remove(cell): notch.quickEditRemove(cell)
            case let .add(action, cell): notch.quickEditAdd(action, at: cell)
            case let .move(from, to): notch.quickEditMove(from, to: to)
            case let .addPanel(open): notch.setQuickAddPanel(open: open)
            case let .dragPreview(on): notch.setQuickEditDragging(on)
            }
            logger.notice("debug notch quick edit \(command.queryItems.map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&"), privacy: .public) editing=\(notch.quickEditing, privacy: .public) slots=\(AppSettings.shared.notchQuickSlots.stored.map { $0.joined(separator: ",") }.joined(separator: "|"), privacy: .public)")
        case let .notchSoundPanel(command):
            // 跟点音浪、点面板里一台设备调同一个入口;面板没开着时 select 不做,同真点击。
            let notch = NotchLyricsWindowController.shared
            switch command {
            case .open: notch.setSoundPanel(open: true, reason: .debug)
            case .close: notch.setSoundPanel(open: false, reason: .debug)
            case let .select(index): notch.soundPanelSelect(index: index)
            }
            logger.notice("debug notch sound panel \(command.queryItems.map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&"), privacy: .public) open=\(notch.soundPanelOpen, privacy: .public)")
        case .notchToggleLyrics:
            AppSettings.shared.toggleNotchLyricsHidden()
            logger.notice("debug notch toggle lyrics location=\(AppSettings.shared.notchLyricsLocation.rawValue, privacy: .public)")
        case let .notchPopover(open):
            NotificationCenter.default.post(name: notchPopoverNotification, object: open)
            logger.notice("debug notch popover open=\(open ?? "off", privacy: .public)")
        case let .notchPreset(apply, save, delete, restore):
            notchPreset(apply: apply, save: save, delete: delete, restore: restore)
        case let .notchPresetHover(target):
            NotchPresetHoverPreview.shared.show(target)
            logger.notice("debug notch preset hover=\(target ?? "off", privacy: .public) shown=\(NotchPresetHoverPreview.shared.shownID ?? "-", privacy: .public)")
        case let .notchPresetPointer(target, inside):
            // 跟卡片 onHover 调同一个入口,别改成 show(_:):那条不走时机。
            NotchPresetHoverPreview.shared.hover(target, inside: inside)
            logger.notice("debug notch preset pointer \(inside ? "enter" : "exit", privacy: .public)=\(target, privacy: .public) shown=\(NotchPresetHoverPreview.shared.shownID ?? "-", privacy: .public)")
        case let .labsWriteback(auto, overwrite):
            let features = FeatureSettingsStore.shared
            if let auto { features.lyricsAutoWriteback = auto }
            if let overwrite { features.lyricsAutoWritebackOverwrite = overwrite }
            Task { await features.save() }
            logger.notice("debug labs writeback auto=\(features.lyricsAutoWriteback, privacy: .public) overwrite=\(features.lyricsAutoWritebackOverwrite, privacy: .public)")
        case let .lyricPlugins(enabled):
            // 不改任何设置:没有总开关可翻,见 `DebugCommand.lyricPlugins`。
            logger.notice("debug lyric plugins has no master switch, ignored enabled=\(enabled, privacy: .public) any_on=\(FeatureSettingsStore.shared.anyLyricPluginOn, privacy: .public)")
        case let .lyricPluginsStatus(file, engineRunning, off):
            let store = LyricPluginStore.shared
            if off {
                store.debugStatus = nil
                store.debugEngineRunning = nil
            } else {
                if let file { store.debugStatus = FileIO.read(URL(fileURLWithPath: file)).flatMap(LyricPluginStatusFile.decode) }
                if let engineRunning { store.debugEngineRunning = engineRunning }
            }
            logger.notice("debug lyric plugins status off=\(off, privacy: .public) file=\(store.debugStatus != nil, privacy: .public) engine=\(store.engineRunning, privacy: .public)")
        case let .lyricPluginAdd(file, result, folder):
            let validation = result.flatMap { FileIO.read(URL(fileURLWithPath: $0)) }.flatMap(LyricPluginValidation.decode)
            openLyricPluginsPage()
            var request = LyricPluginAddRequest(file: URL(fileURLWithPath: file), validation: validation)
            request.folder = folder
            LyricPluginStore.shared.pendingSheet = .add(request)
            logger.notice("debug lyric plugin add given=\(validation != nil, privacy: .public)")
        case let .lyricPluginCheckUpdate(id, file):
            openLyricPluginsPage()
            let opened = LyricPluginStore.shared.checkForUpdate(id, feed: file.map { URL(fileURLWithPath: $0) })
            logger.notice("debug lyric plugin check update fed=\(file != nil, privacy: .public) opened=\(opened, privacy: .public)")
        case let .lyricPluginTest(id, result):
            let report = FileIO.read(URL(fileURLWithPath: result)).flatMap(LyricPluginTestReport.decode)
            let store = LyricPluginStore.shared
            store.debugTestReports[id] = report
            // 同一个来源的详情面板已经开着时只换报告:再开一次设置会把隐身的设置窗口重新呈现出来。
            if store.pendingSheet != .detail(id) {
                openLyricPluginsPage()
                store.pendingSheet = .detail(id)
            }
            logger.notice("debug lyric plugin test given=\(report != nil, privacy: .public)")
        case let .lyricPluginDelete(id, count):
            openLyricPluginsPage()
            LyricPluginStore.shared.pendingSheet = nil
            LyricPluginStore.shared.requestDelete(id, countOverride: count)
            logger.notice("debug lyric plugin delete count=\(count.map(String.init) ?? "nil", privacy: .public)")
        case let .lyricPluginRemove(id, purge):
            Task { @MainActor in
                let store = LyricPluginStore.shared
                store.refresh()
                let known = store.installed.contains { $0.id == id }
                if known { await store.remove(id, purge: purge) }
                logger.notice("debug lyric plugin remove purge=\(purge, privacy: .public) done=\(known, privacy: .public)")
            }
        case let .lyricPluginSwitch(id, on):
            let store = LyricPluginStore.shared
            store.refresh()
            let allowed = store.installed.contains { $0.id == id } && store.isShownOn(id) != on && (!on || store.canToggle(id))
            if allowed { store.toggle(id, on) }
            logger.notice("debug lyric plugin switch on=\(on, privacy: .public) changed=\(allowed, privacy: .public)")
        case let .lyricPluginIndependent(id, on):
            let store = LyricPluginStore.shared
            store.refresh()
            let allowed = store.installed.contains { $0.id == id } && store.isIndependent(id) != on
            if allowed { store.setIndependent(id, on) }
            logger.notice("debug lyric plugin independent on=\(on, privacy: .public) changed=\(allowed, privacy: .public)")
        case let .lyricPluginAutoUpdate(on):
            LyricPluginStore.shared.setAutoUpdateCheck(on)
            logger.notice("debug lyric plugin auto update on=\(on, privacy: .public)")
        case let .lyricPluginAutoCheck(id, file):
            Task { @MainActor in
                let ran = await LyricPluginUpdateChecker.shared.checkNow(id, feed: file.map { URL(fileURLWithPath: $0) })
                logger.notice("debug lyric plugin auto check fed=\(file != nil, privacy: .public) ran=\(ran, privacy: .public)")
            }
        case let .lyricPluginUpdateAge(id, seconds):
            let store = LyricPluginStore.shared
            store.refresh()
            let done = store.debugBackdateUpdateAttempt(id, seconds: seconds)
            logger.notice("debug lyric plugin update age seconds=\(seconds, privacy: .public) done=\(done, privacy: .public)")
        case let .lyricPluginLoopback(on):
            LyricPluginStore.shared.debugAllowsLoopback = on
            logger.notice("debug lyric plugin loopback on=\(on, privacy: .public)")
        case let .lyricPluginUpdateSpacing(seconds):
            LyricPluginUpdateChecker.shared.debugSetSpacing(seconds)
            logger.notice("debug lyric plugin update spacing seconds=\(seconds ?? 0, privacy: .public)")
        case let .lyricPluginFolder(id, path):
            let store = LyricPluginStore.shared
            store.refresh()
            let failure = store.setFolder(id, path: path)
            logger.notice("debug lyric plugin folder clear=\(path == nil, privacy: .public) failed=\(failure.map { String(describing: $0) } ?? "no", privacy: .public)")
        case let .lyricPluginSetting(id, name, value):
            Task { @MainActor in
                let store = LyricPluginStore.shared
                store.refresh()
                let decl = store.installed.first { $0.id == id }?.meta?.settings?.first { $0.name == name }
                var failed = true
                if let decl { failed = await store.saveSetting(id, decl: decl, value: value) != nil }
                logger.notice("debug lyric plugin setting known=\(decl != nil, privacy: .public) clear=\(value == nil, privacy: .public) failed=\(failed, privacy: .public)")
            }
        case let .lyricsSourceOrder(mode, move, to):
            let features = FeatureSettingsStore.shared
            let store = LyricPluginStore.shared
            store.refresh()
            var changed = false
            if let picked = mode.flatMap(LyricsSourceMode.init(rawValue:)), features.lyricsSourceMode != picked {
                features.lyricsSourceMode = picked
                changed = true
            }
            if let entry = move.flatMap(LyricsPriorityEntry.init(rawValue:)), let to,
               features.moveLyricsPriorityEntry(entry, toVisibleIndex: to - 1, pluginIDs: store.priorityListIDs) {
                changed = true
            }
            if changed { Task { await features.save() } }
            logger.notice("debug lyrics source order changed=\(changed, privacy: .public)")
        case let .translationModels(action):
            let store = BergamotModelStore.shared
            let features = FeatureSettingsStore.shared
            let target = BergamotModelCatalog.modelLanguage(
                features.lyricsTranslationLanguage == .auto ? features.systemLanguage : features.lyricsTranslationLanguage.rawValue)
            switch action {
            case let .expand(on, all):
                store.expanded = on
                if let all { store.showsAllLanguages = all }
            case let .download(code): store.download(code, to: target)
            case let .cancel(code): store.cancel(code)
            case let .remove(code): store.remove(Array(BergamotModelCatalog.route(from: code, to: target).prefix(1)))
            }
            logger.notice("debug translation models action=\(String(describing: action), privacy: .public) target=\(target, privacy: .public)")
        case let .notchPreview(state):
            NotchCornerLive.shared.pinPreview(state == "expanded" ? .expanded : state == "collapsed" ? .collapsed : nil)
            logger.notice("debug notch preview state=\(state, privacy: .public)")
        case let .notchLyricList(on, lines, secondary):
            let s = AppSettings.shared
            if let on { s.notchExpandedLyricList = on }
            if let lines { s.notchExpandedLyricListLines = NotchExpandedMetrics.clampedLyricListLineCount(lines) }
            if let secondary { s.notchSecondaryLine = secondary }
            logger.notice("debug notch lyric list on=\(s.notchExpandedLyricList, privacy: .public) lines=\(s.notchExpandedLyricListLines, privacy: .public) secondary=\(s.notchSecondaryLine.rawValue, privacy: .public)")
        case let .wordFormatSwitch(state, format, done, total, removing):
            let formats = format.flatMap(LyricsWordFormat.init(rawValue:)).map { [$0] }
                ?? Array(FeatureSettingsStore.shared.lyricsWordFormats.prefix(1))
            let display: LyricsWordFormatSwitchMonitor.Display? = switch state {
            case "idle": .idle
            case "backup": .backingUp
            case "waiting": .phase(.waiting)
            case "converting": .phase(.converting(done: min(done ?? 0, total ?? 0), total: total ?? 0))
            case "finished": .phase(.finished(total: total ?? 0))
            case "queued": .phase(.queued)
            default: nil
            }
            if state == "poll" {
                LyricsWordFormatSwitchMonitor.shared.requested(formats, removing: removing.compactMap(LyricsWordFormat.init(rawValue:)))
            } else if let display {
                LyricsWordFormatSwitchMonitor.shared.simulate(display, formats: formats,
                                                              removing: removing.compactMap(LyricsWordFormat.init(rawValue:)))
            }
            logger.notice("debug word format switch state=\(state, privacy: .public)")
        case let .notchIsland(simulation):
            if simulation != NotchLyricsWindowController.simulatedIsland {
                NotchLyricsWindowController.simulatedIsland = simulation
                MenuBarCenterLyrics.simulatedIsland = simulation
                MenuBarStatusItem.shared.setNeedsRefresh()
                NotificationCenter.default.post(name: NotchLyricsWindowController.debugGeometryChanged, object: nil)
            }
            logger.notice("debug notch island \(simulation.map { "\($0.width)x\($0.height) menubar=\($0.menuBarHeight) drop=\($0.drop)" } ?? "off", privacy: .public)")
        case let .notchLook(show, lyrics, width):
            let shown = NotchLookTryout.show(show, lyrics: lyrics, width: width)
            logger.notice("debug notch look show=\(show, privacy: .public) lyrics=\(lyrics?.rawValue ?? "-", privacy: .public) width=\(width ?? 0, privacy: .public) applied=\(shown, privacy: .public)")
        case let .notchPassThrough(x, y):
            NotchLyricsWindowController.shared.simulatePassThrough(at: CGPoint(x: x, y: y))
            logger.notice("debug notch pass-through x=\(x, privacy: .public) y=\(y, privacy: .public)")
        case let .notchTap(x, y):
            logger.notice("debug notch tap x=\(x, privacy: .public) y=\(y, privacy: .public)")
            NotchLyricsWindowController.shared.simulateTap(at: CGPoint(x: x, y: y))
        case let .notchPointer(x, y):
            NotchLyricsWindowController.shared.simulatePointer(at: CGPoint(x: x, y: y))
            logger.notice("debug notch pointer x=\(x, privacy: .public) y=\(y, privacy: .public)")
        case .notchPassThroughOff:
            NotchLyricsWindowController.shared.simulatePassThrough(at: nil)
            logger.notice("debug notch pass-through off")
        case let .notchOcclusion(visible):
            NotchLyricsWindowController.setDebugSurfaceVisible(visible)
            logger.notice("debug notch occlusion visible=\(visible.map { String($0) } ?? "auto", privacy: .public)")
        case let .spaceRecover(force):
            // 灵动岛关着时不碰 `.shared`:一读就会建出整套窗口控制器。
            if AppSettings.shared.notchOverlayEnabled { NotchLyricsWindowController.debugRecoverSpace(force: force) }
            SpaceMembershipGuard.debugCheckAll(force: force)
            logger.notice("debug space recover force=\(force, privacy: .public)")
        case let .notchHover(path, stepSecs):
            NotchLyricsWindowController.shared.simulateHover(path: path, stepSecs: stepSecs)
            logger.notice("debug notch hover points=\(path.count, privacy: .public) step=\(stepSecs, privacy: .public)")
        case .notchHoverOff:
            NotchLyricsWindowController.shared.endSimulatedHover()
            logger.notice("debug notch hover off")
        case let .notchHint(key):
            NotchDebugHover.hintKeys.send(key)
            logger.notice("debug notch hint key=\(key ?? "-", privacy: .public)")
        case .importLibrary:
            AppActions.shared.requestLyricsManagerSheet(.importLibrary, open: false)
            logger.notice("debug import library")
        case let .managerDecision(key):
            AppActions.shared.requestLyricsManagerSheet(.decision(key: key), open: false)
            logger.notice("debug manager decision key=\(key == nil ? "selected" : "given", privacy: .public)")
        case let .lyricsSearch(key):
            lyricsSearchGeneration += 1
            openLyricsSearch(key: key, background: WindowActivation.isBackground, invisible: WindowActivation.isInvisible,
                             generation: lyricsSearchGeneration, attempt: 0)
        case let .lyricsSearchMute(sources, hidesStored):
            LyricsSearchService.setDebugMute(sources: sources, hidesStored: hidesStored)
            logger.notice("debug lyrics search mute sources=\(sources.joined(separator: ","), privacy: .public) hidesStored=\(hidesStored, privacy: .public)")
        case let .lyricsSearchPad(count, rowDiff):
            LyricsSearchService.setDebugPad(count: count, rowDiff: rowDiff)
            logger.notice("debug lyrics search pad count=\(count, privacy: .public) rowDiff=\(rowDiff, privacy: .public)")
        case let .lyricsWriteback(step):
            NotificationCenter.default.post(name: lyricsWritebackNotification, object: step)
            logger.notice("debug lyrics writeback step=\(step, privacy: .public)")
        case let .importWatch(path):
            LyricsImportWatcher.shared.setFolder(path.map { URL(fileURLWithPath: $0, isDirectory: true) })
            logger.notice("debug import watch on=\(path != nil, privacy: .public)")
        case let .importLyricsFolder(path):
            AppActions.shared.requestLyricsManagerSheet(.importFolder(URL(fileURLWithPath: path, isDirectory: true)), open: false)
            logger.notice("debug import lyrics folder")
        case let .importLyrics(paths):
            AppActions.shared.requestLyricsImport(key: nil, urls: paths.map { URL(fileURLWithPath: $0) })
            logger.notice("debug import lyrics files=\(paths.count, privacy: .public)")
        case let .fontImport(path):
            let url = URL(fileURLWithPath: path)
            do {
                try CustomFontStore.shared.importFont(from: url)
                logger.notice("debug font import ok file=\(url.lastPathComponent, privacy: .public)")
            } catch {
                logger.notice("debug font import failed file=\(url.lastPathComponent, privacy: .public) error=\(String(describing: error), privacy: .public)")
            }
        case let .fontRemove(family):
            guard let font = CustomFontStore.shared.fonts.first(where: { $0.familyName == family }) else {
                logger.notice("debug font remove: not an imported family \(family, privacy: .public)")
                return
            }
            logger.notice("debug font remove family=\(family, privacy: .public)")
            CustomFontStore.shared.remove(font)
        case let .fontFamily(surface, family):
            setFontFamily(surface: surface, family: family)
        case .milestonePreview:
            ListenMilestoneCenter.shared.preview()
            logger.notice("debug milestone preview")
        case .releaseClosedWindows:
            ClosedWindowContent.releaseDeferred(reason: "debug")
            logger.notice("debug release closed windows")
        case let .previewClick(delayMs, dy):
            LyricsPreviewClickProbe.arm(delayMs: delayMs, dy: CGFloat(dy))
            logger.notice("debug preview click armed delay=\(delayMs, privacy: .public) dy=\(dy, privacy: .public)")
        case let .managerList(op):
            MainThreadGapProbe.label = op
            logger.notice("debug manager list op=\(op, privacy: .public)")
            NotificationCenter.default.post(name: managerListNotification, object: op)
        case let .mainThreadGaps(on, minMs):
            MainThreadGapProbe.setRunning(on, minMs: minMs ?? 100)
            logger.notice("debug main thread gaps on=\(on, privacy: .public) min=\(minMs ?? 100, privacy: .public)")
        case let .mainThreadStall(seconds, throttle, busy, lock, unrecovered):
            logger.notice("debug main thread stall seconds=\(seconds, privacy: .public) throttle=\(throttle ?? "-", privacy: .public) busy=\(busy, privacy: .public) lock=\(lock, privacy: .public) unrecovered=\(unrecovered, privacy: .public)")
            MainThreadWatchdog.shared.simulateStall(seconds: seconds, busy: busy,
                                                    throttle: throttle.flatMap(MainThreadThrottle.Reading.init(simulating:)),
                                                    lock: lock, unrecovered: unrecovered)
        case .saveConfig:
            Task { @MainActor in
                let ok = await ConfigStore.shared.save()
                logger.notice("debug config save ok=\(ok, privacy: .public)")
            }
        case let .panelDrag(from, to, via, inGallery):
            panelDrag(from: from, to: to, via: via, inGallery: inGallery)
        case let .panelClick(at, inGallery):
            panelClick(at: at, inGallery: inGallery)
        case let .windowClick(window, at):
            windowClick(named: window, at: at)
        case let .windowKey(window, key, command):
            windowKey(named: window, key: key, command: command)
        case let .panelScroll(at, dy, trackpad, steps):
            panelScroll(at: at, dy: dy, trackpad: trackpad, steps: steps)
        case let .panelPin(on):
            MenuBarPanelDebugState.pinned = on
            logger.notice("debug panel pin \(on, privacy: .public)")
        case let .panelLook(unavailable, appearance):
            if let unavailable { MenuBarPanelDebugState.forcesUnavailable = unavailable }
            if let appearance { MenuBarPanelDebugState.appearance = appearance == "auto" ? nil : appearance }
            logger.notice("debug panel look unavailable=\(MenuBarPanelDebugState.forcesUnavailable, privacy: .public) appearance=\(MenuBarPanelDebugState.appearance ?? "auto", privacy: .public)")
        case let .starPrompt(state):
            StarPromptCenter.shared.setDebug(state)
            logger.notice("debug star prompt \(state?.rawValue ?? "auto", privacy: .public)")
        case let .fillSweep(state):
            let now = Int64(Date().timeIntervalSince1970)
            LyricsFillSweep.debugStatus = state.map {
                .init(running: $0 == .running, manual: false, total: 40, done: $0 == .finished ? 40 : 12, filled: 5, current: nil,
                      startedAt: now - 300, updatedAt: now, finishedAt: $0 == .running ? nil : now, cancelled: nil,
                      pausedLowPower: $0 == .paused ? true : nil)
            }
            logger.notice("debug fill sweep \(state?.rawValue ?? "auto", privacy: .public)")
        case let .holdOpens(on):
            ExternalOpener.holding = on
            if on { ExternalOpener.held = [] }
            logger.notice("debug hold opens \(on, privacy: .public)")
        case let .panelLayout(json):
            AppSettings.shared.menuBarPanelLayout = MenuBarPanelLayout.decode(json)
            logger.notice("debug panel layout \(AppSettings.shared.menuBarPanelLayout.encoded(), privacy: .public)")
        case let .reportingSwitchHint(bundleID):
            NotificationCenter.default.post(name: PlayerReportingDiagnostics.reportingSwitchHintNotification, object: nil,
                                            userInfo: [PlayerReportingDiagnostics.reportingSwitchBundleIDKey: bundleID])
            logger.notice("debug reporting switch hint \(bundleID, privacy: .public)")
        case let .knockout(leg, on):
            SourceKnockout.set(leg, out: !on)
            LocalPlaybackSource.shared.simulationChanged()
        case let .updateAutoInstall(action):
            SparkleUpdaterManager.shared.debugAutoInstall(action)
        case let .updateSource(action):
            SparkleUpdaterManager.shared.debugUpdateSource(action)
        case let .updateNotes(.scroll(toBottom)):
            NotificationCenter.default.post(name: SoftwareUpdateNotesDebug.scrollNotification, object: toBottom)
            logger.notice("debug update notes scroll \(toBottom ? "bottom" : "top", privacy: .public)")
        case let .updateNotes(.changelog(language)):
            let updater = SparkleUpdaterManager.shared
            let version = updater.shownItem?.version ?? SparkleUpdaterManager.appVersionString
            let url = SoftwareUpdatePage.changelogURL(version: version, language: language ?? L10n.current)
            SoftwareUpdateNotesDebug.lastChangelogURL = url.absoluteString
            logger.notice("debug update notes changelog \(language ?? L10n.current, privacy: .public) \(url.absoluteString, privacy: .public)")
        case let .scrobbleHold(minutes, id, player):
            applyScrobbleHold(minutes: minutes, id: id, player: player)
        case let .pushHold(minutes, id):
            applyPushHold(minutes: minutes, id: id)
        case let .scrobbleHoldParked(drop):
            applyScrobbleHoldParked(drop: drop)
        case let .fullScreenGame(layer, quiet):
            FullScreenSpaceMonitor.shared.injectGameWindow(layer: layer, quiet: quiet)
            logger.notice("debug fullscreen game layer \(layer.map(String.init) ?? "off", privacy: .public) quiet \(quiet, privacy: .public)")
        case let .accessibilityAccess(snapshot):
            AccessibilityAccess.simulate(snapshot)
            AccessibilityPermission.shared.refresh()
            logger.notice("debug accessibility access \(snapshot.map(AccessibilityAccess.encode) ?? "off", privacy: .public)")
        case let .lyricsMiniPanel(on):
            LyricsMiniPanelDebug.set(on)
        case let .positionHint(on):
            MenuBarStatusItem.shared.setDebugPositionHint(on)
            logger.notice("debug position hint \(on ? "on" : "off", privacy: .public)")
        case let .idlePreview(preview):
            IdlePreviewDebug.set(preview)
        case let .menuBarOccupancy(on, frontIsSelf):
            MenuBarOccupancy.shared.setDebugActive(on, frontIsSelf: frontIsSelf)
            logger.notice("debug menubar occupancy \(on, privacy: .public) front self \(frontIsSelf, privacy: .public)")
        case let .menuBarCenter(center, ignoreNotch, screen, hover, click):
            if let ignoreNotch { MenuBarCenterLyrics.ignoresNotchForDebug = ignoreNotch }
            if let center { AppSettings.shared.menuBarLyricsPlacement = center ? .screenCenter : .statusItem }
            if let screen { AppSettings.shared.menuBarCenterScreen = screen }
            MenuBarStatusItem.shared.setNeedsRefresh()
            MenuBarStatusItem.shared.debugCenterInput(
                hover: hover, click: click.map { $0 == "right" ? MenuBarCenterLyrics.Click.menu : .primary })
            logger.notice("debug menubar center=\(String(describing: center), privacy: .public) ignoreNotch=\(String(describing: ignoreNotch), privacy: .public)")
        case let .menuBarPopover(open):
            NotificationCenter.default.post(name: menuBarPopoverNotification, object: open)
            logger.notice("debug menubar popover open=\(open ?? "off", privacy: .public)")
        case let .playerVariants(open):
            NotificationCenter.default.post(name: playerVariantsNotification, object: open)
            logger.notice("debug player variants open=\(open ?? "off", privacy: .public)")
        case let .browserExtensionCommand(bundleID, host, action, args):
            let object = args.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            nonisolated(unsafe) let sendable = object
            logger.notice("debug browser extension command \(action, privacy: .public) host=\(host, privacy: .public) browser=\(bundleID, privacy: .public)")
            DispatchQueue.global(qos: .userInitiated).async {
                let value = BrowserExtensionStore.shared.run(bundleID: bundleID, host: host, action: action, args: sendable)
                BrowserExtensionStore.shared.noteDebugCommand(action: action, value: value)
            }
        case let .browserSelfTest(bundleID):
            DispatchQueue.global(qos: .userInitiated).async {
                let result = BrowserAutomationPermission.pageReadingFamily(forBundleID: bundleID)
                    .map { String(describing: BrowserPositionProbe.selfTest(bundleID: bundleID, family: $0)) } ?? "no script interface"
                logger.notice("browser self test browser=\(bundleID, privacy: .public) result=\(result, privacy: .public)")
            }
        case let .revealTab(bundleID, platformID):
            DispatchQueue.global(qos: .userInitiated).async {
                let ok = BrowserPositionProbe.revealPlayingTab(bundleID: bundleID, platformID: platformID)
                logger.notice("debug reveal tab browser=\(bundleID, privacy: .public) platform=\(platformID, privacy: .public) ok=\(ok, privacy: .public)")
            }
        case let .browserPopover(bundleID, platformID):
            NotificationCenter.default.post(name: browserPopoverNotification, object: bundleID,
                                            userInfo: platformID.map { ["platform": $0] })
            logger.notice("debug browser popover id=\(bundleID ?? "off", privacy: .public) platform=\(platformID ?? "-", privacy: .public)")
        case let .browserPair(bundleID, platformID, on, untrust):
            if on {
                BrowserPairing.trustAndPair(bundleID, platformID: platformID)
            } else {
                BrowserPairing.unpair(bundleID, platformID: platformID)
                if untrust { Task { await FeatureSettingsStore.shared.untrust(bundleID: bundleID) } }
            }
            logger.notice("debug browser pair \(bundleID, privacy: .public) platform=\(platformID, privacy: .public) on=\(on, privacy: .public) untrust=\(untrust, privacy: .public)")
        case let .playerVariant(bundleID, on):
            FeatureSettingsStore.shared.setPlayerVariant(bundleID, on: on)
            logger.notice("debug player variant \(bundleID, privacy: .public) on=\(on, privacy: .public) off now=\(FeatureSettingsStore.shared.playerVariantsOff.sorted().joined(separator: ","), privacy: .public)")
        case let .playerVersionOverride(id, version):
            PlayerInstalledVersions.shared.applyOverride(id: id, version: version)
            logger.notice("debug player version override id=\(id ?? "off", privacy: .public) version=\(version ?? "-", privacy: .public)")
        case let .playerVersionPopover(id, action):
            playerVersionPopover(id: id, action: action)
        case let .menuBarSlot(minWidth, room, reset, taller, raise):
            MenuBarStatusItem.shared.debugSlot(minWidth: minWidth, room: room, reset: reset, taller: taller, raise: raise)
            logger.notice("debug menubar slot minWidth=\(String(describing: minWidth), privacy: .public) room=\(String(describing: room), privacy: .public) reset=\(reset, privacy: .public) taller=\(String(describing: taller), privacy: .public) raise=\(String(describing: raise), privacy: .public)")
        case let .menuBarDisplay(artwork, content, iconSize, iconStyle, hoverControls, secondary, alignment, iconAnimates,
                                 keepPaused, iconPosition, textColorHex, widthMode):
            if let artwork { AppSettings.shared.menuBarIconShowsArtwork = artwork }
            if let iconAnimates { AppSettings.shared.menuBarIconAnimates = iconAnimates }
            if let value = content.flatMap(MenuBarLyricsContent.init(rawValue:)) { AppSettings.shared.menuBarLyricsContent = value }
            if let value = iconSize.flatMap(MenuBarIconSize.init(rawValue:)) { AppSettings.shared.menuBarIconSize = value }
            if let value = iconStyle.flatMap(MenuBarIconStyle.init(rawValue:)) { AppSettings.shared.menuBarIconStyle = value }
            if let hoverControls { AppSettings.shared.menuBarHoverShowsControls = hoverControls }
            if let keepPaused { AppSettings.shared.menuBarKeepsLyricsWhenPaused = keepPaused }
            if let value = secondary.flatMap(MenuBarSecondaryChoice.init(rawValue:)) { AppSettings.shared.menuBarSecondaryChoice = value }
            if let value = alignment.flatMap(LyricsRestingAlignment.init(rawValue:)),
               LyricsRestingAlignment.menuBarOptions.contains(value) {
                AppSettings.shared.menuBarLyricsAlignment = value
            }
            if let value = iconPosition.flatMap(MenuBarLyricsIconPosition.init(rawValue:)) {
                AppSettings.shared.menuBarLyricsIconPosition = value
            }
            if let textColorHex { AppSettings.shared.menuBarLyricsTextColorHex = textColorHex }
            if let value = widthMode.flatMap(MenuBarLyricsWidthMode.init(rawValue:)) { AppSettings.shared.menuBarLyricsWidthMode = value }
            logger.notice("debug menubar display artwork=\(String(describing: artwork), privacy: .public) content=\(content ?? "-", privacy: .public) iconSize=\(iconSize ?? "-", privacy: .public) iconStyle=\(iconStyle ?? "-", privacy: .public) secondary=\(secondary ?? "-", privacy: .public) alignment=\(alignment ?? "-", privacy: .public) iconAnimates=\(String(describing: iconAnimates), privacy: .public) keepPaused=\(String(describing: keepPaused), privacy: .public) iconPosition=\(iconPosition ?? "-", privacy: .public) textColor=\(textColorHex ?? "-", privacy: .public) widthMode=\(widthMode ?? "-", privacy: .public)")
        case let .japaneseReading(style):
            AppSettings.shared.japaneseReadingStyle = style
            LocalPlaybackSource.shared.japaneseReading = style
            logger.notice("debug japanese reading \(style.rawValue, privacy: .public)")
        case let .readingPosition(position):
            AppSettings.shared.perWordReadingPosition = position
            logger.notice("debug reading position \(position.rawValue, privacy: .public)")
        case let .overlayKaraoke(on):
            AppSettings.shared.overlayLyricsKaraoke = on
            logger.notice("debug overlay karaoke \(on, privacy: .public)")
        case let .lyricsWindowControls(percent, draft):
            if draft {
                LyricsWindowControlScaleDraft.shared.percent = percent
            } else {
                LyricsWindowControlScaleDraft.shared.percent = nil
                AppSettings.shared.lyricsWindowControlScalePercent = percent
            }
            logger.notice("debug lyrics window controls \(percent, privacy: .public)% draft=\(draft, privacy: .public)")
        case let .lyricsWindowTitleSize(percent, draft):
            if draft {
                LyricsWindowControlScaleDraft.shared.titlePercent = percent
            } else {
                LyricsWindowControlScaleDraft.shared.titlePercent = nil
                AppSettings.shared.lyricsWindowTitleScalePercent = percent
            }
            logger.notice("debug lyrics window title size \(percent, privacy: .public)% draft=\(draft, privacy: .public)")
        case let .lyricsWindowTypesetting(values, draft):
            if draft {
                LyricsWindowListTuningDraft.shared.values.merge(values) { _, new in new }
            } else {
                LyricsWindowListTuningDraft.shared.values = [:]
                AppSettings.shared.lyricsWindowListTuning = AppSettings.shared.lyricsWindowListTuning.overriding(values)
            }
            let text = LyricsWindowListTuning.Item.allCases.compactMap { item in values[item].map { "\(item.rawValue)=\($0)" } }
                .joined(separator: " ")
            logger.notice("debug lyrics window typesetting \(text, privacy: .public) draft=\(draft, privacy: .public)")
        case let .lyricsWindowSubLines(values):
            AppSettings.shared.lyricsWindowSubLines = AppSettings.shared.lyricsWindowSubLines.overriding(values)
            let text = LyricsWindowSubLines.Item.allCases.compactMap { item in
                values[item].map { "\(item.rawValue)=\(item.queryValue(stored: $0))" }
            }.joined(separator: " ")
            logger.notice("debug lyrics window sublines \(text, privacy: .public)")
        case let .lyricsWindowStyle(textColor, miniLayout):
            if let textColor { AppSettings.shared.lyricsWindowTextColorMode = textColor }
            if let miniLayout { AppSettings.shared.lyricsWindowMiniLyricsLayout = miniLayout }
            logger.notice("debug lyrics window style textColor=\(textColor?.rawValue ?? "-", privacy: .public) miniLayout=\(miniLayout?.rawValue ?? "-", privacy: .public)")
        case let .lyricsWindowBackground(mode, color):
            if let mode { AppSettings.shared.lyricsWindowBackgroundMode = mode }
            if let color { AppSettings.shared.lyricsWindowBackgroundColorHex = color }
            logger.notice("debug lyrics window background mode=\(mode?.rawValue ?? "-", privacy: .public) color=\(color ?? "-", privacy: .public)")
        case let .wallpaperLuma(path, delayMs):
            DesktopWallpaperLuma.shared.setDebugOverride(path: path, delayMs: delayMs)
            logger.notice("debug wallpaper luma path=\(path ?? "off", privacy: .public) delayMs=\(delayMs, privacy: .public)")
        case let .lyricsWindowPointer(inside):
            LyricsWindowRemote.shared.simulatePointer(inside: inside)
            logger.notice("debug lyrics window pointer inside=\(inside, privacy: .public)")
        case let .motionCover(on):
            if let on { LyricsWindowMotionCover.set(on) } else { LyricsWindowMotionCover.toggle() }
            logger.notice("debug motion cover on=\(AppSettings.shared.motionCoverEnabled, privacy: .public)")
        case let .lyricsWindowActionMenu(open):
            LyricsWindowActionMenu.shared.isOpen = open
            logger.notice("debug lyrics window action menu open=\(open, privacy: .public)")
        case let .lyricsWindowHistory(open):
            LyricsWindowRemote.shared.listenHistoryRequests.send(open)
            logger.notice("debug lyrics window history open=\(open, privacy: .public)")
        case let .lyricsWindowCharts(open, kind, period):
            LyricsWindowRemote.shared.chartsSelection = (kind.flatMap(ListeningChartKind.init(rawValue:)),
                                                         period.flatMap(ListeningChartPeriod.init(rawValue:)))
            LyricsWindowRemote.shared.chartsPanelRequests.send(open)
            logger.notice("debug lyrics window charts open=\(open, privacy: .public) kind=\(kind ?? "-", privacy: .public) period=\(period ?? "-", privacy: .public)")
        case let .playCountBreakdown(uts):
            PlayCountBreakdownRemote.requests.send(uts)
            logger.notice("debug play count breakdown uts=\(uts.map { String($0) } ?? "off", privacy: .public)")
        case let .lyricsWindowTrafficHover(x, y):
            trafficHover(at: CGPoint(x: x, y: y))
        case .lyricsWindowTrafficHoverOff:
            trafficHover(at: nil)
        case let .lyricsWindowTrafficHoverLegacy(on):
            guard let window = visibleLyricsWindow else {
                logger.notice("debug lyrics window traffic hover legacy=\(on, privacy: .public): no lyrics window")
                return
            }
            let done = TitlebarButtonPlacement.rehangGroupHover(in: window, atSystemDefault: on)
            logger.notice("debug lyrics window traffic hover legacy=\(on, privacy: .public) rehung=\(done, privacy: .public)")
        case let .lyricsWindowKey(override):
            LyricsWindowRemote.shared.setKeyOverride(override)
            logger.notice("debug lyrics window key override=\(override.map { String($0) } ?? "auto", privacy: .public)")
        case let .lyricsWindowFullScreen(on):
            LyricsWindowRemote.shared.setFullScreen(on)
            logger.notice("debug lyrics window fullscreen on=\(on, privacy: .public)")
        case let .lyricsWindowPreview(mini):
            UserDefaults.standard.set(mini, forKey: LyricsWindowPreviewStage.showsMiniStorageKey)
            logger.notice("debug lyrics window preview mini=\(mini, privacy: .public)")
        case let .lyricsWindowResize(width, height):
            resizeLyricsWindow(width: width, height: height)
        case let .rainbow(overlay, notch, menuBar):
            if let overlay { AppSettings.shared.overlayRainbow = overlay }
            if let notch { AppSettings.shared.notchLyricsColor = notch ? .rainbow : .accent }
            if let menuBar { AppSettings.shared.menuBarLyricsRainbow = menuBar }
            logger.notice("debug rainbow overlay=\(String(describing: overlay), privacy: .public) notch=\(String(describing: notch), privacy: .public) menubar=\(String(describing: menuBar), privacy: .public)")
        case let .captureHide(overlay, notch, mini):
            // 悬浮歌词那颗经设置页同一个 Binding:写设置之后还要让开着的窗口生效。
            if let overlay { AutoHideItem.duringScreenCapture.binding(for: .desktopOverlay).wrappedValue = overlay }
            if let notch { AutoHideItem.duringScreenCapture.binding(for: .notch).wrappedValue = notch }
            if let mini { AppSettings.shared.lyricsWindowMiniHideDuringScreenCapture = mini }
            logger.notice("debug capture hide overlay=\(String(describing: overlay), privacy: .public) notch=\(String(describing: notch), privacy: .public) mini=\(String(describing: mini), privacy: .public)")
        case let .adHide(overlay, notch, mini):
            if let overlay { AutoHideItem.duringAds.binding(for: .desktopOverlay).wrappedValue = overlay }
            if let notch { AutoHideItem.duringAds.binding(for: .notch).wrappedValue = notch }
            if let mini { AppSettings.shared.lyricsWindowMiniHideDuringAds = mini }
            logger.notice("debug ad hide overlay=\(String(describing: overlay), privacy: .public) notch=\(String(describing: notch), privacy: .public) mini=\(String(describing: mini), privacy: .public)")
        case let .noLyricsHide(overlay, notch, mini):
            if let overlay { AutoHideItem.whenNoLyrics.binding(for: .desktopOverlay).wrappedValue = overlay }
            if let notch { AutoHideItem.whenNoLyrics.binding(for: .notch).wrappedValue = notch }
            if let mini { AppSettings.shared.lyricsWindowMiniHideWhenNoLyrics = mini }
            logger.notice("debug no-lyrics hide overlay=\(String(describing: overlay), privacy: .public) notch=\(String(describing: notch), privacy: .public) mini=\(String(describing: mini), privacy: .public)")
        case let .fullScreenHide(overlay, notch, mini):
            if let overlay { AppSettings.shared.overlayHideInFullScreen = overlay }
            if let notch { AppSettings.shared.notchHideInFullScreen = notch }
            if let mini { AppSettings.shared.lyricsWindowMiniHideInFullScreen = mini }
            logger.notice("debug fullscreen hide overlay=\(String(describing: overlay), privacy: .public) notch=\(String(describing: notch), privacy: .public) mini=\(String(describing: mini), privacy: .public)")
        case let .noLyricsTitle(overlay, menuBar):
            if let overlay { AppSettings.shared.overlayShowsTitleWhenNoLyrics = overlay }
            if let menuBar { AppSettings.shared.menuBarShowsTitleWhenNoLyrics = menuBar }
            logger.notice("debug no-lyrics title overlay=\(String(describing: overlay), privacy: .public) menubar=\(String(describing: menuBar), privacy: .public)")
        case let .touchBarDisplay(color):
            AppSettings.shared.touchBarLyricsColorMode = color
            logger.notice("debug touch bar display color=\(color.rawValue, privacy: .public)")
        case let .notchLyricsColor(color, hex):
            if let hex { AppSettings.shared.notchLyricsColorHex = hex }
            AppSettings.shared.notchLyricsColor = color
            logger.notice("debug notch lyrics color=\(color.rawValue, privacy: .public) hex=\(hex ?? "nil", privacy: .public)")
        case let .touchBarTyping(override):
            TouchBarLyricsController.shared.setTypingOverride(override)
            logger.notice("debug touch bar typing override=\(override.map { String($0) } ?? "auto", privacy: .public)")
        case let .touchBarFrontApp(override):
            TouchBarLyricsController.shared.setFrontAppOverride(override)
            logger.notice("debug touch bar front app override=\(override ?? "auto", privacy: .public)")
        case let .touchBarCollapseApps(bundles):
            AppSettings.shared.touchBarCollapseInApps = Set(bundles)
            logger.notice("debug touch bar collapse apps count=\(bundles.count)")
        case let .touchBarPauseCollapse(on, delaySecs):
            if let delaySecs { AppSettings.shared.touchBarPauseCollapseDelaySecs = delaySecs }
            if let on { AppSettings.shared.touchBarCollapseWhenPaused = on }
            logger.notice("debug touch bar pause collapse on=\(on.map { String($0) } ?? "nil", privacy: .public) delay=\(delaySecs.map { String($0) } ?? "nil", privacy: .public)")
        case let .touchBarHideCollapseKey(on):
            AppSettings.shared.touchBarHidesCollapseKey = on
            logger.notice("debug touch bar hide collapse key=\(on, privacy: .public)")
        case let .liveActivity(act):
            LiveActivityController.shared.perform(debug: act)
            logger.notice("debug live activity \(act.query.name, privacy: .public)=\(act.query.value, privacy: .public)")
        case let .dockProgress(act):
            DockProgressController.shared.perform(debug: act, outputDirectory: outputDir)
            logger.notice("debug dock progress \(act.query.name, privacy: .public)=\(act.query.value, privacy: .public)")
        case let .touchBarPlaying(override):
            TouchBarLyricsController.shared.setPlayingOverride(override)
            logger.notice("debug touch bar playing override=\(override.map { String($0) } ?? "auto", privacy: .public)")
        case let .touchBarMorePage(open, allItems):
            TouchBarLyricsController.shared.debugShowMorePage(open, allItems: allItems)
            logger.notice("debug touch bar page more=\(open, privacy: .public) allItems=\(allItems, privacy: .public)")
        case let .touchBarMoreLayout(widths):
            let url = outputDir.appendingPathComponent("touchbar-more-layout.json")
            do {
                try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
                let data = try SafeSerialization.jsonDataThrowing(TouchBarMorePageLayoutProbe.run(widths: widths, imageDirectory: outputDir),
                                                                  options: [.prettyPrinted, .sortedKeys])
                try data.write(to: url, options: .atomic)
                logger.notice("debug touch bar more layout written: \(url.path, privacy: .public)")
            } catch {
                logger.error("debug touch bar more layout failed: \(error.localizedDescription, privacy: .public)")
            }
        case let .managerInstrumental(key, on):
            Task {
                let ok = await EnrichCacheStore.shared.setInstrumental(key: key, on)
                logger.notice("debug manager instrumental on=\(on, privacy: .public) ok=\(ok, privacy: .public)")
            }
        case let .externalEdit(key):
            let parts = key.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            LyricsExternalEditor.shared.open(artist: parts.first ?? "", title: parts.count > 1 ? parts[1] : "",
                                             album: parts.count > 2 ? parts[2] : "", key: key, launchesEditor: false)
            logger.notice("debug external edit opened")
        case let .managerVisibility(override):
            NotificationCenter.default.post(name: managerVisibilityNotification, object: override.map { NSNumber(value: $0) })
            logger.notice("debug manager visibility override=\(override.map { String($0) } ?? "auto", privacy: .public)")
        case let .settingsVisibility(override):
            NotificationCenter.default.post(name: settingsVisibilityNotification, object: override.map { NSNumber(value: $0) })
            logger.notice("debug settings visibility override=\(override.map { String($0) } ?? "auto", privacy: .public)")
        case let .seasonalChristmas(override):
            SeasonalEasterEggState.shared.override = override.map { $0 ? .festival(.christmas) : .off }
            logger.notice("debug seasonal christmas override=\(override.map { String($0) } ?? "auto", privacy: .public)")
        case let .seasonalFestival(override):
            SeasonalEasterEggState.shared.override = override
            logger.notice("debug seasonal festival override=\(SeasonalEasterEgg.Forced.queryValue(override), privacy: .public)")
        case .seasonalBurst:
            SeasonalEasterEggState.shared.burstRequests.send(false)
            logger.notice("debug seasonal burst")
        case .seasonalGoldenBurst:
            SeasonalEasterEggState.shared.burstRequests.send(true)
            logger.notice("debug seasonal golden burst")
        case let .seasonalOrnament(act):
            if act.fit.changes { SeasonalEasterEggState.shared.sidebarLayout.forced = act.fit.forced }
            SeasonalEasterEggState.shared.sidebarOrnament?.perform(act)
            logger.notice("debug seasonal ornament \(act.rawValue, privacy: .public)")
        case let .seasonalPile(act):
            FestivalPileKeeper.shared.perform(act)
            logger.notice("debug seasonal pile \(act.queryValue, privacy: .public)")
        case let .screenLock(locked):
            WindowSurfaceState.setDebugScreenLocked(locked)
            logger.notice("debug screen-lock locked=\(locked, privacy: .public)")
        case let .transcriptFollow(on, download):
            if let on { AppSettings.shared.podcastTranscriptFollowsAudio = on }
            if download { PodcastTranscriptAligner.shared.downloadPack() }
            logger.notice("debug transcript-follow on=\(String(describing: on), privacy: .public) download=\(download, privacy: .public)")
        case .transcriptFollowReveal:
            TranscriptFollowCard.reveal()
            logger.notice("debug transcript-follow reveal")
        case let .songAlign(act):
            switch act {
            case .auto(let on): AppSettings.shared.lyricsAutoAlign = on
            case .listen: SongLyricsAligner.shared.request()
            case .cancel: SongLyricsAligner.shared.cancel()
            case .undo: SongLyricsAligner.shared.undo()
            case .clear: SongLyricsAligner.shared.clearAll()
            case .download: SongLyricsAligner.shared.downloadPack()
            }
            logger.notice("debug song-align \(act.queryValue, privacy: .public)")
        case let .lockVeil(state, seconds):
            ScreenLockVeil.shared.setDebug(locked: state.locked, seconds: seconds ?? 30)
            logger.notice("debug lock-veil state=\(String(describing: state), privacy: .public) veiled=\(ScreenLockVeil.shared.isVeiled, privacy: .public)")
        case let .screenHidden(seconds):
            ScreenVisibility.shared.setDebugHidden(seconds: seconds)
            logger.notice("debug screen-hidden seconds=\(seconds ?? 0, privacy: .public)")
        case let .screenVisible(seconds):
            ScreenVisibility.shared.setDebugHidden(seconds: seconds, hidden: false)
            logger.notice("debug screen-visible seconds=\(seconds, privacy: .public)")
        case let .notchLockScreen(state, session):
            NotchLockScreenPresenter.setDebug(state: state, session: session)
        case .engineRestart:
            Task {
                let ok = await EngineRestartCoordinator.shared.requestRestart()
                logger.notice("debug engine restart ok=\(ok, privacy: .public)")
            }
        case let .engineAlive(override):
            LocalPlaybackSource.shared.setEngineDaemonPresenceOverride(override)
        case let .discordDesktop(waiting, delayMs, presence):
            // 换上假答案先于开开关、关开关先于撤掉:开关开着的任何一刻都不连用户的 Discord。
            if waiting == nil, let presence { AppSettings.shared.discordPresenceEnabled = presence }
            DiscordPresenceController.shared.setDebugDesktop(waiting, delayMs: delayMs)
            if waiting != nil, let presence { AppSettings.shared.discordPresenceEnabled = presence }
        case let .controlsWithheld(override):
            LocalPlaybackSource.shared.setPlaybackControlsWithheldOverride(override)
        case let .playerCommands(blocked):
            LocalPlaybackSource.shared.setBlockedCommandsOverride(blocked)
        case let .engineBackgroundItem(disabled):
            EngineServiceManager.setBackgroundItemDisabledOverride(disabled)
        case let .lastfmStatus(keyRejected, key):
            LastfmMirrorStatusWatcher.shared.setDebugOverride(keyRejected: keyRejected, key: key)
            logger.notice("debug lastfm status override=\(keyRejected.map { $0 ? "key-rejected" : "revoked" } ?? "off", privacy: .public) key=\(key ?? "-", privacy: .public)")
        case let .lastfmRetry(count, minutes):
            LastfmMirrorStatusWatcher.shared.setRetryDebugOverride(count: count, minutes: minutes)
            logger.notice("debug lastfm retry override count=\(count.map(String.init) ?? "off", privacy: .public) minutes=\(minutes, privacy: .public)")
        case let .lastfmLocalRecent(preview):
            LastfmLocalRecentStore.shared.setPreview(preview)
            logger.notice("debug lastfm local recent preview=\(String(describing: preview), privacy: .public)")
        case let .lastfmBackfill(count):
            ScrobbleBackfillService.shared.setDebugPending(count: count)
            logger.notice("debug lastfm backfill pending=\(count.map(String.init) ?? "auto", privacy: .public)")
        case let .lastfmBackfillProgress(lookingUp):
            ScrobbleBackfillService.shared.setDebugProgress(lookingUp: lookingUp)
            logger.notice("debug lastfm backfill progress lookingUp=\(lookingUp, privacy: .public)")
        case let .lastfmBackfillResult(aborted):
            ScrobbleBackfillService.shared.setDebugResult(aborted: aborted)
            logger.notice("debug lastfm backfill result aborted=\(aborted, privacy: .public)")
        case let .listenBrainzLink(preview):
            ListenBrainzLinkPreviewStore.shared.set(preview)
            logger.notice("debug listenbrainz link preview=\(preview?.rawValue ?? "off", privacy: .public)")
        case let .accountSave(preview):
            AutosaveBarPreviewStore.shared.set(preview)
            logger.notice("debug account save preview=\(preview?.rawValue ?? "off", privacy: .public)")
        case let .applyStatus(retry):
            if retry { Task { await EngineApplyStatusBar.retryFailed() } } else { EngineApplyStatusBar.dismiss() }
            logger.notice("debug apply status \(retry ? "retry" : "dismiss", privacy: .public)")
        case let .translationService(preview):
            TranslationServiceModel.shared.setDebugPreview(preview)
            logger.notice("debug translation service preview=\(preview.map { "\($0.service.rawValue)/\($0.state.rawValue)" } ?? "off", privacy: .public)")
        case let .translationLLM(edit):
            // 跟设置里换一家、存密钥走同一套(setTranslateLLMEndpoint / 存盘),只是不动翻译开关:凑齐了也不打开大模型这一级。
            let config = ConfigStore.shared
            if let endpoint = edit.endpoint { config.setTranslateLLMEndpoint(endpoint) }
            if let model = edit.model { config.translateLLMModel = model }
            if let key = edit.key { config.translateLLMKey = key.trimmingCharacters(in: .whitespacesAndNewlines) }
            TranslationServiceModel.shared.reset(.llm)
            Task { await config.save() }
            logger.notice("debug translation llm endpoint=\(edit.endpoint.map { TranslationLLM.preset(for: $0)?.id ?? "custom" } ?? "-", privacy: .public) model=\(edit.model == nil ? "-" : "set", privacy: .public) key=\(edit.key.map { $0.isEmpty ? "clear" : "set" } ?? "-", privacy: .public)")
        case let .listenBrainzStats(preview):
            ListenBrainzStatsService.shared.setDebugPreview(preview)
            logger.notice("debug listenbrainz stats preview=\(preview?.rawValue ?? "auto", privacy: .public)")
        case let .listeningSource(source, lastfm, listenBrainz):
            // 每一项:nil = 没带、不动;"off" = 交还;别的是盖上去的值。
            func account(_ v: String?) -> Bool?? { v.map { $0 == "off" ? nil : $0 == "1" } }
            let preference: ListeningStatsSourcePreference?? = source.map { $0 == "off" ? nil : ListeningStatsSourcePreference(rawValue: $0) }
            ListeningStatsHub.shared.setDebugOverride(preference: preference, lastfm: account(lastfm), listenBrainz: account(listenBrainz))
            logger.notice("debug listening source source=\(source ?? "-", privacy: .public) lastfm=\(lastfm ?? "-", privacy: .public) listenbrainz=\(listenBrainz ?? "-", privacy: .public)")
        case let .listenBrainzLove(preview):
            ListenBrainzLoveModel.shared.setDebugPreview(preview)
            logger.notice("debug listenbrainz love preview=\(preview?.rawValue ?? "auto", privacy: .public)")
        case let .listenBrainzDelete(index, confirm):
            ListenBrainzStatsService.shared.debugDelete(index: index, confirm: confirm)
            logger.notice("debug listenbrainz delete index=\(index, privacy: .public) confirm=\(confirm, privacy: .public)")
        case let .listenBrainzHistory(preview):
            ListenBrainzStatsService.shared.history.setDebugPreview(preview)
            logger.notice("debug listenbrainz history preview=\(preview?.state.rawValue ?? "auto", privacy: .public)")
        case let .statsView(service, kind, period, span, detail, expand):
            let chart = service == "lastfm" ? ListeningChartCardKeys.lastfm : .listenBrainz
            let footprint = service == "lastfm" ? ListeningFootprintKeys.lastfm : .listenBrainz
            let d = UserDefaults.standard
            if let kind { d.set(kind, forKey: chart.kind) }
            if let period { d.set(period, forKey: chart.period) }
            if let span { d.set(span, forKey: footprint.span) }
            if let detail { d.set(detail == "none" ? "" : detail, forKey: footprint.detail) }
            if let expand {
                NotificationCenter.default.post(name: ListeningChartCardKeys.debugExpand, object: chart.kind, userInfo: ["artist": expand])
            }
            logger.notice("debug stats view service=\(service, privacy: .public) kind=\(kind ?? "-", privacy: .public) period=\(period ?? "-", privacy: .public) span=\(span ?? "-", privacy: .public) detail=\(detail ?? "-", privacy: .public)")
        case let .failureBeep(muted):
            UserDefaults.standard.set(muted, forKey: ListeningFailureBeep.muteKey)
            logger.notice("debug failure beep muted=\(muted, privacy: .public)")
        case let .listeningLoveToggle(row):
            if let row {
                let rows = ListenBrainzStatsService.shared.recent
                if rows.indices.contains(row) { ListenBrainzLoveModel.shared.toggleRow(rows[row]) }
            } else {
                ListeningLoveCoordinator.shared.toggle()
            }
            logger.notice("debug listening love toggle row=\(row.map(String.init) ?? "current", privacy: .public)")
        case let .listenBrainzServer(root, user, token):
            ListenBrainzStatsService.shared.setDebugServer(root.map {
                ListenBrainzEndpoint(root: ListenBrainzReadAPI.root($0), user: user, token: token, isDebugServer: true)
            })
            logger.notice("debug listenbrainz server root=\(root ?? "off", privacy: .public)")
        case let .lastfmServer(root, user):
            ListenSyncService.setDebugLastfm(root.map { LastfmDebugServer(root: $0, user: user) })
            logger.notice("debug lastfm server root=\(root ?? "off", privacy: .public)")
        case let .listenSync(direction, action):
            ListenSyncService.shared(direction).debug(action)
            logger.notice("debug listen sync dir=\(direction.rawValue, privacy: .public) action=\(String(describing: action), privacy: .public)")
        case let .listenImport(action):
            ListenImportService.shared.debug(action)
            logger.notice("debug listen import action=\(String(describing: action), privacy: .public)")
        case let .listenBrainzRecentPage(page):
            ListenBrainzStatsService.shared.goToPage(page)
            logger.notice("debug listenbrainz recent page=\(page, privacy: .public)")
        case let .feature(key, value):
            let ok = FeatureSettingsStore.shared.debugSetFileValue(key: key, json: value)
            logger.notice("debug feature \(key, privacy: .public)=\(value, privacy: .public) applied=\(ok, privacy: .public)")
        case let .listenBrainzBackfill(preview):
            ListenBrainzBackfillService.shared.setDebugPreview(preview)
            logger.notice("debug listenbrainz backfill preview=\(preview?.state ?? "auto", privacy: .public)")
        case .listenBrainzBackfillRun:
            ListenBrainzBackfillService.shared.runAgainstDebugServer()
            logger.notice("debug listenbrainz backfill run")
        case let .lastfmBackfillList(on):
            ScrobbleBackfillService.shared.listPresented = on
            logger.notice("debug lastfm backfill list=\(on, privacy: .public)")
        case let .listenBrainzBackfillList(on):
            ListenBrainzBackfillService.shared.listPresented = on
            logger.notice("debug listenbrainz backfill list=\(on, privacy: .public)")
        case let .pendingListenReveal(on):
            PendingListenDeleteReveal.shared.on = on
            logger.notice("debug pending listen reveal=\(on, privacy: .public)")
        case let .pendingListenDelete(page, index):
            switch page {
            case .lastfm: ScrobbleBackfillService.shared.debugDelete(index: index)
            case .listenbrainz: ListenBrainzBackfillService.shared.debugDelete(index: index)
            }
            logger.notice("debug pending listen delete page=\(page.rawValue, privacy: .public) index=\(index, privacy: .public)")
        case let .listenBrainzRebuildTiming(confirm, interval):
            ListenBrainzStatsService.shared.history.setDebugRebuildTiming(confirm: confirm.map(Int64.init), interval: interval.map(Int64.init))
            logger.notice("debug listenbrainz rebuild timing confirm=\(confirm ?? -1, privacy: .public) interval=\(interval ?? -1, privacy: .public)")
        case let .listenBrainzRescan(from, to):
            guard ListenBrainzStatsService.shared.debugServer != nil else {
                logger.notice("debug listenbrainz rescan refused: no debug server")
                return
            }
            ListenBrainzStatsService.shared.history.rescan(from: from, to: to)
            logger.notice("debug listenbrainz rescan from=\(from, privacy: .public) to=\(to, privacy: .public)")
        case let .listenBrainzLastfmHistory(preview):
            ListenBrainzLastfmHistoryStore.shared.setDebugPreview(preview)
            logger.notice("debug listenbrainz lastfm history state=\(preview?.rawValue ?? "auto", privacy: .public)")
        case let .listenBrainzServices(preview):
            ListenBrainzServicesMonitor.shared.setDebugPreview(preview)
            logger.notice("debug listenbrainz services spotify=\(preview?.rawValue ?? "auto", privacy: .public)")
        case let .listenBrainzWebImport(preview):
            ListenBrainzWebImportStore.shared.setDebugPreview(preview)
            logger.notice("debug listenbrainz web import state=\(preview?.rawValue ?? "auto", privacy: .public)")
        case let .listenBrainzRetry(count, minutes):
            ListenBrainzSubmitStatusWatcher.shared.setRetryDebugOverride(count: count, minutes: minutes)
            logger.notice("debug listenbrainz retry override count=\(count.map(String.init) ?? "off", privacy: .public) minutes=\(minutes, privacy: .public)")
        case let .lastfmBuiltin(rejected):
            LastfmMirrorStatusWatcher.shared.setBuiltinDebugOverride(rejected: rejected)
            logger.notice("debug lastfm builtin override=\(rejected.map { $0 ? "rejected" : "ok" } ?? "auto", privacy: .public)")
        case let .lastfmReads(rejected, key, fallback):
            // 个人 key 那一路全被拒 = 内置 key 也被拒(没有内置 key 的构建除外)。
            let ownBlocked = LastfmKeyPolicy.ReadBlock(blocked: true, builtin: false, builtinAlsoRejected: LastfmAppKeys.builtin != nil)
            LastfmMirrorStatusWatcher.shared.setReadsDebugOverride(rejected.map {
                $0 ? (key == "own" ? ownBlocked : LastfmKeyPolicy.ReadBlock(blocked: true, builtin: true))
                    : LastfmKeyPolicy.ReadBlock(blocked: false, builtin: false, fallback: fallback)
            })
            let state = fallback ? "fallback" : rejected.map { $0 ? "rejected" : "ok" } ?? "auto"
            logger.notice("debug lastfm reads override=\(state, privacy: .public) key=\(key ?? "-", privacy: .public)")
        case let .lastfmCredentials(hidden):
            LastfmStatsService.shared.debugCredentialsHidden = hidden
            logger.notice("debug lastfm credentials hidden=\(hidden, privacy: .public)")
        case let .lastfmBuiltinPro(pro, until, checkedDaysAgo):
            let term = until.flatMap {
                LastfmBuiltinProTerm.debugTerm(until: $0, checkedDaysAgo: checkedDaysAgo, account: LastfmAppKeys.builtinAccount, now: Date())
            }
            LastfmMirrorStatusWatcher.shared.setBuiltinProDebugOverride(pro: pro, term: term)
            logger.notice("debug lastfm builtin pro override=\(pro.map { $0 ? "pro" : "free" } ?? "auto", privacy: .public) until=\(until ?? "-", privacy: .public) checkedDaysAgo=\(checkedDaysAgo, privacy: .public)")
        case let .lastfmUnverifiable(action):
            let backfill = ScrobbleBackfillService.shared
            switch action {
            case "submit": backfill.runBackfill(unverifiable: true)
            case "dry-run": backfill.dryRunUnverifiable()
            case "preview-left": backfill.previewLeftToCheck()
            default: backfill.refreshPending()
            }
            logger.notice("debug lastfm unverifiable action=\(action, privacy: .public)")
        case let .lastfmOwnPro(pro):
            LastfmMirrorStatusWatcher.shared.setOwnProDebugOverride(pro: pro)
            logger.notice("debug lastfm own pro override=\(pro.map { $0 ? "pro" : "free" } ?? "auto", privacy: .public)")
        case let .lastfmRecentPage(page):
            LastfmStatsService.shared.goToPage(page)
            logger.notice("debug lastfm recent page=\(page, privacy: .public)")
        case let .lastfmKeySource(builtin):
            LastfmMirrorStatusWatcher.shared.setKeySourceDebugOverride(builtin: builtin)
            logger.notice("debug lastfm key source override=\(builtin.map { $0 ? "builtin" : "own" } ?? "auto", privacy: .public)")
        case let .lastfmLink(disconnected):
            LastfmMirrorStatusWatcher.shared.setConnectionDebugHidden(disconnected)
            logger.notice("debug lastfm link disconnected=\(disconnected, privacy: .public)")
        case let .lastfmWizard(editingKeys):
            AppActions.shared.requestLastfmWizard(editingKeys: editingKeys)
            logger.notice("debug lastfm wizard open keys=\(editingKeys, privacy: .public)")
        case .lastfmWizardClose:
            AppActions.shared.dismissLastfmWizard()
            logger.notice("debug lastfm wizard close")
        case let .onboardingStep(step):
            NotificationCenter.default.post(name: onboardingStepNotification, object: step)
            logger.notice("debug onboarding step=\(String(describing: step), privacy: .public)")
        }
    }

    /// `debug/font-family`:名单同 `LyrimuseDeepLink.fontFamilySurfaces`,两处同步改。
    private static func setFontFamily(surface: String, family: String) {
        let s = AppSettings.shared
        switch surface {
        case "overlay": s.fontFamilyName = family
        case "notch": s.notchFontFamilyName = family
        case "menubar": s.menuBarLyricsFontFamily = family
        case "window": s.lyricsWindowFontFamily = family
        case "mini": s.lyricsWindowMiniFontFamily = family
        default:
            logger.notice("debug font family: unknown surface \(surface, privacy: .public)")
            return
        }
        logger.notice("debug font family surface=\(surface, privacy: .public) family=\(family.isEmpty ? "system" : family, privacy: .public)")
    }

    // MARK: 状态快照

    /// debug/state 的 stateFiles.listenBrainz:令牌被拒(界面报的、状态文件那份、调试覆盖、换 Token 时撤掉的那一次)、
    /// 连没连(已存的配置里有没有 Token、有没有用户名,不带值)、`debug/listenbrainz-link` 此刻的状态、
    /// 「账号 Token」输入框此刻的样子(`tokenField`:在不在、有没有焦点、是否全选、是不是已存那把,不带框里的字)。
    private static func listenBrainzState() -> [String: Any] {
        let watcher = ListenBrainzSubmitStatusWatcher.shared
        let config = ConfigStore.shared
        func since(_ info: ListenBrainzSubmitStatus.Info?) -> Any { info.map { $0.since as Any } ?? NSNull() }
        return ["loaded": watcher.loaded, "since": since(watcher.info), "fileSince": since(watcher.fileInfo),
                "debugOverrideSince": since(watcher.debugOverride),
                "dismissedSince": watcher.dismissedSince.map { $0 as Any } ?? NSNull(),
                "configured": config.isListenBrainzConfigured, "readable": config.isListenBrainzReadable,
                "submit": FeatureSettingsStore.shared.listenBrainzSubmit,
                "preview": ListenBrainzLinkPreviewStore.shared.state?.rawValue ?? NSNull(),
                "tokenField": SecureFieldProbe.listenBrainzToken.snapshot(saved: config.listenbrainzToken),
                "retryBacklog": watcher.backlog, "retryDebugOverride": watcher.retryDebugOverride.map { $0.count as Any } ?? NSNull(),
                "backfill": listenBrainzBackfillState(), "services": listenBrainzServicesState(),
                "lastfmHistory": listenBrainzLastfmHistoryState(), "webImport": listenBrainzWebImportState(),
                "sync": [ListenSyncDirection.lastfmToListenBrainz.rawValue: listenSyncState(.lastfmToListenBrainz),
                         ListenSyncDirection.listenBrainzToLastfm.rawValue: listenSyncState(.listenBrainzToLastfm)],
                "import": listenImportState()]
    }

    /// stateFiles.listenBrainz.import:「从文件导入」那一行此刻画的样子(`ListenImportRowState`)、选的文件、文件里有什么、预览和上一次补交、
    /// 进度、浮层开没开。
    private static func listenImportState() -> [String: Any] {
        let service = ListenImportService.shared
        func outcome(_ o: ListenSyncService.Outcome?) -> Any {
            guard let o else { return NSNull() }
            let file: Any = o.file.map {
                ["format": $0.format, "rows": $0.rows, "listens": $0.listens, "nowPlaying": $0.nowPlaying, "invalid": $0.invalid,
                 "duplicates": $0.duplicates] as [String: Any]
            } ?? NSNull()
            return ["blocked": o.blocked ?? NSNull(), "fileError": o.fileError ?? NSNull(), "file": file, "eligible": o.eligible,
                    "matched": o.matched, "excluded": o.excluded, "inFlight": o.inFlight, "servicesUnknown": o.servicesUnknown,
                    "accepted": o.accepted, "rejected": o.rejected, "unknown": o.unknown, "remaining": o.remaining,
                    "abortedReason": o.abortedReason ?? NSNull()] as [String: Any]
        }
        return ["state": String(describing: service.state), "file": service.fileURL?.path ?? NSNull(),
                "preview": outcome(service.preview), "lastRun": outcome(service.lastRun), "previewing": service.previewing,
                "previewFailed": service.previewFailed, "readCount": service.readCount, "running": service.running,
                "runFailed": service.runFailed,
                "progress": service.progress.map { ["total": $0.total, "done": $0.done, "phase": $0.phase.map { $0 as Any } ?? NSNull()] as Any } ?? NSNull(),
                "listPresented": service.listPresented, "listCount": service.listedItems.map { $0.count as Any } ?? NSNull(),
                "canImport": ListenImportRules.canImport(service.state), "canResume": ListenImportRules.canResume(service.state)]
    }

    /// stateFiles.listenBrainz.sync:两个方向的收听同步此刻画的样子(`ListenSyncRowState`)、空跑结果、上一次真跑、勾选的来源、
    /// 浮层和确认框开没开、假 Last.fm 地址;`auto` 是下面「自动同步」那一行:打开的那一刻、画的样子、台账里最近一轮、在不在跑、
    /// 确认框开没开、此刻的间隔(秒)。
    private static func listenSyncState(_ direction: ListenSyncDirection) -> [String: Any] {
        let service = ListenSyncService.shared(direction)
        let config = ConfigStore.shared
        let own = config.lastfmScrobbleAPIKey.isEmpty ? config.lastfmAPIKey : config.lastfmScrobbleAPIKey
        let state = service.rowState(
            websiteImportsLastfm: ListenBrainzServicesMonitor.shared.services?.contains(ListenBrainzServices.lastfm) == true,
            lastfmReadsBlocked: LastfmMirrorStatusWatcher.shared.readBlock(ownKey: own).blocked)
        func outcome(_ o: ListenSyncService.Outcome?) -> Any {
            guard let o else { return NSNull() }
            return ["blocked": o.blocked ?? NSNull(), "lastfmReadable": o.lastfmReadable, "servicesUnknown": o.servicesUnknown,
                    "eligible": o.eligible, "selected": o.selected, "matched": o.matched, "excluded": o.excluded,
                    "inFlight": o.inFlight, "tooOld": o.tooOld, "sourceGrouped": o.sourceGrouped,
                    "sources": o.sources.map { ["key": $0.key, "name": $0.name, "count": $0.count] },
                    "accepted": o.accepted, "rejected": o.rejected, "unknown": o.unknown, "remaining": o.remaining,
                    "abortedReason": o.abortedReason ?? NSNull()] as [String: Any]
        }
        return ["state": String(describing: state), "pending": outcome(service.pending), "lastRun": outcome(service.lastRun),
                "countFailed": service.countFailed, "runFailed": service.runFailed, "running": service.running, "busy": service.busy,
                "progress": service.progress.map { ["total": $0.total, "done": $0.done, "phase": $0.phase.map { $0 as Any } ?? NSNull(),
                                                    "lookupDone": $0.lookupDone ?? 0, "lookupTotal": $0.lookupTotal ?? 0] as Any } ?? NSNull(),
                "selectedSources": service.selectedSources.sorted(), "listPresented": service.listPresented,
                "listCount": service.listedItems.map { $0.count as Any } ?? NSNull(), "confirmPresented": service.confirmPresented,
                "canSync": ListenSyncRules.canSync(state, counts: service.counts),
                "debugLastfmServer": ListenSyncService.debugLastfm?.root ?? NSNull(),
                "auto": listenSyncAutoState(service, lastfmReadsBlocked: LastfmMirrorStatusWatcher.shared.readBlock(ownKey: own).blocked)]
    }

    private static func listenSyncAutoState(_ service: ListenSyncService, lastfmReadsBlocked: Bool) -> [String: Any] {
        let run: Any = service.autoRun.map {
            ["at": $0.at, "sent": $0.sent, "accepted": $0.accepted, "rejected": $0.rejected, "unknown": $0.unknown,
             "blocked": $0.blocked ?? NSNull(), "error": $0.error ?? NSNull()] as [String: Any]
        } ?? NSNull()
        return ["since": FeatureSettingsStore.shared.listenSyncAutoSince(service.direction),
                "state": String(describing: service.autoState(lastfmReadsBlocked: lastfmReadsBlocked)), "run": run,
                "running": service.autoRunning, "confirmPresented": service.autoConfirmPresented,
                "interval": ListenSyncService.autoInterval]
    }

    /// stateFiles.linkedPlatforms:侧栏「关联平台」那一行此刻每个平台的状态和悬停说明那一句、行尾提示报的是哪个平台(没有为 null)、
    /// 记着的上次停留的平台页(`remembered`,没有记录为 null)和点这一行圆标以外的地方进哪个平台(`rowTarget`)。
    private static func linkedPlatformsState() -> [String: Any] {
        let watcher = ListenBrainzSubmitStatusWatcher.shared
        let platforms = LinkedPlatformSnapshot.current(config: ConfigStore.shared, lbInfo: watcher.info, lbBacklog: watcher.backlog,
                                                       lbSubmitting: FeatureSettingsStore.shared.listenBrainzSubmit,
                                                       lbHints: ListenBrainzServicesMonitor.shared.hints,
                                                       lbSync: ListenSyncService.lastfmToListenBrainzAutoProblem)
        let alert = LinkedPlatforms.alertIndex(platforms.map(\.state)).map { platforms[$0] }
        let remembered = UserDefaults.standard.string(forKey: LinkedPlatforms.lastPlatformKey)
        return ["platforms": platforms.map { ["id": $0.destination.title, "state": $0.state.id, "summary": $0.summary] },
                "alert": alert.map { ["id": $0.destination.title, "state": $0.state.id] as Any } ?? NSNull(),
                "remembered": remembered as Any? ?? NSNull(),
                "rowTarget": AccountDestination.linkedPlatformTarget(current: nil, remembered: remembered).title]
    }

    /// stateFiles.listenBrainz.backfill:「补交本机记录」此刻画的样子(待补条数、在不在跑、上一次结果)和调试盖法。
    private static func listenBrainzBackfillState() -> [String: Any] {
        let service = ListenBrainzBackfillService.shared
        let shown = service.shown
        func outcome(_ o: ListenBrainzBackfillService.Outcome?) -> Any {
            guard let o else { return NSNull() }
            return ["eligible": o.eligible, "accepted": o.accepted, "alreadyThere": o.alreadyThere, "rejected": o.rejected,
                    "remaining": o.remaining, "abortedReason": o.abortedReason ?? NSNull()] as [String: Any]
        }
        return ["pending": shown.pending.map { $0 as Any } ?? NSNull(), "running": shown.running,
                "progress": shown.progress.map { ["total": $0.total, "done": $0.done, "phase": $0.phase.map { $0 as Any } ?? NSNull(), "read": $0.read ?? 0,
                                                  "lookupDone": $0.lookupDone ?? 0, "lookupTotal": $0.lookupTotal ?? 0] as Any } ?? NSNull(),
                "lastRun": outcome(shown.lastRun), "lastRunFailed": service.lastRunFailed,
                "busy": service.busy, "countedLogAt": service.countedLogAt.map { $0.timeIntervalSince1970 as Any } ?? NSNull(),
                "countedAt": service.countedAt.map { $0.timeIntervalSince1970 as Any } ?? NSNull(),
                "listed": service.listedItems.map { $0.count as Any } ?? NSNull(),
                "debugPreview": service.debugPreview?.state ?? NSNull()]
    }

    /// stateFiles.listenBrainz.lastfmHistory:「Last.fm 上更早的收听」那一条此刻指哪条路(建议分组 / 最近记录空着时)、两个标记和调试盖法。
    private static func listenBrainzLastfmHistoryState() -> [String: Any] {
        let store = ListenBrainzLastfmHistoryStore.shared
        return ["hint": store.hint()?.rawValue ?? NSNull(), "emptyStateHint": store.hint(ignoringDismissed: true)?.rawValue ?? NSNull(),
                "dismissed": store.dismissed, "imported": store.imported,
                "lastfmReadsBlocked": ListenBrainzLastfmHistoryStore.lastfmReadsBlocked(),
                "debugPreview": store.debugPreview?.rawValue ?? NSNull()]
    }

    /// stateFiles.listenBrainz.services:ListenBrainz 网站上连着的服务、此刻的提示和调试盖法。
    private static func listenBrainzServicesState() -> [String: Any] {
        let monitor = ListenBrainzServicesMonitor.shared
        return ["services": monitor.services.map { $0.sorted() as Any } ?? NSNull(),
                "checkedAt": monitor.lastCheck.map { Int($0.at.timeIntervalSince1970) as Any } ?? NSNull(),
                "hints": monitor.hints.map { "\($0)" }, "debugPreview": monitor.debugPreview?.rawValue ?? NSNull()]
    }

    /// stateFiles.listenBrainz.webImport:网站 Last.fm 导入:下拉给不给第三项、引导第几步、导入进度、调试盖法。
    private static func listenBrainzWebImportState() -> [String: Any] {
        let store = ListenBrainzWebImportStore.shared
        let status = store.latestImport
        let state: Any = status?.state.map { "\($0)" as Any } ?? NSNull()
        return ["offered": store.offered, "guiding": store.guiding, "step": store.step?.rawValue ?? NSNull(),
                "stepNumber": store.step?.number ?? NSNull(), "submitting": store.submitting,
                "latestImport": status.map { ["state": state, "count": $0.count, "latest": $0.latest.map { $0 as Any } ?? NSNull(),
                                              "failed": $0.failed] as Any } ?? NSNull(),
                "progress": status.map { ListenBrainzWebImport.progress($0).text as Any } ?? NSNull(),
                "debugPreview": store.debugPreview?.rawValue ?? NSNull()]
    }

    /// debug/state 的 stateFiles.lastfmMirror:状态文件、调试覆盖,以及内置 key 那几项(被拒的是哪把 key、内置 key 的状态、
    /// 写入用哪把、只读请求此刻是不是在用内置的),待重发队列条数和侧栏身份区此刻挂的提示(`sidebarAlert`)。
    private static func lastfmMirrorState() -> [String: Any] {
        let watcher = LastfmMirrorStatusWatcher.shared
        let config = ConfigStore.shared
        var out: [String: Any] = ["loaded": watcher.loaded]
        out["error"] = watcher.info.map { $0.error as Any } ?? NSNull()
        out["at"] = watcher.info.map { $0.at as Any } ?? NSNull()
        out["keyRejected"] = watcher.info.map { $0.keyRejected as Any } ?? NSNull()
        out["fileError"] = watcher.fileInfo.map { $0.error as Any } ?? NSNull()
        out["debugOverride"] = watcher.debugOverride.map { ($0.keyRejected ? "key-rejected" : "revoked") as Any } ?? NSNull()
        out["key"] = watcher.info.map { ($0.key ?? "") as Any } ?? NSNull()
        out["ownKeyNeedsRelogin"] = watcher.info?.ownKeyNeedsRelogin ?? false
        out["builtinKeyRejected"] = watcher.info?.builtinKeyRejected ?? false
        out["builtinKeyState"] = "\(watcher.builtinKeyState)"
        out["scrobbleKeySource"] = config.lastfmScrobbleKeySource
        out["keySourceDebugOverride"] = watcher.keySourceDebugOverride.map { ($0 ? "builtin" : "own") as Any } ?? NSNull()
        out["connectionDebugHidden"] = watcher.connectionDebugHidden
        out["builtinPro"] = watcher.builtinPro.map { $0 as Any } ?? NSNull()
        out["builtinProCheckedAt"] = watcher.builtinProCheckedAt.map { $0 as Any } ?? NSNull()
        out["builtinProDebugOverride"] = watcher.builtinProDebugOverride.map { $0 as Any } ?? NSNull()
        out["builtinAccount"] = LastfmAppKeys.builtinAccount
        out["ownPro"] = watcher.ownProVerdict.map { $0.pro as Any } ?? NSNull()
        out["ownProAccount"] = watcher.ownProVerdict.map { $0.account as Any } ?? NSNull()
        out["ownProCheckedAt"] = watcher.ownProVerdict.map { $0.at as Any } ?? NSNull()
        out["ownProDebugOverride"] = watcher.ownProDebugOverride.map { $0 as Any } ?? NSNull()
        let own = config.lastfmScrobbleAPIKey.isEmpty ? config.lastfmAPIKey : config.lastfmScrobbleAPIKey
        out["readKeyIsBuiltin"] = LastfmAppKeys.builtin.map { LastfmAppKeys.readKey(own: own) == $0.key } ?? false
        let reads = watcher.readBlock(ownKey: own)
        out["readsBlocked"] = reads.blocked
        out["readsBlockedBuiltin"] = reads.builtin
        out["readsFallbackToBuiltin"] = reads.fallback
        out["readsBuiltinAlsoRejected"] = reads.builtinAlsoRejected
        out["readsDebugOverride"] = watcher.readsDebugOverride.map {
            ($0.blocked ? ($0.builtin ? "rejected-builtin" : "rejected-own") : $0.fallback ? "fallback" : "ok") as Any
        } ?? NSNull()
        out["retryQueued"] = watcher.retryQueue.count
        out["retryDebugOverride"] = watcher.retryDebugOverride.map { $0.count as Any } ?? NSNull()
        let alert = LastfmAccountAlertStore.shared.alert
        out["sidebarAlert"] = alert.map { ["kind": $0.id, "level": $0.level.rawValue, "message": $0.message] as Any } ?? NSNull()
        out["statsKeyRejected"] = LastfmStatsService.shared.keyRejected
        out["statsBuiltinAlsoRejected"] = LastfmStatsService.shared.builtinAlsoRejected
        out["statsReadsUseBuiltinKey"] = LastfmStatsService.shared.readsUseBuiltinKey
        let backfill = ScrobbleBackfillService.shared
        out["backfillBusy"] = backfill.busy
        let shownProgress = backfill.shownProgress
        out["backfillRunning"] = shownProgress.running
        out["backfillProgress"] = shownProgress.progress.map {
            ["total": $0.total, "done": $0.done, "phase": $0.phase.map { $0 as Any } ?? NSNull(),
             "lookupDone": $0.lookupDone ?? 0, "lookupTotal": $0.lookupTotal ?? 0] as Any
        } ?? NSNull()
        out["backfillDebugProgress"] = backfill.debugProgress != nil
        out["backfillDebugResult"] = backfill.debugLastRun != nil
        out["pendingEligible"] = backfill.pending.map { $0.eligible as Any } ?? NSNull()
        out["unverifiable"] = backfill.pending.map { $0.unverifiable as Any } ?? NSNull()
        out["unverifiableDryRun"] = backfill.unverifiableDryRun.map { ["eligible": $0.eligible, "uts": $0.items.map(\.uts)] as Any } ?? NSNull()
        out["lastRun"] = backfill.lastRun.map {
            ["accepted": $0.accepted, "quarantined": $0.quarantined, "ignored": $0.ignored, "leftToCheck": $0.leftToCheck] as Any
        } ?? NSNull()
        return out
    }

    /// 验证脚本读这一份断言,不靠截图:开着哪些窗口、各自在哪、面板翻在哪一格、当前播放到哪一句、各开关。
    static func state() -> [String: Any] {
        let s = AppSettings.shared
        let p = PlaybackCoordinator.shared
        let defaults = UserDefaults.standard
        let windows: [[String: Any]] = NSApp.windows.filter(\.isVisible).map { w in
            [
                "identifier": w.identifier?.rawValue ?? "",
                "title": w.title,
                "class": String(describing: type(of: w)),
                "frame": [w.frame.origin.x, w.frame.origin.y, w.frame.width, w.frame.height],
                "styleMask": w.styleMask.rawValue,
                "resizable": w.styleMask.contains(.resizable),
                "contentMinSize": [w.contentMinSize.width, w.contentMinSize.height],
                "isKey": w.isKeyWindow,
                "onActiveSpace": w.isOnActiveSpace,
                "occlusionVisible": w.occlusionState.contains(.visible),
                "level": w.level.rawValue,
                // 隐身压着的窗口回到桌面以上时的层级(置顶、抬层照记);没压着是 null。
                "levelWhenShown": WindowActivation.levelBeforeHiding(w).map { $0.rawValue as Any } ?? NSNull(),
                // `screencapture -x -o -l <windowNumber>` 用的窗口号;invisible = 隐身开窗压在墙纸后面(14 章决策 218)。
                "windowNumber": w.windowNumber,
                "invisible": WindowActivation.isHidden(w),
                "appearance": w.effectiveAppearance.name.rawValue,
            ]
        }
        let blockedCommands: [String] = p.blockedCommands.map(\.name).sorted()
        // 位置在这一刻算的:文件落盘要晚几十到几百毫秒,拿它跟外面的时间对时用这一项,别用文件的修改时间。
        let positionAt = Date()
        let positionAtMs: Any = Int64((positionAt.timeIntervalSince1970 * 1000).rounded())
        let position = p.anchor?.extrapolatedPositionMs(now: positionAt) ?? p.pausedPositionMs
        // 界面上的位置和总时长(进度条、剩余时间用的那一对),跟 `positionMs` 的差别是在放那一版比锚点时长长时不在锚点时长处停住。
        let shownPosition = p.anchor.map { $0.shownPositionMs(now: positionAt, playingDurationMs: p.currentDurationMs) } ?? p.pausedPositionMs
        let shownDuration = ProgressAnchor.shownDurationMs(anchor: p.anchor, playingDurationMs: p.currentDurationMs)
        return [
            // isActive 在菜单栏面板当 key 时也是真(面板不激活 App);前台是不是本 App 看 isFrontmost。
            "app": ["pid": ProcessInfo.processInfo.processIdentifier, "isActive": NSApp.isActive,
                    "isFrontmost": NSWorkspace.shared.frontmostApplication?.processIdentifier
                        == ProcessInfo.processInfo.processIdentifier],
            "windows": windows,
            "previews": LyricsPreviewDebugState.snapshot,
            "menuBarCenter": MenuBarStatusItem.shared.centerDebugState,
            "menuBarOccupancy": MenuBarOccupancy.shared.debugState,
            "statusItem": MenuBarStatusItem.shared.statusItemDebugState,
            // 灵动岛关着时不碰 `.shared`:一读就会建出整套窗口控制器和订阅。
            "notch": AppSettings.shared.notchOverlayEnabled ? NotchLyricsWindowController.shared.debugState as Any : NSNull(),
            // 「锁屏时显示」那份:露没露、解锁兜底轮询在不在跑、有没有一次后台读没回来、`debug/notch-lock-screen` 的模拟值。
            "notchLockScreen": NotchLockScreenPresenter.debugState,
            // 灵动岛预设:当前对得上哪套(nil = 自定义)、我的预设、有没有「之前的自定义」可恢复、编辑台预览此刻悬停在哪一套。
            "notchPreset": ["current": NotchStylePreset.currentMatch(AppSettings.shared)?.id ?? NSNull(),
                            "hover": NotchPresetHoverPreview.shared.shownID ?? NSNull(),
                            "label": NotchStylePreset.currentLabel,
                            "custom": AppSettings.shared.customNotchPresets.map { ["id": $0.id, "name": $0.name] },
                            "restorable": UnsavedNotchPresetSnapshot.restorable(AppSettings.shared) != nil] as [String: Any],
            "realAudio": RealAudioMeter.shared.debugState,
            "transcriptAlign": PodcastTranscriptAligner.shared.debugState,
            "songAlign": SongLyricsAligner.shared.debugState,
            // 辅助功能权限放行到哪一步、盯着的 App 里放行了哪些;`simulated` 是 `debug/accessibility-access` 注入的。
            "accessibility": ["scope": AccessibilityPermission.shared.snapshot.scope.rawValue,
                              "allowed": AccessibilityPermission.shared.snapshot.allowed.sorted(),
                              "scoped": AccessibilityAccess.isScoped,
                              "simulated": AccessibilityAccess.simulated != nil,
                              "canPostEvents": AccessibilityAccess.canPostEvents] as [String: Any],
            // 被全屏占着的屏(原生 + 无边框)、无边框全屏的层级、`debug/fullscreen-game` 注入的层级。
            "fullScreen": ["displays": FullScreenSpaceMonitor.shared.fullScreenDisplays.sorted(),
                           "borderlessLayers": FullScreenSpaceMonitor.shared.borderlessLayers,
                           "injectedGameLayer": FullScreenSpaceMonitor.shared.injectedGameLayer.map { $0 as Any } ?? NSNull(),
                           // 无边框全屏最近一次在后台问到的前台 App,和此刻开没开每 2 秒的补查。
                           "front": FullScreenSpaceMonitor.shared.lastFront.map {
                               ["pid": $0.pid, "regular": $0.isRegularApp] as [String: Any]
                           } ?? NSNull(),
                           "borderlessPolling": FullScreenSpaceMonitor.shared.isPollingBorderless,
                           // 补查的消费者个数、停表以来结果旧没旧、注入是不是安静注入。
                           "borderlessConsumers": FullScreenSpaceMonitor.shared.borderlessConsumerCount,
                           "borderlessStale": FullScreenSpaceMonitor.shared.isBorderlessStale,
                           "injectedQuietly": FullScreenSpaceMonitor.shared.injectedQuietly]
                as [String: Any],
            "lyricsWindowChrome": LyricsWindowRemote.shared.chromeDebugState,
            "lyricsMiniPanel": LyricsMiniPanelDebug.state,
            "idlePreview": IdlePreviewDebug.state,
            // 停播页「你的常听」此刻能画的几位(当前数据源),没有时空数组。
            "idleWeekArtists": IdleWeekArtistsModel.shared.debugState(ListeningStatsHub.shared.source),
            // 屏上那扇歌词窗口里的图层歌词列表:行数、其中建着图层的几行(长内容只建视口附近的),定格重套了几行(最近一次、累计),悬停哪一行,滚动后重判悬停几次、其中问了 WindowServer 几次。
            "lyricsLayerLists": (visibleLyricsWindow.map(layerLists(in:)) ?? []).map {
                ["rows": $0.rowCount, "builtRows": $0.builtRowCount, "lastRestRepaints": $0.lastRestRepaints, "totalRestRepaints": $0.totalRestRepaints,
                 "hoveredLine": $0.hoveredLine.map { $0 as Any } ?? NSNull(),
                 "hoverRechecks": $0.hoverRechecks, "hoverWindowQueries": $0.hoverWindowQueries] as [String: Any]
            },
            // 歌词窗口半透明背景读到的壁纸亮度(后台读,见 `DesktopWallpaperLuma`)。
            "wallpaperLuma": DesktopWallpaperLuma.shared.debugState,
            "discord": DiscordPresenceController.shared.debugState,
            "windowTime": WindowTimeObserver.debugState,
            // 设置页的卡片列从启动起排了几次。预览装在自己的托管视图里(`IsolatedPreview`),放着歌停在一页上时不该涨。
            "settingsLayouts": Int(SettingsLayoutCounter.shared.count),
            // 悬浮歌词关着时不碰 `.shared`:读一下就会建出窗口。
            "overlay": AppSettings.shared.classicOverlayEnabled ? LyricsOverlayWindowController.shared.debugState as Any : NSNull(),
            "menuBarPanel": ["open": MenuBarStatusItem.shared.isPanelOpen,
                             "look": ["unavailable": MenuBarPanelDebugState.forcesUnavailable,
                                      "appearance": MenuBarPanelDebugState.appearance ?? "auto"] as [String: Any],
                             "anchor": MenuBarStatusItem.shared.panelDebugAnchor.map { $0 as Any } ?? NSNull(),
                             "quick": MenuBarPanelDebugState.quickTarget.map { $0 as Any } ?? NSNull(),
                             "editing": MenuBarPanelDebugState.editing,
                             "layout": AppSettings.shared.menuBarPanelLayout.encoded()],
            // 面板顶部「点个 star」:从哪天起算、记了几首、处理过没有、此刻打开面板出不出。
            "starPrompt": StarPromptCenter.shared.debugState,
            "knockedOut": SourceKnockout.knockedOut,
            // Serato DJ 遥控协议:监听端口、连接、配对着没有、能不能当真、屏上哪一台、各台推来的样子。
            "seratoRemote": SeratoRemote.shared.debugState,
            // ytm-rs 遥控接口:连没连上、最近一帧、夹出来的开播时刻、这一拍位置用的哪一份(system / waiting / clock)。
            "ytmRsRemote": YtmRsRemote.shared.debugState,
            "softwareUpdate": SparkleUpdaterManager.shared.debugState,
            // 「软件更新」页发版说明块:内容多高、最多多高、滚到哪儿、「更新日志」上次算出的地址(debug/update-notes)。
            "updateNotes": SoftwareUpdateNotesDebug.state,
            // 设置窗口节日彩蛋:此刻是哪个节日(festival,none = 没有)、调试深链强制的(festivalOverride,auto = 跟日期走)、
            // 按日期是哪个(festivalByDate);christmas* 三项是圣诞那一份:强制的开关(null = 跟日期走)、按日期在不在季节里、此刻开不开。
            // dockIcon 是程序坞图标此刻用的哪个节日的图(none = 原图标),dockIconSetMilliseconds 是最近一次设它占主线程多久。
            // inAppIcon 是关于页、软件更新页、更新内容窗口用的那张(pending = 启动后第一张还没读好);
            // notchIdleIcon 是灵动岛空闲图标最近画的那张(null = 本进程里没画过)。
            "seasonal": SeasonalEasterEggState.shared.debugState,
            // 彩蛋链接 lyrimuse://confetti:最近一次请求的结果(fired / throttled / hidden)、放过几把、登记了几个灵动岛实例。
            "confetti": NotchConfettiCenter.shared.debugState,
            // 装着的自定义歌词来源和选的文件夹判成「无法访问」的那几个(后台判完才发布,14 章决策 278)。
            "lyricPlugins": ["installed": LyricPluginStore.shared.installed.map(\.id),
                             "foldersGone": LyricPluginStore.shared.foldersGone.sorted()],
            "menuBarUpdateDot": MenuBarStatusItem.shared.updateDotShown,
            // 导入字体(字体选单「已导入」区)、此刻能用的字体族(后台重读好之前是 null)、五处字体设置(空串 = 系统字体),
            // 歌词窗口读音 / 译文两处(空串 = 跟随正文)。
            "fonts": [
                "imported": CustomFontStore.shared.fonts.map { ["family": $0.familyName, "files": $0.fileNames] },
                "available": CustomFontStore.shared.availableFamilies.map { $0.sorted() as Any } ?? NSNull(),
                "settings": ["overlay": s.fontFamilyName, "notch": s.notchFontFamilyName, "menubar": s.menuBarLyricsFontFamily,
                             "window": s.lyricsWindowFontFamily, "mini": s.lyricsWindowMiniFontFamily,
                             "window-romanization": s.lyricsWindowRomanizationFontFamily,
                             "window-translation": s.lyricsWindowTranslationFontFamily],
            ] as [String: Any],
            // 跟着窗口走的轮询拍子(`WindowBoundTicker`):此刻在不在走、一共发过几拍,按名字。
            "windowTickers": WindowBoundTicker.debugState,
            "hiddenPollers": HiddenAwarePoller.debugState,
            "playheadSliders": PlayheadSliderAudience.debugState,
            "windowCoverage": WindowCoverageMonitor.debugState,
            "screenVisibility": ScreenVisibility.shared.debugState,
            // `debug/hold-opens` 开着时点了没打开、只记下的外部链接,按点的先后。
            "heldOpens": ["holding": ExternalOpener.holding, "urls": ExternalOpener.held],
            // 读取器此刻解到哪一版;`published` 是按版本重算的各处订阅的那个信号(`enrichContentVersion`)。
            "enrichCache": EnrichCacheReader.debugState.merging(
                ["published": LocalPlaybackSource.shared.enrichContentVersion?.description ?? NSNull()]) { a, _ in a },
            // 设置页「网页版」卡每个平台配了哪些浏览器、「+」菜单列哪些(跟菜单同一个函数)、
            // 引导页「配对浏览器」那一步铺哪些(含已配对),都按界面上的顺序。
            "webPlayers": Dictionary(uniqueKeysWithValues: BrowserPositionProbe.supportedPlatforms.map { platform in
                (platform.id, ["paired": BrowserPairing.pairedBrowsers(platformID: platform.id),
                               "menu": BrowserPairing.addableBrowsers(platformID: platform.id),
                               "candidates": BrowserPairing.candidateBrowsers(platformID: platform.id)])
            }),
            // 播放源交出来的那张封面(高清替代之前),验证封面退到了哪一条来源时跟文件的哈希对。
            "artwork": LocalPlaybackSource.shared.artworkData.map { data -> Any in
                ["bytes": data.count,
                 "sha256": SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()]
            } ?? NSNull(),
            // 版本浮层的门控:生效的排除表、最近一次被挡下的版本,和这一拍取快照失败的原因(见 02 章决策 362)。
            "playerVariants": [
                "off": PlayerVariants.excluded.sorted(),
                "lastDropped": PlayerVariants.lastDropped.map { d -> Any in
                    ["bundleID": d.bundleID, "at": ISO8601DateFormatter().string(from: d.at), "count": d.count]
                } ?? NSNull(),
                "snapshotFailure": MediaControlClient.lastSnapshotFailure?.rawValue ?? NSNull(),
            ] as [String: Any],
            // 设置「播放器」页的版本落后判断:从各播放器 App 包真读到的版本和那份包的位置、`debug/player-version` 塞的假版本、
            // 忽略到哪个大版本、此刻在提示的 bundle id(见 14 章决策 386)。那一页开过之后才有读数。
            "playerVersions": [
                "readAt": PlayerInstalledVersions.shared.readAt.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull(),
                "read": PlayerInstalledVersions.shared.versions,
                "paths": PlayerInstalledVersions.shared.paths,
                "overrides": PlayerInstalledVersions.shared.overrides,
                "ignored": PlayerVersionIgnoreStore.shared.ignored,
                "stale": PlayerVersionPrompt.staleByPlayer(features: .shared).values.flatMap { $0.map(\.bundleID) }.sorted(),
            ] as [String: Any],
            // Firefox 系浏览器扩展通道:监听状态、连着的浏览器、各浏览器最近一次连上的时刻、各标签页最近一份报告(见 02 章决策 365)。
            "browserExtension": [
                "server": String(describing: BrowserExtensionServer.shared.state),
                "connected": BrowserExtensionServer.shared.connectedBrowsers.sorted(),
                "lastCommand": BrowserExtensionStore.shared.lastDebugCommand().map { c -> [String: Any] in
                    ["action": c.action, "value": c.value ?? NSNull(), "at": ISO8601DateFormatter().string(from: c.at)]
                } ?? NSNull(),
                "lastSeen": BrowserExtensionServer.shared.lastSeen.mapValues { ISO8601DateFormatter().string(from: $0) },
                "reports": BrowserExtensionStore.shared.allReports().mapValues { reports in
                    reports.map { r -> [String: Any] in
                        ["tab": r.tab, "title": r.title, "artist": r.artist, "album": r.album, "probe": r.probe,
                         "position": r.position, "duration": r.duration, "paused": r.paused,
                         "ageSeconds": Date().timeIntervalSince(r.readAt), "ident": r.ident]
                    }
                },
            ] as [String: Any],
            "playback": [
                "title": p.title, "artist": p.artist, "album": p.album, "playing": p.isPlayingNow,
                "player": p.resolvedPlayerDisplayName ?? "",
                // 调试深链 `expect` 对的就是它(内置播放器的 id,别的为空串)。
                "playerID": p.currentPlayerID ?? "",
                "positionMs": position.map { $0 as Any } ?? NSNull(),
                "shownPositionMs": shownPosition.map { $0 as Any } ?? NSNull(),
                "positionAtMs": positionAtMs,
                "shownDurationMs": shownDuration.map { $0 as Any } ?? NSNull(),
                "anchorDurationMs": p.anchor.map { $0.durationMs as Any } ?? NSNull(),
                "lineIndex": p.currentLineIndex.map { $0 as Any } ?? NSNull(),
                "line": p.currentLine?.plainText ?? "",
                "lineRomanization": p.currentLine?.romanization ?? "",
                "trackLyricsOffsetMs": p.trackLyricsOffsetMs,
                // 报上来的 bundle id,和歌词时间轴此刻实际加的总偏移(基准 + 单曲 + 歌词自带的)。
                "bundleID": LocalPlaybackSource.shared.lastResolvedBundleID ?? "",
                "lyricsOffsetMs": p.currentLyricsOffsetMs,
                "playMode": p.playbackMode.map { $0.rawValue as Any } ?? NSNull(),
                // 播放控制此刻被拦下时三键画灰、悬停说的那句;没拦下是 null。
                "controlsWithheldReason": p.playbackControlsWithheldReason ?? NSNull(),
                // 播放器标成不可用的指令(画灰、不发),和此刻各处进度条能不能拖。
                "blockedCommands": blockedCommands,
                "acceptsSeek": p.acceptsSeek,
                "favorited": p.isFavorited.map { $0 as Any } ?? NSNull(),
                "volume": p.soundVolume.map { $0 as Any } ?? NSNull(),
                "volumeHint": p.volumeHint ?? NSNull(),
                "volumeHintLevel": p.volumeHintLevel ?? NSNull(),
                // 此刻叠在封面卡上的动态封面文件名;总开关关着、这首没有、没地方显示时是 null。
                "motionCoverFile": p.motionCoverFile?.lastPathComponent ?? NSNull(),
            ],
            "settings": [
                "overlay": s.classicOverlayEnabled, "notch": s.notchOverlayEnabled, "menuBar": s.showLyricsInMenuBar,
                "touchBar": s.showLyricsInTouchBar, "liveActivity": s.showLiveActivity, "lockPosition": s.lockPosition,
                "overlayTranslation": s.overlayShowTranslation, "windowTranslation": s.showTranslation,
                "overlayRomanization": s.overlayShowRomanization, "windowRomanization": s.showRomanization,
                "lyricsWindowOpen": defaults.bool(forKey: LyricsWindowSession.openKey),
                "lyricsWindowMini": defaults.bool(forKey: LyricsWindowSession.miniModeKey),
                "lyricsWindowInvisibleOpen": LyricsWindowOpenRecord.isInvisibleOpen(defaults),
                "motionCover": s.motionCoverEnabled,
            ],
            "appearance": ["mode": s.appearanceMode.rawValue, "app": NSApp.effectiveAppearance.name.rawValue,
                           "systemDark": SystemAppearanceStore.shared.isDark,
                           "menuBarDark": MenuBarAppearanceStore.shared.isDark],
            "checkpoint": checkpointSaved != nil,
            "fullDiskAccess": FullDiskAccessPermission.shared.debugState,
            // 设置窗口侧栏那条健康检查此刻的结论(没开着设置窗口为 null)和有没有引擎重启在走。
            "playerHealth": PlayerHealthMonitor.visible?.debugState as Any? ?? NSNull(),
            "engineRestarting": EngineRestartCoordinator.shared.isRestarting,
            // 账号配置有没有没存进去的改动,和底部那条失败提示此刻写的什么(null = 没有提示)。
            "configSave": ["dirty": ConfigStore.shared.isDirty, "error": ConfigStore.shared.lastError as Any? ?? NSNull()],
            "touchBarAvailability": TouchBarAvailability.shared.debugState,
            "touchBar": TouchBarLyricsController.shared.debugState,
            "liveActivity": LiveActivityController.shared.debugState,
            // Dock 图标上的播放进度:画到第几格、定时器还剩几秒(null = 没有定时)、重画和定时各几次、图块上此刻是什么。
            "dockProgress": DockProgressController.shared.debugState,
            // Dock 右键菜单此刻有哪几条(只读标题,不弹菜单)。
            "dockMenu": DockMenuController().makeMenu().items.map(\.title),
            // 后台读的状态文件此刻发布出来的结论:Last.fm 镜像(`loaded` 为 false = 第一次还没读完)、引擎报的网络不通、
            // ListenBrainz 令牌被拒、网页推送判定、Last.fm 统计读到的 feed、逐字格式切换那一行、登录项上次问到的系统状态。
            "stateFiles": [
                "lastfmMirror": lastfmMirrorState(),
                "engineNetworkDown": LocalPlaybackSource.shared.engineNetworkDown,
                "engineNotRunning": LocalPlaybackSource.shared.engineNotRunning,
                "listenBrainz": listenBrainzState(),
                "linkedPlatforms": linkedPlatformsState(),
                "translationService": TranslationServiceModel.shared.debugState,
                "relayPush": String(describing: RelayPushStatusWatcher.shared.verdict),
                "lastfmStats": LastfmStatsService.shared.debugState,
                "lastfmLocalRecent": LastfmLocalRecentStore.shared.debugState,
                "pendingListenCovers": PendingListenCovers.shared.debugState,
                "listeningStats": ListeningStatsHub.shared.debugState,
                "wordFormatSwitch": String(describing: LyricsWordFormatSwitchMonitor.shared.display),
                "loginItem": LoginItemManager.shared.lastStatus.map { String(describing: $0) as Any } ?? NSNull(),
            ],
            "simulation": PlaybackSimulation.current.map { sim -> Any in
                ["title": sim.title, "artist": sim.artist, "positionSecs": sim.elapsed(at: Date()),
                 "playingDurationSecs": sim.playingDuration.map { $0 as Any } ?? NSNull(),
                 "playing": sim.isPlaying(at: Date()), "ad": sim.ad, "idle": sim.idle]
            } ?? NSNull(),
        ]
    }

    private static func writeDiagnostics() {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let url = outputDir.appendingPathComponent("diagnostics-\(stamp).zip")
        Task { @MainActor in
            guard FileIO.createDirectory(outputDir) else { return }
            await DiagnosticsExporter.export(to: url)
            let written = FileManager.default.fileExists(atPath: url.path)
            logger.notice("debug diagnostics \(written ? "written" : "failed", privacy: .public): \(url.path, privacy: .public)")
        }
    }

    /// `debug/app-move`:同启动时那一问,只是不重开、不退出,目标默认不是「应用程序」文件夹。
    private static func appMove(source: String?, destination: String?, answer: Bool?) {
        let sourceURL = source.map { URL(fileURLWithPath: $0) } ?? Bundle.main.bundleURL
        let directory = destination.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? outputDir.appendingPathComponent("app-move-target")
        guard directory.standardizedFileURL.path != AppLocationPrompt.applicationsDirectory.path else {
            logger.error("debug app-move refused: the target must not be /Applications")
            return
        }
        Task { @MainActor in
            let location = AppLocationPrompt.kind(of: sourceURL)
            let declined = UserDefaults.standard.string(forKey: AppLocationPrompt.declinedVersionKey)
            let asks = AppLocation.shouldPrompt(location, declinedVersion: declined, currentVersion: AppLocationPrompt.currentVersion)
            var outcome = AppLocationPrompt.Outcome.notNeeded
            if asks {
                FileIO.createDirectory(directory)
                outcome = await NestedLoopLaunch.run {
                    AppLocationPrompt.ask(location: location, source: sourceURL, into: directory,
                                          activate: !WindowActivation.isBackground, answer: answer)
                }
                if outcome == .declined {
                    UserDefaults.standard.set(AppLocationPrompt.currentVersion, forKey: AppLocationPrompt.declinedVersionKey)
                }
            }
            var report: [String: Any] = ["source": sourceURL.path, "location": String(describing: location), "asks": asks,
                                         "declinedVersionBefore": declined ?? NSNull(), "outcome": String(describing: outcome)]
            if case let .moved(destination, replaced) = outcome {
                report["destination"] = destination.path
                report["replaced"] = replaced?.path ?? NSNull()
            }
            let url = outputDir.appendingPathComponent("app-move.json")
            do {
                try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
                guard let data = SafeSerialization.jsonData(report, options: [.prettyPrinted, .sortedKeys]) else { return }
                try data.write(to: url, options: .atomic)
                logger.notice("debug app-move written: \(url.path, privacy: .public)")
            } catch {
                logger.error("debug app-move failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// `debug/scrobble-hold`:改数据目录里的租约表(空了就删文件),再把改完的样子写进 debug 输出目录的 `scrobble-hold.json`,
    /// 脚本按它确认开关真的开上了。
    private static func applyScrobbleHold(minutes: Int, id: String?, player: String?) {
        let url = LyrimusePaths.configFile(ScrobbleHold.fileName)
        let leases = ScrobbleHold.updated(ScrobbleHold.leases(from: FileIO.read(url)), minutes: minutes, id: id, player: player, now: Date())
        let saved: Bool
        if leases.isEmpty {
            saved = !FileManager.default.fileExists(atPath: url.path) || FileIO.remove(url)
        } else {
            saved = ScrobbleHold.encode(leases).map { FileIO.write($0, to: url) } ?? false
        }
        if saved {
            DiscordPresenceController.shared.scrobbleHoldChanged(leases)
            LocalPlaybackSource.shared.scrobbleHoldChanged(leases)
        }
        let report = ScrobbleHold.encode(saved ? leases : []) ?? Data()
        if FileIO.createDirectory(outputDir) {
            _ = FileIO.write(report, to: outputDir.appendingPathComponent("scrobble-hold.json"))
        }
        logger.notice("debug scrobble hold minutes=\(minutes, privacy: .public) id=\(id ?? "-", privacy: .public) player=\(player ?? "-", privacy: .public) saved=\(saved, privacy: .public) holds=\(leases.count, privacy: .public)")
    }

    /// `debug/scrobble-hold-parked`:带 `drop` 时 App 两份(Discord、「上次在听」)当场放掉那个播放器停着的测试曲,引擎那份
    /// 写请求 `ScrobbleHold.unparkRequestFileName`、下一拍放掉;再把此刻三份写进回执 `scrobble-hold-parked.json`
    /// (引擎那份是它最近落盘的样子,请求还没处理时仍带着要放掉的那一首)。
    private static func applyScrobbleHoldParked(drop: String?) {
        var requested = false
        if let drop {
            DiscordPresenceController.shared.dropParkedTestTrack(bundle: drop)
            LocalPlaybackSource.shared.dropParkedTestTrack(bundle: drop)
            let request = SafeSerialization.jsonData(["bundles": [drop]], options: [.sortedKeys]) ?? Data()
            requested = FileIO.write(request, to: LyrimusePaths.configFile(ScrobbleHold.unparkRequestFileName))
        }
        let defaults = UserDefaults.standard
        func object(_ json: String?) -> Any {
            json.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [String: Any]()
        }
        let engine = FileIO.read(LyrimusePaths.configFile(ScrobbleHold.parkedFileName))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [String: Any]()
        let report: [String: Any] = [
            "discord": object(defaults.string(forKey: DiscordPresenceController.parkedTestTracksKey)),
            "lastTrack": object(defaults.string(forKey: LocalPlaybackSource.parkedTestTracksDefaultsKey)),
            "engine": engine,
            "dropRequested": requested,
        ]
        if FileIO.createDirectory(outputDir),
           let data = SafeSerialization.jsonData(report, options: [.sortedKeys, .prettyPrinted]) {
            _ = FileIO.write(data, to: outputDir.appendingPathComponent("scrobble-hold-parked.json"))
        }
        logger.notice("debug scrobble hold parked drop=\(drop ?? "-", privacy: .public) requested=\(requested, privacy: .public)")
    }

    /// 推送暂停:只写租约表,引擎每次推送前读它(pushhold.go)。当前租约写进 `push-hold.json` 回执。
    private static func applyPushHold(minutes: Int, id: String?) {
        let url = LyrimusePaths.configFile(ScrobbleHold.pushHoldFileName)
        let leases = ScrobbleHold.updated(ScrobbleHold.leases(from: FileIO.read(url)), minutes: minutes, id: id, now: Date())
        let saved: Bool
        if leases.isEmpty {
            saved = !FileManager.default.fileExists(atPath: url.path) || FileIO.remove(url)
        } else {
            saved = ScrobbleHold.encode(leases).map { FileIO.write($0, to: url) } ?? false
        }
        let report = ScrobbleHold.encode(saved ? leases : []) ?? Data()
        if FileIO.createDirectory(outputDir) {
            _ = FileIO.write(report, to: outputDir.appendingPathComponent("push-hold.json"))
        }
        logger.notice("debug push hold minutes=\(minutes, privacy: .public) id=\(id ?? "-", privacy: .public) saved=\(saved, privacy: .public) holds=\(leases.count, privacy: .public)")
    }

    private static func writeTelemetryPreview(includingToday: Bool) {
        let url = outputDir.appendingPathComponent("telemetry-preview.json")
        Task { @MainActor in
            do {
                try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
                try await TelemetryService.shared.previewHeartbeat(includingToday: includingToday).write(to: url, options: .atomic)
                logger.notice("debug telemetry preview written: \(url.path, privacy: .public)")
            } catch {
                logger.error("debug telemetry preview failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// 写 `telemetry-first-day.json`;`rehearsal` 先开 / 去掉演练记账(见 `DebugCommand.telemetryFirstDay`)。
    private static func writeTelemetryFirstDay(rehearsal: Bool?) {
        switch rehearsal {
        case true?: TelemetryFirstDay.shared.begin(day: Telemetry.day(Date()), rehearsal: true)
        case false?: TelemetryFirstDay.shared.removeRehearsal()
        case nil: break
        }
        let url = outputDir.appendingPathComponent("telemetry-first-day.json")
        Task { @MainActor in
            do {
                try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
                try TelemetryService.shared.previewFirstDay().write(to: url, options: .atomic)
                logger.notice("debug telemetry first-day written: \(url.path, privacy: .public)")
            } catch {
                logger.error("debug telemetry first-day failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// 写 `playcount-family.json`;带次数时等 Last.fm 答完才写,写完记一行日志。
    private static func writePlayCountFamily(artist: String, title: String, counts: Bool) {
        let url = outputDir.appendingPathComponent("playcount-family.json")
        Task { @MainActor in
            let probe = await LastfmStatsService.shared.probePlayCountFamily(artist: artist, title: title, withCounts: counts)
            do {
                try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                try encoder.encode(probe).write(to: url, options: .atomic)
                logger.notice("debug playcount family written: \(url.path, privacy: .public) forms=\(probe.forms.count, privacy: .public)")
            } catch {
                logger.error("debug playcount family failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// 一份调试结果写进 `outputDir` 下的 `name`,写完记一行日志。
    static func writeJSON(_ object: [String: Any], name: String) {
        let url = outputDir.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
            let data = try SafeSerialization.jsonDataThrowing(object, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url, options: .atomic)
            logger.notice("debug \(name, privacy: .public) written")
        } catch {
            logger.error("debug \(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// `debug/screen-geometry`:同诊断包里的 `screen-geometry.json`。
    private static func writeScreenGeometry() {
        Task { @MainActor in
            writeJSON(await ScreenGeometryDiagnostics.report().jsonObject(), name: ScreenGeometryReport.fileName)
        }
    }

    private static func writeState() {
        let url = outputDir.appendingPathComponent("state.json")
        do {
            try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
            let data = try SafeSerialization.jsonDataThrowing(state(), options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url, options: .atomic)
            logger.notice("debug state written: \(url.path, privacy: .public)")
        } catch {
            logger.error("debug state failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: 窗口快照

    /// 名字认这几个:settings / lyrics-manager / lyrics-search / onboarding(SwiftUI 场景 id)、lyrics-window(屏上那扇歌词窗口,
    /// 迷你面板或完整窗口)、panel(菜单栏面板)、overlay(悬浮歌词)、notch(灵动岛);都不是时按窗口标识、标题、类名里含这个名字找。
    /// 只找看得见的窗口,不为了拍照把窗口建出来。
    static func window(named name: String) -> NSWindow? {
        let visible = NSApp.windows.filter(\.isVisible)
        let key: String
        switch name {
        case "lyrics-search": key = "lyrics-quick-search"
        case "lyrics-window": return visibleLyricsWindow
        case "panel": return PanelEditBridge.shared.mainWindow.flatMap { $0.isVisible ? $0 : nil }
        case "panel-gallery": return PanelEditBridge.shared.galleryWindow.flatMap { $0.isVisible ? $0 : nil }
        default: key = name
        }
        func matches(_ w: NSWindow) -> Bool {
            (w.identifier?.rawValue.localizedCaseInsensitiveContains(key) ?? false)
                || w.title.localizedCaseInsensitiveCompare(key) == .orderedSame
                || String(describing: type(of: w)).localizedCaseInsensitiveContains(key)
        }
        return visible.first(where: matches)
    }

    /// App 自己把这扇窗画进位图(`cacheDisplay`):不需要屏幕录制权限,窗口被挡住、在别的桌面空间也画得出,锁屏时同样能用。
    /// 毛玻璃这类靠窗口服务器合成的效果画不进来(会是底色),判布局、文字、尺寸够用;要看真实合成效果仍用 `screencapture -l`。
    private static func snapshot(_ name: String) {
        guard let window = window(named: name), let view = window.contentView else {
            logger.notice("debug snapshot: no visible window named \(name, privacy: .public)")
            return
        }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let url = outputDir.appendingPathComponent("snapshot-\(name)-\(stamp).png")
        do {
            try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
            guard let png = rep.representation(using: .png, properties: [:]) else { return }
            try png.write(to: url, options: .atomic)
            logger.notice("debug snapshot written: \(url.path, privacy: .public)")
        } catch {
            logger.error("debug snapshot failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: 记下 / 恢复

    private struct Checkpoint {
        let sceneWindows: Set<String>
        let panelOpen: Bool
        let overlay: Bool
        let notch: Bool
        let menuBar: Bool
        let lockPosition: Bool
        let overlayTranslation: Bool
        let windowTranslation: Bool
        let overlayRomanization: Bool
        let windowRomanization: Bool
        let japaneseReading: JapaneseReadingStyle
        let readingPosition: PerWordReadingPosition
        let overlayKaraoke: Bool
        let nextLinePreview: Bool
        let overlayRowSpacing: (romanization: Double, translation: Double, nextLine: Double)
        let overlayTheme: ColorTheme
        let overlayGlassIntensity: OverlayGlassIntensity
        let overlayUsesLiquidGlass: Bool
        let overlayGlassStyle: LyricsGlassStyle
        let overlayGlassTuning: LyricsGlassTuning
        let overlayToolbarFollowsTheme: Bool
        let overlayHoverFade: (on: Bool, opacity: Double)
        let overlayHoverControlsTrigger: OverlayHoverControlsTrigger
        let overlayLayout: OverlayLayout
        let stored: StoredKeySnapshot
        let lyricsWindow: DebugLyricsWindowForm?
        let lyricsWindowMini: Bool
    }

    /// `debug/overlay-layout`、`overlay-text`、`overlay-place` 改的那几项。
    private struct OverlayLayout: Equatable {
        var width: Double
        var lineChange: Bool
        var nextLineScale: Double
        var overflow: OverlayLineOverflow
        var nextArrangement: OverlayNextLineArrangement
        var textOpacity: Double
        var strokeWidth: OverlayTextStrokeWidth
        var placement: OverlayPlacementMode

        @MainActor init(_ s: AppSettings) {
            width = s.overlayWidth
            lineChange = s.overlayLineChangeAnimation
            nextLineScale = s.overlayNextLineScale
            overflow = s.overlayLineOverflow
            nextArrangement = s.overlayNextLineArrangement
            textOpacity = s.overlayTextOpacity
            strokeWidth = s.textStrokeWidth
            placement = s.overlayPlacementMode
        }

        @MainActor func apply(to s: AppSettings) {
            let now = OverlayLayout(s)
            if now.width != width {
                s.overlayWidth = width
                if LyricsOverlayWindowController.isCreated { LyricsOverlayWindowController.shared.setWidth(width) }
            }
            if now.lineChange != lineChange { s.overlayLineChangeAnimation = lineChange }
            if now.nextLineScale != nextLineScale { s.overlayNextLineScale = nextLineScale }
            if now.overflow != overflow { s.overlayLineOverflow = overflow }
            if now.nextArrangement != nextArrangement { s.overlayNextLineArrangement = nextArrangement }
            if now.textOpacity != textOpacity { s.overlayTextOpacity = textOpacity }
            if now.strokeWidth != strokeWidth { s.textStrokeWidth = strokeWidth }
            if now.placement != placement { s.overlayPlacementMode = placement }
        }
    }

    private static var checkpointSaved: Checkpoint?
    /// 「调整宽度」是 `debug/overlay-controls?adjust=1` 打开的;用户自己点开的不算,`restore` 不动它。
    private static var overlayAdjusting = false

    /// 窗口里面积最大、文档比可见区高的那块滚动区(设置窗口里就是右侧那一页)。
    private static func largestVerticalScrollView(in window: NSWindow) -> NSScrollView? {
        var found: [NSScrollView] = []
        var pending: [NSView] = window.contentView.map { [$0] } ?? []
        while let view = pending.popLast() {
            if let scroll = view as? NSScrollView, let document = scroll.documentView,
               document.frame.height > scroll.contentView.bounds.height + 1 {
                found.append(scroll)
            }
            pending.append(contentsOf: view.subviews)
        }
        return found.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// 自定义歌词来源列表页:面板和删除确认都挂在它上面。
    private static func openLyricPluginsPage() {
        LyricPluginStore.shared.refresh()
        AppActions.shared.requestSettings(.lyricPlugins)
        AppActions.shared.openSettings?()
    }

    /// 验证时会开、会关的那几种窗口(SwiftUI 场景)。悬浮歌词、灵动岛、菜单栏这些常驻窗口不在这里:恢复时不碰它们的窗口,
    /// 只按开关设回去。歌词窗口也不在这里:它有迷你、完整两种形态,按形态记、按形态恢复(`restoreLyricsWindow`)。
    private static let sceneIDs = ["settings", "lyrics-manager", "lyrics-quick-search", "lyrics-share", "whats-new", "onboarding"]

    private static func openSceneWindows() -> [String: NSWindow] {
        var found: [String: NSWindow] = [:]
        for w in NSApp.windows where w.isVisible {
            guard let raw = w.identifier?.rawValue else { continue }
            if let id = sceneIDs.first(where: { raw.localizedCaseInsensitiveContains($0) }) { found[id] = w }
        }
        return found
    }

    /// 记下 / 恢复管的那些键此刻存着的值。
    private static func storedSettings() -> StoredKeySnapshot {
        StoredKeySnapshot(keys: AppSettings.debugCheckpointKeys + LyricsOverlayWindowController.placementKeys, in: .standard)
    }

    /// 记过点之后各条深链写过的键(`restoreSettingsBeforeQuit`)。只在有记点时记。
    private static var linkWrites = StoredKeyWrites()
    /// 上一次拍的那份。悬浮歌词的位置要等窗口停稳才落盘,所以深链跑完一秒后再对一次。
    private static var linkBaseline: StoredKeySnapshot?
    private static var lateLinkNote: DispatchWorkItem?
    private static let lateLinkNoteDelay: TimeInterval = 1

    /// 路由每条深链(不只 `debug/*`,开关展示面的那条也会写设置)之前、之后各调一次。
    static func linkWillRun() {
        guard checkpointSaved != nil else { return }
        if lateLinkNote != nil { noteLinkWrites() }
        linkBaseline = storedSettings()
    }

    static func linkDidRun() {
        guard checkpointSaved != nil, linkBaseline != nil else { return }
        noteLinkWrites()
        let work = DispatchWorkItem { noteLinkWrites() }
        lateLinkNote = work
        DispatchQueue.main.asyncAfter(deadline: .now() + lateLinkNoteDelay, execute: work)
    }

    private static func noteLinkWrites() {
        lateLinkNote?.cancel()
        lateLinkNote = nil
        guard checkpointSaved != nil, let before = linkBaseline else { return }
        let now = storedSettings()
        linkWrites.note(from: before, to: now)
        linkBaseline = now
    }

    private static func forgetCheckpoint() {
        lateLinkNote?.cancel()
        lateLinkNote = nil
        linkBaseline = nil
        linkWrites = StoredKeyWrites()
        checkpointSaved = nil
    }

    private static func checkpoint() {
        let s = AppSettings.shared
        checkpointSaved = Checkpoint(
            sceneWindows: Set(openSceneWindows().keys), panelOpen: MenuBarStatusItem.shared.isPanelOpen,
            overlay: s.classicOverlayEnabled, notch: s.notchOverlayEnabled, menuBar: s.showLyricsInMenuBar,
            lockPosition: s.lockPosition,
            overlayTranslation: s.overlayShowTranslation, windowTranslation: s.showTranslation,
            overlayRomanization: s.overlayShowRomanization, windowRomanization: s.showRomanization,
            japaneseReading: s.japaneseReadingStyle,
            readingPosition: s.perWordReadingPosition,
            overlayKaraoke: s.overlayLyricsKaraoke,
            nextLinePreview: s.showNextLinePreview,
            overlayRowSpacing: (s.overlayRomanizationSpacing, s.overlayTranslationSpacing, s.overlayNextLineSpacing),
            overlayTheme: ColorTheme.current(s), overlayGlassIntensity: s.overlayGlassIntensity,
            overlayUsesLiquidGlass: s.overlayUsesLiquidGlass, overlayGlassStyle: s.overlayGlassStyle,
            overlayGlassTuning: s.overlayGlassTuning,
            overlayToolbarFollowsTheme: s.overlayToolbarFollowsTheme,
            overlayHoverFade: (s.overlayFadeOnHover, s.overlayHoverOpacity),
            overlayHoverControlsTrigger: s.overlayHoverControlsTrigger,
            overlayLayout: OverlayLayout(s),
            stored: storedSettings(),
            lyricsWindow: lyricsWindowForm(),
            lyricsWindowMini: UserDefaults.standard.bool(forKey: LyricsWindowSession.miniModeKey))
        logger.notice("debug checkpoint saved")
    }

    /// 此刻歌词窗口的形态:迷你面板在就是迷你(被「暂停时隐藏」这类规则藏着、最小化着也算,面板关掉后才放掉),
    /// 否则看完整那扇在不在屏上。
    private static func lyricsWindowForm() -> DebugLyricsWindowForm? {
        if LyricsMiniPanelHost.panel != nil { return .mini }
        return fullLyricsWindow() != nil ? .full : nil
    }

    /// 屏上的完整歌词窗口。按场景 id 前缀认,同 `visibleLyricsWindow`。
    private static func fullLyricsWindow() -> NSWindow? {
        NSApp.windows.first {
            $0.isVisible && !($0 is LyricsMiniPanel) && $0.identifier?.rawValue.hasPrefix("lyrics-window") == true
        }
    }

    /// 按钮那几个动作只对此刻在提示的版本做;会打开外部链接的两个要 `debug/hold-opens` 开着,免得真弹出邮件和浏览器。
    private static func playerVersionPopover(id: String?, action: LyrimuseDeepLink.PlayerVersionPopoverAction) {
        let variant = PlayerVersionPrompt.staleByPlayer(features: .shared).values.joined().first { $0.bundleID == id }
        switch action {
        case .open, .feedback:
            NotificationCenter.default.post(name: playerVersionPopoverNotification, object: id, userInfo: ["action": action.rawValue])
        case .ignore:
            variant.map(PlayerVersionPrompt.ignore)
        case .email where ExternalOpener.holding:
            variant.map(PlayerVersionPrompt.sendEmail)
        case .github where ExternalOpener.holding:
            variant.map(PlayerVersionPrompt.openIssue)
        case .email, .github:
            logger.notice("debug player version popover \(action.rawValue, privacy: .public) refused: hold-opens is off")
        case .unignore:
            if let id { PlayerVersionIgnoreStore.shared.clear(bundleID: id) }
        }
        logger.notice("debug player version popover id=\(id ?? "off", privacy: .public) do=\(action.rawValue, privacy: .public) prompting=\(variant != nil, privacy: .public)")
    }

    /// 歌词窗口回到记下时的形态。切回 / 开回走「切换迷你」那条动作:开着就两扇交接,「开着」(`np:lyricsWindowOpen`)照旧记着;
    /// 别写成关窗再开。回到完整那扇时不激活 App,开好摆到最前不当 key;迷你面板自己上屏,不摆(07 章决策 213)。
    private static func restoreLyricsWindow(_ saved: Checkpoint) {
        let now = lyricsWindowForm()
        switch DebugLyricsWindowRestore.plan(saved: saved.lyricsWindow, now: now) {
        case .keep:
            break
        case .close:
            (now == .mini ? LyricsMiniPanelHost.panel : fullLyricsWindow())?.close()
            UserDefaults.standard.set(saved.lyricsWindowMini, forKey: LyricsWindowSession.miniModeKey)
        case let .show(mini):
            WindowActivation.beginBackground()
            LyrimuseActionRunner.perform(.toggleLyricsWindowMiniHotkey, on: mini)
            if !mini { WindowActivation.surface(identifier: "lyrics-window") }
        }
        logger.notice("debug restore lyrics window saved=\(String(describing: saved.lyricsWindow), privacy: .public) now=\(String(describing: now), privacy: .public)")
    }

    private static func endSimulation() {
        guard PlaybackSimulation.isActive else { return }
        PlaybackSimulation.end()
        NowPlayingLocalFileModel.shared.update(nil)
        LocalPlaybackSource.shared.simulationChanged()
        logger.notice("debug simulate off")
    }

    /// 关掉记下之后才开出来的场景窗口、歌词窗口回到记下时的形态、收起记下时没开的面板;开关只设有变化的那几个
    /// (走同一套开关动作,不一下闪一串回声)。模拟播放不管记下时开没开,一律收掉。
    /// 隐身开窗压在墙纸后面的场景窗(`WindowActivation.isHidden`)不管有没有记下、记下时开没开,一律关掉:用户看不见它,
    /// 只可能是验证开的。还在等列表的 `debug/lyrics-search` 作废,悬停气泡收回。见 14 章决策 227。
    private static func restore() {
        endSimulation()
        LyricsMiniPanelDebug.set(false)
        IdlePreviewDebug.set(nil)
        if NotchIdleLastTrack.debugState != nil { NotchIdleLastTrack.setDebug(nil) }
        SparkleUpdaterManager.shared.debugUpdateSource(.fail([]))
        SparkleUpdaterManager.shared.debugUpdateSource(.failDownload([]))
        SparkleUpdaterManager.shared.debugUpdateSource(.stall([]))
        SparkleUpdaterManager.shared.debugUpdateSource(.failList(false))
        SparkleUpdaterManager.shared.debugUpdateSource(.region(nil))
        SparkleUpdaterManager.shared.debugUpdateSource(.retryAfter(nil))
        SparkleUpdaterManager.shared.debugUpdateSource(.pretendOlder(false))
        SparkleUpdaterManager.shared.debugUpdateSource(.declineTakeover(false))
        ScreenLockVeil.shared.setDebug(locked: nil)
        WindowSurfaceState.setDebugScreenLocked(false)
        ScreenVisibility.shared.setDebugHidden(seconds: nil)
        if NotchLockScreenPresenter.hasDebugOverride { NotchLockScreenPresenter.setDebug(state: .system, session: .system) }
        if NotchLyricsWindowController.debugSurfaceVisible != nil { NotchLyricsWindowController.setDebugSurfaceVisible(nil) }
        // 灵动岛关着时不碰 `.shared`:一读就会建出整套窗口控制器。
        if AppSettings.shared.notchOverlayEnabled {
            NotchLyricsWindowController.shared.exitQuickEdit(.debug)
            NotchLyricsWindowController.shared.setSoundPanel(open: false, reason: .debug)
        }
        if LocalPlaybackSource.shared.hasPlaybackControlsWithheldOverride { LocalPlaybackSource.shared.setPlaybackControlsWithheldOverride(nil) }
        if LocalPlaybackSource.shared.hasBlockedCommandsOverride { LocalPlaybackSource.shared.setBlockedCommandsOverride(nil) }
        if LyricsOverlayWindowController.debugFavorited.value != nil { LyricsOverlayWindowController.debugFavorited.send(nil) }
        let hadBackdrop = LyricsOverlayWindowController.debugBackdrop != nil
        LyricsOverlayWindowController.debugBackdrop = nil
        if AppSettings.shared.classicOverlayEnabled {
            // 记下时悬浮歌词关着、期间才打开的:先关掉再交还层级和底色,不然会在用户屏幕上露一下。
            if hadBackdrop, checkpointSaved?.overlay == false { LyrimuseActionRunner.perform(.toggleOverlay, on: false) }
            if hadBackdrop { LyricsOverlayWindowController.shared.applyDebugBackdrop() }
            LyricsOverlayWindowController.shared.setDebugControls(false)
            LyricsOverlayWindowController.shared.setDebugPointer(nil)
            if overlayAdjusting { LyricsOverlayWindowController.shared.setAdjustingWidth(false) }
        }
        overlayAdjusting = false
        lyricsSearchGeneration += 1
        LyricsSearchService.setDebugMute(sources: [], hidesStored: false)
        LyricsSearchService.setDebugPad(count: 0, rowDiff: true)
        if AccessibilityAccess.simulated != nil {
            AccessibilityAccess.simulate(nil)
            AccessibilityPermission.shared.refresh()
        }
        if NotchLyricsWindowController.ignoresNotchForDebug || NotchLyricsWindowController.simulatedIsland != nil {
            NotchLyricsWindowController.ignoresNotchForDebug = false
            NotchLyricsWindowController.simulatedIsland = nil
            MenuBarCenterLyrics.simulatedIsland = nil
            MenuBarStatusItem.shared.setNeedsRefresh()
            NotificationCenter.default.post(name: NotchLyricsWindowController.debugGeometryChanged, object: nil)
        }
        if NotchLookTryout.shown != nil { NotchLookTryout.show(NotchLookTryout.saved, lyrics: nil, width: nil) }
        if !hoverNoteQuery.isEmpty {
            hoverNoteQuery = ""
            NotificationCenter.default.post(name: hoverNoteNotification, object: hoverNoteQuery)
        }
        if forcedHoverStyle != nil {
            forcedHoverStyle = nil
            NotificationCenter.default.post(name: forceHoverNotification, object: nil)
        }
        let saved = checkpointSaved
        for (id, window) in openSceneWindows() where WindowActivation.isHidden(window) || saved?.sceneWindows.contains(id) == false {
            window.close()
        }
        MenuBarStatusItem.shared.closeInvisiblePanel()
        MenuBarPanelDebugState.forcesUnavailable = false
        MenuBarPanelDebugState.appearance = nil
        PendingListenDeleteReveal.shared.on = false
        StarPromptCenter.shared.setDebug(nil)
        LyricsFillSweep.debugStatus = nil
        guard let saved else {
            logger.notice("debug restore: no checkpoint")
            return
        }
        restoreLyricsWindow(saved)
        if MenuBarStatusItem.shared.isPanelOpen && !saved.panelOpen {
            MenuBarStatusItem.shared.togglePanelFromDeepLink()
        }
        restoreSettings(saved)
        forgetCheckpoint()
        logger.notice("debug restore done")
    }

    /// 记过点、还没还原就要退出了(别的会话装机会重启 App):记点只在内存里,这时不还原,验证用的设置就留给用户了,
    /// 悬浮歌词会照验证时的样子摆到屏幕上。窗口不用管,进程马上就没了。
    /// 只退回深链写过、此刻还是那个值的键:记点忘了还原时,用户之后自己改的设置不能跟着冲回去(`StoredKeyWrites`)。
    static func restoreSettingsBeforeQuit() {
        guard checkpointSaved != nil else { return }
        if lateLinkNote != nil { noteLinkWrites() }
        let keys = linkWrites.undo(in: .standard)
        if LyricsOverlayWindowController.isCreated, keys.contains(where: LyricsOverlayWindowController.placementKeys.contains) {
            LyricsOverlayWindowController.shared.returnToSavedPlacement()
        }
        forgetCheckpoint()
        logger.notice("debug restore: quitting with a checkpoint, link writes put back: \(keys.joined(separator: " "), privacy: .public)")
    }

    private static func restoreSettings(_ saved: Checkpoint) {
        let s = AppSettings.shared
        if s.classicOverlayEnabled != saved.overlay { LyrimuseActionRunner.perform(.toggleOverlay, on: saved.overlay) }
        if s.notchOverlayEnabled != saved.notch { LyrimuseActionRunner.perform(.toggleNotchOverlayHotkey, on: saved.notch) }
        if s.showLyricsInMenuBar != saved.menuBar { s.showLyricsInMenuBar = saved.menuBar }
        if s.classicOverlayEnabled, s.lockPosition != saved.lockPosition {
            LyrimuseActionRunner.perform(.toggleLockPosition, on: saved.lockPosition)
        }
        if s.overlayShowTranslation != saved.overlayTranslation { s.overlayShowTranslation = saved.overlayTranslation }
        if s.showTranslation != saved.windowTranslation { s.showTranslation = saved.windowTranslation }
        if s.overlayShowRomanization != saved.overlayRomanization { s.overlayShowRomanization = saved.overlayRomanization }
        if s.showRomanization != saved.windowRomanization { s.showRomanization = saved.windowRomanization }
        if s.japaneseReadingStyle != saved.japaneseReading {
            s.japaneseReadingStyle = saved.japaneseReading
            LocalPlaybackSource.shared.japaneseReading = saved.japaneseReading
        }
        if s.perWordReadingPosition != saved.readingPosition { s.perWordReadingPosition = saved.readingPosition }
        if s.overlayLyricsKaraoke != saved.overlayKaraoke { s.overlayLyricsKaraoke = saved.overlayKaraoke }
        if s.showNextLinePreview != saved.nextLinePreview { s.showNextLinePreview = saved.nextLinePreview }
        // `current` 每次给一个新 id,比之前换成记下的那个。
        var theme = ColorTheme.current(s)
        theme.id = saved.overlayTheme.id
        if theme != saved.overlayTheme { saved.overlayTheme.apply(to: s) }
        if s.overlayGlassIntensity != saved.overlayGlassIntensity { s.overlayGlassIntensity = saved.overlayGlassIntensity }
        if s.overlayUsesLiquidGlass != saved.overlayUsesLiquidGlass { s.overlayUsesLiquidGlass = saved.overlayUsesLiquidGlass }
        if s.overlayGlassStyle != saved.overlayGlassStyle { s.overlayGlassStyle = saved.overlayGlassStyle }
        if s.overlayGlassTuning != saved.overlayGlassTuning { s.overlayGlassTuning = saved.overlayGlassTuning }
        if s.overlayToolbarFollowsTheme != saved.overlayToolbarFollowsTheme { s.overlayToolbarFollowsTheme = saved.overlayToolbarFollowsTheme }
        if s.overlayFadeOnHover != saved.overlayHoverFade.on {
            OverlayBehaviorItem.fadeOnHover.binding.wrappedValue = saved.overlayHoverFade.on
        }
        if s.overlayHoverOpacity != saved.overlayHoverFade.opacity { s.overlayHoverOpacity = saved.overlayHoverFade.opacity }
        if s.overlayHoverControlsTrigger != saved.overlayHoverControlsTrigger {
            s.overlayHoverControlsTrigger = saved.overlayHoverControlsTrigger
        }
        let gaps = saved.overlayRowSpacing
        if s.overlayRomanizationSpacing != gaps.romanization { s.overlayRomanizationSpacing = gaps.romanization }
        if s.overlayTranslationSpacing != gaps.translation { s.overlayTranslationSpacing = gaps.translation }
        if s.overlayNextLineSpacing != gaps.nextLine { s.overlayNextLineSpacing = gaps.nextLine }
        saved.overlayLayout.apply(to: s)
        // 上面把界面用的值设回去了,这里再把存着的值放回原样:原来没存过的删掉,窗口位置写回。
        let keys = saved.stored.restore(in: .standard)
        if LyricsOverlayWindowController.isCreated { LyricsOverlayWindowController.shared.returnToSavedPlacement() }
        logger.notice("debug restore: stored keys put back: \(keys.joined(separator: " "), privacy: .public)")
    }
}

extension DebugDeepLinks {
    /// `debug/panel-drag`:往面板窗口送一串按下 → 拖动(经过 `via` 的每一段各 20 步)→ 松开,每步之间让出主线程一拍
    /// (SwiftUI 的拖动手势按事件逐个处理)。
    /// `inGallery`:按在编辑时旁边那块「可添加」面板上(坐标按那扇窗算,拖出窗外也照算)。
    static func panelDrag(from: CGPoint, to: CGPoint, via: [CGPoint] = [], inGallery: Bool = false) {
        let bridge = PanelEditBridge.shared
        guard let window = inGallery ? bridge.galleryWindow : bridge.mainWindow, window.isVisible else {
            logger.notice("debug panel drag: panel is not open")
            return
        }
        // 窗口高度每个事件现读:拖动中格子让位会多出一排,面板当场长高,拿开头那个高度换算,后面的点就整体偏一排。
        func event(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x, y: window.frame.height - p.y), modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
        }
        Task { @MainActor in
            if let e = event(.mouseMoved, from) { window.sendEvent(e) }
            try? await Task.sleep(nanoseconds: 50_000_000)
            if let e = event(.leftMouseDown, from) { window.sendEvent(e) }
            let steps = 20
            var start = from
            for end in via + [to] {
                for i in 1...steps {
                    try? await Task.sleep(nanoseconds: 16_000_000)
                    let t = CGFloat(i) / CGFloat(steps)
                    let p = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
                    if let e = event(.leftMouseDragged, p) { window.sendEvent(e) }
                }
                start = end
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
            if let e = event(.leftMouseUp, to) { window.sendEvent(e) }
            logger.notice("debug panel drag done")
        }
    }

    /// `debug/panel-click`:往面板窗口送一次按下 → 30 毫秒后松开(格子按住久了算长按,`panelDrag` 那样按着拖 0.4 秒点不成)。
    static func panelClick(at point: CGPoint, inGallery: Bool = false) {
        let bridge = PanelEditBridge.shared
        guard let window = inGallery ? bridge.galleryWindow : bridge.mainWindow, window.isVisible else {
            logger.notice("debug panel click: panel is not open")
            return
        }
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: point.x, y: window.frame.height - point.y), modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
        }
        Task { @MainActor in
            if let e = event(.mouseMoved) { window.sendEvent(e) }
            try? await Task.sleep(nanoseconds: 50_000_000)
            if let e = event(.leftMouseDown) { window.sendEvent(e) }
            try? await Task.sleep(nanoseconds: 30_000_000)
            if let e = event(.leftMouseUp) { window.sendEvent(e) }
            logger.notice("debug panel click done")
        }
    }

    /// 最近一次 `debug/lyrics-search` 的代号。还在等列表读完的那一次代号对不上(来了新的一次,或 `restore` 作废)就不再开窗。
    private static var lyricsSearchGeneration = 0

    /// `debug/lyrics-search`:按写法键开「搜索歌词…」窗口。歌词管理的列表还没读完时每 0.5 秒再找一次、最多 6 秒;
    /// 链接带了 `background=1` / `invisible=1` 的,晚开的那一次同样不激活 App、同样隐身(深链那一段时限已经过了)。
    private static func openLyricsSearch(key: String, background: Bool, invisible: Bool = false, generation: Int, attempt: Int) {
        guard generation == lyricsSearchGeneration else { return }
        let store = EnrichCacheStore.shared
        guard let summary = store.summary(forKey: key) else {
            let listReady = !store.isLoading && !store.summaries.isEmpty
            if !listReady, attempt < 12 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    openLyricsSearch(key: key, background: background, invisible: invisible, generation: generation, attempt: attempt + 1)
                }
                return
            }
            logger.notice("debug lyrics search: \(listReady ? "key not in lyrics manager list" : "lyrics manager list not loaded, open lyrics-manager first", privacy: .public)")
            return
        }
        let late = attempt > 0 && background
        if late, invisible { WindowActivation.beginInvisible(scenes: ["lyrics-quick-search"]) }
        if late { WindowActivation.beginBackground() }
        AppActions.shared.openLyricsSearch(for: LyricsSearchTarget(summary: summary))
        if late { WindowActivation.surface(identifier: "lyrics-quick-search") }
        logger.notice("debug lyrics search attempt=\(attempt, privacy: .public) background=\(background, privacy: .public)")
    }

    /// `debug/window-key`:往窗口里送一次按键(按下 → 30 毫秒后松开),经 `NSWindow.sendEvent`,跟真实按键同一条路;带 ⌘ 的先走
    /// `performKeyEquivalent`(SwiftUI 的 `.keyboardShortcut` 在那条路上),没人接再照普通按键送。不把窗口提到前面、不激活 App。
    /// 日志记下有没有被当快捷键接走、窗口是不是 key、App 在不在前台。
    static func windowKey(named name: String, key: String, command: Bool) {
        guard let window = window(named: name) else {
            logger.notice("debug window key: no visible window named \(name, privacy: .public)")
            return
        }
        guard let stroke = keyStroke(key) else { return }
        var flags: NSEvent.ModifierFlags = stroke.function ? [.function, .numericPad] : []
        if command { flags.insert(.command) }
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                             characters: stroke.characters, charactersIgnoringModifiers: stroke.characters,
                             isARepeat: false, keyCode: stroke.keyCode)
        }
        Task { @MainActor in
            var equivalent = false
            if let down = event(.keyDown) {
                equivalent = command && window.performKeyEquivalent(with: down)
                if !equivalent { window.sendEvent(down) }
            }
            try? await Task.sleep(nanoseconds: 30_000_000)
            if !equivalent, let up = event(.keyUp) { window.sendEvent(up) }
            logger.notice("debug window key done window=\(name, privacy: .public) key=\(key, privacy: .public) cmd=\(command, privacy: .public) equivalent=\(equivalent, privacy: .public) key window=\(window.isKeyWindow, privacy: .public) appActive=\(NSApp.isActive, privacy: .public)")
        }
    }

    /// `debug/window-key` 的键:字符、键码(ANSI 键盘)、是不是功能键(方向键要带 `.function` / `.numericPad`,不然认不成移动)。
    private static func keyStroke(_ key: String) -> (characters: String, keyCode: UInt16, function: Bool)? {
        func function(_ scalar: Int) -> String { String(Character(UnicodeScalar(UInt16(scalar))!)) }
        switch key {
        case "up": return (function(NSUpArrowFunctionKey), 126, true)
        case "down": return (function(NSDownArrowFunctionKey), 125, true)
        case "left": return (function(NSLeftArrowFunctionKey), 123, true)
        case "right": return (function(NSRightArrowFunctionKey), 124, true)
        case "return": return ("\r", 36, false)
        case "escape": return ("\u{1B}", 53, false)
        case "tab": return ("\t", 48, false)
        case "space": return (" ", 49, false)
        default:
            let codes: [Character: UInt16] = [
                "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
                "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
            ]
            guard let c = key.first, key.count == 1, let code = codes[c] else { return nil }
            return (key, code, false)
        }
    }

    /// `debug/window-click`:往窗口里 (x, y) 处送一次按下 → 30 毫秒后松开,经 `NSWindow.sendEvent`,跟真实点按同一条路
    /// (SwiftUI 按钮只认这条路送来的事件,直接调视图的 `mouseDown` 不响应)。按下前 `preventWindowOrdering`:窗口不被提到前面,
    /// App 不激活。日志记下点按前后窗口是不是 key、App 在不在前台。
    static func windowClick(named name: String, at point: CGPoint) {
        guard let window = window(named: name) else {
            logger.notice("debug window click: no visible window named \(name, privacy: .public)")
            return
        }
        let location = NSPoint(x: point.x, y: window.frame.height - point.y)
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
        }
        let keyBefore = window.isKeyWindow
        Task { @MainActor in
            NSApp.preventWindowOrdering()
            if let e = event(.leftMouseDown) { window.sendEvent(e) }
            try? await Task.sleep(nanoseconds: 30_000_000)
            if let e = event(.leftMouseUp) { window.sendEvent(e) }
            logger.notice("debug window click done window=\(name, privacy: .public) at=\(point.x, privacy: .public),\(point.y, privacy: .public) keyBefore=\(keyBefore, privacy: .public) keyAfter=\(window.isKeyWindow, privacy: .public) appActive=\(NSApp.isActive, privacy: .public)")
        }
    }
}

extension DebugDeepLinks {
    /// `debug/panel-scroll`:往面板窗口 (x, y) 处送滚动事件(坐标同 `panelDrag`),经 `MenuBarPanelWindow.sendEvent`,跟真实滚动
    /// 同一条路。滚轮:`steps` 格、每格 `dy` 行,没有阶段;触控板:began → `steps` 次 changed(每次 `dy` pt,带精确位移)→ ended。
    /// 造出来的事件不带「自然滚动」标记,`dy` 为正就是手指往上、调大。每步之间隔 16 毫秒。
    static func panelScroll(at point: CGPoint, dy: Double, trackpad: Bool, steps: Int) {
        guard let window = PanelEditBridge.shared.mainWindow, window.isVisible else {
            logger.notice("debug panel scroll: panel is not open")
            return
        }
        func event(phase: Int64, delta: Double) -> NSEvent? {
            let cocoa = window.convertPoint(toScreen: NSPoint(x: point.x, y: window.frame.height - point.y))
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: trackpad ? .pixel : .line, wheelCount: 1,
                                   wheel1: Int32(delta.rounded()), wheel2: 0, wheel3: 0) else { return nil }
            cg.location = CGPoint(x: cocoa.x, y: primaryHeight - cocoa.y)
            if trackpad {
                cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: delta)
                cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: delta)
                cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            }
            return NSEvent(cgEvent: cg)
        }
        // CGScrollPhase:1 began、2 changed、4 ended。
        let sequence: [(Int64, Double)] = trackpad
            ? [(1, 0)] + Array(repeating: (2, dy), count: steps) + [(4, 0)]
            : Array(repeating: (0, dy), count: steps)
        Task { @MainActor in
            for (phase, delta) in sequence {
                guard let e = event(phase: phase, delta: delta) else { continue }
                logger.notice("debug panel scroll event phase=\(e.phase.rawValue, privacy: .public) dy=\(e.scrollingDeltaY, privacy: .public) precise=\(e.hasPreciseScrollingDeltas, privacy: .public) inverted=\(e.isDirectionInvertedFromDevice, privacy: .public) at=\(e.locationInWindow.x, privacy: .public),\(e.locationInWindow.y, privacy: .public)")
                window.sendEvent(e)
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
            let anchors = PanelVolumeScrollAnchor.debugSummary(in: window)
            VolumeMonitor.readSystemVolume { state in
                logger.notice("debug panel scroll done volume=\(state.volume ?? -1, privacy: .public) muted=\(state.muted, privacy: .public) \(anchors, privacy: .public)")
            }
        }
    }
}

/// 启动参数 `--debug-launch-stall=<秒>`:看门狗起来之后、遥测服务启动之前让主线程停这么久(不超过
/// `DebugCommand.maxMainThreadStallSeconds`),验启动阶段的卡顿记账;深链要等启动走完才处理,够不着这一段。
/// 跟深链一样只在本机偏好 `debug:deepLinks` 为真时生效;这段卡顿跟深链造的一样标成模拟的。见 14 章决策 232。
@MainActor
enum DebugLaunchStall {
    static let argumentPrefix = "--debug-launch-stall="

    static func runIfRequested(arguments: [String] = CommandLine.arguments) {
        guard let arg = arguments.first(where: { $0.hasPrefix(argumentPrefix) }),
              let seconds = Double(arg.dropFirst(argumentPrefix.count)), seconds > 0,
              seconds <= LyrimuseDeepLink.DebugCommand.maxMainThreadStallSeconds,
              UserDefaults.standard.bool(forKey: DebugDeepLinks.enabledKey) else { return }
        Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "debug")
            .notice("debug launch stall seconds=\(seconds, privacy: .public)")
        MainThreadWatchdog.shared.simulateStall(seconds: seconds)
    }
}

/// 启动参数 `--debug-launch-screen=locked,asleep,inactive`(任选,`none` 是都不成立):启动时当作问到的是这个状态,不锁屏就能验
/// 「锁着屏时启动」。之后真的锁屏 / 解锁照样按通知走;没有别的收法,重启 App 复原。同样只在 `debug:deepLinks` 为真时生效。
@MainActor
enum DebugLaunchScreen {
    static let argumentPrefix = "--debug-launch-screen="

    static func requested(arguments: [String] = CommandLine.arguments) -> ScreenSnapshot? {
        guard let arg = arguments.first(where: { $0.hasPrefix(argumentPrefix) }),
              UserDefaults.standard.bool(forKey: DebugDeepLinks.enabledKey) else { return nil }
        return ScreenSnapshot(debug: String(arg.dropFirst(argumentPrefix.count)))
    }
}

/// 菜单栏面板此刻翻在哪一格(深链取值,nil = 钮块网格或面板没开)。只给 `debug/state` 读,面板自己不读它。
@MainActor
enum MenuBarPanelDebugState {
    static var quickTarget: String?
    /// 面板在不在编辑布局。
    static var editing = false
    /// `debug/panel-pin`:开着时点到外面、切 App、切桌面空间都不收面板(不落盘)。
    static var pinned = false
    /// `debug/panel-look?unavailable=1`:下次打开的面板把格子、底栏项都按用不了画(只改画法)。
    static var forcesUnavailable = false
    /// `debug/panel-look?appearance=dark|light`:下次打开的面板按这个外观画;nil 跟随系统。
    static var appearance: String?
    static var nsAppearance: NSAppearance? {
        appearance == "dark" ? NSAppearance(named: .darkAqua) : appearance == "light" ? NSAppearance(named: .aqua) : nil
    }
}

/// `debug/main-thread-gaps` 的主线程心跳:每 10 毫秒一拍,两拍隔了门槛(默认 100 毫秒)以上记一行,带上最近一次 `debug/manager-list` 动作
/// 和这段时间里主线程自己用掉的 CPU 时间(`cpu`):墙钟停得比 CPU 久,多出来的是等页面换入、排不上核这类机器上的等待。
/// 挂在 `.common` 模式上,菜单、拖动期间照样打拍。只给本机量停顿用,默认不开。
@MainActor
enum MainThreadGapProbe {
    static var label = "idle"
    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "main-thread-gaps")
    private static var timer: Timer?
    private static var last = CFAbsoluteTimeGetCurrent()
    private static var threshold = 0.1
    private static var lastCPU: UInt64 = 0

    static func setRunning(_ on: Bool, minMs: Int = 100) {
        timer?.invalidate()
        timer = nil
        guard on else { return }
        threshold = Double(minMs) / 1000
        lastCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        last = CFAbsoluteTimeGetCurrent()
        let t = Timer(timeInterval: 0.01, repeats: true) { _ in
            MainActor.assumeIsolated { tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private static func tick() {
        let now = CFAbsoluteTimeGetCurrent()
        let gap = now - last
        last = now
        let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let cpuMs = Int((cpu &- lastCPU) / 1_000_000)
        lastCPU = cpu
        guard gap > threshold else { return }
        let reading = MainThreadThrottle.readOnCurrentThread()
        let note = MainThreadThrottle.logNote(reading.reasons, priority: reading.priority)
        logger.notice("gap \(Int(gap * 1000), privacy: .public) ms after [\(label, privacy: .public)] cpu \(cpuMs, privacy: .public) ms\(note, privacy: .public)")
    }
}
