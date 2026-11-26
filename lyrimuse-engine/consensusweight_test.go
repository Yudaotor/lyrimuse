package main

import (
	"errors"
	"maps"
	"regexp"
	"slices"
	"strconv"
	"testing"
)

// 跨源正文共识里各来源算多少家(ProviderDescriptor.ConsensusWeight):编在核心里的来源一整家,运行时登记的不算。
// 见 09 章决策 459。

// consensusWeightLRC:十二行同一份正文,时间轴整体挪 shiftMs。两份差到 100 毫秒以上就不是同一份时间轴的副本,
// 各算各的信源;差在 30 毫秒以内的是副本(timelinesIdentical)。
func consensusWeightLRC(shiftMs int) string {
	return megalobizShiftedLRC(12, 10000, 8000, shiftMs)
}

// consensusWeightRegistry:一份只有假来源的登记表,名字 → 它在正文共识里的权重。
func consensusWeightRegistry(weights map[string]ConsensusWeight, names ...string) *lyricProviderRegistry {
	providers := make([]LyricProvider, 0, len(names))
	for _, n := range names {
		providers = append(providers, &stubLyricProvider{desc: &ProviderDescriptor{Name: n, ConsensusWeight: weights[n]}})
	}
	return newLyricProviderRegistry(providers)
}

func TestConsensusWeightHalves(t *testing.T) {
	for w, want := range map[ConsensusWeight]int{consensusWeightFull: 2, consensusWeightHalf: 1, consensusWeightNone: 0} {
		if got := w.halves(); got != want {
			t.Errorf("权重 %d 折成 %d 个半家,期望 %d", w, got, want)
		}
	}
	var zero ProviderDescriptor
	if zero.ConsensusWeight != consensusWeightFull {
		t.Error("描述符没写权重时是一整家")
	}
}

// 一次互证算多少家是两边权重相乘,加起来的零头舍掉。
func TestConsensusPeerCountMultipliesBothSides(t *testing.T) {
	half, none := consensusWeightHalf, consensusWeightNone
	reg := consensusWeightRegistry(map[string]ConsensusWeight{"h1": half, "h2": half, "h3": half, "h4": half, "h5": half, "n1": none},
		"f1", "f2", "f3", "f4", "f5", "h1", "h2", "h3", "h4", "h5", "n1")
	for _, c := range []struct {
		source string
		peers  []string
		want   int
	}{
		{"f1", nil, 0},
		{"f1", []string{"f2"}, 1},
		{"f1", []string{"f2", "f3"}, 2},
		{"f1", []string{"f2", "f3", "f4"}, 3},
		// 一整家的候选:一个半家的印证不够一家,两个才够。
		{"f1", []string{"h1"}, 0},
		{"f1", []string{"h1", "h2"}, 1},
		{"f1", []string{"h1", "h2", "h3"}, 1},
		{"f1", []string{"f2", "h1"}, 1},
		{"f1", []string{"f2", "h1", "h2"}, 2},
		// 半家的候选:两个一整家的才凑成一家,四个才两家。
		{"h1", []string{"f1"}, 0},
		{"h1", []string{"f1", "f2"}, 1},
		{"h1", []string{"f1", "f2", "f3"}, 1},
		{"h1", []string{"f1", "f2", "f3", "f4"}, 2},
		// 半家跟半家互证是四分之一家。
		{"h1", []string{"h2"}, 0},
		{"h1", []string{"h2", "h3", "h4"}, 0},
		{"h1", []string{"h2", "h3", "h4", "h5"}, 1},
		{"h1", []string{"f1", "h2"}, 0},
		{"h1", []string{"f1", "h2", "h3"}, 1},
		// 不算的那一档:它印证别人、别人印证它都是零。
		{"f1", []string{"n1"}, 0},
		{"f1", []string{"f2", "n1"}, 1},
		{"n1", []string{"f1", "f2", "f3", "f4"}, 0},
		// 没登记的名字是一整家。
		{"ghost", []string{"f1", "another-ghost"}, 2},
		{"f1", []string{"ghost"}, 1},
		{"h1", []string{"ghost", "f1"}, 1},
	} {
		if got := reg.consensusPeerCount(c.source, c.peers); got != c.want {
			t.Errorf("%s 被 %v 印证:算 %d 家,期望 %d", c.source, c.peers, got, c.want)
		}
	}
}

// 编在核心里的来源都是一整家:名单有几项就是几家。运行时登记了别的来源也不影响内置的那一份。
func TestBuiltinSourcesCountEveryPeerWhole(t *testing.T) {
	useDynamicLyricProviders(t, newDynamicStub("relay:present", nil))
	for _, reg := range []*lyricProviderRegistry{builtinLyricRegistry(), lyricProviders()} {
		var names []string
		for _, d := range reg.descriptors {
			if d.Origin != originBuiltin {
				continue
			}
			if d.ConsensusWeight != consensusWeightFull {
				t.Errorf("%s 是编在核心里的,ConsensusWeight 应是一整家", d.Name)
			}
			names = append(names, d.Name)
		}
		if len(names) < len(lyricSourceNames) {
			t.Fatalf("用例前提:内置来源不少于联网源的 %d 个,得到 %d 个", len(lyricSourceNames), len(names))
		}
		for i, s := range names {
			peers := slices.Concat(names[:i], names[i+1:])
			for n := 0; n <= len(peers); n++ {
				if got := reg.consensusPeerCount(s, peers[:n]); got != n {
					t.Fatalf("%s 被 %d 个内置来源印证,算成 %d 家", s, n, got)
				}
			}
		}
	}
}

// consensusWeightRound:几个来源交同一份正文,时间轴各挪各的。
func consensusWeightRound(shifts map[string]int) map[string]lyricSourceResult {
	raw := map[string]lyricSourceResult{}
	for s, shift := range shifts {
		raw[s] = lyricSourceResult{source: s, lyr: consensusWeightLRC(shift), matchTitle: "测试", matchArtist: "歌手"}
	}
	return raw
}

// consensusTermsIn:按 reg 排序,各来源拿到的共识分。
func consensusTermsIn(t *testing.T, reg *lyricProviderRegistry, raw map[string]lyricSourceResult) (map[string]int, []scoredLyricCandidateResult) {
	t.Helper()
	ranked := rankLyricSourceResultsWith(reg, "歌手", "测试", "", 0, raw)
	return consensusTermsOf(t, ranked, len(raw)), ranked
}

func consensusTermsOf(t *testing.T, ranked []scoredLyricCandidateResult, want int) map[string]int {
	t.Helper()
	out := map[string]int{}
	for _, r := range ranked {
		if r.Score < 0 {
			t.Fatalf("用例前提:%s 该是能用的候选,得到 %d %v", r.Source, r.Score, r.ScoreTerms)
		}
		out[r.Source] = scoreTermPoints(r.ScoreTerms, scoreTermConsensus)
	}
	if len(out) != want {
		t.Fatalf("用例前提:%d 个来源各一条候选,得到 %v", want, out)
	}
	return out
}

// consensusTerms:按当前生效的登记表排序,各来源拿到的共识分。再过一遍合并(mergeLyricCandidateRounds),两条流水线给的要一样。
func consensusTerms(t *testing.T, raw map[string]lyricSourceResult) map[string]int {
	t.Helper()
	got, ranked := consensusTermsIn(t, lyricProviders(), raw)
	if merged := consensusTermsOf(t, mergeLyricCandidateRounds("歌手", "测试", "", 0, ranked, nil), len(raw)); !maps.Equal(merged, got) {
		t.Errorf("过合并之后的共识分 %v,排序时是 %v", merged, got)
	}
	return got
}

// 运行时登记的来源走真的登记入口,整轮排序里的共识分:它跟内置来源互证,两边都不因为它多拿;内置来源之间照旧互相印证;
// 几个运行时登记的来源互证、合起来印证一个内置来源,都不算数。没人互证的照常是能用的候选。
func TestRuntimeSourceDoesNotCountInContentConsensus(t *testing.T) {
	const one, two = "relay:one", "relay:two"
	useDynamicLyricProviders(t, newDynamicStub(one, nil), newDynamicStub(two, nil))
	for _, c := range []struct {
		name   string
		shifts map[string]int
		want   map[string]int
	}{
		{"内置 + 内置", map[string]int{lyricSourceLRCLIB: 0, lyricSourceQQ: 200},
			map[string]int{lyricSourceLRCLIB: 150, lyricSourceQQ: 150}},
		{"内置三家", map[string]int{lyricSourceLRCLIB: 0, lyricSourceQQ: 200, lyricSourceKugou: 400},
			map[string]int{lyricSourceLRCLIB: 250, lyricSourceQQ: 250, lyricSourceKugou: 250}},
		{"运行时登记的 + 一个内置", map[string]int{lyricSourceLRCLIB: 0, one: 200},
			map[string]int{lyricSourceLRCLIB: 0, one: 0}},
		{"运行时登记的 + 两个内置", map[string]int{lyricSourceLRCLIB: 0, lyricSourceQQ: 200, one: 400},
			map[string]int{lyricSourceLRCLIB: 150, lyricSourceQQ: 150, one: 0}},
		{"运行时登记的 + 四个内置", map[string]int{lyricSourceLRCLIB: 0, lyricSourceQQ: 200, lyricSourceKugou: 400, lyricSourceKuwo: 600, one: 800},
			map[string]int{lyricSourceLRCLIB: 250, lyricSourceQQ: 250, lyricSourceKugou: 250, lyricSourceKuwo: 250, one: 0}},
		{"两个运行时登记的", map[string]int{one: 0, two: 200},
			map[string]int{one: 0, two: 0}},
		{"两个运行时登记的 + 一个内置", map[string]int{lyricSourceLRCLIB: 0, one: 200, two: 400},
			map[string]int{lyricSourceLRCLIB: 0, one: 0, two: 0}},
		{"两个运行时登记的 + 两个内置", map[string]int{lyricSourceLRCLIB: 0, lyricSourceQQ: 200, one: 400, two: 600},
			map[string]int{lyricSourceLRCLIB: 150, lyricSourceQQ: 150, one: 0, two: 0}},
		{"只有它一个", map[string]int{one: 0},
			map[string]int{one: 0}},
	} {
		raw := consensusWeightRound(c.shifts)
		if got := consensusTerms(t, raw); !maps.Equal(got, c.want) {
			t.Errorf("%s:共识分 %v,期望 %v", c.name, got, c.want)
		}
		if len(c.shifts) == 1 {
			if picked := pickLyricCandidate(rankLyricSourceResults("歌手", "测试", "", 0, raw)); picked == nil || picked.Source != one {
				t.Errorf("%s:没人互证也照常能用,该选中它,得到 %+v", c.name, picked)
			}
		}
	}

	// 名单本身不打折:跟谁的正文一致照记,留痕里看得到。
	ranked := rankLyricSourceResults("歌手", "测试", "", 0, consensusWeightRound(map[string]int{lyricSourceLRCLIB: 0, one: 200}))
	for _, r := range ranked {
		want := map[string]string{lyricSourceLRCLIB: one, one: lyricSourceLRCLIB}[r.Source]
		if !slices.Equal(r.ConsensusPeers, []string{want}) {
			t.Errorf("%s 的互证名单 %v,期望 [%s]", r.Source, r.ConsensusPeers, want)
		}
	}
}

// 半家那一档走整轮排序:它跟一个内置来源互证,两边都不够一家;它自己要两个互不相干的内置来源印证才拿到第一档、四个才
// 第二档;两个半家互证不算数,合起来才给内置的候选添一家。
func TestHalfWeightSourceInContentConsensus(t *testing.T) {
	const one, two = consensusMirrorA, consensusMirrorB
	reg := consensusTierRegistry(t, consensusWeightHalf, "")
	for _, c := range []struct {
		name   string
		shifts map[string]int
		want   map[string]int
	}{
		{"半家 + 一个内置", map[string]int{lyricSourceLRCLIB: 0, one: 200},
			map[string]int{lyricSourceLRCLIB: 0, one: 0}},
		{"半家 + 两个内置", map[string]int{lyricSourceLRCLIB: 0, lyricSourceQQ: 200, one: 400},
			map[string]int{lyricSourceLRCLIB: 150, lyricSourceQQ: 150, one: 150}},
		{"半家 + 三个内置", map[string]int{lyricSourceLRCLIB: 0, lyricSourceQQ: 200, lyricSourceKugou: 400, one: 600},
			map[string]int{lyricSourceLRCLIB: 250, lyricSourceQQ: 250, lyricSourceKugou: 250, one: 150}},
		{"半家 + 四个内置", map[string]int{lyricSourceLRCLIB: 0, lyricSourceQQ: 200, lyricSourceKugou: 400, lyricSourceKuwo: 600, one: 800},
			map[string]int{lyricSourceLRCLIB: 250, lyricSourceQQ: 250, lyricSourceKugou: 250, lyricSourceKuwo: 250, one: 250}},
		{"两个半家", map[string]int{one: 0, two: 200},
			map[string]int{one: 0, two: 0}},
		{"两个半家 + 一个内置", map[string]int{lyricSourceLRCLIB: 0, one: 200, two: 400},
			map[string]int{lyricSourceLRCLIB: 150, one: 0, two: 0}},
		{"两个半家 + 两个内置", map[string]int{lyricSourceLRCLIB: 0, lyricSourceQQ: 200, one: 400, two: 600},
			map[string]int{lyricSourceLRCLIB: 250, lyricSourceQQ: 250, one: 150, two: 150}},
	} {
		if got, _ := consensusTermsIn(t, reg, consensusWeightRound(c.shifts)); !maps.Equal(got, c.want) {
			t.Errorf("%s:共识分 %v,期望 %v", c.name, got, c.want)
		}
	}
}

// 歌名一个字都对不上的候选,只从算一整家的互证伙伴那里继承歌名分:运行时登记的来源交同一份正文、歌名写得跟本地一样,
// 借不出去。
func TestRuntimeSourceLendsNoIdentityTerms(t *testing.T) {
	const relay = "relay:one"
	useDynamicLyricProviders(t, newDynamicStub(relay, nil))
	titleTerm := func(lender string) int {
		raw := consensusWeightRound(map[string]int{lender: 200})
		raw[lyricSourceQQ] = lyricSourceResult{source: lyricSourceQQ, lyr: consensusWeightLRC(0), matchTitle: "另一种写法", matchArtist: "歌手"}
		for _, r := range rankLyricSourceResults("歌手", "测试", "", 0, raw) {
			if r.Source == lyricSourceQQ {
				return scoreTermPoints(r.ScoreTerms, scoreTermTitleMatch)
			}
		}
		t.Fatal("用例前提:qq 该有一条候选")
		return 0
	}
	if got := titleTerm(lyricSourceLRCLIB); got != 120 {
		t.Fatalf("用例前提:互证伙伴是内置来源时继承它的歌名分 120,得到 %d", got)
	}
	if got := titleTerm(relay); got != 0 {
		t.Errorf("互证伙伴只有运行时登记的来源:不该继承歌名分,得到 %d", got)
	}
}

// 手打时间轴的源只跟算一整家的互证伙伴对时间轴:不算一整家的来源错开了不扣它,对上了也不替它免扣。
func TestHandTypedTimelinePenaltyIgnoresPartialPeers(t *testing.T) {
	reg := newLyricProviderRegistry([]LyricProvider{
		&stubLyricProvider{desc: &ProviderDescriptor{Name: "hand", HandTypedTimeline: true}},
		&stubLyricProvider{desc: &ProviderDescriptor{Name: "whole"}},
		&stubLyricProvider{desc: &ProviderDescriptor{Name: "part", ConsensusWeight: consensusWeightNone}},
	})
	base, late := megalobizShiftedLRC(20, 10000, 8000, 0), megalobizShiftedLRC(20, 10000, 8000, 3000)
	for _, c := range []struct {
		name        string
		hand        string
		peers       []string
		whole, part string
		penalised   bool
	}{
		{"只有一整家的错开", late, []string{"whole"}, base, "", true},
		{"只有不算的错开", late, []string{"part"}, "", base, false},
		{"一整家的对得上、不算的错开", late, []string{"part", "whole"}, late, base, false},
		{"一整家的错开、不算的对得上", late, []string{"part", "whole"}, base, late, true},
	} {
		batch := []scoredLyricCandidateResult{{Source: "hand", Lyrics: c.hand, Score: 800, ConsensusPeers: c.peers}}
		if c.whole != "" {
			batch = append(batch, scoredLyricCandidateResult{Source: "whole", Lyrics: c.whole, Score: 500})
		}
		if c.part != "" {
			batch = append(batch, scoredLyricCandidateResult{Source: "part", Lyrics: c.part, Score: 500})
		}
		applyHandTypedTimelinePenalty(reg, batch)
		if got := scoreTermPoints(batch[0].ScoreTerms, scoreTermTimelineOffset) != 0; got != c.penalised {
			t.Errorf("%s:扣了没有 %v,期望 %v(%v)", c.name, got, c.penalised, batch[0].ScoreTerms)
		}
	}
}

// 机器生成的歌词要有别家正文互证才留:只有一个运行时登记的来源跟它一致不够一家,照样判废;再来一个内置来源就留下。
func TestRuntimeSourceAloneDoesNotVouchForMachineLyrics(t *testing.T) {
	const relay = "relay:one"
	useDynamicLyricProviders(t, newDynamicStub(relay, nil))
	machine := "[by:" + machineLyricsCredit + "生成]\n" + consensusWeightLRC(0)
	round := func(extra ...string) map[string]lyricSourceResult {
		raw := consensusWeightRound(map[string]int{relay: 200})
		raw[lyricSourceQQ] = lyricSourceResult{source: lyricSourceQQ, lyr: machine, matchTitle: "测试", matchArtist: "歌手"}
		for i, s := range extra {
			raw[s] = lyricSourceResult{source: s, lyr: consensusWeightLRC(400 + 200*i), matchTitle: "测试", matchArtist: "歌手"}
		}
		return raw
	}
	verdict := func(raw map[string]lyricSourceResult) (rejected bool, terms []scoreTerm) {
		for _, r := range rankLyricSourceResults("歌手", "测试", "", 0, raw) {
			if r.Source == lyricSourceQQ {
				return r.Score < 0, r.ScoreTerms
			}
		}
		t.Fatal("用例前提:qq 该有一条候选")
		return false, nil
	}
	if rejected, terms := verdict(round()); !rejected || len(terms) != 1 || terms[0].Kind != scoreRejectMachineGenerated {
		t.Errorf("只有运行时登记的来源跟它一致:该按机器生成判废,得到 %v", terms)
	}
	if rejected, terms := verdict(round(lyricSourceLRCLIB)); rejected {
		t.Errorf("另有一个内置来源跟它一致:该留下,得到 %v", terms)
	}
}

// 运行时登记的来源拿不到一整家的权重:描述符里写什么权重都改成不算,换个像内置来源的名字也一样;撞内置的名字、
// 要并进别的信源家族的登记不上。
func TestRuntimeSourceCannotClaimFullWeight(t *testing.T) {
	stub := func(name string, mutate func(*ProviderDescriptor)) *stubLyricProvider {
		p := newDynamicStub(name, nil)
		if mutate != nil {
			mutate(p.desc)
		}
		return p
	}
	claimsFull := stub("lrclib-mirror", func(d *ProviderDescriptor) { d.ConsensusWeight = consensusWeightFull })
	claimsHalf := stub("qq.full", func(d *ProviderDescriptor) { d.ConsensusWeight = consensusWeightHalf })
	useDynamicLyricProviders(t, claimsFull, claimsHalf)
	reg := lyricProviders()
	for _, p := range []*stubLyricProvider{claimsFull, claimsHalf} {
		d := reg.descriptor(p.desc.Name)
		if d == nil || d.ConsensusWeight != consensusWeightNone || reg.consensusHalves(p.desc.Name) != 0 {
			t.Errorf("%s 登记之后该是不算,得到 %+v", p.desc.Name, d)
		}
	}
	if dynamicSourceConsensusWeight != consensusWeightNone {
		t.Error("运行时登记的来源在正文共识里不算;要换一档先重跑 TestConsensusWeightTiersReport、改 09 章")
	}
	if claimsFull.desc.ConsensusWeight != consensusWeightFull || claimsHalf.desc.ConsensusWeight != consensusWeightHalf {
		t.Error("登记表改的是自己那份副本,交进来的描述符原样不动")
	}
	got := consensusTerms(t, consensusWeightRound(map[string]int{lyricSourceLRCLIB: 0, "lrclib-mirror": 200}))
	if got[lyricSourceLRCLIB] != 0 || got["lrclib-mirror"] != 0 {
		t.Errorf("名字像内置来源、自称一整家的来源跟 lrclib 互证:两边都不该有共识分,得到 %v", got)
	}

	for _, c := range []struct {
		p    *stubLyricProvider
		rule string
	}{
		{stub(lyricSourceLRCLIB, nil), dynamicSourceRuleNameBuiltin},
		{stub("relay:kin", func(d *ProviderDescriptor) { d.ConsensusFamily = lyricSourceLRCLIB }), dynamicSourceRuleConsensusFamily},
		{stub("relay:kin", func(d *ProviderDescriptor) { d.ConsensusFamily = "relay:kin" }), dynamicSourceRuleConsensusFamily},
	} {
		err := setDynamicLyricProviders([]LyricProvider{c.p})
		var rejected *dynamicSourceError
		if !errors.As(err, &rejected) || rejected.Rule != c.rule {
			t.Errorf("%s(家族 %q)该按 %s 被拒,得到 %v", c.p.desc.Name, c.p.desc.ConsensusFamily, c.rule, err)
		}
	}
	if lyricProviders() != reg {
		t.Error("被拒的登记不该换掉当前生效的登记表")
	}
}

// consensusWeightCands:几条候选交同一份正文,时间轴各挪各的,先后照 order。
func consensusWeightCands(order []string, shifts map[string]int) []lyricCandidate {
	cands := make([]lyricCandidate, 0, len(order))
	for _, s := range order {
		cands = append(cands, lyricCandidate{source: s, lyrics: consensusWeightLRC(shifts[s]), title: "song", artist: "someone"})
	}
	return cands
}

// 不算一整家的来源跟谁的时间轴是同一份副本,就挂进谁家,不把别的两家连成一家。
func TestPartialSourceJoinsOneFamilyWithoutMergingOthers(t *testing.T) {
	half := consensusWeightHalf
	reg := consensusWeightRegistry(map[string]ConsensusWeight{"p": half, "q": half}, "a", "b", "t", "p", "q")
	peersOf := func(order []string, shifts map[string]int) map[string][]string {
		peers, _ := contentConsensusPeers(reg, "someone", "song", consensusWeightCands(order, shifts), 0)
		return peers
	}
	expect := func(name string, got, want map[string][]string) {
		t.Helper()
		for s, w := range want {
			if !slices.Equal(got[s], w) {
				t.Errorf("%s:%s 的互证名单 %v,期望 %v", name, s, got[s], w)
			}
		}
	}

	// a、b 的时间轴差 60 毫秒,各算各的;p 夹在中间,跟两边都只差 30 毫秒。p 挂进 a 家,a、b 照旧互相印证。
	bridged := map[string]int{"a": 0, "p": 30, "b": 60}
	expect("夹在两家中间", peersOf([]string{"p", "a", "b"}, bridged), map[string][]string{"a": {"b"}, "b": {"a"}, "p": {"b"}})
	expect("夹在两家中间,排在最后", peersOf([]string{"a", "b", "p"}, bridged), map[string][]string{"a": {"b"}, "b": {"a"}, "p": {"b"}})
	whole := consensusWeightRegistry(nil, "a", "b", "p")
	if peers, _ := contentConsensusPeers(whole, "someone", "song", consensusWeightCands([]string{"p", "a", "b"}, bridged), 0); len(peers["a"]) != 0 || len(peers["b"]) != 0 {
		t.Errorf("用例前提:三个都是一整家时,中间那个把两边连成一家、谁也不印证谁,得到 %v", peers)
	}

	// 两个不算一整家的来源互为副本、没有一整家的可挂:后一个挂到前一个那里,第三方只看到一家。
	pair := peersOf([]string{"p", "q", "t"}, map[string]int{"p": 0, "q": 10, "t": 300})
	expect("互为副本的两个", pair, map[string][]string{"p": {"t"}, "q": {"t"}, "t": {"p"}})
	if n := reg.consensusPeerCount("t", pair["t"]); n != 0 {
		t.Errorf("互为副本的两个半家只算一个半家,t 该是 0 家,得到 %d", n)
	}
	apart := peersOf([]string{"p", "q", "t"}, map[string]int{"p": 0, "q": 150, "t": 300})
	expect("各打各的时间轴的两个", apart, map[string][]string{"p": {"q", "t"}, "q": {"p", "t"}, "t": {"p", "q"}})
	if n := reg.consensusPeerCount("t", apart["t"]); n != 1 {
		t.Errorf("各打各的时间轴的两个半家合成一家,得到 %d", n)
	}

	// p 是 q 的副本、q 是 a 的副本(p、a 之间差 60 毫秒):q 挂进 a 家,p 跟着进,谁排前面都一样。
	chain := map[string]int{"p": 0, "q": 30, "a": 60, "t": 300}
	for _, order := range [][]string{{"p", "q", "a", "t"}, {"q", "p", "a", "t"}, {"a", "q", "p", "t"}} {
		got := peersOf(order, chain)
		expect("副本的副本", got, map[string][]string{"p": {"t"}, "q": {"t"}, "a": {"t"}, "t": {"a"}})
	}
	// p 挂在 a 家、q 挂在 b 家,p、q 又互为副本:两家不动,a、b 照旧互相印证。
	expect("各挂一家的两个互为副本", peersOf([]string{"p", "q", "a", "b"}, map[string]int{"a": 0, "p": 30, "q": 60, "b": 90}),
		map[string][]string{"a": {"b"}, "b": {"a"}, "p": {"b"}, "q": {"a"}})
}

// 一个信源家族在名单里的代表是权重最大的那一员,一样大取排在前面的:不算一整家的副本排在前面时,第三方看到的
// 仍是一整家。
func TestConsensusFamilyRepresentativeIsItsHeaviestMember(t *testing.T) {
	reg := consensusWeightRegistry(map[string]ConsensusWeight{"p": consensusWeightHalf}, "p", "a", "b", "t")
	shifts := map[string]int{"p": 0, "a": 0, "b": 0, "t": 300}
	for _, c := range []struct {
		order []string
		want  string
	}{
		{[]string{"p", "a", "t"}, "a"},
		{[]string{"a", "p", "t"}, "a"},
		{[]string{"a", "b", "t"}, "a"},
		{[]string{"b", "a", "t"}, "b"},
		{[]string{"p", "b", "a", "t"}, "b"},
	} {
		peers, _ := contentConsensusPeers(reg, "someone", "song", consensusWeightCands(c.order, shifts), 0)
		if !slices.Equal(peers["t"], []string{c.want}) || reg.consensusPeerCount("t", peers["t"]) != 1 {
			t.Errorf("候选先后 %v:t 的互证名单 %v,期望 [%s]、算一家", c.order, peers["t"], c.want)
		}
	}
}

var consensusRelayLRCStampRe = regexp.MustCompile(`\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]`)
var consensusRelayYRCLineRe = regexp.MustCompile(`(?m)^\[(\d+),(\d+)\]`)

// consensusRelayOf:把 source 这一份当成另一个来源转发出来的样子 —— 正文、歌名、歌手、专辑、曲长照抄,整行和逐字的
// 时间轴整体挪 shiftMs。没有带时间轴的正文可转发时 ok 为 false。
func consensusRelayOf(raw map[string]lyricSourceResult, source, as string, shiftMs int) (relay lyricSourceResult, ok bool) {
	one := unpackSourceResults(builtinLyricRegistry(), map[string]lyricSourceResult{source: raw[source]})[source]
	if one.lyr == "" || one.plainOnly || one.instrumental {
		return lyricSourceResult{}, false
	}
	bump := func(s string) string {
		n, _ := strconv.Atoi(s)
		return strconv.Itoa(n + shiftMs)
	}
	lrc := consensusRelayLRCStampRe.ReplaceAllStringFunc(one.lyr, func(stamp string) string {
		g := consensusRelayLRCStampRe.FindStringSubmatch(stamp)
		mm, _ := strconv.Atoi(g[1])
		ss, _ := strconv.Atoi(g[2])
		frac, _ := strconv.Atoi((g[3] + "000")[:3])
		return formatLRCStamp(mm*60000 + ss*1000 + frac + shiftMs)
	})
	yrc := consensusRelayYRCLineRe.ReplaceAllStringFunc(one.yrc, func(head string) string {
		g := consensusRelayYRCLineRe.FindStringSubmatch(head)
		return "[" + bump(g[1]) + "," + g[2] + "]"
	})
	yrc = yrcWordTokenRe.ReplaceAllStringFunc(yrc, func(tok string) string {
		g := yrcWordTokenRe.FindStringSubmatch(tok)
		return "(" + bump(g[1]) + "," + g[2] + "," + g[3] + ")"
	})
	return lyricSourceResult{source: as, lyr: lrc, yrc: yrc, tr: one.tr, roma: one.roma,
		matchTitle: one.matchTitle, matchArtist: one.matchArtist, matchAlbum: one.matchAlbum, srcDur: one.srcDur, language: one.language}, true
}
