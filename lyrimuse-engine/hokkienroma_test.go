package main

import (
	"context"
	"fmt"
	"os"
	"slices"
	"strings"
	"testing"
)

var hokTestLines = []string{
	"阮的心肝内底拢是你", "你袂记得阮的名字", "阮毋是你的人啊", "按怎讲嘛无路用", "恁讲阮是憨人",
	"阮伫遮等你转来", "冷风吹过阮的面", "目屎流袂停", "阮的心肝内底拢是你", "你袂记得阮的名字",
}

// QQ 音乐那种台语读音:ch 写成 q 之类的民间拼法,不少音节碰巧也是普通话音节。
var hokTestQQLines = []string{
	"gun e sim guann lai de long si li", "li be gi dik gun e mia ji", "gun m si li e lang a", "an zuann gong ma bo lo iong",
	"lin gong gun si gong lang", "gun di zia dan li dng lai", "ling hong cue gue gun e bin", "bak sai lau be ding",
	"gun e sim guann lai de long si li", "li be gi dik gun e mia ji",
}

// Apple Music 那种照普通话念的拼音。
var hokTestPinyinLines = []string{
	"ruǎn de xīn gān nèi dǐ lǒng shì nǐ", "nǐ mèi jì dé ruǎn de míng zì", "ruǎn wú shì nǐ de rén a", "àn zěn jiǎng ma wú lù yòng",
	"nín jiǎng ruǎn shì hān rén", "ruǎn zhù zhè děng nǐ zhuǎn lái", "lěng fēng chuī guò ruǎn de miàn", "mù shǐ liú mèi tíng",
	"ruǎn de xīn gān nèi dǐ lǒng shì nǐ", "nǐ mèi jì dé ruǎn de míng zì",
}

// 台罗(带组合符号的 a̍ 这类)。
var hokTestTailoLines = []string{
	"Guán ê sim-kuann lāi-té lóng sī lí", "Lí bē kì-tit guán ê miâ-jī", "Guán m̄ sī lí ê lâng--ah", "Án-tsuánn kóng mā bô lō-īng",
	"Lín kóng guán sī gōng-lâng", "Guán tī tsia tán lí tńg--lâi", "Líng-hong tshue kuè guán ê bīn", "Ba̍k-sái lâu bē thîng",
	"Guán ê sim-kuann lāi-té lóng sī lí", "Lí bē kì-tit guán ê miâ-jī",
}

// hokTestLRC:第 i 行在 start+5i 秒;frac3 为真时小数写三位(QQ 读音的写法)。head 是垫在最前面的行(原样)。
func hokTestLRC(lines []string, startSec int, frac3 bool, head ...string) string {
	var b strings.Builder
	for _, h := range head {
		b.WriteString(h + "\n")
	}
	for i, l := range lines {
		s := startSec + 5*i
		if frac3 {
			fmt.Fprintf(&b, "[%02d:%02d.000]%s\n", s/60, s%60, l)
		} else {
			fmt.Fprintf(&b, "[%02d:%02d.00]%s\n", s/60, s%60, l)
		}
	}
	return b.String()
}

var (
	hokTestLyrics = hokTestLRC(hokTestLines, 10, false, "[00:00.00]思念 - 某歌手", "[00:05.00]词：阿信")
	hokTestQQRoma = hokTestLRC(hokTestQQLines, 10, true, "[offset:0]", "[00:00.000]以下音译标注由AI工具生产", "[00:05.000]si ：a sin")
	hokTestPinyin = hokTestLRC(hokTestPinyinLines, 10, false)
	hokTestTailo  = hokTestLRC(hokTestTailoLines, 10, false)
)

func TestRomaLooksMandarinForHokkien(t *testing.T) {
	for _, c := range []struct {
		name, roma string
		want       bool
	}{
		{"普通话拼音", hokTestPinyin, true},
		{"QQ 的台语读音", hokTestQQRoma, false},
		{"台罗", hokTestTailo, false},
		{"音节太少不判", hokTestLRC(hokTestPinyinLines[3:4], 10, false), false},
		// 大半不是普通话音节,但带 zh / sh / x / r 声母的占到 0.04:照样是普通话拼音。
		{"带 zh 声母", hokTestLRC(slices.Repeat([]string{"zhong gin bueh koh tioh kam gin bueh koh tioh"}, 10), 10, false), true},
		// q 开头不算普通话声母(QQ 把 ch 写成 q)。
		{"q 开头的台语读音", hokTestLRC(slices.Repeat([]string{"qit gin bueh koh tioh qit gin bueh koh tioh"}, 10), 10, false), false},
	} {
		if got := romaLooksMandarinForHokkien(hokTestLyrics, c.roma); got != c.want {
			t.Errorf("%s: got %v want %v", c.name, got, c.want)
		}
	}
	// 声母没有 zh/sh/x/r、但几乎每个音节都在普通话音节表里的,照样是普通话拼音。
	plain := hokTestLRC(slices.Repeat([]string{"wo ai ni ma ma ba ba ge ge"}, 10), 10, false)
	if !romaLooksMandarinForHokkien(hokTestLyrics, plain) {
		t.Error("全是普通话音节的该判成普通话拼音")
	}
}

func TestHokkienSourceRoma(t *testing.T) {
	got := hokkienSourceRoma(hokTestLyrics, hokTestQQRoma)
	if strings.Contains(got, "以下音译标注") {
		t.Errorf("说明行没去掉: %q", got)
	}
	if !strings.Contains(got, "[00:10.000]gun e sim guann") || !strings.Contains(got, "[00:05.000]si ：a sin") || !strings.Contains(got, "[offset:0]") {
		t.Errorf("读音行、署名行、元信息行都该留着: %q", got)
	}
	if hokkienSourceRoma(hokTestLyrics, hokTestPinyin) != "" {
		t.Error("普通话拼音该清掉")
	}
	if hokkienSourceRoma(hokTestLyrics, "[offset:0]\n[00:00.000]以下音译标注由AI工具生产") != "" {
		t.Error("只剩说明行时该清掉")
	}
	if got := hokkienSourceRoma(hokTestLyrics, hokTestTailo); got != hokTestTailo {
		t.Errorf("台罗原样留着: %q", got)
	}
	// 读音行里的汉字在同一时刻的正文里都有(读音里夹着原文):留着。
	withHan := "[00:10.00]阮 gun\n" + hokTestTailo
	if got := dropRomaNoteLines(hokTestLyrics, withHan); got != withHan {
		t.Errorf("跟正文对得上的汉字行该留着: %q", got)
	}
}

func TestBorrowHokkienRoma(t *testing.T) {
	// 同一份词、时间整体晚 150ms 的一家:按行对齐搬到自己的时间上。
	shifted := strings.ReplaceAll(strings.ReplaceAll(hokTestLyrics, ".00]", ".15]"), "[00:00.15]", "[00:00.00]")
	shiftedRoma := strings.ReplaceAll(hokTestQQRoma, ".000]", ".150]")
	scored := []scoredLyricCandidateResult{
		{Source: "applemusic", Score: 1300, Lyrics: hokTestLyrics, LyricsRoma: hokTestPinyin},
		{Source: "kugou", Score: -1, Lyrics: hokTestLyrics, LyricsRoma: hokTestTailo},
		{Source: "qq", Score: 1000, Lyrics: shifted, LyricsRoma: shiftedRoma},
		{Source: "netease", Score: 900, Lyrics: hokTestLyrics, LyricsRoma: hokTestTailo},
	}
	got := borrowHokkienRoma(hokTestLyrics, scored)
	if !strings.Contains(got, "[00:10.00]gun e sim guann") || strings.Contains(got, ".150]") {
		t.Fatalf("该跳过普通话拼音和判废的,借第一份台语读音、搬到自己的时间上: %q", got)
	}
	if got := borrowHokkienRoma(hokTestLyrics, scored[3:]); got != hokTestTailo {
		t.Errorf("正文一字不差时整份用: %q", got)
	}
	if got := borrowHokkienRoma(hokTestLyrics, scored[:2]); got != "" {
		t.Errorf("没有留得住的读音时借不到: %q", got)
	}
}

func TestGainHokkienRoma(t *testing.T) {
	scored := []scoredLyricCandidateResult{{Source: "netease", Score: 900, Lyrics: hokTestLyrics, LyricsRoma: hokTestTailo}}
	e := enrichEntry{Lyrics: bt(hokTestLyrics), SongLanguage: songLanguageHokkien}
	e.gainHokkienRoma(scored)
	if !e.LyricsRoma.EqualString(hokTestTailo) {
		t.Fatalf("台语歌没有读音时该借上: %q", e.LyricsRoma.String())
	}
	e = enrichEntry{Lyrics: bt(hokTestLyrics), SongLanguage: songLanguageHokkien}
	e.maybeGenerateTailoRoma()
	e.gainHokkienRoma(scored)
	if !e.LyricsRoma.EqualString(hokTestTailo) {
		t.Fatalf("引擎标的台罗该换成歌词源的读音: %q", e.LyricsRoma.String())
	}
	for name, e := range enrichMapOf(map[string]enrichEntry{
		"普通话歌":  {Lyrics: bt(hokTestLyrics), SongLanguage: songLanguageMandarin},
		"已有读音":  {Lyrics: bt(hokTestLyrics), SongLanguage: songLanguageHokkien, LyricsRoma: bt(hokTestQQRoma)},
		"用户手改过": {Lyrics: bt(hokTestLyrics), SongLanguage: songLanguageHokkien, ManualLyrics: true},
	}).all() {
		before := e.LyricsRoma
		e.gainHokkienRoma(scored)
		if !e.LyricsRoma.Equal(before) {
			t.Errorf("%s 不该动: %q", name, e.LyricsRoma.String())
		}
	}
}

func TestWithCandidateSongLanguage(t *testing.T) {
	cmn := lrcOf(mandarinFill)
	in := []scoredLyricCandidateResult{
		{Source: "qq", Score: 1000, Lyrics: hokTestLyrics, LyricsRoma: hokTestQQRoma},
		{Source: "applemusic", Score: 900, Lyrics: hokTestLyrics, LyricsRoma: hokTestPinyin},
		{Source: "netease", Score: 800, Lyrics: cmn, LyricsRoma: "[00:01.00]wo zai", Language: songLanguageMandarin},
	}
	out := withCandidateSongLanguage(in)
	if out[0].SongLanguage != songLanguageHokkien || strings.Contains(out[0].LyricsRoma, "以下音译标注") || out[0].LyricsRoma == "" {
		t.Errorf("台语候选:标语种、去说明行: %+v", out[0])
	}
	if out[1].SongLanguage != songLanguageHokkien || out[1].LyricsRoma != "" {
		t.Errorf("台语候选的普通话拼音该清掉: %+v", out[1])
	}
	if out[0].LyricsRomaGenerated != "" || out[1].LyricsRomaGenerated != tailoLRC(hokTestLyrics) || out[2].LyricsRomaGenerated != "" {
		t.Errorf("只有留不下读音的台语候选带引擎标的台罗: %q / %q / %q",
			out[0].LyricsRomaGenerated, out[1].LyricsRomaGenerated, out[2].LyricsRomaGenerated)
	}
	if out[2].SongLanguage != songLanguageMandarin || out[2].LyricsRoma != in[2].LyricsRoma {
		t.Errorf("普通话候选只标语种: %+v", out[2])
	}
	if in[0].SongLanguage != "" || in[1].LyricsRoma != hokTestPinyin {
		t.Error("不该改传进来的切片")
	}
}

func TestUsableTranslationForEntry(t *testing.T) {
	tr := hokTestLRC(slices.Repeat([]string{"我的心里都是你"}, len(hokTestLines)), 10, false)
	if !usableTranslationForEntry(hokTestLyrics, tr, "zh", "zh-Hans") {
		t.Error("台语原文的普通话译文该收")
	}
	cmn := hokTestLRC(slices.Repeat([]string{mandarinFill}, len(hokTestLines)), 10, false)
	if usableTranslationForEntry(cmn, tr, "zh", "zh") {
		t.Error("普通话原文的中文译文照旧不收")
	}
	if usableTranslationForEntry(hokTestLyrics, tr, "zh", "en") {
		t.Error("语言对不上的不收")
	}
	if usableTranslationForEntry(hokTestLyrics, hokTestLRC(slices.Repeat([]string{"我的心里都是你"}, 3), 10, false), "zh", "zh") {
		t.Error("行数不够的不收")
	}
}

const hokBackfillKey = "某歌手|思念|"

func withHokkienBackfillFake(t *testing.T, search func(ctx context.Context) []scoredLyricCandidateResult) {
	t.Helper()
	setFeatureForTest(t, func(f *featureFlags) {
		f.LyricsSources = map[string]bool{"qq": true, "netease": true, "kugou": true, "lrclib": true, "applemusic": false}
	})
	saved := hokkienRomaBackfillSearch
	t.Cleanup(func() { hokkienRomaBackfillSearch = saved })
	hokkienRomaBackfillSearch = func(ctx context.Context, _, _, _ string, _ float64) []scoredLyricCandidateResult {
		if search == nil {
			t.Error("不该补问")
			return nil
		}
		return search(ctx)
	}
}

func TestNeedsHokkienRomaBackfill(t *testing.T) {
	setFeatureForTest(t, func(f *featureFlags) { f.LyricsSources = map[string]bool{"qq": true} })
	base := enrichEntry{Lyrics: bt(hokTestLyrics), SongLanguage: songLanguageHokkien}
	if !needsHokkienRomaBackfill(base) {
		t.Error("没有读音的台语歌该补问")
	}
	generated := base
	generated.maybeGenerateTailoRoma()
	if generated.LyricsRoma.IsZero() || !needsHokkienRomaBackfill(generated) {
		t.Error("只有引擎标的台罗的台语歌也该补问")
	}
	for name, e := range enrichMapOf(map[string]enrichEntry{
		"有读音":   {Lyrics: base.Lyrics, SongLanguage: songLanguageHokkien, LyricsRoma: bt(hokTestTailo)},
		"普通话歌":  {Lyrics: base.Lyrics, SongLanguage: songLanguageMandarin},
		"纯音乐":   {Lyrics: base.Lyrics, SongLanguage: songLanguageHokkien, Instrumental: true},
		"用户手改过": {Lyrics: base.Lyrics, SongLanguage: songLanguageHokkien, ManualLyrics: true},
	}).all() {
		if needsHokkienRomaBackfill(e) {
			t.Errorf("%s 不该补问", name)
		}
	}
	noRoma := ""
	for _, s := range networkLyricSourceNames() {
		if d := lyricProviders().descriptor(s); d != nil && d.Assembly != nil && !d.Assembly.Reads.has(fieldRomanization) {
			noRoma = s
			break
		}
	}
	setFeatureForTest(t, func(f *featureFlags) { f.LyricsSources = map[string]bool{noRoma: true} })
	if needsHokkienRomaBackfill(base) {
		t.Error("带读音的源全关着时不补问")
	}
}

// 只问开着的、带读音的源;借到就存、清掉 inflight;同一份正文一个进程里只问一次。
func TestBackfillHokkienRoma(t *testing.T) {
	var asked []string
	withHokkienBackfillFake(t, func(ctx context.Context) []scoredLyricCandidateResult {
		for s := range lyricSourceOnlyFrom(ctx) {
			asked = append(asked, s)
		}
		return []scoredLyricCandidateResult{{Source: "qq", Score: 1000, Lyrics: hokTestLyrics, LyricsRoma: hokTestQQRoma}}
	})
	e := enrichEntry{Lyrics: bt(hokTestLyrics), SongLanguage: songLanguageHokkien, LyricsSource: "kugou"}
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{hokBackfillKey: e}))
	t.Cleanup(func() { delete(hokkienRomaBackfillTried, hokBackfillKey) })
	if !hokkienRomaBackfillOnce(hokBackfillKey, e) || hokkienRomaBackfillOnce(hokBackfillKey, e) {
		t.Fatal("同一份正文只问一次")
	}
	enrichInflight[hokBackfillKey] = true
	backfillHokkienRoma(context.Background(), hokBackfillKey, "某歌手", "思念", "", 200)
	if !slices.Contains(asked, "qq") || !slices.Contains(asked, "netease") || slices.Contains(asked, "applemusic") {
		t.Errorf("该问开着的、带读音的源: %v", asked)
	}
	for _, s := range asked {
		if d := lyricProviders().descriptor(s); d == nil || !d.Assembly.Reads.has(fieldRomanization) || !lyricSourceEnabled(s) {
			t.Errorf("问了不带读音或关着的源 %s", s)
		}
	}
	got := enrichCache.at(hokBackfillKey)
	if want := hokkienSourceRoma(hokTestLyrics, hokTestQQRoma); !got.LyricsRoma.EqualString(want) {
		t.Errorf("该存上借来的台语读音: %q", got.LyricsRoma.String())
	}
	if enrichInflight[hokBackfillKey] {
		t.Error("补完要清掉 inflight")
	}
}

// 条目里只有引擎标的台罗:借到歌词源的读音就换掉它;补问期间读音被别处换过就不写。
func TestBackfillHokkienRomaReplacesGenerated(t *testing.T) {
	e := enrichEntry{Lyrics: bt(hokTestLyrics), SongLanguage: songLanguageHokkien}
	e.maybeGenerateTailoRoma()
	withHokkienBackfillFake(t, func(context.Context) []scoredLyricCandidateResult {
		return []scoredLyricCandidateResult{{Source: "qq", Score: 1000, Lyrics: hokTestLyrics, LyricsRoma: hokTestQQRoma}}
	})
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{hokBackfillKey: e}))
	backfillHokkienRoma(context.Background(), hokBackfillKey, "某歌手", "思念", "", 200)
	if got := enrichCache.at(hokBackfillKey); !got.LyricsRoma.EqualString(hokkienSourceRoma(hokTestLyrics, hokTestQQRoma)) {
		t.Errorf("引擎标的台罗该换成借来的读音: %q", got.LyricsRoma.String())
	}

	withHokkienBackfillFake(t, func(context.Context) []scoredLyricCandidateResult {
		enrichMu.Lock()
		cur := enrichCache.at(hokBackfillKey)
		cur.LyricsRoma = bt(hokTestTailo)
		enrichCache.set(hokBackfillKey, cur)
		enrichMu.Unlock()
		return []scoredLyricCandidateResult{{Source: "qq", Score: 1000, Lyrics: hokTestLyrics, LyricsRoma: hokTestQQRoma}}
	})
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{hokBackfillKey: e}))
	backfillHokkienRoma(context.Background(), hokBackfillKey, "某歌手", "思念", "", 200)
	if got := enrichCache.at(hokBackfillKey); !got.LyricsRoma.EqualString(hokTestTailo) {
		t.Errorf("补问期间读音换过了不该写: %q", got.LyricsRoma.String())
	}
}

// 补问这段时间里正文被换了:借来的不写。
func TestBackfillHokkienRomaLyricsChangedMeanwhile(t *testing.T) {
	e := enrichEntry{Lyrics: bt(hokTestLyrics), SongLanguage: songLanguageHokkien}
	withHokkienBackfillFake(t, func(context.Context) []scoredLyricCandidateResult {
		enrichMu.Lock()
		cur := enrichCache.at(hokBackfillKey)
		cur.Lyrics = bt(hokTestTailo)
		enrichCache.set(hokBackfillKey, cur)
		enrichMu.Unlock()
		return []scoredLyricCandidateResult{{Source: "qq", Score: 1000, Lyrics: hokTestLyrics, LyricsRoma: hokTestQQRoma}}
	})
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{hokBackfillKey: e}))
	backfillHokkienRoma(context.Background(), hokBackfillKey, "某歌手", "思念", "", 200)
	if got := enrichCache.at(hokBackfillKey); !got.LyricsRoma.IsZero() {
		t.Errorf("正文换过了不该写: %q", got.LyricsRoma.String())
	}
}

// 播放到时的补问挂在 enrich.go 的补问链上;借 / 补译文走 usableTranslationForEntry。
func TestHokkienRomaBackfillIsWired(t *testing.T) {
	for file, needle := range map[string]string{
		"enrich.go":            "} else if needsHokkienRomaBackfill(e) && !enrichInflight[key] && hokkienRomaBackfillOnce(key, e) {",
		"borrowtranslation.go": "if !usableTranslationForEntry(r.Lyrics, tr, d.LyricsTrLang, target) {",
		"krclanguageline.go":   "if usableTranslationForEntry(lyrics, tr, \"zh\", target) {",
	} {
		data, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		if !containsCode(string(data), needle) {
			t.Errorf("%s 缺 %q", file, needle)
		}
	}
}
