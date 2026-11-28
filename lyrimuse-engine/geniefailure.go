package main

import (
	"bytes"
	"errors"
	"net/http"
	neturl "net/url"
	"sync"
)

// ---- Genie 的拒绝与接口变形 ----
//
// 搜索或取词回 401 / 403 / 451,或 200 却是空应答体、网页(网关、地区限制页):服务器拒绝回答,算没问成、记进接口熔断,失败原因
// 置 genie_rejected。答了 200、不是网页,却解不开或不是认识的形状(搜索的 searchResult.result 里没有 songs,或 songs 里既没有 items
// 也没有 total;取词不是「NOT FOUND LYRICS」也不是 GenieCallback 包着的对照表)报 genie_endpoint_changed,不进熔断。任何一次正常答了
// (含查无、取词答了没有同步歌词)清掉。取词接口对不存在的曲目 ID 回 500 + nginx 错误页,算没问成、照 5xx 计,不报被拒。19 禁曲目
// 照样取得到词,取词的 403 不另认。见 09 章决策 485。

var (
	// errGenieRejected:答了 200,应答体却是网页。
	errGenieRejected = errors.New("genie: answered with a web page")
	// errGenieEndpointChanged:答了 200,应答却解不开、或不是认识的形状。
	errGenieEndpointChanged = errors.New("genie: unrecognized answer")
)

// genieRejectedStatus:服务器拒绝回答的状态码(没授权、被挡、按法律或地区不给)。
func genieRejectedStatus(status int) bool {
	return status == http.StatusUnauthorized || status == http.StatusForbidden || status == http.StatusUnavailableForLegalReasons
}

// genieLooksLikeWebPage:200 应答体是网页。搜索回 JSON、取词回 JSONP 或「NOT FOUND LYRICS」,都不以「<」开头。
func genieLooksLikeWebPage(raw []byte) bool {
	return bytes.HasPrefix(bytes.TrimSpace(raw), []byte("<"))
}

// genieHostRefused:这个错是接口整体不答(被拒、空应答体、网页、换了形状),同一轮再问下一条也一样。
func genieHostRefused(err error) bool {
	var se genieStatusError
	return errors.As(err, &se) && genieRejectedStatus(int(se)) || errors.Is(err, errGenieRejected) ||
		errors.Is(err, errLyricSourceEmptyAnswer) || errors.Is(err, errGenieEndpointChanged)
}

var (
	genieLastFailureMu sync.Mutex
	genieLastFailure   string
)

// genieReportRejected:某个接口拒绝回答。
func genieReportRejected(u *neturl.URL) {
	reportEndpointRejected(u)
	genieSetLastFailure(lyricFailureReasonGenieRejected)
}

// genieReportAccepted:某个接口正常答了(含查无、取词答了没有同步歌词)。清掉接口熔断的拒绝计数和失败原因。
func genieReportAccepted(u *neturl.URL) {
	reportEndpointAccepted(u)
	genieSetLastFailure("")
}

func genieSetLastFailure(reason string) {
	genieLastFailureMu.Lock()
	genieLastFailure = reason
	genieLastFailureMu.Unlock()
}

// genieLastFailureNow 供 search-lyrics / test-lyric-sources 用:本进程里最近一次认出的失败原因(genie_rejected、
// genie_endpoint_changed)。正常答一次就清掉。
func genieLastFailureNow() string {
	genieLastFailureMu.Lock()
	defer genieLastFailureMu.Unlock()
	return genieLastFailure
}

// DiagnosedFailure / QueryIndependentFailure:被拒、应答变了形状,换个歌手写法照样问不成,补查轮不再问它。
func (p genieProvider) DiagnosedFailure() string        { return genieLastFailureNow() }
func (p genieProvider) QueryIndependentFailure() string { return genieLastFailureNow() }
