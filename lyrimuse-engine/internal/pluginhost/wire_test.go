package pluginhost

import (
	"bytes"
	"encoding/json"
	"io"
	"strings"
	"testing"
	"time"
)

func TestLineReaderDropsOverlongLinesWithoutBufferingThem(t *testing.T) {
	t.Parallel()
	long := strings.Repeat("x", 300000)
	input := "short\r\n" + long + "\n" + strings.Repeat("y", 10) + "\n" + strings.Repeat("z", 11) + "\n" + strings.Repeat("w", 10) + "\r\n\n" + "tail without newline"
	lr := newLineReader(strings.NewReader(input))
	type got struct {
		line    string
		tooLong bool
	}
	var lines []got
	for {
		line, tooLong, err := lr.next(10)
		if err != nil {
			if err != io.EOF {
				t.Fatal(err)
			}
			break
		}
		lines = append(lines, got{string(line), tooLong})
		if cap(lr.buf) > 70000 {
			t.Fatalf("the reader kept %d bytes for a line over the limit", cap(lr.buf))
		}
	}
	want := []got{{"short", false}, {"", true}, {"yyyyyyyyyy", false}, {"", true}, {"wwwwwwwwww", false}, {"", false}, {"", true}}
	if len(lines) != len(want) {
		t.Fatalf("got %d lines: %v", len(lines), lines)
	}
	for i := range want {
		if lines[i] != want[i] {
			t.Errorf("line %d: got %v, want %v", i, lines[i], want[i])
		}
	}
	// 上限放宽之后,最后一段没有换行的输入照样算一行,再下一次才是 EOF。
	lr = newLineReader(strings.NewReader("a\nlast"))
	for _, wantLine := range []string{"a", "last"} {
		line, tooLong, err := lr.next(100)
		if err != nil || tooLong || string(line) != wantLine {
			t.Fatalf("got %q %v %v, want %q", line, tooLong, err, wantLine)
		}
	}
	if _, _, err := lr.next(100); err != io.EOF {
		t.Fatalf("got %v, want EOF", err)
	}
}

func TestParseIDAcceptsIntegersAndStringsOnly(t *testing.T) {
	t.Parallel()
	for raw, wantKey := range map[string]string{
		`7`: "n:7", ` 7 `: "n:7", `-3`: "n:-3", `0`: "n:0", `1.0`: "n:1", `1e2`: "n:100", `"7"`: "s:7", `""`: "s:", `"a\"b"`: `s:a"b`,
	} {
		id, ok := parseID(json.RawMessage(raw))
		if !ok || id.key != wantKey || string(id.raw) != strings.TrimSpace(raw) {
			t.Errorf("parseID(%s) = %+v %v, want key %q", raw, id, ok, wantKey)
		}
	}
	for _, raw := range []string{``, `null`, `1.5`, `true`, `{}`, `[]`, `[1]`, `1e400`, `9007199254740994`} {
		if id, ok := parseID(json.RawMessage(raw)); ok {
			t.Errorf("parseID(%s) accepted it as %+v", raw, id)
		}
	}
}

func TestHostRequestLineIsOneLineOfValidJSON(t *testing.T) {
	t.Parallel()
	line, ok := hostRequestLine("7", "host/fetch", "{\"call\":\"c1\",\n  \"request\": {\"url\": \"https://lyrics.example/a b\"}}")
	if want := `{"jsonrpc":"2.0","id":7,"method":"host/fetch","params":{"call":"c1","request":{"url":"https://lyrics.example/a b"}}}`; !ok || string(line) != want {
		t.Fatalf("got %s %v", line, ok)
	}
	for _, bad := range []string{``, `{"call":`, "{}\n{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":null}", `undefined`} {
		if line, ok := hostRequestLine("7", "host/fetch", bad); ok {
			t.Errorf("params %q went on the wire as %s", bad, line)
		}
	}
}

func TestTruncateUTF8NeverSplitsACharacter(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		in   string
		max  int
		want string
	}{{"abc", 5, "abc"}, {"abc", 2, "ab"}, {"aé", 2, "a"}, {"纸灯笼", 4, "纸"}, {"😀", 3, ""}, {"", 0, ""}} {
		if got := truncateUTF8(tc.in, tc.max); got != tc.want {
			t.Errorf("truncateUTF8(%q, %d) = %q, want %q", tc.in, tc.max, got, tc.want)
		}
	}
}

type slowWriter struct {
	release chan struct{}
	out     bytes.Buffer
}

func (w *slowWriter) Write(p []byte) (int, error) {
	<-w.release
	return w.out.Write(p)
}

func TestOutboxNeverBlocksSendersAndKeepsOrder(t *testing.T) {
	t.Parallel()
	w := &slowWriter{release: make(chan struct{})}
	o := newOutbox(w)
	// 对端不读(写卡住)时 send 照样立刻返回。
	for _, line := range []string{"one", "two", "three"} {
		o.send([]byte(line))
	}
	o.flush(time.Millisecond)
	close(w.release)
	o.flush(testWait)
	if got := w.out.String(); got != "one\ntwo\nthree\n" {
		t.Fatalf("wrote %q", got)
	}
}

func TestMalformedLinesGetTheDocumentedAnswers(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.handshake(nil)
	expect := func(line string, wantID any, wantCode int, wantReason string) {
		t.Helper()
		h.raw(line)
		msg := h.next()
		e, _ := msg["error"].(message)
		code, _ := e["code"].(float64)
		reason := ""
		if data, ok := e["data"].(message); ok {
			reason, _ = data["reason"].(string)
		}
		if int(code) != wantCode || reason != wantReason || msg["id"] != wantID {
			t.Fatalf("%s\n  got %v, want id %v code %d reason %q", line, msg, wantID, wantCode, wantReason)
		}
	}
	expect("\xff\xfe", nil, codeParseError, "")
	expect("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"no/such\xff\"}", nil, codeParseError, "")
	expect(`{"jsonrpc":"2.0","id":1,`, nil, codeParseError, "")
	expect(`[{"jsonrpc":"2.0","id":1,"method":"shutdown"}]`, nil, codeInvalidRequest, "batchUnsupported")
	expect(`42`, nil, codeInvalidRequest, "notAnObject")
	expect(`"shutdown"`, nil, codeInvalidRequest, "notAnObject")
	expect(`{"jsonrpc":"2.0","id":1}`, nil, codeInvalidRequest, "notAMessage")
	expect(`{"jsonrpc":"2.0","id":1,"method":7}`, nil, codeInvalidRequest, "badMethod")
	expect(`{"jsonrpc":"2.0","id":null,"method":"shutdown"}`, nil, codeInvalidRequest, "badId")
	expect(`{"jsonrpc":"2.0","id":1.5,"method":"shutdown"}`, nil, codeInvalidRequest, "badId")
	expect(`{"jsonrpc":"2.0","id":{},"method":"shutdown"}`, nil, codeInvalidRequest, "badId")
	expect(`{"id":31,"method":"shutdown"}`, 31.0, codeInvalidRequest, "badVersion")
	expect(`{"jsonrpc":"1.0","id":"x","method":"shutdown"}`, "x", codeInvalidRequest, "badVersion")
	expect(`{"jsonrpc":2.0,"method":"exit"}`, nil, codeInvalidRequest, "badVersion")
	expect(`{"jsonrpc":"2.0","id":32,"method":"shutdown","params":[]}`, 32.0, codeInvalidParams, "paramsNotObject")
	expect(`{"jsonrpc":"2.0","id":33,"method":"shutdown","params":null}`, 33.0, codeInvalidParams, "paramsNotObject")
	expect(`{"jsonrpc":"2.0","id":34,"method":"exit"}`, 34.0, codeMethodNotFound, "")
	expect(`{"jsonrpc":"2.0","id":35,"method":"$/cancelRequest","params":{"id":1}}`, 35.0, codeMethodNotFound, "")
	expect(`{"jsonrpc":"2.0","id":36,"method":"host/fetch","params":{}}`, 36.0, codeMethodNotFound, "")
	expect(strings.Repeat(" ", defaultMaxLineBytes+1), nil, codeInvalidRequest, "lineTooLong")
	// 不应答的:空行、只有空白的行、通知(不认识的、参数不合规的)、应答(对不上的、id 为 null 的、两样都有的)。
	for _, line := range []string{
		``, ` 	 `, "\r",
		`{"jsonrpc":"2.0","method":"no/such"}`,
		`{"jsonrpc":"2.0","method":"$/cancelRequest","params":[1]}`,
		`{"jsonrpc":"2.0","method":"exit","params":7}`,
		`{"jsonrpc":"2.0","id":99,"result":{}}`,
		`{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"parse error"}}`,
		`{"jsonrpc":"2.0","id":98,"result":{},"error":{"code":1,"message":"both"}}`,
		`{"id":97,"result":{}}`,
	} {
		h.raw(line)
	}
	h.sync()
	// 行尾多一个回车照常处理。
	h.raw(`{"jsonrpc":"2.0","id":40,"method":"shutdown"}` + "\r")
	wantValue(t, h.result(40), any(nil))
}

func TestLineLimitIsFixedBeforeTheHandshakeAndConfiguredAfter(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, func(o *serverOptions) { o.config = parseHostConfig(`{"maxLineBytes": 100000}`) })
	padded := func(id, size int) string {
		line := `{"jsonrpc":"2.0","id":` + string(rune('0'+id)) + `,"method":"no/such","params":{"pad":"`
		return line + strings.Repeat("x", size-len(line)-3) + `"}}`
	}
	tooLong := func(line string) {
		t.Helper()
		h.raw(line)
		msg := h.next()
		if e, _ := msg["error"].(message); msg["id"] != nil || e["data"].(message)["reason"] != "lineTooLong" {
			t.Fatalf("a line of %d bytes: got %v", len(line), msg)
		}
	}
	accepted := func(line string, id int) {
		t.Helper()
		h.raw(line)
		if f := h.failure(id); f.code == codeInvalidRequest {
			t.Fatalf("a line of %d bytes was rejected: %+v", len(line), f)
		}
	}
	accepted(padded(1, preHandshakeMaxLineBytes), 1)
	tooLong(padded(2, preHandshakeMaxLineBytes+1))
	h.handshake(nil)
	accepted(padded(3, 100000), 3)
	tooLong(padded(4, 100001))
}
