package main

import (
	"context"
	"errors"
	"fmt"
	"strconv"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/seatbelt"
)

// 一个插件的 plugin-host 进程由谁看着:pluginHostSupervisor 是这个插件的 pluginHostDialer,第一次用到时拉起进程,
// 之后管它的一生:
//   - 握手之后、加载之前复核它真在沙箱里(verifyHost);
//   - 有调用在途时按 phys_footprint 轮询,过线就杀;连着几个心跳周期没收到心跳按卡死杀;
//   - 没有任务在途满 IdleExit 就让它收尾退出;
//   - 进程结束时记下死因,连着异常结束的拉长重拉的间隔(退避),退避期间不拉进程。
//
// 出错多到自动停用这个插件不在这里,在 pluginhealth.go。
// 进程怎么拉起在 pluginhostproc.go,插件怎么从目录里读出来、登记成来源在 pluginloader.go。见 09 章决策 408。

const (
	// pluginHostMemoryLimit:引擎这一头的硬杀线,判据是 phys_footprint。在 plugin-host 自己的 280 MB 自杀线之上。
	pluginHostMemoryLimit = 300 << 20
	// pluginHostMemoryPoll:有调用在途时多久读一次 phys_footprint。
	pluginHostMemoryPoll = 20 * time.Millisecond
	// pluginHostHeartbeatMisses:有调用在途却连着这么多个心跳周期没收到心跳,就认定进程卡死。健康的进程最久隔
	// 「一个周期 + 脚本执行上限 1 秒 + 打断之后的 800 毫秒」发一次,5 个周期在那之上还留着读退出码 87 的余量。
	pluginHostHeartbeatMisses = 5
	// pluginHostIdleExit:没有任务在途多久之后让进程收尾退出。
	pluginHostIdleExit = 10 * time.Minute
	// pluginHostBackoffBase / pluginHostBackoffMax:连着第二次异常结束之后隔多久才许再拉,之后每次翻倍,最长多久。
	pluginHostBackoffBase = 5 * time.Second
	pluginHostBackoffMax  = 5 * time.Minute
	// pluginHostCrashWindow:离上一次异常结束超过这么久的,不算连着。
	pluginHostCrashWindow = 10 * time.Minute
)

// 一个 plugin-host 进程结束的原因(pluginHostEndRecord.Reason)。写进日志和给 App 读的状态文件,是稳定的代码。
const (
	pluginHostEndStopped           = "stopped"                   // 引擎让它收尾的(闲置、停用、换新、引擎退出)
	pluginHostEndExited            = "exited"                    // 它自己以 0 / 1 退出
	pluginHostEndSandboxNotApplied = "sandbox_not_applied"       // 退出码 70:沙箱没套上
	pluginHostEndSandboxLeaks      = "sandbox_self_check_failed" // 退出码 71:沙箱自检没过
	pluginHostEndSandboxUnverified = "sandbox_unverified"        // 引擎这一头的复核没过
	pluginHostEndMemoryExceeded    = "memory_exceeded"           // 退出码 86:越过它自己的内存自杀线
	pluginHostEndMemoryKilled      = "memory_killed"             // phys_footprint 过了引擎的硬杀线
	pluginHostEndUnresponsive      = "unresponsive_script"       // 退出码 87:打断之后脚本还不停
	pluginHostEndHeartbeatLost     = "heartbeat_lost"            // 有调用在途却没有心跳
	pluginHostEndRuntimeFatal      = "runtime_fatal"             // 退出码 2:它的运行时自己 fatal
	pluginHostEndHandshakeFailed   = "handshake_failed"          // 握手没成
	pluginHostEndLoadFailed        = "load_failed"               // 插件脚本加载不了(进程本身没毛病)
	pluginHostEndProtocolKilled    = "protocol_killed"           // 它不守协议的时限(取消后不应答、不读),被引擎杀掉
	pluginHostEndLaunchFailed      = "launch_failed"             // 进程起不来
	pluginHostEndCrashed           = "crashed"                   // 别的退出码,或者被别人的信号结束
)

// pluginHostPolicy 是监管用的几个数。生产用 defaultPluginHostPolicy 那一份;单测给小值。
type pluginHostPolicy struct {
	MemoryLimit       uint64
	MemoryPoll        time.Duration
	HeartbeatInterval time.Duration
	HeartbeatMisses   int
	IdleExit          time.Duration
	BackoffBase       time.Duration
	BackoffMax        time.Duration
	CrashWindow       time.Duration
}

func defaultPluginHostPolicy() pluginHostPolicy {
	return pluginHostPolicy{
		MemoryLimit: pluginHostMemoryLimit, MemoryPoll: pluginHostMemoryPoll,
		HeartbeatInterval: pluginHeartbeatInterval, HeartbeatMisses: pluginHostHeartbeatMisses,
		IdleExit:    pluginHostIdleExit,
		BackoffBase: pluginHostBackoffBase, BackoffMax: pluginHostBackoffMax, CrashWindow: pluginHostCrashWindow,
	}
}

// pluginHostEnd 是给一个结束了的进程定死因要看的东西。
type pluginHostEnd struct {
	// Cause:引擎这一头结束它的原因(pluginHostEndStopped / MemoryKilled / HeartbeatLost / ProtocolKilled),
	// 空 = 引擎没动它。
	Cause string
	// Unverified:沙箱复核没过。
	Unverified bool
	// Ready:握手、加载都成了。
	Ready bool
	// LoadFailed:握手成了、插件脚本加载不了。
	LoadFailed bool
	Exit       pluginHostExit
}

// classifyPluginHostEnd 给一个结束了的进程定死因。abnormal:算不算异常结束(进退避的计数);sandbox:是不是沙箱
// 没套上那一类(马上再拉也一样,直接按最长的间隔退避)。先后是硬约束:它自己报的退出码先于引擎这头的推断。
func classifyPluginHostEnd(e pluginHostEnd) (reason string, abnormal, sandbox bool) {
	switch {
	case e.Exit.Code == pluginHostExitSandboxNotApplied:
		return pluginHostEndSandboxNotApplied, true, true
	case e.Exit.Code == pluginHostExitSandboxLeaks:
		return pluginHostEndSandboxLeaks, true, true
	case e.Unverified:
		return pluginHostEndSandboxUnverified, true, true
	case e.Exit.Code == pluginHostExitMemory:
		return pluginHostEndMemoryExceeded, true, false
	case e.Exit.Code == pluginHostExitUnresponsive:
		return pluginHostEndUnresponsive, true, false
	case e.Exit.Code == pluginHostExitRuntimeFatal:
		return pluginHostEndRuntimeFatal, true, false
	case e.Cause == pluginHostEndStopped:
		return pluginHostEndStopped, false, false
	case e.Cause == pluginHostEndMemoryKilled || e.Cause == pluginHostEndHeartbeatLost:
		return e.Cause, true, false
	case e.LoadFailed:
		return pluginHostEndLoadFailed, false, false
	case !e.Ready:
		return pluginHostEndHandshakeFailed, true, false
	case e.Cause != "":
		return e.Cause, true, false
	case e.Exit.Signal == 0 && (e.Exit.Code == 0 || e.Exit.Code == 1):
		return pluginHostEndExited, false, false
	}
	return pluginHostEndCrashed, true, false
}

// pluginHostEndRecord 是最近一次进程结束的记录。
type pluginHostEndRecord struct {
	Reason   string
	ExitCode int
	At       time.Time
}

// pluginHostState 是一个插件的进程这一刻的样子,给状态文件用。
type pluginHostState struct {
	Running bool
	// LastEnd:最近一次进程结束;没结束过时 Reason 为空。
	LastEnd pluginHostEndRecord
	// RetryAt:退避到什么时候,不在退避里是零值。
	RetryAt time.Time
	// LoadError:插件脚本加载不了时的错误码(SYNTAX_ERROR 这类,没有码时是 load_failed);能加载是空串。
	LoadError string
}

// pluginHostSession 是 supervisor 交给协议客户端的那条连接:包着进程,记着引擎这一头结束它的原因。
type pluginHostSession struct {
	pluginHostHandle
	// wake:该去看一眼这个进程了(有调用开始在途)。容量 1,发的一头不等。
	wake chan struct{}

	mu sync.Mutex
	// cause:见 pluginHostEnd.Cause。先记下的算数。
	cause      string
	unverified bool
	ready      bool
	loadFailed bool
}

// blame 记下引擎这一头结束它的原因;已经有原因的不改。
func (s *pluginHostSession) blame(cause string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.cause == "" {
		s.cause = cause
	}
}

// Kill:协议客户端要杀它(握手或加载没应答、取消之后不应答、不读)。
func (s *pluginHostSession) Kill() error {
	s.blame(pluginHostEndProtocolKilled)
	return s.pluginHostHandle.Kill()
}

func (s *pluginHostSession) exited() bool {
	select {
	case <-s.Done():
		return true
	default:
		return false
	}
}

// end:这个进程结束之后,定死因要看的那几样。Done 关闭之后才调。
func (s *pluginHostSession) end() pluginHostEnd {
	s.mu.Lock()
	defer s.mu.Unlock()
	return pluginHostEnd{Cause: s.cause, Unverified: s.unverified, Ready: s.ready, LoadFailed: s.loadFailed, Exit: s.Exit()}
}

// errPluginHostRetired:这个插件已经被收掉(停用、换新、引擎在退出),不再拉进程。
var errPluginHostRetired = errors.New("plugin is no longer loaded")

// pluginHostKernel 是监管向内核问的三件事。生产用 realPluginHostKernel 那一份;写成一栏只为单测可换。
type pluginHostKernel struct {
	// Sandboxed:pid 这个进程在不在沙箱里(sandbox_check)。
	Sandboxed func(pid int) bool
	// Exists:进程表里有没有 pid。
	Exists func(pid int) bool
	// Footprint:pid 的 phys_footprint(字节)。
	Footprint func(pid int) (uint64, error)
}

func realPluginHostKernel() pluginHostKernel {
	return pluginHostKernel{
		Sandboxed: seatbelt.Check,
		Exists: func(pid int) bool {
			err := syscall.Kill(pid, 0)
			return err == nil || err == syscall.EPERM
		},
		Footprint: seatbelt.Footprint,
	}
}

// pluginHostSupervisor 见文件头。一个插件一个,跟着这个插件的登记走:停用、换新时 retire,之后不再拉进程。
type pluginHostSupervisor struct {
	// source:这个插件的源名(`plugin:<id>`),日志里用它标是谁的进程。
	source string
	policy pluginHostPolicy
	kernel pluginHostKernel
	// launch:拉起一个进程,它的 stderr 一行一行交给 stderrLine。
	launch func(stderrLine func(string)) (pluginHostHandle, error)
	logf   func(format string, args ...any)
	// onChange:进程起了、结束了、进了退避时调,nil 时不管。别在里面等东西。
	onChange func()
	// onEnded:一个进程结束、死因记下之后调(这个插件的存储趁这时落盘),nil 时不管。
	onEnded func()
	// onEndReason:一个进程结束、死因(pluginHostEnd*)定下来之后调,nil 时不管。自动停用拿它数内存超限(pluginhealth.go)。
	onEndReason func(reason string)

	// calls:在途的 lyrics/* 调用数;busySince / lastBeat:它从 0 变成正数的时刻、最近一次心跳的时刻(UnixNano)。
	calls     atomic.Int64
	busySince atomic.Int64
	lastBeat  atomic.Int64
	// current:最近拉起的那个进程,calls 从 0 变成正数时叫醒它的看守。
	current atomic.Pointer[pluginHostSession]

	mu sync.Mutex
	// plugin:这个插件的来源封装,闲置和收掉时要摘它的连接。由 attach 设一次。
	plugin  *pluginSource
	tasks   int
	idle    *time.Timer
	session *pluginHostSession
	retired bool
	// streak / lastAbnormal:连着异常结束了几次、最近一次在什么时候;backoffUntil:这之前不拉进程。
	streak       int
	lastAbnormal time.Time
	backoffUntil time.Time
	lastEnd      pluginHostEndRecord
	loadError    string
}

func newPluginHostSupervisor(source string, policy pluginHostPolicy, launch func(stderrLine func(string)) (pluginHostHandle, error), logf func(string, ...any)) *pluginHostSupervisor {
	return &pluginHostSupervisor{source: source, policy: policy, kernel: realPluginHostKernel(), launch: launch, logf: logf}
}

// services 把监管这一层接到协议客户端和来源封装的几个钩子上;别的栏(HTTP、Gate、Storage)调用方自己填。
// AllowUnsandboxed 在生产里恒为 false:没套沙箱的 plugin-host 不加载插件。
func (s *pluginHostSupervisor) services() pluginHostServices {
	return pluginHostServices{
		Logf:             s.logf,
		VerifyHost:       s.verifyHost,
		AllowUnsandboxed: false,
		OnHeartbeat:      func(pluginHeartbeat) { s.lastBeat.Store(time.Now().UnixNano()) },
		OnCall:           s.noteCalls,
		OnTask:           s.noteTasks,
		OnStart:          s.noteStart,
	}
}

// engineLimits:握手时声明的上限里归监管定的那一项。
func (s *pluginHostSupervisor) engineLimits() pluginEngineLimits {
	return pluginEngineLimits{HeartbeatInterval: s.policy.HeartbeatInterval}
}

// attach 记下这个插件的来源封装。要在登记成来源之前调。
func (s *pluginHostSupervisor) attach(plugin *pluginSource) {
	s.mu.Lock()
	s.plugin = plugin
	s.mu.Unlock()
}

func (s *pluginHostSupervisor) changed() {
	if s.onChange != nil {
		s.onChange()
	}
}

// Dial 拉起一个进程。在退避里、已经被收掉时不拉。
func (s *pluginHostSupervisor) Dial(context.Context) (pluginTransport, error) {
	s.mu.Lock()
	if s.retired {
		s.mu.Unlock()
		return nil, errPluginHostRetired
	}
	if wait := time.Until(s.backoffUntil); wait > 0 {
		reason := s.lastEnd.Reason
		s.mu.Unlock()
		return nil, fmt.Errorf("backing off for %s after %s", wait.Round(time.Second), reason)
	}
	handle, err := s.launch(func(line string) {
		quoted := strconv.Quote(line)
		s.logf("lyrics: %s host stderr: %s", s.source, quoted[1:len(quoted)-1])
	})
	if err != nil {
		s.recordEndLocked(pluginHostEndLaunchFailed, pluginHostExit{Code: -1}, true, false)
		s.mu.Unlock()
		s.logf("lyrics: %s host could not be launched: %v", s.source, err)
		s.changed()
		return nil, err
	}
	session := &pluginHostSession{pluginHostHandle: handle, wake: make(chan struct{}, 1)}
	s.session = session
	s.current.Store(session)
	s.mu.Unlock()
	// 上一个进程的调用可能还没结完(计数不是从 0 起),先叫醒一次。
	session.wake <- struct{}{}
	go s.watch(session)
	go func() {
		<-session.Done()
		s.sessionEnded(session)
	}()
	s.changed()
	return session, nil
}

// verifyHost 是握手之后、加载之前的复核:对面自报套的是 seatbelt,它是这一层拉起、此刻还活着的那个进程,内核也说
// 它在沙箱里。sandbox_check 对不存在的进程、对套着别人沙箱的进程也答「在沙箱里」,所以问之前和问之后各确认一次它还
// 活着;以 70 / 71 退出的进程过不了这两次确认。三样缺一样就不加载。
func (s *pluginHostSupervisor) verifyHost(info pluginHostInfo) error {
	s.mu.Lock()
	session := s.session
	s.mu.Unlock()
	if session == nil {
		return errors.New("no host process")
	}
	err := s.kernel.verdict(info, session)
	if err != nil {
		session.mu.Lock()
		session.unverified = true
		session.mu.Unlock()
	}
	return err
}

func (k pluginHostKernel) verdict(info pluginHostInfo, session *pluginHostSession) error {
	switch {
	case info.Sandbox != "seatbelt":
		return fmt.Errorf("host reports sandbox %q", info.Sandbox)
	case !k.alive(session):
		return errors.New("host process is gone")
	case !k.Sandboxed(session.Pid()):
		return errors.New("the kernel says the host process is not sandboxed")
	case !k.alive(session):
		return errors.New("host process went away during the check")
	}
	return nil
}

// alive:这个进程还没被回收,而且进程表里还有它。
func (k pluginHostKernel) alive(session *pluginHostSession) bool {
	return !session.exited() && k.Exists(session.Pid())
}

// noteStart:一条新连接握手、加载的结果。
func (s *pluginHostSupervisor) noteStart(err error) {
	var failed *pluginStartError
	loadFailed := errors.As(err, &failed) && failed.Stage == "load"
	s.mu.Lock()
	session := s.session
	switch {
	case err == nil:
		s.loadError = ""
	case loadFailed:
		if s.loadError = failed.Code; s.loadError == "" {
			s.loadError = pluginHostEndLoadFailed
		}
	}
	s.mu.Unlock()
	if session != nil {
		session.mu.Lock()
		session.ready, session.loadFailed = err == nil, loadFailed
		session.mu.Unlock()
	}
	s.changed()
}

// noteCalls:在途的 lyrics/* 调用数变了。从 0 变成正数时记下时刻、叫醒看守。在协议客户端的锁里调,不等任何东西。
func (s *pluginHostSupervisor) noteCalls(delta int) {
	if after := s.calls.Add(int64(delta)); delta > 0 && after == int64(delta) {
		s.busySince.Store(time.Now().UnixNano())
		if session := s.current.Load(); session != nil {
			select {
			case session.wake <- struct{}{}:
			default:
			}
		}
	}
}

// noteTasks:在途的任务数变了。有任务时不计闲置;一个都没有了就从这一刻起计。
func (s *pluginHostSupervisor) noteTasks(delta int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.tasks += delta
	if s.idle != nil {
		s.idle.Stop()
		s.idle = nil
	}
	if s.tasks == 0 && !s.retired {
		s.idle = time.AfterFunc(s.policy.IdleExit, s.idleExpired)
	}
}

// idleExpired:闲置满了,让进程收尾退出。持着 s.mu 摘连接:任务开始时先在 s.mu 里记数、再去要连接(pluginSource.BeginTask),
// 所以这里看到没有任务时,不会有任务正拿着这条连接;之后来的任务要连接时它已经摘掉,另拉一个进程。
func (s *pluginHostSupervisor) idleExpired() {
	s.mu.Lock()
	if s.tasks != 0 || s.retired || s.plugin == nil {
		s.mu.Unlock()
		return
	}
	client := s.plugin.detach()
	session := s.session
	s.mu.Unlock()
	if client == nil {
		return
	}
	if session != nil {
		session.blame(pluginHostEndStopped)
	}
	client.stop()
}

// retire 收掉这个插件的进程:之后不再拉;在跑的那个先让它收尾退出(shutdown、exit),等不到就杀。返回时进程已经回收。
func (s *pluginHostSupervisor) retire() {
	s.mu.Lock()
	s.retired = true
	if s.idle != nil {
		s.idle.Stop()
		s.idle = nil
	}
	session, plugin := s.session, s.plugin
	s.mu.Unlock()
	if session != nil {
		session.blame(pluginHostEndStopped)
	}
	if plugin != nil {
		plugin.stop()
	}
	if session == nil {
		return
	}
	timer := time.NewTimer(pluginHostReapWait)
	defer timer.Stop()
	select {
	case <-session.Done():
	case <-timer.C:
		_ = session.pluginHostHandle.Kill()
		<-session.Done()
	}
}

// watch 看着一个进程到它结束。只在有调用在途时轮询:读它的 phys_footprint,过了硬杀线就杀;离最近一次心跳(这一段
// 忙碌开始之后还没收到过就从开始算)超过 HeartbeatMisses 个周期也杀。没有调用时不醒。
func (s *pluginHostSupervisor) watch(session *pluginHostSession) {
	for {
		select {
		case <-session.Done():
			return
		case <-session.wake:
		}
		ticker := time.NewTicker(s.policy.MemoryPoll)
		for s.calls.Load() > 0 {
			select {
			case <-session.Done():
				ticker.Stop()
				return
			case <-ticker.C:
			}
			if s.calls.Load() == 0 {
				break
			}
			if cause := s.overLimit(session); cause != "" {
				session.blame(cause)
				_ = session.pluginHostHandle.Kill()
				ticker.Stop()
				return
			}
		}
		ticker.Stop()
	}
}

// overLimit:这个进程此刻该不该被杀,该杀时返回原因。
func (s *pluginHostSupervisor) overLimit(session *pluginHostSession) string {
	if used, err := s.kernel.Footprint(session.Pid()); err == nil && used > s.policy.MemoryLimit {
		return pluginHostEndMemoryKilled
	}
	since := max(s.busySince.Load(), s.lastBeat.Load())
	if time.Since(time.Unix(0, since)) > time.Duration(s.policy.HeartbeatMisses)*s.policy.HeartbeatInterval {
		return pluginHostEndHeartbeatLost
	}
	return ""
}

// sessionEnded:一个进程结束了。定死因、记日志、算退避。
func (s *pluginHostSupervisor) sessionEnded(session *pluginHostSession) {
	end := session.end()
	reason, abnormal, sandbox := classifyPluginHostEnd(end)
	s.mu.Lock()
	if s.session == session {
		s.session = nil
	}
	backoff := s.recordEndLocked(reason, end.Exit, abnormal, sandbox)
	s.mu.Unlock()
	switch {
	case abnormal && backoff > 0:
		s.logf("lyrics: %s host ended: %s (exit code %d), not relaunching for %s", s.source, reason, end.Exit.Code, backoff)
	case abnormal:
		s.logf("lyrics: %s host ended: %s (exit code %d)", s.source, reason, end.Exit.Code)
	}
	if s.onEnded != nil {
		s.onEnded()
	}
	if s.onEndReason != nil {
		s.onEndReason(reason)
	}
	s.changed()
}

// recordEndLocked 记下一次进程结束,返回这之后要退避多久(0 = 下一个任务就可以再拉)。调用方持着 s.mu。
// 连着异常结束:第一次不退避;第二次起 BackoffBase、每次翻倍、最长 BackoffMax。沙箱没套上那一类马上再拉也一样,
// 第一次就按 BackoffMax。离上一次异常结束超过 CrashWindow 的不算连着。
// 退避只管隔多久再拉进程;出错多到要停用这个插件是另一层(pluginhealth.go),两边各数各的。
func (s *pluginHostSupervisor) recordEndLocked(reason string, exit pluginHostExit, abnormal, sandbox bool) time.Duration {
	now := time.Now()
	s.lastEnd = pluginHostEndRecord{Reason: reason, ExitCode: exit.Code, At: now}
	if !abnormal {
		return 0
	}
	if now.Sub(s.lastAbnormal) > s.policy.CrashWindow {
		s.streak = 0
	}
	s.streak++
	s.lastAbnormal = now
	backoff := time.Duration(0)
	switch {
	case sandbox:
		backoff = s.policy.BackoffMax
	case s.streak >= 2:
		backoff = s.policy.BackoffBase
		for i := 2; i < s.streak && backoff < s.policy.BackoffMax; i++ {
			backoff *= 2
		}
		backoff = min(backoff, s.policy.BackoffMax)
	}
	s.backoffUntil = now.Add(backoff)
	return backoff
}

// state:这个插件的进程这一刻的样子。
func (s *pluginHostSupervisor) state() pluginHostState {
	s.mu.Lock()
	defer s.mu.Unlock()
	state := pluginHostState{Running: s.session != nil, LastEnd: s.lastEnd, LoadError: s.loadError}
	if s.backoffUntil.After(time.Now()) {
		state.RetryAt = s.backoffUntil
	}
	return state
}
