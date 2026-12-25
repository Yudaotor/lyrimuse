import ActivityKit
import ImageIO
import SwiftUI
import WidgetKit
import os

private let log = Logger(subsystem: "me.yudaotor.lyrimuse", category: "live-activity-widget")

@main
struct LyricsActivityBundle: WidgetBundle {
    var body: some Widget { LyricsLiveActivity() }
}

struct LyricsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LyricsActivityAttributes.self) { context in
            let _ = log.debug("render stale=\(context.isStale)")
            Card(state: context.state, isStale: context.isStale)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) { Card(state: context.state, isStale: context.isStale) }
            } compactLeading: {
                Cover(name: context.state.art, side: 24).padding(.leading, 5).padding(.trailing, 1)
            } compactTrailing: {
                CompactText(state: context.state, isStale: context.isStale)
            } minimal: {
                Cover(name: context.state.art, side: 22)
            }
        }
    }
}

/// 胶囊右侧的字,最多两行。宽度写死:系统给这一侧的上限就是这么宽,跟着字数变宽变窄会把菜单栏上别的图标推来推去。
/// Core `LiveActivityText.rowWidth` 按同一个宽度断句,两处一起改。
private struct CompactText: View {
    let state: LiveActivityState
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: -1) {
            if isStale {
                Text(state.title).lineLimit(1)
            } else {
                ForEach(Array(state.rows.prefix(2).enumerated()), id: \.offset) { SweepRow(row: $1) }
            }
        }
        .font(.system(size: isStale || state.rows.count < 2 ? 12 : 10.2, weight: .semibold))
        .frame(width: 118, alignment: .leading)
        .padding(.leading, 3)
        .padding(.trailing, 8)
    }
}

/// 底色是淡的字,上面盖一条按时间走的进度条,再用同样的字遮住:变亮由系统推进,不用逐帧更新。
/// 字号写死、不用 `minimumScaleFactor`:遮罩那份字拿到的高度差一点点就会被单独缩小,两层字错开。
private struct SweepRow: View {
    let row: LiveActivityState.Row

    var body: some View {
        // 从右往左的句子以拉丁词开头时,`Text` 按头一个字母排成从左往右;前面加一个 RLM 定住,不占宽。
        let text = Text(row.rtl == true ? "\u{200F}" + row.text : row.text).lineLimit(1).fixedSize(horizontal: false, vertical: true)
        sweep(text)
    }

    /// 从右往左的句子从右边开始变亮。系统画存下来的实时活动时,按时间走的进度条不理会 `layoutDirection`,只能左右翻过来
    ///(见 20 章决策 9);先把方向定成从左往右,两边画出来才一样。
    private var bar: SweepBar { SweepBar(flipped: row.rtl == true) }

    @ViewBuilder private func sweep(_ text: some View) -> some View {
        if let start = row.start, let end = row.end, end > start {
            text.opacity(0.45).overlay(alignment: .leading) {
                ProgressView(timerInterval: start...end, countsDown: false, label: { EmptyView() }, currentValueLabel: { EmptyView() })
                    .modifier(bar).mask(alignment: .leading) { text }
            }
        } else if let progress = row.progress {
            text.opacity(0.45).overlay(alignment: .leading) {
                ProgressView(value: min(max(progress, 0), 1)).modifier(bar).mask(alignment: .leading) { text }
            }
        } else {
            text
        }
    }
}

private struct SweepBar: ViewModifier {
    let flipped: Bool

    func body(content: Content) -> some View {
        content.progressViewStyle(.linear).tint(.white).environment(\.layoutDirection, .leftToRight)
            .scaleEffect(x: flipped ? -1 : 1, y: 8)
    }
}

/// 点开后的卡片。每次更新系统都把它按几种环境各画一遍存下来,扩展的 CPU 几乎都花在这里,加东西前先量指令数
/// (见 20 章决策 3)。菜单栏上点开的是锁屏那一份,系统灵动岛展开用的是 `DynamicIslandExpandedRegion`,两份都要(见 20 章决策 2)。
private struct Card: View {
    let state: LiveActivityState
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Cover(name: state.art, side: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title).font(.headline).lineLimit(1)
                    Text(state.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            if !isStale {
                if !state.line.isEmpty { Text(state.line).font(.title3.weight(.semibold)).lineLimit(2) }
                if state.duration > 0 { progress }
            }
        }
        // 菜单栏上的卡片按理想宽度收,不给就跟着歌词长短变窄。
        .frame(idealWidth: 376, maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    private var progress: some View {
        VStack(spacing: 4) {
            if let start = state.songStart, let range = state.progressInterval {
                ProgressView(timerInterval: range, countsDown: false, label: { EmptyView() }, currentValueLabel: { EmptyView() })
                    .progressViewStyle(.linear).tint(.white)
                if let rate = state.rate {
                    // 系统的走时文字只会一秒走一秒,倍速时会跟进度条对不上,换成倍速。
                    times { Text(rate.formatted(.number.precision(.fractionLength(0...2))) + "×") }
                } else {
                    // `Text(timerInterval:)`、`Text(_:style: .timer)` 都比它贵。
                    times { Text(TimeDataSource<Date>.durationOffset(to: start), format: .time(pattern: clockPattern)) }
                }
            } else {
                ProgressView(value: min(max(state.position / state.duration, 0), 1)).progressViewStyle(.linear).tint(.white)
                times { Text(clock(state.position)) }
            }
        }
    }

    private func times(@ViewBuilder elapsed: () -> some View) -> some View {
        // 走时的字量一次尺寸就贵,放进 overlay 不参与外层排版。
        Color.clear.frame(height: 13)
            .overlay(alignment: .leading) { elapsed().frame(width: 64, height: 13, alignment: .leading) }
            .overlay(alignment: .trailing) { Text(clock(state.duration)) }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
    }

    private func clock(_ seconds: Double) -> String {
        Duration.seconds(max(0, seconds)).formatted(.time(pattern: clockPattern))
    }

    private var clockPattern: Duration.TimeFormatStyle.Pattern { state.duration >= 3600 ? .hourMinuteSecond : .minuteSecond }
}

private struct Cover: View {
    let name: String?
    let side: CGFloat

    var body: some View {
        Group {
            if let image = load() {
                Image(decorative: image, scale: 2).resizable().scaledToFill()
            } else {
                ZStack {
                    Color.gray.opacity(0.4)
                    Image(systemName: "music.note").font(.system(size: side * 0.5))
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side / 5))
    }

    /// 每次更新要画好几遍,图只解一次。
    @MainActor private static var cached: (name: String, image: CGImage)?

    /// 沙盒里 `NSHomeDirectory()` 是容器目录,真实主目录要从用户记录里取。
    @MainActor private func load() -> CGImage? {
        guard let name, !name.contains("/"), let home = getpwuid(getuid())?.pointee.pw_dir else { return nil }
        let directory = URL(fileURLWithPath: String(cString: home)).appendingPathComponent(LiveActivityState.artworkDirectory)
        if let cached = Self.cached, cached.name == name { return cached.image }
        guard let source = CGImageSourceCreateWithURL(directory.appendingPathComponent(name) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        Self.cached = (name, image)
        return image
    }
}
