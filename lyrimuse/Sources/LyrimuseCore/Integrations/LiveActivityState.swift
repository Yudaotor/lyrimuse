import Foundation
#if canImport(LyrimuseCoreLyrics)
import LyrimuseCoreLyrics
#endif

/// 交给系统显示的一帧实时活动内容。
///
/// 这份文件主程序(LyrimuseCore)、`lyrimuse/LiveActivity/` 的扩展和桥各编一遍,只能依赖 Foundation。
/// App 更新后,旧的扩展进程可能还在画新数据,所以字段只加可选的、不改名、不改类型。
/// 编码后连同附带信息不能超过 4 KB,超了系统会不报错地丢掉整次更新,封面因此只带文件名,长短由 `LiveActivityPayload` 管。
public struct LiveActivityState: Codable, Hashable, Sendable {
    /// 菜单栏胶囊里的一行字。`start`~`end` 之间由系统按时间从左到右变亮;没有起止时刻时整行亮,
    /// 有 `progress` 时静止在那个比例(暂停)。
    public struct Row: Codable, Hashable, Sendable {
        public var text: String
        public var start: Date?
        public var end: Date?
        public var progress: Double?
        /// true = 这一句从右往左写(阿拉伯文、希伯来文),从右边开始变亮;false = 整句从左往右、这一行却以从右往左的字母开头;
        /// 别的不带这一项。
        public var rtl: Bool?
        /// true = 行数少、本来画大字的胶囊里,这一行用大字放不下,换小一号的字。
        public var small: Bool?

        public init(text: String, start: Date? = nil, end: Date? = nil, progress: Double? = nil, rtl: Bool? = nil) {
            self.text = text
            self.start = start
            self.end = end
            self.progress = progress
            self.rtl = rtl
        }

        /// 画出来的字。
        public var displayText: String { LiveActivityState.directed(text, rtl: rtl) }
    }

    /// 胶囊里的音浪。放了音浪的组合才带。
    public struct Wave: Codable, Hashable, Sendable {
        /// 从封面取的亮色(0xRRGGBB),没有时画白的。
        public var tint: Int?
        /// true = 前奏、间奏,跳得小。
        public var soft: Bool?
        /// 几层文字错开着叠,每层每秒换 10 次。不带 = `fullLayers`,0 = 正在放但不动(减弱动态效果、锁屏)。
        public var layers: Int?
        /// true = 没在放,收成一排圆点。
        public var paused: Bool?

        /// 层数就是平滑程度,也几乎就是耗电:三层每秒约 30 次。
        public static let fullLayers = 3
        /// 低电量模式。
        public static let lowPowerLayers = 1

        public init(tint: Int? = nil, soft: Bool = false, layers: Int = fullLayers, paused: Bool = false) {
            self.tint = tint
            self.soft = soft ? true : nil
            self.layers = layers == Self.fullLayers ? nil : layers
            self.paused = paused ? true : nil
        }

        /// 画几层;停着时 0。
        public var movingLayers: Int { paused == true ? 0 : min(max(layers ?? Self.fullLayers, 0), Self.fullLayers) }
    }

    /// 用哪套样式。全照出厂设置时整个是 nil,每一项跟出厂一样时也不带。
    public struct Look: Codable, Hashable, Sendable {
        /// `LiveActivityCardStyle` / `LiveActivityPillStyle` 的 rawValue,不认识的按默认画。
        public var card: String?
        /// `LiveActivityCardItems` 的 rawValue。
        public var items: Int?
        /// 歌词列表的行数。
        public var lines: Int?
        /// 自选的组合写 `LiveActivityPillSides.name`,旧扩展不认识,按封面和歌词画。
        public var pill: String?
        /// 胶囊一侧的字排多宽,见 `LiveActivityPillMetrics`。
        public var pillWidth: Int?

        public init(card: LiveActivityCardStyle = .classic, items: LiveActivityCardItems? = nil,
                    lines: Int = LiveActivityCardMetrics.defaultListLines, pill: LiveActivityPillStyle = .coverAndLyrics,
                    pillWidth: Int = LiveActivityPillMetrics.defaultTextWidth, sides: LiveActivityPillSides? = nil) {
            self.card = card == .classic ? nil : card.rawValue
            self.items = items.flatMap { $0 == .factory(card) ? nil : $0.rawValue }
            self.lines = card != .list || lines == LiveActivityCardMetrics.defaultListLines ? nil : lines
            self.pill = pill == .coverAndLyrics ? nil : pill.rawValue
            self.pillWidth = pillWidth == LiveActivityPillMetrics.defaultTextWidth ? nil : LiveActivityPillMetrics.clamped(pillWidth, style: pill)
            if let sides, sides.style == nil {
                self.pill = sides.name
                self.pillWidth = pillWidth == LiveActivityPillMetrics.defaultTextWidth(sides) ? nil : LiveActivityPillMetrics.clamped(pillWidth, sides: sides)
            }
        }

        public var isDefault: Bool { card == nil && items == nil && lines == nil && pill == nil && pillWidth == nil }
    }

    public var title: String
    public var artist: String
    /// 点开的卡片上那一句,空串不画。胶囊是出厂宽度时就是胶囊里的那一段,调窄以后是整句。
    public var line: String
    /// `line` 的方向,意思同 `Row.rtl`;跟胶囊第一行一样时不带。
    public var lineRtl: Bool?
    public var rows: [Row]
    /// 正在放时这首歌折算出来的开头时刻(按倍速折算过),进度条由系统自己走;暂停时为 nil,进度条停在 `position`。
    public var songStart: Date?
    /// 正在放、而且不是一倍速时的倍速;一倍速、暂停时 nil。
    public var rate: Double?
    public var position: Double
    public var duration: Double
    /// 封面文件名,胶囊和卡片用同一张。
    public var art: String?
    public var look: Look?
    /// 卡片上的当前这一句,按卡片的宽分好行。歌词列表、大字歌词用;没有时画 `line`。
    public var full: [Row]?
    /// `full` 按多大的字分的行。
    public var fullSize: Int?
    /// 卡片上的副行,折成几行就含几行(换行符隔开)。副行、前后几句的字都已经带好方向标记。空串 = 这首歌有副行、这一句没有。
    public var sub: String?
    /// 胶囊第二行放的副行,空串的意思同上。
    public var pillSub: String?
    /// 歌词列表里这一句前面、后面的几句,都按从早到晚排。
    public var before: [String]?
    public var after: [String]?
    /// 封面取的两个深色(0xRRGGBB),从左上到右下铺成背景。
    public var tint: [Int]?
    public var wave: Wave?

    public init(
        title: String = "", artist: String = "", line: String = "", rows: [Row] = [], songStart: Date? = nil,
        position: Double = 0, duration: Double = 0, art: String? = nil, rate: Double? = nil
    ) {
        self.title = title
        self.artist = artist
        self.line = line
        self.rows = rows
        self.songStart = songStart
        self.position = position
        self.duration = duration
        self.art = art
        self.rate = rate
    }

    /// 卡片上画出来的那一句。
    public var displayLine: String { Self.directed(line, rtl: lineRtl ?? rows.first?.rtl) }

    /// `Text` 按头一个有方向的字母定段落方向,跟整句的方向不一定一样;前面加一个不占宽的方向标记(RLM / LRM)定住。
    static func directed(_ text: String, rtl: Bool?) -> String {
        guard let rtl else { return text }
        return (rtl ? "\u{200F}" : "\u{200E}") + text
    }

    public var cardStyle: LiveActivityCardStyle { look?.card.flatMap(LiveActivityCardStyle.init) ?? .classic }
    public var pillStyle: LiveActivityPillStyle { look?.pill.flatMap(LiveActivityPillStyle.init) ?? .coverAndLyrics }
    /// 自选的组合;三种样式、读不懂的内容都是 nil。
    public var pillSides: LiveActivityPillSides? { look?.pill.flatMap(LiveActivityPillSides.init(name:)).flatMap { $0.style == nil ? $0 : nil } }
    /// 画出来的两侧。倍速时时间写成倍数,两侧都写就重复,只留右边那个;不知道曲长时剩余不写倍数,照画两侧。
    public func drawnPillSides(isStale: Bool) -> LiveActivityPillSides? {
        guard let sides = pillSides else { return nil }
        guard !isStale, rate != nil, songStart != nil, duration > 0, sides.contents.allSatisfy(\.isTime) else { return sides }
        return LiveActivityPillSides(.none, sides.trailing) ?? sides
    }
    public var pillTextWidth: Int {
        if let sides = pillSides {
            return LiveActivityPillMetrics.clamped(look?.pillWidth ?? LiveActivityPillMetrics.defaultTextWidth(sides), sides: sides)
        }
        return LiveActivityPillMetrics.clamped(look?.pillWidth ?? LiveActivityPillMetrics.defaultTextWidth, style: pillStyle)
    }
    public var listLines: Int { look?.lines ?? LiveActivityCardMetrics.defaultListLines }
    /// 副行折成几行。
    public var subRowCount: Int { sub.map { $0.split(separator: "\n").count } ?? 0 }

    public func drawnItems(isStale: Bool) -> LiveActivityCardItems {
        (look?.items.map(LiveActivityCardItems.init) ?? .factory(cardStyle))
            .drawn(hasLyric: !line.isEmpty, hasDuration: duration > 0, isStale: isStale)
    }

    /// 正在放时进度条从哪一刻走到哪一刻;暂停、不知道曲长时 nil。
    public var progressInterval: ClosedRange<Date>? {
        guard let songStart, duration > 0 else { return nil }
        return songStart...songStart.addingTimeInterval(duration / (rate ?? 1))
    }

    /// 封面文件所在目录,相对用户主目录。跟 `lyrimuse/LiveActivity/widget.entitlements` 里放行的只读路径必须一致。
    public static let artworkDirectory = "Library/Caches/me.yudaotor.lyrimuse/live-activity"
}
