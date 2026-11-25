package main

import (
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"
)

// miguResetCaches:清掉咪咕进程内的两份缓存和失败原因,测试结束时还原。
func miguResetCaches(t *testing.T) {
	t.Helper()
	resetSourceCachesForTest(t)
	miguMu.Lock()
	saved := miguCache
	miguCache = newLyricResultCache[miguResult]()
	miguMu.Unlock()
	savedReason := miguLastFailureNow()
	miguSetLastFailure("")
	t.Cleanup(func() {
		miguMu.Lock()
		miguCache = saved
		miguMu.Unlock()
		miguSetLastFailure(savedReason)
	})
}

// miguCountingFake:按 route 答,数一共发了几个请求。
func miguCountingFake(t *testing.T, route func(target string) (int, string)) func() int {
	t.Helper()
	var mu sync.Mutex
	n := 0
	withKugouFake(t, func(target string) (int, string) {
		mu.Lock()
		n++
		mu.Unlock()
		return route(target)
	})
	return func() int {
		mu.Lock()
		defer mu.Unlock()
		return n
	}
}

const miguNoResult = `{"code":"000000","songResultData":{"result":[]}}`

func TestMiguEmptyArtistAsksNothing(t *testing.T) {
	miguResetCaches(t)
	count := miguCountingFake(t, func(string) (int, string) { return http.StatusOK, miguNoResult })
	for _, artist := range []string{"", "  "} {
		if r := miguLyric(qqRoundCtx(), artist, "安和桥", "", 251); r.lyrics != "" {
			t.Fatalf("歌手为空不该有结果: %+v", r)
		}
	}
	if n := count(); n != 0 {
		t.Errorf("歌手为空不该发请求,发了 %d 个", n)
	}
}

// 查无此歌、纯音乐占位这类问成了、没拿到词的结论缓存 30 分钟(键带时长,换时长重问);过期重问;搜索没问成、取词没问成不缓存。
func TestMiguNoneCache(t *testing.T) {
	ask := func() miguResult { return miguLyric(qqRoundCtx(), "Lyrimuse测试", "查无此歌", "", 200) }
	t.Run("查无此歌", func(t *testing.T) {
		miguResetCaches(t)
		count := miguCountingFake(t, func(string) (int, string) { return http.StatusOK, miguNoResult })
		ask()
		if n := count(); n != 2 {
			t.Fatalf("头一回该问两种搜法,问了 %d 次", n)
		}
		ask()
		if n := count(); n != 2 {
			t.Errorf("30 分钟内再问不该发请求,共 %d 次", n)
		}
		miguLyric(qqRoundCtx(), "Lyrimuse测试", "查无此歌", "", 230)
		if n := count(); n != 4 {
			t.Errorf("换了时长该重问,共 %d 次", n)
		}
		saved := ttlCacheNow
		ttlCacheNow = func() time.Time { return time.Now().Add(31 * time.Minute) }
		t.Cleanup(func() { ttlCacheNow = saved })
		ask()
		if n := count(); n != 6 {
			t.Errorf("30 分钟过后该重问,共 %d 次", n)
		}
	})
	t.Run("纯音乐占位", func(t *testing.T) {
		miguResetCaches(t)
		search := miguParitySearch(`{"name":"查无此歌","singers":[{"name":"Lyrimuse测试"}],"lyricUrl":"https://d.musicapp.migu.cn/l/1.lrc"}`)
		count := miguCountingFake(t, func(target string) (int, string) {
			if strings.HasSuffix(target, "/content/search_all.do") {
				return http.StatusOK, search
			}
			return http.StatusOK, "[00:00.00]此歌曲为纯音乐，请欣赏\n"
		})
		if r := ask(); !r.instrumental {
			t.Fatalf("该说纯音乐: %+v", r)
		}
		before := count()
		if r := ask(); !r.instrumental || count() != before {
			t.Errorf("缓存里的纯音乐说法该原样交回、不发请求: %+v,请求 %d → %d", r, before, count())
		}
	})
	t.Run("有词的不进查无缓存", func(t *testing.T) {
		miguResetCaches(t)
		search := miguParitySearch(`{"name":"查无此歌","singers":[{"name":"Lyrimuse测试"}],"lyricUrl":"https://d.musicapp.migu.cn/l/1.lrc"}`)
		miguCountingFake(t, func(target string) (int, string) {
			if strings.HasSuffix(target, "/content/search_all.do") {
				return http.StatusOK, search
			}
			return http.StatusOK, miguFakeLRC
		})
		if r := ask(); r.lyrics == "" {
			t.Fatal("该有词")
		}
		if _, ok := miguNoneCache.get("Lyrimuse测试|查无此歌||200"); ok {
			t.Error("有词的结论不进查无缓存")
		}
	})
	for _, c := range []struct {
		name  string
		route func(target string) (int, string)
	}{
		{"搜索没问成", func(string) (int, string) { return http.StatusInternalServerError, "" }},
		{"第二种搜法没问成", func() func(string) (int, string) {
			var mu sync.Mutex
			searches := 0
			return func(target string) (int, string) {
				mu.Lock()
				defer mu.Unlock()
				if strings.HasSuffix(target, "/content/search_all.do") {
					if searches++; searches == 1 {
						return http.StatusOK, miguNoResult
					}
				}
				return http.StatusInternalServerError, ""
			}
		}()},
		{"取词没问成", func(target string) (int, string) {
			if strings.HasSuffix(target, "/content/search_all.do") {
				return http.StatusOK, miguParitySearch(`{"name":"查无此歌","singers":[{"name":"Lyrimuse测试"}],"lyricUrl":"https://d.musicapp.migu.cn/l/1.lrc"}`)
			}
			return http.StatusInternalServerError, ""
		}},
	} {
		t.Run(c.name, func(t *testing.T) {
			miguResetCaches(t)
			miguCountingFake(t, c.route)
			ask()
			if _, ok := miguNoneCache.get("Lyrimuse测试|查无此歌||200"); ok {
				t.Error("有请求没问成,结论不该缓存")
			}
		})
	}
}

// 歌手闸不过时走三角验证:同名、专辑对得上、估出的时长差 1% 以内收;专辑对不上、差过 1%、不知道本地时长、版本对不上都不收;
// 专辑名就是歌名(单曲)时两边歌手名还要互相包含。
func TestMiguCandidateScoreTriangle(t *testing.T) {
	item := func(singer, album string) miguSearchItem {
		return miguItemFromJSON(t, `{"name":"初恋","lyricUrl":"https://d.musicapp.migu.cn/x","singers":[{"name":"`+singer+`"}],`+
			`"albums":[{"id":"1","name":"`+album+`"}],"newRateFormats":`+miguRateFormatsJSON("3200000")+`}`)
	}
	for _, c := range []struct {
		name         string
		it           miguSearchItem
		title, album string
		local        float64
		want         bool
	}{
		{"同名同专辑时长对得上", item("回春丹乐队", "回春丹"), "初恋", "回春丹", 201, true},
		{"专辑对不上", item("回春丹乐队", "别的专辑"), "初恋", "回春丹", 201, false},
		{"时长差过 1%", item("回春丹乐队", "回春丹"), "初恋", "回春丹", 203, false},
		{"不知道本地时长", item("回春丹乐队", "回春丹"), "初恋", "回春丹", 0, false},
		{"单曲:歌手互相包含", item("回春丹乐队", "初恋"), "初恋", "初恋", 200, true},
		{"单曲:歌手互不包含", item("翻唱的人", "初恋"), "初恋", "初恋", 200, false},
		{"版本对不上", item("回春丹乐队", "回春丹"), "初恋 (Live)", "回春丹", 200, false},
	} {
		if got := miguCandidateScore(c.it, "回春丹", c.title, c.album, c.local) >= 0; got != c.want {
			t.Errorf("%s:收=%v want %v", c.name, got, c.want)
		}
	}
}

// 搜索、备用搜索、歌词文件回 401 / 403 / 451,或搜索应答体的 code 不是 000000(别的接口没问成、只有它拒绝时同样):算没问成、不缓存、报 migu_rejected;正常答了(含查无)清掉;
// 连着被拒的端点停发。
func TestMiguRejectedReportsFailure(t *testing.T) {
	search := miguParitySearch(`{"name":"稻香","singers":[{"name":"周杰伦"}],"lyricUrl":"https://d.musicapp.migu.cn/l/1.lrc","mrcurl":"https://d.musicapp.migu.cn/l/1.mrc"}`)
	for _, c := range []struct {
		name  string
		route func(target string) (int, string)
	}{
		{"搜索 403、备用搜索 401", func(target string) (int, string) {
			if strings.HasSuffix(target, "/content/search_all.do") {
				return http.StatusForbidden, ""
			}
			return http.StatusUnauthorized, ""
		}},
		{"只有备用搜索 401", func(target string) (int, string) {
			if strings.HasSuffix(target, "/music_search/v3/search/searchAll") {
				return http.StatusUnauthorized, ""
			}
			return http.StatusInternalServerError, ""
		}},
		{"搜索拒绝码", func(target string) (int, string) {
			if strings.HasSuffix(target, "/content/search_all.do") {
				return http.StatusOK, `{"code":"200002","info":"拒绝"}`
			}
			return http.StatusInternalServerError, ""
		}},
		{"备用搜索拒绝码", func(target string) (int, string) {
			if strings.HasSuffix(target, "/music_search/v3/search/searchAll") {
				return http.StatusOK, `{"code":"200002"}`
			}
			return http.StatusInternalServerError, ""
		}},
		{"歌词文件 451", func(target string) (int, string) {
			if strings.HasSuffix(target, "/content/search_all.do") {
				return http.StatusOK, search
			}
			return http.StatusUnavailableForLegalReasons, ""
		}},
	} {
		t.Run(c.name, func(t *testing.T) {
			miguResetCaches(t)
			miguCountingFake(t, c.route)
			if r := miguLyric(qqRoundCtx(), "周杰伦", "稻香", "", 223); r.lyrics != "" {
				t.Fatalf("被拒时不该有词: %q", r.lyrics)
			}
			_, inNone := miguNoneCache.get("周杰伦|稻香||223")
			if _, in := miguCache.get("周杰伦|稻香||223"); in || inNone {
				t.Error("被拒算没问成,结论不该缓存")
			}
			if got := (miguProvider{}).DiagnosedFailure(); got != lyricFailureReasonMiguRejected {
				t.Errorf("失败原因 %q,期望 %s", got, lyricFailureReasonMiguRejected)
			}
		})
	}
	for _, c := range []struct {
		name  string
		route func(target string) (int, string)
	}{
		{"搜索查无", func(string) (int, string) { return http.StatusOK, miguNoResult }},
		{"备用搜索查无", func(target string) (int, string) {
			if strings.HasSuffix(target, "/music_search/v3/search/searchAll") {
				return http.StatusOK, `{"code":"000000","songResultData":{"resultList":[]}}`
			}
			return http.StatusForbidden, ""
		}},
		{"歌词文件取到了", func(target string) (int, string) {
			if strings.HasSuffix(target, "/content/search_all.do") {
				return http.StatusOK, search
			}
			if strings.HasSuffix(target, "/l/1.lrc") {
				return http.StatusOK, miguFakeLRC
			}
			return http.StatusForbidden, ""
		}},
	} {
		t.Run("清掉:"+c.name, func(t *testing.T) {
			miguResetCaches(t)
			miguCountingFake(t, c.route)
			ctx := qqRoundCtx()
			switch c.name {
			case "歌词文件取到了":
				miguSetLastFailure(lyricFailureReasonMiguRejected)
				miguFetchLRC(ctx, "https://d.musicapp.migu.cn/l/1.lrc")
			default:
				miguSetLastFailure(lyricFailureReasonMiguRejected)
				miguSearchQuery(ctx, "周杰伦 稻香")
			}
			if got := (miguProvider{}).DiagnosedFailure(); got != "" {
				t.Errorf("正常答了应清掉失败原因,还是 %q", got)
			}
		})
	}
	// 拒绝记进接口熔断:连着被拒的那个端点停发。
	miguResetCaches(t)
	count := miguCountingFake(t, func(string) (int, string) { return http.StatusForbidden, "" })
	for range 6 {
		miguSearchQuery(qqRoundCtx(), "周杰伦 稻香")
	}
	if n := count(); n >= 6*(len(miguSearchHosts)+1) {
		t.Errorf("连着被拒的端点应停发,6 轮发了 %d 个", n)
	}
}

// 真实应答:MJ《Buttercup》咪咕那条歌名粘着「纯音乐」、歌词文件是占位句。咪咕说纯音乐、别家都没有时,这一轮的纯音乐结论只靠咪咕一家,
// 照决策 426 隔 7 天全源补搜。
func TestMiguInstrumentalClaimGetsRechecked(t *testing.T) {
	resetSourceCachesForTest(t)
	miguFileFake(t, miguTestdata(t, "search-buttercup.json"), map[string]string{"/4f/97/db4192ae3c4548548a1cf2a579916bfb": "[00:00.00]此歌曲为纯音乐，请欣赏\n"})
	const artist, title, album = "Michael Jackson", "Buttercup ft. The Notorious B.I.G.", "Make Believe"
	r := resolveMiguLyric(qqRoundCtx(), artist, title, album, 209)
	if !r.instrumental {
		t.Fatalf("咪咕该说纯音乐: %+v", r)
	}
	raw := map[string]lyricSourceResult{lyricSourceMigu: {source: lyricSourceMigu, instrumental: r.instrumental, matchTitle: r.title, matchArtist: r.artist, matchAlbum: r.album, srcDur: r.durationSecs}}
	scored := rankLyricSourceResults(artist, title, album, 209, raw)
	if !instrumentalRestsOnOneSource(scored, title, album) {
		t.Errorf("纯音乐只靠咪咕一家,该进补搜: %+v", scored)
	}
}
