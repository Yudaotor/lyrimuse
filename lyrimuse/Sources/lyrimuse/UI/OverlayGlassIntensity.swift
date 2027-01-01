import LyrimuseCore
import SwiftUI

/// 歌词窗口、悬浮歌词和灵动岛共用的五档玻璃浓度。
enum OverlayGlassIntensity: String, CaseIterable, Codable {
    case ultraThin
    case thin
    case regular
    case thick
    case ultraThick

    static let `default`: OverlayGlassIntensity = .regular

    /// L10n 键「常规」复用既有词:它已经是 `OverlayFontWeight.regular` 在用的那个键
    /// (English "Regular" / 繁体「標準」),同一个词在"浓淡"这个语境下含义没有分叉,
    /// 没必要另开一条只字面不同的翻译。其余四档是这颗设置专属的新键。
    var displayName: String {
        switch self {
        case .ultraThin: return L10n.t("超薄")
        case .thin: return L10n.t("薄")
        case .regular: return L10n.t("常规")
        case .thick: return L10n.t("厚")
        case .ultraThick: return L10n.t("特厚")
        }
    }

    var material: Material {
        switch self {
        case .ultraThin: return .ultraThinMaterial
        case .thin: return .thinMaterial
        case .regular: return .regularMaterial
        case .thick: return .thickMaterial
        case .ultraThick: return .ultraThickMaterial
        }
    }
}

/// 两个歌词面板使用相同的原生玻璃选项，各自保存选择。
enum LyricsGlassStyle: String, CaseIterable, Codable {
    case clear, regular, frosted

    static let `default` = LyricsGlassStyle.clear

    var displayName: String {
        switch self {
        case .clear: return L10n.t("清透")
        case .regular: return L10n.t("标准")
        case .frosted: return L10n.t("磨砂")
        }
    }

    var intensity: OverlayGlassIntensity {
        switch self {
        case .clear: return .ultraThin
        case .regular: return .thick
        case .frosted: return .regular
        }
    }
}

struct LyricsGlassPicker: View {
    @Binding var selection: LyricsGlassStyle
    @Binding var tuning: LyricsGlassTuning

    var body: some View {
        let isDefault = selection == .default && tuning == .init()
        HStack(spacing: 5) {
            ViewThatFits(in: .horizontal) {
                SettingsGlassTabPicker(selection: $selection, options: LyricsGlassStyle.allCases,
                                       label: \.displayName, compact: true)
                SettingsGlassMenuPicker(selection: $selection, options: LyricsGlassStyle.allCases,
                                        label: \.displayName, compact: true)
            }
            Button {
                selection = .default
                tuning = .init()
            } label: {
                Text(L10n.t("重置"))
                    .font(.system(size: 12))
                    .foregroundStyle(isDefault ? .tertiary : .primary)
                    .padding(.horizontal, 7)
                    .frame(height: 28)
                    .contentShape(Capsule())
            }
            .buttonStyle(SettingsGlassHoverButtonStyle())
            .settingsCardBackground(cornerRadius: 14)
            .disabled(isDefault)
            .accessibilityLabel("\(L10n.t("重置")) \(L10n.t("玻璃样式"))")
            .fixedSize()
        }
    }
}

struct LyricsGlassControls: View {
    let style: LyricsGlassStyle
    @Binding var tuning: LyricsGlassTuning

    var body: some View {
        SettingsTileGrid(columns: style == .frosted ? 1 : 2) {
            if style != .frosted {
                SettingsToggleTile(icon: "arrow.triangle.2.circlepath", title: L10n.t("实时刷新"),
                                   isOn: $tuning.liveRefresh)
            }
            GlassSlider(title: L10n.t("玻璃透明度"), value: tuning.transparency, range: LyricsGlassTuning.transparencyRange) {
                tuning = tuning.adjusting(transparency: $0)
            }
            if style == .regular {
                GlassSlider(title: L10n.t("模糊"), value: tuning.blur, range: LyricsGlassTuning.blurRange) {
                    tuning = tuning.adjusting(blur: $0)
                }
                GlassSlider(title: L10n.t("变暗"), value: tuning.dim, range: LyricsGlassTuning.dimRange) {
                    tuning = tuning.adjusting(dim: $0)
                }
            }
        }
    }
}

private struct GlassSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let commit: (Double) -> Void
    @State private var throttle = SliderCommitThrottle()

    var body: some View {
        let current = throttle.value(or: value)
        OverlayRowSliderTile(
            title: title, reading: "\(Int(current))%",
            value: Binding(get: { current }, set: { throttle.update($0, commit: commit) }),
            range: range, step: 1, onEditingChanged: { throttle.editingChanged($0, commit: commit) }
        )
        .onDisappear { throttle.editingChanged(false, commit: commit) }
    }
}

enum OverlayBackgroundStyle: CaseIterable {
    case color, frostedGlass, liquidGlass

    static var available: [Self] {
        if #available(macOS 26.0, *) { return allCases }
        return [.color, .frostedGlass]
    }

    var displayName: String {
        switch self {
        case .color: return L10n.t("颜色")
        case .frostedGlass: return L10n.t("毛玻璃")
        case .liquidGlass: return L10n.t("液态玻璃")
        }
    }
}
