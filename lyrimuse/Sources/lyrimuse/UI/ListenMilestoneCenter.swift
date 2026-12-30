import Combine
import Foundation
import LyrimuseCore

/// 收听里程碑:开播几秒后看一眼这首歌是第几次、账号累计第几次,碰上一档就让灵动岛报一次喜。
///
/// 次数都来自统计来源那一边(`ListeningStatsHub`,12 章 §10):单曲用「第 N 次听」那个数(`nowPlayingCount`,写法族合并、已把
/// 正在放的这一次算进去),累计用统计卡的总数(`overview.total`,+1 = 正在放的这一次;累计按服务分开记,换了统计来源只记下、不报)。
/// 两个账号都没连不报;有声内容不记收听,也不报。
/// 报不报还要过 `ListenMilestoneLedger` 那几道:一档只报一次、单曲每天最多两次、跨过太久的累计档不补。
///
/// 只由灵动岛控制器订阅(`NotchLyricsWindowController` init 里那条订阅),灵动岛没开过就不会被建出来;
/// 自己不引用控制器的单例(一读就会建出窗口)。
@MainActor
final class ListenMilestoneCenter: ObservableObject {
    static let shared = ListenMilestoneCenter()

    /// 此刻要报的那一条;nil = 没有。
    @Published private(set) var current: ListenMilestone?

    /// 开播多久后看次数:「第 N 次听」换歌时先拿历史表顶一个数,真取回来要一到几秒,等它落定再判。
    static let checkDelay: Duration = .seconds(8)
    /// 那次真取还没回来时,隔多久再看、最多再看几次。
    static let recheckDelay: Duration = .seconds(6)
    static let maxRechecks = 2
    /// 接着放、灵动岛回到屏上之后隔多久判:刚回来时卡片还在往外撑,又马上停掉的也不算。
    static let resumeDelay: DispatchQueue.SchedulerTimeType.Stride = .seconds(1)
    /// 报喜面板停多久(指针停在卡片上时,控制器等它离开再收)。
    static let showDuration: Duration = .milliseconds(4_500)

    /// 报过哪几档、累计数上次看到多少。机器本地状态,在 `ConfigPortability.machineLocalDefaultsKeys` 里。
    private static let ledgerKey = "np:listenMilestoneLedger"

    private var trackObserver: AnyCancellable?
    private var checkTask: Task<Void, Never>?
    /// 到点了还判不了的那首(没在放、在放广告、灵动岛哪块屏上都不在),换歌作废。
    private var held: (title: String, artist: String, rechecks: Int)?
    /// 只在 `held` 有值时订着;靠播放状态和灵动岛的通知,不轮询。
    private var heldObserver: AnyCancellable?
    private let surfaceReturned = PassthroughSubject<Void, Never>()
    /// 各个灵动岛实例(主实例 + 「所有屏幕」的副本)报的「此刻放不放得下报喜」(`NotchLyricsWindowController.canShowMilestone`)。
    /// 控制器建好时登记、teardown 时摘掉;中心自己不碰 `.shared`(碰一下就会建窗口)。
    private var surfaces: [ObjectIdentifier: () -> Bool] = [:]

    func registerSurface(_ owner: AnyObject, canShow: @escaping () -> Bool) {
        surfaces[ObjectIdentifier(owner)] = canShow
    }

    func unregisterSurface(_ owner: AnyObject) {
        surfaces[ObjectIdentifier(owner)] = nil
    }

    /// 控制器的窗口上屏、重新看得见、从刘海里长回来时调。
    func surfaceDidReturn() {
        if held != nil { surfaceReturned.send() }
    }

    private var dismissTask: Task<Void, Never>?

    private init() {
        let playback = PlaybackCoordinator.shared
        // 换歌时歌名、歌手先后各发一次,攒一下再看,别拿「新歌名 + 旧歌手」去取一次次数。
        // 去抖挂主队列、别挂 RunLoop.main:菜单开着时它不走(见 01 章决策 11)。
        trackObserver = Publishers.CombineLatest3(playback.$title, playback.$artist, ListeningStatsHub.shared.$nowPlayingIsSpoken)
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .removeDuplicates { $0 == $1 }
            .sink { [weak self] title, artist, _ in self?.trackChanged(title: title, artist: artist) }
    }

    private var enabled: Bool {
        let settings = AppSettings.shared
        return settings.notchOverlayEnabled && settings.notchListenMilestones
    }

    private func trackChanged(title: String, artist: String) {
        checkTask?.cancel()
        dropHeld()
        guard !title.isEmpty, enabled else { return }
        guard let stats = ListeningStatsHub.shared.nowPlayingSource else { return }
        // 先把这首的「第 N 次听」取起来,到判的时候多半已经落定。
        stats.refreshNowPlayingCount(title: title, artist: artist)
        checkTask = Task { [weak self] in
            try? await Task.sleep(for: Self.checkDelay)
            guard !Task.isCancelled else { return }
            self?.evaluate(title: title, artist: artist, rechecks: 0)
        }
    }

    private func evaluate(title: String, artist: String, rechecks: Int) {
        let playback = PlaybackCoordinator.shared
        // 灵动岛此刻哪块屏上都不在(全屏时隐藏、锁屏、熄屏)时同样留着、不记账:先记账再显示的话,这一档白白记掉、以后再也不报。
        switch ListenMilestoneRules.readiness(enabled: enabled,
                                              sameTrack: playback.title == title && playback.artist == artist,
                                              isPlaying: playback.isPlayingSmoothed, isAdBreak: playback.isCurrentTrackAdBreak,
                                              surfaceVisible: surfaces.values.contains(where: { $0() })) {
        case .drop: return dropHeld()
        case .hold: return hold(title: title, artist: artist, rechecks: rechecks)
        case .ready: dropHeld()
        }
        guard let stats = ListeningStatsHub.shared.nowPlayingSource else { return }
        var ledger = loadLedger()
        // 累计先判:很稀,也不占单曲的每日名额。
        if let total = stats.overview?.total {
            let milestone = ledger.takeTotalMilestone(ordinal: total + 1, source: stats.service.rawValue)
            if let milestone { show(ListenMilestone(kind: .total, count: milestone, title: title, artist: artist)) }
            saveLedger(ledger)
            guard milestone == nil else { return }
        }
        guard let count = stats.nowPlayingCount else {
            guard rechecks < Self.maxRechecks else { return }
            checkTask = Task { [weak self] in
                try? await Task.sleep(for: Self.recheckDelay)
                guard !Task.isCancelled else { return }
                self?.evaluate(title: title, artist: artist, rechecks: rechecks + 1)
            }
            return
        }
        guard ListenMilestoneRules.isTrackMilestone(count) else { return }
        let key = ListenMilestoneLedger.trackKey(familyKey: PlayCountFold.familyKey(artist: artist, title: title),
                                                 count: count)
        let today = Self.dayString(Date())
        guard ledger.allowsTrack(key, today: today) else { return }
        show(ListenMilestone(kind: .track, count: count, title: title, artist: artist))
        ledger.recordTrack(key, today: today)
        saveLedger(ledger)
    }

    private func hold(title: String, artist: String, rechecks: Int) {
        held = (title, artist, rechecks)
        // 已经订着就不重订:`$` 一订阅就先吐当前值,判完又重订会自己转起来。
        guard heldObserver == nil else { return }
        let playback = PlaybackCoordinator.shared
        heldObserver = Publishers.Merge3(
            playback.$isPlayingSmoothed.dropFirst().filter { $0 }.map { _ in () },
            playback.$isCurrentTrackAdBreak.dropFirst().filter { !$0 }.map { _ in () },
            surfaceReturned
        )
        .debounce(for: Self.resumeDelay, scheduler: DispatchQueue.main)
        .sink { [weak self] in
            guard let self, let held = self.held else { return }
            self.evaluate(title: held.title, artist: held.artist, rechecks: held.rechecks)
        }
    }

    private func dropHeld() {
        held = nil
        heldObserver = nil
    }

    /// 「试一下」:拿正在放的歌摆一次「第 100 次听」,不记账。
    func preview() {
        let playback = PlaybackCoordinator.shared
        let title = playback.title.isEmpty ? "Lyrimuse" : playback.title
        show(ListenMilestone(kind: .track, count: 100, title: title, artist: playback.artist))
    }

    private func show(_ milestone: ListenMilestone) {
        dismissTask?.cancel()
        current = milestone
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: Self.showDuration)
            guard !Task.isCancelled else { return }
            self?.current = nil
        }
    }

    /// 写法族的分组变了时把报过的档抄到新族键下(ListenMilestoneLedger.carryOver)。LastfmStatsService 换实体别名表时调。
    static func carryOverFamilies(from old: [String: String], to new: [String: String]) {
        guard let data = UserDefaults.standard.data(forKey: ledgerKey),
              var ledger = try? JSONDecoder().decode(ListenMilestoneLedger.self, from: data),
              ledger.carryOver(familyAliasesFrom: old, to: new) > 0,
              let out = try? JSONEncoder().encode(ledger)
        else { return }
        UserDefaults.standard.set(out, forKey: ledgerKey)
    }

    private func loadLedger() -> ListenMilestoneLedger {
        guard let data = UserDefaults.standard.data(forKey: Self.ledgerKey),
              let ledger = try? JSONDecoder().decode(ListenMilestoneLedger.self, from: data)
        else { return ListenMilestoneLedger() }
        return ledger
    }

    private func saveLedger(_ ledger: ListenMilestoneLedger) {
        guard let data = try? JSONEncoder().encode(ledger) else { return }
        UserDefaults.standard.set(data, forKey: Self.ledgerKey)
    }

    private static func dayString(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
