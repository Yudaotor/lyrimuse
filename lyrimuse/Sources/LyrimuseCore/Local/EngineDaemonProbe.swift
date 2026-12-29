import Darwin
import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 不起子进程地看一眼歌词引擎的常驻进程在不在,决定要不要再问 launchd(`launchctl print` 要起一个子进程)。
///
/// 常驻进程认法:进程名是引擎的名字(新名或兼容的旧名)、父进程是 launchd(pid 1)。App 自己起的一次性子命令
/// (healthcheck、search-lyrics 这些)进程名一样,但父进程是 App,不算。
public enum EngineDaemonProbe {
    /// 引擎常驻进程的 pid;没有返回 nil。放歌时每 2 秒问一次:先看上次认出的那个还是不是(一次 `proc_pidinfo`),不是了才扫全机。
    public static func daemonPID(names: [String] = LyrimuseIdentity.engineProcessNames) -> Int32? {
        let pid = resolve(last: lastPID.withLock { $0 }, stillDaemon: { isDaemon(pid: $0, names: names) }, scan: { scan(names: names) })
        lastPID.withLock { $0 = pid }
        return pid
    }

    /// 上次认出的 pid 还是引擎就用它,否则扫一遍。纯函数,selftest 覆盖。
    public static func resolve(last: Int32?, stillDaemon: (Int32) -> Bool, scan: () -> Int32?) -> Int32? {
        if let last, stillDaemon(last) { return last }
        return scan()
    }

    private static let lastPID = OSAllocatedUnfairLock<Int32?>(initialState: nil)

    private static func isDaemon(pid: Int32, names: [String]) -> Bool {
        bsdInfo(pid).map { isDaemon(ppid: $0.pbi_ppid, name: processName($0), names: names) } ?? false
    }

    /// 一次 `proc_listallpids` 加每个进程一次 `proc_pidinfo`。
    private static func scan(names: [String]) -> Int32? {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard filled > 0 else { return nil }
        return pids.prefix(Int(filled)).first { $0 > 0 && isDaemon(pid: $0, names: names) }
    }

    /// 是不是引擎的常驻进程:父进程是 launchd、进程名在 `names` 里。纯函数,selftest 覆盖。
    /// 经兼容符号链接(旧名)启动的,内核记的是链接指向的文件名,照样认得出。
    public static func isDaemon(ppid: UInt32, name: String, names: [String]) -> Bool {
        ppid == 1 && names.contains(name)
    }

    /// 某个进程的进程名(同 `daemonPID` 的认法);进程不在了返回 nil。
    public static func processName(pid: Int32) -> String? {
        bsdInfo(pid).map(processName)
    }

    private static func bsdInfo(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    /// 进程名取 `pbi_name`(最长 31 个字符);它为空才退回 `pbi_comm`,那一栏只有 15 个字符,长名字会被截断、对不上。
    private static func processName(_ info: proc_bsdinfo) -> String {
        func text<T>(_ field: T) -> String {
            withUnsafeBytes(of: field) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
        }
        let name = text(info.pbi_name)
        return name.isEmpty ? text(info.pbi_comm) : name
    }

    /// 上次从 launchd 问到的结论还能不能用。纯函数,selftest 覆盖。
    ///
    /// 能沿用的只有两种:上次是在跑、这次看到的还是同一个 pid;上次没在跑(没注册 / 注册了没进程)、这次也没有
    /// 进程。pid 变了、冒出来、没了,或者离上次问已经满 `maxAge`,都要再问一次(崩溃循环时 launchd 记着的上次
    /// 退出码会变,得隔一阵重读)。上次读不懂(`unknown`)每次都问。
    public static func needsLaunchdQuery(last: LaunchdJobState?, secondsSinceQuery: TimeInterval?,
                                         daemonPID: Int32?, maxAge: TimeInterval) -> Bool {
        guard let last, let since = secondsSinceQuery, since >= 0, since < maxAge else { return true }
        switch last {
        case .running(let pid): return daemonPID != pid
        case .notRegistered, .registeredNotRunning: return daemonPID != nil
        case .unknown: return true
        }
    }
}

/// 展示面判「歌词引擎没在跑」:每拍喂一次 `EngineDaemonProbe.daemonPID()` 有没有,连续看不到满 `graceSeconds`、
/// 而且连着至少 `minAbsentProbes` 拍都看不到才算没在跑;看到一次就清。宽限盖住 App 刚启动时的对账重装、
/// 改配置后的重启和 launchd 崩溃重拉的间隔,拍数盖住睡眠前后两拍隔得很远的情形。见 15 章决策 115。
public struct EngineLivenessTracker: Equatable, Sendable {
    public static let graceSeconds: TimeInterval = 20
    public static let minAbsentProbes = 3

    public private(set) var notRunning = false
    private var absentSince: TimeInterval?
    private var absentProbes = 0

    public init() {}

    /// `now` 用单调时钟(`ProcessInfo.systemUptime`)。返回观察之后的 `notRunning`。
    @discardableResult
    public mutating func observe(daemonPresent: Bool, now: TimeInterval) -> Bool {
        guard !daemonPresent else {
            absentSince = nil
            absentProbes = 0
            notRunning = false
            return false
        }
        let since = absentSince ?? now
        absentSince = since
        absentProbes += 1
        notRunning = absentProbes >= Self.minAbsentProbes && now - since >= Self.graceSeconds
        return notRunning
    }
}

/// 设置页里「歌词引擎没在跑」要不要当问题报:App 自己重启它的时候它本来就会不在一会儿(launchd 节流时约 10 秒)。设置页的读数
/// 比真实状态晚一拍,重启收工那一刻手上可能还是途中读到的「没在跑」。所以从请求重启起一直放过,到收工之后第一次读到它在跑
/// 为止,最多再等 `settleSeconds`。见 14 章决策 390。
public struct EngineRestartGrace: Equatable, Sendable {
    public static let settleSeconds: TimeInterval = EngineLivenessTracker.graceSeconds

    private var restarting = false
    private var endedAt: TimeInterval?

    public init() {}

    /// 有重启在排队或在执行 / 收工了。`now` 用单调时钟(`ProcessInfo.systemUptime`)。
    public mutating func restartChanged(active: Bool, now: TimeInterval) {
        if active {
            endedAt = nil
        } else if restarting {
            endedAt = now
        }
        restarting = active
    }

    /// 读到一次引擎状态,`askedAt` 是开始读的时刻(收工之前就开始读的不算数)。返回这一次「没在跑」要不要放过。
    public mutating func excuses(running: Bool, askedAt: TimeInterval) -> Bool {
        if restarting { return !running }
        guard let endedAt else { return false }
        if askedAt >= endedAt, running || askedAt - endedAt >= Self.settleSeconds {
            self.endedAt = nil
            return false
        }
        return !running
    }
}
