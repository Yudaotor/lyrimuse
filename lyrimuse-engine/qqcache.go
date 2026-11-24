package main

import (
	"sync"
	"time"
)

// ---- QQ 的短时进程内缓存 ----
//
// 同一首歌在一个进程里会被问好几轮(预取、播放、重新打分、换歌手名重查),这几份缓存让这些轮次共用「问成了」的答案,
// 不再逐字重发同一个请求。只存问成了的(含「答了、没有」);没问成的不存,下一轮照旧重试。见 09 章决策 419。
//   - qqClientSearchCache / qqSmartboxCache:按查询串存搜索的应答(含 0 条)。换歌手名那几轮「只按歌名搜」的查询逐字相同。
//   - qqLyricNoneCache:整行歌词接口答了、这首没有词(-1901、只有署名)的结论。拿到词的照旧进 qqLyricCache。
//   - qqQRCCache:逐字接口(网关 GetPlayLyricInfo、lyric_download)答了的结果,含「答了、没有逐字」。读本机缓存的不进。

const (
	qqSearchCacheTTL = 10 * time.Minute
	qqLyricCacheTTL  = 30 * time.Minute
)

// qqCacheNow 可换,只为单测。
var qqCacheNow = time.Now

// qqTTLCache:按字符串键存、到期作废的小缓存。条目到 limit 条时先清掉过期的,还满就清空重来。
type qqTTLCache[V any] struct {
	mu    sync.Mutex
	ttl   time.Duration
	limit int
	m     map[string]qqTTLEntry[V]
}

type qqTTLEntry[V any] struct {
	v  V
	at time.Time
}

func newQQTTLCache[V any](ttl time.Duration, limit int) *qqTTLCache[V] {
	return &qqTTLCache[V]{ttl: ttl, limit: limit, m: map[string]qqTTLEntry[V]{}}
}

func (c *qqTTLCache[V]) get(key string) (V, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	e, ok := c.m[key]
	if !ok || qqCacheNow().Sub(e.at) >= c.ttl {
		var zero V
		return zero, false
	}
	return e.v, true
}

func (c *qqTTLCache[V]) put(key string, v V) {
	c.mu.Lock()
	defer c.mu.Unlock()
	now := qqCacheNow()
	if len(c.m) >= c.limit {
		for k, e := range c.m {
			if now.Sub(e.at) >= c.ttl {
				delete(c.m, k)
			}
		}
		if len(c.m) >= c.limit {
			c.m = map[string]qqTTLEntry[V]{}
		}
	}
	c.m[key] = qqTTLEntry[V]{v: v, at: now}
}

func (c *qqTTLCache[V]) reset() {
	c.mu.Lock()
	c.m = map[string]qqTTLEntry[V]{}
	c.mu.Unlock()
}

var (
	qqClientSearchCache = newQQTTLCache[[]qqSearchItem](qqSearchCacheTTL, 512)
	qqSmartboxCache     = newQQTTLCache[qqSmartboxData](qqSearchCacheTTL, 512)
	qqLyricNoneCache    = newQQTTLCache[qqLyricResult](qqLyricCacheTTL, 1024)
	qqQRCCache          = newQQTTLCache[qqQRCResult](qqLyricCacheTTL, 256)
)
