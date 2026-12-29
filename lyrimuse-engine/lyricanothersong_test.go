package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"testing"
)

const anotherSongLocal = 180.0

func anotherSongLines(word string, start, step float64) []tiLine {
	var out []tiLine
	for k := 0; k < 14; k++ {
		out = append(out, tiLine{start + float64(k)*step, fmt.Sprintf("%s %s %s %s", word, tlWord(k), word, tlWord(k+5))})
	}
	return out
}

func anotherSongRaw(source, title string, srcDur float64, words bool, lines []tiLine) lyricSourceResult {
	r := lyricSourceResult{source: source, lyr: tiLRC(lines), matchTitle: title, matchArtist: "Some Singer", srcDur: srcDur}
	if words {
		r.yrc = outroYRC(lines)
	}
	return r
}

// 歌名对不上、带逐字的那份挑中了同一歌手的另一首:另有歌名满档的候选、又说得准不是同一首歌时让位;是同一首歌的译名、拼音写法、
// 说不准的都不动。
func TestAnotherSongYieldsToTitleBacked(t *testing.T) {
	setFeatureForTest(t, func(f *featureFlags) {
		f.LyricsSources = nil
		f.LyricsSourceMode = lyricsModeSmart
		f.PreferLocalFileLyrics = false
	})
	wrong := func(source string) lyricSourceResult {
		return anotherSongRaw(source, "Other Tune", 180, true, anotherSongLines("elsewhere", 7, 12))
	}
	right := anotherSongLines("rightful", 10, 11.3)
	plain := func(source, title, body string, dur float64) lyricSourceResult {
		return lyricSourceResult{source: source, lyr: body, matchTitle: title, matchArtist: "Some Singer", srcDur: dur, plainOnly: true}
	}
	hangul := strings.Repeat("너를 처음 만난 그날의 기억\n바람이 불어오는 언덕에서\n우리는 함께 노래했지\n", 4)
	cases := []struct {
		name  string
		raw   []lyricSourceResult
		want  string // 冠军
		plain string // 没有冠军时的纯文本
	}{
		{"另一首歌", []lyricSourceResult{wrong("qq"), wrong("kugou"), anotherSongRaw("lrclib", "Right Song", 180, false, right)}, "lrclib", ""},
		{"歌名满档的那份曲长差太多", []lyricSourceResult{wrong("qq"), wrong("kugou"), anotherSongRaw("lrclib", "Right Song", 182, false, right)}, "qq", ""},
		{"歌名满档的那份带扣分", []lyricSourceResult{wrong("qq"), wrong("kugou"), anotherSongRaw("lrclib", "Right Song", 180, false, right[:9])}, "qq", ""},
		{"歌名只有括号差异", []lyricSourceResult{wrong("qq"), wrong("kugou"), anotherSongRaw("lrclib", "Right Song (Live)", 180, false, right)}, "qq", ""},
		{"每句起点对得上的是罗马字写法", []lyricSourceResult{wrong("qq"), wrong("kugou"), anotherSongRaw("lrclib", "Right Song", 180, false, anotherSongLines("romaji", 7.2, 12))}, "qq", ""},
		{"有一份歌名满档的跟它起点一致", []lyricSourceResult{wrong("qq"), wrong("kugou"), anotherSongRaw("lrclib", "Right Song", 180, false, right),
			anotherSongRaw("deezer", "Right Song", 180, false, anotherSongLines("romaji", 7.2, 12))}, "qq", ""},
		{"行数太少判不了", []lyricSourceResult{wrong("qq"), wrong("kugou"), anotherSongRaw("lrclib", "Right Song", 180, false,
			[]tiLine{{20, "rightful words of the song one"}, {60, "rightful words of the song two"}, {100, "rightful words of the song three"}, {150, "rightful words of the song four"}})}, "qq", ""},
		{"对的只有纯文本、文字不同", []lyricSourceResult{wrong("qq"), wrong("kugou"), plain("deezer", "Right Song", hangul, 180)}, "", "deezer"},
		{"纯文本那份是另一首的不拿来兜底", []lyricSourceResult{wrong("qq"), wrong("kugou"), plain("lrclib", "Other Tune", untimedLyricsText(tiLRC(anotherSongLines("elsewhere", 7, 12))), 180),
			plain("deezer", "Right Song", hangul, 180)}, "", "deezer"},
		{"纯文本跟它同一种文字", []lyricSourceResult{wrong("qq"), wrong("kugou"), plain("deezer", "Right Song", untimedLyricsText(tiLRC(right)), 180)}, "qq", ""},
		{"纯文本曲长差太多", []lyricSourceResult{wrong("qq"), wrong("kugou"), plain("deezer", "Right Song", hangul, 182)}, "qq", ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			raw := map[string]lyricSourceResult{}
			for _, r := range c.raw {
				raw[r.source] = r
			}
			ranked := rankLyricSourceResults("Some Singer", "Right Song", "", anotherSongLocal, raw)
			merged := mergeLyricCandidateRounds("Some Singer", "Right Song", "", anotherSongLocal, ranked, nil)
			for i, scored := range [][]scoredLyricCandidateResult{ranked, merged} {
				got := ""
				if p := pickLyricCandidate(scored); p != nil {
					got = p.Source
				}
				if got != c.want {
					t.Fatalf("流水线 %d:冠军 %q,期望 %q", i, got, c.want)
				}
				if got != "" {
					continue
				}
				if _, source := autoPlainTextFallback(scored, "", plainTextQuery{"Some Singer", "Right Song", "", anotherSongLocal}); source != c.plain {
					t.Errorf("流水线 %d:纯文本来自 %q,期望 %q", i, source, c.plain)
				}
			}
		})
	}
}

// 拉丁字母的纯文本可能是原文的罗马字版,不拿它否决;原文写成别的文字、一点都不相同才算。
func TestSameSongVerdictPlainText(t *testing.T) {
	han := scoredLyricCandidateResult{Lyrics: tiLRC([]tiLine{{5, "我在風裡等你回來的那一天"}, {15, "城市的燈火慢慢熄滅了"}, {25, "只剩下我一個人在這裡唱著歌"}})}
	plain := func(s string) scoredLyricCandidateResult {
		return scoredLyricCandidateResult{PlainTextOnly: true, Lyrics: s}
	}
	if v := sameSongVerdict(han, plain(strings.Repeat("wo zai feng li deng ni hui lai de na yi tian\n", 3))); v != sameSongUnknown {
		t.Errorf("拉丁字母的纯文本说不准,得到 %v", v)
	}
	if v := sameSongVerdict(han, plain(strings.Repeat("너를 처음 만난 그날의 기억\n", 5))); v != sameSongNo {
		t.Errorf("谚文对汉字、一点都不相同,应说不是,得到 %v", v)
	}
	if v := sameSongVerdict(han, plain(strings.Repeat("山頂的雪化成了溪水流過村莊\n", 5))); v != sameSongUnknown {
		t.Errorf("同一种文字、只有纯文本,说不准,得到 %v", v)
	}
	if v := sameSongVerdict(han, plain("너를 처음")); v != sameSongUnknown {
		t.Errorf("正文太短说不准,得到 %v", v)
	}
}

// 播放器本地数据给的身份不受歌名影响。
func TestAnotherSongKeepsPlayerIdentity(t *testing.T) {
	results := []scoredLyricCandidateResult{
		{Source: "qq", Score: 900, Title: "Other Tune", Lyrics: tiLRC(anotherSongLines("elsewhere", 7, 12)), SourceReportedDurationSecs: 180, IdentityFromLocalClient: true},
		{Source: "lrclib", Score: 700, Title: "Right Song", Lyrics: tiLRC(anotherSongLines("rightful", 10, 11.3)), SourceReportedDurationSecs: 180},
	}
	q := plainTextQuery{"Some Singer", "Right Song", "", anotherSongLocal}
	markAnotherSongLyrics(lyricProviders(), results, q)
	if results[0].anotherSong || results[0].Score != 900 {
		t.Errorf("本地给定身份的不该让位:%+v", results[0].ScoreTerms)
	}
	results[0].IdentityFromLocalClient = false
	results[0].ScoreTerms = []scoreTerm{{Kind: scoreTermTitleMatch, Points: 30}}
	markAnotherSongLyrics(lyricProviders(), results, q)
	if results[0].anotherSong {
		t.Error("歌名沾得上边(或从互证伙伴继承到)的不该让位")
	}
	results[0].ScoreTerms = nil
	results[1].Title = "Right Song (Live)"
	if p := titleMatchTierPoints(results[1].Title, q.title); p <= 0 || p >= titleMatchFullPoints {
		t.Fatalf("用例前提:歌名沾得上边、不满档,得到 %d", p)
	}
	markAnotherSongLyrics(lyricProviders(), results, q)
	if results[0].anotherSong {
		t.Error("另一份歌名也没满档,不能拿来否决")
	}
	results[1].Title = "Right Song"
	markAnotherSongLyrics(lyricProviders(), results, q)
	if !results[0].anotherSong || results[0].Score != lyricScoreFloor || scoreTermPoints(results[0].ScoreTerms, scoreTermTitleMatch) != lyricScoreFloor-900 {
		t.Errorf("应标成另一首、压到底分并记在歌名那一项:%d %+v", results[0].Score, results[0].ScoreTerms)
	}
}

// 存量:库里现在这份就是这一轮判成另一首歌的那份。有带时间轴的就换上(它没有逐字也换);只有纯文本能用的,清成纯文本、
// 导出过的歌词文件删掉、判决留着。
func TestRescoreReplacesAnotherSongLyrics(t *testing.T) {
	right := tiLRC(anotherSongLines("rightful", 10, 11.3))
	hangul := strings.Repeat("너를 처음 만난 그날의 기억\n바람이 불어오는 언덕에서\n우리는 함께 노래했지\n", 4)
	for title, timed := range map[string]bool{"Right Song": true, "Right Ballad": false} { // 歌名不同:LRCLIB 的结果按歌名缓存
		t.Run(fmt.Sprintf("timed=%v", timed), func(t *testing.T) {
			setupRescoreTest(t, []string{"deezer", "lrclib"}, nil)
			withLyricsDir(t)
			wrong := anotherSongLines("elsewhere", 7, 12)
			deezerResolve = func(ctx context.Context, artist, _, album string, durationSecs float64, isrc string) deezerResult {
				return deezerResult{lyrics: tiLRC(wrong), title: "Other Tune", artist: artist, durationSecs: 180}
			}
			row := map[string]any{"trackName": title, "artistName": rescoreTestArtist, "albumName": "", "duration": 180}
			if timed {
				row["syncedLyrics"] = right
			} else {
				row["plainLyrics"] = hangul
			}
			hit, _ := json.Marshal(row)
			withKugouFake(t, func(target string) (int, string) {
				switch target {
				case "https://lrclib.net/api/get":
					return http.StatusOK, string(hit)
				case "https://lrclib.net/api/search":
					return http.StatusOK, "[" + string(hit) + "]"
				}
				return http.StatusNotFound, ""
			})
			sharedHostGuard().rateFor = func(string) hostRate { return hostRate{perSec: 1000, burst: 1000} }
			key := enrichKey(rescoreTestArtist, title, "")
			enrichMu.Lock()
			enrichCache = enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt(tiLRC(wrong)), LyricsYRC: bt(outroYRC(wrong)), LyricsSource: "deezer", LyricsScore: 900,
				LyricsScoringVersion: lyricsScoringVersion - 1, DurationSecs: 180}})
			enrichMu.Unlock()
			exportLyricsFilesFor(key)
			if len(lyricsFilesOwnedBy(key)) == 0 {
				t.Fatal("用例前提:导出了歌词文件")
			}

			rescoreLyrics(context.Background(), key, rescoreTestArtist, title, "", 180)

			enrichMu.Lock()
			e := enrichCache.at(key)
			enrichMu.Unlock()
			if e.LyricsDecision == nil {
				t.Fatal("这一轮的判决应留着")
			}
			if timed {
				if e.LyricsSource != "lrclib" || !e.LyricsYRC.IsZero() {
					t.Fatalf("应换成歌名对得上的那份,得到 %q", e.LyricsSource)
				}
				return
			}
			if !e.Lyrics.IsZero() || e.LyricsSource != "" || !strings.Contains(e.PlainLyrics.String(), "바람이") || e.PlainLyricsSource != "lrclib" {
				t.Fatalf("应只留对的那份纯文本,得到 source=%q plain=%q", e.LyricsSource, e.PlainLyricsSource)
			}
			if len(lyricsFilesOwnedBy(key)) != 0 {
				t.Error("另一首歌的歌词文件应删掉")
			}
		})
	}
}
