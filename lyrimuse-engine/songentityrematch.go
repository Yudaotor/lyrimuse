package main

import (
	"log/slog"
	"sort"
	"strings"
	"time"
)

// shareFollowWriting:歌词同步开着时,一条写法刚由「重新自动匹配」或后台重评、升级重试、补空、全量扫库定下歌词之后,它所在
// 共享组的其余写法跟着用这一条现在那份(18 章决策 33、34)。规则同跟着校准换词(sharePinnedGroup):对方钉着、标了纯音乐、手改或采纳的、歌词正是同一首歌一份校准
// 对着的(读穿着那个偏移)不动,不变式 6 前四条照样护着(songPlanKeep);换之前写留底,出处记 song-entity-share、reused_from
// 记这一条。组里有手改原件时不跟:那时这一组按手改同步。关着「算法更新后重新选择」时已经有词的不换,只补没词的。
// 返回跟着换了的写法。
func shareFollowWriting(key string, now time.Time) []string {
	return shareFollowWritingCapturing(key, now, nil)
}

// shareFollowWritingCapturing 同 shareFollowWriting;undo 非 nil(手动重新匹配)时把跟着换了的写法改之前的条目、留底、判决旁路记进去。
func shareFollowWritingCapturing(key string, now time.Time, undo *enrichUndoRecord) []string {
	if !songEntitySharing() {
		return nil
	}
	pins, content := lyricsPinSnapshot() // 读文件,拿 enrichMu 之前取
	enrichMu.Lock()
	src, ok := enrichCache.get(key)
	if !ok || src.Song == "" || src.Instrumental || src.ManualLyrics || songSharePickHeld(src) ||
		songOffsetFingerprint(src.Lyrics.String(), src.LyricsYRC.String()) == "" {
		enrichMu.Unlock()
		return nil
	}
	var mates []string
	snap := newEnrichMap(0)
	for k, e := range enrichCache.all() {
		if e.Song != src.Song || e.SongShare != src.SongShare {
			continue
		}
		if songShareManualOriginal(e) {
			enrichMu.Unlock()
			return nil
		}
		if k != key {
			mates = append(mates, k)
			snap.set(k, e)
		}
	}
	calibrated := songShareCalibrationsLocked(pins, content)
	enrichMu.Unlock()
	if len(mates) == 0 {
		return nil
	}
	sort.Strings(mates)
	dir := decisionSidecarDir()
	to := songPlanLyricsFor(key, src.Lyrics.String(), src.LyricsYRC.String(), src.LyricsSource, false, false, src.LyricsDecisionApplied, dir)
	own := map[string]*songPlanLyrics{}
	for _, k := range mates {
		e := snap.at(k)
		own[k] = songPlanLyricsFor(k, e.Lyrics.String(), e.LyricsYRC.String(), e.LyricsSource, false, pins[k], e.LyricsDecisionApplied, dir)
	}

	enrichMu.Lock()
	defer enrichMu.Unlock()
	// 两次持锁之间这一条可能被存成手改、采纳、标了纯音乐或者拆开了:照抄的话手改标记会被抄给组里别的写法(它们成了假的原件),
	// 或者把词同步进已经不在一个实体里的写法。
	live, ok := enrichCache.get(key)
	if !ok || songOffsetFingerprint(live.Lyrics.String(), live.LyricsYRC.String()) != to.fp || live.Song != src.Song ||
		live.SongShare != src.SongShare || live.Instrumental || live.ManualLyrics || songSharePickHeld(live) {
		return nil
	}
	var changed []string
	kept := 0
	upgrade := features().LyricsAutoUpgrade
	for _, k := range mates {
		e, ok := enrichCache.get(k)
		if !ok || pins[k] || e.Instrumental || e.ManualLyrics || songSharePickHeld(e) || calibrated.holds(e) ||
			e.Song != src.Song || e.SongShare != src.SongShare {
			continue
		}
		fp := songOffsetFingerprint(e.Lyrics.String(), e.LyricsYRC.String())
		if fp == to.fp || fp != songOffsetFingerprint(snap.at(k).Lyrics.String(), snap.at(k).LyricsYRC.String()) {
			continue
		}
		if cur := own[k]; cur != nil && (!upgrade || songPlanKeep(cur, to, false) != "") {
			kept++
			continue
		}
		if !songShareAutoWriteAllowedLocked(k, now) {
			continue
		}
		undo.captureFollowerLocked(k)
		if _, err := writeSongSharePre(k, e, to.fp, now); err != nil {
			slog.Error("song entities: back up before following a rematch", "key", k, "err", err)
			undo.dropLocked(k)
			continue
		}
		songShareCopyPinned(&e, live, key, now)
		enrichCache.set(k, e)
		cancelInFlightEnrichLocked(k)
		changed = append(changed, k)
	}
	if len(changed) > 0 {
		markEnrichEditedLocked(false, changed...)
		enrichDirty = true
		undo.followedLocked(changed)
	}
	slog.Info("song entities: share group followed a version", "from", key, "changed", len(changed), "kept", kept)
	return changed
}

// shareFollowAfterSwap:后台那几条路径(rescoreLyricsWith / retryLyricsUpgradeWith,不是手动重新匹配)给 key 换了词、落了盘
// 之后调:共享组跟上,跟上的落盘、导出、通知重推。
func shareFollowAfterSwap(key string) {
	if changed := shareFollowWriting(key, time.Now()); len(changed) > 0 {
		flushShareChanges(changed)
	}
}

// songShareFollower:这条写法现在的歌词是从同一首歌别的写法同步来的(出处 song-entity-share:按组重搜、跟着校准、跟着别的写法、
// 手改副本)。后台给这种写法换了词不让共享组跟着它:两条名字不同的写法各自重评可能搜出不同的冠军,互相跟会来回换;交给
// 每天建表那一轮按组的代表名重搜统一。
func songShareFollower(e enrichEntry) bool {
	return e.LyricsEntityOrigin != "" ||
		(e.LyricsDecisionApplied != nil && e.LyricsDecisionApplied.Path == lyricsDecisionPathSongEntityShare)
}

// importPredatesSongShare:导入歌词文件夹、状态记录作废时用。key 这条写法的歌词还是同步写进去那份(有留底、指纹对得上),
// 文件夹里这组文件的正文、逐字跟留底里同步之前那份一样:是同步之前导出、之后没更新过的旧文件,不导入。调用方持 enrichMu。
//
// wordSame:逐字文件是不是按 pre 这份导出的(各种格式比明文,见 importedWordFileUnchanged)。
func importPredatesSongShare(key string, e enrichEntry, body func(suffix string) (string, bool), wordSame func(pre enrichEntry, fileYRC string) bool) bool {
	pre, ok := songShareRestorable(key, e)
	if !ok {
		return false
	}
	lrc, hasLRC := body(".lrc")
	yrc, hasYRC := body(".yrc")
	if !hasLRC && !hasYRC {
		return false
	}
	// 括号背景人声接回去的写法(parenBGFileForm)同样算那一份。
	fileLRC, fileYRC := pre.Lyrics.String(), pre.LyricsYRC.String()
	if !pre.LyricsBG.IsZero() {
		fileLRC, fileYRC = parenBGFileForm(pre.LyricsSource, fileLRC, fileYRC, pre.LyricsBG.String())
	}
	return (!hasLRC || pre.Lyrics.EqualString(lrc) || lrc == fileLRC) &&
		(!hasYRC || pre.LyricsYRC.EqualString(yrc) || yrc == fileYRC || wordSame(pre, fileYRC)) &&
		(lrc != "" || yrc != "")
}

// shareImportedEditsLocked:歌词同步开着时,歌词文件夹里被用户改过的那几条(导入时状态记录确认导出之后改过、正文或逐字真的变了)
// 按手改处理:标上手改,像歌词管理保存手改一样同步到整首歌(shareManualEditLocked,18 章决策 35)。不这样做的话,它只是这一条
// 写法的歌词变了,下一次建表那一组会被重搜、用户改的词被整组那一份盖掉。返回跟着改了的写法(不含 keys 本身)。调用方持 enrichMu。
func shareImportedEditsLocked(keys []string, now time.Time) []string {
	if len(keys) == 0 || !songEntitySharing() {
		return nil
	}
	// 先把改过的几条全部标成原件,再逐条同步:边标边同步的话,同一组里改成不同内容的两条,后一条还没标上就被前一条盖掉,
	// 轮到它时已经是前一条的副本,用户对它的修改就没了。两条都是原件时互相跳过,留成两份手改交给用户选(决策 31)。
	var edited []string
	for _, k := range keys {
		e, ok := enrichCache.get(k)
		if !ok || e.Song == "" || strings.TrimSpace(e.Lyrics.String()) == "" {
			continue
		}
		if !e.ManualLyrics || e.LyricsEntityOrigin != "" {
			e.ManualLyrics, e.LyricsEntityOrigin = true, ""
			enrichCache.set(k, e)
			enrichDirty = true
		}
		edited = append(edited, k)
	}
	var changed []string
	for _, k := range edited {
		changed = append(changed, shareManualEditLocked(k, now)...)
	}
	if len(changed) > 0 {
		markEnrichEditedLocked(false, changed...)
		enrichDirty = true
		slog.Info("song entities: synced lyrics edited in the lyrics folder", "edited", len(keys), "synced", len(changed))
	}
	return changed
}
