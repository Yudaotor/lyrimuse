package main

import (
	"bytes"
	"context"
	"errors"
	"log"
	"net/http"
	"os"
	"strconv"
	"time"
)

// 存在本机的 Unison 歌词隔一阵跟对方核对一次:它的数据许可要求被删掉的歌词本机也删,接口文档要求带 ETag 复查、别整份重取。
//
// 播到一首、上次核对过了 unisonRecheckInterval 才问,一次启动每首最多一次,走后台档。拿当初取到它的那个查询带 If-None-Match 问:
//   - 304:没变,只更新核对时刻。
//   - 200、还是这一份:对方改过正文或署名。正文是自动选的就全源重评一轮,换不换由那一轮定;判完才把新 ETag 和提交者记下,
//     没判成(来源没应答、引擎中途退出)的留着旧 ETag,下次照样看得出改过。这会儿不许换(锁定、校准过、关着自动升级)的
//     只更新提交者,同样留着旧 ETag,解锁之后再判。别的写法手上还是旧正文,各自播到时自己核对。
//   - 200 但答的是另一份、或 404:再按编号问这一份还在不在(查询条件跟着对方改歌名也会查不到)。编号答 404 才算删了。
//   - 别的(没连上、限流、被拒、解不开):当没问过,下次启动再说。
//
// 删了的:本机所有还用着这一份的条目(同一首的别的写法、同步副本)、同步留底、导出的歌词文件都清掉,在放的这首重新找一轮。
// 用户手改过的留着、不再核对:那是用户自己改出来的版本,出处照旧注明。原样采纳的不算手改,跟着删。
// 来源在设置里关着时不问(关掉就是不再请求它)。见 09 章决策 539。

// unisonRecheckInterval:距上次核对多久以上才再问。
const unisonRecheckInterval = 7 * 24 * time.Hour

// unisonRecheckTried:这次启动核对过的条目。读写持 enrichMu。
var unisonRecheckTried = map[string]bool{}

// unisonRecheckOnce:这次启动第一次问到这个 key 时返回 true。调用方持 enrichMu。
func unisonRecheckOnce(key string) bool {
	if unisonRecheckTried[key] {
		return false
	}
	unisonRecheckTried[key] = true
	return true
}

// unisonRecheckRecord:这条现在该核对的那份出处,没有要核对的为零值。正文的优先,其次纯文本的。
func unisonRecheckRecord(e enrichEntry, now time.Time) lyricsCreditRecord {
	due := func(c lyricsCreditRecord) bool {
		return c.recheckable() && now.Unix()-c.CheckedAt >= int64(unisonRecheckInterval/time.Second)
	}
	switch {
	case !e.Lyrics.IsZero() && !e.lyricsHandEdited() && due(e.LyricsCredit):
		return e.LyricsCredit
	case !e.PlainLyrics.IsZero() && due(e.PlainLyricsCredit):
		return e.PlainLyricsCredit
	}
	return lyricsCreditRecord{}
}

// needsUnisonRecheck:见文件头注。调用方持 enrichMu。
func needsUnisonRecheck(e enrichEntry, now time.Time) bool {
	return lyricSourceEnabled(lyricSourceUnison) && !unisonRecheckRecord(e, now).IsZero()
}

// sameLyric:两份出处说的是不是对方库里的同一份歌词。
func (c lyricsCreditRecord) sameLyric(o lyricsCreditRecord) bool {
	return c.By == o.By && c.ID > 0 && c.ID == o.ID
}

type unisonVerdict int

const (
	unisonVerdictUnknown unisonVerdict = iota
	unisonVerdictUnchanged
	unisonVerdictChanged
	unisonVerdictReplaced // 查询现在答的是别的一份,这一份还在
	unisonVerdictGone
)

// unisonRecheckVerdict 去问一次。fresh 是对方现在的应答(changed、replaced 时有)。
func unisonRecheckVerdict(ctx context.Context, rec lyricsCreditRecord) (v unisonVerdict, fresh unisonAnswer) {
	a, unchanged, err := unisonGet(ctx, unisonLyricsPath(rec.Query), rec.ETag)
	switch {
	case unchanged:
		return unisonVerdictUnchanged, a
	case err == nil && a.data.ID == rec.ID:
		return unisonVerdictChanged, a
	case err != nil && !unisonSaysNotFound(err):
		return unisonVerdictUnknown, a
	}
	switch _, _, byID := unisonGet(ctx, "/lyrics/"+strconv.FormatInt(rec.ID, 10), ""); {
	case byID == nil:
		return unisonVerdictReplaced, a
	case unisonSaysNotFound(byID):
		return unisonVerdictGone, a
	}
	return unisonVerdictUnknown, a
}

// unisonSaysNotFound:对方明确答了 404。参数它不收(400)不算。
func unisonSaysNotFound(err error) bool {
	var se unisonStatusError
	return errors.As(err, &se) && se == http.StatusNotFound
}

// recheckUnisonLyrics 核对一条,见文件头注。mayReplace:对方改过正文时能不能重评(没锁定、没校准过、开着自动升级)。调用方已置
// enrichInflight[key];ctx 是重新找歌词那一轮用的。
func recheckUnisonLyrics(ctx context.Context, key, artist, title, album string, durationSecs float64, mayReplace bool) {
	handedOver := false
	defer func() {
		if !handedOver {
			enrichMu.Lock()
			delete(enrichInflight, key)
			enrichMu.Unlock()
		}
	}()
	enrichMu.Lock()
	rec := unisonRecheckRecord(enrichCache.at(key), time.Now())
	enrichMu.Unlock()
	if rec.IsZero() {
		return
	}
	if _, cooling := sharedLyricSourceBreaker().coolingDown(lyricSourceUnison); cooling {
		return
	}
	askCtx, cancel := withCancelAfter(withBackgroundOutbound(context.Background()), bgBackfillTimeout)
	defer cancel()
	verdict, fresh := unisonRecheckVerdict(askCtx, rec)
	switch verdict {
	case unisonVerdictUnknown:
		return
	case unisonVerdictGone:
		// 这次启动里存着的旧答复也作废,不然重新找的那一轮又把它选回来。
		unisonForgetAnswers(rec.Query)
		refill := dropGoneUnisonLyrics(key, rec)
		if refill {
			handedOver = true
			retryLyricsUpgradeWith(ctx, key, artist, title, album, durationSecs, true, lyricsRescoreOpts{})
		}
		return
	case unisonVerdictChanged:
		unisonForgetAnswers(rec.Query)
	}
	if verdict == unisonVerdictChanged && !mayReplace && unisonBodyReplaceable(key, rec) {
		// 这会儿不许换,正文还是旧的:记了新 ETag,解锁之后就再也看不出改过。提交者照样更新。
		fresh.etag = rec.ETag
	}
	if verdict == unisonVerdictChanged && mayReplace && unisonBodyReplaceable(key, rec) {
		handedOver = true
		log.Printf("unison: %s  lyric %d was edited upstream, matching again", key, rec.ID)
		if rescoreLyrics(ctx, key, artist, title, album, durationSecs) {
			verdict = unisonVerdictUnknown
		}
		if ctx.Err() != nil {
			return
		}
	}
	noteUnisonChecked(key, rec, verdict, fresh)
	requestEnrichSaveFor(key)
}

// unisonBodyReplaceable:key 这条的正文是自动选的 rec 那一份。
func unisonBodyReplaceable(key string, rec lyricsCreditRecord) bool {
	enrichMu.Lock()
	defer enrichMu.Unlock()
	e := enrichCache.at(key)
	return rec.sameCheck(e.LyricsCredit) && !e.lyricsFromUser() && e.LyricsSource == lyricSourceUnison
}

// sameCheck:两份出处是拿同一个查询取到的同一份、同一版(ETag 相同),核对一次的答复对两边都成立。
func (c lyricsCreditRecord) sameCheck(o lyricsCreditRecord) bool {
	return c.sameLyric(o) && c.Query == o.Query && c.ETag == o.ETag
}

// unisonForgetAnswers:这个查询存下的答复、按歌存下的结果作废。
func unisonForgetAnswers(query string) {
	unisonAnswers.delete(query)
	unisonCache.reset()
}

// noteUnisonChecked 把核对结果记下:没变、答的是另一份的,记到用着同一版的全部条目上;改过的只记 key 这条,别的写法手上还是
// 旧正文,记了新 ETag 就再也看不出改过。verdict 给 unisonVerdictUnknown 时(改过、重评没判成)只记 key 这条的核对时刻。
func noteUnisonChecked(key string, rec lyricsCreditRecord, verdict unisonVerdict, fresh unisonAnswer) {
	now := time.Now().Unix()
	onlyKey := verdict == unisonVerdictChanged || verdict == unisonVerdictUnknown
	update := func(c *lyricsCreditRecord) bool {
		if !c.sameCheck(rec) {
			return false
		}
		c.CheckedAt = now
		// 答的是另一份时不记它的 ETag:记了,下次答 304 说的是那一份没变,这一份删没删就查不出来了。
		if verdict == unisonVerdictChanged {
			c.ETag = fresh.etag
			c.Submitter, c.SubmitterID = fresh.data.Submitter.DisplayName, fresh.data.Submitter.KeyID
			*c = c.verified()
		}
		return true
	}
	enrichMu.Lock()
	defer enrichMu.Unlock()
	for k, e := range enrichCache.all() {
		if onlyKey && k != key {
			continue
		}
		body, plain := update(&e.LyricsCredit), update(&e.PlainLyricsCredit)
		if body || plain {
			enrichCache.set(k, e)
			enrichDirty = true
		}
	}
}

// dropUnisonLyric 从一条里清掉对方删了的那一份。reset:正文就是它,整族清空了(调用方还要删导出的文件)。手改过的正文留着,
// 只去掉复查用的东西,之后不再问。纯函数。
func dropUnisonLyric(e *enrichEntry, rec lyricsCreditRecord) (changed, reset bool) {
	plainGone := e.PlainLyricsCredit.sameLyric(rec)
	switch {
	case !e.LyricsCredit.sameLyric(rec):
	case e.lyricsHandEdited():
		e.LyricsCredit.ID, e.LyricsCredit.Query, e.LyricsCredit.ETag, e.LyricsCredit.CheckedAt = 0, "", "", 0
		changed = true
	default:
		text, source, credit := e.PlainLyrics, e.PlainLyricsSource, e.PlainLyricsCredit
		resetRemovedSourceLyrics(e)
		e.LyricsSongwriters = nil
		e.setPlainLyrics(text, source, credit)
		changed, reset = true, true
	}
	if plainGone {
		e.setPlainLyrics(bodyText{}, "", lyricsCreditRecord{})
		changed = true
	}
	return changed, reset
}

// dropGoneUnisonLyrics 清掉本机所有还用着 rec 那一份的地方。返回 key 这条要不要重新找歌词(现在没有正文了)。
func dropGoneUnisonLyrics(key string, rec lyricsCreditRecord) (refill bool) {
	var hit, reset []string
	enrichMu.Lock()
	for k, e := range enrichCache.all() {
		changed, gone := dropUnisonLyric(&e, rec)
		if !changed {
			continue
		}
		if k != key {
			cancelInFlightEnrichLocked(k)
		}
		enrichCache.set(k, e)
		enrichDirty = true
		hit = append(hit, k)
		if gone {
			reset = append(reset, k)
		}
	}
	cur := enrichCache.at(key)
	refill = cur.Lyrics.IsZero() && !cur.Instrumental
	enrichMu.Unlock()
	saveEnrichCache()
	files := 0
	for _, k := range reset {
		for _, p := range lyricsFilesOwnedBy(k) {
			if os.Remove(p) == nil {
				files++
			}
		}
		removeDecisionSidecar(k)
		removeEmptiedLyricsBody(k)
	}
	page := []byte(rec.Page)
	pres := rewriteSongSharePres(func(raw []byte) bool { return bytes.Contains(raw, page) }, func(e *enrichEntry) bool {
		changed, _ := dropUnisonLyric(e, rec)
		return changed
	})
	log.Printf("unison: lyric %d was removed upstream, dropped it from %d entries, %d lyrics files, %d sync originals", rec.ID, len(hit), files, pres)
	return refill
}
