import AppKit
import ApplicationServices
import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "accessibility")

/// 「辅助功能」授权放行到哪一步:没给、只放行了挑中的几个 App、全部 App。
///
/// macOS 27.3 起用户可以只放行某几个 App,`AXIsProcessTrusted()` 只要放行过任意一个就为真;要按目标 App 问,用
/// `AXIsProcessTrustedWithOptions` 的目标选项。更早的系统只有总开关,这里一律按它答(`Probe` 后两项为 nil)。
///
/// 系统的回答只供参考,真正算数的是请求本身:没放行的 App 以 `kAXErrorAPIDisabled` 拒绝(`refuses`)。用户改过范围后
/// 本进程可能还拿着旧答案,界面显示用的结论再由新起的一个本程序进程核一次(`checkInFreshProcess`)。见 14 章决策 360。
public enum AccessibilityAccess {
    public enum Scope: String, Sendable, CaseIterable {
        case none, partial, full
    }

    /// 问系统的三个口子,测试里换成假的。
    public struct Probe: Sendable {
        public var trusted: @Sendable () -> Bool
        /// 列出的每一个 App 都放行了;系统不分目标时为 nil。
        public var targeted: (@Sendable ([String]) -> Bool)?
        /// 对全部 App 放行;系统不分目标时为 nil。
        public var allApps: (@Sendable () -> Bool)?

        public init(trusted: @escaping @Sendable () -> Bool, targeted: (@Sendable ([String]) -> Bool)? = nil,
                    allApps: (@Sendable () -> Bool)? = nil) {
            self.trusted = trusted
            self.targeted = targeted
            self.allApps = allApps
        }
    }

    public struct Snapshot: Equatable, Sendable {
        public var scope: Scope
        /// 问过的那几个里放行了的(bundle id)。
        public var allowed: Set<String>

        public init(scope: Scope, allowed: Set<String> = []) {
            self.scope = scope
            self.allowed = allowed
        }

        public func allows(_ bundleID: String) -> Bool { scope == .full || allowed.contains(bundleID) }
    }

    /// 新进程那次查询的结论,连同当时本进程自己的答案:本进程的答案后来变了,就说明它已经更新,改信本进程。
    public struct FreshAnswer: Equatable, Sendable {
        public var asked: Set<String>
        public var inProcess: Snapshot
        public var fresh: Snapshot

        public init(asked: Set<String>, inProcess: Snapshot, fresh: Snapshot) {
            self.asked = asked
            self.inProcess = inProcess
            self.fresh = fresh
        }
    }

    // MARK: 判定(纯函数,selftest 覆盖)

    public static func scope(_ probe: Probe) -> Scope {
        guard let allApps = probe.allApps else { return probe.trusted() ? .full : .none }
        if allApps() { return .full }
        return probe.trusted() ? .partial : .none
    }

    public static func allows(_ bundleID: String, _ probe: Probe) -> Bool {
        guard let targeted = probe.targeted, !bundleID.isEmpty else { return probe.trusted() }
        return targeted([bundleID])
    }

    public static func snapshot(of bundleIDs: Set<String>, _ probe: Probe) -> Snapshot {
        Snapshot(scope: scope(probe), allowed: bundleIDs.filter { allows($0, probe) })
    }

    public static func scope(inProcess: Scope, fresh: FreshAnswer?) -> Scope {
        guard let fresh, fresh.inProcess.scope == inProcess else { return inProcess }
        return fresh.fresh.scope
    }

    public static func allows(_ bundleID: String, inProcess: Bool, fresh: FreshAnswer?) -> Bool {
        guard let fresh, fresh.asked.contains(bundleID), fresh.inProcess.allows(bundleID) == inProcess else { return inProcess }
        return fresh.fresh.allows(bundleID)
    }

    /// 没授权、或放行得不够时该讲哪一套步骤。见 14 章决策 367。
    public enum Guidance: Equatable, Sendable {
        /// 旧系统:打开开关。
        case turnOn
        /// 旧系统,授权过又失效:移除旧条目再加回来。
        case readd
        /// 27.3 起,一个都没放行:添加并选放行范围。
        case add
        /// 27.3 起,授权过又失效:移除旧条目再加回来,同样要选放行范围。
        case readdWithScope
        /// 27.3 起,放行了一部分:改大范围。
        case widen
    }

    /// `everGranted`:这台机器上授权成功过。`scoped`:系统分目标授权(`isScoped`)。
    public static func guidance(trusted: Bool, everGranted: Bool, scoped: Bool) -> Guidance {
        if !trusted, everGranted { return scoped ? .readdWithScope : .readd }
        guard scoped else { return .turnOn }
        return trusted ? .widen : .add
    }

    // MARK: 问系统

    private struct State {
        var fresh: FreshAnswer?
        var simulated: Snapshot?
    }
    private static let state = OSAllocatedUnfairLock(initialState: State())

    /// 此刻放行到哪一步。一次进程内查询,主线程上可以常调。
    public static func scope() -> Scope {
        let now = state.withLock { $0 }
        if let simulated = now.simulated { return simulated.scope }
        return scope(inProcess: scope(system), fresh: now.fresh)
    }

    /// 这几个 App 此刻的结论。
    public static func current(_ bundleIDs: Set<String>) -> Snapshot {
        Snapshot(scope: scope(), allowed: bundleIDs.filter { allows($0) })
    }

    /// 能不能读写这个 App 的界面。旧系统等同总开关。
    public static func allows(_ bundleID: String) -> Bool {
        let now = state.withLock { $0 }
        if let simulated = now.simulated { return simulated.allows(bundleID) }
        return allows(bundleID, inProcess: allows(bundleID, system), fresh: now.fresh)
    }

    /// 这个 App 在跑,但系统不许本 App 碰它。跟「没在跑」「菜单读不到」分开,只有这一种要用户去补授权。
    /// 旧系统恒为 false。会阻塞跨进程调用(最多 0.1 秒),别在主线程调。
    public static func refuses(bundleID: String) -> Bool {
        if let simulated = state.withLock({ $0.simulated }) { return !simulated.allows(bundleID) }
        guard isScoped, let pid = PlayerProcess.pid(bundleID: bundleID) else { return false }
        return refuses(pid: pid)
    }

    static func refuses(pid: pid_t) -> Bool {
        guard isScoped else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &value) == .apiDisabled
    }

    /// 能不能往系统事件流里发按键、点击。旧系统等同总开关;只放行了部分 App 时以系统对发事件的单独回答为准。
    public static var canPostEvents: Bool {
        guard AXIsProcessTrusted() else { return false }
        switch scope() {
        case .none: return false
        case .partial: return CGPreflightPostEventAccess()
        case .full: return true
        }
    }

    /// 请系统问用户要这几个 App 的授权,`everything` 时要全部 App 的;两样都没给、或系统不分目标时按总开关要。已放行的不再问。
    public static func request(_ bundleIDs: [String], everything: Bool = false) {
        var options: [String: Any] = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        if let target = targetOption {
            if everything, let all = allApplicationsTarget {
                options[target] = all
            } else if !bundleIDs.isEmpty {
                options[target] = bundleIDs
            }
        }
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    /// 这台机器的系统分目标授权(macOS 27.3 起)。
    public static var isScoped: Bool { targetOption != nil }

    public static let system: Probe = {
        guard let target = targetOption, let everything = allApplicationsTarget else {
            return Probe(trusted: { AXIsProcessTrusted() })
        }
        return Probe(trusted: { AXIsProcessTrusted() },
                     targeted: { AXIsProcessTrustedWithOptions([target: $0] as CFDictionary) },
                     allApps: { AXIsProcessTrustedWithOptions([target: everything] as CFDictionary) })
    }()

    private static let targetOption = constant("kAXTrustedCheckOptionTargetBundleIdentifier")
    private static let allApplicationsTarget = constant("kAXTrustedCheckTargetAllApplications")

    /// 按名字取系统的字符串常量:编译用的 SDK 可能早于 27.3,直接写常量名编不过。
    private static func constant(_ name: String) -> String? {
        guard #available(macOS 27.3, *),
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return symbol.load(as: CFString.self) as String
    }

    // MARK: 新进程复查

    /// `<本程序> --accessibility-status <bundle id,…>`:只查不弹窗,标准输出一行结论就退出。
    public static let freshProcessFlag = "--accessibility-status"
    public static let freshProcessTimeout: TimeInterval = 3

    /// 起一个本程序的新进程问一遍并记下来,回来之后 `scope()` / `allows(_:)` 就按它答。起不来、超时、认不出输出时保留
    /// 原来的结论。会阻塞(最多 `freshProcessTimeout`),别在主线程调。
    public static func checkInFreshProcess(_ bundleIDs: Set<String>) {
        guard isScoped, let executable = Bundle.main.executablePath else { return }
        let inProcess = snapshot(of: bundleIDs, system)
        guard let result = ProcessRunner.run(executable, [freshProcessFlag, bundleIDs.sorted().joined(separator: ",")],
                                             timeout: freshProcessTimeout),
              result.succeeded, let fresh = decode(result.stdoutText) else {
            logger.notice("fresh process check failed, keeping the previous answer")
            return
        }
        if fresh != inProcess {
            logger.notice("""
                scope in-process=\(inProcess.scope.rawValue, privacy: .public) fresh=\(fresh.scope.rawValue, privacy: .public) \
                allowed in-process=\(inProcess.allowed.count) fresh=\(fresh.allowed.count)
                """)
        }
        state.withLock { $0.fresh = FreshAnswer(asked: bundleIDs, inProcess: inProcess, fresh: fresh) }
    }

    /// 一行结论:`partial com.a,com.b`。纯函数,selftest 覆盖。
    public static func encode(_ snapshot: Snapshot) -> String {
        "\(snapshot.scope.rawValue) \(snapshot.allowed.sorted().joined(separator: ","))"
    }

    public static func decode(_ text: String) -> Snapshot? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", maxSplits: 1)
        guard let first = parts.first, let scope = Scope(rawValue: String(first)) else { return nil }
        return Snapshot(scope: scope, allowed: parts.count > 1 ? identifiers(String(parts[1])) : [])
    }

    static func identifiers(_ list: String) -> Set<String> {
        Set(list.split(separator: ",").map(String.init))
    }

    /// 启动时最先调:带 `freshProcessFlag` 就查一次、写出结论并退出,不起 App。查询放在别的线程上,主线程等满
    /// `freshProcessTimeout` 还没结果就以非零码退出。
    public static func runFreshProcessQueryIfRequested(arguments: [String] = CommandLine.arguments) {
        guard let i = arguments.firstIndex(of: freshProcessFlag), i + 1 < arguments.count else { return }
        let bundleIDs = identifiers(arguments[i + 1])
        Thread.detachNewThread {
            FileHandle.standardOutput.write(Data((encode(snapshot(of: bundleIDs, system)) + "\n").utf8))
            exit(0)
        }
        Thread.sleep(forTimeInterval: freshProcessTimeout)
        exit(1)
    }

    // MARK: 验证用

    /// 当作放行到这一步(`debug/accessibility-access`),只在内存里;nil 撤掉。
    public static func simulate(_ snapshot: Snapshot?) {
        state.withLock { $0.simulated = snapshot }
    }

    public static var simulated: Snapshot? { state.withLock { $0.simulated } }
}
