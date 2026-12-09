package main

// ListenBrainz 那张「歌手地区」卡的后台汇总,口径跟它的榜单一样按本机收听历史往回数(近 30 天 / 近一年 / 全部)。
// App 在本机算榜时(收听历史汇总建成之后)把三档歌手榜的原始行写进输入文件(lbArtistRegionsInput,每档的形状同
// top-artists -stdin,带定名池和服务端规范名);这里按 -stdin 同一套合并取前 artistRegionsTopArtists 行,查国家、汇总、
// 缺国家的补查都跟 Last.fm 那份同一套(lookupArtistCountries、summarizeArtistRegions、同一份国家缓存),结果写另一份
// 文件(形状同 artistRegionsFile 的 user / periods),App 只读它、不联网。见 12 章决策 145。

import (
	"context"
	"encoding/json"
	"log/slog"
	"os"
	"strings"
	"time"
)

// lbArtistRegionsInput 是 App 写的输入:LB 账号名,各时段(键同 artistRegionsPeriods)一档 -stdin 输入。
// 共用样例 shared/testdata/listenbrainz-artist-regions-input.json,App 侧 selftest 读同一份。
type lbArtistRegionsInput struct {
	User    string                          `json:"user"`
	Periods map[string]topArtistsStdinInput `json:"periods"`
}

// lbArtistRegionsOutput 是写给 App 的汇总,App 用解析 Last.fm 那份的同一个函数读(ArtistRegions.parse)。
type lbArtistRegionsOutput struct {
	User    string                         `json:"user"`
	Updated int64                          `json:"updated"`
	Periods map[string]artistRegionsPeriod `json:"periods"`
}

var (
	lbArtistRegionsInputPath  = func() string { return cacheFilePath(clientName + "-listenbrainz-artist-regions-input.json") }
	lbArtistRegionsOutputPath = func() string { return cacheFilePath(clientName + "-listenbrainz-artist-regions.json") }
)

// lbArtistRegionsLast:上一轮处理的是哪个账号、哪一版输入(文件修改时刻),下一轮最早什么时候。只在后台任务那个 goroutine 里读写。
var lbArtistRegionsLast struct {
	user   string
	source time.Time
	nextAt time.Time
}

// lbArtistRegionsDigest 由后台任务(runDigests)调用:没连 ListenBrainz、App 还没写输入就跳过。
func (p *poller) lbArtistRegionsDigest(now time.Time, env digestEnv) {
	if env.cfg.User == "" {
		return
	}
	look, ok := warmLBArtistRegions(env.ctx, now, env.cfg.User, lbArtistRegionsInputPath(), lbArtistRegionsOutputPath(),
		artistRegionsRequestBudget, mbArtistCountry, cacheOnlyArtistIdentity)
	if ok && look.recorded > 0 {
		saveArtistRegionsCache()
	}
}

// warmLBArtistRegions 跑一轮:输入文件没变、又没到下一轮的时刻就跳过(返回 ok = false)。输入的账号对不上(App 换账号后还没重写)
// 不写结果,等下一版输入。合并每档前 artistRegionsTopArtists 行,按近期时段在前查缺的国家(额度、停下的判据同 Last.fm 那份),
// 汇总写进 outPath;下一轮的时刻同 Last.fm 那份(还有没查的就早点再来)。被取消(进程退出)不记这一版,下次照样重跑。
func warmLBArtistRegions(ctx context.Context, now time.Time, user, inPath, outPath string, budget int,
	country func(ctx context.Context, mbid string) (string, int, error), resolve artistIdentityFn) (artistCountryLookup, bool) {
	info, err := os.Stat(inPath)
	if err != nil {
		return artistCountryLookup{}, false
	}
	last := &lbArtistRegionsLast
	if last.user == user && info.ModTime().Equal(last.source) && now.Before(last.nextAt) {
		return artistCountryLookup{}, false
	}
	data, err := os.ReadFile(inPath)
	if err != nil {
		noteFileErr("read", inPath, err)
		return artistCountryLookup{}, false
	}
	var in lbArtistRegionsInput
	if err := json.Unmarshal(data, &in); err != nil || !strings.EqualFold(strings.TrimSpace(in.User), strings.TrimSpace(user)) {
		last.user, last.source, last.nextAt = user, info.ModTime(), now.Add(artistRegionsCheckInterval)
		return artistCountryLookup{}, false
	}

	type periodRows struct {
		merged []mergedArtist
		mbids  []string
	}
	rows := map[string]periodRows{}
	groups := make([][]string, 0, len(artistRegionsPeriods))
	for _, pd := range artistRegionsPeriods {
		pin, ok := in.Periods[pd]
		if !ok {
			continue
		}
		merged, mbids := lbArtistRegionsMerge(pin, resolve)
		rows[pd] = periodRows{merged: merged, mbids: mbids}
		groups = append(groups, mbids)
	}
	look := lookupArtistCountries(ctx, now, groups, budget, country)

	out := lbArtistRegionsOutput{User: in.User, Updated: now.Unix(), Periods: make(map[string]artistRegionsPeriod, len(rows))}
	artistRegionsMu.Lock()
	for pd, r := range rows {
		out.Periods[pd] = summarizeArtistRegions(r.merged, r.mbids, artistRegionsCache.Artists)
	}
	artistRegionsMu.Unlock()
	if body, err := json.Marshal(out); err == nil {
		if err := writeFileAtomic(outPath, body); err != nil {
			slog.Error("save listenbrainz artist regions", "err", err)
		}
	}
	if look.cancelled {
		last.user, last.source = "", time.Time{}
	} else {
		last.user, last.source, last.nextAt = user, info.ModTime(), now.Add(look.wait())
	}
	return look, true
}

// lbArtistRegionsMerge 合并一档:跟 top-artists -stdin 同一套判据和定名(显示名取定名池里那一行的),取前 artistRegionsTopArtists 行,
// 再给每行取 mbid(mergedArtistMbid,同 Last.fm 那份)。按次数降序。
func lbArtistRegionsMerge(in topArtistsStdinInput, resolve artistIdentityFn) ([]mergedArtist, []string) {
	entries, canonical := topArtistsStdinEntries(in.Rows)
	merged, ids := mergeAliasedArtistBucketsCanonical(entries, canonical, resolve, artistMergeNameKeyCached, artistMergeDisplayNameCached)
	if len(merged) > artistRegionsTopArtists {
		merged = merged[:artistRegionsTopArtists]
	}
	shownAs := topArtistsShownAs(in.Names, resolve, artistMergeNameKeyCached, artistMergeDisplayNameCached)
	mbids := make([]string, len(merged))
	for i := range merged {
		merged[i].Name = topArtistsShownName(merged[i], entries, shownAs)
		mbids[i] = mergedArtistMbid(merged[i], entries, ids)
	}
	return merged, mbids
}
