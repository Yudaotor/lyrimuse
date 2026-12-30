import LyrimuseCore
import SwiftUI

/// 播放器格子右上角的灰色小标记(ⓘ):装的大版本比我们实测过的新时才出现。悬停弹一句「尚未在 2.x 上测试」,
/// 点开是说明(可忽略、可反馈)。跟页面右上角的「?」同一类玻璃小圆钮。独立按钮,不塞进格子的勾选里。
///
/// 单版本播放器的说明是标记自己弹的浮层;有几个版本的播放器说明写在版本浮层里(`PlayerVariantsPopover`,由名字下面那一行弹),
/// 标记只开那一个,自己不弹。
struct PlayerVersionMarker: View {
    let player: PlaybackPlayer
    let variants: [StalePlayerVariant]
    /// 点开的浮层由标记自己弹(单版本)。
    let presentsPopover: Bool
    /// 点开的浮层开着没有。
    @Binding var isOpen: Bool
    /// 指针在标记上:置真时压住格子自己的悬停说明,免得弹两个气泡。
    @Binding var hovered: Bool

    @State private var tipShown = false
    /// 标记自己那个浮层里画说明还是短提示。收起时不清,清了收起动画里会闪成短提示。
    @State private var showsDetail = false
    @State private var hoverTask: Task<Void, Never>?
    @State private var anchorHovered = false
    @State private var popoverHovered = false

    /// 比格子的勾选圈略小,压在右上角不碰名字。
    private let markerDiameter: CGFloat = 16

    /// 多个变体时,鼠标提示取主版本最高的那一个。
    private var tooltipMajor: String {
        variants.map(\.majorLabel).max { !PlayerVersionCompare.majorLabelGreater($0, than: $1) } ?? ""
    }

    private var tooltip: String { String(format: L10n.t("尚未在 %@ 上测试"), "\(tooltipMajor).x") }

    private var popoverShown: Binding<Bool> {
        Binding(get: { tipShown || (presentsPopover && isOpen) },
                set: { shown in
                    guard !shown else { return }
                    tipShown = false
                    if presentsPopover { isOpen = false }
                })
    }

    var body: some View {
        Button {
            hoverTask?.cancel()
            tipShown = false
            isOpen = true
        } label: {
            Image(systemName: "info")
                .font(.system(size: markerDiameter * 0.43, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: markerDiameter, height: markerDiameter)
                .contentShape(Circle())
        }
        .buttonStyle(SettingsGlassHoverButtonStyle(isOpen: isOpen || tipShown, pressScale: 0.9))
        .settingsCardBackground(cornerRadius: markerDiameter / 2)
        .accessibilityLabel(tooltip)
        .onHover { anchorHovered = $0; hovered = $0; scheduleHover() }
        .popover(isPresented: popoverShown, arrowEdge: .bottom) {
            if presentsPopover, isOpen || showsDetail, let variant = variants.first {
                PlayerVersionPopover(player: player, variant: variant)
            } else {
                Text(tooltip)
                    .font(.callout)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: 220, alignment: .leading)
                    .onHover { popoverHovered = $0; scheduleHover() }
            }
        }
        .onChange(of: isOpen) { _, open in
            if open { hoverTask?.cancel(); tipShown = false; showsDetail = true }
        }
        .onChange(of: tipShown) { _, shown in
            if !shown { popoverHovered = false }
        }
        .onDisappear {
            hoverTask?.cancel()
            hovered = false
            // 标记没了(忽略了、关掉了这个版本),自己弹的浮层跟着收;版本浮层不归它管,留着。
            if presentsPopover { isOpen = false }
        }
    }

    /// 指针在圆钮或短提示上算悬停,移开延一会儿收。点开了说明就不再弹短提示。
    private func scheduleHover() {
        let inside = anchorHovered || popoverHovered
        hoverTask?.cancel()
        hoverTask = Task {
            try? await Task.sleep(for: HoverPopoverTiming.delay(entering: inside))
            guard !Task.isCancelled else { return }
            if !inside {
                tipShown = false
            } else if !isOpen {
                showsDetail = false
                tipShown = true
            }
        }
    }
}

/// 单版本播放器的说明浮层,点「反馈问题…」翻到反馈页。忽略或反馈之后标记消失,浮层跟着收。
private struct PlayerVersionPopover: View {
    let player: PlaybackPlayer
    let variant: StalePlayerVariant

    @State private var showsFeedback = false

    var body: some View {
        Group {
            if showsFeedback {
                PlayerVersionFeedbackPage(variant: variant) { showsFeedback = false }
            } else {
                mainPage
            }
        }
        .padding(14)
        .frame(width: 280, alignment: .leading)
        .onPlayerVersionFeedbackDebug { if $0 == variant.bundleID { showsFeedback = true } }
    }

    private var mainPage: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                PlayerIconView(player: player, size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(String(format: L10n.t("尚未在 %@ 上测试"), "\(PlayerVersionPrompt.displayName(variant)) \(variant.majorLabel).x"))
                        .font(.callout.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(String(format: L10n.t("已安装 %1$@ · 已测试到 %2$@"), variant.installed, variant.testedTo))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(L10n.t("多数功能可照常使用，个别可能异常"))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            PlayerVersionNoteButtons(variant: variant) { showsFeedback = true }
        }
    }
}

/// 说明下面那两颗按钮:「忽略 N.x」「反馈问题…」。单版本浮层和版本浮层共用。
struct PlayerVersionNoteButtons: View {
    let variant: StalePlayerVariant
    let onFeedback: () -> Void

    var body: some View {
        PlayerVersionButtonRow {
            Button(String(format: L10n.t("忽略 %@"), "\(variant.majorLabel).x")) { PlayerVersionPrompt.ignore(variant) }
            Button(L10n.t("反馈问题…"), action: onFeedback)
        }
    }
}

/// 反馈页:列出会带上的信息,给「发送邮件」「前往 GitHub」。两颗都按忽略处理,这个版本随即不再提示,由外面收起或翻回去。
struct PlayerVersionFeedbackPage: View {
    let variant: StalePlayerVariant
    let onBack: () -> Void

    var body: some View {
        let name = PlayerVersionPrompt.displayName(variant)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .contentShape(Circle())
                }
                .buttonStyle(SettingsGlassHoverButtonStyle(pressScale: 0.9))
                .settingsCardBackground(cornerRadius: 11)
                .accessibilityLabel(L10n.t("返回"))
                Text(String(format: L10n.t("反馈 %1$@ %2$@ 的问题"), name, variant.installed))
                    .font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("将附带以下信息"))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                    infoRow(L10n.t("播放器"), "\(name) \(variant.installed)")
                    infoRow(L10n.t("已测试到"), variant.testedTo)
                    infoRow("Lyrimuse", FeedbackReporter.appVersion())
                    infoRow("macOS", FeedbackReporter.macOSVersion())
                }
            }
            .font(.caption)
            Text(L10n.t("GitHub 上的反馈公开可见"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            PlayerVersionButtonRow {
                Button(L10n.t("发送邮件")) { PlayerVersionPrompt.sendEmail(variant) }
                Button(L10n.t("前往 GitHub")) { PlayerVersionPrompt.openIssue(variant) }
            }
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 靠右的一排玻璃按钮;译文长、一排放不下时上下叠。
private struct PlayerVersionButtonRow<Buttons: View>: View {
    @ViewBuilder let buttons: () -> Buttons

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttons() }
            VStack(alignment: .trailing, spacing: 6) { buttons() }
        }
        .lineLimit(1)
        .font(.callout)
        .settingsGlassButtons()
        .buttonBorderShape(.capsule)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

extension View {
    /// `debug/player-version-popover?do=feedback`:开着的浮层收到后翻到那个版本的反馈页。
    func onPlayerVersionFeedbackDebug(_ show: @escaping (String) -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: DebugDeepLinks.playerVersionPopoverNotification)) { note in
            guard note.userInfo?["action"] as? String == LyrimuseDeepLink.PlayerVersionPopoverAction.feedback.rawValue,
                  let id = note.object as? String else { return }
            show(id)
        }
    }
}
