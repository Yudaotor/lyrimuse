import Foundation

/// 节日彩蛋的判据:此刻是哪个节日、背景飘落什么时候播、侧栏换什么图标、连点 App 图标怎么算(14 章决策 291、294、295、302、346)。
///
/// 界面在 App 一侧(设置窗口 `Settings/FestivalEasterEgg.swift`,程序坞图标 `FestivalDockIcon` 和
/// `Settings/FestivalDockIconController.swift`),这里只放能单测的纯判断。八段日期互不重叠,同一刻最多一个节日。
public enum SeasonalEasterEgg {
    /// 有彩蛋的节日。原始值是调试深链 `debug/seasonal?festival=` 的写法。
    public enum Festival: String, CaseIterable, Equatable, Sendable {
        /// 圣诞:公历 12 月 20 日到 26 日。
        case christmas
        /// 元旦:公历 12 月 31 日和 1 月 1 日。
        case newYear = "newyear"
        /// 春节:农历除夕到正月初七,其中的 2 月 14 日让给情人节。
        case springFestival = "springfestival"
        /// 情人节:公历 2 月 14 日。
        case valentine
        /// 万圣节:公历 10 月 31 日。
        case halloween
        /// 愚人节:公历 4 月 1 日。
        case aprilFools = "aprilfools"
        /// 中秋:农历八月十五(不含闰八月)。
        case midAutumn = "midautumn"
        /// 世界音乐日:公历 6 月 21 日。
        case worldMusicDay = "worldmusicday"
    }

    /// 调试深链强制的结果:强制某个节日,或强制哪个都不是。不强制(跟日期走)用 nil 表示。
    public enum Forced: Equatable, Sendable {
        case festival(Festival)
        /// 哪个节日都不是。
        case off

        /// `debug/seasonal?festival=` 的写法:节日原始值 / `none`,nil(跟日期走)是 `auto`。深链往返和日志共用。
        public static func queryValue(_ forced: Forced?) -> String {
            switch forced {
            case let .festival(festival): return festival.rawValue
            case .off: return "none"
            case nil: return "auto"
            }
        }
    }

    /// 圣诞季的第一天和最后一天(12 月里的日,含两端)。
    public static let christmasDays: ClosedRange<Int> = 20...26
    /// 春节的最后一天是正月初几(从除夕起算,含两端)。
    public static let springFestivalLastDay = 7
    /// 情人节、万圣节、愚人节、世界音乐日是公历哪一天(各只有这一天)。
    public static let valentinesDay = (month: 2, day: 14)
    public static let halloweenDay = (month: 10, day: 31)
    public static let aprilFoolsDay = (month: 4, day: 1)
    public static let worldMusicDay = (month: 6, day: 21)
    /// 中秋是农历哪一天(只这一天)。
    public static let midAutumnLunarDay = (month: 8, day: 15)

    /// 圣诞季:本机时区下 12 月 20 日 0 点起、到 12 月 26 日 23:59:59 止。
    ///
    /// 日期按公历算、时区取 `calendar` 的:圣诞是公历日子,用户把系统日历换成佛历、伊斯兰历、农历时,直接拿那套日历的
    /// 「12 月」会落到别的日子上。
    public static func isChristmasSeason(date: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        let parts = gregorian(in: calendar).dateComponents([.month, .day], from: date)
        guard parts.month == 12, let day = parts.day else { return false }
        return christmasDays.contains(day)
    }

    /// 元旦:本机时区下 12 月 31 日 0 点起、到 1 月 1 日 23:59:59 止。按公历算、时区取 `calendar` 的(理由同圣诞)。
    public static func isNewYearSeason(date: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        let parts = gregorian(in: calendar).dateComponents([.month, .day], from: date)
        return (parts.month == 12 && parts.day == 31) || (parts.month == 1 && parts.day == 1)
    }

    /// 元旦里的哪一天:12 月 31 日是迎新年的那一天,1 月 1 日(以及调试深链在别的日子强制元旦时)是新年当天。
    public static func isNewYearsEve(date: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        let parts = gregorian(in: calendar).dateComponents([.month, .day], from: date)
        return parts.month == 12 && parts.day == 31
    }

    /// 情人节:本机时区下 2 月 14 日 0 点起、到 23:59:59 止。按公历算、时区取 `calendar` 的(理由同圣诞)。
    /// 落在春节里的年份也算,那一天春节让出来(见 `isSpringFestivalSeason`、14 章决策 295)。
    public static func isValentinesDay(date: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        isGregorianDay(valentinesDay, date: date, calendar: calendar)
    }

    /// 万圣节:本机时区下 10 月 31 日 0 点起、到 23:59:59 止,只这一天(见 14 章决策 295)。按公历算、时区取 `calendar` 的。
    public static func isHalloween(date: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        isGregorianDay(halloweenDay, date: date, calendar: calendar)
    }

    /// 愚人节:本机时区下 4 月 1 日 0 点起、到 23:59:59 止,只这一天。按公历算、时区取 `calendar` 的(理由同圣诞)。
    public static func isAprilFools(date: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        isGregorianDay(aprilFoolsDay, date: date, calendar: calendar)
    }

    /// 世界音乐日:本机时区下 6 月 21 日 0 点起、到 23:59:59 止,只这一天。按公历算、时区取 `calendar` 的(理由同圣诞)。
    public static func isWorldMusicDay(date: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        isGregorianDay(worldMusicDay, date: date, calendar: calendar)
    }

    /// 中秋:本机时区下农历八月十五 0 点起、到 23:59:59 止,只这一天;闰八月的十五不算(见 14 章决策 346)。
    /// 农历换算同春节:用 `Calendar(identifier: .chinese)`,时区取 `calendar` 的。
    public static func isMidAutumn(date: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        var chinese = Calendar(identifier: .chinese)
        chinese.timeZone = calendar.timeZone
        let parts = chinese.dateComponents([.month, .day, .isLeapMonth], from: date)
        return parts.month == midAutumnLunarDay.month && parts.day == midAutumnLunarDay.day && parts.isLeapMonth != true
    }

    /// 春节:本机时区下农历除夕 0 点起、到正月初七 23:59:59 止。除夕是正月初一的前一天,腊月可能只有二十九天,
    /// 所以按「哪一天之后紧接着正月初一」推,不写死腊月三十。
    ///
    /// 农历换算用 `Calendar(identifier: .chinese)`,不用 `calendar` 本身(系统日历可能是公历、佛历……),时区取 `calendar` 的:
    /// 本机这一天对应农历哪天。闰月里的「正月」不算。
    ///
    /// 公历 2 月 14 日不算,让给情人节(2029、2032、2035、2037、2040、2043、2048 年落在这一段里),前后几天照旧是春节,
    /// 两段不重叠(见 14 章决策 295)。
    public static func isSpringFestivalSeason(date: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        guard !isGregorianDay(valentinesDay, date: date, calendar: calendar) else { return false }
        var chinese = Calendar(identifier: .chinese)
        chinese.timeZone = calendar.timeZone
        func isFirstMonth(_ day: Date, through last: Int) -> Bool {
            let parts = chinese.dateComponents([.month, .day, .isLeapMonth], from: day)
            guard parts.month == 1, parts.isLeapMonth != true, let d = parts.day else { return false }
            return d <= last
        }
        if isFirstMonth(date, through: springFestivalLastDay) { return true }
        guard let tomorrow = chinese.date(byAdding: .day, value: 1, to: date) else { return false }
        return isFirstMonth(tomorrow, through: 1)
    }

    /// 按日期此刻是哪个节日,不在任何一段里是 nil。
    public static func festival(on date: Date, calendar: Calendar = .autoupdatingCurrent) -> Festival? {
        if isChristmasSeason(date: date, calendar: calendar) { return .christmas }
        if isNewYearSeason(date: date, calendar: calendar) { return .newYear }
        if isSpringFestivalSeason(date: date, calendar: calendar) { return .springFestival }
        if isValentinesDay(date: date, calendar: calendar) { return .valentine }
        if isHalloween(date: date, calendar: calendar) { return .halloween }
        if isAprilFools(date: date, calendar: calendar) { return .aprilFools }
        if isMidAutumn(date: date, calendar: calendar) { return .midAutumn }
        if isWorldMusicDay(date: date, calendar: calendar) { return .worldMusicDay }
        return nil
    }

    /// 彩蛋此刻是哪个节日:调试深链强制的优先,nil 跟日期走。
    public static func activeFestival(override: Forced?, date: Date, calendar: Calendar = .autoupdatingCurrent) -> Festival? {
        switch override {
        case let .festival(festival): return festival
        case .off: return nil
        case nil: return festival(on: date, calendar: calendar)
        }
    }

    /// 背景飘落层建好之后页面又变了高度:只在变得比建的时候高(粒子寿命飞不到新的那条边)时才要重建,变矮不用(寿命够飞,只是多飞一段
    /// 到看不见的地方)。差不到 1 点不算。
    public static func backdropNeedsRebuild(builtHeight: Double, height: Double) -> Bool {
        height > builtHeight + 1
    }

    /// 背景飘落层要重建时等页面高度停下来多久再建:拖着窗口改大小时每一帧都在变,每帧重建会把整层粒子每帧重新铺一遍、闪。
    public static let backdropSettleSeconds: Double = 0.3

    /// 情人节连点那一阵的爱心每秒最多转多少(弧度,往两边随机)。发射单元没有初始角度,心从下沿飞出上沿要四五秒,
    /// 转得快了会侧躺、倒过来;0.1 最多偏三十度上下,看着只是微微歪。
    public static let burstHeartSpinRange: Double = 0.1

    /// 背景飘落一档粒子活多久(秒):按这一档最慢的速度(`velocity - velocityRange`)飘过页面高再多 30 点,再多留 2 秒。
    public static func driftLifetime(pageHeight: Double, velocity: Double, velocityRange: Double) -> Double {
        (pageHeight + 30) / max(velocity - velocityRange, 1) + 2
    }

    /// 愚人节背景飘的问号一程最多偏多少(弧度):四十度上下,只是微微歪,不会转成倒立。
    public static let driftQuestionMaxTilt: Double = 0.7

    /// 愚人节背景飘的问号每秒最多转多少(弧度,往两边随机):每秒不超过 0.012,一程(`lifetime`)也偏不过
    /// `driftQuestionMaxTilt`。寿命按页面高算,窗口拉得越高飘得越久,只按每秒限会转到倒过来(见 14 章决策 303)。
    public static func driftQuestionSpinRange(lifetime: Double) -> Double {
        min(0.012, driftQuestionMaxTilt / max(lifetime, 1))
    }

    /// 设置窗口背景的飘落层播不播:节日里、系统没开「减弱动态效果」、窗口看得见。减弱动态效果时整层不画,不留静止的粒子。
    public static func backdropAnimating(active: Bool, reduceMotion: Bool, windowVisible: Bool) -> Bool {
        active && !reduceMotion && windowVisible
    }

    /// 设置侧栏「关于」那一行的节日图标。
    public enum SidebarAboutGlyph: Equatable, Sendable {
        /// SF Symbol 的名字。
        case symbol(String)
        /// 现画的灯笼剪影(SF Symbols 里没有灯笼)。
        case lantern
        /// 现画的蝙蝠剪影(SF Symbols 里没有蝙蝠)。
        case bat
    }

    /// 侧栏「关于」那一行在节日里换成什么图标,不在节日里是 nil(用原来的 `info`)。只换侧栏这一处,
    /// 设置搜索和功能清单里的「关于」不跟着换(见 14 章决策 296)。
    public static func sidebarAboutGlyph(for festival: Festival?) -> SidebarAboutGlyph? {
        switch festival {
        case .christmas?: return .symbol("snowflake")
        case .newYear?: return .symbol("sparkles")
        case .springFestival?: return .lantern
        case .valentine?: return .symbol("heart.fill")
        case .halloween?: return .bat
        case .aprilFools?: return .symbol("theatermasks.fill")
        case .midAutumn?: return .symbol("moon.stars.fill")
        case .worldMusicDay?: return .symbol("music.mic")
        case nil: return nil
        }
    }

    /// 侧栏底部的节日摆件画多大:先试原尺寸,不够换缩小版,再不够不画,不压导航项。
    public enum SidebarOrnamentFit: String, Equatable, Sendable {
        case full, compact, hidden

        /// 原尺寸的高、最后一行下面至少留多少、缩小版的倍数。
        public static let fullHeight: Double = 136
        public static let gap: Double = 12
        public static let compactScale: Double = 0.7

        /// `space`:最后一行的下沿到侧栏下沿的距离。最后一行还没量到时是负无穷,不画。
        public static func pick(space: Double) -> SidebarOrnamentFit {
            if space >= fullHeight + gap { return .full }
            return space >= fullHeight * compactScale + gap ? .compact : .hidden
        }

        public var scale: Double {
            switch self {
            case .full: return 1
            case .compact: return Self.compactScale
            case .hidden: return 0
            }
        }

        public var height: Double { Self.fullHeight * scale }
    }

    /// 调试深链 `debug/seasonal?ornament=` 让侧栏的摆件做什么:点一下、按减弱动态效果点一下、当作指针移上去、移开,
    /// 以及不看余高、直接当作缩小版 / 不画 / 交还给余高(设置窗口有最小高度,真机上平时拉不到那两档)。
    public enum OrnamentAct: String, CaseIterable, Equatable, Sendable {
        case click, reduced, hover, leave, compact, hidden, auto

        /// 要不要动档位,动的话强制成哪一档(nil 是交还给余高)。
        public var fit: (changes: Bool, forced: SidebarOrnamentFit?) {
            switch self {
            case .compact: return (true, .compact)
            case .hidden: return (true, .hidden)
            case .auto: return (true, nil)
            case .click, .reduced, .hover, .leave: return (false, nil)
            }
        }
    }

    /// 调试深链 `debug/seasonal?pile=` 让设置卡片边上的堆积做什么:定死在百分之几、交还给它自己长(从头来)、
    /// 当作鼠标沿着看得见的卡扫一遍。
    public enum PileAct: Equatable, Sendable {
        case thickness(Int), auto, shake

        public init?(query: String) {
            switch query {
            case "auto": self = .auto
            case "shake": self = .shake
            default:
                guard let percent = Double(query), percent >= 0, percent <= 100 else { return nil }
                self = .thickness(Int(percent))
            }
        }

        public var queryValue: String {
            switch self {
            case let .thickness(percent): return String(percent)
            case .auto: return "auto"
            case .shake: return "shake"
            }
        }
    }

    /// 连点图标凑够之后给什么反馈。
    public enum BurstStyle: Equatable, Sendable {
        /// 来一阵节日的粒子(雪和彩带、金红碎屑、烟花、爱心、一群蝙蝠、问号和彩纸、升起的满月、四角喷出的音符),同时飘一句祝福。
        case particles
        /// 只出祝福,不带动画。
        case greetingOnly
    }

    public static func burstStyle(reduceMotion: Bool) -> BurstStyle {
        reduceMotion ? .greetingOnly : .particles
    }

    /// 连点凑够时关于页的 App 图标要不要原地转一整圈:只有愚人节,而且没开「减弱动态效果」。
    public static func burstSpinsIcon(festival: Festival?, reduceMotion: Bool) -> Bool {
        festival == .aprilFools && !reduceMotion
    }

    /// 连点那一阵换成金色版的概率是 1 / `goldenBurstOdds`:全金碎屑,加一张金唱片从上沿转着落下(见 14 章决策 346)。
    public static let goldenBurstOdds = 50

    /// 这一阵是不是金色版。随机源可注入,单测用固定种子;只在节日里的连点 / 调试来一阵时问。
    /// 只取一次 `next()` 取模:别换成 `Int.random(in:using:)`,它拒绝采样,随机源恒为 0 时永远取不完。
    public static func isGoldenBurst<R: RandomNumberGenerator>(using rng: inout R) -> Bool {
        rng.next() % UInt64(goldenBurstOdds) == 0
    }

    public static func isGoldenBurst() -> Bool {
        var rng = SystemRandomNumberGenerator()
        return isGoldenBurst(using: &rng)
    }

    /// 关于页连点 App 图标的计数:`window` 秒内点满 `requiredTaps` 下算一次,算完清零重新数。
    public struct TapStreak: Equatable, Sendable {
        public static let requiredTaps = 5
        public static let window: TimeInterval = 2

        private var taps: [TimeInterval] = []

        public init() {}

        /// 记一次点按(`time` 是单调时钟的秒数)。这一下凑够了返回 true。
        public mutating func register(at time: TimeInterval) -> Bool {
            taps.append(time)
            taps.removeAll { time - $0 > Self.window }
            guard taps.count >= Self.requiredTaps else { return false }
            taps.removeAll()
            return true
        }
    }

    private static func isGregorianDay(_ day: (month: Int, day: Int), date: Date, calendar: Calendar) -> Bool {
        let parts = gregorian(in: calendar).dateComponents([.month, .day], from: date)
        return parts.month == day.month && parts.day == day.day
    }

    private static func gregorian(in calendar: Calendar) -> Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian
    }
}
