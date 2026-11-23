package pluginhost

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"math"
	"strconv"
	"sync"
	"time"
)

// 协议错误码(协议文档第 9.1 节)。
const (
	codeParseError        = -32700
	codeInvalidRequest    = -32600
	codeMethodNotFound    = -32601
	codeInvalidParams     = -32602
	codeInternalError     = -32603
	codePluginError       = -32000
	codeCancelled         = -32800
	codeDeadlineExceeded  = -32801
	codeResourceExhausted = -32802
	codeInvalidState      = -32806
)

// lineReader 按行读,行长不超过调用方给的上限:超长的行不攒进内存,读到它的换行为止整行丢掉。
type lineReader struct {
	r   *bufio.Reader
	buf []byte
}

func newLineReader(r io.Reader) *lineReader {
	return &lineReader{r: bufio.NewReaderSize(r, 64<<10)}
}

// next 读下一行(去掉行尾的换行和至多一个回车)。tooLong 为真时 line 是空的。
// 返回的切片下一次调用就会被改写。输入到头而最后一段没有换行时,那一段照样算一行,再下一次才返回 io.EOF。
func (lr *lineReader) next(limit int) (line []byte, tooLong bool, err error) {
	if cap(lr.buf) > 1<<20 {
		lr.buf = nil
	}
	lr.buf = lr.buf[:0]
	for {
		chunk, readErr := lr.r.ReadSlice('\n')
		if !tooLong {
			lr.buf = append(lr.buf, chunk...)
			// 多留两个字节的余量给行尾的回车和换行。
			if len(lr.buf) > limit+2 {
				tooLong = true
				lr.buf = lr.buf[:0]
			}
		}
		if errors.Is(readErr, bufio.ErrBufferFull) {
			continue
		}
		if readErr != nil && len(chunk) == 0 && len(lr.buf) == 0 && !tooLong {
			return nil, false, readErr
		}
		break
	}
	if tooLong {
		return nil, true, nil
	}
	line = bytes.TrimSuffix(lr.buf, []byte{'\n'})
	line = bytes.TrimSuffix(line, []byte{'\r'})
	if len(line) > limit {
		return nil, true, nil
	}
	return line, false, nil
}

// outbox 把要发的行排成队,由一个写线程逐行写出去:一行一次写完、行与行不穿插;
// 读线程和事件循环只往队里放,对端不读、管道满了也不会卡住它们。
type outbox struct {
	w io.Writer

	mu      sync.Mutex
	queue   [][]byte
	writing bool
	closed  bool
	wake    chan struct{}
	idle    chan struct{}
}

func newOutbox(w io.Writer) *outbox {
	o := &outbox{w: w, wake: make(chan struct{}, 1), idle: make(chan struct{}, 1)}
	go o.run()
	return o
}

// send 发一行(line 不含行尾换行,调用方保证里面没有换行)。
func (o *outbox) send(line []byte) {
	framed := make([]byte, 0, len(line)+1)
	framed = append(append(framed, line...), '\n')
	o.mu.Lock()
	if !o.closed {
		o.queue = append(o.queue, framed)
	}
	o.mu.Unlock()
	select {
	case o.wake <- struct{}{}:
	default:
	}
}

func (o *outbox) run() {
	for range o.wake {
		for {
			o.mu.Lock()
			if len(o.queue) == 0 {
				o.writing = false
				o.mu.Unlock()
				select {
				case o.idle <- struct{}{}:
				default:
				}
				break
			}
			batch := o.queue
			o.queue = nil
			o.writing = true
			o.mu.Unlock()
			for _, line := range batch {
				if _, err := o.w.Write(line); err != nil {
					o.mu.Lock()
					o.closed, o.queue = true, nil
					o.mu.Unlock()
					break
				}
			}
		}
	}
}

// flush 等队里的行都写出去,最多等 limit。进程退出前调:应答已经放进队里但写线程还没轮到时不丢。
func (o *outbox) flush(limit time.Duration) {
	deadline := time.NewTimer(limit)
	defer deadline.Stop()
	for {
		o.mu.Lock()
		drained := len(o.queue) == 0 && !o.writing
		o.mu.Unlock()
		if drained {
			return
		}
		select {
		case <-o.idle:
		case <-deadline.C:
			return
		}
	}
}

// rpcID 是请求的 id:raw 是线上的原样(应答时逐字带回),key 用来在在途表里配对(7 和 "7" 是两个 id)。
type rpcID struct {
	raw json.RawMessage
	key string
}

// parseID 认整数和字符串;null、小数、布尔、对象、数组都不合规。
func parseID(raw json.RawMessage) (rpcID, bool) {
	raw = bytes.TrimSpace(raw)
	if len(raw) == 0 {
		return rpcID{}, false
	}
	if raw[0] == '"' {
		var s string
		if json.Unmarshal(raw, &s) != nil {
			return rpcID{}, false
		}
		return rpcID{raw: raw, key: "s:" + s}, true
	}
	f, err := strconv.ParseFloat(string(raw), 64)
	if err != nil || f != math.Trunc(f) || math.Abs(f) > 1<<53 {
		return rpcID{}, false
	}
	return rpcID{raw: raw, key: "n:" + strconv.FormatFloat(f, 'f', 0, 64)}, true
}

var nullID = json.RawMessage("null")

type rpcError struct {
	Code    int            `json:"code"`
	Message string         `json:"message"`
	Data    map[string]any `json:"data,omitempty"`
}

func errorLine(id json.RawMessage, e rpcError) []byte {
	line, _ := json.Marshal(struct {
		JSONRPC string          `json:"jsonrpc"`
		ID      json.RawMessage `json:"id"`
		Error   rpcError        `json:"error"`
	}{"2.0", id, e})
	return line
}

// resultLine 拼一条成功应答;result 是已经序列化好的 JSON。
func resultLine(id json.RawMessage, result []byte) []byte {
	line := make([]byte, 0, len(id)+len(result)+40)
	line = append(line, `{"jsonrpc":"2.0","id":`...)
	line = append(line, id...)
	line = append(line, `,"result":`...)
	line = append(line, result...)
	return append(line, '}')
}

func notificationLine(method string, params any) []byte {
	line, _ := json.Marshal(struct {
		JSONRPC string `json:"jsonrpc"`
		Method  string `json:"method"`
		Params  any    `json:"params"`
	}{"2.0", method, params})
	return line
}

// hostRequestLine 拼一条发给引擎的请求。params 是脚本那一侧序列化好的 JSON 文本:这里压成一行再用,
// 不是合法的 JSON 返回 false,不许原样上线。
func hostRequestLine(id, method, params string) ([]byte, bool) {
	var compact bytes.Buffer
	if err := json.Compact(&compact, []byte(params)); err != nil {
		return nil, false
	}
	methodJSON, _ := json.Marshal(method)
	line := make([]byte, 0, compact.Len()+len(methodJSON)+len(id)+48)
	line = append(line, `{"jsonrpc":"2.0","id":`...)
	line = append(line, id...)
	line = append(line, `,"method":`...)
	line = append(line, methodJSON...)
	line = append(line, `,"params":`...)
	line = append(line, compact.Bytes()...)
	return append(line, '}'), true
}

// isJSONObject:raw 是不是一个 JSON 对象(null、数组、标量都不是)。
func isJSONObject(raw json.RawMessage) bool {
	raw = bytes.TrimSpace(raw)
	return len(raw) > 0 && raw[0] == '{'
}

func isBlank(line []byte) bool {
	return len(bytes.TrimLeft(line, " \t\r\n")) == 0
}

// truncateUTF8 把 s 截到不超过 max 字节,不切断一个字符。
func truncateUTF8(s string, max int) string {
	if len(s) <= max {
		return s
	}
	cut := max
	for cut > 0 && s[cut]&0xC0 == 0x80 {
		cut--
	}
	return s[:cut]
}
