package main

import (
	"context"
	"errors"
	"log"
	"time"
)

// ListenBrainz 那一路自己的提交时机与暂停(12 章决策 133)。
//
// 漏斗(submitSingleAsync)放行一次收听之后,Last.fm、网页中继、「本机刚放过」当场走;ListenBrainz 那一条要是这一刻
// 不交 —— 「提交收听到 ListenBrainz」关着(lbSubmitPaused)、没有令牌、或用户选的提交时点(features().ListenBrainzScrobblePoint)
// 还没到 —— 就挂到 playSession.lbPending,跟 Last.fm 的 lastfmPending 同一套:播放中每拍(handle)、会话结束(finalize)、
// 进程退出(flushSessionOnExit)三处再问 settleLBPending。到点时:
//
//   - 开着、有令牌:后台交一次(lbOnly 结果回 applySubmitOutcome → applyLBOnlyOutcome),失败按 listenRetrySchedule 重试,
//     会话结束了就进待重发队列;
//   - 关着或没令牌:记一行给 ListenBrainz 补交用的本地收听日志(logListenForLB),打开、连上之后「补交本机记录」交它。
//
// 没到点会话就结束了的,这一条对 ListenBrainz 不交也不记,跟 Last.fm 那一路一样。

// errLBSubmitPaused:「提交收听到 ListenBrainz」关着,lbClient 一条都不发。调用方按「这一刻不交、条目留着」处理,
// 不当成拒收。
var errLBSubmitPaused = errors.New("listenbrainz submission is turned off")

// lbSubmitPaused:用户在 ListenBrainz 页关了「提交收听到 ListenBrainz」。
func lbSubmitPaused() bool {
	return features().ListenBrainzPaused
}

// lbSubmitOff:ListenBrainz 那一路暂停着(或测试里没有客户端)。没令牌不算:submit 不发、回 nil,结果照「没收下」记本地日志,
// 跟暂停之前一条路。
func lbSubmitOff(lb *lbClient) bool {
	return lbSubmitPaused() || lb == nil
}

// lbTookIt:submit 回 nil 时 ListenBrainz 是不是真收下了(没令牌时 submit 不发也回 nil,dry-run 只印不发)。
func lbTookIt(lb *lbClient) bool {
	return lb != nil && lb.apiToken() != "" && !lb.dryRun
}

// settleLBPending 到点就把挂起的 ListenBrainz 收听交出去(或记进本地收听日志),返回这一拍动了没有。
// 有请求在路上(submitting)时不动,结果回来由 applyLBOnlyOutcome 接着办。
func (p *poller) settleLBPending(s *playSession, now time.Time) bool {
	l := s.lbPending
	if l == nil || s.submitting || !lbScrobblePointReached(s) {
		return false
	}
	if p.exitFlushCtx != nil {
		p.settleLBPendingSync(p.exitFlushCtx, s)
		return true
	}
	if lbSubmitOff(p.lb) {
		s.lbPending = nil
		logListenForLB(s, l.meta, l.startedAt)
		return true
	}
	if !s.ended && now.Before(s.listenRetryAt) {
		return false
	}
	s.submitting = true
	r := submitOutcome{sess: s, meta: l.meta, artistName: l.lm.ArtistName, startedAt: l.startedAt, lm: l.lm, lbOnly: true}
	if p.submitsInflight == nil {
		p.submitsInflight = map[*playSession]submitOutcome{}
	}
	p.submitsInflight[s] = r
	go func() {
		r.err = p.lb.submit(p.ctx, "single", r.startedAt, r.lm)
		r.doneAt = time.Now()
		select {
		case p.submitDoneCh <- r:
		case <-p.ctx.Done():
		}
	}()
	return true
}

// settleLBPendingSync 是 settleLBPending 的同步变体,只给进程退出前的 flush 用(后台 goroutine 活不过紧接着的 return)。
// 不看 submitting:退出时还在路上的那次请求随 p.ctx 一起被取消了,真送到了的原样再交,ListenBrainz 按 listened_at + msid 只存一条。
func (p *poller) settleLBPendingSync(ctx context.Context, s *playSession) {
	l := s.lbPending
	if l == nil || !lbScrobblePointReached(s) {
		return
	}
	s.lbPending = nil
	if lbSubmitOff(p.lb) {
		logListenForLB(s, l.meta, l.startedAt)
		return
	}
	err := p.lb.submit(ctx, "single", l.startedAt, l.lm)
	switch {
	case errors.Is(err, errLBSubmitPaused):
		logListenForLB(s, l.meta, l.startedAt)
	case err == nil:
		if lbTookIt(p.lb) {
			noteLBAccepted(s, l.startedAt)
		} else {
			logListenForLB(s, l.meta, l.startedAt)
		}
	case errors.Is(err, errListenRejected):
		warnf("final listen flush failed: %v", err)
		keepUnsentLBListen(l.startedAt, l.lm, "rejected")
	default:
		// 进程正在退出,没有下一拍重试它了:交给 LB 待重发队列。
		warnf("final listen flush failed: %v", err)
		enqueueLBRetry(l.startedAt, l.lm)
	}
}

// applyLBOnlyOutcome 处理 settleLBPending 交出去的那条的结果。只动 ListenBrainz 那一路的状态。
func (p *poller) applyLBOnlyOutcome(r submitOutcome) {
	s := r.sess
	if errors.Is(r.err, errLBSubmitPaused) {
		s.lbPending = nil
		logListenForLB(s, r.meta, r.startedAt)
		return
	}
	if r.err == nil {
		s.lbPending = nil
		if lbTookIt(p.lb) {
			noteLBAccepted(s, r.startedAt)
			log.Printf("listen submitted to ListenBrainz: %s - %s", r.meta.Artist, r.meta.Title)
		} else {
			logListenForLB(s, r.meta, r.startedAt)
		}
		return
	}
	warnf("submit listen to ListenBrainz failed: %v", r.err)
	if errors.Is(r.err, errListenRejected) {
		s.lbPending = nil
		keepUnsentLBListen(r.startedAt, r.lm, "rejected")
		return
	}
	if s.ended {
		s.lbPending = nil
		enqueueLBRetry(r.startedAt, r.lm)
		return
	}
	doneAt := r.doneAt
	if doneAt.IsZero() {
		doneAt = time.Now()
	}
	s.listenFailures++
	s.listenRetryAt = doneAt.Add(listenRetryDelay(s.listenFailures))
}

// logListenForLastfm 记没连 Last.fm 时给它兜底的那一行(不带 M)。同一次收听只记一次;之前记过 ListenBrainz 那一行(M=1)的,
// 这一行在折叠时盖过它(foldListenLog)。
func logListenForLastfm(s *playSession, meta snapshot, startedAt int64) {
	if s.listenLog == listenLogForLastfm {
		return
	}
	appendListenFrom("", meta.Bundle, meta.Artist, meta.Title, meta.albumForUpload(), startedAt, meta.Duration, s.lbAccepted)
	s.listenLog, s.listenLogB = listenLogForLastfm, s.lbAccepted
}

// logListenForLB 记一行只给 ListenBrainz 补交用的(M=1:Last.fm 回填跳过)。这次收听已经记过任何一行就不再记,
// 补交认所有 "l" 行。
func logListenForLB(s *playSession, meta snapshot, startedAt int64) {
	if s.listenLog != listenLogNone {
		return
	}
	appendLBOnlyListen(meta.Bundle, meta.Artist, meta.Title, meta.albumForUpload(), startedAt, meta.Duration)
	s.listenLog = listenLogForLB
}

// noteLBAccepted:ListenBrainz 收下了这次收听。本地收听日志里已经记过、那一行没带 B 的,补一行 "b",补交不再交它。
func noteLBAccepted(s *playSession, startedAt int64) {
	s.lbAccepted = true
	if s.listenLog == listenLogNone || s.listenLogB {
		return
	}
	if markLBBackfilled([]listenLogLine{{UTS: startedAt}}, "b") == nil {
		s.listenLogB = true
	}
}

// noteLBNotDue:会话结束时 ListenBrainz 那一路还没到它自己的提交时点。记一行 "bn":给 Last.fm 兜底的那一行(没连 Last.fm、
// 镜像失败留痕,可能这一刻还没写)补交 ListenBrainz 时不交。挂起的那条留在会话上,续接上了照样能到点再交。
func noteLBNotDue(s *playSession) {
	if s.lbPending == nil {
		return
	}
	if markLBBackfilled([]listenLogLine{{UTS: s.lbPending.startedAt}}, "bn") == nil {
		s.lbNotDueNoted = true
	}
}

// lbNotDueRevoked:撤销同一 uts 之前的 "bn"(会话续接回来了,见 revokeLBNotDue)。折叠时按先后顺序生效,之后再结束没到点会再记一行 "bn"。
const lbNotDueRevoked = "bnc"

// revokeLBNotDue:会话结束时记过 "bn"、又被 null-glitch 续接回来,记一行 "bnc" 撤销它。
func revokeLBNotDue(s *playSession) {
	if !s.lbNotDueNoted || s.lbPending == nil {
		return
	}
	if markLBBackfilled([]listenLogLine{{UTS: s.lbPending.startedAt}}, lbNotDueRevoked) == nil {
		s.lbNotDueNoted = false
	}
}
