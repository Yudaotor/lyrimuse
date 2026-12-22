package pluginhost

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/testbin"
)

// 测试里演引擎的那一头。同一套方法既能接进程内的 server(不套沙箱、上限可以给小值),也能接真的
// plugin-host 进程(套了沙箱、产品的上限)。

const testWait = 60 * time.Second

// endlessNativeCall 是一条脚本语句:在一个只有 length 的对象的 2^53-1 个下标里找一个不存在的值。它是一次原生调用,
// 不回解释器(Interrupt 打不断)、不占内存、自己结束不了,所以脚本一执行到它就确定卡在原生调用里,跟机器快慢无关。
const endlessNativeCall = `Array.prototype.indexOf.call({ length: 2 ** 53 - 1 }, 1);`

type syncBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *syncBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p)
}

func (b *syncBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.String()
}

type testHost struct {
	t *testing.T
	// server 只在进程内起的那种里有。
	server *server
	in     io.WriteCloser
	lines  chan []byte
	exited chan int
	stderr *syncBuffer
	nextID int
	pid    int
}

type message = map[string]any

func (h *testHost) pump(r io.Reader) {
	defer close(h.lines)
	br := bufio.NewReaderSize(r, 1<<20)
	for {
		line, err := br.ReadBytes('\n')
		if len(line) > 0 {
			h.lines <- bytes.TrimSuffix(line, []byte{'\n'})
		}
		if err != nil {
			return
		}
	}
}

// startInProcess 在测试进程里起一个 server。adjust 可以改上限和握手配置。
func startInProcess(t *testing.T, adjust func(*serverOptions)) *testHost {
	t.Helper()
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	h := &testHost{t: t, in: inW, lines: make(chan []byte, 256), exited: make(chan int, 1), stderr: &syncBuffer{}}
	opts := serverOptions{
		in: inR, out: outW, stderr: h.stderr,
		limits: productionLimits, config: parseHostConfig(""), sandbox: "none", version: "test",
		exit: func(code int) { h.exited <- code },
	}
	// 堆看门狗看的是整个进程的堆:进程内起的 server 默认不设内存上限,免得别的测试占的内存算到它头上。
	opts.limits.heapSoftBytes, opts.limits.heapHardBytes = 1<<40, 1<<40
	// 执行时间按墙钟计,默认给得远大于脚本实际用量:机器忙时的停顿不能把别的结局截成 jsTime。
	// 要看执行时间耗尽的用例加载完再用 setJSTimeBudget 收紧。见 09 章决策 521。
	opts.limits.jsTimePerCall = 10 * time.Second
	if adjust != nil {
		adjust(&opts)
	}
	s := newServer(opts)
	h.server = s
	go func() {
		s.serve()
		outW.Close()
	}()
	go h.pump(outR)
	t.Cleanup(func() {
		inW.Close()
		go func() {
			for range h.lines {
			}
		}()
	})
	return h
}

var (
	hostBinaryOnce sync.Once
	hostBinaryPath string
	hostBinaryErr  error
	hostBinaryDir  string
)

// hostBinary 把真的 plugin-host 编出来,一个测试进程只编一次;TestMain 负责删。
func hostBinary(t *testing.T) string {
	t.Helper()
	hostBinaryOnce.Do(func() {
		hostBinaryDir, hostBinaryErr = os.MkdirTemp("", fmt.Sprintf("lyrimuse-plugin-host-test-%d-", os.Getpid()))
		if hostBinaryErr == nil {
			hostBinaryPath, hostBinaryErr = testbin.Build(hostBinaryDir, "./cmd/plugin-host")
		}
	})
	if hostBinaryErr != nil {
		t.Fatal(hostBinaryErr)
	}
	return hostBinaryPath
}

func TestMain(m *testing.M) {
	code := m.Run()
	if hostBinaryDir != "" {
		os.RemoveAll(hostBinaryDir)
	}
	os.Exit(code)
}

// startProcess 起真的 plugin-host:只给三个管道、环境变量只有 env 里那几个。测试结束时进程还在就杀掉。
// wrap 非空时用它包一层(比如 sandbox-exec)。
func startProcess(t *testing.T, env []string, wrap ...string) *testHost {
	t.Helper()
	argv := append(append([]string{}, wrap...), hostBinary(t))
	cmd := exec.Command(argv[0], argv[1:]...)
	cmd.Env = env
	h := &testHost{t: t, lines: make(chan []byte, 256), exited: make(chan int, 1), stderr: &syncBuffer{}}
	cmd.Stderr = h.stderr
	stdin, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	h.in, h.pid = stdin, cmd.Process.Pid
	done := make(chan struct{})
	go func() {
		h.pump(stdout)
		cmd.Wait()
		h.exited <- cmd.ProcessState.ExitCode()
		close(done)
	}()
	t.Cleanup(func() {
		stdin.Close()
		select {
		case <-done:
		case <-time.After(3 * time.Second):
			cmd.Process.Kill()
			<-done
		}
	})
	return h
}

func (h *testHost) fatalf(format string, args ...any) {
	h.t.Helper()
	h.t.Fatalf("%s\nstderr: %s", fmt.Sprintf(format, args...), h.stderr.String())
}

func (h *testHost) raw(line string) {
	h.t.Helper()
	if _, err := io.WriteString(h.in, line+"\n"); err != nil {
		h.fatalf("write: %v", err)
	}
}

func (h *testHost) send(v any) {
	h.t.Helper()
	line, err := json.Marshal(v)
	if err != nil {
		h.t.Fatal(err)
	}
	h.raw(string(line))
}

// request 发一个请求,返回它的 id。
func (h *testHost) request(method string, params any) int {
	h.t.Helper()
	h.nextID++
	msg := message{"jsonrpc": "2.0", "id": h.nextID, "method": method}
	if params != nil {
		msg["params"] = params
	}
	h.send(msg)
	return h.nextID
}

func (h *testHost) notify(method string, params any) {
	h.t.Helper()
	msg := message{"jsonrpc": "2.0", "method": method}
	if params != nil {
		msg["params"] = params
	}
	h.send(msg)
}

// nextLine 取下一行;对端关了输出返回 false。
func (h *testHost) nextLine() ([]byte, bool) {
	h.t.Helper()
	select {
	case line, ok := <-h.lines:
		return line, ok
	case <-time.After(testWait):
		h.fatalf("no line from the host within %v", testWait)
		return nil, false
	}
}

// next 取下一条报文,心跳跳过。
func (h *testHost) next() message {
	h.t.Helper()
	for {
		line, ok := h.nextLine()
		if !ok {
			h.fatalf("the host closed its output while a message was expected")
		}
		var msg message
		if err := json.Unmarshal(line, &msg); err != nil {
			h.fatalf("not JSON: %s", line)
		}
		if msg["method"] == "$/heartbeat" {
			continue
		}
		return msg
	}
}

func idOf(msg message) int {
	f, _ := msg["id"].(float64)
	return int(f)
}

// response 取下一条报文,它必须是 id 这个请求的应答。
func (h *testHost) response(id int) message {
	h.t.Helper()
	msg := h.next()
	if _, isRequest := msg["method"]; isRequest || idOf(msg) != id {
		h.fatalf("expected the response to request %d, got %v", id, msg)
	}
	return msg
}

func (h *testHost) result(id int) any {
	h.t.Helper()
	msg := h.response(id)
	if _, failed := msg["error"]; failed {
		h.fatalf("request %d failed: %v", id, msg["error"])
	}
	return msg["result"]
}

type failure struct {
	code    int
	message string
	data    message
}

func (h *testHost) failure(id int) failure {
	h.t.Helper()
	msg := h.response(id)
	e, ok := msg["error"].(message)
	if !ok {
		h.fatalf("request %d should have failed, got %v", id, msg)
	}
	code, _ := e["code"].(float64)
	text, _ := e["message"].(string)
	data, _ := e["data"].(message)
	return failure{code: int(code), message: text, data: data}
}

// hostRequest 取下一条报文,它必须是 plugin-host 发来的 method 请求或通知。
func (h *testHost) hostRequest(method string) message {
	h.t.Helper()
	msg := h.next()
	if msg["method"] != method {
		h.fatalf("expected %s from the host, got %v", method, msg)
	}
	return msg
}

func paramsOf(msg message) message {
	p, _ := msg["params"].(message)
	return p
}

func (h *testHost) reply(request message, result any) {
	h.t.Helper()
	h.send(message{"jsonrpc": "2.0", "id": request["id"], "result": result})
}

func (h *testHost) replyError(request message, code int, text string, data message) {
	h.t.Helper()
	e := message{"code": code, "message": text}
	if data != nil {
		e["data"] = data
	}
	h.send(message{"jsonrpc": "2.0", "id": request["id"], "error": e})
}

func textResponse(status int, body string, headers ...[2]string) message {
	pairs := [][2]string{}
	pairs = append(pairs, headers...)
	return message{"status": status, "headers": pairs, "url": "https://lyrics.example/final", "redirected": false,
		"body": message{"encoding": "utf8", "data": body}}
}

func initializeParams() message {
	return message{
		"protocolVersion": "0.1",
		"engineInfo":      message{"name": "test-engine", "version": "9.9.9"},
		"capabilities":    message{"host": message{"fetch": message{}, "match": message{}, "storage": message{}, "log": message{}, "settings": message{}, "folder": message{}}, "lyrics": message{"wordFormats": []string{"timeline", "ttml", "lrc-a2"}}},
		"limits":          message{"maxLineBytes": 33554432, "maxResultBytes": 8388608, "maxInFlightHostRequests": 64},
	}
}

// handshake 握手;adjust 可以改引擎那头报的参数。返回握手的结果。
func (h *testHost) handshake(adjust func(params message)) message {
	h.t.Helper()
	params := initializeParams()
	if adjust != nil {
		adjust(params)
	}
	result, _ := h.result(h.request("initialize", params)).(message)
	return result
}

func loadParams(source string) message {
	return message{"manifest": message{"id": "org.example.test", "apiVersion": "0.1"}, "source": message{"mediaType": "text/javascript", "text": source}}
}

// load 握手之后加载一段脚本,必须成功。
func (h *testHost) load(source string) {
	h.t.Helper()
	h.result(h.request("plugin/load", loadParams(source)))
}

// ready 握手并加载。
func (h *testHost) ready(source string) {
	h.t.Helper()
	h.handshake(nil)
	h.load(source)
}

func queryFor(title string) message {
	return message{
		"title": title, "artist": "Lyrimuse Test Band", "album": "Fixtures", "durationSecs": 215,
		"cleanTitle": title, "primaryArtist": "Lyrimuse Test Band", "artists": []string{"Lyrimuse Test Band"},
		"search":  message{"title": title, "artist": "Lyrimuse Test Band"},
		"attempt": message{"index": 1, "count": 1, "variant": "primary"}, "uiLanguage": "en", "round": "playing",
	}
}

// search 发一次 lyrics/search(call.id 是 "c<请求 id>"),返回请求的 id。
func (h *testHost) search(title string) int {
	h.t.Helper()
	return h.searchWithin(title, 20000)
}

func (h *testHost) searchWithin(title string, timeoutMs int) int {
	h.t.Helper()
	id := h.nextID + 1
	return h.request("lyrics/search", message{
		"call":  message{"id": fmt.Sprintf("c%d", id), "task": fmt.Sprintf("t%d", id), "timeoutMs": timeoutMs},
		"query": queryFor(title),
	})
}

// value 取一次 search 的结果里第一条的 id 字段,并把它当 JSON 解开:下面的 valuePlugin 把脚本算出的值放在那里。
func (h *testHost) value(id int) any {
	h.t.Helper()
	result, _ := h.result(id).(message)
	items, _ := result["items"].([]any)
	if len(items) != 1 {
		h.fatalf("expected one item, got %v", result)
	}
	first, _ := items[0].(message)
	text, _ := first["id"].(string)
	var v any
	if err := json.Unmarshal([]byte(text), &v); err != nil {
		h.fatalf("item id is not JSON: %q", text)
	}
	return v
}

// valuePlugin 造一个插件:search 按 query.title 在 cases 里挑一段异步函数体执行,返回值转成 JSON 放进结果第一条的 id。
// 函数体里能用 q、ctx,还有跨调用留着的 state 对象。cases 的键是 title,值是函数体。
func valuePlugin(cases map[string]string) string {
	var b strings.Builder
	b.WriteString("const state = {};\nconst cases = {\n")
	for title, body := range cases {
		fmt.Fprintf(&b, "  %q: async (q, ctx) => {\n%s\n  },\n", title, body)
	}
	b.WriteString(`};
module.exports = { lyrics: {
  async search(q, ctx) {
    const value = await cases[q.title](q, ctx);
    return [{ id: JSON.stringify(value === undefined ? null : value), title: "t", artist: "" }];
  },
  async getLyrics(item, ctx) {
    return { plain: JSON.stringify({ item, query: ctx.query }) };
  },
} };
`)
	return b.String()
}

// evaluate 加载一个只有一种情形的 valuePlugin,调一次,脚本不发 host/* 请求,返回它算出的值。
func evaluate(t *testing.T, body string) any {
	t.Helper()
	h := startInProcess(t, nil)
	h.ready(valuePlugin(map[string]string{"x": body}))
	return h.value(h.search("x"))
}

func (h *testHost) waitExit() int {
	h.t.Helper()
	select {
	case code := <-h.exited:
		return code
	case <-time.After(testWait):
		h.fatalf("the host did not exit within %v", testWait)
		return -1
	}
}

// nextLineAfterSync 发一个不认识的方法,返回接下来的第一行原文(心跳不跳过):没有别的话要说时它就是那条 -32601。
func (h *testHost) nextLineAfterSync() (string, bool) {
	h.t.Helper()
	h.request("test/sync", nil)
	line, ok := h.nextLine()
	return string(line), ok
}

// onLoop 在事件循环里跑 f 并等它跑完。在它之前开始的那一段脚本这时已经结束、记完账。
func (h *testHost) onLoop(f func()) {
	h.t.Helper()
	done := make(chan struct{})
	h.server.loop.post(func() {
		f()
		close(done)
	})
	select {
	case <-done:
	case <-time.After(testWait):
		h.fatalf("the event loop did not answer within %v", testWait)
	}
}

// setJSTimeBudget 改执行时间上限,从下一段脚本起生效。
func (h *testHost) setJSTimeBudget(d time.Duration) {
	h.t.Helper()
	h.onLoop(func() { h.server.lim.jsTimePerCall = d })
}

// pendingTimers 在事件循环里数还挂着的脚本定时器。调用留下的定时器由应答发出之后才投递的任务清掉:
// 先等应答那一段脚本结束(那时任务已经投进去),再排在它后面数。
func (h *testHost) pendingTimers() (n int) {
	h.t.Helper()
	h.onLoop(func() {})
	h.onLoop(func() { n = len(h.server.js.timers) })
	return n
}

// sync 发一个不认识的方法并等它的 -32601:确认在这之前 plugin-host 没有别的话要说,不用等一段时间来证明「没发」。
func (h *testHost) sync() {
	h.t.Helper()
	id := h.request("test/sync", nil)
	if f := h.failure(id); f.code != codeMethodNotFound {
		h.fatalf("sync: %+v", f)
	}
}
