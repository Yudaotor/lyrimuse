import SwiftUI
import LyrimuseCore

/// 设置页拖「控件大小」「歌名大小」滑杆时还没写进设置的那个值。拖动中只给设置页的歌词窗口预览看(`LyricsWindowPreviewStage`
/// 经环境值 `lyricsWindowControlScaleOverride` / `lyricsWindowTitleScaleOverride` 传进去),松手才写设置:写设置会连带重排
/// 真窗口、整个设置页和网页歌词,逐格写拖起来卡(07 章决策 198)。nil = 没在拖,照设置画。
@MainActor
final class LyricsWindowControlScaleDraft: ObservableObject {
    static let shared = LyricsWindowControlScaleDraft()
    /// 「控件大小」的草稿。
    @Published var percent: Double?
    /// 「歌名大小」的草稿。
    @Published var titlePercent: Double?
}

private struct LyricsWindowControlScaleOverrideKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    /// 歌词窗口完整尺寸「控件大小」的临时倍数,只有设置页预览会设;nil 时按设置走。
    var lyricsWindowControlScaleOverride: CGFloat? {
        get { self[LyricsWindowControlScaleOverrideKey.self] }
        set { self[LyricsWindowControlScaleOverrideKey.self] = newValue }
    }
}

private struct LyricsWindowTitleScaleOverrideKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    /// 歌词窗口完整尺寸「歌名大小」的临时倍数,只有设置页预览会设;nil 时按设置走。
    var lyricsWindowTitleScaleOverride: CGFloat? {
        get { self[LyricsWindowTitleScaleOverrideKey.self] }
        set { self[LyricsWindowTitleScaleOverrideKey.self] = newValue }
    }
}

/// 「控件大小」那根滑杆和右边的读数。
struct LyricsWindowControlScaleSlider: View {
    var body: some View {
        LyricsWindowDraftPercentSlider(setting: \.lyricsWindowControlScalePercent, draftPercent: \.percent,
                                       range: LyricsWindowControlScale.percentRange, step: LyricsWindowControlScale.percentStep)
    }
}

/// 「歌名大小」那根滑杆和右边的读数。
struct LyricsWindowTitleScaleSlider: View {
    var body: some View {
        LyricsWindowDraftPercentSlider(setting: \.lyricsWindowTitleScalePercent, draftPercent: \.titlePercent,
                                       range: LyricsWindowTitleScale.percentRange, step: LyricsWindowTitleScale.percentStep)
    }
}

/// 一根百分比滑杆和右边的读数,值存在 `setting`、拖动中的草稿存在 `draftPercent`。单独成一个视图:拖动中的草稿值
/// 只让滑杆这一行和预览重算,别挂进整个设置页(那个视图观察着 AppSettings,一动就是整页重算)。
/// 拖动中只写草稿;松手、键盘或 VoiceOver 增减时直接写设置。
private struct LyricsWindowDraftPercentSlider: View {
    let setting: ReferenceWritableKeyPath<AppSettings, Double>
    let draftPercent: ReferenceWritableKeyPath<LyricsWindowControlScaleDraft, Double?>
    let range: ClosedRange<Double>
    let step: Double
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var draft = LyricsWindowControlScaleDraft.shared
    @State private var dragging = false

    private var shown: Double { draft[keyPath: draftPercent] ?? settings[keyPath: setting] }

    var body: some View {
        HStack(spacing: 8) {
            SteppedSlider(value: Binding(
                get: { shown },
                set: { v in
                    if dragging {
                        if draft[keyPath: draftPercent] != v { draft[keyPath: draftPercent] = v }
                    } else {
                        commit(v)
                    }
                }
            ), in: range, step: step,
               onEditingChanged: { began in
                dragging = began
                guard !began else { return }
                if let v = draft[keyPath: draftPercent] { commit(v) }
                draft[keyPath: draftPercent] = nil
            })
                .frame(width: 130)
            StableReadout(text: "\(Int(shown.rounded()))%",
                          widest: StableReadout.percent(range.upperBound), font: nil, minWidth: 38)
                .foregroundStyle(.secondary)
        }
        // 拖到一半这一行没了(翻页、关窗口):草稿交给设置,别让预览一直停在没写进去的值上。
        .onDisappear {
            if let v = draft[keyPath: draftPercent] { commit(v) }
            draft[keyPath: draftPercent] = nil
        }
    }

    /// 相等守卫:同一个值不再广播。
    private func commit(_ v: Double) {
        guard v != settings[keyPath: setting] else { return }
        settings[keyPath: setting] = v
    }
}
