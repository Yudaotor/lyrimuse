import Foundation

/// 触控栏歌词的自动展开 / 收起(设置 › 歌词显示 › 触控栏 › 行为,四个开关默认都关,见 17 章决策 45、59)。
///
/// 只在情况变了的那一刻判一次:开始播放、暂停满所选时长(`Options.pauseCollapseDelaySecs`)、这首确认没有歌词、之后又有了。不按此刻的状态
/// 一直压着 —— 手动展开 / 收起之后保持原样,等下一次变化。展开会占掉前台 App 自己的触控栏按钮,所以:
/// - 自动收起的(暂停、没歌词)在原因解除时自动展开回来;
/// - 手动收起的,只有「开始播放时自动展开」在下一次真正开始播放时才展开;播放中自然换歌不展开;
/// - 停不到 `resumeDebounceMs` 就又放起来的(切歌、缓冲那一下)不算开始播放;
/// - 「开始播放时自动展开」等 `settleExpandDelayMs` 再确认一次还在放歌才展开:App 刚启动时可能先把播客当成在放歌,
///   过一会儿才认出不是歌;认出来要多久不固定(实测 1.4 秒到 8.9 秒),所以这样展开后的 `provisionalExpandMs` 里
///   一旦判定没在放歌,当场收回去,不等「暂停时自动收起」(17 章决策 49)。
///
/// 「输入时收起」:键盘焦点进了输入框就收起,露出前台 App 自己的触控栏(输入法候选、输入建议);离开时只把自己收的展开回来,
/// 这时正暂停着(开着「暂停时自动收起」)或这首没歌词(开着「无歌词时收起」)的改记成那个原因、不展开。焦点在输入框里期间,
/// 别的原因要展开的(开始播放、继续播放、有了歌词)先压着,改记成因为输入收着,离开时再展开。
///
/// 控制器每次播放状态变了调 `update`,暂停满时长调 `pauseDelayElapsed`,焦点进出输入框调 `typingChanged`,看到不是自己
/// 发起的展开 / 收起时调 `userChangedVisibility`;返回的动作照做。
public struct TouchBarAutoPresent: Equatable, Sendable {
    public struct Options: Equatable, Sendable {
        /// 开始播放时自动展开。
        public var expandOnPlay: Bool
        /// 暂停时自动收起(暂停满 `pauseCollapseDelaySecs`),继续播放时展开回来。
        public var collapseWhenPaused: Bool
        /// 暂停多久收起(秒),取 `pauseCollapseDelayChoices` 里的一档;别的值按默认那一档(`pauseCollapseDelayMs(secs:)`)。
        public var pauseCollapseDelaySecs: Int
        /// 纯音乐 / 无歌词时收起(判据 `NoLyricsAutoHide.lacksLyrics`),之后有歌词时展开回来。
        public var collapseWhenNoLyrics: Bool
        /// 键盘焦点在输入框里时收起,离开时展开回来。
        public var collapseWhileTyping: Bool

        public init(expandOnPlay: Bool, collapseWhenPaused: Bool, collapseWhenNoLyrics: Bool,
                    collapseWhileTyping: Bool = false,
                    pauseCollapseDelaySecs: Int = TouchBarAutoPresent.defaultPauseCollapseDelaySecs) {
            self.expandOnPlay = expandOnPlay
            self.collapseWhenPaused = collapseWhenPaused
            self.pauseCollapseDelaySecs = pauseCollapseDelaySecs
            self.collapseWhenNoLyrics = collapseWhenNoLyrics
            self.collapseWhileTyping = collapseWhileTyping
        }
    }

    public enum Action: Equatable, Sendable {
        case none
        case expand
        case collapse
        /// 开始播放触发的展开:`settleExpandDelayMs` 之后调 `settleElapsed` 再确认;期间停了、或者用户自己展开 / 收起了,作废。
        case expandAfterSettle
        /// 刚暂停:`afterMs` 之后调 `pauseDelayElapsed`;期间开始播放、或者用户自己展开 / 收起了,作废。时长在暂停那一刻按
        /// 当时选的档定,等着的期间改档不影响这一次。
        case schedulePauseCollapse(afterMs: Int)
    }

    /// 这一次是因为什么自动收起的。
    public enum Reason: Equatable, Sendable {
        case paused
        case noLyrics
        /// 焦点在输入框里(收起的,或者期间该展开、先压着的)。
        case typing
    }

    /// 暂停多久收起(秒)的几档,设置里选(`np:touchBarPauseCollapseDelaySecs`)。在触控栏上按了暂停、想再按播放,
    /// 收得太快就得先点功能栏图标;默认最短那一档(见 17 章决策 63)。
    public static let pauseCollapseDelayChoices = [10, 20, 30, 60]
    public static let defaultPauseCollapseDelaySecs = 10

    /// 存的秒数 → 暂停多久收起(毫秒)。不在 `pauseCollapseDelayChoices` 里的(没存过、手改的)按默认那一档。
    public static func pauseCollapseDelayMs(secs: Int?) -> Int {
        normalizedPauseCollapseDelaySecs(secs) * 1_000
    }

    /// 存的秒数落到哪一档:不在 `pauseCollapseDelayChoices` 里的按默认那一档。设置读出来先过一遍,下拉才有选中项。
    public static func normalizedPauseCollapseDelaySecs(_ secs: Int?) -> Int {
        secs.flatMap { pauseCollapseDelayChoices.contains($0) ? $0 : nil } ?? defaultPauseCollapseDelaySecs
    }
    /// 停不到这么久就又放起来的,算切歌 / 缓冲,不算开始播放。
    public static let resumeDebounceMs = 2_000
    /// 开始播放后等多久再确认展开。启动时在放播客,认出不是歌之前约有 1.4 秒按在放歌算(17 章决策 45)。
    public static let settleExpandDelayMs = 2_500
    /// 开始播放触发的展开算临时的这么久:期间判定没在放歌就当场收回。
    public static let provisionalExpandMs = 15_000

    /// 现在收着是不是自己收的、因为什么;nil = 没收,或者是用户收的。
    public private(set) var autoCollapsed: Reason?
    private var playing: Bool?
    private var lacksLyrics = false
    private var trackKey: String?
    private var pausedAtMs: Int?
    /// 回过 `.expandAfterSettle`、还在等 `settleElapsed`。
    private var awaitingSettle = false
    /// 开始播放触发的那次展开到哪一刻为止算临时的;nil = 不是。
    private var provisionalUntilMs: Int?
    /// 键盘焦点此刻在输入框里。
    private var typing = false

    public init() {}

    /// 启用那一刻(App 启动、触控栏出现、开关打开):从此刻的状态开始记。正在播放、开了「开始播放时自动展开」、还收着
    /// 就展开(这首已知没歌词、又开了「无歌词时收起」的除外)。
    public mutating func start(isPlaying: Bool, lacksLyrics: Bool, trackKey: String?, nowMs: Int, visible: Bool,
                               options: Options) -> Action {
        self = TouchBarAutoPresent()
        playing = isPlaying
        self.lacksLyrics = lacksLyrics
        self.trackKey = trackKey
        if !isPlaying { pausedAtMs = nowMs }
        guard isPlaying, !visible, options.expandOnPlay, !(lacksLyrics && options.collapseWhenNoLyrics) else { return .none }
        awaitingSettle = true
        return .expandAfterSettle
    }

    /// 播放状态有变化(在不在播、这首有没有歌词、换没换歌)。值没变时调用也没关系,不会重复动作。
    public mutating func update(isPlaying: Bool, lacksLyrics: Bool, trackKey: String?, nowMs: Int, visible: Bool,
                                options: Options) -> Action {
        let wasPlaying = playing
        let lacked = self.lacksLyrics
        let newTrack = trackKey != self.trackKey
        playing = isPlaying
        self.lacksLyrics = lacksLyrics
        self.trackKey = trackKey
        let paused = wasPlaying == true && !isPlaying
        let resumed = wasPlaying == false && isPlaying
        let pausedFor = pausedAtMs.map { nowMs - $0 } ?? Int.max
        if paused { pausedAtMs = nowMs }
        if resumed { pausedAtMs = nil }
        if !isPlaying { awaitingSettle = false }
        let provisional = provisionalUntilMs.map { nowMs < $0 } ?? false
        if paused || provisionalUntilMs.map({ nowMs >= $0 }) == true { provisionalUntilMs = nil }

        // 刚确认没歌词,或者换到一首已知没歌词的。
        if lacksLyrics, !lacked || newTrack, options.collapseWhenNoLyrics {
            guard visible else { return .none }
            autoCollapsed = .noLyrics
            return .collapse
        }
        if paused {
            // 刚因为开始播放展开、很快就判定没在放歌(多半是把播客、视频先当成了歌):当场收回。
            if provisional, visible {
                autoCollapsed = .paused
                return .collapse
            }
            guard options.collapseWhenPaused, visible else { return .none }
            return .schedulePauseCollapse(afterMs: Self.pauseCollapseDelayMs(secs: options.pauseCollapseDelaySecs))
        }
        if resumed {
            guard !visible, !(lacksLyrics && options.collapseWhenNoLyrics) else { return .none }
            // 自动收起的(暂停时收的;或者没歌词收的、暂停期间换到了有歌词的一首)都展开回来。
            if autoCollapsed != nil {
                autoCollapsed = nil
                return heldWhileTyping(.expand, options: options)
            }
            guard options.expandOnPlay, pausedFor >= Self.resumeDebounceMs else { return .none }
            awaitingSettle = true
            return heldWhileTyping(.expandAfterSettle, options: options)
        }
        // 没歌词收起的,换到下一首(搜索期间照常算有)、或者这首后来有了歌词:展开回来。暂停着又开了「暂停时自动收起」的不展开。
        if !lacksLyrics, lacked || newTrack, autoCollapsed == .noLyrics, !visible {
            guard isPlaying || !options.collapseWhenPaused else { return .none }
            autoCollapsed = nil
            return heldWhileTyping(.expand, options: options)
        }
        return .none
    }

    /// 开始播放后满 `settleExpandDelayMs`:还在放歌、还收着、开关还开着(这首也不是开着「无歌词时收起」的没歌词的歌)才展开,
    /// 这次展开在 `provisionalExpandMs` 里算临时的。
    public mutating func settleElapsed(isPlaying: Bool, lacksLyrics: Bool, nowMs: Int, visible: Bool,
                                       options: Options) -> Action {
        guard awaitingSettle else { return .none }
        awaitingSettle = false
        guard isPlaying, !visible, options.expandOnPlay, !(lacksLyrics && options.collapseWhenNoLyrics) else { return .none }
        if typing, options.collapseWhileTyping {
            autoCollapsed = .typing
            return .none
        }
        provisionalUntilMs = nowMs + Self.provisionalExpandMs
        return .expand
    }

    /// 键盘焦点进出输入框(调用方已防抖)。进:开着「输入时收起」、展开着就收起。出:只有因为输入收着的才展开回来;
    /// 这时正暂停着(开着「暂停时自动收起」)或这首没歌词(开着「无歌词时收起」)的改记成那个原因,等它解除再展开。
    public mutating func typingChanged(isTyping: Bool, isPlaying: Bool, lacksLyrics: Bool, visible: Bool,
                                       options: Options) -> Action {
        guard isTyping != typing else { return .none }
        typing = isTyping
        if isTyping {
            guard options.collapseWhileTyping, visible else { return .none }
            autoCollapsed = .typing
            return .collapse
        }
        guard autoCollapsed == .typing, !visible else { return .none }
        if lacksLyrics, options.collapseWhenNoLyrics {
            autoCollapsed = .noLyrics
            return .none
        }
        if !isPlaying, options.collapseWhenPaused {
            autoCollapsed = .paused
            return .none
        }
        autoCollapsed = nil
        return .expand
    }

    /// 焦点在输入框里、又开着「输入时收起」时,要展开的先压着:记成因为输入收着,离开输入框时再展开。
    private mutating func heldWhileTyping(_ action: Action, options: Options) -> Action {
        guard typing, options.collapseWhileTyping, action == .expand || action == .expandAfterSettle else { return action }
        awaitingSettle = false
        autoCollapsed = .typing
        return .none
    }

    /// 暂停满所选时长(`.schedulePauseCollapse` 带的那个):还在暂停、还展开着、开关还开着就收起。
    public mutating func pauseDelayElapsed(isPlaying: Bool, visible: Bool, options: Options) -> Action {
        guard !isPlaying, visible, options.collapseWhenPaused else { return .none }
        autoCollapsed = .paused
        return .collapse
    }

    /// 用户自己展开或收起了(功能栏图标、✕、收起键、快捷键):之前自动收起的原因作废,手动的结果保持到下一次变化。
    public mutating func userChangedVisibility() {
        autoCollapsed = nil
        awaitingSettle = false
        provisionalUntilMs = nil
    }
}
