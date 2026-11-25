package main

import (
	"testing"
)

// qqDurationRound:按 search 那页搜、挑中 chosen 那条,它的整行接口应答是 line、逐字那份是 qrc(空串 = 没有)、语种是
// language,交回 QQ 这一轮的结果。
func qqDurationRound(t *testing.T, search, chosen, line, qrc string, language int, q ProviderQuery, env RoundEnv) SourceResult {
	t.Helper()
	resetQQParityState(t)
	sf := qqSiblingFake{search: search, line: map[string]string{}, language: map[string]int{chosen: language}}
	if line != "" {
		sf.line[chosen] = line
	}
	if qrc != "" {
		sf.qrc = map[int64]string{sf.id(chosen): qrc}
	}
	sf.install(t)
	return qqProvider{}.Resolve(qqRoundCtx(), q, env)
}

// qqDurationFullQRC:逐字带译文、罗马音的那份。
func qqDurationFullQRC(t *testing.T) string {
	t.Helper()
	return `{"lyric":"` + qqEncryptQRCForTest(t, qqTestQRCXML(qqTestQRCContent)) + `","qrc_t":1,"lrc_t":0,"trans":"` +
		qqEncryptQRCForTest(t, qqTestTransLRC) + `","roma":"` + qqEncryptQRCForTest(t, qqTestQRCXML(qqTestQRCRoma)) + `"}`
}

// QQ 挑中那条自报的时长跟本地差超 12%(分母取较长的)时不交词,身份、封面、链接、曲目 ID 照旧(真实搜索结果:Татьяна Буланова
// 《Ледяное Сердце》,挑中《Grand Collection》266 秒那条)。见 09 章决策 451。
func TestQQResolveDropsLyricsOfAnotherRecording(t *testing.T) {
	raw, _ := qqSearchFixture(t, "bulanova.json")
	const mid = "002ez70139tn77"
	q := ProviderQuery{Artist: "Татьяна Буланова", Title: "Ледяное Сердце", SourceTitle: "Ледяное Сердце", Album: "Grand Collection"}
	full := qqDurationFullQRC(t)
	for _, c := range []struct {
		name  string
		local float64
		want  bool
	}{
		{"本地长 11.9%", 266 / (1 - 0.119), true},
		{"本地长 12.1%", 266 / (1 - 0.121), false},
		{"不知道本地时长", 0, true},
	} {
		q.DurationSecs = c.local
		r := qqDurationRound(t, raw, mid, qqSiblingLine(qqTestLRC), full, 0, q, RoundEnv{})
		if r.trackIDs == nil || r.trackIDs[0] != mid || r.matchTitle != "Ледяное Сердце" || r.matchAlbum != "Grand Collection" ||
			r.matchCover == "" || r.srcDur != 266 {
			t.Fatalf("%s:身份、封面、曲目 ID、时长照旧是挑中那条的:%+v", c.name, r)
		}
		for track, got := range map[string]string{"整行": r.lyr, "逐字": r.yrc, "译文": r.tr, "罗马音": r.roma} {
			if (got != "") != c.want {
				t.Errorf("%s(%.3f 秒):交%s=%v,期望 %v", c.name, c.local, track, got != "", c.want)
			}
		}
	}

	// 有曲无词、纯音乐占位、没有人声的语种、只有纯文本:说的是挑中那条,对不上时都不交。
	for _, c := range []struct {
		name     string
		line     string
		language int
		got      func(r SourceResult) bool
	}{
		{"有曲无词", qqTestNoLyric, 0, func(r SourceResult) bool { return r.trackFoundNoLyrics }},
		{"纯音乐占位", qqSiblingLine("[00:00.00]纯音乐，请欣赏"), 0, func(r SourceResult) bool { return r.instrumental }},
		{"没有人声的语种", qqTestNoLyric, qqLanguagePureMusic, func(r SourceResult) bool { return r.noVocals }},
		{"只有纯文本", qqSiblingLine("第一句\n第二句\n第三句"), 0, func(r SourceResult) bool { return r.plainOnly && r.lyr != "" }},
	} {
		for _, d := range []struct {
			local float64
			want  bool
		}{{266 / (1 - 0.119), true}, {266 / (1 - 0.121), false}} {
			q.DurationSecs = d.local
			if got := c.got(qqDurationRound(t, raw, mid, c.line, "", c.language, q, RoundEnv{})); got != d.want {
				t.Errorf("%s(%.3f 秒):交=%v,期望 %v", c.name, d.local, got, d.want)
			}
		}
	}

	short := qqSiblingSearch(qqParityHit{"chosen", "Song", "Band", "A", 200})
	for _, c := range []struct {
		name  string
		local float64
		want  bool
	}{
		{"本地短 11.9%(分母是 QQ 那条)", 200 * (1 - 0.119), true},
		{"本地短 12.1%", 200 * (1 - 0.121), false},
	} {
		r := qqDurationRound(t, short, "chosen", qqSiblingLine(qqTestLRC), "", 0, ProviderQuery{Artist: "Band", Title: "Song", SourceTitle: "Song", Album: "A", DurationSecs: c.local}, RoundEnv{})
		if got := r.lyr != ""; got != c.want {
			t.Errorf("%s(%.3f 秒):交词=%v,期望 %v", c.name, c.local, got, c.want)
		}
	}
}

// 正在放的是 QQ 音乐、本地时长落在试听范围(59～61 秒)里时不卡:换不回整首时长的试听。别的播放器、不是在放的这首、
// 范围外的照卡。
func TestQQResolveLetsTrialLengthThrough(t *testing.T) {
	search := qqSiblingSearch(qqParityHit{"chosen", "Song", "Band", "A", 200})
	playing := RoundEnv{ForPlayingTrack: true, granted: privLocalClientIdentity}
	for _, c := range []struct {
		name   string
		player string
		local  float64
		env    RoundEnv
		want   bool
	}{
		{"QQ 音乐试听 60 秒", playerQQMusic, 60, playing, true},
		{"QQ 音乐试听 59 秒", playerQQMusic, 59, playing, true},
		{"QQ 音乐试听 61 秒", playerQQMusic, 61, playing, true},
		{"QQ 音乐 58.9 秒", playerQQMusic, 58.9, playing, false},
		{"QQ 音乐 61.1 秒", playerQQMusic, 61.1, playing, false},
		{"别的播放器 60 秒", playerSpotify, 60, playing, false},
		{"不是在放的这首", playerQQMusic, 60, RoundEnv{granted: privLocalClientIdentity}, false},
	} {
		playingFor(t, c.player)
		r := qqDurationRound(t, search, "chosen", qqSiblingLine(qqTestLRC), "", 0, ProviderQuery{Artist: "Band", Title: "Song", SourceTitle: "Song", Album: "A", DurationSecs: c.local}, c.env)
		if got := r.lyr != ""; got != c.want {
			t.Errorf("%s:交词=%v,期望 %v", c.name, got, c.want)
		}
	}
	if !qqLyricDurationFits(300, 0, RoundEnv{}) || !qqLyricDurationFits(0, 200, RoundEnv{}) {
		t.Error("哪边不知道时长(smartbox 条目没有时长)都算对得上")
	}
}
