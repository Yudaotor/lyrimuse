package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	neturl "net/url"
	"os"
	"regexp"
	"slices"
	"sync/atomic"
	"time"
)

// ---- Last.fm 错误归类:「key 被拒」和「授权失效」分开 ----
//
// key 被拒:Last.fm 不收这把 key,重新连接用的还是它,没用。scrobble 那组方法(track.scrobble / updateNowPlaying /
// removeNowPlaying、auth.getToken / getSession)对所有已有的 key 免 Pro,其余方法要 key 的所有者订 Last.fm Pro,
// 所以只读请求被拒和写入被拒分两条线记(见下面「状态文件归谁」)。授权失效(session key 被撤销)则是重新连接就好。
// 两者给用户的出路不同,状态文件带上归类结果(reason),App 按它出文案。
// 判据和 App 侧 LastfmErrorClassifier(LyrimuseCore)逐条一致,改一边必须同步改另一边(契约测试见 lastfmkey_test.go)。
// 背景与取舍见 12 章决策 100。

type lastfmErrClass int

const (
	lastfmErrOther lastfmErrClass = iota
	// lastfmErrSessionInvalid:4 / 9,重新连接能恢复。4 要两击坐实(shouldDisable)。
	lastfmErrSessionInvalid
	// lastfmErrKeyRejected:10 / 26 / 33、message 提到 Pro / 订阅、或认不出的 403。重新连接用的还是同一把 key,没用。
	lastfmErrKeyRejected
)

// lastfmKnownErrorCodes:Last.fm 官方错误表(https://www.last.fm/api/errorcodes)列出的码,1 和 19 写着不存在、表里没有 28。
// 403 带着这之外的码(或者干脆没有码)算「认不出的 403」。14(token 还没授权)实测就配 403,漏了会被报成要 Pro(12 章决策 100)。
var lastfmKnownErrorCodes = []int{2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 20, 21, 22, 23, 24, 25, 26, 27, 29}

// lastfmKeyRejectedCodes:不看 message、不看 HTTP 状态就算 key 被拒的码。10 无效 key、26 被停用;33 是 Pro 规则生效后
// 只读接口的拒绝形态(403 + 33,「Pro Required - The owner of this API key must have an active Pro subscription …」),
// 不在官方错误表里(12 章决策 112)。
var lastfmKeyRejectedCodes = []int{10, 26, 33}

// lastfmProMessagePattern:message 里提到 Pro 或订阅就算 key 被拒,不管带的是哪个码。
const lastfmProMessagePattern = `(?i)\bpro\b|subscri`

var lastfmProMessageRe = regexp.MustCompile(lastfmProMessagePattern)

// classifyLastfmError 按 HTTP 状态、error 码、message 归类。顺序:message 提到 Pro → lastfmKeyRejectedCodes → 4 / 9 → 认不出的 403。
func classifyLastfmError(status, code int, message string) lastfmErrClass {
	if lastfmProMessageRe.MatchString(message) {
		return lastfmErrKeyRejected
	}
	if slices.Contains(lastfmKeyRejectedCodes, code) {
		return lastfmErrKeyRejected
	}
	switch code {
	case 4, 9:
		return lastfmErrSessionInvalid
	}
	if status == http.StatusForbidden && !lastfmKnownErrorCode(code) {
		return lastfmErrKeyRejected
	}
	return lastfmErrOther
}

func lastfmKnownErrorCode(code int) bool {
	for _, c := range lastfmKnownErrorCodes {
		if c == code {
			return true
		}
	}
	return false
}

// lastfmResponseError 把一次应答里的错误转成 error:有 error 码的一律是 *lastfmAPIError(带 HTTP 状态);没有码、
// 状态不是 200 时,归得进「key 被拒」的也是 *lastfmAPIError(Code 0,message 是应答体摘要),其余是普通错误。
// 200 且没有码返回 nil。写入、读取、回填三条路径共用,别各判一套。
func lastfmResponseError(method string, status, code int, message, contentType string, body []byte) error {
	if code != 0 {
		return &lastfmAPIError{Code: code, Message: message, Method: method, Status: status}
	}
	if status == http.StatusOK {
		return nil
	}
	summary := httpErrorBody(contentType, body)
	if classifyLastfmError(status, 0, summary) == lastfmErrKeyRejected {
		return &lastfmAPIError{Message: summary, Method: method, Status: status}
	}
	return fmt.Errorf("lastfm %s: status %d: %s", method, status, summary)
}

// ---- 状态文件归谁 ----
//
// lyrimuse-lastfm-status.json 只报写入这条线:写入器熔断时写(writeLastfmMirrorStatus,任何凭据错误),写入成功撤,
// 熔断由写入器自己的探测(reviveIfKeyAccepted)解除。只读请求被拒只记进这把 key 的结论(lyrimuse-lastfm-keys.json,
// noteLastfmKeyRejected),不写这个文件:统计类接口要 Pro 而 scrobble 免 Pro,读被拒不等于打卡停了。
// 旧版读取路径写的那份(by 是 read,或者没有 by)启动时撤掉(clearLegacyLastfmReadStatus)。写入器没开(镜像关着)时
// 没有谁会再写成功,写入器留下的那份由读取成功撤。见 12 章决策 110。

const (
	lastfmStatusNone int32 = iota
	lastfmStatusByWriter
)

var lastfmStatusOwner atomic.Int32

// lastfmStaleStatusChecked:镜像写入关着时,本进程查过上次运行留下的状态文件没有(只查一次)。
var lastfmStaleStatusChecked atomic.Bool

// lastfmKeyRejectedAt:本进程最近一次落盘的 key 被拒用的 at(Unix 秒,0 = 没有)。写入器熔断、探测解除后又被拒时沿用它,
// 不换新的 at:App 按 at 判要不要再弹通知。写入成功一次才忘掉,之后再被拒是新的一次。
var lastfmKeyRejectedAt atomic.Int64

// lastfmReadKeyRejected:只读请求最近一次的结论是 key 被拒、又没有另一把可换。只用来让同一段被拒只记一条日志。
var lastfmReadKeyRejected atomic.Bool

// lastfmStatusClock:状态文件 at 取的时刻,测试换成可控的钟。
var lastfmStatusClock = time.Now

// lastfmWriterOff:镜像写入关着,写入器留下的状态文件不会再等到写入成功。
func lastfmWriterOff() bool { return !features().LastfmMirrorScrobble }

// noteLastfmKeyRejected:只读请求用 key 撞上 key 被拒,记进这把 key 的结论:lastfmReadKey 据此换 key,App 据此在统计类功能处
// 说明要 Pro。不写状态文件,写入照常。只读请求没有另一把可换时,同一段被拒只记一条日志。
func noteLastfmKeyRejected(key string, apiErr *lastfmAPIError) {
	if apiErr == nil || apiErr.class() != lastfmErrKeyRejected {
		return
	}
	noteLastfmKeyVerdict(key, true, apiErr)
	if lastfmKeyHasFallback(key) {
		return
	}
	if lastfmReadKeyRejected.CompareAndSwap(false, true) {
		warnf("lastfm: API key rejected on read requests (http %d, error %d): %s - stats need the key owner to subscribe to Last.fm Pro, scrobbling is not affected",
			apiErr.Status, apiErr.Code, apiErr.Message)
	}
}

// noteLastfmReadOK:只读请求用 key 成功,记进这把 key 的结论。镜像写入关着时顺带撤写入器留下的状态文件:本进程写的随时撤,
// 上次运行留下的只查一次。
func noteLastfmReadOK(key string) {
	noteLastfmKeyVerdict(key, false, nil)
	lastfmReadKeyRejected.Store(false)
	if !lastfmWriterOff() {
		return
	}
	if lastfmStatusOwner.CompareAndSwap(lastfmStatusByWriter, lastfmStatusNone) {
		removeLastfmStatusFile()
		return
	}
	if lastfmStatusPath == "" || !lastfmStaleStatusChecked.CompareAndSwap(false, true) {
		return
	}
	if _, ok := readLastfmStatusFile(); ok && lastfmStatusOwner.Load() == lastfmStatusNone {
		removeLastfmStatusFile()
	}
}

// clearLegacyLastfmReadStatus:启动时撤掉老版本引擎读取路径写的 key 被拒(by 是 read,或者没有 by)。状态文件只由写入器写,
// 留着那份界面会一直说打卡停了。
func clearLegacyLastfmReadStatus() {
	if lastfmStatusPath == "" {
		return
	}
	st, ok := readLastfmStatusFile()
	if !ok || st.Reason != lastfmReasonKeyRejected || st.By == lastfmStatusByWriterTag {
		return
	}
	removeLastfmStatusFile()
}

// noteLastfmWriteOK:写入成功,key 和授权都没问题:撤状态文件,忘掉上一次被拒的 at。
func noteLastfmWriteOK() {
	lastfmKeyRejectedAt.Store(0)
	if lastfmStatusOwner.Swap(lastfmStatusNone) != lastfmStatusNone {
		removeLastfmStatusFile()
	}
}

func removeLastfmStatusFile() {
	if lastfmStatusPath == "" {
		return
	}
	if err := os.Remove(lastfmStatusPath); err != nil && !os.IsNotExist(err) {
		slog.Warn("lastfm: remove status file failed", "err", err)
	}
}

const (
	lastfmReasonKeyRejected = "key_rejected"
	lastfmReasonSession     = "session"
)

// 状态文件 by 字段:谁写的。引擎只写 writer;read 和没有 by 的是老版本引擎读取路径留下的(clearLegacyLastfmReadStatus 撤)。
const (
	lastfmStatusByReadTag   = "read"
	lastfmStatusByWriterTag = "writer"
)

// lastfmStatusFile 是 lyrimuse-lastfm-status.json 的内容,App 侧 LastfmMirrorStatus.Info 读。
type lastfmStatusFile struct {
	Error   int    `json:"error"`
	Message string `json:"message"`
	Method  string `json:"method"`
	At      int64  `json:"at"`
	Reason  string `json:"reason,omitempty"`
	Status  int    `json:"status,omitempty"`
	By      string `json:"by,omitempty"`
	// Key:撞上的是哪把 key(own / builtin),没记的按 own。
	Key string `json:"key,omitempty"`
}

func readLastfmStatusFile() (lastfmStatusFile, bool) {
	var st lastfmStatusFile
	data, err := os.ReadFile(lastfmStatusPath)
	if err != nil || json.Unmarshal(data, &st) != nil {
		return st, false
	}
	return st, true
}

// ---- 写入器熔断后的恢复(只限 key 被拒)----

// lastfmKeyProbeInterval:写入器因 key 被拒熔断后,多久探一次 key 有没有恢复。
var lastfmKeyProbeInterval = 15 * time.Minute

// reviveIfKeyAccepted 在重发循环里调:写入器因 key 被拒熔断、距上次探测够久,就用这把 key 探一次(默认 probeLastfmWriteKey);
// 被接受就解除熔断(dead 复位),返回 true,调用方接着重发队列。状态文件不在这里撤:等真正写进去一条再撤
// (noteLastfmWriteOK),探得通写不进时不会撤了又写、反复弹通知。授权失效(4 / 9)的熔断不探,只能重新连接。
func (s *lastfmScrobbler) reviveIfKeyAccepted(ctx context.Context, now time.Time, probe func(context.Context, string) error) bool {
	if !s.dead.Load() || !s.deadKeyRejected.Load() {
		return false
	}
	last := s.lastKeyProbe.Load()
	if last != 0 && now.Sub(time.Unix(0, last)) < lastfmKeyProbeInterval {
		return false
	}
	s.lastKeyProbe.Store(now.UnixNano())
	err := probe(ctx, s.apiKey)
	if err != nil {
		slog.Info("lastfm: API key still rejected, scrobbling stays paused", "err", err)
		return false
	}
	s.deadKeyRejected.Store(false)
	s.dead.Store(false)
	warnf("lastfm: API key accepted again, resuming scrobbling and the retry queue")
	return true
}

// probeLastfmWriteKey 是 reviveIfKeyAccepted 默认用的探测:不签名的 auth.getToken,拿到 token 就算这把 key 能写。
// 它跟 track.scrobble 同在 Last.fm 免 Pro 的那组方法里;只读接口要 key 的所有者订 Pro,不能拿来探写入。不带 session,
// 拿到的 token 没人授权就自己作废。结论不记进只读请求那条线(lyrimuse-lastfm-keys.json)。
func probeLastfmWriteKey(ctx context.Context, apiKey string) error {
	ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	q := neturl.Values{"method": {"auth.getToken"}, "api_key": {apiKey}, "format": {"json"}}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, lastfmAPIBase+"?"+q.Encode(), nil)
	if err != nil {
		return err
	}
	resp, err := doHTTPTracked(lastfmReadClient, req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
	if err != nil {
		return err
	}
	var out struct {
		Token   string `json:"token"`
		Error   int    `json:"error"`
		Message string `json:"message"`
	}
	_ = json.Unmarshal(body, &out)
	if err := lastfmResponseError("auth.getToken", resp.StatusCode, out.Error, out.Message, resp.Header.Get("Content-Type"), body); err != nil {
		return err
	}
	if out.Token == "" {
		return fmt.Errorf("lastfm auth.getToken: no token in response")
	}
	return nil
}
