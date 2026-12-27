import Foundation
import LyrimuseCoreBase

/// 引导里跟「这项权限替这个播放器做什么」有关的判断。用途枚举(`automationUse` 等)在这一层,所以不放进 `OnboardingFlow` 本体。
public extension OnboardingFlow {

    // MARK: - 权限行写的用处

    /// 完全磁盘访问那一行写的用处,一种一句。
    enum FullDiskAccessPurpose: CaseIterable, Sendable {
        case lyrics, queue, transcripts, songCache

        init(_ use: PlaybackPlayer.FullDiskAccessUse) {
            switch use {
            case .readsLyricsAndQueue, .readsLyricsQueueFavoritesAndCovers: self = .lyrics
            case .readsQueue: self = .queue
            case .readsTranscripts: self = .transcripts
            case .readsSongCache: self = .songCache
            }
        }
    }

    /// 辅助功能那一行写的用处,一种一句。各家能用的按钮不全一样,只归到都成立的说法上。
    enum AccessibilityPurpose: CaseIterable, Sendable {
        /// 有喜欢按钮,也能在失去系统媒体焦点时控制播放。
        case favorites
        /// 有循环按钮(没有喜欢),也能在失去系统媒体焦点时控制播放。
        case playMode
        /// 校准进度,有随机、循环按钮。
        case progress
        /// 随机、循环和音量,播放控制不靠这项权限。
        case modeAndVolume
        /// 只有播放控制。
        case transport

        init(_ use: PlaybackPlayer.AccessibilityUse) {
            switch use {
            case .switchesPlayMode, .controlsPlayback, .switchesModeAndTransport, .pressesPlayBar: self = .favorites
            case .pressesPlayMode, .refinesProgress, .calibratesAndPressesPlayMode, .calibratesAndPressesRepeat: self = .playMode
            case .calibratesProgress: self = .progress
            case .adjustsModeAndVolume: self = .modeAndVolume
            case .controlsTransport: self = .transport
            }
        }
    }

    /// 按用处归组,组的顺序即枚举顺序,组内保持传入的顺序。不要这项权限的播放器不出现。
    static func fullDiskAccessPurposes(_ players: [PlaybackPlayer])
        -> [(purpose: FullDiskAccessPurpose, players: [PlaybackPlayer])] {
        grouped(players) { $0.fullDiskAccessUse.map(FullDiskAccessPurpose.init) }
    }

    /// 同上,辅助功能。
    static func accessibilityPurposes(_ players: [PlaybackPlayer])
        -> [(purpose: AccessibilityPurpose, players: [PlaybackPlayer])] {
        grouped(players) { $0.accessibilityUse.map(AccessibilityPurpose.init) }
    }

    private static func grouped<P: CaseIterable & Hashable>(_ players: [PlaybackPlayer], by purpose: (PlaybackPlayer) -> P?)
        -> [(purpose: P, players: [PlaybackPlayer])] {
        let groups = Dictionary(grouping: players, by: purpose)
        return P.allCases.compactMap { p in groups[p].map { (p, $0) } }
    }

    // MARK: - 收尾页合并那一行

    /// 合并那一行的小字说什么。
    enum OptionalImpact: Equatable {
        /// 不影响歌词,开了进度更准、控制更全。
        case playback
        /// 只差完全磁盘访问:不影响歌词,跟进度、控制也无关。
        case extras
        /// 这几家靠自动化权限读曲目(`automationUse == .readsTrack`),没开时歌词可能不对或不出现,不能说「不影响」。
        case lyrics([PlaybackPlayer])
    }

    static func optionalImpact(_ optional: [ReadinessItem]) -> OptionalImpact {
        let trackReaders = optional.compactMap { item -> PlaybackPlayer? in
            guard case .automation(let player) = item.kind, player.automationUse == .readsTrack else { return nil }
            return player
        }
        if !trackReaders.isEmpty { return .lyrics(trackReaders) }
        return optional.allSatisfy { $0.kind == .fullDiskAccess } ? .extras : .playback
    }
}
