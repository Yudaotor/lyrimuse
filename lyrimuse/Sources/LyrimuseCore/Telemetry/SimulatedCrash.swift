import Foundation
import LyrimuseCoreBase

/// 调试深链 `debug/crash` 故意造的崩溃。崩之前在崩溃说明目录(`WindowFrameLimit.notesDirectory` 那个)写下本进程号的说明文件,
/// 内容一行 `noteLine`;扫崩溃报告时同一进程号、修改时间跟报告差在 `WindowFrameLimit.noteMatchWindow` 以内的那份标成
/// `simulated`:诊断导出照列,遥测照发但带 `simulated`,接收端统计不算。说明文件跟窗口帧上限那种共用目录和清理。
public enum SimulatedCrash {
    public static let noteLine = "simulated crash: debug/crash"

    public static func record(pid: Int32 = getpid(), in directory: URL) {
        WindowFrameLimit.write(noteLine, pid: pid, in: directory)
    }

    /// 标上了返回 true。
    @discardableResult
    public static func attach(to summary: inout CrashReportSummary, in directory: URL, reportModified: Date) -> Bool {
        guard let pid = summary.pid else { return false }
        let url = WindowFrameLimit.noteURL(pid: pid, in: directory)
        guard let written = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
              abs(reportModified.timeIntervalSince(written)) <= WindowFrameLimit.noteMatchWindow,
              FileIO.readString(url)?.trimmingCharacters(in: .whitespacesAndNewlines) == noteLine else { return false }
        summary.simulated = true
        return true
    }
}
