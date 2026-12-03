package main

import (
	"context"
	"encoding/json"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// anyListenLyricCell 按 any-listen 的存法拼 lyric 一格:每段是 JSON 引号包着、内含字面 \n 的
// 一份歌词,段前缀标轨(段 0 无前缀),段之间用真实换行分开。见 anylistenlyrics.go 文件头注。
func anyListenLyricCell(t *testing.T, plain, trans, word string) string {
	t.Helper()
	q := func(s string) string {
		b, err := json.Marshal(s)
		if err != nil {
			t.Fatalf("marshal %q: %v", s, err)
		}
		return string(b)
	}
	var segs []string
	if plain != "" {
		segs = append(segs, q(plain))
	}
	if trans != "" {
		segs = append(segs, "tlyric|"+q(trans))
	}
	if word != "" {
		segs = append(segs, "awlyric|"+q(word))
	}
	return strings.Join(segs, "\n")
}

// anyListenTestLyric 是 lyric 表的一行;typ 空为 raw,interval 空为 03:44。
type anyListenTestLyric struct {
	id, typ, name, singer, interval, lyric string
}

// withAnyListenData 建一个只有 lyric 表的临时库,把数据目录指过去。四元组是 id、name、singer、lyric(raw、03:44)。
func withAnyListenData(t *testing.T, rows ...[4]string) {
	t.Helper()
	out := make([]anyListenTestLyric, len(rows))
	for i, r := range rows {
		out[i] = anyListenTestLyric{id: r[0], name: r[1], singer: r[2], lyric: r[3]}
	}
	withAnyListenLyrics(t, out...)
}

// withAnyListenLyrics 同 withAnyListenData,每行的 type、interval 可以自己给;一个脚本一次写进去(sqliteBatch)。
func withAnyListenLyrics(t *testing.T, rows ...anyListenTestLyric) {
	t.Helper()
	dir := t.TempDir()
	saved := anyListenDataDirOverride
	anyListenDataDirOverride = dir
	t.Cleanup(func() { anyListenDataDirOverride = saved })
	var sql strings.Builder
	sql.WriteString(`CREATE TABLE "lyric" ("id" TEXT NOT NULL, "name" TEXT NOT NULL, "singer" TEXT, ` +
		`"interval" TEXT, "lyric" TEXT NOT NULL, "type" TEXT NOT NULL, UNIQUE("id","type") ON CONFLICT REPLACE);` + "\n")
	for _, r := range rows {
		typ, interval := r.typ, r.interval
		if typ == "" {
			typ = "raw"
		}
		if interval == "" {
			interval = "03:44"
		}
		sql.WriteString(`INSERT INTO lyric (id, name, singer, interval, lyric, type) VALUES (` + anyListenSQLString(r.id) + `, ` +
			anyListenSQLString(r.name) + `, ` + anyListenSQLString(r.singer) + `, ` + anyListenSQLString(interval) + `, ` +
			anyListenSQLString(r.lyric) + `, ` + anyListenSQLString(typ) + `);` + "\n")
	}
	if out, err := exec.Command("/usr/bin/sqlite3", anyListenDBPath(), sqliteBatch(sql.String())).CombinedOutput(); err != nil {
		t.Fatalf("建库: %v %s", err, out)
	}
}

func TestAnyListenSplitLyric(t *testing.T) {
	plain := "[ar:张杰]\n[00:29.635]握不紧那段过往\n[00:33.104]冥灭了结魄光芒"
	trans := "[00:29.635]握不紧那段过往(译)"
	word := "[ar:张杰]\n[00:29.635]<0,308>握<308,216>不<524,246>紧"
	gotP, gotT, _, gotW := anyListenSplitLyric(anyListenLyricCell(t, plain, trans, word))
	if gotP != plain || gotT != trans || gotW != word {
		t.Fatalf("三轨拆错:\nplain=%q\ntrans=%q\nword=%q", gotP, gotT, gotW)
	}
	// 音译那一段(rlyric|)单独成轨。
	roma := "[00:29.635]nigiru"
	if _, _, gotR, _ := anyListenSplitLyric(anyListenLyricCell(t, plain, "", "") + "\nrlyric|\"" + roma + "\""); gotR != roma {
		t.Fatalf("音译轨没拆出来: %q", gotR)
	}
	// 只有纯文本的行照常读出 plain,另两轨空。
	gotP, gotT, _, gotW = anyListenSplitLyric(anyListenLyricCell(t, plain, "", ""))
	if gotP != plain || gotT != "" || gotW != "" {
		t.Fatalf("只有纯文本时: plain=%q trans=%q word=%q", gotP, gotT, gotW)
	}
	// 段认不出(没有 JSON 引号、也没有前缀)就跳过,不整格报废。
	gotP, _, _, _ = anyListenSplitLyric("garbage\n" + anyListenLyricCell(t, plain, "", ""))
	if gotP != plain {
		t.Fatalf("坏段不该带垮好的: %q", gotP)
	}
}

func TestAnyListenWordsToYRC(t *testing.T) {
	// 行时间戳 + `<相对行首毫秒,时长>` 字标记 → YRC `[行始,行长](词始,词长,0)词`。
	in := "[00:29.635]<0,308>握<308,216>不\n[00:33.104]<0,400>冥<400,300>灭"
	got := anyListenWordsToYRC(in)
	want := "[29635,524](29635,308,0)握(29943,216,0)不\n[33104,700](33104,400,0)冥(33504,300,0)灭"
	if got != want {
		t.Fatalf("got\n%s\nwant\n%s", got, want)
	}
	// 没有字标记的行丢掉,整份都没有返回空。
	if got := anyListenWordsToYRC("[00:01.000]没有标记的一行"); got != "" {
		t.Fatalf("无字标记该返回空, got %q", got)
	}
	// \r\n 归一:库里的正文经 anyListenSplitLyric 的 JSON 解码后是真换行,但跨平台拷进来的
	// 可能还带 \r。字面 \n 不在这里管 —— 那一步在 JSON 解码时就做了。
	if got := anyListenWordsToYRC("[00:01.000]<0,100>一\r\n[00:02.000]<0,100>二"); !strings.Contains(got, "(2000,100,0)二") {
		t.Fatalf("CRLF 没归一: %q", got)
	}
}

func TestAnyListenIntervalSeconds(t *testing.T) {
	for in, want := range map[string]float64{"04:17": 257, "03:44": 224, "0:05": 5, "abc": 0, "1:99": 0, "": 0} {
		if got := anyListenIntervalSeconds(in); got != want {
			t.Errorf("anyListenIntervalSeconds(%q) = %v, want %v", in, got, want)
		}
	}
}

func TestAnyListenNormalizeTitle(t *testing.T) {
	// 库里同一首常带 "(Explicit)" 这类尾巴,系统会话报的是不带的那份。
	for in, want := range map[string]string{
		"Rolling in the Deep":            "rolling in the deep",
		"Rolling in the Deep (Explicit)": "rolling in the deep",
		"  Easy On Me  ":                 "easy on me",
		"三生三世 (《三生三世十里桃花》电视剧主题曲)": "三生三世",
	} {
		if got := anyListenNormalizeTitle(in); got != want {
			t.Errorf("anyListenNormalizeTitle(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestAnyListenLocalLyricsFor(t *testing.T) {
	ctx := context.Background()
	plain := "[00:29.635]握不紧那段过往\n[00:33.104]冥灭了结魄光芒"
	trans := "[00:29.635]握不紧那段过往(译)"
	word := "[00:29.635]<0,308>握<308,216>不<524,246>紧"
	withAnyListenData(t,
		[4]string{"kg_1", "Easy On Me", "Adele", anyListenLyricCell(t, plain, trans, word)},
		[4]string{"wy_2", "Easy On Me (Explicit)", "Adele", anyListenLyricCell(t, plain, "", "")},
		[4]string{"wy_3", "Hello", "Adele", anyListenLyricCell(t, plain, "", "")},
	)
	setNativeLyricSourcesForPlayer(spotifyBundleID)
	t.Cleanup(func() { setNativeLyricSourcesForPlayer("") })
	if _, ok := anyListenLocalLyricsFor(ctx, "Adele", "Easy On Me", 224); ok {
		t.Fatal("不是在用 any-listen 放,不该读")
	}
	setNativeLyricSourcesForPlayer(anyListenBundleID)
	r, ok := anyListenLocalLyricsFor(ctx, "Adele", "Easy On Me", 224)
	if !ok {
		t.Fatal("该读到")
	}
	if r.source != anyListenLocalLyricsSource || !r.identityFromLocalClient {
		t.Errorf("来源/身份不对: %+v", r)
	}
	if !strings.Contains(r.lyr, "握不紧那段过往") {
		t.Errorf("纯文本轨没读出来: %q", r.lyr)
	}
	if r.tr != trans {
		t.Errorf("译文轨没读出来: %q", r.tr)
	}
	if r.yrc == "" || !strings.Contains(r.yrc, "(29635,308,0)握") {
		t.Errorf("逐字没转成 YRC: %q", r.yrc)
	}
	if r.srcDur != 224 {
		t.Errorf("曲长没换算: %v", r.srcDur)
	}
	// 报的歌名带 "(Explicit)":表里两条都有,挑原样相等的那条(不挑带逐字的不带尾巴那条)。
	if r, ok := anyListenLocalLyricsFor(ctx, "Adele", "Easy On Me (Explicit)", 224); !ok || r.matchTitle != "Easy On Me (Explicit)" {
		t.Errorf("带版本尾巴的歌名该挑带尾巴的那条: ok=%v matchTitle=%q", ok, r.matchTitle)
	}
	// 报的歌名带尾巴、表里只有不带的:靠归一配上。
	if r, ok := anyListenLocalLyricsFor(ctx, "Adele", "Hello (Live)", 224); !ok || r.matchTitle != "Hello" {
		t.Errorf("表里只有不带尾巴的那条时靠归一配上: ok=%v matchTitle=%q", ok, r.matchTitle)
	}
	// 库里没有的:不硬凑。
	if _, ok := anyListenLocalLyricsFor(ctx, "Adele", "Not In The Library", 224); ok {
		t.Error("库里没有的歌不该认出来")
	}
	// 歌手对不上:不跨歌手捞。
	if _, ok := anyListenLocalLyricsFor(ctx, "Someone Else", "Easy On Me", 224); ok {
		t.Error("歌手不同不该读到")
	}
}

// 数据目录整个不存在:读不动当没有,不报错、不 panic。
func TestAnyListenLocalLyricsMissingDB(t *testing.T) {
	saved := anyListenDataDirOverride
	anyListenDataDirOverride = filepath.Join(t.TempDir(), "nope")
	defer func() { anyListenDataDirOverride = saved }()
	setNativeLyricSourcesForPlayer(anyListenBundleID)
	defer setNativeLyricSourcesForPlayer("")
	if _, ok := anyListenLocalLyricsFor(context.Background(), "Adele", "Easy On Me", 224); ok {
		t.Fatal("没有库时该当没有")
	}
}

// 同一首有几条:曲长对得上的那条优先,哪怕另一条带逐字(那条多半是别的版本,逐字时间轴对不上这一首)。
func TestAnyListenLocalLyricsPrefersMatchingDuration(t *testing.T) {
	ctx := context.Background()
	plain := "[00:01.000]第一句\n[00:05.000]第二句"
	word := "[00:01.000]<0,300>第<300,300>一<600,300>句"
	withAnyListenLyrics(t,
		anyListenTestLyric{id: "kg_1", name: "同名", singer: "歌手", lyric: anyListenLyricCell(t, plain, "", "")},
		anyListenTestLyric{id: "wy_2", name: "同名", singer: "歌手", interval: "05:30", lyric: anyListenLyricCell(t, plain, "", word)},
	)
	setNativeLyricSourcesForPlayer(anyListenBundleID)
	t.Cleanup(func() { setNativeLyricSourcesForPlayer("") })
	r, ok := anyListenLocalLyricsFor(ctx, "歌手", "同名", 224)
	if !ok {
		t.Fatal("该读到")
	}
	if r.srcDur != 224 || r.yrc != "" {
		t.Errorf("该挑曲长 224 秒、没有逐字的那条,挑到的是曲长 %v、逐字 %q", r.srcDur, r.yrc)
	}
}

// 歌名原样相等的那条压过只在归一后相等、带逐字的那条:放「Song (Live)」读 Live 那份,放「Song」读录音室那份。见 09 章决策 510。
func TestAnyListenLocalLyricsPrefersExactTitle(t *testing.T) {
	ctx := context.Background()
	studio := "[00:01.000]studio line"
	live := "[00:01.000]live line"
	withAnyListenLyrics(t,
		anyListenTestLyric{id: "wy_1", name: "Song", singer: "Singer",
			lyric: anyListenLyricCell(t, studio, "", "[00:01.000]<0,300>studio<300,300> line")},
		anyListenTestLyric{id: "wy_2", name: "Song (Live)", singer: "Singer", lyric: anyListenLyricCell(t, live, "", "")},
	)
	setNativeLyricSourcesForPlayer(anyListenBundleID)
	t.Cleanup(func() { setNativeLyricSourcesForPlayer("") })
	if r, ok := anyListenLocalLyricsFor(ctx, "Singer", "Song (Live)", 224); !ok || r.matchTitle != "Song (Live)" || r.lyr != live {
		t.Errorf("放 Live 版该读 Live 那条: ok=%v matchTitle=%q lyr=%q", ok, r.matchTitle, r.lyr)
	}
	if r, ok := anyListenLocalLyricsFor(ctx, "Singer", "song", 224); !ok || r.matchTitle != "Song" || r.lyr != studio {
		t.Errorf("放不带括号的该读不带括号那条(大小写不算): ok=%v matchTitle=%q lyr=%q", ok, r.matchTitle, r.lyr)
	}
}

// 用户在它里面改过的那份(edited)压过同一个 id 带逐字的原版,同它自己界面上显示的;别的 id 照常比。见 09 章决策 510。
func TestAnyListenLocalLyricsPrefersEdited(t *testing.T) {
	ctx := context.Background()
	withAnyListenLyrics(t,
		anyListenTestLyric{id: "wy_1", name: "Song", singer: "Singer",
			lyric: anyListenLyricCell(t, "[00:01.000]raw line", "", "[00:01.000]<0,300>raw<300,300> line")},
		anyListenTestLyric{id: "wy_1", typ: "edited", name: "Song", singer: "Singer", lyric: anyListenLyricCell(t, "[00:01.000]edited line", "", "")},
	)
	setNativeLyricSourcesForPlayer(anyListenBundleID)
	t.Cleanup(func() { setNativeLyricSourcesForPlayer("") })
	r, ok := anyListenLocalLyricsFor(ctx, "Singer", "Song", 224)
	if !ok || r.lyr != "[00:01.000]edited line" || r.yrc != "" {
		t.Errorf("改过的那份该压过原版: ok=%v lyr=%q yrc=%q", ok, r.lyr, r.yrc)
	}
	rows := anyListenEditedOverRaw([]anyListenLyricRow{{ID: "a", Type: "raw"}, {ID: "b", Type: "raw"}, {ID: "a", Type: "edited"}})
	if len(rows) != 2 || rows[0].ID != "b" || rows[1].Type != "edited" {
		t.Errorf("只丢有 edited 的那个 id 的原版: %+v", rows)
	}
}

// 它开播后才联网取词、存进库:首次解析时库里没有,之后有了 → 起一轮升级(只来一次);见过它那份的不起。见 09 章决策 510。
func TestAnyListenLyricsAvailableAndRecheck(t *testing.T) {
	setNativeLyricSourcesForPlayer(anyListenBundleID)
	t.Cleanup(func() { setNativeLyricSourcesForPlayer("") })
	resetMemo := func() {
		anyListenLyricsAvailMu.Lock()
		anyListenLyricsAvailMemo = map[string]anyListenLyricsAvail{}
		anyListenLyricsAvailMu.Unlock()
	}
	resetMemo()
	t.Cleanup(resetMemo)
	withAnyListenLyrics(t)
	if anyListenLyricsAvailable(anyListenBundleID, "Singer", "Song", 224) {
		t.Fatal("库里还没有这首的词")
	}
	anyListenLyricsAvailMu.Lock()
	first := anyListenLyricsAvailMemo["Singer\x00Song"]
	anyListenLyricsAvailMu.Unlock()
	if first.ok || first.misses != 1 || time.Until(first.until) > anyListenLyricsMissingTTL {
		t.Fatalf("没有的结论只记几秒: %+v", first)
	}
	// 它取到词、存进库之后(没有的结论过期了)再问就有了。
	withAnyListenLyrics(t, anyListenTestLyric{id: "wy_1", name: "Song", singer: "Singer", lyric: anyListenLyricCell(t, "[00:01.000]x", "", "")})
	resetMemo()
	if !anyListenLyricsAvailable(anyListenBundleID, "Singer", "Song", 224) {
		t.Fatal("库里有了")
	}
	if anyListenLyricsAvailable(lxMusicBundleID, "Singer", "Song", 224) {
		t.Fatal("不是它在放,不算")
	}
	for misses, want := range map[int]time.Duration{1: 5 * time.Second, 2: 10 * time.Second, 5: time.Minute, 50: time.Minute} {
		if got := anyListenLyricsMissingTTLFor(misses); got != want {
			t.Errorf("第 %d 次落空记 %v,want %v", misses, got, want)
		}
	}

	e := enrichEntry{Lyrics: bt("[00:01.00]x"), LyricsSource: "qq", LyricsSourcesSeen: []string{"qq"}, LyricsSourcesResponded: []string{"qq"}}
	for name, c := range map[string]struct {
		e                                   enrichEntry
		bundle                              string
		pinned, auto, available, wantWorthy bool
	}{
		"预解析时没有、现在有了": {e, anyListenBundleID, false, true, true, true},
		"别的播放器":       {e, lxMusicBundleID, false, true, true, false},
		"关了自动升级":      {e, anyListenBundleID, false, false, true, false},
		"用户选定了源":      {e, anyListenBundleID, true, true, true, false},
		"它库里没词":       {e, anyListenBundleID, false, true, false, false},
		"已经见过它那份":     {enrichEntry{LyricsSourcesSeen: []string{anyListenLocalLyricsSource}}, anyListenBundleID, false, true, true, false},
		"它那份回过话":      {enrichEntry{LyricsSourcesResponded: []string{anyListenLocalLyricsSource}}, anyListenBundleID, false, true, true, false},
		"手改过":         {enrichEntry{ManualLyrics: true}, anyListenBundleID, false, true, true, false},
		"纯音乐":         {enrichEntry{Instrumental: true}, anyListenBundleID, false, true, true, false},
		"重试到上限":       {enrichEntry{LyricsRetryCount: lyricsRetryMaxAttempts}, anyListenBundleID, false, true, true, false},
	} {
		if got := anyListenLyricsWorthRecheck(c.e, c.bundle, c.pinned, c.auto, c.available); got != c.wantWorthy {
			t.Errorf("%s: got %v", name, got)
		}
	}

	// 接进 lyricsRecheck:这一拍起一轮、理由记成 anylisten;起过之后同一条不再起。
	saved, savedRechecked := features(), anyListenLyricsRechecked
	anyListenLyricsRechecked = map[string]bool{}
	t.Cleanup(func() { setFeatures(saved); anyListenLyricsRechecked = savedRechecked })
	featuresRef().LyricsAutoUpgrade = true
	featuresRef().LyricsSources = map[string]bool{"qq": true}
	const key = "singer|song|"
	scene := lyricsRecheckScene{bundleID: anyListenBundleID, anyListenLyrics: true}
	r := lyricsRecheckForLocked(key, e, scene)
	if !r.due() || r.String() != "anylisten" {
		t.Fatalf("开播后库里有了该起一轮: %+v (%q)", r, r.String())
	}
	r.consumeLocked(key)
	if again := lyricsRecheckForLocked(key, e, scene); again.anyListen {
		t.Errorf("只来一次: %+v", again)
	}
	if r := lyricsRecheckForLocked("other|song|", e, lyricsRecheckScene{bundleID: anyListenBundleID}); r.anyListen {
		t.Errorf("库里没词不起: %+v", r)
	}
}

// 同一首在它库里有几个平台的行,用户在正在放的那个平台的行上改过歌词:读改过的那份,不读另一个平台带逐字的原版。
// 队列认不出正在放的是哪一条时照旧按打分挑。见 02 章决策 333。
func TestAnyListenLocalLyricsPrefersPlayingIDEdited(t *testing.T) {
	ctx := context.Background()
	withAnyListenQueue(t, []anyListenTestRow{{name: "Song", singer: "Singer"}, {name: "Other", singer: "某人"}}, 0, "id-a", "")
	cell := func(text, word string) string { return anyListenLyricCell(t, text, "", word) }
	var sql strings.Builder
	for _, r := range []anyListenTestLyric{
		{id: "id-a", typ: "raw", name: "Song", singer: "Singer", lyric: cell("[00:01.000]kg raw", "[00:01.000]<0,300>kg<300,300> raw")},
		{id: "id-a", typ: "edited", name: "Song", singer: "Singer", lyric: cell("[00:01.000]kg edited", "")},
		{id: "wy_2", typ: "raw", name: "Song", singer: "Singer", lyric: cell("[00:01.000]wy raw", "[00:01.000]<0,300>wy<300,300> raw")},
	} {
		sql.WriteString(`INSERT INTO lyric (id, name, singer, interval, lyric, type) VALUES (` + anyListenSQLString(r.id) + `, ` +
			anyListenSQLString(r.name) + `, ` + anyListenSQLString(r.singer) + `, '03:44', ` + anyListenSQLString(r.lyric) + `, ` +
			anyListenSQLString(r.typ) + `);`)
	}
	if out, err := exec.Command("/usr/bin/sqlite3", anyListenDBPath(), sqliteBatch(sql.String())).CombinedOutput(); err != nil {
		t.Fatalf("写歌词: %v %s", err, out)
	}
	setNativeLyricSourcesForPlayer(anyListenBundleID)
	t.Cleanup(func() { setNativeLyricSourcesForPlayer("") })
	if r, ok := anyListenLocalLyricsFor(ctx, "Singer", "Song", 224); !ok || r.lyr != "[00:01.000]kg edited" || r.yrc != "" {
		t.Errorf("读正在放的那一条改过的那份: ok=%v lyr=%q yrc=%q", ok, r.lyr, r.yrc)
	}
	q := `UPDATE play_list_music_info SET name = 'Song 2' WHERE item_id = 'item-a';`
	if out, err := exec.Command("/usr/bin/sqlite3", anyListenDBPath(), q).CombinedOutput(); err != nil {
		t.Fatalf("改队列: %v %s", err, out)
	}
	if r, ok := anyListenLocalLyricsFor(ctx, "Singer", "Song", 224); !ok || r.lyr != "[00:01.000]wy raw" {
		t.Errorf("队列认不出时照旧按打分挑(带逐字的多一分): ok=%v lyr=%q", ok, r.lyr)
	}
}

// 「本机现在有没有词」只在补查还用得上时查:条目已经见过它那份、这次进程里已经补查过的,下一拍不再起 sqlite3。见 02 章决策 333。
func TestStoredPlayerLyricsQueriedOnlyWhileRecheckPossible(t *testing.T) {
	saved, savedRechecked := features(), anyListenLyricsRechecked
	anyListenLyricsRechecked = map[string]bool{}
	storedPlayerLyricsWantMu.Lock()
	savedWant := storedPlayerLyricsWant
	storedPlayerLyricsWant = map[string]bool{}
	storedPlayerLyricsWantMu.Unlock()
	t.Cleanup(func() {
		setFeatures(saved)
		anyListenLyricsRechecked = savedRechecked
		storedPlayerLyricsWantMu.Lock()
		storedPlayerLyricsWant = savedWant
		storedPlayerLyricsWantMu.Unlock()
	})
	featuresRef().LyricsAutoUpgrade = true
	withAnyListenLyrics(t)
	queries := func() int {
		storedPlayerLyricsWantMu.Lock()
		defer storedPlayerLyricsWantMu.Unlock()
		return storedPlayerLyricsQueries
	}
	const key = "singer|song|"
	note := func(e enrichEntry) {
		enrichMu.Lock()
		noteStoredPlayerLyricsWantLocked(key, e, anyListenBundleID, "Singer", "Song", false)
		enrichMu.Unlock()
	}
	ask := func() int {
		before := queries()
		storedPlayerLyricsAvailable(anyListenBundleID, "Singer", "Song", 224)
		return queries() - before
	}
	if ask() != 1 {
		t.Fatal("新的一首没有结论,照查")
	}
	note(enrichEntry{LyricsSourcesSeen: []string{anyListenLocalLyricsSource}})
	if ask() != 0 {
		t.Error("条目已经见过它那份:不再查")
	}
	fresh := enrichEntry{Lyrics: bt("[00:01.00]x"), LyricsSource: "qq", LyricsSourcesSeen: []string{"qq"}, LyricsSourcesResponded: []string{"qq"}}
	note(fresh)
	if ask() != 1 {
		t.Error("没见过它那份、还没补查过:照查")
	}
	anyListenLyricsRechecked[key] = true
	note(fresh)
	if ask() != 0 {
		t.Error("这次进程里已经补查过:不再查")
	}
	if lx, al := storedPlayerLyricsAvailable(appleMusicBundleID, "Singer", "Song", 224); lx || al {
		t.Error("别的播放器不查")
	}
	src := readSource(t, "enrich.go")
	if !containsCode(src, "lxMusicLyricsAvail, anyListenLyricsAvail := storedPlayerLyricsAvailable(bundleID, artist, title, durationSecs)") ||
		!containsCode(src, "noteStoredPlayerLyricsWantLocked(key, e, bundleID, artist, title, pinned)") {
		t.Error("trackEnrichment 锁外按上一拍的结论查、分支链之后记下这一拍的结论")
	}
}
