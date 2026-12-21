import LyrimuseCore

/// 歌词管理编辑日文歌的读音时,那一列编辑罗马字还是振假名。
enum LyricsManagerReadingColumn: CaseIterable, Hashable {
    case romaji
    case kana

    var title: String {
        switch self {
        case .romaji: return L10n.t("罗马字")
        case .kana: return L10n.t("假名")
        }
    }
}
