package main

import (
	"context"
	"net/http"
	"net/http/httptrace"
	"sync"
	"sync/atomic"
)

// lbSentPayload 记一次完成收听真正发给 ListenBrainz 的那份载荷(改写之后的)。
//
// ListenBrainz 按「用户 + listened_at + recording_msid」去重,msid 由曲名、歌手、专辑、音轨号、时长算出。写法每次发送时才套
// (applyLBWriteMode),编目这次没查成、下次查成了,或者用户换了匹配模式,同一条就会换个写法再发一遍。上一次要是其实已经收下、
// 只是回执没到,ListenBrainz 上就留下同一秒的两条。所以发过、又不能证明没送达的,之后一律照这份原样再发。
//
// 同一次收听的几处重试(每拍重试、挂起的那条、退出兜底、待重发队列)共用一个指针,挂在 lbTrackMeta.sent 上;只有 single 用。
// 发之前就记(noteSending):退出时请求还在路上、结果回不来的那条,进队列时也带得上。见 12 章决策 218。
type lbSentPayload struct {
	mu         sync.Mutex
	listenedAt int64
	meta       *lbTrackMeta
	// persist:记下或撤掉时调(撤掉时参数为 nil),待重发队列用它写回文件。
	persist func(*lbTrackMeta)
}

// load 交回这一刻的收听发过的那份;没发过、确定没送达、或时刻对不上(同一个会话里的另一次收听)时 ok=false。
func (s *lbSentPayload) load(listenedAt int64) (lbTrackMeta, bool) {
	if s == nil {
		return lbTrackMeta{}, false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.meta == nil || s.listenedAt != listenedAt {
		return lbTrackMeta{}, false
	}
	return *s.meta, true
}

// noteSending 在请求发出之前记下这份载荷。交回的 undo 在这份确定没送达时调,之后重发可以重新改写;它只撤自己记的这份:
// 退出时后台那次提交跟同步兜底并行,各记各的。
func (s *lbSentPayload) noteSending(listenedAt int64, meta lbTrackMeta) (undo func()) {
	if s == nil {
		return func() {}
	}
	meta.sent = nil
	noted := &meta
	s.mu.Lock()
	s.listenedAt, s.meta = listenedAt, noted
	s.mu.Unlock()
	s.save(noted)
	return func() {
		s.mu.Lock()
		mine := s.meta == noted
		if mine {
			s.meta = nil
		}
		s.mu.Unlock()
		if mine {
			s.save(nil)
		}
	}
}

func (s *lbSentPayload) save(meta *lbTrackMeta) {
	if s.persist != nil {
		s.persist(meta)
	}
}

// lbNotDelivered:这一次请求确定没被 ListenBrainz 收下 —— 请求头都没写出去,或者对方回了 4xx。连接断开、超时、5xx 都不算:
// 收下之后网关才超时的也长这样。别拿返回的错误判「没发出去」(provablyNeverSent):经代理发出去没等到回执、退回直连又连不上时,
// 交回来的是直连那次的拨号错误(proxyFallbackTransport)。
func lbNotDelivered(status int, wrote bool) bool {
	if status == 0 {
		return !wrote
	}
	return status >= http.StatusBadRequest && status < http.StatusInternalServerError
}

// withRequestWritten 交回一个 ctx,用它发的请求(含代理兜底的每一次尝试)写出过请求头时 wrote 为真。
func withRequestWritten(ctx context.Context) (_ context.Context, wrote *atomic.Bool) {
	wrote = &atomic.Bool{}
	return httptrace.WithClientTrace(ctx, &httptrace.ClientTrace{WroteHeaders: func() { wrote.Store(true) }}), wrote
}

// lbListenMeta 是这次收听要提交给 ListenBrainz 的载荷:lbMeta 加上这个会话发过的那份的记录。会话里提交完成收听都用它,
// 直接用 lbMeta 的话,发过的写法带不到下一次重试。
func (s *playSession) lbListenMeta(meta snapshot) lbTrackMeta {
	if s.lbSent == nil {
		s.lbSent = &lbSentPayload{}
	}
	lm := lbMeta(meta)
	lm.sent = s.lbSent
	return lm
}
