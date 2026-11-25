package main

import (
	"math"
	"sync"
	"time"
)

// ---- 歌词源的进程内短时缓存 ----
//
// 同一首歌在一个进程里会被问好几轮(首次解析、补附属内容、重新打分、换歌手名重查、开播补问),这几份缓存让这些轮次共用
// 「问成了」的答案,不再逐字重发同一个请求。条目到期作废:平台会补词、补译文,隔天的升级重试要看到新的;条数封顶:满了先清
// 过期的,还满就整份清空,常驻引擎扫库补空时不会一直涨。见 09 章决策 419、424。
//
// 各源取到的歌词结果(带正文、逐字、译文,一份几 KB 到几十 KB)用 newLyricResultCache;QQ、汽水「答了、没有」的结论和搜索
// 应答另有自己的期限(qqcache.go、soda.go)。

const (
	// lyricResultCacheTTL:同一首的后续几轮几乎都在几分钟内(日志里同一进程内的重问 93% 在 30 分钟内、全部在 6 小时内);
	// 升级重试按天退避,到时要重新问。
	lyricResultCacheTTL = 6 * time.Hour
	// lyricResultCacheMax:补空扫库约每分钟三首,128 条够盖住一首歌的后续几轮;满了整份清空,一份按 10 KB 算每个源不超过
	// 约 1.3 MB。
	lyricResultCacheMax = 128
)

// ttlCacheNow 可换,只为单测。
var ttlCacheNow = time.Now

// ttlCache:按字符串键存、到期作废、条数封顶的小缓存,自带锁。条目到 limit 条时先清掉过期的,还满就清空重来。
type ttlCache[V any] struct {
	mu    sync.Mutex
	ttl   time.Duration
	limit int
	m     map[string]ttlEntry[V]
}

type ttlEntry[V any] struct {
	v  V
	at time.Time
}

func newTTLCache[V any](ttl time.Duration, limit int) *ttlCache[V] {
	return &ttlCache[V]{ttl: ttl, limit: limit, m: map[string]ttlEntry[V]{}}
}

// cacheAskedDurationJitterSecs:按具体时长挑结果的源,缓存键只分时长知不知道(lrclibCacheKey、kugouCacheKey),问的时候带的
// 秒数记在缓存值里。现在的时长跟它差在这么多秒以内算同一问(读数抖动);差得更多(同一次播放里播放器改正了开播那一拍报错的
// 时长)按新时长重问,挑出来的可能是另一条、查无也可能变成查得到。同 LRCLIB /api/get 的 ±2 秒窗口。见 09 章决策 434。
const cacheAskedDurationJitterSecs = 2.0

// sameAskedDuration:按 asked 秒问出来的缓存,现在按 now 秒问能不能直接用。
func sameAskedDuration(asked, now float64) bool {
	return math.Abs(asked-now) <= cacheAskedDurationJitterSecs
}

// newLyricResultCache:各源取到的歌词结果用的那一档(lyricResultCacheTTL、lyricResultCacheMax)。
func newLyricResultCache[V any]() *ttlCache[V] {
	return newTTLCache[V](lyricResultCacheTTL, lyricResultCacheMax)
}

func (c *ttlCache[V]) get(key string) (V, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	e, ok := c.m[key]
	if !ok || ttlCacheNow().Sub(e.at) >= c.ttl {
		var zero V
		return zero, false
	}
	return e.v, true
}

func (c *ttlCache[V]) put(key string, v V) {
	c.mu.Lock()
	defer c.mu.Unlock()
	now := ttlCacheNow()
	if _, ok := c.m[key]; !ok && len(c.m) >= c.limit {
		for k, e := range c.m {
			if now.Sub(e.at) >= c.ttl {
				delete(c.m, k)
			}
		}
		if len(c.m) >= c.limit {
			c.m = map[string]ttlEntry[V]{}
		}
	}
	c.m[key] = ttlEntry[V]{v: v, at: now}
}

func (c *ttlCache[V]) delete(key string) {
	c.mu.Lock()
	delete(c.m, key)
	c.mu.Unlock()
}

// snapshot:没过期的条目抄一份(按键前缀找的那种遍历、单测用)。
func (c *ttlCache[V]) snapshot() map[string]V {
	c.mu.Lock()
	defer c.mu.Unlock()
	now := ttlCacheNow()
	out := make(map[string]V, len(c.m))
	for k, e := range c.m {
		if now.Sub(e.at) < c.ttl {
			out[k] = e.v
		}
	}
	return out
}

// bounds:这份缓存的期限和条数上限。
func (c *ttlCache[V]) bounds() (time.Duration, int) { return c.ttl, c.limit }

// len:存着的条数,含已过期、还没清掉的。
func (c *ttlCache[V]) len() int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return len(c.m)
}

func (c *ttlCache[V]) reset() {
	c.mu.Lock()
	c.m = map[string]ttlEntry[V]{}
	c.mu.Unlock()
}
