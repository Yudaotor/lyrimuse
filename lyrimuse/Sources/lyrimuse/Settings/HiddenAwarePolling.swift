import Combine
import Foundation
import LyrimuseCore

extension HiddenAwarePoller {
    /// App 里几处常驻轮询,各自补拍错开多久写在一起:同时恢复时从 0 到 3 秒依次来。
    enum Site: String, CaseIterable {
        case unknownPlayer = "unknown-player"
        case lastfmMirror = "lastfm-mirror"
        case listenBrainzSubmit = "listenbrainz-submit"
        case lastfmFeed = "lastfm-feed"
        case statsCache = "stats-cache"
        case lyricsSweep = "lyrics-sweep"

        var catchUpDelay: TimeInterval {
            switch self {
            case .unknownPlayer: 0
            case .lastfmMirror: 0.6
            case .listenBrainzSubmit: 1.2
            case .lastfmFeed: 1.8
            case .statsCache: 2.4
            case .lyricsSweep: 3
            }
        }

        /// 结果会变成系统通知的放慢到 60 秒一拍,只给界面看的停表。
        var whileHidden: WhileHidden {
            switch self {
            case .unknownPlayer, .lastfmMirror, .listenBrainzSubmit, .lyricsSweep: .every(60)
            case .lastfmFeed, .statsCache: .paused
            }
        }
    }

    /// 5 秒一拍的常驻轮询。停表的两处(收听统计)另看有没有别的地方在显示它们(`StatsAudience`)。
    convenience init(_ site: Site, tolerance: TimeInterval = 2, action: @escaping @MainActor () -> Void) {
        let statsOnly = site.whileHidden == .paused
        self.init(name: site.rawValue, interval: 5, tolerance: tolerance, whileHidden: site.whileHidden, catchUpDelay: site.catchUpDelay,
                  isHidden: { statsOnly ? StatsAudience.isAway : ScreenVisibility.shared.isHidden },
                  changes: statsOnly ? StatsAudience.changes : ScreenVisibility.shared.changes.eraseToAnyPublisher(),
                  action: action)
    }
}

/// 收听统计此刻有没有人看得见。屏幕看不见时还有两处在显示它:看得见的网页副屏、锁屏上的灵动岛。
@MainActor
enum StatsAudience {
    static var isAway: Bool {
        ScreenVisibility.shared.isHidden && !ScreenVisibility.shared.lockScreenShowsNotch && !WebLyricsServer.screen.screens.hasVisibleViewer
    }

    static var changes: AnyPublisher<Void, Never> {
        ScreenVisibility.shared.changes.merge(with: WebLyricsServer.screen.screens.visibleViewersChanged).eraseToAnyPublisher()
    }
}
