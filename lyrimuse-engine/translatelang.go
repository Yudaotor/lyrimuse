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
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode"
)

// 送翻选行按语种判(10 章决策 85):歌词跟目标语言用同一套文字时(德语歌配英语目标、乌克兰语歌配俄语目标、中文歌配
// 日语目标),只看文字系统分不出来,要把这一组行交给端上 helper 识别语种(NaturalLanguage 的 NLLanguageRecognizer,
// 系统自带、不联网、不下载模型),认出来不是目标语言才送翻。逐行识别、按字母数加权合计:整段一起交给识别器时它
// 几乎只看开头,英文歌开头一句西班牙语旁白就整首判成西班牙语。识别结果按「文字系统 + 这一组的正文」记在内存里,
// 触发判断和执行都查这一份;引擎重启后重新识别。

// songLanguageSampleLines 一组最多拿多少行(去重后)去识别。
const songLanguageSampleLines = 60

// songLanguageTargetShare:识别结果里目标语言的概率合计不低于这个数,就算这一组是目标语言、不送翻。英文歌按行合计
// 英语常常只有 0.5 上下(口语、缩写多的「Im」「4 U」),其余零散分给德语、克罗地亚语;德语、土耳其语、西班牙语这类
// 单语歌合计在 0.9 以上,目标语言那一项几乎为零。
const songLanguageTargetShare = 0.3

// songLanguageMinConfidence:第一名的概率合计不到这个数就不信它,按目标语言算。德语主歌配英文副歌合计约德语 0.6、
// 英语 0.3,这种要送;第一名更低的多半是认不准的口语歌词。
const songLanguageMinConfidence = 0.6

// songLanguageMinLetters:一组的字母(含汉字、假名)不到这么多就不识别,按目标语言算。中文歌里夹的几句英文、
// 拟声词(「Ooh wah」「Ba Da Ba」)太短,识别器给 0.9 以上的印尼语、越南语也不可信。
const songLanguageMinLetters = 150

// songLanguageDetectTimeout 识别一次最多等多久;到点算这一批没认出来。
var songLanguageDetectTimeout = 10 * time.Second

// songLangCacheMax 识别结果最多记多少组,满了整份清掉重来。
const songLangCacheMax = 4096

// songLangGuess 是一组文字的识别结果。dominant 为空 = 没认出来(helper 不在、超时),按目标语言算,跟只看文字
// 系统时一样不送翻。
type songLangGuess struct {
	dominant string
	probs    map[string]float64 // 语言代码 → 概率,只有前几名
}

// inTargetLanguage:这一组算不算已经是 target 语言。拿不准(没认出来、第一名概率不够、目标语言也占了不少)都算是。
func (g songLangGuess) inTargetLanguage(target string) bool {
	if g.dominant == "" || g.probs[g.dominant] < songLanguageMinConfidence {
		return true
	}
	base := translationLangBase(target)
	if translationLangBase(g.dominant) == base {
		return true
	}
	share := 0.0
	for code, p := range g.probs {
		if translationLangBase(code) == base {
			share += p
		}
	}
	return share >= songLanguageTargetShare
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

// detectTranslationLanguages 给这首歌要按语种判的组(sameScriptGroupsByLanguage)里还没识别过的补上识别(所有组的行
// 一起一次 helper 调用),结果进缓存;认不出来的也记一笔(dominant 为空),这次引擎运行里不再问。文字跟目标不同的组
// 不识别,它们照旧送翻,源语言交给 helper 自己认。
func detectTranslationLanguages(ctx context.Context, lyrics, target, artist, title string) {
	lines, cands := translationCandidatesFor(lyrics, artist, title)
	byLanguage := sameScriptGroupsByLanguage(cands, target)
	type group struct {
		key        songLangKey
		text       string
		sc         lyricScript
		start, end int // 在 texts 里的下标范围
	}
	var groups []group
	var texts []string
	for sc, text := range translationGroupTexts(lines, cands) {
		if !byLanguage[sc] || !songLanguageDecidable(text) {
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

// persianFromArabicGuess:NLLanguageRecognizer 认不出波斯语,波斯语歌词报成阿拉伯语或乌尔都语。第一名是这两种之一、
// 波斯语专用的字母(پ چ ژ گ 和波斯写法的 ی ک)比阿拉伯语专用的(ي ك ة ى)多、又一个乌尔都语专用的字母
// (ٹ ڈ ڑ ں ھ ہ ۂ ے ۓ)都没有时,把阿拉伯语、乌尔都语的概率并给波斯语。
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
	cmd := exec.CommandContext(ctx, bin)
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
