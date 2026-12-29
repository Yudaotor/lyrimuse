package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"slices"
	"strings"
	"time"
	"unicode"
)

// 存量里早先预生成、读音算法改过之后已经过时的读音,按现在的算法重算。
//
// App 优先显示 lyrics_roma,导出的 .roma.lrc 也是它;预生成的那份不重算,就一直停在生成那天的算法上。
// 只换我们自己生成的:手改过的(manual_lyrics)、粤语歌(读音只认粤拼)、台语歌(不标读音)整条跳过;其余交给 helper 判
// (stale_roma:逐行跟现算、跟旧读法各比一次,有一份八成以上一字不差才算,见 LyricsRomanization.refreshedGeneratedRomanization),
// 歌词源给的对不上、原样不动。helper 判过才在回包里带 stale_checked,比引擎旧的 helper 不认这个入参,不带就不换。其余流程同
// koreanroma.go(后台、锁外调 helper,写回时正文和读音都还是当初那份才换,没跑完不记水位)。见 10 章决策 43。

// staleRomaDelay:启动后等这么久再开始,排在韩文那道迁移后面,不跟启动后第一轮解析抢资源。
const staleRomaDelay = 3 * time.Minute

// errStaleCheckUnsupported:helper 回了 ok 却没带 stale_checked —— 它没判「是不是过时的预生成」,回的读音不能拿来换。
var errStaleCheckUnsupported = errors.New("lyrics-romanize did not check stale_roma")

// errStaleRomaCleared:存着的是过时的预生成,而现在整首不该有读音,迁移把它清掉(不是故障)。
var errStaleRomaCleared = errors.New("stale generated romanization should be empty")

// staleRomaRegenerator 是迁移实际调用的 helper;测试换成假实现。
var staleRomaRegenerator = onDeviceRegenerateStaleRoma

// onDeviceRegenerateStaleRoma:stored 是早先预生成、已经过时的那份,就返回按现在的算法重算的读音;不是返回空串。
// 是、而现在整首不该有读音,返回 errStaleRomaCleared。找不到 helper、helper 没判,返回错误,迁移据此不记水位。
// kanaDonor 是条目借来的假名标注(LyricsKana),重算按它标。
func onDeviceRegenerateStaleRoma(lyrics, stored, kanaDonor string) (string, error) {
	if lyrics == "" || stored == "" {
		return "", nil
	}
	reply, err := runLyricsRomanize(romanizeRequest{Lyrics: lyrics, StaleRoma: stored, KanaDonor: kanaDonor})
	if err != nil {
		return "", err
	}
	return staleRomaFromReply(reply)
}

// staleRomaBatchSize:一次交给 helper 判几首。起一次 helper 光装分词器和音译表就要一百多毫秒,逐首起,几千首的库要跑一两个小时。
const staleRomaBatchSize = 40

// staleRomaBatcher 是迁移整批判的那一步,回的条数跟 items 一样;测试换成假实现,nil 就逐首问(staleRomaRegenerator)。
var staleRomaBatcher = onDeviceRegenerateStaleRomaBatch

// staleBatchItem / staleBatchReply:lyrics-romanize 批量判存量的入参和回包(协议见 lyrics-romanize/main.swift)。
type staleBatchItem struct {
	Lyrics    string `json:"lyrics"`
	StaleRoma string `json:"stale_roma"`
	KanaDonor string `json:"kana_donor,omitempty"`
}

type staleBatchReply struct {
	OK      bool `json:"ok"`
	Results []struct {
		Roma    string `json:"roma"`
		Cleared bool   `json:"cleared"`
	} `json:"stale_results"`
}

// onDeviceRegenerateStaleRomaBatch 同 onDeviceRegenerateStaleRoma,一次判一批。整批没判成(helper 出错、不认这个入参)返回错误。
func onDeviceRegenerateStaleRomaBatch(items []storedRomaItem) ([]romaAnswer, error) {
	req := make([]staleBatchItem, len(items))
	for i, it := range items {
		req[i] = staleBatchItem{Lyrics: it.lyrics, StaleRoma: it.roma, KanaDonor: it.kana}
	}
	out, err := runLyricsRomanizeRaw(map[string]any{"stale_items": req}, romanizeHelperTimeout+time.Duration(len(items))*time.Second)
	if err != nil {
		return nil, err
	}
	return staleAnswersFromReply(out, len(items))
}

// staleAnswersFromReply:条数对不上、没带 stale_results(helper 不认 stale_items)是 errStaleCheckUnsupported。
func staleAnswersFromReply(out []byte, want int) ([]romaAnswer, error) {
	var reply staleBatchReply
	if err := json.Unmarshal(out, &reply); err != nil {
		return nil, fmt.Errorf("parse lyrics-romanize output: %w", err)
	}
	if !reply.OK || len(reply.Results) != want {
		return nil, errStaleCheckUnsupported
	}
	answers := make([]romaAnswer, want)
	for i, r := range reply.Results {
		answers[i].roma = r.Roma
		if r.Cleared {
			answers[i].err = errStaleRomaCleared
		}
	}
	return answers, nil
}

// staleRomaFromReply:ok:false(不是过时的预生成)是空串;ok 却没带 stale_checked 是 errStaleCheckUnsupported。
func staleRomaFromReply(reply romanizeReply) (string, error) {
	if !reply.OK {
		return "", nil
	}
	if !reply.StaleChecked {
		return "", errStaleCheckUnsupported
	}
	if reply.StaleCleared {
		return "", errStaleRomaCleared
	}
	return reply.Roma, nil
}

// startStaleGeneratedRomaMigration:常驻进程启动后调。范围照迁移水位定(migrationScopeOf),这一轮不用扫就什么都不做。
func startStaleGeneratedRomaMigration(ctx context.Context) {
	scope := migrationScopeOf(migrationStaleGeneratedRoma, migrationStaleGeneratedRomaVersion)
	if scope.skip() {
		return
	}
	go func() {
		if !waitBackgroundStart(ctx, staleRomaDelay) {
			return
		}
		migrateStaleGeneratedRoma(ctx, scope)
	}()
}

// isStaleRomaCandidate:有读音、正文里有假名 / 谚文 / 汉字或 helper 会出读音的别的文字(hasWorldReadingScript,含冒充
// 拉丁字母的形近字母)、正文和读音用户都没手改过(userRomaHeld)、不是粤语或台语歌的条目值得问 helper。见 10 章决策 65。
func isStaleRomaCandidate(e enrichEntry) bool {
	if e.Lyrics.IsZero() || e.LyricsRoma.IsZero() || e.ManualLyrics || e.userRomaHeld() ||
		e.SongLanguage == songLanguageCantonese || e.SongLanguage == songLanguageHokkien {
		return false
	}
	lyrics := e.Lyrics.String()
	return strings.ContainsFunc(lyrics, func(r rune) bool {
		return unicode.In(r, unicode.Hiragana, unicode.Katakana, unicode.Hangul, unicode.Han)
	}) || hasWorldReadingScript(lyrics)
}

// migrateStaleGeneratedRoma 是迁移本体,返回换了几条。
func migrateStaleGeneratedRoma(ctx context.Context, scope migrationScope) int {
	var items []storedRomaItem
	enrichMu.Lock()
	for k, e := range scope.entries().all() {
		if isStaleRomaCandidate(e) {
			items = append(items, storedRomaItem{key: k, lyrics: e.Lyrics.String(), roma: e.LyricsRoma.String(), kana: e.LyricsKana})
		}
	}
	enrichMu.Unlock()
	replaced, complete := regenerateStoredRoma(ctx, items, storedRomaRegeneration{
		label:       "stale generated romanization",
		regenerate:  func(it storedRomaItem) (string, error) { return staleRomaRegenerator(it.lyrics, it.roma, it.kana) },
		batch:       staleRomaBatcher,
		batchSize:   staleRomaBatchSize,
		unsupported: errStaleCheckUnsupported,
		cleared:     errStaleRomaCleared,
	})
	if complete {
		scope.markDone(migrationStaleGeneratedRoma, migrationStaleGeneratedRomaVersion)
	}
	return replaced
}

// storedRomaRegeneration:一道「把存着的读音交给 helper 判、该换就换」的存量迁移。
type storedRomaRegeneration struct {
	label      string
	regenerate func(storedRomaItem) (string, error)
	// batch 非 nil 时每 batchSize 条一起问;整批没问成就这一批逐条问。
	batch     func([]storedRomaItem) ([]romaAnswer, error)
	batchSize int
	// unsupported:helper 不认这道迁移的入参,后面每一条结果都一样,不再一条条白问。cleared:这一条该清空(可为 nil)。
	unsupported, cleared error
}

// romaAnswer:一条问完的结果,含义同 regenerate 的两个返回值。
type romaAnswer struct {
	roma string
	err  error
}

// ask 问一批(不分批时是一条),回的条数跟 chunk 一样;逐条问时碰上「后面都不用问了」的错误就停,少回几条。
func (m storedRomaRegeneration) ask(chunk []storedRomaItem) []romaAnswer {
	if m.batch != nil {
		answers, err := m.batch(chunk)
		if err == nil && len(answers) == len(chunk) {
			return answers
		}
		warnf("%s: batch of %d failed, asking one by one: %v", m.label, len(chunk), err)
	}
	var answers []romaAnswer
	for _, it := range chunk {
		roma, err := m.regenerate(it)
		answers = append(answers, romaAnswer{roma, err})
		if m.stops(err) {
			break
		}
	}
	return answers
}

// stops:这种错误后面每一条结果都一样。
func (m storedRomaRegeneration) stops(err error) bool {
	return err != nil && (errors.Is(err, errRomanizeHelperMissing) || (m.unsupported != nil && errors.Is(err, m.unsupported)))
}

// regenerateRest:两次之间歇多久(= 上一次用了多久)。返回 false = ctx 取消了。单测换成记录的。
var regenerateRest = sleepCtx

// kana 是条目借来的假名标注;写回时它也得还是当初那份。
type storedRomaItem struct{ key, lyrics, roma, kana string }

// regenerateStoredRoma 把候选逐条交给 helper,该换的换掉,返回换了几条、是不是全部问成也存成了(调用方据此记水位)。
// helper 是子进程,锁外调;写回时正文和读音都还是当初读到的那份才换(期间被重评分、手改过的不动)。找不到 helper、
// 调用出错、中途收到退出信号、换完没存成都算没跑完。每问完一次歇一段跟它一样长的时间,全库几千条时 CPU 最多占半个核。
func regenerateStoredRoma(ctx context.Context, items []storedRomaItem, m storedRomaRegeneration) (int, bool) {
	fresh := make(map[string]string)
	complete := true
	failed := 0
	var busy time.Duration
	size := 1
	if m.batch != nil {
		size = max(1, m.batchSize)
	}
asking:
	for chunk := range slices.Chunk(items, size) {
		if !regenerateRest(ctx, busy) || !waitLowPowerOff(ctx) {
			complete = false
			break
		}
		started := time.Now()
		answers := m.ask(chunk)
		busy = time.Since(started)
		for i, a := range answers {
			it := chunk[i]
			if m.cleared != nil && errors.Is(a.err, m.cleared) {
				fresh[it.key] = ""
				continue
			}
			if a.err != nil {
				complete = false
				failed++
				if failed == 1 {
					warnf("%s: helper failed key=%q: %v", m.label, it.key, a.err)
				}
				if m.stops(a.err) {
					break asking
				}
				continue
			}
			if a.roma != "" && a.roma != it.roma {
				fresh[it.key] = a.roma
			}
		}
	}

	var replaced []string
	enrichMu.Lock()
	for _, it := range items {
		roma, ok := fresh[it.key]
		if !ok {
			continue
		}
		e, ok := enrichCache.get(it.key)
		if !ok || !e.Lyrics.EqualString(it.lyrics) || !e.LyricsRoma.EqualString(it.roma) || e.LyricsKana != it.kana {
			continue
		}
		e.LyricsRoma = bt(roma)
		enrichCache.set(it.key, e)
		replaced = append(replaced, it.key)
	}
	if len(replaced) > 0 {
		enrichDirty = true // 不置脏 saveEnrichCache 不写盘
	}
	enrichMu.Unlock()
	if len(replaced) > 0 {
		if err := saveEnrichCacheChecked(); err != nil {
			// 换好的留在内存里、脏标记已还原,之后哪一次保存成功都会写下;水位不记,下次启动再核一遍。
			warnf("%s: save failed regenerated=%d: %v", m.label, len(replaced), err)
			complete = false
		}
		exportLyricsFilesFor(replaced...)
	}
	slog.Info(m.label+": done", "candidates", len(items), "regenerated", len(replaced),
		"failed", failed, "complete", complete)
	return len(replaced), complete
}
