package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// 缓存里的形态:国语版的 syncedLyrics,挂着 lyricsfile 转成 YRC 的韩文逐字(LRCLIB 11742254)。
var (
	foreignWordsYRC   = lyricsfileWordsToYRC(lyricsfileOtherVersionDoc)
	foreignWordsLRC   = "[kana:1か]\n" + lyricsfileOtherVersionSynced
	matchingWordsYRC  = "[18170,7000](18170,3000,0)和你相約在這裡 (21170,4000,0)有些事想說明\n[25230,6000](25230,6000,0)我的決定 你卻不願意聽"
	foreignWordsEntry = enrichEntry{
		LyricsSource: lyricSourceLRCLIB, Lyrics: bt(foreignWordsLRC), LyricsYRC: bt(foreignWordsYRC),
		LyricsBG: bt("[18000,500](18000,500,0)oh"), LyricsRoma: bt("[00:18.17]na tteonagan"), LyricsRomaExportSrc: 7,
		LyricsScoringVersion: lyricsScoringVersion, LyricsScoringRevision: lyricsScoringRevision, LyricsScore: 900,
		LyricsRescoreCount: lyricsRescoreMaxAttempts, LyricsRescoreVersion: lyricsScoringVersion, LyricsRescoreRevision: lyricsScoringRevision,
	}
)

// 转成 YRC 之后按行文字比,跟取词时按 lyricsfile 比的结论一样。
func TestLRCLIBWordTimingForeign(t *testing.T) {
	if foreignWordsYRC == "" {
		t.Fatal("夹具没转出 YRC")
	}
	if !lrclibWordTimingForeign(foreignWordsEntry) {
		t.Error("韩文逐字挂在国语正文上应判为另一份词")
	}
	same := foreignWordsEntry
	same.LyricsYRC = bt(matchingWordsYRC)
	if lrclibWordTimingForeign(same) {
		t.Error("逐字跟正文是同一份词不该判")
	}
	// 拉丁字母的词一个词一个标记,比的是去掉行头和词标记之后的文字。
	latin := enrichEntry{LyricsSource: lyricSourceLRCLIB, Lyrics: bt("[00:01.00]Hold me closer tiny dancer\n[00:05.00]Count the headlights on the highway"),
		LyricsYRC: bt("[1000,4000](1000,500,0)Hold (1500,500,0)me (2000,500,0)closer (2500,500,0)tiny (3000,1000,0)dancer\n" +
			"[5000,4000](5000,500,0)Count (5500,500,0)the (6000,500,0)headlights (6500,500,0)on (7000,500,0)the (7500,1500,0)highway")}
	if lrclibWordTimingForeign(latin) {
		t.Error("逐个词打了标记的同一份词不该判")
	}
	other := foreignWordsEntry
	other.LyricsSource = lyricSourceNetease
	if lrclibWordTimingForeign(other) {
		t.Error("来源不是 LRCLIB 的不判")
	}
	noYRC := foreignWordsEntry
	noYRC.LyricsYRC = bodyText{}
	if lrclibWordTimingForeign(noYRC) {
		t.Error("没有逐字的不判")
	}
}

func TestMigrateLRCLIBForeignWordTiming(t *testing.T) {
	withTempMigrationState(t)
	withEnrichCache(t, enrichMap{})
	pinsPath := filepath.Join(t.TempDir(), "pins.json")
	data, _ := json.Marshal(lyricsPinsFile{Version: 1, Pins: map[string]int64{"a|钉住|b": 1}})
	if err := os.WriteFile(pinsPath, data, 0o600); err != nil {
		t.Fatal(err)
	}
	savedPins, savedPath := lyricsPinsPath, enrichPath
	lyricsPinsPath, enrichPath = pinsPath, ""
	t.Cleanup(func() { lyricsPinsPath, enrichPath = savedPins, savedPath })

	matching := foreignWordsEntry
	matching.LyricsYRC = bt(matchingWordsYRC)
	netease := foreignWordsEntry
	netease.LyricsSource = lyricSourceNetease
	manual := foreignWordsEntry
	manual.ManualLyrics = true
	adopted := foreignWordsEntry
	adopted.ManualPickSHA = manualPickFingerprint(adopted.Lyrics.String())
	romaPinned := foreignWordsEntry
	romaPinned.LyricsRomaExportRules = exportRomaPinned
	romaWritten := foreignWordsEntry
	romaWritten.LyricsRomaUser = romaLineDigest("na tteonagan")
	untouched := enrichMapOf(map[string]enrichEntry{"a|对得上|b": matching, "a|网易云|b": netease, "a|手改|b": manual, "a|采纳|b": adopted,
		"a|钉住|b": foreignWordsEntry})
	enrichMu.Lock()
	for k, e := range untouched.all() {
		enrichCache.set(k, e)
	}
	enrichCache.set("a|错逐字|b", foreignWordsEntry)
	enrichCache.set("a|手改读音|b", romaPinned)
	enrichCache.set("a|编辑器里手改读音|b", romaWritten)
	enrichMu.Unlock()

	migrateLRCLIBForeignWordTiming()

	enrichMu.Lock()
	got := newEnrichMap(0)
	for k, e := range enrichCache.all() {
		got.set(k, e)
	}
	enrichMu.Unlock()
	e := got.at("a|错逐字|b")
	if !e.LyricsYRC.IsZero() || !e.LyricsBG.IsZero() || !e.LyricsRoma.IsZero() || e.LyricsRomaExportSrc != 0 {
		t.Errorf("逐字、背景人声、罗马音都该清掉: yrc=%q bg=%q roma=%q", e.LyricsYRC, e.LyricsBG, e.LyricsRoma)
	}
	if !e.Lyrics.EqualString(lyricsfileOtherVersionSynced) {
		t.Errorf("正文只去掉 [kana:] 行: %q", e.Lyrics)
	}
	if e.lyricsScoring() != (lyricsScoringStamp{}) || e.LyricsRescoreCount != 0 || e.lyricsRescoreScoring() != (lyricsScoringStamp{}) {
		t.Errorf("打分版本和重评计数要清零: %+v %+v %d", e.lyricsScoring(), e.lyricsRescoreScoring(), e.LyricsRescoreCount)
	}
	if !needsLyricsRescore(e, false, true) {
		t.Error("清掉之后下次播放要重评")
	}
	for k, want := range untouched.all() {
		if g := got.at(k); !g.LyricsYRC.Equal(want.LyricsYRC) || !g.Lyrics.Equal(want.Lyrics) || !g.LyricsRoma.Equal(want.LyricsRoma) ||
			g.lyricsScoring() != currentLyricsScoring {
			t.Errorf("%s 不该动: yrc=%q stamp=%v", k, g.LyricsYRC, g.lyricsScoring())
		}
	}
	if r := got.at("a|手改读音|b"); !r.LyricsYRC.IsZero() || r.LyricsRoma.IsZero() || r.LyricsRomaExportRules != exportRomaPinned {
		t.Errorf("在歌词文件夹里手改的读音留着、逐字照清: yrc=%q roma=%q", r.LyricsYRC, r.LyricsRoma)
	}
	if r := got.at("a|编辑器里手改读音|b"); !romaWritten.hasUserRoma() || !r.LyricsYRC.IsZero() || !r.LyricsRoma.Equal(romaWritten.LyricsRoma) {
		t.Errorf("在编辑器里手改的读音留着、逐字照清: yrc=%q roma=%q", r.LyricsYRC, r.LyricsRoma)
	}
	if s := migrationScopeOf(migrationLRCLIBForeignWordTiming, migrationLRCLIBForeignWordTimingVersion); !s.skip() {
		t.Fatalf("跑完要记水位: %+v", s)
	}

	// 水位到了就不再扫:再放进一条错的,这一轮不动它。
	enrichMu.Lock()
	enrichCache.set("a|新来的|b", foreignWordsEntry)
	enrichMu.Unlock()
	migrateLRCLIBForeignWordTiming()
	enrichMu.Lock()
	again := enrichCache.at("a|新来的|b")
	enrichMu.Unlock()
	if again.LyricsYRC.IsZero() {
		t.Error("水位到了这道迁移不该再跑")
	}
}

// 清掉之后重评不再为它留住:当前这份没有逐字,rescoreWouldLoseWordTiming 不成立,带国语逐字的候选也不算「换上去看不出差别」。
func TestForeignWordTimingDroppedNotKeptByRescore(t *testing.T) {
	plain := &scoredLyricCandidateResult{Source: lyricSourceKugou, Lyrics: "[00:18.00] 和你相約在這裡 有些事想說明\n[00:25.00] 我的決定 你卻不願意聽", Score: 500}
	scored := []scoredLyricCandidateResult{*plain}
	before := foreignWordsEntry
	if !rescoreWouldLoseWordTiming(before, scored, plain) {
		t.Fatal("夹具:清掉之前,带逐字的当前这份应被留住")
	}
	after := foreignWordsEntry
	after.dropForeignWordTiming()
	if rescoreWouldLoseWordTiming(after, scored, plain) || rescoreKeeps(after, scored, plain) {
		t.Error("逐字清掉之后不该再因为逐字被留住")
	}
	words := &scoredLyricCandidateResult{Source: lyricSourceNetease, Lyrics: strings.Replace(lyricsfileOtherVersionSynced, "[00:18.17]", "[00:18.170]", 1),
		LyricsYRC: matchingWordsYRC, Score: 900}
	if keepsShownLyricsOver(after, nil, words) {
		t.Error("带国语逐字的候选换上去屏上有差别,不该留着当前这份")
	}
}
