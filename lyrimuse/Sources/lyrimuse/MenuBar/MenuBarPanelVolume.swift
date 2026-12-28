import AppKit
import Combine
import SwiftUI
import LyrimuseCore

// 菜单栏面板的「声音」「今日收听」两格的数据和画法。格子接在 MenuBarPanel.swift 的 tileView 里;
// 「声音」的背面(输出设备)在 MenuBarPanelQuickSettings.swift。见 06 章决策 93。

/// 系统输出音量,面板里那一格开着时才盯:音量、静音、当前输出设备名。音量 nil = 这台设备的音量归下游硬件管、调不了。
@MainActor
final class PanelSystemVolume: ObservableObject {
    @Published private(set) var volume: Float?
    @Published private(set) var muted = false
    @Published private(set) var deviceName: String?
    private var deviceSubscription: AnyCancellable?
    /// 每次发起读音量、或自己写了音量 / 静音时加一。读回来时已经不是最新一次的结果丢掉,不盖掉刚写下的值。
    private var readGeneration = 0

    func start() {
        refresh()
        VolumeMonitor.shared.subscribe(self) { [weak self] _, _ in self?.refresh() }
        // 换了输出设备(插上耳机、切 AirPods):音量、静音都按新设备重读。@Published 在 willSet 时发,推到下一拍再读。
        deviceSubscription = AudioOutputMonitor.shared.$defaultID.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    func stop() {
        VolumeMonitor.shared.unsubscribe(self)
        deviceSubscription = nil
    }

    /// 音量、静音在 `VolumeMonitor` 的队列上读,读回来才更新;设备名读 `AudioOutputMonitor` 已发布的值。
    func refresh() {
        readGeneration += 1
        let generation = readGeneration
        VolumeMonitor.readSystemVolume { [weak self] state in
            guard let self, generation == self.readGeneration else { return }
            if state.volume != self.volume { self.volume = state.volume }
            if state.muted != self.muted { self.muted = state.muted }
        }
        let monitor = AudioOutputMonitor.shared
        let name = monitor.devices.first { $0.id == monitor.defaultID }?.name
        if name != deviceName { deviceName = name }
    }

    func set(_ value: Float) {
        readGeneration += 1
        VolumeMonitor.setSystemVolume(value)
        volume = value
        if value > 0 { muted = false }
    }

    func toggleMute() {
        readGeneration += 1
        VolumeMonitor.setSystemMuted(!muted)
        muted.toggle()
    }

    /// 同灵动岛音量横幅那一套:静音或 0 是划掉的喇叭,其余按音量分三档声波。
    var symbolName: String {
        guard let volume else { return "speaker.slash" }
        if muted || volume == 0 { return "speaker.slash.fill" }
        if volume < 0.34 { return "speaker.wave.1.fill" }
        if volume < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    /// 小号格子上那一行字:百分比,静音时「已静音」。
    var label: String {
        if muted { return L10n.t("已静音") }
        return volume.map { "\(Int(($0 * 100).rounded()))%" } ?? L10n.t("声音")
    }
}

/// 把那一格的音量模型交给内容,格子在的时候盯着、走了就撒手。
struct PanelVolumeReader<Content: View>: View {
    @StateObject private var model = PanelSystemVolume()
    let content: (PanelSystemVolume) -> Content

    init(@ViewBuilder content: @escaping (PanelSystemVolume) -> Content) {
        self.content = content
    }

    var body: some View {
        content(model)
            .onAppear { model.start() }
            .onDisappear { model.stop() }
    }
}

/// 「声音」格上的滚动调音量:格子底下垫一层不接点击的 NSView 当位置锚,面板窗口收到滚动事件先交给 `route`
/// (`MenuBarPanelWindow.sendEvent`),落在此刻接滚动的声音格上就按 `PanelVolumeScroll` 调系统音量、事件不再往下发。
/// 小号、中号、大号、长条都垫;编辑布局、当前设备调不了音量时不接,事件照常往下发。见 06 章决策 103。
struct PanelVolumeScrollAnchor: NSViewRepresentable {
    let enabled: Bool

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.enabled = enabled
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) { view.enabled = enabled }

    /// 返回 true = 这一下落在某个声音格上、已经接下。事件自带窗口时按窗口坐标换成屏幕坐标,不带窗口的(调试深链造的)
    /// `locationInWindow` 本身就是屏幕坐标。
    @MainActor
    static func route(_ event: NSEvent, in window: NSWindow) -> Bool {
        let screenPoint = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? event.locationInWindow
        let anchors = AnchorView.live.allObjects.filter { $0.window === window }
        // 网格能滚时先定这一次滚动归谁:滚着网格、「声音」格经过指针下面时不许变成调音量(06 章决策 144)。
        if anchors.contains(where: \.gridScrolls), let phase = AnchorView.phase(of: event) {
            if ownerWindow !== window {
                owner = PanelScrollOwner()
                ownerWindow = window
            }
            let overVolume = anchors.contains { $0.takesScroll(at: screenPoint) }
            if owner.gridTakes(overVolume: overVolume, phase: phase, pointer: screenPoint) { return false }
        }
        return anchors.contains { $0.handle(event, at: screenPoint) }
    }

    @MainActor private static var owner = PanelScrollOwner()
    @MainActor private static weak var ownerWindow: NSWindow?

    /// `debug/panel-scroll` 的日志用:这扇窗里登记着的声音格,各自的屏幕位置、接不接、指针动没动过。
    @MainActor
    static func debugSummary(in window: NSWindow) -> String {
        let anchors = AnchorView.live.allObjects.filter { $0.window === window }
        return "anchors=\(anchors.count) " + anchors.map(\.debugSummary).joined(separator: "; ")
    }

    final class AnchorView: NSView {
        static let live = NSHashTable<AnchorView>.weakObjects()

        var enabled = false {
            didSet { if !enabled { scroll.invalidate() } }
        }
        private var scroll = PanelVolumeScroll()
        /// 格子进窗口那一刻指针在哪,和指针后来动没动过(`PanelVolumeScroll.pointerMoved`)。
        private var appearedAt: CGPoint?
        private var pointerMoved = false

        /// 只当位置锚,点击、悬停照常落在格子上。
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scroll = PanelVolumeScroll()
            pointerMoved = false
            if window != nil {
                appearedAt = NSEvent.mouseLocation
                Self.live.add(self)
            } else {
                appearedAt = nil
                Self.live.remove(self)
            }
        }

        fileprivate var debugSummary: String {
            let frame = window.map { $0.convertToScreen(convert(bounds, to: nil)) } ?? .zero
            return "frame=\(frame) enabled=\(enabled) pointerMoved=\(pointerMoved) appearedAt=\(appearedAt.map { "\($0)" } ?? "nil")"
        }

        /// 这一格所在的网格此刻能滚(格子多到露不全,`PanelGridScrollArea`)。
        fileprivate var gridScrolls: Bool {
            guard let scrollView = enclosingScrollView, let document = scrollView.documentView else { return false }
            return document.frame.height - scrollView.contentView.bounds.height > 0.5
        }

        /// 指针在这一格露出来的部分上,而且这一格接滚动。滚到底栏下面、被裁掉的部分不算。
        fileprivate func takesScroll(at screenPoint: CGPoint) -> Bool {
            guard enabled, let window else { return false }
            // 要跟 bounds 求交:不裁剪的视图,visibleRect 可以比自己大。
            return bounds.intersection(visibleRect).contains(convert(window.convertPoint(fromScreen: screenPoint), from: nil))
        }

        fileprivate func handle(_ event: NSEvent, at screenPoint: CGPoint) -> Bool {
            guard let window else { return false }
            let local = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
            guard bounds.contains(local) else { return false }
            guard enabled else {
                scroll.invalidate()
                return false
            }
            if !pointerMoved { pointerMoved = PanelVolumeScroll.pointerMoved(from: appearedAt, to: screenPoint) }
            guard let phase = Self.phase(of: event),
                  let delta = scroll.feed(dx: Double(event.scrollingDeltaX), dy: Double(event.scrollingDeltaY), phase: phase,
                                          invertedFromDevice: event.isDirectionInvertedFromDevice,
                                          preciseDeltas: event.hasPreciseScrollingDeltas, pointerMoved: pointerMoved)
            else { return true }
            VolumeMonitor.adjustSystemVolume(by: delta)
            return true
        }

        /// 同灵动岛卡片(`NotchLyricsWindowController.handleScrollWheel`)的拆法;nil = 手指刚碰板(`mayBegin`)这类不认的阶段。
        /// 返回值是可选型,没有阶段那一档必须写全 `NotchScrollGesture.Phase.none`:裸写 `.none` 是 nil,鼠标滚轮整个不认。
        fileprivate static func phase(of event: NSEvent) -> NotchScrollGesture.Phase? {
            if !event.momentumPhase.isEmpty { return .momentum }
            if event.phase.contains(.began) { return .began }
            if event.phase.contains(.changed) { return .changed }
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) { return .ended }
            if event.phase.isEmpty { return NotchScrollGesture.Phase.none }
            return nil
        }
    }
}

/// 中号、大号、长条的「声音」:标题、右上角一颗翻到输出设备的键,一条滑杆(左边喇叭点一下静音);大号底下、长条标题右边
/// 再写当前输出设备。小号用面板的圆钮块(`knobTile`),不在这里。
struct PanelVolumeSlider: View {
    @ObservedObject var model: PanelSystemVolume
    let size: MenuBarPanelLayout.Size
    let openDevices: () -> Void
    private var large: Bool { size == .large || size == .wide }
    /// 正按着滑杆。只在按着时写系统音量:滑杆刚出现、换尺寸重排时 SwiftUI 也会调一次 set,带进来的可能是 0,
    /// 不拦的话一换布局就把系统音量写成 0(到 0 系统还会自己静音)。辅助功能的增减不经过按着这一步,单独接
    /// (`accessibilityAdjustableAction`)。
    @State private var dragging = false
    /// 辅助功能每增减一下改多少,同系统音量键一格。
    private static let accessibilityStep: Float = 1 / 16

    var body: some View {
        VStack(alignment: .leading, spacing: large ? 10 : 6) {
            HStack(spacing: 4) {
                Text(L10n.t("声音"))
                    .font(.system(size: 12, weight: .semibold))
                if size == .bar, let name = model.deviceName {
                    Text(name)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.leading, 4)
                }
                Spacer(minLength: 0)
                Button(action: openDevices) {
                    Image(systemName: "airplay.audio")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.t("输出设备"))
                .accessibilityLabel(L10n.t("输出设备"))
            }
            HStack(spacing: 6) {
                Button(action: model.toggleMute) {
                    Image(systemName: model.symbolName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .iconButtonName(model.muted ? L10n.t("取消静音") : L10n.t("静音"))
                Slider(value: Binding(get: { Double(model.muted ? 0 : (model.volume ?? 0)) },
                                      set: { value in if dragging { model.set(Float(value)) } }),
                       in: 0...1,
                       onEditingChanged: { dragging = $0 })
                    .controlSize(.small)
                    .accessibilityLabel(L10n.t("声音"))
                    .accessibilityValue(model.label)
                    .accessibilityAdjustableAction { direction in
                        let current = model.muted ? 0 : (model.volume ?? 0)
                        switch direction {
                        case .increment: model.set(min(1, current + Self.accessibilityStep))
                        case .decrement: model.set(max(0, current - Self.accessibilityStep))
                        @unknown default: break
                        }
                    }
            }
            .disabled(model.volume == nil)
            if large {
                Spacer(minLength: 0)
                Text(model.deviceName ?? "")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .menuBarPanelCardBackground(cornerRadius: panelTileCornerRadius)
        .modifier(OptionalHelp(text: model.volume == nil ? L10n.t("当前输出设备不支持调节音量") : nil))
    }
}

/// 「今日收听」:今天听了几首,中号再带近 7 天,大号再带总数;点了打开设置里当前数据源那个账号的收听统计。
/// 数字来自当前数据源(`ListeningStatsHub.source`,按「统计来源」偏好是 Last.fm 或 ListenBrainz)的 `overview`:Last.fm 那份由引擎
/// 每 15 秒落盘的最近记录持续更新「今天」,ListenBrainz 那份在面板翻出这一格时按它自己的节流刷新。两个账号都连着时大号挂来源小图标。
/// 见 12 章决策 126。
struct PanelTodayListeningTile: View {
    let size: MenuBarPanelLayout.Size
    let open: () -> Void
    @ObservedObject private var hub = ListeningStatsHub.shared

    /// 只在有数据源时才画这一格(`tileAvailable`),这里退回 Last.fm 那一份只为类型完整。
    private var stats: any ListeningStatsSource { hub.source ?? hub.lastfm }

    var body: some View {
        Button(action: open) { content }
            .buttonStyle(.plain)
            .menuBarPanelCardBackground(cornerRadius: panelTileCornerRadius)
            .help(L10n.t("今日收听"))
            .task(id: hub.currentService) { stats.surfaceAppeared() }
    }

    /// 「近 7 天」同设置页统计(`lastSevenDaysCount`)。Last.fm 那份别读 `overview.week`:它只在统计页的基线刷新时更新,
    /// 引擎那份最近记录一直新鲜时一直不动。数到上限没数完时带「+」。
    private var weekText: String {
        stats.lastSevenDaysCount.map { $0.formatted() + (stats.lastSevenDaysIsLowerBound ? "+" : "") } ?? "—"
    }

    /// 总数那一格的标签:Last.fm 说「总 Scrobble」,ListenBrainz 不用 Scrobble 这个词。
    private var totalTitle: String { stats.service == .lastfm ? L10n.t("总 Scrobble") : L10n.t("累计") }

    private func number(_ value: Int?) -> String {
        value.map { $0.formatted() } ?? "—"
    }

    @ViewBuilder private var content: some View {
        let overview = stats.overview
        switch size {
        case .bar:
            // 长条:今天、近 7 天、总数横着三个。
            HStack(alignment: .center) {
                figure(number(overview?.today), L10n.t("今日收听"), size: 22)
                Spacer(minLength: 8)
                figure(weekText, L10n.t("近 7 天"), size: 15)
                Spacer(minLength: 8)
                figure(number(overview?.total), totalTitle, size: 15, trailing: true)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .small:
            VStack(spacing: 3) {
                Text(number(overview?.today))
                    .font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit())
                caption(L10n.t("今日收听"))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .medium:
            HStack(alignment: .center) {
                figure(number(overview?.today), L10n.t("今日收听"), size: 22)
                Spacer(minLength: 6)
                figure(weekText, L10n.t("近 7 天"), size: 15, trailing: true)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .large, .wide:
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center) {
                    Image(systemName: "chart.bar.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Spacer(minLength: 4)
                    if hub.bothConnected {
                        ListeningSourceBadge(service: stats.service)
                    }
                }
                Spacer(minLength: 0)
                figure(number(overview?.today), L10n.t("今日收听"), size: 30)
                Spacer(minLength: 8)
                row(L10n.t("近 7 天"), weekText)
                row(totalTitle, number(overview?.total))
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    private func figure(_ value: String, _ title: String, size: CGFloat, trailing: Bool = false) -> some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 2) {
            Text(value)
                .font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            caption(title)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 4)
            Text(value).monospacedDigit()
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}
