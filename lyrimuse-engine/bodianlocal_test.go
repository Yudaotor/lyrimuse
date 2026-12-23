package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// 波点音乐的本机数据(bodianlocal.go):造一份同表结构的库和几份合成歌词,核曲目 id、专辑、封面、歌词各条路。

type bodianTestSong struct {
	id   int
	json string
}

func bodianTestJSON(id int, name, artist, album, albumID, pic string, duration int) string {
	q := strconv.Quote
	return `{"id":` + strconv.Itoa(id) + `,"name":` + q(name) + `,"artist":` + q(artist) + `,"album":` + q(album) +
		`,"albumId":` + albumID + `,"albumPic":` + q(pic) + `,"duration":` + strconv.Itoa(duration) + `}`
}

func withBodianData(t *testing.T, songs []bodianTestSong, lyrics map[string]string) {
	t.Helper()
	dir := t.TempDir()
	db, lyricDir, snapshots := filepath.Join(dir, "songDB.db"), filepath.Join(dir, "lyric"), filepath.Join(dir, "snapshots")
	for _, d := range []string{lyricDir, snapshots} {
		if err := os.Mkdir(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	bodianWriteDB(t, db, songs)
	for name, text := range lyrics {
		bodianWriteLyric(t, lyricDir, name, text)
	}
	saved := [3]string{bodianDBOverride, bodianLyricDirOverride, bodianSnapshotRoot}
	reset := func() {
		bodianMu.Lock()
		bodianSeen = map[string]bodianSeenRows{}
		bodianMu.Unlock()
		bodianLyricMu.Lock()
		bodianLyricIndex, bodianLyricSeenDir, bodianLyricScanned = nil, "", time.Time{}
		bodianLyricMu.Unlock()
	}
	bodianDBOverride, bodianLyricDirOverride, bodianSnapshotRoot = db, lyricDir, snapshots
	reset()
	t.Cleanup(func() {
		bodianDBOverride, bodianLyricDirOverride, bodianSnapshotRoot = saved[0], saved[1], saved[2]
		reset()
	})
}

func bodianWriteDB(t *testing.T, path string, songs []bodianTestSong) {
	t.Helper()
	bodianWriteList(t, path, "hist_song", songs)
}

func bodianWriteList(t *testing.T, path, table string, songs []bodianTestSong) {
	t.Helper()
	b := strings.Builder{}
	b.WriteString("DROP TABLE IF EXISTS " + table + ";\nCREATE TABLE " + table + " (ord INTEGER PRIMARY KEY AUTOINCREMENT, id INTEGER, path TEXT, json TEXT, time DATETIME);\n")
	for _, s := range songs {
		b.WriteString("INSERT INTO " + table + " (id, json) VALUES (" + strconv.Itoa(s.id) + ",'" + strings.ReplaceAll(s.json, "'", "''") + "');\n")
	}
	cmd := exec.Command("/usr/bin/sqlite3", path)
	cmd.Stdin = strings.NewReader(sqliteBatch(b.String()))
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("sqlite3: %v %s", err, out)
	}
}

// 编码跟解码是同一个异或。
func bodianWriteLyric(t *testing.T, dir, name, text string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, name), []byte(bodianDecodeLyric(text)), 0o600); err != nil {
		t.Fatal(err)
	}
}

const bodianTestPic = "https://img4.kuwo.cn/star/albumcover/800/s4s82/91/1352131729.webp"

var bodianTestSongs = []bodianTestSong{
	{101, bodianTestJSON(101, "同名歌", "甲", "旧专辑", "9001", bodianTestPic, 200)},
	{102, bodianTestJSON(102, "同名歌", "甲", "现场专辑", "9002", bodianTestPic, 260)},
	{103, bodianTestJSON(103, "合唱", "甲&乙", "", "0", "", 180)},
	{104, bodianTestJSON(104, "占位", "丙", "单曲发行", "9004", bodianTestPic, 180)},
	{105, "not json"},
	{106, bodianTestJSON(106, "别处的图", "丁", "专辑丁", "9006", "https://example.com/star/albumcover/800/a/b.webp", 180)},
}

// 两行逐字词:`<a,b>` 是酷我 lrcx 的字级时间。
const bodianTestLyric = "[ti:合唱]\n[ar:甲/乙]\n[al:]\n[by:]\n[kuwo:022]\n[00:01.000]<0,800>你<800,800>好\n[00:05.000]<0,800>再<800,800>见\n"

func TestBodianPlayingSong(t *testing.T) {
	withBodianData(t, bodianTestSongs, nil)
	for _, c := range []struct {
		name, artist, title string
		dur                 float64
		want                string
	}{
		{"时长认版本", "甲", "同名歌", 200.4, "101"},
		{"另一版", "甲", "同名歌", 260, "102"},
		{"不知道时长取最近放的", "甲", "同名歌", 0, "102"},
		{"时长谁都对不上", "甲", "同名歌", 230, ""},
		{"歌手对不上", "戊", "同名歌", 200, ""},
		{"多位歌手", "甲&乙", "合唱", 180, "103"},
		{"空歌手", "", "同名歌", 200, ""},
	} {
		s, ok := bodianPlayingSong(c.artist, c.title, c.dur)
		if s.ID != c.want || ok != (c.want != "") {
			t.Errorf("%s: %q %v,应为 %q", c.name, s.ID, ok, c.want)
		}
	}
	if got := bodianListedAlbum(bodianMusicBundleID, "甲", "同名歌", 200); got != "旧专辑" {
		t.Errorf("登记的专辑 = %q", got)
	}
	if got := bodianListedAlbum(kuwoMusicBundleID, "甲", "同名歌", 200); got != "" {
		t.Errorf("别的播放器在放时不给专辑: %q", got)
	}
	if got := bodianListedAlbum(bodianMusicBundleID, "丙", "占位", 180); got != "" {
		t.Errorf("占位专辑名不当专辑: %q", got)
	}
	ents, err := os.ReadDir(bodianSnapshotRoot)
	if err != nil || len(ents) != 0 {
		t.Errorf("快照要删干净: %v %v", ents, err)
	}
}

// 换歌后客户端往库里加一行,下一次就要读得到。
func TestBodianSongsRereadsAfterChange(t *testing.T) {
	withBodianData(t, bodianTestSongs[:1], nil)
	if _, ok := bodianPlayingSong("己", "新歌", 0); ok {
		t.Fatal("还没放的歌认不出来")
	}
	bodianWriteDB(t, bodianDBOverride, append(bodianTestSongs[:1:1], bodianTestSong{201, bodianTestJSON(201, "新歌", "己", "新专辑", "9201", "", 100)}))
	later := time.Now().Add(3 * time.Second)
	if err := os.Chtimes(bodianDBOverride, later, later); err != nil {
		t.Fatal(err)
	}
	if s, ok := bodianPlayingSong("己", "新歌", 100); !ok || s.ID != "201" {
		t.Fatalf("库变了要重读: %+v %v", s, ok)
	}
}

func TestBodianCoverURL(t *testing.T) {
	withBodianData(t, bodianTestSongs, nil)
	if got := playerCoverURLFor(bodianMusicBundleID, "甲", "同名歌", "", 200, kkboxPlayingInfo{}); got != "https://img1.kuwo.cn/star/albumcover/0/s4s82/91/1352131729.jpg" {
		t.Errorf("封面 = %q", got)
	}
	for _, c := range [][2]string{{"甲&乙", "合唱"}, {"丙", "占位"}, {"丁", "别处的图"}} {
		if got := bodianPlayingCoverURL(c[0], c[1], 180); got != "" {
			t.Errorf("%s 不该有封面: %q", c[1], got)
		}
	}
}

func TestBodianCatalogIDs(t *testing.T) {
	withBodianData(t, bodianTestSongs, nil)
	resetPlayerCatalogMemo(t)
	withKuwoSpokenFake(t)
	ids := playerCatalogIDsFor(bodianMusicBundleID, "甲", "同名歌", "", 200)
	if ids.songID != "101" || ids.songAlbum != "9001" || ids.albumName != "旧专辑" {
		t.Fatalf("ids = %+v", ids)
	}
	var e enrichEntry
	if !applyPlayerCatalogIDsLocked(&e, bodianMusicBundleID, ids) {
		t.Fatal("第一次写入要报改过")
	}
	if e.PlayerSongIDs[bodianMusicBundleID] != "101" || e.PlayerAlbumIDs[bodianMusicBundleID] != "9001" ||
		e.KuwoURL != kuwoSongPageURL("101") || e.YouTubeMusicAlbum != "旧专辑" {
		t.Fatalf("entry = %+v", e)
	}
	if applyPlayerCatalogIDsLocked(&e, bodianMusicBundleID, ids) {
		t.Error("同样的数据再写一次不算改过")
	}
	kaset := enrichEntry{YouTubeMusicAlbum: "YT Album", YouTubeMusicAlbumLang: "en"}
	applyPlayerCatalogIDsLocked(&kaset, bodianMusicBundleID, ids)
	if kaset.YouTubeMusicAlbum != "YT Album" {
		t.Errorf("Kaset 判过的专辑不能被盖掉: %q", kaset.YouTubeMusicAlbum)
	}
}

// 故事照歌报:按本机记的专辑 id 问酷我,只问专辑、不搜索。结论没到之前正在播放先等、曲目 id 先不记进条目(App 见到 id、没见到
// 有声标记就定成歌);到了是说话类的不当歌,歌照常。
func TestBodianStoryIsNotASong(t *testing.T) {
	withBodianData(t, []bodianTestSong{
		{1, bodianTestJSON(1, "晚安，小红伞", "宝宝巴士", "睡前故事", kuwoTestStoryAlbum, "", 319)},
		{2, bodianTestJSON(2, "晚安，农场", "宝宝巴士", "儿歌", kuwoTestSongAlbum, "", 116)},
		{3, bodianTestJSON(3, "没有专辑", "宝宝巴士", "", "0", "", 100)},
	}, nil)
	resetPlayerCatalogMemo(t)
	f := withKuwoSpokenFake(t)
	var later []func()
	kuwoSpokenGo = func(fn func()) { later = append(later, fn) }
	tick := func(title string, dur, pos float64, at time.Time) snapshot {
		s := kuwoSpokenTick(title, dur, pos, at)
		s.Bundle = bodianMusicBundleID
		return s
	}

	at := handleClock()
	story := tick("晚安，小红伞", 319, 0, at(0))
	p := handleTestPoller(t, story)
	handleTick(p, at(0), story)
	if p.sess.isSpoken || !p.sess.pnPending || p.sess.announcing || len(later) != 1 {
		t.Fatalf("结论没到先等: spoken=%v pending=%v announcing=%v asks=%d", p.sess.isSpoken, p.sess.pnPending, p.sess.announcing, len(later))
	}
	var e enrichEntry
	pending := playerCatalogIDsFor(bodianMusicBundleID, "宝宝巴士", "晚安，小红伞", "", 319)
	applyPlayerCatalogIDsLocked(&e, bodianMusicBundleID, pending)
	if !pending.spokenPending || e.PlayerSongIDs[bodianMusicBundleID] != "" || e.PlayerSpoken || e.YouTubeMusicAlbum != "睡前故事" {
		t.Fatalf("还在问时不记曲目 id: %+v", e)
	}
	later[0]()
	for s := 1; s <= 200; s += 3 {
		handleTick(p, at(s), tick("晚安，小红伞", 319, float64(s), at(s)))
	}
	if !p.sess.isSpoken || p.sess.announcing || len(p.submitsInflight) != 0 {
		t.Fatalf("说话类不当歌: spoken=%v announcing=%v inflight=%d", p.sess.isSpoken, p.sess.announcing, len(p.submitsInflight))
	}
	ids := playerCatalogIDsFor(bodianMusicBundleID, "宝宝巴士", "晚安，小红伞", "", 319)
	if !applyPlayerCatalogIDsLocked(&e, bodianMusicBundleID, ids) || !e.PlayerSpoken || e.PlayerSongIDs[bodianMusicBundleID] != "1" {
		t.Fatalf("结论到了一起记: %+v", e)
	}

	kuwoSpokenGo = func(fn func()) { fn() }
	if playerMarksSpoken(tick("晚安，农场", 116, 0, at(0))) || playerMarksSpoken(tick("没有专辑", 100, 0, at(0))) {
		t.Error("歌、没有专辑的照常当歌")
	}
	if searches, albums := f.counts(); searches != 0 || albums != 2 {
		t.Errorf("只问专辑、每张一次: searches=%d albums=%d", searches, albums)
	}
}

// 开播一秒左右它才把这一首写进放歌历史:没写进去之前结论算还在判,写进去的下一拍就按那张专辑问,不等二十秒。
// 库读不出来时不等。
func TestBodianUnlistedSongWaitsForHistory(t *testing.T) {
	withBodianData(t, []bodianTestSong{{1, bodianTestJSON(1, "晚安，农场", "宝宝巴士", "儿歌", kuwoTestSongAlbum, "", 116)}}, nil)
	resetPlayerCatalogMemo(t)
	withKuwoSpokenFake(t)
	ids := playerCatalogIDsFor(bodianMusicBundleID, "宝宝巴士", "晚安，小红伞", "", 319)
	if !ids.spokenPending || !ids.unlisted || ids.songID != "" {
		t.Fatalf("没写进历史的先算还在判: %+v", ids)
	}
	if ttl := (playerCatalogAt{ids: ids}).ttl(); ttl != playerCatalogUnlistedTTL {
		t.Errorf("没写进历史的隔 %v 就再看", ttl)
	}
	var e enrichEntry
	if applyPlayerCatalogIDsLocked(&e, bodianMusicBundleID, ids) {
		t.Errorf("没认出来的什么都不记: %+v", e)
	}
	if ids := playerCatalogIDsFor(bodianMusicBundleID, "宝宝巴士", "晚安，农场", "", 116); ids.unlisted || ids.spokenPending || ids.songID != "1" {
		t.Errorf("历史里有的当场有结论: %+v", ids)
	}
	if err := os.Remove(bodianDBOverride); err != nil {
		t.Fatal(err)
	}
	resetPlayerCatalogMemo(t)
	if ids := playerCatalogIDsFor(bodianMusicBundleID, "宝宝巴士", "晚安，小红伞", "", 319); ids != (playerCatalogIDs{}) {
		t.Errorf("读不到库时不等: %+v", ids)
	}
}

func TestBodianLocalLyric(t *testing.T) {
	withBodianData(t, bodianTestSongs, map[string]string{
		"103.lrc":   bodianTestLyric,
		"301.lrc":   strings.Replace(strings.Replace(bodianTestLyric, "[ti:合唱]", "[ti:预加载]", 1), "[ar:甲/乙]", "[ar:庚]", 1),
		"302.lrc":   strings.Replace(bodianTestLyric, "[by:]", "[by:天琴实验室AI生成v1.0]", 1),
		"303.lrc":   "[ti:长歌词]\n[ar:壬]\n[00:30.000]<0,800>你\n",
		"104.lrc":   "\x01\x02",
		"notid.lrc": bodianTestLyric,
	})
	r, ok := bodianLocalLyric("甲&乙", "合唱", 180)
	if !ok || r.rid != "103" || !r.fromLocalClient || !r.onDevice || r.machineGenerated {
		t.Fatalf("放过的歌按曲目 id 取: %+v %v", r, ok)
	}
	if !strings.Contains(r.lyrics, "[00:01.00") || !strings.Contains(r.lyrics, "你好") || strings.Contains(r.lyrics, "<") {
		t.Errorf("逐行歌词 = %q", r.lyrics)
	}
	if !strings.Contains(r.yrc, "你") || !strings.Contains(r.yrc, "[1000,") {
		t.Errorf("逐字歌词 = %q", r.yrc)
	}
	if r, ok := bodianLocalLyric("庚", "预加载", 180); !ok || r.rid != "301" {
		t.Errorf("还没放的按歌词头认: %+v %v", r, ok)
	}
	if _, ok := bodianLocalLyric("壬", "长歌词", 3); ok {
		t.Error("歌词比歌长的不给")
	}
	if _, ok := bodianLocalLyric("丙", "占位", 180); ok {
		t.Error("解不开的文件当没有")
	}
	if _, ok := bodianLocalLyric("辛", "没有", 180); ok {
		t.Error("没有的歌不给")
	}
}

// 密文是固定的一串:测试里别处的编码跟解码是同一个函数,只有这里认得出密钥用错。
func TestBodianDecodeLyricFixedVector(t *testing.T) {
	const cipher = "\x190Xx\u5451\u5575\x15=b^h`ru\x1frit\x15\u4f57"
	if got := bodianDecodeLyric(cipher); got != "[ti:合唱]\n[00:01.000]你" {
		t.Errorf("解出 %q", got)
	}
}

func TestBodianMachineLyricIsMarked(t *testing.T) {
	withBodianData(t, bodianTestSongs, map[string]string{
		"103.lrc": strings.Replace(bodianTestLyric, "[by:]", "[by:天琴实验室AI生成v1.0]", 1),
	})
	if r, ok := bodianLocalLyric("甲&乙", "合唱", 180); !ok || !r.machineGenerated {
		t.Fatalf("AI 生成的要带机器标记: %+v %v", r, ok)
	}
}

// 波点在放时先用它自己那份,别家在放时先用酷我那份;各自没有时用另一家的。
func TestKuwoOnDeviceLyricOrder(t *testing.T) {
	withBodianData(t, bodianTestSongs, map[string]string{"103.lrc": bodianTestLyric})
	resetKuwoLocalIndex(t, filepath.Join(t.TempDir(), "no-kuwo-client"))
	withPlayingPlayer(t, kuwoMusicBundleID)
	if r, ok := kuwoOnDeviceLyric("甲&乙", "合唱", 180); !ok || r.rid != "103" {
		t.Fatalf("酷我没有时用波点那份: %+v %v", r, ok)
	}
	if got := playerListedAlbum("", "甲", "同名歌", 200); got != "" {
		t.Errorf("酷我在放时不给波点登记的专辑: %q", got)
	}
	// 两家都有这一首:在放的是谁就用谁那份。
	kuwoDir := t.TempDir()
	writeTestKuwoLrcx(t, kuwoDir, "甲&乙 - 合唱 - 888.lrcx",
		"[ver:v1.0]\n[ti:合唱]\n[ar:甲&乙]\n[al:1]\n[offset:0]\n[00:01.000]<0,0>酷\n[00:05.000]<0,0>我\n", time.Time{})
	resetKuwoLocalIndex(t, kuwoDir)
	if r, ok := kuwoOnDeviceLyric("甲&乙", "合唱", 180); !ok || !strings.Contains(r.lyrics, "酷") {
		t.Fatalf("酷我在放先用酷我那份: %+v %v", r, ok)
	}
	setNativeLyricSourcesForPlayer(bodianMusicBundleID)
	if r, ok := kuwoOnDeviceLyric("甲&乙", "合唱", 180); !ok || r.rid != "103" || !strings.Contains(r.lyrics, "你好") {
		t.Fatalf("波点在放先用波点那份: %+v %v", r, ok)
	}
	q := ProviderQuery{Artist: "甲", Title: "同名歌", SourceTitle: "同名歌", DurationSecs: 200}
	if id := playerTrackIDReaders["kuwo"](t.Context(), q, RoundEnv{}); id != "101" {
		t.Errorf("波点在放时给插件的酷我曲目 id = %q", id)
	}
	if got := (&poller{ctx: t.Context()}).albumHintFor(snapshot{Bundle: bodianMusicBundleID, Artist: "甲", Title: "同名歌", Duration: 200}); got != "旧专辑" {
		t.Errorf("上送的专辑 = %q", got)
	}
	if got := playerListedAlbum("", "甲", "同名歌", 200); got != "旧专辑" {
		t.Errorf("波点在放时给它登记的专辑: %q", got)
	}
}

// 波点记的也是酷我的曲目 id:另一首的歌曲页不能跟着合并过来,同一首的照带。
func TestBodianSongIDGuardsMergedKuwoURL(t *testing.T) {
	page := kuwoSongPageURL("2")
	for _, c := range []struct{ winner, want string }{{"1", ""}, {"2", page}, {"", page}} {
		w := enrichEntry{}
		if c.winner != "" {
			w.PlayerSongIDs = map[string]string{bodianMusicBundleID: c.winner}
		}
		got := mergePeripheralInto(w, enrichEntry{PlayerSongIDs: map[string]string{bodianMusicBundleID: "2"}, KuwoURL: page})
		if got.KuwoURL != c.want {
			t.Errorf("胜者的波点 id %q: 歌曲页 %q,应为 %q", c.winner, got.KuwoURL, c.want)
		}
	}
}
