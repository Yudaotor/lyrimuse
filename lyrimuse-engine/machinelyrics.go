package main

import (
	"log"
	"os"
	"slices"
	"strings"
)

// 机器生成的歌词:腾讯音乐「天琴实验室」给没有官方歌词的歌用语音识别转写的那种。酷狗、QQ、酷我(以及转存它们的洛雪)都会交,
// `[by:]` 写着「天琴实验室AI生成v1.0」「天琴实验室生成」「天琴实验室AI识别v1.0」,或者正文首行是「AI语音识别」的字幕声明。
// 纯音乐、伴奏被配上别的歌的词就是这一类。
//
// 打分层对所有源一视同仁:这一轮有别家正文跟它一致(contentConsensusPeers,现有的互证口径),或者有一份人工词替它作证
// (machinewitness.go)就照常打分,都没有就判 scoreRejectMachineGenerated。存量里冠军是这种、又没有互证的条目由 resetMachineGeneratedLyrics 清掉、重新自动匹配。
// 见 09 章决策 430。

// machineLyricsCredit:`[by:]` 以它开头就是机器生成的。
const machineLyricsCredit = "天琴实验室"

// machineLyricsNotice:正文里出现它就是机器生成的(语音识别字幕的声明行)。
const machineLyricsNotice = "AI语音识别"

// lyricMachineGenerated:这份正文(LRC、KRC、YRC 都行,只看 `[by:]` 标签和正文文字)是机器生成的。
func lyricMachineGenerated(body string) bool {
	if body == "" {
		return false
	}
	return strings.HasPrefix(krcTag(body, "by"), machineLyricsCredit) || strings.Contains(body, machineLyricsNotice)
}

const (
	migrationMachineGeneratedLyrics        = "machine_generated_lyrics"
	migrationMachineGeneratedLyricsVersion = 1
	// migrationKuwoUncorroboratedLyrics:resetUncorroboratedKuwoLyrics 的水位。
	migrationKuwoUncorroboratedLyrics        = "kuwo_uncorroborated_lyrics"
	migrationKuwoUncorroboratedLyricsVersion = 1
)

// lyricsWinnerUncorroborated:产生这条现在这份歌词的那一轮判决(d,要带明细,见 withDecisionDetails)里,冠军就是它现在的来源、
// 冠军那条没有别家正文互证,也没有人工词作证。判决里找不到冠军那一条的不算:说不清有没有互证。
func lyricsWinnerUncorroborated(e enrichEntry, d *lyricsDecision) bool {
	if d == nil || d.Winner == "" || d.Winner != e.LyricsSource {
		return false
	}
	for _, c := range d.Candidates {
		if c.Source == d.Winner && !c.Instrumental && !c.TrackFoundNoLyrics {
			return c.MachineWitness == "" && !slices.ContainsFunc(c.ConsensusPeers, archivedSourceVouches)
		}
	}
	return false
}

// lyricsResetEligible:存量修复动得了的条目 —— 自动选的、没锁、没校准、没选定来源、没标纯音乐、有歌词。
func lyricsResetEligible(e enrichEntry, pinned bool) bool {
	return !e.lyricsFromUser() && !pinned && e.LyricsSourceChoice == "" && !e.Instrumental && !e.Lyrics.IsZero()
}

// machineLyricsResetCandidate:存量修复要看判决的那些条目 —— 动得了(lyricsResetEligible),正文是机器生成的。
func machineLyricsResetCandidate(e enrichEntry, pinned bool) bool {
	if !lyricsResetEligible(e, pinned) {
		return false
	}
	return lyricMachineGenerated(e.Lyrics.String()) || lyricMachineGenerated(e.LyricsYRC.String())
}

// kuwoLyricsResetCandidate:resetUncorroboratedKuwoLyrics、resetKuwoDurationMismatchLyrics 要看判决的条目 —— 动得了,歌词是酷我给的。
func kuwoLyricsResetCandidate(e enrichEntry, pinned bool) bool {
	return e.LyricsSource == lyricSourceKuwo && lyricsResetEligible(e, pinned)
}

// lyricsDecisionForCurrent:说的是现在这份歌词的那一槽判决 —— 有 LyricsDecisionApplied 用它,没有用最近一轮。
func lyricsDecisionForCurrent(e enrichEntry) *lyricsDecision {
	if e.LyricsDecisionApplied != nil {
		return e.LyricsDecisionApplied
	}
	return e.LyricsDecision
}

// resetMachineGeneratedLyrics:启动迁移。冠军是机器生成、又没有别家互证的条目(lyricsWinnerUncorroborated),歌词那一族清成
// 「还没解析过歌词」(resetRemovedSourceLyrics),导出的歌词文件、正文小文件、判决旁路文件一起删,交给补空扫描和播放时
// 按现行打分重新自动匹配:别的源有词就换上,有源说纯音乐就标纯音乐,都没有就是无歌词。有互证的照常留着。
//
// 位置(main.go):排在 importLyricsFromFiles 之后、exportLyricsFiles 之前,同 purgeRetiredLyricSources。读旁路文件不压在
// enrichMu 里。运行期这种候选在打分时就判废了,挂水位、只跑一次。
func resetMachineGeneratedLyrics() {
	scope := migrationScopeOf(migrationMachineGeneratedLyrics, migrationMachineGeneratedLyricsVersion).wholeLibraryOnly()
	if scope.skip() {
		return
	}
	pins := lyricsPinnedKeys() // 读文件,不能压在 enrichMu 里(见 lyricsPinnedKeys 头注)
	var list []lyricsResetPending
	enrichMu.Lock()
	for k, e := range scope.entries().all() {
		if machineLyricsResetCandidate(e, pins[k]) {
			list = append(list, lyricsResetPending{k, e})
		}
	}
	enrichMu.Unlock()
	reset, files := resetUncorroboratedWinners(list, pins, machineLyricsResetCandidate)
	// 点名全部:只有冠军是独家机器转写、又没被锁定的条目进来,条数很少。
	log.Printf("machine-generated lyrics: checked %d entries with machine-generated lyrics, reset %d with no other source agreeing for a new match, removed %d lyrics files: %s",
		len(list), len(reset), files, strings.Join(reset, "; "))
	scope.markDone(migrationMachineGeneratedLyrics, migrationMachineGeneratedLyricsVersion)
}

// resetUncorroboratedKuwoLyrics:启动迁移。冠军是酷我、又没有别家互证的条目,做法同 resetMachineGeneratedLyrics。酷我转存的
// 天琴机器转写原来认不出(署名在转换时丢了,kuwoMachineMark),这类条目里混着机器转写,存下的正文又没有署名、按正文认不出,
// 所以整类重选:是机器转写的这回判废,人工的多半还是选回酷我。位置紧跟 resetMachineGeneratedLyrics。见 09 章决策 438。
func resetUncorroboratedKuwoLyrics() {
	scope := migrationScopeOf(migrationKuwoUncorroboratedLyrics, migrationKuwoUncorroboratedLyricsVersion).wholeLibraryOnly()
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
	reset, files := resetUncorroboratedWinners(list, pins, kuwoLyricsResetCandidate)
	log.Printf("kuwo uncorroborated lyrics: checked %d kuwo entries, reset %d with no other source agreeing for a new match, removed %d lyrics files: %s",
		len(list), len(reset), files, strings.Join(reset, "; "))
	scope.markDone(migrationKuwoUncorroboratedLyrics, migrationKuwoUncorroboratedLyricsVersion)
}

// lyricsResetPending:存量修复挑出来、还要看判决的一条(调用方在锁里按 candidate 挑,拷一份出来)。
type lyricsResetPending struct {
	key string
	e   enrichEntry
}

// resetUncorroboratedWinners:resetWinnersWhere,判据是冠军就是现在的来源、没有别家互证(lyricsWinnerUncorroborated)。
func resetUncorroboratedWinners(list []lyricsResetPending, pins map[string]bool, candidate func(e enrichEntry, pinned bool) bool) (reset []string, files int) {
	return resetWinnersWhere(list, pins, candidate, lyricsWinnerUncorroborated)
}

// resetWinnersWhere:读 list 里每条产生现在这份歌词的那一槽判决(带明细),verdict 成立的清成没解析过,删掉它导出的歌词文件、
// 判决旁路文件和正文小文件。返回清掉的键(排好序)和删掉的歌词文件数。清的时候在锁里按 candidate 再认一遍,读判决那段时间里
// 被改过的不动。不在 enrichMu 里调。
func resetWinnersWhere(list []lyricsResetPending, pins map[string]bool, candidate func(e enrichEntry, pinned bool) bool,
	verdict func(e enrichEntry, d *lyricsDecision) bool) (reset []string, files int) {
	var hit []string
	for _, p := range list {
		if verdict(p.e, withDecisionDetails(p.key, lyricsDecisionForCurrent(p.e))) {
			hit = append(hit, p.key)
		}
	}
	enrichMu.Lock()
	for _, k := range hit {
		e, ok := enrichCache.get(k)
		if !ok || !candidate(e, pins[k]) {
			continue
		}
		cancelInFlightEnrichLocked(k)
		resetRemovedSourceLyrics(&e)
		enrichCache.set(k, e)
		reset = append(reset, k)
	}
	if len(reset) > 0 {
		enrichDirty = true
	}
	enrichMu.Unlock()
	slices.Sort(reset)
	if len(reset) > 0 {
		saveEnrichCache()
	}
	for _, k := range reset {
		for _, p := range lyricsFilesOwnedBy(k) {
			if os.Remove(p) == nil {
				files++
			}
		}
		removeDecisionSidecar(k)
		removeEmptiedLyricsBody(k)
	}
	return reset, files
}
