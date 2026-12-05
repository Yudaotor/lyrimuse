import Foundation
import LyrimuseCoreBase

/// 添加 / 更新面板和自动检查给 plugin-validate 读的临时脚本:`<临时目录>/lyrimuse-plugin-<UUID>/plugin.js`。
/// 用完各自 `discard`;App 退出时 `discardAll` 收掉还开着的;被强杀、崩溃漏下的由下次启动的 `sweep` 收。见 14 章决策 301。
@MainActor
public final class LyricPluginScratch {
    public nonisolated static let prefix = "lyrimuse-plugin-"
    /// 超过这么久没动过才算漏下的:别的进程(并排开着的另一份 App、selftest)正在用的不碰。
    public nonisolated static let staleAfter: TimeInterval = 3600

    public let root: URL
    /// 这次运行里建了、还没删的目录。
    public private(set) var live: Set<URL> = []

    public init(root: URL = FileManager.default.temporaryDirectory) {
        self.root = root
    }

    /// 写一份脚本,返回 `plugin.js` 的路径;写不成时连目录一起删掉、返回 nil。
    public func make(_ data: Data) -> URL? {
        let dir = root.appendingPathComponent(Self.prefix + UUID().uuidString, isDirectory: true)
        let file = dir.appendingPathComponent(LyricPluginDirectory.scriptName)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
        live.insert(dir.standardizedFileURL)
        return file
    }

    /// 删掉 `make` 给出的那份(传 `plugin.js` 的路径)。
    public func discard(_ file: URL) {
        let dir = file.deletingLastPathComponent().standardizedFileURL
        try? FileManager.default.removeItem(at: dir)
        live.remove(dir)
    }

    public func discardAll() {
        for dir in live { try? FileManager.default.removeItem(at: dir) }
        live.removeAll()
    }

    /// 只认 `lyrimuse-plugin-` 加 `UUID().uuidString` 那种写法;`lyrimuse-plugin-secrets-…` 这类别的前缀不算。
    public nonisolated static func isScratchName(_ name: String) -> Bool {
        guard name.hasPrefix(prefix) else { return false }
        let rest = String(name.dropFirst(prefix.count))
        return UUID(uuidString: rest)?.uuidString == rest
    }

    /// 收掉 `root` 下漏下的临时脚本目录:名字对得上、是真目录不是链接、里面只有 `plugin.js` 一个普通文件、
    /// 目录和脚本都超过 `staleAfter` 没动过。返回删掉的目录。
    @discardableResult
    public nonisolated static func sweep(in root: URL = FileManager.default.temporaryDirectory, now: Date = Date()) -> [URL] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .contentModificationDateKey]
        guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: keys) else { return [] }
        func stale(_ values: URLResourceValues) -> Bool {
            guard let modified = values.contentModificationDate else { return false }
            return now.timeIntervalSince(modified) > staleAfter
        }
        var removed: [URL] = []
        for dir in entries where isScratchName(dir.lastPathComponent) {
            guard let values = try? dir.resourceValues(forKeys: Set(keys)), values.isDirectory == true,
                  values.isSymbolicLink != true, stale(values),
                  (try? fm.contentsOfDirectory(atPath: dir.path)) == [LyricPluginDirectory.scriptName] else { continue }
            let script = dir.appendingPathComponent(LyricPluginDirectory.scriptName)
            guard let scriptValues = try? script.resourceValues(forKeys: Set(keys)), scriptValues.isRegularFile == true,
                  scriptValues.isSymbolicLink != true, stale(scriptValues) else { continue }
            if (try? fm.removeItem(at: dir)) != nil { removed.append(dir) }
        }
        return removed
    }
}
