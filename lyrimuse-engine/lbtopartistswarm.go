package main

import (
	"context"
	"strings"
	"time"
)

// lbChartRanges:ListenBrainz 歌手榜要取的四档,跟 App 榜单的四档一致(Core ListenBrainzStats.Range,Go 测试对账)。
var lbChartRanges = []string{"this_week", "this_month", "this_year", "all_time"}

// lbTopArtistsRange 取一档 ListenBrainz 歌手榜的第一页(100 行),行里带 ListenBrainz 自己解析出的 artist_mbid。
// 204(这一档还没有统计)按空榜返回。统计是公开数据,不带令牌。
func lbTopArtistsRange(ctx context.Context, root, user, rng string) ([]lastfmChartEntry, error) {
	var out struct {
		Payload struct {
			Artists []struct {
				ArtistName  string `json:"artist_name"`
				ArtistMbid  string `json:"artist_mbid"`
				ListenCount int    `json:"listen_count"`
			} `json:"artists"`
		} `json:"payload"`
	}
	found, err := lbStatsGet(ctx, root, user, "artists", rng, 0, &out)
	if err != nil || !found {
		return nil, err
	}
	rows := make([]lastfmChartEntry, 0, len(out.Payload.Artists))
	for _, a := range out.Payload.Artists {
		if strings.TrimSpace(a.ArtistName) == "" {
			continue
		}
		rows = append(rows, lastfmChartEntry{Name: a.ArtistName, PlayCount: a.ListenCount, Mbid: a.ArtistMbid})
	}
	return rows, nil
}

// lbTopArtistsPool 把四档歌手榜按 lbChartRanges 的顺序(近期在前、档内名次在前)接起来,同名只留第一次出现的那行;
// allTime 另外原样带回 all_time 那一档(网页中继的历史 Top10 用,那一档取失败时 nil)。
// 四档全部取失败才返回 error;取到的都是空榜返回空切片、nil。
func lbTopArtistsPool(ctx context.Context, root, user string) (pool, allTime []lastfmChartEntry, err error) {
	seen := map[string]bool{}
	var lastErr error
	failed := 0
	for _, rng := range lbChartRanges {
		rows, err := lbTopArtistsRange(ctx, root, user, rng)
		if err != nil {
			lastErr = err
			failed++
			continue
		}
		if rng == "all_time" {
			allTime = rows
		}
		for _, r := range rows {
			k := strings.ToLower(strings.TrimSpace(r.Name))
			if seen[k] {
				continue
			}
			seen[k] = true
			pool = append(pool, r)
		}
	}
	if failed == len(lbChartRanges) {
		return nil, nil, lastErr
	}
	return pool, allTime, nil
}

// lbConfiguredForCharts:连着 ListenBrainz(有用户名和令牌,口径同 calendarDigest 的 lbConfigured),且这一拍拿得到接口根。
func lbConfiguredForCharts(env digestEnv) bool {
	return env.cfg.User != "" && env.cfg.Token != "" && env.lbRoot != ""
}

// lbArtistIdentityWarm 是 Last.fm 歌手榜取不到(没连 Last.fm,或读接口被拒)时的 ListenBrainz 来源,由 topArtistsDigest 调用:
// 四档歌手榜喂给同一个 warmTopArtistIdentities、同一份预算;配了网页中继时再把 all_time 那档推成历史 Top10(pushTopArtistsToRelay,
// 合并、头像、额度停推、磁盘状态都跟 Last.fm 那条同一套)。节流跟 Last.fm 那条同一个间隔,各记各的时刻。见 12 章决策 138。
func (p *poller) lbArtistIdentityWarm(now time.Time, env digestEnv) {
	if !lbConfiguredForCharts(env) {
		return
	}
	if !digestCheckDue(now, p.lbArtistWarmLastCheckedAt, topArtistsCheckInterval) {
		return
	}
	p.lbArtistWarmLastCheckedAt = now.Round(0)
	entries, allTime, err := lbTopArtistsPool(env.ctx, env.lbRoot, env.cfg.User)
	if err != nil || len(entries) == 0 {
		return
	}
	go warmTopArtistIdentities(entries, topArtistsFetchPool)
	if env.cfg.StateRelayURL == "" || len(allTime) == 0 || p.relayQuotaPausedOrHit(now) {
		return
	}
	if last := p.topArtistsState.load(); last > 0 && now.Sub(time.Unix(last, 0)) < topArtistsCheckInterval {
		return
	}
	p.pushTopArtistsToRelay(now, env, allTime, &p.lbArtistWarmLastCheckedAt)
}
