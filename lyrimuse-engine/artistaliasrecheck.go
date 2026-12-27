package main

import (
	"context"
	"log"
	"slices"
	"sort"
	"time"
)

// artistAliasRecheckDelay:常驻进程启动后等多久再重核,不跟启动时那一批请求抢 MusicBrainz 的限速。
const artistAliasRecheckDelay = 2 * time.Minute

// startArtistAliasRecheck:常驻进程启动后调。水位到了就什么都不做。
func startArtistAliasRecheck(ctx context.Context) {
	scope := migrationScopeOf(migrationArtistAliasJudge, migrationArtistAliasJudgeVersion)
	if scope.skip() {
		return
	}
	go func() {
		if !waitBackgroundStart(ctx, artistAliasRecheckDelay) {
			return
		}
		if _, complete := recheckArtistAliases(withMBPatient(withBackgroundOutbound(ctx)), scope); complete {
			scope.markDone(migrationArtistAliasJudge, migrationArtistAliasJudgeVersion)
		}
	}()
}

// recheckArtistAliases 把 artistAliasCache 里存量的中文名按 lookupMusicBrainzChineseAlias 现在的判据重查一遍。旧判据只看
// 搜索首条的分数,认错人的结果落盘后不过期,还写进了条目的 canonical_artist(合并时只在空着才补,不会自己换掉),
// App 的歌手归并也直接读这份缓存。手工表里的写法不重查,它们本来就压过 MusicBrainz。
//
// 范围照迁移水位:全库时重查缓存里每一位;只补扫 lyrics/ 文件夹改过的那几条时,只重查那几首歌的歌手。
//
// 重查结果不同:改缓存(查空的记进 artistAliasRemoved,存盘时从盘上删掉),同一位歌手、canonical_artist 还是旧值的条目
// 一起改成新值(查空就清掉,下次解析再补)。改成非空别名的那种一查到就当场落盘,进程中途退出(低功耗、关机)不丢这一条的进度;
// 查空(作废)的先攒着,整批查完过了「过半作废」这道闸再删:作废的超过一半(至少 recheckMaxRemovedFloor 条)时这批作废一条都不删
// —— 那更像 MusicBrainz 的应答变了形状,不是这么多条都认错了人(同一批里查到的合法更正照旧落盘)。被限流挡下的放回队尾
// 再问(两次之间隔多久见 mbpace.go);别的原因没问成一条就不算完成,下次启动再来。
func recheckArtistAliases(ctx context.Context, scope migrationScope) (changed int, complete bool) {
	var wanted map[string]bool // 补扫时:这几条歌的歌手段(缓存键里那一段)
	if !scope.all {
		wanted = map[string]bool{}
		enrichMu.Lock()
		for k := range scope.entries() {
			artist, _, _ := splitEnrichKey(k)
			wanted[artist] = true
		}
		enrichMu.Unlock()
	}
	artistAliasMu.Lock()
	olds := map[string]string{}
	for raw, v := range artistAliasCache {
		if v == "" || knownArtistAlias(raw) != "" {
			continue
		}
		if wanted != nil && !wanted[cleanMediaTag(raw)] {
			continue
		}
		olds[raw] = v
	}
	artistAliasMu.Unlock()
	raws := make([]string, 0, len(olds))
	for raw := range olds {
		raws = append(raws, raw)
	}
	sort.Strings(raws)

	complete = true
	removed := 0
	var pendingRemovals []string // 作废的先攒着,整批查完过了「过半作废」闸再删
	for queue := slices.Clone(raws); len(queue) > 0; {
		if !waitLowPowerOff(ctx) {
			return changed, false
		}
		raw := queue[0]
		queue = queue[1:]
		v, err := lookupMusicBrainzChineseAlias(ctx, raw)
		if err != nil {
			if ctx.Err() != nil {
				return changed, false
			}
			if mbHeldBack(err) {
				queue = append(queue, raw)
				continue
			}
			complete = false
			continue
		}
		if v == olds[raw] {
			continue
		}
		if v == "" {
			removed++
			pendingRemovals = append(pendingRemovals, raw)
			continue
		}
		// 改成非空别名:当场落盘,进程中途退出不丢。
		if commitArtistAliasRecheck(raw, olds[raw], v) {
			changed++
		}
	}
	if removed >= recheckMaxRemovedFloor && removed*2 > len(raws) {
		log.Printf("artist alias recheck: %d of %d would be dropped, looks like a MusicBrainz response change; kept them all", removed, len(raws))
		return changed, false
	}
	for _, raw := range pendingRemovals {
		if commitArtistAliasRecheck(raw, olds[raw], "") {
			changed++
		}
	}
	return changed, complete
}

// commitArtistAliasRecheck:把这一条重核结果落盘(改缓存值、同步 canonical_artist、存盘),改了返回 true。当场存盘,
// 别攒到整批查完才写:进程中途退出(低功耗、关机)也不丢已经查好的这一条。raw 已被别的路径改过值就跳过。
func commitArtistAliasRecheck(raw, old, v string) bool {
	artistAliasMu.Lock()
	if artistAliasCache[raw] != old {
		artistAliasMu.Unlock()
		return false
	}
	artistAliasCache[raw] = v
	if v == "" {
		artistAliasRemoved[raw] = true
	} else {
		delete(artistAliasRemoved, raw)
	}
	artistAliasDirty = true
	artistAliasMu.Unlock()
	n := replaceCanonicalArtist(raw, old, v)
	log.Printf("artist alias recheck: %q %q -> %q (canonical_artist on %d entries)", raw, old, v, n)
	saveArtistAliasCache()
	return true
}

// recheckMaxRemovedFloor:重核作废的条数到这么多、又超过一半时整批不改,见 recheckArtistAliases。
const recheckMaxRemovedFloor = 5

// replaceCanonicalArtist:这位歌手(按缓存键里的歌手段比)canonical_artist 还是 old 的条目换成 v,返回改了几条。
func replaceCanonicalArtist(raw, old, v string) int {
	want, _, _ := splitEnrichKey(enrichKey(raw, "", ""))
	enrichMu.Lock()
	n := 0
	for k, e := range enrichCache {
		if e.CanonicalArtist != old {
			continue
		}
		if artist, _, _ := splitEnrichKey(k); artist != want {
			continue
		}
		e.CanonicalArtist, e.CanonicalArtistSource = v, ""
		enrichCache[k] = e
		n++
	}
	if n > 0 {
		enrichDirty = true
	}
	enrichMu.Unlock()
	if n > 0 {
		saveEnrichCache()
	}
	return n
}
