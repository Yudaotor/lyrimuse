package main

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"strings"
	"testing"
	"time"
)

// machineWitnessCase:真实响应裁短的一例。lyrics 是平台交的机器转写,items 是 LRCLIB 按歌名搜到的几条里最像的。
// vocal=false 的四首是纯音乐,词是语音识别胡写的。
type machineWitnessCase struct {
	Title, Artist, Album, Source string
	DurationSecs                 float64
	Vocal                        bool
	Lyrics                       string
	Items                        []lrclibSearchItem
}

func machineWitnessCases(t *testing.T) []machineWitnessCase {
	t.Helper()
	var out []machineWitnessCase
	if err := json.Unmarshal([]byte(readTestdata(t, "testdata/lrclib/machine-witness.json")), &out); err != nil {
		t.Fatal(err)
	}
	return out
}

func machineCase(t *testing.T, title string) machineWitnessCase {
	t.Helper()
	for _, c := range machineWitnessCases(t) {
		if c.Title == title {
			return c
		}
	}
	t.Fatalf("没有用例 %q", title)
	return machineWitnessCase{}
}

func (c machineWitnessCase) raw() lyricSourceResult {
	return lyricSourceResult{lyr: c.Lyrics, matchTitle: c.Title, matchArtist: c.Artist, matchAlbum: c.Album, srcDur: c.DurationSecs}
}

// 四首被胡写词的纯音乐,LRCLIB 同名歌里没有一条作得了证;三首真唱的都有。
func TestLRCLIBMachineWitness(t *testing.T) {
	pure := 0
	for _, c := range machineWitnessCases(t) {
		w, sim := lrclibMachineWitness(scoredLyricCandidateResult{Lyrics: c.Lyrics}, c.Items)
		if (w != nil) != c.Vocal {
			t.Errorf("%s: 作证 %v(%.2f),期望 %v", c.Title, w != nil, sim, c.Vocal)
		}
		if !c.Vocal {
			pure++
		}
	}
	if pure != 4 {
		t.Fatalf("纯音乐反例应有四首,有 %d 首", pure)
	}
	song := machineCase(t, "大天蓬 (DJ版)")
	r := scoredLyricCandidateResult{Lyrics: song.Lyrics}
	for name, change := range map[string]func(it *lrclibSearchItem){
		"LRCLIB 那条自己也是机器转写":   func(it *lrclibSearchItem) { it.SyncedLyrics = "[by:天琴实验室生成]\n" + it.SyncedLyrics },
		"机器标记只在 lyricsfile 里": func(it *lrclibSearchItem) { it.Lyricsfile = "by: 天琴实验室生成" },
		"标记只在纯文本栏里":           func(it *lrclibSearchItem) { it.PlainLyrics = "[by:天琴实验室生成]\nx" },
		"时间轴整份相同(同一份的副本)": func(it *lrclibSearchItem) {
			it.SyncedLyrics = strings.Replace(song.Lyrics, "[by:天琴实验室AI生成v1.0]\n", "", 1)
		},
		"只剩两句、短到不够比": func(it *lrclibSearchItem) {
			it.SyncedLyrics, it.PlainLyrics = "", "留一半相思上大道\n怕什么天道轮回"
		},
		"别的歌的词(《天亮以前说再见》)": func(it *lrclibSearchItem) {
			it.SyncedLyrics = machineCase(t, "天亮以前说再见").Items[0].SyncedLyrics
		},
		"半份对得上、重合不够(前三句是它,后面是别的歌的)": func(it *lrclibSearchItem) {
			it.SyncedLyrics = strings.Join(strings.Split(it.SyncedLyrics, "\n")[:3], "\n") + "\n" + machineCase(t, "天亮以前说再见").Items[0].SyncedLyrics
		},
	} {
		it := song.Items[0]
		change(&it)
		if w, sim := lrclibMachineWitness(r, []lrclibSearchItem{it}); w != nil {
			t.Errorf("%s:不该作证(%.2f)", name, sim)
		}
	}
	if s := lyricBodySimilarity("短到不够比的一句", "短到不够比的一句"); s != 0 {
		t.Errorf("太短的正文逐字相同也不算,得到 %.2f", s)
	}
	// 只有纯文本的条目照样能作证。
	it := song.Items[0]
	it.PlainLyrics, it.SyncedLyrics = replaceLRCTimestamps(it.SyncedLyrics, ""), ""
	if w, _ := lrclibMachineWitness(r, []lrclibSearchItem{it}); w == nil {
		t.Error("只有纯文本的人工词应能作证")
	}
}

// 这一轮别的源给的纯文本作证:照常打分、不加共识分,作证的那份不当歌词;各种不算数的照旧判废。
func TestMachineTranscriptVouchedByRoundPlainText(t *testing.T) {
	c := machineCase(t, "慌啥子嘛")
	human := replaceLRCTimestamps(c.Items[0].SyncedLyrics, "")
	plain := func(text string) lyricSourceResult {
		return lyricSourceResult{lyr: text, plainOnly: true, matchTitle: c.Title, matchArtist: c.Artist, srcDur: c.DurationSecs}
	}
	rank := func(raw map[string]lyricSourceResult) []scoredLyricCandidateResult {
		return rankLyricSourceResults(c.Artist, c.Title, c.Album, c.DurationSecs, raw)
	}
	own := strings.Replace(c.Lyrics, "[by:天琴实验室AI生成v1.0]\n", "", 1)
	for _, k := range []struct {
		name string
		raw  map[string]lyricSourceResult
		want string
	}{
		{"Apple Music 的纯文本", map[string]lyricSourceResult{"qq": c.raw(), "applemusic": plain(human)}, "applemusic"},
		{"官方那份跟转写一字不差也算", map[string]lyricSourceResult{"qq": c.raw(), "applemusic": plain(replaceLRCTimestamps(own, ""))}, "applemusic"},
		{"LRCLIB 的纯文本", map[string]lyricSourceResult{"qq": c.raw(), "lrclib": plain(human)}, "lrclib"},
		{"LRCLIB 带着的本录音那份", map[string]lyricSourceResult{"qq": c.raw(), "lrclib": {lyr: "[00:01.00]another\n[00:05.00]recording\n[00:09.00]of it",
			matchTitle: c.Title, matchArtist: c.Artist, srcDur: 90, ownPlain: recordingPlainText{lyrics: human, title: c.Title, durationSecs: c.DurationSecs}}}, "lrclib"},
		{"没有别家", map[string]lyricSourceResult{"qq": c.raw()}, ""},
		{"LRCLIB 那份跟转写一字不差:同一份的副本", map[string]lyricSourceResult{"qq": c.raw(), "lrclib": plain(replaceLRCTimestamps(own, ""))}, ""},
		{"酷狗那几家的纯文本", map[string]lyricSourceResult{"kugou": c.raw(), "qq": plain(human)}, ""},
		{"纯文本自己是机器转写", map[string]lyricSourceResult{"qq": c.raw(), "lrclib": plain("AI语音识别生成\n" + human)}, ""},
		{"词对不上", map[string]lyricSourceResult{"qq": c.raw(), "applemusic": plain(replaceLRCTimestamps(machineCase(t, "天亮以前说再见").Items[0].SyncedLyrics, ""))}, ""},
		{"有源说纯音乐", map[string]lyricSourceResult{"qq": c.raw(), "applemusic": plain(human), "lrclib": {instrumental: true, matchTitle: c.Title, matchArtist: c.Artist}}, ""},
		{"有源说没有人声", map[string]lyricSourceResult{"qq": func() lyricSourceResult { r := c.raw(); r.noVocals = true; return r }(), "applemusic": plain(human)}, ""},
		{"只有汽水说没有人声,不算数", map[string]lyricSourceResult{"qq": c.raw(), "applemusic": plain(human), "soda": {noVocals: true}}, "applemusic"},
		{"有源说有歌没词", map[string]lyricSourceResult{"qq": c.raw(), "applemusic": plain(human), "netease": {ne: neteaseInfo{TrackFoundNoLyrics: true}}}, ""},
	} {
		machine := lyricSourceQQ
		if _, ok := k.raw["kugou"]; ok {
			machine = lyricSourceKugou
		}
		scored := rank(k.raw)
		for round, list := range map[string][]scoredLyricCandidateResult{"首轮": scored, "合并后": mergeLyricCandidateRounds(c.Artist, c.Title, c.Album, c.DurationSecs, scored, nil)} {
			r := scoredBySource(list, machine)
			if r == nil {
				t.Fatalf("%s %s:没有机器转写那条", k.name, round)
			}
			if r.MachineWitness != k.want || (r.Score >= 0) != (k.want != "") || lyricRejectedAsMachine(*r) != (k.want == "") {
				t.Errorf("%s %s:作证 %q 分数 %d,期望 %q", k.name, round, r.MachineWitness, r.Score, k.want)
			}
			if scoreTermPoints(r.ScoreTerms, scoreTermConsensus) != 0 {
				t.Errorf("%s %s:作证不该加共识分", k.name, round)
			}
			if p := pickLyricCandidate(list); k.want != "" && (p == nil || p.Source != machine) {
				t.Errorf("%s %s:显示的应是机器转写自己那份,得到 %+v", k.name, round, p)
			}
		}
	}
	// 决策留痕带着作证的是谁,存量修复据此认它有印证。
	d := newLyricsDecision(lyricsDecisionPathFirstResolve, "", c.Artist, c.Title, c.Album, c.DurationSecs,
		rank(map[string]lyricSourceResult{"qq": c.raw(), "applemusic": plain(human)}), nil, false)
	found := false
	for _, x := range d.Candidates {
		found = found || x.Source == "qq" && x.MachineWitness == "applemusic"
	}
	if !found {
		t.Errorf("决策留痕里没有 machine_witness:%+v", d.Candidates)
	}
	dec := &lyricsDecision{Winner: "qq", Candidates: []lyricsDecisionCandidate{{Source: "qq", Score: 700, MachineWitness: "applemusic"}}}
	if lyricsWinnerUncorroborated(enrichEntry{LyricsSource: "qq"}, dec) {
		t.Error("有人工词作证的冠军不该被存量修复清掉")
	}
	dec.Candidates[0].MachineWitness = ""
	if !lyricsWinnerUncorroborated(enrichEntry{LyricsSource: "qq"}, dec) {
		t.Error("没人作证的照旧清")
	}
}

// LRCLIB 按歌名找作证的:只在能用的一条都没有、只剩机器转写时查,最多 2 个请求,只按歌名、不带歌手。
func TestWitnessMachineTranscripts(t *testing.T) {
	setFeatureForTest(t, func(f *featureFlags) { f.LyricsSources = nil })
	c := machineCase(t, "大天蓬 (DJ版)")
	run := func(t *testing.T, c machineWitnessCase, raw map[string]lyricSourceResult, answer func(q url.Values) []lrclibSearchItem) ([]scoredLyricCandidateResult, []*url.URL) {
		f := withLRCLIBFake(t, func(r *http.Request) (int, http.Header, string) {
			b, err := json.Marshal(answer(r.URL.Query()))
			if err != nil {
				t.Error(err)
			}
			return http.StatusOK, nil, string(b)
		})
		lrclibNoneCache.put(lrclibCacheKey(c.Artist, c.Title, c.Album, c.DurationSecs), lrclibCached{asked: c.DurationSecs})
		scored := rankLyricSourceResults(c.Artist, c.Title, c.Album, c.DurationSecs, raw)
		return witnessMachineTranscripts(context.Background(), c.Artist, c.Title, c.Album, c.DurationSecs, scored), f.requests()
	}
	always := func(items []lrclibSearchItem) func(url.Values) []lrclibSearchItem {
		return func(url.Values) []lrclibSearchItem { return items }
	}

	t.Run("对得上:放行,时间轴是自己的", func(t *testing.T) {
		got, reqs := run(t, c, map[string]lyricSourceResult{"qq": c.raw()}, always(c.Items))
		r := scoredBySource(got, "qq")
		if r == nil || r.Score < 0 || r.MachineWitness != "lrclib:李袁杰" || r.Lyrics != c.Lyrics {
			t.Fatalf("应放行、正文和时间轴原样,得到 %+v", r)
		}
		if len(got) != 1 {
			t.Errorf("作证的那份不该进候选:%d 条", len(got))
		}
		if len(reqs) != 1 || reqs[0].Path != "/api/search" || reqs[0].Query().Get("track_name") != "大天蓬" || reqs[0].Query().Has("artist_name") {
			t.Errorf("应只按去掉括号的歌名搜一次,实际 %v", reqs)
		}
		// 之后再合并一轮,作证的结论还在;合并进来有源说纯音乐、或有歌没词就收回。
		if r := scoredBySource(mergeLyricCandidateRounds(c.Artist, c.Title, c.Album, c.DurationSecs, got, nil), "qq"); r.Score < 0 || r.MachineWitness == "" {
			t.Errorf("再合并一轮不该丢掉作证,得到 %+v", r)
		}
		for name, marker := range map[string]scoredLyricCandidateResult{
			"纯音乐":  {Source: "lrclib", Score: -1, Instrumental: true},
			"有歌没词": {Source: "netease", Score: -1, TrackFoundNoLyrics: true},
		} {
			if r := scoredBySource(mergeLyricCandidateRounds(c.Artist, c.Title, c.Album, c.DurationSecs, got, []scoredLyricCandidateResult{marker}), "qq"); r.Score >= 0 {
				t.Errorf("后来有源说%s,应收回", name)
			}
		}
	})
	for _, p := range machineWitnessCases(t) {
		if p.Vocal {
			continue
		}
		t.Run("纯音乐 "+p.Title, func(t *testing.T) {
			got, _ := run(t, p, map[string]lyricSourceResult{p.Source: p.raw()}, always(p.Items))
			if r := scoredBySource(got, p.Source); r == nil || !lyricRejectedAsMachine(*r) {
				t.Fatalf("应照旧判废,得到 %+v", r)
			}
		})
	}
	t.Run("LRCLIB 没有同名的、末句又离曲终太远:照旧判废", func(t *testing.T) {
		got, reqs := run(t, c, map[string]lyricSourceResult{"qq": c.raw()}, always(nil))
		if r := scoredBySource(got, "qq"); !lyricRejectedAsMachine(*r) || len(reqs) > 2 {
			t.Fatalf("应判废、最多 2 个请求,得到 %+v、%d 个", r, len(reqs))
		}
	})
	t.Run("简体搜不到时按繁体再搜一次", func(t *testing.T) {
		s := machineCase(t, "天亮以前说再见")
		got, reqs := run(t, s, map[string]lyricSourceResult{"qq": s.raw()}, func(q url.Values) []lrclibSearchItem {
			if q.Get("track_name") == "天亮以前說再見" {
				return s.Items
			}
			return nil
		})
		if r := scoredBySource(got, "qq"); r.Score < 0 || len(reqs) != 2 {
			t.Fatalf("应由繁体那次放行,得到 %d 分、%d 个请求", r.Score, len(reqs))
		}
	})
	t.Run("同一位歌手名下的、歌名不同的、标纯音乐的不算", func(t *testing.T) {
		own, other, inst := c.Items[0], c.Items[0], c.Items[0]
		own.ArtistName = c.Artist
		other.TrackName = "大天蓬传"
		inst.Instrumental = true
		got, _ := run(t, c, map[string]lyricSourceResult{"qq": c.raw()}, always([]lrclibSearchItem{own, other, inst}))
		if r := scoredBySource(got, "qq"); r.Score >= 0 {
			t.Fatalf("不该放行,作证的是 %q", r.MachineWitness)
		}
	})
	usable := lyricSourceResult{lyr: "[00:10.00]别的一份歌词\n[01:00.00]第二句在这里\n[02:00.00]第三句在这里\n[04:30.00]最后一句",
		matchTitle: c.Title, matchArtist: c.Artist, srcDur: c.DurationSecs}
	for name, raw := range map[string]map[string]lyricSourceResult{
		"已经有能用的":  {"qq": c.raw(), "deezer": usable},
		"有源说纯音乐":  {"qq": c.raw(), "lrclib": {instrumental: true, matchTitle: c.Title, matchArtist: c.Artist}},
		"有源说有歌没词": {"qq": c.raw(), "netease": {ne: neteaseInfo{TrackFoundNoLyrics: true}}},
		"有源说没有人声": {"qq": c.raw(), "kugou": func() lyricSourceResult { r := c.raw(); r.noVocals = true; return r }()},
		"没有机器转写":  {"lrclib": {lyr: "只有文字\n第二行\n第三行", plainOnly: true, matchTitle: c.Title, matchArtist: c.Artist}},
	} {
		t.Run("不查:"+name, func(t *testing.T) {
			if _, reqs := run(t, c, raw, always(c.Items)); len(reqs) != 0 {
				t.Errorf("不该问 LRCLIB,问了 %v", reqs)
			}
		})
	}
	t.Run("不查:LRCLIB 没问成、关掉了、伴奏版、限定不问它", func(t *testing.T) {
		f := withLRCLIBFake(t, func(*http.Request) (int, http.Header, string) { return http.StatusOK, nil, "[]" })
		scored := rankLyricSourceResults(c.Artist, c.Title, c.Album, c.DurationSecs, map[string]lyricSourceResult{"qq": c.raw()})
		witnessMachineTranscripts(context.Background(), c.Artist, c.Title, c.Album, c.DurationSecs, scored)
		if n := len(f.requests()); n != 0 {
			t.Fatalf("LRCLIB 这一轮没把这首问成(限流、连不上),不该按歌名去找,问了 %d 次", n)
		}
		lrclibNoneCache.put(lrclibCacheKey(c.Artist, c.Title, c.Album, c.DurationSecs), lrclibCached{asked: c.DurationSecs})
		lrclibNoneCache.put(lrclibCacheKey(c.Artist, "大天蓬 (伴奏)", c.Album, c.DurationSecs), lrclibCached{asked: c.DurationSecs})
		witnessMachineTranscripts(context.Background(), c.Artist, "大天蓬 (伴奏)", c.Album, c.DurationSecs, scored)
		witnessMachineTranscripts(withLyricSourceOnly(context.Background(), []string{"qq"}), c.Artist, c.Title, c.Album, c.DurationSecs, scored)
		setFeatureForTest(t, func(f *featureFlags) { f.LyricsSources = map[string]bool{"qq": true} })
		witnessMachineTranscripts(context.Background(), c.Artist, c.Title, c.Album, c.DurationSecs, scored)
		if n := len(f.requests()); n != 0 {
			t.Errorf("不该问 LRCLIB,问了 %d 次", n)
		}
	})
	t.Run("不查:会说纯音乐的几家这一轮没答全", func(t *testing.T) {
		f := withLRCLIBFake(t, func(*http.Request) (int, http.Header, string) { return http.StatusOK, nil, "[]" })
		lrclibNoneCache.put(lrclibCacheKey(c.Artist, c.Title, c.Album, c.DurationSecs), lrclibCached{asked: c.DurationSecs})
		scored := rankLyricSourceResults(c.Artist, c.Title, c.Album, c.DurationSecs, map[string]lyricSourceResult{"qq": c.raw()})
		ask := func(ctx context.Context) int {
			witnessMachineTranscripts(ctx, c.Artist, c.Title, c.Album, c.DurationSecs, scored)
			return len(f.requests())
		}
		missed := withLyricDeadlineMisses(context.Background())
		noteLyricDeadlineMiss(missed, lyricSourceNetease)
		if n := ask(missed); n != 0 {
			t.Errorf("网易云被总截止掐掉,不该查,问了 %d 次", n)
		}
		failed := withLyricDeadlineMisses(context.Background())
		noteLyricSourceAnswer(mustReq(t, failed, http.MethodGet, "https://music.163.com/api/search"), nil, errors.New("timeout"))
		if n := ask(failed); n != 0 {
			t.Errorf("网易云这一轮有请求没问成,不该查,问了 %d 次", n)
		}
		skippedCtx, round := withLyricSourceRound(context.Background())
		round.markSkippedBecause(lyricSourceNetease, lyricSourceSkipReasonPaused)
		if n := ask(skippedCtx); n != 0 {
			t.Errorf("网易云这一轮被跳过,不该查,问了 %d 次", n)
		}
		sharedLyricSourceBreaker().coolSource(lyricSourceDeezer, time.Minute)
		if n := ask(context.Background()); n == 0 {
			t.Error("Deezer 不会说纯音乐,它在冷却不该拦着")
		}
		before := len(f.requests())
		sharedLyricSourceBreaker().coolSource(lyricSourceNetease, time.Minute)
		if n := ask(context.Background()); n != before {
			t.Errorf("网易云在冷却,不该查,又问了 %d 次", n-before)
		}
		setSharedLyricSourceBreaker(newLyricSourceBreaker(time.Now))
		sharedLyricSourceBreaker().observe("music.163.com", errors.New("dial tcp: connection refused"), 0, "")
		if n := ask(context.Background()); n != before {
			t.Errorf("网易云一直连不上,不该查,又问了 %d 次", n-before)
		}
	})
	t.Run("接在检索流程末尾", func(t *testing.T) {
		if !containsCode(readTestdata(t, "enrich.go"), "return ne, witnessMachineTranscripts(ctx, artist, title, album, durationSecs, results)") {
			t.Error("scoredLyricCandidatesStreaming 末尾应核对机器转写")
		}
	})
}
