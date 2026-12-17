import Foundation

/// 「这位用户读不读中文 / 是不是简体中文用户」:只决定没改过的默认值和自动排列(显示译文的默认值、歌词来源和
/// 推送平台的排列、播放器图标网格)。在 App 里手动选了界面语言就按那个语言包判;跟随系统("system"、没设,
/// 或存的不是现有语言包,同 `L10n.current`)时看系统首选语言。见 14 章决策 344。
///
/// 只在跟随系统时才分「列表里有没有中文」和「第一项是不是中文」:手动选的界面语言只有一个。
public enum UserLanguagePreference {
    /// 手动选的界面语言包;跟随系统时为 nil。
    public static func chosenPack(_ appLanguageOverride: String?) -> String? {
        guard let pack = appLanguageOverride, UILanguage.packs.contains(pack) else { return nil }
        return pack
    }

    /// 读不读中文。跟随系统时系统首选语言列表里任意一项是中文就算(系统设成英文、列表里加了中文的人照样听中文歌)。
    public static func readsChinese(appLanguageOverride: String?, preferredLanguages: [String]) -> Bool {
        if let pack = chosenPack(appLanguageOverride) { return UILanguage.isChineseFamilyTag(pack) }
        return preferredLanguages.contains(where: UILanguage.isChineseFamilyTag)
    }

    /// 首选的是不是中文。跟随系统时只看系统首选语言第一项。
    public static func prefersChinese(appLanguageOverride: String?, preferredLanguage: String?) -> Bool {
        if let pack = chosenPack(appLanguageOverride) { return UILanguage.isChineseFamilyTag(pack) }
        return UILanguage.isChineseFamilyTag(preferredLanguage ?? "")
    }

    /// 首选的是不是简体中文(繁体、粤语没写 Hans 的不算)。跟随系统时只看系统首选语言第一项。
    public static func prefersSimplifiedChinese(appLanguageOverride: String?, preferredLanguage: String?) -> Bool {
        if let pack = chosenPack(appLanguageOverride) { return pack == "zh-hans" }
        guard let tag = preferredLanguage, UILanguage.isChineseFamilyTag(tag) else { return false }
        return !UILanguage.isTraditionalChineseTag(tag)
    }

    /// 只看系统首选语言列表里有没有中文、不看界面语言。老用户补存的「显示译文」默认值按它算。
    public static func legacyReadsChinese(preferredLanguages: [String]) -> Bool {
        preferredLanguages.contains(where: UILanguage.isChineseFamilyTag)
    }

    /// 升级时给「显示译文」这类开关补存默认值:走完过引导的老用户、没碰过这个开关(`stored` 为 nil)、只看系统的
    /// `legacy` 跟界面语言优先的 `current` 不同,返回 `legacy` 让调用方写进去,升级后看到的不变;其余情况返回 nil、不写。
    /// App 只在第一次带这条逻辑启动时判一次(`migrated` 为真后不再判),之后新装的人不会被当成老用户。
    public static func pinnedLegacyDefault(stored: Bool?, completedOnboarding: Bool, migrated: Bool,
                                           legacy: Bool, current: Bool) -> Bool? {
        guard !migrated, stored == nil, completedOnboarding, legacy != current else { return nil }
        return legacy
    }
}
