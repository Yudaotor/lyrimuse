import ActivityKit
import AppKit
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
                Cover(name: context.state.artSmall, side: 24).padding(.leading, 5).padding(.trailing, 1)
            } compactTrailing: {
                CompactText(state: context.state, isStale: context.isStale)
            } minimal: {
                Cover(name: context.state.artSmall, side: 22)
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
        .font(.system(size: 12, weight: .semibold))
        .frame(width: 118, alignment: .leading)
        .padding(.leading, 3)
        .padding(.trailing, 8)
    }
}

/// 底色是淡的字,上面盖一条按时间走的进度条,再用同样的字遮住:变亮由系统推进,不用逐帧更新。
private struct SweepRow: View {
    let row: LiveActivityState.Row

    var body: some View {
        let text = Text(row.text).lineLimit(1).minimumScaleFactor(0.85)
        if let start = row.start, let end = row.end, end > start {
            text.opacity(0.45).overlay(alignment: .leading) {
                ProgressView(timerInterval: start...end, countsDown: false, label: { EmptyView() }, currentValueLabel: { EmptyView() })
                    .modifier(SweepBar()).mask(alignment: .leading) { text }
            }
        } else if let progress = row.progress {
            text.opacity(0.45).overlay(alignment: .leading) {
                ProgressView(value: min(max(progress, 0), 1)).modifier(SweepBar()).mask(alignment: .leading) { text }
            }
        } else {
            text
        }
    }
}

private struct SweepBar: ViewModifier {
    func body(content: Content) -> some View {
        content.progressViewStyle(.linear).tint(.white).scaleEffect(y: 8)
    }
}

/// 点开后的卡片。每次更新系统都整张重画,保持简单:加一层动效,扩展的 CPU 就会成倍涨。
private struct Card: View {
    let state: LiveActivityState
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Cover(name: state.artLarge, side: 44)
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
        .padding(16)
    }

    private var progress: some View {
        VStack(spacing: 4) {
            if let start = state.songStart {
                let range = start...start.addingTimeInterval(state.duration)
                ProgressView(timerInterval: range, countsDown: false, label: { EmptyView() }, currentValueLabel: { EmptyView() })
                    .progressViewStyle(.linear).tint(.white)
                times { Text(timerInterval: range, countsDown: false) }
            } else {
                ProgressView(value: min(max(state.position / state.duration, 0), 1)).progressViewStyle(.linear).tint(.white)
                times { Text(clock(state.position)) }
            }
        }
    }

    private func times(@ViewBuilder elapsed: () -> some View) -> some View {
        HStack {
            elapsed().frame(maxWidth: .infinity, alignment: .leading)
            Text(clock(state.duration)).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
    }

    private func clock(_ seconds: Double) -> String {
        Duration.seconds(max(0, seconds)).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

private struct Cover: View {
    let name: String?
    let side: CGFloat

    var body: some View {
        Group {
            if let image = load() {
                Image(nsImage: image).resizable().scaledToFill()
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

    /// 沙盒里 `NSHomeDirectory()` 是容器目录,真实主目录要从用户记录里取。
    private func load() -> NSImage? {
        guard let name, !name.contains("/"), let home = getpwuid(getuid())?.pointee.pw_dir else { return nil }
        let directory = URL(fileURLWithPath: String(cString: home)).appendingPathComponent(LiveActivityState.artworkDirectory)
        return (try? Data(contentsOf: directory.appendingPathComponent(name))).flatMap(NSImage.init(data:))
    }
}
