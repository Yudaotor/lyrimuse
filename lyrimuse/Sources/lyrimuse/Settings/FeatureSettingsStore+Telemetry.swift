import Foundation
import LyrimuseCore

/// 遥测里引擎读的那份功能设置(features.json):跟 AppSettings 那份并在一起报「改过默认值的设置项」(只发属性名、不发值)
/// 和多选一设置此刻的取值(`setting_values`)。两份属性名不重名,selftest telemetry 组核对。
/// 每个 `@Published` 属性要么在 `telemetrySettingEntries()` 里,要么在 `telemetryExcludedSettings` 里(selftest 扫源码核对);
/// 新加设置时两处选一处加。见 14 章决策 247。
extension FeatureSettingsStore {
    /// 不比的属性:读盘时现算的派生值(系统语言、报告语言)、功能快照里另有一项的(信任的播放器)、状态记号、
    /// 带插件 id 的自定义歌词来源设置(遥测里不带插件 id,来源只记成 `plugin`)。
    static let telemetryExcludedSettings: Set<String> = ["lastError", "loadFailure", "lyricPlugins", "pendingUntilServiceEnabled", "reportLanguage", "systemLanguage", "trustedPlayers"]

    /// 枚举类设置里有意不报取值的:匹配算法已在功能快照的 `lyrics_source_mode` 里。别的枚举类设置都要登记进 Core
    /// `TelemetrySettingChoices.values`,selftest telemetry 组扫源码核对。
    static let telemetryUnreportedChoiceSettings: Set<String> = ["lyricsSourceMode"]

    /// 属性名 → 可比较的值(`Telemetry.settingFingerprint`)。
    func telemetrySettingValues() -> [String: String] {
        Dictionary(telemetrySettingEntries().map { ($0.0, Telemetry.settingFingerprint($0.1)) }, uniquingKeysWith: { a, _ in a })
    }

    /// 多选一设置此刻的取值(属性名 → 取值),只留 Core `TelemetrySettingChoices.values` 登记的设置和取值。
    func telemetrySettingChoices() -> [String: String] {
        var current: [String: String] = [:]
        for (name, value) in telemetrySettingEntries() where current[name] == nil {
            current[name] = TelemetrySettingChoices.choice(value)
        }
        return TelemetrySettingChoices.reported(current)
    }

    /// Last.fm 「自定义」档的三个维度取按档位算出的有效值(`effectiveMatch…`):界面上那三个布尔在别的档位里只是残留,
    /// 智能档读盘后是 true / true / false,直接比会把没碰过的机器记成改过。
    private func telemetrySettingEntries() -> [(String, Any)] {
        [
            ("players", players),
            ("albumPrefetch", albumPrefetch),
            ("lyricsAutoUpgrade", lyricsAutoUpgrade),
            ("songEntityShareLyrics", songEntityShareLyrics),
            ("lyricsSweepGapSecs", lyricsSweepGapSecs),
            ("lyricsMachineTranslation", lyricsMachineTranslation),
            ("lastfmMirrorScrobble", lastfmMirrorScrobble),
            ("lastfmMatchMode", lastfmMatchMode),
            ("lastfmMatchArtist", effectiveMatchArtist),
            ("lastfmMatchTrack", effectiveMatchTrack),
            ("lastfmMatchFirstArtistOnly", effectiveMatchFirstArtistOnly),
            ("scrobbleShortTracks", scrobbleShortTracks),
            ("lastfmScrobblePoint", lastfmScrobblePoint),
            ("weeklyDigest", weeklyDigest),
            ("dailyDigest", dailyDigest),
            ("weeklyDigestSource", weeklyDigestSource),
            ("dailyDigestSource", dailyDigestSource),
            ("monthlyDigest", monthlyDigest),
            ("yearlyDigest", yearlyDigest),
            ("monthlyDigestSource", monthlyDigestSource),
            ("yearlyDigestSource", yearlyDigestSource),
            ("digestTopN", digestTopN),
            ("digestPushMinutes", digestPushMinutes),
            ("digestTemplate", digestTemplate),
            ("lyricsSources", lyricsSources),
            ("lyricsSourceMode", lyricsSourceMode),
            ("preferLocalFileLyrics", preferLocalFileLyrics),
            ("lyricsAutoWriteback", lyricsAutoWriteback),
            ("lyricsAutoWritebackOverwrite", lyricsAutoWritebackOverwrite),
            ("lyricsPriorityOrder", effectiveBuiltinLyricsPriorityOrder),
            ("lyricsDir", lyricsDir),
            ("lyricsWordFormats", lyricsWordFormats),
            ("motionCoverSources", motionCoverSources),
            ("lyricsTranslationLanguage", lyricsTranslationLanguage),
            ("launchLyrimuseOnPlayers", launchLyrimuseOnPlayers),
            ("lastfmExcludedBundles", lastfmExcludedBundles),
            ("networkProxy", networkProxy),
            ("networkProxyServer", networkProxyServer),
        ]
    }

    /// 顺序表里去掉自定义歌词来源那几项:排没排它们不进「改过默认值的设置」的比较,同 lyric_plugins(telemetryExcludedSettings)。
    var effectiveBuiltinLyricsPriorityOrder: [LyricsPriorityEntry] { lyricsPriorityOrder.filter { $0.pluginID == nil } }

    /// 全默认的那一份:不读盘的一份,再按全新装机的两处默认抬档,跟 `load()` 文件不存在那段一致(两处要一起改,selftest 核对)。
    static func telemetryDefaultSettingValues() -> [String: String] {
        let pristine = FeatureSettingsStore(unloaded: ())
        pristine.lastfmMatchMode = .smart
        pristine.lyricsWordFormats = [.ttml]
        return pristine.telemetrySettingValues()
    }
}
