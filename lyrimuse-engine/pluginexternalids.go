package main

import (
	"context"
	"strconv"
)

// 播放器报的平台曲目编号怎么交给自定义来源(清单 externalIds,线上 query.externalIds)。清单声明、用户确认过的键才轮得到
// (多要的在加载时就被挡掉,pluginWiderThanConfirmed);这个文件管另外两件事:哪种轮次给、每种键从哪读。
//
// 它不是特权位(lyricprovider.go 的 priv*):只有播放器这一次报的五种;别的源搜出来的编号不在里面,来源之间也不互递,
// 来源交回来的编号照旧不收(sealProviderResult)。见 09 章决策 484。

// playerTrackIDReaders:每种键此刻知道的编号从哪读,不知道交空串。键跟清单认的那几种(pluginExternalIDKeys)一一对应。
// 读的都是播放侧已经记下的和播放器的本机数据:不联网,不等播放侧核对完,不等别的源。qqMusic 那一种要起 plutil 子进程,
// 调用方不能持着 enrichMu。
//   - appleMusic / spotify:播放侧按播放器原样标签记下的那一份(playbackTrackIDsForRound)。Apple 的目录 id 过了目录
//     校验才记,开播头几秒多半还没有。
//   - youtube:播放器这一次报的 videoId(playerReportedYouTubeMusicVideoID),从缓存条目补上的不算。
//   - netease / qqMusic:那个客户端在放、它的播放队列里认出这一首时的歌曲 id / songmid,认法同内置的两个源
//     (neteaseLocalPlayingTrack、qqPlayingLocalEntry)。
var playerTrackIDReaders = map[string]func(ctx context.Context, q ProviderQuery, env RoundEnv) string{
	"appleMusic": func(ctx context.Context, _ ProviderQuery, env RoundEnv) string {
		id, _ := playbackTrackIDsForRound(ctx, env.identityArtist, env.identityTitle, env.identityAlbum)
		return id
	},
	"spotify": func(ctx context.Context, _ ProviderQuery, env RoundEnv) string {
		_, id := playbackTrackIDsForRound(ctx, env.identityArtist, env.identityTitle, env.identityAlbum)
		return id
	},
	"youtube": func(ctx context.Context, _ ProviderQuery, _ RoundEnv) string {
		return playerReportedYouTubeMusicVideoID(ctx)
	},
	"netease": func(ctx context.Context, q ProviderQuery, _ RoundEnv) string {
		t, ok := neteaseLocalPlayingTrack(ctx, q.Artist, twoStageSourceTitle(q), q.Album, q.DurationSecs)
		if !ok {
			return ""
		}
		return strconv.FormatInt(int64(t.ID), 10)
	},
	"qqMusic": func(ctx context.Context, q ProviderQuery, _ RoundEnv) string {
		e, ok := qqPlayingLocalEntry(ctx, q.Artist, twoStageSourceTitle(q), q.DurationSecs)
		if !ok {
			return ""
		}
		return e.mid
	},
}

// playerTrackIDShapeOK:这种键的编号是不是该有的形状。形状不对的不交给来源。
func playerTrackIDShapeOK(key, id string) bool {
	switch key {
	case "appleMusic":
		return catalogIDChars(id, 1, 20, isASCIIDigitRune)
	case "spotify":
		return playerCatalogIDOK(spotifyBundleID, id)
	case "youtube":
		return youtubeMusicWatchURL(id) != ""
	case "netease":
		return playerSongIDOK(neteaseMusicBundleID, id)
	case "qqMusic":
		return playerSongIDOK(qqMusicBundleID, id)
	}
	return false
}

// playerTrackIDsForRound:这一轮给不给、给哪几种。只在首轮解析在放的那首或它的待播队列时给:不是在播的歌
// (env.ForPlayingTrack 为假:手动搜索、后台的补空 / 扫库 / 预取 / 导入清单)、别的歌那一轮(isOtherTrackRound)、
// 换了歌名歌手的补查轮(查询原因不是首轮)一律不给,别管 read 读不读得到:ctx 上的 videoId、播放队列按改写过的
// 名字认到的另一条,在那些轮次里不一定还对着这条录音。read 交回 keys 里一种键此刻知道的编号。
func playerTrackIDsForRound(ctx context.Context, env RoundEnv, keys []string, read func(key string) string) map[string]string {
	if !env.ForPlayingTrack || isOtherTrackRound(ctx) || lyricQueryReasonFrom(ctx) != lyricQueryReasonPrimary {
		return nil
	}
	var ids map[string]string
	for _, key := range keys {
		id := read(key)
		if !playerTrackIDShapeOK(key, id) {
			continue
		}
		if ids == nil {
			ids = map[string]string{}
		}
		ids[key] = id
	}
	return ids
}

// playerReportedTrackIDs:播放器为这一首报的平台曲目编号里 keys 列的那几种(TwoStageConfig.ExternalIDs)。
func playerReportedTrackIDs(ctx context.Context, q ProviderQuery, env RoundEnv, keys []string) map[string]string {
	return playerTrackIDsForRound(ctx, env, keys, func(key string) string {
		read := playerTrackIDReaders[key]
		if read == nil {
			return ""
		}
		return read(ctx, q, env)
	})
}
