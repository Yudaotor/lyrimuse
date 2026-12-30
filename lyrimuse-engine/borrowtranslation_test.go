package main

import (
	"fmt"
	"os"
	"strings"
	"testing"
)

// 日文正文 n 行,时间戳从 startMs 起每行 4 秒;tr 为真时另给一份照这份时间戳写的中文译文。
func borrowJaLyrics(n, startMs int, tr bool) (string, string) {
	var lrc, trb strings.Builder
	for i := 0; i < n; i++ {
		ts := formatLRCTime(startMs + i*4000)
		lrc.WriteString(fmt.Sprintf("%s君の名前を呼んだ%d回目の夜\n", ts, i))
		if tr {
			trb.WriteString(fmt.Sprintf("%s第%d次呼唤你名字的夜晚\n", ts, i))
		}
	}
	return lrc.String(), trb.String()
}

func withTranslationTarget(t *testing.T, lang string) {
	saved := features()
	t.Cleanup(func() { setFeatures(saved) })
	setFeatures(featureFlags{LyricsTranslationLanguage: lang})
}

func TestBorrowedTranslationMovesOntoOwnStamps(t *testing.T) {
	own, _ := borrowJaLyrics(10, 10000, false)
	donor, donorTr := borrowJaLyrics(10, 10150, true)
	got, ok := borrowedTranslation(own, donor, donorTr)
	if !ok {
		t.Fatal("正文逐行相同,应借到译文")
	}
	lines := strings.Split(got, "\n")
	if len(lines) != 10 || lines[0] != formatLRCTime(10000)+"第0次呼唤你名字的夜晚" || lines[9] != formatLRCTime(46000)+"第9次呼唤你名字的夜晚" {
		t.Fatalf("译文要挂在这一份自己的时间戳下,得到:\n%s", got)
	}
}

func TestBorrowedTranslationNeedsCoverage(t *testing.T) {
	own, _ := borrowJaLyrics(10, 10000, false)
	donor, donorTr := borrowJaLyrics(5, 10000, true) // 只配得上一半
	if _, ok := borrowedTranslation(own, donor, donorTr); ok {
		t.Fatal("配上的行不到六成不该借")
	}
	other := strings.ReplaceAll(donor, "君の名前を呼んだ", "まったく別の歌の")
	if _, ok := borrowedTranslation(own, other, donorTr); ok {
		t.Fatal("正文对不上不该借")
	}
	short, _ := borrowJaLyrics(3, 10000, false)
	shortDonor, shortTr := borrowJaLyrics(3, 10000, true)
	if _, ok := borrowedTranslation(short, shortDonor, shortTr); ok {
		t.Fatalf("不到 %d 行不该借", borrowTranslationMinLines)
	}
}

func TestBorrowedTranslationStampsAndTags(t *testing.T) {
	own := "[offset:300]\n[00:10.00][01:10.00]サビの一行目\n[00:14.00]v1：二行目の歌詞\n[00:18.00]三行目の歌詞\n[00:22.00]作詞：誰か\n[00:26.00]四行目の歌詞\n"
	donor := "[00:10.10][01:10.10]サビの一行目\n[00:14.10]二行目の歌詞\n[00:18.10]三行目の歌詞\n[00:26.10]四行目の歌詞\n"
	// 一行目两个戳都有译文;二行目的译文戳偏了 15ms 仍配得上;三行目偏 60ms 配不上。
	donorTr := "[00:10.10][01:10.10]副歌第一行\n[00:14.11]第二行\n[00:18.16]第三行\n[00:26.10]第四行\n"
	got, ok := borrowedTranslation(own, donor, donorTr)
	if !ok {
		t.Fatal("应借到译文")
	}
	want := "[offset:300]\n[00:10.00]副歌第一行\n[00:14.00]第二行\n[00:26.00]第四行\n[01:10.00]副歌第一行"
	if got != want {
		t.Fatalf("得到:\n%s\n想要:\n%s", got, want)
	}
}

func TestApplyBorrowedTranslations(t *testing.T) {
	withTranslationTarget(t, "zh")
	appleLRC, _ := borrowJaLyrics(10, 10000, false)
	qqLRC, qqTr := borrowJaLyrics(10, 10150, true)
	results := []scoredLyricCandidateResult{
		{Source: "applemusic", Score: 1300, Lyrics: appleLRC},
		{Source: "petitlyrics", Score: 1200, Lyrics: appleLRC},
		{Source: "qq", Score: 1100, Lyrics: qqLRC, LyricsTr: qqTr, LyricsTrLang: "zh"},
	}
	applyBorrowedTranslations(results)
	if results[0].LyricsTrFrom != "qq" || results[0].LyricsTrLang != "zh" || !strings.HasPrefix(results[0].LyricsTr, formatLRCTime(10000)+"第0次") {
		t.Fatalf("冠军应借到 qq 的译文,得到 from=%q lang=%q", results[0].LyricsTrFrom, results[0].LyricsTrLang)
	}
	if results[1].LyricsTrFrom != "qq" {
		t.Fatalf("借来的那份不当供体,第二名也应借 qq 的,得到 %q", results[1].LyricsTrFrom)
	}
	if results[2].LyricsTrFrom != "" || results[2].Score != 1100 || results[0].Score != 1300 {
		t.Fatal("供体自己不动,分数不变")
	}
	if got := lyricsTrSourceFor(&results[0]); got != "borrowed:qq" {
		t.Fatalf("写进条目的来源应是 borrowed:qq,得到 %q", got)
	}
	if got := lyricsTrSourceFor(&results[2]); got != "" {
		t.Fatalf("自带译文的来源是空串,得到 %q", got)
	}
}

func TestApplyBorrowedTranslationsLeavesAlone(t *testing.T) {
	appleLRC, appleTr := borrowJaLyrics(10, 10000, true)
	qqLRC, qqTr := borrowJaLyrics(10, 10150, true)
	zhLRC := strings.Repeat("[00:10.00]我们一起走过的那条长长的街道\n", 1) + "[00:14.00]你说过的话我还一直记在心里面\n[00:18.00]那年夏天的风吹过我们的头发\n[00:22.00]时间走得太快我们都来不及说\n[00:26.00]再见的时候请你不要回头看我\n"
	cases := map[string]struct {
		target string
		r      scoredLyricCandidateResult
	}{
		"没设译文语言":     {"", scoredLyricCandidateResult{Source: "applemusic", Score: 1300, Lyrics: appleLRC}},
		"自带可用译文":     {"zh", scoredLyricCandidateResult{Source: "applemusic", Score: 1300, Lyrics: appleLRC, LyricsTr: appleTr, LyricsTrLang: "zh"}},
		"被判废的候选":     {"zh", scoredLyricCandidateResult{Source: "applemusic", Score: -1, Lyrics: appleLRC}},
		"中文原文不要中文译文": {"zh", scoredLyricCandidateResult{Source: "applemusic", Score: 1300, Lyrics: zhLRC}},
		"目标语言对不上":    {"en", scoredLyricCandidateResult{Source: "applemusic", Score: 1300, Lyrics: appleLRC}},
	}
	for name, c := range cases {
		withTranslationTarget(t, c.target)
		before := c.r
		results := []scoredLyricCandidateResult{c.r, {Source: "qq", Score: 1100, Lyrics: qqLRC, LyricsTr: qqTr, LyricsTrLang: "zh"}}
		applyBorrowedTranslations(results)
		if results[0].LyricsTr != before.LyricsTr || results[0].LyricsTrFrom != "" {
			t.Errorf("%s:不该借,得到 from=%q", name, results[0].LyricsTrFrom)
		}
	}
	withTranslationTarget(t, "zh")
	results := []scoredLyricCandidateResult{
		{Source: "applemusic", Score: 1300, Lyrics: appleLRC},
		{Source: "qq", Score: -1, Lyrics: qqLRC, LyricsTr: qqTr, LyricsTrLang: "zh"},
	}
	applyBorrowedTranslations(results)
	if results[0].LyricsTrFrom != "" {
		t.Error("被判废的候选不当供体")
	}
}

func TestGainBorrowedTranslation(t *testing.T) {
	withTranslationTarget(t, "zh")
	appleLRC, _ := borrowJaLyrics(10, 10000, false)
	_, borrowedTr := borrowJaLyrics(10, 10000, true)
	scored := []scoredLyricCandidateResult{
		{Source: "applemusic", Score: 1300, Lyrics: appleLRC, LyricsTr: borrowedTr, LyricsTrLang: "zh", LyricsTrFrom: "qq"},
	}
	e := enrichEntry{Lyrics: bt(appleLRC), LyricsSource: "applemusic"}
	if !gainBorrowedTranslation(&e, scored) || e.LyricsTr.String() != borrowedTr || e.LyricsTrSource != "borrowed:qq" || e.LyricsTrLang != "zh" {
		t.Fatalf("正文相同、自己没有译文时应补上,得到 source=%q", e.LyricsTrSource)
	}
	if gainBorrowedTranslation(&e, scored) {
		t.Fatal("已有可用译文时不再补")
	}
	shifted, _ := borrowJaLyrics(10, 10300, false)
	moved := enrichEntry{Lyrics: bt(shifted)}
	if !gainBorrowedTranslation(&moved, scored) || !strings.HasPrefix(moved.LyricsTr.String(), formatLRCTime(10300)+"第0次") {
		t.Fatalf("正文只差时间戳时按条目自己的时间戳补上,得到:\n%s", moved.LyricsTr.String())
	}
	other := enrichEntry{Lyrics: bt("[00:10.00]まったく別の歌\n[00:14.00]知らない言葉\n")}
	if gainBorrowedTranslation(&other, scored) {
		t.Fatal("正文对不上不补")
	}
	inst := enrichEntry{Lyrics: bt(appleLRC), Instrumental: true}
	if gainBorrowedTranslation(&inst, scored) {
		t.Fatal("标了纯音乐的不补")
	}
}

// 两条流水线都在排序之后借;把候选写进条目的各处都经 lyricsTrSourceFor,别再写死空串。
func TestBorrowedTranslationWired(t *testing.T) {
	read := func(p string) string {
		b, err := os.ReadFile(p)
		if err != nil {
			t.Fatal(err)
		}
		return string(b)
	}
	src := read("enrich.go")
	for _, pair := range []string{
		"sort.SliceStable(out, func(i, j int) bool { return out[i].Score > out[j].Score })\n\tapplyUnmaskedWords(out)\n\tapplyBorrowedTranslations(out)",
		"sort.SliceStable(results, func(i, j int) bool { return results[i].Score > results[j].Score })\n\tapplyUnmaskedWords(results)\n\tapplyBorrowedTranslations(results)",
	} {
		if !containsCode(src, pair) {
			t.Errorf("enrich.go 里要在排序之后借译文:%q", pair)
		}
	}
	if n := strings.Count(src, "gainBorrowedTranslation(&e, scored)"); n != 2 {
		t.Errorf("升级重试与重新打分两处都要补借来的译文,得到 %d 处", n)
	}
	for _, f := range []string{"enrich.go", "provisionallyrics.go", "resynclyricscli.go", "songentityshare.go"} {
		body := read(f)
		if strings.Contains(body, "LyricsTrSource = picked.LyricsTrLang, \"\"") || strings.Contains(body, "LyricsTrSource = c.LyricsTrLang, \"\"") {
			t.Errorf("%s:把候选写进条目时译文来源要经 lyricsTrSourceFor", f)
		}
	}
}

// 两边分行不同:这一份把一句拆成两行时译文挂在第一行;供体拆成两行时两行译文接起来。
func TestBorrowedTranslationAcrossLineSplits(t *testing.T) {
	own := "[00:17.59]朝の窓 開けて\n[00:20.51]見つけた小さな答えは\n[00:23.17]昼下がりの電車でどこかへ消えた\n[00:28.48]何度でも 忘れて覚え直したい\n" +
		"[00:34.04]遠い海まで自転車で走り抜ける\n[00:40.68]笑い合ったりときどき黙ったりできるくらいの\n[00:48.90]ありふれた日々をくれ\n"
	donor := "[00:17.18]朝の窓 開けて 見つけた小さな答えは\n[00:22.84]昼下がりの電車でどこかへ消えた\n[00:28.26]何度でも 忘れて覚え直したい\n" +
		"[00:33.75]遠い海まで自転車で走り抜ける\n[00:39.92]笑い合ったり\n[00:43.10]ときどき黙ったりできるくらいの\n[00:48.56]ありふれた日々をくれ\n"
	donorTr := "[00:17.18]打开清晨的窗 找到的小小答案\n[00:22.84]在午后的电车上不知消失到了哪里\n[00:28.26]想一次次忘掉再重新记起\n" +
		"[00:33.75]骑着自行车奔向遥远的大海\n[00:39.92]能够相视而笑\n[00:43.10]偶尔也能沉默不语\n[00:48.56]给我平凡的日子\n"
	got, ok := borrowedTranslation(own, donor, donorTr)
	if !ok {
		t.Fatal("拼起来逐字相同的应配上")
	}
	want := "[00:17.59]打开清晨的窗 找到的小小答案\n[00:23.17]在午后的电车上不知消失到了哪里\n[00:28.48]想一次次忘掉再重新记起\n" +
		"[00:34.04]骑着自行车奔向遥远的大海\n[00:40.68]能够相视而笑 偶尔也能沉默不语\n[00:48.90]给我平凡的日子"
	if got != want {
		t.Fatalf("得到:\n%s\n想要:\n%s", got, want)
	}
}

func TestBorrowLineGroupsStopsOnMismatch(t *testing.T) {
	line := func(n string) borrowLine { return borrowLine{norm: n} }
	own := []borrowLine{line("ab"), line("cd"), line("xy"), line("ef")}
	donor := []borrowLine{line("abcd"), line("zz"), line("ef")}
	got := borrowLineGroups(own, donor)
	want := []borrowGroup{{0, 2, 0, 1}, {3, 4, 2, 3}}
	if fmt.Sprint(got) != fmt.Sprint(want) {
		t.Fatalf("得到 %v,想要 %v", got, want)
	}
	// 一组最多拼 borrowTranslationMaxGroup 行。
	own = []borrowLine{line("a"), line("b"), line("c"), line("d")}
	donor = []borrowLine{line("abcd")}
	if got := borrowLineGroups(own, donor); len(got) != 0 {
		t.Fatalf("拼满 %d 行还对不上就不配,得到 %v", borrowTranslationMaxGroup, got)
	}
}

// 署名行不算正文行:不去掉的话这一份的行数多出来,配上的不到六成。
func TestBorrowedTranslationIgnoresCreditLines(t *testing.T) {
	lyr, _ := borrowJaLyrics(6, 20000, false)
	own := "[00:01.00]作詞：誰か\n[00:02.00]作曲：誰か\n[00:03.00]編曲：誰か\n[00:04.00]歌：誰か\n[00:05.00]Producer：誰か\n" + lyr
	donor, donorTr := borrowJaLyrics(6, 20000, true)
	if _, ok := borrowedTranslation(own, donor, donorTr); !ok {
		t.Fatal("署名行不该算进行数")
	}
}

// 这一份把每句都拆成两行:覆盖按这一份配上的行数算,不按挂了几行译文算;末尾那段拆开的也要配上。
func TestBorrowedTranslationSplitCoverageAndTail(t *testing.T) {
	var own, donor, donorTr strings.Builder
	for i := 0; i < 4; i++ {
		own.WriteString(fmt.Sprintf("%s前半の歌詞%d\n%s後半の歌詞%d\n", formatLRCTime(10000+i*8000), i, formatLRCTime(14000+i*8000), i))
		donor.WriteString(fmt.Sprintf("%s前半の歌詞%d後半の歌詞%d\n", formatLRCTime(10100+i*8000), i, i))
		donorTr.WriteString(fmt.Sprintf("%s第%d句\n", formatLRCTime(10100+i*8000), i))
	}
	got, ok := borrowedTranslation(own.String(), donor.String(), donorTr.String())
	if !ok {
		t.Fatal("每句拆成两行时应整首配上")
	}
	if !strings.HasSuffix(got, formatLRCTime(34000)+"第3句") {
		t.Fatalf("最后一句也要配上,得到:\n%s", got)
	}
}

// 合并轮按候选自己的字段重打分:借来的译文不算这条自己的,不加分;供体在合并后这批里不在了,借来的那份撤掉。
func TestMergedRoundsDropBorrowedTranslation(t *testing.T) {
	withTranslationTarget(t, "zh")
	appleLRC, _ := borrowJaLyrics(10, 10000, false)
	qqLRC, qqTr := borrowJaLyrics(10, 10150, true)
	borrowed, _ := borrowedTranslation(appleLRC, qqLRC, qqTr)
	withBorrowed := scoredLyricCandidateResult{Source: "applemusic", Score: 1300, Lyrics: appleLRC,
		LyricsTr: borrowed, LyricsTrLang: "zh", LyricsTrFrom: "qq"}
	if lyricCandidateFromScored(withBorrowed).hasUsableTranslation {
		t.Fatal("借来的译文不该算这条自己的可用译文")
	}
	own := withBorrowed
	own.LyricsTrFrom = ""
	if !lyricCandidateFromScored(own).hasUsableTranslation {
		t.Fatal("自带的同一份译文照常算可用")
	}
	merged := mergeLyricCandidateRounds("", "", "", 0, []scoredLyricCandidateResult{withBorrowed}, nil)
	if len(merged) != 1 || merged[0].LyricsTr != "" || merged[0].LyricsTrFrom != "" {
		t.Fatalf("供体不在这一批,借来的译文要撤掉,得到 from=%q tr=%q", merged[0].LyricsTrFrom, merged[0].LyricsTr)
	}
	merged = mergeLyricCandidateRounds("", "", "", 0, []scoredLyricCandidateResult{withBorrowed},
		[]scoredLyricCandidateResult{{Source: "qq", Score: 1100, Lyrics: qqLRC, LyricsTr: qqTr, LyricsTrLang: "zh"}})
	var apple *scoredLyricCandidateResult
	for i := range merged {
		if merged[i].Source == "applemusic" {
			apple = &merged[i]
		}
	}
	if apple == nil || apple.LyricsTrFrom != "qq" {
		t.Fatal("供体还在,合并后照样借到")
	}
}

// 供体同一时刻两行、译文也两条:按先后各配各的,不都配到第一条。
func TestBorrowedTranslationSameStampLines(t *testing.T) {
	var lrc, tr strings.Builder
	for i := 0; i < 8; i++ {
		ts := formatLRCTime(10000 + i*4000)
		lrc.WriteString(fmt.Sprintf("%s君の名前を呼んだ%d回目の夜\n%s遠くの空を見上げた%d度目の朝\n", ts, i, ts, i))
		tr.WriteString(fmt.Sprintf("%s第%d次呼唤你名字的夜晚\n%s第%d次仰望远方天空的早晨\n", ts, i, ts, i))
	}
	got, ok := borrowedTranslation(lrc.String(), lrc.String(), tr.String())
	if !ok {
		t.Fatal("正文相同,应借到译文")
	}
	if !strings.Contains(got, formatLRCTime(10000)+"第0次呼唤你名字的夜晚") || !strings.Contains(got, formatLRCTime(10000)+"第0次仰望远方天空的早晨") {
		t.Fatalf("同一时刻的两行应各配各的译文,得到:\n%s", got)
	}
}

// 对唱歌每句带「男：」「女：」:这种标签本身就是「短汉字 + 冒号」,先按署名判会把整句摘掉、借不到译文。
// 先认演唱者标签,标签后面那段照常配对(同 timelineBodyText)。
func TestBorrowedTranslationKeepsSpeakerLabelledLines(t *testing.T) {
	var own, donor, donorTr strings.Builder
	for i := 0; i < 10; i++ {
		label := []string{"男", "女"}[i%2]
		own.WriteString(fmt.Sprintf("%s%s：我们一起走过第%d个春天\n", formatLRCTime(10000+i*4000), label, i))
		donor.WriteString(fmt.Sprintf("%s我们一起走过第%d个春天\n", formatLRCTime(10200+i*4000), i))
		donorTr.WriteString(fmt.Sprintf("%sWe walked through spring number %d\n", formatLRCTime(10200+i*4000), i))
	}
	got, ok := borrowedTranslation(own.String(), donor.String(), donorTr.String())
	if !ok || !strings.HasPrefix(got, formatLRCTime(10000)+"We walked through spring number 0") {
		t.Fatalf("对唱标签不该让整句被当成署名摘掉: ok=%v\n%s", ok, got)
	}
}

// looseLine:这一份的一行、供体那一行(晚 shiftMs 毫秒,译文就是 tr)。
type looseLine struct {
	own, donor string
	shiftMs    int
	tr         string
}

func looseLyrics(lines []looseLine) (own, donor, donorTr string) {
	var o, d, tr strings.Builder
	for i, l := range lines {
		ms := 10000 + i*4000
		if l.own != "" {
			o.WriteString(formatLRCTime(ms) + l.own + "\n")
		}
		if l.donor != "" {
			d.WriteString(formatLRCTime(ms+l.shiftMs) + l.donor + "\n")
			tr.WriteString(formatLRCTime(ms+l.shiftMs) + l.tr + "\n")
		}
	}
	return o.String(), d.String(), tr.String()
}

// 供体整体晚 2 秒;四行逐字相同,够定整体时差,另外几行各家写法不同。
var looseSpanish = []looseLine{
	{"Yo te quería", "Yo te quería", 2000, "一"},
	{"Pero ya no", "Pero ya no", 2000, "二"},
	{"Tú me gustaba', pero ya no", "Tú me gustabas pero ya no", 2000, "三"},
	{"Quiere que la perdone", "Quiere que la perdone", 2000, "四"},
	{"Que la llame y olvide lo que pasó", "Que la llame y olvide to' lo que pasó", 2900, "五"},
	{"Hoy salí pa' la calle", "Hoy salí para la calle", 1100, "六"},
	{"Y no me acordé de ti", "Y no me acordé de ti", 2000, "七"},
	{"Baby, fue tu culpa", "Baby ya no me llames", 2000, "八"},
}

// 外语歌各家的缩写、语气词写法不同:扣掉整体时差后时刻对得上、写法很接近的也算同一句,译文照样挂在自己的时间戳下。
func TestBorrowedTranslationToleratesSpelling(t *testing.T) {
	own, donor, tr := looseLyrics(looseSpanish)
	got, ok := borrowedTranslation(own, donor, tr)
	if !ok {
		t.Fatal("八行里七行是同一句,应借到")
	}
	want := ""
	for i, l := range looseSpanish[:7] {
		want += "\n" + formatLRCTime(10000+i*4000) + l.tr
	}
	if got != want[1:] {
		t.Fatalf("得到:\n%s\n想要:%s", got, want)
	}
	if _, ok := borrowedRoma(own, donor, tr); ok {
		t.Error("读音描述的是供体那一行的每个字,写法不同的不搬")
	}
}

func TestBorrowLooseMatchLimits(t *testing.T) {
	groups := func(lines []looseLine) int {
		own, donor, _ := looseLyrics(lines)
		o, d := borrowLRCLines(own), borrowLRCLines(donor)
		return len(borrowLooseGroups(o, d, borrowLineGroups(o, d)))
	}
	with := func(l looseLine) []looseLine {
		return append(append([]looseLine{}, looseSpanish[0], looseSpanish[1], looseSpanish[3], looseSpanish[6]), l)
	}
	for name, c := range map[string]struct {
		line looseLine
		want int
	}{
		"时刻差 1 秒整":  {looseLine{"Hoy salí pa' la calle", "Hoy salí para la calle", 3000, "x"}, 5},
		"早 1 秒整":    {looseLine{"Hoy salí pa' la calle", "Hoy salí para la calle", 1000, "x"}, 5},
		"时刻差超过 1 秒": {looseLine{"Hoy salí pa' la calle", "Hoy salí para la calle", 3010, "x"}, 4},
		"早超过 1 秒":   {looseLine{"Hoy salí pa' la calle", "Hoy salí para la calle", 990, "x"}, 4},
		"写法差太多":     {looseLine{"Baby, fue tu culpa", "Baby ya no me llames", 2000, "x"}, 4},
		"西里尔字母":     {looseLine{"Я тебя никогда не забуду", "Я тебя никогда не забыл", 2000, "x"}, 5},
		"日文差一个字":    {looseLine{"君の名前を呼んだ夜の歌", "君の名前を呼んだ朝の歌", 2000, "x"}, 4},
		"中文差一个字":    {looseLine{"我们一起走过那条长街", "我们一起走过这条长街", 2000, "x"}, 4},
		"韩文差一个字":    {looseLine{"너의 이름을 부르던 그 밤", "너의 이름을 부르던 그 날", 2000, "x"}, 4},
		"夹着汉字的英文行":  {looseLine{"I love you baby 宝贝", "I love you babe 宝贝", 2000, "x"}, 4},
		"没有字母":      {looseLine{"1234567890", "123456789", 2000, "x"}, 4},
	} {
		if got := groups(with(c.line)); got != c.want {
			t.Errorf("%s:配上 %d 组,想要 %d", name, got, c.want)
		}
	}
	// 逐字相同的不到四行:整体时差不可信,不放宽。
	if got := groups([]looseLine{looseSpanish[0], looseSpanish[1], looseSpanish[3], looseSpanish[5]}); got != 3 {
		t.Errorf("只有三行逐字相同时不放宽,得到 %d 组", got)
	}
}

// 副歌重复、每遍只差一个词:一行只配一行、先后不乱,几种配法里取最像的。
func TestBorrowLooseKeepsOrder(t *testing.T) {
	line := func(ms int, s string) borrowLine { return borrowLine{ms: ms, norm: normTimelineText(s), text: s} }
	anchors := func(at int) []borrowLine {
		return []borrowLine{line(at, "first line"), line(at+3000, "second line"), line(at+6000, "third line"), line(at+9000, "fourth line")}
	}
	own := append(anchors(0), line(12000, "oh I'm trapped behind these bars"), line(12800, "oh I'm trapped inside these bars now"))
	donor := append(anchors(0), line(12100, "I'm trapped behind these bars"), line(12700, "I'm trapped inside these bars now"), line(13200, "oh trapped inside these bars now"))
	got := borrowLooseGroups(own, donor, borrowLineGroups(own, donor))
	want := []borrowGroup{{0, 1, 0, 1}, {1, 2, 1, 2}, {2, 3, 2, 3}, {3, 4, 3, 4}, {4, 5, 4, 5}, {5, 6, 5, 6}}
	if fmt.Sprint(got) != fmt.Sprint(want) {
		t.Fatalf("得到 %v,想要 %v", got, want)
	}
	// 靠前那行够格、靠后那行更像:配更像的。
	own = append(anchors(0), line(12000, "oh I'm trapped inside these bars now"))
	donor = append(anchors(0), line(11800, "I'm trapped inside the bar now"), line(12300, "I'm trapped inside these bars now"))
	if got := borrowLooseGroups(own, donor, borrowLineGroups(own, donor)); len(got) != 5 || got[4] != (borrowGroup{4, 5, 5, 6}) {
		t.Fatalf("该配更像的那行,得到 %v", got)
	}
}
