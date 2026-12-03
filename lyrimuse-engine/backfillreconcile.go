package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	neturl "net/url"
	"sort"
	"strings"
	"sync/atomic"
	"time"
)

// 隔离条目的核对:常驻进程的重发循环每轮先跑一次(startLfmRetryLoop),按时间戳逐条去 Last.fm 查隔离够久的收听
// (「发出去了但不知道结果」)。那边已经有 → 补记回执 "s";确认没有 → 排进重发队列、写 "r" 解除隔离,紧接着的那一轮
// 重发把它交上去。补交命令不碰隔离条目,只补没连 Last.fm 时记下的收听。见 12 章决策 69。
//
// 只读请求每把 key 都被拒(没订 Last.fm Pro)时核对发不出去:常驻进程这段时间整轮跳过、每段歇着只记一条日志;
// 这些收听照旧隔离,App 在 Last.fm 页列出条数,用户点「补交」才解除隔离交上去(backfill-lastfm -unverifiable,
// runBackfillUnverifiable),当初其实已经落库的会多出一条重复。见 12 章决策 114。
//
// 两个进程都会解除隔离(常驻进程核对后经 releaseQuarantined、补交子命令交之前经 releaseUnverifiableBatch),都在收听日志的
// 跨进程锁里先重读再写:同一条只有一边放得出,另一边看到已经解除就不交。
//
// 只核对隔离行记的账号(listenLogLine.U)就是当前账号的:查的是当前账号的 user.getRecentTracks,重交也交到当前账号,
// 换过账号的旧收听在新账号上当然「查不到」,放出来就成了往新账号里写一条删不掉的别人的收听。所以换过账号的、
// 以及老版本写下的不记账号的隔离行一律不核对,一直隔离着,过了回溯窗口自然不再算 —— 少补几条,不往别的账号里写。

// backfillReleaseAfter:隔离不到这么久的不查。刚落库的 scrobble 要过几分钟才出现在 user.getRecentTracks 里,
// 查早了会把已经落库的当成没有、再交一遍。
const backfillReleaseAfter = 15 * time.Minute

// quarantineCheckPausedUntil:核对因只读请求歇着而跳过时,已经记过日志的那段歇着到哪一刻(UnixNano),同一段只记一条。
// quarantineOtherAccountLogged:上次记过日志的「别的账号名下的隔离条数」,条数没变不再记。只在重发循环一个 goroutine 里用。
var (
	quarantineCheckPausedUntil   atomic.Int64
	quarantineOtherAccountLogged atomic.Int64
)

// backfillLookupPause:逐条查之间的间隔(Last.fm 条款不许持续每秒多次调用)。变量只为单测能调成 0。
var backfillLookupPause = time.Second

// quarantinedListen 是一条还隔离着的收听;quarantinedAt 是隔离那一行的写盘时刻,account 是那一行记的账号(老行为空)。
type quarantinedListen struct {
	line          listenLogLine
	quarantinedAt int64
	account       string
}

// quarantinedBackfillListens:还隔离着、没有回执、在回溯窗口内、按当前开关仍算一次收听的,按 uts 升序。
func quarantinedBackfillListens(now time.Time) []quarantinedListen {
	f := foldListenLog(readListenLog())
	cutoff := now.Add(-backfillMaxAge).Unix()
	var out []quarantinedListen
	for uts, at := range f.quarantined {
		l, ok := f.listens[uts]
		if !ok || f.submitted[uts] || uts < cutoff || tooShortToScrobble(l.DUR) {
			continue
		}
		out = append(out, quarantinedListen{line: l, quarantinedAt: at, account: f.quarantinedBy[uts]})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].line.UTS < out[j].line.UTS })
	return out
}

// releaseQuarantined 追加一条解除隔离("r"):核对过 Last.fm 上确实没有这一条,或者核对不了、用户点了补交。
// 在收听日志的跨进程锁里先重读:这一条已经不隔离(别的进程刚放过)或已有回执就不写、交回 false;
// 还隔离着就先跑 before(可为 nil),再写 "r"。写不进去就还是隔离着。
func releaseQuarantined(uts int64, before func()) (bool, error) {
	line := listenLogLine{T: "r", V: listenLogSchemaVersion, UTS: uts, AT: time.Now().Unix()}
	return appendListenLogLineIf(line, func(lines []listenLogLine) bool {
		f := foldListenLog(lines)
		if _, q := f.quarantined[uts]; !q || f.submitted[uts] {
			return false
		}
		if before != nil {
			before()
		}
		return true
	})
}

// reconcileQuarantined 核对隔离够久的收听,返回补记了回执的条数和排进重发队列的条数。查询出错(限流、网络)或写盘
// 失败就停下,剩下的照旧隔离,下一轮再查。
//
// 解除的顺序是先入队、再写 "r",两步都在 releaseQuarantined 的锁里:中间这段时间它在收听日志里还隔离着,补交命令
// (另一个进程)不会交它;写完 "r" 之后它排在重发队列里,补交同样跳过(stillPendingForBackfill)。反过来写,中间那段
// 时间它就是一条普通的待补收听。查的这一两秒里补交子命令已经把它放出去交了的,这边不再入队。重发在同一个
// goroutine 里、排在这之后跑,看到的已经是写过 "r" 的日志。
func reconcileQuarantined(ctx context.Context, s *lastfmScrobbler, now time.Time) (recovered, released int) {
	var due []quarantinedListen
	otherAccount := 0
	for _, q := range quarantinedBackfillListens(now) {
		if now.Unix()-q.quarantinedAt < int64(backfillReleaseAfter/time.Second) {
			continue
		}
		if s.user == "" || !strings.EqualFold(q.account, s.user) {
			otherAccount++
			continue
		}
		due = append(due, q)
	}
	if prev := quarantineOtherAccountLogged.Swap(int64(otherAccount)); otherAccount > 0 && int64(otherAccount) != prev {
		log.Printf("lastfm retry: %d quarantined listen(s) left unchecked: not quarantined under the current Last.fm account", otherAccount)
	}
	if len(due) == 0 {
		return 0, 0
	}
	key := lastfmReadKey(s.quarantineCheckPrimaryKey())
	if until, paused := lastfmReadsPausedUntil(key); paused {
		noteQuarantineCheckPaused(len(due), until)
		return 0, 0
	}
	log.Printf("lastfm retry: checking %d quarantined listen(s) against Last.fm", len(due))
	for i, q := range due {
		if i > 0 && !sleepCtx(ctx, backfillLookupPause) {
			return recovered, released
		}
		found, err := s.lastfmHasScrobbleAt(ctx, key, q.line.UTS)
		if err != nil {
			// key 被拒不算核对失败:结论已记进这把 key,下一轮换另一把或歇着;每把都被拒时同一段只记一条。
			var apiErr *lastfmAPIError
			if !errors.As(err, &apiErr) || apiErr.class() != lastfmErrKeyRejected {
				warnf("lastfm retry: quarantine check stopped, %d left as they are: %v", len(due)-i, err)
			} else if until, paused := lastfmReadsPausedUntil(key); paused {
				noteQuarantineCheckPaused(len(due)-i, until)
			}
			return recovered, released
		}
		if found {
			if err := markBackfilledChecked(q.line.UTS); err != nil {
				warnf("lastfm retry: quarantine check stopped, receipt could not be written: %v", err)
				return recovered, released
			}
			recovered++
			continue
		}
		// 歌手、专辑用收听日志里的原样标签,写法在重发时取(scrobble 里的 resolveScrobbleTags),跟补交同一个口径。
		ok, err := releaseQuarantined(q.line.UTS, func() {
			enqueueLastfmRetry(lfmRetryItem{User: s.user, Timestamp: q.line.UTS, Artist: q.line.AR, Title: q.line.TI,
				Album: q.line.AL, Duration: q.line.DUR})
		})
		if err != nil {
			warnf("lastfm retry: quarantine check stopped, release could not be written: %v", err)
			return recovered, released
		}
		if ok {
			released++
		}
	}
	log.Printf("lastfm retry: quarantine check — %d already on Last.fm, %d queued for resubmission", recovered, released)
	return recovered, released
}

// noteQuarantineCheckPaused:只读请求每把 key 都被拒、核对歇到 until;同一段歇着只记一条日志。
func noteQuarantineCheckPaused(left int, until time.Time) {
	if quarantineCheckPausedUntil.Swap(until.UnixNano()) == until.UnixNano() {
		return
	}
	log.Printf("lastfm retry: %d quarantined listen(s) left unchecked: read requests rejected on every API key, paused until %s",
		left, until.Format(time.RFC3339))
}

// quarantineCheckPrimaryKey:隔离核对先用的那把只读 key(编目那把,即 config.lastfmReadPrimaryKey;没有就用写的那把),
// 发请求前还要经 lastfmReadKey 挑。
func (s *lastfmScrobbler) quarantineCheckPrimaryKey() string {
	if s.catalog != nil && s.catalog.apiKey != "" {
		return s.catalog.apiKey
	}
	return s.apiKey
}

// lastfmHasScrobbleAt:这个账号在 Last.fm 上有没有时间戳正好是 uts 的 scrobble。只认时间戳:提交时发的就是 uts,
// 而歌手、歌名可能被 Last.fm 改写过。user.getRecentTracks 不需要签名;key 是调用方经 lastfmReadKey 挑好的只读 key,
// 结论跟别的只读请求一样记进这把 key(noteLastfmKeyRejected / noteLastfmReadOK)。
func (s *lastfmScrobbler) lastfmHasScrobbleAt(ctx context.Context, key string, uts int64) (bool, error) {
	if err := lastfmReadsPausedError("user.getrecenttracks", key); err != nil {
		return false, err
	}
	u := fmt.Sprintf(
		"https://ws.audioscrobbler.com/2.0/?method=user.getrecenttracks&user=%s&api_key=%s&format=json&limit=50&from=%d&to=%d",
		neturl.QueryEscape(s.user), neturl.QueryEscape(key), uts-1, uts+1)
	ctx, cancel := context.WithTimeout(ctx, backfillRequestTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return false, err
	}
	req.Header.Set("User-Agent", clientName)
	resp, err := doHTTPTracked(s.hc, req)
	if err != nil {
		return false, err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		return false, err
	}
	page, err := parseLastfmRecent(body)
	var apiErr *lastfmAPIError
	if errors.As(err, &apiErr) {
		apiErr.Status = resp.StatusCode
		noteLastfmKeyRejected(key, apiErr)
		return false, err
	}
	if resp.StatusCode != http.StatusOK {
		statusErr := lastfmResponseError("user.getrecenttracks", resp.StatusCode, 0, "", resp.Header.Get("Content-Type"), body)
		if errors.As(statusErr, &apiErr) {
			noteLastfmKeyRejected(key, apiErr)
		}
		return false, statusErr
	}
	if err != nil {
		return false, err
	}
	noteLastfmReadOK(key)
	for _, t := range page.Done {
		if t.UTS == uts {
			return true, nil
		}
	}
	return false, nil
}

// lastfmReadsRejectedOnEveryKey:只读请求能用的每把 key(primary 和内置的)最近一次结论都是被拒。只看结论、不看歇没歇到点:
// 到点那一次探测之前,结论仍是被拒。没有任何 key 时为 false。
func lastfmReadsRejectedOnEveryKey(primary string) bool {
	keys := make([]string, 0, 2)
	if primary != "" {
		keys = append(keys, primary)
	}
	if b, ok := lastfmBuiltin(); ok && b.key != primary {
		keys = append(keys, b.key)
	}
	for _, k := range keys {
		if h, ok := lastfmKeyHealthOf(k); !ok || h.State != lastfmKeyStateRejected {
			return false
		}
	}
	return len(keys) > 0
}

// unverifiableQuarantined:当前账号名下还隔离着、而只读请求每把 key 都被拒(核对发不出去)的收听,按 uts 升序。
// 读得通时返回 nil:那些由常驻进程核对(reconcileQuarantined)。别的账号、不记账号的隔离行不算(理由同文件头)。
func unverifiableQuarantined(now time.Time, s *lastfmScrobbler) []quarantinedListen {
	if s == nil || s.user == "" || !lastfmReadsRejectedOnEveryKey(s.quarantineCheckPrimaryKey()) {
		return nil
	}
	var out []quarantinedListen
	for _, q := range quarantinedBackfillListens(now) {
		if strings.EqualFold(q.account, s.user) {
			out = append(out, q)
		}
	}
	return out
}

// runBackfillUnverifiable:核对不了的隔离收听(unverifiableQuarantined),用户点了「补交」:只交这几条,别的待补收听
// 不在这一趟里交。当初那次提交其实已经落库的话,Last.fm 上会多一条重复的。
// dryRun 只列出会交哪些(Eligible / Items),不写收听日志、不发请求。
//
// 隔离按批解除:每批发送前才给这一批写 "r"(releaseUnverifiableBatch,放出来就会交的才放);这一批确定没落库就停手
// (限流、凭据失效、总时限到点没发出去)或回执、隔离标记写不进时,放出来没交成的写回隔离。中途停手时没轮到的批次从没放过,
// 照旧隔离、照旧列在 Last.fm 页。每批之前重读 key 结论:只读接口这期间恢复了,剩下的留给常驻进程核对、不盲交,
// 条数记在 LeftToCheck。
func runBackfillUnverifiable(ctx context.Context, s *lastfmScrobbler, dryRun bool) backfillOutcome {
	if s == nil {
		return backfillOutcome{AbortedReason: "last.fm not configured"}
	}
	qs := unverifiableQuarantined(time.Now(), s)
	if dryRun {
		out := backfillOutcome{Eligible: len(qs), Unverifiable: len(qs), Items: make([]backfillItem, 0, len(qs))}
		for i := len(qs) - 1; i >= 0; i-- {
			l := qs[i].line
			out.Items = append(out.Items, backfillItem{UTS: l.UTS, Artist: l.AR, Title: l.TI, Album: l.AL, Dur: l.DUR})
		}
		return out
	}
	if len(qs) == 0 {
		return backfillOutcome{}
	}
	pending := make([]listenLogLine, len(qs))
	for i, q := range qs {
		pending[i] = q.line
	}
	log.Printf("backfill: submitting %d quarantined listen(s) that cannot be checked against Last.fm", len(pending))
	now := time.Now()
	readsBack := false
	leftToCheck := 0
	out := submitBackfill(ctx, s, pending, backfillOutcome{Eligible: len(pending)}, backfillGate{
		ready: func(batch []listenLogLine) ([]listenLogLine, error) {
			reloadLastfmKeyVerdicts()
			if readsBack || !lastfmReadsRejectedOnEveryKey(s.quarantineCheckPrimaryKey()) {
				if !readsBack {
					log.Printf("backfill: Last.fm reads work again, leaving the rest quarantined for the automatic check")
				}
				readsBack = true
				leftToCheck += len(batch)
				return nil, nil
			}
			return releaseUnverifiableBatch(batch, now, s.user)
		},
		unsent: func(batch []listenLogLine) {
			for _, l := range batch {
				if err := markQuarantinedChecked(l.UTS, s.user); err != nil {
					warnf("backfill: %d listen(s) released but not submitted could not be quarantined again: %v", len(batch), err)
					return
				}
			}
		},
	})
	out.LeftToCheck = leftToCheck
	return out
}

// releaseUnverifiableBatch:-unverifiable 每批发送前解除隔离,一次加锁、一次读、一次写。只放此刻还隔离着、没有回执、
// 放出来就会被交的(backfillWanted,口径同普通补交,含「不在常驻进程重发队列里」),交回放了哪几条;别的一条不写 "r",
// 照旧隔离。重发队列也在锁里读:常驻进程重发一轮撞上结果不明时先写 "q"、轮末才移出队列,这段时间里它既隔离着又排在
// 队列里,放出来却不交的话,轮末移出队列后就成了普通待补。见 12 章决策 118。
// 写不进时交回本来要放的全部和错误:一次写入写进了几行说不准,调用方都放回隔离。
func releaseUnverifiableBatch(batch []listenLogLine, now time.Time, user string) ([]listenLogLine, error) {
	cutoff := now.Add(-backfillMaxAge).Unix()
	at := time.Now().Unix()
	var released []listenLogLine
	_, err := appendListenLogLinesIf(func(lines []listenLogLine) []listenLogLine {
		f := foldListenLog(lines)
		queued := map[int64]bool{}
		for _, ts := range lfmRetryQueuedTimestamps() {
			queued[ts] = true
		}
		var marks []listenLogLine
		for _, l := range batch {
			cur, ok := f.listens[l.UTS]
			if _, q := f.quarantined[l.UTS]; !ok || !q || backfillWanted(f, cur, user, cutoff, queued) != backfillWant {
				continue
			}
			released = append(released, l)
			marks = append(marks, listenLogLine{T: "r", V: listenLogSchemaVersion, UTS: l.UTS, AT: at})
		}
		return marks
	})
	return released, err
}
