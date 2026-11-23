package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"testing/synctest"
	"time"
)

// fakeHostHandle 是测试里假的 plugin-host 进程:连接是一条内存连接(另一头由 sourceScript 演),什么时候退出、以什么
// 退出码退出由测试定。都在 synctest 气泡里用。
type fakeHostHandle struct {
	*ppEngineTransport
	peer *rpcPeer
	pid  int

	once sync.Once
	done chan struct{}
	exit pluginHostExit
	// closeCode:引擎正常关掉连接时它以什么退出码退出。
	closeCode atomic.Int32
}

func (h *fakeHostHandle) Pid() int              { return h.pid }
func (h *fakeHostHandle) Done() <-chan struct{} { return h.done }
func (h *fakeHostHandle) Exit() pluginHostExit  { return h.exit }

func (h *fakeHostHandle) finish(exit pluginHostExit) {
	h.once.Do(func() {
		h.exit = exit
		close(h.done)
	})
}

// die:进程自己以 code 退出,它那一头的输出随之到头。
func (h *fakeHostHandle) die(code int) {
	h.finish(pluginHostExit{Code: code})
	h.peer.conn.closeWrite()
}

func (h *fakeHostHandle) Close() error {
	err := h.ppEngineTransport.Close()
	h.finish(pluginHostExit{Code: int(h.closeCode.Load())})
	return err
}

func (h *fakeHostHandle) Kill() error {
	err := h.ppEngineTransport.Kill()
	h.finish(pluginHostExit{Code: -1, Signal: syscall.SIGKILL})
	return err
}

func (h *fakeHostHandle) exited() bool {
	select {
	case <-h.done:
		return true
	default:
		return false
	}
}

// fakeHosts 是测试里拉起进程的那一步:每拉一次给一个假进程,另一头照 script 演。
type fakeHosts struct {
	t      *testing.T
	script sourceScript
	// fail 非 nil 时起不来。
	fail error

	mu      sync.Mutex
	handles []*fakeHostHandle
}

func (f *fakeHosts) launch(func(string)) (pluginHostHandle, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.fail != nil {
		return nil, f.fail
	}
	peer := newRPCPeer(f.t)
	h := &fakeHostHandle{ppEngineTransport: peer.transport, peer: peer, pid: 4000 + len(f.handles), done: make(chan struct{})}
	f.handles = append(f.handles, h)
	f.t.Cleanup(func() { h.finish(pluginHostExit{Code: -1}) })
	go f.script.serve(peer)
	return h, nil
}

func (f *fakeHosts) launched() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.handles)
}

func (f *fakeHosts) handle(i int) *fakeHostHandle {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.handles[i]
}

// handleOf:peer 这条连接是哪个假进程的。
func (f *fakeHosts) handleOf(p *rpcPeer) *fakeHostHandle {
	f.mu.Lock()
	defer f.mu.Unlock()
	for _, h := range f.handles {
		if h.peer == p {
			return h
		}
	}
	f.t.Fatal("没有这条连接的假进程")
	return nil
}

// fakeHostKernel 是测试里的「内核」:进程在不在、在不在沙箱里、占多少内存都照它答。
type fakeHostKernel struct {
	sandboxed, exists atomic.Bool
	footprint         atomic.Uint64
	footprintReads    atomic.Int64
	// sandboxChecks / checkedPid:问了几次沙箱、最近一次问的是哪个 pid。
	sandboxChecks, checkedPid atomic.Int64
	// duringCheck:问沙箱时顺带做的事。
	duringCheck func(pid int)
}

// newFakeHostKernel:默认进程都在、都在沙箱里、占 8 MB。
func newFakeHostKernel() *fakeHostKernel {
	k := &fakeHostKernel{}
	k.sandboxed.Store(true)
	k.exists.Store(true)
	k.footprint.Store(8 << 20)
	return k
}

// kernel:交给监管的那一组入口。
func (k *fakeHostKernel) kernel() pluginHostKernel {
	return pluginHostKernel{
		Sandboxed: func(pid int) bool {
			k.sandboxChecks.Add(1)
			k.checkedPid.Store(int64(pid))
			if k.duringCheck != nil {
				k.duringCheck(pid)
			}
			return k.sandboxed.Load()
		},
		Exists: func(int) bool { return k.exists.Load() },
		Footprint: func(int) (uint64, error) {
			k.footprintReads.Add(1)
			return k.footprint.Load(), nil
		},
	}
}

// supervised 是一个插件在测试里的那一套:假进程、监管、来源封装,和监管记下的日志。
type supervised struct {
	hosts      *fakeHosts
	kernel     *fakeHostKernel
	supervisor *pluginHostSupervisor
	source     *pluginSource
	changes    atomic.Int64

	mu     sync.Mutex
	logged []string
}

func (s *supervised) logs() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]string(nil), s.logged...)
}

func newSupervised(t *testing.T, script sourceScript) *supervised {
	t.Helper()
	return newSupervisedWith(t, script, defaultPluginHostPolicy())
}

func newSupervisedWith(t *testing.T, script sourceScript, policy pluginHostPolicy) *supervised {
	t.Helper()
	s := &supervised{hosts: &fakeHosts{t: t, script: script}, kernel: newFakeHostKernel()}
	s.supervisor = newPluginHostSupervisor("plugin:org.example.rpc", policy, s.hosts.launch, func(format string, args ...any) {
		s.mu.Lock()
		s.logged = append(s.logged, fmt.Sprintf(format, args...))
		s.mu.Unlock()
	})
	s.supervisor.kernel = s.kernel.kernel()
	s.supervisor.onChange = func() { s.changes.Add(1) }
	s.source = newPluginSource(rpcTestManifest(t, nil), "// plugin text", s.supervisor, s.supervisor.services(), s.supervisor.engineLimits())
	s.supervisor.attach(s.source)
	t.Cleanup(s.supervisor.retire)
	return s
}

var supervisedTrack = twoStageTrack{Title: "Paper Lanterns", Artist: "Lyrimuse Test Band"}

// readSource 读引擎主包里的一个源文件。
func readSource(t *testing.T, name string) string {
	t.Helper()
	raw, err := os.ReadFile(name)
	if err != nil {
		t.Fatal(err)
	}
	return string(raw)
}

// search 开一个任务、搜一次、结束任务,返回搜索的结论(成功是空串)。
func (s *supervised) search(ctx context.Context) string {
	task, err := s.source.BeginTask(ctx, supervisedTrack)
	if err != nil {
		return stageStatus(err) + ": " + err.Error()
	}
	defer task.End()
	if _, err := task.Search(ctx, &TwoStageQuery{Title: supervisedTrack.Title}); err != nil {
		return stageStatus(err)
	}
	return ""
}

// 死因表:它自己报的退出码先于引擎这头的推断;哪些算异常结束、哪些是沙箱没套上那一类。
func TestClassifyPluginHostEnd(t *testing.T) {
	ready := pluginHostEnd{Ready: true}
	with := func(base pluginHostEnd, edit func(*pluginHostEnd)) pluginHostEnd {
		edit(&base)
		return base
	}
	for name, tc := range map[string]struct {
		end      pluginHostEnd
		reason   string
		abnormal bool
		sandbox  bool
	}{
		"退出码 70":      {with(pluginHostEnd{}, func(e *pluginHostEnd) { e.Exit.Code = 70 }), pluginHostEndSandboxNotApplied, true, true},
		"退出码 71":      {with(pluginHostEnd{}, func(e *pluginHostEnd) { e.Exit.Code = 71 }), pluginHostEndSandboxLeaks, true, true},
		"70 先于引擎让它收尾": {with(ready, func(e *pluginHostEnd) { e.Exit.Code, e.Cause = 70, pluginHostEndStopped }), pluginHostEndSandboxNotApplied, true, true},
		"复核没过、随后正常退出": {with(pluginHostEnd{}, func(e *pluginHostEnd) { e.Unverified, e.Exit.Code = true, 1 }), pluginHostEndSandboxUnverified, true, true},
		"复核没过先于被引擎杀":  {with(pluginHostEnd{}, func(e *pluginHostEnd) { e.Unverified, e.Cause, e.Exit.Code = true, pluginHostEndProtocolKilled, -1 }), pluginHostEndSandboxUnverified, true, true},
		"退出码 86":      {with(ready, func(e *pluginHostEnd) { e.Exit.Code = 86 }), pluginHostEndMemoryExceeded, true, false},
		"退出码 87":      {with(ready, func(e *pluginHostEnd) { e.Exit.Code = 87 }), pluginHostEndUnresponsive, true, false},
		"87 先于引擎随后的杀": {with(ready, func(e *pluginHostEnd) { e.Exit.Code, e.Cause = 87, pluginHostEndProtocolKilled }), pluginHostEndUnresponsive, true, false},
		"87 先于引擎让它收尾": {with(ready, func(e *pluginHostEnd) { e.Exit.Code, e.Cause = 87, pluginHostEndStopped }), pluginHostEndUnresponsive, true, false},
		"退出码 2":       {with(ready, func(e *pluginHostEnd) { e.Exit.Code = 2 }), pluginHostEndRuntimeFatal, true, false},
		"引擎让它收尾、正常退出": {with(ready, func(e *pluginHostEnd) { e.Cause = pluginHostEndStopped }), pluginHostEndStopped, false, false},
		"引擎让它收尾、等不到杀掉": {with(ready, func(e *pluginHostEnd) {
			e.Cause, e.Exit = pluginHostEndStopped, pluginHostExit{Code: -1, Signal: syscall.SIGKILL}
		}), pluginHostEndStopped, false, false},
		"还没握完手就让它收尾": {with(pluginHostEnd{}, func(e *pluginHostEnd) { e.Cause = pluginHostEndStopped }), pluginHostEndStopped, false, false},
		"内存过线被引擎杀": {with(ready, func(e *pluginHostEnd) {
			e.Cause, e.Exit = pluginHostEndMemoryKilled, pluginHostExit{Code: -1, Signal: syscall.SIGKILL}
		}), pluginHostEndMemoryKilled, true, false},
		"没有心跳被引擎杀":   {with(ready, func(e *pluginHostEnd) { e.Cause, e.Exit.Code = pluginHostEndHeartbeatLost, -1 }), pluginHostEndHeartbeatLost, true, false},
		"加载不了、收尾退出":  {with(pluginHostEnd{}, func(e *pluginHostEnd) { e.LoadFailed = true }), pluginHostEndLoadFailed, false, false},
		"加载没应答被杀":    {with(pluginHostEnd{}, func(e *pluginHostEnd) { e.LoadFailed, e.Cause, e.Exit.Code = true, pluginHostEndProtocolKilled, -1 }), pluginHostEndLoadFailed, false, false},
		"握手没成、退出码 1": {with(pluginHostEnd{}, func(e *pluginHostEnd) { e.Exit.Code = 1 }), pluginHostEndHandshakeFailed, true, false},
		"握手没应答被杀":    {with(pluginHostEnd{}, func(e *pluginHostEnd) { e.Cause, e.Exit.Code = pluginHostEndProtocolKilled, -1 }), pluginHostEndHandshakeFailed, true, false},
		"取消后不应答被杀": {with(ready, func(e *pluginHostEnd) {
			e.Cause, e.Exit = pluginHostEndProtocolKilled, pluginHostExit{Code: -1, Signal: syscall.SIGKILL}
		}), pluginHostEndProtocolKilled, true, false},
		"自己以 0 退出": {ready, pluginHostEndExited, false, false},
		"自己以 1 退出": {with(ready, func(e *pluginHostEnd) { e.Exit.Code = 1 }), pluginHostEndExited, false, false},
		"别的退出码":    {with(ready, func(e *pluginHostEnd) { e.Exit.Code = 3 }), pluginHostEndCrashed, true, false},
		"被别人的信号结束": {with(ready, func(e *pluginHostEnd) { e.Exit = pluginHostExit{Code: -1, Signal: syscall.SIGSEGV} }), pluginHostEndCrashed, true, false},
	} {
		if reason, abnormal, sandbox := classifyPluginHostEnd(tc.end); reason != tc.reason || abnormal != tc.abnormal || sandbox != tc.sandbox {
			t.Errorf("%s:%s 异常=%v 沙箱类=%v,期望 %s %v %v", name, reason, abnormal, sandbox, tc.reason, tc.abnormal, tc.sandbox)
		}
	}
}

// 复核三样缺一样都不过:自报的沙箱、进程是这一层拉起的那个并且还活着、内核说它在沙箱里。
func TestPluginHostVerdictNeedsAllThree(t *testing.T) {
	seatbelt := pluginHostInfo{Sandbox: "seatbelt"}
	for name, tc := range map[string]struct {
		info   pluginHostInfo
		setup  func(k *fakeHostKernel, h *fakeHostHandle)
		wantOK bool
	}{
		"三样都对":         {seatbelt, nil, true},
		"自报的是别的沙箱":     {pluginHostInfo{Sandbox: "container"}, nil, false},
		"自报没套":         {pluginHostInfo{Sandbox: "none"}, nil, false},
		"没报":           {pluginHostInfo{}, nil, false},
		"内核说不在沙箱里":     {seatbelt, func(k *fakeHostKernel, _ *fakeHostHandle) { k.sandboxed.Store(false) }, false},
		"进程已经以 70 退出":  {seatbelt, func(_ *fakeHostKernel, h *fakeHostHandle) { h.finish(pluginHostExit{Code: 70}) }, false},
		"进程已经以 71 退出":  {seatbelt, func(_ *fakeHostKernel, h *fakeHostHandle) { h.finish(pluginHostExit{Code: 71}) }, false},
		"进程表里没有这个 pid": {seatbelt, func(k *fakeHostKernel, _ *fakeHostHandle) { k.exists.Store(false) }, false},
		"问的时候进程正好没了": {seatbelt, func(k *fakeHostKernel, h *fakeHostHandle) {
			k.duringCheck = func(int) { h.finish(pluginHostExit{Code: 1}) }
		}, false},
		"问的时候 pid 从进程表里没了": {seatbelt, func(k *fakeHostKernel, _ *fakeHostHandle) { k.duringCheck = func(int) { k.exists.Store(false) } }, false},
	} {
		t.Run(name, func(t *testing.T) {
			k := newFakeHostKernel()
			h := &fakeHostHandle{pid: 4321, done: make(chan struct{})}
			if tc.setup != nil {
				tc.setup(k, h)
			}
			s := newPluginHostSupervisor("plugin:x", defaultPluginHostPolicy(), nil, func(string, ...any) {})
			s.kernel = k.kernel()
			session := &pluginHostSession{pluginHostHandle: h}
			s.session = session
			err := s.verifyHost(tc.info)
			if (err == nil) != tc.wantOK {
				t.Fatalf("复核的结果 %v,期望通过=%v", err, tc.wantOK)
			}
			if session.unverified == tc.wantOK {
				t.Errorf("没过的要记在这个进程上:unverified=%v", session.unverified)
			}
			// 自报不对、进程已经没了的不去问内核;问的时候问的是这个进程的 pid。
			wantAsked := slices.Contains([]string{"三样都对", "内核说不在沙箱里", "问的时候进程正好没了", "问的时候 pid 从进程表里没了"}, name)
			if asked := k.sandboxChecks.Load() > 0; asked != wantAsked || (asked && k.checkedPid.Load() != 4321) {
				t.Errorf("问没问内核 = %v(问的 pid %d),期望 %v", asked, k.checkedPid.Load(), wantAsked)
			}
		})
	}
	s := newPluginHostSupervisor("plugin:x", defaultPluginHostPolicy(), nil, func(string, ...any) {})
	if s.verifyHost(seatbelt) == nil {
		t.Error("没有进程时复核不过")
	}
}

// 监管交给协议客户端的那一组:复核一定接着;没套沙箱的不放行。
func TestPluginHostSupervisorServicesNeverAllowUnsandboxed(t *testing.T) {
	s := newPluginHostSupervisor("plugin:x", defaultPluginHostPolicy(), nil, func(string, ...any) {})
	services := s.services()
	if services.AllowUnsandboxed || services.VerifyHost == nil || services.OnCall == nil || services.OnTask == nil || services.OnStart == nil || services.OnHeartbeat == nil {
		t.Errorf("监管给的那一组不对:%+v", services)
	}
	// 生产代码里 AllowUnsandboxed 只出现在定义、协议客户端读它的那一处,和监管这里写死的 false。
	for _, file := range []string{"pluginhostsupervisor.go", "pluginhostproc.go", "pluginloader.go", "pluginstore.go", "pluginsource.go", "pluginoutbound.go", "pluginfetch.go", "pluginhostapi.go"} {
		src := readSource(t, file)
		if strings.Contains(src, "AllowUnsandboxed: true") || strings.Contains(src, "AllowUnsandboxed = true") {
			t.Errorf("%s 里把 AllowUnsandboxed 置成了 true", file)
		}
	}
	if got := countCode(readSource(t, "pluginhostsupervisor.go"), "AllowUnsandboxed: false,"); got != 1 {
		t.Errorf("pluginhostsupervisor.go 里该有恰好一处写死 AllowUnsandboxed: false,有 %d 处", got)
	}
}

// 握手自报套了沙箱、内核却说没有:不加载插件(对面收不到 plugin/load),让它退出;这一类马上再拉也一样,直接按最长的
// 间隔退避。
func TestPluginHostSupervisorRefusesAnUnsandboxedHost(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		loads := atomic.Int32{}
		s := newSupervised(t, sourceScript{load: func(p *rpcPeer, request map[string]any) {
			loads.Add(1)
			p.reply(request, map[string]any{"apiVersion": "0.1", "exports": map[string]any{"lyrics": []any{"search"}}})
		}})
		k := s.kernel
		k.sandboxed.Store(false)
		if got := s.search(context.Background()); !strings.HasPrefix(got, taskPluginError) || !strings.Contains(got, "sandbox check failed") {
			t.Errorf("复核没过时任务按后端出错记:%q", got)
		}
		synctest.Wait()
		state := s.supervisor.state()
		if loads.Load() != 0 || state.Running || state.LastEnd.Reason != pluginHostEndSandboxUnverified || !s.hosts.handle(0).exited() {
			t.Errorf("没过复核的进程不加载插件、要退出:loads=%d state=%+v", loads.Load(), state)
		}
		if got := time.Until(state.RetryAt); got != pluginHostBackoffMax {
			t.Errorf("沙箱那一类第一次就按最长的间隔退避,还要等 %s", got)
		}
		k.sandboxed.Store(true)
		time.Sleep(pluginHostBackoffMax - time.Millisecond)
		if got := s.search(context.Background()); !strings.Contains(got, "backing off") || s.hosts.launched() != 1 {
			t.Errorf("退避期间不拉进程:%q,拉了 %d 次", got, s.hosts.launched())
		}
		time.Sleep(time.Millisecond)
		if got := s.search(context.Background()); got != "" || s.hosts.launched() != 2 || loads.Load() != 1 {
			t.Errorf("退避过了再拉、复核过了才加载:%q,拉了 %d 次,加载 %d 次", got, s.hosts.launched(), loads.Load())
		}
	})
}

// 没有任务在途满 10 分钟,进程收尾退出(shutdown、exit),不算异常;之后再用到另拉一个。有任务在途时不计闲置。
func TestPluginHostSupervisorStopsAnIdleHost(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var shutdowns atomic.Int32
		s := newSupervised(t, sourceScript{beforeShutdown: func() { shutdowns.Add(1) }})
		if got := s.search(context.Background()); got != "" {
			t.Fatal(got)
		}
		time.Sleep(pluginHostIdleExit - time.Millisecond)
		synctest.Wait()
		if shutdowns.Load() != 0 || s.hosts.handle(0).exited() || !s.supervisor.state().Running {
			t.Fatal("闲置还没满就收了")
		}
		time.Sleep(time.Millisecond)
		synctest.Wait()
		state := s.supervisor.state()
		if shutdowns.Load() != 1 || !s.hosts.handle(0).exited() || s.hosts.handle(0).wasKilled() || state.Running {
			t.Fatalf("闲置满了该让它收尾退出:shutdown %d 次,退出=%v,被杀=%v", shutdowns.Load(), s.hosts.handle(0).exited(), s.hosts.handle(0).wasKilled())
		}
		if state.LastEnd.Reason != pluginHostEndStopped || !state.RetryAt.IsZero() || len(s.logs()) != 0 {
			t.Errorf("闲置退出不算异常、不退避、不记日志:%+v %v", state, s.logs())
		}
		if got := s.search(context.Background()); got != "" || s.hosts.launched() != 2 {
			t.Errorf("闲置退出之后再用到另拉一个:%q,拉了 %d 次", got, s.hosts.launched())
		}

		// 任务在途跨过了闲置时长:不收。任务结束之后重新计。
		task, err := s.source.BeginTask(context.Background(), supervisedTrack)
		if err != nil {
			t.Fatal(err)
		}
		idleArmed := func() bool {
			s.supervisor.mu.Lock()
			defer s.supervisor.mu.Unlock()
			return s.supervisor.idle != nil
		}
		if idleArmed() {
			t.Fatal("有任务在途时不挂闲置的表")
		}
		time.Sleep(2 * pluginHostIdleExit)
		synctest.Wait()
		if shutdowns.Load() != 1 || s.hosts.launched() != 2 {
			t.Fatal("有任务在途时不该按闲置收")
		}
		second, err := s.source.BeginTask(context.Background(), supervisedTrack)
		if err != nil {
			t.Fatal(err)
		}
		task.End()
		time.Sleep(2 * pluginHostIdleExit)
		synctest.Wait()
		if shutdowns.Load() != 1 {
			t.Fatal("还有一个任务在途时不该按闲置收")
		}
		if idleArmed() {
			t.Fatal("还有一个任务在途时不挂闲置的表")
		}
		second.End()
		if !idleArmed() {
			t.Fatal("最后一个任务结束就该挂上闲置的表")
		}
		time.Sleep(pluginHostIdleExit - time.Millisecond)
		synctest.Wait()
		if shutdowns.Load() != 1 {
			t.Fatal("闲置从最后一个任务结束时起计")
		}
		time.Sleep(time.Millisecond)
		synctest.Wait()
		if shutdowns.Load() != 2 {
			t.Errorf("最后一个任务结束满 10 分钟该收尾,shutdown %d 次", shutdowns.Load())
		}
	})
}

// 有调用在途却连着 5 个心跳周期没收到心跳:按卡死杀掉。按时来心跳的不杀;没有调用在途时不看心跳。
func TestPluginHostSupervisorKillsAHostWithoutHeartbeats(t *testing.T) {
	limit := time.Duration(pluginHostHeartbeatMisses) * pluginHeartbeatInterval
	synctest.Test(t, func(t *testing.T) {
		s := newSupervised(t, sourceScript{call: func(*rpcPeer, map[string]any) {}})
		// 握手里要的心跳间隔就是看门狗用的那个周期。
		done := make(chan string, 1)
		start := time.Now()
		go func() { done <- s.search(context.Background()) }()
		time.Sleep(limit)
		synctest.Wait()
		if s.hosts.handle(0).wasKilled() {
			t.Fatal("刚满 5 个周期还不该杀")
		}
		if got := <-done; got != taskPluginError {
			t.Errorf("进程被杀时在途的任务按后端出错记:%q", got)
		}
		synctest.Wait()
		state := s.supervisor.state()
		if took := time.Since(start); took <= limit || took > limit+2*pluginHostMemoryPoll || !s.hosts.handle(0).wasKilled() || state.LastEnd.Reason != pluginHostEndHeartbeatLost {
			t.Errorf("过了 5 个周期没有心跳该杀:等了 %s,被杀=%v,%+v", took, s.hosts.handle(0).wasKilled(), state)
		}
		if logs := s.logs(); len(logs) != 1 || !strings.Contains(logs[0], "plugin:org.example.rpc host ended: heartbeat_lost (exit code -1)") {
			t.Errorf("死因要进日志:%v", logs)
		}
	})
	synctest.Test(t, func(t *testing.T) {
		var hold atomic.Int64
		hold.Store(int64(6 * limit))
		s := newSupervised(t, sourceScript{call: func(p *rpcPeer, request map[string]any) {
			go func() {
				for elapsed := time.Duration(0); elapsed < time.Duration(hold.Load()); elapsed += pluginHeartbeatInterval {
					time.Sleep(pluginHeartbeatInterval)
					p.send(map[string]any{"method": "$/heartbeat", "params": map[string]any{"heapBytes": 1 << 20, "calls": []any{}}})
				}
				p.reply(request, map[string]any{"items": []any{}})
			}()
		}})
		if got := s.search(context.Background()); got != "" || s.hosts.handle(0).wasKilled() {
			t.Errorf("按时来心跳的调用再久也不杀:%q", got)
		}
		// 没有调用在途时不看心跳:闲着超过 5 个周期照样活着。
		time.Sleep(3 * limit)
		synctest.Wait()
		if s.hosts.handle(0).wasKilled() || !s.supervisor.state().Running {
			t.Error("没有调用在途时不该因为没有心跳被杀")
		}
		// 下一次调用从它开始的时刻起算,上一次调用留下的心跳时刻不算数。
		hold.Store(0)
		if got := s.search(context.Background()); got != "" || s.hosts.handle(0).wasKilled() {
			t.Errorf("闲了很久之后的调用不该一开始就被判没有心跳:%q", got)
		}
	})
	// 最后一次心跳之后再没有:从那一次起算 5 个周期。
	synctest.Test(t, func(t *testing.T) {
		s := newSupervised(t, sourceScript{call: func(p *rpcPeer, _ map[string]any) {
			go func() {
				time.Sleep(4 * pluginHeartbeatInterval)
				p.send(map[string]any{"method": "$/heartbeat", "params": map[string]any{"heapBytes": 1 << 20, "calls": []any{}}})
			}()
		}})
		start := time.Now()
		if got := s.search(context.Background()); got != taskPluginError {
			t.Errorf("得到 %q", got)
		}
		if took, want := time.Since(start), 4*pluginHeartbeatInterval+limit; took <= want || took > want+2*pluginHostMemoryPoll {
			t.Errorf("从最后一次心跳起算 5 个周期:等了 %s,期望刚过 %s", took, want)
		}
	})
}

// 握手里要对面多久发一次心跳,用的就是看门狗数的那个周期:两头对不上的话,健康的进程也会被判成没有心跳。
func TestPluginHostSupervisorAsksForHeartbeatsAtItsOwnInterval(t *testing.T) {
	for _, interval := range []time.Duration{pluginHeartbeatInterval, 250 * time.Millisecond} {
		synctest.Test(t, func(t *testing.T) {
			policy := defaultPluginHostPolicy()
			policy.HeartbeatInterval = interval
			var asked atomic.Int64
			s := newSupervisedWith(t, sourceScript{hello: func(request map[string]any) {
				params, _ := request["params"].(map[string]any)
				ms, _ := params["heartbeatIntervalMs"].(float64)
				asked.Store(int64(ms))
			}, call: func(*rpcPeer, map[string]any) {}}, policy)
			start := time.Now()
			if got := s.search(context.Background()); got != taskPluginError {
				t.Errorf("得到 %q", got)
			}
			limit := time.Duration(pluginHostHeartbeatMisses) * interval
			if took := time.Since(start); asked.Load() != interval.Milliseconds() || took <= limit || took > limit+2*pluginHostMemoryPoll {
				t.Errorf("握手里要的心跳间隔 %d 毫秒(期望 %d),没有心跳的调用 %s 之后被杀(期望刚过 %s)", asked.Load(), interval.Milliseconds(), took, limit)
			}
		})
	}
}

// 有调用在途时每 20 毫秒读一次 phys_footprint,过了 300 MB 就杀;没有调用在途时不读。
func TestPluginHostSupervisorKillsAHostOverTheMemoryLine(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		release := make(chan struct{})
		s := newSupervised(t, sourceScript{call: func(p *rpcPeer, request map[string]any) {
			go func() {
				<-release
				p.reply(request, map[string]any{"items": []any{}})
			}()
		}})
		k := s.kernel
		close(release)
		if got := s.search(context.Background()); got != "" {
			t.Fatal(got)
		}
		synctest.Wait()
		before := k.footprintReads.Load()
		time.Sleep(time.Minute)
		synctest.Wait()
		if got := k.footprintReads.Load(); got != before {
			t.Errorf("没有调用在途的一分钟里读了 %d 次内存,不该读", got-before)
		}

		release = make(chan struct{})
		done := make(chan string, 1)
		go func() { done <- s.search(context.Background()) }()
		time.Sleep(10 * pluginHostMemoryPoll)
		synctest.Wait()
		if got := k.footprintReads.Load() - before; got < 9 || got > 11 {
			t.Errorf("调用在途的 200 毫秒里读了 %d 次内存,期望每 20 毫秒一次", got)
		}
		k.footprint.Store(pluginHostMemoryLimit)
		time.Sleep(10 * pluginHostMemoryPoll)
		synctest.Wait()
		if s.hosts.handle(0).wasKilled() {
			t.Fatal("正好 300 MB 还不杀")
		}
		k.footprint.Store(pluginHostMemoryLimit + 1)
		start := time.Now()
		if got := <-done; got != taskPluginError {
			t.Errorf("进程被杀时在途的任务按后端出错记:%q", got)
		}
		synctest.Wait()
		state := s.supervisor.state()
		if took := time.Since(start); took > pluginHostMemoryPoll || !s.hosts.handle(0).wasKilled() || state.LastEnd.Reason != pluginHostEndMemoryKilled {
			t.Errorf("过了硬杀线该在一个轮询间隔里杀掉:等了 %s,被杀=%v,%+v", took, s.hosts.handle(0).wasKilled(), state)
		}
		close(release)
	})
}

// 进程异常结束之后下一个任务可以再拉;连着异常结束的第二次起退避 5 秒、每次翻倍、最长 5 分钟,退避期间任务直接按
// 后端出错记、不拉进程;离上一次异常结束超过 10 分钟的不算连着。死因和退出码进日志。
func TestPluginHostSupervisorBacksOffAfterRepeatedCrashes(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var hosts *fakeHosts
		code := atomic.Int32{}
		code.Store(87)
		s := newSupervised(t, sourceScript{call: func(p *rpcPeer, _ map[string]any) { hosts.handleOf(p).die(int(code.Load())) }})
		hosts = s.hosts
		crash := func() {
			t.Helper()
			if got := s.search(context.Background()); got != taskPluginError {
				t.Fatalf("进程死在调用里,任务按后端出错记:%q", got)
			}
			synctest.Wait()
		}
		refused := func() bool {
			before := hosts.launched()
			got := s.search(context.Background())
			return strings.Contains(got, taskPluginError) && strings.Contains(got, "backing off") && hosts.launched() == before
		}
		crash()
		if state := s.supervisor.state(); state.LastEnd.Reason != pluginHostEndUnresponsive || state.LastEnd.ExitCode != 87 || !state.RetryAt.IsZero() {
			t.Fatalf("第一次异常结束不退避:%+v", state)
		}
		want := []time.Duration{5 * time.Second, 10 * time.Second, 20 * time.Second, 40 * time.Second, 80 * time.Second, 160 * time.Second, 5 * time.Minute, 5 * time.Minute}
		for i, wait := range want {
			crash()
			if got := time.Until(s.supervisor.state().RetryAt); got != wait {
				t.Fatalf("连着第 %d 次异常结束之后退避 %s,期望 %s", i+2, got, wait)
			}
			time.Sleep(wait - time.Millisecond)
			if !refused() {
				t.Fatalf("退避 %s 还没满就拉了进程", wait)
			}
			time.Sleep(time.Millisecond)
		}
		if hosts.launched() != 1+len(want) {
			t.Errorf("一共拉了 %d 次进程,期望 %d 次", hosts.launched(), 1+len(want))
		}
		logs := s.logs()
		if len(logs) != 1+len(want) || logs[0] != "lyrics: plugin:org.example.rpc host ended: unresponsive_script (exit code 87)" ||
			logs[1] != "lyrics: plugin:org.example.rpc host ended: unresponsive_script (exit code 87), not relaunching for 5s" {
			t.Errorf("每次异常结束记一行日志,带死因、退出码和退避多久:%q", logs)
		}

		// 离上一次异常结束超过 10 分钟:不算连着,又从不退避开始。
		time.Sleep(pluginHostCrashWindow + time.Millisecond)
		code.Store(86)
		crash()
		if state := s.supervisor.state(); state.LastEnd.Reason != pluginHostEndMemoryExceeded || !state.RetryAt.IsZero() {
			t.Errorf("隔了 10 分钟以上的异常结束不算连着:%+v", state)
		}
		// 正好隔 10 分钟的还算连着。
		time.Sleep(pluginHostCrashWindow)
		code.Store(2)
		crash()
		if state := s.supervisor.state(); state.LastEnd.Reason != pluginHostEndRuntimeFatal || time.Until(state.RetryAt) != 5*time.Second {
			t.Errorf("正好隔 10 分钟的还算连着:%+v", state)
		}
	})
}

// 沙箱没套上(退出码 70 / 71,一个字节都不回)、进程起不来:任务按后端出错记,不会一直重拉。
func TestPluginHostSupervisorDoesNotRelaunchABrokenHostForever(t *testing.T) {
	for _, code := range []int{70, 71} {
		synctest.Test(t, func(t *testing.T) {
			var hosts *fakeHosts
			s := newSupervised(t, sourceScript{handshake: func(map[string]any) {}})
			hosts = s.hosts
			// 进程一起来就以 code 退出,握手没有应答。
			s.supervisor.launch = func(line func(string)) (pluginHostHandle, error) {
				h, err := hosts.launch(line)
				h.(*fakeHostHandle).die(code)
				return h, err
			}
			start := time.Now()
			if got := s.search(context.Background()); !strings.HasPrefix(got, taskPluginError) || time.Since(start) != 0 {
				t.Errorf("退出码 %d:握手等不到应答要马上结束,不等满握手时限:%q,等了 %s", code, got, time.Since(start))
			}
			synctest.Wait()
			state := s.supervisor.state()
			wantReason := map[int]string{70: pluginHostEndSandboxNotApplied, 71: pluginHostEndSandboxLeaks}[code]
			if state.LastEnd.Reason != wantReason || state.LastEnd.ExitCode != code || time.Until(state.RetryAt) != pluginHostBackoffMax {
				t.Errorf("退出码 %d 的死因和退避:%+v", code, state)
			}
			for range 5 {
				s.search(context.Background())
			}
			if hosts.launched() != 1 {
				t.Errorf("退避期间又拉了进程:%d 次", hosts.launched())
			}
		})
	}
	synctest.Test(t, func(t *testing.T) {
		s := newSupervised(t, sourceScript{})
		s.hosts.fail = errors.New("exec format error")
		for i := range 2 {
			if got := s.search(context.Background()); !strings.Contains(got, "exec format error") {
				t.Fatalf("第 %d 次:起不来时任务按后端出错记、带原因:%q", i+1, got)
			}
		}
		state := s.supervisor.state()
		if state.LastEnd.Reason != pluginHostEndLaunchFailed || time.Until(state.RetryAt) != pluginHostBackoffBase {
			t.Errorf("连着两次起不来也退避:%+v", state)
		}
		if got := s.search(context.Background()); !strings.Contains(got, "backing off") {
			t.Errorf("退避期间不再试:%q", got)
		}
	})
}

// 握手没成的进程算异常结束;插件脚本加载不了的不算(进程没毛病),记下错误码、不再拉进程。
func TestPluginHostSupervisorTellsHandshakeFromLoadFailures(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		s := newSupervised(t, sourceScript{handshake: func(result map[string]any) { result["protocolVersion"] = "9.9" }})
		for range 2 {
			s.search(context.Background())
			synctest.Wait()
		}
		state := s.supervisor.state()
		if state.LastEnd.Reason != pluginHostEndHandshakeFailed || time.Until(state.RetryAt) != pluginHostBackoffBase || state.LoadError != "" {
			t.Errorf("握手连着两次没成要退避:%+v", state)
		}
	})
	synctest.Test(t, func(t *testing.T) {
		s := newSupervised(t, sourceScript{load: func(p *rpcPeer, request map[string]any) {
			p.fail(request, rpcPluginError, map[string]any{"code": "SYNTAX_ERROR"})
		}})
		for range 3 {
			if got := s.search(context.Background()); !strings.HasPrefix(got, taskPluginError) {
				t.Fatalf("加载不了时任务按后端出错记:%q", got)
			}
			synctest.Wait()
		}
		state := s.supervisor.state()
		if s.hosts.launched() != 1 || state.LoadError != "SYNTAX_ERROR" || state.LastEnd.Reason != pluginHostEndLoadFailed || !state.RetryAt.IsZero() || len(s.logs()) != 0 {
			t.Errorf("加载不了只拉一次进程、记下错误码、不算异常结束:拉了 %d 次,%+v,%v", s.hosts.launched(), state, s.logs())
		}
	})
}

// 取消之后对面不应答:协议客户端杀掉它,死因记成不守协议的时限。
func TestPluginHostSupervisorRecordsProtocolKills(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		s := newSupervised(t, sourceScript{call: func(*rpcPeer, map[string]any) {}})
		ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
		defer cancel()
		if got := s.search(ctx); got != taskTimeout {
			t.Errorf("得到 %q", got)
		}
		time.Sleep(pluginCancelKillWait)
		synctest.Wait()
		if state := s.supervisor.state(); !s.hosts.handle(0).wasKilled() || state.LastEnd.Reason != pluginHostEndProtocolKilled || state.Running {
			t.Errorf("取消之后不应答的进程被杀、记下死因:%+v", state)
		}
	})
}

// 收掉一个插件:在跑的进程先收尾退出(等不到就杀),之后不再拉;收掉不算异常结束。
func TestPluginHostSupervisorRetire(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var shutdowns atomic.Int32
		s := newSupervised(t, sourceScript{beforeShutdown: func() { shutdowns.Add(1) }})
		if got := s.search(context.Background()); got != "" {
			t.Fatal(got)
		}
		changes := s.changes.Load()
		s.supervisor.retire()
		if !s.hosts.handle(0).exited() {
			t.Fatal("retire 返回时进程该已经结束")
		}
		synctest.Wait()
		state := s.supervisor.state()
		if shutdowns.Load() != 1 || !s.hosts.handle(0).exited() || s.hosts.handle(0).wasKilled() || state.Running || state.LastEnd.Reason != pluginHostEndStopped {
			t.Errorf("收掉时进程该收尾退出:shutdown %d 次,%+v", shutdowns.Load(), state)
		}
		if s.changes.Load() == changes {
			t.Error("进程结束要通知状态变了")
		}
		if got := s.search(context.Background()); !strings.Contains(got, errPluginHostRetired.Error()) || s.hosts.launched() != 1 {
			t.Errorf("收掉之后不再拉进程:%q", got)
		}
		// 收掉之后任务数的变化不再挂闲置的表。
		time.Sleep(2 * pluginHostIdleExit)
		synctest.Wait()
		s.supervisor.retire()
	})
	// 对面不理 shutdown、不退:等满协议的两段时限杀掉,retire 返回时进程已经回收;照样不算异常。
	synctest.Test(t, func(t *testing.T) {
		block := make(chan struct{})
		t.Cleanup(func() { close(block) })
		s := newSupervised(t, sourceScript{beforeShutdown: func() { <-block }})
		if got := s.search(context.Background()); got != "" {
			t.Fatal(got)
		}
		start := time.Now()
		s.supervisor.retire()
		took := time.Since(start)
		synctest.Wait()
		state := s.supervisor.state()
		if took != pluginShutdownWait+pluginExitWait || !s.hosts.handle(0).wasKilled() || state.LastEnd.Reason != pluginHostEndStopped || !state.RetryAt.IsZero() {
			t.Errorf("不理 shutdown 的进程等满时限杀掉、不算异常:等了 %s,%+v", took, state)
		}
	})
	// 还没拉过进程的也能收。
	synctest.Test(t, func(t *testing.T) {
		s := newSupervised(t, sourceScript{})
		s.supervisor.retire()
		if got := s.search(context.Background()); !strings.Contains(got, errPluginHostRetired.Error()) || s.hosts.launched() != 0 {
			t.Errorf("得到 %q", got)
		}
	})
}

// 在途的调用数、任务数随着调用和任务一增一减,连接没了时一次减回去;状态变了(进程起了、握完手、结束了)各通知一次。
func TestPluginHostSupervisorCountsCallsAndTasks(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var hosts *fakeHosts
		held := make(chan map[string]any, 4)
		var peer *rpcPeer
		s := newSupervised(t, sourceScript{call: func(p *rpcPeer, request map[string]any) {
			peer = p
			held <- request
		}})
		hosts = s.hosts
		results := make(chan string, 3)
		for range 3 {
			go func() { results <- s.search(context.Background()) }()
		}
		first, second := <-held, <-held
		<-held
		synctest.Wait()
		tasks := func() int {
			s.supervisor.mu.Lock()
			defer s.supervisor.mu.Unlock()
			return s.supervisor.tasks
		}
		if s.supervisor.calls.Load() != 3 || tasks() != 3 || hosts.launched() != 1 {
			t.Fatalf("三个任务各有一次调用在途:calls=%d tasks=%d", s.supervisor.calls.Load(), tasks())
		}
		peer.reply(first, map[string]any{"items": []any{}})
		if got := <-results; got != "" {
			t.Fatal(got)
		}
		synctest.Wait()
		if s.supervisor.calls.Load() != 2 || tasks() != 2 {
			t.Errorf("应答一个之后:calls=%d tasks=%d", s.supervisor.calls.Load(), tasks())
		}
		_ = second
		hosts.handle(0).die(3)
		<-results
		<-results
		synctest.Wait()
		if s.supervisor.calls.Load() != 0 || tasks() != 0 {
			t.Errorf("连接没了之后都减回去:calls=%d tasks=%d", s.supervisor.calls.Load(), tasks())
		}
		if state := s.supervisor.state(); state.LastEnd.Reason != pluginHostEndCrashed || state.LastEnd.ExitCode != 3 {
			t.Errorf("别的退出码记成 crashed:%+v", state)
		}
		// 拉不起来的任务也不留计数。
		hosts.fail = errors.New("no")
		s.search(context.Background())
		if tasks() != 0 {
			t.Errorf("没开成的任务不留计数:tasks=%d", tasks())
		}
	})
}
