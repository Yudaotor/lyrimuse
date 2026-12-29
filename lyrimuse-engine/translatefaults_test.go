package main

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// 机翻链在服务故障、开关变化、正文中途换掉、文件夹手改这几类情形下的守卫。

func translateAll(prefix string, lines []string) []string {
	out := make([]string, len(lines))
	for i, l := range lines {
		out[i] = fakeTranslated(prefix, l)
	}
	return out
}

// 日文歌里只有汉字的行送端上翻译时源语言给 ja;汉字行跟假名行差不多多的(中日对照)不给,交给 helper 识别。
func TestKanjiOnlyLinesInJapaneseSongTranslateAsJapanese(t *testing.T) {
	const song = "[00:01.00]君のことが好きだから\n[00:02.00]ずっとそばにいて\n[00:03.00]大丈夫\n" +
		"[00:04.00]手紙を書いたよ\n[00:05.00]さよならは言わない"
	work := selectTranslationWork(song, "en", "", "", "")
	if got := work.sources.of("大丈夫"); got != "ja" {
		t.Fatalf("日文歌里的纯汉字行源语言应为 ja,实际 %q", got)
	}
	var sources []string
	useFakeOnDevice(t, func(_ context.Context, source, _ string, lines []string) ([]string, error) {
		for _, l := range lines {
			if l == "大丈夫" {
				sources = append(sources, source)
			}
		}
		return translateAll("译", lines), nil
	})
	out := make([]string, len(work.uniqueTexts))
	translateOnDeviceByScript(context.Background(), "en", work.uniqueTexts, out, work.sources)
	if len(sources) != 1 || sources[0] != "ja" {
		t.Fatalf("端上翻译收到「大丈夫」的源语言应为 ja: %q", sources)
	}

	const teaching = "[00:01.00]我爱你\n[00:02.00]愛してる\n[00:03.00]谢谢你\n[00:04.00]ありがとう"
	if got := selectTranslationWork(teaching, "en", "", "", "").sources.of("我爱你"); got != "" {
		t.Fatalf("中日对照的歌不该给汉字行定成日文: %q", got)
	}
}

// lyrics/ 里手改 .tr.lrc 后来源不再是机翻;之后再改 .lrc 正文,手写的译文不被当成旧机翻删掉。
func TestImportedTranslationEditIsNoLongerMachine(t *testing.T) {
	const key = "歌手|歌名|专辑"
	dir := withExportFixture(t, enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt("[00:01.00]Hello there\n[00:02.00]My friend\n[00:03.00]Bye"),
		LyricsSource: "netease", LyricsTr: bt("[00:01.00]机翻一\n[00:02.00]机翻二\n[00:03.00]机翻三"), LyricsTrLang: "zh-CN",
		LyricsTrSource: lyricsTrSourceMachine}}))
	exportLyricsFiles()
	edit := func(suffix, from, to string) {
		t.Helper()
		p := filepath.Join(dir, sanitizeLyricsFilename(key)+suffix)
		b, err := os.ReadFile(p)
		if err != nil || !strings.Contains(string(b), from) {
			t.Fatalf("%s: %v %q", suffix, err, b)
		}
		if err := os.WriteFile(p, []byte(strings.Replace(string(b), from, to, 1)), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	edit(".tr.lrc", "[00:02.00]机翻二", "[00:02.50]机翻二")
	importLyricsFrom(dir, false)
	if e := enrichCache.at(key); e.LyricsTrSource != lyricsTrSourceMachine || e.LyricsTrLang != "zh-CN" {
		t.Fatalf("只挪了译文时间戳不算换内容,来源和语言该留着: source=%q lang=%q", e.LyricsTrSource, e.LyricsTrLang)
	}
	exportLyricsFiles()
	edit(".tr.lrc", "机翻一", "我亲手译的第一句")
	importLyricsFrom(dir, false)
	if e := enrichCache.at(key); e.LyricsTrSource != "" || e.LyricsTrLang != "" {
		t.Fatalf("手改过的译文来源和语言应清空: source=%q lang=%q", e.LyricsTrSource, e.LyricsTrLang)
	}
	exportLyricsFiles()
	edit(".lrc", "Bye", "Goodbye")
	importLyricsFrom(dir, false)
	if tr := enrichCache.at(key).LyricsTr.String(); !strings.Contains(tr, "我亲手译的第一句") {
		t.Fatalf("改了正文之后手写译文被删了: %q", tr)
	}
	exportLyricsFiles()
	if _, err := os.Stat(filepath.Join(dir, sanitizeLyricsFilename(key)+".tr.lrc")); err != nil {
		t.Fatalf(".tr.lrc 被删了: %v", err)
	}
}

// 歌词管理保存:正文的字改了、机翻原样交回 → 清掉留给重翻(同文件夹导入);只挪时间戳、译文跟着挪 → 机翻留着。
func TestSaveEditDropsStaleMachineTranslation(t *testing.T) {
	base := func() enrichEntry {
		return enrichEntry{Lyrics: bt("[00:01.00]Hello there\n[00:02.00]My friend"),
			LyricsTr: bt("[00:01.00]机翻一\n[00:02.00]机翻二"), LyricsTrLang: "zh-CN", LyricsTrSource: lyricsTrSourceMachine}
	}
	e := base()
	if err := applySaveEdit(&e, enrichEditRequest{Lyrics: "[00:01.00]Hello there\n[00:02.00]My dear friend", Tr: e.LyricsTr.String()}); err != nil {
		t.Fatal(err)
	}
	if !e.LyricsTr.IsZero() || e.LyricsTrSource != "" || e.LyricsTrLang != "" {
		t.Fatalf("改了正文的字,旧机翻该清掉: tr=%q source=%q lang=%q", e.LyricsTr, e.LyricsTrSource, e.LyricsTrLang)
	}

	e = base()
	if err := applySaveEdit(&e, enrichEditRequest{Lyrics: "[00:01.00]Hello there\n[00:02.80]My friend",
		Tr: "[00:01.00]机翻一\n[00:02.80]机翻二"}); err != nil {
		t.Fatal(err)
	}
	if !e.LyricsTr.EqualString("[00:01.00]机翻一\n[00:02.80]机翻二") || e.LyricsTrSource != lyricsTrSourceMachine || e.LyricsTrLang != "zh-CN" {
		t.Fatalf("只挪了时间戳,机翻和它的来源、语言都该留着: %+v", e)
	}

	e = base()
	lang := "zh-CN"
	if err := applySaveEdit(&e, enrichEditRequest{Lyrics: e.Lyrics.String(), Tr: "[00:01.00]我改的\n[00:02.00]机翻二", TrLang: &lang}); err != nil {
		t.Fatal(err)
	}
	if e.LyricsTrSource != "" || e.LyricsTrLang != "zh-CN" {
		t.Fatalf("手改译文:来源清空、语言按交回来的记: source=%q lang=%q", e.LyricsTrSource, e.LyricsTrLang)
	}

	e = base()
	e.LyricsTrSource = ""
	if err := applySaveEdit(&e, enrichEditRequest{Lyrics: "[00:01.00]Hello there\n[00:02.00]My dear friend", Tr: e.LyricsTr.String()}); err != nil {
		t.Fatal(err)
	}
	if e.LyricsTr.IsZero() {
		t.Fatal("用户自己的译文不该因为改了正文被清掉")
	}
}

// 正在播的那首翻到一半正文被换掉:旧那一路回来丢掉结果之后,当场按新正文再翻一次。
func TestTranslationRestartsWhenLyricsSwappedMidway(t *testing.T) {
	setupTranslateStart(t)
	const key = "A|B|C"
	saved := enrichPlayingKey.Load()
	t.Cleanup(func() { enrichPlayingKey.Store(saved) })
	noteEnrichPlayingKey(key)
	gate, in := make(chan struct{}), make(chan struct{}, 4)
	useFakeOnDevice(t, func(_ context.Context, _, _ string, lines []string) ([]string, error) {
		in <- struct{}{}
		<-gate
		return translateAll("译", lines), nil
	})
	enrichMu.Lock()
	enrichCache = enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt("[00:01.00]Old body one\n[00:02.00]Old body two")}})
	startTranslationBackfillLocked(key, enrichCache.at(key))
	enrichMu.Unlock()
	<-in
	enrichMu.Lock()
	e := enrichCache.at(key)
	e.Lyrics = bt("[00:01.00]New body one\n[00:02.00]New body two")
	e.resetTranslationAttempts()
	enrichCache.set(key, e)
	translateAfterLyricsSwapLocked(key)
	enrichMu.Unlock()
	close(gate)
	waitTranslationDone(t, key)
	enrichMu.Lock()
	defer enrichMu.Unlock()
	if tr := enrichCache.at(key).LyricsTr.String(); !strings.Contains(tr, fakeTranslated("译", "New body one")) {
		t.Fatalf("新正文这一次播放没翻: %q", tr)
	}
}

// 中英 / 日英混排:端上只翻成了假名那几行,Google 不可用 → 剩下的交给 MyMemory,不把残缺译文当翻好了存下。
func TestPartialTranslationNotKeptWhenGoogleDown(t *testing.T) {
	const song = "[00:01.00]君のことが好き\n[00:02.00]I love you so much\n[00:03.00]ずっとそばにいて\n" +
		"[00:04.00]Never let me go\n[00:05.00]Dancing in the dark\n"
	const key = "A|B|C"
	onDevice := func(_ context.Context, _, _ string, lines []string) ([]string, error) {
		if !hasKana(lines[0]) {
			return nil, errOnDevicePackMissing
		}
		return translateAll("译", lines), nil
	}
	run := func(t *testing.T) enrichEntry {
		t.Helper()
		enrichMu.Lock()
		enrichCache = enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt(song)}})
		startTranslationBackfillLocked(key, enrichCache.at(key))
		enrichMu.Unlock()
		waitTranslationDone(t, key)
		enrichMu.Lock()
		defer enrichMu.Unlock()
		return enrichCache.at(key)
	}

	t.Run("Google 503,MyMemory 补齐", func(t *testing.T) {
		calls := setupTranslateStart(t)
		useFakeOnDevice(t, onDevice)
		useFakeGoogle(t, func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusServiceUnavailable) })
		e := run(t)
		if n := len(parseLRCLines(e.LyricsTr.String())); n != 5 || *calls == 0 {
			t.Fatalf("Google 挂了,英文行该交给 MyMemory 补齐: %d 行, MyMemory %d 次, %q", n, *calls, e.LyricsTr)
		}
	})
	t.Run("Google 冷却中,MyMemory 补齐", func(t *testing.T) {
		calls := setupTranslateStart(t)
		useFakeOnDevice(t, onDevice)
		useFakeGoogle(t, func(w http.ResponseWriter, r *http.Request) { t.Error("冷却中不该请求 Google") })
		tripGoogleTranslateCooldown(time.Now())
		e := run(t)
		if n := len(parseLRCLines(e.LyricsTr.String())); n != 5 || *calls == 0 {
			t.Fatalf("Google 冷却中,英文行该交给 MyMemory 补齐: %d 行, MyMemory %d 次", n, *calls)
		}
	})
	t.Run("两家都挂,整首交回", func(t *testing.T) {
		setupTranslateStart(t)
		useFakeOnDevice(t, onDevice)
		down := fakeMyMemory(t, func(w http.ResponseWriter, r *http.Request) { http.Error(w, "<html>busy</html>", 503) })
		translateBaseURL, translateClient = down.URL, down.Client()
		useFakeGoogle(t, func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusServiceUnavailable) })
		e := run(t)
		if !e.LyricsTr.IsZero() || e.TranslationRetryCount != 0 || e.TranslationTS == 0 {
			t.Fatalf("两家都不可用:不存残缺译文、只节流不记尝试: tr=%q retry=%d ts=%d", e.LyricsTr, e.TranslationRetryCount, e.TranslationTS)
		}
	})
}

// 服务端 5xx、回的不是 JSON、本地出站闸拦下:只节流,不烧这首歌的重试次数。
func TestTranslationServiceDownDoesNotBurnRetries(t *testing.T) {
	const key = "A|B|C"
	t.Run("5xx", func(t *testing.T) {
		setupTranslateStart(t)
		down := fakeMyMemory(t, func(w http.ResponseWriter, r *http.Request) { http.Error(w, "<html>busy</html>", 503) })
		translateBaseURL, translateClient = down.URL, down.Client()
		useFakeGoogle(t, func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusBadGateway) })
		enrichCache = enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt(translateStartLyrics)}})
		for i := 0; i < translationBackfillMaxAttempts+1; i++ {
			enrichMu.Lock()
			e := enrichCache.at(key)
			e.TranslationTS = 0
			enrichCache.set(key, e)
			started := startTranslationBackfillLocked(key, e)
			enrichMu.Unlock()
			if !started {
				t.Fatalf("第 %d 次播放没起翻译", i+1)
			}
			waitTranslationDone(t, key)
			googleTranslateMu.Lock()
			googleTranslateCoolUntil = time.Time{}
			googleTranslateMu.Unlock()
		}
		if e := enrichCache.at(key); e.TranslationRetryCount != 0 || e.TranslationTS == 0 {
			t.Fatalf("服务故障不记尝试: retry=%d ts=%d", e.TranslationRetryCount, e.TranslationTS)
		}
	})
	t.Run("出站闸拦下", func(t *testing.T) {
		setupTranslateStart(t)
		saved := sharedHostGuard()
		setSharedHostGuard(newHostGuard(time.Now))
		t.Cleanup(func() { setSharedHostGuard(saved) })
		translateBaseURL = ""
		var sent int32
		translateClient = &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
			atomic.AddInt32(&sent, 1)
			return nil, errors.New("should not go out")
		})}
		u, _ := url.Parse(myMemoryEndpoint(""))
		for i := 0; i < 12; i++ {
			sharedHostGuard().noteEndpointFailure(guardEndpointKey(u))
		}
		enrichMu.Lock()
		enrichCache = enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt(translateStartLyrics)}})
		startTranslationBackfillLocked(key, enrichCache.at(key))
		enrichMu.Unlock()
		waitTranslationDone(t, key)
		if e := enrichCache.at(key); e.TranslationRetryCount != 0 || e.TranslationTS == 0 || sent != 0 {
			t.Fatalf("出站闸拦下不记尝试: retry=%d ts=%d sent=%d", e.TranslationRetryCount, e.TranslationTS, sent)
		}
	})
}

// 翻到一半关掉机翻:后面的网络翻译不发,翻出来的也不挂。
func TestMachineTranslationOffMidwayStopsNetwork(t *testing.T) {
	calls := setupTranslateStart(t)
	var googleCalls int32
	useFakeGoogle(t, func(w http.ResponseWriter, r *http.Request) { atomic.AddInt32(&googleCalls, 1) })
	useFakeOnDevice(t, func(context.Context, string, string, []string) ([]string, error) {
		featuresRef().LyricsMachineTranslation = false
		return nil, errOnDeviceUnavailable
	})
	const key = "A|B|C"
	enrichMu.Lock()
	enrichCache = enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt(translateStartLyrics)}})
	startTranslationBackfillLocked(key, enrichCache.at(key))
	enrichMu.Unlock()
	waitTranslationDone(t, key)
	if *calls != 0 || googleCalls != 0 || !enrichCache.at(key).LyricsTr.IsZero() || enrichCache.at(key).TranslationRetryCount != 0 {
		t.Fatalf("关掉开关之后还外发 / 挂上了: mymemory=%d google=%d tr=%q retry=%d",
			*calls, googleCalls, enrichCache.at(key).LyricsTr, enrichCache.at(key).TranslationRetryCount)
	}
}

// 预翻期间改了译文语言或关了机翻:换正文那一刻不挂预翻的译文。
func TestSwapTranslationApplyChecksTargetAndSwitch(t *testing.T) {
	saved := features()
	t.Cleanup(func() { setFeatures(saved) })
	s := swapTranslation{lyrics: swapNewBody, lrc: "[00:05.00]谷:Brand new first line", target: "zh-CN"}
	featuresRef().LyricsMachineTranslation = true
	featuresRef().LyricsTranslationLanguage = "ja"
	e := enrichEntry{Lyrics: bt(swapNewBody)}
	s.applyLocked(&e)
	if !e.LyricsTr.IsZero() {
		t.Fatalf("改了译文语言还挂上了旧语言的预翻: %q", e.LyricsTr)
	}
	featuresRef().LyricsTranslationLanguage = "zh"
	featuresRef().LyricsMachineTranslation = false
	s.applyLocked(&e)
	if !e.LyricsTr.IsZero() {
		t.Fatalf("关了机翻还挂上了预翻: %q", e.LyricsTr)
	}
	featuresRef().LyricsMachineTranslation = true
	s.applyLocked(&e)
	if !e.LyricsTr.EqualString(s.lrc) {
		t.Fatalf("语言和开关都对得上时该挂: %q", e.LyricsTr)
	}
}

// 汉字多过假名的日文译文不当成中文:目标日语时算可用,不会每轮重翻。
func TestJapaneseTranslationWithMostlyKanjiIsUsable(t *testing.T) {
	ja := enrichEntry{LyricsTr: bt("[00:01.00]永遠の愛\n[00:02.00]深夜列車"), LyricsTrLang: "ja"}
	if !translationUsable(ja, "ja") {
		t.Fatal("标着 ja 的日文译文,目标日语时该算可用")
	}
	ja.LyricsTrLang = ""
	if translationUsable(ja, "zh-CN") {
		t.Fatal("语言不详的日文译文,目标中文时不该算可用")
	}
	if !translationUsable(ja, "ja") {
		t.Fatal("语言不详的日文译文,目标日语时不该被当成中文判废")
	}
	zh := enrichEntry{LyricsTr: bt("[00:01.00]永远的爱"), LyricsTrLang: "en"}
	if translationUsable(zh, "en") {
		t.Fatal("标着 en、正文是中文的,还是按正文判")
	}

	setupTranslateStart(t)
	featuresRef().LyricsTranslationLanguage = "ja"
	var n int32
	useFakeOnDevice(t, func(_ context.Context, _, _ string, lines []string) ([]string, error) {
		atomic.AddInt32(&n, 1)
		m := map[string]string{"Forever love": "永遠の愛", "Midnight train": "深夜列車"}
		out := make([]string, len(lines))
		for i, l := range lines {
			out[i] = m[l]
		}
		return out, nil
	})
	const key = "A|B|C"
	enrichCache = enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt("[00:01.00]君を愛してる\n[00:02.00]Forever love\n[00:03.00]Midnight train")}})
	for i := 0; i < 3; i++ {
		enrichMu.Lock()
		startTranslationBackfillLocked(key, enrichCache.at(key))
		enrichMu.Unlock()
		waitTranslationDone(t, key)
	}
	if n != 1 {
		t.Fatalf("翻成之后不该再翻: 端上被调了 %d 次", n)
	}
}

// MyMemory 回 HTTP 200、responseStatus 不是 200 时,translatedText 是错误文案,不当译文。
func TestMyMemoryErrorStatusIsNotTranslation(t *testing.T) {
	for _, status := range []string{`"403"`, `403`} {
		srv := fakeMyMemory(t, func(w http.ResponseWriter, r *http.Request) {
			fmt.Fprintf(w, `{"responseData":{"translatedText":"INVALID LANGUAGE PAIR SPECIFIED. EXAMPLE: LANGPAIR=EN|IT"},"responseStatus":%s,"responseDetails":"INVALID LANGUAGE PAIR SPECIFIED."}`, status)
		})
		res, err := machineTranslateLRCWithBase(context.Background(), srv.Client(), srv.URL, "[00:01.00]我爱你", "xx", "", "")
		if err != nil || strings.Contains(res.lrc, "INVALID") {
			t.Fatalf("responseStatus=%s: 错误文案被当成译文: lrc=%q err=%v", status, res.lrc, err)
		}
	}
	if !myMemoryStatusOK(nil) || !myMemoryStatusOK([]byte(`200`)) || !myMemoryStatusOK([]byte(`"200"`)) {
		t.Fatal("responseStatus 缺省或 200 都该算正常")
	}
}

// 单行超过 MyMemory 的长度上限时不送,其余行照翻。
func TestOversizeLineSkippedForMyMemory(t *testing.T) {
	srv := fakeMyMemory(t, func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query().Get("q")
		if len([]rune(q)) > 500 {
			w.WriteHeader(http.StatusForbidden)
			fmt.Fprint(w, `{"responseDetails":"QUERY LENGTH LIMIT EXCEEDED"}`)
			return
		}
		body, _ := jsonEscape(strings.Join(translateAll("译", strings.Split(q, "\n")), "\n"))
		fmt.Fprintf(w, `{"responseData":{"translatedText":%s},"responseStatus":200}`, body)
	})
	long := strings.Repeat("long words here ", 40)
	song := "[00:01.00]Hello my dear\n[00:02.00]Dance with me\n[00:03.00]" + long
	res, err := machineTranslateLRCWithBase(context.Background(), srv.Client(), srv.URL, song, "zh-CN", "", "")
	if err != nil {
		t.Fatalf("超长单行让整首报错: %v", err)
	}
	if !strings.Contains(res.lrc, fakeTranslated("译", "Hello my dear")) || !strings.Contains(res.lrc, fakeTranslated("译", "Dance with me")) ||
		strings.Contains(res.lrc, "long words") {
		t.Fatalf("其余行该照翻、超长那行留空: %q", res.lrc)
	}
}

// 识别语种期间正文被换掉、旧正文识别完一行都不用翻:同样要当场按新正文再翻一次,不等下一次播放。
func TestTranslationRestartsWhenLyricsSwappedDuringNothingToTranslate(t *testing.T) {
	setupTranslateStart(t)
	featuresRef().LyricsTranslationLanguage = "en"
	const key = "A|B|C"
	saved := enrichPlayingKey.Load()
	t.Cleanup(func() { enrichPlayingKey.Store(saved) })
	noteEnrichPlayingKey(key)
	savedDetector := songLanguageDetector
	resetSongLanguageCache()
	t.Cleanup(func() {
		songLanguageDetector = savedDetector
		resetSongLanguageCache()
	})
	gate, in := make(chan struct{}), make(chan struct{}, 4)
	var once atomic.Bool
	songLanguageDetector = func(_ context.Context, texts []string) ([]songLangGuess, error) {
		if once.CompareAndSwap(false, true) {
			in <- struct{}{}
			<-gate
		}
		out := make([]songLangGuess, len(texts))
		for i := range texts {
			out[i] = sure("en")
		}
		return out, nil
	}
	useFakeOnDevice(t, func(_ context.Context, _, _ string, lines []string) ([]string, error) {
		return translateAll("译", lines), nil
	})
	old := verse("I walk along the empty road tonight", "Every single word you said is gone",
		"Waiting for the morning light to come", "Holding on to something that we had")
	enrichMu.Lock()
	enrichCache = enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt(old)}})
	startTranslationBackfillLocked(key, enrichCache.at(key))
	enrichMu.Unlock()
	<-in
	enrichMu.Lock()
	e := enrichCache.at(key)
	e.Lyrics = bt("[00:01.00]君のことが好きだから\n[00:02.00]ずっとそばにいてね")
	e.resetTranslationAttempts()
	enrichCache.set(key, e)
	translateAfterLyricsSwapLocked(key)
	enrichMu.Unlock()
	close(gate)
	waitTranslationDone(t, key)
	enrichMu.Lock()
	defer enrichMu.Unlock()
	if tr := enrichCache.at(key).LyricsTr.String(); !strings.Contains(tr, fakeTranslated("译", "君のことが好きだから")) {
		t.Fatalf("新正文这一次播放没翻: %q", tr)
	}
}
