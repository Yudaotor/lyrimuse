package main

import (
	"bytes"
	"errors"
	"net/http"
	neturl "net/url"
	"sync"
)

// ---- Unison 的拒绝与接口变形 ----
//
// 回 401 / 403 / 451,或 200 却是空应答体、网页(网关页、人机验证页):服务器拒绝回答,算没问成、记进接口熔断,失败原因置
// unison_rejected。答了 200、不是网页,却解不开或没有要的字段报 unison_endpoint_changed,不进熔断、不进答复缓存。
// 任何一次正常答了(含答了没有)清掉。

var (
	// errUnisonRejected:答了 200,应答体却是网页。
	errUnisonRejected = errors.New("unison: answered with a web page")
	// errUnisonEndpointChanged:答了 200,应答却解不开、或缺了必有的字段。
	errUnisonEndpointChanged = errors.New("unison: unrecognized answer")
)

// unisonRejectedStatus:服务器拒绝回答的状态码。公开只读接口不要凭证,401 也是被拒。
func unisonRejectedStatus(status int) bool {
	return status == http.StatusUnauthorized || status == http.StatusForbidden || status == http.StatusUnavailableForLegalReasons
}

// unisonLooksLikeWebPage:200 应答体是网页。接口只回 JSON,不以「<」开头。
func unisonLooksLikeWebPage(raw []byte) bool {
	return bytes.HasPrefix(bytes.TrimSpace(raw), []byte("<"))
}

var (
	unisonLastFailureMu sync.Mutex
	unisonLastFailure   string
)

func unisonReportRejected(u *neturl.URL) {
	reportEndpointRejected(u)
	unisonSetLastFailure(lyricFailureReasonUnisonRejected)
}

func unisonReportAccepted(u *neturl.URL) {
	reportEndpointAccepted(u)
	unisonSetLastFailure("")
}

func unisonSetLastFailure(reason string) {
	unisonLastFailureMu.Lock()
	unisonLastFailure = reason
	unisonLastFailureMu.Unlock()
}

// unisonLastFailureNow 供 search-lyrics / test-lyric-sources 用:本进程里最近一次认出的失败原因。正常答一次就清掉。
func unisonLastFailureNow() string {
	unisonLastFailureMu.Lock()
	defer unisonLastFailureMu.Unlock()
	return unisonLastFailure
}

// DiagnosedFailure / QueryIndependentFailure:被拒、应答变了形状,换个歌手写法照样问不成,补查轮不再问它。
func (p unisonProvider) DiagnosedFailure() string        { return unisonLastFailureNow() }
func (p unisonProvider) QueryIndependentFailure() string { return unisonLastFailureNow() }
