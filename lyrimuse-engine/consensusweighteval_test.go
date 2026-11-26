package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"sync"
	"testing"
)

// 运行时登记的来源在正文共识里的权重(ConsensusWeight),拿金标集量影响。金标集里没有运行时登记的来源,对照是造出来的:
//   - 改标:把一个内置来源的权重换掉,别的不动。量的是「一个真独立的来源被打折之后丢多少冠军」。
//   - 转发:加一个(或两个)运行时登记的来源,交的是某个内置来源那一份、时间轴整体挪一点。量的是「转发别人数据的
//     来源在场时,结果动多少」。
//
// TestRuntimeMirrorOnGolden 每次都跑,只跑落地的那一档(不算)、钉住不该变的;TestConsensusWeightTiersReport 设了
// CONSENSUS_WEIGHT_REPORT 才跑,三档都跑、出对照表。取值依据见 09 章决策 459。

const consensusMirrorA, consensusMirrorB = "plugin:org.example.mirror-a", "plugin:org.example.mirror-b"

// consensusMirrorShiftMs:转发的那一份时间轴挪多少。比「同一份时间轴的副本」的容差(timelineCopyToleranceMs)大,
// 比时间轴整体平移的扣分线小:是另一份时间轴,又挑不出毛病。
const consensusMirrorShiftMs = 250

func consensusMirrorProviders() []LyricProvider {
	var out []LyricProvider
	for _, name := range []string{consensusMirrorA, consensusMirrorB} {
		out = append(out, &stubLyricProvider{desc: (&pluginManifest{ID: strings.TrimPrefix(name, pluginSourcePrefix)}).descriptor()})
	}
	return out
}

// consensusTierRegistry:内置来源加两个转发来源的登记表,转发来源照登记入口的规矩登记,权重换成 w;relabel 非空时
// 那个内置来源的权重也换成 w。
func consensusTierRegistry(t *testing.T, w ConsensusWeight, relabel string) *lyricProviderRegistry {
	t.Helper()
	builtin := builtinLyricRegistry()
	all := slices.Clone(builtin.providers)
	for i, p := range all {
		if d := p.Descriptor(); d.Name == relabel {
			relabelled := *d
			relabelled.ConsensusWeight = w
			all[i] = &stubLyricProvider{desc: &relabelled}
		}
	}
	ranks := dynamicRanksAfter(builtin)
	for _, p := range consensusMirrorProviders() {
		admitted, err := admitDynamicLyricSource(builtin, p, &ranks)
		if err != nil {
			t.Fatal(err)
		}
		admitted.desc.ConsensusWeight = w
		all = append(all, admitted)
	}
	return newLyricProviderRegistry(all)
}

// consensusRound:一首歌的查询词和各源的原始应答。
type consensusRound struct {
	id                   string
	artist, title, album string
	durationSecs         float64
	raw                  map[string]lyricSourceResult
}

// withMirrors:raw 之外,再让转发来源各交一份 source 的歌词,时间轴依次挪 shifts。source 没有可转发的正文时 ok 为 false。
func (r consensusRound) withMirrors(source string, shifts ...int) (raw map[string]lyricSourceResult, ok bool) {
	raw = map[string]lyricSourceResult{}
	for s, v := range r.raw {
		raw[s] = v
	}
	for i, shift := range shifts {
		name := []string{consensusMirrorA, consensusMirrorB}[i]
		if raw[name], ok = consensusRelayOf(r.raw, source, name, shift); !ok {
			return nil, false
		}
	}
	return raw, true
}

// consensusOutcome:一次排序的结论。
type consensusOutcome struct {
	winner, lyrics string
	wordTiming     bool
	consensus      map[string]int
	verdict        map[string]string
	// ranked:排好的整批结果。
	ranked []scoredLyricCandidateResult
}

func (r consensusRound) rank(reg *lyricProviderRegistry, raw map[string]lyricSourceResult) consensusOutcome {
	ranked := rankLyricSourceResultsWith(reg, r.artist, r.title, r.album, r.durationSecs, raw)
	o := consensusOutcome{consensus: map[string]int{}, verdict: goldenExpectFromRanked(ranked).Verdicts, ranked: ranked}
	for _, c := range ranked {
		if !c.Instrumental && !c.TrackFoundNoLyrics {
			o.consensus[c.Source] = scoreTermPoints(c.ScoreTerms, scoreTermConsensus)
		}
	}
	if p := pickLyricCandidate(ranked); p != nil {
		o.winner, o.lyrics, o.wordTiming = p.Source, p.Lyrics, p.HasWordTiming
	}
	return o
}

// usableSources:基线里能用的候选的来源,按名字排。
func (o consensusOutcome) usableSources() []string {
	var out []string
	for s, v := range o.verdict {
		if v == "accepted" {
			out = append(out, s)
		}
	}
	sort.Strings(out)
	return out
}

func consensusSameText(a, b string) bool {
	return gramJaccard(lyricGram3Set(lyricConsensusBody(a)), lyricGram3Set(lyricConsensusBody(b))) >= lyricConsensusSimThreshold
}

func goldenConsensusRound(fx *goldenFixture) consensusRound {
	return consensusRound{id: fx.ID, artist: fx.Query.Artist, title: fx.Query.Title, album: fx.Query.Album,
		durationSecs: fx.Query.DurationSecs, raw: goldenRawRound(fx)}
}

// 金标集每一首、每个能用的候选各被一个运行时登记的来源转发一次(时间轴挪 250 毫秒):内置来源的每一行(分数、每个分项、
// 正文、标记,wsBuiltinRows)跟没有转发时逐字相同、先后也相同,冠军还是原来那个来源。冠军被原样转发(时间轴不动)、被两个
// 来源转发(一个挪晚 250 毫秒、一个挪早 500 毫秒)时也一样;后一种再过一遍合并。
func TestRuntimeMirrorOnGolden(t *testing.T) {
	useDynamicLyricProviders(t, consensusMirrorProviders()...)
	reg := lyricProviders()
	for _, fx := range loadGoldenFixtures(t) {
		t.Run(fx.ID, func(t *testing.T) {
			applyGoldenSettings(t, fx)
			round := goldenConsensusRound(fx)
			base := round.rank(builtinLyricRegistry(), round.raw)
			if base.winner != fx.Expect.Winner {
				t.Fatalf("用例前提:没有转发来源交结果时冠军是金标的 %q,得到 %q", fx.Expect.Winner, base.winner)
			}
			type trial struct {
				source string
				shifts []int
				// merge:排完再过一遍合并。
				merge  bool
				got    consensusOutcome
				merged []scoredLyricCandidateResult
			}
			var trials []*trial
			for _, s := range base.usableSources() {
				trials = append(trials, &trial{source: s, shifts: []int{consensusMirrorShiftMs}})
			}
			if base.winner != "" {
				trials = append(trials, &trial{source: base.winner, shifts: []int{0}},
					&trial{source: base.winner, shifts: []int{consensusMirrorShiftMs, -2 * consensusMirrorShiftMs}, merge: true})
			}
			merge := func(ranked []scoredLyricCandidateResult) []scoredLyricCandidateResult {
				return mergeLyricCandidateRounds(round.artist, round.title, round.album, round.durationSecs, ranked, nil)
			}
			var wg sync.WaitGroup
			for _, tr := range trials {
				raw, ok := round.withMirrors(tr.source, tr.shifts...)
				if !ok {
					t.Fatalf("用例前提:%s 有带时间轴的正文可转发", tr.source)
				}
				wg.Add(1)
				go func() {
					defer wg.Done()
					tr.got = round.rank(reg, raw)
					if tr.merge {
						tr.merged = merge(tr.got.ranked)
					}
				}()
			}
			wg.Wait()
			rows := wsBuiltinRows(base.ranked)
			for _, tr := range trials {
				for s, want := range base.consensus {
					if tr.got.consensus[s] != want || tr.got.verdict[s] != base.verdict[s] {
						t.Errorf("转发 %s(挪 %v 毫秒):%s 的共识分 %d、判决 %s,没有转发时是 %d、%s",
							tr.source, tr.shifts, s, tr.got.consensus[s], tr.got.verdict[s], want, base.verdict[s])
					}
				}
				if got := wsBuiltinRows(tr.got.ranked); !slices.Equal(got, rows) {
					t.Errorf("转发 %s(挪 %v 毫秒):内置来源的行变了\n得到 %s\n期望 %s", tr.source, tr.shifts, strings.Join(got, "\n     "), strings.Join(rows, "\n     "))
				}
				if tr.got.consensus[consensusMirrorA] != 0 || tr.got.consensus[consensusMirrorB] != 0 {
					t.Errorf("转发 %s(挪 %v 毫秒):转发的那一份拿到了共识分 %d / %d", tr.source, tr.shifts, tr.got.consensus[consensusMirrorA], tr.got.consensus[consensusMirrorB])
				}
				if tr.got.winner != base.winner {
					t.Errorf("转发 %s(挪 %v 毫秒):冠军从 %s 成了 %s", tr.source, tr.shifts, base.winner, tr.got.winner)
				}
				if !tr.merge {
					continue
				}
				if got, want := wsBuiltinRows(tr.merged), wsBuiltinRows(merge(base.ranked)); !slices.Equal(got, want) {
					t.Errorf("转发 %s(挪 %v 毫秒):合并之后内置来源的行变了\n得到 %s\n期望 %s", tr.source, tr.shifts, strings.Join(got, "\n     "), strings.Join(want, "\n     "))
				}
				if p := pickLyricCandidate(tr.merged); p == nil || p.Source != base.winner {
					t.Errorf("转发 %s(挪 %v 毫秒):合并之后冠军不再是 %s", tr.source, tr.shifts, base.winner)
				}
			}
		})
	}
}

// consensusTierTally:一种对照、一档权重下的计数。
type consensusTierTally struct {
	trials, builtinConsensusMoved, builtinVerdictMoved   int
	sameWinner, sameTextOtherSource, otherText, noWinner int
	toMirror, labelledLostCrown, lostWordTiming          int
	tracks                                               map[string]bool
}

func (ta *consensusTierTally) add(id, labelled string, base, got consensusOutcome) {
	ta.trials++
	consensusMoved, verdictMoved := false, false
	for s, want := range base.consensus {
		if s == labelled {
			continue
		}
		consensusMoved = consensusMoved || got.consensus[s] != want
		verdictMoved = verdictMoved || got.verdict[s] != base.verdict[s]
	}
	if consensusMoved {
		ta.builtinConsensusMoved++
	}
	if verdictMoved {
		ta.builtinVerdictMoved++
	}
	if got.winner == base.winner {
		ta.sameWinner++
		return
	}
	if ta.tracks == nil {
		ta.tracks = map[string]bool{}
	}
	ta.tracks[id] = true
	switch {
	case got.winner == "":
		ta.noWinner++
	case consensusSameText(got.lyrics, base.lyrics):
		ta.sameTextOtherSource++
	default:
		ta.otherText++
	}
	if strings.HasPrefix(got.winner, pluginSourcePrefix) {
		ta.toMirror++
	}
	if base.winner == labelled {
		ta.labelledLostCrown++
	}
	if base.wordTiming && !got.wordTiming {
		ta.lostWordTiming++
	}
}

// consensusReplayRounds:simeval 的回放样本(dir 下 simruns/*.json,每个文件是一次 search-lyrics 的输出)还原成各源的原始应答。
func consensusReplayRounds(t *testing.T, dir string) []consensusRound {
	t.Helper()
	files, err := filepath.Glob(filepath.Join(dir, "simruns", "*.json"))
	if err != nil || len(files) == 0 {
		t.Fatalf("%s 下没有 simruns/*.json:%v", dir, err)
	}
	sort.Strings(files)
	var out []consensusRound
	for _, f := range files {
		b, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		var run struct {
			Track struct {
				Artist, Title, Album string
				Duration             float64
			} `json:"track"`
			Result struct {
				Candidates []struct {
					Source       string  `json:"source"`
					Lyrics       string  `json:"lyrics"`
					YRC          string  `json:"lyrics_yrc"`
					Tr           string  `json:"lyrics_tr"`
					Roma         string  `json:"lyrics_roma"`
					Title        string  `json:"title"`
					Artist       string  `json:"artist"`
					Album        string  `json:"album"`
					DurationSecs float64 `json:"source_reported_duration_secs"`
				} `json:"candidates"`
			} `json:"result"`
		}
		if err := json.Unmarshal(b, &run); err != nil {
			t.Fatalf("%s: %v", f, err)
		}
		raw := map[string]lyricSourceResult{}
		for _, c := range run.Result.Candidates {
			if c.Lyrics == "" || builtinLyricRegistry().descriptor(c.Source) == nil {
				continue
			}
			r := lyricSourceResult{source: c.Source, lyr: c.Lyrics, yrc: c.YRC, tr: c.Tr, roma: c.Roma,
				matchTitle: c.Title, matchArtist: c.Artist, matchAlbum: c.Album, srcDur: c.DurationSecs}
			switch c.Source {
			case lyricSourceNetease:
				r = lyricSourceResult{source: c.Source, ne: neteaseInfo{Lyrics: c.Lyrics, YRC: c.YRC, Trans: c.Tr, Roma: c.Roma,
					Title: c.Title, Artist: c.Artist, Album: c.Album, DurationSecs: c.DurationSecs}}
			case lyricSourceAMLL:
				r = lyricSourceResult{source: c.Source, amll: amllResult{lrc: c.Lyrics, yrc: c.YRC, tr: c.Tr}}
			}
			raw[c.Source] = r
		}
		if len(raw) > 0 {
			out = append(out, consensusRound{id: filepath.Base(dir) + "/" + strings.TrimSuffix(filepath.Base(f), ".json"),
				artist: toSimplified(run.Track.Artist), title: toSimplified(run.Track.Title), album: toSimplified(run.Track.Album),
				durationSecs: run.Track.Duration, raw: raw})
		}
	}
	return out
}

// TestConsensusWeightTiersReport:三档权重(一整家 / 半家 / 不算)在三种对照下各让多少首歌换了冠军。只在设了
// CONSENSUS_WEIGHT_REPORT(输出文件)时跑;CONSENSUS_WEIGHT_SIMRUNS 是冒号分隔的 simeval 样本目录,不设只跑金标集。
// 不联网,不读真实缓存。
func TestConsensusWeightTiersReport(t *testing.T) {
	path := os.Getenv("CONSENSUS_WEIGHT_REPORT")
	if path == "" {
		t.Skip("CONSENSUS_WEIGHT_REPORT 未设置,跳过三档权重的对照")
	}
	useDynamicLyricProviders(t, consensusMirrorProviders()...)
	tiers := []struct {
		name string
		w    ConsensusWeight
	}{{"1", consensusWeightFull}, {"0.5", consensusWeightHalf}, {"0", consensusWeightNone}}
	frames := []struct {
		name   string
		shifts []int
	}{
		{"改标(一个内置来源换权重)", nil},
		{"一个转发(时间轴挪 250 毫秒)", []int{consensusMirrorShiftMs}},
		{"两个转发(时间轴挪 250 / 500 毫秒)", []int{consensusMirrorShiftMs, 2 * consensusMirrorShiftMs}},
	}
	registries := map[string]*lyricProviderRegistry{}
	var registriesMu sync.Mutex
	registry := func(w ConsensusWeight, relabel string) *lyricProviderRegistry {
		registriesMu.Lock()
		defer registriesMu.Unlock()
		key := fmt.Sprint(w, relabel)
		if registries[key] == nil {
			registries[key] = consensusTierRegistry(t, w, relabel)
		}
		return registries[key]
	}
	var report strings.Builder
	measure := func(set string, rounds []consensusRound, each func(consensusRound, func())) {
		tallies := make([][]consensusTierTally, len(frames))
		for i := range tallies {
			tallies[i] = make([]consensusTierTally, len(tiers))
		}
		withWinner := 0
		for _, round := range rounds {
			each(round, func() {
				base := round.rank(builtinLyricRegistry(), round.raw)
				if base.winner == "" {
					return
				}
				withWinner++
				sources := base.usableSources()
				for fi, frame := range frames {
					for ti, tier := range tiers {
						got := make([]*consensusOutcome, len(sources))
						var wg sync.WaitGroup
						for si, s := range sources {
							raw, relabel := round.raw, s
							if len(frame.shifts) > 0 {
								var ok bool
								if raw, ok = round.withMirrors(s, frame.shifts...); !ok {
									continue
								}
								relabel = ""
							}
							wg.Add(1)
							go func() {
								defer wg.Done()
								o := round.rank(registry(tier.w, relabel), raw)
								got[si] = &o
							}()
						}
						wg.Wait()
						for si, o := range got {
							if o == nil {
								continue
							}
							labelled := sources[si]
							if len(frame.shifts) > 0 {
								labelled = ""
							}
							tallies[fi][ti].add(round.id, labelled, base, *o)
						}
					}
				}
			})
		}
		fmt.Fprintf(&report, "\n== %s:%d 首,有冠军的 %d 首 ==\n", set, len(rounds), withWinner)
		for fi, frame := range frames {
			fmt.Fprintf(&report, "-- %s --\n权重\t试次\t冠军没变\t同词换源\t换了词\t没冠军\t换冠军的首数\t冠军成了转发\t被改标的丢冠\t丢逐字\t别的候选共识分变\t别的候选判决变\n", frame.name)
			for ti, tier := range tiers {
				ta := tallies[fi][ti]
				fmt.Fprintf(&report, "%s\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\n", tier.name, ta.trials, ta.sameWinner, ta.sameTextOtherSource,
					ta.otherText, ta.noWinner, len(ta.tracks), ta.toMirror, ta.labelledLostCrown, ta.lostWordTiming, ta.builtinConsensusMoved, ta.builtinVerdictMoved)
			}
		}
	}
	fixtures := map[string]*goldenFixture{}
	var golden []consensusRound
	for _, fx := range loadGoldenFixtures(t) {
		fixtures[fx.ID] = fx
		golden = append(golden, goldenConsensusRound(fx))
	}
	measure("金标集", golden, func(round consensusRound, run func()) {
		t.Run(round.id, func(t *testing.T) {
			applyGoldenSettings(t, fixtures[round.id])
			run()
		})
	})
	for _, dir := range strings.Split(os.Getenv("CONSENSUS_WEIGHT_SIMRUNS"), ":") {
		if dir != "" {
			measure(dir, consensusReplayRounds(t, dir), func(_ consensusRound, run func()) { run() })
		}
	}
	if err := os.WriteFile(path, []byte(report.String()), 0o644); err != nil {
		t.Fatal(err)
	}
}
