import Foundation

/// 内置 key 所属账号的 Last.fm Pro 到期日。Last.fm 接口只给 `subscriber`、不给到期日:作者本机的定时任务每天读一次订阅页,
/// 把日期发布在镜像上的一个小文件里(`url`),App 读它。账号卡页头 key 那行在内置 key 已开通时写「Pro 至 <日期>」,
/// 离到期不到 `sponsorLeadDays` 天时日期后面带「赞助」。见 12 章决策 205。
public enum LastfmBuiltinProTerm {
    /// 发布文件。镜像的 WAF 只放行 `/lyrimuse/` 下的路径,别挪出去。
    public static let url = URL(string: UpdateSource.mirrorBase + "/lastfm/builtin-pro.json")!
    /// 文件里的核对时间旧过这么久就不显示日期:定时任务停了好几天,日期可能已经不对。
    public static let maxCheckAge: TimeInterval = 7 * 86400
    /// 离到期不到这么多天(到期当天算 0 天)时日期后面带「赞助」。
    public static let sponsorLeadDays = 14

    /// 读到的一份。`until` 是公历年月日(`yyyy-MM-dd`,不带时区,按本机日历比较);`checkedAt` 是作者那边核对的时刻,
    /// `fetchedAt` 是 App 读到的时刻(都是 Unix 秒);`account` 是文件里写的账号,跟内置 key 所属账号对不上就不认。落偏好用。
    public struct Term: Codable, Equatable, Sendable {
        public let until: String
        public let checkedAt: Double
        public let account: String
        public let fetchedAt: Double

        public init(until: String, checkedAt: Double, account: String, fetchedAt: Double) {
            self.until = until
            self.checkedAt = checkedAt
            self.account = account
            self.fetchedAt = fetchedAt
        }
    }

    /// 页头那行怎么画:不写日期,或写到期日(带不带「赞助」)。
    public enum Display: Equatable, Sendable {
        case hidden
        case until(year: Int, month: Int, day: Int, sponsor: Bool)

        public var sponsors: Bool {
            if case let .until(_, _, _, sponsor) = self { return sponsor }
            return false
        }
    }

    /// 解析发布文件 `{"account": "…", "pro_until": "yyyy-MM-dd", "checked_at": ISO8601}`。
    /// `checked_at` 也认 Unix 秒。缺字段、日期不是真实存在的一天返回 nil。
    public static func parse(_ data: Data, fetchedAt: Date) -> Term? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = root["account"] as? String, !account.isEmpty,
              let until = root["pro_until"] as? String, ymd(until) != nil,
              let checked = checkedAt(root["checked_at"]) else { return nil }
        return Term(until: until, checkedAt: checked, account: account, fetchedAt: fetchedAt.timeIntervalSince1970)
    }

    /// 该不该再读一次:跟内置 key 的 Pro 查询同频,上次读过(读到或确认没有)旧过 `LastfmAccountPro.ttl`,
    /// 且离上一次没读成已过 `LastfmAccountPro.retryAfterFailure`。
    public static func due(lastFetch: Date?, lastFailure: Date?, now: Date) -> Bool {
        if let lastFailure, now.timeIntervalSince(lastFailure) < LastfmAccountPro.retryAfterFailure { return false }
        guard let lastFetch else { return true }
        return now.timeIntervalSince(lastFetch) >= LastfmAccountPro.ttl
    }

    /// 页头写不写日期。不写:没有这份、账号对不上、核对时间旧过 `maxCheckAge`、到期日已过(本机日历的今天晚于它)。
    public static func display(_ term: Term?, account: String, now: Date, calendar: Calendar = .current) -> Display {
        guard let term, term.account.caseInsensitiveCompare(account) == .orderedSame,
              now.timeIntervalSince1970 - term.checkedAt <= maxCheckAge,
              let (y, m, d) = ymd(term.until),
              let end = date(year: y, month: m, day: d, calendar: calendar),
              let left = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: end)).day,
              left >= 0 else { return .hidden }
        return .until(year: y, month: m, day: d, sponsor: left < sponsorLeadDays)
    }

    /// 年月日在这个日历里的那一天(取正午,格式化时不会因时区跨到前后一天);不存在的日子返回 nil。
    public static func date(year: Int, month: Int, day: Int, calendar: Calendar = .current) -> Date? {
        var c = DateComponents()
        (c.year, c.month, c.day, c.hour) = (year, month, day, 12)
        guard c.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: c)
    }

    /// `debug/lastfm-builtin-pro?until=…` 造的一份:到期日照写,核对时间是 `checkedDaysAgo` 天前。
    public static func debugTerm(until: String, checkedDaysAgo: Int, account: String, now: Date) -> Term? {
        guard ymd(until) != nil else { return nil }
        let checked = now.timeIntervalSince1970 - Double(checkedDaysAgo) * 86400
        return Term(until: until, checkedAt: checked, account: account, fetchedAt: now.timeIntervalSince1970)
    }

    /// `yyyy-MM-dd` 拆成公历年月日;格式不对或不是真实存在的一天返回 nil。
    public static func ymd(_ s: String) -> (Int, Int, Int)? {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(identifier: "UTC")!
        var c = DateComponents()
        (c.year, c.month, c.day) = (y, m, d)
        return c.isValidDate(in: gregorian) ? (y, m, d) : nil
    }

    private static func checkedAt(_ raw: Any?) -> Double? {
        switch raw {
        case let n as NSNumber:
            guard CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue > 0 else { return nil }
            return n.doubleValue
        case let s as String:
            let plain = ISO8601DateFormatter()
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return (plain.date(from: s) ?? fractional.date(from: s))?.timeIntervalSince1970
        default:
            return nil
        }
    }
}
