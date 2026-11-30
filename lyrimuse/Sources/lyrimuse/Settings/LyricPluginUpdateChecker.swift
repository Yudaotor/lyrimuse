import Foundation
import LyrimuseCore
import os

// 自定义歌词来源的自动检查更新:App 开着时每隔一段看一眼哪个来源该查(LyricPluginUpdateSchedule),一次查一个。发的请求
// 跟手动「检查更新」是同一个(LyricPluginStore.fetcher);取到的新内容只做静态核对,不执行、不安装。结论记进那个来源的
// update-check.json,列表行和详情面板照着显示,用户点了才走更新面板。见 14 章决策 270。

@MainActor
final class LyricPluginUpdateChecker {
    static let shared = LyricPluginUpdateChecker()

    private static let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "lyric-plugins")
    private let launchedAt = Date()
    private var lastRunAt: Date?
    private var running = false
    private var timer: Timer?
    /// 调试深链临时调短的间隔(`debug/lyric-plugin-update-spacing`),只在进程里。
    private var debugSpacing: TimeInterval?

    /// 表的周期,也就是两个来源之间的间隔。
    private var period: TimeInterval { debugSpacing ?? LyricPluginUpdateSchedule.spacing }

    private init() {}

    /// App 启动时调一次。
    func start() {
        guard timer == nil else { return }
        schedule()
    }

    private func schedule() {
        timer?.invalidate()
        let timer = Timer(timeInterval: period, repeats: true) { _ in
            Task { @MainActor in await LyricPluginUpdateChecker.shared.tick() }
        }
        timer.tolerance = LyricPluginUpdateSchedule.timerTolerance(period)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// 调试深链:把间隔临时调成 `seconds` 秒,表按新周期重起;nil 是交还。带着调试间隔时不等启动延迟。
    func debugSetSpacing(_ seconds: Int?) {
        debugSpacing = seconds.map(TimeInterval.init)
        schedule()
    }

    /// 看一眼此刻该不该查、该查哪一个;该查就查这一个。
    func tick(now: Date = Date()) async {
        let store = LyricPluginStore.shared
        let enabled = FeatureSettingsStore.shared.lyricPluginsEnabled
        // 两个开关有一个关着就连来源目录都不读。
        guard !running, store.autoUpdateCheck, enabled else { return }
        store.refresh()
        guard let id = LyricPluginUpdateSchedule.next(store.updateSources, now: now, autoCheck: store.autoUpdateCheck, masterEnabled: enabled,
                                                      launchedAt: launchedAt, lastRunAt: lastRunAt,
                                                      launchDelay: debugSpacing == nil ? LyricPluginUpdateSchedule.launchDelay : 0,
                                                      spacing: LyricPluginUpdateSchedule.timerSpacing(period)) else { return }
        lastRunAt = now
        await check(id, feed: nil)
    }

    /// 调试深链(`debug/lyric-plugin-auto-check`):让一个来源现在走一遍自动检查。两个开关、它自己的开关和一天一次的闸
    /// 照样要过,只是不等启动延迟、不管跟上一个隔了多久。`feed` 是代替下载的本机文件。返回查没查。
    @discardableResult
    func checkNow(_ id: String, feed: URL?, now: Date = Date()) async -> Bool {
        let store = LyricPluginStore.shared
        store.refresh()
        guard !running, let source = store.updateSources.first(where: { $0.id == id }),
              LyricPluginUpdateSchedule.isDue(source, now: now, autoCheck: store.autoUpdateCheck,
                                              masterEnabled: FeatureSettingsStore.shared.lyricPluginsEnabled) else { return false }
        await check(id, feed: feed)
        return true
    }

    private func check(_ id: String, feed: URL?) async {
        let store = LyricPluginStore.shared
        guard let plugin = store.installed.first(where: { $0.id == id }), let address = LyricPluginUpdate.address(meta: plugin.meta) else { return }
        running = true
        defer { running = false }
        store.noteUpdateAttempt(id)
        let fetched: Result<Data, LyricPluginFetchFailure>
        if let feed {
            fetched = LyricPluginStore.readFeed(feed)
        } else {
            fetched = await store.fetcher.fetch(address, purpose: .autoUpdate)
        }
        let finding = await store.automaticFinding(for: plugin, fetched: fetched)
        store.noteUpdateCheck(id, finding)
        Self.logger.info("automatic update check finished result=\(Self.label(finding), privacy: .public)")
    }

    /// 日志里的写法:只有结论的类别,不带来源的 id、名字和地址。
    private static func label(_ finding: LyricPluginUpdateFinding) -> String {
        switch finding {
        case .upToDate: return "up-to-date"
        case .available: return "available"
        case .rejected(let reason): return "rejected-" + reason.rawValue
        case .invalid: return "invalid"
        case .differentSource: return "different-source"
        case .failed: return "failed"
        case .couldNotCheck: return "could-not-check"
        }
    }
}
