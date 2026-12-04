import AppKit
import LyrimuseCore
import SwiftUI

/// 「本次更新」卡片(`Window(id: "whats-new")`,见 App.swift):菜单栏面板顶部的「已更新到 X」、右键菜单「查看本次更新…」
/// 和深链 `whats-new` 开它。内容是包里 CHANGELOG 里这次升级跨过的各节(补丁版连带它的 x.y.0),按界面语言取译文
/// (`WhatsNewCenter.currentNotes`),分小节列条目;跨了几版时每版一段、新的在前,每段顶上一个版本号小标题,只有一版时不画。
/// 底下一个去 GitHub 发布页的链接和「好」。见 14 章决策 155、305。
struct WhatsNewWindow: View {
    static let sceneID = "whats-new"

    @State private var notesByVersion: [ReleaseNotes.VersionNotes] = []
    @ObservedObject private var languageSettings = AppLanguageObserver.shared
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
            footer
        }
        .frame(width: 520, height: 600)
        .background { LastfmGlassGlow().ignoresSafeArea() }
        .navigationTitle(String(format: L10n.t("%@ 更新内容"), version))
        .task(id: L10n.current) { notesByVersion = WhatsNewCenter.currentNotes() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            LyrimuseAppIconImage()
                .frame(width: 48, height: 48)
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

    private var footer: some View {
        HStack {
            Button(L10n.t("在 GitHub 查看这一版的发布说明")) {
                NSWorkspace.shared.open(UpdateChannel.releasePageURL(displayVersion: version))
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
