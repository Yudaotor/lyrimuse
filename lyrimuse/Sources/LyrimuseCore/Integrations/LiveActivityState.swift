import Foundation

/// 交给系统显示的一帧实时活动内容。
///
/// 这份文件主程序(LyrimuseCore)、`lyrimuse/LiveActivity/` 的扩展和桥各编一遍,只能依赖 Foundation。
/// App 更新后,旧的扩展进程可能还在画新数据,所以字段只加可选的、不改名、不改类型。
/// 编码后连同附带信息不能超过 4 KB,超了系统会不报错地丢掉整次更新,封面因此只带文件名。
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

    public var title: String
    public var artist: String
    /// 点开的卡片上那一句,空串不画。
    public var line: String
    public var rows: [Row]
    /// 正在放时这首歌折算出来的开头时刻(按倍速折算过),进度条由系统自己走;暂停时为 nil,进度条停在 `position`。
    public var songStart: Date?
    /// 正在放、而且不是一倍速时的倍速;一倍速、暂停时 nil。
    public var rate: Double?
    public var position: Double
    public var duration: Double
    /// 封面文件名,胶囊和卡片用同一张。
    public var art: String?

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

    /// 卡片上画出来的那一句。跟胶囊里的几行是同一句,方向也一样。
    public var displayLine: String { Self.directed(line, rtl: rows.first?.rtl) }

    /// `Text` 按头一个有方向的字母定段落方向,跟整句的方向不一定一样;前面加一个不占宽的方向标记(RLM / LRM)定住。
    private static func directed(_ text: String, rtl: Bool?) -> String {
        guard let rtl else { return text }
        return (rtl ? "\u{200F}" : "\u{200E}") + text
    }

    /// 正在放时进度条从哪一刻走到哪一刻;暂停、不知道曲长时 nil。
    public var progressInterval: ClosedRange<Date>? {
        guard let songStart, duration > 0 else { return nil }
        return songStart...songStart.addingTimeInterval(duration / (rate ?? 1))
    }

    /// 封面文件所在目录,相对用户主目录。跟 `lyrimuse/LiveActivity/widget.entitlements` 里放行的只读路径必须一致。
    public static let artworkDirectory = "Library/Caches/me.yudaotor.lyrimuse/live-activity"
}
