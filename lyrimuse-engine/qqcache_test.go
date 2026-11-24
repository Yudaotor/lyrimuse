package main

import (
	"net/http"
	"strings"
	"testing"
	"time"
)

// withQQCacheClock 把 qqcache.go 的时钟换成可拨的,测完换回。
func withQQCacheClock(t *testing.T) *time.Time {
	t.Helper()
	now := time.Date(2026, 11, 24, 12, 0, 0, 0, time.UTC)
	saved := qqCacheNow
	qqCacheNow = func() time.Time { return now }
	t.Cleanup(func() { qqCacheNow = saved })
	return &now
}

func TestQQTTLCacheExpiresAndEvicts(t *testing.T) {
	now := withQQCacheClock(t)
	c := newQQTTLCache[int](time.Minute, 2)
	c.put("a", 1)
	if v, ok := c.get("a"); !ok || v != 1 {
		t.Fatalf("刚放进去该读得到:%v %v", v, ok)
	}
	*now = now.Add(time.Minute)
	if _, ok := c.get("a"); ok {
		t.Fatal("满 TTL 该作废")
	}
	// 满了先清过期的:a 过期被清,b 留着。
	c.put("b", 2)
	c.put("c", 3)
	if _, ok := c.get("b"); !ok {
		t.Fatal("没过期的不该被清")
	}
	if len(c.m) != 2 {
		t.Fatalf("过期的 a 该被清掉:%v", c.m)
	}
	// 满了又都没过期:整份清空再放。
	c.put("d", 4)
	if _, ok := c.get("b"); ok || len(c.m) != 1 {
		t.Fatalf("都没过期时清空重来:%v", c.m)
	}
	if v, ok := c.get("d"); !ok || v != 4 {
		t.Fatal("新放的那条该在")
	}
}

// 整行接口答了「这首没词」(-1901):同一首 30 分钟内不再问,过期后再问。没问成的不缓存。
func TestQQLyricCachesNoLyricsAnswer(t *testing.T) {
	resetQQParityState(t)
	now := withQQCacheClock(t)
	f := withQQFake(t, func(target string) (int, string) {
		if strings.HasSuffix(target, "/lyric/fcgi-bin/fcg_query_lyric_new.fcg") {
			return http.StatusOK, `{"retcode":-1901,"code":-1901,"subcode":-1901}`
		}
		return http.StatusNotFound, ""
	})
	const line = "c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg"
	for i := 0; i < 2; i++ {
		if l := qqLyric(qqRoundCtx(), "m1"); !l.trackFoundNoLyrics {
			t.Fatalf("第 %d 次该是有曲无词:%+v", i+1, l)
		}
	}
	if n := f.count(line); n != 1 {
		t.Fatalf("同一首该只问一次,问了 %d 次", n)
	}
	*now = now.Add(qqLyricCacheTTL)
	qqLyric(qqRoundCtx(), "m1")
	if n := f.count(line); n != 2 {
		t.Fatalf("过期后该再问,累计 %d 次", n)
	}
}

func TestQQLyricDoesNotCacheUnreached(t *testing.T) {
	resetQQParityState(t)
	f := withQQFake(t, func(string) (int, string) { return http.StatusInternalServerError, "" })
	qqLyric(qqRoundCtx(), "m1")
	qqLyric(qqRoundCtx(), "m1")
	if n := f.count("c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg"); n != 2 {
		t.Fatalf("没问成不缓存,两次都该问,问了 %d 次", n)
	}
}

// 逐字接口答了(哪怕没有逐字)同一首 30 分钟内不再问;网关没问成、lyric_download 答了的同样缓存;两边都没问成不缓存。
func TestQQQRCLyricCachesAnsweredResult(t *testing.T) {
	cipher := qqEncryptQRCForTest(t, qqTestQRCXML(qqTestQRCContent))
	for _, c := range []struct {
		name       string
		gateway    string // GetPlayLyricInfo 的应答,空 = 500
		download   int    // lyric_download 的状态码
		wantCached bool
	}{
		{"网关答了、有逐字", `{"lyric":"` + cipher + `","qrc_t":1,"lrc_t":0,"trans":"","roma":""}`, http.StatusNotFound, true},
		{"网关答了、没有逐字", `{"lyric":"","qrc_t":0,"lrc_t":0,"trans":"","roma":""}`, http.StatusNotFound, true},
		{"网关没问成、lyric_download 答了查无", "", http.StatusOK, true},
		{"两边都没问成", "", http.StatusInternalServerError, false},
	} {
		t.Run(c.name, func(t *testing.T) {
			resetQQParityState(t)
			resetQQSessionForTest(t)
			f := withQQFake(t, func(target string) (int, string) {
				switch {
				case strings.HasSuffix(target, "/v8/fcg-bin/fcg_play_single_song.fcg"):
					return http.StatusOK, `{"code":0,"data":[` + qqDetailRow + `]}`
				case strings.HasSuffix(target, "musicu:GetSession"):
					return http.StatusOK, musicuOK(`{"session":{"uid":"1","sid":"s1","userip":"1.1.1.1"}}`)
				case strings.HasSuffix(target, "musicu:GetPlayLyricInfo") && c.gateway != "":
					return http.StatusOK, musicuOK(c.gateway)
				case strings.HasSuffix(target, "/qqmusic/fcgi-bin/lyric_download.fcg"):
					return c.download, qqTestLyricDownloadBody("-1", "", "", "")
				}
				return http.StatusInternalServerError, ""
			})
			first := qqQRCLyric(qqRoundCtx(), "m1", "周杰伦", "测试曲", "叶惠美", 269)
			before := f.count("u.y.qq.com/musicu:GetPlayLyricInfo") + f.count("c.y.qq.com/qqmusic/fcgi-bin/lyric_download.fcg")
			second := qqQRCLyric(qqRoundCtx(), "m1", "周杰伦", "测试曲", "叶惠美", 269)
			after := f.count("u.y.qq.com/musicu:GetPlayLyricInfo") + f.count("c.y.qq.com/qqmusic/fcgi-bin/lyric_download.fcg")
			if cached := after == before; cached != c.wantCached {
				t.Fatalf("缓存=%v,期望 %v(请求 %d → %d)", cached, c.wantCached, before, after)
			}
			if first.yrc != second.yrc {
				t.Fatalf("两次结果该相同:%q / %q", first.yrc, second.yrc)
			}
		})
	}
}

// 换歌手名重查的几轮里,「只按歌名搜」那条查询逐字相同,10 分钟内只问一次;过期后再问。
func TestQQSearchCacheSharedAcrossArtistRounds(t *testing.T) {
	resetQQParityState(t)
	now := withQQCacheClock(t)
	asked := map[string]int{}
	withQQFakeReq(t, func(r *http.Request, target string) (int, string) {
		switch {
		case strings.HasSuffix(target, "/soso/fcgi-bin/client_search_cp"):
			asked["search "+r.URL.Query().Get("w")]++
			return http.StatusOK, `{"code":0,"data":{"song":{"list":[]}}}`
		case strings.HasSuffix(target, "/splcloud/fcgi-bin/smartbox_new.fcg"):
			asked["smartbox "+r.URL.Query().Get("key")]++
			return http.StatusOK, `{"code":0,"data":{"song":{"itemlist":[]},"album":{"itemlist":[]},"singer":{"itemlist":[]}}}`
		}
		return http.StatusNotFound, ""
	})
	resolveQQMusicMatch(qqRoundCtx(), "Some Band", "Unknown Song", "", 200)
	resolveQQMusicMatch(qqRoundCtx(), "Another Name", "Unknown Song", "", 200)
	if asked["search Unknown Song"] != 1 || asked["smartbox Unknown Song"] != 1 {
		t.Fatalf("只按歌名的查询该只问一次:%v", asked)
	}
	if asked["search Some Band Unknown Song"] != 1 || asked["search Another Name Unknown Song"] != 1 {
		t.Fatalf("带歌手名的查询各问一次:%v", asked)
	}
	*now = now.Add(qqSearchCacheTTL)
	resolveQQMusicMatch(qqRoundCtx(), "Third Name", "Unknown Song", "", 200)
	if asked["search Unknown Song"] != 2 {
		t.Fatalf("过期后该再问:%v", asked)
	}
}

// 搜索没问成(网页两个主机和网关都 500)不进缓存。
func TestQQClientSearchDoesNotCacheFailures(t *testing.T) {
	resetQQParityState(t)
	f := withQQFake(t, func(string) (int, string) { return http.StatusInternalServerError, "" })
	for i := 0; i < 2; i++ {
		if _, err := qqClientSearch(qqRoundCtx(), "晴天"); err == nil {
			t.Fatal("都没问成,该报错")
		}
	}
	if n := f.count("shc.y.qq.com/soso/fcgi-bin/client_search_cp"); n != 2 {
		t.Fatalf("没问成不缓存,两次都该问,问了 %d 次", n)
	}
}
