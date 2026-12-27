import Foundation
import LyrimuseCore

// 本地化查找——不用 SwiftUI Text(_:LocalizedStringKey) 自带的自动语言协商,原因是一个
// 坑:纯用 `swift build`(没装完整 Xcode)编译时,SwiftPM 打包 .lproj 资源会把目录名
// 强制转小写(源码里写 zh-Hans.lproj,打包出来的 Bundle 里变成 zh-hans.lproj)。Apple
// 的 Bundle.preferredLocalizations 自动协商依赖精确匹配 BCP-47 语言标签的大小写,一变
// 小写协商就彻底失效——不管系统语言设成中文还是英文,自动协商永远只认到 "en"。绕开
// 办法:自己读 Locale.preferredLanguages 判断该用哪个语言,再手动定位到对应的 .lproj
// 目录、从这个具体路径构造 Bundle 直接查,不受目录名被打小写影响。
//
// 查找起点用 `Bundle.main` 而不是 `Bundle.module`(SwiftPM 生成的资源包访问器)——
// 那个访问器只认两个位置:`.app` 包根目录(故意不放东西进去,放了会导致 codesign 报
// "unsealed contents present in the bundle root"直接拒签,见 build.sh)和**写死指向
// 开发机的绝对路径**,在别的机器上两条路径都失效,`Bundle.module` 会在第一次被访问时
// 直接 `Swift.fatalError`(不可捕获),意味着别人的机器打开这个 App 几乎必崩。改成
// `Bundle.main` 后,`.lproj` 目录直接放在 `Contents/Resources/` 下(build.sh 里的拷贝
// 步骤)——这是 Apple 原生支持、不依赖任何机器的标准位置。
//
// 有哪些语言、系统首选语言怎么归到语言包,都在 LyrimuseCore 的 `UILanguage`:按系统首选语言列表的顺序取第一个有
// 语言包的,一个都没有用英文。要支持一种新语言,照 `UILanguage.packs` 的说明加;这里的查找 / 兜底逻辑不用改。
extension ReportLanguage {
    /// 听歌报告的语言 = 当前界面语言(features.json 的 report_language 也是写它)。
    static var ui: ReportLanguage { ReportLanguage(L10n.current) }

    /// 写进 features.json 的 report_language:平时就是界面语言,验证脚本钉住时是钉住的值(`debugPinKey`)。
    static var featuresValue: String {
        featuresValue(ui: ui.rawValue, pinned: UserDefaults.standard.string(forKey: debugPinKey))
    }
}

enum L10n {
    // current/bundle 每次读都重新解析,不用 `static let` 一次性缓存——否则运行期切换
    // 语言不会立刻生效,得强制重启 App。这里故意不 import AppSettings.shared 来读这个
    // 手动覆盖值:AppSettings 是 `@MainActor` 单例,L10n 是给任何上下文调用的纯查找
    // 工具,不该反过来背上 actor 隔离;两处各自独立读写同一个 UserDefaults key
    // (np:appLanguage,AppSettings.swift 的 Keys.appLanguage 那份负责持久化+驱动
    // Picker,这里只读),字符串必须保持一致但没有编译期耦合。
    private static let languageOverrideKey = "np:appLanguage"

    /// 用户在设置里选的界面语言,原样返回("system" 或 `UILanguage.packs` 里的一项,没设过是 nil)。
    static var languageOverride: String? { UserDefaults.standard.string(forKey: languageOverrideKey) }

    /// 「跟随系统」(默认)时按系统首选语言列表协商,规则在 LyrimuseCore 的 `UILanguage`(selftest 钉着各种标签的分流)。
    /// 手动选的界面语言每次照读(切换当场生效);跟随系统时的协商结果记住 1 秒(`SystemUILanguageCache`),系统语言或地区
    /// 改了当场作废。每次都取 `Locale.preferredLanguages` 的话,三万行逐行查文案就是几百毫秒(见 14 章决策 190)。
    static var current: String {
        if let override = languageOverride, UILanguage.packs.contains(override) { return override }
        _ = localeObserver
        return systemLanguage.language()
    }

    private static let systemLanguage = SystemUILanguageCache()
    private static let localeObserver = NotificationCenter.default.addObserver(
        forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: nil
    ) { _ in systemLanguage.invalidate() }

    /// 界面语言对应的 `Locale` —— 给那些**不走 .strings 表、但仍该跟着界面语言变**的系统
    /// API 用,典型是 `Locale.localizedString(forIdentifier:)` 生成的语言名/地区名。
    ///
    /// 直接用 `Locale.current` 会踩一个坑:「翻译语言包」下拉里
    /// 语言名走 `Locale.current`、状态文案走 `L10n.t()`,于是把界面切成英文之后,同一行里
    /// 左边是「英语」右边是 "Downloaded",中英混排。
    ///
    /// 不是所有 `Locale.current` 都该换成它 —— 判断标准是"这个值是说给眼睛看的界面文本,
    /// 还是关于用户这个人/这台机器的事实":`AppSettings.userReadsChinese`(系统首选语言里有没有中文)
    /// 和译文目标语言的"跟随系统"档(母语不一定有界面语言包)都跟随**系统**语言。只影响没改过的默认值和
    /// 自动排列的「读不读中文」按 `UserLanguagePreference`:手动选了界面语言就按界面语言。
    static var locale: Locale {
        let calendar = (Calendar.autoupdatingCurrent as NSCalendar).calendarIdentifier.rawValue
        return Locale(identifier: UILanguage.formattingLocaleIdentifier(for: current, systemCalendar: calendar))
    }

    /// 代码里拼进文案的括号用全角(中文、日文)还是半角(其余语言,前面空一格)。
    static var usesFullWidthBrackets: Bool { current.hasPrefix("zh") || current == "ja" }

    // 轻量缓存——只在 current 真的变化时才重新构造 Bundle(path:),避免每次 L10n.t(_:)
    // 调用都重新命中磁盘路径查找(一次界面渲染里同一个 View 常常连续调好几十次)。语言
    // 没变时直接复用上一次解析好的 Bundle,观感上跟改动前的 `static let` 版本一样便宜。
    private static var cached: (lang: String, bundle: Bundle)?

    private static var bundle: Bundle {
        let lang = current
        if let cached, cached.lang == lang { return cached.bundle }
        let resolved: Bundle
        if let path = Bundle.main.path(forResource: lang, ofType: "lproj"),
           let b = Bundle(path: path) {
            resolved = b
        } else {
            resolved = Bundle.main
        }
        cached = (lang, resolved)
        return resolved
    }

    // 找不到对应 key 时直接回退显示 key 本身(也就是原始中文文案)——不会崩溃、也不会
    // 显示空白,只是没翻译成目标语言,方便一眼看出漏翻了哪一条。
    static func t(_ key: String) -> String {
        bundle.localizedString(forKey: key, value: key, table: nil)
    }

    /// 不管界面语言,按指定语言包取文案(「改用这种语言」的提示要用那种语言写)。没有这个语言包时同 `t(_:)`。
    static func t(_ key: String, language pack: String) -> String {
        guard let path = Bundle.main.path(forResource: pack, ofType: "lproj"), let b = Bundle(path: path) else { return t(key) }
        return b.localizedString(forKey: key, value: key, table: nil)
    }

    /// 带数量的文案。按 `UILanguage.pluralCategory` 算出这个数量的类别:catalog 里写成 plural 变体的语言,
    /// generate-strings.py 把 one / few / many 生成到「键#one」「键#few」「键#many」、other 生成到键本身;
    /// 类别是 other、或这个语言没写这一类时取键本身那条。
    /// 格式参数照旧由调用方 String(format:) 填。后缀跟 generate-strings.py 的 PLURAL_SUFFIX 必须一致。
    static func plural(_ key: String, count: Int) -> String {
        let category = UILanguage.pluralCategory(count, pack: current)
        if category != .other {
            let form = bundle.localizedString(forKey: key + "#" + category.rawValue, value: missingValue, table: nil)
            if form != missingValue { return form }
        }
        return t(key)
    }

    /// 次数、条数按界面语言写千位分隔(Core `UILanguage.groupedNumber`)。`Int.formatted()` 走的也是它。
    static func number(_ value: Int) -> String { UILanguage.groupedNumber(value, pack: current) }

    /// 把播放器名、平台名填进句子:名字以拉丁字母或数字开头 / 结尾、挨着汉字时补半角空格(Core `MixedScriptSpacing`)。
    /// 只用在模板里 `%@` 直接贴着汉字的那几处;参数按位置取,同 `String(format:)`。
    static func formatNames(_ template: String, _ names: String...) -> String {
        MixedScriptSpacing.format(template, names)
    }

    /// 一句话里几个分句之间的逗号:中文用「，」,其余语言用列表逗号那个键(英文 ", "、日文「、」)。
    static var clauseSeparator: String { current.hasPrefix("zh") ? "，" : t("、") }

    /// 把几样东西拼成句子里的列表(「A、B和C」/ "A, B, and C"),按**界面语言**拼(`locale`)。
    /// 别用 `ListFormatter.localizedString(byJoining:)`:它按系统语言拼。
    static func list(_ items: [String]) -> String {
        if current == "th", let joined = UILanguage.thaiList(items) { return joined }
        let formatter = ListFormatter()
        formatter.locale = locale
        return formatter.string(from: items) ?? items.joined(separator: t("、"))
    }

    private static let missingValue = "\u{0}"
}

extension Int {
    /// 盖住 Foundation 的同名方法:那个按系统语言写,界面语言单独选过时会混进另一种写法(德语界面里写「1,835」)。
    func formatted() -> String { L10n.number(self) }
}
