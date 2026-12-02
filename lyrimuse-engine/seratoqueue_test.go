package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"testing"
)

// seratoPrepareDDL:真机 Serato DJ Lite 5.1 的 master.sqlite 里这几张表的建表语句(只读导出,去掉了注释和触发器:触发器调
// Serato 自己的表和函数)。
const seratoPrepareDDL = `
CREATE TABLE connection
(
	location_id     INTEGER PRIMARY KEY NOT NULL,
	database_uri    TEXT NOT NULL
);
CREATE TABLE container
(
	id						INTEGER PRIMARY KEY AUTOINCREMENT,
	parent_id				INTEGER DEFAULT NULL,
	name					TEXT NOT NULL,
	type					INTEGER CHECK( type IS NOT NULL AND type >= 0 ) DEFAULT 1,
	list_order				INTEGER NOT NULL,
	space_id				INTEGER DEFAULT NULL,
	time_added				INTEGER NOT NULL DEFAULT (strftime('%s', 'now')),
	expanded				INTEGER NOT NULL DEFAULT 0,
	portable_id				TEXT NOT NULL DEFAULT '',
	color					INTEGER,
	UNIQUE(parent_id, name COLLATE NOCASE, type),
	FOREIGN KEY(parent_id) REFERENCES container(id) ON DELETE CASCADE,
	FOREIGN KEY(space_id) REFERENCES space(id) ON DELETE CASCADE
);
CREATE TABLE container_asset
(
	id                          INTEGER PRIMARY KEY AUTOINCREMENT,
	asset_id					INTEGER NOT NULL,
	location_container_id       INTEGER NOT NULL,
	space_asset_id              INTEGER NOT NULL,
	external_container_asset_id INTEGER,
	list_order                  INTEGER NOT NULL,
	time_added                  INTEGER NOT NULL DEFAULT (strftime('%s', 'now')),
	FOREIGN KEY( location_container_id ) REFERENCES location_container( id ) ON DELETE CASCADE,
	FOREIGN KEY( space_asset_id ) REFERENCES space_asset( id ) ON DELETE CASCADE
);
CREATE TABLE location
(
	id						INTEGER PRIMARY KEY,
	path					TEXT,
	uuid					BLOB,
	revision				INT NOT NULL DEFAULT 0,
	show_when_disconnected  INT NOT NULL DEFAULT 0,
	last_sync_time			INTEGER NOT NULL DEFAULT 0,
	last_sync_secret		INTEGER NOT NULL DEFAULT 0
);
CREATE VIEW location_connections(location_id, uuid, database_uri, show_when_disconnected) AS
	SELECT id, uuid, database_uri, show_when_disconnected
	FROM main.location LEFT OUTER JOIN connection ON main.location.id=connection.location_id;
CREATE TABLE location_container
(
	id						INTEGER PRIMARY KEY,
	container_id			INTEGER NOT NULL,
	location_id				INTEGER NOT NULL,
	external_container_id	INTEGER,
	UNIQUE( container_id, location_id ),
	FOREIGN KEY( container_id ) REFERENCES container( id ) ON DELETE CASCADE,
	FOREIGN KEY( location_id ) REFERENCES location( id ) ON DELETE CASCADE
);
CREATE TABLE asset
(
	id INTEGER PRIMARY KEY AUTOINCREMENT, external_id INTEGER NOT NULL, location_id INTEGER NOT NULL,
	portable_id TEXT NOT NULL DEFAULT '', file_name TEXT DEFAULT NULL, file_size INTEGER, file_bit_rate REAL,
	file_sample_rate REAL, type TEXT NOT NULL DEFAULT '', format TEXT NOT NULL DEFAULT '',
	artist TEXT NOT NULL DEFAULT '', color INTEGER, comments TEXT NOT NULL DEFAULT '',
	comment_language TEXT NOT NULL DEFAULT '', comment_descriptor TEXT NOT NULL DEFAULT '',
	grouping TEXT NOT NULL DEFAULT '', remixer TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '',
	album TEXT NOT NULL DEFAULT '', composer TEXT NOT NULL DEFAULT '', year TEXT NOT NULL DEFAULT '',
	genre TEXT NOT NULL DEFAULT '', key TEXT NOT NULL DEFAULT '', label TEXT NOT NULL DEFAULT '',
	rating REAL CHECK (rating IS NULL OR (rating BETWEEN 0 AND 1)), emoji TEXT NOT NULL DEFAULT '',
	bpm REAL, length_sec INTEGER, length_ms INTEGER,
	time_added INTEGER NOT NULL DEFAULT (strftime('%s', 'now')),
	time_modified INTEGER NOT NULL DEFAULT (strftime('%s', 'now')), part_of_set TEXT NOT NULL DEFAULT '',
	track_number TEXT NOT NULL DEFAULT '', video_portable_id TEXT, is_corrupt INTEGER NOT NULL DEFAULT 0,
	corrupt_description TEXT, is_missing INTEGER NOT NULL DEFAULT 0, is_readonly INTEGER NOT NULL DEFAULT 0,
	is_beatgrid_locked INTEGER NOT NULL DEFAULT 0,
	third_party_type INTEGER CHECK( third_party_type IS NOT NULL AND third_party_type >= 0 ) DEFAULT 0,
	is_stale INTEGER NOT NULL DEFAULT 0, is_whitelabel INTEGER NOT NULL DEFAULT 0,
	is_karaoke INTEGER NOT NULL DEFAULT 0, dj_play_count INTEGER,
	dj_recently_played INTEGER NOT NULL DEFAULT 0, analysis_flags INTEGER NOT NULL DEFAULT 0,
	architectures INTEGER NOT NULL DEFAULT 0, stems_analyze_state INTEGER NOT NULL DEFAULT 0,
	type_specific_data TEXT, import_id BLOB, explicit INTEGER NOT NULL DEFAULT 0, pending_tempo_map_analysis INTEGER,
	file_name_norm TEXT, name_norm TEXT, artist_norm TEXT, album_norm TEXT, genre_norm TEXT, comments_norm TEXT,
	label_norm TEXT, remixer_norm TEXT, grouping_norm TEXT, composer_norm TEXT, year_norm TEXT, key_norm TEXT,
	key_value INTEGER NOT NULL DEFAULT -1,
	FOREIGN KEY(location_id) REFERENCES location(id) ON DELETE CASCADE
);
`

// seratoPrepareBase:真机库里的容器骨架(Prepare 面板 id 16、它的根 3,一个 crate 17)和本机曲库(location 2 → root.sqlite)、
// 外接盘曲库(location 5)。
const seratoPrepareBase = `
INSERT INTO container (id, parent_id, name, type, list_order, space_id) VALUES
 (0, NULL, 'root', 0, 0, NULL), (3, 0, 'Prepare root', 0, 3, 3), (5, 0, 'Serato Library root', 0, 5, 5),
 (16, 3, 'Prepare', 1, 2, 3), (17, 5, 'Serato Scratch Samples', 1, 1, 5);
INSERT INTO location (id, path) VALUES (2, NULL), (5, NULL);
INSERT INTO connection (location_id, database_uri) VALUES
 (2, '/Users/x/Library/Application Support/Serato/Library/root.sqlite'), (5, '/Volumes/DJ/_Serato_/database.sqlite');
INSERT INTO location_container (id, container_id, location_id, external_container_id) VALUES (4, 17, 2, 4), (13, 16, 2, 16);
`

type seratoAssetFixture struct {
	id                  int
	location            int
	portable            string
	name, artist, album string
	lengthMS            int
}

type seratoMemberFixture struct {
	asset, container, order int
}

// withSeratoDB 按真机表结构造一份库,路径指给 seratoLibraryOverride。
func withSeratoDB(t *testing.T, assets []seratoAssetFixture, members []seratoMemberFixture, extra string) string {
	t.Helper()
	var sql strings.Builder
	sql.WriteString(seratoPrepareDDL)
	sql.WriteString(seratoPrepareBase)
	esc := func(s string) string { return strings.ReplaceAll(s, "'", "''") }
	for _, a := range assets {
		length := "NULL"
		if a.lengthMS > 0 {
			length = fmt.Sprint(a.lengthMS)
		}
		fmt.Fprintf(&sql, "INSERT INTO asset (id, external_id, location_id, portable_id, name, artist, album, length_ms) VALUES (%d, %d, %d, '%s', '%s', '%s', '%s', %s);\n",
			a.id, a.id, a.location, esc(a.portable), esc(a.name), esc(a.artist), esc(a.album), length)
	}
	for i, m := range members {
		lc := 13
		if m.container == 17 {
			lc = 4
		}
		fmt.Fprintf(&sql, "INSERT INTO container_asset (id, asset_id, location_container_id, space_asset_id, list_order) VALUES (%d, %d, %d, %d, %d);\n",
			i+1, m.asset, lc, m.asset, m.order)
	}
	sql.WriteString(extra)
	path := filepath.Join(t.TempDir(), "master.sqlite")
	cmd := exec.Command("/usr/bin/sqlite3", path)
	cmd.Stdin = strings.NewReader(sqliteBatch(sql.String()))
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("建库失败: %v\n%s", err, out)
	}
	saved := seratoLibraryOverride
	seratoLibraryOverride = path
	t.Cleanup(func() { seratoLibraryOverride = saved })
	return path
}

func seratoTitles(tracks []upcomingTrack) string {
	var names []string
	for _, t := range tracks {
		names = append(names, t.title)
	}
	return strings.Join(names, ",")
}

var seratoFixtureAssets = []seratoAssetFixture{
	{1, 2, "Users/x/Music/Set/a.mp3", "A", "Band", "Live", 240065},
	{2, 2, "Users/x/Music/Set/b.mp3", "B", "Band", "Live", 180000},
	{3, 2, "Users/x/Music/Set/c.mp3", "C", "Other", "", 0},
	{4, 5, "Music/d.flac", "D", "Band", "Ext", 200000},
	{5, 2, "Users/x/Music/Set/untagged.wav", "Band - Untagged", "", "", 60000},
	{6, 2, "Users/x/Music/_Serato_/Imported/ScratchBankSamples/Oww.mp3", "Oww", "Serato", "Serato Scratch Samples", 1000},
	{7, 2, "Users/x/Music/Set/e.mp3", "E", "Band", "Live", 0},
}

func TestSeratoUpcomingReadsPrepareInPanelOrder(t *testing.T) {
	withSeratoDB(t, seratoFixtureAssets, []seratoMemberFixture{
		{asset: 4, container: 16, order: 3},
		{asset: 2, container: 16, order: 1},
		{asset: 5, container: 16, order: 2},
		{asset: 6, container: 16, order: 4},
		{asset: 3, container: 16, order: 5},
		{asset: 7, container: 16, order: 6},
		{asset: 1, container: 17, order: 1},
	}, "")
	res, ok := seratoUpcoming("Band", "A", 5)
	if !ok || seratoTitles(res) != "B,D,C,E" {
		t.Fatalf("按面板顺序取、跳过没标签的和自带采样、别的 crate 不算: ok=%v %q", ok, seratoTitles(res))
	}
	b, d, c, e := res[0], res[1], res[2], res[3]
	if b.path != "/Users/x/Music/Set/b.mp3" || b.duration != 180 || b.album != "Live" || b.artist != "Band" {
		t.Errorf("本机曲库: 路径补开头斜杠、时长取毫秒那一列: %+v", b)
	}
	if d.path != "/Volumes/DJ/Music/d.flac" {
		t.Errorf("外接盘曲库: 路径接在 _Serato_ 的上一级后面: %q", d.path)
	}
	if c.duration != 0 || e.duration != 0 {
		t.Errorf("没有时长交 0: %v %v", c.duration, e.duration)
	}
	if res, ok := seratoUpcoming("Band", "A", 2); !ok || seratoTitles(res) != "B,D" {
		t.Errorf("最多取 n 首: %q", seratoTitles(res))
	}
}

func TestSeratoUpcomingSkipsTheCurrentTrack(t *testing.T) {
	withSeratoDB(t, seratoFixtureAssets, []seratoMemberFixture{
		{asset: 1, container: 16, order: 1},
		{asset: 2, container: 16, order: 2},
		{asset: 4, container: 16, order: 3},
	}, "")
	if res, ok := seratoUpcoming("Band", "A", 5); !ok || seratoTitles(res) != "B,D" {
		t.Errorf("当前这首也在面板里时跳过它(按歌名歌手): %q", seratoTitles(res))
	}
	savedCur := localFileCurrent
	localFileCurrent.path, localFileCurrent.artist, localFileCurrent.title = "/Users/x/Music/Set/b.mp3", "DJ Edit", "Something"
	t.Cleanup(func() { localFileCurrent = savedCur })
	if res, ok := seratoUpcoming("DJ Edit", "Something", 5); !ok || seratoTitles(res) != "A,D" {
		t.Errorf("App 报了当前文件时按文件认: %q", seratoTitles(res))
	}
}

func TestSeratoUpcomingFallsBackWhenPrepareHasNothing(t *testing.T) {
	withSeratoDB(t, seratoFixtureAssets, []seratoMemberFixture{{asset: 1, container: 17, order: 1}}, "")
	if res, ok := seratoUpcoming("Band", "A", 5); ok {
		t.Errorf("面板空时退回同专辑预取: %v", res)
	}
	withSeratoDB(t, seratoFixtureAssets, []seratoMemberFixture{
		{asset: 1, container: 16, order: 1},
		{asset: 5, container: 16, order: 2},
		{asset: 6, container: 16, order: 3},
	}, "")
	if res, ok := seratoUpcoming("Band", "A", 5); ok {
		t.Errorf("面板里只有当前这首、没标签的和采样时退回: %v", res)
	}
	saved := seratoLibraryOverride
	seratoLibraryOverride = filepath.Join(t.TempDir(), "nope.sqlite")
	t.Cleanup(func() { seratoLibraryOverride = saved })
	if _, ok := seratoUpcoming("Band", "A", 5); ok {
		t.Error("库不在时退回")
	}
	if seratoPrepareStamp() != "" {
		t.Error("库不在时标记为空")
	}
}

// 库的结构变了(没有 container_asset):记解析器漂移、退回;曲库视图没了照样读,只是没有外接盘的位置。
func TestSeratoUpcomingSchemaDrift(t *testing.T) {
	withSeratoDB(t, seratoFixtureAssets, []seratoMemberFixture{
		{asset: 4, container: 16, order: 1},
		{asset: 2, container: 16, order: 2},
	}, "DROP VIEW location_connections;\n")
	res, ok := seratoUpcoming("Band", "A", 5)
	if !ok || seratoTitles(res) != "D,B" || res[0].path != "/Music/d.flac" {
		t.Errorf("曲库视图查不了时不带曲库再查: ok=%v %+v", ok, res)
	}
	withSeratoDB(t, seratoFixtureAssets, nil, "DROP TABLE container_asset;\n")
	parserDriftMu.Lock()
	savedDrift := parserDrift
	parserDrift = map[string]*parserDriftEntry{}
	parserDriftMu.Unlock()
	t.Cleanup(func() {
		parserDriftMu.Lock()
		parserDrift = savedDrift
		parserDriftMu.Unlock()
	})
	if _, ok := seratoUpcoming("Band", "A", 5); ok {
		t.Error("表没了时退回")
	}
	if e := parserDrift["serato-prepare"]; e == nil || e.Streak != 1 || !strings.Contains(e.Detail, "container_asset") {
		t.Errorf("表没了记解析器漂移: %+v", e)
	}
}

// Serato 退出时并完 WAL、删了 -wal / -shm:mode=ro 打不开,退到 mode=ro&immutable=1 照样读得到。
func TestSeratoUpcomingReadsWALLibraryAfterSeratoQuits(t *testing.T) {
	path := withSeratoDB(t, seratoFixtureAssets, []seratoMemberFixture{{asset: 2, container: 16, order: 1}}, "")
	if out, err := exec.Command("/usr/bin/sqlite3", path, "PRAGMA journal_mode=WAL;").CombinedOutput(); err != nil {
		t.Fatalf("切 WAL 失败: %v\n%s", err, out)
	}
	if _, err := os.Stat(path + "-wal"); err == nil {
		t.Fatal("关库后 -wal 该被删掉")
	}
	if _, err := exec.Command("/usr/bin/sqlite3", "file:"+path+"?mode=ro", "SELECT 1 FROM asset").Output(); err == nil {
		t.Skip("这一版 sqlite3 在没有 -wal 时也能只读打开,退路走不到")
	}
	if res, ok := seratoUpcoming("Band", "A", 5); !ok || seratoTitles(res) != "B" {
		t.Errorf("退到 immutable 照样读: ok=%v %q", ok, seratoTitles(res))
	}
	if _, err := os.Stat(path + "-wal"); err == nil {
		t.Error("只读读库不该建 -wal")
	}
}

// 面板变了标记跟着变,库文件没变时不重查;成员一样时标记一样。
func TestSeratoPrepareStampFollowsThePanel(t *testing.T) {
	path := withSeratoDB(t, seratoFixtureAssets, []seratoMemberFixture{{asset: 2, container: 16, order: 1}}, "")
	seratoPrepareStampMemo.Lock()
	seratoPrepareStampMemo.file, seratoPrepareStampMemo.stamp = "", ""
	seratoPrepareStampMemo.Unlock()
	first := seratoPrepareStamp()
	if !strings.Contains(first, "2") || !strings.HasPrefix(first, "serato:") {
		t.Fatalf("标记带面板成员: %q", first)
	}
	if got := upcomingQueueStamp(seratoDJBundleID); got != first {
		t.Errorf("分发到 Serato 的标记: %q", got)
	}
	cmd := exec.Command("/usr/bin/sqlite3", path, "INSERT INTO container_asset (asset_id, location_container_id, space_asset_id, list_order) VALUES (4, 13, 4, 2);")
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("改库失败: %v\n%s", err, out)
	}
	bumpMTime(t, path)
	second := seratoPrepareStamp()
	if second == first || !strings.Contains(second, "4") {
		t.Errorf("拖进一首后标记变了: %q → %q", first, second)
	}
	if again := seratoPrepareStamp(); again != second {
		t.Errorf("库没变时标记不变: %q → %q", second, again)
	}
}

// bumpMTime 把文件改动时刻往后挪一秒:同一秒里连着改两次时按时刻判不出变化。
func bumpMTime(t *testing.T, path string) {
	t.Helper()
	st, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	next := st.ModTime().Add(1e9)
	if err := os.Chtimes(path, next, next); err != nil {
		t.Fatal(err)
	}
}

func TestSeratoPathHelpers(t *testing.T) {
	for _, c := range []struct{ portable, library, want string }{
		{"Users/x/a.mp3", "/Users/x/Library/Application Support/Serato/Library/root.sqlite", "/Users/x/a.mp3"},
		{"/Users/x/a.mp3", "", "/Users/x/a.mp3"},
		{"Music/a.mp3", "/Volumes/DJ/_Serato_/database.sqlite", "/Volumes/DJ/Music/a.mp3"},
		{"Music/a.mp3", "/_Serato_/database.sqlite", "/Music/a.mp3"},
		{"", "/Volumes/DJ/_Serato_/database.sqlite", ""},
		// 流媒体曲目(真机 asset / history_entry 的 portable_id)没有文件,别拼成 /streaming://…
		{"streaming://apple_music/1178538974", "/Users/x/Library/Application Support/Serato/Library/apple_music.sqlite", ""},
		{"streaming://tidal/12345", "", ""},
	} {
		if got := seratoFilePath(c.portable, c.library); got != c.want {
			t.Errorf("seratoFilePath(%q, %q) = %q, 期望 %q", c.portable, c.library, got, c.want)
		}
	}
	for portable, want := range map[string]bool{
		"streaming://apple_music/1178538974": true,
		"streaming://beatport/987":           true,
		"Users/x/Music/a://b.mp3":            false,
		"Users/x/Music/a.mp3":                false,
		"://x":                               false,
	} {
		if got := seratoIsStreaming(portable); got != want {
			t.Errorf("seratoIsStreaming(%q) = %v, 期望 %v", portable, got, want)
		}
	}
	for portable, want := range map[string]bool{
		"Users/x/Music/_Serato_/Imported/ScratchBankSamples/Oww.mp3":        true,
		"Users/x/Music/_Serato_/Imported/Samples/Airhorn.wav":               true,
		"Users/x/Music/_Serato_/Imported/Scratch Beats/Beat 1.mp3":          true,
		"Users/x/Music/_Serato_/Imported/Serato Demo Tracks/01 - Track.mp3": false,
		"Users/x/Music/Samples/a.mp3":                                       false,
		"Users/x/Music/_Serato_/Imported/Samples":                           false,
		"Volumes/DJ/_Serato_/Imported/ScratchBankSamples/sub/Hey You!.mp3":  true,
	} {
		if got := seratoBundledSample(portable); got != want {
			t.Errorf("seratoBundledSample(%q) = %v, 期望 %v", portable, got, want)
		}
	}
}

// 采样目录跟 App 的 SeratoPlayerInfo.bundledSampleFolders 是同一份。
func TestSeratoBundledSampleFoldersMatchSwift(t *testing.T) {
	src, err := os.ReadFile("../lyrimuse/Sources/LyrimuseCore/Local/SeratoPlayerInfo.swift")
	if err != nil {
		t.Fatal(err)
	}
	const decl = "public static let bundledSampleFolders: Set<String> = ["
	_, rest, ok := strings.Cut(string(src), decl)
	if !ok {
		t.Fatalf("SeratoPlayerInfo.swift 里找不到 %s", decl)
	}
	list, _, _ := strings.Cut(rest, "]")
	var swift, engine []string
	for _, item := range strings.Split(list, ",") {
		swift = append(swift, strings.Trim(strings.TrimSpace(item), `"`))
	}
	for name := range seratoBundledSampleFolders {
		engine = append(engine, name)
	}
	sort.Strings(swift)
	sort.Strings(engine)
	if strings.Join(swift, "|") != strings.Join(engine, "|") {
		t.Errorf("采样目录两边不一致: Swift %v, 引擎 %v", swift, engine)
	}
}

// 引擎只读打开 Serato 的库:两条查询都走 seratoQuery,它只用 mode=ro,退路是 mode=ro&immutable=1。
func TestSeratoQueryIsReadOnly(t *testing.T) {
	src, err := os.ReadFile("seratoqueue.go")
	if err != nil {
		t.Fatal(err)
	}
	s := string(src)
	for _, want := range []string{`run("mode=ro")`, `run("mode=ro&immutable=1")`} {
		if !strings.Contains(s, want) {
			t.Errorf("seratoQuery 缺 %s", want)
		}
	}
	if strings.Count(s, "/usr/bin/sqlite3") != 1 || strings.Contains(s, "mode=rw") || strings.Contains(s, `run("immutable=1")`) {
		t.Error("只有 seratoQuery 一处起 sqlite3,不开读写连接,immutable 跟 mode=ro 一起带")
	}
}

// 读别家 App 的库,immutable 的退路一律跟 mode=ro 一起带:单带 immutable=1 时 sqlite3 仍以读写方式打开,会给对方的库文件打上 com.apple.provenance。
func TestReadOnlyFallbackCarriesModeRO(t *testing.T) {
	for file, snippets := range map[string][]string{
		"seratoqueue.go":     {`run("mode=ro&immutable=1")`},
		"cogqueue.go":        {`run("mode=ro&immutable=1")`},
		"qqrrcache.go":       {`qqRRCacheQuery(path, "mode=ro&immutable=1", sql)`},
		"neteaseipad.go":     {`neteaseIPadQuery(path, "mode=ro&immutable=1")`},
		"anylistenlyrics.go": {`run("mode=ro&immutable=1")`},
	} {
		src, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		s := string(src)
		for _, want := range snippets {
			if !containsCode(s, want) {
				t.Errorf("%s 缺 %s", file, want)
			}
		}
		for _, bad := range []string{`"immutable=1"`, `immutable=1"`} {
			for _, line := range strings.Split(s, "\n") {
				code := strings.TrimSpace(line)
				if strings.HasPrefix(code, "//") {
					continue
				}
				if strings.Contains(code, bad) && !strings.Contains(code, "mode=ro&immutable=1") {
					t.Errorf("%s 不许单带 immutable=1: %s", file, code)
				}
			}
		}
	}
}
