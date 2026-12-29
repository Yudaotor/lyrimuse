import ActivityKit
import SwiftUI
import WidgetKit
import os

private let log = Logger(subsystem: "me.yudaotor.lyrimuse", category: "live-activity-widget")

@main
struct LyricsActivityBundle: WidgetBundle {
    var body: some Widget { LyricsLiveActivity() }
}

/// 画法在 `Sources/lyrimuse/LiveActivity/LiveActivity{Pill,Card}Views.swift`,跟设置里的预览共用。
struct LyricsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LyricsActivityAttributes.self) { context in
            let _ = log.debug("render stale=\(context.isStale)")
            LiveActivityCard(state: context.state, isStale: context.isStale)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) { LiveActivityCard(state: context.state, isStale: context.isStale) }
            } compactLeading: {
                LiveActivityPillLeading(state: context.state, isStale: context.isStale)
            } compactTrailing: {
                LiveActivityPillTrailing(state: context.state, isStale: context.isStale)
            } minimal: {
                LiveActivityCover(name: context.state.art, side: 22)
            }
        }
    }
}
