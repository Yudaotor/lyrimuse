package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	neturl "net/url"
)

// ---- Deezer 的拒绝 ----
//
// 公开搜索、ISRC 直取(api.deezer.com)和 GraphQL(pipe.deezer.com)回 401 / 403 / 451(pipe 的 401 先清票重换一次,换了新票
// 还是 401 才算;票过期的 GraphQL 错误同样),或公开接口回 200 + error 而不是「查无」(code 800),都算服务器拒绝回答:算没问成
// (这一份不进缓存)、记进接口熔断(连着几次就停发那个地址),失败原因置 deezer_rejected;任何一处正常答了(含查无)就清掉。
// 配额用完(code 4)也是这样记:出站闸的限流窗口只给非歌词源的主机用。同酷我的 kuwoReportRejected,见 09 章决策 457。

// errDeezerRejected:服务器拒绝回答。算没问成。
var errDeezerRejected = errors.New("deezer: rejected")

const (
	// deezerAPIErrorNotFound:公开接口「查无」(DataException,实测 /track/isrc: 查不到的号)。
	deezerAPIErrorNotFound = 800
	// deezerAPIErrorBusy:公开接口「服务忙」,同 5xx,不算拒绝。
	deezerAPIErrorBusy = 700
)

// deezerRejectedStatus:服务器拒绝回答的状态码(没授权、被挡、按法律或地区不给)。
func deezerRejectedStatus(status int) bool {
	return status == http.StatusUnauthorized || status == http.StatusForbidden || status == http.StatusUnavailableForLegalReasons
}

// deezerReportRejected:Deezer 某个接口拒绝回答。
func deezerReportRejected(u *neturl.URL) {
	reportEndpointRejected(u)
	deezerSetLastFailureReason(lyricFailureReasonDeezerRejected)
}

// deezerReportAccepted:Deezer 某个接口正常答了(含查无)。清掉接口熔断的拒绝计数和 deezer_rejected。
func deezerReportAccepted(u *neturl.URL) {
	reportEndpointAccepted(u)
	deezerClearLastFailure(lyricFailureReasonDeezerRejected)
}

// deezerCheckStatus:公开接口的应答状态不是 200 时交错误;拒绝码(deezerRejectedStatus)另按 deezerReportRejected 记。
func deezerCheckStatus(req *http.Request, resp *http.Response) error {
	if deezerRejectedStatus(resp.StatusCode) {
		deezerReportRejected(req.URL)
		return fmt.Errorf("status %d: %w", resp.StatusCode, errDeezerRejected)
	}
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("status %d", resp.StatusCode)
	}
	return nil
}

// deezerCheckAPIError 看公开接口 200 应答里的 error 字段(deezerHasError):没有 error 或是「查无」(notFound)时记正常答了;
// 「服务忙」交错误不记拒绝;别的(配额、参数、权限)记 deezerReportRejected 并交错误。
func deezerCheckAPIError(req *http.Request, raw json.RawMessage) (notFound bool, err error) {
	if !deezerHasError(raw) {
		deezerReportAccepted(req.URL)
		return false, nil
	}
	var e struct {
		Code int `json:"code"`
	}
	_ = json.Unmarshal(raw, &e)
	switch e.Code {
	case deezerAPIErrorNotFound:
		deezerReportAccepted(req.URL)
		return true, nil
	case deezerAPIErrorBusy:
		return false, fmt.Errorf("api error %d", e.Code)
	}
	deezerReportRejected(req.URL)
	return false, fmt.Errorf("api error %d: %w", e.Code, errDeezerRejected)
}
