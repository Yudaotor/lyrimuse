package main

import (
	"context"
	"time"
)

// 别的歌词来源这一轮找到的平台曲目编号怎么交给自定义来源(清单 peerIds,线上 query.peerIds)。清单声明、用户确认过的键
// 才轮得到(多要的在加载时就被挡掉,pluginWiderThanConfirmed);这个文件管哪种轮次给、每种键从哪读、最多等多久。
//
// 它不是特权位(lyricprovider.go 的 priv*):只读这一轮带 privTrackIDPublish 的内置来源递出来的那一格,读法是有上限的等,
// 不占那一格、不改它;自定义来源自己不能往外递,自定义来源之间不互递。跟播放器报的编号(query.externalIds)是两个字段:
// 这里的是别的来源按歌名歌手搜出来的,可能配到同名的另一版录音。见 09 章决策 492。

// pluginPeerIDKeys:清单 peerIds 许声明的键。键名跟 externalIds 里同一个编号体系的键相同。
var pluginPeerIDKeys = []string{"netease", "qqMusic"}

// pluginPeerIDSources:每种键读哪个内置来源这一轮递出来的编号。值恰好是登记表里带 privTrackIDPublish 的那几个源。
var pluginPeerIDSources = map[string]string{"netease": "netease", "qqMusic": "qq"}

// pluginPeerIDWaitMax:一个任务为等别的来源递编号最多等多久,几种键合起来算。到点还没递出来的键这一次不给。
const pluginPeerIDWaitMax = 3 * time.Second

// peerTrackIDsForRound:这一轮给不给、给哪几种。轮次闸跟播放器报的编号同一道(trackIDRoundApplies),不给的轮次连读都
// 不读(也就不等);形状不对的不给。read 交回 keys 里一种键这一轮递出来的编号,没有交空串。
func peerTrackIDsForRound(ctx context.Context, env RoundEnv, keys []string, read func(key string) string) map[string]string {
	if !trackIDRoundApplies(ctx, env) {
		return nil
	}
	var ids map[string]string
	for _, key := range keys {
		id := read(key)
		if pluginPeerIDSources[key] == "" || !playerTrackIDShapeOK(key, id) {
			continue
		}
		if ids == nil {
			ids = map[string]string{}
		}
		ids[key] = id
	}
	return ids
}

// roundPeerTrackIDs:别的来源这一轮递出来的平台曲目编号里 keys 列的那几种(TwoStageConfig.PeerIDs)。还没递出来的等,
// 几种键合起来最多等 pluginPeerIDWaitMax,ctx 先结束也不再等;这一轮没起那个来源、它被跳过或没搜到时没有。
func roundPeerTrackIDs(ctx context.Context, env RoundEnv, keys []string) map[string]string {
	deadline := time.Now().Add(pluginPeerIDWaitMax)
	return peerTrackIDsForRound(ctx, env, keys, func(key string) string {
		return env.trackIDs.slot(pluginPeerIDSources[key]).awaitWithin(ctx, time.Until(deadline))
	})
}
