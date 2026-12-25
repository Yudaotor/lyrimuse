import Foundation
import os

/// 「文字稿跟随声音」跟轮询之间的交接:轮询认出插了广告的单集就登记在这里,App 侧听声音的那一头取走。
/// 桌面版和各浏览器各登记各的(两边同时有单集时每拍都会各读一遍)。见 02 章决策 423。
public enum TranscriptAlignment {
    public struct Target: Equatable, Sendable {
        public var episodeID: String
        public var title: String
        public var show: String
        /// 会话比单集原长多出多少秒。
        public var inserted: Double
        /// 引擎给的文字稿,时间是没插广告的;还没有时为 nil。
        public var transcript: ApplePodcastTranscripts.Transcript?

        public init(episodeID: String, title: String, show: String, inserted: Double, transcript: ApplePodcastTranscripts.Transcript?) {
            self.episodeID = episodeID
            self.title = title
            self.show = show
            self.inserted = inserted
            self.transcript = transcript
        }
    }

    private struct State {
        var enabled = false
        var targets: [String: Target] = [:]
        var sink: (@Sendable () -> Void)?
    }

    private static let state = OSAllocatedUnfairLock<State>(initialState: State())

    public static var isEnabled: Bool { state.withLock { $0.enabled } }

    public static func setEnabled(_ on: Bool) {
        state.withLock { s in
            s.enabled = on
            if !on { s.targets = [:] }
        }
    }

    /// 登记的单集变了就调一次,在轮询的后台线程上。
    public static func setSink(_ sink: (@Sendable () -> Void)?) { state.withLock { $0.sink = sink } }

    public static func target(bundleID: String?) -> Target? { state.withLock { s in bundleID.flatMap { s.targets[$0] } } }

    static func note(_ target: Target?, bundleID: String) {
        let sink: (@Sendable () -> Void)? = state.withLock { s in
            guard s.targets[bundleID] != target, target == nil || s.enabled else { return nil }
            s.targets[bundleID] = target
            return s.sink
        }
        sink?()
    }
}
