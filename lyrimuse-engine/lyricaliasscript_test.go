package main

import (
	"os"
	"strings"
	"testing"
)

func TestLyricAliasScriptUsable(t *testing.T) {
	for _, c := range []struct {
		alias, original string
		want            bool
	}{
		{"Taylur Swift", "Taylor Swift", true},
		{"Teýlor Swift", "Taylor Swift", true},
		{"テイラー・スウィフト", "Taylor Swift", true},
		{"泰勒·斯威夫特", "Taylor Swift", true},
		{"테일러 스위프트", "Taylor Swift", true},
		{"Jay Chou", "周杰伦", true},
		{"O(+>", "Prince", true},
		{"Тейлор Свифт", "Taylor Swift", false},
		{"Τέιλορ Σουίφτ", "Taylor Swift", false},
		{"Թեյլոր Սվիֆթ", "Taylor Swift", false},
		{"टेलर स्विफ्ट", "Taylor Swift", false},
		{"เทย์เลอร์ สวิฟต์", "Taylor Swift", false},
		// 原署名自己就是西里尔文:同文字的别名照收。
		{"Виктор Цой", "Кино", true},
		{"Kino", "Кино", true},
	} {
		if got := lyricAliasScriptUsable(c.alias, c.original); got != c.want {
			t.Errorf("lyricAliasScriptUsable(%q, %q) = %v, want %v", c.alias, c.original, got, c.want)
		}
	}
}

func TestOrderMBAliasesForRetry(t *testing.T) {
	got := orderMBAliasesForRetry([]string{
		"Dr. Taylor Alison Swift", "Taylur Swift", "Тейлор Свифт", "Teýlor Swift", "テイラー・スウィフト", "泰勒丝", "테일러 스위프트",
	}, "Taylor Swift")
	want := []string{"Dr. Taylor Alison Swift", "テイラー・スウィフト", "泰勒丝", "테일러 스위프트", "Taylur Swift", "Teýlor Swift"}
	if strings.Join(got, "|") != strings.Join(want, "|") {
		t.Fatalf("got %v\nwant %v", got, want)
	}
	// 第一个(主名)不管文字系统都留在最前。
	// (输入跟真实的一样不含原名自己,见 mbAliasCandidatesForRetry。)
	got = orderMBAliasesForRetry([]string{"Кино", "Виктор Цой"}, "Kino")
	if strings.Join(got, "|") != "Кино" {
		t.Fatalf("got %v", got)
	}
	if got := orderMBAliasesForRetry(nil, "x"); got != nil {
		t.Fatalf("空列表: %v", got)
	}
}

// 换了文字的别名一长串时,前 3 位不动,之后每种新文字先各放一个:东方神起的韩文名原来排第 7,补缺席源那几轮(上限 6)轮不到。
func TestOrderMBAliasesDiversifiesScripts(t *testing.T) {
	got := orderMBAliasesForRetry([]string{
		"DBSK", "TVXQ", "Tohoshinki", "Tong Vfeng Xien Qi", "东方神起 (TVXQ)", "東方神起 (THSK)", "동방신기", "동방신기 (DBSK)",
	}, "东方神起")
	want := []string{"DBSK", "TVXQ", "Tohoshinki", "동방신기", "동방신기 (DBSK)", "Tong Vfeng Xien Qi", "东方神起 (TVXQ)", "東方神起 (THSK)"}
	if strings.Join(got, "|") != strings.Join(want, "|") {
		t.Fatalf("got %v\nwant %v", got, want)
	}
	// 前 3 位照原顺序;后面先放没出现过的文字(片假名、韩文),拉丁拼法接在后面。
	got = orderMBAliasesForRetry([]string{
		"Chieh-Lun Chou", "Jay", "Jay Chou", "Jie-Luen Jou", "Jie-Lun Jhou", "ジェイ・チョウ", "주걸륜", "周董",
	}, "周杰伦")
	want = []string{"Chieh-Lun Chou", "Jay", "Jay Chou", "ジェイ・チョウ", "주걸륜", "Jie-Luen Jou", "Jie-Lun Jhou", "周董"}
	if strings.Join(got, "|") != strings.Join(want, "|") {
		t.Fatalf("got %v\nwant %v", got, want)
	}
	// 跟原署名同文字的不往前提。
	if got := diversifyAliasScripts([]string{"a", "b", "c", "Kino X", "Кино"}, "Kino"); strings.Join(got, "|") != "a|b|c|Кино|Kino X" {
		t.Fatalf("got %v", got)
	}
}

// 接线守卫:MusicBrainz 别名按文字系统过滤(第一个一律收);补缺席源的别名轮有上限。
func TestAliasRoundBudgetIsWired(t *testing.T) {
	for file, needles := range map[string][]string{
		"match.go": {"range orderMBAliasesForRetry(musicBrainzArtistAliases(ctx, artist), artist) {"},
		"enrich.go": {
			"for i, alt := range altIdentities {",
			"if !rescue && !romaRetry && i >= lyricAliasMissingMaxTries {",
		},
	} {
		data, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		for _, n := range needles {
			if !strings.Contains(string(data), n) {
				t.Errorf("%s 缺 %q", file, n)
			}
		}
	}
}

func TestMBAliasUnrelatedSpelling(t *testing.T) {
	for _, c := range []struct {
		alias, original string
		want            bool
	}{
		{"W.A. Mozart", "Michael Jackson", true},
		{"Joey Coco", "Prince", true},
		{"Paisley Park", "Prince", true},
		{"Jie-Luen Jou", "Jay Chou", true},
		// 拼法变体、缩写、带上原名的写法照收。
		{"Fairuz", "Fairouz", false},
		{"Pink", "P!nk", false},
		{"Lady Antebellum", "Lady A", false},
		{"WOOHYUN", "Nam Woo Hyun", false},
		{"Cekson 5", "Jackson 5", false},
		{"Džej Ramadanovski", "Dzej", false},
		{"Sam Harmonix", "Sam Pounds", false},
		{"DžejRamadanovski", "Dzej", false},
		{"Dzej", "DžejRamadanovski", false},
		// 只看拉丁字母对拉丁字母:换了文字的(周杰伦 → Jay Chou)不归它管。
		{"Jay Chou", "周杰伦", false},
		{"迈克尔·杰克逊", "Michael Jackson", false},
		{"O(+>", "Prince", true},
		{"Prince", "", false},
	} {
		if got := mbAliasUnrelatedSpelling(c.alias, c.original); got != c.want {
			t.Errorf("mbAliasUnrelatedSpelling(%q, %q) = %v, want %v", c.alias, c.original, got, c.want)
		}
	}
}

func TestRuneSimilarity(t *testing.T) {
	for _, c := range []struct {
		a, b string
		want float64
	}{
		{"", "", 1},
		{"pink", "pink", 1},
		{"pnk", "pink", 0.75},
		{"abc", "xyz", 0},
		{"fairouz", "fairuz", 1 - 1.0/7},
	} {
		if got := runeSimilarity(c.a, c.b); got < c.want-1e-9 || got > c.want+1e-9 {
			t.Errorf("runeSimilarity(%q, %q) = %v, want %v", c.a, c.b, got, c.want)
		}
	}
}

// 第一个之后跟原署名毫不相像的拉丁字母别名不进别名轮;第一个照旧一律收(主名跟本地署名不同时它就是主名)。
func TestOrderMBAliasesSkipsUnrelatedLatinAliases(t *testing.T) {
	for _, c := range []struct {
		aliases  []string
		original string
		want     []string
	}{
		{
			[]string{"Majkl Džekson", "W.A. Mozart", "Мајкл Џексон", "迈克尔·杰克逊"}, "Michael Jackson",
			[]string{"Majkl Džekson", "迈克尔·杰克逊"},
		},
		{
			[]string{"Alexander Nevermind", "Joey Coco", "O(+>", "Paisley Park"}, "Prince",
			[]string{"Alexander Nevermind"},
		},
		{
			[]string{"The Weeknd", "አቤል መኮንን ተስፋዬ", "ザ・ウィークエンド"}, "Abel Tesfaye",
			[]string{"The Weeknd", "ザ・ウィークエンド"},
		},
		{
			[]string{"Fairuz", "Feyruz", "Nouhad Haddad"}, "Fairouz",
			[]string{"Fairuz", "Feyruz"},
		},
	} {
		if got := orderMBAliasesForRetry(c.aliases, c.original); strings.Join(got, "|") != strings.Join(c.want, "|") {
			t.Errorf("orderMBAliasesForRetry(%v, %q) = %v, want %v", c.aliases, c.original, got, c.want)
		}
	}
}

// MusicBrainz 占位艺人([unknown])打头的列表整份不收;只是某个别名带方括号的照常。
func TestOrderMBAliasesSkipsPlaceholderArtist(t *testing.T) {
	if got := orderMBAliasesForRetry([]string{"[unknown]", "佚名", "未知", "Chorus"}, "Soundtrack"); got != nil {
		t.Fatalf("占位艺人的别名不该进别名轮, got %v", got)
	}
	if got := orderMBAliasesForRetry([]string{"Dunkelbunt", "[dunkelbunt]"}, "dunkelbunt live"); len(got) != 2 {
		t.Fatalf("只有后面的别名带方括号时照常, got %v", got)
	}
	for _, name := range []string{"[]", "[unknown", "unknown]", "Various Artists"} {
		if mbPlaceholderName(name) {
			t.Errorf("mbPlaceholderName(%q) = true", name)
		}
	}
}
