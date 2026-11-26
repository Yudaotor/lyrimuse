package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	neturl "net/url"
	"sync/atomic"
)

// ---- LyricFind 这一路的请求:没问成、拒绝、改形状、断网 ----
//
// 搜歌、歌词页入口(next)、两种身份取词(browse)走 ytmusicLyricPost:没问成交错误,调用方记没问成(noteLyricSubFetchFailure),
// 这份结果不进查无缓存;主机回 401 / 403 / 451 记进接口熔断、失败原因置 lyricfind_rejected,正常答了清掉;一个请求在三台主机上
// 都是传输层失败时这一轮剩下的请求不再发。Last.fm 编目、Kaset 署名和专辑、机翻续页照旧走 ytmusicPost,失败处理不变。
// 见 09 章决策 461。

// ytmusicStatusError:InnerTube 主机答了非 200。
type ytmusicStatusError struct{ status int }

func (e ytmusicStatusError) Error() string { return fmt.Sprintf("status %d", e.status) }

var (
	// errYtmusicEndpointChanged:答了 200,应答却对不上我们认识的形状(ytmusicNoteShape)。算没问成。
	errYtmusicEndpointChanged = errors.New("ytmusic: unrecognized response shape")
	// errYtmusicRoundOffline:这一轮早先已判断网(ytmusicRound),请求没发。
	errYtmusicRoundOffline = errors.New("ytmusic: every host failed at the transport layer earlier in this round")
)

// ytmusicRejectedStatus:服务器拒绝回答的状态码(没授权、被挡、按法律或地区不给)。
func ytmusicRejectedStatus(status int) bool {
	return status == http.StatusUnauthorized || status == http.StatusForbidden || status == http.StatusUnavailableForLegalReasons
}

// ytmusicReportRejected:某台主机拒绝回答。记进接口熔断(连着几次就停发那个地址),失败原因置 lyricfind_rejected。
func ytmusicReportRejected(u *neturl.URL) {
	reportEndpointRejected(u)
	ytmusicSetLastFailureReason(lyricFailureReasonLyricFindRejected)
}

// ytmusicReportAccepted:某台主机正常答了。清掉接口熔断的拒绝计数和 lyricfind_rejected。
func ytmusicReportAccepted(u *neturl.URL) {
	reportEndpointAccepted(u)
	ytmusicClearLastFailure(lyricFailureReasonLyricFindRejected)
}

// ytmusicLyricPost:歌词这一路的一次 InnerTube 请求,按 ytmusicAPIBases 换主机(同 ytmusicPost)。没问成(含答了空的)交错误;
// 这一轮已判断网时一台都不试,交 errYtmusicRoundOffline。
func ytmusicLyricPost(ctx context.Context, endpoint string, body map[string]any) ([]byte, error) {
	if err := ytmusicRoundSkip(ctx); err != nil {
		return nil, err
	}
	raw, err := json.Marshal(body)
	if err != nil {
		return nil, err
	}
	var out []byte
	transport := 0
	err = tryEach(ctx, ytmusicAPIBases, func(base string) error {
		b, err := ytmusicPostAt(ctx, base, endpoint, raw, ytmusicCachedVisitorID())
		u, _ := neturl.Parse(base + "/youtubei/v1/" + endpoint)
		var status ytmusicStatusError
		switch {
		case err == nil:
			out = b
			ytmusicReportAccepted(u)
		case errors.As(err, &status) && ytmusicRejectedStatus(status.status):
			ytmusicReportRejected(u)
		case errors.As(err, new(loggedTransportError)):
			transport++
		}
		return err
	})
	if err != nil {
		ytmusicRoundNote(ctx, transport, len(ytmusicAPIBases))
		return nil, err
	}
	if len(out) == 0 {
		return nil, errYtmusicEmptyResponse
	}
	return out, nil
}

// ytmusicHasContents:应答是 JSON、顶层有非空的 contents。三个端点正常的应答(含查无、没有歌词、这一页不可用的提示)都有。
func ytmusicHasContents(raw []byte) bool {
	var top struct {
		Contents json.RawMessage `json:"contents"`
	}
	return json.Unmarshal(raw, &top) == nil && len(top.Contents) > 0 && string(top.Contents) != "null"
}

// ytmusicNoteShape:endpoint 这一次的应答认不认得出形状。有一个端点认不出,失败原因就报 lyricfind_endpoint_changed(地区受限、
// 被拒优先),那个端点正常答一次就撤掉它。
func ytmusicNoteShape(endpoint string, ok bool) {
	ytmusicLastFailureMu.Lock()
	defer ytmusicLastFailureMu.Unlock()
	if ok {
		delete(ytmusicShapeBroken, endpoint)
		return
	}
	if !ytmusicShapeBroken[endpoint] {
		log.Printf("lyricfind: %s answered in a shape we do not recognize", endpoint)
	}
	ytmusicShapeBroken[endpoint] = true
}

// ytmusicRound:一首歌这一轮 LyricFind 请求共用的记录(withYTMusicRound 挂在 ctx 上)。offline:某个请求在 ytmusicAPIBases 每台主机上
// 都是传输层失败(doHTTPTracked 交的 loggedTransportError:DNS 解析不出、连不上、超时),多半是网络断了,这一轮剩下的请求(按 videoId
// 直取之后的按名字搜、歌词页入口、取词)不再发。服务器答了非 200、只有部分主机连不上、出站闸拦下、ctx 被取消都不算。同 QQ 的 qqRound。
// 别名查询词那几轮各是一次新的 Resolve,断网时由歌词源熔断管:一个请求三台主机都失败就连着记了三次网络失败,lyricfind 进冷却,
// 别名轮开问之前按冷却跳过它。
type ytmusicRound struct{ offline atomic.Bool }

type ytmusicRoundKey struct{}

// withYTMusicRound:ctx 上还没有这一轮的记录时挂一份新的;外层已经挂了就共用外层那份。
func withYTMusicRound(ctx context.Context) context.Context {
	if ytmusicRoundFrom(ctx) != nil {
		return ctx
	}
	return context.WithValue(ctx, ytmusicRoundKey{}, &ytmusicRound{})
}

func ytmusicRoundFrom(ctx context.Context) *ytmusicRound {
	r, _ := ctx.Value(ytmusicRoundKey{}).(*ytmusicRound)
	return r
}

// ytmusicRoundSkip:这一轮已经判成断网时交 errYtmusicRoundOffline,请求别发。
func ytmusicRoundSkip(ctx context.Context) error {
	if r := ytmusicRoundFrom(ctx); r != nil && r.offline.Load() {
		return errYtmusicRoundOffline
	}
	return nil
}

// ytmusicRoundNote:一个请求在 hosts 台主机上都没问成,其中 transportFailures 台是传输层失败。全是传输层失败就把这一轮记成断网。
func ytmusicRoundNote(ctx context.Context, transportFailures, hosts int) {
	r := ytmusicRoundFrom(ctx)
	if r == nil || hosts == 0 || transportFailures < hosts || ctx.Err() != nil {
		return
	}
	if r.offline.CompareAndSwap(false, true) {
		log.Printf("lyricfind: every host failed at the transport layer, skipping the rest of this round's requests")
	}
}
