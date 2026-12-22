import AppKit
import LyrimuseCore
import SwiftUI

/// 停播页宽窗版(≥860pt,判据在 LyricsWindowView.body;窄窗仍走居中 `idleWelcomeView`):
///
/// ```
/// ┌──────────────────────┬─────────────────┐
/// │ 唱片卡:封面 | 上次那首 │                 │
/// │        一句歌词、按钮  │  最近播放        │  —— 右列通高
/// ├──────────────────────┤  唱片墙 / 列表   │
/// │ 统计卡:三个数、走势、  │                 │
/// │        你的常听        │                 │
/// └──────────────────────┴─────────────────┘
/// ```
///
/// 左列两张卡由 `IdleLeftColumn` 排,窗口矮或窄时按一张阶梯逐级收(见那边);右列连着数据源时是 `RecentListensPanel`
/// (唱片墙 / 列表),没连时是 `PendingListensPanel`(本地还没提交的收听)。统计卡只在连着数据源(`ListeningStatsHub.source`,
/// Last.fm 或 ListenBrainz,按「统计来源」偏好)时有,没连时唱片卡撑满左列。见 07 章决策 232、12 章决策 126。
struct IdleStandbyView: View {
    let player: PlaybackPlayer
    /// 「继续播放」:AM 三段式 / Spotify 自带恢复,失败兜底激活 App。逻辑留在
    /// LyricsWindowView(与原欢迎态同一份),这里只负责按钮。
    let onResume: () -> Void
    let onOpenPlayer: () -> Void
    /// (歌名, 歌手, 专辑) → music:// 打开那张专辑页(缓存里有这首的 Apple Music 链接就用它,没有才按歌名搜)。
    let onOpenAlbum: (String, String, String) -> Void
    /// (歌名, 歌手) → 打开这首歌在 Apple Music 的曲目页。
    let onOpenTrack: (String, String) -> Void
    /// 歌手名 → 打开这位歌手在 Apple Music 的歌手页(统计卡「你的常听」)。
    let onOpenArtist: (String) -> Void
    /// 歌词窗口此刻看不看得见(`isSurfaceVisible`),看不见时全新用户那颗呼吸的音符停下。
    var surfaceVisible = true
    @State private var dailyCountsAt: Date?
    private static let dailyCountsInterval: TimeInterval = 3600

    @ObservedObject private var hub = ListeningStatsHub.shared

    /// 左列占两列总宽的比例:右列放得下四列唱片(1288 宽时每格约 116pt),左列的唱片卡放得下 236pt 封面加一列文字。
    private static let leftShare: CGFloat = 0.54

    var body: some View {
        GeometryReader { geo in
            let leftWidth = ((geo.size.width - 22) * Self.leftShare).rounded()
            HStack(alignment: .top, spacing: 22) {
                IdleLeftColumn(player: player, onResume: onResume, onOpenPlayer: onOpenPlayer, onOpenArtist: onOpenArtist,
                               onOpenAlbum: onOpenAlbum, surfaceVisible: surfaceVisible)
                    .frame(width: leftWidth)
                    .frame(maxHeight: .infinity)
                Group {
                    if hub.source != nil {
                        RecentListensPanel(onOpenTrack: onOpenTrack)
                    } else {
                        PendingListensPanel(onOpenTrack: onOpenTrack)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(EdgeInsets(top: 40, leading: 34, bottom: 26, trailing: 34))
        // 玻璃卡后面那层淡光,同设置页:柔光底上玻璃折射不到东西,没有它卡片边界看不出来。
        .background { LastfmGlassGlow() }
        // 停播页可能一挂几小时:看得见时 3 分钟轮一次档案数字,看不见时不发请求,重新露出来当场补一次。refreshDailyCounts
        // 没有 TTL(每次都真发请求 + 落盘),离上次满 1 小时才带它一次:按时刻算,不数轮数,露出来得再勤也不多发、
        // 停停走走也不会一直轮不到。
        .background { WindowPoll("idle-standby", every: 180) { refreshStats() } }
    }

    private func refreshStats() {
        if let stats = hub.source {
            stats.refreshBaseline(force: false)
            let now = Date()
            if dailyCountsAt.map({ now.timeIntervalSince($0) >= Self.dailyCountsInterval }) ?? true {
                dailyCountsAt = now
                stats.refreshDailyCounts()
            }
        }
        IdleWeekArtistsModel.shared.refresh(hub.source)
    }
}

/// 调试预览(`debug/idle-preview`)盖在停播页上的东西:右列摆法(不写偏好)、「你的常听」当作没有数据、唱片卡换一首歌。
struct IdlePreviewOverride: Equatable {
    var recentStyle: RecentListStyle?
    var hidesWeekArtists = false
    var track: IdleLastTrack?
}

private struct IdlePreviewOverrideKey: EnvironmentKey {
    static let defaultValue: IdlePreviewOverride? = nil
}

extension EnvironmentValues {
    var idlePreviewOverride: IdlePreviewOverride? {
        get { self[IdlePreviewOverrideKey.self] }
        set { self[IdlePreviewOverrideKey.self] = newValue }
    }
}

// MARK: - 背景

/// 停播页背景(用户从七版简约方案里选的 V2「中心柔光」)。
///
/// 三层:深底 + 一团锚在唱片后面的柔光 + 四周压暗。柔光把重心定在唱片上、四角退开。
/// 统一背景零网络、文字可读性不随封面变,浅色外观下系统语义色照常可用。
///
/// 深浅两套显式钉死,别用 `Color.primary.opacity()` 那种自动适配的写法:它在深色下会把压暗层变成提亮层,
/// 方向正好相反。压暗层一律用黑色。
///
/// 半径按窗口尺寸取比例、不写死点值:这扇窗最小能拖到 520 宽,写死的半径在窄窗上会糊成一片。系数是原型那几个值除以 1470。
struct IdleStandbyBackground: View {
    /// 宽窗时唱片在左列上方、窄窗时它居中 —— 柔光要跟着它走,否则光和主体分家。
    let wide: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let dark = scheme == .dark
            let unit = max(geo.size.width, geo.size.height)
            ZStack {
                (dark ? Color(red: 0.043, green: 0.039, blue: 0.039)
                      : Color(red: 0.867, green: 0.859, blue: 0.851))
                RadialGradient(
                    colors: [Color.white.opacity(dark ? 0.075 : 0.85), .clear],
                    center: wide ? UnitPoint(x: 0.22, y: 0.30) : UnitPoint(x: 0.5, y: 0.52),
                    startRadius: unit * 0.014, endRadius: unit * 0.42)
                RadialGradient(
                    colors: [.clear, Color.black.opacity(dark ? 0.30 : 0.06)],
                    center: .center, startRadius: unit * 0.26, endRadius: unit * 0.67)
            }
        }
    }
}

// MARK: - 左列

/// 左列两张卡:上面唱片卡(上次那首 + 一段歌词 + 按钮排,按内容定高),下面统计卡(撑满余下高度,多出来的给走势图)。
///
/// 窗口矮或窄时按 `IdleCardLadder` 逐级收,`ViewThatFits` 取第一档放得下的。
/// 唱片卡的取数状态(封面、候选段落)放在这一层,换档不重选段落。见 07 章决策 232、233。
private struct IdleLeftColumn: View {
    let player: PlaybackPlayer
    let onResume: () -> Void
    let onOpenPlayer: () -> Void
    let onOpenArtist: (String) -> Void
    let onOpenAlbum: (String, String, String) -> Void
    let surfaceVisible: Bool

    @ObservedObject private var hub = ListeningStatsHub.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.idlePreviewOverride) private var previewOverride
    @State private var coverURL: URL?
    /// 候选段落。每段 2~4 行原文,可带逐行译文(`LyricQuotePicker.passages`)。
    @State private var passages: [LyricQuotePicker.Passage] = []
    @State private var quoteIndex = 0

    private typealias Fit = IdleCardLadder.Fit
    private static let cardPadding = CGFloat(IdleCardLadder.cardPadding)
    private static let coverGap = CGFloat(IdleCardLadder.coverGap)

    /// 上次那首(`np:lastTrack*`);调试预览可以换成别的歌。
    private var lastTrack: IdleLastTrack { previewOverride?.track ?? .current }
    private var lastTitle: String { lastTrack.title }
    private var lastArtist: String { lastTrack.artist }
    /// 旧安装第一次看到这一页时它可能是空的(要等下一次停播才写上):空就只显示歌手,不影响封面。
    private var lastAlbum: String { lastTrack.album }

    private var canResume: Bool { IdlePlaybackActions.canResume(player) }
    private var offersAlbum: Bool {
        EpisodeCover.offersAlbum(title: lastTitle, artist: lastArtist, player: player,
                                 in: UserDefaults.standard.dictionary(forKey: EpisodeCover.defaultsKey))
    }
    private var trackKey: String { lastTrack.key }

    var body: some View {
        GeometryReader { geo in
            ViewThatFits(in: .vertical) {
                ForEach(IdleCardLadder.ladder(width: Double(geo.size.width)), id: \.self) { fit in
                    column(fit)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .task(id: trackKey) { load() }
        // 取数那一刻缓存还没解码完(App 刚启动)、或引擎还没写上封面时 coverURL 是空的:
        // 缓存换了内容就再补一次封面。只补封面,不重选歌词句。
        .onReceive(LocalPlaybackSource.shared.$enrichContentVersion.removeDuplicates()) { _ in
            reloadCoverIfMissing()
        }
    }

    private func column(_ fit: Fit) -> some View {
        let hasStats = hub.source != nil
        return VStack(spacing: 20) {
            // 唱片卡按内容定高,多出来的高度全给统计卡。
            lastTrackCard(fit)
                .fixedSize(horizontal: false, vertical: true)
                .padding(Self.cardPadding)
                .frame(maxWidth: .infinity, maxHeight: hasStats ? nil : .infinity, alignment: .leading)
                .settingsCardBackground(cornerRadius: 18)
            if hub.source != nil {
                IdleOverviewCard(chartHeight: fit.chart.map { CGFloat($0) }, showsArtists: fit.artists, onOpenArtist: onOpenArtist)
                    .padding(EdgeInsets(top: 18, leading: 22, bottom: 16, trailing: 22))
                    // 只剩三个数时卡仍撑满列高,数字放卡的竖直正中,免得下面空一截。
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: fit.chart == nil && !fit.artists ? .leading : .topLeading)
                    .settingsCardBackground(cornerRadius: 18)
            }
        }
    }

    // MARK: 唱片卡

    @ViewBuilder private func lastTrackCard(_ fit: Fit) -> some View {
        if lastTitle.isEmpty {
            noTrackHero(compact: !fit.artists)
                .frame(maxWidth: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: Self.coverGap) {
                    cover
                        .frame(width: CGFloat(fit.cover), height: CGFloat(fit.cover))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .shadow(color: .black.opacity(0.28), radius: 16, y: 8)
                    trackText(fit)
                        .frame(maxWidth: .infinity, minHeight: fit.buttonsBelow ? nil : CGFloat(fit.cover), alignment: .topLeading)
                }
                if fit.buttonsBelow {
                    buttonRow
                }
            }
        }
    }

    private func trackText(_ fit: Fit) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // 带上是哪个播放器:没有「继续播放」的播放器,按钮里才写播放器名,有的话光看按钮看不出来。
            Text(sourceLine)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            Text(lastTitle)
                .font(.system(size: 30, weight: .bold))
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .truncationMode(.tail)
                .padding(.top, 6)
            Text(lastAlbum.isEmpty ? lastArtist : "\(lastArtist) · \(lastAlbum)")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.top, 3)
            if !passages.isEmpty, fit.quote != .hidden {
                passageView(fit.quote)
                    .padding(.top, fit.quote == .passage || fit.quote == .lead ? 18 : 10)
            }
            // 按钮排挪到卡底时外层 VStack 已经隔开了,这里不再垫。
            Spacer(minLength: fit.buttonsBelow ? 0 : 18)
            if !fit.buttonsBelow {
                buttonRow
            }
        }
    }

    /// 按钮排:放得下用大号,放不下换常规尺寸。按钮取舍同原欢迎态(07 章):能「继续播放」的给它、「前往专辑」次之;
    /// 不能的「前往专辑」升格为主按钮、再给「打开 X」;上次放的是播客单集或书时没有「前往专辑」;最后一颗齿轮开设置。
    private var buttonRow: some View {
        ViewThatFits(in: .horizontal) {
            buttons.controlSize(.large)
            buttons.controlSize(.regular)
        }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            if canResume {
                Button(action: onResume) {
                    Label(L10n.t("继续播放"), systemImage: "play.fill")
                }
                .settingsProminentGlassButton(tint: .accentColor)
            }
            if canResume {
                if offersAlbum {
                    Button(L10n.t("前往专辑")) { onOpenAlbum(lastTitle, lastArtist, lastAlbum) }
                }
            } else {
                if offersAlbum {
                    Button(L10n.t("前往专辑")) { onOpenAlbum(lastTitle, lastArtist, lastAlbum) }
                        .settingsProminentGlassButton(tint: .accentColor)
                }
                Button(String(format: L10n.t("打开 %@"), player.displayName), action: onOpenPlayer)
            }
            // 停播页藏掉了窗口平时那排圆钮(含齿轮),这里补一颗开设置,同窗口齿轮、菜单栏「设置…」一条路径,沿用上次停留的设置页。
            // 只给图标:一排已有两三颗文字按钮。
            Button {
                AppActions.shared.openSettings?()
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonBorderShape(.circle)
            .help(L10n.t("设置…"))
            .accessibilityLabel(L10n.t("设置…"))
        }
        // 玻璃胶囊,同设置页按钮;主按钮那颗自己换成强调色玻璃(离按钮近的样式胜出)。
        .settingsGlassButtons()
        .buttonBorderShape(.capsule)
        .fixedSize()
    }

    @ViewBuilder private var cover: some View {
        if let coverURL {
            CachedImage(url: coverURL, variant: .original) { coverPlaceholder }
        } else {
            coverPlaceholder
        }
    }

    /// 没有封面时:同尺寸色块 + 首字母,颜色按歌手名恒定(复用榜单的 stableColor)。
    private var coverPlaceholder: some View {
        ZStack {
            LastfmStatsSection.stableColor(for: lastArtist.isEmpty ? lastTitle : lastArtist)
                .opacity(0.65)
            Text(String(lastTitle.prefix(1)))
                .font(.system(size: 54, weight: .light))
                .foregroundStyle(.white.opacity(0.85))
        }
    }

    /// 「上次播放 · 今天 17:44 · 网易云音乐」;比 `np:lastTrackPlayedAt` 早的安装没记过时刻,只写播放器。
    private var sourceLine: String {
        guard let at = lastTrack.playedAt else { return String(format: L10n.t("上次播放 · %@"), player.displayName) }
        return String(format: L10n.t("上次播放 · %1$@ · %2$@"), IdleLastTrack.playedAtText(at), player.displayName)
    }

    /// 一段歌词:衬线字,拉丁文字用斜体(中日韩字没有真斜体,系统会硬斜,不用),左边一条细竖线;译文附在下面。
    /// 「换一句」是段落右上角一颗图标。`lead` / `leadOnly` 只摆前两行;`short` 只摆前两行、小一号,不带竖线、译文和「换一句」。
    /// 只摆前几行的几档换用 `LyricQuotePicker.compactIndex` 挑的那段,免得随机到停不住的段只剩一行或整段。
    /// 歌名歌手上面已经写了,不再署名。
    @ViewBuilder private func passageView(_ mode: IdleCardLadder.Quote) -> some View {
        let index = mode == .passage ? quoteIndex % passages.count : LyricQuotePicker.compactIndex(passages, from: quoteIndex)
        let passage = passages[index]
        if mode == .short {
            let lines = passage.lines.prefix(passage.shortCount)
            if !lines.isEmpty {
                let text = lines.joined(separator: "\n")
                Text(text)
                    .font(Self.quoteFont(text, size: 14))
                    .lineSpacing(2)
                    .lineLimit(3)
                    .foregroundStyle(.primary.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            let count = mode == .passage || passage.shortCount == 0 ? passage.lines.count : passage.shortCount
            let text = passage.lines.prefix(count).joined(separator: "\n")
            let translation = mode == .leadOnly ? nil : passage.translation.map { Array($0.prefix(count)) }
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(text)
                        .font(Self.quoteFont(text, size: 17))
                        .lineSpacing(mode == .leadOnly ? 2 : 4)
                        .lineLimit(8)
                        .foregroundStyle(.primary.opacity(0.82))
                        .fixedSize(horizontal: false, vertical: true)
                    if let translation {
                        Text(translation.joined(separator: "\n"))
                            .font(.system(size: 13))
                            .lineSpacing(3)
                            .lineLimit(8)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.leading, 14)
                .background(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.14)).frame(width: 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(quoteIndex)
                .transition(.opacity)
                if passages.count > 1, mode == .passage || LyricQuotePicker.compactIndex(passages, from: index + 1) != index {
                    Button {
                        withAnimation(.easeInOut(duration: 0.28)) { quoteIndex = index + 1 }
                    } label: {
                        Image(systemName: "shuffle")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.glassIcon())
                    .foregroundStyle(.secondary)
                    .help(L10n.t("换一句"))
                    .accessibilityLabel(L10n.t("换一句"))
                }
            }
        }
    }

    /// 含中日韩文字时直体、比 `size` 小 1pt,其余 `size` 斜体。
    private static func quoteFont(_ text: String, size: CGFloat) -> Font {
        hasCJK(text) ? .system(size: size - 1, design: .serif) : .system(size: size, design: .serif).italic()
    }

    private static func hasCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains { u in
            u.properties.isIdeographic || (0x3040...0x30FF).contains(u.value) || (0xAC00...0xD7AF).contains(u.value)
        }
    }

    // MARK: 全新用户

    /// 连上次那首都没有(全新用户 / 清过 defaults):呼吸音符 + 一句提示 + 打开播放器。
    /// `compact`:阶梯收掉「你的常听」以后光晕从 140 缩到 96,把位置让给走势图。
    private func noTrackHero(compact: Bool) -> some View {
        let halo: CGFloat = compact ? 96 : 140
        return VStack(spacing: 0) {
            // 呼吸交给 Core Animation(`LayerBreathing`,封了帧率),窗口看不见时停下(同 LyricsWindowView 欢迎态那一颗)。
            LayerBreathing(animating: !reduceMotion && surfaceVisible) {
                ZStack {
                    Circle()
                        .fill(RadialGradient(colors: [Color.accentColor.opacity(0.12), .clear],
                                             center: .center, startRadius: 8, endRadius: halo / 2))
                        .frame(width: halo, height: halo)
                    Image(systemName: "music.note")
                        .font(.system(size: compact ? 32 : 44, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: halo, height: halo)
            Text(L10n.t("未在播放"))
                .font(.system(size: 20, weight: .semibold))
            // 不点名播放器(用户往往勾了好几家),同灵动岛那句;下面那颗键才指具体那家。
            Text(L10n.t("在播放器中播放任意歌曲，歌词将自动显示"))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            Button(String(format: L10n.t("打开 %@"), player.displayName), action: onOpenPlayer)
                .settingsProminentGlassButton(tint: .accentColor)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .padding(.top, 18)
        }
    }

    // MARK: 取数

    /// 还没有封面时按当前缓存再查一次。EnrichCacheReader 只许在主线程用,这里本来就在主线程。
    private func reloadCoverIfMissing() {
        guard coverURL == nil, !lastTitle.isEmpty,
              let raw = IdleLastTrack(title: lastTitle, artist: lastArtist, album: lastAlbum).coverURL()
        else { return }
        coverURL = EnrichCacheReader.nativeSizedCoverURL(raw)
    }

    /// 封面地址和歌词正文在主线程读(EnrichCacheReader 只许在主线程用:它的静态缓存没有锁),歌词解析与选句放后台。
    private func load() {
        let a = lastArtist, t = lastTitle, al = lastAlbum
        guard !t.isEmpty else {
            coverURL = nil
            passages = []
            return
        }
        // 封面当场赋值:放进下面的后台任务里赋,会盖掉 reloadCoverIfMissing 在这期间补上的那张。
        // nativeSizedCoverURL 去掉网易云那个 `?param=600y600`(只降不升)。
        coverURL = IdleLastTrack(title: t, artist: a, album: al).coverURL().map { EnrichCacheReader.nativeSizedCoverURL($0) }
        let cached = EnrichCacheReader.lookup(artist: a, title: t, album: al)
        let lyrics = cached?.lyrics ?? "", lyricsTr = cached?.lyricsTr ?? ""
        Task.detached(priority: .userInitiated) {
            var picked: [LyricQuotePicker.Passage] = []
            if !lyrics.isEmpty {
                // 必须走 LRCParser:CRLF 歌词自己 split("\n") 切不开。排序、剥对唱标记、挡署名、分段、配译文都在
                // LyricQuotePicker 里(selftest 钉住),这里只喂解析结果。
                func lines(_ raw: String) -> [LyricQuotePicker.Line] {
                    LRCParser.parse(raw).map { LyricQuotePicker.Line(timeMs: $0.timeMs, text: $0.text) }
                }
                picked = LyricQuotePicker.passages(lines(lyrics), translation: lines(lyricsTr), trackTitle: t, trackArtist: a)
            }
            await MainActor.run {
                passages = picked
                quoteIndex = picked.isEmpty ? 0 : Int.random(in: 0 ..< picked.count)
            }
        }
    }
}

// MARK: - 左下:统计卡

/// 三个数(近 7 天、累计、今天)+ 近 30 天走势 +「你的常听 · 近 7 天」。
///
/// 口径:
/// - 「今天」只有一个来源:数字和走势最后一个点都取 `overview.today`。天粒度桶那边也有今天,但可能滞后近一小时。
/// - 「近 7 天」是含今天的 7 个自然日(`lastSevenDaysCount`),旁边的环比小标签和「你的常听」跟它同一个窗口。
/// - 环比、累计日均、走势只在日桶里算;首次全量同步(`dailyFullSyncing`)期间桶是残缺的,这几样整体缺席。
/// - 走势里的「30 天日均」虚线是图上这 30 天的平均(`IdleListeningStats.windowAverage`),跟累计标签里的日均(全部有记录的日子)不是一个数。
/// - 读接口用不了时(`localStats`):今天、近 7 天填本机上传数、挂「本机」小标签,累计「—」;环比、日均、走势、「你的常听」都不画。见 12 章决策 122。
/// - 数据源没有按天计数时(`hasDailyCounts` 为假):三个数照填,环比、日均、走势不画、图位留空占住。两个账号都连着时右上角挂来源小图标。见 12 章决策 126。
private struct IdleOverviewCard: View {
    /// 走势图最低高度,有富余时长到 `IdleCardLadder.chartMax`;nil = 这一档不画走势(窗口太矮)。
    let chartHeight: CGFloat?
    let showsArtists: Bool
    let onOpenArtist: (String) -> Void

    @ObservedObject private var hub = ListeningStatsHub.shared
    @ObservedObject private var localRecent = LastfmLocalRecentStore.shared
    @ObservedObject private var weekArtists = IdleWeekArtistsModel.shared
    @Environment(\.idlePreviewOverride) private var previewOverride
    @Environment(\.colorScheme) private var scheme

    private var stats: any ListeningStatsSource { hub.source ?? hub.lastfm }

    private static let sparkDays = 30
    /// 图顶留给最高点读数的高度。
    private static let peakLabelRoom: CGFloat = 16
    /// 走势图位(含图顶读数)最高这么高;比它低的那一截由走势和「你的常听」之间的空档吃掉。
    private static let chartMaxHeight = CGFloat(IdleCardLadder.chartMax) + peakLabelRoom
    /// 悬停在走势图第几天上(nil = 没悬停)。读数换到图下面那行说明里,不叠浮层。
    @State private var hoverIndex: Int?
    /// 吸附后那一天的点位(不是鼠标裸坐标),读数才会跟竖线对齐。
    @State private var hoverX: CGFloat?
    @State private var chartWidth: CGFloat = 0
    @State private var captionWidth: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                numbers(spacing: 34, compactTotal: false)
                numbers(spacing: 20, compactTotal: false)
                numbers(spacing: 18, compactTotal: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topTrailing) {
                if hub.bothConnected {
                    ListeningSourceBadge(service: stats.service, picksSource: true)
                }
            }
            if let chartHeight {
                trendArea(height: chartHeight)
            }
            // 走势图长到顶以后,再多的高度留在这里,「你的常听」贴卡底。两样都不画时不放:VStack 会给它也留一道间距。
            if chartHeight != nil || showsArtists {
                Spacer(minLength: 0)
            }
            let top = artists
            if showsArtists, !top.isEmpty {
                IdleWeekArtistsRow(entries: top, avatar: { stats.artistAvatar($0) }, links: weekArtists.links,
                                   onOpen: { onOpenArtist($0.name) })
                    .padding(.top, 4)
            }
        }
        // 本机数跟着停播页右列「播放记录」的 5 秒轮询刷新;这里只在切到本机数时先读一次。
        .task(id: localStats) {
            if localStats { localRecent.refresh() }
        }
        // 「近 7 天」变了(新收听、历史汇总建好、换了数据源)就让「你的常听」跟着重算;模型自己按版本 / TTL 挡重复。
        .task(id: WeekKey(service: stats.service, week: stats.lastSevenDaysCount)) {
            weekArtists.refresh(hub.source)
        }
        .contentShape(Rectangle())
        .contextMenu { if hub.bothConnected { ListeningSourceMenu() } }
    }

    private struct WeekKey: Equatable {
        let service: ListeningService
        let week: Int?
    }

    private var artists: [ListeningChartEntry] {
        guard !localStats, previewOverride?.hidesWeekArtists != true else { return [] }
        return weekArtists.top(for: stats)
    }

    // MARK: 三个数

    private func numbers(spacing: CGFloat, compactTotal: Bool) -> some View {
        HStack(alignment: .top, spacing: spacing) {
            if localStats {
                bigStat(count: localRecent.counts?.week, label: L10n.t("近 7 天"))
                bigStat(value: nil, label: L10n.t("累计"))
                bigStat(count: localRecent.counts?.today, label: L10n.t("今天"))
            } else {
                bigStat(text: weekValue.map { Self.grouped($0) + (stats.lastSevenDaysIsLowerBound ? "+" : "") }, label: weekLabel)
                bigStat(value: stats.overview?.total, label: compactTotal ? L10n.t("累计") : totalLabel)
                bigStat(value: stats.overview?.today, label: L10n.t("今天"), dim: true)
            }
        }
        .fixedSize()
    }

    private func bigStat(value: Int?, label: String, dim: Bool = false) -> some View {
        bigStat(text: value.map { Self.grouped($0) },
                label: Text(label).font(.system(size: 11)).foregroundStyle(.secondary), dim: dim)
    }

    /// 本机数那一格:标签后挂「本机」小标签;本机记录到了上限、窗口里可能更多时写成「200+」。
    private func bigStat(count: LastfmLocalRecent.Count?, label: String) -> some View {
        bigStat(text: count.map { Self.grouped($0.value) + ($0.atLeast ? "+" : "") },
                label: LastfmLocalStatLabel(text: label, font: .system(size: 11), alignment: .leading))
    }

    private func bigStat(text: String?, label: some View, dim: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            // 大号独立数值用比例字形:等宽会把每个数字撑成 0 的宽度。
            Text(text ?? "—")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(dim ? AnyShapeStyle(HierarchicalShapeStyle.secondary) : AnyShapeStyle(HierarchicalShapeStyle.primary))
            label
                .lineLimit(1)
        }
    }

    /// 读接口用不了时填本机数,判据同设置页统计卡、播放记录面板(`LastfmLocalRecent.source`)。
    private var localStats: Bool { stats.showsLocalFallback }

    // MARK: 数值

    /// 近 30 天每天一个点,正序。最后那个用 `overview.today` 盖掉桶里的值(「今天只有一个来源」)。
    private var series: [Int] {
        var s = IdleListeningStats.series(
            dailyCounts: stats.dailyCounts, endingAt: Date(), days: Self.sparkDays,
            dayKey: { LastfmStatsService.dayKey($0) })
        if let today = stats.overview?.today, !s.isEmpty { s[s.count - 1] = today }
        return s
    }

    /// 「近 7 天」的数值,跟旁边的环比同源;首次全量同步期间退回 API 值,那时环比本来也不显示。
    private var weekValue: Int? { stats.lastSevenDaysCount }

    /// 环比(整数百分比);同步中、没有按天计数、恰好持平时 nil。
    private var weekDeltaPercent: Int? {
        guard stats.hasDailyCounts, !stats.dailyFullSyncing,
              let d = IdleListeningStats.weekOverWeekDelta(
                dailyCounts: stats.dailyCounts, today: Date(),
                // 桶同步到昨天为止,今天这一格得靠 overview 的实时值,否则环比会把今天算成 0。
                todayCount: stats.overview?.today,
                dayKey: { LastfmStatsService.dayKey($0) })
        else { return nil }
        let pct = Int((d * 100).rounded())
        return pct == 0 ? nil : pct
    }

    /// 「近 7 天 · 较上周 [↓ 23%]」:百分比做成方向色小标签(降橙、升绿),「较上周 %@」按 %@ 拆成前后两段夹住它。
    private var weekLabel: some View {
        HStack(spacing: 0) {
            Text(L10n.t("近 7 天"))
            if let pct = weekDeltaPercent {
                let parts = L10n.t("较上周 %@").components(separatedBy: "%@")
                Text(" · " + (parts.first ?? ""))
                deltaPill(pct)
                if parts.count > 1, !parts[1].isEmpty { Text(parts[1]) }
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
    }

    private func deltaPill(_ pct: Int) -> some View {
        let dark = scheme == .dark
        let color = pct < 0
            ? (dark ? Color(red: 1.0, green: 0.624, blue: 0.271) : Color(red: 0.851, green: 0.451, blue: 0.102))
            : (dark ? Color(red: 0.353, green: 0.824, blue: 0.478) : Color(red: 0.184, green: 0.620, blue: 0.267))
        return HStack(spacing: 2) {
            Image(systemName: pct < 0 ? "arrow.down" : "arrow.up")
                .font(.system(size: 9, weight: .bold))
            Text("\(abs(pct))%")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
        .background(Capsule().fill(color.opacity(dark ? 0.16 : 0.12)))
        .fixedSize()
        .layoutPriority(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pct > 0 ? "+\(pct)%" : "\(pct)%")
    }

    private var totalLabel: String {
        let base = L10n.t("累计")
        guard stats.hasDailyCounts, !stats.dailyFullSyncing,
              let avg = IdleListeningStats.dailyAverage(dailyCounts: stats.dailyCounts)
        else { return base }
        return base + " · " + String(format: L10n.plural("日均 %1$@ · %2$@ 天", count: avg.days),
                                     "\(avg.average)", "\(avg.days)")
    }

    private static func grouped(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    // MARK: 走势

    /// 走势区。三种状态(首次同步中、有数据、还没数据)高度一致:图位 + 一行说明,数据到了原地换上,窗口不往下弹。
    @ViewBuilder private func trendArea(height: CGFloat) -> some View {
        if let note = syncNote {
            chartPlaceholder(height: height)
            Text(note)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        } else if !localStats, stats.hasDailyCounts, !series.isEmpty, series.contains(where: { $0 > 0 }) {
            trendChart(height: height)
            // 悬停时整行换成那一天的读数:换强调色加粗、水平跟到游标正下方,位置变化不做动画。
            Text(trendCaption)
                .font(.system(size: 11, weight: hoverIndex == nil ? .regular : .semibold))
                .foregroundStyle(hoverIndex == nil
                                 ? AnyShapeStyle(HierarchicalShapeStyle.tertiary)
                                 : AnyShapeStyle(Color.accentColor))
                .fixedSize()
                .background(GeometryReader { g in
                    Color.clear.preference(key: TrendCaptionWidthKey.self, value: g.size.width)
                })
                .onPreferenceChange(TrendCaptionWidthKey.self) { captionWidth = $0 }
                .offset(x: trendCaptionOffsetX)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(nil, value: hoverIndex)
        } else {
            // 已连接、但桶还没回来(或确实还没有记录):同样占住图位;说明行用一个空格撑行高。
            chartPlaceholder(height: height)
            Text(" ")
                .font(.system(size: 11))
                .lineLimit(1)
        }
    }

    /// 占位:图位 + 一条跟图里同款的基线,读得出「这里将来是一张图」。
    private func chartPlaceholder(height: CGFloat) -> some View {
        Color.clear
            .frame(minHeight: height + Self.peakLabelRoom, maxHeight: Self.chartMaxHeight)
            .layoutPriority(1)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.primary.opacity(0.10))
                    .frame(height: 1)
            }
    }

    /// 近 30 天走势:平滑面积 + 折线(单调三次插值,曲线不冲出数据的上下界),标出最高点和读数,
    /// 一条「30 天日均」虚线,「今天」端点用强调色小圆点。
    private func trendChart(height: CGFloat) -> some View {
        let s = series
        let peak = max(1, s.max() ?? 1)
        return GeometryReader { geo in
            plot(size: geo.size, series: s, peak: peak)
        }
        .frame(minHeight: height + Self.peakLabelRoom, maxHeight: Self.chartMaxHeight)
        .layoutPriority(1)
    }

    private func plot(size: CGSize, series s: [Int], peak: Int) -> some View {
        let inset: CGFloat = 7
        let w = size.width
        let h = size.height
        let top = Self.peakLabelRoom
        let n = max(1, s.count - 1)
        let usable = max(1, w - inset * 2)
        let y = { (v: Double) in h - (h - top - 3) * CGFloat(v) / CGFloat(peak) }
        let points = s.indices.map { CGPoint(x: inset + usable * CGFloat($0) / CGFloat(n), y: y(Double(s[$0]))) }
        let peakIndex = s.firstIndex(of: peak)
        let average = IdleListeningStats.windowAverage(s)
        let ring = Color(nsColor: .windowBackgroundColor)
        return ZStack(alignment: .topLeading) {
            Path {
                $0.move(to: CGPoint(x: 0, y: h))
                $0.addLine(to: CGPoint(x: w, y: h))
            }
            .stroke(Color.primary.opacity(0.10), lineWidth: 1)
            Self.smoothPath(points, closingAt: h)
                .fill(LinearGradient(
                    colors: [Color.accentColor.opacity(0.30), Color.accentColor.opacity(0.03)],
                    startPoint: .top, endPoint: .bottom))
            Self.smoothPath(points, closingAt: nil)
                .stroke(Color.accentColor.opacity(0.9),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            if let average {
                let ay = y(Double(average))
                Path {
                    $0.move(to: CGPoint(x: inset, y: ay))
                    $0.addLine(to: CGPoint(x: w - inset, y: ay))
                }
                .stroke(Color.primary.opacity(0.32), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                Text(String(format: L10n.t("30 天日均 %@"), Self.grouped(average)))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize()
                    .offset(x: inset + 2, y: min(ay + 3, h - 14))
            }
            if let hi = hoverIndex, points.indices.contains(hi) {
                Path {
                    $0.move(to: CGPoint(x: points[hi].x, y: top))
                    $0.addLine(to: CGPoint(x: points[hi].x, y: h))
                }
                .stroke(Color.primary.opacity(0.35), lineWidth: 1)
                dot(at: points[hi], ring: ring)
            }
            if let pi = peakIndex, points.indices.contains(pi), hoverIndex == nil {
                dot(at: points[pi], ring: ring, size: 7)
                Text(Self.grouped(peak))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .position(x: min(max(points[pi].x, 12), w - 12), y: points[pi].y - 10)
            }
            if let last = points.last {
                dot(at: last, ring: ring)
            }
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let p):
                let raw = (p.x - inset) / usable * CGFloat(n)
                let idx = min(max(0, Int(raw.rounded())), max(0, s.count - 1))
                hoverIndex = idx
                hoverX = inset + usable * CGFloat(idx) / CGFloat(n)
                chartWidth = w
            case .ended:
                hoverIndex = nil
                hoverX = nil
            }
        }
    }

    /// 图上的小圆点,同底色描边:压在折线上也分得清点和线。
    private func dot(at p: CGPoint, ring: Color, size: CGFloat = 8) -> some View {
        Circle()
            .fill(Color.accentColor)
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(ring, lineWidth: 2))
            .position(p)
    }

    /// 单调三次插值(Fritsch–Carlson)画平滑曲线:相邻两点之间不越过两端的值,0 那天不会被画到基线以下。
    /// `closingAt` 给出时连到那条基线、闭合成面积。
    static func smoothPath(_ pts: [CGPoint], closingAt baseline: CGFloat?) -> Path {
        var path = Path()
        guard let first = pts.first else { return path }
        if let baseline {
            path.move(to: CGPoint(x: first.x, y: baseline))
            path.addLine(to: first)
        } else {
            path.move(to: first)
        }
        let count = pts.count
        if count > 1 {
            var slopes = [CGFloat](repeating: 0, count: count - 1)
            for i in 0..<(count - 1) {
                let dx = pts[i + 1].x - pts[i].x
                slopes[i] = dx == 0 ? 0 : (pts[i + 1].y - pts[i].y) / dx
            }
            var tangents = [CGFloat](repeating: 0, count: count)
            tangents[0] = slopes[0]
            tangents[count - 1] = slopes[count - 2]
            if count > 2 {
                for i in 1..<(count - 1) {
                    tangents[i] = slopes[i - 1] * slopes[i] <= 0 ? 0 : (slopes[i - 1] + slopes[i]) / 2
                }
            }
            for i in 0..<(count - 1) where slopes[i] == 0 {
                tangents[i] = 0
                tangents[i + 1] = 0
            }
            for i in 0..<(count - 1) {
                let dx = (pts[i + 1].x - pts[i].x) / 3
                path.addCurve(to: pts[i + 1],
                              control1: CGPoint(x: pts[i].x + dx, y: pts[i].y + tangents[i] * dx),
                              control2: CGPoint(x: pts[i + 1].x - dx, y: pts[i + 1].y - tangents[i + 1] * dx))
            }
        }
        if let baseline, let last = pts.last {
            path.addLine(to: CGPoint(x: last.x, y: baseline))
            path.closeSubpath()
        }
        return path
    }

    /// 图下面那行说明。平时报口径与峰值(带日期);悬停时整行换成那一天的读数。
    private var trendCaption: String {
        let s = series
        let dates = IdleListeningStats.days(endingAt: Date(), days: Self.sparkDays)
        if let hi = hoverIndex, s.indices.contains(hi), dates.indices.contains(hi) {
            return String(format: L10n.plural("%1$@ · %2$@ 次", count: s[hi]),
                          Self.dayFormatter.string(from: dates[hi]), Self.grouped(s[hi]))
        }
        guard let peak = s.max(), peak > 0,
              let idx = s.firstIndex(of: peak), dates.indices.contains(idx)
        else { return "" }
        return String(format: L10n.t("近 %1$@ 天 · 最高 %2$@（%3$@）"),
                      "\(Self.sparkDays)", Self.grouped(peak),
                      Self.dayFormatter.string(from: dates[idx]))
    }

    /// 首次全量同步中要显示的那行说明(nil = 不需要占位)。dailySyncProgress 自己已经是格式化好的完整句子,别再包一层 format。
    private var syncNote: String? {
        if let pages = stats.historyBootstrapPages {
            return String(format: L10n.t("首次同步历史中（%1$@/%2$@ 页）"), "\(pages.page)", "\(pages.total)")
        }
        if stats.dailyFullSyncing {
            return stats.dailySyncProgress ?? L10n.t("正在同步历史")
        }
        return nil
    }

    /// 读数跟随游标的水平偏移:文字中心对准那一天的点,再钳进图宽。
    private var trendCaptionOffsetX: CGFloat {
        guard let hx = hoverX, chartWidth > 0, captionWidth > 0 else { return 0 }
        return min(max(0, hx - captionWidth / 2), max(0, chartWidth - captionWidth))
    }

    /// 跟 App 界面语言走(`L10n.locale`),不跟系统;按语言缓存,运行中切了界面语言也会换。
    private static var dayFormatterCache: (id: String, formatter: DateFormatter)?
    private static var dayFormatter: DateFormatter {
        let locale = L10n.locale
        if let cached = dayFormatterCache, cached.id == locale.identifier { return cached.formatter }
        let f = DateFormatter()
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate("Md")
        dayFormatterCache = (locale.identifier, f)
        return f
    }
}

/// 「你的常听 · 近 7 天」:几位歌手等分一排,各带头像、名字、次数。头像同歌手榜(数据源的 `artistAvatar`),
/// 没有时画首字母圆、颜色按名字恒定。悬停看合并进来的各种写法。
/// 点一位 = 在 Apple Music 打开歌手页(`onOpen`);右键同歌手榜那一行(`artistAppLinksMenu`),没有链接不弹。
private struct IdleWeekArtistsRow: View {
    let entries: [ListeningChartEntry]
    let avatar: (ListeningChartEntry) -> URL?
    let links: [String: ChartAppLinks]
    let onOpen: (ListeningChartEntry) -> Void

    @State private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
                .opacity(0.6)
            Text(L10n.t("你的常听") + " · " + L10n.t("近 7 天"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(alignment: .center, spacing: 12) {
                ForEach(entries, id: \.name) { entry in
                    cell(entry)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func cell(_ entry: ListeningChartEntry) -> some View {
        HStack(spacing: 9) {
            CachedImage(url: avatar(entry)) {
                ZStack {
                    LastfmStatsSection.stableColor(for: entry.name).opacity(0.65)
                    Text(String(entry.name.prefix(1)))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
            .frame(width: 34, height: 34)
            .clipShape(Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(String(format: L10n.t("%@ 次"), "\(entry.playcount)"))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(hovered == entry.name ? Color.primary.opacity(0.07) : .clear)
                .padding(.horizontal, -6)
                .padding(.vertical, -4))
        .contentShape(Rectangle())
        .onHover { inside in
            hovered = inside ? entry.name : (hovered == entry.name ? nil : hovered)
            if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        .onTapGesture { onOpen(entry) }
        .help(help(entry))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text(L10n.t("在 Apple Music 中打开")))
        .accessibilityAction { onOpen(entry) }
        .artistAppLinksMenu(links[entry.name], artist: entry.name)
    }

    /// 并了几种写法时悬停列出各写法,只有一种时说点了会怎样。
    private func help(_ entry: ListeningChartEntry) -> String {
        let names = entry.artistNames ?? [entry.name]
        return names.count > 1 ? names.joined(separator: " / ") : L10n.t("在 Apple Music 中打开")
    }
}

/// 走势图那行读数的宽度上报:读数要水平跟到游标下方并钳进图宽,得知道它自己多宽。
private struct TrendCaptionWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
