package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/spawn"
)

// 送翻选行按语种判(10 章决策 85):歌词跟目标语言用同一套文字时(德语歌配英语目标、乌克兰语歌配俄语目标、中文歌配
// 日语目标),只看文字系统分不出来,要把这一组行交给端上 helper 识别语种(NaturalLanguage 的 NLLanguageRecognizer,
// 系统自带、不联网、不下载模型),认出来不是目标语言才送翻。逐行识别、按字母数加权合计:整段一起交给识别器时它
// 几乎只看开头,英文歌开头一句西班牙语旁白就整首判成西班牙语。识别结果按「文字系统 + 这一组的正文」记在内存里,
// 触发判断和执行都查这一份;引擎重启后重新识别。整组不送时再逐行找成段的外语单独送(foreignLineRuns,10 章决策 87)。

// songLanguageSampleLines 一组最多拿多少行(去重后)去识别。逐行找外语段(foreignLineRuns)只看这些行。
const songLanguageSampleLines = 120

// songLanguageTargetShare:识别结果里目标语言的概率合计不低于这个数,就算这一组是目标语言、不送翻。英文歌按行合计
// 英语常常只有 0.5 上下(口语、缩写多的「Im」「4 U」),其余零散分给德语、克罗地亚语;德语、土耳其语、西班牙语这类
// 单语歌合计在 0.9 以上,目标语言那一项几乎为零。
const songLanguageTargetShare = 0.3

// songLanguageMinConfidence:第一名的概率合计不到这个数就不信它(languageUnknown)。德语主歌配英文副歌合计约德语 0.6、
// 英语 0.3,这种要送;第一名更低的是认不准的口语歌词,或识别器不认识的语言。
const songLanguageMinConfidence = 0.6

// songLanguageUnknownMaxTargetShare:第一名不够把握的组,目标语言合计低于这个数、字面也不像英文(sendSongGroup)
// 才整组送,源语言记 translationSourceUnknown。识别器不认识的语言(斯瓦希里语)逐行报成印尼语、波兰语、克罗地亚语,
// 合计谁都不过半,目标语言那一项几乎为零;英文歌词按行合计,英语最低也在 0.25 以上。见 10 章决策 107。
const songLanguageUnknownMaxTargetShare = 0.1

// songLanguageMinLetters:一组的字母(含汉字、假名)不到这么多就不整组判,按目标语言算,只逐行找外语段
// (songLanguageWorthDetecting)。中文歌里夹的几句英文、拟声词(「Ooh wah」「Ba Da Ba」)太短,识别器给 0.9 以上的
// 印尼语、越南语也不可信。
const songLanguageMinLetters = 150

// songLanguageDetectTimeout 识别一次最多等多久;到点算这一批没认出来。
var songLanguageDetectTimeout = 10 * time.Second

// songLangCacheMax 识别结果最多记多少组,满了整份清掉重来。
const songLangCacheMax = 4096

// 逐行找外语段(foreignLineRuns)的门槛。单行识别不可靠:「Baby, baby, baby」报 0.97 的土耳其语,「Ooh wah～Baby」
// 报 0.99 的印尼语,缩写写法的口语英文「U don't know what you're mean 2 me」报 0.99 的克罗地亚语。所以一行先要各自够把握,
// 连成段之后整段再合计一遍,还要有足够多不同的实词、英文常用词不多。
const (
	// foreignLineMinConfidence / foreignLineMaxTargetShare:一行算外语要第一名概率够、目标语言概率够低。
	foreignLineMinConfidence  = 0.7
	foreignLineMaxTargetShare = 0.1
	// foreignRunMinConfidence / foreignRunMaxTargetShare:连起来的一段按字母数合计,第一名要够、目标语言要够低。
	foreignRunMinConfidence  = 0.9
	foreignRunMaxTargetShare = 0.05
	// foreignRunMinWords:一段里不同的实词(三个字母以上、不在 englishCommonWords 里)至少这么多。挡掉拟声词、
	// 「Hasta la vista」这类一两个词的套话。
	foreignRunMinWords = 4
	// foreignRunMaxEnglishShare:一段里 englishCommonWords 占的词数比例到这个数就不送,挡掉被认成别的语言的口语英文。
	foreignRunMaxEnglishShare = 0.25
)

// songLangGuess 是一组文字的识别结果。dominant 为空 = 没认出来(helper 不在、超时),按目标语言算,跟只看文字
// 系统时一样不送翻。
type songLangGuess struct {
	dominant string
	probs    map[string]float64 // 语言代码 → 概率,只有前几名
	// lines:整组的结果才有,逐行的识别结果,下标跟这一组正文(translationGroupTexts)按换行拆开后一致。
	lines []songLangGuess
}

// share:base 这种语言(translationLangBase 归一过的)各个代码的概率合计。
func (g songLangGuess) share(base string) float64 {
	total := 0.0
	for code, p := range g.probs {
		if translationLangBase(code) == base {
			total += p
		}
	}
	return total
}

// inTargetLanguage:这一组算不算已经是 target 语言。没认出来、目标语言也占了不少都算是;第一名不够把握
// (languageUnknown)时,目标语言合计不到 songLanguageUnknownMaxTargetShare 才算不是。
func (g songLangGuess) inTargetLanguage(target string) bool {
	if g.dominant == "" {
		return true
	}
	base := translationLangBase(target)
	if g.languageUnknown() {
		return g.share(base) >= songLanguageUnknownMaxTargetShare
	}
	if translationLangBase(g.dominant) == base {
		return true
	}
	return g.share(base) >= songLanguageTargetShare
}

// languageUnknown:认出了结果,但第一名不到 songLanguageMinConfidence:识别器不认识的语言,或认不准的口语歌词。
func (g songLangGuess) languageUnknown() bool {
	return g.dominant != "" && g.probs[g.dominant] < songLanguageMinConfidence
}

// sendSongGroup:按语种判的组(sameScriptGroupsByLanguage)整组送不送:字母够整组判、识别出来不是目标语言。第一名
// 不够把握的还要字面像一段话、英文常用词不多(foreignRunShaped 按不是英语算),挡掉认不准的口语英文。
func sendSongGroup(text string, g songLangGuess, target string) bool {
	if !songLanguageDecidable(text) || g.inTargetLanguage(target) {
		return false
	}
	return !g.languageUnknown() || foreignRunShaped(text, "")
}

type songLangKey [sha256.Size]byte

func songLanguageKey(sc lyricScript, text string) songLangKey {
	return sha256.Sum256([]byte(fmt.Sprintf("%d\n%s", sc, text)))
}

var songLangCache = struct {
	sync.Mutex
	m   map[songLangKey]songLangGuess
	gen atomic.Uint64 // 每写一次加一,translatableMemoFor 靠它知道先当要翻的结论该重算了
}{m: map[songLangKey]songLangGuess{}}

// cachedSongLanguage 查这一组的识别结果;known 为假 = 还没识别过。
func cachedSongLanguage(sc lyricScript, text string) (g songLangGuess, known bool) {
	songLangCache.Lock()
	defer songLangCache.Unlock()
	g, known = songLangCache.m[songLanguageKey(sc, text)]
	return g, known
}

func storeSongLanguages(keys []songLangKey, guesses []songLangGuess) {
	songLangCache.Lock()
	if len(songLangCache.m)+len(keys) > songLangCacheMax {
		songLangCache.m = map[songLangKey]songLangGuess{}
	}
	for i, k := range keys {
		songLangCache.m[k] = guesses[i]
	}
	songLangCache.Unlock()
	songLangCache.gen.Add(1)
}

func resetSongLanguageCache() {
	songLangCache.Lock()
	songLangCache.m = map[songLangKey]songLangGuess{}
	songLangCache.Unlock()
	songLangCache.gen.Add(1)
}

// songLanguageDecidable:这一组的字母够不够多、值不值得识别(songLanguageMinLetters)。
func songLanguageDecidable(text string) bool {
	n := 0
	for _, r := range text {
		if unicode.IsLetter(r) {
			n++
			if n >= songLanguageMinLetters {
				return true
			}
		}
	}
	return false
}

// songLanguageWorthDetecting:这一组值不值得交给 helper 识别。字母够整组判的要识别;不够的,用空格分词的文字里有
// foreignRunMinWords 个以上不同的词(三个字母以上)才识别,只为逐行找外语段;「Oh baby」「Ooh wah」这种短组不起 helper。
func songLanguageWorthDetecting(sc lyricScript, text string) bool {
	if songLanguageDecidable(text) {
		return true
	}
	if !spaceSeparatedScript(sc) {
		return false
	}
	distinct := map[string]bool{}
	for _, w := range lyricWords(text) {
		if utf8.RuneCountInString(w) >= 3 {
			distinct[w] = true
		}
	}
	return len(distinct) >= foreignRunMinWords
}

// translationGroupTexts 把候选行按文字系统分组,每组的正文去重后按首次出现的次序用换行拼起来,最多
// songLanguageSampleLines 行。这是识别语种的输入,也是识别结果的缓存键(连同文字系统),触发判断和执行必须拼得一样。
func translationGroupTexts(lines []lrcLine, cands []translationCandidate) map[lyricScript]string {
	groups := map[lyricScript][]string{}
	seen := map[lyricScript]map[string]bool{}
	for _, c := range cands {
		text := strings.TrimSpace(lines[c.index].text)
		if seen[c.script] == nil {
			seen[c.script] = map[string]bool{}
		}
		if seen[c.script][text] || len(groups[c.script]) >= songLanguageSampleLines {
			continue
		}
		seen[c.script][text] = true
		groups[c.script] = append(groups[c.script], text)
	}
	out := make(map[lyricScript]string, len(groups))
	for sc, texts := range groups {
		out[sc] = strings.Join(texts, "\n")
	}
	return out
}

// detectTranslationLanguages 给这首歌要按语种判的组(sameScriptGroupsByLanguage)和要认源语言的组
// (arabicSourceGroup)里还没识别过的补上识别(所有组的行一起一次 helper 调用),结果进缓存;认不出来的也记一笔
// (dominant 为空),这次引擎运行里不再问。文字跟目标不同的别的组不识别,它们照旧送翻,源语言交给 helper 自己认。
func detectTranslationLanguages(ctx context.Context, lyrics, target, artist, title string) {
	lines, cands := translationCandidatesFor(lyrics, artist, title)
	byLanguage := sameScriptGroupsByLanguage(cands, target)
	targets := targetScripts(target)
	type group struct {
		key        songLangKey
		text       string
		sc         lyricScript
		start, end int // 在 texts 里的下标范围
	}
	var groups []group
	var texts []string
	for sc, text := range translationGroupTexts(lines, cands) {
		if !byLanguage[sc] && !arabicSourceGroup(sc, targets) || !songLanguageWorthDetecting(sc, text) {
			continue
		}
		if _, known := cachedSongLanguage(sc, text); known {
			continue
		}
		start := len(texts)
		texts = append(texts, strings.Split(text, "\n")...)
		groups = append(groups, group{songLanguageKey(sc, text), text, sc, start, len(texts)})
	}
	if len(groups) == 0 {
		return
	}
	dctx, cancel := context.WithTimeout(ctx, songLanguageDetectTimeout)
	defer cancel()
	guesses, err := songLanguageDetector(dctx, texts)
	if err != nil || len(guesses) != len(texts) {
		if err != nil && !errors.Is(err, errOnDeviceUnavailable) {
			log.Printf("translate: language detection failed, treating same-script lines as the target language: %v", err)
		}
		guesses = make([]songLangGuess, len(texts))
	}
	keys := make([]songLangKey, len(groups))
	merged := make([]songLangGuess, len(groups))
	for i, g := range groups {
		keys[i] = g.key
		merged[i] = mergeLineGuesses(texts[g.start:g.end], guesses[g.start:g.end])
		if g.sc == scriptArabic {
			merged[i] = persianFromArabicGuess(g.text, merged[i])
		}
		merged[i].lines = guesses[g.start:g.end:g.end]
	}
	storeSongLanguages(keys, merged)
}

// mergeLineGuesses 把逐行的识别结果按每行的字母数加权平均成整组的;认不出来的行不计。
func mergeLineGuesses(lines []string, guesses []songLangGuess) songLangGuess {
	probs := map[string]float64{}
	total := 0.0
	for i, g := range guesses {
		if g.dominant == "" {
			continue
		}
		w := 0.0
		for _, r := range lines[i] {
			if unicode.IsLetter(r) {
				w++
			}
		}
		total += w
		for code, p := range g.probs {
			probs[code] += w * p
		}
	}
	if total == 0 {
		return songLangGuess{}
	}
	out := songLangGuess{probs: probs}
	for code := range probs {
		probs[code] /= total
		if out.dominant == "" || probs[code] > probs[out.dominant] || (probs[code] == probs[out.dominant] && code < out.dominant) {
			out.dominant = code
		}
	}
	return out
}

// foreignLineRuns 在整组不送的组(识别成目标语言,或字母太少、不整组判)里逐行找成段的外语:混唱歌里的几段别的语言、
// 英文歌开头一句外语旁白、中文歌里夹的一句印尼语(10 章决策 87)。连续几行各自识别成同一种外语(foreignLineLanguage)
// 连成一段,整段合计够把握、目标语言够低、字面也像一段外语(foreignRunShaped)才送。text 是这一组的正文
// (translationGroupTexts),g 是它的识别结果。返回要送的行(TrimSpace 后的原文)→ 识别出的语种,端上翻译拿它当源语言。
func foreignLineRuns(sc lyricScript, text string, g songLangGuess, target string) map[string]string {
	lines := strings.Split(text, "\n")
	if !spaceSeparatedScript(sc) || len(g.lines) != len(lines) {
		return nil
	}
	base := translationLangBase(target)
	guesses := make([]songLangGuess, len(lines))
	langs := make([]string, len(lines))
	for i, l := range lines {
		guesses[i] = g.lines[i]
		if sc == scriptArabic {
			guesses[i] = persianFromArabicGuess(l, guesses[i])
		}
		langs[i] = foreignLineLanguage(guesses[i], base)
	}
	var out map[string]string
	for i := 0; i < len(lines); {
		lang := langs[i]
		j := i + 1
		for j < len(lines) && lang != "" && langs[j] == lang {
			j++
		}
		if lang != "" {
			run := mergeLineGuesses(lines[i:j], guesses[i:j])
			if translationLangBase(run.dominant) == lang && run.probs[run.dominant] >= foreignRunMinConfidence &&
				run.share(base) < foreignRunMaxTargetShare && foreignRunShaped(strings.Join(lines[i:j], " "), lang) {
				if out == nil {
					out = map[string]string{}
				}
				for _, l := range lines[i:j] {
					out[l] = run.dominant
				}
			}
		}
		i = j
	}
	return out
}

// foreignLineLanguage:这一行单独看算不算 base 以外的某种语言(第一名够把握、目标语言够低),算就返回那种语言
// (translationLangBase 归一过的),不算返回空串。
func foreignLineLanguage(g songLangGuess, base string) string {
	if g.dominant == "" || g.probs[g.dominant] < foreignLineMinConfidence || g.share(base) >= foreignLineMaxTargetShare {
		return ""
	}
	if lang := translationLangBase(g.dominant); lang != base {
		return lang
	}
	return ""
}

// foreignRunShaped:识别成 lang 的一段字面上也像一段话:不同的实词至少 foreignRunMinWords 个(三个字母以上)。不是
// 英语的段,englishCommonWords 不算实词,占的词数比例到 foreignRunMaxEnglishShare 就不算(口语英文被认成别的语言)。
func foreignRunShaped(text, lang string) bool {
	words := lyricWords(text)
	if len(words) == 0 {
		return false
	}
	distinct := map[string]bool{}
	english := 0
	for _, w := range words {
		if lang != "en" && englishCommonWords[w] {
			english++
			continue
		}
		if utf8.RuneCountInString(w) >= 3 {
			distinct[w] = true
		}
	}
	if float64(english) >= foreignRunMaxEnglishShare*float64(len(words)) {
		return false
	}
	return len(distinct) >= foreignRunMinWords
}

// lyricWords 把一段歌词切成小写的词:字母和附加符号连成词,词中间的撇号(don't、l'amour)留着,其余都是分隔。
func lyricWords(text string) []string {
	text = strings.ToLower(strings.ReplaceAll(text, "’", "'"))
	fields := strings.FieldsFunc(text, func(r rune) bool {
		return !unicode.IsLetter(r) && !unicode.IsMark(r) && r != '\''
	})
	out := fields[:0]
	for _, f := range fields {
		if f = strings.Trim(f, "'"); f != "" {
			out = append(out, f)
		}
	}
	return out
}

// englishCommonWords:歌词里常见的英文词和口语写法。别的语言里也常用的词(德语 was、荷兰语 is、意大利语 come、
// 土耳其语 can、法语 dis、意大利语 da 这类)不收,不然会把真外语算成英文。
var englishCommonWords = func() map[string]bool {
	m := map[string]bool{}
	for _, w := range strings.Fields(`the you your you're youre yours i'm im i've ive i'll ill i'd my mine and of for with
		what that this these those don't dont can't cant won't wont ain't aint it's its it are were been being have has had
		does did not just know love like want need got get gonna wanna gotta when where why how who all could would should
		there their they them we our us he she his her him from about into out up down off now then than if or but because
		cause cuz yeah yea oh ooh baby girl boy one two time way make made take go going say said tell see look feel let give
		never ever every always more some any nothing something everything only still back again night day life heart mind
		world little right well good bad u ur`) {
		m[w] = true
	}
	return m
}()

// arabicSourceGroup:阿拉伯字母的组跟目标语言文字不同、整组照送时,也要识别一遍源语言。交给 helper 自己认时,波斯语
// 报成乌尔都语或阿拉伯语:Bergamot 去找乌尔都语模型(装了波斯语模型也翻不成),端上翻译可能按阿拉伯语翻。识别结果只在
// 认成波斯语时当源语言(persianSource),别的照旧交给 helper 自己认。见 10 章决策 105。
func arabicSourceGroup(sc lyricScript, targets []lyricScript) bool {
	return sc == scriptArabic && !slices.Contains(targets, sc)
}

// persianSource:这一组(arabicSourceGroup)识别成了波斯语、把握够,返回 "fa";别的返回空串。
func persianSource(sc lyricScript, text string) string {
	g, known := cachedSongLanguage(sc, text)
	if !known || g.dominant != "fa" || g.probs["fa"] < songLanguageMinConfidence {
		return ""
	}
	return "fa"
}

// persianFromArabicGuess:NLLanguageRecognizer 认不出波斯语,波斯语歌词报成阿拉伯语或乌尔都语。第一名是这两种之一、
// 波斯语专用的字母(پ چ ژ گ 和波斯写法的 ی ک)比阿拉伯语专用的(ي ك ة ى)多、又没有乌尔都语专用的字母
// (ٹ ڈ ڑ ں ھ ہ ۂ ے ۓ)和普什图语、库尔德语、维吾尔语、信德语专用的字母(otherArabicScriptLetter)时,把阿拉伯语、
// 乌尔都语的概率并给波斯语。
func persianFromArabicGuess(text string, g songLangGuess) songLangGuess {
	if g.dominant != "ar" && g.dominant != "ur" {
		return g
	}
	persian, arabic, urdu := 0, 0, 0
	for _, r := range text {
		switch r {
		case 'پ', 'چ', 'ژ', 'گ', 'ی', 'ک':
			persian++
		case 'ي', 'ك', 'ة', 'ى':
			arabic++
		case 'ٹ', 'ڈ', 'ڑ', 'ں', 'ھ', 'ہ', 'ۂ', 'ے', 'ۓ':
			urdu++
		default:
			if otherArabicScriptLetter(r) {
				urdu++
			}
		}
	}
	if persian <= arabic || urdu > 0 {
		return g
	}
	probs := map[string]float64{}
	for code, p := range g.probs {
		switch code {
		case "ar", "ur", "fa":
			probs["fa"] += p
		default:
			probs[code] = p
		}
	}
	return songLangGuess{dominant: "fa", probs: probs}
}

// otherArabicScriptLetter:普什图语(ټ ډ ړ ږ ښ ګ ڼ ۍ ې)、库尔德语索拉尼方言(ڕ ڵ ۆ ێ ە)、维吾尔语(ۇ ۈ ۋ ڭ)、
// 信德语(ڀ ٻ ڄ ڃ ڇ ڊ ڌ ڍ ڏ ڙ ڦ ڪ ڳ ڱ)专用、波斯语不用的字母。这几种语言也用 پ چ ژ گ ی ک,识别器同样认不出来。
func otherArabicScriptLetter(r rune) bool {
	return strings.ContainsRune("ټډړږښګڼۍېڕڵۆێەۇۈۋڭڀٻڄڃڇڊڌڍڏڙڦڪڳڱ", r)
}

// songLanguageDetector 识别每段文字的语种,下标跟 texts 一致;测试换成假的。
var songLanguageDetector = detectLanguagesOnDevice

// detectLanguagesOnDevice 调 lyrics-translate 的 detect 模式(跟翻译同一个 helper,见 onDeviceTranslate)。
func detectLanguagesOnDevice(ctx context.Context, texts []string) ([]songLangGuess, error) {
	exe, err := os.Executable()
	if err != nil {
		return nil, errOnDeviceUnavailable
	}
	bin := filepath.Join(filepath.Dir(exe), "lyrics-translate")
	if _, err := os.Stat(bin); err != nil {
		return nil, errOnDeviceUnavailable
	}
	payload, err := json.Marshal(struct {
		Mode  string   `json:"mode"`
		Texts []string `json:"texts"`
	}{Mode: "detect", Texts: texts})
	if err != nil {
		return nil, fmt.Errorf("marshal detect request: %w", err)
	}
	cmd := spawn.CommandContext(ctx, bin)
	cmd.Stdin = bytes.NewReader(payload)
	out, runErr := cmd.Output()
	return parseDetectOutput(out, runErr, len(texts))
}

// parseDetectOutput 解析 helper detect 模式的输出。字段名是跟 lyrics-translate/main.swift 的 DetectOutput 的跨进程契约,
// 两边同步改。
func parseDetectOutput(out []byte, runErr error, n int) ([]songLangGuess, error) {
	var res struct {
		OK        bool   `json:"ok"`
		Reason    string `json:"reason"`
		Languages []struct {
			Dominant   string             `json:"dominant"`
			Hypotheses map[string]float64 `json:"hypotheses"`
		} `json:"languages"`
	}
	if err := json.Unmarshal(out, &res); err != nil {
		if runErr != nil {
			return nil, fmt.Errorf("run lyrics-translate detect: %w", runErr)
		}
		return nil, fmt.Errorf("parse lyrics-translate detect output: %w", err)
	}
	if !res.OK {
		return nil, fmt.Errorf("lyrics-translate detect: %s", res.Reason)
	}
	if len(res.Languages) != n {
		return nil, fmt.Errorf("lyrics-translate detect returned %d results for %d", len(res.Languages), n)
	}
	guesses := make([]songLangGuess, n)
	for i, l := range res.Languages {
		guesses[i] = songLangGuess{dominant: l.Dominant, probs: l.Hypotheses}
	}
	return guesses, nil
}
