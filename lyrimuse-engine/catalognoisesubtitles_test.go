package main

import (
	"encoding/json"
	"os"
	"reflect"
	"regexp"
	"sort"
	"testing"
)

// 目录学噪音副题:这边按它决定收听记到 Last.fm 的哪一条,App(PlayCountVariants.isCatalogNoiseSubtitle)按它算「第 N 次听」时
// 把哪几种写法合在一起,两边漂开数就对不上。共用样例两边一起跑。
func TestCatalogNoiseSubtitlesMatchSharedSamples(t *testing.T) {
	raw, err := os.ReadFile("../shared/testdata/catalog-noise-subtitles.json")
	if err != nil {
		t.Fatal(err)
	}
	var s struct {
		Noise    []string    `json:"noise"`
		NotNoise []string    `json:"not_noise"`
		Stripped [][2]string `json:"film_tail_stripped"`
		Kept     []string    `json:"film_tail_kept"`

		BracketCredits [][2]string `json:"bracket_credit_stripped"`
		BracketKept    []string    `json:"bracket_kept"`
	}
	if err := json.Unmarshal(raw, &s); err != nil || len(s.Noise) < 10 || len(s.NotNoise) < 10 ||
		len(s.Stripped) < 10 || len(s.Kept) < 10 || len(s.BracketCredits) < 5 || len(s.BracketKept) < 5 {
		t.Fatalf("读不出共用样例: %v", err)
	}
	for _, sub := range s.Noise {
		if !isCatalogNoiseSubtitle(sub) {
			t.Errorf("%q 是噪音,该剥掉", sub)
		}
	}
	for _, sub := range s.NotNoise {
		if isCatalogNoiseSubtitle(sub) {
			t.Errorf("%q 不是噪音,该留着", sub)
		}
	}
	for _, c := range append(s.BracketCredits, s.Stripped...) {
		if got := songStripTitleNoise(c[0]); got != c[1] {
			t.Errorf("songStripTitleNoise(%q) = %q,该是 %q", c[0], got, c[1])
		}
	}
	for _, title := range s.BracketKept {
		if got := songStripTitleNoise(title); got != title {
			t.Errorf("songStripTitleNoise(%q) = %q,方括号里不是客串署名的该留着", title, got)
		}
	}
	for _, title := range s.Kept {
		if got := songStripTitleNoise(title); got != title {
			t.Errorf("songStripTitleNoise(%q) = %q,影视出处该留着", title, got)
		}
		if got, stripped := stripReleaseTail(title); stripped {
			t.Errorf("stripReleaseTail(%q) = %q,影视出处该留着", title, got)
		}
	}
}

// `(with …)` 后面不是人的头词:两边是同一张表(App 侧 PlayCountVariants.nonCreditHeadWords),逐词对账。
func TestCatalogNonCreditHeadWordsMatchTheApp(t *testing.T) {
	src, err := os.ReadFile("../lyrimuse/Sources/LyrimuseCore/Lyrics/HanScript.swift")
	if err != nil {
		t.Fatal(err)
	}
	block := regexp.MustCompile(`(?s)static let nonCreditHeadWords: Set<String> = \[(.*?)\]`).FindSubmatch(src)
	if block == nil {
		t.Fatal("HanScript.swift 里找不到 nonCreditHeadWords(改名了?同步更新这个测试)")
	}
	var swift, goSide []string
	for _, m := range regexp.MustCompile(`"([^"]+)"`).FindAllSubmatch(block[1], -1) {
		swift = append(swift, string(m[1]))
	}
	for w := range catalogNonCreditHeadWords {
		goSide = append(goSide, w)
	}
	sort.Strings(swift)
	sort.Strings(goSide)
	if len(swift) == 0 || !reflect.DeepEqual(swift, goSide) {
		t.Fatalf("两边的头词表不一致:\n Swift %v\n Go    %v", swift, goSide)
	}
}

// 影视出处的词表、版本词和通用曲名表两边各写一份(App 侧 PlayCountVariants),逐词对账。
func TestFilmSourceTablesMatchTheApp(t *testing.T) {
	src, err := os.ReadFile("../lyrimuse/Sources/LyrimuseCore/Lyrics/HanScript.swift")
	if err != nil {
		t.Fatal(err)
	}
	block := regexp.MustCompile(`(?s)static let genericCueTitleWords: Set<String> = \[(.*?)\n    \]`).FindSubmatch(src)
	if block == nil {
		t.Fatal("HanScript.swift 里找不到 genericCueTitleWords(改名了?同步更新这个测试)")
	}
	var swift, goSide []string
	for _, m := range regexp.MustCompile(`"([^"]+)"`).FindAllSubmatch(block[1], -1) {
		swift = append(swift, string(m[1]))
	}
	for w := range genericCueTitleWords {
		goSide = append(goSide, w)
	}
	sort.Strings(swift)
	sort.Strings(goSide)
	if !reflect.DeepEqual(swift, goSide) {
		t.Errorf("两边的通用曲名表不一致:\n Swift %v\n Go    %v", swift, goSide)
	}
	versionWords := regexp.MustCompile(`\(([a-z|]+)\)`).FindStringSubmatch(releaseTailVersionRe.String())[1]
	for name, want := range map[string]string{"filmSourceWords": filmSourceWords, "releaseTailVersionWords": versionWords,
		"cjkFilmQuotes": cjkFilmQuotes, "cjkFilmKindWords": cjkFilmKindWords, "cjkFilmQualifierWords": cjkFilmQualifierWords,
		"cjkFilmRoleWords": cjkFilmRoleWords, "cjkFilmVersionWords": cjkFilmVersionWords, "cjkGenericCuePattern": cjkGenericCuePattern} {
		m := regexp.MustCompile(`static let ` + name + ` = #"(.+)"#`).FindSubmatch(src)
		if m == nil || string(m[1]) != want {
			t.Errorf("%s 两边不一致:Swift %q,Go %q", name, m, want)
		}
	}
}
