import Foundation
import LyrimuseCoreBase

/// `lyrimuse://settings/<路径>` 指向的设置页。路径是对外契约:发版说明、支持回复、本机不点界面
/// 核对某一页外观都用它;改名要同步 14 章「深链」那条与 lyrimuse-verify-ui skill。
///
///     /lyrics /player /appearance /shortcuts /general /about    顶层分类(= App 里 SettingsTab 的 rawValue)
///     /account/listenbrainz /account/lastfm /account/relay /account/bark /account/discord    账号页
///     /software-update       软件更新页(App 侧另认 ?check=1)
///     /lastfm-suggestions    Last.fm 账号建议页
///     /linked-platforms      「关联平台」:没有自己的页面,进上次停留的平台页(ListenBrainz 或 Discord,没有记录时 ListenBrainz),
///                            同点侧栏那一行;两页各自仍是 /account/listenbrainz、/account/discord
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
    /// 「关联平台」的路径(进上次停留的平台页,App 侧 `AccountDestination.linkedPlatformTarget`)。
    public static let linkedPlatformsPath = "linked-platforms"

    case tab(String)
    case account(Account)
    case softwareUpdate
    case lastfmSuggestions
    case linkedPlatforms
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
            case Self.linkedPlatformsPath: self = .linkedPlatforms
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

extension SettingsDeepLink {
    /// `settings/<页>/<分段>` 里的分段:写进哪个 UserDefaults 键、写什么值(设置页各分段选择器读的就是这几个键)。
    /// 分段名在链接里用小写加连字符(`menu-bar`),存的值是 App 里各 `Section` 枚举的 rawValue(`menuBar`)。
    /// 认不出的分段返回 nil,App 只翻到那一页、停在上次的分段。表里的取值 selftest 对着 App 的枚举逐个核对。
    public struct Section: Equatable, Sendable {
        public let storageKey: String
        public let value: String

        public init(storageKey: String, value: String) {
            self.storageKey = storageKey
            self.value = value
        }
    }

    /// 「播放器 › 权限与服务」:系统权限和歌词引擎那一行都在这里。
    public static let permissionsPath = "/player/permissions"
    /// 看得到「歌词引擎」那一行(没在跑时排在最上面、带「启用」)的地方。「歌词引擎未运行」的各处入口都翻到这里。
    public static let engineServicePath = permissionsPath
    /// 「播放器 › 播放器」:选用哪些播放器、没适配的播放器那张卡。
    public static let playersPath = "/player/players"

    /// 每一页的分段:链接里的名字 → 存的值。
    public static let sectionTable: [String: (key: String, values: [String: String])] = [
        "lyrics": (SettingsSearchCatalog.lyricsSectionKey,
                   ["fetch": "fetch", "translation": "translation", "display": "display", "manage": "manage",
                    "sources": "fetch", "language": "translation", "timing": "display", "library": "manage"]),
        "player": (SettingsSearchCatalog.playerSectionKey,
                   ["players": "players", "linkage": "linkage", "permissions": "permissions"]),
        "appearance": (LyricsSurface.appearanceSectionStorageKey,
                       ["overlay": "overlay", "notch": "notch", "menu-bar": "menuBar", "touch-bar": "touchBar", "live-activity": "liveActivity",
                        "lyrics-window": "lyricsWindow", "web-lyrics": "lyricsWindow", "obs": "overlay"]),
        "account/lastfm": (SettingsSearchCatalog.lastfmSectionKey,
                           ["stats": "stats", "chart": "chart", "on-this-day": "onThisDay", "settings": "settings"]),
        "account/listenbrainz": (SettingsSearchCatalog.listenBrainzSectionKey,
                                 ["stats": "stats", "chart": "chart", "footprint": "footprint", "settings": "settings"]),
        "account/discord": (SettingsSearchCatalog.discordSectionKey,
                            ["display": "display", "buttons": "buttons", "privacy": "privacy"]),
    ]

    /// 路径本身不是一页、去掉最后一段恰好是一页时,返回那一页(`/lyrics/manage` → `/lyrics`;认不出的分段同样翻到那一页,
    /// 见 14 章决策 92);别的原样。给 `init(path:)` 用。
    public static func pagePath(of path: String) -> String {
        var parts = path.lowercased().split(separator: "/").map(String.init)
        guard parts.count >= 2, SettingsDeepLink(path: path) == nil else { return path }
        parts.removeLast()
        let page = "/" + parts.joined(separator: "/")
        return SettingsDeepLink(path: page) == nil ? path : page
    }

    /// 路径里带的分段;没带、或者这一页没有这个分段时是 nil。
    public static func section(in path: String) -> Section? {
        let parts = path.lowercased().split(separator: "/").map(String.init)
        guard parts.count >= 2, let name = parts.last else { return nil }
        let page = parts.dropLast().joined(separator: "/")
        guard let entry = sectionTable[page], let value = entry.values[name] else { return nil }
        return Section(storageKey: entry.key, value: value)
    }
}
