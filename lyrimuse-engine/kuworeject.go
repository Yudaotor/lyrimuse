package main

import (
	"errors"
	"fmt"
	"net/http"
	neturl "net/url"
	"sync"
)

// ---- 酷我的拒绝 ----
//
// 搜索、网页端取词、mlyric 三个接口回 401 / 403 / 451,或 getlyric 回 200 而应答体的 code 不是 200(决策 275),都算服务器拒绝回答:
// 算没问成(换下一个主机,这一份不进缓存)、记进接口熔断(连着几次就停发那个主机),失败原因置 kuwo_rejected;任何一个接口正常答了
// (含查无)就清掉。同酷狗的 kugouReportRejected。见 09 章决策 440。

// errKuwoRejected:服务器拒绝回答。算没问成。
var errKuwoRejected = errors.New("kuwo: rejected")

// kuwoRejectedStatus:服务器拒绝回答的状态码(没授权、被挡、按法律或地区不给)。
func kuwoRejectedStatus(status int) bool {
	return status == http.StatusUnauthorized || status == http.StatusForbidden || status == http.StatusUnavailableForLegalReasons
}

var (
	kuwoLastFailureMu sync.Mutex
	// kuwoLastFailure:这个进程里酷我最近一次认出来的专属失败原因(稳定代码,见 lyricsourcefailure.go),给 kuwoProvider.DiagnosedFailure。
	kuwoLastFailure string
)

func kuwoSetLastFailure(reason string) {
	kuwoLastFailureMu.Lock()
	kuwoLastFailure = reason
	kuwoLastFailureMu.Unlock()
}

func kuwoLastFailureNow() string {
	kuwoLastFailureMu.Lock()
	defer kuwoLastFailureMu.Unlock()
	return kuwoLastFailure
}

// kuwoReportRejected:酷我某个接口拒绝回答。
func kuwoReportRejected(u *neturl.URL) {
	reportEndpointRejected(u)
	kuwoSetLastFailure(lyricFailureReasonKuwoRejected)
}

// kuwoReportAccepted:酷我某个接口正常答了(含查无)。清掉接口熔断的拒绝计数和 kuwo_rejected。
func kuwoReportAccepted(u *neturl.URL) {
	reportEndpointAccepted(u)
	kuwoSetLastFailure("")
}

// kuwoCheckStatus:应答状态不是 200 时交错误;拒绝码(kuwoRejectedStatus)另按 kuwoReportRejected 记。
func kuwoCheckStatus(req *http.Request, resp *http.Response) error {
	if kuwoRejectedStatus(resp.StatusCode) {
		kuwoReportRejected(req.URL)
		return fmt.Errorf("status %d: %w", resp.StatusCode, errKuwoRejected)
	}
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("status %d", resp.StatusCode)
	}
	return nil
}
