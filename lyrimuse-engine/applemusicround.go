package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net/http"
	neturl "net/url"
	"sync"
)

// ---- Apple Music 的一轮请求:断网短路、曲库接口的拒绝 ----
//
// 一首歌这一轮(resolveApplemusicLyric)的 amp-api 请求共用一份 applemusicRound:某个请求在每台主机上都是传输层失败,这一轮
// 剩下的不再拨。曲库接口(搜索、按目录 id、按 ISRC 直取)回 401 / 403 时先排除 developer token 的问题,排除之后还被拒、或者
// 回 451,记进接口熔断、失败原因置 applemusic_rejected;任何一个曲库接口正常答了(含 404)就清掉。见 09 章决策 470。

// errApplemusicRejected:曲库接口拒绝回答。算没问成。
var errApplemusicRejected = errors.New("applemusic: rejected")

// errApplemusicRoundOffline:这一轮已经判了断网,没有发这个请求。算没问成。
var errApplemusicRoundOffline = errors.New("applemusic: offline this round")

// applemusicRound:offline 是这一轮某个请求在每台主机上都是传输层失败(doHTTPTracked 交的 loggedTransportError:DNS 解析不出、
// 连不上、超时)。服务器答了非 200、出站闸拦下、ctx 被取消都不算。同 deezerRound。
type applemusicRound struct {
	mu      sync.Mutex
	offline bool
}

type applemusicRoundKey struct{}

// withApplemusicRound 给 ctx 挂上新的一轮。
func withApplemusicRound(ctx context.Context) context.Context {
	return context.WithValue(ctx, applemusicRoundKey{}, &applemusicRound{})
}

// applemusicRoundOf:ctx 上的这一轮,没挂时为 nil(nil 上的方法什么都不记)。
func applemusicRoundOf(ctx context.Context) *applemusicRound {
	r, _ := ctx.Value(applemusicRoundKey{}).(*applemusicRound)
	return r
}

func (r *applemusicRound) isOffline() bool {
	if r == nil {
		return false
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.offline
}

func (r *applemusicRound) markOffline() {
	if r == nil {
		return
	}
	r.mu.Lock()
	first := !r.offline
	r.offline = true
	r.mu.Unlock()
	if first {
		log.Printf("applemusic: every host failed at the transport layer, skipping the rest of this round's requests")
	}
}

// applemusicRejectedStatus:服务器拒绝回答的状态码(没授权、被挡、按法律或地区不给)。
func applemusicRejectedStatus(status int) bool {
	return status == http.StatusUnauthorized || status == http.StatusForbidden || status == http.StatusUnavailableForLegalReasons
}

// applemusicReportRejected:某个接口拒绝回答。记进接口熔断(同一个地址连着几次就停发一阵),失败原因置 applemusic_rejected。
func applemusicReportRejected(u *neturl.URL) {
	reportEndpointRejected(u)
	applemusicSetLastFailureReason(lyricFailureReasonAppleMusicRejected)
}

// applemusicReportAccepted:某个曲库接口正常答了(含 404)。清掉接口熔断的拒绝计数和 applemusic_rejected。
func applemusicReportAccepted(u *neturl.URL) {
	reportEndpointAccepted(u)
	applemusicClearLastFailure(lyricFailureReasonAppleMusicRejected)
}

// applemusicCatalogGet:不带 user token 的曲库请求(搜索、按目录 id、按 ISRC 直取)。回 401 / 403 时先排除 developer token 的问题:
// 当前那张已经不是这次用的(别的请求刚换过)就换它重发;否则核一下这张票(applemusicCheckDevToken),被拒才清票、重抓、换新票重发
// 一次。票核过能用、换了新票还是 401 / 403、或者回 451,算服务器拒绝回答(applemusicReportRejected),交 errApplemusicRejected;
// 被挡不是票的问题,别为它每次重抓几 MB 的网页。核票没问成、重抓没抓到时交错误,不下结论。其余状态原样交出。
func applemusicCatalogGet(ctx context.Context, path, devToken string) ([]byte, int, error) {
	raw, status, u, err := applemusicAPIGetFrom(ctx, path, devToken, "")
	if err == nil && (status == http.StatusUnauthorized || status == http.StatusForbidden) {
		fresh := ""
		if cur := applemusicCachedDevToken(); cur != "" && cur != devToken {
			fresh = cur
		} else {
			switch applemusicCheckDevToken(ctx, devToken) {
			case applemusicDevTokenUnknown:
				return nil, status, fmt.Errorf("status %d, developer token check not answered", status)
			case applemusicDevTokenRejected:
				applemusicClearDevToken(devToken)
				fresh = applemusicEnsureDeveloperToken(ctx)
				if fresh == "" || fresh == devToken {
					return nil, status, fmt.Errorf("developer token rejected (status %d)", status)
				}
			}
		}
		if fresh != "" {
			raw, status, u, err = applemusicAPIGetFrom(ctx, path, fresh, "")
		}
	}
	if err != nil {
		return nil, status, err
	}
	switch {
	case applemusicRejectedStatus(status):
		applemusicReportRejected(u)
		return nil, status, fmt.Errorf("status %d: %w", status, errApplemusicRejected)
	case status == http.StatusOK || status == http.StatusNotFound:
		applemusicReportAccepted(u)
	}
	return raw, status, nil
}
