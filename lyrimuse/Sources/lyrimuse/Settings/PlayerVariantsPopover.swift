import AppKit
import LyrimuseCore
import SwiftUI

/// 设置「音乐 App」格子名字下面那一行版本:几个可分开的版本(`PlayerVariants`)的短名用「 · 」连起来,一行放不下写「N 个版本」;
/// 关掉了几个时写「开着的/全部 个版本」、换强调色。点开是版本浮层。不另弹悬停说明:这一行本身就是说明。
/// 只在设置页的方块格上有,引导页不露。见 14 章决策 341、342。
struct PlayerVariantsLine: View {
    let player: PlaybackPlayer
    @ObservedObject var features: FeatureSettingsStore
    /// 装的大版本比实测新的那几个版本,说明写在浮层里对应那一行下面。
    var stale: [StalePlayerVariant] = []
    /// 格子是手动勾选下没勾上的那种(图标去色、名字最淡),这一行跟着淡。
    var faded = false
    @Binding var isPresented: Bool
    @State private var hovering = false

    var body: some View {
        let variants = PlayerVariants.variants(of: player)
        let enabled = PlayerVariants.enabledCount(of: player, off: features.effectivePlayerVariantsOff)
        let partial = enabled < variants.count
        let highlighted = isPresented || hovering
        Button { isPresented.toggle() } label: {
            Group {
                if partial {
                    Text(String(format: L10n.plural("%1$d/%2$d 个版本", count: variants.count), enabled, variants.count))
                } else {
                    ViewThatFits(in: .horizontal) {
                        Text(Self.shortNames(variants))
                        Text(String(format: L10n.plural("%d 个版本", count: variants.count), variants.count))
                    }
                }
            }
            .font(CompactTileSubline.font)
            .lineLimit(1)
            .monospacedDigit()
            .foregroundStyle(style(highlighted: highlighted, partial: partial))
            .padding(.horizontal, 4)
            .padding(.vertical, CompactTileSubline.verticalPadding)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Color.accentColor.opacity(highlighted ? 0.14 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: highlighted)
        .accessibilityLabel(String(format: L10n.plural("%d 个版本：%@", count: variants.count), variants.count,
                                   L10n.list(variants.map(PlayerVariantsPopover.name))))
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            PlayerVariantsPopover(player: player, features: features, stale: stale)
        }
    }

    private func style(highlighted: Bool, partial: Bool) -> AnyShapeStyle {
        if highlighted || partial { return AnyShapeStyle(Color.accentColor) }
        return faded ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary)
    }

    /// 格子里那一行用的短名:「Mac · iPad · 概念版」。Mac、iPad 是产品名,各语言照写。
    static func shortNames(_ variants: [PlayerVariant]) -> String {
        variants.map { variant in
            switch variant.kind {
            case .mac: return "Mac"
            case .ipad: return "iPad"
            case .concept, .named: return PlayerVariantsPopover.name(variant)
            }
        }
        .joined(separator: " · ")
    }
}

/// 版本浮层:一行一个版本,图标、名字、装没装、这一版缺什么,每行一个开关。拨不了的开关画灰
/// (规则在 `PlayerVariants.toggling`:开着自动识别、这款没勾时最后一个开着的版本关不掉)。
/// 装的大版本比实测新的版本,那一行下面多一块说明(忽略 / 反馈),点「反馈问题…」整个浮层翻到反馈页。
struct PlayerVariantsPopover: View {
    let player: PlaybackPlayer
    @ObservedObject var features: FeatureSettingsStore
    var stale: [StalePlayerVariant] = []
    /// 翻到哪个版本的反馈页;那个版本不再提示(忽略了、关掉了)就自己回到主页。
    @State private var feedbackID: String?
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
        Group {
            if let variant = stale.first(where: { $0.bundleID == feedbackID }) {
                PlayerVersionFeedbackPage(variant: variant) { feedbackID = nil }
            } else {
                mainPage
            }
        }
        .padding(14)
        .frame(width: 330, alignment: .leading)
        .task {
            let ids = PlayerVariants.variants(of: player).map(\.bundleID)
            icons = await Task.detached(priority: .userInitiated) {
                ids.reduce(into: [String: NSImage]()) { $0[$1] = AppIconResolver.loadExactIcon(bundleID: $1) }
            }.value
        }
        .onPlayerVersionFeedbackDebug { feedbackID = $0 }
    }

    private var mainPage: some View {
        let variants = PlayerVariants.variants(of: player)
        let off = features.effectivePlayerVariantsOff
        return VStack(alignment: .leading, spacing: 10) {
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
                    let outdated = stale.first { $0.bundleID == variant.bundleID }
                    VStack(alignment: .leading, spacing: 8) {
                        row(variant, off: off, outdated: outdated)
                        if let outdated {
                            untestedNote(outdated)
                                .padding(.leading, 32)
                        }
                    }
                }
            }
        }
    }

    /// 跟在那一行下面的说明块:版本号已经写在那一行里,这里不带播放器名。
    private func untestedNote(_ variant: StalePlayerVariant) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(format: L10n.t("尚未在 %@ 上测试"), "\(variant.majorLabel).x"))
                .font(.system(size: 12, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            Text(L10n.t("多数功能可照常使用，个别可能异常"))
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
            PlayerVersionNoteButtons(variant: variant) { feedbackID = variant.bundleID }
                .padding(.top, 6)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
    }

    private func row(_ variant: PlayerVariant, off: Set<String>, outdated: StalePlayerVariant?) -> some View {
        let isOn = !off.contains(variant.bundleID)
        let canFlip = PlayerVariants.toggling(variant.bundleID, on: !isOn, players: features.players, off: off) != nil
        let icon = icons[variant.bundleID]
        return HStack(spacing: 10) {
            PlayerVariantIcon(variant: variant, icon: icon)
            VStack(alignment: .leading, spacing: 1) {
                Text(Self.name(variant))
                    .font(.system(size: 12.5))
                Text(status(variant, installed: icon != nil, outdated: outdated))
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

    private func status(_ variant: PlayerVariant, installed: Bool, outdated: StalePlayerVariant?) -> String {
        [outdated.map { String(format: L10n.t("已安装 %1$@ · 已测试到 %2$@"), $0.installed, $0.testedTo) }
            ?? (installed ? L10n.t("已安装") : L10n.t("未安装")),
         variant.limited ? L10n.t("不支持喜欢、播放模式和音量") : nil]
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
