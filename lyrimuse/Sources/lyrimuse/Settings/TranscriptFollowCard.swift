import LyrimuseCore
import SwiftUI

/// 「歌词 › 时间与断句」里的「跟随声音」那张卡:播客、歌曲各一个开关,开着时按需多一行语言包状态或授权提示。macOS 26 起才有。
@MainActor
struct TranscriptFollowCard: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var podcast = PodcastTranscriptAligner.shared
    @ObservedObject private var song = SongLyricsAligner.shared
    @ObservedObject private var heard = LyricsAutoAlignStore.shared

    /// 打开设置,翻到「播客文字稿」那一行、滚过去点亮。
    static func reveal() {
        SettingsSearchRouter.shared.revealEntry(titleKey: SettingsSearchCatalog.transcriptFollowTitleKey)
        AppActions.shared.openSettings?()
    }

    var body: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("跟随声音"), subtitle: L10n.t("仅在本机识别，不保存声音"))
            SettingsRow(icon: "mic", title: L10n.t("播客文字稿"),
                        subtitle: L10n.t("Spotify 单集插入广告时，听声音校准文字稿")) {
                SettingsSwitch(isOn: $settings.podcastTranscriptFollowsAudio)
            }
            if settings.podcastTranscriptFollowsAudio { packRow(podcast.pack) { podcast.downloadPack() } }
            CardDivider()
            SettingsRow(icon: "music.note", title: L10n.t("歌曲歌词"),
                        subtitle: L10n.t("歌词与歌曲时长不符，或播放 MV、电台时，听声音校准歌词")) {
                SettingsSwitch(isOn: $settings.lyricsAutoAlign)
            }
            if settings.lyricsAutoAlign { packRow(song.pack) { song.downloadPack() } }
            if heard.alignedCount > 0 {
                CardDivider()
                SettingsRow(icon: "waveform", title: String(format: L10n.plural("已校准 %d 首歌", count: heard.alignedCount), heard.alignedCount)) {
                    button(L10n.t("清除")) { song.clearAll() }
                }
            }
            if (settings.podcastTranscriptFollowsAudio && podcast.likelyDenied) || (settings.lyricsAutoAlign && song.likelyDenied) { deniedRow }
        }
    }

    @ViewBuilder
    private func packRow(_ pack: TranscriptSpeechPack, download: @escaping () -> Void) -> some View {
        if let text = SongAlignText.packText(pack) {
            CardDivider()
            switch pack {
            case .missing: SettingsRow(icon: "arrow.down.circle", title: text) { button(L10n.t("下载"), action: download) }
            case .failed: SettingsRow(icon: "exclamationmark.triangle", title: text) { button(L10n.t("重试"), action: download) }
            case .downloading: SettingsRow(icon: "arrow.down.circle", title: text) { EmptyView() }
            default: SettingsRow(icon: "exclamationmark.triangle", title: text) { EmptyView() }
            }
        }
    }

    private var deniedRow: some View {
        Group {
            CardDivider()
            SettingsRow(icon: "exclamationmark.triangle", title: L10n.t("未读到声音，请在系统设置中允许 Lyrimuse 录制系统音频")) {
                button(L10n.t("打开系统设置")) { SystemAudioPermission.openSettings() }
            }
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .controlSize(.small)
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
    }
}
