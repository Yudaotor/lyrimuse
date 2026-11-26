package main

import (
	"context"
	"errors"
	"log"
	"net/http"
	neturl "net/url"
	"sync"
)

// ---- AMLL 的请求:拒绝码、一轮里同一份文件只问一次、断网后不再拨 ----
//
// 三个镜像、官方接口和索引下载回 401 / 403 / 451 时记进接口熔断、失败原因置 amll_rejected,之后任何一处正常答了(含 404)
// 就清掉。amllLyric 一轮里同一个「平台目录/ID」只问一次,一份文件在三个镜像加官方接口上都是传输层失败时这一轮剩下的
// 不再拨。见 09 章决策 467。

// amllRejectedStatus:服务器拒绝回答的状态码(没授权、被挡、按法律或地区不给),跟 404 的「库里没有」不是一回事。
func amllRejectedStatus(status int) bool {
	return status == http.StatusUnauthorized || status == http.StatusForbidden || status == http.StatusUnavailableForLegalReasons
}

var (
	amllLastFailureMu sync.Mutex
	amllLastFailure   string
)

// amllReportRejected:某一处拒绝回答。记进接口熔断(同一个地址连着几次就停发一阵),失败原因置 amll_rejected。
func amllReportRejected(u *neturl.URL) {
	reportEndpointRejected(u)
	amllSetLastFailure(lyricFailureReasonAMLLRejected)
}

// amllReportAccepted:某一处正常答了(取到、404、索引 304)。清掉接口熔断的拒绝计数和 amll_rejected。
func amllReportAccepted(u *neturl.URL) {
	reportEndpointAccepted(u)
	amllSetLastFailure("")
}

func amllSetLastFailure(reason string) {
	amllLastFailureMu.Lock()
	amllLastFailure = reason
	amllLastFailureMu.Unlock()
}

func amllLastFailureNow() string {
	amllLastFailureMu.Lock()
	defer amllLastFailureMu.Unlock()
	return amllLastFailure
}

// DiagnosedFailure / QueryIndependentFailure:最近一次有一处拒绝回答时交 amll_rejected。被拒跟查询的写法无关,补查轮
// (按 ISRC 补取)不再问它。
func (p amllProvider) DiagnosedFailure() string        { return amllLastFailureNow() }
func (p amllProvider) QueryIndependentFailure() string { return amllLastFailureNow() }

// amllFetchRound:amllLyric 一轮的取词记录。asked:这一轮问过的「平台目录/ID」;offline:有一份文件在三个镜像加官方接口
// 上都是传输层失败(amllFetchResult.offline),这一轮剩下的不再拨。别名轮、按 ISRC 补取各是一次新的 Resolve,断网时由
// 歌词源熔断管(一份文件四处都失败就连着记了几次网络失败,amll 进冷却)。
type amllFetchRound struct {
	asked   map[string]bool
	offline bool
}

func newAMLLFetchRound() *amllFetchRound { return &amllFetchRound{asked: map[string]bool{}} }

// fetch:这一轮还没问过这份、也没判断网时才问;问过的、断网后的交一份没问成的结果。
func (r *amllFetchRound) fetch(ctx context.Context, dir, id string) amllFetchResult {
	key := dir + "/" + id
	if r.offline || r.asked[key] {
		return amllFetchResult{}
	}
	r.asked[key] = true
	res := amllFetch(ctx, dir, id)
	if res.offline && !r.offline {
		r.offline = true
		log.Printf("amll: every host failed at the transport layer, skipping the rest of this round's requests")
	}
	return res
}

// amllTransportFailure:没问成是传输层失败(doHTTPTracked 交的 loggedTransportError:DNS 解析不出、连不上、超时)。
func amllTransportFailure(err error) bool {
	return errors.As(err, new(loggedTransportError))
}
