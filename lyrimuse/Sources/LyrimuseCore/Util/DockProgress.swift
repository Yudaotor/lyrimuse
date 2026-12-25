import Foundation

/// Dock 图标底部那条播放进度(14 章决策 373):此刻画多长、画不画、多久之后再来看一次。
///
/// 只记画到哪一格、给出下一步,不碰界面:画和定时器在 App 一侧(`Settings/DockProgressController.swift`)。
/// 播放位置和总时长由调用方给,跟别的进度条同一份(`ProgressAnchor`)。
public struct DockProgress: Equatable, Sendable {
    /// 进度条在 128pt 图块里的几何。图标的圆角方块占 824/1024,底边离图块底约 12.5pt,这条压在底边上。
    public enum Layout {
        public static let tileSide: Double = 128
        public static let barX: Double = 13
        public static let barY: Double = 7
        public static let barWidth: Double = 102
        public static let barHeight: Double = 13
        /// 填充离底槽外沿多远。
        public static let padding: Double = 2.5

        public static var fillHeight: Double { barHeight - 2 * padding }
        public static var fillMaxWidth: Double { barWidth - 2 * padding }

        /// 第 `step` 格时填充多宽。最短是一个圆点,不画出压扁的圆角。
        public static func fillWidth(step: Int) -> Double {
            fillHeight + Double(min(max(step, 0), DockProgress.steps)) * DockProgress.pointsPerStep
        }
    }

    /// 整首歌分成几格,一格 1pt。Dock 图标通常画在 32～80pt,一格在屏幕上不到一个像素。
    public static let steps = Int(Layout.fillMaxWidth - Layout.fillHeight)
    static var pointsPerStep: Double { (Layout.fillMaxWidth - Layout.fillHeight) / Double(steps) }
    /// 低电量模式下几格才画一次。
    public static let lowPowerStride = 4
    /// 换歌、换播放器时位置和时长会空一小会儿,空满这么久才撤掉,中间不闪回原图标。
    public static let blankGrace: TimeInterval = 0.6
    /// 两次定时至少隔这么久,很短的曲目不会每秒画好多次。
    public static let minimumWake: TimeInterval = 0.25

    public struct Input: Equatable, Sendable {
        /// 有歌在放或暂停着。
        public var hasTrack: Bool
        public var isPlaying: Bool
        public var positionMs: Int?
        /// 拿不到(直播、电台)是 nil 或 0。
        public var durationMs: Int?
        public var rate: Double
        /// 锁屏、熄屏、屏保:画了也没人看见。
        public var isHidden: Bool
        public var isLowPower: Bool

        public init(hasTrack: Bool, isPlaying: Bool, positionMs: Int?, durationMs: Int?, rate: Double,
                    isHidden: Bool = false, isLowPower: Bool = false) {
            self.hasTrack = hasTrack
            self.isPlaying = isPlaying
            self.positionMs = positionMs
            self.durationMs = durationMs
            self.rate = rate
            self.isHidden = isHidden
            self.isLowPower = isLowPower
        }
    }

    public enum Change: Equatable, Sendable {
        case none
        /// 画到第几格。
        case draw(Int)
        /// 撤掉进度条,恢复原来的图标。
        case remove
    }

    public struct Update: Equatable, Sendable {
        public let change: Change
        /// 多少秒后再算一次,nil = 不用定时。
        public let wakeAfter: TimeInterval?

        public init(change: Change, wakeAfter: TimeInterval?) {
            self.change = change
            self.wakeAfter = wakeAfter
        }
    }

    /// 图标上此刻画到第几格,nil 是没画。
    public private(set) var shown: Int?
    private var blankSince: Date?

    public init() {}

    public mutating func update(_ input: Input, now: Date) -> Update {
        // 看不见时图标上原来是什么就留着什么,也不定时;恢复可见时调用方再算一次。
        guard !input.isHidden else { return Update(change: .none, wakeAfter: nil) }
        let stride = input.isLowPower ? Self.lowPowerStride : 1
        guard let position = input.positionMs, let step = Self.step(for: input, stride: stride) else {
            guard shown != nil else {
                blankSince = nil
                return Update(change: .none, wakeAfter: nil)
            }
            let since = blankSince ?? now
            blankSince = since
            let left = Self.blankGrace - now.timeIntervalSince(since)
            guard left <= 0 else { return Update(change: .none, wakeAfter: min(left, Self.blankGrace)) }
            shown = nil
            blankSince = nil
            return Update(change: .remove, wakeAfter: nil)
        }
        blankSince = nil
        let change: Change = step == shown ? .none : .draw(step)
        shown = step
        return Update(change: change, wakeAfter: Self.wake(for: input, positionMs: position, step: step, stride: stride))
    }

    /// 开关关掉、Dock 图标不在了:当场撤,不等宽限。
    public mutating func stop() -> Change {
        defer { self = DockProgress() }
        return shown == nil ? .none : .remove
    }

    private static func step(for input: Input, stride: Int) -> Int? {
        guard input.hasTrack, let position = input.positionMs, let duration = input.durationMs, duration > 0 else { return nil }
        let fraction = min(max(Double(position) / Double(duration), 0), 1)
        guard fraction < 1 else { return steps }
        return Int(fraction * Double(steps)) / stride * stride
    }

    private static func wake(for input: Input, positionMs: Int, step: Int, stride: Int) -> TimeInterval? {
        guard input.isPlaying, input.rate > 0, step < steps, let duration = input.durationMs else { return nil }
        let nextMs = Double(min(step + stride, steps)) / Double(steps) * Double(duration)
        return max(minimumWake, (nextMs - Double(positionMs)) / 1000 / input.rate)
    }
}

/// 自家 Dock 图块上画什么:节日图标和播放进度条共用一个图块,谁在上面、谁撤掉之后露出什么都在这里判。
///
/// 系统只留最后设的那一样:设 `applicationIconImage` 会顶掉自绘的图块内容,清掉自绘内容露出的是包里的原图标,不是之前设的
/// 节日图。所以有进度条时节日图由进度条那份自绘内容当底图画,撤掉进度条时要把节日图重新设一次。
/// 两样都没用过时不给任何动作,图标由 Dock 自己画、跟随系统的图标样式。见 14 章决策 373。
public struct DockTileLayers: Equatable, Sendable {
    public enum Op: Equatable, Sendable {
        /// 设 `applicationIconImage`,nil 是还原。
        case setIcon(SeasonalEasterEgg.Festival?)
        /// 装上(或重画)进度条那份自绘内容,底图是这个节日的图,nil 用原图标。
        case showOverlay(base: SeasonalEasterEgg.Festival?)
        /// 清掉自绘内容。
        case removeOverlay
    }

    /// `applicationIconImage` 里此刻是哪个节日的图。
    public private(set) var icon: SeasonalEasterEgg.Festival?
    public private(set) var overlayShown = false
    private var overlayBase: SeasonalEasterEgg.Festival?

    public init() {}

    public mutating func update(festival: SeasonalEasterEgg.Festival?, overlay: Bool) -> Op? {
        if overlay {
            guard !overlayShown || overlayBase != festival else { return nil }
            overlayShown = true
            overlayBase = festival
            return .showOverlay(base: festival)
        }
        let wasShown = overlayShown
        overlayShown = false
        overlayBase = nil
        guard wasShown || festival != icon else { return nil }
        // 设节日图、还原成 nil 都会连自绘内容一起顶掉。
        guard festival != nil || icon != nil else { return .removeOverlay }
        icon = festival
        return .setIcon(festival)
    }

    /// 「在 Dock 中显示」从关变开:系统给的是一块新图块,换过的要再设一次。
    public func tileAppeared() -> Op? {
        if overlayShown { return .showOverlay(base: overlayBase) }
        return icon.map { .setIcon($0) }
    }
}
