package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

const confirmLRC = "[00:01.00]第一句\n[00:05.00]第二句\n"

// confirmEntry:低可信、带出处页、署名、取回记录和手改假名的一条 —— 「采纳候选」会清掉的那几样都在。
func confirmEntry() enrichEntry {
	return enrichEntry{TS: 1, Lyrics: bt(confirmLRC), LyricsTr: bt("[00:01.00]one\n"), LyricsSource: "lrclib", LyricsScore: 1,
		LyricsSourceURL: "https://example.com/song", LyricsKana: "k", LyricsKanaUser: "ku", LyricsRomaUser: "ru", LyricsKanaChecked: 3,
		LyricsRefetch: lyricsRefetchRecord{Source: "lrclib", Item: "x1"}, LyricsCredit: lyricsCreditRecord{Page: "https://example.com/credit"},
		LyricsRetryCount: 2, LyricsRescoreCount: 1}
}

// diskConfirmed:盘上主缓存(和给 App 读的索引)里这一条的 lyrics_confirmed_sha,两份要一样。
func diskConfirmed(t *testing.T, key string) string {
	t.Helper()
	read := func(path string) string {
		b, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		var m map[string]map[string]any
		if err := json.Unmarshal(b, &m); err != nil {
			t.Fatal(err)
		}
		s, _ := m[key]["lyrics_confirmed_sha"].(string)
		return s
	}
	main, index := read(enrichPath), read(enrichIndexPath())
	if main != index {
		t.Fatalf("主缓存和索引不一致: %q / %q", main, index)
	}
	return main
}

func confirm(t *testing.T, value bool, lyrics string) enrichEditResult {
	t.Helper()
	return applyEnrichEdit(enrichEditRequest{Op: "confirm_lyrics", Key: editKey, Value: value, LyricsSHA: manualPickFingerprint(lyrics)})
}

// 认可只动这一个字段;撤销之后跟认可之前一模一样。
func TestConfirmLyricsTouchesOnlyItsField(t *testing.T) {
	setUpEnrichUndoTest(t, enrichMapOf(map[string]enrichEntry{editKey: confirmEntry()}), false)
	before, _ := cacheEntry(t, editKey)
	seq := enrichEditSeq
	if res := confirm(t, true, confirmLRC); !res.OK || res.Changed != 1 {
		t.Fatalf("res=%+v", res)
	}
	want := manualPickFingerprint(confirmLRC)
	after, _ := cacheEntry(t, editKey)
	if after.LyricsConfirmedSHA != want || diskConfirmed(t, editKey) != want {
		t.Fatalf("认可没记下: 内存 %q 盘上 %q", after.LyricsConfirmedSHA, diskConfirmed(t, editKey))
	}
	if after.ManualPickSHA != "" || after.ManualLyrics || after.lyricsFromUser() {
		t.Errorf("认可不是手动选定、不锁定: %+v", after)
	}
	stripped := after
	stripped.LyricsConfirmedSHA = ""
	if !reflect.DeepEqual(stripped, before) {
		t.Errorf("别的字段不该动:\n%+v\n%+v", stripped, before)
	}
	if enrichEditSeq != seq {
		t.Error("认可不记改动序号:在飞的后台重选照常写回")
	}
	if res := confirm(t, true, confirmLRC); !res.OK || res.Changed != 0 {
		t.Errorf("再认可一次什么都不改 res=%+v", res)
	}
	if res := confirm(t, false, ""); !res.OK || res.Changed != 1 {
		t.Fatalf("撤销 res=%+v", res)
	}
	undone, _ := cacheEntry(t, editKey)
	if !reflect.DeepEqual(undone, before) || diskConfirmed(t, editKey) != "" {
		t.Errorf("撤销之后该跟认可之前一样: %+v", undone)
	}
}

// 用户看着的那份已经被换掉、没有正文、缓存里没有这首:都不记。
func TestConfirmLyricsRefusesOtherLyrics(t *testing.T) {
	noLyrics := enrichKey("Edit Artist", "No Lyrics", "Edit Album")
	setUpEnrichUndoTest(t, enrichMapOf(map[string]enrichEntry{editKey: confirmEntry(), noLyrics: {TS: 1}}), false)
	if res := confirm(t, true, "[00:01.00]别的词"); res.OK || res.ErrorCode != lyricsConfirmErrChanged {
		t.Errorf("正文对不上该拒绝 res=%+v", res)
	}
	if res := applyEnrichEdit(enrichEditRequest{Op: "confirm_lyrics", Key: noLyrics, Value: true}); res.OK {
		t.Errorf("没有正文不该记 res=%+v", res)
	}
	if res := applyEnrichEdit(enrichEditRequest{Op: "confirm_lyrics", Key: "nobody|x|y", Value: true, LyricsSHA: "abc"}); res.OK {
		t.Errorf("缓存里没有的不该记 res=%+v", res)
	}
	if res := applyEnrichEdit(enrichEditRequest{Op: "confirm_lyrics", Key: "nobody|x|y"}); res.OK {
		t.Errorf("缓存里没有的撤不了 res=%+v", res)
	}
	if e, _ := cacheEntry(t, editKey); e.LyricsConfirmedSHA != "" {
		t.Errorf("拒绝时不该写: %q", e.LyricsConfirmedSHA)
	}
	if _, ok := cacheEntry(t, "nobody|x|y"); ok {
		t.Error("不该凭空建条目")
	}
}

// 正文换了,盘上就不再有认可;只挪时间戳、换译文不算换。重新读盘之后仍在。
func TestConfirmLyricsLapsesWhenLyricsChange(t *testing.T) {
	setUpEnrichUndoTest(t, enrichMapOf(map[string]enrichEntry{editKey: confirmEntry()}), false)
	confirm(t, true, confirmLRC)
	want := manualPickFingerprint(confirmLRC)
	write := func(edit func(*enrichEntry)) {
		t.Helper()
		enrichMu.Lock()
		e := enrichCache.at(editKey)
		edit(&e)
		enrichCache.set(editKey, e)
		enrichDirty = true
		enrichMu.Unlock()
		if err := saveEnrichCacheChecked(); err != nil {
			t.Fatal(err)
		}
	}
	write(func(e *enrichEntry) {
		e.Lyrics, e.LyricsTr = bt("[00:01.50]第一句\n[00:05.50]第二句\n"), bt("[00:01.50]uno\n")
	})
	if got := diskConfirmed(t, editKey); got != want {
		t.Fatalf("只挪时间戳、换译文,认可还在 got %q", got)
	}
	path := enrichPath
	enrichMu.Lock()
	enrichCache = newEnrichMap(0)
	enrichMu.Unlock()
	loadEnrichCache(path)
	if e, _ := cacheEntry(t, editKey); e.LyricsConfirmedSHA != want || e.Unknown != nil {
		t.Fatalf("重启之后认可还在: %q", e.LyricsConfirmedSHA)
	}
	write(func(e *enrichEntry) { e.Lyrics = bt("[00:01.00]换了一份\n") })
	if got := diskConfirmed(t, editKey); got != "" {
		t.Errorf("正文换了,认可该失效 got %q", got)
	}
	// 完整条目(待落盘小文件、单条快照写的那种)同样不带出去。
	e, _ := cacheEntry(t, editKey)
	e.LyricsConfirmedSHA = want
	b, err := json.Marshal(e)
	if err != nil {
		t.Fatal(err)
	}
	var m map[string]any
	if err := json.Unmarshal(b, &m); err != nil {
		t.Fatal(err)
	}
	if _, ok := m["lyrics_confirmed_sha"]; ok {
		t.Error("完整条目编码时对不上的认可也不该写出")
	}
}

// 正文退回在小文件里、一时读不回来:不当成换了词,认可留着。
func TestConfirmLyricsKeptWhenBodyUnreadable(t *testing.T) {
	path := filepath.Join(t.TempDir(), "gone.json")
	e := enrichEntry{Lyrics: bt("[00:01.00]读不回来的那份\n"), LyricsConfirmedSHA: "0123456789ab"}
	locateBody(e.Lyrics, path, bodyFieldLyrics)
	e.Lyrics.b.text.Store(nil)
	if _, err := e.Lyrics.load(); err == nil {
		t.Fatal("前提:这份正文读不回来")
	}
	e.dropStaleLyricsConfirmation()
	if e.LyricsConfirmedSHA == "" {
		t.Error("读不回来时不该丢掉认可")
	}
}

// 认可不记改动序号:认可之后,一轮没改正文的后台解析整条写回,不能把刚点的「歌词正确」抹掉;真换了正文才失效。
func TestConfirmLyricsSurvivesConcurrentResolveRound(t *testing.T) {
	setUpEnrichUndoTest(t, enrichMapOf(map[string]enrichEntry{editKey: confirmEntry()}), false)
	confirm(t, true, confirmLRC)
	want := manualPickFingerprint(confirmLRC)
	// 这一轮在 confirm 之前就捕获了条目(没带认可),正文没改:认可要留着。
	commitEnrichEntrySince(editKey, confirmEntry(), enrichEditNoStamp)
	if e, _ := cacheEntry(t, editKey); e.LyricsConfirmedSHA != want {
		t.Fatalf("没改正文的后台一轮把认可抹掉了: %q", e.LyricsConfirmedSHA)
	}
	if got := diskConfirmed(t, editKey); got != want {
		t.Errorf("盘上认可也该留着: %q", got)
	}
	// 这一轮的正文退回在小文件里、一时读不回来:不当成换了词。
	unreadable := confirmEntry()
	unreadable.Lyrics = bt("[00:01.00]读不回来的那份\n")
	locateBody(unreadable.Lyrics, filepath.Join(t.TempDir(), "gone.json"), bodyFieldLyrics)
	unreadable.Lyrics.b.text.Store(nil)
	commitEnrichEntrySince(editKey, unreadable, enrichEditNoStamp)
	if e, _ := cacheEntry(t, editKey); e.LyricsConfirmedSHA != want {
		t.Errorf("正文读不回来时认可要留着: %q", e.LyricsConfirmedSHA)
	}
	// 这一轮还在跑,用户又撤掉了认可:不能照捕获那一刻的写回来。
	stale := confirmEntry()
	stale.LyricsConfirmedSHA = want
	commitEnrichEntrySince(editKey, confirmEntry(), enrichEditNoStamp)
	confirm(t, false, "")
	commitEnrichEntrySince(editKey, stale, enrichEditNoStamp)
	if e, _ := cacheEntry(t, editKey); e.LyricsConfirmedSHA != "" {
		t.Errorf("撤掉的认可又回来了: %q", e.LyricsConfirmedSHA)
	}
	confirm(t, true, confirmLRC)
	// 这一轮真换了正文:认可随之失效。
	changed := confirmEntry()
	changed.Lyrics = bt("[00:01.00]换了一份\n")
	commitEnrichEntrySince(editKey, changed, enrichEditNoStamp)
	if e, _ := cacheEntry(t, editKey); e.LyricsConfirmedSHA != "" {
		t.Errorf("换了正文认可该失效: %q", e.LyricsConfirmedSHA)
	}
}
