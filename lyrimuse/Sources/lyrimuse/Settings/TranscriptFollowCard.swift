import LyrimuseCore
import SwiftUI

/// 「歌词 › 时间与断句」里的播客文字稿那张卡:「跟随声音」开关,开着时按需多一行语言包状态或授权提示。macOS 26 起才有。
@MainActor
struct TranscriptFollowCard: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var aligner = PodcastTranscriptAligner.shared

    /// 打开设置,翻到「跟随声音」那一行、滚过去点亮。
    static func reveal() {
        SettingsSearchRouter.shared.revealEntry(titleKey: SettingsSearchCatalog.transcriptFollowTitleKey)
        AppActions.shared.openSettings?()
    }

    var body: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("播客文字稿"), subtitle: L10n.t("仅在本机识别，不保存声音"))
            SettingsRow(icon: "waveform.badge.mic", title: L10n.t("跟随声音"),
                        subtitle: L10n.t("Spotify 单集插入广告时，听声音校准文字稿")) {
                Toggle("", isOn: $settings.podcastTranscriptFollowsAudio)
            }
            if settings.podcastTranscriptFollowsAudio {
                packRow
                if aligner.likelyDenied { deniedRow }
            }
        }
    }

    @ViewBuilder
    private var packRow: some View {
        switch aligner.pack {
        case .unknown, .ready:
            EmptyView()
        case let .missing(language):
            row(String(format: L10n.t("需要下载%@语言包"), language), icon: "arrow.down.circle", button: L10n.t("下载"))
        case let .failed(language):
            row(String(format: L10n.t("%@语言包下载失败"), language), icon: "exclamationmark.triangle", button: L10n.t("重试"))
        case let .downloading(language, fraction):
            row(String(format: L10n.t("正在下载%@语言包 %@"), language, fraction.formatted(.percent.precision(.fractionLength(0)).locale(L10n.locale))),
                icon: "arrow.down.circle", button: nil)
        case let .unsupported(language):
            row(String(format: L10n.t("系统不支持识别%@"), language), icon: "exclamationmark.triangle", button: nil)
        }
    }

    @ViewBuilder
    private func row(_ text: String, icon: String, button: String?) -> some View {
        CardDivider()
        SettingsRow(icon: icon, title: text) {
            if let button {
                Button(button) { aligner.downloadPack() }
                    .controlSize(.small)
                    .settingsGlassButtons()
                    .buttonBorderShape(.capsule)
            }
        }
    }

    @ViewBuilder
    private var deniedRow: some View {
        CardDivider()
        SettingsRow(icon: "exclamationmark.triangle", title: L10n.t("未读到声音，请在系统设置中允许 Lyrimuse 录制系统音频")) {
            Button(L10n.t("打开系统设置")) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    ExternalOpener.open(url)
                }
            }
            .controlSize(.small)
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
        }
    }
}
