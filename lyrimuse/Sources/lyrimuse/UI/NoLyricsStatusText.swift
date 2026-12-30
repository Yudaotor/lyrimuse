import LyrimuseCore

/// 「查过了,没有能同步显示的词」那一档的说法,悬浮歌词、灵动岛、菜单栏面板共用;歌词窗口、网页歌词按 `LyricsWindowEmptyState` 分档。
enum NoLyricsStatusText {
    static func text(hasPlainLyrics: Bool = false, usesTranscript: Bool, aligning: Bool = false) -> String {
        if usesTranscript { return transcript(aligning: aligning) }
        return hasPlainLyrics ? L10n.t("仅有纯文本，无时间戳") : L10n.t("暂无歌词")
    }

    /// 只认文字稿的节目此刻没有词:听着声音对时的那一阵另说。
    static func transcript(aligning: Bool) -> String { aligning ? L10n.t("文字稿对时中…") : L10n.t("暂无文字稿") }
}
