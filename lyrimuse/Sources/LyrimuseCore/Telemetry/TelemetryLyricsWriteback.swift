import Foundation
import LyrimuseCoreBase

/// 每日活动里歌词写回的效果计数(`writeback`):`auto` 是实验室「自动写入歌曲文件」,引擎按天记在 `engineFileName`
/// (lyricswritebackstats.go,形状样例 shared/testdata/lyrics-writeback-stats/),发心跳时并进来(`merging`);`manual` 是歌词管理
/// 「写入歌曲文件…」,App 自己记(`TelemetryActivity.noteManualWriteback`)。只有结论和枚举原因,不带路径、歌名、歌词。
/// 名单跟 Worker 的 WRITEBACK_MODES / WRITEBACK_OUTCOMES / WRITEBACK_REASON_OUTCOMES / WRITEBACK_REASONS 逐字一致(含顺序),
/// selftest telemetry 组核对。见 14 章决策 319。
public enum TelemetryLyricsWriteback {
    public static let modes = ["auto", "manual"]
    /// 写成了:`written`;`overwritten` 是换掉了别的软件写的歌词(已先备份),不再算进 `written`;`plain_text` 是前两样里
    /// 只写了歌词文字的(Apple Music 的曲目),跟前两样重叠。
    public static let outcomes = ["written", "overwritten", "plain_text"]
    /// 没写成:`skipped:<原因>` 是写之前就停下(查文件不能写、已是这份、别的软件写的没开覆盖、手动时点了之后查文件没过),
    /// `failed:<原因>` 是写的过程中失败(含覆盖前备份不成)。
    public static let reasonOutcomes = ["skipped", "failed"]
    /// 原因:引擎的错误码(`LyricsWriteback.engineErrorCodes`),加 `foreign`(别的软件写的、没开覆盖)、`up_to_date`(文件里已是这份)、
    /// `unknown`(引擎没回错误码:超时、没响应)。
    public static let reasons = LyricsWriteback.engineErrorCodes + ["foreign", "up_to_date", "unknown"]
    public static let keys: [String] = outcomes + reasonOutcomes.flatMap { outcome in reasons.map { "\(outcome):\($0)" } }
    /// 引擎写的状态文件名,跟 lyricswritebackstats.go 的 lyricsWritebackStatsPath 一致。
    public static let engineFileName = "lyrimuse-lyrics-writeback-stats.json"

    /// `skipped` / `failed` 加原因的键;名单外的原因和 nil 记 `unknown`。
    public static func key(_ outcome: String, reason: String?) -> String {
        "\(outcome):\(reason.flatMap { reasons.contains($0) ? $0 : nil } ?? "unknown")"
    }

    /// 歌词管理里手动写一次的结论:`probeError` 是点了之后查文件没过(引擎没回码时传 `unknown`),`writeError` 是写的时候失败;
    /// 都没有就是写成了,`replacedForeign` 为真记 `overwritten`,`plainText` 为真另记 `plain_text`。
    public static func manualKeys(probeError: String? = nil, writeError: String? = nil, replacedForeign: Bool = false,
                                  plainText: Bool = false) -> [String] {
        if let probeError { return [key("skipped", reason: probeError)] }
        if let writeError { return [key("failed", reason: writeError)] }
        return [replacedForeign ? "overwritten" : "written"] + (plainText ? ["plain_text"] : [])
    }

    /// 引擎状态文件里的各天(日期 → 键 → 次数):名单外的键、不是正整数的值丢掉,次数封顶 `TelemetryActivity.maxCount`;
    /// 读不到、解析不了为空。
    public static func engineDays(from data: Data?) -> [String: [String: Int]] {
        guard let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let days = object["days"] as? [String: Any] else { return [:] }
        let known = Set(keys)
        var out: [String: [String: Int]] = [:]
        for (day, value) in days {
            guard isDay(day), let counts = value as? [String: Any] else { continue }
            var kept: [String: Int] = [:]
            for (key, n) in counts {
                guard known.contains(key), let n = n as? Int, n > 0 else { continue }
                kept[key] = min(n, TelemetryActivity.maxCount)
            }
            if !kept.isEmpty { out[day] = kept }
        }
        return out
    }

    /// `YYYY-MM-DD` 形状的日期。
    static func isDay(_ s: String) -> Bool {
        let chars = Array(s.utf8)
        return chars.count == 10 && chars.enumerated().allSatisfy { i, c in i == 4 || i == 7 ? c == UInt8(ascii: "-") : (48...57).contains(c) }
    }

    /// 心跳带的活动(`days`,`TelemetryActivity.completedDays`)补上引擎记的自动写入:`today` 之前、不早于 `notBefore`
    /// (上次发心跳那天和打开遥测那天里晚的那个;早于它的已随心跳发出,或是遥测关着时记的)的每一天,有活动就填进它的
    /// `writeback["auto"]`,没有就另加一天只带这一项。合起来最多 `TelemetryActivity.maxStoredDays` 天,多了丢最早的。
    public static func merging(engine: [String: [String: Int]], into days: [TelemetryActivityDay], today: String,
                               notBefore: String?) -> [TelemetryActivityDay] {
        var merged = days
        for (day, counts) in engine where day < today && !(notBefore.map { day < $0 } ?? false) {
            if let i = merged.firstIndex(where: { $0.day == day }) {
                merged[i].writeback["auto"] = counts
            } else {
                merged.append(TelemetryActivityDay(day: day, writeback: ["auto": counts]))
            }
        }
        return Array(merged.sorted { $0.day < $1.day }.suffix(TelemetryActivity.maxStoredDays))
    }
}
