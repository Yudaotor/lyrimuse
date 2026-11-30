package main

import (
	"context"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"testing/synctest"
	"time"
)

// healthClock 是账本用的假时钟。
type healthClock struct {
	mu sync.Mutex
	t  time.Time
}

func newHealthClock() *healthClock {
	return &healthClock{t: time.Date(2026, 11, 27, 4, 0, 0, 0, time.UTC)}
}

func (c *healthClock) now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.t
}

func (c *healthClock) add(d time.Duration) {
	c.mu.Lock()
	c.t = c.t.Add(d)
	c.mu.Unlock()
}

func newTestHealthLedger(path string, clock *healthClock) *pluginHealthLedger {
	l := newPluginHealthLedger(path, nil)
	l.now = clock.now
	return l
}

const healthID, healthDigest = "com.example.flaky", "aa:bb"

// 窗口里第 5 次出错不停、第 6 次停;停用之后再来的不记;原因是 errors。
func TestPluginHealthDisablesOnTheSixthFaultInTheWindow(t *testing.T) {
	clock := newHealthClock()
	l := newTestHealthLedger("", clock)
	kicked := 0
	l.onDisabled = func() { kicked++ }
	for i := 1; i <= pluginFaultLimit; i++ {
		if l.noteFault(healthID, healthDigest, "") || l.suspended(healthID, healthDigest) {
			t.Fatalf("第 %d 次出错不该停用", i)
		}
		clock.add(time.Minute)
	}
	if kicked != 0 {
		t.Fatal("没停用时不叫总管")
	}
	if !l.noteFault(healthID, healthDigest, "") || !l.suspended(healthID, healthDigest) {
		t.Fatal("第 6 次出错该停用")
	}
	if r := l.peek(healthID); r.Disabled.Reason != pluginAutoDisabledErrors || r.Disabled.At != clock.now().Unix() || len(r.Faults) != pluginFaultLimit+1 {
		t.Errorf("停用的记录:%+v %+v", r, r.Disabled)
	}
	if kicked != 1 {
		t.Errorf("刚停用时叫总管一次,叫了 %d 次", kicked)
	}
	if l.noteFault(healthID, healthDigest, "") || kicked != 1 || len(l.peek(healthID).Faults) != pluginFaultLimit+1 {
		t.Error("已经停用的不再记、不再叫")
	}
	if pluginFaultLimit != 5 || pluginFaultWindow != 10*time.Minute || pluginMemoryStreakLimit != 2 {
		t.Error("方案 4.5 定的是 10 分钟里超过 5 次、连着两次内存超限")
	}
}

// 同一轮搜索(一首歌的一次解析)里出几次错只算一次:首轮、别名轮、补查轮各是一个任务。不在哪一轮里(空串)的每次都算;
// 滑出窗口之后重新算。
func TestPluginHealthCountsALookupOnce(t *testing.T) {
	clock := newHealthClock()
	l := newTestHealthLedger("", clock)
	lookup := func(n int) string { return "4242.1795796100." + strconv.Itoa(n) }
	for range 4 {
		if l.noteFault(healthID, healthDigest, lookup(1)) {
			t.Fatal("同一轮搜索里出错几次都只算一次")
		}
		clock.add(time.Second)
	}
	if r := l.peek(healthID); len(r.Faults) != 1 || r.Faults[0].Lookup != lookup(1) || r.Faults[0].At != clock.now().Add(-4*time.Second).UnixMilli() {
		t.Fatalf("同一轮只留第一次:%+v", r.Faults)
	}
	for n := 2; n <= pluginFaultLimit; n++ {
		if l.noteFault(healthID, healthDigest, lookup(n)) {
			t.Fatalf("第 %d 轮出错不该停用", n)
		}
	}
	if l.noteFault(healthID, healthDigest, lookup(3)) || len(l.peek(healthID).Faults) != pluginFaultLimit {
		t.Fatal("窗口里记过的那一轮再错不加数")
	}
	if !l.noteFault(healthID, healthDigest, lookup(pluginFaultLimit+1)) {
		t.Fatal("第 6 轮出错该停用")
	}

	l = newTestHealthLedger("", clock)
	l.noteFault(healthID, healthDigest, lookup(1))
	clock.add(pluginFaultWindow)
	l.noteFault(healthID, healthDigest, lookup(1))
	if r := l.peek(healthID); len(r.Faults) != 1 || r.Faults[0].At != clock.now().UnixMilli() {
		t.Errorf("滑出窗口之后重新算:%+v", r.Faults)
	}
	l = newTestHealthLedger("", clock)
	for range 3 {
		l.noteFault(healthID, healthDigest, "")
	}
	if len(l.peek(healthID).Faults) != 3 {
		t.Error("不在哪一轮里的每次都算")
	}
	// 经任务结论记:同一轮的两个任务只算一次。
	l = newTestHealthLedger("", clock)
	failed := twoStageTaskEnd{Outcome: TaskOutcome{Status: taskPluginError, Fault: taskFaultScript}, Lookup: lookup(7)}
	l.observeTask(healthID, healthDigest, failed)
	l.observeTask(healthID, healthDigest, failed)
	failed.Lookup = lookup(8)
	l.observeTask(healthID, healthDigest, failed)
	if r := l.peek(healthID); len(r.Faults) != 2 || r.Faults[0].Lookup != lookup(7) {
		t.Errorf("任务结论带着是哪一轮:%+v", r.Faults)
	}
}

// 一轮搜索的记号:同一个 lyricSourceRound 里的任务是同一个,最里面那一层算数;手动搜索的子命令自己挂;不同的轮不同;
// 不含歌名。
func TestLyricLookupTokens(t *testing.T) {
	if got := lyricLookupFrom(context.Background()); got != "" {
		t.Errorf("不在哪一轮里:%q", got)
	}
	outerCtx, _ := withLyricSourceRound(context.Background())
	innerCtx, _ := withLyricSourceRound(outerCtx)
	outer, inner := lyricLookupFrom(outerCtx), lyricLookupFrom(innerCtx)
	if outer == "" || inner == "" || outer == inner || lyricLookupFrom(outerCtx) != outer || lyricLookupFrom(context.WithValue(innerCtx, struct{ k int }{1}, 1)) != inner {
		t.Errorf("一轮一个记号,同一轮里不变,里层另算:%q %q", outer, inner)
	}
	manual := withLyricLookup(context.Background())
	again := withLyricLookup(context.Background())
	if lyricLookupFrom(manual) == "" || lyricLookupFrom(manual) == lyricLookupFrom(again) || lyricLookupFrom(withLyricLookup(innerCtx)) == inner {
		t.Error("手动搜索自己挂的记号每次不同,盖过所在的 round")
	}
	if !strings.HasPrefix(inner, strconv.Itoa(os.Getpid())+"."+strconv.FormatInt(lyricLookupEpoch, 10)+".") {
		t.Errorf("记号带进程号和进程起点,不同进程的不会撞:%q", inner)
	}
	if src := readSource(t, "searchcli.go"); countCode(src, "searchCtx = withLyricLookup(searchCtx)") != 1 {
		t.Error("手动搜索的子命令给这一次搜索挂记号")
	}
}

// 窗口滑出去的不算:5 次之后隔满 10 分钟,再来 5 次都不停;恰好落在窗口边上的那一次已经滑出。
func TestPluginHealthFaultWindowSlides(t *testing.T) {
	clock := newHealthClock()
	l := newTestHealthLedger("", clock)
	for range pluginFaultLimit {
		l.noteFault(healthID, healthDigest, "")
	}
	clock.add(pluginFaultWindow)
	for i := 1; i <= pluginFaultLimit; i++ {
		if l.noteFault(healthID, healthDigest, "") {
			t.Fatalf("前 5 次已经滑出窗口,这一批的第 %d 次不该停用", i)
		}
	}
	if got := len(l.peek(healthID).Faults); got != pluginFaultLimit {
		t.Errorf("窗口外的该剪掉,剩 %d 条", got)
	}
	clock.add(pluginFaultWindow - time.Millisecond)
	if l.noteFault(healthID, healthDigest, "") != true {
		t.Error("还差 1 毫秒才滑出窗口的 5 次加这一次,该停用")
	}
	// 墙钟被往回调:比此刻还晚的记录不占着窗口。
	back := newTestHealthLedger("", clock)
	for range pluginFaultLimit {
		back.noteFault(healthID, healthDigest, "")
	}
	clock.add(-time.Hour)
	if back.noteFault(healthID, healthDigest, "") || len(back.peek(healthID).Faults) != 1 {
		t.Errorf("比此刻还晚的记录该丢掉:%+v", back.peek(healthID))
	}
}

// 连着两次内存超限停用;中间有一个任务正常做完就重新数;同一次超限带倒的另一个任务不重复数;进程这一头报的不做这道比较。
func TestPluginHealthMemoryStreak(t *testing.T) {
	clock := newHealthClock()
	l := newTestHealthLedger("", clock)
	started := clock.now()
	clock.add(time.Second)
	if l.noteMemoryOverrun(healthID, healthDigest, started) {
		t.Fatal("第一次内存超限不停用")
	}
	if l.noteMemoryOverrun(healthID, healthDigest, started) || l.peek(healthID).MemoryStreak != 1 {
		t.Fatal("开始得比上一次记下的时刻早的,是同一次超限,不重复数")
	}
	if l.noteMemoryOverrun(healthID, healthDigest, clock.now().Add(-time.Millisecond)) || l.peek(healthID).MemoryStreak != 1 {
		t.Fatal("早 1 毫秒也是同一次")
	}
	clock.add(time.Second)
	l.noteSuccess(healthID)
	if r := l.peek(healthID); r.MemoryStreak != 0 || r.MemoryAt != 0 {
		t.Fatalf("正常做完一个任务之后重新数:%+v", r)
	}
	started = clock.now()
	clock.add(time.Second)
	if l.noteMemoryOverrun(healthID, healthDigest, started) {
		t.Fatal("隔了一次成功,这是第一次")
	}
	started = clock.now()
	clock.add(time.Second)
	if !l.noteMemoryOverrun(healthID, healthDigest, started) {
		t.Fatal("连着第二次该停用")
	}
	if r := l.peek(healthID); r.Disabled == nil || r.Disabled.Reason != pluginAutoDisabledMemory {
		t.Errorf("原因该是内存:%+v", r.Disabled)
	}
	l.noteSuccess(healthID)
	if !l.suspended(healthID, healthDigest) {
		t.Error("停用之后一次成功不恢复")
	}

	// 进程这一头报的(零值):同一毫秒里连着两个进程死掉也各算一次。
	procs := newTestHealthLedger("", clock)
	if procs.noteMemoryOverrun(healthID, healthDigest, time.Time{}) || !procs.noteMemoryOverrun(healthID, healthDigest, time.Time{}) {
		t.Error("进程这一头报的两次各算一次")
	}
	// 出错的次数不因为成功清掉(它按窗口算)。
	faults := newTestHealthLedger("", clock)
	faults.noteFault(healthID, healthDigest, "")
	faults.noteSuccess(healthID)
	if len(faults.peek(healthID).Faults) != 1 {
		t.Error("成功不清出错的次数")
	}
}

// 记录落盘:重启(另开一个账本)之后还停用着;文件是给 App 之外的引擎进程看的那一份形状。
func TestPluginHealthSurvivesARestart(t *testing.T) {
	clock := newHealthClock()
	path := filepath.Join(t.TempDir(), pluginHealthFileName)
	l := newTestHealthLedger(path, clock)
	for range pluginFaultLimit + 1 {
		l.noteFault(healthID, healthDigest, "")
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var saved map[string]pluginHealthRecord
	if err := json.Unmarshal(raw, &saved); err != nil || saved[healthID].Disabled == nil || saved[healthID].Digest != healthDigest {
		t.Fatalf("盘上的记录:%s %v", raw, err)
	}
	restarted := newTestHealthLedger(path, clock)
	if !restarted.suspended(healthID, healthDigest) {
		t.Fatal("重启之后还停用着")
	}
	if reason, held := restarted.heldBack(healthID, healthDigest); !held || reason != pluginAutoDisabledErrors {
		t.Errorf("扫目录时问到的:%q %v", reason, held)
	}
	clock.add(48 * time.Hour)
	if !newTestHealthLedger(path, clock).suspended(healthID, healthDigest) {
		t.Error("停用不随时间自己恢复")
	}
	if strings.Contains(pluginHealthFileName, "features") || pluginHealthFileName != clientName+"-lyric-plugin-health.json" {
		t.Error("记录存在引擎自己的文件里,不写用户设置文件")
	}
}

// 几个引擎进程(这里是接同一个文件的几个账本)各记各的,数是合在一起的:各 3 次就停用,两边都看得到;同时写不丢。
func TestPluginHealthIsSharedAcrossProcesses(t *testing.T) {
	clock := newHealthClock()
	path := filepath.Join(t.TempDir(), pluginHealthFileName)
	resident, search := newTestHealthLedger(path, clock), newTestHealthLedger(path, clock)
	for i := range pluginFaultLimit {
		l := resident
		if i%2 == 1 {
			l = search
		}
		if l.noteFault(healthID, healthDigest, "") {
			t.Fatalf("合起来第 %d 次不该停用", i+1)
		}
	}
	if got := len(resident.peek(healthID).Faults); got != pluginFaultLimit {
		t.Fatalf("两边的次数合在一起:%d", got)
	}
	if !search.noteFault(healthID, healthDigest, "") {
		t.Fatal("合起来第 6 次该停用")
	}
	if !resident.suspended(healthID, healthDigest) || !search.suspended(healthID, healthDigest) {
		t.Error("一边记下的停用,另一边也看得到")
	}
	if !resident.forget(healthID) || search.suspended(healthID, healthDigest) || search.peek(healthID) != nil {
		t.Error("一边恢复,另一边跟着恢复")
	}
	// 文件被删(用户清数据目录):都回到空的。
	search.noteFault(healthID, healthDigest, "")
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if resident.peek(healthID) != nil || search.peek(healthID) != nil {
		t.Error("文件没了就是空的")
	}

	// 同时写:8 个账本各记一次不同插件的 5 次出错,一条不丢。
	var wg sync.WaitGroup
	ids := []string{"com.example.a", "com.example.b"}
	for range 4 {
		for _, id := range ids {
			wg.Go(func() {
				l := newTestHealthLedger(path, clock)
				l.noteFault(id, healthDigest, "")
			})
		}
	}
	wg.Wait()
	for _, id := range ids {
		if r := newTestHealthLedger(path, clock).peek(id); r == nil || len(r.Faults) != 4 || r.Disabled != nil {
			t.Errorf("%s 同时写该正好 4 条:%+v", id, r)
		}
	}
}

// 恢复只有三条路:开关关掉(forget)、内容换了(heldBack 看指纹)、目录删了(retain)。恢复时计数清零。
func TestPluginHealthRecovery(t *testing.T) {
	clock := newHealthClock()
	disable := func() *pluginHealthLedger {
		l := newTestHealthLedger("", clock)
		for range pluginFaultLimit + 1 {
			l.noteFault(healthID, healthDigest, "")
		}
		if !l.suspended(healthID, healthDigest) {
			t.Fatal("前提:停用着")
		}
		return l
	}
	l := disable()
	if !l.forget(healthID) || l.suspended(healthID, healthDigest) || l.peek(healthID) != nil {
		t.Error("开关关掉:记录整条丢掉")
	}
	if l.forget(healthID) {
		t.Error("没有记录时 forget 返回 false")
	}
	for i := range pluginFaultLimit {
		if l.noteFault(healthID, healthDigest, "") {
			t.Fatalf("恢复之后从头数,第 %d 次不该停用", i+1)
		}
	}

	l = disable()
	if l.suspended(healthID, "new:digest") {
		t.Error("停用的是那一份内容,换了内容的不算停用着")
	}
	if l.peek(healthID) == nil {
		t.Error("suspended 只读,不清记录")
	}
	if _, held := l.heldBack(healthID, "new:digest"); held || l.peek(healthID) != nil {
		t.Error("内容换了:扫目录时把旧记录丢掉")
	}
	l = disable()
	if !l.noteFault(healthID, "new:digest", "") && len(l.peek(healthID).Faults) != 1 {
		t.Error("往新内容名下记:从头数")
	}
	if r := l.peek(healthID); r.Disabled != nil || r.Digest != "new:digest" {
		t.Errorf("往新内容名下记时旧的停用不带过来:%+v", r)
	}

	l = disable()
	l.noteFault("com.example.kept", healthDigest, "")
	l.retain([]string{"com.example.kept", "com.example.other"})
	if l.peek(healthID) != nil || l.peek("com.example.kept") == nil {
		t.Error("目录删了的丢掉,还在的留着")
	}

	var none *pluginHealthLedger
	none.retain(nil)
	none.observeTask(healthID, healthDigest, twoStageTaskEnd{})
	if none.noteFault(healthID, healthDigest, "x") || none.suspended(healthID, healthDigest) || none.forget(healthID) {
		t.Error("nil 的账本什么都不记")
	}
	if _, held := none.heldBack(healthID, healthDigest); held {
		t.Error("nil 的账本谁都不停用")
	}
}

// 哪些任务结论算一次出错。
func TestPluginTaskFault(t *testing.T) {
	answered := []UpstreamAnswer{{Status: 200}, {Status: 404}}
	cases := map[string]struct {
		outcome  TaskOutcome
		upstream []UpstreamAnswer
		want     string
	}{
		"没接住的异常,请求都答了":      {TaskOutcome{Status: taskPluginError, Fault: taskFaultScript}, answered, taskFaultScript},
		"没接住的异常,一个请求都没发":    {TaskOutcome{Status: taskPluginError, Fault: taskFaultScript}, nil, taskFaultScript},
		"它报对方的应答解析不了":       {TaskOutcome{Status: taskBadResponse, Fault: taskFaultScript}, answered, taskFaultScript},
		"到了截止还没交结果":         {TaskOutcome{Status: taskTimeout, Fault: taskFaultScript}, answered, taskFaultScript},
		"引擎没让发的请求不算网络的事":    {TaskOutcome{Status: taskPluginError, Fault: taskFaultScript}, []UpstreamAnswer{{Refused: true}}, taskFaultScript},
		"被看门狗打断,网络怎样都算":     {TaskOutcome{Status: taskPluginError, Fault: taskFaultWatchdog}, []UpstreamAnswer{{}}, taskFaultWatchdog},
		"内存超限,网络怎样都算":       {TaskOutcome{Status: taskPluginError, Fault: taskFaultMemory}, []UpstreamAnswer{{Status: 503}}, taskFaultMemory},
		"有请求没拿到应答(断网)":      {TaskOutcome{Status: taskPluginError, Fault: taskFaultScript}, []UpstreamAnswer{{Status: 200}, {}}, ""},
		"对方答 5xx":           {TaskOutcome{Status: taskBadResponse, Fault: taskFaultScript}, []UpstreamAnswer{{Status: 502}}, ""},
		"对方答 500":           {TaskOutcome{Status: taskBadResponse, Fault: taskFaultScript}, []UpstreamAnswer{{Status: 500}}, ""},
		"对方答 429":           {TaskOutcome{Status: taskPluginError, Fault: taskFaultScript}, []UpstreamAnswer{{Status: 429}}, ""},
		"被自己的闸挡下":           {TaskOutcome{Status: taskPluginError, Fault: taskFaultScript}, []UpstreamAnswer{{Throttled: true}}, ""},
		"截止时还在等网络":          {TaskOutcome{Status: taskTimeout, Fault: taskFaultScript}, []UpstreamAnswer{{Status: 200}, {}}, ""},
		"认不出是谁的错(进程没起来、退避)": {TaskOutcome{Status: taskPluginError}, nil, ""},
		"排队时到了截止":           {TaskOutcome{Status: taskTimeout}, nil, ""},
		"没有":                {TaskOutcome{Status: taskNotFound}, answered, ""},
		"不问":                {TaskOutcome{Status: taskSkipped}, nil, ""},
		"被限流":               {TaskOutcome{Status: taskRateLimited}, []UpstreamAnswer{{Status: 429}}, ""},
		"被自己的闸挡下记成被限流":      {TaskOutcome{Status: taskRateLimited, Throttled: true}, []UpstreamAnswer{{Throttled: true}}, ""},
		"鉴权被拒":              {TaskOutcome{Status: taskAuthFailed}, answered, ""},
		"要先配置":              {TaskOutcome{Status: taskNeedsSetup}, nil, ""},
		"连不上":               {TaskOutcome{Status: taskUnavailable}, []UpstreamAnswer{{}}, ""},
		"被取消":               {TaskOutcome{Status: taskCancelled}, nil, ""},
		"找到了":               {TaskOutcome{Status: taskFound, SideFailure: taskPluginError}, answered, ""},
		"归因带在不是失败的结论上不认":    {TaskOutcome{Status: taskRateLimited, Fault: taskFaultScript}, answered, ""},
	}
	for name, c := range cases {
		if got := pluginTaskFault(c.outcome, c.upstream); got != c.want {
			t.Errorf("%s:归因 %q,期望 %q", name, got, c.want)
		}
	}
	for status, want := range map[string]bool{
		taskFound: true, taskInstrumental: true, taskNoLyrics: true, taskNotFound: true,
		taskSkipped: false, taskRateLimited: false, taskUnavailable: false, taskPluginError: false, taskTimeout: false, taskCancelled: false,
	} {
		if pluginTaskSucceeded(status) != want {
			t.Errorf("%s 算不算正常做完:期望 %v", status, want)
		}
	}
	for reason, want := range map[string]bool{
		pluginHostEndMemoryExceeded: true, pluginHostEndMemoryKilled: true,
		pluginHostEndUnresponsive: false, pluginHostEndHeartbeatLost: false, pluginHostEndCrashed: false, pluginHostEndStopped: false,
	} {
		if pluginEndIsMemory(reason) != want {
			t.Errorf("死因 %s 是不是内存超限:期望 %v", reason, want)
		}
	}
	for _, a := range []struct {
		answer    UpstreamAnswer
		unsettled bool
	}{
		{UpstreamAnswer{Status: 200}, false}, {UpstreamAnswer{Status: 301}, false}, {UpstreamAnswer{Status: 404}, false},
		{UpstreamAnswer{Status: 403}, false}, {UpstreamAnswer{Refused: true}, false},
		{UpstreamAnswer{Status: 499}, false}, {UpstreamAnswer{}, true}, {UpstreamAnswer{Throttled: true}, true},
		{UpstreamAnswer{Status: 429}, true}, {UpstreamAnswer{Status: 500}, true}, {UpstreamAnswer{Status: 503}, true},
	} {
		if a.answer.unsettled() != a.unsettled {
			t.Errorf("%+v 算不算没问成:期望 %v", a.answer, a.unsettled)
		}
	}
}

// 账本照任务结论记:正常做完清内存连击;内存超限两样都记;别的出错只记一次出错;不算的不记。
func TestPluginHealthObservesTaskEnds(t *testing.T) {
	clock := newHealthClock()
	l := newTestHealthLedger("", clock)
	end := func(outcome TaskOutcome, upstream ...UpstreamAnswer) twoStageTaskEnd {
		started := clock.now()
		clock.add(time.Second)
		return twoStageTaskEnd{Outcome: outcome, Upstream: upstream, Started: started}
	}
	l.observeTask(healthID, healthDigest, end(TaskOutcome{Status: taskNotFound}, UpstreamAnswer{Status: 404}))
	l.observeTask(healthID, healthDigest, end(TaskOutcome{Status: taskRateLimited, Throttled: true}, UpstreamAnswer{Throttled: true}))
	l.observeTask(healthID, healthDigest, end(TaskOutcome{Status: taskPluginError, Fault: taskFaultScript}, UpstreamAnswer{}))
	if l.peek(healthID) != nil {
		t.Fatalf("不算的结论不留记录:%+v", l.peek(healthID))
	}
	l.observeTask(healthID, healthDigest, end(TaskOutcome{Status: taskPluginError, Fault: taskFaultMemory}))
	if r := l.peek(healthID); r.MemoryStreak != 1 || len(r.Faults) != 1 {
		t.Fatalf("内存超限:连击和出错各记一次:%+v", r)
	}
	l.observeTask(healthID, healthDigest, end(TaskOutcome{Status: taskPluginError, Fault: taskFaultWatchdog}))
	if r := l.peek(healthID); r.MemoryStreak != 1 || len(r.Faults) != 2 {
		t.Fatalf("别的出错不动内存连击:%+v", r)
	}
	l.observeTask(healthID, healthDigest, end(TaskOutcome{Status: taskFound}, UpstreamAnswer{Status: 200}))
	if r := l.peek(healthID); r.MemoryStreak != 0 || len(r.Faults) != 2 {
		t.Fatalf("正常做完:内存连击清零,出错次数留着:%+v", r)
	}
	l.observeTask(healthID, healthDigest, end(TaskOutcome{Status: taskPluginError, Fault: taskFaultMemory}))
	l.observeTask(healthID, healthDigest, end(TaskOutcome{Status: taskPluginError, Fault: taskFaultMemory}))
	if r := l.peek(healthID); r.Disabled == nil || r.Disabled.Reason != pluginAutoDisabledMemory || len(r.Faults) != 3 {
		t.Errorf("连着两次内存超限按内存停用(第二次不再另记一次出错):%+v %+v", r, r.Disabled)
	}
}

// 协议客户端给一次调用的失败定归因。
func TestPluginCallFailureAttribution(t *testing.T) {
	held := &UpstreamAnswer{Throttled: true, RetryAfterSecs: 30}
	plugin := func(code string) *pluginIncomingError {
		return &pluginIncomingError{code: rpcPluginError, pluginCode: code}
	}
	limit := func(name string) *pluginIncomingError {
		return &pluginIncomingError{code: rpcResourceExhausted, data: map[string]json.RawMessage{"limit": json.RawMessage(`"` + name + `"`)}}
	}
	cases := map[string]struct {
		fault  *pluginIncomingError
		held   *UpstreamAnswer
		status string
		want   string
	}{
		"没接住的异常":           {plugin(pluginCodeScriptError), nil, taskPluginError, taskFaultScript},
		"交回来的形状不对":         {plugin("BAD_RESULT"), nil, taskPluginError, taskFaultScript},
		"不认识的代码":           {plugin("WHATEVER"), nil, taskPluginError, taskFaultScript},
		"它报 BAD_RESPONSE":  {plugin(taskBadResponse), nil, taskBadResponse, taskFaultScript},
		"到了截止":             {&pluginIncomingError{code: rpcDeadlineExceeded}, nil, taskTimeout, taskFaultScript},
		"堆过了软线":            {limit(pluginLimitMemory), nil, taskPluginError, taskFaultMemory},
		"执行时间用完":           {limit(pluginLimitJSTime), nil, taskPluginError, taskFaultWatchdog},
		"别的上限":             {limit("inFlightCalls"), nil, taskPluginError, ""},
		"plugin-host 内部错误": {&pluginIncomingError{code: rpcInternalError}, nil, taskPluginError, ""},
		"它报没有":             {plugin(taskNotFound), nil, taskNotFound, ""},
		"它报不问":             {plugin(taskSkipped), nil, taskSkipped, ""},
		"它报被限流":            {plugin(taskRateLimited), nil, taskRateLimited, ""},
		"它报连不上":            {plugin(taskUnavailable), nil, taskUnavailable, ""},
		"它报鉴权被拒":           {plugin(taskAuthFailed), nil, taskAuthFailed, ""},
		"它报要先配置":           {plugin(taskNeedsSetup), nil, taskNeedsSetup, ""},
		"被自己的闸挡下之后没接住":     {plugin(pluginCodeScriptError), held, taskRateLimited, ""},
	}
	for name, c := range cases {
		got := pluginCallFailure(c.fault, c.held, false)
		if got.Status != c.status || got.Fault != c.want {
			t.Errorf("%s:结论 %s 归因 %q,期望 %s %q", name, got.Status, got.Fault, c.status, c.want)
		}
	}
	if pluginLimitMemory != "memory" || pluginLimitJSTime != "jsTime" {
		t.Error("data.limit 的两个取值跟 plugin-host 那头对着")
	}
	host := readSource(t, "internal/pluginhost/runtime.go")
	for _, name := range []string{pluginLimitMemory, pluginLimitJSTime} {
		if !containsCode(host, `resourceLine(owner, "`+name+`",`) {
			t.Errorf("plugin-host 回 -32802 时 data.limit 该有 %q", name)
		}
	}
}

// 调用还在途、对面的进程没了:归因是看门狗;引擎让它收尾的是被取消、不归因;到了截止还没交结果归因是脚本。
func TestPluginInvokeAttribution(t *testing.T) {
	m := rpcTestManifest(t, nil)
	local := twoStageTrack{Title: "Paper Lanterns"}

	p := newRPCPeer(t)
	c := p.startClient(m, pluginHostServices{}, pluginEngineLimits{}, nil)
	done, _ := p.searchAsync(c, context.Background(), c.beginTask(time.Now().Add(time.Minute), false), local)
	p.conn.closeWrite()
	if fault := <-done; fault.Status != taskPluginError || fault.Fault != taskFaultWatchdog {
		t.Errorf("调用在途时连接没了:%+v", fault)
	}

	p = newRPCPeer(t)
	c = p.startClient(m, pluginHostServices{}, pluginEngineLimits{}, nil)
	done, request := p.searchAsync(c, context.Background(), c.beginTask(time.Now().Add(time.Minute), false), local)
	p.send(map[string]any{"id": request["id"], "result": map[string]any{}, "error": map[string]any{"code": -1, "message": "both"}})
	if fault := <-done; fault.Status != taskPluginError || fault.Fault != "" {
		t.Errorf("应答不合规、连接还在:认不出是脚本的错:%+v", fault)
	}

	p = newRPCPeer(t)
	c = p.startClient(m, pluginHostServices{}, pluginEngineLimits{}, nil)
	done, _ = p.searchAsync(c, context.Background(), c.beginTask(time.Now().Add(time.Minute), false), local)
	go c.stop()
	p.reply(p.recvMethod("shutdown"), nil)
	p.recvMethod("exit")
	p.conn.closeWrite()
	if fault := <-done; fault.Status != taskCancelled || fault.Fault != "" {
		t.Errorf("引擎让它收尾:%+v", fault)
	}

	p = newRPCPeer(t)
	c = p.startClient(m, pluginHostServices{}, pluginEngineLimits{MaxResultBytes: 64}, nil)
	done, request = p.searchAsync(c, context.Background(), c.beginTask(time.Now().Add(time.Minute), false), local)
	p.reply(request, map[string]any{"items": []any{}, "padding": strings.Repeat("x", 128)})
	if fault := <-done; fault.Status != taskPluginError || fault.Fault != taskFaultScript {
		t.Errorf("交回来的结果超过上限:%+v", fault)
	}

	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		c := p.startClient(m, pluginHostServices{}, pluginEngineLimits{}, nil)
		ctx, cancel := context.WithTimeout(context.Background(), time.Second)
		defer cancel()
		deadline, _ := ctx.Deadline()
		done, _ := p.searchAsync(c, ctx, c.beginTask(deadline, false), local)
		if fault := <-done; fault.Status != taskTimeout || fault.Fault != taskFaultScript {
			t.Errorf("到了截止脚本还没交结果:%+v", fault)
		}
		cancelled, stop := context.WithCancel(context.Background())
		p2 := newRPCPeer(t)
		c2 := p2.startClient(m, pluginHostServices{}, pluginEngineLimits{}, nil)
		done, _ = p2.searchAsync(c2, cancelled, c2.beginTask(time.Now().Add(time.Minute), false), local)
		stop()
		if fault := <-done; fault.Status != taskCancelled || fault.Fault != "" {
			t.Errorf("这一轮被取消:%+v", fault)
		}
	})
}

// 引擎没让发的 host/fetch(主机不在白名单、超过每次调用的请求数)单独标出;别的没拿到应答的不标。
func TestPluginRefusedFetchesAreMarked(t *testing.T) {
	m := rpcTestManifest(t, map[string]any{"limits": map[string]any{"maxRequestsPerCall": 2}})
	doer := &rpcStubDoer{do: func(context.Context, *pluginHTTPRequest) (*pluginHTTPResponse, error) {
		return nil, context.DeadlineExceeded
	}}
	p := newRPCPeer(t)
	c := p.startClient(m, pluginHostServices{HTTP: doer}, pluginEngineLimits{}, nil)
	task := c.beginTask(time.Now().Add(time.Minute), false)
	_, request := p.searchAsync(c, context.Background(), task, twoStageTrack{Title: "Paper Lanterns"})
	fetch := func(url string) int {
		code, _ := rpcErrorOf(p.ask("host/fetch", map[string]any{"call": rpcCallID(request), "request": map[string]any{"url": url}}))
		return code
	}
	if code := fetch("https://not-listed.example/x"); code != rpcDenied {
		t.Fatalf("白名单外:%d", code)
	}
	if code := fetch("https://lyrics.example/down"); code != rpcTransportFailed {
		t.Fatalf("连不上:%d", code)
	}
	if code := fetch("https://lyrics.example/third"); code != rpcResourceExhausted {
		t.Fatalf("超过每次调用的请求数:%d", code)
	}
	if code := fetch("ftp://lyrics.example/x"); code != rpcInvalidParams {
		t.Fatalf("参数不对:%d", code)
	}
	want := []UpstreamAnswer{{Refused: true}, {}, {Refused: true}, {Refused: true}}
	if got := task.answers(); !slices.Equal(got, want) {
		t.Errorf("上游请求记录:%+v,期望 %+v", got, want)
	}
}

// 两段式适配器把给任务定名的那次失败的归因带进结论;任务结束时交一份(后端没接下的不交);停用着的不接任务。
func TestTwoStageCarriesFaultAndReportsTaskEnds(t *testing.T) {
	var ends []twoStageTaskEnd
	var suspended bool
	backend := &faultBackend{}
	p := newTwoStageProvider(&ProviderDescriptor{Name: "plugin:com.example.flaky"}, backend, TwoStageConfig{
		SelfRequery: true,
		Suspended:   func() bool { return suspended },
		OnTaskEnd:   func(end twoStageTaskEnd) { ends = append(ends, end) },
	})
	q := ProviderQuery{Artist: "Lyrimuse Test Band", Title: "Paper Lanterns", SourceTitle: "Paper Lanterns", DurationSecs: 215}
	ask := func() TaskOutcome {
		_, outcome := p.resolveTask(context.Background(), q, RoundEnv{})
		return outcome
	}

	backend.search = func() ([]TrackItem, error) {
		return nil, &StageError{Status: taskPluginError, Fault: taskFaultScript}
	}
	backend.upstream = []UpstreamAnswer{{Status: 200}}
	before := time.Now()
	if got := ask(); got.Status != taskPluginError || got.Fault != taskFaultScript {
		t.Errorf("搜索没成:%+v", got)
	}
	if len(ends) != 1 || ends[0].Outcome.Fault != taskFaultScript || !slices.Equal(ends[0].Upstream, backend.upstream) || ends[0].Started.Before(before) {
		t.Fatalf("任务结束时交一份:%+v", ends)
	}
	if ends[0].Lookup != "" {
		t.Errorf("不在哪一轮里的任务没有记号:%q", ends[0].Lookup)
	}
	// 同一轮搜索里的两个任务(别名轮换了歌手、换了歌名写法)带同一个记号。
	roundCtx, _ := withLyricSourceRound(context.Background())
	alias := q
	alias.Artist, alias.Title, alias.SourceTitle = "Alias Artist", "Another Spelling", "Another Spelling"
	p.resolveTask(roundCtx, q, RoundEnv{})
	p.resolveTask(roundCtx, alias, RoundEnv{})
	if len(ends) != 3 || ends[1].Lookup == "" || ends[1].Lookup != lyricLookupFrom(roundCtx) || ends[2].Lookup != ends[1].Lookup {
		t.Fatalf("同一轮搜索的几个任务带同一个记号:%q %q", ends[1].Lookup, ends[2].Lookup)
	}
	ends = ends[:1]

	item := TrackItem{ID: "1", Title: "Paper Lanterns", Artist: "Lyrimuse Test Band", DurationSecs: 215}
	backend.search = func() ([]TrackItem, error) { return []TrackItem{item}, nil }
	backend.fetch = func() (*LyricsPayload, error) { return nil, &StageError{Status: taskTimeout, Fault: taskFaultScript} }
	if got := ask(); got.Status != taskTimeout || got.Fault != taskFaultScript {
		t.Errorf("取词超时:%+v", got)
	}
	backend.fetch = func() (*LyricsPayload, error) {
		return nil, &StageError{Status: taskPluginError, Fault: taskFaultMemory}
	}
	if got := ask(); got.Status != taskPluginError || got.Fault != taskFaultMemory {
		t.Errorf("取词时内存超限:%+v", got)
	}
	backend.fetch = func() (*LyricsPayload, error) { return &LyricsPayload{Unusable: true}, nil }
	if got := ask(); got.Status != taskBadResponse || got.Fault != taskFaultScript {
		t.Errorf("交了正文却一行都用不了:%+v", got)
	}
	backend.fetch = func() (*LyricsPayload, error) {
		return nil, &StageError{Status: taskBadResponse, Fault: taskFaultScript}
	}
	if got := ask(); got.Status != taskBadResponse || got.Fault != taskFaultScript {
		t.Errorf("取词报 BAD_RESPONSE:%+v", got)
	}
	backend.fetch = func() (*LyricsPayload, error) { return nil, &StageError{Status: taskUnavailable} }
	if got := ask(); got.Status != taskUnavailable || got.Fault != "" {
		t.Errorf("取词连不上:%+v", got)
	}
	if len(ends) != 6 {
		t.Fatalf("每个任务交一份:%d", len(ends))
	}

	backend.begin = &StageError{Status: taskPluginError, Detail: "plugin host did not start: backing off"}
	if got := ask(); got.Status != taskPluginError || got.Fault != "" || len(ends) != 6 {
		t.Errorf("后端没接下的任务不交、不归因:%+v,交了 %d 份", got, len(ends))
	}
	backend.begin = nil

	suspended = true
	began := backend.begun
	if got := ask(); got.Status != taskSkipped || backend.begun != began || len(ends) != 6 {
		t.Errorf("停用着的不接任务:%+v", got)
	}
}

// 任务到了截止:后端当时正被调着(它报了带归因的超时)才归因;排到时已经过了截止的不归因。
func TestTwoStageTimeoutFault(t *testing.T) {
	timeout := &StageError{Status: taskTimeout, Fault: taskFaultScript}
	for name, c := range map[string]struct {
		round twoStageRoundResult
		want  string
	}{
		"搜索到截止还没回": {twoStageRoundResult{failure: timeout}, taskFaultScript},
		"取词到截止还没回": {twoStageRoundResult{fetched: []twoStageFetched{{err: &StageError{Status: taskNotFound}}, {err: timeout}}}, taskFaultScript},
		"搜索是别的失败":  {twoStageRoundResult{failure: &StageError{Status: taskPluginError, Fault: taskFaultScript}}, ""},
		"超时没带归因":   {twoStageRoundResult{fetched: []twoStageFetched{{err: &StageError{Status: taskTimeout}}}}, ""},
		"取词是别的失败":  {twoStageRoundResult{fetched: []twoStageFetched{{err: &StageError{Status: taskPluginError, Fault: taskFaultScript}}}}, ""},
		"没调到后端":    {twoStageRoundResult{}, ""},
	} {
		if got := c.round.timeoutFault(); got != c.want {
			t.Errorf("%s:%q,期望 %q", name, got, c.want)
		}
	}
	synctest.Test(t, func(t *testing.T) {
		var ends []twoStageTaskEnd
		backend := &faultBackend{}
		p := newTwoStageProvider(&ProviderDescriptor{Name: "plugin:com.example.slow"}, backend, TwoStageConfig{
			SelfRequery: true, Deadline: time.Second, OnTaskEnd: func(end twoStageTaskEnd) { ends = append(ends, end) },
		})
		backend.searchCtx = func(ctx context.Context) ([]TrackItem, error) {
			<-ctx.Done()
			return nil, &StageError{Status: taskTimeout, Fault: taskFaultScript}
		}
		q := ProviderQuery{Artist: "Lyrimuse Test Band", Title: "Paper Lanterns", SourceTitle: "Paper Lanterns", DurationSecs: 215}
		if _, got := p.resolveTask(context.Background(), q, RoundEnv{}); got.Status != taskTimeout || got.Fault != taskFaultScript {
			t.Errorf("到截止时后端正被调着:%+v", got)
		}
		ctx, cancel := context.WithCancel(context.Background())
		backend.searchCtx = func(ctx context.Context) ([]TrackItem, error) {
			cancel()
			<-ctx.Done()
			return nil, &StageError{Status: taskCancelled}
		}
		if _, got := p.resolveTask(ctx, q, RoundEnv{}); got.Status != taskCancelled || got.Fault != "" {
			t.Errorf("这一轮被取消:%+v", got)
		}
		if len(ends) != 2 || ends[1].Outcome.Status != taskCancelled {
			t.Errorf("两个任务各交一份:%+v", ends)
		}
	})
}

// faultBackend 是照给的函数应答的两段式后端。
type faultBackend struct {
	begin     error
	begun     int
	search    func() ([]TrackItem, error)
	searchCtx func(ctx context.Context) ([]TrackItem, error)
	fetch     func() (*LyricsPayload, error)
	upstream  []UpstreamAnswer
}

func (b *faultBackend) BeginTask(context.Context, twoStageTrack) (SearchFetchTask, error) {
	if b.begin != nil {
		return nil, b.begin
	}
	b.begun++
	return faultTask{b}, nil
}

type faultTask struct{ b *faultBackend }

func (t faultTask) Search(ctx context.Context, _ *TwoStageQuery) ([]TrackItem, error) {
	if t.b.searchCtx != nil {
		return t.b.searchCtx(ctx)
	}
	return t.b.search()
}
func (t faultTask) CanFetch() bool { return true }
func (t faultTask) Fetch(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error) {
	return t.b.fetch()
}
func (t faultTask) Upstream() []UpstreamAnswer    { return slices.Clone(t.b.upstream) }
func (t faultTask) NoteRateLimited(time.Duration) {}
func (t faultTask) End()                          {}

// ---- 经总管走一遍 ----

// healthPlugins:一套假进程的总管,自动停用的账本接在 path 上(空 = 只在内存里)、用假时钟。
func healthPlugins(t *testing.T, script sourceScript, path string, clock *healthClock) *managedPlugins {
	t.Helper()
	mp := newManagedPlugins(t, script)
	mp.manager.health = newPluginHealthLedger(path, mp.manager.logf)
	mp.manager.health.now = clock.now
	return mp
}

func (mp *managedPlugins) outcome(id string) TaskOutcome {
	mp.t.Helper()
	plugin := mp.manager.loaded[id]
	if plugin == nil {
		mp.t.Fatalf("%s 没登记着", id)
	}
	return plugin.provider.(*twoStageProvider).lastOutcome()
}

// healthLookups:测试里的各轮搜索,第 n 轮的 ctx 每次要都是同一个。
var healthLookups sync.Map

// askPluginSong 经当前生效的登记表问这个插件一首歌,算在第 n 轮搜索里;n 相同就是同一轮(同一首歌的别名轮、补查轮)。
func askPluginSong(source string, n int) SourceResult {
	fresh, _ := withLyricSourceRound(context.Background())
	ctx, _ := healthLookups.LoadOrStore(n, fresh)
	return lyricProviders().provider(source).Resolve(ctx.(context.Context),
		ProviderQuery{Artist: "Lyrimuse Test Band", Title: "Song " + strconv.Itoa(n), DurationSecs: 215}, RoundEnv{})
}

func scriptErrors(calls *int) sourceScript {
	return sourceScript{call: func(p *rpcPeer, request map[string]any) {
		*calls++
		p.fail(request, rpcPluginError, map[string]any{"code": pluginCodeScriptError})
	}}
}

// 每次都抛异常的脚本:第 5 次之后还登记着,第 6 次之后停用;之后不再问它、不再拉进程,进程收掉,状态文件标出原因;
// 引擎重启之后还停用着;开关关了再开恢复,计数清零。
func TestLyricPluginIsAutoDisabledAfterRepeatedErrors(t *testing.T) {
	const id, source = "com.example.flaky", "plugin:com.example.flaky"
	clock := newHealthClock()
	path := filepath.Join(t.TempDir(), pluginHealthFileName)
	calls := 0
	mp := healthPlugins(t, scriptErrors(&calls), path, clock)
	pluginFixture{id: id}.install(t, mp.root, "")
	pluginFixture{id: "com.example.fine"}.install(t, mp.root, "")
	mp.switchOn(id, "com.example.fine")
	mp.manager.reconcile()
	for i := 1; i <= pluginFaultLimit; i++ {
		askPluginSong(source, i)
		clock.add(time.Minute)
		mp.manager.reconcile()
		if got := mp.outcome(id); got.Status != taskPluginError || got.Fault != taskFaultScript {
			t.Fatalf("第 %d 次:%+v", i, got)
		}
		if mp.entry(id).State != "loaded" {
			t.Fatalf("第 %d 首歌出错之后还该登记着", i)
		}
	}
	// 同一轮搜索里再问一遍(别名轮、补查轮):照样出错,但不加数。
	for i := 1; i <= pluginFaultLimit; i++ {
		askPluginSong(source, i)
	}
	mp.manager.reconcile()
	if calls != 2*pluginFaultLimit || mp.hosts.launched() != 1 || mp.entry(id).State != "loaded" || len(mp.manager.health.peek(id).Faults) != pluginFaultLimit {
		t.Fatalf("前提:问了 %d 次、拉了 %d 个进程、记了 %d 次出错", calls, mp.hosts.launched(), len(mp.manager.health.peek(id).Faults))
	}
	calls = pluginFaultLimit
	provider := mp.manager.loaded[id].provider
	askPluginSong(source, pluginFaultLimit+1)
	// 总管还没对账:来源还登记着,但已经不接任务。
	if got, _ := provider.(*twoStageProvider).resolveTask(context.Background(), ProviderQuery{Title: "Paper Lanterns", SourceTitle: "Paper Lanterns"}, RoundEnv{}); got.lyr != "" || calls != pluginFaultLimit+1 {
		t.Errorf("第 6 次之后、对账之前也不再问它:问了 %d 次", calls)
	}
	if got := provider.(*twoStageProvider).lastOutcome(); got.Status != taskSkipped {
		t.Errorf("停用着的来源这一轮按不问记:%+v", got)
	}
	mp.manager.reconcile()
	entry := mp.entry(id)
	if entry.State != "not_loaded" || entry.Reason != pluginNotLoadedAutoDisabled || entry.Detail != pluginAutoDisabledErrors || entry.Host != nil {
		t.Fatalf("状态文件该标出自动停用和原因:%+v", entry)
	}
	if lyricProviders().descriptor(source) != nil || !slices.Equal(registeredPlugins(), []string{"plugin:com.example.fine"}) {
		t.Errorf("停用的从登记表里撤掉,别的插件不动:%v", registeredPlugins())
	}
	if !mp.hosts.handle(0).exited() || mp.hosts.handle(0).wasKilled() {
		t.Error("它的进程该收尾退出")
	}
	if !slices.ContainsFunc(mp.logs(), func(line string) bool {
		return strings.HasPrefix(line, "lyrics: plugin:"+id+" auto-disabled (errors)")
	}) {
		t.Errorf("停用时记一行日志:%v", mp.logs())
	}
	for range 3 {
		clock.add(time.Hour)
		mp.manager.reconcile()
	}
	if mp.hosts.launched() != 1 || calls != pluginFaultLimit+1 || mp.entry(id).Reason != pluginNotLoadedAutoDisabled {
		t.Errorf("停用之后不再拉进程、不随时间恢复:拉了 %d 个,问了 %d 次", mp.hosts.launched(), calls)
	}

	// 引擎重启:另一个总管接同一个插件目录和同一份记录。
	restarted := healthPlugins(t, scriptErrors(&calls), path, clock)
	restarted.manager.dir = mp.root
	restarted.switchOn(id, "com.example.fine")
	restarted.manager.reconcile()
	if e := restarted.entry(id); e.Reason != pluginNotLoadedAutoDisabled || e.Detail != pluginAutoDisabledErrors || restarted.manager.loaded[id] != nil {
		t.Fatalf("重启之后还停用着:%+v", e)
	}
	if restarted.hosts.launched() != 0 {
		t.Error("重启之后不拉停用着的插件的进程")
	}
	restarted.manager.shutDown()

	// 用户把它的开关关掉再打开:恢复,从头数。
	mp.manager.reconcile()
	mp.switchOn("com.example.fine")
	mp.manager.reconcile()
	if mp.entry(id).Reason != pluginNotLoadedDisabled || mp.manager.health.peek(id) != nil {
		t.Fatalf("开关关掉:记录丢掉:%+v", mp.entry(id))
	}
	mp.switchOn(id, "com.example.fine")
	mp.manager.reconcile()
	if mp.entry(id).State != "loaded" {
		t.Fatalf("再打开:恢复加载:%+v", mp.entry(id))
	}
	for i := 1; i <= pluginFaultLimit; i++ {
		askPluginSong(source, 100+i)
		mp.manager.reconcile()
		if mp.entry(id).State != "loaded" {
			t.Fatalf("恢复之后计数清零,第 %d 首歌出错不该停用", i)
		}
	}
	if mp.hosts.launched() != 2 {
		t.Errorf("恢复之后用到时另拉一个进程:%d", mp.hosts.launched())
	}
}

// 内容换了(检查更新装了新脚本、重新确认、App 写了恢复标记)就恢复;它的开关关了再开也恢复,只开着它一个、关掉之后
// 总管不再扫目录时一样。
func TestLyricPluginAutoDisableFollowsTheInstalledFiles(t *testing.T) {
	const id, source = "com.example.flaky", "plugin:com.example.flaky"
	clock := newHealthClock()
	calls := 0
	mp := healthPlugins(t, scriptErrors(&calls), "", clock)
	disable := func() {
		t.Helper()
		for n := range pluginFaultLimit + 1 {
			askPluginSong(source, n)
		}
		mp.manager.reconcile()
		if mp.entry(id).Reason != pluginNotLoadedAutoDisabled {
			t.Fatalf("前提:停用着:%+v", mp.entry(id))
		}
	}
	pluginFixture{id: id}.install(t, mp.root, "")
	mp.switchOn(id)
	mp.manager.reconcile()
	disable()

	mp.settings.Store(&lyricPluginSettings{})
	mp.manager.reconcile()
	if mp.manager.isActive() || mp.manager.health.peek(id) != nil {
		t.Fatalf("唯一开着的那个关掉:总管收摊,它的记录丢掉:%+v", mp.manager.health.peek(id))
	}
	mp.switchOn(id)
	mp.manager.reconcile()
	if mp.entry(id).State != "loaded" {
		t.Fatalf("开关关了再开:恢复:%+v", mp.entry(id))
	}
	disable()

	// meta.json 多了一项(App 在用户再打开开关时写的 resumedAt):指纹变了,恢复。
	pluginFixture{id: id, meta: map[string]any{"resumedAt": "2026-11-27T12:00:00Z"}}.install(t, mp.root, "")
	mp.manager.reconcile()
	if mp.entry(id).State != "loaded" || mp.manager.health.peek(id) != nil {
		t.Fatalf("meta.json 变了:恢复、记录丢掉:%+v", mp.entry(id))
	}
	if !slices.ContainsFunc(mp.logs(), func(line string) bool {
		return line == "lyrics: plugin:"+id+" is no longer auto-disabled: its files changed"
	}) {
		t.Errorf("恢复时记一行日志:%v", mp.logs())
	}
	disable()

	// 脚本内容换了(更新)。
	pluginFixture{id: id, body: "module.exports = { lyrics: { async search() { return [] } } }; // 2"}.install(t, mp.root, "")
	mp.manager.reconcile()
	if mp.entry(id).State != "loaded" {
		t.Fatalf("脚本换了:恢复:%+v", mp.entry(id))
	}
	disable()

	// 目录删了再装回同一份:记录跟着目录没了,不带着停用回来。
	if err := os.RemoveAll(filepath.Join(mp.root, id)); err != nil {
		t.Fatal(err)
	}
	mp.manager.reconcile()
	if mp.manager.health.peek(id) != nil {
		t.Fatal("目录删了:记录丢掉")
	}
	pluginFixture{id: id, body: "module.exports = { lyrics: { async search() { return [] } } }; // 2"}.install(t, mp.root, "")
	mp.manager.reconcile()
	if mp.entry(id).State != "loaded" {
		t.Errorf("装回来是好的:%+v", mp.entry(id))
	}
}

// 停用着的不占同时加载的名额;别的原因没过关的照它自己的原因显示。
func TestAutoDisabledPluginsDoNotCountTowardTheLimit(t *testing.T) {
	root := t.TempDir()
	clock := newHealthClock()
	l := newTestHealthLedger("", clock)
	var on []string
	for i := range pluginMaxLoaded + 1 {
		id := "com.example.p" + string(rune('a'+i))
		pluginFixture{id: id}.install(t, root, "")
		on = append(on, id)
	}
	first := scanInstalledPlugins(root, pluginsOn(on...), nil, l)
	if first[pluginMaxLoaded].Reason != pluginNotLoadedOverLimit {
		t.Fatalf("前提:第 11 个超过上限:%+v", first[pluginMaxLoaded])
	}
	for range pluginFaultLimit + 1 {
		l.noteFault(on[0], first[0].Digest, "")
	}
	known := map[string]*installedPlugin{}
	for _, p := range first {
		known[p.Dir] = p
	}
	second := scanInstalledPlugins(root, pluginsOn(on...), known, l)
	if second[0].Reason != pluginNotLoadedAutoDisabled || second[0].Detail != pluginAutoDisabledErrors || second[0].Manifest == nil {
		t.Fatalf("停用着的标出来:%+v", second[0])
	}
	if !second[pluginMaxLoaded].loadable() {
		t.Errorf("停用着的不占名额,第 11 个该能加载:%+v", second[pluginMaxLoaded])
	}
	for _, p := range second {
		known[p.Dir] = p
	}
	l.forget(on[0])
	third := scanInstalledPlugins(root, pluginsOn(on...), known, l)
	if !third[0].loadable() || third[pluginMaxLoaded].Reason != pluginNotLoadedOverLimit {
		t.Errorf("恢复之后重新占名额:%+v %+v", third[0], third[pluginMaxLoaded])
	}

	// 文件被改坏的:照它自己的原因显示,记录留着。
	for range pluginFaultLimit + 1 {
		l.noteFault(on[1], first[1].Digest, "")
	}
	if err := os.WriteFile(filepath.Join(root, on[1], pluginScriptFileName), []byte("changed"), 0o644); err != nil {
		t.Fatal(err)
	}
	if got := scanInstalledPlugins(root, pluginsOn(on...), nil, l)[1]; got.Reason != pluginNotLoadedSHA256 || l.peek(on[1]) == nil {
		t.Errorf("没过关的照它自己的原因:%+v", got)
	}
	// 开关没开的:记录丢掉。
	if scanInstalledPlugins(root, pluginsOn(on[2:]...), nil, l); l.peek(on[1]) != nil {
		t.Error("开关没开的丢掉它的记录")
	}
	// 目录读不出来时不动记录。
	l.noteFault(on[3], "x", "")
	if scanInstalledPlugins(filepath.Join(root, "missing"), pluginsOn(on...), nil, l) != nil || l.peek(on[3]) == nil {
		t.Error("插件目录读不出来时不清记录")
	}
}

// 进程连着两次因为内存超限结束:按内存停用;中间隔一次正常做完的不停;换成别的死因只按出错数。
func TestLyricPluginIsAutoDisabledAfterTwoMemoryOverruns(t *testing.T) {
	const id, source = "com.example.hog", "plugin:com.example.hog"
	run := func(t *testing.T, codes []int) (*managedPlugins, *healthClock) {
		clock := newHealthClock()
		var mp *managedPlugins
		step := 0
		mp = healthPlugins(t, sourceScript{call: func(p *rpcPeer, request map[string]any) {
			code := codes[min(step, len(codes)-1)]
			step++
			if code == 0 {
				p.reply(request, map[string]any{"items": []any{}})
				return
			}
			mp.hosts.handleOf(p).die(code)
		}}, "", clock)
		pluginFixture{id: id}.install(t, mp.root, "")
		mp.switchOn(id)
		mp.manager.reconcile()
		for n := range codes {
			askPluginSong(source, n)
			synctest.Wait()
			// 过了退避再问下一次。
			time.Sleep(pluginHostBackoffMax)
			clock.add(time.Second)
			mp.manager.reconcile()
		}
		return mp, clock
	}
	synctest.Test(t, func(t *testing.T) {
		mp, _ := run(t, []int{pluginHostExitMemory, pluginHostExitMemory})
		if e := mp.entry(id); e.Reason != pluginNotLoadedAutoDisabled || e.Detail != pluginAutoDisabledMemory {
			t.Errorf("连着两次内存超限:%+v", e)
		}
		if mp.hosts.launched() != 2 {
			t.Errorf("拉了 %d 个进程", mp.hosts.launched())
		}
	})
	synctest.Test(t, func(t *testing.T) {
		// 假后端答空结果、一个请求都没发,结论是 SKIPPED,不算正常做完;用 404 的上游请求让它成为「答了没有」太绕,
		// 这里直接看连击被别的死因隔开时不清零。
		mp, _ := run(t, []int{pluginHostExitMemory, pluginHostExitUnresponsive})
		if e := mp.entry(id); e.State != "loaded" {
			t.Errorf("一次内存超限加一次别的死因不停用:%+v", e)
		}
		if r := mp.manager.health.peek(id); r == nil || r.MemoryStreak != 1 || len(r.Faults) != 2 {
			t.Errorf("各记各的:%+v", r)
		}
	})
	synctest.Test(t, func(t *testing.T) {
		mp, _ := run(t, []int{pluginHostExitMemory})
		mp.manager.health.noteSuccess(id)
		askPluginSong(source, 9)
		synctest.Wait()
		mp.manager.reconcile()
		if e := mp.entry(id); e.State != "loaded" {
			t.Errorf("中间隔一次正常做完的不停用:%+v", e)
		}
	})
}

// 不计数的总管(设置页「测试」的子命令):出多少错都不停用;但别的进程记下的停用它照样认。
func TestLyricPluginFaultsAreNotCountedWhenObservingIsOff(t *testing.T) {
	const id, source = "com.example.flaky", "plugin:com.example.flaky"
	clock := newHealthClock()
	path := filepath.Join(t.TempDir(), pluginHealthFileName)
	calls := 0
	mp := healthPlugins(t, scriptErrors(&calls), path, clock)
	mp.manager.observe = false
	pluginFixture{id: id}.install(t, mp.root, "")
	mp.switchOn(id)
	mp.manager.reconcile()
	for n := range 2 * (pluginFaultLimit + 1) {
		askPluginSong(source, n)
	}
	mp.manager.reconcile()
	if mp.entry(id).State != "loaded" || mp.manager.health.peek(id) != nil || calls != 2*(pluginFaultLimit+1) {
		t.Fatalf("不计数时出多少错都不停用:%+v", mp.entry(id))
	}
	if mp.manager.loaded[id].supervisor.onEndReason != nil {
		t.Error("不计数时进程的死因也不接")
	}
	other := newTestHealthLedger(path, clock)
	for range pluginFaultLimit + 1 {
		other.noteFault(id, mp.manager.loaded[id].digest, "")
	}
	before := calls
	askPlugin(source)
	if calls != before {
		t.Error("别的进程记下的停用,这边马上不再问")
	}
	mp.manager.reconcile()
	if mp.entry(id).Reason != pluginNotLoadedAutoDisabled {
		t.Errorf("别的进程记下的停用照样认:%+v", mp.entry(id))
	}
}

// 接线:常驻进程和手动搜索把记录存在数据目录下引擎自己的文件里;plugin-test / plugin-validate 不接账本;
// 刚停用时叫常驻的总管马上对一遍。
func TestPluginHealthWiring(t *testing.T) {
	loader := readSource(t, "pluginloader.go")
	for _, want := range []string{
		"newLyricPluginManager(configFilePath(pluginsDirName), configFilePath(pluginStatusFileName), pluginHealthFilePath())",
		`newLyricPluginManager(configFilePath(pluginsDirName), "", pluginHealthFilePath())`,
		"m.health.onDisabled = kickLyricPlugins",
		"m.observe = observe",
		"m.scan(m.dir, settings.On, previous, m.health)",
		"scan: scanInstalledPlugins,",
		"m.health.retain(nil)",
	} {
		if countCode(loader, want) != 1 {
			t.Errorf("pluginloader.go 该有且只有一处:%s", want)
		}
	}
	for _, file := range []string{"plugintestcli.go", "plugintestbatch.go", "plugintoolhost.go", "pluginvalidatecli.go"} {
		src := readSource(t, file)
		for _, banned := range []string{"pluginHealthLedger", "OnTaskEnd", "observeTask", "onEndReason"} {
			if containsCode(src, banned) {
				t.Errorf("%s 不该接自动停用的账本(%s):开发者调试时会连着出错", file, banned)
			}
		}
	}
	t.Setenv("LYRIMUSE_CONFIG_DIR", t.TempDir())
	if got := pluginHealthFilePath(); got != configFilePath(pluginHealthFileName) || !filepath.IsAbs(got) {
		t.Errorf("记录存在数据目录下:%q", got)
	}
	// forgetPluginSourceState(来源撤掉登记时清出站状态)不碰账本:被自动停用的插件也走那里。
	_, body, _ := strings.Cut(loader, "\nfunc forgetPluginSourceState(")
	if body, _, _ = strings.Cut(body, "\n}\n"); body == "" || strings.Contains(body, "health") {
		t.Error("forgetPluginSourceState 不该清自动停用的记录")
	}
}

// ---- 按天额度留给前台 ----

func TestPluginDayQuotaLeft(t *testing.T) {
	now := time.Date(2026, 11, 27, 10, 0, 0, 0, time.UTC)
	midnight := time.Date(2026, 11, 28, 0, 0, 0, 0, time.UTC)
	cases := map[string]struct {
		header    []string
		remaining int
		resetAt   time.Time
		ok        bool
	}{
		"剩余和多少秒后重置":      {[]string{"X-RateLimit-Remaining-Day", "42", "X-RateLimit-Reset-Day", "3600"}, 42, now.Add(time.Hour), true},
		"重置写的是 unix 秒":   {[]string{"X-RateLimit-Remaining-Day", "7", "X-RateLimit-Reset-Day", "1795780800"}, 7, time.Unix(1795780800, 0), true},
		"没写重置按 UTC 零点":   {[]string{"X-RateLimit-Remaining-Day", "7"}, 7, midnight, true},
		"重置读不懂按 UTC 零点":  {[]string{"X-RateLimit-Remaining-Day", "7", "X-RateLimit-Reset-Day", "soon"}, 7, midnight, true},
		"重置离谱地远按 UTC 零点": {[]string{"X-RateLimit-Remaining-Day", "7", "X-RateLimit-Reset-Day", "999999"}, 7, midnight, true},
		"剩余是 0":          {[]string{"X-RateLimit-Remaining-Day", "0", "X-RateLimit-Reset-Day", "60"}, 0, now.Add(time.Minute), true},
		"剩余是负数按 0":       {[]string{"X-RateLimit-Remaining-Day", "-3"}, 0, midnight, true},
		"剩余带小数":          {[]string{"X-RateLimit-Remaining-Day", "12.9"}, 12, midnight, true},
		"没报按天的剩余":        {[]string{"X-RateLimit-Remaining", "3", "X-RateLimit-Reset-Day", "60"}, 0, time.Time{}, false},
		"剩余读不懂":          {[]string{"X-RateLimit-Remaining-Day", "plenty"}, 0, time.Time{}, false},
		"剩余是 NaN":        {[]string{"X-RateLimit-Remaining-Day", "NaN"}, 0, time.Time{}, false},
	}
	for name, c := range cases {
		remaining, resetAt, ok := pluginDayQuotaLeft(dayQuotaHeader(c.header...), now)
		if remaining != c.remaining || !resetAt.Equal(c.resetAt) || ok != c.ok {
			t.Errorf("%s:%d %v %v,期望 %d %v %v", name, remaining, resetAt, ok, c.remaining, c.resetAt, c.ok)
		}
	}
	if time.Unix(1795780800, 0).Sub(now) > sourceDayQuotaMaxPause {
		t.Fatal("前提:那个 unix 时刻在 25 小时以内")
	}
}

// 对方报的每日额度剩得不多:后台请求挡下(-32805 的 budget,多久之后放行是到重置时刻)、前台照发;剩得多不挡;
// 过了重置时刻恢复;剩余为 0 时照旧进冷却(前台也不发);留量跟内置来源是同一个数。
func TestPluginOutboundKeepsTheLastOfTheDailyQuotaForForeground(t *testing.T) {
	resetSourceDayQuotaForTest(t)
	_, clock := useFreshOutboundState(t)
	useFreshLyricSourceSlots(t)
	o := newPluginOutbound(pluginTestSource, pluginTestLimits())
	other := newPluginOutbound("plugin:org.example.other", pluginTestLimits())
	admit := func(o *pluginOutbound, background bool) *pluginThrottledError {
		_, denied := o.Admit(clock.now(), background, time.Minute)
		return denied
	}
	header := func(remaining int) http.Header {
		return dayQuotaHeader("X-RateLimit-Remaining-Day", strconv.Itoa(remaining), "X-RateLimit-Reset-Day", "7200")
	}
	if pluginDayQuotaReserve != megalobizDayQuotaReserve || rpcTestManifest(t, nil).descriptor().DayQuotaReserve != megalobizDayQuotaReserve {
		t.Fatal("留量跟内置来源用同一个数,登记在描述符上")
	}

	o.Observe(clock.now(), 200, header(pluginDayQuotaReserve+1))
	if denied := admit(o, true); denied != nil {
		t.Fatalf("剩得比留量多,后台不挡:%+v", denied)
	}
	o.Observe(clock.now(), 200, header(pluginDayQuotaReserve))
	denied := admit(o, true)
	if denied == nil || denied.Reason != pluginThrottleBudget || denied.RetryAfter != 2*time.Hour {
		t.Fatalf("剩到留量,后台挡下、到重置时刻放行:%+v", denied)
	}
	if wire := pluginThrottledWireError(denied); wire.Code != rpcThrottled || wire.Data["reason"] != pluginThrottleBudget {
		t.Errorf("挡下的请求回 -32805:%+v", wire)
	}
	if denied := admit(o, false); denied != nil {
		t.Fatalf("前台照发:%+v", denied)
	}
	if _, cooling := sharedLyricSourceBreaker().coolingDown(pluginTestSource); cooling {
		t.Error("剩得不多不是冷却")
	}
	if denied := admit(other, true); denied != nil {
		t.Errorf("别的插件不受影响:%+v", denied)
	}
	clock.add(2*time.Hour - time.Second)
	if denied := admit(o, true); denied == nil || denied.RetryAfter != time.Second {
		t.Errorf("重置之前一直挡着:%+v", denied)
	}
	clock.add(time.Second)
	if denied := admit(o, true); denied != nil {
		t.Errorf("过了重置时刻恢复:%+v", denied)
	}

	o.Observe(clock.now(), 200, header(0))
	for _, background := range []bool{true, false} {
		if denied := admit(o, background); denied == nil || denied.Reason != pluginThrottleCooldown || denied.RetryAfter != 2*time.Hour {
			t.Errorf("剩余为 0 照旧进冷却,前台也不发(后台=%v):%+v", background, denied)
		}
	}
	if _, paused := sourceDayQuotaPausedFor(pluginTestSource, clock.now()); paused {
		t.Error("插件用完之后的停由它自己的冷却管,不记进每日额度的「停到什么时候」")
	}
	// 不带按天额度头的应答不动记录。
	sharedLyricSourceBreaker().forgetSource(pluginTestSource)
	o.Observe(clock.now(), 200, http.Header{})
	if denied := admit(o, true); denied == nil || denied.Reason != pluginThrottleBudget {
		t.Errorf("没带额度头的应答不清掉记下的剩余:%+v", denied)
	}
	// 来源撤掉登记时连每日额度的记录一起清。
	forgetPluginSourceState(pluginTestSource)
	if denied := admit(o, true); denied != nil {
		t.Errorf("撤掉之后记录清掉:%+v", denied)
	}
}

// 出站闸那一头(doHTTPTracked 里的 hostGuard.admit)对登记着的插件同样拦后台;请求真的被它拦下时也回 budget。
func TestPluginDayQuotaAlsoHoldsAtTheOutboundGuard(t *testing.T) {
	resetSourceDayQuotaForTest(t)
	guard, clock := useFreshOutboundState(t)
	useFreshLyricSourceSlots(t)
	m := rpcTestManifest(t, nil)
	source := m.sourceName()
	if err := setDynamicLyricProviders([]LyricProvider{newPluginLyricProvider(newPluginSource(m, "", nil, pluginHostServices{}, pluginEngineLimits{}))}); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { setDynamicLyricProviders(nil) })
	o := newPluginOutbound(source, m.Limits)
	o.Observe(clock.now(), 200, dayQuotaHeader("X-RateLimit-Remaining-Day", "3", "X-RateLimit-Reset-Day", "600"))
	const url = "https://lyrics.example/search"
	background := withOutboundSourceTag(withBackgroundOutbound(context.Background()), source)
	if err := guard.admit(mustReq(t, background, "GET", url)); err == nil {
		t.Error("出站闸也拦后台")
	}
	if err := guard.admit(mustReq(t, withOutboundSourceTag(context.Background(), source), "GET", url)); err != nil {
		t.Errorf("出站闸放前台:%v", err)
	}
	req := pluginHop(t, "GET", url, "lyrics.example")
	req.Background = true
	if held := o.heldBack(req, errHostGuarded); held.Reason != pluginThrottleBudget || held.RetryAfter != 10*time.Minute {
		t.Errorf("被出站闸拦下时回 budget 和离重置多久:%+v", held)
	}
}

// 记录落在跟内置来源同一份每日额度文件里:重启记得,几个进程共用;撤掉来源时文件里的那一份也删。
func TestPluginDayQuotaIsPersistedAndShared(t *testing.T) {
	resetSourceDayQuotaForTest(t)
	_, clock := useFreshOutboundState(t)
	path := filepath.Join(t.TempDir(), sourceDayQuotaFileName)
	useSourceDayQuotaFile(path)
	o := newPluginOutbound(pluginTestSource, pluginTestLimits())
	o.Observe(clock.now(), 200, dayQuotaHeader("X-RateLimit-Remaining-Day", "5", "X-RateLimit-Reset-Day", "3600"))
	noteSourceDayQuota(lyricSourceMegalobiz, 200, dayQuotaHeader("X-RateLimit-Remaining-Day", "5", "X-RateLimit-Reset-Day", "3600"), clock.now())
	raw, err := os.ReadFile(path)
	if err != nil || !strings.Contains(string(raw), pluginTestSource) {
		t.Fatalf("剩到留量以下时落盘:%s %v", raw, err)
	}

	resetSourceDayQuotaForTest(t)
	if _, denied := o.Admit(clock.now(), true, time.Minute); denied != nil {
		t.Fatal("前提:换成空的")
	}
	useSourceDayQuotaFile(path)
	if _, denied := o.Admit(clock.now(), true, time.Minute); denied == nil || denied.Reason != pluginThrottleBudget {
		t.Errorf("重启 / 另一个进程读回来照样挡后台:%+v", denied)
	}
	forgetPluginSourceState(pluginTestSource)
	raw, err = os.ReadFile(path)
	if err != nil || strings.Contains(string(raw), pluginTestSource) || !strings.Contains(string(raw), lyricSourceMegalobiz) {
		t.Errorf("撤掉来源时文件里它那一份删掉,别的来源留着:%s %v", raw, err)
	}
	resetSourceDayQuotaForTest(t)
	useSourceDayQuotaFile(path)
	if _, denied := o.Admit(clock.now(), true, time.Minute); denied != nil {
		t.Errorf("删掉之后别的进程也读不到:%+v", denied)
	}
	if !sourceDayQuotaLow(lyricSourceMegalobiz, clock.now()) {
		t.Error("内置来源的记录不受影响")
	}
}

// App 移除来源时(勾没勾「同时清除」都一样)它自动停用的记录当场丢掉;勾了的那一路另把每日额度文件里它那一份删掉。
// 别的来源的记录不动。一个插件都没开、没有常驻的总管在扫目录时也是这样。
func TestRemovingAPluginSourceDropsItsHealthAndDayQuotaRecords(t *testing.T) {
	for _, op := range []string{"purge_plugin_source", "forget_plugin_source"} {
		t.Run(op, func(t *testing.T) {
			resetSourceDayQuotaForTest(t)
			dir, _ := setUpPluginSourcePurge(t, map[string]enrichEntry{})
			clock := newHealthClock()
			health := filepath.Join(dir, pluginHealthFileName)
			gone, kept := strings.TrimPrefix(purgeSource, pluginSourcePrefix), strings.TrimPrefix(purgeSibling, pluginSourcePrefix)
			l := newTestHealthLedger(health, clock)
			for range pluginFaultLimit + 1 {
				l.noteFault(gone, healthDigest, "")
			}
			l.noteFault(kept, healthDigest, "")
			quota := filepath.Join(dir, sourceDayQuotaFileName)
			reset := strconv.FormatInt(time.Now().Add(time.Hour).Unix(), 10)
			record := `{"remaining":5,"reset_at":` + reset + `,"seen_at":1}`
			if err := os.WriteFile(quota, []byte(`{"`+purgeSource+`":`+record+`,"`+purgeSibling+`":`+record+`}`), 0o644); err != nil {
				t.Fatal(err)
			}
			if res := purgeEdit(op, purgeSource); !res.OK {
				t.Fatalf("%s 没成:%+v", op, res)
			}
			after := newTestHealthLedger(health, clock)
			if after.peek(gone) != nil || after.peek(kept) == nil {
				t.Errorf("移除的来源的记录丢掉,别的来源的留着:%+v %+v", after.peek(gone), after.peek(kept))
			}
			raw, err := os.ReadFile(quota)
			if err != nil || !strings.Contains(string(raw), `"`+purgeSibling+`"`) {
				t.Fatalf("别的来源的每日额度记录留着:%s %v", raw, err)
			}
			if has := strings.Contains(string(raw), `"`+purgeSource+`"`); has != (op == "forget_plugin_source") {
				t.Errorf("每日额度文件里它那一份:只有清歌词的那一路删(跟小时额度文件同一处),现在在不在=%v", has)
			}
		})
	}
	if forgetPluginHealthRecord("megalobiz") || forgetPluginHealthRecord("plugin:com.example.never-seen") {
		t.Error("不是插件来源、没有记录的:什么都不做")
	}
}
