package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"math"
	"net/http"
	neturl "net/url"
	"strconv"
	"strings"
	"time"
)

// listenSyncTarget:两边各发往哪里、以谁的身份。lfm 为 nil 时不往 Last.fm 写(空跑、或没连账号)。
type listenSyncTarget struct {
	lbRoot, lbToken, lbUser string
	lbHC                    *http.Client
	lfmUser                 string
	// lfmReadPrimary:读 Last.fm 先用的那把 key,每次请求再经 lastfmReadKey 挑;lfmFixedKey 时只用它(对着假服务器)。
	lfmReadPrimary string
	lfmFixedKey    bool
	lfmHC          *http.Client
	lfm            *lastfmScrobbler
	// rawNames:往 ListenBrainz 交时歌手、曲名、专辑照原样,不按「匹配模式」改写、不查 MusicBrainz(从文件导入,见 listenimportfile.go)。
	rawNames bool
}

// listenSyncOptions:一次同步的参数。Sources 只在 lb2lfm 按来源分组时用(勾选了的组键);Since 为 0 时看最近 listenSyncLookback。
type listenSyncOptions struct {
	Dir     string
	DryRun  bool
	List    bool
	Sources map[string]bool
	Since   int64
	Now     time.Time
	// Auto:自动同步的一轮(listensyncauto.go),不跟 DryRun 一起用。EnabledAt 是打开的那一刻,Interval 是两轮的间隔;Since 由
	// listenSyncAutoWindow 算,给了也不看。
	Auto      bool
	EnabledAt int64
	Interval  time.Duration
	// File:从这份 Last.fm 导出文件导入(只配 lfm2lb,不读 Last.fm 账号),见 runListenImportFile。
	File string
}

// 停手 / 不能跑的原因,App 按它挑文案(ListenSyncService.Outcome.blocked)。
const (
	listenSyncBlockedNotConnected  = "not_connected"
	listenSyncBlockedLBImport      = "lb_lastfm_import"
	listenSyncBlockedLastfmReadPro = "lastfm_read_rejected"
)

// listenSyncOutcome 是一次同步(或空跑)的结果,一行 JSON 交给 App(ListenSyncService.Outcome,字段两边一致)。
type listenSyncOutcome struct {
	Dir string `json:"dir"`
	// Blocked:这个方向此刻不能跑的原因(见上面几个常量),空 = 能跑。
	Blocked string `json:"blocked,omitempty"`
	// LastfmReadable:Last.fm 的读接口能用(没被要求 Pro)。lb2lfm 读不了时按来源分组。
	LastfmReadable bool `json:"lastfmReadable"`
	// ServicesUnknown:没能确认 ListenBrainz 网站有没有开着 Last.fm 导入(令牌被拒、连不上)。
	ServicesUnknown bool `json:"servicesUnknown,omitempty"`
	// From / To:看的是哪段(unix 秒)。
	From int64 `json:"from,omitempty"`
	To   int64 `json:"to,omitempty"`
	// Eligible:只在对面的条数(按来源分组时是全部候选,不看勾选)。
	Eligible int   `json:"eligible"`
	Oldest   int64 `json:"oldest,omitempty"`
	Newest   int64 `json:"newest,omitempty"`
	// Selected:按来源分组时勾选了的那几组的条数(真跑交的就是它);不分组时等于 Eligible。
	Selected int `json:"selected"`
	Matched  int `json:"matched"`
	Excluded int `json:"excluded"`
	InFlight int `json:"inFlight"`
	// TooOld:超过 13 天、Last.fm 不再接受的(lb2lfm)。
	TooOld        int                `json:"tooOld"`
	SourceGrouped bool               `json:"sourceGrouped,omitempty"`
	Sources       []listenSyncSource `json:"sources,omitempty"`
	Accepted      int                `json:"accepted"`
	Rejected      int                `json:"rejected"`
	// Unknown:发出去没拿到回执的(Last.fm 那边可能已收下,记进台账不再发)。
	Unknown       int          `json:"unknown"`
	Remaining     int          `json:"remaining"`
	AbortedReason string       `json:"abortedReason,omitempty"`
	Items         []syncListen `json:"items,omitempty"`
	// Skipped:自动同步还没到下一轮,什么都没做、没记台账。
	Skipped bool `json:"skipped,omitempty"`
	// File / FileError:从文件导入时文件里有什么、读不成的原因(listenImportErr* 常量)。
	File      *listenImportFileStats `json:"file,omitempty"`
	FileError string                 `json:"fileError,omitempty"`
}

// errListenSyncLastfmRejected:Last.fm 的读接口被拒(要 Pro、key 失效)。
var errListenSyncLastfmRejected = errors.New("last.fm read requests rejected")

// listenSyncMaxPages:读一边时最多翻几页。ListenBrainz 一页 1000 条,Last.fm 一页 200 条。
var (
	listenSyncLBMaxPages  = 20
	listenSyncLFMMaxPages = 50
)

// runListenSync 跑一次同步(DryRun 只数、不写)。lfm2lb 读不了 Last.fm 时 Blocked;ListenBrainz 网站开着 Last.fm 导入时两个方向都 Blocked。
// Auto 时先判节流,没到下一轮就 Skipped;跑了的(含停手)结果记进台账 auto[dir]。
func runListenSync(ctx context.Context, t listenSyncTarget, o listenSyncOptions) listenSyncOutcome {
	now := o.Now
	if now.IsZero() {
		now = time.Now()
	}
	if o.Auto {
		o.DryRun = false
	}
	if !o.DryRun && listenSyncLedgerPath != "" {
		// 真跑一次只跑一个(手动、自动、两个方向都算):后一个拿到锁时读到的台账已经有前一个交过的,不会重复交。
		unlock := exclusiveFileLock(listenSyncLedgerPath + ".run")
		defer unlock()
	}
	if o.File != "" {
		return runListenImportFile(ctx, t, o, now)
	}
	if !o.Auto {
		return runListenSyncOnce(ctx, t, o, now)
	}
	lastAuto, lastCovered, lastManual := listenSyncLastRunsCovered(o.Dir)
	since, due := listenSyncAutoWindow(o.EnabledAt, lastAuto, lastCovered, lastManual, now, o.Interval)
	if !due {
		return listenSyncOutcome{Dir: o.Dir, Skipped: true}
	}
	o.Since = since
	out := runListenSyncOnce(ctx, t, o, now)
	// 停手、中断的这一轮没看完窗口,下一轮还从上一次看完的那一轮往前看(listenSyncAutoWindow);一组来源都没勾是用户的选择,
	// 窗口照样算看过。
	covered := lastCovered
	if (out.Blocked == "" || out.Blocked == listenSyncBlockedNoSources) && out.AbortedReason == "" {
		covered = now.Unix()
	}
	noteListenSyncAutoRun(o.Dir, listenSyncAutoRun{At: now.Unix(), Sent: out.Accepted + out.Rejected + out.Unknown,
		Accepted: out.Accepted, Rejected: out.Rejected, Unknown: out.Unknown, Blocked: out.Blocked, Error: out.AbortedReason,
		Covered: covered})
	log.Printf("listen sync auto: dir=%s since=%d blocked=%q eligible=%d accepted=%d error=%q",
		o.Dir, since, out.Blocked, out.Eligible, out.Accepted, out.AbortedReason)
	return out
}

func runListenSyncOnce(ctx context.Context, t listenSyncTarget, o listenSyncOptions, now time.Time) listenSyncOutcome {
	out := listenSyncOutcome{Dir: o.Dir}
	if t.lbUser == "" || t.lfmUser == "" {
		out.Blocked = listenSyncBlockedNotConnected
		return out
	}
	if t.lbToken != "" {
		linked, err := t.lbServicesHasLastfm(ctx)
		switch {
		case err != nil:
			out.ServicesUnknown = true
			infoFailf("listen sync: cannot check listenbrainz services: %v", err)
		case linked:
			out.Blocked = listenSyncBlockedLBImport
			return out
		}
	} else {
		out.ServicesUnknown = true
	}
	if o.Auto && out.ServicesUnknown {
		out.Blocked = listenSyncBlockedServicesUnknown
		return out
	}
	since := o.Since
	if since <= 0 {
		since = now.Add(-listenSyncLookback).Unix()
	}
	out.From, out.To = since, now.Unix()

	// Last.fm 那边往前多读一首歌的长度:ListenBrainz 上按播完时刻记的,在 Last.fm 上是开始时刻,早一首歌。
	// 候选按 Since 过滤,多读的只拿来认领,不会多交。
	lfm, lfmErr := t.lastfmListens(ctx, since-listenSyncEndShiftLookback, now.Unix())
	out.LastfmReadable = lfmErr == nil
	if lfmErr != nil && !errors.Is(lfmErr, errListenSyncLastfmRejected) {
		warnf("listen sync: cannot read last.fm: %v", lfmErr)
		out.AbortedReason = "last.fm unavailable"
		return out
	}
	if o.Dir == listenSyncLFMToLB && !out.LastfmReadable {
		out.Blocked = listenSyncBlockedLastfmReadPro
		return out
	}
	// ListenBrainz 上按播完时刻记的比 Last.fm 的开始时刻晚,对面要找的都在 since 之后,只留近邻的容差。
	lb, err := t.lbListens(ctx, since-listenSyncSlack, now.Unix())
	if err != nil {
		warnf("listen sync: cannot read listenbrainz: %v", err)
		out.AbortedReason = "listenbrainz unavailable"
		return out
	}
	// 窗口起点之后播完的长曲目(或中途暂停过的),在 Last.fm 上的开始时刻比上面多读的那 15 分钟还早:补读那一截,
	// 不然曲长偏移配不上、当成只在 ListenBrainz 上的交到 Last.fm。只拿来认领,候选照旧按 Since 过滤。
	if o.Dir == listenSyncLBToLFM && out.LastfmReadable {
		if reach := listenSyncEndShiftReach(lb, since); reach > listenSyncEndShiftLookback {
			edge := since - listenSyncEndShiftLookback
			more, err := t.lastfmListens(ctx, since-reach, edge)
			if err != nil {
				warnf("listen sync: cannot read earlier last.fm listens: %v", err)
				out.AbortedReason = "last.fm unavailable"
				return out
			}
			for _, l := range more {
				if l.UTS < edge { // 交界那一秒上面那次已经读过
					lfm = append(lfm, l)
				}
			}
		}
	}

	in := listenSyncPlanInput{Dir: o.Dir, Excl: listenSyncExclusionsFor(o.Dir, now), Now: now, Since: since}
	if o.Dir == listenSyncLFMToLB {
		in.From, in.To, in.ToReadable = lfm, lb, true
	} else {
		in.From, in.To, in.ToReadable, in.MaxAge = lb, lfm, out.LastfmReadable, backfillMaxAge
	}
	plan := planListenSync(in)
	send := plan.Send
	out.Eligible, out.Matched, out.Excluded, out.InFlight, out.TooOld = len(plan.Send), plan.Matched, plan.Excluded, plan.InFlight, plan.TooOld
	out.SourceGrouped = plan.SourceGrouped
	if plan.SourceGrouped {
		send, out.Sources = listenSyncSelectSources(plan.Send, plan.Sources, o.Sources)
		if o.Auto && len(o.Sources) == 0 && len(plan.Send) > 0 {
			out.Blocked = listenSyncBlockedNoSources
			return out
		}
	}
	out.Selected = len(send)
	out.Remaining = len(send)
	if len(plan.Send) > 0 {
		out.Oldest, out.Newest = plan.Send[0].UTS, plan.Send[len(plan.Send)-1].UTS
	}
	slogListenSyncPlan(o.Dir, plan)
	if o.DryRun {
		if o.List {
			out.Items = plan.Send
		}
		return out
	}
	if len(send) == 0 {
		return out
	}
	writeListenSyncProgress(o.Dir, len(send), 0)
	defer clearListenSyncProgress()
	var runErr error
	if o.Dir == listenSyncLFMToLB {
		runErr = t.submitToLB(ctx, send, &out, now)
	} else {
		runErr = t.submitToLastfm(ctx, send, &out, now)
	}
	if runErr != nil {
		out.AbortedReason = runErr.Error()
	}
	noteListenSyncRun(o.Dir, listenSyncRun{At: now.Unix(), Sent: len(send), Accepted: out.Accepted, Error: out.AbortedReason})
	log.Printf("listen sync: dir=%s eligible=%d selected=%d accepted=%d rejected=%d unknown=%d remaining=%d",
		o.Dir, out.Eligible, out.Selected, out.Accepted, out.Rejected, out.Unknown, out.Remaining)
	return out
}

func slogListenSyncPlan(dir string, p listenSyncPlan) {
	log.Printf("listen sync plan: dir=%s send=%d matched=%d exact=%d near=%d near_artist_only=%d end=%d excluded=%d in_flight=%d recent=%d too_old=%d undated=%d",
		dir, len(p.Send), p.Matched, p.MatchedExact, p.MatchedNear, p.MatchedNearArtistOnly, p.MatchedEnd, p.Excluded, p.InFlight, p.Recent, p.TooOld, p.Undated)
}

// listenSyncExclusionsFor 读本机记着的:Lyrimuse 自己交过两边的、还在路上的、台账里的。
func listenSyncExclusionsFor(dir string, now time.Time) listenSyncExclusions {
	ex := listenSyncExclusions{own: map[int64]bool{}, inFlight: map[int64]bool{}, ledger: listenSyncLedgerTimes(now)}
	f := foldListenLog(readListenLog())
	// 本机收听日志里的每一次都是 Lyrimuse 自己的收听:没进 Last.fm 的由 Last.fm 补交管,没进 ListenBrainz 的由 ListenBrainz 补交管。
	for uts := range f.listens {
		ex.own[uts] = true
	}
	for uts := range f.submitted {
		ex.own[uts] = true
	}
	if dir == listenSyncLFMToLB {
		for _, set := range []persistedTTLSet{{path: forwardedPath}, {path: lfmMirroredPath}} {
			m, _ := set.load()
			for uts := range m {
				ex.own[uts] = true
			}
		}
		for _, it := range loadLastfmScrobbled() {
			ex.own[it.Timestamp] = true
		}
		for uts := range lbRetryOrUnsentTimestamps() {
			ex.inFlight[uts] = true
		}
		return ex
	}
	for uts := range f.quarantined {
		ex.inFlight[uts] = true
	}
	for _, uts := range lfmRetryQueuedTimestamps() {
		ex.inFlight[uts] = true
	}
	return ex
}

// ---- 读 ListenBrainz ----

// lbServicesHasLastfm:ListenBrainz 网站上这个账号连着 Last.fm 导入(带令牌 GET /1/user/<名字>/services)。
func (t listenSyncTarget) lbServicesHasLastfm(ctx context.Context) (bool, error) {
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	u := t.lbRoot + "/1/user/" + neturl.PathEscape(t.lbUser) + "/services"
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return false, err
	}
	req.Header.Set("Authorization", "Token "+t.lbToken)
	resp, err := doHTTPTracked(t.lbHC, req)
	if err != nil {
		return false, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
		return false, fmt.Errorf("services: status %d", resp.StatusCode)
	}
	var body struct {
		Services []string `json:"services"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&body); err != nil {
		return false, fmt.Errorf("services: decode: %w", err)
	}
	for _, s := range body.Services {
		if strings.EqualFold(strings.TrimSpace(s), "lastfm") {
			return true, nil
		}
	}
	return false, nil
}

// lbListens 取 ListenBrainz 上 [from, to] 这段的收听:从 to 往回按 max_ts 翻,每页 1000 条,最多 listenSyncLBMaxPages 页。
func (t listenSyncTarget) lbListens(ctx context.Context, from, to int64) ([]syncListen, error) {
	out, _, err := t.lbListensPaged(ctx, from, to, listenSyncLBMaxPages, nil)
	return out, err
}

// lbListensPaged 同 lbListens,最多翻 maxPages 页;complete = 读到了 from(没被页数截断)。onPage 每读完一页报一次累计条数。
func (t listenSyncTarget) lbListensPaged(ctx context.Context, from, to int64, maxPages int, onPage func(read int)) ([]syncListen, bool, error) {
	var out []syncListen
	maxTS := to + 1
	for page := 0; page < maxPages; page++ {
		if !sleepCtx(ctx, lbBackfillPause) {
			return nil, false, ctx.Err()
		}
		rows, err := t.lbListensPage(ctx, maxTS)
		if err != nil {
			return nil, false, err
		}
		oldest := maxTS
		for _, l := range rows {
			if l.UTS >= from {
				out = append(out, l)
			}
			oldest = min(oldest, l.UTS)
		}
		if onPage != nil {
			onPage(len(out))
		}
		if len(rows) < lbImportMaxListens || oldest < from || oldest >= maxTS {
			return out, true, nil
		}
		maxTS = oldest
	}
	return out, false, nil
}

func (t listenSyncTarget) lbListensPage(ctx context.Context, maxTS int64) ([]syncListen, error) {
	ctx, cancel := context.WithTimeout(ctx, lbBackfillRequestTimeout)
	defer cancel()
	u := t.lbRoot + "/1/user/" + neturl.PathEscape(t.lbUser) + "/listens?count=" + strconv.Itoa(lbImportMaxListens) +
		"&max_ts=" + strconv.FormatInt(maxTS, 10)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, err
	}
	resp, err := doHTTPTracked(t.lbHC, req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
		return nil, fmt.Errorf("listens: status %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 32<<20))
	if err != nil {
		return nil, err
	}
	return parseLBSyncListens(body)
}

// parseLBSyncListens 解 listens 回包,带上 additional_info 里判来源要用的几项。
func parseLBSyncListens(body []byte) ([]syncListen, error) {
	var resp struct {
		Payload struct {
			Listens []struct {
				ListenedAt    int64 `json:"listened_at"`
				TrackMetadata struct {
					ArtistName     string         `json:"artist_name"`
					TrackName      string         `json:"track_name"`
					ReleaseName    string         `json:"release_name"`
					AdditionalInfo map[string]any `json:"additional_info"`
				} `json:"track_metadata"`
			} `json:"listens"`
		} `json:"payload"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, fmt.Errorf("listens: decode: %w", err)
	}
	out := make([]syncListen, 0, len(resp.Payload.Listens))
	for _, l := range resp.Payload.Listens {
		md := l.TrackMetadata
		info := md.AdditionalInfo
		s := syncListen{UTS: l.ListenedAt, Artist: md.ArtistName, Title: md.TrackName, Album: md.ReleaseName,
			Client: lbInfoString(info, "submission_client"), Source: lbInfoString(info, "source"),
			SyncedFrom: lbInfoString(info, "lyrimuse_sync_from")}
		s.Service = lbInfoString(info, "music_service")
		if s.Service == "" {
			s.Service = lbInfoString(info, "music_service_name")
		}
		if ms := lbInfoNumber(info, "duration_ms"); ms > 0 {
			s.DurationMs = int64(ms)
		} else if sec := lbInfoNumber(info, "duration"); sec > 0 {
			s.DurationMs = int64(sec * 1000)
		}
		out = append(out, s)
	}
	return out, nil
}

func lbInfoString(info map[string]any, key string) string {
	if v, ok := info[key].(string); ok {
		return strings.TrimSpace(v)
	}
	return ""
}

func lbInfoNumber(info map[string]any, key string) float64 {
	switch v := info[key].(type) {
	case float64:
		return v
	case string:
		f, _ := strconv.ParseFloat(strings.TrimSpace(v), 64)
		return f
	}
	return 0
}

// ---- 读 Last.fm ----

// lastfmAPIRoot:Last.fm 接口地址。sync-listens 带 -lastfm-root 时换成本机假服务器(只在本机验证时用)。
var lastfmAPIRoot = lastfmAPIBase

// lastfmListens 取 Last.fm 上 [from, to] 这段的完成收听(user.getRecentTracks,每页 200 条,最多 listenSyncLFMMaxPages 页)。
// 读接口被拒(要 Pro、key 失效)时回 errListenSyncLastfmRejected:先用的那把被拒、还有内置的可换时换一把再试一次。
func (t listenSyncTarget) lastfmListens(ctx context.Context, from, to int64) ([]syncListen, error) {
	var lastErr error
	tried := map[string]bool{}
	for attempt := 0; attempt < 2; attempt++ {
		key := t.lfmReadPrimary
		if !t.lfmFixedKey {
			key = lastfmReadKey(t.lfmReadPrimary)
		}
		if key == "" || tried[key] {
			break
		}
		tried[key] = true
		out, err := t.lastfmListensWithKey(ctx, key, from, to)
		if !errors.Is(err, errListenSyncLastfmRejected) {
			return out, err
		}
		lastErr = err
	}
	if lastErr == nil {
		lastErr = errListenSyncLastfmRejected
	}
	return nil, lastErr
}

func (t listenSyncTarget) lastfmListensWithKey(ctx context.Context, key string, from, to int64) ([]syncListen, error) {
	if err := lastfmReadsPausedError("user.getrecenttracks", key); err != nil {
		return nil, fmt.Errorf("%w: %v", errListenSyncLastfmRejected, err)
	}
	var out []syncListen
	for page := 1; page <= listenSyncLFMMaxPages; page++ {
		p, err := t.lastfmRecentWindowPage(ctx, key, from, to, page)
		if err != nil {
			return nil, err
		}
		for _, tr := range p.Done {
			if tr.UTS >= from && tr.UTS <= to {
				out = append(out, syncListen{UTS: tr.UTS, Artist: tr.Artist, Title: tr.Title, Album: tr.Album})
			}
		}
		if len(p.Done) == 0 || page >= p.TotalPages {
			break
		}
		if !sleepCtx(ctx, lbBackfillPause) {
			return nil, ctx.Err()
		}
	}
	return out, nil
}

func (t listenSyncTarget) lastfmRecentWindowPage(ctx context.Context, key string, from, to int64, page int) (lastfmRecentPage, error) {
	q := neturl.Values{}
	q.Set("method", "user.getrecenttracks")
	q.Set("user", t.lfmUser)
	q.Set("api_key", key)
	q.Set("format", "json")
	q.Set("limit", "200")
	q.Set("from", strconv.FormatInt(from, 10))
	q.Set("to", strconv.FormatInt(to, 10))
	q.Set("page", strconv.Itoa(page))
	ctx, cancel := context.WithTimeout(ctx, backfillRequestTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, lastfmAPIRoot+"?"+q.Encode(), nil)
	if err != nil {
		return lastfmRecentPage{}, err
	}
	req.Header.Set("User-Agent", clientName)
	resp, err := doHTTPTracked(t.lfmHC, req)
	if err != nil {
		return lastfmRecentPage{}, err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
	if err != nil {
		return lastfmRecentPage{}, err
	}
	p, err := parseLastfmRecent(body)
	var apiErr *lastfmAPIError
	if !errors.As(err, &apiErr) && resp.StatusCode != http.StatusOK {
		statusErr := lastfmResponseError("user.getrecenttracks", resp.StatusCode, 0, "", resp.Header.Get("Content-Type"), body)
		if !errors.As(statusErr, &apiErr) {
			return lastfmRecentPage{}, statusErr
		}
	}
	if apiErr != nil {
		apiErr.Status = resp.StatusCode
		noteLastfmKeyRejected(key, apiErr)
		if classifyLastfmError(apiErr.Status, apiErr.Code, apiErr.Message) == lastfmErrKeyRejected {
			return lastfmRecentPage{}, fmt.Errorf("%w: %v", errListenSyncLastfmRejected, apiErr)
		}
		return lastfmRecentPage{}, apiErr
	}
	if err != nil {
		return lastfmRecentPage{}, err
	}
	noteLastfmReadOK(key)
	return p, nil
}

// ---- 写 ListenBrainz(lfm2lb)----

// listenSyncLBMeta 是从 Last.fm 搬过去的一条:additional_info 带 lyrimuse_sync_from,反方向据此认出它、不搬回去。
func listenSyncLBMeta(l syncListen) lbTrackMeta {
	info := map[string]any{
		"submission_client":         clientName,
		"submission_client_version": clientVersion,
		"lyrimuse_sync_from":        "lastfm",
	}
	if l.DurationMs > 0 {
		info["duration_ms"] = l.DurationMs
	}
	// 键名同 ListenBrainz 自己的 Last.fm 导入器。
	for k, v := range map[string]string{"lastfm_track_mbid": l.TrackMBID, "lastfm_artist_mbid": l.ArtistMBID, "lastfm_release_mbid": l.ReleaseMBID} {
		if v != "" {
			info[k] = v
		}
	}
	return lbTrackMeta{ArtistName: l.Artist, TrackName: l.Title, ReleaseName: l.Album, AdditionalInfo: info}
}

// submitToLB 按 import 交,每批 ≤ lbImportMaxListens 条;整批 400 / 413 对半拆开,拆到单条还拒收的记成拒收。原样再交同一份载荷时
// ListenBrainz 算出同一个 msid、按 (listened_at, msid) 只存一条,所以超时、断网停手后下次照交;交成功的记进台账。
func (t listenSyncTarget) submitToLB(ctx context.Context, items []syncListen, out *listenSyncOutcome, now time.Time) error {
	if t.lbToken == "" {
		return errors.New("listenbrainz not connected")
	}
	total := len(items)
	settled := func() { writeListenSyncProgress(listenSyncLFMToLB, total, out.Accepted+out.Rejected) }
	for start := 0; start < len(items); start += lbImportMaxListens {
		if err := ctx.Err(); err != nil {
			return errors.New("cancelled")
		}
		batch := items[start:min(start+lbImportMaxListens, len(items))]
		if !t.rawNames {
			metas := make([]lbTrackMeta, 0, len(batch))
			for _, l := range batch {
				metas = append(metas, listenSyncLBMeta(l))
			}
			base := out.Accepted + out.Rejected
			prefetchLBLookups(ctx, t.lbHC, t.lbRoot, t.lbToken, metas, func(n, of int) {
				writeListenSyncLookupProgress(listenSyncLFMToLB, total, base, n, of)
			})
			settled()
		}
		err := t.submitToLBSplitting(ctx, batch, out, now, settled)
		out.Remaining = len(items) - (out.Accepted + out.Rejected)
		settled()
		if err != nil {
			return err
		}
	}
	return nil
}

// submitToLBSplitting 交 items;每交成或拒收一份(含对半拆开的每一半)调一次 settled,不等整批交完(见 12 章决策 173)。
func (t listenSyncTarget) submitToLBSplitting(ctx context.Context, items []syncListen, out *listenSyncOutcome, now time.Time, settled func()) error {
	if len(items) == 0 {
		return nil
	}
	status, err := t.importSynced(ctx, items)
	switch {
	case err == nil:
		if err := recordListenSync(now, listenSyncLedgerEntries(listenSyncLFMToLB, items, "", now)); err != nil {
			return errors.New("cannot record sync ledger: " + err.Error())
		}
		out.Accepted += len(items)
		settled()
		return nil
	case lbContentRejected(status):
		if len(items) == 1 {
			if err := recordListenSync(now, listenSyncLedgerEntries(listenSyncLFMToLB, items, "rejected", now)); err != nil {
				return errors.New("cannot record sync ledger: " + err.Error())
			}
			out.Rejected++
			settled()
			return nil
		}
		half := len(items) / 2
		if err := t.submitToLBSplitting(ctx, items[:half], out, now, settled); err != nil {
			return err
		}
		return t.submitToLBSplitting(ctx, items[half:], out, now, settled)
	case status == http.StatusUnauthorized || status == http.StatusForbidden:
		return errors.New("token rejected")
	case status == http.StatusTooManyRequests:
		return errors.New("rate limited")
	default:
		warnf("listen sync: listenbrainz import failed: %v", err)
		return errors.New("listenbrainz unavailable")
	}
}

// importSynced 发一次 import。交回 HTTP 状态码(没拿到响应时为 0)和错误(200 时为 nil)。写法按 ListenBrainz「匹配模式」改写,同补交;
// 匹配条目由 submitToLB 先按批查好,这里只读缓存。
func (t listenSyncTarget) importSynced(ctx context.Context, items []syncListen) (int, error) {
	payload := make([]any, 0, len(items))
	for _, l := range items {
		meta := listenSyncLBMeta(l)
		if !t.rawNames {
			meta = applyLBWriteMode(meta)
		}
		payload = append(payload, map[string]any{"listened_at": l.UTS, "track_metadata": meta})
	}
	body, err := json.Marshal(map[string]any{"listen_type": "import", "payload": payload})
	if err != nil {
		return 0, err
	}
	if !sleepCtx(ctx, lbBackfillPause) {
		return 0, ctx.Err()
	}
	ctx, cancel := context.WithTimeout(ctx, lbBackfillRequestTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, t.lbRoot+"/1/submit-listens", bytes.NewReader(body))
	if err != nil {
		return 0, err
	}
	req.Header.Set("Authorization", "Token "+t.lbToken)
	req.Header.Set("Content-Type", "application/json")
	resp, err := doHTTPTracked(t.lbHC, req)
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

// ---- 写 Last.fm(lb2lfm)----

// lastfmIgnoredDailyLimit:track.scrobble 回执里「超出当日上限」的忽略码。
const lastfmIgnoredDailyLimit = "5"

// submitToLastfm 按 track.scrobble 每批 ≤ backfillBatchSize 条交,批间隔 backfillBatchPause。写进 Last.fm 的删不掉,沿用补交的保守口径:
// 请求确定没发出去、或 Last.fm 明确回错(没存)时停手、不记台账,下次再交;发出去没拿到回执的整批记成 unknown 进台账、不再发;
// 回执里没出现的、被忽略的同样进台账。忽略码 5(当日上限)的不进台账、留到下次,停手。
func (t listenSyncTarget) submitToLastfm(ctx context.Context, items []syncListen, out *listenSyncOutcome, now time.Time) error {
	if t.lfm == nil {
		return errors.New("last.fm not connected")
	}
	done := 0
	for start := 0; start < len(items); start += backfillBatchSize {
		if start > 0 && !sleepCtx(ctx, backfillBatchPause) {
			return errors.New("cancelled")
		}
		if err := ctx.Err(); err != nil {
			return errors.New("cancelled")
		}
		batch := items[start:min(start+backfillBatchSize, len(items))]
		lines := make([]listenLogLine, 0, len(batch))
		for _, l := range batch {
			lines = append(lines, listenLogLine{UTS: l.UTS, AR: l.Artist, TI: l.Title, AL: l.Album, DUR: math.Round(float64(l.DurationMs) / 1000)})
		}
		tagged := 0
		res, err := t.lfm.scrobbleBatchReporting(ctx, lines, func() {
			tagged++
			writeListenSyncProgress(listenSyncLBToLFM, len(items), done+tagged)
		})
		if err != nil {
			warnf("listen sync: last.fm scrobble batch failed: %v", err)
			var apiErr *lastfmAPIError
			isAPIErr := errors.As(err, &apiErr)
			switch {
			case errors.Is(err, errScrobbleBatchNotSent) || provablyNeverSent(err):
				return errors.New("last.fm unreachable")
			case isAPIErr && !apiErr.mayHaveStored():
				return fmt.Errorf("last.fm error %d", apiErr.Code)
			}
			if rerr := recordListenSync(now, listenSyncLedgerEntries(listenSyncLBToLFM, batch, "unknown", now)); rerr != nil {
				return errors.New("cannot record sync ledger: " + rerr.Error())
			}
			out.Unknown += len(batch)
			out.Remaining = len(items) - done - len(batch)
			return errors.New("no response from last.fm")
		}
		var accepted, rejected, unknown, limited []syncListen
		for _, l := range batch {
			switch {
			case res.accepted[l.UTS]:
				accepted = append(accepted, l)
			case res.codes[l.UTS] == lastfmIgnoredDailyLimit:
				limited = append(limited, l)
			case res.ignored[l.UTS] != "":
				rejected = append(rejected, l)
			default:
				unknown = append(unknown, l)
			}
		}
		entries := listenSyncLedgerEntries(listenSyncLBToLFM, accepted, "", now)
		entries = append(entries, listenSyncLedgerEntries(listenSyncLBToLFM, rejected, "rejected", now)...)
		entries = append(entries, listenSyncLedgerEntries(listenSyncLBToLFM, unknown, "unknown", now)...)
		if err := recordListenSync(now, entries); err != nil {
			return errors.New("cannot record sync ledger: " + err.Error())
		}
		out.Accepted += len(accepted)
		out.Rejected += len(rejected)
		out.Unknown += len(unknown)
		done += len(batch) - len(limited)
		out.Remaining = len(items) - done
		writeListenSyncProgress(listenSyncLBToLFM, len(items), done)
		if len(accepted) > 0 {
			touchLastfmFeedNudgeFile()
		}
		if len(limited) > 0 {
			return errors.New("daily scrobble limit reached")
		}
	}
	return nil
}
