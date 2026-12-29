package main

import (
	"context"
	"os"
	"strings"
	"sync"
	"testing"
)

// 造一条"成功解析过"的条目:胜出候选的源侧署名是 sourceArtist。
func learnedEntry(winner, sourceArtist string, losers ...string) enrichEntry {
	cands := []lyricsDecisionCandidate{{Source: winner, Artist: sourceArtist}}
	for i, l := range losers {
		cands = append(cands, lyricsDecisionCandidate{Source: "loser" + string(rune('a'+i)), Artist: l})
	}
	return enrichEntry{
		Lyrics:                bt("[00:01.00]x"),
		LyricsDecisionApplied: &lyricsDecision{Winner: winner, Candidates: cands},
	}
}

// 主场景:王子(=Prince)。同一歌手另外两首歌成功过,源那边都署 "Prince"。
func TestLearnedSourceArtistAliasLearnsFromSiblingTracks(t *testing.T) {
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"王子|The Guilty Ones|":                learnedEntry("kugou", "Prince"),
		"王子|Why You Wanna Treat Me So Bad?|": learnedEntry("kugou", "Prince"),
		// 别的歌手不该被扫进来。
		"周杰伦|七里香|": learnedEntry("netease", "Jay Chou"),
	}))
	if got := learnedSourceArtistAlias("王子", ""); got != "Prince" {
		t.Fatalf("learnedSourceArtistAlias(王子) = %q, want Prince", got)
	}
}

// 合作曲的源侧署名是「本人加上合作者」,不是本人的另一种写法;只有它跟本地标签不同时也不能学成别名。
func TestLearnedSourceArtistAliasIgnoresCollaborationCredit(t *testing.T) {
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"Taylor Swift|Shake It Off|1989":   learnedEntry("kugou", "Taylor Swift"),
		"Taylor Swift|End Game|reputation": learnedEntry("qq", "Taylor Swift、Ed Sheeran、Future"),
	}))
	if got := learnedSourceArtistAlias("Taylor Swift", ""); got != "" {
		t.Fatalf("合作署名不该学成别名,却学到了 %q", got)
	}
}

// 同一个本地歌手名指向两个不同的人(「王子」既是 Prince 又是邱胜翊)→ 一律不猜。
func TestLearnedSourceArtistAliasRefusesWhenAmbiguous(t *testing.T) {
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"王子|The Guilty Ones|": learnedEntry("kugou", "Prince"),
		"王子|夢見|":              learnedEntry("qq", "邱勝翊"),
	}))
	if got := learnedSourceArtistAlias("王子", ""); got != "" {
		t.Fatalf("歧义时应当放弃,却学到了 %q", got)
	}
}

// 同一 normLoose 的两种写法要定序返回,否则 Go map 的随机迭代会让每次启动学到不同的一个。
func TestLearnedSourceArtistAliasIsDeterministic(t *testing.T) {
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"王子|a|": learnedEntry("kugou", "Prince"),
		"王子|b|": learnedEntry("qq", "PRINCE"),
		"王子|c|": learnedEntry("netease", "prince"),
	}))
	first := learnedSourceArtistAlias("王子", "")
	if first != "PRINCE" {
		t.Fatalf("应当返回字典序最小的写法 PRINCE,得到 %q", first)
	}
	for i := 0; i < 30; i++ {
		if got := learnedSourceArtistAlias("王子", ""); got != first {
			t.Fatalf("第 %d 次得到 %q,与首次 %q 不一致 —— 没有定序", i, got, first)
		}
	}
}

// 只有"没成功过"的条目时什么都学不到:ts-only 空条目(确证查无那条路径写的)、
// 以及评估过但没采纳(Winner 为空)的记录都不算证据。
func TestLearnedSourceArtistAliasIgnoresUnresolvedEntries(t *testing.T) {
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"王子|1999 (Edit)|": {TS: 1788890000}, // 确证查无落下的空条目
		"王子|别的歌|":         {LyricsDecisionApplied: &lyricsDecision{Winner: ""}},
	}))
	if got := learnedSourceArtistAlias("王子", ""); got != "" {
		t.Fatalf("没有成功条目时不该学到东西,得到 %q", got)
	}
}

// 落选候选的署名不算数(网易云仿冒号那类会把错名带进来)。
func TestLearnedSourceArtistAliasIgnoresLosingCandidates(t *testing.T) {
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"王子|The Guilty Ones|": learnedEntry("kugou", "Prince", "冒牌王子", "Another Prince"),
	}))
	if got := learnedSourceArtistAlias("王子", ""); got != "Prince" {
		t.Fatalf("只该认胜出候选的署名,得到 %q", got)
	}
}

// 署名跟本地标签本来就一样时不构成别名。
func TestLearnedSourceArtistAliasSkipsSelf(t *testing.T) {
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"周杰伦|七里香|": learnedEntry("netease", "周杰伦"),
	}))
	if got := learnedSourceArtistAlias("周杰伦", ""); got != "" {
		t.Fatalf("跟本地标签相同不算别名,得到 %q", got)
	}
}

// 歌手段是精确前缀匹配:「王子」不该命中「小王子」,「王子李」也不该被算进来。
func TestLearnedSourceArtistAliasMatchesArtistSegmentExactly(t *testing.T) {
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"小王子|某首歌|": learnedEntry("kugou", "Le Petit Prince"),
		"王子李|某首歌|": learnedEntry("qq", "Wang Zili"),
	}))
	if got := learnedSourceArtistAlias("王子", ""); got != "" {
		t.Fatalf("不该匹配到别的歌手,得到 %q", got)
	}
}

// 给一条已有条目重搜时,只有它自己作证的署名不学;给同一歌手别的歌找词时照旧学得到。
func TestLearnedSourceArtistAliasExcludesEntryBeingResolved(t *testing.T) {
	const self = "王子|The Guilty Ones|"
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		self: learnedEntry("kugou", "Prince"),
	}))
	if got := learnedSourceArtistAlias("王子", self); got != "" {
		t.Fatalf("只有正在重搜的这一条自己作证,不该学到别名,得到 %q", got)
	}
	if got := learnedSourceArtistAlias("王子", "王子|1999 (Edit)|"); got != "Prince" {
		t.Fatalf("给别的歌找词时照旧学到 Prince,得到 %q", got)
	}
}

// 别的条目作证时照学,写法取别的条目里的;它自己的署名仍算进「唯一」判断,排除它不会学出原来判成歧义的别名。
func TestLearnedSourceArtistAliasSelfStillCountsForAmbiguity(t *testing.T) {
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"王子|The Guilty Ones|": learnedEntry("kugou", "Prince"),
		"王子|1999|":            learnedEntry("qq", "PRINCE"),
	}))
	if got := learnedSourceArtistAlias("王子", "王子|1999|"); got != "Prince" {
		t.Fatalf("别的条目作证时照学、写法取别的条目里的,得到 %q", got)
	}
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"王子|The Guilty Ones|": learnedEntry("kugou", "Prince"),
		"王子|夢見|":              learnedEntry("qq", "邱勝翊"),
	}))
	if got := learnedSourceArtistAlias("王子", "王子|夢見|"); got != "" {
		t.Fatalf("它自己的署名跟别的条目不一致时照样判歧义,得到 %q", got)
	}
}

// 重试 / 补空 / 全源重搜和重选开搜前把这条的 key 挂到 ctx 上:补空扫描、全量扫库、手动重新匹配、播放时的几路重搜
// 都走这两个函数。
func TestLyricsReSearchMarksLearnedAliasSelf(t *testing.T) {
	var mu sync.Mutex
	seen := map[string]bool{}
	setupRescoreTest(t, []string{"deezer"}, func(ctx context.Context) {
		mu.Lock()
		seen[learnedAliasSelfFrom(ctx)] = true
		mu.Unlock()
	})
	const artist = rescoreTestArtist
	emptyKey, lyricKey := enrichKey(artist, "Empty Song", ""), enrichKey(artist, "Rescored Song", "Some Album")
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		emptyKey: {},
		lyricKey: {Lyrics: bt("[00:05.00]Old line one\n[00:15.00]Old line two"), LyricsSource: "deezer",
			LyricsScoringVersion: lyricsScoringVersion - 1},
	}))
	retryLyricsUpgrade(context.Background(), emptyKey, artist, "Empty Song", "", 180, true)
	rescoreLyrics(context.Background(), lyricKey, artist, "Rescored Song", "Some Album", 180)
	mu.Lock()
	defer mu.Unlock()
	if !seen[emptyKey] || !seen[lyricKey] {
		t.Fatalf("两条路径取词时都该带着这条的 key, seen=%v", seen)
	}
}

// 外围回填、search-lyrics、resync-lyrics 也是给已有条目重搜,要跑整轮联网检索,按源码钉住:开搜前同样挂上这条的 key。
func TestLearnedAliasSelfMarkedOnOtherReSearches(t *testing.T) {
	for _, c := range []struct{ file, fn string }{
		{"enrich.go", "func backfillPeripheralFields("},
		{"searchcli.go", "func runSearchLyricsCLI("},
		{"resynclyricscli.go", "func runResyncLyrics("},
	} {
		src, err := os.ReadFile(c.file)
		if err != nil {
			t.Fatal(err)
		}
		body := string(src)
		i := strings.Index(body, c.fn)
		if i < 0 {
			t.Fatalf("%s 里找不到 %s", c.file, c.fn)
		}
		body = body[i+len(c.fn):]
		if j := strings.Index(body, "\nfunc "); j >= 0 {
			body = body[:j]
		}
		if !strings.Contains(body, "withLearnedAliasSelf(") {
			t.Errorf("%s 开搜前没挂 withLearnedAliasSelf:学署名会拿这一条自己的署名给它当别名", c.fn)
		}
	}
}

// 正文是用户给的条目不算依据:锁定着的、原样采纳的候选,决策记录记的都是被换掉的那一份;采纳之后正文又被自动换过的照常算。
func TestLearnedSourceArtistAliasIgnoresUserProvidedLyrics(t *testing.T) {
	adopted := learnedEntry("qq", "Maty Noyes")
	adopted.ManualPickSHA = manualPickFingerprint(adopted.Lyrics.String())
	locked := learnedEntry("qq", "Maty Noyes")
	locked.ManualLyrics = true
	for name, e := range enrichMapOf(map[string]enrichEntry{"原样采纳": adopted, "锁定着": locked}).all() {
		withEnrichCache(t, enrichMapOf(map[string]enrichEntry{"海龟先生|Porn Star|海龟先生": e}))
		if got := learnedSourceArtistAlias("海龟先生", ""); got != "" {
			t.Errorf("%s:正文是用户给的,决策记录里的署名不该学,得到 %q", name, got)
		}
	}
	replaced := learnedEntry("qq", "Mr. Sea Turtle")
	replaced.ManualPickSHA = manualPickFingerprint("[00:01.00]当初采纳的那份")
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{"海龟先生|Porn Star|海龟先生": replaced}))
	if got := learnedSourceArtistAlias("海龟先生", ""); got != "Mr. Sea Turtle" {
		t.Errorf("采纳之后正文又被自动换过,决策记录描述的是现在的正文,照常学,得到 %q", got)
	}
}

// 正文是用户给的条目也不进「唯一」判断:它的旧署名不会让别的条目学到的别名变成歧义。
func TestLearnedSourceArtistAliasUserProvidedDoesNotMakeAmbiguous(t *testing.T) {
	stale := learnedEntry("qq", "Maty Noyes")
	stale.ManualLyrics = true
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"海龟先生|Porn Star|海龟先生": stale,
		"海龟先生|男孩别哭|海龟先生":      learnedEntry("netease", "Mr. Sea Turtle"),
	}))
	if got := learnedSourceArtistAlias("海龟先生", ""); got != "Mr. Sea Turtle" {
		t.Fatalf("用户换掉的那条的旧署名不该让别的条目判成歧义,得到 %q", got)
	}
}

// 空歌手名不扫全表。
func TestLearnedSourceArtistAliasEmptyArtist(t *testing.T) {
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"|某首歌|": learnedEntry("kugou", "Whoever"),
	}))
	if got := learnedSourceArtistAlias("", ""); got != "" {
		t.Fatalf("空歌手名应当直接返回空,得到 %q", got)
	}
}

// ---- 确证查无的判据(resolveEnrichAsync 那道全空守卫) ----

func TestLyricsRoundConfirmsNoResult(t *testing.T) {
	cases := []struct {
		name               string
		attempts, failures int32
		want               bool
	}{
		{"九源都问过、大多成功、就是没有这首歌", 24, 3, true},
		{"全部成功但一条候选都没有", 18, 0, true},
		{"整轮零请求(全命中缓存)不构成证据", 0, 0, false},
		{"只发了一个请求还挂了 —— 更像没查成", 1, 1, false},
		{"两个请求全挂,roundLooksNetworkDown 抓不到,这里要抓住", 2, 2, false},
		{"三个全挂(网络不通那一档)", 3, 3, false},
		{"发得多、挂得多,但有成功的 → 仍算问过了", 20, 19, true},
	}
	for _, c := range cases {
		if got := lyricsRoundConfirmsNoResult(c.attempts, c.failures); got != c.want {
			t.Errorf("%s: attempts=%d failures=%d → %v, want %v", c.name, c.attempts, c.failures, got, c.want)
		}
	}
}

// 跟 roundLooksNetworkDown 的关系要成立:凡是它判"网络不通"的,这边一定不认为是确证查无。
func TestLyricsRoundConfirmsNoResultNeverOverlapsNetworkDown(t *testing.T) {
	for attempts := int32(0); attempts <= 30; attempts++ {
		for failures := int32(0); failures <= attempts; failures++ {
			if roundLooksNetworkDown(attempts, failures) && lyricsRoundConfirmsNoResult(attempts, failures) {
				t.Fatalf("attempts=%d failures=%d 同时被判成网络不通和确证查无", attempts, failures)
			}
		}
	}
}
