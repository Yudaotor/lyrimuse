package main

import (
	"context"
	"encoding/json"
	"fmt"
	"hash/crc32"
	"maps"
	"math/rand/v2"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"strconv"
	"strings"
	"testing"
	"time"
	"unicode"
)

// 常驻引擎启动:补完正文就退回,之后每一步不读正文也要跟正文全在内存里时做出一样的事。

// loadEvictedForTest 把 entries 存成精简格式,再照常驻引擎启动的样子加载回来(正文都退回在小文件里)。
func loadEvictedForTest(t *testing.T, entries enrichMap) {
	t.Helper()
	enrichMu.Lock()
	enrichCache = newEnrichMap(0)
	enrichMu.Unlock()
	putEntriesForTest(entries)
	saveEnrichCache()
	restartEvictedForTest(t)
}

func restartEvictedForTest(t *testing.T) {
	t.Helper()
	enrichMu.Lock()
	enrichCache = newEnrichMap(0)
	enrichMu.Unlock()
	clearBodyFileCacheForTest()
	runtime.GC()
	runtime.GC()
	takeAccentNotes()
	evictBodiesWhileLoading()
	loadEnrichCache(enrichPath)
}

func cacheJSONForTest(t *testing.T) map[string]string {
	t.Helper()
	enrichMu.Lock()
	defer enrichMu.Unlock()
	out := map[string]string{}
	for k, e := range enrichCache.all() {
		b, err := json.Marshal(e)
		if err != nil {
			t.Fatal(err)
		}
		out[k] = string(b)
	}
	return out
}

// randomScanLibrary 一批各种毛病混着的条目:切开的重音词、双空格、括号背景人声、译文声明、行头认不出的逐字、只有一种正文的。
func randomScanLibrary(r *rand.Rand, n int) map[string]enrichEntry {
	words := []string{"groß en", "großen", "derni ère", "dernière", "ma rchen", "mä rchen", "märchen", "für", "gr ü beln", "grübeln",
		"voll", "musik", "the", "slowly", "(slowly)", "(oh yeah)", "（慢慢）", "no  way", "a  b  c  d", "晴天", "( )", "(", "x)", "é", "caf é", "café"}
	text := func() string {
		var w []string
		for range 1 + r.IntN(6) {
			w = append(w, words[r.IntN(len(words))])
		}
		return strings.Join(w, " ")
	}
	out := map[string]enrichEntry{}
	sources := []string{"netease", "qq", "kugou", "deezer", "applemusic", localFileLyricsSource}
	for i := range n {
		var lrc, yrc, tr, roma []string
		for l := range 3 + r.IntN(4) {
			at := 1000 + l*4000
			stamp := "[" + strconv.Itoa(at/60000) + fmt.Sprintf(":%02d.00]", at/1000%60)
			s := text()
			lrc = append(lrc, stamp+s)
			ys := s
			if r.IntN(5) == 0 {
				ys = text()
			}
			line := yrcLine(at, ys)
			if r.IntN(25) == 0 {
				line = strings.Replace(line, ",", ";", 1) // 行头认不出
			}
			yrc = append(yrc, line)
			trLine := stamp + "译文" + words[r.IntN(len(words))]
			if r.IntN(12) == 0 {
				trLine = stamp + "以下歌词翻译由文曲大模型提供"
			}
			tr, roma = append(tr, trLine), append(roma, stamp+"roma "+words[r.IntN(len(words))])
		}
		e := enrichEntry{LyricsSource: sources[r.IntN(len(sources))], Lyrics: bt(strings.Join(lrc, "\n")), DurationSecs: 200}
		if r.IntN(3) > 0 {
			e.LyricsYRC = bt(strings.Join(yrc, "\n"))
		}
		if r.IntN(2) == 0 {
			e.LyricsTr = bt(strings.Join(tr, "\n"))
		}
		if r.IntN(3) == 0 {
			e.LyricsRoma = bt(strings.Join(roma, "\n"))
		}
		if !e.LyricsYRC.IsZero() && r.IntN(4) == 0 {
			e.LyricsBG = bt("[1000,600](1600,200,0)slowly\n")
		}
		switch r.IntN(12) {
		case 0:
			e.ManualLyrics = true
		case 1:
			e.Instrumental = true
		case 2:
			e.ManualPickSHA = manualPickFingerprint(e.Lyrics.String())
			e.LyricsConfirmedSHA = e.ManualPickSHA
		case 3:
			e.Lyrics = bodyText{}
		}
		out[fmt.Sprintf("歌手%d|歌%d|专辑", i, i)] = e
	}
	return out
}

func TestLaunchMigrationsSameWithEvictedBodies(t *testing.T) {
	withTempLeanCache(t)
	withAccentCacheWords(t)
	withBodyEviction(t)
	steps := func() {
		migrateTranslationNotices()
		migrateWideWordGaps()
		migrateAccentSplits()
		migrateParenBackground()
	}
	entry := func(lrc, yrc string) enrichEntry {
		return enrichEntry{LyricsSource: "qq", Lyrics: bt(lrc), LyricsYRC: bt(yrc)}
	}
	const split = "[00:16.27]Aus der groß en traumfabrik"
	good := entry("[00:01.00]Die großen Träume", "")
	// 小库:证据只在一处、毛病只在一处,各走一条判据。随机的大库里这些会互相遮住。
	libs := []map[string]enrichEntry{
		{"证据在别人的整行里": entry(split, ""), "好的": good},
		{"证据在自己的逐字里": entry("[00:07.26]Und ein mä rchen voll musik",
			"[7260,1200](7260,200,0)Und (7460,200,0)ein (7660,200,0)mä(7860,200,0)rchen (8060,200,0)voll (8260,200,0)musik")},
		{"只坏了逐字": entry("[00:12.17]Was gibt's da zu grübeln", accentYRCOnly)},
		{"逐字证据在别人的整行里": entry("[00:01.00]plain words", yrcLine(1000, "groß en words")), "好的": good},
		{"行头认不出的那行才修得了": entry("[00:01.00]C'est la derni ère fois", "[1000;800](1000,200,0)groß (1200,200,0)en\n"+yrcLine(5000, "plain words")), "好的": good},
		{"只有逐字双空格": entry(wideGapLRCWant, wideGapYRC)},
		{"只有罗马音要清括号": func() enrichEntry {
			e := entry("[00:01.00]Kills me slowly", yrcLine(1000, "Kills me slowly"))
			e.LyricsBG, e.LyricsRoma = bt("[1000,600](1600,200,0)slowly\n"), bt("[00:01.00]kills me slowly (slowly)")
			return e
		}()},
		{"没有证据": entry(split, yrcLine(16270, "Aus der groß en traumfabrik"))},
	}
	handmade := len(libs)
	r := rand.New(rand.NewPCG(7, 11))
	for range 8 {
		libs = append(libs, randomScanLibrary(r, 60))
	}
	total := 0
	for round, lib := range libs {
		bodyEvictionOn.Store(false)
		bodyKeepReadBack.Store(false)
		enrichMu.Lock()
		enrichCache = newEnrichMap(0)
		enrichMu.Unlock()
		putEntriesForTest(enrichMapOf(maps.Clone(lib)))
		before := cacheJSONForTest(t)
		steps()
		want, wantWords := cacheJSONForTest(t), currentAccentCacheWords()

		loadEvictedForTest(t, enrichMapOf(maps.Clone(lib)))
		steps()
		got := cacheJSONForTest(t)
		changed := 0
		for k := range want {
			if got[k] != want[k] {
				t.Fatalf("第 %d 轮 %s:\n原来 %s\n正文常驻 %s\n正文退回 %s", round, k, before[k], want[k], got[k])
			}
			if want[k] != before[k] {
				changed++
			}
		}
		if round < handmade && (changed == 0) != (round == handmade-1) {
			t.Errorf("第 %d 个小库改动了 %d 条", round, changed)
		}
		total += changed
		if !reflect.DeepEqual(currentAccentCacheWords(), wantWords) {
			t.Fatalf("第 %d 轮:第二级证据词表不一样", round)
		}
	}
	if total < 100 {
		t.Fatalf("只改动了 %d 条,这份样本测不到东西", total)
	}
}

// 干净的库启动时一份正文都不读:四步扫描靠标记,导出靠合成的校验值。
func TestLaunchReadsNoBodiesWhenNothingChanged(t *testing.T) {
	withTempLeanCache(t)
	withAccentCacheWords(t)
	withBodyEviction(t)
	withLyricsWordFormats(t, lyricsWordTTML, lyricsWordYRC)
	saved := lyricsDirValue.Load()
	dir := t.TempDir()
	setLyricsDir(dir)
	resetLyricsFileStateForTest()
	t.Cleanup(func() { lyricsDirValue.Store(saved); resetLyricsFileStateForTest() })

	export := "[00:01.00]ni hao"
	withRoma := enrichEntry{LyricsSource: "qq", Lyrics: bt("[00:01.00]你好\n[00:03.00]再见"), LyricsRoma: bt("[00:01.00]nihao"),
		LyricsYRC: bt(yrcLine(1000, "你 好"))}
	const romaKey = "歌手丙|歌三|专辑"
	withRoma.LyricsRomaExport = &export
	withRoma.LyricsRomaExportSrc = exportRomaSource(romaKey, withRoma.Lyrics.String(), withRoma.LyricsRoma.String(), withRoma.LyricsYRC.String(), "", "", "")
	const editedKey, changedKey = "歌手甲|歌一|专辑", "歌手乙|歌二|专辑"
	lib := map[string]enrichEntry{
		editedKey:  {LyricsSource: "qq", Lyrics: bt("[00:01.00]Die großen Träume"), LyricsTr: bt("[00:01.00]大梦"), LyricsYRC: bt(yrcLine(1000, "Die großen Träume"))},
		changedKey: {LyricsSource: "netease", Lyrics: bt("[00:01.00]Kills me"), LyricsYRC: bt(yrcLine(1000, "Kills me")), LyricsBG: bt("[1000,600](1600,200,0)slowly\n")},
		romaKey:    withRoma,
		// 同名分组:文件名带哈希后缀
		"Same|Song|Album": {LyricsSource: "qq", Lyrics: bt("[00:01.00]one")},
		"same|song|album": {LyricsSource: "qq", Lyrics: bt("[00:01.00]two")},
	}
	loadEvictedForTest(t, enrichMapOf(lib))
	exportLyricsFiles()

	snapshot := func() map[string]string {
		files, err := readDirFiles(dir)
		if err != nil {
			t.Fatal(err)
		}
		out := map[string]string{}
		for _, f := range files {
			b, _ := os.ReadFile(filepath.Join(dir, f.Name()))
			out[f.Name()] = f.ModTime().String() + "\n" + string(b)
		}
		return out
	}
	first := snapshot()
	if len(first) < 13 {
		t.Fatalf("先导出一整份,只有 %d 个文件", len(first))
	}

	launch := func() int64 {
		restartEvictedForTest(t)
		resetLyricsFileStateForTest()
		before := bodyFileReads.Load()
		importLyricsFromFiles()
		migrateTranslationNotices()
		migrateWideWordGaps()
		migrateAccentSplits()
		migrateParenBackground()
		exportLyricsFiles()
		return bodyFileReads.Load() - before
	}
	if n := launch(); n != 0 {
		t.Errorf("什么都没变,却读了 %d 份正文", n)
	}
	if got := snapshot(); !reflect.DeepEqual(got, first) {
		t.Errorf("什么都没变,文件却变了")
	}

	// 手改过的、删掉的、内容变了的都照样处理,别的不动。
	edited := filepath.Join(dir, sanitizeLyricsFilename(editedKey)+".lrc")
	b, err := os.ReadFile(edited)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(edited, []byte(strings.Replace(string(b), "Träume", "Räume", 1)), 0o644); err != nil {
		t.Fatal(err)
	}
	future := time.Now().Add(time.Minute)
	_ = os.Chtimes(edited, future, future)
	gone := sanitizeLyricsFilename(romaKey) + ".roma.lrc"
	if err := os.Remove(filepath.Join(dir, gone)); err != nil {
		t.Fatal(err)
	}
	launch()
	enrichMu.Lock()
	e := enrichCache.at(editedKey)
	enrichMu.Unlock()
	if !strings.Contains(e.Lyrics.String(), "großen Räume") {
		t.Errorf("手改过的没读进来: %q", e.Lyrics)
	}
	got := snapshot()
	if strings.SplitN(got[gone], "\n", 2)[len(strings.SplitN(got[gone], "\n", 2))-1] != strings.SplitN(first[gone], "\n", 2)[1] {
		t.Errorf("删掉的那份没按导出读音补回: %q", got[gone])
	}

	enrichMu.Lock()
	c := enrichCache.at(changedKey)
	c.Lyrics, c.LyricsBG = bt("[00:01.00]Kills you"), bodyText{}
	c.LyricsYRC = bt(yrcLine(1000, "Kills you"))
	enrichCache.set(changedKey, c)
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	launch()
	after := snapshot()
	for name := range after {
		mine := strings.HasPrefix(name, sanitizeLyricsFilename(changedKey))
		if mine == (after[name] == got[name]) {
			t.Errorf("%s:该重写的没重写,或不该动的动了", name)
		}
	}

	// 跟从头导出到空文件夹的内容一致。
	fresh := t.TempDir()
	setLyricsDir(fresh)
	resetLyricsFileStateForTest()
	exportLyricsFiles()
	ents, _ := os.ReadDir(fresh)
	if len(ents) != len(after) {
		t.Fatalf("从头导出 %d 个文件,现有 %d 个", len(ents), len(after))
	}
	for _, f := range ents {
		b, _ := os.ReadFile(filepath.Join(fresh, f.Name()))
		if _, body, _ := strings.Cut(after[f.Name()], "\n"); body != string(b) {
			t.Errorf("%s 跟从头导出的不一样", f.Name())
		}
	}
}

// 只凭各段校验值合成的指纹,跟把正文拼起来直接算的逐位相同:存量记录里的指纹是后一种算的,差一位整库歌词文件都要重写。
func TestExportFingerprintsMatchPlainConcatenation(t *testing.T) {
	sum := func(parts ...string) uint32 { return max(crc32.ChecksumIEEE([]byte(strings.Join(parts, ""))), 1) }
	const z = "\x00"
	lrc, yrc, bg, tr, roma := "[00:01.00]词", "[1,2](1,2,0)词", "[1,2](1,2,0)bg", "[00:01.00]tr", "[00:01.00]roma"
	form, wform := string([]byte{parenBGFileFormVersion}), string([]byte{lyricsWordFileFormatVersion, parenBGFileFormVersion})
	if got, want := parenBGFileSource("头", "qq", lrc, yrc, bg), sum(form, "头", z, lrc, z, yrc, z, bg, z); got != want {
		t.Errorf("parenBGFileSource %08x,要 %08x", got, want)
	}
	if got, want := exportRomaSource("键", lrc, roma, yrc, bg, "かな", "ja"), sum("export-roma", "键", z, lrc, z, roma, z, yrc, z, bg, z, "かな", z, "ja", z); got != want {
		t.Errorf("exportRomaSource %08x,要 %08x", got, want)
	}
	in := lyricsWordFileInput{source: "qq", trLang: "zh", durationSecs: 200.6, lrc: lrc, nativeYRC: yrc, bg: bg, tr: tr, roma: roma}
	for f, tail := range map[lyricsWordFormat][]string{
		lyricsWordTTML: {tr, z, roma, z, "zh", z}, lyricsWordKRC: {tr, z}, lyricsWordQRC: {"201"}, lyricsWordYRC: nil, lyricsWordELRC: nil,
	} {
		parts := append([]string{wform, string(f), z, "头", z, "qq", z, lrc, z, yrc, z, bg, z}, tail...)
		if got, want := lyricsWordFileSource(f, "头", in), sum(parts...); got != want {
			t.Errorf("%s 的指纹 %08x,要 %08x", f, got, want)
		}
	}
}

// 快速读法跟 encoding/json 解出来的一样;形状稍有不同就退回 encoding/json,校验值对不上的一律不要。
func TestBodyFileDecodeMatchesEncodingJSON(t *testing.T) {
	body := enrichBody{Lyrics: "[00:01.00]a\"b\\c/<&>\t\r\n\u2028词👾\x01", LyricsTr: "tr", LyricsYRC: "[1,2](1,2,0)x", LyricsBG: "bg"}
	body.CRC = bodyCRCOf(body.fields())
	good, err := json.Marshal(body)
	if err != nil {
		t.Fatal(err)
	}
	crc := strconv.FormatUint(uint64(body.CRC), 10)
	js, plain := string(good), enrichBody{Lyrics: "ab"}
	plain.CRC = bodyCRCOf(plain.fields())
	pc := strconv.FormatUint(uint64(plain.CRC), 10)
	badUTF8 := enrichBody{Lyrics: "a\xffb"}
	badUTF8.CRC = bodyCRCOf(badUTF8.fields())
	fast := 0
	for name, data := range map[string]string{
		"引擎写的":      js,
		"带空白":       strings.Replace(js, ",", ", ", 1),
		"键大小写不同":    strings.Replace(js, `"lyrics"`, `"Lyrics"`, 1),
		"没见过的键":     strings.Replace(js, `{`, `{"future":[1,{"a":2}],`, 1),
		"重复的键后者为准":  `{"crc":` + pc + `,"lyrics":"x","lyrics":"ab"}`,
		"重复的 crc":   `{"crc":1,"crc":` + pc + `,"lyrics":"ab"}`,
		"代理对":       strings.Replace(js, "👾", `\ud83d\udc7e`, 1),
		"大写十六进制":    strings.Replace(js, `\u2028`, `\u2028\u00E9`, 1),
		"null":      `{"crc":` + pc + `,"lyrics":"ab","lyrics_tr":null}`,
		"多出内容":      js + "x",
		"结尾换行":      js + "\n",
		"截断":        js[:len(js)-3],
		"crc 不对":    strings.Replace(js, crc, "7", 1),
		"crc 是 0":   strings.Replace(js, crc, "0", 1),
		"crc 前导零":   strings.Replace(js, crc, "0"+crc, 1),
		"crc 超出":    strings.Replace(js, crc, "99999999999", 1),
		"crc 带小数":   strings.Replace(js, crc, crc+".0", 1),
		"没有 crc":    `{"lyrics":"ab"}`,
		"非法 UTF-8":  "{\"crc\":" + strconv.FormatUint(uint64(badUTF8.CRC), 10) + ",\"lyrics\":\"a\xffb\"}",
		"裸控制字符":     strings.Replace(js, `"tr"`, "\"t\nr\"", 1),
		"空对象":       `{}`,
		"空文件":       ``,
		"数组":        `[]`,
		"只到冒号":      `{"crc":`,
		"反斜杠收尾":     `{"lyrics":"a\`,
		"u 转义不够长":   `{"lyrics":"\u00`,
		"没有的转义":     `{"lyrics":"\x"}`,
		"字符串写成数字":   `{"crc":` + pc + `,"lyrics":1}`,
		"b 和 f 的转义": strings.Replace(js, `"tr"`, `"\b\f"`, 1),
	} {
		var want *enrichBody
		var ref enrichBody
		if json.Unmarshal([]byte(data), &ref) == nil && ref.CRC != 0 && bodyCRCOf(ref.fields()) == ref.CRC {
			want = &ref
		}
		if got := parseEnrichBody([]byte(data)); !reflect.DeepEqual(got, want) {
			t.Errorf("%s:解出 %+v,encoding/json 是 %+v", name, got, want)
		}
		var b bodyFileBuf
		if b.decodeFast([]byte(data)) {
			fast++
		}
	}
	var b bodyFileBuf
	if !b.decodeFast(good) {
		t.Error("引擎自己写的要走快速读法")
	}
	if fast == 0 || fast > 6 {
		t.Errorf("走快速读法的有 %d 种", fast)
	}
	// 任意位置截断都不能越界。
	for i := range good {
		_ = parseEnrichBody(good[:i])
	}
	// 比缓冲区大的文件整份读得回。
	big := enrichBody{Lyrics: strings.Repeat("[00:01.00]很长的一首\n", 20000)}
	path := filepath.Join(t.TempDir(), "b.json")
	writeBodyFileForTest(t, path, big)
	if got, err := readEnrichBodyChecked(path); err != nil || got == nil || got.Lyrics != big.Lyrics {
		t.Error("大文件没读全")
	}
	if got, err := readEnrichBodyChecked(path + ".none"); got != nil || err != nil {
		t.Errorf("不存在的文件: %v %v", got, err)
	}
}

// 标记没算过、正文又读不回来:当有,交给真去读的那一步报错。
func TestBodyFactUnreadableCountsAsPresent(t *testing.T) {
	b := &bodyBlob{n: 3}
	b.loc.Store(&bodyLoc{file: bodyPathOf(filepath.Join(t.TempDir(), "none.json"))})
	if u := (bodyText{b: b}); !u.may(bodyFactNotice) || !u.may(bodyFactWordWide) {
		t.Fatal("读不回来的正文不能当成没有")
	}
	if (bodyText{}).may(bodyFactNotice) {
		t.Fatal("没有正文就是没有")
	}
}

// 启动期间读回来的正文先留着,收尾时退回;收下的重音词也在那时清空。
func TestBodiesReadBackDuringLaunchAreKept(t *testing.T) {
	withTempLeanCache(t)
	withBodyEviction(t)
	const key = "甲|乙|丙"
	loadEvictedForTest(t, enrichMapOf(map[string]enrichEntry{key: {LyricsSource: "qq", Lyrics: bt("[00:01.00]für dich"), LyricsTr: bt("[00:01.00]给你")}}))
	enrichMu.Lock()
	e := enrichCache.at(key)
	enrichMu.Unlock()
	if e.Lyrics.resident() || e.LyricsTr.resident() {
		t.Fatal("补完正文就该退回")
	}
	_ = e.Lyrics.String()
	if !e.Lyrics.resident() || !e.LyricsTr.resident() {
		t.Fatal("启动期间读回来的整份都留着")
	}
	enableBodyEviction()
	if e.Lyrics.resident() || e.LyricsTr.resident() || takeAccentNotes() != nil {
		t.Fatal("启动收尾时退回、清掉收下的词")
	}
	clearBodyFileCacheForTest()
	if !e.Lyrics.EqualString("[00:01.00]für dich") || e.Lyrics.String() != "[00:01.00]für dich" || e.Lyrics.resident() {
		t.Fatal("之后读得回、不再留")
	}
}

// 要注音的文字一个都不能漏报;只有拉丁字母、标点和符号的不报,补扫才用不着读正文。
func TestReadingScriptSuspectCoversEveryReadingScript(t *testing.T) {
	tables := append([]*unicode.RangeTable{unicode.Han, unicode.Hiragana, unicode.Katakana, unicode.Hangul}, worldReadingScripts...)
	for r := rune(0x80); r <= unicode.MaxRune; r++ {
		if unicode.In(r, tables...) && !readingScriptSuspect("ab"+string(r)) {
			t.Fatalf("漏报 %U", r)
		}
	}
	if !readingScriptSuspect("♪사") || !readingScriptSuspect("—ก") {
		t.Fatal("标点、符号后面紧跟的字漏报")
	}
	if s := "[00:01.00]Déjà vu — “ça” … ♪ ñandú, straße’s"; readingScriptSuspect(s) {
		t.Fatalf("拉丁文字不该报: %q", s)
	}
}

// 退回的正文:没有要注音的文字、只看有没有内容时都不读小文件;有要注音的照样读。
func TestBackgroundScansReadOnlyNeededBodies(t *testing.T) {
	asked := map[string]bool{}
	withMissingRomaFixture(t, newEnrichMap(0), func(lyrics, _, _ string) (string, error) {
		asked[lyrics] = true
		return "", nil
	})
	withBodyEviction(t)
	dir := t.TempDir()
	texts := map[string]string{"A|en|X": "[00:01.00]hello world", "A|ko|X": "[00:01.00]사랑해요", "A|blank|X": " \n ",
		"A|yue|X": "[00:01.00]nei hou", "A|nan|X": "[00:01.00]li ho"}
	languages := map[string]string{"A|yue|X": songLanguageCantonese, "A|nan|X": songLanguageHokkien}
	enrichMu.Lock()
	for k, s := range texts {
		path := filepath.Join(dir, strings.Split(k, "|")[1]+".json")
		writeBodyFileForTest(t, path, enrichBody{Lyrics: s})
		enrichCache.set(k, enrichEntry{Lyrics: btFromSide([]byte(s), bodyPathOf(path), bodyFieldLyrics), SongLanguage: languages[k]})
	}
	entries := enrichCache.clone()
	enrichMu.Unlock()
	bodyFileReads.Store(0)
	for k, e := range entries.all() {
		if v := songVariantOf(k, e, false); v.evTrusted != (k != "A|blank|X") {
			t.Errorf("%s: evTrusted=%v", k, v.evTrusted)
		}
	}
	if n := bodyFileReads.Load(); n != 0 {
		t.Errorf("看有没有内容读了 %d 次正文", n)
	}
	for s, want := range map[string]bool{"": false, " \n\t": false, "\u3000\u00a0": false, "\u200b": true, " a": true} {
		if got := bt(s).hasText(); got != want || got != (strings.TrimSpace(s) != "") {
			t.Errorf("hasText(%q)=%v", s, got)
		}
	}
	backfillMissingRoma(context.Background())
	if n := bodyFileReads.Load(); n != 3 || len(asked) != 3 || !asked[texts["A|ko|X"]] || !asked[texts["A|yue|X"]] || !asked[texts["A|nan|X"]] {
		t.Errorf("只该读、只该问韩文、粤语、闽南语那三首: 读了 %d 次,问了 %v", n, asked)
	}
	missingRomaBarrenMu.Lock()
	_, noted := missingRomaBarren["A|en|X"]
	missingRomaBarrenMu.Unlock()
	if !noted {
		t.Error("没有要注音的文字的那首没记下,每一遍都会重看")
	}
}

// 只剩空白的正文当没有歌词:不算手改原件,也不搬给别的专辑;读不回来的同样当没有。
func TestBlankBodyCountsAsNoLyrics(t *testing.T) {
	withBodyEviction(t)
	manual := enrichEntry{Lyrics: bt(" \n"), ManualLyrics: true}
	if songShareManualOriginal(manual) {
		t.Error("只有空白的手改条目当成了原件")
	}
	manual.Lyrics = bt("[00:01.00]手改过的一句")
	if !songShareManualOriginal(manual) {
		t.Error("有词的手改条目没当成原件")
	}
	self := enrichEntry{DurationSecs: 200, LyricsScore: 10}
	blank := enrichEntry{Lyrics: bt(" \n"), DurationSecs: 200, LyricsScore: 90}
	if got := crossAlbumSiblingLyrics(enrichMapOf(map[string]enrichEntry{"a|t|典藏": blank}), "a|t|原版", self); got != "" {
		t.Errorf("搬了只有空白的兄弟 %q", got)
	}
	blank.Lyrics = bt("[00:01.00]兄弟的一句")
	if got := crossAlbumSiblingLyrics(enrichMapOf(map[string]enrichEntry{"a|t|典藏": blank}), "a|t|原版", self); got != "a|t|典藏" {
		t.Errorf("有词的兄弟没搬: %q", got)
	}
	path := filepath.Join(t.TempDir(), "gone.json")
	writeBodyFileForTest(t, path, enrichBody{Lyrics: "[00:01.00]读不回来的一句"})
	gone := bt("[00:01.00]读不回来的一句")
	locateBody(gone, path, bodyFieldLyrics)
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if gone.hasText() {
		t.Error("读不回来的当成了有词")
	}
}
