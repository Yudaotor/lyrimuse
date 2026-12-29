package main

import (
	"log"
	"strings"
)

const (
	// migrationKuwoDurationMismatch:resetKuwoDurationMismatchLyrics 的水位。
	migrationKuwoDurationMismatch        = "kuwo_duration_mismatch"
	migrationKuwoDurationMismatchVersion = 1
)

// lyricsWinnerKuwoDurationOff:产生现在这份歌词的那一槽判决(d,要带明细,见 withDecisionDetails)里冠军是酷我、就是现在的来源,
// 冠军那条自报的曲长跟那一轮按的时长(判决里记的,没有用条目的 ResolvedDurationSecs)对不上 sourceDurationFits —— 现在的挑选闸
// (kuwoCandidateScore)不会再挑它。哪边不知道时长(sourceDurationFits 不下结论)、判决里找不到冠军那一条的不算。
func lyricsWinnerKuwoDurationOff(e enrichEntry, d *lyricsDecision) bool {
	if d == nil || d.Winner != lyricSourceKuwo || e.LyricsSource != lyricSourceKuwo {
		return false
	}
	local := d.DurationSecs
	if local <= 0 {
		local = e.ResolvedDurationSecs
	}
	for _, c := range d.Candidates {
		if c.Source == d.Winner && !c.Instrumental && !c.TrackFoundNoLyrics {
			return !sourceDurationFits(local, c.SourceReportedDurationSecs)
		}
	}
	return false
}

// resetKuwoDurationMismatchLyrics:启动迁移。冠军是酷我、酷我那条的曲长超出现在挑选闸的条目(lyricsWinnerKuwoDurationOff),
// 歌词那一族清成没解析过,交给补空扫描和播放时重新自动匹配;有别家互证的同样清:互证的是正文,时间轴仍是另一次录音的。
// 动得了的范围同 resetUncorroboratedKuwoLyrics(kuwoLyricsResetCandidate),位置紧跟它。见 09 章决策 441。
func resetKuwoDurationMismatchLyrics() {
	scope := migrationScopeOf(migrationKuwoDurationMismatch, migrationKuwoDurationMismatchVersion).wholeLibraryOnly()
	if scope.skip() {
		return
	}
	pins := lyricsPinnedKeys()
	var list []lyricsResetPending
	enrichMu.Lock()
	for k, e := range scope.entries().all() {
		if kuwoLyricsResetCandidate(e, pins[k]) {
			list = append(list, lyricsResetPending{k, e})
		}
	}
	enrichMu.Unlock()
	reset, files := resetWinnersWhere(list, pins, kuwoLyricsResetCandidate, lyricsWinnerKuwoDurationOff)
	log.Printf("kuwo duration mismatch: checked %d kuwo entries, reset %d whose kuwo duration is off by more than the pick gate for a new match, removed %d lyrics files: %s",
		len(list), len(reset), files, strings.Join(reset, "; "))
	scope.markDone(migrationKuwoDurationMismatch, migrationKuwoDurationMismatchVersion)
}
