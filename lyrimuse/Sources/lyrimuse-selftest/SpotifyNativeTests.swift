import LyrimuseCore
import Foundation

// Spotify 原生客户端本机数据面:图床地址识别与换档、通知里的广告分类提示、位置探针输出解析。
// 由 main.swift 的注册表按组调用;往这一组加断言就写进下面这个函数体里(顺序执行,失败只计数不中断)。

private typealias B = BrowserPositionProbe
private typealias H = SpotifyNotificationHint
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
        expectEqual(SpotifyArtworkURL.isTrackURI("spotify:episode:abc"), false, "URI: 播客节目不取封面")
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
        expectEqual(H.contentKind(ofURI: "spotify:episode:3Qa2KSZIsGqP5rQ7oMTrEL"), .notMusic, "URI 分类: 播客单集不是音乐")
        expectEqual(H.contentKind(ofURI: "spotify:media:abc"), .notMusic, "URI 分类: DJ 口播(media)不是音乐")
        expectEqual(H.contentKind(ofURI: "spotify:chapter:abc"), .notMusic, "URI 分类: 别的类型段一律不是音乐")
        expectEqual(H.contentKind(ofURI: " spotify:episode:x\n"), .notMusic, "URI 分类: 首尾空白与换行剔掉")
        expectEqual(H.contentKind(ofURI: ""), .music, "URI 分类: 空串认不出类型,不拦")
        expectEqual(H.contentKind(ofURI: "missing value"), .music, "URI 分类: 不是 spotify: 开头的不拦")
        expectEqual(H(trackID: "spotify:episode:x", name: "n", artist: "").contentKind, .notMusic, "URI 分类: 通知提示按 Track ID 分")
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
        expectEqual(says(snap(title, artist: "", bundle: spotify), episode), true, "Spotify 非音乐: 播客单集(快照歌手空)当没在放")
        let dj = SpotifyNotificationHint(trackID: "spotify:media:abc", name: "Up next", artist: "DJ X")
        expectEqual(says(snap("Up next", artist: "DJ X", bundle: spotify), dj), true, "Spotify 非音乐: DJ 口播当没在放")
        expectEqual(says(snap("\(title) • The Vic Mensa Show", artist: "", bundle: spotify), episode), true,
                    "Spotify 非音乐: 视频单集的会话歌名带着节目名后缀,照样认得出")
        expectEqual(says(snap("Another Episode | Listen to the Podcast on Spotify", artist: "", bundle: spotify), episode), true,
                    "Spotify 非音乐: 翻别的节目页时会话歌名是网页标题,放的还是这一集")
        expectEqual(says(snap(title, artist: "Durand Bernarr", bundle: spotify), episode), false, "Spotify 非音乐: 会话带着别的歌手,不是这一集")
        expectEqual(says(snap("Never", artist: "Durand Bernarr", bundle: spotify), episode), false, "Spotify 非音乐: 会话还是一首歌,不跟着单集的通知走")
        expectEqual(says(snap("", artist: "", bundle: spotify), episode), false, "Spotify 非音乐: 会话没有歌名不算")
        expectEqual(says(snap("Up next • DJ X", artist: "", bundle: spotify), dj), false, "Spotify 非音乐: 不是单集的照旧要歌名逐字相等")
        let local = SpotifyNotificationHint(trackID: "spotify:local:::Track+01:215", name: "Track 01", artist: "")
        expectEqual(says(snap("Track 01", artist: "", bundle: spotify), local), false, "Spotify 非音乐: 没有歌手的本地文件是歌")
        expectEqual(says(snap(title, artist: "", bundle: spotify), nil), false, "Spotify 非音乐: 没有通知不拦")
        let song = SpotifyNotificationHint(trackID: "spotify:track:x", name: "Soulboy", artist: "方大同")
        expectEqual(says(snap("Soulboy", artist: "方大同", bundle: spotify), song), false, "Spotify 非音乐: 歌照常报")
        let ad = SpotifyNotificationHint(trackID: "spotify:ad:1", name: "Spotify", artist: "")
        expectEqual(says(snap("Spotify", artist: "", bundle: spotify), ad), false, "Spotify 非音乐: 广告不归这道闸,仍显示「广告中」")
        expectEqual(says(snap(title, artist: "", bundle: "com.kkbox.desktop"), episode), false, "Spotify 非音乐: 别的播放器不看 Spotify 的通知")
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
    let r = B.parseReading(fromOsascriptOutput: "\"168|0|\(art)\"")
    expectEqual(r?.seconds, 168, "网页探针: 三段输出的秒数")
    expectEqual(r?.artworkURL?.absoluteString, art, "网页探针: 第三段是 Spotify 图床地址")
    expectEqual(B.parseReading(fromOsascriptOutput: "168|0")?.seconds, 168, "网页探针: YouTube Music 两段输出秒数照旧")
    expectEqual(B.parseReading(fromOsascriptOutput: "168|0")?.artworkURL, nil, "网页探针: 两段输出没有封面")
    expectEqual(B.parseReading(fromOsascriptOutput: "168|1|\(art)") == nil, true, "网页探针: 暂停的读数整条不要,带封面也不要")
    expectEqual(B.parseReading(fromOsascriptOutput: "168|0|")?.artworkURL, nil, "网页探针: 封面段为空当没有")
    expectEqual(B.parseReading(fromOsascriptOutput: "168|0|https://evil.example/x.jpg")?.artworkURL, nil, "网页探针: 别家主机不收")
    expectEqual(B.parseReading(fromOsascriptOutput: "NOTFOUND") == nil, true, "网页探针: NOTFOUND → nil")
    expectEqual(B.parseReading(fromOsascriptOutput: "") == nil, true, "网页探针: 空输入 → nil")
    expectEqual(B.parseSeconds(fromOsascriptOutput: "168|0|\(art)"), 168, "网页探针: 老入口 parseSeconds 对三段输出仍给秒数")
    expectEqual(B.parseSeconds(fromOsascriptOutput: "\"168|1\""), nil, "网页探针: 老入口的暂停语义不变")
    if let url = r?.artworkURL {
        expectEqual(SpotifyArtworkURL.downloadCandidates(for: url).first?.absoluteString,
                    "https://i.scdn.co/image/ab67616d000082c1189e41798cd255d340b21be9",
                    "网页探针: 300 档 webp 地址同样能换到 82c1 原图(实测 2000×2000)")
    }
}
