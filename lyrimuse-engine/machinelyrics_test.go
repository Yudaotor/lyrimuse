package main

import (
	"encoding/base64"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"
)

// kgMachineLRC / kgMachineYRC:The xx《Intro》缓存里酷狗胜出的那份(`[by:天琴实验室生成]`)。这首是纯音乐,同一轮 LRCLIB
// 说纯音乐,别家都没有词。
func kgMachineLRC(t *testing.T) string {
	return readTestdata(t, "testdata/kugou/thexx-intro-machine.lrc")
}
func kgMachineYRC(t *testing.T) string {
	return readTestdata(t, "testdata/kugou/thexx-intro-machine.yrc")
}

func readTestdata(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

var yrcWordAbsRe = regexp.MustCompile(`\((\d+),(\d+),(\d+)\)`)

// kgKRCFromYRC 把缓存里的 YRC(词始是绝对时间)还原成 KRC(词始相对行始),krcToYRC 的逆变换。
func kgKRCFromYRC(yrc string) string {
	lines := strings.Split(yrc, "\n")
	for i, line := range lines {
		m := krcLineRegex.FindStringSubmatch(line)
		if m == nil {
			continue
		}
		start, _ := strconv.Atoi(m[2])
		lines[i] = m[1] + yrcWordAbsRe.ReplaceAllStringFunc(m[3], func(tok string) string {
			w := yrcWordAbsRe.FindStringSubmatch(tok)
			abs, _ := strconv.Atoi(w[1])
			return fmt.Sprintf("<%d,%s,%s>", abs-start, w[2], w[3])
		})
	}
	return strings.Join(lines, "\n")
}

func TestLyricMachineGenerated(t *testing.T) {
	for _, c := range []struct {
		body string
		want bool
	}{
		{"[by:天琴实验室AI生成v1.0]\n[00:01.00]a", true},
		{"[by:天琴实验室生成]\n[00:01.00]a", true},
		{"[by:天琴实验室AI识别v1.0]\n[00:01.00]a", true},
		{"[ti:x]\n[by: 天琴实验室生成 ]\n[00:01.00]a", true},
		{"[00:00.00]此歌词为AI语音识别自动生成\n[00:01.00]a", true},
		{"[by:网易云音乐]\n[00:01.00]a", false},
		{"[by:]\n[00:01.00]a", false},
		{"[by:感谢天琴实验室]\n[00:01.00]a", false},
		{"[00:01.00]天琴实验室生成", false},
		{"", false},
	} {
		if got := lyricMachineGenerated(c.body); got != c.want {
			t.Errorf("lyricMachineGenerated(%q) = %v,期望 %v", c.body, got, c.want)
		}
	}
	if !lyricMachineGenerated(kgMachineLRC(t)) || !lyricMachineGenerated(kgMachineYRC(t)) {
		t.Error("The xx《Intro》那份应认作机器生成")
	}
}

// 酷狗网络取词:KRC 的 `[by:]` 是天琴实验室时结果带上 machineGenerated;fmt=lrc 那份同样认。
func TestKugouFetchLyricFlagsMachineGenerated(t *testing.T) {
	machineKRC := kgKRCFromYRC(kgMachineYRC(t))
	if krcToLRC(machineKRC) == "" {
		t.Fatal("还原出的 KRC 压不出整行")
	}
	for _, c := range []struct {
		name string
		krc  string
		lrc  string
		want bool
	}{
		{"KRC 是机器生成的", machineKRC, "", true},
		{"人工的 KRC", kgTestKRC, "", false},
		{"只有 fmt=lrc,是机器生成的", "", kgMachineLRC(t), true},
	} {
		t.Run(c.name, func(t *testing.T) {
			withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
				if !strings.HasSuffix(target, ".kugou.com/download") {
					return http.StatusNotFound, ""
				}
				if r.URL.Query().Get("fmt") == "krc" {
					if c.krc == "" {
						return http.StatusOK, `{"status":200,"content":""}`
					}
					return http.StatusOK, `{"status":200,"content":"` + kgTestKRCContent(t, c.krc) + `"}`
				}
				return http.StatusOK, `{"status":200,"content":"` + base64.StdEncoding.EncodeToString([]byte(c.lrc)) + `"}`
			})
			got, ok, _ := kugouFetchLyric(qqRoundCtx(), "1", "k")
			if !ok || got.machineGenerated != c.want {
				t.Fatalf("ok=%v machineGenerated=%v,期望 %v", ok, got.machineGenerated, c.want)
			}
			if r := kugouSourceResult(kugouResult{lrc: got.lrc, machineGenerated: got.machineGenerated}); r.machineGenerated != c.want {
				t.Error("kugouSourceResult 没把 machineGenerated 带过去")
			}
		})
	}
}

// 打分层对所有源一样:机器生成、这一轮没有别家正文一致的判废;有一家一致就照常打分。The xx《Intro》那一轮只剩 LRCLIB 的纯音乐。
func TestScoreRejectsUncorroboratedMachineLyrics(t *testing.T) {
	const artist, title, album, dur = "The xx", "Intro", "xx", 127.92
	machine := kgMachineLRC(t)
	plainBody := strings.Replace(machine, "[by:天琴实验室生成]\n", "", 1)

	t.Run("酷狗独家机器转写,LRCLIB 说纯音乐", func(t *testing.T) {
		scored := rankLyricSourceResults(artist, title, album, dur, map[string]lyricSourceResult{
			"kugou":  kugouSourceResult(kugouResult{lrc: machine, yrc: kgMachineYRC(t), title: title, artist: artist, album: album, durationSecs: dur}),
			"lrclib": {instrumental: true, matchTitle: title, matchArtist: artist},
		})
		kg := scoredBySource(scored, "kugou")
		if kg == nil || kg.Score != -1 || len(kg.ScoreTerms) == 0 || kg.ScoreTerms[0].Kind != scoreRejectMachineGenerated {
			t.Fatalf("酷狗那条应判 %s,得到 %+v", scoreRejectMachineGenerated, kg)
		}
		if p := pickLyricCandidate(scored); p != nil {
			t.Fatalf("不该选出歌词,选了 %s", p.Source)
		}
		if ok, src := instrumentalFromScored(scored, artist, title, album, dur); !ok || src != "lrclib" {
			t.Errorf("应落到 LRCLIB 的纯音乐,得到 %v %q", ok, src)
		}
	})

	t.Run("正文里的 by 被摘掉,酷狗从 KRC 认出的照样算", func(t *testing.T) {
		scored := rankLyricSourceResults(artist, title, album, dur, map[string]lyricSourceResult{
			"kugou": kugouSourceResult(kugouResult{lrc: plainBody, title: title, artist: artist, durationSecs: dur, machineGenerated: true}),
		})
		if kg := scoredBySource(scored, "kugou"); kg == nil || kg.Score != -1 {
			t.Fatalf("应判废,得到 %+v", kg)
		}
	})

	t.Run("QQ 交的也挡", func(t *testing.T) {
		scored := rankLyricSourceResults(artist, title, album, dur, map[string]lyricSourceResult{
			"qq": {lyr: machine, matchTitle: title, matchArtist: artist},
		})
		if q := scoredBySource(scored, "qq"); q == nil || q.Score != -1 || q.ScoreTerms[0].Kind != scoreRejectMachineGenerated {
			t.Fatalf("QQ 那条应判废,得到 %+v", q)
		}
	})

	t.Run("别家正文一致就照常用", func(t *testing.T) {
		// 时间轴整份相同的两份算同一家(timelinesIdentical),QQ 那份整体挪 2 秒,算独立的一家。
		shifted := regexp.MustCompile(`\[00:(\d\d)`).ReplaceAllStringFunc(plainBody, func(m string) string {
			sec, _ := strconv.Atoi(m[4:])
			return fmt.Sprintf("[00:%02d", sec+2)
		})
		scored := rankLyricSourceResults(artist, title, album, dur, map[string]lyricSourceResult{
			"kugou": kugouSourceResult(kugouResult{lrc: machine, title: title, artist: artist, durationSecs: dur}),
			"qq":    {lyr: shifted, matchTitle: title, matchArtist: artist},
		})
		kg := scoredBySource(scored, "kugou")
		if kg == nil || kg.Score < 0 || len(kg.ConsensusPeers) == 0 {
			t.Fatalf("有互证的机器转写应照常打分,得到 %+v", kg)
		}
	})

	t.Run("合并几轮重打分时照样认", func(t *testing.T) {
		base := rankLyricSourceResults(artist, title, album, dur, map[string]lyricSourceResult{
			"kugou": kugouSourceResult(kugouResult{lrc: plainBody, title: title, artist: artist, durationSecs: dur, machineGenerated: true}),
		})
		merged := mergeLyricCandidateRounds(artist, title, album, dur, base, nil)
		if kg := scoredBySource(merged, "kugou"); kg == nil || kg.Score != -1 || kg.ScoreTerms[0].Kind != scoreRejectMachineGenerated {
			t.Fatalf("合并后应仍判废,得到 %+v", kg)
		}
	})
}

func scoredBySource(scored []scoredLyricCandidateResult, source string) *scoredLyricCandidateResult {
	for i := range scored {
		if scored[i].Source == source && !scored[i].Instrumental && !scored[i].TrackFoundNoLyrics {
			return &scored[i]
		}
	}
	return nil
}

// 存量:冠军是机器生成、判决里没有互证的条目清成没解析过,导出的文件、旁路文件一起删;别的都不动。
func TestResetMachineGeneratedLyrics(t *testing.T) {
	withTempMigrationState(t)
	dir := withTempDecisionCache(t)
	withLyricsDir(t)
	t.Setenv("LYRIMUSE_CONFIG_DIR", dir)
	t.Setenv("LYRIMUSE_CACHE_DIR", t.TempDir())
	savedPins := lyricsPinsPath
	lyricsPinsPath = filepath.Join(dir, "pins.json")
	t.Cleanup(func() {
		lyricsPinsPath = savedPins
		lyricsPins, lyricsPinsRead = nil, false
	})
	if err := os.WriteFile(lyricsPinsPath, []byte(`{"version":1,"pins":{"a|校准过|b":1787650854}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	lyricsPins, lyricsPinsRead = nil, false

	machine, human := kgMachineLRC(t), "[by:网友]\n[00:01.00]a\n[00:02.00]b\n[00:03.00]c"
	dec := func(winner string, peers ...string) *lyricsDecision {
		return &lyricsDecision{Path: lyricsDecisionPathFirstResolve, DecidedAt: 1, Winner: winner, Applied: true, Candidates: []lyricsDecisionCandidate{
			{Source: "lrclib", Score: -1, Instrumental: true},
			{Source: winner, Score: 900, ConsensusPeers: peers},
		}}
	}
	entry := func(lyr string, d *lyricsDecision) enrichEntry {
		return enrichEntry{Lyrics: bt(lyr), LyricsSource: "kugou", LyricsScore: 900, LyricsDecision: d, LyricsDecisionApplied: d,
			LyricsScoringVersion: lyricsScoringVersion, LyricsSourcesSeen: []string{"kugou"}, CoverURL: "https://example.com/c.jpg"}
	}
	external := dec("kugou")
	if err := os.MkdirAll(decisionSidecarDir(), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := writeDecisionSidecarFile(filepath.Join(decisionSidecarDir(), decisionSidecarName("a|旁路|b")),
		decisionSidecar{Key: "a|旁路|b", Latest: detailsOf(external), AppliedSame: true}); err != nil {
		t.Fatal(err)
	}
	stripped := stripDecision(external)
	sidecarEntry := entry(machine, stripped)
	sidecarEntry.LyricsDecisionApplied = stripped
	manual := entry(machine, dec("kugou"))
	manual.ManualLyrics = true
	chosen := entry(machine, dec("kugou"))
	chosen.LyricsSourceChoice = "kugou"
	inst := entry(machine, dec("kugou"))
	inst.Instrumental = true
	noWinnerCand := entry(machine, &lyricsDecision{Path: lyricsDecisionPathFirstResolve, DecidedAt: 1, Winner: "kugou", Applied: true,
		Candidates: []lyricsDecisionCandidate{{Source: "lrclib", Score: -1, Instrumental: true}}})
	qq := entry(machine, dec("qq"))
	qq.LyricsSource = "qq"
	entries := enrichMapOf(map[string]enrichEntry{
		"a|独家|b": entry(machine, dec("kugou")), "a|旁路|b": sidecarEntry, "a|QQ 独家|b": qq,
		"a|有互证|b": entry(machine, dec("kugou", "qq")), "a|人工的|b": entry(human, dec("kugou")),
		"a|锁定|b": manual, "a|选定来源|b": chosen, "a|纯音乐|b": inst, "a|校准过|b": entry(machine, dec("kugou")),
		"a|没判决|b": entry(machine, nil), "a|冠军是别家|b": entry(machine, dec("netease")), "a|判决里没有冠军那条|b": noWinnerCand,
	})
	enrichMu.Lock()
	for k, e := range entries.all() {
		enrichCache.set(k, e)
	}
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	exportLyricsFiles()
	if len(lyricsFilesOwnedBy("a|独家|b")) == 0 || len(lyricsFilesOwnedBy("a|有互证|b")) == 0 {
		t.Fatal("用例前提:导出了歌词文件")
	}

	resetMachineGeneratedLyrics()

	enrichMu.Lock()
	defer enrichMu.Unlock()
	wantReset := map[string]bool{"a|独家|b": true, "a|旁路|b": true, "a|QQ 独家|b": true}
	for k, before := range entries.all() {
		e := enrichCache.at(k)
		if wantReset[k] {
			if !e.Lyrics.IsZero() || e.LyricsSource != "" || e.LyricsDecision != nil || e.LyricsScoringVersion != 0 || e.LyricsSourcesSeen != nil {
				t.Errorf("%s 应清成没解析过,得到 source=%q lyrics=%v", k, e.LyricsSource, !e.Lyrics.IsZero())
			}
			if e.CoverURL != before.CoverURL {
				t.Errorf("%s 封面不该动", k)
			}
			continue
		}
		if !e.Lyrics.EqualString(before.Lyrics.String()) || e.LyricsSource != before.LyricsSource {
			t.Errorf("%s 不该动", k)
		}
	}
	if len(lyricsFilesOwnedBy("a|独家|b")) != 0 || len(lyricsFilesOwnedBy("a|有互证|b")) == 0 {
		t.Error("清掉的条目导出过的歌词文件应删掉,别的留着")
	}
	if _, err := os.Stat(filepath.Join(decisionSidecarDir(), decisionSidecarName("a|旁路|b"))); !os.IsNotExist(err) {
		t.Error("清掉的条目的判决旁路文件应删掉")
	}
	if !migrationDone(migrationMachineGeneratedLyrics, migrationMachineGeneratedLyricsVersion) {
		t.Error("跑完应记上水位")
	}
}
