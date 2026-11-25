package main

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"testing"
	"time"
)

// 见 09 章决策 457:查无缓存、缓存键分时长知不知道、拒绝、搜索接口变形、歌手为空、换不到票与断网时整轮短路、歌手闸的兜底。

const dzEmptySearch = `{"data":{"search":{"results":{"tracks":{"edges":[]}}}}}`

// dzRequests:一共发了几个请求(含换票)。
func dzRequests(f *dzFake) int { return f.count(func(dzCall) bool { return true }) }

func dzAsk(artist, title string, durationSecs float64, isrc string) deezerResult {
	return deezerLyric(context.Background(), artist, title, "", durationSecs, isrc)
}

// 歌手为空(含只有空白)又没有 ISRC 时一个请求都不发;有 ISRC 时照样直取,但不按名字搜。
func TestDeezerEmptyArtist(t *testing.T) {
	f := withDeezerFake(t, func(c dzCall) (int, string) {
		switch {
		case strings.HasPrefix(c.target, deezerTrackAPI+"/isrc:"):
			return http.StatusOK, dzISRCTrack(500, "Song", "Singer", "Album", "USXX12345678", 200)
		case c.op == "SearchTracks":
			return http.StatusOK, dzSearchResponse(dzHit{"1", "Song", "Singer", "Album", 200, true})
		case c.op == "SynchronizedTrackLyrics":
			return http.StatusOK, dzNotFound
		}
		return 0, ""
	})
	for _, artist := range []string{"", "  "} {
		if r := dzAsk(artist, "Song", 200, ""); !r.empty() {
			t.Errorf("歌手 %q 不该有结果:%+v", artist, r)
		}
	}
	if n := dzRequests(f); n != 0 {
		t.Fatalf("歌手为空、没有 ISRC 不该发请求,发了 %d 个", n)
	}
	dzAsk(" ", "Song", 200, "USXX12345678")
	if f.count(func(c dzCall) bool { return strings.HasPrefix(c.target, deezerTrackAPI+"/isrc:") }) != 1 || f.count(func(c dzCall) bool { return c.op == "SearchTracks" }) != 0 {
		t.Errorf("有 ISRC 时照样直取、不按名字搜:%+v", f.calls)
	}
}

// 请求都问成了、没拿到词的结论缓存 30 分钟:再问 0 个请求;换时长、过期重问;没问成的不进。
func TestDeezerNoneCache(t *testing.T) {
	t.Run("搜不到", func(t *testing.T) {
		f := withDeezerFake(t, func(c dzCall) (int, string) {
			if c.op == "SearchTracks" {
				return http.StatusOK, dzEmptySearch
			}
			return 0, ""
		})
		dzAsk("Lyrimuse测试", "查无此歌", 200, "")
		if n := dzRequests(f); n != 2 {
			t.Fatalf("第一次应是换票加 1 个搜索,发了 %d 个", n)
		}
		dzAsk("Lyrimuse测试", "查无此歌", 201, "")
		if n := dzRequests(f); n != 2 {
			t.Fatalf("30 分钟内、时长差在抖动以内再问不该发请求,累计 %d 个", n)
		}
		dzAsk("Lyrimuse测试", "查无此歌", 230, "")
		if n := dzRequests(f); n != 3 {
			t.Fatalf("时长变了应重问,累计 %d 个", n)
		}
		dzAsk("Lyrimuse测试", "查无此歌", 0, "")
		if n := dzRequests(f); n != 4 {
			t.Fatalf("不知道时长是另一个键,应重问,累计 %d 个", n)
		}
		saved := ttlCacheNow
		ttlCacheNow = func() time.Time { return time.Now().Add(31 * time.Minute) }
		t.Cleanup(func() { ttlCacheNow = saved })
		dzAsk("Lyrimuse测试", "查无此歌", 230, "")
		if n := dzRequests(f); n != 5 {
			t.Fatalf("过了 30 分钟应重问,累计 %d 个", n)
		}
	})
	t.Run("有曲无词、ISRC 直取查不到", func(t *testing.T) {
		f := withDeezerFake(t, func(c dzCall) (int, string) {
			switch {
			case strings.HasPrefix(c.target, deezerTrackAPI+"/isrc:"):
				return http.StatusOK, `{"error":{"type":"DataException","message":"no data","code":800}}`
			case c.op == "SearchTracks":
				return http.StatusOK, dzSearchResponse(dzHit{"1", "Song", "Singer", "Album", 200, true})
			case c.op == "SynchronizedTrackLyrics":
				return http.StatusOK, dzNotFound
			}
			return 0, ""
		})
		dzAsk("Singer", "Song", 200, "USXX12345678")
		first := dzRequests(f)
		dzAsk("Singer", "Song", 200, "USXX12345678")
		if first != 4 || dzRequests(f) != first {
			t.Fatalf("第一次换票、直取、搜索、取词共 4 个,再问 0 个:%d → %d", first, dzRequests(f))
		}
	})
	t.Run("有词的不进查无缓存", func(t *testing.T) {
		withDeezerFake(t, func(c dzCall) (int, string) {
			switch c.op {
			case "SearchTracks":
				return http.StatusOK, dzSearchResponse(dzHit{"1", "Song", "Singer", "Album", 200, true})
			case "SynchronizedTrackLyrics":
				return http.StatusOK, dzLyricsResponse(dzSixLines...)
			}
			return 0, ""
		})
		if r := dzAsk("Singer", "Song", 200, ""); r.empty() {
			t.Fatal("应取到词")
		}
		if _, ok := deezerNoneCache.get(deezerCacheKey("Singer", "Song", "", "", 200)); ok {
			t.Error("有词的不该进查无缓存")
		}
	})
	for _, c := range []struct {
		name  string
		isrc  string
		route func(c dzCall) (int, string)
	}{
		{"两种搜索都没问成", "", func(c dzCall) (int, string) {
			if c.op == "SearchTracks" || c.target == deezerSearchAPI {
				return http.StatusBadGateway, ""
			}
			return 0, ""
		}},
		{"取词没问成", "", func(c dzCall) (int, string) {
			switch c.op {
			case "SearchTracks":
				return http.StatusOK, dzSearchResponse(dzHit{"1", "Song", "Singer", "Album", 200, true})
			case "SynchronizedTrackLyrics":
				return http.StatusBadGateway, ""
			}
			return 0, ""
		}},
		{"ISRC 直取没问成", "USXX12345678", func(c dzCall) (int, string) {
			switch {
			case strings.HasPrefix(c.target, deezerTrackAPI+"/isrc:"):
				return http.StatusBadGateway, ""
			case c.op == "SearchTracks":
				return http.StatusOK, dzEmptySearch
			}
			return 0, ""
		}},
	} {
		t.Run(c.name+"不进查无缓存", func(t *testing.T) {
			f := withDeezerFake(t, c.route)
			dzAsk("Singer", "Song", 200, c.isrc)
			first := dzRequests(f)
			dzAsk("Singer", "Song", 200, c.isrc)
			if dzRequests(f) == first {
				t.Fatalf("没问成的这一份不该缓存,第二次一个请求都没发(%d)", first)
			}
		})
	}
}

// 不知道时长时挑中的那份不给之后知道时长的那一轮用;知道时长的那份,时长差在抖动以内才命中。
func TestDeezerCacheKeyDurationKnown(t *testing.T) {
	f := withDeezerFake(t, func(c dzCall) (int, string) {
		switch c.op {
		case "SearchTracks":
			return http.StatusOK, dzSearchResponse(dzHit{"1", "Song", "Singer", "Album", 200, true})
		case "SynchronizedTrackLyrics":
			return http.StatusOK, dzLyricsResponse(dzSixLines...)
		}
		return 0, ""
	})
	searches := func() int { return f.count(func(c dzCall) bool { return c.op == "SearchTracks" }) }
	dzAsk("Singer", "Song", 0, "")
	dzAsk("Singer", "Song", 200, "")
	if n := searches(); n != 2 {
		t.Fatalf("不知道时长的结果不该给知道时长的那一轮用,搜了 %d 次", n)
	}
	dzAsk("Singer", "Song", 201.5, "")
	if n := searches(); n != 2 {
		t.Fatalf("时长差在抖动以内该命中缓存,搜了 %d 次", n)
	}
	dzAsk("Singer", "Song", 180, "")
	if n := searches(); n != 3 {
		t.Fatalf("时长差过抖动该重问,搜了 %d 次", n)
	}
	if k := deezerCacheKey("A", "T", "Al", "X", 0); !strings.HasSuffix(k, "|0") || !strings.HasSuffix(deezerCacheKey("A", "T", "Al", "X", 1), "|1") {
		t.Errorf("键末位应是时长知不知道:%q", k)
	}
}

// 换不到匿名票时整轮短路:第一轮只发换票那 1 个,冷却期里的下一轮 0 个;不缓存,也不进查无缓存。
func TestDeezerNoJWTShortCircuitsRound(t *testing.T) {
	f := withDeezerFake(t, func(c dzCall) (int, string) {
		if strings.HasPrefix(c.target, "https://auth.deezer.com/") {
			return http.StatusServiceUnavailable, ""
		}
		return 0, ""
	})
	dzAsk("Singer", "Song", 200, "USXX12345678")
	if n := dzRequests(f); n != 1 {
		t.Fatalf("换票失败后不该再发 ISRC 直取和搜索,发了 %d 个", n)
	}
	dzAsk("Singer", "Song", 200, "USXX12345678")
	if n := dzRequests(f); n != 1 {
		t.Fatalf("冷却期里整轮不发请求,累计 %d 个", n)
	}
	if _, ok := deezerNoneCache.get(deezerCacheKey("Singer", "Song", "", "USXX12345678", 200)); ok {
		t.Error("没问成的不该进查无缓存")
	}
	if got := deezerLastFailureReasonNow(); got != lyricFailureReasonDeezerAuthFailed {
		t.Errorf("失败原因 %q,期望 %s", got, lyricFailureReasonDeezerAuthFailed)
	}
}

// 一个请求传输层失败(断网)后这一轮剩下的请求不再发。
func TestDeezerOfflineStopsRound(t *testing.T) {
	t.Run("ISRC 直取连不上:不再搜", func(t *testing.T) {
		f := withDeezerFake(t, func(c dzCall) (int, string) {
			switch {
			case strings.HasPrefix(c.target, deezerTrackAPI+"/isrc:"):
				return dzDropConnection, ""
			case c.op == "SearchTracks":
				return http.StatusOK, dzSearchResponse(dzHit{"1", "Song", "Singer", "Album", 200, true})
			}
			return 0, ""
		})
		dzAsk("Singer", "Song", 200, "USXX12345678")
		if n := f.count(func(c dzCall) bool { return c.op == "SearchTracks" || c.target == deezerSearchAPI }); n != 0 {
			t.Errorf("断网后不该再搜,搜了 %d 次", n)
		}
	})
	t.Run("GraphQL 搜索连不上:不退公开搜索", func(t *testing.T) {
		f := withDeezerFake(t, func(c dzCall) (int, string) {
			switch {
			case c.op == "SearchTracks":
				return dzDropConnection, ""
			case c.target == deezerSearchAPI:
				return http.StatusOK, `{"data":[]}`
			}
			return 0, ""
		})
		dzAsk("Singer", "Song", 200, "")
		if n := f.count(func(c dzCall) bool { return c.target == deezerSearchAPI }); n != 0 {
			t.Errorf("断网后不该退公开搜索,发了 %d 次", n)
		}
	})
	t.Run("第一名取词连不上:不取下一名", func(t *testing.T) {
		f := withDeezerFake(t, func(c dzCall) (int, string) {
			switch c.op {
			case "SearchTracks":
				return http.StatusOK, dzSearchResponse(dzHit{"1", "Song", "Singer", "Album", 200, true}, dzHit{"2", "Song", "Singer", "Album", 200, true})
			case "SynchronizedTrackLyrics":
				return dzDropConnection, ""
			}
			return 0, ""
		})
		dzAsk("Singer", "Song", 200, "")
		if got := strings.Join(dzFetchedIDs(f), ","); got != "1" {
			t.Errorf("断网后只该取过第 1 名,取了 %s", got)
		}
	})
	t.Run("服务器答了非 200 不算断网", func(t *testing.T) {
		f := withDeezerFake(t, func(c dzCall) (int, string) {
			switch {
			case strings.HasPrefix(c.target, deezerTrackAPI+"/isrc:"):
				return http.StatusBadGateway, ""
			case c.op == "SearchTracks":
				return http.StatusOK, dzSearchResponse(dzHit{"1", "Song", "Singer", "Album", 200, true})
			case c.op == "SynchronizedTrackLyrics":
				return http.StatusOK, dzLyricsResponse(dzSixLines...)
			}
			return 0, ""
		})
		if r := dzAsk("Singer", "Song", 200, "USXX12345678"); r.empty() {
			t.Errorf("ISRC 直取 502 后照样按名字搜到:%+v", f.calls)
		}
	})
	r := &deezerRound{}
	r.note(errors.New("status 502"))
	if r.offline {
		t.Error("非传输层错误不算断网")
	}
	r.note(fmt.Errorf("search: %w", loggedTransportError{errors.New("dial tcp: no such host")}))
	if !r.offline {
		t.Error("传输层错误该记断网")
	}
}

// 401(换了新票还是)/ 403 / 451、公开接口 200 应答里不是「查无」的 error(含配额):算没问成、不缓存、报 deezer_rejected、记进接口
// 熔断;任何一处正常答了(含查无)清掉;「服务忙」(700)不算拒绝。
func TestDeezerRejectedReportsFailure(t *testing.T) {
	syncedHit := dzSearchResponse(dzHit{"1", "Song", "Singer", "Album", 200, true})
	cases := []struct {
		name     string
		isrc     string
		route    func(c dzCall) (int, string)
		rejected bool
	}{
		{"ISRC 直取、两种搜索都 451", "USXX12345678", func(c dzCall) (int, string) {
			if strings.HasPrefix(c.target, deezerTrackAPI+"/isrc:") || c.op == "SearchTracks" || c.target == deezerSearchAPI {
				return http.StatusUnavailableForLegalReasons, ""
			}
			return 0, ""
		}, true},
		{"GraphQL 403、公开搜索配额用完", "", func(c dzCall) (int, string) {
			switch {
			case c.op == "SearchTracks":
				return http.StatusForbidden, ""
			case c.target == deezerSearchAPI:
				return http.StatusOK, `{"error":{"type":"Exception","message":"Quota limit exceeded","code":4}}`
			}
			return 0, ""
		}, true},
		{"取词 401,换了新票还是 401", "", func(c dzCall) (int, string) {
			switch c.op {
			case "SearchTracks":
				return http.StatusOK, syncedHit
			case "SynchronizedTrackLyrics":
				return http.StatusUnauthorized, ""
			}
			return 0, ""
		}, true},
		{"取词两次都说票过期", "", func(c dzCall) (int, string) {
			switch c.op {
			case "SearchTracks":
				return http.StatusOK, syncedHit
			case "SynchronizedTrackLyrics":
				return http.StatusOK, `{"errors":[{"type":"JwtTokenExpiredError"}],"data":{"track":null}}`
			}
			return 0, ""
		}, true},
		{"GraphQL 没问成、公开搜索 403", "", func(c dzCall) (int, string) {
			switch {
			case c.op == "SearchTracks":
				return http.StatusBadGateway, ""
			case c.target == deezerSearchAPI:
				return http.StatusForbidden, ""
			}
			return 0, ""
		}, true},
		{"公开接口参数错误", "", func(c dzCall) (int, string) {
			switch {
			case c.op == "SearchTracks":
				return http.StatusBadGateway, ""
			case c.target == deezerSearchAPI:
				return http.StatusOK, `{"error":{"type":"ParameterException","message":"Wrong parameter","code":500}}`
			}
			return 0, ""
		}, true},
		{"公开接口服务忙不算拒绝", "", func(c dzCall) (int, string) {
			switch {
			case c.op == "SearchTracks":
				return http.StatusBadGateway, ""
			case c.target == deezerSearchAPI:
				return http.StatusOK, `{"error":{"type":"Exception","message":"Service busy","code":700}}`
			}
			return 0, ""
		}, false},
		{"ISRC 查不到不算拒绝", "USXX12345678", func(c dzCall) (int, string) {
			switch {
			case strings.HasPrefix(c.target, deezerTrackAPI+"/isrc:"):
				return http.StatusOK, `{"error":{"type":"DataException","message":"no data","code":800}}`
			case c.op == "SearchTracks":
				return http.StatusOK, dzEmptySearch
			}
			return 0, ""
		}, false},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			withDeezerFake(t, c.route)
			r := dzAsk("Singer", "Song", 200, c.isrc)
			got := deezerLastFailureReasonNow() == lyricFailureReasonDeezerRejected
			if got != c.rejected {
				t.Fatalf("报 deezer_rejected=%v,期望 %v(原因 %q)", got, c.rejected, deezerLastFailureReasonNow())
			}
			if (deezerProvider{}).DiagnosedFailure() != deezerLastFailureReasonNow() {
				t.Error("诊断接口该交同一个原因")
			}
			if !c.rejected {
				return
			}
			if !r.empty() {
				t.Errorf("被拒的这一轮不该有词:%+v", r)
			}
			if _, ok := deezerNoneCache.get(deezerCacheKey("Singer", "Song", "", c.isrc, 200)); ok {
				t.Error("被拒算没问成,不该进查无缓存")
			}
			if (deezerProvider{}).QueryIndependentFailure() != lyricFailureReasonDeezerRejected {
				t.Error("被拒跟歌手写法无关,别名重查该跳过")
			}
		})
	}

	t.Run("正常答了清掉", func(t *testing.T) {
		for _, c := range []struct {
			name  string
			isrc  string
			route func(c dzCall) (int, string)
		}{
			{"GraphQL 搜索答了", "", func(c dzCall) (int, string) {
				if c.op == "SearchTracks" {
					return http.StatusOK, dzEmptySearch
				}
				return 0, ""
			}},
			{"公开搜索答了", "", func(c dzCall) (int, string) {
				switch {
				case c.op == "SearchTracks":
					return http.StatusBadGateway, ""
				case c.target == deezerSearchAPI:
					return http.StatusOK, `{"data":[]}`
				}
				return 0, ""
			}},
			{"ISRC 查不到", "USXX12345678", func(c dzCall) (int, string) {
				switch {
				case strings.HasPrefix(c.target, deezerTrackAPI+"/isrc:"):
					return http.StatusOK, `{"error":{"code":800}}`
				case c.op == "SearchTracks":
					return http.StatusBadGateway, ""
				}
				return 0, ""
			}},
		} {
			withDeezerFake(t, c.route)
			deezerSetLastFailureReason(lyricFailureReasonDeezerRejected)
			dzAsk("Singer", c.name, 200, c.isrc)
			if got := deezerLastFailureReasonNow(); got != "" {
				t.Errorf("%s:原因该清掉,还是 %q", c.name, got)
			}
		}
	})

	t.Run("连着被拒的地址停发", func(t *testing.T) {
		f := withDeezerFake(t, func(c dzCall) (int, string) {
			switch {
			case strings.HasPrefix(c.target, deezerTrackAPI+"/isrc:"):
				return http.StatusForbidden, ""
			case c.op == "SearchTracks":
				return http.StatusOK, dzEmptySearch
			}
			return 0, ""
		})
		for i := 0; i < endpointTripAfter+2; i++ {
			deezerLyric(context.Background(), "Singer", fmt.Sprintf("Song %d", i), "", 200, "USXX12345678")
		}
		if n := f.count(func(c dzCall) bool { return strings.HasPrefix(c.target, deezerTrackAPI+"/isrc:") }); n != endpointTripAfter {
			t.Errorf("连着被拒 %d 次后该停发,发了 %d 次", endpointTripAfter, n)
		}
	})

	t.Run("换票成功不清别的原因", func(t *testing.T) {
		withDeezerFake(t, func(c dzCall) (int, string) {
			if c.op == "SearchTracks" {
				return http.StatusBadGateway, ""
			}
			if c.target == deezerSearchAPI {
				return http.StatusBadGateway, ""
			}
			return 0, ""
		})
		deezerSetLastFailureReason(lyricFailureReasonDeezerRejected)
		dzAsk("Singer", "Song", 200, "")
		if got := deezerLastFailureReasonNow(); got != lyricFailureReasonDeezerRejected {
			t.Errorf("换到票只清换票失败,deezer_rejected 该留着:%q", got)
		}
	})
}

// GraphQL 搜索答了 200、data 对不上形状:报 deezer_endpoint_changed、退公开搜索,不进接口熔断、不让别名重查跳过;之后搜索正常答了清掉。
func TestDeezerEndpointChanged(t *testing.T) {
	bad := `{"errors":[{"message":"Cannot query field \"tracks\" on type \"SearchResults\"","extensions":{"code":"GRAPHQL_VALIDATION_FAILED"}}],"data":null}`
	reply := bad
	f := withDeezerFake(t, func(c dzCall) (int, string) {
		switch {
		case c.op == "SearchTracks":
			return http.StatusOK, reply
		case c.target == deezerSearchAPI:
			return http.StatusOK, `{"data":[{"id":7,"title":"Song","duration":200,"artist":{"name":"Singer"},"album":{"title":"Album"}}]}`
		case c.op == "SynchronizedTrackLyrics":
			return http.StatusOK, dzLyricsResponse(dzSixLines...)
		}
		return 0, ""
	})
	for i := 0; i < endpointTripAfter+1; i++ {
		if r := deezerLyric(context.Background(), "Singer", "Song", fmt.Sprintf("Album %d", i), 200, ""); r.empty() {
			t.Error("退公开搜索照样取得到词")
		}
	}
	if got := deezerLastFailureReasonNow(); got != lyricFailureReasonDeezerEndpointChanged {
		t.Fatalf("失败原因 %q,期望 %s", got, lyricFailureReasonDeezerEndpointChanged)
	}
	if got := (deezerProvider{}).QueryIndependentFailure(); got != "" {
		t.Errorf("搜索接口变形时别名重查照问(公开搜索还在),QueryIndependentFailure=%q", got)
	}
	if n := f.count(func(c dzCall) bool { return c.op == "SynchronizedTrackLyrics" }); n != endpointTripAfter+1 {
		t.Errorf("取词走同一个地址,不该被搜索变形连累停发:取了 %d 次", n)
	}
	reply = dzEmptySearch
	dzAsk("Singer", "Another", 200, "")
	if got := deezerLastFailureReasonNow(); got != "" {
		t.Errorf("搜索正常答了该清掉,还是 %q", got)
	}
}

// 歌手写法对不上时:只差分隔符 / 中英连写的照认;同名、专辑对得上、时长 1% 以内的也认,分数排在歌手对得上的后面。
func TestDeezerCandidateScoreArtistFallbacks(t *testing.T) {
	track := func(artist, album string, duration int) deezerTrack {
		return deezerTrackFromJSON(t, fmt.Sprintf(`{"id":1,"title":"光年之外","duration":%d,"artist":{"name":%q},"album":{"title":%q}}`, duration, artist, album))
	}
	direct := deezerCandidateScore(track("邓紫棋", "光年之外", 235), "邓紫棋", "光年之外", "光年之外", 235)
	cases := []struct {
		name         string
		t            deezerTrack
		album, local string
		dur          float64
		want         bool
	}{
		{"中英连写", track("G.E.M.邓紫棋", "Other", 235), "光年之外", "邓紫棋", 235, true},
		{"三角:同名、专辑对上、时长 1% 内", track("Gloria Tang", "Love Songs", 235), "Love Songs", "邓紫棋", 236, true},
		{"三角:专辑对不上", track("Gloria Tang", "Another", 235), "Love Songs", "邓紫棋", 236, false},
		{"三角:时长差过 1%", track("Gloria Tang", "Love Songs", 235), "Love Songs", "邓紫棋", 240, false},
		{"三角:不知道本地时长", track("Gloria Tang", "Love Songs", 235), "Love Songs", "邓紫棋", 0, false},
	}
	for _, c := range cases {
		s := deezerCandidateScore(c.t, c.local, "光年之外", c.album, c.dur)
		if (s >= 0) != c.want {
			t.Errorf("%s:分数 %d,期望收=%v", c.name, s, c.want)
		}
		same := c.t
		same.Artist.Name = c.local
		if same := deezerCandidateScore(same, c.local, "光年之外", c.album, c.dur); c.want && strings.HasPrefix(c.name, "三角") && s >= same {
			t.Errorf("%s:三角收下的 %d 该排在同样条件下歌手对得上的 %d 后面", c.name, s, same)
		}
		if c.want && c.name == "中英连写" && s != direct {
			t.Errorf("中英连写算歌手对得上,分数 %d 该等于 %d", s, direct)
		}
	}
}
