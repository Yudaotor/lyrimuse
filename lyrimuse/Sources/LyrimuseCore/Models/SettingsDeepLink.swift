import Foundation

/// `lyrimuse://settings/<路径>` 指向的设置页。路径是对外契约:发版说明、支持回复、本机不点界面
/// 核对某一页外观都用它;改名要同步 14 章「深链」那条与 lyrimuse-verify-ui skill。
///
///     /lyrics /player /appearance /shortcuts /general /about    顶层分类(= App 里 SettingsTab 的 rawValue)
///     /account/listenbrainz /account/lastfm /account/relay /account/bark /account/discord    账号页
///     /software-update       软件更新页(App 侧另认 ?check=1)
///     /lastfm-suggestions    Last.fm 账号建议页
///     /labs                  「实验室」总览页
///     /labs/lyric-plugins    「实验室 › 自定义歌词来源」列表页;/labs/lyric-plugins/add 另弹添加面板(先弹系统文件选择框),
///                            /labs/lyric-plugins/add-url 另弹粘贴地址的面板(不带地址参数,地址由用户在面板里填),
///                            /labs/lyric-plugins/<插件 id> 另开那个来源的详情面板。插件 id 一定带点,不会跟 add 撞
///     /<页>/<分段>           翻到页里的某个分段(/appearance/overlay、/lyrics/manage、/account/discord/privacy …):
///                            哪一页有哪些分段见 LyrimuseDeepLink.swift 里的 `sectionTable`;本类型的 init 不认分段,
///                            路由先用 `pagePath(of:)` 去掉分段再交给它
///
/// 认不出的路径返回 nil,App 只把设置窗口叫出来、停在上次的分类。大小写不敏感。
public enum SettingsDeepLink: Equatable {
    /// 自定义歌词来源列表页的路径。
    public static let lyricPluginsPath = "labs/lyric-plugins"

    case tab(String)
    case account(Account)
    case softwareUpdate
    case lastfmSuggestions
    case labs
    case lyricPlugins(LyricPluginsTarget)

    /// 自定义歌词来源那一页上开什么。
    public enum LyricPluginsTarget: Equatable {
        case list
        case add
        /// 粘贴地址的面板。不带地址:地址只能由用户在面板里填。
        case addAddress
        case detail(id: String)
    }

    public enum Account: String, CaseIterable {
        case listenbrainz, lastfm, relay, bark, discord
    }

    /// 顶层分类的路径名。必须与 App 的 SettingsTab 的 case 一一对应(selftest settings-ui 组的契约守着)。
    public static let tabNames = ["lyrics", "player", "appearance", "shortcuts", "general", "about"]

    public init?(path: String) {
        let parts = path.lowercased().split(separator: "/").map(String.init)
        if parts.count == 1 {
            switch parts[0] {
            case "software-update": self = .softwareUpdate
            case "lastfm-suggestions": self = .lastfmSuggestions
            case "labs": self = .labs
            default:
                guard Self.tabNames.contains(parts[0]) else { return nil }
                self = .tab(parts[0])
            }
        } else if parts.count == 2, parts[0] == "account", let account = Account(rawValue: parts[1]) {
            self = .account(account)
        } else if parts.count >= 2, parts.count <= 3, parts[0] == "labs", parts[1] == "lyric-plugins" {
            guard parts.count == 3 else { self = .lyricPlugins(.list); return }
            if parts[2] == "add" {
                self = .lyricPlugins(.add)
            } else if parts[2] == "add-url" {
                self = .lyricPlugins(.addAddress)
            } else if LyricPluginSource.isValidID(parts[2]) {
                self = .lyricPlugins(.detail(id: parts[2]))
            } else {
                return nil
            }
        } else {
            return nil
        }
    }
}
