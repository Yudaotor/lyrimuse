import Foundation

/// 所有 ListenBrainz 请求排同一个队(`ListenBrainzReadAPI.RateGate`):两次之间至少 1 秒,读限速头,429 和用完一窗时停到解禁;
/// 连续连不上时整条队列退避(同 Last.fm 那条队列)。
///
/// 前台(翻页、喜欢、基线、用户正在看的展示面)先放行:有前台请求在等时后台请求(首次全量 / 重建逐页、补号、地区)不拿许可。
/// 见 12 章决策 185。
public actor ListenBrainzRateLimiter {
    public enum Priority: Sendable { case foreground, background }

    private var gate: ListenBrainzReadAPI.RateGate
    private var foregroundWaiting = 0
    /// 放行的先后(单测用),最多留最近 64 个。
    public private(set) var grantLog: [Priority] = []

    public init(interval: TimeInterval = ListenBrainzReadAPI.RateGate.minInterval) {
        gate = ListenBrainzReadAPI.RateGate(interval: interval)
    }

    /// 拿发请求的许可。闸要等的时间超过 `maxWait` 就不发,返回 false;后台给前台让路的那段不算进 `maxWait`。
    public func acquire(maxWait: TimeInterval, priority: Priority = .foreground) async -> Bool {
        if priority == .foreground { foregroundWaiting += 1 }
        defer { if priority == .foreground { foregroundWaiting -= 1 } }
        while true {
            let wait = gate.delay(now: Date())
            guard wait <= maxWait else { return false }
            if wait <= 0, priority == .foreground || foregroundWaiting == 0 {
                gate.noteSent(now: Date())
                grantLog.append(priority)
                if grantLog.count > 64 { grantLog.removeFirst(grantLog.count - 64) }
                return true
            }
            try? await Task.sleep(for: .seconds(max(wait, gate.interval / 4)))
            if Task.isCancelled { return false }
        }
    }

    public func note(status: Int?, headers: ListenBrainzReadAPI.RateHeaders) {
        gate.noteResponse(status: status, headers: headers, now: Date())
    }

    /// 请求没拿到回包时调。链路层面的失败(`LastfmRequestGate.isTransportFailure`,取消不算)计入退避;返回这次开始停多少秒,没开始停为 nil。
    public func noteFailure(_ error: Error) -> TimeInterval? {
        guard LastfmRequestGate.isTransportFailure(error) else { return nil }
        return gate.noteTransportFailure(now: Date())
    }

    /// 因为连不上停着。
    public func isUnreachable() -> Bool {
        gate.isUnreachable(now: Date())
    }

    /// 被 429 或用完一窗停着时到什么时候,没停着 nil。
    public func cooldownUntil() -> Date? {
        gate.isCoolingDown(now: Date()) ? gate.cooldownUntil : nil
    }
}
