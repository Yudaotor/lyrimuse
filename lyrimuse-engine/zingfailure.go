package main

import (
	"errors"
	"net/http"
	neturl "net/url"
)

// ---- Zing MP3 的拒绝与接口变形 ----
//
// 接口回 401 / 403 / 451,或答了 200 却是空应答体、不是 JSON(网关、地区限制页),或 err 是别的非 0 值(含带上新 cookie 重发
// 之后还是 -201、拿不到新 cookie 的 -201):服务器拒绝回答,算没问成、记进接口熔断,失败原因置 zing_rejected。每个进程第一次请求
// 固定回 -201 并下发会话 cookie,带上重发是正常流程,不算被拒。签名被拒(-104 / -116)另走 zing_signature_rejected 那套(zingCall)。
// 答了 200、JSON 里没有 err,或 err 是 0 而 data 不是认识的形状(搜索的 data 里既没有 items 也没有 correctKeyword,取词的 data
// 不是对象)报 zing_endpoint_changed,不进熔断。任何一次 err 0 的应答清掉。见 09 章决策 483。

var (
	// errZingRejected:服务器拒绝回答(见上)。
	errZingRejected = errors.New("zing: request rejected")
	// errZingEndpointChanged:答了 200,应答却不是认识的形状。
	errZingEndpointChanged = errors.New("zing: unrecognized answer")
)

// zingRejectedStatus:服务器拒绝回答的状态码(没授权、被挡、按法律或地区不给)。
func zingRejectedStatus(status int) bool {
	return status == http.StatusUnauthorized || status == http.StatusForbidden || status == http.StatusUnavailableForLegalReasons
}

// zingReportRejected:某个接口拒绝回答。
func zingReportRejected(u *neturl.URL) {
	reportEndpointRejected(u)
	zingSetLastFailureReason(lyricFailureReasonZingRejected)
}

// zingReportAccepted:某个接口答了 err 0(含查无、没词)。清掉接口熔断的拒绝计数和失败原因。
func zingReportAccepted(u *neturl.URL) {
	reportEndpointAccepted(u)
	zingSetLastFailureReason("")
}

// zingReportEndpointChanged:答了 200,应答不是认识的形状。
func zingReportEndpointChanged() error {
	zingSetLastFailureReason(lyricFailureReasonZingEndpointChanged)
	return errZingEndpointChanged
}

// zingHostRefused:这个错是接口整体不答(被拒、空应答体、换了形状、密钥全被拒),同一轮再问下一条也一样。
func zingHostRefused(err error) bool {
	var se zingStatusError
	return errors.As(err, &se) && zingRejectedStatus(int(se)) || errors.Is(err, errZingRejected) ||
		errors.Is(err, errZingEndpointChanged) || errors.Is(err, errLyricSourceEmptyAnswer) || errors.Is(err, errZingKeysRejected)
}
