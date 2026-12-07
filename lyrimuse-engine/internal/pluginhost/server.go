package pluginhost

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"runtime/metrics"
	"sync"
	"sync/atomic"
	"time"
	"unicode/utf8"
)

type hostState int

const (
	stateUninitialized hostState = iota
	stateReady
	stateLoaded
	stateShuttingDown
)

func (s hostState) String() string {
	return [...]string{"uninitialized", "ready", "loaded", "shuttingDown"}[s]
}

type callKind int

const (
	kindLoad callKind = iota
	kindSearch
	kindGetLyrics
)

// call 是引擎发来、要等脚本跑完才能应答的一个请求:plugin/load,或者一次 lyrics/search、lyrics/getLyrics。
type call struct {
	id   rpcID
	kind callKind

	// lyrics/* 的 call.id、本地的截止时刻、原样的参数;plugin/load 的脚本全文。
	callID   string
	deadline time.Time
	query    json.RawMessage
	item     json.RawMessage
	source   string

	// 这次调用累计用掉的脚本执行时间(纳秒)。
	jsUsed atomic.Int64

	// 以下由 server.mu 保护。done:已经应答;dead:它名下的脚本不许再跑(被打断的、作废了 runtime 的)。
	// cancelCode 非零:已被取消(codeCancelled)或过了截止(codeDeadlineExceeded),脚本怎么结束都按它应答。
	done         bool
	dead         bool
	cancelCode   int
	stopDeadline func() bool
	stopGrace    func() bool

	// 以下只在事件循环里读写。returned:脚本的函数已经结束(经 native.finish 交回过)。
	handle   int
	started  bool
	returned bool
	logs     int
	timers   int
}

// engineSide 是握手时引擎报过来、plugin-host 要守的东西。
type engineSide struct {
	version                 string
	maxLineBytes            int
	maxResultBytes          int
	maxInFlightHostRequests int
	heartbeat               time.Duration
	hostMethods             map[string]bool
}

// hostConfig 是握手时 plugin-host 自己声明的上限。
type hostConfig struct {
	MaxLineBytes     int `json:"maxLineBytes"`
	MaxInFlightCalls int `json:"maxInFlightCalls"`
}

// parseHostConfig 读一致性用例经环境变量给的非默认上限(协议文档第 18.2 节)。只认这两个键,
// 而且只能往小里调:行长不低于协议许声明的最小值,在途调用数至少 1。
func parseHostConfig(raw string) hostConfig {
	cfg := hostConfig{MaxLineBytes: defaultMaxLineBytes, MaxInFlightCalls: defaultMaxInFlightCalls}
	var given struct {
		MaxLineBytes     *float64 `json:"maxLineBytes"`
		MaxInFlightCalls *float64 `json:"maxInFlightCalls"`
	}
	if raw == "" || json.Unmarshal([]byte(raw), &given) != nil {
		return cfg
	}
	if v := given.MaxLineBytes; v != nil && *v >= minMaxLineBytes && *v < defaultMaxLineBytes {
		cfg.MaxLineBytes = int(*v)
	}
	if v := given.MaxInFlightCalls; v != nil && *v >= 1 && *v < defaultMaxInFlightCalls {
		cfg.MaxInFlightCalls = int(*v)
	}
	return cfg
}

type serverOptions struct {
	in      io.Reader
	out     io.Writer
	stderr  io.Writer
	limits  limits
	config  hostConfig
	sandbox string
	version string
	// exit 结束进程。产品里是 os.Exit:读线程发现引擎断开、看门狗发现内存越线时直接调它,不经事件循环。
	exit func(code int)
	// clock 是脚本定时器用的时钟,零值用真时钟。测试替换它来决定到点时刻和投递次序。
	clock timerClock
	// afterCall 起调用的截止、取消宽限两个定时器,语义同 timerClock.afterFunc,零值用 time.AfterFunc。
	// 测试替换它来决定什么时候到截止、什么时候宽限到点。
	afterCall func(d time.Duration, f func()) (stop func() bool)
}

// timerClock:now 给脚本定时器算到点时刻;afterFunc 在 d 之后调 f,返回的函数取消它(语义同 time.Timer.Stop)。
// f 只往事件循环投任务,在哪个 goroutine 里调都行。
type timerClock struct {
	now       func() time.Time
	afterFunc func(d time.Duration, f func()) (stop func() bool)
}

func realTimerClock() timerClock {
	return timerClock{
		now:       time.Now,
		afterFunc: func(d time.Duration, f func()) func() bool { return time.AfterFunc(d, f).Stop },
	}
}

// server 是协议的服务端。三个长驻的 goroutine:读线程(分帧、报文形状、状态机,都在它里面同步做完)、
// 写线程(outbox)、事件循环(独占 goja runtime)。读线程不等事件循环,也不等写。
type server struct {
	lim     limits
	cfg     hostConfig
	sandbox string
	version string
	in      io.Reader
	out     *outbox
	diagOut *outbox
	exitFn  func(code int)
	clock   timerClock

	afterCall func(d time.Duration, f func()) (stop func() bool)

	loop *eventLoop
	js   *jsHost

	exitOnce sync.Once
	quit     chan struct{}
	exitCode atomic.Int32

	// memExceeded:堆看门狗发现过了软上限,事件循环还没处理完。
	memExceeded atomic.Bool
	busyWake    chan struct{}

	mu               sync.Mutex
	state            hostState
	engine           engineSide
	inflight         map[string]*call
	active           map[*call]struct{}
	calls            int
	hasGetLyrics     bool
	shutdownID       *rpcID
	shutdownAnswered bool
	heartbeatTimer   *time.Timer
}

func newServer(o serverOptions) *server {
	s := &server{
		lim: o.limits, cfg: o.config, sandbox: o.sandbox, version: o.version,
		in: o.in, out: newOutbox(o.out), diagOut: newOutbox(o.stderr), exitFn: o.exit, clock: o.clock,
		loop: newEventLoop(), quit: make(chan struct{}), busyWake: make(chan struct{}, 1),
		inflight: map[string]*call{}, active: map[*call]struct{}{},
	}
	if s.clock.now == nil || s.clock.afterFunc == nil {
		s.clock = realTimerClock()
	}
	s.afterCall = o.afterCall
	if s.afterCall == nil {
		s.afterCall = realTimerClock().afterFunc
	}
	s.js = newJSHost(s)
	s.loop.afterJob = s.js.checkMemory
	return s
}

// serve 跑到进程该退出为止,返回退出码。产品里 exitFn 是 os.Exit,走不到返回。
func (s *server) serve() int {
	go s.readLoop()
	go s.watchHeap()
	s.loop.run(s.quit)
	return int(s.exitCode.Load())
}

func (s *server) exitNow(code int) {
	s.exitOnce.Do(func() {
		s.out.flush(100 * time.Millisecond)
		s.diagOut.flush(50 * time.Millisecond)
		s.exitCode.Store(int32(code))
		s.exitFn(code)
		close(s.quit)
	})
}

func (s *server) diag(format string, args ...any) {
	s.diagOut.send([]byte(hostName + ": " + fmt.Sprintf(format, args...)))
}

func (s *server) sendError(id json.RawMessage, code int, message string, data map[string]any) {
	s.out.send(errorLine(id, rpcError{Code: code, Message: message, Data: data}))
}

func invalidRequest(reason string) map[string]any { return map[string]any{"reason": reason} }

// ---- 读线程 ----

func (s *server) lineLimit() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.state == stateUninitialized {
		return preHandshakeMaxLineBytes
	}
	return s.cfg.MaxLineBytes
}

func (s *server) readLoop() {
	lr := newLineReader(s.in)
	for {
		line, tooLong, err := lr.next(s.lineLimit())
		if err != nil {
			// 引擎那头断了。在读线程里直接退:事件循环可能正卡在一次打不断的原生调用里,投给它永远轮不到。
			s.exitNow(s.disconnectExitCode())
			return
		}
		if tooLong {
			s.sendError(nullID, codeInvalidRequest, "line too long", invalidRequest("lineTooLong"))
			continue
		}
		if s.handleLine(line) {
			return
		}
	}
}

func (s *server) disconnectExitCode() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.shutdownAnswered {
		return exitAfterShutdown
	}
	return exitWithoutShutdown
}

// handleLine 处理一行;返回 true 表示进程该退出了(收到 exit)。
func (s *server) handleLine(line []byte) (exiting bool) {
	if !utf8.Valid(line) {
		s.sendError(nullID, codeParseError, "the line is not valid UTF-8", nil)
		return false
	}
	if isBlank(line) {
		return false
	}
	if !json.Valid(line) {
		s.sendError(nullID, codeParseError, "the line is not valid JSON", nil)
		return false
	}
	switch bytes.TrimLeft(line, " \t\r\n")[0] {
	case '{':
	case '[':
		s.sendError(nullID, codeInvalidRequest, "batches are not supported", invalidRequest("batchUnsupported"))
		return false
	default:
		s.sendError(nullID, codeInvalidRequest, "a message must be an object", invalidRequest("notAnObject"))
		return false
	}
	var msg map[string]json.RawMessage
	if err := json.Unmarshal(line, &msg); err != nil {
		s.sendError(nullID, codeParseError, "the line is not valid JSON", nil)
		return false
	}
	methodRaw, hasMethod := msg["method"]
	if !hasMethod {
		_, hasResult := msg["result"]
		_, hasError := msg["error"]
		if !hasResult && !hasError {
			s.sendError(nullID, codeInvalidRequest, "neither a request nor a response", invalidRequest("notAMessage"))
			return false
		}
		s.handleResponse(msg, hasResult, hasError)
		return false
	}
	var method string
	if json.Unmarshal(methodRaw, &method) != nil {
		s.sendError(nullID, codeInvalidRequest, "method must be a string", invalidRequest("badMethod"))
		return false
	}
	idRaw, hasID := msg["id"]
	var id rpcID
	if hasID {
		var ok bool
		if id, ok = parseID(idRaw); !ok {
			s.sendError(nullID, codeInvalidRequest, "id must be an integer or a string", invalidRequest("badId"))
			return false
		}
	}
	var version string
	if json.Unmarshal(msg["jsonrpc"], &version) != nil || version != "2.0" {
		replyTo := nullID
		if hasID {
			replyTo = id.raw
		}
		s.sendError(replyTo, codeInvalidRequest, "jsonrpc must be \"2.0\"", invalidRequest("badVersion"))
		return false
	}
	params, hasParams := msg["params"]
	paramsOK := !hasParams || isJSONObject(params)
	if !hasID {
		if !paramsOK {
			return false
		}
		return s.handleNotification(method, params)
	}
	s.handleRequest(id, method, params, paramsOK)
	return false
}

func (s *server) handleNotification(method string, params json.RawMessage) (exiting bool) {
	if method == "exit" {
		s.exitNow(s.disconnectExitCode())
		return true
	}
	if method != "$/cancelRequest" {
		return false
	}
	var p struct {
		ID json.RawMessage `json:"id"`
	}
	if json.Unmarshal(params, &p) != nil {
		return false
	}
	id, ok := parseID(p.ID)
	if !ok {
		return false
	}
	s.mu.Lock()
	c := s.inflight[id.key]
	uninitialized := s.state == stateUninitialized
	s.mu.Unlock()
	if c != nil && !uninitialized {
		s.cancel(c, codeCancelled)
	}
	return false
}

func (s *server) handleRequest(id rpcID, method string, params json.RawMessage, paramsOK bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	_, isCall := s.inflight[id.key]
	if isCall || (s.shutdownID != nil && s.shutdownID.key == id.key) {
		s.sendError(id.raw, codeInvalidRequest, "this id is already in flight", invalidRequest("duplicateId"))
		return
	}
	if !paramsOK {
		s.sendError(id.raw, codeInvalidParams, "params must be an object", map[string]any{"reason": "paramsNotObject"})
		return
	}
	var allowed bool
	switch method {
	case "initialize":
		allowed = s.state == stateUninitialized
	case "plugin/load":
		allowed = s.state == stateReady
	case "lyrics/search", "lyrics/getLyrics":
		allowed = s.state == stateLoaded
	case "shutdown":
		allowed = s.state == stateReady || s.state == stateLoaded
	default:
		s.sendError(id.raw, codeMethodNotFound, "method not found: "+truncateUTF8(method, 100), nil)
		return
	}
	if !allowed {
		s.sendError(id.raw, codeInvalidState, method+" is not allowed in state "+s.state.String(), map[string]any{"state": s.state.String()})
		return
	}
	switch method {
	case "initialize":
		s.initializeLocked(id, params)
	case "plugin/load":
		s.loadLocked(id, params)
	case "lyrics/search":
		s.callLocked(id, kindSearch, params)
	case "lyrics/getLyrics":
		s.callLocked(id, kindGetLyrics, params)
	case "shutdown":
		s.shutdownLocked(id)
	}
}

// wholeNumber 把线上的数字读成整数;不是整数、不在 [min, max] 里返回 false。
func wholeNumber(raw json.RawMessage, min, max float64) (int, bool) {
	var f float64
	if len(raw) == 0 || json.Unmarshal(raw, &f) != nil || f != math.Trunc(f) || f < min || f > max {
		return 0, false
	}
	return int(f), true
}

func (s *server) initializeLocked(id rpcID, params json.RawMessage) {
	var p struct {
		ProtocolVersion *string `json:"protocolVersion"`
		EngineInfo      *struct {
			Name    string `json:"name"`
			Version string `json:"version"`
		} `json:"engineInfo"`
		Capabilities *struct {
			Host map[string]json.RawMessage `json:"host"`
		} `json:"capabilities"`
		Limits *struct {
			MaxLineBytes            json.RawMessage `json:"maxLineBytes"`
			MaxResultBytes          json.RawMessage `json:"maxResultBytes"`
			MaxInFlightHostRequests json.RawMessage `json:"maxInFlightHostRequests"`
		} `json:"limits"`
		HeartbeatIntervalMs json.RawMessage `json:"heartbeatIntervalMs"`
	}
	invalid := func(what string) {
		s.sendError(id.raw, codeInvalidParams, "initialize: "+what, nil)
	}
	if json.Unmarshal(params, &p) != nil || p.ProtocolVersion == nil {
		invalid("protocolVersion must be a string")
		return
	}
	if *p.ProtocolVersion != protocolVersion {
		s.sendError(id.raw, codeInvalidParams, "unsupported protocol version", map[string]any{
			"reason": "unsupportedProtocolVersion", "requested": *p.ProtocolVersion, "supported": []string{protocolVersion},
		})
		return
	}
	if p.EngineInfo == nil || p.Capabilities == nil || p.Limits == nil {
		invalid("engineInfo, capabilities and limits are required")
		return
	}
	engine := engineSide{version: p.EngineInfo.Version, hostMethods: map[string]bool{}}
	var ok bool
	if engine.maxLineBytes, ok = wholeNumber(p.Limits.MaxLineBytes, minMaxLineBytes, maxMaxLineBytes); !ok {
		invalid(fmt.Sprintf("limits.maxLineBytes must be an integer between %d and %d", minMaxLineBytes, maxMaxLineBytes))
		return
	}
	if engine.maxResultBytes, ok = wholeNumber(p.Limits.MaxResultBytes, 1, math.MaxInt32); !ok {
		invalid("limits.maxResultBytes must be a positive integer")
		return
	}
	if engine.maxInFlightHostRequests, ok = wholeNumber(p.Limits.MaxInFlightHostRequests, 1, math.MaxInt32); !ok {
		invalid("limits.maxInFlightHostRequests must be a positive integer")
		return
	}
	if len(p.HeartbeatIntervalMs) > 0 {
		ms, ok := wholeNumber(p.HeartbeatIntervalMs, 0, math.MaxInt32)
		if !ok {
			invalid("heartbeatIntervalMs must be a non-negative integer")
			return
		}
		if ms > 0 {
			engine.heartbeat = max(time.Duration(ms)*time.Millisecond, 50*time.Millisecond)
		}
	}
	for name, capability := range p.Capabilities.Host {
		if isJSONObject(capability) {
			engine.hostMethods[name] = true
		}
	}
	s.engine = engine
	s.state = stateReady
	result, _ := json.Marshal(map[string]any{
		"protocolVersion": protocolVersion,
		"hostInfo":        map[string]any{"name": hostName, "version": s.version, "runtime": "goja", "sandbox": s.sandbox},
		"apiVersions":     []string{pluginAPI},
		"capabilities":    map[string]any{"lyrics": map[string]any{"search": struct{}{}, "getLyrics": struct{}{}}, "heartbeat": struct{}{}},
		"limits":          s.cfg,
	})
	s.out.send(resultLine(id.raw, result))
}

func pluginErrorData(code string) map[string]any { return map[string]any{"code": code} }

func (s *server) loadLocked(id rpcID, params json.RawMessage) {
	var p struct {
		Manifest json.RawMessage `json:"manifest"`
		Source   *struct {
			MediaType *string `json:"mediaType"`
			Text      *string `json:"text"`
		} `json:"source"`
	}
	if json.Unmarshal(params, &p) != nil || !isJSONObject(p.Manifest) || p.Source == nil || p.Source.MediaType == nil {
		s.sendError(id.raw, codeInvalidParams, "plugin/load: manifest and source are required", nil)
		return
	}
	if *p.Source.MediaType != scriptMediaType {
		s.sendError(id.raw, codeInvalidParams, "plugin/load: unsupported source.mediaType", nil)
		return
	}
	if p.Source.Text == nil {
		s.sendError(id.raw, codeInvalidParams, "plugin/load: source.text must be a string", nil)
		return
	}
	var manifest struct {
		APIVersion json.RawMessage `json:"apiVersion"`
	}
	var declared string
	if json.Unmarshal(p.Manifest, &manifest) != nil || json.Unmarshal(manifest.APIVersion, &declared) != nil || declared != pluginAPI {
		s.sendError(id.raw, codePluginError, "the manifest's apiVersion is not supported", pluginErrorData("UNSUPPORTED_API_VERSION"))
		return
	}
	c := &call{id: id, kind: kindLoad, source: *p.Source.Text}
	s.registerLocked(c)
	s.loop.post(func() { s.js.load(c) })
}

func (s *server) callLocked(id rpcID, kind callKind, params json.RawMessage) {
	if kind == kindGetLyrics && !s.hasGetLyrics {
		s.sendError(id.raw, codeMethodNotFound, "the plugin does not export lyrics.getLyrics", map[string]any{"reason": "notExported"})
		return
	}
	var p struct {
		Call *struct {
			ID        *string         `json:"id"`
			Task      *string         `json:"task"`
			TimeoutMs json.RawMessage `json:"timeoutMs"`
		} `json:"call"`
		Query json.RawMessage `json:"query"`
		Item  json.RawMessage `json:"item"`
	}
	invalid := func(what string) {
		s.sendError(id.raw, codeInvalidParams, "invalid params: "+what, nil)
	}
	if json.Unmarshal(params, &p) != nil || p.Call == nil || p.Call.ID == nil || p.Call.Task == nil {
		invalid("call.id and call.task must be strings")
		return
	}
	timeoutMs, ok := wholeNumber(p.Call.TimeoutMs, 1, math.MaxInt32)
	if !ok {
		invalid("call.timeoutMs must be a positive integer")
		return
	}
	if !isJSONObject(p.Query) {
		invalid("query must be an object")
		return
	}
	if kind == kindGetLyrics && !isJSONObject(p.Item) {
		invalid("item must be an object")
		return
	}
	if s.calls >= s.cfg.MaxInFlightCalls {
		s.sendError(id.raw, codeResourceExhausted, "too many calls in flight", map[string]any{"limit": "inFlightCalls"})
		return
	}
	c := &call{id: id, kind: kind, callID: *p.Call.ID, query: p.Query, item: p.Item}
	c.deadline = time.Now().Add(time.Duration(timeoutMs) * time.Millisecond)
	c.stopDeadline = s.afterCall(time.Duration(timeoutMs)*time.Millisecond, func() { s.cancel(c, codeDeadlineExceeded) })
	s.calls++
	s.registerLocked(c)
	s.armHeartbeatLocked()
	s.loop.post(func() { s.js.start(c) })
}

func (s *server) registerLocked(c *call) {
	s.inflight[c.id.key] = c
	s.active[c] = struct{}{}
	select {
	case s.busyWake <- struct{}{}:
	default:
	}
}

func (s *server) shutdownLocked(id rpcID) {
	s.state = stateShuttingDown
	s.shutdownID = &id
	for c := range s.active {
		s.cancelLocked(c, codeCancelled)
	}
	s.answerShutdownLocked()
}

// answerShutdownLocked:在途的调用都应答完了才应答 shutdown。
func (s *server) answerShutdownLocked() {
	if s.shutdownID == nil || len(s.active) > 0 {
		return
	}
	s.out.send(resultLine(s.shutdownID.raw, []byte("null")))
	s.shutdownID = nil
	s.shutdownAnswered = true
}

func (s *server) handleResponse(msg map[string]json.RawMessage, hasResult, hasError bool) {
	id, ok := parseID(msg["id"])
	if !ok {
		return
	}
	result, errObj := msg["result"], msg["error"]
	malformed := hasResult == hasError || (hasError && !isJSONObject(errObj))
	s.loop.post(func() { s.js.deliver(id.key, result, errObj, hasError, malformed) })
}

// ---- 取消、截止、应答 ----

func cancelLine(c *call, code int) []byte {
	message := "cancelled"
	if code == codeDeadlineExceeded {
		message = "the task deadline has passed"
	}
	return errorLine(c.id.raw, rpcError{Code: code, Message: message})
}

// cancel 把一次调用标成已取消(code 是 codeCancelled 或 codeDeadlineExceeded),让脚本知道,
// 并在 cancelGrace 之后替它应答。任何 goroutine 都能调。
func (s *server) cancel(c *call, code int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.cancelLocked(c, code)
}

func (s *server) cancelLocked(c *call, code int) {
	if c.done || c.cancelCode != 0 {
		return
	}
	c.cancelCode = code
	c.stopGrace = s.afterCall(s.lim.cancelGrace, func() { s.cancelGraceExpired(c) })
	s.loop.post(func() { s.js.cancelInScript(c) })
}

func (s *server) cancelGraceExpired(c *call) {
	if s.js.interruptIfRunning(c, tokenCancel) {
		// 这一段脚本恰好在打断发出时跑完,runJS 收尾的 ClearInterrupt 会把它清掉、没人应答:排在这一段之后补一次。
		// 打断落了地时那边已经应答,这里什么都不做。见 15 章决策 160。
		s.loop.post(func() { s.finish(c, cancelLine(c, s.cancelCodeOf(c)), true) })
		return
	}
	s.finish(c, cancelLine(c, s.cancelCodeOf(c)), false)
}

func (s *server) cancelCodeOf(c *call) int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return c.cancelCode
}

func (s *server) isDone(c *call) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return c.done
}

func (s *server) isDead(c *call) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return c.dead
}

// finish 应答一次调用,只有第一次生效。dead 为真时它名下的脚本从此不许再跑。任何 goroutine 都能调。
func (s *server) finish(c *call, line []byte, dead bool) bool {
	s.mu.Lock()
	if c.done {
		c.dead = c.dead || dead
		s.mu.Unlock()
		return false
	}
	c.done, c.dead = true, dead
	delete(s.inflight, c.id.key)
	delete(s.active, c)
	if c.kind != kindLoad {
		s.calls--
	}
	for _, stop := range []func() bool{c.stopDeadline, c.stopGrace} {
		if stop != nil {
			stop()
		}
	}
	if len(line) > s.engine.maxLineBytes {
		line = errorLine(c.id.raw, rpcError{Code: codeResourceExhausted, Message: "the response does not fit in the engine's maxLineBytes", Data: map[string]any{"limit": "lineBytes"}})
	}
	s.out.send(line)
	s.answerShutdownLocked()
	s.mu.Unlock()
	s.loop.post(func() { s.js.reap(c) })
	return true
}

func resourceLine(c *call, limit, message string) []byte {
	return errorLine(c.id.raw, rpcError{Code: codeResourceExhausted, Message: message, Data: map[string]any{"limit": limit}})
}

func scriptErrorLine(c *call, code, message string) []byte {
	return errorLine(c.id.raw, rpcError{Code: codePluginError, Message: truncateUTF8(message, maxErrorMessage), Data: pluginErrorData(code)})
}

// completeCall 把脚本交回来的结果变成应答。outcome 是 prelude.js 里 native.finish 的第二个参数。
func (s *server) completeCall(c *call, outcome, text string, retryAfter *float64) {
	s.mu.Lock()
	cancelCode, maxResult := c.cancelCode, s.engine.maxResultBytes
	s.mu.Unlock()
	if cancelCode != 0 {
		s.finish(c, cancelLine(c, cancelCode), false)
		return
	}
	if outcome == "ok" {
		field := `{"items":`
		if c.kind == kindGetLyrics {
			field = `{"lyrics":`
		}
		result := append(append([]byte(field), text...), '}')
		switch {
		case !json.Valid(result) || bytes.IndexByte(result, '\n') >= 0:
			s.finish(c, scriptErrorLine(c, "BAD_RESULT", "the result is not valid JSON"), false)
		case len(result) > maxResult:
			s.finish(c, resourceLine(c, "resultBytes", "the result exceeds the engine's maxResultBytes"), false)
		default:
			s.finish(c, resultLine(c.id.raw, result), false)
		}
		return
	}
	switch outcome {
	case "plugin":
		data := pluginErrorData(text)
		if retryAfter != nil {
			data["retryAfter"] = *retryAfter
		}
		s.finish(c, errorLine(c.id.raw, rpcError{Code: codePluginError, Message: text, Data: data}), false)
	case "bad":
		s.finish(c, scriptErrorLine(c, "BAD_RESULT", text), false)
	default:
		s.finish(c, scriptErrorLine(c, "SCRIPT_ERROR", text), false)
	}
}

// ---- 心跳与堆看门狗 ----

func (s *server) armHeartbeatLocked() {
	if s.engine.heartbeat > 0 && s.heartbeatTimer == nil && s.calls > 0 {
		s.heartbeatTimer = time.AfterFunc(s.engine.heartbeat, s.heartbeat)
	}
}

func heapObjectsBytes() uint64 {
	sample := []metrics.Sample{{Name: "/memory/classes/heap/objects:bytes"}}
	metrics.Read(sample)
	return sample[0].Value.Uint64()
}

func (s *server) heartbeat() {
	type entry struct {
		ID       string `json:"id"`
		JSTimeMs int64  `json:"jsTimeMs"`
	}
	s.mu.Lock()
	s.heartbeatTimer = nil
	entries := []entry{}
	for c := range s.active {
		if c.kind != kindLoad {
			used := time.Duration(c.jsUsed.Load()) + s.js.run.elapsedFor(c)
			entries = append(entries, entry{ID: c.callID, JSTimeMs: used.Milliseconds()})
		}
	}
	s.armHeartbeatLocked()
	// 在锁里发:跟 finish 的应答同一把锁排先后,心跳不会列出一个应答已经发出去的调用。
	if len(entries) > 0 {
		s.out.send(notificationLine("$/heartbeat", map[string]any{"heapBytes": heapObjectsBytes(), "calls": entries}))
	}
	s.mu.Unlock()
}

func (s *server) busy() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.active) > 0
}

// watchHeap 只在有调用在途时轮询:没有脚本在跑的进程不为它醒来。
func (s *server) watchHeap() {
	for {
		select {
		case <-s.busyWake:
		case <-s.quit:
			return
		}
		ticker := time.NewTicker(s.lim.heapPollInterval)
		for s.busy() {
			select {
			case <-ticker.C:
			case <-s.quit:
				ticker.Stop()
				return
			}
			heap := heapObjectsBytes()
			if heap >= s.lim.heapHardBytes {
				s.diag("heap is %d MB, over the hard limit; exiting", heap>>20)
				s.exitNow(exitMemory)
				ticker.Stop()
				return
			}
			if heap >= s.lim.heapSoftBytes && s.memExceeded.CompareAndSwap(false, true) {
				s.js.interruptRunning(tokenMemory)
				s.loop.post(func() {})
			}
		}
		ticker.Stop()
	}
}

func (s *server) activeCalls() []*call {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]*call, 0, len(s.active))
	for c := range s.active {
		out = append(out, c)
	}
	return out
}

func (s *server) engineLimits() engineSide {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.engine
}

func (s *server) markLoaded(hasGetLyrics bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.state == stateReady {
		s.state = stateLoaded
	}
	s.hasGetLyrics = hasGetLyrics
}
