package main

import (
	"context"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"
)

// ytmDrop:假服务器不答、直接断开连接(传输层失败)。
func ytmDrop(w http.ResponseWriter) {
	if conn, _, err := w.(http.Hijacker).Hijack(); err == nil {
		conn.Close()
	}
}

// ytmCount:发给 target(不分主机时传路径后缀,如 "/youtubei/v1/search")的请求数。
func ytmCount(reqs []ytmusicFakeReq, suffix string) int {
	n := 0
	for _, r := range reqs {
		if strings.HasSuffix(r.target, suffix) {
			n++
		}
	}
	return n
}

// ytmRealFake:真实应答(testdata/ytmusic)拼成的一首歌:Kylie《Love at First Sight》搜索、next;Android 取词按 android 给,Web 取词按 web 给。
func ytmRealFake(t *testing.T, android, web string) func() []ytmusicFakeReq {
	search, next := ytmTestdata(t, "search-kylie.json"), ytmTestdata(t, "next-kylie-lyricfind.json")
	return withYtmusicFake(t, func(w http.ResponseWriter, req ytmusicFakeReq) {
		switch {
		case req.target == ytmSearchURL:
			_, _ = io.WriteString(w, search)
		case req.target == ytmNextURL:
			_, _ = io.WriteString(w, next)
		case req.target == ytmBrowseURL && req.clientName == ytmusicMobileClientName && android != "":
			_, _ = io.WriteString(w, android)
		case req.target == ytmBrowseURL && req.clientName == ytmusicWebClientName && web != "":
			_, _ = io.WriteString(w, web)
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	})
}

const ytmKylieArtist, ytmKylieTitle = "Kylie Minogue", "Love at First Sight"

// 请求都问成了、没拿到 LyricFind 的词:按名字搜的结论记 30 分钟(键同取到的那份,时长读数抖动以内命中),歌词页不是 LyricFind 的
// 按 browseId 另记一份,别的查询词挑到同一页时不再取词。
func TestYtmusicNoneCache(t *testing.T) {
	t.Run("挑不出:第二次 0 个请求,抖动以内命中,换时长、过期重问", func(t *testing.T) {
		now := withTTLCacheClock(t)
		resetYtmusicRegionState(t)
		resetYtmusicCaches(t)
		reqs := ytmRealFake(t, "", "")
		ask := func(secs float64) { ytmusicLyric(qqRoundCtx(), ytmKylieArtist, ytmKylieTitle, "", secs) }
		ask(120)
		if n := len(reqs()); n != 1 {
			t.Fatalf("第一次只搜一次: %d", n)
		}
		ask(121)
		if n := len(reqs()); n != 1 {
			t.Fatalf("30 分钟内再问不发请求: %d", n)
		}
		ask(300)
		if n := len(reqs()); n != 2 {
			t.Fatalf("换了时长重问: %d", n)
		}
		*now = now.Add(31 * time.Minute)
		ask(120)
		if n := len(reqs()); n != 3 {
			t.Fatalf("过期重问: %d", n)
		}
	})
	t.Run("歌词页是 Musixmatch 供的:第二次 0 个请求,别的查询词挑到同一页只问到 next", func(t *testing.T) {
		resetYtmusicRegionState(t)
		resetYtmusicCaches(t)
		reqs := ytmRealFake(t, ytmTestdata(t, "browse-android-musixmatch.json"), "")
		if r := ytmusicLyric(qqRoundCtx(), ytmKylieArtist, ytmKylieTitle, "Fever", 239); r.lyrics != "" {
			t.Fatalf("Musixmatch 供的不收: %+v", r)
		}
		if n := len(reqs()); n != 3 {
			t.Fatalf("三跳各一次: %d", n)
		}
		ytmusicLyric(qqRoundCtx(), ytmKylieArtist, ytmKylieTitle, "Fever", 239)
		if n := len(reqs()); n != 3 {
			t.Fatalf("30 分钟内再问不发请求: %d", n)
		}
		ytmusicLyric(qqRoundCtx(), ytmKylieArtist, ytmKylieTitle, "", 239)
		if got := reqs(); len(got) != 5 || ytmCount(got, "/youtubei/v1/browse") != 1 {
			t.Fatalf("换了查询词:搜、next 照问,那一页不再取: %+v", got)
		}
	})
	t.Run("这一页没有词:Android、Web 都明说没有,记下", func(t *testing.T) {
		resetYtmusicRegionState(t)
		resetYtmusicCaches(t)
		reqs := ytmRealFake(t, ytmTestdata(t, "browse-android-not-available.json"), ytmTestdata(t, "browse-web-not-available.json"))
		ytmusicLyric(qqRoundCtx(), ytmKylieArtist, ytmKylieTitle, "Fever", 239)
		if n := len(reqs()); n != 4 {
			t.Fatalf("搜、next、Android、Web 各一次: %d", n)
		}
		ytmusicLyric(qqRoundCtx(), ytmKylieArtist, ytmKylieTitle, "Fever", 239)
		if n := len(reqs()); n != 4 {
			t.Fatalf("再问不发请求: %d", n)
		}
		if r := ytmusicLastFailureReasonNow(); r != "" {
			t.Errorf("真实的「没有歌词」提示不是改了形状: %q", r)
		}
	})
	t.Run("取到了不进查无缓存", func(t *testing.T) {
		resetYtmusicRegionState(t)
		resetYtmusicCaches(t)
		resetYtmusicTranslatable(t)
		ytmRealFake(t, ytmTestdata(t, "browse-android-lyricfind.json"), "")
		if r := ytmusicLyric(qqRoundCtx(), ytmKylieArtist, ytmKylieTitle, "Fever", 239); !isTimedLRC(r.lyrics) {
			t.Fatalf("该取到: %+v", r)
		}
		if ytmusicNoneCache.len() != 0 || ytmusicPageNoneCache.len() != 0 {
			t.Error("取到的不该记成没有")
		}
	})
	// 每一种「有一趟没问成」:不记结论,下一次照问。
	for _, c := range []struct {
		name string
		fail func(req ytmusicFakeReq) bool
		web  string
	}{
		{"搜歌三台主机都 502", func(r ytmusicFakeReq) bool { return strings.HasSuffix(r.target, "/search") }, ""},
		{"next 三台主机都 502", func(r ytmusicFakeReq) bool { return strings.HasSuffix(r.target, "/next") }, ""},
		{"Android 取词 502(Web 是别家的)", func(r ytmusicFakeReq) bool {
			return strings.HasSuffix(r.target, "/browse") && r.clientName == ytmusicMobileClientName
		}, ytmFakePlain("Source: Musixmatch")},
		{"Web 纯文本 502", func(r ytmusicFakeReq) bool {
			return strings.HasSuffix(r.target, "/browse") && r.clientName == ytmusicWebClientName
		}, ""},
	} {
		t.Run("没问成不缓存:"+c.name, func(t *testing.T) {
			resetYtmusicRegionState(t)
			resetYtmusicCaches(t)
			search, next, android := ytmTestdata(t, "search-kylie.json"), ytmTestdata(t, "next-kylie-lyricfind.json"), ytmTestdata(t, "browse-android-not-available.json")
			reqs := withYtmusicFake(t, func(w http.ResponseWriter, req ytmusicFakeReq) {
				switch {
				case c.fail(req):
					w.WriteHeader(http.StatusBadGateway)
				case strings.HasSuffix(req.target, "/search"):
					_, _ = io.WriteString(w, search)
				case strings.HasSuffix(req.target, "/next"):
					_, _ = io.WriteString(w, next)
				case req.clientName == ytmusicMobileClientName:
					_, _ = io.WriteString(w, android)
				case c.web != "":
					_, _ = io.WriteString(w, c.web)
				default:
					_, _ = io.WriteString(w, ytmTestdata(t, "browse-web-not-available.json"))
				}
			})
			ytmusicLyric(qqRoundCtx(), ytmKylieArtist, ytmKylieTitle, "Fever", 239)
			first := len(reqs())
			ytmusicLyric(qqRoundCtx(), ytmKylieArtist, ytmKylieTitle, "Fever", 239)
			if len(reqs()) != 2*first || ytmusicNoneCache.len() != 0 || ytmusicPageNoneCache.len() != 0 {
				t.Errorf("没问成不该记成没有:第一次 %d 个请求,累计 %d", first, len(reqs()))
			}
		})
	}
	t.Run("地区受限查出来的那一次不缓存", func(t *testing.T) {
		resetYtmusicRegionState(t)
		resetYtmusicCaches(t)
		withYtmusicFake(t, func(w http.ResponseWriter, req ytmusicFakeReq) {
			switch req.target {
			case ytmSearchURL:
				_, _ = io.WriteString(w, ytmFakeSearch())
			case ytmHomeURL:
				_, _ = io.WriteString(w, "<html>YouTube Music is not available in your area</html>")
			default:
				w.WriteHeader(http.StatusNotFound)
			}
		})
		ytmusicLyric(qqRoundCtx(), "Adele", "Hello", "25", 295)
		if !ytmusicRegionBlockedNow(time.Now()) || ytmusicNoneCache.len() != 0 {
			t.Fatalf("受限:不该记成没有(blocked=%v none=%d)", ytmusicRegionBlockedNow(time.Now()), ytmusicNoneCache.len())
		}
	})
	t.Run("按 videoId 直取:不是音轨版本记下,再问不发 next", func(t *testing.T) {
		resetYtmusicRegionState(t)
		resetYtmusicCaches(t)
		withKasetAudioVideoIDs(t)
		reqs := withYtmusicFake(t, func(w http.ResponseWriter, req ytmusicFakeReq) {
			id, _ := req.body["videoId"].(string)
			_, _ = io.WriteString(w, ytmFakeVideoNext(id, ytmusicVideoTypeOMV))
		})
		for range 2 {
			if r := ytmusicVideoLyric(qqRoundCtx(), "TUVcZfQe-Kw", ""); r != (ytmusicResult{}) {
				t.Fatalf("不是音轨版本不取: %+v", r)
			}
		}
		if n := len(reqs()); n != 1 {
			t.Errorf("第二次不该再问 next: %d", n)
		}
	})
	t.Run("按 videoId 直取:next 里没有这一条的登记信息,不记", func(t *testing.T) {
		resetYtmusicRegionState(t)
		resetYtmusicCaches(t)
		withKasetAudioVideoIDs(t)
		reqs := withYtmusicFake(t, func(w http.ResponseWriter, req ytmusicFakeReq) { _, _ = io.WriteString(w, ytmFakeNext) })
		ytmusicVideoLyric(qqRoundCtx(), "TUVcZfQe-Kw", "")
		ytmusicVideoLyric(qqRoundCtx(), "TUVcZfQe-Kw", "")
		if n := len(reqs()); n != 2 {
			t.Errorf("认不出这一条时下次照问: %d", n)
		}
	})
}

// 401 / 403 / 451:算没问成(不缓存),记进接口熔断、报 lyricfind_rejected(别名重查跳过);任何一台主机正常答了清掉。5xx 不算拒绝;
// Last.fm 编目走同一组主机,它被拒不报这个原因。
func TestYtmusicRejectedReportsFailure(t *testing.T) {
	provider := lyricFindProvider{}
	for _, status := range []int{http.StatusUnauthorized, http.StatusForbidden, http.StatusUnavailableForLegalReasons} {
		resetYtmusicRegionState(t)
		resetYtmusicCaches(t)
		reqs := withYtmusicFake(t, func(w http.ResponseWriter, req ytmusicFakeReq) { w.WriteHeader(status) })
		ytmusicLyric(qqRoundCtx(), "Adele", "Hello", "25", 295)
		if got := ytmusicLastFailureReasonNow(); got != lyricFailureReasonLyricFindRejected || provider.QueryIndependentFailure() != got {
			t.Errorf("%d:失败原因 %q", status, got)
		}
		if n := len(reqs()); n != 3 || ytmusicNoneCache.len() != 0 {
			t.Errorf("%d:三台主机各问一次、不缓存: %d 个请求", status, n)
		}
	}
	t.Run("取词那一趟被拒同样报", func(t *testing.T) {
		resetYtmusicRegionState(t)
		resetYtmusicCaches(t)
		withYtmusicFake(t, func(w http.ResponseWriter, req ytmusicFakeReq) {
			switch {
			case strings.HasSuffix(req.target, "/search"):
				_, _ = io.WriteString(w, ytmFakeSearch(ytmusicSearchItemJSON("Hello", "Adele • 25 • 4:55", "vid1", "MUSIC_VIDEO_TYPE_ATV")))
			case strings.HasSuffix(req.target, "/next"):
				_, _ = io.WriteString(w, ytmFakeNext)
			default:
				w.WriteHeader(http.StatusUnavailableForLegalReasons)
			}
		})
		ytmusicLyric(qqRoundCtx(), "Adele", "Hello", "25", 295)
		if got := ytmusicLastFailureReasonNow(); got != lyricFailureReasonLyricFindRejected || ytmusicNoneCache.len() != 0 || ytmusicPageNoneCache.len() != 0 {
			t.Errorf("失败原因 %q,不该缓存", got)
		}
	})
	t.Run("首选主机被拒、备用主机答了:清掉", func(t *testing.T) {
		resetYtmusicRegionState(t)
		resetYtmusicCaches(t)
		withYtmusicFake(t, func(w http.ResponseWriter, req ytmusicFakeReq) {
			if strings.HasPrefix(req.target, ytmusicDomain) {
				w.WriteHeader(http.StatusForbidden)
				return
			}
			_, _ = io.WriteString(w, ytmFakeSearch(ytmusicSearchItemJSON("Another", "Someone • X • 3:00", "vid9", "MUSIC_VIDEO_TYPE_ATV")))
		})
		ytmusicLyric(qqRoundCtx(), "Adele", "Hello", "25", 295)
		if got := ytmusicLastFailureReasonNow(); got != "" {
			t.Errorf("备用主机答了,不该留着: %q", got)
		}
	})
	t.Run("被拒之后正常答了:清掉;502 不算拒绝", func(t *testing.T) {
		resetYtmusicRegionState(t)
		resetYtmusicCaches(t)
		status := http.StatusForbidden
		withYtmusicFake(t, func(w http.ResponseWriter, req ytmusicFakeReq) {
			if status != http.StatusOK {
				w.WriteHeader(status)
				return
			}
			_, _ = io.WriteString(w, ytmFakeSearch(ytmusicSearchItemJSON("Another", "Someone • X • 3:00", "vid9", "MUSIC_VIDEO_TYPE_ATV")))
		})
		ytmusicLyric(qqRoundCtx(), "Adele", "Hello", "25", 295)
		status = http.StatusBadGateway
		ytmusicLyric(qqRoundCtx(), "Adele", "Hello", "25", 295)
		if got := ytmusicLastFailureReasonNow(); got != lyricFailureReasonLyricFindRejected {
			t.Errorf("502 既不算拒绝也不清: %q", got)
		}
		status = http.StatusOK
		ytmusicLyric(qqRoundCtx(), "Adele", "Hello", "25", 295)
		if got := ytmusicLastFailureReasonNow(); got != "" {
			t.Errorf("正常答了该清掉: %q", got)
		}
	})
	t.Run("只有 5xx、404:不报拒绝", func(t *testing.T) {
		for _, status := range []int{http.StatusNotFound, http.StatusBadGateway} {
			resetYtmusicRegionState(t)
			resetYtmusicCaches(t)
			withYtmusicFake(t, func(w http.ResponseWriter, req ytmusicFakeReq) { w.WriteHeader(status) })
			ytmusicLyric(qqRoundCtx(), "Adele", "Hello", "25", 295)
			if got := ytmusicLastFailureReasonNow(); got != "" {
				t.Errorf("%d 不是拒绝: %q", status, got)
			}
		}
	})
	t.Run("查首页拿到 visitor id 只撤地区受限,不撤拒绝", func(t *testing.T) {
		resetYtmusicRegionState(t)
		home := `<script>ytcfg.set({"VISITOR_DATA":"vd-home"});</script>`
		ytmusicSetLastFailureReason(lyricFailureReasonLyricFindRejected)
		if ytmusicVisitorFromHome(home) != "vd-home" || ytmusicLastFailureReasonNow() != lyricFailureReasonLyricFindRejected {
			t.Errorf("拒绝该留着: %q", ytmusicLastFailureReasonNow())
		}
		ytmusicSetLastFailureReason(lyricFailureReasonLyricFindRegionRestricted)
		if ytmusicVisitorFromHome(home); ytmusicLastFailureReasonNow() != "" {
			t.Errorf("地区受限该撤掉: %q", ytmusicLastFailureReasonNow())
		}
	})
	t.Run("连着被拒的地址停发", func(t *testing.T) {
		resetYtmusicRegionState(t)
		resetYtmusicCaches(t)
		reqs := withYtmusicFake(t, func(w http.ResponseWriter, req ytmusicFakeReq) { w.WriteHeader(http.StatusForbidden) })
		for range endpointTripAfter + 2 {
			ytmusicLyric(qqRoundCtx(), "Adele", "Hello", "25", 295)
		}
		if n := ytmCount(reqs(), ytmSearchURL); n != endpointTripAfter {
			t.Errorf("首选主机的搜索连着被拒 %d 次后该停发,实际发了 %d 次", endpointTripAfter, n)
		}
	})
	t.Run("Last.fm 编目被拒不报这个原因", func(t *testing.T) {
		resetYtmusicRegionState(t)
		withYtmusicFake(t, func(w http.ResponseWriter, req ytmusicFakeReq) { w.WriteHeader(http.StatusForbidden) })
		if _, err := ytmusicSearchSongsHL(context.Background(), "陈奕迅 浮夸", "zh-CN", ""); err != nil {
			t.Fatalf("编目那一路的失败处理不变(几台主机都没问成按空返回): %v", err)
		}
		if got := ytmusicLastFailureReasonNow(); got != "" {
			t.Errorf("编目那一路不报: %q", got)
		}
	})
}

// 答了 200 却认不出形状:算没问成、报 lyricfind_endpoint_changed(别名重查照问),那个端点正常答了撤掉。真实的「没有歌词」提示、
// 搜出 0 条都不算。
func TestYtmusicEndpointChanged(t *testing.T) {
	provider := lyricFindProvider{}
	badItem := `{"musicResponsiveListItemRenderer":{"flexColumns":[]}}`
	for _, c := range []struct {
		name   string
		search string
		next   string
		timed  string
		plain  string
	}{
		{name: "搜歌没有 contents", search: `{"responseContext":{}}`},
		{name: "搜歌不是 JSON", search: `<html>oops</html>`},
		{name: "搜歌有条目、一条都解析不出", search: ytmFakeSearch(badItem)},
		{name: "next 没有 contents", next: `{"responseContext":{}}`},
		{name: "Android 取词没有 contents", timed: `{"responseContext":{}}`},
		{name: "Web 取词既不是歌词也不是提示", timed: ytmFakeNoLyrics, plain: `{"contents":{"somethingNew":{}}}`},
	} {
		t.Run(c.name, func(t *testing.T) {
			resetYtmusicRegionState(t)
			resetYtmusicCaches(t)
			pick := func(s, def string) string {
				if s != "" {
					return s
				}
				return def
			}
			broken := true
			withYtmusicFake(t, func(w http.ResponseWriter, req ytmusicFakeReq) {
				good := !broken
				switch {
				case strings.HasSuffix(req.target, "/search"):
					_, _ = io.WriteString(w, pick(map[bool]string{true: "", false: c.search}[good], ytmFakeSearch(ytmusicSearchItemJSON("Hello", "Adele • 25 • 4:55", "vid1", "MUSIC_VIDEO_TYPE_ATV"))))
				case strings.HasSuffix(req.target, "/next"):
					_, _ = io.WriteString(w, pick(map[bool]string{true: "", false: c.next}[good], ytmFakeNext))
				case req.clientName == ytmusicMobileClientName:
					_, _ = io.WriteString(w, pick(map[bool]string{true: "", false: c.timed}[good], ytmFakeNoLyrics))
				default:
					_, _ = io.WriteString(w, pick(map[bool]string{true: "", false: c.plain}[good], ytmFakeNoLyrics))
				}
			})
			ytmusicLyric(qqRoundCtx(), "Adele", "Hello", "25", 295)
			if got := ytmusicLastFailureReasonNow(); got != lyricFailureReasonLyricFindEndpointChanged {
				t.Fatalf("失败原因 %q", got)
			}
			if provider.QueryIndependentFailure() != "" || provider.DiagnosedFailure() != lyricFailureReasonLyricFindEndpointChanged {
				t.Error("别名重查照问、诊断报这个原因")
			}
			if ytmusicNoneCache.len() != 0 || ytmusicPageNoneCache.len() != 0 {
				t.Error("认不出形状算没问成,不缓存")
			}
			broken = false
			ytmusicLyric(qqRoundCtx(), "Adele", "Hello", "25", 295)
			if got := ytmusicLastFailureReasonNow(); got != "" {
				t.Errorf("正常答了该撤掉: %q", got)
			}
		})
	}
	t.Run("被拒优先于改形状,拒绝撤了还报改形状", func(t *testing.T) {
		resetYtmusicRegionState(t)
		ytmusicNoteShape("search", false)
		ytmusicSetLastFailureReason(lyricFailureReasonLyricFindRejected)
		if got := ytmusicLastFailureReasonNow(); got != lyricFailureReasonLyricFindRejected {
			t.Errorf("got %q", got)
		}
		ytmusicClearLastFailure(lyricFailureReasonLyricFindRejected)
		if got := ytmusicLastFailureReasonNow(); got != lyricFailureReasonLyricFindEndpointChanged {
			t.Errorf("got %q", got)
		}
		ytmusicNoteShape("search", true)
		if got := ytmusicLastFailureReasonNow(); got != "" {
			t.Errorf("got %q", got)
		}
	})
	t.Run("搜出 0 条不算改形状", func(t *testing.T) {
		resetYtmusicRegionState(t)
		resetYtmusicCaches(t)
		ytmusicDoFetchVisitorID = func(context.Context) string { return "visitor" }
		withYtmusicFake(t, func(w http.ResponseWriter, req ytmusicFakeReq) { _, _ = io.WriteString(w, ytmFakeSearch()) })
		ytmusicLyric(qqRoundCtx(), "Adele", "Hello", "25", 295)
		if got := ytmusicLastFailureReasonNow(); got != "" {
			t.Errorf("got %q", got)
		}
	})
	t.Run("真实应答都认得", func(t *testing.T) {
		for _, name := range []string{"search-kylie.json", "next-kylie-lyricfind.json", "browse-android-lyricfind.json", "browse-android-musixmatch.json", "browse-android-not-available.json"} {
			if !ytmusicHasContents([]byte(ytmTestdata(t, name))) {
				t.Errorf("%s 该有 contents", name)
			}
		}
		if _, _, known := ytmusicParsePlainLyrics([]byte(ytmTestdata(t, "browse-web-not-available.json"))); !known {
			t.Error("Web 的「没有歌词」提示该认得")
		}
		if _, _, known := ytmusicParsePlainLyrics([]byte(ytmFakePlain("Source: LyricFind"))); !known {
			t.Error("Web 的纯文本该认得")
		}
	})
}

// 一个请求在三台主机上都是传输层失败:这一轮剩下的请求不再发,不缓存;下一轮重来。只有部分主机连不上不算。
func TestYtmusicOfflineStopsRound(t *testing.T) {
	t.Run("按 videoId 直取断网:不再按名字搜", func(t *testing.T) {
		resetYtmusicRegionState(t)
		resetYtmusicCaches(t)
		withKasetAudioVideoIDs(t)
		reqs := withYtmusicFake(t, func(w http.ResponseWriter, req ytmusicFakeReq) { ytmDrop(w) })
		ytmusicLyric(withYouTubeMusicVideoID(qqRoundCtx(), "YQHsXMglC9A"), "Adele", "Hello", "25", 295)
		got := reqs()
		if len(got) != 3 || ytmCount(got, "/next") != 3 {
			t.Fatalf("只拨了 next 那三台: %+v", got)
		}
		if ytmusicNoneCache.len() != 0 {
			t.Error("断网不缓存")
		}
		ytmusicLyric(withYouTubeMusicVideoID(qqRoundCtx(), "YQHsXMglC9A"), "Adele", "Hello", "25", 295)
		if n := len(reqs()); n != 6 {
			t.Errorf("下一轮重来: %d", n)
		}
	})
	t.Run("搜歌断网:同一轮里不再拨", func(t *testing.T) {
		resetYtmusicRegionState(t)
		resetYtmusicCaches(t)
		reqs := withYtmusicFake(t, func(w http.ResponseWriter, req ytmusicFakeReq) { ytmDrop(w) })
		ctx := withYTMusicRound(qqRoundCtx())
		ytmusicLyric(ctx, "Adele", "Hello", "25", 295)
		ytmusicLyric(ctx, "Adele", "Hello (Remastered)", "25", 295)
		if n := len(reqs()); n != 3 {
			t.Errorf("共用这一轮的记录,第二次不拨: %d", n)
		}
	})
	t.Run("只有首选主机连不上、备用主机 502:不算断网", func(t *testing.T) {
		resetYtmusicRegionState(t)
		resetYtmusicCaches(t)
		withKasetAudioVideoIDs(t)
		reqs := withYtmusicFake(t, func(w http.ResponseWriter, req ytmusicFakeReq) {
			if strings.HasPrefix(req.target, ytmusicDomain) {
				ytmDrop(w)
				return
			}
			w.WriteHeader(http.StatusBadGateway)
		})
		ytmusicLyric(withYouTubeMusicVideoID(qqRoundCtx(), "YQHsXMglC9A"), "Adele", "Hello", "25", 295)
		if n := ytmCount(reqs(), "/search"); n != 3 {
			t.Errorf("没判断网,照样按名字搜: %d", n)
		}
	})
	t.Run("记录本身", func(t *testing.T) {
		ctx := withYTMusicRound(context.Background())
		if withYTMusicRound(ctx) != ctx {
			t.Error("外层挂了就共用")
		}
		ytmusicRoundNote(ctx, 2, 3)
		if ytmusicRoundSkip(ctx) != nil {
			t.Error("三台里两台是传输层失败不算")
		}
		ytmusicRoundNote(ctx, 3, 3)
		if ytmusicRoundSkip(ctx) != errYtmusicRoundOffline {
			t.Error("三台都是传输层失败算断网")
		}
		if ytmusicRoundSkip(context.Background()) != nil {
			t.Error("没挂记录的不拦")
		}
		cctx, cancel := context.WithCancel(withYTMusicRound(context.Background()))
		cancel()
		ytmusicRoundNote(cctx, 3, 3)
		if ytmusicRoundSkip(cctx) != nil {
			t.Error("自己取消的不算")
		}
	})
}
