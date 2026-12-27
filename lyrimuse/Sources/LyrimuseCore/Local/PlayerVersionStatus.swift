import Foundation

/// 一个装的大版本超过我们实测的播放器变体。多版本播放器一个格子可能有好几个(Mac、iPad 各一)。
public struct StalePlayerVariant: Sendable, Equatable {
    public let bundleID: String
    /// 浮层里显示的名字(reAMP、foobar2000 iPad 版 …)。
    public let name: String
    /// 读到的安装版本号。
    public let installed: String
    /// 实测过的最高版本号。
    public let testedTo: String
    /// 安装版本的主版本文字(用在「忽略 2.x」和鼠标提示里)。
    public let majorLabel: String
    /// 属于哪家播放器(`PlaybackPlayer` 的 rawValue)。
    public let player: String

    public init(bundleID: String, name: String, installed: String, testedTo: String, majorLabel: String, player: String) {
        self.bundleID = bundleID
        self.name = name
        self.installed = installed
        self.testedTo = testedTo
        self.majorLabel = majorLabel
        self.player = player
    }
}

/// 从「装了哪些版本」和「忽略到哪个大版本」算出该在哪些格子显标记。纯函数,App 和 selftest 共用。
public enum PlayerVersionStatus {
    /// installedVersions: bundleID → 读到的版本号。读不到或认不出版本号的别放进来(它们天然不提示)。
    /// ignoredMajors: bundleID → 用户已忽略到的主版本文字。
    public static func staleVariants(
        installedVersions: [String: String],
        ignoredMajors: [String: String]
    ) -> [StalePlayerVariant] {
        var out: [StalePlayerVariant] = []
        for row in PlayerTestedVersions.all where row.promptable {
            guard let installed = installedVersions[row.bundleID], !installed.isEmpty else { continue }
            guard PlayerVersionCompare.isStale(installed: installed, testedHighest: row.testedHighest, parts: row.majorParts) else { continue }
            let majorLabel = PlayerVersionCompare.majorLabel(installed, parts: row.majorParts)
            if let ignored = ignoredMajors[row.bundleID], !ignored.isEmpty,
               !PlayerVersionCompare.majorLabelGreater(majorLabel, than: ignored) {
                continue
            }
            out.append(.init(
                bundleID: row.bundleID, name: row.name, installed: installed,
                testedTo: row.testedHighest, majorLabel: majorLabel, player: row.player))
        }
        return out
    }

    /// 按 player rawValue 分组,给设置页每个格子用。
    public static func staleByPlayer(
        installedVersions: [String: String],
        ignoredMajors: [String: String]
    ) -> [String: [StalePlayerVariant]] {
        Dictionary(grouping: staleVariants(installedVersions: installedVersions, ignoredMajors: ignoredMajors), by: \.player)
    }
}
