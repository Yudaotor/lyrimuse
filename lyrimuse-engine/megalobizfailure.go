package main

import (
	"bytes"
	"errors"
	"net/http"
	neturl "net/url"
	"sync"
)

// ---- Megalobiz 的拒绝与接口变形 ----
//
// 搜索或取词回 401 / 403 / 451,或 200 却是空应答体、网页(Cloudflare 人机验证页、网关页):服务器拒绝回答,算没问成、记进接口熔断,
// 失败原因置 megalobiz_rejected。答了 200、不是网页,却解不开或不是认识的形状(搜索没有 results,取词既没有 lines 也没有 lrc)报
// megalobiz_endpoint_changed,不进熔断、不进答复缓存。任何一次正常答了(含查无)清掉。不带 key 时不该出现 401,一并算被拒。404(没有
// 这份词)、400(参数不合它的意)照旧是答了没有;429 走歌词源熔断和每日额度那条路。见 09 章决策 487。

var (
	// errMegalobizRejected:答了 200,应答体却是网页。
	errMegalobizRejected = errors.New("megalobiz: answered with a web page")
	// errMegalobizEndpointChanged:答了 200,应答却解不开、或不是认识的形状。
	errMegalobizEndpointChanged = errors.New("megalobiz: unrecognized answer")
)

// megalobizRejectedStatus:服务器拒绝回答的状态码(没授权、被挡、按法律或地区不给)。
func megalobizRejectedStatus(status int) bool {
	return status == http.StatusUnauthorized || status == http.StatusForbidden || status == http.StatusUnavailableForLegalReasons
}

// megalobizLooksLikeWebPage:200 应答体是网页。接口只回 JSON,不以「<」开头。
func megalobizLooksLikeWebPage(raw []byte) bool {
	return bytes.HasPrefix(bytes.TrimSpace(raw), []byte("<"))
}

var (
	megalobizLastFailureMu sync.Mutex
	megalobizLastFailure   string
)

// megalobizReportRejected:某个接口拒绝回答。
func megalobizReportRejected(u *neturl.URL) {
	reportEndpointRejected(u)
	megalobizSetLastFailure(lyricFailureReasonMegalobizRejected)
}

// megalobizReportAccepted:某个接口正常答了(含查无)。清掉接口熔断的拒绝计数和失败原因。
func megalobizReportAccepted(u *neturl.URL) {
	reportEndpointAccepted(u)
	megalobizSetLastFailure("")
}

func megalobizSetLastFailure(reason string) {
	megalobizLastFailureMu.Lock()
	megalobizLastFailure = reason
	megalobizLastFailureMu.Unlock()
}

// megalobizLastFailureNow 供 search-lyrics / test-lyric-sources 用:本进程里最近一次认出的失败原因(megalobiz_rejected、
// megalobiz_endpoint_changed)。正常答一次就清掉。
func megalobizLastFailureNow() string {
	megalobizLastFailureMu.Lock()
	defer megalobizLastFailureMu.Unlock()
	return megalobizLastFailure
}

// DiagnosedFailure / QueryIndependentFailure:被拒、应答变了形状,换个歌手写法照样问不成,补查轮不再问它。
func (p megalobizProvider) DiagnosedFailure() string        { return megalobizLastFailureNow() }
func (p megalobizProvider) QueryIndependentFailure() string { return megalobizLastFailureNow() }
