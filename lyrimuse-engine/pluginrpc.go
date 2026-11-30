package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode/utf8"
)

// pluginRPCClient 是引擎跟一个 plugin-host 说插件协议的那一头:一条连接服务一个插件。握手、加载、调 lyrics/*、取消、
// 收尾由引擎发起;对面发来的 host/* 请求(网络、闸、存储)在这里应答,日志和心跳通知在这里收。对面是一个独立的可执行
// 文件,它发来的每个字节都不可信:行长、在途请求数、参数形状逐项核对,任何输入都不让引擎卡住或无限占内存。
//
// 并发:一个连接一个读循环(readLoop),只读、分发,不在里面等任何东西;写一行持写锁一次写完;每个发出去的请求有自己的
// 等待槽(pluginPending),对面的每个 host/* 请求各用一个 goroutine 处理。连接断开、对面违规被杀时,所有在途请求立刻以
// 「连接没了」结束。协议的成文规格在 docs/plugins/protocol.md,一致性用例在 testdata/pluginprotocol/。
// 见 09 章决策 402。

const (
	pluginProtocolVersion = "0.1"
	// pluginPreHandshakeMaxLineBytes:握手完成之前两个方向的行长上限。
	pluginPreHandshakeMaxLineBytes = 65536
	// pluginMinMaxLineBytes / pluginMaxMaxLineBytes:握手里 limits.maxLineBytes 许声明的范围。
	pluginMinMaxLineBytes = 65536
	pluginMaxMaxLineBytes = 67108864
	// pluginDefaultMaxLineBytes:引擎声明自己能收的最长一行。
	pluginDefaultMaxLineBytes = 33554432
	// pluginMaxResultBytes:引擎声明的 lyrics/* 结果上限。
	pluginMaxResultBytes = 8388608
	// pluginMaxInFlightHostRequests:一个 plugin-host 同时在途的 host/* 请求上限。
	pluginMaxInFlightHostRequests = 64
	// pluginHeartbeatInterval:要 plugin-host 在有调用在途期间多久报一次心跳。
	pluginHeartbeatInterval = 1000 * time.Millisecond
	// pluginCancelKillWait:发出取消之后等这么久还没等到那次调用的应答,就认定对面卡死、杀掉。要明显大于对面
	// 自己的两段时限之和(取消宽限 200 毫秒 + 打断之后 800 毫秒不停就以退出码 87 退出):对面先退,引擎才读得到
	// 这个死因。见 09 章决策 408。
	pluginCancelKillWait = 1500 * time.Millisecond
	// pluginShutdownWait / pluginExitWait:等 shutdown 应答、等对面在 exit 之后退出各多久。
	pluginShutdownWait = 1000 * time.Millisecond
	pluginExitWait     = 1000 * time.Millisecond
	// pluginStartWait:握手、加载各最多等多久。新签的二进制头一次启动要一秒左右。
	pluginStartWait = 10 * time.Second
	// pluginWriteStallWait:一行写了这么久对面还没读走,就认定对面卡死、杀掉。
	pluginWriteStallWait = 3 * time.Second
	// pluginMaxMatchItems:一次 host/match 最多判几条。
	pluginMaxMatchItems = 50
	// pluginMaxLogMessageBytes:host/log 的 message 留多长;pluginMaxLogsPerSecond:每秒最多记几条。
	pluginMaxLogMessageBytes = 4096
	pluginMaxLogsPerSecond   = 20
)

// 协议错误码。
const (
	rpcParseError        = -32700
	rpcInvalidRequest    = -32600
	rpcMethodNotFound    = -32601
	rpcInvalidParams     = -32602
	rpcInternalError     = -32603
	rpcPluginError       = -32000
	rpcCancelled         = -32800
	rpcDeadlineExceeded  = -32801
	rpcResourceExhausted = -32802
	rpcDenied            = -32803
	rpcTransportFailed   = -32804
	rpcThrottled         = -32805
)

// 一个 host/* 请求、一次调用的 ctx 被取消的原因。
var (
	// errPluginCallCancelled:所属的调用被引擎取消了(任务被取消、连接在收尾)。
	errPluginCallCancelled = errors.New("plugin call cancelled")
	// errPluginCallDeadline:所属任务的截止到了。
	errPluginCallDeadline = errors.New("plugin task deadline exceeded")
	// errPluginPeerCancelled:plugin-host 自己取消了这个请求。
	errPluginPeerCancelled = errors.New("plugin host cancelled its request")
	// errPluginConnectionLost:连接没了。
	errPluginConnectionLost = errors.New("plugin host connection lost")
)

// pluginTransport 是跟一个 plugin-host 进程的连接。进程怎么拉起、沙箱怎么套、怎么复核都在实现里。
type pluginTransport interface {
	// Read 读对面的标准输出;对面退出或被杀之后返回 io.EOF 或别的错误。
	io.Reader
	// Write 写对面的标准输入。调用方保证一次只有一个 Write 在进行,一次调用是完整的一行。
	io.Writer
	// Close:连接正常结束(对面已经退出,或者引擎这头读到头了):关掉写端、回收进程。可以重复调。
	Close() error
	// Kill:立刻结束对面的进程,两个方向都断开;在等 Read 的一方随即返回。可以重复调。
	Kill() error
}

// pluginHostInfo 是握手时对面自报的身份。
type pluginHostInfo struct {
	Name    string `json:"name"`
	Version string `json:"version"`
	Runtime string `json:"runtime"`
	// Sandbox:进程沙箱,没套是 "none"。
	Sandbox string `json:"sandbox"`
}

// pluginHeartbeat 是一次 $/heartbeat 的内容。
type pluginHeartbeat struct {
	HeapBytes int64
	// CallJSTimeMs:在途调用各自累计用掉的脚本执行时间(毫秒),键是 call.id。
	CallJSTimeMs map[string]int64
}

// pluginHostServices 是 plugin-host 向引擎要的那些能力各由谁来做。
type pluginHostServices struct {
	// HTTP:真正发请求的那一步。
	HTTP pluginHTTPDoer
	// Gate:这个插件的冷却、额度、令牌桶。
	Gate pluginFetchGate
	// Storage:这个插件的键值存储。
	Storage pluginStorage
	// Settings:这个插件的设置项和用户填的值;nil = 一项都没填。清单声明了设置项,引擎握手时才报 host.settings。
	Settings *pluginSettings
	// Folder:这个插件的文件夹;nil = 清单没声明。清单声明了,引擎握手时才报 host.folder。
	Folder *pluginFolder
	// Secrets:这个插件的凭据;nil = 没有,请求头里写了凭据占位符的 host/fetch 一律拒。
	Secrets *pluginSecrets
	// Logf:插件脚本写的日志落到哪;nil 时不记。
	Logf func(format string, args ...any)
	// OnHeartbeat:收到心跳时调,nil 时不管。在读循环里调,别在里面等东西。
	OnHeartbeat func(pluginHeartbeat)
	// VerifyHost:握手之后、加载插件之前复核对面(进程沙箱是不是真套上了);返回错误就不加载。nil 时只看它自报的。
	VerifyHost func(pluginHostInfo) error
	// AllowUnsandboxed:对面自报没套沙箱时也加载。只给开发和测试用。
	AllowUnsandboxed bool
	// OnCall:这条连接上在途的 lyrics/* 调用数变了(delta 是变化量:发出一次 +1,读到它的应答或连接没了时减回去)。
	// 在持着客户端的锁时调,只许做不等任何东西的事。nil 时不管。
	OnCall func(delta int)
	// OnTask:这个插件在途的任务数变了(开一个任务 +1,任务结束或者没开成 -1)。nil 时不管。
	OnTask func(delta int)
	// OnStart:一条新连接握手、加载完了(err 为 nil)或者没成(*pluginStartError)。nil 时不管。
	OnStart func(err error)
	// OnFetch / OnMatch:一个 host/fetch、host/match 处理完了。只有 plugin-test 给它们;nil 时不管。在处理那个请求的
	// goroutine 里调。
	OnFetch func(pluginFetchTrace)
	OnMatch func(pluginMatchTrace)
}

// pluginFetchTrace:一个 host/fetch 的经过,给 pluginHostServices.OnFetch。
type pluginFetchTrace struct {
	Method, URL string
	Elapsed     time.Duration
	// Fault:没发成、没拿到应答时回给插件的错误;nil = 拿到了应答。
	Fault *pluginWireError
	// 拿到应答时:状态码、最终的地址、有没有跟过重定向、应答体的字节数。
	Status     int
	FinalURL   string
	Redirected bool
	Bytes      int
}

// pluginMatchTrace:一个 host/match 的裁决,按插件给的先后;Reasons[i] 为空是过了闸。
type pluginMatchTrace struct {
	Items   []TrackItem
	Reasons []string
}

// pluginEngineLimits 是引擎握手时声明的上限,零值的项用默认值。
type pluginEngineLimits struct {
	MaxLineBytes, MaxResultBytes, MaxInFlightHostRequests int
	// HeartbeatInterval:要对面在有调用在途期间多久报一次心跳。
	HeartbeatInterval time.Duration
}

// pluginWireError 是线上的 error 对象。
type pluginWireError struct {
	Code    int            `json:"code"`
	Message string         `json:"message"`
	Data    map[string]any `json:"data,omitempty"`
}

// newPluginWireError:data 是交替的键和值。
func newPluginWireError(code int, message string, data ...any) *pluginWireError {
	e := &pluginWireError{Code: code, Message: message}
	for i := 0; i+1 < len(data); i += 2 {
		if e.Data == nil {
			e.Data = map[string]any{}
		}
		e.Data[data[i].(string)] = data[i+1]
	}
	return e
}

// pluginPending 是引擎发出去的一个在途请求的等待槽。应答到了、或者连接没了时关 done;之前只有读循环写下面几栏。
type pluginPending struct {
	method string
	done   chan struct{}
	// result / fault:对面的应答。fault 是它回的 error。
	result json.RawMessage
	fault  *pluginIncomingError
	// lost:没等到合规的应答(连接没了,或者应答里 result 和 error 都有、都没有)。
	lost bool
	// call:这是一次 lyrics/* 调用时是它的记录。
	call *pluginCall
	// killTimer:取消之后等应答的那只表,到点杀掉对面。
	killTimer *time.Timer
}

// pluginIncomingError 是对面回的 error 里引擎看的几样。
type pluginIncomingError struct {
	code int
	// pluginCode / retryAfterSecs:-32000 的 data.code、data.retryAfter。
	pluginCode     string
	retryAfterSecs int
	data           map[string]json.RawMessage
}

// pluginTask 是一个任务在连接上的那一份:任务号、截止、它名下的上游请求各得到了什么。
type pluginTask struct {
	id         string
	deadline   time.Time
	background bool
	// values:任务所在那一轮的 ctx 值(这一轮的跳过 / 连上记录、网络统计、出站档位)。它名下的 host/* 请求的 ctx 带着
	// 这些值,不跟它取消。nil 时什么都不带。
	values context.Context

	mu       sync.Mutex
	upstream []UpstreamAnswer
}

// requestContext:这个任务名下的 host/* 请求从哪个 ctx 起。
func (t *pluginTask) requestContext() context.Context {
	if t.values != nil {
		return t.values
	}
	return context.Background()
}

// noteFetch 记下这个任务多了一个 host/fetch,返回它的位置;结果出来之前按「没拿到对方的应答」算。
func (t *pluginTask) noteFetch() int {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.upstream = append(t.upstream, UpstreamAnswer{})
	return len(t.upstream) - 1
}

func (t *pluginTask) settleFetch(i int, answer UpstreamAnswer) {
	t.mu.Lock()
	t.upstream[i] = answer
	t.mu.Unlock()
}

func (t *pluginTask) answers() []UpstreamAnswer {
	t.mu.Lock()
	defer t.mu.Unlock()
	return slices.Clone(t.upstream)
}

// pluginCall 是一次在途的 lyrics/* 调用。从发出请求到读到它的应答(或连接没了)为止登记在 calls 里:这期间对面可以拿
// 它的 id 发 host/* 请求。下面几栏由 client.mu 保护。
type pluginCall struct {
	id   string
	task *pluginTask
	// local:host/match 对照的那首歌,跟适配器最后过闸用的是同一份。
	local twoStageTrack
	// fetches:这次调用累计发了几个 host/fetch。
	fetches int
	// throttled:这次调用里有 host/fetch 被这个来源自己的冷却、额度或令牌桶挡下了(-32805),记的是头一个。
	throttled *UpstreamAnswer
	// folderRequests:这次调用累计发了几个 host/folder.* 请求。
	folderRequests int
	// unconfigured:这次调用里有 host/* 请求因为用户还没配置好被拒了(要的凭据没填、钥匙串里读不到,要的文件夹没选、
	// 打不开)。
	unconfigured bool
	// cancelled:引擎已经取消了这次调用(原因);nil = 没取消。取消之后它名下新来的 host/* 请求一律回错误。
	cancelled error
	// requests:它名下在途的 host/* 请求。
	requests map[*pluginHostRequest]struct{}
}

// pluginHostRequest 是对面发来的一个在途请求。
type pluginHostRequest struct {
	// id:请求 id 的 JSON 原文,应答原样带回。
	id     json.RawMessage
	call   *pluginCall
	cancel context.CancelCauseFunc
	// fetchIndex:这是一个 host/fetch 时,它在任务的上游请求记录里的位置;overLimit:它超出了这次调用里这一类请求
	// (host/fetch,或者 host/folder.*)的个数上限。
	fetchIndex int
	overLimit  bool
}

// pluginRPCClient 见文件头。
type pluginRPCClient struct {
	transport pluginTransport
	manifest  *pluginManifest
	services  pluginHostServices
	limits    pluginEngineLimits
	fetcher   *pluginFetcher

	// readLimit:读循环收一行的字节上限。握手的应答读到之前是 pluginPreHandshakeMaxLineBytes。
	readLimit atomic.Int64

	// wmu 管写:持着它写完一整行。dead 之后不再往连接上写。收尾和杀进程不拿 wmu:对面不读时写会一直卡着,要靠
	// 关掉连接把它放出来。
	wmu  sync.Mutex
	dead atomic.Bool

	mu       sync.Mutex
	nextID   int64
	nextCall int
	nextTask int
	pending  map[int64]*pluginPending
	calls    map[string]*pluginCall
	requests map[string]*pluginHostRequest
	// peerMaxLine / peerMaxCalls:对面握手时声明的上限。
	peerMaxLine, peerMaxCalls int
	// loaded:插件加载好了;canFetch:它导出了 getLyrics。
	loaded, canFetch bool
	// stopping:已经在收尾,不再发新调用。
	stopping bool
	// gone:连接没了。closed 随之关闭。
	gone   bool
	closed chan struct{}

	// logWindow / logCount:日志限速的当前这一秒和这一秒里记了几条。只有读循环碰。
	logWindow int64
	logCount  int
}

// newPluginRPCClient 在一条连接上建客户端并起读循环。之后要先 start 再调 search / fetchLyrics,用完 stop。
func newPluginRPCClient(transport pluginTransport, manifest *pluginManifest, services pluginHostServices, limits pluginEngineLimits) *pluginRPCClient {
	if limits.MaxLineBytes == 0 {
		limits.MaxLineBytes = pluginDefaultMaxLineBytes
	}
	if limits.MaxResultBytes == 0 {
		limits.MaxResultBytes = pluginMaxResultBytes
	}
	if limits.MaxInFlightHostRequests == 0 {
		limits.MaxInFlightHostRequests = pluginMaxInFlightHostRequests
	}
	if limits.HeartbeatInterval == 0 {
		limits.HeartbeatInterval = pluginHeartbeatInterval
	}
	c := &pluginRPCClient{
		transport: transport, manifest: manifest, services: services, limits: limits,
		fetcher: &pluginFetcher{
			source: manifest.sourceName(), hosts: manifest.Hosts, maxResponseBytes: manifest.Limits.MaxResponseBytes,
			doer: services.HTTP, gate: services.Gate, secrets: services.Secrets,
		},
		pending: map[int64]*pluginPending{}, calls: map[string]*pluginCall{}, requests: map[string]*pluginHostRequest{},
		peerMaxLine: pluginPreHandshakeMaxLineBytes, peerMaxCalls: 1,
		closed: make(chan struct{}),
	}
	c.readLimit.Store(pluginPreHandshakeMaxLineBytes)
	go c.readLoop()
	return c
}

// ---- 写 ----

// writeLine 写一行。连接没了之后什么都不写;对面迟迟不读就杀掉它,所以这里不会一直卡着。
func (c *pluginRPCClient) writeLine(line []byte) {
	c.wmu.Lock()
	defer c.wmu.Unlock()
	if c.dead.Load() {
		return
	}
	stall := time.AfterFunc(pluginWriteStallWait, c.kill)
	_, err := c.transport.Write(append(line, '\n'))
	stall.Stop()
	if err != nil {
		c.dead.Store(true)
	}
}

func pluginMarshalLine(fields map[string]any) []byte {
	fields["jsonrpc"] = "2.0"
	line, err := json.Marshal(fields)
	if err != nil {
		// 能走到这里的只有引擎自己拼的值,序列化不了是引擎的 bug;回一条内部错误,不让连接卡住。
		line, _ = json.Marshal(map[string]any{"jsonrpc": "2.0", "id": fields["id"], "error": newPluginWireError(rpcInternalError, "internal error")})
	}
	return line
}

// replyError 回一条错误应答。id 为 nil 时线上的 id 是 null。
func (c *pluginRPCClient) replyError(id json.RawMessage, e *pluginWireError) {
	if id == nil {
		id = json.RawMessage("null")
	}
	c.writeLine(pluginMarshalLine(map[string]any{"id": id, "error": e}))
}

// notify 发一条通知。
func (c *pluginRPCClient) notify(method string, params map[string]any) {
	fields := map[string]any{"method": method}
	if params != nil {
		fields["params"] = params
	}
	c.writeLine(pluginMarshalLine(fields))
}

// ---- 读 ----

// readPluginLine 读一行(不含行尾换行)。超过 limit 字节的行整行丢掉,tooLong 为 true。读到头时 err 非 nil,line 是
// 最后那一段没有换行收尾的内容(可能为空)。
func readPluginLine(r *bufio.Reader, limit int) (line []byte, tooLong bool, err error) {
	for {
		chunk, readErr := r.ReadSlice('\n')
		if !tooLong {
			line = append(line, chunk...)
			if len(bytes.TrimSuffix(line, []byte("\n"))) > limit {
				line, tooLong = nil, true
			}
		}
		if readErr == bufio.ErrBufferFull {
			continue
		}
		return bytes.TrimSuffix(line, []byte("\n")), tooLong, readErr
	}
}

func (c *pluginRPCClient) readLoop() {
	r := bufio.NewReaderSize(c.transport, 64<<10)
	for {
		line, tooLong, err := readPluginLine(r, int(c.readLimit.Load()))
		switch {
		case tooLong:
			c.replyError(nil, newPluginWireError(rpcInvalidRequest, "line too long", "reason", "lineTooLong"))
		case len(line) > 0:
			c.handleLine(line)
		}
		if err != nil {
			c.connectionLost(false)
			return
		}
	}
}

var pluginIntegerIDRe = regexp.MustCompile(`^-?(0|[1-9][0-9]*)$`)

// pluginRequestID:请求的 id 合不合规(字符串或整数)。合规时返回它的规范写法,既当查重的键也原样写进应答。
func pluginRequestID(raw json.RawMessage) (json.RawMessage, bool) {
	raw = bytes.TrimSpace(raw)
	if s, ok := pluginJSONString(raw); ok {
		canonical, _ := json.Marshal(s)
		return canonical, true
	}
	if pluginIntegerIDRe.Match(raw) {
		return raw, true
	}
	return nil, false
}

// handleLine 处理对面发来的一行。先后:分帧和 JSON → 报文形状 → 方法认不认识 → 参数 → 执行。
func (c *pluginRPCClient) handleLine(line []byte) {
	trimmed := bytes.TrimSpace(line)
	if len(trimmed) == 0 {
		return
	}
	if !utf8.Valid(line) || !json.Valid(line) {
		c.replyError(nil, newPluginWireError(rpcParseError, "parse error"))
		return
	}
	if trimmed[0] != '{' {
		reason := "notAnObject"
		if trimmed[0] == '[' {
			reason = "batchUnsupported"
		}
		c.replyError(nil, newPluginWireError(rpcInvalidRequest, "invalid request", "reason", reason))
		return
	}
	fields, _ := pluginJSONObject(trimmed)
	methodRaw, hasMethod := fields["method"]
	if !hasMethod {
		_, hasResult := fields["result"]
		_, hasError := fields["error"]
		if !hasResult && !hasError {
			c.replyError(nil, newPluginWireError(rpcInvalidRequest, "neither a request nor a response", "reason", "notAMessage"))
			return
		}
		c.handleResponse(fields, hasResult, hasError)
		return
	}
	method, ok := pluginJSONString(methodRaw)
	if !ok {
		c.replyError(nil, newPluginWireError(rpcInvalidRequest, "method must be a string", "reason", "badMethod"))
		return
	}
	idRaw, hasID := fields["id"]
	var id json.RawMessage
	if hasID {
		if id, ok = pluginRequestID(idRaw); !ok {
			c.replyError(nil, newPluginWireError(rpcInvalidRequest, "id must be a string or an integer", "reason", "badId"))
			return
		}
	}
	if string(bytes.TrimSpace(fields["jsonrpc"])) != `"2.0"` {
		c.replyError(id, newPluginWireError(rpcInvalidRequest, `jsonrpc must be "2.0"`, "reason", "badVersion"))
		return
	}
	params, paramsOK := map[string]json.RawMessage{}, true
	if raw, has := fields["params"]; has {
		params, paramsOK = pluginJSONObject(raw)
	}
	if !hasID {
		c.handleNotification(method, params)
		return
	}
	c.handleRequest(id, method, params, paramsOK)
}

// handleResponse:对面对引擎某个请求的应答。对不上任何在途请求的丢掉;永远不对应答再应答。
func (c *pluginRPCClient) handleResponse(fields map[string]json.RawMessage, hasResult, hasError bool) {
	var id int64
	if json.Unmarshal(fields["id"], &id) != nil {
		return
	}
	c.mu.Lock()
	p := c.pending[id]
	if p == nil {
		c.mu.Unlock()
		return
	}
	delete(c.pending, id)
	var orphaned []*pluginHostRequest
	if p.call != nil {
		delete(c.calls, p.call.id)
		c.noteCalls(-1)
		for hr := range p.call.requests {
			orphaned = append(orphaned, hr)
		}
	}
	if p.killTimer != nil {
		p.killTimer.Stop()
	}
	c.mu.Unlock()
	// 调用已经应答了,它名下还没答完的 host/* 请求不再有人要。
	for _, hr := range orphaned {
		hr.cancel(errPluginCallCancelled)
	}
	switch {
	case hasResult == hasError || string(bytes.TrimSpace(fields["jsonrpc"])) != `"2.0"`:
		p.lost = true
	case hasError:
		if p.fault = pluginParseIncomingError(fields["error"]); p.fault == nil {
			p.lost = true
		}
	default:
		p.result = fields["result"]
		if p.method == "initialize" {
			c.readLimit.Store(int64(c.limits.MaxLineBytes))
		}
	}
	close(p.done)
}

// pluginParseIncomingError:error 对象不合规(不是对象、code 不是整数)时返回 nil。
func pluginParseIncomingError(raw json.RawMessage) *pluginIncomingError {
	obj, ok := pluginJSONObject(raw)
	if !ok {
		return nil
	}
	code, ok := pluginJSONNumber(obj["code"])
	if !ok || code != float64(int(code)) {
		return nil
	}
	e := &pluginIncomingError{code: int(code)}
	e.data, _ = pluginJSONObject(obj["data"])
	e.pluginCode, _ = pluginJSONString(e.data["code"])
	if secs, ok := pluginJSONNumber(e.data["retryAfter"]); ok && secs > 0 {
		e.retryAfterSecs = int(min(secs, 24*60*60))
	}
	return e
}

// handleNotification:认识的通知只有日志、心跳和「取消我发的某个请求」;不认识的、参数不合规的丢掉。
func (c *pluginRPCClient) handleNotification(method string, params map[string]json.RawMessage) {
	switch method {
	case "host/log":
		c.hostLog(params)
	case "$/heartbeat":
		c.hostHeartbeat(params)
	case "$/cancelRequest":
		id, ok := pluginRequestID(params["id"])
		if !ok {
			return
		}
		c.mu.Lock()
		hr := c.requests[string(id)]
		c.mu.Unlock()
		if hr != nil {
			hr.cancel(errPluginPeerCancelled)
		}
	}
}

// pluginHostMethods:引擎握手时总报能力、肯应的 host/* 请求。
var pluginHostMethods = []string{"host/fetch", "host/match", "host/storage.get", "host/storage.set", "host/storage.delete", "host/storage.keys"}

// pluginDeclaredHostMethods:清单声明了对应的东西,引擎握手时才报能力、才肯应的 host/* 请求,各归 capabilities.host 下
// 的哪个键。
var pluginDeclaredHostMethods = map[string]string{
	"host/settings.get": "settings", "host/folder.list": "folder", "host/folder.read": "folder",
}

// offers:这条连接上引擎报没报 capabilities.host 下的这个能力(只问 pluginDeclaredHostMethods 里的那几个键)。
func (c *pluginRPCClient) offers(capability string) bool {
	switch capability {
	case "settings":
		return c.services.Settings.declares()
	case "folder":
		return c.services.Folder.declares()
	}
	return false
}

// serves:这条连接上引擎肯不肯应这个 host/* 请求。
func (c *pluginRPCClient) serves(method string) bool {
	if capability, declared := pluginDeclaredHostMethods[method]; declared {
		return c.offers(capability)
	}
	return slices.Contains(pluginHostMethods, method)
}

// handleRequest:对面发来的一个请求。在读循环里只做登记和核对,真正的处理另起 goroutine。
func (c *pluginRPCClient) handleRequest(id json.RawMessage, method string, params map[string]json.RawMessage, paramsOK bool) {
	c.mu.Lock()
	_, duplicate := c.requests[string(id)]
	c.mu.Unlock()
	switch {
	case duplicate:
		c.replyError(id, newPluginWireError(rpcInvalidRequest, "id is already in flight", "reason", "duplicateId"))
		return
	case !c.serves(method):
		c.replyError(id, newPluginWireError(rpcMethodNotFound, "method not found"))
		return
	case !paramsOK:
		c.replyError(id, newPluginWireError(rpcInvalidParams, "params must be an object", "reason", "paramsNotObject"))
		return
	}
	serve, fault := c.hostHandler(method, params)
	if fault != nil {
		c.replyError(id, fault)
		return
	}
	callID, _ := pluginJSONString(params["call"])
	var ctx context.Context
	hr := &pluginHostRequest{id: id}
	c.mu.Lock()
	switch call := c.calls[callID]; {
	case call == nil:
		fault = newPluginWireError(rpcInvalidParams, "call is not an in-flight call", "reason", "unknownCall")
	case call.cancelled != nil:
		fault = pluginCauseError(call.cancelled)
	case len(c.requests) >= c.limits.MaxInFlightHostRequests:
		fault = newPluginWireError(rpcResourceExhausted, "too many host requests in flight", "limit", "inFlightHostRequests")
	default:
		ctx, hr.cancel = context.WithCancelCause(call.task.requestContext())
		hr.call = call
		call.requests[hr] = struct{}{}
		c.requests[string(id)] = hr
		if method == "host/fetch" {
			// 请求数按每次调用累计,连同被拒掉的;上游请求的记录按任务记,宿主纠正读它。
			call.fetches++
			hr.overLimit = call.fetches > c.manifest.Limits.MaxRequestsPerCall
			hr.fetchIndex = call.task.noteFetch()
		}
		if strings.HasPrefix(method, "host/folder.") {
			call.folderRequests++
			hr.overLimit = call.folderRequests > pluginFolderMaxRequestsPerCall
		}
	}
	c.mu.Unlock()
	if fault != nil {
		c.replyError(id, fault)
		return
	}
	go func() {
		reply := serve(ctx, hr)
		c.finishHostRequest(hr, reply)
		hr.cancel(nil)
	}()
}

// pluginCauseError:调用被取消的原因换成错误码。
func pluginCauseError(cause error) *pluginWireError {
	if errors.Is(cause, errPluginCallDeadline) {
		return newPluginWireError(rpcDeadlineExceeded, "task deadline exceeded")
	}
	return newPluginWireError(rpcCancelled, "cancelled")
}

// pluginHostReply 是一个 host/* 请求处理完的结果:result 和 fault 恰好有一个。settle 在应答定下来之后调一次,
// delivered 是 result 有没有真的交出去(放不进对面的行长上限时没有)。
type pluginHostReply struct {
	result any
	fault  *pluginWireError
	settle func(delivered bool)
}

// finishHostRequest 把一个 host/* 请求的结果写回去。应答放不进对面声明的行长上限时改回 -32802。
func (c *pluginRPCClient) finishHostRequest(hr *pluginHostRequest, reply pluginHostReply) {
	c.mu.Lock()
	delete(c.requests, string(hr.id))
	delete(hr.call.requests, hr)
	peerMaxLine := c.peerMaxLine
	c.mu.Unlock()
	var line []byte
	delivered := false
	if reply.fault == nil {
		line = pluginMarshalLine(map[string]any{"id": hr.id, "result": reply.result})
		if delivered = len(line) <= peerMaxLine; !delivered {
			reply.fault = newPluginWireError(rpcResourceExhausted, "response does not fit the peer's maxLineBytes", "limit", "lineBytes")
		}
	}
	if reply.fault != nil {
		line = pluginMarshalLine(map[string]any{"id": hr.id, "error": reply.fault})
	}
	if reply.settle != nil {
		reply.settle(delivered)
	}
	c.writeLine(line)
}

// ---- 发请求、等应答 ----

// noteCalls:在途的 lyrics/* 调用数变了 delta。调用方持着 c.mu。
func (c *pluginRPCClient) noteCalls(delta int) {
	if delta != 0 && c.services.OnCall != nil {
		c.services.OnCall(delta)
	}
}

// request 发一个请求,返回它的等待槽。连接已经没了时返回的槽是已经结束的(lost)。
func (c *pluginRPCClient) request(method string, params any, call *pluginCall) *pluginPending {
	p := &pluginPending{method: method, done: make(chan struct{}), call: call}
	c.mu.Lock()
	if c.gone {
		c.mu.Unlock()
		p.lost = true
		close(p.done)
		return p
	}
	c.nextID++
	id := c.nextID
	c.pending[id] = p
	if call != nil {
		c.calls[call.id] = call
		c.noteCalls(1)
	}
	peerMaxLine := c.peerMaxLine
	c.mu.Unlock()
	fields := map[string]any{"id": id, "method": method}
	if params != nil {
		fields["params"] = params
	}
	line := pluginMarshalLine(fields)
	if len(line) > peerMaxLine {
		// 放不进对面的行长上限:不发,在本地按失败结掉。连接正好在这时没了的话,等待槽已经由 connectionLost 结掉。
		c.mu.Lock()
		_, mine := c.pending[id]
		delete(c.pending, id)
		if call != nil && mine {
			delete(c.calls, call.id)
			c.noteCalls(-1)
		}
		c.mu.Unlock()
		if mine {
			p.lost = true
			close(p.done)
		}
		return p
	}
	c.writeLine(line)
	return p
}

// await 等一个请求的应答,最多等 limit;到点没等到返回 false。
func pluginAwait(p *pluginPending, limit time.Duration) bool {
	timer := time.NewTimer(limit)
	defer timer.Stop()
	select {
	case <-p.done:
		return true
	case <-timer.C:
		return false
	}
}

// pluginStartError:握手或加载没成,这条连接不能用来调插件。
type pluginStartError struct {
	// Stage:"initialize" 或 "load"。
	Stage string
	// Code:加载阶段插件自己的错误码(SYNTAX_ERROR、LOAD_FAILED……),别的情形为空。
	Code string
	// Limit:加载时撞了哪条资源上限(jsTime、memory),别的情形为空。
	Limit  string
	Detail string
}

func (e *pluginStartError) Error() string {
	return fmt.Sprintf("plugin host %s failed: %s %s", e.Stage, e.Code, e.Detail)
}

// start 握手并加载插件。握手没成(版本谈不拢、对面的应答不合规、没套沙箱)时让对面退出、连接作废;加载没成时连接
// 还在,调用方接着 stop 收尾。
func (c *pluginRPCClient) start(source string) error {
	hostCapabilities := map[string]any{"fetch": map[string]any{}, "match": map[string]any{}, "storage": map[string]any{}, "log": map[string]any{}}
	for _, capability := range pluginDeclaredHostMethods {
		if c.offers(capability) {
			hostCapabilities[capability] = map[string]any{}
		}
	}
	hello := c.request("initialize", map[string]any{
		"protocolVersion": pluginProtocolVersion,
		"engineInfo":      map[string]any{"name": "lyrimuse-engine", "version": clientVersion},
		"capabilities": map[string]any{
			"host":   hostCapabilities,
			"lyrics": map[string]any{"wordFormats": pluginWordFormats},
		},
		"limits": map[string]any{
			"maxLineBytes": c.limits.MaxLineBytes, "maxResultBytes": c.limits.MaxResultBytes,
			"maxInFlightHostRequests": c.limits.MaxInFlightHostRequests,
		},
		"heartbeatIntervalMs": c.limits.HeartbeatInterval.Milliseconds(),
	}, nil)
	if !pluginAwait(hello, pluginStartWait) {
		c.kill()
		return &pluginStartError{Stage: "initialize", Detail: "no response"}
	}
	if err := c.acceptHandshake(hello); err != nil {
		c.abandon()
		return err
	}
	load := c.request("plugin/load", map[string]any{
		"manifest": c.manifest.Raw,
		"source":   map[string]any{"mediaType": "text/javascript", "text": source},
	}, nil)
	if !pluginAwait(load, pluginStartWait) {
		c.kill()
		return &pluginStartError{Stage: "load", Detail: "no response"}
	}
	var loaded struct {
		Exports struct {
			Lyrics []string `json:"lyrics"`
		} `json:"exports"`
	}
	switch {
	case load.fault != nil:
		limit, _ := pluginJSONString(load.fault.data["limit"])
		return &pluginStartError{Stage: "load", Code: load.fault.pluginCode, Limit: limit, Detail: fmt.Sprintf("error %d", load.fault.code)}
	case load.lost || json.Unmarshal(load.result, &loaded) != nil || !slices.Contains(loaded.Exports.Lyrics, "search"):
		return &pluginStartError{Stage: "load", Detail: "malformed response, or the plugin does not export lyrics.search"}
	}
	c.mu.Lock()
	c.loaded, c.canFetch = true, slices.Contains(loaded.Exports.Lyrics, "getLyrics")
	c.mu.Unlock()
	return nil
}

// acceptHandshake 核对握手的应答:协议版本逐字相同、对面实现了清单要的 apiVersion、肯应 lyrics/search、声明的上限
// 在许的范围里、套了沙箱(没报 hostInfo.sandbox 的按没套算)。
func (c *pluginRPCClient) acceptHandshake(hello *pluginPending) error {
	bad := func(detail string) error { return &pluginStartError{Stage: "initialize", Detail: detail} }
	if hello.fault != nil {
		return bad(fmt.Sprintf("error %d", hello.fault.code))
	}
	var result struct {
		ProtocolVersion string         `json:"protocolVersion"`
		HostInfo        pluginHostInfo `json:"hostInfo"`
		APIVersions     []string       `json:"apiVersions"`
		Capabilities    struct {
			Lyrics map[string]json.RawMessage `json:"lyrics"`
		} `json:"capabilities"`
		Limits struct {
			MaxLineBytes     int `json:"maxLineBytes"`
			MaxInFlightCalls int `json:"maxInFlightCalls"`
		} `json:"limits"`
	}
	switch {
	case hello.lost || json.Unmarshal(hello.result, &result) != nil:
		return bad("malformed response")
	case result.ProtocolVersion != pluginProtocolVersion:
		return bad(fmt.Sprintf("host speaks protocol %q, engine speaks %q", result.ProtocolVersion, pluginProtocolVersion))
	case !slices.Contains(result.APIVersions, c.manifest.APIVersion):
		return bad("host does not implement the plugin's apiVersion")
	case result.Capabilities.Lyrics["search"] == nil:
		return bad("host does not serve lyrics/search")
	case result.Limits.MaxLineBytes < pluginMinMaxLineBytes || result.Limits.MaxLineBytes > pluginMaxMaxLineBytes || result.Limits.MaxInFlightCalls < 1:
		return bad("host declared limits out of range")
	case (result.HostInfo.Sandbox == "" || result.HostInfo.Sandbox == "none") && !c.services.AllowUnsandboxed:
		return bad("host is not sandboxed")
	}
	if c.services.VerifyHost != nil {
		if err := c.services.VerifyHost(result.HostInfo); err != nil {
			return bad("sandbox check failed: " + err.Error())
		}
	}
	c.mu.Lock()
	c.peerMaxLine, c.peerMaxCalls = result.Limits.MaxLineBytes, result.Limits.MaxInFlightCalls
	c.mu.Unlock()
	return nil
}

// beginTask 开一个任务。
func (c *pluginRPCClient) beginTask(deadline time.Time, background bool) *pluginTask {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.nextTask++
	return &pluginTask{id: "t" + strconv.Itoa(c.nextTask), deadline: deadline, background: background}
}

// invoke 发一次 lyrics/* 调用并等它的应答。ctx 是任务的:它结束时取消这次调用,不等对面的应答就返回。params 里除了
// call 以外的参数由调用方给。
func (c *pluginRPCClient) invoke(ctx context.Context, task *pluginTask, method string, local twoStageTrack, params map[string]any) (json.RawMessage, *StageError) {
	if ctx.Err() != nil {
		return nil, &StageError{Status: ctxTaskStatus(ctx)}
	}
	timeoutMs := time.Until(task.deadline).Milliseconds()
	if timeoutMs <= 0 {
		return nil, &StageError{Status: taskTimeout}
	}
	c.mu.Lock()
	switch {
	case c.gone || !c.loaded:
		c.mu.Unlock()
		return nil, &StageError{Status: taskPluginError, Detail: "plugin host is not running"}
	case c.stopping:
		c.mu.Unlock()
		return nil, &StageError{Status: taskCancelled}
	case len(c.calls) >= c.peerMaxCalls:
		c.mu.Unlock()
		return nil, &StageError{Status: taskPluginError, Detail: "too many calls in flight"}
	}
	c.nextCall++
	call := &pluginCall{id: "c" + strconv.Itoa(c.nextCall), task: task, local: local, requests: map[*pluginHostRequest]struct{}{}}
	c.mu.Unlock()
	params["call"] = map[string]any{"id": call.id, "task": task.id, "timeoutMs": timeoutMs}
	p := c.request(method, params, call)
	select {
	case <-p.done:
	case <-ctx.Done():
		cause := errPluginCallCancelled
		if errors.Is(ctx.Err(), context.DeadlineExceeded) {
			cause = errPluginCallDeadline
		}
		c.cancelCall(p, cause)
		ended := &StageError{Status: ctxTaskStatus(ctx)}
		if ended.Status == taskTimeout {
			// 到了截止脚本还没交结果。
			ended.Fault = taskFaultScript
		}
		return nil, ended
	}
	c.mu.Lock()
	stopped := c.stopping
	c.mu.Unlock()
	switch {
	case stopped:
		return nil, &StageError{Status: taskCancelled}
	case p.lost:
		lost := &StageError{Status: taskPluginError, Detail: "no usable response"}
		if c.dead.Load() {
			// 调用还在途,对面的进程就没了(被看门狗杀掉、自己退出、崩了)。
			lost.Fault = taskFaultWatchdog
		}
		return nil, lost
	case p.fault != nil:
		c.mu.Lock()
		held, unconfigured := call.throttled, call.unconfigured
		c.mu.Unlock()
		return nil, pluginCallFailure(p.fault, held, unconfigured)
	case len(p.result) > c.limits.MaxResultBytes:
		return nil, &StageError{Status: taskPluginError, Detail: "result is larger than maxResultBytes", Fault: taskFaultScript}
	}
	return p.result, nil
}

// pluginCallStatuses:插件自己抛的错误码里,引擎照同名的结论记的那几个。别的(SCRIPT_ERROR、BAD_RESULT、不认识的)
// 一律按后端出错记。
var pluginCallStatuses = []string{taskNotFound, taskSkipped, taskRateLimited, taskUnavailable, taskAuthFailed, taskNeedsSetup, taskBadResponse}

// pluginCodeScriptError:脚本抛了没接住的异常时 plugin-host 回的 data.code。
const pluginCodeScriptError = "SCRIPT_ERROR"

// pluginCallFailure:一次调用的错误应答换成任务结论。held 非 nil 是这次调用里有 host/fetch 被这个来源自己的闸挡下过:
// 脚本以没接住的异常收场时按被限流记,不算脚本出错。unconfigured 是这次调用里有 host/* 请求因为用户还没配置好被拒过:
// 脚本以没接住的异常收场时按要先配置记,同样不算脚本出错,先于 held。脚本自己用 ctx.error 抛的代码照旧按它说的记。
//
// Fault(算不算脚本自己的错,见 pluginTaskFault)在这里定:-32000 里它没接住的异常、交回来的东西不合规、它自己报的
// BAD_RESPONSE 和不认识的代码,以及到了截止还没交结果,是 taskFaultScript;被 plugin-host 的看门狗打断是
// taskFaultWatchdog(执行时间)或 taskFaultMemory(内存);它自己报的别的代码(没有、不问、被限流、连不上、鉴权被拒、
// 要先配置)和 plugin-host 回的别的错误码不算。
func pluginCallFailure(fault *pluginIncomingError, held *UpstreamAnswer, unconfigured bool) *StageError {
	switch {
	case fault.code == rpcDeadlineExceeded:
		return &StageError{Status: taskTimeout, Fault: taskFaultScript}
	case fault.code == rpcPluginError && fault.pluginCode == taskBadResponse:
		return &StageError{Status: taskBadResponse, RetryAfterSecs: fault.retryAfterSecs, Fault: taskFaultScript}
	case fault.code == rpcPluginError && slices.Contains(pluginCallStatuses, fault.pluginCode):
		return &StageError{Status: fault.pluginCode, RetryAfterSecs: fault.retryAfterSecs}
	case fault.code == rpcPluginError && fault.pluginCode == pluginCodeScriptError && unconfigured:
		return &StageError{Status: taskNeedsSetup, Detail: "uncaught error after a host request that needs a setting the user has not filled in"}
	case fault.code == rpcPluginError && fault.pluginCode == pluginCodeScriptError && held != nil:
		return &StageError{Status: taskRateLimited, RetryAfterSecs: held.RetryAfterSecs, Throttled: true, Detail: "uncaught error after a throttled host/fetch"}
	}
	failed := &StageError{Status: taskPluginError, Detail: fmt.Sprintf("error %d %s", fault.code, fault.pluginCode)}
	switch limit, _ := pluginJSONString(fault.data["limit"]); {
	case fault.code == rpcPluginError:
		failed.Fault = taskFaultScript
	case fault.code == rpcResourceExhausted && limit == pluginLimitMemory:
		failed.Fault = taskFaultMemory
	case fault.code == rpcResourceExhausted && limit == pluginLimitJSTime:
		failed.Fault = taskFaultWatchdog
	}
	return failed
}

// plugin-host 回 -32802 时 data.limit 里引擎要分辨的两个:堆过了软线、执行时间用完。
const (
	pluginLimitMemory = "memory"
	pluginLimitJSTime = "jsTime"
)

// cancelCall 取消一次在途的调用:发 $/cancelRequest,把它名下在途的 host/* 请求都结掉,开始计时等它的应答,到点还
// 没有就杀掉对面。应答已经到了的什么都不做。
func (c *pluginRPCClient) cancelCall(p *pluginPending, cause error) {
	c.mu.Lock()
	var id int64
	for candidate, pending := range c.pending {
		if pending == p {
			id = candidate
		}
	}
	if id == 0 || p.call.cancelled != nil {
		c.mu.Unlock()
		return
	}
	p.call.cancelled = cause
	requests := make([]*pluginHostRequest, 0, len(p.call.requests))
	for hr := range p.call.requests {
		requests = append(requests, hr)
	}
	p.killTimer = time.AfterFunc(pluginCancelKillWait, c.kill)
	c.mu.Unlock()
	params := map[string]any{"id": id}
	if errors.Is(cause, errPluginCallDeadline) {
		params["reason"] = "deadline"
	}
	c.notify("$/cancelRequest", params)
	for _, hr := range requests {
		hr.cancel(cause)
	}
}

// ---- 收尾 ----

// stop 让对面收尾退出:发 shutdown(在途的调用按取消结掉,它们名下的 host/* 请求回成已取消),等它应答,再发 exit,
// 等它退出;哪一步等不到就杀掉。可以重复调,返回时连接已经没了。
func (c *pluginRPCClient) stop() {
	c.mu.Lock()
	if c.gone || c.stopping {
		c.mu.Unlock()
		<-c.closed
		return
	}
	c.stopping = true
	var requests []*pluginHostRequest
	for _, call := range c.calls {
		if call.cancelled == nil {
			call.cancelled = errPluginCallCancelled
		}
		for hr := range call.requests {
			requests = append(requests, hr)
		}
	}
	c.mu.Unlock()
	bye := c.request("shutdown", nil, nil)
	for _, hr := range requests {
		hr.cancel(errPluginCallCancelled)
	}
	pluginAwait(bye, pluginShutdownWait)
	c.abandon()
}

// abandon 发 exit 让对面退出,等到连接断开;等不到就杀掉。
func (c *pluginRPCClient) abandon() {
	c.notify("exit", nil)
	timer := time.NewTimer(pluginExitWait)
	defer timer.Stop()
	select {
	case <-c.closed:
	case <-timer.C:
		c.kill()
	}
}

// kill 立刻结束对面的进程。
func (c *pluginRPCClient) kill() {
	c.connectionLost(true)
}

// connectionLost:连接没了(读到头、读出错,或者引擎决定杀掉对面)。所有在途的请求立刻以「没有应答」结束,对面的在途
// 请求一并取消,之后不再往连接上写。只做一次。
func (c *pluginRPCClient) connectionLost(kill bool) {
	c.mu.Lock()
	if c.gone {
		c.mu.Unlock()
		return
	}
	c.gone = true
	pending, requests := c.pending, c.requests
	c.noteCalls(-len(c.calls))
	c.pending, c.calls, c.requests = map[int64]*pluginPending{}, map[string]*pluginCall{}, map[string]*pluginHostRequest{}
	c.mu.Unlock()
	c.dead.Store(true)
	for _, hr := range requests {
		hr.cancel(errPluginConnectionLost)
	}
	for _, p := range pending {
		if p.killTimer != nil {
			p.killTimer.Stop()
		}
		p.lost = true
		close(p.done)
	}
	if kill {
		_ = c.transport.Kill()
	} else {
		_ = c.transport.Close()
	}
	close(c.closed)
}

// alive:连接还在、插件已经加载好。
func (c *pluginRPCClient) alive() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.loaded && !c.gone
}

// exportsGetLyrics:插件导没导出 getLyrics。
func (c *pluginRPCClient) exportsGetLyrics() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.canFetch
}
