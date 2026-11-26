package main

import (
	"fmt"
	"reflect"
	"slices"
	"strings"
	"testing"
)

// 批级步骤里拿「别家也这么说」当旁证的几处只认算一整家的来源(lyricProviderRegistry.wholeSource):运行时登记的来源在不在场,
// 编在核心里的来源的候选分数、分项、正文都一样。见 09 章决策 465。

// wholeSourceRegistry:内置来源加两个运行时登记的来源(consensusMirrorA / consensusMirrorB)的登记表。
func wholeSourceRegistry(t *testing.T) *lyricProviderRegistry {
	t.Helper()
	useDynamicLyricProviders(t, consensusMirrorProviders()...)
	return lyricProviders()
}

func TestWholeSource(t *testing.T) {
	reg := wholeSourceRegistry(t)
	for _, d := range builtinLyricRegistry().descriptors {
		if !reg.wholeSource(d.Name) {
			t.Errorf("编在核心里的来源 %s 该算一整家", d.Name)
		}
	}
	if reg.wholeSource(consensusMirrorA) || reg.wholeSource(consensusMirrorB) {
		t.Error("运行时登记的来源不算一整家")
	}
	if !reg.wholeSource("not-registered") {
		t.Error("没登记的名字算一整家")
	}
	if half := consensusWeightRegistry(map[string]ConsensusWeight{"h": consensusWeightHalf}, "f", "h"); !half.wholeSource("f") || half.wholeSource("h") {
		t.Error("半家那一档不算一整家")
	}
}

// 末句互证:运行时登记的来源的末句印证不了别人、证伪不了别人,也没有人印证它。
func TestCorroboratedEndingsCountWholeSourcesOnly(t *testing.T) {
	reg := wholeSourceRegistry(t)
	early := func(shiftMs int) string { return megalobizShiftedLRC(12, 10000, 8000, shiftMs) } // 末句 98 秒
	full := megalobizShiftedLRC(12, 10000, 20000, 0)                                           // 末句 230 秒
	const local = 240.0
	for name, tc := range map[string]struct {
		cands []lyricCandidate
		want  []string
	}{
		"两个内置互证、它不进名单": {[]lyricCandidate{{source: "kugou", lyrics: early(0)}, {source: "qq", lyrics: early(200)}, {source: consensusMirrorA, lyrics: early(100)}},
			[]string{"kugou", "qq"}},
		"只有它跟一个内置落在同一刻:谁都没被印证": {[]lyricCandidate{{source: "kugou", lyrics: early(0)}, {source: consensusMirrorA, lyrics: early(100)}}, nil},
		"两个它互相也不印证":            {[]lyricCandidate{{source: consensusMirrorA, lyrics: early(0)}, {source: consensusMirrorB, lyrics: early(100)}}, nil},
		"它的末句贴着曲长:证伪不了内置的互证": {[]lyricCandidate{{source: "kugou", lyrics: early(0)}, {source: "qq", lyrics: early(200)}, {source: consensusMirrorA, lyrics: full}},
			[]string{"kugou", "qq"}},
		"内置的末句贴着曲长:照旧证伪": {[]lyricCandidate{{source: "kugou", lyrics: early(0)}, {source: "qq", lyrics: early(200)}, {source: "netease", lyrics: full}}, nil},
	} {
		got := corroboratedEndings(reg, tc.cands, local)
		var names []string
		for s := range got {
			names = append(names, s)
		}
		slices.Sort(names)
		if !slices.Equal(names, tc.want) {
			t.Errorf("%s:被印证的是 %v,期望 %v", name, names, tc.want)
		}
	}
}

// 正文共识的时长闸(批里有人末句贴着曲长时,自己不贴的领不到共识分):贴着曲长的只有运行时登记的来源时不关闸。
func TestConsensusDurationGateIgnoresRuntimeSources(t *testing.T) {
	reg := wholeSourceRegistry(t)
	early := func(shiftMs int) string { return megalobizShiftedLRC(12, 10000, 8000, shiftMs) }
	full := megalobizShiftedLRC(12, 10000, 20000, 0)
	count := func(fitting string) int {
		cands := []lyricCandidate{{source: "kugou", lyrics: early(0)}, {source: "qq", lyrics: early(200)}, {source: fitting, lyrics: full}}
		peers, _ := contentConsensusPeers(reg, "A", "Song", cands, 240)
		return reg.consensusPeerCount("kugou", peers["kugou"])
	}
	if got := count(consensusMirrorA); got != 1 {
		t.Errorf("贴着曲长的是运行时登记的来源:酷狗照旧有 QQ 一家互证,得到 %d", got)
	}
	if got := count("netease"); got != 0 {
		t.Errorf("贴着曲长的是内置来源:酷狗领不到共识,得到 %d", got)
	}
}

// wsWordsLRC:lines 行、每行 perLine 个互不相同的词。
func wsWordsLRC(lines, perLine int) string {
	var b strings.Builder
	for i := 0; i < lines; i++ {
		b.WriteString(formatLRCStamp(10000 + i*4000))
		for w := 0; w < perLine; w++ {
			b.WriteString(tlWord(i*perLine+w) + " ")
		}
		b.WriteString("\n")
	}
	return b.String()
}

// 行数参照(每行词数的中位)只在算一整家的来源里取;一个够格的一整家来源都没有时,运行时登记的来源用全部候选的中位。
func TestLineScoreReferenceCountsWholeSourcesOnly(t *testing.T) {
	reg := wholeSourceRegistry(t)
	for name, tc := range map[string]struct {
		cands []lyricCandidate
		want  []float64
	}{
		"两个它压不动内置的参照": {[]lyricCandidate{{source: "kugou", lyrics: wsWordsLRC(6, 4)}, {source: consensusMirrorA, lyrics: wsWordsLRC(12, 2)}, {source: consensusMirrorB, lyrics: wsWordsLRC(12, 2)}},
			[]float64{4, 4, 4}},
		"内置之间照旧取中位": {[]lyricCandidate{{source: "kugou", lyrics: wsWordsLRC(6, 4)}, {source: "qq", lyrics: wsWordsLRC(12, 2)}, {source: consensusMirrorA, lyrics: wsWordsLRC(8, 6)}},
			[]float64{3, 3, 3}},
		"只有它们:用它们自己的中位":       {[]lyricCandidate{{source: consensusMirrorA, lyrics: wsWordsLRC(12, 2)}, {source: consensusMirrorB, lyrics: wsWordsLRC(6, 4)}}, []float64{3, 3}},
		"内置不够行数:内置没有参照,它用自己的": {[]lyricCandidate{{source: "kugou", lyrics: wsWordsLRC(3, 4)}, {source: consensusMirrorA, lyrics: wsWordsLRC(12, 2)}}, []float64{0, 2}},
		"内置是纯文本:同上":           {[]lyricCandidate{{source: "kugou", lyrics: wsWordsLRC(6, 4), plainTextOnly: true}, {source: consensusMirrorA, lyrics: wsWordsLRC(12, 2)}}, []float64{0, 2}},
		"一个候选都不够格":            {[]lyricCandidate{{source: "kugou", lyrics: wsWordsLRC(3, 4)}, {source: consensusMirrorA, lyrics: wsWordsLRC(4, 2)}}, []float64{0, 0}},
	} {
		applyLineScoreReference(reg, tc.cands)
		var got []float64
		for _, c := range tc.cands {
			got = append(got, c.lineWordsRef)
		}
		if !slices.Equal(got, tc.want) {
			t.Errorf("%s:各候选的参照 %v,期望 %v", name, got, tc.want)
		}
	}
	if lineWordsMedian(nil) != 0 || lineWordsMedian([]float64{5}) != 5 || lineWordsMedian([]float64{9, 1, 4}) != 4 || lineWordsMedian([]float64{8, 2, 4, 6}) != 5 {
		t.Error("lineWordsMedian:空是 0,奇数个取中间,偶数个取中间两个的平均")
	}
}

// 时间轴的锚点只在算一整家的来源里取:运行时登记的来源自报曲长对得上也不当锚点,只被锚点判;扣完之后的第一名也只在
// 算一整家的来源里找。
func TestTimelineAnchorsAreWholeSourcesOnly(t *testing.T) {
	reg := wholeSourceRegistry(t)
	if !reg.timelineAnchor(tlResult("soda", 900, 281, tlLRC(20, tlConst(0)), ""), 281) || reg.timelineAnchor(tlResult(consensusMirrorA, 900, 281, tlLRC(20, tlConst(0)), ""), 281) ||
		reg.timelineAnchor(tlResult("soda", 900, 295, tlLRC(20, tlConst(0)), ""), 281) {
		t.Fatal("锚点:够格的内置来源是,够格的运行时登记来源不是,不够格的都不是")
	}
	shifted := func(source string, score int) scoredLyricCandidateResult {
		return tlResult(source, score, 295, tlLRC(20, tlConst(10000)), tlYRC(20, tlConst(10000)))
	}
	for name, tc := range map[string]struct {
		batch []scoredLyricCandidateResult
		want  []string
	}{
		"它凑不成第二个锚点": {[]scoredLyricCandidateResult{shifted("netease", 1068), tlResult("soda", 985, 280.77, tlLRC(20, tlConst(0)), ""),
			tlResult(consensusMirrorA, 973, 281, tlLRC(20, tlConst(150)), "")}, nil},
		"它跟锚点对得上:不扣它":         {append(tlShiftedWinnerBatch(), tlResult(consensusMirrorA, 500, 0, tlLRC(20, tlConst(200)), "")), []string{"netease"}},
		"它错开了:跟着扣":            {append(tlShiftedWinnerBatch(), shifted(consensusMirrorA, 500)), []string{consensusMirrorA, "netease"}},
		"它错开了还排在最前:内置的照扣、它也扣": {append(tlShiftedWinnerBatch(), shifted(consensusMirrorA, 3000)), []string{consensusMirrorA, "netease"}},
		"内置的第一名对不上基准:整批不动,连它一起": {[]scoredLyricCandidateResult{shifted("netease", 2000), tlResult("soda", 985, 280.77, tlLRC(20, tlConst(0)), ""),
			tlResult("kugou", 973, 280, tlLRC(20, tlConst(150)), ""), shifted(consensusMirrorA, 500)}, nil},
	} {
		applyTimelineOffsetPenalty(reg, tc.batch, 281)
		var got []string
		for s := range tlPenalized(tc.batch) {
			got = append(got, s)
		}
		slices.Sort(got)
		want := slices.Sorted(slices.Values(tc.want))
		if !slices.Equal(got, want) {
			t.Errorf("%s:吃了 timelineOffset 的是 %v,期望 %v", name, got, want)
		}
	}
}

func TestTimelineIntrusionAnchorsAreWholeSourcesOnly(t *testing.T) {
	reg := wholeSourceRegistry(t)
	intruder := func(source string, score int) scoredLyricCandidateResult {
		return tiResult(source, score, 0, tiSong(tiCopiedChorus()...))
	}
	for name, tc := range map[string]struct {
		batch []scoredLyricCandidateResult
		want  []string
	}{
		"它凑不成第二家参照": {[]scoredLyricCandidateResult{tiResult(lyricSourceKuwo, 1247, 130.4, tiSong(tiCopiedChorus()...)), tiResult(lyricSourceKugou, 1237, 130, tiSong()),
			tiResult(consensusMirrorA, 1211, 130.1, tiSong())}, nil},
		"它在间奏里多出一段:跟着扣": {[]scoredLyricCandidateResult{intruder(lyricSourceKuwo, 1247), tiResult(lyricSourceKugou, 1237, 130, tiSong()),
			tiResult(lyricSourceNetease, 1211, 130.1, tiSong()), intruder(consensusMirrorA, 900)}, []string{lyricSourceKuwo, consensusMirrorA}},
		"它排在最前:内置的照扣、它也扣": {[]scoredLyricCandidateResult{intruder(lyricSourceKuwo, 1247), tiResult(lyricSourceKugou, 1237, 130, tiSong()),
			tiResult(lyricSourceNetease, 1211, 130.1, tiSong()), intruder(consensusMirrorA, 3000)}, []string{lyricSourceKuwo, consensusMirrorA}},
	} {
		applyTimelineIntrusionPenalty(reg, tc.batch, tiLocal)
		var got []string
		for s := range tiPenalized(tc.batch) {
			got = append(got, s)
		}
		slices.Sort(got)
		want := slices.Sorted(slices.Values(tc.want))
		if !slices.Equal(got, want) {
			t.Errorf("%s:吃了 timelineIntrusion 的是 %v,期望 %v", name, got, want)
		}
	}
}

// 自报曲长的收紧档要有锚点才扣:锚点只认算一整家的来源;运行时登记的来源自己照样被扣。
func TestSourceDurationNearMissAnchorsAreWholeSourcesOnly(t *testing.T) {
	reg := wholeSourceRegistry(t)
	onlyRuntimeAnchor := []scoredLyricCandidateResult{nearMissCand("kugou", 1185, 213), nearMissCand(consensusMirrorA, 1129, 189.08)}
	applySourceDurationNearMissPenalty(reg, onlyRuntimeAnchor, 189.1)
	if onlyRuntimeAnchor[0].Score != 1185 || len(onlyRuntimeAnchor[0].ScoreTerms) != 0 {
		t.Errorf("对得上曲长的只有运行时登记的来源:不算有锚点,酷狗不该扣,得到 %d %v", onlyRuntimeAnchor[0].Score, onlyRuntimeAnchor[0].ScoreTerms)
	}
	judged := []scoredLyricCandidateResult{nearMissCand(consensusMirrorA, 1185, 213), nearMissCand("netease", 1129, 189.08)}
	applySourceDurationNearMissPenalty(reg, judged, 189.1)
	if judged[0].Score != 1185-sourceDurationNearMissPenalty || judged[1].Score != 1129 {
		t.Errorf("有内置的锚点时它照样被扣,得到 %d / %d", judged[0].Score, judged[1].Score)
	}
}

// 近似同分:分组、声部、目标只在算一整家的来源里定,它们的分和先后跟没有运行时登记的来源时一样;运行时登记的来源对得上
// 哪一组的领头就挂在那一组上,duration、lines 分改成跟目标一样,排在目标前面的再让 1 分。
func TestDurationNearTieAttachesRuntimeSources(t *testing.T) {
	reg := wholeSourceRegistry(t)
	a, b := consensusMirrorA, consensusMirrorB
	for _, tc := range []struct {
		name  string
		batch []scoredLyricCandidateResult
		want  []string
	}{
		{"只有一份内置、转发的末句更贴曲长:改成一样、不压过它",
			[]scoredLyricCandidateResult{dtResult("qq", 264, 34, dtLRC(0), dtCommon...), dtResult(a, 266, 34, dtLRC(0.25), dtCommon...)},
			[]string{"qq:1098", a + ":1098"}},
		{"转发排在它前面:让 1 分",
			[]scoredLyricCandidateResult{dtResult(a, 266, 34, dtLRC(0.25), dtCommon...), dtResult("qq", 264, 34, dtLRC(0), dtCommon...)},
			[]string{"qq:1098", a + ":1097"}},
		{"两个转发加原件:不成三个声部,原件不动",
			[]scoredLyricCandidateResult{dtResult("qq", 264, 34, dtLRC(0), dtCommon...), dtResult(a, 266, 34, dtLRC(0.25), dtCommon...), dtResult(b, 268, 34, dtLRC(0.5), dtCommon...)},
			[]string{"qq:1098", a + ":1098", b + ":1098"}},
		{"分低、行数多的转发也改成一样",
			[]scoredLyricCandidateResult{dtResult("qq", 264, 34, dtLRC(0), dtCommon...), dtResult(a, 250, 37, dtLRC(0.25), dtCommon...)},
			[]string{"qq:1098", a + ":1098"}},
		{"内置两个声部照旧挑早的,转发跟着目标",
			[]scoredLyricCandidateResult{dtResult("qq", 266, 34, dtLRC(0.4), dtCommon...), dtResult("soda", 264, 34, dtLRC(0), dtCommon...), dtResult(a, 270, 36, dtLRC(0.2), dtCommon...)},
			[]string{"soda:1100", "qq:1100", a + ":1100"}},
		{"内置三个声部照旧挑居中的:排在目标前面的转发让 1 分,排在目标后面的不让",
			[]scoredLyricCandidateResult{dtResult(a, 270, 34, dtLRC(0.1), dtCommon...), dtResult("netease", 262, 34, dtLRC(-0.2), dtCommon...), dtResult("qq", 264, 34, dtLRC(0), dtCommon...),
				dtResult(b, 270, 34, dtLRC(0.6), dtCommon...), dtResult("migu", 266, 34, dtLRC(0.3), dtCommon...)},
			[]string{"qq:1100", "netease:1100", b + ":1100", "migu:1100", a + ":1099"}},
		{"只有转发:它们之间照原来的规则",
			[]scoredLyricCandidateResult{dtResult(a, 266, 34, dtLRC(0.4), dtCommon...), dtResult(b, 264, 34, dtLRC(0), dtCommon...)},
			[]string{b + ":1100", a + ":1100"}},
		{"别的分项不一样的不挂靠",
			[]scoredLyricCandidateResult{dtResult("qq", 264, 34, dtLRC(0), dtCommon...), dtResult(a, 266, 34, dtLRC(0.25), dtCommon[0], dtCommon[1])},
			[]string{"qq:1098", a + ":850"}},
		{"整首差出一秒以上的不挂靠",
			[]scoredLyricCandidateResult{dtResult("qq", 264, 34, dtLRC(0), dtCommon...), dtResult(a, 266, 34, dtLRC(3), dtCommon...)},
			[]string{a + ":1100", "qq:1098"}},
		{"行数分差出 3 分以上的不挂靠",
			[]scoredLyricCandidateResult{dtResult("qq", 264, 34, dtLRC(0), dtCommon...), dtResult(a, 266, 38, dtLRC(0.25), dtCommon...)},
			[]string{a + ":1104", "qq:1098"}},
		{"挂不上内置那一组的两个转发自己成组",
			[]scoredLyricCandidateResult{dtResult("qq", 264, 34, dtLRC(0), dtCommon...), dtResult(a, 266, 34, dtLRC(3.4), dtCommon...), dtResult(b, 264, 34, dtLRC(3), dtCommon...)},
			[]string{b + ":1100", a + ":1100", "qq:1098"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var builtin []scoredLyricCandidateResult
			for _, r := range tc.batch {
				if reg.wholeSource(r.Source) {
					builtin = append(builtin, r)
				}
			}
			applyDurationNearTie(reg, builtin, 180)
			applyDurationNearTie(reg, tc.batch, 180)
			if got := dtSortedSources(tc.batch); !slices.Equal(got, tc.want) {
				t.Errorf("排序后 %v\n期望 %v", got, tc.want)
			}
			var after []scoredLyricCandidateResult
			for _, r := range tc.batch {
				if reg.wholeSource(r.Source) {
					after = append(after, r)
				}
				sum := 0
				for _, term := range r.ScoreTerms {
					sum += term.Points
				}
				if max(sum, 1) != r.Score {
					t.Errorf("%s 分数 %d 跟分项之和 %d 对不上", r.Source, r.Score, sum)
				}
			}
			if !reflect.DeepEqual(after, builtin) {
				t.Errorf("内置候选的分项和先后该跟没有转发时一样\n得到 %v\n期望 %v", dtSortedSources(after), dtSortedSources(builtin))
			}
		})
	}
}

func TestLevelDurationTieTerms(t *testing.T) {
	host := dtResult("qq", 264, 34, "", dtCommon...)
	r := dtResult(consensusMirrorA, 270, 30, "", dtCommon...)
	levelDurationTieTerms(&r, host, false)
	if r.Score != host.Score || scoreTermPoints(r.ScoreTerms, scoreTermDuration) != 264 || scoreTermPoints(r.ScoreTerms, scoreTermLines) != 34 {
		t.Errorf("改成跟目标一样:%d %v", r.Score, r.ScoreTerms)
	}
	levelDurationTieTerms(&r, host, true)
	if r.Score != host.Score-1 || scoreTermPoints(r.ScoreTerms, scoreTermDuration) != 263 {
		t.Errorf("让 1 分:%d %v", r.Score, r.ScoreTerms)
	}
	noLines := scoredLyricCandidateResult{Source: consensusMirrorA, Score: 270, ScoreTerms: []scoreTerm{{Kind: scoreTermDuration, Points: 270}}}
	levelDurationTieTerms(&noLines, host, false)
	if noLines.Score != 298 || scoreTermPoints(noLines.ScoreTerms, scoreTermLines) != 34 {
		t.Errorf("原本没有 lines 项的补上:%d %v", noLines.Score, noLines.ScoreTerms)
	}
}

// 纯音乐标记的附议只数算一整家的来源。
func TestInstrumentalSecondingCountsWholeSourcesOnly(t *testing.T) {
	reg := wholeSourceRegistry(t)
	claim := func(source string) lyricSourceResult {
		return lyricSourceResult{source: source, instrumental: true, matchTitle: "Song", matchArtist: "A"}
	}
	marker := func(sources ...string) scoredLyricCandidateResult {
		raw := map[string]lyricSourceResult{}
		for _, s := range sources {
			raw[s] = claim(s)
		}
		for _, r := range rankLyricSourceResultsWith(reg, "A", "Song", "Album", 200, raw) {
			if r.Instrumental {
				return r
			}
		}
		t.Fatalf("%v 都说纯音乐,却没有标记", sources)
		return scoredLyricCandidateResult{}
	}
	if m := marker(lyricSourceLRCLIB, consensusMirrorA); m.Source != lyricSourceLRCLIB || m.instrumentalSeconded {
		t.Errorf("LRCLIB 加运行时登记的来源:标记记在 LRCLIB 头上、不算有人附议,得到 %s seconded=%v", m.Source, m.instrumentalSeconded)
	}
	if m := marker(lyricSourceLRCLIB, "qq", consensusMirrorA); m.Source != lyricSourceLRCLIB || !m.instrumentalSeconded {
		t.Errorf("两个内置来源都说:照旧算附议,得到 %s seconded=%v", m.Source, m.instrumentalSeconded)
	}
	if m := marker(consensusMirrorA, consensusMirrorB); !strings.HasPrefix(m.Source, pluginSourcePrefix) || m.instrumentalSeconded {
		t.Errorf("只有两个运行时登记的来源说:标记照出、不算附议,得到 %s seconded=%v", m.Source, m.instrumentalSeconded)
	}
}

// 重音字母旁多切的空格:运行时登记的来源的文字不给别的候选作证,只给它自己那一份作证;内置候选的文字照旧给它作证。
func TestAccentSplitEvidenceComesFromWholeSources(t *testing.T) {
	reg := wholeSourceRegistry(t)
	withAccentCacheWords(t)
	damaged := "[00:16.27]Aus der groß en traumfabrik"
	clean := "Aus der großen Traumfabrik."
	cands := []lyricCandidate{{source: "kugou", lyrics: damaged}, {source: consensusMirrorA, lyrics: clean, plainTextOnly: true}}
	repairCandidateAccentSplits(reg, cands)
	if cands[0].lyrics != damaged || cands[1].lyrics != clean {
		t.Errorf("运行时登记的来源不给内置候选作证:%q / %q", cands[0].lyrics, cands[1].lyrics)
	}
	cands = []lyricCandidate{{source: consensusMirrorA, lyrics: damaged}, {source: "lrclib", lyrics: clean, plainTextOnly: true}}
	repairCandidateAccentSplits(reg, cands)
	if cands[0].lyrics != "[00:16.27]Aus der großen traumfabrik" {
		t.Errorf("内置候选给它作证:%q", cands[0].lyrics)
	}
	cands = []lyricCandidate{{source: consensusMirrorA, lyrics: damaged}, {source: consensusMirrorB, lyrics: clean, plainTextOnly: true}}
	repairCandidateAccentSplits(reg, cands)
	if cands[0].lyrics != damaged {
		t.Errorf("两个运行时登记的来源互相不作证:%q", cands[0].lyrics)
	}
	ownYRC := "[16270,1000](16270,200,0)Aus (16470,200,0)der (16670,200,0)groß(16870,200,0)en (17070,200,0)traumfabrik"
	cands = []lyricCandidate{{source: consensusMirrorA, lyrics: damaged, wordTimingYRC: ownYRC}}
	repairCandidateAccentSplits(reg, cands)
	if cands[0].lyrics != "[00:16.27]Aus der großen traumfabrik" || cands[0].wordTimingYRC != ownYRC {
		t.Errorf("它自己的逐字给自己的整行作证:%q / %q", cands[0].lyrics, cands[0].wordTimingYRC)
	}
}

// 本地是哪个语种版本只拿算一整家的来源的候选来推;推出来的判决运行时登记的来源照吃。
func TestLanguageVersionInferenceUsesWholeSourcesOnly(t *testing.T) {
	reg := wholeSourceRegistry(t)
	cantonese := lyricCandidate{source: "qq", title: "K歌之王", album: "打得火热", sourceReportedDurationSecs: 222, language: songLanguageCantonese}
	mandarin := func(source string) lyricCandidate {
		return lyricCandidate{source: source, title: "K歌之王", album: "2003演唱会", sourceReportedDurationSecs: 218, language: songLanguageMandarin}
	}
	cands := []lyricCandidate{cantonese, mandarin(consensusMirrorA)}
	applyLanguageVersionVerdicts(reg, "K歌之王", "七 (新歌+精选)", 222.351, cands)
	if cands[0].languageVersionAgrees || cands[0].languageVersionMismatch || cands[1].languageVersionAgrees || cands[1].languageVersionMismatch {
		t.Errorf("另一个语种只有运行时登记的来源在报:不推,两条都不下判决,得到 %+v / %+v", cands[0], cands[1])
	}
	cands = []lyricCandidate{cantonese, mandarin("kugou"), mandarin(consensusMirrorA)}
	applyLanguageVersionVerdicts(reg, "K歌之王", "七 (新歌+精选)", 222.351, cands)
	if !cands[0].languageVersionAgrees || !cands[1].languageVersionMismatch || !cands[2].languageVersionMismatch {
		t.Errorf("内置来源推出本地是粤语:运行时登记的那条国语候选照样判不符,得到 %v %v %v", cands[0].languageVersionAgrees, cands[1].languageVersionMismatch, cands[2].languageVersionMismatch)
	}
	if len(cands) != 3 || cands[2].source != consensusMirrorA {
		t.Error("推断用的名单是另拷的,不改调用方那一份")
	}
}

// wsBuiltinRows:一次排序里不是运行时登记来源的每一行(候选和标记),写成文本:分数、分项、正文和逐字的指纹、标记。
func wsBuiltinRows(ranked []scoredLyricCandidateResult) []string {
	var rows []string
	for _, r := range ranked {
		if strings.HasPrefix(r.Source, pluginSourcePrefix) {
			continue
		}
		rows = append(rows, fmt.Sprintf("%s=%d[%s] lyr=%s yrc=%s inst=%v/%v nolyr=%v", r.Source, r.Score, goldenTermsString(r.ScoreTerms),
			goldenFingerprint(r.Lyrics), goldenFingerprint(r.LyricsYRC), r.Instrumental, r.instrumentalSeconded, r.TrackFoundNoLyrics))
	}
	return rows
}
