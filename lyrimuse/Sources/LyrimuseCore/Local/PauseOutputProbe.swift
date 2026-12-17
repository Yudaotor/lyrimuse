import AppKit
import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 暂停那一拍要记的送声状态(见 `LocalPlaybackSource.learnOutputFlagReliability`):冷恢复要看的进程(洛雪、foobar2000)
/// 哪些在送声、默认输出设备在不在转。问 CoreAudio 是跟 coreaudiod 的同步往返,它忙时一等几十秒,所以整段排在后台串行队列上,
/// 主线程只拿结果;这两个播放器都没在跑时什么都不问。见 15 章决策 136。
public struct PauseOutputProbe: @unchecked Sendable {
    public struct Device: Equatable, Sendable {
        public var id: UInt32
        public var running: Bool

        public init(id: UInt32, running: Bool) {
            self.id = id
            self.running = running
        }
    }

    /// `outputting` 是在送声的进程,按 `LocalPlaybackSource.coldStartAudioProcesses` 的顺序;`device` 读不到为 nil。
    public struct Sample: Equatable, Sendable {
        public var outputting: [String]
        public var device: Device?

        public init(outputting: [String], device: Device?) {
            self.outputting = outputting
            self.device = device
        }
    }

    /// 下面四个都只在 `runInBackground` 交出的那一段里调,别在主线程上调。
    public var isPlayerRunning: @Sendable (_ bundleID: String) -> Bool
    public var lxOutputsToDefault: @Sendable () -> Bool
    /// 这几个进程里此刻在送声的;读不到进程对象表为 nil。
    public var outputtingProcesses: @Sendable (_ among: Set<String>) -> Set<String>?
    public var defaultOutputDevice: @Sendable () -> Device?
    /// 冷恢复要看的播放器(洛雪、foobar2000)有没有在跑,在主线程上调:只读后台记下的值(`ColdStartPlayerPresence`),
    /// 还没问到时为 nil。
    public var coldStartPlayersRunning: @Sendable () -> Bool?
    /// 把一次探测排到后台串行队列上。
    public var runInBackground: (@escaping @Sendable () -> Void) -> Void
    /// 把结果交回主线程。
    public var deliverOnMain: (@escaping @Sendable () -> Void) -> Void

    public init(isPlayerRunning: @escaping @Sendable (String) -> Bool,
                lxOutputsToDefault: @escaping @Sendable () -> Bool,
                outputtingProcesses: @escaping @Sendable (Set<String>) -> Set<String>?,
                defaultOutputDevice: @escaping @Sendable () -> Device?,
                runInBackground: @escaping (@escaping @Sendable () -> Void) -> Void,
                deliverOnMain: @escaping (@escaping @Sendable () -> Void) -> Void,
                coldStartPlayersRunning: @escaping @Sendable () -> Bool? = { nil }) {
        self.isPlayerRunning = isPlayerRunning
        self.coldStartPlayersRunning = coldStartPlayersRunning
        self.lxOutputsToDefault = lxOutputsToDefault
        self.outputtingProcesses = outputtingProcesses
        self.defaultOutputDevice = defaultOutputDevice
        self.runInBackground = runInBackground
        self.deliverOnMain = deliverOnMain
    }

    /// 问一次。洛雪、foobar2000 都没在跑为 nil,这时不问 CoreAudio。洛雪在它设置里选了别的输出设备时不看它
    /// (同 `LocalPlaybackSource.coldStartWatchedProcesses`)。在后台调。
    public func sample() -> Sample? {
        let lx = PlaybackPlayer.lxMusic.bundleIdentifier
        let running = LocalPlaybackSource.coldStartAudioProcesses.filter { isPlayerRunning($0.player) }
        guard !running.isEmpty else { return nil }
        let lxToDefault = !running.contains { $0.player == lx } || lxOutputsToDefault()
        let watched = LocalPlaybackSource.coldStartWatchedProcesses(lxOutputsToDefault: lxToDefault).filter(running.contains)
        let outputting: Set<String> = watched.isEmpty ? [] : outputtingProcesses(Set(watched.map(\.process))) ?? []
        return Sample(outputting: watched.map(\.process).filter(outputting.contains), device: defaultOutputDevice())
    }

    public static let queue = DispatchQueue(label: "me.yudaotor.lyrimuse.pause-output-probe", qos: .userInitiated)

    public static var live: PauseOutputProbe {
        let presence = ColdStartPlayerPresence.shared
        presence.start()
        return PauseOutputProbe(
            isPlayerRunning: { PlayerProcess.isRunning(bundleID: $0) },
            lxOutputsToDefault: { LXMusicOpenAPI.outputsToDefaultDevice(LXMusicOpenAPI.shared.currentConfig()) },
            outputtingProcesses: { ProcessAudioOutput.outputtingBundleIDs(among: $0) },
            defaultOutputDevice: { ProcessAudioOutput.defaultOutputDeviceState().map { Device(id: $0.device, running: $0.running) } },
            runInBackground: { work in queue.async(execute: work) },
            deliverOnMain: { work in DispatchQueue.main.async(execute: work) },
            coldStartPlayersRunning: { presence.running })
    }

    /// 回放测试默认用:两个播放器都当没在跑,什么都不问。
    public static var idle: PauseOutputProbe {
        PauseOutputProbe(isPlayerRunning: { _ in false }, lxOutputsToDefault: { true }, outputtingProcesses: { _ in nil },
                         defaultOutputDevice: { nil }, runInBackground: { $0() }, deliverOnMain: { $0() })
    }
}

/// 冷恢复要看的播放器(洛雪、foobar2000)在不在跑:启动时问一次,之后每有 App 起停就在 `PauseOutputProbe.queue` 上重问一次,
/// 主线程只读记下的值。看进程在不在跑要同步问 launchservicesd,别挪回主线程。见 15 章决策 182。
public final class ColdStartPlayerPresence: @unchecked Sendable {
    public static let shared = ColdStartPlayerPresence(isPlayerRunning: { PlayerProcess.isRunning(bundleID: $0) })

    private let isPlayerRunning: @Sendable (String) -> Bool
    private let state = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    private let started = OSAllocatedUnfairLock<Bool>(initialState: false)

    public init(isPlayerRunning: @escaping @Sendable (String) -> Bool) {
        self.isPlayerRunning = isPlayerRunning
    }

    /// 最近一次问到的;还没问过为 nil。
    public var running: Bool? { state.withLock { $0 } }

    /// 问一次并记下。在后台调。
    public func refresh() {
        let running = LocalPlaybackSource.coldStartAudioProcesses.contains { isPlayerRunning($0.player) }
        state.withLock { $0 = running }
    }

    /// 开始跟着 App 起停重问;只有第一次调有效。通知里不读是哪个 App(读它也要问 launchservicesd),哪个起停都重问。
    public func start() {
        guard started.withLock({ value -> Bool in
            defer { value = true }
            return !value
        }) else { return }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            _ = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                PauseOutputProbe.queue.async { self?.refresh() }
            }
        }
        PauseOutputProbe.queue.async { [weak self] in self?.refresh() }
    }
}
