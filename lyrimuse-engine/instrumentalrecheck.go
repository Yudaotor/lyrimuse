package main

import (
	"log"
	"slices"
	"time"
)

// 纯音乐依据只有一家、而这一家的说法靠不住(instrumentalRecheckSources)的条目:照样按纯音乐显示,隔几天全源补搜一次。
//
// LRCLIB 的 instrumental 多是上传者交的空记录(批量上传工具对没找到词的曲目也发一条),有人声的歌也被标上;酷狗的是搜索结果
// 那一行的语种标签,挑中的那一行可能不是在放的这一条录音;咪咕的是歌词文件里的占位句,伴奏版的条目歌名里粘着「纯音乐」、版本闸
// 认不出,能对照时八成说错。别的源都没给词时这一条原来永远停在纯音乐,补空、扫库都跳过它。现在
// 标纯音乐那一刻记下依据是不是只有这样的一家(InstrumentalOneSource),是的话补空按 instrumentalRecheckDue 隔几天再查,最多
// instrumentalRecheckMax 次;哪一次别的源给了能用的词就换上、撤掉标记(retryLyricsUpgradeWith),别的源也说纯音乐就不再查。
// Apple Music 等播放器说的、用户手标的、本地歌名就是伴奏版的、别的源也说纯音乐的都不进来。见 09 章决策 426、432、455。

// instrumentalRecheckSources:纯音乐说法要隔几天补搜核实的源。
var instrumentalRecheckSources = []string{lyricSourceLRCLIB, lyricSourceKugou, lyricSourceMigu}

const (
	instrumentalRecheckInterval = 7 * 24 * time.Hour
	instrumentalRecheckMax      = 3
)

// instrumentalRestsOnOneSource:这一轮的纯音乐结论只有 instrumentalRecheckSources 里一家的说法 —— 有纯音乐标记,每一条都记在这样的
// 一家头上、不是播放器给的、这一轮也没有别的源附和(instrumentalSeconded),本地歌名专辑也不像伴奏版。标记记在不算一整家的
// 来源(wholeSource)头上时同样算:它排在各内置来源之后,记在它头上就是没有一个算一整家的来源这么说。
func instrumentalRestsOnOneSource(scored []scoredLyricCandidateResult, title, album string) bool {
	reg := lyricProviders()
	src := ""
	for _, c := range scored {
		if !c.Instrumental {
			continue
		}
		recheck := slices.Contains(instrumentalRecheckSources, c.Source) || !reg.wholeSource(c.Source)
		if !recheck || c.PlayerInstrumental || c.instrumentalSeconded || (src != "" && c.Source != src) {
			return false
		}
		src = c.Source
	}
	return src != "" && !localIsInstrumentalVersion(title, album)
}

// instrumentalRecheckDue:这一条该为「纯音乐依据只有一家」再补搜一次了。起算点同补空:上次补空尝试和当初解析里更晚的那个。
func instrumentalRecheckDue(e enrichEntry, now time.Time) bool {
	if !e.Instrumental || !e.InstrumentalOneSource || !e.Lyrics.IsZero() || e.ManualLyrics ||
		e.InstrumentalRecheckCount >= instrumentalRecheckMax {
		return false
	}
	return now.Unix()-max(e.TS, e.LyricsFillTS) >= int64(instrumentalRecheckInterval/time.Second)
}

// decisionRestsOnOneSourceInstrumental:存量条目那一轮的判决里,纯音乐标记只有 instrumentalRecheckSources 里一家的、不是播放器给的,
// 也没选出胜者。那一轮别的源也说纯音乐时标记只记在排第一的那家头上,判决里看不出来;这种条目补搜一次就会认出来、不再查。
func decisionRestsOnOneSourceInstrumental(d *lyricsDecision) bool {
	if d == nil || d.Winner != "" {
		return false
	}
	src := ""
	for _, c := range d.Candidates {
		if !c.Instrumental {
			continue
		}
		if !slices.Contains(instrumentalRecheckSources, c.Source) || c.PlayerInstrumental || (src != "" && c.Source != src) {
			return false
		}
		src = c.Source
	}
	return src != ""
}

// migrateInstrumentalRecheck:标记早于 InstrumentalOneSource 的存量纯音乐条目,按最近一轮判决的候选明细(旁路文件,
// withDecisionDetails)补记这个记号。只加记号,纯音乐标记本身不动;用户撤过标记的、手改过的、有词的、本地就是伴奏版的不碰。
//
// 跟别的存量修复一样挂水位、只跑一次(新标的在标那一刻就记了)。读旁路文件不压在 enrichMu 里。
func migrateInstrumentalRecheck() {
	scope := migrationScopeOf(migrationInstrumentalRecheck, migrationInstrumentalRecheckVersion)
	if scope.skip() {
		return
	}
	type pending struct {
		key string
		d   *lyricsDecision
	}
	var list []pending
	enrichMu.Lock()
	for k, e := range scope.entries().all() {
		if instrumentalRecheckCandidate(k, e) {
			list = append(list, pending{k, e.LyricsDecision})
		}
	}
	enrichMu.Unlock()
	var hit []string
	for _, p := range list {
		if decisionRestsOnOneSourceInstrumental(withDecisionDetails(p.key, p.d)) {
			hit = append(hit, p.key)
		}
	}
	marked := 0
	enrichMu.Lock()
	for _, k := range hit {
		e, ok := enrichCache.get(k)
		if !ok || !instrumentalRecheckCandidate(k, e) {
			continue
		}
		e.InstrumentalOneSource = true
		enrichCache.set(k, e)
		marked++
	}
	if marked > 0 {
		enrichDirty = true
	}
	enrichMu.Unlock()
	slices.Sort(hit)
	log.Printf("instrumental recheck: checked %d instrumental entries, %d rest on one source (%v) and get re-searched every %v (at most %d times)%s",
		len(list), marked, instrumentalRecheckSources, instrumentalRecheckInterval, instrumentalRecheckMax, foreignWordTimingExamples(hit))
	if marked > 0 {
		saveEnrichCache()
	}
	scope.markDone(migrationInstrumentalRecheck, migrationInstrumentalRecheckVersion)
}

// instrumentalRecheckCandidate:存量修复要看判决的那些条目(自动标的、没词、还没记号、没补搜过)。补搜过又没了记号的,是补搜那一轮
// 认出别的源也说纯音乐:判决里只看得到排第一的那条标记,看不出这一点,再补记就推翻了那一轮的结论。
func instrumentalRecheckCandidate(key string, e enrichEntry) bool {
	if !e.Instrumental || e.InstrumentalOneSource || e.InstrumentalRecheckCount > 0 || e.InstrumentalCleared || e.ManualLyrics ||
		!e.Lyrics.IsZero() || e.LyricsDecision == nil {
		return false
	}
	_, title, album := splitEnrichKey(key)
	return !localIsInstrumentalVersion(title, album)
}
