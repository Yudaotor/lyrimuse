import AppKit
import Combine
import LyrimuseCore
import SwiftUI

/// 实时活动在界面上用的名字和图标,设置分段、面板格子、右键菜单都取这一份。
enum LiveActivitySurface {
    static let symbolName = "capsule.inset.filled"
    static var title: String { L10n.t("实时活动") }
}

/// 有没有哪块屏中间是摄像头孔(系统灵动岛就在那里)。只有「实时活动」那一段露面时才有人看它。
@MainActor
final class IslandScreenObserver: ObservableObject {
    @Published private(set) var hasIslandScreen = IslandScreenObserver.current()
    private var observers: [AnyCancellable] = []

    init() {
        let center = NotificationCenter.default
        observers = [NSApplication.didChangeScreenParametersNotification, NotchLyricsWindowController.debugGeometryChanged].map {
            center.publisher(for: $0).receive(on: RunLoop.main).sink { [weak self] _ in self?.refresh() }
        }
    }

    private func refresh() {
        let value = Self.current()
        if value != hasIslandScreen { hasIslandScreen = value }
    }

    private static func current() -> Bool {
        NSScreen.screens.contains { NotchLyricsWindowController.geometry(for: $0).island.isIsland }
    }
}

/// 「实时活动」那一段开关下面的提示,同时最多一条;没有要说的时整张卡不出现。
struct LiveActivityNoticeCard: View {
    @StateObject private var islandScreens = IslandScreenObserver()
    @ObservedObject private var controller = LiveActivityController.shared
    @ObservedObject private var settings = AppSettings.shared

    private var notice: LiveActivityDebug.Notice? {
        if let shown = controller.noticeOverride { return shown }
        guard settings.showLiveActivity else { return nil }
        if let shown = controller.notice { return shown }
        return islandScreens.hasIslandScreen && settings.notchOverlayEnabled ? .overlap : nil
    }

    var body: some View {
        if let notice {
            SettingsCard(cornerRadius: 18) {
                switch notice {
                case .systemOff:
                    SettingsRow(icon: "bell.slash", title: L10n.t("系统设置中已关闭 Lyrimuse 的实时活动")) {
                        Button(L10n.t("打开系统设置")) { controller.openSystemSettings() }
                    }
                case .dismissed:
                    SettingsRow(icon: "xmark.circle", title: L10n.t("实时活动已手动关闭")) {
                        Button(L10n.t("重新显示")) { controller.showAgain() }
                    }
                case .needsWindow:
                    SettingsRow(icon: "info.circle", title: L10n.t("打开悬浮歌词或灵动岛后可用")) { EmptyView() }
                case .overlap:
                    SettingsRow(icon: "info.circle", title: L10n.t("内建屏幕上会与灵动岛歌词重叠")) { EmptyView() }
                }
            }
        }
    }
}

extension LiveActivityCardStyle {
    var displayName: String {
        switch self {
        case .classic: return L10n.t("默认")
        case .list: return L10n.t("歌词列表")
        case .focus: return L10n.t("大字歌词")
        }
    }
}

extension LiveActivityPillStyle {
    var displayName: String {
        switch self {
        case .coverAndLyrics: return L10n.t("封面和歌词")
        case .lyricsAndSecondary: return L10n.t("歌词和副行")
        case .wide: return L10n.t("加宽")
        }
    }
}

/// 「卡片内容」那颗「恢复默认」:只管正选着的这一套,别的样式改过的不动。
@MainActor
enum LiveActivityCardDefaults {
    /// 恢复默认写的两项,加上正选着的样式:换了样式,「撤销」就作废,按钮管的是新选的那一套。
    static let resetFields: [StyleResetField] = [.init(\.liveActivityCardOptions), .init(\.liveActivityCardLines), .init(\.liveActivityCardStyle)]

    static func restoreDefaults() {
        let settings = AppSettings.shared
        settings.liveActivityCardOptions.reset(settings.liveActivityCardStyle)
        if settings.liveActivityCardStyle == .list { settings.liveActivityCardLines = LiveActivityCardMetrics.defaultListLines }
    }
}

/// 「菜单栏胶囊」那颗「恢复默认」:只管正选着的这一种的宽度。
@MainActor
enum LiveActivityPillDefaults {
    static let resetFields: [StyleResetField] = [.init(\.liveActivityPillWidths), .init(\.liveActivityPillStyle)]

    static func restoreDefaults() {
        let settings = AppSettings.shared
        settings.liveActivityPillWidths.reset(settings.liveActivityPillStyle)
    }
}

/// 点开后的卡片用哪套样式、放哪些内容,和菜单栏胶囊的样式、宽度。
struct LiveActivityStyleCards: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var undo = StyleResetUndo.shared

    private var style: LiveActivityCardStyle { settings.liveActivityCardStyle }
    private var options: LiveActivityCardOptions { settings.liveActivityCardOptions[style] }

    var body: some View {
        SettingsGroupCard(title: L10n.t("样式")) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(LiveActivityCardStyle.allCases, id: \.self) { choice in
                    LiveActivityStyleTile(style: choice, isCurrent: choice == style,
                                          state: LiveActivityPreviewSample.state(choice, settings: settings)) {
                        settings.liveActivityCardStyle = choice
                    }
                }
            }
            .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
        }
        SettingsGroupCard(title: L10n.t("卡片内容"), accessory: AnyView(resetButton(.liveActivityCard))) { contentRows }
        SettingsGroupCard(title: L10n.t("菜单栏胶囊"), accessory: AnyView(resetButton(.liveActivityPill))) {
            SettingsRowGroup {
                VStack(spacing: 0) {
                    SettingsRow(icon: "menubar.rectangle", title: L10n.t("显示"),
                                subtitle: settings.liveActivityPillStyle == .wide ? L10n.t("可能会挤掉几个菜单栏图标") : nil,
                                trailingWrapsBelow: true) {
                        SettingsGlassTabPicker(selection: $settings.liveActivityPillStyle, options: LiveActivityPillStyle.allCases,
                                               label: \.displayName, compact: true)
                    }
                    CardDivider()
                    LiveActivityPillWidthRow()
                }
            }
        }
    }

    private func resetButton(_ form: StyleResetForm) -> some View {
        let canUndo = undo.canUndo(form)
        return Button(canUndo ? L10n.t("撤销") : L10n.t("恢复默认")) {
            if canUndo { undo.undo(form) } else { undo.restoreDefaults(form) }
        }
        .settingsGlassButtons()
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .onDisappear { undo.forgetAll() }
    }

    private var contentRows: some View {
        VStack(spacing: 10) {
            SettingsRowGroup {
                VStack(spacing: 0) {
                    if style == .list {
                        SettingsRow(icon: "list.bullet", title: L10n.t("行数")) {
                            SettingsGlassTabPicker(selection: $settings.liveActivityCardLines,
                                                   options: LiveActivityCardMetrics.listLineChoices, label: { "\($0)" }, compact: true)
                        }
                        CardDivider()
                    }
                    SettingsRow(icon: "text.append", title: L10n.t("副行")) {
                        SettingsGlassMenuPicker(selection: secondary, options: LiveActivityCardOptions.secondaryChoices(style),
                                                label: \.displayName, compact: true)
                            .fixedSize()
                    }
                    .disabled(!options.items.contains(.lyric))
                }
            }
            SettingsTileGrid {
                SettingsToggleTile(icon: "photo", title: L10n.t("封面"), isOn: item(.cover)) { EmptyView() }
                    .disabled(options.items.isLastContent(.cover))
                SettingsToggleTile(icon: "music.note", title: L10n.t("歌名和歌手"), isOn: item(.title)) { EmptyView() }
                    .disabled(options.items.isLastContent(.title))
                SettingsToggleTile(icon: "quote.bubble", title: L10n.t("歌词"), isOn: item(.lyric)) { EmptyView() }
                    .disabled(options.items.isLastContent(.lyric))
                SettingsToggleTile(icon: "paintpalette", title: L10n.t("封面配色"), isOn: item(.tint)) { EmptyView() }
                SettingsToggleTile(icon: "slider.horizontal.below.rectangle", title: L10n.t("进度条"), isOn: item(.progress)) { EmptyView() }
                    .disabled(options.items.isLastContent(.progress))
                SettingsToggleTile(icon: "clock", title: L10n.t("时间"), isOn: item(.times)) { EmptyView() }
                    .disabled(!options.items.contains(.progress))
            }
        }
    }

    private func item(_ item: LiveActivityCardItems) -> Binding<Bool> {
        Binding(get: { options.items.contains(item) }, set: { on in
            if on { settings.liveActivityCardOptions[style].items.insert(item) } else { settings.liveActivityCardOptions[style].items.remove(item) }
        })
    }

    private var secondary: Binding<LyricSecondaryLine> {
        Binding(get: { options.secondary }, set: { settings.liveActivityCardOptions[style].secondary = $0 })
    }
}

/// 正选着的那种胶囊多宽。滑杆调的是一侧的字宽,数字写整枚在菜单栏上占多宽。
struct LiveActivityPillWidthRow: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var throttle = SliderCommitThrottle()

    private var style: LiveActivityPillStyle { settings.liveActivityPillStyle }
    private var textWidth: Double { throttle.value(or: Double(settings.liveActivityPillWidths[style])) }

    var body: some View {
        let widest = LiveActivityPillMetrics.defaultTextWidth
        SettingsRow(icon: "arrow.left.and.right", title: L10n.t("宽度")) {
            HStack(spacing: 8) {
                SteppedSlider(value: Binding(get: { textWidth }, set: { throttle.update($0, commit: commit) }),
                              in: Double(LiveActivityPillMetrics.minTextWidth(style))...Double(widest), step: 2,
                              onEditingChanged: { throttle.editingChanged($0, commit: commit) })
                    .frame(width: 150)
                StableReadout(text: String(format: L10n.t("%@pt"), "\(LiveActivityPillMetrics.barWidth(Int(textWidth), style: style))"),
                              widest: StableReadout.points(Double(LiveActivityPillMetrics.barWidth(widest, style: .wide))), font: nil, minWidth: 46)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func commit(_ value: Double) {
        let width = Int(value.rounded())
        if settings.liveActivityPillWidths[style] != width { settings.liveActivityPillWidths[style] = width }
    }
}

/// 一套样式的缩略图,画的是这一套此刻开着的内容。
private struct LiveActivityStyleTile: View {
    let style: LiveActivityCardStyle
    let isCurrent: Bool
    let state: LiveActivityState
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                LiveActivityPreviewCard(state: state, scale: 0.3)
                    .frame(maxWidth: .infinity)
                    .frame(height: 100)
                    .background(OverlayDesktopSurface())
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(isCurrent ? Color.accentColor : Color.primary.opacity(isHovering ? 0.35 : 0.12),
                                      lineWidth: isCurrent ? 2 : 0.5))
                Text(style.displayName)
                    .font(.system(size: 11, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel(style.displayName)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
