package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	neturl "net/url"
	"os"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Last.fm 历史回填 —— 把本地收听日志(listenlog.go)里还没提交过的收听补到 Last.fm。
//
// ## 这个功能能做到什么、做不到什么
//
// 做得到:用户先用了一阵 Lyrimuse、之后才连 Last.fm(或中途断开又重连)的那段空窗,
// 只要是**本地日志开始记录之后**的收听,都能补上。连着账号时当场打卡失败的,由常驻进程自己重发(lfmretry.go),
// 不在这里:排在重发队列里的、还隔离着的都不进清单。
//
// 做不到两件事,都必须如实告诉用户,不能含糊:
//
//  1. **本功能上线之前的收听补不回来** —— 那时候一次收听只流向 Last.fm / ListenBrainz /
//     网页中继三个都需要账号的地方,没连账号就等于没落盘。数据不存在,不是"存了没发"。
//  2. **Last.fm 只接受约两周内的时间戳**。更老的会被服务端 ignore。 这一条的依据是
//     社区口径,**本仓库内没有实证**:原文引的是 lastfm.go call() 里的一句注释,而那句
//     已删——它对**活路径**不成立(当场提交不可能超窗),是从回填场景抄过去的
//     猜测。删掉不影响回填侧这条限制本身,但要调 backfillMaxAge 的人得自己实测,别再顺着
//     那条引用找依据。所以回填的有效
//     窗口是最近两周,不是"整份历史"。超窗的条目会被标记成 skippedTooOld,不会反复重试,
//     UI 上单独报数,不混进"已补"里假装成功。
//
// ## 为什么这里的每个决定都偏向"宁可少补一条"
//
// scrobble 一旦落进 Last.fm 就**基本删不掉**(只能在网页上一条一条手动删)。所以一次
// 重复提交等于永久污染用户的听歌历史。下面所有"失败怎么办"的选择一律取保守分支:
// 超时不重发、限流直接中止、未知的 ignore 码按未接受处理、拿不到回执的条目进隔离区。
const (
	// track.scrobble 官方上限:一次最多 50 条。
	backfillBatchSize = 50
	// Last.fm 接受的最大回溯时长。官方文档没给确切数字,社区与本仓库既有注释一致指向
	// 两周;取 13 天留一天余量,宁可少补也不要发出去被静默忽略、还占掉一次尝试。
	backfillMaxAge = 13 * 24 * time.Hour
	// 单批请求超时。超时**不重发**(见文件头),所以给得比常规调用宽松些。
	backfillRequestTimeout = 30 * time.Second
)

// backfillBatchPause:批间隔。官方 TOS 明确警告"持续每秒多次调用可能导致账号被停用",这里给足余量。
// 变量只为单测能调成 0。
var backfillBatchPause = 2 * time.Second

// backfillProgressPath:真补交时进度写在这里(App 跑补交期间轮询它显示在查匹配条目还是在交、到哪了),跑完删掉。空 = 不写。
// 见 12 章决策 66。
var backfillProgressPath string

// backfillProgress 是写给 App 的进度,字段同 ListenBrainz 补交那份(lbBackfillProgress)。
type backfillProgress struct {
	Total int `json:"total"`
	// Done:已有着落的条数:Last.fm 收下、拒收、进了隔离的,以及发送前发现已经不用再交的。每交完一批、每跳过一段就更新。
	Done int `json:"done"`
	// Phase:backfillPhaseLookup = 交这一批之前在取写法、要问 Last.fm 编目(智能 / 自定义档下还没判过的那几首),这一批要查
	// LookupTotal 首、查完 LookupDone 首;空 = 在交。
	Phase       string `json:"phase,omitempty"`
	LookupDone  int    `json:"lookupDone,omitempty"`
	LookupTotal int    `json:"lookupTotal,omitempty"`
}

// backfillPhaseLookup:进度文件里「在查匹配条目」那一步,跟 App 的 ListenBrainzBackfillRunning.lookupPhase、ListenBrainz 补交的
// lbBackfillPhaseLookup 同一个值,三处同步改。
const backfillPhaseLookup = "lookup"

var backfillProgressState struct {
	mu sync.Mutex
	p  backfillProgress
}

// resetBackfillProgress 开始一趟补交:从 0 / total 写起。
func resetBackfillProgress(total int) {
	backfillProgressState.mu.Lock()
	defer backfillProgressState.mu.Unlock()
	backfillProgressState.p = backfillProgress{Total: total}
	writeBackfillProgressLocked()
}

func advanceBackfillProgress(n int) {
	if n <= 0 {
		return
	}
	backfillProgressState.mu.Lock()
	defer backfillProgressState.mu.Unlock()
	backfillProgressState.p.Done = min(backfillProgressState.p.Done+n, backfillProgressState.p.Total)
	writeBackfillProgressLocked()
}

// setBackfillLookupProgress:total > 0 时报在查匹配条目、查完 done 首;total == 0 时回到在交。Done 不动。
func setBackfillLookupProgress(done, total int) {
	backfillProgressState.mu.Lock()
	defer backfillProgressState.mu.Unlock()
	p := &backfillProgressState.p
	p.Phase, p.LookupDone, p.LookupTotal = "", 0, 0
	if total > 0 {
		p.Phase, p.LookupDone, p.LookupTotal = backfillPhaseLookup, min(done, total), total
	}
	writeBackfillProgressLocked()
}

// backfillLookupReporter:这一批交之前取写法时要联网问编目的有几首(lastfmCatalogPending,同一首只算第一次出现)。有的话先报
// 在查(0 / 要查的首数),交回给 scrobbleBatchReporting 的回调:每取完一首,是要查的那几首之一就报查完几首,查完最后一首
// 回到在交。都判过的不报,回调什么都不做。
func backfillLookupReporter(ctx context.Context, c *lastfmCatalogMatcher, batch []listenLogLine) func() {
	lookup := make([]bool, len(batch))
	seen := map[string]bool{}
	total := 0
	for i, l := range batch {
		k := l.AR + "\n" + l.TI
		if seen[k] {
			continue
		}
		seen[k] = true
		if lastfmCatalogPending(ctx, c, l.AR, l.TI, l.DUR) {
			lookup[i] = true
			total++
		}
	}
	if total == 0 {
		return func() {}
	}
	setBackfillLookupProgress(0, total)
	next, done := 0, 0
	return func() {
		if next < len(lookup) && lookup[next] {
			done++
			if done < total {
				setBackfillLookupProgress(done, total)
			} else {
				setBackfillLookupProgress(0, 0)
			}
		}
		next++
	}
}

func writeBackfillProgressLocked() {
	if backfillProgressPath == "" {
		return
	}
	b, err := json.Marshal(backfillProgressState.p)
	if err != nil {
		return
	}
	_ = writeFileAtomic(backfillProgressPath, b)
}

func clearBackfillProgress() {
	if backfillProgressPath != "" {
		_ = os.Remove(backfillProgressPath)
	}
}

// backfillItem 是待补清单里的一条,给"未连接"那一栏按歌名列出来用。
//
// 只在 dry-run 时填充:真跑那次的返回值是给"已补 N 条"用的,没必要再把整份清单
// 序列化一遍。
type backfillItem struct {
	UTS    int64   `json:"uts"`
	Artist string  `json:"artist"`
	Title  string  `json:"title"`
	Album  string  `json:"album,omitempty"`
	Dur    float64 `json:"dur,omitempty"`
}

// backfillOutcome 是一次回填的结果,给 UI 用。
type backfillOutcome struct {
	// 待补清单(仅 dry-run 填)。按 uts **降序** —— 界面上最近听的排最前面才顺。
	Items []backfillItem `json:"items,omitempty"`
	// 日志里够格补的总条数(已排除已提交过的、超窗的)。
	Eligible int `json:"eligible"`
	// 服务端确认接受的条数。
	Accepted int `json:"accepted"`
	// 服务端明确忽略的条数(带 ignoredCode)。
	Ignored int `json:"ignored"`
	// 超过 Last.fm 回溯窗口、根本没发的条数。
	SkippedTooOld int `json:"skippedTooOld"`
	// 发出去了但拿不到回执的条数 —— **既不算成功也不算失败**,这里不再交;常驻进程隔离够久后去 Last.fm 核对
	// (reconcileQuarantined)。
	Quarantined int `json:"quarantined"`
	// 中止原因(限流/服务不可用/凭据失效)。空 = 跑完了。
	AbortedReason string `json:"abortedReason,omitempty"`
	// 当前账号名下核对不了的隔离收听条数(只读请求每把 key 都被拒,unverifiableQuarantined),只在空跑时填。
	// App 据此在 Last.fm 页给一行「补交」(backfill-lastfm -unverifiable)。
	Unverifiable int `json:"unverifiable"`
	// -unverifiable 途中只读接口恢复了、没放出来交的条数:照旧隔离,留给常驻进程核对(runBackfillUnverifiable)。
	LeftToCheck int `json:"leftToCheck"`
}

// pendingBackfillListens 折叠日志,返回"还没提交过、且在回溯窗口内"的收听,按 uts 升序。排在常驻进程 Last.fm
// 重发队列里的不算(那边会交,两边都交就重复了);别的账号镜像失败留下的不算(user 是此刻连着的账号,没连为空)。
//
// 折叠规则见 foldListenLog。
//
// 官方指南:"Scrobbles should be sent in order, therefore cached scrobbles should be sent
// before new scrobbles." —— 所以按 uts 升序,不是随便什么顺序。
func pendingBackfillListens(now time.Time, user string) (pending []listenLogLine, tooOld int) {
	f := foldListenLog(readListenLog())
	queued := map[int64]bool{}
	for _, ts := range lfmRetryQueuedTimestamps() {
		queued[ts] = true
	}
	cutoff := now.Add(-backfillMaxAge).Unix()
	for uts, l := range f.listens {
		// 隔离:发出去了但没拿到回执。**跟已提交一样排除**,不在这里重发 —— 常驻进程核对过、确认没有的才解除并
		// 排进重发队列(见 markQuarantined、reconcileQuarantined)。
		if _, q := f.quarantined[uts]; q {
			continue
		}
		switch backfillWanted(f, l, user, cutoff, queued) {
		case backfillWant:
			pending = append(pending, l)
		case backfillTooOld:
			tooOld++
		}
	}
	sort.Slice(pending, func(i, j int) bool { return pending[i].UTS < pending[j].UTS })
	return pending, tooOld
}

type backfillWantVerdict int

const (
	backfillSkip backfillWantVerdict = iota
	backfillWant
	backfillTooOld
)

// backfillWanted:这条收听此刻该不该补交(不看隔离,隔离由调用方各自判)。pendingBackfillListens 和
// releaseUnverifiableBatch 共用,两处口径必须一致。queued 是常驻进程重发队列里的时间戳。
func backfillWanted(f listenLogFold, l listenLogLine, user string, cutoff int64, queued map[int64]bool) backfillWantVerdict {
	if f.submitted[l.UTS] || queued[l.UTS] || f.lfmDismissed[l.UTS] {
		return backfillSkip
	}
	if l.U != "" && !strings.EqualFold(l.U, user) {
		return backfillSkip
	}
	// 本地复核一遍"算不算一次收听"—— 不信任日志一定干净(可能被手工编辑过,或是
	// 旧版本写下的)。
	// 短曲目按**当前**开关判(tooShortForLastfm):开关开着时写下的短曲目记录,关掉后再
	// 回填会被这里筛掉——回填是把"现在也算收听"的记录补上去,不是复刻当时的口径。
	if tooShortForLastfm(l.DUR) {
		return backfillSkip
	}
	if l.UTS < cutoff {
		return backfillTooOld
	}
	return backfillWant
}

// listenLogFold 是收听日志按行折叠后的样子(读侧唯一权威,pendingBackfillListens / quarantinedBackfillListens 共用)。
type listenLogFold struct {
	listens   map[int64]listenLogLine
	submitted map[int64]bool // 有 "s" 回执,或记录时就镜像过(M=1)
	// 还隔离着的 → 那一行隔离的写盘时刻。"q" 记上,之后的 "r"(核对过 Last.fm 上确实没有)解除。
	quarantined map[int64]int64
	// 还隔离着的 → 隔离那一行记的账号("q" 行的 U;老版本写的行没有,为空)。
	quarantinedBy map[int64]string
	// lbDone:ListenBrainz 已有的("b" 行,或 "l" 行带 B=1);lbRejected:ListenBrainz 拒收过的("bx" 行);lbNotDue:没到
	// ListenBrainz 自己的提交时点的("bn" 行)。只给 backfill-listenbrainz 用。
	lbDone     map[int64]bool
	lbRejected map[int64]bool
	lbNotDue   map[int64]bool
	// lfmDismissed / lbDismissed:用户在 Last.fm / ListenBrainz 的待补清单里删掉的("sd" / "bd" 行),只挡那一边。
	lfmDismissed map[int64]bool
	lbDismissed  map[int64]bool
}

func foldListenLog(lines []listenLogLine) listenLogFold {
	// plain:这个 uts 记过不带 M 的 "l" 行;onlyM:submitted 只是 M=1 行带来的(没有 "s" 回执)。
	plain, onlyM := map[int64]bool{}, map[int64]bool{}
	f := listenLogFold{
		listens:       make(map[int64]listenLogLine, len(lines)),
		submitted:     make(map[int64]bool, len(lines)),
		quarantined:   map[int64]int64{},
		quarantinedBy: map[int64]string{},
		lbDone:        map[int64]bool{},
		lbRejected:    map[int64]bool{},
		lbNotDue:      map[int64]bool{},
		lfmDismissed:  map[int64]bool{},
		lbDismissed:   map[int64]bool{},
	}
	for _, l := range lines {
		if l.UTS <= 0 {
			continue
		}
		switch l.T {
		case "l":
			if l.TI == "" {
				continue
			}
			if l.B == 1 {
				f.lbDone[l.UTS] = true
			}
			// 同一次收听可能有两行:ListenBrainz 那一路记的 M=1 行,和给 Last.fm 兜底的不带 M 的行(没连 Last.fm、镜像失败
			// 留痕),先后都有可能。不带 M 的为准:它说明 Last.fm 那一路还要补;M=1 行只在没有不带 M 的行时算「Last.fm 不用补」。
			if l.M == 1 {
				if plain[l.UTS] {
					continue
				}
				f.listens[l.UTS] = l
				if !f.submitted[l.UTS] {
					f.submitted[l.UTS], onlyM[l.UTS] = true, true
				}
				continue
			}
			if prev, ok := f.listens[l.UTS]; ok && l.P == "" {
				l.P = prev.P
			}
			f.listens[l.UTS] = l
			plain[l.UTS] = true
			if onlyM[l.UTS] {
				delete(f.submitted, l.UTS)
				delete(onlyM, l.UTS)
			}
		case "s":
			f.submitted[l.UTS] = true
			delete(onlyM, l.UTS)
		case "q":
			f.quarantined[l.UTS] = l.AT
			f.quarantinedBy[l.UTS] = l.U
		case "r":
			delete(f.quarantined, l.UTS)
			delete(f.quarantinedBy, l.UTS)
		case "b":
			f.lbDone[l.UTS] = true
		case "bx":
			f.lbRejected[l.UTS] = true
		case "bn":
			f.lbNotDue[l.UTS] = true
		case lbNotDueRevoked:
			delete(f.lbNotDue, l.UTS)
		case listenDismissLastfm:
			f.lfmDismissed[l.UTS] = true
		case listenDismissListenBrainz:
			f.lbDismissed[l.UTS] = true
		}
	}
	return f
}

// markBackfilled 追加一条回执行。**先写盘再算成功** —— 写不进去就当没提交过,
// 下次会重来(重复提交一条 vs 永久漏掉一条,前者更糟,所以这里必须先落盘)。
//
// 顺序上它必须在**收到服务端确认之后**调用:提前写等于把"发出去了"当成"接受了",
// 而超时那条路径恰恰是发出去了但不知道结果。
func markBackfilled(uts int64) {
	_ = markBackfilledChecked(uts) // 失败已经记过日志;要按失败停手的调用方用 markBackfilledChecked
}

// markBackfilledChecked 同 markBackfilled,交回写盘错误。补提交用:服务端已经收下、回执却写不进去时必须停手 ——
// 接着发的每一批都会在下次补提交时再交一遍,重复的删不掉。
func markBackfilledChecked(uts int64) error {
	return appendListenLogLine(listenLogLine{
		T: "s", V: listenLogSchemaVersion, UTS: uts, AT: time.Now().Unix(),
	})
}

// scrobbleBatchResult 是一批的服务端回执,按 timestamp 索引。
type scrobbleBatchResult struct {
	accepted map[int64]bool
	ignored  map[int64]string // uts -> ignoredMessage
	codes    map[int64]string // uts -> ignoredMessage 的 code(被忽略的才有)
}

// scrobbleBatch 批量提交一批收听。
//
// 回执解析是这里最容易出错的地方,三个坑:
//
//  1. **join key 只能用回执里回显的 timestamp**。artist/track 可能被 Last.fm "corrected"
//     改写(回执里就带 corrected 标记),拿它们比对会漏判;而官方从未承诺 <scrobble> 的
//     顺序等于请求里的下标顺序,所以也不能按位置对应。推论:**同一批内绝不能放两条相同
//     的 timestamp**,否则回执无法区分 —— 上游 pendingBackfillListens 按 uts 去重保证了这点。
//  2. **单条时 scrobble 是对象、多条时是数组**。Last.fm 的 JSON 就是这么不一致,必须两种
//     都能解。
//  3. **未知的 ignoredCode 一律按"未接受"处理**。官方明写"We may add additional ignored
//     codes in the future" —— 把没见过的码当成功是自造漏洞。
func (s *lastfmScrobbler) scrobbleBatch(ctx context.Context, items []listenLogLine) (*scrobbleBatchResult, error) {
	return s.scrobbleBatchReporting(ctx, items, func() {})
}

// scrobbleBatchReporting 同 scrobbleBatch,每取完一首的写法调一次 tagged:智能档下取写法可能联网,一批 50 首要不少时间,
// 进度按首报,不等整批交完(补交报要查编目的那几首查完几首,收听同步报取完写法的首数,见 12 章决策 173、182)。
func (s *lastfmScrobbler) scrobbleBatchReporting(ctx context.Context, items []listenLogLine, tagged func()) (*scrobbleBatchResult, error) {
	if len(items) == 0 {
		return &scrobbleBatchResult{accepted: map[int64]bool{}, ignored: map[int64]string{}, codes: map[int64]string{}}, nil
	}
	if len(items) > backfillBatchSize {
		return nil, fmt.Errorf("scrobbleBatch: %d items exceeds the %d limit", len(items), backfillBatchSize)
	}

	p := map[string]string{}
	sent := make([]lastfmScrobbledItem, 0, len(items))
	for i, it := range items {
		// 歌手名原样用日志里存的播放器原始标签(见 listenLogLine.AR 注释),不套 canonical_artist:必须跟活路径
		// (lbMeta)一致,否则当场提交和事后回填会发出两种写法。理由见 12 章「Last.fm 镜像」一节。
		// 写法处理跟活路径走同一个函数(resolveScrobbleTags),否则同一首歌两条路提交出去的歌手/曲名会不一致。
		// 智能档下这里可能联网判定(每首歌一次、结论永久缓存,活路径已判过的直接命中缓存),所以要带 ctx 和匹配器。
		artist, track := resolveScrobbleTags(ctx, s.catalog, it.AR, it.TI, it.DUR)
		idx := strconv.Itoa(i)
		p["artist["+idx+"]"] = artist
		p["track["+idx+"]"] = track
		p["timestamp["+idx+"]"] = strconv.FormatInt(it.UTS, 10)
		// 专辑名同样走活路径那个函数(lastfmAlbumTag),日志里存的是原样。
		album := lastfmAlbumTag(it.AL)
		if album != "" {
			p["album["+idx+"]"] = album
		}
		sent = append(sent, newLastfmScrobbledItem(s.user, artist, track, album, it.AR, it.TI, it.UTS, time.Time{}))
		// 跟活路径(lastfm.go 的 scrobble/updateNowPlaying)共用同一个 helper ——
		// 补活路径的 duration 时统一的,免得"只发正数、整数秒"这条规则在两处各写一份、
		// 以后改一处漏一处。
		durationParam(p, "duration["+idx+"]", it.DUR)
		tagged()
	}
	// 取标签那一步可能已经把总时限耗完:这时请求还没发出去,别让 callBatch 带着过期的 ctx 失败、
	// 被当成「可能已经落库」整批隔离。剩下的不够一次完整请求(backfillRequestTimeout)也不发:请求发到一半被总时限
	// 掐断,同样会被当成可能已经落库。
	if err := ctx.Err(); err != nil {
		return nil, fmt.Errorf("%w: %w", errScrobbleBatchNotSent, err)
	}
	// 签名不需要为批量做任何特殊处理:sign() 用 sort.Strings 按字节序排,而官方要求的
	// 正是 ASCII 字节序 —— "artist[0]" / "artist[10]" 这类名字排出来跟官方一致。
	//
	// 请求确定没离开本机(provablyNeverSent:DNS / dial 失败)时按 backfillResendDelays 隔一会儿重发同一批,写法不用
	// 再取。别的失败一律不在这里重发:限流 29 要停手,其余可能已经落库。
	for attempt := 0; ; attempt++ {
		if deadline, ok := ctx.Deadline(); ok && time.Until(deadline) < backfillRequestTimeout {
			return nil, fmt.Errorf("%w: only %s of the overall timeout left", errScrobbleBatchNotSent, time.Until(deadline).Round(time.Second))
		}
		res, err := s.callBatch(ctx, "track.scrobble", p)
		if err == nil {
			recordLastfmScrobbledAccepted(sent, res)
		}
		if err == nil || attempt >= len(backfillResendDelays) || !provablyNeverSent(err) {
			return res, err
		}
		log.Printf("backfill: batch never left this machine (%v), sending it again in %s", err, backfillResendDelays[attempt])
		if !sleepCtx(ctx, backfillResendDelays[attempt]) {
			return nil, fmt.Errorf("%w: %w", errScrobbleBatchNotSent, err)
		}
	}
}

// backfillResendDelays:一批请求确定没离开本机时,第 n 次重发前等多久。变量只为单测能调成 0。
var backfillResendDelays = []time.Duration{5 * time.Second, 15 * time.Second}

func (s *lastfmScrobbler) callBatch(ctx context.Context, method string, params map[string]string) (*scrobbleBatchResult, error) {
	p := make(map[string]string, len(params)+3)
	for k, v := range params {
		p[k] = v
	}
	p["method"] = method
	p["api_key"] = s.apiKey
	p["sk"] = s.sk
	form := neturl.Values{}
	for k, v := range p {
		form.Set(k, v)
	}
	form.Set("api_sig", s.sign(p))
	form.Set("format", "json")

	ctx, cancel := context.WithTimeout(ctx, backfillRequestTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost,
		lastfmAPIRoot, strings.NewReader(form.Encode()))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.Header.Set("User-Agent", clientName)
	resp, err := doHTTPTracked(s.hc, req)
	if err != nil {
		// 网络错误/超时:**发出去了但不知道结果**。绝不重发(重发是最大的自造重复源),
		// 交给调用方把整批标成隔离。
		return nil, err
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)

	// 跟单条路径同样的道理:Last.fm 的应用层错误常以 HTTP 200 + {"error":N} 返回。
	var envelope struct {
		Error     int    `json:"error"`
		Message   string `json:"message"`
		Scrobbles *struct {
			Attr struct {
				Accepted json.Number `json:"accepted"`
				Ignored  json.Number `json:"ignored"`
			} `json:"@attr"`
			Scrobble json.RawMessage `json:"scrobble"`
		} `json:"scrobbles"`
	}
	_ = json.Unmarshal(body, &envelope)
	if err := lastfmResponseError(method, resp.StatusCode, envelope.Error, envelope.Message, resp.Header.Get("Content-Type"), body); err != nil {
		return nil, err
	}
	if envelope.Scrobbles == nil {
		return nil, fmt.Errorf("lastfm %s: response has no scrobbles element", method)
	}

	out := &scrobbleBatchResult{accepted: map[int64]bool{}, ignored: map[int64]string{}, codes: map[int64]string{}}
	for _, e := range parseScrobbleEntries(envelope.Scrobbles.Scrobble) {
		uts, err := strconv.ParseInt(strings.TrimSpace(e.Timestamp), 10, 64)
		if err != nil || uts <= 0 {
			continue // 回执里的 timestamp 认不出来 → 这条 join 不上,留给隔离逻辑
		}
		code := strings.TrimSpace(e.IgnoredMessage.Code)
		if code == "" || code == "0" {
			out.accepted[uts] = true
			continue
		}
		msg := strings.TrimSpace(e.IgnoredMessage.Text)
		if msg == "" {
			msg = "ignored code " + code
		}
		out.ignored[uts] = msg
		out.codes[uts] = code
	}
	return out, nil
}

// scrobbleEntry 是回执里单条 <scrobble> 的我们关心的部分。
type scrobbleEntry struct {
	Timestamp      string `json:"timestamp"`
	IgnoredMessage struct {
		Code string `json:"code"`
		Text string `json:"#text"`
	} `json:"ignoredMessage"`
}

// parseScrobbleEntries 吞下 Last.fm 那个"一条是对象、多条是数组"的不一致。
func parseScrobbleEntries(raw json.RawMessage) []scrobbleEntry {
	if len(raw) == 0 {
		return nil
	}
	var many []scrobbleEntry
	if err := json.Unmarshal(raw, &many); err == nil {
		return many
	}
	var one scrobbleEntry
	if err := json.Unmarshal(raw, &one); err == nil {
		return []scrobbleEntry{one}
	}
	warnf("backfill: could not parse scrobble entries: %s", truncateForLog(raw))
	return nil
}

func truncateForLog(b []byte) string {
	const max = 200
	if len(b) <= max {
		return string(b)
	}
	return string(b[:max]) + "…"
}

// markQuarantined 记一条"发出去了但不知道结果"。
//
// 为什么必须落盘、而且必须跟"已提交"一样被后续回填排除:
//
// 网络超时/连接中断意味着请求**可能已经到了 Last.fm 并落库**,只是回执丢在路上。这时候
// 有两种选择,而它们的代价完全不对称:
//
//   - 下次自动重试 → 如果上次其实成功了,就在用户的听歌历史里造出一条永久删不掉的重复
//   - 就此搁置     → 最多少补一条,用户的历史仍然是干净的
//
// 所以选后者。补交不交这些条目;常驻进程的重发循环等隔离够久后按时间戳去 user.getRecentTracks 核对,那边已经有就
// 补记回执,确认没有才解除、排进重发队列(reconcileQuarantined)。
//
// user 是发出这次提交的 Last.fm 账号,记在隔离行上:核对只拿同一个账号去查、去重交,换过账号就一直隔离着。
func markQuarantined(uts int64, user string) {
	_ = markQuarantinedChecked(uts, user)
}

// markQuarantinedChecked 同 markQuarantined,交回写盘错误。隔离行写不进去,这一条在收听日志里就还是「待补」,
// 下次补提交会把一条可能已经落库的收听再交一遍 —— 补提交据此停手,同 markBackfilledChecked。
func markQuarantinedChecked(uts int64, user string) error {
	return appendListenLogLine(listenLogLine{
		T: "q", V: listenLogSchemaVersion, UTS: uts, AT: time.Now().Unix(), U: user,
	})
}

// errScrobbleBatchNotSent:这一批一个字节都没发出去(见 scrobbleBatch)。
var errScrobbleBatchNotSent = errors.New("scrobble batch not sent")

// backfillBatchNeverStored:这一批失败时服务端确定没落库,可以留在清单里等下次 —— 服务端明确拒了(限流、凭据失效),
// 或者请求根本没离开本机(总时限在发送之前耗完、DNS / dial 失败,口径同 provablyNeverSent)。其余一律当可能已落库。
func backfillBatchNeverStored(err error) bool {
	var apiErr *lastfmAPIError
	if errors.As(err, &apiErr) {
		return !apiErr.mayHaveStored()
	}
	return errors.Is(err, errScrobbleBatchNotSent) || provablyNeverSent(err)
}

// stillPendingForBackfill 从一批里去掉此刻已经不需要补的:日志里已经有回执、隔离着,或者正排在常驻进程的
// Last.fm 重发队列里(都按 pendingBackfillListens 重读一遍)。
func stillPendingForBackfill(batch []listenLogLine, now time.Time, user string) []listenLogLine {
	current, _ := pendingBackfillListens(now, user)
	pending := make(map[int64]bool, len(current))
	for _, l := range current {
		pending[l.UTS] = true
	}
	out := make([]listenLogLine, 0, len(batch))
	for _, l := range batch {
		if pending[l.UTS] {
			out = append(out, l)
		}
	}
	return out
}

// runBackfill 跑一次回填。dryRun=true 时只统计、一个请求都不发。
//
// 中止策略一律"停下来,不退避重试":
//   - 凭据已死(4/9/10/26):重试永远失败
//   - 限流 29:官方 TOS 说持续高频调用可能停用账号,这时候最该做的是立刻停手
//   - 服务暂时不可用(11/16):Last.fm 可能已经落库而回执丢了,重发是最大的自造重复源
//   - 网络错误/超时:同上,整批进隔离
//
// 官方允许重试的错误码白名单只有 11/16(以及 9 在重新授权之后),但即便如此我们也不重试 ——
// 这个功能一次跑完不成功,用户手动再点一次就是了,不值得为它承担重复提交的风险。进了隔离的由常驻进程核对后重交。
func runBackfill(ctx context.Context, s *lastfmScrobbler, dryRun bool) backfillOutcome {
	now := time.Now()
	user := ""
	if s != nil {
		user = s.user
	}
	pending, tooOld := pendingBackfillListens(now, user)
	out := backfillOutcome{Eligible: len(pending), SkippedTooOld: tooOld}
	// dry-run 的判断必须排在 `s == nil` **之前**。空跑一个请求都不发,压根不需要
	// scrobbler —— 而"还没连账号"恰恰是这个功能最主要的场景:界面要在那个状态下把本地
	// 已记录的清单列出来。顺序反了的话未连接时永远拿不到清单,新功能在主场景下直接失效
	// (被 TestDryRunReturnsListNewestFirst 抓到)。
	if dryRun {
		out.Unverifiable = len(unverifiableQuarantined(now, s))
		// 清单给界面用,最近的排前面(pending 本身是升序,那是提交顺序的要求)。
		out.Items = make([]backfillItem, 0, len(pending))
		for i := len(pending) - 1; i >= 0; i-- {
			l := pending[i]
			out.Items = append(out.Items, backfillItem{
				UTS: l.UTS, Artist: l.AR, Title: l.TI, Album: l.AL, Dur: l.DUR,
			})
		}
		return out
	}
	if s == nil {
		out.AbortedReason = "last.fm not configured"
		return out
	}
	if len(pending) == 0 {
		return out
	}

	log.Printf("backfill: %d listen(s) to submit (%d too old to accept)", len(pending), tooOld)
	// 这条命令一跑就是几分钟(按标签查 Last.fm 限速 1 次/秒),开头那份清单到发送这一刻可能已经过期:常驻进程的
	// 重发队列(lfmretry.go)这期间交掉了其中几条,或者它们正排在那个队列里等下一轮。每批发送前重读一遍,
	// 只发此刻仍然待补、又不在重发队列里的 —— 同一条收听交两次,删不掉。
	return submitBackfill(ctx, s, pending, out, backfillGate{
		ready: func(batch []listenLogLine) ([]listenLogLine, error) {
			return stillPendingForBackfill(batch, now, user), nil
		},
	})
}

// backfillGate:submitBackfill 每批发送前后对这一批做的事。
type backfillGate struct {
	// ready 在每批发送前调用,交回此刻真要发的那几条。交回错误就整趟停手,同时交回的那几条按 unsent 处理。
	ready func(batch []listenLogLine) ([]listenLogLine, error)
	// unsent:ready 放行了、最后没在收听日志里记下结论的那几条:这一批确定没落库就停手的整批;回执或隔离标记写不进时
	// 从那一条起的剩余部分(其中可能有 Last.fm 已收下的)。为 nil 时不管,它们留作待补收听。
	unsent func(batch []listenLogLine)
}

func (g backfillGate) restore(batch []listenLogLine) {
	if g.unsent != nil && len(batch) > 0 {
		g.unsent(batch)
	}
}

// submitBackfill 按批交 pending(uts 升序),计数累加进 out。中止策略见 runBackfill。
func submitBackfill(ctx context.Context, s *lastfmScrobbler, pending []listenLogLine, out backfillOutcome, gate backfillGate) backfillOutcome {
	resetBackfillProgress(len(pending))
	defer clearBackfillProgress()
	for start := 0; start < len(pending); start += backfillBatchSize {
		end := min(start+backfillBatchSize, len(pending))
		batch, err := gate.ready(pending[start:end])
		advanceBackfillProgress(end - start - len(batch))
		if err != nil {
			gate.restore(batch)
			out.AbortedReason = "listen log write failed: " + err.Error()
			warnf("backfill: aborted before sending, the listen log could not be written: %v", err)
			return out
		}
		if len(batch) == 0 {
			continue
		}

		res, err := s.scrobbleBatchReporting(ctx, batch, backfillLookupReporter(ctx, s.catalog, batch))
		if err != nil {
			// 停手是一定的(见本函数头注释)。确定没落库的(backfillBatchNeverStored,判据跟 recordFailedMirror
			// 共用 mayHaveStored)留在清单里、不隔离:隔离了补交就不再交。见 12 章决策 118。
			if backfillBatchNeverStored(err) {
				gate.restore(batch)
				out.AbortedReason = err.Error()
				warnf("backfill: aborted, %d listen(s) stay pending (server refused, nothing stored): %v", len(batch), err)
				return out
			}
			// 状态未知(网络错误/超时/服务端说自己暂时不可用/回执畸形)→ 可能已落库,整批进隔离。隔离行写不进就停手,
			// 从那一条起交给 gate.restore,同回执写不进那一支。
			for i, it := range batch {
				if werr := markQuarantinedChecked(it.UTS, s.user); werr != nil {
					gate.restore(batch[i:])
					out.AbortedReason = "listen log write failed: " + werr.Error()
					warnf("backfill: aborted (%v), quarantine mark could not be written: %v", err, werr)
					return out
				}
				out.Quarantined++
			}
			out.AbortedReason = err.Error()
			log.Printf("backfill: aborted after quarantining %d listen(s): %v", len(batch), err)
			return out
		}

		for i, it := range batch {
			switch {
			case res.accepted[it.UTS]:
				if err := markBackfilledChecked(it.UTS); err != nil {
					gate.restore(batch[i:])
					out.AbortedReason = "listen log write failed: " + err.Error()
					warnf("backfill: aborted, accepted by Last.fm but the receipt could not be written: %v", err)
					return out
				}
				out.Accepted++
			case res.ignored[it.UTS] != "":
				// 服务端**明确**拒了这条(时间戳超窗、艺人被判无效等)。重试同样会被拒,
				// 所以照样记回执不再重来;但计入 ignored 单独报给用户,不冒充成功。
				if err := markBackfilledChecked(it.UTS); err != nil {
					gate.restore(batch[i:])
					out.AbortedReason = "listen log write failed: " + err.Error()
					warnf("backfill: aborted, the receipt of an ignored listen could not be written: %v", err)
					return out
				}
				out.Ignored++
				log.Printf("backfill: ignored by server: %s - %s (%s)", it.AR, it.TI, res.ignored[it.UTS])
			default:
				// 请求成功了,但这条的回执没回来 —— join 不上就当状态未知。
				if err := markQuarantinedChecked(it.UTS, s.user); err != nil {
					gate.restore(batch[i:])
					out.AbortedReason = "listen log write failed: " + err.Error()
					warnf("backfill: aborted, quarantine mark could not be written: %v", err)
					return out
				}
				out.Quarantined++
			}
		}
		advanceBackfillProgress(len(batch))

		if end < len(pending) && !sleepCtx(ctx, backfillBatchPause) {
			out.AbortedReason = "cancelled"
			return out
		}
	}
	log.Printf("backfill: done — accepted=%d ignored=%d quarantined=%d tooOld=%d",
		out.Accepted, out.Ignored, out.Quarantined, out.SkippedTooOld)
	if out.Accepted > 0 {
		// 真补进了东西:让常驻引擎马上重拉一次 feed,App 那边几秒内就能看到补进去的
		// 记录,不用等下一个 15 s/60 s 周期(见 lastfmFeedNudgePath)。accepted == 0 时
		// Last.fm 侧什么都没变,不白拉。
		touchLastfmFeedNudgeFile()
	}
	return out
}
