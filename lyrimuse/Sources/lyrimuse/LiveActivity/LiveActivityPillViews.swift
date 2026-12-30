import SwiftUI
#if canImport(LyrimuseCore)
import LyrimuseCore
#endif

// 实时活动的画法:菜单栏胶囊和两边都用的零件。扩展和主程序各编一遍(`LiveActivity/build.sh`),主程序拿它画设置里的预览。

/// 胶囊左侧:加宽那种两侧都是字,其余放封面;自选的组合另画(`LiveActivityPillSlots.swift`)。
struct LiveActivityPillLeading: View {
    let state: LiveActivityState
    let isStale: Bool

    var body: some View {
        if let sides = state.drawnPillSides(isStale: isStale) {
            LiveActivityPillSlot(state: state, isStale: isStale, sides: sides, side: .leading)
        } else if state.pillStyle == .wide, !isStale {
            WideRows(state: state, isLeading: true).padding(.leading, 10).padding(.trailing, 3)
        } else {
            LiveActivityCover(name: state.art, side: 24).padding(.leading, 5).padding(.trailing, 1)
        }
    }
}

struct LiveActivityPillTrailing: View {
    let state: LiveActivityState
    let isStale: Bool

    var body: some View {
        if let sides = state.drawnPillSides(isStale: isStale) {
            LiveActivityPillSlot(state: state, isStale: isStale, sides: sides, side: .trailing)
        } else if isStale {
            CompactText(state: state, isStale: true)
        } else if state.pillStyle == .wide {
            // 左边放得下时右边也照样占着:整枚一会儿宽一会儿窄,会把菜单栏上别的图标推来推去。
            WideRows(state: state, isLeading: false).padding(.leading, 3).padding(.trailing, 10)
        } else if state.pillStyle == .lyricsAndSecondary, let sub = state.pillSub, let row = state.rows.first {
            VStack(alignment: .leading, spacing: 0) {
                LiveActivitySweepRow(row: row).font(.system(size: row.small == true ? 10.2 : 12, weight: .semibold))
                    .frame(height: 15)
                Text(sub.isEmpty ? " " : sub).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
            }
            .frame(width: CGFloat(state.pillTextWidth), alignment: .leading)
            .padding(.leading, 3)
            .padding(.trailing, 8)
        } else {
            CompactText(state: state, isStale: false)
        }
    }
}

/// 加宽的胶囊:两行以内左右各一行,再多就换小一号的字、左边先排两行。字号和 Core `LiveActivityText.wideSmallSize` 一起改。
private struct WideRows: View {
    let state: LiveActivityState
    let isLeading: Bool

    var body: some View {
        let isSmall = state.rows.count > 2
        let split = isSmall ? 2 : 1
        // 从右往左的句子先看右边。
        let isFirst = state.rows.count > 1 && state.rows[0].rtl == true ? !isLeading : isLeading
        let rows = isFirst ? state.rows.prefix(split) : state.rows.dropFirst(split).prefix(2)
        VStack(alignment: .leading, spacing: -1) {
            ForEach(Array(rows.enumerated()), id: \.offset) { LiveActivitySweepRow(row: $1) }
            // 没有字的一侧也要有东西可排,宽度才留得住。
            if rows.isEmpty { Text(verbatim: " ") }
        }
        .font(.system(size: isSmall || state.rows.first?.small == true ? 10.8 : 12, weight: .semibold))
        .frame(width: CGFloat(state.pillTextWidth), alignment: .leading)
    }
}

/// 胶囊右侧的字,最多两行。宽度跟着设置走、不跟着字数走:一会儿宽一会儿窄会把菜单栏上别的图标推来推去。
/// Core `LiveActivityText` 按同一个 `pillTextWidth` 断句。
private struct CompactText: View {
    let state: LiveActivityState
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: -1) {
            if isStale {
                Text(state.title).lineLimit(1)
            } else {
                ForEach(Array(state.rows.prefix(2).enumerated()), id: \.offset) { LiveActivitySweepRow(row: $1) }
            }
        }
        .font(.system(size: isStale || (state.rows.count < 2 && state.rows.first?.small != true) ? 12 : 10.2, weight: .semibold))
        .frame(width: CGFloat(state.pillTextWidth), alignment: .leading)
        .padding(.leading, 3)
        .padding(.trailing, 8)
    }
}

/// 底色是淡的字,上面盖一条按时间走的进度条,再用同样的字遮住:变亮由系统推进,不用逐帧更新。
/// 字号写死、不用 `minimumScaleFactor`:遮罩那份字拿到的高度差一点点就会被单独缩小,两层字错开。
struct LiveActivitySweepRow: View {
    let row: LiveActivityState.Row

    var body: some View {
        let text = Text(row.displayText).lineLimit(1).fixedSize(horizontal: false, vertical: true)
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

private struct LiveActivityCoverImageKey: EnvironmentKey {
    static let defaultValue: CGImage? = nil
}

extension EnvironmentValues {
    /// 设置里的预览手里就有图,不经过封面文件。
    var liveActivityCoverImage: CGImage? {
        get { self[LiveActivityCoverImageKey.self] }
        set { self[LiveActivityCoverImageKey.self] = newValue }
    }
}

struct LiveActivityCover: View {
    let name: String?
    let side: CGFloat
    @Environment(\.liveActivityCoverImage) private var given

    var body: some View {
        Group {
            if let image = given ?? load() {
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
