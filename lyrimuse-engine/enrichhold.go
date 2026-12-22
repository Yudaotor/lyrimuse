package main

import (
	"context"
	"log"
)

// 扣住写缓存:App 说这一条是歌还是播客单集还没认出来(snapshot.episodeUndecided)时,歌词照常当场去搜,结果先不写进缓存,
// 等 poller 有了结论再放行或丢弃。单集一次都不碰缓存文件,歌也不用等结论才开始搜。见 02 章决策 384。
//
// 扣的是「这一轮首次解析」,不是 key:trackEnrichment 起解析时把当时扣着的那一份放进 ctx,写缓存前等它。换走时丢掉的那一轮
// 之后才搜完也写不进去,同一首马上再放、另起的一轮不受影响。

// enrichHold:一次扣押。done 关掉之后 drop 才有效。
type enrichHold struct {
	key    string
	done   chan struct{}
	drop   bool
	cancel context.CancelFunc // 扣着的那一轮;还没起为 nil
}

// enrichHeld:正在扣着的那一份,没有为 nil。由 enrichMu 保护。
var enrichHeld *enrichHold

type enrichHoldCtxKey struct{}

// holdEnrichCommits 扣住 key(正在播的这首,playingEnrichKey)这次播放新起的首次解析。上一份还没了结的按丢弃算。
func holdEnrichCommits(key string) *enrichHold {
	h := &enrichHold{key: key, done: make(chan struct{})}
	enrichMu.Lock()
	settleEnrichHoldLocked(enrichHeld, true)
	enrichHeld = h
	enrichMu.Unlock()
	return h
}

// settleEnrichHold 给一份扣押下结论:drop 丢掉扣着的那一轮(顺带取消还在飞的请求),否则放行。重复调只认第一次。
func settleEnrichHold(h *enrichHold, drop bool) {
	enrichMu.Lock()
	defer enrichMu.Unlock()
	settleEnrichHoldLocked(h, drop)
}

func settleEnrichHoldLocked(h *enrichHold, drop bool) {
	if h == nil || enrichHeld != h {
		return
	}
	enrichHeld = nil
	h.drop = drop
	close(h.done)
	if drop && h.cancel != nil {
		h.cancel()
	}
}

// withEnrichHoldLocked 把扣着 playKey 的那一份放进这一轮解析的 ctx,丢弃时用 cancel 停掉这一轮;没扣着、扣的是别的歌时原样返回。
// 调用方必须持有 enrichMu。
func withEnrichHoldLocked(ctx context.Context, playKey string, cancel context.CancelFunc) context.Context {
	h := enrichHeld
	if h == nil {
		return ctx
	}
	if base, ok := durationVariantBaseKey(playKey); playKey != h.key && (!ok || base != h.key) {
		return ctx
	}
	h.cancel = cancel
	return context.WithValue(ctx, enrichHoldCtxKey{}, h)
}

// enrichHoldAllows 等这一轮的结论,返回能不能写缓存。没被扣的立刻放行。会阻塞,别在持有 enrichMu 时调。
func enrichHoldAllows(ctx context.Context) bool {
	h, _ := ctx.Value(enrichHoldCtxKey{}).(*enrichHold)
	if h == nil {
		return true
	}
	<-h.done
	return !h.drop
}

// holdUndecidedEpisode:新的一条还没认出是歌还是单集,而且还在等结论(waiting)时扣住它的写缓存。在 noteEnrichPlayingKey 之后调。
func (p *poller) holdUndecidedEpisode(waiting bool) {
	if waiting && p.cur.episodeUndecided() {
		p.sess.enrichHold = holdEnrichCommits(playingEnrichKey(p.cur.Artist, p.cur.Title, p.cur.Album))
	}
}

// releaseUndecidedEpisode:同一条里结论到了(或等到了上限),扣着的放行。单集的结论到时身份会变(歌手换成节目名),走
// dropUndecidedEpisode,不在这里。
func (p *poller) releaseUndecidedEpisode() {
	settleEnrichHold(p.sess.enrichHold, false)
	p.sess.enrichHold = nil
}

// dropUndecidedEpisode:会话要换了。扣着的那一轮丢掉;新的一条就是刚才那条认出来的单集时,连同超过上限已经写下的一起撤回。
// 在 finalize 之前调。
func (p *poller) dropUndecidedEpisode() {
	if p.sess == nil {
		return
	}
	settleEnrichHold(p.sess.enrichHold, true)
	p.sess.enrichHold = nil
	was := p.sess.meta
	if !p.cur.spotifyEpisode() || was.spotifyEpisode() || was.Bundle != p.cur.Bundle || was.Title != p.cur.Title {
		return
	}
	log.Printf("spoken audio: %q turned out to be a podcast episode, dropping its lyrics round", was.Title)
	retractEnrichKeys([]string{enrichKey(was.Artist, was.Title, was.Album)}, p.sess.startedAt)
}
