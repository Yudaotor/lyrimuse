package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	neturl "net/url"
	"os"
	"time"
)

// 每月 / 年度听歌小结：按自然月、自然年推送上一个周期的统计。取数、聚合、拼文案跟日报 / 周报
// 共用 digest.go；这里只管周期边界、该不该推，以及 ListenBrainz 这一路改走统计接口。

// calendarDigestKind 区分每月 / 年度两种周期。
type calendarDigestKind int

const (
	calendarDigestMonthly calendarDigestKind = iota
	calendarDigestYearly
)

// calendarDigestCheckInterval：周期一个月才翻一次，跟周报一样两小时查一次足够。
const calendarDigestCheckInterval = 2 * time.Hour

// previousCalendarPeriod 返回 now 所在自然月 / 自然年的上一个周期(本地时间)：[from, to) 与
// 周期键("2006-01" / "2006")。
func previousCalendarPeriod(now time.Time, kind calendarDigestKind) (from, to time.Time, key string) {
	if kind == calendarDigestYearly {
		to = time.Date(now.Year(), time.January, 1, 0, 0, 0, 0, now.Location())
		from = to.AddDate(-1, 0, 0)
		return from, to, from.Format("2006")
	}
	to = time.Date(now.Year(), now.Month(), 1, 0, 0, 0, 0, now.Location())
	from = to.AddDate(0, -1, 0)
	return from, to, from.Format("2006-01")
}

// calendarDigestTitle 推送标题。写明是哪一个月 / 哪一年，不用「上月」「去年」：引擎停过
// 一阵再启动时，推出来的可能不是紧挨着的上一个周期。
func calendarDigestTitle(w digestWords, kind calendarDigestKind, from time.Time) string {
	if kind == calendarDigestYearly {
		return w.month("title_year", from.Year(), from.Month())
	}
	return w.month("title_month", from.Year(), from.Month())
}

// calendarDigestState 持久化「已推送到哪个周期」(周期键)，防重启后重推。每月、年度各一份文件。
type calendarDigestState struct{ path string }

func (s calendarDigestState) load() string {
	if s.path == "" {
		return ""
	}
	b, err := os.ReadFile(s.path)
	if err != nil {
		noteFileErr("read", s.path, err)
		return ""
	}
	var v struct {
		LastPeriod string `json:"last_period"`
	}
	json.Unmarshal(b, &v)
	return v.LastPeriod
}

func (s calendarDigestState) save(period string) {
	if s.path == "" {
		return
	}
	data, err := json.Marshal(struct {
		LastPeriod string `json:"last_period"`
	}{period})
	if err != nil {
		return
	}
	// 原子写 + 记错误:写到一半(磁盘满、被杀)留下半截 JSON,读回来是零值 —— 下一轮会把上一期当成还没发、再推一次。
	if err := writeFileAtomic(s.path, data); err != nil {
		slog.Error("calendar digest: save state failed", "err", err)
	}
}

// calendarDigestRun 是一种周期在 poller 里的运行状态。
type calendarDigestRun struct {
	state         calendarDigestState
	lastCheckedAt time.Time
}

var monthlyDigestPath, yearlyDigestPath string

func (p *poller) monthlyDigest(now time.Time, env digestEnv) {
	p.calendarDigest(now, env, calendarDigestMonthly, &p.monthlyRun, features().MonthlyDigest, features().MonthlyDigestSource)
}

func (p *poller) yearlyDigest(now time.Time, env digestEnv) {
	p.calendarDigest(now, env, calendarDigestYearly, &p.yearlyRun, features().YearlyDigest, features().YearlyDigestSource)
}

// calendarDigest 检查(至多每 calendarDigestCheckInterval 一次)上一个自然月 / 自然年推过没有，
// 没推过就拉统计推一条。数据源按 resolveDigestSource 解析，跟日报 / 周报同一套规则：
//   - Last.fm：周榜接口接受任意 from/to，直接传这个周期的本地时间边界。
//   - ListenBrainz：同日报、周报按逐条收听在本地算(listenbrainzDigestStats:本机收听历史覆盖到期末就读它,否则逐条翻接口),
//     边界同样是本地时间。见 12 章决策 150。
func (p *poller) calendarDigest(now time.Time, env digestEnv, kind calendarDigestKind, run *calendarDigestRun, enabled bool, preference string) {
	event := notifyEventMonthly
	if kind == calendarDigestYearly {
		event = notifyEventYearly
	}
	if !enabled || !env.alerter.configured(event) {
		return
	}
	if !digestDue(now, run.lastCheckedAt, calendarDigestCheckInterval) {
		return
	}
	run.lastCheckedAt = now.Round(0)

	from, to, key := previousCalendarPeriod(now, kind)
	if now.Before(firstDigestPushAtOrAfter(to, digestPushMinutes())) {
		return // 这个月 / 这一年的 1 日还没到推送时间
	}
	if key <= run.state.load() {
		return // 已经推送过了
	}
	if p.digestHeld(event, now, env.alerter) {
		return
	}

	source := digestSourceFor(env.cfg, preference)
	if source == "" {
		return
	}

	var stats digestStats
	if source == digestSourceLastfm {
		var err error
		stats, err = lastfmDigestStats(env.ctx, env.cfg.LastfmUser, env.cfg.lastfmBridgeAPIKey(), from.Unix(), to.Unix())
		if err != nil {
			return
		}
	} else {
		var err error
		stats, err = listenbrainzDigestStats(env.ctx, env.lbRoot, env.cfg.User, from.Unix(), to.Unix())
		if err != nil {
			return
		}
	}
	if stats.TotalPlays == 0 {
		run.state.save(key) // 这个周期确实没听，不推送，但标记已处理
		return
	}
	addDigestExtras(env, source, calendarDigestPeriod(kind, from, to), &stats, now)
	err := digestPush(env.alerter, event, func(w digestWords) string { return calendarDigestTitle(w, kind, from) }, stats)
	p.noteDigestPushResult(event, now, env.alerter, err)
	if err != nil {
		return
	}
	run.state.save(key)
}

// lbStatsRange 是 ListenBrainz 统计页的 range 参数(报告里「点开看完整榜单」的地址)：month = 上一个自然月，year = 上一个自然年。
func lbStatsRange(kind calendarDigestKind) string {
	if kind == calendarDigestYearly {
		return "year"
	}
	return "month"
}

// lbStatsGet 取一页 ListenBrainz 用户统计。found=false 表示 204(这个范围还没有统计)。
// 统计是公开数据，不带 token。
func lbStatsGet(ctx context.Context, root, user, entity, rng string, offset int, out any) (found bool, err error) {
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	u := fmt.Sprintf("%s/1/stats/user/%s/%s?range=%s&count=100&offset=%d", root, neturl.PathEscape(user), entity, rng, offset)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return false, err
	}
	resp, err := doHTTPTracked(http.DefaultClient, req)
	if err != nil {
		return false, err
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNoContent {
		return false, nil
	}
	if resp.StatusCode != http.StatusOK {
		return false, fmt.Errorf("listenbrainz stats status %d", resp.StatusCode)
	}
	return true, json.NewDecoder(resp.Body).Decode(out)
}
