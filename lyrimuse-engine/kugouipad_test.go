package main

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// 造一份跟 iPad 版酷狗 currentPlayList.sqlite 同构的队列库:每首的 JSON 在 FullSongInfo,次序在 CurrentSongListNew
// (它自己那一列 songInfo 是空的)。songIndex 故意跟 FullSongInfo.id 的次序不同,钉住「按 songIndex 排」。
func writeTestKugouIPadQueue(t *testing.T, songs []testKugouSong) {
	t.Helper()
	var sql strings.Builder
	sql.WriteString("CREATE TABLE FullSongInfo (id INTEGER PRIMARY KEY, songInfo BLOB);\n")
	sql.WriteString("CREATE TABLE CurrentSongListNew(id INTEGER PRIMARY KEY, songInfo BLOB, basicInfo BLOB, songid integer default 0, songIndex INTEGER DEFAULT 0);\n")
	n := len(songs)
	for i, s := range songs {
		fields := map[string]any{"musicName": s.musicName, "albumName": s.album, "musicTime": s.seconds}
		if s.showName != "" {
			fields["showName"] = s.showName
		}
		if len(s.singers) > 0 {
			arr := make([]map[string]any, 0, len(s.singers))
			for _, name := range s.singers {
				arr = append(arr, map[string]any{"id": 1, "name": name})
			}
			b, _ := json.Marshal(arr)
			fields["singerInfo"] = string(b)
		}
		for k, v := range s.extra {
			fields[k] = v
		}
		info, err := json.Marshal(fields)
		if err != nil {
			t.Fatalf("造 songInfo: %v", err)
		}
		id := n - i // id 倒着编,次序只看 songIndex
		fmt.Fprintf(&sql, "INSERT INTO FullSongInfo VALUES(%d, '%s');\n", id, strings.ReplaceAll(string(info), "'", "''"))
		fmt.Fprintf(&sql, "INSERT INTO CurrentSongListNew VALUES(%d, NULL, NULL, %d, %d);\n", i+1, id, i)
	}
	dir := t.TempDir()
	seed := filepath.Join(dir, "seed.sql")
	if err := os.WriteFile(seed, []byte(sqliteBatch(sql.String())), 0o644); err != nil {
		t.Fatal(err)
	}
	db := filepath.Join(dir, "currentPlayList.sqlite")
	cmd := exec.Command("/usr/bin/sqlite3", db)
	f, err := os.Open(seed)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	cmd.Stdin = f
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("建测试库失败: %v\n%s", err, out)
	}
	old := kugouIPadQueueOverride
	kugouIPadQueueOverride = db
	t.Cleanup(func() { kugouIPadQueueOverride = old })
}

func TestKugouIPadQueueSQL(t *testing.T) {
	for _, mac := range []string{kugouUpcomingSQL, kugouQueueSongSQL} {
		q := kugouIPadQueueSQL(mac)
		if !strings.Contains(q, kugouIPadQueueFrom) || strings.Contains(q, "FROM CurrentSongList ORDER") ||
			strings.Contains(q, "cast(songInfo") {
			t.Errorf("没换成 iPad 版的表:\n%s", q)
		}
	}
}

// iPad 版那份库里认得出正在放的这一集是听书(KGSoundReadInfo)、拿得到歌曲 id 和专辑 id;Mac 版那几份都不在时也一样,
// 读它不改 "kugou" 的访问状态(那一份管 Mac 版的完全磁盘访问)。
func TestKugouIPadQueueMarksSoundRead(t *testing.T) {
	localCacheDeniedMu.Lock()
	delete(localCacheReadableNow, "kugou")
	delete(localCacheDeniedNow, "kugou")
	localCacheDeniedMu.Unlock()
	writeTestKugouIPadQueue(t, []testKugouSong{
		{musicName: "小酷说书 - 第1集 重生了，但是幼儿园", album: "重生幼儿园", singers: []string{"小酷说书"}, seconds: 1180,
			extra: map[string]any{"mixId": "657045916", "payAlbumID": "88", "classname": "KGSoundReadInfo"}},
		{musicName: "杨丞琳 - 雨爱", album: "雨爱", singers: []string{"杨丞琳"}, seconds: 260,
			extra: map[string]any{"mixId": "32042828", "payAlbumID": "977", "classname": "CollectSongEntity"}},
	})
	if mix, album, spoken := kugouPlayingSongInfo("小酷说书", "第1集 重生了，但是幼儿园", 1180.35); !spoken || mix != "657045916" || album != "88" {
		t.Errorf("听书这一集: mix=%q album=%q spoken=%v", mix, album, spoken)
	}
	if mix, _, spoken := kugouPlayingSongInfo("杨丞琳", "雨爱", 260.5); spoken || mix != "32042828" {
		t.Errorf("歌: mix=%q spoken=%v", mix, spoken)
	}
	if _, _, spoken := kugouPlayingSongInfo("小酷说书", "第2集", 500); spoken {
		t.Error("队列里没有的不下结论")
	}
	localCacheDeniedMu.Lock()
	marked := localCacheReadableNow["kugou"] || localCacheDeniedNow["kugou"]
	localCacheDeniedMu.Unlock()
	if marked {
		t.Fatal("读 iPad 版那份不该改 \"kugou\" 的访问状态")
	}
}

// 待播:Mac 版那两份都没有时读 iPad 版那份,按 songIndex 排。
func TestKugouUpcomingFromIPadQueue(t *testing.T) {
	writeTestKugouIPadQueue(t, []testKugouSong{
		{musicName: "赵本山 - 慌啥子嘛", album: "慌啥子嘛", singers: []string{"赵本山"}, seconds: 189},
		{musicName: "马里奥 - 主角", album: "斗破苍穹", singers: []string{"马里奥"}, seconds: 257},
		{musicName: "z阿康 - 北京没有你", album: "北京没有你", singers: []string{"z阿康"}, seconds: 247},
	})
	oldPlist, oldMac := kugouQueuePlistOverride, kugouUpcomingOverride
	kugouQueuePlistOverride = filepath.Join(t.TempDir(), "no-userCurrentPlayList.plist")
	kugouUpcomingOverride = filepath.Join(t.TempDir(), "no-currentPlayList.sqlite")
	t.Cleanup(func() { kugouQueuePlistOverride, kugouUpcomingOverride = oldPlist, oldMac })
	resetKugouPlayOrder(t)
	localCacheDeniedMu.Lock()
	delete(localCacheReadableNow, "kugou")
	delete(localCacheDeniedNow, "kugou")
	localCacheDeniedMu.Unlock()
	got, ok := kugouUpcoming("马里奥", "主角", 5)
	if !ok || len(got) == 0 || got[0].title != "北京没有你" || got[0].artist != "z阿康" {
		t.Fatalf("iPad 版队列的下一首: ok=%v %+v", ok, got)
	}
	if _, ok := kugouUpcoming("周杰伦", "稻香", 5); ok {
		t.Error("两份队列里都没有当前这首,不预取")
	}
	localCacheDeniedMu.Lock()
	marked := localCacheReadableNow["kugou"]
	localCacheDeniedMu.Unlock()
	if marked {
		t.Error("读 iPad 版那份队列不该记成 Mac 版读得到")
	}
}

// 歌词缓存:Mac 版目录不在、只有 iPad 版的也命中;两个目录都有时合进同一份索引。
func TestKugouLocalLyricReadsIPadDir(t *testing.T) {
	resetKugouLocalIndex(t, filepath.Join(t.TempDir(), "没有 Mac 版"))
	ipad := t.TempDir()
	writeTestKRC(t, ipad, "849412727.krc", testKRCGeLian)
	old := kugouIPadLocalDirOverride
	kugouIPadLocalDirOverride = ipad
	t.Cleanup(func() { kugouIPadLocalDirOverride = old })
	if r, ok := kugouLocalLyric("周杰伦", "搁浅", "七里香", 0); !ok || r.artist != "周杰伦" {
		t.Fatalf("只有 iPad 版的缓存也该命中: ok=%v", ok)
	}

	mac := t.TempDir()
	writeTestKRC(t, mac, "周杰伦 - 搁浅_abc.krc", testKRCGeLian)
	resetKugouLocalIndex(t, mac)
	kugouLocalMu.Lock()
	refreshKugouLocalIndexLocked()
	n := len(kugouLocalIndex[kugouLocalKey("周杰伦", "搁浅")])
	kugouLocalMu.Unlock()
	if n != 2 {
		t.Errorf("两个目录合进一份索引:Mac 版、iPad 版各一条,得到 %d", n)
	}
}

// 歌词缓存:只有酷狗概念版那份目录的也命中,跟 Mac 版合进同一份索引。
func TestKugouLocalLyricReadsLiteDir(t *testing.T) {
	resetKugouLocalIndex(t, filepath.Join(t.TempDir(), "没有 Mac 版"))
	lite := t.TempDir()
	writeTestKRC(t, lite, "周杰伦 - 搁浅_def.krc", testKRCGeLian)
	old := kugouLiteLocalDirOverride
	kugouLiteLocalDirOverride = lite
	t.Cleanup(func() { kugouLiteLocalDirOverride = old })
	if r, ok := kugouLocalLyric("周杰伦", "搁浅", "七里香", 0); !ok || r.artist != "周杰伦" {
		t.Fatalf("只有概念版的缓存也该命中: ok=%v", ok)
	}
}

// 概念版的队列 plist:musicTime 毫秒、秒混用(搜歌点进来的毫秒,推荐流换进来的秒;真机是 <real>,整数也认);当前这首在里面时取之后几首,署名按歌名里「歌手 - 」那段(singerName 只有第一位),专辑名留空(概念版放歌不报专辑,带上就跟真放到时不是同一个 key)、没写专辑名的也取,记着的当前这首给出歌曲 id、专辑 id。
func TestKugouLiteQueue(t *testing.T) {
	resetKugouPlayOrder(t)
	song := func(name, singer, album, mix, duration string) string {
		return `<dict><key>musicName</key><string>` + name + `</string><key>singerName</key><string>` + singer +
			`</string><key>albumName</key><string>` + album + `</string><key>mixId</key><string>` + mix +
			`</string><key>album_id</key><string>2689239</string><key>musicTime</key>` + duration + `</dict>`
	}
	cur := song("薛之谦 - 认真的雪", "薛之谦", "薛之谦", "65622639", "<integer>259082</integer>")
	var list strings.Builder
	list.WriteString(song("比莉 - Dear John", "比莉", "我们的爱情", "63593884", "<real>311379.0</real>"))
	list.WriteString(cur)
	for i := 0; i < 40; i++ {
		duration := "<integer>200</integer>"
		if i == 0 {
			duration = "<real>239.386</real>"
		}
		album := "专辑" + strconv.Itoa(i)
		if i == 1 {
			album = ""
		}
		if i == 1 {
			list.WriteString(song("歌手1、合唱者 - 歌1", "歌手1", album, "1", duration))
			continue
		}
		if i == 2 {
			list.WriteString(song("无署名曲", "", album, "1", duration))
			continue
		}
		if i == 3 {
			list.WriteString(song("独唱曲", "歌手3", album, "1", duration))
			continue
		}
		list.WriteString(song("歌手"+strconv.Itoa(i)+" - 歌"+strconv.Itoa(i), "歌手"+strconv.Itoa(i), album, "1", duration))
	}
	plist := `<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>userPlayList</key><array><array>` +
		list.String() + `</array>` + cur + `<string>1</string><integer>0</integer></array></dict></plist>`
	path := filepath.Join(t.TempDir(), "userCurrentPlayList.plist")
	if err := os.WriteFile(path, []byte(plist), 0o644); err != nil {
		t.Fatal(err)
	}
	old := kugouLiteQueueOverride
	kugouLiteQueueOverride = path
	t.Cleanup(func() { kugouLiteQueueOverride = old })

	res, ok := kugouUpcoming("薛之谦", "认真的雪", 4)
	if !ok || len(res) != 4 || res[3].title != "独唱曲" || res[3].artist != "歌手3" || res[0].title != "歌0" || res[0].duration != 239.386 ||
		res[1].title != "歌1" || res[1].artist != "歌手1、合唱者" || res[1].duration != 200 || res[2].title != "无署名曲" || res[2].artist != "" {
		t.Fatalf("当前这首在概念版队列里该取之后几首(毫秒、秒都换成秒,没写专辑名、没署名的都不跳过,署名按歌名里那段取全): ok=%v %+v", ok, res)
	}
	for _, u := range res {
		if got, want := enrichKey(u.artist, u.title, u.album), enrichKey(u.artist, u.title, ""); got != want {
			t.Errorf("预解析要跟真放到时(不报专辑)是同一个 key: %q != %q", got, want)
		}
	}
	mode := `<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>playMode</key><integer>3</integer></dict></plist>`
	if err := os.WriteFile(filepath.Join(filepath.Dir(path), "KugouConfigPlist.plist"), []byte(mode), 0o644); err != nil {
		t.Fatal(err)
	}
	if res, ok := kugouUpcoming("薛之谦", "认真的雪", 3); !ok || len(res) != queueShuffleBatch {
		t.Fatalf("概念版自己那份 playMode 不是列表顺序时该按随机取一批: ok=%v %+v", ok, res)
	}
	if _, ok := kugouUpcoming("周杰伦", "搁浅", 3); ok {
		t.Error("当前这首不在队列里不该取")
	}
	if mix, album := kugouPlayingSong("薛之谦", "认真的雪", 259.04); mix != "65622639" || album != "2689239" {
		t.Errorf("记着的当前这首该给出 id: mix=%q album=%q", mix, album)
	}
	if mix, _ := kugouPlayingSong("薛之谦", "认真的雪", 120); mix != "" {
		t.Error("时长对不上不该认")
	}
	for _, c := range []struct {
		in   any
		want string
	}{{"0", ""}, {int64(0), ""}, {"abc", ""}, {" 12 ", "12"}, {int64(5), "5"}, {nil, ""}} {
		if got := kugouLiteID(c.in); got != c.want {
			t.Errorf("kugouLiteID(%#v) = %q, want %q", c.in, got, c.want)
		}
	}
	if got := kugouLiteSeconds(20000); got != 20 {
		t.Errorf("musicTime 20000 按毫秒算: %v", got)
	}
	if got := kugouLiteSeconds(19999); got != 19999 {
		t.Errorf("musicTime 小于 20000 按秒算: %v", got)
	}
	if got := kugouLiteSeconds(311379.0); got != 311.379 {
		t.Errorf("<real> 毫秒也该换成秒: %v", got)
	}
	if mix, _ := kugouPlayingSong("比莉", "Dear John", 311.4); mix != "" {
		t.Error("不是记着的当前这首不该认")
	}
}

// 概念版队列里同一首出现两次时按记着的下标(userPlayList[2])定位;记着的当前这首没有歌曲 id(0)时不交回。
func TestKugouLiteQueueHintAndMissingID(t *testing.T) {
	resetKugouPlayOrder(t)
	song := func(name, singer, mix string) string {
		return `<dict><key>musicName</key><string>` + name + `</string><key>singerName</key><string>` + singer +
			`</string><key>mixId</key><string>` + mix + `</string><key>album_id</key><string>2689239</string>` +
			`<key>musicTime</key><integer>259082</integer></dict>`
	}
	cur := song("薛之谦 - 认真的雪", "薛之谦", "0")
	var list strings.Builder
	list.WriteString(cur)
	for i := 0; i < 15; i++ {
		list.WriteString(song("甲"+strconv.Itoa(i), "歌手甲", "1"))
	}
	list.WriteString(cur)
	for i := 0; i < 16; i++ {
		list.WriteString(song("乙"+strconv.Itoa(i), "歌手乙", "1"))
	}
	plist := `<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>userPlayList</key><array><array>` +
		list.String() + `</array>` + cur + `<string>16</string></array></dict></plist>`
	path := filepath.Join(t.TempDir(), "userCurrentPlayList.plist")
	if err := os.WriteFile(path, []byte(plist), 0o644); err != nil {
		t.Fatal(err)
	}
	old := kugouLiteQueueOverride
	kugouLiteQueueOverride = path
	t.Cleanup(func() { kugouLiteQueueOverride = old })

	if res, ok := kugouUpcomingFromLite("薛之谦", "认真的雪", 2); !ok || len(res) != 2 || res[0].title != "乙0" {
		t.Fatalf("同一首出现两次时该从记着的下标那份往后取: ok=%v %+v", ok, res)
	}
	if mix, album, ok := kugouLitePlayingSong("薛之谦", "认真的雪", 259.08); ok || mix != "" || album != "" {
		t.Errorf("记着的当前这首 mixId 为 0 时不该交回: mix=%q album=%q ok=%v", mix, album, ok)
	}
}
