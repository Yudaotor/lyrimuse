package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"
)

var lyricSourceStatsTestToday = time.Date(2026, 10, 2, 15, 0, 0, 0, time.Local)

func allLyricSourcesOn(string) bool { return true }

// withVibeInWesternPeers:几条判定要西文那一组凑够五家才测得出来,用例里把 vibe 临时并进那一组。
func withVibeInWesternPeers(t *testing.T) {
	t.Helper()
	r := lyricProviders()
	d := r.descriptor("vibe")
	saved := d.PeerGroup
	d.PeerGroup = peerGroupGlobal
	r.indexPeerGroups()
	t.Cleanup(func() { d.PeerGroup = saved; r.indexPeerGroups() })
}

// lyricSourceTestDays 按「往前第几天 → 源 → 计数」拼出 days。
func lyricSourceTestDays(spec map[int]map[string]lyricSourceDayCounts) map[string]*lyricSourceStatsDay {
	days := map[string]*lyricSourceStatsDay{}
	for ago, sources := range spec {
		d := &lyricSourceStatsDay{Played: true, Sources: map[string]*lyricSourceDayCounts{}}
		for src, c := range sources {
			c := c
			d.Sources[src] = &c
		}
		days[lyricSourceStatsTestToday.AddDate(0, 0, -ago).Format(lyricSourceStatsDayLayout)] = d
	}
	return days
}

// lyricSourceTestClassDays:同 lyricSourceTestDays,但每天都带 classes 标记(分两类记的日子);unsplit 里列的
// 那几天(往前第几天)除外。
func lyricSourceTestClassDays(spec map[int]map[string]lyricSourceDayCounts, unsplit ...int) map[string]*lyricSourceStatsDay {
	days := lyricSourceTestDays(spec)
	for ago := range spec {
		days[lyricSourceStatsTestToday.AddDate(0, 0, -ago).Format(lyricSourceStatsDayLayout)].Classes = !slices.Contains(unsplit, ago)
	}
	return days
}

// lyricSourceTestPeers:一天的同类条件计数,西文类 other 轮里给了 otherHits 次,中日韩类 cjk 轮里给了 cjkHits 次。
func lyricSourceTestPeers(other, otherHits, cjk, cjkHits int) lyricSourceDayCounts {
	return lyricSourceDayCounts{
		Asked: other + cjk, PeerRounds: other + cjk, PeerHits: otherHits + cjkHits,
		PeerRoundsCJK: cjk, PeerHitsCJK: cjkHits,
	}
}

// lyricSourceTestRange:往前 from..to 天(含两端)每天同一份计数。
func lyricSourceTestRange(spec map[int]map[string]lyricSourceDayCounts, from, to int, src string, c lyricSourceDayCounts) {
	for ago := from; ago <= to; ago++ {
		if spec[ago] == nil {
			spec[ago] = map[string]lyricSourceDayCounts{}
		}
		spec[ago][src] = c
	}
}

func lyricSourceSummaryOf(t *testing.T, out []lyricSourceStatsSummary, src string) lyricSourceStatsSummary {
	t.Helper()
	for _, s := range out {
		if s.Source == src {
			return s
		}
	}
	t.Fatalf("摘要里没有 %s", src)
	return lyricSourceStatsSummary{}
}

func TestAddLyricSourceRoundCountsPeersInSameGroup(t *testing.T) {
	day := &lyricSourceStatsDay{}
	addLyricSourceRound(day, lyricSourceRoundOutcome{
		enabled:   []string{"netease", "qq", "kugou", "kuwo", "migu", "lrclib", "amll"},
		skipped:   map[string]bool{"migu": true},
		responded: map[string]bool{"netease": true, "qq": true, "kugou": true, "lrclib": true, "amll": true},
		usable:    map[string]bool{"netease": true, "qq": true, "lrclib": true},
		winner:    "qq",
	})
	if day.Rounds != 1 {
		t.Fatalf("rounds = %d, want 1", day.Rounds)
	}
	want := map[string]lyricSourceDayCounts{
		"netease": {Asked: 1, Responded: 1, Usable: 1, PeerRounds: 1, PeerHits: 1},
		"qq":      {Asked: 1, Responded: 1, Usable: 1, Won: 1, PeerRounds: 1, PeerHits: 1},
		"kugou":   {Asked: 1, Responded: 1, PeerRounds: 1, PeerHits: 1},
		// 同类三家都给了、它没给:算一次该给没给。
		"kuwo": {Asked: 1, PeerRounds: 1},
		// 被熔断跳过的不算问过,也不进命中率。
		"migu": {Skipped: 1},
		// 英文曲库这一轮只有它自己给了,同类不到两家,不算该给。
		"lrclib": {Asked: 1, Responded: 1, Usable: 1},
		// amll 不进任何一组,只记问没问、给没给。
		"amll": {Asked: 1, Responded: 1},
	}
	if len(day.Sources) != len(want) {
		t.Fatalf("记了 %d 个源,want %d: %v", len(day.Sources), len(want), day.Sources)
	}
	for src, w := range want {
		if got := day.Sources[src]; got == nil || !reflect.DeepEqual(*got, w) {
			t.Errorf("%s = %+v, want %+v", src, got, w)
		}
	}
}

// 中日韩文字的歌另记一份同类计数;被反爬拦下而跳过的另记一份。
func TestAddLyricSourceRoundSplitsClassesAndBlockedSkips(t *testing.T) {
	day := &lyricSourceStatsDay{}
	round := lyricSourceRoundOutcome{
		enabled:    []string{"lrclib", "vibe", "lyricfind", "deezer", "applemusic"},
		skipped:    map[string]bool{"vibe": true, "applemusic": true},
		skipReason: map[string]string{"vibe": lyricSourceCooldownReasonBlocked, "applemusic": lyricSourceCooldownReasonNetwork},
		responded:  map[string]bool{"lrclib": true, "deezer": true, "lyricfind": true},
		cjk:        true,
	}
	addLyricSourceRound(day, round)
	round.cjk = false
	round.responded = map[string]bool{"lrclib": true, "deezer": true}
	addLyricSourceRound(day, round)
	want := map[string]lyricSourceDayCounts{
		"lrclib":    {Asked: 2, Responded: 2, PeerRounds: 1, PeerHits: 1, PeerRoundsCJK: 1, PeerHitsCJK: 1},
		"deezer":    {Asked: 2, Responded: 2, PeerRounds: 1, PeerHits: 1, PeerRoundsCJK: 1, PeerHitsCJK: 1},
		"lyricfind": {Asked: 2, Responded: 1, PeerRounds: 2, PeerHits: 1, PeerRoundsCJK: 1, PeerHitsCJK: 1},
		// 被拦下跳过的另记一份;别的原因跳过的不记。
		"vibe":       {Skipped: 2, SkippedBlocked: 2},
		"applemusic": {Skipped: 2},
	}
	for src, w := range want {
		if got := day.Sources[src]; got == nil || !reflect.DeepEqual(*got, w) {
			t.Errorf("%s = %+v, want %+v", src, got, w)
		}
	}
	if r, h := day.Sources["lyricfind"].classPeers(lyricSourceClassOther); r != 1 || h != 0 {
		t.Errorf("lyricfind 西文类 = %d/%d, want 1/0", r, h)
	}
}

func TestLyricSourceOutcomeFromDecision(t *testing.T) {
	d := &lyricsDecision{
		Path:             lyricsDecisionPathFirstResolve,
		QueryArtist:      "周杰伦",
		QueryTitle:       "Mojito",
		SourcesResponded: []string{"netease", "qq"},
		SourcesSkipped:   []string{"kugou"},
		Candidates: []lyricsDecisionCandidate{
			{Source: "netease", Score: 420},
			{Source: "qq", Score: -1},
			{Source: "lrclib", Score: 0},
		},
		Winner: "netease",
	}
	o := lyricSourceOutcomeFromDecision(d,
		func(s string) bool { return s != "migu" },
		func(s string) bool { return s != "applemusic" },
		func(s string) string { return lyricSourceCooldownReasonBlocked })
	if !o.cjk || o.artist != lyricSourceArtistHash("周杰伦") {
		t.Errorf("cjk=%v artist=%d, want 歌手名带汉字就算中日韩那类、带上歌手名的哈希", o.cjk, o.artist)
	}
	if o.skipReason["kugou"] != lyricSourceCooldownReasonBlocked || len(o.skipReason) != 1 {
		t.Errorf("skipReason = %v, want 只问被跳过的 kugou", o.skipReason)
	}
	if o2 := lyricSourceOutcomeFromDecision(&lyricsDecision{QueryArtist: "Coldplay", QueryTitle: "Yellow"},
		allLyricSourcesOn, allLyricSourcesOn, nil); o2.cjk {
		t.Error("全是拉丁字母的歌不该算中日韩那类")
	}

	for _, s := range []string{"netease", "qq", "lrclib"} {
		if !o.responded[s] {
			t.Errorf("%s 给了候选,该算 responded", s)
		}
	}
	if o.usable["qq"] || !o.usable["netease"] || !o.usable["lrclib"] {
		t.Errorf("usable = %v, want 负分的 qq 不算、0 分的 lrclib 算", o.usable)
	}
	if !o.skipped["kugou"] || len(o.skipped) != 1 {
		t.Errorf("skipped = %v, want 只有 kugou", o.skipped)
	}
	if o.winner != "netease" {
		t.Errorf("winner = %q", o.winner)
	}
	for _, s := range o.enabled {
		if s == "migu" || s == "applemusic" || isPlayerLocalLyricSource(s) {
			t.Errorf("enabled 不该有 %s: %v", s, o.enabled)
		}
	}
	if len(o.enabled) != len(lyricSourceNames)-2 {
		t.Errorf("enabled = %v, want lyricSourceNames 去掉 migu、applemusic", o.enabled)
	}
}

func TestLyricSourceStatsCountsOnlyLiveLookups(t *testing.T) {
	live := map[string]bool{
		lyricsDecisionPathFirstResolve: true,
		lyricsDecisionPathRefill:       true,
		lyricsDecisionPathUpgrade:      true,
	}
	for _, p := range lyricsDecisionPaths() {
		for _, playing := range []bool{true, false} {
			want := live[p] && (playing || p != lyricsDecisionPathRefill)
			if got := lyricSourceStatsCounts(p, playing); got != want {
				t.Errorf("lyricSourceStatsCounts(%q, playing=%v) = %v, want %v", p, playing, got, want)
			}
		}
	}
}

// 后台补空(不是在播那首的 refill)不进各源的计数和「连续没给」,只在源真给了词时记一次还活着;在播那首的照常计。
func TestLyricSourceStatsSkipsBackgroundRefill(t *testing.T) {
	prevFeatures := featuresSnapshot.Load()
	t.Cleanup(func() { featuresSnapshot.Store(prevFeatures) })
	setFeatures(featureFlags{})
	prevKey := enrichPlayingKey.Load()
	t.Cleanup(func() { enrichPlayingKey.Store(prevKey); lyricSourceStatsShared.Store(nil) })
	now := lyricSourceStatsTestToday
	s := loadLyricSourceStats(filepath.Join(t.TempDir(), "stats.json"), func() time.Time { return now })
	lyricSourceStatsShared.Store(s)
	key := enrichKey("Prince", "Kiss", "")
	enrichPlayingKey.Store(&key)
	refill := func(title string) {
		noteLyricSourceDecision(&lyricsDecision{Path: lyricsDecisionPathRefill, entryKey: enrichKey("Prince", title, ""), QueryArtist: "Prince", QueryTitle: title,
			statsAsked: []string{"qq", "kugou", "kuwo", "migu"}, SourcesResponded: []string{"qq", "kugou", "kuwo"},
			Candidates: []lyricsDecisionCandidate{{Source: "qq", Score: 900}, {Source: "kugou", Score: 800}, {Source: "kuwo", Score: 700}}})
	}
	refill("Obscure")
	if len(s.data.Days) != 0 || len(s.data.Recent["migu"]) != 0 {
		t.Errorf("后台补空不计数、不给 migu 记一次没给: days=%v migu=%v", s.data.Days, s.data.Recent["migu"])
	}
	if r := s.data.Recent["qq"]; len(r) != 1 || !r[0].Hit {
		t.Errorf("给了词的源记一次还活着: %v", r)
	}
	refill("Kiss")
	if d := s.today(); d.Rounds != 1 || d.Sources["migu"].PeerRounds != 1 || len(s.data.Recent["migu"]) != 1 {
		t.Errorf("在播那首的补空照常计: %+v", d)
	}
}

// 「曲库里有这首、没有歌词」的占位不算给了候选:不进这个源的给出率,也不给别的源凑「另有两家给了」。
func TestLyricSourceOutcomeIgnoresNoLyricsPlaceholder(t *testing.T) {
	d := &lyricsDecision{
		SourcesResponded: []string{"netease", "qq", "lrclib"},
		statsAsked:       []string{"netease", "qq", "kugou", "lrclib"},
		Candidates: []lyricsDecisionCandidate{
			{Source: "netease", Score: -1, TrackFoundNoLyrics: true},
			{Source: "qq", Score: 500}, {Source: "qq", Score: -1, TrackFoundNoLyrics: true},
			{Source: "lrclib", Score: -1},
		},
	}
	o := lyricSourceOutcomeFromDecision(d, allLyricSourcesOn, allLyricSourcesOn, nil)
	if o.responded["netease"] || !o.responded["qq"] || !o.responded["lrclib"] || !slices.Contains(o.enabled, "netease") {
		t.Errorf("responded = %v, enabled = %v", o.responded, o.enabled)
	}
	d.Candidates[1] = lyricsDecisionCandidate{Source: "qq", Score: -1, TrackFoundNoLyrics: true}
	o = lyricSourceOutcomeFromDecision(d, allLyricSourcesOn, allLyricSourcesOn, nil)
	if lyricSourcePeerRound(o, "kugou") {
		t.Error("两家都只给了占位,不该算酷狗该给没给的一轮")
	}
	d.statsAsked = []string{"kugou"}
	if o = lyricSourceOutcomeFromDecision(d, allLyricSourcesOn, allLyricSourcesOn, nil); !slices.Contains(o.enabled, "netease") {
		t.Error("给了占位的源一定问过")
	}
}

// 混着后台补空记的旧日子、旧逐轮记录不拿来判:换口径那几天既不沿用旧数据报异常,也不拿虚高的旧基线比新窗口。
func TestLyricSourceStatsIgnoresPrePlayedData(t *testing.T) {
	spec := map[int]map[string]lyricSourceDayCounts{}
	lyricSourceTestRange(spec, 3, 16, "kugou", lyricSourceTestPeers(0, 0, 60, 54))
	lyricSourceTestRange(spec, 0, 2, "kugou", lyricSourceTestPeers(0, 0, 100, 2))
	quality := lyricSourceTestPeers(0, 0, 60, 54)
	quality.QualityResponded, quality.QualityUsable = 60, 54
	lyricSourceTestRange(spec, 3, 16, "qq", quality)
	quality.QualityUsable = 3
	lyricSourceTestRange(spec, 0, 2, "qq", quality)
	alert := func(oldFrom int, src string) string {
		days := lyricSourceTestClassDays(spec)
		for ago := range spec {
			d := days[lyricSourceStatsTestToday.AddDate(0, 0, -ago).Format(lyricSourceStatsDayLayout)]
			d.ArtistCapped, d.Played = true, ago < oldFrom
		}
		return lyricSourceSummaryOf(t, summarizeLyricSourceStats(days, nil, lyricSourceStatsTestToday, allLyricSourcesOn), src).Alert
	}
	for src, want := range map[string]string{"kugou": lyricSourceAlertBarely, "qq": lyricSourceAlertDegraded} {
		if got := alert(99, src); got != want {
			t.Fatalf("全是新口径时 %s = %q, want %q", src, got, want)
		}
		if got := alert(0, src); got != "" {
			t.Errorf("窗口里都是旧口径, %s = %q, want 无", src, got)
		}
	}
	// 窗口是新口径、基线是旧口径:旧基线不能用来报「比平时少」。
	lyricSourceTestRange(spec, 0, 2, "kugou", lyricSourceTestPeers(0, 0, 100, 40))
	if got := alert(99, "kugou"); got != lyricSourceAlertBelowUsual {
		t.Fatalf("全是新口径时 kugou = %q, want below_usual", got)
	}
	if got := alert(3, "kugou"); got != "" {
		t.Errorf("基线是旧口径, kugou = %q, want 无", got)
	}

	streak := lyricSourceTestStreak(20, false, 100, "")
	for i := range streak {
		streak[i].At = int64(1000 + i)
	}
	recent := map[string][]lyricSourceRecentRound{"vibe": streak, "qq": streak[:3]}
	got := playedLyricSourceRecent(recent, 1010)
	if len(got["vibe"]) != 11 || got["vibe"][0].At != 1010 || got["qq"] != nil || len(recent["vibe"]) != 21 {
		t.Errorf("只留换口径之后的: %d 条 %v", len(got["vibe"]), got["qq"])
	}
	path := filepath.Join(t.TempDir(), "stats.json")
	now := lyricSourceStatsTestToday
	s := loadLyricSourceStats(path, func() time.Time { return now })
	since := now.Unix()
	s.save()
	now = now.Add(time.Hour)
	if s = loadLyricSourceStats(path, func() time.Time { return now }); s.data.RecentSince != since {
		t.Errorf("换口径的时刻只定一次: %d, want %d", s.data.RecentSince, since)
	}
}

func TestSummarizeLyricSourceStatsBarely(t *testing.T) {
	spec := map[int]map[string]lyricSourceDayCounts{}
	lyricSourceTestRange(spec, 0, 2, "kuwo", lyricSourceDayCounts{Asked: 25, Responded: 1, PeerRounds: 20, PeerHits: 1})
	// 窗口外的一天不进 3 天命中率。
	lyricSourceTestRange(spec, 3, 3, "kuwo", lyricSourceDayCounts{Asked: 100, PeerRounds: 100})
	lyricSourceTestRange(spec, 0, 2, "qq", lyricSourceDayCounts{Asked: 25, Responded: 18, PeerRounds: 20, PeerHits: 15})
	// 样本不够(3 天 45 轮)不判。
	lyricSourceTestRange(spec, 0, 2, "migu", lyricSourceDayCounts{Asked: 20, PeerRounds: 15})

	out := summarizeLyricSourceStats(lyricSourceTestDays(spec), nil, lyricSourceStatsTestToday, allLyricSourcesOn)
	kuwo := lyricSourceSummaryOf(t, out, "kuwo")
	if kuwo.Alert != lyricSourceAlertBarely || kuwo.PeerRate != 0.05 || kuwo.PeerRounds != 60 {
		t.Errorf("kuwo = %+v, want barely 0.05/60", kuwo)
	}
	if a := lyricSourceSummaryOf(t, out, "qq").Alert; a != "" {
		t.Errorf("qq alert = %q, want 无", a)
	}
	if a := lyricSourceSummaryOf(t, out, "migu").Alert; a != "" {
		t.Errorf("migu 样本不够,alert = %q, want 无", a)
	}
}

func TestSummarizeLyricSourceStatsBelowUsual(t *testing.T) {
	spec := map[int]map[string]lyricSourceDayCounts{}
	// deezer:只听西文歌,平时一半,这 3 天只剩四分之一 —— 同一类里真的少了。
	lyricSourceTestRange(spec, 3, 16, "deezer", lyricSourceTestPeers(40, 20, 0, 0))
	lyricSourceTestRange(spec, 0, 2, "deezer", lyricSourceTestPeers(40, 10, 0, 0))
	// lyricfind(决策 202 那次误报的形状):西文歌六成、中文歌两成,两类都没变,只是平时西文歌多、这 3 天中文歌多。
	// 不分类的话 3 天 24% 对基线 49%,会报;按这几天的语言比例,平时就该是 24%。
	lyricSourceTestRange(spec, 3, 16, "lyricfind", lyricSourceTestPeers(50, 30, 20, 4))
	lyricSourceTestRange(spec, 0, 2, "lyricfind", lyricSourceTestPeers(5, 3, 45, 9))
	// lrclib:西文歌真的少了(六成 → 两成);中文歌每天不到 20 轮、没有基线,只拿西文那一类比,照样报。
	lyricSourceTestRange(spec, 3, 16, "lrclib", lyricSourceTestPeers(50, 30, 10, 9))
	lyricSourceTestRange(spec, 0, 2, "lrclib", lyricSourceTestPeers(40, 8, 30, 0))
	// vibe:够格的基线天只有 6 天,不到 7 天没有基线可比。
	lyricSourceTestRange(spec, 3, 8, "vibe", lyricSourceTestPeers(40, 36, 0, 0))
	lyricSourceTestRange(spec, 0, 2, "vibe", lyricSourceTestPeers(40, 5, 0, 0))
	// applemusic:3 天只有 90 轮,不到「比平时少」要的 100 轮。
	lyricSourceTestRange(spec, 3, 16, "applemusic", lyricSourceTestPeers(40, 36, 0, 0))
	lyricSourceTestRange(spec, 0, 2, "applemusic", lyricSourceTestPeers(30, 6, 0, 0))
	// kuwo:平时就低(基线不到 20%),再低一点也不判「比平时少」。
	lyricSourceTestRange(spec, 3, 16, "kuwo", lyricSourceTestPeers(0, 0, 40, 6))
	lyricSourceTestRange(spec, 0, 2, "kuwo", lyricSourceTestPeers(0, 0, 40, 5))

	out := summarizeLyricSourceStats(lyricSourceTestClassDays(spec), nil, lyricSourceStatsTestToday, allLyricSourcesOn)
	deezer := lyricSourceSummaryOf(t, out, "deezer")
	if deezer.Alert != lyricSourceAlertBelowUsual || deezer.PeerRate != 0.25 || deezer.UsualRate != 0.5 || deezer.PeerRounds != 120 {
		t.Errorf("deezer = %+v, want below_usual 0.25 vs 0.5 / 120", deezer)
	}
	lrclib := lyricSourceSummaryOf(t, out, "lrclib")
	if lrclib.Alert != lyricSourceAlertBelowUsual || lrclib.PeerRate != 0.2 || lrclib.UsualRate != 0.6 || lrclib.PeerRounds != 120 {
		t.Errorf("lrclib = %+v, want below_usual 0.2 vs 0.6 / 120(没有基线的中文那类不算)", lrclib)
	}
	for _, src := range []string{"lyricfind", "vibe", "applemusic", "kuwo"} {
		if a := lyricSourceSummaryOf(t, out, src).Alert; a != "" {
			t.Errorf("%s alert = %q, want 无", src, a)
		}
	}

	// 窗口那几天是升级当天那种半路才分类的日子:按两类没法算,不判。
	out = summarizeLyricSourceStats(lyricSourceTestClassDays(spec, 0, 1, 2), nil, lyricSourceStatsTestToday, allLyricSourcesOn)
	if a := lyricSourceSummaryOf(t, out, "deezer").Alert; a != "" {
		t.Errorf("窗口没分类时 deezer alert = %q, want 无", a)
	}
	// 基线那几天没分类(升级之前的老数据):没有基线,不判。
	var old []int
	for ago := 3; ago <= 16; ago++ {
		old = append(old, ago)
	}
	out = summarizeLyricSourceStats(lyricSourceTestClassDays(spec, old...), nil, lyricSourceStatsTestToday, allLyricSourcesOn)
	if a := lyricSourceSummaryOf(t, out, "deezer").Alert; a != "" {
		t.Errorf("基线没分类时 deezer alert = %q, want 无", a)
	}
}

func TestSummarizeLyricSourceStatsCooling(t *testing.T) {
	withVibeInWesternPeers(t)
	spec := map[int]map[string]lyricSourceDayCounts{}
	// lyricfind:2 天里四分之三被跳过,跳闸原因是 5xx。命中率同时也够「几乎不给词」,冷却优先。
	lyricSourceTestRange(spec, 0, 1, "lyricfind", lyricSourceDayCounts{Asked: 5, Skipped: 15, PeerRounds: 30})
	lyricSourceTestRange(spec, 2, 2, "lyricfind", lyricSourceDayCounts{Asked: 20, PeerRounds: 20})
	spec[0]["lyricfind"] = lyricSourceDayCounts{Asked: 5, Skipped: 15, PeerRounds: 30, Trips: map[string]int{lyricSourceCooldownReasonServerError: 2}}
	// kugou:跳过四分之一,不算冷却。
	lyricSourceTestRange(spec, 0, 1, "kugou", lyricSourceDayCounts{Asked: 30, Skipped: 10})
	// deezer:2 天只有 12 轮,样本不够。
	lyricSourceTestRange(spec, 0, 1, "deezer", lyricSourceDayCounts{Asked: 1, Skipped: 5})
	// vibe:网络原因冷却,但只有它一个,仍然只说冷却。
	lyricSourceTestRange(spec, 0, 1, "vibe", lyricSourceDayCounts{Asked: 5, Skipped: 15, Trips: map[string]int{lyricSourceCooldownReasonNetwork: 3}})

	out := summarizeLyricSourceStats(lyricSourceTestDays(spec), nil, lyricSourceStatsTestToday, allLyricSourcesOn)
	lf := lyricSourceSummaryOf(t, out, "lyricfind")
	if lf.Alert != lyricSourceAlertCooling || lf.SkipRate != 0.75 || lf.PeerRate != 0 {
		t.Errorf("lyricfind = %+v, want cooling 0.75", lf)
	}
	if mx := lyricSourceSummaryOf(t, out, "vibe"); mx.Alert != lyricSourceAlertCooling || len(mx.NetworkPeers) != 0 {
		t.Errorf("vibe = %+v, want 只有自己网络冷却时报 cooling", mx)
	}
	for _, src := range []string{"kugou", "deezer"} {
		if a := lyricSourceSummaryOf(t, out, src).Alert; a != "" {
			t.Errorf("%s alert = %q, want 无", src, a)
		}
	}
}

func TestSummarizeLyricSourceStatsNetwork(t *testing.T) {
	withVibeInWesternPeers(t)
	spec := map[int]map[string]lyricSourceDayCounts{}
	network := map[string]int{lyricSourceCooldownReasonNetwork: 2}
	for _, src := range []string{"vibe", "lyricfind", "deezer"} {
		lyricSourceTestRange(spec, 0, 1, src, lyricSourceDayCounts{Asked: 2, Skipped: 20, Trips: network})
	}
	// 被限流冷却的照旧报 cooling,不并进网络那一组。
	lyricSourceTestRange(spec, 0, 1, "kugou", lyricSourceDayCounts{Asked: 2, Skipped: 20, Trips: map[string]int{lyricSourceCooldownReasonRateLimited: 3}})
	// 网络跳闸少于服务端错误:原因记在源自己身上。
	lyricSourceTestRange(spec, 0, 1, "lrclib", lyricSourceDayCounts{Asked: 2, Skipped: 20,
		Trips: map[string]int{lyricSourceCooldownReasonNetwork: 1, lyricSourceCooldownReasonServerError: 2}})

	out := summarizeLyricSourceStats(lyricSourceTestDays(spec), nil, lyricSourceStatsTestToday, allLyricSourcesOn)
	mx := lyricSourceSummaryOf(t, out, "vibe")
	if mx.Alert != lyricSourceAlertNetwork || !reflect.DeepEqual(mx.NetworkPeers, []string{"lyricfind", "deezer"}) {
		t.Errorf("vibe = %+v, want network 并列出 lyricfind/deezer", mx)
	}
	if dz := lyricSourceSummaryOf(t, out, "deezer"); dz.Alert != lyricSourceAlertNetwork || !reflect.DeepEqual(dz.NetworkPeers, []string{"lyricfind", "vibe"}) {
		t.Errorf("deezer = %+v", dz)
	}
	for _, src := range []string{"kugou", "lrclib"} {
		if s := lyricSourceSummaryOf(t, out, src); s.Alert != lyricSourceAlertCooling || len(s.NetworkPeers) != 0 {
			t.Errorf("%s = %+v, want cooling", src, s)
		}
	}
}

func TestSummarizeLyricSourceStatsSevenDayTotals(t *testing.T) {
	spec := map[int]map[string]lyricSourceDayCounts{}
	lyricSourceTestRange(spec, 0, 6, "netease", lyricSourceDayCounts{Asked: 10, Skipped: 2, Responded: 8, Won: 4})
	lyricSourceTestRange(spec, 7, 7, "netease", lyricSourceDayCounts{Asked: 100, Responded: 100, Won: 100})

	out := summarizeLyricSourceStats(lyricSourceTestDays(spec), nil, lyricSourceStatsTestToday, func(s string) bool { return s != "migu" })
	if len(out) != len(lyricSourceNames) {
		t.Fatalf("摘要 %d 条,want 每个源一条(%d)", len(out), len(lyricSourceNames))
	}
	ne := lyricSourceSummaryOf(t, out, "netease")
	if ne.Rounds != 84 || ne.Responded != 56 || ne.Won != 28 || !ne.Enabled {
		t.Errorf("netease = %+v, want 近 7 天 84/56/28", ne)
	}
	if lyricSourceSummaryOf(t, out, "migu").Enabled {
		t.Error("migu 关着,Enabled 该是 false")
	}
}

func TestLyricSourceClassBaselineMedian(t *testing.T) {
	keys := lyricSourceDayKeys(lyricSourceStatsTestToday, 3, lyricSourceBaselineDays)
	build := func(otherHits ...int) map[string]*lyricSourceStatsDay {
		spec := map[int]map[string]lyricSourceDayCounts{}
		for i, hits := range otherHits {
			// 中文那类每天 20 轮给 5 次,够格;西文那类按参数给。
			lyricSourceTestRange(spec, 3+i, 3+i, "qq", lyricSourceTestPeers(50, hits, 20, 5))
		}
		// 一类样本不到 20 轮的那天,那一类不算数。
		lyricSourceTestRange(spec, 16, 16, "qq", lyricSourceTestPeers(19, 0, 19, 0))
		return lyricSourceTestClassDays(spec)
	}
	usual, have := lyricSourceClassBaseline(build(10, 30, 20, 40, 15, 25, 35), "qq", keys)
	if !have[lyricSourceClassOther] || usual[lyricSourceClassOther] != 0.5 {
		t.Errorf("奇数天中位数 = %v %v, want 0.5", usual, have)
	}
	if !have[lyricSourceClassCJK] || usual[lyricSourceClassCJK] != 0.25 {
		t.Errorf("中文那类 = %v %v, want 0.25", usual, have)
	}
	if usual, have := lyricSourceClassBaseline(build(10, 30, 20, 40, 15, 25, 35, 45), "qq", keys); !have[lyricSourceClassOther] || usual[lyricSourceClassOther] != 0.55 {
		t.Errorf("偶数天中位数 = %v %v, want 0.55", usual, have)
	}
	if _, have := lyricSourceClassBaseline(build(10, 30, 20, 40, 15, 25), "qq", keys); have[lyricSourceClassOther] || have[lyricSourceClassCJK] {
		t.Error("够格的只有 6 天,不该有基线")
	}
	// 没分类的日子(升级之前的老数据)不算数。
	days := build(10, 30, 20, 40, 15, 25, 35)
	for _, d := range days {
		d.Classes = false
	}
	if _, have := lyricSourceClassBaseline(days, "qq", keys); have[lyricSourceClassOther] {
		t.Error("没分类的日子不该进基线")
	}
}

// 逐轮记录:只记同类条件成立的轮和它给了的轮;被跳过的带上原因;每个源只留最近 lyricSourceRecentKeep 条。
func TestAddLyricSourceRecent(t *testing.T) {
	withVibeInWesternPeers(t)
	recent := map[string][]lyricSourceRecentRound{}
	at := lyricSourceStatsTestToday
	addLyricSourceRecent(recent, lyricSourceRoundOutcome{
		enabled:    []string{"netease", "qq", "kugou", "lrclib", "vibe", "lyricfind", "deezer", "amll"},
		skipped:    map[string]bool{"lyricfind": true, "deezer": true},
		skipReason: map[string]string{"lyricfind": lyricSourceCooldownReasonBlocked},
		responded:  map[string]bool{"netease": true, "lrclib": true, "vibe": true, "amll": true},
		cjk:        true,
		artist:     7,
	}, at)
	want := map[string]lyricSourceRecentRound{
		// 同类只有它自己给了,也记:说明它还活着。
		"netease": {At: at.Unix(), Hit: true, CJK: true, Artist: 7},
		"lrclib":  {At: at.Unix(), Hit: true, CJK: true, Artist: 7},
		// 同类两家给了、它没给。
		"lyricfind": {At: at.Unix(), Skip: lyricSourceCooldownReasonBlocked, CJK: true, Artist: 7},
		// 被跳过却说不出原因(冷却刚好到期)。
		"deezer": {At: at.Unix(), Skip: lyricSourceSkipReasonUnknown, CJK: true, Artist: 7},
		"vibe":   {At: at.Unix(), Hit: true, CJK: true, Artist: 7},
	}
	if len(recent) != len(want) {
		t.Fatalf("记了 %d 个源,want %d(qq、kugou 同类不到两家又没给,amll 不进组): %v", len(recent), len(want), recent)
	}
	for src, w := range want {
		if got := recent[src]; len(got) != 1 || got[0] != w {
			t.Errorf("%s = %+v, want %+v", src, got, w)
		}
	}

	for i := range lyricSourceRecentKeep + 5 {
		addLyricSourceRecent(recent, lyricSourceRoundOutcome{
			enabled:   []string{"lrclib"},
			responded: map[string]bool{"lrclib": true},
		}, at.Add(time.Duration(i+1)*time.Minute))
	}
	if got := recent["lrclib"]; len(got) != lyricSourceRecentKeep || got[len(got)-1].At != at.Add(time.Duration(lyricSourceRecentKeep+5)*time.Minute).Unix() {
		t.Errorf("lrclib 留了 %d 条,want 最近 %d 条", len(got), lyricSourceRecentKeep)
	}
}

// 连续一段:从最新往回数到它上一次给出为止;每位歌手只算一次;被拦下的单独数;没有基线的那一类不加。
func TestLyricSourceStreakOf(t *testing.T) {
	recent := []lyricSourceRecentRound{
		{Artist: 9},            // 再往前的不看
		{Hit: true, Artist: 1}, // 上一次给出
		{Artist: 2, CJK: true}, // 中文那类
		{Artist: 2, CJK: true}, // 同一位歌手,不再加
		{Skip: lyricSourceCooldownReasonBlocked, Artist: 3},
		{Skip: lyricSourceCooldownReasonNetwork, Artist: 4},
		{Artist: 5}, // 西文那类
	}
	var usual [lyricSourceClassCount]float64
	var have [lyricSourceClassCount]bool
	usual[lyricSourceClassOther], have[lyricSourceClassOther] = 0.5, true
	usual[lyricSourceClassCJK], have[lyricSourceClassCJK] = 0.25, true
	if st := lyricSourceStreakOf(recent, usual, have); st.rounds != 5 || st.blocked != 1 || st.expected != 0.75 {
		t.Errorf("streak = %+v, want 5 轮、拦下 1 轮、本该 0.75 次", st)
	}
	have[lyricSourceClassCJK] = false
	if st := lyricSourceStreakOf(recent, usual, have); st.expected != 0.5 {
		t.Errorf("中文那类没有基线时 expected = %v, want 只加西文那位 0.5", st.expected)
	}
	if st := lyricSourceStreakOf(append(recent, lyricSourceRecentRound{Hit: true}), usual, have); st.rounds != 0 {
		t.Errorf("最新一轮给了,streak = %+v, want 空", st)
	}
}

// lyricSourceTestStreak:先给出一次,再接 n 轮没给(每轮一位不同的歌手,从 firstArtist 起编号)。
func lyricSourceTestStreak(n int, cjk bool, firstArtist uint32, skip string) []lyricSourceRecentRound {
	out := []lyricSourceRecentRound{{Hit: true}}
	for i := range n {
		out = append(out, lyricSourceRecentRound{CJK: cjk, Artist: firstArtist + uint32(i), Skip: skip})
	}
	return out
}

func TestSummarizeLyricSourceStatsStopped(t *testing.T) {
	withVibeInWesternPeers(t)
	spec := map[int]map[string]lyricSourceDayCounts{}
	for _, src := range []string{"vibe", "lyricfind", "deezer", "applemusic"} {
		// 西文歌平时九成(lyricfind 六成)、中文歌平时两成。
		hits := 36
		if src == "lyricfind" {
			hits = 24
		}
		lyricSourceTestRange(spec, 3, 16, src, lyricSourceTestPeers(40, hits, 20, 4))
	}
	// vibe 这 3 天同时也够「几乎不给词」,「突然不给了」排在前面。
	lyricSourceTestRange(spec, 0, 2, "vibe", lyricSourceTestPeers(20, 1, 0, 0))
	// qq:2 天里大半被熔断跳过(5xx),冷却排在「突然不给了」前面。
	lyricSourceTestRange(spec, 0, 1, "qq", lyricSourceDayCounts{Asked: 5, Skipped: 15, Trips: map[string]int{lyricSourceCooldownReasonServerError: 2}})
	days := lyricSourceTestClassDays(spec)
	recent := map[string][]lyricSourceRecentRound{
		// 20 位不同的歌手、平时九成:本该给 18 次,一次都没给。
		"vibe": lyricSourceTestStreak(20, false, 100, ""),
		// 中文歌 30 位、平时两成:本该给 6 次,不到 12 次,说明不了什么。
		"lyricfind": lyricSourceTestStreak(30, true, 100, ""),
		// 40 轮,但都是同 3 位歌手(整张专辑预取):本该给 2.7 次。
		"deezer": func() []lyricSourceRecentRound {
			out := []lyricSourceRecentRound{{Hit: true}}
			for i := range 40 {
				out = append(out, lyricSourceRecentRound{Artist: uint32(100 + i%3)})
			}
			return out
		}(),
		// 19 轮,不到 20 轮。
		"applemusic": lyricSourceTestStreak(19, false, 100, ""),
		// lrclib 没有基线(没有统计天):本该给 0 次。
		"lrclib": lyricSourceTestStreak(40, false, 100, ""),
		"qq":     lyricSourceTestStreak(40, true, 100, ""),
	}
	out := summarizeLyricSourceStats(days, recent, lyricSourceStatsTestToday, allLyricSourcesOn)
	mx := lyricSourceSummaryOf(t, out, "vibe")
	if mx.Alert != lyricSourceAlertStopped || mx.Streak != 20 || mx.ExpectedHits != 18 {
		t.Errorf("vibe = %+v, want stopped 20 轮、本该 18 次", mx)
	}
	if qq := lyricSourceSummaryOf(t, out, "qq"); qq.Alert != lyricSourceAlertCooling {
		t.Errorf("qq = %+v, want cooling 排在前面", qq)
	}
	for _, src := range []string{"lyricfind", "deezer", "applemusic", "lrclib"} {
		if a := lyricSourceSummaryOf(t, out, src).Alert; a != "" {
			t.Errorf("%s alert = %q, want 无", src, a)
		}
	}
}

// 补搜成批查冷门歌,一个源连着几十轮都没有;同一时间整首歌重搜那条路径上它照样给词,就不是「突然不给了」。
func TestLyricSourceAliveOnUncountedPathsBreaksStreak(t *testing.T) {
	withVibeInWesternPeers(t)
	t.Setenv("LYRIMUSE_CONFIG_DIR", t.TempDir())
	prevFeatures := featuresSnapshot.Load()
	t.Cleanup(func() { featuresSnapshot.Store(prevFeatures) })
	setFeatures(featureFlags{})
	t.Cleanup(func() { lyricSourceStatsShared.Store(nil) })
	now := lyricSourceStatsTestToday
	spec := map[int]map[string]lyricSourceDayCounts{}
	lyricSourceTestRange(spec, 3, 16, "vibe", lyricSourceTestPeers(40, 36, 20, 4))
	days := lyricSourceTestClassDays(spec)
	// run:先连着 20 位歌手没给,再来一轮 d,算 vibe 的判定。
	run := func(d *lyricsDecision) (string, *lyricSourceStats) {
		s := loadLyricSourceStats(filepath.Join(t.TempDir(), "stats.json"), func() time.Time { return now })
		s.data.Recent["vibe"] = lyricSourceTestStreak(20, false, 100, "")
		lyricSourceStatsShared.Store(s)
		noteLyricSourceDecision(d)
		out := summarizeLyricSourceStats(days, s.data.Recent, now, allLyricSourcesOn)
		return lyricSourceSummaryOf(t, out, "vibe").Alert, s
	}
	round := func(path string, asked, responded []string) *lyricsDecision {
		return &lyricsDecision{Path: path, QueryArtist: "Prince", QueryTitle: "Kiss", statsAsked: asked, SourcesResponded: responded}
	}
	vibe, qq := []string{"vibe"}, []string{"qq"}
	for _, path := range []string{lyricsDecisionPathSongEntityShare, lyricsDecisionPathManualRematch} {
		alert, s := run(round(path, vibe, vibe))
		if alert != "" {
			t.Errorf("%s 上它刚给过词, alert = %q, want 无", path, alert)
		}
		if len(s.data.Days) != 0 {
			t.Errorf("%s 不进各源的计数: %+v", path, s.data.Days)
		}
		// 接着再给一次不重复记。
		n := len(s.data.Recent["vibe"])
		noteLyricSourceDecision(round(path, vibe, vibe))
		if got := len(s.data.Recent["vibe"]); got != n {
			t.Errorf("末尾已经是命中, 又记了一条: %d -> %d", n, got)
		}
	}
	test := round(lyricsDecisionPathSongEntityShare, vibe, vibe)
	test.QueryArtist = "Lyrimuse测试 甲"
	off := round(lyricsDecisionPathSongEntityShare, vibe, vibe)
	off.skipStats = true
	for name, d := range map[string]*lyricsDecision{
		"问了、没给":        round(lyricsDecisionPathSongEntityShare, vibe, qq),
		"没问它(候选是存下来的)": round(lyricsDecisionPathSongEntityShare, qq, vibe),
		"不知道问了谁":       round(lyricsDecisionPathSongEntityShare, nil, vibe),
		"不现查的路径":       round(lyricsDecisionPathRescore, vibe, vibe),
		"测试曲":          test,
		"取消的那一轮":       off,
	} {
		alert, s := run(d)
		if alert != lyricSourceAlertStopped || len(s.data.Recent["vibe"]) != len(lyricSourceTestStreak(20, false, 100, "")) {
			t.Errorf("%s: alert = %q、逐轮 %d 条, want 照旧报 stopped、不多记", name, alert, len(s.data.Recent["vibe"]))
		}
	}
}

func TestAddLyricSourceAliveKeepsWindow(t *testing.T) {
	recent := map[string][]lyricSourceRecentRound{"qq": lyricSourceTestStreak(lyricSourceRecentKeep, true, 100, "")}
	at := lyricSourceStatsTestToday
	addLyricSourceAlive(recent, lyricSourceRoundOutcome{enabled: []string{"qq", "kuwo"}, responded: map[string]bool{"qq": true, "kuwo": true},
		skipped: map[string]bool{"kuwo": true}, cjk: true, artist: 7}, at)
	list := recent["qq"]
	if len(list) != lyricSourceRecentKeep || list[len(list)-1] != (lyricSourceRecentRound{At: at.Unix(), Hit: true, CJK: true, Artist: 7}) {
		t.Errorf("qq 末尾 = %+v (%d 条)", list[len(list)-1], len(list))
	}
	if len(recent["kuwo"]) != 0 {
		t.Errorf("跳过它的那一轮不算它给了: %+v", recent["kuwo"])
	}
}

func TestSummarizeLyricSourceStatsBlocked(t *testing.T) {
	withVibeInWesternPeers(t)
	spec := map[int]map[string]lyricSourceDayCounts{}
	// lyricfind:2 天里大半被跳过,其中大半是被反爬拦下。
	lyricSourceTestRange(spec, 0, 1, "lyricfind", lyricSourceDayCounts{Asked: 5, Skipped: 15, SkippedBlocked: 12, Trips: map[string]int{lyricSourceCooldownReasonBlocked: 1}})
	// kugou:2 天里大半被跳过,拦下的不到一半:照旧报冷却。
	lyricSourceTestRange(spec, 0, 1, "kugou", lyricSourceDayCounts{Asked: 5, Skipped: 15, SkippedBlocked: 5})
	days := lyricSourceTestClassDays(spec)
	mixed := lyricSourceTestStreak(5, false, 100, "")
	mixed = append(mixed, lyricSourceTestStreak(20, false, 200, lyricSourceCooldownReasonBlocked)[1:]...)
	recent := map[string][]lyricSourceRecentRound{
		// 按天还看不出来(今天才开始被拦),最近 25 轮里 20 轮是被拦下跳过的。
		"vibe": mixed,
		// 最近 25 轮里 20 轮因为连不上被跳过:不是被拦,也没有基线说它本该给多少,不报。
		"deezer": append(lyricSourceTestStreak(5, false, 100, ""), lyricSourceTestStreak(20, false, 200, lyricSourceCooldownReasonNetwork)[1:]...),
	}
	out := summarizeLyricSourceStats(days, recent, lyricSourceStatsTestToday, allLyricSourcesOn)
	if mx := lyricSourceSummaryOf(t, out, "vibe"); mx.Alert != lyricSourceAlertBlocked || mx.Streak != 25 || mx.BlockedRounds != 20 {
		t.Errorf("vibe = %+v, want blocked 25 轮里 20 轮被拦", mx)
	}
	if lf := lyricSourceSummaryOf(t, out, "lyricfind"); lf.Alert != lyricSourceAlertBlocked || lf.BlockedRounds != 24 || lf.SkipRate != 0.75 {
		t.Errorf("lyricfind = %+v, want blocked(按 2 天)24 轮", lf)
	}
	if kg := lyricSourceSummaryOf(t, out, "kugou"); kg.Alert != lyricSourceAlertCooling {
		t.Errorf("kugou = %+v, want cooling", kg)
	}
	if a := lyricSourceSummaryOf(t, out, "deezer").Alert; a != "" {
		t.Errorf("deezer alert = %q, want 无", a)
	}

	// lyricfind 已经恢复(最近记下的那一轮给了):2 天窗口里的跳过还没滚出去,也不再报「已暂停」。
	recent["lyricfind"] = []lyricSourceRecentRound{{Skip: lyricSourceCooldownReasonBlocked}, {Hit: true}}
	// kugou 不是被拦的,照旧按 2 天报冷却(这条规则只管被拦)。
	recent["kugou"] = []lyricSourceRecentRound{{Hit: true}}
	out = summarizeLyricSourceStats(days, recent, lyricSourceStatsTestToday, allLyricSourcesOn)
	if a := lyricSourceSummaryOf(t, out, "lyricfind").Alert; a != "" {
		t.Errorf("恢复之后 lyricfind alert = %q, want 无", a)
	}
	if a := lyricSourceSummaryOf(t, out, "kugou").Alert; a != lyricSourceAlertCooling {
		t.Errorf("kugou alert = %q, want cooling", a)
	}
}

func TestPruneLyricSourceRecent(t *testing.T) {
	now := lyricSourceStatsTestToday
	old, fresh := now.Add(-8*24*time.Hour).Unix(), now.Add(-time.Hour).Unix()
	recent := map[string][]lyricSourceRecentRound{
		"lrclib":  {{At: old}, {At: fresh, Hit: true}},
		"deezer":  {{At: old}},
		"netease": {{At: fresh}},
	}
	pruneLyricSourceRecent(recent, now, lyricSourceRecentMaxAge)
	if got := recent["lrclib"]; len(got) != 1 || got[0].At != fresh {
		t.Errorf("lrclib = %+v, want 只留一小时前那条", got)
	}
	if _, ok := recent["deezer"]; ok {
		t.Error("deezer 全过期了,整个删掉")
	}
	if len(recent["netease"]) != 1 {
		t.Error("netease 没过期,不动")
	}
}

func TestPruneLyricSourceStatsKeepsRecentDays(t *testing.T) {
	days := lyricSourceTestDays(map[int]map[string]lyricSourceDayCounts{0: {}, 59: {}, 60: {}, 200: {}})
	pruneLyricSourceStats(days, lyricSourceStatsTestToday, 60)
	keep := map[string]bool{
		lyricSourceStatsTestToday.Format(lyricSourceStatsDayLayout):                    true,
		lyricSourceStatsTestToday.AddDate(0, 0, -59).Format(lyricSourceStatsDayLayout): true,
	}
	if len(days) != len(keep) {
		t.Fatalf("剩 %d 天,want %d", len(days), len(keep))
	}
	for k := range days {
		if !keep[k] {
			t.Errorf("%s 该删", k)
		}
	}
}

func TestLyricSourceStatsRecordsAndPersists(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("LYRIMUSE_CONFIG_DIR", dir)
	prevFeatures := featuresSnapshot.Load()
	t.Cleanup(func() { featuresSnapshot.Store(prevFeatures) })
	setFeatures(featureFlags{})
	t.Cleanup(func() { lyricSourceStatsShared.Store(nil) })

	// 没有常驻进程那一份时(一次性子命令)什么都不记。
	noteLyricSourceDecision(&lyricsDecision{Path: lyricsDecisionPathFirstResolve, Winner: "netease"})
	noteLyricSourceTrip("lyricfind", lyricSourceCooldownReasonServerError)

	now := lyricSourceStatsTestToday
	path := filepath.Join(dir, lyricSourceStatsFileName)
	s := loadLyricSourceStats(path, func() time.Time { return now })
	lyricSourceStatsShared.Store(s)
	noteLyricSourceDecision(&lyricsDecision{
		Path:       lyricsDecisionPathFirstResolve,
		Candidates: []lyricsDecisionCandidate{{Source: "netease", Score: 300}},
		Winner:     "netease",
	})
	noteLyricSourceDecision(&lyricsDecision{Path: lyricsDecisionPathRescore, Winner: "qq"})
	noteLyricSourceDecision(nil)
	noteLyricSourceTrip("lyricfind", lyricSourceCooldownReasonServerError)
	s.save()

	f := readLyricSourceStatsFile()
	if f == nil {
		t.Fatal("没写出统计文件")
	}
	day := f.Days[now.Format(lyricSourceStatsDayLayout)]
	if f.UpdatedAt != now.Unix() || day == nil || day.Rounds != 1 {
		t.Fatalf("updated_at=%d day=%+v, want 只记了现查那一轮", f.UpdatedAt, day)
	}
	if c := day.Sources["netease"]; c == nil || c.Won != 1 || c.Usable != 1 {
		t.Errorf("netease = %+v", c)
	}
	if c := day.Sources["lyricfind"]; c == nil || c.Trips[lyricSourceCooldownReasonServerError] != 1 || c.Asked != 1 {
		t.Errorf("lyricfind = %+v, want 问过一次、记了一次 5xx 跳闸", c)
	}
	if day.Sources["applemusic"] != nil {
		t.Error("没连 Apple Music 账号时不该数它")
	}
	if ne := lyricSourceSummaryOf(t, f.Summary, "netease"); ne.Rounds != 1 || ne.Won != 1 {
		t.Errorf("摘要 netease = %+v", ne)
	}
	if !day.Classes {
		t.Error("新开的一天该从第一轮起就分两类记")
	}
	if got := f.Recent["netease"]; len(got) != 1 || !got[0].Hit || got[0].At != now.Unix() {
		t.Errorf("逐轮记录 netease = %+v, want 记下它给了的那一轮", got)
	}

	// 读回来接着记。
	again := loadLyricSourceStats(path, func() time.Time { return now })
	if again.data.Days[now.Format(lyricSourceStatsDayLayout)].Rounds != 1 || len(again.data.Recent["netease"]) != 1 {
		t.Error("读回之后丢了当天的计数或逐轮记录")
	}

	// 升级那天:旧版本开的这一天没分类,接着记也不补标记(当天前半段没分过)。
	legacy := `{"updated_at":1,"days":{"` + now.Format(lyricSourceStatsDayLayout) + `":{"rounds":5,"sources":{}}}}`
	if err := os.WriteFile(path, []byte(legacy), 0o644); err != nil {
		t.Fatal(err)
	}
	upgraded := loadLyricSourceStats(path, func() time.Time { return now })
	lyricSourceStatsShared.Store(upgraded)
	noteLyricSourceDecision(&lyricsDecision{Path: lyricsDecisionPathFirstResolve, Winner: "netease"})
	if d := upgraded.data.Days[now.Format(lyricSourceStatsDayLayout)]; d.Rounds != 6 || d.Classes {
		t.Errorf("升级那天 = %+v, want 接着记、不带分类标记", d)
	}
	if err := os.WriteFile(path, []byte("{"), 0o644); err != nil {
		t.Fatal(err)
	}
	if broken := loadLyricSourceStats(path, func() time.Time { return now }); broken.data.Days == nil || len(broken.data.Days) != 0 {
		t.Errorf("坏文件该从头记,得到 %+v", broken.data.Days)
	}
}

// 常驻进程的起停:启动时清掉上一个进程写到一半留下的临时文件(只清这份统计的、一分钟以前的),退出前等
// 定时落盘停下再写最后一次 —— 原来最后一次没人等,main 退出时写到一半的临时文件就留在配置目录里。
func TestStartStopLyricSourceStatsFlushesAndSweepsTemps(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("LYRIMUSE_CONFIG_DIR", dir)
	prevFeatures := featuresSnapshot.Load()
	t.Cleanup(func() { featuresSnapshot.Store(prevFeatures) })
	setFeatures(featureFlags{})
	t.Cleanup(func() { lyricSourceStatsShared.Store(nil) })

	path := filepath.Join(dir, lyricSourceStatsFileName)
	stale, fresh := path+".tmp.111", path+".tmp.222"
	other := filepath.Join(dir, "lyrimuse-enrich-cache.json.tmp.333")
	for _, p := range []string{stale, fresh, other} {
		if err := os.WriteFile(p, nil, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	past := time.Now().Add(-2 * time.Minute)
	for _, p := range []string{stale, other} {
		if err := os.Chtimes(p, past, past); err != nil {
			t.Fatal(err)
		}
	}

	startLyricSourceStats(context.Background())
	if _, err := os.Stat(stale); !os.IsNotExist(err) {
		t.Error("一分钟以前的统计临时文件该清掉")
	}
	for _, p := range []string{fresh, other} {
		if _, err := os.Stat(p); err != nil {
			t.Errorf("%s 不该动: %v", filepath.Base(p), err)
		}
	}

	noteLyricSourceDecision(&lyricsDecision{
		Path:       lyricsDecisionPathFirstResolve,
		Candidates: []lyricsDecisionCandidate{{Source: "netease", Score: 300}},
		Winner:     "netease",
	})
	stopLyricSourceStats()
	f := readLyricSourceStatsFile()
	if f == nil {
		t.Fatal("没写出统计文件")
	}
	if day := f.Days[time.Now().Format(lyricSourceStatsDayLayout)]; day == nil || day.Rounds != 1 {
		t.Errorf("今天 = %+v, want 退出前写下刚记的那一轮", day)
	}
	if left, _ := filepath.Glob(path + ".tmp.*"); len(left) != 1 || left[0] != fresh {
		t.Errorf("剩下的临时文件 = %v, want 只有刚才那份新的", left)
	}
	// 没在常驻进程里(没起过)时是空操作。
	lyricSourceStatsShared.Store(nil)
	stopLyricSourceStats()
}

func TestLyricSourceStatsSaveIfNeeded(t *testing.T) {
	now := lyricSourceStatsTestToday
	path := filepath.Join(t.TempDir(), lyricSourceStatsFileName)
	s := loadLyricSourceStats(path, func() time.Time { return now })
	s.lastSave = now
	s.saveIfNeeded()
	if _, err := os.Stat(path); err == nil {
		t.Fatal("没有新数据、离上次落盘不到一小时,不该写")
	}
	now = now.Add(lyricSourceStatsRefreshAge)
	s.saveIfNeeded()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("满一小时该重写一次(摘要跟着日期滚动): %v", err)
	}
	var f lyricSourceStatsFile
	if json.Unmarshal(b, &f) != nil || f.UpdatedAt != now.Unix() {
		t.Errorf("updated_at = %d, want %d", f.UpdatedAt, now.Unix())
	}
}

func TestLyricSourceStatsHealthItems(t *testing.T) {
	now := lyricSourceStatsTestToday
	if items := lyricSourceStatsHealthItems(nil, now); len(items) != 1 || items[0].Status != healthWarn {
		t.Fatalf("没有统计文件时 = %+v, want 一条 warn", items)
	}
	empty := &lyricSourceStatsFile{UpdatedAt: now.Unix(), Summary: []lyricSourceStatsSummary{{Source: "netease", Enabled: true}}}
	if items := lyricSourceStatsHealthItems(empty, now); len(items) != 1 || items[0].Status != healthOK || !strings.Contains(items[0].Detail, "还没有现查记录") {
		t.Errorf("有文件、近 7 天一次都没问过 = %+v, want 一条 ok 说还没有记录", items)
	}
	f := &lyricSourceStatsFile{
		UpdatedAt: now.Add(-time.Hour).Unix(),
		Summary: []lyricSourceStatsSummary{
			{Source: "netease", Enabled: true, Rounds: 100, Responded: 80, Won: 50},
			{Source: "kuwo", Enabled: true, Rounds: 90, Responded: 4, Alert: lyricSourceAlertBarely, PeerRate: 0.05, PeerRounds: 60},
			{Source: "vibe", Enabled: true, Rounds: 40, Responded: 2, Alert: lyricSourceAlertNetwork, SkipRate: 0.9, NetworkPeers: []string{"lyricfind", "deezer"}},
			// 关着的源、没问过的源都不列。
			{Source: "migu", Enabled: false, Rounds: 30, Alert: lyricSourceAlertBarely},
			{Source: "applemusic", Enabled: true},
		},
	}
	items := lyricSourceStatsHealthItems(f, now)
	if len(items) != 3 {
		t.Fatalf("items = %+v, want 一条总览 + kuwo、vibe 各一条", items)
	}
	head := items[0]
	if head.Status != healthOK || !strings.Contains(head.Detail, "netease 80%/50%(100)") || strings.Contains(head.Detail, "migu") || strings.Contains(head.Detail, "applemusic") {
		t.Errorf("总览 = %+v", head)
	}
	if items[1].Status != healthWarn || !strings.Contains(items[1].Name, "kuwo") || !strings.Contains(items[1].Detail, "60 次查询里,它只在 5%") {
		t.Errorf("kuwo = %+v", items[1])
	}
	if !strings.Contains(items[2].Detail, "90%") || !strings.Contains(items[2].Detail, "lyricfind/deezer") {
		t.Errorf("vibe = %+v", items[2])
	}
	details := map[string]lyricSourceStatsSummary{
		"按这几天的语种构成平时约 49%": {Alert: lyricSourceAlertBelowUsual, PeerRounds: 446, PeerRate: 0.345, UsualRate: 0.49},
		"最近 20 次查询因此没问它":   {Alert: lyricSourceAlertBlocked, BlockedRounds: 20},
		"最近连续 25 次":        {Alert: lyricSourceAlertStopped, Streak: 25, ExpectedHits: 18},
		"按平时本该给约 18 次":     {Alert: lyricSourceAlertStopped, Streak: 25, ExpectedHits: 18},
	}
	for want, s := range details {
		if got := lyricSourceAlertDetail(s); !strings.Contains(got, want) {
			t.Errorf("%s 的说明 = %q, want 含 %q", s.Alert, got, want)
		}
	}

	f.UpdatedAt = now.Add(-3 * 24 * time.Hour).Unix()
	if head := lyricSourceStatsHealthItems(f, now)[0]; head.Status != healthWarn || !strings.Contains(head.Detail, "3 天没更新") {
		t.Errorf("统计停了 3 天 = %+v, want warn", head)
	}
	for _, it := range lyricSourceStatsHealthItems(f, now) {
		if it.Status == healthFail {
			t.Errorf("统计只出 warn,不该有 fail: %+v", it)
		}
	}
}

// lyricSourceTestWordDays:同 lyricSourceTestDays,每天都带 word 标记;unmarked 里列的那几天除外(升级那天)。
// 每天都带 artist_capped 标记,按歌手封顶的计数照抄原始计数(样本里没有哪位歌手超过封顶)。
func lyricSourceTestWordDays(spec map[int]map[string]lyricSourceDayCounts, unmarked ...int) map[string]*lyricSourceStatsDay {
	days := lyricSourceTestDays(spec)
	for ago := range spec {
		d := days[lyricSourceStatsTestToday.AddDate(0, 0, -ago).Format(lyricSourceStatsDayLayout)]
		d.Word = !slices.Contains(unmarked, ago)
		d.ArtistCapped = true
		for _, c := range d.Sources {
			c.QualityResponded, c.QualityUsable, c.QualityWord = c.Responded, c.Usable, c.Word
		}
	}
	return days
}

func lyricSourceQualitySummary(t *testing.T, days map[string]*lyricSourceStatsDay, src string) lyricSourceStatsSummary {
	t.Helper()
	for _, s := range summarizeLyricSourceStats(days, nil, lyricSourceStatsTestToday, allLyricSourcesOn) {
		if s.Source == src {
			return s
		}
	}
	t.Fatalf("没有 %s 的摘要", src)
	return lyricSourceStatsSummary{}
}

// 质量下降:还在给,但逐字率(逐字解不开退成逐行)或可用率(带时间戳的退成纯文本、判负分)掉到平时一半以下就报。
func TestLyricSourceDegradedQuality(t *testing.T) {
	healthy := lyricSourceDayCounts{Asked: 40, Responded: 40, Usable: 36, Word: 30}
	spec := map[int]map[string]lyricSourceDayCounts{}
	lyricSourceTestRange(spec, 3, 16, "qq", healthy)
	lyricSourceTestRange(spec, 0, 2, "qq", lyricSourceDayCounts{Asked: 40, Responded: 40, Usable: 36, Word: 4})
	s := lyricSourceQualitySummary(t, lyricSourceTestWordDays(spec), "qq")
	if s.Alert != lyricSourceAlertDegraded || s.Degraded != lyricSourceDegradedWord || s.PeerRounds != 108 {
		t.Errorf("逐字率掉了:报 degraded/word,got %+v", s)
	}

	spec = map[int]map[string]lyricSourceDayCounts{}
	lyricSourceTestRange(spec, 3, 16, "lyricfind", lyricSourceDayCounts{Asked: 40, Responded: 40, Usable: 32})
	lyricSourceTestRange(spec, 0, 2, "lyricfind", lyricSourceDayCounts{Asked: 40, Responded: 40, Usable: 6})
	s = lyricSourceQualitySummary(t, lyricSourceTestWordDays(spec), "lyricfind")
	if s.Alert != lyricSourceAlertDegraded || s.Degraded != lyricSourceDegradedUsable || s.UsualRate != 0.8 {
		t.Errorf("可用率掉了(平时本来没逐字):报 degraded/usable,got %+v", s)
	}

	spec = map[int]map[string]lyricSourceDayCounts{}
	lyricSourceTestRange(spec, 0, 16, "qq", healthy)
	if s := lyricSourceQualitySummary(t, lyricSourceTestWordDays(spec), "qq"); s.Alert != "" {
		t.Errorf("跟平时一样不报: %+v", s)
	}

	// 没有 word 标记的日子(升级之前、升级那天)Word 恒为 0,不能当成逐字率掉了。
	spec = map[int]map[string]lyricSourceDayCounts{}
	lyricSourceTestRange(spec, 3, 16, "qq", healthy)
	lyricSourceTestRange(spec, 0, 2, "qq", lyricSourceDayCounts{Asked: 40, Responded: 40, Usable: 36})
	if s := lyricSourceQualitySummary(t, lyricSourceTestWordDays(spec, 0, 1, 2), "qq"); s.Alert != "" {
		t.Errorf("没有 word 标记的日子不看逐字率: %+v", s)
	}
}

// 一轮里有可用候选、带逐字的才记逐字数;新开的一天带 word 标记。
func TestLyricSourceRoundCountsWordTiming(t *testing.T) {
	d := &lyricsDecision{Candidates: []lyricsDecisionCandidate{
		{Source: "qq", Score: 500, HasWordTiming: true},
		{Source: "kugou", Score: -1, HasWordTiming: true},
		{Source: "netease", Score: 300},
	}}
	o := lyricSourceOutcomeFromDecision(d, allLyricSourcesOn, allLyricSourcesOn, nil)
	day := &lyricSourceStatsDay{}
	addLyricSourceRound(day, o)
	for src, want := range map[string]int{"qq": 1, "kugou": 0, "netease": 0} {
		if got := day.Sources[src].Word; got != want {
			t.Errorf("%s: Word=%d want %d", src, got, want)
		}
	}
	s := &lyricSourceStats{data: lyricSourceStatsFile{Days: map[string]*lyricSourceStatsDay{}}, now: func() time.Time { return lyricSourceStatsTestToday }}
	if d := s.today(); !d.Word || !d.ArtistCapped {
		t.Error("新开的一天带 word、artist_capped 标记")
	}
}

// lyricSourceTestQualityRound:一轮里 deezer 给了候选(usable 决定分数正负),歌手是 artist。
func lyricSourceTestQualityRound(day *lyricSourceStatsDay, artist string, usable bool) {
	score := -1
	if usable {
		score = 500
	}
	d := &lyricsDecision{QueryArtist: artist, Candidates: []lyricsDecisionCandidate{{Source: "deezer", Score: score, HasWordTiming: usable}}}
	addLyricSourceRound(day, lyricSourceOutcomeFromDecision(d, allLyricSourcesOn, allLyricSourcesOn, nil))
}

// 质量计数按第一位署名歌手封顶:同一位歌手当天只算前 lyricSourceQualityPerArtist 轮,合作署名也归到他头上;
// 原始计数照常全记。
func TestLyricSourceQualityCappedPerArtist(t *testing.T) {
	day := &lyricSourceStatsDay{ArtistCapped: true}
	for _, a := range []string{"Prince", "Prince", "Prince、The New Power Generation", "Prince & Judith Hill", "Prince"} {
		lyricSourceTestQualityRound(day, a, false)
	}
	lyricSourceTestQualityRound(day, "The New Power Generation、Prince", true)
	lyricSourceTestQualityRound(day, "Michael Jackson", true)
	c := day.Sources["deezer"]
	if c.Responded != 7 || c.Usable != 2 {
		t.Errorf("原始计数全记: responded=%d usable=%d", c.Responded, c.Usable)
	}
	if c.QualityResponded != lyricSourceQualityPerArtist+2 || c.QualityUsable != 2 || c.QualityWord != 2 {
		t.Errorf("Prince 只算前 %d 轮: %+v", lyricSourceQualityPerArtist, *c)
	}

	old := &lyricSourceStatsDay{}
	lyricSourceTestQualityRound(old, "Prince", false)
	if old.Sources["deezer"].QualityResponded != 0 || old.ArtistRounds != nil {
		t.Errorf("升级之前开的那天不记封顶计数: %+v", *old.Sources["deezer"])
	}
}

// 一位歌手连查一大串、这个源只收了他的纯文本:封顶后窗口样本不够或比例没掉,不报;各位歌手普遍掉了照样报。
func TestLyricSourceDegradedIgnoresSingleArtistBinge(t *testing.T) {
	window := func(bingeOnly bool) map[string]*lyricSourceStatsDay {
		days := map[string]*lyricSourceStatsDay{}
		for ago := 0; ago <= 16; ago++ {
			d := &lyricSourceStatsDay{ArtistCapped: true, Word: true, Played: true}
			for i := 0; i < 30; i++ {
				lyricSourceTestQualityRound(d, fmt.Sprintf("artist %d", i), ago >= 3 || bingeOnly)
			}
			if ago < 3 {
				for i := 0; i < 200; i++ {
					lyricSourceTestQualityRound(d, "Prince", false)
				}
			}
			days[lyricSourceStatsTestToday.AddDate(0, 0, -ago).Format(lyricSourceStatsDayLayout)] = d
		}
		return days
	}
	if s := lyricSourceQualitySummary(t, window(true), "deezer"); s.Alert != "" {
		t.Errorf("只有一位歌手连查落空,不报: %+v", s)
	}
	if s := lyricSourceQualitySummary(t, window(false), "deezer"); s.Alert != lyricSourceAlertDegraded || s.Degraded != lyricSourceDegradedUsable {
		t.Errorf("各位歌手普遍不可用,报 degraded/usable: %+v", s)
	}
}

// 升级那天(没有 artist_capped)不进窗口,但之前的日子照样用原始计数当基线,不用重新攒两周。
func TestLyricSourceQualityUpgradeDays(t *testing.T) {
	spec := map[int]map[string]lyricSourceDayCounts{}
	lyricSourceTestRange(spec, 3, 16, "lyricfind", lyricSourceDayCounts{Asked: 40, Responded: 40, Usable: 32})
	lyricSourceTestRange(spec, 0, 2, "lyricfind", lyricSourceDayCounts{Asked: 40, Responded: 40, Usable: 6})
	days := lyricSourceTestDays(spec)
	if s := lyricSourceQualitySummary(t, days, "lyricfind"); s.Alert != "" {
		t.Errorf("窗口里全是没封顶的日子,不报: %+v", s)
	}
	for ago := 0; ago <= 2; ago++ {
		d := days[lyricSourceStatsTestToday.AddDate(0, 0, -ago).Format(lyricSourceStatsDayLayout)]
		d.ArtistCapped = true
		c := d.Sources["lyricfind"]
		c.QualityResponded, c.QualityUsable = c.Responded, c.Usable
	}
	if s := lyricSourceQualitySummary(t, days, "lyricfind"); s.Alert != lyricSourceAlertDegraded || s.UsualRate != 0.8 {
		t.Errorf("基线用升级之前的原始计数: %+v", s)
	}
}

// 落盘前只留今天的 ArtistRounds。
func TestPruneLyricSourceStatsDropsOldArtistRounds(t *testing.T) {
	today := lyricSourceStatsTestToday.Format(lyricSourceStatsDayLayout)
	yesterday := lyricSourceStatsTestToday.AddDate(0, 0, -1).Format(lyricSourceStatsDayLayout)
	days := map[string]*lyricSourceStatsDay{
		today:     {ArtistRounds: map[uint32]int{1: 2}},
		yesterday: {ArtistRounds: map[uint32]int{1: 5}},
	}
	pruneLyricSourceStats(days, lyricSourceStatsTestToday, 60)
	if days[today].ArtistRounds == nil || days[yesterday].ArtistRounds != nil {
		t.Errorf("今天留着、昨天清掉: today=%v yesterday=%v", days[today].ArtistRounds, days[yesterday].ArtistRounds)
	}
}

// 分母只数这一轮真的问了的源:按规矩没问的(批量轮次的 Megalobiz、「只查这些源」名单外的)不记;被熔断跳过的照记跳过;给了候选的
// 一定算问了;不是从一轮现查里来的决策退回按开关算。
func TestLyricSourceOutcomeCountsOnlyAskedSources(t *testing.T) {
	d := &lyricsDecision{
		SourcesResponded: []string{"netease", "vibe"},
		statsSkips:       map[string]string{"kugou": lyricSourceCooldownReasonNetwork, "deezer": lyricSourceSkipReasonQueued},
		statsAsked:       []string{"netease", "qq", "deezer"},
	}
	o := lyricSourceOutcomeFromDecision(d, allLyricSourcesOn, allLyricSourcesOn, nil)
	if got := slices.Sorted(slices.Values(o.enabled)); !slices.Equal(got, []string{"kugou", "netease", "qq", "vibe"}) {
		t.Errorf("enabled = %v", got)
	}
	d.statsAsked = []string{}
	if o := lyricSourceOutcomeFromDecision(d, allLyricSourcesOn, allLyricSourcesOn, nil); slices.Contains(o.enabled, "qq") {
		t.Errorf("一个都没问的一轮不该算问了 qq: %v", o.enabled)
	}
	d.statsAsked = nil
	if o := lyricSourceOutcomeFromDecision(d, allLyricSourcesOn, allLyricSourcesOn, nil); !slices.Contains(o.enabled, lyricSourceMegalobiz) {
		t.Errorf("没有名单时按开关算: %v", o.enabled)
	}
}

// 调度记下问了谁:照常问的记,不许问的轮次、名单外、冷却中的不记;没有 round 时是空操作。
func TestLyricSourceRoundRecordsAsked(t *testing.T) {
	saved := features()
	t.Cleanup(func() { setFeatures(saved) })
	featuresRef().LyricsSources = map[string]bool{"stub": true, "stub-ondemand": true, "stub-cooling": true}
	ctx, round := withLyricSourceRound(context.Background())
	if got := round.askedSources(); got == nil || len(got) != 0 {
		t.Fatalf("还没问时是空名单、不是 nil: %#v", got)
	}
	plan := newLyricRoundPlan(ctx, lyricSourceRoundPlan{"stub-cooling": time.Minute})
	for _, d := range []*ProviderDescriptor{{Name: "stub"}, {Name: "stub-ondemand", Rounds: roundsOnDemand}, {Name: "stub-cooling"},
		{Name: "stub-local", Kind: providerKindPlayerLocal}} {
		runLyricProvider(ctx, askedStubProvider{d}, ProviderQuery{}, RoundEnv{}, plan)
	}
	if got := round.askedSources(); !slices.Equal(got, []string{"stub"}) {
		t.Errorf("问了的 = %v", got)
	}
	var none *lyricSourceRound
	none.markAsked("x")
	if none.askedSources() != nil {
		t.Error("没有 round 时是 nil")
	}
}

type askedStubProvider struct{ d *ProviderDescriptor }

func (p askedStubProvider) Descriptor() *ProviderDescriptor { return p.d }
func (p askedStubProvider) Resolve(context.Context, ProviderQuery, RoundEnv) SourceResult {
	return SourceResult{}
}

// 几处写决策的地方都把问了谁带给统计。
func TestStatsAskedWiredIntoDecisions(t *testing.T) {
	for file, want := range map[string]int{"enrich.go": 3, "songentityshare.go": 0} {
		raw, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		if n := countCode(string(raw), "e.LyricsDecision.statsAsked = round.askedSources()"); n != want {
			t.Errorf("%s 里有 %d 处,期望 %d", file, n, want)
		}
		if skips := countCode(string(raw), "e.LyricsDecision.statsSkips = round.statsSkips()"); skips != want {
			t.Errorf("%s:带 statsSkips 的 %d 处,跟 statsAsked 对不上", file, skips)
		}
	}
	raw, _ := os.ReadFile("songentityshare.go")
	if !containsCode(string(raw), "d.SourcesSkipped, d.statsSkips, d.statsAsked, d.QueriesTried = round.skipped, round.statsSkips, round.statsAsked, round.queries") {
		t.Error("按组重搜那条路没带 statsAsked")
	}
}

// 同组别的源大半哑着、除自己外只剩一家时,那一家给了就算同类条件成立;三家以上正常时仍要两家。
func TestLyricSourcePeerRoundWithSilentPeers(t *testing.T) {
	o := lyricSourceRoundOutcome{
		enabled:   []string{"lrclib", "lyricfind", "deezer", "applemusic"},
		responded: map[string]bool{"applemusic": true},
	}
	if lyricSourcePeerRound(o, "lrclib") {
		t.Error("只有一家给了、别家没哑:不算")
	}
	o.silent = map[string]bool{"deezer": true}
	if lyricSourcePeerRound(o, "lrclib") {
		t.Error("哑了一家,还剩两家:仍要两家都给")
	}
	o.silent["lyricfind"] = true
	if !lyricSourcePeerRound(o, "lrclib") {
		t.Error("只剩 Apple Music 一家还给得出,它给了就算")
	}
	if lyricSourcePeerRound(o, "applemusic") {
		t.Error("剩下那家(LRCLIB)没给,不算 Apple Music 的")
	}
	o.silent["applemusic"], o.responded = true, map[string]bool{}
	if lyricSourcePeerRound(o, "lrclib") {
		t.Error("一家都没给不算")
	}
	day := &lyricSourceStatsDay{}
	addLyricSourceRound(day, lyricSourceRoundOutcome{enabled: o.enabled, responded: map[string]bool{"applemusic": true},
		silent: map[string]bool{"deezer": true, "lyricfind": true}})
	recent := map[string][]lyricSourceRecentRound{}
	addLyricSourceRecent(recent, lyricSourceRoundOutcome{enabled: o.enabled, responded: map[string]bool{"applemusic": true},
		silent: map[string]bool{"deezer": true, "lyricfind": true}}, lyricSourceStatsTestToday)
	if day.Sources["lrclib"].PeerRounds != 1 || len(recent["lrclib"]) != 1 {
		t.Errorf("计数和逐轮记录都按放宽后的算: %+v %v", *day.Sources["lrclib"], recent["lrclib"])
	}
}

func TestSilentLyricSources(t *testing.T) {
	days := lyricSourceTestDays(map[int]map[string]lyricSourceDayCounts{
		0: {"deezer": {Asked: 12}, "lyricfind": {Asked: 12}, "lrclib": {Asked: 12}, "applemusic": {Asked: 5}},
		1: {"deezer": {Asked: 8}, "lyricfind": {Asked: 7}, "lrclib": {Asked: 80, Responded: 1}, "applemusic": {Asked: 5}},
		2: {"deezer": {Asked: 90, Responded: 90}, "applemusic": {Asked: 90}},
	})
	got := silentLyricSources(days, lyricSourceStatsTestToday)
	if len(got) != 1 || !got["deezer"] {
		t.Errorf("silent = %v,只该有 deezer(两天问满 20 次、一次没给;大前天的不看)", got)
	}
}

// 不在同类组里的源也看质量:PetitLyrics 一天只有几份样本,用 14 天合起来的比例当平时;同类组里的源不用合起来的。
func TestLyricSourceDegradedWithoutPeerGroup(t *testing.T) {
	spec := func(src string) map[int]map[string]lyricSourceDayCounts {
		m := map[int]map[string]lyricSourceDayCounts{}
		lyricSourceTestRange(m, 3, 16, src, lyricSourceDayCounts{Asked: 30, Responded: 10, Usable: 8, Word: 6})
		lyricSourceTestRange(m, 0, 2, src, lyricSourceDayCounts{Asked: 40, Responded: 16, Usable: 14})
		return m
	}
	s := lyricSourceQualitySummary(t, lyricSourceTestWordDays(spec(lyricSourcePetitLyrics)), lyricSourcePetitLyrics)
	if s.Alert != lyricSourceAlertDegraded || s.Degraded != lyricSourceDegradedWord || s.PeerRounds != 42 || s.PeerRate != 0 || s.UsualRate != 0.75 {
		t.Fatalf("逐字归零该报 degraded/word: %+v", s)
	}
	if d := lyricSourceAlertDetail(s); !strings.Contains(d, "42 份可用歌词里 0% 带逐字时间,平时约 75%") {
		t.Errorf("文案: %s", d)
	}
	if s := lyricSourceQualitySummary(t, lyricSourceTestWordDays(spec("deezer")), "deezer"); s.Alert != "" {
		t.Errorf("同类组里的源不用合起来的基线: %+v", s)
	}

	few := spec(lyricSourcePetitLyrics)
	for ago := 9; ago <= 16; ago++ {
		delete(few, ago)
	}
	lyricSourceTestRange(few, 3, 8, lyricSourcePetitLyrics, lyricSourceDayCounts{Asked: 30, Responded: 19, Usable: 18, Word: 16})
	if s := lyricSourceQualitySummary(t, lyricSourceTestWordDays(few), lyricSourcePetitLyrics); s.Alert != "" {
		t.Errorf("有样本的天数不够 7 天,不判: %+v", s)
	}
	thin := map[int]map[string]lyricSourceDayCounts{}
	lyricSourceTestRange(thin, 3, 16, lyricSourcePetitLyrics, lyricSourceDayCounts{Asked: 30, Responded: 5, Usable: 4, Word: 4})
	lyricSourceTestRange(thin, 0, 2, lyricSourcePetitLyrics, lyricSourceDayCounts{Asked: 40, Responded: 16, Usable: 14})
	if s := lyricSourceQualitySummary(t, lyricSourceTestWordDays(thin), lyricSourcePetitLyrics); s.Alert != "" {
		t.Errorf("样本合计不到 60,不判: %+v", s)
	}
	steady := spec(lyricSourcePetitLyrics)
	lyricSourceTestRange(steady, 0, 2, lyricSourcePetitLyrics, lyricSourceDayCounts{Asked: 40, Responded: 16, Usable: 14, Word: 10})
	if s := lyricSourceQualitySummary(t, lyricSourceTestWordDays(steady), lyricSourcePetitLyrics); s.Alert != "" {
		t.Errorf("没掉的不报: %+v", s)
	}
	// 给没给那几档仍只判同类组里的源。
	gone := map[int]map[string]lyricSourceDayCounts{}
	lyricSourceTestRange(gone, 0, 16, lyricSourcePetitLyrics, lyricSourceDayCounts{Skipped: 50})
	if s := lyricSourceQualitySummary(t, lyricSourceTestWordDays(gone), lyricSourcePetitLyrics); s.Alert != "" {
		t.Errorf("冷却那一档不判没有同类组的源: %+v", s)
	}
}

func TestLyricSourceAlertDetailReasons(t *testing.T) {
	summary := []lyricSourceStatsSummary{
		{Source: "lyricfind", Alert: lyricSourceAlertBarely, PeerRounds: 60},
		{Source: "deezer", Alert: lyricSourceAlertBarely, PeerRounds: 60},
		{Source: "qq", Alert: lyricSourceAlertCooling, SkipRate: 0.6},
		{Source: "kuwo", Alert: lyricSourceAlertStopped, Streak: 30, ExpectedHits: 15},
		{Source: "netease"},
	}
	noteLyricSourceAlertReasons(summary, map[string]string{"lyricfind": lyricFailureReasonLyricFindRegionRestricted, "deezer": "",
		"qq": lyricFailureReasonQQRejected, "kuwo": lyricFailureReasonKuwoRejected, "netease": lyricFailureReasonNeteaseRateLimited})
	for i, c := range []struct{ has, hasNot string }{
		{"地区限制", "接口可能变了"}, {"接口可能变了,或者请求被拦了", "地区限制"}, {"熔断跳过", "拒绝"}, {"酷我音乐拒绝了请求", "接口可能变了"},
	} {
		if d := lyricSourceAlertDetail(summary[i]); !strings.Contains(d, c.has) || strings.Contains(d, c.hasNot) {
			t.Errorf("%s: %s", summary[i].Source, d)
		}
	}
	if summary[4].Reason != "" || lyricSourceAlertDetail(summary[4]) != "" {
		t.Errorf("没有判定的源不带原因: %+v", summary[4])
	}
	usable := lyricSourceStatsSummary{Alert: lyricSourceAlertDegraded, Degraded: lyricSourceDegradedUsable, PeerRounds: 40, PeerRate: 0.2, UsualRate: 0.8}
	if d := lyricSourceAlertDetail(usable); !strings.Contains(d, "40 份歌词里 20% 可用,平时约 80%") || !strings.Contains(d, "没有时间轴") {
		t.Errorf("可用率那一项: %s", d)
	}
}

// 落盘时带上此刻认得出的失败原因;重启之后还没查过歌时沿用文件里那份,查过之后按现在的。合成测试曲不进统计。
func TestLyricSourceStatsSavesReason(t *testing.T) {
	saved := ytmusicLastFailureReasonNow()
	t.Cleanup(func() { ytmusicSetLastFailureReason(saved) })
	spec := map[int]map[string]lyricSourceDayCounts{}
	lyricSourceTestRange(spec, 0, 2, "lyricfind", lyricSourceTestPeers(30, 0, 0, 0))
	path := filepath.Join(t.TempDir(), lyricSourceStatsFileName)
	now := func() time.Time { return lyricSourceStatsTestToday }
	reasonOf := func(s *lyricSourceStats) string {
		t.Helper()
		s.save()
		sum := lyricSourceSummaryOf(t, s.data.Summary, "lyricfind")
		if sum.Alert != lyricSourceAlertBarely {
			t.Fatalf("该是 barely: %+v", sum)
		}
		return sum.Reason
	}
	s := loadLyricSourceStats(path, now)
	s.data.Days = lyricSourceTestClassDays(spec)
	ytmusicSetLastFailureReason(lyricFailureReasonLyricFindRegionRestricted)
	if got := reasonOf(s); got != lyricFailureReasonLyricFindRegionRestricted {
		t.Fatalf("reason = %q", got)
	}
	ytmusicSetLastFailureReason("")
	s = loadLyricSourceStats(path, now)
	if got := reasonOf(s); got != lyricFailureReasonLyricFindRegionRestricted {
		t.Errorf("重启后还没查过歌,沿用上次认出的: %q", got)
	}
	lyricSourceStatsShared.Store(s)
	t.Cleanup(func() { lyricSourceStatsShared.Store(nil) })
	before := s.today().Rounds
	noteLyricSourceDecision(&lyricsDecision{Path: lyricsDecisionPathFirstResolve, QueryArtist: "Lyrimuse测试 甲", QueryTitle: "x", statsAsked: []string{"qq"}})
	if s.today().Rounds != before || s.noted {
		t.Error("合成测试曲不进统计")
	}
	noteLyricSourceDecision(&lyricsDecision{Path: lyricsDecisionPathFirstResolve, QueryArtist: "Prince", QueryTitle: "Kiss", statsAsked: []string{"qq"}})
	if got := reasonOf(s); got != "" || s.today().Rounds != before+1 {
		t.Errorf("查过之后按现在认得出的: %q", got)
	}
}
