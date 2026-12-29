package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

// ---- 按单个插件来源清本机数据 ----
//
// App 删掉一个歌词源插件、用户勾了「同时清掉它取到的歌词」时用(没勾时走 forget_plugin_source,只去掉从它自报的署名
// 学到的东西,pluginsourceforget.go)。走歌词缓存的改动通道(enrichedit.go),两个 op,请求里的
// source 是来源名 plugin:<id>:
//   - count_plugin_source:只数不改,结果的 changed 是歌词来源是它的歌有几首(同步出去的手改副本不算,口径同
//     count_manual_lock)。
//   - purge_plugin_source:照下架源那一套清(retiredsource.go 的 lyricSourceScrub,判据换成「源名等于它」):歌词来源是它
//     的条目整族清空(连词曲作者名单)、交给下次播放和补空扫描重新找;别的条目上它留下的(纯文本兜底、借来的译文、按播放器存的那份、
//     几张源名单、选定的来源、判决里它的候选)去掉;纯音乐结论是它一家给的条目撤掉标记(dropRemovedSourceInstrumental);
//     判决旁路文件和同步留底照同样的规则清;它名下的出站状态、小时额度、
//     近况统计一起去掉;从它自报的署名学到、落在别处的东西照 forget_plugin_source 那样去掉(forgetLearnedFromCredits)。
//     结果的 changed 是清空了几首(跟 count 同一口径),scrubbed 是别的条目里改了几条。
//
// 只收 plugin:<合规的插件 id>,别的源名(内置的、下架的、本机类的)一律拒绝(not_plugin_source)。这个来源在这份引擎里
// 还登记着(装着、开着)时也拒绝(source_active):清完下一首又会从它那里取回来。常驻进程判之前先把设置和插件目录重读
// 一遍,App 刚停用、刚删掉目录的当场撤掉登记,不用等下一次定时对账。插件目录不在、从没装过的来源名照样能清。
//
// 清的时候在飞的各轮解析全部作废(改动序号整份推进):它们开跑时这个来源可能还登记着,落盘会把它的歌词写回来。
// 见 09 章决策 422。

const (
	enrichEditErrNotPluginSource = "not_plugin_source"
	enrichEditErrSourceActive    = "source_active"
)

// purgeablePluginSource:name 是一个插件来源名(plugin:<合规的插件 id>)。
func purgeablePluginSource(name string) bool {
	id, ok := strings.CutPrefix(name, pluginSourcePrefix)
	return ok && len(id) <= 100 && pluginIDRe.MatchString(id)
}

// pluginSourceScrub:清一个插件来源用的判据。插件来源没有自己的图床,也没有随它删掉的条目字段。
func pluginSourceScrub(source string) lyricSourceScrub {
	needle := []byte(source)
	return lyricSourceScrub{
		source:    func(s string) bool { return s == source },
		mentioned: func(raw []byte) bool { return bytes.Contains(raw, needle) },
	}
}

// pluginSourceSongsLocked:歌词来源是 source 的歌有几首,同步出去的手改副本不算。调用方持 enrichMu。
func pluginSourceSongsLocked(source string) int {
	n := 0
	for _, e := range enrichCache.all() {
		if e.LyricsSource == source && e.LyricsEntityOrigin == "" {
			n++
		}
	}
	return n
}

// applyPluginSourceEdit 执行 count_plugin_source / purge_plugin_source / forget_plugin_source。
func applyPluginSourceEdit(req enrichEditRequest) enrichEditResult {
	res := enrichEditResult{ID: req.ID}
	refuse := func(code, detail string) enrichEditResult {
		res.Error, res.ErrorCode = detail, code
		warnf("enrich edit: op=%s refused: %s", req.Op, detail)
		return res
	}
	source := req.Source
	if !purgeablePluginSource(source) {
		return refuse(enrichEditErrNotPluginSource, fmt.Sprintf("%s: %q is not a plugin source", req.Op, source))
	}
	if req.Op == "count_plugin_source" {
		enrichMu.Lock()
		res.Changed = pluginSourceSongsLocked(source)
		enrichMu.Unlock()
		res.OK = true
		return res
	}
	syncLyricPluginsNow()
	if lyricProviders().descriptor(source) != nil {
		return refuse(enrichEditErrSourceActive, fmt.Sprintf("%s: %s is still installed and switched on", req.Op, source))
	}
	if req.Op == "forget_plugin_source" {
		return forgetPluginSourceCredit(req, source)
	}
	scrub := pluginSourceScrub(source)
	pluginCovers.forget(source)
	enrichMu.Lock()
	verdicts := oneSourceInstrumentalVerdicts(enrichCache)
	enrichMu.Unlock()
	instrumental := scrub.instrumentalOnlyFrom(verdicts)
	var resetKeys, exports []string
	songs, scrubbed, unmarked := 0, 0, 0
	enrichMu.Lock()
	credits := pluginSourceCreditsLocked(source)
	for k, e := range enrichCache.all() {
		before := e
		dropped := dropRemovedSourceInstrumental(&e, instrumental[k])
		changed, reset := scrub.entry(&e)
		if !changed && !dropped {
			continue
		}
		if dropped {
			unmarked++
		}
		cancelInFlightEnrichLocked(k)
		enrichCache.set(k, e)
		switch {
		case reset:
			resetKeys = append(resetKeys, k)
			if before.LyricsEntityOrigin == "" {
				songs++
			}
		default:
			scrubbed++
			// 导出的歌词文件里只有译文可能是借它的。
			if !before.LyricsTr.Equal(e.LyricsTr) {
				exports = append(exports, k)
			}
		}
	}
	markEnrichEditedLocked(true)
	if len(resetKeys)+scrubbed > 0 {
		enrichDirty = true
	}
	enrichMu.Unlock()
	slices.Sort(resetKeys)
	slices.Sort(exports)

	// 先把清空那几首的歌词文件挪走再存盘,顺序同 applyEnrichEdit:文件还在的话下次启动导入会按文件头把正文导回来。
	// 什么都没改到时下面几步都是空转:存盘只在有待存的改动时才写文件。
	files := 0
	for _, k := range resetKeys {
		for _, path := range lyricsFilesOwnedBy(k) {
			trashFile(path)
			files++
		}
		removeDecisionSidecar(k)
	}
	saveErr := saveEnrichCacheChecked()
	for _, k := range resetKeys {
		removeEmptiedLyricsBody(k)
	}
	exportLyricsFilesFor(exports...)
	nudgeEnrichPush()
	sidecars := scrub.decisionSidecars()
	pres := scrub.songSharePres()
	// 常驻引擎里出站闸接着额度文件,第一步就删掉了;一次性子命令没接,要自己删。每日额度的记录、自动停用的记录同理。
	budget := forgetPluginSourceState(source)
	budget = forgetSourceBudgetFile(configFilePath(clientName+"-source-budget.json"), source) || budget
	forgetSourceDayQuotaFile(configFilePath(sourceDayQuotaFileName), source)
	forgetPluginHealthRecord(source)
	stats := forgetLyricSourceStats(scrub)
	catalog := forgetLearnedFromCredits(credits)
	log.Printf("plugin source purge: %s: reset %d entries (%d songs) for a new match, scrubbed %d, removed %d lyrics files; "+
		"rewrote %d decision files and %d sync snapshots; hourly budget record removed: %v, stats removed: %v; "+
		"dropped %d Last.fm catalog decisions and %d instrumental marks",
		source, len(resetKeys), songs, scrubbed, files, sidecars, pres, budget, stats, catalog, unmarked)
	if saveErr != nil && enrichNotify == nil {
		// 一次性子命令:进程一退,内存里的改动就没了。
		res.Error = saveErr.Error()
		return res
	}
	if saveErr != nil {
		warnf("enrich edit: op=%s applied, save deferred: %v", req.Op, saveErr)
	}
	res.OK = true
	res.Changed, res.Scrubbed = songs, scrubbed
	return res
}

// forgetSourceBudgetFile 去掉额度文件 path 里 source 的那一份,返回有没有改写。跟 hostGuard 存盘用同一把文件锁。
func forgetSourceBudgetFile(path, source string) bool {
	if !filepath.IsAbs(path) {
		return false
	}
	unlock := exclusiveFileLock(path)
	defer unlock()
	var saved map[string][]int64
	data, err := os.ReadFile(path)
	if err != nil || json.Unmarshal(data, &saved) != nil {
		return false
	}
	if _, has := saved[source]; !has {
		return false
	}
	delete(saved, source)
	data, err = json.Marshal(saved)
	return err == nil && writeFileAtomic(path, data) == nil
}

// forgetLyricSourceStats 去掉各源近况统计里要清的源:常驻进程改内存里那份(下一次定时落盘写出去),没接统计的进程直接改
// 文件。返回有没有去掉东西。
func forgetLyricSourceStats(scrub lyricSourceScrub) bool {
	if s := lyricSourceStatsShared.Load(); s != nil {
		s.mu.Lock()
		defer s.mu.Unlock()
		if !scrub.stats(&s.data) {
			return false
		}
		s.dirty = true
		return true
	}
	path := configFilePath(lyricSourceStatsFileName)
	if !filepath.IsAbs(path) {
		return false
	}
	raw, err := os.ReadFile(path)
	if err != nil || !scrub.mentioned(raw) {
		return false
	}
	var f lyricSourceStatsFile
	if json.Unmarshal(raw, &f) != nil || !scrub.stats(&f) {
		return false
	}
	data, err := json.Marshal(f)
	return err == nil && writeFileAtomic(path, data) == nil
}
