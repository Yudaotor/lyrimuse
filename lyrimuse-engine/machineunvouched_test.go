package main

import (
	"context"
	"fmt"
	"net/http"
	"strings"
	"testing"
)

const unvouchedTestArtist, unvouchedTestTitle, unvouchedTestAlbum = "Lyrimuse测试歌手", "独自的夜", "独自的夜"

// unvouchedTestTranscript:带机器生成标记、每行都不一样的转写,lines 行、每行 10 个字上下。
func unvouchedTestTranscript(lines int) (lrc, yrc string) {
	const words = "谁会想着夜里独自走过那条长街看见灯火慢慢熄灭以后又被风吹亮还记得你说过的话都留在昨天的雨中没有人回答我只好继续唱给自己听"
	r := []rune(words)
	var l, y strings.Builder
	l.WriteString("[by:天琴实验室AI生成v1.0]\n")
	for i := range lines {
		at := 10 + i*8
		text := string(r[(i*7)%40 : (i*7)%40+10+i%5])
		fmt.Fprintf(&l, "[%02d:%02d.00]%s\n", at/60, at%60, text)
		fmt.Fprintf(&y, "[%d,3000](%d,3000,0)%s\n", at*1000, at*1000, text)
	}
	return l.String(), y.String()
}

func unvouchedTestRaw() lyricSourceResult {
	lrc, yrc := unvouchedTestTranscript(24)
	return lyricSourceResult{lyr: lrc, yrc: yrc, matchTitle: unvouchedTestTitle, matchArtist: unvouchedTestArtist, matchAlbum: unvouchedTestAlbum, srcDur: 230}
}

// 没有任何印证的机器转写:歌名、歌手、时长都对得上,又没有源说没有人声时,拿底分兜底;差一条就照旧判废。
func TestUnvouchedTranscriptRelease(t *testing.T) {
	type in struct {
		title, album string
		dur          float64
		raw          map[string]lyricSourceResult
		ctx          context.Context
		sources      map[string]bool
	}
	run := func(t *testing.T, edit func(*in)) *scoredLyricCandidateResult {
		t.Helper()
		c := in{title: unvouchedTestTitle, album: unvouchedTestAlbum, dur: 230, raw: map[string]lyricSourceResult{"qq": unvouchedTestRaw()}, ctx: context.Background()}
		edit(&c)
		setFeatureForTest(t, func(f *featureFlags) { f.LyricsSources = c.sources })
		withLRCLIBFake(t, func(*http.Request) (int, http.Header, string) { return http.StatusOK, nil, "[]" })
		lrclibNoneCache.put(lrclibCacheKey(unvouchedTestArtist, c.title, c.album, c.dur), lrclibCached{asked: c.dur})
		scored := rankLyricSourceResults(unvouchedTestArtist, c.title, c.album, c.dur, c.raw)
		return scoredBySource(witnessMachineTranscripts(c.ctx, unvouchedTestArtist, c.title, c.album, c.dur, scored), "qq")
	}
	editQQ := func(f func(*lyricSourceResult)) func(*in) {
		return func(c *in) { r := c.raw["qq"]; f(&r); c.raw["qq"] = r }
	}
	for name, edit := range map[string]func(*in){
		"都对得上":     func(*in) {},
		"时长差 2 秒":  editQQ(func(r *lyricSourceResult) { r.srcDur = 232 }),
		"歌名只差标点空格": editQQ(func(r *lyricSourceResult) { r.matchTitle = "独自 的夜" }),
	} {
		t.Run("放行:"+name, func(t *testing.T) {
			r := run(t, edit)
			if r == nil || r.Score != lyricScoreFloor || !r.hasScoreTerm(scoreTermMachineUnvouched) || r.hasScoreTerm(scoreRejectMachineGenerated) {
				t.Fatalf("应放行成底分,得到 %+v", r)
			}
			if !strings.Contains(r.Lyrics, "谁会想着夜里") || r.LyricsYRC == "" {
				t.Error("正文和逐字应原样")
			}
		})
	}
	hinted := func(title string) func(*in) {
		return func(c *in) {
			c.title = title
			r := c.raw["qq"]
			r.matchTitle = title
			c.raw["qq"] = r
		}
	}
	plain := lyricSourceResult{lyr: "人工写的第一句\n跟转写完全不同的第二句\n第三句也是另一首歌的内容\n最后一句", plainOnly: true, matchTitle: unvouchedTestTitle, matchArtist: unvouchedTestArtist}
	for name, edit := range map[string]func(*in){
		"时长差过 2 秒": editQQ(func(r *lyricSourceResult) { r.srcDur = 232.5 }),
		"时长短过 2 秒": editQQ(func(r *lyricSourceResult) { r.srcDur = 227.5 }),
		"源没报时长":    editQQ(func(r *lyricSourceResult) { r.srcDur = 0 }),
		"本地时长不知道":  func(c *in) { c.dur = 0 },
		"歌名多出一截":   editQQ(func(r *lyricSourceResult) { r.matchTitle = unvouchedTestTitle + "（现场）" }),
		"歌手不是这一位":  editQQ(func(r *lyricSourceResult) { r.matchArtist = "另一位歌手" }),
		"末句离曲终太远": func(c *in) {
			c.dur = 480
			editQQ(func(r *lyricSourceResult) { r.srcDur = 480 })(c)
		},
		"正文太短":       editQQ(func(r *lyricSourceResult) { r.lyr, r.yrc = unvouchedTestTranscript(4) }),
		"源那边的专辑是钢琴曲": editQQ(func(r *lyricSourceResult) { r.matchAlbum = "钢琴曲精选" }),
		"源那边的专辑是伴奏":  editQQ(func(r *lyricSourceResult) { r.matchAlbum = "独自的夜 (伴奏)" }),
		"本地歌名带乐器":    hinted("独自的夜 (钢琴独奏)"),
		"本地歌名带伴奏":    hinted("独自的夜 (伴奏)"),
		"本地专辑是轻音乐":   func(c *in) { c.album = "睡前轻音乐" },
		"别的源有人工纯文本":  func(c *in) { c.raw["genie"] = plain },
		"有源说纯音乐": func(c *in) {
			c.raw["lrclib"] = lyricSourceResult{instrumental: true, matchTitle: unvouchedTestTitle, matchArtist: unvouchedTestArtist}
		},
		"有源说有歌没词":      func(c *in) { c.raw["netease"] = lyricSourceResult{ne: neteaseInfo{TrackFoundNoLyrics: true}} },
		"有源说没有人声":      editQQ(func(r *lyricSourceResult) { r.noVocals = true }),
		"关掉了会说纯音乐的一家":  func(c *in) { c.sources = map[string]bool{"qq": true, "lrclib": true, "netease": true, "kugou": true} },
		"这一轮限定了不问其中一家": func(c *in) { c.ctx = withLyricSourceOnly(c.ctx, []string{"qq", "lrclib", "netease", "kugou"}) },
	} {
		t.Run("不放:"+name, func(t *testing.T) {
			if r := run(t, edit); r == nil || r.Score >= 0 {
				t.Fatalf("应照旧判废,得到 %+v", r)
			}
		})
	}
}

// 判据逐条单独看:打分那边的扣分项不参与。
func TestUnvouchedTranscriptIsThisSong(t *testing.T) {
	lrc, _ := unvouchedTestTranscript(24)
	short, _ := unvouchedTestTranscript(6)
	base := scoredLyricCandidateResult{Title: unvouchedTestTitle, Artist: unvouchedTestArtist, Album: unvouchedTestAlbum, SourceReportedDurationSecs: 230, Lyrics: lrc}
	for _, c := range []struct {
		name string
		dur  float64
		edit func(*scoredLyricCandidateResult)
		want bool
	}{
		{"都对得上", 230, func(*scoredLyricCandidateResult) {}, true},
		{"歌名多出一截", 230, func(r *scoredLyricCandidateResult) { r.Title += "（现场）" }, false},
		{"歌名是另一首", 230, func(r *scoredLyricCandidateResult) { r.Title = "柒月" }, false},
		{"歌手不是这一位", 230, func(r *scoredLyricCandidateResult) { r.Artist = "另一位歌手" }, false},
		{"源没报时长", 1.5, func(r *scoredLyricCandidateResult) { r.SourceReportedDurationSecs = 0 }, false},
		{"本地时长不知道", 0, func(r *scoredLyricCandidateResult) { r.SourceReportedDurationSecs = 1.5 }, false},
		{"时长差过 2 秒", 227.9, func(*scoredLyricCandidateResult) {}, false},
		{"源的专辑标着伴奏", 230, func(r *scoredLyricCandidateResult) { r.Album += " (伴奏)" }, false},
		{"源的专辑是钢琴曲", 230, func(r *scoredLyricCandidateResult) { r.Album = "钢琴曲精选" }, false},
		{"正文太短", 230, func(r *scoredLyricCandidateResult) { r.Lyrics = short }, false},
	} {
		r := base
		c.edit(&r)
		if got := unvouchedTranscriptIsThisSong(unvouchedTestArtist, unvouchedTestTitle, c.dur, r); got != c.want {
			t.Errorf("%s:unvouchedTranscriptIsThisSong = %v,want %v", c.name, got, c.want)
		}
	}
}

// 放行过的转写再合并一轮:结论带着走;合进来有源说没有人声就收回,合进来人工词就排在它前面。
func TestUnvouchedTranscriptAcrossRounds(t *testing.T) {
	scored := rankLyricSourceResults(unvouchedTestArtist, unvouchedTestTitle, unvouchedTestAlbum, 230, map[string]lyricSourceResult{"qq": unvouchedTestRaw()})
	merge := func(extra ...scoredLyricCandidateResult) []scoredLyricCandidateResult {
		in := append([]scoredLyricCandidateResult(nil), scored...)
		for i := range in {
			in[i].machineUnvouched = true
		}
		return mergeLyricCandidateRounds(unvouchedTestArtist, unvouchedTestTitle, unvouchedTestAlbum, 230, in, extra)
	}
	again := mergeLyricCandidateRounds(unvouchedTestArtist, unvouchedTestTitle, unvouchedTestAlbum, 230, merge(), nil)
	if r := scoredBySource(again, "qq"); r.Score != lyricScoreFloor || !r.machineUnvouched {
		t.Errorf("再合并一轮应还是底分,得到 %+v", r)
	}
	for name, marker := range map[string]scoredLyricCandidateResult{
		"纯音乐":  {Source: "lrclib", Score: -1, Instrumental: true},
		"有歌没词": {Source: "netease", Score: -1, TrackFoundNoLyrics: true},
	} {
		if r := scoredBySource(merge(marker), "qq"); r.Score >= 0 {
			t.Errorf("后来有源说%s,应收回", name)
		}
	}
	human := scoredLyricCandidateResult{Source: "netease", Title: unvouchedTestTitle, Artist: unvouchedTestArtist, SourceReportedDurationSecs: 230,
		Lyrics: "[00:12.00]人工写的第一句\n[01:20.00]跟转写不一样的第二句\n[02:40.00]还有第三句\n[03:35.00]最后一句"}
	if got := merge(human); got[0].Source != "netease" || got[0].Score < lyricScoreFloor+lyricsUpgradeMinGain {
		t.Errorf("人工词应排在前面、分数够换掉它,得到 %s %d 分", got[0].Source, got[0].Score)
	}
}

// 缓存里是没人印证的转写时,带逐字也照样重试,人工逐行词换得掉它;有印证的、用户自己选的不受影响。
func TestUnvouchedTranscriptYieldsToHumanLyrics(t *testing.T) {
	setFeatureForTest(t, func(f *featureFlags) { f.LyricsSources = nil })
	lrc, yrc := unvouchedTestTranscript(24)
	e := enrichEntry{Lyrics: bt(lrc), LyricsYRC: bt(yrc), LyricsSource: "qq", LyricsScore: lyricScoreFloor,
		LyricsScoringVersion: lyricsScoringVersion, LyricsScoringRevision: lyricsScoringRevision}
	human := scoredLyricCandidateResult{Source: "netease", Score: 300, Lyrics: "[00:12.00]人工写的第一句\n[01:20.00]第二句\n[03:35.00]最后一句"}
	vouched, mine, typed := e, e, e
	vouched.LyricsScore = 700
	mine.ManualLyrics = true
	typed.Lyrics, typed.LyricsYRC = bt(human.Lyrics), bt("[12000,3000](12000,3000,0)人工写的第一句")
	for _, c := range []struct {
		name string
		e    enrichEntry
		want bool
	}{{"没人印证的转写", e, true}, {"有印证的转写", vouched, false}, {"用户手改过的", mine, false}, {"底分的人工词", typed, false}} {
		if got := unvouchedTranscriptShown(c.e); got != c.want {
			t.Errorf("%s:unvouchedTranscriptShown = %v", c.name, got)
		}
		if got := needsLyricsRetry(c.e, false, false, true); got != c.want {
			t.Errorf("%s:needsLyricsRetry = %v", c.name, got)
		}
		p := human
		p.Lyrics = "[00:12.00]换上来的另一份\n[01:20.00]第二句\n[03:35.00]最后一句"
		if got := rescoreWouldLoseWordTiming(c.e, nil, &p); got != !c.want {
			t.Errorf("%s:rescoreWouldLoseWordTiming = %v", c.name, got)
		}
	}
	if !lyricsUpgradeApplies(e, []scoredLyricCandidateResult{human}, &human, 230) {
		t.Error("人工词来了应换掉")
	}
}
