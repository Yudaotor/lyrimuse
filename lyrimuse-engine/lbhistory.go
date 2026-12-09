package main

import (
	"encoding/json"
	"os"
	"sort"
	"strings"
	"time"
)

// 听歌报告 ListenBrainz 源读的两份 App 文件:收听历史(逐次收听,12 章决策 135)和榜单缓存(本机算好的「全部」档,决策 139、
// 141)。前者给月报、年报的逐条收听、上一期次数和新听的歌手,后者给歌手、歌曲、专辑的显示名和专辑封面,跟 ListenBrainz
// 页同一个名字。两份都只读;读不到、账号对不上、格式不认得就当没有,调用方退回逐条翻接口、按本期自己挑名字。

// lbHistorySchema:收听历史里每种写法带逐次收听的格式(App ListenBrainzHistorySync.schema)。只认这一版。
const lbHistorySchema = 2

// lbHistoryPath:App 写的 ListenBrainz 收听历史(ListenBrainzHistorySync.Stored)。单测换成临时文件。
var lbHistoryPath = func() string { return cacheFilePath(clientName + "-listenbrainz-history.json") }

// lbHistory 是收听历史里报告要用的部分:全部逐次收听(新的在前)和尾段刷新到的时刻(这一刻之前的收听都已数进来)。
type lbHistory struct {
	coveredThrough int64
	plays          []lbListenEntry
}

type lbHistoryAggregate struct {
	Forms map[string][]struct {
		Artist string   `json:"artist"`
		Title  string   `json:"title"`
		Count  int      `json:"count"`
		Albums []string `json:"albums"`
		Plays  *[]struct {
			T int64 `json:"t"`
			A *int  `json:"a"`
		} `json:"plays"`
	} `json:"forms"`
}

// loadLBHistory 读收听历史。格式不是 lbHistorySchema、账号对不上(不分大小写)、没有尾段刷新时刻、有哪种写法只有次数
// 没有逐次收听(或条数对不上),都返回 nil。
func loadLBHistory(path, user string) *lbHistory {
	data, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return nil
	}
	var stored struct {
		Schema         int                `json:"schema"`
		User           string             `json:"user"`
		CoveredThrough int64              `json:"coveredThrough"`
		Settled        lbHistoryAggregate `json:"settled"`
		Tail           lbHistoryAggregate `json:"tail"`
	}
	if json.Unmarshal(data, &stored) != nil || stored.Schema != lbHistorySchema || stored.CoveredThrough <= 0 ||
		strings.TrimSpace(user) == "" || !strings.EqualFold(strings.TrimSpace(stored.User), strings.TrimSpace(user)) {
		return nil
	}
	h := &lbHistory{coveredThrough: stored.CoveredThrough}
	for _, agg := range []lbHistoryAggregate{stored.Settled, stored.Tail} {
		for fold, forms := range agg.Forms {
			for _, f := range forms {
				if f.Plays == nil || len(*f.Plays) != f.Count {
					return nil
				}
				for _, p := range *f.Plays {
					e := lbListenEntry{Title: f.Title, Artist: f.Artist, ListenedAt: p.T, Fold: fold}
					if p.A != nil && *p.A >= 0 && *p.A < len(f.Albums) {
						e.Release = f.Albums[*p.A]
					}
					h.plays = append(h.plays, e)
				}
			}
		}
	}
	sort.SliceStable(h.plays, func(i, j int) bool { return h.plays[i].ListenedAt > h.plays[j].ListenedAt })
	return h
}

// covers:[from, to) 这段的收听都已在历史里(尾段刷新到了 to 之后)。
func (h *lbHistory) covers(to int64) bool {
	return h != nil && h.coveredThrough >= to
}

// listens:[from, to) 里的收听,新的在前。
func (h *lbHistory) listens(from, to int64) []lbListenEntry {
	var out []lbListenEntry
	for _, p := range h.plays {
		if p.ListenedAt >= from && p.ListenedAt < to {
			out = append(out, p)
		}
	}
	return out
}

// artistCountsBefore:at 之前(不含)每种歌手署名的收听次数,原样署名作键。历史从账号第一次收听建起,所以这就是 at 那一刻的
// 累计数。
func (h *lbHistory) artistCountsBefore(at int64) map[string]int {
	out := map[string]int{}
	for _, p := range h.plays {
		if p.ListenedAt < at {
			out[p.Artist]++
		}
	}
	return out
}

// lbChartsCacheHistorySlack:榜单缓存比收听历史旧多少以内还算跟得上。App 在历史换版后才重算榜单、写缓存,中间隔着引擎
// 合并歌手那一趟,还有同一版 10 分钟内不重算的节流。
const lbChartsCacheHistorySlack = 30 * time.Minute

// lbChartsCacheFresh:榜单缓存还能用。收听历史在时看缓存跟上了历史没有(缓存的修改时刻不早于历史内容换版的时刻减
// lbChartsCacheHistorySlack):App 停着时两份一起旧,缓存里的数仍是历史最新那一版算的,不按时长作废。历史不在(汇总还没建成、
// App 退回服务端口径)时按 lbChartsCacheMaxAge。见 12 章决策 151、154。
func lbChartsCacheFresh(cachePath, historyPath string, now time.Time) bool {
	cache, err := os.Stat(cachePath)
	if err != nil {
		return false
	}
	if hist, err := os.Stat(historyPath); err == nil {
		return !cache.ModTime().Before(lbHistoryChangedAt(historyPath, hist.ModTime()).Add(-lbChartsCacheHistorySlack))
	}
	return now.Sub(cache.ModTime()) <= lbChartsCacheMaxAge
}

// lbHistoryChangedAt:收听历史内容最近一次换版的时刻(App 写的 changedAt)。App 没有新收听时只为推进 coveredThrough 重写文件,
// 修改时刻跟着变、内容和榜单缓存都没变,所以有这个字段就以它为准;没有(或读不了)时用文件修改时刻 mod。
func lbHistoryChangedAt(path string, mod time.Time) time.Time {
	data, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return mod
	}
	var stored struct {
		ChangedAt int64 `json:"changedAt"`
	}
	if json.Unmarshal(data, &stored) != nil || stored.ChangedAt <= 0 {
		return mod
	}
	return time.Unix(stored.ChangedAt, 0)
}

// lbChartsCacheRow 是榜单缓存里的一行。歌手行 ArtistNames 是并进这一行的各种署名;歌曲、专辑行 Detail 是歌手。
type lbChartsCacheRow struct {
	Name        string   `json:"name"`
	Detail      string   `json:"detail"`
	Playcount   int      `json:"playcount"`
	ArtistNames []string `json:"artistNames"`
	ImageURL    string   `json:"imageURL"`
}

// readLBChartsCache 读 App 的 ListenBrainz 榜单缓存的各档。版本不是 lbChartsCacheVersion、账号对不上(不分大小写)、读不了
// 都返回 nil。不看文件新旧(由调用方决定)。契约样例在 shared/testdata/listenbrainz-charts-cache.json。
func readLBChartsCache(path, user string) map[string][]lbChartsCacheRow {
	data, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return nil
	}
	var cache struct {
		User          string                        `json:"user"`
		ChartsVersion int                           `json:"chartsVersion"`
		Charts        map[string][]lbChartsCacheRow `json:"charts"`
	}
	if json.Unmarshal(data, &cache) != nil || cache.ChartsVersion != lbChartsCacheVersion ||
		strings.TrimSpace(user) == "" || !strings.EqualFold(strings.TrimSpace(cache.User), strings.TrimSpace(user)) {
		return nil
	}
	return cache.Charts
}

// lbChartNames 是从榜单缓存「全部」档取的定名池:报告里一行能对上「全部」档的某一行,就用那一行的名字,跟 ListenBrainz 页
// 同一个写法(决策 141「各档同一个名字」)。零值 = 没有池子,各行按本期自己挑。
type lbChartNames struct {
	artists map[string]string           // 署名原样 → 那一行的显示名
	tracks  map[string]lbChartsCacheRow // lbTrackNameKey → 行
	albums  map[string]lbChartsCacheRow // lbAlbumNameKey → 行
}

// loadLBChartNames 读定名池,读不到返回零值。
func loadLBChartNames(path, user string) lbChartNames {
	charts := readLBChartsCache(path, user)
	if charts == nil {
		return lbChartNames{}
	}
	n := lbChartNames{artists: map[string]string{}, tracks: map[string]lbChartsCacheRow{}, albums: map[string]lbChartsCacheRow{}}
	for _, r := range charts["artists|overall"] {
		if strings.TrimSpace(r.Name) == "" {
			continue
		}
		n.artists[r.Name] = r.Name
		for _, m := range r.ArtistNames {
			if _, ok := n.artists[m]; !ok {
				n.artists[m] = r.Name
			}
		}
	}
	for _, r := range charts["tracks|overall"] {
		if k := lbTrackNameKey(r.Detail, r.Name); strings.TrimSpace(r.Name) != "" {
			if _, ok := n.tracks[k]; !ok {
				n.tracks[k] = r
			}
		}
	}
	for _, r := range charts["albums|overall"] {
		if k := lbAlbumNameKey(r.Detail, r.Name); strings.TrimSpace(r.Name) != "" {
			if _, ok := n.albums[k]; !ok {
				n.albums[k] = r
			}
		}
	}
	return n
}

// lbTrackNameKey / lbAlbumNameKey:歌曲、专辑对定名池用的键。歌手用歌手榜的名字键(合唱取首位、别名、繁简、大小写),
// 歌名 / 专辑名折繁简、大小写、全半角、空白。App 的写法族键(ChartMerge,带歌名别名表、去副题)引擎里没有,对不上的行
// 按本期自己挑。
func lbTrackNameKey(artist, title string) string {
	return artistMergeNameKeyCached(artist) + "\n" + artistMergeFold(title)
}

func lbAlbumNameKey(artist, album string) string {
	return artistMergeNameKeyCached(artist) + "\n" + artistMergeFold(album)
}

// lbCoverURL250To500:榜单缓存里的封面是 Cover Art Archive 的 front-250,推送排版要大一档。
func lbCoverURL250To500(u string) string {
	if strings.HasPrefix(u, "https://coverartarchive.org/") && strings.HasSuffix(u, "/front-250") {
		return strings.TrimSuffix(u, "-250") + "-500"
	}
	return u
}
