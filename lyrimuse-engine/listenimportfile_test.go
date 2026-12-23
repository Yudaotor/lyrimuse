package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// ghanJSONTrack 按 lastfm.ghan.nl 的 JSON 导出(user.getRecentTracks 原样)写一条。uts 为 0 时是正在播放那一行(没有 date)。
func ghanJSONTrack(uts int64, artist, title, album string) map[string]any {
	t := map[string]any{"artist": map[string]any{"mbid": "", "#text": artist}, "album": map[string]any{"mbid": "", "#text": album},
		"name": title, "mbid": "", "url": "https://www.last.fm/music/x", "streamable": "0",
		"image": []any{map[string]any{"size": "small", "#text": "https://lastfm.freetls.fastly.net/i/u/34s/x.png"}}}
	if uts == 0 {
		t["@attr"] = map[string]any{"nowplaying": "true"}
	} else {
		t["date"] = map[string]any{"uts": fmt.Sprint(uts), "#text": "11 Dec 2026, 03:21"}
	}
	return t
}

// ghanJSON 按 ghan 的写法把收听分页:顶层数组,每项一页 {"track":[…],"@attr":{…}}。
func ghanJSON(t *testing.T, perPage int, tracks ...map[string]any) []byte {
	t.Helper()
	var pages []any
	for start := 0; start < len(tracks); start += perPage {
		pages = append(pages, map[string]any{"track": tracks[start:min(start+perPage, len(tracks))],
			"@attr": map[string]any{"user": "me", "page": fmt.Sprint(len(pages) + 1), "perPage": fmt.Sprint(perPage)}})
	}
	b, err := json.Marshal(pages)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func writeImportFile(t *testing.T, name string, body []byte) string {
	t.Helper()
	p := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(p, body, 0o644); err != nil {
		t.Fatal(err)
	}
	return p
}

func importTimes(ls []syncListen) []int64 {
	out := []int64{}
	for _, l := range ls {
		out = append(out, l.UTS)
	}
	return out
}

// ghan 的 JSON:正在播放那一行、没有时刻的、缺歌手 / 曲名的不算;同一秒的只留第一条;MBID 和专辑带上。
func TestParseLastfmExportGhanJSON(t *testing.T) {
	a := ghanJSONTrack(1_700_000_300, "王菲", "红豆", "唱游")
	a["mbid"] = "trk-1"
	a["artist"].(map[string]any)["mbid"] = "art-1"
	a["album"].(map[string]any)["mbid"] = "rel-1"
	noDate := ghanJSONTrack(1_700_000_100, "A", "B", "")
	delete(noDate, "date")
	badUTS := ghanJSONTrack(1_700_000_050, "A", "B", "")
	badUTS["date"] = map[string]any{"uts": "soon", "#text": "x"}
	// 正在播放的那一行带着 date 也不算收听。
	playing := ghanJSONTrack(1_700_000_400, "正在放", "这首", "")
	playing["@attr"] = map[string]any{"nowplaying": "true"}
	body := ghanJSON(t, 2,
		playing,
		a,
		ghanJSONTrack(1_700_000_300, "王菲", "红豆", "唱游"),
		ghanJSONTrack(1_700_000_200, "", "无名", ""),
		ghanJSONTrack(1_700_000_150, "陈奕迅", "  ", ""),
		noDate, badUTS,
		ghanJSONTrack(1_700_000_000, "陈奕迅", "十年", ""))
	ls, st, ferr := parseLastfmExportFile(writeImportFile(t, "recenttracks-me-1765400000.json", body))
	if ferr != "" || st.Format != "json" || st.Rows != 8 || st.Listens != 2 || st.NowPlaying != 2 || st.Invalid != 3 || st.Duplicates != 1 {
		t.Fatalf("stats %+v err=%q", st, ferr)
	}
	if got := importTimes(ls); fmt.Sprint(got) != "[1700000300 1700000000]" {
		t.Fatalf("listens %v", got)
	}
	if l := ls[0]; l.Artist != "王菲" || l.Title != "红豆" || l.Album != "唱游" || l.TrackMBID != "trk-1" || l.ArtistMBID != "art-1" || l.ReleaseMBID != "rel-1" {
		t.Fatalf("first listen %+v", l)
	}
}

// 时刻只看 uts:utc_time 只到分钟、写的是 UTC,跟 uts 对不上时照 uts;跟进程时区无关。
func TestParseLastfmExportGhanCSV(t *testing.T) {
	t.Setenv("TZ", "Asia/Shanghai")
	csv := "\ufeff" + `"uts","utc_time","artist","artist_mbid","album","album_mbid","track","track_mbid"` + "\r\n" +
		`"","","正在放","","","","这首",""` + "\r\n" +
		`"1700000300","14 Nov 2023, 22:25","Simon & Garfunkel","art-9","Bookends","rel-9","Mrs. Robinson, ""live""","trk-9"` + "\r\n" +
		`"1700000300","14 Nov 2023, 22:25","Simon & Garfunkel","","","","dup",""` + "\r\n" +
		`"","14 Nov 2023, 22:20","没有时刻","","","","x",""` + "\r\n" +
		`"1700000100","01 Jan 1999, 00:00","","","","","没有歌手",""` + "\r\n" +
		`"1700000000","14 Nov 2023, 22:13","陈奕迅","","","","十年",""` + "\r\n"
	ls, st, ferr := parseLastfmExportFile(writeImportFile(t, "recenttracks-me-1765400000.csv", []byte(csv)))
	if ferr != "" || st.Format != "csv" || st.Rows != 6 || st.Listens != 2 || st.NowPlaying != 1 || st.Invalid != 2 || st.Duplicates != 1 {
		t.Fatalf("stats %+v err=%q", st, ferr)
	}
	if got := importTimes(ls); fmt.Sprint(got) != "[1700000300 1700000000]" {
		t.Fatalf("listens %v", got)
	}
	if l := ls[0]; l.Artist != "Simon & Garfunkel" || l.Title != `Mrs. Robinson, "live"` || l.Album != "Bookends" || l.TrackMBID != "trk-9" ||
		l.ArtistMBID != "art-9" || l.ReleaseMBID != "rel-9" {
		t.Fatalf("first listen %+v", l)
	}
	// 列序不同、表头大小写不同、没有 mbid 列的也认。
	ls, st, ferr = parseLastfmExport(strings.NewReader("Track,Artist,UTS\nHello,Adele,1700000000\n"))
	if ferr != "" || st.Listens != 1 || ls[0].Title != "Hello" || ls[0].Artist != "Adele" {
		t.Fatalf("reordered columns: %+v %v %q", st, ls, ferr)
	}
}

// 别的 JSON 写法:整份回包 {"recenttracks":…}(只有一条时 track 是对象)、直接是条目数组、歌手写成字符串、uts 是数字。
func TestParseLastfmExportOtherJSONShapes(t *testing.T) {
	cases := map[string]string{
		"response": `{"recenttracks":{"track":{"artist":{"#text":"Adele"},"album":{"#text":""},"name":"Hello","date":{"uts":"1700000000"}},"@attr":{}}}`,
		"entries":  `[{"artist":"Adele","album":"25","name":"Hello","date":{"uts":1700000000}}]`,
	}
	for name, body := range cases {
		ls, st, ferr := parseLastfmExport(strings.NewReader(body))
		if ferr != "" || st.Listens != 1 || ls[0].UTS != 1_700_000_000 || ls[0].Artist != "Adele" || ls[0].Title != "Hello" {
			t.Fatalf("%s: %+v %v %q", name, st, ls, ferr)
		}
	}
}

// 喜欢的歌曲导出(时刻是点喜欢的那一刻)不收;读不成、认不出、没有能交的收听各报各的原因。
func TestParseLastfmExportRejects(t *testing.T) {
	loved := `[{"track":[{"artist":{"name":"Adele","mbid":"","url":"u"},"name":"Hello","date":{"uts":"1700000000"}}]}]`
	if _, _, ferr := parseLastfmExport(strings.NewReader(loved)); ferr != listenImportErrLovedTracks {
		t.Fatalf("loved pages: %q", ferr)
	}
	if _, _, ferr := parseLastfmExport(strings.NewReader(`{"lovedtracks":{"track":[]}}`)); ferr != listenImportErrLovedTracks {
		t.Fatalf("loved response: %q", ferr)
	}
	lovedCSV := writeImportFile(t, "lovedtracks-me-1765400000.csv", []byte("uts,artist,track\n1700000000,Adele,Hello\n"))
	if _, _, ferr := parseLastfmExportFile(lovedCSV); ferr != listenImportErrLovedTracks {
		t.Fatalf("loved csv: %q", ferr)
	}
	for body, want := range map[string]string{
		"":                       listenImportErrEmpty,
		" \n\t":                  listenImportErrEmpty,
		"\ufeff":                 listenImportErrEmpty,
		"uts,artist,track\n":     listenImportErrEmpty,
		"uts,artist,track\n,,\n": listenImportErrEmpty,
		"[":                      listenImportErrUnrecognized,
		`[{"foo":1}]`:            listenImportErrUnrecognized,
		`{"foo":1}`:              listenImportErrUnrecognized,
		"artist,album,track,date\nA,B,C,01 Jan 2020\n": listenImportErrUnrecognized,
		"Adele,25,Hello,1700000000\n":                  listenImportErrUnrecognized,
	} {
		if _, _, ferr := parseLastfmExport(strings.NewReader(body)); ferr != want {
			t.Fatalf("%q: got %q want %q", body, ferr, want)
		}
	}
	if _, _, ferr := parseLastfmExportFile(filepath.Join(t.TempDir(), "missing.json")); ferr != listenImportErrUnreadable {
		t.Fatalf("missing file: %q", ferr)
	}
	saved := listenImportMaxBytes
	t.Cleanup(func() { listenImportMaxBytes = saved })
	listenImportMaxBytes = 10
	if _, _, ferr := parseLastfmExportFile(writeImportFile(t, "big.csv", []byte("uts,artist,track\n1700000000,Adele,Hello\n"))); ferr != listenImportErrTooLarge {
		t.Fatalf("too large: %q", ferr)
	}
}

// lastfmstats.com 的 CSV:BOM、分号分隔、表头 Date#<用户名>、毫秒时刻;含分号和引号的字段加引号;AlbumId 是专辑 MBID。
// 不像毫秒的时刻(秒、空)算无效,同一秒只留第一条。
func TestParseLastfmExportLastfmstatsCSV(t *testing.T) {
	csv := "\ufeffArtist;Album;AlbumId;Track;Date#RJ\r\n" +
		"Desert Sessions;;;Girl Boy Tom;1108315205000\r\n" +
		"Spin Doctors;Homebelly Groove;91cd9a53-e7be-4ae7-9ab1-8a23e0f12a33;Yo Baby;1108315230000\r\n" +
		"Eels;;;\"Last Stop; This Town\";1108315235000\r\n" +
		"\"Lee \"\"Scratch\"\" Perry\";;;Shocks Almighty Vocal/Dub Mix;1108315675000\r\n" +
		"Eels;;;dup;1108315235400\r\n" +
		"Seconds;;;Not millis;1108315236\r\n" +
		"Empty;;;No date;\r\n" +
		"Scorpions;;;Still Loving You;1108321492000"
	ls, st, ferr := parseLastfmExportFile(writeImportFile(t, "lastfmstats-RJ.csv", []byte(csv)))
	if ferr != "" || st.Format != "csv" || st.Rows != 8 || st.Listens != 5 || st.Invalid != 2 || st.Duplicates != 1 || st.NowPlaying != 0 {
		t.Fatalf("stats %+v err=%q", st, ferr)
	}
	if got := importTimes(ls); fmt.Sprint(got) != "[1108315205 1108315230 1108315235 1108315675 1108321492]" {
		t.Fatalf("listens %v", got)
	}
	if l := ls[1]; l.Artist != "Spin Doctors" || l.Title != "Yo Baby" || l.Album != "Homebelly Groove" ||
		l.ReleaseMBID != "91cd9a53-e7be-4ae7-9ab1-8a23e0f12a33" || l.TrackMBID != "" || l.ArtistMBID != "" {
		t.Fatalf("album listen %+v", l)
	}
	if ls[2].Title != "Last Stop; This Town" || ls[3].Artist != `Lee "Scratch" Perry` {
		t.Fatalf("quoted fields %+v %+v", ls[2], ls[3])
	}
	// 专辑全空也照收听读:lastfmstats 没有喜欢的歌曲导出。
	ls, st, ferr = parseLastfmExport(strings.NewReader("Artist;Album;AlbumId;Track;Date#someone\nFree;;;Muddy Water;1108315207000\n"))
	if ferr != "" || st.Listens != 1 || ls[0].UTS != 1_108_315_207 || ls[0].Title != "Muddy Water" {
		t.Fatalf("no albums: %+v %v %q", st, ls, ferr)
	}
}

// lastfmstats.com 的 JSON:{"username":…,"scrobbles":[…]},date 是毫秒(数字),albumId 是专辑 MBID。
func TestParseLastfmExportLastfmstatsJSON(t *testing.T) {
	body := `{"username":"RJ","scrobbles":[` +
		`{"track":"Girl Boy Tom","artist":"Desert Sessions","album":"","albumId":"","date":1108315205000},` +
		`{"track":"Yo Baby","artist":"Spin Doctors","album":"Homebelly Groove","albumId":"91cd9a53-e7be-4ae7-9ab1-8a23e0f12a33","date":1108315230000},` +
		`{"track":"Same second","artist":"Spin Doctors","album":"","albumId":"","date":1108315230999},` +
		`{"track":"Seconds","artist":"X","album":"","albumId":"","date":1108315236},` +
		`{"track":"","artist":"X","album":"","albumId":"","date":1108315237000},` +
		`{"track":"String date","artist":"Free","album":"","albumId":"","date":"1108315207000"}]}`
	ls, st, ferr := parseLastfmExportFile(writeImportFile(t, "lastfmstats-RJ.json", []byte(body)))
	if ferr != "" || st.Format != "json" || st.Rows != 6 || st.Listens != 3 || st.Invalid != 2 || st.Duplicates != 1 {
		t.Fatalf("stats %+v err=%q", st, ferr)
	}
	if got := importTimes(ls); fmt.Sprint(got) != "[1108315205 1108315230 1108315207]" {
		t.Fatalf("listens %v", got)
	}
	if l := ls[1]; l.Artist != "Spin Doctors" || l.Title != "Yo Baby" || l.Album != "Homebelly Groove" ||
		l.ReleaseMBID != "91cd9a53-e7be-4ae7-9ab1-8a23e0f12a33" {
		t.Fatalf("album listen %+v", l)
	}
}

// mainstream.ghan.nl 的 JSON:顶层数组里每一页是收听数组([[track,…],[track,…]]);正在播放那一行不算。
// 它的喜欢的歌曲 JSON(歌手用 name 键、没有 album)照样认成喜欢列表。
func TestParseLastfmExportMainstreamJSON(t *testing.T) {
	playing := ghanJSONTrack(0, "Lyrimuse测试歌手", "正在播放", "")
	p1, err := json.Marshal([]any{playing, ghanJSONTrack(1_795_216_224, "周杰伦", "晴天 (Remastered)", "R"),
		ghanJSONTrack(1_795_005_624, "陳奕迅", "浮誇", "R")})
	if err != nil {
		t.Fatal(err)
	}
	p2, err := json.Marshal([]any{ghanJSONTrack(1_794_873_024, "周杰伦", "晴天", "")})
	if err != nil {
		t.Fatal(err)
	}
	body := "[" + string(p1) + "," + string(p2) + "]"
	ls, st, ferr := parseLastfmExportFile(writeImportFile(t, "scrobbles-me-1795216224.json", []byte(body)))
	if ferr != "" || st.Format != "json" || st.Rows != 4 || st.Listens != 3 || st.NowPlaying != 1 {
		t.Fatalf("stats %+v err=%q", st, ferr)
	}
	if got := importTimes(ls); fmt.Sprint(got) != "[1795216224 1795005624 1794873024]" || ls[1].Artist != "陳奕迅" || ls[0].Album != "R" {
		t.Fatalf("listens %v %+v", got, ls)
	}
	loved := `[[{"artist":{"name":"Adele","mbid":"","url":"u"},"name":"Hello","date":{"uts":"1700000000"}}]]`
	if _, _, ferr := parseLastfmExport(strings.NewReader(loved)); ferr != listenImportErrLovedTracks {
		t.Fatalf("loved nested: %q", ferr)
	}
	for _, bad := range []string{`[[{"foo":1}]]`, `[[1]]`, `[[{"name":"x"}],{"foo":1}]`, `[[{"track":[]}]]`} {
		if _, _, ferr := parseLastfmExport(strings.NewReader(bad)); ferr != listenImportErrUnrecognized {
			t.Fatalf("%s: %q", bad, ferr)
		}
	}
}

// 两家的喜欢的歌曲 CSV 表头跟收听记录一样、专辑两列恒空:改了名也认成喜欢列表;文件名还是 recenttracks- / scrobbles- 的、
// 有一行带专辑的、没有专辑列的照收听读。
func TestParseLastfmExportLovedCSVByContent(t *testing.T) {
	header := "uts,utc_time,artist,artist_mbid,album,album_mbid,track,track_mbid\r\n"
	noAlbums := header + `"1700000300","14 Nov 2023, 22:25","Adele","","","","Hello",""` + "\r\n" +
		`"1700000000","14 Nov 2023, 22:20","陈奕迅","art-1","","","十年","trk-1"` + "\r\n"
	for name, want := range map[string]string{
		"my-loves.csv":                   listenImportErrLovedTracks,
		"lastfm.csv":                     listenImportErrLovedTracks,
		"recenttracks-me-1765400000.csv": "",
		"Recenttracks-me (1).csv":        "",
		"scrobbles-me-1795216224.csv":    "",
	} {
		_, st, ferr := parseLastfmExportFile(writeImportFile(t, name, []byte(noAlbums)))
		if ferr != want || (want == "" && st.Listens != 2) {
			t.Fatalf("%s: got %q %+v want %q", name, ferr, st, want)
		}
	}
	if _, _, ferr := parseLastfmExport(strings.NewReader(noAlbums)); ferr != listenImportErrLovedTracks {
		t.Fatalf("unnamed: %q", ferr)
	}
	oneAlbum := noAlbums + `"1699999000","14 Nov 2023, 22:00","王菲","","","rel-1","红豆",""` + "\r\n"
	if _, st, ferr := parseLastfmExportFile(writeImportFile(t, "my-export.csv", []byte(oneAlbum))); ferr != "" || st.Listens != 3 {
		t.Fatalf("one album mbid: %q %+v", ferr, st)
	}
	if _, st, ferr := parseLastfmExport(strings.NewReader("uts,artist,track\n1700000000,Adele,Hello\n")); ferr != "" || st.Listens != 1 {
		t.Fatalf("no album column: %q %+v", ferr, st)
	}
}

// 别家带 date 列的 CSV:日期文字、秒都不当毫秒读,整份认不出;没有时刻列的认不出。
func TestParseLastfmExportForeignDateCSV(t *testing.T) {
	for _, body := range []string{
		"Artist;Album;AlbumId;Track;Date#RJ\nA;B;;C;14 Dec 2026, 10:23\n",
		"Artist;Album;AlbumId;Track;Date#RJ\nA;B;;C;1700000000\n",
		"artist,album,track,date\nA,B,C,1700000000\n",
		"Artist;Album;Track\nA;B;C\n",
		"Artist;Album;Track\n",
	} {
		if _, _, ferr := parseLastfmExport(strings.NewReader(body)); ferr != listenImportErrUnrecognized {
			t.Fatalf("%q: %q", body, ferr)
		}
	}
	if _, st, ferr := parseLastfmExport(strings.NewReader("Artist;Album;AlbumId;Track;Date#RJ\r\n")); ferr != listenImportErrEmpty || st.Rows != 0 {
		t.Fatalf("header only: %q %+v", ferr, st)
	}
}

func (e *syncEnv) runFile(ctx context.Context, path string, dry, list bool) listenSyncOutcome {
	return runListenSync(ctx, e.t, listenSyncOptions{Dir: listenSyncLFMToLB, DryRun: dry, List: list, File: path, Now: syncNow})
}

// 端到端:同一秒已有的(名字写法不同也算)、±10 秒内同族的、本机自己交过的都不交;交的是文件里的原样写法(不按匹配模式改写),带 Last.fm 的 MBID;
// 再导一次是 0;之后「从 Last.fm 同步」不再交、反方向不搬回 Last.fm;不记 runs[lfm2lb]。
func TestListenImportFileEndToEnd(t *testing.T) {
	e := setUpListenSync(t)
	e.t.lfmUser = ""
	// 「只写第一位歌手」开着:文件导入照样交原样的合唱署名。
	withLBCustom(t, false, false, true)
	t0, t1, t2, t3, t4, t5, t6 := syncAt(200), syncAt(300), syncAt(400), syncAt(500), syncAt(600), syncAt(700), syncAt(800)
	a := ghanJSONTrack(t1, "王菲 & 陈奕迅", "因为爱情", "")
	a["mbid"] = "trk-1"
	body := ghanJSON(t, 200, ghanJSONTrack(0, "正在放", "这首", ""), a,
		ghanJSONTrack(t2, "陈奕迅", "十年", "黑白灰"), ghanJSONTrack(t3, "周杰伦", "晴天", ""),
		ghanJSONTrack(t4, "Mac", "Mine", ""), ghanJSONTrack(t5, "Adele", "Hello", "25"),
		ghanJSONTrack(t0, "Adele", "Rolling in the Deep", ""), ghanJSONTrack(t6, "Adele", "Skyfall", ""))
	path := writeImportFile(t, "recenttracks-me-1.json", body)
	e.lb.add(t2, "陳奕迅", "十年", "lyrimuse", "mac")
	e.lb.add(t3+4, "周杰倫", "晴天", "Pano Scrobbler", "")
	// 文件时间范围两头外侧几秒的近邻:读 ListenBrainz 要在两头多读一段才看得到。
	e.lb.add(t0+5, "Adele", "Rolling in the Deep", "Pano Scrobbler", "")
	e.lb.add(t6-5, "Adele", "Skyfall", "Pano Scrobbler", "")
	if err := os.WriteFile(lfmMirroredPath, []byte(fmt.Sprintf("[%d]", t4)), 0o644); err != nil {
		t.Fatal(err)
	}
	dry := e.runFile(context.Background(), path, true, true)
	if dry.Blocked != "" || dry.FileError != "" || dry.File == nil || dry.File.Listens != 7 || dry.File.NowPlaying != 1 ||
		dry.Eligible != 2 || dry.Matched != 4 || dry.Excluded != 1 || dry.From != t6 || dry.To != t0 || dry.Oldest != t5 || dry.Newest != t1 ||
		fmt.Sprint(importTimes(dry.Items)) != fmt.Sprint([]int64{t5, t1}) || len(e.lb.imports) != 0 {
		t.Fatalf("dry run: %+v file=%+v imports=%d", dry, dry.File, len(e.lb.imports))
	}
	out := e.runFile(context.Background(), path, false, false)
	if out.Accepted != 2 || out.Remaining != 0 || out.AbortedReason != "" || len(e.lb.imports) != 1 || len(e.lb.imports[0]) != 2 {
		t.Fatalf("run: %+v imports=%v", out, e.lb.imports)
	}
	md := e.lb.imports[0][1]["track_metadata"].(map[string]any)
	info := md["additional_info"].(map[string]any)
	if md["artist_name"] != "王菲 & 陈奕迅" || md["track_name"] != "因为爱情" || info["lastfm_track_mbid"] != "trk-1" ||
		info["lyrimuse_sync_from"] != "lastfm" || info["submission_client"] != clientName {
		t.Fatalf("payload: %v", md)
	}
	if _, has := info["lastfm_artist_mbid"]; has {
		t.Fatalf("empty mbids should be left out: %v", info)
	}
	if again := e.runFile(context.Background(), path, true, false); again.Eligible != 0 || again.Excluded != 3 || again.Matched != 4 {
		t.Fatalf("second import should find nothing: %+v", again)
	}
	if lastAuto, lastManual := listenSyncLastRuns(listenSyncLFMToLB); lastAuto != 0 || lastManual != 0 {
		t.Fatalf("file import must not note a sync run: %d %d", lastAuto, lastManual)
	}
	e.t.lfmUser = "me"
	e.lfm.tracks = []lastfmTrack{{UTS: t1, Artist: "王菲 & 陈奕迅", Title: "因为爱情"}, {UTS: t2, Artist: "陈奕迅", Title: "十年"},
		{UTS: t3, Artist: "周杰伦", Title: "晴天"}, {UTS: t5, Artist: "Adele", Title: "Hello"},
		{UTS: t0, Artist: "Adele", Title: "Rolling in the Deep"}, {UTS: t6, Artist: "Adele", Title: "Skyfall"}}
	if sync := e.run(listenSyncLFMToLB, false); sync.Eligible != 0 || len(e.lb.imports) != 1 {
		t.Fatalf("sync after import should send nothing: %+v", sync)
	}
	if back := e.run(listenSyncLBToLFM, false, "pano scrobbler"); back.Eligible != 0 || e.lfm.posts != 0 {
		t.Fatalf("imported listens must not flow back to Last.fm: %+v posts=%d", back, e.lfm.posts)
	}
	if _, err := os.Stat(listenSyncProgressPath); !os.IsNotExist(err) {
		t.Fatal("progress file should be removed after the import")
	}
}

// 分批:每批 1000 条;第二批失败时停手,交了的记进台账;ListenBrainz 那边没存下(dropImports)时重跑只交剩下的;读 ListenBrainz
// 时进度写 phase=read,交的时候写总数。
func TestListenImportFileBatchesAndResumes(t *testing.T) {
	e := setUpListenSync(t)
	var tracks []map[string]any
	for i := 0; i < 2500; i++ {
		tracks = append(tracks, ghanJSONTrack(syncAt(120+i), "Artist", fmt.Sprint("Song ", i), ""))
	}
	path := writeImportFile(t, "recenttracks-me-2.json", ghanJSON(t, 1000, tracks...))
	for i := 0; i < 1500; i++ {
		e.lb.add(syncAt(120+i)-30, "Other", fmt.Sprint("Other ", i), "Pano Scrobbler", "")
	}
	var seen []listenSyncProgress
	peek := func() {
		var p listenSyncProgress
		if b, err := os.ReadFile(listenSyncProgressPath); err == nil && json.Unmarshal(b, &p) == nil {
			seen = append(seen, p)
		}
	}
	e.lb.onListens = peek
	e.lb.onImport = func(int) { peek() }
	e.lb.failImport, e.lb.dropImports = 2, true
	out := e.runFile(context.Background(), path, false, false)
	if out.Eligible != 2500 || out.Accepted != 1000 || out.Remaining != 1500 || out.AbortedReason != "listenbrainz unavailable" ||
		len(e.lb.imports) != 1 || len(e.lb.imports[0]) != 1000 {
		t.Fatalf("first run: %+v imports=%d", out, len(e.lb.imports))
	}
	if len(seen) != 3 || seen[0].Phase != "read" || seen[0].Done != 1000 || seen[1].Phase != "" || seen[1].Total != 2500 || seen[1].Done != 0 ||
		seen[2].Done != 1000 {
		t.Fatalf("progress: %+v", seen)
	}
	again := e.runFile(context.Background(), path, false, false)
	if again.Eligible != 1500 || again.Excluded != 1000 || again.Accepted != 1500 || again.AbortedReason != "" || len(e.lb.imports) != 3 ||
		len(e.lb.imports[1]) != 1000 || len(e.lb.imports[2]) != 500 {
		t.Fatalf("resume: %+v imports=%d", again, len(e.lb.imports))
	}
	if third := e.runFile(context.Background(), path, true, false); third.Eligible != 0 || third.Excluded != 2500 {
		t.Fatalf("third run: %+v", third)
	}
}

// 用户点了停止:报 cancelled,不报被掐断那个请求的错;交了的那批照样在台账里。
func TestListenImportFileCancel(t *testing.T) {
	e := setUpListenSync(t)
	var tracks []map[string]any
	for i := 0; i < 1500; i++ {
		tracks = append(tracks, ghanJSONTrack(syncAt(120+i), "Artist", fmt.Sprint("Song ", i), ""))
	}
	path := writeImportFile(t, "recenttracks-me-3.json", ghanJSON(t, 1000, tracks...))
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	e.lb.onImport = func(n int) {
		if n == 2 {
			cancel()
		}
	}
	e.lb.hangImport = 2
	out := e.runFile(ctx, path, false, false)
	if out.AbortedReason != "cancelled" || out.Accepted != 1000 || out.Remaining != 500 || len(listenSyncLedgerTimes(syncNow)) != 1000 {
		t.Fatalf("cancel: %+v", out)
	}
}

// 不能导的时候:ListenBrainz 没连、网站开着 Last.fm 导入、ListenBrainz 上那段太长读不完(不按读到的一截判重)、文件读不成。
func TestListenImportFileStops(t *testing.T) {
	e := setUpListenSync(t)
	path := writeImportFile(t, "recenttracks-me-4.csv", []byte(fmt.Sprintf("uts,artist,track\n%d,Adele,Hello\n%d,Adele,Skyfall\n", syncAt(120), syncAt(5000))))
	noToken := e.t
	noToken.lbToken = ""
	if out := runListenSync(context.Background(), noToken, listenSyncOptions{Dir: listenSyncLFMToLB, File: path, Now: syncNow}); out.Blocked != listenSyncBlockedNotConnected {
		t.Fatalf("not connected: %+v", out)
	}
	e.lb.services = []string{"lastfm"}
	if out := e.runFile(context.Background(), path, true, false); out.Blocked != listenSyncBlockedLBImport {
		t.Fatalf("lb imports from last.fm: %+v", out)
	}
	e.lb.services = nil
	for i := 0; i < 1200; i++ {
		e.lb.add(syncAt(130+i), "Other", fmt.Sprint(i), "Pano Scrobbler", "")
	}
	saved := listenImportLBMaxPages
	t.Cleanup(func() { listenImportLBMaxPages = saved })
	listenImportLBMaxPages = 1
	if out := e.runFile(context.Background(), path, false, false); out.AbortedReason != "listenbrainz history too long" || len(e.lb.imports) != 0 {
		t.Fatalf("too long: %+v imports=%d", out, len(e.lb.imports))
	}
	listenImportLBMaxPages = 2
	if out := e.runFile(context.Background(), path, true, false); out.AbortedReason != "" || out.Eligible != 2 {
		t.Fatalf("two pages are enough: %+v", out)
	}
	bad := writeImportFile(t, "notes.txt", []byte("hello"))
	if out := e.runFile(context.Background(), bad, true, false); out.FileError != listenImportErrUnrecognized || out.File != nil {
		t.Fatalf("bad file: %+v", out)
	}
}

// 没有日期的老收听(Last.fm 上写成 1970-01-01 前后)、早于 ListenBrainz 收的最早时刻的都不导,计进无效并单独数出来;
// 缺歌手或曲名的只算无效。两家四种格式同一道下限。
func TestParseLastfmExportUndated(t *testing.T) {
	js := ghanJSON(t, 200, ghanJSONTrack(1_700_000_000, "Adele", "Hello", "25"), ghanJSONTrack(1, "A", "一", ""),
		ghanJSONTrack(30_540, "A", "二", ""), ghanJSONTrack(lbMinListenedAt-1, "A", "三", ""),
		ghanJSONTrack(lbMinListenedAt, "A", "四", ""), ghanJSONTrack(60, "", "没有歌手", ""))
	csv := "uts,artist,album,track\n1700000000,Adele,25,Hello\n1,A,,一\n30540,A,,二\n1033430399,A,,三\n1033430400,A,,四\n60,,,没有歌手\n"
	stats := `{"username":"me","scrobbles":[{"track":"Hello","artist":"Adele","date":1700000000000},{"track":"一","artist":"A","date":1000},` +
		`{"track":"二","artist":"A","date":30540000},{"track":"三","artist":"A","date":1033430399000},{"track":"四","artist":"A","date":1033430400000},` +
		`{"track":"没有歌手","artist":"","date":60000}]}`
	statsCSV := "Artist;Album;AlbumId;Track;Date#me\nAdele;25;;Hello;1700000000000\nA;;;一;1000\nA;;;二;30540000\nA;;;三;1033430399000\n" +
		"A;;;四;1033430400000\n;;;没有歌手;60000\n"
	for name, body := range map[string]string{"ghan json": string(js), "ghan csv": csv, "lastfmstats json": stats, "lastfmstats csv": statsCSV} {
		ls, st, ferr := parseLastfmExport(strings.NewReader(body))
		if ferr != "" || st.Rows != 6 || st.Listens != 2 || st.Invalid != 4 || st.Undated != 3 || fmt.Sprint(importTimes(ls)) != "[1700000000 1033430400]" {
			t.Errorf("%s: %q %+v %v", name, ferr, st, importTimes(ls))
		}
	}
	if _, st, ferr := parseLastfmExport(strings.NewReader("uts,artist,track\n1,A,一\n2,A,二\n")); ferr != listenImportErrEmpty || st.Undated != 2 {
		t.Errorf("all undated: %q %+v", ferr, st)
	}
}

// 含 1,000 条没有日期的老收听的文件:一个请求就交完能交的,不把它们送去让 ListenBrainz 整批拒收、再一路对半拆到单条。
func TestListenImportFileSkipsUndatedListens(t *testing.T) {
	e := setUpListenSync(t)
	tracks := []map[string]any{}
	for i := range 1000 {
		tracks = append(tracks, ghanJSONTrack(int64(i+1), "老歌手", fmt.Sprintf("老歌 %d", i), ""))
	}
	for i := range 20 {
		tracks = append(tracks, ghanJSONTrack(syncAt(300+i), "Adele", fmt.Sprintf("Song %d", i), ""))
	}
	path := writeImportFile(t, "recenttracks-me-1.json", ghanJSON(t, 200, tracks...))
	out := e.runFile(context.Background(), path, false, false)
	t.Logf("requests=%d accepted=%d rejected=%d", e.lb.importCalls, out.Accepted, out.Rejected)
	if out.Accepted != 20 || out.Rejected != 0 || out.AbortedReason != "" || e.lb.importCalls != 1 || out.File == nil || out.File.Undated != 1000 {
		t.Fatalf("requests=%d run: %+v file=%+v", e.lb.importCalls, out, out.File)
	}
	if out.From < lbMinListenedAt {
		t.Fatalf("window should start at the first dated listen, got %d", out.From)
	}
}
