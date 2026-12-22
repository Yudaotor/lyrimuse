package main

import (
	"context"
	"strconv"
)

// 播放器报的平台曲目编号怎么交给自定义来源(清单 externalIds,线上 query.externalIds)。清单声明、用户确认过的键才轮得到
// (多要的在加载时就被挡掉,pluginWiderThanConfirmed);这个文件管另外两件事:哪种轮次给、每种键从哪读。
//
// 它不是特权位(lyricprovider.go 的 priv*):只有播放器这一次报的那几种;别的源搜出来的编号走另一个字段(pluginpeerids.go),
// 来源交回来的编号照旧不收(sealProviderResult)。见 09 章决策 484、492。

// playerTrackIDReaders:每种键此刻知道的编号从哪读,不知道交空串。键跟清单认的那几种(pluginExternalIDKeys)一一对应。
// 读的都是播放侧已经记下的和播放器的本机数据:不联网,不等播放侧核对完,不等别的源。qqMusic 那一种要起 plutil 子进程,
// 调用方不能持着 enrichMu。
//   - appleMusic / spotify:播放侧按播放器原样标签记下的那一份(playbackTrackIDsForRound)。Apple 的目录 id 过了目录
//     校验才记,开播头几秒多半还没有。
//   - youtube:播放器这一次报的 videoId(playerReportedYouTubeMusicVideoID),从缓存条目补上的不算。
//   - netease / qqMusic:那个客户端在放、它的播放队列里认出这一首时的歌曲 id / songmid,认法同内置的两个源
//     (neteaseLocalPlayingTrack、qqPlayingLocalEntry)。
//   - amazonMusic:App 报的当前曲目就是这一首时它的 ASIN(amazonCurrentASIN,只认当前这首,排在后面的没有)。
//   - sodaMusic / kugou / kuwo / kkbox:那个客户端在放时,它本机数据里这一首的曲目 id(sodaLocalTrackID、kugouPlayingSong、
//     kuwoPlayingSongIDs、kkboxCache.trackIDFor),认法同引擎给这一首记歌曲页时用的那一套。kugou 那一种要起 plutil、
//     sqlite3 子进程。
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
	"amazonMusic": func(_ context.Context, _ ProviderQuery, env RoundEnv) string {
		return amazonCurrentASIN(env.identityArtist, env.identityTitle)
	},
	"sodaMusic": func(_ context.Context, q ProviderQuery, _ RoundEnv) string {
		if playingPlayer() != playerSoda {
			return ""
		}
		return sodaLocalTrackID(q.Artist, twoStageSourceTitle(q), q.Album, q.DurationSecs)
	},
	"kugou": func(_ context.Context, q ProviderQuery, _ RoundEnv) string {
		if playingPlayer() != playerKugou {
			return ""
		}
		id, _ := kugouPlayingSong(q.Artist, twoStageSourceTitle(q), q.DurationSecs)
		return id
	},
	"kuwo": func(_ context.Context, q ProviderQuery, _ RoundEnv) string {
		switch playingPlayer() {
		case playerKuwo:
			id, _ := kuwoPlayingSongIDs(q.Artist, twoStageSourceTitle(q))
			return id
		case playerBodian:
			s, _ := bodianPlayingSong(q.Artist, twoStageSourceTitle(q), q.DurationSecs)
			return s.ID
		}
		return ""
	},
	"kkbox": func(_ context.Context, q ProviderQuery, _ RoundEnv) string {
		if playingPlayer() != playerKKBOX {
			return ""
		}
		return scanKKBOXCache(kkboxCacheDir()).trackIDFor(q.Artist, twoStageSourceTitle(q), q.DurationSecs)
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
	case "amazonMusic":
		return playerCatalogIDOK(amazonMusicBundleID, id)
	case "sodaMusic":
		return playerCatalogIDOK(sodaMusicBundleID, id)
	case "kugou":
		return playerSongIDOK(kugouMusicBundleID, id)
	case "kuwo":
		return playerSongIDOK(kuwoMusicBundleID, id)
	case "kkbox":
		return playerCatalogIDOK(kkboxBundleID, id)
	}
	return false
}

// trackIDRoundApplies:这一轮给不给平台曲目编号(播放器报的、别的来源递出来的同一道闸)。只在首轮解析在放的那首或它的
// 待播队列时给:不是在播的歌(env.ForPlayingTrack 为假:手动搜索、后台的补空 / 扫库 / 预取 / 导入清单)、别的歌那一轮
// (isOtherTrackRound)、换了歌名歌手的补查轮(查询原因不是首轮)一律不给。
func trackIDRoundApplies(ctx context.Context, env RoundEnv) bool {
	return env.ForPlayingTrack && !isOtherTrackRound(ctx) && lyricQueryReasonFrom(ctx) == lyricQueryReasonPrimary
}

// playerTrackIDsForRound:这一轮给不给、给哪几种。轮次闸是 trackIDRoundApplies,不给的轮次别管 read 读不读得到:
// ctx 上的 videoId、播放队列按改写过的名字认到的另一条,在那些轮次里不一定还对着这条录音。read 交回 keys 里一种键
// 此刻知道的编号。
func playerTrackIDsForRound(ctx context.Context, env RoundEnv, keys []string, read func(key string) string) map[string]string {
	if !trackIDRoundApplies(ctx, env) {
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
