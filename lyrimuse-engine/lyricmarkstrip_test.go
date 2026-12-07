package main

import (
	"encoding/json"
	"io/fs"
	"math/rand"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// isCreditLineReference / isCreditLineWithSpeakersReference / isRelaxedCreditLineReference / isCreditTableLineReference:
// 不做冒号预筛的原样判定,带预筛的那几份必须跟它们逐行一致。改正式那份的判据时这里同步改。
func isCreditLineReference(text string) bool {
	text = normalizeHanCompat(text)
	return creditLineRe.MatchString(text) || genericHanCreditLineRe.MatchString(text)
}

func isCreditLineWithSpeakersReference(text string, speakers map[string]bool) bool {
	if len(speakers) > 0 {
		if label, _, ok := lyricSplitLabel(text); ok && speakers[label] {
			return false
		}
	}
	return isCreditLineReference(text)
}

func isRelaxedCreditLineReference(text string, speakers map[string]bool) bool {
	text = normalizeHanCompat(text)
	if isCreditLineWithSpeakersReference(text, speakers) {
		return true
	}
	if len(speakers) > 0 {
		if label, _, ok := lyricSplitLabel(text); ok && speakers[label] {
			return false
		}
	}
	return spacedHanCreditLineRe.MatchString(text) || copyrightLabelRe.MatchString(text) ||
		bilingualCreditLabelRe.MatchString(text)
}

func isCreditTableLineReference(text string, speakers map[string]bool) bool {
	if isRelaxedCreditLineReference(text, speakers) {
		return true
	}
	text = normalizeHanCompat(text)
	if len(speakers) > 0 {
		if label, _, ok := lyricSplitLabel(text); ok && speakers[label] {
			return false
		}
	}
	return joinedHanCreditLabelRe.MatchString(text) || barCreditLabelRe.MatchString(text) || longHanCreditLabelRe.MatchString(text)
}

// goldenStrings:金标样本里的全部字符串原样(整份歌词不拆行)。
func goldenStrings(t testing.TB) []string {
	t.Helper()
	var out []string
	var walk func(v any)
	walk = func(v any) {
		switch x := v.(type) {
		case string:
			out = append(out, x)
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
	err := filepath.WalkDir("testdata/lyricsgolden", func(p string, d fs.DirEntry, err error) error {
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
	if len(out) < 1000 {
		t.Fatalf("金标样本只有 %d 个字符串,目录不对", len(out))
	}
	return out
}

// markStripRandom 从容易卡在边界上的字符里随机拼一串:括号、冒号、逗号、点、数字、竖线、全角冒号、汉字、兼容汉字、
// 空白、换行、非法字节,外加几段完整的时间戳 / 逐字标记 / 署名前缀。
func markStripRandom(r *rand.Rand) string {
	parts := []string{
		"[", "]", "(", ")", ":", "：", ",", ".", "|", "｜", " ", "\u3000", "\t", "\n", "\r",
		"0", "1", "2", "9", "12", "345", "1234", "a", "K", "中", "⼈", "兀", "\xff", "\xe4", "\xef\xbc",
		"[01:23.45]", "[1:23]", "[01:23:456]", "[01:23.4567]", "[123,456]", "(12,34,0)", "(12,34)", "(1,2,3,4)",
		"作词", "制作人", "人声", "OP", "Mastering Engineer", "作曲/编曲", "男", "&",
	}
	var b strings.Builder
	for n := r.Intn(12); n >= 0; n-- {
		b.WriteString(parts[r.Intn(len(parts))])
	}
	return b.String()
}

func TestLyricMarkStripEqualsRegex(t *testing.T) {
	docs := goldenStrings(t)
	seen := map[string]bool{}
	var inputs []string
	add := func(s string) {
		if !seen[s] {
			seen[s] = true
			inputs = append(inputs, s)
		}
	}
	for _, d := range docs {
		add(d)
		for _, line := range strings.Split(d, "\n") {
			add(line)
		}
	}
	// 各条正则量词的上下限和差一点的写法,每条再套几种前后缀。
	edges := []string{
		"[1:23]", "[12:34]", "[123:45]", "[:23]", "[1:2]", "[1:234]", "[12:34.]", "[12:34.5]", "[12:34.567]",
		"[12:34.5678]", "[12:34:5]", "[12:34,5]", "[12:34.5", "[[12:34]]", "[12:34][56:07.89]",
		"(1,2,3)", "(1,2)", "(1,2,3,4)", "(,2,3)", "(1,,3)", "(1,2,)", "(1,2,3", "((1,2,3))", "(1,)", "(,1)",
		"[1,2]", "[1,2", "[,2]", "[1,]", "[1,2,3]", "[12,345]abc",
		"[]", "[abc]", "[a", "a]", "[a(1,2)]", "(1,2)[x",
	}
	for _, e := range edges {
		for _, pre := range []string{"", "a", "[", "(", "中", "\xff"} {
			for _, suf := range []string{"", "b", "]", ")", "\n"} {
				add(pre + e + suf)
			}
		}
	}
	r := rand.New(rand.NewSource(1))
	for i := 0; i < 30000; i++ {
		add(markStripRandom(r))
	}
	changed := map[string]int{}
	check := func(name, s, got, want string) {
		if got != want {
			t.Fatalf("%s(%q) = %q, 正则给的是 %q", name, s, got, want)
		}
		if got != s {
			changed[name]++
		}
	}
	for _, s := range inputs {
		check("replaceLRCTimestamps", s, replaceLRCTimestamps(s, ""), lrcTimestampRe.ReplaceAllString(s, ""))
		check("replaceLRCTimestamps(空格)", s, replaceLRCTimestamps(s, " "), lrcTimestampRe.ReplaceAllString(s, " "))
		check("stripYRCWordTokens", s, stripYRCWordTokens(s), yrcWordTokenRe.ReplaceAllString(s, ""))
		check("stripYRCLineHead", s, stripYRCLineHead(s), yrcLineTimeRegex.ReplaceAllString(s, ""))
		check("replaceLyricTimingMarks", s, replaceLyricTimingMarks(s, " "), lyricTimingMarkRe.ReplaceAllString(s, " "))
	}
	for _, name := range []string{"replaceLRCTimestamps", "stripYRCWordTokens", "stripYRCLineHead", "replaceLyricTimingMarks"} {
		if changed[name] < 1000 {
			t.Errorf("%s 只改动了 %d 个样本,对拍没覆盖到真去掉标记的情形", name, changed[name])
		}
	}
	t.Logf("样本 %d,改动 %v", len(inputs), changed)
}

func TestCreditColonPrefilterEqualsReference(t *testing.T) {
	for from, to := range hanCompatTable {
		for _, r := range []rune{from, to} {
			if r == ':' || r == '：' || r == '|' || r == '｜' {
				t.Fatalf("hanCompatTable 里有 %q,冒号 / 竖线预筛前提不成立", r)
			}
		}
	}
	docs := goldenStrings(t)
	type sample struct {
		text     string
		speakers map[string]bool
	}
	var samples []sample
	plain := map[string]bool{}
	add := func(text string, speakers map[string]bool) {
		if speakers == nil {
			if plain[text] {
				return
			}
			plain[text] = true
		}
		samples = append(samples, sample{text, speakers})
	}
	for _, d := range docs {
		speakers := lyricSpeakerLabels(d)
		for _, line := range strings.Split(d, "\n") {
			text := strings.TrimSpace(lrcTimestampRe.ReplaceAllString(line, ""))
			add(line, nil)
			add(text, nil)
			if len(speakers) > 0 && hasLabelColon(text) {
				add(text, speakers)
			}
		}
	}
	for _, s := range []string{"作曲 Music｜甲", "錄音工程師 Recording Engineer|乙", "作曲｜甲", "人声 : 甲", "制作⼈：乙"} {
		add(s, nil)
	}
	r := rand.New(rand.NewSource(2))
	someSpeakers := map[string]bool{"男": true, "OP": true, "人声": true}
	for i := 0; i < 30000; i++ {
		s := markStripRandom(r)
		add(s, nil)
		add(s, someSpeakers)
	}
	hits := map[string]int{}
	barOnly := 0
	check := func(name string, s sample, got, want bool) {
		if got != want {
			t.Fatalf("%s(%q, %v) = %v, 不预筛的给 %v", name, s.text, s.speakers, got, want)
		}
		if want {
			hits[name]++
		}
	}
	for _, s := range samples {
		check("isCreditLine", s, isCreditLine(s.text), isCreditLineReference(s.text))
		check("isCreditLineWithSpeakers", s, isCreditLineWithSpeakers(s.text, s.speakers), isCreditLineWithSpeakersReference(s.text, s.speakers))
		check("isRelaxedCreditLine", s, isRelaxedCreditLine(s.text, s.speakers), isRelaxedCreditLineReference(s.text, s.speakers))
		check("isCreditTableLine", s, isCreditTableLine(s.text, s.speakers), isCreditTableLineReference(s.text, s.speakers))
		if !hasLabelColon(s.text) && isCreditTableLineReference(s.text, s.speakers) {
			barOnly++
		}
	}
	if barOnly < 2 {
		t.Errorf("没有冒号、靠竖线判成署名的样本只有 %d 个", barOnly)
	}
	for _, name := range []string{"isCreditLine", "isCreditLineWithSpeakers", "isRelaxedCreditLine", "isCreditTableLine"} {
		if hits[name] < 500 {
			t.Errorf("%s 只命中 %d 个样本,对拍没覆盖到判成署名的情形", name, hits[name])
		}
	}
	t.Logf("样本 %d,命中 %v", len(samples), hits)
}
