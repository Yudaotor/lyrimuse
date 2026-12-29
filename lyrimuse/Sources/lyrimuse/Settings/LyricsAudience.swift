import AppKit
import Combine
import LyrimuseCore

/// 此刻有没有地方在按播放位置显示歌词:至少一处界面开着,而且看得见(`PositionAudience`)。
@MainActor
enum LyricsAudience {
    private static var sub: AnyCancellable?

    static var isPresent: Bool {
        if PositionAudience.isAway { return false }
        let s = AppSettings.shared
        return s.classicOverlayEnabled || s.notchOverlayEnabled || s.showLyricsInMenuBar || s.showLyricsInTouchBar
            || WebLyricsServer.obs.viewerCount > 0 || WebLyricsServer.screen.screens.hasVisibleViewer || LyricsWindowPresence.isVisible
    }

    static var changes: AnyPublisher<Void, Never> {
        let s = AppSettings.shared
        return PositionAudience.changes
            .merge(with: s.$classicOverlayEnabled.map { _ in () }, s.$notchOverlayEnabled.map { _ in () }, s.$showLyricsInMenuBar.map { _ in () },
                   s.$showLyricsInTouchBar.map { _ in () }, LyricsWindowPresence.changes)
            .eraseToAnyPublisher()
    }

    /// 没人看时不替用户加载网页版的文字稿(`SpotifyWebTranscriptLoader`),也不给「播客」的文字稿对时(`ApplePodcastAligner`)、
    /// 不给 Plexamp 新起的歌校准开播(`PlexampStartCalibration`)。
    static func start() {
        guard sub == nil else { return }
        // 设置项的 `$` 在赋值前发,推到下一拍再读。
        sub = changes.receive(on: DispatchQueue.main).map { _ in MainActor.assumeIsolated { isPresent } }.prepend(isPresent).removeDuplicates()
            .sink {
                SpotifyWebTranscriptLoader.shared.setWatched($0)
                ApplePodcastAligner.shared.setWatched($0)
                PlexampStartCalibration.setWatched($0)
            }
    }
}

/// 歌词窗口(整窗、迷你)和菜单栏面板此刻有没有一扇看得见。
@MainActor
enum LyricsWindowPresence {
    private static let kinds: Set<String> = ["lyrics-window", "lyrics-mini", "menubar-panel"]

    static var isVisible: Bool {
        NSApp.windows.contains { window in
            guard window.isVisible, WindowSurfaceState.occlusionVisible(window) else { return false }
            return CrashOpenWindows.kind(identifier: window.identifier?.rawValue, className: NSStringFromClass(type(of: window)),
                                         isSheet: window.isSheet, isTitled: window.styleMask.contains(.titled)).map(kinds.contains) ?? false
        }
    }

    static var changes: AnyPublisher<Void, Never> {
        let names = [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification]
        // `willClose` 那一刻窗口还算可见,推到下一拍再看。
        return Publishers.MergeMany(names.map { NotificationCenter.default.publisher(for: $0) }).map { _ in () }
            .receive(on: DispatchQueue.main).eraseToAnyPublisher()
    }
}
