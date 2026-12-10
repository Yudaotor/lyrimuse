import Foundation

/// 一个 App 图标是从哪个 .app 取的、取的那一刻这个 .app 的文件戳。戳变了就说明系统给的图标可能换了,要重取。
///
/// 戳由三样拼成,各管一种换图标的方式:
/// - .app 目录本身的 inode 和状态改变时间(ctime):整包被替换(更新 App)换 inode;
///   设或去掉 Finder 自定义图标会增删 `Icon\r`、改目录的 FinderInfo,都会动目录的 ctime。
/// - `Icon\r`(自定义图标存在它的资源分叉里)的 inode 和 ctime:App 自带的「换图标」走 `NSWorkspace.setIcon`,
///   每换一次都重建这个文件;只改资源分叉也会动 ctime。用 ctime 不用 mtime:写扩展属性不改 mtime。
/// - `Contents/Info.plist` 的 inode 和 mtime:包没换、只原地覆盖了里面的文件时兜一下。
///
/// 只 `stat`,不读内容,一个 App 三次系统调用;在后台调。见 14 章决策 324。
public struct AppIconSourceStamp: Equatable, Sendable {
    public let appPath: String
    public let fields: [Int64]

    public init(appPath: String, fields: [Int64]) {
        self.appPath = appPath
        self.fields = fields
    }

    /// 现在这个 .app 的戳。路径不在了也给一个戳(那几位是 -1),跟之前的比一定不同。
    public static func current(appPath: String) -> AppIconSourceStamp {
        let customIcon = (appPath as NSString).appendingPathComponent("Icon\r")
        let infoPlist = (appPath as NSString).appendingPathComponent("Contents/Info.plist")
        return AppIconSourceStamp(appPath: appPath,
                                  fields: inodeAndChange(appPath) + inodeAndChange(customIcon) + inodeAndModification(infoPlist))
    }

    /// 这批记下的戳里,现在已经对不上的那几个 key。
    public static func changed<Key: Hashable>(_ recorded: [Key: AppIconSourceStamp],
                                              current: (String) -> AppIconSourceStamp = current(appPath:)) -> [Key] {
        recorded.compactMap { key, stamp in current(stamp.appPath) == stamp ? nil : key }
    }

    private static func inodeAndChange(_ path: String) -> [Int64] {
        var info = stat()
        guard stat(path, &info) == 0 else { return [-1, -1, -1] }
        return [Int64(bitPattern: UInt64(info.st_ino)), Int64(info.st_ctimespec.tv_sec), Int64(info.st_ctimespec.tv_nsec)]
    }

    private static func inodeAndModification(_ path: String) -> [Int64] {
        var info = stat()
        guard stat(path, &info) == 0 else { return [-1, -1, -1] }
        return [Int64(bitPattern: UInt64(info.st_ino)), Int64(info.st_mtimespec.tv_sec), Int64(info.st_mtimespec.tv_nsec)]
    }
}
