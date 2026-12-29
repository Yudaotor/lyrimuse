package main

import (
	"encoding/json"
	"os"
	"strings"
	"sync/atomic"
	"testing"
)

// 机翻按语言保留:换语言收起、切回放回,不删、不重翻(10 章决策 93)。

const shelfZh = "[00:01.00]痛苦的青春\n[00:02.00]我经历过"

func shelfMachineZh() enrichEntry {
	return enrichEntry{Lyrics: bt(translateShareLyrics), LyricsTr: bt(shelfZh), LyricsTrSource: lyricsTrSourceMachine, LyricsTrLang: "zh-CN", TranslationLang: "zh-CN"}
}

func switchTranslationLanguage(lang string) {
	featuresRef().LyricsTranslationLanguage = lang
	reapplyTranslationLanguage()
}

func trFileOf(t *testing.T, dir string) (string, bool) {
	t.Helper()
	var found []string
	for name, body := range dirContents(t, dir) {
		if strings.HasSuffix(name, ".tr.lrc") {
			if _, rest, ok := strings.Cut(body, "\n\n"); ok && strings.HasPrefix(body, "[ar:") {
				body = rest // 导出文件头上的 [ar:] [ti:] [al:] 标签
			}
			found = append(found, body)
		}
	}
	if len(found) > 1 {
		t.Fatalf("一条只该有一份 .tr.lrc: %q", found)
	}
	if len(found) == 0 {
		return "", false
	}
	return found[0], true
}

// 中文 → 日语 → 中文 → 日语:切回去时两门语言的机翻都直接放回,不再发翻译请求;导出文件只有当前语言那份。
func TestShelfRoundTripRestoresWithoutRetranslating(t *testing.T) {
	const key = "A|Song|One"
	calls := setUpTranslateShareTest(t, enrichMapOf(map[string]enrichEntry{key: shelfMachineZh()}))
	dir := t.TempDir()
	setLyricsDir(dir)
	exportLyricsFilesFor(key)
	if tr, ok := trFileOf(t, dir); !ok || tr != shelfZh {
		t.Fatalf("前提:导出的是中文机翻: %q %v", tr, ok)
	}

	switchTranslationLanguage("ja")
	e := enrichCache.at(key)
	if !e.LyricsTr.IsZero() || e.LyricsTrSource != "" || e.LyricsTrLang != "" || e.TranslationLang != "" {
		t.Fatalf("换成日语:中文机翻不该留在 LyricsTr(不显示): %+v", e)
	}
	if s, ok := e.LyricsTrShelf["zh-CN"]; !ok || s.Tr != shelfZh || s.LyricsCRC != shelfLyricsCRC(e.Lyrics) {
		t.Fatalf("中文机翻收进架子: %+v", e.LyricsTrShelf)
	}
	if tr, ok := trFileOf(t, dir); ok {
		t.Fatalf("导出文件只含当前语言:日语还没翻,不该有 .tr.lrc,实际 %q", tr)
	}
	if !needsTranslationBackfill(enrichCache.at(key), key) {
		t.Fatal("日语没有可用译文,该翻")
	}
	backfillTranslation(key)
	ja := enrichCache.at(key)
	if ja.LyricsTr.IsZero() || ja.LyricsTrLang != "ja" || ja.LyricsTrSource != lyricsTrSourceMachine || atomic.LoadInt32(calls) == 0 {
		t.Fatalf("前提:按日语翻了一份: %+v calls=%d", ja, *calls)
	}
	jaText := ja.LyricsTr.String()
	sent := atomic.LoadInt32(calls)

	switchTranslationLanguage("zh")
	e = enrichCache.at(key)
	if !e.LyricsTr.EqualString(shelfZh) || e.LyricsTrSource != lyricsTrSourceMachine || e.LyricsTrLang != "zh-CN" || e.TranslationLang != "zh-CN" {
		t.Fatalf("切回中文:直接放回中文那份: %+v", e)
	}
	if _, ok := e.LyricsTrShelf["zh-CN"]; ok || e.LyricsTrShelf["ja"].Tr != jaText {
		t.Fatalf("放回的那份离开架子,日语那份收上去: %+v", e.LyricsTrShelf)
	}
	if needsTranslationBackfill(e, key) {
		t.Fatal("切回中文后不该再翻")
	}
	if again := shelveStaleTranslations(); len(again) != 0 || !enrichCache.at(key).LyricsTr.EqualString(shelfZh) {
		t.Fatalf("当前语言的机翻不收不放、不算变了: %v", again)
	}
	if tr, ok := trFileOf(t, dir); !ok || tr != shelfZh {
		t.Fatalf("导出文件回到中文那份: %q %v", tr, ok)
	}

	switchTranslationLanguage("ja")
	if e = enrichCache.at(key); !e.LyricsTr.EqualString(jaText) || e.LyricsTrLang != "ja" || e.LyricsTrShelf["zh-CN"].Tr != shelfZh {
		t.Fatalf("再切日语:日语那份放回、中文收起: %+v", e)
	}
	if tr, _ := trFileOf(t, dir); tr != jaText {
		t.Fatalf("导出文件换成日语那份: %q", tr)
	}
	if got := atomic.LoadInt32(calls); got != sent {
		t.Fatalf("来回切换不该再发翻译请求: %d → %d", sent, got)
	}
}

// 机翻开关关着时换语言:别的语言的机翻同样收起、不显示;切回来照样放回(那份本来就翻好了)。
func TestShelfWithMachineTranslationOff(t *testing.T) {
	const key = "A|Song|One"
	calls := setUpTranslateShareTest(t, enrichMapOf(map[string]enrichEntry{key: shelfMachineZh()}))
	featuresRef().LyricsMachineTranslation = false
	dir := t.TempDir()
	setLyricsDir(dir)
	exportLyricsFilesFor(key)

	switchTranslationLanguage("en")
	if e := enrichCache.at(key); !e.LyricsTr.IsZero() || e.LyricsTrShelf["zh-CN"].Tr != shelfZh {
		t.Fatalf("开关关着也不显示别的语言的机翻: %+v", e)
	}
	if tr, ok := trFileOf(t, dir); ok {
		t.Fatalf("导出文件里不该有中文机翻: %q", tr)
	}
	switchTranslationLanguage("zh")
	if e := enrichCache.at(key); !e.LyricsTr.EqualString(shelfZh) || len(e.LyricsTrShelf) != 0 {
		t.Fatalf("切回中文放回: %+v", e)
	}
	if tr, _ := trFileOf(t, dir); tr != shelfZh {
		t.Fatalf("导出文件回来: %q", tr)
	}
	if atomic.LoadInt32(calls) != 0 {
		t.Fatalf("不该发请求: %d", *calls)
	}
}

// 社区译文、借来的译文、手改的译文(语言不详)、语言不详的机翻:换语言时原样不动,不进架子。
func TestShelfLeavesNonMachineTranslationsAlone(t *testing.T) {
	entries := enrichMapOf(map[string]enrichEntry{
		"社区":      {Lyrics: bt(translateShareLyrics), LyricsTr: bt(shelfZh), LyricsTrLang: "zh-CN"},
		"借来":      {Lyrics: bt(translateShareLyrics), LyricsTr: bt(shelfZh), LyricsTrLang: "zh", LyricsTrSource: lyricsTrSourceBorrowedPrefix + "qq"},
		"手改":      {Lyrics: bt(translateShareLyrics), LyricsTr: bt(shelfZh)},
		"语言不详的机翻": {Lyrics: bt(translateShareLyrics), LyricsTr: bt(shelfZh), LyricsTrSource: lyricsTrSourceMachine},
	})
	want := newEnrichMap(0)
	for k, e := range entries.all() {
		want.set(k, e)
	}
	setUpTranslateShareTest(t, entries)
	switchTranslationLanguage("en")
	switchTranslationLanguage("ja")
	for k, w := range want.all() {
		got := enrichCache.at(k)
		if !got.LyricsTr.Equal(w.LyricsTr) || got.LyricsTrLang != w.LyricsTrLang || got.LyricsTrSource != w.LyricsTrSource || got.LyricsTrShelf != nil {
			t.Errorf("%s: 换语言不该动: %+v", k, got)
		}
	}
}

// 社区译文语言对不上、架子上有当前语言的机翻:回填那一路直接放回,不发请求(跟送翻翻成了一样顶掉社区译文,社区译文收进架子)。
func TestBackfillRestoresShelvedInsteadOfTranslating(t *testing.T) {
	const key = "A|Song|One"
	e := enrichEntry{Lyrics: bt(translateShareLyrics), LyricsTr: bt(shelfZh), LyricsTrLang: "zh-CN", TranslationRetryCount: translationBackfillMaxAttempts, TranslationLang: "en"}
	e.setShelf("en", &shelvedTranslation{Tr: "[00:01.00]youth\n[00:02.00]had", LyricsCRC: shelfLyricsCRC(e.Lyrics)})
	calls := setUpTranslateShareTest(t, enrichMapOf(map[string]enrichEntry{key: e}))
	featuresRef().LyricsTranslationLanguage = "en"
	if shelveStaleTranslations(); !enrichCache.at(key).LyricsTr.EqualString(shelfZh) {
		t.Fatal("换语言那一遍不顶社区译文")
	}
	if !needsTranslationBackfill(enrichCache.at(key), key) {
		t.Fatal("架子上有就该回填,不受次数上限挡")
	}
	backfillTranslation(key)
	got := enrichCache.at(key)
	if !got.LyricsTr.EqualString("[00:01.00]youth\n[00:02.00]had") || got.LyricsTrLang != "en" || got.LyricsTrSource != lyricsTrSourceMachine ||
		got.TranslationRetryCount != 0 || len(got.LyricsTrShelf) != 1 {
		t.Fatalf("放回架子上那份: %+v", got)
	}
	if kept := got.LyricsTrShelf["zh-CN"]; kept.Tr != shelfZh || !kept.NotMachine || kept.Source != "" {
		t.Fatalf("被顶掉的社区译文连同来源收进架子: %+v", got.LyricsTrShelf)
	}
	if atomic.LoadInt32(calls) != 0 {
		t.Fatalf("放回就不发请求: %d", *calls)
	}
}

// 正文换过之后,架子上那份对不上,不放回、丢掉;回填照常送翻。
func TestShelfDropsTranslationOfOldLyrics(t *testing.T) {
	const key = "A|Song|One"
	e := enrichEntry{Lyrics: bt(translateShareLyrics)}
	e.setShelf("zh-CN", &shelvedTranslation{Tr: shelfZh, LyricsCRC: shelfLyricsCRC(bt("[00:01.00]old lyrics"))})
	e.setShelf("ja", &shelvedTranslation{Tr: "[00:01.00]古い", LyricsCRC: shelfLyricsCRC(bt("[00:01.00]old lyrics"))})
	calls := setUpTranslateShareTest(t, enrichMapOf(map[string]enrichEntry{key: e}))
	shelveStaleTranslations()
	if got := enrichCache.at(key); !got.LyricsTr.IsZero() || got.LyricsTrShelf != nil {
		t.Fatalf("旧正文的机翻不放回、整份丢掉: %+v", got)
	}

	e.setShelf("ja", nil)
	enrichCache.set(key, e)
	if !needsTranslationBackfill(e, key) {
		t.Fatal("该回填")
	}
	backfillTranslation(key)
	if got := enrichCache.at(key); got.LyricsTr.EqualString(shelfZh) || got.LyricsTr.IsZero() || got.LyricsTrShelf != nil || atomic.LoadInt32(calls) == 0 {
		t.Fatalf("对不上正文的丢掉、照常送翻: %+v calls=%d", got, *calls)
	}
}

// 老缓存迁移:LyricsTr 里别的语言的机翻在启动那一遍按 lyrics_tr_lang 收进架子;架子能原样落盘读回(严格解码认得这个键)。
func TestShelfMigratesOldCacheAndRoundTripsJSON(t *testing.T) {
	const key = "A|Song|One"
	var old enrichEntry
	raw := `{"lyrics":"[00:01.00]The painful youth\n[00:02.00]I have had","lyrics_tr":"[00:01.00]痛苦的青春\n[00:02.00]我经历过","lyrics_tr_source":"machine","lyrics_tr_lang":"zh-CN","translation_retry_count":2,"translation_lang":"zh-CN"}`
	if err := json.Unmarshal([]byte(raw), &old); err != nil {
		t.Fatal(err)
	}
	setUpTranslateShareTest(t, enrichMapOf(map[string]enrichEntry{key: old}))
	featuresRef().LyricsTranslationLanguage = "en"
	if keys := shelveStaleTranslations(); len(keys) != 1 || keys[0] != key {
		t.Fatalf("返回 LyricsTr 变了的 key: %v", keys)
	}
	got := enrichCache.at(key)
	if !got.LyricsTr.IsZero() || got.TranslationRetryCount != 0 || got.LyricsTrShelf["zh-CN"].Tr != shelfZh {
		t.Fatalf("迁移:收进架子、重试计数清零: %+v", got)
	}
	b, err := json.Marshal(got)
	if err != nil {
		t.Fatal(err)
	}
	var back enrichEntry
	if err := json.Unmarshal(b, &back); err != nil || back.Unknown != nil || back.LyricsTrShelf["zh-CN"] != got.LyricsTrShelf["zh-CN"] {
		t.Fatalf("架子落盘读回: %s → %+v err=%v", b, back.LyricsTrShelf, err)
	}
	if again := shelveStaleTranslations(); len(again) != 0 {
		t.Fatalf("第二遍没事可做: %v", again)
	}
	saveEnrichCache()
	data, err := os.ReadFile(enrichPath)
	if err != nil || !strings.Contains(string(data), `"lyrics_tr_shelf"`) {
		t.Fatalf("架子写进主缓存: err=%v", err)
	}
}

// 改架子整份换新 map:按值拷出来的旧条目不跟着变。
func TestSetShelfDoesNotMutateCopies(t *testing.T) {
	var a enrichEntry
	a.setShelf("en", &shelvedTranslation{Tr: "x"})
	b := a
	b.setShelf("ja", &shelvedTranslation{Tr: "y"})
	b.setShelf("en", nil)
	if len(a.LyricsTrShelf) != 1 || a.LyricsTrShelf["en"].Tr != "x" {
		t.Fatalf("拷贝前那份被改了: %+v", a.LyricsTrShelf)
	}
	b.setShelf("ja", nil)
	if b.LyricsTrShelf != nil {
		t.Fatalf("清空后是 nil(omitempty 不落盘): %+v", b.LyricsTrShelf)
	}
}

// 回填那一路起翻之前译文已经能用了(期间采纳了一份当前语言的社区译文):架子上那份不顶掉它。
func TestRestoreShelvedKeepsUsableTranslation(t *testing.T) {
	const key = "A|Song|One"
	e := enrichEntry{Lyrics: bt(translateShareLyrics), LyricsTr: bt(shelfZh), LyricsTrLang: "zh-CN"}
	e.setShelf("zh-CN", &shelvedTranslation{Tr: "[00:01.00]机翻\n[00:02.00]机翻", LyricsCRC: shelfLyricsCRC(e.Lyrics)})
	setUpTranslateShareTest(t, enrichMapOf(map[string]enrichEntry{key: e}))
	backfillTranslation(key)
	got := enrichCache.at(key)
	if !got.LyricsTr.EqualString(shelfZh) || got.LyricsTrSource != "" {
		t.Fatalf("能用的社区译文不该被架子上那份顶掉: %+v", got)
	}
}

// 手改过的译文(来源空、语言已知)换语言后被机翻顶掉:连同来源收进架子,切回那门语言时原样放回,不重翻、不丢。
func TestHandEditedTranslationSurvivesLanguageRoundTrip(t *testing.T) {
	const key = "A|Song|One"
	const handEn = "[00:01.00]my own youth\n[00:02.00]I lived through"
	e := enrichEntry{Lyrics: bt(translateShareLyrics), LyricsTr: bt(handEn), LyricsTrLang: "en"}
	calls := setUpTranslateShareTest(t, enrichMapOf(map[string]enrichEntry{key: e}))
	featuresRef().LyricsTranslationLanguage = "en"
	dir := t.TempDir()
	setLyricsDir(dir)

	switchTranslationLanguage("ja")
	if !enrichCache.at(key).LyricsTr.EqualString(handEn) {
		t.Fatal("换语言那一遍不动手改的译文")
	}
	if !needsTranslationBackfill(enrichCache.at(key), key) {
		t.Fatal("日语没有可用译文,该翻")
	}
	backfillTranslation(key)
	ja := enrichCache.at(key)
	if ja.LyricsTrLang != "ja" || ja.LyricsTrSource != lyricsTrSourceMachine || atomic.LoadInt32(calls) == 0 {
		t.Fatalf("前提:按日语翻了一份: %+v", ja)
	}
	if kept := ja.LyricsTrShelf["en"]; kept.Tr != handEn || !kept.NotMachine || kept.Source != "" {
		t.Fatalf("手改的英文译文收进架子: %+v", ja.LyricsTrShelf)
	}
	sent := atomic.LoadInt32(calls)

	switchTranslationLanguage("en")
	back := enrichCache.at(key)
	if !back.LyricsTr.EqualString(handEn) || back.LyricsTrSource != "" || back.LyricsTrLang != "en" {
		t.Fatalf("切回英语:手改的那份原样放回、来源还是空: %+v", back)
	}
	if back.LyricsTrShelf["ja"].Tr != ja.LyricsTr.String() || back.LyricsTrShelf["ja"].NotMachine {
		t.Fatalf("日语机翻收上去: %+v", back.LyricsTrShelf)
	}
	if needsTranslationBackfill(back, key) || atomic.LoadInt32(calls) != sent {
		t.Fatal("放回之后不再送翻")
	}
	if tr, _ := trFileOf(t, dir); tr != handEn {
		t.Fatalf("导出文件回到手改的那份: %q", tr)
	}
}

// 语言不详的手改译文、标签说英文而正文是中文的译文:不知道该挂在哪门语言下,不收。
func TestKeepNonMachineTranslationSkipsUnknownLanguage(t *testing.T) {
	for name, e := range enrichMapOf(map[string]enrichEntry{
		"语言不详":    {Lyrics: bt(translateShareLyrics), LyricsTr: bt(shelfZh)},
		"标签对不上正文": {Lyrics: bt(translateShareLyrics), LyricsTr: bt(shelfZh), LyricsTrLang: "en"},
		"已经是机翻":   {Lyrics: bt(translateShareLyrics), LyricsTr: bt(shelfZh), LyricsTrLang: "zh-CN", LyricsTrSource: lyricsTrSourceMachine},
	}).all() {
		e.keepNonMachineTranslation("ja")
		if e.LyricsTrShelf != nil {
			t.Errorf("%s: 不该收: %+v", name, e.LyricsTrShelf)
		}
	}
}
