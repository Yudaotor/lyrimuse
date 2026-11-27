package main

import (
	"encoding/json"
	"io"
	"net/http"
	neturl "net/url"
	"sync"
)

// ---- VIBE 的拒绝与接口变形 ----
//
// 搜索或取词回 401 / 403 / 451,或 200 却是空应答体:服务器拒绝回答,算没问成、记进接口熔断,失败原因置 vibe_rejected。取词的
// 403 只有应答体是 NO_PERMISSON(19 禁要成人认证)时算答了没有,网关、WAF 回的 403 照样是拒绝。答了 200 却解不开、或不是认识的
// 形状(搜索的 result 里既没有 tracks 也没有 trackTotalCount,取词没有 lyric)报 vibe_endpoint_changed,不进熔断。任何一次正常答了
// (含查无、取词 404、19 禁)清掉。见 09 章决策 481。

// vibeAdultAPIStatus:19 禁曲目取词时 403 应答体里的 apiStatusCode(原样拼写)。
const vibeAdultAPIStatus = "NO_PERMISSON"

// vibeRejectedStatus:服务器拒绝回答的状态码(没授权、被挡、按法律或地区不给)。
func vibeRejectedStatus(status int) bool {
	return status == http.StatusUnauthorized || status == http.StatusForbidden || status == http.StatusUnavailableForLegalReasons
}

// vibeAPIStatusCode:非 200 应答体里的 `response.message.apiStatusCode`,不是这个形状时是空串。
func vibeAPIStatusCode(body io.Reader) string {
	var out struct {
		Response struct {
			Message struct {
				APIStatusCode string `json:"apiStatusCode"`
			} `json:"message"`
		} `json:"response"`
	}
	if err := json.NewDecoder(io.LimitReader(body, 64<<10)).Decode(&out); err != nil {
		return ""
	}
	return out.Response.Message.APIStatusCode
}

var (
	vibeLastFailureMu sync.Mutex
	vibeLastFailure   string
)

// vibeReportRejected:某个接口拒绝回答。
func vibeReportRejected(u *neturl.URL) {
	reportEndpointRejected(u)
	vibeSetLastFailure(lyricFailureReasonVibeRejected)
}

// vibeReportAccepted:某个接口正常答了(含查无、取词 404、19 禁)。清掉接口熔断的拒绝计数和失败原因。
func vibeReportAccepted(u *neturl.URL) {
	reportEndpointAccepted(u)
	vibeSetLastFailure("")
}

func vibeSetLastFailure(reason string) {
	vibeLastFailureMu.Lock()
	vibeLastFailure = reason
	vibeLastFailureMu.Unlock()
}

func vibeLastFailureNow() string {
	vibeLastFailureMu.Lock()
	defer vibeLastFailureMu.Unlock()
	return vibeLastFailure
}

// DiagnosedFailure / QueryIndependentFailure:被拒、应答变了形状,换个歌手写法照样问不成,补查轮不再问它。
func (p vibeProvider) DiagnosedFailure() string        { return vibeLastFailureNow() }
func (p vibeProvider) QueryIndependentFailure() string { return vibeLastFailureNow() }
