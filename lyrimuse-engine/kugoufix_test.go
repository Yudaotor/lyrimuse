package main

import (
	"encoding/base64"
	"fmt"
	"net/http"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// kgResetCaches:清空酷狗的两份进程内缓存和本地索引,测试结束时还原。
func kgResetCaches(t *testing.T) {
	t.Helper()
	kugouMu.Lock()
	saved, savedNone := kugouCache, kugouNoneCache
	kugouCache, kugouNoneCache = newLyricResultCache[kugouResult](), newTTLCache[kugouResult](kugouNoneTTL, 1024)
	kugouMu.Unlock()
	t.Cleanup(func() {
		kugouMu.Lock()
		kugouCache, kugouNoneCache = saved, savedNone
		kugouMu.Unlock()
	})
	resetKugouLocalIndex(t, filepath.Join(t.TempDir(), "no-kugou-client"))
	saveFailure := kugouLastFailureNow()
	t.Cleanup(func() { kugouSetLastFailure(saveFailure) })
	kugouSetLastFailure("")
}

// kgCountingFake:按路由答话、数请求。
func kgCountingFake(t *testing.T, route func(r *http.Request, target string) (int, string)) func() int {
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

const kgSearchPure = `{"status":1,"errcode":0,"data":{"info":[{"hash":"p","songname":"%s","singername":"A","album_name":"Al","duration":200,"trans_param":{"language":"纯音乐"}}]}}`

const kgKrcsEmpty = `{"status":200,"errcode":200,"candidates":[]}`

// 第 5 条:语种标签「纯音乐」只在取词的请求都问成了时才发;挑中的是伴奏版、本地不是时也不发。
func TestKugouNoVocalsOnlyWhenAnswered(t *testing.T) {
	for _, c := range []struct {
		name, song, local string
		krcsDown          bool
		siblingDown       bool
		want              bool
	}{
		{"问成了、没词", "Song", "Song", false, false, true},
		{"查歌词库没问成", "Song", "Song", true, false, false},
		{"挑中的是伴奏版", "Song (Instrumental)", "Song", false, false, false},
		{"本地也是伴奏版", "Song (Instrumental)", "Song (Instrumental)", false, false, true},
		{"兄弟条目没问成", "Song", "Song", false, true, false},
	} {
		t.Run(c.name, func(t *testing.T) {
			kgResetCaches(t)
			kgCountingFake(t, func(r *http.Request, target string) (int, string) {
				switch {
				case strings.HasSuffix(target, "/api/v3/search/song"):
					if c.siblingDown {
						return http.StatusOK, `{"status":1,"errcode":0,"data":{"info":[` +
							`{"hash":"p","songname":"Song","singername":"A","duration":200,"trans_param":{"language":"纯音乐"}},` +
							`{"hash":"s","songname":"Song (Explicit)","singername":"A","duration":200}]}}`
					}
					return http.StatusOK, fmt.Sprintf(kgSearchPure, c.song)
				case strings.HasSuffix(target, ".kugou.com/search"):
					if c.krcsDown || r.URL.Query().Get("hash") == "s" {
						return http.StatusServiceUnavailable, ""
					}
					return http.StatusOK, kgKrcsEmpty
				}
				return http.StatusNotFound, ""
			})
			if r := resolveKugouLyric(qqRoundCtx(), "A", c.local, "Al", 200); r.noVocals != c.want {
				t.Errorf("noVocals=%v,期望 %v", r.noVocals, c.want)
			}
		})
	}
}

// 第 7 条:缓存键分「时长知不知道」,具体秒数不进键。
func TestKugouCacheKeySeparatesDurationKnown(t *testing.T) {
	if kugouCacheKey("a", "t", "al", 0) == kugouCacheKey("a", "t", "al", 200) {
		t.Error("时长知道与不知道应是两份")
	}
	if kugouCacheKey("a", "t", "al", 200) != kugouCacheKey("a", "t", "al", 201.5) {
		t.Error("具体秒数不该进键")
	}
	kgResetCaches(t)
	krc := `{"status":200,"content":"` + kgTestKRCContent(t, kgTestKRC) + `"}`
	count := kgCountingFake(t, func(r *http.Request, target string) (int, string) {
		switch {
		case strings.HasSuffix(target, "/api/v3/search/song"):
			return http.StatusOK, kgSearchHit
		case strings.HasSuffix(target, ".kugou.com/search"):
			return http.StatusOK, `{"status":200,"errcode":200,"candidates":[{"id":"1","accesskey":"k","song":"浮夸"}]}`
		case strings.HasSuffix(target, ".kugou.com/download"):
			return http.StatusOK, krc
		}
		return http.StatusNotFound, ""
	})
	if r := kugouLyric(qqRoundCtx(), "陈奕迅", "浮夸", "U87", 0); r.lrc == "" {
		t.Fatal("用例前提:取得到词")
	}
	first := count()
	kugouLyric(qqRoundCtx(), "陈奕迅", "浮夸", "U87", 283)
	second := count()
	if second == first {
		t.Error("时长从不知道变成知道,应重新问")
	}
	kugouLyric(qqRoundCtx(), "陈奕迅", "浮夸", "U87", 284)
	if count() != second {
		t.Error("同样知道时长、差在抖动以内,应命中缓存")
	}
	// 同一次播放里时长改正了(差出抖动):挑选按时长分档,应按新时长重问。
	kugouLyric(qqRoundCtx(), "陈奕迅", "浮夸", "U87", 150)
	if count() == second {
		t.Error("时长改正成 150 秒,应重新问")
	}
}

// 第 8 条:请求都问成了、没拿到词的结论进 30 分钟的缓存(纯音乐标记一起留着);没问成的不进。
func TestKugouNoneCache(t *testing.T) {
	t.Run("查无此歌", func(t *testing.T) {
		kgResetCaches(t)
		count := kgCountingFake(t, func(r *http.Request, target string) (int, string) {
			switch {
			case strings.HasSuffix(target, "/api/v3/search/song"):
				return http.StatusOK, `{"status":1,"errcode":0,"data":{"info":[]}}`
			case strings.HasSuffix(target, ".kugou.com/search"):
				return http.StatusOK, kgKrcsEmpty
			}
			return http.StatusNotFound, ""
		})
		kugouLyric(qqRoundCtx(), "A", "Song", "Al", 200)
		first := count()
		if first == 0 {
			t.Fatal("第一轮应发请求")
		}
		kugouLyric(qqRoundCtx(), "A", "Song", "Al", 200)
		if count() != first {
			t.Errorf("30 分钟内再问不该发请求,多发了 %d 个", count()-first)
		}
		saved := ttlCacheNow
		ttlCacheNow = func() time.Time { return time.Now().Add(kugouNoneTTL + time.Minute) }
		t.Cleanup(func() { ttlCacheNow = saved })
		kugouLyric(qqRoundCtx(), "A", "Song", "Al", 200)
		if count() == first {
			t.Error("过期后应重新问")
		}
	})
	t.Run("有曲无词,纯音乐标记留着", func(t *testing.T) {
		kgResetCaches(t)
		count := kgCountingFake(t, func(r *http.Request, target string) (int, string) {
			switch {
			case strings.HasSuffix(target, "/api/v3/search/song"):
				return http.StatusOK, fmt.Sprintf(kgSearchPure, "Song")
			case strings.HasSuffix(target, ".kugou.com/search"):
				return http.StatusOK, kgKrcsEmpty
			}
			return http.StatusNotFound, ""
		})
		if r := kugouLyric(qqRoundCtx(), "A", "Song", "Al", 200); !r.noVocals {
			t.Fatal("用例前提:有纯音乐标记")
		}
		first := count()
		if r := kugouLyric(qqRoundCtx(), "A", "Song", "Al", 200); !r.noVocals || count() != first {
			t.Errorf("缓存的结论应带着纯音乐标记、不发请求:noVocals=%v 多发 %d", r.noVocals, count()-first)
		}
	})
	for _, c := range []struct {
		name  string
		route func(r *http.Request, target string) (int, string)
	}{
		{"不带 hash 那次没问成不进", func(r *http.Request, target string) (int, string) {
			switch {
			case strings.HasSuffix(target, "/api/v3/search/song"):
				return http.StatusOK, kgSearchHit
			case strings.HasSuffix(target, ".kugou.com/search"):
				if r.URL.Query().Get("hash") == "" {
					return http.StatusServiceUnavailable, ""
				}
				return http.StatusOK, kgKrcsEmpty
			}
			return http.StatusNotFound, ""
		}},
		{"整行下载没问成不进", func(r *http.Request, target string) (int, string) {
			switch {
			case strings.HasSuffix(target, "/api/v3/search/song"):
				return http.StatusOK, kgSearchHit
			case strings.HasSuffix(target, ".kugou.com/search"):
				return http.StatusOK, `{"status":200,"errcode":200,"candidates":[{"id":"1","accesskey":"k","song":"浮夸"}]}`
			case strings.HasSuffix(target, ".kugou.com/download"):
				if r.URL.Query().Get("fmt") == "krc" {
					return http.StatusOK, `{"status":200,"error_code":0,"content":"` + kgTestKRCContent(t, "[ar:陈奕迅]\n[ti:浮夸]") + `"}`
				}
				return http.StatusServiceUnavailable, ""
			}
			return http.StatusNotFound, ""
		}},
	} {
		t.Run(c.name, func(t *testing.T) {
			kgResetCaches(t)
			count := kgCountingFake(t, c.route)
			kugouLyric(qqRoundCtx(), "陈奕迅", "浮夸", "U87", 283)
			first := count()
			kugouLyric(qqRoundCtx(), "陈奕迅", "浮夸", "U87", 283)
			if count() == first {
				t.Error("有请求没问成,结论不该缓存")
			}
		})
	}
	t.Run("没问成不进", func(t *testing.T) {
		kgResetCaches(t)
		count := kgCountingFake(t, func(r *http.Request, target string) (int, string) {
			switch {
			case strings.HasSuffix(target, "/api/v3/search/song"):
				return http.StatusOK, kgSearchHit
			case strings.HasSuffix(target, ".kugou.com/search"):
				return http.StatusServiceUnavailable, ""
			}
			return http.StatusNotFound, ""
		})
		kugouLyric(qqRoundCtx(), "陈奕迅", "浮夸", "U87", 283)
		first := count()
		kugouLyric(qqRoundCtx(), "陈奕迅", "浮夸", "U87", 283)
		if count() == first {
			t.Error("没问成的不该缓存")
		}
	})
}

// 第 9 条:歌手为空不发请求。
func TestKugouEmptyArtistAsksNothing(t *testing.T) {
	kgResetCaches(t)
	count := kgCountingFake(t, func(r *http.Request, target string) (int, string) { return http.StatusOK, kgSearchHit })
	for _, artist := range []string{"", "  "} {
		if r := kugouLyric(qqRoundCtx(), artist, "浮夸", "U87", 283); r.lrc != "" || count() != 0 {
			t.Errorf("歌手 %q:不该发请求,发了 %d 个", artist, count())
		}
	}
}

// 第 10 条:401 / 403 / 451 和应答体里的拒绝码算没问成、报 kugou_rejected;之后正常答了就清掉。
func TestKugouRejectedReportsFailure(t *testing.T) {
	for _, c := range []struct {
		name  string
		route func(r *http.Request, target string) (int, string)
	}{
		{"查歌词库 403", func(r *http.Request, target string) (int, string) {
			if strings.HasSuffix(target, ".kugou.com/search") {
				return http.StatusForbidden, ""
			}
			return http.StatusOK, kgSearchHit
		}},
		{"查歌词库 451", func(r *http.Request, target string) (int, string) {
			if strings.HasSuffix(target, ".kugou.com/search") {
				return http.StatusUnavailableForLegalReasons, ""
			}
			return http.StatusOK, kgSearchHit
		}},
		{"查歌词库 status 不是 200", func(r *http.Request, target string) (int, string) {
			if strings.HasSuffix(target, ".kugou.com/search") {
				return http.StatusOK, `{"status":0,"errcode":200,"candidates":[]}`
			}
			return http.StatusOK, kgSearchHit
		}},
		{"查歌词库的拒绝码", func(r *http.Request, target string) (int, string) {
			if strings.HasSuffix(target, ".kugou.com/search") {
				return http.StatusOK, `{"status":200,"errcode":403,"candidates":[]}`
			}
			return http.StatusOK, kgSearchHit
		}},
		{"下载的拒绝码", func(r *http.Request, target string) (int, string) {
			switch {
			case strings.HasSuffix(target, ".kugou.com/search"):
				return http.StatusOK, `{"status":200,"errcode":200,"candidates":[{"id":"1","accesskey":"k","song":"浮夸"}]}`
			case strings.HasSuffix(target, ".kugou.com/download"):
				return http.StatusOK, `{"status":0,"error_code":20010,"content":""}`
			}
			return http.StatusOK, kgSearchHit
		}},
		{"搜索 401", func(r *http.Request, target string) (int, string) {
			return http.StatusUnauthorized, ""
		}},
	} {
		t.Run(c.name, func(t *testing.T) {
			kgResetCaches(t)
			kgCountingFake(t, c.route)
			if r := kugouLyric(qqRoundCtx(), "陈奕迅", "浮夸", "U87", 283); r.lrc != "" || r.noVocals {
				t.Fatalf("被拒时不该有结论:%+v", r)
			}
			key := kugouCacheKey("陈奕迅", "浮夸", "U87", 283)
			_, inNone := kugouNoneCache.get(key)
			if _, in := kugouCache.get(key); in || inNone {
				t.Error("被拒算没问成,结论不该缓存")
			}
			if got := (kugouProvider{}).DiagnosedFailure(); got != lyricFailureReasonKugouRejected {
				t.Errorf("失败原因 %q,期望 %s", got, lyricFailureReasonKugouRejected)
			}
		})
	}
	kgResetCaches(t)
	kugouSetLastFailure(lyricFailureReasonKugouRejected)
	kgCountingFake(t, func(r *http.Request, target string) (int, string) {
		if strings.HasSuffix(target, ".kugou.com/search") {
			return http.StatusOK, kgKrcsEmpty
		}
		return http.StatusOK, kgSearchHit
	})
	kugouLyric(qqRoundCtx(), "陈奕迅", "浮夸", "U87", 283)
	if got := (kugouProvider{}).DiagnosedFailure(); got != "" {
		t.Errorf("正常答了应清掉失败原因,还是 %q", got)
	}

	// 不看拒绝码的那几次请求(专辑封面)正常答了同样清掉。
	kgResetCaches(t)
	kugouSetLastFailure(lyricFailureReasonKugouRejected)
	kgCountingFake(t, func(r *http.Request, target string) (int, string) {
		return http.StatusOK, `{"data":{"imgurl":"http://imge.kugou.com/stdmusic/{size}/a.jpg"}}`
	})
	if u := kugouAlbumCoverURL(qqRoundCtx(), "1"); u == "" {
		t.Fatal("用例前提:拿到了封面")
	}
	if got := (kugouProvider{}).DiagnosedFailure(); got != "" {
		t.Errorf("封面接口正常答了也该清掉失败原因,还是 %q", got)
	}
}

// 第 11 条:存量酷狗逐字里的 `[language:]` 行摘掉;轨里有内容、条目没有译文 / 罗马音时补上,已有的不动。
func TestMigrateKRCLanguageLines(t *testing.T) {
	withTempMigrationState(t)
	withEnrichCache(t, enrichMap{})
	saved := features()
	t.Cleanup(func() { setFeatures(saved) })
	setFeatures(featureFlags{LyricsTranslationLanguage: "zh"})

	var krc strings.Builder
	krc.WriteString("[ar:A]\n[ti:Song]\n")
	var tracks [][]string
	for i := 0; i < 12; i++ {
		start := 10000 + i*5000
		krc.WriteString(fmt.Sprintf("[%d,4000]<0,1000,0>Line <1000,1000,0>number <2000,1000,0>%d\n", start, i))
		tracks = append(tracks, []string{fmt.Sprintf("第%d行", i)})
	}
	body := strings.TrimSuffix(krc.String(), "\n")
	yrc, lrc := krcToYRC(body), krcToLRC(body)
	langLine := func(content string) string {
		return "[language:" + base64.StdEncoding.EncodeToString([]byte(content)) + "]"
	}
	trackJSON := func() string {
		var parts []string
		for _, l := range tracks {
			parts = append(parts, fmt.Sprintf("[%q]", l[0]))
		}
		return `{"content":[{"type":1,"language":0,"lyricContent":[` + strings.Join(parts, ",") + `]}],"version":1}`
	}
	withEmpty := strings.Replace(yrc, "[ti:Song]\n", "[ti:Song]\n"+langLine(`{"content":[],"version":1}`)+"\n", 1)
	withTr := strings.Replace(yrc, "[ti:Song]\n", "[ti:Song]\n"+langLine(trackJSON())+"\n", 1)
	if withEmpty == yrc || withTr == yrc {
		t.Fatal("用例前提:插进了 language 行")
	}
	entries := enrichMapOf(map[string]enrichEntry{
		"a|空轨|b":    {LyricsSource: lyricSourceKugou, Lyrics: bt(lrc), LyricsYRC: bt(withEmpty)},
		"a|补译文|b":   {LyricsSource: lyricSourceKugou, Lyrics: bt(lrc), LyricsYRC: bt(withTr)},
		"a|已有译文|b":  {LyricsSource: lyricSourceKugou, Lyrics: bt(lrc), LyricsYRC: bt(withTr), LyricsTr: bt("[00:10.00]原有"), LyricsTrLang: "zh"},
		"a|锁定|b":    {LyricsSource: lyricSourceKugou, Lyrics: bt(lrc), LyricsYRC: bt(withTr), ManualLyrics: true},
		"a|别的源|b":   {LyricsSource: lyricSourceLRCLIB, Lyrics: bt(lrc), LyricsYRC: bt(withTr)},
		"a|没有这一行|b": {LyricsSource: lyricSourceKugou, Lyrics: bt(lrc), LyricsYRC: bt(yrc)},
	})
	enrichMu.Lock()
	for k, e := range entries.all() {
		enrichCache.set(k, e)
	}
	enrichMu.Unlock()

	migrateKRCLanguageLines()

	enrichMu.Lock()
	defer enrichMu.Unlock()
	for k, before := range entries.all() {
		e := enrichCache.at(k)
		stripped := !strings.Contains(e.LyricsYRC.String(), "[language:")
		switch k {
		case "a|空轨|b", "a|补译文|b", "a|已有译文|b":
			if !stripped || e.LyricsYRC.String() != yrc {
				t.Errorf("%s:language 行应摘掉、其余逐字不变", k)
			}
		default:
			if !e.LyricsYRC.EqualString(before.LyricsYRC.String()) {
				t.Errorf("%s:不该动", k)
			}
		}
	}
	if tr := enrichCache.at("a|补译文|b").LyricsTr.String(); !strings.Contains(tr, "第3行") || enrichCache.at("a|补译文|b").LyricsTrLang != "zh" {
		t.Errorf("没有译文的应从 language 轨补上中文译文,得到 %q", tr)
	}
	if enrichCache.at("a|空轨|b").LyricsTr.String() != "" {
		t.Error("空轨不该补出译文")
	}
	if enrichCache.at("a|已有译文|b").LyricsTr.String() != "[00:10.00]原有" {
		t.Error("已有译文不该被换掉")
	}
	if !migrationDone(migrationKRCLanguageLines, migrationKRCLanguageLinesVersion) {
		t.Error("跑完应记上水位")
	}
}
