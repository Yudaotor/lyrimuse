package main

import (
	"context"
	"strings"
	"testing"
)

// 跟 rescoreTestNewBody 是同一份词,只多两行元信息、时间少写一位小数:上屏看不出差别,原文不同。
var shownSameBody = "[ti:Shown]\n[offset:0]\n" + strings.ReplaceAll(rescoreTestNewBody, ".00]", ".0]")

// 换成候选之后屏上看不看得出多了或改了什么:正文与时间轴上屏后一样、候选带的逐字 / 译文 / 罗马音 / 背景人声都是现存这份
// 已经有的,才算没有;现存这份多出来的(机翻的译文、候选没给的逐字)不算差别。
func TestLyricsCandidateAddsNothingShown(t *testing.T) {
	cur := enrichEntry{Lyrics: bt(shownSameBody), LyricsYRC: bt("[5000,1000](5000,500,0)Brand"),
		LyricsTr: bt("[00:05.00]全新的第一句"), LyricsTrSource: "machine"}
	same := scoredLyricCandidateResult{Lyrics: rescoreTestNewBody}
	cases := []struct {
		name string
		e    enrichEntry
		c    scoredLyricCandidateResult
		want bool
	}{
		{"只差元信息与时间写法", cur, same, true},
		{"候选带的逐字跟现存的一样", cur, scoredLyricCandidateResult{Lyrics: rescoreTestNewBody, LyricsYRC: "[5000,1000](5000,500,0)Brand\n"}, true},
		{"正文差一个词", cur, scoredLyricCandidateResult{Lyrics: strings.Replace(rescoreTestNewBody, "first", "1st", 1)}, false},
		{"时间差 10 毫秒", cur, scoredLyricCandidateResult{Lyrics: strings.Replace(rescoreTestNewBody, "[00:15.00]", "[00:15.01]", 1)}, false},
		{"候选带来现存没有的逐字", enrichEntry{Lyrics: bt(shownSameBody)},
			scoredLyricCandidateResult{Lyrics: rescoreTestNewBody, LyricsYRC: "[5000,1000](5000,500,0)Brand"}, false},
		{"候选带来自己的译文", cur, scoredLyricCandidateResult{Lyrics: rescoreTestNewBody, LyricsTr: "[00:05.00]崭新的第一行"}, false},
		{"候选带来背景人声", cur, scoredLyricCandidateResult{Lyrics: rescoreTestNewBody, LyricsBG: "[6000,500](6000,500,0)ooh"}, false},
		{"现存这份是空的", enrichEntry{}, same, false},
	}
	for _, c := range cases {
		if got := lyricsCandidateAddsNothingShown(c.e, c.c); got != c.want {
			t.Errorf("%s: got %v, want %v", c.name, got, c.want)
		}
	}
	if keepsShownLyricsOver(enrichEntry{Lyrics: bt(rescoreTestNewBody)}, nil, &same) {
		t.Error("原文相同的不归这里管(补逐字、换源记账照旧)")
	}
	if keepsShownLyricsOver(cur, nil, nil) {
		t.Error("没有冠军时谈不上留")
	}
}

// 重评(打分版本落后):冠军跟当前这份原文不同、上屏看不出差别时留着当前这份,打分版本照常追平、决策记录标成没采用;
// 看得出差别的照换;手动重新匹配照换(用户要的就是这一轮的结论)。
func TestRescoreKeepsSameShownLyrics(t *testing.T) {
	setupRescoreTest(t, []string{"deezer"}, nil)
	const artist, album = rescoreTestArtist, "Some Album"
	run := func(title, current string, manual bool) enrichEntry {
		key := enrichKey(artist, title, album)
		enrichMu.Lock()
		enrichCache = enrichMapOf(map[string]enrichEntry{key: {
			Lyrics: bt(current), LyricsSource: "deezer", LyricsScore: 900, LyricsScoringVersion: lyricsScoringVersion - 1,
		}})
		enrichMu.Unlock()
		if manual {
			rescoreLyricsWith(withManualLyricSearch(context.Background()), key, artist, title, album, 180, lyricsRescoreOpts{manual: true})
		} else {
			rescoreLyrics(context.Background(), key, artist, title, album, 180)
		}
		enrichMu.Lock()
		defer enrichMu.Unlock()
		return enrichCache.at(key)
	}

	e := run("Shown Same", shownSameBody, false)
	if !e.Lyrics.EqualString(shownSameBody) {
		t.Fatalf("上屏看不出差别,不该换成冠军那份原文: %q", e.Lyrics)
	}
	if e.lyricsScoring() != currentLyricsScoring {
		t.Error("留着也算这一版规则评过,打分版本要追平")
	}
	if e.LyricsDecision == nil || e.LyricsDecision.Applied {
		t.Errorf("决策记录照写、标成没采用: %+v", e.LyricsDecision)
	}
	if e := run("Shown Changed", strings.Replace(shownSameBody, "first line", "first lane", 1), false); !e.Lyrics.EqualString(rescoreTestNewBody) {
		t.Errorf("看得出差别照换: %q", e.Lyrics)
	}
	if e := run("Shown Manual", shownSameBody, true); !e.Lyrics.EqualString(rescoreTestNewBody) {
		t.Errorf("手动重新匹配照换成这一轮的冠军: %q", e.Lyrics)
	}
}

// 升级重试:冠军分数更高、换上去屏上却看不出差别时不换;现存这份也就是给这个时长选的,时长照记,免得「时长对不上」接着重来。
// 看得出差别的照常升级。
func TestUpgradeRetryKeepsSameShownLyrics(t *testing.T) {
	setupRescoreTest(t, []string{"deezer"}, nil)
	const artist, album = rescoreTestArtist, "Some Album"
	run := func(title, current string) enrichEntry {
		key := enrichKey(artist, title, album)
		enrichMu.Lock()
		enrichCache = enrichMapOf(map[string]enrichEntry{key: {
			Lyrics: bt(current), LyricsSource: "kugou", LyricsScore: 10, LyricsScoringVersion: lyricsScoringVersion, LyricsScoringRevision: lyricsScoringRevision,
			ResolvedDurationSecs: 150,
		}})
		enrichMu.Unlock()
		retryLyricsUpgrade(context.Background(), key, artist, title, album, 180, false)
		enrichMu.Lock()
		defer enrichMu.Unlock()
		return enrichCache.at(key)
	}

	e := run("Upgrade Same", shownSameBody)
	if !e.Lyrics.EqualString(shownSameBody) || e.LyricsSource != "kugou" {
		t.Fatalf("上屏看不出差别不该升级: source=%q lyrics=%q", e.LyricsSource, e.Lyrics)
	}
	if e.ResolvedDurationSecs != 180 {
		t.Errorf("时长照记成这一轮的: %v", e.ResolvedDurationSecs)
	}
	e = run("Upgrade Changed", strings.Replace(shownSameBody, "first line", "first lane", 1))
	if !e.Lyrics.EqualString(rescoreTestNewBody) || e.LyricsSource != "deezer" {
		t.Errorf("看得出差别照常升级: source=%q lyrics=%q", e.LyricsSource, e.Lyrics)
	}
}

// 先上屏后留住的那份,重评和升级重试在同样条件下也不换掉它:按这一轮的分比,不看条目里存着的旧分;手动重新匹配照换。
func TestStoredLyricsKeptWhenCloseToChampion(t *testing.T) {
	setFeatureForTest(t, func(f *featureFlags) { f.LyricsSourceMode, f.PreferLocalFileLyrics = lyricsModeSmart, false })
	shown, winner := closePair()
	scored := []scoredLyricCandidateResult{winner, shown}
	cur := enrichEntry{Lyrics: bt(shown.Lyrics), LyricsSource: "kugou", LyricsScore: 900, LyricsScoringVersion: lyricsScoringVersion - 1}
	if !rescoreKeepsLyrics(cur, scored, &scored[0], false, false) {
		t.Error("重评:分不出高下,该留着现存这份")
	}
	if rescoreKeepsLyrics(cur, scored, &scored[0], true, false) {
		t.Error("手动重新匹配:照冠军换")
	}
	cur.stampLyricsScoring()
	if lyricsUpgradeApplies(cur, scored, &scored[0], 180) {
		t.Error("升级重试:存着的分低 300 多,这一轮只差 29 分,不该换")
	}

	for name, c := range map[string]struct {
		e      enrichEntry
		scored []scoredLyricCandidateResult
	}{
		"这一轮高出 30 分": {cur, func() []scoredLyricCandidateResult {
			w := winner
			w.Score++
			return []scoredLyricCandidateResult{w, shown}
		}()},
		"现存这份不在这一轮里": {cur, []scoredLyricCandidateResult{winner}},
		"现存的译文是机翻的,冠军自带译文": {func() enrichEntry {
			e := cur
			e.LyricsTr, e.LyricsTrLang, e.LyricsTrSource = bt(closeAux(10000, 20, "机翻")), "zh", lyricsTrSourceMachine
			return e
		}(), func() []scoredLyricCandidateResult {
			w := winner
			w.LyricsTr, w.LyricsTrLang = closeAux(10300, 20, "译文"), "zh"
			return []scoredLyricCandidateResult{w, shown}
		}()},
	} {
		if !lyricsUpgradeApplies(c.e, c.scored, &c.scored[0], 180) {
			t.Errorf("%s:照常升级", name)
		}
	}
}
