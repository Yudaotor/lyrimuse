package main

import (
	"context"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// LRCLIB 的逐行歌词在后台再搜一次、换上同一份歌词带逐字的那条(lrclibwordlookup.go)。

const wordLookupSearchURL = "https://lrclib.net/api/search"

// wordLookupEnv:缓存里放一条选定了 LRCLIB 逐行的歌,记成正在播的;LRCLIB 的搜索交 items 里的几条(status 不是 200 时只回状态码)。
type wordLookupEnv struct {
	fake   *kgFake
	key    string
	status int
	items  []lrclibSearchItem
	get    string // 精确查询的应答,空 = 查不到
	during func() // 搜索应答之前跑
}

func wordLookupEntry() enrichEntry {
	return enrichEntry{
		Lyrics: bt(wordTwinItem(200, false, 0, wordTwinLines).SyncedLyrics), LyricsSource: "lrclib", LyricsScore: 700,
		LyricsScoringVersion: lyricsScoringVersion, LyricsScoringRevision: lyricsScoringRevision,
		LyricsSourcesSeen: []string{"lrclib"}, LyricsSourcesResponded: []string{"lrclib"},
		DurationSecs: 200, ResolvedDurationSecs: 200, TS: time.Now().Unix(), CoverURL: "https://example.com/c.jpg", CoverSource: "device",
		PeripheralRetryCount: peripheralBackfillMaxAttempts,
	}
}

func setupWordLookup(t *testing.T, mutate func(*enrichEntry)) *wordLookupEnv {
	t.Helper()
	setupRescoreTest(t, []string{"lrclib"}, nil)
	resetSourceCachesForTest(t)
	featuresRef().LyricsMachineTranslation = false
	env := &wordLookupEnv{key: enrichKey("Someone", "River", "Album"), status: http.StatusOK,
		items: []lrclibSearchItem{wordTwinItem(200, false, 0, wordTwinLines), wordTwinItem(200.5, true, 100, wordTwinLines)}}
	env.fake = withKugouFake(t, func(target string) (int, string) {
		if target == "https://lrclib.net/api/get" && env.get != "" {
			return http.StatusOK, env.get
		}
		if target != wordLookupSearchURL {
			return http.StatusNotFound, ""
		}
		if env.during != nil {
			env.during()
		}
		body, _ := json.Marshal(env.items)
		return env.status, string(body)
	})
	sharedHostGuard().rateFor = func(string) hostRate { return hostRate{perSec: 1000, burst: 1000} }
	e := wordLookupEntry()
	if mutate != nil {
		mutate(&e)
	}
	enrichMu.Lock()
	enrichCache = enrichMapOf(map[string]enrichEntry{env.key: e})
	enrichInflight = map[string]bool{}
	lrclibWordLookupTried = map[string]time.Time{}
	enrichMu.Unlock()
	noteEnrichPlayingKey(env.key)
	return env
}

// play:播放这首时的一次分派,等它起的后台任务做完,返回这时的条目。
func (env *wordLookupEnv) play(t *testing.T) enrichEntry {
	t.Helper()
	trackEnrichment("Someone", "River", "Album", "com.example.player", 200, false, false)
	waitFor(t, "后台任务收工", func() bool { return !yieldInflight(env.key) })
	e, _ := cacheEntry(t, env.key)
	return e
}

func (env *wordLookupEnv) searches() int { return env.fake.count(wordLookupSearchURL) }

// 播放到时搜一次,换上带逐字的那条:正文、逐字换掉,译文和罗马音跟着搬到新的时间戳上,分数加上逐字那一项,打分版本不动;之后不再搜。
func TestLRCLIBWordLookupSwapsInWordTimedCopy(t *testing.T) {
	var tr, roma strings.Builder
	for i, l := range strings.Split(strings.TrimSpace(wordLookupEntry().Lyrics.String()), "\n") {
		tr.WriteString(l[:10] + "译" + string(rune('甲'+i)) + "\n")
		roma.WriteString(l[:10] + "roma" + string(rune('a'+i)) + "\n")
	}
	env := setupWordLookup(t, func(e *enrichEntry) {
		e.LyricsTr, e.LyricsTrLang, e.LyricsTrSource = bt(tr.String()), "zh", lyricsTrSourceMachine
		e.LyricsRoma = bt(roma.String())
	})
	e := env.play(t)
	if e.LyricsYRC.IsZero() || !strings.HasPrefix(e.Lyrics.String(), "[00:05.10]walking") {
		t.Fatalf("该换上带逐字的那条: yrc=%.60q lyrics=%.40q", e.LyricsYRC.String(), e.Lyrics.String())
	}
	if !strings.Contains(e.LyricsTr.String(), "[00:05.10]译甲") || e.LyricsTrLang != "zh" || e.LyricsTrSource != lyricsTrSourceMachine {
		t.Errorf("译文该搬到新的时间戳上: %.60q %s %s", e.LyricsTr.String(), e.LyricsTrLang, e.LyricsTrSource)
	}
	if !strings.Contains(e.LyricsRoma.String(), "[00:05.10]romaa") {
		t.Errorf("罗马音该搬到新的时间戳上: %.60q", e.LyricsRoma.String())
	}
	if e.LyricsSource != "lrclib" || e.LyricsScore != 700+wordTimingPoints || e.lyricsScoring() != currentLyricsScoring || e.LyricsRetryCount != 0 {
		t.Errorf("来源、版本、重试次数不该变,分数加逐字那一项: %s %d %v retry=%d", e.LyricsSource, e.LyricsScore, e.lyricsScoring(), e.LyricsRetryCount)
	}
	env.play(t)
	if n := env.searches(); n != 1 {
		t.Errorf("一共该只搜一次,搜了 %d 次", n)
	}
}

// 搜到的带逐字那条不是同一份歌词:不换,记下来,重启(清掉进程内的记录)之后也不再搜。
func TestLRCLIBWordLookupKeepsLyricsWithoutMatch(t *testing.T) {
	other := []string{"xin chao moi nguoi", "hom nay troi dep", "chung ta cung hat", "bai hat mua xuan", "tren con duong nho", "duoi anh mat troi",
		"em oi dung khoc", "anh se tro ve", "ngay mai tuoi sang", "mai mai ben nhau"}
	live := wordTwinItem(200, true, 0, wordTwinLines)
	live.TrackName = "River (Live)"
	for name, items := range map[string][]lrclibSearchItem{
		"带逐字的是现场版": {live},
		"正文是另一份":   {wordTwinItem(200, true, 0, other)},
		"整体晚 3 秒":  {wordTwinItem(200, true, 3000, wordTwinLines)},
		"时长差过 2 秒": {wordTwinItem(203, true, 0, wordTwinLines)},
		"都没有逐字":    {wordTwinItem(200, false, 0, wordTwinLines)},
		"什么都没搜到":   {},
	} {
		t.Run(name, func(t *testing.T) {
			env := setupWordLookup(t, nil)
			env.items = items
			e := env.play(t)
			if !e.LyricsYRC.IsZero() || !e.Lyrics.Equal(wordLookupEntry().Lyrics) || e.LyricsScore != 700 {
				t.Fatalf("不该换: yrc=%.40q score=%d", e.LyricsYRC.String(), e.LyricsScore)
			}
			enrichMu.Lock()
			lrclibWordLookupTried = map[string]time.Time{}
			enrichMu.Unlock()
			env.play(t)
			if n := env.searches(); n != 1 {
				t.Errorf("搜过没有就不再搜,搜了 %d 次", n)
			}
		})
	}
}

// 不该搜的几种:一个请求都不发、歌词不动。
func TestLRCLIBWordLookupSkips(t *testing.T) {
	for name, mutate := range map[string]func(*enrichEntry){
		"用户锁定":      func(e *enrichEntry) { e.ManualLyrics = true },
		"用户采纳的候选":   func(e *enrichEntry) { e.ManualPickSHA = manualPickFingerprint(e.Lyrics.String()) },
		"用户选定了来源":   func(e *enrichEntry) { e.LyricsSourceChoice = "lrclib" },
		"用户改过罗马音":   func(e *enrichEntry) { e.LyricsRomaUser = "abc" },
		"标了纯音乐":     func(e *enrichEntry) { e.Instrumental = true },
		"已经有逐字":     func(e *enrichEntry) { e.LyricsYRC = bt("[5000,4000](5000,4000,0)walking") },
		"不是 LRCLIB": func(e *enrichEntry) { e.LyricsSource = "netease" },
		"别家那一轮有逐字": func(e *enrichEntry) {
			e.settleLRCLIBWordLookup([]scoredLyricCandidateResult{{Source: "lrclib", Score: 700}, {Source: "qq", Score: 650, HasWordTiming: true}})
		},
	} {
		t.Run(name, func(t *testing.T) {
			env := setupWordLookup(t, mutate)
			before, _ := cacheEntry(t, env.key)
			if e := env.play(t); env.searches() != 0 || !e.Lyrics.Equal(before.Lyrics) || !e.LyricsYRC.Equal(before.LyricsYRC) {
				t.Errorf("不该搜也不该换: 搜了 %d 次", env.searches())
			}
		})
	}
	t.Run("关掉自动重选", func(t *testing.T) {
		env := setupWordLookup(t, nil)
		featuresRef().LyricsAutoUpgrade = false
		if env.play(t); env.searches() != 0 {
			t.Error("不该搜")
		}
	})
	t.Run("LRCLIB 关着", func(t *testing.T) {
		env := setupWordLookup(t, nil)
		featuresRef().LyricsSources = map[string]bool{"netease": true}
		if env.play(t); env.searches() != 0 {
			t.Error("不该搜")
		}
	})
	if e := wordLookupEntry(); needsLRCLIBWordLookup(e, 200, true, true) || needsLRCLIBWordLookup(e, 0, false, true) {
		t.Error("校准过的、不知道时长的不搜")
	}
}

// 别家的逐字候选被判不能用(负分)时不算有。
func TestSettleLRCLIBWordLookupIgnoresRejected(t *testing.T) {
	e := wordLookupEntry()
	e.settleLRCLIBWordLookup([]scoredLyricCandidateResult{{Source: "lrclib", Score: 700, HasWordTiming: true}, {Source: "qq", Score: -1, HasWordTiming: true}})
	if e.LyricsWordLookup != "" {
		t.Error("只有被判不能用的逐字,还该搜")
	}
}

// 限流和熔断期间不搜,过去之后照常搜;没问成的不记成搜过,隔一阵再来。
func TestLRCLIBWordLookupRespectsThrottling(t *testing.T) {
	t.Run("后台请求暂停中", func(t *testing.T) {
		env := setupWordLookup(t, nil)
		g := sharedHostGuard()
		g.mu.Lock()
		g.bgPause[lrclibHost] = &lyricSourceBackgroundPause{until: time.Now().Add(time.Minute)}
		g.mu.Unlock()
		if env.play(t); env.searches() != 0 {
			t.Fatal("暂停中不该搜")
		}
		g.mu.Lock()
		delete(g.bgPause, lrclibHost)
		g.mu.Unlock()
		if e := env.play(t); e.LyricsYRC.IsZero() {
			t.Error("暂停过去之后该照常搜到")
		}
	})
	t.Run("熔断冷却中", func(t *testing.T) {
		env := setupWordLookup(t, nil)
		coolingBreakerForSources(t, "lrclib")
		if env.play(t); env.searches() != 0 {
			t.Error("冷却中不该搜")
		}
		setSharedLyricSourceBreaker(newLyricSourceBreaker(time.Now))
		if e := env.play(t); e.LyricsYRC.IsZero() {
			t.Error("冷却过去之后该照常搜到,冷却那一次不算试过")
		}
	})
	t.Run("没问成", func(t *testing.T) {
		env := setupWordLookup(t, nil)
		env.status = http.StatusInternalServerError
		if e := env.play(t); e.LyricsWordLookup != "" || !e.LyricsYRC.IsZero() {
			t.Fatalf("没问成不该记成搜过: %q", e.LyricsWordLookup)
		}
		env.status = http.StatusOK
		asked := env.searches()
		if env.play(t); env.searches() != asked {
			t.Error("刚失败过,不该马上再搜")
		}
		enrichMu.Lock()
		lrclibWordLookupTried[env.key] = time.Now().Add(-lrclibWordLookupRetry)
		enrichMu.Unlock()
		if e := env.play(t); e.LyricsYRC.IsZero() {
			t.Error("隔够时间该再搜一次")
		}
	})
}

// 搜的这段时间里用户改了这首:搜到的不写。
func TestLRCLIBWordLookupDropsResultAfterUserEdit(t *testing.T) {
	for name, edit := range map[string]func(key string, e *enrichEntry){
		"锁定":       func(_ string, e *enrichEntry) { e.ManualLyrics = true },
		"在歌词管理里改过": func(key string, _ *enrichEntry) { markEnrichEditedLocked(false, key) },
		"换了正文":     func(_ string, e *enrichEntry) { e.Lyrics = bt("[00:01.00]别的词") },
	} {
		t.Run(name, func(t *testing.T) {
			env := setupWordLookup(t, nil)
			env.during = func() {
				enrichMu.Lock()
				defer enrichMu.Unlock()
				e := enrichCache.at(env.key)
				edit(env.key, &e)
				enrichCache.set(env.key, e)
			}
			if e := env.play(t); env.searches() != 1 || !e.LyricsYRC.IsZero() || e.LyricsWordLookup != "" {
				t.Errorf("搜了 %d 次,结果不该写进去: yrc=%.40q", env.searches(), e.LyricsYRC.String())
			}
		})
	}
}

// 搜的这段时间里用户校准了这首的时间轴:正文不换,偏移量是对着现在这份调的。
func TestLRCLIBWordLookupDropsResultAfterCalibration(t *testing.T) {
	env := setupWordLookup(t, nil)
	saved := lyricsPinsPath
	lyricsPinsPath = filepath.Join(t.TempDir(), "pins.json")
	t.Cleanup(func() { lyricsPinsPath = saved })
	env.during = func() {
		if err := os.WriteFile(lyricsPinsPath, []byte(`{"version":1,"pins":{"`+env.key+`":1787650854}}`), 0o644); err != nil {
			t.Error(err)
		}
	}
	if e := env.play(t); env.searches() != 1 || !e.LyricsYRC.IsZero() {
		t.Errorf("搜了 %d 次,校准过的不该换: yrc=%.40q", env.searches(), e.LyricsYRC.String())
	}
}

// 这一进程里取到的那份本来就是从搜索里挑的:同样的结果已经找过带逐字的,不再发请求,直接记成搜过。
func TestLRCLIBWordLookupReusesSearchedResult(t *testing.T) {
	env := setupWordLookup(t, nil)
	env.items = []lrclibSearchItem{wordTwinItem(200, false, 0, wordTwinLines)}
	if r := lrclibLyric(context.Background(), "Someone", "River", "Album", 200); !r.searched {
		t.Fatalf("前提:精确查询查不到,从搜索里挑: %+v", r)
	}
	if e := env.play(t); env.searches() != 1 || e.LyricsWordLookup == "" {
		t.Errorf("不该再搜: 一共 %d 次,记的是 %q", env.searches(), e.LyricsWordLookup)
	}
}

// 首次解析一完、放的还是这一首:接着就搜;预取的(没在放)不搜,留到播放时。
func TestLRCLIBWordLookupFollowsFirstResolve(t *testing.T) {
	for _, playing := range []bool{true, false} {
		env := setupWordLookup(t, nil)
		get, _ := json.Marshal(wordTwinItem(200, false, 0, wordTwinLines))
		env.get = string(get)
		enrichMu.Lock()
		enrichCache = newEnrichMap(0)
		enrichInflight = map[string]bool{env.key: true}
		enrichMu.Unlock()
		if !playing {
			enrichPlayingKey.Store(nil)
		}
		resolveEnrichAsync(context.Background(), env.key, "Someone", "River", "Album", "com.example.player", 200, false)
		waitFor(t, "后台任务收工", func() bool { return !yieldInflight(env.key) })
		e, _ := cacheEntry(t, env.key)
		if e.LyricsSource != "lrclib" || e.LyricsYRC.IsZero() == playing || env.searches() != map[bool]int{true: 1}[playing] {
			t.Errorf("在放=%v:来源 %q、有逐字=%v、搜了 %d 次", playing, e.LyricsSource, !e.LyricsYRC.IsZero(), env.searches())
		}
	}
}

// 上次搜索挑的那份已经带逐字(当时没用上、显示的是另一份):不能当成「找过、没有」,照常取来换上。
func TestLRCLIBWordLookupDoesNotGiveUpOnKnownWordTiming(t *testing.T) {
	env := setupWordLookup(t, nil)
	env.items = []lrclibSearchItem{wordTwinItem(200, true, 0, wordTwinLines)}
	if r := lrclibLyric(context.Background(), "Someone", "River", "Album", 200); !r.searched || r.yrc == "" {
		t.Fatalf("前提:从搜索里挑到带逐字的: %+v", r)
	}
	if e := env.play(t); e.LyricsYRC.IsZero() {
		t.Errorf("该换上带逐字的那份,记的是 %q", e.LyricsWordLookup)
	}
}
