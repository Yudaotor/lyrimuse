package main

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

type testKugouSong struct {
	musicName string // "歌手 - 歌名",跟客户端里的形状一致
	showName  string // 空 = 不写这个字段
	album     string
	singers   []string // 空 = singerInfo 写成坏串,覆盖"解不开就退回 musicName 前缀"那一支
	seconds   float64
	extra     map[string]any // 再写进 songInfo 的字段(mixId、payAlbumID、albumImgUrl……)
}

// writeTestKugouQueue 造一份跟真实 currentPlayList.sqlite 同构的队列库。
//
// currentProgress **每一行都给非零值**:真实库就是这样(实测 59.7/180.6/59.6/120.7),
// 它不是"当前播放进度"。这么造是为了钉住一件事 —— 定位只能靠反查歌名,谁要是改成
// "找 currentProgress 最大/非零的那行",这些测试会立刻红。
func writeTestKugouQueue(t *testing.T, songs []testKugouSong) string {
	t.Helper()
	var sql strings.Builder
	sql.WriteString("CREATE TABLE CurrentSongList(songInfo BLOB, currentProgress REAL, songIndex INTEGER DEFAULT 0);\n")
	for i, s := range songs {
		singerJSON := "坏掉的不是 JSON"
		if len(s.singers) > 0 {
			arr := make([]map[string]any, 0, len(s.singers))
			for _, n := range s.singers {
				arr = append(arr, map[string]any{"id": 1, "name": n})
			}
			b, err := json.Marshal(arr)
			if err != nil {
				t.Fatalf("造 singerInfo: %v", err)
			}
			singerJSON = string(b)
		}
		fields := map[string]any{
			"musicName": s.musicName, "musictitle": s.musicName,
			"albumName": s.album, "musicTime": s.seconds,
			"singerInfo": singerJSON,
		}
		if s.showName != "" {
			fields["showName"] = s.showName
		}
		for k, v := range s.extra {
			fields[k] = v
		}
		info, err := json.Marshal(fields)
		if err != nil {
			t.Fatalf("造 songInfo: %v", err)
		}
		// SQL 字符串字面量里单引号双写转义。
		esc := strings.ReplaceAll(string(info), "'", "''")
		fmt.Fprintf(&sql, "INSERT INTO CurrentSongList VALUES('%s', %v, %d);\n", esc, float64(i)*7+1, i)
	}
	dir := t.TempDir()
	sqlPath := filepath.Join(dir, "seed.sql")
	if err := os.WriteFile(sqlPath, []byte(sqliteBatch(sql.String())), 0o644); err != nil {
		t.Fatalf("写 seed.sql: %v", err)
	}
	dbPath := filepath.Join(dir, "currentPlayList.sqlite")
	// 从文件喂 SQL,不走命令行参数 —— 歌名里有引号和中文,拼进 argv 迟早踩转义。
	cmd := exec.Command("/usr/bin/sqlite3", dbPath)
	f, err := os.Open(sqlPath)
	if err != nil {
		t.Fatalf("打开 seed.sql: %v", err)
	}
	defer f.Close()
	cmd.Stdin = f
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("建测试库失败: %v\n%s", err, out)
	}
	old := kugouUpcomingOverride
	kugouUpcomingOverride = dbPath
	t.Cleanup(func() { kugouUpcomingOverride = old })
	// 这批测的是 sqlite 兜底那条路:把 plist 主路径指到不存在的文件,不然 kugouUpcoming 会先去读
	// **本机真实的**酷狗队列(见 kugouUpcoming 的分流)。
	oldPlist := kugouQueuePlistOverride
	kugouQueuePlistOverride = filepath.Join(dir, "no-such-userCurrentPlayList.plist")
	t.Cleanup(func() { kugouQueuePlistOverride = oldPlist })
	resetKugouPlayOrder(t)
	return dbPath
}

// isolateEnrichCache 给这个测试一份空的解析缓存,结束时换回去。
func isolateEnrichCache(t *testing.T) {
	t.Helper()
	enrichMu.Lock()
	oldCache, oldInflight := enrichCache, enrichInflight
	enrichCache, enrichInflight = newEnrichMap(0), map[string]bool{}
	enrichMu.Unlock()
	t.Cleanup(func() { enrichMu.Lock(); enrichCache, enrichInflight = oldCache, oldInflight; enrichMu.Unlock() })
}

// testKugouSongs 造 n 首「甲 - 第i首」。
func testKugouSongs(n int) []testKugouSong {
	songs := make([]testKugouSong, n)
	for i := range songs {
		songs[i] = testKugouSong{musicName: fmt.Sprintf("甲 - 第%d首", i), album: "专辑", singers: []string{"甲"}, seconds: 100}
	}
	return songs
}

func TestKugouUpcomingLocatesByCurrentTrack(t *testing.T) {
	writeTestKugouQueue(t, []testKugouSong{
		{musicName: "甲 - 第一首", album: "甲专辑", singers: []string{"甲"}, seconds: 100},
		{musicName: "乙 - 第二首", album: "乙专辑", singers: []string{"乙"}, seconds: 200},
		{musicName: "丙 - 第三首", album: "丙专辑", singers: []string{"丙"}, seconds: 300},
		{musicName: "丁 - 第四首", album: "丁专辑", singers: []string{"丁"}, seconds: 400},
	})
	got, ok := kugouUpcoming("乙", "第二首", 5)
	if !ok {
		t.Fatalf("当前这首在队列里,该定位得到")
	}
	// 小队列整份交出:从当前往后,到末尾接回开头。
	if len(got) != 3 || got[0].title != "第三首" || got[1].title != "第四首" || got[2].title != "第一首" {
		t.Fatalf("取到 %+v,期望第三首、第四首、第一首", got)
	}
	if got[0].artist != "丙" || got[0].album != "丙专辑" || got[0].duration != 300 {
		t.Errorf("字段取错: %+v", got[0])
	}
}

func TestKugouUpcomingRejectsStaleQueue(t *testing.T) {
	// 队列库停在上一次播放 —— 常态。反查不到就退回同专辑预取。
	writeTestKugouQueue(t, []testKugouSong{
		{musicName: "甲 - 旧的", album: "甲", singers: []string{"甲"}, seconds: 100},
		{musicName: "乙 - 不该取到", album: "乙", singers: []string{"乙"}, seconds: 200},
	})
	if got, ok := kugouUpcoming("丙", "此刻在播的别的歌", 5); ok {
		t.Errorf("反查不到时该退回兜底,却返回了 %+v", got)
	}
}

func TestKugouUpcomingKeepsDashInsideTitle(t *testing.T) {
	// 只切**第一个** " - "。歌名本身带破折号是真实存在的(实测
	// "冬妍DYan - No photo of you left to survey (one day when I was twenty)"),
	// 多切一刀就把歌名截断,拼出来的 enrich key 再也对不上。
	writeTestKugouQueue(t, []testKugouSong{
		{musicName: "甲 - 当前", album: "甲", singers: []string{"甲"}, seconds: 100},
		{musicName: "乙 - 前奏 - 副歌", album: "乙", singers: []string{"乙"}, seconds: 200},
	})
	got, ok := kugouUpcoming("甲", "当前", 5)
	if !ok || len(got) != 1 {
		t.Fatalf("该取到 1 首,得到 ok=%v got=%+v", ok, got)
	}
	if got[0].title != "前奏 - 副歌" {
		t.Errorf("歌名被截成 %q,期望 %q", got[0].title, "前奏 - 副歌")
	}
}

func TestKugouUpcomingJoinsEverySinger(t *testing.T) {
	writeTestKugouQueue(t, []testKugouSong{
		{musicName: "甲 - 当前", album: "甲", singers: []string{"甲"}, seconds: 100},
		{musicName: "乙 - 合唱", album: "乙", singers: []string{"乙", "丙", "丁"}, seconds: 200},
	})
	got, ok := kugouUpcoming("甲", "当前", 5)
	if !ok || len(got) != 1 {
		t.Fatalf("该取到 1 首,得到 ok=%v got=%+v", ok, got)
	}
	if loosenEnrichKey(got[0].artist+"|合唱") != loosenEnrichKey("乙 & 丙 & 丁|合唱") {
		t.Errorf("歌手串 %q 跟播放器报的完整串归一后对不上", got[0].artist)
	}
}

func TestKugouUpcomingFallsBackToMusicNamePrefix(t *testing.T) {
	// singerInfo 解不开(格式变了/被截断)时,歌手退回 musicName 的前缀那一半,
	// 而不是交出空歌手 —— 空歌手拼出来的 key 必然搜不到。
	writeTestKugouQueue(t, []testKugouSong{
		{musicName: "甲 - 当前", album: "甲", singers: []string{"甲"}, seconds: 100},
		{musicName: "乙歌手 - 老条目", album: "乙", seconds: 200},
	})
	got, ok := kugouUpcoming("甲", "当前", 5)
	if !ok || len(got) != 1 {
		t.Fatalf("该取到 1 首,得到 ok=%v got=%+v", ok, got)
	}
	if got[0].artist != "乙歌手" || got[0].title != "老条目" {
		t.Errorf("退回前缀失败: %+v", got[0])
	}
}

// 实测形态:15 首的推荐队列,随机从第 0 首跳到第 14 首。小队列整份交出,不管有没有随机证据。
func TestKugouSmallQueueOffersWholeQueue(t *testing.T) {
	writeTestKugouQueue(t, testKugouSongs(15))
	got, ok := kugouUpcoming("甲", "第0首", 5)
	if !ok || len(got) != 14 || got[0].title != "第1首" || got[13].title != "第14首" {
		t.Fatalf("该交出其余 14 首,得到 ok=%v %d 首", ok, len(got))
	}
	got, ok = kugouUpcoming("甲", "第14首", 5)
	if !ok || len(got) != 14 || got[0].title != "第0首" {
		t.Fatalf("在最后一首时该接回开头,不该退回同专辑预取,得到 ok=%v %+v", ok, got)
	}
}

// 大队列:顺序时照旧往后取 n 首;换歌跳着走就按随机,每换一首补 queueShuffleBatch 首没解析过的。
func TestKugouLargeQueueDetectsShuffleFromJumps(t *testing.T) {
	writeTestKugouQueue(t, testKugouSongs(queueShuffleWholeListMax+10))
	isolateEnrichCache(t)
	got, ok := kugouUpcoming("甲", "第0首", 5)
	if !ok || len(got) != 5 || got[0].title != "第1首" {
		t.Fatalf("开播还没有证据,该按列表往后取 5 首,得到 ok=%v %+v", ok, got)
	}
	got, ok = kugouUpcoming("甲", "第1首", 5)
	if !ok || len(got) != 5 || got[0].title != "第2首" {
		t.Fatalf("连续走了一步,仍按列表取,得到 ok=%v %+v", ok, got)
	}
	enrichMu.Lock()
	enrichCache.set(enrichKey("甲", "第21首", "专辑"), enrichEntry{}) // 跳到的位置之后第一首已经解析过
	enrichMu.Unlock()
	got, ok = kugouUpcoming("甲", "第20首", 5)
	if !ok || len(got) != queueShuffleBatch || got[0].title != "第22首" {
		t.Fatalf("1 → 20 该按随机、跳过已解析的第21首,得到 ok=%v %+v", ok, got)
	}
}

// 队列里只有当前这首:没有能预解析的,退回同专辑预取。
func TestKugouSingleSongQueueFallsBack(t *testing.T) {
	writeTestKugouQueue(t, testKugouSongs(1))
	if got, ok := kugouUpcoming("甲", "第0首", 5); ok {
		t.Fatalf("只有当前这首,该退回同专辑预取,得到 %+v", got)
	}
}

// showName 带版本说明时用它当歌名(播放器报的是它),当前这首按两种写法都认得出来。
func TestKugouUpcomingUsesShowName(t *testing.T) {
	writeTestKugouQueue(t, []testKugouSong{
		{musicName: "甲 - 当前", showName: "当前 (现场版)", album: "甲", singers: []string{"甲"}, seconds: 100},
		{musicName: "乙 - UP", showName: "UP (KARINA Solo)", album: "乙专辑", singers: []string{"乙"}, seconds: 200},
		{musicName: "丙 - 第三首", album: "丙专辑", singers: []string{"丙"}, seconds: 300},
	})
	got, ok := kugouUpcoming("甲", "当前 (现场版)", 5)
	if !ok || len(got) != 2 || got[0].title != "UP (KARINA Solo)" || got[1].title != "第三首" {
		t.Fatalf("该用 showName 当歌名、没有 showName 的退回 musicName,得到 ok=%v %+v", ok, got)
	}
	if _, ok := kugouUpcoming("乙", "UP (KARINA Solo)", 5); !ok {
		t.Error("播放器报的是 showName 时,当前这首也该在队列里定位得到")
	}
}

func TestKugouUpcomingMatchesOneOfSeveralSingers(t *testing.T) {
	writeTestKugouQueue(t, []testKugouSong{
		{musicName: "甲、乙 - 合作", album: "甲", singers: []string{"甲", "乙"}, seconds: 100},
		{musicName: "丙 - 下一首", album: "丙", singers: []string{"丙"}, seconds: 200},
	})
	got, ok := kugouUpcoming("乙", "合作", 5)
	if !ok || len(got) != 1 || got[0].title != "下一首" {
		t.Fatalf("该从合作之后取,得到 ok=%v %+v", ok, got)
	}
}

func TestKugouUpcomingSameTitleOtherSingerIsStale(t *testing.T) {
	writeTestKugouQueue(t, []testKugouSong{
		{musicName: "乙 - 当前", album: "乙", singers: []string{"乙"}, seconds: 100},
		{musicName: "丙 - 不该取到", album: "丙", singers: []string{"丙"}, seconds: 200},
	})
	if got, ok := kugouUpcoming("甲", "当前", 5); ok {
		t.Errorf("歌手对不上时该退回兜底,却返回了 %+v", got)
	}
}

// 推荐流:「此刻在播」那份 plist 读不到,当前这首在 sqlite 那份队列里,条目自带歌曲 id、专辑 id(payAlbumID)和专辑图。
func TestKugouPlayingSongFromQueue(t *testing.T) {
	writeTestKugouQueue(t, []testKugouSong{
		{musicName: "甲 - 别的歌", album: "甲", singers: []string{"甲"}, seconds: 200,
			extra: map[string]any{"mixId": 1, "payAlbumID": 2}},
		{musicName: "Katy Perry、Nicki Minaj - Swish Swish (Clean)", album: "Swish Swish", singers: []string{"Katy Perry", "Nicki Minaj"},
			seconds: 242.233, extra: map[string]any{"mixId": 65176349, "payAlbumID": 2654569,
				"albumImgUrl": "http://imge.kugou.com/stdmusic/{size}/20170519/20170519125446468568.jpg"}},
		{musicName: "aespa - UP", showName: "UP (KARINA Solo)", album: "UP", singers: []string{"aespa"}, seconds: 170,
			extra: map[string]any{"mixId": "700", "payAlbumID": "800"}},
	})
	old := kugouNowPlayingOverride
	kugouNowPlayingOverride = filepath.Join(t.TempDir(), "no-userCurrentPlayList.plist")
	t.Cleanup(func() { kugouNowPlayingOverride = old })

	if mix, album := kugouPlayingSong("Katy Perry、Nicki Minaj", "Swish Swish (Clean)", 242.186); mix != "65176349" || album != "2654569" {
		t.Errorf("从队列取歌曲 id、专辑 id: %q %q", mix, album)
	}
	if mix, _ := kugouPlayingSong("Katy Perry", "Swish Swish (Clean)", 242.186); mix != "65176349" {
		t.Errorf("署名是全署名里的一位也认: %q", mix)
	}
	if mix, album := kugouPlayingSong("aespa", "UP (KARINA Solo)", 170); mix != "700" || album != "800" {
		t.Errorf("歌名按 showName 认: %q %q", mix, album)
	}
	for name, c := range map[string]struct {
		artist, title string
		dur           float64
	}{
		"歌名不同": {"甲", "不在队列", 200}, "署名对不上": {"丙", "别的歌", 200}, "时长对不上": {"甲", "别的歌", 300},
	} {
		if mix, _ := kugouPlayingSong(c.artist, c.title, c.dur); mix != "" {
			t.Errorf("%s 不认: %q", name, mix)
		}
	}
	if got := kugouPlayingCoverURL("Katy Perry、Nicki Minaj", "Swish Swish (Clean)", 242.186); got != "https://imge.kugou.com/stdmusic/800/20170519/20170519125446468568.jpg" {
		t.Errorf("专辑图填上 800 档、换成 https: %q", got)
	}
	if got := kugouPlayingCoverURL("甲", "别的歌", 200); got != "" {
		t.Errorf("没有专辑图: %q", got)
	}
	for _, raw := range []string{"http://example.com/stdmusic/{size}/a.jpg", "http://imge.kugou.com/stdmusic/480/a.jpg", ""} {
		if got := kugouCoverURL(raw); got != "" {
			t.Errorf("%q 不给: %q", raw, got)
		}
	}
	playerCoverMu.Lock()
	playerCoverMemo = map[string]playerCoverAt{}
	playerCoverMu.Unlock()
	if got := playerCoverURLFor(kugouMusicBundleID, "Katy Perry、Nicki Minaj", "Swish Swish (Clean)", "Swish Swish", 242.186, kkboxPlayingInfo{}); !strings.HasPrefix(got, "https://imge.kugou.com/stdmusic/800/") {
		t.Errorf("播放器封面走酷狗那一支: %q", got)
	}
}

// 酷狗记的歌名带「(Clean)」这种归一化会剥掉的括号:这首的专辑 id、专辑图仍按它原样报的歌名在队列里认出来,记进条目。
func TestTrackEnrichmentReadsKugouIDsByReportedTitle(t *testing.T) {
	key := enrichKey("Katy Perry、Nicki Minaj", "Swish Swish (Clean)", "Swish Swish")
	setUpEnrichEditTest(t, enrichMapOf(map[string]enrichEntry{key: {
		Lyrics: bt("[00:01.00]line"), LyricsSource: "kugou", LyricsScore: 900, CoverURL: "https://example.invalid/c.jpg",
		PlayerSongIDs: map[string]string{kugouMusicBundleID: "65176349"},
	}}))
	writeTestKugouQueue(t, []testKugouSong{
		{musicName: "Katy Perry、Nicki Minaj - Swish Swish (Clean)", album: "Swish Swish", singers: []string{"Katy Perry", "Nicki Minaj"},
			seconds: 242.233, extra: map[string]any{"mixId": 65176349, "payAlbumID": 2654569,
				"albumImgUrl": "http://imge.kugou.com/stdmusic/{size}/20170519/20170519125446468568.jpg"}},
	})
	old := kugouNowPlayingOverride
	kugouNowPlayingOverride = filepath.Join(t.TempDir(), "no-userCurrentPlayList.plist")
	t.Cleanup(func() { kugouNowPlayingOverride = old })
	playerCatalogMu.Lock()
	savedMemo := playerCatalogMemo
	playerCatalogMemo = map[string]playerCatalogAt{}
	playerCatalogMu.Unlock()
	t.Cleanup(func() {
		playerCatalogMu.Lock()
		playerCatalogMemo = savedMemo
		playerCatalogMu.Unlock()
	})

	trackEnrichment("Katy Perry、Nicki Minaj", "Swish Swish (Clean)", "Swish Swish", kugouMusicBundleID, 242.186, true, false)
	e, ok := cacheEntry(t, key)
	if !ok || e.PlayerAlbumIDs[kugouMusicBundleID] != "2654569" {
		t.Errorf("专辑 id 按原样歌名认出: ok=%v %v", ok, e.PlayerAlbumIDs)
	}
	if got := e.PlayerCovers[kugouMusicBundleID]; got != "https://imge.kugou.com/stdmusic/800/20170519/20170519125446468568.jpg" {
		t.Errorf("专辑图按原样歌名认出: %q", got)
	}
}
