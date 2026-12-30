package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	neturl "net/url"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/spawn"
)

// 机器翻译兜底:歌词源自带社区译文时一律用社区译文,没有才机翻补上。
//
// 为什么需要:lyrics_tr 只在歌词源(网易云等)恰好带社区翻译时才有。实测本机缓存
// 179 条有歌词的记录里带译文的 40 条(22%),而"歌词里没有中文"的外语歌 32 条里带译文的
// 只有 1 条 —— 也就是听英文/日文歌时 97% 看不到翻译,恰恰是最需要翻译的场景。
//
// 降级链:第 0 级固定在最前,其余各级的先后和开关由用户的翻译来源列表定(features LyricsTranslationEngines),前一级没翻出来
// 才走下一级。默认顺序:
//  0. 歌词源自带的译文(lyricsSourceTranslations):正文是 lyricfind 源从 YouTube Music 取回的那份时,问 YouTube Music
//     要它配的译文(ytmusictranslation.go),只发歌词的 browseId、不发正文;
//  1. 端上翻译(onDeviceTranslate,macOS 15+ 且语言包已装):不联网、歌词不出这台机器;
//  2. 用户自己填密钥的翻译服务(userKeyTranslateLines,填了密钥才开):官方接口,失败只冷却自己、交给下一级;大模型那一家
//     (translate_llm.go,默认关)也在这一档,走用户填的 OpenAI 兼容地址,地址在本机时不用密钥、歌词不出这台机器;
//  3. Google(googleTranslateLines):无 key、无日配额,未公开端点,挂了自动冷却;用户填了 Cloud Translation 密钥时先走官方接口,
//     不成再回到这个端点;
//  4. Bergamot(translateWithBergamot):本机模型,默认关,要用户先下载这个语言方向的模型;
//  5. MyMemory(translateChunk):公开 API,但有日配额。
//
// 列表里只开着本机的几级(端上、Bergamot,以及地址在本机的大模型)时,正文不发给任何联网的翻译服务。
//
// 取舍与端点实测见 10 章决策 20(端上、Google、MyMemory)、10 章决策 30(第 0 级)、10 章决策 94(自填密钥)、10 章决策 95(Bergamot)、10 章决策 97(Google 密钥)、10 章决策 106(大模型)。
//
// MyMemory 实测日译中/英译中的质量对"看个大意"这个用途够用:
//
//	君のことが好きだから      → 因为我喜欢你
//	The painful youth I've had → 我经历过的痛苦的青春
//
// 译文沿用**主歌词自己的时间戳**逐行生成,不另求时间轴 —— 天然逐行对齐,比社区译文各自
// 带一套时间戳还准(播放端是按最近时间戳配对的,见 LyricsSyncEngine.nearestText)。
const (
	// MyMemory 单次请求的硬上限,实测超了直接 403:
	// "QUERY LENGTH LIMIT EXCEEDED. MAX ALLOWED QUERY : 500 CHARS"。
	// 留 40 字符余量给换行和 URL 编码的波动。
	translateMaxChunkChars = 460
	// 一首歌最多切这么多块。整首歌约 1500 字符 ≈ 4 块;给到 12 块(≈5500 字符)足够覆盖
	// 长歌,再多就不是歌词了,拒掉免得一首歌把当天配额吃光。
	translateMaxChunks = 12
	// 源语言跟目标语言相同时 MyMemory 不报错,而是把这句**当作译文返回** —— 不识别就会
	// 让中文歌的译文栏显示 "PLEASE SELECT TWO DISTINCT LANGUAGES"。
	translateSameLangSentinel = "PLEASE SELECT TWO DISTINCT LANGUAGES"
	// 当天配额用尽时 MyMemory **不是**把 quotaFinished 置真,而是回一个 HTTP 429 + 这句
	// 警告文本(实测:"MYMEMORY WARNING: YOU USED ALL AVAILABLE FREE TRANSLATIONS FOR
	// TODAY. NEXT AVAILABLE IN 15 HOURS...")。只认 quotaFinished 会把它当成普通失败,
	// 白烧一次重试次数 —— 三次烧完这首歌就再也不会被翻了。
	translateQuotaSentinel = "ALL AVAILABLE FREE TRANSLATIONS"
)

// 行首可以有好几个时间标签(`[00:12.00][00:45.00]同一句` 这种重复段的写法):全部算进 tag,正文里不留时间标签 ——
// 不然后面几个标签会被当成正文送去翻译(翻译器可能把它改坏),说话人标签也认不出来。
var lrcLinePattern = lazyRE(`^\s*((?:\[\d+:\d+(?:[.:]\d+)?\]\s*)+)(.*)$`)

// lrcTimeTagPattern 一个时间标签,把 lrcLinePattern 抓到的那一串标签去掉中间的空白、原样拼回。
var lrcTimeTagPattern = lazyRE(`\[\d+:\d+(?:[.:]\d+)?\]`)

type lrcLine struct {
	tag  string // 含方括号的时间标签,如 "[00:20.94]"
	text string
}

// parseLRCLines 只留带时间标签、且正文非空的行。`[by:]`/`[ar:]` 这类元信息标签不匹配
// 时间戳格式,自然被丢掉 —— 它们不该被翻译,也不该占一行译文。
func parseLRCLines(lrc string) []lrcLine {
	var out []lrcLine
	for _, raw := range strings.Split(lrc, "\n") {
		m := lrcLinePattern.FindStringSubmatch(raw)
		if m == nil {
			continue
		}
		if text := strings.TrimSpace(m[2]); text != "" {
			out = append(out, lrcLine{tag: strings.Join(lrcTimeTagPattern.FindAllString(m[1], -1), ""), text: text})
		}
	}
	return out
}

// sameLRCLineTexts:两份 LRC 逐行文字一样(时间戳可以不同)。解析不出歌词行的(纯文本)不算。
func sameLRCLineTexts(a, b string) bool {
	la, lb := parseLRCLines(a), parseLRCLines(b)
	if len(la) == 0 || len(la) != len(lb) {
		return false
	}
	for i := range la {
		if la[i].text != lb[i].text {
			return false
		}
	}
	return true
}

// chunkForTranslation 按 translateMaxChunkChars 把行分组,**不拆行** —— 一行必须完整地
// 待在一个块里,否则回来的译文没法跟行对上。单行本身就超过上限的先由 myMemorySendable 剔掉:
// 送过去 MyMemory 回 403、整首报错,剔掉的行留空、按没翻成处理(10 章决策 90)。
func chunkForTranslation(texts []string) [][]string {
	return chunkLinesByBytes(texts, translateMaxChunkChars)
}

// myMemorySendable 去掉 idx 里单行就超过 translateMaxChunkChars(连同拼接用的换行)的下标。
func myMemorySendable(texts []string, idx []int) []int {
	out := make([]int, 0, len(idx))
	for _, i := range idx {
		if len(texts[i])+1 <= translateMaxChunkChars {
			out = append(out, i)
		}
	}
	return out
}

// chunkLinesByBytes 是 chunkForTranslation 的通用版,上限按字节(换行也算)。
func chunkLinesByBytes(texts []string, maxBytes int) [][]string {
	var chunks [][]string
	var cur []string
	curLen := 0
	for _, t := range texts {
		n := len(t) + 1 // +1 是拼接用的换行
		if len(cur) > 0 && curLen+n > maxBytes {
			chunks = append(chunks, cur)
			cur, curLen = nil, 0
		}
		cur = append(cur, t)
		curLen += n
	}
	if len(cur) > 0 {
		chunks = append(chunks, cur)
	}
	return chunks
}

// 「正文要不要翻」只能**逐行**判(translationScript),别加"整首已经是目标语言就整个跳过"的整首判定。
// looksChinese 那种"汉字占多数就算中文"的判据,用来认"已有译文是什么语言"是对的(translationUsable
// 里那三处,一份中英混排的中文译文当然算中文译文);拿来判正文就错了 —— 华语歌里整行英文的副歌很常见,
// 汉字占多数 → 判成"已经是中文" → 整首跳过,那几行英文永远等不到译文。
// 逐行判:「我们的时光 baby 一起走过」主体是汉字 → 不翻;「It represent my heart!」主体是拉丁 → 翻。
// 行内混排和整行外语,这样才分得开。needsTranslationBackfill(hasTranslatableLines)和
// machineTranslateLRCWithBase(逐行挑行、翻完按下标散回去)走的都是这一套。

// looksChinese 判断一段文本是不是中文。只认中文这一种语言 —— 判别只是个兜底,用在
// 没记语言的老条目上,而"是不是中文"恰好是唯一需要判、也判得准的一种(会自带译文的
// 两个源里,网易云固定给中文)。
func looksChinese(text string) bool {
	var han, letters int
	for _, r := range text {
		switch {
		case unicode.Is(unicode.Han, r):
			han++
		case unicode.IsLetter(r):
			letters++
		}
	}
	// 汉字占"有意义字符"的多数就当成中文。中英混排的华语歌(常见)也应该判成中文,
	// 所以阈值不设成"完全没有拉丁字母"。
	return han > 0 && han >= letters
}

// translationUsable 判断一条已有的译文对**当前**的目标语言还算不算数。
//
// 判据**不能**是"有译文就跳过":一首网易云歌词一旦带上它那份
// 固定中文的社区译文,把设置改成日语的用户就永远只能看到中文 —— 机翻根本没机会跑。
// 而降低网易云/QQ 的打分并不能解决这件事:打分里压根没有"有译文"这一项(见
// scoreLyricCandidate),译文不参与选源;降分只会把原文歌词的质量一起赔进去。
func translationUsable(e enrichEntry, target string) bool {
	if e.LyricsTr.IsZero() {
		return false
	}
	// 记的语言跟正文自相矛盾时,以**正文**为准 —— 标签会骗人,正文不会。
	//
	// 写入方只改 lyrics_tr、漏了 lyrics_tr_lang 时(比如采纳一份中文社区译文,语言标签还留着上一轮
	// 机翻写的 "en"),这道门一看"语言 en、目标 en"就放行,机翻永远不会再接手 —— 用户把译文语言选成
	// 英文,却永远只看到中文。这是唯一消费 LyricsTrLang 的地方,把不变式钉在这里,既能自愈已经写坏的
	// 老条目,也不指望以后每一个写入方都记得同步这两个字段。
	//
	// 带假名的不算中文:汉字多过假名的日文译文(「永遠の愛」)按 looksChinese 会判成中文,目标是日语时就永远用不上、
	// 每轮都重翻(10 章决策 89)。
	tr := e.LyricsTr.String()
	chinese := looksChinese(tr) && !containsKana(tr)
	lang := e.LyricsTrLang
	if lang != "" && !strings.HasPrefix(strings.ToLower(lang), "zh") && chinese {
		lang = "" // 标签说不是中文、正文明明是中文 → 当作语言不详,走下面的文本判别
	}
	if lang != "" {
		return myMemoryLangCode(lang) == target
	}
	// 语言不详(老条目,或用户手改过 lyrics/ 里的译文):只在能确定的方向上下判断。
	if strings.HasPrefix(strings.ToLower(target), "zh") {
		// 目标是中文:看着是中文才算数。
		return chinese
	}
	// 目标不是中文:看着是中文的一定用不上(网易云那份就是这种);其余判不出来,保守
	// 当作算数 —— 宁可留着一份可能本来就对的社区译文,也不要平白重翻一遍。
	return !chinese
}

type translationResult struct {
	lrc          string
	quotaReached bool
	// nothingToTranslate:识别过语种之后一行要送翻的都没有(英文歌配英语目标),不算一次失败。
	nothingToTranslate bool
	// engines:各级各翻成了几行(去重后的行),如 "on-device=40 google=6";只给日志用。
	engines string
	// order:按顺序起过的各级(翻译来源列表里的 id),如 "apple google";只给日志用。
	order string
	// dialectUnanswered:方言行该翻,接它的那一级却没回话(translate_dialect.go)。
	dialectUnanswered bool
}

// engineTally 按出场顺序记每级翻译翻成的行数,零行的不记。
type engineTally []string

func (t *engineTally) add(engine string, n int) {
	if n > 0 {
		*t = append(*t, engine+"="+strconv.Itoa(n))
	}
}

// translateBaseURL 为空时走 MyMemory 正式端点。留这个包级变量是为了让测试能把
// backfillTranslation **整条**路径(翻译 → 写缓存 → 落盘)跑起来,而不是只能测中间那段。
var translateBaseURL string

// machineTranslateLRC 把主歌词逐行机翻成 target 语言,返回一份跟主歌词同时间戳的译文 LRC。
// 返回空串表示"这次没有译文"(已经是目标语言/一行都没翻成/配额用尽),不是错误。
// songLang 是条目记的歌曲语种(SongLanguage),方言歌按它送翻,见 translate_dialect.go。
func machineTranslateLRC(ctx context.Context, hc *http.Client, lyrics, target, artist, title, songLang string) (translationResult, error) {
	return machineTranslateLRCWithBase(withTranslationSongLanguage(ctx, songLang), hc, translateBaseURL, lyrics, target, artist, title)
}

// ── 逐行按文字系统分流 ───────────────────────────────────────────────────────
//
// 日英混排的歌(主歌日文、副歌整段英文)译文目标选英文时,两个后端对**整批文本**做语种识别
// 都判成"英文",于是
//
//	on-device helper: {"ok":false,"source":"en","reason":"same-language"}
//	MyMemory:         "PLEASE SELECT TWO DISTINCT LANGUAGES"
//
// 前者退成"不可用"、后者直接报错,一路走到 TranslationRetryCount++;攒够 3 次之后这首歌
// **永久**不再尝试,而它那些日文行显然是需要翻的。
//
// 所以送去翻之前先逐行看文字系统,只把"跟目标语言不是同一套文字"的行送过去 —— 副歌那些
// 英文行本来就不需要译文(assembleTranslationLRC 也会跳过"没翻动"的行),剩下的日文行
// 单独成批,后端识别出来就是日文,两边都能正常工作。
//
// 只分到"翻译上真正有区别"的粒度。源和目标共用同一套文字时(法语歌 → 英文译文)这套判断
// 帮不上忙 —— 但那种情况整批识别本来也会失败。
type lyricScript int

const (
	scriptNone lyricScript = iota
	scriptLatin
	scriptHan
	scriptKana
	scriptHangul
	scriptCyrillic
	scriptArabic
	scriptThai
	// 下面四种只有送翻那几处(translationRuneScript)分得出来;runeScript 把它们都算成拉丁。
	scriptGreek
	scriptHebrew
	scriptDevanagari
	scriptOtherLetters // 别的字母文字(孟加拉、泰米尔、格鲁吉亚、亚美尼亚、高棉等),合成一种
)

// scriptOrder 固定遍历次序 —— 直接遍历 map 求最大值会让"平手"的结果随机,同一行歌词
// 两次跑出不同结论。
var scriptOrder = []lyricScript{
	scriptKana, scriptHangul, scriptHan, scriptCyrillic, scriptArabic, scriptThai,
	scriptGreek, scriptHebrew, scriptDevanagari, scriptOtherLetters, scriptLatin,
}

// runeScript 一个字符属于哪套文字;不是字母(符号、数字、空白)时是 scriptNone。
func runeScript(r rune) lyricScript {
	switch {
	case unicode.Is(unicode.Hiragana, r), unicode.Is(unicode.Katakana, r):
		return scriptKana
	case unicode.Is(unicode.Han, r):
		return scriptHan
	case unicode.Is(unicode.Hangul, r):
		return scriptHangul
	case unicode.Is(unicode.Cyrillic, r):
		return scriptCyrillic
	case unicode.Is(unicode.Arabic, r):
		return scriptArabic
	case unicode.Is(unicode.Thai, r):
		return scriptThai
	case unicode.IsLetter(r):
		return scriptLatin
	}
	return scriptNone
}

// dominantScript 返回一行文本里占多数的文字系统;一个字母都没有(纯符号/数字/空)时是
// scriptNone。假名优先于汉字:日文行里汉字常比假名多,但只要出现假名就一定是日文。
func dominantScript(s string) lyricScript {
	counts := map[lyricScript]int{}
	for _, r := range s {
		if sc := runeScript(r); sc != scriptNone {
			counts[sc]++
		}
	}
	return majorScript(counts)
}

// translationScript 是送翻用的 dominantScript:用空格分词的文字(spaceSeparatedScript)一个词算一个(词里的
// 撇号不断词,don't 是一个词),别的文字照旧一个字算一个;持平按 scriptOrder 算汉字。别改回按字母数:「跟着我Flow」
// 3 个汉字、4 个字母,会算成英文行、整行送翻(见 10 章决策 38)。字母按 translationRuneScript 分。送翻选行、端上
// 翻译分组和判外来译文的文字用它,判整首语种这类别的用处仍用 dominantScript。
func translationScript(s string) lyricScript {
	counts := map[lyricScript]int{}
	word := scriptNone // 正在数的这个词是哪种文字;不在词里时是 scriptNone
	for _, r := range s {
		sc := translationRuneScript(r)
		switch {
		case spaceSeparatedScript(sc):
			if sc != word {
				counts[sc]++
			}
			word = sc
		case word != scriptNone && (r == '\'' || r == '’'):
			// 词里的撇号:不断词、不计数
		default:
			if sc != scriptNone {
				counts[sc]++
			}
			word = scriptNone
		}
	}
	return majorScript(counts)
}

// translationRuneScript 是送翻用的 runeScript:runeScript 算成拉丁的字母里,再把希腊、希伯来、天城文和别的非拉丁
// 字母分出来。只给送翻选行、端上分组、判译文这几处用;别的调用方照旧用 runeScript。
func translationRuneScript(r rune) lyricScript {
	sc := runeScript(r)
	if sc != scriptLatin {
		return sc
	}
	switch {
	case unicode.Is(unicode.Latin, r):
		return scriptLatin
	case unicode.Is(unicode.Greek, r):
		return scriptGreek
	case unicode.Is(unicode.Hebrew, r):
		return scriptHebrew
	case unicode.Is(unicode.Devanagari, r):
		return scriptDevanagari
	}
	return scriptOtherLetters
}

// spaceSeparatedScript:这种文字用空格分词,translationScript 按词数。
func spaceSeparatedScript(sc lyricScript) bool {
	switch sc {
	case scriptLatin, scriptCyrillic, scriptArabic, scriptGreek, scriptHebrew, scriptDevanagari, scriptOtherLetters:
		return true
	}
	return false
}

// majorScript 取计数最多的文字系统,有假名就是假名;平手按 scriptOrder 取排在前面的。
func majorScript(counts map[lyricScript]int) lyricScript {
	if counts[scriptKana] > 0 {
		return scriptKana
	}
	best, bestN := scriptNone, 0
	for _, k := range scriptOrder {
		if counts[k] > bestN {
			best, bestN = k, counts[k]
		}
	}
	return best
}

// targetScripts 目标语言写出来会用到哪几套文字。目标可以是设置里的任一种,也可以是「跟随系统语言」解析出来的
// 任何系统语言,没列出来的按拉丁字母算。
func targetScripts(target string) []lyricScript {
	switch translationLangBase(target) {
	case "zh", "yue":
		return []lyricScript{scriptHan}
	case "ja":
		return []lyricScript{scriptKana, scriptHan}
	case "ko":
		return []lyricScript{scriptHangul}
	case "ru", "uk", "be", "bg", "mk", "sr", "kk", "ky", "mn", "tg", "tt", "ba":
		return []lyricScript{scriptCyrillic}
	case "ar", "fa", "ur", "ps", "ug", "ckb", "sd":
		return []lyricScript{scriptArabic}
	case "th":
		return []lyricScript{scriptThai}
	case "el":
		return []lyricScript{scriptGreek}
	case "he", "yi":
		return []lyricScript{scriptHebrew}
	case "hi", "mr", "ne", "sa", "kok", "mai", "bho":
		return []lyricScript{scriptDevanagari}
	case "bn", "as", "pa", "gu", "or", "ta", "te", "kn", "ml", "si", "my", "km", "lo", "ka", "hy", "am", "ti", "bo", "dz", "dv":
		return []lyricScript{scriptOtherLetters}
	default:
		return []lyricScript{scriptLatin}
	}
}

// translationLangBase 取语言代码的主语言部分并转小写(zh-CN → zh、pt-BR → pt);iw 记作 he、no / nn 记作 nb。
func translationLangBase(code string) string {
	t := strings.ToLower(strings.TrimSpace(code))
	if i := strings.IndexAny(t, "-_"); i >= 0 {
		t = t[:i]
	}
	switch t {
	case "iw":
		return "he"
	case "no", "nn":
		return "nb"
	}
	return t
}

// scriptIsTargetOnly:这套文字基本只有目标语言在用(中文的汉字、日文的假名、韩文、泰文、希腊文、希伯来文),同文字的行
// 一定是目标语言,不用识别语种。别的组合(拉丁字母配英语、西里尔字母配俄语、汉字配日语……)同一套文字有好几种语言,
// 要按整组识别出来的语种判,见 selectTranslationWork。
func scriptIsTargetOnly(sc lyricScript, target string) bool {
	switch translationLangBase(target) {
	case "zh", "yue":
		return sc == scriptHan
	case "ja":
		return sc == scriptKana
	case "ko":
		return sc == scriptHangul
	case "th":
		return sc == scriptThai
	case "el":
		return sc == scriptGreek
	case "he", "yi":
		return sc == scriptHebrew
	}
	return false
}

// lineNeedsTranslation:单看文字系统,这一行跟目标语言是不是不同的文字(这一行算哪种文字见 translationScript)。
// 同一套文字的行要不要送翻还看整组语种,见 selectTranslationWork。
func lineNeedsTranslation(text, target string) bool {
	s := translationScript(text)
	if s == scriptNone {
		return false // 纯符号/数字,没什么可翻
	}
	for _, ts := range targetScripts(target) {
		if s == ts {
			return false
		}
	}
	return true
}

// foreignLetters:s 里文字系统不属于 target(targetScripts)的字母,转小写后依次拼起来。
func foreignLetters(s, target string) string {
	targets := targetScripts(target)
	var b strings.Builder
	for _, r := range s {
		if sc := translationRuneScript(r); sc != scriptNone && !slices.Contains(targets, sc) {
			b.WriteRune(unicode.ToLower(r))
		}
	}
	return b.String()
}

// lineTranslated:got 算不算 orig 翻成 target 的译文。空的、跟原文一样的不算;外文那部分(foreignLetters)跟原文
// 一字不差的也不算 —— 只换了中文的繁简写法、标点、空白或大小写,外文原样留着(中英混排的繁体行常被这样
// 「翻」成简体)。原文里没有外文字母时只看前两条。
func lineTranslated(orig, got, target string) bool {
	t := strings.TrimSpace(got)
	if t == "" || t == strings.TrimSpace(orig) {
		return false
	}
	o := foreignLetters(orig, target)
	return o == "" || o != foreignLetters(t, target)
}

// dropUntranslated 把 got 里不算译文的(lineTranslated 为假)清成空串,下标跟 texts 一致;多出来的不动。
// 每一级翻译的结果进 out 之前都过一遍,后面的计数、交给下一级、拼译文就都按同一个口径。
func dropUntranslated(texts, got []string, target string) {
	for i := range got {
		if i < len(texts) && !lineTranslated(texts[i], got[i], target) {
			got[i] = ""
		}
	}
}

// hasTranslatableLines:这首歌有没有真会被送去翻的行。给 needsTranslationBackfill 用,
// 免得一首整篇都已经是目标语言的歌反复起 goroutine、白烧三次重试额度。
//
// 必须跟执行那边(machineTranslateLRCWithBase)走同一份筛选(selectTranslationWork):同文字的组还没识别过语种时
// 先算要翻,执行那边识别完再选一遍,一行不剩就不记失败(translationResult.nothingToTranslate)。中文歌里
// 常常只有署名行是英文,只看"有没有外文行"会判成要翻,执行时署名行被剔掉、一行不剩,于是记一次
// 失败、6 小时后再来,三次用光 —— 而重试次数只在译文或目标语言变了才清零,这首歌之后换成一份
// 真需要翻的歌词也不会再翻。
func hasTranslatableLines(lyrics, target, artist, title, songLang string) bool {
	return len(selectTranslationWork(lyrics, target, artist, title, activeTranslationDialect(songLang, target)).uniqueTexts) > 0
}

// translatableMemo 记最近一次 hasTranslatableLines 的结论:needsTranslationBackfill 每轮轮询都会为正在放的
// 那首问一次,筛选要把整首过一遍(实测一首约 0.3ms),而答案只在正文或目标语言变了才会变。只记一首:
// 轮询问的基本是同一首,待播预取问别的几首时挤掉它,代价是下一轮重算一次。调用方持 enrichMu(测试里
// 单 goroutine 直接调)。
// 结论里有还没识别语种、先算要翻的组(undetected)时,识别缓存一有新结果(gen 变了)就重算。
var translatableMemo struct {
	key, lyrics, target, dialect string
	result, undetected           bool
	gen                          uint64
}

// dialect 是 activeTranslationDialect 的结果:配上、关掉接方言的那一级之后结论跟着变。
func translatableMemoFor(key, lyrics, target, dialect string) bool {
	m := &translatableMemo
	gen := songLangCache.gen.Load()
	if m.key == key && m.target == target && m.dialect == dialect && m.lyrics == lyrics && (!m.undetected || m.gen == gen) {
		return m.result
	}
	artist, title, _ := splitEnrichKey(key)
	work := selectTranslationWork(lyrics, target, artist, title, dialect)
	m.key, m.lyrics, m.target, m.dialect, m.gen = key, lyrics, target, dialect, gen
	m.result, m.undetected = len(work.uniqueTexts) > 0, work.undetected
	return m.result
}

// translationWork 是一次机翻真正要送出去的内容,见 selectTranslationWork。
type translationWork struct {
	lines       []lrcLine
	uniqueTexts []string
	occurrences [][]int // occurrences[k] = uniqueTexts[k] 在 lines 里出现过的全部下标
	attempted   int     // 送翻的行数(去重前),assembleTranslationLRC 的分母
	// sources:识别出来的语种(有识别结果的才有),送端上翻译时当源语言。
	sources translationSources
	// undetected:有跟目标语言同一套文字、还没识别过语种的组,这次先当要翻选进来了;识别过后结论可能变,见
	// detectTranslationLanguages。
	undetected bool
	// dialect:这首歌的汉字行按哪门方言选进来了(台语、粤语的语种代码),没有时为空串。见 translate_dialect.go。
	dialect string
}

// translationSources 是识别出来的源语言:scripts 按文字系统记整组的,lines 记整组不送时逐行找出来的外语段
// (foreignLineRuns,原文 TrimSpace 后 → 语种)和方言歌的汉字行(→ 方言的语种代码),一行两边都有时以 lines 为准。
type translationSources struct {
	scripts map[lyricScript]string
	lines   map[string]string
}

// translationSourceUnknown:识别器认不准这一组是什么语言(songLangGuess.languageUnknown)。端上翻译和 Bergamot
// 不翻这样的行;Google、MyMemory、自填密钥各家和大模型本来就自己认源语言。
const translationSourceUnknown = "und"

// of:text 这一行送端上翻译时的源语言,没有识别结果时为空串(helper 自己识别)。
func (s translationSources) of(text string) string {
	if lang, ok := s.lines[strings.TrimSpace(text)]; ok {
		return lang
	}
	return s.scripts[translationScript(text)]
}

// selectTranslationWork 挑出这首歌要送去翻的行:剥掉演唱者标签、跳过抬头行与署名行、留下跟目标语言不是同一套文字的
// 行,同一套文字、但整组识别出来不是目标语言的行(见 detectTranslationLanguages),以及整组不送的组里成段的外语
// (foreignLineRuns),再按原文去重。触发判断(hasTranslatableLines)与执行(machineTranslateLRCWithBase)
// 共用这一份,两边口径一旦分开,就会出现"判成要翻、执行时一行不剩"的白跑。
// dialect 不为空(translationDialect / activeTranslationDialect 的结果)时,汉字行按这门方言选进来(dialectLine)。
func selectTranslationWork(lyrics, target, artist, title, dialect string) translationWork {
	lines, cands := translationCandidatesFor(lyrics, artist, title)
	if len(lines) == 0 {
		return translationWork{}
	}
	// 每组(同一种文字的候选行)送不送:文字跟目标不同就送;文字相同时按整组识别出来的语种判(德语歌配英语目标、
	// 乌克兰语歌配俄语目标、中文歌配日语目标),哪些组要这样判见 sameScriptGroupsByLanguage。整组不送(识别成目标
	// 语言,或字母太少、不整组判)时只送成段的外语(foreignLineRuns),不值得识别的组(songLanguageWorthDetecting)
	// 不送。还没识别过的组先当要翻(undetected),执行之前 detectTranslationLanguages 补上识别再选一遍。
	work := translationWork{lines: lines}
	sendScript := map[lyricScript]bool{}
	sendLine := map[string]bool{}
	targets := targetScripts(target)
	byLanguage := sameScriptGroupsByLanguage(cands, target)
	for sc, text := range translationGroupTexts(lines, cands) {
		if !byLanguage[sc] {
			sendScript[sc] = !slices.Contains(targets, sc)
			if lang := persianSource(sc, text); arabicSourceGroup(sc, targets) && lang != "" {
				if work.sources.scripts == nil {
					work.sources.scripts = map[lyricScript]string{}
				}
				work.sources.scripts[sc] = lang
			}
			continue
		}
		if !songLanguageWorthDetecting(sc, text) {
			continue
		}
		guess, known := cachedSongLanguage(sc, text)
		if !known {
			sendScript[sc] = true
			work.undetected = true
			continue
		}
		sendScript[sc] = sendSongGroup(text, guess, target)
		if guess.dominant != "" && songLanguageDecidable(text) {
			if work.sources.scripts == nil {
				work.sources.scripts = map[lyricScript]string{}
			}
			work.sources.scripts[sc] = guess.dominant
			if sendScript[sc] && guess.languageUnknown() {
				work.sources.scripts[sc] = translationSourceUnknown
			}
		}
		if sendScript[sc] {
			continue
		}
		for line, lang := range foreignLineRuns(sc, text, guess, target) {
			if work.sources.lines == nil {
				work.sources.lines = map[string]string{}
			}
			work.sources.lines[line] = lang
			sendLine[line] = true
		}
	}
	if sendScript[scriptHan] && work.sources.scripts[scriptHan] == "" && kanjiLinesBelongToKana(cands) {
		if work.sources.scripts == nil {
			work.sources.scripts = map[lyricScript]string{}
		}
		work.sources.scripts[scriptHan] = "ja"
	}
	if dialect != "" && !sendScript[scriptHan] {
		for _, c := range cands {
			line := strings.TrimSpace(lines[c.index].text)
			if c.script != scriptHan || sendLine[line] || !dialectLine(dialect, line) {
				continue
			}
			if work.sources.lines == nil {
				work.sources.lines = map[string]string{}
			}
			work.sources.lines[line] = dialect
			sendLine[line] = true
			work.dialect = dialect
		}
	}
	seen := map[string]int{}
	for _, c := range cands {
		text := lines[c.index].text
		if !sendScript[c.script] && !sendLine[strings.TrimSpace(text)] {
			continue
		}
		work.attempted++
		if k, ok := seen[text]; ok {
			work.occurrences[k] = append(work.occurrences[k], c.index)
			continue
		}
		seen[text] = len(work.uniqueTexts)
		work.uniqueTexts = append(work.uniqueTexts, text)
		work.occurrences = append(work.occurrences, []int{c.index})
	}
	return work
}

// kanjiLinesBelongToKana:歌里有假名,只有汉字的行不到假名行的一半 —— 这些汉字行是日文(「大丈夫」「手紙」),
// 送端上翻译时源语言给 ja;不给的话 helper 自己识别,纯汉字一律认成中文(「手紙」翻成 Hand paper)。汉字行跟假名行
// 差不多多的(中日对照的教学歌)不给,交给 helper 逐组识别。见 10 章决策 89。
func kanjiLinesBelongToKana(cands []translationCandidate) bool {
	var han, kana int
	for _, c := range cands {
		switch c.script {
		case scriptHan:
			han++
		case scriptKana:
			kana++
		}
	}
	return kana > 0 && han*2 < kana
}

// translationCandidatesFor 解析歌词、剥掉演唱者标签,挑出可能送翻的行(translationCandidateLines)。选行
// (selectTranslationWork)和识别语种(detectTranslationLanguages)共用。
func translationCandidatesFor(lyrics, artist, title string) ([]lrcLine, []translationCandidate) {
	lines := parseLRCLines(lyrics)
	tagTitle, tagArtist := lyricHeaderTags(lyrics)
	if len(lines) == 0 {
		return nil, nil
	}
	// 署名行先剔掉:`[00:02.000] 母带: Name @ Studio` 这种行英文词
	// 比汉字多,算成拉丁文行,于是被当歌词送去翻。三个后果:展示端本来就会
	// 用 creditLinePattern 把它过滤掉(白翻)、退到 MyMemory 的机器白烧配额、而且它会拉高
	// 下面 assembleTranslationLRC 的 attempted 分母 —— 署名行占比高的短歌可能因此撞上
	// "written*3 < attempted" 那道阈值、整份译文被判作废。
	//
	// 用 isCreditLineWithSpeakers 而不是 isCreditLine:后者含 genericHanCreditLineRe
	// 那条纯结构正则(短汉字 + 冒号),「男：It represent my heart!」会被它命中 —— 那是
	// 真歌词,剔掉就等于对唱歌的英文行永远没译文。带上这一份的说话人标签当豁免才分得开。
	//
	// 按原文**去重**再送翻:副歌反复的歌,同一句逐行独立发请求时翻译结果对同一份输入**不保证一致**——
	// on-device 的 TranslationSession.Request 逐行互不知情,实测同一句出现 7 次、6 次原样吐回来、只有
	// 1 次真翻了,而 assembleTranslationLRC 那条"翻出来等于原文就不写进译文栏"的规则会把那 6 次全部
	// 悄悄丢掉。歌词越重复,译文看起来就越支离破碎,却不是网络配额或语言包的问题。
	//
	// occurrences[k] 记录 uniqueTexts[k] 这句话在原文里出现过的**全部**下标——翻完按
	// uniqueTexts 的下标算出结果,一次性广播回它的每一个出现位置,保证同一句话不管重复
	// 几次,结果必然一致(要么都翻、要么都没翻,不会随机命中一两次)。副产品是重复句子只翻
	// 一次:MyMemory 那条网络兜底路的字符配额、on-device 的请求数,两条路都跟着省。
	speakers := lyricSpeakerLabels(lyrics)
	// 演唱者标签**不送去翻**,而且剥掉之后就不再加回来。
	//
	// 展示端的正文行会由 LyricDuet 把这个前缀剥掉(它靠标签决定这一行摆左边还是右边),
	// 译文行走的是另一条路、没人剥 —— 于是主歌词显示「Make a little space」、底下译文是
	// 「V1：留出一点空间」(applemusic 源的 TTML 带 ttm:agent="v1"/"v2" 时整首每一行都中)。
	//
	// 剥在**送翻之前**而不是只在展示端兜底,还能避开两件事:
	//   1. 标签本身会被当成句子的一部分翻译 —— 小写 `v1：` 回吐成大写「V1：」就是翻译器
	//      按句首词处理过的痕迹,它还可能牵连后半句的语气和断句;
	//   2. 同一句词挂着不同标签(`v1：Make a little space` / `v2：Make a little space`)
	//      在下面的去重里算两句,白白多发一次请求、还可能翻出两个不一样的结果。
	//
	// 剥完为空的行(`v1：` 独占一行)留一个空串,lineNeedsTranslation 会跳过它 —— 那种行
	// 展示端本来就整行丢掉,不需要译文。
	if len(speakers) > 0 {
		for i := range lines {
			lines[i].text = withoutSpeakerLabel(lines[i].text, speakers)
		}
	}
	return lines, translationCandidateLines(lines, speakers, title, artist, tagTitle, tagArtist)
}

// sameScriptGroupsByLanguage 列出要按语种判的组:跟目标语言同一套文字、而这套文字又不止目标语言在用
// (scriptIsTargetOnly 之外)。日文目标时歌里有假名,只有汉字的行跟着假名算日文,不识别。
func sameScriptGroupsByLanguage(cands []translationCandidate, target string) map[lyricScript]bool {
	targets := targetScripts(target)
	hasKana := false
	for _, c := range cands {
		hasKana = hasKana || c.script == scriptKana
	}
	out := map[lyricScript]bool{}
	for _, c := range cands {
		sc := c.script
		if !slices.Contains(targets, sc) || scriptIsTargetOnly(sc, target) || (sc == scriptHan && hasKana) {
			continue
		}
		out[sc] = true
	}
	return out
}

// translationCandidate 是一行可能送翻的歌词:lines 里的下标和这一行算哪种文字(translationScript)。
type translationCandidate struct {
	index  int
	script lyricScript
}

// translationCandidateLines 挑出可能送翻的行:跳过第一条正文行的抬头、署名 / 拟声 / 唱名这类不送翻的行和没有字母的行,
// 按原顺序返回。lines 已剥过演唱者标签。
func translationCandidateLines(lines []lrcLine, speakers map[string]bool, title, artist, tagTitle, tagArtist string) []translationCandidate {
	var out []translationCandidate
	firstBodyLine := true
	for i, l := range lines {
		text := strings.TrimSpace(l.text)
		// 抬头行只在第一条正文行认(判据里写了为什么不能放开),判过就关掉标志 ——
		// 不管它是不是抬头,后面的行都不该再走这条判定。
		if text != "" && firstBodyLine {
			firstBodyLine = false
			if looksLikeTranslationHeaderLine(text, title, artist, tagTitle, tagArtist) {
				continue
			}
		}
		if isTranslationSkipLine(text, speakers) {
			continue
		}
		sc := translationScript(l.text)
		if sc == scriptNone {
			continue
		}
		out = append(out, translationCandidate{index: i, script: sc})
	}
	return out
}

// withoutSpeakerLabel 剥掉行首的演唱者标签(speakers 是 lyricSpeakerLabels 认出的那些),别的原样返回。
func withoutSpeakerLabel(text string, speakers map[string]bool) string {
	if label, rest, ok := lyricSplitLabel(text); ok && speakers[label] {
		return rest
	}
	return text
}

// machineTranslateLRCWithBase 是 machineTranslateLRC 的可注入版本,baseURL 为空时用 MyMemory 正式端点。
// 单测靠它把整条链路(分块 → 请求 → 行数校验 → 回写时间戳)跑在本地假服务器上。
func machineTranslateLRCWithBase(ctx context.Context, hc *http.Client, baseURL, lyrics, target, artist, title string) (translationResult, error) {
	if lyrics == "" || target == "" {
		return translationResult{}, nil
	}
	detectTranslationLanguages(ctx, lyrics, target, artist, title)
	work := selectTranslationWork(lyrics, target, artist, title, activeTranslationDialect(translationSongLanguage(ctx), target))
	lines, uniqueTexts, occurrences, totalAttempted := work.lines, work.uniqueTexts, work.occurrences, work.attempted
	if len(uniqueTexts) == 0 {
		return translationResult{nothingToTranslate: true}, nil // 整首都已经是目标语言了
	}
	// scatter 把"只翻了一部分"的结果按 uniqueTexts 的下标广播回它在原文里的每一个出现
	// 位置,没送去翻(或没翻成)的行留空串(assembleTranslationLRC 会跳过空串,不会在
	// 译文栏重复一遍原文)。
	scatter := func(out []string) []string {
		full := make([]string, len(lines))
		for k, occ := range occurrences {
			if k >= len(out) {
				break
			}
			for _, i := range occ {
				full[i] = out[k]
			}
		}
		return full
	}
	// out[k] 是 uniqueTexts[k] 的译文,空串 = 还没翻出来。第 0 级是歌词源自带的译文(lyricsSourceTranslations),之后按设置里
	// 翻译来源列表的顺序逐级补,关着的跳过(translate_engines.go)。各级分两类:
	//  - 接手级(端上翻译、自填密钥三家、Google):只送前面整组没翻成的行(pending),没有就不起。联网的这几级翻成后
	//    够数(assembleTranslationLRC 那道 1/3 门槛)就收下;本机级把自己整组没翻成的行留给后面。
	//  - 兜底级(Bergamot、MyMemory):送全部还没翻出来的行,只在前面不够数、有联网服务没回话,或者本机留下了没翻成的行
	//    而还没有联网级接过手时才起,免得为几行拟声词跑一遍模型、多发一次请求。
	// Bergamot 同时算本机级。默认顺序下各分支跟这张列表出现之前的固定链一致,见 10 章决策 96。
	// 方言行(work.dialect)只送给接得住的那几级(engineTakesDialect),别的级别拿到的 pending 里没有它们;它们没翻出来不进
	// 1/3 门槛的分母,接它们的那一级没回话只记 dialectDown、不记 serviceDown。见 translate_dialect.go。
	out := make([]string, len(uniqueTexts))
	var used engineTally
	var order []string
	done := func() int { return len(uniqueTexts) - len(untranslatedIndexes(uniqueTexts, out)) }
	used.add("ytmusic", fillLyricsSourceTranslations(ctx, lyrics, target, uniqueTexts, out))
	pending := untranslatedIndexes(uniqueTexts, out)
	var (
		// onlineReached:已经有联网级接过手(含被跳过、没请求成的)。
		onlineReached bool
		// serviceDown:某个联网级该翻的行没回话,后面还没有哪一级把它们接住。这时不按 1/3 门槛提前收下,链走完还这样就
		// 整首交回、稍后重试,别把偶发故障留下的残缺译文当成翻好了存下(10 章决策 90)。值是那一级的 id。
		serviceDown string
		// userKeyDown:自填密钥有一家该翻却没回话。后面各级翻出来的照收;都没翻出来时按服务不可用交回,不记这首歌一次尝试。
		userKeyDown bool
		// localUnanswered:跑过的本机级都没给答复的行;localRan:跑过本机级。
		localUnanswered []int
		localRan        bool
		quotaReached    bool
		lastErr         error
		// dialectTried:已经有一级接过方言行;dialectDown:接方言行的那一级没回话,后面也没有哪一级把它们翻出来。
		dialectTried, dialectDown bool
	)
	acceptable := func() (translationResult, bool) {
		left := untranslatedIndexes(uniqueTexts, out)
		res := assembleTranslationLRC(lines, scatter(out), totalAttempted-work.dialectOccurrences(left))
		res.engines, res.order = strings.Join(used, " "), strings.Join(order, " ")
		res.dialectUnanswered = dialectDown && work.dialectOccurrences(left) > 0
		return res, res.lrc != "" && serviceDown == ""
	}
	// acceptableNow:够数、可以不再往后走。方言行还没有哪一级接过时不提前收下。
	acceptableNow := func() (translationResult, bool) {
		res, ok := acceptable()
		return res, ok && (dialectTried || work.dialectOccurrences(untranslatedIndexes(uniqueTexts, out)) == 0)
	}
	// userKeyResult 给整条链的最后结果收尾,见 userKeyDown。
	userKeyResult := func(res translationResult, err error) (translationResult, error) {
		if userKeyDown && res.lrc == "" && !res.quotaReached && !errors.Is(err, errTranslateServiceDown) {
			return translationResult{}, fmt.Errorf("%w: user key service", errTranslateServiceDown)
		}
		return res, err
	}
	for _, engine := range features().translationEngines() {
		if len(untranslatedIndexes(uniqueTexts, out)) == 0 {
			break
		}
		if translationSwitchedOff(ctx) {
			return translationResult{}, errMachineTranslationOff
		}
		// 每一级开跑前现读:翻到一半在设置里关掉的那一级不再发。
		if !features().translationEngineOn(engine) {
			continue
		}
		// held:这一级不接的方言行,不送给它,留在 pending 里给后面;rest 是兜底级要送的全部未翻行,同样不含它们。
		var held []int
		rest := untranslatedIndexes(uniqueTexts, out)
		if !work.engineTakesDialect(engine) {
			held, pending = work.splitDialect(pending)
			_, rest = work.splitDialect(rest)
		}
		sentDialect, sentOther := work.splitDialect(pending)
		if engine == translationEngineBergamot || engine == translationEngineMyMemory {
			fresh := !onlineReached && len(pending) > 0
			if _, ok := acceptable(); ok && !fresh || work.dialect != "" && len(rest) == 0 {
				pending = mergeIndexes(pending, held)
				continue
			}
		} else if len(pending) == 0 {
			pending = held
			continue
		}
		order = append(order, engine)
		dialectTried = dialectTried || len(sentDialect) > 0
		// down 记这一级该翻的行没回话:别的行按 serviceDown 算,只送了方言行时不拖累整首。
		down := func() {
			dialectDown = dialectDown || len(sentDialect) > 0
			if len(sentOther) > 0 {
				serviceDown = engine
			}
		}
		before := done()
		switch engine {
		case translationEngineApple, translationEngineBergamot:
			var p, u []int
			if engine == translationEngineApple {
				p, u = translateOnDeviceFor(ctx, target, uniqueTexts, pending, out, work.sources)
				used.add("on-device", done()-before)
			} else {
				p, u = translateWithBergamot(ctx, target, uniqueTexts, rest, out, work.sources)
				used.add("bergamot", done()-before)
			}
			pending = mergeIndexes(p, held)
			if len(p) == 0 {
				serviceDown = ""
			}
			if localRan {
				u = slices.DeleteFunc(u, func(i int) bool { return !slices.Contains(localUnanswered, i) })
			}
			localUnanswered, localRan = u, true
			continue
		case translationEngineMyMemory:
			onlineReached = true
			quota, err := myMemoryTranslateRest(ctx, hc, baseURL, uniqueTexts, rest, out, target)
			used.add("mymemory", done()-before)
			switch {
			case quota:
				quotaReached = true
			case err != nil:
				lastErr, serviceDown = err, engine
			default:
				serviceDown = ""
			}
		case translationEngineGoogle:
			onlineReached = true
			texts := pickTranslationTexts(uniqueTexts, pending)
			// 填了 Cloud Translation 密钥先走官方接口,翻成了就不碰免费端点;没填、冷却中、这次失败都回到免费端点接着翻
			// 还没翻出来的行。见 10 章决策 97。
			keyed, keyErr := userKeyTranslateLines(ctx, hc, userKeyServiceGoogle, texts, target)
			if len(keyed) == len(texts) {
				dropUntranslated(texts, keyed, target)
				fillTranslations(out, pending, keyed)
			}
			var failure *userKeyError
			switch {
			case keyErr == nil:
				serviceDown = ""
				used.add("google-api", done()-before)
				if res, ok := acceptableNow(); ok {
					return res, nil
				}
			case errors.Is(keyErr, errUserKeySkipped), errors.Is(keyErr, errUserKeyCoolingLanguage):
			case errors.Is(keyErr, errUserKeyCooling):
				userKeyDown = true
			default:
				used.add("google-api", done()-before)
				if !errors.As(keyErr, &failure) || failure.kind != userKeyFailLanguage {
					userKeyDown = true
				}
				infoFailf("translate: google api key failed, falling back to the free endpoint: %v", keyErr)
			}
			if keyErr == nil {
				break
			}
			pending = stillUntranslated(uniqueTexts, out, pending)
			if len(pending) == 0 {
				break
			}
			before = done()
			texts = pickTranslationTexts(uniqueTexts, pending)
			got, err := googleTranslateLines(ctx, hc, texts, target)
			switch {
			case err == nil:
				dropUntranslated(texts, got, target)
				fillTranslations(out, pending, got)
				serviceDown = ""
			case errors.Is(err, errGoogleTranslateCooling):
				serviceDown = engine
			case !errors.Is(err, errGoogleTranslateSkipped):
				serviceDown = engine
				infoFailf("translate: google failed, falling back to the next engine: %v", err)
			}
			used.add("google", done()-before)
			if err == nil {
				if res, ok := acceptableNow(); ok {
					return res, nil
				}
			}
		default:
			onlineReached = true
			texts := pickTranslationTexts(uniqueTexts, pending)
			got, err := userKeyTranslateLines(ctx, hc, engine, texts, target)
			if len(got) == len(texts) {
				dropUntranslated(texts, got, target)
				fillTranslations(out, pending, got)
				work.dropRestatedDialect(sentDialect, out)
			}
			var failure *userKeyError
			switch {
			case err == nil:
				serviceDown = ""
				if len(sentDialect) > 0 {
					dialectDown = false
				}
				used.add(engine, done()-before)
				if res, ok := acceptableNow(); ok {
					return res, nil
				}
			case errors.Is(err, errUserKeyCoolingLanguage):
				// 目标语言这家不支持,冷却着也不算服务不可用(同下面那次真请求的判法)。
			case errors.Is(err, errUserKeyCooling):
				userKeyDown = true
				down()
			case errors.Is(err, errLLMReplyUnusable):
				// 大模型回了话、有的块读不出译文:翻成的照收,没翻成的留给后面各级。不清 serviceDown,也不按门槛提前收下。
				used.add(engine, done()-before)
			case !errors.Is(err, errUserKeySkipped):
				used.add(engine, done()-before)
				// 目标语言这家不支持,等多久都一样,不算服务不可用。
				if !errors.As(err, &failure) || failure.kind != userKeyFailLanguage {
					userKeyDown = true
					down()
				}
				infoFailf("translate: %s failed, falling back to the next engine: %v", engine, err)
			}
		}
		pending = mergeIndexes(stillUntranslated(uniqueTexts, out, pending), held)
	}
	res, ok := acceptable()
	switch {
	case ok:
		return res, nil
	case quotaReached:
		return translationResult{quotaReached: true}, nil
	case errors.Is(lastErr, errTranslateTooLong):
		return translationResult{}, lastErr
	case lastErr != nil:
		return userKeyResult(translationResult{}, lastErr)
	case serviceDown != "":
		return translationResult{}, fmt.Errorf("%w: %s", errTranslateServiceDown, serviceDown)
	case !onlineReached:
		// 有一行跑过的本机级都没回话才算「本机接不住」;回了话但翻不动的歌照常记一次尝试,免得每次播放都白跑一遍模型。
		if len(localUnanswered) > 0 {
			return translationResult{}, errLocalTranslationUnavailable
		}
		return translationResult{}, nil
	}
	return userKeyResult(res, nil)
}

// errTranslateTooLong:歌词长到超出分块上限,换哪一级都一样,原样交回。
var errTranslateTooLong = errors.New("lyrics too long")

// myMemoryTranslateRest 把 texts 里还没翻出来、MyMemory 收得下的行(myMemorySendable)交给 MyMemory,译文写回 out。
// quota = 额度用完(含暂停中),这时已翻的块也不收。
func myMemoryTranslateRest(ctx context.Context, hc *http.Client, baseURL string, texts []string, idx []int, out []string, target string) (quota bool, err error) {
	if myMemoryQuotaPaused(myMemoryEndpoint(baseURL), time.Now()) {
		return true, nil
	}
	rest := myMemorySendable(texts, idx)
	restTexts := pickTranslationTexts(texts, rest)
	chunks := chunkForTranslation(restTexts)
	if len(chunks) > translateMaxChunks {
		return false, fmt.Errorf("%w: %d chunks", errTranslateTooLong, len(chunks))
	}
	translated := make([]string, 0, len(rest))
	for _, chunk := range chunks {
		got, quota, err := translateChunk(ctx, hc, baseURL, chunk, target)
		if quota {
			return true, nil
		}
		switch {
		case errors.Is(err, errMyMemoryNoTranslation):
			got = chunk
		case err != nil:
			return false, err
		}
		// 行数对不上就整块作废,用原文占位 —— 错位的译文比没有译文更糟:第 3 行的中文
		// 挂在第 5 行的歌词下面,用户没法察觉是错的,只会觉得翻译很离谱。
		if len(got) != len(chunk) {
			got = chunk
		}
		translated = append(translated, got...)
	}
	dropUntranslated(restTexts, translated, target)
	fillTranslations(out, rest, translated)
	return false, nil
}

// stillUntranslated 从 idx(升序)里挑出还没翻出来的。
func stillUntranslated(texts, out []string, idx []int) []int {
	left := make(map[int]bool, len(idx))
	for _, k := range untranslatedIndexes(texts, out) {
		left[k] = true
	}
	return slices.DeleteFunc(slices.Clone(idx), func(k int) bool { return !left[k] })
}

// lyricsSourceTranslations 是机翻链第 0 级:歌词源自带的译文,返回「原文行 → 译文」,没有返回 nil。单测在 TestMain 里
// 换成什么都不给的桩,要测它的用例自己换回来。
var lyricsSourceTranslations = ytmusicTranslationsFor

// fillLyricsSourceTranslations 用 lyricsSourceTranslations 给的译文填 out(下标跟 texts 一致),返回填了几行。
func fillLyricsSourceTranslations(ctx context.Context, lyrics, target string, texts, out []string) int {
	got := lyricsSourceTranslations(ctx, lyrics, target)
	n := 0
	for k, s := range texts {
		if t, ok := got[strings.TrimSpace(s)]; ok {
			out[k] = t
			n++
		}
	}
	return n
}

// localTranslationStage 是一级本机翻译(端上翻译、Bergamot):分组、限时、记「走不通」、收不收一组都走同一套。
type localTranslationStage struct {
	name      string // 日志里的叫法
	translate func(ctx context.Context, source, target string, lines []string) ([]string, error)
	timeout   time.Duration // 一组的时限,不是整首的
	skips     *onDeviceSkipTable
	skipTag   string // 接在 skips 的目标语言后面,变了之前记的就不作数
	// skipOnFailure:helper 崩了、报错也记进 skips。为假时只记语言包没装和超时。
	skipOnFailure bool
}

// translateOnDeviceFor 只把 texts 里 idx 那几行(升序)送端上翻译,返回值同 translateIndexesLocally。
func translateOnDeviceFor(ctx context.Context, target string, texts []string, idx []int, out []string, sources translationSources) (pending, unanswered []int) {
	return translateIndexesLocally(ctx, localTranslationStage{
		name:      "on-device",
		translate: onDeviceTranslator,
		timeout:   onDeviceTranslateTimeout,
		skips:     onDeviceSkips,
	}, target, texts, idx, out, sources)
}

// translateIndexesLocally 把 texts 里 idx 那几行(升序)送进 stage,译文写回 out 的同一下标。pending 是整组没翻成的下标,
// unanswered 是其中 helper 没给出答复的(缺模型、超时、出错、被跳过),都是 texts 的下标、升序。
func translateIndexesLocally(ctx context.Context, stage localTranslationStage, target string, texts []string, idx []int, out []string, sources translationSources) (pending, unanswered []int) {
	if len(idx) == 0 {
		return nil, nil
	}
	sub := pickTranslationTexts(texts, idx)
	subOut := make([]string, len(sub))
	pending, unanswered = translateLocallyBySource(ctx, stage, target, sub, subOut, sources)
	fillTranslations(out, idx, subOut)
	for i, j := range pending {
		pending[i] = idx[j]
	}
	for i, j := range unanswered {
		unanswered[i] = idx[j]
	}
	return pending, unanswered
}

// translateLocallyBySource 按文字系统(translationScript)和识别出来的源语言(sources.of)把 texts 分组,每组单独送进
// stage;翻成的写进 out,返回值同 translateIndexesLocally(下标是这里的 texts 的)。sources 是 selectTranslationWork 的 sources,有源语言就交给
// helper、也按它记「走不通」;没有时 helper 自己识别,按文字系统记。
//
// 分组是因为 helper 对整批只识别一个源语言:日文夹英文的歌整批认成日文,英文行原样退回;整份又能过
// 1/3 的门槛,于是英文行永远没有译文。一组翻出来的不到三分之一就算这组没翻成,跟 assembleTranslationLRC
// 同一个口径。
func translateLocallyBySource(ctx context.Context, stage localTranslationStage, target string, texts []string, out []string, sources translationSources) (pending, unanswered []int) {
	lang := appleLangCode(target)
	for _, group := range groupTextsBySource(texts, sources) {
		// 这一组最近走不通(语言包、模型没装 / 限时内没答复):直接交给下一级,见 onDeviceSkips。
		script := translationScript(texts[group[0]])
		source := sources.of(texts[group[0]])
		if source == translationSourceUnknown {
			// 认不准语种的组交给这一级,会按认错的语种去翻(斯瓦希里语当印尼语)。留给后面自己认源语言的几级;
			// 算回了话,不记「走不通」。见 10 章决策 107。
			pending = append(pending, group...)
			continue
		}
		skipKey := onDeviceSkipSource(script, source)
		if stage.skips.skipping(skipKey, lang+stage.skipTag, time.Now()) {
			pending = append(pending, group...)
			unanswered = append(unanswered, group...)
			continue
		}
		batch := pickTranslationTexts(texts, group)
		groupCtx, cancel := context.WithTimeout(ctx, stage.timeout)
		got, err := stage.translate(groupCtx, source, lang, batch)
		// 到点的是这一组自己的时限、不是整首的:整首的额度还有,交给下一级。
		timedOut := err != nil && errors.Is(groupCtx.Err(), context.DeadlineExceeded) && ctx.Err() == nil
		cancel()
		if err == nil {
			dropUntranslated(batch, got, target)
		}
		if err == nil && translatedEnough(batch, got) {
			fillTranslations(out, group, got)
			continue
		}
		skip := false
		switch {
		case err == nil:
			log.Printf("translate: %s returned too few translated lines, trying the next engine", stage.name)
		case timedOut:
			log.Printf("translate: %s gave no answer within %s, trying the next engine", stage.name, stage.timeout)
			skip = true
		case errors.Is(err, errOnDevicePackMissing), errors.Is(err, errBergamotModelMissing):
			skip = true
			// 交给 helper 识别的组:按它认出来的源语言记,别按文字系统连累同文字的别的语言(缺西英模型不该跳过英语)。
			if detected := missingSourceOf(err); source == "" && detected != "" {
				skipKey = onDeviceSkipSource(script, detected)
			}
		case !errors.Is(err, errOnDeviceUnavailable) && ctx.Err() == nil:
			log.Printf("translate: %s failed, trying the next engine: %v", stage.name, err)
			skip = stage.skipOnFailure
		}
		if skip {
			stage.skips.note(skipKey, lang+stage.skipTag, time.Now())
		}
		pending = append(pending, group...)
		if err != nil && !errors.Is(err, errBergamotNotNeeded) {
			unanswered = append(unanswered, group...)
		}
	}
	sort.Ints(pending)
	sort.Ints(unanswered)
	return pending, unanswered
}

// groupTextsBySource 在 groupTextsByScript 的每组里再按源语言(sources.of)分开,次序规则相同。
func groupTextsBySource(texts []string, sources translationSources) [][]int {
	var out [][]int
	for _, group := range groupTextsByScript(texts) {
		at := map[string]int{}
		first := len(out)
		for _, i := range group {
			src := sources.of(texts[i])
			g, ok := at[src]
			if !ok {
				g = len(out) - first
				at[src] = g
				out = append(out, nil)
			}
			out[first+g] = append(out[first+g], i)
		}
	}
	return out
}

// groupTextsByScript 按 translationScript 分组(跟选行同一个口径),组按首次出现的次序排,组内保持原顺序。
func groupTextsByScript(texts []string) [][]int {
	var groups [][]int
	at := map[lyricScript]int{}
	for i, t := range texts {
		s := translationScript(t)
		g, ok := at[s]
		if !ok {
			g = len(groups)
			at[s] = g
			groups = append(groups, nil)
		}
		groups[g] = append(groups[g], i)
	}
	return groups
}

// translatedEnough:翻出来(非空、跟原文不同)的行不少于三分之一。
func translatedEnough(batch, got []string) bool {
	if len(got) != len(batch) {
		return false
	}
	written := 0
	for i := range batch {
		if t := strings.TrimSpace(got[i]); t != "" && t != batch[i] {
			written++
		}
	}
	return written > 0 && written*3 >= len(batch)
}

func pickTranslationTexts(texts []string, idx []int) []string {
	out := make([]string, len(idx))
	for j, k := range idx {
		out[j] = texts[k]
	}
	return out
}

// fillTranslations 把按 idx 顺序排的译文写回 out;got 比 idx 短时多出来的下标不动。
func fillTranslations(out []string, idx []int, got []string) {
	for j, k := range idx {
		if j < len(got) {
			out[k] = got[j]
		}
	}
}

// untranslatedIndexes:out 里还没翻出来(空串或跟原文一样)的下标。
func untranslatedIndexes(texts, out []string) []int {
	var idx []int
	for k := range texts {
		if t := strings.TrimSpace(out[k]); t == "" || t == texts[k] {
			idx = append(idx, k)
		}
	}
	return idx
}

// assembleTranslationLRC 把逐行译文拼回一份跟主歌词同时间戳的 LRC。两条翻译路径(端上
// helper / MyMemory)共用,保证它们产出的形状完全一致。
// attempted 是这次**真正送去翻**的行数(不是整首歌的行数)。下面那道"翻出来太少就当没成"
// 的闸门必须拿它当分母 —— 只翻"跟目标语言不同文字"的行,像
// 日英混排的歌,一半行本来就不需要译文,用总行数当分母会把一份完全正常的译文判成失败。
func assembleTranslationLRC(lines []lrcLine, translated []string, attempted int) translationResult {
	var b strings.Builder
	written := 0
	for i, l := range lines {
		if i >= len(translated) {
			break
		}
		t := strings.TrimSpace(translated[i])
		if t == "" || t == l.text { // 没翻动的行不写进译文,免得译文栏重复一遍原文
			continue
		}
		b.WriteString(l.tag)
		b.WriteString(t)
		b.WriteString("\n")
		written++
	}
	// 太少行翻出来说明这次基本没成 —— 与其给一份七零八落的译文,不如当作没有。
	if attempted <= 0 || written*3 < attempted {
		return translationResult{}
	}
	return translationResult{lrc: strings.TrimRight(b.String(), "\n")}
}

// randomTranslateEmail 每次请求现生成一个邮箱。
//
// MyMemory 的免费额度是**按 de= 里的邮箱分别计**的(匿名约 5000 字符/天,带邮箱约 50000),
// 所以每次换一个就不会被单个地址的日额度卡住 —— 而歌词兜底翻译本来就零零散散、每首几百
// 字符,固定一个地址很容易在听得多的那天用光。
//
// 不让用户自己填:填邮箱这一步对用户毫无收益(纯粹是第三方的计量口径),还要把真实邮箱交给
// 一个只用来翻歌词的服务。
//
// 域名固定 example.com:RFC 2606 保留域,不解析、收不了信,所以随机出来的地址不可能撞上
// 某个真人的邮箱。换成一个真实域名就有这个风险。
func randomTranslateEmail() string {
	var b [8]byte
	if _, err := rand.Read(b[:]); err != nil {
		// crypto/rand 读不出来基本等于系统出了大问题;退回时间戳也比整个请求发不出去强。
		return fmt.Sprintf("lyrimuse-%d@example.com", time.Now().UnixNano())
	}
	return "lyrimuse-" + hex.EncodeToString(b[:]) + "@example.com"
}

// withoutRequestURL 把 *url.Error 里的完整请求地址去掉、只留主机:MyMemory 是 GET,地址里带着整段歌词原文(q=)
// 和随机邮箱(de=),原样进日志既泄露内容又把日志撑大。
func withoutRequestURL(err error) error {
	var uerr *neturl.Error
	if !errors.As(err, &uerr) {
		return err
	}
	host := uerr.URL
	if u, perr := neturl.Parse(uerr.URL); perr == nil {
		host = u.Host
	}
	return fmt.Errorf("%s %s: %w", uerr.Op, host, uerr.Err)
}

// errMyMemoryNoTranslation:MyMemory 回了话,但这一块没有可用译文(空的、或说跟原文同一语言)。由内容决定、重试也一样,
// 那一块按没翻处理,别的块照拼;网络、状态码一类的错误才整首交回。
var errMyMemoryNoTranslation = errors.New("no usable translation")

// translateChunk 发一次 MyMemory 请求。第二个返回值为真表示当天配额用尽(调用方应该整体
// 停下,而不是继续把剩下的块也撞上去)。
func translateChunk(ctx context.Context, hc *http.Client, baseURL string, lines []string, target string) ([]string, bool, error) {
	q := neturl.Values{}
	q.Set("q", strings.Join(lines, "\n"))
	// autodetect:实测跟显式指定源语言结果一致,省掉自己做语种识别这一整块。
	q.Set("langpair", "autodetect|"+target)
	q.Set("de", randomTranslateEmail())
	baseURL = myMemoryEndpoint(baseURL)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, baseURL+"?"+q.Encode(), nil)
	if err != nil {
		return nil, false, fmt.Errorf("build request: %w", err)
	}
	resp, err := doHTTPTracked(hc, req)
	if err != nil {
		return nil, false, fmt.Errorf("translate: %w", withoutRequestURL(err))
	}
	defer resp.Body.Close()
	var body struct {
		ResponseData struct {
			TranslatedText string `json:"translatedText"`
		} `json:"responseData"`
		ResponseStatus  json.RawMessage `json:"responseStatus"`
		ResponseDetails string          `json:"responseDetails"`
		QuotaFinished   bool            `json:"quotaFinished"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		return nil, false, fmt.Errorf("%w: decode translate response (status %d): %v", errTranslateServiceDown, resp.StatusCode, err)
	}
	if body.QuotaFinished ||
		resp.StatusCode == http.StatusTooManyRequests ||
		strings.Contains(strings.ToUpper(body.ResponseDetails), translateQuotaSentinel) {
		pauseMyMemoryQuota(baseURL, body.ResponseDetails, time.Now())
		return nil, true, nil
	}
	if resp.StatusCode >= http.StatusInternalServerError {
		return nil, false, fmt.Errorf("%w: translate status %d: %s", errTranslateServiceDown, resp.StatusCode, body.ResponseDetails)
	}
	if resp.StatusCode != http.StatusOK {
		return nil, false, fmt.Errorf("translate status %d: %s", resp.StatusCode, body.ResponseDetails)
	}
	// HTTP 200 里 responseStatus 不是 200 时,translatedText 是一句错误文案(「'YUEN' IS AN INVALID TARGET LANGUAGE」),
	// 不是译文(10 章决策 90)。
	if !myMemoryStatusOK(body.ResponseStatus) {
		return nil, false, fmt.Errorf("%w: status %s %q", errMyMemoryNoTranslation, body.ResponseStatus, body.ResponseDetails)
	}
	text := body.ResponseData.TranslatedText
	if text == "" || strings.Contains(strings.ToUpper(text), translateSameLangSentinel) {
		return nil, false, fmt.Errorf("%w: %q", errMyMemoryNoTranslation, body.ResponseDetails)
	}
	return strings.Split(text, "\n"), false, nil
}

// myMemoryStatusOK:responseStatus 缺省,或者是 200(数字或字符串都见过)。
func myMemoryStatusOK(raw json.RawMessage) bool {
	s := strings.Trim(strings.TrimSpace(string(raw)), `"`)
	return s == "" || s == "null" || s == "200"
}

// errTranslateServiceDown:翻译服务这次没正常回话(5xx、回的不是 JSON)。跟断网、本地出站闸拦下(errHostGuarded)
// 一样只节流、不记这首歌的一次尝试:故障跟这首歌翻不翻得出来无关(10 章决策 90)。
var errTranslateServiceDown = errors.New("translation service unavailable")

// errMachineTranslationOff:翻到一半机翻开关被关掉了,后面的网络翻译不再发。
var errMachineTranslationOff = errors.New("machine translation turned off")

type translationSwitchKey struct{}

// withTranslationSwitch 标记这一轮机翻跟着「无译文时自动翻译」开关走(后台补译、换正文前预翻):翻到一半开关被关掉,
// 发 Google / MyMemory 之前停下(translationSwitchedOff,10 章决策 91)。直接调 machineTranslateLRC 的不受开关管。
func withTranslationSwitch(ctx context.Context) context.Context {
	return context.WithValue(ctx, translationSwitchKey{}, true)
}

func translationSwitchedOff(ctx context.Context) bool {
	follows, _ := ctx.Value(translationSwitchKey{}).(bool)
	return follows && !features().machineTranslationOn()
}

var translateClient = &http.Client{Timeout: 15 * time.Second}

// ---- MyMemory 当天配额用尽后整体停手 ----
//
// 配额是全局的:撞到一次之后,之后每放一首新歌都去再撞一次 429 毫无意义。认出配额用尽就
// 在警告文本给的时间(「NEXT AVAILABLE IN 15 HOURS」)内不再请求,认不出小时数按
// myMemoryQuotaPauseDefault,最长 myMemoryQuotaPauseMax。停手期间按「配额用尽」回给调用方,
// 跟真撞到一次的处理完全一样(不记这首歌的失败次数)。
//
// 按端点记,单测每个假服务器各记各的。只在进程内存里,引擎重启归零、最多再撞一次。
const (
	myMemoryQuotaPauseDefault = time.Hour
	myMemoryQuotaPauseMax     = 24 * time.Hour
)

var (
	myMemoryQuotaMu    sync.Mutex
	myMemoryQuotaUntil = map[string]time.Time{}
	myMemoryNextHours  = lazyRE(`(?i)NEXT AVAILABLE IN\s+(\d+)\s+HOURS?`)
)

// myMemoryEndpoint:空串指正式端点。停手状态按它记,检查和记录两处必须用同一个写法。
func myMemoryEndpoint(baseURL string) string {
	if baseURL == "" {
		return "https://api.mymemory.translated.net/get"
	}
	return baseURL
}

// myMemoryQuotaPauseFor 从警告文本里读恢复时间。
func myMemoryQuotaPauseFor(details string) time.Duration {
	m := myMemoryNextHours.FindStringSubmatch(details)
	if m == nil {
		return myMemoryQuotaPauseDefault
	}
	h, err := strconv.Atoi(m[1])
	if err != nil || h <= 0 {
		return myMemoryQuotaPauseDefault
	}
	if d := time.Duration(h) * time.Hour; d < myMemoryQuotaPauseMax {
		return d
	}
	return myMemoryQuotaPauseMax
}

func pauseMyMemoryQuota(baseURL, details string, now time.Time) {
	d := myMemoryQuotaPauseFor(details)
	myMemoryQuotaMu.Lock()
	myMemoryQuotaUntil[baseURL] = now.Add(d)
	myMemoryQuotaMu.Unlock()
	log.Printf("translate: MyMemory daily quota reached, pausing requests for %s", d)
}

func myMemoryQuotaPaused(baseURL string, now time.Time) bool {
	myMemoryQuotaMu.Lock()
	defer myMemoryQuotaMu.Unlock()
	return now.Before(myMemoryQuotaUntil[baseURL])
}

// translationBackfillMaxAttempts / translationBackfillInterval:机翻补全的上限与节流。
//
// 这条路径跟 needsPeripheralBackfill / needsLyricsRescore 是同一个范式:只在这首歌被播放
// 时才可能触发,所以这两个数控制的是"最坏情况下一首歌总共会多打几次翻译接口"。3 次足够
// 覆盖偶发网络抖动;间隔 6 小时主要是给"当天配额用尽"留出恢复时间 —— MyMemory 的配额按天
// 重置,几分钟后重试只会再撞一次墙、白烧一次尝试次数。
const (
	translationBackfillMaxAttempts = 3
	translationBackfillInterval    = 6 * time.Hour
)

// resetTranslationAttempts:正文换了一份,上一份正文攒下的机翻失败次数和节流不算到新正文头上。
// 换正文的各条路(升级重试、重新打分、跨专辑借词、同曲共享)都要调,手改与导入在各自那里清。
func (e *enrichEntry) resetTranslationAttempts() {
	e.TranslationTS, e.TranslationRetryCount = 0, 0
}

// needsTranslationBackfill 判断这条要不要机翻补一份译文。
//
// 已经有 lyrics_tr 就一律不动 —— 社区翻译(网易云等的人工译文)质量高于机翻,
// 机翻只是"没有社区译文时总比没有强"的兜底,不是升级。
func needsTranslationBackfill(e enrichEntry, key string) bool {
	if !features().machineTranslationOn() {
		return false
	}
	// 标了纯音乐的不翻:歌词不显示,翻了也看不到;撤标之后下次播放再补。
	if e.Lyrics.IsZero() || e.Instrumental {
		return false
	}
	target := myMemoryLangCode(features().LyricsTranslationLanguage)
	if target == "" {
		return false
	}
	// 已有的机翻里缺方言行、现在有服务能翻(dialectTopUpNeeded):照没有译文那样再翻一遍,受下面的次数和节流限制。
	topUp := false
	if translationUsable(e, target) {
		if !dialectTopUpNeeded(e, key, target) {
			return false
		}
		topUp = true
	}
	// 架子上有这门语言的机翻:回填那一路直接放回、不送翻,不受下面的次数和节流限制。
	if _, ok := e.LyricsTrShelf[target]; ok && !topUp {
		return true
	}
	// 次数上限和节流只对"同一个目标语言"成立:用户刚把语言从中文改成日语时,之前为中文
	// 累计的失败次数(比如那时日语包没装)不该把新语言的第一次尝试就挡掉。老条目没记
	// TranslationLang,当成同一个语言看待 —— 保守,维持原有行为。
	// 上次没翻成之后用户装了或删了 Bergamot 模型,同样从头再来(每次增删最多多试一次:试过就把 TranslationTS 推到后面)。
	sameTarget := (e.TranslationLang == "" || e.TranslationLang == target) && !bergamotModelsChangedSince(e.TranslationTS)
	if sameTarget && e.TranslationRetryCount >= translationBackfillMaxAttempts {
		return false
	}
	if sameTarget && e.TranslationTS > 0 &&
		time.Now().Unix()-e.TranslationTS < int64(translationBackfillInterval/time.Second) {
		return false
	}
	// 逐行看:没有真会被送去翻的行(整首都已经是目标语言那套文字、或者外文的只有署名/抬头)时
	// 别起 goroutine —— 否则会一次次翻出空结果、把三次重试额度白白烧完。排在节流之后:这一步
	// 要把整首歌过一遍筛选,而这个函数每轮轮询都在 enrichMu 里跑。
	//
	// 别在这之前加"整首已经是目标语言就跳过"的整首判定,理由见文件上方逐行判定那段。
	return translatableMemoFor(key, e.Lyrics.String(), target, activeTranslationDialect(e.SongLanguage, target))
}

// myMemoryLangCode 把 features().LyricsTranslationLanguage 的 ISO 639-1 代码转成 MyMemory
// 认的写法。只有中文需要转:MyMemory 要 zh-CN/zh-TW 这种带地区的写法,而那个设置里存的是
// 两位代码。其余语言原样透传。
func myMemoryLangCode(iso string) string {
	switch strings.ToLower(strings.TrimSpace(iso)) {
	case "":
		return ""
	case "zh", "zh-hans", "zh-cn":
		return "zh-CN"
	case "zh-hant", "zh-tw":
		return "zh-TW"
	default:
		return strings.ToLower(iso)
	}
}

// translationRoundTimeout:补翻译一整轮(按用户排的顺序走完各级)最多等多久。换正文前的预翻译在大模型开着时也等这么久
// (swapTranslationWait)。
const translationRoundTimeout = 90 * time.Second

// backfillTranslation 后台给一条已有歌词、但没有译文的记录补一份机翻。
//
// 跟 backfillPeripheralFields / rescoreLyrics 同一个范式(inflight 去重 + 重新取锁 +
// 条目可能已被删),去重用的是自己的 translationInflight(见 translatestart.go)。不管成没成都记一次尝试,否则真的翻不出来的歌会每次播放都重试。
func backfillTranslation(key string) {
	// rerun:正文在翻译期间被换掉了。换正文那一路(translateAfterLyricsSwapLocked)看到这一路还在翻、没起新的,
	// 这里清掉 inflight 之后替它起,不然新正文要等下一次播放才翻(10 章决策 91)。每次重起都要正文又换过一次,有界。
	rerun := false
	defer func() {
		enrichMu.Lock()
		delete(translationInflight, key)
		if rerun {
			translateAfterLyricsSwapLocked(key)
		}
		enrichMu.Unlock()
	}()
	target := myMemoryLangCode(features().LyricsTranslationLanguage)
	enrichMu.Lock()
	lyrics, songLang := enrichCache.at(key).Lyrics, enrichCache.at(key).SongLanguage
	// 已有机翻、只差方言行的(dialectTopUpNeeded)这两路都不借(它们只管没有可用译文的条目),直接重翻。
	borrowed := !lyrics.IsZero() && (restoreShelvedTranslationLocked(key, target) || borrowSongMachineTranslationLocked(key, target))
	enrichMu.Unlock()
	if borrowed {
		commitEnrichSave(key)
		exportLyricsFilesFor(key)
		nudgeEnrichPush()
		return
	}
	if lyrics.IsZero() {
		return
	}

	ctx, cancel := context.WithTimeout(withTranslationSwitch(context.Background()), translationRoundTimeout)
	defer cancel()
	ctx, roundStat := withNetworkRound(ctx)
	artist, title, _ := splitEnrichKey(key)
	started := time.Now()
	res, err := machineTranslateLRC(ctx, translateClient, lyrics.String(), target, artist, title, songLang)
	took := time.Since(started).Seconds()
	// 发出去的翻译请求一个都没连上(断网):跟配额用尽一样只节流、不记一次尝试,不然离线听三次这首就再也不翻。
	attempts, failures := roundStat()
	unreachable := attempts > 0 && failures == attempts
	// 识别过语种之后一行要翻的都没有(英文歌配英语目标):不记尝试、不动条目;识别结果进了缓存,触发判断下一轮就不再起翻译。
	if err == nil && res.nothingToTranslate {
		log.Printf("translate: %s needs no translation into %s (%.1fs)", key, target, took)
		// 识别这段时间里正文换过:换正文那一路看到这一路还在、没另起,同样要替它起(见上面 rerun)。
		enrichMu.Lock()
		if e, ok := enrichCache.get(key); ok && !e.Lyrics.Equal(lyrics) {
			rerun = true
		}
		enrichMu.Unlock()
		return
	}

	enrichMu.Lock()
	// 解锁之后再落盘 —— App 侧读的是**磁盘上**这份缓存文件(EnrichCacheReader 每次直读
	// 文件),只把 enrichDirty 标成 true 是不够的:补出来的东西只活在引擎内存里,
	// 界面永远看不到。resolveEnrichAsync / backfillPeripheralFields 和这几条补全路径都是
	// "解锁→saveEnrichCache",新加补全路径时别漏这一步。
	//
	// 顺序不能反:saveEnrichCache 和 exportLyricsFiles 自己都要拿同一把 enrichMu,
	// 在持锁期间调用会死锁。
	//
	// 导出只在歌词族字段真的变了的时候做,而且只导这一条(exportLyricsFilesFor):这几条
	// 路径就算什么都没补上也会推进重试计数/时间戳(那些只要落盘、不涉及 lyrics/ 文件)。
	lyricsChanged := false
	// shared:同一首歌里歌词跟这一条一样、跟着用上这份机翻的写法(shareSongMachineTranslationLocked)。
	var shared []string
	defer func() {
		enrichMu.Unlock()
		if !lyricsChanged {
			requestEnrichSaveFor(key)
			return
		}
		commitEnrichSave(key)
		exportLyricsFilesFor(key)
		flushShareChanges(shared)
		// 非阻塞通知 poll 立刻重推。跟 saveEnrichCache 一样,**四条补全路径都要做** —— 漏了
		// 的话,同一首歌播到中途才补出来的译文,要等下一次换歌才会被推出去(表现是"为什么当前这
		// 歌没有英文译文",译文其实早就翻好、也落盘了,只是没人通知)。
		if enrichNotify != nil {
			select {
			case enrichNotify <- struct{}{}:
			default:
			}
		}
	}()
	e, ok := enrichCache.get(key)
	if !ok {
		// 翻译这段时间里这条被用户在"歌词管理"里删掉了 —— 不要把它复活回去。
		return
	}
	// 正文在翻译期间换过(手改、采纳候选、重评分换了一份):这份译文对的是旧正文,不能挂到新正文上。
	if !e.Lyrics.Equal(lyrics) {
		rerun = true
		return
	}
	// 翻译期间改了译文语言:这份是按旧语言翻的,不挂、也不收进架子(换语言那一遍已经收过,这时再写就跟它抢)。
	if myMemoryLangCode(features().LyricsTranslationLanguage) != target {
		return
	}
	// 翻译期间关掉了机翻:翻出来的不挂,也不记尝试。
	if !features().machineTranslationOn() {
		return
	}
	// 期间用户可能刚好手动采纳了一份**用得上的**社区译文;那份优先,别覆盖。用得上是
	// 关键限定:一份语言对不上的社区译文正是这次翻译要顶替的东西,不能反过来挡住它。缺方言行的机翻同样是要顶替的。
	if translationUsable(e, target) && !dialectTopUpNeeded(e, key, target) {
		return
	}
	e.TranslationTS = time.Now().Unix()
	if e.TranslationLang != target {
		// 换了目标语言:上一门语言累计的失败次数不作数,从头再来。
		e.TranslationRetryCount = 0
		e.TranslationLang = target
	}
	switch {
	case res.quotaReached:
		// **不**记这次尝试:配额是全局的、跟这首歌翻不翻得出来无关,记进去等于让今天
		// 恰好轮到的那几首歌白白烧掉重试额度,以后再也不会被翻。只更新时间戳做节流。
		log.Printf("translate: %s deferred, daily quota reached (%.1fs)", key, took)
	case unreachable && (err != nil || res.lrc == ""):
		log.Printf("translate: %s deferred, no translation service reachable (%.1fs)", key, took)
	case errors.Is(err, errTranslateServiceDown) || errors.Is(err, errHostGuarded) || errors.Is(err, errLocalTranslationUnavailable):
		log.Printf("translate: %s deferred, translation service unavailable (%.1fs): %v", key, took, err)
	case err != nil:
		e.TranslationRetryCount++
		warnf("translate: %s failed after %.1fs: %v", key, took, err)
	case res.lrc == "":
		e.TranslationRetryCount++
		log.Printf("translate: %s produced nothing usable (already target language, or too few lines translated; %.1fs)", key, took)
	default:
		e.keepNonMachineTranslation(target)
		e.LyricsTr = bt(res.lrc)
		e.LyricsTrSource = lyricsTrSourceMachine
		e.LyricsTrLang = target
		// 节流与次数只管没翻成的歌。翻成了就清零:之后正文被重打分 / 升级换掉、译文跟着清空时,
		// 换正文那条路径当场按新正文重翻(translateAfterLyricsSwapLocked),不被节流挡住。
		// 方言行这次还是一行没翻出来的留着节流:接它的那一级没回话只等下一轮,回了话才记一次尝试,免得每轮轮询都重翻。
		attempts := e.TranslationRetryCount
		e.TranslationTS, e.TranslationRetryCount = 0, 0
		if dialectTopUpNeeded(e, key, target) {
			e.TranslationTS, e.TranslationRetryCount = time.Now().Unix(), attempts
			if !res.dialectUnanswered {
				e.TranslationRetryCount++
			}
		}
		lyricsChanged = true
		log.Printf("translate: %s got a machine translation (%d lines, engines: %s, order: %s, %.1fs)", key, strings.Count(res.lrc, "\n")+1, res.engines, res.order, took)
	}
	enrichCache.set(key, e)
	enrichDirty = true
	if lyricsChanged {
		shared = shareSongMachineTranslationLocked(key, target)
	}
}

// 同一首歌(实体 id 相同)的几条写法歌词一字不差时,机翻只做一次(18 章决策 36):翻之前先看有没有写法已经有同一目标语言的
// 机翻可借,翻成之后填给歌词相同、还没有可用译文的写法。只看实体 id,不看歌词同步的开关:正文一样,译文就该一样。
// 社区译文、别的语言的机翻不借;标了纯音乐的不填。

// songMachineTranslationMates:跟 key 同一首歌、歌词一字不差的其余写法,按键排。调用方持 enrichMu。
func songMachineTranslationMates(key string) []string {
	e := enrichCache.at(key)
	if e.Song == "" || e.Lyrics.IsZero() {
		return nil
	}
	var out []string
	for k, x := range enrichCache.all() {
		if k != key && x.Song == e.Song && x.Lyrics.Equal(e.Lyrics) {
			out = append(out, k)
		}
	}
	sort.Strings(out)
	return out
}

// borrowSongMachineTranslationLocked:key 没有可用译文、同一首歌里有歌词一样、目标语言一样的机翻时抄过来,返回抄没抄。
// 调用方持 enrichMu。
func borrowSongMachineTranslationLocked(key, target string) bool {
	e, ok := enrichCache.get(key)
	if !ok || target == "" || e.Instrumental || translationUsable(e, target) {
		return false
	}
	for _, k := range songMachineTranslationMates(key) {
		x := enrichCache.at(k)
		if x.LyricsTr.IsZero() || x.LyricsTrSource != lyricsTrSourceMachine || x.LyricsTrLang != target || !translationUsable(x, target) {
			continue
		}
		songCopyMachineTranslation(&e, x, target)
		enrichCache.set(key, e)
		enrichDirty = true
		log.Printf("translate: %s borrowed the machine translation of %s (same song, same lyrics)", key, k)
		return true
	}
	return false
}

// shareSongMachineTranslationLocked:key 刚翻成机翻,填给同一首歌里歌词一样、还没有可用译文、没标纯音乐的写法,返回填了的。
// 调用方持 enrichMu。
func shareSongMachineTranslationLocked(key, target string) []string {
	src := enrichCache.at(key)
	var changed []string
	for _, k := range songMachineTranslationMates(key) {
		x := enrichCache.at(k)
		if x.Instrumental || translationUsable(x, target) {
			continue
		}
		songCopyMachineTranslation(&x, src, target)
		enrichCache.set(k, x)
		changed = append(changed, k)
	}
	if len(changed) > 0 {
		enrichDirty = true
		log.Printf("translate: %s machine translation shared with %d other version(s) of the song", key, len(changed))
	}
	return changed
}

// songCopyMachineTranslation:dst 用上 src 那份机翻;重试计数和节流跟翻成了一样清零。
func songCopyMachineTranslation(dst *enrichEntry, src enrichEntry, target string) {
	dst.keepNonMachineTranslation(target)
	dst.LyricsTr, dst.LyricsTrSource, dst.LyricsTrLang = src.LyricsTr, lyricsTrSourceMachine, target
	dst.TranslationLang, dst.TranslationTS, dst.TranslationRetryCount = target, 0, 0
}

// lyricsTrSourceMachine 是 enrichEntry.LyricsTrSource 记机翻的取值;另一种非空取值是借来的译文(lyricsTrSourceBorrowedPrefix)。
const lyricsTrSourceMachine = "machine"

// errOnDeviceUnavailable 表示"这台机器上这条路本来就走不通"(系统太老/语言包没装/helper
// 不在),跟"该翻但翻失败了"区分开:前者是常态、不该刷日志,后者才值得记一笔。
var errOnDeviceUnavailable = errors.New("on-device translation unavailable")

// errOnDevicePackMissing 语言包没下载。也算 errOnDeviceUnavailable(照样退回网络),另外会被记住一段时间,
// 见 onDeviceSkips。
var errOnDevicePackMissing = fmt.Errorf("%w: language pack not installed", errOnDeviceUnavailable)

// onDeviceTranslator 是 machineTranslateLRCWithBase 实际调用的端上翻译,source 为空时 helper 自己识别源语言;测试换成假的,覆盖"端上翻空之后退到
// 网络"那条路(真的 helper 在测试二进制旁边不存在,只会走 unavailable)。
var onDeviceTranslator = onDeviceTranslate

// onDeviceTranslate 调打包在 Contents/Resources/ 里的 Swift 小助手做端上翻译。
//
// 为什么要起子进程:Apple 的 Translation 框架只有 Swift/ObjC 接口,Go 调不了。helper 的
// 位置按自己的可执行文件相对定位(引擎与 helper 同在 .app 包里)。开发时直接跑引擎
// 二进制不在 .app 里,找不到 helper 会返回 errOnDeviceUnavailable,自动退回网络翻译。
func onDeviceTranslate(ctx context.Context, source, target string, lines []string) ([]string, error) {
	if target == "" || len(lines) == 0 {
		return nil, errOnDeviceUnavailable
	}
	exe, err := os.Executable()
	if err != nil {
		return nil, errOnDeviceUnavailable
	}
	bin := filepath.Join(filepath.Dir(exe), "lyrics-translate")
	if _, err := os.Stat(bin); err != nil {
		return nil, errOnDeviceUnavailable
	}
	payload, err := json.Marshal(struct {
		Source string   `json:"source,omitempty"`
		Target string   `json:"target"`
		Lines  []string `json:"lines"`
	}{Source: appleLangCode(source), Target: target, Lines: lines})
	if err != nil {
		return nil, fmt.Errorf("marshal translate request: %w", err)
	}

	cmd := spawn.CommandContext(ctx, bin)
	cmd.Stdin = bytes.NewReader(payload)
	out, err := cmd.Output()
	// helper 用退出码非 0 表示"没翻成",但原因写在 stdout 的 JSON 里 —— 先解析再判错,
	// 别把"语言包没装"这种正常情况报成执行失败。
	var res struct {
		OK     bool     `json:"ok"`
		Source string   `json:"source"`
		Lines  []string `json:"lines"`
		Reason string   `json:"reason"`
	}
	if jsonErr := json.Unmarshal(out, &res); jsonErr != nil {
		if err != nil {
			return nil, fmt.Errorf("run lyrics-translate: %w", err)
		}
		return nil, fmt.Errorf("parse lyrics-translate output: %w", jsonErr)
	}
	if !res.OK {
		switch res.Reason {
		// 这几个值是跟 helper(lyrics-translate/main.swift 的 emit)的跨进程契约,
		// 改那边的字面量必须同步改这里 —— 对不上会掉进 default,把一次正常的"这台机器
		// 走不了端上翻译"报成错误、每首歌刷一行日志。
		case "same-language", "needs-macos-15", "no-translation-framework", "undetected-source":
			return nil, errOnDeviceUnavailable
		case "supported", "notSupported", "unsupported":
			// 语言包没下载。这是最值得让用户知道的一种"不可用",单独记一条日志,
			// 但仍然算 unavailable(退回网络翻译),不当作错误刷屏。
			log.Printf("translate: on-device pack for %s not installed (%s), using network fallback",
				res.Source, res.Reason)
			return nil, withMissingSource(errOnDevicePackMissing, res.Source)
		default:
			return nil, fmt.Errorf("lyrics-translate: %s", res.Reason)
		}
	}
	if len(res.Lines) != len(lines) {
		return nil, fmt.Errorf("lyrics-translate returned %d lines for %d", len(res.Lines), len(lines))
	}
	return res.Lines, nil
}

// appleLangCode 把 features().LyricsTranslationLanguage 的 ISO 639-1 代码转成 Apple
// Translation 认的 BCP-47 写法。跟 myMemoryLangCode 分开:同一个"中文"两边写法不同
// (zh-Hans vs zh-CN),混用会让其中一条路静默失效。
func appleLangCode(iso string) string {
	switch strings.ToLower(strings.TrimSpace(iso)) {
	case "":
		return ""
	case "zh", "zh-cn", "zh-hans":
		return "zh-Hans"
	case "zh-tw", "zh-hant":
		return "zh-Hant"
	default:
		return strings.ToLower(iso)
	}
}
