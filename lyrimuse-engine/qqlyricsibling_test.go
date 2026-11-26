package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
	"testing"
)

const qqTestNoLyric = `{"retcode":-1901,"code":-1901,"subcode":-1901}`

func TestQQLyricSiblings(t *testing.T) {
	_, items := qqSearchFixture(t, "bulanova.json")
	// 真实结果:挑中 Grand Collection 那条(266 秒),Большая коллекция 那条同名同长(大小写不同),Женское сердце 那条 213 秒排掉。
	got := qqLyricSiblings(items, "002ez70139tn77", "Ледяное Сердце", 266, "Татьяна Буланова", "Ледяное сердце", "", 0)
	if len(got) != 1 || got[0].Mid != "0037l8Nt3s4KAo" {
		t.Fatalf("该只找到 Большая коллекция 那条:%+v", got)
	}
	mk := func(mid, name, singer, album string, secs float64) qqSearchItem {
		return qqSearchItem{Mid: mid, Name: name, Singer: singer, Album: album, Interval: secs}
	}
	synthetic := []qqSearchItem{
		mk("chosen", "Song", "Band", "A", 200),
		mk("far", "Song", "Band", "B", 201),            // 差 1 秒
		mk("half", "Song", "Band", "C", 200.5),         // 差 0.5 秒,收
		mk("diffname", "Other Song", "Band", "J", 200), // 别的歌
		mk("other", "Song", "Someone Else", "D", 200),  // 别的歌手
		mk("live", "Song", "Band", "Live 演唱会", 200),    // 现场专辑
		mk("inst", "Song (Instrumental)", "Band", "E", 200),
		mk("same", "Song", "Band", "F", 200),
		mk("same", "Song", "Band", "F", 200), // 重复
		mk("same2", "Song", "Band", "G", 200),
		mk("", "Song", "Band", "H", 200),
		mk("nodur", "Song", "Band", "I", 0),
	}
	got = qqLyricSiblings(synthetic, "chosen", "Song", 200, "Band", "Song", "A", 0)
	var mids []string
	for _, s := range got {
		mids = append(mids, s.Mid)
	}
	if strings.Join(mids, ",") != "same,same2" {
		t.Fatalf("按时长差排、打平按搜索顺序、去重、最多 2 条:%v", mids)
	}
	if got := qqLyricSiblings(synthetic[:3], "chosen", "Song", 200, "Band", "Song", "A", 0); len(got) != 1 || got[0].Mid != "half" {
		t.Fatalf("差 0.5 秒的收、差 1 秒的不收:%+v", got)
	}
	if got := qqLyricSiblings(synthetic, "chosen", "Song", 0, "Band", "Song", "A", 0); got != nil {
		t.Fatalf("挑中那条没有时长时不找:%+v", got)
	}
}

// qqSiblingFake:按 songmid 回整行歌词、按 songID 回逐字;单曲详情按 mid 给不同的数字 id 和语种。
type qqSiblingFake struct {
	search   string            // client_search_cp 的应答
	line     map[string]string // mid → 整行接口应答
	qrc      map[int64]string  // songID → GetPlayLyricInfo 的 data
	language map[string]int    // mid → 单曲详情的 language
	onLyric  func()            // 整行接口每收到一个请求先调一次(可空)
}

func (sf qqSiblingFake) id(mid string) int64 {
	var n int64
	for _, c := range mid {
		n = n*31 + int64(c)
	}
	if n < 0 {
		n = -n
	}
	return n%1000000 + 1
}

func (sf qqSiblingFake) install(t *testing.T) *qqFake {
	t.Helper()
	return withQQFakeReq(t, func(r *http.Request, target string) (int, string) {
		q := r.URL.Query()
		switch {
		case strings.HasSuffix(target, "/soso/fcgi-bin/client_search_cp"):
			if sf.search == "" {
				return http.StatusOK, `{"code":0,"data":{"song":{"list":[]}}}`
			}
			return http.StatusOK, sf.search
		case strings.HasSuffix(target, "/splcloud/fcgi-bin/smartbox_new.fcg"):
			return http.StatusOK, qqTestEmptySmartbox
		case strings.HasSuffix(target, "/lyric/fcgi-bin/fcg_query_lyric_new.fcg"):
			if sf.onLyric != nil {
				sf.onLyric()
			}
			if l, ok := sf.line[q.Get("songmid")]; ok {
				return http.StatusOK, l
			}
			return http.StatusOK, qqTestNoLyric
		case strings.HasSuffix(target, "/v8/fcg-bin/fcg_play_single_song.fcg"):
			mid := q.Get("songmid")
			return http.StatusOK, fmt.Sprintf(`{"code":0,"data":[{"id":%d,"interval":200,"language":%d,"album":{"mid":"alb-%s","name":"A"},"singer":[{"mid":"sg1","name":"Band"}]}]}`, sf.id(mid), sf.language[mid], mid)
		case strings.HasSuffix(target, "musicu:GetSession"):
			return http.StatusOK, musicuOK(`{"session":{"uid":"1","sid":"s1","userip":"1.1.1.1"}}`)
		case strings.HasSuffix(target, "musicu:GetPlayLyricInfo"):
			body, _ := io.ReadAll(r.Body)
			var req struct {
				Request struct {
					Param struct {
						SongID int64 `json:"songID"`
					} `json:"param"`
				} `json:"request"`
			}
			_ = json.Unmarshal(body, &req)
			if d, ok := sf.qrc[req.Request.Param.SongID]; ok {
				return http.StatusOK, musicuOK(d)
			}
			return http.StatusOK, musicuOK(`{"lyric":"","qrc_t":0,"lrc_t":0,"trans":"","roma":""}`)
		}
		return http.StatusNotFound, ""
	})
}

func qqSiblingSearch(hits ...qqParityHit) string {
	return string(qqParitySearch(hits...).body)
}

func qqSiblingLine(lrc string) string {
	b, _ := json.Marshal(map[string]any{"retcode": 0, "code": 0, "lyric": lrc})
	return string(b)
}

var qqSiblingQuery = ProviderQuery{Artist: "Band", Title: "Song", SourceTitle: "Song", Album: "A", DurationSecs: 200}

// 挑中的那条没挂词:换同一批结果里同名同长的那条取词,整行、逐字都换;身份、专辑、时长、曲目 ID 照旧是挑中那条的。
func TestQQResolveTakesLyricsFromSibling(t *testing.T) {
	resetQQParityState(t)
	cipher := qqEncryptQRCForTest(t, qqTestQRCXML(qqTestQRCContent))
	sf := qqSiblingFake{
		search: qqSiblingSearch(qqParityHit{"chosen", "Song", "Band", "A", 200}, qqParityHit{"sib", "Song", "Band", "Best Of", 200}),
		line:   map[string]string{"sib": qqSiblingLine(qqTestLRC)},
	}
	sf.qrc = map[int64]string{sf.id("sib"): `{"lyric":"` + cipher + `","qrc_t":1,"lrc_t":0,"trans":"","roma":""}`}
	f := sf.install(t)
	r := qqProvider{}.Resolve(qqRoundCtx(), qqSiblingQuery, RoundEnv{})
	if r.lyr != qqTestLRC || !strings.Contains(r.yrc, "第") || r.trackFoundNoLyrics {
		t.Fatalf("该用兄弟条目的整行和逐字:%+v", r)
	}
	if r.matchAlbum != "A" || r.trackIDs[0] != "chosen" || r.srcDur != 200 {
		t.Fatalf("身份、专辑、曲目 ID 照旧是挑中那条的:%+v", r)
	}
	if n := f.count("c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg"); n != 2 {
		t.Fatalf("挑中那条和兄弟条目各取一次整行,取了 %d 次", n)
	}
}

// 兄弟条目最多取 2 条的词;都没词时结论照旧是有曲无词,也不去取它们的逐字。
func TestQQResolveSiblingFetchesCappedAtTwo(t *testing.T) {
	resetQQParityState(t)
	sf := qqSiblingFake{search: qqSiblingSearch(
		qqParityHit{"chosen", "Song", "Band", "A", 200},
		qqParityHit{"s1", "Song", "Band", "B", 200},
		qqParityHit{"s2", "Song", "Band", "C", 200},
		qqParityHit{"s3", "Song", "Band", "D", 200},
	)}
	f := sf.install(t)
	r := qqProvider{}.Resolve(qqRoundCtx(), qqSiblingQuery, RoundEnv{})
	if !r.trackFoundNoLyrics || r.lyr != "" {
		t.Fatalf("都没词时照旧报有曲无词:%+v", r)
	}
	if n := f.count("c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg"); n != 3 {
		t.Fatalf("挑中那条 + 最多 2 条兄弟,取了 %d 次整行", n)
	}
	if n := f.count("u.y.qq.com/musicu:GetPlayLyricInfo"); n != 1 {
		t.Fatalf("兄弟条目没词就不取逐字,逐字问了 %d 次", n)
	}
}

// 真实搜索结果(Татьяна Буланова《Ледяное сердце》):同长的兄弟条目同样回 -1901,救不回来,多一次整行请求。
func TestQQResolveSiblingBulanovaRealResults(t *testing.T) {
	resetQQParityState(t)
	raw, _ := qqSearchFixture(t, "bulanova.json")
	sf := qqSiblingFake{search: raw}
	asked := map[string]int{}
	inner := sf
	withQQFakeReq(t, func(r *http.Request, target string) (int, string) {
		if strings.HasSuffix(target, "/lyric/fcgi-bin/fcg_query_lyric_new.fcg") {
			asked[r.URL.Query().Get("songmid")]++
			return http.StatusOK, qqTestNoLyric
		}
		switch {
		case strings.HasSuffix(target, "/soso/fcgi-bin/client_search_cp"):
			return http.StatusOK, inner.search
		case strings.HasSuffix(target, "/splcloud/fcgi-bin/smartbox_new.fcg"):
			return http.StatusOK, qqTestEmptySmartbox
		case strings.HasSuffix(target, "/v8/fcg-bin/fcg_play_single_song.fcg"):
			return http.StatusOK, `{"code":0,"data":[{"id":5,"interval":266,"language":3,"album":{"mid":"a","name":"Grand Collection"},"singer":[{"mid":"s","name":"Татьяна Буланова"}]}]}`
		case strings.HasSuffix(target, "musicu:GetSession"):
			return http.StatusOK, musicuOK(`{"session":{"uid":"1","sid":"s1","userip":"1.1.1.1"}}`)
		case strings.HasSuffix(target, "musicu:GetPlayLyricInfo"):
			return http.StatusOK, musicuOK(`{"lyric":"","qrc_t":0,"lrc_t":0,"trans":"","roma":""}`)
		}
		return http.StatusNotFound, ""
	})
	q := ProviderQuery{Artist: "Татьяна Буланова", Title: "Ледяное сердце", SourceTitle: "Ледяное сердце", Album: "Женское сердце", DurationSecs: 266.5}
	r := qqProvider{}.Resolve(qqRoundCtx(), q, RoundEnv{})
	if !r.trackFoundNoLyrics {
		t.Fatalf("救不回来,照旧报有曲无词:%+v", r)
	}
	pair := map[string]bool{"002ez70139tn77": true, "0037l8Nt3s4KAo": true}
	if len(asked) != 2 || !pair[r.trackIDs[0]] {
		t.Fatalf("挑中一条 266 秒的、兄弟条目是另一条 266 秒的,213 秒那条不问:%v 挑中 %v", asked, r.trackIDs)
	}
	for mid := range asked {
		if !pair[mid] {
			t.Fatalf("不该问 %s:%v", mid, asked)
		}
	}
}

// 挑中那条有词、判成纯音乐、只有纯文本(整行接口给的或逐字接口给的)、单曲详情标了纯音乐(language 9)时都不找兄弟。
// language 写 -1 的那例:单曲详情答国语,逐字接口给纯文本。
func TestQQResolveSiblingOnlyWhenChosenLacksLyrics(t *testing.T) {
	plain := qqSiblingLine("第一句\n第二句\n第三句")
	instrumental := qqSiblingLine("[00:00:00]此歌曲为没有填词的纯音乐，请您欣赏")
	for _, c := range []struct {
		name     string
		line     string
		language int
	}{
		{"有词", qqSiblingLine(qqTestLRC), 0},
		{"纯音乐", instrumental, 0},
		{"只有纯文本", plain, 0},
		{"整行说没词、逐字接口给了纯文本", qqTestNoLyric, -1},
		{"详情标了纯音乐", qqTestNoLyric, qqLanguagePureMusic},
	} {
		t.Run(c.name, func(t *testing.T) {
			resetQQParityState(t)
			sf := qqSiblingFake{
				search:   qqSiblingSearch(qqParityHit{"chosen", "Song", "Band", "A", 200}, qqParityHit{"sib", "Song", "Band", "B", 200}),
				line:     map[string]string{"chosen": c.line, "sib": qqSiblingLine(qqTestLRC)},
				language: map[string]int{"chosen": max(c.language, 0)},
			}
			if c.language < 0 {
				plainCipher := qqEncryptQRCForTest(t, "只有文字的第一句\n只有文字的第二句\n只有文字的第三句")
				sf.qrc = map[int64]string{sf.id("chosen"): `{"lyric":"` + plainCipher + `","qrc_t":1,"lrc_t":0,"trans":"","roma":""}`}
			}
			f := sf.install(t)
			qqProvider{}.Resolve(qqRoundCtx(), qqSiblingQuery, RoundEnv{})
			if n := f.count("c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg"); n != 1 {
				t.Fatalf("不该找兄弟,整行取了 %d 次", n)
			}
		})
	}
}

// 本机曲库认出的身份没有搜索结果:没词时按「歌手 歌名」补搜一次找兄弟,身份和本机标记不变。
func TestQQResolveLocalIdentitySearchesForSibling(t *testing.T) {
	resetQQParityState(t)
	resetQQLocalIndex(t, writeTestQQDB(t, []qqLocalRow{{Mid: "chosen", Name: "Song", Singer: "Band", Album: "A", MS: 200000}}))
	var searched []string
	sf := qqSiblingFake{
		search: qqSiblingSearch(qqParityHit{"chosen", "Song", "Band", "A", 200}, qqParityHit{"sib", "Song", "Band", "B", 200}),
		line:   map[string]string{"sib": qqSiblingLine(qqTestLRC)},
	}
	base := sf
	withQQFakeReq(t, func(r *http.Request, target string) (int, string) {
		if strings.HasSuffix(target, "/soso/fcgi-bin/client_search_cp") {
			searched = append(searched, r.URL.Query().Get("w"))
			return http.StatusOK, base.search
		}
		q := r.URL.Query()
		switch {
		case strings.HasSuffix(target, "/lyric/fcgi-bin/fcg_query_lyric_new.fcg"):
			if l, ok := base.line[q.Get("songmid")]; ok {
				return http.StatusOK, l
			}
			return http.StatusOK, qqTestNoLyric
		case strings.HasSuffix(target, "/splcloud/fcgi-bin/smartbox_new.fcg"):
			return http.StatusOK, qqTestEmptySmartbox
		case strings.HasSuffix(target, "/v8/fcg-bin/fcg_play_single_song.fcg"):
			return http.StatusOK, fmt.Sprintf(`{"code":0,"data":[{"id":%d,"interval":200,"language":0,"album":{"mid":"a","name":"A"},"singer":[{"mid":"s","name":"Band"}]}]}`, base.id(q.Get("songmid")))
		case strings.HasSuffix(target, "musicu:GetSession"):
			return http.StatusOK, musicuOK(`{"session":{"uid":"1","sid":"s1","userip":"1.1.1.1"}}`)
		case strings.HasSuffix(target, "musicu:GetPlayLyricInfo"):
			return http.StatusOK, musicuOK(`{"lyric":"","qrc_t":0,"lrc_t":0,"trans":"","roma":""}`)
		}
		return http.StatusNotFound, ""
	})
	r := qqProvider{}.Resolve(qqRoundCtx(), qqSiblingQuery, RoundEnv{})
	if r.lyr != qqTestLRC || !r.identityFromLocalClient || r.trackIDs[0] != "chosen" {
		t.Fatalf("该用兄弟条目的词,身份和本机标记不变:%+v", r)
	}
	if strings.Join(searched, "|") != "Band Song" {
		t.Fatalf("该补搜一次「歌手 歌名」:%v", searched)
	}
}

// 身份缓存里那条没带自报时长(smartbox 路线挑出来的):用单曲详情里的时长比兄弟条目。
func TestQQResolveSiblingUsesDetailDurationWhenMatchHasNone(t *testing.T) {
	resetQQParityState(t)
	sf := qqSiblingFake{line: map[string]string{"sib": qqSiblingLine(qqTestLRC)}}
	sf.install(t)
	qqURLMu.Lock()
	qqURLCache.put("Band|Song|A|200", qqMusicMatch{url: qqSongURL("chosen"), title: "Song", artist: "Band",
		searchItems: []qqSearchItem{{Mid: "chosen", Name: "Song", Singer: "Band"}, {Mid: "sib", Name: "Song", Singer: "Band", Album: "B", Interval: 200}}})
	qqURLMu.Unlock()
	r := qqProvider{}.Resolve(qqRoundCtx(), qqSiblingQuery, RoundEnv{})
	if r.lyr != qqTestLRC || r.trackIDs[0] != "chosen" {
		t.Fatalf("该按详情时长找到兄弟条目:%+v", r)
	}
}
