import Foundation
import LyrimuseCore

/// 遥测里引擎读的那份功能设置(features.json):跟 AppSettings 那份并在一起报「改过默认值的设置项」(只发属性名、不发值)
/// 和多选一设置此刻的取值(`setting_values`)。两份属性名不重名,selftest telemetry 组核对。
/// 每个 `@Published` 属性要么在 `telemetrySettingEntries()` 里,要么在 `telemetryExcludedSettings` 里(selftest 扫源码核对);
/// 新加设置时两处选一处加。见 14 章决策 247。
extension FeatureSettingsStore {
    /// 不比的属性:读盘时现算的派生值(系统语言、报告语言)、功能快照里另有一项的(信任的播放器)、状态记号、
    /// 带插件 id 的自定义歌词来源设置(遥测里不带插件 id,来源只记成 `plugin`)、翻译来源列表(按三个旧名字报派生值,见下)。
    static let telemetryExcludedSettings: Set<String> = ["lastError", "loadFailure", "lyricPlugins", "pendingUntilServiceEnabled", "reportLanguage", "systemLanguage", "translationEngines", "trustedPlayers"]

    /// 枚举类设置里有意不报取值的:匹配算法已在功能快照的 `lyrics_source_mode` 里。别的枚举类设置都要登记进 Core
    /// `TelemetrySettingChoices.values`,selftest telemetry 组扫源码核对。
    static let telemetryUnreportedChoiceSettings: Set<String> = ["lyricsSourceMode"]

    /// 此刻各项设置的值,拿去后台比、取多选一的取值(Core `TelemetrySettingSnapshot`)。
    func telemetrySettingSnapshot() -> TelemetrySettingSnapshot {
        TelemetrySettingSnapshot(telemetrySettingEntries())
    }

    /// Last.fm、ListenBrainz「自定义」档的三个维度取按档位算出的有效值(`effectiveMatch…`、`effectiveListenBrainzMatch…`):界面上那三个布尔在别的档位里只是残留,
    /// 智能档读盘后是 true / true / false,直接比会把没碰过的机器记成改过。
    private func telemetrySettingEntries() -> [(String, Any)] {
        [
            ("players", players),
            ("playerVariantsOff", effectivePlayerVariantsOff),
            ("albumPrefetch", albumPrefetch),
            ("lyricsAutoUpgrade", lyricsAutoUpgrade),
            ("lyricsSingleFileAlbum", lyricsSingleFileAlbum),
            ("songEntityShareLyrics", songEntityShareLyrics),
            ("lyricsSweepGapSecs", lyricsSweepGapSecs),
            ("lyricsMachineTranslation", lyricsMachineTranslation),
            ("lyricsBergamotTranslation", effectiveBergamotTranslation),
            ("lyricsTranslationOnDeviceOnly", effectiveTranslationOnDeviceOnly),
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
            ("lyricsTranslationService", effectiveTranslationService),
            ("launchLyrimuseOnPlayers", launchLyrimuseOnPlayers),
            ("lastfmExcludedBundles", lastfmExcludedBundles),
            ("listenBrainzExcludedBundles", listenBrainzExcludedBundles),
            ("listenBrainzSubmit", listenBrainzSubmit),
            ("listenBrainzShortTracks", listenBrainzShortTracks),
            ("listenBrainzScrobblePoint", listenBrainzScrobblePoint),
            ("listenBrainzWriteMode", listenBrainzWriteMode),
            ("listenBrainzMatchArtist", effectiveListenBrainzMatchArtist),
            ("listenBrainzMatchTrack", effectiveListenBrainzMatchTrack),
            ("listenBrainzMatchFirstArtistOnly", effectiveListenBrainzMatchFirstArtistOnly),
            ("networkProxy", networkProxy),
            ("networkProxyServer", networkProxyServer),
            ("listenSyncAutoLastfmToListenBrainzSince", effectiveListenSyncAutoLastfmToListenBrainz),
            ("listenSyncAutoListenBrainzToLastfmSince", effectiveListenSyncAutoListenBrainzToLastfm),
        ]
    }

    /// 自动同步只比开没开,打开的那一刻不进比较。
    var effectiveListenSyncAutoLastfmToListenBrainz: Bool { listenSyncAutoLastfmToListenBrainzSince > 0 }
    var effectiveListenSyncAutoListenBrainzToLastfm: Bool { listenSyncAutoListenBrainzToLastfmSince > 0 }

    /// 翻译来源列表按旧的三个设置名报:收数据那边的名单认的是它们。顺序不报。前两个也是整份写回时旧键写的值。
    var effectiveBergamotTranslation: Bool { translationEngines.contains { $0.engine == .bergamot && $0.on } }
    /// 大模型发往本机时算本机。
    var effectiveTranslationOnDeviceOnly: Bool {
        let endpoint = ConfigStore.shared.translateLLMEndpoint
        return !translationEngines.contains { $0.on && $0.engine?.isLocal(llmEndpoint: endpoint) == false }
    }
    /// 开着几家要自己填的(必须填密钥的几家和大模型)时取排在最前的那家,一家都没开是 off。Google 填没填密钥都不报:
    /// 收数据那边的名单没有这个值。
    var effectiveTranslationService: String {
        translationEngines.first { $0.on && $0.engine?.needsSetup == true }?.id ?? "off"
    }

    /// 顺序表里去掉自定义歌词来源那几项:排没排它们不进「改过默认值的设置」的比较,同 lyric_plugins(telemetryExcludedSettings)。
    /// 只是新版本的源补在末尾的,当成没改(`TelemetryLyricsOrder`)。
    var effectiveBuiltinLyricsPriorityOrder: [String] {
        TelemetryLyricsOrder.comparable(lyricsPriorityOrder.filter { $0.pluginID == nil }.map(\.rawValue),
                                        defaultOrder: LyricsPriorityEntry.defaultOrder.map(\.rawValue))
    }

    /// 全默认的那一份:不读盘的一份,再按全新装机的两处默认抬档,跟 `load()` 文件不存在那段一致(两处要一起改,selftest 核对)。
    static func telemetryDefaultSettingSnapshot() -> TelemetrySettingSnapshot {
        let pristine = FeatureSettingsStore(unloaded: ())
        pristine.lastfmMatchMode = .smart
        pristine.lyricsWordFormats = [.ttml]
        return pristine.telemetrySettingSnapshot()
    }
}
