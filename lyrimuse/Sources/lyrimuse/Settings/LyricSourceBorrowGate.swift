import Foundation
import LyrimuseCore
import OSLog

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "source-borrow")

/// App 里借歌词来源的接口取数(Core `LyricSourceBorrow`)都从这两个入口问。读的是设置里此刻的歌词来源开关
/// (`FeatureSettingsStore.lyricsSources`),每次现读、不存副本:切换开关后下一次取数就按新值走。
/// 关着没问的打一行调试级日志(不落盘)。
extension LyricsSource {
    /// 这个来源开着才许借它的接口做 `use` 这件事。
    @MainActor
    func borrowAllowed(for use: LyricSourceBorrow.Use) -> Bool {
        let on = LyricSourceBorrow.allowed(self, enabledSources: FeatureSettingsStore.shared.lyricsSources)
        if !on { noteBorrowOff(use) }
        return on
    }

    /// 借这个来源的接口取一样东西之前怎么走:`known` 是记着的结论(没记为 nil),记着就照用;没记着时来源开着才问。
    @MainActor
    func borrowStep<Conclusion>(for use: LyricSourceBorrow.Use, known: Conclusion?) -> LyricSourceBorrow.Step<Conclusion> {
        let step = LyricSourceBorrow.step(self, known: known, enabledSources: FeatureSettingsStore.shared.lyricsSources)
        if case .off = step { noteBorrowOff(use) }
        return step
    }

    private func noteBorrowOff(_ use: LyricSourceBorrow.Use) {
        logger.debug("\(rawValue, privacy: .public) is switched off in the lyric source list, not asked for \(use.rawValue, privacy: .public)")
    }
}
