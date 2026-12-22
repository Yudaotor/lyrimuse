import Foundation
import LyrimuseCoreBase

/// 崩溃时开着哪几扇自己的窗口:栈里只有系统帧的崩溃(约束引擎递归这类)靠它看出是哪扇窗。
///
/// 不在崩溃现场收集。App 开着时把「此刻开着的窗口种类」记在崩溃说明目录(`LogFiles.crashNotes`)下本进程自己的小文件里
/// (`OpenWindowsRecorder`),下次启动扫崩溃报告时按进程号 + 进程启动时刻对上那份报告(`attach`)。对不上、没有记录
/// (旧版 App、清过日志目录)就不带,别拿这次启动的窗口顶上。只记种类和设置页名,都是固定名单里的取值,不记标题、尺寸、屏幕。
/// 见 14 章决策 353。
public enum CrashOpenWindows {
    /// 上报的窗口种类:卡顿概况那几种,加上不带场景标识的窗口。Worker(telemetry-worker/src/index.js 的 CRASH_WINDOWS)
    /// 认同一份,两处一起改。`notch-panel` 是灵动岛旁边的音量、快捷编辑、介绍面板;`other` 是有标题栏但认不出的窗口。
    public static let kinds = TelemetryHang.windowTags
        + ["lyrics-mini", "overlay", "notch", "notch-panel", "menubar-lyrics", "apple-music-login", "popover", "sheet", "other"]

    /// 一个进程的记录。`started` 是进程启动时刻(Unix 秒)。
    public struct Note: Codable, Equatable, Sendable {
        public var started: TimeInterval
        public var windows: [String]
        public var settingsPage: String?

        public init(started: TimeInterval, windows: [String], settingsPage: String?) {
            self.started = started
            self.windows = windows
            self.settingsPage = settingsPage
        }

        enum CodingKeys: String, CodingKey {
            case started, windows, settingsPage = "settings_page"
        }
    }

    /// 报告里的进程启动时刻跟记录里的最多差多少还算同一个进程(进程号会复用)。
    public static let startTolerance: TimeInterval = 5

    /// 按类名认的窗口,类名取最后一段(去掉模块名)。
    private static let kindsByClass = [
        "MenuBarPanelWindow": "menubar-panel", "LyricsMiniPanel": "lyrics-mini", "LyricsOverlayWindow": "overlay",
        "NotchLyricsWindow": "notch", "ScreenClampedPanel": "notch-panel", "_NSPopoverWindow": "popover",
    ]

    /// 一扇开着的窗口 → `kinds` 里的取值;状态栏图标、菜单、提示条这类系统小窗返回 nil。
    public static func kind(identifier: String?, className: String, isSheet: Bool, isTitled: Bool) -> String? {
        if isSheet { return "sheet" }
        if let hit = kindsByClass.first(where: { className == $0.key || className.hasSuffix("." + $0.key) || isPrivateClass(className, named: $0.key) }) {
            return hit.value
        }
        if identifier == "menubar-center-lyrics" { return "menubar-lyrics" }
        if identifier == "apple-music-login" { return "apple-music-login" }
        if let tag = identifier.flatMap(TelemetryHang.windowTag(identifier:)) { return tag }
        return isTitled ? "other" : nil
    }

    /// 文件内 private 的类,运行时名字是 `_TtC<模块>P<哈希><长度><类名>` 这种改编名。
    private static func isPrivateClass(_ className: String, named name: String) -> Bool {
        className.hasPrefix("_Tt") && className.hasSuffix("\(name.utf8.count)\(name)")
    }

    /// 只留名单里的、去重、排好序。
    public static func known(_ windows: some Sequence<String>) -> [String] {
        Set(windows).filter(kinds.contains).sorted()
    }

    public static func noteURL(pid: Int, in directory: URL) -> URL {
        directory.appendingPathComponent("\(pid).windows.txt")
    }

    public static func write(_ note: Note, pid: Int, in directory: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(note) else { return }
        FileIO.createDirectory(directory)
        FileIO.write(data, to: noteURL(pid: pid, in: directory))
    }

    /// 报告里的进程号留了记录、进程启动时刻对得上,就把开着的窗口(和设置页)补进摘要。补上了返回 true。
    @discardableResult
    public static func attach(to summary: inout CrashReportSummary, in directory: URL) -> Bool {
        guard let pid = summary.pid, let launched = summary.processLaunched,
              let note = FileIO.decodeJSON(Note.self, from: noteURL(pid: pid, in: directory)),
              abs(launched.timeIntervalSince1970 - note.started) <= startTolerance else { return false }
        let windows = known(note.windows)
        summary.openWindows = windows
        summary.settingsPage = windows.contains("settings")
            ? note.settingsPage.flatMap { TelemetryHang.settingsPages.contains($0) ? $0 : nil } : nil
        return true
    }
}

/// 把此刻开着的窗口种类记进本进程的说明文件。可在任何线程上调:状态加锁存着,跟上次写的不一样才写,写盘在自己的队列上,
/// 不占主线程。
public final class OpenWindowsRecorder: @unchecked Sendable {
    public static let shared = OpenWindowsRecorder()

    /// 开窗入口报了「马上要开」、还没在窗口列表里看到时,先算它开着多久。
    public static let expectationLifetime: TimeInterval = 5

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "me.yudaotor.lyrimuse.open-windows-note", qos: .userInitiated)
    private var target: (directory: URL, pid: Int, started: TimeInterval)?
    private var open: Set<String> = []
    private var expected: [String: Date] = [:]
    private var page: String?
    private var requested: CrashOpenWindows.Note?
    private var writeCount = 0

    public init() {}

    /// 当场记一份(还没开窗就是空的):启动途中崩了也分得清「一扇都没开」和「没有记录」。
    public func start(directory: URL, pid: Int, processStarted: TimeInterval) {
        update { target = (directory, pid, processStarted) }
    }

    /// 窗口列表的实况。已经看到的、过了时限还没看到的,不再按「马上要开」算。
    public func setOpen(_ kinds: some Sequence<String>, now: Date = Date()) {
        let known = Set(CrashOpenWindows.known(kinds))
        update {
            open = known
            expected = expected.filter { !known.contains($0.key) && $0.value > now }
        }
    }

    /// 开窗之前调:崩在这扇窗第一次布局里时,记录里已经有它。
    public func expect(_ kind: String, now: Date = Date()) {
        guard CrashOpenWindows.kinds.contains(kind) else { return }
        update { expected[kind] = now.addingTimeInterval(Self.expectationLifetime) }
    }

    /// `TelemetryHang.settingsPages` 里的取值,设置窗口关着为 nil。
    public func setSettingsPage(_ page: String?) {
        update { self.page = page }
    }

    /// 写过几次盘(自测用),先等排着的写完。
    public func flushedWriteCount() -> Int {
        queue.sync {}
        return lock.withLock { writeCount }
    }

    private func update(_ change: () -> Void) {
        let changed = lock.withLock { () -> Bool in
            change()
            guard let target else { return false }
            let windows = open.union(expected.keys).sorted()
            let note = CrashOpenWindows.Note(started: target.started, windows: windows,
                                             settingsPage: windows.contains("settings") ? page : nil)
            guard note != requested else { return false }
            requested = note
            return true
        }
        guard changed else { return }
        queue.async { [self] in
            let (note, target) = lock.withLock { (requested, self.target) }
            guard let note, let target else { return }
            CrashOpenWindows.write(note, pid: target.pid, in: target.directory)
            lock.withLock { writeCount += 1 }
        }
    }
}
