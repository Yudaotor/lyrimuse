package main

import (
	"encoding/json"
	"errors"
	"os"
	"sort"
	"strings"
	"sync"
	"time"
)

// 收听同步 —— Last.fm 与 ListenBrainz 之间互相补「只在对面有」的收听(子命令 sync-listens,listensynccli.go)。
//
// 两个方向:
//   - lfm2lb:读 Last.fm 的最近收听(user.getRecentTracks,要 Last.fm Pro),ListenBrainz 上没有的按 import 交过去;
//   - lb2lfm:读 ListenBrainz 的收听(公开接口),Last.fm 上没有的按 track.scrobble 交过去(只收两周内的)。
//     Last.fm 读不了时查不到对面有什么,只按来源分组、由用户勾选哪些来源 Last.fm 上本来没有(sourceGrouped)。
//
// 判重在 planListenSync,两个服务都不替我们去重:
//  1. 来源排除:Lyrimuse 自己交过两边的、从对面搬来的(防回流台账、ListenBrainz 上带 lyrimuse_sync_from 的、桥接转的
//     iPhone 收听、ListenBrainz 的 Last.fm 导入器交的)一律不搬。
//  2. 还在路上的不碰:1 小时内的收听、排在待重发队列或隔离核对里的。
//  3. 对面同一秒有一条就算已有,不看名字(Last.fm 自动纠正、繁简、合唱署名都会改名字,不改时间)。
//  4. ±10 秒内歌手族或曲名族相同算已有(listenSyncSameFamily)。
//  5. 一方是按播完时刻记的(ListenBrainz 网站的 Spotify 导入),时间差约等于曲长(±10 秒)且同族算已有;曲名同族时推回的开始
//     时刻可以晚到 15 分钟(中途暂停过)。
//  6. 对面一条只能认领一条。先只认曲名同族的跑一遍 3 → 5 → 4,再放宽成上面的口径跑一遍(listenSyncClaim):连播的 Spotify
//     收听播完时刻正好是对面下一首的开始时刻,同一秒档先跑会把每一首错配给下一首。
//
// 判不准就当已有:宁可少同步,写进 Last.fm 的删不掉。见 12 章决策 160。

const (
	listenSyncLFMToLB = "lfm2lb"
	listenSyncLBToLFM = "lb2lfm"

	// listenSyncSettle:晚于 now − 它的收听不碰(手机端会晚交,重发队列有积压)。
	listenSyncSettle = time.Hour
	// listenSyncSlack:近邻、曲长偏移两档的容差,秒。
	listenSyncSlack = 10
	// listenSyncEndShiftLookback:ListenBrainz → Last.fm 时 Last.fm 往前多读多远,秒。按播完时刻记的候选落在窗口起点后
	// 一首歌之内时,曲长偏移那一档要找的 Last.fm 开始时刻在起点之前。
	listenSyncEndShiftLookback = 15 * 60
	// listenSyncEndShiftPause:曲长偏移在曲名同族那一轮往「更早」那一侧放宽多少秒。中途暂停过的播放,播完时刻减曲长比真正的
	// 开始时刻晚一段暂停时长;±listenSyncSlack 配不上,就被当成只在一边交过去。Last.fm 往前多读也加上它。
	listenSyncEndShiftPause = 15 * 60
	// listenSyncEndShiftMaxLookback:按读到的最长那首往前补读 Last.fm 时最多补多远,秒(几小时的混音、有声书不再往前追)。
	listenSyncEndShiftMaxLookback = 3 * 60 * 60
	// listenSyncLookback:手动同步看多远。
	listenSyncLookback = 30 * 24 * time.Hour
	// listenSyncLedgerKeep:防回流台账留多久。
	listenSyncLedgerKeep = 30 * 24 * time.Hour
)

// syncListen 是任一边的一次收听。Client / Source / Service / SyncedFrom 只有 ListenBrainz 那边有
// (additional_info 的 submission_client、source、music_service、lyrimuse_sync_from)。
type syncListen struct {
	UTS        int64  `json:"uts"`
	Artist     string `json:"ar"`
	Title      string `json:"ti"`
	Album      string `json:"al,omitempty"`
	DurationMs int64  `json:"-"`
	Client     string `json:"-"`
	Source     string `json:"-"`
	Service    string `json:"-"`
	SyncedFrom string `json:"-"`
	// TrackMBID / ArtistMBID / ReleaseMBID:Last.fm 导出文件里带的 MBID,只在从文件导入的收听上有(listenimportfile.go)。
	TrackMBID   string `json:"-"`
	ArtistMBID  string `json:"-"`
	ReleaseMBID string `json:"-"`
	// SourceKey:按来源分组时的组键(listenSyncSourceOf),只在 ListenBrainz 那边的收听上有。
	SourceKey string `json:"src,omitempty"`
}

// listenSyncSource 是 lb2lfm 按来源分组时的一组。
type listenSyncSource struct {
	Key      string `json:"key"`
	Name     string `json:"name"`
	Count    int    `json:"count"`
	Selected bool   `json:"selected"`
}

// listenSyncSourceOf:ListenBrainz 上一条收听的来源。fromOther = 它本来就是从 Last.fm 来的,或 Lyrimuse 自己交的(本机的收听
// 实时交 Last.fm、补交本机记录管没交上的;iPhone 那份是桥接从 Last.fm 转来的),两个方向都不搬它。
func listenSyncSourceOf(l syncListen) (key, name string, fromOther bool) {
	client := strings.ToLower(strings.TrimSpace(l.Client))
	switch {
	case strings.EqualFold(strings.TrimSpace(l.SyncedFrom), "lastfm"):
		return "", "", true
	case client == clientName || client == "applemusic-nowplaying":
		return "", "", true
	case strings.HasPrefix(client, "listenbrainz lastfm importer"):
		return "", "", true
	case listenSyncEndTimeListen(l):
		return "spotify", "Spotify", false
	case client == "":
		return "unknown", "", false
	}
	return client, strings.TrimSpace(l.Client), false
}

// listenSyncEndTimeListen:按播完时刻记的收听。ListenBrainz 网站的 Spotify 导入器拿 Spotify 的 played_at 当 listened_at,
// submission_client 写 "listenbrainz"。
func listenSyncEndTimeListen(l syncListen) bool {
	client := strings.ToLower(strings.TrimSpace(l.Client))
	if client == clientName || client == "applemusic-nowplaying" {
		return false
	}
	return client == "listenbrainz" || strings.Contains(strings.ToLower(l.Service), "spotify")
}

// listenSyncEndShiftReach:ListenBrainz → Last.fm 时 Last.fm 要往前多读多远(秒),让窗口起点之后播完的每一首按曲长偏移都找得到
// 它在 Last.fm 上的开始时刻:读到的按播完时刻记的收听里最长那首的时长加暂停容差,至少 listenSyncEndShiftLookback,
// 至多 listenSyncEndShiftMaxLookback。
func listenSyncEndShiftReach(lb []syncListen, since int64) int64 {
	reach := int64(listenSyncEndShiftLookback)
	for _, l := range lb {
		if l.UTS < since || !listenSyncEndTimeListen(l) || l.DurationMs <= 0 {
			continue
		}
		reach = max(reach, (l.DurationMs+500)/1000+listenSyncEndShiftPause)
	}
	return min(reach, listenSyncEndShiftMaxLookback)
}

// listenSyncSameTitle:曲名族相同(songFamilyTitle,空的不算)。listenSyncClaim 先严那一轮用。
func listenSyncSameTitle(a, b syncListen) bool {
	ta := songFamilyTitle(a.Title)
	return ta != "" && ta == songFamilyTitle(b.Title)
}

// listenSyncSameFamily:歌手族或曲名族相同。歌手按 artistMergeNameKeyCached(合唱取首位、已知别名、繁简、大小写、全半角、
// 变音),曲名按 songFamilyTitle(剥目录噪音副题后的 normLoose):跟 App 侧 PlayCountFold.familyKey 同一口径的引擎实现,
// 只读本机缓存、不联网。
func listenSyncSameFamily(a, b syncListen) bool {
	if ta, tb := songFamilyTitle(a.Title), songFamilyTitle(b.Title); ta != "" && ta == tb {
		return true
	}
	aa, ab := artistMergeNameKeyCached(a.Artist), artistMergeNameKeyCached(b.Artist)
	return aa != "" && aa == ab
}

// listenSyncExclusions:读两边之前就知道不该搬的收听时刻。
type listenSyncExclusions struct {
	// own:Lyrimuse 自己交过两边的(lfm2lb 用):桥接转过的、本机镜像过的、本机交 Last.fm 收下的。
	own map[int64]bool
	// inFlight:还排在待重发队列、留档、隔离核对里的。
	inFlight map[int64]bool
	// ledger:防回流台账里记着的时刻(任一方向)。
	ledger map[int64]bool
}

// listenSyncPlanInput 是 planListenSync 的输入。From 是要搬的那一边,To 是对面;ToReadable 为假时(lb2lfm 读不了 Last.fm)
// 不比对,按来源分组。
type listenSyncPlanInput struct {
	Dir        string
	From, To   []syncListen
	ToReadable bool
	Excl       listenSyncExclusions
	Now        time.Time
	// Since:只看不早于它的收听(unix 秒),0 = 不限。
	Since int64
	// MaxAge:对面只收这么久以内的(lb2lfm 为 backfillMaxAge),0 = 不限。更早的只数进 TooOld。
	MaxAge time.Duration
}

// listenSyncPlan 是判重的结果。Send 按时刻升序;SourceGrouped 时 Send 是全部候选,真跑前再按勾选的来源筛。Sources 是 lb2lfm 时
// Send 按来源分的组(不分组时也给,界面按组键查来源的显示名)。
type listenSyncPlan struct {
	Send         []syncListen
	Matched      int
	MatchedExact int
	MatchedNear  int
	// MatchedNearArtistOnly:近邻档里曲名族不同、只靠歌手同族配上的(可能是专辑连播的相邻两首),日志和回放里看误配用。
	MatchedNearArtistOnly int
	MatchedEnd            int
	Excluded              int
	InFlight              int
	Recent                int
	TooOld                int
	// Undated:lfm2lb 时早于 ListenBrainz 收的最早时刻(lbMinListenedAt)、不搬的。
	Undated       int
	SourceGrouped bool
	Sources       []listenSyncSource
}

// planListenSync 判重。纯函数:不读盘、不联网。
func planListenSync(in listenSyncPlanInput) listenSyncPlan {
	var plan listenSyncPlan
	settleBefore := in.Now.Add(-listenSyncSettle).Unix()
	var cutoff int64
	if in.MaxAge > 0 {
		cutoff = in.Now.Add(-in.MaxAge).Unix()
	}
	seen := map[int64]bool{}
	var cands []syncListen
	for _, l := range in.From {
		if l.UTS <= 0 || (in.Since > 0 && l.UTS < in.Since) || seen[l.UTS] {
			continue
		}
		seen[l.UTS] = true
		if in.Dir == listenSyncLFMToLB && l.UTS < lbMinListenedAt {
			plan.Undated++
			continue
		}
		if l.UTS > settleBefore {
			plan.Recent++
			continue
		}
		if in.Excl.inFlight[l.UTS] {
			plan.InFlight++
			continue
		}
		if in.Excl.own[l.UTS] || in.Excl.ledger[l.UTS] {
			plan.Excluded++
			continue
		}
		if in.Dir == listenSyncLBToLFM {
			key, _, fromOther := listenSyncSourceOf(l)
			if fromOther {
				plan.Excluded++
				continue
			}
			l.SourceKey = key
		}
		cands = append(cands, l)
	}
	sort.Slice(cands, func(i, j int) bool { return cands[i].UTS < cands[j].UTS })

	left := cands
	if in.ToReadable {
		left = listenSyncClaim(in.Dir, cands, in.To, &plan)
	}
	for _, l := range left {
		if cutoff > 0 && l.UTS < cutoff {
			plan.TooOld++
			continue
		}
		plan.Send = append(plan.Send, l)
	}
	if in.Dir == listenSyncLBToLFM {
		plan.SourceGrouped = !in.ToReadable
		plan.Sources = listenSyncGroupSources(plan.Send)
	}
	return plan
}

// listenSyncClaim 拿对面的收听一对一认领候选,按档先后:先只认曲名同族的同一秒、曲长偏移、±listenSyncSlack 秒,再放宽成
// 同一秒(不看名字)、曲长偏移同族、±listenSyncSlack 秒同族。同一档里候选按时刻升序各取离得最近的那条。交回没被认领的候选(顺序不变)。
//
// 先严后宽:按播完时刻记的收听(Spotify 经 ListenBrainz 网站导入)跟对面按开始时刻记的那份差一首歌的时长,连播时它正好落在对面
// **下一首**的开始时刻上;同一秒档不看名字,先跑就把每一首错配给下一首,连播段最后那首配不上、被当成只在一边交过去(写进
// Last.fm 的删不掉)。曲名同族的几档先跑,这一首先按曲长偏移配到它自己。
func listenSyncClaim(dir string, cands, to []syncListen, plan *listenSyncPlan) []syncListen {
	others := append([]syncListen(nil), to...)
	sort.Slice(others, func(i, j int) bool { return others[i].UTS < others[j].UTS })
	claimed := make([]bool, len(others))
	matched := make([]bool, len(cands))
	// lowerBound:others 里第一条 UTS ≥ t 的下标。
	lowerBound := func(t int64) int {
		return sort.Search(len(others), func(i int) bool { return others[i].UTS >= t })
	}
	type tier struct {
		counter *int
		pick    func(c syncListen) int
	}
	// strict:只认曲名同族(listenSyncSameTitle);否则同一秒不看名字、另两档歌手或曲名同族(listenSyncSameFamily)。
	strict := false
	related := func(a, b syncListen) bool {
		if strict {
			return listenSyncSameTitle(a, b)
		}
		return listenSyncSameFamily(a, b)
	}
	exact := func(c syncListen) int {
		for i := lowerBound(c.UTS); i < len(others) && others[i].UTS == c.UTS; i++ {
			if !claimed[i] && (!strict || listenSyncSameTitle(c, others[i])) {
				return i
			}
		}
		return -1
	}
	near := func(c syncListen) int {
		best, bestD := -1, int64(0)
		for i := lowerBound(c.UTS - listenSyncSlack); i < len(others) && others[i].UTS <= c.UTS+listenSyncSlack; i++ {
			if claimed[i] || !related(c, others[i]) {
				continue
			}
			if d := absInt64(others[i].UTS - c.UTS); best < 0 || d < bestD {
				best, bestD = i, d
			}
		}
		return best
	}
	// 曲长偏移:按播完时刻记的那一方晚一首歌的时长。lb2lfm 时它是候选(ListenBrainz),lfm2lb 时它是对面。曲名同族那一轮
	// 推回的开始时刻可以比对面晚到 listenSyncEndShiftPause(中途暂停过),放宽那一轮只认 ±listenSyncSlack。
	endShift := func(c syncListen) int {
		earlier := int64(listenSyncSlack)
		if strict {
			earlier = listenSyncEndShiftPause
		}
		best, bestD := -1, int64(0)
		if dir == listenSyncLBToLFM {
			if !listenSyncEndTimeListen(c) || c.DurationMs <= 0 {
				return -1
			}
			start := c.UTS - (c.DurationMs+500)/1000
			for i := lowerBound(start - earlier); i < len(others) && others[i].UTS <= start+listenSyncSlack; i++ {
				if claimed[i] || !related(c, others[i]) {
					continue
				}
				if d := absInt64(others[i].UTS - start); best < 0 || d < bestD {
					best, bestD = i, d
				}
			}
			return best
		}
		for i := lowerBound(c.UTS); i < len(others); i++ {
			o := others[i]
			if o.UTS-c.UTS > 24*60*60 {
				break
			}
			if claimed[i] || !listenSyncEndTimeListen(o) || o.DurationMs <= 0 || !related(c, o) {
				continue
			}
			// 对面按播完时刻推回的开始时刻比候选晚(暂停过)最多 earlier 秒,早最多 listenSyncSlack 秒。
			shift := o.UTS - (o.DurationMs+500)/1000 - c.UTS
			d := absInt64(shift)
			if shift >= -listenSyncSlack && shift <= earlier && (best < 0 || d < bestD) {
				best, bestD = i, d
			}
		}
		return best
	}
	tiers := []tier{{&plan.MatchedExact, exact}, {&plan.MatchedEnd, endShift}, {&plan.MatchedNear, near}}
	for pass := range 2 {
		strict = pass == 0
		for _, t := range tiers {
			for ci, c := range cands {
				if matched[ci] {
					continue
				}
				if i := t.pick(c); i >= 0 {
					claimed[i], matched[ci] = true, true
					*t.counter++
					plan.Matched++
					if t.counter == &plan.MatchedNear && c.UTS != others[i].UTS && songFamilyTitle(c.Title) != songFamilyTitle(others[i].Title) {
						plan.MatchedNearArtistOnly++
					}
				}
			}
		}
	}
	var left []syncListen
	for ci, c := range cands {
		if !matched[ci] {
			left = append(left, c)
		}
	}
	return left
}

func absInt64(v int64) int64 {
	if v < 0 {
		return -v
	}
	return v
}

// listenSyncGroupSources 按来源分组计数,条数多的在前,同数按组键。
func listenSyncGroupSources(send []syncListen) []listenSyncSource {
	idx := map[string]int{}
	var out []listenSyncSource
	for _, l := range send {
		i, ok := idx[l.SourceKey]
		if !ok {
			_, name, _ := listenSyncSourceOf(l)
			i = len(out)
			idx[l.SourceKey] = i
			out = append(out, listenSyncSource{Key: l.SourceKey, Name: name})
		}
		out[i].Count++
	}
	sort.SliceStable(out, func(i, j int) bool {
		if out[i].Count != out[j].Count {
			return out[i].Count > out[j].Count
		}
		return out[i].Key < out[j].Key
	})
	return out
}

// listenSyncSelectSources 只留勾选了的来源(selected 是组键),并标出 sources 里哪几组勾着。
func listenSyncSelectSources(send []syncListen, sources []listenSyncSource, selected map[string]bool) ([]syncListen, []listenSyncSource) {
	var out []syncListen
	for _, l := range send {
		if selected[l.SourceKey] {
			out = append(out, l)
		}
	}
	marked := make([]listenSyncSource, len(sources))
	for i, s := range sources {
		s.Selected = selected[s.Key]
		marked[i] = s
	}
	return out, marked
}

// ---- 防回流台账(lyrimuse-listen-sync.json)----

// listenSyncLedgerEntry 是同步出去的一条。Result 为空 = 对面收下;"unknown" = 发出去没拿到回执(不重发);"rejected" = 被拒收。
type listenSyncLedgerEntry struct {
	Dir    string `json:"dir"`
	UTS    int64  `json:"uts"`
	Artist string `json:"artist"`
	Title  string `json:"title"`
	At     int64  `json:"at"`
	Result string `json:"result,omitempty"`
}

// listenSyncRun 是某个方向最近一次真跑的结果,给界面和自动同步看。
type listenSyncRun struct {
	At       int64  `json:"at"`
	Sent     int    `json:"sent"`
	Accepted int    `json:"accepted"`
	Error    string `json:"error,omitempty"`
}

// listenSyncAutoRun 是某个方向最近一轮自动同步(sync-listens -auto)的结果,含没跑成的:Blocked 是停手原因,Error 是中断原因。
// App 读它判下一轮什么时候到、在那一行和侧栏写原因(Core ListenSyncAutoRun,字段两边一致)。
type listenSyncAutoRun struct {
	At       int64  `json:"at"`
	Sent     int    `json:"sent"`
	Accepted int    `json:"accepted"`
	Rejected int    `json:"rejected,omitempty"`
	Unknown  int    `json:"unknown,omitempty"`
	Blocked  string `json:"blocked,omitempty"`
	Error    string `json:"error,omitempty"`
	// Covered:最近一轮把窗口看完了的时刻(没停手、没中断),下一轮的窗口从它往前看;停手、中断的那一轮沿用上一轮的。
	// 早先的台账没有这一项,按 At 算。
	Covered int64 `json:"covered,omitempty"`
}

type listenSyncLedger struct {
	Entries []listenSyncLedgerEntry      `json:"entries"`
	Runs    map[string]listenSyncRun     `json:"runs,omitempty"`
	Auto    map[string]listenSyncAutoRun `json:"auto,omitempty"`
}

var (
	listenSyncLedgerPath string
	listenSyncLedgerMu   sync.Mutex
)

func loadListenSyncLedgerLocked() listenSyncLedger {
	var led listenSyncLedger
	if listenSyncLedgerPath == "" {
		return led
	}
	data, err := os.ReadFile(listenSyncLedgerPath)
	if err != nil {
		if !errors.Is(err, os.ErrNotExist) {
			noteFileErr("read", listenSyncLedgerPath, err)
		}
		return led
	}
	if err := json.Unmarshal(data, &led); err != nil {
		noteFileErr("decode", listenSyncLedgerPath, err)
	}
	return led
}

// listenSyncLedgerTimes:台账里还在保留期内的收听时刻。
func listenSyncLedgerTimes(now time.Time) map[int64]bool {
	listenSyncLedgerMu.Lock()
	led := loadListenSyncLedgerLocked()
	listenSyncLedgerMu.Unlock()
	keep := now.Add(-listenSyncLedgerKeep).Unix()
	out := map[int64]bool{}
	for _, e := range led.Entries {
		if e.At >= keep {
			out[e.UTS] = true
		}
	}
	return out
}

// recordListenSync 把这几条并进台账、顺手剪掉超过保留期的。先写盘再算数:写不进时调用方停手。
func recordListenSync(now time.Time, entries []listenSyncLedgerEntry) error {
	if listenSyncLedgerPath == "" || len(entries) == 0 {
		return nil
	}
	listenSyncLedgerMu.Lock()
	defer listenSyncLedgerMu.Unlock()
	unlock := exclusiveFileLock(listenSyncLedgerPath)
	defer unlock()
	led := loadListenSyncLedgerLocked()
	keep := now.Add(-listenSyncLedgerKeep).Unix()
	kept := led.Entries[:0]
	for _, e := range led.Entries {
		if e.At >= keep {
			kept = append(kept, e)
		}
	}
	led.Entries = append(kept, entries...)
	return writeListenSyncLedgerLocked(led)
}

// noteListenSyncRun 记下这个方向最近一次真跑的结果。
func noteListenSyncRun(dir string, run listenSyncRun) {
	if listenSyncLedgerPath == "" {
		return
	}
	listenSyncLedgerMu.Lock()
	defer listenSyncLedgerMu.Unlock()
	unlock := exclusiveFileLock(listenSyncLedgerPath)
	defer unlock()
	led := loadListenSyncLedgerLocked()
	if led.Runs == nil {
		led.Runs = map[string]listenSyncRun{}
	}
	led.Runs[dir] = run
	_ = writeListenSyncLedgerLocked(led)
}

// noteListenSyncAutoRun 记下这个方向这一轮自动同步的结果。
func noteListenSyncAutoRun(dir string, run listenSyncAutoRun) {
	if listenSyncLedgerPath == "" {
		return
	}
	listenSyncLedgerMu.Lock()
	defer listenSyncLedgerMu.Unlock()
	unlock := exclusiveFileLock(listenSyncLedgerPath)
	defer unlock()
	led := loadListenSyncLedgerLocked()
	if led.Auto == nil {
		led.Auto = map[string]listenSyncAutoRun{}
	}
	led.Auto[dir] = run
	_ = writeListenSyncLedgerLocked(led)
}

// listenSyncLastRuns:这个方向最近一轮自动同步、最近一次手动真跑的时刻(unix 秒,没有为 0)。
func listenSyncLastRuns(dir string) (auto, manual int64) {
	auto, _, manual = listenSyncLastRunsCovered(dir)
	return auto, manual
}

// listenSyncLastRunsCovered:同 listenSyncLastRuns,另带最近一轮把窗口看完了的时刻(listenSyncAutoRun.Covered)。
func listenSyncLastRunsCovered(dir string) (auto, covered, manual int64) {
	listenSyncLedgerMu.Lock()
	led := loadListenSyncLedgerLocked()
	listenSyncLedgerMu.Unlock()
	run := led.Auto[dir]
	covered = run.Covered
	if covered == 0 {
		covered = run.At
	}
	return run.At, covered, led.Runs[dir].At
}

func writeListenSyncLedgerLocked(led listenSyncLedger) error {
	data, err := json.Marshal(led)
	if err != nil {
		return err
	}
	return writeFileAtomic(listenSyncLedgerPath, data)
}

func listenSyncLedgerEntries(dir string, items []syncListen, result string, now time.Time) []listenSyncLedgerEntry {
	out := make([]listenSyncLedgerEntry, 0, len(items))
	for _, l := range items {
		out = append(out, listenSyncLedgerEntry{Dir: dir, UTS: l.UTS, Artist: l.Artist, Title: l.Title, At: now.Unix(), Result: result})
	}
	return out
}

// ---- 进度文件(lyrimuse-listen-sync-progress.json,App 轮询)----

var listenSyncProgressPath string

type listenSyncProgress struct {
	Dir   string `json:"dir"`
	Total int    `json:"total"`
	Done  int    `json:"done"`
	// Phase:lbBackfillPhaseRead = 从文件导入时还在读 ListenBrainz 已有的收听,Done 是读到的条数、Total 为 0;
	// lbBackfillPhaseLookup = 往 ListenBrainz 交之前在查匹配条目,这一批要查 LookupTotal 首、查完 LookupDone 首;空 = 在交。
	Phase       string `json:"phase,omitempty"`
	LookupDone  int    `json:"lookupDone,omitempty"`
	LookupTotal int    `json:"lookupTotal,omitempty"`
}

func writeListenSyncProgress(dir string, total, done int) {
	writeListenSyncProgressState(listenSyncProgress{Dir: dir, Total: total, Done: min(done, total)})
}

func writeListenSyncLookupProgress(dir string, total, done, lookupDone, lookupTotal int) {
	writeListenSyncProgressState(listenSyncProgress{Dir: dir, Total: total, Done: min(done, total), Phase: lbBackfillPhaseLookup,
		LookupDone: lookupDone, LookupTotal: lookupTotal})
}

func writeListenSyncProgressState(p listenSyncProgress) {
	if listenSyncProgressPath == "" {
		return
	}
	b, err := json.Marshal(p)
	if err != nil {
		return
	}
	_ = writeFileAtomic(listenSyncProgressPath, b)
}

func clearListenSyncProgress() {
	if listenSyncProgressPath == "" {
		return
	}
	if err := os.Remove(listenSyncProgressPath); err != nil && !errors.Is(err, os.ErrNotExist) {
		noteFileErr("remove", listenSyncProgressPath, err)
	}
}
