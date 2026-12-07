package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

// anyListenTestRow 是插进测试队列的一条。path 非空时写进 meta.filePath(在线歌曲带路径的反例也这样造)。
type anyListenTestRow struct {
	name, singer, album string
	local, playLater    bool
	played              bool
	path                string
	// unparsed:队列这条按「加本机文件不解析」写(meta.unparsed = true)。list 非空时列表 my_list_music_info 里插同 id 的一条,
	// list.unparsed 为 false 就是它开播时解析后写回的那份。
	unparsed bool
	list     *anyListenTestListRow
}

type anyListenTestListRow struct {
	name, singer, album string
	unparsed            bool
}

// withAnyListenQueue 建一份有 play_list_music_info、my_list_music_info、metadata、dislike_list、lyric 五张表的临时库(表结构照它的 tables.ts),
// 按顺序插 rows,play_info 指到 index / lastTrackID(lastTrackID 为 "-" 时写 null),method 写进 config.json。
// 每条的 id 是 "id-<下标>";本机文件的 id 跟它一样是路径。
func withAnyListenQueue(t *testing.T, rows []anyListenTestRow, index int, lastTrackID, method string, dislike ...string) {
	t.Helper()
	dir := t.TempDir()
	savedDir, savedCfg := anyListenDataDirOverride, anyListenConfigPathOverride
	anyListenDataDirOverride, anyListenConfigPathOverride = dir, ""
	t.Cleanup(func() { anyListenDataDirOverride, anyListenConfigPathOverride = savedDir, savedCfg })
	anyListenLocalFileMu.Lock()
	anyListenLocalFileMemo.key, anyListenLocalFileMemo.path, anyListenLocalFileMemo.stamp = "", "", ""
	anyListenLocalFileMemo.found = false
	anyListenLocalFileMu.Unlock()
	var sql strings.Builder
	sql.WriteString(`CREATE TABLE "play_list_music_info" ("item_id" string NOT NULL, "position" INTEGER NOT NULL, ` +
		`"played" INTEGER NOT NULL, "play_later" INTEGER NOT NULL, "source" INTEGER NOT NULL, "id" TEXT NOT NULL, ` +
		`"list_id" TEXT NOT NULL, "name" TEXT NOT NULL, "singer" TEXT NOT NULL, "interval" TEXT, "is_local" INTEGER NOT NULL, ` +
		`"meta" TEXT NOT NULL, UNIQUE("item_id"));` +
		`CREATE TABLE "my_list_music_info" ("id" TEXT NOT NULL, "list_id" TEXT NOT NULL, "name" TEXT NOT NULL, ` +
		`"singer" TEXT NOT NULL, "interval" TEXT, "is_local" INTEGER NOT NULL, "meta" TEXT NOT NULL, ` +
		`UNIQUE("id","list_id") ON CONFLICT REPLACE);` +
		`CREATE TABLE "metadata" ("field_name" TEXT NOT NULL UNIQUE ON CONFLICT REPLACE, "field_value" TEXT NOT NULL);` +
		`CREATE TABLE "dislike_list" ("type" TEXT NOT NULL, "content" TEXT NOT NULL, "meta" TEXT);` +
		`CREATE TABLE "lyric" ("id" TEXT NOT NULL, "name" TEXT NOT NULL, "singer" TEXT, "interval" TEXT, "lyric" TEXT NOT NULL, ` +
		`"type" TEXT NOT NULL, UNIQUE("id","type") ON CONFLICT REPLACE);`)
	b := func(v bool) string {
		if v {
			return "1"
		}
		return "0"
	}
	for i, r := range rows {
		meta := map[string]any{"albumName": r.album}
		id := "id-" + string(rune('a'+i))
		if r.path != "" {
			meta["filePath"] = r.path
		}
		if r.local {
			id = r.path
		}
		if r.unparsed {
			meta["unparsed"] = true
		}
		m, _ := json.Marshal(meta)
		if l := r.list; l != nil {
			lm, _ := json.Marshal(map[string]any{"albumName": l.album, "filePath": r.path, "unparsed": l.unparsed})
			sql.WriteString(`INSERT INTO my_list_music_info VALUES (` + anyListenSQLString(id) + `, 'love', ` + anyListenSQLString(l.name) +
				`, ` + anyListenSQLString(l.singer) + `, '00:30', ` + b(r.local) + `, ` + anyListenSQLString(string(lm)) + `);`)
		}
		sql.WriteString(`INSERT INTO play_list_music_info VALUES (` + anyListenSQLString("item-"+string(rune('a'+i))) + `, ` +
			string(rune('0'+i)) + `, ` + b(r.played) + `, ` + b(r.playLater) + `, 0, ` + anyListenSQLString(id) + `, 'love', ` +
			anyListenSQLString(r.name) + `, ` + anyListenSQLString(r.singer) + `, '03:20', ` + b(r.local) + `, ` +
			anyListenSQLString(string(m)) + `);`)
	}
	last := "null"
	if lastTrackID != "-" {
		lb, _ := json.Marshal(lastTrackID)
		last = string(lb)
	}
	info := `{"index":` + string(rune('0'+index)) + `,"time":0,"maxTime":200,"historyIndex":-1,"lastTrackId":` + last + `,"isLinkedList":true}`
	if index < 0 {
		info = `{"index":-1,"time":0,"maxTime":0,"historyIndex":-1,"lastTrackId":null,"isLinkedList":true}`
	}
	sql.WriteString(`INSERT INTO metadata VALUES ('play_info', ` + anyListenSQLString(info) + `);`)
	for _, d := range dislike {
		sql.WriteString(`INSERT INTO dislike_list VALUES ('music', ` + anyListenSQLString(d) + `, NULL);`)
	}
	if out, err := exec.Command("/usr/bin/sqlite3", anyListenDBPath(), sqliteBatch(sql.String())).CombinedOutput(); err != nil {
		t.Fatalf("建库: %v %s", err, out)
	}
	if method != "" {
		cfg := `{"version":"1","setting":{"player.togglePlayMethod":` + `"` + method + `"}}`
		if err := os.WriteFile(filepath.Join(dir, "config.json"), []byte(cfg), 0o644); err != nil {
			t.Fatal(err)
		}
	}
}

// anyListenTestFile 在临时目录建一个空的音频文件,返回绝对路径。
func anyListenTestFile(t *testing.T, name string) string {
	t.Helper()
	p := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(p, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	return p
}

func anyListenTitles(ts []upcomingTrack) string {
	var out []string
	for _, x := range ts {
		out = append(out, x.title)
	}
	return strings.Join(out, ",")
}

func TestAnyListenUpcomingQueue(t *testing.T) {
	a, b, d := anyListenTestFile(t, "A.flac"), anyListenTestFile(t, "B.flac"), anyListenTestFile(t, "D.mp3")
	base := []anyListenTestRow{
		{name: "A", singer: "某人", local: true, path: a},
		{name: "B", singer: "某人", album: "本机专辑", local: true, path: b},
		{name: "C", singer: "在线歌手", album: "在线专辑"},
		{name: "D", singer: "某人", local: true, path: d},
	}

	t.Run("列表循环从当前往后、到末尾接回开头,本机文件带路径、在线歌不带", func(t *testing.T) {
		withAnyListenQueue(t, base, 2, "id-c", "")
		got, ok := anyListenUpcoming("在线歌手", "C", 5)
		if !ok || anyListenTitles(got) != "D,A,B" {
			t.Fatalf("got %q ok=%v", anyListenTitles(got), ok)
		}
		if got[0].path != d || got[2].path != b || got[2].album != "本机专辑" {
			t.Errorf("本机文件的路径、专辑: %+v", got)
		}
		// play_info 还停在上一首(换歌后约 0.5 秒才写盘):按认出来的这首往后推。
		got, _ = anyListenUpcoming("某人", "B", 5)
		if anyListenTitles(got) != "C,D,A" || got[0].path != "" || got[0].album != "在线专辑" || got[0].artist != "在线歌手" {
			t.Errorf("下一首是在线歌:不带路径,歌手专辑照它的: %+v", got)
		}
	})

	t.Run("列表顺序放到最后没有下一首,单曲循环、none 也没有,都不退回同专辑", func(t *testing.T) {
		for _, method := range []string{"list", "singleLoop", "none"} {
			withAnyListenQueue(t, base, 3, d, method)
			got, ok := anyListenUpcoming("某人", "D", 5)
			if !ok || len(got) != 0 {
				t.Errorf("%s: got %q ok=%v", method, anyListenTitles(got), ok)
			}
		}
		withAnyListenQueue(t, base, 0, a, "list")
		if got, _ := anyListenUpcoming("某人", "A", 2); anyListenTitles(got) != "B,C" {
			t.Errorf("列表顺序、取两首: %q", anyListenTitles(got))
		}
	})

	t.Run("稍后播放排在列表前面;正在放稍后播放时列表从上一首列表曲目往后接", func(t *testing.T) {
		rows := append([]anyListenTestRow{
			{name: "P1", singer: "插队", playLater: true},
			{name: "P2", singer: "插队", playLater: true},
		}, base...)
		withAnyListenQueue(t, rows, 3, b, "")
		if got, _ := anyListenUpcoming("某人", "B", 5); anyListenTitles(got) != "P1,P2,C,D,A" {
			t.Errorf("在放列表曲目: %q", anyListenTitles(got))
		}
		withAnyListenQueue(t, rows, 0, b, "")
		if got, _ := anyListenUpcoming("插队", "P1", 5); anyListenTitles(got) != "P2,C,D,A,B" {
			t.Errorf("在放稍后播放: %q", anyListenTitles(got))
		}
		withAnyListenQueue(t, rows, 0, "-", "singleLoop")
		if got, _ := anyListenUpcoming("插队", "P1", 5); anyListenTitles(got) != "P2" {
			t.Errorf("单曲循环也先放完稍后播放,列表那段不推: %q", anyListenTitles(got))
		}
	})

	t.Run("不喜欢的列表曲目跳过,正在放的那首命中也照样认", func(t *testing.T) {
		withAnyListenQueue(t, base, 0, a, "", "C@在线歌手", "A")
		got, ok := anyListenUpcoming("某人", "A", 5)
		if !ok || anyListenTitles(got) != "B,D" {
			t.Errorf("got %q ok=%v", anyListenTitles(got), ok)
		}
	})

	t.Run("随机:只交还没放过的,不含正在放的", func(t *testing.T) {
		rows := []anyListenTestRow{
			{name: "A", singer: "某人", played: true},
			{name: "B", singer: "某人"},
			{name: "C", singer: "某人", played: true},
			{name: "D", singer: "某人"},
		}
		withAnyListenQueue(t, rows, 1, "id-b", "random")
		got, ok := anyListenUpcoming("某人", "B", 5)
		if !ok || anyListenTitles(got) != "D" {
			t.Errorf("got %q ok=%v", anyListenTitles(got), ok)
		}
		rows[3].played = true
		withAnyListenQueue(t, rows, 1, "id-b", "random")
		if got, _ := anyListenUpcoming("某人", "B", 5); anyListenTitles(got) != "A,C,D" {
			t.Errorf("都放过了从整个列表交: %q", anyListenTitles(got))
		}
	})

	t.Run("队列空、当前这首不在队列里、没有库:退回同专辑预取", func(t *testing.T) {
		withAnyListenQueue(t, nil, -1, "-", "")
		if got, ok := anyListenUpcoming("某人", "A", 5); ok || got != nil {
			t.Errorf("队列空: %v %v", got, ok)
		}
		withAnyListenQueue(t, base, 0, a, "")
		if got, ok := anyListenUpcoming("别人", "不在队列里", 5); ok || got != nil {
			t.Errorf("不在队列里: %v %v", got, ok)
		}
		anyListenDataDirOverride = t.TempDir()
		if got, ok := anyListenUpcoming("某人", "A", 5); ok || got != nil {
			t.Errorf("没有库: %v %v", got, ok)
		}
	})

	t.Run("play_info 的 index 指着同名的另一条时按它认", func(t *testing.T) {
		rows := []anyListenTestRow{
			{name: "A", singer: "某人"}, {name: "X", singer: "某人"}, {name: "A", singer: "某人"}, {name: "Y", singer: "某人"},
		}
		withAnyListenQueue(t, rows, 2, "id-c", "")
		if got, _ := anyListenUpcoming("某人", "A", 2); anyListenTitles(got) != "Y,A" {
			t.Errorf("got %q", anyListenTitles(got))
		}
	})
}

// 加本机文件时它不解析,开播才解析、只写回列表:队列那条还是文件名、歌手空,系统会话报的是解析后的。按列表里那条认。
func TestAnyListenQueueUsesParsedListInfo(t *testing.T) {
	a, b, c := anyListenTestFile(t, "AL rename1.flac"), anyListenTestFile(t, "B 文件名.flac"), anyListenTestFile(t, "C.flac")
	rows := []anyListenTestRow{
		{name: "AL rename1", local: true, path: a, unparsed: true,
			list: &anyListenTestListRow{name: "改名后", singer: "甲、乙", album: "解析出的专辑"}},
		{name: "B 文件名", local: true, path: b, unparsed: true, list: &anyListenTestListRow{name: "B 列表里没解析的", unparsed: true}},
		{name: "C", singer: "某人", local: true, path: c, list: &anyListenTestListRow{name: "列表里另一个名", singer: "别人"}},
		{name: "D 空名", local: true, path: anyListenTestFile(t, "D 空名.flac"), unparsed: true, list: &anyListenTestListRow{}},
	}
	withAnyListenQueue(t, rows, 0, a, "")
	if got := anyListenLocalFilePath("甲、乙", "改名后", 30); got != a {
		t.Errorf("按列表里解析后的歌名歌手认出队列那条: %q", got)
	}
	got, ok := anyListenUpcoming("甲、乙", "改名后", 5)
	if !ok || anyListenTitles(got) != "B 文件名,C,D 空名" {
		t.Errorf("列表那条没解析过的照队列、队列那条解析过的不换、列表那条没歌名的不换: %q ok=%v", anyListenTitles(got), ok)
	}
	withAnyListenQueue(t, rows, 0, a, "")
	if got := anyListenLocalFilePath("", "AL rename1", 30); got != "" {
		t.Errorf("解析后报的不是文件名了,按文件名不认: %q", got)
	}
	withAnyListenQueue(t, rows, 2, c, "")
	if got := anyListenLocalFilePath("别人", "列表里另一个名", 30); got != "" {
		t.Errorf("队列那条本来就解析过的不拿列表的: %q", got)
	}
	withAnyListenQueue(t, rows, 1, b, "")
	if got, _ := anyListenUpcoming("", "B 文件名", 4); len(got) != 3 || got[2].title != "改名后" || got[2].artist != "甲、乙" ||
		got[2].album != "解析出的专辑" || got[2].duration != 30 || got[2].path != a {
		t.Errorf("待播里那条换成列表解析后的歌名、歌手、专辑、时长,路径照旧: %+v", got)
	}
}

// 待播预取那一轮就读待播那首本机文件旁的 .lrc(单个歌手的文件它报空歌手,开播前就有词);只对 any-listen,别的播放器照旧只读正在放的。
func TestAnyListenUpcomingLocalFileLyrics(t *testing.T) {
	dir := t.TempDir()
	next := filepath.Join(dir, "待播.flac")
	for name, body := range map[string]string{"待播.flac": "x", "待播.lrc": "[00:02.00]待播那首的词\n", "正在放.flac": "x"} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	setNativeLyricSourcesForPlayer(anyListenBundleID)
	t.Cleanup(func() {
		setNativeLyricSourcesForPlayer("")
		noteLocalFileCurrentTrack("", "", "", "")
	})
	noteLocalFileCurrentTrack(anyListenBundleID, "", "正在放", filepath.Join(dir, "正在放.flac"))
	ctx := withLocalFilePath(context.Background(), next)
	if got := upcomingLocalFilePath(ctx, playerAnyListen); got != next {
		t.Errorf("any-listen 待播那首的文件交出来: %q", got)
	}
	r, ok := localFileLyricsFor("", "待播", 30, upcomingLocalFilePath(ctx, playerAnyListen))
	if !ok || !strings.Contains(r.lyr, "待播那首的词") || r.source != localFileLyricsSource {
		t.Errorf("歌手空的待播本机文件读到同名 .lrc: %+v ok=%v", r, ok)
	}
	for _, player := range []string{playerSwinsian, playerLXMusic, ""} {
		if got := upcomingLocalFilePath(ctx, player); got != "" {
			t.Errorf("%q 待播时不读文件歌词(没实测或不带路径): %q", player, got)
		}
	}
	if got := upcomingLocalFilePath(context.Background(), playerAnyListen); got != "" {
		t.Errorf("没挂文件的一轮(正在放那首、在线歌)没有: %q", got)
	}
	if _, ok := localFileLyricsFor("", "待播", 30, ""); ok {
		t.Error("不是正在放的、也没给待播文件的,不读")
	}
}

// 整轮预取:歌手空的待播本机文件,预取那一轮的结果里就是文件旁 .lrc 那份(开播时它的预取可能还在跑、或自动升级关着,
// 不能指望开播后那一轮升级)。
func TestAnyListenPrefetchRoundReadsUpcomingLocalFile(t *testing.T) {
	env := setupYieldTest(t)
	env.noLyrics.Store(true)
	dir := t.TempDir()
	audio, other := filepath.Join(dir, "待播 测试.flac"), filepath.Join(dir, "正在放.flac")
	var lrc strings.Builder
	for k := 1; k <= 14; k++ {
		lrc.WriteString("[00:" + string(rune('0'+(2*k)/10)) + string(rune('0'+(2*k)%10)) + ".00]待播 第" + string(rune('0'+k%10)) + "句\n")
	}
	for p, body := range map[string]string{audio: "x", other: "x", filepath.Join(dir, "待播 测试.lrc"): lrc.String()} {
		if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	t.Cleanup(func() { noteLocalFileCurrentTrack("", "", "", ""); setNativeLyricSourcesForPlayer("") })
	enrichMu.Lock()
	enrichCache, enrichInflight = map[string]enrichEntry{}, map[string]bool{}
	enrichMu.Unlock()
	setNativeLyricSourcesForPlayer(anyListenBundleID)
	noteLocalFileCurrentTrack(anyListenBundleID, "", "正在放", other)
	key := enrichKey("", "待播 测试", "")
	ctx := withBackgroundOutbound(withPlayerQueueTrack(withLocalFilePath(context.Background(), audio)))
	resolveEnrichAsync(ctx, key, "", "待播 测试", "", "", 30, false)
	if e, ok := cacheEntry(t, key); !ok || e.LyricsSource != localFileLyricsSource || !strings.Contains(e.Lyrics.String(), "待播 第1句") {
		t.Errorf("预取那一轮就用上文件旁的 .lrc: ok=%v source=%q", ok, e.LyricsSource)
	}
}

func TestAnyListenUpcomingDispatch(t *testing.T) {
	a, b := anyListenTestFile(t, "A.flac"), anyListenTestFile(t, "B.flac")
	withAnyListenQueue(t, []anyListenTestRow{
		{name: "A", singer: "某人", local: true, path: a}, {name: "B", singer: "某人", local: true, path: b},
	}, 0, a, "")
	got, ok := upcomingFromQueue("某人", "A", "", anyListenBundleID, 200, 5)
	if !ok || anyListenTitles(got) != "B" || got[0].path != b {
		t.Errorf("any-listen 走它自己的队列: %+v ok=%v", got, ok)
	}
	if upcomingQueueStamp(anyListenBundleID) == "" {
		t.Error("any-listen 的队列有改写标记,放到一半改队列会重读")
	}
	if _, ok := upcomingFromQueue("某人", "A", "", audirvanaBundleID, 200, 5); ok {
		t.Error("别的播放器不读 any-listen 的队列")
	}
}

func TestAnyListenLocalFile(t *testing.T) {
	ctx := context.Background()
	a := anyListenTestFile(t, "某人 - 本机歌.flac")
	rows := []anyListenTestRow{
		{name: "本机歌", singer: "某人", local: true, path: a},
		{name: "在线歌", singer: "某人"},
		{name: "在线带路径", singer: "某人", path: anyListenTestFile(t, "在线.flac")},
		{name: "相对路径", singer: "某人", local: true, path: "Music/相对.flac"},
		{name: "不在了", singer: "某人", local: true, path: filepath.Join(t.TempDir(), "删了.flac")},
		{name: "网络", singer: "某人", local: true, path: anyListenTestFile(t, "网络.strm")},
	}
	withAnyListenQueue(t, rows, 0, a, "")
	if got := anyListenLocalFilePath("某人", "本机歌", 200); got != a {
		t.Errorf("本机文件: %q", got)
	}
	for _, title := range []string{"在线歌", "在线带路径", "相对路径", "不在了", "网络", "不在队列里"} {
		withAnyListenQueue(t, rows, 0, a, "")
		if got := anyListenLocalFilePath("某人", title, 200); got != "" {
			t.Errorf("%s 不算本机文件: %q", title, got)
		}
	}

	// 队列里认出的在线曲目:文件为空也算定论,库没改写就不再查,过了重查间隔也一样;库改写了才再查。
	// 队列里找不到的照旧过了重查间隔再查。见 02 章决策 346。
	withAnyListenQueue(t, rows, 0, a, "")
	reads := anyListenLocalFileReads.Load()
	backdate := func() {
		anyListenLocalFileMu.Lock()
		anyListenLocalFileMemo.at = time.Now().Add(-2 * anyListenLocalFileRetry)
		anyListenLocalFileMu.Unlock()
	}
	for i := 0; i < 3; i++ {
		if got := anyListenLocalFilePath("某人", "在线歌", 200); got != "" {
			t.Fatalf("在线歌: %q", got)
		}
		backdate()
	}
	if n := anyListenLocalFileReads.Load() - reads; n != 1 {
		t.Errorf("在线曲目认出之后、库没改写:只查一次, got %d", n)
	}
	anyListenLocalFileMu.Lock()
	anyListenLocalFileMemo.stamp = "changed"
	anyListenLocalFileMu.Unlock()
	anyListenLocalFilePath("某人", "在线歌", 200)
	if n := anyListenLocalFileReads.Load() - reads; n != 2 {
		t.Errorf("库改写过:再查一次, got %d", n)
	}
	reads = anyListenLocalFileReads.Load()
	anyListenLocalFilePath("某人", "不在队列里", 200)
	anyListenLocalFilePath("某人", "不在队列里", 200)
	if n := anyListenLocalFileReads.Load() - reads; n != 1 {
		t.Errorf("队列里找不到的:重查间隔内不再查, got %d", n)
	}
	backdate()
	anyListenLocalFilePath("某人", "不在队列里", 200)
	if n := anyListenLocalFileReads.Load() - reads; n != 2 {
		t.Errorf("队列里找不到的:过了重查间隔再查, got %d", n)
	}

	if !playsLocalFiles(anyListenBundleID) {
		t.Error("any-listen 算放本地文件的播放器")
	}
	setNativeLyricSourcesForPlayer(anyListenBundleID)
	t.Cleanup(func() {
		setNativeLyricSourcesForPlayer("")
		noteLocalFileCurrentTrack("", "", "", "")
	})
	if !isNativeLyricSource(localFileLyricsSource) || !isNativeLyricSource(anyListenLocalLyricsSource) {
		t.Error("用 any-listen 放时文件旁的歌词、它库里的歌词都是它自家的")
	}

	// 它的歌词表里有一首同名同歌手的在线歌:放本机文件那首时不读它,放在线那首时照读。
	cell := anyListenLyricCell(t, "[00:01.00]在线那份", "", "")
	q := `INSERT INTO lyric VALUES ('wy_1', '本机歌', '某人', '03:20', ` + anyListenSQLString(cell) + `, 'raw');`
	if out, err := exec.Command("/usr/bin/sqlite3", anyListenDBPath(), q).CombinedOutput(); err != nil {
		t.Fatalf("插歌词: %v %s", err, out)
	}
	noteLocalFileCurrentTrack(anyListenBundleID, "某人", "本机歌", a)
	if r, ok := anyListenLocalLyricsFor(ctx, "某人", "本机歌", 200); ok {
		t.Errorf("放本机文件时不拿歌词表里同名在线歌那份: %+v", r)
	}
	noteLocalFileCurrentTrack(anyListenBundleID, "某人", "本机歌", "")
	if r, ok := anyListenLocalLyricsFor(ctx, "某人", "本机歌", 200); !ok || !strings.Contains(r.lyr, "在线那份") {
		t.Errorf("不是本机文件时照读歌词表: %+v ok=%v", r, ok)
	}
	if r, ok := anyListenLocalLyricsFor(withLocalFilePath(ctx, a), "某人", "本机歌", 200); ok {
		t.Errorf("待播的本机文件同样不读歌词表: %+v", r)
	}

	src, err := os.ReadFile("poller.go")
	if err != nil {
		t.Fatal(err)
	}
	if !containsCode(string(src), "if localFile == \"\" && p.cur.Bundle == anyListenBundleID {\n\t\tlocalFile = anyListenLocalFilePath(p.cur.Artist, p.cur.Title, p.cur.Duration)") {
		t.Error("每拍记当前文件时,any-listen 的文件由引擎从它的队列读,只对它")
	}
}

// WebDAV 来源的歌(02 章决策 328):它存歌词那一刻还没解析,lyric 表那条 singer 是空串、id 是队列那一条的 id。
// 会话报空歌手、或报的歌手跟表里对不上时,按队列认出的这一条的 id 查。
func TestAnyListenLocalLyricsByQueueID(t *testing.T) {
	ctx := context.Background()
	rows := []anyListenTestRow{
		{name: "AL5 WebDAV LRC", singer: "", unparsed: true, list: &anyListenTestListRow{name: "AL5 WebDAV LRC", singer: ""}},
		{name: "AL5 WebDAV 双歌手", singer: "", unparsed: true,
			list: &anyListenTestListRow{name: "AL5 WebDAV 双歌手", singer: "甲、乙"}},
		{name: "别的在线歌", singer: "某人"},
	}
	withAnyListenQueue(t, rows, 0, "-", "")
	setNativeLyricSourcesForPlayer(anyListenBundleID)
	t.Cleanup(func() { setNativeLyricSourcesForPlayer("") })
	ins := func(id, name, singer, text string) {
		t.Helper()
		q := `INSERT INTO lyric VALUES (` + anyListenSQLString(id) + `, ` + anyListenSQLString(name) + `, ` +
			anyListenSQLString(singer) + `, '', ` + anyListenSQLString(anyListenLyricCell(t, text, "", "")) + `, 'raw');`
		if out, err := exec.Command("/usr/bin/sqlite3", anyListenDBPath(), q).CombinedOutput(); err != nil {
			t.Fatalf("插歌词: %v %s", err, out)
		}
	}
	ins("id-a", "AL5 WebDAV LRC", "", "[00:02.00]同名LRC 第1句")
	ins("id-b", "AL5 WebDAV 双歌手", "", "[00:02.00]双歌手 第1句")
	r, ok := anyListenLocalLyricsFor(ctx, "", "AL5 WebDAV LRC", 30)
	if !ok || !strings.Contains(r.lyr, "同名LRC 第1句") {
		t.Fatalf("歌手报空: 按队列那一条的 id 读到它存的歌词, got %+v ok=%v", r, ok)
	}
	if r.matchTitle != "AL5 WebDAV LRC" || !r.identityFromLocalClient {
		t.Errorf("身份按表里那条: %+v", r)
	}
	// 刚开播、它还没解析时会话报空歌手,列表那条已解析出歌手:只比歌名照样认出这一条。
	if r, ok := anyListenLocalLyricsFor(ctx, "", "AL5 WebDAV 双歌手", 30); !ok || !strings.Contains(r.lyr, "双歌手 第1句") {
		t.Fatalf("会话报空歌手、列表那条有歌手: 按 id 读到, got %+v ok=%v", r, ok)
	}
	r, ok = anyListenLocalLyricsFor(ctx, "甲、乙", "AL5 WebDAV 双歌手", 30)
	if !ok || !strings.Contains(r.lyr, "双歌手 第1句") || r.matchArtist != "甲、乙" {
		t.Fatalf("会话报了歌手、表里那条空着: 按 id 读到,歌手按会话报的补, got %+v ok=%v", r, ok)
	}
	if _, ok := anyListenLocalLyricsFor(ctx, "某人", "别的在线歌", 200); ok {
		t.Error("队列认出了、表里没有它的 id: 不该读到别的")
	}
	if _, ok := anyListenLocalLyricsFor(ctx, "", "不在队列里", 30); ok {
		t.Error("队列里认不出: 不该读到")
	}
	// 本机文件那条(这台机器上没有那个文件,引擎不当本机文件放)不按 id 查:它用的是文件旁的 .lrc、文件里的歌词。
	gone := filepath.Join(t.TempDir(), "别处同步来的.flac")
	withAnyListenQueue(t, []anyListenTestRow{{name: "别处同步来的", singer: "", local: true, path: gone}}, 0, "-", "")
	ins(gone, "别处同步来的", "", "[00:02.00]不该读到")
	if r, ok := anyListenLocalLyricsFor(ctx, "", "别处同步来的", 30); ok {
		t.Errorf("本机文件那条不按 id 查: %+v", r)
	}
}

// any-listen 0.10.1 解析不出单个歌手(02 章决策 328):队列、列表那条歌手空着,App 按文件标签补上了会话里的歌手。
// 引擎认队列时歌手空着的那条只比歌名;待播的本机文件按标签补歌手,开唱时预取的那份才对得上。
func TestAnyListenEmptySingerFilledFromTags(t *testing.T) {
	dir := t.TempDir()
	flac := func(name, artist string) string {
		p := filepath.Join(dir, name+".flac")
		body := vorbisComment("TITLE="+name, "ARTIST="+artist)
		data := append([]byte("fLaC"), append([]byte{0x84, byte(len(body) >> 16), byte(len(body) >> 8), byte(len(body))}, body...)...)
		if err := os.WriteFile(p, data, 0o644); err != nil {
			t.Fatal(err)
		}
		return p
	}
	a, b := flac("AL6 A", "Lyrimuse测试 甲"), flac("AL6 B", "Lyrimuse测试 乙")
	rows := []anyListenTestRow{
		{name: "AL6 A", singer: "", local: true, path: a},
		{name: "AL6 B", singer: "", local: true, path: b},
		{name: "在线歌", singer: "某人"},
	}
	withAnyListenQueue(t, rows, 0, "-", "listLoop")
	if got := anyListenLocalFilePath("Lyrimuse测试 甲", "AL6 A", 12); got != a {
		t.Errorf("会话报的是按标签补上的歌手、队列那条歌手空着:只比歌名认出来, got %q", got)
	}
	ups, ok := anyListenUpcoming("Lyrimuse测试 甲", "AL6 A", 2)
	if !ok || len(ups) != 2 {
		t.Fatalf("待播: ok=%v %+v", ok, ups)
	}
	if ups[0].artist != "Lyrimuse测试 乙" || ups[0].title != "AL6 B" || ups[0].path != b {
		t.Errorf("待播的本机文件歌手空着:按标签补, got %+v", ups[0])
	}
	if ups[1].artist != "某人" {
		t.Errorf("在线歌照队列报的: %+v", ups[1])
	}
	withAnyListenQueue(t, rows, 0, "-", "listLoop")
	if got := anyListenLocalFilePath("别人", "在线歌", 200); got != "" {
		t.Errorf("歌手填了的那条照旧要歌手对上: %q", got)
	}
}

// 随机播放、列表很长、几乎都解析过:逐首过时不每首都读标签,一轮最多读 queueShuffleBatch 个;读过的记下来,下一轮不再读;
// 没解析过的照常交出去、带上文件和补出的歌手。见 02 章决策 331。
func TestAnyListenShuffleBoundsTagReads(t *testing.T) {
	dir := t.TempDir()
	mp3 := anyListenArtistFixtureMP3(0, []byte("Shuffler"), false)
	rows := make([]anyListenQueueRow, 200)
	cache := map[string]enrichEntry{}
	for i := range rows {
		p := filepath.Join(dir, fmt.Sprintf("%03d.mp3", i))
		if err := os.WriteFile(p, mp3, 0o644); err != nil {
			t.Fatal(err)
		}
		meta, _ := json.Marshal(map[string]any{"filePath": p})
		rows[i] = anyListenQueueRow{ItemID: fmt.Sprint(i), ID: p, Name: fmt.Sprintf("T%03d", i), Interval: "03:00", IsLocal: 1, Meta: string(meta)}
		cache[enrichKey("Shuffler", rows[i].Name, "")] = enrichEntry{}
	}
	withEnrichCache(t, cache)
	reads := func() int {
		anyListenFileArtistMu.Lock()
		defer anyListenFileArtistMu.Unlock()
		return anyListenFileArtistReads
	}
	dislike := lxMusicParseDislike(nil)
	for round := 0; ; round++ {
		before := reads()
		got := anyListenUpcomingFrom(rows, 0, "", "random", dislike, 5)
		n := reads() - before
		if len(got) != 0 {
			t.Fatalf("第 %d 轮: 全都解析过,不该交出去: %q", round, anyListenTitles(got))
		}
		if n > queueShuffleBatch {
			t.Fatalf("第 %d 轮读了 %d 次标签,一轮最多 %d", round, n, queueShuffleBatch)
		}
		if n == 0 {
			if round < (len(rows)-1)/queueShuffleBatch {
				t.Fatalf("第 %d 轮就不读了,还有没记下的", round)
			}
			break
		}
		if round > len(rows) {
			t.Fatal("一直在读")
		}
	}
	enrichMu.Lock()
	delete(enrichCache, enrichKey("Shuffler", "T150", ""))
	enrichMu.Unlock()
	before := reads()
	got := anyListenUpcomingFrom(rows, 0, "", "random", dislike, 5)
	if len(got) != 1 || got[0].title != "T150" || got[0].artist != "Shuffler" || got[0].path != filepath.Join(dir, "150.mp3") {
		t.Fatalf("没解析过的那首该带着文件和补出的歌手交出去: %+v", got)
	}
	if reads() != before {
		t.Errorf("记下过的不再读标签")
	}
}

// 同名同歌手同时长的本机版和在线版先后放:库改写过(换歌后 play_info 写盘)就重认,后一首不沿用前一首的文件。见 02 章决策 331。
func TestAnyListenLocalFilePathRechecksAfterQueueWrite(t *testing.T) {
	a := anyListenTestFile(t, "Same.flac")
	withAnyListenQueue(t, []anyListenTestRow{
		{name: "Same", singer: "某人", local: true, path: a},
		{name: "Same", singer: "某人"},
	}, 0, "id-a", "")
	if got := anyListenLocalFilePath("某人", "Same", 200); got != a {
		t.Fatalf("先放的是本机版: %q", got)
	}
	info := `{"index":1,"time":0,"maxTime":200,"historyIndex":-1,"lastTrackId":"id-b","isLinkedList":true}`
	q := `UPDATE metadata SET field_value = ` + anyListenSQLString(info) + ` WHERE field_name = 'play_info';`
	if out, err := exec.Command("/usr/bin/sqlite3", anyListenDBPath(), q).CombinedOutput(); err != nil {
		t.Fatalf("改 play_info: %v %s", err, out)
	}
	if got := anyListenLocalFilePath("某人", "Same", 200); got != "" {
		t.Errorf("换成在线版之后不该沿用本机版的文件: %q", got)
	}
}

// 队列里的路径指到 FIFO(扩展名照样是 .mp3):不当本机文件,读标签、读 .lrc 都不开它(开了会一直阻塞)。
func TestAnyListenLocalFileSkipsNonRegular(t *testing.T) {
	fifo := filepath.Join(t.TempDir(), "pipe.mp3")
	if err := syscall.Mkfifo(fifo, 0o644); err != nil {
		t.Fatal(err)
	}
	meta, _ := json.Marshal(map[string]any{"filePath": fifo})
	if got := (anyListenQueueRow{IsLocal: 1, Meta: string(meta)}).localFilePath(); got != "" {
		t.Errorf("FIFO 不算本机文件: %q", got)
	}
	done := make(chan localFileTags, 1)
	go func() { done <- readLocalFileTags(fifo) }()
	select {
	case tags := <-done:
		if tags.artist != "" || tags.hasLyrics {
			t.Errorf("FIFO 读不出标签: %+v", tags)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("读 FIFO 的标签阻塞了")
	}
	if _, ok := readLocalLyricsFile(fifo); ok {
		t.Error("FIFO 不当 .lrc 读")
	}
}

// 会话报空歌手、只比歌名时,同名的行要唯一或就是 play_info 指的那一行;两条同名不同歌手、提示还指着上一首时认不出,
// 不挑排在前面的那条。见 02 章决策 333。
func TestAnyListenCurrentIndexTitleOnlyNeedsUniqueOrHint(t *testing.T) {
	rows := []anyListenQueueRow{
		{Name: "上一首", Singer: "丙"},
		{Name: "Intro", Singer: "甲"},
		{Name: "Intro", Singer: "乙"},
		{Name: "Outro", Singer: "甲"},
	}
	for _, c := range []struct {
		name          string
		hint          int
		artist, title string
		want          int
	}{
		{"两条同名、提示指着上一首", 0, "", "Intro", -1},
		{"两条同名、提示指着其中一条", 2, "", "Intro", 2},
		{"同名的只有一条", 0, "", "Outro", 3},
		{"报了歌手照常整串比", 0, "乙", "Intro", 2},
		{"没有这首", 0, "", "别的", -1},
	} {
		if got := anyListenCurrentIndex(rows, anyListenPlayInfo{Index: c.hint}, c.artist, c.title); got != c.want {
			t.Errorf("%s: got %d want %d", c.name, got, c.want)
		}
	}
	blank := []anyListenQueueRow{{Name: "上一首", Singer: "丙"}, {Name: "Intro", Singer: ""}, {Name: "Intro", Singer: ""}}
	if got := anyListenCurrentIndex(blank, anyListenPlayInfo{Index: 0}, "甲", "Intro"); got != -1 {
		t.Errorf("会话补上了歌手、队列两条同名都空着、提示指别处: 认不出, got %d", got)
	}
}
