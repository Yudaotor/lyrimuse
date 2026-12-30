import Foundation

/// 首启引导的步骤。`OnboardingView` 按它排页面。
public enum OnboardingStep: Equatable, Hashable, Sendable {
    case welcome, playerChoice, browserPairing, background, displayMode, notchStyle, done
}

/// 首启引导的流程判断:走哪几步、翻页怎么夹下标、哪一步锁「下一步」、收尾页列什么。
///
/// `OnboardingView` 只负责调用和排版,判断都收在这里,selftest onboarding 组逐条钉着。
/// 运行期事实(装没装、授权状态、引擎在不在跑)由视图层读好传进来,这里不碰
/// NSWorkspace / launchctl。
public enum OnboardingFlow {

    // MARK: - 步骤序列

    /// 决定这一轮走哪几步的条件。
    public struct Conditions: Equatable, Sendable {
        /// 选播放器那一步勾了 YouTube Music。
        public var wantsBrowserPairing: Bool
        /// 灵动岛歌词开着(选择歌词显示方式那一步的开关,设置窗口、菜单栏面板也改得到)。
        public var wantsNotchStyle: Bool

        public init(wantsBrowserPairing: Bool, wantsNotchStyle: Bool = false) {
            self.wantsBrowserPairing = wantsBrowserPairing
            self.wantsNotchStyle = wantsNotchStyle
        }
    }

    /// 固定出现的步数,也是 `steps` 的长度下限。
    public static let minimumStepCount = 5

    /// 这一轮的步骤序列。两个条件步各自紧跟决定它的那一步:`.browserPairing` 跟在选播放器后面,
    /// `.notchStyle`(选择灵动岛样式)跟在选择歌词显示方式后面。条件步只能排在决定它的那一步之后:
    /// 排在前面,用户在那一步拨开关时脚下的下标会跟着变。
    /// 自动化权限、完全磁盘访问不是单独的步骤,是 `.background`(「让它跑起来」)页里按需出现的
    /// 小节:完全磁盘访问的状态由引擎发布,授权完还要重启它,所以放在装歌词引擎的同一页、
    /// 排在它下面。
    public static func steps(_ conditions: Conditions) -> [OnboardingStep] {
        var list: [OnboardingStep] = [.welcome, .playerChoice]
        if conditions.wantsBrowserPairing { list.append(.browserPairing) }
        list.append(contentsOf: [.background, .displayMode])
        if conditions.wantsNotchStyle { list.append(.notchStyle) }
        list.append(.done)
        return list
    }

    // MARK: - 翻页

    /// 把下标夹进 `[0, count - 1]`。`count` 不为正时返回 0。
    public static func clampedIndex(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(index, 0), count - 1)
    }

    /// 当前这一步。设置窗口能同时改播放器集合、让序列变短,渲染那一刻 `index` 可能已经越界,
    /// 所以取值一律经这里夹住,别在视图里写 `steps[index]`。
    public static func step(at index: Int, in steps: [OnboardingStep]) -> OnboardingStep {
        guard !steps.isEmpty else { return .welcome }
        return steps[clampedIndex(index, count: steps.count)]
    }

    /// 视图里的两个存储值:当前下标,和走到过的最远下标(决定进度点能点回哪里)。
    public struct Position: Equatable, Sendable {
        public var step: Int
        public var furthest: Int

        public init(step: Int, furthest: Int) {
            self.step = step
            self.furthest = furthest
        }
    }

    /// 翻到 `index`(「下一步」「上一步」「暂时跳过」、进度点、体检清单的「去处理」都走这里)。
    /// 目标先夹进合法区间;`furthest` 只增不减。
    public static func navigate(to index: Int, from position: Position, stepCount: Int) -> Position {
        let target = clampedIndex(index, count: stepCount)
        return Position(step: target, furthest: max(position.furthest, target))
    }

    /// 序列变短之后,把两个存储值拉回合法区间(否则「上一步/下一步」会从非法下标继续加减)。
    public static func clamped(_ position: Position, stepCount: Int) -> Position {
        let last = max(stepCount - 1, 0)
        return Position(step: min(max(position.step, 0), last),
                        furthest: min(max(position.furthest, 0), last))
    }

    /// 序列增删一步之后,按步骤身份把两个存储值挪进新序列:停在哪一步还停在哪一步,下标跟着前面增删的步数变
    /// (停在收尾页时打开灵动岛,前面多出选择灵动岛样式那一步,仍停在收尾页)。那一步本身被删掉时退回 `clamped`;
    /// 走到过的最远那一步被删掉时,取它之前还在新序列里的那一步。见 14 章决策 280。
    public static func remapped(_ position: Position, from old: [OnboardingStep], to new: [OnboardingStep]) -> Position {
        func moved(_ index: Int) -> Int? {
            guard old.indices.contains(index) else { return nil }
            return new.firstIndex(of: old[index])
        }
        let fallback = clamped(position, stepCount: new.count)
        let step = moved(position.step) ?? fallback.step
        let reached = (0...max(min(position.furthest, old.count - 1), 0)).reversed().lazy.compactMap(moved).first
        return Position(step: step, furthest: max(step, reached ?? fallback.furthest))
    }

    /// 第 `index` 个进度点能不能点。只允许回到走到过的范围:往前跳会绕过 `.background` 那道锁,
    /// 而 `furthest` 只由「下一步」/「暂时跳过」推进。
    public static func canJump(toDot index: Int, furthest: Int) -> Bool {
        index >= 0 && index <= furthest
    }

    /// 体检清单「去处理」要跳到的下标;那一步不在本轮序列里就是 nil(什么都不做)。
    public static func index(of target: OnboardingStep, in steps: [OnboardingStep]) -> Int? {
        steps.firstIndex(of: target)
    }

    // MARK: - 锁与收尾

    /// 「下一步」锁没锁。只有后台服务那一步、且服务没在跑时才锁。
    /// 自动化权限不进这把锁:没有它歌词照样显示,缺了什么由收尾页的体检清单如实报告。
    public static func nextIsLocked(at step: OnboardingStep, engineRunning: Bool) -> Bool {
        step == .background && !engineRunning
    }

    /// 走到后台服务那一步时要不要自动开始启用。服务已在跑、正在装、或上一次装失败了都不自动
    /// 再来:失败之后由用户点「重试」,不在每次翻回这一步时反复重试。
    public static func autoStartsBackgroundService(at step: OnboardingStep, engineRunning: Bool,
                                                   installing: Bool, lastAttemptFailed: Bool) -> Bool {
        step == .background && !engineRunning && !installing && !lastAttemptFailed
    }

    /// 用户在系统设置里授权完、引导窗口此刻不在前台时,要不要把它带回来。只在「这一页已授权的
    /// 权限多了一项」的那一刻触发,不在每次状态刷新时抢焦点;而且要用户在这一页点过权限按钮(请求权限 /
    /// 打开系统设置):翻进这一页时已授权的项从 0 数成 N、权限状态异步读回来,都会让计数变多,
    /// 窗口在后面时不能因此抢前台。见 14 章决策 225。
    public static func bringsBackAfterGrant(grantedBefore: Int, grantedNow: Int, appIsActive: Bool,
                                            askedOnThisPage: Bool) -> Bool {
        askedOnThisPage && grantedNow > grantedBefore && !appIsActive
    }

    /// 点「开始使用」时要不要把引导记成走完。服务没在跑就不记:标记一旦置真这扇窗口不会再自动
    /// 出现,而它是装引擎的主要入口(服务没装 + 引导标记完成 = 桌面永久停在「搜索歌词中…」)。
    public static func marksCompleted(engineRunning: Bool) -> Bool {
        engineRunning
    }

    // MARK: - 歌词显示方式

    /// 「歌词怎么显示」那一步算不算开着至少一种(那一步的警告和收尾页体检的「歌词显示方式」都按它)。
    /// 触控栏歌词只在这台 Mac 此刻有触控栏时算:没有触控栏时开关开着也不显示歌词,那一行在引导里也
    /// 不出现(见 17 章决策 32)。
    public static func anyDisplayModeEnabled(overlay: Bool, notch: Bool, menuBar: Bool,
                                             touchBar: Bool, touchBarPresent: Bool) -> Bool {
        overlay || notch || menuBar || (touchBar && touchBarPresent)
    }

    // MARK: - 权限行

    /// 引导里一行权限画成什么样。「没开过」和「被拒绝」分开:没开过的只是还没轮到,画成中性的,不当成出错。
    public enum PermissionLook: Equatable, Sendable {
        case granted, notAsked, refused
    }

    /// `refused` 只在确实知道被拒时为真:系统框点了不允许、授权过又失效、重启引擎后仍读不到。
    public static func permissionLook(granted: Bool, refused: Bool) -> PermissionLook {
        if granted { return .granted }
        return refused ? .refused : .notAsked
    }

    /// 那一行下面要不要写操作步骤。没开过的等用户点了「请求权限」/「打开系统设置」再写,被拒绝的直接写。
    public static func showsPermissionSteps(_ look: PermissionLook, asked: Bool) -> Bool {
        switch look {
        case .granted: return false
        case .refused: return true
        case .notAsked: return asked
        }
    }

    // MARK: - 收尾页体检清单

    /// 清单里的一项是什么。标题文案由视图层按它取。
    public enum ReadinessKind: Equatable, Hashable {
        case engine
        case automation(PlaybackPlayer)
        case fullDiskAccess
        case accessibility
        case browser
        case displayMode
    }

    public struct ReadinessItem: Equatable, Identifiable {
        public let kind: ReadinessKind
        public let ok: Bool
        /// 「去处理」跳回哪一步。
        public let target: OnboardingStep

        public var id: String {
            switch kind {
            case .engine: return "engine"
            case .automation(let player): return "automation-\(player.rawValue)"
            case .fullDiskAccess: return "full-disk-access"
            case .accessibility: return "accessibility"
            case .browser: return "browser"
            case .displayMode: return "display"
            }
        }

        public init(kind: ReadinessKind, ok: Bool, target: OnboardingStep) {
            self.kind = kind
            self.ok = ok
            self.target = target
        }

        /// 推荐项(自动化权限、完全磁盘访问、辅助功能):没开也不算没做完 —— 收尾页标题照样是「一切就绪」,
        /// 这一行改成「推荐开启」的提示。其余几项没好就是真没做完(没有它们屏幕上就没有歌词)。
        public var isOptional: Bool {
            switch kind {
            case .automation, .fullDiskAccess, .accessibility: return true
            case .engine, .browser, .displayMode: return false
            }
        }
    }

    /// 必需项都好了没有(决定收尾页标题是「一切就绪」还是「还差一点」)。推荐项不算在内。
    public static func requiredReady(_ items: [ReadinessItem]) -> Bool {
        items.allSatisfy { $0.ok || $0.isOptional }
    }

    /// 收尾页「要处理的」那张卡:没好的必需项逐条列;没开的推荐权限合成一行,只说还有几项。
    public struct Pending: Equatable {
        public var required: [ReadinessItem]
        public var optional: [ReadinessItem]

        public var isEmpty: Bool { required.isEmpty && optional.isEmpty }
    }

    public static func pending(_ items: [ReadinessItem]) -> Pending {
        let missing = items.filter { !$0.ok }
        return Pending(required: missing.filter { !$0.isOptional }, optional: missing.filter(\.isOptional))
    }

    /// 收尾页此刻要不要撒花。必需项都好了才撒;引擎在不在跑要等进这一页后重新查过(`engineChecked`)才算数;
    /// 每次走到这一页最多一次,进来时没好、停在这一页期间处理好了也撒。
    public static func celebrates(at step: OnboardingStep, requiredReady: Bool, engineChecked: Bool,
                                  alreadyCelebrated: Bool) -> Bool {
        step == .done && requiredReady && engineChecked && !alreadyCelebrated
    }

    /// 生成清单要的运行期事实。可选项为 nil = 本轮没有那一步,清单里也不列。
    public struct ReadinessInput: Equatable {
        public var engineRunning: Bool
        /// 自动化权限那一步列的播放器,顺序即清单顺序。
        public var automationTargets: [PlaybackPlayer]
        /// 其中已授权的。
        public var authorized: Set<PlaybackPlayer>
        public var fullDiskAccessGranted: Bool?
        /// 辅助功能授权了没有;本轮没有要读界面的播放器为 nil。
        public var accessibilityGranted: Bool?
        public var browserPaired: Bool?
        /// 至少开着一种歌词显示方式(按 `anyDisplayModeEnabled` 算)。
        public var displayModeEnabled: Bool

        public init(engineRunning: Bool, automationTargets: [PlaybackPlayer],
                    authorized: Set<PlaybackPlayer>, fullDiskAccessGranted: Bool?,
                    browserPaired: Bool?, displayModeEnabled: Bool, accessibilityGranted: Bool? = nil) {
            self.engineRunning = engineRunning
            self.automationTargets = automationTargets
            self.authorized = authorized
            self.fullDiskAccessGranted = fullDiskAccessGranted
            self.accessibilityGranted = accessibilityGranted
            self.browserPaired = browserPaired
            self.displayModeEnabled = displayModeEnabled
        }
    }

    /// 收尾页要核对的几件事。只列这一轮真的走过的步骤:没问自动化权限的人不该看到一条
    /// 「未完成」的权限。
    public static func readinessItems(_ input: ReadinessInput) -> [ReadinessItem] {
        var items = [ReadinessItem(kind: .engine, ok: input.engineRunning, target: .background)]
        for player in input.automationTargets {
            items.append(ReadinessItem(kind: .automation(player),
                                       ok: input.authorized.contains(player), target: .background))
        }
        if let granted = input.fullDiskAccessGranted {
            items.append(ReadinessItem(kind: .fullDiskAccess, ok: granted, target: .background))
        }
        if let granted = input.accessibilityGranted {
            items.append(ReadinessItem(kind: .accessibility, ok: granted, target: .background))
        }
        if let paired = input.browserPaired {
            items.append(ReadinessItem(kind: .browser, ok: paired, target: .browserPairing))
        }
        items.append(ReadinessItem(kind: .displayMode, ok: input.displayModeEnabled, target: .displayMode))
        return items
    }

    // MARK: - 收尾页「放一首歌试试」

    /// 收尾页那一行实时状态:从「服务在跑」到「屏幕上真的有歌词」中间还有好几环
    /// (认出播放器、读到曲目、找到歌词),在引导里就让人看到结果,而不是关掉窗口才发现。
    public enum LiveCheck: Equatable, Sendable {
        /// 没读到在播的曲目(没在放,或在放的播放器没被认出来)。
        case notPlaying
        case adBreak
        case lyricsReady
        case instrumental
        case searching
        case noLyrics
        case offline
    }

    public struct LiveInput: Equatable, Sendable {
        public var title: String
        public var artist: String
        public var hasLyrics: Bool
        public var instrumental: Bool
        public var noLyrics: Bool
        public var adBreak: Bool
        public var networkDown: Bool

        public init(title: String, artist: String, hasLyrics: Bool, instrumental: Bool,
                    noLyrics: Bool, adBreak: Bool, networkDown: Bool) {
            self.title = title
            self.artist = artist
            self.hasLyrics = hasLyrics
            self.instrumental = instrumental
            self.noLyrics = noLyrics
            self.adBreak = adBreak
            self.networkDown = networkDown
        }
    }

    /// 优先级:没有曲目 > 广告 > 有歌词 > 纯音乐 > 确定没歌词 > 断网 > 还在找。
    /// 「有歌词」排在「断网」前面:歌词已经在手,断网不影响它显示。
    public static func liveCheck(_ input: LiveInput) -> LiveCheck {
        guard !input.title.isEmpty else { return .notPlaying }
        if input.adBreak { return .adBreak }
        if input.hasLyrics { return .lyricsReady }
        if input.instrumental { return .instrumental }
        if input.noLyrics { return .noLyrics }
        if input.networkDown { return .offline }
        return .searching
    }

    /// 「请播放一首歌曲」下面最多给几家的打开按钮。
    public static let maximumLaunchers = 2

    /// 给哪几家打开按钮:选了具体播放器就从选的里面取,选着自动识别时从装了的里面取,都按 `displayOrder`。
    /// 自动识别时不给放视频、播客、书的那几家;自己选了它们的照给。一家都没装就是空的。
    public static func launchers(players: Set<PlaybackPlayer>, displayOrder: [PlaybackPlayer],
                                 isInstalled: (PlaybackPlayer) -> Bool) -> [PlaybackPlayer] {
        let notForSongs: Set<PlaybackPlayer> = [.applePodcasts, .weread, .seratoDJ, .iina, .vlc]
        let autoDetect = players.contains(.auto)
        return Array(displayOrder.lazy
            .filter { $0 != .auto && (autoDetect ? !notForSongs.contains($0) : players.contains($0)) }
            .filter(isInstalled)
            .prefix(maximumLaunchers))
    }

    // MARK: - 收尾页「你选的播放器」

    /// 收尾页那一串里的一项:`PlaybackPlayer` 的 case,或不是 case 的网页平台(按平台 id)。
    public enum ChosenEntry: Equatable, Hashable {
        case player(PlaybackPlayer)
        case webPlatform(String)
    }

    /// 收尾页那一串,顺序即展示顺序,图标行和名字行共用这一份。顺序跟选播放器那一步的网格一致:
    /// 具体播放器(按 `displayOrder`)→ 网页平台 → 「自动识别」垫底。勾着自动识别时,单独勾过的
    /// 具体播放器不参与识别,不列。「自动识别」也从 `displayOrder` 里取:它不在那份顺序里时这里
    /// 跟着不出现。
    public static func chosenEntries(players: Set<PlaybackPlayer>,
                                     displayOrder: [PlaybackPlayer],
                                     webPlatformID: String?) -> [ChosenEntry] {
        let autoDetect = players.contains(.auto)
        var entries = displayOrder
            .filter { $0 != .auto && !autoDetect && players.contains($0) }
            .map(ChosenEntry.player)
        if let webPlatformID { entries.append(.webPlatform(webPlatformID)) }
        entries += displayOrder
            .filter { $0 == .auto && autoDetect }
            .map(ChosenEntry.player)
        return entries
    }
}
