package main

import (
	"context"
	"encoding/json"
	"log"
	"os"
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
// 问出来的结论每一条都先记进进度文件(artistAliasRecheckProgress),全部问完才一次改缓存:中途退出(低功耗、关机、装机重启)
// 之后接着问没问过的,不从头来。改的时候,重查结果不同的改缓存(查空的记进 artistAliasRemoved,存盘时从盘上删掉),同一位歌手、
// canonical_artist 还是旧值的条目一起改成新值(查空就清掉,下次解析再补)。查空的超过一半(至少 recheckMaxRemovedFloor 条,
// 之前几次启动问出来的一起算)时整批不改、进度作废 —— 那更像 MusicBrainz 的应答变了形状,不是这么多条都认错了人。被限流
// 挡下的放回队尾再问(两次之间隔多久见 mbpace.go);别的原因没问成一条就不算完成,下次启动只再问没问成的。
func recheckArtistAliases(ctx context.Context, scope migrationScope) (changed int, complete bool) {
	var wanted map[string]bool // 补扫时:这几条歌的歌手段(缓存键里那一段)
	if !scope.all {
		wanted = map[string]bool{}
		enrichMu.Lock()
		for k := range scope.entries().keys() {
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
	progress := loadArtistAliasRecheckProgress()
	queue := make([]string, 0, len(raws))
	for _, raw := range raws {
		if old := olds[raw]; progress.Verdicts[raw].Old != old {
			delete(progress.Verdicts, raw)
			queue = append(queue, raw)
		}
	}
	if len(queue) < len(raws) {
		log.Printf("artist alias recheck: %d of %d already asked before the restart", len(raws)-len(queue), len(raws))
	}
	for len(queue) > 0 {
		if !waitLowPowerOff(ctx) {
			return 0, false
		}
		raw := queue[0]
		queue = queue[1:]
		v, err := lookupMusicBrainzChineseAlias(ctx, raw)
		if err != nil {
			if ctx.Err() != nil {
				return 0, false
			}
			if mbHeldBack(err) {
				queue = append(queue, raw)
				continue
			}
			complete = false
			continue
		}
		progress.Verdicts[raw] = artistAliasVerdict{Old: olds[raw], New: v}
		progress.save()
	}
	removed := 0
	for _, raw := range raws {
		if v, ok := progress.Verdicts[raw]; ok && v.New == "" {
			removed++
		}
	}
	if removed >= recheckMaxRemovedFloor && removed*2 > len(raws) {
		log.Printf("artist alias recheck: %d of %d would be dropped, looks like a MusicBrainz response change; kept them all", removed, len(raws))
		discardArtistAliasRecheckProgress()
		return 0, false
	}
	for _, raw := range raws {
		if v, ok := progress.Verdicts[raw]; ok && v.New != v.Old && applyArtistAliasVerdict(raw, v) {
			changed++
		}
	}
	if changed > 0 {
		saveArtistAliasCache()
		saveEnrichCache()
	}
	if complete {
		discardArtistAliasRecheckProgress()
		return changed, true
	}
	// 留给下次启动:查空的已经不在缓存里,改过的按新值记。
	for raw, v := range progress.Verdicts {
		if v.New == "" {
			delete(progress.Verdicts, raw)
		} else {
			progress.Verdicts[raw] = artistAliasVerdict{Old: v.New, New: v.New}
		}
	}
	progress.save()
	return changed, false
}

// applyArtistAliasVerdict 按结论改内存里的缓存和条目,改了返回 true;raw 已经被别的路径改过值就跳过。落盘由调用方一起做。
func applyArtistAliasVerdict(raw string, v artistAliasVerdict) bool {
	artistAliasMu.Lock()
	if artistAliasCache[raw] != v.Old {
		artistAliasMu.Unlock()
		return false
	}
	artistAliasCache[raw] = v.New
	if v.New == "" {
		artistAliasRemoved[raw] = true
	} else {
		delete(artistAliasRemoved, raw)
	}
	artistAliasDirty = true
	artistAliasMu.Unlock()
	n := replaceCanonicalArtist(raw, v.Old, v.New)
	log.Printf("artist alias recheck: %q %q -> %q (canonical_artist on %d entries)", raw, v.Old, v.New, n)
	return true
}

// artistAliasRecheckPath 由 main() 设定;为空(单测、一次性子命令)时进度只在内存里。
var artistAliasRecheckPath string

// artistAliasVerdict:一位歌手重核的结论。Old 是问的时候缓存里的值,跟现在的对不上就作废重问;New 为空 = 认错了人。
type artistAliasVerdict struct {
	Old string `json:"old"`
	New string `json:"new"`
}

// artistAliasRecheckProgress:问过的歌手和各自的结论。Judge 跟 migrationArtistAliasJudgeVersion 不同(判据改过)时整份作废。
// 问一条写一次:两条之间至少隔 mbIdleInterval,文件只有几十 KB。
type artistAliasRecheckProgress struct {
	Judge    int                           `json:"judge"`
	Verdicts map[string]artistAliasVerdict `json:"verdicts"`
}

func loadArtistAliasRecheckProgress() *artistAliasRecheckProgress {
	fresh := &artistAliasRecheckProgress{Judge: migrationArtistAliasJudgeVersion, Verdicts: map[string]artistAliasVerdict{}}
	if artistAliasRecheckPath == "" {
		return fresh
	}
	data, err := os.ReadFile(artistAliasRecheckPath)
	if err != nil {
		noteFileErr("read", artistAliasRecheckPath, err)
		return fresh
	}
	var p artistAliasRecheckProgress
	if err := json.Unmarshal(data, &p); err != nil {
		warnf("artist alias recheck: cannot parse %s, asking everyone again: %v", artistAliasRecheckPath, err)
		return fresh
	}
	if p.Judge != fresh.Judge || p.Verdicts == nil {
		return fresh
	}
	return &p
}

func (p *artistAliasRecheckProgress) save() {
	if artistAliasRecheckPath == "" {
		return
	}
	data, err := json.Marshal(p)
	if err != nil {
		return
	}
	if err := writeFileAtomic(artistAliasRecheckPath, data); err != nil {
		warnf("artist alias recheck: saving progress failed, a restart asks these again: %v", err)
	}
}

func discardArtistAliasRecheckProgress() {
	if artistAliasRecheckPath == "" {
		return
	}
	if err := os.Remove(artistAliasRecheckPath); err != nil {
		noteFileErr("remove", artistAliasRecheckPath, err)
	}
}

// recheckMaxRemovedFloor:重核作废的条数到这么多、又超过一半时整批不改,见 recheckArtistAliases。
const recheckMaxRemovedFloor = 5

// replaceCanonicalArtist:这位歌手(按缓存键里的歌手段比)canonical_artist 还是 old 的条目换成 v,返回改了几条。落盘由调用方做。
func replaceCanonicalArtist(raw, old, v string) int {
	want, _, _ := splitEnrichKey(enrichKey(raw, "", ""))
	enrichMu.Lock()
	n := 0
	for k, e := range enrichCache.all() {
		if e.CanonicalArtist != old {
			continue
		}
		if artist, _, _ := splitEnrichKey(k); artist != want {
			continue
		}
		e.CanonicalArtist, e.CanonicalArtistSource = v, ""
		enrichCache.set(k, e)
		n++
	}
	if n > 0 {
		enrichDirty = true
	}
	enrichMu.Unlock()
	return n
}
