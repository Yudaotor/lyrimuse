import LyrimuseCore
import Foundation
import JavaScriptCore

// Spotify 原生客户端本机数据面:图床地址识别与换档、通知里的广告分类提示、位置探针输出解析。
// 由 main.swift 的注册表按组调用;往这一组加断言就写进下面这个函数体里(顺序执行,失败只计数不中断)。

private typealias B = BrowserPositionProbe
private typealias E = SpotifyEpisodes
private typealias H = SpotifyNotificationHint
private typealias L = LocalPlaybackSource
private typealias M = MusicPlaybackController
private typealias Mode = MusicPlaybackController.MusicPlaybackMode
private typealias O = MusicPlaybackController.PlaybackModeOptions
private typealias P = SpotifyPositionProbe

@MainActor
func runSpotifyNativeTests() {
    // ---- SpotifyArtworkURL:识别 / 换档 / 下载顺序 / URI 分类 ----
    // 地址与 hash 都是真机上 AppleScript 与 oEmbed 给出的真实值。
    do {
        let raw = "https://i.scdn.co/image/ab67616d0000b273bb54dde68cd23e2a268ae0f5"
        let url = SpotifyArtworkURL.parse(raw)
        expectEqual(url?.absoluteString, raw, "图床: AppleScript 给的 640 档地址原样通过")
        expectEqual(SpotifyArtworkURL.parse(" \(raw)\n")?.absoluteString, raw, "图床: 首尾空白与换行剔掉")
        expectEqual(SpotifyArtworkURL.parse("https://image-cdn-fa.spotifycdn.com/image/ab67616d00001e02b6d9a4fbb0bd49f0f034aead") != nil,
                    true, "图床: oEmbed 那个 CDN 域名(*.spotifycdn.com)也认")
        expectEqual(SpotifyArtworkURL.parse("missing value"), nil, "图床: 本地文件的 artwork url 是 missing value → nil")
        expectEqual(SpotifyArtworkURL.parse(""), nil, "图床: 空串 → nil")
        expectEqual(SpotifyArtworkURL.parse("http://i.scdn.co/image/ab67616d0000b273bb54dde68cd23e2a268ae0f5"), nil, "图床: 非 https → nil")
        expectEqual(SpotifyArtworkURL.parse("https://evil.example/image/ab67616d0000b273bb54dde68cd23e2a268ae0f5"), nil, "图床: 别的主机 → nil")
        expectEqual(SpotifyArtworkURL.parse("https://i.scdn.co/other/ab67616d0000b273bb54dde68cd23e2a268ae0f5"), nil, "图床: 路径前缀不对 → nil")
        expectEqual(SpotifyArtworkURL.parse("https://i.scdn.co/image/ab67616d0000b273zz"), nil, "图床: hash 形状不对 → nil")
        expectEqual(SpotifyArtworkURL.parse("https://notspotifycdn.com/image/ab67616d0000b273bb54dde68cd23e2a268ae0f5"), nil,
                    "图床: 光是以 spotifycdn.com 结尾的裸域不算(要带点分隔的子域)")
        if let url {
            expectEqual(SpotifyArtworkURL.variant(url, .original)?.absoluteString,
                        "https://i.scdn.co/image/ab67616d000082c1bb54dde68cd23e2a268ae0f5", "换档: b273 → 82c1(原图)")
            expectEqual(SpotifyArtworkURL.variant(url, .small)?.absoluteString,
                        "https://i.scdn.co/image/ab67616d00001e02bb54dde68cd23e2a268ae0f5", "换档: b273 → 1e02(300)")
            expectEqual(SpotifyArtworkURL.variant(url, .large)?.absoluteString, raw, "换档: 换回自己是恒等")
            expectEqual(SpotifyArtworkURL.downloadCandidates(for: url).map(\.absoluteString),
                        ["https://i.scdn.co/image/ab67616d000082c1bb54dde68cd23e2a268ae0f5", raw],
                        "下载顺序: 原图优先、640 兜底")
        }
        expectEqual(SpotifyArtworkURL.variant(URL(string: "https://p2.music.126.net/x.jpg")!, .original), nil,
                    "换档: 不是 Spotify 图床 → nil,别把别家 URL 改坏")
        expectEqual(SpotifyArtworkURL.isTrackURI("spotify:track:0H5iEzn4EWoevLeB60ZJfj"), true, "URI: 真曲目")
        expectEqual(SpotifyArtworkURL.isTrackURI("spotify:ad:abc"), false, "URI: 广告不取封面")
        expectEqual(SpotifyArtworkURL.isTrackURI("spotify:local:a:b:c:1"), false, "URI: 本地文件不取封面")
        expectEqual(SpotifyArtworkURL.isTrackURI("spotify:episode:abc"), false, "URI: 播客单集不算曲目")
        let cover = "https://i.scdn.co/image/ab6765630000ba8a00a701f4ce8ce4c87d628216"
        expectEqual(SpotifyArtworkURL.parse(cover), nil, "图床: 单集封面不当专辑图认")
        expectEqual([SpotifyArtworkURL.parseEpisodeCover(" \(cover)\n")?.absoluteString, SpotifyArtworkURL.parseEpisodeCover(raw)?.absoluteString,
                     SpotifyArtworkURL.parseEpisodeCover("https://evil.example/image/ab6765630000ba8a00a701f4ce8ce4c87d628216")?.absoluteString],
                    [cover, nil, nil], "图床: 单集封面只认自己的前缀和 Spotify 的主机")
        expectEqual(URL(string: cover).map { SpotifyArtworkURL.downloadCandidates(for: $0).map(\.absoluteString) }, [cover],
                    "下载顺序: 单集封面已经是最大档,只下它自己")
        let pageCover = cover.replacingOccurrences(of: "ba8a", with: "955f")
        let onPage = BrowserPositionProbe.parseReading(fromPageOutput: "12|0|\(pageCover)")?.artworkURL
        expectEqual(onPage?.absoluteString, pageCover, "网页版位置探针: 单集封面也带回来")
        expectEqual(onPage.map { SpotifyArtworkURL.downloadCandidates(for: $0).map(\.absoluteString) }, [cover, pageCover],
                    "下载顺序: 网页上给的单集封面先换成最大档,再退它自己")
        expectEqual([P.parseProbeOutput("1000|spotify:episode:abc|\(cover)")?.artworkURL?.absoluteString, P.parseProbeOutput("1000|spotify:track:abc|\(cover)")?.artworkURL?.absoluteString,
                     P.parseProbeOutput("1000|spotify:track:abc|\(raw)")?.artworkURL?.absoluteString, P.parseProbeOutput("1000|spotify:ad:abc|\(cover)")?.artworkURL?.absoluteString],
                    [cover, nil, raw, nil], "位置探针: 单集封面只在放单集时认")
    }

    // ---- SpotifyNotificationHint:构造 / 分类 / 与快照核对 ----
    // 键名与样例值来自 Spotify.app 二进制字符串表 + 真机通知(Taylor Swift《Lavender Haze》)。
    do {
        let info: [AnyHashable: Any] = [
            "Track ID": "spotify:track:5jQI2r1RdgtuT8S3iG8zFC", "Name": "Lavender Haze", "Artist": "Taylor Swift",
            "Album": "Midnights", "Player State": "Playing", "Playback Position": 70.33, "Duration": 202395,
        ]
        let hint = SpotifyNotificationHint(userInfo: info)
        expectEqual(hint?.trackID, "spotify:track:5jQI2r1RdgtuT8S3iG8zFC", "通知提示: 读 Track ID")
        expectEqual(hint?.isAd, false, "通知提示: 曲目不是广告")
        expectEqual(hint?.matches(title: "Lavender Haze", artist: "Taylor Swift"), true, "通知提示: 与快照逐字对上")
        expectEqual(hint?.matches(title: " lavender haze ", artist: "TAYLOR SWIFT"), true, "通知提示: 大小写 / 首尾空白不计")
        expectEqual(hint?.matches(title: "Lavender Haze", artist: "Taylor Swift, Ice Spice"), true, "通知提示: 多歌手拼接写法允许前缀关系")
        expectEqual(hint?.matches(title: "Lavender Haze", artist: ""), true, "通知提示: 快照歌手为空只看歌名")
        expectEqual(hint?.matches(title: "Anti-Hero", artist: "Taylor Swift"), false, "通知提示: 歌名对不上就不是这首")
        expectEqual(hint?.matches(title: "Lavender Haze", artist: "Someone Else"), false, "通知提示: 同名不同人不算")
        expectEqual(hint?.matches(title: nil, artist: "Taylor Swift"), false, "通知提示: 快照没有歌名不匹配")
        expectEqual(SpotifyNotificationHint(userInfo: ["Name": "x"]) == nil, true, "通知提示: 没有 Track ID → nil")
        expectEqual(SpotifyNotificationHint(userInfo: ["Track ID": "  "]) == nil, true, "通知提示: Track ID 全空白 → nil")
        expectEqual(SpotifyNotificationHint(userInfo: nil) == nil, true, "通知提示: 没有 userInfo → nil")
        let ad = SpotifyNotificationHint(userInfo: ["Track ID": "spotify:ad:1234", "Name": "Spotify", "Artist": ""])
        expectEqual(ad?.isAd, true, "通知提示: spotify:ad: 前缀是广告")
        expectEqual(ad?.matches(title: "Spotify", artist: "Some Advertiser"), true, "通知提示: 广告一侧歌手为空也只看歌名")
        let empty = SpotifyNotificationHint(trackID: "spotify:track:x", name: "", artist: "a")
        expectEqual(empty.matches(title: "", artist: "a"), false, "通知提示: 两边歌名都空不算匹配")
        expectEqual(SpotifyNotificationHint(trackID: "spotify:episode:x", name: "n", artist: "a").isAd, false, "通知提示: 播客节目不是广告")
    }

    // ---- SpotifyNotificationHint.contentKind:按 URI 类型段分类 ----
    do {
        expectEqual(H.contentKind(ofURI: "spotify:track:5jQI2r1RdgtuT8S3iG8zFC"), .music, "URI 分类: 曲目是歌")
        expectEqual(H.contentKind(ofURI: "spotify:local:Artist:Album:Title:215"), .music, "URI 分类: 本地文件是歌")
        expectEqual(H.contentKind(ofURI: "spotify:ad:1234"), .ad, "URI 分类: 广告")
        expectEqual(H.contentKind(ofURI: "spotify:episode:3Qa2KSZIsGqP5rQ7oMTrEL"), .episode, "URI 分类: 播客单集自成一类")
        expectEqual(H.contentKind(ofURI: "spotify:media:abc"), .notMusic, "URI 分类: DJ 口播(media)不是音乐")
        expectEqual(H.contentKind(ofURI: "spotify:chapter:abc"), .notMusic, "URI 分类: 别的类型段一律不是音乐")
        expectEqual(H.contentKind(ofURI: " spotify:episode:x\n"), .episode, "URI 分类: 首尾空白与换行剔掉")
        expectEqual(H.contentKind(ofURI: ""), .music, "URI 分类: 空串认不出类型,不拦")
        expectEqual(H.contentKind(ofURI: "missing value"), .music, "URI 分类: 不是 spotify: 开头的不拦")
        expectEqual(H(trackID: "spotify:episode:x", name: "n", artist: "").contentKind, .episode, "URI 分类: 通知提示按 Track ID 分")
    }

    // ---- 广告判定:URI 说了算,说不上来才按字段猜(02 章决策 439) ----
    // 本地文件的 URI 与标签取自真机(Spotify 桌面版「本地文件」里放四种标签的测试曲);广告的字段是样本,不是实播。
    do {
        let spotify = PlaybackPlayer.spotify.bundleIdentifier
        func snap(_ title: String, _ artist: String, _ album: String, uri: String? = nil,
                  bundle: String = PlaybackPlayer.spotify.bundleIdentifier) -> MediaControlSnapshot {
            var s = MediaControlSnapshot.forReplay(title: title, artist: artist, album: album, duration: 240, elapsedTime: 1,
                                                   playing: true, playbackRate: 1, bundleIdentifier: bundle, anchorElapsedTime: 0)
            s.isAd = uri.flatMap(H.saysAd(ofURI:))
            return s
        }
        /// 跟 `apply()` 同一串:播放器的结论 → 字段判据 → 状态机。
        func step(_ previous: Bool, new: Bool, _ s: MediaControlSnapshot, _ notice: H? = nil) -> Bool {
            let says = L.playerSaysAd(s, spotifyNotice: notice)
            let byFields = L.adBreakByFields(isSpotifyNative: s.bundleIdentifier == spotify, title: s.title ?? "", artist: s.artist ?? "",
                                             album: s.album ?? "", youTubeMusicVerdict: nil, spotifyWebVerdict: nil, playerSaysAd: says)
            return L.nextAdBreakState(previous: previous, isNewTrack: new, adByFields: byFields, pageVerdict: L.playerAdVerdict(says))
        }
        expectEqual(H.saysAd(ofURI: "spotify:ad:1234"), true, "URI 广告结论: 广告")
        expectEqual(H.saysAd(ofURI: " spotify:local:::SLA5-NoTags:240\n"), false, "URI 广告结论: 本地文件明确不是,首尾空白不计")
        expectEqual(H.saysAd(ofURI: "spotify:track:x"), false, "URI 广告结论: 曲目明确不是")
        for uri in ["spotify:episode:x", "spotify:media:x", "spotify:chapter:x", "", "missing value"] {
            expectEqual(H.saysAd(ofURI: uri), nil, "URI 广告结论: 「\(uri)」说不上来")
        }

        let locals: [(String, String, String, String)] = [
            ("SLA NoAlbum", "Lyrimuse测试 SLA", "", "spotify:local:Lyrimuse%E6%B5%8B%E8%AF%95+SLA::SLA+NoAlbum:240"),
            ("SLA NoArtist", "", "SLA Probe Album", "spotify:local::SLA+Probe+Album:SLA+NoArtist:240"),
            ("SLA NoBoth", "", "", "spotify:local:::SLA+NoBoth:240"),
            ("SLA5-NoTags", "", "", "spotify:local:::SLA5-NoTags:240"),
        ]
        for (title, artist, album, uri) in locals {
            let notice = H(trackID: uri, name: title, artist: artist, album: album)
            expectEqual(step(true, new: true, snap(title, artist, album, uri: uri)), false,
                        "Spotify 本地文件: \(title) 快照带着 URI,没有通知(App 刚启动)也不是广告")
            expectEqual(step(true, new: true, snap(title, artist, album), notice), false,
                        "Spotify 本地文件: \(title) 问不到脚本,通知说是本地文件就不是广告")
            expectEqual(step(false, new: true, snap(title, artist, album)), true,
                        "Spotify 本地文件: \(title) 脚本和通知都没有,照旧按字段算")
            expectEqual(step(true, new: false, snap(title, artist, album), notice), false,
                        "Spotify 本地文件: \(title) 先按字段判成了广告,通知晚到也收得回来")
            expectEqual(step(true, new: false, snap(title, artist, album, uri: uri)), false,
                        "Spotify 本地文件: \(title) 先按字段判成了广告,下一拍问到 URI 就收回来")
        }

        let adURI = "spotify:ad:1234"
        let adNotice = H(trackID: adURI, name: "Blinds.com", artist: "Blinds.com", album: "")
        expectEqual(step(false, new: true, snap("Blinds.com", "Blinds.com", "Blinds.com", uri: adURI)), true,
                    "Spotify 广告: 字段齐全的,URI 说是广告就是")
        expectEqual(step(false, new: true, snap("Blinds.com", "", "")), true, "Spotify 广告: 歌手、专辑空着,没有别的证据照旧认得出")
        expectEqual(step(true, new: false, snap("Blinds.com", "Blinds.com", "Blinds.com")), true,
                    "Spotify 广告: 同一条的字段后来补齐了(闪变),没有 URI 不回落")
        expectEqual(step(false, new: false, snap("Blinds.com", "Blinds.com", "Blinds.com"), adNotice), true,
                    "Spotify 广告: 字段齐全、通知晚到,到了就认")
        let previousSong = H(trackID: "spotify:track:x", name: "Lavender Haze", artist: "Taylor Swift", album: "Midnights")
        expectEqual(step(false, new: true, snap("Blinds.com", "", ""), previousSong), true,
                    "Spotify 广告: 最近一条通知还是上一首歌,不替广告作保")
        expectEqual(step(false, new: true, snap("Lavender Haze", "", ""), previousSong), true,
                    "Spotify 广告: 跟上一首歌同名、歌手和专辑空着的广告,上一首的通知不替它作保")
        expectEqual(step(false, new: true, snap("Lavender Haze", "Taylor Swift", ""), previousSong), true,
                    "Spotify 广告: 只有专辑对不上也不作保")
        expectEqual(step(false, new: true, snap("Lavender Haze", "", "Midnights"), previousSong), true,
                    "Spotify 广告: 只有歌手对不上也不作保")
        expectEqual(step(true, new: true, snap("Lavender Haze", "Taylor Swift", "Midnights"), previousSong), false,
                    "Spotify 广告: 广告放完接着的歌不带着「广告中」")
        let dj = H(trackID: "spotify:media:abc", name: "Up next", artist: "")
        expectEqual(L.playerSaysAd(snap("Up next", "", ""), spotifyNotice: dj), nil, "Spotify 广告: DJ 口播的 URI 对是不是广告说不上来")
        expectEqual(L.playerSaysAd(snap("SLA NoBoth", "", "", bundle: "com.apple.Safari"),
                                   spotifyNotice: H(trackID: "spotify:local:::SLA+NoBoth:240", name: "SLA NoBoth", artist: "")), nil,
                    "Spotify 广告: 别的播放器不看 Spotify 的通知")

        let steady = H(classifyOutput: "spotify:local:::SLA+NoBoth:240\nSLA NoBoth\n\n\nspotify:local:::SLA+NoBoth:240\n")
        expectEqual(steady?.saysAd(title: "SLA NoBoth", artist: "", album: ""), false, "Spotify 复核脚本: 五行拆成 URI 和标签,空标签照样对得上")
        let moved = H(classifyOutput: "spotify:track:x\nBlinds.com\n\n\nspotify:ad:1\n")
        expectEqual(moved?.trackID, "spotify:track:x", "Spotify 复核脚本: 读到一半换了曲仍留着 URI")
        expectEqual(moved?.saysAd(title: "Blinds.com", artist: "", album: ""), nil, "Spotify 复核脚本: 读到一半换了曲的不作数")
        expectEqual(H(classifyOutput: "spotify:ad:1")?.isAd, true, "Spotify 复核脚本: 只有 URI 一行也认得出广告")
        expectEqual(H(classifyOutput: "\n") == nil, true, "Spotify 复核脚本: Spotify 没在跑(空输出)为 nil")

        let core = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Local")
        func code(_ name: String) -> String {
            strippingCommentLines((try? String(contentsOfFile: core.appendingPathComponent(name).path, encoding: .utf8)) ?? "")
        }
        let fetch = sourceBody("private static func fetchSpotifySnapshot() -> MediaControlSnapshot? {", in: code("MediaControlClient.swift"))
        expectEqual(sourceHas(fetch, "decoded.isAd = uri.flatMap(SpotifyNotificationHint.saysAd(ofURI:))"), true,
                    "Spotify 广告接线: 脚本那份快照按 URI 带上结论")
        let lps = code("LocalPlaybackSource.swift")
        expectEqual(sourceHas(lps, "let playerSaysAd = Self.playerSaysAd(snapshot, spotifyNotice: isSpotifyEpisode ? nil : spotifyNotificationHint)"),
                    true, "Spotify 广告接线: apply() 用同一个 playerSaysAd")
        expectEqual(sourceHas(lps, "isSpotifyNative, !isSpotifyEpisode, playerSaysAd == nil {"), true,
                    "Spotify 广告接线: URI 有结论时不再问 AppleScript")
        let classify = sourceBody("private func classifySpotifyViaAppleScript(forKey key: String, title: String?, artist: String?) {", in: lps)
        expectEqual(sourceHas(classify, "guard let self, self.lastSnapshot?.trackKey == key else { return }"), true,
                    "Spotify 复核接线: 结果回来先核对还是不是同一首")
        expectEqual(sourceHas(classify, "self.spotifyNotificationHint == noticeWhenAsked,"), true,
                    "Spotify 复核接线: 等结果时来了新通知就不拿旧答案盖掉")
        expectEqual(sourceHas(classify, "answer.saysAd(title: title, artist: artist, album: album) == false else { return }"), true,
                    "Spotify 复核接线: 标签对不上的「是歌」不作数")
    }

    // ---- MediaControlClient.spotifyNoticeSaysNotMusic ----
    do {
        let spotify = PlaybackPlayer.spotify.bundleIdentifier
        func snap(_ title: String, artist: String, bundle: String) -> MediaControlSnapshot {
            .forReplay(title: title, artist: artist, album: "The Vic Mensa Show", duration: 2653, elapsedTime: 36,
                       playing: true, playbackRate: 1, bundleIdentifier: bundle, anchorElapsedTime: 0)
        }
        let title = "Durand Bernarr: Never Straight, Always Forward"
        let episode = SpotifyNotificationHint(trackID: "spotify:episode:3Qa2KSZIsGqP5rQ7oMTrEL", name: title, artist: "Vic Mensa")
        func says(_ s: MediaControlSnapshot, _ n: SpotifyNotificationHint?) -> Bool {
            MediaControlClient.spotifyNoticeSaysNotMusic(bundleID: s.bundleIdentifier ?? "", snapshot: s, notice: n)
        }
        expectEqual(says(snap(title, artist: "", bundle: spotify), episode), false, "Spotify 非音乐: 播客单集照有声内容显示,不当没在放")
        let dj = SpotifyNotificationHint(trackID: "spotify:media:abc", name: "Up next", artist: "DJ X")
        expectEqual(says(snap("Up next", artist: "DJ X", bundle: spotify), dj), true, "Spotify 非音乐: DJ 口播当没在放")
        expectEqual(episode.describesEpisode(title: "\(title) • The Vic Mensa Show", artist: ""), true,
                    "Spotify 单集: 视频单集的会话歌名带着节目名后缀,照样认得出")
        expectEqual(episode.describesEpisode(title: "Another Episode | Listen to the Podcast on Spotify", artist: ""), true,
                    "Spotify 单集: 翻别的节目页时会话歌名是网页标题,放的还是这一集")
        expectEqual(episode.describesEpisode(title: title, artist: "Durand Bernarr"), false, "Spotify 单集: 会话带着别的歌手,不是这一集")
        expectEqual(episode.describesEpisode(title: "Never", artist: "Durand Bernarr"), false, "Spotify 单集: 会话还是一首歌,不跟着单集的通知走")
        expectEqual(episode.describesEpisode(title: "", artist: ""), false, "Spotify 单集: 会话没有歌名不算")
        expectEqual(says(snap("Up next • DJ X", artist: "", bundle: spotify), dj), false, "Spotify 非音乐: 不是单集的照旧要歌名逐字相等")
        let local = SpotifyNotificationHint(trackID: "spotify:local:::Track+01:215", name: "Track 01", artist: "")
        expectEqual(says(snap("Track 01", artist: "", bundle: spotify), local), false, "Spotify 非音乐: 没有歌手的本地文件是歌")
        expectEqual(says(snap(title, artist: "", bundle: spotify), nil), false, "Spotify 非音乐: 没有通知不拦")
        let song = SpotifyNotificationHint(trackID: "spotify:track:x", name: "Soulboy", artist: "方大同")
        expectEqual(says(snap("Soulboy", artist: "方大同", bundle: spotify), song), false, "Spotify 非音乐: 歌照常报")
        let ad = SpotifyNotificationHint(trackID: "spotify:ad:1", name: "Spotify", artist: "")
        expectEqual(says(snap("Spotify", artist: "", bundle: spotify), ad), false, "Spotify 非音乐: 广告不归这道闸,仍显示「广告中」")
        expectEqual(says(snap("Up next", artist: "DJ X", bundle: "com.kkbox.desktop"), dj), false, "Spotify 非音乐: 别的播放器不看 Spotify 的通知")
    }

    // ---- SpotifyEpisodes:播客单集换成单集名 + 节目名,时长和倍速以系统会话为准 ----
    do {
        let spotify = PlaybackPlayer.spotify.bundleIdentifier
        let id = "3Qa2KSZIsGqP5rQ7oMTrEL"
        func session(_ title: String, artist: String = "", duration: Double = 100, playing: Bool = true, rate: Double = 1,
                     bundle: String = PlaybackPlayer.spotify.bundleIdentifier) -> MediaControlSnapshot {
            .forReplay(title: title, artist: artist, album: "Show", duration: duration, elapsedTime: 12, playing: playing,
                       playbackRate: rate, bundleIdentifier: bundle, anchorElapsedTime: 0)
        }
        E.reset()
        defer { E.reset() }
        expectEqual(E.episodeID(ofURI: " spotify:episode:\(id)\n"), id, "Spotify 单集: 从 URI 取 id")
        expectEqual([E.episodeID(ofURI: "spotify:track:\(id)"), E.episodeID(ofURI: "spotify:media:x"), E.episodeID(ofURI: "spotify:ad:1"),
                     E.episodeID(ofURI: "spotify:episode:"), E.episodeID(ofURI: "")], [nil, nil, nil, nil, nil], "Spotify 单集: 别的 URI 都不是单集")
        let notice = SpotifyNotificationHint(userInfo: ["Track ID": "spotify:episode:\(id)", "Name": "Ep 1", "Album": "Show", "Duration": 100_000])
        expectEqual([notice?.album, notice?.contentKind == .episode ? "episode" : ""], ["Show", "episode"], "Spotify 单集: 通知带回节目名")
        expectEqual(notice?.duration, 100, "Spotify 单集: 通知的时长是毫秒,换成秒")

        E.note(id: id, title: "Ep 1", show: "Show", script: 100)
        let known = E.episode(bundleID: spotify, title: "Ep 1", artist: "Show")
        expectEqual(known?.id, id, "Spotify 单集: 按单集名 + 节目名认得出屏上这一条")
        expectEqual(E.episode(bundleID: spotify, title: "Ep 1", artist: "Someone")?.id, nil, "Spotify 单集: 同名的歌不是这一集")
        expectEqual(E.episode(bundleID: PlaybackPlayer.applePodcasts.bundleIdentifier, title: "Ep 1", artist: "Show")?.id, nil,
                    "Spotify 单集: 别的播放器的播客不归这里")

        let video = E.noteSession(session("Ep 1 • Show", duration: 100.4, rate: 1.5), forEpisode: id)
        expectEqual([video?.sessionDuration, video?.rate, video?.originalDuration], [100.4, 1.5, 100], "Spotify 单集: 视频单集的会话取时长和倍速")
        expectEqual(video?.timelineMatchesTranscript, true, "Spotify 单集: 两边时长只差零点几秒,时间轴对得上")
        expectEqual(E.noteSession(session("Ep 1", rate: 0), forEpisode: id)?.rate, 1.5, "Spotify 单集: 开播头一两份报的 0 倍不取")
        expectEqual(E.noteSession(session("Ep 1", playing: false, rate: 1), forEpisode: id)?.rate, 1.5, "Spotify 单集: 暂停时的倍速不取")
        expectEqual(E.noteSession(session("Other | Listen to the Podcast on Spotify", duration: 300, rate: 2), forEpisode: id)?.sessionDuration, 100,
                    "Spotify 单集: 会话歌名是别的节目页时不取")
        expectEqual(E.noteSession(session("Ep 1", artist: "Singer", duration: 300), forEpisode: id)?.sessionDuration, 100,
                    "Spotify 单集: 会话还是上一首歌时不取")
        expectEqual(E.noteSession(session("Ep 1", duration: 225.7, rate: 1.5), forEpisode: id)?.timelineMatchesTranscript, false,
                    "Spotify 单集: 会话时长比原来长出一截(插了广告),时间轴对不上")
        expectEqual(E.noteSession(session("Ep 1", duration: 100), forEpisode: "unknown")?.id, nil, "Spotify 单集: 没记过的单集不认")

        let shown = E.episode(bundleID: spotify, title: "Ep 1", artist: "Show").map { E.presented(session("Ep 1 • Show", duration: 100), as: $0) }
        expectEqual([shown?.title, shown?.artist, shown?.album], ["Ep 1", "Show", ""], "Spotify 单集: 换成单集名、节目名,专辑空")
        expectEqual([shown?.duration, shown?.playbackRate, shown?.elapsedTime], [225.7, 1.5, 12], "Spotify 单集: 时长、倍速取会话的,位置不动")

        func artKey(_ title: String, _ artist: String) -> String {
            PlayerArtistFix.correctedTrackKey(bundle: spotify, artist: artist, title: title)
        }
        let episodeKey = MediaControlSnapshot.trackKey(artist: "Show", title: "Ep 1")
        expectEqual([artKey("Ep 1 • Show", ""), artKey("Ep 1", "")], [episodeKey, episodeKey], "Spotify 单集: 封面载荷按单集的身份算")
        expectEqual(artKey("Other | Listen to the Podcast on Spotify", "") == episodeKey, false, "Spotify 单集: 别的节目页的封面不挂到这一集上")
        func embedded(_ title: String, _ artist: String = "", bundle: String = spotify) -> Bool {
            E.isEmbeddedPageSession(bundleID: bundle, rawArtist: artist, rawTitle: title)
        }
        expectEqual([embedded("Ep 1 • Show"), embedded("Ep 1"), embedded("Ep 1 • Show", "Singer"), embedded("Other • Show"),
                     embedded("Ep 1 • Show", bundle: PlaybackPlayer.applePodcasts.bundleIdentifier)],
                    [true, false, false, false, false], "Spotify 单集: 只有内嵌网页那份会话的图不要")
        let empty = ApplePodcastTranscripts.lyrics(bundleID: spotify, title: "Ep 1", artist: "Show")
        expectEqual([empty?.lyrics, empty?.lyricsYRC], ["", ""], "Spotify 单集: 没有文字稿时是空的,不去歌词缓存里找")
        expectEqual(ApplePodcastTranscripts.lyrics(bundleID: spotify, title: "Song", artist: "Singer") == nil, true, "Spotify 单集: 歌照常查歌词缓存")
        E.leave()
        expectEqual(artKey("Ep 1", "") == episodeKey, false, "Spotify 单集: 放完之后封面不再按单集算")
        expectEqual(embedded("Ep 1 • Show"), false, "Spotify 单集: 放完之后不再按内嵌网页判")
        // 名字里本来就带「 • 」的单集:音频那份会话的歌名就是单集名,图照要。
        E.note(id: "dot", title: "A • B", show: "Show")
        expectEqual([embedded("A • B"), embedded("A • B • Show")], [false, true], "Spotify 单集: 单集名自己带间隔点时不误判")
        let core = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let client = (try? String(contentsOf: core.appendingPathComponent("LyrimuseCore/Local/MediaControlClient.swift"), encoding: .utf8)) ?? ""
        expectEqual(["public static func fetchArtworkExplained(", "private static func focusTargetArtwork("].map {
            sourceHas(sourceBody($0, in: client), "if SpotifyEpisodes.isEmbeddedPageSession(bundleID:")
        }, [true, true], "Spotify 单集 接线: 焦点在手和焦点被占两条取封面的路都不要内嵌网页那份的图")
        for n in 0..<9 { E.note(id: "id\(n)", title: "T\(n)", show: "S") }
        expectEqual(E.episode(bundleID: spotify, title: "Ep 1", artist: "Show")?.id, nil, "Spotify 单集: 只记最近几集")
    }

    // ---- 单集原来的长度:换曲那一下混进来的歌长不留 ----
    do {
        E.reset()
        defer { E.reset() }
        let spotify = PlaybackPlayer.spotify.bundleIdentifier
        func session(_ title: String, artist: String = "", album: String = "Show", duration: Double?) -> MediaControlSnapshot {
            .forReplay(title: title, artist: artist, album: album, duration: duration, elapsedTime: 12, playing: true,
                       playbackRate: 1, bundleIdentifier: spotify, anchorElapsedTime: 0)
        }
        // 开播那一下脚本给的是上一首歌的时长(180),下一次读数才是单集的(991.8)。
        E.note(id: "a", title: "Ep", show: "Show", script: 180)
        E.noteSession(session("Ep", duration: 991.8), forEpisode: "a")
        let healed = E.note(id: "a", title: "Ep", show: "Show", script: 991.8)
        expectEqual([healed.originalDuration, healed.timelineMatchesTranscript ? 1 : 0], [991.8, 1],
                    "Spotify 单集原长: 脚本混进来的歌长下一次读数就盖掉,文字稿照常显示")
        E.note(id: "s", title: "Ep S", show: "Show", script: 991.8)
        E.noteSession(session("Ep S", duration: 180), forEpisode: "s")
        expectEqual(E.noteSession(session("Ep S", duration: 991.8), forEpisode: "s")?.originalDuration, 991.8,
                    "Spotify 单集原长: 会话混进来的歌长同样盖得掉")
        // 插了广告:通知报原来的长度,脚本和会话都是拉长后的。
        E.note(id: "b", title: "Ep B", show: "Show", notice: 866.1, script: 991.8)
        E.noteSession(session("Ep B", duration: 991.8), forEpisode: "b")
        let stretched = E.note(id: "b", title: "Ep B", show: "Show", script: 991.8)
        expectEqual([stretched.originalDuration, stretched.timelineMatchesTranscript ? 1 : 0], [866.1, 0],
                    "Spotify 单集原长: 通知报过的留得住,插了广告照样判得出")
        expectEqual(E.note(id: "b", title: "Ep B", show: "Show", notice: 991.8, script: 991.8).originalDuration, 866.1,
                    "Spotify 单集原长: 通知后来报长了取短的")
        let unknownLength = E.note(id: "z", title: "Ep Z", show: "Show", notice: 0, script: .nan)
        expectEqual([unknownLength.originalDuration, E.note(id: "z", title: "Ep Z", show: "Show", script: .infinity).originalDuration], [nil, nil],
                    "Spotify 单集原长: 0 和非数不算")
        expectEqual(unknownLength.timelineMatchesTranscript, true, "Spotify 单集原长: 桌面版哪边都没报时长时文字稿照常显示")
        E.note(id: "c", title: "Ep C", show: "Show", script: 991.8)
        expectEqual([E.note(id: "c", title: "Ep C", show: "Show").originalDuration, E.noteSession(session("Ep C", duration: 991.5), forEpisode: "c")?.originalDuration],
                    [991.8, 991.5], "Spotify 单集原长: 脚本这次没报的沿用上次,会话报得更短的取会话")

        // 放到一半才启动 App:通知没见过,脚本和会话报的都是连广告一起的。原长 / 文字稿末尾随文字稿来(真单集的数)。
        func midway(_ id: String, session total: Double, notice: Double? = nil, original: Double?, end: Double?) -> E.Episode? {
            E.reset()
            E.note(id: id, title: id, show: "Show", notice: notice, script: total)
            E.noteSession(session(id, duration: total), forEpisode: id)
            let known = E.noteTranscript(.init(episode: id, lrc: "x", yrc: "", originalDuration: original, end: end), forEpisode: id)
            // 下一拍重新读一遍,记下的还在。
            return known == nil ? nil : E.note(id: id, title: id, show: "Show", script: total)
        }
        func plans(_ e: E.Episode?) -> [E.TranscriptPlan?] { [e?.transcriptPlan(aligning: false), e?.transcriptPlan(aligning: true)] }
        func inserted(_ e: E.Episode?) -> Double { ((e?.insertedSecs ?? 0) * 1000).rounded() / 1000 }
        let upFirst = midway("upfirst", session: 874.449, original: 762.383, end: 761.75)
        expectEqual([inserted(upFirst), upFirst?.originalDuration], [112.066, 762.383], "Spotify 单集放到一半: 本机元数据说得出原长,认得出插了广告")
        expectEqual([upFirst?.insertedAds(follows: false), upFirst?.insertedAds(follows: true)],
                    [.init(transcriptFound: true, follows: false), .init(transcriptFound: true, follows: true)], "Spotify 单集插了广告: 拿到过文字稿的记着,下一拍还在")
        expectEqual(plans(upFirst), [.hidden, .byEar(inserted: upFirst?.insertedSecs ?? 0)], "Spotify 单集放到一半: 插了广告的,没开「跟随声音」不显示,开着听声音对")
        let gooaye = midway("gooaye", session: 3040.575, original: 3040.574, end: 3039.11)
        expectEqual(gooaye?.insertedAds(follows: false) == nil, true, "Spotify 单集插了广告: 没插的没有这一项")
        expectEqual(plans(gooaye), [.asIs, .asIs], "Spotify 单集放到一半: 没插广告的照常显示,不去听")
        let noted = midway("noted", session: 874.449, notice: 762.383, original: nil, end: 761.75)
        expectEqual([inserted(noted), plans(noted)[0] == .hidden ? 1 : 0], [112.066, 1], "Spotify 单集原长: 见过开播那条通知的,没有元数据照样认得出")
        let guessed = midway("guessed", session: 874.449, original: nil, end: 761.75)
        expectEqual([inserted(guessed), plans(guessed)[0] == .hidden ? 1 : 0, plans(guessed)[1] == .byEar(inserted: guessed?.insertedSecs ?? 0) ? 1 : 0],
                    [112.699, 1, 1], "Spotify 单集放到一半: 元数据里没有,会话比文字稿末尾长出一大截就当插了广告")
        expectEqual([10.9, 19.9].map { tail in plans(midway("tail", session: 1000 + tail, original: nil, end: 1000))[0] }, [.asIs, .asIs],
                    "Spotify 单集放到一半: 元数据里没有,片尾音乐那么长的尾巴不当广告")
        E.reset()
        E.note(id: "whole", title: "whole", show: "Show", notice: 1060, noticeAtStart: true, script: 1060)
        E.noteSession(session("whole", duration: 1060), forEpisode: "whole")
        let quietTail = E.noteTranscript(.init(episode: "whole", lrc: "x", yrc: "", originalDuration: nil, end: 1000), forEpisode: "whole")
        expectEqual([plans(quietTail), plans(E.note(id: "whole", title: "whole", show: "Show", script: 1060))], [[.asIs, .asIs], [.asIs, .asIs]],
                    "Spotify 单集原长: 见过从头开播的通知、跟会话一样长的,片尾再长也不当广告")
        expectEqual(plans(midway("resumed", session: 874.449, notice: 874.449, original: nil, end: 761.75))[0], .hidden,
                    "Spotify 单集原长: 中途才发的通知报的可能已经连广告一起算,照旧看文字稿的末尾")
        expectEqual([["Playback Position": 0.0], ["Playback Position": 0.4], ["Playback Position": 12.0], [:]].map { (position: [String: Double]) in
            SpotifyNotificationHint(userInfo: position.reduce(into: ["Track ID": "spotify:episode:x"] as [AnyHashable: Any]) { $0[$1.key] = $1.value })?.atStart
        }, [true, true, false, false], "Spotify 单集原长: 通知发在从头开播那一刻才算")
        expectEqual(plans(midway("credits", session: 1060, original: 1060, end: 1000)), [.asIs, .asIs], "Spotify 单集原长: 元数据说没插广告,片尾再长也照常显示")
        expectEqual(plans(midway("bare", session: 874.449, original: nil, end: nil)), [.asIs, .asIs], "Spotify 单集原长: 哪儿都没说过原长、也没有末尾的照常显示")
        expectEqual(E.noteTranscript(.init(episode: "other", lrc: "x", yrc: "", originalDuration: 1), forEpisode: "bare") == nil, true,
                    "Spotify 单集原长: 别的单集的文字稿不拿来用")
        let shownBody = sourceBody("private static func shownSpotifyEpisode(", in: (try? String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local/MediaControlClient.swift"), encoding: .utf8)) ?? "")
        let order = ["SpotifyEpisodes.noteTranscript(found", "let plan = ", "ApplePodcastTranscripts.transcript(episodeID:"].map { shownBody.range(of: $0)?.lowerBound }
        expectEqual(!order.contains(nil) && order.compactMap { $0 } == order.compactMap { $0 }.sorted(), true,
                    "Spotify 单集原长(接线): 先记下原长再决定显不显示,不先闪一下错位的")
        E.reset()

        // 脚本、通知都问不到:按会话的样子认,不当广告。
        E.reset()
        let unknown = E.noteUnidentified(session("Ep", duration: 991.8))
        expectEqual([unknown?.id, unknown?.title, unknown?.show], ["", "Ep", "Show"], "Spotify 单集 没有脚本: 没有歌手的长内容按单集算")
        expectEqual(E.episode(bundleID: spotify, title: "Ep", artist: "Show") != nil, true, "Spotify 单集 没有脚本: 屏上这一条认得出")
        expectEqual([session("Ad", duration: 30), session("Ad", duration: 119), session("Ad", duration: nil), session("Song", artist: "Singer", duration: 300),
                     session("", duration: 300)].map { E.noteUnidentified($0) == nil }, [true, true, true, true, true],
                    "Spotify 单集 没有脚本: 广告那么短的、没报时长的、有歌手的、没歌名的都不认")
        expectEqual(E.noteUnidentified(.forReplay(title: "Clip", artist: "", album: "", duration: 600, elapsedTime: 12, playing: true, playbackRate: 1,
                                                  bundleIdentifier: "com.apple.Safari", anchorElapsedTime: 0)) == nil, true,
                    "Spotify 单集 没有脚本: 别的 App 没有歌手的长内容不认")
        // 认不出 id 的几集共用一格,换了一集就从头记。
        var sped = session("Ep", duration: 991.8).withPlaybackRate(1.5, elapsed: 12)
        E.noteUnidentified(sped)
        sped = .forReplay(title: "Next Ep", artist: "", album: "", duration: 700, elapsedTime: 0, playing: true, playbackRate: 0,
                          bundleIdentifier: spotify, anchorElapsedTime: 0)
        let next = E.noteUnidentified(sped)
        expectEqual([next?.title, next?.show, next?.rate.map { "\($0)" }], ["Next Ep", "", nil],
                    "Spotify 单集 没有脚本: 换了一集不沿用上一集的节目名和倍速")
        expectEqual(E.note(id: "", title: "Next Ep", show: "").sessionDuration, 700, "Spotify 单集 没有脚本: 还是这一集的照旧沿用")
        E.reset()
        E.note(id: "k", title: "Short", show: "Show", script: 60)
        expectEqual(E.noteUnidentified(session("Short • Show", duration: 60))?.id, "k", "Spotify 单集 没有脚本: 前面认出来过的那一集不看长短")

        let key = EpisodeCover.encode(title: "Ep", artist: "Show", url: URL(string: "https://i.scdn.co/image/x")!)
        expectEqual([EpisodeCover.url(title: "Ep", artist: "Show", in: key)?.absoluteString, EpisodeCover.url(title: "Ep", artist: "Singer", in: key)?.absoluteString,
                     EpisodeCover.url(title: "Song", artist: "Show", in: key)?.absoluteString, EpisodeCover.url(title: "Ep", artist: "Show", in: nil)?.absoluteString,
                     EpisodeCover.url(title: "Ep", artist: "Show", in: ["title": "Ep", "artist": "Show", "url": "file:///x"])?.absoluteString],
                    ["https://i.scdn.co/image/x", nil, nil, nil, nil], "停播页单集封面: 存着的就是这一集才用,只认 https")
        expectEqual([EpisodeCover.offersAlbum(title: "Ep", artist: "Show", player: .spotify, in: key), EpisodeCover.offersAlbum(title: "Song", artist: "Show", player: .spotify, in: key),
                     EpisodeCover.offersAlbum(title: "Song", artist: "Show", player: .appleMusic, in: nil),
                     EpisodeCover.offersAlbum(title: "X", artist: "Y", player: .applePodcasts, in: nil), EpisodeCover.offersAlbum(title: "X", artist: "Y", player: .weread, in: nil)],
                    [false, true, true, false, false], "停播页前往专辑: 上次是单集或书就不给,歌照给")

        expectEqual([LocalPlaybackSource.countsLyricsResult(hasContent: false, usesTranscript: true), LocalPlaybackSource.countsLyricsResult(hasContent: true, usesTranscript: true),
                     LocalPlaybackSource.countsLyricsResult(hasContent: false, usesTranscript: false)], [false, true, true],
                    "遥测: 没有文字稿的单集不算没找到歌词,有文字稿的、搜不到词的歌照记")

        // 网页里读到的文字稿跟引擎那几份一样只有属主可读写。
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-selftest-transcript-\(UUID().uuidString)")
        FileIO.createDirectory(dir)
        ApplePodcastTranscripts.useDirectory(dir)
        defer { ApplePodcastTranscripts.useDirectory(nil); FileIO.remove(dir) }
        let page = dir.appendingPathComponent(ApplePodcastTranscripts.pageFileName)
        expectEqual(ApplePodcastTranscripts.deliverPageTranscript(Data("{}".utf8), episodeID: "a"), true, "Spotify 网页版文字稿: 写给引擎")
        expectEqual((try? FileManager.default.attributesOfItem(atPath: page.path))?[.posixPermissions] as? Int, 0o600,
                    "Spotify 网页版文字稿: 文件只有属主可读写")
    }

    // ---- Spotify 网页版的播客单集 ----
    do {
        E.reset()
        defer { E.reset() }
        let spotify = PlaybackPlayer.spotify.bundleIdentifier, safari = "com.apple.WebKit.GPU", firefox = "org.mozilla.firefox", id = "1111111111111111111111"
        E.note(id: id, title: "Ep 1", show: "Show", script: 100)
        let first = E.noteWeb(id: id, title: "Ep 1", show: "Show", bundleID: safari, publisher: "Host", originalDuration: nil, sessionDuration: 100.05)
        expectEqual([first.originalDuration, first.sessionDuration], [nil, 100.05], "Spotify 网页版单集: 桌面版记下的长度不带过来")
        expectEqual(first.timelineMatchesTranscript, false, "Spotify 网页版单集: 不知道原长时文字稿先不显示")
        func matches(original: Double?, session: Double?) -> Bool {
            E.noteWeb(id: id, title: "Ep 1", show: "Show", bundleID: safari, publisher: "Host", originalDuration: original, sessionDuration: session)
                .timelineMatchesTranscript
        }
        expectEqual([matches(original: 100, session: 100.05), matches(original: nil, session: nil), matches(original: 100, session: 102.5),
                     matches(original: 100, session: 30)],
                    [true, true, false, false], "Spotify 网页版单集: 一样长才显示文字稿,没报的沿用上次;插了广告、试听片段都不显示")
        expectEqual([E.episode(bundleID: safari, title: "Ep 1", artist: "Show")?.id, E.episode(bundleID: spotify, title: "Ep 1", artist: "Show")?.id,
                     E.episode(bundleID: firefox, title: "Ep 1", artist: "Show")?.id], [id, id, nil],
                    "Spotify 网页版单集: 桌面版和各浏览器各记各的")
        let json = #"{"bundleIdentifier":"\#(safari)","title":"Ep 1","artist":"Host","album":"Show","playing":true,"elapsedTime":12,"duration":100.05,"playbackRate":1.5}"#
        let shown = (try? JSONDecoder().decode(MediaControlSnapshot.self, from: Data(json.utf8))).map { E.presented($0, as: first) }
        expectEqual([shown?.title, shown?.artist, shown?.album], ["Ep 1", "Show", ""], "Spotify 网页版单集: 歌手换成节目名,专辑空")
        expectEqual([shown?.playbackRate, shown?.elapsedTime, shown?.duration], [1.5, 12, 100.05], "Spotify 网页版单集: 倍速、位置、时长都用会话的")
        expectEqual(PlayerArtistFix.correctedTrackKey(bundle: safari, artist: "Host", title: "Ep 1"), MediaControlSnapshot.trackKey(artist: "Show", title: "Ep 1"),
                    "Spotify 网页版单集: 封面载荷按单集的身份算")
        expectEqual(E.isEmbeddedPageSession(bundleID: safari, rawArtist: "Host", rawTitle: "Ep 1"), false, "Spotify 网页版单集: 会话带的就是单集封面,照要")
        E.leave()
        expectEqual(E.episode(bundleID: safari, title: "Ep 1", artist: "Show")?.id, id, "Spotify 网页版单集: 桌面版换歌不影响网页版")
        expectEqual(ApplePodcastTranscripts.lyrics(bundleID: safari, title: "Ep 1", artist: "Show")?.lyrics, "", "Spotify 网页版单集: 没有文字稿时不去歌词缓存里找")
    }

    // ---- 快照脚本读到一半 Spotify 换了一条 ----
    // 常驻 osascript 那份脚本原文在 JavaScriptCore 里跑,Spotify 换成桩:每读一个属性算一次 Apple Event,第 n 次之前换到下一条。
    // 不管断在哪一步,交出来的歌名、歌手、专辑、时长、URI 都得是同一条的,不能拼成「上一首的歌名 + 节目名」。
    do {
        let song = SpotifyStub(uri: "spotify:track:A", title: "Song", artist: "Singer", album: "Album", duration: 180)
        let next = SpotifyStub(uri: "spotify:track:B", title: "Next", artist: "Singer", album: "Other", duration: 200)
        let episode = SpotifyStub(uri: "spotify:episode:1111111111111111111111", title: "Ep 1", artist: "", album: "Show", duration: 3200)
        // 歌手、专辑都跟节目同名的歌。
        let sameName = SpotifyStub(uri: "spotify:track:C", title: "Theme", artist: "Show", album: "Show", duration: 90)
        let steady = spotifyScriptReading(from: song, to: next, switchBefore: nil)
        expectEqual(steady.item, song, "Spotify 快照: 没换歌时原样交出")
        expectEqual(steady.events, 8, "Spotify 快照: 没换歌时只比逐项读一遍多问一次 URI")
        for (from, to, name) in [(song, episode, "歌 → 单集"), (episode, song, "单集 → 歌"), (song, next, "歌 → 歌"),
                                 (sameName, episode, "跟节目同名的歌 → 单集"), (episode, sameName, "单集 → 跟节目同名的歌")] {
            let readings = (0...steady.events).map { spotifyScriptReading(from: from, to: to, switchBefore: $0) }
            expectEqual(readings.indices.filter { readings[$0].item != from && readings[$0].item != to }, [],
                        "Spotify 快照: \(name),断在哪一步都不拼成混合的一条")
            expectEqual(readings.first?.item, to, "Spotify 快照: \(name),换完了读到的是新的一条")
            expectEqual(readings.map(\.events).max() ?? 0 <= steady.events + 5, true, "Spotify 快照: \(name),换到一半最多重读一遍")
        }
        expectEqual(spotifyScriptReading(from: song, to: next, switchBefore: nil, flapping: true).item, nil,
                    "Spotify 快照: 一直对不上就当没问到,不交拼起来的")
    }

    // ---- Spotify 单集的接线 ----
    do {
        let sourcesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ path: String) -> String {
            guard let text = try? String(contentsOfFile: sourcesRoot.appendingPathComponent(path).path, encoding: .utf8) else { return "" }
            return strippingCommentLines(text)
        }
        let source = code("LyrimuseCore/Local/LocalPlaybackSource.swift"), client = code("LyrimuseCore/Local/MediaControlClient.swift")
        expectEqual(sourceHas(sourceBody("private func publishPlaybackState(", in: source), "spoken: projected ? nil : spotifyEpisode\n? true :"), true,
                    "Spotify 单集接线: 换到单集那一拍就写明是有声内容,引擎不先当歌搜词")
        expectEqual(sourceHas(sourceBody("private func apply(_ parentSnapshot: MediaControlSnapshot) {", in: source),
                              "isSpotifyNative: isSpotifyNative && !isSpotifyEpisode,"), true,
                    "Spotify 单集接线: 专辑空的单集不判成广告")
        expectEqual(sourceHas(sourceBody("private static func fetchSpotifySnapshot() -> MediaControlSnapshot? {", in: client),
                              "return presentingSpotifyEpisode("), true, "Spotify 单集接线: 脚本那份换成单集的写法")
        expectEqual(sourceHas(sourceBody("private static func adaptedSnapshot(", in: client), "return spotifyWebReading(mediaControl, bundleID: bundleID)"), true,
                    "Spotify 网页版单集接线: 浏览器的会话去页面里认单集")
        let publish = sourceBody("private func publishPlaybackState(", in: source)
        expectEqual(publish.contains("pendingUntil("), false, "Spotify 网页版单集接线: 没认出来也立刻写给引擎,歌不多等")
        expectEqual(sourceHas(publish, "let spokenPending = !spotifyEpisode && spotifyTrackID == nil\n&& SpotifyWebEpisodeProbe.shared.undecided("), true,
                    "Spotify 网页版单集接线: 没认出来时标给引擎,有曲目 ID 的是歌不标")
        expectEqual(sourceHas(publish, "spokenPending: !projected && spokenPending ? true : nil,"), true, "Spotify 网页版单集接线: 标记交给播放状态")
        expectEqual(sourceHas(sourceBody("public func spokenAudioPendingUntil(", in: source), "SpotifyWebEpisodeProbe.shared.pendingUntil("), true,
                    "Spotify 网页版单集接线: 没认出来之前不推 Discord")
        expectEqual(client.contains("let mediaControl = spotifyEpisodeFromNotice(mediaControl)"), true,
                    "Spotify 单集接线: 问不到脚本时按通知认单集")
        let fromNotice = sourceBody("private static func spotifyEpisodeFromNotice(", in: client)
        expectEqual(sourceHas(fromNotice, "if notice?.matches(title: session.title, artist: session.artist) != true,\nlet episode = SpotifyEpisodes.noteUnidentified(session) {"), true,
                    "Spotify 单集接线: 脚本、通知都没说是什么时按会话认,通知说了的听通知的")
        expectEqual(sourceHas(sourceBody("private static func playerContentNotMusic(", in: client), "SpotifyWebEpisodeProbe.shared.knownNotMusic("), true,
                    "Spotify 网页版非歌接线: 页面说不是歌的当没在放音乐")
        expectEqual(sourceHas(client, "spotifyEpisodeLogged[episode.bundleID] = episode.id + transcriptState"), true,
                    "Spotify 单集接线: 桌面版和各浏览器的日志各记各的")
        expectEqual(sourceHas(sourceBody("private func noteLyricsTelemetry(", in: source), "Self.countsLyricsResult(hasContent: hasContent, usesTranscript: currentTrackUsesTranscript)"), true,
                    "Spotify 单集接线: 遥测按有没有文字稿决定记不记")
        expectEqual(sourceHas(sourceBody("public func noteSpotifyArtwork(", in: source), "rememberEpisodeCover(url)"), true, "停播页单集封面接线: 图床地址到了就存")
        expectEqual(sourceHas(code("lyrimuse/UI/MiniIdleStandby.swift"), "?? EpisodeCover.url(title: title, artist: artist, in:"), true, "停播页单集封面接线: 缓存里没有就用存着的")
        let idle = code("lyrimuse/UI/IdleStandbyView.swift")
        expectEqual([idle.contains("EnrichCacheReader.coverURL("), idle.components(separatedBy: ").coverURL()").count == 3], [false, true],
                    "停播页单集封面接线: 完整停播页取封面跟迷你那页走同一个入口")
        expectEqual(idle.components(separatedBy: "if offersAlbum {\n").count, 3, "停播页前往专辑接线: 两处按钮都看是不是单集")

        // 有声内容不当歌的几个入口。
        let spoken = "ListeningStatsHub.shared.nowPlayingIsSpoken", spokenTrigger = "ListeningStatsHub.shared.$nowPlayingIsSpoken"
        let lastfm = code("lyrimuse/Settings/LastfmLoveModel.swift"), brainz = code("lyrimuse/Settings/ListenBrainzLoveModel.swift")
        expectEqual([sourceHas(sourceBody("private static func resolveTarget() -> Target? {", in: lastfm), "!" + spoken), lastfm.contains(spokenTrigger)], [true, true],
                    "有声内容接线: 在 Last.fm 上喜欢没有目标,标记晚到时重算")
        expectEqual([sourceHas(sourceBody("private func recompute() {", in: brainz), "!" + spoken), brainz.contains(spokenTrigger)], [true, true],
                    "有声内容接线: 在 ListenBrainz 上喜欢没有目标,也不为它拿录音号,标记晚到时重算")
        let notes = code("lyrimuse/UI/EditorialNotes.swift")
        expectEqual([sourceHas(notes, "currentKey = \(spoken) ? \"spoken|\" + track.key : track.key\nguard !\(spoken) else {"), notes.contains(spokenTrigger)], [true, true],
                    "有声内容接线: 不查歌曲、专辑、歌手简介,在飞的结果作废")
        let gate = "currentTrackUsesTranscript"
        for (path, needle) in [("lyrimuse/UI/LyricsWindowView.swift", "state.offersSearch && !playback.\(gate)"),
                               ("lyrimuse/UI/LyricsWindowView.swift", "!lyricsOnHold && !playback.\(gate)"),
                               ("lyrimuse/UI/NotchLyricsView+Expanded.swift", "case .searchLyrics: return !playback.\(gate)"),
                               ("lyrimuse/MenuBar/MenuBarPanel.swift", "enabled: !playback.\(gate)"),
                               ("lyrimuse/MenuBar/MenuBarStatusMenu.swift", gate), ("lyrimuse/UI/OverlayQuickSettingsMenu.swift", gate),
                               ("lyrimuse/MenuBar/MenuBarPanelLyricsManagerQuick.swift", gate), ("lyrimuse/LyricsManager/LyricsQuickSearchWindow.swift", gate)] {
            expectEqual(sourceHas(code(path), needle), true, "文字稿接线: \(path) 不给搜索歌词")
        }
        expectEqual(sourceHas(source, "let usesTranscript = transcript != nil"), true, "文字稿接线: 词来自字幕、文字稿时标出来")
    }

    // ---- SpotifyPositionProbe.parseProbeOutput ----
    do {
        let art = "https://i.scdn.co/image/ab67616d0000b273bb54dde68cd23e2a268ae0f5"
        let ok = P.parseProbeOutput("123456|spotify:track:5jQI2r1RdgtuT8S3iG8zFC|\(art)\n")
        expectEqual(ok?.position, 123.456, "探针输出: 毫秒整数 → 秒")
        expectEqual(ok?.uri, "spotify:track:5jQI2r1RdgtuT8S3iG8zFC", "探针输出: 第二段是 URI")
        expectEqual(ok?.artworkURL?.absoluteString, art, "探针输出: 第三段是图床地址")
        let adOut = P.parseProbeOutput("2000|spotify:ad:abc|missing value")
        expectEqual(adOut?.position, 2.0, "探针输出: 广告也有位置")
        expectEqual(adOut?.uri, "spotify:ad:abc", "探针输出: 广告 URI 原样带回")
        expectEqual(adOut?.artworkURL, nil, "探针输出: missing value 不是地址")
        expectEqual(P.parseProbeOutput("12.5")?.position, 12.5, "探针输出: 旧形态(裸秒数)仍能解析")
        expectEqual(P.parseProbeOutput("") == nil, true, "探针输出: 空串(Spotify 没在跑)→ nil")
        expectEqual(P.parseProbeOutput("   \n") == nil, true, "探针输出: 只有空白 → nil")
        expectEqual(P.parseProbeOutput("abc|x|y") == nil, true, "探针输出: 位置解析不出来 → 整条作废")
        expectEqual(P.parseProbeOutput("1500|")?.uri, nil, "探针输出: URI 为空当没有")
        expectEqual(P.parseProbeOutput("1500|spotify:track:x|https://evil.example/x")?.artworkURL, nil, "探针输出: 别家主机的地址不收")
    }

    // ---- SpotifyURI.deepLink:「在 Spotify 中显示」的深链----
    // 曲目 ID 是真机缓存里的真实值(spotify_track_id);节目 ID 只是形状对的样例。
    do {
        expectEqual(SpotifyURI.deepLink("spotify:track:0WbMK4wrZ1wFSty9F7FCgu")?.absoluteString,
                    "spotify:track:0WbMK4wrZ1wFSty9F7FCgu", "深链: 曲目 URI 原样成链")
        expectEqual(SpotifyURI.deepLink(" spotify:track:0WbMK4wrZ1wFSty9F7FCgu\n")?.absoluteString,
                    "spotify:track:0WbMK4wrZ1wFSty9F7FCgu", "深链: 首尾空白剔掉")
        expectEqual(SpotifyURI.deepLink("spotify:episode:5aWVx8FGdvhY5r6AmN0vRq")?.absoluteString,
                    "spotify:episode:5aWVx8FGdvhY5r6AmN0vRq", "深链: 播客节目也有页可跳")
        expectEqual(SpotifyURI.deepLink("spotify:ad:5aWVx8FGdvhY5r6AmN0vRq"), nil, "深链: 广告没有页可跳")
        expectEqual(SpotifyURI.deepLink("spotify:local:a:b:c:1"), nil, "深链: 本地文件没有页可跳")
        expectEqual(SpotifyURI.deepLink("spotify:track:short"), nil, "深链: ID 不是 22 位不转发")
        expectEqual(SpotifyURI.deepLink("spotify:track:0WbMK4wrZ1wFSty9F7FCg/"), nil, "深链: ID 含非字母数字不转发")
        expectEqual(SpotifyURI.deepLink("spotify:track:0WbMK4wrZ1wFSty9F7FCgu:play"), nil,
                    "深链: 多出来的段不认(别顺手把 :play 自动播放形态转发出去)")
        expectEqual(SpotifyURI.deepLink("https://open.spotify.com/track/0WbMK4wrZ1wFSty9F7FCgu"), nil, "深链: 网页链接不是 URI")
        expectEqual(SpotifyURI.deepLink(""), nil, "深链: 空串 → nil")
    }

    // ---- MusicPlaybackController.spotifyPlaybackState(fromModePart:):随机 / 循环两颗键的可用性闸 ----
    do {
        func mode(_ part: String) -> M.MusicPlaybackMode? { M.spotifyPlaybackState(fromModePart: part)?.mode }
        func options(_ part: String) -> M.PlaybackModeOptions? { M.spotifyPlaybackState(fromModePart: part)?.options }
        expectEqual(mode("true;true"), .shuffle, "随机闸: 开着且允许 → 随机")
        expectEqual(mode("false;true"), .list, "随机闸: 关着且允许 → 列表")
        expectEqual(mode("false;false"), nil, "随机闸: 不允许随机(也没有循环那两截)→ nil,整组不显示")
        expectEqual(mode("true;false"), nil, "随机闸: 就算读到开着,不允许改也不显示")
        expectEqual(mode("true"), .shuffle, "随机闸: 老形态只有一截,默认允许")
        expectEqual(mode("false;nil"), .list, "随机闸: 第二截读不出来当允许 —— 只在明确说不时才隐藏")
        expectEqual(mode("nil;true"), nil, "随机闸: 第一截读不出来 → nil")
        expectEqual(mode(""), nil, "随机闸: 空串(Spotify 没在跑)→ nil")
        expectEqual(mode(" true ; true "), .shuffle, "随机闸: 两截各自剔空白")
        expectEqual(options("false;true"), M.PlaybackModeOptions([.shuffle]), "循环闸: 老形态没有循环那两截 → 只有随机")
        expectEqual(mode("false;true;true;true"), .repeatAll, "循环闸: 循环开着且允许 → 列表循环")
        expectEqual(options("false;true;true;true"), M.PlaybackModeOptions([.shuffle, .repeatAll]),
                    "循环闸: 两样都允许 → 随机、列表循环,没有单曲循环")
        expectEqual(mode("true;true;true;true"), .shuffle, "循环闸: 随机和循环都开着 → 随机(优先级同 Apple Music)")
        expectEqual(mode("false;true;true;false"), .list, "循环闸: 循环开着但不允许改 → 按列表显示")
        expectEqual(options("false;true;true;false"), M.PlaybackModeOptions([.shuffle]), "循环闸: 不允许改循环 → 循环键不显示")
        expectEqual(options("false;false;false;true"), M.PlaybackModeOptions([.repeatAll]), "循环闸: 只允许改循环 → 随机键不显示")
        expectEqual(mode("true;false;false;true"), .list, "循环闸: 随机开着但不允许改、循环允许 → 按列表显示")
        expectEqual(options("false;true;nil;true"), M.PlaybackModeOptions([.shuffle]), "循环闸: repeating 读不出来 → 当没有循环")
        expectEqual(mode("false;false;false;false"), nil, "循环闸: 两样都不允许 → nil,整组不显示")
    }

    // ---- 循环键下一档、能切哪几档 ----
    do {
        expectEqual([Mode.list, .shuffle, .repeatAll, .repeatOne].map { $0.nextRepeat(allowsRepeatOne: true) },
                    [Mode.repeatAll, .repeatAll, .repeatOne, .list], "循环键(有单曲循环): 关 → 列表循环 → 单曲循环 → 关")
        expectEqual([Mode.list, .shuffle, .repeatAll].map { $0.nextRepeat(allowsRepeatOne: false) },
                    [Mode.repeatAll, .repeatAll, .list], "循环键(没有单曲循环): 关 ↔ 列表循环")
        expectEqual([Mode.list, .shuffle, .repeatAll, .repeatOne].map { O([.shuffle, .repeatAll]).allows($0) },
                    [true, true, true, false], "能切哪几档: Spotify 两样都允许时够不到单曲循环")
        expectEqual([Mode.list, .shuffle, .repeatAll, .repeatOne].map { O.all.allows($0) }, [true, true, true, true],
                    "能切哪几档: Apple Music / Kaset 四档都能切")
        expectEqual(O([]).allows(.list), true, "能切哪几档: 列表一直能切")
    }

    // ---- 设模式时上次没读到模式(锁屏、窗口关着):当场重读再判,不按空集合降成列表 ----
    do {
        var rereads = 0
        func write(_ target: M.MusicPlaybackMode, known: M.PlaybackModeOptions?,
                   reread: M.PlaybackModeState?) -> M.PlaybackModeState? {
            M.playbackModeWrite(target, known: known, reread: { rereads += 1; return reread })
        }
        let kuwo = M.PlaybackModeState(mode: .list, options: .all)
        expectEqual(write(.shuffle, known: nil, reread: kuwo), M.PlaybackModeState(mode: .shuffle, options: .all),
                    "设模式(上次没读到): 重读到四档都能切 → 写随机,不降成列表")
        expectEqual(write(.repeatOne, known: nil, reread: kuwo)?.mode, .repeatOne, "设模式(上次没读到): 单曲循环照样写")
        expectEqual(rereads, 2, "设模式(上次没读到): 每次都当场重读")
        expectEqual(write(.shuffle, known: nil, reread: nil) == nil, true, "设模式(重读也没读到): 这次不写")
        rereads = 0
        expectEqual(write(.shuffle, known: .all, reread: nil)?.mode, .shuffle, "设模式(读到过): 按上次的能切哪几档")
        expectEqual(write(.repeatAll, known: [.shuffle, .repeatOne], reread: kuwo)?.mode, .list,
                    "设模式(读到过): 够不到的档照旧落到列表")
        expectEqual(rereads, 0, "设模式(读到过): 不重读")
        expectEqual(write(.repeatAll, known: nil, reread: M.PlaybackModeState(mode: .list, options: [.shuffle, .repeatOne]))?.mode,
                    .list, "设模式(上次没读到): 重读到的档里没有也落到列表")
    }
}

// ---- 网页版 Spotify:浏览器位置探针输出的第三段是封面地址----
// 地址是 Safari 里 open.spotify.com 播放时 `img[data-testid=cover-art-image]` 的真实 src(300 档 webp)。
@MainActor
func runSpotifyWebProbeReadingTests() {
    let art = "https://i.scdn.co/image/ab67616d0000e1a3189e41798cd255d340b21be9"
    let r = B.parseReading(fromPageOutput: "\"168|0|\(art)\"")
    expectEqual(r?.seconds, 168, "网页探针: 三段输出的秒数")
    expectEqual(r?.artworkURL?.absoluteString, art, "网页探针: 第三段是 Spotify 图床地址")
    expectEqual(B.parseReading(fromPageOutput: "168|0")?.seconds, 168, "网页探针: YouTube Music 两段输出秒数照旧")
    expectEqual(B.parseReading(fromPageOutput: "168|0")?.artworkURL, nil, "网页探针: 两段输出没有封面")
    expectEqual(B.parseReading(fromPageOutput: "168|1|\(art)") == nil, true, "网页探针: 暂停的读数整条不要,带封面也不要")
    expectEqual(B.parseReading(fromPageOutput: "168|0|")?.artworkURL, nil, "网页探针: 封面段为空当没有")
    expectEqual(B.parseReading(fromPageOutput: "168|0|https://evil.example/x.jpg")?.artworkURL, nil, "网页探针: 别家主机不收")
    expectEqual(B.parseReading(fromPageOutput: "NOTFOUND") == nil, true, "网页探针: NOTFOUND → nil")
    expectEqual(B.parseReading(fromPageOutput: "") == nil, true, "网页探针: 空输入 → nil")
    expectEqual(B.parseSeconds(fromPageOutput: "168|0|\(art)"), 168, "网页探针: 老入口 parseSeconds 对三段输出仍给秒数")
    expectEqual(B.parseSeconds(fromPageOutput: "\"168|1\""), nil, "网页探针: 老入口的暂停语义不变")
    if let url = r?.artworkURL {
        expectEqual(SpotifyArtworkURL.downloadCandidates(for: url).first?.absoluteString,
                    "https://i.scdn.co/image/ab67616d000082c1189e41798cd255d340b21be9",
                    "网页探针: 300 档 webp 地址同样能换到 82c1 原图(实测 2000×2000)")
    }
}

/// 桩 Spotify 里的一条。
private struct SpotifyStub: Codable, Equatable {
    let uri: String?
    let title: String
    let artist: String
    let album: String
    let duration: Double
}

/// 快照脚本交出的那份 JSON 里要核对的几项。
private struct SpotifyScriptReading: Decodable {
    let spotifyURI: String?
    let title: String
    let artist: String
    let album: String
    let duration: Double
}

/// 在 JavaScriptCore 里跑一次常驻 osascript 的 `spotify` 请求。`switchBefore`:第几次 Apple Event(从 0 数)之前换到 `to`;
/// `flapping`:每次 Apple Event 都换。返回脚本交出的那一条(回 null 或跑不起来为 nil)和一共发了几次 Apple Event。
private func spotifyScriptReading(from: SpotifyStub, to: SpotifyStub, switchBefore: Int?, flapping: Bool = false) -> (item: SpotifyStub?, events: Int) {
    guard let ctx = JSContext(), let items = try? JSONEncoder().encode([from, to]) else { return (nil, 0) }
    ctx.evaluateScript("""
    var items = \(String(decoding: items, as: UTF8.self)), events = 0, written = '', asked = false;
    var ask = pick => () => {
        const n = events++;
        const i = \(flapping) ? n % 2 : \(switchBefore.map(String.init) ?? "Infinity") <= n ? 1 : 0;
        return pick(items[i]);
    };
    var ObjC = { import: () => {} };
    var lyrimuseReader = () => ({
        playerState: ask(() => 'playing'), playerPosition: ask(() => 1),
        currentTrack: { spotifyUrl: ask(i => i.uri), name: ask(i => i.title), artist: ask(i => i.artist),
                        album: ask(i => i.album), duration: ask(i => i.duration * 1000) }
    });
    var $ = text => ({ dataUsingEncoding: () => text });
    $.NSUTF8StringEncoding = 4;
    $.NSString = { alloc: { initWithDataEncoding: data => ({ js: data.text }) } };
    $.NSRunningApplication = { runningApplicationsWithBundleIdentifier: () => ({ count: 1, objectAtIndex: () => ({ processIdentifier: 1 }) }) };
    $.NSFileHandle = {
        fileHandleWithStandardInput: {
            get availableData() { const text = asked ? '' : 'spotify\\n'; asked = true; return { length: String(text.length), text }; }
        },
        fileHandleWithStandardOutput: { writeData: text => { written += text; } }
    };
    """)
    ctx.evaluateScript(MediaControlClient.appleScriptServerScript)
    let line = (ctx.evaluateScript("written")?.toString() ?? "").split(separator: "\n").first.map(String.init) ?? ""
    let item = (try? JSONDecoder().decode(SpotifyScriptReading.self, from: Data(line.utf8))).map {
        SpotifyStub(uri: $0.spotifyURI, title: $0.title, artist: $0.artist, album: $0.album, duration: $0.duration)
    }
    return (item, Int(ctx.evaluateScript("events")?.toInt32() ?? 0))
}
