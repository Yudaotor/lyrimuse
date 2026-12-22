package pluginhost

import (
	"fmt"
	"strings"
	"sync"
	"testing"
	"time"
)

// 取消、截止、收尾、各项上限在进程内的行为。时间上限都给了小值,不按产品的秒数等;
// 产品上限下真进程的表现在 process_test.go。

const quickCancelGrace = 60 * time.Millisecond

// quick 只把取消宽限缩短。
func quick(o *serverOptions) {
	o.limits.cancelGrace = quickCancelGrace
	o.limits.interruptHardKill = 5 * time.Second
}

// tightJSTime 给要看执行时间耗尽的用例。只在跑本来就要转到上限的脚本时用 setJSTimeBudget 换上:
// 加载、核对结果的脚本在这个上限下会被机器忙时的停顿截成 jsTime(09 章决策 521)。
const tightJSTime = 150 * time.Millisecond

// callTimers 替 server 起截止、取消宽限两个定时器(serverOptions.afterCall):挂上的只记下来,
// 由测试 fire 时才到点,停掉的从表里拿走。哪一步先发生由测试排定,不看机器忙不忙。
type callTimers struct {
	mu    sync.Mutex
	armed []*armedTimer
	added chan struct{}
}

type armedTimer struct {
	d time.Duration
	f func()
}

func newCallTimers() *callTimers { return &callTimers{added: make(chan struct{}, 1)} }

func (c *callTimers) afterFunc(d time.Duration, f func()) func() bool {
	a := &armedTimer{d: d, f: f}
	c.mu.Lock()
	c.armed = append(c.armed, a)
	c.mu.Unlock()
	select {
	case c.added <- struct{}{}:
	default:
	}
	return func() bool { return c.take(func(x *armedTimer) bool { return x == a }) != nil }
}

func (c *callTimers) take(match func(*armedTimer) bool) *armedTimer {
	c.mu.Lock()
	defer c.mu.Unlock()
	for i, a := range c.armed {
		if match(a) {
			c.armed = append(c.armed[:i:i], c.armed[i+1:]...)
			return a
		}
	}
	return nil
}

// armedFor 数还挂着、时长是 d 的定时器。
func (c *callTimers) armedFor(d time.Duration) int {
	c.mu.Lock()
	defer c.mu.Unlock()
	n := 0
	for _, a := range c.armed {
		if a.d == d {
			n++
		}
	}
	return n
}

// install 换上这组定时器。
func (c *callTimers) install(o *serverOptions) {
	quick(o)
	o.afterCall = c.afterFunc
}

// fire 让时长是 want 的定时器里最早挂上、还没停的那个到点;还没挂上就等它挂上。
func (c *callTimers) fire(t *testing.T, want time.Duration) {
	t.Helper()
	timeout := time.After(testWait)
	for {
		if a := c.take(func(a *armedTimer) bool { return a.d == want }); a != nil {
			a.f()
			return
		}
		select {
		case <-c.added:
		case <-timeout:
			t.Fatalf("no call timer of %v was armed within %v", want, testWait)
		}
	}
}

// holdLoop 让事件循环停在一个任务里,直到调返回的 release:这期间投进去的任务都排着。
func (h *testHost) holdLoop() (release func()) {
	h.t.Helper()
	entered, gate := make(chan struct{}), make(chan struct{})
	h.server.loop.post(func() {
		close(entered)
		<-gate
	})
	select {
	case <-entered:
	case <-time.After(testWait):
		h.fatalf("the event loop did not pick up the hold within %v", testWait)
	}
	return func() { close(gate) }
}

func wantFailure(t *testing.T, f failure, code int, dataKey, dataValue string) {
	t.Helper()
	if f.code != code || (dataKey != "" && f.data[dataKey] != dataValue) {
		t.Fatalf("got %+v, want code %d with data.%s = %q", f, code, dataKey, dataValue)
	}
}

func TestHandshakeReportsWhatTheHostIs(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, func(o *serverOptions) {
		o.sandbox, o.version = "seatbelt", "1.2.3"
		o.config = parseHostConfig(`{"maxLineBytes": 70000, "maxInFlightCalls": 3}`)
	})
	result := h.handshake(nil)
	wantValue(t, result, message{
		"protocolVersion": "0.1",
		"hostInfo":        message{"name": "lyrimuse-plugin-host", "version": "1.2.3", "runtime": "goja", "sandbox": "seatbelt"},
		"apiVersions":     []any{"0.1"},
		"capabilities":    message{"lyrics": message{"search": message{}, "getLyrics": message{}}, "heartbeat": message{}},
		"limits":          message{"maxLineBytes": 70000.0, "maxInFlightCalls": 3.0},
	})
}

func TestHostConfigCanOnlyTightenTheDeclaredLimits(t *testing.T) {
	t.Parallel()
	defaults := hostConfig{MaxLineBytes: defaultMaxLineBytes, MaxInFlightCalls: defaultMaxInFlightCalls}
	for raw, want := range map[string]hostConfig{
		``:                         defaults,
		`null`:                     defaults,
		`not json`:                 defaults,
		`{"maxInFlightCalls": 1}`:  {MaxLineBytes: defaultMaxLineBytes, MaxInFlightCalls: 1},
		`{"maxLineBytes": 65536}`:  {MaxLineBytes: 65536, MaxInFlightCalls: defaultMaxInFlightCalls},
		`{"maxLineBytes": 65535}`:  defaults,
		`{"maxLineBytes": 1e12}`:   defaults,
		`{"maxInFlightCalls": 0}`:  defaults,
		`{"maxInFlightCalls": 99}`: defaults,
		`{"sandbox": "none", "jsTimeMs": 99999, "heapSoftBytes": 1e12, "maxInFlightCalls": 2}`: {MaxLineBytes: defaultMaxLineBytes, MaxInFlightCalls: 2},
	} {
		if got := parseHostConfig(raw); got != want {
			t.Errorf("parseHostConfig(%q) = %+v, want %+v", raw, got, want)
		}
	}
}

func TestInitializeValidatesItsParams(t *testing.T) {
	t.Parallel()
	for name, adjust := range map[string]func(message){
		"no protocolVersion":       func(p message) { delete(p, "protocolVersion") },
		"protocolVersion number":   func(p message) { p["protocolVersion"] = 0.1 },
		"no engineInfo":            func(p message) { delete(p, "engineInfo") },
		"no capabilities":          func(p message) { delete(p, "capabilities") },
		"no limits":                func(p message) { delete(p, "limits") },
		"line limit too small":     func(p message) { p["limits"].(message)["maxLineBytes"] = 1024 },
		"line limit too large":     func(p message) { p["limits"].(message)["maxLineBytes"] = maxMaxLineBytes + 1 },
		"line limit fractional":    func(p message) { p["limits"].(message)["maxLineBytes"] = 70000.5 },
		"no maxResultBytes":        func(p message) { delete(p["limits"].(message), "maxResultBytes") },
		"zero in-flight requests":  func(p message) { p["limits"].(message)["maxInFlightHostRequests"] = 0 },
		"negative heartbeat":       func(p message) { p["heartbeatIntervalMs"] = -5 },
		"heartbeat not an integer": func(p message) { p["heartbeatIntervalMs"] = "1000" },
	} {
		t.Run(name, func(t *testing.T) {
			h := startInProcess(t, nil)
			params := initializeParams()
			adjust(params)
			wantFailure(t, h.failure(h.request("initialize", params)), codeInvalidParams, "", "")
			// 握手失败停在未握手状态:再来一次合规的照常成功。
			h.handshake(nil)
		})
	}
}

func TestVersionMismatchKeepsTheHostUninitialized(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	params := initializeParams()
	params["protocolVersion"] = "0.2"
	f := h.failure(h.request("initialize", params))
	wantFailure(t, f, codeInvalidParams, "reason", "unsupportedProtocolVersion")
	wantValue(t, f.data["requested"], any("0.2"))
	wantValue(t, f.data["supported"], any([]any{"0.1"}))
	wantFailure(t, h.failure(h.request("plugin/load", loadParams("module.exports = {};"))), codeInvalidState, "state", "uninitialized")
}

func TestScriptDoesNotRunBeforeLoadSucceeds(t *testing.T) {
	t.Parallel()
	// 脚本一执行就写一条日志:握手、参数不合规的加载、版本对不上的加载都不许让它执行。
	source := `console.log("the plugin ran"); module.exports = { lyrics: { async search() { return []; } } };`
	h := startInProcess(t, nil)
	wantFailure(t, h.failure(h.request("plugin/load", loadParams(source))), codeInvalidState, "state", "uninitialized")
	h.handshake(nil)
	wantFailure(t, h.failure(h.search("x")), codeInvalidState, "state", "ready")

	wrongMedia := loadParams(source)
	wrongMedia["source"].(message)["mediaType"] = "application/wasm"
	wantFailure(t, h.failure(h.request("plugin/load", wrongMedia)), codeInvalidParams, "", "")

	for _, apiVersion := range []any{"0.2", "1", 0.1, nil} {
		wrongAPI := loadParams(source)
		wrongAPI["manifest"].(message)["apiVersion"] = apiVersion
		wantFailure(t, h.failure(h.request("plugin/load", wrongAPI)), codePluginError, "code", "UNSUPPORTED_API_VERSION")
	}
	for name, params := range map[string]message{
		"no source":    {"manifest": message{"apiVersion": "0.1"}},
		"no manifest":  {"source": message{"mediaType": "text/javascript", "text": source}},
		"text missing": {"manifest": message{"apiVersion": "0.1"}, "source": message{"mediaType": "text/javascript"}},
	} {
		if f := h.failure(h.request("plugin/load", params)); f.code != codeInvalidParams {
			t.Fatalf("%s: got %+v", name, f)
		}
	}
	// 到这里脚本一次都没执行过:下一条来自 plugin-host 的报文才是它的那条日志。
	loadID := h.request("plugin/load", loadParams(source))
	wantValue(t, paramsOf(h.hostRequest("host/log"))["message"], any("the plugin ran"))
	h.result(loadID)
}

func TestLoadFailuresLeaveTheHostReady(t *testing.T) {
	t.Parallel()
	// 这张表不收紧执行时间上限:tightJSTime 会被忙机器上的停顿顶穿,把无限递归的 LOAD_FAILED 截成 jsTime(09 章决策 512)。
	h := startInProcess(t, nil)
	h.handshake(nil)
	for source, want := range map[string]string{
		`module.exports = { lyrics: { async search() { return [ } } };`: "SYNTAX_ERROR",
		`export default { lyrics: {} };`:                                "SYNTAX_ERROR",
		`throw new Error("top-level failure");`:                         "LOAD_FAILED",
		`function f() { f(); } f();`:                                    "LOAD_FAILED",
		`module.exports = { lyrics: { getLyrics: async () => ({}) } };`: "BAD_EXPORTS",
		`module.exports = null;`:                                        "BAD_EXPORTS",
		`module.exports = { lyrics: null };`:                            "BAD_EXPORTS",
		`exports.search = async () => [];`:                              "BAD_EXPORTS",
	} {
		f := h.failure(h.request("plugin/load", loadParams(source)))
		if f.code != codePluginError || f.data["code"] != want {
			t.Fatalf("%s: got %+v, want %s", source, f, want)
		}
	}
	wantFailure(t, h.failure(h.search("x")), codeInvalidState, "state", "ready")
	fast := startInProcess(t, quick)
	fast.handshake(nil)
	fast.setJSTimeBudget(tightJSTime)
	wantFailure(t, fast.failure(fast.request("plugin/load", loadParams(`for (;;) {}`))), codeResourceExhausted, "limit", "jsTime")
	wantFailure(t, fast.failure(fast.search("x")), codeInvalidState, "state", "ready")

	// 导出可以挂在 exports 上,lyrics 可以是函数对象;加载成功后 this 是 lyrics 那个对象。
	h.load(`function lyrics() {} lyrics.tag = "ns"; lyrics.search = async function () { return [{ id: this.tag, title: "t", artist: "" }]; };
		exports.lyrics = lyrics;`)
	result, _ := h.result(h.search("x")).(message)
	wantValue(t, result["items"].([]any)[0].(message)["id"], any("ns"))
	wantFailure(t, h.failure(h.request("plugin/load", loadParams(`module.exports = {};`))), codeInvalidState, "state", "loaded")
	wantFailure(t, h.failure(h.request("lyrics/getLyrics", message{})), codeMethodNotFound, "reason", "notExported")
}

func TestCallParamsAreValidated(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.ready(valuePlugin(map[string]string{"x": `return 1;`}))
	good := func() message {
		return message{"call": message{"id": "c", "task": "t", "timeoutMs": 1000}, "query": queryFor("x"), "item": message{"id": "1"}}
	}
	for name, adjust := range map[string]func(message){
		"no call":           func(p message) { delete(p, "call") },
		"call.id number":    func(p message) { p["call"].(message)["id"] = 7 },
		"no call.task":      func(p message) { delete(p["call"].(message), "task") },
		"timeout zero":      func(p message) { p["call"].(message)["timeoutMs"] = 0 },
		"timeout fraction":  func(p message) { p["call"].(message)["timeoutMs"] = 10.5 },
		"timeout string":    func(p message) { p["call"].(message)["timeoutMs"] = "1000" },
		"query not object":  func(p message) { p["query"] = "x" },
		"query array":       func(p message) { p["query"] = []any{} },
		"getLyrics no item": func(p message) { delete(p, "item") },
	} {
		method := "lyrics/search"
		if strings.HasPrefix(name, "getLyrics") {
			method = "lyrics/getLyrics"
		}
		params := good()
		adjust(params)
		if f := h.failure(h.request(method, params)); f.code != codeInvalidParams {
			t.Fatalf("%s: got %+v", name, f)
		}
	}
	wantValue(t, h.value(h.search("x")), any(1.0))
}

func TestCancelLetsTheScriptCleanUpAndAnswersCancelled(t *testing.T) {
	t.Parallel()
	timers := newCallTimers()
	h := startInProcess(t, timers.install)
	h.ready(valuePlugin(map[string]string{
		"single-flight": `state.refreshing = true;
			ctx.signal.addEventListener("abort", () => { state.sawAbort = ctx.signal.reason.name; });
			try { await ctx.fetch("https://lyrics.example/token"); return "completed"; }
			catch (e) { state.caught = e.name + ":" + e.code; return "swallowed"; }
			finally { state.refreshing = false; }`,
		"report": `return [state.refreshing, state.sawAbort, state.caught];`,
		"after-cancel": `ctx.signal.addEventListener("abort", () => { state.late = "pending"; state.lateTimer = setTimeout(() => {}, 0);
				ctx.fetch("https://lyrics.example/late").catch((e) => { state.late = e.name; ctx.log("cleaned up"); }); });
			ctx.log("waiting"); await new Promise(() => {});`,
		"late": `return [state.late, state.lateTimer];`,
	}))
	id := h.search("single-flight")
	fetch := h.hostRequest("host/fetch")
	h.notify("$/cancelRequest", message{"id": id, "reason": "superseded"})
	// 脚本接住了取消、正常返回,应答仍然是 -32800;用不着等满宽限期。
	wantFailure(t, h.failure(id), codeCancelled, "", "")
	// 引擎随后对那个 host/fetch 的 -32800 只销账,不再进脚本。
	h.replyError(fetch, -32800, "cancelled", nil)
	wantValue(t, h.value(h.search("report")), any([]any{false, "AbortError", "AbortError:-32800"}))

	// 已取消的调用再发 host/* 请求:不上线,当场以 AbortError 结束;定时器不再挂。
	// 脚本跑起来(第一条日志)之后才取消:事件循环还没排到它时取消就到了,脚本根本不跑,直接按取消应答。
	id = h.search("after-cancel")
	h.hostRequest("host/log")
	h.notify("$/cancelRequest", message{"id": id})
	h.hostRequest("host/log")
	timers.fire(t, quickCancelGrace)
	wantFailure(t, h.failure(id), codeCancelled, "", "")
	wantValue(t, h.value(h.search("late")), any([]any{"AbortError", 0.0}))
}

func TestCancelGraceThenTheHostAnswersForTheScript(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, quick)
	h.ready(valuePlugin(map[string]string{
		"hang":  `ctx.log("started"); await new Promise(() => {});`,
		"spin":  `ctx.log("started"); for (;;) {}`,
		"after": `return "alive";`,
	}))
	for _, title := range []string{"hang", "spin"} {
		id := h.search(title)
		h.hostRequest("host/log")
		started := time.Now()
		h.notify("$/cancelRequest", message{"id": id})
		wantFailure(t, h.failure(id), codeCancelled, "", "")
		if waited := time.Since(started); waited < 50*time.Millisecond {
			t.Fatalf("%s: answered after %v, before the grace period", title, waited)
		}
	}
	wantValue(t, h.value(h.search("after")), any("alive"))
	// 取消已经应答过的、不存在的 id,取消别的类型的 id:都忽略。
	h.notify("$/cancelRequest", message{"id": 2})
	h.notify("$/cancelRequest", message{"id": 424242})
	h.notify("$/cancelRequest", message{"id": "2"})
	h.notify("$/cancelRequest", message{"id": nil})
	h.notify("$/cancelRequest", message{})
	h.sync()
}

func TestCancelOnlyTouchesTheCancelledCall(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, quick)
	h.ready(valuePlugin(map[string]string{
		"a": `try { await ctx.fetch("https://lyrics.example/a", { signal: ctx.signal }); } catch (e) { return "a:" + e.name; }`,
		"b": `return "b:" + (await ctx.fetch("https://lyrics.example/b")).status;`,
	}))
	a := h.search("a")
	h.hostRequest("host/fetch")
	b := h.search("b")
	fetchB := h.hostRequest("host/fetch")
	h.notify("$/cancelRequest", message{"id": a})
	// 脚本把 ctx.signal 明着传给了 fetch:引擎取消调用时会自己结掉它名下的请求,plugin-host 不为它发取消,
	// 下一条就是调用的应答。
	wantFailure(t, h.failure(a), codeCancelled, "", "")
	h.reply(fetchB, textResponse(200, ""))
	wantValue(t, h.value(b), any("b:200"))
}

// 截止、宽限两个定时器由测试拨(callTimers):截止前脚本一定已经跑到要等的地方,宽限到点前监听器一定已经跑完,
// 机器多忙都是同一个次序。见 15 章决策 160。
func TestDeadlineIsEnforcedByTheHostItself(t *testing.T) {
	t.Parallel()
	timers := newCallTimers()
	h := startInProcess(t, timers.install)
	h.ready(valuePlugin(map[string]string{
		"hang":      `ctx.signal.addEventListener("abort", () => { state.reason = ctx.signal.reason.name; ctx.log("aborted"); }); ctx.log("waiting"); await new Promise(() => {});`,
		"throwLate": `try { await ctx.fetch("https://lyrics.example/slow"); } catch (e) { state.fetchError = e.name + ":" + e.code; throw e; }`,
		"report":    `return [state.reason, state.fetchError];`,
	}))
	const timeout = 40 * time.Millisecond
	hang := h.searchWithin("hang", int(timeout/time.Millisecond))
	h.hostRequest("host/log")
	timers.fire(t, timeout)
	h.hostRequest("host/log")
	// 脚本不理截止、一直不结束:宽限到点由 plugin-host 自己替它应答,引擎没发过取消。
	timers.fire(t, quickCancelGrace)
	wantFailure(t, h.failure(hang), codeDeadlineExceeded, "", "")
	id := h.searchWithin("throwLate", int(timeout/time.Millisecond))
	h.hostRequest("host/fetch")
	timers.fire(t, timeout)
	// 过了截止引擎自己会结掉这次调用名下的请求,plugin-host 不为它们发取消:下一条就是调用的应答。
	wantFailure(t, h.failure(id), codeDeadlineExceeded, "", "")
	wantValue(t, h.value(h.search("report")), any([]any{"TimeoutError", "TimeoutError:-32801"}))
}

// 事件循环落在后面、宽限到点先替脚本应答了:之后排到的取消照样触发 ctx.signal、结掉在等的请求,脚本的 catch 照常跑。
func TestDeadlineReachesTheScriptEvenWhenTheGraceAnswersFirst(t *testing.T) {
	t.Parallel()
	timers := newCallTimers()
	h := startInProcess(t, timers.install)
	h.ready(valuePlugin(map[string]string{
		"hang": `ctx.signal.addEventListener("abort", () => { state.reason = ctx.signal.reason.name; });
			try { await ctx.fetch("https://lyrics.example/slow"); } catch (e) { state.fetchError = e.name + ":" + e.code; }
			await new Promise(() => {});`,
		"report": `return [state.reason, state.fetchError];`,
	}))
	id := h.search("hang")
	h.hostRequest("host/fetch")
	release := h.holdLoop()
	timers.fire(t, 20*time.Second)
	timers.fire(t, quickCancelGrace)
	wantFailure(t, h.failure(id), codeDeadlineExceeded, "", "")
	release()
	wantValue(t, h.value(h.search("report")), any([]any{"TimeoutError", "TimeoutError:-32801"}))
}

// 调用已经取消、事件循环还没排到 cancelInScript 时脚本又发 host/* 请求:不上线,按这次的取消原因当场结束。
// 事件循环停住期间先送进第一个 fetch 的应答、再让调用取消,放开后脚本先拿到应答、接着发第二个请求,
// 这时 ctx.signal 还没触发。cancel 让调用取消(截止到点或引擎的 $/cancelRequest)。
func requestBeforeTheCancelReachesTheScript(t *testing.T, cancel func(h *testHost, timers *callTimers, id int)) (failure, any) {
	t.Helper()
	timers := newCallTimers()
	h := startInProcess(t, timers.install)
	h.ready(valuePlugin(map[string]string{
		"late": `await ctx.fetch("https://lyrics.example/first");
			const abortedBefore = ctx.signal.aborted;
			try { await ctx.fetch("https://lyrics.example/second"); state.second = ["sent"]; }
			catch (e) { state.second = [e.name, e.code, abortedBefore]; }
			return "returned";`,
		"report": `return state.second;`,
	}))
	id := h.search("late")
	first := h.hostRequest("host/fetch")
	release := h.holdLoop()
	h.reply(first, textResponse(200, ""))
	h.sync()
	cancel(h, timers, id)
	h.sync()
	release()
	answer := h.failure(id)
	return answer, h.value(h.search("report"))
}

func TestRequestAfterTheDeadlineEndsAsTimeoutError(t *testing.T) {
	t.Parallel()
	answer, second := requestBeforeTheCancelReachesTheScript(t, func(h *testHost, timers *callTimers, id int) {
		timers.fire(t, 20*time.Second)
	})
	wantFailure(t, answer, codeDeadlineExceeded, "", "")
	wantValue(t, second, any([]any{"TimeoutError", -32801.0, false}))
}

func TestRequestAfterACancelEndsAsAbortError(t *testing.T) {
	t.Parallel()
	answer, second := requestBeforeTheCancelReachesTheScript(t, func(h *testHost, timers *callTimers, id int) {
		h.notify("$/cancelRequest", message{"id": id})
	})
	wantFailure(t, answer, codeCancelled, "", "")
	wantValue(t, second, any([]any{"AbortError", -32800.0, false}))
}

func TestShutdownCancelsCallsBeforeAnswering(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, quick)
	h.ready(valuePlugin(map[string]string{
		"fetch": `await ctx.fetch("https://lyrics.example/x"); return 1;`,
		"hang":  `await new Promise(() => {});`,
	}))
	first := h.search("fetch")
	h.hostRequest("host/fetch")
	second := h.search("hang")
	shutdown := h.request("shutdown", nil)
	rejected := h.search("fetch")
	// 四条应答按 id 收齐。补发的那次调用什么时候被读到取决于这一头什么时候写完:它的应答排在 shutdown 的应答前后都对,
	// 别按到达的先后数它。
	codes, arrived := map[int]int{}, map[int]int{}
	var shutdownReply message
	for len(codes) < 4 {
		msg := h.next()
		id := idOf(msg)
		e, _ := msg["error"].(message)
		code, _ := e["code"].(float64)
		codes[id], arrived[id] = int(code), len(arrived)
		if id == shutdown {
			shutdownReply = msg
		}
	}
	// 收到 shutdown 之后不接新调用;在途的两个按取消应答;shutdown 自己成功,结果是 null。
	wantValue(t, codes, map[int]int{first: codeCancelled, second: codeCancelled, rejected: codeInvalidState, shutdown: 0})
	if result, answered := shutdownReply["result"]; !answered || result != nil {
		t.Fatalf("shutdown should succeed with a null result, got %v", shutdownReply)
	}
	// 在途的两个都排在 shutdown 的应答之前。
	if arrived[shutdown] < arrived[first] || arrived[shutdown] < arrived[second] {
		t.Fatalf("shutdown was answered before a call in flight: arrival order %v", arrived)
	}
	wantFailure(t, h.failure(h.request("shutdown", nil)), codeInvalidState, "state", "shuttingDown")
	h.notify("exit", nil)
	wantValue(t, h.waitExit(), exitAfterShutdown)
}

func TestExitCodesFollowShutdown(t *testing.T) {
	t.Parallel()
	t.Run("exit without shutdown", func(t *testing.T) {
		h := startInProcess(t, nil)
		h.handshake(nil)
		h.notify("exit", nil)
		wantValue(t, h.waitExit(), exitWithoutShutdown)
	})
	t.Run("exit before the handshake", func(t *testing.T) {
		h := startInProcess(t, nil)
		h.notify("exit", nil)
		wantValue(t, h.waitExit(), exitWithoutShutdown)
	})
	t.Run("engine disconnects", func(t *testing.T) {
		h := startInProcess(t, nil)
		h.handshake(nil)
		h.in.Close()
		wantValue(t, h.waitExit(), exitWithoutShutdown)
	})
	t.Run("engine disconnects after shutdown", func(t *testing.T) {
		h := startInProcess(t, nil)
		h.handshake(nil)
		h.result(h.request("shutdown", nil))
		h.in.Close()
		wantValue(t, h.waitExit(), exitAfterShutdown)
	})
}

func TestJSTimeBudgetIsPerCallAndCumulative(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, quick)
	h.ready(valuePlugin(map[string]string{
		"spin": `for (;;) {}`,
		// 每一段都不到上限,加起来超了:等网络的时间不算,脚本执行的时间跨续体累计。
		"slices": `for (let i = 0; i < 20; i++) { const until = Date.now() + 40; while (Date.now() < until) {} await ctx.fetch("https://lyrics.example/" + i); }
			return "never";`,
		"catch":  `try { for (;;) {} } catch (e) { return "caught"; } finally { state.finallyRan = true; }`,
		"report": `return state.finallyRan === true;`,
	}))
	h.setJSTimeBudget(tightJSTime)
	started := time.Now()
	wantFailure(t, h.failure(h.search("spin")), codeResourceExhausted, "limit", "jsTime")
	if waited := time.Since(started); waited < 140*time.Millisecond {
		t.Fatalf("interrupted after %v, before the budget", waited)
	}

	// 脚本的 try / catch / finally 接不住打断。
	wantFailure(t, h.failure(h.search("catch")), codeResourceExhausted, "limit", "jsTime")
	h.setJSTimeBudget(10 * time.Second)
	wantValue(t, h.value(h.search("report")), any(false))

	// 放在最后:预算恰好在请求发出、还没等到应答时用完的话,jsTime 的应答后面还跟着一条那个请求的取消。
	h.setJSTimeBudget(tightJSTime)
	id := h.search("slices")
	for {
		msg := h.next()
		if msg["method"] == "host/fetch" {
			h.reply(msg, textResponse(200, ""))
			continue
		}
		if msg["method"] == "$/cancelRequest" {
			continue
		}
		e, _ := msg["error"].(message)
		if idOf(msg) != id || e["data"].(message)["limit"] != "jsTime" {
			t.Fatalf("got %v", msg)
		}
		break
	}
}

// 等定时器、等引擎应答的时间不算脚本执行时间。脚本自己那几步按墙钟记账,机器忙时会记多,所以看宿主记的账:
// 等待期间一点不涨,醒来之后涨的不超过这段时间量到的墙钟。什么时候醒由测试放行。
func TestWaitingDoesNotCountAsJSTime(t *testing.T) {
	t.Parallel()
	const waited = 90 * time.Millisecond
	for name, c := range map[string]struct {
		script string
		// started 等脚本挂上要等的东西,返回让它醒来的函数。
		started func(h *testHost, timer <-chan func()) (wake func())
	}{
		"timer": {`await new Promise((r) => setTimeout(r, 1)); return null;`, func(h *testHost, timer <-chan func()) func() {
			select {
			case fire := <-timer:
				return fire
			case <-time.After(testWait):
				h.fatalf("the script set no timer within %v", testWait)
				return nil
			}
		}},
		"engine reply": {`await ctx.fetch("https://lyrics.example/slow"); return null;`, func(h *testHost, _ <-chan func()) func() {
			fetch := h.hostRequest("host/fetch")
			return func() { h.reply(fetch, textResponse(200, "")) }
		}},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			timer := make(chan func(), 1)
			h := startInProcess(t, func(o *serverOptions) {
				o.clock = timerClock{now: time.Now, afterFunc: func(_ time.Duration, f func()) func() bool {
					timer <- f
					return func() bool { return false }
				}}
			})
			h.ready(valuePlugin(map[string]string{"x": c.script}))
			id := h.search("x")
			wake := c.started(h, timer)
			var waiting *call
			h.onLoop(func() { waiting = h.server.activeCalls()[0] })
			tally := func() time.Duration {
				return time.Duration(waiting.jsUsed.Load()) + h.server.js.run.elapsedFor(waiting)
			}
			before := tally()
			// 剩下的预算正好是要等的时长:等待要是算进去,醒来时预算已经用完。
			budget := before + waited
			h.setJSTimeBudget(budget)
			time.Sleep(waited)
			if now := tally(); now != before {
				t.Fatalf("the tally went from %v to %v while the script was only waiting", before, now)
			}
			woken := time.Now()
			wake()
			msg := h.response(id)
			h.onLoop(func() {})
			after := tally()
			if grew, took := after-before, time.Since(woken); grew > took {
				t.Fatalf("the tally grew by %v within %v of waking up", grew, took)
			}
			// 醒来之后那几步自己被停顿拖过了预算,才许以 jsTime 收场。
			if msg["error"] != nil && after < budget {
				t.Fatalf("failed with %v of %v on the tally: %v", after, budget, msg["error"])
			}
		})
	}
}

func TestInterruptedCallIsDeadAndItsRequestsAreCancelled(t *testing.T) {
	t.Parallel()
	h := spinOutlivingTheTest(t)
	h.ready(valuePlugin(map[string]string{
		"spin-after-fetch": `ctx.fetch("https://lyrics.example/pending").then(() => { state.resumed = true; }, () => { state.resumed = true; });
			await null; for (;;) {}`,
		"report": `return state.resumed === true;`,
	}))
	id := h.search("spin-after-fetch")
	fetch := h.hostRequest("host/fetch")
	// 请求上了线才打断,不靠执行时间上限到点:机器忙时上限可能在脚本发出请求之前就到。
	if !h.server.js.interruptRunning(tokenJSTime) {
		t.Fatal("the script was not running after it sent the request")
	}
	wantFailure(t, h.failure(id), codeResourceExhausted, "limit", "jsTime")
	// 引擎不知道这次调用为什么没了:plugin-host 为它名下还在途的请求发取消。
	wantValue(t, paramsOf(h.hostRequest("$/cancelRequest"))["id"], fetch["id"])
	// 之后的应答不再进脚本。
	h.replyError(fetch, -32800, "cancelled", nil)
	wantValue(t, h.value(h.search("report")), any(false))
}

func TestCallInterruptedAfterCancelNeverRunsAgain(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, quick)
	h.ready(valuePlugin(map[string]string{
		"spin-after-fetch": `ctx.fetch("https://lyrics.example/pending").then(() => { state.resumed = true; }, () => { state.resumed = true; });
			await null; for (;;) {}`,
		"report": `return state.resumed === true;`,
	}))
	id := h.search("spin-after-fetch")
	fetch := h.hostRequest("host/fetch")
	h.notify("$/cancelRequest", message{"id": id})
	// 脚本不理会取消、一直在转:宽限期到了被打断。它的执行时间还远没用完,之后引擎对那个请求的 -32800 也不许再进脚本。
	wantFailure(t, h.failure(id), codeCancelled, "", "")
	h.replyError(fetch, -32800, "cancelled", nil)
	wantValue(t, h.value(h.search("report")), any(false))
}

// 宽限到点时脚本正在跑、打断已经发出,这一段却恰好跑完:runJS 收尾时把没落地的打断清掉。宿主仍要替它应答。
// 这一段「脚本」由测试在事件循环里开、关,宽限就在两者之间到点。
func TestGraceAnswersEvenWhenItsInterruptMissesTheScript(t *testing.T) {
	t.Parallel()
	timers := newCallTimers()
	h := startInProcess(t, timers.install)
	h.ready(valuePlugin(map[string]string{"hang": `ctx.log("waiting"); await new Promise(() => {});`, "after": `return "alive";`}))
	id := h.search("hang")
	h.hostRequest("host/log")
	h.notify("$/cancelRequest", message{"id": id})
	h.sync()
	calls := h.server.activeCalls()
	if len(calls) != 1 {
		t.Fatalf("%d calls in flight", len(calls))
	}
	running, finishing := make(chan struct{}), make(chan struct{})
	h.server.loop.post(func() {
		js := h.server.js
		js.run.begin(calls[0], js.vm)
		close(running)
		<-finishing
		js.run.end()
		js.vm.ClearInterrupt()
	})
	select {
	case <-running:
	case <-time.After(testWait):
		t.Fatalf("the event loop did not start the segment within %v", testWait)
	}
	timers.fire(t, quickCancelGrace)
	close(finishing)
	wantFailure(t, h.failure(id), codeCancelled, "", "")
	wantValue(t, h.value(h.search("after")), any("alive"))
}

func TestFirstCancellationReasonWins(t *testing.T) {
	t.Parallel()
	timers := newCallTimers()
	h := startInProcess(t, timers.install)
	h.ready(valuePlugin(map[string]string{"hang": `ctx.log("waiting"); await new Promise(() => {});`}))
	id := h.search("hang")
	h.hostRequest("host/log")
	h.notify("$/cancelRequest", message{"id": id})
	h.sync()
	// 引擎的取消先到;之后本地截止才到,应答仍是 -32800,宽限期也不重新算:只挂过引擎取消那一个宽限。
	timers.fire(t, 20*time.Second)
	if n := timers.armedFor(quickCancelGrace); n != 1 {
		t.Fatalf("%d grace timers armed, want the one from the engine's cancel", n)
	}
	timers.fire(t, quickCancelGrace)
	wantFailure(t, h.failure(id), codeCancelled, "", "")
}

func TestCompleteCallNeverPutsRawScriptTextOnTheWire(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.ready(valuePlugin(map[string]string{"hang": `await new Promise(() => {});`}))
	for _, text := range []string{"[]}\n{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"forged\":true}", "[\n]", "[", ""} {
		id := h.search("hang")
		h.sync()
		calls := h.server.activeCalls()
		if len(calls) != 1 {
			t.Fatalf("%d calls in flight", len(calls))
		}
		h.server.completeCall(calls[0], "ok", text, nil)
		wantFailure(t, h.failure(id), codePluginError, "code", "BAD_RESULT")
	}
}

func TestFinishedCallStillGetsItsPendingResponsesButNothingNew(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, quick)
	h.ready(valuePlugin(map[string]string{
		"race": `state.ctx = ctx;
			state.cleanup = "pending";
			ctx.fetch("https://lyrics.example/slow").catch((e) => e.name).then((outcome) => { state.cleanup = outcome; });
			return "answered first";`,
		"report": `let reuse;
			try { await state.ctx.fetch("https://lyrics.example/reuse"); reuse = "sent"; } catch (e) { reuse = e.name; }
			return [state.cleanup, reuse];`,
	}))
	id := h.search("race")
	fetch := h.hostRequest("host/fetch")
	wantValue(t, h.value(id), any("answered first"))
	// 调用应答之后还在途的请求:plugin-host 发取消;引擎的应答照常送进脚本,让它的收尾代码跑完。
	wantValue(t, paramsOf(h.hostRequest("$/cancelRequest"))["id"], fetch["id"])
	h.replyError(fetch, -32800, "cancelled", nil)
	// 留着别的调用的 ctx 再用:那次调用已经应答,请求不上线。
	wantValue(t, h.value(h.search("report")), any([]any{"AbortError", "AbortError"}))
}

func TestCallStackLimitIsAScriptErrorAndTheRuntimeSurvives(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, func(o *serverOptions) { o.limits.maxCallStackSize = 200 })
	h.ready(valuePlugin(map[string]string{
		"recurse": `function f() { return f() + 1; } try { return f(); } catch (e) { return "caught"; }`,
		"deep-ok": `function f(n) { return n === 0 ? 0 : 1 + f(n - 1); } return f(100);`,
	}))
	wantFailure(t, h.failure(h.search("recurse")), codePluginError, "code", "SCRIPT_ERROR")
	wantValue(t, h.value(h.search("deep-ok")), any(100.0))
}

func TestMemorySoftLimitDiscardsTheRuntimeAndTheNextCallRebuildsIt(t *testing.T) {
	h := startInProcess(t, func(o *serverOptions) {
		o.limits.heapSoftBytes = heapObjectsBytes() + 96<<20
		o.limits.heapHardBytes = 1 << 40
		o.limits.heapPollInterval = 2 * time.Millisecond
		o.limits.jsTimePerCall = 20 * time.Second
	})
	h.ready(`let generation = 0;` + valuePlugin(map[string]string{
		"hog":    `generation++; const keep = []; for (let i = 0; i < 4096; i++) { keep.push(new Uint8Array(1 << 20)); await null; } return "not stopped";`,
		"wait":   `generation++; await ctx.fetch("https://lyrics.example/slow"); return "not stopped";`,
		"report": `return generation;`,
	}))
	waiting := h.search("wait")
	fetch := h.hostRequest("host/fetch")
	hog := h.search("hog")
	// 作废的是整个 runtime:同一个 runtime 里在途的别的调用一起按内存超限应答,它们在途的请求各发一条取消。
	seen := map[int]bool{}
	for len(seen) < 3 {
		msg := h.next()
		if msg["method"] == "$/cancelRequest" {
			wantValue(t, paramsOf(msg)["id"], fetch["id"])
			seen[-1] = true
			continue
		}
		e, _ := msg["error"].(message)
		if code, _ := e["code"].(float64); int(code) != codeResourceExhausted || e["data"].(message)["limit"] != "memory" {
			t.Fatalf("got %v", msg)
		}
		seen[idOf(msg)] = true
	}
	if !seen[waiting] || !seen[hog] {
		t.Fatalf("answered %v", seen)
	}
	// 模块状态清空了:重建出来的 runtime 里 generation 从 0 起。进程和连接都还在。
	wantValue(t, h.value(h.search("report")), any(0.0))
}

func TestMemoryLimitDuringLoadLeavesTheHostReady(t *testing.T) {
	h := startInProcess(t, func(o *serverOptions) {
		o.limits.heapSoftBytes = heapObjectsBytes() + 96<<20
		o.limits.heapHardBytes = 1 << 40
		o.limits.heapPollInterval = 2 * time.Millisecond
		o.limits.jsTimePerCall = 20 * time.Second
	})
	h.handshake(nil)
	hog := `const keep = []; for (let i = 0; i < 4096; i++) keep.push(new Uint8Array(1 << 20).fill(1, 0, 4096));`
	wantFailure(t, h.failure(h.request("plugin/load", loadParams(hog))), codeResourceExhausted, "limit", "memory")
	h.load(valuePlugin(map[string]string{"x": `return "loaded after all";`}))
	wantValue(t, h.value(h.search("x")), any("loaded after all"))
}

func TestMemoryHardLimitExitsTheProcess(t *testing.T) {
	h := startInProcess(t, func(o *serverOptions) {
		o.limits.heapSoftBytes = 1 << 40
		o.limits.heapHardBytes = heapObjectsBytes() + 64<<20
		o.limits.heapPollInterval = 2 * time.Millisecond
	})
	h.ready(valuePlugin(map[string]string{"x": `const keep = []; for (let i = 0; i < 128; i++) keep.push(new Uint8Array(1 << 20));
		await new Promise((r) => setTimeout(r, 2000)); return keep.length;`}))
	h.search("x")
	wantValue(t, h.waitExit(), exitMemory)
}

func TestScriptStuckInANativeCallExitsTheProcess(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, func(o *serverOptions) { o.limits.interruptHardKill = 60 * time.Millisecond })
	h.ready(valuePlugin(map[string]string{"x": `stuck(); return "returned";`}))
	// 进程内的事件循环退不掉,所以不用 endlessNativeCall:卡住的原生调用由测试给,测试结束时放它回来。
	// 确定卡在里面了才打断;执行时间上限到点发出的打断由真进程那条
	// TestAdversarialNativeCallThatCannotBeInterruptedEndsTheProcess 守着。
	entered, gate := make(chan struct{}), make(chan struct{})
	t.Cleanup(func() { close(gate) })
	h.onLoop(func() {
		h.server.js.vm.GlobalObject().Set("stuck", func() {
			close(entered)
			<-gate
		})
	})
	h.search("x")
	select {
	case <-entered:
	case <-time.After(testWait):
		h.fatalf("the script did not reach the native call within %v", testWait)
	}
	if !h.server.js.interruptRunning(tokenJSTime) {
		t.Fatal("no script was running inside the native call")
	}
	wantValue(t, h.waitExit(), exitUnresponsive)
}

// spinOutlivingTheTest 起一个执行时间上限比测试的等待还长的宿主:等脚本转完才做的事,测试先等满 testWait 报错。
// 测试结束时打断还在转的脚本,不让它占着测试进程的一个核。
func spinOutlivingTheTest(t *testing.T) *testHost {
	t.Helper()
	h := startInProcess(t, func(o *serverOptions) {
		o.limits.jsTimePerCall, o.limits.interruptHardKill = time.Hour, 5*time.Second
	})
	t.Cleanup(func() { h.server.js.interruptRunning(tokenJSTime) })
	return h
}

func (h *testHost) scriptRunning() bool {
	r := &h.server.js.run
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.active
}

func TestEngineDisconnectExitsEvenWhileTheScriptSpins(t *testing.T) {
	t.Parallel()
	h := spinOutlivingTheTest(t)
	h.ready(valuePlugin(map[string]string{"spin": `ctx.log("spinning"); for (;;) {}`}))
	h.search("spin")
	h.hostRequest("host/log")
	h.in.Close()
	wantValue(t, h.waitExit(), exitWithoutShutdown)
	if !h.scriptRunning() {
		t.Fatal("the script stopped before the host exited")
	}
}

func TestReaderAnswersWhileTheScriptSpins(t *testing.T) {
	t.Parallel()
	h := spinOutlivingTheTest(t)
	h.handshake(func(p message) { p["heartbeatIntervalMs"] = 50 })
	h.load(valuePlugin(map[string]string{"spin": `ctx.log("spinning"); for (;;) {}`}))
	spin := h.search("spin")
	h.hostRequest("host/log")
	// 事件循环正被死循环占着:状态不对的请求、不认识的方法、在途 id 重复、畸形的行,读线程自己就答了。
	wantFailure(t, h.failure(h.request("initialize", initializeParams())), codeInvalidState, "state", "loaded")
	wantFailure(t, h.failure(h.request("no/such", nil)), codeMethodNotFound, "", "")
	h.send(message{"jsonrpc": "2.0", "id": spin, "method": "lyrics/search", "params": message{}})
	wantFailure(t, h.failure(spin), codeInvalidRequest, "reason", "duplicateId")
	if !h.scriptRunning() {
		t.Fatal("the script stopped before the reader answered")
	}
	// 心跳照发,报的是正在跑的那一段已经用掉的时间。
	var beat message
	for beat == nil {
		line, ok := h.nextLine()
		if !ok {
			t.Fatal("output closed")
		}
		if strings.Contains(string(line), `"$/heartbeat"`) {
			beat = message{}
			if !strings.Contains(string(line), fmt.Sprintf(`"id":"c%d"`, spin)) || strings.Contains(string(line), `"jsTimeMs":0}`) {
				t.Fatalf("heartbeat: %s", line)
			}
		}
	}
	// 取消也是读线程收的:脚本还在转,过了宽限期被打断。
	h.notify("$/cancelRequest", message{"id": spin})
	wantFailure(t, h.failure(spin), codeCancelled, "", "")
}

func TestHeartbeatStopsWhenNoCallIsInFlight(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.handshake(func(p message) { p["heartbeatIntervalMs"] = 1 })
	if got := h.server.engineLimits().heartbeat; got != 50*time.Millisecond {
		t.Fatalf("a 1 ms heartbeat interval became %v, want the 50 ms floor", got)
	}
	h.load(valuePlugin(map[string]string{"x": `return (await ctx.fetch("https://lyrics.example/x")).status;`}))
	id := h.search("x")
	fetch := h.hostRequest("host/fetch")
	// 间隔给的是 1 毫秒,实际不低于 50 毫秒:在途期间至少来一次,带堆大小和这次调用的 id。
	var beat message
	for beat == nil {
		line, _ := h.nextLine()
		if strings.Contains(string(line), `"$/heartbeat"`) {
			beat = message{}
			if !strings.Contains(string(line), `"heapBytes":`) || !strings.Contains(string(line), fmt.Sprintf(`"calls":[{"id":"c%d","jsTimeMs":`, id)) {
				t.Fatalf("heartbeat: %s", line)
			}
		}
	}
	h.reply(fetch, textResponse(200, ""))
	wantValue(t, h.value(id), any(200.0))
	// 调用结束之后不再发:定时器再到点一次(这里直接调它),线上没有新的一行,也不再续下一次。
	h.server.heartbeat()
	h.server.mu.Lock()
	rearmed := h.server.heartbeatTimer != nil
	h.server.mu.Unlock()
	if rearmed {
		t.Fatal("the heartbeat timer is still armed with no call in flight")
	}
	line, _ := h.nextLineAfterSync()
	if strings.Contains(line, "heartbeat") {
		t.Fatalf("heartbeat with no call in flight: %s", line)
	}
}

func TestInFlightLimitsAreEnforcedOnBothSides(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, func(o *serverOptions) { o.config = parseHostConfig(`{"maxInFlightCalls": 2}`) })
	h.handshake(func(p message) { p["limits"].(message)["maxInFlightHostRequests"] = 2 })
	h.load(valuePlugin(map[string]string{
		"hang": `await ctx.fetch("https://lyrics.example/hang"); return 1;`,
		"three": `const results = await Promise.allSettled([ctx.fetch("https://lyrics.example/1"), ctx.fetch("https://lyrics.example/2")]);
			return results.map((r) => r.status === "fulfilled" ? r.value.status : r.reason.limit);`,
	}))
	first := h.search("hang")
	held := h.hostRequest("host/fetch")
	second := h.search("three")
	// 引擎只许 2 个 host/* 请求同时在途:已经有一个了,这次调用的第二个请求不上线,当场按 inFlightHostRequests 失败。
	only := h.hostRequest("host/fetch")
	wantFailure(t, h.failure(h.search("hang")), codeResourceExhausted, "limit", "inFlightCalls")
	h.reply(only, textResponse(200, ""))
	wantValue(t, h.value(second), any([]any{200.0, "inFlightHostRequests"}))
	h.reply(held, textResponse(200, ""))
	wantValue(t, h.value(first), any(1.0))
}

func TestOversizedResultsAndRequestsNeverGoOnTheWire(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.handshake(func(p message) {
		p["limits"].(message)["maxResultBytes"] = 2000
		p["limits"].(message)["maxLineBytes"] = 65536
	})
	h.load(valuePlugin(map[string]string{
		"big-result": `return "x".repeat(2000);`,
		"fits":       `return "x".repeat(1900);`,
		"big-request": `try { await ctx.fetch("https://lyrics.example/x", { method: "POST", body: "x".repeat(70000) }); return "sent"; }
			catch (e) { return [e.code, e.limit]; }`,
	}))
	wantFailure(t, h.failure(h.search("big-result")), codeResourceExhausted, "limit", "resultBytes")
	h.result(h.search("fits"))
	wantValue(t, h.value(h.search("big-request")), any([]any{-32802.0, "lineBytes"}))
}

func TestResponseThatDoesNotFitTheEngineLineLimitBecomesLineBytes(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.handshake(func(p message) { p["limits"].(message)["maxLineBytes"] = 65536 })
	h.load(valuePlugin(map[string]string{"x": `return "x".repeat(70000);`}))
	wantFailure(t, h.failure(h.search("x")), codeResourceExhausted, "limit", "lineBytes")
}
