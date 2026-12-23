package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"log/slog"
	"net/http"
	neturl "net/url"
	"os"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// ListenBrainz 补交 —— 把本地收听日志(listenlog.go)里 ListenBrainz 还没有的收听按 listen_type=import 交上去。
//
// 跟 Last.fm 回填(backfill.go)的差别都来自服务本身:ListenBrainz 的唯一索引是「用户 + listened_at + recording_msid」,msid 由曲名、
// 歌手、专辑、音轨号、时长(不分大小写)算出,同一份载荷交两次只存一条,所以超时、断网都可以原样重交,没有隔离那一套;
// 任一项写法不同就是两条,别的客户端交的同一次收听它不认。import 一次最多 1000 条,没有两周的回溯上限。
//
// 哪些算「还没交」(pendingLBBackfillListens):收听日志里的 "l" 行,去掉 ListenBrainz 已有的("b" 行、"l" 行带 B=1)、
// 拒收过的("bx")、测试曲(isTestTrack)、短于 30 秒的(ListenBrainz 那一路本来就不交)、播放器在「提交收听的播放器」里
// 被排除的(按行上记的 P 和此刻的名单)、还排在常驻进程待重发队列或留档里的(那边会交 / 已拒收)、时刻早于 lbMinListenedAt 的。
//
// 交之前先拉 ListenBrainz 上同一时间窗已有的收听比一遍(lbExistingListens),已经有的只记 "b" 不交:用户在 ListenBrainz 网站
// 从 Last.fm、Spotify 导入过,或者当时实时提交成功了但日志没记 B,都会落在这里。比对口径见 lbListenAlreadyThere。
// 交成功的整批记 "b";一批 400 时对半拆开再交,拆到单条还拒收的记 "bx"。限速、连不上、令牌被拒就停手,没交的留在清单里,
// 下次补交接着交。见 12 章决策 129。
const (
	// lbImportMaxListens:submit-listens 一次最多 1000 条(MAX_LISTENS_PER_REQUEST)。
	lbImportMaxListens = 1000
	// lbMinListenedAt:ListenBrainz 收的最早收听时刻,UTC 2002 年 10 月 1 日零点(服务端 LISTEN_MINIMUM_TS)。早于它的整批回 400;
	// 服务端报错文案里写的 1033410600 比实际下限早 5.5 小时。见 12 章决策 214。
	lbMinListenedAt = 1033430400
	// lbBackfillRequestTimeout:单个请求的时限。import 一批 1000 条,ListenBrainz 处理得慢,给宽一些。
	lbBackfillRequestTimeout = 60 * time.Second
	// lbExistingMaxPages:交一批之前比对时,同一时间窗最多往回翻几页(每页 1000 条)。翻不完的那段不比对,照交:服务端只挡同一份载荷。
	lbExistingMaxPages = 10
	// lbExistingMatchSlack:比对时 listened_at 容许差几秒。别的客户端(Spotify 导入、Last.fm 导入)记的开始时刻跟本机差几秒。
	lbExistingMatchSlack = 10
)

// lbBackfillPause:两个请求之间至少隔多久(ListenBrainz 要求每个客户端约每秒不超过 1 次)。变量只为单测调成 0。
var lbBackfillPause = time.Second

// lbBackfillProgressPath:真补交时进度写在这里(App 的 ListenBrainzBackfillService.progressURL 轮询它),跑完删掉。空 = 不写。
var lbBackfillProgressPath string

// lbBackfillOutcome 是一次补交(或空跑)的结果,一行 JSON 交给 App(ListenBrainzBackfillService.Outcome,字段两边一致)。
type lbBackfillOutcome struct {
	// 还没交的条数(空跑时就是待补数;真跑时是开跑那一刻的)。
	Eligible int `json:"eligible"`
	// 待补里最早、最晚一条的收听时刻(unix 秒),给界面写「补的是哪段」。没有待补时为 0。
	Oldest int64 `json:"oldest,omitempty"`
	Newest int64 `json:"newest,omitempty"`
	// ListenBrainz 收下的条数。
	Accepted int `json:"accepted"`
	// 交之前比对发现 ListenBrainz 上已经有、只记了标记没交的条数。
	AlreadyThere int `json:"alreadyThere"`
	// ListenBrainz 拒收(400)、以后不再交的条数。
	Rejected int `json:"rejected"`
	// 跑完还没交的条数(中途停手时 > 0,下次补交接着交)。
	Remaining int `json:"remaining"`
	// 中途停手的原因。空 = 跑完了。
	AbortedReason string `json:"abortedReason,omitempty"`
	// 待补的每一条(只在 -dry-run -list 时给,按收听时刻升序),「补交本机记录」的「查看…」浮层只读列出。
	Items []lbBackfillItem `json:"items,omitempty"`
}

// lbBackfillItem 是待补清单里的一条:收听时刻、歌手、歌名、专辑、播放器 bundle id(取自本机收听日志)。
type lbBackfillItem struct {
	UTS    int64  `json:"uts"`
	Artist string `json:"ar"`
	Title  string `json:"ti"`
	Album  string `json:"al,omitempty"`
	Player string `json:"p,omitempty"`
}

// lbBackfillItems 把待补的收听日志行转成清单条目,顺序不变。
func lbBackfillItems(pending []listenLogLine) []lbBackfillItem {
	items := make([]lbBackfillItem, len(pending))
	for i, l := range pending {
		items[i] = lbBackfillItem{UTS: l.UTS, Artist: l.AR, Title: l.TI, Album: l.AL, Player: l.P}
	}
	return items
}

type lbBackfillProgress struct {
	Total int `json:"total"`
	// Done:已有着落(ListenBrainz 已有、收下、拒收)的条数,这一批里每有一步着落就更新,不等整批交完。
	Done int `json:"done"`
	// Phase:lbBackfillPhaseRead = 交这一批之前还在读 ListenBrainz 上同一段已有的收听,Read 是这一批已读到的条数;
	// lbBackfillPhaseLookup = 交之前在查匹配条目(prefetchLBLookups),这一批要查 LookupTotal 首、查完 LookupDone 首;空 = 在交。
	Phase       string `json:"phase,omitempty"`
	Read        int    `json:"read,omitempty"`
	LookupDone  int    `json:"lookupDone,omitempty"`
	LookupTotal int    `json:"lookupTotal,omitempty"`
}

// lbBackfillPhaseRead / lbBackfillPhaseLookup:进度文件里「在读 ListenBrainz 上已有的收听」「在查匹配条目」两步,跟 App 的
// ListenBrainzBackfillRunning.readPhase / lookupPhase 同步改;收听同步、从文件导入的进度文件(listenSyncProgress)用同样的值。
const (
	lbBackfillPhaseRead   = "read"
	lbBackfillPhaseLookup = "lookup"
)

var lbBackfillProgressState struct {
	mu sync.Mutex
	p  lbBackfillProgress
}

func writeLBBackfillProgress(total, done int) {
	writeLBBackfillProgressState(lbBackfillProgress{Total: total, Done: min(done, total)})
}

func writeLBBackfillReadProgress(total, done, read int) {
	writeLBBackfillProgressState(lbBackfillProgress{Total: total, Done: min(done, total), Phase: lbBackfillPhaseRead, Read: read})
}

func writeLBBackfillLookupProgress(total, done, lookupDone, lookupTotal int) {
	writeLBBackfillProgressState(lbBackfillProgress{Total: total, Done: min(done, total), Phase: lbBackfillPhaseLookup,
		LookupDone: lookupDone, LookupTotal: lookupTotal})
}

func writeLBBackfillProgressState(p lbBackfillProgress) {
	lbBackfillProgressState.mu.Lock()
	defer lbBackfillProgressState.mu.Unlock()
	lbBackfillProgressState.p = p
	if lbBackfillProgressPath == "" {
		return
	}
	b, err := json.Marshal(lbBackfillProgressState.p)
	if err != nil {
		return
	}
	_ = writeFileAtomic(lbBackfillProgressPath, b)
}

func clearLBBackfillProgress() {
	if lbBackfillProgressPath == "" {
		return
	}
	if err := os.Remove(lbBackfillProgressPath); err != nil && !errors.Is(err, os.ErrNotExist) {
		noteFileErr("remove", lbBackfillProgressPath, err)
	}
}

// lbBackfillWanted:这一行收听要不要补交到 ListenBrainz(不看待重发队列和留档,那两样由调用方查)。
func lbBackfillWanted(f listenLogFold, l listenLogLine) bool {
	// 系统时钟没对准时记下的(1970、2001 年):ListenBrainz 不收,交了整批被拒、对半拆开重交。
	if l.UTS < lbMinListenedAt {
		return false
	}
	if f.lbDone[l.UTS] || f.lbRejected[l.UTS] || f.lbNotDue[l.UTS] || f.lbDismissed[l.UTS] {
		return false
	}
	if isTestTrack(l.AR, l.TI) {
		return false
	}
	// 短于 30 秒的曲目按 ListenBrainz 页「提交短于 30 秒的曲目」**当前**的开关判,跟实时提交同一道闸。
	if tooShortForLB(l.DUR) {
		return false
	}
	if strings.TrimSpace(l.AR) == "" {
		return false
	}
	return !lbExcluded(l.P)
}

// pendingLBBackfillListens:收听日志里 ListenBrainz 还没有、该补交的收听,按 uts 升序。
func pendingLBBackfillListens() []listenLogLine {
	f := foldListenLog(readListenLog())
	waiting := lbRetryOrUnsentTimestamps()
	var out []listenLogLine
	for uts, l := range f.listens {
		if waiting[uts] {
			continue
		}
		if lbBackfillWanted(f, l) {
			out = append(out, l)
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].UTS < out[j].UTS })
	return out
}

// lbRetryOrUnsentTimestamps:常驻进程待重发队列和留档里的收听时刻。前者那边会交,后者是拒收过或等着挪回队列的,补交都不碰。
func lbRetryOrUnsentTimestamps() map[int64]bool {
	out := map[int64]bool{}
	lbRetryMu.Lock()
	for _, it := range loadLBRetryLocked() {
		out[it.ListenedAt] = true
	}
	lbRetryMu.Unlock()
	if lbUnsentPath == "" {
		return out
	}
	lbUnsentMu.Lock()
	data, err := os.ReadFile(lbUnsentPath)
	lbUnsentMu.Unlock()
	if err != nil {
		if !errors.Is(err, os.ErrNotExist) {
			noteFileErr("read", lbUnsentPath, err)
		}
		return out
	}
	for _, line := range bytes.Split(data, []byte("\n")) {
		var l lbUnsentListen
		if json.Unmarshal(line, &l) == nil && l.ListenedAt > 0 {
			out[l.ListenedAt] = true
		}
	}
	return out
}

// lbBackfillTarget:补交发往哪里。root 是 api_root,user 用来比对已有收听(为空就不比对)。
type lbBackfillTarget struct {
	root  string
	token string
	user  string
	hc    *http.Client
}

// errLBBackfillStop:停手、留到下次补交的那类失败(限速、连不上、令牌被拒、回执写不进)。
type errLBBackfillStop struct{ reason string }

func (e *errLBBackfillStop) Error() string { return e.reason }

// runLBBackfill 跑一次补交。dryRun 只数、不发请求不写盘。
func runLBBackfill(ctx context.Context, t lbBackfillTarget, dryRun bool) lbBackfillOutcome {
	pending := pendingLBBackfillListens()
	out := lbBackfillOutcome{Eligible: len(pending), Remaining: len(pending)}
	if len(pending) > 0 {
		out.Oldest, out.Newest = pending[0].UTS, pending[len(pending)-1].UTS
	}
	if dryRun || len(pending) == 0 {
		return out
	}
	if t.token == "" {
		out.AbortedReason = "listenbrainz not connected"
		return out
	}
	// 不看「提交收听到 ListenBrainz」(lbSubmitPaused):补交是用户点的一次性动作,关着时照样交,同 Last.fm 回填
	// (backfillcli.go)。那个开关只挡实时提交、待重发和 playing_now;这里自己发 import,不经 lbClient。见 12 章决策 158
	writeLBBackfillProgress(len(pending), 0)
	defer clearLBBackfillProgress()
	done := 0
	for start := 0; start < len(pending); start += lbImportMaxListens {
		batch := pending[start:min(start+lbImportMaxListens, len(pending))]
		if err := ctx.Err(); err != nil {
			out.AbortedReason = "cancelled"
			break
		}
		base, total := done, len(pending)
		r, err := t.backfillBatch(ctx, batch, lbBatchProgress{
			read:    func(n int) { writeLBBackfillReadProgress(total, base, n) },
			lookup:  func(settled, n, of int) { writeLBBackfillLookupProgress(total, base+settled, n, of) },
			settled: func(r lbBatchResult) { writeLBBackfillProgress(total, base+r.settled()) },
		})
		out.Accepted += r.accepted
		out.AlreadyThere += r.already
		out.Rejected += r.rejected
		done += r.settled()
		out.Remaining = len(pending) - done
		writeLBBackfillProgress(len(pending), done)
		if err != nil {
			out.AbortedReason = err.Error()
			break
		}
	}
	log.Printf("lb backfill: eligible=%d accepted=%d already_there=%d rejected=%d remaining=%d",
		out.Eligible, out.Accepted, out.AlreadyThere, out.Rejected, out.Remaining)
	return out
}

type lbBatchResult struct {
	accepted, already, rejected int
}

func (r lbBatchResult) settled() int { return r.accepted + r.already + r.rejected }

// lbBatchProgress:一批里报进度的三处。read 在比对前开读和每读完一页时调(参数是这一批已读到的条数);lookup 在交之前查匹配条目时
// 开查和每查完一首调(这一批已有着落的条数、查完几首、要查几首);settled 在记下已有的、每交成或拒收一份之后调。别改回整批交完
// 才报:比对往回翻页、交前查匹配条目都要时间,界面会一直停在同一个数(见 12 章决策 172,查匹配条目见 12 章决策 173)。
type lbBatchProgress struct {
	read    func(n int)
	lookup  func(settled, n, of int)
	settled func(r lbBatchResult)
}

func (p lbBatchProgress) onRead(n int) {
	if p.read != nil {
		p.read(n)
	}
}

func (p lbBatchProgress) onLookup(settled int) func(n, of int) {
	if p.lookup == nil {
		return nil
	}
	return func(n, of int) { p.lookup(settled, n, of) }
}

func (p lbBatchProgress) onSettled(r lbBatchResult) {
	if p.settled != nil {
		p.settled(r)
	}
}

// backfillBatch 交一批(≤1000 条):先比对、记下已有的,再交剩下的。交回停手的错误时,这一批没记标记的下次再交。
func (t lbBackfillTarget) backfillBatch(ctx context.Context, batch []listenLogLine, progress lbBatchProgress) (lbBatchResult, error) {
	var r lbBatchResult
	send := batch
	if t.user != "" {
		progress.onRead(0)
		existing, err := t.existingListens(ctx, batch[0].UTS, batch[len(batch)-1].UTS, progress.onRead)
		if err != nil {
			// 比对不成不挡补交:本机这一条以前交过的话载荷相同、msid 相同,服务端只存一条;别的客户端交过的那一份它不认,会多一条。
			infoFailf("lb backfill: cannot compare with existing listens, submitting anyway: %v", err)
		}
		send = send[:0:0]
		var there []listenLogLine
		for _, l := range batch {
			if lbListenAlreadyThere(existing, l) {
				there = append(there, l)
			} else {
				send = append(send, l)
			}
		}
		if len(there) > 0 {
			if err := markLBBackfilled(there, "b"); err != nil {
				return r, &errLBBackfillStop{"cannot record receipts: " + err.Error()}
			}
			r.already = len(there)
		}
		progress.onSettled(r)
	}
	if len(send) > 0 {
		metas := make([]lbTrackMeta, 0, len(send))
		for _, l := range send {
			metas = append(metas, lbImportMeta(l))
		}
		prefetchLBLookups(ctx, t.hc, t.root, t.token, metas, progress.onLookup(r.settled()))
		progress.onSettled(r)
	}
	err := t.submitSplitting(ctx, send, &r, progress)
	return r, err
}

// submitSplitting 交 items;整批 400 / 413 时对半拆开各交一次,拆到单条还拒收就记 "bx"。
func (t lbBackfillTarget) submitSplitting(ctx context.Context, items []listenLogLine, r *lbBatchResult, progress lbBatchProgress) error {
	if len(items) == 0 {
		return nil
	}
	status, err := t.importListens(ctx, items)
	switch {
	case err == nil:
		if err := markLBBackfilled(items, "b"); err != nil {
			return &errLBBackfillStop{"cannot record receipts: " + err.Error()}
		}
		r.accepted += len(items)
		progress.onSettled(*r)
		return nil
	case lbContentRejected(status):
		if len(items) == 1 {
			slog.Warn("lb backfill: listen rejected", "artist", items[0].AR, "title", items[0].TI, "uts", items[0].UTS, "err", err)
			if err := markLBBackfilled(items, "bx"); err != nil {
				return &errLBBackfillStop{"cannot record receipts: " + err.Error()}
			}
			r.rejected++
			progress.onSettled(*r)
			return nil
		}
		half := len(items) / 2
		if err := t.submitSplitting(ctx, items[:half], r, progress); err != nil {
			return err
		}
		return t.submitSplitting(ctx, items[half:], r, progress)
	case status == http.StatusUnauthorized || status == http.StatusForbidden:
		return &errLBBackfillStop{"token rejected"}
	case status == http.StatusTooManyRequests:
		return &errLBBackfillStop{"rate limited"}
	default:
		return &errLBBackfillStop{"service unavailable: " + err.Error()}
	}
}

// markLBBackfilled 给这几条记 "b"(ListenBrainz 已有)、"bx"(拒收)或 "bn"(没到提交时点)。先写盘再算数,写不进就停手。
func markLBBackfilled(items []listenLogLine, kind string) error {
	now := time.Now().Unix()
	lines := make([]listenLogLine, 0, len(items))
	for _, l := range items {
		lines = append(lines, listenLogLine{T: kind, V: listenLogSchemaVersion, UTS: l.UTS, AT: now})
	}
	_, err := appendListenLogLines(lines, nil)
	return err
}

// lbImportItem 是 import 载荷里的一条,按当前写法改写(applyLBWriteMode,只读缓存;backfillBatch 先按批查好)。
func lbImportItem(l listenLogLine) map[string]any {
	return map[string]any{"listened_at": l.UTS, "track_metadata": applyLBWriteMode(lbImportMeta(l))}
}

// lbImportMeta 是收听日志一行原样的载荷。
func lbImportMeta(l listenLogLine) lbTrackMeta {
	info := map[string]any{
		"source":                    "mac",
		"submission_client":         clientName,
		"submission_client_version": clientVersion,
	}
	if l.P != "" {
		info["media_player"] = mediaPlayerLabel(l.P)
	}
	if l.DUR > 0 {
		// 跟实时提交的 lbMeta 同一个算法(截断,不四舍五入):时长进 msid,差 1 毫秒就是另一条,服务端去重认不出来。
		info["duration_ms"] = int64(l.DUR * 1000)
	}
	return lbTrackMeta{ArtistName: l.AR, TrackName: l.TI, ReleaseName: l.AL, AdditionalInfo: info}
}

// lbImportBody 拼一次 import 请求的正文。
func lbImportBody(items []listenLogLine) ([]byte, error) {
	payload := make([]any, 0, len(items))
	for _, l := range items {
		payload = append(payload, lbImportItem(l))
	}
	return json.Marshal(map[string]any{"listen_type": "import", "payload": payload})
}

// importListens 发一次 import。交回 HTTP 状态码(没拿到响应时为 0)和错误(200 时为 nil)。匹配条目由 backfillBatch 先查好
// (prefetchLBLookups),这里改写载荷只读缓存。
func (t lbBackfillTarget) importListens(ctx context.Context, items []listenLogLine) (int, error) {
	body, err := lbImportBody(items)
	if err != nil {
		return 0, err
	}
	if !sleepCtx(ctx, lbBackfillPause) {
		return 0, ctx.Err()
	}
	ctx, cancel := context.WithTimeout(ctx, lbBackfillRequestTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, t.root+"/1/submit-listens", bytes.NewReader(body))
	if err != nil {
		return 0, err
	}
	req.Header.Set("Authorization", "Token "+t.token)
	req.Header.Set("Content-Type", "application/json")
	resp, err := doHTTPTracked(t.hc, req)
	if err != nil {
		return 0, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		b, _ := io.ReadAll(io.LimitReader(resp.Body, lbErrorBodyMaxBytes))
		return resp.StatusCode, fmt.Errorf("status %d: %s", resp.StatusCode, httpErrorBody(resp.Header.Get("Content-Type"), b))
	}
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
	return http.StatusOK, nil
}

// lbExistingListen:ListenBrainz 上已有的一条,比对用。
type lbExistingListen struct {
	at     int64
	title  string
	artist string
}

// existingListens 拉 ListenBrainz 上 [from, to] 这段的收听(公开接口,不带令牌):从 to 往回按 max_ts 翻,每页 1000 条,
// 翻到早于 from 或翻满 lbExistingMaxPages 页为止。容差 lbExistingMatchSlack 秒,两头各放宽这么多。onPage 不为 nil 时每读完一页
// 调一次,参数是已读到的条数。
func (t lbBackfillTarget) existingListens(ctx context.Context, from, to int64, onPage func(read int)) ([]lbExistingListen, error) {
	var out []lbExistingListen
	maxTS := to + lbExistingMatchSlack + 1
	for page := 0; page < lbExistingMaxPages; page++ {
		listens, err := t.listensPage(ctx, maxTS)
		if err != nil {
			return out, err
		}
		oldest := maxTS
		for _, l := range listens {
			out = append(out, l)
			oldest = min(oldest, l.at)
		}
		if onPage != nil {
			onPage(len(out))
		}
		if len(listens) < lbImportMaxListens || oldest < from-lbExistingMatchSlack || oldest >= maxTS {
			return out, nil
		}
		maxTS = oldest
	}
	return out, nil
}

// listensPage 取 max_ts 之前(不含)最近的 1000 条。
func (t lbBackfillTarget) listensPage(ctx context.Context, maxTS int64) ([]lbExistingListen, error) {
	if !sleepCtx(ctx, lbBackfillPause) {
		return nil, ctx.Err()
	}
	ctx, cancel := context.WithTimeout(ctx, lbBackfillRequestTimeout)
	defer cancel()
	u := t.root + "/1/user/" + neturl.PathEscape(t.user) + "/listens?count=" + strconv.Itoa(lbImportMaxListens) +
		"&max_ts=" + strconv.FormatInt(maxTS, 10)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, err
	}
	resp, err := doHTTPTracked(t.hc, req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
		return nil, fmt.Errorf("listens: status %d", resp.StatusCode)
	}
	var body struct {
		Payload struct {
			Listens []struct {
				ListenedAt    int64 `json:"listened_at"`
				TrackMetadata struct {
					ArtistName string `json:"artist_name"`
					TrackName  string `json:"track_name"`
				} `json:"track_metadata"`
			} `json:"listens"`
		} `json:"payload"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 32<<20)).Decode(&body); err != nil {
		return nil, fmt.Errorf("listens: decode: %w", err)
	}
	out := make([]lbExistingListen, 0, len(body.Payload.Listens))
	for _, l := range body.Payload.Listens {
		out = append(out, lbExistingListen{at: l.ListenedAt, title: l.TrackMetadata.TrackName, artist: l.TrackMetadata.ArtistName})
	}
	return out, nil
}

// lbListenAlreadyThere:ListenBrainz 上已经有这次收听。同一秒的一律算(一个人同一秒开始不了两首歌);差 lbExistingMatchSlack
// 秒以内的,曲名或歌手按不分大小写、去首尾空白相同才算。
func lbListenAlreadyThere(existing []lbExistingListen, l listenLogLine) bool {
	title, artist := lbFoldName(l.TI), lbFoldName(l.AR)
	for _, e := range existing {
		d := e.at - l.UTS
		if d == 0 {
			return true
		}
		if d < -lbExistingMatchSlack || d > lbExistingMatchSlack {
			continue
		}
		if lbFoldName(e.title) == title || lbFoldName(e.artist) == artist {
			return true
		}
	}
	return false
}

func lbFoldName(s string) string { return strings.ToLower(strings.TrimSpace(s)) }
