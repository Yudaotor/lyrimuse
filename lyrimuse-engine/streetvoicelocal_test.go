package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"log"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// 街声歌曲缓存库(streetvoicelocal.go):造一份同表结构的库,歌曲写在 -wal 里(街声换歌时就是这样),
// 只读快照能读到、原库目录一个字节不动;对不上、不止一首、没有库都当没有。

type streetVoiceTestSong struct {
	pk, user       int
	id, name       string
	length         string
	nick, username string
}

// streetVoiceTestDB 在 path 造库:实体表、上传者、资料三张表,songs 写进 -wal(关库不做检查点)。
func streetVoiceTestDB(t *testing.T, path string, songs []streetVoiceTestSong) {
	t.Helper()
	for _, suffix := range []string{"", "-wal", "-shm"} {
		_ = os.Remove(path + suffix)
	}
	var b strings.Builder
	b.WriteString(`CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER PRIMARY KEY, Z_NAME VARCHAR, Z_SUPER INTEGER, Z_MAX INTEGER);
INSERT INTO Z_PRIMARYKEY VALUES (14,'ManagedAlbum',13,0),(15,'ManagedPlaylist',13,0),(16,'ManagedSong',13,0),(23,'ManagedUser',0,0);
CREATE TABLE ZMANAGEDPLAYABLEITEM (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZID INTEGER, ZNAME VARCHAR, ZLENGTH INTEGER, ZUSER INTEGER, ZTYPE VARCHAR);
CREATE TABLE ZMANAGEDUSER (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZID INTEGER, ZPROFILE INTEGER, ZUSERNAME VARCHAR, ZEMAIL VARCHAR);
CREATE TABLE ZNONIDENTIFIABLEMANAGEDPROFILE (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZNICKNAME VARCHAR);
INSERT INTO ZMANAGEDPLAYABLEITEM VALUES (1,15,9001,'田广润KJ',300,1,'playlist');
`)
	q := func(s string) string { return "'" + strings.ReplaceAll(s, "'", "''") + "'" }
	for _, s := range songs {
		b.WriteString("INSERT OR IGNORE INTO ZNONIDENTIFIABLEMANAGEDPROFILE VALUES (" + strconv.Itoa(s.user) + ",28," + q(s.nick) + ");\n")
		b.WriteString("INSERT OR IGNORE INTO ZMANAGEDUSER VALUES (" + strconv.Itoa(s.user) + ",23," + strconv.Itoa(s.user) + "," + strconv.Itoa(s.user) + "," +
			q(s.username) + ",'someone@example.com');\n")
		b.WriteString("INSERT INTO ZMANAGEDPLAYABLEITEM VALUES (" + strconv.Itoa(s.pk) + ",16," + s.id + "," + q(s.name) + "," + s.length + "," +
			strconv.Itoa(s.user) + ",'song');\n")
	}
	cmd := exec.Command("/usr/bin/sqlite3", path)
	cmd.Stdin = strings.NewReader(".dbconfig no_ckpt_on_close on\nPRAGMA journal_mode=WAL;\n" + sqliteBatch(b.String()))
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("sqlite3: %v %s", err, out)
	}
	if st, err := os.Stat(path + "-wal"); err != nil || st.Size() == 0 {
		t.Fatalf("test rows should stay in the WAL: %v", err)
	}
}

func withStreetVoiceDB(t *testing.T, path string) {
	t.Helper()
	saved, savedRoot := streetVoiceDBOverride, streetVoiceSnapshotRoot
	streetVoiceDBOverride = path
	streetVoiceSnapshotRoot = filepath.Join(t.TempDir(), "snapshots")
	if err := os.Mkdir(streetVoiceSnapshotRoot, 0o700); err != nil {
		t.Fatal(err)
	}
	streetVoiceMu.Lock()
	streetVoiceSeenPath = ""
	streetVoiceMu.Unlock()
	t.Cleanup(func() {
		streetVoiceDBOverride, streetVoiceSnapshotRoot = saved, savedRoot
		streetVoiceMu.Lock()
		streetVoiceSeenPath, streetVoiceSeenSongs, streetVoiceSeenOK = "", nil, false
		streetVoiceMu.Unlock()
	})
}

func streetVoiceDirState(t *testing.T, dir string) map[string]string {
	t.Helper()
	ents, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]string{}
	for _, e := range ents {
		st, err := os.Stat(filepath.Join(dir, e.Name()))
		if err != nil {
			t.Fatal(err)
		}
		b, err := os.ReadFile(filepath.Join(dir, e.Name()))
		if err != nil {
			t.Fatal(err)
		}
		sum := sha256.Sum256(b)
		out[e.Name()] = st.ModTime().Format(time.RFC3339Nano) + " " + hex.EncodeToString(sum[:8])
	}
	return out
}

var streetVoiceTestSongs = []streetVoiceTestSong{
	{pk: 2, user: 1, id: "605328", name: "田广润 KJ - 作伴 feat. SBOWE - Live at 城市舞台", length: "202", nick: "田广润KJ", username: "kjtien"},
	{pk: 3, user: 2, id: "540750", name: "“世界上的另一个我”", length: "238", nick: "阿肆", username: "aaasi"},
	{pk: 4, user: 3, id: "111", name: "同名", length: "200", nick: "撞名", username: "dup_a"},
	{pk: 5, user: 3, id: "222", name: "同名", length: "210", nick: "撞名", username: "dup_a"},
	{pk: 6, user: 4, id: "333", name: "坏用户名", length: "180", nick: "某人", username: "../x"},
}

func TestStreetVoicePlayingSong(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "streetvoice_13.sqlite")
	streetVoiceTestDB(t, path, streetVoiceTestSongs)
	withStreetVoiceDB(t, path)
	before := streetVoiceDirState(t, dir)

	s, ok := streetVoicePlayingSong("田广润KJ", "田广润 KJ - 作伴 feat. SBOWE - Live at 城市舞台")
	if !ok || s.ID != "605328" || s.lengthSecs() != 202 || s.Username != "kjtien" {
		t.Fatalf("写在 -wal 里的那首要读得到: %+v %v", s, ok)
	}
	if got := streetVoiceSongPageURL(s.Username, s.ID); got != "https://www.streetvoice.cn/kjtien/songs/605328/" {
		t.Fatalf("歌曲页 = %q", got)
	}
	if s, ok := streetVoicePlayingSong("阿肆", "“世界上的另一个我”"); !ok || s.ID != "540750" {
		t.Fatalf("全角引号的歌名原样对上: %+v %v", s, ok)
	}
	for _, c := range []struct{ name, artist, title string }{
		{"歌名对不上", "阿肆", "世界上的另一个你"},
		{"歌手对不上", "别人", "“世界上的另一个我”"},
		{"歌单那一行不算歌", "田广润KJ", "田广润KJ"},
		{"同歌手同歌名两首、id 不同", "撞名", "同名"},
		{"空歌手", "", "同名"},
	} {
		if s, ok := streetVoicePlayingSong(c.artist, c.title); ok {
			t.Errorf("%s: 不该认出 %+v", c.name, s)
		}
	}
	if s, ok := streetVoicePlayingSong("某人", "坏用户名"); !ok || streetVoiceSongPageURL(s.Username, s.ID) != "" {
		t.Fatalf("用户名形状不对:曲目照认、歌曲页不拼: %+v %v", s, ok)
	}
	after := streetVoiceDirState(t, dir)
	if len(after) != len(before) {
		t.Fatalf("原库目录多了 / 少了文件: %v → %v", before, after)
	}
	for k, v := range before {
		if after[k] != v {
			t.Fatalf("原库 %s 被改动: %s → %s", k, v, after[k])
		}
	}
	if left, err := os.ReadDir(streetVoiceSnapshotRoot); err != nil || len(left) != 0 {
		t.Fatalf("快照目录没删干净: %v %v", left, err)
	}
}

// 对上多首时每一拍都会再问一次(会话没有曲长时 streetVoiceSessionDurationSecs 每拍都问):同一对只记一行日志,换一对再记。
func TestStreetVoiceAmbiguousMatchLogsOnce(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "streetvoice_13.sqlite")
	streetVoiceTestDB(t, path, streetVoiceTestSongs)
	withStreetVoiceDB(t, path)
	streetVoiceAmbiguousMu.Lock()
	streetVoiceAmbiguousLogged = ""
	streetVoiceAmbiguousMu.Unlock()
	var buf bytes.Buffer
	prev := log.Writer()
	log.SetOutput(&buf)
	t.Cleanup(func() { log.SetOutput(prev) })
	for range 3 {
		if _, ok := streetVoicePlayingSong("撞名", "同名"); ok {
			t.Fatal("同歌手同歌名两首、id 不同:不该认出")
		}
	}
	if got := strings.Count(buf.String(), "matches 2 songs"); got != 1 {
		t.Fatalf("同一对连问三次只记一行,记了 %d 行:\n%s", got, buf.String())
	}
	if _, ok := streetVoicePlayingSong("阿肆", "“世界上的另一个我”"); !ok {
		t.Fatal("唯一对上的照常认出")
	}
	if !streetVoiceFirstAmbiguous("另一对") || streetVoiceFirstAmbiguous("另一对") || !streetVoiceFirstAmbiguous(loosenEnrichKey("撞名|同名")) {
		t.Fatal("换一对再记一次,同一对第二次不记,换回原来那对再记")
	}
}

func TestStreetVoiceSongLengthRange(t *testing.T) {
	for _, c := range []struct {
		secs, want float64
	}{
		{202, 202}, {0, 0}, {-3, 0}, {3*60*60 + 1, 0}, {3 * 60 * 60, 3 * 60 * 60}, {math.NaN(), 0},
	} {
		if got := (streetVoiceCachedSong{LengthSecs: c.secs}).lengthSecs(); got != c.want {
			t.Errorf("lengthSecs(%v) = %v, want %v", c.secs, got, c.want)
		}
	}
}

func TestStreetVoiceSongsCacheFollowsWAL(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "streetvoice_13.sqlite")
	streetVoiceTestDB(t, path, streetVoiceTestSongs[:1])
	withStreetVoiceDB(t, path)
	if _, ok := streetVoicePlayingSong("阿肆", "“世界上的另一个我”"); ok {
		t.Fatal("还没写进库的歌不该认出")
	}
	streetVoiceTestDB(t, path, streetVoiceTestSongs[:2])
	later := time.Now().Add(time.Minute)
	if err := os.Chtimes(path+"-wal", later, later); err != nil {
		t.Fatal(err)
	}
	if s, ok := streetVoicePlayingSong("阿肆", "“世界上的另一个我”"); !ok || s.ID != "540750" {
		t.Fatalf("-wal 变了要重读: %+v %v", s, ok)
	}
}

func TestStreetVoiceSongsWithoutDB(t *testing.T) {
	dir := t.TempDir()
	withStreetVoiceDB(t, filepath.Join(dir, "streetvoice_13.sqlite"))
	if _, ok := streetVoiceSongs(); ok {
		t.Fatal("没有库:读不到")
	}
	bad := filepath.Join(dir, "bad.sqlite")
	if err := os.WriteFile(bad, []byte("not a database"), 0o600); err != nil {
		t.Fatal(err)
	}
	withStreetVoiceDB(t, bad)
	if _, ok := streetVoiceSongs(); ok {
		t.Fatal("不是库:读不到")
	}
	streetVoiceDBOverride = ""
	if got := streetVoiceDBFileName(dir); got != "streetvoice_13.sqlite" {
		t.Fatalf("目录里没有库文件:给默认名,得到 %q", got)
	}
	for _, n := range []string{"streetvoice_9.sqlite", "streetvoice_14.sqlite", "streetvoice_x.sqlite", "streetvoice_15.sqlite-wal"} {
		if err := os.WriteFile(filepath.Join(dir, n), nil, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if got := streetVoiceDBFileName(dir); got != "streetvoice_14.sqlite" {
		t.Fatalf("取版本号最大的库,得到 %q", got)
	}
}

func TestStreetVoiceSongPageURLShape(t *testing.T) {
	for _, c := range []struct{ user, id, want string }{
		{"kjtien", "605328", "https://www.streetvoice.cn/kjtien/songs/605328/"},
		{"white_field_zs0", "776742", "https://www.streetvoice.cn/white_field_zs0/songs/776742/"},
		{"a.b-c", "1", "https://www.streetvoice.cn/a.b-c/songs/1/"},
		{"", "1", ""},
		{".hidden", "1", ""},
		{"a/b", "1", ""},
		{"kjtien", "", ""},
		{"kjtien", "12a", ""},
		{"kjtien", strings.Repeat("9", 21), ""},
		{strings.Repeat("a", 65), "1", ""},
	} {
		if got := streetVoiceSongPageURL(c.user, c.id); got != c.want {
			t.Errorf("streetVoiceSongPageURL(%q, %q) = %q, want %q", c.user, c.id, got, c.want)
		}
	}
}

// 打卡时长:缓存库有这首时用它的时长,优先于歌词判决;读不到时退回歌词判决。
func TestStreetVoiceSessionDurationPrefersClientCache(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "streetvoice_13.sqlite")
	streetVoiceTestDB(t, path, []streetVoiceTestSong{{pk: 2, user: 1, id: "7", name: "那些年", length: "245", nick: "胡夏", username: "huxia"}})
	withStreetVoiceDB(t, path)
	sv := streetVoiceSong(0, true)
	withStreetVoiceDecision(t, sv, 228.5)
	if got := streetVoiceSessionDurationSecs(true, 0, sv); got != 245 {
		t.Fatalf("缓存库有这首:用它的 245 秒,得到 %v", got)
	}
	streetVoiceDBOverride = filepath.Join(dir, "missing.sqlite")
	if got := streetVoiceSessionDurationSecs(true, 0, sv); got != 228.5 {
		t.Fatalf("读不到库:退回歌词判决的 228.5 秒,得到 %v", got)
	}
}

// 曲目 id 和歌曲页记进条目;合并两条写法时,胜者记的是另一个街声 id 就不带败者的歌曲页。
func TestStreetVoicePlayerCatalogIDs(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "streetvoice_13.sqlite")
	streetVoiceTestDB(t, path, streetVoiceTestSongs[:2])
	withStreetVoiceDB(t, path)
	playerCatalogMu.Lock()
	playerCatalogMemo = map[string]playerCatalogAt{}
	playerCatalogMu.Unlock()
	ids := playerCatalogIDsFor(streetVoiceCNBundleID, "阿肆", "“世界上的另一个我”", "", 0)
	if ids.songID != "540750" || ids.song != "https://www.streetvoice.cn/aaasi/songs/540750/" {
		t.Fatalf("catalog ids = %+v", ids)
	}
	var e enrichEntry
	if !applyPlayerCatalogIDsLocked(&e, streetVoiceCNBundleID, ids) ||
		e.PlayerSongIDs[streetVoiceCNBundleID] != "540750" || e.StreetVoiceURL != ids.song {
		t.Fatalf("entry = %+v", e)
	}
	if applyPlayerCatalogIDsLocked(&e, streetVoiceCNBundleID, ids) {
		t.Fatal("同样的 id 再记一次不算改动")
	}
	if applyPlayerCatalogIDsLocked(&e, streetVoiceCNBundleID, playerCatalogIDs{}) || e.StreetVoiceURL == "" {
		t.Fatal("这一拍没读到:记下的留着")
	}
	if got := e.fields()["streetvoice_url"]; got != ids.song {
		t.Fatalf("fields() 带歌曲页: %q", got)
	}
	if none := playerCatalogIDsFor(streetVoiceCNBundleID, "阿肆", "别的歌", "", 0); none != (playerCatalogIDs{}) {
		t.Fatalf("对不上:不记, %+v", none)
	}
	loser := enrichEntry{PlayerSongIDs: map[string]string{streetVoiceCNBundleID: "2"}, StreetVoiceURL: "https://www.streetvoice.cn/x/songs/2/"}
	if merged := mergePeripheralInto(enrichEntry{PlayerSongIDs: map[string]string{streetVoiceCNBundleID: "1"}}, loser); merged.StreetVoiceURL != "" {
		t.Fatalf("胜者是另一个街声 id:不带败者的歌曲页, %q", merged.StreetVoiceURL)
	}
	if merged := mergePeripheralInto(enrichEntry{}, loser); merged.StreetVoiceURL != loser.StreetVoiceURL {
		t.Fatalf("胜者没记街声 id:带上败者的歌曲页, %q", merged.StreetVoiceURL)
	}
}
