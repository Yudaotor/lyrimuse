package main

import (
	"os"
	"strings"
	"testing"
)

// 网易云 Prince《Musicology》(id 1822481)原文:整行与逐字的词间都是两个空格,`got 2call`、`Listen 2the` 源里就只隔一个。
const wideGapLRC = "[00:00.00] 作词 : Prince\n[00:01.00] 作曲 : Prince\n" +
	"[00:10.43]Heard  about  the  party  now\n" +
	"[00:12.07]Just  east  o'Harlem\n" +
	"[00:15.31]Doug  E's  gonna  b  there\n" +
	"[00:16.95]But  u  got 2call  him\n" +
	"[00:20.18]Even  the  soldiers\n" +
	"[00:25.06]Listen 2the  groove  u'all"

const wideGapLRCWant = "[00:00.00] 作词 : Prince\n[00:01.00] 作曲 : Prince\n" +
	"[00:10.43]Heard about the party now\n" +
	"[00:12.07]Just east o'Harlem\n" +
	"[00:15.31]Doug E's gonna b there\n" +
	"[00:16.95]But u got 2call him\n" +
	"[00:20.18]Even the soldiers\n" +
	"[00:25.06]Listen 2the groove u'all"

const wideGapYRC = `{"t":0,"c":[{"tx":"作词: "},{"tx":"Prince"}]}` + "\n" +
	"[10520,1380](10520,360,0)Heard  (10880,270,0)about  (11150,60,0)the  (11210,390,0)party  (11600,300,0)now\n" +
	"[12140,1530](12140,390,0)Just  (12530,360,0)east  (12890,780,0)o'Harlem\n" +
	"[13670,3150](13670,630,0)Doug  (14300,630,0)E's  (14930,630,0)gonna  (15560,630,0)b  (16190,630,0)there\n" +
	"[17000,2610](17000,240,0)But  (17240,210,0)u  (17450,1560,0)got (19010,450,0)2call  (19460,150,0)him\n" +
	"[25100,2550](25100,480,0)Listen (25580,270,0)2the  (25850,390,0)groove  (26240,1410,0)u'all"

const wideGapYRCWant = `{"t":0,"c":[{"tx":"作词: "},{"tx":"Prince"}]}` + "\n" +
	"[10520,1380](10520,360,0)Heard (10880,270,0)about (11150,60,0)the (11210,390,0)party (11600,300,0)now\n" +
	"[12140,1530](12140,390,0)Just (12530,360,0)east (12890,780,0)o'Harlem\n" +
	"[13670,3150](13670,630,0)Doug (14300,630,0)E's (14930,630,0)gonna (15560,630,0)b (16190,630,0)there\n" +
	"[17000,2610](17000,240,0)But (17240,210,0)u (17450,1560,0)got (19010,450,0)2call (19460,150,0)him\n" +
	"[25100,2550](25100,480,0)Listen (25580,270,0)2the (25850,390,0)groove (26240,1410,0)u'all"

func TestCollapseWideWordGapsLRC(t *testing.T) {
	got, changed := collapseWideWordGapsLRC(wideGapLRC)
	if !changed || got != wideGapLRCWant {
		t.Fatalf("没压成单空格 (changed=%v):\n%s", changed, got)
	}
	if again, changed := collapseWideWordGapsLRC(got); changed || again != got {
		t.Errorf("不幂等: %q", again)
	}
	mixed := strings.Replace(wideGapLRC, "Even  the  soldiers", "Even  the  soldiers  不累  也会  累", 1)
	got, _ = collapseWideWordGapsLRC(mixed)
	if !strings.Contains(got, "Even the soldiers  不累  也会  累") {
		t.Errorf("挨着中文的空格不该动: %q", got)
	}
	for name, in := range map[string]string{
		// 中文平台拿两个空格代替逗号断句,夹在单空格中间
		"断句用的双空格": "[00:47.26]Liar  liar  you're such a great big liar\n[01:03.01]Fire  fire  you set my soul on fire\n" +
			"[01:16.83]Right between the ribs  it's sinking in\n[01:20.00]Rock The Boat  Rock The Boat\n" +
			"[01:22.00]Work The Middle  Work The Middle\n[01:24.00]Change positions  new positions",
		"中文整份双空格": "[00:25.72]烟火  跟我\n[00:27.60]都是越  黑暗越灿烂\n[00:30.85]太阳  下山\n[00:32.52]就是我  的精华时段\n" +
			"[00:35.00]烟火  跟我\n[00:37.00]都是越  黑暗越灿烂\n[00:39.00]太阳  下山\n[00:41.00]就是我  的精华时段\n[00:43.00]太阳  下山",
		"太短":     "[00:01.00]Hello  world\n[00:02.00]Good  bye  now",
		"单空格":    "[00:01.00]Heard about the party now\n[00:02.00]Just east o'Harlem",
		"纯文本单空格": "Heard about the party now",
	} {
		if got, changed := collapseWideWordGapsLRC(in); changed || got != in {
			t.Errorf("%s: 不该动: %q", name, got)
		}
	}
	cyr := "[00:01.00]Мы  будем  жить\n[00:02.00]И  будем  петь\n[00:03.00]Под  этим  небом\n[00:04.00]До  самой  смерти"
	if got, changed := collapseWideWordGapsLRC(cyr); !changed || strings.Contains(got, "  ") {
		t.Errorf("西里尔字母同样按空格分词: %q", got)
	}
}

func TestCollapseWideWordGapsYRC(t *testing.T) {
	got, changed := collapseWideWordGapsYRC(wideGapYRC)
	if !changed || got != wideGapYRCWant {
		t.Fatalf("逐字没压对 (changed=%v):\n%s", changed, got)
	}
	if again, changed := collapseWideWordGapsYRC(got); changed || again != got {
		t.Errorf("不幂等: %q", again)
	}
	// 连着的空格跨两个词条:后一个词条只剩那一个空格,不删空它。
	span := wideGapYRC + "\n[30000,600](30000,200,0)No (30200,200,0) (30400,200,0)intoxication"
	got, _ = collapseWideWordGapsYRC(span)
	if !strings.HasSuffix(got, "(30000,200,0)No (30200,200,0) (30400,200,0)intoxication") {
		t.Errorf("把词条删空了: %q", got[strings.LastIndex(got, "\n")+1:])
	}
	phrase := "[47263,4679](47263,760,0)Liar  (48023,1360,0)liar  (49383,250,0)you're (49633,229,0)such (49862,240,0)a (50102,560,0)great (50662,470,0)big (51132,810,0)liar"
	if got, changed := collapseWideWordGapsYRC(phrase); changed || got != phrase {
		t.Errorf("断句用的双空格不该动: %q", got)
	}
}

// 两条流水线的结果里都是压过的文字。这一步不看来源,拿酷狗的装配走一遍。
func TestWideWordGapsCollapsedInBothPipelines(t *testing.T) {
	withAccentCacheWords(t)
	check := func(t *testing.T, scored []scoredLyricCandidateResult) {
		t.Helper()
		for _, r := range scored {
			if r.Source != "kugou" {
				continue
			}
			for _, want := range []string{"Heard about the party now", "But u got 2call him"} {
				if !strings.Contains(r.Lyrics, want) {
					t.Errorf("整行没压: %q", r.Lyrics)
				}
			}
			if !strings.Contains(r.LyricsYRC, "(10520,360,0)Heard (10880,270,0)about (") || strings.Contains(r.LyricsYRC, "  (") {
				t.Errorf("逐字没压: %q", r.LyricsYRC)
			}
			return
		}
		t.Fatalf("结果里没有酷狗: %+v", scored)
	}
	t.Run("rankLyricSourceResults", func(t *testing.T) {
		raw := map[string]lyricSourceResult{"kugou": {source: "kugou", lyr: wideGapLRC, yrc: wideGapYRC}}
		check(t, rankLyricSourceResults("Prince", "Musicology", "Musicology", 264, raw))
	})
	t.Run("mergeLyricCandidateRounds", func(t *testing.T) {
		base := []scoredLyricCandidateResult{{Source: "kugou", Lyrics: wideGapLRC, LyricsYRC: wideGapYRC, HasWordTiming: true, Score: 900}}
		extra := []scoredLyricCandidateResult{{Source: "lrclib", Lyrics: "Heard about the party now", PlainTextOnly: true, Score: -1}}
		check(t, mergeLyricCandidateRounds("Prince", "Musicology", "Musicology", 264, base, extra))
	})
}

func TestMigrateWideWordGaps(t *testing.T) {
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"a|wide|":   {Lyrics: bt(wideGapLRC), LyricsYRC: bt(wideGapYRC)},
		"b|manual|": {Lyrics: bt(wideGapLRC), LyricsYRC: bt(wideGapYRC), ManualLyrics: true},
		"c|picked|": {Lyrics: bt(wideGapLRC), ManualPickSHA: manualPickFingerprint(wideGapLRC), LyricsConfirmedSHA: manualPickFingerprint(wideGapLRC)},
		"d|clean|":  {Lyrics: bt(wideGapLRCWant)},
	}))
	enrichMu.Lock()
	savedPath, savedDirty := enrichPath, enrichDirty
	enrichPath = "" // 不落盘
	enrichMu.Unlock()
	t.Cleanup(func() {
		enrichMu.Lock()
		enrichPath, enrichDirty = savedPath, savedDirty
		enrichMu.Unlock()
	})
	migrateWideWordGaps()
	if e := enrichCache.at("a|wide|"); !e.Lyrics.EqualString(wideGapLRCWant) || !e.LyricsYRC.EqualString(wideGapYRCWant) {
		t.Errorf("存量没压: %q / %q", e.Lyrics, e.LyricsYRC)
	}
	if e := enrichCache.at("b|manual|"); !e.Lyrics.EqualString(wideGapLRC) || !e.LyricsYRC.EqualString(wideGapYRC) {
		t.Errorf("手改过的不碰: %+v", e)
	}
	if e := enrichCache.at("c|picked|"); !e.Lyrics.EqualString(wideGapLRCWant) || e.ManualPickSHA != manualPickFingerprint(wideGapLRCWant) || e.LyricsConfirmedSHA != e.ManualPickSHA {
		t.Errorf("手动选定、认可的指纹没跟着换: %+v", e)
	}
	if e := enrichCache.at("d|clean|"); !e.Lyrics.EqualString(wideGapLRCWant) {
		t.Errorf("干净的不动: %+v", e)
	}
}

func TestWideWordGapsAreWired(t *testing.T) {
	mainSrc, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatal(err)
	}
	src := string(mainSrc)
	at := func(s string) int { return strings.Index(src, s) }
	imp := at(`startupStep("importLyricsFromFiles"`)
	ws := at(`startupStep("migrateYRCWhitespaceTokens", migrateYRCWhitespaceTokens)`)
	mig := at(`startupStep("migrateWideWordGaps", migrateWideWordGaps)`)
	acc := at(`startupStep("migrateAccentSplits", migrateAccentSplits)`)
	exp := at(`startupStep("exportLyricsFiles", exportLyricsFiles)`)
	if imp < 0 || ws < 0 || mig < 0 || acc < 0 || exp < 0 || !(imp < ws && ws < mig && mig < acc && acc < exp) {
		t.Fatalf("迁移位置不对: import=%d whitespace=%d wide=%d accent=%d export=%d", imp, ws, mig, acc, exp)
	}
}
