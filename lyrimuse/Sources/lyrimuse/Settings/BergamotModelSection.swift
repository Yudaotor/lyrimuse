import LyrimuseCore
import SwiftUI

/// 「译文」卡里 Bergamot 那一段:开关,打开后是按源语言下载模型的网格(排法同 `LanguagePackSection`)。
///
/// 一格代表一种歌词语言,不是一个模型:翻成中文的日语要「日 → 英」「英 → 中」两个,点一格把缺的都下了。删一格只删它自己那一个
/// (日语格删「日 → 英」),别的语言还要用的英语模型归英语那一格删。
struct BergamotModelSection: View {
    @ObservedObject private var features = FeatureSettingsStore.shared
    @ObservedObject private var store = BergamotModelStore.shared
    @State private var confirming: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 默认就列出来的;其余收在「更多语言」后面,已下载或在下载的照样列出来。
    private static let common = ["en", "ja", "ko", "zh-Hans", "zh-Hant", "es", "fr", "de", "pt", "it", "ru", "vi", "th", "id", "ar", "tr"]

    /// 跟 `LanguagePackSection.target` 同一个来源:`auto` 按 features.json 里的系统语言。
    private var target: String {
        let raw = features.lyricsTranslationLanguage == .auto ? features.systemLanguage : features.lyricsTranslationLanguage.rawValue
        return BergamotModelCatalog.modelLanguage(raw)
    }

    private var sources: [String] {
        let rank = Dictionary(uniqueKeysWithValues: Self.common.enumerated().map { ($1, $0) })
        return BergamotModelCatalog.sources(for: target).sorted { a, b in
            let ia = rank[a] ?? .max, ib = rank[b] ?? .max
            if ia != ib { return ia < ib }
            return Self.name(a).compare(Self.name(b), options: [], range: nil, locale: L10n.locale) == .orderedAscending
        }
    }

    private static func name(_ code: String) -> String {
        L10n.locale.localizedString(forIdentifier: code) ?? code
    }

    private func isReady(_ source: String) -> Bool { store.missing(from: source, to: target).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            SettingsRow(
                icon: "cpu",
                title: L10n.t("Bergamot 本机翻译"),
                subtitle: L10n.t("使用 Firefox 的翻译模型，需按语言下载")
            ) {
                Toggle("", isOn: Binding(
                    get: { features.lyricsBergamotTranslation },
                    set: { features.lyricsBergamotTranslation = $0; Task { await features.save() } }
                ))
            }
            if features.lyricsBergamotTranslation {
                CardDivider()
                modelRow
                if store.expanded { modelList }
            }
        }
        .onAppear { store.refresh() }
        .confirmationDialog(
            confirming.map { String(format: L10n.t("删除「%@」的翻译模型？"), Self.name($0)) } ?? "",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible, presenting: confirming
        ) { source in
            Button(L10n.t("删除"), role: .destructive) {
                store.remove(Array(BergamotModelCatalog.route(from: source, to: target).prefix(1)))
            }
            Button(L10n.t("取消"), role: .cancel) {}
        }
    }

    private var modelRow: some View {
        SettingsRow(icon: "square.and.arrow.down.on.square", title: L10n.t("Bergamot 翻译模型")) {
            HStack(spacing: 8) {
                Text(summary)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(store.expanded ? 90 : 0))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { store.expanded.toggle() }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { store.expanded.toggle() }
    }

    private var summary: String {
        let all = sources
        let count = String(format: L10n.t("已下载 %@ / %@"), "\(all.filter(isReady).count)", "\(all.count)")
        return store.installedBytes > 0 ? "\(count) · \(EnrichCacheStore.byteText(store.installedBytes))" : count
    }

    @ViewBuilder
    private var modelList: some View {
        let all = sources
        let shown = store.showsAllLanguages ? all : all.filter {
            Self.common.contains($0) || isReady($0) || store.progress[$0] != nil
        }
        SettingsNote {
            Text(all.isEmpty ? L10n.t("没有可翻译为当前译文语言的模型") : L10n.t("点按即可下载，点按已下载的语言可删除"))
        }
        if let problem = store.problem {
            SettingsNote { Text(Self.text(problem)).foregroundStyle(.orange) }
        }
        SettingsRawRow {
            SettingsEqualColumns(columns: SettingsLanguageTile.columns, spacing: 6) {
                ForEach(shown, id: \.self) { cell($0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.t("Bergamot 翻译模型"))
        }
        let unused = store.unused(for: target)
        if shown.count < all.count || store.showsAllLanguages || !unused.isEmpty {
            SettingsNote {
                if shown.count < all.count || store.showsAllLanguages {
                    Button(store.showsAllLanguages ? L10n.t("收起") : L10n.t("更多语言")) { store.showsAllLanguages.toggle() }
                }
                if !unused.isEmpty {
                    Button(String(format: L10n.t("删除其他译文语言的模型（%@）"),
                                  EnrichCacheStore.byteText(unused.reduce(0) { $0 + $1.unpackedSize }))) {
                        store.remove(unused)
                    }
                    .disabled(!store.progress.isEmpty)
                }
            }
            .controlSize(.small)
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
            .padding(.bottom, 4)
        }
    }

    /// 已下载的点一下问要不要删,没下载的点一下就下,下载中和排队的点一下取消。
    private func cell(_ source: String) -> some View {
        let name = Self.name(source)
        let progress = store.progress[source]
        let missing = store.missing(from: source, to: target)
        let ready = missing.isEmpty
        let size = EnrichCacheStore.byteText((ready ? Array(BergamotModelCatalog.route(from: source, to: target).prefix(1)) : missing)
            .reduce(0) { $0 + (ready ? $1.unpackedSize : $1.downloadSize) })
        return Button {
            if progress != nil {
                store.cancel(source)
            } else if ready {
                confirming = source
            } else {
                store.download(source, to: target)
            }
        } label: {
            SettingsLanguageTile(title: name, mark: progress != nil ? .progress : ready ? .on : .download,
                                 detail: progress.map { "\(Int($0 * 100))%" } ?? size)
                .monospacedDigit()
        }
        .buttonStyle(SettingsGlassHoverButtonStyle(cornerRadius: SettingsLanguageTile.cornerRadius))
        .help(progress != nil ? L10n.t("点按取消下载") : ready ? L10n.t("点按删除") : L10n.t("点按下载"))
        .accessibilityLabel(progress != nil ? "\(name), \(L10n.t("下载中…"))"
            : String(format: ready ? L10n.t("%@，已下载") : L10n.t("%@，点按下载"), name))
    }

    private static func text(_ problem: BergamotModelStore.Problem) -> String {
        switch problem {
        case .network: return L10n.t("模型下载失败，请检查网络后重试")
        case .corrupted: return L10n.t("模型未通过校验，请重试或更新 Lyrimuse")
        case .disk: return L10n.t("无法写入模型文件，请检查磁盘和权限")
        case let .noSpace(needed): return String(format: L10n.t("磁盘空间不足，需要 %@"), EnrichCacheStore.byteText(needed))
        }
    }
}
