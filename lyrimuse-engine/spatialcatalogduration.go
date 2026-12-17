package main

import (
	"context"
	"fmt"
	"log"
	"math"
	"sync"
	"time"
)

// 空间音频版的时长纠偏:Apple Music 放杜比全景声版时报的是那一版的时长,比目录里立体声版长出几秒,按时长挑歌的歌词源
// 拿它去挑会漏掉这首。目录锚点核对过是同一首、两者差在空间音频那个区间里时,改按目录时长搜。poll 那一拍锚点已经在缓存里
// 的,appPlaybackTickFor 本来就拿目录时长顶掉播放器报的;这里补的是锚点还没到的那一拍起跑的首次解析,和「搜索候选歌词」
// 那条独立进程(它按调用方传来的时长搜)。见 09 章决策 519。

// 空间音频那个区间:差在这之内是同一首的另一版混音。跟 App 的 LocalPlaybackSource.spatialDurationToleranceSecs、
// ProgressAnchor.spatialDurationMaxSecs 同一对数,两边一致由单测核对。
const (
	spatialDurationToleranceSecs = 0.5
	spatialDurationMaxSecs       = 15.0
)

// spatialDurationGap:在放那一版的时长跟目录时长差在空间音频区间里。任一方未知是 false。纯函数。
func spatialDurationGap(playing, catalog float64) bool {
	if playing <= 0 || catalog <= 0 {
		return false
	}
	d := math.Abs(playing - catalog)
	return d > spatialDurationToleranceSecs && d <= spatialDurationMaxSecs
}

// appleCatalogCandidate:Apple Music 这一拍报的目录曲目 ID 和锚点核对要的本地标签。目录元数据还没进缓存时首次解析拿它
// 等那次已经发出去的查询、自己核对(appleCatalogAnchorVerified),不另发请求。
type appleCatalogCandidate struct {
	hintKey      string // legacyEnrichKey(artist, title, album),原样的标签,跟 trackEnrichment 的 hintKey 同一口径
	trackID      int64
	trackNumber  int
	title, album string
}

var (
	appleCatalogCandidateMu sync.Mutex
	// appleCatalogCandidateLatest:最近一拍 Apple Music 报的那一首。只管正在放的这首,一份就够。
	appleCatalogCandidateLatest appleCatalogCandidate
)

// noteAppleCatalogCandidate 记下 Apple Music 这一拍报的目录曲目 ID(liveAppCatalog 每拍调)。别的播放器、不像目录 ID 的不记。
func noteAppleCatalogCandidate(bundleID string, trackID int64, trackNumber int, artist, title, album string) {
	if bundleID != appleMusicBundleID || title == "" || !appleCatalogPlausibleID(trackID) {
		return
	}
	c := appleCatalogCandidate{hintKey: legacyEnrichKey(artist, title, album), trackID: trackID, trackNumber: trackNumber,
		title: title, album: album}
	appleCatalogCandidateMu.Lock()
	appleCatalogCandidateLatest = c
	appleCatalogCandidateMu.Unlock()
}

// appleCatalogCandidateFor:Apple Music 最近一拍报的是 hintKey 这一首时给出它的目录 ID 候选。
func appleCatalogCandidateFor(bundleID, hintKey string) (appleCatalogCandidate, bool) {
	if bundleID != appleMusicBundleID {
		return appleCatalogCandidate{}, false
	}
	appleCatalogCandidateMu.Lock()
	c := appleCatalogCandidateLatest
	appleCatalogCandidateMu.Unlock()
	if c.trackID == 0 || c.hintKey != hintKey {
		return appleCatalogCandidate{}, false
	}
	return c, true
}

type appleCatalogCandidateCtxKey struct{}

// withAppleCatalogCandidate:首次解析挂上这一首的目录 ID 候选(trackEnrichment 起首次解析时挂)。
func withAppleCatalogCandidate(ctx context.Context, c appleCatalogCandidate) context.Context {
	return context.WithValue(ctx, appleCatalogCandidateCtxKey{}, c)
}

func appleCatalogCandidateFrom(ctx context.Context) (appleCatalogCandidate, bool) {
	c, ok := ctx.Value(appleCatalogCandidateCtxKey{}).(appleCatalogCandidate)
	return c, ok
}

// appleCatalogFirstResolveWait:首次解析等目录查询回来的上限。iTunes lookup 一次零点几秒到一秒多;等不到就按播放器报的
// 时长搜,跟没有这一步一样。单测改小。
var appleCatalogFirstResolveWait = 3 * time.Second

const appleCatalogAwaitPoll = 100 * time.Millisecond

// awaitAppleCatalogTrack:等已经发出去的那次目录查询落进缓存,最多 wait。不在缓存、也没有在飞的查询(Apple 答了没有、
// 或这个 ID 没查过)时立刻返回 false,不另发请求。
func awaitAppleCatalogTrack(ctx context.Context, trackID int64, wait time.Duration) (appleCatalogTrack, bool) {
	deadline := time.Now().Add(wait)
	for {
		appleCatalogMu.Lock()
		t, cached := appleCatalogCache[fmt.Sprint(trackID)]
		inflight := appleCatalogInflight[trackID]
		appleCatalogMu.Unlock()
		if cached {
			return t, true
		}
		left := time.Until(deadline)
		if !inflight || left <= 0 {
			return appleCatalogTrack{}, false
		}
		select {
		case <-ctx.Done():
			return appleCatalogTrack{}, false
		case <-time.After(min(left, appleCatalogAwaitPoll)):
		}
	}
}

// spatialCatalogDurationFor:目录条目核对过是候选这一首(appleCatalogAnchorVerified,跟 poll 立锚点同一道)、跟播放器报的
// durationSecs 差在空间音频区间里时给出目录时长;否则原样给回 durationSecs、false。
func spatialCatalogDurationFor(durationSecs float64, t appleCatalogTrack, c appleCatalogCandidate) (float64, bool) {
	v, ok := appleCatalogAnchorVerified(t, c.trackNumber, c.title, c.album)
	if !ok || !spatialDurationGap(durationSecs, v.DurationSecs) {
		return durationSecs, false
	}
	return v.DurationSecs, true
}

// firstResolveCatalogDuration:首次解析要用的时长。ctx 上挂着 Apple Music 这一首的目录 ID 候选时,等那次目录查询回来,
// 核对通过、差在空间音频区间里就用目录时长;其余原样。
func firstResolveCatalogDuration(ctx context.Context, key string, durationSecs float64) float64 {
	c, ok := appleCatalogCandidateFrom(ctx)
	if !ok || durationSecs <= 0 {
		return durationSecs
	}
	start := time.Now()
	t, ok := awaitAppleCatalogTrack(ctx, c.trackID, appleCatalogFirstResolveWait)
	if !ok {
		return durationSecs
	}
	d, ok := spatialCatalogDurationFor(durationSecs, t, c)
	if ok {
		log.Printf("enrich: %q plays %.3fs, Apple catalog track %d is %.3fs (differs from the Apple catalog length), searching at the catalog length (waited %dms)",
			key, durationSecs, c.trackID, d, time.Since(start).Milliseconds())
	}
	return d
}

// searchPlayingCatalogDuration:「搜索候选歌词」搜的正是 Apple Music 在放、目录锚点核对过的这一首(playing 是读回的播放状态
// 那一拍),调用方给的时长跟目录时长差在空间音频区间里时给出目录时长。没有锚点时 catalogDuration 是 0,区间判断不认。
func searchPlayingCatalogDuration(playing appPlaybackTick, artist, title, album string, durationSecs float64) (float64, bool) {
	s := playing.snap
	if s.Bundle != appleMusicBundleID || s.Title == "" ||
		enrichKey(s.Artist, s.Title, s.Album) != enrichKey(artist, title, album) ||
		!spatialDurationGap(durationSecs, playing.catalogDuration) {
		return durationSecs, false
	}
	return playing.catalogDuration, true
}
