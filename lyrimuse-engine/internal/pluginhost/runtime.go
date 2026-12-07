package pluginhost

import (
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"runtime"
	"runtime/debug"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/dop251/goja"
	nodeurl "github.com/dop251/goja_nodejs/url"
)

//go:embed prelude.js
var preludeSource string

var compilePrelude = sync.OnceValue(func() *goja.Program {
	return goja.MustCompile("prelude.js", preludeSource, false)
})

// errBudgetSpent:这次调用的脚本执行时间已经用完,这一段没有跑。
var errBudgetSpent = errors.New("js time budget is spent")

type internalError struct{ cause any }

func (e *internalError) Error() string { return fmt.Sprintf("internal error: %v", e.cause) }

// jsTimer 是脚本挂的一个定时器。due 是登记时按 timerClock 算的到点时刻,定时器按 (due, id) 的次序跑。
type jsTimer struct {
	owner *call
	fn    goja.Callable
	due   time.Time
	stop  func() bool
}

// waiter 是一个发给引擎、还没等到应答的 host/* 请求。resolve / reject 置空表示脚本已经不等它了(应答来了只销账)。
type waiter struct {
	owner   *call
	resolve func(any) error
	reject  func(any) error
}

type glueFuncs struct {
	load, start, abort, forget goja.Callable
}

// jsHost 独占 goja runtime。除了 run(自带锁)和 interrupt* 那几个方法,其余只许在事件循环里用。
type jsHost struct {
	s   *server
	run runState

	vm      *goja.Runtime
	glue    glueFuncs
	source  string
	current *call

	handles    map[int]*call
	nextHandle int
	timers     map[int]*jsTimer
	nextTimer  int
	waiters    map[string]*waiter
	nextID     int64
}

func newJSHost(s *server) *jsHost {
	return &jsHost{s: s, handles: map[int]*call{}, timers: map[int]*jsTimer{}, waiters: map[string]*waiter{}}
}

// ---- 跑一段脚本:预算、打断、硬线 ----

// armHardKill:Interrupt 发出之后脚本还卡在原生调用里不停,到点直接退出进程。
func (h *jsHost) armHardKill(gen uint64) {
	time.AfterFunc(h.s.lim.interruptHardKill, func() {
		if h.run.stillRunning(gen) {
			h.s.diag("the script did not stop %v after it was interrupted; exiting", h.s.lim.interruptHardKill)
			h.s.exitNow(exitUnresponsive)
		}
	})
}

// interruptIfRunning:owner 名下的脚本此刻正在跑就打断它。任何 goroutine 都能调。
func (h *jsHost) interruptIfRunning(owner *call, token interruptToken) bool {
	return h.run.interrupt(token, func(_ uint64, running *call) bool { return running == owner }, h.armHardKill)
}

// interruptRunning 打断此刻在跑的脚本,不管是谁的。
func (h *jsHost) interruptRunning(token interruptToken) bool {
	return h.run.interrupt(token, func(uint64, *call) bool { return true }, h.armHardKill)
}

// runJS 替 owner 跑一段脚本(f 里进 runtime 的每一次调用都算):用时记在 owner 头上,累计到 jsTimePerCall 就打断。
// 返回 f 的错误;goja 的 InterruptedError、StackOverflowError 这类脚本接不住的错误原样带出来。
func (h *jsHost) runJS(owner *call, vm *goja.Runtime, f func() error) (err error) {
	budget := h.s.lim.jsTimePerCall - time.Duration(owner.jsUsed.Load())
	if budget <= 0 {
		return errBudgetSpent
	}
	gen := h.run.begin(owner, vm)
	budgetTimer := time.AfterFunc(budget, func() {
		h.run.interrupt(tokenJSTime, func(running uint64, _ *call) bool { return running == gen }, h.armHardKill)
	})
	previous := h.current
	h.current = owner
	defer func() {
		if r := recover(); r != nil {
			err = &internalError{cause: r}
		}
		budgetTimer.Stop()
		owner.jsUsed.Add(int64(h.run.end()))
		vm.ClearInterrupt()
		h.current = previous
	}()
	return f()
}

// settle 处理一段脚本跑完之后的错误:被打断的、栈溢出的调用在这里应答。
func (h *jsHost) settle(owner *call, err error) {
	var interrupted *goja.InterruptedError
	var overflow *goja.StackOverflowError
	var exception *goja.Exception
	var internal *internalError
	switch {
	case err == nil:
	case errors.Is(err, errBudgetSpent):
		h.s.finish(owner, resourceLine(owner, "jsTime", "the script used up its execution time"), true)
	case errors.As(err, &interrupted):
		switch interrupted.Value() {
		case tokenJSTime:
			h.s.finish(owner, resourceLine(owner, "jsTime", "the script used up its execution time"), true)
		case tokenCancel:
			h.s.finish(owner, cancelLine(owner, h.s.cancelCodeOf(owner)), true)
		}
	case errors.As(err, &overflow):
		h.s.finish(owner, scriptErrorLine(owner, "SCRIPT_ERROR", "the script exceeded the maximum call stack size"), true)
	case errors.As(err, &exception):
		h.s.diag("uncaught exception outside the plugin's entry points: %s", truncateUTF8(exception.Error(), 300))
	case errors.As(err, &internal):
		h.s.diag("%v", internal)
		h.discardRuntime(func(c *call) []byte {
			return errorLine(c.id.raw, rpcError{Code: codeInternalError, Message: "plugin-host internal error"})
		})
	}
}

// checkMemory:堆看门狗说过了软上限时,作废 runtime、在途调用一律应答 -32802 memory。
// 只由事件循环在一个任务返回之后调:栈上还留着指向 runtime 的引用时,下面的 GC 收不回它。
func (h *jsHost) checkMemory() {
	if !h.s.memExceeded.Load() {
		return
	}
	h.discardRuntime(func(c *call) []byte { return resourceLine(c, "memory", "the plugin used too much memory") })
	runtime.GC()
	debug.FreeOSMemory()
	if heap := heapObjectsBytes(); heap >= h.s.lim.heapSoftBytes {
		h.s.diag("heap is still %d MB after discarding the runtime; exiting", heap>>20)
		h.s.exitNow(exitMemory)
		return
	}
	h.s.memExceeded.Store(false)
}

// discardRuntime 作废 runtime,在途调用(都在这个 runtime 里)一律按 line 应答。只调 dropRuntime 的话,别的在途调用的
// 定时器和宿主应答被丢掉,要等截止定时器才应答超时。
func (h *jsHost) discardRuntime(line func(*call) []byte) {
	for _, c := range h.s.activeCalls() {
		h.s.finish(c, line(c), true)
	}
	h.dropRuntime()
}

// dropRuntime 作废 runtime:模块状态清空,下一次调用用留着的脚本全文重建。
func (h *jsHost) dropRuntime() {
	for id, t := range h.timers {
		t.stop()
		delete(h.timers, id)
	}
	for key, w := range h.waiters {
		if w.resolve != nil {
			h.sendCancelRequest(key)
			w.resolve, w.reject = nil, nil
		}
	}
	h.handles = map[int]*call{}
	h.vm, h.glue = nil, glueFuncs{}
}

// ---- 建 runtime、加载 ----

type loadFailure struct {
	line []byte
}

func (h *jsHost) newRuntime() (*goja.Runtime, glueFuncs, error) {
	vm := goja.New()
	vm.SetMaxCallStackSize(h.s.lim.maxCallStackSize)

	module, exports := vm.NewObject(), vm.NewObject()
	module.Set("exports", exports)
	nodeurl.Require(vm, module)
	for _, name := range []string{"URL", "URLSearchParams"} {
		vm.GlobalObject().DefineDataProperty(name, exports.Get(name), goja.FLAG_TRUE, goja.FLAG_TRUE, goja.FLAG_FALSE)
	}

	preludeFn, err := vm.RunProgram(compilePrelude())
	if err != nil {
		return nil, glueFuncs{}, err
	}
	call, _ := goja.AssertFunction(preludeFn)
	glueValue, err := call(goja.Undefined(), h.nativeObject(vm))
	if err != nil {
		return nil, glueFuncs{}, err
	}
	glueObject := glueValue.ToObject(vm)
	var glue glueFuncs
	for name, target := range map[string]*goja.Callable{"load": &glue.load, "start": &glue.start, "abort": &glue.abort, "forget": &glue.forget} {
		fn, ok := goja.AssertFunction(glueObject.Get(name))
		if !ok {
			return nil, glueFuncs{}, fmt.Errorf("prelude.js does not return %s", name)
		}
		*target = fn
	}
	return vm, glue, nil
}

func firstLine(s string) string {
	if i := strings.IndexByte(s, '\n'); i >= 0 {
		return s[:i]
	}
	return s
}

// build 新建一个 runtime 并执行插件的模块体,用时记在 owner 头上。成功时 h.vm 就是它,返回导出的函数名;
// 失败时 runtime 丢掉,返回该怎么应答。owner 是 plugin/load 时应答按加载的错误码,否则(重建)一律按脚本出错。
func (h *jsHost) build(owner *call, source string) (names []string, failure []byte) {
	vm, glue, err := h.newRuntime()
	if err != nil {
		h.s.diag("prelude failed: %v", err)
		return nil, errorLine(owner.id.raw, rpcError{Code: codeInternalError, Message: "plugin-host internal error"})
	}
	h.vm, h.glue = vm, glue
	pluginFailure := func(loadCode, message string) []byte {
		if owner.kind != kindLoad {
			return scriptErrorLine(owner, "SCRIPT_ERROR", "the plugin could not be reloaded: "+message)
		}
		return scriptErrorLine(owner, loadCode, message)
	}
	var syntaxErr error
	var exported goja.Value
	err = h.runJS(owner, vm, func() error {
		program, err := goja.Compile("plugin.js", "(function (module, exports) {"+source+"\n})", false)
		if err != nil {
			syntaxErr = err
			return nil
		}
		body, err := vm.RunProgram(program)
		if err != nil {
			return err
		}
		exported, err = glue.load(goja.Undefined(), body)
		return err
	})
	var interrupted *goja.InterruptedError
	var exception *goja.Exception
	var overflow *goja.StackOverflowError
	switch {
	case h.s.memExceeded.Load():
		failure = resourceLine(owner, "memory", "the plugin used too much memory")
	case syntaxErr != nil:
		failure = pluginFailure("SYNTAX_ERROR", firstLine(syntaxErr.Error()))
	case err == nil && (exported == nil || goja.IsNull(exported) || goja.IsUndefined(exported)):
		failure = pluginFailure("BAD_EXPORTS", "the plugin must export lyrics.search")
	case err == nil:
		if list, ok := exported.Export().([]any); ok {
			for _, name := range list {
				names = append(names, fmt.Sprint(name))
			}
		}
		return names, nil
	case errors.Is(err, errBudgetSpent):
		failure = resourceLine(owner, "jsTime", "the script used up its execution time")
	case errors.As(err, &interrupted) && interrupted.Value() == tokenCancel:
		failure = cancelLine(owner, h.s.cancelCodeOf(owner))
	case errors.As(err, &interrupted):
		failure = resourceLine(owner, "jsTime", "the script used up its execution time")
	case errors.As(err, &exception):
		failure = pluginFailure("LOAD_FAILED", firstLine(exception.Error()))
	case errors.As(err, &overflow):
		failure = pluginFailure("LOAD_FAILED", "the script exceeded the maximum call stack size")
	default:
		h.s.diag("%v", err)
		failure = errorLine(owner.id.raw, rpcError{Code: codeInternalError, Message: "plugin-host internal error"})
	}
	h.dropRuntime()
	return nil, failure
}

func (h *jsHost) load(c *call) {
	if h.s.isDone(c) {
		return
	}
	if code := h.s.cancelCodeOf(c); code != 0 {
		h.s.finish(c, cancelLine(c, code), true)
		return
	}
	names, failure := h.build(c, c.source)
	if failure != nil {
		h.s.finish(c, failure, true)
		return
	}
	if code := h.s.cancelCodeOf(c); code != 0 {
		h.dropRuntime()
		h.s.finish(c, cancelLine(c, code), true)
		return
	}
	h.source = c.source
	hasGetLyrics := false
	for _, name := range names {
		hasGetLyrics = hasGetLyrics || name == "getLyrics"
	}
	h.s.markLoaded(hasGetLyrics)
	result, _ := json.Marshal(map[string]any{"apiVersion": pluginAPI, "exports": map[string]any{"lyrics": names}})
	h.s.finish(c, resultLine(c.id.raw, result), false)
}

// ---- 调用 ----

func (h *jsHost) start(c *call) {
	if h.s.isDone(c) {
		return
	}
	if code := h.s.cancelCodeOf(c); code != 0 {
		h.s.finish(c, cancelLine(c, code), true)
		return
	}
	if h.vm == nil {
		if _, failure := h.build(c, h.source); failure != nil {
			h.s.finish(c, failure, true)
			return
		}
	}
	vm := h.vm
	h.nextHandle++
	c.handle, c.started = h.nextHandle, true
	h.handles[c.handle] = c
	kind := "search"
	if c.kind == kindGetLyrics {
		kind = "getLyrics"
	}
	err := h.runJS(c, vm, func() error {
		_, err := h.glue.start(goja.Undefined(), vm.ToValue(c.handle), vm.ToValue(kind), vm.ToValue(c.callID),
			vm.ToValue(c.deadline.UnixMilli()), vm.ToValue(string(c.query)), vm.ToValue(string(c.item)))
		return err
	})
	h.settle(c, err)
}

func abortErrorText(code int) string {
	if code == codeDeadlineExceeded {
		return `{"code":-32801,"message":"the task deadline has passed"}`
	}
	return `{"code":-32800,"message":"the call was cancelled"}`
}

// cancelInScript 让脚本知道这次调用被取消了:触发 ctx.signal,它名下在等的 host/* 请求当场以 AbortError 结束。
// 脚本的 catch / finally 照常跑;它的函数一结束就按取消应答,到 cancelGrace 还没结束由 server 替它应答。
// 宽限到点的应答可能抢在这里前面(事件循环落后的时候):已经替它应答了也照样触发、照样结掉,跟 deliver 一样,
// 只有函数已经结束的、被作废的不再进脚本。见 15 章决策 160。
func (h *jsHost) cancelInScript(c *call) {
	code := h.s.cancelCodeOf(c)
	if !c.started {
		if !h.s.isDone(c) {
			h.s.finish(c, cancelLine(c, code), true)
		}
		return
	}
	if c.returned || h.s.isDead(c) {
		return
	}
	vm := h.vm
	if vm == nil {
		return
	}
	name, message := "AbortError", "the call was cancelled"
	if code == codeDeadlineExceeded {
		name, message = "TimeoutError", "the task deadline has passed"
	}
	err := h.runJS(c, vm, func() error {
		_, err := h.glue.abort(goja.Undefined(), vm.ToValue(c.handle), vm.ToValue(name), vm.ToValue(message))
		return err
	})
	h.settle(c, err)
	for _, key := range h.waiterKeys(c) {
		w := h.waiters[key]
		if w == nil || w.reject == nil || h.s.isDead(c) || h.vm != vm {
			continue
		}
		reject := w.reject
		w.resolve, w.reject = nil, nil
		h.settle(c, h.runJS(c, vm, func() error { return reject(abortErrorText(code)) }))
	}
}

// waiterKeys 按发出的先后列出 owner 名下还没应答的 host/* 请求。
func (h *jsHost) waiterKeys(owner *call) []string {
	var keys []string
	for key, w := range h.waiters {
		if w.owner == owner {
			keys = append(keys, key)
		}
	}
	sort.Slice(keys, func(i, j int) bool {
		return len(keys[i]) < len(keys[j]) || (len(keys[i]) == len(keys[j]) && keys[i] < keys[j])
	})
	return keys
}

func (h *jsHost) sendCancelRequest(key string) {
	id, err := strconv.ParseInt(strings.TrimPrefix(key, "n:"), 10, 64)
	if err != nil {
		return
	}
	h.s.out.send(notificationLine("$/cancelRequest", map[string]any{"id": id, "reason": "aborted"}))
}

// reap 在一次调用应答之后收拾它留下的东西:定时器取消;还没应答的 host/* 请求各发一条取消。被引擎取消的、
// 过了截止的调用不用发:那两种情况引擎自己会把它名下的请求结掉。这些请求的应答来了由 deliver 决定进不进脚本。
func (h *jsHost) reap(c *call) {
	for id, t := range h.timers {
		if t.owner == c {
			t.stop()
			delete(h.timers, id)
		}
	}
	engineSettles := h.s.cancelCodeOf(c) != 0
	for _, key := range h.waiterKeys(c) {
		w := h.waiters[key]
		if w.resolve == nil {
			continue
		}
		if !engineSettles {
			h.sendCancelRequest(key)
		}
	}
	if c.handle != 0 {
		if h.handles[c.handle] == c && h.vm != nil {
			h.glue.forget(goja.Undefined(), h.vm.ToValue(c.handle))
		}
		delete(h.handles, c.handle)
	}
}

// deliver 把引擎对一个 host/* 请求的应答送进脚本。调用已经应答过的也照送,让它的 catch / finally 跑完;
// 被作废的调用(被打断的、runtime 换过的)不送。
func (h *jsHost) deliver(key string, result, errObj json.RawMessage, isError, malformed bool) {
	w := h.waiters[key]
	if w == nil {
		return
	}
	delete(h.waiters, key)
	if w.resolve == nil || h.vm == nil || h.s.isDead(w.owner) {
		return
	}
	vm := h.vm
	err := h.runJS(w.owner, vm, func() error {
		switch {
		case malformed:
			return w.reject(`{"code":-32603,"message":"the engine sent a malformed response"}`)
		case isError:
			return w.reject(string(errObj))
		}
		return w.resolve(string(result))
	})
	if errors.Is(err, errBudgetSpent) && h.s.isDone(w.owner) {
		return
	}
	h.settle(w.owner, err)
}

// ---- 给 prelude.js 的 native ----

func (h *jsHost) nativeObject(vm *goja.Runtime) *goja.Object {
	engine := h.s.engineLimits()
	native := vm.NewObject()
	features := []any{"timeline"}
	for _, name := range []string{"match", "storage", "settings", "folder"} {
		if engine.hostMethods[name] {
			features = append(features, name)
		}
	}
	native.Set("apiVersion", pluginAPI)
	native.Set("engineVersion", engine.version)
	native.Set("features", vm.NewArray(features...))
	native.Set("maxMatchItems", maxMatchItems)

	native.Set("request", func(fc goja.FunctionCall) goja.Value {
		promise, resolve, reject := vm.NewPromise()
		sent := vm.NewObject()
		sent.Set("promise", promise)
		sent.Set("id", 0)
		fail := func(code int, message string, data map[string]any) goja.Value {
			text, _ := json.Marshal(rpcError{Code: code, Message: message, Data: data})
			reject(string(text))
			return sent
		}
		owner := h.handles[int(fc.Argument(0).ToInteger())]
		method := fc.Argument(1).String()
		if owner == nil {
			return fail(codeCancelled, "the call is no longer in flight", nil)
		}
		// 已取消的调用按它的取消原因当场结束,跟 cancelInScript 结掉在等的请求同一个错误:过了截止是 TimeoutError。
		if code := h.s.cancelCodeOf(owner); code != 0 {
			reject(abortErrorText(code))
			return sent
		}
		if h.s.isDone(owner) {
			return fail(codeCancelled, "the call is no longer in flight", nil)
		}
		capability := strings.TrimPrefix(method, "host/")
		if i := strings.IndexByte(capability, '.'); i >= 0 {
			capability = capability[:i]
		}
		if !engine.hostMethods[capability] {
			return fail(codeMethodNotFound, "the engine does not offer "+method, nil)
		}
		if len(h.waiters) >= engine.maxInFlightHostRequests {
			return fail(codeResourceExhausted, "too many host requests in flight", map[string]any{"limit": "inFlightHostRequests"})
		}
		h.nextID++
		id := strconv.FormatInt(h.nextID, 10)
		line, ok := hostRequestLine(id, method, fc.Argument(2).String())
		if !ok {
			h.nextID--
			return fail(codeInvalidParams, "the arguments are not valid JSON", nil)
		}
		if len(line) > engine.maxLineBytes {
			h.nextID--
			return fail(codeResourceExhausted, "the request does not fit in the engine's maxLineBytes", map[string]any{"limit": "lineBytes"})
		}
		h.waiters["n:"+id] = &waiter{owner: owner, resolve: resolve, reject: reject}
		h.s.out.send(line)
		sent.Set("id", h.nextID)
		return sent
	})

	native.Set("cancelRequest", func(fc goja.FunctionCall) goja.Value {
		key := "n:" + strconv.FormatInt(fc.Argument(0).ToInteger(), 10)
		if w := h.waiters[key]; w != nil && w.resolve != nil {
			h.sendCancelRequest(key)
			w.resolve, w.reject = nil, nil
		}
		return goja.Undefined()
	})

	native.Set("finish", func(fc goja.FunctionCall) goja.Value {
		owner := h.handles[int(fc.Argument(0).ToInteger())]
		if owner == nil {
			return goja.Undefined()
		}
		owner.returned = true
		var retryAfter *float64
		if v := fc.Argument(3); !goja.IsUndefined(v) && !goja.IsNull(v) {
			f := v.ToFloat()
			retryAfter = &f
		}
		h.s.completeCall(owner, fc.Argument(1).String(), fc.Argument(2).String(), retryAfter)
		return goja.Undefined()
	})

	native.Set("log", func(fc goja.FunctionCall) goja.Value {
		owner := h.current
		if handle := int(fc.Argument(0).ToInteger()); handle != 0 {
			owner = h.handles[handle]
		}
		if owner == nil || !engine.hostMethods["log"] {
			return goja.Undefined()
		}
		owner.logs++
		if owner.logs > h.s.lim.maxLogsPerCall {
			return goja.Undefined()
		}
		params := map[string]any{"level": fc.Argument(1).String(), "message": truncateUTF8(fc.Argument(2).String(), maxLogMessageBytes)}
		if owner.kind != kindLoad {
			params["call"] = owner.callID
		}
		h.s.out.send(notificationLine("host/log", params))
		return goja.Undefined()
	})

	native.Set("setTimer", func(fc goja.FunctionCall) goja.Value {
		fn, ok := goja.AssertFunction(fc.Argument(0))
		owner := h.current
		if !ok || owner == nil || h.s.isDone(owner) || h.s.cancelCodeOf(owner) != 0 {
			return vm.ToValue(0)
		}
		if owner.timers >= h.s.lim.maxTimersPerCall {
			panic(vm.NewGoError(errors.New("too many pending timers")))
		}
		delay := time.Duration(fc.Argument(1).ToFloat() * float64(time.Millisecond))
		h.nextTimer++
		id := h.nextTimer
		owner.timers++
		h.timers[id] = &jsTimer{owner: owner, fn: fn, due: h.s.clock.now().Add(max(delay, 0)), stop: h.s.clock.afterFunc(max(delay, 0), func() {
			h.s.loop.post(func() { h.fireTimer(id) })
		})}
		return vm.ToValue(id)
	})

	native.Set("clearTimer", func(fc goja.FunctionCall) goja.Value {
		id := int(fc.Argument(0).ToInteger())
		if t := h.timers[id]; t != nil {
			t.stop()
			t.owner.timers--
			delete(h.timers, id)
		}
		return goja.Undefined()
	})

	installTextNatives(vm, native, h.run.interruptPending)
	installCryptoNatives(vm, native, h.s.lim, h.run.interruptPending)
	installInflateNative(vm, native, h.s.lim, h.run.interruptPending)
	installXMLNative(vm, native, h.s.lim, h.run.interruptPending)
	return native
}

// fireTimer 是定时器 id 到点时投进事件循环的任务。各定时器由各自的 goroutine 投递,进队的次序不一定是到点的次序:
// 还挂着的定时器里按 (due, id) 排最前的不是它,就先跑最前的那个、把它重投到队尾,轮到它自己排最前时才跑它。
// 排在它前面的到点时刻都不晚于它,此刻都已经到点。见 09 章决策 513。
func (h *jsHost) fireTimer(id int) {
	if h.timers[id] == nil || h.vm == nil {
		return
	}
	if first := h.earliestTimer(); first != id {
		h.runTimer(first)
		h.s.loop.post(func() { h.fireTimer(id) })
		return
	}
	h.runTimer(id)
}

// earliestTimer:还挂着的定时器里按 (due, id) 排最前的那个;没有定时器时是 0。
func (h *jsHost) earliestTimer() int {
	first := 0
	for id, t := range h.timers {
		if first == 0 {
			first = id
			continue
		}
		f := h.timers[first]
		if t.due.Before(f.due) || (t.due.Equal(f.due) && id < first) {
			first = id
		}
	}
	return first
}

// runTimer 跑定时器 id 的回调并把它从表里拿掉;它自己那一份迟到的投递之后找不到它,什么都不做。
func (h *jsHost) runTimer(id int) {
	t := h.timers[id]
	delete(h.timers, id)
	t.owner.timers--
	if h.s.isDone(t.owner) {
		return
	}
	h.settle(t.owner, h.runJS(t.owner, h.vm, func() error {
		_, err := t.fn(goja.Undefined())
		return err
	}))
}
