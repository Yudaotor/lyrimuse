package main

import "testing"

// v15语种版本(粤语/国语)的批级推断与双向判决。案例全部来自对陈奕迅
// 《K歌之王》一次手动搜索的复盘和随后的全库决策存档回放,见 match.go 的 v15 注释与 09 章。
// 单独开文件的理由同 songlanguage_test.go:match_test.go 常有并行会话在改。

// K歌之王 案的四条候选(数字取自真实 search-lyrics 输出):本地《打得火热》粤语原版 222.351s。
func kgezhiwangBatch() []lyricCandidate {
	return []lyricCandidate{
		{source: "netease", title: "K歌之王", album: "打得火热", sourceReportedDurationSecs: 222.351},
		{source: "qq", title: "K歌之王 (粤语)", album: "打得火热", sourceReportedDurationSecs: 222, language: songLanguageCantonese, hasWordTiming: true},
		{source: "kugou", title: "K歌之王", album: "2003演唱会", sourceReportedDurationSecs: 218, language: songLanguageMandarin, hasWordTiming: true},
		{source: "migu", title: "K歌之王 AIR(Night Version)"},
	}
}

func TestInferLocalLanguageVersion(t *testing.T) {
	cases := []struct {
		name         string
		title, album string
		dur          float64
		cands        []lyricCandidate
		want         string
	}{
		{"①本地曲名带 Apple 单字缩写", "K歌之王 (國)", "2013 陈奕迅 Music Life 精选", 218.667, nil, languageVersionTagMandarin},
		{"①本地曲名带全词标签(繁体)", "K歌之王 (粵語)", "", 222.351, nil, languageVersionTagCantonese},
		// Shall We Talk 是粤语歌却收在《陈奕迅 国语精选》里(金标集 yue-shall-we-talk 抓到的反例)——
		// 专辑名不能当语种线索。
		{"专辑名含「国语」不算声明", "Shall We Talk", "陈奕迅 国语精选", 227.277, []lyricCandidate{
			{source: "kugou", title: "Shall We Talk", album: "Shall We Dance? Shall We Talk!", sourceReportedDurationSecs: 227, language: songLanguageCantonese},
		}, ""},
		{"②专辑精确同名+时长吻合的声明候选", "K歌之王", "打得火热", 222.351, kgezhiwangBatch(), languageVersionTagCantonese},
		// 张继聪《To Be Or Not To Be》:同一张专辑同时收了粤语原版与「(国语)」bonus,本地是粤语版
		// (网易云自报 188s),酷狗那条「(国语)」自报 186s——只看专辑会推成国语。
		{"②同专辑收了两个语种版本,声明候选时长对不上 → 不推", "To Be Or Not To Be", "To Be Or Not To Be", 188.232, []lyricCandidate{
			{source: "netease", title: "To Be Or Not To Be", album: "To Be Or Not To Be", sourceReportedDurationSecs: 188},
			{source: "kugou", title: "To Be Or Not To Be (国语)", album: "To Be Or Not To Be", sourceReportedDurationSecs: 186, language: songLanguageMandarin},
		}, ""},
		{"③两种语种都在场、自报时长能分开", "K歌之王", "七 (新歌+精选)", 222.351, []lyricCandidate{
			{source: "qq", title: "K歌之王", album: "打得火热", sourceReportedDurationSecs: 222, language: songLanguageCantonese},
			{source: "kugou", title: "K歌之王", album: "2003演唱会", sourceReportedDurationSecs: 218, language: songLanguageMandarin},
		}, languageVersionTagCantonese},
		{"③只有一种语种在场 → 不推", "K歌之王", "七 (新歌+精选)", 218.426, []lyricCandidate{
			{source: "qq", title: "K歌之王 (粤语)", album: "打得火热", sourceReportedDurationSecs: 222, language: songLanguageCantonese},
			{source: "netease", title: "K歌之王", album: "七(国语新歌+精选)", sourceReportedDurationSecs: 218.667},
		}, ""},
		{"③两版时长几乎一样 → 分不开不推", "某歌", "某专辑", 240, []lyricCandidate{
			{source: "qq", title: "某歌 (粤语)", album: "A", sourceReportedDurationSecs: 240, language: songLanguageCantonese},
			{source: "kugou", title: "某歌", album: "B", sourceReportedDurationSecs: 241, language: songLanguageMandarin},
		}, ""},
		{"没有时长时第②③步都不推", "K歌之王", "打得火热", 0, kgezhiwangBatch(), ""},
	}
	for _, c := range cases {
		if got := inferLocalLanguageVersion(c.title, c.album, c.dur, c.cands); got != c.want {
			t.Errorf("%s: inferLocalLanguageVersion = %q, want %q", c.name, got, c.want)
		}
	}
}

// QQ 这一轮没读到单曲详情时候选不带语种:本地推成哪种语种由别的证据定,这条候选只按歌名里写的语种判。
func TestLanguageVersionVerdictsWithoutQQSongDetail(t *testing.T) {
	unknown := qqCanonicalLanguage(qqSongMeta{})
	// 歌名写了「(粤语)」:按歌名算粤语,本地照旧推成粤语,不把酷狗的粤语候选判成不符。
	cands := []lyricCandidate{
		{source: "qq", title: "K歌之王 (粤语)", album: "打得火热", sourceReportedDurationSecs: 222, language: unknown},
		{source: "kugou", title: "K歌之王", album: "打得火热", sourceReportedDurationSecs: 222, language: songLanguageCantonese},
	}
	if got := inferLocalLanguageVersion("K歌之王", "打得火热", 222.351, cands); got != languageVersionTagCantonese {
		t.Fatalf("本地语种 = %q, want %q", got, languageVersionTagCantonese)
	}
	applyLanguageVersionVerdicts(builtinLyricRegistry(), "K歌之王", "打得火热", 222.351, cands)
	for _, c := range cands {
		if c.languageVersionMismatch || !c.languageVersionAgrees {
			t.Errorf("%s: mismatch=%v agrees=%v, 两条都该判成同语种", c.source, c.languageVersionMismatch, c.languageVersionAgrees)
		}
	}
	// 歌名没写语种:这条候选不参与推断,也不被判。
	bare := []lyricCandidate{{source: "qq", title: "K歌之王", album: "打得火热", sourceReportedDurationSecs: 222, language: unknown}}
	if got := inferLocalLanguageVersion("K歌之王", "打得火热", 222.351, bare); got != "" {
		t.Errorf("只有一条没带语种的候选时本地语种 = %q, 应推不出", got)
	}
	applyLanguageVersionVerdicts(builtinLyricRegistry(), "K歌之王 (粵)", "打得火热", 222.351, bare)
	if bare[0].languageVersionMismatch || bare[0].languageVersionAgrees {
		t.Errorf("没带语种的候选对粤语本地: mismatch=%v agrees=%v, 两个都该是 false", bare[0].languageVersionMismatch, bare[0].languageVersionAgrees)
	}
	// 详情答了国语的照旧判成语种不符。
	answered := []lyricCandidate{{source: "qq", title: "K歌之王", album: "打得火热", sourceReportedDurationSecs: 222, language: qqCanonicalLanguage(qqSongMeta{id: 1, language: 0})}}
	applyLanguageVersionVerdicts(builtinLyricRegistry(), "K歌之王 (粵)", "打得火热", 222.351, answered)
	if !answered[0].languageVersionMismatch {
		t.Errorf("详情答了国语的候选对粤语本地应判成语种不符")
	}
}

func TestApplyLanguageVersionVerdicts_KGeZhiWang(t *testing.T) {
	cands := kgezhiwangBatch()
	applyLanguageVersionVerdicts(builtinLyricRegistry(), "K歌之王", "打得火热", 222.351, cands)
	want := map[string][2]bool{ // mismatch, agrees
		"netease": {false, false},
		"qq":      {false, true},
		"kugou":   {true, false},
		"migu":    {false, false},
	}
	for _, c := range cands {
		w := want[c.source]
		if c.languageVersionMismatch != w[0] || c.languageVersionAgrees != w[1] {
			t.Errorf("%s: mismatch=%v agrees=%v, want mismatch=%v agrees=%v", c.source, c.languageVersionMismatch, c.languageVersionAgrees, w[0], w[1])
		}
	}

	// 打分层:QQ 不吃 versionTags、标题精确档;酷狗吃 versionTags(语种不符,与专辑名无关——把专辑
	// 换成拉丁 "Third Encounter Live" 也一样);网易云/咪咕走 v14 原路。
	byName := map[string]lyricCandidate{}
	for _, c := range cands {
		byName[c.source] = c
	}
	_, qqTerms := scoreLyricCandidateDetailed("陈奕迅", "K歌之王", "打得火热", 222.351, withLyrics(byName["qq"]), false, 2)
	if hasTerm(qqTerms, scoreTermVersionTags) {
		t.Errorf("qq「K歌之王 (粤语)」与本地同为粤语,不该吃 versionTags: %v", qqTerms)
	}
	if p := termPoints(qqTerms, scoreTermTitleMatch); p != 120 {
		t.Errorf("qq titleMatch = %d, want 120(语种标签不算版本差异)", p)
	}
	kugou := byName["kugou"]
	kugou.album = "Third Encounter Live"
	_, kugouTerms := scoreLyricCandidateDetailed("陈奕迅", "K歌之王", "打得火热", 222.351, withLyrics(kugou), false, 1)
	if !hasTerm(kugouTerms, scoreTermVersionTags) {
		t.Errorf("kugou 国语版对粤语本地,该吃 versionTags: %v", kugouTerms)
	}
	_, neteaseTerms := scoreLyricCandidateDetailed("陈奕迅", "K歌之王", "打得火热", 222.351, withLyrics(byName["netease"]), false, 2)
	if hasTerm(neteaseTerms, scoreTermVersionTags) {
		t.Errorf("netease 无任何声明,不该吃 versionTags: %v", neteaseTerms)
	}
	// 语种不符与限定词不符只落一次 -600,不叠加。
	kugou = byName["kugou"] // 专辑 2003演唱会:现场标记与语种不符同时成立
	_, both := scoreLyricCandidateDetailed("陈奕迅", "K歌之王", "打得火热", 222.351, withLyrics(kugou), false, 1)
	n := 0
	for _, tm := range both {
		if tm.Kind == scoreTermVersionTags {
			n++
		}
	}
	if n != 1 {
		t.Errorf("versionTags 出现 %d 次, want 1: %v", n, both)
	}
}

// 直接构造 lyricCandidate(不过 applyLanguageVersionVerdicts)时两个判决字段都是 false,行为等于 v14:
// 「(粤语)」照样吃 -600、标题档 60——To Be Or Not To Be 那种推不出本地语种的场景靠这条兜着。
func TestLanguageVersionUnknownFallsBackToV14(t *testing.T) {
	c := withLyrics(lyricCandidate{source: "kugou", title: "To Be Or Not To Be (国语)", album: "To Be Or Not To Be", sourceReportedDurationSecs: 186, language: songLanguageMandarin, hasWordTiming: true})
	_, terms := scoreLyricCandidateDetailed("张继聪", "To Be Or Not To Be", "To Be Or Not To Be", 188.232, c, false, 0)
	if !hasTerm(terms, scoreTermVersionTags) {
		t.Errorf("本地语种未知时「(国语)」标签应照 v14 判不符: %v", terms)
	}
	if p := termPoints(terms, scoreTermTitleMatch); p != 60 {
		t.Errorf("titleMatch = %d, want 60", p)
	}
}

func TestLanguageVersionTagCanonicalKeys(t *testing.T) {
	// 同一声明的不同拼法不再是两个不同的限定词(张继聪《Mau U So(国)》对酷狗「Mau U So (国语)」案)。
	cases := []struct {
		local, cand string
		want        bool
	}{
		{"Mau U So(国)", "Mau U So (国语)", false},
		{"K歌之王 (國)", "K歌之王 (国语)", false},
		{"Song (Cantonese)", "Song (粤语)", false},
		{"K歌之王 (國語)", "K歌之王 (粵語)", true},
		{"K歌之王 (粵)", "K歌之王 (国语)", true},
	}
	for _, c := range cases {
		if got := versionTagsMismatch(c.local, "", c.cand, ""); got != c.want {
			t.Errorf("versionTagsMismatch(%q, %q) = %v, want %v", c.local, c.cand, got, c.want)
		}
	}
	if !titleVersionTags("K歌之王 AIR(Night Version)")["night version"] {
		t.Errorf("AIR 重录版的 (Night Version) 应被认成版本限定词: %v", titleVersionTags("K歌之王 AIR(Night Version)"))
	}
	if got := titleVersionTags("K歌之王 AIR(Day Version)"); !got["day version"] {
		t.Errorf("(Day Version) 同理: %v", got)
	}
}

// TestCrossLanguageVersionTags 钉住补的三个跨语言键(现象是「为什么这首歌匹配错
// 版本了,匹配成英文版本了」——优里《ドライフラワー》)。原来这套只认粤语/国语,「(English ver.)」
// 压根不进限定词集合,于是本地与候选两边都是空集、不算版本不符,那 600 分一分没扣,英文版靠
// 逐字+译文以 1036 分顶掉了日文原曲(919)。两版时长还差不到 0.1 秒,时长判据救不了。
func TestCrossLanguageVersionTags(t *testing.T) {
	cases := []struct {
		name        string
		local, cand string
		want        bool
	}{
		{"英文版顶原曲(本案)", "Dried Flower", "Dried flower (English ver.)", true},
		{"本地也是英文版就不算不符", "Dried Flower (English ver.)", "Dried flower (English ver.)", false},
		{"日文版同理", "Song", "Song (Japanese ver.)", true},
		{"同一声明的不同拼法要折成一个键", "Song (日文版)", "Song (Japanese ver.)", false},
		// 这两条是"中文版归到国语同一个键"的正反面:分成两个键的话第一条会变成 true,
		// 凭空造出一批新的错配 —— 比漏判更糟。
		{"中文版与国语是同一个声明", "Song (中文版)", "Song (国语)", false},
		{"中文版与粤语仍然是两个版本", "Song (中文版)", "Song (粤语)", true},
		{"两个不同语种版本", "Song (English ver.)", "Song (Japanese ver.)", true},
	}
	for _, c := range cases {
		if got := versionTagsMismatch(c.local, "", c.cand, ""); got != c.want {
			t.Errorf("%s: versionTagsMismatch(%q, %q) = %v, want %v", c.name, c.local, c.cand, got, c.want)
		}
	}

	// 声明读取这一路也要认得出新键(批级语种判决走的是它)。
	if got := declaredLanguageVersion("Dried flower (English ver.)"); got != languageVersionTagEnglish {
		t.Errorf("declaredLanguageVersion 应读出英语键, got %q", got)
	}
	if got := declaredLanguageVersion("Song (韩语版)"); got != languageVersionTagKorean {
		t.Errorf("declaredLanguageVersion 应读出韩语键, got %q", got)
	}
	// 本地标题没有任何语种声明时保持空 —— 这正是本案本地侧的形状。
	if got := declaredLanguageVersion("Dried Flower"); got != "" {
		t.Errorf("没写语种版本时应返回空串, got %q", got)
	}

	// withoutLanguageVersionTags 必须把**全部**语种键摘干净:漏一个,批级判决说"同语种"时
	// 那个键会留在集合里继续参与相等比对,等于判决白下。
	tags := map[string]bool{
		languageVersionTagEnglish: true, languageVersionTagJapanese: true,
		languageVersionTagKorean: true, languageVersionTagCantonese: true,
		languageVersionTagMandarin: true, "live": true,
	}
	got := withoutLanguageVersionTags(tags)
	if len(got) != 1 || !got["live"] {
		t.Errorf("语种键应被全部摘掉、只剩 live, got %v", got)
	}
	for tag := range languageVersionTagSet {
		if got[tag] {
			t.Errorf("语种键 %q 没被摘掉", tag)
		}
	}
}

func TestLastLRCTimestampSkipsTrailingCredit(t *testing.T) {
	// 网易云《K歌之王》末尾:[03:19.53]末句 + [03:39.53]监制署名行。
	lrc := "[00:13.23]我唱得不够动人\n[03:14.97]而你那呵欠绝得不能绝\n[03:19.53]绝到溶掉我\n[03:39.53]监制：陈辉阳\n"
	got, ok := lastLRCTimestampSecs(lrc)
	if !ok || got != 199.53 {
		t.Errorf("lastLRCTimestampSecs = %.2f/%v, want 199.53(跳过尾部署名行)", got, ok)
	}
	// 演唱者标签行不是署名,末句「女：…」照常算末句。
	duet := "[00:10.00]男：第一句\n[00:20.00]女：第二句\n[00:30.00]男：第三句\n[00:40.00]女：最后一句\n"
	if got, ok := lastLRCTimestampSecs(duet); !ok || got != 40 {
		t.Errorf("对唱末句 = %.2f/%v, want 40", got, ok)
	}
	// 只有署名行没有正文时照旧返回 false 之外的行为不变:全是署名 → 找不到末句。
	if _, ok := lastLRCTimestampSecs("[00:00.00]作词 : 林夕\n[00:01.00]作曲 : 陈辉阳\n"); ok {
		t.Errorf("整份只有署名行,不该提出末句时间戳")
	}
}

// withLyrics 给候选配一份能过 isTimedLRC / isCreditOnlyLRC 的粤语正文(末句对齐 222s 曲长),
// 让打分走到限定词/标题那几项。
func withLyrics(c lyricCandidate) lyricCandidate {
	c.lyrics = "[00:13.23]我唱得不够动人\n[00:16.69]你别皱眉\n[00:19.75]我愿意和你约定至死\n[00:25.41]我只想嬉戏唱游\n[03:14.97]而你那呵欠绝得不能绝\n[03:19.53]绝到溶掉我\n"
	return c
}

func termPoints(terms []scoreTerm, kind string) int {
	for _, t := range terms {
		if t.Kind == kind {
			return t.Points
		}
	}
	return 0
}

// 拉丁字母的语种缩写按整词认(TAEYANG《Ringa Linga》韩文原版配上 PetitLyrics、网易云、酷我的《RINGA LINGA (JPN Ver.)》日文版):
// jpn / chn 单独一个词就算,jp / kr / kor / cn / eng 要紧跟 ver / version;子串、别处的同形词不算。
func TestLanguageVersionAbbreviations(t *testing.T) {
	for _, c := range []struct {
		title, want string
	}{
		{"RINGA LINGA (JPN Ver.)", languageVersionTagJapanese},
		{"Stupid Liar(JPN)", languageVersionTagJapanese},
		{"Lovesick Girls (JP Ver.)", languageVersionTagJapanese},
		{"SOBER (KR Ver.|BIGBANG JAPAN DOME TOUR 2017 -LAST DANCE-)", languageVersionTagKorean},
		{"WE LIKE 2 PARTY (KR Version|BIGBANG JAPAN DOME TOUR 2017 -LAST DANCE- : THE FINAL)", languageVersionTagKorean},
		{"Song (Kor Ver.)", languageVersionTagKorean},
		{"Song (Eng Ver.)", languageVersionTagEnglish},
		{"Song (CN Ver.)", languageVersionTagMandarin},
		{"Song (CHN)", languageVersionTagMandarin},
		{"Song - JPN ver.", languageVersionTagJapanese},
		{"Song (feat. JP Cooper)", ""},
		{"Song (feat. Mc Lele JP)", ""},
		{"Song (En Vivo)", ""},
		{"Song (Új kor)", ""},
		{"Song (Eng)", ""},
		{"Song (Japan Version)", ""},
		{"Song (JPNX Ver.)", ""},
		{"Song (BIGBANG JAPAN DOME TOUR 2017 -LAST DANCE-)", ""},
	} {
		if got := declaredLanguageVersion(c.title); got != c.want {
			t.Errorf("declaredLanguageVersion(%q) = %q, want %q", c.title, got, c.want)
		}
	}
	if !versionTagsMismatch("Ringa Linga", "Rise", "RINGA LINGA (JPN Ver.)", "RISE") {
		t.Error("本地韩文原版、候选 JPN Ver.:版本不符")
	}
	if versionTagsMismatch("RINGA LINGA (JPN Ver.)", "RISE", "RINGA LINGA (Japanese Ver.)", "RISE") {
		t.Error("JPN Ver. 跟 Japanese Ver. 是同一个声明")
	}
	if !versionTagsRejected("", "Ringa Linga", "Rise", 227.0, "", "RINGA LINGA (JPN Ver.)", "RISE", 228.572) {
		t.Error("同专辑、时长差 0.7% 也证明不了是同一次录音:语种版本不在豁免里")
	}
}
