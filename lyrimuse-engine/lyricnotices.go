package main

import (
	"regexp/syntax"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"
)

// 歌词源塞进歌词里的声明行(版权 / 授权 / 译文版权 / 来源说明)。规则本体在 shared/lyric-notices.json,
// 由 scripts/gen-lyric-notices.py 生成 lyricnotices_generated.go,App 那边读同一份
// (LyricNotices+Generated.swift)。改规则改那份 JSON,别在这里单独加。
//
// translation 那一面清洗译文轨(isTranslationNotice);body 那一面是 App 显示正文时删掉的声明行,引擎取末句、
// 整首显示轴、正文共识与行数时同样跳过它(isBodyNoticeLine),两侧口径一致。
type lyricNoticeRule struct {
	id          string
	pattern     string
	ignoreCase  bool
	translation bool
	body        bool
}

type compiledLyricNotice struct {
	lyricNoticeRule
	re *lazyRegexp
	// need:能命中这条规则的行必含其中至少一个字面量,一个都不含就不跑正则。nil = 没提取到、每行都跑正则。见 15 章决策 157。
	need []noticeLiteral
}

// noticeLiteral:fold 时 s 里的拉丁字母已折成小写,按 ASCII 不分大小写比(不含拉丁字母的段 fold 为 false、按字节比);只收大小写轨道全在 ASCII 里的字母
// (k、s 的轨道里有 U+212A、U+017F,(?i) 下它们也算命中,所以不收)。
type noticeLiteral struct {
	s    string
	fold bool
}

// 编不过的规则跳过、不 panic:一条坏规则不该让引擎起不来。TestLyricNoticeRulesCompile 要求全部编得过。
var compiledLyricNotices = compileLyricNotices(lyricNoticeRules)

func compileLyricNotices(rules []lyricNoticeRule) []compiledLyricNotice {
	out := make([]compiledLyricNotice, 0, len(rules))
	for _, r := range rules {
		expr := r.pattern
		if r.ignoreCase {
			expr = "(?i)" + expr
		}
		if _, err := syntax.Parse(expr, syntax.Perl); err != nil {
			continue
		}
		out = append(out, compiledLyricNotice{lyricNoticeRule: r, re: lazyRE(expr), need: noticeRequiredLiterals(expr)})
	}
	return out
}

// noticeRequiredLiterals 从正则语法树里取「命中必含其一」的字面量集合:并列取最长的那一段,分支取各支的并集,
// 有一支取不到(可空、任意字符)整条就是 nil。只做减法:提取不了宁可返回 nil 让正则照跑,不能多挡一行。
func noticeRequiredLiterals(expr string) []noticeLiteral {
	re, err := syntax.Parse(expr, syntax.Perl)
	if err != nil {
		return nil
	}
	return requiredNoticeLiterals(re.Simplify())
}

func requiredNoticeLiterals(re *syntax.Regexp) []noticeLiteral {
	switch re.Op {
	case syntax.OpLiteral:
		if lit, ok := noticeLiteralFrom(re.Rune, re.Flags&syntax.FoldCase != 0); ok {
			return []noticeLiteral{lit}
		}
	case syntax.OpCapture, syntax.OpPlus:
		return requiredNoticeLiterals(re.Sub[0])
	case syntax.OpRepeat:
		if re.Min >= 1 {
			return requiredNoticeLiterals(re.Sub[0])
		}
	case syntax.OpConcat:
		var best []noticeLiteral
		for _, sub := range re.Sub {
			if l := requiredNoticeLiterals(sub); l != nil && betterNoticeLiterals(l, best) {
				best = l
			}
		}
		return best
	case syntax.OpAlternate:
		var out []noticeLiteral
		for _, sub := range re.Sub {
			l := requiredNoticeLiterals(sub)
			if l == nil {
				return nil
			}
			for _, x := range l {
				if !slices.Contains(out, x) {
					out = append(out, x)
				}
			}
		}
		return out
	}
	return nil
}

// betterNoticeLiterals:最短的那个更长的更好(粗筛更准),一样长时个数少的更好。
func betterNoticeLiterals(a, b []noticeLiteral) bool {
	if b == nil {
		return true
	}
	if sa, sb := shortestNoticeLiteral(a), shortestNoticeLiteral(b); sa != sb {
		return sa > sb
	}
	return len(a) < len(b)
}

func shortestNoticeLiteral(ls []noticeLiteral) int {
	n := -1
	for _, l := range ls {
		if n < 0 || len(l.s) < n {
			n = len(l.s)
		}
	}
	return n
}

// noticeLiteralFrom:不分大小写的字面量按「轨道只有自己」或「轨道恰是一对 ASCII 大小写」的字符切段,取最长一段
// (必含整段就必含其中任一段)。U+FFFD 也切开:非法字节在正则里解成它,字节上却不是它的编码。
func noticeLiteralFrom(rs []rune, fold bool) (noticeLiteral, bool) {
	var best, cur strings.Builder
	bestLetter, curLetter := false, false
	flush := func() {
		if cur.Len() > best.Len() {
			best.Reset()
			best.WriteString(cur.String())
			bestLetter = curLetter
		}
		cur.Reset()
		curLetter = false
	}
	for _, r := range rs {
		switch {
		case r == utf8.RuneError:
			flush()
		case !fold || unicode.SimpleFold(r) == r:
			cur.WriteRune(r)
		case r < utf8.RuneSelf && asciiOnlyFoldPair(r):
			cur.WriteRune(unicode.ToLower(r))
			curLetter = true
		default:
			flush()
		}
	}
	flush()
	if best.Len() == 0 {
		return noticeLiteral{}, false
	}
	return noticeLiteral{s: best.String(), fold: bestLetter}, true
}

// asciiOnlyFoldPair:r 是 ASCII 字母,大小写轨道恰好就是它的大写和小写两个。
func asciiOnlyFoldPair(r rune) bool {
	l, u := unicode.ToLower(r), unicode.ToUpper(r)
	if l == u || l >= utf8.RuneSelf || u >= utf8.RuneSelf {
		return false
	}
	return unicode.SimpleFold(l) == u && unicode.SimpleFold(u) == l
}

// mayMatch:t 里有没有 need 里的任一字面量;need 为 nil 时总是 true。
func (n *compiledLyricNotice) mayMatch(t string) bool {
	if n.need == nil {
		return true
	}
	for _, l := range n.need {
		if l.fold {
			if containsFoldASCII(t, l.s) {
				return true
			}
		} else if strings.Contains(t, l.s) {
			return true
		}
	}
	return false
}

// containsFoldASCII:sub 里的拉丁字母都是小写;t 里的 ASCII 大写字母折成小写再比,多字节 UTF-8 的字节都 ≥ 0x80、原样比。
func containsFoldASCII(t, sub string) bool {
	n := len(sub)
	for i := 0; i+n <= len(t); i++ {
		j := 0
		for ; j < n; j++ {
			c := t[i+j]
			if 'A' <= c && c <= 'Z' {
				c += 'a' - 'A'
			}
			if c != sub[j] {
				break
			}
		}
		if j == n {
			return true
		}
	}
	return false
}

// isBodyNoticeLine:正文里这一行是不是源塞进来的声明(App 显示时会删掉的那一面)。见 09 章决策 353。
func isBodyNoticeLine(text string) bool {
	return lyricNoticeMatches(text, false)
}

// lyricNoticeMatches:这一行是不是 translation(true)/ body(false)那一面的声明。比较前去掉首尾空白,
// 有几条规则锚在整行上。
func lyricNoticeMatches(text string, translation bool) bool {
	t := strings.TrimSpace(text)
	for i := range compiledLyricNotices {
		n := &compiledLyricNotices[i]
		if (translation && n.translation) || (!translation && n.body) {
			if n.mayMatch(t) && n.re.MatchString(t) {
				return true
			}
		}
	}
	return false
}
