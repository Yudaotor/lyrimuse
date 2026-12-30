import Foundation

/// 「解析决策」里各歌词源这一轮的回话,按四类排好:给了候选、没给候选、没问成(未应答)、跳过没问。
///
/// 引擎判决逐源记着没给候选的源问没问成(`sources_empty` / `sources_unanswered`,跟候选明细一起在旁路文件里)。老判决没有这两份,
/// 名单只能拿当前启用的源减出来,分不清是没问成还是答了没有:全归「没给候选」,别说成未应答。见 11 章决策 214。
public struct DecisionSourceReplies: Equatable, Sendable {
    /// 给了候选的(哪怕被判不可用)。
    public let candidates: [String]
    /// 没给候选的。`isRecorded` 时都是正常答完的;否则原因不明。
    public let empty: [String]
    /// 没问成的:超时、连不上、报错、被限流。老判决恒为空。
    public let unanswered: [String]
    /// 冷却等原因没去问的。换个写法时被跳过、原名问成了的归 `empty`,不在这里。
    public let skipped: [String]
    /// 判决里有没有逐源记录。
    public let isRecorded: Bool

    /// 「几个源返回候选」的分母。
    public var asked: Int { candidates.count + empty.count + unanswered.count }
    /// 有没有可列的:老判决一个候选都没有时不列,减出来的名单什么也说明不了。
    public var isListable: Bool { isRecorded || !candidates.isEmpty }

    /// `enabled`:当前启用的源,按用户排的先后;名单都照它排,已经关掉的排在后面。
    public init(responded: [String]?, skipped: [String]?, empty: [String]?, unanswered: [String]?, enabled: [String]) {
        let candidates = responded ?? [], skipped = skipped ?? []
        func ordered(_ names: [String]) -> [String] {
            enabled.filter(names.contains) + names.filter { !enabled.contains($0) }
        }
        self.candidates = candidates
        isRecorded = empty != nil || unanswered != nil
        self.empty = isRecorded ? ordered(empty ?? []) : enabled.filter { !candidates.contains($0) && !skipped.contains($0) }
        self.unanswered = ordered(unanswered ?? [])
        self.skipped = skipped.filter { !(empty ?? []).contains($0) }
    }
}
