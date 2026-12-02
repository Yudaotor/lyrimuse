package main

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// anyListenTestRow 是插进测试队列的一条。path 非空时写进 meta.filePath(在线歌曲带路径的反例也这样造)。
type anyListenTestRow struct {
	name, singer, album string
	local, playLater    bool
	played              bool
	path                string
}

// withAnyListenQueue 建一份有 play_list_music_info、metadata、dislike_list、lyric 四张表的临时库(表结构照它的 tables.ts),
// 按顺序插 rows,play_info 指到 index / lastTrackID(lastTrackID 为 "-" 时写 null),method 写进 config.json。
// 每条的 id 是 "id-<下标>";本机文件的 id 跟它一样是路径。
func withAnyListenQueue(t *testing.T, rows []anyListenTestRow, index int, lastTrackID, method string, dislike ...string) {
	t.Helper()
	dir := t.TempDir()
	savedDir, savedCfg := anyListenDataDirOverride, anyListenConfigPathOverride
	anyListenDataDirOverride, anyListenConfigPathOverride = dir, ""
	t.Cleanup(func() { anyListenDataDirOverride, anyListenConfigPathOverride = savedDir, savedCfg })
	anyListenLocalFileMu.Lock()
	anyListenLocalFileMemo.key, anyListenLocalFileMemo.path = "", ""
	anyListenLocalFileMu.Unlock()
	var sql strings.Builder
	sql.WriteString(`CREATE TABLE "play_list_music_info" ("item_id" string NOT NULL, "position" INTEGER NOT NULL, ` +
		`"played" INTEGER NOT NULL, "play_later" INTEGER NOT NULL, "source" INTEGER NOT NULL, "id" TEXT NOT NULL, ` +
		`"list_id" TEXT NOT NULL, "name" TEXT NOT NULL, "singer" TEXT NOT NULL, "interval" TEXT, "is_local" INTEGER NOT NULL, ` +
		`"meta" TEXT NOT NULL, UNIQUE("item_id"));` +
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
		m, _ := json.Marshal(meta)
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
	if out, err := exec.Command("/usr/bin/sqlite3", anyListenDBPath(), sql.String()).CombinedOutput(); err != nil {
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
