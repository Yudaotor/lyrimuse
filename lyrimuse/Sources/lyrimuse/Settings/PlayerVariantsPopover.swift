import AppKit
import LyrimuseCore
import SwiftUI

/// 设置「音乐 App」格子右上角的版本角标:几个可分开的版本(`PlayerVariants`),关掉了几个时写成「开着的 / 全部」、换强调色。
/// 点开是版本浮层。只在设置页的方块格上叠,引导页不露。见 14 章决策 341。
struct PlayerVariantsBadge: View {
    let player: PlaybackPlayer
    @ObservedObject var features: FeatureSettingsStore
    @Binding var isPresented: Bool

    var body: some View {
        let variants = PlayerVariants.variants(of: player)
        let enabled = PlayerVariants.enabledCount(of: player, off: features.effectivePlayerVariantsOff)
        let partial = enabled < variants.count
        Button { isPresented.toggle() } label: {
            HStack(spacing: 2) {
                Image(systemName: "square.on.square")
                    .font(.system(size: 8, weight: .bold))
                Text(partial ? "\(enabled)/\(variants.count)" : "\(variants.count)")
                    .font(.system(size: 9.5, weight: .semibold))
                    .monospacedDigit()
            }
            .foregroundStyle(isPresented || partial ? Color.accentColor : Color.secondary)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(Capsule().fill(fill(partial: partial)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(note(variants))
        .hoverNote(note(variants))
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            PlayerVariantsPopover(player: player, features: features)
        }
    }

    private func fill(partial: Bool) -> Color {
        if isPresented { return Color.accentColor.opacity(0.18) }
        return partial ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.07)
    }

    private func note(_ variants: [PlayerVariant]) -> String {
        String(format: L10n.plural("%d 个版本：%@", count: variants.count), variants.count,
               L10n.list(variants.map(PlayerVariantsPopover.name)))
    }
}

/// 版本浮层:一行一个版本,图标、名字、装没装、这一版缺什么,每行一个开关。拨不了的开关画灰
/// (规则在 `PlayerVariants.toggling`:开着自动识别、这款没勾时最后一个开着的版本关不掉)。
struct PlayerVariantsPopover: View {
    let player: PlaybackPlayer
    @ObservedObject var features: FeatureSettingsStore
    /// 装着的版本各自的图标,后台读;没读好之前当作没装、画播放器图标。
    @State private var icons: [String: NSImage] = [:]

    static func name(_ variant: PlayerVariant) -> String {
        switch variant.kind {
        case .mac: return L10n.t("Mac 版")
        case .ipad: return L10n.t("iPad 版")
        case .concept: return L10n.t("概念版")
        case .named: return variant.name
        }
    }

    var body: some View {
        let variants = PlayerVariants.variants(of: player)
        let off = features.effectivePlayerVariantsOff
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                PlayerIconView(player: player, size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(player.displayName)
                        .font(.system(size: 13, weight: .semibold))
                    Text(L10n.t("选择要识别的版本"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                ForEach(variants) { variant in
                    row(variant, off: off)
                }
            }
            Divider()
            Text(features.players.contains(.auto)
                 ? L10n.t("关掉的版本不会被识别，开着自动识别时也一样")
                 : L10n.t("关掉的版本不显示歌词，也不计入收听记录"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 330)
        .task {
            let ids = variants.map(\.bundleID)
            icons = await Task.detached(priority: .userInitiated) {
                ids.reduce(into: [String: NSImage]()) { $0[$1] = AppIconResolver.loadExactIcon(bundleID: $1) }
            }.value
        }
    }

    private func row(_ variant: PlayerVariant, off: Set<String>) -> some View {
        let isOn = !off.contains(variant.bundleID)
        let canFlip = PlayerVariants.toggling(variant.bundleID, on: !isOn, players: features.players, off: off) != nil
        let icon = icons[variant.bundleID]
        return HStack(spacing: 10) {
            PlayerVariantIcon(variant: variant, icon: icon)
            VStack(alignment: .leading, spacing: 1) {
                Text(Self.name(variant))
                    .font(.system(size: 12.5))
                Text(status(variant, installed: icon != nil))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(Self.name(variant), isOn: Binding(
                get: { isOn },
                set: { features.setPlayerVariant(variant.bundleID, on: $0) }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .disabled(!canFlip)
        }
    }

    private func status(_ variant: PlayerVariant, installed: Bool) -> String {
        [installed ? L10n.t("已安装") : L10n.t("未安装"),
         variant.limited ? L10n.t("不支持喜欢、播放模式和音量") : nil,
         variant.untested ? L10n.t("未单独测试") : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

/// 版本自己的 App 图标;没装的退回播放器图标,去色压淡。
private struct PlayerVariantIcon: View {
    let variant: PlayerVariant
    let icon: NSImage?

    var body: some View {
        if let icon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 22, height: 22)
        } else {
            PlayerIconView(player: variant.player, size: 22)
                .saturation(0)
                .opacity(0.45)
        }
    }
}
