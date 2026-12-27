package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	neturl "net/url"
	"sort"
	"strings"
	"time"
)

// 身份缓存查一次永久生效。没有 Checked 的条目、带 mbid 而 Rev 低于现行判据的条目都没按现行判据核过,可能认错了人
// (歌手地区、歌手页跳转、按 mbid 的合并都读它),这里按现行判据(resolveArtistIdentityMB)补核。见 12 章决策 25、143。

const (
	// artistIdentityRecheckBatch:每轮至多核几条(每条 1~4 个请求,没人在等,节奏见 mbpace.go)。
	artistIdentityRecheckBatch = 20
	// artistIdentityRecheckInterval:两轮之间隔多久。都核完之后每轮只扫一遍内存里的缓存。
	artistIdentityRecheckInterval = 5 * time.Minute
	// artistIdentityRecheckMaxFailures:连着这么多条没问成就停下这一轮。
	artistIdentityRecheckMaxFailures = 3
)

// lastfmMbidFn 问 Last.fm 某个写法的歌手页挂的 mbid:没挂返回空串,没问成返回 error。
// Last.fm 答了错误码(key 被拒、要 Pro、只读暂停中,即 *lastfmAPIError)算「Last.fm 没给」,不算没问成:
// 只连 ListenBrainz 或读接口被拒时每次都是这样,不能让补核每轮卡在前几条上。
type lastfmMbidFn func(ctx context.Context, name string) (string, error)

// artistIdentityRecheckDigest 由后台任务(runDigests)调用,每 artistIdentityRecheckInterval 补核一批。
func (p *poller) artistIdentityRecheckDigest(now time.Time, env digestEnv) {
	if !p.identityRecheckAt.IsZero() && now.Before(p.identityRecheckAt) {
		return
	}
	p.identityRecheckAt = now.Add(artistIdentityRecheckInterval)
	var lastfm lastfmMbidFn
	if key := env.cfg.lastfmBridgeAPIKey(); key != "" {
		lastfm = func(ctx context.Context, name string) (string, error) { return lastfmArtistMbid(ctx, key, name) }
	}
	// 不套 withMBPatient:这里占着听歌报告那几项定时任务的 goroutine,排不上就下一轮再核。
	recheckArtistIdentities(withBackgroundOutbound(env.ctx), artistIdentityRecheckBatch, lastfm)
}

// recheckArtistIdentities 按名字顺序试核至多 limit 条没有 Checked 的条目,有改动就存盘,返回还剩几条没核。
// lastfm 为 nil 时不问 Last.fm。
func recheckArtistIdentities(ctx context.Context, limit int, lastfm lastfmMbidFn) int {
	pending := uncheckedArtistIdentities()
	if len(pending) == 0 {
		return 0
	}
	done, tried, failures := 0, 0, 0
	for _, name := range pending {
		if tried >= limit || failures >= artistIdentityRecheckMaxFailures || ctx.Err() != nil {
			break
		}
		tried++
		if recheckArtistIdentity(ctx, name, lastfm) {
			done, failures = done+1, 0
		} else {
			failures++
		}
	}
	saveArtistIdentityCache()
	slog.Info("artist identity recheck", "checked", done, "remaining", len(pending)-done)
	return len(pending) - done
}

// uncheckedArtistIdentities:还没按现行判据核过的名字,按名字排序。
func uncheckedArtistIdentities() []string {
	artistIdentityMu.Lock()
	defer artistIdentityMu.Unlock()
	var out []string
	for name, id := range artistIdentityCache {
		if artistIdentityNeedsRecheck(id) {
			out = append(out, name)
		}
	}
	sort.Strings(out)
	return out
}

// artistIdentityNeedsRecheck:没按现行判据核过(没有 Checked,或带 mbid、版本早于现行)。
func artistIdentityNeedsRecheck(id mbArtistIdentity) bool {
	return !id.Checked || artistIdentityStale(id)
}

// recheckArtistIdentity 核一条,返回 false = 没问成、缓存没动。
//
// 别的写法(别名表、QQ 歌手名)已有身份的直接用它。缓存里那个 mbid 的主名或登记别名就是这个写法时,按名字再搜一次:
// 同名的另一位也登记了本机认得的另一种写法(mbAlternatesOwner)就改成那位,否则留下、中文名按现行规则重挑。
// 同名的人很多(Michael Jackson、Adele 在 MusicBrainz 都有好几位),只凭「有别人也叫这个名字」不推翻已有结论。
// 否则(对不上、名字在手工表里、原来就没有 mbid)问 Last.fm 这个写法挂的 mbid,交给 resolveArtistIdentityMB
// 重新解析:Last.fm 给了就用它,没给就按名字搜,要有旁证才收(mbPickSearchOwner)。
func recheckArtistIdentity(ctx context.Context, name string, lastfm lastfmMbidFn) bool {
	id, ok := cachedArtistIdentity(name)
	if !ok || !artistIdentityNeedsRecheck(id) {
		return true
	}
	if knownArtistAlias(name) == "" {
		if b := artistIdentityBridgeMbid(name); b != "" {
			resolveArtistIdentityMB(ctx, name, b)
			got, _ := cachedArtistIdentity(name)
			return !artistIdentityNeedsRecheck(got)
		}
	}
	if id.Mbid != "" && knownArtistAlias(name) == "" {
		var a mbArtistWithAliases
		err := mbGetJSONShared(ctx, mbArtistAliasesURL(id.Mbid), &a)
		if err != nil && !mbDefinitiveMiss(err) {
			return false
		}
		if err == nil && mbNameBelongsToArtist(a.Name, a.SortName, a.Aliases, name) {
			var search mbSearchResponse
			serr := mbGetJSONShared(ctx, mbArtistSearchURL(name), &search)
			if serr != nil && !mbDefinitiveMiss(serr) {
				return false
			}
			other := ""
			if serr == nil && mbSearchOtherOwner(search, name, id.Mbid) {
				if pick, ok := mbAlternatesOwner(mbSearchOwners(search, name), artistIdentityAlternates(name)); ok && pick != id.Mbid {
					other = pick
				}
			}
			if other == "" {
				id.Zh = ""
				if !containsHan(name) {
					id.Zh = pickChineseAlias(a.Aliases, a.Country)
				}
				id.Checked, id.Rev = true, artistIdentityRev
				storeArtistIdentity(name, id)
				return true
			}
			var b mbArtistWithAliases
			if err := mbGetJSONShared(ctx, mbArtistAliasesURL(other), &b); err != nil {
				return false
			}
			got := mbArtistIdentity{Mbid: other, Checked: true, Rev: artistIdentityRev, BySearch: true}
			if !containsHan(name) {
				got.Zh = pickChineseAlias(b.Aliases, b.Country)
			}
			storeArtistIdentity(name, got)
			return true
		}
	}
	known := ""
	if lastfm != nil {
		m, err := lastfm(ctx, name)
		var apiErr *lastfmAPIError
		if err != nil && !errors.As(err, &apiErr) {
			return false
		}
		known = m
	}
	resolveArtistIdentityMB(ctx, name, known)
	got, _ := cachedArtistIdentity(name)
	return !artistIdentityNeedsRecheck(got)
}

// lastfmArtistMbid 问 Last.fm 这个写法的歌手页挂的 mbid(artist.getInfo,不让它自动纠正写法)。
// 查无此人(error 6)和没挂 mbid 都返回空串。
func lastfmArtistMbid(ctx context.Context, apiKey, name string) (string, error) {
	var out struct {
		Error  int `json:"error"`
		Artist struct {
			Mbid string `json:"mbid"`
		} `json:"artist"`
	}
	params := neturl.Values{"method": {"artist.getInfo"}, "artist": {name}, "autocorrect": {"0"}, "api_key": {apiKey}}
	if err := lastfmAPIGet(ctx, params, &out); err != nil {
		return "", err
	}
	switch out.Error {
	case 0:
		return strings.TrimSpace(out.Artist.Mbid), nil
	case 6:
		return "", nil
	}
	return "", fmt.Errorf("lastfm artist.getInfo error %d", out.Error)
}
