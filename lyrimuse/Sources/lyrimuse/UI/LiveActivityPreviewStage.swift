import AppKit
import LyrimuseCore
import SwiftUI

/// 「歌词显示 › 实时活动」那一段的预览:一小片屏幕顶端,菜单栏里是实时活动平时的样子,下面是点开后的卡片。
///
/// 真的那一份由系统在另一个进程里画(`LiveActivity/Widget.swift`),这里照它的尺寸和字号 1:1 仿一份,那边改了这里一起改。
/// 静态:内容是示例,不跟播放走,也不演逐字变亮(全仓预览的原则,见 `SectionPreviewBars` 头注)。
/// 有岛屏时画在岛里,没有时画在菜单栏右边的图标之间,跟系统的摆法一致。
struct LiveActivityPreviewStage: View {
    private static let menuBarHeight: CGFloat = 24
    private static let islandBarHeight: CGFloat = 38
    private static let cardWidth: CGFloat = 326
    private static let stageCornerRadius: CGFloat = 12

    @StateObject private var islandScreens = IslandScreenObserver()
    @ObservedObject private var menuBarAppearance = MenuBarAppearanceStore.shared
    @ObservedObject private var settings = AppSettings.shared

    private var onIslandScreen: Bool { islandScreens.hasIslandScreen }
    private var barHeight: CGFloat { onIslandScreen ? Self.islandBarHeight : Self.menuBarHeight }

    var body: some View {
        VStack(spacing: 12) {
            menuBar
            card.padding(.horizontal, 12)
        }
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                OverlayDesktopSurface()
                Color(nsColor: .windowBackgroundColor).opacity(0.16)
            }
        }
        .overlay(alignment: .bottomLeading) {
            PreviewOffBadge(isOn: settings.showLiveActivity).padding(12)
        }
        .clipShape(NotchHangingShape(bottomCornerRadius: Self.stageCornerRadius))
        .environment(\.colorScheme, menuBarAppearance.colorScheme)
        // 整块没有可点的东西。
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.t("预览"))
        .onAppear { LiveActivityController.shared.prepareForSettings() }
    }

    private var menuBar: some View {
        HStack(spacing: 0) {
            Image(systemName: "apple.logo").font(.system(size: 16)).padding(.leading, 12)
            Spacer(minLength: 12)
            if !onIslandScreen { pill.padding(.trailing, 12) }
            HStack(spacing: 11) {
                Image(systemName: "wifi")
                Image(systemName: "battery.100")
                Text(Date(), style: .time)
            }
            .font(Font(MenuBarMarqueeRenderer.font))
            .fixedSize()
            .padding(.trailing, 12)
        }
        .foregroundStyle(Color(nsColor: .labelColor).opacity(0.55))
        .frame(height: barHeight)
        .overlay { if onIslandScreen { island } }
    }

    /// 普通菜单栏里的胶囊。
    private var pill: some View {
        HStack(spacing: 0) {
            LiveActivityPreviewCover(side: 20).padding(.leading, 5).padding(.trailing, 1)
            compactText(size: 10)
        }
        .frame(height: 22)
        .background(Capsule().fill(Color(white: 0.08)))
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }

    /// 岛屏上摄像头孔两侧。
    private var island: some View {
        HStack(spacing: 0) {
            LiveActivityPreviewCover(side: 24).padding(.leading, 6)
            Color.clear.frame(width: 64)
            compactText(size: 12)
        }
        .frame(height: 32)
        .background(Capsule().fill(Color.black))
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }

    private func compactText(size: CGFloat) -> some View {
        let rows = LiveActivityText.rows(L10n.t("这里是一句歌词示例")) { LineLayoutBudgets.liveActivityWidth($0) }
        return VStack(alignment: .leading, spacing: -1) {
            ForEach(Array(rows.enumerated()), id: \.offset) { Text($1).lineLimit(1).minimumScaleFactor(0.85) }
        }
        .font(.system(size: size, weight: .semibold))
        .foregroundStyle(.white)
        .frame(width: LiveActivityText.rowWidth, alignment: .leading)
        .padding(.leading, 3)
        .padding(.trailing, 8)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                LiveActivityPreviewCover(side: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("歌名")).font(.headline)
                    Text(L10n.t("歌手")).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            Text(L10n.t("这里是一句歌词示例")).font(.title3.weight(.semibold)).lineLimit(2)
            VStack(spacing: 4) {
                ProgressView(value: 0.38).progressViewStyle(.linear).tint(.white)
                HStack {
                    Text(verbatim: "1:32")
                    Spacer(minLength: 0)
                    Text(verbatim: "4:03")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: Self.cardWidth)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color(white: 0.08)))
        .environment(\.colorScheme, .dark)
    }
}

private struct LiveActivityPreviewCover: View {
    let side: CGFloat

    var body: some View {
        ZStack {
            Color.gray.opacity(0.4)
            Image(systemName: "music.note").font(.system(size: side * 0.5)).foregroundStyle(.white)
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side / 5))
    }
}
