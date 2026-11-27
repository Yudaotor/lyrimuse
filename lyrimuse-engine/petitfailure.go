package main

import (
	"net/http"
	neturl "net/url"
	"sync"
)

// ---- PetitLyrics 的拒绝与接口变形 ----
//
// 主机回 401 / 403 / 451,或答了 200、status 却是别的错误码(不是成功、不是 clientAppId 被作废):服务器拒绝回答,算没问成、
// 记进接口熔断,失败原因置 petitlyrics_rejected。clientAppId 被作废(petitStatusUnknownClient)也记进那台主机的接口熔断
// (换下一组接着问);三组在同一次请求里都被作废时报 petitlyrics_endpoint_changed。答了 200 却不是我们认识的形状(解不开、
// 没有 status)同样报 petitlyrics_endpoint_changed,不进熔断。任何一次正常答了(含查无)清掉。见 09 章决策 477。

// petitRejectedStatus:服务器拒绝回答的状态码(没授权、被挡、按法律或地区不给)。
func petitRejectedStatus(status int) bool {
	return status == http.StatusUnauthorized || status == http.StatusForbidden || status == http.StatusUnavailableForLegalReasons
}

var (
	petitLastFailureMu sync.Mutex
	petitLastFailure   string
)

// petitReportRejected:某台主机拒绝回答。
func petitReportRejected(u *neturl.URL) {
	reportEndpointRejected(u)
	petitSetLastFailure(lyricFailureReasonPetitLyricsRejected)
}

// petitReportAccepted:某台主机正常答了(status 成功,含查无)。清掉接口熔断的拒绝计数和失败原因。
func petitReportAccepted(u *neturl.URL) {
	reportEndpointAccepted(u)
	petitSetLastFailure("")
}

func petitSetLastFailure(reason string) {
	petitLastFailureMu.Lock()
	petitLastFailure = reason
	petitLastFailureMu.Unlock()
}

func petitLastFailureNow() string {
	petitLastFailureMu.Lock()
	defer petitLastFailureMu.Unlock()
	return petitLastFailure
}

// DiagnosedFailure / QueryIndependentFailure:被拒、借来的编号全被作废、应答变了形状,换个歌手写法照样问不成,补查轮不再问它。
func (p petitProvider) DiagnosedFailure() string        { return petitLastFailureNow() }
func (p petitProvider) QueryIndependentFailure() string { return petitLastFailureNow() }
