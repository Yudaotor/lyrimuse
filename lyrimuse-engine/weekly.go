package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	neturl "net/url"
	"os"
	"strconv"
	"time"
)

// weeklyDigestCheckInterval：不管走 Last.fm 的图表周边界还是自算的 ISO 周边界，一周
// 才翻一次边界，不需要跟 5s 的 poll 循环同频去查，省掉绝大多数没意义的 HTTP 调用。
const weeklyDigestCheckInterval = 2 * time.Hour

// weeklyDigestState 持久化"已推送到哪一周"(该周结束时刻的时间戳)，防重启后重复推送
// 同一周。Last.fm 源和 ListenBrainz 源共用同一份状态——两条路径都只是"上次报告到的
// 周边界时间戳"，语义一致，没必要分成两份状态各自维护(切换数据源时边界附近可能有一次
// 轻微的重复/遗漏，接受这个小瑕疵，不为这个场景单独加逻辑)。
// 只有单个字段、换周才写一次，不用 dedup.go 那套 tmp+rename 原子写。
type weeklyDigestState struct{ path string }

func (s weeklyDigestState) load() int64 {
	if s.path == "" {
		return 0
	}
	b, err := os.ReadFile(s.path)
	if err != nil {
		noteFileErr("read", s.path, err)
		return 0
	}
	var v struct {
		LastTo int64 `json:"last_to"`
	}
	json.Unmarshal(b, &v)
	return v.LastTo
}

func (s weeklyDigestState) save(lastTo int64) {
	if s.path == "" {
		return
	}
	data, err := json.Marshal(struct {
		LastTo int64 `json:"last_to"`
	}{lastTo})
	if err != nil {
		return
	}
	// 原子写 + 记错误:写到一半(磁盘满、被杀)留下半截 JSON,读回来是零值 —— 下一轮会把上一期当成还没发、再推一次。
	if err := writeFileAtomic(s.path, data); err != nil {
		slog.Error("weekly digest: save state failed", "err", err)
	}
}

var weeklyDigestPath string

// lastfmChartWeek 是 user.getWeeklyChartList 里的一个已收官周边界(unix 秒)。周长
// 约 7 天，但具体交界的时刻是按账号首次 scrobble 时间定的，不一定是周一/零点——直接
// 用 Last.fm 自己给的边界，跟网站上看到的"这周"对得上，不用自己按周一算。
type lastfmChartWeek struct{ From, To int64 }

// lastfmChartEntry 是某一周里的一条排行(歌曲或歌手)，只留展示要用的字段。
// Mbid(MusicBrainz ID)只有 topartists.go 的 lastfmTopArtists 会填,weekly.go 这边的
// 两个 lastfmWeeklyTop* 不需要、留空——供 topartists.go 的 mergeAliasedArtists 拿来做
// 除名字之外的第二个"是否同一个人"信号。
type lastfmChartEntry struct {
	Name, Artist string // Artist 对歌手榜自身为空
	PlayCount    int
	Mbid         string
}

// lastfmReadClient 发 Last.fm 只读接口(周榜 / 歌手榜 / recenttracks)的请求。单测换成假服务器。
var lastfmReadClient = http.DefaultClient

func lastfmAPIGet(ctx context.Context, params neturl.Values, out any) error {
	return lastfmAPIGetTimeout(ctx, params, out, 8*time.Second)
}

// lastfmAPIGetTimeout 同 lastfmAPIGet,超时自定。超时从进本地出站闸排队那一刻算起(排队也占这段时间)。
// 应答体先认错误(200 + {"error":N} 和 4xx 都有),错误按 lastfmResponseError 归类:key 被拒报给 noteLastfmKeyRejected
// (只记进这把 key 的只读结论,不写状态文件,见 12 章决策 110);成功报 noteLastfmReadOK。200 + 凭据以外的码(6 查无此项、29 限流等)照旧解进 out、
// 不报错,由调用方自己看 error 字段(lastfmArtistMbid 把 6 当「没有」)。只读请求没有能用的 key 时不发,直接回 lastfmReadsPausedError。
func lastfmAPIGetTimeout(ctx context.Context, params neturl.Values, out any, timeout time.Duration) error {
	if err := lastfmReadsPausedError(params.Get("method"), params.Get("api_key")); err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	params.Set("format", "json")
	u := "https://ws.audioscrobbler.com/2.0/?" + params.Encode()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return err
	}
	resp, err := doHTTPTracked(lastfmReadClient, req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, lastfmReadBodyMax))
	if err != nil {
		return err
	}
	var envelope struct {
		Error   int    `json:"error"`
		Message string `json:"message"`
	}
	_ = json.Unmarshal(body, &envelope)
	credentialError := classifyLastfmError(resp.StatusCode, envelope.Error, envelope.Message) != lastfmErrOther
	if resp.StatusCode != http.StatusOK || credentialError {
		err := lastfmResponseError(params.Get("method"), resp.StatusCode, envelope.Error, envelope.Message, resp.Header.Get("Content-Type"), body)
		var apiErr *lastfmAPIError
		if errors.As(err, &apiErr) {
			noteLastfmKeyRejected(params.Get("api_key"), apiErr)
		}
		return err
	}
	if err := json.Unmarshal(body, out); err != nil {
		return err
	}
	if envelope.Error == 0 {
		noteLastfmReadOK(params.Get("api_key"))
	}
	return nil
}

// lastfmReadBodyMax:只读接口应答体最多读多少。周榜、歌手曲目页近一年能有几 MB。
const lastfmReadBodyMax = 64 << 20

// lastfmWeeklyChartList 拉该用户全部已收官的周边界，最旧到最新排列。
func lastfmWeeklyChartList(ctx context.Context, user, apiKey string) ([]lastfmChartWeek, error) {
	var out struct {
		WeeklyChartList struct {
			Chart []struct{ From, To string } `json:"chart"`
		} `json:"weeklychartlist"`
	}
	params := neturl.Values{"method": {"user.getWeeklyChartList"}, "user": {user}, "api_key": {apiKey}}
	if err := lastfmAPIGet(ctx, params, &out); err != nil {
		return nil, err
	}
	weeks := make([]lastfmChartWeek, 0, len(out.WeeklyChartList.Chart))
	for _, c := range out.WeeklyChartList.Chart {
		from, _ := strconv.ParseInt(c.From, 10, 64)
		to, _ := strconv.ParseInt(c.To, 10, 64)
		weeks = append(weeks, lastfmChartWeek{From: from, To: to})
	}
	return weeks, nil
}

// lastfmWeeklyTopTracks/lastfmWeeklyTopArtists 拉指定周边界内的完整排行(该用户单周
// 量级不会触发分页，实测同一账号一周 142 首/14 位歌手，一次请求就是全量)。
func lastfmWeeklyTopTracks(ctx context.Context, user, apiKey string, from, to int64) ([]lastfmChartEntry, error) {
	var out struct {
		WeeklyTrackChart struct {
			Track []struct {
				Name      string `json:"name"`
				PlayCount string `json:"playcount"`
				Artist    struct {
					Text string `json:"#text"`
				} `json:"artist"`
			} `json:"track"`
		} `json:"weeklytrackchart"`
	}
	params := neturl.Values{
		"method": {"user.getWeeklyTrackChart"}, "user": {user}, "api_key": {apiKey},
		"from": {strconv.FormatInt(from, 10)}, "to": {strconv.FormatInt(to, 10)},
	}
	if err := lastfmAPIGet(ctx, params, &out); err != nil {
		return nil, err
	}
	entries := make([]lastfmChartEntry, 0, len(out.WeeklyTrackChart.Track))
	for _, t := range out.WeeklyTrackChart.Track {
		pc, _ := strconv.Atoi(t.PlayCount)
		entries = append(entries, lastfmChartEntry{Name: t.Name, Artist: t.Artist.Text, PlayCount: pc})
	}
	return entries, nil
}

func lastfmWeeklyTopArtists(ctx context.Context, user, apiKey string, from, to int64) ([]lastfmChartEntry, error) {
	var out struct {
		WeeklyArtistChart struct {
			Artist []struct {
				Name      string `json:"name"`
				PlayCount string `json:"playcount"`
			} `json:"artist"`
		} `json:"weeklyartistchart"`
	}
	params := neturl.Values{
		"method": {"user.getWeeklyArtistChart"}, "user": {user}, "api_key": {apiKey},
		"from": {strconv.FormatInt(from, 10)}, "to": {strconv.FormatInt(to, 10)},
	}
	if err := lastfmAPIGet(ctx, params, &out); err != nil {
		return nil, err
	}
	entries := make([]lastfmChartEntry, 0, len(out.WeeklyArtistChart.Artist))
	for _, a := range out.WeeklyArtistChart.Artist {
		pc, _ := strconv.Atoi(a.PlayCount)
		entries = append(entries, lastfmChartEntry{Name: a.Name, PlayCount: pc})
	}
	return entries, nil
}

// lastfmWeeklyTopAlbums 拉指定边界内的专辑排行。Artist 是专辑的署名歌手。
func lastfmWeeklyTopAlbums(ctx context.Context, user, apiKey string, from, to int64) ([]lastfmChartEntry, error) {
	var out struct {
		WeeklyAlbumChart struct {
			Album []struct {
				Name      string `json:"name"`
				PlayCount string `json:"playcount"`
				Artist    struct {
					Text string `json:"#text"`
				} `json:"artist"`
			} `json:"album"`
		} `json:"weeklyalbumchart"`
	}
	params := neturl.Values{
		"method": {"user.getWeeklyAlbumChart"}, "user": {user}, "api_key": {apiKey},
		"from": {strconv.FormatInt(from, 10)}, "to": {strconv.FormatInt(to, 10)},
	}
	if err := lastfmAPIGet(ctx, params, &out); err != nil {
		return nil, err
	}
	entries := make([]lastfmChartEntry, 0, len(out.WeeklyAlbumChart.Album))
	for _, a := range out.WeeklyAlbumChart.Album {
		pc, _ := strconv.Atoi(a.PlayCount)
		entries = append(entries, lastfmChartEntry{Name: a.Name, Artist: a.Artist.Text, PlayCount: pc})
	}
	return entries, nil
}

// mostRecentMonday 返回 t 所在这一周的周一 00:00(本地时间)——ListenBrainz 源的周期
// 边界用这个算，不依赖 Last.fm 账号自己的图表周(那是按首次 scrobble 日期定的、不一定
// 是周一)。Go 的 time.Weekday: Sunday=0,Monday=1,...,Saturday=6，这里把 Sunday 当成 7
// 处理，才能算出"距周一多少天"。
func mostRecentMonday(t time.Time) time.Time {
	wd := int(t.Weekday())
	if wd == 0 {
		wd = 7
	}
	y, m, d := t.Date()
	startOfToday := time.Date(y, m, d, 0, 0, 0, 0, t.Location())
	return startOfToday.AddDate(0, 0, -(wd - 1))
}

// weeklyDigest 检查(至多每 weeklyDigestCheckInterval 一次)是否有一个还没推送过的、
// 已经收官的新周，有就拉统计推一条通知。数据源按 features().WeeklyDigestSource 解析
// (见 digest.go 的 resolveDigestSource)：
//   - Last.fm：周边界用它自己的图表周(lastfmWeeklyChartList，按首次 scrobble 日期定，
//     不一定是周一)。
//   - ListenBrainz：没有等价的"图表周"概念，边界改用自算的 ISO 周(周一到下周一，见
//     mostRecentMonday)，取"最近一个已经完整过完的自然周"。
//
// 两条路径共用同一份 weeklyState(见该类型声明处注释)，也共用同一套推送前提检查
// (推送目的地未配置则整体跳过——alerter.push 本身也会在 url 为空时忽略，这里提前
// 判断纯粹省一次网络请求)。
func (p *poller) weeklyDigest(now time.Time, env digestEnv) {
	if !features().WeeklyDigest || !env.alerter.configured(notifyEventWeekly) {
		return
	}
	if !digestDue(now, p.weeklyLastCheckedAt, weeklyDigestCheckInterval) {
		return
	}
	p.weeklyLastCheckedAt = now.Round(0)

	lastfmConfigured := env.cfg.LastfmUser != "" && env.cfg.lastfmBridgeAPIKey() != ""
	lbConfigured := env.cfg.User != "" && env.cfg.Token != ""
	source := resolveDigestSource(features().WeeklyDigestSource, lastfmConfigured, lbConfigured)
	if source == "" {
		return // 两个账号都没配，跳过
	}

	var from, to int64
	if source == digestSourceLastfm {
		weeks, err := lastfmWeeklyChartList(env.ctx, env.cfg.LastfmUser, env.cfg.lastfmBridgeAPIKey())
		if err != nil || len(weeks) == 0 {
			return
		}
		latest := weeks[len(weeks)-1]
		if latest.To > now.Unix() {
			return // 这周还没收官
		}
		from, to = latest.From, latest.To
	} else {
		thisMonday := mostRecentMonday(now)
		from, to = thisMonday.AddDate(0, 0, -7).Unix(), thisMonday.Unix()
	}
	if now.Before(firstDigestPushAtOrAfter(time.Unix(to, 0).In(now.Location()), digestPushMinutes())) {
		return // 这周结束了,还没到推送时间
	}
	if to <= p.weeklyState.load() {
		return // 已经推送过了
	}
	if p.digestHeld(notifyEventWeekly, now, env.alerter) {
		return
	}

	var stats digestStats
	var err error
	if source == digestSourceLastfm {
		stats, err = lastfmDigestStats(env.ctx, env.cfg.LastfmUser, env.cfg.lastfmBridgeAPIKey(), from, to)
	} else {
		stats, err = listenbrainzDigestStats(env.ctx, env.lbRoot, env.cfg.User, from, to)
	}
	if err != nil {
		return
	}
	if stats.TotalPlays == 0 {
		p.weeklyState.save(to) // 这周确实没听，跳过不推送，但仍标记已处理，避免下次重查同一周
		return
	}
	addDigestExtras(env, source, weeklyDigestPeriod(from, to), &stats, now)
	err = digestPush(env.alerter, notifyEventWeekly, func(w digestWords) string { return weeklyDigestTitle(w, source, from, to) }, stats)
	p.noteDigestPushResult(notifyEventWeekly, now, env.alerter, err)
	if err != nil {
		return
	}
	p.weeklyState.save(to)
}

// weeklyDigestTitle 推送标题里的起止日期。ListenBrainz 源的 to 是本周一 00:00(开区间)，
// 结束日写它前一秒那天(上周日)；Last.fm 源照写它图表周的 to 那天。见 15 章决策 69。
func weeklyDigestTitle(w digestWords, source string, from, to int64) string {
	end := to
	if source == digestSourceListenBrainz {
		end = to - 1
	}
	return w.f("title_week", "from", w.date(time.Unix(from, 0).Local()), "to", w.date(time.Unix(end, 0).Local()))
}
