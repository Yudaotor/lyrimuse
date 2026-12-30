import Foundation

/// 比较播放器装的版本和我们实测过的最高版本,只看主版本号(前 `parts` 段数字)。
public enum PlayerVersionCompare {
    /// 把版本号里的数字段取出来(非数字当分隔符)。"2.1.0" → [2,1,0]、"1.3.14.3042" → [1,3,14,3042]。
    public static func numericSegments(_ version: String) -> [Int] {
        version.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    }

    /// 主版本:前 `parts` 段数字。reAMP(parts 1)"2.1.0" → [2];Spotify(parts 2)"1.4.9" → [1,4]。
    public static func major(_ version: String, parts: Int) -> [Int] {
        Array(numericSegments(version).prefix(max(parts, 1)))
    }

    /// 主版本号的展示文字,用「.」连。reAMP → "2";Spotify → "1.4"。读不出数字时为空串。
    public static func majorLabel(_ version: String, parts: Int) -> String {
        major(version, parts: parts).map(String.init).joined(separator: ".")
    }

    /// 装的主版本严格大于实测过的最高主版本。任一边读不出数字一律不算(返回 false)。
    public static func isStale(installed: String, testedHighest: String, parts: Int) -> Bool {
        let a = major(installed, parts: parts)
        let b = major(testedHighest, parts: parts)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return lexicographicallyGreater(a, b)
    }

    /// 两个主版本号文字按数值比大小,"3" > "2"、"1.10" > "1.9"。
    public static func majorLabelGreater(_ lhs: String, than rhs: String) -> Bool {
        lexicographicallyGreater(numericSegments(lhs), numericSegments(rhs))
    }

    static func lexicographicallyGreater(_ a: [Int], _ b: [Int]) -> Bool {
        for i in 0..<Swift.max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}
