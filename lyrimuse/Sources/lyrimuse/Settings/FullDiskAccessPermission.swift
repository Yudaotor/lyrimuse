import AppKit
import Combine
import Foundation
import LyrimuseCore
import SwiftUI

/// 「完全磁盘访问」的**唯一状态源**,设置页「播放器」那张卡和引导页那一步共用。
///
/// 结论只认引擎发布的 `LocalCacheAccess`:授权两个进程共用一份,却在每个进程里各自生效,
/// 真正去读客户端容器的是引擎(见 `LocalCacheAccess` 头注)。这里只做三件事:
/// 哪几家要摆出来(`visiblePlayers`)、把这几家合成一个结论(`grant`)、「重启后台服务」之后
/// 一直等到引擎发布了新结论才算完(`restartEngine`)。
///
/// 状态文件一律在后台读(`refresh` / `reload`),主线程只拿结果:一次 stat 碰上磁盘卡住就是十几秒的卡顿(14 章决策 194)。
/// 读到之前 `state` 保持上一次的结论,刚启动还没读到时是 nil(界面显示「尚未确认」)。
///
/// 授权是整个 App 一份,不是每个播放器一份 —— 所以两个界面都只摆**一行**,标题是这项权限本身,
/// 替哪几家要只出现在「为什么要这项授权」那句里(`FullDiskAccessGuide.reason`)。
@MainActor
final class FullDiskAccessPermission: ObservableObject {
    static let shared = FullDiskAccessPermission()

    enum RestartPhase: Equatable {
        case idle
        /// 已经发起重启,正在等引擎发布新结论。
        case waiting
        /// 引擎重启后发布的结论仍然是被拒。
        case stillDenied
    }

    @Published private(set) var state: LocalCacheAccess.State?
    @Published private(set) var restartPhase: RestartPhase = .idle
    /// 这台机器上授权成功过(`PermissionGrantMemory`)。被拒时据此说「授权已失效」。
    @Published private(set) var everGranted: Bool
    /// 上一次「重启后台服务」替哪几家等的结论 —— `.stillDenied` 要在它们不再被拒时自己撤掉。
    private var restartTargets: [PlaybackPlayer] = []
    /// `refresh` 派出的那次后台读还没回来;没回来就不再派(磁盘卡住时不堆积)。
    private var refreshInFlight = false
    /// 每次后台读按派出顺序编号,只采用比已采用的更新的那次:先派的读得慢时不会盖掉后派的结果。
    private var readsIssued = 0
    private var readsApplied = 0

    /// 引擎启动时先探容器再跑耗时的启动迁移(localcacheprobe.go),新结论通常几秒内就到;
    /// 这个上限只兜引擎起不来的情况。
    private static let settleTimeout: TimeInterval = 90
    private static let pollInterval: TimeInterval = 1

    private init() {
        everGranted = PermissionGrantMemory.everGranted(PermissionGrantMemory.fullDiskAccessKey)
        refresh()
    }

    /// 这套选择下要替哪几家说话:需要授权 ∩ 装了 ∩ 引擎没说它读的那一份不用授权。没装的播放器没有容器,
    /// 引擎不会探它,摆出来就是一行永远确认不了的状态;非沙盒版网易云同理(`LocalCacheAccess.needsGrant`)。只装了另一个程序的版本
    /// (iPad 版网易云)也不算,引擎读的是本体的数据。
    func visiblePlayers(for selection: Set<PlaybackPlayer>) -> [PlaybackPlayer] {
        selection.playersNeedingFullDiskAccess.filter { player in
            PlayerBundleAliases.isInstalledForContainerReads(player)
                && player.localCacheSource.map { LocalCacheAccess.needsGrant($0, state: state) } ?? true
        }
    }

    /// 这几家合起来的结论。状态文件里的来源名见 `PlaybackPlayer.localCacheSource`。
    func grant(_ players: [PlaybackPlayer]) -> LocalCacheAccess.Grant {
        LocalCacheAccess.grant(for: players.compactMap(\.localCacheSource), state: state)
    }

    /// 在后台重读引擎发布的状态,读完更新 `state`;上一次还没读完就什么都不做。可以定时调。
    func refresh() {
        guard !refreshInFlight else { return }
        refreshInFlight = true
        Task {
            await reload()
            refreshInFlight = false
        }
    }

    /// 在后台重读一次并等它读完,返回时 `state` 已是这次读到的结论。要拿最新结论接着判断的调用方用它。
    @discardableResult
    func reload() async -> LocalCacheAccess.State? {
        readsIssued += 1
        let read = readsIssued
        let latest = await Self.readState()
        apply(latest, read: read)
        return state
    }

    private nonisolated static func readState() async -> LocalCacheAccess.State? {
        await Task.detached(priority: .utility) { LocalCacheAccess.current }.value
    }

    private func apply(_ latest: LocalCacheAccess.State?, read: Int) {
        guard read > readsApplied else { return }
        readsApplied = read
        if latest != state { state = latest }
        noteGranted()
        if restartPhase == .stillDenied, grant(restartTargets) != .denied {
            restartPhase = .idle
        }
    }

    /// 引擎读得到任意一家,授权就是在生效的,记下来。
    private func noteGranted() {
        guard !everGranted, let state, !state.readable.isEmpty else { return }
        PermissionGrantMemory.record(PermissionGrantMemory.fullDiskAccessKey)
        everGranted = true
    }

    func openSystemSettings() {
        if let url = LocalCacheAccess.fullDiskAccessSettingsURL {
            ExternalOpener.open(url)
        }
    }

    /// 重启引擎,然后**一直等到它发布了这次启动之后的结论**才算完。
    ///
    /// `requestRestart()` 返回只代表 launchd 报出了新 pid;状态文件在那之后才被新进程删掉重写,
    /// 所以判据是「文件里的 updatedAt 不早于发起重启那一刻」。
    func restartEngine(for players: [PlaybackPlayer]) async {
        guard restartPhase != .waiting else { return }
        restartPhase = .waiting
        restartTargets = players
        let startedAt = Int64(Date().timeIntervalSince1970)
        _ = await EngineRestartCoordinator.shared.requestRestart()
        let deadline = Date().addingTimeInterval(Self.settleTimeout)
        while Date() < deadline {
            try? await Task.sleep(for: .seconds(Self.pollInterval))
            guard let state = await reload(), state.updatedAt >= startedAt else { continue }
            switch grant(players) {
            case .granted:
                restartPhase = .idle
                return
            case .denied:
                restartPhase = .stillDenied
                return
            case .unknown:
                continue
            }
        }
        restartPhase = grant(players) == .denied ? .stillDenied : .idle
    }

    /// `debug/state` 的 `fullDiskAccess` 节:此刻发布的结论(`state` 为 null = 还没读到)、按当前选择那一行显示的字样、
    /// 重启等待阶段、授权成功过没有。
    var debugState: [String: Any] {
        let players = visiblePlayers(for: FeatureSettingsStore.shared.players)
        return [
            "state": state.map { ["updatedAt": $0.updatedAt, "denied": $0.denied, "readable": $0.readable,
                                  "unprotected": $0.unprotected] as Any } ?? NSNull(),
            "players": players.map(\.rawValue),
            "caption": players.isEmpty ? NSNull() : caption(players) as Any,
            "restartPhase": String(describing: restartPhase),
            "everGranted": everGranted,
        ]
    }

    // MARK: - 两个界面共用的措辞

    func caption(_ players: [PlaybackPlayer]) -> String {
        switch grant(players) {
        case .granted: return L10n.t("已授权")
        case .denied: return everGranted ? L10n.t("授权已失效") : L10n.t("未获授权")
        case .unknown: return L10n.t("尚未确认")
        }
    }

    func iconName(_ players: [PlaybackPlayer]) -> String {
        switch grant(players) {
        case .granted: return "checkmark.circle.fill"
        case .denied: return "xmark.circle.fill"
        case .unknown: return "questionmark.circle.fill"
        }
    }

    func iconColor(_ players: [PlaybackPlayer]) -> Color {
        switch grant(players) {
        case .granted: return .green
        case .denied: return .red
        case .unknown: return .orange
        }
    }

    /// 没授权时怎么补,两个界面共用。授权过又确实被拒的直接讲删掉再加回来:失效的那条留在列表里、开关亮着,关了再开不管用。
    func steps(_ players: [PlaybackPlayer]) -> String {
        steps(denied: grant(players) == .denied)
    }

    func steps(denied: Bool) -> String {
        LocalCacheAccess.isRevoked(denied ? .denied : .unknown, everGranted: everGranted)
            ? L10n.t("更新后原有授权已失效。请在系统设置中通过「−」移除 Lyrimuse，再通过「+」重新添加，然后点按「重启歌词引擎」")
            : L10n.t("请在系统设置中开启 Lyrimuse，然后点按「重启歌词引擎」。若已开启但仍未生效，请通过「−」移除 Lyrimuse，再通过「+」重新添加")
    }

    var stillDeniedNote: String { L10n.t("重启后仍无法读取。请确认 Lyrimuse 已开启；若已开启，请通过「−」移除后再通过「+」重新添加") }

    /// 「QQ 音乐和酷狗音乐」—— 说明文字里替哪几家要。拼接走 `L10n.list`(按界面语言,见
    /// `SettingsToggleSummary` 头注)。
    func playerNames(_ players: [PlaybackPlayer]) -> String {
        L10n.list(players.map(\.displayName))
    }
}

/// 设置页没授权时那段:怎么补 + 两个动作。「为什么要这项授权」在行尾的「?」里(`reason`),这里不重复。
///
/// 「打开系统设置」和「重启后台服务」必须并排:TCC 的权限在进程启动那一刻定下,运行中授权
/// 不会补发给已经在跑的引擎(见第 09 章「kugou 的本地快速路径」)。
struct FullDiskAccessGuide: View {
    let players: [PlaybackPlayer]
    @ObservedObject private var model = FullDiskAccessPermission.shared
    @ObservedObject private var coordinator = EngineRestartCoordinator.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.steps(players))
                .fixedSize(horizontal: false, vertical: true)
            switch model.restartPhase {
            case .waiting:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L10n.t("正在重启歌词引擎并重新检查授权…"))
                }
            case .stillDenied:
                Text(model.stillDeniedNote)
                    .foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                actions
            case .idle:
                actions
            }
        }
    }

    /// 「为什么要这项授权」那一句,引导页正文也用它;按用途(`PlaybackPlayer.fullDiskAccessUse`)各说一句。
    @MainActor
    static func reason(_ players: [PlaybackPlayer]) -> String {
        let model = FullDiskAccessPermission.shared
        var lines: [String] = []
        let lyrics = players.filter { $0.fullDiskAccessUse == .readsLyricsAndQueue }
        if !lyrics.isEmpty {
            lines.append(String(format: L10n.t("%@ 的歌词缓存和播放队列位于受保护的目录中。授权后可直接使用本机已有的歌词，并预先解析即将播放的歌曲；未授权时仍可联网查找歌词"),
                                model.playerNames(lyrics)))
        }
        let library = players.filter { $0.fullDiskAccessUse == .readsLyricsQueueFavoritesAndCovers }
        if !library.isEmpty {
            lines.append(String(format: L10n.t("%@ 的歌词缓存、播放队列、喜欢列表和封面位于受保护的目录中。授权后可直接使用本机已有的歌词和封面、预先解析即将播放的歌曲并显示喜欢按钮；未授权时仍可联网查找歌词和封面"),
                                model.playerNames(library)))
        }
        let queue = players.filter { $0.fullDiskAccessUse == .readsQueue }
        if !queue.isEmpty {
            lines.append(String(format: L10n.t("%@ 的播放队列位于受保护的目录中。授权后可预先解析即将播放的歌曲；未授权时改为预先解析同一专辑中的其他歌曲"),
                                model.playerNames(queue)))
        }
        let transcripts = players.filter { $0.fullDiskAccessUse == .readsTranscripts }
        if !transcripts.isEmpty {
            lines.append(String(format: L10n.t("%@ 的单集文字稿缓存位于受保护的目录中。授权后可逐词显示有文字稿的单集；未授权时不显示单集"),
                                model.playerNames(transcripts)))
        }
        let songCache = players.filter { $0.fullDiskAccessUse == .readsSongCache }
        if !songCache.isEmpty {
            lines.append(String(format: L10n.t("%@ 的歌曲缓存位于受保护的目录中。授权后可读取歌曲时长、歌词和歌曲页；未授权时改用歌词提供的时长"),
                                model.playerNames(songCache)))
        }
        return lines.joined(separator: "\n")
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button(L10n.t("打开系统设置")) { model.openSystemSettings() }
            Button(L10n.t("重启歌词引擎")) {
                Task { await model.restartEngine(for: players) }
            }
            .disabled(coordinator.isRestarting)
        }
        .padding(.top, 2)
    }
}
