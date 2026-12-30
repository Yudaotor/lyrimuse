import AppKit
import Combine
import CoreAudio
import LyrimuseCore
import SwiftUI

// 灵动岛展开卡顶行音浪点开的声音面板:当前输出设备、系统音量、播放器自己的音量(播放器调得了时)、输出设备列表(点一台切系统
// 默认输出)。一扇无边框面板贴在卡片下沿下面、横向对着音浪,同「+」列表(`NotchQuickAddPanel`):灵动岛窗口在 `.screenSaver`
// 层级,系统 popover 位置不可靠、菜单会被卡片盖住。开关状态和收回条件在灵动岛控制器,规则在 Core `NotchSoundPanel`。
// 见 05 章决策 198。

/// 声音面板那扇窗。同一时刻只有一扇,记着是哪扇灵动岛(`ownerWindow`)开的:镜像副本各管各的。
/// 点灵动岛和面板以外的地方、灵动岛挪位置或看不见了就关;点灵动岛上的事交给控制器判(按在音浪上由音浪自己收回,别处收回)。
@MainActor
final class NotchSoundPanelWindow {
    static let shared = NotchSoundPanelWindow()

    private var panel: NSPanel?
    private var host: NSHostingView<AnyView>?
    private var ownerWindow: NSWindow?
    private var topEdge: CGFloat = 0
    private var wave: NSRect = .zero
    private var cardMidX: CGFloat = 0
    private var onClose: ((NotchSoundPanel.CloseReason) -> Void)?
    private var monitors: [Any] = []
    private var cancellables: Set<AnyCancellable> = []

    private init() {}

    /// 哪一块屏的灵动岛开着面板都算。
    var isOpen: Bool { panel != nil }

    /// 这扇窗(`owner`)开着的面板在屏幕上的矩形;没开着或不是它开的为 nil。
    func frame(ifOwner owner: NSWindow?) -> NSRect? {
        guard let panel, ownerWindow === owner else { return nil }
        return panel.frame
    }

    func close(ifOwner owner: NSWindow?, reason: NotchSoundPanel.CloseReason) {
        guard panel != nil, ownerWindow === owner else { return }
        close(reason: reason)
    }

    private func close(reason: NotchSoundPanel.CloseReason) {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        cancellables = []
        panel?.orderOut(nil)
        panel = nil
        host = nil
        ownerWindow = nil
        let closed = onClose
        onClose = nil
        closed?(reason)
    }

    /// `wave`:音浪命中区在屏幕上的矩形;`card`:卡片在屏幕上的矩形。面板上沿贴卡片下沿下面 `NotchSoundPanel.gap`。
    func show(owner: NSWindow, wave: NSRect, card: NSRect, onSelect: @escaping (AudioDeviceID) -> Void,
              onHover: @escaping (Bool) -> Void, onClose: @escaping (NotchSoundPanel.CloseReason) -> Void) {
        if panel != nil { close(reason: .toggle) }
        let width = CGFloat(NotchSoundPanel.width)
        let content = NotchSoundPanelContent(onSelect: onSelect)
            .padding(12)
            .frame(width: width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
            .environment(\.colorScheme, .dark)
            .onHover { onHover($0) }
            // 设备增减、播放器音量那一行出没、「不支持调节音量」那句出没都会改高度:上沿不动,按新高度重摆。
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] _ in
                DispatchQueue.main.async { self?.place() }
            }
        let hosting = NotchSoundPanelHostingView(rootView: AnyView(content))
        hosting.sizingOptions = []
        let panel = ScreenClampedPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = owner.level
        panel.collectionBehavior = owner.collectionBehavior
        // 按设置写,别抄灵动岛那扇窗的 sharingType:运行中读回来的值不可靠(同简介浮框)。
        panel.sharingType = AppSettings.shared.notchHideDuringScreenCapture ? .none : .readWrite
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.contentView = hosting
        self.panel = panel
        self.host = hosting
        self.ownerWindow = owner
        self.onClose = onClose
        self.wave = wave
        cardMidX = card.midX
        topEdge = card.minY - CGFloat(NotchSoundPanel.gap)
        place()
        panel.orderFrontRegardless()

        NotificationCenter.default.publisher(for: NSWindow.didMoveNotification, object: owner)
            .sink { [weak self] _ in self?.close(reason: .windowMoved) }
            .store(in: &cancellables)
        // 面板开着时改了「截屏时隐藏」:跟着改,同简介浮框。
        AppSettings.shared.$notchHideDuringScreenCapture.dropFirst().removeDuplicates()
            .sink { [weak panel] hide in panel?.sharingType = hide ? .none : .readWrite }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: owner)
            .sink { [weak self] note in
                guard let win = note.object as? NSWindow, !win.occlusionState.contains(.visible) else { return }
                self?.close(reason: .unavailable)
            }
            .store(in: &cancellables)
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.close(reason: .outsideClick) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.window !== self.panel, event.window !== self.ownerWindow else { return }
                self.close(reason: .outsideClick)
            }
            return event
        }) {
            monitors.append(local)
        }
    }

    /// 卡片换了高度(歌词晚到、换歌后这首有没有词 / 时长、进出广告):上沿跟着卡片下沿走,横向不动。不是这扇窗(`owner`)开的不动。
    func follow(cardBottom: CGFloat, owner: NSWindow?) {
        guard panel != nil, ownerWindow === owner,
              let next = NotchCardPanelFollow.topEdge(cardBottom: Double(cardBottom), gap: NotchSoundPanel.gap,
                                                      current: Double(topEdge)) else { return }
        topEdge = CGFloat(next)
        place()
    }

    /// 按内容高度摆:上沿贴卡片下沿下面 `gap`,横向按 `NotchSoundPanel.originX` 对着音浪、夹进那块屏的可用区。
    private func place() {
        guard let panel, let host else { return }
        let width = CGFloat(NotchSoundPanel.width)
        let height = max(40, host.fittingSize.height)
        let visible = ownerWindow?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let x = NotchSoundPanel.originX(waveMinX: Double(wave.minX), waveMaxX: Double(wave.maxX), cardMidX: Double(cardMidX),
                                        visibleMinX: Double(visible.minX), visibleMaxX: Double(visible.maxX))
        panel.setFrame(NSRect(x: CGFloat(x), y: topEdge - height, width: width, height: height), display: true)
    }
}

/// 面板的宿主:不激活 App 的面板里第一下点击就要落到控件上。
private final class NotchSoundPanelHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 播放器自己的音量(调不了是 nil)。只订这一项:`PlaybackCoordinator` 别的发布很勤,整个订上面板会跟着每次换句重画。
@MainActor
private final class NotchSoundPanelPlayerVolume: ObservableObject {
    @Published private(set) var level: Int?
    private var subscription: AnyCancellable?

    init() {
        level = PlaybackCoordinator.shared.soundVolume
        subscription = PlaybackCoordinator.shared.$soundVolume.removeDuplicates()
            .sink { [weak self] value in self?.level = value }
    }
}

/// 面板内容,从上到下:当前输出设备(名字旁小字采样率,音质标在右侧或放不下时在下一行)、系统音量、播放器音量(调得了时)、输出设备列表。
private struct NotchSoundPanelContent: View {
    @ObservedObject private var output = AudioOutputMonitor.shared
    @StateObject private var player = NotchSoundPanelPlayerVolume()
    @StateObject private var quality = NotchSoundQualityModel()
    /// 播放器图标在后台读好时跟着重画(`AppIconCache`)。
    @ObservedObject private var appIcons = AppIconCache.shared
    let onSelect: (AudioDeviceID) -> Void

    var body: some View {
        let current = output.devices.first { $0.id == output.defaultID }
        VStack(alignment: .leading, spacing: 10) {
            Group {
                if let label = quality.badge.map({ L10n.t($0.titleKey) }) ?? quality.fileText {
                    // 名字、采样率、音质标一行放得下(都不截)才排一行,放不下音质标挪到名字下面另起一行。见 05 章决策 199。
                    ViewThatFits(in: .horizontal) {
                        deviceRow(current, tag: label)
                        VStack(alignment: .leading, spacing: 4) {
                            deviceRow(current, tag: nil)
                            NotchSoundQualityTag(text: label)
                                .padding(.leading, 26)
                        }
                    }
                } else {
                    deviceRow(current, tag: nil)
                }
            }
            .foregroundStyle(.white.opacity(0.9))
            PanelVolumeReader { volume in
                systemVolume(volume)
            }
            if let level = player.level {
                playerVolume(level)
            }
            Rectangle().fill(Color.white.opacity(0.10)).frame(height: 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.t("输出设备"))
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.leading, 6)
                    .padding(.bottom, 3)
                ForEach(output.devices, id: \.id) { device in
                    NotchSoundDeviceRow(device: device, isCurrent: device.id == output.defaultID) { onSelect(device.id) }
                }
            }
        }
    }

    /// 顶行:当前输出设备图标、名字、旁边小字采样率,`tag` 不为 nil 时右侧挂音质标。
    private func deviceRow(_ current: AudioOutputDeviceManager.Device?, tag: String?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: current?.symbolName ?? "speaker.wave.2")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 18)
            // 名字和采样率占掉音质标以外的整段:别在中间垫 Spacer,它两边各吃一份间距,名字会早几个字被截。
            HStack(spacing: 4) {
                Text(current?.name ?? L10n.t("输出设备"))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(minWidth: 40, alignment: .leading)
                if current != nil,
                   let rate = NotchSoundQuality.deviceRateText(quality.deviceRate, decimalSeparator: L10n.locale.decimalSeparator ?? ".") {
                    Text(verbatim: "· " + rate)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let tag {
                NotchSoundQualityTag(text: tag)
            }
        }
    }

    /// 系统音量:左边喇叭点了静音 / 取消静音,右边滑杆。当前设备的音量归下游硬件管时整行调淡、下面一句说明。
    @ViewBuilder
    private func systemVolume(_ volume: PanelSystemVolume) -> some View {
        let adjustable = volume.volume != nil
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button(action: volume.toggleMute) {
                    Image(systemName: volume.symbolName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!adjustable)
                .accessibilityLabel(volume.muted ? L10n.t("取消静音") : L10n.t("静音"))
                NotchSoundSlider(value: Double(volume.muted ? 0 : (volume.volume ?? 0)), enabled: adjustable,
                                 label: L10n.t("声音")) { volume.set(Float($0)) }
            }
            if !adjustable {
                Text(L10n.t("当前输出设备不支持调节音量"))
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.leading, 26)
            }
        }
    }

    /// 播放器自己的音量(同歌词窗口音量胶囊那一份):上面一行「播放器音量」,下面播放器图标 + 滑杆。
    private func playerVolume(_ level: Int) -> some View {
        let coordinator = PlaybackCoordinator.shared
        return VStack(alignment: .leading, spacing: 3) {
            Text(L10n.t("播放器音量"))
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.45))
                .padding(.leading, 26)
            HStack(spacing: 8) {
                Group {
                    if let icon = coordinator.resolvedPlayerIcon {
                        Image(nsImage: icon).resizable().interpolation(.high).frame(width: 16, height: 16)
                    } else {
                        Image(systemName: "music.note").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.75))
                    }
                }
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
                NotchSoundSlider(value: Double(level) / 100, enabled: true, label: L10n.t("播放器音量")) {
                    coordinator.setVolume(Int(($0 * 100).rounded()))
                }
            }
        }
    }
}

/// 音质标:细描边圆角小字(Apple Music 的徽标或文件格式),另起一行也放不下时截尾。
private struct NotchSoundQualityTag: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(.white.opacity(0.75))
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.white.opacity(0.3), lineWidth: 1))
            .layoutPriority(1)
    }
}

/// 输出设备列表的一行:设备图标 + 名字 + 当前那台打勾,整行可点、悬停淡底。
private struct NotchSoundDeviceRow: View {
    let device: AudioOutputDeviceManager.Device
    let isCurrent: Bool
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            HStack(spacing: 8) {
                Image(systemName: device.symbolName)
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 18)
                Text(device.name)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
                    .opacity(isCurrent ? 1 : 0)
            }
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(hovering ? 0.12 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(device.name)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// 面板里的自绘滑杆:淡色轨道、已填充段亮白、圆头滑块,点一下就跳到那里、拖着走。值 0～1,按在哪算多少见 `NotchSoundPanel.fraction`。
/// 只在手势里写值:出现、重排时不写。
private struct NotchSoundSlider: View {
    let value: Double
    let enabled: Bool
    let label: String
    let set: (Double) -> Void
    @State private var hovering = false

    private static let knob: CGFloat = 12
    private static let track: CGFloat = 4
    /// 读屏每增减一下改多少,同系统音量键一格。
    private static let accessibilityStep = 1.0 / 16

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let travel = max(0, width - Self.knob)
            let fraction = min(1, max(0, value))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18)).frame(height: Self.track)
                Capsule().fill(Color.white.opacity(0.8)).frame(width: Self.knob / 2 + travel * fraction, height: Self.track)
                Circle()
                    .fill(Color.white)
                    .frame(width: Self.knob, height: Self.knob)
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
                    .scaleEffect(hovering && enabled ? 1.15 : 1)
                    .offset(x: travel * fraction)
            }
            .frame(height: geometry.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                set(NotchSoundPanel.fraction(at: Double(drag.location.x), width: Double(width), knob: Double(Self.knob)))
            })
        }
        .frame(height: 18)
        .opacity(enabled ? 1 : 0.35)
        .allowsHitTesting(enabled)
        .onHover { hovering = $0 }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(Text(verbatim: "\(Int((min(1, max(0, value)) * 100).rounded()))%"))
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment: set(min(1, value + Self.accessibilityStep))
            case .decrement: set(max(0, value - Self.accessibilityStep))
            @unknown default: break
            }
        }
    }
}
