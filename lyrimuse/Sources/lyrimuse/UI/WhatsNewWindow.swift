import AppKit
import LyrimuseCore
import SwiftUI

/// 「本次更新」卡片(`Window(id: "whats-new")`,见 App.swift):菜单栏面板顶部的「已更新到 X」、右键菜单「查看本次更新…」
/// 和深链 `whats-new` 开它。内容是包里 CHANGELOG 里这次升级跨过的各节(补丁版连带它的 x.y.0),按界面语言取译文
/// (`WhatsNewCenter.currentNotes`),分小节列条目;跨了几版时每版一段、新的在前,每段顶上一个版本号小标题,只有一版时不画。
/// 底下一行「去 GitHub 点个 star」,细线隔开,再下面是去 GitHub 发布页的链接和「好」。见 14 章决策 155、305、368。
struct WhatsNewWindow: View {
    static let sceneID = "whats-new"

    @State private var notesByVersion: [ReleaseNotes.VersionNotes] = []
    @ObservedObject private var languageSettings = AppLanguageObserver.shared
    @ObservedObject private var githubStars = GitHubStarsService.shared
    @Environment(\.dismissWindow) private var dismissWindow

    private let version = SparkleUpdaterManager.appVersionString

    var body: some View {
        VStack(spacing: 0) {
            header
            if notesByVersion.isEmpty {
                ContentUnavailableView(String(format: L10n.t("%@ 更新内容"), version), systemImage: "sparkles")
                    .frame(maxHeight: .infinity)
            } else {
                notes
            }
            starLine
            footer
        }
        .frame(width: 520, height: 600)
        .background { LastfmGlassGlow().ignoresSafeArea() }
        .navigationTitle(String(format: L10n.t("%@ 更新内容"), version))
        .task(id: L10n.current) { notesByVersion = WhatsNewCenter.currentNotes() }
        .task { await githubStars.refreshIfStale() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            LyrimuseFestivalAppIcon(side: 48)
                .accessibilityHidden(true)
            Text(String(format: L10n.t("%@ 更新内容"), version))
                .font(.system(size: 18, weight: .semibold))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .padding(.top, 4)
    }

    private var notes: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                ForEach(Array(notesByVersion.enumerated()), id: \.offset) { _, group in
                    VStack(alignment: .leading, spacing: 10) {
                        if notesByVersion.count > 1 {
                            Text(verbatim: group.version)
                                .font(.system(size: 15, weight: .semibold))
                                .padding(.leading, 4)
                                .accessibilityAddTraits(.isHeader)
                        }
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(Array(group.sections.enumerated()), id: \.offset) { _, section in
                                sectionCard(section)
                            }
                        }
                    }
                }
            }
            .textSelection(.enabled)
            .padding(.horizontal, 20)
            .padding(.vertical, Self.edgeFade + 2)
        }
        // 液态玻璃卡片的投影会铺满两侧留白,滚动区边缘一刀切开就是一条横贯整宽的灰带;
        // 上下边缘淡出,滚动条那一列不淡。卡片离边缘的留白要大于淡出高度,停在顶 / 底时卡片本身不被淡掉。见 14 章决策 235。
        .mask {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.edgeFade)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.edgeFade)
                }
                Color.black.frame(width: 16)
            }
        }
    }

    private func sectionCard(_ section: ReleaseNotes.Section) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !section.title.isEmpty {
                Text(section.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "•")
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    Text(item)
                        .font(.system(size: 13))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCardBackground(cornerRadius: 14)
    }

    private static let edgeFade: CGFloat = 14

    /// 整行可点;文字跟下面的链接左对齐(行外 14 + 行内 10 = 链接那一行的 24)。star 数取不到就不画。
    private var starLine: some View {
        VStack(spacing: 4) {
            Button {
                StarPromptCenter.shared.openRepository()
            } label: {
                HStack(spacing: 8) {
                    Text(L10n.t("喜欢这次更新？去 GitHub 点个 star"))
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 12)
                    if let stars = githubStars.starCount {
                        GitHubStarCount(count: stars)
                    }
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.glassRow)
            .padding(.horizontal, 14)
            Rectangle()
                .fill(.primary.opacity(0.08))
                .frame(height: 0.5)
                .padding(.horizontal, 24)
        }
    }

    private var footer: some View {
        HStack {
            Button(L10n.t("在 GitHub 查看这一版的发布说明")) {
                ExternalOpener.open(UpdateChannel.releasePageURL(displayVersion: version))
            }
            .buttonStyle(.link)
            Spacer(minLength: 12)
            Button(L10n.t("好")) { dismissWindow(id: Self.sceneID) }
                .keyboardShortcut(.defaultAction)
        }
        .font(.system(size: 12.5))
        .settingsGlassButtons()
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }
}
