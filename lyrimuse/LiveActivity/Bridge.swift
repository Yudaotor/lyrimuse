import ActivityKit
import Foundation

@objc(LyrimuseLiveActivityBridge)
public final class LyrimuseLiveActivityBridge: NSObject, LiveActivityBridging {
    private typealias LyricsActivity = Activity<LyricsActivityAttributes>

    public var onActivityState: ((String) -> Void)?
    public var onEnablement: ((Bool) -> Void)?

    private let authorization = ActivityAuthorizationInfo()
    private var activity: LyricsActivity?
    private var stateTask: Task<Void, Never>?
    /// 更新和结束排成一串:各开各的 Task 时先后不定,旧的一句可能盖掉新的。
    private var tail: Task<Void, Never>?

    public required override init() {
        super.init()
        let updates = authorization.activityEnablementUpdates
        Task { @MainActor [weak self] in
            for await enabled in updates { self?.onEnablement?(enabled) }
        }
    }

    public var isEnabled: Bool { authorization.areActivitiesEnabled }

    public func adopt() -> Bool {
        let all = LyricsActivity.activities
        let keep = all.first { $0.activityState == .active || $0.activityState == .stale }
        for other in all where other.id != keep?.id {
            Task { await other.end(nil, dismissalPolicy: .immediate) }
        }
        if let keep { hold(keep) }
        return keep != nil
    }

    public func start(state: Data, staleAt: Date) -> String? {
        do {
            hold(try LyricsActivity.request(attributes: LyricsActivityAttributes(), content: try content(state, staleAt)))
            return nil
        } catch {
            return "\(error)"
        }
    }

    public func update(state: Data, staleAt: Date) {
        guard let activity, let content = try? content(state, staleAt) else { return }
        enqueue { await activity.update(content) }
    }

    public func end(completion: @escaping () -> Void) {
        stateTask?.cancel()
        stateTask = nil
        activity = nil
        enqueue {
            for activity in LyricsActivity.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            await MainActor.run { completion() }
        }
    }

    private func content(_ state: Data, _ staleAt: Date) throws -> ActivityContent<LiveActivityState> {
        ActivityContent(state: try JSONDecoder().decode(LiveActivityState.self, from: state), staleDate: staleAt)
    }

    private func enqueue(_ work: @escaping () async -> Void) {
        let previous = tail
        tail = Task {
            await previous?.value
            await work()
        }
    }

    private func hold(_ activity: LyricsActivity) {
        self.activity = activity
        stateTask?.cancel()
        stateTask = Task { @MainActor [weak self] in
            for await state in activity.activityStateUpdates {
                guard !Task.isCancelled else { return }
                self?.onActivityState?("\(state)")
            }
        }
    }
}
