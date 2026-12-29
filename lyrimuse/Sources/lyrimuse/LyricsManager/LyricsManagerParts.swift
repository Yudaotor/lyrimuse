import AppKit
import Combine
import LyrimuseCore
import SwiftUI

// 「歌词管理」窗口的界面零件:侧栏的行、胶囊、正在播放、自动匹配进度卡、拖宽度的柄,详情页的封面氛围、预览、逐句编辑。
// 状态都在 LyricsManagerView,这里只按传进来的值画,动作回调出去。

/// 右边预览 / 编辑显示哪几行。
enum LyricsManagerDisplayMode: String, CaseIterable, Identifiable {
    case original
    case translation
    case romanization

    /// 歌词管理详情页和搜索候选歌词的预览共用这一个偏好键,存的是 rawValue。
    static let defaultsKey = "np:lyricsPreviewDisplayMode"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: return L10n.t("原文")
        case .translation: return L10n.t("原文 + 译文")
        case .romanization: return L10n.t("原文 + 读音")
        }
    }

    /// 三选一放不下完整档名时的短写法,悬停显示 `title`。
    var compactTitle: String {
        switch self {
        case .original: return L10n.t("原文")
        case .translation: return L10n.t("+ 译文")
        case .romanization: return L10n.t("+ 读音")
        }
    }
}

/// 右边是预览,还是在编辑(逐句格子 / 整段文本)。
enum LyricsManagerEditMode: Equatable {
    case preview
    case lines
    case text
}

/// 歌词那几样特征(逐字、译文、读音、人工修正、已校准、来源已选定、没词的原因)在标签和小标记上的颜色。歌词管理的列表行、
/// 详情页标签和搜索候选歌词面板都读这一份,不在调用点各写各的(见 11 章决策 79);来源的颜色是 sourceColor。
enum LyricsFeatureTint {
    static let wordTiming = Color.blue
    static let translation = Color.green
    static let machineTranslation = Color.purple
    static let romanization = Color.purple
    static let manual = Color.orange
    static let sourceChoice = Color.indigo
    static let manualPick = Color.indigo
    static let pinned = Color.teal
    static let plainTextOnly = Color.orange
    static let noLyrics = Color.red
    static let lowConfidence = Color.orange
}

/// 「当前使用」那份是用户手动选定的时挂的标签:搜索候选歌词面板和歌词管理详情页共用文字、图标和悬停说明。
extension ManualPickLock.Mark {
    var badgeText: String? {
        switch self {
        case .none: return nil
        case .picked: return L10n.t("手动选定")
        case .pickedLocked: return L10n.t("手动选定 · 已锁定")
        }
    }

    var badgeIcon: String { self == .pickedLocked ? "lock.fill" : "hand.point.up.left.fill" }

    var badgeHelp: String {
        self == .pickedLocked ? L10n.t("自动匹配不会更改这份歌词") : L10n.t("之后的自动搜索或评分变化仍可能替换这份歌词")
    }
}

/// 正在放的那一句(歌词原始时间轴上的起点和它的逐字时间)、播没播、暂停在哪,给预览的「跟随播放」和当前句逐字染色用。
/// 只转发变了的那一下:`PlaybackCoordinator` 播放中每秒发布二十次,整扇窗口订阅它会把列表一起拖进去重算
/// (见 LyricsManagerNowPlayingObserver 头注)。
@MainActor
final class LyricsManagerPlaybackLine: ObservableObject {
    struct Current: Equatable {
        let timeMs: Int
        let text: String?
        /// 这一句的逐字时间,整行歌词为 nil。
        let words: [SyncedLyricWord]?
    }

    @Published private(set) var current: Current?
    @Published private(set) var isPlaying = false
    /// 暂停时的时间基准(冻结位置 + 歌词偏移),播放中 nil。
    @Published private(set) var pausedMs: Int?
    private var subs: [AnyCancellable] = []
    /// 播放侧最新的那一句;`tracksCurrent` 关着时只记在这里、不发布。
    private var latest: Current?
    /// 要不要转发播放侧的当前句。按候选自己的时间轴找当前句时(`.ownTimeline`)用不上,换句也就不用带着整张预览重算一遍。
    var tracksCurrent = true {
        didSet {
            guard tracksCurrent != oldValue else { return }
            let shown = tracksCurrent ? latest : nil
            if current != shown { current = shown }
        }
    }

    init() {
        let p = PlaybackCoordinator.shared
        subs.append(Publishers.CombineLatest(p.$currentLineIndex, p.$allLines)
            .map { index, lines -> Current? in
                guard let index, lines.indices.contains(index) else { return nil }
                let line = lines[index]
                return Current(timeMs: line.timeMs, text: line.line.plainText, words: line.line.words)
            }
            .removeDuplicates()
            .sink { [weak self] value in
                guard let self else { return }
                latest = value
                if tracksCurrent { current = value }
            })
        subs.append(p.$isPlayingNow
            .removeDuplicates()
            .sink { [weak self] in self?.isPlaying = $0 })
        subs.append(Publishers.CombineLatest3(p.$isPlayingNow, p.$pausedPositionMs, p.$currentLyricsOffsetMs)
            .map { playing, paused, offset -> Int? in
                guard !playing, let paused else { return nil }
                return paused &+ offset
            }
            .removeDuplicates()
            .sink { [weak self] in self?.pausedMs = $0 })
    }
}

/// 预览里「正在唱的是哪一句」怎么找。
enum LyricsPreviewHighlight: Equatable {
    /// 按正在放的那一句的字找(歌词管理:预览的就是在用的这份),对得上时逐字染色。
    case playingLine
    /// 按播放位置在这份行自己的时间里找,逐字染色用行上挂的这份歌词自己的逐字段(`LyricsPreviewRow.karaoke`),没有就
    /// 整行高亮(搜索候选:候选多半不是在用的那份,要看它的时间轴此刻落在哪一句)。`embeddedOffsetMs` 是这份歌词自带的 `[offset:]`,`isCurrent` 是不是在用的那一份,偏移的算法见
    /// LyricsPreviewText.candidateOffsetMs。
    case ownTimeline(embeddedOffsetMs: Int, isCurrent: Bool)

    /// 这一刻播放位置要叠的偏移:`.playingLine` 是播放侧的总偏移,`.ownTimeline` 按 candidateOffsetMs 换算。
    @MainActor
    var offsetMs: Int {
        let p = PlaybackCoordinator.shared
        switch self {
        case .playingLine:
            return p.currentLyricsOffsetMs
        case let .ownTimeline(embeddedOffsetMs, isCurrent):
            return LyricsPreviewText.candidateOffsetMs(
                currentTotalMs: p.currentLyricsOffsetMs, currentTrackMs: LocalPlaybackSource.shared.lyricsBoundOffsetMs,
                currentEmbeddedMs: LocalPlaybackSource.shared.clockSnapshot.lrcOffsetMs,
                candidateEmbeddedMs: embeddedOffsetMs, isCurrent: isCurrent)
        }
    }

    /// 点时间跳转时交的总偏移:在用的那份交 nil,由播放侧按目标位置换算(听声音对出来的偏移前后段可能不一样)。
    @MainActor
    var seekOffsetMs: Int? {
        if case .ownTimeline(_, isCurrent: false) = self { offsetMs } else { nil }
    }
}

/// `.ownTimeline` 那种当前句:每 0.1 秒按播放位置(锚点外推,暂停时取冻结位置)加偏移在行的时间里找一次,行号变了才发布,
/// 预览列表不跟着每一拍重算。
@MainActor
final class LyricsPreviewPositionLine: ObservableObject {
    @Published private(set) var index: Int?
    private var times: [Int?] = []
    private var highlight: LyricsPreviewHighlight = .playingLine
    private var ticker: AnyCancellable?
    private var playingWatch: AnyCancellable?

    /// 换了行、换了找法、这首开始 / 不再是正在放的那首、窗口看不看得见变了时调(active 由调用方按「正在放这首、窗口看得见」给);
    /// 不在跟时停表、清掉行号。跟着的时候只在播放器在放时走表:暂停时位置不动,不用每 0.1 秒算一遍。
    func update(times: [Int?], highlight: LyricsPreviewHighlight, active: Bool) {
        self.times = times
        self.highlight = highlight
        guard active, case .ownTimeline = highlight else {
            ticker = nil
            playingWatch = nil
            if index != nil { index = nil }
            return
        }
        recompute()
        if playingWatch == nil {
            playingWatch = PlaybackCoordinator.shared.$isPlayingNow.removeDuplicates()
                .sink { [weak self] playing in self?.setTicking(playing) }
        }
    }

    private func setTicking(_ playing: Bool) {
        guard playing else {
            ticker = nil
            // 暂停的这一下 anchor / pausedPositionMs 可能还没换好(@Published 在赋值之前发):推到下一拍再对一次。
            DispatchQueue.main.async { [weak self] in self?.recompute() }
            return
        }
        recompute()
        if ticker == nil {
            ticker = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()
                .sink { [weak self] _ in self?.recompute() }
        }
    }

    private func recompute() {
        let p = PlaybackCoordinator.shared
        var next: Int?
        if let position = p.anchor?.extrapolatedPositionMs() ?? p.pausedPositionMs {
            next = LyricsPreviewText.currentRow(times: times, lineTimeMs: position + highlight.offsetMs)
        }
        if next != index { index = next }
    }
}

/// 「跟随播放」开关:开着时当前句保持在视野里,手动滚一下就暂停(见 LyricsManagerPreviewList)。
struct LyricsManagerFollowButton: View {
    @Binding var follow: Bool
    /// 文案在本视图里取,输入只有 follow:不订阅界面语言的话,切换语言后父视图重算时 SwiftUI 跳过这里,文字停在旧语言。
    @ObservedObject private var languageSettings = AppLanguageObserver.shared

    var body: some View {
        Button {
            follow.toggle()
        } label: {
            Label(L10n.t("跟随播放"), systemImage: "dot.radiowaves.left.and.right")
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(Capsule().fill(follow ? Color.accentColor.opacity(0.12) : Color.clear))
                .contentShape(Capsule())
        }
        .lyricsManagerChipButton()
        .foregroundStyle(follow ? Color.accentColor : Color.secondary)
        .help(L10n.t("高亮当前句并保持在可见范围内；手动滚动时暂停，再次点按可恢复"))
        .fixedSize()
    }
}

/// 封面方块。没有封面地址、或者图还没取到时画一块灰底音符。
struct LyricsManagerCover: View {
    let url: URL?
    var image: NSImage?
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                CachedImage(url: url) { placeholder }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        LinearGradient(colors: [Color(white: 0.62), Color(white: 0.46)], startPoint: .top, endPoint: .bottom)
            .overlay(
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.4, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
            )
    }
}

/// 详情页头部铺的那层模糊封面:往下渐隐,歌词区保持干净底色。浅色、深色都铺,深色下浓一点。
struct LyricsManagerAmbience: View {
    static let height: CGFloat = 340

    let url: URL?
    /// 有就用这张(正在放的那首,播放器给的封面),不去取 url。
    var image: NSImage?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                CachedImage(url: url) { Color.clear }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .blur(radius: 70)
        .saturation(1.3)
        .opacity(colorScheme == .dark ? 0.6 : 0.5)
        .mask(
            LinearGradient(stops: [.init(color: .black, location: 0),
                                   .init(color: .black.opacity(0.55), location: 0.55),
                                   .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        )
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 侧栏和「筛选」里的胶囊(状态、歌词类型):标题 + 数,选中时实心强调色。数是中性灰(见 11 章决策 67)。
struct LyricsManagerChip: View {
    let title: String
    var count: Int?
    let selected: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
            if let count {
                Text(count.formatted())
                    .monospacedDigit()
                    .foregroundStyle(selected ? Color.white.opacity(0.85) : Color.secondary)
            }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(selected ? Color.white : Color.primary)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        // 没选中的底是玻璃,由调用点挂在按钮外面(`lyricsManagerChipButton`):挂在这里的话悬停淡底会被玻璃盖住。
        .background(Capsule().fill(selected ? Color.accentColor : Color.clear))
        .contentShape(Capsule())
        .fixedSize()
    }
}

extension View {
    /// 歌词管理里那些胶囊按钮(状态、歌词类型、来源 / 歌手 / 专辑)的外层:玻璃胶囊 + 悬停 / 按下 / 弹层开着三态。
    /// `selected` 的那颗底下已经是强调色,不画淡底。
    func lyricsManagerChipButton(selected: Bool = false, isOpen: Bool = false) -> some View {
        buttonStyle(SettingsGlassHoverButtonStyle(isOpen: isOpen, showsFill: !selected))
            .settingsCardBackground(cornerRadius: .greatestFiniteMagnitude)
    }
}

/// 「筛选」里「来源」「歌手」「专辑」那种点开是一张单选表的胶囊:玻璃胶囊 + ▾,选了某一项时强调色字、浅底,写出选的是什么。
struct LyricsManagerMenuChip: View {
    let title: String
    let active: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(title).lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(active ? Color.accentColor : Color.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(active ? Color.accentColor.opacity(0.14) : Color.clear))
        .contentShape(Capsule())
        .frame(maxWidth: 200)
        .fixedSize()
    }
}

/// 生效中的一样筛选:强调色浅底,同「筛选」里选着东西的胶囊。整颗是一个按钮,点哪里都是去掉它。
struct LyricsManagerFilterChip: View {
    let title: String
    let onRemove: () -> Void

    var body: some View {
        Button(action: onRemove) {
            HStack(spacing: 5) {
                Text(title).lineLimit(1)
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.accentColor.opacity(0.14)))
            .contentShape(Capsule())
            .frame(maxWidth: 240)
            .fixedSize()
        }
        .lyricsManagerChipButton()
        .help(title)
        .accessibilityLabel(String(format: L10n.t("移除筛选条件：%@"), title))
    }
}

/// 「来源」「歌手」「专辑」那张单选表,每项右边是首数(全库口径,同状态胶囊)。项多的(歌手、专辑)顶上带搜索框。nil = 全部。
struct LyricsManagerOptionList: View {
    struct Option: Identifiable, Hashable {
        let id: String
        let title: String
        let count: Int
    }

    let allTitle: String
    let allCount: Int
    let options: [Option]
    let selectedID: String?
    let searchable: Bool
    let onSelect: (String?) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if searchable {
                TextField(L10n.t("搜索"), text: $query)
                    .namedForAccessibility(L10n.t("搜索"))
                    .settingsGlassTextField()
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if LyricsManagerSearch.query(query).isEmpty {
                        row(id: nil, title: allTitle, count: allCount)
                    }
                    ForEach(filtered) { row(id: $0.id, title: $0.title, count: $0.count) }
                }
            }
            .frame(height: min(CGFloat(filtered.count + 1) * 26, 320))
        }
        .padding(10)
        .frame(width: 260)
    }

    private var filtered: [Option] {
        let q = LyricsManagerSearch.query(query).lowercased()
        guard !q.isEmpty else { return options }
        return options.filter { $0.title.lowercased().contains(q) }
    }

    private func row(id: String?, title: String, count: Int) -> some View {
        Button {
            onSelect(id)
            dismiss()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .opacity(selectedID == id ? 1 : 0)
                Text(title).lineLimit(1)
                Spacer(minLength: 4)
                if count > 0 {
                    Text(count.formatted())
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 6)
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.glassListRow)
    }
}

/// 列表的一行:封面 + 歌名 / 歌手 · 专辑;右边是来源(或没词的原因)和几颗小标记。来源名用全局那份 sourceColor,没词的原因和
/// 小标记的颜色读 LyricsFeatureTint(见 11 章决策 79)。行上不放悬停按钮,操作在右键菜单和详情页右上角:按钮会盖住来源和
/// 小标记(见 11 章决策 66)。
struct LyricsManagerSongRow: View {
    let summary: EnrichCacheStore.Summary
    let albumDisplayName: String
    /// 列表此刻在搜的关键词,命中的字黄底高亮;没在搜为空。
    let query: String
    let isNowPlaying: Bool
    let isPinned: Bool
    /// 这一行选中、列表有键盘焦点:系统铺一层实心强调色,彩色的字、小标记和搜索高亮都换成跟着白字走的样子。
    /// 由窗口那边判断后传进来(`LyricsManagerWindowFramePersistence.listHasKeyFocus`),这种列表里 backgroundProminence 不跟着变。
    let isEmphasized: Bool
    /// 正在放的那首传播放器给的封面,有就直接画,不等缓存里的封面地址(见 11 章决策 78)。
    var artwork: NSImage? = nil
    /// 歌词引擎常驻进程一直不在:占位行说「歌词引擎未运行」,不说「搜索歌词中…」(15 章决策 115)。
    var engineNotRunning = false
    /// 按专辑分组时这一组组头写的歌手;没分组是 nil。
    var groupArtist: String? = nil

    private var emphasized: Bool { isEmphasized }

    var body: some View {
        HStack(spacing: 11) {
            LyricsManagerCover(url: summary.coverURL, image: artwork, size: 40, radius: 7)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if isNowPlaying {
                        Image(systemName: "waveform")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(emphasized ? Color.primary : Color.accentColor)
                            .accessibilityLabel(L10n.t("正在播放"))
                    }
                    Text(highlighted(summary.shownTitle))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if summary.isDurationVariant {
                        Text(L10n.t("另一时长"))
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.secondary.opacity(0.5), lineWidth: 0.5))
                            .fixedSize()
                            .help(L10n.t("同名但时长不同，作为另一录音单独保存歌词"))
                    }
                }
                Text(highlighted(subtitle))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(summary.artist.isEmpty && !summary.inferredArtist.isEmpty ? L10n.t("播放器未提供歌手，按歌名和时长推断") : "")
            }
            Spacer(minLength: 8)
            trailing
        }
        // 行高(封面 40 + 上下各 4)改了要连 LyricsManagerSongTable.rowHeight 一起改。
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        guard let groupArtist else { return Self.artistAndAlbum(summary, album: albumDisplayName) }
        return LyricsManagerAlbumGrouping.rowSubtitle(
            shownArtist: Self.shownArtist(summary), rowArtist: summary.displayArtist, headerArtist: groupArtist,
            duration: summary.durationSecs > 0 ? LyricsCandidateDuration.clock(summary.durationSecs) : "",
            key: { toSimplified($0).lowercased() })
    }

    private static func shownArtist(_ summary: EnrichCacheStore.Summary) -> String {
        summary.shownArtist.isEmpty ? L10n.t("未知歌手") : summary.shownArtist
    }

    /// 歌手 · 专辑;播放器没报歌手时用引擎认出来的(悬停说明是推断的),还没认出来写「未知歌手」,不留一行空白。
    static func artistAndAlbum(_ summary: EnrichCacheStore.Summary, album: String) -> String {
        album.isEmpty ? shownArtist(summary) : "\(shownArtist(summary)) · \(album)"
    }

    private var trailing: some View {
        VStack(alignment: .trailing, spacing: 3) {
            LyricsManagerSongStatus(summary: summary, emphasized: emphasized, engineNotRunning: engineNotRunning)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
            badges
        }
    }

    /// 人工修正 / 来源已选定 / 已校准 / 逐字或整行 / 译文 / 读音,有才画。颜色读 LyricsFeatureTint(见 11 章决策 79)。
    @ViewBuilder
    private var badges: some View {
        if !summary.isSearching {
            HStack(spacing: 5) {
                if summary.isManualOriginal {
                    badge("pencil.circle.fill", tint: LyricsFeatureTint.manual, help: L10n.t("已人工修正"))
                } else if summary.isManual {
                    badge("pencil.circle", tint: LyricsFeatureTint.manual, help: L10n.t("沿用同曲条目的人工修正"))
                }
                if !summary.sourceChoice.isEmpty {
                    badge("pin.circle.fill", tint: LyricsFeatureTint.sourceChoice,
                          help: String(format: L10n.t("来源已选定：%@"), sourceDisplayName(summary.sourceChoice)))
                }
                if isPinned {
                    badge("timer", tint: LyricsFeatureTint.pinned, help: L10n.t("已校准"))
                }
                if summary.hasLyrics {
                    badge(summary.hasWordTiming ? "text.word.spacing" : "text.alignleft",
                          tint: summary.hasWordTiming ? LyricsFeatureTint.wordTiming : .secondary,
                          help: summary.hasWordTiming ? L10n.t("逐字时间轴") : L10n.t("整行时间轴"))
                }
                if summary.hasTranslation {
                    let machine = summary.lyricsTrSource == LyricsTranslationSource.machineSentinel
                    badge("character.book.closed",
                          tint: machine ? LyricsFeatureTint.machineTranslation : LyricsFeatureTint.translation,
                          help: machine ? L10n.t("译文（机器翻译）") : L10n.t("译文（歌词源自带）"))
                }
                // 列表只知道存没存读音,不知道这首的语言开没开(要读正文),说成「已缓存读音」,同设置 › 歌词 › 歌词库那一栏。
                if summary.hasRomanization {
                    badge("textformat.abc", tint: LyricsFeatureTint.romanization, help: L10n.t("已缓存读音"), latin: true)
                }
            }
            .font(.system(size: 9.5))
        }
    }

    /// 选中且列表有键盘焦点时行底是实心强调色,彩色的标记换成跟着白字走,不然看不清(见 11 章决策 67)。
    private func badge(_ symbol: String, tint: Color, help: String, latin: Bool = false) -> some View {
        Image(systemName: symbol)
            // textformat.abc 会跟着界面语言变成「甲乙丙」,读音要钉成拉丁字母那一版,同 LatinIconLabel。
            .environment(\.locale, latin ? Locale(identifier: "en") : .current)
            .foregroundStyle(emphasized ? Color.primary.opacity(0.8) : tint)
            .help(help)
            .accessibilityLabel(help)
    }

    private func highlighted(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        guard !query.isEmpty else { return out }
        for range in LyricsManagerSearch.matchRanges(of: query, in: text) {
            guard let r = Range(range, in: out) else { continue }
            out[r].backgroundColor = emphasized ? Color.white.opacity(0.3) : Color.yellow.opacity(0.45)
        }
        return out
    }
}

/// 按专辑分组时的组头,画成分节标题:专辑名、歌手、首数排一行,次要色,底下一条分隔线。不带封面:组里每首歌的封面就是
/// 这张专辑的,组头再画一张就跟歌曲行长得一样了(见 11 章决策 74)。
struct LyricsManagerAlbumHeader: View {
    let album: String
    let artist: String
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(album)
                    .font(.system(size: 12, weight: .bold))
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(artist)
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(String(format: L10n.plural("%@ 首歌", count: count), count.formatted()))
                    .font(.system(size: 11))
                    .monospacedDigit()
            }
            .foregroundStyle(.secondary)
            Divider()
        }
    }
}

/// 列表行、多选清单右边那一位。有词:来源。没词(或标了纯音乐):五档原因,没词的原因见 `Summary.missReason`。
struct LyricsManagerSongStatus: View {
    let summary: EnrichCacheStore.Summary
    /// 见 LyricsManagerSongRow.isEmphasized。
    var emphasized = false
    var engineNotRunning = false

    var body: some View {
        if summary.isSearching {
            Text(engineNotRunning ? L10n.t("歌词引擎未运行") : L10n.t("搜索歌词中…")).foregroundStyle(.secondary)
        } else if !summary.hasLyrics || summary.isInstrumental {
            if summary.isInstrumental {
                Text(L10n.t("纯音乐")).foregroundStyle(.secondary)
            } else if summary.hasPlainTextFallback {
                Text(L10n.t("仅纯文本")).foregroundStyle(emphasized ? Color.primary : LyricsFeatureTint.plainTextOnly)
            } else if summary.missReason == .noReply {
                Text(L10n.t("无源应答")).foregroundStyle(.secondary)
                    .help(L10n.t("最近一次解析时无任何歌词源应答，可能是当时网络不可用，并不代表这首歌曲无歌词。稍后将自动重试，也可立即重新自动匹配"))
            } else if summary.missReason == .listed {
                Text(L10n.t("已收录、无歌词")).foregroundStyle(.secondary)
            } else {
                Text(L10n.t("无歌词")).foregroundStyle(emphasized ? Color.primary : LyricsFeatureTint.noLyrics)
            }
        } else {
            HStack(spacing: 4) {
                Text(sourceDisplayName(summary.lyricsSource))
                    .foregroundStyle(emphasized ? Color.primary : sourceColor(summary.lyricsSource))
                if sourceIsCustom(summary.lyricsSource) { LyricPluginCustomBadge() }
            }
            .help(sourceHelpText(summary.lyricsSource))
        }
    }
}

/// 侧栏上面那一条「正在播放」:整行是一个按钮,点哪里都跳到列表里这一首;右边的「定位」只当提示,指针移上去底色加深一点
/// (见 11 章决策 82)。
struct LyricsManagerNowPlayingRow: View {
    let artwork: NSImage?
    let coverURL: URL?
    let title: String
    let artist: String
    let onLocate: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: onLocate) {
            HStack(spacing: 10) {
                LyricsManagerCover(url: coverURL, image: artwork, size: 34, radius: 6)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Image(systemName: "waveform").font(.system(size: 9, weight: .bold))
                        Text(L10n.t("正在播放")).font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(Color.accentColor)
                    Text(artist.isEmpty ? title : "\(title) · \(artist)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                HStack(spacing: 4) {
                    Text(L10n.t("定位"))
                    Image(systemName: "arrow.down.forward.circle")
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.accentColor)
            }
            .padding(8)
            .background(shape.fill(Color.accentColor.opacity(hovered ? 0.14 : 0.08)))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(L10n.t("跳转到列表中正在播放的歌曲；若被搜索或筛选隐藏，会先清除"))
    }
}

/// 侧栏底部的自动匹配进度卡:点了之后、引擎接手之前转圈;跑着时是进度、找到几首和「停止」,点卡片看详情
/// (跟设置页「歌词库」那两行同一份 `FillSweepProgressDetail`);刚跑完的一小会儿说一句结果。
struct LyricsManagerSweepCard: View {
    enum Phase {
        case preparing(full: Bool)
        case running(LyricsFillSweep.Info)
        case finished(LyricsFillSweep.Info)
    }

    let phase: Phase
    let listingMissing: Bool
    let fallbackSecondsPerTrack: Double
    let onStop: () -> Void
    @State private var showDetail = false
    @State private var hoveringCard = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        HStack(spacing: 10) {
            leading
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 6)
            if case let .running(status) = phase {
                Button(status.isFullScan ? L10n.t("停止重新匹配") : L10n.t("停止"), action: onStop)
                    .controlSize(.small)
                    .fixedSize()
                    .settingsGlassButtons()
                    .buttonBorderShape(.capsule)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        // 不透明:列表的行滚到卡片底下,留一点透明字就会透上来。
        .background(shape.fill(Color(nsColor: .textBackgroundColor)))
        // 正在匹配时整张卡点了出详情:悬停压一层淡色,淡底只能叠在上面。
        .overlay(shape.fill(Color.primary.opacity(isRunning && hoveringCard ? 0.05 : 0)).allowsHitTesting(false))
        .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .contentShape(shape)
        .onHover { hoveringCard = $0 }
        .animation(.easeOut(duration: 0.12), value: hoveringCard)
        .onTapGesture {
            if case .running = phase { showDetail.toggle() }
        }
        .popover(isPresented: $showDetail, arrowEdge: .trailing) {
            if case let .running(status) = phase {
                FillSweepProgressDetail(status: status, fallbackSecondsPerTrack: fallbackSecondsPerTrack)
            }
        }
        .onChange(of: isRunning) { _, running in if !running { showDetail = false } }
        .help(isRunning ? L10n.t("查看进度详情") : "")
    }

    private var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    @ViewBuilder
    private var leading: some View {
        switch phase {
        case .preparing:
            ProgressView().controlSize(.small)
        case let .running(status):
            ProgressView(value: Double(status.done), total: Double(max(status.total, 1)))
                .progressViewStyle(.circular)
                .controlSize(.small)
        case let .finished(status):
            if Self.isPaused(status) {
                Image(systemName: "pause.circle.fill").foregroundStyle(.secondary)
            } else {
                Image(systemName: status.isOffline ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(status.isOffline ? Color.orange : Color.green)
            }
        }
    }

    /// 刚停下的是自动那一轮。手动那一轮收尾时自动的可能还停着,那时照旧说手动这一轮的结果。
    private static func isPaused(_ status: LyricsFillSweep.Info) -> Bool {
        status.isPausedLowPower && !status.manual
    }

    private var title: String {
        switch phase {
        case let .preparing(full):
            return full ? L10n.t("重新匹配整个歌词库") : L10n.t("正在准备自动匹配…")
        case let .running(status):
            return String(format: status.isFullScan ? L10n.t("扫描中 %1$@/%2$@") : L10n.t("自动匹配中 %1$@/%2$@"),
                          status.done.formatted(), status.total.formatted())
        case let .finished(status):
            if Self.isPaused(status) { return FillSweepProgressText.pausedLowPower }
            return String(format: L10n.t("自动匹配完成，找到 %@ 首"), status.filled.formatted())
        }
    }

    private var subtitle: String? {
        switch phase {
        case .preparing:
            return nil
        case let .running(status):
            if status.isOffline { return L10n.t("网络不可用，稍后重试…") }
            if status.isFullScan { return String(format: L10n.t("已更新 %@ 首"), status.filled.formatted()) }
            return String(format: listingMissing ? L10n.t("已找到 %@ 首，找到后会自动移出此列表") : L10n.t("已找到 %@ 首"),
                          status.filled.formatted())
        case let .finished(status):
            if Self.isPaused(status) { return String(format: L10n.t("已找到 %@ 首"), status.filled.formatted()) }
            if status.isOffline { return L10n.t("因网络不可用已停止") }
            if status.cancelled == true { return L10n.t("已手动停止") }
            return nil
        }
    }
}

/// 侧栏右边缘的拖柄:指针移到边缘附近才露出来;拖动改宽度,双击回到默认宽度。
struct LyricsManagerSidebarHandle: View {
    let onDrag: (CGFloat) -> Void
    let onDragEnd: () -> Void
    let onDoubleClick: () -> Void
    @State private var hovering = false
    @State private var dragging = false
    @State private var pushedCursor = false
    @State private var dragStartScreenX: CGFloat?

    var body: some View {
        Capsule()
            .fill(Color.primary.opacity(dragging ? 0.42 : 0.28))
            .frame(width: 4, height: 44)
            .opacity(hovering || dragging ? 1 : 0)
            .frame(width: 12)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { inside in
                hovering = inside
                if inside, !pushedCursor { NSCursor.resizeLeftRight.push(); pushedCursor = true }
                if !inside, !dragging, pushedCursor { NSCursor.pop(); pushedCursor = false }
            }
            .onDisappear { if pushedCursor { NSCursor.pop(); pushedCursor = false } }
            // 位移按屏幕坐标算:拖柄跟着宽度移动,窗口也可能随最小宽度变大、居中左移,
            // 按拖柄或窗口的坐标算都会把位移算多或算少。
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        dragging = true
                        let screenX = NSEvent.mouseLocation.x
                        if dragStartScreenX == nil {
                            dragStartScreenX = screenX - (value.location.x - value.startLocation.x)
                        }
                        onDrag(screenX - (dragStartScreenX ?? screenX))
                    }
                    .onEnded { _ in
                        dragging = false
                        dragStartScreenX = nil
                        onDragEnd()
                        if !hovering, pushedCursor { NSCursor.pop(); pushedCursor = false }
                    }
            )
            .onTapGesture(count: 2, perform: onDoubleClick)
            .animation(.easeOut(duration: 0.15), value: hovering || dragging)
            .accessibilityHidden(true)
    }
}

/// 详情页头部下面那行概况里的一项。
struct LyricsManagerFact: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text(text).lineLimit(1)
        }
        .font(.system(size: 12.5))
        .foregroundStyle(.secondary)
        .fixedSize()
    }
}

/// 详情页头部那排小标签。铺在封面氛围上,底下垫一层浅底,颜色深浅不随封面漂。颜色由调用方传:来源用 sourceColor,特征标签用
/// LyricsFeatureTint,没传的是中性灰(见 11 章决策 79)。
struct LyricsManagerTag: View {
    let icon: String
    let text: String
    var tint: Color = .secondary
    var latinIcon = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .environment(\.locale, latinIcon ? Locale(identifier: "en") : .current)
                .font(.system(size: 9.5, weight: .semibold))
                .accessibilityHidden(true)
            Text(text).lineLimit(1)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(Color(nsColor: .textBackgroundColor).opacity(0.78)))
        .overlay(Capsule().strokeBorder(tint.opacity(0.35), lineWidth: 0.5))
        .fixedSize()
    }
}

/// 「原文 / 原文 + 译文 / 原文 + 读音」三选一。这首没有的那一档灰掉,悬停一会儿或点一下弹出为什么
/// (`UnavailableModeNote`)。
struct LyricsManagerModePicker: View {
    @Binding var mode: LyricsManagerDisplayMode
    /// 这首实际按哪一档显示:选的那一档这首没有时是「原文」。高亮跟它走,选择本身(mode)不改,换到有的歌又回来。
    let shown: LyricsManagerDisplayMode
    let isAvailable: (LyricsManagerDisplayMode) -> Bool
    /// 点不了的那一档,悬停时说为什么。
    let unavailableHelp: (LyricsManagerDisplayMode) -> String
    /// 档名在本视图里取:同 `LyricsManagerFollowButton`,订阅界面语言才会跟着切换。
    @ObservedObject private var languageSettings = AppLanguageObserver.shared

    /// 给的宽度放不下完整档名时换成短写法(`compactTitle`,悬停显示全称),见 11 章决策 184。父布局要按可用宽度问它:
    /// 放进 `SettingsFlowRow` 或 HStack 都行,外面别再套 `.fixedSize()`。
    var body: some View {
        ViewThatFits(in: .horizontal) {
            segments(compact: false)
            segments(compact: true)
        }
    }

    private func segments(compact: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(LyricsManagerDisplayMode.allCases) { option in
                let enabled = isAvailable(option)
                // 没有的那一档不挂 .disabled:禁用的控件收不到悬停和点击,说明就弹不出来。点了不切档。
                Button {
                    if enabled { mode = option }
                } label: {
                    Text(compact ? option.compactTitle : option.title)
                        .padding(.horizontal, compact ? 8 : 12)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(shown == option ? Color.accentColor : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(SettingsGlassHoverButtonStyle(showsFill: shown != option))
                .foregroundStyle(shown == option ? Color.white : enabled ? Color.primary : Color.secondary.opacity(0.55))
                .modifier(FullTitleHelp(title: compact && enabled ? option.title : nil))
                .accessibilityLabel(option.title)
                .modifier(UnavailableModeNote(text: enabled ? nil : unavailableHelp(option)))
            }
        }
        .font(.system(size: 12, weight: .medium))
        .lineLimit(1)
        .padding(3)
        .settingsCardBackground(cornerRadius: 16)
        .fixedSize()
    }
}

/// 短档名悬停时显示全称;title 为 nil 时什么都不挂。
private struct FullTitleHelp: ViewModifier {
    let title: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let title {
            content.help(title)
        } else {
            content
        }
    }
}

/// 点不了的那一档的说明:悬停 0.5 秒弹出、移开就收,点一下也弹、点别处才收。时序同 `QuickHelpLabel`;不用 `.help()`,
/// 系统 tooltip 要悬停约两秒才出、点击没反应。text 为 nil(这一档可用)时不弹。
private struct UnavailableModeNote: ViewModifier {
    let text: String?

    /// 气泡要给定宽:弹出层按内容的理想宽度排,只给最大宽度的话长句被压成一行、尾巴截掉。一行放得下就按一行的宽度,
    /// 放不下固定 260 换行。
    static func bubbleWidth(_ text: String) -> CGFloat {
        let font = NSFont.preferredFont(forTextStyle: .callout)
        let oneLine = (text as NSString).size(withAttributes: [.font: font]).width
        return min(260, ceil(oneLine) + 2)
    }
    @State private var isPresented = false
    @State private var pinnedByClick = false
    @State private var hoverTask: Task<Void, Never>?
    /// `debug/hover-note` 点到了这条说明:不看指针,气泡一直挂着。
    @State private var debugForced = false

    private func matchesDebugQuery(_ query: String) -> Bool {
        !query.isEmpty && (text?.contains(query) ?? false)
    }

    func body(content: Content) -> some View {
        content
            .onAppear { debugForced = matchesDebugQuery(DebugDeepLinks.hoverNoteQuery) }
            .onReceive(NotificationCenter.default.publisher(for: DebugDeepLinks.hoverNoteNotification)) { note in
                debugForced = matchesDebugQuery(note.object as? String ?? "")
            }
            .onHover { inside in
                guard text != nil else { return }
                hoverTask?.cancel()
                hoverTask = Task {
                    try? await Task.sleep(for: inside ? .milliseconds(500) : .milliseconds(150))
                    guard !Task.isCancelled else { return }
                    if inside {
                        isPresented = true
                    } else if !pinnedByClick {
                        isPresented = false
                    }
                }
            }
            .simultaneousGesture(TapGesture().onEnded {
                guard text != nil else { return }
                hoverTask?.cancel()
                pinnedByClick = true
                isPresented = true
            })
            .popover(isPresented: Binding(get: { (isPresented || debugForced) && text != nil },
                                          set: { isPresented = $0; if !$0 { debugForced = false } }),
                     arrowEdge: .bottom) {
                // 弹层继承挂它的那排三选一的 lineLimit(1),不放开就只剩一行加省略号(11 章决策 183)。
                Text(text ?? "")
                    .font(.callout)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: Self.bubbleWidth(text ?? ""), alignment: .leading)
                    .padding(10)
            }
            .onChange(of: isPresented) { _, shown in
                if !shown { pinnedByClick = false }
            }
            .onDisappear { hoverTask?.cancel() }
    }
}

/// 单曲时间轴偏移:− / + 按设置里的步长调,中间的数字能直接输入秒数、回车生效,不为 0 时多一颗「重置」。
/// 值是借同一首歌另一种写法的时(borrowedFrom 是那条的名字),数字后面挂一个链接图标说明。
struct LyricsManagerOffsetControl: View {
    @Binding var text: String
    let isNonZero: Bool
    var borrowedFrom: String?
    let stepText: String
    let onStep: (Int) -> Void
    let onSubmit: () -> Void
    let onReset: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "timer").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(L10n.t("时间轴")).foregroundStyle(.secondary)
            Button { onStep(-1) } label: {
                Image(systemName: "minus").frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .iconButtonName(String(format: L10n.t("延后 %@ 秒显示"), stepText))
            TextField("0.0", text: $text)
                .accessibilityLabel(L10n.t("时间轴"))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .monospacedDigit()
                .frame(width: 44)
                .onSubmit(onSubmit)
            Text(L10n.t("秒")).foregroundStyle(.secondary)
            if let borrowedFrom {
                Image(systemName: "link")
                    .foregroundStyle(.secondary)
                    .help(String(format: L10n.t("沿用同曲条目「%@」的时间轴校准，在此调整后将保存到当前条目"), borrowedFrom))
                    .accessibilityLabel(String(format: L10n.t("沿用同曲条目「%@」的时间轴校准，在此调整后将保存到当前条目"), borrowedFrom))
            }
            Button { onStep(1) } label: {
                Image(systemName: "plus").frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .iconButtonName(String(format: L10n.t("提前 %@ 秒显示"), stepText))
            if isNonZero {
                Button(L10n.t("重置"), action: onReset)
                    .foregroundStyle(Color.accentColor)
            }
        }
        .buttonStyle(.glassIcon())
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .settingsCardBackground(cornerRadius: 16)
        .help(L10n.t("正值提前显示，负值延后显示"))
        .fixedSize()
    }
}

/// 多选时右边那叠封面。
struct LyricsManagerStackedCovers: View {
    let urls: [URL?]

    var body: some View {
        ZStack {
            ForEach(Array(urls.prefix(4).enumerated()), id: \.offset) { index, url in
                LyricsManagerCover(url: url, size: 96, radius: 12)
                    .rotationEffect(.degrees(Double(index - 1) * 6))
                    .offset(x: CGFloat(index) * 16 - 24)
                    .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
            }
        }
        .frame(width: 170, height: 120)
    }
}

/// 预览换句时的过渡。当前句的颜色、逐字染色那一层的退场用 `line`;跟着当前句滚动用 `scroll`(跟歌词窗口滚动同一条曲线,
/// `LyricsWindowView.lineTransition`)。各行字重一样,当前句只换颜色:字重一变宽度就变,英文行会重新折行、整行高度跳一下,
/// 那就没法平滑过渡。
enum LyricsManagerPreviewMotion {
    static let line: Animation = .smooth(duration: 0.35)
    /// 逐字染色那一层:进场直接出现,退场淡出。别给进场也加淡入:当前句在第一个字开唱那一刻才切过来,第一个字常常只唱
    /// 0.2～0.4 秒,整段都在淡入里,看着像跳过了第一个字(11 章决策 143)。唱完那句退场时已经染满,淡回正文色不碍事。
    /// 暂停时两处调用都换成 `.identity`:逐帧时钟停着,退场快照里的兜底判据不再求值,过渡一停住那层就留成实色(11 章决策 202)。
    static let karaokeLayer: AnyTransition = .asymmetric(insertion: .identity, removal: .opacity)
}

/// 预览:左边时间、右边正文(开着译文 / 读音时下面再一行)。这首正在放时当前句亮起,有逐字时间的逐字染色;开着
/// 「跟随播放」就滚到视野里,手动滚一下就暂停跟随;指针停在时间上出现 ▶,点一下从这一句开始播放。
/// 搜索候选歌词的预览也用它(`highlight: .ownTimeline`,当前句按候选自己的时间轴找)。
struct LyricsManagerPreviewList: View {
    let rows: [LyricsPreviewRow]
    let mode: LyricsManagerDisplayMode
    let isNowPlaying: Bool
    /// 宿主窗口看不看得见(歌词管理窗口、歌词窗口弹出的搜索小窗各自往下传):看不见时当前句不跟表。
    @Environment(\.previewHostVisible) private var hostVisible
    @Binding var follow: Bool
    let canSeek: Bool
    /// 参数是这一行的时间(歌词时间轴上的,没减偏移)。
    let onSeek: (Int) -> Void
    var highlight: LyricsPreviewHighlight = .playingLine
    /// 没有一行带时间(纯文本)时不留时间列。
    var showsTimeColumn = true
    /// 行的左右留白(滚动条仍贴着边)。
    var horizontalInset: CGFloat = 0
    /// 跟 `rows` 一一对应的对照栏(搜索候选歌词跟当前使用并排时);nil = 单栏。
    var compare: [LyricsCompareCell]? = nil
    /// 对照栏那份(当前使用)每一句的时间,按它自己的顺序;对照栏的当前句按它自己的时间轴找(`LyricsCompareCell.currentIndices`)。
    var compareTimes: [Int?] = []
    /// 对照栏那份自带的 `[offset:]`。
    var compareEmbeddedOffsetMs = 0
    /// 预览的是哪一首:变了就当新开一份,回到开头(在跟随就落到当前句),这一下不带换句的过渡。nil = 调用方换内容时自己用 `.id` 重建。
    var resetKey: String? = nil
    @StateObject private var playback = LyricsManagerPlaybackLine()
    @StateObject private var position = LyricsPreviewPositionLine()
    /// 对照栏的当前句。它就是在用的那份,偏移按在用的算(`isCurrent: true`)。
    @StateObject private var comparePosition = LyricsPreviewPositionLine()
    /// 这份预览自己的逐帧时钟,挂在所在窗口上、窗口看不见时停表(`FrameClockHost(pausesWhenOccluded:)`)。不挂的话
    /// 逐字染色用环境里的默认时钟,它跟着主屏走,窗口被挡住、最小化了照样每秒刷新。
    @State private var frameClock = FrameClock()
    /// 交给滚动容器的那次「滚到哪」(见 `LyricsPreviewScrollView`);`serial` 每发一次加一。
    @State private var scrollRequest: LyricsPreviewScrollRequest?
    /// 这份预览在 `debug/state` 的 `previews` 里那一条的键。
    @State private var debugID = UUID().uuidString
    @State private var contentVersion = LyricsPreviewContentVersion()
    @State private var seekBox = LyricsPreviewSeekBox()
    @State private var karaokeLease = LyricsPreviewKaraokeLease()
    @State private var rowBox = LyricsPreviewRowBox()
    private static let topFadeHeight: CGFloat = 24

    var body: some View {
        let current = currentIndex
        let version = contentVersion.value(rows: rows, compare: compare)
        let rowsID = LyricsPreviewRowsID(version: version, mode: mode, showsTimeColumn: showsTimeColumn,
                                         resetKey: resetKey, rowCount: rows.count)
        LyricsPreviewScrollView(scrollRequest: scrollRequest, topFadeHeight: Self.topFadeHeight,
                                onUserScroll: { if isNowPlaying, follow { follow = false } },
                                rowsID: rowsID, rowPlan: rowPlan(rowsID), rowBox: rowBox,
                                content: LyricsManagerPreviewRows(
                                    rows: rows, compare: compare,
                                    version: version,
                                    mode: mode, isNowPlaying: isNowPlaying, highlight: highlight,
                                    showsTimeColumn: showsTimeColumn, canSeek: canSeek,
                                    horizontalInset: horizontalInset, topInset: Self.topFadeHeight, resetKey: resetKey,
                                    language: AppLanguageObserver.shared.appLanguage,
                                    playback: playback, position: position, comparePosition: comparePosition,
                                    seek: seekBox.with(onSeek), frameClock: frameClock, karaokeLease: karaokeLease))
            // 系统「键盘导航」开着时,行里可选的文字会把 Tab 卡在第一句:整块不进 Tab 顺序,点选拷贝照旧(11 章决策 222)。
            .focusable(false)
            .background(FrameClockHost(clock: frameClock, pausesWhenOccluded: true).frame(width: 0, height: 0))
            .onChange(of: current) { _, _ in
                scrollToCurrent(animated: true)
                reportDebugState()
            }
            .onChange(of: follow) { _, _ in
                scrollToCurrent(animated: true)
                reportDebugState()
            }
            // 行或行高变了也重新对一次位:换歌时新歌的行在预览出现之后才算好;切原文 / 译文 / 读音、开关对照时每一行的高度都变。
            // 当前句的值可能没变,上面那条不会触发,列表就停在按旧行滚到的地方。
            .onChange(of: resetKey) { _, _ in
                updatePosition()
                if follow, isNowPlaying, !rows.isEmpty {
                    scrollToCurrent(animated: false)
                } else {
                    scrollRequest = LyricsPreviewScrollRequest(row: 0, anchor: .top, animated: false,
                                                               serial: (scrollRequest?.serial ?? 0) + 1)
                }
            }
            .onChange(of: rowsID) { _, _ in
                updatePosition()
                scrollToCurrent(animated: false)
            }
            .onChange(of: highlight) { _, _ in updatePosition() }
            .onChange(of: compareTimes) { _, _ in updatePosition() }
            .onChange(of: isNowPlaying) { _, _ in updatePosition() }
            .onChange(of: hostVisible) { _, _ in
                updatePosition()
                reportDebugState()
            }
            .onAppear {
                updatePosition()
                scrollToCurrent(animated: false)
                reportDebugState()
            }
            .onDisappear { LyricsPreviewDebugState.remove(debugID) }
    }

    private static var isIntel: Bool {
        #if arch(x86_64)
        return true
        #else
        return false
        #endif
    }

    /// 几百行以上的内容(播客、听书的转录)只建视口附近的行;普通歌曲给 nil,整份常驻(Intel 机器从 80 行起就只建附近的)。
    /// 见 11 章决策 204。
    private func rowPlan(_ id: LyricsPreviewRowsID) -> LyricsPreviewRowPlan? {
        guard rows.count >= LyricsLayerRowWindow.previewPartialRows(isIntel: Self.isIntel) else { return nil }
        let rows = rows, compare = compare, mode = mode, showsTimeColumn = showsTimeColumn
        return LyricsPreviewRowPlan(
            id: id,
            spacing: LyricsManagerPreviewRows.rowSpacing, horizontalInset: horizontalInset, topInset: Self.topFadeHeight,
            bottomInset: LyricsManagerPreviewRows.bottomInset,
            estimates: { width in
                LyricsPreviewRowEstimate.heights(rows: rows, compare: compare, mode: mode, showsTimeColumn: showsTimeColumn,
                                                 width: width)
            })
    }

    /// `currentRow`、`scrollRow` 是视图最近一次刷新时的值,`positionRow`、`builtRows`(此刻建着几行)是读 `debug/state` 那一刻的。
    private func reportDebugState() {
        guard DebugDeepLinks.isEnabled else { return }
        let values: [String: Any] = [
            "rows": rows.count, "nowPlaying": isNowPlaying, "hostVisible": hostVisible, "follow": follow,
            "currentRow": currentIndex.map { $0 as Any } ?? NSNull(),
            "scrollRow": scrollRequest.map { ($0.anchor == .top ? -1 : $0.row) as Any } ?? NSNull(),
            "at": Date().timeIntervalSince1970,
        ]
        let position = position, rowBox = rowBox, count = rows.count
        LyricsPreviewDebugState.report(debugID) {
            values.merging(["positionRow": position.index.map { $0 as Any } ?? NSNull(),
                            "builtRows": rowBox.stack?.built.count ?? count]) { $1 }
        }
    }

    private func updatePosition() {
        playback.tracksCurrent = highlight == .playingLine
        position.update(times: rows.map(\.timeMs), highlight: highlight, active: isNowPlaying && hostVisible)
        comparePosition.update(times: compareTimes,
                               highlight: .ownTimeline(embeddedOffsetMs: compareEmbeddedOffsetMs, isCurrent: true),
                               active: isNowPlaying && hostVisible && compare != nil)
    }

    /// 跟随时把当前句滚到中间。还没唱到第一句(前奏,或刚换歌、播放位置还没对上)时回到顶上:当前句变成「没有」时
    /// 不滚的话,列表会停在上一刻滚到的地方。
    private func scrollToCurrent(animated: Bool) {
        guard follow, isNowPlaying, !rows.isEmpty else { return }
        let current = currentIndex
        scrollRequest = LyricsPreviewScrollRequest(row: current ?? 0, anchor: current == nil ? .top : .center,
                                                   animated: animated, serial: (scrollRequest?.serial ?? 0) + 1)
    }

    private var currentIndex: Int? {
        Self.currentIndex(rows: rows, isNowPlaying: isNowPlaying, highlight: highlight, playback: playback,
                          position: position)
    }

    /// 当前句是第几行:按字找、找不到按时间(见 LyricsPreviewText.currentRow)。
    static func currentIndex(rows: [LyricsPreviewRow], isNowPlaying: Bool, highlight: LyricsPreviewHighlight,
                             playback: LyricsManagerPlaybackLine, position: LyricsPreviewPositionLine) -> Int? {
        guard isNowPlaying else { return nil }
        guard highlight == .playingLine else {
            return position.index.flatMap { rows.indices.contains($0) ? $0 : nil }
        }
        guard let current = playback.current else { return nil }
        return LyricsPreviewText.currentRow(times: rows.map(\.timeMs), texts: rows.map(\.text),
                                            lineTimeMs: current.timeMs, lineText: current.text)
    }

    /// 当前句的逐字段:这首正在放、当前句有逐字时间、跟预览这一行的字对得上时才有(见 11 章决策 71)。按候选自己的时间轴
    /// 找行时取这一行挂的、这份歌词自己的逐字段(决策 101)。
    static func karaokeSegments(rows: [LyricsPreviewRow], at index: Int?, highlight: LyricsPreviewHighlight,
                                playback: LyricsManagerPlaybackLine) -> [LyricsKaraokeSegment]? {
        guard let index, rows.indices.contains(index) else { return nil }
        guard highlight == .playingLine else { return rows[index].karaoke }
        guard let words = playback.current?.words, !words.isEmpty else { return nil }
        return LyricsPreviewText.karaokeSegments(text: rows[index].text, words: words)
    }
}

/// 预览的全部行,装在滚动容器的托管视图里;滚动容器按 `==` 判要不要换掉它(`LyricsPreviewScrollView`)。
/// 行和对照格不逐行比,只比 `version`(列表在它们变了时加一)。当前句、播放 / 暂停跟着三个播放对象在这里重算:换句时只有新旧
/// 当前句那两行的输入变了,别的行按 `.equatable()` 跳过、连位置上报都不重跑。各行的输入只给到用得着的那一行(逐字段、暂停
/// 时刻只给当前句,对照栏的播放状态只给对照栏当前句所在那一行),别把会随换句变的值发给每一行。见 11 章决策 196。
struct LyricsManagerPreviewRows: View, Equatable {
    let rows: [LyricsPreviewRow]
    let compare: [LyricsCompareCell]?
    let version: Int
    let mode: LyricsManagerDisplayMode
    let isNowPlaying: Bool
    let highlight: LyricsPreviewHighlight
    let showsTimeColumn: Bool
    let canSeek: Bool
    let horizontalInset: CGFloat
    let topInset: CGFloat
    let resetKey: String?
    /// 界面语言:悬停说明这类文案跟着它重取。
    let language: String
    @ObservedObject var playback: LyricsManagerPlaybackLine
    @ObservedObject var position: LyricsPreviewPositionLine
    @ObservedObject var comparePosition: LyricsPreviewPositionLine
    let seek: LyricsPreviewSeekBox
    let frameClock: FrameClock
    let karaokeLease: LyricsPreviewKaraokeLease

    static let rowSpacing: CGFloat = 13
    static let bottomInset: CGFloat = 60

    static func == (a: Self, b: Self) -> Bool {
        a.version == b.version && a.mode == b.mode && a.isNowPlaying == b.isNowPlaying && a.highlight == b.highlight
            && a.showsTimeColumn == b.showsTimeColumn && a.canSeek == b.canSeek
            && a.horizontalInset == b.horizontalInset && a.topInset == b.topInset && a.resetKey == b.resetKey
            && a.language == b.language && a.playback === b.playback && a.position === b.position
            && a.comparePosition === b.comparePosition && a.seek === b.seek && a.frameClock === b.frameClock
            && a.karaokeLease === b.karaokeLease
    }

    var body: some View {
        let current = LyricsManagerPreviewList.currentIndex(rows: rows, isNowPlaying: isNowPlaying, highlight: highlight,
                                                            playback: playback, position: position)
        let karaoke = LyricsManagerPreviewList.karaokeSegments(rows: rows, at: current, highlight: highlight,
                                                               playback: playback)
        // 逐字染色的时间基准叠哪份偏移:在用的那份跟播放侧一样,别的候选按它采纳后会生效的算。
        let karaokeOffset: Int? = highlight == .playingLine ? nil : highlight.offsetMs
        let compareIndex = compare == nil ? nil : comparePosition.index
        let _ = karaokeLease.note(main: current, compare: compareIndex)
        LyricsPreviewRowColumn(count: rows.count, spacing: Self.rowSpacing) { index in
            let isCurrent = index == current
            let cell = compare.flatMap { $0.indices.contains(index) ? $0[index] : nil }
            let compareLine = cell?.currentLine(of: compareIndex)
            LyricsManagerPreviewRow(index: index, version: version, language: language, row: rows[index], mode: mode,
                                    isCurrent: isCurrent,
                                    karaoke: isCurrent ? karaoke : nil,
                                    isPlaying: isCurrent && playback.isPlaying,
                                    pausedMs: isCurrent ? playback.pausedMs : nil,
                                    karaokeOffsetMs: isCurrent ? karaokeOffset : nil,
                                    showsTimeColumn: showsTimeColumn,
                                    canSeek: canSeek, seek: seek,
                                    compare: cell,
                                    compareCurrentLine: compareLine,
                                    compareCurrentIndex: compareLine == nil ? nil : compareIndex,
                                    comparePlaying: compareLine != nil && playback.isPlaying,
                                    comparePausedMs: compareLine == nil ? nil : playback.pausedMs,
                                    karaokeLease: karaokeLease)
                .equatable()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, horizontalInset)
        // 顶部留白等于渐隐高度:没滚动时第一行完整不受影响。
        .padding(.top, topInset)
        .padding(.bottom, Self.bottomInset)
        // 滚动容器里是另一个托管视图,不继承外面的环境:逐字染色那一层的时钟在这里挂进去。
        .environment(\.frameClock, frameClock)
        .transaction(value: resetKey) { $0.disablesAnimations = true }
    }
}

/// 行和对照格的版本号:跟上一份不一样(数组 `==`,同一份存储一比就过)才加一。
@MainActor
final class LyricsPreviewContentVersion {
    private var rows: [LyricsPreviewRow] = []
    private var compare: [LyricsCompareCell]?
    private var current = 0

    func value(rows: [LyricsPreviewRow], compare: [LyricsCompareCell]?) -> Int {
        if rows != self.rows || compare != self.compare {
            self.rows = rows
            self.compare = compare
            current += 1
        }
        return current
    }
}

/// 一份预览的逐字染色归属,正文、对照栏(当前使用那份)各一份(`KaraokeLayerLease`)。行容器每次重算当前句时登记,
/// 逐字染色那一层逐帧问这一句还归不归它画:外层的过渡停住时,换走的那几层也不会一直留着实色。见 11 章决策 199。
@MainActor
final class LyricsPreviewKaraokeLease {
    private var main = KaraokeLayerLease()
    private var compare = KaraokeLayerLease()

    func note(main mainKey: Int?, compare compareKey: Int?, now: Date = Date()) {
        main.note(mainKey, now: now.timeIntervalSinceReferenceDate)
        compare.note(compareKey, now: now.timeIntervalSinceReferenceDate)
    }

    func allowsDrawing(_ owner: LyricsKaraokeLayerOwner, at date: Date) -> Bool {
        (owner.compare ? compare : main).allowsDrawing(owner.key, now: date.timeIntervalSinceReferenceDate)
    }
}

/// 逐字染色那一层画的是哪一句:正文第几行,或对照栏那份自己的第几句。
struct LyricsKaraokeLayerOwner {
    let lease: LyricsPreviewKaraokeLease
    var compare = false
    let key: Int
}

/// 点时间跳播交给谁。行里只存这个盒子、不存闭包,行才比得了相等;列表每次刷新换上最新的回调。
@MainActor
final class LyricsPreviewSeekBox {
    private var onSeek: (Int) -> Void = { _ in }

    func with(_ onSeek: @escaping (Int) -> Void) -> LyricsPreviewSeekBox {
        self.onSeek = onSeek
        return self
    }

    /// `ms` 是这一行的时间(歌词时间轴上的,没减偏移)。
    func seek(row: Int, ms: Int) {
        if DebugDeepLinks.isEnabled { LyricsPreviewClickProbe.seekedRow = row }
        onSeek(ms)
    }
}

/// `debug/state` 的 `previews`:每份开着的歌词预览此刻看不看得见、标在第几句、跟没跟随、最近一次滚到第几句(`-1` = 回到顶上)。
/// 只在调试深链开着时记,验证用。
@MainActor
enum LyricsPreviewDebugState {
    private static var entries: [String: () -> [String: Any]] = [:]

    static var snapshot: [[String: Any]] { entries.values.map { $0() } }

    static func report(_ id: String, _ values: @escaping () -> [String: Any]) {
        entries[id] = values
    }

    static func remove(_ id: String) {
        entries[id] = nil
    }
}

/// 对照栏的一格(`LyricsCandidateComparison.Pair` 换成界面要的):右边摆当前使用里跟这一块对上的那几句,只摆在块的
/// 第一行;同一块后面几行 `continuation`,右边留空。
struct LyricsCompareCell: Equatable {
    /// 对照栏当前句(按它自己的顺序是第 `index` 句)摆在这一格右边第几句;不在这一格、或这一格右边留空时 nil。
    func currentLine(of index: Int?) -> Int? {
        guard let index, !continuation else { return nil }
        return currentIndices.firstIndex(of: index).flatMap { currentRows.indices.contains($0) ? $0 : nil }
    }

    let currentRows: [LyricsPreviewRow]
    /// `currentRows` 在当前使用那份里是第几句,跟 `compareTimes` 同一套下标。
    let currentIndices: [Int]
    let kind: LyricsCandidateComparison.Kind
    let continuation: Bool
    let deltaMs: Int?
    let candidateMarks: Set<Int>
    let currentMarks: [Set<Int>]
}

/// 对照的版式:表头和每一行用同一组宽度,栏才对得齐。
enum LyricsCompareLayout {
    static let timeWidth: CGFloat = 84
    static let spacing: CGFloat = 18
    static let deltaWidth: CGFloat = 76
    /// 对照整块最宽这么多、靠左摆:窗口再宽两栏也不再拉开,时间差紧跟在右栏后面,不被推到最右边离它说的那句很远。
    static let maxWidth: CGFloat = 1_040
    /// 对不上的字的颜色。
    static let markColor = Color.orange

    /// 「早 0.52 秒」「晚 1.2 秒」:这条候选比当前使用早 / 晚多少。不到 1 秒写两位小数:门槛是 0.5 秒,一位小数会把
    /// 0.52 写成「0.5」,跟小结里的「超过 0.5 秒」对不上。
    static func deltaText(_ deltaMs: Int) -> String {
        String(format: deltaMs < 0 ? L10n.t("早 %@ 秒") : L10n.t("晚 %@ 秒"), secondsText(deltaMs))
    }

    /// 时间差的秒数(不带正负):不到 1 秒写两位小数,否则一位。小数点按界面语言写(德语「0,45」):同一行里
    /// 译文手写的「0,5 秒」也是按界面语言写的。
    static func secondsText(_ deltaMs: Int) -> String {
        let value = Double(abs(deltaMs)) / 1000
        return String(format: value < 1 ? "%.2f" : "%.1f", locale: L10n.locale, value)
    }

    /// 行首那道竖线的颜色:改了字橙、只有候选有绿、只有当前有红;字全对得上的(含只是分行不同)不画,不跟真差别抢眼。
    /// 同一块的几行都画,看得出这几句是一块。
    static func barColor(_ kind: LyricsCandidateComparison.Kind) -> Color? {
        switch kind {
        case .same, .resegmented: return nil
        case .changed: return Color.orange
        case .onlyCandidate: return Color.green
        case .onlyCurrent: return Color.red
        }
    }

    /// 把对不上的那几个字(按 `Character` 下标)染成 `markColor`,其余用调用方的颜色。
    static func marked(_ text: String, marks: Set<Int>) -> AttributedString {
        let shown = text.isEmpty ? " " : text
        // 段落方向按整行定(`LyricTextDirection.paragraphPrefix`);逐字染色那一层同样加,两层排得一样。
        let prefix = LyricTextDirection.paragraphPrefix(shown)
        // 没有要标的字(歌词管理的预览、当前句)整段一次建好,不逐字拼。
        guard !marks.isEmpty else { return AttributedString(prefix + shown) }
        var out = AttributedString(prefix)
        for (offset, character) in shown.enumerated() {
            var piece = AttributedString(String(character))
            if marks.contains(offset) { piece.foregroundColor = markColor }
            out += piece
        }
        return out
    }
}

/// 对照表头:左「来源 选中的候选」、右「✓ 当前使用 来源」,跟侧栏同一套样子(来源胶囊用来源色,「当前使用」是
/// 实心强调色徽章),一眼对得上侧栏里选中的那行和「当前使用」那块。跟行同一组宽度。
struct LyricsCompareHeader: View {
    let candidateSource: String
    let currentSource: String
    /// 同 `LyricsManagerFollowButton`:文案在本视图里取,订阅界面语言才会跟着切换。
    @ObservedObject private var languageSettings = AppLanguageObserver.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            columns
            Divider()
        }
        .frame(maxWidth: LyricsCompareLayout.maxWidth, alignment: .leading)
    }

    private var columns: some View {
        HStack(spacing: LyricsCompareLayout.spacing) {
            Color.clear.frame(width: LyricsCompareLayout.timeWidth, height: 1)
            HStack(spacing: 6) {
                sourceChip(candidateSource)
                Text(L10n.t("选中的候选"))
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                Label(L10n.t("当前使用"), systemImage: "checkmark.seal.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.accentColor, in: Capsule())
                sourceChip(currentSource)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: LyricsCompareLayout.deltaWidth, height: 1)
        }
        .font(.callout.weight(.medium))
        .lineLimit(1)
    }

    private func sourceChip(_ source: String) -> some View {
        let tint = sourceColor(source)
        return HStack(spacing: 4) {
            Text(sourceDisplayName(source))
            if sourceIsCustom(source) { LyricPluginCustomBadge() }
        }
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.12), in: Capsule())
    }
}

/// 对照栏里当前使用那一句:正文(对不上的字标色),开着译文 / 读音时下面再一行,字号跟左边一样,颜色略淡。
/// 按它自己的时间轴唱到这一句时跟左边一样亮起、有逐字时间就逐字染色(偏移按在用的那份算),不标对不上的字。
private struct LyricsCompareOtherLine: View {
    let row: LyricsPreviewRow
    let mode: LyricsManagerDisplayMode
    let marks: Set<Int>
    var isCurrent = false
    var isPlaying = false
    var pausedMs: Int? = nil
    /// 当前句逐字染色那一层是对照栏那份的第几句(`LyricsKaraokeLayerOwner`);只给当前句。
    var karaokeOwner: LyricsKaraokeLayerOwner? = nil

    var body: some View {
        if mode == .romanization, let groups = row.romanizationGroups, !groups.isEmpty {
            LyricsRubyLine(groups: groups, marks: isCurrent ? [] : marks, weight: .regular,
                           color: isCurrent ? Color.accentColor : Color.primary.opacity(0.78))
                .textSelection(.enabled)
                .animation(LyricsManagerPreviewMotion.line, value: isCurrent)
        } else {
            plain
        }
    }

    @AppStorage("np:perWordReadingPosition") private var readingPositionRaw = PerWordReadingPosition.standard.rawValue

    private var plain: some View {
        let secondaryOnTop = mode == .romanization && PerWordReadingPosition.stored(readingPositionRaw) == .above
        return VStack(alignment: .leading, spacing: 3) {
            if secondaryOnTop, let secondary { secondaryText(secondary) }
            Text(LyricsCompareLayout.marked(row.text, marks: isCurrent ? [] : marks))
                .font(.system(size: 16))
                .foregroundStyle(textColor)
                .fixedSize(horizontal: false, vertical: true)
                .overlay(alignment: .topLeading) {
                    if let segments = shownKaraoke, let karaokeOwner {
                        LyricsManagerKaraokeOverlay(segments: segments, isPlaying: isPlaying, pausedMs: pausedMs,
                                                    owner: karaokeOwner)
                            .transition(isPlaying ? LyricsManagerPreviewMotion.karaokeLayer : .identity)
                    }
                }
                .animation(LyricsManagerPreviewMotion.line, value: isCurrent)
            if !secondaryOnTop, let secondary { secondaryText(secondary) }
        }
        .textSelection(.enabled)
    }

    private func secondaryText(_ secondary: String) -> some View {
        Text(verbatim: LyricTextDirection.paragraphPrefix(secondary) + secondary)
            .font(.system(size: 13))
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var secondary: String? {
        let text: String?
        switch mode {
        case .original: text = nil
        case .translation: text = row.translation
        case .romanization: text = row.romanization
        }
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    private var shownKaraoke: [LyricsKaraokeSegment]? {
        isCurrent && LyricsManagerKaraokeOverlay.isSupported ? row.karaoke : nil
    }

    private var textColor: Color {
        if shownKaraoke != nil { return Color.primary.opacity(0.78) }
        return isCurrent ? Color.accentColor : Color.primary.opacity(0.78)
    }
}

/// 读音标在对应的字旁边:一组字一列,读音在字的上方或下方(「注音位置」),放不下时整组折行(同歌词窗口的逐词标注)。
/// `marks` 是整句里对不上的字(按 `Character` 下标),按组拆开标色。设置页「语言 › 文字」的示例也用它,字号缩小。
struct LyricsRubyLine: View {
    let groups: [LyricsRubyGroup]
    let marks: Set<Int>
    let weight: Font.Weight
    let color: Color
    var textSize: CGFloat = 16
    var readingSize: CGFloat = 12
    /// 同 `AppSettings.perWordReadingPosition` 的键,只订这一个键:预览一屏几十行,不跟着别的设置重算。
    @AppStorage("np:perWordReadingPosition") private var readingPositionRaw = PerWordReadingPosition.standard.rawValue

    var body: some View {
        let above = PerWordReadingPosition.stored(readingPositionRaw) == .above
        WrapLayout(horizontalSpacing: 3, verticalSpacing: 4, rowAlignment: .leading) {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                VStack(alignment: .center, spacing: 1) {
                    if above { reading(cell.group) }
                    Text(LyricsCompareLayout.marked(cell.group.text, marks: cell.marks))
                        .font(.system(size: textSize, weight: weight))
                        .foregroundStyle(color)
                    if !above { reading(cell.group) }
                }
                .fixedSize()
            }
        }
    }

    private func reading(_ group: LyricsRubyGroup) -> some View {
        Text(group.romanization ?? " ")
            .font(.system(size: readingSize))
            .foregroundStyle(.secondary)
    }

    /// 每组带上落在它里面的那几个对不上的字(下标换成组内的)。
    private var cells: [(group: LyricsRubyGroup, marks: Set<Int>)] {
        var start = 0
        return groups.map { group in
            let count = group.text.count
            let inside = Set(marks.filter { $0 >= start && $0 < start + count }.map { $0 - start })
            start += count
            return (group, inside)
        }
    }
}

/// 这一边没有这一句时占位的一道短横。
private struct LyricsCompareMissingLine: View {
    var body: some View {
        Text(verbatim: "—")
            .font(.system(size: 16))
            .foregroundStyle(.tertiary)
    }
}

/// 预览的一行。悬停状态在行自己身上:指针在时间上移动只重画这一行,不带着整张预览重算。
/// 按 `.equatable()` 用:`==` 不比 `row`、`compare` 的内容,行和对照格变了靠 `version` 判;新加的字段要么进 `==`,要么也由
/// `version` 管着,不然改了它这一行不重画。
private struct LyricsManagerPreviewRow: View, Equatable {
    let index: Int
    let version: Int
    let language: String
    let row: LyricsPreviewRow
    let mode: LyricsManagerDisplayMode
    let isCurrent: Bool
    /// 当前句的逐字段;nil = 整行高亮(不是当前句、整行歌词,或者跟播放那边的字对不上)。
    var karaoke: [LyricsKaraokeSegment]? = nil
    var isPlaying = false
    /// 暂停时的时间基准,只交给当前句(见 LyricsManagerKaraokeOverlay.pausedMs)。
    var pausedMs: Int? = nil
    /// 逐字染色叠的偏移,nil = 播放侧的总偏移(见 LyricsManagerKaraokeOverlay.offsetMs)。
    var karaokeOffsetMs: Int? = nil
    var showsTimeColumn = true
    let canSeek: Bool
    /// 同 `AppSettings.perWordReadingPosition` 的键,只订这一个键。
    @AppStorage("np:perWordReadingPosition") private var readingPositionRaw = PerWordReadingPosition.standard.rawValue
    let seek: LyricsPreviewSeekBox
    var compare: LyricsCompareCell? = nil
    /// 对照栏(当前使用那份)此刻唱的那句摆在这一格右边第几句(`LyricsCompareCell.currentLine`);nil = 不在这一格。
    var compareCurrentLine: Int? = nil
    /// 对照栏此刻唱的那句是那份歌词自己的第几句,只给 `compareCurrentLine` 非 nil 的那一行。
    var compareCurrentIndex: Int? = nil
    /// 对照栏当前句逐字染色要的播放状态(同 `isPlaying` / `pausedMs`),只给 `compareCurrentLine` 非 nil 的那一行。
    var comparePlaying = false
    var comparePausedMs: Int? = nil
    let karaokeLease: LyricsPreviewKaraokeLease
    @State private var hovered = false

    static func == (a: Self, b: Self) -> Bool {
        a.index == b.index && a.version == b.version && a.language == b.language && a.mode == b.mode
            && a.isCurrent == b.isCurrent && a.karaoke == b.karaoke && a.isPlaying == b.isPlaying
            && a.pausedMs == b.pausedMs && a.karaokeOffsetMs == b.karaokeOffsetMs
            && a.showsTimeColumn == b.showsTimeColumn && a.canSeek == b.canSeek && a.seek === b.seek
            && a.compareCurrentLine == b.compareCurrentLine && a.compareCurrentIndex == b.compareCurrentIndex
            && a.comparePlaying == b.comparePlaying && a.comparePausedMs == b.comparePausedMs
            && a.karaokeLease === b.karaokeLease
    }

    var body: some View {
        rowBody.lyricsPreviewRowFrame(index)
    }

    @ViewBuilder
    private var rowBody: some View {
        if let compare {
            compareBody(compare)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: LyricsCompareLayout.spacing) {
                if showsTimeColumn {
                    timeColumn
                        .frame(width: LyricsCompareLayout.timeWidth, alignment: .trailing)
                }
                mainColumn
                Spacer(minLength: 0)
            }
        }
    }

    /// 对照时一行四格:时间、这条候选、当前使用、时间差。行首一道竖线说这一块是哪种差别,对不上的字标色,不铺整行底色。
    private func compareBody(_ cell: LyricsCompareCell) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LyricsCompareLayout.spacing) {
            timeColumn
                .frame(width: LyricsCompareLayout.timeWidth, alignment: .trailing)
            Group {
                if cell.kind == .onlyCurrent {
                    LyricsCompareMissingLine()
                } else {
                    mainColumn
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // 同一块的几句排得跟一句换行差不多紧,读着是一段。
            VStack(alignment: .leading, spacing: 2) {
                if cell.continuation {
                    Color.clear.frame(height: 1)
                } else if cell.currentRows.isEmpty {
                    LyricsCompareMissingLine()
                } else {
                    ForEach(Array(cell.currentRows.enumerated()), id: \.offset) { index, other in
                        let isCurrentLine = index == compareCurrentLine
                        LyricsCompareOtherLine(row: other, mode: mode,
                                               marks: cell.currentMarks.indices.contains(index) ? cell.currentMarks[index] : [],
                                               isCurrent: isCurrentLine,
                                               isPlaying: isCurrentLine && comparePlaying,
                                               pausedMs: isCurrentLine ? comparePausedMs : nil,
                                               karaokeOwner: isCurrentLine ? compareCurrentIndex.map {
                                                   LyricsKaraokeLayerOwner(lease: karaokeLease, compare: true, key: $0)
                                               } : nil)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if let deltaMs = cell.deltaMs {
                    Text(LyricsCompareLayout.deltaText(deltaMs))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.orange)
                } else {
                    Color.clear.frame(height: 1)
                }
            }
            .frame(width: LyricsCompareLayout.deltaWidth, alignment: .leading)
        }
        .frame(maxWidth: LyricsCompareLayout.maxWidth, alignment: .leading)
        .overlay(alignment: .leading) {
            if let color = LyricsCompareLayout.barColor(cell.kind) {
                Capsule()
                    .fill(color)
                    .frame(width: 3)
                    .padding(.vertical, -4)
            }
        }
    }

    /// 「原文 + 读音」且这一句分得出读音组时,读音标在对应的字旁边(`LyricsRubyLine`,上方或下方按「注音位置」);否则正文一行、读音 / 译文排在下面。
    /// 对字排的那一种当前句整句强调色,不逐字染色:逐字层是按整句一段文字画的,拆成一组一组之后对不上。
    @ViewBuilder
    private var mainColumn: some View {
        if mode == .romanization, let groups = row.romanizationGroups, !groups.isEmpty {
            LyricsRubyLine(groups: groups, marks: isCurrent ? [] : (compare?.candidateMarks ?? []),
                           weight: .regular,
                           color: isCurrent ? Color.accentColor : Color.primary)
                .textSelection(.enabled)
                .animation(LyricsManagerPreviewMotion.line, value: isCurrent)
        } else {
            plainColumn
        }
    }

    private var plainColumn: some View {
        let secondaryOnTop = mode == .romanization && PerWordReadingPosition.stored(readingPositionRaw) == .above
        return VStack(alignment: .leading, spacing: 3) {
            if secondaryOnTop, let secondary { secondaryText(secondary) }
            // 逐字染色时这一层保持正文色,唱过的部分由 overlay 那层盖上强调色;两层同一段字、同一个字号、同一个字重。
            // 对照时对不上的字标色(当前句不标)。换句时颜色按 `LyricsManagerPreviewMotion.line` 过渡;那一层
            // 进场直接出现、退场淡出(`karaokeLayer`):唱完的那句从实色淡回正文色,不是一下子跳回去。
            Text(LyricsCompareLayout.marked(row.text, marks: isCurrent ? [] : (compare?.candidateMarks ?? [])))
                .font(.system(size: 16))
                .foregroundStyle(textColor)
                .fixedSize(horizontal: false, vertical: true)
                .overlay(alignment: .topLeading) {
                    if let segments = shownKaraoke {
                        LyricsManagerKaraokeOverlay(segments: segments, isPlaying: isPlaying, pausedMs: pausedMs,
                                                    offsetMs: karaokeOffsetMs,
                                                    owner: LyricsKaraokeLayerOwner(lease: karaokeLease, key: index))
                            .transition(isPlaying ? LyricsManagerPreviewMotion.karaokeLayer : .identity)
                    }
                }
                .animation(LyricsManagerPreviewMotion.line, value: isCurrent)
            if !secondaryOnTop, let secondary { secondaryText(secondary) }
        }
        .textSelection(.enabled)
    }

    private func secondaryText(_ secondary: String) -> some View {
        Text(verbatim: LyricTextDirection.paragraphPrefix(secondary) + secondary)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var secondary: String? {
        let text: String?
        switch mode {
        case .original: text = nil
        case .translation: text = row.translation
        case .romanization: text = row.romanization
        }
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    /// 逐字染色要系统画得了(macOS 15 起)才铺,否则当前句整行强调色。
    private var shownKaraoke: [LyricsKaraokeSegment]? {
        LyricsManagerKaraokeOverlay.isSupported ? karaoke : nil
    }

    private var textColor: Color {
        if shownKaraoke != nil { return Color.primary }
        return isCurrent ? Color.accentColor : Color.primary
    }

    /// ▶ 画在时间左边留好的那一截里(overlay),不进排版:悬停前后这一格的大小和基线都一样。图标进排版的话这一格会挪,
    /// 指针一出界图标就没了、又挪回来,悬停来回切换停不下来(见 11 章决策 61)。当前句只靠强调色标出,时间前不加图标。
    @ViewBuilder
    private var timeColumn: some View {
        if let t = row.timeMs {
            let showsHover = canSeek && hovered
            Button {
                seek.seek(row: index, ms: t)
            } label: {
                Text(LyricsPreviewText.timeLabel(t))
                    .font(.system(size: 13).monospacedDigit())
                    .underline(showsHover, color: Color.accentColor.opacity(0.6))
                    .padding(.leading, 14)
                    .overlay(alignment: .leading) {
                        if showsHover {
                            Image(systemName: "play.fill").font(.system(size: 8.5))
                        }
                    }
                    .foregroundStyle(isCurrent || showsHover ? Color.accentColor : Color.secondary)
                    .animation(LyricsManagerPreviewMotion.line, value: isCurrent)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(canSeek)
            .onHover { hovered = $0 }
            .help(canSeek ? L10n.t("从此句开始播放") : "")
        }
    }
}

/// 当前句逐字染色的上面那层:跟着播放时钟每秒重画六十次(`refreshInterval`,同歌词窗口;降到 20 次软边会一步一跳),只画唱过的
/// 部分,没唱到的透出底下那层正文色。这一层装在自己的 NSHostingView 里(`LyricsManagerKaraokeHost`):每帧换时刻只让这
/// 一小块重新排版、提交,不牵动整扇窗的 SwiftUI 树。画法要 `TextRenderer`,macOS 15 起才有。见 11 章决策 110、124。
private struct LyricsManagerKaraokeOverlay: View {
    let segments: [LyricsKaraokeSegment]
    let isPlaying: Bool
    /// 画面不直接用它,照样读协调器;它只是让这一层「输入变了」:暂停时时钟停着,暂停中拖进度、调偏移不改任何输入的话,
    /// 这一层不重画(同 KaraokeWordText.pausedMs)。
    let pausedMs: Int?
    /// 播放位置叠的偏移;nil = 播放侧的总偏移(预览的就是在用的那份)。搜索候选按 `LyricsPreviewHighlight.offsetMs` 传。
    var offsetMs: Int? = nil
    /// 这一层画的是哪一句:外层已经换走、淡出时间也过了就不画(外层的过渡停住时它还留在树里)。
    let owner: LyricsKaraokeLayerOwner

    @Environment(\.frameClock) private var clock

    static let isSupported: Bool = {
        if #available(macOS 15.0, *) { return true }
        return false
    }()

    static let refreshInterval: Double = 1.0 / 60.0

    var body: some View {
        if #available(macOS 15.0, *) {
            let text = Self.segmentedText(segments)
            LyricsManagerKaraokeHost(clock: clock, content: AnyView(
                FrameTimeline(minimumInterval: Self.refreshInterval, paused: !isPlaying) { date in
                    text
                        .font(.system(size: 16))
                        .foregroundStyle(Color.accentColor)
                        .textRenderer(LyricsManagerKaraokeRenderer(segments: segments, ms: Self.currentMs(at: date, offsetMs: offsetMs)))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.disabled)
                        .opacity(owner.lease.allowsDrawing(owner, at: date) ? 1 : 0)
                }
            ))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// 每一段挂上自己的序号,画的时候按序号找时间。用插值拼:`Text + Text` 在 macOS 26 SDK 里已弃用。
    /// 开头跟底下那层正文加同一个方向标记(`LyricsCompareLayout.marked`),两层排得一样;它没有序号,不画。
    static func segmentedText(_ segments: [LyricsKaraokeSegment]) -> Text {
        let prefix = LyricTextDirection.paragraphPrefix(segments.map(\.text).joined())
        return segments.indices.reduce(Text(verbatim: prefix)) { text, index in
            let part = Text(verbatim: segments[index].text)
                .customAttribute(LyricsManagerKaraokeSegmentIndex(value: index))
            return Text("\(text)\(part)")
        }
    }

    /// 跟歌词窗口逐字填色同一条时间基准(含歌词偏移);暂停时 anchor 是 nil,退到暂停位置(同 KaraokeWordText)。
    private static func currentMs(at date: Date, offsetMs: Int?) -> Int {
        let coordinator = PlaybackCoordinator.shared
        return (coordinator.anchor?.extrapolatedPositionMs(now: date) ?? coordinator.pausedPositionMs ?? 0)
            + (offsetMs ?? coordinator.currentLyricsOffsetMs)
    }
}

/// 逐字染色那一层的独立宿主。环境不会穿过 NSHostingView,时钟要显式交进去;不接鼠标,底下那层正文照样能选字。
/// 尺寸跟着外面给的走(`sizingOptions = []`),跟底下那层同宽、同样折行。宿主是 `QuietHostingView`:每帧刷新不往上报
/// 约束失效,不然整扇窗每帧重排一遍(11 章决策 187)。
private struct LyricsManagerKaraokeHost: NSViewRepresentable {
    let clock: FrameClock
    let content: AnyView

    func makeNSView(context: Context) -> LyricsManagerKaraokeHostingView {
        let view = LyricsManagerKaraokeHostingView(rootView: root)
        view.sizingOptions = []
        return view
    }

    func updateNSView(_ view: LyricsManagerKaraokeHostingView, context: Context) {
        view.rootView = root
    }

    private var root: AnyView {
        AnyView(content
            .environment(\.frameClock, clock)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
    }
}

private final class LyricsManagerKaraokeHostingView: QuietHostingView<AnyView> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 逐字染色那一层里,一段字是第几段。
private struct LyricsManagerKaraokeSegmentIndex: TextAttribute {
    let value: Int
}

/// 逐字染色那一层的画法:每一段按唱它的那个字此刻唱到哪,唱过的部分画实色,没唱到的不画,交界处是跟各处同一条软边
/// (`KaraokeFill`)。一段可能被字体回退拆成几个 run(汉字和它后面的空格就是两个),软边按这一段在这一行上的整个横向
/// 范围铺,不按 run 各铺各的。从右往左的段(`LyricTextDirection`)渐变起止对调,从这一段的右端往左染(见 11 章决策 190);
/// 从右往左的行里混了两种方向的段同样从右端染(`wordNeedsRightToLeftBase`),跟整行的读序一致。
@available(macOS 15.0, *)
private struct LyricsManagerKaraokeRenderer: TextRenderer {
    let segments: [LyricsKaraokeSegment]
    let ms: Int

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        let band = KaraokeFill.wordEdgeSoftenBand
        let lineRightToLeft = LyricTextDirection.isRightToLeft(segments.map(\.text).joined())
        for line in layout {
            var spans: [Int: (minX: CGFloat, maxX: CGFloat)] = [:]
            for run in line {
                guard let index = run[LyricsManagerKaraokeSegmentIndex.self]?.value else { continue }
                let rect = run.typographicBounds.rect
                let span = spans[index]
                spans[index] = (min(span?.minX ?? rect.minX, rect.minX), max(span?.maxX ?? rect.maxX, rect.maxX))
            }
            for run in line {
                guard let index = run[LyricsManagerKaraokeSegmentIndex.self]?.value,
                      segments.indices.contains(index), let span = spans[index] else { continue }
                let segment = segments[index]
                let rightToLeft = LyricTextDirection.isRightToLeft(segment.text)
                    || LyricTextDirection.wordNeedsRightToLeftBase(segment.text, lineRightToLeft: lineRightToLeft)
                let fraction = KaraokeFill.fillFraction(startMs: segment.startMs, durationMs: segment.durationMs, atMs: ms)
                let left = fraction - band
                let right = fraction + band
                if right <= 0 { continue }
                if left >= 1 {
                    ctx.draw(run)
                    continue
                }
                let rect = run.typographicBounds.rect
                let stops = KaraokeFill.stops(left: left, right: right).map {
                    Gradient.Stop(color: .black.opacity($0.intensity), location: $0.location)
                }
                var masked = ctx
                masked.clipToLayer { mask in
                    // 往外放一圈:伸出排版框的字形(重音符号、斜体的尾巴)不能被裁掉。
                    mask.fill(Path(rect.insetBy(dx: -rect.height, dy: -rect.height)),
                              with: .linearGradient(Gradient(stops: stops),
                                                    startPoint: CGPoint(x: rightToLeft ? span.maxX : span.minX, y: rect.midY),
                                                    endPoint: CGPoint(x: rightToLeft ? span.minX : span.maxX, y: rect.midY)))
                }
                masked.draw(run)
            }
        }
    }
}

/// 逐句格子里焦点在哪一格:第几句的正文,或挂在它下面的译文 / 读音。
enum LyricsManagerLineFocus: Hashable {
    case main(Int)
    case secondary(Int)

    var line: Int {
        switch self {
        case let .main(index), let .secondary(index): return index
        }
    }
}

/// 「编辑歌词」的逐句格子:左边时间(逐字歌词上锁,只改字;整行歌词点时间就能改),右边一句一格,开着译文 / 读音时
/// 下面再一格。改过的格子标强调色,行尾「还原」只还原这一句。↑↓ 换句,Tab / ⇧Tab 到下一格 / 上一格。
///
/// 只有正在编辑的那一句是输入框,其余画成同样大小的文字,点上去才换成输入框、光标落在点的那个字上。每句都做成输入框的话
/// 滚动时边滚边建输入框,主线程开销是文字的三到五倍,会掉帧(见 11 章决策 65)。一进来就把光标放进一句,读屏把静态的格子
/// 当按钮读:只用键盘、读屏也能开始改(见 11 章决策 92)。
struct LyricsManagerLineEditor: View {
    let main: LyricsEditableLines
    let mainBase: LyricsEditableLines
    let secondary: LyricsEditableLines?
    let secondaryBase: LyricsEditableLines?
    let timeLocked: Bool
    let onMainText: (Int, String) -> Void
    let onMainStamps: (Int, String) -> Void
    let onSecondaryText: (Int, String) -> Void
    let onRevert: (Int) -> Void
    var focus: FocusState<LyricsManagerLineFocus?>.Binding
    /// 编辑的是正在放的那首:正在唱的那一句的时间和正文标强调色(见 11 章决策 81)。
    var isNowPlaying = false
    @StateObject private var playback = LyricsManagerPlaybackLine()
    @State private var editingStamps: Int?
    /// 时间戳框里正在敲的。合法就当场写回(见 body 里 `onChange(of: stampDraft)`),保存、点别句时不会漏掉还没回车的那次。
    @State private var stampDraft = ""
    /// 打开时间戳框时那一句原来的时间戳:Esc、或停在不合法的写法上就离开时,改回它。
    @State private var stampOriginal = ""
    @FocusState private var stampFieldFocused: Bool
    /// 回车时时间戳不合法:接下来那一下失焦不当成「点到别处」,框留着接着改。
    @State private var stampSubmitRejected = false
    /// 从一句的时间框直接点到另一句的时间:旧框被拿掉的那一下失焦不算「点到别处」,不然新框刚开就被收起。
    @State private var stampSwitching = false
    /// 刚点了「还原」的那一句:还原的是新加的行时整行去掉,下面各句的下标往前挪一位,焦点和输入框跟着挪。
    @State private var revertedLine: Int?
    /// 画成输入框的那一句。跟焦点分开记:焦点值先设、输入框随后才出现的话,焦点落不上去(离屏量过),
    /// 所以先把这一句换成输入框,下一拍再给焦点(activate)。
    @State private var activeLine: Int?
    /// 要滚到的那一句:键盘换到看不见的那一句时先滚过去,输入框才建得出来。
    @State private var scrollRequest: Int?
    /// 点在文字上那一刻算出的光标位置;那一格换成输入框、拿到焦点之后放过去。text 用来认第一响应者是不是这一格。
    @State private var pendingCaret: (field: LyricsManagerLineFocus, offset: Int, text: String)?
    private static let cellInset: CGFloat = 8

    private var rows: [Int] { main.lines.indices.filter { !main.lines[$0].isBlank } }

    /// 正在唱的是哪一句(main 里的下标),找法同预览(LyricsPreviewText.currentRow)。一句写了几个时间戳(副歌重复)的,
    /// 每个时间戳各算一次、按时间排好再找,不只看第一个。
    private var currentLine: Int? {
        guard isNowPlaying, let current = playback.current else { return nil }
        let entries = rows.flatMap { index in main.lines[index].timesMs.map { (index: index, ms: $0) } }
            .sorted { $0.ms < $1.ms }
        let found = LyricsPreviewText.currentRow(times: entries.map(\.ms),
                                                 texts: entries.map { main.lines[$0.index].text },
                                                 lineTimeMs: current.timeMs, lineText: current.text)
        return found.map { entries[$0].index }
    }

    /// 译文 / 读音哪一行挂在哪一句下面(main 下标 → secondary 下标),见 LyricsEditableLines.pairing。
    private var secondaryPairs: [Int: Int] { secondary.map { $0.pairing(to: main) } ?? [:] }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    let current = currentLine
                    let changed = changedLines
                    let pairs = secondaryPairs
                    ForEach(rows, id: \.self) { index in
                        row(index, isCurrent: index == current, changed: changed, sIndex: pairs[index])
                            .id(index)
                    }
                }
                .padding(.top, 14)
                .padding(.bottom, 120)
            }
            .onChange(of: scrollRequest) { _, line in
                guard let line else { return }
                proxy.scrollTo(line)
                scrollRequest = nil
            }
            .onChange(of: focus.wrappedValue) { _, field in
                guard let field else { return }
                if activeLine != field.line { activeLine = field.line }
                placePendingCaret(in: field)
            }
            // 时间戳框里敲出合法的写法就当场写回编辑缓冲:直接点「保存修改」、点别句的时间都不会丢这一次。
            .onChange(of: stampDraft) { _, draft in
                guard let index = editingStamps, main.lines.indices.contains(index),
                      LyricsEditableLines.isValidStamps(draft), draft != main.lines[index].stamps else { return }
                onMainStamps(index, draft)
            }
            // 焦点离开时间戳输入框(点到别处):合法的已经改上了;停在不合法的写法上就当没改,改回打开时那个。
            .onChange(of: stampFieldFocused) { _, focused in
                if focused {
                    stampSwitching = false
                    return
                }
                guard !stampSwitching, !stampSubmitRejected, editingStamps != nil else { return }
                closeStampField(keepDraft: LyricsEditableLines.isValidStamps(stampDraft))
            }
            .onChange(of: main.lines.count) { old, new in
                defer { revertedLine = nil }
                guard new == old - 1, let removed = revertedLine else { return }
                shiftIndices(afterRemoving: removed)
            }
            .onAppear(perform: activateInitialLine)
        }
    }

    /// 哪几句改过或是新加的(正文、挂在下面的译文 / 读音),按行对齐算,不按下标(见 LyricsEditableLines.alignment)。
    private var changedLines: (main: Set<Int>, secondary: Set<Int>) {
        let changedMain = Set(main.changedIndices(from: mainBase))
        guard let secondary, let secondaryBase else { return (changedMain, []) }
        return (changedMain, Set(secondary.changedIndices(from: secondaryBase)))
    }

    /// 一进逐句编辑就把光标放进一句(正在唱的那句,没有就第一句)的句尾:只用键盘也能直接改;放在句尾、不全选,
    /// 不然一敲就把整句盖掉。
    private func activateInitialLine() {
        guard activeLine == nil, let index = currentLine ?? rows.first else { return }
        let text = main.lines[index].text
        pendingCaret = (.main(index), (text as NSString).length, text)
        activate(.main(index))
    }

    /// 关掉时间戳框。不留草稿(Esc,或停在不合法的写法上)时,这一句的时间戳改回打开时那个。
    private func closeStampField(keepDraft: Bool) {
        if !keepDraft, let index = editingStamps, main.lines.indices.contains(index),
           main.lines[index].stamps != stampOriginal {
            onMainStamps(index, stampOriginal)
        }
        editingStamps = nil
    }

    /// 「还原」去掉了第 `removed` 句(打开编辑之后新加的):正在编辑的那一句、焦点、时间戳框都按下标记,在它下面的往前挪一位,
    /// 不然输入框里显示、接着改的就成了下一句。
    private func shiftIndices(afterRemoving removed: Int) {
        func shifted(_ index: Int) -> Int? { index == removed ? nil : (index > removed ? index - 1 : index) }
        activeLine = activeLine.flatMap(shifted)
        editingStamps = editingStamps.flatMap(shifted)
        switch focus.wrappedValue {
        case let .main(index): focus.wrappedValue = shifted(index).map(LyricsManagerLineFocus.main)
        case let .secondary(index): focus.wrappedValue = shifted(index).map(LyricsManagerLineFocus.secondary)
        case nil: break
        }
    }

    private func row(_ index: Int, isCurrent: Bool, changed: (main: Set<Int>, secondary: Set<Int>), sIndex: Int?) -> some View {
        let line = main.lines[index]
        let mainChanged = changed.main.contains(index)
        let secondaryChanged = sIndex.map { changed.secondary.contains($0) } ?? false
        let active = activeLine == index
        return HStack(alignment: .firstTextBaseline, spacing: 18) {
            stampColumn(index: index, line: line, isCurrent: isCurrent)
                .frame(width: 84, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) {
                cell(.main(index), text: line.text, changed: mainChanged, size: 15, active: active,
                     isCurrent: isCurrent) { onMainText(index, $0) }
                if let sIndex, let secondary {
                    cell(.secondary(index), text: secondary.lines[sIndex].text, changed: secondaryChanged, size: 12.5,
                         active: active) { onSecondaryText(sIndex, $0) }
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
            if mainChanged || secondaryChanged {
                Button {
                    // 这一句的时间戳框开着就先收起(草稿不留,还原之后是打开编辑时的那个)。
                    if editingStamps == index { editingStamps = nil }
                    revertedLine = index
                    onRevert(index)
                } label: {
                    Label(L10n.t("还原"), systemImage: "arrow.uturn.backward")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .contentShape(Capsule())
                }
                .lyricsManagerChipButton()
                .foregroundStyle(.secondary)
                .help(L10n.t("将此句恢复为编辑前的内容"))
            }
            Spacer(minLength: 0)
        }
    }

    /// 正在编辑的那一句是输入框,别的句子画成文字;两者行高、字形位置一致,换的那一下不跳。整格(含内边距)都能点。
    @ViewBuilder
    private func cell(_ field: LyricsManagerLineFocus, text: String, changed: Bool, size: CGFloat, active: Bool,
                      isCurrent: Bool = false, onChange: @escaping (String) -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let box = Group {
            if active {
                TextField("", text: Binding(get: { text }, set: onChange))
                    .textFieldStyle(.plain)
                    .focused(focus, equals: field)
                    .onKeyPress(phases: [.down, .repeat]) { handleKey($0, at: field) }
                    .accessibilityLabel(L10n.t("歌词"))
            } else {
                // 行高钉成输入框的行高:中文回落字体的行高比系统字体高 1pt,不钉住的话点进去那一句会跳一下。
                Text(text.isEmpty ? " " : text)
                    .lineLimit(1)
                    .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                    .frame(maxWidth: .infinity, minHeight: Self.lineHeight(size), maxHeight: Self.lineHeight(size),
                           alignment: .leading)
            }
        }
        .font(.system(size: size))
        .padding(.horizontal, Self.cellInset)
        .padding(.vertical, 4)
        .background(shape.fill(changed ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.045)))
        .overlay(shape.strokeBorder(changed ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.08),
                                    lineWidth: changed ? 1 : 0.5))
        if active {
            box
        } else {
            // 读屏把它当按钮读,按一下跟点一下一样换成输入框(光标在句尾)。
            box
                .contentShape(shape)
                .onTapGesture { location in
                    pendingCaret = (field, Self.characterOffset(in: text, size: size, x: location.x - Self.cellInset), text)
                    activate(field)
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    pendingCaret = (field, (text as NSString).length, text)
                    activate(field)
                }
        }
    }

    /// 先把这一句换成输入框(必要时滚过去),下一拍再给焦点。
    private func activate(_ field: LyricsManagerLineFocus) {
        activeLine = field.line
        scrollRequest = field.line
        DispatchQueue.main.async { focus.wrappedValue = field }
    }

    @MainActor private static var lineHeights: [CGFloat: CGFloat] = [:]

    /// plain 输入框一行的高度:系统字体的默认行高,按字号记下来。
    @MainActor private static func lineHeight(_ size: CGFloat) -> CGFloat {
        if let height = lineHeights[size] { return height }
        let height = NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: size))
        lineHeights[size] = height
        return height
    }

    /// 点在文字上的横坐标对应第几个字(UTF-16 位置,跟输入框的选区同一个单位)。
    private static func characterOffset(in text: String, size: CGFloat, x: CGFloat) -> Int {
        let length = (text as NSString).length
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size)]))
        let index = CTLineGetStringIndexForPosition(line, CGPoint(x: x, y: 0))
        return index == kCFNotFound ? length : min(max(index, 0), length)
    }

    /// 换成输入框、拿到焦点之后把光标放到点的那个字上。拿焦点时系统会先全选,所以等下一拍再放;第一响应者的内容
    /// 跟这一格对不上(焦点还没过去)就再等一拍,还对不上就不动。
    private func placePendingCaret(in field: LyricsManagerLineFocus) {
        guard let pending = pendingCaret else { return }
        pendingCaret = nil
        guard pending.field == field else { return }
        func place(retries: Int) {
            DispatchQueue.main.async {
                guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.string == pending.text else {
                    if retries > 0 { place(retries: retries - 1) }
                    return
                }
                editor.setSelectedRange(NSRange(location: min(pending.offset, (editor.string as NSString).length), length: 0))
            }
        }
        place(retries: 1)
    }

    /// ↑↓ 到上一句 / 下一句的同一格(那一句没有译文格时落到正文);Tab / ⇧Tab 按「正文 → 译文 → 下一句正文」走。
    private func handleKey(_ press: KeyPress, at field: LyricsManagerLineFocus) -> KeyPress.Result {
        switch press.key {
        case .downArrow: return moveLine(from: field, by: 1)
        case .upArrow: return moveLine(from: field, by: -1)
        case .tab: return moveField(from: field, forward: !press.modifiers.contains(.shift))
        default:
            // ⇧Tab 送来的是 backtab(U+0019)。
            return press.characters == "\u{19}" ? moveField(from: field, forward: false) : .ignored
        }
    }

    private func moveLine(from field: LyricsManagerLineFocus, by delta: Int) -> KeyPress.Result {
        guard let position = rows.firstIndex(of: field.line) else { return .ignored }
        let next = position + delta
        guard rows.indices.contains(next) else { return .handled }
        let target = rows[next]
        if case .secondary = field, secondaryPairs[target] != nil {
            activate(.secondary(target))
        } else {
            activate(.main(target))
        }
        return .handled
    }

    /// 首尾再往外走交回系统(焦点去保存条的按钮)。
    private func moveField(from field: LyricsManagerLineFocus, forward: Bool) -> KeyPress.Result {
        let pairs = secondaryPairs
        let order = rows.flatMap { index -> [LyricsManagerLineFocus] in
            pairs[index] == nil ? [.main(index)] : [.main(index), .secondary(index)]
        }
        guard let position = order.firstIndex(of: field) else { return .ignored }
        let next = position + (forward ? 1 : -1)
        guard order.indices.contains(next) else { return .ignored }
        activate(order[next])
        return .handled
    }

    @ViewBuilder
    private func stampColumn(index: Int, line: LyricsEditableLines.Line, isCurrent: Bool) -> some View {
        let label = line.timeMs.map(LyricsPreviewText.timeLabel) ?? ""
        if timeLocked {
            HStack(spacing: 4) {
                Image(systemName: "lock.fill").font(.system(size: 8.5)).accessibilityHidden(true)
                Text(label).font(.system(size: 13).monospacedDigit())
            }
            .foregroundStyle(isCurrent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(HierarchicalShapeStyle.tertiary))
            .help(L10n.t("逐字歌词仅修改文字，时间保持不变"))
        } else if editingStamps == index {
            // 回车:合法才改上、收起;不合法响一声,留在框里接着改。Esc 放弃。焦点离开见 body 里那条 onChange。
            TextField("", text: $stampDraft)
                .accessibilityLabel(L10n.t("时间"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12).monospacedDigit())
                .focused($stampFieldFocused)
                .onSubmit {
                    guard LyricsEditableLines.isValidStamps(stampDraft) else {
                        stampSubmitRejected = true
                        NSSound.beep()
                        DispatchQueue.main.async {
                            stampFieldFocused = true
                            stampSubmitRejected = false
                        }
                        return
                    }
                    editingStamps = nil
                }
                .onExitCommand { closeStampField(keepDraft: false) }
        } else if !line.stamps.isEmpty {
            Button {
                // 另一句的时间框还开着:那一句停在不合法的写法上就改回原来的(合法的已经写回了),再换到这一句。
                if editingStamps != nil {
                    if !LyricsEditableLines.isValidStamps(stampDraft) { closeStampField(keepDraft: false) }
                    stampSwitching = stampFieldFocused
                }
                stampDraft = line.stamps
                stampOriginal = line.stamps
                editingStamps = index
                DispatchQueue.main.async { stampFieldFocused = true }
            } label: {
                Text(label)
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(isCurrent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(HierarchicalShapeStyle.secondary))
                    .underline(true, color: Color.secondary.opacity(0.3))
            }
            .buttonStyle(.glassIcon())
            .help(L10n.t("修改此句的时间戳"))
        }
    }
}

extension EnrichCacheStore.Summary {
    /// 列表、详情里歌名那一位(`TrackNameDisplay.cleaned`,去掉时长变体的 `~durN`);key、搜索仍用 `title`。
    var shownTitle: String { TrackNameDisplay.cleaned(EnrichCacheKeys.strippingDurationVariantTitle(title)) }
    /// 引擎按同名、时长不同另存的一条(`歌名~dur2`),列表里歌名后面标出来。
    var isDurationVariant: Bool { EnrichCacheKeys.strippingDurationVariantTitle(title) != title }
}
