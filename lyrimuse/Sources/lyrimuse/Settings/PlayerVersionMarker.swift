import LyrimuseCore
import SwiftUI

/// 播放器格子右上角的灰色小标记(ⓘ):装的大版本比我们实测过的新时才出现。悬停弹一句「尚未在 2.x 上测试」,
/// 点开是版本说明浮层(可忽略、可反馈)。跟页面右上角的「?」同一类玻璃小圆钮。独立按钮,不塞进格子的勾选里。
struct PlayerVersionMarker: View {
    let player: PlaybackPlayer
    let variants: [StalePlayerVariant]
    /// 指针在标记上:置真时压住格子自己的悬停说明,免得弹两个气泡。
    @Binding var hovered: Bool

    @State private var isPresented = false
    /// 这次是点开的(富浮层),不是悬停出来的(短提示)。
    @State private var openedByClick = false
    @State private var pinnedByClick = false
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

    var body: some View {
        Button {
            hoverTask?.cancel()
            openedByClick = true
            pinnedByClick = true
            isPresented = true
        } label: {
            Image(systemName: "info")
                .font(.system(size: markerDiameter * 0.43, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: markerDiameter, height: markerDiameter)
                .contentShape(Circle())
        }
        .buttonStyle(SettingsGlassHoverButtonStyle(isOpen: isPresented, pressScale: 0.9))
        .settingsCardBackground(cornerRadius: markerDiameter / 2)
        .accessibilityLabel(tooltip)
        .onHover { anchorHovered = $0; hovered = $0; scheduleHover() }
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            if openedByClick {
                PlayerVersionPopover(player: player, variants: variants) { isPresented = false }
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
        .onChange(of: isPresented) { _, shown in
            if !shown { pinnedByClick = false; openedByClick = false; popoverHovered = false }
        }
        .onDisappear { hoverTask?.cancel() }
    }

    /// 指针在圆钮或短提示上算悬停,移开延一会儿收(点开的富浮层不收)。
    private func scheduleHover() {
        let inside = anchorHovered || popoverHovered
        hoverTask?.cancel()
        hoverTask = Task {
            try? await Task.sleep(for: HoverPopoverTiming.delay(entering: inside))
            guard !Task.isCancelled else { return }
            if inside {
                if !isPresented { openedByClick = false; isPresented = true }
            } else if !pinnedByClick {
                isPresented = false
            }
        }
    }
}

/// 版本说明浮层:主页列出每个落后的版本(单版本播放器只有一个),点「反馈问题…」翻到反馈子页。
private struct PlayerVersionPopover: View {
    let player: PlaybackPlayer
    let variants: [StalePlayerVariant]
    let close: () -> Void

    @State private var feedbackVariant: StalePlayerVariant?

    var body: some View {
        Group {
            if let variant = feedbackVariant {
                feedbackPage(variant)
            } else {
                mainPage
            }
        }
        .padding(14)
        .frame(width: 280, alignment: .leading)
    }

    private var mainPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(variants.enumerated()), id: \.element.bundleID) { index, variant in
                if index > 0 { Divider() }
                versionBlock(variant)
            }
        }
    }

    private func versionBlock(_ variant: StalePlayerVariant) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(format: L10n.t("尚未在 %@ 上测试"), "\(variant.name) \(variant.majorLabel).x"))
                .font(.callout.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            Text(String(format: L10n.t("已安装 %1$@ · 已测试到 %2$@"), variant.installed, variant.testedTo))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(L10n.t("多数功能可照常使用，个别可能异常"))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(String(format: L10n.t("忽略 %@"), "\(variant.majorLabel).x")) {
                    PlayerVersionIgnoreStore.shared.ignore(bundleID: variant.bundleID, major: variant.majorLabel)
                    close()
                }
                Button(L10n.t("反馈问题…")) { feedbackVariant = variant }
            }
            .font(.callout)
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
        }
    }

    private func feedbackPage(_ variant: StalePlayerVariant) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button { feedbackVariant = nil } label: {
                    Image(systemName: "chevron.backward")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("返回"))
                Text(String(format: L10n.t("反馈 %1$@ %2$@ 的问题"), variant.name, variant.installed))
                    .font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("将附带以下信息"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                infoRow(L10n.t("播放器"), "\(variant.name) \(variant.installed)")
                infoRow(L10n.t("已测试到"), variant.testedTo)
                infoRow("Lyrimuse", FeedbackReporter.appVersion())
                infoRow("macOS", FeedbackReporter.macOSVersion())
            }
            Text(L10n.t("GitHub 上的反馈公开可见"))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(L10n.t("发送邮件")) {
                    FeedbackReporter.openPlayerVersionEmail(name: variant.name, installed: variant.installed, testedTo: variant.testedTo)
                    PlayerVersionIgnoreStore.shared.ignore(bundleID: variant.bundleID, major: variant.majorLabel)
                    close()
                }
                Button(L10n.t("前往 GitHub")) {
                    FeedbackReporter.openPlayerVersionIssue(name: variant.name, installed: variant.installed, testedTo: variant.testedTo)
                    PlayerVersionIgnoreStore.shared.ignore(bundleID: variant.bundleID, major: variant.majorLabel)
                    close()
                }
            }
            .font(.callout)
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label).foregroundStyle(.secondary)
            Text(value).foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        .font(.caption)
    }
}
