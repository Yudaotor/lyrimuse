package main

import (
	"bytes"
	"errors"
	"net/http"
	neturl "net/url"
	"sync"
)

// ---- Better Lyrics 的拒绝与接口变形 ----
//
// 回 403 / 451,或 200 却是空应答体、网页(网关页、人机验证页):服务器拒绝回答,算没问成、记进接口熔断,失败原因置
// betterlyrics_rejected。答了 200、不是网页,却解不开或没有 ttml 报 betterlyrics_endpoint_changed,不进熔断、不进答复缓存。
// 任何一次正常答了(含答了没有)清掉。401 是没缓存(不带 key 不给现查),算答了没有、不算被拒:不带 key 收紧到连缓存都不给时,
// 401 跟没缓存分不开,靠歌词源统计的命中率报警(09 章决策 516)。

var (
	// errBetterLyricsRejected:答了 200,应答体却是网页。
	errBetterLyricsRejected = errors.New("betterlyrics: answered with a web page")
	// errBetterLyricsEndpointChanged:答了 200,应答却解不开、或没有 ttml。
	errBetterLyricsEndpointChanged = errors.New("betterlyrics: unrecognized answer")
)

// betterLyricsRejectedStatus:服务器拒绝回答的状态码(被挡、按法律或地区不给)。
func betterLyricsRejectedStatus(status int) bool {
	return status == http.StatusForbidden || status == http.StatusUnavailableForLegalReasons
}

// betterLyricsLooksLikeWebPage:200 应答体是网页。接口只回 JSON,不以「<」开头。
func betterLyricsLooksLikeWebPage(raw []byte) bool {
	return bytes.HasPrefix(bytes.TrimSpace(raw), []byte("<"))
}

var (
	betterLyricsLastFailureMu sync.Mutex
	betterLyricsLastFailure   string
)

// betterLyricsReportRejected:接口拒绝回答。
func betterLyricsReportRejected(u *neturl.URL) {
	reportEndpointRejected(u)
	betterLyricsSetLastFailure(lyricFailureReasonBetterLyricsRejected)
}

// betterLyricsReportAccepted:接口正常答了(含答了没有)。清掉接口熔断的拒绝计数和失败原因。
func betterLyricsReportAccepted(u *neturl.URL) {
	reportEndpointAccepted(u)
	betterLyricsSetLastFailure("")
}

func betterLyricsSetLastFailure(reason string) {
	betterLyricsLastFailureMu.Lock()
	betterLyricsLastFailure = reason
	betterLyricsLastFailureMu.Unlock()
}

// betterLyricsLastFailureNow 供 search-lyrics / test-lyric-sources 用:本进程里最近一次认出的失败原因。正常答一次就清掉。
func betterLyricsLastFailureNow() string {
	betterLyricsLastFailureMu.Lock()
	defer betterLyricsLastFailureMu.Unlock()
	return betterLyricsLastFailure
}

// DiagnosedFailure / QueryIndependentFailure:被拒、应答变了形状,换个歌手写法照样问不成,补查轮不再问它。
func (p betterLyricsProvider) DiagnosedFailure() string        { return betterLyricsLastFailureNow() }
func (p betterLyricsProvider) QueryIndependentFailure() string { return betterLyricsLastFailureNow() }
