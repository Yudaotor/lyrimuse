import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 主线程卡顿采样留往期:新的一份挪成 `LogFiles.mainThreadStall` 之前,把原来那份改名成 `<名>-<yyyyMMdd-HHmmss><扩展名>`
/// (时刻取它的修改时间,本地时区),往期最多留 `keepArchives` 份,多出来的从最旧的删起。最新那份的文件名不变;诊断导出带最新那份
/// 和 `namesForExport` 挑出的往期。删除只认 `isArchiveName` 认得出的名字,不按通配删。见 15 章决策 132、133。
public enum MainThreadStallArchive {
    /// 往期最多几份(不算最新那份)。
    public static let keepArchives = 7

    /// `latestName` 拆成名字主干和扩展名(`lyrimuse-main-thread-stall` / `.txt`);没有扩展名时扩展名为空。
    static func split(_ latestName: String) -> (stem: String, ext: String) {
        guard let dot = latestName.lastIndex(of: "."), dot != latestName.startIndex else { return (latestName, "") }
        return (String(latestName[..<dot]), String(latestName[dot...]))
    }

    private static func stampFormatter(timeZone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }

    /// 往期那份的文件名。
    public static func archiveName(latestName: String, modified: Date, timeZone: TimeZone = .current) -> String {
        let (stem, ext) = split(latestName)
        return stem + "-" + stampFormatter(timeZone: timeZone).string(from: modified) + ext
    }

    /// 是不是 `archiveName` 起的名字:主干 + `-` + 8 位数字 + `-` + 6 位数字 + 扩展名。
    public static func isArchiveName(_ name: String, latestName: String) -> Bool {
        let (stem, ext) = split(latestName)
        guard name.hasPrefix(stem + "-"), name.hasSuffix(ext) else { return false }
        let middle = Array(name.dropFirst(stem.count + 1).dropLast(ext.count))
        guard middle.count == 15, middle[8] == "-" else { return false }
        return middle.enumerated().allSatisfy { i, c in i == 8 || c.isASCII && c.isNumber }
    }

    /// 目录里这些文件名中,往期超过 `keep` 份时要删的那几份(按名字里的时刻从旧到新,最旧的先删)。
    public static func namesToDelete(_ names: [String], latestName: String, keep: Int = keepArchives) -> [String] {
        let archives = names.filter { isArchiveName($0, latestName: latestName) }.sorted()
        guard archives.count > keep else { return [] }
        return Array(archives.prefix(archives.count - max(0, keep)))
    }

    /// 诊断导出要带的往期:认得出的往期名里修改时间不早于 `cutoff` 的,按名字里的时刻从新到旧。
    public static func namesForExport(_ entries: [(name: String, modified: Date)], latestName: String, since cutoff: Date) -> [String] {
        entries.filter { isArchiveName($0.name, latestName: latestName) && $0.modified >= cutoff }
            .map(\.name).sorted(by: >)
    }

    /// 读目录版的 `namesForExport`;目录列不出时返回空。
    public static func namesForExport(directory: URL, latestName: String, since cutoff: Date) -> [String] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        let entries: [(name: String, modified: Date)] = names.compactMap { name in
            guard isArchiveName(name, latestName: latestName),
                  let modified = (try? fm.attributesOfItem(atPath: directory.appendingPathComponent(name).path))?[.modificationDate] as? Date
            else { return nil }
            return (name, modified)
        }
        return namesForExport(entries, latestName: latestName, since: cutoff)
    }

    /// 在采样队列上、新的一份挪过去之前调:有最新那份就改名成往期,再按份数删旧的。返回改成的名字(没有最新那份为 nil)。
    @discardableResult
    public static func archiveLatest(directory: URL, latestName: String, keep: Int = keepArchives,
                                     timeZone: TimeZone = .current) -> String? {
        let fm = FileManager.default
        let latest = directory.appendingPathComponent(latestName)
        var archived: String?
        if let modified = (try? fm.attributesOfItem(atPath: latest.path))?[.modificationDate] as? Date {
            let name = archiveName(latestName: latestName, modified: modified, timeZone: timeZone)
            if rename(latest.path, directory.appendingPathComponent(name).path) == 0 { archived = name }
        }
        let names = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in namesToDelete(names, latestName: latestName, keep: keep) {
            unlink(directory.appendingPathComponent(name).path)
        }
        return archived
    }
}
