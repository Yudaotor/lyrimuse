import Darwin
import Foundation

/// 按启动时的可执行文件路径找进程、结束进程,不起子进程。
///
/// 认内核记下的启动路径(`KERN_PROCARGS2`),不用 `proc_pidpath`:App 更新时旧包被挪走,`proc_pidpath` 跟着文件给出挪过去的
/// 新位置,原路径就对不上了。别的用户的进程读不到,不算。
public enum LaunchedProcesses {
    public static func pids(under directory: String) -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard filled > 0 else { return [] }
        return pids.prefix(Int(filled)).filter { $0 > 0 && isRunning($0, under: directory) }
    }

    /// 结束目录里启动的进程并等它们退完,`timeout` 秒内不退就强制结束。一个都不剩返回 true。
    public static func terminate(under directory: String, timeout: TimeInterval = 0.2) -> Bool {
        var left = pids(under: directory)
        for signal in [SIGTERM, SIGKILL] where !left.isEmpty {
            left.forEach { kill($0, signal) }
            let deadline = Date().addingTimeInterval(timeout)
            repeat {
                left.removeAll { !isRunning($0, under: directory) }
                if !left.isEmpty { usleep(5_000) }
            } while !left.isEmpty && Date() < deadline
        }
        return left.isEmpty
    }

    private static func isRunning(_ pid: pid_t, under directory: String) -> Bool {
        launchPath(pid)?.hasPrefix(directory + "/") ?? false
    }

    /// `KERN_PROCARGS2` 的内容是参数个数(Int32),后面紧跟启动路径,以 0 结尾。
    static func launchPath(_ pid: pid_t) -> String? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let path = buffer[MemoryLayout<Int32>.size..<size].prefix { $0 != 0 }
        return path.isEmpty ? nil : String(decoding: path, as: UTF8.self)
    }
}
