package main

import (
	"log"
	"slices"
	"strings"
)

const (
	// migrationNameSearchDurationMismatch:resetNameSearchDurationMismatchLyrics 的水位。
	migrationNameSearchDurationMismatch        = "deezer_applemusic_duration_mismatch"
	migrationNameSearchDurationMismatchVersion = 1
	// migrationKugouSodaDurationMismatch:resetKugouSodaDurationMismatchLyrics 的水位。
	migrationKugouSodaDurationMismatch        = "kugou_soda_duration_mismatch"
	migrationKugouSodaDurationMismatchVersion = 1
	// durationMismatchBodySlackSecs:拿正文末句跟曲长比时让出的秒数(尾音、取整)。
	durationMismatchBodySlackSecs = 3.0
	// durationMismatchLocalMisreadRatio:本地时长是源自报的这么多倍以上时,按本地时长读错了算,不看。
	durationMismatchLocalMisreadRatio = 2.0
)

// nameSearchDurationResetSources:名字检索的挑选闸收到 sourceDurationFits 的两家(决策 446)。
var nameSearchDurationResetSources = []string{lyricSourceDeezer, lyricSourceAppleMusic}

// kugouSodaDurationResetSources:搜索挑选闸收到 sourceDurationFits 的另两家。
var kugouSodaDurationResetSources = []string{lyricSourceKugou, lyricSourceSoda}

// durationResetCandidateOf:resetDurationMismatchWinners 要看判决的条目 —— 动得了,歌词是 sources 里的一家给的。
func durationResetCandidateOf(sources []string) func(e enrichEntry, pinned bool) bool {
	return func(e enrichEntry, pinned bool) bool {
		return slices.Contains(sources, e.LyricsSource) && lyricsResetEligible(e, pinned)
	}
}

// durationMismatchLocalUnsure:这条的本地时长说不准是哪一版:标题认得出是 MV(按未知时长去搜的,判决里记的却是视频长度)、
// 没有专辑、带「~durN」的时长消歧条目。
func durationMismatchLocalUnsure(key string) bool {
	if _, ok := durationVariantBaseKey(key); ok {
		return true
	}
	artist, title, album := splitEnrichKey(key)
	if strings.TrimSpace(album) == "" {
		return true
	}
	_, _, unknown, ok := titleSplitIdentity(artist, title)
	return ok && unknown
}

// lyricsWinnerNameSearchDurationOff:产生现在这份歌词的那一槽判决(d,要带明细)里冠军就是现在的来源(调用方已按
// durationResetCandidateOf 筛过来源),冠军那条自报的曲长跟那一轮按的时长对不上 sourceDurationFits,而且现在这份正文
// 不反驳「是另一次录音」:
//   - 正文末句晚于源自报的曲长:报错的是源的时长,词是按更长的那版配的,不算;
//   - 源那条更长时,正文末句要越过本地曲尾才算:没越过的,本地这版放得下整份词,说不清是不是另一版。
//
// 本地时长是源自报的 durationMismatchLocalMisreadRatio 倍以上的不算:读错的是本地时长,见 09 章决策 448。
// 正文读不出时间戳、哪边不知道时长、判决里找不到冠军那一条的不算。
func lyricsWinnerNameSearchDurationOff(e enrichEntry, d *lyricsDecision) bool {
	if d == nil || d.Winner != e.LyricsSource {
		return false
	}
	local := d.DurationSecs
	if local <= 0 {
		local = e.ResolvedDurationSecs
	}
	for _, c := range d.Candidates {
		if c.Source != d.Winner || c.Instrumental || c.TrackFoundNoLyrics {
			continue
		}
		src := c.SourceReportedDurationSecs
		if sourceDurationFits(local, src) || local >= src*durationMismatchLocalMisreadRatio {
			return false
		}
		last, ok := lastLRCTimestampSecs(e.Lyrics.String())
		if !ok || last > src+durationMismatchBodySlackSecs {
			return false
		}
		return src < local || last > local+durationMismatchBodySlackSecs
	}
	return false
}

// resetNameSearchDurationMismatchLyrics:启动迁移,冠军是 Deezer / Apple Music 的那一批(resetDurationMismatchWinners)。
// 位置紧跟 demoteLowConfidenceLyrics:底分的另一次录音先按决策 443 留成纯文本。见 09 章决策 446。
func resetNameSearchDurationMismatchLyrics() {
	resetDurationMismatchWinners(migrationNameSearchDurationMismatch, migrationNameSearchDurationMismatchVersion,
		nameSearchDurationResetSources, "deezer/applemusic")
}

// resetKugouSodaDurationMismatchLyrics:启动迁移,冠军是酷狗 / 汽水的那一批,紧跟 resetNameSearchDurationMismatchLyrics。
// 见 09 章决策 448。
func resetKugouSodaDurationMismatchLyrics() {
	resetDurationMismatchWinners(migrationKugouSodaDurationMismatch, migrationKugouSodaDurationMismatchVersion,
		kugouSodaDurationResetSources, "kugou/soda")
}

// resetDurationMismatchWinners:冠军是 sources 里的一家、那条的曲长超出现在搜索挑选闸的条目(lyricsWinnerNameSearchDurationOff),
// 歌词那一族清成没解析过,交给补空扫描和播放时重新自动匹配。本地时长说不准是哪一版的(durationMismatchLocalUnsure)不看。
// 动得了的范围同决策 441(lyricsResetEligible),清空那半段共用 resetWinnersWhere。只在全库那一遍里跑(决策 447)。
func resetDurationMismatchWinners(name string, version int, sources []string, label string) {
	scope := migrationScopeOf(name, version).wholeLibraryOnly()
	if scope.skip() {
		return
	}
	candidate := durationResetCandidateOf(sources)
	pins := lyricsPinnedKeys() // 读文件,不能压在 enrichMu 里(见 lyricsPinnedKeys 头注)
	var list []lyricsResetPending
	enrichMu.Lock()
	for k, e := range scope.entries().all() {
		if candidate(e, pins[k]) && !durationMismatchLocalUnsure(k) {
			list = append(list, lyricsResetPending{k, e})
		}
	}
	enrichMu.Unlock()
	reset, files := resetWinnersWhere(list, pins, candidate, lyricsWinnerNameSearchDurationOff)
	log.Printf("%s duration mismatch: checked %d entries, reset %d whose duration is off by more than the search pick gate for a new match, removed %d lyrics files: %s",
		label, len(list), len(reset), files, strings.Join(reset, "; "))
	scope.markDone(name, version)
}
