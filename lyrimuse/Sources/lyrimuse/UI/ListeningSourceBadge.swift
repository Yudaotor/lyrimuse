import LyrimuseCore
import SwiftUI

/// 共用展示面(停播页收听总览、播放记录卡头、菜单栏「今日收听」)数字旁的来源小图标:Last.fm / ListenBrainz 品牌图,
/// 悬停和旁白「来自 X」。两个账号都连着时才挂(只连一个时没有歧义)。见 12 章决策 126。
struct ListeningSourceBadge: View {
    let service: ListeningService
    var size: CGFloat = 12

    var body: some View {
        accountIconBadge(service == .lastfm ? .lastfm : .listenBrainz, size: size, cornerRadius: size / 4)
            .help(Self.label(service))
            .accessibilityElement()
            .accessibilityLabel(Self.label(service))
    }

    static func label(_ service: ListeningService) -> String {
        switch service {
        case .lastfm: return L10n.t("来自 Last.fm")
        case .listenBrainz: return L10n.t("来自 ListenBrainz")
        }
    }
}
