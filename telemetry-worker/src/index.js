// Lyrimuse 匿名遥测的接收端(Cloudflare Worker + D1)。
//
// POST /v1/heartbeat  每台机器每天一条:安装 ID、版本与系统、开着哪些功能、之前几天的活动(含前几次卡顿的概况)
// POST /v1/crash      每份崩溃报告一条摘要(App 侧已把路径换成 <path>)
// GET  /v1/stats      汇总,要 Authorization: Bearer <ADMIN_TOKEN>
// GET  /v1/stats/bundle  一次给出几个窗口的汇总(含与不含自己的机器各一份),同样要令牌
// GET  /              统计页(输入令牌后读 /v1/stats)
//
// 只认白名单字段,其余丢掉;字符串截长度、列表截条数。不存 IP,只存 Cloudflare 按 IP 给的国家/地区码。
// 字段与 App 侧 Core Telemetry.swift 的 CodingKeys 一一对应,selftest telemetry 组核对。

import { quotaIPKey } from "./ip.js";
import { countSettingValues, packSettingValues } from "./setting-base.js";
import { compareVersions } from "./versions.js";

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const DAY_RE = /^\d{4}-\d{2}-\d{2}$/;
// 枚举值:PlaybackPlayer 的 rawValue(apple_music)、网页平台 id(youtubeMusic)、arch(x86_64) 都要过。
// selftest telemetry 组拿 App 侧真实取值逐个对这两个正则。
const TAG_RE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/;
const HEX16_RE = /^[0-9a-f]{16}$/;
// 崩溃进程主程序的 Mach-O UUID(App 侧 CrashReportSummary.mainImageUUID,大写带连字符,同 dwarfdump --uuid);
// 卡顿概况带的是记卡顿那个进程自己的(TelemetryHang.binaryUUID),同一格式。
const MACHO_UUID_RE = /^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$/;
// bundle id 与 players_played 里的播放器(内置的 rawValue 带下划线)。
const ID_RE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$/;
const MAX_BODY = 64 * 1024;
// 每日活动里记次数的动作,跟 App 侧 Core TelemetryAction 的 rawValue 一致。
const ACTIONS = ["lyrics_window", "lyrics_picked", "offset_adjusted", "share_card", "lyrics_writeback", "notch_expanded", "notch_expanded_touch"];
// 每日活动里放过的歌各拿到哪档歌词、是什么语言,跟 Core TelemetryLyricsResult、TelemetrySongLanguage 的 rawValue 一致。
const LYRICS_RESULTS = ["word", "line", "plain", "instrumental", "none"];
// lyrics 里没找到的另按原因记的一笔,跟 Core TelemetryLyricsMiss 的键逐字一致:没有任何源应答 / 有源收录但没有歌词 / 源应答了但没有这首。
// none 仍是全部没找到的首数;判不出原因的只有 none,旧版 App 不发这三个键。见 14 章决策 391。
const LYRICS_MISSES = ["none:no_reply", "none:listed", "none:not_found"];
// 歌词文件夹里逐字歌词存成的格式,跟 Core LyricsWordFormat 的 rawValue 一致;心跳里第一个是主格式。
const LYRICS_WORD_FORMATS = ["yrc", "ttml", "qrc", "krc", "enhanced-lrc"];
// 每日活动里逐字 / 逐行 / 纯文本的歌显示的那份各来自哪个源,键是「源:档」(如 netease:line)。源名单跟 Core TelemetryLyricSource.tags
// 逐字一致(引擎的歌词源、本机来源、用户添加的歌词源 plugin、字幕,加 unknown / other),档跟 TelemetryLyricSource.results 一致,selftest telemetry 组核对。
// 见 14 章决策 208。
const LYRIC_SOURCES = ["netease", "qq", "kugou", "lrclib", "amll", "lyricfind", "kuwo", "migu", "deezer", "applemusic", "soda", "vibe", "genie", "petitlyrics", "zing", "megalobiz", "betterlyrics", "unison", "kkbox", "spotify", "amazon", "localfile", "lxmusic", "anylisten", "ytmrs", "streetvoice", "import", "plugin", "subtitles", "unknown", "other"];
// 内置的联网歌词源,lyrics_sources_off(关掉了哪几个)只收这里面的名字,跟 Core TelemetryLyricSource.builtin 逐字一致。
const BUILTIN_LYRIC_SOURCES = ["netease", "qq", "kugou", "lrclib", "amll", "lyricfind", "kuwo", "migu", "deezer", "applemusic", "soda", "vibe", "genie", "petitlyrics", "zing", "megalobiz", "betterlyrics", "unison"];
const LYRIC_SOURCE_RESULTS = ["word", "line", "plain"];
// 「源:档」之外另收「源:档:local|net」:显示那份的正文读自本机 / 联网取的那部分首数,跟 Core TelemetryLyricSource.origins 一致。
// 不带尾巴的键仍是全部首数,旧版 App 只发两段键。见 14 章决策 246。
const LYRIC_SOURCE_ORIGINS = ["local", "net"];
const MAX_LYRIC_SOURCE_KEYS = 120;
// 每日活动里按播放器记的歌词时间轴偏移(lyrics_offsets,播放器 → 键 → 首数):键是 songs 或「类:方向:幅度」。名单跟 Core TelemetryLyricsOffset
// 逐字一致(含顺序),selftest telemetry 组核对。见 14 章决策 311。
const OFFSET_KINDS = ["manual", "auto", "radio", "player_base", "global_base"];
const OFFSET_DIRECTIONS = ["earlier", "later"];
const OFFSET_MAGNITUDES = ["lt0.3", "0.3-1", "1-3", "gt3"];
const OFFSET_KEYS = ["songs", ...OFFSET_KINDS.flatMap((k) => OFFSET_DIRECTIONS.flatMap((d) => OFFSET_MAGNITUDES.map((m) => k + ":" + d + ":" + m)))];
const MAX_OFFSET_PLAYERS = 6;
// 每日活动里歌词写回的效果计数(writeback,方式 → 键 → 次数):auto 是实验室「自动写入歌曲文件」(引擎记),manual 是歌词管理里手动写入。
// 键是结论(WRITEBACK_OUTCOMES),或「skipped / failed:原因」。名单跟 Core TelemetryLyricsWriteback 逐字一致(含顺序),
// selftest telemetry 组核对;原因前 18 个是引擎 lyricswriteback.go 的错误码。见 14 章决策 319。
const WRITEBACK_MODES = ["auto", "manual"];
const WRITEBACK_OUTCOMES = ["written", "overwritten", "plain_text"];
const WRITEBACK_REASON_OUTCOMES = ["skipped", "failed"];
const WRITEBACK_REASONS = ["unsupported_format", "unsupported_tag", "not_found", "not_regular", "hard_linked", "not_writable", "read_only_volume", "cloud_location", "network_location", "file_has_lyrics", "no_lyrics", "no_file", "file_changed", "audio_mismatch", "readback_mismatch", "tags_not_preserved", "backup_failed", "io", "foreign", "up_to_date", "unknown"];
// 这两种原因另按文件后缀分一层,键「结论:原因:后缀」,如 skipped:unsupported_format:m4p:原来的键照报,各后缀之和等于它;旧版 App
// 不报这一层。后缀是固定名单,名单外的 App 记 other、没有后缀的记 none。见 14 章决策 403。
const WRITEBACK_FORMAT_REASONS = ["unsupported_format", "unsupported_tag"];
const WRITEBACK_FORMATS = ["mp3", "flac", "m4a", "ogg", "oga", "opus", "wav", "wave", "aif", "aiff", "aifc", "m4p", "movpkg", "mp4", "m4b", "m4r", "m4v", "mov", "qt", "3gp", "3g2", "f4a", "f4b", "f4v", "aac", "alac", "caf", "mp1", "mp2", "ac3", "eac3", "ec3", "dts", "amr", "wma", "asf", "ra", "rm", "spx", "ape", "wv", "tta", "tak", "mpc", "ofr", "shn", "dsf", "dff", "au", "snd", "w64", "sd2", "pcm", "aa", "aax", "mka", "mkv", "webm", "ogv", "ogm", "avi", "wmv", "flv", "ts", "m2ts", "mts", "mpg", "mpeg", "m2v", "vob", "rmvb", "divx", "mxf", "dv", "cue", "iso", "m3u", "m3u8", "mid", "midi", "mod", "xm", "s3m", "it", "mo3", "mtm", "umx", "vgm", "vgz", "nsf", "nsfe", "spc", "sap", "gbs", "gym", "hes", "kss", "ay", "other", "none"];
const WRITEBACK_FORMAT_KEYS = new Set(WRITEBACK_REASON_OUTCOMES.flatMap((o) => WRITEBACK_FORMAT_REASONS.flatMap((r) =>
  WRITEBACK_FORMATS.map((f) => o + ":" + r + ":" + f))));
const WRITEBACK_KEYS = [...WRITEBACK_OUTCOMES, ...WRITEBACK_REASON_OUTCOMES.flatMap((o) => WRITEBACK_REASONS.map((r) => o + ":" + r))];
// 多选一设置此刻的取值(心跳功能快照的 setting_values,属性名 → 取值):只收名单里的设置、名单里的取值。名单跟 Core
// TelemetrySettingChoices.values 逐字一致(同样的顺序:先 App 的设置,再引擎读的功能设置),selftest telemetry 组核对。
// 见 14 章决策 245、247。这里加设置、App 改默认值时,setting-base.js 的底表也要加一号。
const SETTING_CHOICES = {
  lyricsChineseVariant: ["off", "simplified", "traditional"],
  japaneseReadingStyle: ["romaji", "kana"],
  perWordReadingPosition: ["above", "below"],
  obsSongCard: ["off", "always", "songChange"],
  discordStatusDisplay: ["title", "artist", "player"],
  discordListeningName: ["title", "artist", "player"],
  discordBadge: ["lyrimuse", "player", "none"],
  discordLine1: ["title", "artist", "titleArtist", "artistTitle", "album", "lyric", "none"],
  discordLine2: ["title", "artist", "titleArtist", "artistTitle", "album", "lyric", "none"],
  discordLine3: ["title", "artist", "titleArtist", "artistTitle", "album", "lyric", "none"],
  overlayDuetAlignmentOverride: ["automatic", "leading", "center", "trailing"],
  overlayLineOverflow: ["wrap", "scroll"],
  overlayNextLineArrangement: ["below", "alternate"],
  touchBarLyricsColorMode: ["white", "cover", "custom", "rainbow"],
  touchBarSecondaryLine: ["off", "nextLine", "translation", "romanization"],
  touchBarSecondaryFallback: ["nextLine", "mainOnly"],
  touchBarArtworkSide: ["leading", "trailing"],
  touchBarControlsSide: ["leading", "trailing"],
  touchBarLyricsAlignment: ["automatic", "leading", "center", "trailing"],
  menuBarLyricsAlignment: ["automatic", "leading", "center", "trailing"],
  menuBarLyricsWidthMode: ["fixed", "adaptive"],
  menuBarLyricsIconPosition: ["off", "leading", "trailing"],
  menuBarLyricsPlacement: ["statusItem", "screenCenter"],
  menuBarLyricsFontWeight: ["light", "regular", "medium", "semibold", "bold", "heavy"],
  menuBarSecondaryLine: ["off", "nextLine", "translation", "romanization"],
  menuBarSecondaryFallback: ["nextLine", "mainOnly"],
  menuBarIconStyle: ["classic", "note", "noteList", "quarternotes", "waveform", "equalizer", "mic", "metronome", "pianokeys", "tuningfork", "disc", "vinyl", "appIcon"],
  menuBarIconShowsArtwork: ["false", "true"],
  menuBarIconSize: ["small", "standard", "large"],
  menuBarLyricsContent: ["lyrics", "translation", "title", "titleArtist"],
  textStrokeWidth: ["thin", "standard", "thick"],
  notchProgressLineStyle: ["bottom", "ears"],
  overlayPlacementMode: ["free", "topCenter", "bottomCenter"],
  appearanceMode: ["system", "light", "dark"],
  notchCardStyle: ["solidBlack", "frostedGlass", "darkGradient", "coverArt"],
  notchExpandedCardStyle: ["inherit", "solidBlack", "frostedGlass", "darkGradient", "coverArt"],
  lyricsWindowBackgroundMode: ["artwork", "solid", "gradient", "glass"],
  lyricsWindowFontWeight: ["light", "regular", "medium", "semibold", "bold", "heavy"],
  lyricsWindowKaraokeFill: ["text", "artwork", "custom"],
  lyricsWindowLyricsAlignment: ["automatic", "leading", "center", "trailing"],
  lyricsWindowRomanizationFontWeight: ["inherit", "light", "regular", "medium", "semibold", "bold", "heavy"],
  lyricsWindowTranslationFontWeight: ["inherit", "light", "regular", "medium", "semibold", "bold", "heavy"],
  lyricsWindowMiniBackgroundMode: ["artwork", "solid", "gradient", "glass"],
  lyricsWindowMiniGradientDirection: ["vertical", "horizontal"],
  lyricsWindowMiniLineOverflow: ["wrap", "scroll"],
  lyricsWindowMiniLyricsLayout: ["oneLine", "compact", "list"],
  lyricsWindowMiniFontWeight: ["light", "regular", "medium", "semibold", "bold", "heavy"],
  lyricsWindowMiniKaraokeFill: ["text", "artwork", "custom"],
  lyricsWindowTextColorMode: ["auto", "light", "dark", "custom"],
  lyricsWindowMiniTextColorMode: ["auto", "light", "dark", "custom"],
  lyricsWindowGlassIntensity: ["ultraThin", "thin", "regular", "thick", "ultraThick"],
  lyricsWindowMiniGlassIntensity: ["ultraThin", "thin", "regular", "thick", "ultraThick"],
  lyricsWindowGradientDirection: ["vertical", "horizontal"],
  notchEqualizerEar: ["left", "right"],
  notchExpandedLyricListLines: ["3", "5", "7"],
  notchLyricRowArtworkPosition: ["left", "right"],
  notchLyricsAlignment: ["automatic", "leading", "center", "trailing"],
  notchLyricsColor: ["accent", "custom", "rainbow"],
  notchSecondaryLine: ["off", "nextLine", "translation", "romanization"],
  notchSecondaryFallback: ["nextLine", "mainOnly"],
  notchFontWeight: ["light", "regular", "medium", "semibold", "bold", "heavy"],
  notchFontSize: ["11-12", "13", "14-15", "16-17", "18-23", "24-32"],
  notchLeftEar: ["title", "artist", "album", "artwork", "controls", "elapsed", "remaining", "playCount", "player", "lyrics", "currentLine", "nextLine", "none"],
  notchRightEar: ["title", "artist", "album", "artwork", "controls", "elapsed", "remaining", "playCount", "player", "lyrics", "currentLine", "nextLine", "none"],
  notchEarLyricsAlignment: ["inner", "outer"],
  overlayFontWeight: ["light", "regular", "medium", "semibold", "bold", "heavy"],
  notchContentWidth: ["200", "201-251", "252", "253-299", "300-349", "350-479", "360", "480", "481-800"],
  notchExpandedContentWidth: ["200-399", "400-481", "482", "483-581", "582", "583-699", "700-800"],
  overlayGlassIntensity: ["ultraThin", "thin", "regular", "thick", "ultraThick"],
  lyricsSweepGapSecs: ["1", "2", "3", "5", "10"],
  lastfmMatchMode: ["smart", "custom", "raw"],
  lastfmScrobblePoint: ["50", "75", "90", "end"],
  weeklyDigestSource: ["inherit", "lastfm", "listenbrainz"],
  dailyDigestSource: ["inherit", "lastfm", "listenbrainz"],
  monthlyDigestSource: ["inherit", "lastfm", "listenbrainz"],
  yearlyDigestSource: ["inherit", "lastfm", "listenbrainz"],
  lyricsTranslationLanguage: ["auto", "en", "zh", "zh-hant", "ja", "ko", "es", "fr", "de", "pt", "it", "ru", "uk", "ar", "vi", "th", "hi", "id", "nl", "pl", "tr"],
  lyricsTranslationService: ["off", "microsoft", "deepl", "niutrans", "llm"],
  listenBrainzScrobblePoint: ["50", "75", "90", "end"],
  listenBrainzWriteMode: ["smart", "custom", "raw"],
  networkProxy: ["auto", "manual", "off"],
};
const MAX_SETTING_CHOICES = 90;
// 设置里菜单栏图标是各款样式加「专辑封面」在同一格里选:开着封面时样式不生效,统计时记到 menuBarIconStyle 的 artwork 下,
// 这一组之和就是报了的台数。
const ICON_ARTWORK = "artwork";
// 软件更新的现状(心跳功能快照的 update,Core TelemetryUpdateStatus):各档名单跟 Core 逐字一致,selftest telemetry 组核对。
// 存在心跳的 features 里,不加列。见 14 章决策 257。
const UPDATE_PENDING = ["none", "<1d", "1-3d", "3-7d", "7-30d", "30d+"];
const UPDATE_LAST_CHECK = ["never", "unknown", "up_to_date", "os_too_old", "available", "error_network", "error_signature", "error_install", "error_other", "error_appcast", "error_download"];
const UPDATE_LOCATIONS = ["applications", "user_applications", "translocated", "volume", "other"];
const UPDATE_UPTIME = ["<1h", "1-24h", "1-3d", "3-7d", "7-30d", "30d+"];
// 上次检查读的源(*_fallback = 先试的另一个源取 appcast 失败、换到这个源才查成)、「更新源」设的哪一档;旧版 App 不发,记 null。
const UPDATE_SOURCES = ["none", "mirror", "github", "mirror_fallback", "github_fallback"];
const UPDATE_SOURCE_SETTINGS = ["auto", "mirror", "github"];
// 统计里每台归到的一步(updateStage),按这个顺序判、按这个顺序列。
const UPDATE_STAGES = ["location", "waiting_install", "auto_check_off", "check_error", "download_off", "not_downloaded", "os_too_old", "up_to_date", "not_checked"];
const SONG_LANGUAGES = ["zh", "yue", "ja", "ko", "ru", "uk", "bg", "be", "sr", "mk", "kk", "el", "th", "ar", "hi", "bn", "pa", "gu", "ta", "te", "kn", "ml", "si", "en", "es", "pt", "fr", "de", "it", "nl", "sv", "pl", "tr", "vi", "he", "other"];
// 卡顿概况(Core TelemetryHang)的取值,跟 Core 那几份名单一致,selftest telemetry 组核对。
const HANG_DURATIONS = ["5-10s", "10-30s", "30s+", "unrecovered"];
const HANG_ELAPSED = ["<1m", "1-10m", "10-60m", "1-6h", "6h+"];
const HANG_THERMAL = ["nominal", "fair", "serious", "critical"];
const HANG_WINDOWS = ["settings", "lyrics-manager", "lyrics-window", "lyrics-quick-search", "lyrics-share", "whats-new", "onboarding", "menubar-panel"];
// 卡住时设置窗口停在哪一页(深链 settings/<路径>[/<分段>] 的路径),跟 Core TelemetryHang.settingsPages 一致;名单外的、旧版 App 记空
// (14 章决策 241)。
const HANG_SETTINGS_PAGES = ["lyrics", "lyrics/fetch", "lyrics/translation", "lyrics/display", "lyrics/manage", "player", "player/players", "player/linkage", "player/permissions", "appearance", "appearance/overlay", "appearance/notch", "appearance/live-activity", "appearance/menu-bar", "appearance/touch-bar", "appearance/lyrics-window", "shortcuts", "general", "about", "account/listenbrainz", "account/listenbrainz/stats", "account/listenbrainz/chart", "account/listenbrainz/footprint", "account/listenbrainz/settings", "account/relay", "account/bark", "account/lastfm", "account/lastfm/stats", "account/lastfm/chart", "account/lastfm/on-this-day", "account/lastfm/settings", "account/discord", "account/discord/display", "account/discord/buttons", "account/discord/privacy", "software-update", "lastfm-suggestions", "labs", "labs/lyric-plugins"];
// 崩溃时开着的窗口种类,跟 Core CrashOpenWindows.kinds 一致,selftest telemetry 组核对;名单外的丢掉。旧版 App、没有对得上的
// 记录时不带,列为空;一扇没开存 []。设置页名认 HANG_SETTINGS_PAGES(14 章决策 353)。
const CRASH_WINDOWS = ["settings", "lyrics-manager", "lyrics-window", "lyrics-quick-search", "lyrics-share", "whats-new", "onboarding", "menubar-panel", "lyrics-mini", "overlay", "notch", "notch-panel", "menubar-lyrics", "apple-music-login", "popover", "sheet", "other"];
// 停顿期间主线程被系统压着(锁屏、App Nap 把优先级压到后台档)的标记,跟 Core MainThreadThrottle.reasons 一致。
// 这类卡顿照收,统计默认不算(hangs),hangs_all 连它们一起算(14 章决策 202)。
const HANG_THROTTLE = ["locked", "low_priority"];
// 停顿期间看到的最紧的系统内存压力(从松到紧)和 App 进程的换页次数,跟 Core HangMemory.pressureLevels / maxPageins 一致。
// 旧版 App 不发,两列为空(14 章决策 222)。
const HANG_MEMORY_PRESSURE = ["normal", "warning", "critical"];
const MAX_HANG_PAGEINS = 10000000;
// 停顿期间主线程用掉的 CPU 时间(毫秒)的上限,跟 Core MainThreadCPU.maxMilliseconds 一致;旧版 App 不发,列为空(14 章决策 238)。
const MAX_HANG_MAIN_CPU_MS = 3600000;
// 停顿期间设置页列布局跑了几次的上限,跟 Core TelemetryHang.maxSettingsLayouts 一致;设置窗口关着、旧版 App 不发,列为空(14 章决策 347)。
const MAX_HANG_SETTINGS_LAYOUTS = 1000000;
// 停顿期间主线程多半处在哪种运行状态(running 含排着队轮不到 CPU 的)、看到的最低优先级、看门狗自己最晚的一拍晚了多少毫秒,
// 跟 Core HangScheduling 的 RunState / maxPriority / maxLateMilliseconds 一致;旧版 App 不发,三列为空(14 章决策 388)。
const HANG_THREAD_STATES = ["running", "stopped", "waiting", "uninterruptible", "halted"];
const MAX_HANG_THREAD_PRIORITY = 127;
const MAX_HANG_WATCHDOG_LATE_MS = 3600000;
// 调试深链 / 启动参数故意造的停顿,概况带 simulated: true(Core TelemetryHang.simulated):照存(hang_events.simulated = 1),
// /v1/stats 不算;App 也不把它计进活动的 hangs,所以收概况的条数上限另加上这几条(14 章决策 240)。
// 每台每天的卡顿概况条数:没被压着的、被压着的各有名额(Core TelemetryActivity 的两个同名常量)。
const MAX_HANG_DETAILS_PER_DAY = 3;
const MAX_THROTTLED_HANG_DETAILS_PER_DAY = 1;
// 「有卡顿的机器日」那份统计里,每台每天的卡顿次数最多计这么多次再加总(跟每天带概况的条数一致),
// 一台天天卡上百次的机器不会把整版的次数带偏(14 章决策 309)。
const HANG_DAY_CAP = 3;
// 窗口布局轮数超限被 AppKit 接住(Core DisplayCycleLimit / TelemetryLayoutLimit):pass 名单跟 Core 一致,selftest 核对;
// 窗口只收 HANG_WINDOWS 里的场景名,类名只收字母数字和 _ . $。
const LAYOUT_PASSES = ["update-constraints", "layout", "display", "other"];
const LAYOUT_CLASS_RE = /^[A-Za-z0-9_.$]{1,80}$/;
const MAX_LAYOUT_LIMITS_PER_DAY = 5;
// 每天的性能分档:App 与引擎各自的内存峰值(MB)、平时常驻(当天定时读数的中位数,*_memory_median)、每醒着运行一小时的
// CPU 秒数。跟 Core TelemetryPerformance 的 memoryBuckets / cpuBuckets 同一份,两处一起改(14 章决策 310、343)。
// 卡顿概况的 app_memory 用同一份内存分档。歌词窗口、设置窗口当天对用户可见多久(*_window_time)是 Core TelemetryWindowTime
// 的 buckets,没开过也报(none),旧版 App 不报(14 章决策 356)。
const PERF_MEMORY = ["<100", "100-200", "200-400", "400-800", "800+"];
const PERF_CPU = ["<30", "30-60", "60-120", "120-240", "240-480", "480-960", "960+"];
const PERF_WINDOW = ["none", "<10m", "10m-1h", "1-3h", "3-6h", "6h+"];
const PERF_FIELDS = { app_memory: PERF_MEMORY, app_cpu: PERF_CPU, engine_memory: PERF_MEMORY, engine_cpu: PERF_CPU,
                      app_memory_median: PERF_MEMORY, engine_memory_median: PERF_MEMORY,
                      lyrics_window_time: PERF_WINDOW, settings_window_time: PERF_WINDOW };
// 新装机器装机当天的小结(/v1/first-day,每个安装 ID 只收第一份)。名单跟 Core TelemetryFirstDay 同一份,两处一起改。
// 从这一版起 App 才报性能分档;这份活动该归哪一版见 performanceVersion。
const PERF_MIN_VERSION = "1.16.0-beta.1";
const FIRST_DAY_STEPS = ["welcome", "players", "browser", "background", "display", "notch-style", "done"];
const FIRST_DAY_TRIGGERS = ["30m", "quit", "later"];
// asked = 去开过、到发的时候还没给,也没有明确拒绝。1.16.0-beta.1 没有这一档,把它也报成 denied。
const FIRST_DAY_PERMISSION_STATES = ["granted", "denied", "asked", "skipped"];
const FIRST_DAY_PERMISSIONS = ["automation", "full-disk", "accessibility"];
// 到冻结那一刻为止歌词落定的首数、其中没找到歌词的首数,两项同一份分档;跟活动 lyrics 各档之和、none 那一档同一个数。
// 旧版 App 不报,列为空。见 14 章决策 358。
const FIRST_DAY_SONGS = ["0", "1", "2-4", "5-9", "10-29", "30+"];
const FIRST_DAY_FLAGS = ["onboarding_completed", "player_detected", "played", "lyrics_shown", "lyrics_window"];
// 收装机那天之后多少天以内的小结(App 发不出去会留着下次再发)。
const FIRST_DAY_MAX_DAYS_BACK = 30;
const FIRST_DAY_PER_IP_PER_MINUTE = 5;
// 装机后满这么多天还没再来心跳,才算「只活一天」;不到的另算一组(可能还会回来)。
const FIRST_DAY_SETTLE_DAYS = 2;
const MAX_HANG_FRAMES = 6;
// 没恢复的卡顿另带的别的线程(App 侧 TelemetryHang.maxOtherThreads),每条的帧数上限同主线程(MAX_HANG_FRAMES)。
const MAX_HANG_THREADS = 4;
// 别的线程的名字(派发队列名 / 线程名),跟 App 侧 TelemetryHang.isReportableThreadName 一致,别的记空。
const HANG_THREAD_NAME_RE = /^[A-Za-z0-9._-]{1,80}$/;
const MAX_CRASHES_PER_INSTALL_DAY = 20;
// 心跳顶层的机型标识(hw.model,如 Mac17,3)与内建屏刘海几何,跟 Core TelemetryNotch 一致,selftest telemetry 组核对。
// 刘海附近窗口的进程名只收这份名单(苹果自带进程,加 apple-other = 名单外、装在系统卷上的),名单外的不存名字。见 14 章决策 332。
const HW_MODEL_RE = /^[A-Za-z][A-Za-z0-9,._-]{0,31}$/;
const MAX_NOTCH_WINDOWS = 8;
const NOTCH_PROCESSES = ["WindowServer", "loginwindow", "Dock", "SystemUIServer", "ControlCenter", "ControlStrip", "NotificationCenter", "Spotlight", "WindowManager", "MenuBarAgent", "TextInputMenuAgent", "TextInputSwitcher", "NowPlayingTouchUI", "Finder", "Siri", "Siri AI", "screencaptureui", "CoreServicesUIAgent", "UserNotificationCenter", "universalAccessAuthWarn", "AirPlayUIAgent", "WallpaperAgent", "apple-other"];
const DAY_MS = 86_400_000;
const MINUTE_MS = 60_000;
// 活动最多收多少天前的(App 本地只留最近 3 天,心跳连着几天发不出去时那几天就更早);再早的丢掉。
const MAX_ACTIVITY_DAYS_BACK = 30;
// 按来源 IP 的限额,计数在 D1 表 ingest_quota(见 quota())。Workers 的 [[ratelimits]] 绑定各机房各自计数、拦不住
// 连发(14 章决策 187),只当第一道,兜底的是这几个。
// 心跳:正常一台机器一天一条,同一出口 IP 每分钟 5 条已经要好几台同时开机。
const HEARTBEAT_PER_IP_PER_MINUTE = 5;
// 新出现的安装 ID(installs 表里原来没有的):要容得下公司、学校、同一个代理节点后面多台正常机器同一天新装,
// 别为了挡刷量调到个位数(依据见 14 章决策 229)。
const NEW_INSTALLS_PER_IP_PER_DAY = 20;
// 崩溃:App 每台每天最多发 5 份。
const CRASHES_PER_IP_PER_MINUTE = 30;

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    try {
      if (request.method === "POST" && (url.pathname === "/v1/heartbeat" || url.pathname === "/v1/crash" || url.pathname === "/v1/first-day")) {
        // 按来源 IP 限流,防有人刷请求灌假数据、耗光 D1 写额度。超了回 503:App 只把 400 / 413 当作这一份永久拒收,
        // 其余 4xx、503 和连不上都下次重发;同一份连续 3 次 5xx(503 除外)才跳过,所以限流不会让崩溃报告被跳过。
        // 正常一台机器一天只发一条心跳、最多 5 份崩溃。这个绑定拦不住连发,
        // 按 IP 的硬限额在 heartbeat() / crash() 里(quota())。
        if (env.INGEST_LIMITER) {
          const { success } = await env.INGEST_LIMITER.limit({ key: clientIP(request) });
          if (!success) return new Response(JSON.stringify({ error: "rate limited" }), {
            status: 503, headers: { "content-type": "application/json; charset=utf-8", "retry-after": "60", "cache-control": "no-store" },
          });
        }
      }
      if (request.method === "POST" && url.pathname === "/v1/heartbeat") return await heartbeat(request, env);
      if (request.method === "POST" && url.pathname === "/v1/crash") return await crash(request, env);
      if (request.method === "POST" && url.pathname === "/v1/first-day") return await firstDay(request, env);
      if (request.method === "GET" && url.pathname === "/v1/stats") return await stats(request, env, url);
      if (request.method === "GET" && url.pathname === "/v1/stats/bundle") return await statsBundle(request, env, url);
      if (request.method === "GET" && url.pathname === "/") {
        return new Response(DASHBOARD, {
          headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-store",
                     "content-security-policy": "default-src 'self'; style-src 'unsafe-inline'; script-src 'unsafe-inline'" },
        });
      }
      return json({ error: "not found" }, 404);
    } catch (err) {
      console.error(err && err.stack || err);
      return json({ error: "internal" }, 500);
    }
  },
};

function json(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status, headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });
}

const TOO_LARGE = Symbol("too large");

// 请求体按字节算 MAX_BODY:先看 content-length,再边读边数,超了立刻停(别先整个读进来再按字符数判)。
// 返回解析好的对象、TOO_LARGE,或 null(不是 JSON 对象)。
async function readBody(request) {
  const declared = Number(request.headers.get("content-length"));
  if (declared > MAX_BODY) return TOO_LARGE;
  if (!request.body) return null;
  const reader = request.body.getReader();
  const chunks = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > MAX_BODY) {
      await reader.cancel();
      return TOO_LARGE;
    }
    chunks.push(value);
  }
  const bytes = new Uint8Array(size);
  let at = 0;
  for (const c of chunks) { bytes.set(c, at); at += c.byteLength; }
  try {
    const obj = JSON.parse(new TextDecoder().decode(bytes));
    return obj && typeof obj === "object" && !Array.isArray(obj) ? obj : null;
  } catch {
    return null;
  }
}

function badBody(body) {
  return body === TOO_LARGE ? json({ error: "too large" }, 413) : json({ error: "bad request" }, 400);
}

// 截到 max 个 UTF-16 码元;截断处落在代理对中间时去掉那半个,不存半个字符。
function str(v, max = 64) {
  if (typeof v !== "string" || v.length === 0) return null;
  if (v.length <= max) return v;
  const cut = v.slice(0, max);
  const last = cut.charCodeAt(cut.length - 1);
  return last >= 0xd800 && last <= 0xdbff ? cut.slice(0, -1) : cut;
}

function tag(v) {
  return typeof v === "string" && TAG_RE.test(v) ? v : null;
}

function tags(v, maxItems = 24) {
  if (!Array.isArray(v)) return [];
  return [...new Set(v.map(tag).filter(Boolean))].slice(0, maxItems).sort();
}

function ids(v, maxItems = 40) {
  if (!Array.isArray(v)) return [];
  return [...new Set(v.filter((x) => typeof x === "string" && ID_RE.test(x)))].slice(0, maxItems).sort();
}

function counts(v, keys) {
  const out = {};
  if (!v || typeof v !== "object" || Array.isArray(v)) return out;
  for (const k of keys) {
    const n = int(v[k], 1, 10_000);
    if (n != null) out[k] = n;
  }
  return out;
}

// lyric_sources:只收「名单里的源:名单里的档」和它后面接「:local」「:net」的,首数 1～10000,最多 MAX_LYRIC_SOURCE_KEYS 个键
// (按名单顺序取),别的键丢掉。
function lyricSourceCounts(v) {
  const out = {};
  if (!v || typeof v !== "object" || Array.isArray(v)) return out;
  for (const source of LYRIC_SOURCES) {
    for (const result of LYRIC_SOURCE_RESULTS) {
      for (const k of [source + ":" + result, ...LYRIC_SOURCE_ORIGINS.map((o) => source + ":" + result + ":" + o)]) {
        if (Object.keys(out).length >= MAX_LYRIC_SOURCE_KEYS) return out;
        const n = Object.hasOwn(v, k) ? int(v[k], 1, 10_000) : null;
        if (n != null) out[k] = n;
      }
    }
  }
  return out;
}

// lyrics_offsets:播放器(同 players_played 的写法)最多 MAX_OFFSET_PLAYERS 个,按名字排;每个只收 OFFSET_KEYS 里的键、首数 1～10000,
// 一个键都不剩的播放器丢掉。
function lyricsOffsetCounts(v) {
  const out = {};
  if (!v || typeof v !== "object" || Array.isArray(v)) return out;
  for (const player of Object.keys(v).filter((p) => ID_RE.test(p)).sort()) {
    if (Object.keys(out).length >= MAX_OFFSET_PLAYERS) break;
    const c = counts(v[player], OFFSET_KEYS);
    if (Object.keys(c).length) out[player] = c;
  }
  return out;
}

// writeback:只收 WRITEBACK_MODES 里的方式,每种只收 WRITEBACK_KEYS、WRITEBACK_FORMAT_KEYS 里的键、次数 1～10000,一个键都不剩的方式丢掉。
function writebackCounts(v) {
  const out = {};
  if (!v || typeof v !== "object" || Array.isArray(v)) return out;
  for (const mode of WRITEBACK_MODES) {
    const c = counts(v[mode], [...WRITEBACK_KEYS, ...WRITEBACK_FORMAT_KEYS]);
    if (Object.keys(c).length) out[mode] = c;
  }
  return out;
}

// setting_values:只收「SETTING_CHOICES 里的设置: 它名单里的取值」,按名单顺序最多 MAX_SETTING_CHOICES 个,别的键丢掉。
function settingChoices(v) {
  const out = {};
  if (!v || typeof v !== "object" || Array.isArray(v)) return out;
  for (const [setting, values] of Object.entries(SETTING_CHOICES)) {
    if (Object.keys(out).length >= MAX_SETTING_CHOICES) break;
    if (Object.hasOwn(v, setting) && values.includes(v[setting])) out[setting] = v[setting];
  }
  return out;
}

// update:开关只收布尔,各档只收名单里的,不认的记 null;不是对象(旧版 App 不发)时为 undefined,JSON 里不带这个键。
function cleanUpdate(u) {
  if (u === undefined) return undefined;
  u = u && typeof u === "object" && !Array.isArray(u) ? u : {};
  return {
    auto_check: bool(u.auto_check), auto_download: bool(u.auto_download),
    pending: oneOf(u.pending, UPDATE_PENDING), last_check: oneOf(u.last_check, UPDATE_LAST_CHECK),
    location: oneOf(u.location, UPDATE_LOCATIONS), uptime: oneOf(u.uptime, UPDATE_UPTIME),
    source: oneOf(u.source, UPDATE_SOURCES), source_setting: oneOf(u.source_setting, UPDATE_SOURCE_SETTINGS),
    download_source: oneOf(u.download_source, UPDATE_SOURCES),
  };
}

function int(v, min, max) {
  return Number.isInteger(v) && v >= min && v <= max ? v : null;
}

function bool(v) {
  return typeof v === "boolean" ? v : null;
}

function utcDay(ms) {
  return new Date(ms).toISOString().slice(0, 10);
}

// 统计窗口和崩溃按北京时间(UTC+8)划日;心跳和活动的日期是各机器自己报的本地自然日。
function bjDay(ms) {
  return utcDay(ms + 8 * 3600 * 1000);
}

// 格式对且是真实存在的公历日期(13 月、小月的 31 日、全 0 都不算)。只查 DAY_RE 不够:有的 Date.parse 得 NaN,
// dayDistance 跟着是 NaN,跟任何数比都是 false,范围判断全部放行;小月的 31 日被顺延到下月 1 日,所以要转回来比对。
function validDay(s) {
  if (typeof s !== "string" || !DAY_RE.test(s)) return false;
  const ms = Date.parse(s + "T00:00:00Z");
  return Number.isFinite(ms) && utcDay(ms) === s;
}

// 两边都要先过 validDay。
function dayDistance(a, b) {
  return Math.round((Date.parse(a + "T00:00:00Z") - Date.parse(b + "T00:00:00Z")) / DAY_MS);
}

function cleanEnv(e) {
  e = e && typeof e === "object" ? e : {};
  return {
    app_version: str(e.app_version, 32), build: str(e.build, 32), os_version: str(e.os_version, 32),
    arch: tag(e.arch), ui_language: str(e.ui_language, 16), system_language: str(e.system_language, 16),
    // 系统设置里的地区,两字母;旧版 App 不发。
    system_region: typeof e.system_region === "string" && /^[A-Z]{2}$/.test(e.system_region) ? e.system_region : null,
  };
}

// 刘海几何:整数尺寸各有上下限,超出的那项存 null;touch 旧系统不发时 null;窗口最多 MAX_NOTCH_WINDOWS 扇,缺层级或尺寸的丢掉,
// 进程名不在名单里的不带。不是对象(旧版 App 不发、没有刘海)时整项 null。
function cleanNotch(n) {
  if (!n || typeof n !== "object" || Array.isArray(n)) return null;
  const windows = Array.isArray(n.windows) ? n.windows.slice(0, MAX_NOTCH_WINDOWS).map((w) => {
    if (!w || typeof w !== "object") return null;
    const out = { layer: int(w.layer, -2147483648, 2147483647), w: int(w.w, 0, 100_000), h: int(w.h, 0, 100_000), y: int(w.y, -100_000, 100_000),
                  on: bool(w.on) };
    if (out.layer == null || out.w == null || out.h == null) return null;
    const process = oneOf(w.process, NOTCH_PROCESSES);
    if (process) out.process = process;
    return out;
  }).filter(Boolean) : [];
  return {
    safe_top: int(n.safe_top, 0, 500), aux_left: int(n.aux_left, 0, 100_000), aux_right: int(n.aux_right, 0, 100_000),
    touch: int(n.touch, 0, 65_535), width: int(n.width, 0, 100_000), height: int(n.height, 0, 500), windows,
  };
}

function cleanFeatures(f) {
  f = f && typeof f === "object" ? f : {};
  return {
    surfaces: tags(f.surfaces), players_selected: tags(f.players_selected, 40),
    // 启用的歌词源个数:只有旧版 App 发。
    lyrics_source_mode: tag(f.lyrics_source_mode), lyrics_sources_enabled: int(f.lyrics_sources_enabled, 0, 100),
    // 关掉的内置歌词源,按名单顺序。旧版 App 不发时不带这个键,跟「一个都没关」的 [] 分开。
    ...(Array.isArray(f.lyrics_sources_off) ? { lyrics_sources_off: BUILTIN_LYRIC_SOURCES.filter((s) => f.lyrics_sources_off.includes(s)) } : {}),
    translation: bool(f.translation), romanization: bool(f.romanization), machine_translation: bool(f.machine_translation),
    accounts: tags(f.accounts), trusted_players: ids(f.trusted_players), web_platforms: tags(f.web_platforms),
    show_in_dock: bool(f.show_in_dock), launch_at_login: bool(f.launch_at_login),
    beta_updates: bool(f.beta_updates),
    // 安装渠道 homebrew / direct;改过默认值的设置项(只有属性名);
    // 勾选的播放器里缺的权限(automation.apple_music 这类)。旧版 App 不发这几项。
    install_method: f.install_method === "homebrew" || f.install_method === "direct" ? f.install_method : null,
    settings_changed: ids(f.settings_changed, 200), permissions_missing: tags(f.permissions_missing, 60),
    // 逐字歌词格式:保持 App 给的顺序(第一个是主格式),只收名单里的、去重。旧版 App 不发,记成空。
    lyrics_word_formats: Array.isArray(f.lyrics_word_formats)
      ? [...new Set(f.lyrics_word_formats.filter((v) => LYRICS_WORD_FORMATS.includes(v)))] : [],
    // 多选一设置的取值,只存跟底表 setting_base 不一样的项(setting-base.js)。旧版 App 不发时两个键都不带(JSON 里没有),
    // 跟「报了、一项都不在名单里」的 {} 分开。
    ...(f.setting_values === undefined ? {} : packSettingValues(settingChoices(f.setting_values))),
    // 软件更新的现状。旧版 App 不发时不带这个键。
    update: cleanUpdate(f.update),
  };
}

async function heartbeat(request, env) {
  const body = await readBody(request);
  if (!body || body === TOO_LARGE || body.v !== 1) return badBody(body);
  const installID = body.install_id;
  const day = body.day;
  const now = Date.now();
  if (typeof installID !== "string" || !UUID_RE.test(installID)) return json({ error: "bad install_id" }, 400);
  // 客户端按本地自然日记;跟服务器的 UTC 日期最多差一天,放宽到两天。
  if (!validDay(day) || Math.abs(dayDistance(day, utcDay(now))) > 2) {
    return json({ error: "bad day" }, 400);
  }
  // 限额只数格式合格的心跳(不合格的回 400、不碰 D1)。超了回 429:App 的心跳不论什么状态码都下次再发。
  const ip = clientIP(request);
  if (!(await quota(env, "heartbeat", ip, now, MINUTE_MS, HEARTBEAT_PER_IP_PER_MINUTE))) return rateLimited(429);
  const known = await env.DB.prepare(`SELECT 1 AS n FROM installs WHERE install_id = ?1`).bind(installID).first();
  if (!known && !(await quota(env, "new_install", ip, now, DAY_MS, NEW_INSTALLS_PER_IP_PER_DAY))) return rateLimited(429);
  const e = cleanEnv(body.env);
  const features = JSON.stringify(cleanFeatures(body.features));
  const country = str(request.cf && request.cf.country, 2);
  // 新装还是从旧版本升级上来的;旧版 App 不发,判不出的也不发。第一次收到的为准。
  const origin = body.origin === "new" || body.origin === "existing" ? body.origin : null;
  // 机型和刘海几何;旧版 App 不发,存空。
  const hwModel = typeof body.hw_model === "string" && HW_MODEL_RE.test(body.hw_model) ? body.hw_model : null;
  const notch = cleanNotch(body.notch);
  const statements = [
    env.DB.prepare(
      `INSERT INTO installs (install_id, first_day, last_day, origin) VALUES (?1, ?2, ?2, ?3)
       ON CONFLICT (install_id) DO UPDATE SET last_day = max(last_day, excluded.last_day),
                                              first_day = min(first_day, excluded.first_day),
                                              origin = COALESCE(installs.origin, excluded.origin)`
    ).bind(installID, day, origin),
    env.DB.prepare(
      `INSERT INTO heartbeats (day, install_id, received_at, app_version, build, os_version, arch, ui_language,
                               system_language, country, features, system_region, hw_model, notch)
       VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)
       ON CONFLICT (day, install_id) DO UPDATE SET received_at = excluded.received_at, app_version = excluded.app_version,
         build = excluded.build, os_version = excluded.os_version, arch = excluded.arch, ui_language = excluded.ui_language,
         system_language = excluded.system_language, country = excluded.country, features = excluded.features,
         system_region = excluded.system_region, hw_model = excluded.hw_model, notch = excluded.notch`
    ).bind(day, installID, now, e.app_version, e.build, e.os_version, e.arch, e.ui_language, e.system_language,
           country, features, e.system_region, hwModel, notch && JSON.stringify(notch)),
  ];
  const activity = Array.isArray(body.activity) ? body.activity.slice(0, 3) : [];
  for (const a of activity) {
    if (!a || !validDay(a.day)) continue;
    const back = dayDistance(day, a.day);
    if (back < 1 || back > MAX_ACTIVITY_DAYS_BACK) continue;
    const hangs = int(a.hangs, 0, 10_000) ?? 0;
    // 其中停顿期间主线程被系统压着的次数;旧版 App 不发,存空。
    const throttledHangs = int(a.throttled_hangs, 0, 10_000);
    statements.push(env.DB.prepare(
      `INSERT INTO activity (day, install_id, players_played, hangs, actions, lyrics, languages, layout_limits, throttled_hangs,
                             lyric_sources, performance, lyrics_offsets, writeback)
       VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)
       ON CONFLICT (day, install_id) DO UPDATE SET players_played = excluded.players_played, hangs = excluded.hangs,
                                                   actions = excluded.actions, lyrics = excluded.lyrics,
                                                   languages = excluded.languages, layout_limits = excluded.layout_limits,
                                                   throttled_hangs = excluded.throttled_hangs, lyric_sources = excluded.lyric_sources,
                                                   performance = excluded.performance, lyrics_offsets = excluded.lyrics_offsets,
                                                   writeback = excluded.writeback`
    ).bind(a.day, installID, JSON.stringify(ids(a.players_played)), hangs,
           JSON.stringify(counts(a.actions, ACTIONS)), JSON.stringify(counts(a.lyrics, [...LYRICS_RESULTS, ...LYRICS_MISSES])),
           JSON.stringify(counts(a.languages, SONG_LANGUAGES)), JSON.stringify(cleanLayoutLimits(a.layout_limits)),
           throttledHangs == null ? null : Math.min(throttledHangs, hangs),
           // 旧版 App 不发 lyric_sources,存空,统计里跟「报了但一首都没有」分得开。
           a.lyric_sources === undefined ? null : JSON.stringify(lyricSourceCounts(a.lyric_sources)),
           // 旧版 App 不发、或四项都不在名单里,存空。
           cleanPerformance(a.performance),
           // 旧版 App 不发 lyrics_offsets,存空,统计里跟「报了但没放带时间轴的歌」分得开。
           a.lyrics_offsets === undefined ? null : JSON.stringify(lyricsOffsetCounts(a.lyrics_offsets)),
           // 旧版 App 不发 writeback,存空,统计里跟「报了但当天没写过」分得开。
           a.writeback === undefined ? null : JSON.stringify(writebackCounts(a.writeback))));
    // 那一天的卡顿概况整批替换(同一天重发时以新的为准)。版本取概况自己带的(记卡顿时的版本),旧版 App 不带时取这条
    // 心跳的,那样升级当天旧版记的卡顿会算到新版上;系统、芯片取心跳的。
    statements.push(env.DB.prepare(`DELETE FROM hang_events WHERE day = ?1 AND install_id = ?2`).bind(a.day, installID));
    // 概况条数不超过当天报的卡顿次数加上模拟的那几条。
    const rawDetails = Array.isArray(a.hang_details) ? a.hang_details : [];
    const simulatedDetails = rawDetails.filter((h) => h && h.simulated === true).length;
    const details = rawDetails.slice(0, Math.min(MAX_HANG_DETAILS_PER_DAY + MAX_THROTTLED_HANG_DETAILS_PER_DAY,
                                                 hangs + simulatedDetails));
    details.map(cleanHang).filter(Boolean).forEach((h, seq) => statements.push(env.DB.prepare(
      `INSERT INTO hang_events (day, install_id, seq, received_at, app_version, os_version, arch, duration, since_launch,
                                since_wake, player, windows, thermal, stack, signature, throttled, memory_pressure, pageins,
                                main_cpu_ms, simulated, settings_page, binary_uuid, app_memory, other_threads,
                                since_unlock, display_asleep, settings_layouts, main_thread_state, main_thread_priority,
                                watchdog_late_ms)
       VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, ?20, ?21, ?22, ?23, ?24, ?25, ?26, ?27,
               ?28, ?29, ?30)`
    ).bind(a.day, installID, seq, now, h.app_version ?? e.app_version, e.os_version, e.arch, h.duration, h.since_launch, h.since_wake,
           h.player, JSON.stringify(h.windows), h.thermal, JSON.stringify(h.stack), hangSignature(h.stack),
           h.throttled.length ? JSON.stringify(h.throttled) : null, h.memory_pressure, h.pageins, h.main_cpu_ms, h.simulated, h.settings_page,
           h.binary_uuid, h.app_memory, h.other_threads && JSON.stringify(h.other_threads),
           h.since_unlock, h.display_asleep, h.settings_layouts, h.main_thread_state, h.main_thread_priority, h.watchdog_late_ms)));
  }
  await env.DB.batch(statements);
  return json({ ok: true });
}

// 限额按来源 IP 计的键:IPv6 只取前缀(quotaIPKey),不然同一段里换个源地址就绕过。
function clientIP(request) {
  return quotaIPKey(request.headers.get("cf-connecting-ip"));
}

function rateLimited(status) {
  return new Response(JSON.stringify({ error: "rate limited" }), {
    status, headers: { "content-type": "application/json; charset=utf-8", "retry-after": "60", "cache-control": "no-store" },
  });
}

// 按来源 IP 的计数:ingest_quota 一行 = (哪种限额, 第几个时间窗, IP 的键)。IP 本身不存,键是带密钥的 HMAC
// (密钥是 ADMIN_TOKEN,时间窗也算进去,同一个 IP 换个时间窗就是另一个键),只取前 16 位十六进制;
// 两个时间窗以前的行在这里顺手删掉。名额没满就加一返回 true,满了不加、返回 false。
async function quota(env, kind, ip, now, windowMs, limit) {
  const win = Math.floor(now / windowMs);
  const key = await ipKey(env, `${kind}/${win}/${ip}`);
  const [hit] = await env.DB.batch([
    env.DB.prepare(
      `INSERT INTO ingest_quota (kind, win, ip_key, n) VALUES (?1, ?2, ?3, 1)
       ON CONFLICT (kind, win, ip_key) DO UPDATE SET n = n + 1 WHERE n < ?4 RETURNING n`
    ).bind(kind, win, key, limit),
    env.DB.prepare(`DELETE FROM ingest_quota WHERE kind = ?1 AND win < ?2`).bind(kind, win - 1),
  ]);
  return hit.results.length > 0;
}

let hmacKey = null;
async function ipKey(env, message) {
  if (!hmacKey) {
    hmacKey = await crypto.subtle.importKey("raw", new TextEncoder().encode("ingest-quota:" + (env.ADMIN_TOKEN || "local")),
                                            { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  }
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", hmacKey, new TextEncoder().encode(message)));
  return [...mac.slice(0, 8)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

// 旧版本 App 不发这一项,存成空数组。不合法的条目整条丢掉。
function cleanLayoutLimits(v) {
  if (!Array.isArray(v)) return [];
  return v.slice(0, MAX_LAYOUT_LIMITS_PER_DAY).map((l) => {
    if (!l || typeof l !== "object" || Array.isArray(l)) return null;
    const cls = typeof l.class === "string" && LAYOUT_CLASS_RE.test(l.class) ? l.class : null;
    const pass = oneOf(l.pass, LAYOUT_PASSES), count = int(l.count, 1, 10_000);
    if (!cls || !pass || count == null) return null;
    return { window: oneOf(l.window, HANG_WINDOWS), class: cls, pass, count };
  }).filter(Boolean);
}

function oneOf(v, list) {
  return typeof v === "string" && list.includes(v) ? v : null;
}

function cleanHang(h) {
  if (!h || typeof h !== "object" || Array.isArray(h)) return null;
  const duration = oneOf(h.duration, HANG_DURATIONS), sinceLaunch = oneOf(h.since_launch, HANG_ELAPSED);
  if (!duration || !sinceLaunch) return null;
  return {
    duration, since_launch: sinceLaunch, since_wake: oneOf(h.since_wake, HANG_ELAPSED),
    player: typeof h.player === "string" && ID_RE.test(h.player) ? h.player : null,
    windows: Array.isArray(h.windows) ? [...new Set(h.windows.filter((w) => HANG_WINDOWS.includes(w)))].sort() : [],
    thermal: oneOf(h.thermal, HANG_THERMAL),
    stack: cleanFrames(h.stack).slice(0, MAX_HANG_FRAMES),
    // 旧版 App 不发,记成空(没被压着)。
    throttled: Array.isArray(h.throttled) ? [...new Set(h.throttled.filter((r) => HANG_THROTTLE.includes(r)))].sort() : [],
    // 旧版 App 不发、或 App 读不到,记成空。
    memory_pressure: oneOf(h.memory_pressure, HANG_MEMORY_PRESSURE),
    pageins: int(h.pageins, 0, MAX_HANG_PAGEINS),
    main_cpu_ms: int(h.main_cpu_ms, 0, MAX_HANG_MAIN_CPU_MS),
    // 调试造的停顿记 1,真卡顿(含旧版 App)记空。
    simulated: h.simulated === true ? 1 : null,
    // 设置窗口关着、旧版 App、名单外的记空。
    settings_page: oneOf(h.settings_page, HANG_SETTINGS_PAGES),
    // 停顿期间设置页列布局跑了几次;设置窗口关着且没排过、旧版 App 记空。
    settings_layouts: int(h.settings_layouts, 0, MAX_HANG_SETTINGS_LAYOUTS),
    // 旧版 App 不发、App 读不到、名单外或超出范围的记空。
    main_thread_state: oneOf(h.main_thread_state, HANG_THREAD_STATES),
    main_thread_priority: int(h.main_thread_priority, 0, MAX_HANG_THREAD_PRIORITY),
    watchdog_late_ms: int(h.watchdog_late_ms, 0, MAX_HANG_WATCHDOG_LATE_MS),
    // 记卡顿时的 App 版本;旧版 App 不发,入库时退回心跳的版本。
    app_version: str(h.app_version, 32),
    // 记卡顿那个进程主程序的 UUID;1.15 之前的 App 不发、格式不对的记空(14 章决策 255)。
    binary_uuid: machoUUID(h.binary_uuid),
    // 报卡顿那一刻 App 的内存分档;旧版 App 不发、名单外的记空。
    app_memory: oneOf(h.app_memory, PERF_MEMORY),
    // 同一份采样里别的线程的栈,只收没恢复的卡顿带的;旧版 App 不发、一条有帧的都没有记空。
    other_threads: duration === "unrecovered" ? cleanThreads(h.other_threads) : null,
    // 离上一次解锁多久;启动以来没解锁过、旧版 App 不发记空。
    since_unlock: oneOf(h.since_unlock, HANG_ELAPSED),
    // 报卡顿那一刻屏幕熄着记 1;亮着、旧版 App 记空。
    display_asleep: h.display_asleep === true ? 1 : null,
  };
}

// 卡顿时别的线程:最多 MAX_HANG_THREADS 条,名字按 HANG_THREAD_NAME_RE 收,样本占比取 0~100 的整数,栈同主线程截断;
// 没有帧的那条丢掉。
function cleanThreads(v) {
  if (!Array.isArray(v)) return null;
  const out = v.slice(0, MAX_HANG_THREADS).filter((t) => t && typeof t === "object" && !Array.isArray(t)).map((t) => ({
    name: typeof t.name === "string" && HANG_THREAD_NAME_RE.test(t.name) ? t.name : null,
    share: int(t.share, 0, 100),
    stack: cleanFrames(t.stack).slice(0, MAX_HANG_FRAMES),
  })).filter((t) => t.stack.length);
  return out.length ? out : null;
}

// 活动里的性能分档 → 存进 activity.performance 的 JSON;只留名单里的档位,一项都没有为 null。
function cleanPerformance(p) {
  if (!p || typeof p !== "object" || Array.isArray(p)) return null;
  const out = {};
  for (const [k, list] of Object.entries(PERF_FIELDS)) {
    const v = oneOf(p[k], list);
    if (v) out[k] = v;
  }
  return Object.keys(out).length ? JSON.stringify(out) : null;
}

// 装机当天小结:格式不合格回 400,同一个安装 ID 只收第一份(后来的回 200、不改)。不碰 installs 表:
// 「新增安装」照旧按心跳算,这份只用来看新装机器卡在哪一步(14 章决策 310)。
async function firstDay(request, env) {
  const body = await readBody(request);
  if (!body || body === TOO_LARGE || body.v !== 1) return badBody(body);
  const installID = body.install_id;
  const now = Date.now();
  if (typeof installID !== "string" || !UUID_RE.test(installID)) return json({ error: "bad install_id" }, 400);
  const back = validDay(body.day) ? dayDistance(utcDay(now), body.day) : NaN;
  if (!(back >= -2 && back <= FIRST_DAY_MAX_DAYS_BACK)) return json({ error: "bad day" }, 400);
  const trigger = oneOf(body.trigger, FIRST_DAY_TRIGGERS);
  if (!trigger) return json({ error: "bad trigger" }, 400);
  const ip = clientIP(request);
  if (!(await quota(env, "first_day", ip, now, MINUTE_MS, FIRST_DAY_PER_IP_PER_MINUTE))) return rateLimited(429);
  const permissions = body.permissions && typeof body.permissions === "object" && !Array.isArray(body.permissions) ? body.permissions : {};
  const permission = (k) => oneOf(permissions[k], FIRST_DAY_PERMISSION_STATES);
  const flag = (k) => (typeof body[k] === "boolean" ? (body[k] ? 1 : 0) : null);
  await env.DB.prepare(
    `INSERT INTO first_day (install_id, day, received_at, app_version, trigger, onboarding_step, onboarding_completed,
                            player_detected, played, lyrics_shown, lyrics_window, automation, full_disk, accessibility,
                            songs_played, songs_not_found)
     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16)
     ON CONFLICT (install_id) DO NOTHING`
  ).bind(installID, body.day, now, str(body.app_version, 32), trigger, oneOf(body.onboarding_step, FIRST_DAY_STEPS),
         flag("onboarding_completed"), flag("player_detected"), flag("played"), flag("lyrics_shown"), flag("lyrics_window"),
         permission("automation"), permission("full-disk"), permission("accessibility"),
         oneOf(body.songs_played, FIRST_DAY_SONGS), oneOf(body.songs_not_found, FIRST_DAY_SONGS)).run();
  return json({ ok: true });
}

// 卡顿的归并键:最深那一帧(卡在什么上:等锁、等跨进程回复、画图……)+ 栈里前两个自家帧(谁在那儿等)。没采样的单独一组。
function hangSignature(stack) {
  if (!stack.length) return "(no stack)";
  const name = frameName;
  const own = stack.slice(1).filter((f) => f.image && OWN_IMAGE_RE.test(f.image)).slice(0, 2);
  return [stack[0], ...own].map(name).join(" | ").slice(0, 500);
}

function cleanFrames(v) {
  if (!Array.isArray(v)) return [];
  return v.slice(0, 12).map((f) => ({
    image: str(f && f.image, 80), symbol: str(f && f.symbol, 300), offset: int(f && f.offset, 0, 2 ** 40),
  }));
}

// 同一种崩溃的归并键:进程 + 异常类型 + 前三帧落在自家镜像里的符号;没有自家帧就跳过 abort / 断言 / 异常重抛这类
// 收尾帧再取前三帧(不跳的话不同崩溃都并成 `__pthread_kill | pthread_kill | abort`),再不行用终止原因。
// dyld 启动失败(缺库、签名)没有有用的帧,用终止原因第一句(`Library not loaded: …`)。
// 带异常调用栈的(未捕获的 Objective-C 异常)按异常调用栈取帧:故障线程那几帧每份都是 abort / 重抛。
const OWN_IMAGE_RE = /^(lyrimuse|lyrimuse-engine|collector|LyrimuseCore)/i;
// 归并键里的一帧:有符号用符号,有镜像名用「镜像+偏移」;两样都没有(落在没映射的地址上)写 `?`,
// 别写 `null+<地址>`:那是绝对地址,每次都不一样,同一族会被拆成好几组。
function frameName(f) {
  return f.symbol || (f.image ? `${f.image}+${f.offset}` : "?");
}
const TEARDOWN_IMAGE_RE = /^(libsystem_kernel|libsystem_pthread|libc\+\+abi|libobjc\.A)\.dylib$/;
const TEARDOWN_SYMBOL_RE = /^(abort|__abort|abort_with_payload|__assert_rtn|__cxa_(re)?throw|objc_exception_(re)?throw|_objc_terminate|.*precondition_failure|.*(_assertionFailure|_fatalErrorMessage))\b/;

function crashSignature(c) {
  const head = [c.process, c.exception_type || c.termination_namespace || "?"].join(" ");
  if (c.termination_namespace === "DYLD" && c.termination_reasons.length) {
    return `${head} :: ${c.termination_reasons[0]}`.slice(0, 500);
  }
  const pool = c.exception_frames.length ? c.exception_frames : c.frames;
  const own = pool.filter((f) => f.image && OWN_IMAGE_RE.test(f.image));
  const meaningful = pool.filter((f) => !TEARDOWN_IMAGE_RE.test(f.image || "") && !TEARDOWN_SYMBOL_RE.test(f.symbol || ""));
  const source = own.length ? own : (meaningful.length ? meaningful : pool);
  const picked = source.slice(0, 3).map(frameName);
  const tail = picked.length ? picked.join(" | ") : (c.termination_indicator || "no frames");
  return `${head} :: ${tail}`.slice(0, 500);
}

function machoUUID(v) {
  if (typeof v !== "string") return null;
  const up = v.toUpperCase();
  return MACHO_UUID_RE.test(up) && up !== "00000000-0000-0000-0000-000000000000" ? up : null;
}

async function crash(request, env) {
  const body = await readBody(request);
  if (!body || body === TOO_LARGE || body.v !== 1) return badBody(body);
  const installID = body.install_id;
  if (typeof installID !== "string" || !UUID_RE.test(installID)) return json({ error: "bad install_id" }, 400);
  if (typeof body.report_id !== "string" || !HEX16_RE.test(body.report_id)) return json({ error: "bad report_id" }, 400);
  const now = Date.now();
  // 崩溃超额跟 INGEST_LIMITER 一样回 503(15 章决策 102)。
  if (!(await quota(env, "crash", clientIP(request), now, MINUTE_MS, CRASHES_PER_IP_PER_MINUTE))) return rateLimited(503);
  const day = bjDay(now);
  const { n } = await env.DB.prepare(`SELECT COUNT(*) AS n FROM crashes WHERE install_id = ?1 AND day = ?2`)
    .bind(installID, day).first();
  if (n >= MAX_CRASHES_PER_INSTALL_DAY) return json({ ok: true, dropped: "daily limit" });
  const crashEnv = cleanEnv(body.env);
  // 长度上限跟 App 侧 Core Telemetry 的 crash*Limit 一致(短字段 80、终止标志 200、原因与符号 300、镜像名 80),两处一起改。
  const c = {
    process: body.process === "engine" ? "engine" : "app",
    // 报告自己记的版本;有些 .ips 不带(从推出了的磁盘映像里运行时),退回发报告时 App 的版本。
    app_version: str(body.app_version, 32) ?? crashEnv.app_version,
    os_version: str(body.os_version, 80), occurred_at: str(body.occurred_at, 40),
    exception_type: str(body.exception_type, 80), exception_signal: str(body.exception_signal, 80),
    termination_namespace: str(body.termination_namespace, 80), termination_indicator: str(body.termination_indicator, 200),
    termination_reasons: Array.isArray(body.termination_reasons)
      ? body.termination_reasons.slice(0, 3).map((r) => str(r, 300)).filter(Boolean) : [],
    frames: cleanFrames(body.frames),
    exception_frames: cleanFrames(body.exception_frames),
    // 调试深链 debug/crash 故意造的照存,统计不读(同 hang_events.simulated)。
    binary_uuid: machoUUID(body.binary_uuid), simulated: body.simulated === true ? 1 : null,
    open_windows: Array.isArray(body.open_windows)
      ? [...new Set(body.open_windows.filter((w) => CRASH_WINDOWS.includes(w)))].sort() : null,
    settings_page: oneOf(body.settings_page, HANG_SETTINGS_PAGES),
  };
  await env.DB.prepare(
    `INSERT OR IGNORE INTO crashes (install_id, report_id, received_at, day, process, app_version, os_version, occurred_at,
       exception_type, exception_signal, termination_namespace, termination_indicator, termination_reasons, frames,
       exception_frames, signature, env, binary_uuid, simulated, open_windows, settings_page)
     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, ?20, ?21)`
  ).bind(installID, body.report_id, now, day, c.process, c.app_version, c.os_version, c.occurred_at, c.exception_type,
         c.exception_signal, c.termination_namespace, c.termination_indicator, JSON.stringify(c.termination_reasons),
         JSON.stringify(c.frames), JSON.stringify(c.exception_frames), crashSignature(c), JSON.stringify(crashEnv),
         c.binary_uuid, c.simulated, c.open_windows && JSON.stringify(c.open_windows), c.settings_page).run();
  return json({ ok: true });
}

function authorized(request, env) {
  const header = request.headers.get("authorization") || "";
  const token = header.startsWith("Bearer ") ? header.slice(7) : "";
  const want = env.ADMIN_TOKEN || "";
  if (!want || token.length !== want.length) return false;
  let diff = 0;
  for (let i = 0; i < want.length; i++) diff |= token.charCodeAt(i) ^ want.charCodeAt(i);
  return diff === 0;
}

function countBy(rows, pick) {
  const out = {};
  for (const r of rows) {
    const values = pick(r);
    for (const v of Array.isArray(values) ? values : [values]) {
      const k = v == null || v === "" ? "(unknown)" : String(v);
      out[k] = (out[k] || 0) + 1;
    }
  }
  return Object.entries(out).sort((a, b) => b[1] - a[1]);
}

async function stats(request, env, url) {
  if (!authorized(request, env)) return json({ error: "unauthorized" }, 401);
  const days = clampDays(url.searchParams.get("days") || "30");
  const now = Date.now();
  const raw = await loadStatsRows(env.DB, earliestDay(now, [days]));
  return json(computeStats(raw, { days, now, includeExcluded: url.searchParams.get("include_excluded") === "1" }));
}

// 一次给出好几个窗口、含与不含自己的机器各一份(SecondBrain 面板每小时拉的就是这 2 × N 份):
// { windows: { "7": <同 /v1/stats>, … }, windows_all: { "7": <同 /v1/stats?include_excluded=1>, … } }。
async function statsBundle(request, env, url) {
  if (!authorized(request, env)) return json({ error: "unauthorized" }, 401);
  const list = [...new Set((url.searchParams.get("days") || "7,30,90,180").split(",").slice(0, 6).map(clampDays))];
  const now = Date.now();
  const raw = await loadStatsRows(env.DB, earliestDay(now, list));
  // 起点早于库里最早一天的几个窗口筛出的行完全相同,只算一份,换上各自的 window_days / since。
  const memo = new Map();
  const one = (days, includeExcluded) => {
    const since = windowSince(now, days);
    if (since > raw.dataStart) return computeStats(raw, { days, now, includeExcluded });
    if (!memo.has(includeExcluded)) memo.set(includeExcluded, computeStats(raw, { days, now, includeExcluded }));
    return { ...memo.get(includeExcluded), window_days: days, since };
  };
  const pick = (includeExcluded) => Object.fromEntries(list.map((days) => [String(days), one(days, includeExcluded)]));
  return json({ windows: pick(false), windows_all: pick(true) });
}

function clampDays(v) {
  return Math.min(Math.max(parseInt(v, 10) || 30, 1), 180);
}

function windowSince(now, days) {
  return bjDay(now - (days - 1) * DAY_MS);
}

// 要读到的最早一天:最长的窗口,且不晚于「近 7 天活跃」要的那天。
function earliestDay(now, list) {
  return windowSince(now, Math.max(7, ...list));
}

// 每张表按 since 只读一遍,各窗口、含不含自己的机器都在内存里从这一份算。D1 按扫过的行数计读取额度,
// 别改回每个数字各写一条 SQL:那样每份统计要把心跳表扫好几遍(见 14 章决策 187)。
// 窗口内的心跳只取算日活、卡顿与性能分档要的四列;整行(带 features 等大字段)只取每台最近的那一条。别改回整表 SELECT *:
// features 占心跳表的大半,整窗口读进 Worker 会把单次请求顶过 CPU / 内存上限、回 1102(见 14 章决策 322)。
// installs.last_day 跟心跳在同一批里写,等于这台最晚一条心跳的 day,所以按它联表取到的就是每台最近的那条。
// 联表写 CROSS JOIN:固定先扫 installs、按主键找心跳;写成 JOIN 时 SQLite 改从心跳表按 day 扫整个窗口,D1 读取行数翻几倍。
async function loadStatsRows(db, since) {
  const [heartbeats, latestBeats, installs, activity, crashes, hangEvents, excluded, firstDays] = await Promise.all([
    db.prepare(`SELECT day, install_id, app_version, arch FROM heartbeats WHERE day >= ?1 ORDER BY day`).bind(since).all(),
    db.prepare(`SELECT h.* FROM installs i CROSS JOIN heartbeats h ON h.day = i.last_day AND h.install_id = i.install_id
                WHERE i.last_day >= ?1`).bind(since).all(),
    db.prepare(`SELECT install_id, first_day, last_day, origin FROM installs`).all(),
    db.prepare(`SELECT day, install_id, players_played, hangs, throttled_hangs, actions, lyrics, languages, lyric_sources, performance,
                       lyrics_offsets, writeback
                FROM activity WHERE day >= ?1`)
      .bind(since).all(),
    db.prepare(`SELECT day, install_id, received_at, signature, process, exception_type, termination_indicator,
                       COALESCE(app_version, json_extract(env, '$.app_version')) AS app_version, frames,
                       termination_reasons, exception_frames, binary_uuid, open_windows, settings_page FROM crashes WHERE day >= ?1 AND simulated IS NOT 1`)
      .bind(since).all(),
    db.prepare(`SELECT day, install_id, app_version, duration, since_launch, since_wake, player, windows, thermal, stack, signature, received_at,
                       throttled, memory_pressure, pageins, main_cpu_ms, settings_page, binary_uuid, app_memory, other_threads,
                       since_unlock, display_asleep, settings_layouts, main_thread_state, main_thread_priority, watchdog_late_ms
                FROM hang_events WHERE day >= ?1 AND simulated IS NOT 1`).bind(since).all(),
    db.prepare(`SELECT install_id FROM excluded_installs`).all(),
    db.prepare(`SELECT * FROM first_day WHERE day >= ?1`).bind(since).all(),
  ]);
  // 每行标上安装的序号(ix,去重计数用)和是不是自己的机器(own),各份统计不再按字符串查集合。
  const excludedIDs = new Set(excluded.results.map((r) => r.install_id));
  const index = new Map();
  const mark = (r) => {
    let ix = index.get(r.install_id);
    if (ix === undefined) index.set(r.install_id, (ix = index.size));
    r.ix = ix;
    r.own = excludedIDs.has(r.install_id);
    return r;
  };
  heartbeats.results.forEach(mark);
  installs.results.forEach(mark);
  crashes.results.forEach(mark);
  const originByIx = new Map(installs.results.map((r) => [r.ix, r.origin ?? null]));
  // 每台机器最近的那条心跳:窗口一直开到今天,所以窗口内最近的一条就是它(只要它落在窗口里)。
  const lastBeatDay = new Map();
  for (const h of heartbeats.results) {
    const cur = lastBeatDay.get(h.ix);
    if (cur === undefined || h.day > cur) lastBeatDay.set(h.ix, h.day);
  }
  const latest = latestBeats.results.map(mark).map((r) => ({ ...r, features: safeJSON(r.features, {}) }));
  // JSON 列在这里解析一次,一次请求要算好几份统计,别在每份里再解析。整理后的活动行常驻到请求结束,一行一个对象,
  // 别再给每行加数组、拆键之类的派生对象:行数上万,多出来的小对象直接顶内存上限(见 14 章决策 322)。
  const parsedActivity = activity.results.map(mark).map((a) => ({
    ix: a.ix, own: a.own, day: a.day, hangs: a.hangs || 0,
    throttled_hangs: Math.min(a.throttled_hangs || 0, a.hangs || 0), throttle_split: a.throttled_hangs != null,
    players_played: safeJSON(a.players_played, []),
    actions: safeJSON(a.actions, {}), lyrics: safeJSON(a.lyrics, {}), languages: safeJSON(a.languages, {}),
    lyric_sources: a.lyric_sources == null ? null : safeJSON(a.lyric_sources, {}),
    performance: a.performance == null ? null : safeJSON(a.performance, null),
    lyrics_offsets: a.lyrics_offsets == null ? null : safeJSON(a.lyrics_offsets, {}),
    writeback: a.writeback == null ? null : safeJSON(a.writeback, {}),
    perf_version: null,
    perf_slots: null,
  }));
  // 同一台同一天的心跳与活动互相挂上(h.act / a.beat),卡顿与性能分档每份统计不再按字符串键建表去找。
  const beatOf = new Map(heartbeats.results.map((h) => [h.ix + "|" + h.day, h]));
  for (const a of parsedActivity) {
    const h = beatOf.get(a.ix + "|" + a.day);
    a.beat = h || null;
    if (h) h.act = a;
  }
  markPerformanceVersions(heartbeats.results, index.size);
  const parsedHangs = hangEvents.results.map(mark).map((h) => ({ ...h, windows: safeJSON(h.windows, []), stack: safeJSON(h.stack, []),
                                                                    throttled: safeJSON(h.throttled, []) }));
  const lastDayByIx = new Map(installs.results.map((r) => [r.ix, r.last_day ?? null]));
  const parsedFirstDays = firstDays.results.map(mark).map((r) => ({ ...r, last_day: lastDayByIx.get(r.ix) ?? null }));
  // 读到的各行里最早的一天(装机日按 installs.first_day):窗口起点不晚于它时,窗口筛不掉任何一行。
  let dataStart = "9999-12-31";
  for (const list of [heartbeats.results, activity.results, crashes.results, hangEvents.results, firstDays.results]) {
    for (const r of list) if (r.day < dataStart) dataStart = r.day;
  }
  for (const r of installs.results) if (r.first_day < dataStart) dataStart = r.first_day;
  return { heartbeats: heartbeats.results, latest, installs: installs.results, activity: parsedActivity,
           crashes: crashes.results, hangEvents: parsedHangs, excluded: excludedIDs, installCount: index.size, originByIx, lastBeatDay,
           firstDays: parsedFirstDays, dataStart };
}

function countRows(rows, key) {
  const out = new Map();
  for (const r of rows) {
    const k = key(r);
    out.set(k, (out.get(k) || 0) + 1);
  }
  return out;
}

function byText(a, b) {
  return a < b ? -1 : a > b ? 1 : 0;
}

// 崩溃表、卡顿位置表各列多少类;次数相同按最近一次排在前,截掉的类数随表返回(crashes_omitted / hotspots_omitted),页面注明。
const TOP_GROUPS = 50;

function crashGroups(crashes) {
  const groups = new Map();
  for (const c of crashes) {
    let g = groups.get(c.signature);
    if (!g) groups.set(c.signature, (g = { n: 0, ids: new Set(), versions: new Set(), last: c, list: [] }));
    g.n += 1;
    g.list.push(c);
    g.ids.add(c.ix);
    if (c.app_version) g.versions.add(c.app_version);
    if (c.received_at > g.last.received_at) g.last = c;
  }
  return [...groups.entries()].map(([signature, g]) => ({
    signature, process: g.last.process, exception_type: g.last.exception_type, termination_indicator: g.last.termination_indicator,
    n: g.n, installs: g.ids.size, versions: [...g.versions].join(","), last_at: g.last.received_at,
    frames: g.last.frames, reasons: g.last.termination_reasons, exception_frames: g.last.exception_frames,
    ...binaryUUIDCounts(g.list), ...crashWindowCounts(g.list),
  })).sort((a, b) => b.n - a.n || b.last_at - a.last_at);
}

// 一类崩溃发生时开着哪几种窗口、设置窗口停在哪一页,各几次(一次崩溃开着几种就各算一次)。没带的(旧版 App、没有记录)
// 归 (not reported),一扇没开归 (none),设置窗口没开归 (settings closed)。
function crashWindowCounts(list) {
  const rows = list.map((c) => ({ page: c.settings_page, windows: c.open_windows == null ? null : safeJSON(c.open_windows, null) }));
  return {
    open_windows: countBy(rows, (c) => (!c.windows ? "(not reported)" : c.windows.length ? c.windows : "(none)")),
    settings_page: countBy(rows, (c) => c.page || (c.windows && !c.windows.includes("settings") ? "(settings closed)" : "(not reported)")),
  };
}

// 一类崩溃 / 卡顿里主程序 UUID 各几次(最多 10 种,多的在前)与没带 UUID 的次数(1.15 之前的 App 不报):
// 拿官方发版包的清单比,分出官方构建和同 bundle id 的自编 / 分叉构建,见 14 章决策 250。
function binaryUUIDCounts(list) {
  const uuids = new Map();
  let noUUID = 0;
  for (const r of list) {
    if (r.binary_uuid) uuids.set(r.binary_uuid, (uuids.get(r.binary_uuid) || 0) + 1);
    else noUUID += 1;
  }
  return { binary_uuids: [...uuids.entries()].sort((a, b) => b[1] - a[1] || byText(a[0], b[0])).slice(0, 10), no_uuid: noUUID };
}

// 歌词来源的键「源:档位[:来处]」拆开的结果按键缓存,键的种类只有几百个。
const LYRIC_SOURCE_KEY_PARTS = new Map();
function lyricSourceKey(k) {
  let parts = LYRIC_SOURCE_KEY_PARTS.get(k);
  if (!parts) LYRIC_SOURCE_KEY_PARTS.set(k, (parts = k.split(":")));
  return parts;
}

function distinct(rows, size) {
  const seen = new Uint8Array(size);
  let n = 0;
  for (const r of rows) if (!seen[r.ix]) { seen[r.ix] = 1; n += 1; }
  return n;
}

// 没找到歌词的原因(窗口内首数之和)。只数报了原因的那些机器日:songs 是它们全部没找到的首数,三种之和可以小于它(判不出原因的)。
// 旧版 App 不报原因,那些机器日的 none 不进来;一首都没有判出原因的机器日同样不进来。
function lyricsMissStats(activity) {
  const totals = Object.fromEntries(LYRICS_MISSES.map((k) => [k, 0]));
  let reports = 0, songs = 0;
  for (const { lyrics } of activity) {
    if (!LYRICS_MISSES.some((k) => lyrics[k])) continue;
    reports += 1;
    songs += lyrics.none || 0;
    for (const k of LYRICS_MISSES) totals[k] += lyrics[k] || 0;
  }
  return { reports, songs, reasons: LYRICS_MISSES.map((k) => ({ reason: k.slice("none:".length), songs: totals[k] })) };
}

function lyricSourcesOffStats(rows) {
  const reported = rows.map((r) => r.features.lyrics_sources_off).filter(Array.isArray);
  return {
    reports: reported.length, installs: reported.filter((off) => off.length > 0).length,
    sources: countBy(reported, (off) => off),
  };
}

function computeStats(raw, { days, now, includeExcluded }) {
  const since = windowSince(now, days);
  const since7 = windowSince(now, 7);
  // excluded_installs 里的安装(作者自己的机器、测试机)默认不进任何统计;原始数据照存,删掉那一行就恢复统计。
  // include_excluded=1 时连它们一起算(SecondBrain 面板遥测页的「含我们自己的机器」开关)。
  const kept = (r) => includeExcluded || !r.own;
  const inWindow = (r) => r.day >= since && kept(r);
  const beats = raw.heartbeats.filter(inWindow);
  const daily = { results: [...countRows(beats, (r) => r.day)].sort((a, b) => byText(a[0], b[0])).map(([day, n]) => ({ day, n })) };
  const newInstalls = raw.installs.filter((r) => r.first_day >= since && kept(r));
  const fresh = { results: [...countRows(newInstalls, (r) => r.first_day)].sort((a, b) => byText(a[0], b[0])).map(([day, n]) => ({ day, n })) };
  const freshByOrigin = { results: [...countRows(newInstalls, (r) => JSON.stringify([r.first_day, r.origin ?? null]))]
    .map(([k, n]) => { const [day, origin] = JSON.parse(k); return { day, origin, n }; })
    .sort((a, b) => byText(a.day, b.day) || byText(a.origin ?? "", b.origin ?? "")) };
  const totals = {
    installs: raw.installs.filter(kept).length,
    active7: distinct(raw.heartbeats.filter((r) => r.day >= since7 && kept(r)), raw.installCount),
    active_window: distinct(beats, raw.installCount),
    excluded: raw.excluded.size,
  };
  const latest = { results: raw.latest.filter(inWindow) };
  const activity = { results: raw.activity.filter(inWindow) };
  const allCrashGroups = crashGroups(raw.crashes.filter(inWindow));
  const crashes = { results: allCrashGroups.slice(0, TOP_GROUPS) };
  const hangEvents = { results: raw.hangEvents.filter(inWindow) };
  const rows = latest.results;
  const featureFlags = ["translation", "romanization", "machine_translation", "show_in_dock", "launch_at_login", "beta_updates"];
  const playedByInstall = {};
  let hangs = 0, throttledHangs = 0;
  const installsWithHangs = new Set(), installsWithAnyHangs = new Set();
  const actionTotals = {}, actionInstalls = {};
  const lyricsTotals = {}, languageTotals = {}, lyricsByDay = {};
  const lyricSourceTotals = {}, lyricSourceInstalls = {};
  let lyricSourceReports = 0;
  for (const a of activity.results) {
    const lyrics = a.lyrics;
    if (Object.keys(lyrics).length > 0) {
      const d = (lyricsByDay[a.day] ||= { day: a.day, installs: 0, ...Object.fromEntries(LYRICS_RESULTS.map((k) => [k, 0])) });
      d.installs += 1;
      for (const [k, n] of Object.entries(lyrics)) {
        lyricsTotals[k] = (lyricsTotals[k] || 0) + n;
        if (k in d) d[k] += n;
      }
    }
    for (const [k, n] of Object.entries(a.languages)) languageTotals[k] = (languageTotals[k] || 0) + n;
    if (a.lyric_sources) {
      lyricSourceReports += 1;
      for (const [k, n] of Object.entries(a.lyric_sources)) {
        const [source, result, origin] = lyricSourceKey(k);
        const t = (lyricSourceTotals[source] ||= Object.fromEntries([...LYRIC_SOURCE_RESULTS, ...LYRIC_SOURCE_ORIGINS].map((r) => [r, 0])));
        if (origin === undefined) { if (LYRIC_SOURCE_RESULTS.includes(result)) t[result] += n; } else if (LYRIC_SOURCE_ORIGINS.includes(origin)) t[origin] += n;
        (lyricSourceInstalls[source] ||= new Set()).add(a.ix);
      }
    }
    for (const p of a.players_played) (playedByInstall[p] ||= new Set()).add(a.ix);
    hangs += a.hangs - a.throttled_hangs;
    throttledHangs += a.throttled_hangs;
    if (a.hangs > a.throttled_hangs) installsWithHangs.add(a.ix);
    if (a.hangs > 0) installsWithAnyHangs.add(a.ix);
    for (const [k, n] of Object.entries(a.actions)) {
      actionTotals[k] = (actionTotals[k] || 0) + n;
      (actionInstalls[k] ||= new Set()).add(a.ix);
    }
  }
  return {
    window_days: days,
    since,
    include_excluded: includeExcluded,
    totals: { installs: totals.installs, active_7d: totals.active7, active_window: totals.active_window, excluded: totals.excluded },
    daily_active: daily.results,
    new_installs: fresh.results,
    // origin: new = 新下载,existing = 老用户升级后第一次上报,null = 还没报过(旧版本或判不出)
    new_installs_by_origin: freshByOrigin.results,
    breakdown: {
      app_version: countBy(rows, (r) => r.app_version),
      os_version: countBy(rows, (r) => (r.os_version || "").split(".")[0]),
      arch: countBy(rows, (r) => r.arch),
      ui_language: countBy(rows, (r) => r.ui_language),
      // 界面语言是跟随系统还是在设置里手动选的:看改过默认值的设置项里有没有 appLanguage(默认「跟随系统」)。
      // 那份名单跟 install_method 是同一版 App 开始报的,没有 install_method 的旧版本判不出,记成 (unknown)。
      ui_language_source: countBy(rows, uiLanguageSource),
      ui_language_system: countBy(rows.filter((r) => uiLanguageSource(r) === "system"), (r) => r.ui_language),
      ui_language_manual: countBy(rows.filter((r) => uiLanguageSource(r) === "manual"), (r) => r.ui_language),
      system_language: countBy(rows, (r) => r.system_language),
      system_region: countBy(rows, (r) => r.system_region),
      // 机型标识(hw.model);旧版 App 不报,记成 (unknown)。
      hw_model: countBy(rows, (r) => r.hw_model),
      country: countBy(rows, (r) => r.country),
      surfaces: countBy(rows, (r) => r.features.surfaces || []),
      players_selected: countBy(rows, (r) => r.features.players_selected || []),
      accounts: countBy(rows, (r) => r.features.accounts || []),
      trusted_players: countBy(rows, (r) => r.features.trusted_players || []),
      web_platforms: countBy(rows, (r) => r.features.web_platforms || []),
      lyrics_source_mode: countBy(rows, (r) => r.features.lyrics_source_mode),
      // 下面三项只算报了这一项的机器(旧版本不发,记成 (unknown) 的也在里面)。
      install_method: countBy(rows, (r) => r.features.install_method),
      settings_changed: countBy(rows, (r) => (r.features.settings_changed || []).filter((k) => !STATE_NOT_PREFERENCE_SETTINGS.has(k))),
      permissions_missing: countBy(rows, (r) => r.features.permissions_missing || []),
      // 歌词引擎服务开没开:on / off,判不出的旧版本记成 (unknown)。从 settings_changed 里的 engineServiceEnabled 取。
      engine_service: countBy(rows, engineServiceState),
      // 逐字歌词格式:主格式(旧版本记成 (unknown))与勾选的全部(多选计数)。默认值分两种:1.12.0 起新装的是 TTML,
      // 更早装的老用户是 YRC,所以主格式再按这台是新下载还是老用户升级(installs.origin)各数一份,判不出的不进这两份。
      lyrics_word_format: countBy(rows, primaryWordFormat),
      lyrics_word_formats: countBy(rows, (r) => r.features.lyrics_word_formats || []),
      lyrics_word_format_new: countBy(rows.filter((r) => primaryWordFormat(r) && raw.originByIx.get(r.ix) === "new"), primaryWordFormat),
      lyrics_word_format_existing: countBy(rows.filter((r) => primaryWordFormat(r) && raw.originByIx.get(r.ix) === "existing"),
                                           primaryWordFormat),
      flags: featureFlags.map((k) => [k, rows.filter((r) => r.features[k] === true).length]),
    },
    players_played: Object.entries(playedByInstall).map(([k, v]) => [k, v.size]).sort((a, b) => b[1] - a[1]),
    // detailed:带了概况的那几次(新版本才有,每台每天最多 3 + 1 次);context 是这几次的情况分布,hotspots 按卡住的位置归并。
    // hangs 不算停顿期间主线程被系统压着(锁屏、App Nap)的那些,hangs_all 连它们一起算;throttled 是窗口内被压着的次数
    // (两份一样)。旧版 App 不报这一项,它们的卡顿全算没被压着。
    hangs: { total: hangs, installs: installsWithHangs.size, throttled: throttledHangs,
             ...hangSummary(hangEvents.results.filter((h) => !h.throttled.length)) },
    hangs_all: { total: hangs + throttledHangs, installs: installsWithAnyHangs.size, throttled: throttledHangs,
                 ...hangSummary(hangEvents.results, true) },
    // 有卡顿的机器日占比,整体和按版本、按芯片、按版本再分芯片各一份,口径见 hangDayStats。
    hang_days: hangDayStats(beats, raw.lastBeatDay),
    // App 与引擎每天的内存峰值、每小时 CPU 秒数的分档,口径见 performanceStats。
    performance: performanceStats(activity.results),
    // 各播放器上歌词时间轴偏移的分档,口径见 lyricsOffsetStats。
    lyrics_offsets: lyricsOffsetStats(activity.results),
    // 歌词写回(自动 / 手动)的结论与原因,口径见 writebackStats。
    writeback: writebackStats(activity.results),
    // 新装机器装机当天的小结,按后来有没有再来分组,口径见 firstDayStats。
    first_day: firstDayStats(raw.firstDays.filter(inWindow), now),
    // 每个动作:窗口内一共几次、几台机器做过。
    actions: ACTIONS.map((k) => ({ action: k, total: actionTotals[k] || 0, installs: actionInstalls[k] ? actionInstalls[k].size : 0 })),
    // 放过的歌各拿到哪档歌词、各是什么语言(窗口内首数之和;同一首一台机器一天只算一次)。lyrics_daily 每天一行,installs 是报了的机器数。
    lyrics: LYRICS_RESULTS.map((k) => ({ result: k, songs: lyricsTotals[k] || 0 })),
    // 没找到歌词的原因,口径见 lyricsMissStats。
    lyrics_misses: lyricsMissStats(activity.results),
    // 关掉了哪些内置歌词源:按每台窗口内最近那条心跳算;reports 是报了这一项的台数(旧版 App 不报),sources 每个源几台关着。
    lyrics_sources_off: lyricSourcesOffStats(rows),
    languages: SONG_LANGUAGES.map((k) => ({ language: k, songs: languageTotals[k] || 0 })),
    lyrics_daily: Object.values(lyricsByDay).sort((a, b) => (a.day < b.day ? -1 : 1)),
    // 逐字 / 逐行 / 纯文本的歌显示的那份各来自哪个源(窗口内首数之和,同一首一台机器一天只算一次),songs 是三档之和,
    // local / net 是其中报了正文读自本机 / 联网取的首数(旧版 App 不报,两者之和可以小于 songs),
    // installs 是记到过这个源的机器数,按 songs 从多到少;reports 是报了这一项的机器日数(旧版 App 不报,不算进来)。
    lyric_sources: {
      reports: lyricSourceReports,
      sources: Object.entries(lyricSourceTotals)
        .map(([source, t]) => ({ source, ...t, songs: LYRIC_SOURCE_RESULTS.reduce((n, r) => n + t[r], 0),
                                 installs: lyricSourceInstalls[source].size }))
        .sort((a, b) => b.songs - a.songs || byText(a.source, b.source)),
    },
    // 多选一设置各取值的台数:按每台窗口内最近那条心跳算,一台只算一次;reports 是这条心跳报了 setting_values 的台数
    // (旧版 App 不报,不算进来)。每个设置列出名单里的全部取值(0 台也列),按台数从多到少,同数按名单顺序。
    setting_values: settingValueStats(rows),
    // 软件更新的现状:按每台窗口内最近那条心跳算,一台只算一次,按版本分开列(面板挑出比最新正式版旧的那几版,看没升级的
    // 卡在哪一步);reports 是报了这一项的台数(旧版 App 不报,不算进来)。
    update_status: updateStatusStats(rows),
    // 内建屏刘海几何按机型分:按每台窗口内最近那条心跳算,一台只算一次;reports 是报了机型的台数(旧版 App 不报,不算进来)。
    // 每个机型列出台数、其中报了刘海的台数、各种尺寸组合(shapes)和刘海附近的窗口(windows,一台里同样的窗口只算一次)各几台。
    notch_by_model: notchByModel(rows),
    machines: rows.length,
    crashes_omitted: allCrashGroups.length - crashes.results.length,
    crashes: crashes.results.map(({ versions, ...c }) => {
      const sorted = (versions || "").split(",").filter(Boolean).sort(compareVersions);
      return { ...c, min_version: sorted[0] || null, max_version: sorted[sorted.length - 1] || null,
               frames: safeJSON(c.frames, []), exception_frames: safeJSON(c.exception_frames, []), reasons: safeJSON(c.reasons, []) };
    }),
  };
}

function notchByModel(rows) {
  const models = new Map();
  let reports = 0;
  for (const r of rows) {
    if (!r.hw_model) continue;
    reports += 1;
    const m = models.get(r.hw_model) || { model: r.hw_model, installs: 0, notched: 0, shapes: new Map(), windows: new Map() };
    models.set(r.hw_model, m);
    m.installs += 1;
    const n = r.notch == null ? null : safeJSON(r.notch, null);
    if (!n) continue;
    m.notched += 1;
    const shape = [n.safe_top, n.aux_left, n.aux_right, n.width, n.height, n.touch].map((v) => v ?? "-").join("|");
    m.shapes.set(shape, (m.shapes.get(shape) || 0) + 1);
    const seen = new Set((n.windows || []).map((w) => [w.process || "(other)", w.layer, w.w, w.h, w.y, w.on ? 1 : 0].join("|")));
    for (const k of seen) m.windows.set(k, (m.windows.get(k) || 0) + 1);
  }
  const num = (v) => (v === "-" ? null : Number(v));
  return {
    reports,
    models: [...models.values()].sort((a, b) => b.installs - a.installs || byText(a.model, b.model)).map((m) => ({
      model: m.model, installs: m.installs, notched: m.notched,
      shapes: [...m.shapes.entries()].sort((a, b) => b[1] - a[1]).map(([k, installs]) => {
        const [safe_top, aux_left, aux_right, width, height, touch] = k.split("|").map(num);
        return { safe_top, aux_left, aux_right, width, height, touch, installs };
      }),
      windows: [...m.windows.entries()].sort((a, b) => b[1] - a[1]).slice(0, 20).map(([k, installs]) => {
        const [process, layer, w, h, y, on] = k.split("|");
        return { process, layer: Number(layer), w: Number(w), h: Number(h), y: Number(y), on: on === "1", installs };
      }),
    })),
  };
}

function settingValueStats(rows) {
  const { reports, counts } = countSettingValues(rows.map((r) => r.features), SETTING_CHOICES, ICON_ARTWORK);
  const settings = [...counts].map(([setting, c]) => {
    const values = [...c.entries()].sort((a, b) => b[1] - a[1]);
    return { setting, n: values.reduce((n, [, k]) => n + k, 0), values };
  });
  return { reports, settings };
}

// 一台机器停在升级的哪一步(先判先得):装在磁盘映像 / 被系统隔离转移的位置;已下好、等着装;没开自动检查;上次检查出错;
// 查到了新版但没开自动下载 / 开着但还没下好;系统太旧装不了;查过说已是最新;还没查过(或结果是这一版开始记之前的)。
function updateStage(u) {
  if (u.location === "translocated" || u.location === "volume") return "location";
  if (u.pending && u.pending !== "none") return "waiting_install";
  if (u.auto_check === false) return "auto_check_off";
  if ((u.last_check || "").startsWith("error_")) return "check_error";
  if (u.last_check === "available") return u.auto_download === false ? "download_off" : "not_downloaded";
  if (u.last_check === "os_too_old") return "os_too_old";
  if (u.last_check === "up_to_date") return "up_to_date";
  return "not_checked";
}

function updateStatusStats(rows) {
  const reported = rows.filter((r) => r.features.update && typeof r.features.update === "object");
  const fields = { stage: UPDATE_STAGES, auto_check: [true, false], auto_download: [true, false], pending: UPDATE_PENDING,
                   last_check: UPDATE_LAST_CHECK, location: UPDATE_LOCATIONS, uptime: UPDATE_UPTIME,
                   source: UPDATE_SOURCES, source_setting: UPDATE_SOURCE_SETTINGS, download_source: UPDATE_SOURCES };
  const byVersion = new Map();
  for (const r of reported) {
    const v = r.app_version || "(unknown)";
    let g = byVersion.get(v);
    if (!g) {
      g = { app_version: v, n: 0, ...Object.fromEntries(Object.entries(fields).map(([k, list]) => [k, new Map(list.map((x) => [x, 0]))])) };
      byVersion.set(v, g);
    }
    g.n += 1;
    const u = { ...r.features.update, stage: updateStage(r.features.update) };
    for (const k of Object.keys(fields)) if (g[k].has(u[k])) g[k].set(u[k], g[k].get(u[k]) + 1);
  }
  const versions = [...byVersion.values()].sort((a, b) => compareVersions(b.app_version, a.app_version))
    .map((g) => ({ ...g, ...Object.fromEntries(Object.keys(fields).map((k) => [k, [...g[k].entries()]])) }));
  return { reports: reported.length, versions };
}

// 有卡顿的机器日(14 章决策 309)。分母 days 是窗口内有心跳、而且这台后来又来过心跳的机器日:那天的活动随下一条心跳
// 报上来,一台机器最后一条心跳那天的活动还没到,不算。那天没有活动行的算没卡(App 那天什么都没记)。版本、芯片取那天的心跳。
// hang_days / throttled_days / any_days:不含锁屏和节流的卡顿、锁屏或节流期间的卡顿、两样任一的机器日数;
// hangs / throttled / hangs_all 是对应的次数,每台每天最多计 HANG_DAY_CAP 次;*_machines 是这几类涉及的台数。
// reported 是其中有活动行的机器日,unsplit 是活动没分出锁屏和节流的(旧版 App),它们的卡顿全记在不含节流那一栏。
function hangDayStats(beats, lastBeatDay) {
  const total = hangDayGroup(), versions = new Map(), arches = new Map();
  for (const h of beats) {
    if (!(h.day < lastBeatDay.get(h.ix))) continue;
    const a = h.act;
    const version = h.app_version || "(unknown)", arch = h.arch || "(unknown)";
    let v = versions.get(version);
    if (!v) versions.set(version, (v = { g: hangDayGroup(), arch: new Map() }));
    let va = v.arch.get(arch);
    if (!va) v.arch.set(arch, (va = hangDayGroup()));
    let ag = arches.get(arch);
    if (!ag) arches.set(arch, (ag = hangDayGroup()));
    for (const g of [total, v.g, va, ag]) addHangDay(g, h.ix, a);
  }
  const rows = (m, key) => [...m].map(([k, g]) => ({ [key]: k, ...hangDayRow(g) })).sort((x, y) => y.days - x.days || byText(x[key], y[key]));
  return {
    cap: HANG_DAY_CAP, ...hangDayRow(total),
    by_version: [...versions].sort((x, y) => compareVersions(y[0], x[0]))
      .map(([version, v]) => ({ version, ...hangDayRow(v.g), arch: rows(v.arch, "arch") })),
    by_arch: rows(arches, "arch"),
  };
}

// 给带性能分档的活动定版本,写进 a.perf_version。heartbeats 要按 day 升序:从后往前走一遍,next 里就是每台的下一条心跳版本。
function markPerformanceVersions(heartbeats, size) {
  const known = new Map();
  const reports = (v) => {
    if (!v) return false;
    let r = known.get(v);
    if (r === undefined) known.set(v, (r = compareVersions(v, PERF_MIN_VERSION) >= 0));
    return r;
  };
  const next = new Array(size);
  for (let i = heartbeats.length - 1; i >= 0; i--) {
    const h = heartbeats[i];
    if (h.act && h.act.performance) h.act.perf_version = performanceVersion(h.app_version, next[h.ix], reports);
    next[h.ix] = h.app_version;
  }
}

// 活动不带版本,只知道当天那条心跳(own)和之后把它带上来的那条(next)各是哪一版;reports(v) 是这一版报不报性能分档。
// 两条同一版,或没有下一条:归 own。own 还不报、next 报:是当天升级后的新版记的,归 next。两版都报:一天的峰值和 CPU 是两版
// 合在一起的,拆不开,归 (upgrade day)。own 不报、next 也不报(版本号没改的自编包)或没有 next:归 (unknown)。见 14 章决策 354。
function performanceVersion(own, next, reports) {
  if (!reports(own)) return reports(next) ? next : "(unknown)";
  return next && next !== own ? "(upgrade day)" : own;
}

// 性能分档(14 章决策 310):窗口内报了 performance 的机器日,每项按名单顺序列出各档的机器日数(0 也列),
// 整体、按版本(performanceVersion)、按那天心跳的芯片各一份。days 是报了这一项的机器日数(旧版 App 不报,不算进来;某一项还没有,如当天醒着
// 不到 10 分钟没有 CPU 分档,那一项不计)。整体和按芯片另有 cpu_by_window:窗口可见时长的档 × App CPU 的档,
// 每格是机器日数,两项都报了的才计。
function performanceStats(activity) {
  // 版本 → 芯片 → 一排计数(PERF_LAYOUT 的格子),整体、按版本、按芯片都从它加出来。
  const groups = new Map();
  for (const a of activity) {
    if (!a.performance || typeof a.performance !== "object") continue;
    const version = a.perf_version || "(unknown)", arch = (a.beat && a.beat.arch) || "(unknown)";
    let arches = groups.get(version);
    if (!arches) groups.set(version, (arches = new Map()));
    let counts = arches.get(arch);
    if (!counts) arches.set(arch, (counts = new Int32Array(PERF_LAYOUT.size)));
    for (const slot of (a.perf_slots ??= perfSlots(a.performance))) counts[slot] += 1;
  }
  const sum = (list) => list.reduce((t, c) => { for (let i = 0; i < t.length; i++) t[i] += c[i]; return t; }, new Int32Array(PERF_LAYOUT.size));
  const row = (c) => ({ days: c[0], ...Object.fromEntries(Object.entries(PERF_FIELDS).map(([k, list]) => [k, list.map((b, i) => [b, c[PERF_LAYOUT.field[k] + i]])])) });
  const crossed = (c) => ({ ...row(c), cpu_by_window: Object.fromEntries(Object.entries(PERF_LAYOUT.cross).map(([k, at]) =>
    [k, PERF_WINDOW.map((b, w) => [b, PERF_CPU.map((_, i) => c[at + w * PERF_CPU.length + i])])])) });
  const versions = [...groups].map(([version, arches]) => [version, sum([...arches.values()])]);
  const arches = [...new Set([...groups.values()].flatMap((m) => [...m.keys()]))]
    .map((arch) => [arch, sum([...groups.values()].filter((m) => m.has(arch)).map((m) => m.get(arch)))]);
  return {
    ...crossed(sum(versions.map(([, c]) => c))),
    by_version: versions.sort((x, y) => compareVersions(y[0], x[0])).map(([version, c]) => ({ version, ...row(c) })),
    by_arch: arches.sort((x, y) => y[1][0] - x[1][0] || byText(x[0], y[0])).map(([arch, c]) => ({ arch, ...crossed(c) })),
  };
}

// performanceStats 的计数排成一排:第 0 格是机器日数,接着每个字段各档一格(field 是起点),再是每扇窗的「可见时长 × App CPU」
// (cross 是起点,按时长一行、行里按 PERF_CPU 的顺序)。
const PERF_LAYOUT = (() => {
  const layout = { field: {}, cross: {}, size: 1 };
  for (const [k, list] of Object.entries(PERF_FIELDS)) { layout.field[k] = layout.size; layout.size += list.length; }
  for (const k of Object.keys(PERF_FIELDS).filter((k) => PERF_FIELDS[k] === PERF_WINDOW)) {
    layout.cross[k] = layout.size;
    layout.size += PERF_WINDOW.length * PERF_CPU.length;
  }
  return layout;
})();

// 一份性能分档各记在哪几格。同一条活动在合并接口的几个窗口里都要算,只解析一次、记在 a.perf_slots 上:每台每天都带这一项时,
// 逐窗口按键查表要好几百毫秒。时长和 CPU 两项都有的才进交叉表。
function perfSlots(p) {
  const slots = [0], at = {};
  for (const [k, list] of Object.entries(PERF_FIELDS)) {
    at[k] = list.indexOf(p[k]);
    if (at[k] >= 0) slots.push(PERF_LAYOUT.field[k] + at[k]);
  }
  if (at.app_cpu >= 0) for (const [k, start] of Object.entries(PERF_LAYOUT.cross)) {
    if (at[k] >= 0) slots.push(start + at[k] * PERF_CPU.length + at.app_cpu);
  }
  return slots;
}

// 歌词时间轴偏移(14 章决策 311):窗口内报了 lyrics_offsets 的机器日(reports,旧版 App 不报、不算进来),按播放器各一行:days 是记到这个
// 播放器的机器日数,installs 台数,songs 首数(显示过带时间轴歌词的,同一首一台一天一次),adjusted_installs 有过手调(manual)的台数,
// counts 是各键之和(键同 OFFSET_KEYS,只列非 0 的)。按 songs 从多到少。
function lyricsOffsetStats(activity) {
  let reports = 0;
  const players = new Map();
  for (const a of activity) {
    const o = a.lyrics_offsets;
    if (!o || typeof o !== "object") continue;
    reports += 1;
    for (const [player, c] of Object.entries(o)) {
      if (!c || typeof c !== "object") continue;
      let p = players.get(player);
      if (!p) players.set(player, (p = { days: 0, installs: new Set(), adjusted: new Set(), counts: {} }));
      p.days += 1;
      p.installs.add(a.ix);
      for (const [k, n] of Object.entries(c)) {
        if (!OFFSET_KEYS.includes(k) || typeof n !== "number") continue;
        p.counts[k] = (p.counts[k] || 0) + n;
        if (k.startsWith("manual:")) p.adjusted.add(a.ix);
      }
    }
  }
  return {
    reports,
    players: [...players]
      .map(([player, p]) => ({ player, days: p.days, installs: p.installs.size, songs: p.counts.songs || 0,
                               adjusted_installs: p.adjusted.size, counts: p.counts }))
      .sort((x, y) => y.songs - x.songs || byText(x.player, y.player)),
  };
}

// 歌词写回(14 章决策 319):窗口内报了 writeback 的机器日(reports,旧版 App 不报、不算进来),按方式(auto / manual)各一份:days 是
// 有这种写回计数的机器日数,installs 台数,counts 是各键之和,installs_by_key 是每个键有几台记到过(键同 WRITEBACK_KEYS,只列非 0 的)。
// formats 是按文件后缀分的那一层:「结论:原因」→ 后缀 → { count, installs },只列非 0 的;不进 counts、installs_by_key。旧版 App 不报
// 后缀,一个原因的次数减去它各后缀之和就是没报后缀的。
function writebackStats(activity) {
  let reports = 0;
  const modes = new Map(WRITEBACK_MODES.map((m) => [m, { days: 0, installs: new Set(), counts: {}, byKey: new Map(), formats: new Map() }]));
  for (const a of activity) {
    const w = a.writeback;
    if (!w || typeof w !== "object") continue;
    reports += 1;
    for (const [mode, m] of modes) {
      const c = w[mode];
      if (!c || typeof c !== "object") continue;
      let any = false;
      for (const [k, n] of Object.entries(c)) {
        if (typeof n !== "number" || n <= 0) continue;
        if (WRITEBACK_FORMAT_KEYS.has(k)) {
          const f = m.formats.get(k) || { count: 0, installs: new Set() };
          f.count += n;
          f.installs.add(a.ix);
          m.formats.set(k, f);
          continue;
        }
        if (!WRITEBACK_KEYS.includes(k)) continue;
        any = true;
        m.counts[k] = (m.counts[k] || 0) + n;
        if (!m.byKey.has(k)) m.byKey.set(k, new Set());
        m.byKey.get(k).add(a.ix);
      }
      if (!any) continue;
      m.days += 1;
      m.installs.add(a.ix);
    }
  }
  return {
    reports,
    modes: Object.fromEntries([...modes].map(([mode, m]) => [mode, {
      days: m.days, installs: m.installs.size, counts: m.counts,
      installs_by_key: Object.fromEntries([...m.byKey].map(([k, s]) => [k, s.size])),
      formats: writebackFormats(m.formats),
    }])),
  };
}

function writebackFormats(byKey) {
  const out = {};
  for (const [k, f] of byKey) {
    const at = k.lastIndexOf(":");
    (out[k.slice(0, at)] ??= {})[k.slice(at + 1)] = { count: f.count, installs: f.installs.size };
  }
  return out;
}

// 装机当天小结(14 章决策 310):窗口内(按装机那天)收到的,分三组:returned = 后来又来过心跳(installs.last_day 晚于装机那天),
// one_day = 装机满 FIRST_DAY_SETTLE_DAYS 天还没再来,recent = 装机不久、还没再来(可能还会回来)。每组:n 台;step 走到的最远一步
// (按引导顺序,没开过引导记 (none));flags 各项为真的台数;permissions 每项权限各档几台(那一页没要这一项的不计);trigger 怎么发出来的;
// songs_played 放了几首(报了这一项的台数),songs_not_found 其中几首没找到歌词,只数报了、而且放过至少一首的。
function firstDayStats(rows, now) {
  const settled = bjDay(now - FIRST_DAY_SETTLE_DAYS * DAY_MS);
  const group = () => ({
    n: 0, step: new Map([...FIRST_DAY_STEPS, "(none)"].map((s) => [s, 0])), flags: new Map(FIRST_DAY_FLAGS.map((f) => [f, 0])),
    permissions: Object.fromEntries(FIRST_DAY_PERMISSIONS.map((k) => [k, new Map(FIRST_DAY_PERMISSION_STATES.map((s) => [s, 0]))])),
    trigger: new Map(FIRST_DAY_TRIGGERS.map((t) => [t, 0])),
    songs_played: new Map(FIRST_DAY_SONGS.map((s) => [s, 0])), songs_not_found: new Map(FIRST_DAY_SONGS.map((s) => [s, 0])),
  });
  const groups = { all: group(), returned: group(), one_day: group(), recent: group() };
  const column = { "full-disk": "full_disk" };
  for (const r of rows) {
    const which = r.last_day && r.last_day > r.day ? "returned" : r.day <= settled ? "one_day" : "recent";
    for (const g of [groups.all, groups[which]]) {
      g.n += 1;
      const step = r.onboarding_step || "(none)";
      if (g.step.has(step)) g.step.set(step, g.step.get(step) + 1);
      for (const f of FIRST_DAY_FLAGS) if (r[f] === 1) g.flags.set(f, g.flags.get(f) + 1);
      for (const k of FIRST_DAY_PERMISSIONS) {
        const v = r[column[k] || k];
        if (g.permissions[k].has(v)) g.permissions[k].set(v, g.permissions[k].get(v) + 1);
      }
      if (g.trigger.has(r.trigger)) g.trigger.set(r.trigger, g.trigger.get(r.trigger) + 1);
      for (const k of ["songs_played", "songs_not_found"]) {
        if (k === "songs_not_found" && (r.songs_played == null || r.songs_played === "0")) continue;
        if (g[k].has(r[k])) g[k].set(r[k], g[k].get(r[k]) + 1);
      }
    }
  }
  const out = (g) => ({ n: g.n, step: [...g.step.entries()], flags: [...g.flags.entries()],
                        permissions: Object.fromEntries(Object.entries(g.permissions).map(([k, m]) => [k, [...m.entries()]])),
                        trigger: [...g.trigger.entries()],
                        songs_played: [...g.songs_played.entries()], songs_not_found: [...g.songs_not_found.entries()] });
  return { settle_days: FIRST_DAY_SETTLE_DAYS, ...Object.fromEntries(Object.entries(groups).map(([k, g]) => [k, out(g)])) };
}

function hangDayGroup() {
  return { days: 0, reported: 0, unsplit: 0, hang_days: 0, throttled_days: 0, any_days: 0, hangs: 0, throttled: 0, hangs_all: 0,
           m: new Set(), hm: new Set(), tm: new Set(), am: new Set() };
}

function addHangDay(g, ix, a) {
  g.days += 1;
  g.m.add(ix);
  if (!a) return;
  g.reported += 1;
  if (!a.throttle_split) g.unsplit += 1;
  const free = a.hangs - a.throttled_hangs;
  if (free > 0) { g.hang_days += 1; g.hm.add(ix); }
  if (a.throttled_hangs > 0) { g.throttled_days += 1; g.tm.add(ix); }
  if (a.hangs > 0) { g.any_days += 1; g.am.add(ix); }
  g.hangs += Math.min(free, HANG_DAY_CAP);
  g.throttled += Math.min(a.throttled_hangs, HANG_DAY_CAP);
  g.hangs_all += Math.min(a.hangs, HANG_DAY_CAP);
}

function hangDayRow({ m, hm, tm, am, ...g }) {
  return { ...g, machines: m.size, hang_machines: hm.size, throttled_machines: tm.size, any_machines: am.size };
}

// events 的 windows / stack 已解析(loadStatsRows)。withCatalog:另给 catalog,每类只带签名、次数、最低 / 最高版本的全量清单
// (hangs_all 用:含锁屏 / 节流时类数常过 TOP_GROUPS,面板处理状态卡和核对脚本要数全)。只对排进前 TOP_GROUPS 的类算明细。
function hangSummary(parsed, withCatalog = false) {
  const context = {
    duration: countBy(parsed, (h) => h.duration),
    since_launch: countBy(parsed, (h) => h.since_launch),
    since_wake: countBy(parsed, (h) => h.since_wake || "(no sleep)"),
    player: countBy(parsed, (h) => h.player),
    windows: countBy(parsed, (h) => (h.windows.length ? h.windows : ["(none)"])),
    thermal: countBy(parsed, (h) => h.thermal),
    throttled: countBy(parsed, (h) => (h.throttled.length ? h.throttled : ["(none)"])),
    memory_pressure: countBy(parsed, (h) => h.memory_pressure || "(not reported)"),
    pageins: countBy(parsed, (h) => pageinsBucket(h.pageins)),
    main_cpu: countBy(parsed, (h) => mainCPUBucket(h.main_cpu_ms)),
    settings_page: countBy(parsed, (h) => settingsPageBucket(h)),
    settings_layouts: countBy(parsed, (h) => settingsLayoutsBucket(h)),
    main_thread_state: countBy(parsed, (h) => h.main_thread_state || "(not reported)"),
    main_thread_priority: countBy(parsed, (h) => threadPriorityBucket(h.main_thread_priority)),
    watchdog_late: countBy(parsed, (h) => watchdogLateBucket(h.watchdog_late_ms)),
    app_memory: countBy(parsed, (h) => h.app_memory || "(not reported)"),
    since_unlock: countBy(parsed, (h) => h.since_unlock || "(not reported)"),
    display_asleep: parsed.filter((h) => h.display_asleep).length,
  };
  const groups = {};
  for (const h of parsed) (groups[h.signature] ||= []).push(h);
  const ranked = Object.entries(groups).map(([signature, list]) => {
    const latest = list.reduce((a, b) => (b.received_at > a.received_at ? b : a));
    return { signature, list, latest };
  }).sort((a, b) => b.list.length - a.list.length || b.latest.received_at - a.latest.received_at);
  const versionRange = (list) => {
    const sorted = [...new Set(list.map((h) => h.app_version).filter(Boolean))].sort(compareVersions);
    return { min_version: sorted[0] || null, max_version: sorted[sorted.length - 1] || null };
  };
  const hotspots = ranked.slice(0, TOP_GROUPS).map(({ signature, list, latest }) => {
    // 别的线程的栈只取最近一条带了的,到这里才解析(行上留原文,不给每行多一份对象,14 章决策 322)。
    const withThreads = list.filter((h) => h.other_threads).reduce((a, b) => (!a || b.received_at > a.received_at ? b : a), null);
    return {
      signature, n: list.length, installs: new Set(list.map((h) => h.ix)).size,
      ...versionRange(list), last_at: latest.received_at,
      stack: latest.stack, other_threads: withThreads ? safeJSON(withThreads.other_threads, null) : null,
      duration: countBy(list, (h) => h.duration), since_wake: countBy(list, (h) => h.since_wake || "(no sleep)"),
      player: countBy(list, (h) => h.player), windows: countBy(list, (h) => (h.windows.length ? h.windows : ["(none)"])),
      throttled: list.filter((h) => h.throttled.length).length,
      memory_pressure: countBy(list, (h) => h.memory_pressure || "(not reported)"),
      pageins: countBy(list, (h) => pageinsBucket(h.pageins)),
      main_cpu: countBy(list, (h) => mainCPUBucket(h.main_cpu_ms)),
      settings_page: countBy(list, (h) => settingsPageBucket(h)),
      settings_layouts: countBy(list, (h) => settingsLayoutsBucket(h)),
      main_thread_state: countBy(list, (h) => h.main_thread_state || "(not reported)"),
      main_thread_priority: countBy(list, (h) => threadPriorityBucket(h.main_thread_priority)),
      watchdog_late: countBy(list, (h) => watchdogLateBucket(h.watchdog_late_ms)),
      app_memory: countBy(list, (h) => h.app_memory || "(not reported)"),
      since_unlock: countBy(list, (h) => h.since_unlock || "(not reported)"),
      display_asleep: list.filter((h) => h.display_asleep).length,
      ...binaryUUIDCounts(list),
    };
  });
  return { detailed: parsed.length, context, hotspots, hotspots_omitted: Math.max(0, ranked.length - TOP_GROUPS),
           ...(withCatalog ? { catalog: ranked.map(({ signature, list }) => ({ signature, n: list.length, ...versionRange(list) })) } : {}) };
}

// 卡顿期间换页次数的分档;旧版 App 没报的单独一档。
function pageinsBucket(n) {
  if (n == null) return "(not reported)";
  if (n === 0) return "0";
  if (n < 10) return "1-9";
  if (n < 100) return "10-99";
  if (n < 1000) return "100-999";
  return n < 10000 ? "1000-9999" : "10000+";
}

// 卡顿期间主线程 CPU 时间的分档(卡顿至少 5 秒:5 秒以上是一直在算,不到 100 毫秒是一直在等或轮不到 CPU);
// 旧版 App 没报的单独一档。
function mainCPUBucket(ms) {
  if (ms == null) return "(not reported)";
  if (ms < 100) return "<100ms";
  if (ms < 1000) return "100ms-1s";
  if (ms < 5000) return "1-5s";
  return ms < 10000 ? "5-10s" : "10s+";
}

// 卡住时设置窗口停在哪一页;设置窗口没开的一档,开着但没报页(旧版 App)的一档。
function settingsPageBucket(h) {
  if (h.settings_page) return h.settings_page;
  return h.windows.includes("settings") ? "(not reported)" : "(settings closed)";
}

// 停顿期间设置页列布局跑了几次:一两次是卡在一次很贵的整页布局里,成百上千次是布局来回打转;
// 设置窗口没开的一档,开着但没报(旧版 App)的一档。
function settingsLayoutsBucket(h) {
  const n = h.settings_layouts;
  if (n == null) return h.windows.includes("settings") || h.settings_page ? "(not reported)" : "(settings closed)";
  if (n <= 2) return String(n);
  if (n < 10) return "3-9";
  if (n < 100) return "10-99";
  return n < 1000 ? "100-999" : "1000+";
}

// 停顿期间主线程的最低优先级:4 以下是后台档(App 自己会打 low_priority),平常 31～47;旧版 App 没报的单独一档。
function threadPriorityBucket(n) {
  if (n == null) return "(not reported)";
  if (n <= 4) return "0-4";
  if (n < 31) return "5-30";
  return n < 48 ? "31-47" : "48+";
}

// 看门狗自己最晚的一拍晚了多久:1 秒以内是计时器的余量,几秒说明整个进程都没轮到;旧版 App 没报的单独一档。
function watchdogLateBucket(ms) {
  if (ms == null) return "(not reported)";
  if (ms < 1000) return "<1s";
  return ms < 5000 ? "1-5s" : "5s+";
}

function primaryWordFormat(r) {
  return (r.features.lyrics_word_formats || [])[0] ?? null;
}

// 界面语言的来源:system = 跟随系统,manual = 手动选的,null = 旧版本判不出。
function uiLanguageSource(r) {
  if (!r.features.install_method) return null;
  return (r.features.settings_changed || []).includes("appLanguage") ? "manual" : "system";
}

// 「改过默认值的设置」排行里不列的项:App 里只能往一个方向改、改了说明的是状态而不是偏好。
// engineServiceEnabled 只有「打开」(引导自动装、设置页只有「启用」),它单独进 engine_service。见 14 章决策 351。
// D1 里照原样存,只在汇总时剔除。
const STATE_NOT_PREFERENCE_SETTINGS = new Set(["engineServiceEnabled"]);

function engineServiceState(r) {
  if (!r.features.install_method) return null;
  return (r.features.settings_changed || []).includes("engineServiceEnabled") ? "on" : "off";
}

function safeJSON(text, fallback) {
  try { return text ? JSON.parse(text) : fallback; } catch { return fallback; }
}

const DASHBOARD = `<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>Lyrimuse 遥测</title>
<style>
:root { --bg: #f6f6f8; --card: #fff; --text: #1d1d1f; --muted: #6e6e73; --line: #e3e3e8; --accent: #5b5bd6; }
@media (prefers-color-scheme: dark) {
  :root { --bg: #111114; --card: #1c1c20; --text: #f2f2f5; --muted: #9a9aa2; --line: #2e2e34; --accent: #8b8bf0; }
}
* { box-sizing: border-box; }
body { margin: 0; background: var(--bg); color: var(--text); font: 14px/1.5 -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif; }
main { max-width: 1080px; margin: 0 auto; padding: 24px 16px 48px; }
h1 { font-size: 22px; margin: 0 0 16px; }
h2 { font-size: 15px; margin: 0 0 10px; }
.card { background: var(--card); border: 1px solid var(--line); border-radius: 14px; padding: 16px; margin-bottom: 14px; }
.kpis { display: grid; grid-template-columns: repeat(auto-fit, minmax(150px, 1fr)); gap: 12px; }
.kpi b { display: block; font-size: 26px; }
.kpi span { color: var(--muted); font-size: 12px; }
.grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(240px, 1fr)); gap: 14px; }
table { width: 100%; border-collapse: collapse; font-size: 13px; }
td { padding: 3px 0; border-bottom: 1px solid var(--line); vertical-align: top; }
td.n { text-align: right; color: var(--muted); white-space: nowrap; padding-left: 8px; }
.bars { display: flex; align-items: flex-end; gap: 2px; height: 120px; }
.bars div { flex: 1; background: var(--accent); border-radius: 3px 3px 0 0; min-height: 1px; }
.axis { display: flex; justify-content: space-between; color: var(--muted); font-size: 11px; margin-top: 4px; }
form { display: flex; gap: 8px; flex-wrap: wrap; }
input, select, button { font: inherit; padding: 6px 10px; border-radius: 8px; border: 1px solid var(--line); background: var(--card); color: var(--text); }
button { background: var(--accent); color: #fff; border: none; cursor: pointer; }
details summary { cursor: pointer; }
pre { white-space: pre-wrap; word-break: break-all; font-size: 12px; color: var(--muted); margin: 6px 0 0; }
.muted { color: var(--muted); }
</style>
</head>
<body>
<main>
<h1>Lyrimuse 遥测</h1>
<div class="card">
  <form id="f">
    <input id="token" type="password" placeholder="令牌" autocomplete="current-password" style="flex:1;min-width:200px">
    <select id="days"><option>7</option><option selected>30</option><option>90</option><option>180</option></select>
    <button>查看</button>
  </form>
  <p id="msg" class="muted"></p>
</div>
<div id="out"></div>
</main>
<script>
const $ = (id) => document.getElementById(id);
const esc = (s) => String(s ?? "").replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
try { $("token").value = localStorage.getItem("lyrimuse-telemetry-token") || ""; } catch {}
const LABELS = { app_version: "版本", os_version: "macOS 大版本", arch: "芯片", ui_language: "界面语言",
  ui_language_source: "界面语言来源(system 跟随系统 / manual 手动选)", ui_language_system: "界面语言 · 跟随系统",
  ui_language_manual: "界面语言 · 手动选", system_language: "系统语言",
  system_region: "地区(系统设置)", hw_model: "机型(hw.model)", country: "出口 IP 所在地区", surfaces: "开着的展示面", players_selected: "勾选的播放器", accounts: "连接的账号", trusted_players: "信任的第三方播放器", web_platforms: "网页版平台", lyrics_source_mode: "匹配算法",
  flags: "其他开关", install_method: "安装渠道", settings_changed: "改过默认值的设置(不含歌词引擎服务)",
  engine_service: "歌词引擎服务(on 开着 / off 没开)",
  permissions_missing: "缺的权限", lyrics_word_format: "逐字歌词格式(主格式)", lyrics_word_formats: "逐字歌词格式(勾选的全部)",
  lyrics_word_format_new: "逐字歌词主格式 · 新下载(默认 TTML)", lyrics_word_format_existing: "逐字歌词主格式 · 老用户(默认 YRC)" };
const ACTION_LABELS = { lyrics_window: "打开歌词窗口", lyrics_picked: "手动采用歌词", offset_adjusted: "调时间偏移", share_card: "分享歌词卡",
  lyrics_writeback: "写入歌曲文件", notch_expanded: "展开灵动岛", notch_expanded_touch: "其中手指点开灵动岛" };
const LYRICS_LABELS = { word: "逐字", line: "逐行", plain: "纯文本", instrumental: "纯音乐", none: "没找到" };
const MISS_LABELS = { no_reply: "没有任何源应答", listed: "有源收录但没有歌词", not_found: "源应答了,没有这首" };
const LANGUAGE_LABELS = { zh: "中文", yue: "粤语", ja: "日语", ko: "韩语", ru: "俄语", uk: "乌克兰语", bg: "保加利亚语",
  be: "白俄罗斯语", sr: "塞尔维亚语", mk: "马其顿语", kk: "哈萨克语", el: "希腊语", th: "泰语", ar: "阿拉伯字母", hi: "印地语等",
  bn: "孟加拉语", pa: "旁遮普语", gu: "古吉拉特语", ta: "泰米尔语", te: "泰卢固语", kn: "卡纳达语", ml: "马拉雅拉姆语",
  si: "僧伽罗语", en: "英语", es: "西班牙语", pt: "葡萄牙语", fr: "法语", de: "德语", it: "意大利语", nl: "荷兰语",
  sv: "瑞典语", pl: "波兰语", tr: "土耳其语", vi: "越南语", he: "希伯来语", other: "其他" };
function table(rows, total) {
  if (!rows.length) return '<p class="muted">没有数据</p>';
  return "<table>" + rows.map(([k, v]) => "<tr><td>" + esc(k) + '</td><td class="n">' + v +
    (total ? " · " + Math.round(v * 100 / total) + "%" : "") + "</td></tr>").join("") + "</table>";
}
function bars(series, label) {
  if (!series.length) return "";
  const max = Math.max(...series.map((d) => d.n), 1);
  return '<div class="card"><h2>' + label + '</h2><div class="bars">' +
    series.map((d) => '<div title="' + esc(d.day) + ": " + d.n + '" style="height:' + (d.n * 100 / max) + '%"></div>').join("") +
    '</div><div class="axis"><span>' + esc(series[0].day) + "</span><span>" + esc(series[series.length - 1].day) + "</span></div></div>";
}
function render(s) {
  const t = s.totals;
  let html = '<div class="card kpis">' +
    [["总安装", t.installs], ["近 7 天活跃", t.active_7d], ["近 " + s.window_days + " 天活跃", t.active_window],
     ["卡顿次数", s.hangs.total + '<span> · ' + s.hangs.installs + " 台" +
       (s.hangs.throttled ? " · 另有 " + s.hangs.throttled + " 次在锁屏 / 被节流期间" : "") + "</span>"]]
      .map(([k, v]) => '<div class="kpi"><span>' + k + "</span><b>" + v + "</b></div>").join("") + "</div>";
  html += bars(s.daily_active, "每日活跃") + bars(s.new_installs, "每日新安装");
  html += '<div class="grid">' + Object.entries(s.breakdown).map(([k, rows]) =>
    '<div class="card"><h2>' + esc(LABELS[k] || k) + "</h2>" + table(rows, s.machines) + "</div>").join("") +
    '<div class="card"><h2>放过歌的播放器</h2>' + table(s.players_played, s.machines) + "</div>" +
    '<div class="card"><h2>动作(次数 · 台数)</h2>' + table((s.actions || []).map((a) =>
      [ACTION_LABELS[a.action] || a.action, a.total + " 次 · " + a.installs + " 台"])) + "</div>" +
    '<div class="card"><h2>歌词结果(首)</h2>' + table((s.lyrics || []).map((r) => [LYRICS_LABELS[r.result] || r.result, r.songs]),
      (s.lyrics || []).reduce((n, r) => n + r.songs, 0)) + "</div>" +
    '<div class="card"><h2>没找到歌词的原因(首,报了原因的那些天)</h2>' + table(((s.lyrics_misses || {}).reasons || []).map((r) =>
      [MISS_LABELS[r.reason] || r.reason, r.songs]), (s.lyrics_misses || {}).songs || 0) + "</div>" +
    '<div class="card"><h2>关掉的歌词源(台)</h2>' + table((s.lyrics_sources_off || {}).sources || [], (s.lyrics_sources_off || {}).reports || 0) + "</div>" +
    '<div class="card"><h2>歌曲语言(首)</h2>' + table((s.languages || []).filter((r) => r.songs > 0).map((r) => [LANGUAGE_LABELS[r.language] || r.language, r.songs]),
      (s.languages || []).reduce((n, r) => n + r.songs, 0)) + "</div>" +
    '<div class="card"><h2>歌词来源(首,逐字 / 逐行 / 纯文本)</h2>' + table(((s.lyric_sources || {}).sources || []).map((r) =>
      [r.source + "(" + r.word + " / " + r.line + " / " + r.plain + ")", r.songs]),
      ((s.lyric_sources || {}).sources || []).reduce((n, r) => n + r.songs, 0)) + "</div></div>";
  const sv = s.setting_values || { reports: 0, settings: [] };
  html += '<div class="card"><h2>设置取值(台,每台按最近一次上报' + (sv.reports ? ",报了的 " + sv.reports + " 台" : "") + ")</h2>" +
    (sv.reports ? '<div class="grid">' + sv.settings.map((g) => "<div><h2>" + esc(g.setting) + "</h2>" + table(g.values, g.n) + "</div>").join("") +
      "</div>" : '<p class="muted">还没有数据</p>') + "</div>";
  const nm = s.notch_by_model || { reports: 0, models: [] };
  html += '<div class="card"><h2>刘海几何(按机型,台,每台按最近一次上报' + (nm.reports ? ",报了机型的 " + nm.reports + " 台" : "") + ")</h2>" +
    (nm.reports ? nm.models.map((m) => "<details><summary><b>" + esc(m.model) + "</b> " + m.installs + " 台 · 有刘海 " + m.notched + " 台</summary>" +
      (m.notched ? table(m.shapes.map((x) => ["安全区 " + x.safe_top + " · 左 " + x.aux_left + " · 右 " + x.aux_right + " · 刘海 " +
        x.width + "×" + x.height + " · touch " + (x.touch ?? "-"), x.installs]), m.notched) +
        table(m.windows.map((w) => [w.process + " · 层级 " + w.layer + " · " + w.w + "×" + w.h + " @" + w.y + (w.on ? "" : " · 不在屏上"), w.installs]), m.notched)
        : "") + "</details>").join("") : '<p class="muted">还没有数据</p>') + "</div>";
  const hg = s.hangs || {};
  if (hg.detailed) {
    const ctx = hg.context || {};
    html += '<div class="grid">' + [["duration", "卡顿时长"], ["since_launch", "启动后多久"], ["since_wake", "唤醒后多久"],
      ["since_unlock", "解锁后多久"],
      ["player", "最近放歌的播放器"], ["windows", "开着的窗口"], ["thermal", "温度状态"], ["memory_pressure", "内存压力"],
      ["pageins", "换页次数"], ["main_cpu", "主线程 CPU 时间"], ["settings_page", "设置窗口停在哪一页"],
      ["settings_layouts", "卡住期间设置页排了几次"], ["main_thread_state", "主线程运行状态"],
      ["main_thread_priority", "主线程最低优先级"], ["watchdog_late", "看门狗晚醒"]].map(([k, label]) =>
      '<div class="card"><h2>' + label + "(带概况的 " + hg.detailed + " 次)</h2>" + table(ctx[k] || [], hg.detailed) + "</div>").join("") + "</div>";
    html += '<div class="card"><h2>卡顿(按卡住的位置)</h2>' + (hg.hotspots || []).map((h) =>
      "<details><summary><b>" + h.n + " 次 · " + h.installs + " 台</b> " + esc(h.signature) + ' <span class="muted">' +
      esc(h.min_version) + (h.max_version !== h.min_version ? "–" + esc(h.max_version) : "") + "</span></summary><pre>" +
      esc([...(h.stack || []).map(frameLine), "时长: " + h.duration.map(([k, v]) => k + " " + v).join(" · "),
           "唤醒后: " + h.since_wake.map(([k, v]) => k + " " + v).join(" · "),
           "解锁后: " + (h.since_unlock || []).map(([k, v]) => k + " " + v).join(" · ") + " · 熄屏中 " + (h.display_asleep || 0),
           "窗口: " + h.windows.map(([k, v]) => k + " " + v).join(" · "),
           "内存压力: " + (h.memory_pressure || []).map(([k, v]) => k + " " + v).join(" · "),
           "换页次数: " + (h.pageins || []).map(([k, v]) => k + " " + v).join(" · "),
           "主线程 CPU: " + (h.main_cpu || []).map(([k, v]) => k + " " + v).join(" · "),
           "设置页: " + (h.settings_page || []).map(([k, v]) => k + " " + v).join(" · "),
           "设置页排版次数: " + (h.settings_layouts || []).map(([k, v]) => k + " " + v).join(" · "),
           "主线程状态: " + (h.main_thread_state || []).map(([k, v]) => k + " " + v).join(" · "),
           "主线程最低优先级: " + (h.main_thread_priority || []).map(([k, v]) => k + " " + v).join(" · "),
           "看门狗晚醒: " + (h.watchdog_late || []).map(([k, v]) => k + " " + v).join(" · "),
           ...uuidLines(h),
           ...(h.other_threads || []).flatMap((t) => ["别的线程 " + (t.name || "(无名)") + " " + (t.share ?? "?") + "%:",
                                                      ...t.stack.map((f) => "  " + frameLine(f))])].join("\\n")) + "</pre></details>").join("") +
      omitted(hg.hotspots_omitted) + "</div>";
  }
  html += '<div class="card"><h2>崩溃(按归并键)</h2>' + (s.crashes.length ? s.crashes.map((c) =>
    "<details><summary><b>" + c.n + " 次 · " + c.installs + " 台</b> " + esc(c.signature) + ' <span class="muted">' +
    esc(c.min_version) + (c.max_version !== c.min_version ? "–" + esc(c.max_version) : "") + "</span></summary><pre>" +
    esc([...(c.reasons || []),
         ...((c.exception_frames || []).length ? ["抛出异常处:", ...c.exception_frames.map(frameLine), "故障线程:"] : []),
         ...(c.frames || []).map(frameLine),
         "开着的窗口: " + (c.open_windows || []).map(([k, v]) => k + " " + v).join(" · "),
         "设置页: " + (c.settings_page || []).map(([k, v]) => k + " " + v).join(" · "),
         ...uuidLines(c)].join("\\n")) +
    "</pre></details>").join("") + omitted(s.crashes_omitted) : '<p class="muted">窗口内没有崩溃</p>') + "</div>";
  $("out").innerHTML = html;
}
function uuidLines(r) {
  return (r.binary_uuids || []).length ? ["主程序 UUID: " + r.binary_uuids.map(([u, n]) => u + " ×" + n).join(" · ") +
                                          (r.no_uuid ? " · 没带 ×" + r.no_uuid : "")] : [];
}
function omitted(n) { return n ? '<p class="muted">另有 ' + n + " 类没列出</p>" : ""; }
function frameLine(f, i) { return i + "  " + (f.image || "?") + "  " + (f.symbol || "+" + f.offset); }
async function load() {
  const token = $("token").value.trim();
  if (!token) return;
  try { localStorage.setItem("lyrimuse-telemetry-token", token); } catch {}
  $("msg").textContent = "读取中…";
  const r = await fetch("/v1/stats?days=" + $("days").value, { headers: { authorization: "Bearer " + token } });
  if (!r.ok) { $("msg").textContent = r.status === 401 ? "令牌不对" : "读取失败(" + r.status + ")"; return; }
  const s = await r.json();
  $("msg").textContent = "窗口:" + s.since + " 起(北京时间) " + s.window_days + " 天 · " + s.machines + " 台机器";
  render(s);
}
$("f").addEventListener("submit", (e) => { e.preventDefault(); load(); });
if ($("token").value) load();
</script>
</body>
</html>`;
