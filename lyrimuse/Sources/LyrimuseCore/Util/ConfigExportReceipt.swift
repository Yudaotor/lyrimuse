import Foundation

/// 导出设置到文件之后,歌词库那一份没写出来时怎么说。哪一种都要有回执,不说话会分不清导没导出成功。
public enum ConfigExportReceipt: Equatable, Sendable {
    /// 歌词库是空的,本来就只有设置这一个文件。
    case settingsOnly
    /// 有歌词却没打成包。
    case libraryNotPacked

    public static func withoutLibrary(libraryIsEmpty: Bool) -> Self {
        libraryIsEmpty ? .settingsOnly : .libraryNotPacked
    }
}
