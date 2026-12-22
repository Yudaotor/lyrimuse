import LyrimuseCore

/// 「查过了,没有能同步显示的词」那一档的说法,悬浮歌词、灵动岛、菜单栏面板共用;歌词窗口、网页歌词按 `LyricsWindowEmptyState` 分档。
enum NoLyricsStatusText {
    static func text(hasPlainLyrics: Bool = false, usesTranscript: Bool) -> String {
        if usesTranscript { return L10n.t("暂无文字稿") }
        return hasPlainLyrics ? L10n.t("仅有纯文本，无时间戳") : L10n.t("暂无歌词")
    }
}
