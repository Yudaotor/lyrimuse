package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// 歌词源插件连着出错之后自动停用。一个插件在 pluginFaultWindow 里出错超过 pluginFaultLimit 次(同一轮搜索里的几个
// 任务只算一次),或者连着 pluginMemoryStreakLimit 次内存超限,就记成停用:引擎不再加载它(扫插件目录时标 auto_disabled)、它的 plugin-host 进程
// 收掉,等用户手动再打开。在进程连着异常结束时的退避(pluginHostSupervisor.recordEndLocked)之上:退避只管隔多久再拉
// 进程,这里管还问不问它。
//   - 哪些任务算出错由两段式适配器交来的结论定(pluginTaskFault);内存超限另有进程这一头的死因(pluginEndIsMemory)。
//   - 记录存进 pluginHealthFileName,常驻引擎和手动搜索的子进程读写同一份,重启也记得;每次改动都在文件锁里读盘上
//     那份、改完写回,读之前看到文件变了就重读。path 为空时只记在内存里(单测、不计数的子命令)。
//   - 恢复只有三条路,都是用户动的手:它的开关关掉(forget;开着的一个不剩时总管不扫目录,由 reconcile 把记录全丢)、
//     脚本或 meta.json 的内容换了(heldBack 看指纹)、目录删了(retain;App 移除来源时另由 forgetPluginHealthRecord
//     当场丢)。恢复时计数一并清零。App 升级、引擎重启都不恢复。
//
// 见 09 章决策 482。

const (
	pluginHealthFileName = clientName + "-lyric-plugin-health.json"
	// pluginFaultWindow / pluginFaultLimit:这么长的滚动窗口里出错超过这么多次就停用。
	pluginFaultWindow = 10 * time.Minute
	pluginFaultLimit  = 5
	// pluginMemoryStreakLimit:连着这么多次内存超限就停用,中间有一个任务正常做完就重新数。
	pluginMemoryStreakLimit = 2
)

// 自动停用的原因(pluginHealthDisabled.Reason),写进给 App 读的状态文件(not_loaded 那一项的 detail),是稳定的代码。
const (
	pluginAutoDisabledErrors = "errors"
	pluginAutoDisabledMemory = "memory"
)

// 一个任务没成时算不算脚本自己的错(StageError.Fault / TaskOutcome.Fault)。空串 = 不算。
const (
	// taskFaultScript:脚本自己出的错(没接住的异常、交回来的东西不合规、对方的应答它解析不了、到了截止还没交结果)。
	// 这个任务名下有上游请求没问成时不计(pluginTaskFault):分不清是脚本的错还是网络、对方服务的错。
	taskFaultScript = "script"
	// taskFaultWatchdog:脚本被看门狗打断(执行时间用完),或者调用还在途它的进程就没了。网络怎样都算。
	taskFaultWatchdog = "watchdog"
	// taskFaultMemory:脚本内存超限被打断。算一次出错,另外计进连着内存超限的次数。
	taskFaultMemory = "memory"
)

// pluginHealthRecord 是一个插件的出错记录。
type pluginHealthRecord struct {
	// Digest:这些记录是哪一份内容(plugin.js 加 meta.json 的指纹)攒下的。内容换了从头数。
	Digest string `json:"digest"`
	// Faults:窗口里的各次出错,从早到晚。
	Faults []pluginHealthFault `json:"faults,omitempty"`
	// MemoryStreak / MemoryAt:连着内存超限了几次、最近一次记在什么时刻(unix 毫秒)。
	MemoryStreak int   `json:"memory_streak,omitempty"`
	MemoryAt     int64 `json:"memory_at,omitempty"`
	// Disabled:已经自动停用。
	Disabled *pluginHealthDisabled `json:"disabled,omitempty"`
}

// pluginHealthFault 是记下的一次出错。
type pluginHealthFault struct {
	// At:时刻(unix 毫秒)。
	At int64 `json:"at"`
	// Lookup:出错的那个任务属于哪一轮搜索(lyricLookupFrom 的记号,不含歌名);不在哪一轮里时为空。
	Lookup string `json:"lookup,omitempty"`
}

// 一轮搜索(一首歌的一次解析)的记号。这一轮里首轮、别名轮、补查轮会各问插件一次、各是一个任务,脚本只在这一首上出错
// 时不该被数成好几次,所以出错按「哪一轮搜索」记(pluginHealthLedger.noteFault)。
var (
	// lyricLookupSeq:本进程里发出去的记号的序号;lyricLookupEpoch:本进程的起点,跟进程号一起把不同进程的记号分开。
	lyricLookupSeq   atomic.Uint64
	lyricLookupEpoch = time.Now().Unix()
)

type lyricLookupKey struct{}

// withLyricLookup 给没有 lyricSourceRound 的一轮搜索(手动搜索的子命令)挂一个记号。
func withLyricLookup(ctx context.Context) context.Context {
	return context.WithValue(ctx, lyricLookupKey{}, lyricLookupSeq.Add(1))
}

// lyricLookupFrom:ctx 所在那一轮搜索的记号:withLyricLookup 挂的,没有时是这一轮的 lyricSourceRound(最里面那一层)
// 的序号;都没有返回空串。
func lyricLookupFrom(ctx context.Context) string {
	seq, ok := ctx.Value(lyricLookupKey{}).(uint64)
	if !ok {
		round := lyricSourceRoundFrom(ctx)
		if round == nil {
			return ""
		}
		seq = round.lookup
	}
	return fmt.Sprintf("%d.%d.%d", os.Getpid(), lyricLookupEpoch, seq)
}

type pluginHealthDisabled struct {
	// Reason:pluginAutoDisabled* 之一;At:停用的时刻(unix 秒)。
	Reason string `json:"reason"`
	At     int64  `json:"at"`
}

// pluginHealthLedger 管各插件的出错记录。键是插件 id(目录名)。nil 的账本什么都不记、谁都不停用。
type pluginHealthLedger struct {
	path string
	now  func() time.Time
	logf func(format string, args ...any)
	// onDisabled:刚把一个插件记成停用时调(叫总管马上对一遍),nil 时不管。别在里面等东西。
	onDisabled func()

	mu sync.Mutex
	// stamp:上一次读写之后文件的修改时刻和大小,没变就不重读;loaded:读到过文件。
	stamp   string
	loaded  bool
	records map[string]*pluginHealthRecord
}

func newPluginHealthLedger(path string, logf func(string, ...any)) *pluginHealthLedger {
	return &pluginHealthLedger{path: path, now: time.Now, logf: logf, records: map[string]*pluginHealthRecord{}}
}

func pluginHealthStamp(path string) (stamp string, ok bool) {
	st, err := os.Stat(path)
	if err != nil {
		return "", false
	}
	return fmt.Sprintf("%d %d", st.ModTime().UnixNano(), st.Size()), true
}

// reloadLocked:文件在上一次读写之后变了就整份重读(盘上那份为准);文件没了就是空的。持 l.mu。
func (l *pluginHealthLedger) reloadLocked() {
	if l.path == "" {
		return
	}
	stamp, ok := pluginHealthStamp(l.path)
	if !ok {
		if l.loaded {
			l.records, l.loaded, l.stamp = map[string]*pluginHealthRecord{}, false, ""
		}
		return
	}
	if l.loaded && stamp == l.stamp {
		return
	}
	data, err := os.ReadFile(l.path)
	if err != nil {
		noteFileErr("read", l.path, err)
		return
	}
	saved := map[string]*pluginHealthRecord{}
	if err := json.Unmarshal(data, &saved); err != nil {
		noteFileErr("decode", l.path, err)
		saved = map[string]*pluginHealthRecord{}
	}
	for id, r := range saved {
		if r == nil {
			delete(saved, id)
		}
	}
	l.records, l.loaded, l.stamp = saved, true, stamp
}

// change 改一个插件的记录:在文件锁里读盘上那份、交给 edit 改、有改动就写回。edit 返回 false 是没改。record 为 nil
// 是还没有这个插件的记录;edit 可以把 *record 设成 nil 表示删掉。
func (l *pluginHealthLedger) change(id string, edit func(record **pluginHealthRecord) bool) {
	if l == nil {
		return
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.path != "" {
		unlock := exclusiveFileLock(l.path)
		defer unlock()
		l.reloadLocked()
	}
	record := l.records[id]
	if !edit(&record) {
		return
	}
	if record == nil {
		delete(l.records, id)
	} else {
		l.records[id] = record
	}
	if l.path == "" {
		return
	}
	data, err := json.Marshal(l.records)
	if err != nil {
		return
	}
	if err := writeFileAtomic(l.path, data); err != nil {
		noteFileErr("write", l.path, err)
		return
	}
	if stamp, ok := pluginHealthStamp(l.path); ok {
		l.stamp, l.loaded = stamp, true
	}
}

// peek:这个插件此刻的记录(盘上变了先重读),没有时 nil。
func (l *pluginHealthLedger) peek(id string) *pluginHealthRecord {
	if l == nil {
		return nil
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	l.reloadLocked()
	if r := l.records[id]; r != nil {
		copied := *r
		copied.Faults = slices.Clone(r.Faults)
		return &copied
	}
	return nil
}

// recordFor:要往 digest 这份内容名下记东西时用的那一条:没有就新建,内容换过就从头数。
func pluginHealthRecordFor(record **pluginHealthRecord, digest string) *pluginHealthRecord {
	if *record == nil || (*record).Digest != digest {
		*record = &pluginHealthRecord{Digest: digest}
	}
	return *record
}

func (l *pluginHealthLedger) disable(id string, r *pluginHealthRecord, reason string, now time.Time) {
	r.Disabled = &pluginHealthDisabled{Reason: reason, At: now.Unix()}
	if l.logf != nil {
		l.logf("lyrics: plugin:%s auto-disabled (%s): %d error(s) in the last %s, %d memory overrun(s) in a row; it stays off until it is switched on again",
			id, reason, len(r.Faults), pluginFaultWindow, r.MemoryStreak)
	}
}

// noteFault 记一次出错。lookup 是出错的那个任务所在那一轮搜索的记号:窗口里这一轮已经记过一次的不再记;空串 = 不在
// 哪一轮里,每次都记。窗口里超过 pluginFaultLimit 次就停用,返回 true。
func (l *pluginHealthLedger) noteFault(id, digest, lookup string) (disabled bool) {
	l.change(id, func(record **pluginHealthRecord) bool {
		r := pluginHealthRecordFor(record, digest)
		if r.Disabled != nil {
			return false
		}
		now := l.now()
		pruned := prunePluginFaults(r.Faults, now)
		if lookup != "" && slices.ContainsFunc(pruned, func(f pluginHealthFault) bool { return f.Lookup == lookup }) {
			return false
		}
		r.Faults = append(pruned, pluginHealthFault{At: now.UnixMilli(), Lookup: lookup})
		if len(r.Faults) > pluginFaultLimit {
			l.disable(id, r, pluginAutoDisabledErrors, now)
			disabled = true
		}
		return true
	})
	l.disabledNow(disabled)
	return disabled
}

// noteMemoryOverrun 记一次内存超限。since 是撞线的那个任务开始的时刻:早于上一次记下的时刻的,是同一次超限带倒的
// 另一个任务,不重复数;进程这一头报的(一个进程只死一次)给零值,不做这道比较。连着 pluginMemoryStreakLimit 次就
// 停用,返回 true。
func (l *pluginHealthLedger) noteMemoryOverrun(id, digest string, since time.Time) (disabled bool) {
	l.change(id, func(record **pluginHealthRecord) bool {
		r := pluginHealthRecordFor(record, digest)
		if r.Disabled != nil || (!since.IsZero() && r.MemoryStreak > 0 && since.UnixMilli() < r.MemoryAt) {
			return false
		}
		now := l.now()
		r.MemoryStreak++
		r.MemoryAt = now.UnixMilli()
		if r.MemoryStreak >= pluginMemoryStreakLimit {
			r.Faults = prunePluginFaults(r.Faults, now)
			l.disable(id, r, pluginAutoDisabledMemory, now)
			disabled = true
		}
		return true
	})
	l.disabledNow(disabled)
	return disabled
}

// noteSuccess:一个任务正常做完了。连着内存超限的次数从头数;出错的次数不动(它按窗口算)。
func (l *pluginHealthLedger) noteSuccess(id string) {
	if r := l.peek(id); r == nil || r.MemoryStreak == 0 || r.Disabled != nil {
		return
	}
	l.change(id, func(record **pluginHealthRecord) bool {
		r := *record
		if r == nil || r.MemoryStreak == 0 || r.Disabled != nil {
			return false
		}
		r.MemoryStreak, r.MemoryAt = 0, 0
		return true
	})
}

func (l *pluginHealthLedger) disabledNow(disabled bool) {
	if disabled && l != nil && l.onDisabled != nil {
		l.onDisabled()
	}
}

// suspended:digest 这份内容此刻是不是停用着。只读,给还登记着的来源在接任务之前问。
func (l *pluginHealthLedger) suspended(id, digest string) bool {
	r := l.peek(id)
	return r != nil && r.Disabled != nil && r.Digest == digest
}

// heldBack:扫插件目录时问。digest 这份内容停用着返回原因;记录是别的内容攒下的(脚本或 meta.json 换过了)就把它丢掉、
// 从头数,返回 false。
func (l *pluginHealthLedger) heldBack(id, digest string) (reason string, held bool) {
	r := l.peek(id)
	if r == nil {
		return "", false
	}
	if r.Digest != digest {
		if l.forget(id) && r.Disabled != nil && l.logf != nil {
			l.logf("lyrics: plugin:%s is no longer auto-disabled: its files changed", id)
		}
		return "", false
	}
	if r.Disabled == nil {
		return "", false
	}
	return r.Disabled.Reason, true
}

// forget 丢掉一个插件的全部记录(停用状态和计数),返回原来有没有。
func (l *pluginHealthLedger) forget(id string) (had bool) {
	if l.peek(id) == nil {
		return false
	}
	l.change(id, func(record **pluginHealthRecord) bool {
		had = *record != nil
		*record = nil
		return had
	})
	return had
}

// retain 丢掉不在 ids 里的插件的记录(目录已经删了)。
func (l *pluginHealthLedger) retain(ids []string) {
	if l == nil {
		return
	}
	l.mu.Lock()
	l.reloadLocked()
	var gone []string
	for id := range l.records {
		if !slices.Contains(ids, id) {
			gone = append(gone, id)
		}
	}
	l.mu.Unlock()
	for _, id := range gone {
		l.forget(id)
	}
}

// forgetPluginHealthRecord 丢掉 source(`plugin:<id>`)这个来源在记录文件里的那一份,返回原来有没有。App 移除来源时
// 调:常驻的总管扫目录时也会丢(retain),但只有一次性子命令在跑时没有人扫。
func forgetPluginHealthRecord(source string) bool {
	id, ok := strings.CutPrefix(source, pluginSourcePrefix)
	path := pluginHealthFilePath()
	if !ok || path == "" {
		return false
	}
	return newPluginHealthLedger(path, nil).forget(id)
}

// prunePluginFaults 丢掉窗口外的和比此刻还晚的(墙钟被往回调过)。faults 从早到晚。
func prunePluginFaults(faults []pluginHealthFault, now time.Time) []pluginHealthFault {
	cut, latest := now.Add(-pluginFaultWindow).UnixMilli(), now.UnixMilli()
	return slices.DeleteFunc(slices.Clone(faults), func(f pluginHealthFault) bool { return f.At <= cut || f.At > latest })
}

// pluginTaskFault:一个任务的结论算不算这个插件出了一次错,算的话是哪一种(taskFault*),不算返回空串。
// 只认结论自己带着归因的(outcome.Fault,由协议客户端和两段式适配器在认得出是脚本的错的地方填),没带的一律不算:
// 对方答「没有」、被限流、鉴权被拒、要先配置、连不上、被取消、排队时到了截止、进程没起来或在退避里,都不带。
// 归因是 taskFaultScript 的还要再过一道:这个任务名下有上游请求没问成(没拿到应答、对方答 5xx 或 429、被这个来源自己
// 的闸挡下)时不算,断网或者对方服务出毛病时脚本没接住错误,不该把来源停掉。引擎没让发的请求(Refused)不在此列。
func pluginTaskFault(outcome TaskOutcome, upstream []UpstreamAnswer) string {
	switch outcome.Status {
	case taskPluginError, taskBadResponse, taskTimeout:
	default:
		return ""
	}
	if outcome.Fault != taskFaultScript {
		return outcome.Fault
	}
	if slices.ContainsFunc(upstream, UpstreamAnswer.unsettled) {
		return ""
	}
	return taskFaultScript
}

// pluginTaskSucceeded:脚本把这个任务正常做完了(交了歌词,或者如实答了没有)。
func pluginTaskSucceeded(status string) bool {
	switch status {
	case taskFound, taskInstrumental, taskNoLyrics, taskNotFound:
		return true
	}
	return false
}

// pluginEndIsMemory:进程的死因是不是内存超限(它自己越过自杀线,或者被引擎的硬杀线杀掉)。
func pluginEndIsMemory(reason string) bool {
	return reason == pluginHostEndMemoryExceeded || reason == pluginHostEndMemoryKilled
}

// observeTask 把一个任务的结论记进账本:id / digest 是哪个插件的哪一份内容。
func (l *pluginHealthLedger) observeTask(id, digest string, end twoStageTaskEnd) {
	if l == nil {
		return
	}
	if pluginTaskSucceeded(end.Outcome.Status) {
		l.noteSuccess(id)
		return
	}
	fault := pluginTaskFault(end.Outcome, end.Upstream)
	if fault == "" {
		return
	}
	if fault == taskFaultMemory && l.noteMemoryOverrun(id, digest, end.Started) {
		return
	}
	l.noteFault(id, digest, end.Lookup)
}
