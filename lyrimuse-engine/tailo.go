package main

import (
	"bufio"
	"bytes"
	"embed"
	"strings"
	"sync"
	"time"
	"unicode"
)

// 台语歌没有歌词源自带的读音时,引擎按词典标一份台罗(教育部台湾闽南语罗马字拼音方案,本调、不标变调)。
// 词典由 scripts/gen-tailo-dict.py 从 taibun(MIT)随包的数据生成,数据整理自 ChhoeTaigi 字词资料库
// (CC BY-SA 4.0 / CC0),署名见 THIRD_PARTY_LICENSES。分词照 taibun:先换异体字、按最长 4 字窗口简转繁,
// 再在 4 字窗口内取词数最少的切法。TailoOverrides.txt 是手工维护的口语读音,盖过词表同一条。输出一字一音节、空格分开(App 逐字标读音按空格数音节),轻声音节带 `--` 前缀。
// 存量里标的台罗靠跟 tailoLRC 现算的结果相等来认(hokkienRomaReplaceable):换词典、改分词或改覆盖表都要带一道迁移
// 把存量重算,否则旧的那份会被当成歌词源给的读音、不再让位。改覆盖表时迁移按 TailoOverridesPrev.txt 认上一份词典
// 标的存量(tailoPrevLRC、migrateHokkienSongLanguage)。见 10 章决策 83。
//
//go:embed dictionary/TailoWords.txt dictionary/TailoOverrides.txt dictionary/TailoOverridesPrev.txt dictionary/TailoChars.txt dictionary/TailoS2T.txt dictionary/TailoVariants.txt
var tailoDictFS embed.FS

// tailoMaxWordRunes:词表与简转繁表最长的词条字数(gen-tailo-dict.py 只收到 4 字,更长的词条不收)。
const tailoMaxWordRunes = 4

type tailoDictSet struct {
	words    map[string]string // 词(含单字)→ 读音,音节已按空格分开
	chars    map[rune]string   // words 没收的单字
	s2t      map[string]string // 简体 1~4 字 → 词表的繁体写法,等长
	variants map[rune]rune
}

// 同 jyutpingDicts:第一次用到才解析,闲置 tailoDictsIdleRelease 放掉。只有台语歌用得到。
var (
	tailoDictsMu      sync.Mutex
	tailoDictsCur     *tailoDictSet
	tailoDictsUsedAt  time.Time
	tailoDictsRelease *time.Timer
	tailoDictsLoads   int
)

var tailoDictsIdleRelease = 30 * time.Minute

func tailoDicts() *tailoDictSet {
	tailoDictsMu.Lock()
	defer tailoDictsMu.Unlock()
	if tailoDictsCur == nil {
		tailoDictsCur = loadTailoDicts()
		tailoDictsLoads++
	}
	tailoDictsUsedAt = time.Now()
	if tailoDictsRelease == nil {
		tailoDictsRelease = time.AfterFunc(tailoDictsIdleRelease, releaseIdleTailoDicts)
	}
	return tailoDictsCur
}

func releaseIdleTailoDicts() {
	tailoDictsMu.Lock()
	defer tailoDictsMu.Unlock()
	tailoDictsRelease = nil
	if tailoDictsCur == nil {
		return
	}
	if wait := tailoDictsIdleRelease - time.Since(tailoDictsUsedAt); wait > 0 {
		tailoDictsRelease = time.AfterFunc(wait, releaseIdleTailoDicts)
		return
	}
	tailoDictsCur = nil
}

func loadTailoDicts() *tailoDictSet { return loadTailoDictsWith("dictionary/TailoOverrides.txt") }

// loadTailoDictsWith:overrides 是盖在词表上的那份覆盖表。
func loadTailoDictsWith(overrides string) *tailoDictSet {
	d := &tailoDictSet{words: map[string]string{}, chars: map[rune]string{}, s2t: map[string]string{}, variants: map[rune]rune{}}
	for _, path := range [...]string{"dictionary/TailoWords.txt", overrides} {
		eachTailoRow(path, func(k, v string) {
			if isAllHan(k) && len([]rune(k)) <= tailoMaxWordRunes {
				d.words[k] = tailoSyllables(v)
			}
		})
	}
	eachTailoRow("dictionary/TailoChars.txt", func(k, v string) {
		if r := []rune(k); len(r) == 1 {
			d.chars[r[0]] = v
		}
	})
	eachTailoRow("dictionary/TailoS2T.txt", func(k, v string) {
		if len([]rune(k)) == len([]rune(v)) {
			d.s2t[k] = v
		}
	})
	eachTailoRow("dictionary/TailoVariants.txt", func(k, v string) {
		if kr, vr := []rune(k), []rune(v); len(kr) == 1 && len(vr) == 1 {
			d.variants[kr[0]] = vr[0]
		}
	})
	return d
}

// eachTailoRow:逐行读「键\t值」,跳过 # 开头的文件头和格式不对的行。
func eachTailoRow(path string, f func(k, v string)) {
	data, err := tailoDictFS.ReadFile(path)
	if err != nil {
		return
	}
	scanner := bufio.NewScanner(bytes.NewReader(data))
	for scanner.Scan() {
		line := scanner.Text()
		if line == "" || line[0] == '#' {
			continue
		}
		k, v, ok := strings.Cut(line, "\t")
		if !ok || k == "" || v == "" {
			continue
		}
		f(k, v)
	}
}

// tailoSyllables:「sim-kuann」「tńg--khì」→「sim kuann」「tńg --khì」。
func tailoSyllables(v string) string {
	v = strings.ReplaceAll(v, "--", "\x00")
	v = strings.ReplaceAll(v, "-", " ")
	return strings.ReplaceAll(v, "\x00", " --")
}

// traditional:按 taibun 的 to_traditional 把一段汉字换成词表用的写法,字数不变。
func (d *tailoDictSet) traditional(han []rune) []rune {
	out := make([]rune, len(han))
	for i, r := range han {
		if v, ok := d.variants[r]; ok {
			r = v
		}
		out[i] = r
	}
	for i := 0; i < len(out); {
		n := 1
		for l := min(tailoMaxWordRunes, len(out)-i); l >= 1; l-- {
			if t, ok := d.s2t[string(out[i:i+l])]; ok {
				copy(out[i:i+l], []rune(t))
				n = l
				break
			}
		}
		i += n
	}
	return out
}

// charReading:单字读音。换过写法的字查不到时再试原字和 OpenCC 的简转繁。
func (d *tailoDictSet) charReading(conv, orig rune) (string, bool) {
	for _, r := range [...]rune{conv, orig} {
		if v, ok := d.words[string(r)]; ok {
			return v, true
		}
		if v, ok := d.chars[r]; ok {
			return v, true
		}
	}
	if t := []rune(s2tCharMap[string(orig)]); len(t) == 1 {
		if v, ok := d.words[string(t)]; ok {
			return v, true
		}
		if v, ok := d.chars[t[0]]; ok {
			return v, true
		}
	}
	return "", false
}

// hanReadings:一段连续汉字逐字的读音,查不到的字是空串。分词照 taibun 的 Tokeniser:词数最少,
// 并列时取最后一个词最长的切法。
func (d *tailoDictSet) hanReadings(orig []rune) []string {
	han := d.traditional(orig)
	n := len(han)
	score := make([]int, n+1)
	last := make([]int, n+1)
	for i := 1; i <= n; i++ {
		score[i] = n + 1
		for j := max(0, i-tailoMaxWordRunes); j < i; j++ {
			if i-j > 1 {
				if _, ok := d.words[string(han[j:i])]; !ok {
					continue
				}
			}
			if s := score[j] + 1; s < score[i] {
				score[i], last[i] = s, i-j
			}
		}
	}
	out := make([]string, n)
	for i := n; i > 0; i -= last[i] {
		j := i - last[i]
		if last[i] == 1 {
			out[j], _ = d.charReading(han[j], orig[j])
			continue
		}
		for k, syl := range strings.Fields(d.words[string(han[j:i])]) {
			out[j+k] = syl
		}
	}
	return out
}

// toTailoLine:一行歌词的台罗。分隔照 toJyutpingLine:读音与相邻内容之间加空格,原文连写的拉丁串、
// 查不到读音的字原样保留。
func toTailoLine(text string) string { return tailoLineWith(tailoDicts(), text) }

func tailoLineWith(d *tailoDictSet, text string) string {
	runes := []rune(text)
	var b strings.Builder
	var lastRune rune
	lastWasSyllable := false
	sep := func() {
		if lastRune != 0 && !unicode.IsSpace(lastRune) {
			b.WriteByte(' ')
			lastRune = ' '
		}
	}
	for i := 0; i < len(runes); {
		if isHanRune(runes[i]) {
			j := i
			for j < len(runes) && isHanRune(runes[j]) {
				j++
			}
			for k, syl := range d.hanReadings(runes[i:j]) {
				if syl == "" {
					if lastWasSyllable {
						sep()
					}
					b.WriteRune(runes[i+k])
					lastRune, lastWasSyllable = runes[i+k], false
					continue
				}
				sep()
				b.WriteString(syl)
				lastRune, lastWasSyllable = 'a', true
			}
			i = j
			continue
		}
		r := runes[i]
		if lastWasSyllable && !unicode.IsSpace(r) {
			sep()
		}
		b.WriteRune(r)
		lastRune, lastWasSyllable = r, false
		i++
	}
	return b.String()
}

// maybeGenerateTailoRoma:台语歌、有词、没有读音、用户没手改过时标一份台罗。只填空的 LyricsRoma,排在借歌词源读音
// (gainHokkienRoma)之后;借读音、补问认得出这一份(hokkienRomaReplaceable),歌词源的读音到了会换掉它。
func (e *enrichEntry) maybeGenerateTailoRoma() {
	if e.SongLanguage == songLanguageHokkien && !e.Lyrics.IsZero() && e.LyricsRoma.IsZero() && !e.lyricsHandEdited() {
		e.LyricsRoma = bt(tailoLRC(e.Lyrics.String()))
	}
}

// tailoLRCMemo:同 tailoLRC,记住上一次的输入和结果。正在放的那首每次问条目都要核一遍读音是不是生成的
// (hokkienRomaReplaceable),同一份正文不用重算。
func tailoLRCMemo(lyrics string) string {
	tailoMemo.Lock()
	defer tailoMemo.Unlock()
	if !tailoMemo.ok || tailoMemo.in != lyrics {
		tailoMemo.in, tailoMemo.out, tailoMemo.ok = lyrics, tailoLRC(lyrics), true
	}
	return tailoMemo.out
}

var tailoMemo struct {
	sync.Mutex
	in, out string
	ok      bool
}

// tailoLRC:整份 LRC 逐行标台罗,时间戳照原文;对唱署名先剥掉。同 jyutpingLRCWith。
func tailoLRC(lyrics string) string { return tailoLRCWith(tailoDicts(), lyrics) }

// tailoPrevLRC:按 TailoOverridesPrev.txt 标的台罗,迁移拿它认上一份词典标的存量。词典现解析一份、用完就放,只在迁移里用。
func tailoPrevLRC() func(lyrics string) string {
	var d *tailoDictSet
	return func(lyrics string) string {
		if d == nil {
			d = loadTailoDictsWith("dictionary/TailoOverridesPrev.txt")
		}
		return tailoLRCWith(d, lyrics)
	}
}

func tailoLRCWith(d *tailoDictSet, lyrics string) string {
	speakers := lyricSpeakerLabels(lyrics)
	lines := parseLRCLines(lyrics)
	texts := make([]string, len(lines))
	withHan := 0
	for i, l := range lines {
		texts[i] = tailoLineWith(d, withoutSpeakerLabel(l.text, speakers))
		if strings.ContainsFunc(l.text, isHanRune) {
			withHan++
		}
	}
	return assembleTranslationLRC(lines, texts, withHan).lrc
}
