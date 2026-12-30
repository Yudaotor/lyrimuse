import AppKit
import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 浏览器"允许来自 Apple 事件的 JavaScript"开关的**检测**(去掉了
/// 一键开启)。
///
/// **只检测,不代改**。曾经有过一条"一键开启":读浏览器 profile 里的 `Preferences`(JSON)、
/// 备份、改一个 key、写回。它在这台机器上**从来没成功过** —— 别的 App 读
/// `~/Library/Application Support/<浏览器>/` 需要「完全磁盘访问权限」,没给就直接
/// `NSFileReadNoPermissionError`,第一步就断。而且那个失败**没有系统弹窗、也不进 tccd 的
/// 拒绝日志**,在终端里手动复刻同一段代码却能跑通(终端通常已有该权限),排查时极具误导性。
///
/// 整条移除、统一让用户自己去浏览器菜单里开:为一个布尔开关要求完全
/// 磁盘访问权限不划算,而且这个 App 是 ad-hoc 签名、**每次构建 cdhash 都变,TCC 授权会被
/// 下一次构建作废** —— 就算给了权限也留不住。别再把这条路加回来。
///
/// 见 `BrowserPositionProbe` 头注:这个开关是 `execute … javascript`/`do JavaScript` 探针
/// 能不能工作的前提,跟 macOS 系统层的 Automation/TCC 授权(`MusicAutomationPermission` 管
/// 的那个,有系统弹窗)完全独立,是各浏览器自己加的第二道闸,默认关闭。这里只管"检测现在
/// 开没开 + 能不能自动打开",不碰 TCC、不碰系统弹窗。
///
/// 两套完全不同的机制(逐个用 `strings` 翻二进制 + 实际读文件验证过,不是凭直觉猜的):
///
/// - **Chromium 系**(Arc / Chrome / Edge / Brave,同源于 Chromium 本体——四家的真实引擎二进制里都
///   搜到一模一样的 pref key 字面量 `browser.allow_javascript_apple_events`,不是 Arc 私货):
///   存在各自独立的 Preferences JSON 文件里,厂商目录名不同,但 key 名和数据形状完全一致。
///   这个开关只在**浏览器启动时读一次**,运行中改文件不会被感知,浏览器退出时还会把内存里
///   的旧值原样写回**覆盖掉**刚改的内容——所以只能在浏览器完全退出时改,改完提示用户重新
///   打开才生效。
/// - **Safari**(WebKit):完全是另一套,走 macOS 标准的 `CFPreferences`/`com.apple.Safari`
///   域,key 叫 `AllowJavaScriptFromAppleEvents`(注意大小写跟 Chromium 那个不一样,这是
///   两套独立实现,不是同一个值的两种拼法)。AppleScript 命令也不同名——Safari 用
///   `do JavaScript … in tab`,Chromium 系用 `execute (tab) javascript`,`BrowserPositionProbe`
///   自己按 family 分支生成对应语法,这里不管探测脚本,只管这个开关本身。
///
/// 没有登记在 `chromiumEntries` 或 Safari 分支里的浏览器(Firefox 等)一律 `.unsupported`——
/// 调用方应该原样跳过,不强行展示"不支持"提示,更不能瞎猜一个可能压根不对的路径去写。
public enum BrowserAutomationPermission {
    /// rawValue 用来持久化(见 `manuallyAddedFamilies` 那段的双写模式),别改这两个字符串 ——
    /// 改了等于让用户已经加过的浏览器在下次启动时解不出来、静默消失。
    public enum Family: String, Equatable, Sendable {
        case chromium
        case safari
    }

    /// bundleID → 这个 Chromium 系浏览器自己的 Preferences JSON 路径。
    /// 只登记**实测验证过**存在这个 key 的浏览器——Vivaldi 大概率同源同构,但这台机器
    /// 没装、没法验证,先不瞎登记一个没实测过的路径。Brave 的厂商目录是两层
    /// (`BraveSoftware/Brave-Browser/`),不是 `Brave/`。
    private static let chromiumPrefsPaths: [String: String] = [
        "company.thebrowser.Browser": "\(NSHomeDirectory())/Library/Application Support/Arc/User Data/Default/Preferences",
        "com.google.Chrome": "\(NSHomeDirectory())/Library/Application Support/Google/Chrome/Default/Preferences",
        "com.microsoft.edgemac": "\(NSHomeDirectory())/Library/Application Support/Microsoft Edge/Default/Preferences",
        "com.brave.Browser": "\(NSHomeDirectory())/Library/Application Support/BraveSoftware/Brave-Browser/Default/Preferences",
    ]
    /// 内置的 Chromium 系浏览器里,`chromiumPrefsPaths` **没有**登记偏好路径的那几个。
    /// `family(...)` 要判出它们是 Chromium 系(驱得动、读得到网页),但偏好路径没有可靠依据
    /// —— `enableChromium` 会覆盖写那个文件,路径猜错就是拿用户的配置文件去赌 —— 所以不登记,
    /// `status(...)` 恒为 `.unknown`(界面上的「无法确认」),只给手动指引,跟手动加进来的
    /// Chromium 系同一个降级。Ardia 另有自己的 `session.json` 开关,也不代写,一样按「无法确认」处理。
    /// 见 02 章决策 253、440。
    private static let chromiumBundleIDsWithoutKnownPrefs: Set<String> = [
        "com.vivaldi.Vivaldi",
        "com.ardia.browser",
        "com.citrolabs.ego.lite",
        "ai.perplexity.comet",
        "com.naver.Whale",
        "at.studio.AsideBrowser",
    ]
    static let safariBundleID = "com.apple.Safari"
    private static let safariPrefKey = "AllowJavaScriptFromAppleEvents" as CFString
    private static let chromiumPrefKey = "allow_javascript_apple_events"

    /// 设置页「+」菜单里**默认列出来**的那几个浏览器,固定展示顺序(不是字典的无序 keys)。
    /// 按这份列表过滤"这台机器上装了哪些"再展示,不要求"必须先被信任过"(用户
    /// 要求:选一个没信任过的已安装浏览器,应该一步自动信任+配对,而不是先逼用户去那个
    /// 浏览器里放首歌被动等检测)。
    ///
    /// **这是一份"默认展示"名单,不是"支持"名单 —— 两件事别混**。这里没有
    /// 的浏览器照样驱得动:能不能驱动由 `family(forBundleID:)` 说了算,而它认的是
    /// `chromiumPrefsPaths` / `chromiumBundleIDsWithoutKnownPrefs` / Safari / 用户手动加过的那批,
    /// 跟这份展示名单是两套东西。往这里加的浏览器必须同时被 `family(...)` 判得出引擎族
    /// (在 `chromiumPrefsPaths` 或 `chromiumBundleIDsWithoutKnownPrefs` 里,或是 Safari),否则菜单里
    /// 列得出、`family(...)` 却判不出引擎族。见 02 章决策 253、440。
    public static let knownBrowserBundleIDs: [String] = [
        "com.google.Chrome",
        "com.microsoft.edgemac", // Edge
        "com.brave.Browser", // Brave
        "company.thebrowser.Browser", // Arc
        safariBundleID,
        "com.vivaldi.Vivaldi",
        "com.ardia.browser", // Ardia
        "com.citrolabs.ego.lite", // ego lite
        "ai.perplexity.comet", // Comet
        "com.naver.Whale", // Naver Whale
        "at.studio.AsideBrowser", // Aside
    ]

    public static func family(forBundleID bundleID: String) -> Family? {
        if chromiumPrefsPaths[bundleID] != nil { return .chromium }
        if chromiumBundleIDsWithoutKnownPrefs.contains(bundleID) { return .chromium }
        if bundleID == safariBundleID { return .safari }
        return manuallyAddedFamilies[bundleID]
    }

    // MARK: - 不让外部读网页的浏览器

    /// Chromium 系,正常启动时却执行不了外部发来的 JavaScript,也没有给用户的开关:Dia 有这条命令但一律回绝,
    /// Opera 三款的词典里这条命令在注释里、实际没有。引擎族照判 `.chromium`(播放那一侧的规则要用),
    /// 往网页里发事件的一律先过 `pageReadingFamily`。浏览器开放之后从这里删掉,并核对它的标签页类
    /// (`AppleEventBrowser.Dictionary`)。见 02 章决策 427、428。
    private static let pageReadingBlockedBundleIDs: Set<String> = [
        "company.thebrowser.dia", // Dia
        "com.operasoftware.Opera",
        "com.operasoftware.OperaGX",
        "com.operasoftware.OperaAir",
    ]

    /// 这个浏览器的网页读不到:界面上换成一句说明,不给开关指引、检测和授权入口。
    public static func blocksPageReading(bundleID: String) -> Bool {
        pageReadingBlockedBundleIDs.contains(bundleID)
    }

    /// 能往它的网页里发事件时的引擎族;读不到网页的浏览器为 nil,跟没有脚本命令的一样跳过。
    public static func pageReadingFamily(forBundleID bundleID: String) -> Family? {
        blocksPageReading(bundleID: bundleID) ? nil : family(forBundleID: bundleID)
    }

    // MARK: - 用户手动挑进来的浏览器

    /// 用户自己从「应用程序」里挑进来的浏览器 → **实测判定**出的引擎族。
    ///
    /// 上面那两张表只登记实测验证过的浏览器(理由见 `chromiumPrefsPaths` 那段),所以设置页
    /// 「添加浏览器」菜单原本只列得出四个,而 Brave / Vivaldi / Chromium / 各种 Beta
    /// 通道其实都是 Chrome 的分支、连脚本字典一起继承了(同一个四字码 `CrSuExJa`),本来就
    /// 驱得动。所以「+」菜单里保留一条「从应用程序中选择…」,让人自己从本机挑
    /// 一个浏览器 —— 这份字典就是那条路的落点。
    ///
    /// 它只影响 `family(...)`(= "这个 App 驱不驱得动"),**不影响 `chromiumPrefsPaths`**
    /// (= "那个 JS 开关存在哪")。手动加进来的 Chromium 浏览器没有登记过 Preferences 路径,
    /// 于是 `status(...)` 恒为 `.unknown`、`enable(...)` 恒为 `.unsupported` —— 这是**有意的
    /// 降级,不是漏做**:那个路径每个浏览器一个样(Arc→`Arc/`、Chrome→`Google/Chrome/`、
    /// Edge→`Microsoft Edge/`,没有公式能从 bundleID 推出来),而 `enableChromium` 是会
    /// **覆盖写**那个文件的 —— 猜错路径就是拿用户别的浏览器的配置文件去赌。宁可让 UI 告诉
    /// "这个浏览器请你自己去它的菜单里开那一项"。
    ///
    /// 启动时由 `AppDelegate` 从 `AppSettings` 灌进来,跟
    /// `BrowserPositionProbe.platformBrowserPairs` 同一个"持久化在 AppSettings、运行期同步进
    /// 单例"的双写模式 —— 只写一边的话要么关了 App 就忘,要么改了要等下次启动才生效。
    ///
    /// 加锁:设置页在主线程改它,探针在后台线程经 `family(forBundleID:)` 读它,不加锁就是字典的并发读写。
    public static var manuallyAddedFamilies: [String: Family] {
        get {
            manualFamiliesLock.lock()
            defer { manualFamiliesLock.unlock() }
            return manualFamiliesStorage
        }
        set {
            manualFamiliesLock.lock()
            manualFamiliesStorage = newValue
            manualFamiliesLock.unlock()
        }
    }
    private static let manualFamiliesLock = NSLock()
    private static var manualFamiliesStorage: [String: Family] = [:]

    /// Chromium 系 `execute javascript` 与 Safari `do JavaScript` 的 AppleScript **四字码**。
    ///
    /// 认码不认名字:命令的显示名会随浏览器本地化/改版变,四字码是 AppleScript 的 ABI,
    /// 改了等于破坏所有既有脚本,没人会动。在这台机器上逐个实测:
    /// Chrome / Edge / Arc 的 sdef 里都是 `<command name="execute" code="CrSuExJa">`,
    /// Safari 是 `<command name="do JavaScript" code="sfridojs">`;而 The Unarchiver /
    /// 音乐 / QQ音乐 这类非浏览器**一处都匹配不到** —— 正是要靠这一点把选错的 App 挡回去。
    private static let chromiumJavaScriptCode = "CrSuExJa"
    private static let safariJavaScriptCode = "sfridojs"

    /// 现场判定一个 App 能不能被这套探针驱动 —— 判据是它的**脚本定义**里有没有"执行
    /// JavaScript"这条命令,而不是"名字看起来像不像浏览器"。判不出来返回 nil,调用方应该
    /// 据此拒绝添加并说清理由,别加进来一个永远不会工作的配对。
    ///
    /// `blocksPageReading` 名单里的先认下、不看词典:它们本来就读不到网页,收不收不能取决于词典里还有没有那个四字码。
    ///
    /// 走 bundle 内的 sdef 文件而不是 shell 调 `/usr/bin/sdef`:后者要起一个子进程,而这条
    /// 路径在用户点「选择」之后同步跑;四个浏览器实测都能从 `Info.plist` 的
    /// `OSAScriptingDefinition` 键拿到文件名、在 `Contents/Resources/` 下找到。
    public static func detectedFamily(forAppAt appURL: URL) -> Family? {
        guard let bundle = Bundle(url: appURL) else { return nil }
        if let bundleID = bundle.bundleIdentifier, blocksPageReading(bundleID: bundleID) { return .chromium }
        guard let rawName = bundle.object(forInfoDictionaryKey: "OSAScriptingDefinition") as? String else { return nil }
        // 只取文件名:这个值来自**别人的** Info.plist,原样往路径上拼的话 `../..` 就能让我们
        // 去读 bundle 外的文件。
        let sdefName = (rawName as NSString).lastPathComponent
        guard !sdefName.isEmpty else { return nil }
        let sdefURL = appURL
            .appendingPathComponent("Contents/Resources")
            .appendingPathComponent(sdefName)
        guard let data = FileManager.default.contents(atPath: sdefURL.path),
              let text = String(data: data, encoding: .utf8)
        else { return nil }
        if text.contains(chromiumJavaScriptCode) { return .chromium }
        if text.contains(safariJavaScriptCode) { return .safari }
        return nil
    }

    /// **这个 bundle id 到底驱不驱得动** —— `family(...)` 的加强版:登记表里查不到时,
    /// 再去这个 App 自己的 bundle 里现场读一次脚本定义(`detectedFamily`)。
    ///
    /// 为什么需要它(「已经被信任了,就应该出现在这个列表里面」):
    /// 设置页「+」菜单现在也把**已信任的播放器**当候选来源,而信任列表里只有 bundle id 和
    /// 显示名 —— 那些"用户在'发现未知播放器'卡里点了信任"的浏览器从来没被登记过引擎族,
    /// `family(...)` 对它们返回 nil,不现场判一次就永远进不了候选。
    ///
    /// **判定结果(含 nil)进内存缓存**:这条路要读别人 bundle 的 Info.plist 和 sdef 文件,
    /// 而调用点是 SwiftUI 的 body —— 每次重绘、每次回到前台都会跑一遍。缓存活到进程结束,
    /// 用户中途换装了同 bundle id 的另一个版本要重启才认,这个代价可以接受。
    ///
    /// **只准主线程调**(`@MainActor`):缓存是个裸 static 字典,而 `family(...)` 会被
    /// `BrowserPositionProbe` 在后台线程读。两者不共享这份字典,加上这条隔离才说得清。
    @MainActor
    public static func resolvedFamily(forBundleID bundleID: String) -> Family? {
        if let known = family(forBundleID: bundleID) { return known }
        if let cached = detectedFamilyCache[bundleID] { return cached }
        let resolved = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .flatMap { detectedFamily(forAppAt: $0) }
        detectedFamilyCache[bundleID] = resolved
        return resolved
    }

    @MainActor
    private static var detectedFamilyCache: [String: Family?] = [:]

    /// 这个浏览器有没有真的装在这台机器上——UI 层用它决定要不要展示这一行,免得对着
    /// 一个没装的 App 空谈"检测/开启"。
    public static func isInstalled(bundleID: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    public static func isRunning(bundleID: String) -> Bool {
        PlayerProcess.isRunning(bundleID: bundleID, includingAliases: false)
    }

    public enum Status: Equatable, Sendable {
        case enabled
        case disabled
        /// 开关状态**查不到**:Chromium 系是 Preferences 文件读不到/解析不出来(装了但从没
        /// 启动过、格式变了、或最常见的——没有「完全磁盘访问权限」);Safari 是
        /// `CFPreferencesCopyAppValue` 返回 nil(`com.apple.Safari` 是 TCC 保护域,同样多半
        /// 是权限问题)。跟"确定关着"的 `disabled` 区分开,UI 上给不同的提示,别把"不确定"
        /// 说成"确定没开"。
        ///
        /// 之前 Safari 分支把 nil 判成 `disabled`(那时这里还写着"Chromium 系
        /// 专属"),导致开关明明勾着却被告警"已经被关掉了"——详见 `status` 里 Safari 分支的
        /// 那段注释。
        case unknown
        case unsupported
    }

    /// 那道开关存在哪是登记过的:Safari 和 `chromiumPrefsPaths` 里那几家是,手动加进来的 Chromium 系不是(恒为 `.unknown`)。
    public static func hasKnownPrefsLocation(forBundleID bundleID: String) -> Bool {
        bundleID == safariBundleID || chromiumPrefsPaths[bundleID] != nil
    }

    public static func status(forBundleID bundleID: String) -> Status {
        guard let family = family(forBundleID: bundleID) else { return .unsupported }
        switch family {
        case .safari:
            // Safari 的偏好在它自己的容器里。没有「完全磁盘访问」时读到的本来就是 nil,还可能以 Lyrimuse 的名义
            // 弹「想访问其他 App 的数据」,所以不读。见 02 章决策 239。
            guard FullDiskAccessProbe.isGranted() else { return .unknown }
            return safariStatus(fromPrefValue:
                CFPreferencesCopyAppValue(safariPrefKey, safariBundleID as CFString))
        case .chromium:
            guard let dict = readChromiumPrefs(bundleID: bundleID) else { return .unknown }
            let browserDict = dict["browser"] as? [String: Any]
            return (browserDict?[chromiumPrefKey] as? Bool) == true ? .enabled : .disabled
        }
    }

    /// Safari 那道开关的判据,从 `CFPreferencesCopyAppValue` 的返回值算出状态。
    ///
    /// 拆成纯函数只为一件事:让 selftest 能覆盖 nil 这一档而不碰系统偏好(同本仓库
    /// "网络函数拆出纯判据"的既有做法)。nil 必须是 `.unknown` 不能是 `.disabled` ——
    /// 完整案情见下面 `case nil` 那段。
    public static func safariStatus(fromPrefValue value: CFPropertyList?) -> Status {
        guard let value else {
                // **读不到 ≠ 关着**(修)。原来这里 `return .disabled`,理由写的是
                // "Safari 这个开关默认就是关的,读不到值等价于从没开过" —— 这个假设是错的,
                // 而且跟隔壁 Chromium 分支的处置**自相矛盾**:那边读不到明确返回 `.unknown`,
                // 头注还专门写了"那不是坏了,是查不到,文案要如实说,别显示成未开启"。
                //
                // nil 有两种成因,这里分不出来:①真的从没设过;②**读不到** —— `com.apple.Safari`
                // 是 TCC 保护域,别的 App 读它要「完全磁盘访问权限」,这个 App 默认没有,
                // 于是 nil 才是常态。
                //
                // 真实后果(现象是「可以现在就是勾着的啊」):用户 Safari 里那个开关
                // **确实勾着**、自检也实测通过(绿字「现在可以被驱动了」),界面却橙字告警
                // 「这个开关已经被关掉了——重启后就会失效」,并把菜单路径指引整块摆出来让他
                // 再去勾一遍——而它本来就勾着,照做无事发生。误报之外还有连带伤害:
                // `browserJSLikelyWorking` 对 `.disabled` 是**一票否决**,于是这张卡永远收敛
                // 不到"已配好"那一档,角标也一直挂着。
                //
                // 实测(本机 Safari 开关为开):外层
                // `~/Library/Preferences/com.apple.Safari.plist`(105 字节的 stub,只有两个键)
                // 和容器内 `~/Library/Containers/com.apple.Safari/.../com.apple.Safari.plist`
                // **都是 true**;终端身份(有完全磁盘访问权限)`CFPreferencesCopyAppValue` 读到
                // `1`,而没有该权限的 App 读到 nil —— 同一台机器、同一个值,读得到读不到只取决
                // 于调用方的 TCC 身份,跟开关本身死活无关。
                //
                // 改成 `.unknown` 之后这一档交给**实测**(「检测是否已生效」)兜底,那正是
                // 这个仓库对 Chromium 系一直以来的做法:读不到就别猜,去真的执行一段 JavaScript
                // 问事实。代价是"Safari 真的关着"时不再由文件直接判定 —— 但那本来也判不出来
                // (nil 分不出两种成因),而实测会如实失败并给出指引,结论不丢。
                return .unknown
            }
        return (value as? Bool) == true || (value as? NSNumber)?.boolValue == true ? .enabled : .disabled
    }

    /// 读那个 Chromium 浏览器 profile 里的 `Preferences`(JSON)。
    ///
    /// 读不到就返回 nil,`status` 据此报 `.unknown`(不是 `.disabled`)。读不到最常见的原因
    /// 不是文件坏了,而是**别的 App 读 `~/Library/Application Support/<浏览器>/` 需要「完全
    /// 磁盘访问权限」** —— 这个 App 默认没有,所以 Chromium 系的开关状态通常就是"查不到"。
    /// 那不是故障,UI 上如实说即可(见 SettingsView.browserJSSwitchCaption)。
    private static func readChromiumPrefs(bundleID: String) -> [String: Any]? {
        guard let path = chromiumPrefsPaths[bundleID],
              let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return json
    }
}
