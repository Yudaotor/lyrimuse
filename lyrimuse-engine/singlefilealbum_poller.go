package main

import (
	"context"
	"log"
	"math"
	"net/http"
	"sync/atomic"
	"time"
)

const (
	singleFileAlbumRecognitionTimeout = llmRequestTimeout + 10*time.Second
	singleFileAlbumRecognitionRetries = 3
	singleFileAlbumRetryDelay         = 30 * time.Second
)

type singleFileAlbumPhase uint8

const (
	singleFileAlbumIdle singleFileAlbumPhase = iota
	singleFileAlbumRecognizing
	singleFileAlbumReady
	singleFileAlbumDeclined
)

type singleFileAlbumPollerState struct {
	generation    uint64
	identity      singleFileAlbumIdentity
	hasIdentity   bool
	phase         singleFileAlbumPhase
	plan          singleFileAlbumPlan
	trackIndex    int
	searchID      uint64
	entry         enrichEntry
	lyricsPending bool
	attempts      int
	retryAt       time.Time
	recognizeStop context.CancelFunc
	lyricsStop    context.CancelFunc
}

type singleFileAlbumRecognitionResult struct {
	generation uint64
	identity   singleFileAlbumIdentity
	plan       singleFileAlbumPlan
	isAlbum    bool
	err        error
}

type singleFileAlbumLyricsResult struct {
	generation uint64
	identity   singleFileAlbumIdentity
	searchID   uint64
	trackIndex int
	entry      enrichEntry
}

type singleFileAlbumSuppression struct {
	identity singleFileAlbumIdentity
}

var activeSingleFileAlbum atomic.Pointer[singleFileAlbumSuppression]

var (
	recognizeSingleFileAlbumForPoller    = recognizeSingleFileAlbum
	searchSingleFileAlbumLyricsForPoller = searchSingleFileAlbumLyrics
)

func setSingleFileAlbumSuppression(identity singleFileAlbumIdentity) {
	activeSingleFileAlbum.Store(&singleFileAlbumSuppression{identity: identity})
}

func clearSingleFileAlbumSuppression() {
	activeSingleFileAlbum.Store(nil)
}

func singleFileAlbumSuppressesEnrichment(bundle, artist string, durationSecs float64) bool {
	active := activeSingleFileAlbum.Load()
	if active == nil {
		return false
	}
	want := active.identity
	return want.Bundle == bundle &&
		want.Artist == normLoose(artist) &&
		math.Abs(durationSecs-want.Duration) <= singleFileAlbumDurationTolerance(max(durationSecs, want.Duration))
}

func (p *poller) ensureSingleFileAlbumChannels() {
	if p.singleFileAlbumRecognizeDoneCh == nil {
		p.singleFileAlbumRecognizeDoneCh = make(chan singleFileAlbumRecognitionResult, 4)
	}
	if p.singleFileAlbumLyricsDoneCh == nil {
		p.singleFileAlbumLyricsDoneCh = make(chan singleFileAlbumLyricsResult, 16)
	}
}

func (p *poller) singleFileAlbumActive() bool {
	phase := p.singleFileAlbum.phase
	return phase == singleFileAlbumRecognizing || phase == singleFileAlbumReady
}

func (p *poller) resetSingleFileAlbum() {
	st := &p.singleFileAlbum
	if st.recognizeStop != nil {
		st.recognizeStop()
	}
	if st.lyricsStop != nil {
		st.lyricsStop()
	}
	generation := st.generation
	*st = singleFileAlbumPollerState{generation: generation}
	clearSingleFileAlbumSuppression()
}

func (p *poller) advanceSingleFileAlbum(now time.Time) {
	if !features().LyricsSingleFileAlbum {
		if p.singleFileAlbumActive() || p.singleFileAlbum.phase != singleFileAlbumIdle {
			p.resetSingleFileAlbum()
		}
		return
	}
	p.ensureSingleFileAlbumChannels()
	identity, eligible := singleFileAlbumIdentityOf(p.cur)
	st := &p.singleFileAlbum
	if !eligible {
		if st.hasIdentity || st.phase != singleFileAlbumIdle {
			p.resetSingleFileAlbum()
		}
		return
	}
	if !st.hasIdentity || !st.identity.same(identity) {
		if st.recognizeStop != nil {
			st.recognizeStop()
		}
		if st.lyricsStop != nil {
			st.lyricsStop()
		}
		generation := st.generation + 1
		*st = singleFileAlbumPollerState{
			generation:  generation,
			identity:    identity,
			hasIdentity: true,
			trackIndex:  -1,
		}
		clearSingleFileAlbumSuppression()
	}

	switch st.phase {
	case singleFileAlbumIdle:
		account, ok := userKeyTranslateAccount(userKeyServiceLLM)
		if !ok {
			clearSingleFileAlbumSuppression()
			return
		}
		p.startSingleFileAlbumRecognition(now, account)
	case singleFileAlbumRecognizing:
		setSingleFileAlbumSuppression(st.identity)
		p.writeSingleFileAlbumSnapshot(singleFileAlbumEmptyEntry(p.cur.Duration))
		if st.attempts > 0 && !st.retryAt.IsZero() && !now.Before(st.retryAt) {
			account, ok := userKeyTranslateAccount(userKeyServiceLLM)
			if !ok {
				p.declineSingleFileAlbum("LLM is no longer configured")
				return
			}
			p.startSingleFileAlbumRecognition(now, account)
		}
	case singleFileAlbumReady:
		setSingleFileAlbumSuppression(st.identity)
		p.syncSingleFileAlbumTrack(now)
	case singleFileAlbumDeclined:
		clearSingleFileAlbumSuppression()
	}
}

func (p *poller) startSingleFileAlbumRecognition(now time.Time, account userKeyAccount) {
	ctx := p.ctx
	if ctx == nil {
		ctx = context.Background()
	}
	ctx, cancel := context.WithTimeout(ctx, singleFileAlbumRecognitionTimeout)
	p.singleFileAlbum.attempts++
	p.singleFileAlbum.retryAt = time.Time{}
	p.singleFileAlbum.recognizeStop = cancel
	p.singleFileAlbum.phase = singleFileAlbumRecognizing
	setSingleFileAlbumSuppression(p.singleFileAlbum.identity)
	generation := p.singleFileAlbum.generation
	identity := p.singleFileAlbum.identity
	input := singleFileAlbumInputFor(p.cur, now)
	done := p.singleFileAlbumRecognizeDoneCh
	go func() {
		client := &http.Client{
			Timeout: llmRequestTimeout,
			CheckRedirect: func(*http.Request, []*http.Request) error {
				return http.ErrUseLastResponse
			},
		}
		plan, isAlbum, err := recognizeSingleFileAlbumForPoller(ctx, client, account, input)
		result := singleFileAlbumRecognitionResult{
			generation: generation,
			identity:   identity,
			plan:       plan,
			isAlbum:    isAlbum,
			err:        err,
		}
		select {
		case done <- result:
		default:
		}
	}()
}

func (p *poller) applySingleFileAlbumRecognition(result singleFileAlbumRecognitionResult, now time.Time) {
	st := &p.singleFileAlbum
	if result.generation != st.generation || !st.hasIdentity || !result.identity.same(st.identity) ||
		st.phase != singleFileAlbumRecognizing {
		return
	}
	current, ok := singleFileAlbumIdentityOf(p.cur)
	if !ok || !current.same(st.identity) {
		return
	}
	if st.recognizeStop != nil {
		st.recognizeStop()
		st.recognizeStop = nil
	}
	if result.err != nil {
		if st.attempts >= singleFileAlbumRecognitionRetries {
			p.declineSingleFileAlbum("recognition failed repeatedly")
			return
		}
		st.retryAt = now.Add(singleFileAlbumRetryDelay)
		log.Printf("single-file album: identify failed for %s (%.0fs), will retry", p.cur.Artist, p.cur.Duration)
		return
	}
	if !result.isAlbum || !result.plan.IsAlbum {
		p.declineSingleFileAlbum("not identified as a single-file album")
		return
	}
	st.phase = singleFileAlbumReady
	setSingleFileAlbumSuppression(st.identity)
	st.plan = result.plan
	st.trackIndex = -1
	st.entry = enrichEntry{}
	st.lyricsPending = false
	log.Printf("single-file album: %s - %s, %d tracks, %.0fs source=%s", result.plan.Artist, result.plan.Album,
		len(result.plan.Tracks), result.plan.TotalDurationSecs, result.plan.Source)
	p.syncSingleFileAlbumTrack(now)
}

func (p *poller) declineSingleFileAlbum(reason string) {
	st := &p.singleFileAlbum
	if st.recognizeStop != nil {
		st.recognizeStop()
		st.recognizeStop = nil
	}
	st.phase = singleFileAlbumDeclined
	st.retryAt = time.Time{}
	clearSingleFileAlbumSuppression()
	log.Printf("single-file album: fallback to normal track lookup for %s (%s)", p.cur.Artist, reason)
}

func singleFileAlbumPositionAt(s snapshot, now time.Time) float64 {
	position := s.Position
	if s.Playing && !s.AnchorTS.IsZero() && s.Rate > 0 {
		position += now.Sub(s.AnchorTS).Seconds() * s.Rate
	}
	if position < 0 {
		return 0
	}
	if s.Duration > 0 && position > s.Duration {
		return s.Duration
	}
	return position
}

func (p *poller) syncSingleFileAlbumTrack(now time.Time) {
	st := &p.singleFileAlbum
	index, _, _, _, duration, ok := singleFileAlbumTrackAt(st.plan, singleFileAlbumPositionAt(p.cur, now))
	if !ok {
		return
	}
	if st.trackIndex == index {
		p.writeSingleFileAlbumSnapshot(st.entry)
		return
	}
	if st.lyricsStop != nil {
		st.lyricsStop()
		st.lyricsStop = nil
	}
	st.searchID++
	st.trackIndex = index
	st.entry = singleFileAlbumEntryWithDisplayMetadata(singleFileAlbumEmptyEntry(duration), st.plan, index)
	st.lyricsPending = true
	p.writeSingleFileAlbumSnapshot(st.entry)
	p.startSingleFileAlbumLyrics(index, duration)
}

func (p *poller) startSingleFileAlbumLyrics(index int, duration float64) {
	ctx := p.ctx
	if ctx == nil {
		ctx = context.Background()
	}
	ctx, cancel := context.WithTimeout(ctx, singleFileAlbumSearchTimeout)
	p.singleFileAlbum.lyricsStop = cancel
	generation := p.singleFileAlbum.generation
	identity := p.singleFileAlbum.identity
	searchID := p.singleFileAlbum.searchID
	plan := p.singleFileAlbum.plan
	key := enrichKey(p.cur.Artist, p.cur.Title, p.cur.Album)
	done := p.singleFileAlbumLyricsDoneCh
	go func() {
		entry := searchSingleFileAlbumLyricsForPoller(ctx, key, plan, index, duration)
		result := singleFileAlbumLyricsResult{
			generation: generation,
			identity:   identity,
			searchID:   searchID,
			trackIndex: index,
			entry:      entry,
		}
		select {
		case done <- result:
		default:
		}
	}()
}

func (p *poller) applySingleFileAlbumLyrics(result singleFileAlbumLyricsResult, now time.Time) {
	st := &p.singleFileAlbum
	if result.generation != st.generation || !st.hasIdentity || !result.identity.same(st.identity) ||
		st.phase != singleFileAlbumReady || result.searchID != st.searchID {
		return
	}
	current, ok := singleFileAlbumIdentityOf(p.cur)
	if !ok || !current.same(st.identity) {
		return
	}
	index, _, _, _, _, ok := singleFileAlbumTrackAt(st.plan, singleFileAlbumPositionAt(p.cur, now))
	if !ok || index != result.trackIndex || !st.lyricsPending {
		return
	}
	if st.lyricsStop != nil {
		st.lyricsStop()
		st.lyricsStop = nil
	}
	st.entry = singleFileAlbumEntryWithDisplayMetadata(result.entry, st.plan, result.trackIndex)
	st.lyricsPending = false
	p.writeSingleFileAlbumSnapshot(st.entry)
}

func (p *poller) writeSingleFileAlbumSnapshot(entry enrichEntry) {
	key := enrichKey(p.cur.Artist, p.cur.Title, p.cur.Album)
	if key == "" {
		return
	}
	if !isEnrichPlayingKey(key) {
		storeEnrichPlayingKey(key)
	}
	writePlayingEntryValue(key, entry)
}
