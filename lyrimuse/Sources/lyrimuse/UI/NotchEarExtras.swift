import AppKit
import LyrimuseCore
import SwiftUI

/// 耳朵里的「收听次数」模块(`NotchEarModule.playCount`):耳机图标 + 这首听到第几次。数字是 `LastfmStatsService.nowPlayingCount`
/// (写法族合并、已把正在放的这一次算进去),跟设置页、歌词窗口那个「第 N 次收听」同一个数。没连 Last.fm、还没取回来时整块留白。
///
/// 服务单例只在这一格上订阅,它别的字段变了最多重算这一格。容器常驻(没数字时也在):换歌时的取数靠它的 onAppear / onChange,
/// 挂在条件内容上会「没数字 → 不渲染 → 永远不取数」,同歌词窗口 `NowPlayingCountBadge`。
struct NotchEarPlayCount: View {
    let title: String
    let artist: String
    let tint: Color
    let alignment: Alignment
    @ObservedObject private var stats = LastfmStatsService.shared

    var body: some View {
        ZStack {
            if stats.isConnected, !title.isEmpty, let count = stats.nowPlayingCount {
                HStack(spacing: 2) {
                    Image(systemName: "headphones")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("\(count)")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                }
                .foregroundStyle(tint.opacity(0.6))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        // 换歌时歌名、歌手常常一前一后到:等 0.3 秒放稳了再取(同 ListenMilestoneCenter),不拿「新歌名|旧歌手」白问一轮。
        .task(id: "\(artist)|\(title)") {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            refresh()
        }
        .accessibilityElement(children: .combine)
    }

    private func refresh() {
        guard !title.isEmpty, LastfmStatsService.shared.isConnected else { return }
        LastfmStatsService.shared.refreshNowPlayingCount(title: title, artist: artist)
    }

    /// 塞进一只耳朵最少要多宽:图标 + 三位数(一千次以上靠 `minimumScaleFactor` 缩一点)。
    static let minWidth: CGFloat = 36
}

/// 耳朵里的「播放器」模块(`NotchEarModule.player`):正在放的那个播放器的图标,跟菜单栏面板那枚来源角标同一个
/// (`PlaybackCoordinator.resolvedPlayerIcon`,网页平台画平台图标)。点它切到那个播放器(`openResolvedPlayer`,网页平台翻到正在放的
/// 那个标签页)。认不出来时整块留白。
///
/// 图标按像素预先光栅化(`NotchIdleAppIcon.bitmap`),跟没有曲目时左耳那枚 App 图标同一个尺寸和做法。来源由父视图每次重画时现读、
/// 当输入传进来(`sourceKey`):同一首里网页平台晚几秒才认出来、同一首歌换了个播放器接着放,`trackKey` 都不变。
struct NotchEarPlayerIcon: View {
    let side: CGFloat
    let scale: CGFloat
    let alignment: Alignment
    let trackKey: String
    var sourceKey: String? = NotchEarPlayerIcon.cacheKey
    /// 图标在后台读好时跟着重画(`AppIconCache`)。
    @ObservedObject private var appIcons = AppIconCache.shared

    var body: some View {
        let coordinator = PlaybackCoordinator.shared
        ZStack {
            if let icon = coordinator.resolvedPlayerIcon, let key = Self.cacheKey,
               let bitmap = NotchIdleAppIcon.bitmap(of: icon, cacheKey: key, pixelSide: Int((side * scale).rounded())) {
                Button {
                    coordinator.openResolvedPlayer()
                } label: {
                    Image(decorative: bitmap, scale: scale)
                        .frame(width: side, height: side)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(coordinator.resolvedPlayerDisplayName ?? "")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        .id("\(trackKey)|\(sourceKey ?? "")")
    }

    /// 位图缓存按来源分:网页平台按平台,别的按取图标用的键(Serato DJ 分 Lite / Pro,`PlaybackCoordinator.playingIconKey`)。
    static var cacheKey: String? {
        if let platform = PlaybackCoordinator.shared.resolvedWebPlatformID { return "web:\(platform)" }
        return LocalPlaybackSource.shared.lastResolvedBundleID.map(PlaybackCoordinator.playingIconKey)
    }
}
