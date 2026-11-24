package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"strings"
	"testing"
)

// 联想分两段问:提示里带歌手的那条对上了,其余的不问(一轮 seo_track 4 次 → 1 次);带歌手的对不上才问其余的,
// 问到的候选、挑中的曲目跟一次全问时一样。
func TestSodaSuggestAsksArtistHintsFirst(t *testing.T) {
	sug := `{"status_info":{},"sugs":[
		{"suggestion":"Sorry Justin Bieber","content_type":"track","entity":{"track":{"id":"81"}}},
		{"suggestion":"Sorry 方大同","content_type":"track","entity":{"track":{"id":"82"}}},
		{"suggestion":"Sorry Sorry","content_type":"track","entity":{"track":{"id":"83"}}},
		{"suggestion":"Sorry (Cover)","content_type":"track","entity":{"track":{"id":"84"}}}]}`
	seo := map[string]sodaSeoTrackResponse{
		"81": sodaTestSeoFor("81", "Sorry", "Justin Bieber", 200000, sodaTestLyricContent),
		"82": sodaTestSeoFor("82", "Sorry", "方大同", 222653, sodaTestLyricContent),
		"83": sodaTestSeoFor("83", "Sorry Sorry", "Super Junior", 230000, sodaTestLyricContent),
		"84": sodaTestSeoFor("84", "Sorry", "某翻唱", 222000, sodaTestLyricContent),
	}
	f := sodaSuggestFake(t, http.StatusOK, "", sug, seo)
	items, _, err := sodaSearchVia(qqRoundCtx(), sodaSearchHosts, "方大同", "Sorry")
	seoHits := f.count("https://" + sodaSeoTrackHost + sodaSeoTrackPath)
	if err != nil || len(items) != 1 || items[0].ID != "82" || seoHits != 1 {
		t.Fatalf("带歌手的那条对上了就停:items=%v err=%v seo_track %d 次", items, err, seoHits)
	}
	all, _ := sodaLookupSuggested(qqRoundCtx(), []string{"82", "81", "83", "84"})
	if got, want := sodaRankCandidates(items, "方大同", "Sorry", "未来", 222.6), sodaRankCandidates(all, "方大同", "Sorry", "未来", 222.6); len(got) == 0 || got[0] != want[0] {
		t.Errorf("挑中的跟全问时一样:分两段 %v,全问 %v", got, want)
	}

	// 带歌手的那条歌手对不上(提示写的是别名):接着问其余的,一轮还是那几条。
	seo["82"] = sodaTestSeoFor("82", "Sorry", "某乐队", 222653, sodaTestLyricContent)
	f = sodaSuggestFake(t, http.StatusOK, "", sug, seo)
	items, _, _ = sodaSearchVia(qqRoundCtx(), sodaSearchHosts, "方大同", "Sorry")
	if len(items) != 4 || items[0].ID != "82" {
		t.Errorf("带歌手的没对上,其余的照问、顺序不变:%v", items)
	}
	if n := f.count("https://" + sodaSeoTrackHost + sodaSeoTrackPath); n != 4 {
		t.Errorf("4 条都问一次,实际 %d 次", n)
	}
}

// 有曲无词:联想时问过的那条取词时不再问;同一进程下一轮(同一个 id,换了署名、本机 id 那条路)读进程内缓存;30 分钟后重问。
func TestSodaNoLyricsAnswerCached(t *testing.T) {
	clock := withTTLCacheClock(t)
	sug := `{"status_info":{},"sugs":[
		{"suggestion":"Song X Artist A","content_type":"track","entity":{"track":{"id":"91"}}},
		{"suggestion":"Song X Cover B","content_type":"track","entity":{"track":{"id":"92"}}}]}`
	f := sodaSuggestFake(t, http.StatusOK, "", sug, map[string]sodaSeoTrackResponse{
		"91": sodaTestSeoFor("91", "Song X", "Artist A", 200000, ""),
		"92": sodaTestSeoFor("92", "Song X", "Cover B", 201000, sodaTestLyricContent),
	})
	seo := func() int { return f.count("https://" + sodaSeoTrackHost + sodaSeoTrackPath) }
	r, noLyrics := sodaLyricBySearch(qqRoundCtx(), "Artist A", "Song X", "Album", 200)
	if !r.empty() || !noLyrics || r.title != "Song X" {
		t.Fatalf("该是有曲无词并带曲目信息:%+v noLyrics=%v", r, noLyrics)
	}
	if n := seo(); n != 1 {
		t.Errorf("第一轮只问带歌手的那条、取词不再问:实际 %d 次(改前 3 次)", n)
	}
	if _, noLyrics := sodaLyricByID(qqRoundCtx(), "91", "Artist A", "Song X"); !noLyrics || seo() != 1 {
		t.Errorf("本机 id 那条路再问同一个 id 读缓存:noLyrics=%v,累计 %d 次", noLyrics, seo())
	}
	*clock = clock.Add(sodaLyricNoneTTL)
	if _, noLyrics := sodaLyricByID(qqRoundCtx(), "91", "Artist A", "Song X"); !noLyrics || seo() != 2 {
		t.Errorf("过了 %v 重问一次:noLyrics=%v,累计 %d 次", sodaLyricNoneTTL, noLyrics, seo())
	}
}

// 有曲无词的结论从分享页来(seo_track 没问成)时不进缓存,下一轮照旧问 seo_track。
func TestSodaNoLyricsFromSharePageNotCached(t *testing.T) {
	resetSodaLyricNoneCache(t)
	f := withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
		if strings.Contains(target, "music.douyin.com") {
			return http.StatusOK, string(sodaTestSharePage(`{"trackInfo":{"id":"95","name":"Song Y","duration":1000,"artists":[{"name":"A"}],"album":{"name":"B"}},"lyrics":{"sentences":[]}}`))
		}
		return http.StatusBadGateway, ""
	})
	for range 2 {
		if r, noLyrics := sodaLyricByID(qqRoundCtx(), "95", "A", "Song Y"); !r.empty() || !noLyrics {
			t.Fatalf("分享页说有曲无词:%+v noLyrics=%v", r, noLyrics)
		}
	}
	if n := f.count("https://music.douyin.com/qishui/share/track"); n != 2 {
		t.Errorf("分享页给的结论不缓存,两轮各取一次,实际 %d 次", n)
	}
}

// 真实应答:汽水不认识的曲目 id 回 status_code 1000091「SEO页面歌曲未知」。按「汽水不认这个 id」处理:不报接口变了、
// 不取分享页、不算有曲无词,结论进缓存;别的没有曲目的形状仍报接口变了。
func TestSodaUnknownTrackIDIsNotEndpointChange(t *testing.T) {
	raw, err := os.ReadFile("testdata/soda/seo-unknown-id.json")
	if err != nil {
		t.Fatal(err)
	}
	resetSodaLyricNoneCache(t)
	saved := sodaLastFailureReasonNow()
	sodaSetLastFailureReason("")
	t.Cleanup(func() { sodaSetLastFailureReason(saved) })
	f := withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
		if strings.HasSuffix(target, sodaSeoTrackPath) {
			return http.StatusOK, string(raw)
		}
		return http.StatusOK, "<html></html>"
	})
	for range 2 {
		r, noLyrics := sodaLyricByID(qqRoundCtx(), "1234567890123456789", "X", "Y")
		if !r.empty() || !r.unknown || noLyrics {
			t.Fatalf("该判成汽水不认这个 id:%+v noLyrics=%v", r, noLyrics)
		}
	}
	if got := sodaLastFailureReasonNow(); got != "" {
		t.Errorf("不认这个 id 不是接口变了,失败原因该为空,得到 %q", got)
	}
	if n := f.count("https://music.douyin.com/qishui/share/track"); n != 0 {
		t.Errorf("不取分享页,实际 %d 次", n)
	}
	if n := f.count("https://" + sodaSeoTrackHost + sodaSeoTrackPath); n != 1 {
		t.Errorf("第二轮读缓存,seo_track 只问一次,实际 %d 次", n)
	}
	for name, body := range map[string]sodaSeoTrackResponse{
		"没有 status_code": {},
		"有曲目 id":         sodaTestResponse(""),
	} {
		_, noLyrics, broken := sodaParseSeoTrack(body)
		if name == "没有 status_code" && (!broken || noLyrics) {
			t.Errorf("%s:仍报接口变了", name)
		}
		if name == "有曲目 id" && (broken || !noLyrics) {
			t.Errorf("%s:有曲无词", name)
		}
	}
}

// 本机缓存里的曲目 id 汽水不认了:按歌名搜,搜到的不算本机身份。
func TestSodaLocalUnknownIDFallsBackToSearch(t *testing.T) {
	raw, err := os.ReadFile("testdata/soda/seo-unknown-id.json")
	if err != nil {
		t.Fatal(err)
	}
	track := sodaTestTrack("Sorry", "方大同", "未来", 222653, 1, 1000)
	track["id"] = "gone-1"
	resetSodaLocalIndex(t, writeTestSodaQueue(t, []map[string]any{track}))
	sodaSuggestFake(t, http.StatusOK, "", sodaTestSugSorry, nil)
	f := withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
		switch {
		case strings.HasSuffix(target, sodaSuggestPath):
			return http.StatusOK, sodaTestSugSorry
		case strings.HasSuffix(target, sodaSeoTrackPath):
			id := r.URL.Query().Get("track_id")
			if id == "gone-1" {
				return http.StatusOK, string(raw)
			}
			return http.StatusOK, sodaSeoJSON(t, sodaTestSeoFor(id, "Sorry", map[string]string{"81": "Justin Bieber", "82": "方大同"}[id], 222653, sodaTestLyricContent))
		}
		return http.StatusOK, ""
	})
	r, _ := sodaLyric(qqRoundCtx(), "方大同", "Sorry", "未来", 222.6)
	if r.empty() || r.fromLocalClient || r.artist != "方大同" {
		t.Errorf("该按歌名搜到方大同那条、不算本机身份:%+v", r)
	}
	if n := f.count("https://" + sodaSearchHost + sodaSuggestPath); n == 0 {
		t.Error("该问联想")
	}
}

func sodaSeoJSON(t *testing.T, v sodaSeoTrackResponse) string {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// 汽水没有这首(联想回的都是同名别人的歌):两段问不多发请求,一轮还是 12 次(整页搜索 2、联想 2、seo_track 8)。
func TestSodaNotFoundRoundRequestCount(t *testing.T) {
	seo := map[string]sodaSeoTrackResponse{}
	byQuery := map[string]string{}
	for qi, q := range []string{"Lonely Road (Live) Some Band", "Lonely Road Some Band"} {
		var sugs []string
		for i := range 5 {
			id := fmt.Sprintf("%d%d", qi+1, i)
			sugs = append(sugs, fmt.Sprintf(`{"suggestion":"Lonely Road Other%d","content_type":"track","entity":{"track":{"id":"%s"}}}`, i, id))
			seo[id] = sodaTestSeoFor(id, "Lonely Road", fmt.Sprintf("Other%d", i), 180000, sodaTestLyricContent)
		}
		byQuery[q] = `{"status_info":{},"sugs":[` + strings.Join(sugs, ",") + `]}`
	}
	sodaSuggestFake(t, http.StatusOK, "", "", nil)
	f := withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
		switch {
		case strings.HasSuffix(target, sodaSuggestPath):
			if b, ok := byQuery[r.URL.Query().Get("q")]; ok {
				return http.StatusOK, b
			}
			return http.StatusOK, `{"status_info":{}}`
		case strings.HasSuffix(target, sodaSeoTrackPath):
			return http.StatusOK, sodaSeoJSON(t, seo[r.URL.Query().Get("track_id")])
		}
		return http.StatusOK, ""
	})
	if r, noLyrics := sodaLyricBySearch(qqRoundCtx(), "Some Band", "Lonely Road (Live)", "Album", 200); !r.empty() || noLyrics {
		t.Fatalf("没有这首:%+v %v", r, noLyrics)
	}
	total := 0
	f.mu.Lock()
	for _, n := range f.hits {
		total += n
	}
	f.mu.Unlock()
	if total != 12 {
		t.Errorf("一轮 12 次,实际 %d 次:%v", total, f.hits)
	}
}

// 备用主机那一轮什么都没找到:交回主用主机那条有曲无词的曲目信息。
func TestSodaBackupHostKeepsPrimaryNoLyricsMatch(t *testing.T) {
	sodaSuggestFake(t, http.StatusOK, "", "", nil)
	withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
		switch {
		case target == "https://"+sodaSearchHost+sodaSuggestPath:
			return http.StatusOK, `{"status_info":{},"sugs":[{"suggestion":"Song X Artist A","content_type":"track","entity":{"track":{"id":"91"}}}]}`
		case strings.HasSuffix(target, sodaSuggestPath):
			return http.StatusOK, `{"status_info":{}}`
		case strings.HasSuffix(target, sodaSeoTrackPath):
			return http.StatusOK, sodaSeoJSON(t, sodaTestSeoFor("91", "Song X", "Artist A", 200000, ""))
		}
		return http.StatusOK, ""
	})
	r, noLyrics := sodaLyricBySearch(withLyricSearchBackupHosts(qqRoundCtx()), "Artist A", "Song X", "Album", 200)
	if !noLyrics || r.title != "Song X" || r.artist != "Artist A" {
		t.Errorf("该交回主用主机认到的那条:%+v noLyrics=%v", r, noLyrics)
	}
}
