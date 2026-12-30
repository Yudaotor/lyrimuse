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
        case browserExtension = "browser-extension"
        case automationAlert = "automation-alert"

        /// 看得见时几秒一拍。
        var interval: TimeInterval { self == .automationAlert ? 30 : 5 }

        var catchUpDelay: TimeInterval {
            switch self {
            case .unknownPlayer: 0
            case .browserExtension: 0.3
            case .lastfmMirror: 0.6
            case .listenBrainzSubmit: 1.2
            case .lastfmFeed: 1.8
            case .automationAlert: 2.1
            case .statsCache: 2.4
            case .lyricsSweep: 3
            }
        }

        /// 结果会变成系统通知的放慢到 60 秒一拍,只给界面看的停表。
        var whileHidden: WhileHidden {
            switch self {
            case .unknownPlayer, .lastfmMirror, .listenBrainzSubmit, .lyricsSweep, .browserExtension: .every(60)
            case .lastfmFeed, .statsCache, .automationAlert: .paused
            }
        }

        /// 没在放歌时放慢到几秒一拍;不分档的为 nil。这两处只读主轮询记下的那份观察(`MediaControlClient.lastUngatedNowPlaying`),
        /// 没在放歌时主轮询自己 10 秒才更新一次它,走得更勤读到的也是同一份。见 14 章决策 389。
        var idleInterval: TimeInterval? {
            switch self {
            case .unknownPlayer, .browserExtension: 10
            case .lastfmMirror, .listenBrainzSubmit, .lastfmFeed, .statsCache, .lyricsSweep, .automationAlert: nil
            }
        }

        /// 只给收听统计用:屏幕看不见时另看有没有别的地方在显示它们(`StatsAudience`)。
        var statsOnly: Bool { self == .lastfmFeed || self == .statsCache }
    }

    /// 表里那几处常驻轮询。`busy`:没在放歌也别放慢(手上有一笔要连着看几拍才算数的)。名单外的播放器在放时 App 自己算没在放歌,
    /// 不给这一项的话提示要多等两倍。
    convenience init(_ site: Site, tolerance: TimeInterval = 2, busy: @escaping @MainActor () -> Bool = { false },
                     action: @escaping @MainActor () -> Void) {
        let statsOnly = site.statsOnly
        let idle = site.idleInterval.map { interval in
            Idle(interval: interval, isIdle: { !LocalPlaybackSource.shared.isPlayingNow && !busy() },
                 // `@Published` 在赋值前发,推到下一拍再读。
                 changes: LocalPlaybackSource.shared.$isPlayingNow.removeDuplicates().dropFirst().map { _ in () }
                     .receive(on: DispatchQueue.main).eraseToAnyPublisher())
        }
        self.init(name: site.rawValue, interval: site.interval, tolerance: tolerance, whileHidden: site.whileHidden, catchUpDelay: site.catchUpDelay,
                  idle: idle, isHidden: { statsOnly ? StatsAudience.isAway : ScreenVisibility.shared.isHidden },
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

/// 播放位置此刻有没有界面在用:屏幕看不见时还有锁屏上的灵动岛、看得见的网页副屏、连着的 OBS 页面。没有就停掉几家播放器的
/// 播放头复查(`PlayheadSliderAudience`),又有了当场补一次。
@MainActor
enum PositionAudience {
    private static var sub: AnyCancellable?

    static var isAway: Bool { StatsAudience.isAway && WebLyricsServer.obs.viewerCount == 0 }

    static var changes: AnyPublisher<Void, Never> {
        // `viewerCount` 在赋值前发,推到下一拍再读。
        let obs = WebLyricsServer.obs.$viewerCount.map { $0 > 0 }.removeDuplicates().map { _ in () }.receive(on: DispatchQueue.main)
        return StatsAudience.changes.merge(with: obs).eraseToAnyPublisher()
    }

    static func start() {
        guard sub == nil else { return }
        sub = changes.sink { _ in MainActor.assumeIsolated { update() } }
        update()
    }

    private static func update() {
        let away = isAway
        guard away != PlayheadSliderAudience.isAway else { return }
        PlayheadSliderAudience.setAway(away)
        if !away { LocalPlaybackSource.shared.recheckSliderPosition() }
    }
}
