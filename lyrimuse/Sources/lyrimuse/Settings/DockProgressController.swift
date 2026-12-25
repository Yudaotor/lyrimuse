import AppKit
import Combine
import LyrimuseCore

/// 通用 › Dock「在图标上显示播放进度」:放歌时在自家 Dock 图标底边画一条进度。画多长、什么时候重画由 Core `DockProgress` 判,
/// 跟节日图标谁在上面由 `DockTileLayers` 判(图块只经 `FestivalDockIconController` 设)。见 14 章决策 373。
///
/// 开关关着、「在 Dock 中显示」关着时只留一个设置订阅:不订阅播放、没有定时器、不读图标、不碰图块。
@MainActor
final class DockProgressController {
    static let shared = DockProgressController()

    /// AppKit 没有导出的通知名,系统的图标样式(深色、透明、着色)变了时发。Chromium 的 Dock 图标用的是同一个。
    private static let iconAppearanceChanged = Notification.Name("NSWorkspaceIconAppearanceConfigurationDidChangeNotification")
    private static let iconQueue = DispatchQueue(label: "me.yudaotor.lyrimuse.dock-progress", qos: .userInitiated)

    private var switches: AnyCancellable?
    private var active = false
    private var subscriptions = Set<AnyCancellable>()
    private var state = DockProgress()
    private var timer: Timer?
    private var screenSaverRunning = false
    private var lowPowerOverride: Bool?
    private var iconGeneration = 0
    private var view: DockProgressTileView?

    private var redraws = 0
    private var wakes = 0
    private var lastDrawMilliseconds: Double?

    /// 启动时调一次。
    func start() {
        guard switches == nil else { return }
        let settings = AppSettings.shared
        switches = settings.$showsDockProgress.combineLatest(settings.$showInDock) { $0 && $1 }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] on in MainActor.assumeIsolated { self?.setActive(on) } }
    }

    func perform(debug act: DockProgressDebug, outputDirectory: URL) {
        switch act {
        case .enabled(let on): AppSettings.shared.showsDockProgress = on
        case .showInDock(let on): AppSettings.shared.showInDock = on
        case .lowPower(let value):
            lowPowerOverride = value
            sync()
        case .render:
            let url = outputDirectory.appendingPathComponent("dock-tile.png")
            _ = FileIO.remove(url)
            guard state.shown != nil, let png = view?.png() else { return }
            _ = FileIO.createDirectory(outputDirectory)
            _ = FileIO.write(png, to: url)
        }
    }

    var debugState: [String: Any] {
        ["enabled": AppSettings.shared.showsDockProgress, "active": active, "step": state.shown ?? NSNull(), "steps": DockProgress.steps,
         "timerSecondsLeft": timer.map { $0.fireDate.timeIntervalSinceNow as Any } ?? NSNull(), "redraws": redraws, "wakes": wakes,
         "lastDrawMilliseconds": lastDrawMilliseconds ?? NSNull(), "tile": FestivalDockIconController.shared.debugTile]
    }

    private func setActive(_ on: Bool) {
        guard on != active else { return }
        active = on
        if on {
            subscribe()
            loadIcon()
        } else {
            subscriptions = []
            timer?.invalidate()
            timer = nil
            iconGeneration += 1
            screenSaverRunning = false
            apply(state.stop())
            view = nil
        }
    }

    private func subscribe() {
        let playback = PlaybackCoordinator.shared
        // @Published 在 willSet 时发布,隔一轮再读属性才是新值。
        Publishers.MergeMany([
            playback.$anchor.map { _ in () }.eraseToAnyPublisher(),
            playback.$pausedPositionMs.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            playback.$currentDurationMs.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            playback.$isPlayingNow.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            playback.$title.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            playback.$isRadioTalkBreak.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            ScreenVisibility.shared.changes.eraseToAnyPublisher(),
            NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).map { _ in () }.eraseToAnyPublisher(),
        ])
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in MainActor.assumeIsolated { self?.sync() } }
        .store(in: &subscriptions)

        let distributed = DistributedNotificationCenter.default()
        for (name, running) in [("com.apple.screensaver.didstart", true), ("com.apple.screensaver.didstop", false)] {
            distributed.publisher(for: Notification.Name(name))
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.screenSaverRunning = running
                        self?.sync()
                    }
                }
                .store(in: &subscriptions)
        }
        NSWorkspace.shared.notificationCenter.publisher(for: Self.iconAppearanceChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.loadIcon() } }
            .store(in: &subscriptions)
    }

    /// 在后台取系统此刻画的自家图标当底图,跟着系统的图标样式。第一次读好才开始画。
    private func loadIcon() {
        iconGeneration += 1
        let generation = iconGeneration
        Self.iconQueue.async {
            let icon = AppIconResolver.dockTileIcon()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.active, generation == self.iconGeneration, let icon else { return }
                    let view = self.view ?? DockProgressTileView()
                    view.originalIcon = icon
                    self.view = view
                    if self.state.shown != nil { self.draw() }
                    self.sync()
                }
            }
        }
    }

    private func sync() {
        timer?.invalidate()
        timer = nil
        guard active, view != nil else { return }
        let playback = PlaybackCoordinator.shared
        let anchor = playback.anchor
        let duration = playback.currentDurationMs
        let now = Date()
        let update = state.update(DockProgress.Input(
            hasTrack: !playback.title.isEmpty && !playback.isRadioTalkBreak,
            isPlaying: playback.isPlayingNow,
            positionMs: anchor?.shownPositionMs(now: now, playingDurationMs: duration) ?? playback.pausedPositionMs,
            durationMs: ProgressAnchor.shownDurationMs(anchor: anchor, playingDurationMs: duration),
            rate: anchor?.rate ?? 0,
            isHidden: ScreenVisibility.shared.isHidden || screenSaverRunning,
            isLowPower: lowPowerOverride ?? ProcessInfo.processInfo.isLowPowerModeEnabled), now: now)
        apply(update.change)
        guard let delay = update.wakeAfter else { return }
        let next = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.wakes += 1
                self?.sync()
            }
        }
        next.tolerance = delay * 0.1
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    private func apply(_ change: DockProgress.Change) {
        switch change {
        case .none: break
        case .draw(let step):
            view?.step = step
            draw()
        case .remove: FestivalDockIconController.shared.setProgressOverlay(nil)
        }
    }

    private func draw() {
        guard let view else { return }
        let start = DispatchTime.now().uptimeNanoseconds
        FestivalDockIconController.shared.setProgressOverlay(view)
        redraws += 1
        lastDrawMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }
}

/// 画进 Dock 图块的内容:底图(节日图或原图标)加一条进度。
final class DockProgressTileView: NSView {
    private typealias Layout = DockProgress.Layout

    var originalIcon: CGImage?
    /// 节日图,有它就不画原图标。
    var festivalIcon: CGImage?
    var step = 0

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: DockProgress.Layout.tileSide, height: DockProgress.Layout.tileSide))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.interpolationQuality = .high
        if let icon = festivalIcon ?? originalIcon { context.draw(icon, in: bounds) }
        context.scaleBy(x: bounds.width / DockProgress.Layout.tileSide, y: bounds.height / DockProgress.Layout.tileSide)
        drawBar(in: context)
    }

    /// 深色底槽、浅色描边、白色填充:浅色和深色桌面、哪张图标上都分得清。
    private func drawBar(in context: CGContext) {
        let track = CGRect(x: Layout.barX, y: Layout.barY, width: Layout.barWidth, height: Layout.barHeight)
        context.addPath(Self.capsule(track))
        context.setFillColor(CGColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 0.88))
        context.fillPath()
        let ring: CGFloat = 1.25
        context.addPath(Self.capsule(track.insetBy(dx: ring / 2, dy: ring / 2)))
        context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.55))
        context.setLineWidth(ring)
        context.strokePath()
        context.addPath(Self.capsule(CGRect(x: track.minX + Layout.padding, y: track.minY + Layout.padding,
                                            width: Layout.fillWidth(step: step), height: Layout.fillHeight)))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fillPath()
    }

    private static func capsule(_ rect: CGRect) -> CGPath {
        let radius = min(rect.width, rect.height) / 2
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    /// 2x 的 PNG(`debug/dock-progress?render=1`)。
    func png() -> Data? {
        let side = Int(DockProgress.Layout.tileSide) * 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        rep.size = bounds.size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(bounds)
        return rep.representation(using: .png, properties: [:])
    }
}
