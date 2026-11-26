package main

import (
	"os"
	"strings"
	"testing"
)

// 排序之后读整批结果下结论的几处只认算一整家的来源当旁证:运行时登记的来源的说法不给别的来源的候选、不给条目里别的来源那份
// 歌词作证,它的候选只代表它自己。见 09 章决策 468。

func TestLyricSourceStandsFor(t *testing.T) {
	reg := wholeSourceRegistry(t)
	for name, tc := range map[string]struct {
		source, current string
		want            bool
	}{
		"内置来源代表别的来源那份":      {"kugou", "qq", true},
		"运行时登记的来源代表它自己那份":   {consensusMirrorA, consensusMirrorA, true},
		"运行时登记的来源不代表内置来源那份": {consensusMirrorA, "qq", false},
		"两个运行时登记的来源互不代表":    {consensusMirrorA, consensusMirrorB, false},
		"现存那份没记来源":          {consensusMirrorA, "", false},
	} {
		if got := reg.lyricSourceStandsFor(tc.source, tc.current); got != tc.want {
			t.Errorf("%s:得到 %v", name, got)
		}
	}
}

// wsdVersionOff:带版本不符扣分、仍然能用的一条候选。
func wsdVersionOff(source string) scoredLyricCandidateResult {
	return scoredLyricCandidateResult{Source: source, Score: 300, Lyrics: consensusWeightLRC(0),
		ScoreTerms: []scoreTerm{{Kind: scoreTermVersionTags, Points: -600}}}
}

func wsdMarker(source string) scoredLyricCandidateResult {
	return scoredLyricCandidateResult{Source: source, Score: -1, Instrumental: true}
}

// 纯音乐标记当证据用的几处(别的候选能不能当冠军、现存那份该不该改按纯音乐处理)只认算一整家的来源说的。
func TestInstrumentalMarkerAsEvidenceCountsWholeSourcesOnly(t *testing.T) {
	wholeSourceRegistry(t)
	setFeatureForTest(t, func(f *featureFlags) { f.LyricsSources = map[string]bool{"qq": true, "lrclib": true} })
	fromRuntime := []scoredLyricCandidateResult{wsdVersionOff("qq"), wsdMarker(consensusMirrorA)}
	fromBuiltin := []scoredLyricCandidateResult{wsdVersionOff("qq"), wsdMarker(lyricSourceLRCLIB)}
	if scoredHasInstrumentalMarker(fromRuntime) {
		t.Error("只有运行时登记的来源说纯音乐:不算有源这么说")
	}
	if !scoredHasInstrumentalMarker(fromBuiltin) {
		t.Error("内置来源说纯音乐:照旧算")
	}
	if p := pickLyricCandidate(fromRuntime); p == nil || p.Source != "qq" {
		t.Errorf("只有运行时登记的来源说纯音乐:版本不符的内置候选照旧能当冠军,得到 %+v", p)
	}
	if p := pickLyricCandidate(fromBuiltin); p != nil {
		t.Errorf("内置来源说纯音乐:版本不符的候选不当冠军,得到 %s", p.Source)
	}
	e := enrichEntry{Lyrics: bt(consensusWeightLRC(0)), LyricsSource: "qq"}
	if rescoreTurnsInstrumental(e, fromRuntime) {
		t.Error("只有运行时登记的来源说纯音乐:现存那份不改按纯音乐处理")
	}
	if !rescoreTurnsInstrumental(e, fromBuiltin) {
		t.Error("内置来源说纯音乐、现存那份的来源这一轮被判版本不符:照旧改按纯音乐处理")
	}
	// 没有歌词可选时,它的标记照旧当它自己的答案被采用。
	if ok, src := instrumentalFromScored([]scoredLyricCandidateResult{wsdMarker(consensusMirrorA)}, "A", "Song", "Album", 200); !ok || src != consensusMirrorA {
		t.Errorf("没有歌词可选时照旧采用它的标记,得到 %v %q", ok, src)
	}
}

// 合并几轮:算一整家的来源的纯音乐标记压过不算一整家的,先后都一样;播放器给的照旧最优先。
func TestMergeKeepsWholeSourceInstrumentalMarker(t *testing.T) {
	wholeSourceRegistry(t)
	marker := func(base, extra []scoredLyricCandidateResult) scoredLyricCandidateResult {
		for _, r := range mergeLyricCandidateRounds("A", "Song", "Album", 200, base, extra) {
			if r.Instrumental {
				return r
			}
		}
		t.Fatal("合并之后没有纯音乐标记")
		return scoredLyricCandidateResult{}
	}
	one := func(r scoredLyricCandidateResult) []scoredLyricCandidateResult {
		return []scoredLyricCandidateResult{r}
	}
	player := scoredLyricCandidateResult{Source: "applemusic", Score: -1, Instrumental: true, PlayerInstrumental: true}
	for name, tc := range map[string]struct {
		base, extra []scoredLyricCandidateResult
		want        string
	}{
		"前一轮是它、后一轮是内置":    {one(wsdMarker(consensusMirrorA)), one(wsdMarker(lyricSourceNetease)), lyricSourceNetease},
		"前一轮是内置、后一轮是它":    {one(wsdMarker(lyricSourceNetease)), one(wsdMarker(consensusMirrorA)), lyricSourceNetease},
		"两轮都是它:留前一轮的":     {one(wsdMarker(consensusMirrorA)), one(wsdMarker(consensusMirrorB)), consensusMirrorA},
		"两轮都是内置:留前一轮的":    {one(wsdMarker(lyricSourceLRCLIB)), one(wsdMarker(lyricSourceNetease)), lyricSourceLRCLIB},
		"播放器给的压过它":        {one(wsdMarker(consensusMirrorA)), one(player), "applemusic"},
		"播放器给的不被后一轮的内置换掉": {one(player), one(wsdMarker(lyricSourceNetease)), "applemusic"},
	} {
		if got := marker(tc.base, tc.extra); got.Source != tc.want {
			t.Errorf("%s:标记记在 %s 头上,期望 %s", name, got.Source, tc.want)
		}
	}
}

// 纯音乐的依据只有运行时登记的来源一家时,同 LRCLIB 那几家:记成只有一家,隔几天补搜。
func TestRuntimeOnlyInstrumentalClaimRestsOnOneSource(t *testing.T) {
	reg := wholeSourceRegistry(t)
	claim := func(source string) lyricSourceResult {
		return lyricSourceResult{source: source, instrumental: true, matchTitle: "Song", matchArtist: "A"}
	}
	rests := func(sources ...string) bool {
		raw := map[string]lyricSourceResult{}
		for _, s := range sources {
			raw[s] = claim(s)
		}
		return instrumentalRestsOnOneSource(rankLyricSourceResultsWith(reg, "A", "Song", "Album", 200, raw), "Song", "Album")
	}
	for name, tc := range map[string]struct {
		sources []string
		want    bool
	}{
		"只有它说":             {[]string{consensusMirrorA}, true},
		"两个它说":             {[]string{consensusMirrorA, consensusMirrorB}, true},
		"它加 LRCLIB":        {[]string{consensusMirrorA, lyricSourceLRCLIB}, true},
		"它加 QQ:依据是 QQ 那一家": {[]string{consensusMirrorA, "qq"}, false},
		"只有 QQ 说":          {[]string{"qq"}, false},
		"只有 LRCLIB 说":      {[]string{lyricSourceLRCLIB}, true},
	} {
		if got := rests(tc.sources...); got != tc.want {
			t.Errorf("%s:得到 %v", name, got)
		}
	}
	if instrumentalRestsOnOneSource([]scoredLyricCandidateResult{wsdMarker(consensusMirrorA)}, "Song (Instrumental)", "Album") {
		t.Error("本地歌名就是伴奏版:不算只有一家")
	}
}

// 重评:现存那份是别的来源给的时,运行时登记的来源交的同文候选不算现存那份参加了这一轮的比较。
func TestCurrentLyricsRoundScoreIgnoresRuntimeStandIn(t *testing.T) {
	wholeSourceRegistry(t)
	cur := enrichEntry{Lyrics: bt("old"), LyricsSource: "qq", LyricsScore: 820}
	cur.stampLyricsScoring()
	winner := scoredLyricCandidateResult{Source: "migu", Lyrics: "new", Score: 600}
	standIn := func(source string, score int) []scoredLyricCandidateResult {
		return []scoredLyricCandidateResult{winner, {Source: source, Lyrics: "old", Score: score}}
	}
	if _, _, ok := currentLyricsRoundScore(cur, standIn(consensusMirrorA, 500), false); ok {
		t.Error("同文候选是运行时登记的来源交的:不算现存那份在这一轮里")
	}
	if score, _, ok := currentLyricsRoundScore(cur, standIn("kugou", 500), false); !ok || score != 500 {
		t.Errorf("同文候选是内置来源交的:照旧算,得到 %d %v", score, ok)
	}
	own := cur
	own.LyricsSource = consensusMirrorA
	if score, _, ok := currentLyricsRoundScore(own, standIn(consensusMirrorA, 500), true); !ok || score != 500 {
		t.Errorf("现存那份就是它给的:它这一轮的同文候选照旧算,得到 %d %v", score, ok)
	}
	scored := standIn(consensusMirrorA, 500)
	if !rescoreKeepsCurrent(cur, scored, &scored[0]) {
		t.Error("现存那份 820 分没进比较、冠军 600 分:留着")
	}
	scored = standIn("kugou", 500)
	if rescoreKeepsCurrent(cur, scored, &scored[0]) {
		t.Error("内置来源交了同文候选:现存那份参加了比较、输了就换")
	}
}

// 重评:这一轮被判整首错开的那份是运行时登记的来源交的、现存那份是别的来源给的时,不算现存那份被判了错开。
func TestRescoreCurrentTimelineOffIgnoresRuntimeStandIn(t *testing.T) {
	wholeSourceRegistry(t)
	lrc := consensusWeightLRC(0)
	off := func(source string) []scoredLyricCandidateResult {
		return []scoredLyricCandidateResult{{Source: source, Lyrics: lrc, Score: 200, ScoreTerms: []scoreTerm{{Kind: scoreTermTimelineOffset, Points: -600}}}}
	}
	cur := enrichEntry{Lyrics: bt(lrc), LyricsSource: "qq"}
	if rescoreCurrentTimelineOff(cur, off(consensusMirrorA)) {
		t.Error("被扣分的是运行时登记的来源那份:现存的内置那份不算被判了错开")
	}
	if !rescoreCurrentTimelineOff(cur, off("kugou")) {
		t.Error("被扣分的是内置来源那份:照旧算")
	}
	own := cur
	own.LyricsSource = consensusMirrorA
	if !rescoreCurrentTimelineOff(own, off(consensusMirrorA)) {
		t.Error("现存那份就是它给的:照旧算")
	}
}

// 重评:判现存那份是不是另一首歌的词时,运行时登记的来源交的候选不替别的来源那份作证,也不凑可比的份数。
func TestRescoreContradictedIgnoresRuntimeCandidates(t *testing.T) {
	wholeSourceRegistry(t)
	good := []scoreTerm{{Kind: scoreTermDuration, Points: 250}, {Kind: scoreTermTitleMatch, Points: 120}, {Kind: scoreTermConsensus, Points: 250}}
	picked := contradictedPicked(good...)
	same := func(source string) scoredLyricCandidateResult {
		return scoredLyricCandidateResult{Source: source, Score: 1090, Lyrics: rescoreTestNewBody}
	}
	alike := func(source string) scoredLyricCandidateResult {
		return scoredLyricCandidateResult{Source: source, Score: -1, Lyrics: rescoreOtherSongBody}
	}
	for file, needle := range map[string]string{
		"enrich.go":              "rescoreCurrentContradicted(startLyrics.String(), currentSource, scored, picked)",
		"songentityshareplan.go": "rescoreCurrentContradicted(e.Lyrics.String(), e.LyricsSource, scored, choice)",
	} {
		if data, err := os.ReadFile(file); err != nil || !containsCode(string(data), needle) {
			t.Errorf("%s 缺 %q(%v)", file, needle, err)
		}
	}
	for name, tc := range map[string]struct {
		currentSource string
		scored        []scoredLyricCandidateResult
		want          bool
	}{
		"跟现存那份像的只有它交的那份":    {"netease", []scoredLyricCandidateResult{picked, same("kugou"), alike(consensusMirrorA)}, true},
		"跟现存那份像的是内置来源交的":    {"netease", []scoredLyricCandidateResult{picked, same("kugou"), alike("migu")}, false},
		"现存那份就是它给的、它这一轮又交了": {consensusMirrorA, []scoredLyricCandidateResult{picked, same("kugou"), alike(consensusMirrorA)}, false},
		"可比的第二份是它交的:不够两份":   {"netease", []scoredLyricCandidateResult{picked, same(consensusMirrorA)}, false},
		"可比的两份都是内置来源":       {"netease", []scoredLyricCandidateResult{picked, same("kugou")}, true},
	} {
		if got := rescoreCurrentContradicted(rescoreOtherSongBody, tc.currentSource, tc.scored, &tc.scored[0]); got != tc.want {
			t.Errorf("%s:得到 %v", name, got)
		}
	}
}

// 按 ISRC 补取:补来的候选只跟算一整家的来源的正文对。
func TestISRCRetryReferenceUsesWholeSourcesOnly(t *testing.T) {
	wholeSourceRegistry(t)
	accepted := func(source, lyrics string) scoredLyricCandidateResult {
		return scoredLyricCandidateResult{Source: source, Score: 500, Lyrics: lyrics}
	}
	fetched := []scoredLyricCandidateResult{accepted("deezer", rescoreOtherSongBody)}
	kept := func(base ...scoredLyricCandidateResult) int {
		k, _ := newISRCRetryReference(base).filter(fetched)
		return len(k)
	}
	if got := kept(accepted("applemusic", rescoreTestNewBody), accepted(consensusMirrorA, rescoreOtherSongBody)); got != 0 {
		t.Error("补来的那条只跟运行时登记的来源的正文对得上:不收")
	}
	if got := kept(accepted("applemusic", rescoreTestNewBody), accepted("qq", rescoreOtherSongBody)); got != 1 {
		t.Error("补来的那条跟内置来源的正文对得上:照旧收")
	}
	if got := kept(accepted(consensusMirrorA, rescoreTestNewBody)); got != 1 {
		t.Error("前几轮只有运行时登记的来源有正文:没有参照,照旧收下")
	}
}

// 补查轮跑不跑的门槛只数算一整家的来源;采不采纳照旧数全部来源。
func TestSupplementRoundThresholdCountsWholeSourcesOnly(t *testing.T) {
	wholeSourceRegistry(t)
	usable := func(sources ...string) []scoredLyricCandidateResult {
		var out []scoredLyricCandidateResult
		for _, s := range sources {
			out = append(out, scoredLyricCandidateResult{Source: s, Score: 400, Lyrics: consensusWeightLRC(0)})
		}
		return out
	}
	scored := usable("netease", "qq", consensusMirrorA, consensusMirrorB)
	if got := corroboratingLyricSourceCount(scored); got != 2 {
		t.Errorf("门槛数的家数:两个内置来源,得到 %d", got)
	}
	if got := usableLyricSourceCount(scored); got != 4 {
		t.Errorf("采纳数的家数:四个来源都算,得到 %d", got)
	}
	if got := corroboratingLyricSourceCount(usable(consensusMirrorA)); got != 0 {
		t.Errorf("只有它给出候选:门槛那边是零,得到 %d", got)
	}
	builtin := builtinLyricRegistry().enabledNetworkCount()
	if whole, all := enabledWholeLyricSourceCount(), enabledLyricSourceCount(); whole != builtin || all != builtin+2 {
		t.Errorf("门槛的封顶只数算一整家的来源:whole=%d all=%d 内置=%d", whole, all, builtin)
	}
	setFeatureForTest(t, func(f *featureFlags) { f.LyricsSources = map[string]bool{"netease": true, "qq": true} })
	if whole, all := enabledWholeLyricSourceCount(), enabledLyricSourceCount(); whole != 2 || all != 4 {
		t.Errorf("只开两个内置联网源:封顶是 2,进度分母连两个运行时登记的来源是 4,得到 whole=%d all=%d", whole, all)
	}
	data, err := os.ReadFile("enrich.go")
	if err != nil {
		t.Fatal(err)
	}
	for _, needle := range []string{
		"if n := enabledWholeLyricSourceCount(); n < targetSources {",
		"tryVariant(artistIdentity{name: primary})\n\t\tif corroboratingLyricSourceCount(results) < targetSources {",
		"tryVariant(alt)\n\t\t\t\tif corroboratingLyricSourceCount(results) >= targetSources {",
		"if usableLyricSourceCount(merged) <= usableLyricSourceCount(results) {\n\t\t\t\treturn\n",
	} {
		if !containsCode(string(data), needle) {
			t.Errorf("enrich.go 缺 %q", needle)
		}
	}
}

// 缺罗马音 / 语种信号要不要全源重查一轮,只看算一整家的来源。
func TestRomanizationRetryLooksAtWholeSourcesOnly(t *testing.T) {
	wholeSourceRegistry(t)
	han := "[00:01.00]你好世界\n[00:05.00]再见世界"
	for name, tc := range map[string]struct {
		results []scoredLyricCandidateResult
		want    bool
	}{
		"只有它交了汉字歌词、没带信号:不为它全源重查": {[]scoredLyricCandidateResult{{Source: consensusMirrorA, Score: 300, Lyrics: han}}, false},
		"内置来源缺信号、它带着读音:照旧重查":     {[]scoredLyricCandidateResult{{Source: "netease", Score: 300, Lyrics: han}, {Source: consensusMirrorA, Score: 300, Lyrics: han, LyricsRoma: "[00:01.00]ni hao"}}, true},
		"内置来源缺信号、它带着语种:照旧重查":     {[]scoredLyricCandidateResult{{Source: "netease", Score: 300, Lyrics: han}, {Source: consensusMirrorA, Score: 300, Lyrics: han, Language: songLanguageCantonese}}, true},
		"内置来源带着语种:不重查":           {[]scoredLyricCandidateResult{{Source: "netease", Score: 300, Lyrics: han}, {Source: "qq", Score: 300, Lyrics: han, Language: songLanguageCantonese}}, false},
	} {
		if got := needsRomanizationRetry(tc.results); got != tc.want {
			t.Errorf("%s:得到 %v", name, got)
		}
	}
}

// 运行时登记的来源报的语种只在冠军就是它时才认。
func TestRuntimeSourceLanguageAppliesToItsOwnLyricsOnly(t *testing.T) {
	wholeSourceRegistry(t)
	written := "[00:01.00]我们一起看海\n[00:05.00]我们一起看云\n[00:09.00]我们一起回家"
	scored := []scoredLyricCandidateResult{
		{Source: "netease", Score: 900, Lyrics: written},
		{Source: consensusMirrorA, Score: 700, Lyrics: written, Language: songLanguageCantonese},
		{Source: "qq", Score: 600, Lyrics: written, Language: songLanguageMandarin},
	}
	if got := entrySongLanguage("netease", written, "", scored); got != songLanguageMandarin {
		t.Errorf("冠军是内置来源:跳过它报的语种、用后面内置来源报的,得到 %q", got)
	}
	if got := entrySongLanguage("netease", written, "", scored[:2]); got != "" {
		t.Errorf("冠军是内置来源、只有它报了语种:不认,得到 %q", got)
	}
	if got := entrySongLanguage(consensusMirrorA, written, "", scored); got != songLanguageCantonese {
		t.Errorf("冠军就是它:认它报的语种,得到 %q", got)
	}
	if got := entrySongLanguage(consensusMirrorB, written, "", scored[:2]); got != "" {
		t.Errorf("冠军是另一个运行时登记的来源:不认,得到 %q", got)
	}
}

// 先上屏的是运行时登记的来源那份、收齐后挑中的是内置来源、屏上看不出差别:记在挑中的内置来源头上。
func TestKeepShownLyricsDoesNotKeepRuntimeSourceOverWholeChampion(t *testing.T) {
	wholeSourceRegistry(t)
	setFeatureForTest(t, func(f *featureFlags) { f.LyricsSources = map[string]bool{"qq": true, "kugou": true} })
	lrc := "[00:01.00]a\n[00:02.00]b"
	cand := func(source string, score int) scoredLyricCandidateResult {
		return scoredLyricCandidateResult{Source: source, Score: score, Lyrics: lrc}
	}
	for name, tc := range map[string]struct {
		scored   []scoredLyricCandidateResult
		onScreen int
		want     string
	}{
		"屏上是它、挑中的是内置":      {[]scoredLyricCandidateResult{cand("qq", 900), cand(consensusMirrorA, 700)}, 1, "qq"},
		"屏上是内置、挑中的是另一个内置":  {[]scoredLyricCandidateResult{cand("qq", 900), cand("kugou", 700)}, 1, "kugou"},
		"屏上是它、挑中的是另一个它":    {[]scoredLyricCandidateResult{cand(consensusMirrorB, 900), cand(consensusMirrorA, 700)}, 1, consensusMirrorA},
		"屏上是内置、挑中的是它:留在屏上": {[]scoredLyricCandidateResult{cand(consensusMirrorA, 900), cand("kugou", 700)}, 1, "kugou"},
	} {
		onScreen := tc.scored[tc.onScreen]
		if got := keepShownLyrics(tc.scored, &tc.scored[0], &onScreen); got.Source != tc.want {
			t.Errorf("%s:定案记在 %s 头上,期望 %s", name, got.Source, tc.want)
		}
	}
}

// 存档里冠军有没有别家互证:名单里只有插件来源时算没有,插件卸掉之后(源名不在登记表里)也一样。
func TestWinnerUncorroboratedIgnoresArchivedRuntimePeers(t *testing.T) {
	decision := func(peers ...string) *lyricsDecision {
		return &lyricsDecision{Winner: "kuwo", Candidates: []lyricsDecisionCandidate{{Source: "kuwo", Score: 500, ConsensusPeers: peers}}}
	}
	e := enrichEntry{LyricsSource: "kuwo"}
	check := func(when string) {
		for name, tc := range map[string]struct {
			peers []string
			want  bool
		}{
			"名单是空的":     {nil, true},
			"名单里只有插件来源": {[]string{consensusMirrorA, consensusMirrorB}, true},
			"名单里有内置来源":  {[]string{consensusMirrorA, "qq"}, false},
			"名单里是下架的源名": {[]string{"some-retired-source"}, false},
		} {
			if got := lyricsWinnerUncorroborated(e, decision(tc.peers...)); got != tc.want {
				t.Errorf("%s,%s:得到 %v", when, name, got)
			}
		}
	}
	check("插件没登记")
	if archivedSourceVouches(consensusMirrorA) || !archivedSourceVouches("qq") || !archivedSourceVouches("some-retired-source") {
		t.Error("插件没登记时:带插件前缀的源名不算一整家,别的照旧算")
	}
	if !strings.HasPrefix(consensusMirrorA, pluginSourcePrefix) {
		t.Fatal("用例前提:转发来源的名字带插件前缀")
	}
	// 登记着、名字不带插件前缀的运行时来源:按登记表认。
	unprefixed := (&pluginManifest{ID: "org.example.relay"}).descriptor()
	unprefixed.Name = "relay:org.example"
	useDynamicLyricProviders(t, append(consensusMirrorProviders(), &stubLyricProvider{desc: unprefixed})...)
	check("插件登记着")
	if archivedSourceVouches(unprefixed.Name) || archivedSourceVouches(consensusMirrorA) || !archivedSourceVouches("qq") {
		t.Error("登记着的运行时来源不带插件前缀也不算一整家")
	}
	if !lyricsWinnerUncorroborated(e, decision(unprefixed.Name)) {
		t.Error("名单里只有不带前缀的运行时来源:算没有别家互证")
	}
}

// 金标集每一首:冠军被运行时登记的来源转发(时间轴挪开、原样、一早一晚两份),或者有一个运行时登记的来源说纯音乐时,
// 决策层对内置来源的输出跟没有它时一样。
func TestRuntimeMirrorLeavesDecisionsOnGolden(t *testing.T) {
	useDynamicLyricProviders(t, consensusMirrorProviders()...)
	reg := lyricProviders()
	type outcome struct {
		winner, kept, usable, language string
		marker, rounds, roma           bool
		isrcRef                        int
		keeps                          string
	}
	read := func(round consensusRound, ranked []scoredLyricCandidateResult, entries []enrichEntry) outcome {
		o := outcome{marker: scoredHasInstrumentalMarker(ranked), roma: needsRomanizationRetry(ranked),
			rounds:  corroboratingLyricSourceCount(ranked) < min(3, enabledWholeLyricSourceCount()),
			isrcRef: len(newISRCRetryReference(ranked))}
		usable := lyricCandidateUsable(ranked)
		for _, c := range ranked {
			if !strings.HasPrefix(c.Source, pluginSourcePrefix) && usable(c) {
				o.usable += c.Source + " "
			}
		}
		picked := pickLyricCandidate(ranked)
		if picked == nil {
			return o
		}
		o.winner, o.kept = picked.Source+"#"+goldenFingerprint(picked.Lyrics), picked.Source
		o.language = entrySongLanguage(picked.Source, picked.Lyrics, picked.LyricsRoma, ranked)
		// 先上屏的是转发来源那一份时,定案记在谁头上。
		for i := range ranked {
			if strings.HasPrefix(ranked[i].Source, pluginSourcePrefix) && usable(ranked[i]) {
				o.kept = keepShownLyrics(ranked, picked, &ranked[i]).Source
				break
			}
		}
		for _, e := range entries {
			contradicted := rescoreCurrentContradicted(e.Lyrics.String(), e.LyricsSource, ranked, picked)
			o.keeps += e.LyricsSource
			for _, v := range []bool{contradicted, rescoreKeepsLyrics(e, ranked, picked, false, contradicted),
				lyricsUpgradeApplies(e, ranked, picked, round.durationSecs), rescoreTurnsInstrumental(e, ranked), rescoreCurrentTimelineOff(e, ranked)} {
				o.keeps += map[bool]string{true: "1", false: "0"}[v]
			}
			o.keeps += " "
		}
		return o
	}
	for _, fx := range loadGoldenFixtures(t) {
		t.Run(fx.ID, func(t *testing.T) {
			applyGoldenSettings(t, fx)
			round := goldenConsensusRound(fx)
			base := rankLyricSourceResultsWith(builtinLyricRegistry(), round.artist, round.title, round.album, round.durationSecs, round.raw)
			var entries []enrichEntry
			usable := lyricCandidateUsable(base)
			for _, c := range base {
				if !usable(c) {
					continue
				}
				e := enrichEntry{LyricsSource: c.Source, LyricsScore: c.Score, DurationSecs: round.durationSecs, ResolvedDurationSecs: round.durationSecs}
				e.Lyrics, e.LyricsYRC, e.LyricsTr, e.LyricsRoma, e.LyricsTrLang = bt(c.Lyrics), bt(c.LyricsYRC), bt(c.LyricsTr), bt(c.LyricsRoma), c.LyricsTrLang
				e.stampLyricsScoring()
				entries = append(entries, e)
			}
			want := read(round, base, entries)
			trials := map[string]map[string]lyricSourceResult{}
			if p := pickLyricCandidate(base); p != nil {
				for name, shifts := range map[string][]int{"挪开": {consensusMirrorShiftMs}, "原样": {0}, "一早一晚": {consensusMirrorShiftMs, -2 * consensusMirrorShiftMs}} {
					raw, ok := round.withMirrors(p.Source, shifts...)
					if !ok {
						t.Fatalf("用例前提:冠军 %s 有带时间轴的正文可转发", p.Source)
					}
					trials["冠军被转发("+name+")"] = raw
				}
			}
			claims := map[string]lyricSourceResult{}
			for s, v := range round.raw {
				claims[s] = v
			}
			claims[consensusMirrorA] = lyricSourceResult{source: consensusMirrorA, instrumental: true, matchTitle: round.title, matchArtist: round.artist}
			trials["它说纯音乐"] = claims
			for name, raw := range trials {
				if got := read(round, rankLyricSourceResultsWith(reg, round.artist, round.title, round.album, round.durationSecs, raw), entries); got != want {
					t.Errorf("%s:决策层的输出变了\n得到 %+v\n期望 %+v", name, got, want)
				}
			}
		})
	}
}
