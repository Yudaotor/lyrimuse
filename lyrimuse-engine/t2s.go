package main

import (
	_ "embed"
	"slices"
	"strings"
	"unicode/utf8"
)

// dictionary/TSCharacters.txt 和 dictionary/TSPhrases.txt 是 OpenCC
// (https://github.com/BYVoid/OpenCC,Apache-2.0 许可)项目的原始繁转简词典数据
// (单字级 + 词组级各一份),原样搬过来,不是这里重新编的。这两份数据文件之前是通过
// github.com/liuzl/gocc 这个 Go 移植版间接引入的(gocc 本身也是 Apache-2.0,只是转述了
// 同一份 OpenCC 数据),但 gocc 底层用来做前缀匹配的 github.com/liuzl/da →
// github.com/liuzl/cedar-go 这条依赖链是 GPL-2.0-only,跟本项目 GPLv3 的许可证不兼容
// (FSF 相容矩阵里两个"-only"版本的 GPL 互不相容)。这里直接内嵌同一份数据、自己实现
// 一个不需要 trie 加速的最长前缀匹配(下面 toSimplifiedT2S),彻底去掉这三个有问题的
// 间接依赖——效果经过逐条数据对拍验证跟原来 gocc 完全一致(见开发时用两份实现批量对比
// 4000+ 条词典数据 + 混合句子的验证过程),不是"看起来差不多"的近似替代。
//
// 追加 dictionary/STCharacters.txt——同一个 OpenCC 项目、同一份许可证的
// 简→繁单字词典(方向相反),给 jyutping.go 的粤拼查表当兜底用(JyutpingChars.txt 主体
// 是繁体收字,简体歌词逐字查不到读音时先转一次繁体再查一次)。见 s2tCharMap 的注释。
//
//go:embed dictionary/TSCharacters.txt
var t2sCharText string

//go:embed dictionary/TSPhrases.txt
var t2sPhraseText string

//go:embed dictionary/STCharacters.txt
var s2tCharText string

var (
	// t2sCharMap/t2sPhraseMap 只保留每个 key 的第一个候选(某些繁体字/词组可能对应
	// 多个简体候选,用空格分隔,如"乾\t干 乾"),跟 gocc 的 `token = v[0]` 取值规则
	// 完全一致——不是随便挑一个,是复刻原实现"总取第一候选"这个具体行为。
	t2sCharMap      runeTable
	t2sPhraseMap    map[string]string
	t2sMaxPhraseLen int // TSPhrases.txt 里最长词条的 rune 长度
	// t2sPhraseMaxLenByFirst:以某个字开头的词组最长几个字。不在表里 = 没有词组以它开头,
	// 这个位置直接查单字表。见 toSimplifiedT2S。
	t2sPhraseMaxLenByFirst map[rune]int
	// s2tCharMap:STCharacters.txt 的简→繁单字映射,同样只取每个键的第一个候选。
	// 简→繁本质是一对多(如"发"对应"發"/"髮"),这里跟 t2sCharMap 一样"只取第一个",
	// 挑的未必是具体这个字在这句里真正想要的那个繁体字——跟 App 侧 HanScript.swift 的
	// PlayCountVariants 处理同一类问题时的取舍一致,唯一消费方 jyutping.go 只拿它当"查不到
	// 读音时的兜底猜测",挑错的代价可接受,好过完全不转写。
	s2tCharMap runeTable
)

func init() {
	t2sCharMap = loadRuneTable(t2sCharText)
	t2sPhraseMap = loadT2SDict(t2sPhraseText)
	s2tCharMap = loadRuneTable(s2tCharText)
	t2sPhraseMaxLenByFirst = map[rune]int{}
	for k := range t2sPhraseMap {
		rs := []rune(k)
		n := len(rs)
		if n == 0 {
			continue
		}
		if n > t2sMaxPhraseLen {
			t2sMaxPhraseLen = n
		}
		if n > t2sPhraseMaxLenByFirst[rs[0]] {
			t2sPhraseMaxLenByFirst[rs[0]] = n
		}
	}
}

// runeTable 是逐字替换的词典:键值对按键排好序,查的时候二分。启动就常驻的两张四千字的表这样各占 32KB。
type runeTable []runePair

type runePair struct{ from, to rune }

func (t runeTable) get(r rune) (rune, bool) {
	i, ok := slices.BinarySearchFunc(t, r, func(p runePair, r rune) int { return int(p.from) - int(r) })
	if !ok {
		return 0, false
	}
	return t[i].to, true
}

// loadRuneTable 键和第一候选都是单字的词典。不是单字的行跳过(两份词典都没有,见 TestRuneTablesCoverDictionaries)。
func loadRuneTable(text string) runeTable {
	t := make(runeTable, 0, strings.Count(text, "\n")+1)
	eachT2SRow(text, func(k, v string) {
		from, n := utf8.DecodeRuneInString(k)
		to, m := utf8.DecodeRuneInString(v)
		if n == len(k) && m == len(v) {
			t = append(t, runePair{from, to})
		}
	})
	slices.SortStableFunc(t, func(a, b runePair) int { return int(a.from) - int(b.from) })
	return t
}

// loadT2SDict 解析 "繁体\t简体候选1 简体候选2..." 格式的词典文件,跟 liuzl/da 的
// Build() 逐行解析规则一致(Tab 分隔取前两列,第二列按空白符切开取第一个)。词典文件本身
// 是编译期内嵌的常量数据,格式损坏(理论上不会发生,除非这两个文件被手动改坏)时静默跳过
// 那一行,不 panic——不影响整个进程启动。
func loadT2SDict(text string) map[string]string {
	m := map[string]string{}
	eachT2SRow(text, func(k, v string) { m[k] = v })
	return m
}

// eachT2SRow 逐行给出键和第一候选,都是内嵌文本的子串、不另分配。
func eachT2SRow(text string, f func(k, v string)) {
	for line := range strings.Lines(text) {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		items := strings.SplitN(line, "\t", 2)
		if len(items) < 2 {
			continue
		}
		fields := strings.Fields(items[1])
		if len(fields) == 0 {
			continue
		}
		f(items[0], fields[0])
	}
}

// toSimplifiedT2S 繁体转简体——每个位置优先按 TSPhrases 尝试最长可能的词组匹配(从
// t2sMaxPhraseLen 往下试到 2 个字,命中就跳过对应长度),词组没命中再查 TSCharacters
// 单字表,都没命中原样保留这个字符不动。跟 gocc 的 PrefixMatch+选最长+"当前字典没匹配
// 才试下一个字典"逻辑等价:gocc 里 TSPhrases 优先于 TSCharacters(数组顺序决定),这里
// 用"先试词组、词组完全没命中才退到单字"复刻同一个优先级,不是巧合写对,是照着
// opencc.go 的 Convert() 实现逐行对应写的。
//
// 词组窗口按**这个位置的字**取(`t2sPhraseMaxLenByFirst`),不是一律从全表最长往下试:每试一个
// 长度就要切一次子串、分配一个新字符串,而绝大多数字根本不是任何词组的开头。宽松 key 比对
// 会对整个 enrich 缓存逐条调这里(几千条),一律按全表最长试时一次全表比对要两百多毫秒。
// 结果跟一律试全表最长逐字相同 —— 比这个窗口更长的、以这个字开头的词组不存在(对拍见测试)。
// ASCII 字符三张表都没有,直接原样写出;整串都是 ASCII 时原样返回。直接在原串上按字节解码,查表用原串的子串,不转
// []rune、不为每个试过的长度另分配字符串。非法 UTF-8 字节解成 U+FFFD(宽 1 字节),跟按 []rune 走时写出的一样;
// 含它的窗口两种写法都不会命中词组。见 15 章决策 53。
func toSimplifiedT2S(s string) string {
	ascii := true
	for i := 0; i < len(s); i++ {
		if s[i] >= utf8.RuneSelf {
			ascii = false
			break
		}
	}
	if ascii {
		return s
	}
	var b strings.Builder
	b.Grow(len(s))
	var endsBuf [16]int
	for p := 0; p < len(s); {
		r, w := utf8.DecodeRuneInString(s[p:])
		if r < utf8.RuneSelf {
			b.WriteByte(s[p])
			p++
			continue
		}
		if maxLen := t2sPhraseMaxLenByFirst[r]; maxLen >= 2 {
			// ends[l]:从 p 起 l 个字之后的字节位置;后面不够 maxLen 个字时窗口跟着缩。
			ends := append(endsBuf[:0], p, p+w)
			for q := p + w; len(ends) <= maxLen && q < len(s); {
				_, qw := utf8.DecodeRuneInString(s[q:])
				q += qw
				ends = append(ends, q)
			}
			matched := false
			for l := len(ends) - 1; l >= 2; l-- {
				if repl, ok := t2sPhraseMap[s[p:ends[l]]]; ok {
					b.WriteString(repl)
					p = ends[l]
					matched = true
					break
				}
			}
			if matched {
				continue
			}
		}
		if repl, ok := t2sCharMap.get(r); ok {
			b.WriteRune(repl)
		} else if std, ok := hanVariantMap[r]; ok {
			// 加的第三层:OpenCC 词组表和单字表都没管的字,再问一次**异体字表**
			// (「妳」→「你」这类)。挂在这个兜底分支上是刻意的 —— 它永远不会覆盖 OpenCC 的
			// 判断,只填它留下的空。来龙去脉见 hanvariants.go 头注。
			b.WriteRune(std)
		} else {
			b.WriteRune(r)
		}
		p += w
	}
	return b.String()
}
