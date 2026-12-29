package main

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// 酷我转存的天琴机器转写:真实应答裁出来的(George Benson《Breezin'》,纯音乐被配上别的歌的词;Rhye《Fatal》是人工的)。
func kwMachineLrcx(t *testing.T) string {
	return readTestdata(t, "testdata/kuwo/breezin-machine.lrcx.txt")
}
func kwHumanLrcx(t *testing.T) string { return readTestdata(t, "testdata/kuwo/fatal-human.lrcx.txt") }

const kwMachineByLine = "[by:天琴实验室AI生成v1.0]"

// kwGetlyricFrom:网页端 getlyric 的应答,行取自同一份 lrcx 原文(两个接口同一个 musicId 的行一致),不带标签。
func kwGetlyricFrom(t *testing.T, lrcx string) string {
	t.Helper()
	lines := kuwoLyricLinesFromLRC(kuwoLrcxToLRC(lrcx))
	b, err := json.Marshal(map[string]any{"code": 200, "data": map[string]any{"lrclist": lines}})
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func TestKuwoMachineMarkOf(t *testing.T) {
	m := kuwoMachineMarkOf(kwMachineLrcx(t))
	if !m.machine || m.byLine != kwMachineByLine {
		t.Fatalf("天琴署名应认出、留下署名行,得到 %+v", m)
	}
	if m := kuwoMachineMarkOf(kwHumanLrcx(t)); m.machine || m.byLine != "" {
		t.Errorf("空署名的人工歌词不该认成机器生成: %+v", m)
	}
	if m := kuwoMachineMarkOf("[by:kalakaer1]\n[00:01.00]a"); m.machine {
		t.Errorf("别的署名不算: %+v", m)
	}
	notice := kuwoMachineMarkOf("[by:]\n[00:00.10]AI语音识别 仅供参考\n[00:01.00]a")
	if !notice.machine || notice.byLine != "" {
		t.Errorf("只凭声明行认出时没有署名行可留: %+v", notice)
	}
	if m := kuwoMachineMarkOf("[by:kalakaer1]\n[00:00.10]AI语音识别 仅供参考\n[00:01.00]a"); !m.machine || m.byLine != "" {
		t.Errorf("凭声明行认出、署名是别人的:不留那一行署名: %+v", m)
	}
	lrc := "[00:01.00]a\n[00:02.00]b"
	if got := m.stamp(lrc); got != kwMachineByLine+"\n"+lrc || !lyricMachineGenerated(got) {
		t.Errorf("署名行应放在正文最前面: %q", got)
	}
	if got := m.stamp(""); got != "" {
		t.Errorf("正文为空不加: %q", got)
	}
	if already := kwMachineByLine + "\n" + lrc; m.stamp(already) != already {
		t.Error("正文自己认得出时不重复加")
	}
	if got := notice.stamp(lrc); got != lrc {
		t.Errorf("没有署名行时原样返回: %q", got)
	}
	if got := (kuwoMachineMark{}).stamp(lrc); got != lrc {
		t.Errorf("不是机器生成的原样返回: %q", got)
	}
}

// 网络取词:署名在逐字原文里,网页端那份正文不带;认出来的位带到结果上、署名行留在整行正文头上,装候选时照样认、没有互证就判废。
func TestKuwoResolveFlagsMachineGenerated(t *testing.T) {
	const artist, title, album, dur = "George Benson", "Breezin'", "Breezin'", 339.0
	search := readTestdata(t, "testdata/kuwo/search-breezin.json")
	for _, c := range []struct {
		name, lrcx string
		want       bool
	}{
		{"机器转写", kwMachineLrcx(t), true},
		{"人工", kwHumanLrcx(t), false},
	} {
		t.Run(c.name, func(t *testing.T) {
			body := string(kuwoEncodeLrcxForTest(t, c.lrcx))
			withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
				switch {
				case target == "https://search.kuwo.cn/r.s":
					return http.StatusOK, search
				case strings.HasSuffix(target, "/openapi/v1/www/lyric/getlyric"):
					return http.StatusOK, kwGetlyricFrom(t, c.lrcx)
				case target == "https://mlyric.kuwo.cn/mobi.s" && r.URL.Query().Get("lrcx") == "1":
					return http.StatusOK, body
				}
				return http.StatusNotFound, ""
			})
			r := resolveKuwoLyric(qqRoundCtx(), artist, title, album, dur)
			if r.lyrics == "" || r.yrc == "" {
				t.Fatalf("用例前提:取到了整行和逐字: %+v", r)
			}
			if r.machineGenerated != c.want || strings.HasPrefix(r.lyrics, kwMachineByLine+"\n") != c.want {
				t.Fatalf("machineGenerated=%v 正文头 %q,期望 %v", r.machineGenerated, firstLine(r.lyrics), c.want)
			}
			if got := kuwoSourceResult(r).machineGenerated; got != c.want {
				t.Errorf("kuwoSourceResult 应带上这一位: %v", got)
			}
			scored := rankLyricSourceResults(artist, title, album, dur, map[string]lyricSourceResult{
				"kuwo":   kuwoSourceResult(r),
				"lrclib": {instrumental: true, matchTitle: title, matchArtist: artist},
			})
			kw := scoredBySource(scored, "kuwo")
			rejected := kw != nil && kw.Score == -1 && len(kw.ScoreTerms) > 0 && kw.ScoreTerms[0].Kind == scoreRejectMachineGenerated
			if rejected != c.want {
				t.Errorf("判 %s = %v,期望 %v(%+v)", scoreRejectMachineGenerated, rejected, c.want, kw)
			}
		})
	}
}

// 网页端几个主机都没问成、退到 mlyric 的 lrcx=0:那份 LRC 带着 `[by:]`,逐字那份没给出署名时从它认。
func TestKuwoMobiFallbackFlagsMachineGenerated(t *testing.T) {
	const artist, title, album, dur = "George Benson", "Breezin'", "Breezin'", 339.0
	search := readTestdata(t, "testdata/kuwo/search-breezin.json")
	lrc := kwMachineByLine + "\n" + kuwoLrcxToLRC(kwMachineLrcx(t))
	mobiLRC := kuwoFakeMobiBody(t, lrc)
	withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
		switch {
		case target == "https://search.kuwo.cn/r.s":
			return http.StatusOK, search
		case strings.HasSuffix(target, "/openapi/v1/www/lyric/getlyric"):
			return http.StatusBadGateway, ""
		case target == "https://mlyric.kuwo.cn/mobi.s" && r.URL.Query().Get("lrcx") == "0":
			return http.StatusOK, mobiLRC
		case target == "https://mlyric.kuwo.cn/mobi.s":
			return http.StatusOK, "garbage"
		}
		return http.StatusNotFound, ""
	})
	lines, mark, err := kuwoFetchLyric(qqRoundCtx(), "226104924")
	if err != nil || len(lines) == 0 || !mark.machine || mark.byLine != kwMachineByLine {
		t.Fatalf("退到 mlyric 时应从那份 LRC 认出: lines=%d mark=%+v err=%v", len(lines), mark, err)
	}
	r := resolveKuwoLyric(qqRoundCtx(), artist, title, album, dur)
	if !r.machineGenerated || !strings.HasPrefix(r.lyrics, kwMachineByLine+"\n") {
		t.Fatalf("逐字解不开时应用 mlyric 那份的标记: machine=%v 正文头 %q", r.machineGenerated, firstLine(r.lyrics))
	}
}

// 客户端落盘的歌词(.lrcx 与 .lrc)同样在转换前认,署名行留在整行正文头上。
func TestKuwoLocalLyricFlagsMachineGenerated(t *testing.T) {
	dir := t.TempDir()
	resetKuwoLocalIndex(t, dir)
	machine := kwMachineLrcx(t)
	writeTestKuwoLrcx(t, dir, "George Benson - Breezin' - 226104924.lrcx", machine, time.Time{})
	writeTestKuwoFile(t, dir, "George Benson - Plain - 1.lrc", "utf8\r\n"+strings.ReplaceAll(kuwoLrcxToLRC(machine), "\n", "\r\n")+"\r\n", time.Time{})
	writeTestKuwoFile(t, dir, "George Benson - PlainTagged - 2.lrc", "utf8\r\n"+kwMachineByLine+"\r\n"+strings.ReplaceAll(kuwoLrcxToLRC(machine), "\n", "\r\n")+"\r\n", time.Time{})
	writeTestKuwoLrcx(t, dir, "Rhye - Fatal - 3.lrcx", kwHumanLrcx(t), time.Time{})
	for _, c := range []struct {
		artist, title string
		want          bool
	}{
		{"George Benson", "Breezin'", true},
		{"George Benson", "PlainTagged", true},
		{"George Benson", "Plain", false},
		{"Rhye", "Fatal", false},
	} {
		r, ok := kuwoLocalLyric(c.artist, c.title, 0)
		if !ok {
			t.Fatalf("%s:用例前提:本地命中", c.title)
		}
		if r.machineGenerated != c.want || strings.HasPrefix(r.lyrics, kwMachineByLine+"\n") != c.want || lyricMachineGenerated(r.lyrics) != c.want {
			t.Errorf("%s:machineGenerated=%v 正文头 %q,期望 %v", c.title, r.machineGenerated, firstLine(r.lyrics), c.want)
		}
		if got := kuwoSourceResult(r).machineGenerated; got != c.want {
			t.Errorf("%s:kuwoSourceResult 应带上这一位", c.title)
		}
	}
	if r, _ := kuwoLocalLyric("George Benson", "Breezin'", 0); r.yrc == "" {
		t.Error(".lrcx 照样给逐字")
	}
}

// 存量:冠军是酷我、判决里没有别家互证的条目清成没解析过,有互证的、锁定的、别家的都不动。
func TestResetUncorroboratedKuwoLyrics(t *testing.T) {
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

	lrc := "[00:01.00]a\n[00:02.00]b\n[00:03.00]c"
	dec := func(winner string, peers ...string) *lyricsDecision {
		return &lyricsDecision{Path: lyricsDecisionPathFirstResolve, DecidedAt: 1, Winner: winner, Applied: true, Candidates: []lyricsDecisionCandidate{
			{Source: "kugou", Score: -1, TrackFoundNoLyrics: true},
			{Source: winner, Score: 900, ConsensusPeers: peers},
		}}
	}
	entry := func(source string, d *lyricsDecision) enrichEntry {
		return enrichEntry{Lyrics: bt(lrc), LyricsSource: source, LyricsScore: 900, LyricsDecision: d, LyricsDecisionApplied: d,
			LyricsScoringVersion: lyricsScoringVersion, LyricsSourcesSeen: []string{source}, CoverURL: "https://example.com/c.jpg"}
	}
	manual := entry("kuwo", dec("kuwo"))
	manual.ManualLyrics = true
	picked := entry("kuwo", dec("kuwo"))
	picked.ManualPickSHA = manualPickFingerprint(lrc)
	chosen := entry("kuwo", dec("kuwo"))
	chosen.LyricsSourceChoice = "kuwo"
	inst := entry("kuwo", dec("kuwo"))
	inst.Instrumental = true
	// 现在这份歌词是早先那一轮给的(LyricsDecisionApplied),最近一轮冠军是别家:按产生现在这份的那一槽判。
	older := entry("kuwo", dec("kuwo"))
	older.LyricsDecision = dec("qq")
	entries := enrichMapOf(map[string]enrichEntry{
		"a|独家|b": entry("kuwo", dec("kuwo")), "a|早先那一轮|b": older,
		"a|有互证|b": entry("kuwo", dec("kuwo", "qq")), "a|锁定|b": manual, "a|选过这份|b": picked, "a|选定来源|b": chosen,
		"a|纯音乐|b": inst, "a|校准过|b": entry("kuwo", dec("kuwo")), "a|没判决|b": entry("kuwo", nil),
		"a|冠军是别家|b": entry("kuwo", dec("netease")), "a|QQ 独家|b": entry("qq", dec("qq")),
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

	resetUncorroboratedKuwoLyrics()

	enrichMu.Lock()
	wantReset := map[string]bool{"a|独家|b": true, "a|早先那一轮|b": true}
	for k, before := range entries.all() {
		e := enrichCache.at(k)
		if wantReset[k] {
			if !e.Lyrics.IsZero() || e.LyricsSource != "" || e.LyricsDecision != nil || e.LyricsScoringVersion != 0 {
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
	enrichMu.Unlock()
	if len(lyricsFilesOwnedBy("a|独家|b")) != 0 || len(lyricsFilesOwnedBy("a|有互证|b")) == 0 {
		t.Error("清掉的条目导出过的歌词文件应删掉,别的留着")
	}
	if !migrationDone(migrationKuwoUncorroboratedLyrics, migrationKuwoUncorroboratedLyricsVersion) {
		t.Error("跑完应记上水位")
	}
	// 接线:启动时紧跟 resetMachineGeneratedLyrics,在导出歌词文件之前(要删它导出过的文件)。
	main := readTestdata(t, "main.go")
	step, prev := strings.Index(main, `startupStep("resetUncorroboratedKuwoLyrics", resetUncorroboratedKuwoLyrics)`), strings.Index(main, `startupStep("resetMachineGeneratedLyrics"`)
	if step < 0 || prev < 0 || step < prev || step > strings.Index(main, `startupStep("exportLyricsFiles"`) {
		t.Error("main.go 应在 resetMachineGeneratedLyrics 之后、exportLyricsFiles 之前跑 resetUncorroboratedKuwoLyrics")
	}

	// 记了水位之后不再跑。
	enrichMu.Lock()
	enrichCache.set("a|新来的|b", entry("kuwo", dec("kuwo")))
	enrichMu.Unlock()
	resetUncorroboratedKuwoLyrics()
	enrichMu.Lock()
	defer enrichMu.Unlock()
	if enrichCache.at("a|新来的|b").LyricsSource != "kuwo" {
		t.Error("记了水位之后不该再清")
	}
}
