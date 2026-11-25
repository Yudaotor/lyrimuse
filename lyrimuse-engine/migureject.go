package main

import (
	"errors"
	"fmt"
	"net/http"
	neturl "net/url"
	"sync"
)

// ---- 咪咕的拒绝 ----
//
// 搜索(search_all.do)、备用搜索(jadeite)、歌词文件(lrc / trc / mrc)回 401 / 403 / 451,或两个搜索的应答体 code 不是 000000,都算
// 服务器拒绝回答:算没问成(换下一个主机,这一份不进缓存)、记进接口熔断(连着几次就停发那个主机),失败原因置 migu_rejected;任何
// 一处正常答了(含查无)就清掉。同酷我的 kuwoReportRejected。见 09 章决策 455。

// errMiguRejected:服务器拒绝回答。算没问成。
var errMiguRejected = errors.New("migu: rejected")

var (
	miguLastFailureMu sync.Mutex
	// miguLastFailure:这个进程里咪咕最近一次认出来的专属失败原因(稳定代码,见 lyricsourcefailure.go),给 miguProvider.DiagnosedFailure。
	miguLastFailure string
)

func miguSetLastFailure(reason string) {
	miguLastFailureMu.Lock()
	miguLastFailure = reason
	miguLastFailureMu.Unlock()
}

func miguLastFailureNow() string {
	miguLastFailureMu.Lock()
	defer miguLastFailureMu.Unlock()
	return miguLastFailure
}

// miguReportRejected:咪咕某个接口拒绝回答。
func miguReportRejected(u *neturl.URL) {
	reportEndpointRejected(u)
	miguSetLastFailure(lyricFailureReasonMiguRejected)
}

// miguReportAccepted:咪咕某个接口正常答了(含查无)。清掉接口熔断的拒绝计数和 migu_rejected。
func miguReportAccepted(u *neturl.URL) {
	reportEndpointAccepted(u)
	miguSetLastFailure("")
}

// miguRejectedStatus:服务器拒绝回答的状态码(没授权、被挡、按法律或地区不给)。
func miguRejectedStatus(status int) bool {
	return status == http.StatusUnauthorized || status == http.StatusForbidden || status == http.StatusUnavailableForLegalReasons
}

// miguCheckStatus:应答状态不是 200 时交错误;拒绝码(miguRejectedStatus)另按 miguReportRejected 记。
func miguCheckStatus(req *http.Request, resp *http.Response) error {
	if miguRejectedStatus(resp.StatusCode) {
		miguReportRejected(req.URL)
		return fmt.Errorf("status %d: %w", resp.StatusCode, errMiguRejected)
	}
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("status %d", resp.StatusCode)
	}
	return nil
}
