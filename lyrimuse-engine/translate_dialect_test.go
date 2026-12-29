package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"
)

var (
	hokkienTestLines = []string{"阮的心內話", "毋知欲按怎講", "雨落袂停"}
	englishTestLines = []string{"Stay with me tonight", "Hold me close and never let go"}
)

const (
	hokkienTestLRC       = "[00:01.00]阮的心內話\n[00:02.00]毋知欲按怎講\n[00:03.00]雨落袂停\n"
	hokkienMixedLRC      = hokkienTestLRC + "[00:04.00]Stay with me tonight\n[00:05.00]Hold me close and never let go\n"
	cantoneseTestLRC     = "[00:01.00]你喺邊度等緊我\n[00:02.00]風繼續吹不忍遠離\n[00:03.00]佢話唔好再諗\n"
	hokkienEnglishOnlyTr = "[00:04.00]今晚陪着我\n[00:05.00]抱紧我别放手"
	// hokkienLongMixedLRC:五行台语只夹一行英文,英文行占不到 1/3。
	hokkienLongMixedLRC = hokkienTestLRC + "[00:04.00]風吹袂散\n[00:05.00]暗暝遮爾長\n[00:06.00]Stay with me tonight\n"
)

// dialectLLMSeen 是假大模型收到的东西:各次请求的行(按到达顺序接在一起)和最后一次的两条消息。
type dialectLLMSeen struct {
	mu           sync.Mutex
	calls        int
	lines        []string
	system, user string
}

// dialectLLM:假大模型,每行的译文由 translate 给;status 不是 200 时只回这个状态码。
func dialectLLM(t *testing.T, seen *dialectLLMSeen, status int, translate func(string) string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		req := readLLMTestRequest(t, r)
		seen.mu.Lock()
		seen.calls++
		seen.lines = append(seen.lines, req.lines...)
		if len(req.Messages) == 2 {
			seen.system, seen.user = req.Messages[0]["content"], req.Messages[1]["content"]
		}
		seen.mu.Unlock()
		if status != http.StatusOK {
			w.WriteHeader(status)
			return
		}
		out := make([]string, len(req.lines))
		for i, l := range req.lines {
			out[i] = translate(l)
		}
		_, _ = io.WriteString(w, llmChatReply(llmLinesJSON(out), "stop"))
	}
}

func llmTranslates(l string) string { return fakeTranslated("模:", l) }

// llmRestates:汉字行只换成简体、加个句号交回来,别的行照常翻。
func llmRestates(l string) string {
	if hasLatinOnly(l) {
		return fakeTranslated("模:", l)
	}
	return toSimplified(l) + "。"
}

// dialectGoogle:假 Google,每行回「谷:原文」,收到的行记进 sent。
func dialectGoogle(t *testing.T, sent *[]string) {
	useFakeGoogle(t, func(w http.ResponseWriter, r *http.Request) {
		_ = r.ParseForm()
		var out []string
		for _, l := range strings.Split(r.PostForm.Get("q"), "\n") {
			*sent = append(*sent, l)
			out = append(out, fakeTranslated("谷:", l))
		}
		fmt.Fprint(w, googleReply(t, out))
	})
}

// noLLMAccount:大模型没配好。列表里只留 engines。
func noLLMAccount(t *testing.T, engines ...string) {
	t.Helper()
	prevAccount, prevFeatures := userKeyTranslateAccount, features()
	userKeyTranslateAccount = func(string) (userKeyAccount, bool) { return userKeyAccount{}, false }
	setTranslationEngineOrder(engines...)
	t.Cleanup(func() {
		userKeyTranslateAccount = prevAccount
		setFeatures(prevFeatures)
	})
}

func hokkienContext() context.Context {
	return withTranslationSongLanguage(context.Background(), songLanguageHokkien)
}

func translateDialectSong(ctx context.Context, lyrics string) (translationResult, error) {
	return machineTranslateLRCWithBase(ctx, http.DefaultClient, "http://127.0.0.1:1", lyrics, "zh-CN", "", "")
}

// 按方言送翻只在目标是中文、而且不是这门方言自己时成立。
func TestTranslationDialect(t *testing.T) {
	for _, c := range []struct{ songLang, target, want string }{
		{songLanguageHokkien, "zh-CN", songLanguageHokkien},
		{songLanguageHokkien, "zh-TW", songLanguageHokkien},
		{songLanguageCantonese, "zh-CN", songLanguageCantonese},
		{songLanguageCantonese, "yue", ""},
		{songLanguageHokkien, "yue", songLanguageHokkien},
		{songLanguageHokkien, "en", ""},
		{songLanguageHokkien, "ja", ""},
		{"zh", "zh-CN", ""},
		{"ja", "zh-CN", ""},
		{"", "zh-CN", ""},
	} {
		if got := translationDialect(c.songLang, c.target); got != c.want {
			t.Errorf("translationDialect(%q, %q) = %q, want %q", c.songLang, c.target, got, c.want)
		}
	}
}

// 有一级接得住才算数:大模型要在列表里开着,而且配好了地址和模型。
func TestActiveTranslationDialectNeedsAReadyEngine(t *testing.T) {
	noLLMAccount(t, translationEngineGoogle, userKeyServiceLLM)
	if got := activeTranslationDialect(songLanguageHokkien, "zh-CN"); got != "" {
		t.Errorf("大模型没配好: got %q", got)
	}
	useFakeLLM(t, "", func(http.ResponseWriter, *http.Request) {})
	if got := activeTranslationDialect(songLanguageHokkien, "zh-CN"); got != songLanguageHokkien {
		t.Errorf("大模型配好了: got %q", got)
	}
	if got := activeTranslationDialect("zh", "zh-CN"); got != "" {
		t.Errorf("普通话歌: got %q", got)
	}
	setTranslationEngine(userKeyServiceLLM, false)
	if got := activeTranslationDialect(songLanguageHokkien, "zh-CN"); got != "" {
		t.Errorf("大模型在列表里关着: got %q", got)
	}
}

// 选行:不按方言时台语歌只送夹着的英文行;按台语时汉字行全送并记成方言行;按粤语时只送带口语字的行。
func TestSelectTranslationWorkDialectLines(t *testing.T) {
	plain := selectTranslationWork(hokkienMixedLRC, "zh-CN", "", "", "")
	if !reflect.DeepEqual(plain.uniqueTexts, englishTestLines) || plain.dialect != "" || plain.attempted != 2 {
		t.Errorf("不按方言: %q dialect=%q attempted=%d", plain.uniqueTexts, plain.dialect, plain.attempted)
	}
	work := selectTranslationWork(hokkienMixedLRC, "zh-CN", "", "", songLanguageHokkien)
	if want := append(append([]string{}, hokkienTestLines...), englishTestLines...); !reflect.DeepEqual(work.uniqueTexts, want) ||
		work.dialect != songLanguageHokkien || work.attempted != 5 {
		t.Fatalf("按台语: %q dialect=%q attempted=%d", work.uniqueTexts, work.dialect, work.attempted)
	}
	for _, l := range hokkienTestLines {
		if !work.isDialectLine(l) || work.sources.of(l) != songLanguageHokkien {
			t.Errorf("%q 该是方言行: source=%q", l, work.sources.of(l))
		}
	}
	for _, l := range englishTestLines {
		if work.isDialectLine(l) {
			t.Errorf("%q 不该是方言行", l)
		}
	}
	dialect, other := work.splitDialect([]int{0, 1, 2, 3, 4})
	if !reflect.DeepEqual(dialect, []int{0, 1, 2}) || !reflect.DeepEqual(other, []int{3, 4}) || work.dialectOccurrences([]int{1, 3}) != 1 {
		t.Errorf("splitDialect = %v %v", dialect, other)
	}
	if !work.engineTakesDialect(userKeyServiceLLM) || work.engineTakesDialect(translationEngineGoogle) ||
		work.engineTakesDialect(translationEngineApple) || work.engineTakesDialect(userKeyServiceMicrosoft) {
		t.Error("台语行只有大模型接")
	}
	yue := selectTranslationWork(cantoneseTestLRC, "zh-CN", "", "", songLanguageCantonese)
	if want := []string{"你喺邊度等緊我", "佢話唔好再諗"}; !reflect.DeepEqual(yue.uniqueTexts, want) {
		t.Errorf("按粤语只送口语行: %q", yue.uniqueTexts)
	}
	if got := selectTranslationWork(cantoneseTestLRC, "zh-CN", "", "", ""); len(got.uniqueTexts) != 0 {
		t.Errorf("不按方言时粤语歌一行不送: %q", got.uniqueTexts)
	}
}

// 台语歌配中文目标:汉字行只交给大模型,排在它前面的 Google 只拿到英文行,而且不因为英文行够数就提前收下;
// 提示词写明源语言。没带语种时跟以前一样只翻英文行,不问大模型。
func TestChainHokkienLinesGoOnlyToTheLLM(t *testing.T) {
	var google []string
	var llm dialectLLMSeen
	dialectGoogle(t, &google)
	useFakeLLM(t, "", dialectLLM(t, &llm, http.StatusOK, llmTranslates))
	setTranslationEngineOrder(translationEngineGoogle, userKeyServiceLLM)
	res, err := translateDialectSong(hokkienContext(), hokkienMixedLRC)
	if err != nil || res.engines != "google=2 llm=3" || strings.Count(res.lrc, "\n") != 4 || res.dialectUnanswered {
		t.Fatalf("err=%v engines=%q unanswered=%v\n%s", err, res.engines, res.dialectUnanswered, res.lrc)
	}
	if !reflect.DeepEqual(google, englishTestLines) || !reflect.DeepEqual(llm.lines, hokkienTestLines) {
		t.Errorf("google=%q llm=%q", google, llm.lines)
	}
	if !strings.Contains(res.lrc, "[00:01.00]模:阮的心內話") || !strings.Contains(res.lrc, "[00:04.00]谷:") {
		t.Errorf("译文该按时间戳对上:\n%s", res.lrc)
	}
	if !strings.Contains(llm.system, "Taiwanese Hokkien") || !strings.Contains(llm.system, "not Mandarin") ||
		!strings.Contains(llm.user, "lines of Taiwanese Hokkien") {
		t.Errorf("提示词没写源语言:\n%s\n%s", llm.system, llm.user)
	}

	google, llm.lines, llm.calls = nil, nil, 0
	res, err = translateDialectSong(context.Background(), hokkienMixedLRC)
	if err != nil || res.engines != "google=2" || llm.calls != 0 || !reflect.DeepEqual(google, englishTestLines) {
		t.Errorf("没带语种: err=%v engines=%q llm=%d google=%q", err, res.engines, llm.calls, google)
	}

	// 整首台语:Google 没有可接的行、不起,扣下的方言行原样留给后面的大模型。
	google, llm.lines = nil, nil
	res, err = translateDialectSong(hokkienContext(), hokkienTestLRC)
	if err != nil || res.engines != "llm=3" || res.order != "llm" || len(google) != 0 || !reflect.DeepEqual(llm.lines, hokkienTestLines) {
		t.Errorf("整首台语: err=%v engines=%q order=%q google=%q llm=%q", err, res.engines, res.order, google, llm.lines)
	}
}

// 大模型排在前面时整首(连英文行)先交给它,一次请求。
func TestChainHokkienWholeSongInOneLLMRequest(t *testing.T) {
	var google []string
	var llm dialectLLMSeen
	dialectGoogle(t, &google)
	useFakeLLM(t, "", dialectLLM(t, &llm, http.StatusOK, llmTranslates))
	setTranslationEngineOrder(userKeyServiceLLM, translationEngineGoogle)
	res, err := translateDialectSong(hokkienContext(), hokkienMixedLRC)
	if err != nil || res.engines != "llm=5" || llm.calls != 1 || len(google) != 0 {
		t.Errorf("err=%v engines=%q llm=%d google=%q", err, res.engines, llm.calls, google)
	}
}

// 没有接得住的一级(大模型没配):台语歌的汉字行一行不送,别的级别收不到它们。
func TestChainHokkienWithoutAReadyEngineSendsNoHanLines(t *testing.T) {
	var google []string
	dialectGoogle(t, &google)
	noLLMAccount(t, translationEngineGoogle, userKeyServiceLLM)
	res, err := translateDialectSong(hokkienContext(), hokkienTestLRC)
	if err != nil || !res.nothingToTranslate || len(google) != 0 {
		t.Errorf("整首台语: err=%v nothing=%v google=%q", err, res.nothingToTranslate, google)
	}
	res, err = translateDialectSong(hokkienContext(), hokkienMixedLRC)
	if err != nil || res.engines != "google=2" || !reflect.DeepEqual(google, englishTestLines) || res.dialectUnanswered {
		t.Errorf("夹英文: err=%v engines=%q google=%q", err, res.engines, google)
	}
	if hasTranslatableLines(hokkienTestLRC, "zh-CN", "", "", songLanguageHokkien) {
		t.Error("触发判断也该是没东西可翻")
	}
}

// 换个繁简写法、加个标点交回来的不算译文:整首台语时这一轮没有译文;夹着英文时英文行照收,方言行留空。
func TestChainHokkienRestatedReplyIsNotATranslation(t *testing.T) {
	var llm dialectLLMSeen
	useFakeLLM(t, "", dialectLLM(t, &llm, http.StatusOK, llmRestates))
	setTranslationEngineOrder(userKeyServiceLLM)
	res, err := translateDialectSong(hokkienContext(), hokkienTestLRC)
	if err != nil || res.lrc != "" || res.nothingToTranslate || res.dialectUnanswered {
		t.Errorf("整首台语: err=%v unanswered=%v\n%s", err, res.dialectUnanswered, res.lrc)
	}
	res, err = translateDialectSong(hokkienContext(), hokkienMixedLRC)
	if err != nil || res.engines != "llm=2" || strings.Count(res.lrc, "\n") != 1 || strings.Contains(res.lrc, "阮") || res.dialectUnanswered {
		t.Errorf("夹英文: err=%v engines=%q unanswered=%v\n%s", err, res.engines, res.dialectUnanswered, res.lrc)
	}
	// 没翻出来的方言行不进 1/3 门槛的分母:六行里只翻成一行英文,照收。
	res, err = translateDialectSong(hokkienContext(), hokkienLongMixedLRC)
	if err != nil || res.engines != "llm=1" || !strings.HasPrefix(res.lrc, "[00:06.00]模:") || strings.Contains(res.lrc, "\n") {
		t.Errorf("台语行占多数: err=%v engines=%q\n%s", err, res.engines, res.lrc)
	}
}

// 大模型没回话:英文行交给后面的 Google、够数就收下并记 dialectUnanswered,方言行不送给 Google;整首台语时算服务不可用。
func TestChainHokkienLLMDownLeavesOtherLinesAlone(t *testing.T) {
	setUserKeyStatusPath(filepath.Join(t.TempDir(), "translate-status.json"))
	t.Cleanup(func() { setUserKeyStatusPath("") })
	mixedKept := func(res translationResult, err error, google []string) {
		if err != nil || res.engines != "google=2" || !res.dialectUnanswered || !reflect.DeepEqual(google, englishTestLines) {
			t.Errorf("err=%v engines=%q unanswered=%v google=%q", err, res.engines, res.dialectUnanswered, google)
		}
	}
	for _, c := range []struct {
		name, lyrics string
		order        []string
		check        func(translationResult, error, []string)
	}{
		{"夹英文", hokkienMixedLRC, []string{userKeyServiceLLM, translationEngineGoogle}, mixedKept},
		// 大模型只拿到方言行(英文行 Google 已经翻了):它没回话不算整首服务不可用。
		{"夹英文、大模型在后", hokkienMixedLRC, []string{translationEngineGoogle, userKeyServiceLLM}, mixedKept},
		{"整首台语", hokkienTestLRC, []string{userKeyServiceLLM, translationEngineGoogle}, func(res translationResult, err error, google []string) {
			if !errors.Is(err, errTranslateServiceDown) || res.lrc != "" || len(google) != 0 {
				t.Errorf("err=%v google=%q\n%s", err, google, res.lrc)
			}
		}},
	} {
		t.Run(c.name, func(t *testing.T) {
			var google []string
			var llm dialectLLMSeen
			dialectGoogle(t, &google)
			useFakeLLM(t, "", dialectLLM(t, &llm, http.StatusInternalServerError, nil))
			setTranslationEngineOrder(c.order...)
			res, err := translateDialectSong(hokkienContext(), c.lyrics)
			c.check(res, err, google)
			if llm.calls == 0 {
				t.Error("大模型该被问到")
			}
		})
	}
}

// 粤语歌:只有带口语字的行交给大模型,提示词写粤语。
func TestChainCantoneseSendsColloquialLinesToTheLLM(t *testing.T) {
	var llm dialectLLMSeen
	useFakeLLM(t, "", dialectLLM(t, &llm, http.StatusOK, llmTranslates))
	setTranslationEngineOrder(userKeyServiceLLM)
	ctx := withTranslationSongLanguage(context.Background(), songLanguageCantonese)
	res, err := translateDialectSong(ctx, cantoneseTestLRC)
	if err != nil || res.engines != "llm=2" || !reflect.DeepEqual(llm.lines, []string{"你喺邊度等緊我", "佢話唔好再諗"}) {
		t.Errorf("err=%v engines=%q llm=%q", err, res.engines, llm.lines)
	}
	if !strings.Contains(llm.system, "Cantonese") || strings.Contains(llm.system, "Hokkien") {
		t.Errorf("提示词:\n%s", llm.system)
	}
}

func TestHanRestated(t *testing.T) {
	for _, c := range []struct {
		orig, got string
		want      bool
	}{
		{"阮的心內話", "阮的心内话", true},
		{"阮的心內話", "阮的心内话。", true},
		{"雨落袂停,心袂清", "雨落袂停 心袂清", true},
		{"阮的心內話", "我的心里话", false},
		{"雨落袂停", "雨下个不停", false},
		{"雨落袂停", "雨落袂停啊", false},
	} {
		if got := hanRestated(c.orig, c.got); got != c.want {
			t.Errorf("hanRestated(%q, %q) = %v, want %v", c.orig, c.got, got, c.want)
		}
	}
}

// 提示词:方言歌多一条源语言的规矩,用户消息里也说;不是方言歌、目标就是这门方言时不写。
func TestLLMPromptNamesTheDialect(t *testing.T) {
	plain, plainUser, _ := llmPrompt(hokkienTestLines, "zh-CN", "")
	system, user, err := llmPrompt(hokkienTestLines, "zh-CN", songLanguageHokkien)
	if err != nil || strings.Contains(plain, "Hokkien") || strings.Contains(plainUser, "Hokkien") {
		t.Fatalf("err=%v\n%s", err, plain)
	}
	rule := "- The song is sung in Taiwanese Hokkien (Min Nan, 台語). Its lines in Chinese characters are Taiwanese Hokkien (Min Nan, 台語), " +
		"not Mandarin, so none of them is already in Simplified Chinese (zh-CN): read them as"
	if !strings.Contains(system, rule) || strings.Replace(system, system[strings.Index(system, "- The song"):strings.Index(system, "- Reply with exactly")], "", 1) != plain {
		t.Errorf("系统提示该只多出源语言那一条:\n%s", system)
	}
	if !strings.HasPrefix(user, "Translate these 3 lines of Taiwanese Hokkien (Min Nan, 台語) lyrics into Simplified Chinese (zh-CN):\n") {
		t.Errorf("用户消息: %s", user)
	}
	for _, c := range []struct{ songLang, target, want string }{
		{songLanguageCantonese, "zh-CN", "Cantonese (粵語)"},
		{songLanguageCantonese, "yue", ""},
		{songLanguageHokkien, "en", "Taiwanese Hokkien (Min Nan, 台語)"},
		{"ja", "zh-CN", ""},
		{"", "zh-CN", ""},
	} {
		if got := llmSourceName(c.songLang, c.target); got != c.want {
			t.Errorf("llmSourceName(%q, %q) = %q, want %q", c.songLang, c.target, got, c.want)
		}
	}
}

// 删「用不着送翻」的机翻行时,方言歌的汉字行算会送翻的,不看此刻大模型配没配;没记语种的照旧删。
func TestDropUnneededLinesKeepsDialectLines(t *testing.T) {
	noLLMAccount(t, translationEngineGoogle)
	const key = "Lyrimuse测试|方言|"
	tr := "[00:01.00]我的心里话\n[00:02.00]不知道怎么说\n[00:03.00]雨下个不停\n" + hokkienEnglishOnlyTr
	if got, ok := dropUnneededLines(key, hokkienMixedLRC, tr, "zh-CN", songLanguageHokkien); ok || got != tr {
		t.Errorf("台语歌的汉字行译文不该删: %v %q", ok, got)
	}
	if got, ok := dropUnneededLines(key, hokkienMixedLRC, tr, "zh-CN", ""); !ok || got != hokkienEnglishOnlyTr {
		t.Errorf("没记语种的照旧删: %v %q", ok, got)
	}
}

func dialectEntry(tr string) enrichEntry {
	e := enrichEntry{Lyrics: bt(hokkienMixedLRC), SongLanguage: songLanguageHokkien}
	if tr != "" {
		e.LyricsTr, e.LyricsTrSource, e.LyricsTrLang = bt(tr), lyricsTrSourceMachine, "zh-CN"
	}
	return e
}

func dialectBackfillFeatures(t *testing.T) {
	t.Helper()
	featuresRef().LyricsMachineTranslation = true
	featuresRef().LyricsTranslationLanguage = "zh"
}

// 已有的机翻里一行方言行都没有、现在大模型配好了:要再翻一遍补上,受次数和节流限制;大模型没配、已经有方言行的译文、
// 不是机翻的都不补。
func TestNeedsTranslationBackfillTopsUpDialectLines(t *testing.T) {
	const key = "Lyrimuse测试|方言补翻|"
	noLLMAccount(t, translationEngineGoogle, userKeyServiceLLM)
	dialectBackfillFeatures(t)
	lacking := dialectEntry(hokkienEnglishOnlyTr)
	if needsTranslationBackfill(lacking, key) {
		t.Fatal("大模型没配好时不补")
	}
	useFakeLLM(t, "", func(http.ResponseWriter, *http.Request) {})
	dialectBackfillFeatures(t)
	if !needsTranslationBackfill(lacking, key) {
		t.Fatal("大模型配好了该补翻")
	}
	if needsTranslationBackfill(dialectEntry("[00:01.00]我的心里话\n"+hokkienEnglishOnlyTr), key) {
		t.Error("已经有方言行的译文不补")
	}
	manual := lacking
	manual.LyricsTrSource = ""
	if needsTranslationBackfill(manual, key) {
		t.Error("不是机翻的不补")
	}
	mandarin := lacking
	mandarin.SongLanguage = ""
	if needsTranslationBackfill(mandarin, key) {
		t.Error("没记成方言歌的不补")
	}
	// 粤语歌里一行口语行都没有(全是书面语):没有方言行可补。
	written := enrichEntry{
		Lyrics: bt("[00:01.00]風繼續吹不忍遠離\n[00:04.00]Stay with me tonight\n"), SongLanguage: songLanguageCantonese,
		LyricsTr: bt("[00:04.00]今晚陪着我"), LyricsTrSource: lyricsTrSourceMachine, LyricsTrLang: "zh-CN",
	}
	if needsTranslationBackfill(written, "Lyrimuse测试|书面粤语|") {
		t.Error("没有方言行的不补")
	}
	throttled := lacking
	throttled.TranslationTS, throttled.TranslationLang = time.Now().Unix(), "zh-CN"
	if needsTranslationBackfill(throttled, key) {
		t.Error("节流期内不补")
	}
	spent := lacking
	spent.TranslationRetryCount, spent.TranslationLang, spent.TranslationTS = translationBackfillMaxAttempts, "zh-CN", time.Now().Unix()-int64(translationBackfillInterval/time.Second)-1
	if needsTranslationBackfill(spent, key) {
		t.Error("次数用完不补")
	}
	shelved := lacking
	shelved.LyricsTrShelf = map[string]shelvedTranslation{"zh-CN": {}}
	shelved.TranslationTS, shelved.TranslationLang = time.Now().Unix(), "zh-CN"
	if needsTranslationBackfill(shelved, key) {
		t.Error("补翻不走架子那条不限次数的路")
	}
}

// 回填整条路径:没有译文的台语歌翻出整首;已有只含英文行的机翻时补上方言行并清掉节流;大模型照抄时留着节流、记一次尝试;
// 大模型没回话时留着节流、不记尝试,别的行的译文照常在。
func TestBackfillTranslatesAndTopsUpDialectLines(t *testing.T) {
	setUserKeyStatusPath(filepath.Join(t.TempDir(), "translate-status.json"))
	t.Cleanup(func() { setUserKeyStatusPath("") })
	for _, c := range []struct {
		name, existing string
		status         int
		translate      func(string) string
		wantLines      int
		wantHan        bool
		wantRetry      int
		wantThrottled  bool
	}{
		{"没有译文", "", http.StatusOK, llmTranslates, 5, true, 0, false},
		{"补方言行", hokkienEnglishOnlyTr, http.StatusOK, llmTranslates, 5, true, 0, false},
		{"照抄", hokkienEnglishOnlyTr, http.StatusOK, llmRestates, 2, false, 1, true},
		{"没回话", hokkienEnglishOnlyTr, http.StatusInternalServerError, nil, 2, false, 0, true},
	} {
		t.Run(c.name, func(t *testing.T) {
			var google []string
			var llm dialectLLMSeen
			dialectGoogle(t, &google)
			useFakeLLM(t, "", dialectLLM(t, &llm, c.status, c.translate))
			setTranslationEngineOrder(userKeyServiceLLM, translationEngineGoogle)
			dialectBackfillFeatures(t)
			savedCache, savedPath, savedBase, savedDir, savedClient := enrichCache, enrichPath, translateBaseURL, lyricsDir(), translateClient
			t.Cleanup(func() {
				enrichCache, enrichPath, translateBaseURL, translateClient = savedCache, savedPath, savedBase, savedClient
				setLyricsDir(savedDir)
			})
			translateBaseURL, translateClient = "http://127.0.0.1:1", http.DefaultClient
			setLyricsDir("")
			enrichPath = filepath.Join(t.TempDir(), "enrich-cache.json")
			const key = "Lyrimuse测试|方言回填|"
			enrichCache = enrichMapOf(map[string]enrichEntry{key: dialectEntry(c.existing)})
			if !needsTranslationBackfill(enrichCache.at(key), key) {
				t.Fatal("该起这一轮")
			}
			translationInflight = map[string]bool{key: true}

			backfillTranslation(key)

			e := enrichCache.at(key)
			tr := e.LyricsTr.String()
			if strings.Count(tr, "\n")+1 != c.wantLines || strings.Contains(tr, "[00:01.00]") != c.wantHan || e.LyricsTrSource != lyricsTrSourceMachine ||
				e.TranslationRetryCount != c.wantRetry || (e.TranslationTS != 0) != c.wantThrottled {
				t.Errorf("retry=%d ts=%d source=%q\n%s", e.TranslationRetryCount, e.TranslationTS, e.LyricsTrSource, tr)
			}
			if needsTranslationBackfill(e, key) {
				t.Error("这一轮之后不该立刻再起")
			}
			for _, l := range google {
				if !hasLatinOnly(l) {
					t.Errorf("Google 不该收到方言行: %q", l)
				}
			}
		})
	}
}

// 整首台语、还没有译文:触发判断跟着大模型配没配走(同一首歌前后两次问,结论不能被记住的那份挡住)。
func TestNeedsTranslationBackfillForHokkienSongFollowsTheLLM(t *testing.T) {
	const key = "Lyrimuse测试|整首台语|"
	e := enrichEntry{Lyrics: bt(hokkienTestLRC), SongLanguage: songLanguageHokkien}
	noLLMAccount(t, translationEngineGoogle, userKeyServiceLLM)
	dialectBackfillFeatures(t)
	if needsTranslationBackfill(e, key) {
		t.Fatal("大模型没配好:没东西可翻")
	}
	useFakeLLM(t, "", func(http.ResponseWriter, *http.Request) {})
	dialectBackfillFeatures(t)
	if !needsTranslationBackfill(e, key) {
		t.Fatal("大模型配好了:该翻")
	}
	mandarin := e
	mandarin.SongLanguage = ""
	if needsTranslationBackfill(mandarin, "Lyrimuse测试|没记语种|") {
		t.Error("没记成方言歌的照旧不翻")
	}
}

// 存量迁移带着条目的语种跑:台语歌机翻里的汉字行不删。
func TestMigrateUnneededMachineLinesKeepsDialectSongs(t *testing.T) {
	withTempMigrationState(t)
	withTempDecisionCache(t)
	noLLMAccount(t, translationEngineGoogle)
	tr := "[00:01.00]我的心里话\n[00:02.00]不知道怎么说\n[00:03.00]雨下个不停\n" + hokkienEnglishOnlyTr
	enrichMu.Lock()
	savedCache, savedPath := enrichCache, enrichPath
	enrichPath = ""
	enrichCache = enrichMapOf(map[string]enrichEntry{
		"a|hokkien|": {Lyrics: bt(hokkienMixedLRC), LyricsTr: bt(tr), LyricsTrSource: lyricsTrSourceMachine, LyricsTrLang: "zh-CN", SongLanguage: songLanguageHokkien},
		"b|plain|":   {Lyrics: bt(hokkienMixedLRC), LyricsTr: bt(tr), LyricsTrSource: lyricsTrSourceMachine, LyricsTrLang: "zh-CN"},
	})
	enrichMu.Unlock()
	t.Cleanup(func() {
		enrichMu.Lock()
		enrichCache, enrichPath = savedCache, savedPath
		enrichMu.Unlock()
	})
	migrateUnneededMachineLines()
	if e := enrichCache.at("a|hokkien|"); !e.LyricsTr.EqualString(tr) {
		t.Errorf("台语歌的译文不该动: %q", e.LyricsTr.String())
	}
	if e := enrichCache.at("b|plain|"); !e.LyricsTr.EqualString(hokkienEnglishOnlyTr) {
		t.Errorf("没记语种的照旧删汉字行: %q", e.LyricsTr.String())
	}
}

// 换正文前先翻新正文:照条目记的语种翻,台语行交给大模型。
func TestPrepareSwapTranslationCarriesSongLanguage(t *testing.T) {
	setupSwapE2E(t, 0)
	var llm dialectLLMSeen
	useFakeLLM(t, "", dialectLLM(t, &llm, http.StatusOK, llmTranslates))
	setTranslationEngineOrder(userKeyServiceLLM)
	dialectBackfillFeatures(t)
	const key = "Someone|Swap Song|Some Album"
	enrichMu.Lock()
	enrichCache = enrichMapOf(map[string]enrichEntry{key: {
		Lyrics: bt("[00:05.00]舊的一逝"), LyricsTr: bt("[00:05.00]旧的一行"), LyricsTrLang: "zh", SongLanguage: songLanguageHokkien,
	}})
	enrichMu.Unlock()
	noteEnrichPlayingKey(key)
	picked := &scoredLyricCandidateResult{}
	picked.Lyrics = hokkienTestLRC
	got := prepareSwapTranslation(context.Background(), key, "Someone", "Swap Song", picked, func(enrichEntry) bool { return true })
	if !strings.Contains(got.lrc, "[00:01.00]模:阮的心內話") || !reflect.DeepEqual(llm.lines, hokkienTestLines) {
		t.Errorf("新正文的台语行没翻: lrc=%q llm=%q", got.lrc, llm.lines)
	}
}
