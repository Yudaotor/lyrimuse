import CryptoKit
import Foundation
import NaturalLanguage
import LyrimuseCoreBase

/// 匿名遥测的纯逻辑:发什么、什么时候发、崩溃摘要怎么脱敏。发请求在 App 侧 `TelemetryService`。
///
/// 两种事件,都 POST JSON 给作者自建的 Cloudflare Worker(仓库 `telemetry-worker/`):
/// - 心跳:每个本地自然日最多一条,带随机安装 ID、版本与系统、此刻开着哪些功能,以及之前几天记下的活动(放过哪些
///   播放器、主线程卡住几次和前几次卡顿的概况)。
/// - 崩溃:App 和引擎的 .ips 报告各发一条摘要(异常类型、终止原因、故障线程的帧),每天最多 `maxCrashesPerDay` 条。
///
/// 不发歌名、歌手、专辑、本机路径、账号名和凭据:负载里只有枚举值、版本号、计数和开关;崩溃摘要里的路径一律换成
/// `<path>`,源码文件名不带。安装 ID 是本机随机生成的,不跟硬件或账号挂钩。关着时什么都不发,也不记活动。
/// 见 14 章决策 149。
public enum Telemetry {
    public static let endpoint = URL(string: "https://telemetry.yudaotor.me")!
    public static let heartbeatURL = endpoint.appendingPathComponent("v1/heartbeat")
    public static let crashURL = endpoint.appendingPathComponent("v1/crash")
    /// 装机当天小结(`TelemetryFirstDay`)。
    public static let firstDayURL = endpoint.appendingPathComponent("v1/first-day")
    /// 负载格式版本,Worker 按它认字段。
    public static let schemaVersion = 1
    public static let maxCrashesPerDay = 5
    /// 只发这么久以内的崩溃报告;更早的不补。
    public static let crashLookback: TimeInterval = 7 * 86_400
    /// 记住最近发过的多少份崩溃报告,防重发。
    public static let sentCrashMemory = 50
    /// 崩溃摘要最多带几帧。
    public static let maxCrashFrames = 12
    /// 崩溃摘要里各字符串的长度上限,跟 Worker(telemetry-worker/src/index.js 的 crash())截的一致,两处要一起改。
    public static let crashSymbolLimit = 300, crashImageLimit = 80, crashReasonLimit = 300, crashIndicatorLimit = 200
    public static let crashShortFieldLimit = 80

    /// 本地自然日,`yyyy-MM-dd`,一律按公历算:系统日历设成佛历、和历时 `Calendar.current` 的年份不是公历年,Worker 会拒收。
    public static func day(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// 今天还没发过心跳:今天晚于上次发的那天才发。系统日期往回调过(今天早于上次)不发,别写成「不等于」:
    /// Worker 按天整行覆盖,补发会拿半截活动盖掉那天已收的数据(14 章决策 230)。
    public static func heartbeatDue(today: String, lastSentDay: String?) -> Bool {
        guard let lastSentDay else { return true }
        return today > lastSentDay
    }

    public static func newInstallID() -> String { UUID().uuidString.lowercased() }

    /// 崩溃报告的去重键:文件名的 SHA-256 前 16 位。
    public static func reportID(fileName: String) -> String {
        SHA256.hash(data: Data(fileName.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// 把文本里的绝对路径(含 `~/` 开头的)换成 `<path>`。崩溃报告的终止原因、异常说明里常带库和 App 的完整路径,
    /// 路径里有用户名。
    /// 引号里的整段都算路径(路径里可以有空格);没引号的,空格后面那个词里还有 `/` 就接着算(`/Applications/Lyrimuse 2.app/…`)。
    public static func redactPaths(_ text: String) -> String {
        text.replacingOccurrences(of: #"(['"])(~/|/)[^'"\n]*\1"#, with: "$1<path>$1", options: .regularExpression)
            .replacingOccurrences(of: #"(~/|(?<![A-Za-z0-9_.~<])/)[^\s'"()\[\],;]+(?: +[^\s'"()\[\],;/]*/[^\s'"()\[\],;]*)*"#,
                                  with: "<path>", options: .regularExpression)
    }

    /// 崩溃时间只发到哪一天(`yyyy-MM-dd`),不带时分秒和时区。
    public static func crashDay(_ timestamp: String?) -> String? {
        guard let timestamp, timestamp.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil else { return nil }
        return String(timestamp.prefix(10))
    }

    /// 播放器在负载里的写法:内置播放器用目录里的 id,用户信任的第三方播放器 / 浏览器用 bundle id,其余一律 `other`
    /// (没信任过的 App 不发出去)。Safari 的媒体进程、浏览器网页应用的壳先换回宿主再比信任名单(`TrustedPlayers.mediaProxyOwner`),
    /// 宿主没信任的照旧 `other`。Kaset 内嵌网页那份在读快照时已认回 Kaset(`MediaControlClient.reportingPlayerBundleID`)。
    public static func playerTag(forBundleID bundleID: String?, trusted: Set<String> = []) -> String? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        if let builtin = PlaybackPlayer.builtin(forBundleID: bundleID) { return builtin.rawValue }
        if trusted.contains(bundleID), let id = bundleIDTag(bundleID) { return id }
        if let owner = TrustedPlayers.mediaProxyOwner(of: bundleID), trusted.contains(owner), let id = bundleIDTag(owner) { return id }
        return "other"
    }

    /// 能当 bundle id 发出去的写法:字母数字开头,只含字母数字、点和连字符,最长 100。别的(带空格、路径)不发。
    public static func bundleIDTag(_ id: String) -> String? {
        id.range(of: #"^[A-Za-z0-9][A-Za-z0-9.-]{0,99}$"#, options: .regularExpression) == nil ? nil : id
    }

    /// Homebrew cask 装的,Caskroom 里会有 `lyrimuse` 目录(Apple 芯片和 Intel 的 Homebrew 各一个位置)。
    public static let caskroomPaths = ["/opt/homebrew/Caskroom/lyrimuse", "/usr/local/Caskroom/lyrimuse"]

    /// 安装渠道:Homebrew cask 装的记 homebrew,其余(下载 DMG、各下载站)记 direct。
    public static func installMethod(caskroomExists: Bool) -> String { caskroomExists ? "homebrew" : "direct" }

    /// 发出去的「改过默认值的设置项」最多几个。
    public static let maxChangedSettings = 200

    /// 设置项的值写成可比较的字符串:集合、字典的 `String(describing:)` 顺序每次不同,按元素排好再拼;可选值拆开。
    public static func settingFingerprint(_ value: Any) -> String {
        let mirror = Mirror(reflecting: value)
        switch mirror.displayStyle {
        case .optional:
            return mirror.children.first.map { settingFingerprint($0.value) } ?? "nil"
        case .set:
            return "{" + mirror.children.map { settingFingerprint($0.value) }.sorted().joined(separator: ",") + "}"
        case .dictionary:
            let pairs = mirror.children.map { child -> String in
                let kv = Array(Mirror(reflecting: child.value).children)
                guard kv.count == 2 else { return settingFingerprint(child.value) }
                return settingFingerprint(kv[0].value) + ":" + settingFingerprint(kv[1].value)
            }
            return "[" + pairs.sorted().joined(separator: ",") + "]"
        default:
            return String(describing: value)
        }
    }

    /// 跟全默认的那一份比,值不一样的设置项名字(排好序,最多 `maxChangedSettings` 个)。只比两边都有的项,只发名字、不发值。
    public static func changedSettings(current: [String: String], defaults: [String: String]) -> [String] {
        Array(current.filter { name, value in defaults[name].map { $0 != value } ?? false }.keys.sorted()
            .prefix(maxChangedSettings))
    }

    /// 缺的权限在负载里的写法:`automation.apple_music`、`full-disk.qq_music`、`accessibility.kugou_music`。
    public static func permissionTag(_ kind: TelemetryPermissionKind, _ player: PlaybackPlayer) -> String {
        kind.rawValue + "." + player.rawValue
    }
}

/// 播放器要的三种权限。
public enum TelemetryPermissionKind: String, CaseIterable, Sendable {
    case automation, fullDisk = "full-disk", accessibility
}

/// 每日活动里记次数的几个动作。
public enum TelemetryAction: String, CaseIterable, Codable, Sendable {
    /// 歌词窗口开出来(含启动时按上次状态重开)。
    case lyricsWindow = "lyrics_window"
    /// 在歌词搜索里手动采用了一份候选。
    case lyricsPicked = "lyrics_picked"
    /// 手动调了某首歌或某个电台的时间偏移。
    case offsetAdjusted = "offset_adjusted"
    /// 分享歌词卡拷贝或保存成功。
    case shareCard = "share_card"
    /// 歌词管理里手动「写入歌曲文件」写成功(实验室的自动写入不记)。
    case lyricsWriteback = "lyrics_writeback"
    /// 灵动岛被人展开(悬停、点按、快捷键;提醒自己撑开的不记),怎么算一次见 `NotchExpansionTally`。
    case notchExpanded = "notch_expanded"
    /// 上面那些次里,手指点开的几次。
    case notchExpandedTouch = "notch_expanded_touch"
}

/// 一首歌最后拿到的歌词是哪一档(活动里的 `lyrics`),阶梯同 `LyricsKind`。见 14 章决策 171。
public enum TelemetryLyricsResult: String, CaseIterable, Codable, Sendable {
    case word, line, plain, instrumental, none

    public init(_ kind: LyricsKind) {
        switch kind {
        case .wordByWord: self = .word
        case .lineByLine: self = .line
        case .plainText: self = .plain
        case .instrumental: self = .instrumental
        case .none: self = .none
        }
    }
}

/// 没找到歌词的原因:活动的 `lyrics` 里在 `none` 之外另记一笔「none:原因」,`none` 本身照旧是全部没找到的首数。
/// 判不出原因的(引擎判决里还没有 `sources_reached` 的老条目)只记 `none`,所以三种之和可以小于它。
/// 判据在 `EnrichSourcePresence.missReason`;Worker 的 `LYRICS_MISSES` 跟它逐字一致。见 14 章决策 391。
public enum TelemetryLyricsMiss: String, CaseIterable, Codable, Sendable {
    /// 没有任何歌词源正常应答(断网、全在冷却)。
    case noReply = "no_reply"
    /// 有源收录了这首歌,但没有歌词。
    case listed
    /// 源应答了,哪家都没有这首。
    case notFound = "not_found"

    /// `lyrics` 里的键,如 `none:no_reply`。
    public var key: String { "\(TelemetryLyricsResult.none.rawValue):\(rawValue)" }
}

extension TelemetryLyricsResult {
    /// `lyrics` 那张计数表里一共几首歌:只加各档,「none:原因」已经算在 `none` 里。
    public static func songCount(_ lyrics: [String: Int]) -> Int { allCases.reduce(0) { $0 + (lyrics[$1.rawValue] ?? 0) } }
}

/// 一首歌显示的那份歌词来自哪里(活动里 `lyric_sources` 键的前半段)。只在逐字 / 逐行 / 纯文本三档记。见 14 章决策 208。
public enum TelemetryLyricSource {
    /// 内置的联网歌词源(引擎登记表 `networkLyricSourceNames`、设置里「歌词来源」那几格),`lyrics_sources_off` 只报这里面的名字。
    /// Worker 的 `BUILTIN_LYRIC_SOURCES` 跟它逐字一致,selftest telemetry 组核对它跟 `LyricsSource.allCases` 是同一批。
    public static let builtin = [
        "netease", "qq", "kugou", "lrclib", "amll", "lyricfind", "kuwo", "migu", "deezer", "applemusic", "soda", "vibe", "genie",
        "petitlyrics", "zing", "megalobiz", "betterlyrics", "unison",
    ]
    /// 记得下的来源:内置的联网歌词源(`builtin`)、播放器自带 / 本机的几种(引擎各 `…LyricsSource` 常量)、
    /// 听书播放器推来的字幕 `subtitles`,用户自己添加的歌词源(`plugin:<id>`)一律 `plugin`、不带 id,条目没记来源的(手改过、老条目)
    /// `unknown`,其余一律 `other`。
    /// Worker 的 `LYRIC_SOURCES` 跟它逐字一致,selftest telemetry 组核对。
    public static let tags = builtin + [
        "kkbox", "spotify", "amazon", "localfile", "lxmusic", "anylisten", "ytmrs", "streetvoice", "import", "plugin", "subtitles", "unknown", "other",
    ]
    public static let subtitles = "subtitles"
    /// 计得到来源的几档,`lyric_sources` 键的后半段。
    public static let results: [TelemetryLyricsResult] = [.word, .line, .plain]

    /// 条目里的来源字段 → 上报的标识。
    public static func tag(_ source: String?) -> String {
        guard let source, !source.isEmpty else { return "unknown" }
        if LyricPluginSource.isPlugin(source) { return LyricPluginSource.anonymousName }
        return tags.contains(source) ? source : "other"
    }

    /// 正文从哪来:读自本机(播放器落在本机的歌词缓存、本地文件、导入库、听书字幕) / 联网取的,取值跟引擎
    /// `lyricsOriginLocal` / `lyricsOriginNet` 一致。`lyric_sources` 在「源:档」之外另记一笔「源:档:local」或「源:档:net」,
    /// 两者之和不超过不带尾巴的那个键;不知道的(条目在引擎记这一项之前定的、手改过的、纯文本档)两个都不记。见 14 章决策 246。
    public static let local = "local"
    public static let net = "net"
    public static let origins = [local, net]

    /// `lyric_sources` 里的键,如 `netease:line`;纯音乐、没找到不记来源,为 nil。
    public static func key(source: String?, result: TelemetryLyricsResult) -> String? {
        results.contains(result) ? "\(tag(source)):\(result.rawValue)" : nil
    }

    /// 本机 / 联网那一笔的键,如 `kugou:word:local`;不知道从哪来、或这一档不记来源时为 nil。
    public static func originKey(source: String?, result: TelemetryLyricsResult, origin: String?) -> String? {
        guard let origin, origins.contains(origin), let key = key(source: source, result: result) else { return nil }
        return "\(key):\(origin)"
    }
}

/// 多选一设置(枚举 / 分段 / 下拉,取值是固定几种之一)此刻选的是哪一项:心跳功能快照里的 `setting_values`,AppSettings 和
/// FeatureSettingsStore 的属性名 → 取值。
/// 只发这份名单里的设置、名单里的取值;自由文本(字体名、颜色值、路径、模板)、连续数值、开关不在名单里,开关改没改由
/// `settings_changed` 推得出。例外有两处:`menuBarIconShowsArtwork`(设置里「专辑封面」跟各款图标样式是同一格里选的),和灵动岛的
/// 两个宽度、字号,只报落在哪一档(`TelemetryNotchBands`)。
/// 名单先按 `AppSettings`、再按 `FeatureSettingsStore` 的 `telemetrySettingEntries()` 的顺序,取值按各枚举
/// `allCases` 的顺序;Worker 的 `SETTING_CHOICES` 跟它逐字一致,selftest telemetry 组核对名单跟各枚举的 rawValue、跟 Worker、
/// 跟两份设置里的全部枚举类设置。见 14 章决策 245、247。
public enum TelemetrySettingChoices {
    /// 跟随别处的那一档(可选值为 nil、存空串)记成这个。
    public static let inherit = "inherit"
    /// 最多发几个设置,跟 Worker 的 `MAX_SETTING_CHOICES` 一致。
    public static let maxSettings = 90
    public static let values: [(setting: String, values: [String])] = [
        ("lyricsChineseVariant", ["off", "simplified", "traditional"]),
        ("japaneseReadingStyle", ["romaji", "kana"]),
        ("perWordReadingPosition", ["above", "below"]),
        ("obsSongCard", ["off", "always", "songChange"]),
        ("discordStatusDisplay", ["title", "artist", "player"]),
        ("discordListeningName", ["title", "artist", "player"]),
        ("discordBadge", ["lyrimuse", "player", "none"]),
        ("discordLine1", ["title", "artist", "titleArtist", "artistTitle", "album", "lyric", "none"]),
        ("discordLine2", ["title", "artist", "titleArtist", "artistTitle", "album", "lyric", "none"]),
        ("discordLine3", ["title", "artist", "titleArtist", "artistTitle", "album", "lyric", "none"]),
        ("overlayDuetAlignmentOverride", ["automatic", "leading", "center", "trailing"]),
        ("overlayLineOverflow", ["wrap", "scroll"]),
        ("overlayNextLineArrangement", ["below", "alternate"]),
        ("touchBarLyricsColorMode", ["white", "cover", "custom", "rainbow"]),
        ("touchBarSecondaryLine", ["off", "nextLine", "translation", "romanization"]),
        ("touchBarSecondaryFallback", ["nextLine", "mainOnly"]),
        ("touchBarArtworkSide", ["leading", "trailing"]),
        ("touchBarControlsSide", ["leading", "trailing"]),
        ("touchBarLyricsAlignment", ["automatic", "leading", "center", "trailing"]),
        ("menuBarLyricsAlignment", ["automatic", "leading", "center", "trailing"]),
        ("menuBarLyricsWidthMode", ["fixed", "adaptive"]),
        ("menuBarLyricsIconPosition", ["off", "leading", "trailing"]),
        ("menuBarLyricsPlacement", ["statusItem", "screenCenter"]),
        ("menuBarLyricsFontWeight", ["light", "regular", "medium", "semibold", "bold", "heavy"]),
        ("menuBarSecondaryLine", ["off", "nextLine", "translation", "romanization"]),
        ("menuBarSecondaryFallback", ["nextLine", "mainOnly"]),
        ("menuBarIconStyle", ["classic", "note", "noteList", "quarternotes", "waveform", "equalizer", "mic", "metronome", "pianokeys", "tuningfork", "disc", "vinyl", "appIcon"]),
        ("menuBarIconShowsArtwork", ["false", "true"]),
        ("menuBarIconSize", ["small", "standard", "large"]),
        ("menuBarLyricsContent", ["lyrics", "translation", "title", "titleArtist"]),
        ("textStrokeWidth", ["thin", "standard", "thick"]),
        ("notchProgressLineStyle", ["bottom", "ears"]),
        ("overlayPlacementMode", ["free", "topCenter", "bottomCenter"]),
        ("appearanceMode", ["system", "light", "dark"]),
        ("notchCardStyle", ["solidBlack", "frostedGlass", "darkGradient", "coverArt"]),
        ("notchExpandedCardStyle", ["inherit", "solidBlack", "frostedGlass", "darkGradient", "coverArt"]),
        ("lyricsWindowBackgroundMode", ["artwork", "solid", "gradient", "glass"]),
        ("lyricsWindowFontWeight", ["light", "regular", "medium", "semibold", "bold", "heavy"]),
        ("lyricsWindowKaraokeFill", ["text", "artwork", "custom"]),
        ("lyricsWindowLyricsAlignment", ["automatic", "leading", "center", "trailing"]),
        ("lyricsWindowRomanizationFontWeight", ["inherit", "light", "regular", "medium", "semibold", "bold", "heavy"]),
        ("lyricsWindowTranslationFontWeight", ["inherit", "light", "regular", "medium", "semibold", "bold", "heavy"]),
        ("lyricsWindowMiniBackgroundMode", ["artwork", "solid", "gradient", "glass"]),
        ("lyricsWindowMiniGradientDirection", ["vertical", "horizontal"]),
        ("lyricsWindowMiniLineOverflow", ["wrap", "scroll"]),
        ("lyricsWindowMiniLyricsLayout", ["oneLine", "compact", "list"]),
        ("lyricsWindowMiniFontWeight", ["light", "regular", "medium", "semibold", "bold", "heavy"]),
        ("lyricsWindowMiniKaraokeFill", ["text", "artwork", "custom"]),
        ("lyricsWindowTextColorMode", ["auto", "light", "dark", "custom"]),
        ("lyricsWindowMiniTextColorMode", ["auto", "light", "dark", "custom"]),
        ("lyricsWindowGlassIntensity", ["ultraThin", "thin", "regular", "thick", "ultraThick"]),
        ("lyricsWindowMiniGlassIntensity", ["ultraThin", "thin", "regular", "thick", "ultraThick"]),
        ("lyricsWindowGradientDirection", ["vertical", "horizontal"]),
        ("notchEqualizerEar", ["left", "right"]),
        ("notchExpandedLyricListLines", ["3", "5", "7"]),
        ("notchLyricRowArtworkPosition", ["left", "right"]),
        ("notchLyricsAlignment", ["automatic", "leading", "center", "trailing"]),
        ("notchLyricsColor", ["accent", "custom", "rainbow"]),
        ("notchSecondaryLine", ["off", "nextLine", "translation", "romanization"]),
        ("notchSecondaryFallback", ["nextLine", "mainOnly"]),
        ("notchFontWeight", ["light", "regular", "medium", "semibold", "bold", "heavy"]),
        ("notchFontSize", ["11-12", "13", "14-15", "16-17", "18-23", "24-32"]),
        ("notchLeftEar", ["title", "artist", "album", "artwork", "controls", "elapsed", "remaining", "playCount", "player", "lyrics", "currentLine", "nextLine", "none"]),
        ("notchRightEar", ["title", "artist", "album", "artwork", "controls", "elapsed", "remaining", "playCount", "player", "lyrics", "currentLine", "nextLine", "none"]),
        ("notchEarLyricsAlignment", ["inner", "outer"]),
        ("overlayFontWeight", ["light", "regular", "medium", "semibold", "bold", "heavy"]),
        ("notchContentWidth", ["200", "201-251", "252", "253-299", "300-349", "350-479", "360", "480", "481-800"]),
        ("notchExpandedContentWidth", ["200-399", "400-481", "482", "483-581", "582", "583-699", "700-800"]),
        ("overlayGlassIntensity", ["ultraThin", "thin", "regular", "thick", "ultraThick"]),
        ("lyricsSweepGapSecs", ["1", "2", "3", "5", "10"]),
        ("lastfmMatchMode", ["smart", "custom", "raw"]),
        ("lastfmScrobblePoint", ["50", "75", "90", "end"]),
        ("weeklyDigestSource", ["inherit", "lastfm", "listenbrainz"]),
        ("dailyDigestSource", ["inherit", "lastfm", "listenbrainz"]),
        ("monthlyDigestSource", ["inherit", "lastfm", "listenbrainz"]),
        ("yearlyDigestSource", ["inherit", "lastfm", "listenbrainz"]),
        ("lyricsTranslationLanguage", ["auto", "en", "zh", "zh-hant", "ja", "ko", "es", "fr", "de", "pt", "it", "ru", "uk", "ar", "vi", "th", "hi", "id", "nl", "pl", "tr"]),
        ("lyricsTranslationService", ["off", "microsoft", "deepl", "niutrans", "llm"]),
        ("listenBrainzScrobblePoint", ["50", "75", "90", "end"]),
        ("listenBrainzWriteMode", ["smart", "custom", "raw"]),
        ("networkProxy", ["auto", "manual", "off"]),
    ]

    /// 设置当前值 → 上报写法:枚举取 rawValue,可选值为 nil、空串记 `inherit`,整数和开关写成字符串;别的类型(小数、集合、选项集)为 nil。
    public static func choice(_ value: Any) -> String? {
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            guard let wrapped = mirror.children.first?.value else { return inherit }
            return choice(wrapped)
        }
        if let raw = value as? any RawRepresentable, let text = raw.rawValue as? String { return text.isEmpty ? inherit : text }
        switch value {
        case let text as String: return text.isEmpty ? inherit : text
        case let flag as Bool: return flag ? "true" : "false"
        case let number as Int: return String(number)
        default: return nil
        }
    }

    /// 只留名单里的设置、名单里的取值,最多 `maxSettings` 个。
    public static func reported(_ current: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (setting, allowed) in values where out.count < maxSettings {
            if let value = current[setting], allowed.contains(value) { out[setting] = value }
        }
        return out
    }
}

/// 一份设置的(属性名, 当前值)清单,心跳拿它算「改过默认值的设置项」和多选一设置的取值。主线程上只取值,写指纹、认取值
/// 在后台线程上做(`compare`):`Mirror`、`String(describing:)`、`as? any RawRepresentable` 每碰到一种没查过的类型,Swift 运行时
/// 都要把各镜像的协议遵从记录整个扫一遍,两份设置几十种类型,别放在主线程上。值都是设置属性的值拷贝,建好后不再改。
/// 见 14 章决策 298。
public struct TelemetrySettingSnapshot: @unchecked Sendable {
    public let entries: [(String, Any)]

    public init(_ entries: [(String, Any)]) { self.entries = entries }

    /// 属性名 → 可比较的值(`Telemetry.settingFingerprint`),同名的取排前面的。
    public func fingerprints() -> [String: String] {
        Dictionary(entries.map { ($0.0, Telemetry.settingFingerprint($0.1)) }, uniquingKeysWith: { a, _ in a })
    }

    /// 多选一设置此刻的取值,只留 `TelemetrySettingChoices` 名单里的设置和取值,同名的取排前面的。
    public func choices() -> [String: String] {
        var current: [String: String] = [:]
        for (name, value) in entries where current[name] == nil {
            current[name] = (value as? Double).flatMap { TelemetryNotchBands.label(setting: name, value: $0) }
                ?? TelemetrySettingChoices.choice(value)
        }
        return TelemetrySettingChoices.reported(current)
    }

    /// 几份当前设置跟各自全默认的那份比出改过的设置名,另取当前的多选一取值;几份并成一份时同名的取排前面那份的。
    /// 在后台线程上算,调用方只等结果。
    public static func compare(current: [TelemetrySettingSnapshot], defaults: [TelemetrySettingSnapshot]) async
        -> (changed: [String], choices: [String: String])
    {
        await Task.detached(priority: .utility) { () -> (changed: [String], choices: [String: String]) in
            func merged(_ parts: [[String: String]]) -> [String: String] {
                parts.reduce(into: [:]) { out, part in out.merge(part) { first, _ in first } }
            }
            let changed = Telemetry.changedSettings(current: merged(current.map { $0.fingerprints() }),
                                                    defaults: merged(defaults.map { $0.fingerprints() }))
            return (changed: changed, choices: merged(current.map { $0.choices() }))
        }.value
    }
}

/// 一首歌的语言(活动里的 `languages`,ISO 639-1 代码)。按歌词正文判,没有歌词的歌不记。见 14 章决策 171。
public enum TelemetrySongLanguage: String, CaseIterable, Codable, Sendable {
    case zh, yue, ja, ko
    case ru, uk, bg, be, sr, mk, kk, el, th, ar
    case hi, bn, pa, gu, ta, te, kn, ml, si
    case en, es, pt, fr, de, it, nl, sv, pl, tr, vi, he
    case other

    /// 系统认出来的语言只收这几种,别的(和认不准的)记 `other`。别加印尼语:日语罗马字、拼音、韩语罗马字、
    /// 马来语、他加禄语都会被系统高把握地认成印尼语。
    public static let recognized: [NLLanguage: TelemetrySongLanguage] = [
        .english: .en, .spanish: .es, .portuguese: .pt, .french: .fr, .german: .de, .italian: .it, .dutch: .nl,
        .swedish: .sv, .polish: .pl, .turkish: .tr, .vietnamese: .vi, .hebrew: .he,
    ]
    /// 系统认语言的把握低于这个就记 `other`:系统不认识的语言会被硬套成相近的一种,把握多在 0.6 上下。
    static let minimumConfidence = 0.8

    /// `script` 是整首歌的文字种类(`Romanizer.songScript(of:)`,粤语已按引擎真值盖过)。这些文字种类本身就定了语言;
    /// 只有拉丁、希伯来这类 `.other` 再拿正文让系统认。阿拉伯字母只记文字种类(`ar`):系统把波斯语也认成阿拉伯语。
    public init(script: LyricScript, text: String) {
        switch script {
        case .chinese: self = .zh
        case .cantonese: self = .yue
        case .japanese: self = .ja
        case .korean: self = .ko
        case .russian: self = .ru
        case .ukrainian: self = .uk
        case .bulgarian: self = .bg
        case .belarusian: self = .be
        case .serbian: self = .sr
        case .macedonian: self = .mk
        case .kazakh: self = .kk
        case .greek: self = .el
        case .thai: self = .th
        case .arabic: self = .ar
        case .hindi: self = .hi
        case .bengali: self = .bn
        case .punjabi: self = .pa
        case .gujarati: self = .gu
        case .tamil: self = .ta
        case .telugu: self = .te
        case .kannada: self = .kn
        case .malayalam: self = .ml
        case .sinhala: self = .si
        case .unsupportedCyrillic: self = .other
        case .other: self = Self.recognize(text)
        }
    }

    static func recognize(_ text: String) -> TelemetrySongLanguage {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              confidence >= minimumConfidence else { return .other }
        return recognized[language] ?? .other
    }
}

/// 这台机器上的 Lyrimuse 是新装的还是从旧版本升级上来的(心跳的 `origin`),统计页按它把「新增安装」拆成新下载和老用户。
/// 见 14 章决策 165。
public enum TelemetryInstallOrigin: String, Codable, Sendable {
    case new, existing

    /// 启动时判一次,必须在 `WhatsNewCenter.start()` 改写上次启动的版本和基准版本之前。
    /// - 本机还没有安装 ID:上次启动记过版本或走完过引导就是升级上来的,否则是新装的。
    /// - 已经有安装 ID(那时还不记这一项):按更新提示存着的基准版本倒推。基准是 `WhatsNew.legacyBaseline` = 第一次跑到
    ///   基准判断那一版时已经走完过引导;基准等于上次启动的版本 = 从那一版装起、之后没升级过。都不是(中间升级过)判不出,返回 nil。
    public static func infer(hasInstallID: Bool, lastLaunched: String?, hasCompletedOnboarding: Bool,
                             storedBaseline: String?) -> TelemetryInstallOrigin? {
        guard hasInstallID else { return lastLaunched != nil || hasCompletedOnboarding ? .existing : .new }
        guard let storedBaseline else { return nil }
        if storedBaseline == WhatsNew.legacyBaseline { return .existing }
        if storedBaseline == lastLaunched { return .new }
        return nil
    }
}

/// 版本与系统。
public struct TelemetryEnvironment: Codable, Equatable, Sendable {
    public var appVersion: String
    public var build: String
    public var osVersion: String
    public var arch: String
    /// 界面实际用的语言包(`UILanguage.packs` 之一)。
    public var uiLanguage: String
    /// 系统首选语言的第一项(只要语言和文字,不要地区)。
    public var systemLanguage: String
    /// 系统设置里的地区(两字母大写);取不到或不是两字母国家/地区码时不发。见 14 章决策 174。
    public var systemRegion: String?

    public init(appVersion: String, build: String, osVersion: String, arch: String,
                uiLanguage: String, systemLanguage: String, systemRegion: String? = nil) {
        self.appVersion = appVersion
        self.build = build
        self.osVersion = osVersion
        self.arch = arch
        self.uiLanguage = uiLanguage
        self.systemLanguage = systemLanguage
        self.systemRegion = systemRegion
    }

    enum CodingKeys: String, CodingKey {
        case appVersion = "app_version", build, osVersion = "os_version", arch
        case uiLanguage = "ui_language", systemLanguage = "system_language", systemRegion = "system_region"
    }

    /// `cn` → `CN`;`001`、`419` 这类数字区域码和空值返回 nil。
    public static func regionCode(_ identifier: String?) -> String? {
        guard let code = identifier?.uppercased(), code.count == 2,
              code.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) }) else { return nil }
        return code
    }

    /// `zh-Hans-CN` → `zh-Hans`,`en-US` → `en`:地区不发。
    public static func languageOnly(_ tag: String) -> String {
        let parts = tag.split(separator: "-").map(String.init)
        guard let first = parts.first else { return "" }
        if parts.count > 1, parts[1].count == 4 { return first + "-" + parts[1] }
        return first
    }

    public static func osVersionString(_ v: OperatingSystemVersion) -> String {
        v.patchVersion == 0 ? "\(v.majorVersion).\(v.minorVersion)" : "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    public static var currentArch: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }
}

/// 此刻开着哪些功能。只有枚举值、计数和开关。
public struct TelemetryFeatures: Codable, Equatable, Sendable {
    /// 开着的展示面与输出:overlay / notch / menubar / touchbar / lyrics-window(此刻歌词窗口开着)/ web-lyrics / obs / discord /
    /// notifications。
    public var surfaces: [String]
    /// 设置里勾着的播放器(`PlaybackPlayer` 的 rawValue,含 auto)。
    public var playersSelected: [String]
    public var lyricsSourceMode: String
    /// 关掉的内置歌词源(`TelemetryLyricSource.builtin` 里的名字,按它的顺序),一个没关是空数组。
    public var lyricsSourcesOff: [String]
    public var translation: Bool
    public var romanization: Bool
    public var machineTranslation: Bool
    /// 连上了的账号与服务:lastfm / listenbrainz / apple-music / relay / push。只说连没连,不带账号名。
    public var accounts: [String]
    /// 用户信任的第三方播放器与浏览器(bundle id,`Telemetry.bundleIDTag` 过滤、排序后取前 `maxTrustedPlayers` 个),不带名字。
    public var trustedPlayers: [String]
    public static let maxTrustedPlayers = 40
    /// 网页版配了浏览器的平台(`BrowserPositionProbe.supportedPlatforms` 的 id)。
    public var webPlatforms: [String]
    public var showInDock: Bool
    public var launchAtLogin: Bool
    public var betaUpdates: Bool
    /// homebrew / direct(`Telemetry.installMethod`)。
    public var installMethod: String?
    /// 改过默认值的设置项(`AppSettings` 的属性名,`Telemetry.changedSettings`),只有名字。
    public var settingsChanged: [String]
    /// 勾选的播放器里缺的权限(`Telemetry.permissionTag`),只算本机装了的。
    public var permissionsMissing: [String]
    /// 歌词文件夹里逐字歌词存成的格式(`LyricsWordFormat` 的 rawValue),保持设置里的顺序:第一个是主格式。
    /// 认不得的、重复的去掉。
    public var lyricsWordFormats: [String]
    /// 多选一设置此刻的取值(`TelemetrySettingChoices.reported`,属性名 → 取值)。nil 时不发这个键。
    public var settingValues: [String: String]?
    /// 软件更新的现状(`TelemetryUpdateStatus`)。nil 时不发这个键。
    public var update: TelemetryUpdateStatus?

    public init(surfaces: [String], playersSelected: [String], lyricsSourceMode: String, lyricsSourcesOff: [String],
                translation: Bool, romanization: Bool, machineTranslation: Bool, accounts: [String],
                trustedPlayers: [String], webPlatforms: [String],
                showInDock: Bool, launchAtLogin: Bool, betaUpdates: Bool,
                installMethod: String? = nil,
                settingsChanged: [String] = [], permissionsMissing: [String] = [], lyricsWordFormats: [String] = [],
                settingValues: [String: String]? = nil, update: TelemetryUpdateStatus? = nil) {
        self.surfaces = surfaces.sorted()
        self.playersSelected = playersSelected.sorted()
        self.lyricsSourceMode = lyricsSourceMode
        self.lyricsSourcesOff = TelemetryLyricSource.builtin.filter(lyricsSourcesOff.contains)
        self.translation = translation
        self.romanization = romanization
        self.machineTranslation = machineTranslation
        self.accounts = accounts.sorted()
        self.trustedPlayers = Array(Set(trustedPlayers.compactMap(Telemetry.bundleIDTag)).sorted().prefix(Self.maxTrustedPlayers))
        self.webPlatforms = webPlatforms.sorted()
        self.showInDock = showInDock
        self.launchAtLogin = launchAtLogin
        self.betaUpdates = betaUpdates
        self.installMethod = installMethod
        self.settingsChanged = Array(settingsChanged.sorted().prefix(Telemetry.maxChangedSettings))
        self.permissionsMissing = permissionsMissing.sorted()
        var formats: [String] = []
        for name in lyricsWordFormats where LyricsWordFormat(rawValue: name) != nil && !formats.contains(name) { formats.append(name) }
        self.lyricsWordFormats = formats
        self.settingValues = settingValues.map(TelemetrySettingChoices.reported)
        self.update = update
    }

    enum CodingKeys: String, CodingKey {
        case surfaces, playersSelected = "players_selected", lyricsSourceMode = "lyrics_source_mode"
        case lyricsSourcesOff = "lyrics_sources_off", translation, romanization
        case machineTranslation = "machine_translation", accounts, trustedPlayers = "trusted_players"
        case webPlatforms = "web_platforms", showInDock = "show_in_dock"
        case launchAtLogin = "launch_at_login", betaUpdates = "beta_updates"
        case installMethod = "install_method"
        case settingsChanged = "settings_changed", permissionsMissing = "permissions_missing"
        case lyricsWordFormats = "lyrics_word_formats", settingValues = "setting_values", update
    }
}

/// 某一天记下的活动。
public struct TelemetryActivityDay: Codable, Equatable, Sendable {
    public var day: String
    /// 这一天放过歌的播放器(`Telemetry.playerTag`:内置的 id、信任的 bundle id,其余 `other`)。
    public var playersPlayed: [String]
    /// 主线程卡住到报「unresponsive」的次数(`MainThreadWatchdog`)。
    public var hangs: Int
    /// `hangs` 里停顿期间主线程被系统压着(锁屏、优先级落到后台档)的次数。
    public var throttledHangs: Int
    /// 其中几次的概况:没被压着的前 `TelemetryActivity.maxHangDetailsPerDay` 次,加被压着的前
    /// `TelemetryActivity.maxThrottledHangDetailsPerDay` 次。
    public var hangDetails: [TelemetryHang]
    /// 几个动作各做了几次(`TelemetryAction` 的 rawValue → 次数),没做过的不写。
    public var actions: [String: Int]
    /// 这一天放过的歌各拿到哪一档歌词(`TelemetryLyricsResult` 的 rawValue → 首数),同一首一天只算一次,各档之和就是放了几首;
    /// 没找到的另按原因记一笔(`TelemetryLyricsMiss.key`),加总时别把它算进去(`TelemetryLyricsResult.songCount`)。
    public var lyrics: [String: Int]
    /// 这一天放过的有歌词的歌各是什么语言(`TelemetrySongLanguage` 的 rawValue → 首数)。
    public var languages: [String: Int]
    /// 这一天逐字 / 逐行 / 纯文本的歌,显示的那份各来自哪个源(`TelemetryLyricSource.key`,如 `netease:line` → 首数),
    /// 各键之和等于 `lyrics` 里这三档之和。
    public var lyricSources: [String: Int]
    /// 窗口布局轮数超限被 AppKit 接住的次数,按窗口 + pass 分,最多 `TelemetryActivity.maxLayoutLimitsPerDay` 种。
    public var layoutLimits: [TelemetryLayoutLimit]
    /// App 与引擎当天的内存峰值、每小时 CPU 秒数的分档(`TelemetryPerformanceTally.report`);一次都没读到为 nil,编码时不带这个键。
    public var performance: TelemetryPerformanceDay?
    /// 各播放器上歌词时间轴偏移的分档(播放器标签 → `TelemetryLyricsOffset.keys` 里的键 → 首数),没有一首带时间轴歌词的播放器不出现。
    public var lyricsOffsets: [String: [String: Int]]
    /// 歌词写回的效果计数(`auto` / `manual` → `TelemetryLyricsWriteback.keys` 里的键 → 次数),这一天没有的那一种不出现。
    public var writeback: [String: [String: Int]]

    public init(day: String, playersPlayed: [String] = [], hangs: Int = 0, throttledHangs: Int = 0, hangDetails: [TelemetryHang] = [],
                actions: [String: Int] = [:], lyrics: [String: Int] = [:], languages: [String: Int] = [:],
                lyricSources: [String: Int] = [:], layoutLimits: [TelemetryLayoutLimit] = [], performance: TelemetryPerformanceDay? = nil,
                lyricsOffsets: [String: [String: Int]] = [:], writeback: [String: [String: Int]] = [:]) {
        self.day = day
        self.playersPlayed = playersPlayed
        self.hangs = hangs
        self.throttledHangs = throttledHangs
        self.hangDetails = hangDetails
        self.actions = actions
        self.lyrics = lyrics
        self.languages = languages
        self.lyricSources = lyricSources
        self.layoutLimits = layoutLimits
        self.performance = performance
        self.lyricsOffsets = lyricsOffsets
        self.writeback = writeback
    }

    /// 旧版本存下的活动没有 `actions`、`lyrics`、`languages`、`lyric_sources`、`hang_details`、`layout_limits`、`throttled_hangs`、
    /// `performance`、`lyrics_offsets`、`writeback`。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        day = try c.decode(String.self, forKey: .day)
        playersPlayed = try c.decodeIfPresent([String].self, forKey: .playersPlayed) ?? []
        hangs = try c.decodeIfPresent(Int.self, forKey: .hangs) ?? 0
        throttledHangs = try c.decodeIfPresent(Int.self, forKey: .throttledHangs) ?? 0
        hangDetails = try c.decodeIfPresent([TelemetryHang].self, forKey: .hangDetails) ?? []
        actions = try c.decodeIfPresent([String: Int].self, forKey: .actions) ?? [:]
        lyrics = try c.decodeIfPresent([String: Int].self, forKey: .lyrics) ?? [:]
        languages = try c.decodeIfPresent([String: Int].self, forKey: .languages) ?? [:]
        lyricSources = try c.decodeIfPresent([String: Int].self, forKey: .lyricSources) ?? [:]
        layoutLimits = try c.decodeIfPresent([TelemetryLayoutLimit].self, forKey: .layoutLimits) ?? []
        performance = try c.decodeIfPresent(TelemetryPerformanceDay.self, forKey: .performance)
        lyricsOffsets = try c.decodeIfPresent([String: [String: Int]].self, forKey: .lyricsOffsets) ?? [:]
        writeback = try c.decodeIfPresent([String: [String: Int]].self, forKey: .writeback) ?? [:]
    }

    enum CodingKeys: String, CodingKey {
        case day, playersPlayed = "players_played", hangs, throttledHangs = "throttled_hangs", hangDetails = "hang_details", actions, lyrics, languages
        case lyricSources = "lyric_sources", layoutLimits = "layout_limits", performance, lyricsOffsets = "lyrics_offsets", writeback
    }
}

/// 一种窗口布局轮数超限(`DisplayCycleLimit`)在这一天被接住了几次。不带任何内容,只有窗口是哪一扇。
public struct TelemetryLayoutLimit: Codable, Equatable, Sendable {
    /// `TelemetryHang.windowTags` 里的一个(认得出的场景窗口 / 菜单栏面板);认不出为 nil。
    public var window: String?
    /// 窗口类名(`DisplayCycleLimit.Event.windowClass`)。
    public var windowClass: String
    /// `DisplayCycleLimit.passes` 里的一个。
    public var pass: String
    public var count: Int

    public init(window: String?, windowClass: String, pass: String, count: Int) {
        self.window = window
        self.windowClass = windowClass
        self.pass = pass
        self.count = count
    }

    enum CodingKeys: String, CodingKey {
        case window, windowClass = "class", pass, count
    }
}

public struct TelemetryHeartbeat: Codable, Equatable, Sendable {
    public var v = Telemetry.schemaVersion
    public var installID: String
    public var day: String
    public var env: TelemetryEnvironment
    public var features: TelemetryFeatures
    /// 今天之前、还没发出去的那几天(最多 `TelemetryActivity.maxStoredDays` 天)。
    public var activity: [TelemetryActivityDay]
    /// 判不出时不发这个键。
    public var origin: TelemetryInstallOrigin?
    /// 机型标识(`hw.model`,`TelemetryNotch.hardwareModel` 过滤);取不到不发。只在心跳里,崩溃不带。
    public var hwModel: String?
    /// 内建屏有刘海时的几何与附近的系统窗口;没有时不发。
    public var notch: TelemetryNotch?

    public init(installID: String, day: String, env: TelemetryEnvironment, features: TelemetryFeatures,
                activity: [TelemetryActivityDay], origin: TelemetryInstallOrigin? = nil, hwModel: String? = nil,
                notch: TelemetryNotch? = nil) {
        self.installID = installID
        self.day = day
        self.env = env
        self.features = features
        self.activity = activity
        self.origin = origin
        self.hwModel = hwModel
        self.notch = notch
    }

    enum CodingKeys: String, CodingKey {
        case v, installID = "install_id", day, env, features, activity, origin, hwModel = "hw_model", notch
    }
}

public struct TelemetryCrash: Codable, Equatable, Sendable {
    public struct Frame: Codable, Equatable, Sendable {
        public var image: String?
        public var symbol: String?
        public var offset: Int?

        public init(image: String?, symbol: String?, offset: Int?) {
            self.image = image
            self.symbol = symbol
            self.offset = offset
        }
    }

    public var v = Telemetry.schemaVersion
    public var installID: String
    /// 报告文件名的 SHA-256 前 16 位:Worker 按它去重,文件名本身不发。
    public var reportID: String
    /// app / engine。
    public var process: String
    /// 报告自己记的版本(崩溃时跑的那一版,不一定是现在这一版)。
    public var appVersion: String?
    public var osVersion: String?
    public var occurredAt: String?
    public var exceptionType: String?
    public var exceptionSignal: String?
    public var terminationNamespace: String?
    public var terminationIndicator: String?
    public var terminationReasons: [String]
    /// 故障线程的帧,截到 `Telemetry.maxCrashFrames`;补自家帧的规则同 `exceptionFrames`。
    public var frames: [Frame]
    /// 抛出未捕获异常时的调用栈(`CrashReportSummary.exceptionFrames`),同样截到 `Telemetry.maxCrashFrames`;没有就是空。
    /// 前 `maxCrashFrames` 帧里一个自家帧都没有、后面有时,末尾几帧换成后面最近的那几个自家帧(看得出是谁的代码引起的),
    /// 栈底入口那一串不算;接收端按自家帧归并。
    public var exceptionFrames: [Frame]
    /// 崩溃进程主程序的 UUID(`CrashReportSummary.mainImageUUID`),报告里没有就不发这个键。
    public var binaryUUID: String?
    /// 调试深链 `debug/crash` 故意造的为 true,真崩溃不发这个键。
    public var simulated: Bool?
    /// 崩溃时开着的窗口种类(`CrashOpenWindows.kinds` 里的取值,一扇没开是空数组);没有对得上的记录不发这个键。
    public var openWindows: [String]?
    /// 崩溃时设置窗口停在哪一页(`TelemetryHang.settingsPages` 里的取值);设置窗口关着、没有记录不发这个键。
    public var settingsPage: String?
    public var env: TelemetryEnvironment

    enum CodingKeys: String, CodingKey {
        case v, installID = "install_id", reportID = "report_id", process, appVersion = "app_version"
        case osVersion = "os_version", occurredAt = "occurred_at", exceptionType = "exception_type"
        case exceptionSignal = "exception_signal", terminationNamespace = "termination_namespace"
        case terminationIndicator = "termination_indicator", terminationReasons = "termination_reasons"
        case frames, exceptionFrames = "exception_frames", binaryUUID = "binary_uuid", simulated
        case openWindows = "open_windows", settingsPage = "settings_page", env
    }

    /// 由崩溃报告摘要组出要发的那份:路径换成 `<path>`,源码文件与行号不带,帧数截到 `Telemetry.maxCrashFrames`。
    public init(summary: CrashReportSummary, reportID: String, executableName: String, installID: String,
                env: TelemetryEnvironment) {
        func redact(_ text: String?, _ limit: Int = Telemetry.crashShortFieldLimit) -> String? {
            text.map { String(Telemetry.redactPaths($0).prefix(limit)) }
        }
        self.installID = installID
        self.reportID = reportID
        process = summary.processName?.lowercased() == executableName.lowercased() ? "app" : "engine"
        appVersion = summary.version
        osVersion = redact(summary.osVersion)
        occurredAt = Telemetry.crashDay(summary.timestamp)
        exceptionType = redact(summary.exceptionType)
        exceptionSignal = redact(summary.exceptionSignal)
        terminationNamespace = redact(summary.terminationNamespace)
        terminationIndicator = redact(summary.terminationIndicator, Telemetry.crashIndicatorLimit)
        terminationReasons = summary.terminationReasons.prefix(3).map {
            String(Telemetry.redactPaths($0).prefix(Telemetry.crashReasonLimit))
        }
        func payload(_ list: [CrashReportSummary.Frame]) -> [Frame] {
            list.prefix(Telemetry.maxCrashFrames).map {
                Frame(image: redact($0.imageName, Telemetry.crashImageLimit), symbol: redact($0.symbol, Telemetry.crashSymbolLimit),
                      offset: $0.imageOffset)
            }
        }
        let isOwn = { (frame: CrashReportSummary.Frame) in frame.imageName == summary.processName }
        func withLaterOwn(_ stack: [CrashReportSummary.Frame], later: [CrashReportSummary.Frame], entryStart: Int?) -> [Frame] {
            let head = stack.prefix(Telemetry.maxCrashFrames)
            let cut = entryStart ?? stack.count
            let between = stack.indices.dropFirst(Telemetry.maxCrashFrames).filter { $0 < cut && isOwn(stack[$0]) }.map { stack[$0] }
            let laterOwn = (between + later).prefix(CrashReportSummary.maxLaterOwnFrames)
            return head.contains(where: isOwn) || laterOwn.isEmpty
                ? payload(stack)
                : payload(Array(head.prefix(Telemetry.maxCrashFrames - laterOwn.count)) + laterOwn)
        }
        frames = withLaterOwn(summary.frames, later: summary.laterOwnFrames, entryStart: summary.entryFrameStart)
        exceptionFrames = withLaterOwn(summary.exceptionFrames, later: summary.exceptionLaterOwnFrames,
                                       entryStart: summary.exceptionEntryFrameStart)
        binaryUUID = summary.mainImageUUID
        simulated = summary.simulated ? true : nil
        openWindows = summary.openWindows
        settingsPage = summary.settingsPage
        self.env = env
    }
}
