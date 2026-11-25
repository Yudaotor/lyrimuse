package main

import (
	"log"
	"slices"
	"time"
)

// 纯音乐依据只有 LRCLIB 的条目:照样按纯音乐显示,隔几天全源补搜一次。
//
// LRCLIB 的 instrumental 多是上传者交的空记录(批量上传工具对没找到词的曲目也发一条),有人声的歌也被标上;别的源都没给词
// 时这一条原来永远停在纯音乐,补空、扫库都跳过它。现在标纯音乐那一刻记下依据是不是只有 LRCLIB(InstrumentalLRCLIBOnly),
// 是的话补空按 lrclibInstrumentalRecheckDue 隔几天再查,最多 lrclibInstrumentalRecheckMax 次;哪一次别的源给了能用的词就换上、
// 撤掉标记(retryLyricsUpgradeWith),别的源也说纯音乐就不再查。Apple Music 等播放器说的、用户手标的、本地歌名就是伴奏版的、
// 别的源也说纯音乐的都不进来。见 09 章决策 426。

const (
	lrclibInstrumentalRecheckInterval = 7 * 24 * time.Hour
	lrclibInstrumentalRecheckMax      = 3
)

// instrumentalRestsOnLRCLIB:这一轮的纯音乐结论只有 LRCLIB 一家的说法 —— 有纯音乐标记,每一条都记在 LRCLIB 头上、不是播放器给的、
// 这一轮也没有别的源附和(instrumentalSeconded),本地歌名专辑也不像伴奏版。
func instrumentalRestsOnLRCLIB(scored []scoredLyricCandidateResult, title, album string) bool {
	found := false
	for _, c := range scored {
		if !c.Instrumental {
			continue
		}
		if c.Source != lyricSourceLRCLIB || c.PlayerInstrumental || c.instrumentalSeconded {
			return false
		}
		found = true
	}
	return found && !localIsInstrumentalVersion(title, album)
}

// lrclibInstrumentalRecheckDue:这一条该为「纯音乐依据只有 LRCLIB」再补搜一次了。起算点同补空:上次补空尝试和当初解析里更晚的那个。
func lrclibInstrumentalRecheckDue(e enrichEntry, now time.Time) bool {
	if !e.Instrumental || !e.InstrumentalLRCLIBOnly || !e.Lyrics.IsZero() || e.ManualLyrics ||
		e.InstrumentalRecheckCount >= lrclibInstrumentalRecheckMax {
		return false
	}
	return now.Unix()-max(e.TS, e.LyricsFillTS) >= int64(lrclibInstrumentalRecheckInterval/time.Second)
}

// decisionRestsOnLRCLIBInstrumental:存量条目那一轮的判决里,纯音乐标记只有 LRCLIB 的、不是播放器给的,也没选出胜者。
// 那一轮别的源也说纯音乐时标记只记在排第一的 LRCLIB 头上,判决里看不出来;这种条目补搜一次就会认出来、不再查。
func decisionRestsOnLRCLIBInstrumental(d *lyricsDecision) bool {
	if d == nil || d.Winner != "" {
		return false
	}
	found := false
	for _, c := range d.Candidates {
		if !c.Instrumental {
			continue
		}
		if c.Source != lyricSourceLRCLIB || c.PlayerInstrumental {
			return false
		}
		found = true
	}
	return found
}

// migrateLRCLIBInstrumentalRecheck:标记早于 InstrumentalLRCLIBOnly 的存量纯音乐条目,按最近一轮判决的候选明细(旁路文件,
// withDecisionDetails)补记这个记号。只加记号,纯音乐标记本身不动;用户撤过标记的、手改过的、有词的、本地就是伴奏版的不碰。
//
// 跟别的存量修复一样挂水位、只跑一次(新标的在标那一刻就记了)。读旁路文件不压在 enrichMu 里。
func migrateLRCLIBInstrumentalRecheck() {
	scope := migrationScopeOf(migrationLRCLIBInstrumentalRecheck, migrationLRCLIBInstrumentalRecheckVersion)
	if scope.skip() {
		return
	}
	type pending struct {
		key string
		d   *lyricsDecision
	}
	var list []pending
	enrichMu.Lock()
	for k, e := range scope.entries() {
		if lrclibInstrumentalRecheckCandidate(k, e) {
			list = append(list, pending{k, e.LyricsDecision})
		}
	}
	enrichMu.Unlock()
	var hit []string
	for _, p := range list {
		if decisionRestsOnLRCLIBInstrumental(withDecisionDetails(p.key, p.d)) {
			hit = append(hit, p.key)
		}
	}
	marked := 0
	enrichMu.Lock()
	for _, k := range hit {
		e, ok := enrichCache[k]
		if !ok || !lrclibInstrumentalRecheckCandidate(k, e) {
			continue
		}
		e.InstrumentalLRCLIBOnly = true
		enrichCache[k] = e
		marked++
	}
	if marked > 0 {
		enrichDirty = true
	}
	enrichMu.Unlock()
	slices.Sort(hit)
	log.Printf("lrclib instrumental recheck: checked %d instrumental entries, %d rest on lrclib alone and get re-searched every %v (at most %d times)%s",
		len(list), marked, lrclibInstrumentalRecheckInterval, lrclibInstrumentalRecheckMax, foreignWordTimingExamples(hit))
	if marked > 0 {
		saveEnrichCache()
	}
	scope.markDone(migrationLRCLIBInstrumentalRecheck, migrationLRCLIBInstrumentalRecheckVersion)
}

// lrclibInstrumentalRecheckCandidate:存量修复要看判决的那些条目(自动标的、没词、还没记号)。
func lrclibInstrumentalRecheckCandidate(key string, e enrichEntry) bool {
	if !e.Instrumental || e.InstrumentalLRCLIBOnly || e.InstrumentalCleared || e.ManualLyrics || !e.Lyrics.IsZero() || e.LyricsDecision == nil {
		return false
	}
	_, title, album := splitEnrichKey(key)
	return !localIsInstrumentalVersion(title, album)
}
