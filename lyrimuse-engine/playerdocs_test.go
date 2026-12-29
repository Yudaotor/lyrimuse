package main

import (
	"os"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"testing"
)

// 对外文档里列着支持哪些播放器、一共几个(docs/features/16 第 7 节):三份 README、llms.txt、对比页。接新播放器时
// 这几处最容易漏,KKBOX 接入时对比页就整个没改。播放器和它们在各语言里的名字从 shared/players.json 和
// Localizable.xcstrings 取,跟 App 里显示的是同一份。
//
// 跟歌词源那条(TestDocsSourceCountMatchesSourceCount)一样,数量不找固定句子:扫出每一处「数字 + 播放器」,要求
// 都是现在的数量;「其它 N 个」是不用「自动化」权限的那几家(这几份 README 里「其它 / other + 数字」只这么用)。
// 完整名单只核引导向导那一句:三份 README 都在那里把全部播放器列了一遍。
func TestDocsListEveryPlayer(t *testing.T) {
	type player struct {
		ID          string            `json:"id"`
		DisplayName map[string]string `json:"displayName"`
		Automation  *bool             `json:"needsAutomationPermission"`
	}
	var spec struct {
		Players []player `json:"players"`
	}
	readJSON(t, "../shared/players.json", &spec)
	var catalog struct {
		Strings map[string]struct {
			Localizations map[string]struct {
				StringUnit struct {
					Value string `json:"value"`
				} `json:"stringUnit"`
			} `json:"localizations"`
		} `json:"strings"`
	}
	readJSON(t, "../lyrimuse/Localization/Localizable.xcstrings", &catalog)

	// 各语言的名字:literal 原样;l10n 的键就是简体,英文、繁体取 xcstrings 里的译文。
	var en, zhHans, zhHant []string
	// 功能清单里别的语言也按 App 在那种语言下显示的名字核(「Apple 播客」日文写 Apple Podcast,韩文写 Apple 팟캐스트)。
	featureNames := func(lang string) (names []string) {
		for _, p := range spec.Players {
			name := p.DisplayName["literal"]
			if key := p.DisplayName["l10n"]; key != "" {
				name = catalog.Strings[key].Localizations[lang].StringUnit.Value
			}
			if p.ID != playerAuto {
				names = append(names, name)
			}
		}
		return names
	}
	automation := 0
	for _, p := range spec.Players {
		if p.ID == playerAuto {
			continue
		}
		if p.Automation != nil && *p.Automation {
			automation++
		}
		if name := p.DisplayName["literal"]; name != "" {
			en, zhHans, zhHant = append(en, name), append(zhHans, name), append(zhHant, name)
			continue
		}
		key := p.DisplayName["l10n"]
		tr := catalog.Strings[key].Localizations
		if tr["en"].StringUnit.Value == "" || tr["zh-Hant"].StringUnit.Value == "" {
			t.Fatalf("%s 的名字 %q 在 Localizable.xcstrings 里缺英文或繁体译文", p.ID, key)
		}
		en, zhHans, zhHant = append(en, tr["en"].StringUnit.Value), append(zhHans, key), append(zhHant, tr["zh-Hant"].StringUnit.Value)
	}
	n := len(en)
	if n == 0 {
		t.Fatal("shared/players.json 里一个播放器都没读出来")
	}
	enWords := []string{"zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
		"eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty",
		"twenty-one", "twenty-two", "twenty-three", "twenty-four", "twenty-five", "twenty-six", "twenty-seven", "twenty-eight",
		"twenty-nine", "thirty", "thirty-one", "thirty-two", "thirty-three", "thirty-four", "thirty-five"}
	zhDigits := []string{"零", "一", "二", "三", "四", "五", "六", "七", "八", "九", "十",
		"十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十",
		"二十一", "二十二", "二十三", "二十四", "二十五", "二十六", "二十七", "二十八", "二十九", "三十",
		"三十一", "三十二", "三十三", "三十四", "三十五"}
	if n >= len(enWords) || n >= len(zhDigits) {
		t.Fatalf("播放器数量是 %d,没有对应的中英数字——请在两张表里补上再跑这个测试", n)
	}
	esWords := []string{"cero", "uno", "dos", "tres", "cuatro", "cinco", "seis", "siete", "ocho", "nueve", "diez",
		"once", "doce", "trece", "catorce", "quince", "dieciséis", "diecisiete", "dieciocho", "diecinueve", "veinte",
		"veintiuno", "veintidós", "veintitrés", "veinticuatro", "veinticinco", "veintiséis", "veintisiete", "veintiocho",
		"veintinueve", "treinta", "treinta y uno", "treinta y dos", "treinta y tres", "treinta y cuatro", "treinta y cinco"}
	if n >= len(esWords) {
		t.Fatalf("播放器数量是 %d,西语数字表不够——请补上再跑这个测试", n)
	}
	// 写法长的排前面:alternation 取最左那个能配上的,「twenty」排在「twenty-one」前面会只吃掉前半截。
	wordsNum := func(words []string) string {
		alts := append([]string(nil), words...)
		sort.SliceStable(alts, func(i, j int) bool { return len(alts[i]) > len(alts[j]) })
		return "(" + strings.Join(alts, "|") + `|\d+)`
	}
	esNum := wordsNum(esWords[2:])
	enNum := wordsNum(enWords[1:])
	zhNum := `([一二三四五六七八九十]+|\d+)`

	readmes := []struct {
		path           string
		count, others  *regexp.Regexp
		wizard, orAuto string
		sep            string
		names          []string
		word           func(int) string
	}{
		{"../README.md", regexp.MustCompile(`(?i)\b` + enNum + ` players\b`), regexp.MustCompile(`(?i)\bother ` + enNum + `\b`),
			"picking a player (", ", or ", ", ", en, func(i int) string { return enWords[i] }},
		{"../README.zh-CN.md", regexp.MustCompile(zhNum + `[款个]播放器`), regexp.MustCompile(`其[它他]` + zhNum + `个`),
			"选一个播放器（", "，或者", "、", zhHans, func(i int) string { return zhDigits[i] }},
		{"../README.zh-Hant.md", regexp.MustCompile(zhNum + `[款個]播放器`), regexp.MustCompile(`其[它他]` + zhNum + `個`),
			"選播放器（", "，或者", "、", zhHant, func(i int) string { return zhDigits[i] }},
	}
	for _, r := range readmes {
		text := readText(t, r.path)
		// 数量。中文单独一个「一」是「选一个播放器」这类,不是在报数量(字符集里得留着「一」,不然「十一」认不出来)。
		for _, check := range []struct {
			re   *regexp.Regexp
			want int
			what string
			min  int
		}{
			{r.count, n, "播放器数量", 2},
			{r.others, n - automation, "不用「自动化」权限的播放器数量", 1},
		} {
			found := 0
			for _, m := range check.re.FindAllStringSubmatch(text, -1) {
				if m[1] == "一" {
					continue
				}
				found++
				if got := strings.ToLower(m[1]); got != r.word(check.want) && got != strconv.Itoa(check.want) {
					t.Errorf("%s 里的 %q 写的是 %s,%s是 %d——这处的数字要跟着改", r.path, m[0], m[1], check.what, check.want)
				}
			}
			if found < check.min {
				t.Errorf("%s 里只认出 %d 处写着%s的地方(至少该有 %d 处)——措辞改得认不出来了,调这里的正则", r.path, found, check.what, check.min)
			}
		}
		// 引导向导那一句的完整名单:「(甲、乙、…,或者自动识别)」。
		start := strings.Index(text, r.wizard)
		if start < 0 {
			t.Errorf("%s 里没找到引导向导那一句(%q)——措辞改了就跟着改这里", r.path, r.wizard)
			continue
		}
		list, _, ok := strings.Cut(text[start+len(r.wizard):], r.orAuto)
		if !ok || strings.Contains(list, "\n") {
			t.Errorf("%s 引导向导那一句的名单没以 %q 收尾", r.path, r.orAuto)
			continue
		}
		if listed := strings.Split(list, r.sep); !sameNames(listed, r.names) {
			t.Errorf("%s 引导向导那一句列的是 %v,播放器是 %v", r.path, listed, r.names)
		}
	}

	// 日文、韩文、西语、法语、德语、意大利语、巴西葡语、越南语、俄语、乌克兰语、泰语、土耳其语、印地语、印尼语 README 只核两个数量(播放器总数、不用「自动化」权限的个数);向导那一句的名单以英文、中文 README 为准。
	// 日文的「残りの10のプレーヤー」是后一个数,总数的正则不收前面紧挨「の」的数字;越南语「10 trình phát còn lại」同理,总数的正则不收后面跟着 còn 的。Go 正则的 \b 只认 ASCII,西里尔字母后面不写 \b;俄语、乌克兰语只认词干,21、31 这类数后面跟单数(「21 плеер」)。
	for _, r := range []struct {
		path          string
		count, others *regexp.Regexp
	}{
		{"../README.ja.md", regexp.MustCompile(`(?:^|[^の\d])(\d+)のプレーヤー`), regexp.MustCompile(`残りの(\d+)の`)},
		{"../README.ko.md", regexp.MustCompile(`(\d+)개 플레이어`), regexp.MustCompile(`나머지 (\d+)개`)},
		{"../README.es.md", regexp.MustCompile(`(?i)\b` + esNum + ` reproductores\b`), regexp.MustCompile(`(?i)\botros ` + esNum + ` no\b`)},
		{"../README.fr.md", regexp.MustCompile(`\b(\d+) lecteurs\b`), regexp.MustCompile(`(?i)\bles (\d+) autres\b`)},
		{"../README.de.md", regexp.MustCompile(`\b(\d+) Player\b`), regexp.MustCompile(`(?i)\bdie übrigen (\d+)\b`)},
		{"../README.it.md", regexp.MustCompile(`\b(\d+) player\b`), regexp.MustCompile(`(?i)\bgli altri (\d+)\b`)},
		{"../README.pt-BR.md", regexp.MustCompile(`\b(\d+) players\b`), regexp.MustCompile(`(?i)\bos outros (\d+)\b`)},
		{"../README.vi.md", regexp.MustCompile(`\b(\d+) trình phát(?:$|[^ ]| [^c]| c[^ò])`), regexp.MustCompile(`\b(\d+) trình phát còn lại`)},
		{"../README.ru.md", regexp.MustCompile(`\b(\d+) плеер`), regexp.MustCompile(`(?i)остальные (\d+)\b`)},
		{"../README.uk.md", regexp.MustCompile(`\b(\d+) програвач`), regexp.MustCompile(`(?i)інші (\d+)\b`)},
		{"../README.th.md", regexp.MustCompile(`เครื่องเล่น (\d+) ตัว`), regexp.MustCompile(`เครื่องเล่นอีก (\d+) ตัว`)},
		{"../README.tr.md", regexp.MustCompile(`(?i)\btoplam (\d+) çalar`), regexp.MustCompile(`(?i)\bkalan (\d+) çalar`)},
		{"../README.hi.md", regexp.MustCompile(`कुल (\d+) प्लेयर`), regexp.MustCompile(`शेष (\d+) प्लेयर`)},
		{"../README.id.md", regexp.MustCompile(`\b(\d+) pemutar\b`), regexp.MustCompile(`\b(\d+) sisanya\b`)},
	} {
		text := readText(t, r.path)
		for _, check := range []struct {
			re   *regexp.Regexp
			want int
			what string
		}{
			{r.count, n, "播放器数量"},
			{r.others, n - automation, "不用「自动化」权限的播放器数量"},
		} {
			matches := check.re.FindAllStringSubmatch(text, -1)
			if len(matches) == 0 {
				t.Errorf("%s 里认不出写着%s的地方——措辞改了就调这里的正则", r.path, check.what)
			}
			for _, m := range matches {
				if got := strings.ToLower(m[1]); got != strconv.Itoa(check.want) && got != esWords[check.want] {
					t.Errorf("%s 里的 %q 写的是 %s,%s是 %d——这处的数字要跟着改", r.path, m[0], m[1], check.what, check.want)
				}
			}
		}
	}

	// 功能清单:三种语言写在 shared/feature-list.json 一份里(docs/feature-list*.md 由它生成),每种写法各核一遍数量。
	featureList := readText(t, "../shared/feature-list.json")
	for _, r := range readmes {
		found := 0
		for _, m := range r.count.FindAllStringSubmatch(featureList, -1) {
			if m[1] == "一" {
				continue
			}
			found++
			if got := strings.ToLower(m[1]); got != r.word(n) && got != strconv.Itoa(n) {
				t.Errorf("shared/feature-list.json 里的 %q 写的是 %s,播放器数量是 %d——改完再跑 scripts/gen-feature-list.py", m[0], m[1], n)
			}
		}
		if found == 0 {
			t.Errorf("shared/feature-list.json 里认不出写着播放器数量的地方(按 %s 那种写法)——措辞改了就调这里的正则", r.path)
		}
	}

	// 列名字的几处(功能清单说明、常见问题、llms.txt、对比页)把「酷狗音乐」写成「酷狗」,名字尾巴上的「音乐 / Music」可以省。
	mentions := func(text, name string) bool {
		short := strings.TrimSpace(strings.TrimSuffix(strings.TrimSuffix(name, " Music"), "音乐"))
		return strings.Contains(text, name) || strings.Contains(text, short)
	}

	// 功能清单「播放器」那一条:16 种语言的标题各写对数量,说明各列全每个播放器(名字用 App 在那种语言下显示的)。
	// 上面按正则扫数量只认得出中英文写法,别的语言标题写旧数、说明少列一个都不报。
	itWords := []string{"zero", "uno", "due", "tre", "quattro", "cinque", "sei", "sette", "otto", "nove", "dieci",
		"undici", "dodici", "tredici", "quattordici", "quindici", "sedici", "diciassette", "diciotto", "diciannove", "venti",
		"ventuno", "ventidue", "ventitré", "ventiquattro", "venticinque", "ventisei", "ventisette", "ventotto", "ventinove", "trenta",
		"trentuno", "trentadue", "trentatré", "trentaquattro", "trentacinque"}
	ptWords := []string{"zero", "um", "dois", "três", "quatro", "cinco", "seis", "sete", "oito", "nove", "dez",
		"onze", "doze", "treze", "catorze", "quinze", "dezesseis", "dezessete", "dezoito", "dezenove", "vinte",
		"vinte e um", "vinte e dois", "vinte e três", "vinte e quatro", "vinte e cinco", "vinte e seis", "vinte e sete",
		"vinte e oito", "vinte e nove", "trinta",
		"trinta e um", "trinta e dois", "trinta e três", "trinta e quatro", "trinta e cinco"}
	if n >= len(itWords) || n >= len(ptWords) {
		t.Fatalf("播放器数量是 %d,意大利语 / 葡语数字表不够——请补上再跑这个测试", n)
	}
	var features struct {
		Sections []struct {
			Features []struct {
				ID    string            `json:"id"`
				Title map[string]string `json:"title"`
				Desc  map[string]string `json:"desc"`
			} `json:"features"`
		} `json:"sections"`
	}
	readJSON(t, "../shared/feature-list.json", &features)
	checkedPlayers := false
	for _, section := range features.Sections {
		for _, f := range section.Features {
			if f.ID != "players" || len(f.Desc) == 0 {
				continue
			}
			checkedPlayers = true
			for lang, title := range f.Title {
				want := []string{strconv.Itoa(n)}
				switch lang {
				case "en":
					want = append(want, enWords[n])
				case "zh-Hans", "zh-Hant":
					want = append(want, zhDigits[n])
				case "es":
					want = append(want, esWords[n])
				case "it":
					want = append(want, itWords[n])
				case "pt-BR":
					want = append(want, ptWords[n])
				}
				hit := false
				for _, w := range want {
					hit = hit || strings.Contains(strings.ToLower(title), w)
				}
				if !hit {
					t.Errorf("shared/feature-list.json「播放器」那一条的 %s 标题 %q 没写 %d 个播放器(认 %v)", lang, title, n, want)
				}
			}
			for lang, desc := range f.Desc {
				names := featureNames(lang)
				if lang == "zh-Hans" {
					names = zhHans
				}
				for _, name := range names {
					if name == "" || !mentions(desc, name) {
						t.Errorf("shared/feature-list.json「播放器」那一条的 %s 说明没列 %s", lang, name)
					}
				}
			}
		}
	}
	if !checkedPlayers {
		t.Error("shared/feature-list.json 里没找到 id 为 players、带说明的那一条——结构改了就跟着改这里")
	}

	// 三份 README 常见问题「只支持 Apple Music 吗」那一问:问句加答句要把每个播放器都点到名。
	faqs := []struct {
		path, answer string
		names        []string
	}{
		{"../README.md", "All of those, plus ", en},
		{"../README.zh-CN.md", "都能用，另外还有", zhHans},
		{"../README.zh-Hant.md", "都能用，另外還有", zhHant},
	}
	for _, f := range faqs {
		faqLines := strings.Split(readText(t, f.path), "\n")
		found := false
		for i, line := range faqLines {
			if i == 0 || !strings.HasPrefix(line, f.answer) {
				continue
			}
			found = true
			text := faqLines[i-1] + "\n" + line
			for _, name := range f.names {
				if !mentions(text, name) {
					t.Errorf("%s 常见问题里列支持哪些播放器的那一问没有 %s", f.path, name)
				}
			}
		}
		if !found {
			t.Errorf("%s 里没找到以 %q 开头的常见问题答句——措辞改了就跟着改这里", f.path, f.answer)
		}
	}

	// llms.txt 的简介行、对比页「支持的播放器」那一行。
	lines := []struct {
		path, prefix string
		names        []string
	}{
		{"../llms.txt", "> ", en},
		{"../docs/lyrics-apps-comparison.md", "| Players |", en},
		{"../docs/lyrics-apps-comparison.zh-CN.md", "| 支持的播放器 |", zhHans},
	}
	for _, l := range lines {
		var line string
		for _, s := range strings.Split(readText(t, l.path), "\n") {
			if strings.HasPrefix(s, l.prefix) {
				line = s
				break
			}
		}
		if line == "" {
			t.Errorf("%s 里没找到以 %q 开头的那一行——措辞改了就跟着改这里", l.path, l.prefix)
			continue
		}
		if cells := strings.Split(line, "|"); strings.HasPrefix(l.prefix, "|") && len(cells) > 2 {
			line = cells[2] // 表格只看 Lyrimuse 那一格,别的 App 那几格也会写到 Spotify、Apple Music
		}
		for _, name := range l.names {
			if !mentions(line, name) {
				t.Errorf("%s 列支持的播放器那一行没有 %s", l.path, name)
			}
		}
	}
}

func readText(t *testing.T, path string) string {
	t.Helper()
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("读不到 %s: %v", path, err)
	}
	return string(raw)
}

// sameNames:两份名单是同一批名字(顺序不论)。
func sameNames(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	seen := map[string]int{}
	for _, s := range a {
		seen[strings.TrimSpace(s)]++
	}
	for _, s := range b {
		if seen[s]--; seen[s] < 0 {
			return false
		}
	}
	return true
}
