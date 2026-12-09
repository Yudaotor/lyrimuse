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
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode/utf8"
)

// 提交到 ListenBrainz 的写法(features().ListenBrainzWriteMode,ListenBrainz 页「规则」段「匹配模式」,12 章决策 133)。
//
//   - lbWriteRaw:播放器报什么交什么。
//   - lbWriteSmart(默认):歌手、曲名照原样;专辑去掉 Apple Music 的「 - Single」「 - EP」尾巴;按 ListenBrainz 自己的
//     `GET /1/metadata/lookup/` 查到的 MusicBrainz 录音,附上 recording_mbid / release_mbid / artist_mbids。
//   - lbWriteMatch:再把歌手、曲名、专辑换成 MusicBrainz 的写法。
//
// 查询只读、带令牌(这个接口不带令牌回 401),走出站限速闸(doHTTPTracked 对 GET 按主机限速);结果按写法缓存,查不到也缓存。
// 查询拖不慢提交:提交最多等 lbLookupTimeout(退出兜底按剩余时间再收窄),没等到就按原样交,查询在后台接着跑完
// (最多 lbLookupFetchTimeout)放进缓存,同一首随后的提交用得上;出错、查不到一律按原样交,真出错之后 lbLookupBackoff
// 内不再查。查到的录音跟原样的歌手和曲名都对不上的不用(lbLookupPlausible)。歌手写法 ListenBrainz 认不出时按
// MusicBrainz 的歌手别名换成署名写法再查一次(lbAliasCredit)。见 12 章决策 147。
//
// 写法只在 lbClient 发出去那一刻套(submitWithReceipt、补交 lbImportItem):挂起的、待重发队列里的、留档的都是原样载荷,
// 改了写法之后发出去的按新写法。正在播放(playing_now)同样套,先查再发。
const (
	lbWriteRaw   = "raw"
	lbWriteSmart = "smart"
	lbWriteMatch = "match"
)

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

// resolveLBWriteMode 把文件里的写法校验成三个常量之一;缺失兜底 lbWriteSmart,非法值同样兜底但记一行日志。
func resolveLBWriteMode(raw string) string {
	switch raw {
	case lbWriteRaw, lbWriteSmart, lbWriteMatch:
		return raw
	case "":
	default:
		log.Printf("feature flags: unknown listenbrainz_write_mode %q (falling back)", raw)
	}
	return lbWriteSmart
}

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
	mode := features().ListenBrainzWriteMode
	if mode != lbWriteSmart && mode != lbWriteMatch {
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

// prefetchLBLookups:补交之前把这一批还没查过的写法按批查好。出错就停,剩下的按原样交。
func prefetchLBLookups(ctx context.Context, hc *http.Client, root, tok string, metas []lbTrackMeta) {
	mode := features().ListenBrainzWriteMode
	if (mode != lbWriteSmart && mode != lbWriteMatch) || tok == "" {
		return
	}
	var todo []lbLookupQuery
	seen := map[string]bool{}
	for _, m := range metas {
		q, ok := newLBLookupQuery(m)
		if !ok || seen[q.key()] {
			continue
		}
		seen[q.key()] = true
		if _, _, known := cachedLBLookup(q); !known {
			todo = append(todo, q)
		}
	}
	for start := 0; start < len(todo); start += lbLookupBatchMax {
		if lbLookupBackingOff() {
			return
		}
		batch := todo[start:min(start+lbLookupBatchMax, len(todo))]
		res, err := lookupLBRecordings(ctx, hc, root, tok, batch)
		if err != nil {
			noteLBLookupFailure(err)
			return
		}
		for i, q := range batch {
			storeLBLookup(q, res[i])
		}
	}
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

// applyLBWriteMode 按当前写法把一条载荷改写成要发出去的样子,只读缓存、不联网(联网由 prefetch 先做)。不改入参:
// AdditionalInfo 有改动时换成一份拷贝。
func applyLBWriteMode(m lbTrackMeta) lbTrackMeta {
	mode := features().ListenBrainzWriteMode
	if mode != lbWriteSmart && mode != lbWriteMatch {
		return m
	}
	out := m
	out.ReleaseName = trimSingleOrEPSuffix(m.ReleaseName)
	q, ok := newLBLookupQuery(m)
	if !ok {
		return out
	}
	r, found, _ := cachedLBLookup(q)
	if !found || !lbLookupPlausible(m, r) {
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
	// 发行只在专辑名对得上(或换成 MusicBrainz 写法)时附:查到的可能是同一录音的另一张专辑。
	sameRelease := r.ReleaseName != "" && normLoose(r.ReleaseName) == normLoose(out.ReleaseName)
	if r.ReleaseMBID != "" && (sameRelease || mode == lbWriteMatch) {
		info["release_mbid"] = r.ReleaseMBID
	}
	out.AdditionalInfo = info
	if mode == lbWriteMatch {
		if r.ArtistCreditName != "" {
			out.ArtistName = r.ArtistCreditName
		}
		if r.RecordingName != "" {
			out.TrackName = r.RecordingName
		}
		if r.ReleaseName != "" {
			out.ReleaseName = r.ReleaseName
		}
		noteLBRewrite(m, out)
	}
	return out
}
