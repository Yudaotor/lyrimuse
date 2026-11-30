package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"os"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

// rpcPeer 是测试里扮 plugin-host 的那一头:一条内存连接,测试逐行收发。都在 synctest 气泡里用。
type rpcPeer struct {
	t         *testing.T
	conn      *ppConn
	transport *ppEngineTransport
	nextID    int
	// lastLine:recv 最近取到的那一行的原文。
	lastLine []byte
	// lines:recv 取到过的每一行的原文;onHello:startClient 收到握手请求时看一眼。
	lines   []string
	onHello func(request map[string]any)
}

// received:引擎发来、已经被 recv 取走的每一行。
func (p *rpcPeer) received() []string { return p.lines }

func newRPCPeer(t *testing.T) *rpcPeer {
	engine, host := ppPipe()
	p := &rpcPeer{t: t, conn: host, transport: &ppEngineTransport{conn: engine, killed: make(chan struct{})}}
	t.Cleanup(func() {
		engine.abort(errors.New("test over"))
		host.abort(errors.New("test over"))
	})
	return p
}

// recv 取引擎发来的下一行。
func (p *rpcPeer) recv() map[string]any {
	p.t.Helper()
	line, ok, _ := p.conn.next(context.Background())
	if !ok {
		p.t.Fatal("引擎那一头关了输出,还在等它的消息")
	}
	var msg map[string]any
	if err := json.Unmarshal(line, &msg); err != nil {
		p.t.Fatalf("引擎发来的不是 JSON 对象:%s", line)
	}
	p.lastLine = line
	p.lines = append(p.lines, string(line))
	return msg
}

// recvMethod 取下一行,要求是这个方法的请求或通知。
func (p *rpcPeer) recvMethod(method string) map[string]any {
	p.t.Helper()
	msg := p.recv()
	if msg["method"] != method {
		p.t.Fatalf("期望引擎发 %s,收到 %v", method, msg)
	}
	return msg
}

// closedByEngine:引擎那一头的输出是不是到头了(之前不许再有别的行)。
func (p *rpcPeer) closedByEngine() bool {
	line, ok, _ := p.conn.next(context.Background())
	if ok {
		p.t.Errorf("引擎该关掉输出,却发来 %s", line)
	}
	return !ok
}

func (p *rpcPeer) send(msg map[string]any) {
	msg["jsonrpc"] = "2.0"
	line, _ := json.Marshal(msg)
	_ = p.conn.writeLine(line)
}

func (p *rpcPeer) sendRaw(line string) { _ = p.conn.writeLine([]byte(line)) }

func (p *rpcPeer) reply(request map[string]any, result any) {
	p.send(map[string]any{"id": request["id"], "result": result})
}

func (p *rpcPeer) fail(request map[string]any, code int, data map[string]any) {
	e := map[string]any{"code": code, "message": "error"}
	if data != nil {
		e["data"] = data
	}
	p.send(map[string]any{"id": request["id"], "error": e})
}

// ask 以 plugin-host 的身份发一个请求,返回引擎的应答。
func (p *rpcPeer) ask(method string, params map[string]any) map[string]any {
	p.t.Helper()
	p.nextID++
	p.send(map[string]any{"id": p.nextID, "method": method, "params": params})
	return p.recv()
}

// rpcHandshakeResult:一份合规的握手应答。
func rpcHandshakeResult() map[string]any {
	return map[string]any{
		"protocolVersion": "0.1",
		"hostInfo":        map[string]any{"name": "fake-host", "version": "0", "runtime": "none", "sandbox": "seatbelt"},
		"apiVersions":     []any{"0.1"},
		"capabilities":    map[string]any{"lyrics": map[string]any{"search": map[string]any{}, "getLyrics": map[string]any{}}},
		"limits":          map[string]any{"maxLineBytes": 33554432, "maxInFlightCalls": 16},
	}
}

func rpcTestManifest(t *testing.T, patch map[string]any) *pluginManifest {
	t.Helper()
	fields := map[string]any{
		"id": "org.example.rpc", "name": "RPC fixture", "version": "1.0.0", "apiVersion": "0.1",
		"hosts": []string{"lyrics.example", "http://localhost:8080"}, "provides": []string{"line"}, "requery": "self",
	}
	maps.Copy(fields, patch)
	raw, _ := json.Marshal(fields)
	m, _, err := parsePluginManifest(raw, pluginManifestOptions{})
	if err != nil {
		t.Fatal(err)
	}
	return m
}

// rpcStubDoer:假的发请求那一步,照 do 答。
type rpcStubDoer struct {
	mu   sync.Mutex
	seen []*pluginHTTPRequest
	do   func(ctx context.Context, req *pluginHTTPRequest) (*pluginHTTPResponse, error)
}

func (d *rpcStubDoer) Do(ctx context.Context, req *pluginHTTPRequest) (*pluginHTTPResponse, error) {
	d.mu.Lock()
	d.seen = append(d.seen, req)
	d.mu.Unlock()
	return d.do(ctx, req)
}

// startClient 起一个客户端并演完握手和加载。edit 改握手的应答;exports 是加载应答里 lyrics 导出的函数。
func (p *rpcPeer) startClient(m *pluginManifest, services pluginHostServices, limits pluginEngineLimits, edit func(result map[string]any), exports ...string) *pluginRPCClient {
	p.t.Helper()
	if services.Storage == nil {
		services.Storage = newPluginMemoryStorage()
	}
	if services.Gate == nil {
		services.Gate = newPluginLocalFetchGate(m.Limits)
	}
	c := newPluginRPCClient(p.transport, m, services, limits)
	started := make(chan error, 1)
	go func() { started <- c.start("/* source */") }()
	result := rpcHandshakeResult()
	if edit != nil {
		edit(result)
	}
	hello := p.recvMethod("initialize")
	if p.onHello != nil {
		p.onHello(hello)
	}
	p.reply(hello, result)
	if len(exports) == 0 {
		exports = []string{"search", "getLyrics"}
	}
	p.reply(p.recvMethod("plugin/load"), map[string]any{"apiVersion": "0.1", "exports": map[string]any{"lyrics": exports}})
	if err := <-started; err != nil {
		p.t.Fatalf("握手和加载该成功:%v", err)
	}
	return c
}

// searchAsync 在后台发一次 lyrics/search,返回收结果的通道和引擎发出来的那条请求。
func (p *rpcPeer) searchAsync(c *pluginRPCClient, ctx context.Context, task *pluginTask, local twoStageTrack) (<-chan *StageError, map[string]any) {
	p.t.Helper()
	done := make(chan *StageError, 1)
	go func() {
		_, fault := c.invoke(ctx, task, "lyrics/search", local, map[string]any{"query": map[string]any{}})
		done <- fault
	}()
	return done, p.recvMethod("lyrics/search")
}

func rpcCallID(request map[string]any) string {
	params, _ := request["params"].(map[string]any)
	call, _ := params["call"].(map[string]any)
	id, _ := call["id"].(string)
	return id
}

func rpcErrorOf(msg map[string]any) (code int, data map[string]any) {
	e, _ := msg["error"].(map[string]any)
	c, _ := e["code"].(float64)
	data, _ = e["data"].(map[string]any)
	return int(c), data
}

// 引擎这一头写死的上限、错误码、方法名单、任务结论跟 protocol.json 是同一份。
func TestPluginRPCConstantsMatchProtocolCatalog(t *testing.T) {
	cat := ppLoadCatalog(t)
	limits := map[string]int{
		"preHandshakeMaxLineBytes": pluginPreHandshakeMaxLineBytes, "minMaxLineBytes": pluginMinMaxLineBytes, "maxMaxLineBytes": pluginMaxMaxLineBytes,
		"defaultMaxLineBytes": pluginDefaultMaxLineBytes, "maxResultBytes": pluginMaxResultBytes, "maxItems": pluginMaxItems, "maxItemBytes": pluginMaxItemBytes,
		"maxTextBytes": pluginMaxTextBytes, "maxTimelineLines": pluginMaxTimelineLines, "maxMatchItems": pluginMaxMatchItems,
		"maxLogMessageBytes": pluginMaxLogMessageBytes, "maxStorageKeyBytes": pluginMaxStorageKeyBytes, "storageQuotaBytes": pluginStorageQuotaBytes,
		"folderMaxEntries": pluginFolderMaxEntries, "folderMaxDepth": pluginFolderMaxDepth, "folderMaxFileBytes": pluginFolderMaxFileBytes,
		"folderMaxRequestsPerCall": pluginFolderMaxRequestsPerCall,
		"fetchDefaultTimeoutMs":    int(pluginFetchDefaultTimeout.Milliseconds()), "fetchMaxTimeoutMs": int(pluginFetchMaxTimeout.Milliseconds()),
		"fetchMaxRedirects": pluginFetchMaxRedirects, "cancelKillMs": int(pluginCancelKillWait.Milliseconds()),
		"shutdownWaitMs": int(pluginShutdownWait.Milliseconds()), "exitWaitMs": int(pluginExitWait.Milliseconds()),
	}
	for name, got := range limits {
		if want, ok := cat.Limits[name]; !ok || got != want {
			t.Errorf("上限 %s:引擎用的是 %d,protocol.json 是 %d", name, got, want)
		}
	}
	// cancelGraceMs 是 plugin-host 那一头的时限,引擎不用。
	if len(limits) != len(cat.Limits)-1 || cat.Limits["cancelGraceMs"] == 0 {
		t.Errorf("protocol.json 有 %d 项上限,引擎对上了 %d 项(另有 cancelGraceMs 不归引擎)", len(cat.Limits), len(limits))
	}
	if cat.ProtocolVersion != pluginProtocolVersion {
		t.Errorf("协议版本:引擎 %s,protocol.json %s", pluginProtocolVersion, cat.ProtocolVersion)
	}
	codes := map[int]string{
		rpcParseError: "ParseError", rpcInvalidRequest: "InvalidRequest", rpcMethodNotFound: "MethodNotFound", rpcInvalidParams: "InvalidParams",
		rpcInternalError: "InternalError", rpcPluginError: "PluginError", rpcCancelled: "Cancelled", rpcDeadlineExceeded: "DeadlineExceeded",
		rpcResourceExhausted: "ResourceExhausted", rpcDenied: "Denied", rpcTransportFailed: "TransportFailed", rpcThrottled: "Throttled",
	}
	for code, name := range codes {
		if e := cat.errorCode(code); e == nil || e.Name != name {
			t.Errorf("错误码 %d 该叫 %s,protocol.json 里是 %+v", code, name, e)
		}
	}
	var hostRequests []string
	for _, m := range cat.Methods {
		if m.From == ppHost && m.Kind == "request" {
			hostRequests = append(hostRequests, m.Name)
		}
	}
	served := slices.Clone(pluginHostMethods)
	for _, method := range slices.Sorted(maps.Keys(pluginDeclaredHostMethods)) {
		served = append(served, method)
	}
	if !slices.Equal(hostRequests, served) {
		t.Errorf("引擎肯应的 host/* 请求 %v\nprotocol.json 里 plugin-host 能发的 %v", served, hostRequests)
	}
	outcomes := []string{taskFound, taskInstrumental, taskNoLyrics, taskNotFound, taskSkipped, taskRateLimited, taskUnavailable, taskAuthFailed,
		taskNeedsSetup, taskBadResponse, taskPluginError, taskTimeout, taskCancelled}
	if !slices.Equal(outcomes, cat.Outcomes) {
		t.Errorf("任务结论 %v\nprotocol.json %v", outcomes, cat.Outcomes)
	}
	for _, status := range pluginCallStatuses {
		if !slices.Contains(cat.PluginErrors.Call, status) {
			t.Errorf("引擎照同名结论记的插件错误码 %s 不在 protocol.json 里", status)
		}
	}
	if want := []string{"SCRIPT_ERROR", "BAD_RESULT"}; len(pluginCallStatuses)+len(want) != len(cat.PluginErrors.Call) {
		t.Errorf("调用阶段的插件错误码除了 %v 都该照同名结论记:引擎认 %v,protocol.json 有 %v", want, pluginCallStatuses, cat.PluginErrors.Call)
	}
	if !slices.Equal(pluginWordFormats, []string{"timeline", "ttml", "lrc-a2"}) {
		t.Errorf("握手报的逐字格式 %v", pluginWordFormats)
	}
}

// 握手的请求照协议写;握手没成(对面回错误、版本不是逐字相同、没实现清单要的 apiVersion、不肯应 search、上限越界、
// 没套沙箱、沙箱复核没过、应答不合规)时不加载插件,发 exit 让它退出。
func TestPluginRPCHandshake(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		m := rpcTestManifest(t, nil)
		var verified pluginHostInfo
		c := newPluginRPCClient(p.transport, m, pluginHostServices{VerifyHost: func(info pluginHostInfo) error { verified = info; return nil }},
			pluginEngineLimits{MaxInFlightHostRequests: 7})
		started := make(chan error, 1)
		go func() { started <- c.start("// the plugin file") }()
		hello := p.recvMethod("initialize")
		wantParams := map[string]any{
			"protocolVersion": "0.1",
			"engineInfo":      map[string]any{"name": "lyrimuse-engine", "version": clientVersion},
			"capabilities": map[string]any{
				"host":   map[string]any{"fetch": map[string]any{}, "match": map[string]any{}, "storage": map[string]any{}, "log": map[string]any{}},
				"lyrics": map[string]any{"wordFormats": []any{"timeline", "ttml", "lrc-a2"}},
			},
			"limits":              map[string]any{"maxLineBytes": float64(33554432), "maxResultBytes": float64(8388608), "maxInFlightHostRequests": float64(7)},
			"heartbeatIntervalMs": float64(1000),
		}
		if got, _ := json.Marshal(hello["params"]); string(got) != string(mustJSON(wantParams)) || hello["id"] != float64(1) {
			t.Errorf("握手请求\n%s\n期望\n%s", got, mustJSON(wantParams))
		}
		p.reply(hello, rpcHandshakeResult())
		load := p.recvMethod("plugin/load")
		params, _ := load["params"].(map[string]any)
		source, _ := params["source"].(map[string]any)
		if got, _ := json.Marshal(params["manifest"]); string(got) != string(mustJSON(json.RawMessage(m.Raw))) || source["mediaType"] != "text/javascript" || source["text"] != "// the plugin file" {
			t.Errorf("plugin/load 该送清单原文和插件文件全文,得到 %v", params)
		}
		p.reply(load, map[string]any{"apiVersion": "0.1", "exports": map[string]any{"lyrics": []any{"search"}, "covers": []any{"get"}}})
		if err := <-started; err != nil || !c.alive() || c.exportsGetLyrics() || verified.Sandbox != "seatbelt" || verified.Name != "fake-host" {
			t.Errorf("握手加载之后:err=%v、alive=%v、getLyrics=%v、复核拿到的 %+v", err, c.alive(), c.exportsGetLyrics(), verified)
		}
		go c.stop()
		p.reply(p.recvMethod("shutdown"), nil)
		p.recvMethod("exit")
		p.conn.closeWrite()
		<-c.closed
	})
	for name, tc := range map[string]struct {
		services pluginHostServices
		edit     func(result map[string]any)
		fail     bool
		ok       bool
	}{
		"对面回错误":           {fail: true},
		"版本不是逐字相同":        {edit: func(r map[string]any) { r["protocolVersion"] = "0.10" }},
		"没实现清单要的接口版本":     {edit: func(r map[string]any) { r["apiVersions"] = []any{"0.2", "1"} }},
		"不肯应 search":      {edit: func(r map[string]any) { r["capabilities"] = map[string]any{"heartbeat": map[string]any{}} }},
		"行长上限低于下限":        {edit: func(r map[string]any) { r["limits"] = map[string]any{"maxLineBytes": 65535, "maxInFlightCalls": 16} }},
		"行长上限高于上限":        {edit: func(r map[string]any) { r["limits"] = map[string]any{"maxLineBytes": 67108865, "maxInFlightCalls": 16} }},
		"在途调用上限是 0":       {edit: func(r map[string]any) { r["limits"] = map[string]any{"maxLineBytes": 65536, "maxInFlightCalls": 0} }},
		"没套沙箱":            {edit: func(r map[string]any) { r["hostInfo"] = map[string]any{"sandbox": "none"} }},
		"没报套没套沙箱":         {edit: func(r map[string]any) { r["hostInfo"] = map[string]any{"name": "fake-host"} }},
		"没报沙箱但开发时放行":      {services: pluginHostServices{AllowUnsandboxed: true}, edit: func(r map[string]any) { delete(r, "hostInfo") }, ok: true},
		"不认识的沙箱名字照常握手":    {edit: func(r map[string]any) { r["hostInfo"] = map[string]any{"sandbox": "landlock"} }, ok: true},
		"沙箱复核没过":          {services: pluginHostServices{VerifyHost: func(pluginHostInfo) error { return errors.New("not sandboxed") }}},
		"应答不是对象":          {edit: func(r map[string]any) { clear(r) }},
		"行长上限取两头的边界":      {edit: func(r map[string]any) { r["limits"] = map[string]any{"maxLineBytes": 65536, "maxInFlightCalls": 1} }, ok: true},
		"行长上限取最大值":        {edit: func(r map[string]any) { r["limits"] = map[string]any{"maxLineBytes": 67108864, "maxInFlightCalls": 1} }, ok: true},
		"没套沙箱但开发时放行":      {services: pluginHostServices{AllowUnsandboxed: true}, edit: func(r map[string]any) { r["hostInfo"] = map[string]any{"sandbox": "none"} }, ok: true},
		"套了沙箱、不认识的字段照常握手": {edit: func(r map[string]any) { r["future"] = 1 }, ok: true},
	} {
		synctest.Test(t, func(t *testing.T) {
			p := newRPCPeer(t)
			c := newPluginRPCClient(p.transport, rpcTestManifest(t, nil), tc.services, pluginEngineLimits{})
			started := make(chan error, 1)
			go func() { started <- c.start("") }()
			hello := p.recvMethod("initialize")
			result := rpcHandshakeResult()
			if tc.edit != nil {
				tc.edit(result)
			}
			if tc.fail {
				p.fail(hello, rpcInvalidParams, map[string]any{"reason": "unsupportedProtocolVersion", "requested": "0.1", "supported": []any{"0.2"}})
			} else {
				p.reply(hello, result)
			}
			next := p.recv()
			if tc.ok {
				if next["method"] != "plugin/load" {
					t.Errorf("%s:该接着加载插件,引擎发的是 %v", name, next)
				}
				return
			}
			if next["method"] != "exit" || next["id"] != nil {
				t.Fatalf("%s:握手没成该发 exit 通知,引擎发的是 %v", name, next)
			}
			p.conn.closeWrite()
			var failed *pluginStartError
			if err := <-started; !errors.As(err, &failed) || failed.Stage != "initialize" || c.alive() || tc.fail != (failed.Detail == "error -32602") {
				t.Errorf("%s:start 该报握手失败(对面回错误时带着它的错误码),得到 %v", name, err)
			}
			if !p.closedByEngine() || p.transport.wasKilled() {
				t.Errorf("%s:对面自己退出之后引擎该正常关掉连接,不用杀", name)
			}
		})
	}
}

func mustJSON(v any) []byte {
	raw, _ := json.Marshal(v)
	return raw
}

// 握手或加载一直等不到应答就杀掉对面;对面连读都不读,写不进去等够了就杀;发了 exit 对面不退,等够了也杀。
func TestPluginRPCKillsAnUnresponsiveHost(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		c := newPluginRPCClient(p.transport, rpcTestManifest(t, nil), pluginHostServices{}, pluginEngineLimits{})
		start := time.Now()
		var failed *pluginStartError
		if err := c.start(""); !errors.As(err, &failed) || failed.Stage != "initialize" || time.Since(start) != 3*time.Second || !p.transport.wasKilled() {
			t.Errorf("对面不读:err=%v、等了 %s、杀没杀 %v", err, time.Since(start), p.transport.wasKilled())
		}
		<-c.closed
		c.writeLine([]byte("{}"))
		c.stop()
	})
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		c := newPluginRPCClient(p.transport, rpcTestManifest(t, nil), pluginHostServices{}, pluginEngineLimits{})
		started := make(chan error, 1)
		go func() { started <- c.start("") }()
		hello, _ := p.recvMethod("initialize")["params"].(map[string]any)
		if got := string(mustJSON(hello["limits"])); got != `{"maxInFlightHostRequests":64,"maxLineBytes":33554432,"maxResultBytes":8388608}` {
			t.Errorf("没另给上限时握手里声明的是默认值,得到 %s", got)
		}
		start := time.Now()
		if err := <-started; err == nil || time.Since(start) != 10*time.Second || !p.transport.wasKilled() {
			t.Errorf("握手没有应答:err=%v、等了 %s、杀没杀 %v", err, time.Since(start), p.transport.wasKilled())
		}
		<-c.closed
	})
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		c := newPluginRPCClient(p.transport, rpcTestManifest(t, nil), pluginHostServices{}, pluginEngineLimits{})
		started := make(chan error, 1)
		go func() { started <- c.start("") }()
		p.reply(p.recvMethod("initialize"), rpcHandshakeResult())
		p.recvMethod("plugin/load")
		start := time.Now()
		var failed *pluginStartError
		if err := <-started; !errors.As(err, &failed) || failed.Stage != "load" || time.Since(start) != 10*time.Second || !p.transport.wasKilled() {
			t.Errorf("加载没有应答:err=%v、等了 %s、杀没杀 %v", err, time.Since(start), p.transport.wasKilled())
		}
	})
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		c := p.startClient(rpcTestManifest(t, nil), pluginHostServices{}, pluginEngineLimits{}, nil)
		start := time.Now()
		stopped := make(chan struct{})
		go func() { c.stop(); close(stopped) }()
		p.recvMethod("shutdown")
		p.recvMethod("exit")
		<-stopped
		if got := time.Since(start); got != pluginShutdownWait+pluginExitWait || !p.transport.wasKilled() {
			t.Errorf("shutdown 不应、exit 不退:等了 %s(期望 %s),杀没杀 %v", got, pluginShutdownWait+pluginExitWait, p.transport.wasKilled())
		}
		c.stop()
	})
}

// 加载没成(插件报错、导出里没有 search、应答不合规):start 报加载失败,连接留着等调用方收尾;之后不调插件。
func TestPluginRPCLoadFailures(t *testing.T) {
	for name, answer := range map[string]func(p *rpcPeer, load map[string]any){
		"语法错": func(p *rpcPeer, load map[string]any) {
			p.fail(load, rpcPluginError, map[string]any{"code": "SYNTAX_ERROR"})
		},
		"没导出 search": func(p *rpcPeer, load map[string]any) {
			p.reply(load, map[string]any{"apiVersion": "0.1", "exports": map[string]any{"lyrics": []any{"getLyrics"}}})
		},
		"应答不是对象": func(p *rpcPeer, load map[string]any) { p.reply(load, "loaded") },
	} {
		synctest.Test(t, func(t *testing.T) {
			p := newRPCPeer(t)
			c := newPluginRPCClient(p.transport, rpcTestManifest(t, nil), pluginHostServices{}, pluginEngineLimits{})
			started := make(chan error, 1)
			go func() { started <- c.start("") }()
			p.reply(p.recvMethod("initialize"), rpcHandshakeResult())
			answer(p, p.recvMethod("plugin/load"))
			var failed *pluginStartError
			if err := <-started; !errors.As(err, &failed) || failed.Stage != "load" || (name == "语法错") != (failed.Code == "SYNTAX_ERROR") {
				t.Fatalf("%s:start 该报加载失败,得到 %v", name, err)
			}
			if _, fault := c.invoke(context.Background(), c.beginTask(time.Now().Add(time.Minute), false), "lyrics/search", twoStageTrack{}, map[string]any{}); fault == nil || fault.Status != taskPluginError {
				t.Errorf("%s:没加载好不该调插件,得到 %v", name, fault)
			}
			go c.stop()
			p.reply(p.recvMethod("shutdown"), nil)
			p.recvMethod("exit")
			p.conn.closeWrite()
			<-c.closed
		})
	}
}

// 行长上限:握手完成之前是 65536,之后是引擎声明的那个;超长行整行丢掉、回 lineTooLong,连接照常用。对面声明的上限
// 引擎也守:放不进去的请求不发,在本地按失败结掉。
func TestPluginRPCLineLimits(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		var logged []string
		services := pluginHostServices{Logf: func(format string, args ...any) { logged = append(logged, fmt.Sprintf(format, args...)) }}
		c := newPluginRPCClient(p.transport, rpcTestManifest(t, nil), services, pluginEngineLimits{MaxLineBytes: 70000})
		started := make(chan error, 1)
		go func() { started <- c.start("") }()
		hello := p.recvMethod("initialize")
		logLine := func(total int) string {
			prefix, suffix := `{"jsonrpc":"2.0","method":"host/log","params":{"level":"info","message":"`, `"}}`
			return prefix + strings.Repeat("a", total-len(prefix)-len(suffix)) + suffix
		}
		p.sendRaw(logLine(65536))
		p.sendRaw(logLine(65537))
		if code, data := rpcErrorOf(p.recv()); code != rpcInvalidRequest || data["reason"] != "lineTooLong" {
			t.Errorf("握手前 65537 字节的行该回 lineTooLong,得到 %d %v", code, data)
		}
		result := rpcHandshakeResult()
		result["limits"] = map[string]any{"maxLineBytes": 65536, "maxInFlightCalls": 4}
		p.reply(hello, result)
		p.reply(p.recvMethod("plugin/load"), map[string]any{"apiVersion": "0.1", "exports": map[string]any{"lyrics": []any{"search"}}})
		if err := <-started; err != nil {
			t.Fatal(err)
		}
		p.sendRaw(logLine(69999) + "\r")
		p.sendRaw(logLine(70002))
		if code, data := rpcErrorOf(p.recv()); code != rpcInvalidRequest || data["reason"] != "lineTooLong" {
			t.Errorf("握手后超过引擎声明的 70000 字节该回 lineTooLong,得到 %d %v", code, data)
		}
		if len(logged) != 2 {
			t.Errorf("没超长的两行日志该照收(握手前 65536 字节、握手后连行尾的回车一共 70000 字节),记了 %d 行", len(logged))
		}
		// 对面只收 65536 字节:查询太长的调用不发。
		task := c.beginTask(time.Now().Add(time.Minute), false)
		_, fault := c.invoke(context.Background(), task, "lyrics/search", twoStageTrack{}, map[string]any{"query": map[string]any{"title": strings.Repeat("t", 70000)}})
		if fault == nil || fault.Status != taskPluginError {
			t.Errorf("放不进对面行长上限的调用该在本地按失败结掉,得到 %v", fault)
		}
		done, request := p.searchAsync(c, context.Background(), task, twoStageTrack{})
		if rpcCallID(request) != "c2" {
			t.Errorf("没发出去的那次调用不占连接,下一次照常发;call.id 是 %s", rpcCallID(request))
		}
		p.reply(request, map[string]any{"items": []any{}})
		if fault := <-done; fault != nil {
			t.Errorf("照常的调用该成功:%v", fault)
		}
	})
}

// 调用的应答怎么换成结论:插件自己的错误码照同名的记,带上 retryAfter;后端报的超时是超时;别的错误码、不认识的
// 插件错误码、不合规的应答、超过结果上限的,都按后端出错记。
func TestPluginRPCCallOutcomes(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		c := p.startClient(rpcTestManifest(t, nil), pluginHostServices{}, pluginEngineLimits{MaxResultBytes: 200}, nil)
		task := c.beginTask(time.Now().Add(30*time.Second), false)
		for name, tc := range map[string]struct {
			answer func(request map[string]any)
			want   StageError
		}{
			"NOT_FOUND": {func(r map[string]any) { p.fail(r, rpcPluginError, map[string]any{"code": "NOT_FOUND"}) }, StageError{Status: taskNotFound}},
			"RATE_LIMITED": {func(r map[string]any) {
				p.fail(r, rpcPluginError, map[string]any{"code": "RATE_LIMITED", "retryAfter": 30})
			}, StageError{Status: taskRateLimited, RetryAfterSecs: 30}},
			"retryAfter 离谱的大": {func(r map[string]any) {
				p.fail(r, rpcPluginError, map[string]any{"code": "RATE_LIMITED", "retryAfter": 1e12})
			}, StageError{Status: taskRateLimited, RetryAfterSecs: 86400}},
			"retryAfter 不是数字": {func(r map[string]any) {
				p.fail(r, rpcPluginError, map[string]any{"code": "RATE_LIMITED", "retryAfter": "soon"})
			}, StageError{Status: taskRateLimited}},
			"AUTH_FAILED":  {func(r map[string]any) { p.fail(r, rpcPluginError, map[string]any{"code": "AUTH_FAILED"}) }, StageError{Status: taskAuthFailed}},
			"SCRIPT_ERROR": {func(r map[string]any) { p.fail(r, rpcPluginError, map[string]any{"code": "SCRIPT_ERROR"}) }, StageError{Status: taskPluginError}},
			"BAD_RESULT":   {func(r map[string]any) { p.fail(r, rpcPluginError, map[string]any{"code": "BAD_RESULT"}) }, StageError{Status: taskPluginError}},
			"不认识的插件错误码":    {func(r map[string]any) { p.fail(r, rpcPluginError, map[string]any{"code": "QUOTA_EXHAUSTED"}) }, StageError{Status: taskPluginError}},
			"-32000 没带代码":  {func(r map[string]any) { p.fail(r, rpcPluginError, nil) }, StageError{Status: taskPluginError}},
			"过了截止":         {func(r map[string]any) { p.fail(r, rpcDeadlineExceeded, nil) }, StageError{Status: taskTimeout}},
			"没取消却回已取消":     {func(r map[string]any) { p.fail(r, rpcCancelled, nil) }, StageError{Status: taskPluginError}},
			"资源超限":         {func(r map[string]any) { p.fail(r, rpcResourceExhausted, map[string]any{"limit": "jsTime"}) }, StageError{Status: taskPluginError}},
			"不认识的错误码":      {func(r map[string]any) { p.fail(r, -31999, nil) }, StageError{Status: taskPluginError}},
			"带别的码却写着 NOT_FOUND": {func(r map[string]any) {
				p.fail(r, rpcInternalError, map[string]any{"code": "NOT_FOUND"})
			}, StageError{Status: taskPluginError}},
			"error 不是对象": {func(r map[string]any) { p.send(map[string]any{"id": r["id"], "error": "boom"}) }, StageError{Status: taskPluginError}},
			"error 的 code 是小数": {func(r map[string]any) {
				p.send(map[string]any{"id": r["id"], "error": map[string]any{"code": -32000.5, "message": "x", "data": map[string]any{"code": "NOT_FOUND"}}})
			}, StageError{Status: taskPluginError}},
			"result 和 error 都有": {func(r map[string]any) {
				p.send(map[string]any{"id": r["id"], "result": map[string]any{"items": []any{}},
					"error": map[string]any{"code": -32000, "message": "x", "data": map[string]any{"code": "NOT_FOUND"}}})
			}, StageError{Status: taskPluginError}},
			"应答的 jsonrpc 不对": {func(r map[string]any) {
				p.sendRaw(fmt.Sprintf(`{"jsonrpc":"1.0","id":%v,"result":{"items":[]}}`, r["id"]))
			}, StageError{Status: taskPluginError}},
			"结果超过引擎声明的上限": {func(r map[string]any) { p.reply(r, map[string]any{"items": []any{strings.Repeat("x", 200)}}) }, StageError{Status: taskPluginError}},
		} {
			done, request := p.searchAsync(c, context.Background(), task, twoStageTrack{})
			tc.answer(request)
			fault := <-done
			if fault == nil || fault.Status != tc.want.Status || fault.RetryAfterSecs != tc.want.RetryAfterSecs {
				t.Errorf("%s:得到 %+v,期望 %+v", name, fault, tc.want)
			}
		}
		// 对不上任何在途请求的应答、id 不是整数的应答:丢掉,不应答,连接照常用。
		p.sendRaw(`{"jsonrpc":"2.0","id":999,"result":{}}`)
		p.sendRaw(`{"jsonrpc":"2.0","id":"1","result":{}}`)
		p.sendRaw(`{"jsonrpc":"2.0","id":1.5,"error":{"code":-32603,"message":"x"}}`)
		done, request := p.searchAsync(c, context.Background(), task, twoStageTrack{})
		call, _ := request["params"].(map[string]any)["call"].(map[string]any)
		if call["task"] != "t1" || call["timeoutMs"] != float64(30000) {
			t.Errorf("调用带的任务号和离截止还剩的毫秒数:%v", call)
		}
		p.reply(request, map[string]any{"items": []any{}})
		if fault := <-done; fault != nil {
			t.Errorf("照常的调用该成功:%v", fault)
		}
	})
}

// 排到这次调用时任务已经过了截止、或者任务已经被取消:不发调用。对面声明的在途调用上限引擎自己守着。
func TestPluginRPCRefusesCallsItShouldNotSend(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		c := p.startClient(rpcTestManifest(t, nil), pluginHostServices{}, pluginEngineLimits{}, func(r map[string]any) {
			r["limits"] = map[string]any{"maxLineBytes": 65536, "maxInFlightCalls": 1}
		})
		expired := c.beginTask(time.Now(), false)
		if _, fault := c.invoke(context.Background(), expired, "lyrics/search", twoStageTrack{}, map[string]any{}); fault == nil || fault.Status != taskTimeout {
			t.Errorf("过了截止的任务不发调用、按超时记,得到 %v", fault)
		}
		cancelled, cancel := context.WithCancel(context.Background())
		cancel()
		task := c.beginTask(time.Now().Add(time.Minute), false)
		if _, fault := c.invoke(cancelled, task, "lyrics/search", twoStageTrack{}, map[string]any{}); fault == nil || fault.Status != taskCancelled {
			t.Errorf("已经取消的任务不发调用,得到 %v", fault)
		}
		first, request := p.searchAsync(c, context.Background(), task, twoStageTrack{})
		if _, fault := c.invoke(context.Background(), task, "lyrics/search", twoStageTrack{}, map[string]any{}); fault == nil || fault.Status != taskPluginError {
			t.Errorf("对面只许 1 个在途调用,第二个不该发,得到 %v", fault)
		}
		p.reply(request, map[string]any{"items": []any{}})
		<-first
		if task2 := c.beginTask(time.Now().Add(time.Minute), true); task2.id != "t3" || !task2.background {
			t.Errorf("任务号逐个往后数,后台任务带着标记:%+v", task2)
		}
	})
}

// 对面的进程没了(读到头)时:在途的调用立刻按后端出错结束,它名下在途的网络请求被取消,之后不再往连接上写,
// 新的调用直接失败;不留下任何 goroutine(气泡退出时会查)。
func TestPluginRPCConnectionLostEndsEverythingInFlight(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		upstreamCancelled := make(chan error, 1)
		doer := &rpcStubDoer{do: func(ctx context.Context, _ *pluginHTTPRequest) (*pluginHTTPResponse, error) {
			<-ctx.Done()
			upstreamCancelled <- context.Cause(ctx)
			return nil, ctx.Err()
		}}
		c := p.startClient(rpcTestManifest(t, nil), pluginHostServices{HTTP: doer}, pluginEngineLimits{}, nil)
		task := c.beginTask(time.Now().Add(time.Minute), false)
		first, request := p.searchAsync(c, context.Background(), task, twoStageTrack{})
		second, _ := p.searchAsync(c, context.Background(), task, twoStageTrack{})
		p.send(map[string]any{"id": 1, "method": "host/fetch", "params": map[string]any{"call": rpcCallID(request), "request": map[string]any{"url": "https://lyrics.example/slow"}}})
		synctest.Wait()
		p.conn.closeWrite()
		for _, done := range []<-chan *StageError{first, second} {
			if fault := <-done; fault == nil || fault.Status != taskPluginError {
				t.Errorf("连接没了,在途的调用该按后端出错记,得到 %v", fault)
			}
		}
		if cause := <-upstreamCancelled; !errors.Is(cause, errPluginConnectionLost) {
			t.Errorf("在途的网络请求该因为连接没了被取消,原因是 %v", cause)
		}
		<-c.closed
		synctest.Wait()
		if !p.closedByEngine() || p.transport.wasKilled() || c.alive() {
			t.Error("连接没了之后引擎不该再写任何东西(包括那个被取消的请求的应答),也不用杀")
		}
		if _, fault := c.invoke(context.Background(), task, "lyrics/search", twoStageTrack{}, map[string]any{}); fault == nil || fault.Status != taskPluginError {
			t.Errorf("连接没了之后的调用直接失败,得到 %v", fault)
		}
		c.stop()
		c.kill()
	})
}

// 取消之后:对面交回的是已经算完的正常结果也收得下,调用照样算取消、不杀对面;对面在 1000 毫秒里答了就不杀。
// 取消一次已经应答过的调用什么都不发。
func TestPluginRPCCancelAcceptsLateResults(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		c := p.startClient(rpcTestManifest(t, nil), pluginHostServices{}, pluginEngineLimits{}, nil)
		task := c.beginTask(time.Now().Add(time.Minute), false)
		ctx, cancel := context.WithCancel(context.Background())
		done, request := p.searchAsync(c, ctx, task, twoStageTrack{})
		cancel()
		if fault := <-done; fault == nil || fault.Status != taskCancelled {
			t.Errorf("取消之后调用马上按取消结束,得到 %v", fault)
		}
		note := p.recvMethod("$/cancelRequest")
		if params, _ := note["params"].(map[string]any); params["id"] != request["id"] || params["reason"] != nil || note["id"] != nil {
			t.Errorf("取消通知该带那次请求的 id、不带 reason(不是截止引起的),得到 %v", note)
		}
		time.Sleep(pluginCancelKillWait - time.Millisecond)
		p.reply(request, map[string]any{"items": []any{map[string]any{"id": "1", "title": "late", "artist": "x"}}})
		time.Sleep(time.Second)
		if p.transport.wasKilled() || !c.alive() {
			t.Error("对面在时限里答了(哪怕是正常结果),不该杀")
		}
		// 已经应答过的调用再取消:什么都不发。
		ctx2, cancel2 := context.WithCancel(context.Background())
		done2, request2 := p.searchAsync(c, ctx2, task, twoStageTrack{})
		p.reply(request2, map[string]any{"items": []any{}})
		<-done2
		cancel2()
		// 截止引起的取消带 reason: deadline。
		ctx3, cancel3 := context.WithTimeout(context.Background(), 50*time.Millisecond)
		defer cancel3()
		done3, request3 := p.searchAsync(c, ctx3, task, twoStageTrack{})
		if fault := <-done3; fault == nil || fault.Status != taskTimeout {
			t.Errorf("到了截止按超时记,得到 %v", fault)
		}
		note = p.recvMethod("$/cancelRequest")
		if params, _ := note["params"].(map[string]any); params["id"] != request3["id"] || params["reason"] != "deadline" {
			t.Errorf("截止引起的取消该带 reason: deadline,得到 %v", note)
		}
		p.fail(request3, rpcDeadlineExceeded, nil)
		synctest.Wait()
	})
}

// plugin-host 发来的请求:id 可以是字符串或整数,应答原样带回;在途的 id 又被用了一次,后来的那个回 duplicateId、
// 先来的不受影响;host/* 之外的方法(包括引擎自己才发的那些)一律不认。
func TestPluginRPCHostRequestIDsAndMethods(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		release := make(chan struct{})
		doer := &rpcStubDoer{do: func(ctx context.Context, _ *pluginHTTPRequest) (*pluginHTTPResponse, error) {
			select {
			case <-release:
				return &pluginHTTPResponse{Status: 200, Body: []byte("ok")}, nil
			case <-ctx.Done():
				return nil, ctx.Err()
			}
		}}
		c := p.startClient(rpcTestManifest(t, nil), pluginHostServices{HTTP: doer}, pluginEngineLimits{}, nil)
		task := c.beginTask(time.Now().Add(time.Minute), false)
		done, request := p.searchAsync(c, context.Background(), task, twoStageTrack{})
		call := rpcCallID(request)
		fetch := map[string]any{"call": call, "request": map[string]any{"url": "https://lyrics.example/a"}}
		p.send(map[string]any{"id": "dup", "method": "host/fetch", "params": fetch})
		p.send(map[string]any{"id": "dup", "method": "host/storage.keys", "params": map[string]any{"call": call}})
		if msg := p.recv(); msg["id"] != "dup" {
			t.Errorf("重复的 id 该带着这个 id 回错误,得到 %v", msg)
		} else if code, data := rpcErrorOf(msg); code != rpcInvalidRequest || data["reason"] != "duplicateId" {
			t.Errorf("在途的 id 又用了一次该回 duplicateId,得到 %d %v", code, data)
		}
		// 字符串 "7" 和整数 7 是两个 id。
		p.send(map[string]any{"id": 7, "method": "host/storage.keys", "params": map[string]any{"call": call}})
		if msg := p.recv(); msg["id"] != float64(7) || msg["result"] == nil {
			t.Errorf("整数 id 的请求该原样带回 id,得到 %v", msg)
		}
		p.send(map[string]any{"id": "7", "method": "host/storage.keys", "params": map[string]any{"call": call}})
		if msg := p.recv(); msg["id"] != "7" || msg["result"] == nil {
			t.Errorf("字符串 id 的请求该原样带回 id,得到 %v", msg)
		}
		for _, method := range []string{"initialize", "plugin/load", "lyrics/search", "shutdown", "host/settings.get", "host/folder.read", "host/exec", "host/log", "$/heartbeat"} {
			if code, _ := rpcErrorOf(p.ask(method, map[string]any{"call": call})); code != rpcMethodNotFound {
				t.Errorf("plugin-host 发 %s 请求该回 -32601,得到 %d", method, code)
			}
		}
		for name, line := range map[string]string{
			"id 是布尔值":    `{"jsonrpc":"2.0","id":true,"method":"host/storage.keys","params":{"call":"c1"}}`,
			"id 是数组":     `{"jsonrpc":"2.0","id":[1],"method":"host/storage.keys","params":{"call":"c1"}}`,
			"id 带指数":     `{"jsonrpc":"2.0","id":1e3,"method":"host/storage.keys","params":{"call":"c1"}}`,
			"id 有前导零的写法": `{"jsonrpc":"2.0","id":1.0,"method":"host/storage.keys","params":{"call":"c1"}}`,
		} {
			p.sendRaw(line)
			if msg := p.recv(); msg["id"] != nil {
				t.Errorf("%s:应答的 id 该是 null,得到 %v", name, msg)
			} else if code, data := rpcErrorOf(msg); code != rpcInvalidRequest || data["reason"] != "badId" {
				t.Errorf("%s:该回 badId,得到 %d %v", name, code, data)
			}
		}
		// 取消通知的 id 对不上、不合规的,都忽略;对得上的那个被取消。
		p.send(map[string]any{"method": "$/cancelRequest", "params": map[string]any{"id": "nope"}})
		p.send(map[string]any{"method": "$/cancelRequest", "params": map[string]any{"id": 1.5}})
		p.send(map[string]any{"method": "$/cancelRequest", "params": map[string]any{}})
		p.send(map[string]any{"method": "$/cancelRequest", "params": map[string]any{"id": "dup", "reason": "aborted"}})
		if msg := p.recv(); msg["id"] != "dup" {
			t.Errorf("被取消的该是先来的那个请求,得到 %v", msg)
		} else if code, _ := rpcErrorOf(msg); code != rpcCancelled {
			t.Errorf("plugin-host 自己取消的请求回 -32800,得到 %d", code)
		}
		close(release)
		p.reply(request, map[string]any{"items": []any{}})
		<-done
	})
}

// host/* 请求的参数形状逐项核对,不对的回 -32602;call 对不上在途的调用回 unknownCall。
func TestPluginRPCHostRequestParams(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		doer := &rpcStubDoer{do: func(context.Context, *pluginHTTPRequest) (*pluginHTTPResponse, error) {
			return &pluginHTTPResponse{Status: 200, Body: []byte("ok")}, nil
		}}
		c := p.startClient(rpcTestManifest(t, map[string]any{"limits": map[string]any{"maxRequestsPerCall": 16}}), pluginHostServices{HTTP: doer}, pluginEngineLimits{}, nil)
		task := c.beginTask(time.Now().Add(time.Minute), false)
		done, request := p.searchAsync(c, context.Background(), task, twoStageTrack{})
		call := rpcCallID(request)
		url := "https://lyrics.example/a"
		for name, tc := range map[string]struct {
			method string
			params map[string]any
		}{
			"call 不是字符串":       {"host/storage.keys", map[string]any{"call": 1}},
			"call 缺了":          {"host/match", map[string]any{"items": []any{}}},
			"fetch 没有 request": {"host/fetch", map[string]any{"call": call}},
			"request 不是对象":     {"host/fetch", map[string]any{"call": call, "request": url}},
			"url 不是字符串":        {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": 7}}},
			"url 缺了":           {"host/fetch", map[string]any{"call": call, "request": map[string]any{"method": "GET"}}},
			"method 不是字符串":     {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": url, "method": 1}}},
			"method 带空格":       {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": url, "method": "GET /x"}}},
			"method 是空串":       {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": url, "method": ""}}},
			"headers 的值不是字符串":  {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": url, "headers": map[string]any{"X": 1}}}},
			"请求头的值带换行":         {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": url, "headers": map[string]any{"X": "a\r\nHost: evil"}}}},
			"请求头的名字带冒号":        {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": url, "headers": map[string]any{"X: y": "a"}}}},
			"请求头的名字是空的":        {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": url, "headers": map[string]any{"": "a"}}}},
			"body 的编码不认识":      {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": url, "body": map[string]any{"encoding": "hex", "data": "00"}}}},
			"body 的 base64 坏了": {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": url, "body": map[string]any{"encoding": "base64", "data": "!!"}}}},
			"responseType 不认识": {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": url, "responseType": "json"}}},
			"timeoutMs 是 0":    {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": url, "timeoutMs": 0}}},
			"timeoutMs 是小数":    {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": url, "timeoutMs": 1.5}}},
			"redirect 不认识":     {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": url, "redirect": "error"}}},
			"url 是相对地址":        {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": "/relative"}}},
			"url 是文件地址":        {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": "file:///etc/passwd"}}},
			"url 是别的协议":        {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": "ftp://lyrics.example/a"}}},
			"url 带账号":          {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": "https://u:p@lyrics.example/a"}}},
			"url 没有主机":         {"host/fetch", map[string]any{"call": call, "request": map[string]any{"url": "https:///a"}}},
			"match 的 items 缺了": {"host/match", map[string]any{"call": call}},
			"items 不是数组":       {"host/match", map[string]any{"call": call, "items": map[string]any{}}},
			"storage 的 key 缺了": {"host/storage.get", map[string]any{"call": call}},
			"key 是空串":          {"host/storage.delete", map[string]any{"call": call, "key": ""}},
			"key 超过 256 字节":    {"host/storage.set", map[string]any{"call": call, "key": strings.Repeat("k", 257), "value": 1}},
			"set 没有 value":     {"host/storage.set", map[string]any{"call": call, "key": "k"}},
			"ttlSecs 是 0":      {"host/storage.set", map[string]any{"call": call, "key": "k", "value": 1, "ttlSecs": 0}},
			"ttlSecs 是小数":      {"host/storage.set", map[string]any{"call": call, "key": "k", "value": 1, "ttlSecs": 1.5}},
			"ttlSecs 是字符串":     {"host/storage.set", map[string]any{"call": call, "key": "k", "value": 1, "ttlSecs": "60"}},
		} {
			msg := p.ask(tc.method, tc.params)
			if code, data := rpcErrorOf(msg); code != rpcInvalidParams || data["reason"] != nil {
				t.Errorf("%s:该回不带 reason 的 -32602,得到 %v", name, msg)
			}
		}
		for _, method := range pluginHostMethods {
			params := map[string]any{"call": "no-such-call", "key": "k", "value": 1, "items": []any{}, "request": map[string]any{"url": url}}
			if code, data := rpcErrorOf(p.ask(method, params)); code != rpcInvalidParams || data["reason"] != "unknownCall" {
				t.Errorf("%s 带着不在途的 call 该回 unknownCall,得到 %d %v", method, code, data)
			}
		}
		// 合规的边界:256 字节的键、值是 null、ttlSecs 是 null、不带 params 以外的东西。
		if msg := p.ask("host/storage.set", map[string]any{"call": call, "key": strings.Repeat("k", 256), "value": nil, "ttlSecs": nil}); msg["result"] == nil {
			t.Errorf("256 字节的键、null 的值该收得下:%v", msg)
		}
		if msg := p.ask("host/fetch", map[string]any{"call": call, "request": map[string]any{"url": url, "method": "post", "responseType": "text", "redirect": "follow", "timeoutMs": 99999,
			"body": map[string]any{"encoding": "base64", "data": "AAEC"}, "headers": map[string]any{"X-Fixture": "1"}}}); msg["result"] == nil {
			t.Errorf("各项都写了的合规请求该成功:%v", msg)
		}
		sent := doer.seen[len(doer.seen)-1]
		if sent.Method != "POST" || string(sent.Body) != "\x00\x01\x02" || sent.Header.Get("X-Fixture") != "1" || sent.Source != "plugin:org.example.rpc" || sent.Background ||
			sent.MaxBodyBytes != pluginDefaultMaxResponseBytes {
			t.Errorf("交给发请求那一步的:%+v", sent)
		}
		p.reply(request, map[string]any{"items": []any{}})
		<-done
	})
}

// host/match 的裁决就是适配器最后过闸用的 twoStageGate,对照的是开任务时给的那首歌;不合规的条目是 invalid。
func TestPluginHostMatchUsesTheAdapterGate(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		c := p.startClient(rpcTestManifest(t, nil), pluginHostServices{}, pluginEngineLimits{}, nil)
		local := twoStageTrack{Title: "Paper Lanterns", Artist: "Lyrimuse Test Band", Album: "Fixtures", DurationSecs: 200, Language: songLanguageCantonese}
		task := c.beginTask(time.Now().Add(time.Minute), false)
		done, request := p.searchAsync(c, context.Background(), task, local)
		items := []map[string]any{
			{"id": "1", "title": "Paper Lanterns", "artist": "Lyrimuse Test Band", "album": "Fixtures", "durationSecs": 200},
			{"title": "Paper Lanterns", "artist": "Lyrimuse Test Band"},
			{"title": "Another Song", "artist": "Lyrimuse Test Band"},
			{"title": "Paper Lanterns", "artist": "Someone Else", "album": "Elsewhere"},
			{"title": "Paper Lanterns (Live)", "artist": "Lyrimuse Test Band"},
			{"title": "Paper Lanterns", "artist": "Lyrimuse Test Band", "language": "zh-Hans"},
			{"title": "Paper Lanterns", "artist": "Lyrimuse Test Band", "language": "yue"},
			{"title": "Paper Lanterns", "artist": "Lyrimuse Test Band", "durationSecs": 230},
			{"title": "Paper Lanterns", "artist": "Lyrimuse Test Band", "durationSecs": "230", "album": 7, "language": 1},
			{"title": "Paper Lanterns"},
			{"title": "", "artist": "Lyrimuse Test Band"},
			{"title": 1, "artist": "Lyrimuse Test Band"},
		}
		wire := make([]any, 0, len(items)+2)
		for _, item := range items {
			wire = append(wire, item)
		}
		wire = append(wire, "not an object", nil)
		msg := p.ask("host/match", map[string]any{"call": rpcCallID(request), "items": wire})
		result, _ := msg["result"].(map[string]any)
		verdicts, _ := result["verdicts"].([]any)
		if len(verdicts) != len(wire) {
			t.Fatalf("裁决该按位置一条对一条,得到 %v", msg)
		}
		wantReasons := []string{"", "", "title", "artist", "version", "language", "", "duration", "", "invalid", "invalid", "invalid", "invalid", "invalid"}
		for i, raw := range verdicts {
			verdict, _ := raw.(map[string]any)
			reason, hasReason := verdict["reason"].(string)
			if verdict["accepted"] != (wantReasons[i] == "") || reason != wantReasons[i] || hasReason != (wantReasons[i] != "") {
				t.Errorf("第 %d 条 %v:裁决 %v,期望卡在 %q", i, wire[i], verdict, wantReasons[i])
			}
			if i < len(items) && wantReasons[i] != "invalid" {
				item, _ := pluginMatchItem(mustJSON(items[i]))
				if ok, why := twoStageGate(local, item); ok != (reason == "") || why != reason {
					t.Errorf("第 %d 条:host/match 说 %v,twoStageGate 说 %v %q", i, verdict, ok, why)
				}
			}
		}
		p.reply(request, map[string]any{"items": []any{}})
		<-done
	})
	// 源码契约:插件这几个文件里不直接碰那几道闸的原件;host/match 调的是 twoStageGate,对照的是这次调用登记的那首歌;
	// 那首歌是适配器开任务时给的同一份。
	for _, file := range []string{"pluginrpc.go", "pluginhostapi.go", "pluginfetch.go", "pluginlyrics.go", "pluginsource.go", "pluginstorage.go", "pluginmanifest.go"} {
		raw, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		src := string(raw)
		for _, primitive := range []string{"lyricTitleAccepted(", "lyricSourceArtistMatches(", "lyricRecordingTriangleMatchesGuarded(", "versionTagsMismatch(", "twoStageDurationTolerance", "twoStageMaxDurationDiffSecs"} {
			if strings.Contains(src, primitive) {
				t.Errorf("%s 里不该出现 %s:闸只有 twoStageGate 一个入口", file, primitive)
			}
		}
		if want := map[string]int{"pluginhostapi.go": 1}[file]; countCode(src, "twoStageGate(") != want {
			t.Errorf("%s 里调 twoStageGate 的次数该是 %d", file, want)
		}
	}
	hostAPI, _ := os.ReadFile("pluginhostapi.go")
	source, _ := os.ReadFile("pluginsource.go")
	adapter, _ := os.ReadFile("lyrictwostage.go")
	if !containsCode(string(hostAPI), "ok, reason = twoStageGate(hr.call.local, item)") ||
		countCode(string(source), "t.client.invoke(ctx, t.task, ") != 2 || countCode(string(source), ", t.local, map[string]any{") != 2 ||
		!containsCode(string(source), "return &pluginSourceTask{source: s, client: client, local: local,") ||
		!containsCode(string(adapter), "task, err := p.backend.BeginTask(ctx, local)") ||
		!containsCode(string(adapter), "round := p.runAttempt(ctx, task, local, &tq)") {
		t.Error("host/match 和适配器过闸要对照同一首歌:BeginTask 的 local 原样进每次调用,host/match 读调用上登记的那一份")
	}
}

// 日志通知:只写本机日志、标上是哪个插件;内容截到 4096 字节、控制字符转义;不认识的 level 按 info;每秒最多 20 条;
// 参数不合规的丢掉。心跳交给回调。两种通知都不应答。
func TestPluginRPCLogAndHeartbeat(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		var logged []string
		var beats []pluginHeartbeat
		c := p.startClient(rpcTestManifest(t, nil), pluginHostServices{
			Logf:        func(format string, args ...any) { logged = append(logged, fmt.Sprintf(format, args...)) },
			OnHeartbeat: func(b pluginHeartbeat) { beats = append(beats, b) },
		}, pluginEngineLimits{}, nil)
		log := func(params map[string]any) { p.send(map[string]any{"method": "host/log", "params": params}) }
		log(map[string]any{"level": "warn", "message": "line one\nline two\t\x1b[31m\"quoted\"", "call": "c9"})
		log(map[string]any{"level": "trace", "message": "future level"})
		log(map[string]any{"level": "error", "message": strings.Repeat("字", 2000)})
		log(map[string]any{"level": 7, "message": "bad level"})
		log(map[string]any{"level": "info"})
		log(map[string]any{"level": "info", "message": []any{"x"}})
		p.sendRaw(`{"jsonrpc":"2.0","method":"host/log","params":["info","positional"]}`)
		p.sendRaw(`{"jsonrpc":"2.0","method":"host/telemetry","params":{"x":1}}`)
		synctest.Wait()
		want := []string{
			`lyrics: plugin org.example.rpc [warn] line one\nline two\t\x1b[31m\"quoted\"`,
			`lyrics: plugin org.example.rpc [info] future level`,
			`lyrics: plugin org.example.rpc [error] ` + strings.Repeat("字", 1365),
		}
		if !slices.Equal(logged, want) {
			t.Errorf("记下的日志(共 %d 行)\n%.300q\n期望\n%.300q", len(logged), logged, want)
		}
		logged = nil
		for i := range 30 {
			log(map[string]any{"level": "info", "message": fmt.Sprint(i)})
		}
		synctest.Wait()
		if len(logged) != 20-3 {
			t.Errorf("同一秒里前面已经记了 3 条,再来 30 条只该再记 %d 条,记了 %d 条", 20-3, len(logged))
		}
		time.Sleep(time.Second)
		logged = nil
		for i := range 30 {
			log(map[string]any{"level": "info", "message": fmt.Sprint(i)})
		}
		synctest.Wait()
		if len(logged) != 20 {
			t.Errorf("下一秒重新计数,30 条该记 %d 条,记了 %d 条", 20, len(logged))
		}
		beat := func(params map[string]any) { p.send(map[string]any{"method": "$/heartbeat", "params": params}) }
		beat(map[string]any{"heapBytes": 18350080, "calls": []any{map[string]any{"id": "c1", "jsTimeMs": 12}, map[string]any{"id": "c2", "jsTimeMs": 0}}})
		beat(map[string]any{"heapBytes": 1, "calls": []any{}})
		beat(map[string]any{"heapBytes": "big", "calls": []any{}})
		beat(map[string]any{"heapBytes": 1, "calls": "none"})
		beat(map[string]any{"heapBytes": 1, "calls": []any{map[string]any{"id": "c1"}}})
		beat(map[string]any{"heapBytes": 1, "calls": []any{map[string]any{"jsTimeMs": 3}}})
		synctest.Wait()
		if len(beats) != 2 || beats[0].HeapBytes != 18350080 || beats[0].CallJSTimeMs["c1"] != 12 || len(beats[0].CallJSTimeMs) != 2 || len(beats[1].CallJSTimeMs) != 0 {
			t.Errorf("合规的两次心跳该交给回调,得到 %+v", beats)
		}
		// 通知永远不应答:下一条来的是 shutdown。
		go c.stop()
		p.reply(p.recvMethod("shutdown"), nil)
		p.recvMethod("exit")
		p.conn.closeWrite()
		<-c.closed
	})
	// 没给回调时两种通知都丢掉。
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		c := p.startClient(rpcTestManifest(t, nil), pluginHostServices{}, pluginEngineLimits{}, nil)
		p.send(map[string]any{"method": "host/log", "params": map[string]any{"level": "info", "message": "x"}})
		p.send(map[string]any{"method": "$/heartbeat", "params": map[string]any{"heapBytes": 1, "calls": []any{}}})
		synctest.Wait()
		if !c.alive() {
			t.Error("没给回调时通知照样收得下")
		}
	})
}

// readPluginLine:按行切,超过上限的行整行丢掉(不管它多长),读到头时最后一段没有换行收尾的内容照交。
func TestReadPluginLine(t *testing.T) {
	long := strings.Repeat("y", 200000)
	input := "short\n" + strings.Repeat("x", 100) + "\n" + strings.Repeat("x", 101) + "\n" + long + "\nafter\n\nlast"
	r := bufio.NewReaderSize(strings.NewReader(input), 64<<10)
	var got []string
	for {
		line, tooLong, err := readPluginLine(r, 100)
		switch {
		case tooLong:
			got = append(got, "<too long>")
		default:
			got = append(got, string(line))
		}
		if err != nil {
			break
		}
	}
	want := []string{"short", strings.Repeat("x", 100), "<too long>", "<too long>", "after", "", "last"}
	if !slices.Equal(got, want) {
		t.Errorf("切出来的行 %.80q\n期望 %.80q", got, want)
	}
}

// 调用应答之后,它名下还没答完的 host/* 请求不再有人要:取消掉,回已取消。
func TestPluginRPCCallResponseEndsItsHostRequests(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		cancelled := make(chan error, 1)
		doer := &rpcStubDoer{do: func(ctx context.Context, _ *pluginHTTPRequest) (*pluginHTTPResponse, error) {
			<-ctx.Done()
			cancelled <- context.Cause(ctx)
			return nil, ctx.Err()
		}}
		c := p.startClient(rpcTestManifest(t, nil), pluginHostServices{HTTP: doer}, pluginEngineLimits{}, nil)
		done, request := p.searchAsync(c, context.Background(), c.beginTask(time.Now().Add(time.Minute), false), twoStageTrack{})
		p.send(map[string]any{"id": "f1", "method": "host/fetch", "params": map[string]any{"call": rpcCallID(request), "request": map[string]any{"url": "https://lyrics.example/slow"}}})
		synctest.Wait()
		p.reply(request, map[string]any{"items": []any{}})
		if fault := <-done; fault != nil {
			t.Errorf("调用该照常成功:%v", fault)
		}
		if cause := <-cancelled; !errors.Is(cause, errPluginCallCancelled) {
			t.Errorf("调用应答之后,它名下在途的网络请求该被取消,原因是 %v", cause)
		}
		if msg := p.recv(); msg["id"] != "f1" {
			t.Errorf("那个请求该得到应答:%v", msg)
		} else if code, _ := rpcErrorOf(msg); code != rpcCancelled {
			t.Errorf("调用已经结束,它名下的请求回 -32800,得到 %d", code)
		}
	})
}

// 收尾期间:不再发新调用;在途调用名下新来的 host/* 请求回已取消;在途调用的任务这时被取消也不再发取消通知
// (shutdown 已经让对面结掉全部调用)。
func TestPluginRPCWhileStopping(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		c := p.startClient(rpcTestManifest(t, nil), pluginHostServices{}, pluginEngineLimits{}, nil)
		task := c.beginTask(time.Now().Add(time.Minute), false)
		ctx, cancel := context.WithCancel(context.Background())
		done, request := p.searchAsync(c, ctx, task, twoStageTrack{})
		other, otherRequest := p.searchAsync(c, context.Background(), task, twoStageTrack{})
		stopped := make(chan struct{})
		go func() { c.stop(); close(stopped) }()
		bye := p.recvMethod("shutdown")
		// 对面照协议把在途的调用回成已取消:引擎按取消记,不当成对面出错。
		p.fail(otherRequest, rpcCancelled, nil)
		if fault := <-other; fault == nil || fault.Status != taskCancelled {
			t.Errorf("收尾时对面结掉的在途调用按取消记,得到 %v", fault)
		}
		if _, fault := c.invoke(context.Background(), task, "lyrics/search", twoStageTrack{}, map[string]any{}); fault == nil || fault.Status != taskCancelled {
			t.Errorf("收尾期间不发新调用、按取消记,得到 %v", fault)
		}
		if code, _ := rpcErrorOf(p.ask("host/storage.keys", map[string]any{"call": rpcCallID(request)})); code != rpcCancelled {
			t.Errorf("收尾期间在途调用名下新来的请求回 -32800,得到 %d", code)
		}
		cancel()
		if fault := <-done; fault == nil || fault.Status != taskCancelled {
			t.Errorf("在途的调用按取消结束,得到 %v", fault)
		}
		synctest.Wait()
		p.reply(bye, nil)
		// 下一行必须是 exit:中间没有新的调用,也没有取消通知。
		p.recvMethod("exit")
		p.conn.closeWrite()
		<-stopped
	})
}

// 行长上限的边界:发给对面的一行正好等于它声明的上限照发,多 1 字节不发;应答也一样,放不进去的改回 -32802。
// 握手完成之前按 65536 守。
func TestPluginRPCPeerLineLimitBoundaries(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		const peerLimit = 70000
		p := newRPCPeer(t)
		var inFlight atomic.Int64
		c := newPluginRPCClient(p.transport, rpcTestManifest(t, nil), pluginHostServices{
			Storage: newPluginMemoryStorage(), OnCall: func(delta int) { inFlight.Add(int64(delta)) },
		}, pluginEngineLimits{})
		early := c.request("probe", map[string]any{"blob": strings.Repeat("x", pluginPreHandshakeMaxLineBytes)}, nil)
		<-early.done
		if !early.lost {
			t.Error("握手之前超过 65536 字节的请求不该发")
		}
		started := make(chan error, 1)
		go func() { started <- c.start("") }()
		// 下一行就是握手:前面那个超长的请求没有发出来。
		hello := p.recvMethod("initialize")
		result := rpcHandshakeResult()
		result["limits"] = map[string]any{"maxLineBytes": peerLimit, "maxInFlightCalls": 4}
		p.reply(hello, result)
		p.reply(p.recvMethod("plugin/load"), map[string]any{"apiVersion": "0.1", "exports": map[string]any{"lyrics": []any{"search"}}})
		if err := <-started; err != nil {
			t.Fatal(err)
		}
		task := c.beginTask(time.Now().Add(time.Minute), false)
		// search 发一次歌名 n 个字符的调用;发出去了就应答它,交回那一行的字节数,没发出去交 0。
		search := func(n int) (*StageError, int) {
			done := make(chan *StageError, 1)
			go func() {
				_, fault := c.invoke(context.Background(), task, "lyrics/search", twoStageTrack{}, map[string]any{"query": map[string]any{"title": strings.Repeat("t", n)}})
				done <- fault
			}()
			synctest.Wait()
			select {
			case fault := <-done:
				return fault, 0
			default:
			}
			request := p.recvMethod("lyrics/search")
			size := len(p.lastLine)
			p.reply(request, map[string]any{"items": []any{}})
			return <-done, size
		}
		_, base := search(100)
		fit := 100 + peerLimit - base
		if fault, size := search(fit); fault != nil || size != peerLimit {
			t.Errorf("正好 %d 字节的请求该照发:%v,发了 %d 字节", peerLimit, fault, size)
		}
		if fault, size := search(fit + 1); fault == nil || fault.Status != taskPluginError || size != 0 {
			t.Errorf("多 1 字节的请求不该发:%v,发了 %d 字节", fault, size)
		}
		if inFlight.Load() != 0 {
			t.Errorf("没发出去的调用不该留在在途计数里:%d", inFlight.Load())
		}

		done, request := p.searchAsync(c, context.Background(), task, twoStageTrack{})
		// stored 存一个 n 个字符的值再读回来,交回读的应答和那一行的字节数。
		stored := func(n int) (map[string]any, int) {
			p.send(map[string]any{"id": "s", "method": "host/storage.set", "params": map[string]any{"call": rpcCallID(request), "key": "v", "value": strings.Repeat("v", n)}})
			if msg := p.recv(); msg["result"] == nil {
				t.Fatalf("存不进去:%v", msg)
			}
			p.send(map[string]any{"id": "g", "method": "host/storage.get", "params": map[string]any{"call": rpcCallID(request), "key": "v"}})
			msg := p.recv()
			return msg, len(p.lastLine)
		}
		_, base = stored(100)
		fit = 100 + peerLimit - base
		if msg, size := stored(fit); msg["result"] == nil || size != peerLimit {
			t.Errorf("正好 %d 字节的应答该照发,发了 %d 字节", peerLimit, size)
		}
		if msg, _ := stored(fit + 1); msg["result"] != nil {
			t.Error("多 1 字节的应答不该发")
		} else if code, data := rpcErrorOf(msg); code != rpcResourceExhausted || data["limit"] != "lineBytes" {
			t.Errorf("放不进对面行长上限的应答改回 -32802 lineBytes,得到 %d %v", code, data)
		}
		p.reply(request, map[string]any{"items": []any{}})
		<-done
	})
}

// lingeringTransport:关掉之后写照样成功的连接,用来数连接没了之后引擎还写不写。
type lingeringTransport struct {
	*ppEngineTransport
	closed atomic.Bool
	late   atomic.Int32
}

func (t *lingeringTransport) Write(p []byte) (int, error) {
	if t.closed.Load() {
		t.late.Add(1)
		return len(p), nil
	}
	return t.ppEngineTransport.Write(p)
}

func (t *lingeringTransport) Close() error {
	t.closed.Store(true)
	return nil
}

// 连接没了之后引擎自己不再往上写,不靠连接报错来拦。
func TestPluginRPCWritesNothingAfterConnectionLost(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		transport := &lingeringTransport{ppEngineTransport: p.transport}
		c := newPluginRPCClient(transport, rpcTestManifest(t, nil), pluginHostServices{}, pluginEngineLimits{})
		started := make(chan error, 1)
		go func() { started <- c.start("") }()
		p.reply(p.recvMethod("initialize"), rpcHandshakeResult())
		p.reply(p.recvMethod("plugin/load"), map[string]any{"apiVersion": "0.1", "exports": map[string]any{"lyrics": []any{"search"}}})
		if err := <-started; err != nil {
			t.Fatal(err)
		}
		p.conn.closeWrite()
		<-c.closed
		c.notify("exit", nil)
		c.replyError(nil, newPluginWireError(rpcInternalError, "late"))
		c.stop()
		if n := transport.late.Load(); n != 0 || !transport.closed.Load() {
			t.Errorf("连接没了之后引擎又写了 %d 行", n)
		}
	})
}
