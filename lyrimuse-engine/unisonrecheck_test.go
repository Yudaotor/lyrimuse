package main

import (
	"context"
	"net/http"
	"os"
	"strings"
	"testing"
	"time"
)

const unisonRecheckTestQuery = "artist=Paper+Harbor&duration=200&song=Lantern+Tide"

func unisonRecheckCredit() lyricsCreditRecord {
	return lyricsCreditRecord{By: "unison", Page: "https://unison.betterlyrics.org/song/vid_-00001", Submitter: "Tester One", SubmitterID: "abc123",
		ID: 41, Query: unisonRecheckTestQuery, ETag: `W/"e1"`, CheckedAt: time.Now().Add(-8 * 24 * time.Hour).Unix()}
}

func unisonRecheckEntry(edit func(*enrichEntry)) enrichEntry {
	e := enrichEntry{TS: time.Now().Unix(), Lyrics: bt(unisonTestLRC), LyricsSource: lyricSourceUnison, LyricsCredit: unisonRecheckCredit()}
	if edit != nil {
		edit(&e)
	}
	return e
}

func TestNeedsUnisonRecheck(t *testing.T) {
	enableOnlyLyricSources(t, lyricSourceUnison)
	now := time.Now()
	for name, tc := range map[string]struct {
		edit func(*enrichEntry)
		want bool
	}{
		"过了 7 天":  {nil, true},
		"还没到":     {func(e *enrichEntry) { e.LyricsCredit.CheckedAt = now.Add(-6 * 24 * time.Hour).Unix() }, false},
		"没有 ETag": {func(e *enrichEntry) { e.LyricsCredit.ETag = "" }, false},
		"没有编号":    {func(e *enrichEntry) { e.LyricsCredit.ID = 0 }, false},
		"别家的词":    {func(e *enrichEntry) { e.LyricsCredit = lyricsCreditRecord{} }, false},
		"手改过的":    {func(e *enrichEntry) { e.ManualLyrics, e.ManualPickSHA = true, "" }, false},
		"原样采纳的":   {func(e *enrichEntry) { e.ManualPickSHA = manualPickFingerprint(unisonTestLRC) }, true},
		"只有纯文本是它的": {func(e *enrichEntry) {
			c := e.LyricsCredit
			e.LyricsCredit = lyricsCreditRecord{}
			e.setPlainLyrics(bt("a"), "unison", c)
		}, true},
		"有出处、正文已经没了": {func(e *enrichEntry) { e.Lyrics = bodyText{} }, false},
	} {
		if got := needsUnisonRecheck(unisonRecheckEntry(tc.edit), now); got != tc.want {
			t.Errorf("%s: %v", name, got)
		}
	}
	enableOnlyLyricSources(t)
	if needsUnisonRecheck(unisonRecheckEntry(nil), now) {
		t.Error("来源关着就不问")
	}
}

func TestUnisonRecheckOncePerLaunch(t *testing.T) {
	key := "unison-recheck-once-test"
	t.Cleanup(func() { delete(unisonRecheckTried, key) })
	if !unisonRecheckOnce(key) || unisonRecheckOnce(key) {
		t.Error("一次启动每首只核对一次")
	}
}

type unisonRecheckRun struct {
	key, mate string
	reqs      []*http.Request
}

// runUnisonRecheck 放两条用着同一份的条目(在放的这首、同一首的另一种写法)核对一次。
func runUnisonRecheck(t *testing.T, edit func(*enrichEntry), handle func(r *http.Request) betterLyricsFakeAnswer) unisonRecheckRun {
	t.Helper()
	return runUnisonRecheckWith(t, edit, false, nil, handle)
}

// runUnisonRecheckWith:sources 是核对期间开着的源,重新找歌词时会再问它们。
func runUnisonRecheckWith(t *testing.T, edit func(*enrichEntry), mayReplace bool, sources []string, handle func(r *http.Request) betterLyricsFakeAnswer) unisonRecheckRun {
	t.Helper()
	builtinSourcesOff(t)
	setupTranslateStart(t)
	isolateEnrichCache(t)
	f := withUnisonFake(t, handle)
	run := unisonRecheckRun{key: enrichKey(unisonTestArtist, unisonTestTitle, unisonTestAlbum), mate: enrichKey(unisonTestArtist, unisonTestTitle, "Other Album")}
	enrichMu.Lock()
	enrichCache.set(run.key, unisonRecheckEntry(edit))
	enrichCache.set(run.mate, unisonRecheckEntry(nil))
	enrichInflight[run.key] = true
	enrichMu.Unlock()
	enableOnlyLyricSources(t, sources...)
	recheckUnisonLyrics(withOnDemandLyricRound(context.Background()), run.key, unisonTestArtist, unisonTestTitle, unisonTestAlbum, 200, mayReplace)
	run.reqs = f.requests()
	enrichMu.Lock()
	if enrichInflight[run.key] {
		t.Error("做完要清掉在途标记")
	}
	enrichMu.Unlock()
	return run
}

func enrichEntryNow(key string) enrichEntry {
	enrichMu.Lock()
	defer enrichMu.Unlock()
	return enrichCache.at(key)
}

func TestUnisonRecheckUnchanged(t *testing.T) {
	run := runUnisonRecheck(t, nil, func(*http.Request) betterLyricsFakeAnswer { return betterLyricsFakeAnswer{status: 304} })
	if len(run.reqs) != 1 || run.reqs[0].Header.Get("If-None-Match") != `W/"e1"` || run.reqs[0].URL.RawQuery != unisonRecheckTestQuery {
		t.Fatalf("请求 %v", run.reqs)
	}
	for _, k := range []string{run.key, run.mate} {
		e := enrichEntryNow(k)
		if e.Lyrics.IsZero() || e.LyricsCredit.ETag != `W/"e1"` || time.Now().Unix()-e.LyricsCredit.CheckedAt > 60 {
			t.Errorf("%s: 只更新核对时刻 %+v", k, e.LyricsCredit)
		}
	}
}

func TestUnisonRecheckChanged(t *testing.T) {
	run := runUnisonRecheck(t, nil, func(*http.Request) betterLyricsFakeAnswer {
		a := unisonOK(t, func(d *unisonData) { d.Submitter.DisplayName = "Renamed" })
		a.header["ETag"] = `W/"e2"`
		return a
	})
	e := enrichEntryNow(run.key)
	// 这一轮不许换正文:提交者照样更新,ETag 留旧的。
	if len(run.reqs) != 1 || e.LyricsCredit.ETag != `W/"e1"` || e.LyricsCredit.Submitter != "Renamed" || !e.Lyrics.EqualString(unisonTestLRC) {
		t.Errorf("%d 次 %+v", len(run.reqs), e.LyricsCredit)
	}
}

// 对方改过正文:自动选的重评一轮(会再问一次),锁定的、用户采纳的只更新出处。
func TestUnisonRecheckChangedRescores(t *testing.T) {
	changed := func(*http.Request) betterLyricsFakeAnswer {
		a := unisonOK(t, nil)
		a.header["ETag"] = `W/"e2"`
		return a
	}
	picked := func(e *enrichEntry) { e.ManualPickSHA = manualPickFingerprint(unisonTestLRC) }
	for name, tc := range map[string]struct {
		edit       func(*enrichEntry)
		mayReplace bool
		rescored   bool
		etag       string
	}{
		"自动选的":     {nil, true, true, `W/"e2"`},
		"锁定的":      {nil, false, false, `W/"e1"`},
		"用户采纳的":    {picked, true, false, `W/"e2"`},
		"用户采纳又锁定的": {picked, false, false, `W/"e2"`},
	} {
		run := runUnisonRecheckWith(t, tc.edit, tc.mayReplace, []string{lyricSourceUnison}, changed)
		if got := len(run.reqs) > 1; got != tc.rescored {
			t.Errorf("%s: 问了 %d 次", name, len(run.reqs))
		}
		// 锁定的正文没换:留着旧 ETag,解锁后还看得出改过;核对时刻照记,不会每次启动都问。
		if e := enrichEntryNow(run.key); e.LyricsCredit.ETag != tc.etag || time.Now().Unix()-e.LyricsCredit.CheckedAt > 60 {
			t.Errorf("%s: 出处记得不对 %+v", name, e.LyricsCredit)
		}
		// 另一种写法手上还是旧正文:留着旧 ETag,播到它时自己核对。
		if e := enrichEntryNow(run.mate); e.LyricsCredit != unisonRecheckEntry(nil).LyricsCredit {
			t.Errorf("%s: 别的写法不该跟着记 %+v", name, e.LyricsCredit)
		}
	}
}

// 对方改过正文、重评那一轮没问成:留着旧 ETag,下次照样看得出改过;正文不动。
func TestUnisonRecheckChangedKeepsETagUntilRescored(t *testing.T) {
	asked := 0
	run := runUnisonRecheckWith(t, nil, true, []string{lyricSourceUnison}, func(*http.Request) betterLyricsFakeAnswer {
		if asked++; asked > 1 {
			return betterLyricsFakeAnswer{status: 500}
		}
		a := unisonOK(t, nil)
		a.header["ETag"] = `W/"e2"`
		return a
	})
	e := enrichEntryNow(run.key)
	if len(run.reqs) < 2 || e.LyricsCredit.ETag != `W/"e1"` || time.Now().Unix()-e.LyricsCredit.CheckedAt > 60 || !e.Lyrics.EqualString(unisonTestLRC) {
		t.Errorf("%d 次 %+v", len(run.reqs), e.LyricsCredit)
	}
}

// 对方改过正文,重评真的换上改过的那份:存着的分比它高、逐字被去掉了都照换。改过的那份这一轮不能用时留着手上的。
func TestUnisonRecheckChangedReplacesBody(t *testing.T) {
	const edited = "[00:10.00]Quiet lanterns on the water\n[00:15.00]Every corner keeps a rumour\n[00:20.00]Follow slowly to the harbour\n[00:25.00]Nothing louder than the evening\n"
	for name, tc := range map[string]struct {
		edit func(*enrichEntry)
		body string
		want string
	}{
		"存着的分更高": {func(e *enrichEntry) { e.LyricsScore = 5000 }, edited, edited},
		"原来带逐字": {func(e *enrichEntry) {
			e.LyricsScore = 5000
			e.LyricsYRC = bt("[10000,4000](10000,2000,0)Old (12000,2000,0)words\n")
		}, edited, edited},
		"改成了认不出的": {func(e *enrichEntry) { e.LyricsScore = 5000 }, "1\n00:00:10,000 --> 00:00:12,000\nx\n", unisonTestLRC},
	} {
		run := runUnisonRecheckWith(t, func(e *enrichEntry) { e.stampLyricsScoring(); tc.edit(e) }, true, []string{lyricSourceUnison},
			func(*http.Request) betterLyricsFakeAnswer {
				a := unisonOK(t, func(d *unisonData) { d.Lyrics = tc.body })
				a.header["ETag"] = `W/"e2"`
				return a
			})
		if e := enrichEntryNow(run.key); strings.TrimSpace(e.Lyrics.String()) != strings.TrimSpace(tc.want) {
			t.Errorf("%s: 正文是 %q", name, e.Lyrics.String())
		}
	}
}

// 同一份歌词、当初是用别的查询取到的条目:ETag 是那个查询的,这次的核对不替它记。
func TestUnisonRecheckLeavesOtherQueries(t *testing.T) {
	isolateEnrichCache(t)
	rec := unisonRecheckCredit()
	other := unisonRecheckEntry(func(e *enrichEntry) { e.LyricsCredit.Query = "song=Other" })
	enrichMu.Lock()
	enrichCache.set("other", other)
	enrichMu.Unlock()
	noteUnisonChecked("this", rec, unisonVerdictChanged, unisonAnswer{etag: `W/"e2"`, data: unisonTestData(nil)})
	if got := enrichEntryNow("other").LyricsCredit; got != other.LyricsCredit {
		t.Errorf("%+v", got)
	}
}

// 查询改答别的一份、或答没有:按编号再问,还在就留着。
func TestUnisonRecheckAsksByID(t *testing.T) {
	other := unisonOK(t, func(d *unisonData) { d.ID = 99 })
	other.header["ETag"] = `W/"e99"`
	for name, byQuery := range map[string]betterLyricsFakeAnswer{
		"答了另一份": other,
		"答了没有":  unisonStatus(404),
	} {
		run := runUnisonRecheck(t, nil, func(r *http.Request) betterLyricsFakeAnswer {
			if r.URL.Path == "/lyrics/41" {
				return unisonOK(t, nil)
			}
			return byQuery
		})
		e := enrichEntryNow(run.key)
		if len(run.reqs) != 2 || e.Lyrics.IsZero() || e.LyricsCredit.ID != 41 || e.LyricsCredit.ETag != `W/"e1"` || time.Now().Unix()-e.LyricsCredit.CheckedAt > 60 || e.LyricsCredit.Submitter != "Tester One" {
			t.Errorf("%s: %d 次 %+v", name, len(run.reqs), e.LyricsCredit)
		}
	}
}

// 没问成、编号那一问没问成、参数它不收:什么都不动,核对时刻也不动。
func TestUnisonRecheckUnknownKeeps(t *testing.T) {
	for name, handle := range map[string]func(r *http.Request) betterLyricsFakeAnswer{
		"500": func(*http.Request) betterLyricsFakeAnswer { return unisonStatus(500) },
		"429": func(*http.Request) betterLyricsFakeAnswer { return unisonStatus(429) },
		"403": func(*http.Request) betterLyricsFakeAnswer { return unisonStatus(403) },
		"400": func(*http.Request) betterLyricsFakeAnswer { return unisonStatus(400) },
		"编号那一问 500": func(r *http.Request) betterLyricsFakeAnswer {
			if strings.HasPrefix(r.URL.Path, "/lyrics/") {
				return unisonStatus(500)
			}
			return unisonStatus(404)
		},
	} {
		run := runUnisonRecheck(t, nil, handle)
		e := enrichEntryNow(run.key)
		if e.Lyrics.IsZero() || time.Now().Unix()-e.LyricsCredit.CheckedAt < int64((7*24*time.Hour)/time.Second) {
			t.Errorf("%s: %+v", name, e.LyricsCredit)
		}
	}
}

func unisonGoneAnswer(*http.Request) betterLyricsFakeAnswer { return unisonStatus(404) }

// 对方删了:用着这一份的全部条目都清掉正文、出处和纯文本。
func TestUnisonRecheckGone(t *testing.T) {
	run := runUnisonRecheck(t, func(e *enrichEntry) { e.setPlainLyrics(bt("plain"), "unison", unisonRecheckCredit()) }, unisonGoneAnswer)
	for _, k := range []string{run.key, run.mate} {
		if e := enrichEntryNow(k); !e.Lyrics.IsZero() || !e.LyricsCredit.IsZero() || e.LyricsSource != "" || !e.PlainLyrics.IsZero() || !e.PlainLyricsCredit.IsZero() {
			t.Errorf("%s 没清干净: %+v", k, e)
		}
	}
	if len(run.reqs) < 2 || run.reqs[1].URL.Path != "/lyrics/41" {
		t.Errorf("要按编号确认过才删: %v", run.reqs)
	}
}

// 纯文本是别家的留着;手改过的正文留着、出处照旧注明、之后不再问。
func TestDropUnisonLyric(t *testing.T) {
	rec := unisonRecheckCredit()
	e := unisonRecheckEntry(func(e *enrichEntry) { e.setPlainLyrics(bt("plain"), "lrclib", lyricsCreditRecord{}) })
	if changed, reset := dropUnisonLyric(&e, rec); !changed || !reset || !e.Lyrics.IsZero() || !e.PlainLyrics.EqualString("plain") || e.PlainLyricsSource != "lrclib" {
		t.Errorf("别家的纯文本要留着: %+v", e)
	}
	e = unisonRecheckEntry(func(e *enrichEntry) { e.ManualLyrics = true })
	changed, reset := dropUnisonLyric(&e, rec)
	if !changed || reset || !e.Lyrics.EqualString(unisonTestLRC) || e.LyricsCredit.recheckable() || e.LyricsCredit.Page != rec.Page || e.LyricsCredit.Submitter != rec.Submitter {
		t.Errorf("手改过的: %+v", e.LyricsCredit)
	}
	other := unisonRecheckEntry(func(e *enrichEntry) { e.LyricsCredit.ID = 42 })
	if changed, _ := dropUnisonLyric(&other, rec); changed || other.Lyrics.IsZero() {
		t.Error("别的一份不动")
	}
}

// 导出的歌词文件、同步留底里的那一份一起清。
func TestDropGoneUnisonLyricsFilesAndSharedOriginals(t *testing.T) {
	key := enrichKey(unisonTestArtist, unisonTestTitle, unisonTestAlbum)
	setUpEnrichUndoTest(t, enrichMapOf(map[string]enrichEntry{key: unisonRecheckEntry(nil)}), true)
	enrichMu.Lock()
	e := enrichCache.at(key)
	enrichMu.Unlock()
	files := lyricsFilesOwnedBy(key)
	if len(files) == 0 {
		t.Fatal("前提:有导出的歌词文件")
	}
	if err := os.MkdirAll(songSharePreDir(), 0o700); err != nil {
		t.Fatal(err)
	}
	if _, err := writeSongSharePre(key, e, "", time.Now()); err != nil {
		t.Fatal(err)
	}
	if raw, _ := os.ReadFile(songSharePrePath(key)); !strings.Contains(string(raw), "vid_-00001") {
		t.Fatalf("前提:留底里有这一份: %s", raw)
	}
	if !dropGoneUnisonLyrics(key, unisonRecheckCredit()) {
		t.Error("没有正文了,要重新找")
	}
	for _, p := range files {
		if _, err := os.Stat(p); err == nil {
			t.Errorf("还在: %s", p)
		}
	}
	raw, _ := os.ReadFile(songSharePrePath(key))
	if strings.Contains(string(raw), "vid_-00001") || strings.Contains(string(raw), "made-up") {
		t.Errorf("留底里还有: %s", raw)
	}
}

// 改过的那份去掉了逐字、这一轮的冠军是别家的逐行:不为已经作废的逐字留住旧词。改过的那份还有逐字时照旧留。
func TestRevisedUnisonLyricReleasesOldWordTiming(t *testing.T) {
	e := unisonRecheckEntry(func(e *enrichEntry) { e.LyricsYRC = bt("[10000,4000](10000,2000,0)Old (12000,2000,0)words\n") })
	const revised = "[00:10.00]Quiet lanterns on the bay\n"
	for yrc, want := range map[string]bool{"": false, "[10000,4000](10000,4000,0)Quiet\n": true} {
		scored := []scoredLyricCandidateResult{
			{Source: "lrclib", Score: 700, Lyrics: "[00:10.00]Another take\n"},
			{Source: lyricSourceUnison, Score: 500, Lyrics: revised, LyricsYRC: yrc, Credit: unisonRecheckCredit()},
		}
		if got := rescoreWouldLoseWordTiming(e, scored, &scored[0]); got != want {
			t.Errorf("改过的那份逐字 %q: %v,要 %v", yrc, got, want)
		}
	}
}
