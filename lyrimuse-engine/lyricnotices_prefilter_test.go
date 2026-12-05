package main

import (
	"encoding/json"
	"io/fs"
	"math/rand"
	"os"
	"path/filepath"
	"regexp"
	"regexp/syntax"
	"strings"
	"testing"
	"unicode"
)

// lyricNoticeMatchesReference:不做字面量粗筛、每条都跑正则的判定,粗筛版必须跟它逐行一致。
func lyricNoticeMatchesReference(text string, translation bool) bool {
	t := strings.TrimSpace(text)
	for _, n := range compiledLyricNotices {
		if (translation && n.translation) || (!translation && n.body) {
			if n.re.MatchString(t) {
				return true
			}
		}
	}
	return false
}

var noticeLRCTagPrefix = regexp.MustCompile(`^(\[[^\]]*\])+`)

// noticeCorpusLines:金标样本里的全部字符串按行拆开,每行连同去掉行首 [..] 标签后的那份。
func noticeCorpusLines(t testing.TB, root string) []string {
	t.Helper()
	var out []string
	var walk func(v any)
	walk = func(v any) {
		switch x := v.(type) {
		case string:
			for _, line := range strings.Split(x, "\n") {
				out = append(out, line)
				if s := noticeLRCTagPrefix.ReplaceAllString(line, ""); s != line {
					out = append(out, s)
				}
			}
		case []any:
			for _, e := range x {
				walk(e)
			}
		case map[string]any:
			for _, e := range x {
				walk(e)
			}
		}
	}
	err := filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || !strings.HasSuffix(p, ".json") {
			return err
		}
		b, err := os.ReadFile(p)
		if err != nil {
			return err
		}
		var v any
		if json.Unmarshal(b, &v) == nil {
			walk(v)
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	return out
}

// noticeSampleMatch 按语法树随机造一句能命中(或差一点命中)这条正则的串:不分大小写的字面量从整条大小写轨道里挑
// (含 U+212A、U+017F),字符类从各段里挑,重复次数在下限上下浮动。
func noticeSampleMatch(r *rand.Rand, re *syntax.Regexp, b *strings.Builder) {
	pick := func(rs []rune) {
		i := 2 * r.Intn(len(rs)/2)
		lo, hi := rs[i], rs[i+1]
		if hi-lo > 0x3000 {
			hi = lo + 0x3000
		}
		b.WriteRune(lo + rune(r.Intn(int(hi-lo)+1)))
	}
	switch re.Op {
	case syntax.OpLiteral:
		for _, c := range re.Rune {
			if re.Flags&syntax.FoldCase != 0 {
				orbit := []rune{c}
				for f := unicode.SimpleFold(c); f != c; f = unicode.SimpleFold(f) {
					orbit = append(orbit, f)
				}
				c = orbit[r.Intn(len(orbit))]
			}
			if r.Intn(40) == 0 {
				continue
			}
			b.WriteRune(c)
		}
	case syntax.OpCharClass:
		if len(re.Rune) > 0 {
			pick(re.Rune)
		}
	case syntax.OpAnyChar, syntax.OpAnyCharNotNL:
		pick([]rune{'a', 'z', '0', '9', 0x4e00, 0x9fff, ' ', '.', 'K', 'K', 0x212A, 0x212A, 0x17F, 0x17F})
	case syntax.OpCapture:
		noticeSampleMatch(r, re.Sub[0], b)
	case syntax.OpConcat:
		for _, s := range re.Sub {
			noticeSampleMatch(r, s, b)
		}
	case syntax.OpAlternate:
		noticeSampleMatch(r, re.Sub[r.Intn(len(re.Sub))], b)
	case syntax.OpStar, syntax.OpPlus, syntax.OpQuest, syntax.OpRepeat:
		lo, hi := 0, 3
		switch re.Op {
		case syntax.OpPlus:
			lo = 1
		case syntax.OpQuest:
			hi = 1
		case syntax.OpRepeat:
			lo, hi = re.Min, re.Max
			if hi < 0 {
				hi = lo + 3
			}
		}
		n := lo + r.Intn(hi-lo+1)
		if r.Intn(20) == 0 {
			n++
		}
		for i := 0; i < n; i++ {
			noticeSampleMatch(r, re.Sub[0], b)
		}
	}
}

// 粗筛只许省掉跑正则,不许改结果:金标样本的每一行、规则例句及其变体、按每条规则语法树随机造的近似命中串,
// 两面(译文 / 正文)的判定都要跟逐条跑正则的参照一致。
func TestLyricNoticeMatchesEqualsReference(t *testing.T) {
	var lines []string
	lines = append(lines, noticeCorpusLines(t, "testdata/lyricsgolden")...)
	if len(lines) < 1000 {
		t.Fatalf("金标样本只拆出 %d 行,目录不对", len(lines))
	}
	for _, ex := range lyricNoticeExamples {
		s := ex.text
		lines = append(lines, s, strings.ToUpper(s), strings.ToLower(s), "  "+s+"\t", s+s,
			strings.NewReplacer("s", "ſ", "S", "ſ", "k", "K", "K", "K").Replace(s),
			"\xff"+s, s[:len(s)/2], s[len(s)/2:])
	}
	r := rand.New(rand.NewSource(1))
	pads := []string{"", "", " ", "我们", "Ab", "。", "\xff", "K", "ſ"}
	for _, n := range compiledLyricNotices {
		re, err := syntax.Parse(n.re.String(), syntax.Perl)
		if err != nil {
			t.Fatal(err)
		}
		re = re.Simplify()
		for i := 0; i < 1500; i++ {
			var b strings.Builder
			b.WriteString(pads[r.Intn(len(pads))])
			noticeSampleMatch(r, re, &b)
			b.WriteString(pads[r.Intn(len(pads))])
			lines = append(lines, b.String())
		}
	}
	hits := map[bool]int{}
	seen := make(map[string]bool, len(lines))
	for _, s := range lines {
		if seen[s] {
			continue
		}
		seen[s] = true
		for _, tr := range []bool{false, true} {
			want := lyricNoticeMatchesReference(s, tr)
			if got := lyricNoticeMatches(s, tr); got != want {
				t.Errorf("lyricNoticeMatches(%q, %v) = %v,逐条跑正则是 %v", s, tr, got, want)
			}
			if want {
				hits[tr]++
			}
		}
	}
	// 随机串要真能命中不少,否则这批对拍只验了「都不命中」。
	if hits[false] < 5000 || hits[true] < 500 {
		t.Errorf("命中太少,随机串造得不像:正文 %d、译文 %d(共 %d 行)", hits[false], hits[true], len(seen))
	}
}

// 每条现有规则都要提取得到粗筛字面量,提取不到的规则每行都跑正则,性能悄悄退回去。
func TestLyricNoticeRulesHavePrefilter(t *testing.T) {
	for _, n := range compiledLyricNotices {
		if n.need == nil {
			t.Errorf("规则 %s 没提取到必含字面量,每行都要跑正则", n.id)
		}
	}
}

func TestNoticeRequiredLiterals(t *testing.T) {
	cases := []struct {
		expr string
		want []noticeLiteral // nil = 提取不到
	}{
		{"abc", []noticeLiteral{{"abc", false}}},
		{"(?i)ABC", []noticeLiteral{{"abc", true}}},
		{"(?i)desk", []noticeLiteral{{"de", true}}},      // k 的轨道有 U+212A
		{"(?i)rights", []noticeLiteral{{"right", true}}}, // s 的轨道有 U+017F
		{"(?i)Éa", []noticeLiteral{{"a", true}}},         // É 的轨道不在 ASCII
		{"(?i)著作", []noticeLiteral{{"著作", false}}},
		{"x?", nil},
		{"x*", nil},
		{"a|b*", nil},
		{".+", nil},
		{"^$", nil},
		{"ab|cd", []noticeLiteral{{"ab", false}, {"cd", false}}},
		{"(?:ab){2,3}", []noticeLiteral{{"ab", false}}},
		{"(?:ab){0,3}c", []noticeLiteral{{"c", false}}},
		{"a.*bcd", []noticeLiteral{{"bcd", false}}},
	}
	for _, c := range cases {
		got := noticeRequiredLiterals(c.expr)
		if len(got) != len(c.want) || (got == nil) != (c.want == nil) {
			t.Errorf("%q: got %+v, want %+v", c.expr, got, c.want)
			continue
		}
		for i := range got {
			if got[i] != c.want[i] {
				t.Errorf("%q: got %+v, want %+v", c.expr, got, c.want)
				break
			}
		}
	}
}
