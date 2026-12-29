package main

import (
	"log"
	"slices"
	"strings"
	"time"
)

// ---- 移除插件来源时,去掉从它自报的歌手署名学到的东西 ----
//
// 一个插件来源的歌词当了冠军,它报的署名(判决的 winner_artist)照常被学:本机学到的歌手别名、专辑名回填和封面选源的
// 署名旁证、歌手榜归并、Last.fm 编目匹配的一路名字(读者见 decisionWinnerArtist 的调用处)。App 移除这个来源时
// 把这些去掉,两条路:
//   - 用户没勾「同时清掉它取到的歌词」:改动通道的 forget_plugin_source。歌词和判决留着,胜者是它的判决里它自报的署名
//     去掉(winner_artist,和候选明细里它那几条的 artist:拆出候选明细那一步会拿候选的 artist 把 winner_artist 补回来,
//     两处必须一起清);判决旁路文件、同步留底照同样的规则清。结果的 changed 是去掉了署名的条目有几条。
//   - 勾了:purge_plugin_source(pluginsourcepurge.go)把胜者是它的判决整槽丢掉,署名随之没有。
//
// 两条路都接着做 forgetLearnedFromCredits:靠它那一路名字判出来的 Last.fm 编目结论作废(catalogMatchLearnedFrom),
// 歌手榜归并的别名表当场重算。本机学到的歌手别名和专辑回填的旁证每次现算,署名没了就没有。
//
// 只收 plugin:<合规的插件 id>、来源还登记着时拒绝、在飞的各轮解析整批作废,都同 purge_plugin_source。停用(开关关掉、
// 目录还在)不走这里。清不回来的:靠学到的别名搜到词的别的歌、已经上送的收听记录、已经选定的封面。见 09 章决策 471。

// forgetWinnerCredit:胜者是 source 的一槽判决去掉它自报的署名。不改原对象(缓存条目里的指针存进去之后不许原地改),
// 有改动才返回新拷贝。
func forgetWinnerCredit(d *lyricsDecision, source string) (*lyricsDecision, bool) {
	if d == nil || d.Winner != source {
		return d, false
	}
	cands, changed := candidatesWithoutCredit(d.Candidates, source)
	if d.WinnerArtist == "" && !changed {
		return d, false
	}
	cp := *d
	cp.WinnerArtist, cp.Candidates = "", cands
	return &cp, true
}

// candidatesWithoutCredit:候选里 source 那几条的 artist 清空。没有要清的原样返回(不复制)。
func candidatesWithoutCredit(cands []lyricsDecisionCandidate, source string) ([]lyricsDecisionCandidate, bool) {
	credited := func(c lyricsDecisionCandidate) bool { return c.Source == source && c.Artist != "" }
	if !slices.ContainsFunc(cands, credited) {
		return cands, false
	}
	out := slices.Clone(cands)
	for i := range out {
		if out[i].Source == source {
			out[i].Artist = ""
		}
	}
	return out, true
}

// forgetEntryWinnerCredit:e 的两槽判决去掉 source 自报的署名,返回改没改。两槽共用一个对象的,改完仍然共用。
func forgetEntryWinnerCredit(e *enrichEntry, source string) bool {
	latest, applied := e.LyricsDecision, e.LyricsDecisionApplied
	changed := false
	// 它顺带交的规范歌手名也是从它自报的名字来的,一起去掉。
	if e.CanonicalArtistSource == source {
		e.CanonicalArtist, e.CanonicalArtistSource, changed = "", "", true
	}
	if d, ok := forgetWinnerCredit(latest, source); ok {
		e.LyricsDecision, changed = d, true
	}
	if applied == latest {
		e.LyricsDecisionApplied = e.LyricsDecision
	} else if d, ok := forgetWinnerCredit(applied, source); ok {
		e.LyricsDecisionApplied, changed = d, true
	}
	return changed
}

// forgetSidecarWinnerCredit:一个判决旁路文件里胜者是 source 的明细去掉它自报的署名,返回改没改。
func forgetSidecarWinnerCredit(rec *decisionSidecar, source string) bool {
	changed := false
	for _, slot := range []**decisionDetails{&rec.Latest, &rec.Applied} {
		d := *slot
		if d == nil || d.Winner != source {
			continue
		}
		if cands, ok := candidatesWithoutCredit(d.Candidates, source); ok {
			cp := *d
			cp.Candidates = cands
			*slot, changed = &cp, true
		}
	}
	return changed
}

// pluginSourceCreditsLocked:source 当冠军的判决报过署名的条目,legacyOfEnrichKey(key) → 报过的署名(两槽各记一次)。
// 调用方持 enrichMu,要在去掉署名之前取。
func pluginSourceCreditsLocked(source string) map[string][]string {
	out := map[string][]string{}
	for k, e := range enrichCache.all() {
		for _, d := range []*lyricsDecision{e.LyricsDecisionApplied, e.LyricsDecision} {
			if d == nil || d.Winner != source {
				continue
			}
			if credit := decisionWinnerArtist(d); credit != "" {
				lk := legacyOfEnrichKey(k)
				out[lk] = append(out[lk], credit)
			}
		}
	}
	return out
}

// forgetLearnedFromCredits:credits(pluginSourceCreditsLocked 的结果)里的署名已经从缓存里去掉之后,把从它们学到、
// 落在别处的东西去掉。返回作废了几条 Last.fm 编目结论。credits 为空时什么都不做。自己取 enrichMu,必须在不持有该锁时调用。
func forgetLearnedFromCredits(credits map[string][]string) int {
	if len(credits) == 0 {
		return 0
	}
	dropped := forgetLastfmCatalogMatches(catalogMatchLearnedFrom(credits))
	rebuildArtistSourceAliases(time.Now())
	return dropped
}

// catalogMatchLearnedFrom:一条编目结论是不是可能靠 credits 里的署名判出来的 —— 改写成了别的条目(match)、走过按名字
// 的扩展搜索(catalogMatchUsedNameSearch)、判定时问歌词署名问到的条目(catalogLyricsIdentityQueries,前缀口径同
// enrichLyricsWinnerArtists)在 credits 里、而且那条署名给了本地写法以外的名字(creditAddsCatalogName)。结论里没记
// 选中的候选出自哪一路名字,所以是「可能」:作废的代价是下次放到时重判一次。
func catalogMatchLearnedFrom(credits map[string][]string) func(key string, d lastfmCatalogDecision) bool {
	return func(key string, d lastfmCatalogDecision) bool {
		if d.Verdict != verdictMatch || !catalogMatchUsedNameSearch(d.Via) {
			return false
		}
		artist, track, _ := strings.Cut(key, "\n")
		for _, q := range catalogLyricsIdentityQueries(artist, track) {
			prefix := lyricsIdentityKeyPrefix(q[0], q[1])
			for lk, names := range credits {
				if strings.HasPrefix(lk, prefix) && creditAddsCatalogName(names, q[0]) {
					return true
				}
			}
		}
		return false
	}
}

// catalogMatchUsedNameSearch:这条 match 的 Via 里有没有扩展搜索的那几路(name / top / search,或兜底档 fallback)。
// 基础判定的 match(Via 为空)、只按去掉尾巴的写法判的(tail)、MV 标题拆出来之后基础判定就判出的(video),都不读歌词署名。
func catalogMatchUsedNameSearch(via string) bool {
	for _, part := range strings.Split(via, "+") {
		switch part {
		case "name", "top", "search", "fallback":
			return true
		}
	}
	return false
}

// catalogLyricsIdentityQueries:一个缓存键(歌手、曲名)判定时会拿去问歌词署名的「歌手 / 曲名」:原样那一组;是 MV 标题时
// 再加拆出来的演唱者和歌名那一组(decide 对 MV 标题按拆出来的写法整个判一遍)。
func catalogLyricsIdentityQueries(artist, track string) [][2]string {
	out := [][2]string{{artist, track}}
	if v := parseVideoTitle(artist, track); v.Kind == videoTitleMusicVideo {
		out = append(out, [2]string{v.Artist, v.Song})
	}
	return out
}

// creditAddsCatalogName:这些署名拿去编目里查的名字(lyricCreditCatalogNames)里,有没有跟本地歌手写法不同的
// (lastfmCatalogNameKey,extNames 去重用的同一个键)。都跟本地写法相同的署名在扩展搜索里一个名字都没加。
func creditAddsCatalogName(credits []string, artist string) bool {
	self := lastfmCatalogNameKey(artist)
	for _, credit := range credits {
		for _, name := range lyricCreditCatalogNames(credit) {
			if key := lastfmCatalogNameKey(name); key != "" && key != self {
				return true
			}
		}
	}
	return false
}

// forgetPluginSourceCredit 执行 forget_plugin_source:调用方(applyPluginSourceEdit)已经核过 source 是插件来源名、
// 而且没在登记表里。
func forgetPluginSourceCredit(req enrichEditRequest, source string) enrichEditResult {
	res := enrichEditResult{ID: req.ID}
	cleared := 0
	enrichMu.Lock()
	credits := pluginSourceCreditsLocked(source)
	for k, e := range enrichCache.all() {
		if !forgetEntryWinnerCredit(&e, source) {
			continue
		}
		cancelInFlightEnrichLocked(k)
		enrichCache.set(k, e)
		cleared++
	}
	markEnrichEditedLocked(true)
	if cleared > 0 {
		enrichDirty = true
	}
	enrichMu.Unlock()

	saveErr := saveEnrichCacheChecked()
	mentioned := pluginSourceScrub(source).mentioned
	sidecars := rewriteDecisionSidecars(mentioned, func(rec *decisionSidecar) bool { return forgetSidecarWinnerCredit(rec, source) })
	pres := rewriteSongSharePres(mentioned, func(e *enrichEntry) bool { return forgetEntryWinnerCredit(e, source) })
	catalog := forgetLearnedFromCredits(credits)
	// 来源已经移除:它自动停用的记录不留着。
	forgetPluginHealthRecord(source)
	log.Printf("plugin source forget: %s: cleared its artist credit on %d entries; rewrote %d decision files and %d sync snapshots; "+
		"dropped %d Last.fm catalog decisions", source, cleared, sidecars, pres, catalog)
	if saveErr != nil && enrichNotify == nil {
		// 一次性子命令:进程一退,内存里的改动就没了。
		res.Error = saveErr.Error()
		return res
	}
	if saveErr != nil {
		warnf("enrich edit: op=%s applied, save deferred: %v", req.Op, saveErr)
	}
	res.OK = true
	res.Changed = cleared
	return res
}
