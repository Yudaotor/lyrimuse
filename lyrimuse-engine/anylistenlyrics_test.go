package main

import (
	"context"
	"encoding/json"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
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

// withAnyListenData 建一个只有 lyric 表的临时库,把数据目录指过去。
func withAnyListenData(t *testing.T, rows ...[4]string) {
	t.Helper()
	dir := t.TempDir()
	saved := anyListenDataDirOverride
	anyListenDataDirOverride = dir
	t.Cleanup(func() { anyListenDataDirOverride = saved })
	db := anyListenDBPath()
	schema := `CREATE TABLE "lyric" ("id" TEXT NOT NULL, "name" TEXT NOT NULL, "singer" TEXT, ` +
		`"interval" TEXT, "lyric" TEXT NOT NULL, "type" TEXT NOT NULL, UNIQUE("id","type") ON CONFLICT REPLACE);`
	if out, err := exec.Command("/usr/bin/sqlite3", db, schema).CombinedOutput(); err != nil {
		t.Fatalf("建表: %v %s", err, out)
	}
	for i, r := range rows {
		// id、name、singer、lyric 四元组;interval 单独由调用方塞进 name 前不好拼,这里用固定值再 UPDATE。
		q := `INSERT INTO lyric (id, name, singer, interval, lyric, type) VALUES (` +
			anyListenSQLString(r[0]) + `, ` + anyListenSQLString(r[1]) + `, ` + anyListenSQLString(r[2]) +
			`, '03:44', ` + anyListenSQLString(r[3]) + `, 'raw');`
		if out, err := exec.Command("/usr/bin/sqlite3", db, q).CombinedOutput(); err != nil {
			t.Fatalf("插入第 %d 行: %v %s", i, err, out)
		}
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
	// 只有纯文本的行(本机 10 行是这种)照常读出 plain,另两轨空。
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
	// 带 "(Explicit)" 的那条也能靠归一配上(系统会话报的是不带尾巴的)。
	if _, ok := anyListenLocalLyricsFor(ctx, "Adele", "Easy On Me (Explicit)", 224); !ok {
		t.Error("带版本尾巴的歌名该配得上")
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
	withAnyListenData(t,
		[4]string{"kg_1", "同名", "歌手", anyListenLyricCell(t, plain, "", "")},
		[4]string{"wy_2", "同名", "歌手", anyListenLyricCell(t, plain, "", word)},
	)
	q := `UPDATE lyric SET interval = '05:30' WHERE id = 'wy_2';`
	if out, err := exec.Command("/usr/bin/sqlite3", anyListenDBPath(), q).CombinedOutput(); err != nil {
		t.Fatalf("改曲长: %v %s", err, out)
	}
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
