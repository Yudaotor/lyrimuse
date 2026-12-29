import SwiftUI
#if canImport(LyrimuseCore)
import LyrimuseCore
#endif

/// 实时活动点开后的卡片,三套样式。每次更新系统都把它按几种环境各画一遍存下来,扩展的 CPU 几乎都花在这里,加东西前先量指令数
/// (见 20 章决策 3)。菜单栏上点开的是锁屏那一份,系统灵动岛展开用的是 `DynamicIslandExpandedRegion`,两份都要(见 20 章决策 2)。
///
/// 扩展和主程序各编一遍,设置里的预览画的就是它。字号和 Core `LiveActivityCardMetrics`、`LiveActivityText.cardRanges` 一起改。
struct LiveActivityCard: View {
    let state: LiveActivityState
    let isStale: Bool

    var body: some View {
        let items = state.drawnItems(isStale: isStale)
        Group {
            switch state.cardStyle {
            case .classic: ClassicCard(parts: .init(state: state, items: items))
            case .list: ListCard(parts: .init(state: state, items: items))
            case .focus: FocusCard(parts: .init(state: state, items: items))
            }
        }
        // 菜单栏上的卡片按理想宽度收,不给就跟着歌词长短变窄。
        .frame(idealWidth: 376, maxWidth: .infinity, alignment: .leading)
        .padding(16)
        // 系统不理会给这张卡片定的底色,只能自己铺满。
        .background { if items.contains(.tint) { CoverTint(colors: state.tint) } }
    }
}

/// 各套样式共用的零件。
private struct CardParts {
    let state: LiveActivityState
    let items: LiveActivityCardItems

    func has(_ item: LiveActivityCardItems) -> Bool { items.contains(item) }
    var hasHeader: Bool { has(.cover) || has(.title) }

    /// 当前这一句,行是 App 按卡片宽分好的;带时刻的逐行变亮。
    func lyric(spacing: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array((state.full ?? [.init(text: state.displayLine)]).enumerated()), id: \.offset) { LiveActivitySweepRow(row: $1) }
        }
    }

    /// 空串 = 这首有副行、只是这一句没有:留一行空的,卡片不跟着一高一矮。
    @ViewBuilder var secondary: some View {
        if has(.secondary), let sub = state.sub {
            let sizes = LiveActivityCardMetrics.secondarySizes(state.cardStyle)
            let isWrapped = state.subRowCount > 1
            Text(sub.isEmpty ? " " : sub).font(.system(size: CGFloat(isWrapped ? sizes.wrapped : sizes.single), weight: .medium))
                .foregroundStyle(.white.opacity(0.62)).lineLimit(isWrapped ? 2 : 1).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 时间排在进度条下面。
    var stackedProgress: some View {
        VStack(spacing: 4) {
            bar
            if has(.times) {
                // 走时的字量一次尺寸就贵,放进 overlay 不参与外层排版。
                Color.clear.frame(height: 13)
                    .overlay(alignment: .leading) { elapsed.frame(width: 64, height: 13, alignment: .leading) }
                    .overlay(alignment: .trailing) { Text(clock(state.duration)) }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// 时间排在进度条两头,省一行高。
    var inlineProgress: some View {
        let width: CGFloat = state.duration >= 3600 ? 48 : 34
        return HStack(spacing: 8) {
            if has(.times) {
                Color.clear.frame(width: width, height: 13)
                    .overlay(alignment: .leading) { elapsed.frame(width: width, height: 13, alignment: .leading) }
            }
            bar
            if has(.times) { Text(clock(state.duration)).frame(width: width, alignment: .trailing) }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.white.opacity(0.6))
    }

    @ViewBuilder private var bar: some View {
        if state.songStart != nil, let range = state.progressInterval {
            ProgressView(timerInterval: range, countsDown: false, label: { EmptyView() }, currentValueLabel: { EmptyView() })
                .progressViewStyle(.linear).tint(.white)
        } else {
            ProgressView(value: min(max(state.position / state.duration, 0), 1)).progressViewStyle(.linear).tint(.white)
        }
    }

    @ViewBuilder private var elapsed: some View {
        if let start = state.songStart, state.progressInterval != nil {
            if let rate = state.rate {
                // 系统的走时文字只会一秒走一秒,倍速时会跟进度条对不上,换成倍速。
                Text(rate.formatted(.number.precision(.fractionLength(0...2))) + "×")
            } else if #available(macOS 15.0, *) {
                // `Text(timerInterval:)`、`Text(_:style: .timer)` 都比它贵。
                Text(TimeDataSource<Date>.durationOffset(to: start), format: .time(pattern: clockPattern))
            } else {
                Text(clock(state.position))
            }
        } else {
            Text(clock(state.position))
        }
    }

    private func clock(_ seconds: Double) -> String {
        Duration.seconds(max(0, seconds)).formatted(.time(pattern: clockPattern))
    }

    private var clockPattern: Duration.TimeFormatStyle.Pattern { state.duration >= 3600 ? .hourMinuteSecond : .minuteSecond }
}

/// 默认:封面和歌名在上,一句歌词,进度条。
private struct ClassicCard: View {
    let parts: CardParts

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if parts.hasHeader {
                HStack(spacing: 12) {
                    if parts.has(.cover) { LiveActivityCover(name: parts.state.art, side: 44) }
                    if parts.has(.title) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(parts.state.title).font(.headline).lineLimit(1)
                            Text(parts.state.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            if parts.has(.lyric) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(parts.state.displayLine).font(.title3.weight(.semibold)).lineLimit(2)
                    parts.secondary
                }
            }
            if parts.has(.progress) { parts.stackedProgress }
        }
    }
}

/// 歌词列表:前后几句一起显示。
private struct ListCard: View {
    let parts: CardParts

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if parts.hasHeader {
                HStack(spacing: 9) {
                    if parts.has(.cover) { LiveActivityCover(name: parts.state.art, side: 28) }
                    if parts.has(.title) {
                        Text("\(Text(parts.state.title).fontWeight(.semibold))  \(Text(parts.state.artist).foregroundStyle(.white.opacity(0.55)))")
                            .font(.system(size: 13)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
            if parts.has(.lyric) { list }
            if parts.has(.progress) { parts.inlineProgress }
        }
    }

    private var list: some View {
        let state = parts.state
        let before = state.before ?? [], after = state.after ?? []
        let layout = LiveActivityCardMetrics.listLayout(
            lines: state.listLines, lyricRows: state.full?.count ?? 1, secondaryRows: state.subRowCount,
            showsSecondary: parts.has(.secondary) && state.sub != nil, before: before.count, after: after.count)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(before.suffix(layout.before).enumerated()), id: \.offset) { neighbor($1, 0.32) }
            VStack(alignment: .leading, spacing: LiveActivityCardMetrics.listSecondarySpacing) {
                parts.lyric(spacing: 1).font(.system(size: CGFloat(LiveActivityCardMetrics.listLyricSize), weight: .bold))
                parts.secondary
            }
            .padding(.vertical, LiveActivityCardMetrics.listCurrentPadding)
            ForEach(Array(after.prefix(layout.after).enumerated()), id: \.offset) { neighbor($1, max(0.55 - Double($0) * 0.07, 0.3)) }
        }
        // 高度写死,换句时卡片不会一高一矮。
        .frame(maxWidth: .infinity, minHeight: layout.height, maxHeight: layout.height, alignment: .topLeading)
    }

    private func neighbor(_ text: String, _ opacity: Double) -> some View {
        Text(text).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(.white.opacity(opacity)).lineLimit(1)
            .frame(height: LiveActivityCardMetrics.listRowHeight)
    }
}

/// 大字歌词:只突出当前这一句。
private struct FocusCard: View {
    let parts: CardParts

    var body: some View {
        let state = parts.state
        VStack(alignment: .leading, spacing: 14) {
            if parts.has(.lyric) {
                let isLarge = (state.fullSize ?? 25) > 20
                VStack(alignment: .leading, spacing: 6) {
                    parts.lyric(spacing: isLarge ? 3 : 1).font(.system(size: isLarge ? 25 : 17, weight: .bold))
                    parts.secondary
                }
                // 按两行字留高,一行两行换着来时卡片不动。
                .frame(minHeight: parts.has(.secondary) && state.sub != nil ? 88 : 64, alignment: .leading)
            } else if parts.hasHeader {
                // 没有歌词时把歌名当大字,放最上面。
                HStack(spacing: 12) {
                    if parts.has(.cover) { LiveActivityCover(name: state.art, side: 44) }
                    if parts.has(.title) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(state.title).font(.system(size: 21, weight: .bold)).lineLimit(1)
                            Text(state.artist).font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            if parts.has(.progress) { parts.inlineProgress }
            if parts.has(.lyric), parts.hasHeader {
                HStack(spacing: 8) {
                    if parts.has(.cover) { LiveActivityCover(name: state.art, side: 22) }
                    if parts.has(.title) {
                        Text([state.title, state.artist].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

/// 封面配色:两个深色由 App 取好,这里只画一道渐变,不在扩展里模糊图。
private struct CoverTint: View {
    let colors: [Int]?

    var body: some View {
        let pair = (colors?.count ?? 0) >= 2 ? colors! : [0x2A2A2E, 0x151517]
        LinearGradient(colors: pair.map { hex in
            Color(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
        }, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
