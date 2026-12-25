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

        public init(text: String, start: Date? = nil, end: Date? = nil, progress: Double? = nil) {
            self.text = text
            self.start = start
            self.end = end
            self.progress = progress
        }
    }

    public var title: String
    public var artist: String
    /// 点开的卡片上那一句,空串不画。
    public var line: String
    public var rows: [Row]
    /// 正在放时这首歌折算出来的开头时刻,进度条由系统自己走;暂停时为 nil,进度条停在 `position`。
    public var songStart: Date?
    public var position: Double
    public var duration: Double
    public var artSmall: String?
    public var artLarge: String?

    public init(
        title: String = "", artist: String = "", line: String = "", rows: [Row] = [], songStart: Date? = nil,
        position: Double = 0, duration: Double = 0, artSmall: String? = nil, artLarge: String? = nil
    ) {
        self.title = title
        self.artist = artist
        self.line = line
        self.rows = rows
        self.songStart = songStart
        self.position = position
        self.duration = duration
        self.artSmall = artSmall
        self.artLarge = artLarge
    }

    /// 封面文件所在目录,相对用户主目录。跟 `lyrimuse/LiveActivity/widget.entitlements` 里放行的只读路径必须一致。
    public static let artworkDirectory = "Library/Caches/me.yudaotor.lyrimuse/live-activity"
}
