package main

import (
	"net/http"
	"strconv"
	"testing"
	"time"
)

// withTTLCacheClock 把 ttlcache.go 的时钟换成可拨的,测完换回。
func withTTLCacheClock(t *testing.T) *time.Time {
	t.Helper()
	now := time.Date(2026, 11, 24, 12, 0, 0, 0, time.UTC)
	saved := ttlCacheNow
	ttlCacheNow = func() time.Time { return now }
	t.Cleanup(func() { ttlCacheNow = saved })
	return &now
}

func TestTTLCacheExpiresAndEvicts(t *testing.T) {
	now := withTTLCacheClock(t)
	c := newTTLCache[int](time.Minute, 2)
	c.put("a", 1)
	if v, ok := c.get("a"); !ok || v != 1 {
		t.Fatalf("刚放进去该读得到:%v %v", v, ok)
	}
	*now = now.Add(time.Minute)
	if _, ok := c.get("a"); ok {
		t.Fatal("满 TTL 该作废")
	}
	if got := c.snapshot(); len(got) != 0 {
		t.Fatalf("过期的不进快照:%v", got)
	}
	// 满了先清过期的:a 过期被清,b 留着。
	c.put("b", 2)
	c.put("c", 3)
	if _, ok := c.get("b"); !ok {
		t.Fatal("没过期的不该被清")
	}
	if c.len() != 2 {
		t.Fatalf("过期的 a 该被清掉:%v", c.m)
	}
	// 改已有的键不算新加一条,不清。
	c.put("c", 30)
	if v, ok := c.get("b"); !ok || v != 2 {
		t.Fatal("改已有的键不该清掉别的")
	}
	// 满了又都没过期:整份清空再放。
	c.put("d", 4)
	if _, ok := c.get("b"); ok || c.len() != 1 {
		t.Fatalf("都没过期时清空重来:%v", c.m)
	}
	if v, ok := c.get("d"); !ok || v != 4 {
		t.Fatal("新放的那条该在")
	}
	c.delete("d")
	c.put("e", 5)
	c.reset()
	if c.len() != 0 {
		t.Fatal("reset 清空")
	}
}

// 各源的歌词结果缓存都是同一档:lyricResultCacheTTL 后作废、最多 lyricResultCacheMax 条;汽水的搜索、联想曲目信息各有上限。
func TestLyricSourceResultCachesAreBounded(t *testing.T) {
	type bounded interface{ bounds() (time.Duration, int) }
	for name, c := range map[string]bounded{
		"kugou": kugouCache, "kuwo": kuwoCache, "lrclib": lrclibCache, "megalobiz": megalobizCache, "genie": genieCache,
		"zing": zingCache, "migu": miguCache, "deezer": deezerCache, "vibe": vibeCache, "petitlyrics": petitCache,
		"ytmusic": ytmusicCache, "applemusic": applemusicCache, "soda": sodaCache, "netease": neteaseCache,
		"qq match": qqURLCache, "qq lyric": qqLyricCache,
	} {
		if ttl, limit := c.bounds(); ttl != lyricResultCacheTTL || limit != lyricResultCacheMax {
			t.Errorf("%s:%v / %d 条,该是 %v / %d 条", name, ttl, limit, lyricResultCacheTTL, lyricResultCacheMax)
		}
	}
	if ttl, limit := sodaSearchCache.bounds(); ttl != sodaSearchTTL || limit != sodaSearchCacheMax {
		t.Errorf("汽水搜索:%v / %d", ttl, limit)
	}
	if ttl, limit := sodaSuggestMeta.bounds(); ttl != lyricResultCacheTTL || limit != sodaSuggestMetaMax {
		t.Errorf("汽水联想曲目信息:%v / %d", ttl, limit)
	}
}

// 汽水取到的词留 lyricResultCacheTTL:之内同一个 id 不再问,过了再问一次(平台会补译文)。
func TestSodaLyricResultExpires(t *testing.T) {
	now := withTTLCacheClock(t)
	f := sodaSuggestFake(t, http.StatusOK, "", "", map[string]sodaSeoTrackResponse{
		"82": sodaTestSeoFor("82", "Sorry", "方大同", 222653, sodaTestLyricContent),
	})
	seo := func() int { return f.count("https://" + sodaSeoTrackHost + sodaSeoTrackPath) }
	for range 2 {
		if r, _ := sodaLyricByID(qqRoundCtx(), "82", "方大同", "Sorry"); r.empty() {
			t.Fatal("该取到词")
		}
	}
	if seo() != 1 {
		t.Fatalf("有效期内只问一次,实际 %d 次", seo())
	}
	*now = now.Add(6*time.Hour - time.Minute)
	if r, _ := sodaLyricByID(qqRoundCtx(), "82", "方大同", "Sorry"); r.empty() || seo() != 1 {
		t.Fatalf("6 小时之内读缓存,实际累计 %d 次", seo())
	}
	*now = now.Add(time.Minute)
	if r, _ := sodaLyricByID(qqRoundCtx(), "82", "方大同", "Sorry"); r.empty() || seo() != 2 {
		t.Errorf("满 6 小时再问一次,实际累计 %d 次", seo())
	}
}

// 一份歌词结果缓存最多 128 条:第 129 条进来时(都没过期)整份清空,只剩它。
func TestLyricResultCacheHolds128(t *testing.T) {
	withTTLCacheClock(t)
	c := newLyricResultCache[int]()
	for i := range 128 {
		c.put(strconv.Itoa(i), i)
	}
	if c.len() != 128 {
		t.Fatalf("128 条该都留着,实际 %d", c.len())
	}
	c.put("128", 128)
	if c.len() != 1 {
		t.Errorf("第 129 条进来整份清空,实际 %d 条", c.len())
	}
}
