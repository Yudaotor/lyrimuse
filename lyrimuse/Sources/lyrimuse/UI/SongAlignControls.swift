import LyrimuseCore
import SwiftUI

/// 歌词窗口里「听声音对齐」的几处:完整布局「⋯」菜单那一行、迷你窗时间轴胶囊里那颗图标、说明条那一句。
/// 单独成视图订阅 `SongLyricsAligner`,听的过程中不连带整扇窗重估。
enum SongAlignText {
    static var action: String { L10n.t("听声音对齐") }

    /// 说明条那一句;没话说时为 nil。
    @MainActor
    static func caption(_ status: SongLyricsAligner.Status, pack: TranscriptSpeechPack) -> String? {
        switch status {
        case .idle: nil
        case .listening: L10n.t("正在听声音…")
        case .aligned(let ms):
            String(format: ms > 0 ? L10n.t("歌词已提前 %@ 秒") : L10n.t("歌词已延后 %@ 秒"), AppSettings.formattedSeconds(ms: tenths(ms)))
        case .alreadyFine: L10n.t("歌词已对齐，无需调整")
        case .unclear: L10n.t("没听出来，歌词未调整")
        case .silent(denied: true): L10n.t("请允许 Lyrimuse 录制系统音频")
        case .silent(denied: false): L10n.t("未读到播放器的声音")
        case .unsupportedLanguage: L10n.t("暂不支持这首歌的语言")
        case .pack: packText(pack)
        }
    }

    /// 语言包那一句,设置里那一行同用。
    static func packText(_ pack: TranscriptSpeechPack) -> String? {
        switch pack {
        case .unknown, .ready: nil
        case let .missing(language): String(format: L10n.t("需要下载%@语言包"), language)
        case let .failed(language): String(format: L10n.t("%@语言包下载失败"), language)
        case let .downloading(language, fraction):
            String(format: L10n.t("正在下载%@语言包 %@"), language, fraction.formatted(.percent.precision(.fractionLength(0)).locale(L10n.locale)))
        case let .unsupported(language): String(format: L10n.t("系统不支持识别%@"), language)
        }
    }

    /// 报给人看的秒数取到 0.1 秒,再细看不出来。
    private static func tenths(_ ms: Int) -> Int { max(1, Int((Double(abs(ms)) / 100).rounded())) * 100 }
}

/// 系统设置里「录屏与系统录音」那一页,没给授权时从提示里打开。
enum SystemAudioPermission {
    @MainActor
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { ExternalOpener.open(url) }
    }
}

/// 完整布局「⋯」菜单里「歌词时间轴」下面那一行。
struct SongAlignMenuRow: View {
    let onStart: () -> Void
    @ObservedObject private var aligner = SongLyricsAligner.shared
    @State private var hovered = false

    var body: some View {
        if SongLyricsAligner.isSupported {
            let listening = aligner.status == .listening
            Button {
                aligner.toggle()
                if !listening { onStart() }
            } label: {
                HStack(spacing: 6) {
                    Text(listening ? L10n.t("停止听声音") : SongAlignText.action)
                        .font(.system(size: 14))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: listening ? "stop.fill" : "waveform")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.primary.opacity(hovered ? 0.12 : 0)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!listening && !aligner.canRequest)
            .opacity(listening || aligner.canRequest ? 1 : 0.55)
            .onHover { hovered = $0 }
        }
    }
}

/// 迷你窗时间轴胶囊里「＋」后面那颗。听着时换成停止方块。
struct SongAlignMiniIcon: View {
    let color: Color
    @ObservedObject private var aligner = SongLyricsAligner.shared

    var body: some View {
        let listening = aligner.status == .listening
        Image(systemName: listening ? "stop.fill" : "waveform")
            .font(.system(size: listening ? 8 : 10, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
            .opacity(listening || aligner.canRequest ? 1 : 0.4)
            .help(listening ? L10n.t("停止听声音") : SongAlignText.action)
            .accessibilityLabel(listening ? L10n.t("停止听声音") : SongAlignText.action)
    }
}

/// 说明条那一句的图标和行尾按钮。
struct SongAlignCaptionIcon: View {
    let status: SongLyricsAligner.Status

    var body: some View {
        switch status {
        case .listening: ProgressView().controlSize(.small)
        case .aligned, .alreadyFine: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .pack: Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
        default: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
        }
    }
}

struct SongAlignCaptionButton: View {
    @ObservedObject var aligner: SongLyricsAligner

    var body: some View {
        switch aligner.status {
        case .listening: button(L10n.t("停止")) { aligner.cancel() }
        case .aligned: button(L10n.t("撤销")) { aligner.undo() }.keyboardShortcut("z", modifiers: .command)
        case .silent(denied: true): button(L10n.t("打开系统设置")) { SystemAudioPermission.openSettings() }
        case .pack:
            switch aligner.pack {
            case .missing: button(L10n.t("下载")) { aligner.downloadPack() }
            case .failed: button(L10n.t("重试")) { aligner.downloadPack() }
            default: EmptyView()
            }
        default: EmptyView()
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).controlSize(.small).settingsGlassButtons().fixedSize()
    }
}
