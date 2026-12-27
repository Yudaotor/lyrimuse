import Foundation

/// 自动保存没存成之后,什么时候再存一次。`Content` 是要存的那份内容。
///
/// 输入停下来触发的那次:内容跟没存成的那份一样就不再存。报失败本身会再触发一次「有变化」,照存就停不下来。
/// 用户翻页、关窗、回到 App 时:没存成的再试一次(`retryGap` 之内只试一次),外面的原因可能已经解决了,不能一直等用户再改点什么。
/// 见 14 章决策 394。
public struct FailedSaveGate<Content: Equatable> {
    public static var retryGap: TimeInterval { 5 }

    private struct Failure {
        var content: Content
        var message: String?
        var at: TimeInterval
    }

    private var failure: Failure?

    public init() {}

    /// 上次没存成时报的那句话。
    public var failedMessage: String? { failure?.message }

    /// `now` 用单调时钟(`ProcessInfo.systemUptime`)。
    public mutating func saveFailed(_ content: Content, message: String?, now: TimeInterval) {
        failure = Failure(content: content, message: message, at: now)
    }

    public mutating func saved() { failure = nil }

    public func allowsAutosave(_ content: Content, dirty: Bool) -> Bool {
        dirty && failure?.content != content
    }

    public func allowsRetry(dirty: Bool, now: TimeInterval) -> Bool {
        guard dirty, let failure else { return false }
        return now - failure.at >= Self.retryGap
    }
}
