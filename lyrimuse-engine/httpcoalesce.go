package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"sort"
	"strings"
	"sync"
)

// 同一时刻完全相同的歌词源请求只发一次。救急别名并发(rescuefanout.go)几支同时跑时,不同别名常常搜到同一首,
// 接下来按同一个曲目 id 取词、按同一个平台 id 取 amll 的请求就是一模一样的;各发一次既白占令牌与在途名额,
// 又会叠出服务端限流。
//
// 只合并**同时在途**的(不是缓存):第一个真的发出去,响应体整个读下来,同时在等的几个拿同一份的副本 ——
// 它们不经过出站闸、不占名额、不进审计汇总(本来就没发出去)。范围:归到某个歌词源的 GET(outboundSourceFor),归到的源、
// URL 与请求头逐字相同才算同一个请求。发出去的那个请求因为自己的 ctx 被取消而失败时(它所在的支线被停掉了),等它的
// 那几个 ctx 还活着就各自重发,不跟着失败。响应体超过 httpCoalesceMaxBody 不共享,等的那几个各自重发。
// 见 09 章决策 102 第七批。
const httpCoalesceMaxBody = 8 << 20

type coalescedCall struct {
	done   chan struct{}
	resp   *http.Response // 只取状态行与头,Body 用 body
	body   []byte
	shared bool // false:没有可共享的结果(出错 / 太大),等的人自己发
	err    error
	// leaderCanceled:发出去的那个是被**它自己的** ctx 取消 / 到期的(它所在的支线被叫停了)。这种失败、以及被本地
	// 出站闸拦下(errHostGuarded,根本没发出去)时,等的人才各自重发;源自己的超时(http.Client.Timeout,错误同样是
	// DeadlineExceeded)、连接失败这些是这个源此刻的真实状态,共享给等的人 —— 各自重发只会同时再打出 N 个一模一样的
	// 请求、各等一整个超时。
	leaderCanceled bool
}

var (
	httpCoalesceMu       sync.Mutex
	httpCoalesceInflight = map[string]*coalescedCall{}
	// httpCoalesceHostOK 非 nil 时改由它按主机判一个请求进不进合并,只为单测可换(httptest 服务器在回环地址上,不归任何
	// 歌词源)。
	httpCoalesceHostOK func(host string) bool
)

func httpCoalesceKey(req *http.Request) (string, bool) {
	if req.Method != http.MethodGet || req.Body != nil && req.Body != http.NoBody {
		return "", false
	}
	host := guardHost(req.URL)
	source := outboundSourceFor(req.Context(), host)
	if hostOK := httpCoalesceHostOK; hostOK != nil {
		if !hostOK(host) {
			return "", false
		}
	} else if source == "" {
		return "", false
	}
	var b strings.Builder
	// 带上归到的源:归到不同源的同一个请求各发各的,结果、在途名额、额度不记到别的源头上。
	b.WriteString(source + "\x00")
	// 带上出站档位:前台请求不跟着后台 / 补查那一个排出站闸的队(那边最长等 30 秒,前台这一轮可能先到期)。
	// 再带上此刻的共享传输层:生产里它从不换;单测换成替身之后,换之前发出、还在途的同一个请求(上一个用例留下的
	// 后台协程,打的是真实网络或别的替身)不能把结果交给这一个用例。见 15 章决策 125。
	fmt.Fprintf(&b, "%d\x00%p\x00", outboundLaneOf(req.Context()), sharedLyricSourceTransport())
	b.WriteString(req.URL.String())
	names := make([]string, 0, len(req.Header))
	for k := range req.Header {
		names = append(names, k)
	}
	sort.Strings(names)
	for _, k := range names {
		b.WriteString("\x00" + k + "=" + strings.Join(req.Header[k], "\x01"))
	}
	return b.String(), true
}

// doHTTPTracked:所有对外请求的统一出口(审计、出站闸、在途名额都在 doHTTPTrackedOnce 里),外加同 URL 合并。进来先算这个
// 请求的归源(outboundsource.go),合并和 doHTTPTrackedOnce 里各处读的都是这一份。
func doHTTPTracked(cli *http.Client, req *http.Request) (*http.Response, error) {
	req = withOutboundSource(req)
	resp, err := doHTTPCoalesced(cli, req)
	noteLyricSourceAnswer(req, resp, err)
	return resp, err
}

// doHTTPCoalesced:doHTTPTracked 的合并那一半。req 已经带着归源。
func doHTTPCoalesced(cli *http.Client, req *http.Request) (*http.Response, error) {
	key, ok := httpCoalesceKey(req)
	if !ok {
		return doHTTPTrackedOnce(cli, req)
	}
	httpCoalesceMu.Lock()
	if c, running := httpCoalesceInflight[key]; running {
		httpCoalesceMu.Unlock()
		select {
		case <-c.done:
		case <-req.Context().Done():
			return nil, req.Context().Err()
		}
		if c.shared {
			noteCoalescedReached(req, c.resp.StatusCode)
			noteNetworkRoundOutcome(req.Context(), nil)
			return coalescedResponse(c, req), nil
		}
		// 发出去的那个被它自己的 ctx 取消了、被本地出站闸拦下了(它可能是排不上队的后台请求,这一个是前台的,
		// 档位不同、该按自己的档位排)、或者响应不能共享(太大):自己的 ctx 还活着就重来一遍 —— 仍走合并,
		// 几个一起重发的只发一次。
		if c.err != nil && !c.leaderCanceled && !errors.Is(c.err, errHostGuarded) {
			noteNetworkRoundOutcome(req.Context(), c.err)
			return nil, c.err
		}
		return doHTTPCoalesced(cli, req)
	}
	c := &coalescedCall{done: make(chan struct{})}
	httpCoalesceInflight[key] = c
	httpCoalesceMu.Unlock()

	resp, err := doHTTPTrackedOnce(cli, req)
	finish := func() {
		httpCoalesceMu.Lock()
		delete(httpCoalesceInflight, key)
		httpCoalesceMu.Unlock()
		close(c.done)
	}
	if err != nil {
		c.err, c.leaderCanceled = err, leaderCtxEnded(req, err)
		finish()
		return nil, err
	}
	body, readErr := io.ReadAll(io.LimitReader(resp.Body, httpCoalesceMaxBody+1))
	if readErr != nil || len(body) > httpCoalesceMaxBody {
		// 读不完整 / 太大:不共享;自己这份把读到的与剩下的接起来原样交回。
		rest := resp.Body
		resp.Body = struct {
			io.Reader
			io.Closer
		}{io.MultiReader(bytes.NewReader(body), rest), rest}
		c.err = readErr
		c.leaderCanceled = readErr != nil && leaderCtxEnded(req, readErr)
		finish()
		return resp, nil
	}
	resp.Body.Close()
	c.resp, c.body, c.shared = resp, body, true
	finish()
	return coalescedResponse(c, req), nil
}

// leaderCtxEnded:这次失败是不是发出去的那个自己的 ctx 结束造成的。只看错误类型不够 ——
// http.Client.Timeout 到点报的也是 DeadlineExceeded,那是源慢,不是调用方不要了。
func leaderCtxEnded(req *http.Request, err error) bool {
	if req.Context().Err() == nil {
		return false
	}
	return errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded)
}

// noteCoalescedReached:等到共享结果的那个也算这一轮「连上过这个源」。它没真发请求,doHTTPTrackedOnce 里那处
// markReached 管不到它 —— 一轮里连上的恰好都是等别人结果的那几个时,这一轮会被误判成一个源都没连上。
func noteCoalescedReached(req *http.Request, status int) {
	if status >= 500 || status == http.StatusTooManyRequests {
		return
	}
	if src := outboundSourceFor(req.Context(), guardHost(req.URL)); src != "" {
		lyricSourceRoundFrom(req.Context()).markReached(src)
	}
}

// coalescedResponse:共享结果的一份独立副本(头复制一份、正文各读各的)。
func coalescedResponse(c *coalescedCall, req *http.Request) *http.Response {
	r := *c.resp
	r.Header = c.resp.Header.Clone()
	r.Body = io.NopCloser(bytes.NewReader(c.body))
	r.ContentLength = int64(len(c.body))
	r.Request = req
	return &r
}
