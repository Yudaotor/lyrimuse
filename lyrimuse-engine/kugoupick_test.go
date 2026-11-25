package main

import (
	"encoding/json"
	"net/http"
	"strings"
	"sync"
	"testing"
)

// kgTestdataSearch:testdata/kugou 里裁过的真实搜索应答,原文和解出来的整页。
func kgTestdataSearch(t *testing.T, name string) (string, []kugouSong) {
	t.Helper()
	raw := readTestdata(t, "testdata/kugou/"+name)
	var sr struct {
		Data struct {
			Info []kugouSong `json:"info"`
		} `json:"data"`
	}
	if err := json.Unmarshal([]byte(raw), &sr); err != nil {
		t.Fatal(err)
	}
	return raw, sr.Data.Info
}

func kgPrimary(songs []kugouSong) []kugouSong {
	return songs[:min(len(songs), kugouSearchPrimaryItems)]
}

// 版本偏好:真实搜索结果里伴奏版、现场版靠专辑分或不到一秒的时长差排在原版前面,剔掉后挑原版。
func TestKugouPickPrefersVersionMatch(t *testing.T) {
	for _, c := range []struct {
		file, artist, title, album string
		dur                        float64
		wantName, wantAlbum        string
	}{
		{"search-vettemotors.json", "YoungBoy Never Broke Again", "Vette Motors", "The Last Slimeto", 173.419, "Vette Motors (Explicit)", "Vette Motors (Explicit)"},
		{"search-woguanni.json", "华晨宇", "我管你", "异类", 266.723, "我管你 (真我版)", "我管你 (真我版)"},
	} {
		_, songs := kgTestdataSearch(t, c.file)
		got := pickKugouSearchCandidate(kgPrimary(songs), c.artist, c.title, c.album, c.dur)
		if got == nil || got.SongName != c.wantName || got.AlbumName != c.wantAlbum {
			t.Errorf("%s:挑中 %+v,期望 %q《%q》", c.title, got, c.wantName, c.wantAlbum)
		}
	}

	// LA BABY:伴奏版和原版都在前 10 条、伴奏版在前(专辑分、时长都一样)时挑原版。
	_, songs := kgTestdataSearch(t, "search-lababy.json")
	var inst, orig *kugouSong
	for i := range songs {
		switch {
		case songs[i].SongName == "LA BABY (instrumental)" && inst == nil:
			inst = &songs[i]
		case songs[i].SongName == "LA BABY (Explicit)" && songs[i].AlbumName == "LA BABY (Explicit)" && orig == nil:
			orig = &songs[i]
		}
	}
	if inst == nil || orig == nil {
		t.Fatal("用例前提:搜索结果里有伴奏版和原版")
	}
	page := append([]kugouSong{*inst, *orig}, kgPrimary(songs)[:8]...)
	if got := pickKugouSearchCandidate(page, "Tainy, Daddy Yankee & Feid", "LA BABY (feat. Sech)", "DATA", 182.857); got == nil || got.Hash != orig.Hash {
		t.Errorf("LA BABY 挑中 %+v,期望原版 %s", got, orig.Hash)
	}

	song := func(hash, name, album string, dur float64, lang string) kugouSong {
		s := kugouSong{Hash: hash, SongName: name, SingerName: "毕书尽", AlbumName: album, Duration: dur}
		s.TransParam.Language = lang
		return s
	}
	for _, c := range []struct {
		name, title, album string
		page               []kugouSong
		want               string
	}{
		{"语种标记不算版本", "Bye Bye Bye", "Bii Story", []kugouSong{
			song("live", "Bye Bye Bye (Live)", "Bii Story", 258, "国语"), song("guoyu", "Bye Bye Bye (国语)", "", 258, "国语")}, "guoyu"},
		{"全是别的版本时照旧挑", "Bye Bye Bye", "Bii Story", []kugouSong{
			song("live", "Bye Bye Bye (Live)", "Bii Story", 258, ""), song("inst", "Bye Bye Bye (伴奏)", "", 258, "纯音乐")}, "live"},
		{"本地是现场版留现场版", "Bye Bye Bye (Live)", "", []kugouSong{
			song("studio", "Bye Bye Bye", "", 258, ""), song("live", "Bye Bye Bye (Live)", "", 258, "")}, "live"},
	} {
		if got := pickKugouSearchCandidate(c.page, "毕书尽", c.title, c.album, 258); got == nil || got.Hash != c.want {
			t.Errorf("%s:挑中 %+v,期望 %s", c.name, got, c.want)
		}
	}
}

// group 里专辑跟本地精确相同的那条:时长对得上、版本对得上、过闸门才排在前面;本地专辑或时长不知道时不看。
func TestKugouPickAlbumExactFromGroup(t *testing.T) {
	_, songs := kgTestdataSearch(t, "search-kgezhiwang.json")
	got := pickKugouSearchCandidate(kgPrimary(songs), "陈奕迅", "K歌之王", "反正是我", 218.066)
	if got == nil || got.AlbumName != "反正是我" || got.SongName != "K歌之王 (普通话版)" {
		t.Fatalf("K歌之王 挑中 %+v,期望《反正是我》那条", got)
	}

	mk := func(hash, name, album string, dur float64, group ...kugouSong) kugouSong {
		return kugouSong{Hash: hash, SongName: name, SingerName: "陈奕迅", AlbumName: album, Duration: dur, Group: group}
	}
	for _, c := range []struct {
		name, album string
		dur         float64
		page        []kugouSong
		want        string
	}{
		{"group 里专辑精确相同", "反正是我", 218, []kugouSong{mk("exact", "K歌之王", "2003演唱会", 218), mk("mandarin", "K歌之王 (普通话版)", "精选", 218, mk("orig", "K歌之王 (普通话版)", "反正是我", 218))}, "orig"},
		{"专辑相同但时长对不上", "反正是我", 218, []kugouSong{mk("exact", "K歌之王", "合辑", 218, mk("orig", "K歌之王", "反正是我", 300))}, "exact"},
		{"专辑相同但是现场版", "反正是我", 218, []kugouSong{mk("exact", "K歌之王", "合辑", 218, mk("live", "K歌之王 (Live)", "反正是我", 218))}, "exact"},
		{"专辑相同但歌名对不上", "反正是我", 218, []kugouSong{mk("exact", "K歌之王", "合辑", 218, mk("other", "富士山下", "反正是我", 218))}, "exact"},
		{"本地专辑不知道", "", 218, []kugouSong{mk("exact", "K歌之王", "合辑", 218, mk("orig", "K歌之王 (普通话版)", "反正是我", 218))}, "exact"},
		{"本地时长不知道", "反正是我", 0, []kugouSong{mk("exact", "K歌之王", "合辑", 218, mk("orig", "K歌之王 (普通话版)", "反正是我", 218))}, "exact"},
	} {
		if got := pickKugouSearchCandidate(c.page, "陈奕迅", "K歌之王", c.album, c.dur); got == nil || got.Hash != c.want {
			t.Errorf("%s:挑中 %+v,期望 %s", c.name, got, c.want)
		}
	}
}

// 兄弟条目:同名(去括号)、歌名过闸、歌手对得上、版本对得上、时长差 0.5 秒以内,挑中那条自己不算;按时长差排,最多 2 条。
func TestKugouLyricSiblings(t *testing.T) {
	chosen := &kugouSong{Hash: "c", Hash320: "c320", SongName: "Una Vez", SingerName: "Bad Bunny、Mora", Duration: 232}
	s := func(hash, name, singer string, dur float64) kugouSong {
		return kugouSong{Hash: hash, SongName: name, SingerName: singer, AlbumName: "YHLQMDLG", Duration: dur}
	}
	pool := []kugouSong{
		s("c", "Una Vez", "Bad Bunny、Mora", 232),
		s("c320", "Una Vez", "Bad Bunny、Mora", 232),
		s("live", "Una Vez (Live)", "Bad Bunny、Mora", 232),
		s("far", "Una Vez (Explicit)", "Bad Bunny、Mora", 233),
		s("other-artist", "Una Vez", "Mora", 232),
		s("other-song", "Dos Veces", "Bad Bunny、Mora", 232),
		s("explicit", "Una Vez (Explicit)", "Bad Bunny、Mora", 232),
		s("explicit2", "Una Vez (Explicit)", "Bad Bunny、Mora", 232.4),
		s("explicit3", "Una Vez (Explicit)", "Bad Bunny、Mora", 232),
	}
	got := kugouLyricSiblings(pool, "Bad Bunny & Mora", "Una Vez", "YHLQMDLG", chosen)
	var hashes []string
	for _, g := range got {
		hashes = append(hashes, g.Hash)
	}
	if strings.Join(hashes, ",") != "explicit,explicit3" {
		t.Errorf("兄弟条目 = %v,期望 [explicit explicit3]", hashes)
	}
	if got := kugouLyricSiblings(pool, "Bad Bunny & Mora", "Una Vez", "YHLQMDLG", &kugouSong{Hash: "x", SongName: "Una Vez", SingerName: "Bad Bunny、Mora"}); got != nil {
		t.Error("挑中那条没有自报时长时不找兄弟条目")
	}
	if got := kugouLyricSiblings(pool[3:4], "Bad Bunny & Mora", "Una Vez", "YHLQMDLG", chosen); got != nil {
		t.Error("时长差 1 秒的不算兄弟条目")
	}
	han := &kugouSong{Hash: "c", SongName: "第一次", SingerName: "光良", Duration: 200}
	if !lyricTitleAccepted("第1次", "第一次") {
		t.Fatal("用例前提:汉字数字换成阿拉伯数字的歌名过闸")
	}
	if got := kugouLyricSiblings([]kugouSong{{Hash: "h", SongName: "第1次", SingerName: "光良", Duration: 200}}, "光良", "第一次", "", han); got != nil {
		t.Error("去括号后不是同一个写法的不算兄弟条目")
	}
}

// kgUnaVezFake:Bad Bunny & Mora《Una Vez》的真实应答。挑中的精确同名那条按 hash 查不到词,「(Explicit)」那条查得到。
func kgUnaVezFake(t *testing.T, krcsDown bool) *[]string {
	t.Helper()
	search, _ := kgTestdataSearch(t, "search-unavez.json")
	exact, explicit := readTestdata(t, "testdata/kugou/krcs-unavez-hash-exact.json"), readTestdata(t, "testdata/kugou/krcs-unavez-hash-explicit.json")
	nohash, krc := readTestdata(t, "testdata/kugou/krcs-unavez-nohash.json"), readTestdata(t, "testdata/kugou/download-unavez-krc.json")
	var mu sync.Mutex
	var calls []string
	withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
		mu.Lock()
		calls = append(calls, strings.TrimPrefix(target, "http://")+" "+r.URL.Query().Get("hash")+r.URL.Query().Get("fmt"))
		mu.Unlock()
		switch {
		case strings.HasSuffix(target, "/api/v3/search/song"):
			return http.StatusOK, search
		case strings.HasSuffix(target, ".kugou.com/search"):
			if krcsDown {
				return http.StatusServiceUnavailable, ""
			}
			switch r.URL.Query().Get("hash") {
			case "1db7766e82dceab497922a0209ec7a8c":
				return http.StatusOK, exact
			case "5b3111931f0b8cf26fc7b010ea78a8cc":
				return http.StatusOK, explicit
			case "":
				return http.StatusOK, nohash
			}
		case strings.HasSuffix(target, ".kugou.com/download") && r.URL.Query().Get("fmt") == "krc":
			return http.StatusOK, krc
		}
		return http.StatusNotFound, ""
	})
	return &calls
}

// 挑中那条没挂词:换兄弟条目按 hash 取词,歌词是兄弟条目的,身份仍是挑中那条的。
func TestResolveKugouLyricTakesSiblingLyrics(t *testing.T) {
	calls := kgUnaVezFake(t, false)
	r := resolveKugouLyric(qqRoundCtx(), "Bad Bunny & Mora", "Una Vez", "YHLQMDLG", 232.496)
	if r.lrc == "" || r.yrc == "" {
		t.Fatalf("应从兄弟条目取到词,得到 %+v;请求 %v", r, *calls)
	}
	if r.title != "Una Vez" || r.album != "" || r.durationSecs != 232 {
		t.Errorf("身份应是挑中那条(精确同名、没专辑),得到 %q《%q》%.0f", r.title, r.album, r.durationSecs)
	}
	krcs := 0
	for _, c := range *calls {
		if strings.Contains(c, ".kugou.com/search") {
			krcs++
		}
	}
	if krcs != 3 {
		t.Errorf("查歌词库应是 3 次(挑中那条、不带 hash、兄弟条目),实际 %d:%v", krcs, *calls)
	}
}

// 兄弟条目按 hash 查歌词库没问成就停,不接着试下一条。
func TestResolveKugouLyricSiblingStopsWhenNotAnswered(t *testing.T) {
	search := `{"status":1,"errcode":0,"data":{"info":[` +
		`{"hash":"c","songname":"Song","singername":"A","album_name":"","duration":200},` +
		`{"hash":"s1","songname":"Song (Explicit)","singername":"A","album_name":"Al","duration":200},` +
		`{"hash":"s2","songname":"Song (Explicit)","singername":"A","album_name":"Al2","duration":200}]}}`
	var mu sync.Mutex
	asked := map[string]int{}
	withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
		switch {
		case strings.HasSuffix(target, "/api/v3/search/song"):
			return http.StatusOK, search
		case strings.HasSuffix(target, ".kugou.com/search"):
			h := r.URL.Query().Get("hash")
			mu.Lock()
			asked[h]++
			mu.Unlock()
			switch h {
			case "s1":
				return http.StatusServiceUnavailable, ""
			case "s2":
				return http.StatusOK, `{"status":200,"errcode":200,"candidates":[{"id":"1","accesskey":"k","song":"Song (Explicit)"}]}`
			}
			return http.StatusOK, `{"status":200,"errcode":200,"candidates":[]}`
		case strings.HasSuffix(target, ".kugou.com/download"):
			return http.StatusOK, `{"status":200,"content":"` + kgTestKRCContent(t, kgTestKRC) + `"}`
		}
		return http.StatusNotFound, ""
	})
	r := resolveKugouLyric(qqRoundCtx(), "A", "Song", "", 200)
	if r.lrc != "" || asked["s2"] != 0 || asked["s1"] == 0 {
		t.Fatalf("第一条兄弟条目没问成就该停:lrc=%d 字节,问过 %v", len(r.lrc), asked)
	}
}

// 查歌词库没问成时不试兄弟条目。
func TestResolveKugouLyricNoSiblingWhenNotAnswered(t *testing.T) {
	calls := kgUnaVezFake(t, true)
	r := resolveKugouLyric(qqRoundCtx(), "Bad Bunny & Mora", "Una Vez", "YHLQMDLG", 232.496)
	if r.lrc != "" {
		t.Fatalf("没问成时不该有词:%+v", r)
	}
	for _, c := range *calls {
		if strings.Contains(c, "5b3111931f0b8cf26fc7b010ea78a8cc") {
			t.Fatalf("没问成时不该去问兄弟条目:%v", *calls)
		}
	}
}

// 专辑名中间写「Concert Live」「Live 2003」的是现场录音;单个 live / concert 词元不算。
func TestAlbumNamesLatinLiveRecording(t *testing.T) {
	for _, c := range []struct {
		album string
		want  bool
	}{
		{"Eason Third Encounter Concert Live 2003", true},
		{"Concert Live", true},
		{"Moov Live 2003", true},
		{"Live and Let Die", false},
		{"In Concert", false},
		{"Live 103", false},
		{"Live 20th Anniversary", false},
		{"Alive 2007", false},
		{"反正是我", false},
	} {
		if got := albumNamesLatinLiveRecording(c.album); got != c.want {
			t.Errorf("albumNamesLatinLiveRecording(%q) = %v,期望 %v", c.album, got, c.want)
		}
	}
	if !versionTagsMismatch("K歌之王", "反正是我", "K歌之王", "Eason Third Encounter Concert Live 2003") {
		t.Error("本地录音室版对专辑名写明现场录音的候选,应判版本不符")
	}
	if versionTagsMismatch("K歌之王 (Live)", "", "K歌之王", "Eason Third Encounter Concert Live 2003") {
		t.Error("两边都是现场录音时不算版本不符")
	}
}
