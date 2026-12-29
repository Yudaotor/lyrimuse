package main

import (
	"crypto/sha256"
	"encoding/hex"
	"os"
	"strings"
	"testing"
	"time"
)

func TestToTailoLine(t *testing.T) {
	for in, want := range map[string]string{
		"阮的心肝內底攏是你": "guán ê sim kuann lāi té lóng sī lí",
		"阮的心肝内底拢是你": "guán ê sim kuann lāi té lóng sī lí", // 简体先换成词表的写法
		"落雨":        "lo̍h hōo",                           // TailoOverrides 盖过词表的文读
		"毋敢":        "m̄ kánn",
		"轉去":        "tńg --khì", // 轻声音节带 --,还是一个音节一个 token
		"转去":        "tńg --khì",
		"我 love 你":  "guá love lí",
		"你好，世界":     "lí hó ， sè kài",
		"嗟嗟":        "嗟嗟", // 查不到的字原样留着
		"阮嗟":        "guán 嗟",
		"乎你毋通走":     "hōo lí m̄ thang tsáu", // 歌词惯用的借音字读本字的音(乎 → 予)
		"你不通迷":      "lí m̄ thang bê",
		"时代已经不同":    "sî tāi í king put tông", // 读书音的固定说法单列成词,不跟单字条读 m̄
		"我不能等你":     "guá put lîng tán lí",
		"讲什么":       "kóng siánn mi̍h", // 简转繁表不转的简体写法照原样列
		"陇是你":       "lóng sī lí",
		"又搁呒免":      "iū koh m̄ bián",           // 简体退到 OpenCC 换成擱、嘸,再查覆盖表
		"你放我一个人":    "lí pàng guá tsi̍t ê lâng", // 覆盖表的三字词盖过词表的「個人」
		"落":         "lo̍h",                     // 词表的单字是文读 lo̍k,覆盖表的口语读音优先
		"啓":         "khé",                      // 异体先换成词表的字
		"佣":         "iông",                     // 词表的简转繁没收,退到 OpenCC
		"Hello":     "Hello",
	} {
		if got := toTailoLine(in); got != want {
			t.Errorf("toTailoLine(%q) = %q, want %q", in, got, want)
		}
	}
}

// 汉字连续的一段按词表切,词数最少;词表里有的多字词整个用词的读音,不逐字拼。
func TestTailoHanReadingsPrefersFewestWords(t *testing.T) {
	d := &tailoDictSet{
		words: map[string]string{"少年": "siàu liân", "少年家": "siàu liân ke", "家": "ka", "年": "nî"},
		chars: map[rune]string{'少': "tsió", '人': "lâng"},
	}
	got := strings.Join(d.hanReadings([]rune("少年家人")), "|")
	if got != "siàu|liân|ke|lâng" {
		t.Fatalf("hanReadings = %q", got)
	}
	// 词数并列时取最后一个词最长的切法:「少|年家」,不是「少年|家」。
	d.words = map[string]string{"少年": "siàu liân", "年家": "nî ke"}
	d.chars = map[rune]string{'少': "tsió", '家': "ka"}
	if got := strings.Join(d.hanReadings([]rune("少年家")), "|"); got != "tsió|nî|ke" {
		t.Fatalf("并列时的切法 = %q", got)
	}
}

// 词表每条的音节数都等于字数:App 按空格把读音逐字对到汉字上,对不上整行退回。生成脚本收词时守着,这里守生成物和手工覆盖表。
func TestTailoDictionarySyllablesMatchHan(t *testing.T) {
	for _, path := range []string{"dictionary/TailoWords.txt", "dictionary/TailoOverrides.txt", "dictionary/TailoOverridesPrev.txt"} {
		n := 0
		eachTailoRow(path, func(k, v string) {
			n++
			if got := len(strings.Fields(tailoSyllables(v))); got != len([]rune(k)) {
				t.Errorf("%s: %s\t%s 有 %d 个音节", path, k, v, got)
			}
		})
		if n == 0 {
			t.Errorf("%s 是空的", path)
		}
	}
}

func TestTailoLRC(t *testing.T) {
	lrc := "[ti:思念]\n[00:01.00]男：阮的心肝\n[00:02.00]Hello\n[00:03.00]\n[00:04.00]女：落雨\n"
	if got, want := tailoLRC(lrc), "[00:01.00]guán ê sim kuann\n[00:04.00]lo̍h hōo"; got != want {
		t.Fatalf("tailoLRC = %q, want %q", got, want)
	}
	if tailoLRCMemo(lrc) != tailoLRC(lrc) || tailoLRCMemo(hokTestLyrics) != tailoLRC(hokTestLyrics) {
		t.Fatal("tailoLRCMemo 跟 tailoLRC 不一样")
	}
}

func TestMaybeGenerateTailoRoma(t *testing.T) {
	e := enrichEntry{Lyrics: bt(hokTestLyrics), SongLanguage: songLanguageHokkien}
	e.maybeGenerateRoma()
	if !e.LyricsRoma.EqualString(tailoLRC(hokTestLyrics)) || e.LyricsRoma.IsZero() {
		t.Fatalf("台语歌没有读音时标台罗: %q", e.LyricsRoma.String())
	}
	if !e.hokkienRomaReplaceable() {
		t.Error("标上的台罗要认得出是生成的")
	}
	for name, e := range enrichMapOf(map[string]enrichEntry{
		"普通话歌":  {Lyrics: bt(lrcOf(mandarinFill)), SongLanguage: songLanguageMandarin},
		"已有读音":  {Lyrics: bt(hokTestLyrics), SongLanguage: songLanguageHokkien, LyricsRoma: bt(hokTestQQRoma)},
		"用户手改过": {Lyrics: bt(hokTestLyrics), SongLanguage: songLanguageHokkien, ManualLyrics: true},
	}).all() {
		before := e.LyricsRoma
		e.maybeGenerateTailoRoma()
		if !e.LyricsRoma.Equal(before) {
			t.Errorf("%s 不该标: %q", name, e.LyricsRoma.String())
		}
	}
	src := enrichEntry{Lyrics: bt(hokTestLyrics), SongLanguage: songLanguageHokkien, LyricsRoma: bt(hokTestQQRoma)}
	if src.hokkienRomaReplaceable() {
		t.Error("歌词源的读音不算生成的")
	}
}

// 生成读音的各条路径:罗马音兜底、锁里补算、暂定歌词、手动采纳。
func TestTailoRomaIsWired(t *testing.T) {
	for file, needles := range map[string][]string{
		"romanize.go":          {"func (e *enrichEntry) maybeGenerateRoma() {\n\te.maybeGenerateLookupRoma()", "\te.maybeGenerateJyutpingRoma()\n\te.maybeGenerateTailoRoma()\n}"},
		"provisionallyrics.go": {"e.maybeGenerateLookupRoma()"},
		"enrichedit.go":        {"e.dropUnusableCantoneseRoma()\n\t\te.maybeGenerateLookupRoma()"},
		"hokkien.go":           {"if e.LyricsRoma.IsZero() {\n\t\t\te.maybeGenerateTailoRoma()"},
	} {
		src, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		for _, n := range needles {
			if !containsCode(string(src), n) {
				t.Errorf("%s 缺: %q", file, n)
			}
		}
	}
	src, err := os.ReadFile("tailo.go")
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(src), "\nfunc init() {") {
		t.Fatal("tailo.go 不该在 init() 里加载词典")
	}
}

func setTailoIdleRelease(t *testing.T, d time.Duration) {
	t.Helper()
	tailoDictsMu.Lock()
	old := tailoDictsIdleRelease
	tailoDictsIdleRelease = d
	tailoDictsMu.Unlock()
	t.Cleanup(func() {
		tailoDictsMu.Lock()
		tailoDictsIdleRelease = old
		tailoDictsMu.Unlock()
	})
}

// 词典空闲 tailoDictsIdleRelease 之后放掉,下次用到重新解析,结果照旧。
func TestTailoDictsReleaseWhenIdle(t *testing.T) {
	setTailoIdleRelease(t, 20*time.Millisecond)
	tailoDictsMu.Lock()
	if tailoDictsRelease != nil {
		tailoDictsRelease.Stop()
		tailoDictsRelease = nil
	}
	tailoDictsCur = nil
	loads := tailoDictsLoads
	tailoDictsMu.Unlock()

	if tailoDicts() == nil {
		t.Fatal("取不到词典")
	}
	released := func() bool {
		tailoDictsMu.Lock()
		defer tailoDictsMu.Unlock()
		return tailoDictsCur == nil
	}
	for deadline := time.Now().Add(2 * time.Second); !released(); {
		if time.Now().After(deadline) {
			t.Fatal("空闲之后词典没放掉")
		}
		time.Sleep(5 * time.Millisecond)
	}
	if got := toTailoLine("毋敢"); got != "m̄ kánn" {
		t.Fatalf("放掉之后重新解析的结果不对: %q", got)
	}
	tailoDictsMu.Lock()
	reloaded := tailoDictsLoads - loads
	tailoDictsMu.Unlock()
	if reloaded != 2 {
		t.Fatalf("该解析两次(第一次用、放掉后再用),实际 %d 次", reloaded)
	}
}

// 刚用过时到点检查:还没空闲满 tailoDictsIdleRelease,不放掉,排到满的那一刻再看。
func TestTailoDictsKeptWhileRecentlyUsed(t *testing.T) {
	setTailoIdleRelease(t, time.Hour)
	if tailoDicts() == nil {
		t.Fatal("取不到词典")
	}
	releaseIdleTailoDicts()
	tailoDictsMu.Lock()
	kept, rescheduled := tailoDictsCur != nil, tailoDictsRelease != nil
	if tailoDictsRelease != nil {
		tailoDictsRelease.Stop()
		tailoDictsRelease = nil
	}
	tailoDictsMu.Unlock()
	if !kept || !rescheduled {
		t.Fatalf("刚用过就放掉了或没再排检查: kept=%v rescheduled=%v", kept, rescheduled)
	}
}

// 定期补算对台语歌出台罗,不起 helper。
func TestMissingRomaGeneratesTailo(t *testing.T) {
	const lyrics = "[00:01.00]阮愛你"
	if !romaWorthGenerating(lyrics, songLanguageHokkien) {
		t.Fatal("台语歌该补读音")
	}
	got, err := missingRomaGenerator(lyrics, songLanguageHokkien, "")
	if err != nil || got != tailoLRC(lyrics) || got == "" {
		t.Fatalf("missingRomaGenerator = %q, %v", got, err)
	}
}

// tailoPrevLRC 用 TailoOverridesPrev.txt 代替 TailoOverrides.txt,词表、分词照旧;两份覆盖表不同的字读出来不同。
func TestTailoPrevLRCUsesPreviousOverrides(t *testing.T) {
	prev := tailoPrevLRC()
	lrc := "[00:01.00]你放我一个人\n[00:04.00]阮的心肝"
	if got, want := prev(lrc), "[00:01.00]lí hòng guá tsi̍t kò jîn\n[00:04.00]guán ê sim kuann"; got != want {
		t.Fatalf("tailoPrevLRC = %q, want %q", got, want)
	}
	if got := tailoLRC(lrc); got != "[00:01.00]lí pàng guá tsi̍t ê lâng\n[00:04.00]guán ê sim kuann" {
		t.Fatalf("tailoLRC = %q", got)
	}
}

// 存量台罗靠跟现算结果逐字相等认,改了 TailoOverrides.txt 的条目就要升 hokkien_song_language 水位,迁移才会把上一份
// 词典标的换掉。条目(不含注释)的指纹按水位号钉在这里:改条目前先把旧条目拷进 TailoOverridesPrev.txt,升水位,再补一行指纹。
func TestTailoOverridesChangeBumpsHokkienMigration(t *testing.T) {
	want := map[int]string{5: "99e479aafb868a83"}
	raw, err := tailoDictFS.ReadFile("dictionary/TailoOverrides.txt")
	if err != nil {
		t.Fatal(err)
	}
	var rows []string
	for _, l := range strings.Split(string(raw), "\n") {
		if l != "" && !strings.HasPrefix(l, "#") {
			rows = append(rows, l)
		}
	}
	sum := sha256.Sum256([]byte(strings.Join(rows, "\n")))
	if got := hex.EncodeToString(sum[:])[:16]; want[migrationHokkienSongLanguageVersion] != got {
		t.Fatalf("TailoOverrides.txt 条目指纹 %s,水位 %d 钉的是 %q", got, migrationHokkienSongLanguageVersion, want[migrationHokkienSongLanguageVersion])
	}
}
