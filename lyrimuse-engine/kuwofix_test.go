package main

import (
	"encoding/json"
	"net/http"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

// kwResetCaches:清空酷我的两份进程内缓存、本地索引和失败原因,测试结束时还原。
func kwResetCaches(t *testing.T) {
	t.Helper()
	kuwoMu.Lock()
	saved, savedNone := kuwoCache, kuwoNoneCache
	kuwoCache, kuwoNoneCache = newLyricResultCache[kuwoResult](), newTTLCache[kuwoResult](kuwoNoneTTL, 1024)
	kuwoMu.Unlock()
	t.Cleanup(func() {
		kuwoMu.Lock()
		kuwoCache, kuwoNoneCache = saved, savedNone
		kuwoMu.Unlock()
	})
	resetKuwoLocalIndex(t, filepath.Join(t.TempDir(), "no-kuwo-client"))
	saveFailure := kuwoLastFailureNow()
	t.Cleanup(func() { kuwoSetLastFailure(saveFailure) })
	kuwoSetLastFailure("")
}

// kwCountingFake:按路由答话、数请求。
func kwCountingFake(t *testing.T, route func(r *http.Request, target string) (int, string)) func() int {
	t.Helper()
	var mu sync.Mutex
	n := 0
	withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
		mu.Lock()
		n++
		mu.Unlock()
		return route(r, target)
	})
	return func() int {
		mu.Lock()
		defer mu.Unlock()
		return n
	}
}

// kwRoute:搜索、网页端取词、mlyric 各回什么;空串的那一项回 404。
func kwRoute(search, getlyric, lrcx string) func(r *http.Request, target string) (int, string) {
	return func(r *http.Request, target string) (int, string) {
		switch {
		case strings.HasSuffix(target, "/r.s") || strings.HasSuffix(target, "/searchMusicBykeyWord"):
			if search != "" {
				return http.StatusOK, search
			}
		case strings.HasSuffix(target, "/openapi/v1/www/lyric/getlyric"):
			if getlyric != "" {
				return http.StatusOK, getlyric
			}
		case strings.HasSuffix(target, "/mobi.s"):
			if lrcx != "" {
				return http.StatusOK, lrcx
			}
		}
		return http.StatusNotFound, ""
	}
}

// kwLyricJSON:getlyric 的应答,五句,末句落在 lastSecs;mark 写进每一句好认是哪一份。
func kwLyricJSON(mark string, lastSecs int) string {
	var lines []string
	for i := 1; i <= 5; i++ {
		lines = append(lines, `{"time":"`+strconv.Itoa(lastSecs*i/5)+`.5","lineLyric":"`+mark+`第`+strconv.Itoa(i)+`句"}`)
	}
	return `{"code":200,"data":{"lrclist":[` + strings.Join(lines, ",") + `]}}`
}

const kwOneHit = `{"abslist":[{"MUSICRID":"MUSIC_214900","SONGNAME":"雨眠","ARTIST":"五月天","ALBUM":"爱情万岁","DURATION":"222"}]}`

func kwTwoVersions() string {
	return `{"abslist":[{"MUSICRID":"MUSIC_1","SONGNAME":"雨眠","ARTIST":"五月天","ALBUM":"精选","DURATION":"120"},` +
		`{"MUSICRID":"MUSIC_2","SONGNAME":"雨眠","ARTIST":"五月天","ALBUM":"爱情万岁","DURATION":"240"}]}`
}

// 第 3 条:缓存键分「时长知不知道」;不知道时长挑中的那份,之后知道时长的那一轮不拿去用。具体秒数不进键,差出读数抖动的照样重问。
func TestKuwoCacheKeySeparatesDurationKnown(t *testing.T) {
	if kuwoCacheKey("a", "t", "al", 0) == kuwoCacheKey("a", "t", "al", 240) {
		t.Error("时长知道与不知道应是两份")
	}
	if kuwoCacheKey("a", "t", "al", 240) != kuwoCacheKey("a", "t", "al", 241.5) {
		t.Error("具体秒数不该进键")
	}
	kwResetCaches(t)
	count := kwCountingFake(t, func(r *http.Request, target string) (int, string) {
		switch {
		case strings.HasSuffix(target, "/r.s"):
			return http.StatusOK, kwTwoVersions()
		case strings.HasSuffix(target, "/openapi/v1/www/lyric/getlyric"):
			if r.URL.Query().Get("musicId") == "1" {
				return http.StatusOK, kwLyricJSON("精选那份", 110)
			}
			return http.StatusOK, kwLyricJSON("原版那份", 230)
		case strings.HasSuffix(target, "/mobi.s"):
			return http.StatusOK, "garbage" // 问成了、这首没有逐字
		}
		return http.StatusNotFound, ""
	})
	if r := kuwoLyric(qqRoundCtx(), "五月天", "雨眠", "", 0); !strings.Contains(r.lyrics, "精选那份") {
		t.Fatalf("用例前提:时长 0 时挑中名次最前的 120 秒那条: %q", firstLine(r.lyrics))
	}
	first := count()
	r := kuwoLyric(qqRoundCtx(), "五月天", "雨眠", "", 240)
	if count() == first || !strings.Contains(r.lyrics, "原版那份") {
		t.Fatalf("知道时长那一轮应重问、挑 240 秒那条: 多发 %d 个, %q", count()-first, firstLine(r.lyrics))
	}
	second := count()
	if kuwoLyric(qqRoundCtx(), "五月天", "雨眠", "", 241); count() != second {
		t.Error("读数抖动以内应命中缓存")
	}
	if kuwoLyric(qqRoundCtx(), "五月天", "雨眠", "", 120); count() == second {
		t.Error("同一次播放里时长改正了 2 秒以上应按新时长重问")
	}
}

// 第 4 条:歌手写法对不上时,同名、专辑对得上、时长差 1% 以内照样认(真实搜索结果:七叔-叶泽浩《踏山河》酷我写「七叔（叶泽浩）」)。
func TestKuwoCandidateScoreTriangle(t *testing.T) {
	var out struct {
		Abslist []kuwoSearchItem `json:"abslist"`
	}
	if err := json.Unmarshal([]byte(readTestdata(t, "testdata/kuwo/search-qishu.json")), &out); err != nil {
		t.Fatal(err)
	}
	top := out.Abslist[0]
	if top.Artist != "七叔（叶泽浩）" || lyricSourceArtistMatches(top.Artist, "七叔-叶泽浩") || artistNameFormMatches(top.Artist, "七叔-叶泽浩") {
		t.Fatalf("用例前提:歌手闸本身不过: %+v", top)
	}
	other := top
	other.Artist = "路人甲"
	if kuwoCandidateScore(other, "七叔-叶泽浩", "踏山河", "踏山河", 168.139) >= 0 {
		t.Error("专辑名就是歌名(单曲)时专辑对得上证明不了同一张发行,歌手互不包含的不认")
	}
	for _, c := range []struct {
		name         string
		album        string
		durationSecs float64
		want         bool
	}{
		{"同名、专辑对得上、时长 1% 以内", "踏山河", 168.139, true},
		{"专辑对不上", "别的专辑", 168.139, false},
		{"时长差超过 1%", "踏山河", 175, false},
		{"不知道时长", "踏山河", 0, false},
	} {
		if got := kuwoCandidateScore(top, "七叔-叶泽浩", "踏山河", c.album, c.durationSecs) >= 0; got != c.want {
			t.Errorf("%s:过闸=%v,期望 %v", c.name, got, c.want)
		}
	}
	ranked := kuwoRankItems(out.Abslist, "七叔-叶泽浩", "踏山河", "踏山河", 168.139)
	if len(ranked) == 0 || ranked[0].MusicRID != "MUSIC_156483846" {
		t.Fatalf("应排出原版那条: %+v", ranked)
	}
	for _, it := range ranked {
		if strings.Contains(it.SongName, "伴奏") || strings.Contains(it.SongName, "DJ") {
			t.Errorf("版本不符的不该靠兜底进来: %s", it.SongName)
		}
	}
}

// 第 5 条:请求都问成了、没拿到词(查无此歌、有曲无词)缓存 30 分钟;有请求没问成的不进。
func TestKuwoNoneCache(t *testing.T) {
	nores := readTestdata(t, "testdata/kuwo/search-nores.json")
	empty := readTestdata(t, "testdata/kuwo/getlyric-empty.json")
	t.Run("查无此歌", func(t *testing.T) {
		kwResetCaches(t)
		count := kwCountingFake(t, kwRoute(nores, "", ""))
		kuwoLyric(qqRoundCtx(), "Unwoman", "Is She Secretly On My Side?", "Unremembered", 200)
		first := count()
		if first != 1 {
			t.Fatalf("用例前提:一轮 1 个搜索请求,发了 %d 个", first)
		}
		kuwoLyric(qqRoundCtx(), "Unwoman", "Is She Secretly On My Side?", "Unremembered", 200)
		if count() != first {
			t.Errorf("30 分钟内再问不该发请求,多发了 %d 个", count()-first)
		}
		saved := ttlCacheNow
		ttlCacheNow = func() time.Time { return time.Now().Add(kuwoNoneTTL + time.Minute) }
		t.Cleanup(func() { ttlCacheNow = saved })
		kuwoLyric(qqRoundCtx(), "Unwoman", "Is She Secretly On My Side?", "Unremembered", 200)
		if count() == first {
			t.Error("过期后应重新问")
		}
		ttlCacheNow = saved
		second := count()
		kuwoLyric(qqRoundCtx(), "Unwoman", "Is She Secretly On My Side?", "Unremembered", 230)
		if count() == second {
			t.Error("同一次播放里时长改正了 2 秒以上,查无的结论也应按新时长重问")
		}
	})
	t.Run("有曲无词", func(t *testing.T) {
		kwResetCaches(t)
		count := kwCountingFake(t, kwRoute(kwOneHit, empty, "garbage"))
		if r := kuwoLyric(qqRoundCtx(), "五月天", "雨眠", "爱情万岁", 222); r.lyrics != "" {
			t.Fatalf("用例前提:没有词: %q", r.lyrics)
		}
		first := count()
		kuwoLyric(qqRoundCtx(), "五月天", "雨眠", "爱情万岁", 222)
		if count() != first {
			t.Errorf("有曲无词也该缓存,多发了 %d 个", count()-first)
		}
		if _, ok := kuwoNoneCache.get(kuwoCacheKey("五月天", "雨眠", "爱情万岁", 222)); !ok {
			t.Error("结论应进查无缓存")
		}
	})
	t.Run("有词的进正常缓存、不进查无缓存", func(t *testing.T) {
		kwResetCaches(t)
		kwCountingFake(t, kwRoute(kwOneHit, kwLyricJSON("", 210), "garbage"))
		kuwoLyric(qqRoundCtx(), "五月天", "雨眠", "爱情万岁", 222)
		key := kuwoCacheKey("五月天", "雨眠", "爱情万岁", 222)
		_, inNone := kuwoNoneCache.get(key)
		if _, in := kuwoCache.get(key); !in || inNone {
			t.Errorf("有词的进正常缓存:in=%v inNone=%v", in, inNone)
		}
	})
	for _, c := range []struct {
		name  string
		route func(r *http.Request, target string) (int, string)
	}{
		{"搜索没问成", func(r *http.Request, target string) (int, string) { return http.StatusServiceUnavailable, "" }},
		{"取词全都没问成", func(r *http.Request, target string) (int, string) {
			if strings.HasSuffix(target, "/r.s") {
				return http.StatusOK, kwOneHit
			}
			return http.StatusServiceUnavailable, ""
		}},
	} {
		t.Run(c.name, func(t *testing.T) {
			kwResetCaches(t)
			count := kwCountingFake(t, c.route)
			kuwoLyric(qqRoundCtx(), "五月天", "雨眠", "爱情万岁", 222)
			first := count()
			kuwoLyric(qqRoundCtx(), "五月天", "雨眠", "爱情万岁", 222)
			if count() == first {
				t.Error("有请求没问成,结论不该缓存")
			}
		})
	}
}

// 第 7 条:歌手为空不发请求。
func TestKuwoEmptyArtistAsksNothing(t *testing.T) {
	kwResetCaches(t)
	count := kwCountingFake(t, kwRoute(kwOneHit, "", ""))
	for _, artist := range []string{"", "  "} {
		if r := kuwoLyric(qqRoundCtx(), artist, "雨眠", "爱情万岁", 222); r.lyrics != "" || count() != 0 {
			t.Errorf("歌手 %q:不该发请求,发了 %d 个", artist, count())
		}
	}
}

// 第 6 条:401 / 403 / 451 和 getlyric 的拒绝码算没问成、报 kuwo_rejected、不缓存;之后正常答了就清掉。
func TestKuwoRejectedReportsFailure(t *testing.T) {
	for _, c := range []struct {
		name  string
		route func(r *http.Request, target string) (int, string)
	}{
		{"搜索 403", func(r *http.Request, target string) (int, string) { return http.StatusForbidden, "" }},
		{"取词 451", func(r *http.Request, target string) (int, string) {
			if strings.HasSuffix(target, "/r.s") {
				return http.StatusOK, kwOneHit
			}
			return http.StatusUnavailableForLegalReasons, ""
		}},
		{"getlyric 拒绝码、mlyric 401", func(r *http.Request, target string) (int, string) {
			switch {
			case strings.HasSuffix(target, "/r.s"):
				return http.StatusOK, kwOneHit
			case strings.HasSuffix(target, "/openapi/v1/www/lyric/getlyric"):
				return http.StatusOK, `{"code":-1,"msg":"参数错误","success":false}`
			}
			return http.StatusUnauthorized, ""
		}},
	} {
		t.Run(c.name, func(t *testing.T) {
			kwResetCaches(t)
			kwCountingFake(t, c.route)
			if r := kuwoLyric(qqRoundCtx(), "五月天", "雨眠", "爱情万岁", 222); r.lyrics != "" {
				t.Fatalf("被拒时不该有词: %q", r.lyrics)
			}
			key := kuwoCacheKey("五月天", "雨眠", "爱情万岁", 222)
			_, inNone := kuwoNoneCache.get(key)
			if _, in := kuwoCache.get(key); in || inNone {
				t.Error("被拒算没问成,结论不该缓存")
			}
			if got := (kuwoProvider{}).DiagnosedFailure(); got != lyricFailureReasonKuwoRejected {
				t.Errorf("失败原因 %q,期望 %s", got, lyricFailureReasonKuwoRejected)
			}
		})
	}
	// 取词接口拒绝、别的接口没问成(不是拒绝):失败原因是取词那一处报的。
	for _, c := range []struct {
		name  string
		route func(r *http.Request, target string) (int, string)
	}{
		{"getlyric 拒绝码", func(r *http.Request, target string) (int, string) {
			if strings.HasSuffix(target, "/openapi/v1/www/lyric/getlyric") {
				return http.StatusOK, `{"code":-1,"msg":"参数错误","success":false}`
			}
			return http.StatusServiceUnavailable, ""
		}},
		{"mlyric 403", func(r *http.Request, target string) (int, string) {
			if strings.HasSuffix(target, "/mobi.s") {
				return http.StatusForbidden, ""
			}
			return http.StatusServiceUnavailable, ""
		}},
	} {
		t.Run(c.name, func(t *testing.T) {
			kwResetCaches(t)
			kwCountingFake(t, c.route)
			ctx := qqRoundCtx()
			if c.name == "mlyric 403" {
				kuwoFetchLrcxYRC(ctx, "214900")
			} else {
				kuwoFetchLyric(ctx, "214900")
			}
			if got := (kuwoProvider{}).DiagnosedFailure(); got != lyricFailureReasonKuwoRejected {
				t.Errorf("失败原因 %q,期望 %s", got, lyricFailureReasonKuwoRejected)
			}
		})
	}
	for _, c := range []struct {
		name  string
		route func(r *http.Request, target string) (int, string)
	}{
		{"搜索正常答了查无", kwRoute(readTestdata(t, "testdata/kuwo/search-nores.json"), "", "")},
		{"取词正常答了", func(r *http.Request, target string) (int, string) {
			if strings.HasSuffix(target, "/r.s") {
				return http.StatusForbidden, ""
			}
			return http.StatusOK, `{"code":200,"data":{}}`
		}},
		{"mlyric 正常答了", func(r *http.Request, target string) (int, string) {
			if strings.HasSuffix(target, "/mobi.s") {
				return http.StatusOK, "garbage"
			}
			return http.StatusForbidden, ""
		}},
	} {
		t.Run("清掉:"+c.name, func(t *testing.T) {
			kwResetCaches(t)
			kwCountingFake(t, c.route)
			kuwoSetLastFailure(lyricFailureReasonKuwoRejected)
			ctx := qqRoundCtx()
			switch c.name {
			case "搜索正常答了查无":
				kuwoSearch(ctx, "五月天", "雨眠")
			case "取词正常答了":
				kuwoFetchLyric(ctx, "214900")
			default:
				kuwoFetchLrcxYRC(ctx, "214900")
			}
			if got := (kuwoProvider{}).DiagnosedFailure(); got != "" {
				t.Errorf("正常答了应清掉失败原因,还是 %q", got)
			}
		})
	}
	// 拒绝记进接口熔断:连着被拒的那个端点停发。
	kwResetCaches(t)
	count := kwCountingFake(t, func(r *http.Request, target string) (int, string) { return http.StatusForbidden, "" })
	for range 6 {
		kuwoSearch(qqRoundCtx(), "五月天", "雨眠")
	}
	if n := count(); n >= 6*len(kuwoSearchEndpoints) {
		t.Errorf("连着被拒的端点应停发,6 轮发了 %d 个", n)
	}
}
