package main

import (
	"fmt"
	"strings"
	"testing"
)

// 形状:曲长 240 秒,唱到 150 秒,后面是长尾奏。短的几家到 150 秒为止,带逐字;一家逐行的把尾奏里的东西也写了进去。
const outroLocal = 240.0

func outroSong() []tiLine {
	var out []tiLine
	for k := 0; k < 15; k++ {
		out = append(out, tiLine{10 + float64(k)*10, fmt.Sprintf("a whole line of singing %s %s", tlWord(k), tlWord(k+7))})
	}
	return out
}

func outroYRC(lines []tiLine) string {
	var b strings.Builder
	for _, l := range lines {
		ms := int(l.sec * 1000)
		fmt.Fprintf(&b, "[%d,4000]", ms)
		for k, w := range strings.Fields(l.text) {
			fmt.Fprintf(&b, "(%d,300,0)%s ", ms+k*300, w)
		}
		b.WriteString("\n")
	}
	return b.String()
}

func outroRaw(source string, srcDur float64, words bool, lines []tiLine) lyricSourceResult {
	if !words {
		lines = outroShifted(lines, 0.2) // 逐行时刻全一样的两份算同一份副本,不算互证
	}
	r := lyricSourceResult{source: source, lyr: tiLRC(lines), matchTitle: "Long Outro", matchArtist: "Some Singer", srcDur: srcDur}
	if words {
		r.yrc = outroYRC(lines)
	}
	return r
}

func outroShifted(lines []tiLine, by float64) []tiLine {
	out := make([]tiLine, len(lines))
	for i, l := range lines {
		out[i] = tiLine{l.sec + by, l.text}
	}
	return out
}

func TestOutroOnlyShortKeepsWordTimedVersion(t *testing.T) {
	setFeatureForTest(t, func(f *featureFlags) {
		f.LyricsSources = nil
		f.LyricsSourceMode = lyricsModeSmart
		f.PreferLocalFileLyrics = false
	})
	song := outroSong()
	with := func(extra ...tiLine) []tiLine { return append(append([]tiLine(nil), song...), extra...) }
	hum := []tiLine{{180, "La la la, la la"}, {200, "Oh-oh, yeah"}, {225, "Na na na na"}}
	fresh := func(n int) []tiLine {
		var out []tiLine
		for k := 0; k < n; k++ {
			out = append(out, tiLine{205 + float64(k)*4, "never heard before " + tlWord(20+k)})
		}
		return append(out, tiLine{229, "yeah"})
	}
	sung := func(n int) []tiLine {
		var out []tiLine
		for k := 0; k < n; k++ {
			out = append(out, tiLine{200 + float64(k)*3, song[k].text})
		}
		return append(out, tiLine{229, "yeah"})
	}
	short := func(lines []tiLine, dur float64) []lyricSourceResult {
		return []lyricSourceResult{outroRaw("qq", dur, true, lines), outroRaw("kugou", dur, true, lines)}
	}
	cases := []struct {
		name string
		raw  []lyricSourceResult
		free bool // 短的那几家免扣、当冠军
	}{
		{"只多了哼唱", append(short(song, 240), outroRaw("lrclib", 240, false, with(hum...))), true},
		{"多三句没唱过的", append(short(song, 240), outroRaw("lrclib", 240, false, with(fresh(3)...))), true},
		{"多四句没唱过的", append(short(song, 240), outroRaw("lrclib", 240, false, with(fresh(4)...))), false},
		{"多五句唱过的", append(short(song, 240), outroRaw("lrclib", 240, false, with(sung(5)...))), true},
		{"多六句唱过的", append(short(song, 240), outroRaw("lrclib", 240, false, with(sung(6)...))), false},
		{"多一张没有冒号的职员表", append(short(song, 240), outroRaw("lrclib", 240, false, with(
			tiLine{200, "混音 Mixed by Somebody One"}, tiLine{203, "鼓 Drums by Somebody Two"}, tiLine{206, "和声 Backing Vocals by Somebody Three"},
			tiLine{209, "小提琴 Violins"}, tiLine{212, "Somebody Four"}, tiLine{215, "Somebody Five"}, tiLine{218, "Somebody Six"}, tiLine{221, "Somebody Seven"}))), true},
		{"自报曲长差两秒", append(short(song, 238), outroRaw("lrclib", 240, false, with(hum...))), false},
		{"自报曲长差一秒半", append(short(song, 238.5), outroRaw("lrclib", 240, false, with(hum...))), true},
		{"没报曲长", append(short(song, 0), outroRaw("lrclib", 240, false, with(hum...))), false},
		{"整首早三秒", append(short(outroShifted(song, -3), 240), outroRaw("lrclib", 240, false, with(hum...))), false},
		{"另一家完整的词写得多", append(short(song, 240), outroRaw("lrclib", 240, false, with(hum...)), outroRaw("deezer", 240, false, with(fresh(4)...))), false},
		{"另一家曲长对得上、整首错开", append(short(song, 240), outroRaw("lrclib", 240, false, with(hum...)), outroRaw("deezer", 240, false, outroShifted(with(hum...), 4))), false},
		{"错开的那家自报的是另一段", append(short(song, 240), outroRaw("lrclib", 240, false, with(hum...)), outroRaw("deezer", 245, false, outroShifted(with(hum...), 4))), true},
		{"写了尾声的那家自己就带逐字", append(short(song, 240), outroRaw("lrclib", 240, false, with(hum...)), outroRaw("soda", 240, true, with(sung(2)...))), false},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			raw := map[string]lyricSourceResult{}
			for _, r := range c.raw {
				raw[r.source] = r
			}
			ranked := rankLyricSourceResults("Some Singer", "Long Outro", "", outroLocal, raw)
			merged := mergeLyricCandidateRounds("Some Singer", "Long Outro", "", outroLocal, ranked, nil)
			for i, scored := range [][]scoredLyricCandidateResult{ranked, merged} {
				p := pickLyricCandidate(scored)
				if p == nil || (p.Source == "qq") != c.free || p.Source == "kugou" {
					t.Fatalf("流水线 %d:冠军应是短的那份=%v,得到 %+v", i, c.free, p)
				}
				for _, r := range scored {
					if r.Source != "qq" {
						continue
					}
					off, peers := r.hasScoreTerm(scoreTermDurationOff), r.hasScoreTerm(scoreTermConsensus)
					if off == c.free || peers != c.free {
						t.Errorf("流水线 %d:QQ 扣 durationOff=%v、领共识分=%v,期望 %v / %v", i, off, peers, !c.free, c.free)
					}
				}
			}
		})
	}
}

// 正文不是同一份时不免:末句早的几家跟写了尾声的那家只有起点对得上。
func TestOutroOnlyShortNeedsSameText(t *testing.T) {
	var other []tiLine
	for k, l := range outroSong() {
		text := l.text
		if k >= 8 {
			text = fmt.Sprintf("completely different words go here %s then %s", tlWord(k+20), tlWord(k+11))
		}
		other = append(other, tiLine{l.sec, text})
	}
	cands := []lyricCandidate{
		{source: "qq", lyrics: tiLRC(outroSong()), sourceReportedDurationSecs: 240},
		{source: "lrclib", lyrics: tiLRC(append(other, tiLine{225, "La la la"})), sourceReportedDurationSecs: 240},
	}
	markOutroOnlyShort(lyricProviders(), cands, outroLocal)
	if cands[0].outroOnlyShort {
		t.Error("正文互证不到门槛,不该免")
	}
}

func TestOutroShortCandidate(t *testing.T) {
	c := lyricCandidate{source: "qq", lyrics: tiLRC(outroSong()), sourceReportedDurationSecs: 240}
	if !outroShortCandidate(c, 240) {
		t.Error("末句 150 秒、曲长 240 秒,应算末句早")
	}
	c.sourceReportedDurationSecs = 190
	if outroShortCandidate(c, 190) {
		t.Error("末句跟曲长吻合的不算")
	}
	c.sourceReportedDurationSecs = 120
	if outroShortCandidate(c, 120) {
		t.Error("末句超出曲长的不算")
	}
}

// 重新标的时候,上一批留下的标记要清掉;没有本地曲长时一律不标。
func TestMarkOutroOnlyShortResets(t *testing.T) {
	cands := []lyricCandidate{{source: "qq", lyrics: tiLRC(outroSong()), sourceReportedDurationSecs: 240, outroOnlyShort: true}}
	markOutroOnlyShort(lyricProviders(), cands, outroLocal)
	if cands[0].outroOnlyShort {
		t.Error("没有写了尾声的那家作证,标记应清掉")
	}
	cands[0].outroOnlyShort = true
	markOutroOnlyShort(lyricProviders(), cands, 0)
	if cands[0].outroOnlyShort {
		t.Error("没有本地曲长,标记应清掉")
	}
}

func TestOutroVocable(t *testing.T) {
	for _, s := range []string{"La la la", "Oh-oh-oh, yeah", "(Yeah)", "Na-na-na, na-na-na", "啦啦啦", "哦 哦", "ラララ ララ", "ああ", "라라라", "오오 예", "ла-ла-ла", "Whoa-whoa", "Mmm-hmm"} {
		if !outroVocable(s) {
			t.Errorf("%q 是哼唱", s)
		}
	}
	for _, s := range []string{"", "Thank you", "Oh my love", "away", "you", "はな", "啊我爱你", "나", "на", "Come on", "I", "La vie"} {
		if outroVocable(s) {
			t.Errorf("%q 不是哼唱", s)
		}
	}
}

func TestBilingualCreditByLine(t *testing.T) {
	for _, s := range []string{"混音工程师 Mixed by 某某", "鼓 Drums by Somebody", "弦乐编写与指挥 Strings Arranged & Conducted by Somebody"} {
		if !bilingualCreditByRe.MatchString(s) {
			t.Errorf("%q 是职员表行", s)
		}
	}
	for _, s := range []string{"Mixed by Somebody", "小提琴 Violins", "我站在这里", "陪着你 baby"} {
		if bilingualCreditByRe.MatchString(s) {
			t.Errorf("%q 不该当职员表行", s)
		}
	}
}
