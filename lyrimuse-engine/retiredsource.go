package main

import (
	"bytes"
	"encoding/json"
	"log"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

// ---- 下架的歌词源 ----
//
// 代码里已经删掉的歌词源在本机留下的东西,新版启动时清一遍(见 09 章决策 370):
//   - 歌词来源是它的条目(手改过、锁定、选定来源的也算):歌词那一族字段连同手改标记、出处、退避账、词曲作者名单一起清空,
//     导出到 lyrics/ 的文件、正文小文件、判决旁路文件一起删,交给补空扫描和播放到时重新自动匹配。
//   - 别的条目上它留下的:纯文本兜底、借来的译文、它的图床上的封面、按播放器存的那份、几张源名单、胜者是它的判决
//     那一槽、判决明细里它的候选和只问它的查询。
//   - 纯音乐结论是它一家给的条目:撤掉标记,见 dropRemovedSourceInstrumental。
//   - 同步留底里的那份条目照同样的规则清(恢复时不能把它带回来)。
//   - 它自己的缓存文件(retiredLyricSourceFiles)和小时额度里它那一份;各源近况统计在读进来时剔掉(dropRetiredLyricSourceStats)。
//   - 只有它供数据、随它整列删掉的条目字段(retiredEnrichKeys):这个构建不认识它们,解码时进 enrichEntry.Unknown 原样保留,
//     不清就永远留在缓存里。
//
// 带水位(migrationRetiredLyricSources):lyrics/ 导入进来的那几条下次启动补扫,配置搬家带进来的整库重扫。只动本机数据,不联网。

// retiredLyricSources:下架的歌词源名(跟下架前登记的源名逐字一样)。
var retiredLyricSources = []string{"musixmatch"}

// retiredLyricSourceCoverHosts:下架源的封面图床,封面在这些主机(含子域)上的清掉,交给补封面重新取。
var retiredLyricSourceCoverHosts = []string{"mxmcdn.net"}

// retiredEnrichKeys:随下架源整列删掉的条目字段的 JSON 键。删掉 enrichEntry 的字段时,键加进这里、水位加一
// (enrichjson.go 头注,09 章决策 372)。
var retiredEnrichKeys = []string{"lyrics_speakers", "lyrics_speakers_checked"}

// retiredLyricSourceFiles:下架源自己的缓存文件,去掉 clientName 前缀之后的名字。新旧两个目录(cacheFilePath /
// configFilePath)都删。
var retiredLyricSourceFiles = []string{"-musixmatch-token.json", "-clash-node-blocks.json"}

const (
	migrationRetiredLyricSources        = "retired_lyric_sources"
	migrationRetiredLyricSourcesVersion = 2
)

// lyricSourceScrub:按来源清本机数据时认「是不是它」的判据。下架源(retiredScrub)和按单个插件来源清
// (pluginsourcepurge.go)共用它的方法,清法只有这一套。
type lyricSourceScrub struct {
	// source:这个源名在要清的范围里。
	source func(string) bool
	// cover:这个封面地址在要清的图床上;nil = 不按图床清。
	cover func(string) bool
	// keys:随它整列删掉的条目字段的 JSON 键。
	keys []string
	// mentioned:文件内容里提到了它,值得解出来看。
	mentioned func([]byte) bool
}

// retiredScrub:清下架源用的判据。
var retiredScrub = lyricSourceScrub{
	source: isRetiredLyricSource, cover: retiredLyricSourceCover, keys: retiredEnrichKeys, mentioned: retiredSourceMentioned,
}

func (s lyricSourceScrub) coverAt(u string) bool { return s.cover != nil && s.cover(u) }

func isRetiredLyricSource(s string) bool { return slices.Contains(retiredLyricSources, s) }

// retiredLyricSourceCover:这个封面地址在下架源的图床上。
func retiredLyricSourceCover(u string) bool {
	if u == "" {
		return false
	}
	rest, ok := strings.CutPrefix(strings.ToLower(u), "https://")
	if !ok {
		rest, ok = strings.CutPrefix(strings.ToLower(u), "http://")
	}
	if !ok {
		return false
	}
	host, _, _ := strings.Cut(rest, "/")
	host, _, _ = strings.Cut(host, ":")
	for _, h := range retiredLyricSourceCoverHosts {
		if host == h || strings.HasSuffix(host, "."+h) {
			return true
		}
	}
	return false
}

// without:去掉名单里它的名字。没有要去的原样返回(不复制);去完是空的返回 nil。
func (s lyricSourceScrub) without(list []string) []string {
	if !slices.ContainsFunc(list, s.source) {
		return list
	}
	out := slices.DeleteFunc(slices.Clone(list), s.source)
	if len(out) == 0 {
		return nil
	}
	return out
}

// decision:一槽判决去掉它。胜者是它的整槽不要(返回 nil);别的只去掉源名单、候选、候选的共识名单,
// 以及只问它的那几组查询。不改原对象(缓存条目里的指针存进去之后不许原地改),有改动才返回新拷贝。
func (s lyricSourceScrub) decision(d *lyricsDecision) (*lyricsDecision, bool) {
	if d == nil {
		return nil, false
	}
	if s.source(d.Winner) {
		return nil, true
	}
	cp := *d
	changed := false
	if l := s.without(cp.SourcesResponded); !slices.Equal(l, cp.SourcesResponded) {
		cp.SourcesResponded, changed = l, true
	}
	if l := s.without(cp.SourcesSkipped); !slices.Equal(l, cp.SourcesSkipped) {
		cp.SourcesSkipped, changed = l, true
	}
	if s.replies(&cp.SourcesEmpty, &cp.SourcesUnanswered) {
		changed = true
	}
	if c, ok := s.candidates(cp.Candidates); ok {
		cp.Candidates, changed = c, true
	}
	if q, ok := s.queries(cp.QueriesTried); ok {
		cp.QueriesTried, changed = q, true
	}
	if !changed {
		return d, false
	}
	return &cp, true
}

// replies:没给候选的两份名单去掉它,返回改没改。without 不动原切片。
func (s lyricSourceScrub) replies(lists ...*[]string) bool {
	changed := false
	for _, l := range lists {
		if kept := s.without(*l); !slices.Equal(kept, *l) {
			*l, changed = kept, true
		}
	}
	return changed
}

func (s lyricSourceScrub) candidates(cands []lyricsDecisionCandidate) ([]lyricsDecisionCandidate, bool) {
	changed := false
	var out []lyricsDecisionCandidate
	for _, c := range cands {
		if s.source(c.Source) {
			changed = true
			continue
		}
		if l := s.without(c.ConsensusPeers); !slices.Equal(l, c.ConsensusPeers) {
			c.ConsensusPeers, changed = l, true
		}
		out = append(out, c)
	}
	if !changed {
		return cands, false
	}
	return out, true
}

// queries:只问它的那组查询整组去掉(名单去空了会被读成「不限源」);问了好几个源的只去掉它的名字。
func (s lyricSourceScrub) queries(qs []lyricQueryRecord) ([]lyricQueryRecord, bool) {
	changed := false
	var out []lyricQueryRecord
	for _, q := range qs {
		if l := s.without(q.Sources); !slices.Equal(l, q.Sources) {
			changed = true
			if len(l) == 0 {
				continue
			}
			q.Sources = l
		}
		out = append(out, q)
	}
	if !changed {
		return qs, false
	}
	return out, true
}

// resetRemovedSourceLyrics:歌词来源是要清的源的条目,清成「还没解析过歌词」的样子:歌词那一族(songShareLyricsFields 管的那些,
// 连同手改标记、出处、源名单)、选定的来源、判决、退避账、导出读音都清掉。封面、链接、时长这些跟歌词无关的留着。
// 词曲作者名单不在这里清:来源还在、只是这份歌词不要了的调用方(machinelyrics.go、lowconfidencelyrics.go)留着它。
func resetRemovedSourceLyrics(e *enrichEntry) {
	songShareLyricsFields(e, enrichEntry{})
	e.LyricsSourceChoice = ""
	e.LyricsDecision = nil
	e.LyricsRetryTS, e.LyricsRetryCount = 0, 0
	e.LyricsFillTS, e.LyricsFillCount = 0, 0
	e.LyricsRescoreCount, e.LyricsRescoreTS, e.LyricsRescoreVersion, e.LyricsRescoreRevision = 0, 0, 0, 0
	e.LyricsRomaExport, e.LyricsRomaExportSrc, e.LyricsRomaExportRules = nil, 0, 0
}

// entry 清掉 e 上它留下的东西,见文件头。reset:这条的歌词就是它给的,整族清空了
// (调用方还要删它导出的文件、正文小文件和判决旁路文件)。
func (s lyricSourceScrub) entry(e *enrichEntry) (changed, reset bool) {
	if s.source(e.LyricsSource) {
		resetRemovedSourceLyrics(e)
		// 词曲作者名单跟这份歌词同去同留:条目没记名单出自哪个来源,歌词是它给的就一起清,下次匹配重新取。
		// 歌词是别的来源给的条目认不出名单是谁报的,不动。见 09 章决策 473。
		e.LyricsSongwriters = nil
		changed, reset = true, true
	}
	if s.source(e.LyricsSourceChoice) {
		e.LyricsSourceChoice, changed = "", true
	}
	if e.CanonicalArtistSource != "" && s.source(e.CanonicalArtistSource) {
		e.CanonicalArtist, e.CanonicalArtistSource, changed = "", "", true
	}
	if s.source(e.PlainLyricsSource) {
		e.setPlainLyrics(bodyText{}, "", lyricsCreditRecord{})
		changed = true
	}
	if src, ok := strings.CutPrefix(e.LyricsTrSource, "borrowed:"); ok && s.source(src) {
		e.LyricsTr, e.LyricsTrSource, e.LyricsTrLang, changed = bodyText{}, "", "", true
	}
	if s.source(e.CoverSource) || s.coverAt(e.CoverURL) {
		old := e.CoverURL
		e.CoverURL, e.CoverSource, e.AccentColor = "", "", ""
		if e.CoverSettled == old {
			e.CoverSettled = ""
		}
		changed = true
	}
	if s.coverAt(e.CoverSettled) {
		e.CoverSettled, changed = "", true
	}
	if s.coverAt(e.MotionCoverFor) {
		e.clearMotionVerdict()
		e.MotionCoverFor, changed = "", true
	}
	if s.coverAt(e.PublicCoverURL) || s.coverAt(e.PublicCoverFor) {
		e.PublicCoverURL, e.PublicCoverFor, changed = "", "", true
	}
	fromIt := false
	for _, a := range e.PlayerLyrics {
		fromIt = fromIt || s.source(a.Source)
	}
	if fromIt {
		e.PlayerLyrics = maps.Clone(e.PlayerLyrics)
		maps.DeleteFunc(e.PlayerLyrics, func(_ string, a playerLyricsAlt) bool { return s.source(a.Source) })
		if len(e.PlayerLyrics) == 0 {
			e.PlayerLyrics = nil
		}
		changed = true
	}
	for _, l := range []*[]string{&e.LyricsSourcesSeen, &e.LyricsSourcesResponded, &e.LyricsSourcesSkipped, &e.LyricsSourcesEnabled} {
		if n := s.without(*l); !slices.Equal(n, *l) {
			*l, changed = n, true
		}
	}
	if slices.ContainsFunc(slices.Collect(maps.Keys(e.LyricsPluginMajors)), s.source) {
		e.LyricsPluginMajors = maps.Clone(e.LyricsPluginMajors)
		maps.DeleteFunc(e.LyricsPluginMajors, func(name string, _ int) bool { return s.source(name) })
		if len(e.LyricsPluginMajors) == 0 {
			e.LyricsPluginMajors = nil
		}
		changed = true
	}
	if slices.ContainsFunc(s.keys, func(k string) bool { _, ok := e.Unknown[k]; return ok }) {
		e.Unknown = maps.Clone(e.Unknown)
		for _, k := range s.keys {
			delete(e.Unknown, k)
		}
		if len(e.Unknown) == 0 {
			e.Unknown = nil
		}
		changed = true
	}
	latest, applied := e.LyricsDecision, e.LyricsDecisionApplied
	if d, ok := s.decision(latest); ok {
		e.LyricsDecision, changed = d, true
	}
	if applied == latest {
		e.LyricsDecisionApplied = e.LyricsDecision
	} else if d, ok := s.decision(applied); ok {
		e.LyricsDecisionApplied, changed = d, true
	}
	return changed, reset
}

// oneSourceInstrumentalVerdicts:entries 里自动标的、依据只有一家的纯音乐条目(InstrumentalOneSource;用户标的、撤过的
// 没有这个记号)和各自最近一轮的判决,等着按判决明细认那一家是谁。调用方持 enrichMu。
func oneSourceInstrumentalVerdicts(entries enrichMap) map[string]*lyricsDecision {
	var out map[string]*lyricsDecision
	for k, e := range entries.all() {
		if !autoInstrumentalOnOneSource(e) || e.LyricsDecision == nil {
			continue
		}
		if out == nil {
			out = map[string]*lyricsDecision{}
		}
		out[k] = e.LyricsDecision
	}
	return out
}

// autoInstrumentalOnOneSource:e 的纯音乐标记是自动标的、依据只有一家,条目没有歌词、没被手改锁定。
func autoInstrumentalOnOneSource(e enrichEntry) bool {
	return e.Instrumental && e.InstrumentalOneSource && e.Lyrics.IsZero() && !e.ManualLyrics
}

// instrumentalOnlyFrom:verdicts 里纯音乐结论是它一家给的那几条(decisionInstrumentalOnlyFrom),值原样带回。已经拆进
// 旁路文件的候选明细读回来看,所以别持 enrichMu 调。
func (s lyricSourceScrub) instrumentalOnlyFrom(verdicts map[string]*lyricsDecision) map[string]*lyricsDecision {
	var out map[string]*lyricsDecision
	for k, d := range verdicts {
		if !s.decisionInstrumentalOnlyFrom(withDecisionDetails(k, d)) {
			continue
		}
		if out == nil {
			out = map[string]*lyricsDecision{}
		}
		out[k] = d
	}
	return out
}

// decisionInstrumentalOnlyFrom:d 这一轮没选出歌词,候选明细里带纯音乐标记的都是它的、不是播放器给的。一轮里算一整家的
// 来源也说纯音乐时标记记在那一家头上,所以记在它头上就是别家没这么说。明细里没有带标记的候选(最近一轮没有来源说
// 纯音乐,标记是更早一轮留下的)答不是:认不出那一轮是谁说的。
func (s lyricSourceScrub) decisionInstrumentalOnlyFrom(d *lyricsDecision) bool {
	if d == nil || d.Winner != "" {
		return false
	}
	marked := false
	for _, c := range d.Candidates {
		if !c.Instrumental {
			continue
		}
		if !s.source(c.Source) || c.PlayerInstrumental {
			return false
		}
		marked = true
	}
	return marked
}

// dropRemovedSourceInstrumental:e 的纯音乐结论是被清的来源一家给的(was:instrumentalOnlyFrom 认的时候看的那一槽判决,
// 没认出来的传 nil)时,撤掉标记和复核账、补空的退避从头算,条目回到没找到歌词的样子,交给下次播放和补空扫描重新找。
// 认过之后条目换了判决、标记变了的不动。必须在 entry 之前调:entry 会把判决换成去掉它的候选的拷贝。见 09 章决策 474。
func dropRemovedSourceInstrumental(e *enrichEntry, was *lyricsDecision) bool {
	if was == nil || !sameDecision(e.LyricsDecision, was) || !autoInstrumentalOnOneSource(*e) {
		return false
	}
	e.Instrumental, e.InstrumentalOneSource, e.InstrumentalRecheckCount = false, false, 0
	e.LyricsFillTS, e.LyricsFillCount = 0, 0
	return true
}

// scrubRetiredLyricSources:清掉 e 上下架源留下的东西。
func scrubRetiredLyricSources(e *enrichEntry) (changed, reset bool) { return retiredScrub.entry(e) }

// purgeRetiredLyricSources:启动迁移,见文件头。排在 importLyricsFromFiles 之后、exportLyricsFiles 之前(main.go)。
func purgeRetiredLyricSources() {
	scope := migrationScopeOf(migrationRetiredLyricSources, migrationRetiredLyricSourcesVersion)
	if scope.skip() {
		return
	}
	enrichMu.Lock()
	verdicts := oneSourceInstrumentalVerdicts(scope.entries())
	enrichMu.Unlock()
	instrumental := retiredScrub.instrumentalOnlyFrom(verdicts)
	enrichMu.Lock()
	var resetKeys []string
	scrubbed, unmarked := 0, 0
	for k, e := range scope.entries().all() {
		dropped := dropRemovedSourceInstrumental(&e, instrumental[k])
		changed, reset := retiredScrub.entry(&e)
		if !changed && !dropped {
			continue
		}
		if dropped {
			unmarked++
		}
		cancelInFlightEnrichLocked(k)
		enrichCache.set(k, e)
		scrubbed++
		if reset {
			resetKeys = append(resetKeys, k)
		}
	}
	if scrubbed > 0 {
		enrichDirty = true
	}
	enrichMu.Unlock()
	slices.Sort(resetKeys)
	if scrubbed > 0 {
		saveEnrichCache()
	}
	files := 0
	for _, k := range resetKeys {
		paths := lyricsFilesOwnedBy(k)
		for _, p := range paths {
			if os.Remove(p) == nil {
				files++
			}
		}
		removeDecisionSidecar(k)
		removeEmptiedLyricsBody(k)
	}
	var sidecars, pres, cacheFiles int
	if scope.all {
		sidecars = retiredScrub.decisionSidecars()
		pres = retiredScrub.songSharePres()
		cacheFiles = removeRetiredLyricSourceFiles()
	}
	log.Printf("retired lyric sources: reset %d entries for a new match, scrubbed %d, removed %d lyrics files; "+
		"rewrote %d decision files and %d sync snapshots; removed %d cache files; dropped %d instrumental marks",
		len(resetKeys), scrubbed, files, sidecars, pres, cacheFiles, unmarked)
	scope.markDone(migrationRetiredLyricSources, migrationRetiredLyricSourcesVersion)
}

// removeEmptiedLyricsBody:清空了的条目的正文小文件删掉 —— 没有正文的条目保存时不写小文件,旧的那份不会被盖掉。
// 这一刻条目又有了正文(别处刚写进来)就不删。删了就记进 enrichBodiesToRewrite:上次写出的校验值还记在 enrichBodyCRCs 里,
// 重新匹配选回同一份正文时校验值相同,不重写的话主缓存的精简条目指着一个已经删掉的小文件(09 章决策 442)。整段持
// enrichSaveMu,删文件和记重写之间插不进一次按旧记录跳过的保存;退回到这份文件的正文先钉回内存(pinBodiesAt),钉不成
// 这次不删。见 09 章决策 444。
func removeEmptiedLyricsBody(key string) {
	dir := enrichBodiesDir()
	if dir == "" {
		return
	}
	enrichSaveMu.Lock()
	defer enrichSaveMu.Unlock()
	enrichMu.Lock()
	e, ok := enrichCache.get(key)
	empty := ok && e.Lyrics.IsZero() && e.LyricsYRC.IsZero() && e.LyricsTr.IsZero() && e.LyricsRoma.IsZero() &&
		e.PlainLyrics.IsZero() && e.LyricsBG.IsZero()
	enrichMu.Unlock()
	if !empty {
		return
	}
	path := bodySidePath(dir, key)
	if !pinBodiesAt(path, nil) {
		return
	}
	if err := os.Remove(path); err != nil && !os.IsNotExist(err) {
		noteFileErr("remove", path, err)
		return
	}
	noteEnrichBodiesToRewrite(map[string]bool{key: true})
}

// decisionSidecars:判决旁路文件里的明细去掉它(decision 的规则),胜者是它的那份明细不要,
// 两份都不要了就删文件。返回改写 / 删掉了几个文件。指纹字段不变,主缓存那一槽照样对得上。
func (s lyricSourceScrub) decisionSidecars() int {
	return rewriteDecisionSidecars(s.mentioned, s.sidecar)
}

// rewriteDecisionSidecars:判决旁路文件里内容过了 mentioned 预筛的逐个解出来交给 edit 改,改了的写回;两份明细都没了的删文件。
// 返回改写 / 删掉了几个文件。
func rewriteDecisionSidecars(mentioned func([]byte) bool, edit func(*decisionSidecar) bool) int {
	dir := decisionSidecarDir()
	if dir == "" {
		return 0
	}
	names, err := os.ReadDir(dir)
	if err != nil {
		return 0
	}
	n := 0
	for _, ent := range names {
		name := ent.Name()
		if ent.IsDir() || !strings.HasSuffix(name, ".json") {
			continue
		}
		path := filepath.Join(dir, name)
		raw, err := os.ReadFile(path)
		if err != nil || !mentioned(raw) {
			continue
		}
		var rec decisionSidecar
		if json.Unmarshal(raw, &rec) != nil {
			continue
		}
		if !edit(&rec) {
			continue
		}
		if rec.Latest == nil && rec.Applied == nil {
			if os.Remove(path) == nil {
				n++
			}
			continue
		}
		if err := writeDecisionSidecarFile(path, rec); err != nil {
			noteFileErr("write", path, err)
			continue
		}
		n++
	}
	return n
}

// sidecar:一个旁路文件的两份明细去掉它,返回改没改。applied_same 时 applied 那份就是 latest。
func (s lyricSourceScrub) sidecar(rec *decisionSidecar) bool {
	changed := false
	scrub := func(d *decisionDetails) *decisionDetails {
		if d == nil {
			return nil
		}
		if s.source(d.Winner) {
			changed = true
			return nil
		}
		cp := *d
		if s.replies(&cp.SourcesEmpty, &cp.SourcesUnanswered) {
			changed = true
		}
		if c, ok := s.candidates(cp.Candidates); ok {
			cp.Candidates, changed = c, true
		}
		if q, ok := s.queries(cp.QueriesTried); ok {
			cp.QueriesTried, changed = q, true
		}
		return &cp
	}
	if rec.AppliedSame && rec.Latest != nil && s.source(rec.Latest.Winner) {
		rec.AppliedSame = false
	}
	rec.Latest = scrub(rec.Latest)
	rec.Applied = scrub(rec.Applied)
	if rec.Latest == nil && rec.AppliedSame {
		rec.AppliedSame = false
	}
	return changed
}

// songSharePres:同步留底里的条目照 entry 清,返回改写了几个文件。
func (s lyricSourceScrub) songSharePres() int {
	return rewriteSongSharePres(s.mentioned, func(e *enrichEntry) bool {
		changed, _ := s.entry(e)
		return changed
	})
}

// rewriteSongSharePres:同步留底里内容过了 mentioned 预筛的逐个解出条目交给 edit 改,改了的写回。返回改写了几个文件。
func rewriteSongSharePres(mentioned func([]byte) bool, edit func(*enrichEntry) bool) int {
	dir := songSharePreDir()
	names, err := os.ReadDir(dir)
	if err != nil {
		return 0
	}
	n := 0
	for _, ent := range names {
		name := ent.Name()
		if ent.IsDir() || !strings.HasSuffix(name, ".json") {
			continue
		}
		path := filepath.Join(dir, name)
		raw, err := os.ReadFile(path)
		if err != nil || !mentioned(raw) {
			continue
		}
		var rec songSharePre
		if json.Unmarshal(raw, &rec) != nil || len(rec.Entry) == 0 {
			continue
		}
		var e enrichEntry
		if json.Unmarshal(rec.Entry, &e) != nil {
			continue
		}
		if !edit(&e) {
			continue
		}
		entry, err := json.Marshal(e)
		if err != nil {
			continue
		}
		rec.Entry = entry
		data, err := json.Marshal(rec)
		if err != nil {
			continue
		}
		if err := writeFileAtomic(path, data); err != nil {
			noteFileErr("write", path, err)
			continue
		}
		n++
	}
	return n
}

// removeRetiredLyricSourceFiles:下架源自己的缓存文件和小时额度里它那一份。返回删掉 / 改写了几个文件。
func removeRetiredLyricSourceFiles() int {
	n := 0
	for _, suffix := range retiredLyricSourceFiles {
		for _, path := range []string{cacheFilePath(clientName + suffix), configFilePath(clientName + suffix)} {
			if filepath.IsAbs(path) && os.Remove(path) == nil {
				n++
			}
		}
	}
	path := configFilePath(clientName + "-source-budget.json")
	raw, err := os.ReadFile(path)
	if err != nil || !filepath.IsAbs(path) {
		return n
	}
	var saved map[string][]int64
	if json.Unmarshal(raw, &saved) != nil {
		return n
	}
	before := len(saved)
	maps.DeleteFunc(saved, func(src string, _ []int64) bool { return isRetiredLyricSource(src) })
	if len(saved) == before {
		return n
	}
	if len(saved) == 0 {
		if os.Remove(path) == nil {
			n++
		}
		return n
	}
	if data, err := json.Marshal(saved); err == nil && writeFileAtomic(path, data) == nil {
		n++
	}
	return n
}

// dropRetiredLyricSourceStats:各源近况统计里下架源的那几份去掉(loadLyricSourceStats 读进来时调,摘要落盘时现算)。
func dropRetiredLyricSourceStats(f *lyricSourceStatsFile) { retiredScrub.stats(f) }

// stats:各源近况统计里它的逐日计数、逐轮记录、摘要行去掉,别的源的网络同伴名单里也去掉它。返回去没去掉东西。
func (s lyricSourceScrub) stats(f *lyricSourceStatsFile) bool {
	changed := false
	for _, d := range f.Days {
		if d == nil {
			continue
		}
		before := len(d.Sources)
		maps.DeleteFunc(d.Sources, func(src string, _ *lyricSourceDayCounts) bool { return s.source(src) })
		changed = changed || len(d.Sources) != before
	}
	recent, summary := len(f.Recent), len(f.Summary)
	maps.DeleteFunc(f.Recent, func(src string, _ []lyricSourceRecentRound) bool { return s.source(src) })
	f.Summary = slices.DeleteFunc(f.Summary, func(row lyricSourceStatsSummary) bool { return s.source(row.Source) })
	changed = changed || len(f.Recent) != recent || len(f.Summary) != summary
	for i := range f.Summary {
		if peers := s.without(f.Summary[i].NetworkPeers); !slices.Equal(peers, f.Summary[i].NetworkPeers) {
			f.Summary[i].NetworkPeers, changed = peers, true
		}
	}
	return changed
}

// retiredSourceMentioned:文件内容里出现了下架源的名字、它的图床或随它删掉的字段,值得解出来看。
func retiredSourceMentioned(raw []byte) bool {
	lower := bytes.ToLower(raw)
	for _, s := range retiredLyricSources {
		if bytes.Contains(lower, []byte(s)) {
			return true
		}
	}
	for _, h := range retiredLyricSourceCoverHosts {
		if bytes.Contains(lower, []byte(h)) {
			return true
		}
	}
	for _, k := range retiredEnrichKeys {
		if bytes.Contains(raw, []byte(`"`+k+`"`)) {
			return true
		}
	}
	return false
}
