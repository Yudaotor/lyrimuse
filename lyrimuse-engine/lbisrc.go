package main

import (
	"context"
	"log"
	"maps"
	"sync"
	"sync/atomic"
	"time"
)

// 提交 ListenBrainz 时按 ISRC 现查 MusicBrainz 录音。补扫(songentitymb.go)只在后台定时轮,新歌第一次交的时候多半还没轮到,
// 那条收听就只带了 isrc、没有 recording_mbid。这里在发出去之前补一次:载荷带着 isrc、还没有 recording_mbid、补扫文件里也没有
// 这个号的结论时,问一次 MusicBrainz(排 musicbrainzThrottle),结论并进补扫文件,补扫不再重问。
//
// 提交只等 lbLookupBudget;没等到就按原样交,查询接着跑完(最多 lbLookupFetchTimeout)写进文件,同一首随后的提交
// (playing_now 之后的完成收听、待重发)用得上。问不成(限速、断网)lbISRCBackoff 内不再问。见 12 章决策 146。

// lbISRCLookup 是真去问的那一步,单测替换。
var lbISRCLookup = lookupMBRecording

const lbISRCBackoff = 2 * time.Minute

var (
	lbISRCInflightMu  sync.Mutex
	lbISRCInflight    = map[string]chan struct{}{}
	lbISRCInflightWG  sync.WaitGroup
	lbISRCBackoffTill atomic.Int64 // UnixNano
)

func lbISRCBackingOff() bool { return time.Now().UnixNano() < lbISRCBackoffTill.Load() }

// lbPayloadISRC:载荷里要现查的号;已经带了 recording_mbid 的不查。
func lbPayloadISRC(m lbTrackMeta) string {
	code, _ := m.AdditionalInfo["isrc"].(string)
	if code == "" {
		return ""
	}
	if have, _ := m.AdditionalInfo["recording_mbid"].(string); have != "" {
		return ""
	}
	return code
}

// prefetchISRCRecording:补扫文件里还没有这个号的结论时现查一次,最多等 lbLookupBudget。
func prefetchISRCRecording(ctx context.Context, m lbTrackMeta) {
	code := lbPayloadISRC(m)
	if code == "" {
		return
	}
	if _, known := mbRecordingRecord(code); known || lbISRCBackingOff() {
		return
	}
	budget := lbLookupBudget(ctx)
	if budget <= 0 {
		return
	}
	done := startISRCLookup(code)
	timer := time.NewTimer(budget)
	defer timer.Stop()
	select {
	case <-done:
	case <-timer.C:
	case <-ctx.Done():
	}
}

// startISRCLookup 在后台问一个号,同一个号同时只问一次;返回的通道在结论写好(或问不成)之后关上。
func startISRCLookup(code string) <-chan struct{} {
	lbISRCInflightMu.Lock()
	defer lbISRCInflightMu.Unlock()
	if ch, ok := lbISRCInflight[code]; ok {
		return ch
	}
	ch := make(chan struct{})
	lbISRCInflight[code] = ch
	lbISRCInflightWG.Add(1)
	go func() {
		defer lbISRCInflightWG.Done()
		defer func() {
			lbISRCInflightMu.Lock()
			delete(lbISRCInflight, code)
			lbISRCInflightMu.Unlock()
			close(ch)
		}()
		ctx, cancel := context.WithTimeout(context.Background(), lbLookupFetchTimeout)
		defer cancel()
		rec, ok := lbISRCLookup(ctx, code)
		if !ok {
			lbISRCBackoffTill.Store(time.Now().Add(lbISRCBackoff).UnixNano())
			log.Printf("listenbrainz: musicbrainz isrc lookup for %s failed, submitting without recording_mbid for %s", code, lbISRCBackoff)
			return
		}
		rec.Checked = time.Now().Unix()
		if err := storeMBRecording(code, rec); err != nil {
			log.Printf("listenbrainz: store musicbrainz isrc lookup: %v", err)
		}
	}()
	return ch
}

// withISRCRecording 按补扫文件里这个号的结论补上 recording_mbid,和那条录音署名的 artist_mbids(只在 recording_mbid
// 就是这条录音、载荷还没有 artist_mbids 时)。ISRC 唯一命中的录音是这次播放的那一份,署名也就是这份录音的歌手,
// 跟 recording_mbid 一样可信。不改入参。
func withISRCRecording(m lbTrackMeta) lbTrackMeta {
	code, _ := m.AdditionalInfo["isrc"].(string)
	rec, _ := mbRecordingRecord(code)
	if rec.Recording == "" {
		return m
	}
	have, _ := m.AdditionalInfo["recording_mbid"].(string)
	if have != "" && have != rec.Recording {
		return m
	}
	_, hasArtists := m.AdditionalInfo["artist_mbids"]
	addArtists := !hasArtists && len(rec.Artists) > 0
	if have != "" && !addArtists {
		return m
	}
	info := make(map[string]any, len(m.AdditionalInfo)+2)
	maps.Copy(info, m.AdditionalInfo)
	info["recording_mbid"] = rec.Recording
	if addArtists {
		info["artist_mbids"] = rec.Artists
	}
	m.AdditionalInfo = info
	return m
}
