import ApplicationServices
import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// Pine Player 的播放列表,给引擎预解析(`PlayerQueryServer` 的 `pine_queue`,引擎侧 `pinequeue.go`)。它没有脚本接口、列表不落盘,
/// 只有主窗口里那张表:每行一格,格里依次是歌名(`AXHelp` 是文件名)、「歌手 ∙ 专辑」、封面、时长。看不见的行辅助功能树里照样有、
/// 文字齐全。随机开着时列表不重排、跳着放,开没开读不出,由引擎按换歌行为推断;循环档读菜单的勾(`PineMenuControl`,四项的意思见它头注)。
/// 每行的歌名歌手按系统那份的拆法换(`PinePlayerInfo.identity(title:artist:)`),跟这首真播到时写进播放状态的是同一份。
/// 跨进程读一行约 3 毫秒、占它的主线程,最多读 `maxRows` 行、到 `readBudget` 为止。见 02 章决策 168。
public enum PinePlaylist {
    public static let maxRows = 500
    public static let readBudget: TimeInterval = 4

    /// 表里一行的原文。
    public struct Row: Equatable, Sendable {
        public var title: String
        public var artistAlbum: String
        public var duration: String
        public var fileName: String

        public init(title: String, artistAlbum: String, duration: String, fileName: String) {
            self.title = title
            self.artistAlbum = artistAlbum
            self.duration = duration
            self.fileName = fileName
        }
    }

    public struct Track: Codable, Equatable, Sendable {
        public var title: String
        public var artist: String
        public var album: String
        /// 秒,0 = 读不出。
        public var duration: Double
        /// Pine 是文件名,reAMP(`ReampPlaylist`)是完整路径。
        public var file: String

        public init(title: String, artist: String, album: String, duration: Double, file: String) {
            self.title = title
            self.artist = artist
            self.album = album
            self.duration = duration
            self.file = file
        }
    }

    /// 交给引擎的那份;`repeating` 是 `off` / `one` / `all`(同 `PlayerQueryRepeat`),另有 `stop`(「无」:放完当前这首就停),读不出为 nil。
    public struct QueueReply: Codable, Equatable, Sendable {
        public var tracks: [Track]
        public var repeating: String?

        public init(tracks: [Track], repeating: String?) {
            self.tracks = tracks
            self.repeating = repeating
        }
    }

    /// 一行换成曲目。视频那一行歌手留空:引擎预取跳过歌手空的行(`pinequeue.go` 的 `pineListUpcoming`),行号不动;视频那一格
    /// 显示的不是歌手(真机见过「MP4」)。纯函数,selftest 覆盖。
    public static func track(_ row: Row, video: Bool = false) -> Track {
        let id = PinePlayerInfo.identity(title: row.title, artist: row.artistAlbum)
        return Track(title: id.title, artist: video ? "" : id.artist, album: id.album, duration: duration(row.duration) ?? 0,
                     file: row.fileName)
    }

    /// 这一行的文件按扩展名一定是视频(`PinePlayerInfo.videoExtensions`)为 true;`.mp4` 定不了,为 nil。纯函数,selftest 覆盖。
    public static func videoByName(_ fileName: String) -> Bool? {
        let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        if PinePlayerInfo.videoExtensions.contains(ext) { return true }
        return ext == "mp4" ? nil : false
    }

    /// 这一行是不是视频:`.mp4` 按当前这首所在的目录拼出路径看有没有画面轨(同引擎 `pineFillPaths` 的拼法),不知道目录时当不是。
    public static func isVideo(_ row: Row, directory: String?) -> Bool {
        if let known = videoByName(row.fileName) { return known }
        guard let directory, !row.fileName.isEmpty else { return false }
        let path = (directory as NSString).appendingPathComponent(row.fileName)
        if let hit = mp4Videos.withLock({ $0[path] }) { return hit }
        let video = MP4VideoTrack.present(path: path)
        mp4Videos.withLock { cache in
            if cache.count >= maxRows { cache.removeAll() }
            cache[path] = video
        }
        return video
    }

    private static let mp4Videos = OSAllocatedUnfairLock<[String: Bool]>(initialState: [:])

    /// 「03:39」「1:02:03」→ 秒。纯函数,selftest 覆盖。
    public static func duration(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        var total = 0
        for part in parts {
            guard let v = Int(part), v >= 0 else { return nil }
            total = total * 60 + v
        }
        return Double(total)
    }

    /// 「重复模式」子菜单打勾的那一项(`PineMenuControl.readCheckedIndex`)→ 交给引擎的写法:列表循环 / 放一遍就停 / 单曲循环 /
    /// 放完当前这首就停。纯函数,selftest 覆盖。
    public static func repeating(checkedIndex: Int?) -> String? {
        switch checkedIndex {
        case 0: return "all"
        case 1: return "off"
        case 2: return "one"
        case 3: return "stop"
        default: return nil
        }
    }

    /// 读列表与循环档;Pine 没在跑、没有辅助功能权限、找不到那张表时为 nil。会阻塞跨进程查询,别在主线程调。
    public static func queueReply() -> QueueReply? {
        guard let rows = readRows() else { return nil }
        let directory = PinePlayerInfo.currentPath.map { ($0 as NSString).deletingLastPathComponent }
        return QueueReply(tracks: rows.map { track($0, video: isVideo($0, directory: directory)) },
                          repeating: repeating(checkedIndex: PineMenuControl.readCheckedIndex()))
    }

    /// 主窗口里那张表的行(格里至少三段文字的那张;侧栏的列表表每格只有一段)。
    static func readRows() -> [Row]? {
        guard let app = MenuBarAX.application(bundleID: PinePlayerInfo.bundleID) else { return nil }
        let deadline = Date().addingTimeInterval(readBudget)
        for window in MenuBarAX.children(app, attribute: kAXWindowsAttribute) {
            for area in MenuBarAX.children(window) where MenuBarAX.string(area, kAXRoleAttribute) == kAXScrollAreaRole {
                for table in MenuBarAX.children(area) where MenuBarAX.string(table, kAXRoleAttribute) == kAXTableRole {
                    let rows = MenuBarAX.children(table, attribute: kAXRowsAttribute)
                    guard let first = rows.first, let firstRow = row(first) else { continue }
                    var out = [firstRow]
                    for element in rows.dropFirst().prefix(maxRows - 1) {
                        guard Date() < deadline else { break }
                        if let r = row(element) { out.append(r) }
                    }
                    return out
                }
            }
        }
        return nil
    }

    /// 一行:格里的文字依次是歌名(`AXHelp` 是文件名)、「歌手 ∙ 专辑」,最后一段是时长;不到三段为 nil。
    private static func row(_ element: AXUIElement) -> Row? {
        guard let cell = MenuBarAX.children(element).first else { return nil }
        var texts: [(value: String, help: String)] = []
        for child in MenuBarAX.children(cell) {
            var values: CFArray?
            let names = [kAXRoleAttribute, kAXValueAttribute, kAXHelpAttribute] as CFArray
            guard AXUIElementCopyMultipleAttributeValues(child, names, [], &values) == .success,
                  let list = values as? [AnyObject], list.count == 3,
                  (list[0] as? String) == kAXStaticTextRole else { continue }
            texts.append(((list[1] as? String) ?? "", (list[2] as? String) ?? ""))
        }
        guard texts.count >= 3, let last = texts.last else { return nil }
        return Row(title: texts[0].value, artistAlbum: texts[1].value, duration: last.value, fileName: texts[0].help)
    }
}
