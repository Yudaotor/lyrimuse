import AppKit
import LyrimuseCore
import SwiftUI

/// ListenBrainz 页「Last.fm 上更早的收听不在 ListenBrainz 上」那一条的两个标记(隐藏过、导入过,`np:` 键随配置导出)
/// 和此刻该不该出、指哪条路。判据在 Core `ListenBrainzLastfmHistoryHint.evaluate`;「建议」分组那一行和最近记录空着时的入口共用。
@MainActor
final class ListenBrainzLastfmHistoryStore: ObservableObject {
    static let shared = ListenBrainzLastfmHistoryStore()

    /// `debug/listenbrainz-lastfm-history` 盖着的两个标记;nil = 照偏好。只在内存里。
    @Published private(set) var debugPreview: ListenBrainzLastfmHistoryPreview?

    private init() {}

    var dismissed: Bool {
        debugPreview?.dismissed ?? UserDefaults.standard.bool(forKey: ListenBrainzLastfmHistoryHint.dismissedKey)
    }

    var imported: Bool {
        debugPreview?.imported ?? UserDefaults.standard.bool(forKey: ListenBrainzLastfmHistoryHint.importedKey)
    }

    /// 点「隐藏」。
    func dismiss() {
        objectWillChange.send()
        UserDefaults.standard.set(true, forKey: ListenBrainzLastfmHistoryHint.dismissedKey)
    }

    /// 「从文件导入」这一次添加了收听,或文件里的都已在 ListenBrainz 上。换上假 ListenBrainz 时不记。
    func noteImport(_ state: ListenImportRowState) {
        guard ListenBrainzLastfmHistoryHint.countsAsImported(state), ListenBrainzStatsService.shared.debugServer == nil,
              !UserDefaults.standard.bool(forKey: ListenBrainzLastfmHistoryHint.importedKey) else { return }
        objectWillChange.send()
        UserDefaults.standard.set(true, forKey: ListenBrainzLastfmHistoryHint.importedKey)
    }

    func setDebugPreview(_ preview: ListenBrainzLastfmHistoryPreview?) {
        debugPreview = preview
    }

    /// 读不读得了 Last.fm(有没有 Pro):同「从 Last.fm 同步」那一行,`debug/lastfm-reads` 可以盖掉。
    static func lastfmReadsBlocked() -> Bool {
        let config = ConfigStore.shared
        let own = config.lastfmScrobbleAPIKey.isEmpty ? config.lastfmAPIKey : config.lastfmScrobbleAPIKey
        return LastfmMirrorStatusWatcher.shared.readBlock(ownKey: own).blocked
    }

    /// 此刻的提示。`ignoringDismissed`:最近记录空着时的入口不看「隐藏过」。
    /// `debug/lastfm-link`、`debug/listenbrainz-link` 当作没连接时也当作没连。
    func hint(ignoringDismissed: Bool = false) -> ListenBrainzLastfmHistoryHint? {
        let config = ConfigStore.shared
        let mirror = LastfmMirrorStatusWatcher.shared
        let lbHidden = ListenBrainzLinkPreviewStore.shared.state?.hidesConnection == true
        return ListenBrainzLastfmHistoryHint.evaluate(
            listenBrainzLinked: !config.listenbrainzToken.isEmpty && !lbHidden,
            lastfmConnected: !config.lastfmScrobbleSessionKey.isEmpty && !mirror.connectionDebugHidden,
            lastfmReadable: !Self.lastfmReadsBlocked(),
            websiteImportsLastfm: ListenBrainzServicesMonitor.shared.services?.contains(ListenBrainzServices.lastfm) == true,
            imported: imported, dismissed: ignoringDismissed ? false : dismissed)
    }

    /// 跳到「规则」段对应那一行并点亮。
    static func reveal(_ hint: ListenBrainzLastfmHistoryHint) {
        _ = SettingsSearchRouter.shared.revealEntry(titleKey: hint.rowTitleKey, sectionValue: "settings")
    }
}

/// ListenBrainz 页「建议」分组里那一行:没 Pro 时「导出…」(下拉列各家导出网站)+「选择文件…」(同「从文件导入」那一颗);
/// 有 Pro 时指「从 Last.fm 同步」(只补最近 30 天)+「选择文件…」(更早的)。「隐藏」之后不再出。见 12 章决策 178。
struct ListenBrainzLastfmHistoryHintRow: View {
    let hint: ListenBrainzLastfmHistoryHint
    @ObservedObject private var importer = ListenImportService.shared

    var body: some View {
        LastfmSuggestionRowLayout(icon: "clock.arrow.circlepath", tint: .blue,
                                  title: L10n.t("Last.fm 上更早的收听不在 ListenBrainz 上"), detail: detail) {
            switch hint {
            case .importFile:
                LastfmExportSiteMenu(title: L10n.t("导出…"))
            case .syncFromLastfm:
                Button(L10n.t("从 Last.fm 同步")) { ListenBrainzLastfmHistoryStore.reveal(.syncFromLastfm) }
            }
            Button(L10n.t("选择文件…")) {
                ListenBrainzLastfmHistoryStore.reveal(.importFile)
                ListenImportService.shared.chooseFile()
            }
            .disabled(importer.busy)
            Button(L10n.t("隐藏")) { ListenBrainzLastfmHistoryStore.shared.dismiss() }
        }
    }

    private var detail: String {
        switch hint {
        case .importFile: return L10n.t("在导出网站导出后导入，不会重复记录")
        case .syncFromLastfm: return L10n.t("从 Last.fm 同步只补最近 30 天，更早的在导出网站导出后导入")
        }
    }
}

/// 「从文件导入」那一行的「打开导出页…」和「建议」里的「导出…」:玻璃动作菜单,顶上一行灰字说明两家都是第三方网站,
/// 每家导出网站一项,下面一行只写这一家的特点;lastfmstats.com 没加载完就能下载、得到的是不完整的文件,说明里提醒等它加载完。
/// ListenBrainz 上收听还很少时多一项 ListenBrainz 网站自己的导入器(`ListenBrainzWebImportStore.offered`),点了开始五步引导。
/// 见 12 章决策 179、180。
struct LastfmExportSiteMenu: View {
    let title: String
    @ObservedObject private var webImport = ListenBrainzWebImportStore.shared

    var body: some View {
        SettingsGlassActionMenu(title: title, help: L10n.t("在导出网站输入 Last.fm 用户名，导出 JSON 或 CSV"),
                                entries: Self.entries(webImport: webImport.offered))
    }

    static func entries(webImport: Bool) -> [SettingsGlassMenuEntry] {
        var out: [SettingsGlassMenuEntry] = [.note(L10n.t("第三方网站，非 Last.fm 官方"))]
        for (index, site) in ListenBrainzLastfmHistoryHint.ExportSite.allCases.enumerated() {
            if index > 0 { out.append(.divider) }
            out.append(.action(site.name) { NSWorkspace.shared.open(site.url) })
            out.append(.note(note(site)))
        }
        if webImport {
            out.append(.divider)
            out.append(.action(L10n.t("ListenBrainz 网站导入…")) { ListenBrainzWebImportStore.shared.start() })
            out.append(.note(L10n.t("无需下载文件，分五步完成")))
        }
        return out
    }

    static func note(_ site: ListenBrainzLastfmHistoryHint.ExportSite) -> String {
        switch site {
        case .ghan: return L10n.t("导出 JSON 或 CSV")
        case .lastfmstats: return L10n.t("加载完成后再下载")
        }
    }
}
