package main

import (
	"encoding/json"
	"net/http"
	"os"
	"strings"
	"testing"
)

// qqSearchFixture 读 testdata/qqsearch/ 下的真实 client_search_cp 应答(只裁掉引擎不读的字段)。
func qqSearchFixture(t *testing.T, name string) (raw string, items []qqSearchItem) {
	t.Helper()
	b, err := os.ReadFile("testdata/qqsearch/" + name)
	if err != nil {
		t.Fatal(err)
	}
	var resp qqClientSearchResp
	if err := json.Unmarshal(b, &resp); err != nil {
		t.Fatal(err)
	}
	return string(b), qqClientSearchItems(resp)
}

// 《ライラック》:QQ 搜索结果里正版「ライラック (丁香)」专辑是「ライラック」,伴奏版「ライラック (Instrumental)」专辑是
// 「10 -Instrumentals-」。本地专辑「10」时伴奏版专辑分 100、正版 0,不过版本偏好时挑中伴奏版。
func TestQQPreferVersionMatchLilacPicksOriginal(t *testing.T) {
	_, items := qqSearchFixture(t, "lilac.json")
	cands := qqGateCandidates(qqRoundCtx(), items, "Mrs. GREEN APPLE", "ライラック", "10", 288.2)
	for _, c := range cands {
		if strings.Contains(c.title, "Instrumental") {
			t.Fatalf("有对版的候选时伴奏版该被剔掉:%+v", cands)
		}
	}
	best, ok, _ := qqPickCandidateWithAlbum(cands, "Mrs. GREEN APPLE", "10", 288.2, func(string) string { return "" })
	if ok {
		t.Fatalf("剔掉伴奏版后专辑档该挑不出(正版专辑分 0、也不是精确同名),挑了 %+v", best)
	}
	if c, ok := qqPickCandidate(cands, "Mrs. GREEN APPLE", 288.2); !ok || c.mid != "0032h0kV2TCqzi" {
		t.Fatalf("该挑正版 0032h0kV2TCqzi,挑了 %+v", c)
	}
}

// 整条 resolveQQMusicMatch:client_search_cp 用真实应答,smartbox 补充和专辑路线都答空,挑中正版。
func TestResolveQQMusicMatchLilacPicksOriginalOverInstrumental(t *testing.T) {
	resetQQParityState(t)
	raw, _ := qqSearchFixture(t, "lilac.json")
	withQQFake(t, func(target string) (int, string) {
		switch {
		case strings.HasSuffix(target, "/soso/fcgi-bin/client_search_cp"):
			return http.StatusOK, raw
		case strings.HasSuffix(target, "/splcloud/fcgi-bin/smartbox_new.fcg"):
			return http.StatusOK, `{"code":0,"data":{"song":{"itemlist":[]},"album":{"itemlist":[]},"singer":{"itemlist":[]}}}`
		}
		return http.StatusNotFound, ""
	})
	m := resolveQQMusicMatch(qqRoundCtx(), "Mrs. GREEN APPLE", "ライラック", "10", 288.2)
	if qqMidFromURL(m.url) != "0032h0kV2TCqzi" || m.title != "ライラック (丁香)" {
		t.Fatalf("该挑正版「ライラック (丁香)」:%+v", m)
	}
}

// 语种标记不算版本不符:「Bye Bye Bye (国语)」对本地「Bye Bye Bye」留着,同一批里的伴奏版剔掉。伴奏版排在前面,
// 不剔的话两条专辑分相同、都不精确同名,按顺序挑中伴奏版。
func TestQQPreferVersionMatchIgnoresLanguageTags(t *testing.T) {
	inst := qqCand{mid: "inst", title: "Bye Bye Bye (伴奏)", artist: "毕书尽", album: "Bii Story", interval: 215}
	mandarin := qqCand{mid: "guoyu", title: "Bye Bye Bye (国语)", artist: "毕书尽", album: "Bii Story", interval: 215}
	got := qqPreferVersionMatch([]qqCand{inst, mandarin}, "Bye Bye Bye", "Bii Story")
	if len(got) != 1 || got[0].mid != "guoyu" {
		t.Fatalf("该只留国语那条:%+v", got)
	}
	best, ok, _ := qqPickCandidateWithAlbum(got, "毕书尽", "Bii Story", 215, func(string) string { return "" })
	if !ok || best.mid != "guoyu" {
		t.Fatalf("该挑国语那条:%+v", best)
	}
	if got := qqPreferVersionMatch([]qqCand{mandarin}, "Bye Bye Bye", "Bii Story"); len(got) != 1 {
		t.Fatalf("只有语种版时照旧交出去:%+v", got)
	}
}

// 偏好不是闸:候选全是错版本时原样交回,由打分层扣分。
func TestQQPreferVersionMatchKeepsAllWhenNoneMatch(t *testing.T) {
	cands := []qqCand{
		{mid: "a", title: "Song (Live)", album: "Tour"},
		{mid: "b", title: "Song (Instrumental)", album: "Song"},
	}
	if got := qqPreferVersionMatch(cands, "Song", "Song"); len(got) != 2 {
		t.Fatalf("全是错版本时不剔:%+v", got)
	}
	both := []qqCand{{mid: "a", title: "Song", album: "Song"}, {mid: "b", title: "Song", album: "Best"}}
	if got := qqPreferVersionMatch(both, "Song", "Song"); len(got) != 2 {
		t.Fatalf("全都对得上时原样交回:%+v", got)
	}
	// 本地是现场版:录音室版剔掉、留现场那条。
	studioAndLive := []qqCand{{mid: "studio", title: "Song", album: "Song"}, {mid: "live", title: "Song (Live)", album: "Tour 2020"}}
	if got := qqPreferVersionMatch(studioAndLive, "Song (Live)", "Tour 2020"); len(got) != 1 || got[0].mid != "live" {
		t.Fatalf("本地是现场版时该留现场那条:%+v", got)
	}
}

// 专辑路线:同一张现场专辑里「X」和「X (Instrumental)」剥掉括号后同档、名字不同,原来并列放弃;过了版本偏好挑 X。
func TestPickQQAlbumTrackPrefersMatchingVersion(t *testing.T) {
	songs := []qqAlbumSong{
		{mid: "inst", name: "Song (Instrumental)", singer: "Band", interval: 200},
		{mid: "vocal", name: "Song", singer: "Band", interval: 201},
	}
	got, ok := pickQQAlbumTrack(songs, "Band", "Song (Live)", "Budokan 演唱会", "Budokan 演唱会")
	if !ok || got.mid != "vocal" {
		t.Fatalf("该挑带人声那条:%+v ok=%v", got, ok)
	}
	// 只剩伴奏版时照旧按档挑(偏好不是闸)。
	if got, ok := pickQQAlbumTrack(songs[:1], "Band", "Song (Live)", "Budokan 演唱会", "Budokan 演唱会"); !ok || got.mid != "inst" {
		t.Fatalf("只有伴奏版时照旧挑它:%+v ok=%v", got, ok)
	}
}
