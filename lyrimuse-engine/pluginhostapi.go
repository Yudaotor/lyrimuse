package main

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"math"
	"net/http"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

// plugin-host 向引擎要的东西(host/*)各怎么应:网络请求(策略在 pluginfetch.go)、哪些条目能过闸、键值存储,以及日志和
// 心跳两种通知。参数的形状在读循环里核对(hostHandler),真正的处理各在自己的 goroutine 里。见 09 章决策 402。

func pluginInvalidParams(detail string) *pluginWireError {
	return newPluginWireError(rpcInvalidParams, "invalid params: "+detail)
}

// pluginHostServe 处理一个参数形状已经核对过的 host/* 请求。ctx 在请求被取消、所属调用被取消或连接没了时结束。
type pluginHostServe func(ctx context.Context, hr *pluginHostRequest) pluginHostReply

// hostHandler 核对一个 host/* 请求的参数形状,返回处理它的函数;形状不对返回 -32602。
func (c *pluginRPCClient) hostHandler(method string, params map[string]json.RawMessage) (pluginHostServe, *pluginWireError) {
	if _, ok := pluginJSONString(params["call"]); !ok {
		return nil, pluginInvalidParams("call must be a string")
	}
	switch method {
	case "host/fetch":
		return c.hostFetch(params)
	case "host/match":
		return c.hostMatch(params)
	case "host/storage.keys":
		return func(context.Context, *pluginHostRequest) pluginHostReply {
			keys, err := c.services.Storage.Keys()
			return pluginStorageReply(map[string]any{"keys": keys}, err)
		}, nil
	case "host/settings.get":
		return c.hostSettingsGet(params)
	case "host/folder.list", "host/folder.read":
		return c.hostFolder(method, params)
	}
	key, ok := pluginJSONString(params["key"])
	if !ok || key == "" || len(key) > pluginMaxStorageKeyBytes {
		return nil, pluginInvalidParams("key must be a string of 1 to 256 bytes")
	}
	switch method {
	case "host/storage.get":
		return func(context.Context, *pluginHostRequest) pluginHostReply {
			value, found, err := c.services.Storage.Get(key)
			if !found {
				return pluginStorageReply(map[string]any{"found": false}, err)
			}
			return pluginStorageReply(map[string]any{"found": true, "value": value}, err)
		}, nil
	case "host/storage.delete":
		return func(context.Context, *pluginHostRequest) pluginHostReply {
			existed, err := c.services.Storage.Delete(key)
			return pluginStorageReply(map[string]any{"deleted": existed}, err)
		}, nil
	}
	value, hasValue := params["value"]
	if !hasValue {
		return nil, pluginInvalidParams("value is required")
	}
	var ttl time.Duration
	if raw, has := params["ttlSecs"]; has && string(raw) != "null" {
		secs, ok := pluginJSONNumber(raw)
		if !ok || secs < 1 || secs != math.Trunc(secs) || secs > math.MaxInt32 {
			return nil, pluginInvalidParams("ttlSecs must be a positive integer")
		}
		ttl = time.Duration(secs) * time.Second
	}
	return func(context.Context, *pluginHostRequest) pluginHostReply {
		return pluginStorageReply(map[string]any{}, c.services.Storage.Set(key, value, ttl))
	}, nil
}

// hostSettingsGet:读一个设置项。text 项填了交 {found: true, value};secret 项填了交 {found: true, secret: true},值不交;
// 没填、清单没声明这个名字都是 {found: false}。
func (c *pluginRPCClient) hostSettingsGet(params map[string]json.RawMessage) (pluginHostServe, *pluginWireError) {
	name, ok := pluginJSONString(params["name"])
	if !ok || !pluginSettingNameRe.MatchString(name) {
		return nil, pluginInvalidParams("name must be a setting name")
	}
	return func(context.Context, *pluginHostRequest) pluginHostReply {
		settings := c.services.Settings
		if value, ok := settings.text(name); ok {
			return pluginHostReply{result: map[string]any{"found": true, "value": value}}
		}
		if settings.secretFilled(name) {
			return pluginHostReply{result: map[string]any{"found": true, "secret": true}}
		}
		return pluginHostReply{result: map[string]any{"found": false}}
	}, nil
}

// hostFolder:列出、读取用户给这个插件选的文件夹(pluginfolder.go)。list 交 {entries, truncated};read 交
// {found: true, text},没有这个文件是 {found: false}。文件夹没选、打不开的拒绝记成「用户还没配置好」;清单没声明文件夹
// 的拒绝不记(那是脚本的错)。
func (c *pluginRPCClient) hostFolder(method string, params map[string]json.RawMessage) (pluginHostServe, *pluginWireError) {
	name, reading := "", method == "host/folder.read"
	if reading {
		var ok bool
		if name, ok = pluginJSONString(params["name"]); !ok {
			return nil, pluginInvalidParams("name must be a string")
		}
	}
	return func(ctx context.Context, hr *pluginHostRequest) pluginHostReply {
		refused := func(fault *pluginWireError) pluginHostReply {
			if reason := fault.Data["reason"]; reason == pluginFolderDeniedNotSet || reason == pluginFolderDeniedUnavailable {
				c.noteUnconfigured(hr)
			}
			return pluginHostReply{fault: fault}
		}
		if hr.overLimit {
			return refused(newPluginWireError(rpcResourceExhausted, "too many folder requests in this call", "limit", "folderRequestsPerCall"))
		}
		folder := c.services.Folder
		if !reading {
			entries, truncated, fault := folder.list(ctx)
			if fault != nil {
				return refused(fault)
			}
			return pluginHostReply{result: map[string]any{"entries": entries, "truncated": truncated}}
		}
		text, found, fault := folder.read(name)
		switch {
		case fault != nil:
			return refused(fault)
		case !found:
			return pluginHostReply{result: map[string]any{"found": false}}
		}
		return pluginHostReply{result: map[string]any{"found": true, "text": text}}
	}, nil
}

// pluginStorageReply:存储操作的应答。超出额度回 -32802,别的错误是引擎这头自己出了错。
func pluginStorageReply(result map[string]any, err error) pluginHostReply {
	switch {
	case errors.Is(err, errPluginStorageQuota):
		return pluginHostReply{fault: newPluginWireError(rpcResourceExhausted, "storage quota exceeded", "limit", "storageQuota")}
	case err != nil:
		return pluginHostReply{fault: newPluginWireError(rpcInternalError, "storage failed")}
	}
	return pluginHostReply{result: result}
}

// hostMatch:哪些条目能过闸。对照的是这次调用的那首歌,判法就是适配器最后过闸用的 twoStageGate;结果只是给插件的
// 提示,引擎对搜索结果照样再过一遍。只判前 pluginMaxMatchItems 条。
func (c *pluginRPCClient) hostMatch(params map[string]json.RawMessage) (pluginHostServe, *pluginWireError) {
	var items []json.RawMessage
	if len(params["items"]) == 0 || params["items"][0] != '[' || json.Unmarshal(params["items"], &items) != nil {
		return nil, pluginInvalidParams("items must be an array")
	}
	items = items[:min(len(items), pluginMaxMatchItems)]
	return func(_ context.Context, hr *pluginHostRequest) pluginHostReply {
		verdicts := make([]map[string]any, len(items))
		trace := pluginMatchTrace{Items: make([]TrackItem, len(items)), Reasons: make([]string, len(items))}
		for i, raw := range items {
			item, ok := pluginMatchItem(raw)
			reason := "invalid"
			if ok {
				ok, reason = twoStageGate(hr.call.local, item)
			}
			verdicts[i] = map[string]any{"accepted": ok}
			if !ok {
				verdicts[i]["reason"] = reason
			}
			trace.Items[i], trace.Reasons[i] = item, reason
		}
		if c.services.OnMatch != nil {
			c.services.OnMatch(trace)
		}
		return pluginHostReply{result: map[string]any{"verdicts": verdicts}}
	}, nil
}

// pluginMatchItem:host/match 的一条。至少要有字符串的 title 和 artist,别的字段类型不对当没给。
func pluginMatchItem(raw json.RawMessage) (TrackItem, bool) {
	fields, ok := pluginJSONObject(raw)
	if !ok {
		return TrackItem{}, false
	}
	title, okTitle := pluginJSONString(fields["title"])
	artist, okArtist := pluginJSONString(fields["artist"])
	if !okTitle || !okArtist || title == "" {
		return TrackItem{}, false
	}
	item := TrackItem{Title: title, Artist: artist}
	item.Album, _ = pluginJSONString(fields["album"])
	if secs, ok := pluginJSONNumber(fields["durationSecs"]); ok && secs > 0 {
		item.DurationSecs = secs
	}
	if lang, ok := pluginJSONString(fields["language"]); ok {
		item.Language = pluginSongLanguage(lang)
	}
	return item, true
}

// hostFetch 核对 host/fetch 的参数形状。地址是不是绝对的 http(s) 地址、请求数上限、白名单这些在处理时才判:那时这个
// 请求已经记在任务名下,被拒掉也算它问过。
func (c *pluginRPCClient) hostFetch(params map[string]json.RawMessage) (pluginHostServe, *pluginWireError) {
	var given struct {
		URL          *string           `json:"url"`
		Method       *string           `json:"method"`
		Headers      map[string]string `json:"headers"`
		Body         *pluginWireBody   `json:"body"`
		ResponseType *string           `json:"responseType"`
		TimeoutMs    *float64          `json:"timeoutMs"`
		Redirect     *string           `json:"redirect"`
	}
	if len(params["request"]) == 0 || params["request"][0] != '{' || json.Unmarshal(params["request"], &given) != nil || given.URL == nil {
		return nil, pluginInvalidParams("request must be an object with a url string")
	}
	req := &pluginFetchRequest{Method: http.MethodGet, Header: http.Header{}, Timeout: pluginFetchDefaultTimeout}
	if given.Method != nil {
		req.Method = strings.ToUpper(*given.Method)
		if req.Method == "" || strings.ContainsFunc(req.Method, func(r rune) bool { return r < 'A' || r > 'Z' }) {
			return nil, pluginInvalidParams("method must be an HTTP method name")
		}
	}
	for name, value := range given.Headers {
		if name == "" || strings.ContainsAny(name, " \t\r\n:") || strings.ContainsAny(value, "\r\n") {
			return nil, pluginInvalidParams("malformed request header")
		}
		req.Header.Add(name, value)
	}
	if given.Body != nil {
		body, ok := given.Body.bytes()
		if !ok {
			return nil, pluginInvalidParams("body must be {encoding: utf8 | base64, data}")
		}
		req.Body = body
	}
	asBytes := false
	if given.ResponseType != nil {
		switch *given.ResponseType {
		case "text":
		case "bytes":
			asBytes = true
		default:
			return nil, pluginInvalidParams("responseType must be text or bytes")
		}
	}
	if given.TimeoutMs != nil {
		ms := *given.TimeoutMs
		if ms < 1 || ms != math.Trunc(ms) {
			return nil, pluginInvalidParams("timeoutMs must be a positive integer")
		}
		req.Timeout = min(time.Duration(ms)*time.Millisecond, pluginFetchMaxTimeout)
	}
	if given.Redirect != nil {
		switch *given.Redirect {
		case "follow":
		case "manual":
			req.ManualRedirect = true
		default:
			return nil, pluginInvalidParams("redirect must be follow or manual")
		}
	}
	rawURL := *given.URL
	return func(ctx context.Context, hr *pluginHostRequest) pluginHostReply {
		started := time.Now()
		// refused:没拿到应答。OnFetch 看得到每一个 host/fetch,连没发出去的在内。
		refused := func(fault *pluginWireError) pluginHostReply {
			if c.services.OnFetch != nil {
				c.services.OnFetch(pluginFetchTrace{Method: req.Method, URL: rawURL, Elapsed: time.Since(started), Fault: fault})
			}
			switch fault.Code {
			case rpcThrottled:
				c.noteThrottledFetch(hr, fault)
			case rpcDenied, rpcResourceExhausted, rpcInvalidParams:
				// 引擎没让发:跟网络和对方都无关。
				hr.call.task.settleFetch(hr.fetchIndex, UpstreamAnswer{Refused: true})
				if fault.Data["reason"] == pluginSecretNotSet {
					c.noteUnconfigured(hr)
				}
			}
			return pluginHostReply{fault: fault}
		}
		target, err := url.Parse(rawURL)
		if err != nil || (target.Scheme != "http" && target.Scheme != "https") || target.Host == "" || target.User != nil {
			return refused(pluginInvalidParams("url must be an absolute http(s) URL without credentials"))
		}
		if hr.overLimit {
			return refused(newPluginWireError(rpcResourceExhausted, "too many requests in this call", "limit", "requestsPerCall"))
		}
		req.URL = target
		task := hr.call.task
		result, fault := c.fetcher.fetch(ctx, req, task.background, task.deadline)
		if fault != nil {
			return refused(fault)
		}
		if c.services.OnFetch != nil {
			c.services.OnFetch(pluginFetchTrace{
				Method: req.Method, URL: rawURL, Elapsed: time.Since(started),
				Status: result.Status, FinalURL: result.URL, Redirected: result.Redirected, Bytes: len(result.Body),
			})
		}
		answer := UpstreamAnswer{Status: result.Status}
		if wait, ok := pluginRetryAfter(result.Header, time.Now()); ok {
			answer.RetryAfterSecs = int(math.Ceil(wait.Seconds()))
		}
		return pluginHostReply{
			result: map[string]any{
				"status": result.Status, "headers": pluginWireHeaders(result.Header), "url": result.URL, "redirected": result.Redirected,
				"body": pluginResponseBody(result.Body, asBytes),
			},
			// 交不出去的应答(放不进对面的行长上限)不算对方答过:插件没看到它。
			settle: func(delivered bool) {
				if delivered {
					task.settleFetch(hr.fetchIndex, answer)
				}
			},
		}
	}, nil
}

// noteThrottledFetch:一个 host/fetch 被这个来源自己的冷却、额度或令牌桶挡下了。记进任务的上游请求记录和它所属的调用;
// 记在应答发出去之前,脚本看到这个错误时两处都已经有了。
func (c *pluginRPCClient) noteThrottledFetch(hr *pluginHostRequest, fault *pluginWireError) {
	answer := UpstreamAnswer{Throttled: true}
	if ms, ok := fault.Data["retryAfterMs"].(int64); ok {
		answer.RetryAfterSecs = int(math.Ceil(float64(ms) / 1000))
	}
	hr.call.task.settleFetch(hr.fetchIndex, answer)
	c.mu.Lock()
	if hr.call.throttled == nil {
		hr.call.throttled = &answer
	}
	c.mu.Unlock()
}

// noteUnconfigured:一个 host/* 请求因为用户还没配置好被拒了。记在它所属的调用上,记在应答发出去之前。
func (c *pluginRPCClient) noteUnconfigured(hr *pluginHostRequest) {
	c.mu.Lock()
	hr.call.unconfigured = true
	c.mu.Unlock()
}

// pluginWireBody 是线上的正文:encoding 是 utf8(data 是文本)或 base64(data 是字节的 base64)。
type pluginWireBody struct {
	Encoding string `json:"encoding"`
	Data     string `json:"data"`
}

func (b *pluginWireBody) bytes() ([]byte, bool) {
	switch b.Encoding {
	case "utf8":
		return []byte(b.Data), true
	case "base64":
		raw, err := base64.StdEncoding.DecodeString(b.Data)
		return raw, err == nil
	}
	return nil, false
}

// pluginResponseBody:应答体交给插件的样子。要字节的给 base64;要文本的按歌词文件的解码规矩转成 UTF-8(GBK、Big5
// 这类不乱码),本来就是 UTF-8 的原样。
func pluginResponseBody(body []byte, asBytes bool) pluginWireBody {
	if asBytes {
		return pluginWireBody{Encoding: "base64", Data: base64.StdEncoding.EncodeToString(body)}
	}
	text, _ := decodeLyricBytesRaw(body)
	return pluginWireBody{Encoding: "utf8", Data: text}
}

// pluginWireHeaders:应答头在线上的样子,[名, 值] 的数组。名字一律小写、按名字排,同名的多个值各占一项、保持原来的先后。
func pluginWireHeaders(header http.Header) [][2]string {
	names := make([]string, 0, len(header))
	for name := range header {
		names = append(names, name)
	}
	slices.SortFunc(names, func(a, b string) int { return strings.Compare(strings.ToLower(a), strings.ToLower(b)) })
	out := [][2]string{}
	for _, name := range names {
		for _, value := range header[name] {
			out = append(out, [2]string{strings.ToLower(name), value})
		}
	}
	return out
}

// hostLog:插件脚本写的一行日志。只落本机日志、标上是哪个插件;内容不可信:截到 pluginMaxLogMessageBytes 字节、控制
// 字符转义;每秒最多记 pluginMaxLogsPerSecond 条,多出来的丢掉。level 不认识的按 info。
func (c *pluginRPCClient) hostLog(params map[string]json.RawMessage) {
	level, okLevel := pluginJSONString(params["level"])
	message, okMessage := pluginJSONString(params["message"])
	if !okLevel || !okMessage || c.services.Logf == nil {
		return
	}
	if second := time.Now().Unix(); second != c.logWindow {
		c.logWindow, c.logCount = second, 0
	}
	if c.logCount++; c.logCount > pluginMaxLogsPerSecond {
		return
	}
	if !slices.Contains([]string{"debug", "info", "warn", "error"}, level) {
		level = "info"
	}
	if len(message) > pluginMaxLogMessageBytes {
		message = message[:pluginMaxLogMessageBytes]
		for !utf8.ValidString(message) {
			message = message[:len(message)-1]
		}
	}
	quoted := strconv.Quote(message)
	c.services.Logf("lyrics: plugin %s [%s] %s", c.manifest.ID, level, quoted[1:len(quoted)-1])
}

// hostHeartbeat:plugin-host 报堆大小和各调用用掉的脚本时间。参数不合规的丢掉。
func (c *pluginRPCClient) hostHeartbeat(params map[string]json.RawMessage) {
	heap, ok := pluginJSONNumber(params["heapBytes"])
	var calls []struct {
		ID       *string  `json:"id"`
		JSTimeMs *float64 `json:"jsTimeMs"`
	}
	if !ok || c.services.OnHeartbeat == nil || json.Unmarshal(params["calls"], &calls) != nil {
		return
	}
	beat := pluginHeartbeat{HeapBytes: int64(heap), CallJSTimeMs: map[string]int64{}}
	for _, call := range calls {
		if call.ID == nil || call.JSTimeMs == nil {
			return
		}
		beat.CallJSTimeMs[*call.ID] = int64(*call.JSTimeMs)
	}
	c.services.OnHeartbeat(beat)
}
