import Foundation
import LyrimuseCoreBase

/// 设置页那一行时间轴偏移的「作用于哪个播放器」下拉框,候选集怎么算。
///
/// 抽成纯函数放进 Core 的理由跟这个仓库其它几处一样(AGENTS.md 的分层约定):这段逻辑
/// 里有三条**只在特定用户状态下才暴露**的不变量,混在 View 里除了肉眼盯着下拉框以外
/// 没有别的验证办法 —— 而其中一条(配过偏移但已不在信任名单)恰恰就是那版
/// 按播放器偏移翻车的原因。
public enum LyricsOffsetScope {
    /// 「全部播放器」那一项的 tag。空串不可能是任何 App 的 bundle id,拿它当哨兵是安全的;
    /// 它在存储层没有对应物 —— 选中它时改的是既有的 `globalOffsetMs`。
    public static let allPlayersTag = ""

    /// 报上来的 bundle id 按哪个 bundle id 存取偏移:它自己单独配过就是它自己,否则媒体代理进程、浏览器网页应用换成宿主
    /// (`TrustedPlayers.mediaProxyOwner`:Safari 播网页报的是 `com.apple.WebKit.GPU`,设置里列的是 Safari),别的原样。
    /// 自己那份优先:设置里可能直接存着媒体进程、网页应用名下的值,那份照旧生效。Kaset 内嵌网页那份会话在取快照时已经记成
    /// Kaset,走不到换宿主这一步。见 08 章决策 78。
    public static func settingKey(for bundleID: String, isConfigured: (String) -> Bool) -> String {
        if isConfigured(bundleID) { return bundleID }
        return TrustedPlayers.mediaProxyOwner(of: bundleID) ?? bundleID
    }

    /// 候选 bundle id,顺序即展示顺序。媒体代理进程、浏览器网页应用没单独配过的并进宿主那一项(`settingKey`)。
    ///
    /// - `builtInOrder`: 第 1 组内置播放器要按哪个顺序摆——默认是 `PlaybackPlayer.allCases`
    ///   的枚举声明顺序(纯 LyrimuseCore 类型,这个默认值不越层)。设置页
    ///   "时间轴偏移"那一行的下拉调用点改传 `PlaybackPlayer.displayOrder`(按系统语言排,
    ///   跟"选择播放器"图标网格用同一套顺序)——那个属性定义在 App 主
    ///   target 的 `FeatureSettingsStore.swift`(依赖 `AppSettings`/`L10n`),LyrimuseCore
    ///   不能反向依赖它,所以顺序作为参数从外面传进来,而不是这个函数自己在内部读。
    /// - `trusted`: 用户信任的未知播放器(`TrustedPlayers.current`,bundleID → 显示名)。
    /// - `configured`: 已经单独配过偏移(含配成 0)的 bundleID(`LyricsOffsetStore.playerOffsets.keys`)。
    /// - `nowPlaying`: 此刻真正在放的那个,没有就传 nil。
    ///
    /// 四组并集,每组内部按 bundle id 排序(字典遍历顺序不稳定,不排会每次启动乱跳),
    /// 唯一例外是第 1 组——它的顺序就是 `builtInOrder` 给的那个顺序:
    ///  1. 内置播放器 —— 按 `builtInOrder`,**排除 `.auto`**:它的 bundleIdentifier 是空串,
    ///     存进去会被 `setPlayerOffset` 静默丢掉(用户调了没反应也没报错),而「自动」这层
    ///     语义本来就由「全部播放器」承担。
    ///  2. 信任的未知播放器 —— 浏览器就在这一组,是这个功能的动机。
    ///  3. **已经配过偏移的** —— 哪怕它既不是内置、也已经不在信任名单里(取消信任了、App
    ///     卸了)也必须列出来,否则那个单独设置会变成看不见、改不动的隐形值。
    ///  4. 此刻正在放的那个 —— 可能是还没加进信任名单的 App,用户往往正是为它才来调。
    public static func options(builtInOrder: [PlaybackPlayer] = PlaybackPlayer.allCases,
                              trusted: [String: String],
                              configured: Set<String>,
                              nowPlaying: String?) -> [String] {
        var ids: [String] = []
        func append(_ id: String) {
            guard !id.isEmpty else { return }
            let key = settingKey(for: id, isConfigured: configured.contains)
            guard !ids.contains(key) else { return }
            ids.append(key)
        }
        for player in builtInOrder where player != .auto {
            append(player.bundleIdentifier)
        }
        for id in trusted.keys.sorted() { append(id) }
        for id in configured.sorted() { append(id) }
        if let nowPlaying { append(nowPlaying) }
        return ids
    }
}
