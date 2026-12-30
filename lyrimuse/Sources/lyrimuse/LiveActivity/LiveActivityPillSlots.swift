import SwiftUI
#if canImport(LyrimuseCore)
import LyrimuseCore
#endif

// 实时活动的画法:自选左右内容的胶囊(`LiveActivityPillSides`)。三种样式的画法在 `LiveActivityPillViews.swift`。

/// 自选组合里的一侧。
struct LiveActivityPillSlot: View {
    let state: LiveActivityState
    let isStale: Bool
    let sides: LiveActivityPillSides
    let side: LiveActivityPillSides.Side

    private var content: LiveActivityPillContent { sides[side] }

    var body: some View {
        let inset = LiveActivityPillMetrics.insets(content, side)
        slot.padding(.leading, inset.leading).padding(.trailing, inset.trailing)
    }

    @ViewBuilder private var slot: some View {
        switch content {
        case .none: EmptyView()
        case .cover: LiveActivityCover(name: state.art, side: LiveActivityPillMetrics.coverSide)
        case .wave: LiveActivityWave(wave: state.wave ?? .init(), isStale: isStale)
        case .lyrics, .lyricsAndSecondary: text { lyrics }
        case .titleAndArtist: text { title }
        case .remaining, .elapsed:
            time.font(.system(size: 12, weight: .semibold)).monospacedDigit().lineLimit(1)
                .environment(\.locale, LiveActivityClock.locale)
                // 系统画走着的时间会占满整个框,字在框里靠哪边只听这一项;停着的时间按字宽,听下面的 alignment。两处一致,暂停才不挪。
                .multilineTextAlignment(side == .leading ? .leading : .trailing)
                .frame(width: LiveActivityPillMetrics.timeWidth(duration: max(state.duration, state.position)),
                       alignment: side == .leading ? .leading : .trailing)
        }
    }

    private func text(@ViewBuilder _ content: () -> some View) -> some View {
        content().frame(width: CGFloat(state.pillTextWidth), alignment: .leading)
    }

    @ViewBuilder private var lyrics: some View {
        if isStale {
            Text(state.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
        } else if state.line.isEmpty, sides.contains(.titleAndArtist) {
            // 这首没有歌词,字里只有歌名和歌手,另一侧已经写着了。
            Text(verbatim: "•••").font(.system(size: 12, weight: .semibold))
        } else if let sub = state.pillSub, let row = state.rows.first {
            VStack(alignment: .leading, spacing: 0) {
                LiveActivitySweepRow(row: row).font(.system(size: row.small == true ? 10.2 : 12, weight: .semibold)).frame(height: 15)
                secondary(sub)
            }
        } else {
            VStack(alignment: .leading, spacing: -1) {
                ForEach(Array(state.rows.prefix(2).enumerated()), id: \.offset) { LiveActivitySweepRow(row: $1) }
            }
            .font(.system(size: state.rows.count < 2 && state.rows.first?.small != true ? 12 : 10.2, weight: .semibold))
        }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(state.title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            if !state.artist.isEmpty { secondary(state.artist) }
        }
    }

    private func secondary(_ text: String) -> some View {
        Text(text.isEmpty ? " " : text).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
    }

    @ViewBuilder private var time: some View {
        let isRemaining = content == .remaining
        if isRemaining ? state.duration <= 0 : state.duration <= 0 && state.songStart == nil && state.position <= 0 {
            Text(verbatim: "–:––").foregroundStyle(.white.opacity(0.65))
        } else if let start = state.songStart, !isStale {
            if let rate = state.rate {
                // 走时文字只会一秒走一秒,倍速时对不上,换成倍速,同卡片。
                Text(rate.formatted(.number.precision(.fractionLength(0...2)).locale(LiveActivityClock.locale)) + "×")
            } else if #available(macOS 15.0, *) {
                Text(TimeDataSource<Date>.durationOffset(to: isRemaining ? start.addingTimeInterval(state.duration) : start),
                     format: LiveActivityClock.format(duration: state.duration))
            } else {
                still
            }
        } else {
            still
        }
    }

    private var still: some View {
        let seconds = content == .remaining ? min(state.position - state.duration, 0) : state.position
        return Text(Duration.seconds(seconds).formatted(LiveActivityClock.format(duration: state.duration)))
    }
}

private enum LiveActivityClock {
    /// 数字和标点固定一种写法:有的界面语言用自己的数字,宽度不一样,音浪的字体也不认。
    static let locale = Locale(identifier: "en_US_POSIX")

    static func format(duration: Double) -> Duration.TimeFormatStyle {
        .init(pattern: duration >= 3600 ? .hourMinuteSecond(padHourToLength: 1) : .minuteSecond(padMinuteToLength: 1), locale: locale)
    }
}

/// 音浪用的字体,`LiveActivity/make-wave-fonts.py` 生成,放在扩展的 Resources 里。
enum LiveActivityWaveFont {
    static let loud = "LyrimuseWave"
    static let soft = "LyrimuseWaveSoft"
}

private struct LiveActivityWaveMovesKey: EnvironmentKey {
    static let defaultValue = true
}

private struct LiveActivityWaveStandInKey: EnvironmentKey {
    static let defaultValue: ((LiveActivityState.Wave) -> AnyView)? = nil
}

extension EnvironmentValues {
    /// 设置里的预览看不见时停住,缩略图一直不动。
    var liveActivityWaveMoves: Bool {
        get { self[LiveActivityWaveMovesKey.self] }
        set { self[LiveActivityWaveMovesKey.self] = newValue }
    }

    /// 设置里的预览换一种画法:计时文字在普通窗口里每走一格都要整窗重新排版。
    var liveActivityWaveStandIn: ((LiveActivityState.Wave) -> AnyView)? {
        get { self[LiveActivityWaveStandInKey.self] }
        set { self[LiveActivityWaveStandInKey.self] = newValue }
    }
}

/// 音浪:一段带十分之一秒的计时文字,字体把数字换成一帧音浪,由系统自己往前走,不用更新。几层各错开一点叠着,动得更顺。
/// 尺寸写死,不能用 `fixedSize()`:系统按计时文字可能有多长量宽,得到无穷大,每次重画都报错。
struct LiveActivityWave: View {
    let wave: LiveActivityState.Wave
    let isStale: Bool
    @Environment(\.liveActivityWaveMoves) private var moves
    @Environment(\.liveActivityWaveStandIn) private var standIn

    private static let height = LiveActivityPillMetrics.waveHeight
    /// 越往后越淡,看着像一根条带着残影。
    static let opacities = [1, 0.5, 0.34]

    /// 第几层往后错开多少秒。
    static func delay(_ index: Int, of layers: Int) -> Double { Double(index) / Double(10 * layers) }

    static func color(_ tint: Int?) -> Color {
        tint.map { Color(red: Double($0 >> 16 & 255) / 255, green: Double($0 >> 8 & 255) / 255, blue: Double($0 & 255) / 255) } ?? .white
    }

    var body: some View {
        content
            .foregroundStyle(Self.color(wave.tint))
            .frame(width: LiveActivityPillMetrics.waveWidth, height: Self.height)
    }

    @ViewBuilder private var content: some View {
        let layers = isStale || !moves ? 0 : wave.movingLayers
        if wave.paused == true {
            bars(Array(repeating: 0, count: LiveActivityPillMetrics.waveBars))
        } else if layers > 0, let standIn {
            standIn(wave)
        } else if layers > 0, #available(macOS 15.0, *) {
            ZStack {
                ForEach(0..<layers, id: \.self) { frame(delay: Self.delay($0, of: layers)).opacity(Self.opacities[$0]) }
            }
            .environment(\.locale, LiveActivityClock.locale)
        } else {
            bars([0.45, 1, 0.6, 0.85, 0.5, 0.7])
        }
    }

    /// 起点取整分,再新画一遍时接着原来的相位;往前挪一分钟,时间总是正的。
    private var origin: Date { Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.down) * 60 - 60) }

    @available(macOS 15.0, *)
    private func frame(delay: Double) -> some View {
        Text(TimeDataSource<Date>.durationOffset(to: origin.addingTimeInterval(-delay)),
             format: .time(pattern: .minuteSecond(padMinuteToLength: 1, fractionalSecondsLength: 1, roundFractionalSeconds: .down))
                 .locale(LiveActivityClock.locale))
            .font(.custom(wave.soft == true ? LiveActivityWaveFont.soft : LiveActivityWaveFont.loud, size: Self.height))
            .lineLimit(1)
            .frame(width: LiveActivityPillMetrics.waveWidth, height: Self.height, alignment: .leading)
    }

    private func bars(_ heights: [Double]) -> some View {
        HStack(spacing: LiveActivityPillMetrics.waveGap) {
            ForEach(Array(heights.enumerated()), id: \.offset) {
                Capsule().frame(width: LiveActivityPillMetrics.waveBarWidth, height: max(LiveActivityPillMetrics.waveBarWidth, Self.height * $1))
            }
        }
    }
}
