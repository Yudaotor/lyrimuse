package main

import (
	"sort"
	"strings"
	"unicode"
)

// lyricAliasScripts:歌词源按署名检索时认得的文字系统。各源的曲库只按拉丁字母与中日韩文字索引署名,
// 一位歌手在 MusicBrainz 上登记的希腊文、西里尔文、亚美尼亚文、天城文……音译拿去查,一个源也查不到;
// 大牌歌手这类音译能有几十个,别名轮逐个试一遍就是几十轮检索。见 09 章决策 102。
var lyricAliasScripts = []*unicode.RangeTable{unicode.Latin, unicode.Han, unicode.Hiragana, unicode.Katakana, unicode.Hangul}

// lyricAliasMissingMaxTries:只为补缺席的源跑的别名轮最多试几个别名。首轮已经有可用候选,这几轮只是给
// 没露面的源再换个名字问一次;缺着的源多半是曲库里本来就没有这首,别名再多也补不上,逐个试完就是
// 几十轮检索。日志里别名轮真正补上缺席源的,绝大多数用的是前两三个别名。救急轮(一个可用候选都没有)
// 与补罗马音那一轮不受这个上限约束。见 09 章决策 102。
const lyricAliasMissingMaxTries = 6

// lyricAliasScriptUsable:alias 的每个字母都属于 lyricAliasScripts,或者属于原署名 original 自己用到的文字
// (原署名是西里尔文的歌手,西里尔文的别名照样有用)。数字、标点、空格、附加符号,以及不属于任何一种文字的
// 通用字符(片假名长音符「ー」在 Unicode 里归 Common)不看。
func lyricAliasScriptUsable(alias, original string) bool {
	for _, r := range alias {
		if !unicode.IsLetter(r) || runeInScripts(r, lyricAliasScripts) ||
			unicode.Is(unicode.Common, r) || unicode.Is(unicode.Inherited, r) {
			continue
		}
		if !originalUsesScriptOf(original, r) {
			return false
		}
	}
	return true
}

// orderMBAliasesForRetry 给 MusicBrainz 的别名候选定序、取舍:
//   - 第一个一律收、排最前:主名跟本地署名不同时它就排第一(mbAliasCandidatesForRetry),原名是西里尔文、
//     本地标的是拉丁转写的歌手,要靠它换回原名;
//   - 其余只收 lyricAliasScriptUsable 的;
//   - 跟原署名用的文字不同的(周杰伦 → Jay Chou、Taylor Swift → テイラー・スウィフト)排在同文字的前面。
//     同文字的多半是原名的变体拼法(Taylur Swift、Teýlor Swift),各源的模糊检索早就覆盖了;
//     别名轮真正补上缺席源的,大多是换了一种文字的名字。补缺席源那几轮有次数上限
//     (lyricAliasMissingMaxTries),排在后面就轮不到;
//   - 换了文字的那几个里,前 lyricAliasKeepOrder 位照 MusicBrainz 的顺序,之后每种还没出现过的文字先各放一个
//     (diversifyAliasScripts),免得一串拉丁拼法把韩文名挤到上限之外(09 章决策 284);
//   - 第一个之后,拉丁字母署名配上跟它毫不相像的拉丁字母别名不收(mbAliasUnrelatedSpelling);
//   - 列表打头的是 MusicBrainz 的占位艺人([unknown] 这类)时整份不收(mbPlaceholderAliases)。
//
// 后两条在这里判、不在查询时判:已经落盘的缓存(artist-primary-cache.json)里的旧列表同样要挡住。
func orderMBAliasesForRetry(aliases []string, original string) []string {
	if len(aliases) == 0 || mbPlaceholderAliases(aliases) {
		return nil
	}
	own := letterScripts(original)
	out := []string{aliases[0]}
	var same []string
	for _, a := range aliases[1:] {
		if !lyricAliasScriptUsable(a, original) || mbAliasUnrelatedSpelling(a, original) {
			continue
		}
		if sameScriptSet(letterScripts(a), own) {
			same = append(same, a)
		} else {
			out = append(out, a)
		}
	}
	return diversifyAliasScripts(append(out, same...), original)
}

// mbAliasUnrelatedMaxSimilarity:mbAliasUnrelatedSpelling 的编辑相似度门槛(去掉空格标点后按字符算,1 = 相同)。
// 拼法变体在它之上(Fairouz / Fairuz 0.86、P!nk / Pink 0.75),换了一个人名的在它之下(Prince / Paisley Park 0.27)。
const mbAliasUnrelatedMaxSimilarity = 0.5

// mbAliasUnrelatedSpelling:alias 跟原署名都只用拉丁字母,没有一个共同的词,去掉空格标点后互不包含,编辑相似度也低于
// mbAliasUnrelatedMaxSimilarity。MusicBrainz 把一次性用过的化名、作曲署名、角色名也登记成 Artist name,
// 这类别名拿去查各源,要么什么都没有,要么查到署这个名字的另一个人。见 09 章决策 420。
func mbAliasUnrelatedSpelling(alias, original string) bool {
	if !latinOnlyLetters(alias) || !latinOnlyLetters(original) {
		return false
	}
	words := looseWords(original)
	for w := range looseWords(alias) {
		if words[w] {
			return false
		}
	}
	na, no := normLoose(alias), normLoose(original)
	if na == "" || no == "" || strings.Contains(na, no) || strings.Contains(no, na) {
		return false
	}
	return runeSimilarity(na, no) < mbAliasUnrelatedMaxSimilarity
}

// looseWords:s 去掉变音、转小写后按非字母数字切开的词。
func looseWords(s string) map[string]bool {
	out := map[string]bool{}
	for _, w := range strings.FieldsFunc(strings.ToLower(foldDiacritics(s)), func(r rune) bool {
		return !unicode.IsLetter(r) && !unicode.IsNumber(r)
	}) {
		out[w] = true
	}
	return out
}

// runeSimilarity:1 - 编辑距离 / 较长一方的字符数。两边都空时为 1。
func runeSimilarity(a, b string) float64 {
	ra, rb := []rune(a), []rune(b)
	longer := max(len(ra), len(rb))
	if longer == 0 {
		return 1
	}
	prev := make([]int, len(rb)+1)
	cur := make([]int, len(rb)+1)
	for j := range prev {
		prev[j] = j
	}
	for i := 1; i <= len(ra); i++ {
		cur[0] = i
		for j := 1; j <= len(rb); j++ {
			cost := 1
			if ra[i-1] == rb[j-1] {
				cost = 0
			}
			cur[j] = min(prev[j]+1, cur[j-1]+1, prev[j-1]+cost)
		}
		prev, cur = cur, prev
	}
	return 1 - float64(prev[len(rb)])/float64(longer)
}

// mbPlaceholderAliases:名字列表打头的是 MusicBrainz 的占位艺人。本地署名撞上占位艺人的某个别名时,按名字搜到的首条
// 就是它(mbAliasCandidatesForRetry 把主名排第一),它名下的佚名、未知这类写法不是哪位歌手的名字。
func mbPlaceholderAliases(names []string) bool {
	return len(names) > 0 && mbPlaceholderName(names[0])
}

// mbPlaceholderName:MusicBrainz 占位艺人的名字都写在方括号里([unknown]、[anonymous]、[traditional])。
func mbPlaceholderName(name string) bool {
	name = strings.TrimSpace(name)
	return len(name) > 2 && strings.HasPrefix(name, "[") && strings.HasSuffix(name, "]")
}

// lyricAliasKeepOrder:前几位别名不重排。日志里补上缺席源的别名几乎都在这几位(697 次里 694 次在前 3 位)。
const lyricAliasKeepOrder = 3

// diversifyAliasScripts:前 lyricAliasKeepOrder 位不动,后面按「比原署名多出来的文字」每种还没出现过的先放一个,
// 其余照原顺序接在后面。跟原署名同文字的(多出来的文字为空)不往前提。纯函数,便于单测。
func diversifyAliasScripts(aliases []string, original string) []string {
	if len(aliases) <= lyricAliasKeepOrder {
		return aliases
	}
	own := letterScripts(original)
	seen := map[string]bool{}
	for _, a := range aliases[:lyricAliasKeepOrder] {
		seen[extraScriptKey(a, own)] = true
	}
	out := append([]string(nil), aliases[:lyricAliasKeepOrder]...)
	var rest []string
	for _, a := range aliases[lyricAliasKeepOrder:] {
		if k := extraScriptKey(a, own); k != "" && !seen[k] {
			seen[k] = true
			out = append(out, a)
		} else {
			rest = append(rest, a)
		}
	}
	return append(out, rest...)
}

// extraScriptKey:a 用到、原署名没用到的文字,排好序拼成一个键;没有多出来的文字时为空串。
func extraScriptKey(a string, own map[string]bool) string {
	var extra []string
	for name := range letterScripts(a) {
		if !own[name] {
			extra = append(extra, name)
		}
	}
	sort.Strings(extra)
	return strings.Join(extra, "+")
}

// letterScripts:s 里字母用到的文字系统(不含 Common / Inherited)。
func letterScripts(s string) map[string]bool {
	out := map[string]bool{}
	for _, r := range s {
		if !unicode.IsLetter(r) || unicode.Is(unicode.Common, r) || unicode.Is(unicode.Inherited, r) {
			continue
		}
		for name, t := range unicode.Scripts {
			if unicode.Is(t, r) {
				out[name] = true
				break
			}
		}
	}
	return out
}

func sameScriptSet(a, b map[string]bool) bool {
	if len(a) != len(b) {
		return false
	}
	for k := range a {
		if !b[k] {
			return false
		}
	}
	return true
}

func runeInScripts(r rune, tables []*unicode.RangeTable) bool {
	for _, t := range tables {
		if unicode.Is(t, r) {
			return true
		}
	}
	return false
}

// originalUsesScriptOf:original 里有没有跟 r 同一种文字的字母。
func originalUsesScriptOf(original string, r rune) bool {
	for name, t := range unicode.Scripts {
		if name == "Common" || name == "Inherited" || !unicode.Is(t, r) {
			continue
		}
		for _, o := range original {
			if unicode.Is(t, o) {
				return true
			}
		}
		return false
	}
	return false
}
