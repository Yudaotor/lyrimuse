package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"maps"
	"net/http"
	neturl "net/url"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode/utf8"
)

// 提交到 ListenBrainz 的写法(ListenBrainz 页「规则」段「匹配模式」,档位跟 Last.fm 同一套,12 章决策 133、165)。
//
//   - 原始:播放器报什么交什么,不联网。
//   - 智能(默认)/ 自定义:歌手、歌名、专辑的写法跟 Last.fm 共用 applyMatchRule / matchAlbumTag 和同一份 Last.fm 编目结论
//     (lbCatalog,features().ListenBrainzMatch 摊平后的三个布尔);另外按 ListenBrainz 自己的 `GET /1/metadata/lookup/`
//     查到的 MusicBrainz 录音附上 recording_mbid / release_mbid / artist_mbids。
//
// 查询只读、带令牌(这个接口不带令牌回 401),走出站限速闸(doHTTPTracked 对 GET 按主机限速);结果按写法缓存,查不到也缓存。
// 查询拖不慢提交:提交最多等 lbLookupTimeout(退出兜底按剩余时间再收窄),没等到就按原样交,查询在后台接着跑完
// (最多 lbLookupFetchTimeout)放进缓存,同一首随后的提交用得上;出错、查不到一律按原样交,真出错之后 lbLookupBackoff
// 内不再查。查到的录音跟原样的歌手和曲名都对不上的不用(lbLookupPlausible)。歌手写法 ListenBrainz 认不出时按
// MusicBrainz 的歌手别名换成署名写法再查一次(lbAliasCredit)。见 12 章决策 147。
//
// 写法只在 lbClient 发出去那一刻套(submitWithReceipt、补交 lbImportItem):挂起的、待重发队列里的、留档的都是原样载荷,
// 改了写法之后发出去的按新写法。正在播放(playing_now)同样套,先查再发。
// lbWriteLegacyMatch:listenbrainz_write_mode 的旧值(MusicBrainz 写法那一档),只在读文件时认,见 resolveLBMatch。
const lbWriteLegacyMatch = "match"

// lbAttachesMBIDs:这一档要不要查 MusicBrainz 录音、附 MBID(智能和自定义都附,原始不附)。
func lbAttachesMBIDs() bool {
	mode := features().ListenBrainzWriteMode
	return mode == lastfmMatchSmart || mode == lastfmMatchCustom
}

// lbCatalog:ListenBrainz 写法用的 Last.fm 编目匹配器(refreshLBCatalog 设);nil 时歌手、歌名一律按原样。
var lbCatalog atomic.Pointer[lastfmCatalogMatcher]

// refreshLBCatalog:连着 Last.fm 时跟它共用同一个匹配器;没连时用常驻那个(key 相同)或新建一个,登记成常驻的,
// 作废编目结论(forgetLastfmCatalogMatches)照样作用到它。
func refreshLBCatalog(cfg *config, lfm *lastfmScrobbler) {
	if lfm != nil && lfm.catalog != nil {
		lbCatalog.Store(lfm.catalog)
		return
	}
	key := ""
	if cfg != nil {
		key = cfg.lastfmReadPrimaryKey()
	}
	if cur := residentLastfmCatalog.Load(); cur != nil && cur.apiKey == key {
		lbCatalog.Store(cur)
		return
	}
	c := newLastfmCatalogMatcher(key)
	if c != nil {
		residentLastfmCatalog.Store(c)
	}
	lbCatalog.Store(c)
}

// lbCatalogPersist:ListenBrainz 判出的编目结论写不写盘。Last.fm 在用编目、作用域又跟 ListenBrainz 不同时不写:盘上每首
// 只存一条、带作用域,两边轮流重判会互相顶掉。
func lbCatalogPersist(rule lastfmMatchSettings) bool {
	f := features()
	lfm := lastfmMatchRule().scope()
	return !f.LastfmMirrorScrobble || lfm == (matchScope{}) || lfm == rule.scope()
}

// lbCatalogDuration:编目时长闸用的曲长(秒)。MV 这类不是音频的按未知,同 Last.fm 那一路的 withCatalogDurationUnknown。
func lbCatalogDuration(m lbTrackMeta) float64 {
	if m.notAudio {
		return 0
	}
	switch v := m.AdditionalInfo["duration_ms"].(type) {
	case int64:
		return float64(v) / 1000
	case int:
		return float64(v) / 1000
	case float64:
		return v / 1000
	}
	return 0
}

// prefetchLBCatalog:按 ListenBrainz 的写法判一次编目(联网、可能等到 lastfmCatalogBudget,ctx 带期限时只用剩余的三分之一),
// 结论进缓存,applyLBWriteMode 再只读缓存套用。判不成按原样交。
func prefetchLBCatalog(ctx context.Context, m lbTrackMeta) {
	if !lbAttachesMBIDs() {
		return
	}
	rule := features().ListenBrainzMatch
	c := lbCatalog.Load()
	if c == nil || rule.scope() == (matchScope{}) {
		return
	}
	if dl, ok := ctx.Deadline(); ok {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, time.Until(dl)/3)
		defer cancel()
	}
	c.resolveWith(ctx, m.ArtistName, m.TrackName, lbCatalogDuration(m), rule.scope(), lbCatalogPersist(rule))
}

// lbLookupTimeout:提交最多等一次查询多久(测试里调短)。
var lbLookupTimeout = 3 * time.Second

// lbLookupFetchTimeout:一次查询(连别名重查)在后台最多跑多久;提交没等到的,它接着跑完放进缓存。
var lbLookupFetchTimeout = 20 * time.Second

const (
	lbLookupFoundTTL  = 7 * 24 * time.Hour
	lbLookupMissTTL   = 24 * time.Hour
	lbLookupCacheMax  = 4000
	lbLookupBackoff   = 2 * time.Minute
	lbLookupMaxLength = 250 // ListenBrainz MAX_MAPPING_QUERY_LENGTH:三个参数按字符数加起来超过它回 400
	lbLookupBatchMax  = 50  // ListenBrainz MAX_LOOKUPS_PER_POST
)

// lbMBMatch 是 metadata/lookup 的回包(查不到时 ListenBrainz 回 200 + `{}`)。
type lbMBMatch struct {
	ArtistCreditName string   `json:"artist_credit_name"`
	ArtistMBIDs      []string `json:"artist_mbids"`
	RecordingMBID    string   `json:"recording_mbid"`
	RecordingName    string   `json:"recording_name"`
	ReleaseMBID      string   `json:"release_mbid"`
	ReleaseName      string   `json:"release_name"`
}

var (
	lbLookupFound        = newTTLCache[lbMBMatch](lbLookupFoundTTL, lbLookupCacheMax)
	lbLookupMiss         = newTTLCache[bool](lbLookupMissTTL, lbLookupCacheMax)
	lbLookupBackoffUntil atomic.Int64 // UnixNano

	lbLookupInflightMu sync.Mutex
	lbLookupInflight   = map[string]chan struct{}{}
	lbLookupInflightWG sync.WaitGroup
)

// lbLookupQuery 是一条要查的写法:歌手、曲名照原样,专辑去尾巴;三样加起来超过 lbLookupMaxLength 就不带专辑,
// 歌手加曲名还超就不查(ok=false)。
type lbLookupQuery struct {
	artist, recording, release string
}

func newLBLookupQuery(m lbTrackMeta) (lbLookupQuery, bool) {
	q := lbLookupQuery{artist: strings.TrimSpace(m.ArtistName), recording: strings.TrimSpace(m.TrackName),
		release: strings.TrimSpace(trimSingleOrEPSuffix(m.ReleaseName))}
	if q.artist == "" || q.recording == "" {
		return q, false
	}
	n := utf8.RuneCountInString(q.artist) + utf8.RuneCountInString(q.recording)
	if n > lbLookupMaxLength {
		return q, false
	}
	if n+utf8.RuneCountInString(q.release) > lbLookupMaxLength {
		q.release = ""
	}
	return q, true
}

func (q lbLookupQuery) key() string { return q.artist + "\x1f" + q.recording + "\x1f" + q.release }

func (q lbLookupQuery) values() neturl.Values {
	v := neturl.Values{"artist_name": {q.artist}, "recording_name": {q.recording}}
	if q.release != "" {
		v.Set("release_name", q.release)
	}
	return v
}

// cachedLBLookup:缓存里的结论。known=false 是还没查过。
func cachedLBLookup(q lbLookupQuery) (m lbMBMatch, found, known bool) {
	if m, ok := lbLookupFound.get(q.key()); ok {
		return m, true, true
	}
	if _, ok := lbLookupMiss.get(q.key()); ok {
		return lbMBMatch{}, false, true
	}
	return lbMBMatch{}, false, false
}

func storeLBLookup(q lbLookupQuery, m lbMBMatch) {
	if m.RecordingMBID == "" {
		lbLookupMiss.put(q.key(), true)
		return
	}
	lbLookupFound.put(q.key(), m)
}

func lbLookupBackingOff() bool { return time.Now().UnixNano() < lbLookupBackoffUntil.Load() }

func noteLBLookupFailure(err error) {
	lbLookupBackoffUntil.Store(time.Now().Add(lbLookupBackoff).UnixNano())
	log.Printf("listenbrainz metadata lookup failed, submitting as-is for %s: %v", lbLookupBackoff, err)
}

// lbLookupBudget:这一次查询最多等多久。ctx 带期限(退出兜底)时只用剩余时间的三分之一,留给提交本身。
func lbLookupBudget(ctx context.Context) time.Duration {
	d := lbLookupTimeout
	if dl, ok := ctx.Deadline(); ok {
		d = min(d, time.Until(dl)/3)
	}
	return d
}

// prefetchLBLookup:写法不是原样、这条还没查过时,在后台查一次放进缓存,最多等 lbLookupBudget。出错只记退避,不往外报。
func (c *lbClient) prefetchLBLookup(ctx context.Context, m lbTrackMeta) {
	if !lbAttachesMBIDs() {
		return
	}
	q, ok := newLBLookupQuery(m)
	if !ok {
		return
	}
	if _, _, known := cachedLBLookup(q); known || lbLookupBackingOff() {
		return
	}
	tok := c.apiToken()
	if tok == "" {
		return
	}
	budget := lbLookupBudget(ctx)
	if budget <= 0 {
		return
	}
	done := startLBLookup(c.hc, c.apiRoot(), tok, q)
	timer := time.NewTimer(budget)
	defer timer.Stop()
	select {
	case <-done:
	case <-timer.C:
	case <-ctx.Done():
	}
}

// startLBLookup 在后台查一条写法,同一条同时只查一次;返回的通道在结论放进缓存(或出错)之后关上。提交等不等它都不影响
// 它跑完:别拿提交的 ctx 给它,不然超时那一刻就被取消,结论永远进不了缓存。
func startLBLookup(hc *http.Client, root, tok string, q lbLookupQuery) <-chan struct{} {
	key := q.key()
	lbLookupInflightMu.Lock()
	defer lbLookupInflightMu.Unlock()
	if ch, ok := lbLookupInflight[key]; ok {
		return ch
	}
	ch := make(chan struct{})
	lbLookupInflight[key] = ch
	lbLookupInflightWG.Add(1)
	go func() {
		defer lbLookupInflightWG.Done()
		defer func() {
			lbLookupInflightMu.Lock()
			delete(lbLookupInflight, key)
			lbLookupInflightMu.Unlock()
			close(ch)
		}()
		ctx, cancel := context.WithTimeout(context.Background(), lbLookupFetchTimeout)
		defer cancel()
		res, err := lookupLBRecording(ctx, hc, root, tok, q, lbLookupFetchTimeout)
		if err != nil {
			noteLBLookupFailure(err)
			return
		}
		if res.RecordingMBID == "" {
			if alias, ok := lbAliasQuery(ctx, q); ok {
				if r, err := lookupLBRecording(ctx, hc, root, tok, alias, lbLookupFetchTimeout); err == nil {
					res = r
				}
			}
		}
		storeLBLookup(q, res)
	}()
	return ch
}

// lbAliasCredit 是按 MusicBrainz 别名找署名写法的那一步,单测替换。
var lbAliasCredit = mbAliasCredit

// lbAliasQuery:原样歌手 ListenBrainz 查不到时,换成 MusicBrainz 上这首歌的署名写法(「邓紫棋」→「G.E.M.」)再查的那一条。
// 找不到、或署名就是原样写法时 ok=false。
func lbAliasQuery(ctx context.Context, q lbLookupQuery) (lbLookupQuery, bool) {
	credit, ok := lbAliasCredit(ctx, q.artist, q.recording)
	if !ok || normLoose(credit) == normLoose(q.artist) {
		return q, false
	}
	alias := q
	alias.artist = credit
	if utf8.RuneCountInString(alias.artist)+utf8.RuneCountInString(alias.recording)+utf8.RuneCountInString(alias.release) > lbLookupMaxLength {
		alias.release = ""
	}
	return alias, true
}

// lookupLBRecording 发一次 GET /1/metadata/lookup/。400(写法 ListenBrainz 不收)当查不到;别的非 200 是错误。
func lookupLBRecording(ctx context.Context, hc *http.Client, root, tok string, q lbLookupQuery, budget time.Duration) (lbMBMatch, error) {
	ctx, cancel := context.WithTimeout(ctx, budget)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, root+"/1/metadata/lookup/?"+q.values().Encode(), nil)
	if err != nil {
		return lbMBMatch{}, err
	}
	req.Header.Set("Authorization", "Token "+tok)
	if hc == nil {
		hc = http.DefaultClient
	}
	resp, err := doHTTPTracked(hc, req)
	if err != nil {
		return lbMBMatch{}, err
	}
	defer resp.Body.Close()
	switch resp.StatusCode {
	case http.StatusOK:
	case http.StatusBadRequest:
		io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
		return lbMBMatch{}, nil
	default:
		io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
		return lbMBMatch{}, fmt.Errorf("status %d", resp.StatusCode)
	}
	var m lbMBMatch
	if err := json.NewDecoder(io.LimitReader(resp.Body, 64<<10)).Decode(&m); err != nil {
		return lbMBMatch{}, err
	}
	return m, nil
}

// lookupLBRecordings 用 POST /1/metadata/lookup/ 一次查最多 lbLookupBatchMax 条(补交用),回包按顺序一一对应。
func lookupLBRecordings(ctx context.Context, hc *http.Client, root, tok string, qs []lbLookupQuery) ([]lbMBMatch, error) {
	recs := make([]map[string]string, 0, len(qs))
	for _, q := range qs {
		r := map[string]string{"artist_name": q.artist, "recording_name": q.recording}
		if q.release != "" {
			r["release_name"] = q.release
		}
		recs = append(recs, r)
	}
	body, err := json.Marshal(map[string]any{"recordings": recs})
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(ctx, 4*lbLookupTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, root+"/1/metadata/lookup/", bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Token "+tok)
	req.Header.Set("Content-Type", "application/json")
	if hc == nil {
		hc = http.DefaultClient
	}
	resp, err := doHTTPTracked(hc, req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
		return nil, fmt.Errorf("status %d", resp.StatusCode)
	}
	var out []lbMBMatch
	if err := json.NewDecoder(io.LimitReader(resp.Body, 4<<20)).Decode(&out); err != nil {
		return nil, err
	}
	if len(out) != len(qs) {
		return nil, fmt.Errorf("lookup answered %d of %d", len(out), len(qs))
	}
	return out, nil
}

// prefetchLBLookups:补交之前把这一批要联网的查好:编目写法一首一首判(prefetchLBCatalog),还没查过的 MusicBrainz 录音每
// lbLookupBatchMax 首一组按批查(一组先查录音、再逐首判编目)。查录音出错就停,剩下的不附 MBID,编目照判。onProgress 不为 nil 时
// 开查前报一次 (0, 要查的首数),之后每查完一组录音、每判完一首编目报一次查完了几首;要查的首数只算还要联网的(编目没判过或录音
// 没查过),都查过的这一步不报。
func prefetchLBLookups(ctx context.Context, hc *http.Client, root, tok string, metas []lbTrackMeta, onProgress func(done, total int)) {
	if !lbAttachesMBIDs() || tok == "" {
		return
	}
	work := lbPrefetchWork(metas)
	if len(work) == 0 {
		return
	}
	report := func(done int) {
		if onProgress != nil {
			onProgress(done, len(work))
		}
	}
	report(0)
	lookups, done := true, 0
	for start := 0; start < len(work); start += lbLookupBatchMax {
		if ctx.Err() != nil {
			return
		}
		chunk := work[start:min(start+lbLookupBatchMax, len(work))]
		if lookups {
			lookups = fetchLBLookups(ctx, hc, root, tok, chunk)
		}
		var catalog []lbPrefetchItem
		for _, it := range chunk {
			if it.catalog {
				catalog = append(catalog, it)
			}
		}
		if n := len(chunk) - len(catalog); n > 0 {
			done += n
			report(done)
		}
		for _, it := range catalog {
			if ctx.Err() != nil {
				return
			}
			prefetchLBCatalog(ctx, it.meta)
			done++
			report(done)
		}
	}
}

// lbPrefetchItem:prefetchLBLookups 要联网查的一首。catalog = 编目写法还没判过;lookup 有值 = 录音还没查过。
type lbPrefetchItem struct {
	meta    lbTrackMeta
	catalog bool
	lookup  *lbLookupQuery
}

// lbPrefetchWork 挑出 metas 里还要联网的(同一首只算第一次出现)。
func lbPrefetchWork(metas []lbTrackMeta) []lbPrefetchItem {
	var work []lbPrefetchItem
	seenTags, seenQueries := map[string]bool{}, map[string]bool{}
	for _, m := range metas {
		it := lbPrefetchItem{meta: m}
		if k := m.ArtistName + "\n" + m.TrackName; !seenTags[k] {
			seenTags[k] = true
			it.catalog = lbCatalogPending(m)
		}
		if q, ok := newLBLookupQuery(m); ok && !seenQueries[q.key()] {
			seenQueries[q.key()] = true
			if _, _, known := cachedLBLookup(q); !known {
				it.lookup = &q
			}
		}
		if it.catalog || it.lookup != nil {
			work = append(work, it)
		}
	}
	return work
}

// lbCatalogPending:这一首的编目写法还要联网判(prefetchLBCatalog 会发请求)。
func lbCatalogPending(m lbTrackMeta) bool {
	rule := features().ListenBrainzMatch
	if rule.scope() == (matchScope{}) {
		return false
	}
	_, _, _, known := lbCatalog.Load().cachedResolve(m.ArtistName, m.TrackName, lbCatalogDuration(m), rule.scope(), lbCatalogPersist(rule))
	return !known
}

// fetchLBLookups 把 items 里还没查过的录音一次查好(≤ lbLookupBatchMax 条)。正在退避或这次查失败时交回 false,后面的不再查。
func fetchLBLookups(ctx context.Context, hc *http.Client, root, tok string, items []lbPrefetchItem) bool {
	var qs []lbLookupQuery
	for _, it := range items {
		if it.lookup != nil {
			qs = append(qs, *it.lookup)
		}
	}
	if len(qs) == 0 {
		return true
	}
	if lbLookupBackingOff() {
		return false
	}
	res, err := lookupLBRecordings(ctx, hc, root, tok, qs)
	if err != nil {
		noteLBLookupFailure(err)
		return false
	}
	for i, q := range qs {
		r := res[i]
		if r.RecordingMBID == "" {
			r = lbBatchAliasRetry(ctx, hc, root, tok, q, r)
		}
		storeLBLookup(q, r)
	}
	return true
}

// lbBatchAliasBudget:批量查(补交、导入、互相同步)这一个进程里最多做几次别名重查。别名那一步走 MusicBrainz 限速
// (约 1.1 秒一次),几千条的导入逐条重查会多等一个多小时;超出预算的照单条查不到处理(按原样交),跟改之前一样。
var lbBatchAliasBudget atomic.Int32

func init() { lbBatchAliasBudget.Store(lbBatchAliasMax) }

const lbBatchAliasMax = 200

// lbBatchAliasRetry:批量查到空的那一条,照单条查(startLBLookup)换成 MusicBrainz 署名写法再查一次。没预算、查不到时交回原结论。
func lbBatchAliasRetry(ctx context.Context, hc *http.Client, root, tok string, q lbLookupQuery, res lbMBMatch) lbMBMatch {
	if ctx.Err() != nil || lbBatchAliasBudget.Add(-1) < 0 {
		return res
	}
	alias, ok := lbAliasQuery(ctx, q)
	if !ok {
		return res
	}
	r, err := lookupLBRecording(ctx, hc, root, tok, alias, lbLookupFetchTimeout)
	if err != nil {
		return res
	}
	return r
}

// lbLookupPlausible:查到的录音跟原样的歌手或曲名至少一样对得上(繁简、大小写、标点不算差别)。两样都对不上的多半是
// 模糊匹配认错了,不用。
func lbLookupPlausible(m lbTrackMeta, r lbMBMatch) bool {
	if r.ArtistCreditName != "" && artistMatches(m.ArtistName, r.ArtistCreditName) {
		return true
	}
	return r.RecordingName != "" && normLoose(m.TrackName) == normLoose(r.RecordingName)
}

// lbCreditNamesArtist:MusicBrainz 署名 credit 里有没有 artist 这一位。MusicBrainz 的合作署名常用「A and B」连接
// (artistMatches 不按 and 拆),按「A & B」再比一次。
func lbCreditNamesArtist(credit, artist string) bool {
	if artistMatches(artist, credit) {
		return true
	}
	joined := strings.NewReplacer(" and ", " & ", " And ", " & ").Replace(credit)
	return joined != credit && artistMatches(artist, joined)
}

// lbMBIDKeys:载荷里 Lyrimuse 自己查来附上的 MusicBrainz 身份(lbMeta 按补扫结论附的 recording_mbid、按 ISRC 或录音查询附的)。
var lbMBIDKeys = []string{"recording_mbid", "artist_mbids", "release_mbid"}

// withoutLBMBIDs:「原始」档按原样交,去掉载荷里的 MBID(组载荷时按补扫缓存附的,或改成原始之前排进队列的)。不改入参。
func withoutLBMBIDs(m lbTrackMeta) lbTrackMeta {
	if !slices.ContainsFunc(lbMBIDKeys, func(k string) bool { _, ok := m.AdditionalInfo[k]; return ok }) {
		return m
	}
	info := maps.Clone(m.AdditionalInfo)
	for _, k := range lbMBIDKeys {
		delete(info, k)
	}
	m.AdditionalInfo = info
	return m
}

// applyLBWriteMode 按当前写法把一条载荷改写成要发出去的样子,只读缓存、不联网(联网由 prefetch 先做)。不改入参:
// AdditionalInfo 有改动时换成一份拷贝。
//
// 歌手、歌名、专辑跟 Last.fm 同一套写法(applyMatchRule / matchAlbumTag,同一份编目结论)。MBID 按原样的写法查;改写过歌手或
// 歌名时,查到的录音还得跟改写后的写法对得上(lbLookupPlausible)才附,对不上就一个 MBID 都不附,宁缺不错(12 章决策 165)。
func applyLBWriteMode(m lbTrackMeta) lbTrackMeta {
	if !lbAttachesMBIDs() {
		return withoutLBMBIDs(m)
	}
	rule := features().ListenBrainzMatch
	out := m
	a, t, settled, _ := lbCatalog.Load().cachedResolve(m.ArtistName, m.TrackName, lbCatalogDuration(m), rule.scope(), lbCatalogPersist(rule))
	out.ArtistName, out.TrackName = applyMatchRule(rule, a, t, settled)
	out.ReleaseName = matchAlbumTag(rule, m.ReleaseName)
	renamed := out.ArtistName != m.ArtistName || out.TrackName != m.TrackName
	if renamed {
		noteLBRewrite(m, out)
	}
	q, ok := newLBLookupQuery(m)
	if !ok {
		return out
	}
	r, found, _ := cachedLBLookup(q)
	if !found || !lbLookupPlausible(m, r) || (renamed && !lbLookupPlausible(out, r)) {
		return out
	}
	// 播放器给了 ISRC、MusicBrainz 唯一命中的录音(lbMeta 已经带上 recording_mbid)跟查到的不是同一条:录音、发行信 ISRC,
	// 不套写法;查到的署名点到了原样歌手时歌手是同一批人,artist_mbids 照样附(见 12 章决策 136)。
	if have, _ := m.AdditionalInfo["recording_mbid"].(string); have != "" && have != r.RecordingMBID {
		if _, ok := m.AdditionalInfo["artist_mbids"]; !ok && len(r.ArtistMBIDs) > 0 && lbCreditNamesArtist(r.ArtistCreditName, m.ArtistName) {
			info := make(map[string]any, len(m.AdditionalInfo)+1)
			maps.Copy(info, m.AdditionalInfo)
			info["artist_mbids"] = r.ArtistMBIDs
			out.AdditionalInfo = info
		}
		return out
	}
	info := make(map[string]any, len(m.AdditionalInfo)+3)
	maps.Copy(info, m.AdditionalInfo)
	info["recording_mbid"] = r.RecordingMBID
	if len(r.ArtistMBIDs) > 0 {
		info["artist_mbids"] = r.ArtistMBIDs
	}
	// 发行只在专辑名(去掉单曲 / EP 尾巴后)对得上时附:查到的可能是同一录音的另一张专辑。
	if r.ReleaseMBID != "" && r.ReleaseName != "" && normLoose(r.ReleaseName) == normLoose(trimSingleOrEPSuffix(m.ReleaseName)) {
		info["release_mbid"] = r.ReleaseMBID
	}
	out.AdditionalInfo = info
	return out
}
