package main

import "time"

// ---- QQ 的短时进程内缓存 ----
//
// 同一首歌在一个进程里会被问好几轮(预取、播放、重新打分、换歌手名重查),这几份缓存让这些轮次共用「问成了」的答案,
// 不再逐字重发同一个请求。只存问成了的(含「答了、没有」);没问成的不存,下一轮照旧重试。缓存本身是 ttlcache.go 的 ttlCache。
// 见 09 章决策 419。
//   - qqClientSearchCache / qqSmartboxCache:按查询串存搜索的应答(含 0 条)。换歌手名那几轮「只按歌名搜」的查询逐字相同。
//   - qqLyricNoneCache:整行歌词接口答了、这首没有词(-1901、只有署名)的结论。拿到词的照旧进 qqLyricCache。
//   - qqQRCCache:逐字接口(网关 GetPlayLyricInfo、lyric_download)答了的结果,含「答了、没有逐字」。读本机缓存的不进。

const (
	qqSearchCacheTTL = 10 * time.Minute
	qqLyricCacheTTL  = 30 * time.Minute
)

var (
	qqClientSearchCache = newTTLCache[[]qqSearchItem](qqSearchCacheTTL, 512)
	qqSmartboxCache     = newTTLCache[qqSmartboxData](qqSearchCacheTTL, 512)
	qqLyricNoneCache    = newTTLCache[qqLyricResult](qqLyricCacheTTL, 1024)
	qqQRCCache          = newTTLCache[qqQRCResult](qqLyricCacheTTL, 256)
)
