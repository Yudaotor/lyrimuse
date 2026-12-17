import LyrimuseCore
import SwiftUI

/// 共用展示面(停播页收听总览、播放记录卡头、菜单栏「今日收听」)数字旁的来源小图标:Last.fm / ListenBrainz 品牌图,
/// 悬停和旁白「来自 X」。两个账号都连着时才挂(只连一个时没有歧义)。见 12 章决策 126。
/// `picksSource` 为真时左键也弹「统计来源」菜单(同卡片右键那份);菜单栏「今日收听」格子不开,点格子本身去设置页。
struct ListeningSourceBadge: View {
    let service: ListeningService
    var size: CGFloat = 12
    var picksSource = false

    var body: some View {
        if picksSource {
            icon.settingsIconMenu(size: size, label: Self.label(service)) { ListeningSourceMenu() }
        } else {
            icon
                .help(Self.label(service))
                .accessibilityElement()
                .accessibilityLabel(Self.label(service))
        }
    }

    private var icon: some View {
        accountIconBadge(service == .lastfm ? .lastfm : .listenBrainz, size: size, cornerRadius: size / 4)
    }

    static func label(_ service: ListeningService) -> String {
        switch service {
        case .lastfm: return L10n.t("来自 Last.fm")
        case .listenBrainz: return L10n.t("来自 ListenBrainz")
        }
    }
}

/// 共用卡片(停播页收听总览、两处播放记录卡头、窄窗停播页的收听统计、「你的常听」)的右键菜单,卡上来源小图标左键弹的也是它:「统计来源」三档,
/// 跟 ListenBrainz 页「规则」段那一行写同一个偏好(`np:listeningStatsSource`)。只在两个账号都连着时挂(调用处判),
/// 只连一个时切了也没有区别。菜单栏「今日收听」格子不挂:面板格子的右键是长按快捷设置那套手势。见 12 章决策 128。
struct ListeningSourceMenu: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Picker(L10n.t("统计来源"), selection: Binding(get: { settings.listeningStatsSource }, set: { Self.select($0) })) {
            ForEach(ListeningStatsSourcePreference.allCases, id: \.self) { p in
                Text(ListenBrainzStatsSection.sourceLabel(p)).tag(p)
            }
        }
    }

    /// 菜单选了一档:写偏好,`ListeningStatsHub` 跟着重选。
    static func select(_ preference: ListeningStatsSourcePreference) {
        AppSettings.shared.listeningStatsSource = preference
    }
}
