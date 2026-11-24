package main

import (
	"net/http"
	"strconv"
	"strings"
	"testing"
)

// 网页接口回拒绝码:失败原因记成 qq_rejected,经 FailureDiagnoser 交出去;之后任何一个接口正常答了就清掉。
func TestQQRejectionCodeSetsFailureReason(t *testing.T) {
	resetQQParityState(t)
	reject := true
	withQQFake(t, func(target string) (int, string) {
		if strings.HasSuffix(target, "/soso/fcgi-bin/client_search_cp") {
			if reject {
				return http.StatusOK, `{"code":2001,"data":{}}`
			}
			return http.StatusOK, `{"code":0,"data":{"song":{"list":[]}}}`
		}
		return http.StatusNotFound, ""
	})
	qqClientSearch(qqRoundCtx(), "晴天")
	if got := (qqProvider{}).DiagnosedFailure(); got != lyricFailureReasonQQRejected {
		t.Fatalf("拒绝码该报 qq_rejected,报了 %q", got)
	}
	reject = false
	qqClientSearch(qqRoundCtx(), "七里香")
	if got := (qqProvider{}).DiagnosedFailure(); got != "" {
		t.Fatalf("正常答了就清掉,还剩 %q", got)
	}
}

// 网关的业务码:查无(request.code 404)算答了、不计拒绝;别的非 0 码计进接口熔断,连着满 endpointTripAfter 次停发这个主机,
// 失败原因记成 qq_rejected。
func TestQQMusicuBusinessCodesFeedEndpointBreaker(t *testing.T) {
	resetQQParityState(t)
	code := 404
	f := withQQFake(t, func(target string) (int, string) {
		if strings.Contains(target, "/musicu:") {
			return http.StatusOK, `{"code":0,"request":{"code":` + strconv.Itoa(code) + `,"data":{}}}`
		}
		return http.StatusNotFound, ""
	})
	for i := 0; i < endpointTripAfter+2; i++ {
		if _, err := qqMusicuPost(qqRoundCtx(), "get_song_detail_yqq", "music.pf_song_detail_svr", map[string]any{}, qqCommBase); err == nil {
			t.Fatal("查无该交业务错误")
		}
	}
	if n := f.count("u.y.qq.com/musicu:get_song_detail_yqq"); n != endpointTripAfter+2 {
		t.Fatalf("查无不算拒绝,每次都该问首选主机,问了 %d 次", n)
	}
	if got := qqLastFailureReasonNow(); got != "" {
		t.Fatalf("查无不报失败原因:%q", got)
	}
	code = 1000
	for i := 0; i < endpointTripAfter+2; i++ {
		_, _ = qqMusicuPost(qqRoundCtx(), "GetPlayLyricInfo", "music.musichallSong.PlayLyricInfo", map[string]any{}, qqCommBase)
	}
	if n := f.count("u.y.qq.com/musicu:GetPlayLyricInfo"); n != endpointTripAfter {
		t.Fatalf("连着被拒 %d 次后首选主机该停发,问了 %d 次", endpointTripAfter, n)
	}
	if n := f.count("u6.y.qq.com/musicu:GetPlayLyricInfo"); n != 2 {
		t.Fatalf("首选主机停发后换下一个主机,问了 %d 次", n)
	}
	if got := qqLastFailureReasonNow(); got != lyricFailureReasonQQRejected {
		t.Fatalf("拒绝码该报 qq_rejected,报了 %q", got)
	}
}
