package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	neturl "net/url"
	"slices"
	"strconv"
	"strings"
	"time"
)

// 大模型翻译(来源 id llm):OpenAI 兼容的 /chat/completions 接口。一份代码接 OpenAI、Gemini 的兼容端点、DeepSeek、OpenRouter、
// Groq 和自定义地址;地址填本机的就是 Ollama / LM Studio,本机不用密钥。密钥、冷却、状态文件、出站闸跟自填密钥的几家共用
// translate_userkey.go,这里只有地址规则、拼请求和读回复。见 10 章决策 106。
//
// 一首歌整块发出去(userKeyLimits 给的一块装得下一首歌),要模型回 {"lines":[…]},本地核对行数:对不上这一块整块不收、交给
// 下一级,错位的译文比没有译文更糟。不发 response_format:各家认的写法不一样(有的只收 json_schema,有的只有 json_object),
// 发了不认识的直接 400。拒答、被截断、回复里读不出那份 JSON 都算「服务正常、这一块没翻出来」,不冷却,也不写状态文件。

const (
	// llmRequestTimeout:一次请求最多等这么久。本机小模型翻一整首歌要十几到几十秒,其余几家的 15 秒(translateClient)不够。
	llmRequestTimeout = 60 * time.Second
	// llmTestTimeout:「测试」等多久。本机模型头一次要先载入内存。
	llmTestTimeout = 60 * time.Second
	// llmMaxReplyBytes:回复正文读这么多。思考过程会跟在回复里一起回来,比别的几家留宽。
	llmMaxReplyBytes = 8 << 20
)

// llmChatEndpoint 把设置里填的地址(各家文档里的 base URL)换成请求地址,不合规的返回空串 = 不用这一级。只收 https,或者
// 本机的 http(回环地址);带账号密码、查询参数、片段的不收。已经写到 /chat/completions 的原样用,没写到的补上。
func llmChatEndpoint(base string) string {
	u, err := neturl.Parse(strings.TrimSpace(base))
	if err != nil || u.Host == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" || u.Opaque != "" {
		return ""
	}
	switch u.Scheme {
	case "https":
	case "http":
		if !guardIsLoopback(guardHost(u)) {
			return ""
		}
	default:
		return ""
	}
	path := strings.TrimRight(u.Path, "/")
	if !strings.HasSuffix(path, "/chat/completions") {
		path += "/chat/completions"
	}
	u.Path, u.RawPath = path, ""
	return u.String()
}

// llmKeyHost:大模型密钥按哪个主机存:地址合规时是它的主机名(小写、不带端口和 IPv6 的方括号),不合规是空串。
// 跟 App 侧 TranslationLLM.keyHost 同一套,共用样例 shared/testdata/translate-llm/endpoints.json 的 keyHost。
func llmKeyHost(base string) string {
	chat := llmChatEndpoint(base)
	if chat == "" {
		return ""
	}
	u, err := neturl.Parse(chat)
	if err != nil {
		return ""
	}
	return guardHost(u)
}

// llmEndpointLocal:地址在这台机器上,歌词不出去,也不用密钥。
func llmEndpointLocal(endpoint string) bool {
	u, err := neturl.Parse(endpoint)
	return err == nil && guardIsLoopback(guardHost(u))
}

// llmAccount 由设置里的三项拼出账号:地址不合规、没填模型名、发往别处却没填密钥时 ok 为 false。
func llmAccount(endpoint, model, key string) (userKeyAccount, bool) {
	a := userKeyAccount{service: userKeyServiceLLM, key: key, endpoint: llmChatEndpoint(endpoint), model: strings.TrimSpace(model)}
	return a, a.endpoint != "" && a.model != "" && (a.key != "" || llmEndpointLocal(a.endpoint))
}

// llmLanguageNames:提示词里写目标语言的英文名,只给代码时小模型常把 zh-TW 译成简体、把 no 当成「不」。没列的照写代码。
var llmLanguageNames = map[string]string{
	"zh-CN": "Simplified Chinese", "zh-TW": "Traditional Chinese", "en": "English", "ja": "Japanese", "ko": "Korean",
	"es": "Spanish", "fr": "French", "de": "German", "it": "Italian", "pt": "Portuguese", "pt-br": "Brazilian Portuguese",
	"pt-pt": "European Portuguese", "ru": "Russian", "uk": "Ukrainian", "vi": "Vietnamese", "th": "Thai", "tr": "Turkish",
	"hi": "Hindi", "ar": "Arabic", "fa": "Persian", "he": "Hebrew", "id": "Indonesian", "ms": "Malay", "nl": "Dutch",
	"pl": "Polish", "sv": "Swedish", "no": "Norwegian", "nb": "Norwegian", "da": "Danish", "fi": "Finnish", "cs": "Czech",
	"el": "Greek", "hu": "Hungarian", "ro": "Romanian", "tl": "Filipino", "fil": "Filipino", "sw": "Swahili",
}

func llmLanguageName(target string) string {
	if name, ok := llmLanguageNames[target]; ok {
		return name + " (" + target + ")"
	}
	return target
}

// llmPrompt:系统提示写规矩,用户消息只放那份 JSON。规矩照着歌词翻译写:整首一起看语境、逐行对应、意译、不加说明。
func llmPrompt(lines []string, target string) (system, user string, err error) {
	lang := llmLanguageName(target)
	system = "You translate song lyrics. The user sends a JSON object whose \"lines\" array holds the lyrics of one song, one line per item. " +
		"Translate every item into " + lang + ".\n" +
		"Rules:\n" +
		"- Reply with exactly " + strconv.Itoa(len(lines)) + " items, in the same order: item N of your reply translates item N of the input. " +
		"Never merge, split, skip or reorder lines, even when a sentence runs across several lines.\n" +
		"- Read the whole song for context, then translate each line naturally, the way a human lyric translator would, not word for word.\n" +
		"- Translate the meaning. Never answer with a romanization or transliteration of the original.\n" +
		"- Leave an item as it is when it is already in " + lang + ", or is only a name, a sound or a vocable.\n" +
		"- Reply with JSON only, in the form {\"lines\":[\"...\"]}. No notes, no Markdown, no reasoning."
	body, err := json.Marshal(map[string][]string{"lines": lines})
	if err != nil {
		return "", "", fmt.Errorf("encode lyrics: %w", err)
	}
	// 用户消息里再说一遍译成什么:小模型更看用户消息,只看 system 时常把日文原样抄回来(pot-desktop 也是这么写的)。
	user = "Translate these " + strconv.Itoa(len(lines)) + " lines into " + lang + ":\n" + string(body)
	return system, user, nil
}

// newLLMRequest 拼一次请求。不发 temperature:有的推理模型只收默认值,发了就 400。本机地址发 reasoning_effort=none,
// 让会思考的模型(Qwen3、DeepSeek-R1 蒸馏版)别先想一大段,Ollama 认这个字段;云端不发,有的模型不认这个参数,发了直接 400。
func newLLMRequest(ctx context.Context, endpoint string, a userKeyAccount, lines []string, target string) (*http.Request, error) {
	system, user, err := llmPrompt(lines, target)
	if err != nil {
		return nil, err
	}
	payload := map[string]any{
		"model":    a.model,
		"messages": []map[string]string{{"role": "system", "content": system}, {"role": "user", "content": user}},
		"stream":   false,
	}
	if llmEndpointLocal(endpoint) {
		payload["reasoning_effort"] = "none"
	}
	body, err := json.Marshal(payload)
	if err != nil {
		return nil, fmt.Errorf("encode request: %w", err)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(body))
	if err != nil {
		return nil, fmt.Errorf("build request: %w", err)
	}
	req.Header.Set("Content-Type", "application/json")
	if a.key != "" {
		req.Header.Set("Authorization", "Bearer "+a.key)
	}
	return req, nil
}

// errLLMReplyUnusable:服务正常回了话,但这一块读不出能用的译文(拒答、被截断、读不出 JSON、行数不对,原因进日志)。
// 不冷却、不写状态文件、不算服务不可用;这几行留给后面各级,链也不按 1/3 门槛提前收下。见 10 章决策 109。
var errLLMReplyUnusable = errors.New("llm reply not used")

// llmTranslateChunk 发一块、读回复。这一块读不出译文时返回 errLLMReplyUnusable。
func llmTranslateChunk(ctx context.Context, hc *http.Client, endpoint string, a userKeyAccount, lines []string, target string) ([]string, error) {
	fail := func(kind, code string, err error) error {
		return &userKeyError{service: a.service, kind: kind, code: code, err: err}
	}
	req, err := newLLMRequest(ctx, endpoint, a, lines, target)
	if err != nil {
		return nil, fail(userKeyFailService, "", err)
	}
	resp, err := doHTTPTracked(hc, req)
	if err != nil {
		return nil, fail(userKeyFailUnreachable, "", withoutRequestURL(err))
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, llmMaxReplyBytes))
	if err != nil {
		return nil, fail(userKeyFailUnreachable, "", err)
	}
	if resp.StatusCode != http.StatusOK {
		kind, code := llmStatusFailure(resp.StatusCode, body)
		if kind == llmFailRejected {
			log.Printf("translate: llm reply not used (%s), %d lines left to the next engine", code, len(lines))
			return nil, errLLMReplyUnusable
		}
		failure := &userKeyError{service: a.service, kind: kind, code: code}
		if kind == userKeyFailRate {
			if d, ok := lyricSourceRetryAfter(resp.Header.Get("Retry-After")); ok {
				failure.retryAfter = d
			}
		}
		return nil, failure
	}
	got, unusable, ok := parseLLMTranslation(body, len(lines))
	if !ok {
		return nil, fail(userKeyFailService, "unexpected response", nil)
	}
	if unusable != "" {
		log.Printf("translate: llm reply not used (%s), %d lines left to the next engine", unusable, len(lines))
		return nil, errLLMReplyUnusable
	}
	return got, nil
}

// llmReply:回复里用得到的几项。content 多数家是字符串,少数家是 [{type:"text", text:"…"}];思考过程有的放在 reasoning_content /
// reasoning 里(不读),有的用 <think> 包在 content 开头(llmAnswerText 剥掉)。
type llmReply struct {
	Choices []struct {
		Message struct {
			Content json.RawMessage `json:"content"`
			Refusal string          `json:"refusal"`
		} `json:"message"`
		FinishReason string `json:"finish_reason"`
	} `json:"choices"`
}

// parseLLMTranslation 读一次成功的回复。ok 为 false = 不是 chat/completions 的回复形状(按服务异常处理);unusable 非空 = 读得懂
// 但这一块不能用(拒答、被截断、读不出 JSON、行数不对),写的是原因。
func parseLLMTranslation(body []byte, want int) (lines []string, unusable string, ok bool) {
	var reply llmReply
	if json.Unmarshal(body, &reply) != nil || len(reply.Choices) == 0 {
		return nil, "", false
	}
	choice := reply.Choices[0]
	if choice.Message.Refusal != "" || choice.FinishReason == "content_filter" {
		return nil, "refused", true
	}
	text, isText := llmContentText(choice.Message.Content)
	if !isText {
		return nil, "", false
	}
	got, found := llmLinesFromAnswer(llmAnswerText(text))
	switch {
	case !found && choice.FinishReason == "length":
		return nil, "cut off at the length limit", true
	case !found:
		return nil, "no lines in the reply", true
	case len(got) != want:
		return nil, fmt.Sprintf("%d lines for %d", len(got), want), true
	}
	return got, "", true
}

// llmContentText 取 message.content 的文字:字符串原样,分段的把 text 段接起来;null 算空串。
func llmContentText(raw json.RawMessage) (string, bool) {
	if len(raw) == 0 || string(raw) == "null" {
		return "", true
	}
	var s string
	if json.Unmarshal(raw, &s) == nil {
		return s, true
	}
	var parts []struct {
		Type string `json:"type"`
		Text string `json:"text"`
	}
	if json.Unmarshal(raw, &parts) != nil {
		return "", false
	}
	var b strings.Builder
	for _, p := range parts {
		if p.Type == "text" || p.Type == "" {
			b.WriteString(p.Text)
		}
	}
	return b.String(), true
}

// llmAnswerText 剥掉开头的思考过程(<think>…</think>)。只有开头没有结尾的:思考没写完就被截断了,没有答案。
func llmAnswerText(s string) string {
	s = strings.TrimSpace(s)
	for _, tag := range []string{"think", "thinking", "reasoning"} {
		open, end := "<"+tag+">", "</"+tag+">"
		if !strings.HasPrefix(s, open) {
			continue
		}
		_, after, closed := strings.Cut(s, end)
		if !closed {
			return ""
		}
		s = strings.TrimSpace(after)
	}
	return s
}

// llmLinesFromAnswer 从答案里取出译文行:认 {"lines":[…]},也认直接回一个字符串数组;外面包了 ```json 围栏、前后多了一句话的
// 照样取。从每个 { / [ 起只解第一个 JSON 值,前后说明里带括号也不碍事。数组里有不是字符串的项算没取到。
func llmLinesFromAnswer(s string) ([]string, bool) {
	for i := strings.IndexAny(s, "{["); i >= 0; {
		var v json.RawMessage
		if json.NewDecoder(strings.NewReader(s[i:])).Decode(&v) == nil {
			var obj struct {
				Lines []string `json:"lines"`
			}
			if json.Unmarshal(v, &obj) == nil && obj.Lines != nil {
				return obj.Lines, true
			}
			var arr []string
			if json.Unmarshal(v, &arr) == nil && arr != nil {
				return arr, true
			}
		}
		next := strings.IndexAny(s[i+1:], "{[")
		if next < 0 {
			break
		}
		i += 1 + next
	}
	return nil, false
}

// llmFailRejected:内容审核拒收了这一块(400 回包)。只在 llmStatusFailure 和它的调用处之间用:翻译时按「回了但没法用」处理
// (errLLMReplyUnusable),拉模型列表时算 service,不交给 App。
const llmFailRejected = "rejected"

// 几家在错误码 / 类型里写的、单看状态码会归错的几种,按小写比。
var (
	// 内容审核拒收:Kimi、OpenAI 的 content_filter,通义千问 data_inspection_failed,智谱业务码 1301。豆包的一族
	// (InputTextSensitiveContentDetected、OutputTextRiskDetection……)按 llmRejectedMarkers 认。
	llmRejectedIDs     = map[string]bool{"content_filter": true, "data_inspection_failed": true, "datainspectionfailed": true, "1301": true}
	llmRejectedMarkers = []string{"sensitivecontentdetected", "riskdetection", "inputcontentblocked"}
	// 欠费、额度或预算用完。通义千问 arrearage / allocationquota.freetieronly / budgetlimitexceeded(回 400、403、429),
	// Kimi exceeded_current_quota_error(429),智谱业务码 1113(429),豆包 accountoverdueerror / operationdenied.serviceoverdue
	// (403)和 quotaexceeded / setlimitexceeded(429)。
	llmQuotaIDs = map[string]bool{
		"arrearage": true, "allocationquota.freetieronly": true, "budgetlimitexceeded": true,
		"exceeded_current_quota_error": true, "1113": true,
		"accountoverdueerror": true, "operationdenied.serviceoverdue": true, "quotaexceeded": true, "setlimitexceeded": true,
	}
	// 这个模型没开通或无权调用:通义千问、豆包回 403,换个模型名或去控制台开通就好,不是 Key 的错。智谱 1211 是 400 的模型不存在,
	// 正文是中文,下面按英文正文认「模型不存在」的那条认不出。
	llmModelIDs = map[string]bool{"model.accessdenied": true, "operationdenied.servicenotopen": true, "1211": true}
)

// llmStatusFailure 按状态码和错误正文归类。错误正文只取错误码、类型,不进错误文本:有的服务会把请求原样带回来。
//   - 错误码 / 类型说内容审核拒收 → llmFailRejected;
//   - 402(OpenRouter、DeepSeek 余额不足)、insufficient_quota(OpenAI 额度用完)、llmQuotaIDs → quota;
//   - llmModelIDs → model;
//   - 401 / 403,或者 400 的正文说密钥无效(Gemini 的兼容端点密钥错了回 400)→ auth;
//   - 其余 429 → rate;
//   - 404(地址或模型名不对,Ollama 没拉过的模型也是 404)、400 里说模型不存在 → model;
//   - 其余 → service。
//
// 错误码 / 类型 / 状态三个字段都看:Kimi 只写 type,豆包的 type 是 Forbidden 这类泛称、码在 code 里。
func llmStatusFailure(status int, body []byte) (kind, code string) {
	type envelope struct {
		Error json.RawMessage `json:"error"`
		// 不包 error 的:硅基流动 {"code":20012,"message":…,"data":null},通义千问文档里的 {"code":"Arrearage",…}。
		Code    any    `json:"code"`
		Message string `json:"message"`
	}
	var e envelope
	// Gemini 的兼容端点把错误包在数组里:[{"error":{…}}]。
	var list []envelope
	if json.Unmarshal(body, &list) == nil && len(list) > 0 {
		e = list[0]
	} else {
		_ = json.Unmarshal(body, &e)
	}
	var detail struct {
		Code    any    `json:"code"`
		Type    string `json:"type"`
		Status  string `json:"status"`
		Message string `json:"message"`
	}
	var message string
	if len(e.Error) > 0 {
		if json.Unmarshal(e.Error, &detail) == nil {
			message = detail.Message
		} else {
			_ = json.Unmarshal(e.Error, &message)
		}
	} else {
		detail.Code, message = e.Code, e.Message
	}
	var ids []string
	for _, id := range []string{detailCode(detail.Code), detail.Type, detail.Status} {
		if id = strings.ToLower(strings.TrimSpace(id)); id != "" {
			ids = append(ids, id)
		}
	}
	hasID := func(set map[string]bool) bool {
		return slices.ContainsFunc(ids, func(id string) bool { return set[id] })
	}
	rejected := hasID(llmRejectedIDs) || slices.ContainsFunc(ids, func(id string) bool {
		return slices.ContainsFunc(llmRejectedMarkers, func(m string) bool { return strings.Contains(id, m) })
	})
	errCode := ""
	if len(ids) > 0 {
		errCode = ids[0]
	}
	text := strings.ToLower(message + " " + errCode)
	code = strconv.Itoa(status)
	if errCode != "" {
		code += " " + errCode
	}
	badRequest := status == http.StatusBadRequest || status == http.StatusUnprocessableEntity
	switch {
	case rejected:
		return llmFailRejected, code
	case status == http.StatusPaymentRequired || strings.Contains(text, "insufficient_quota") || strings.Contains(text, "insufficient balance") || hasID(llmQuotaIDs):
		return userKeyFailQuota, code
	case hasID(llmModelIDs):
		return userKeyFailModel, code
	case status == http.StatusUnauthorized || status == http.StatusForbidden ||
		badRequest && (strings.Contains(text, "api key") || strings.Contains(text, "api_key")):
		return userKeyFailAuth, code
	case status == http.StatusTooManyRequests:
		return userKeyFailRate, code
	case status == http.StatusNotFound || badRequest && strings.Contains(text, "model") && (strings.Contains(text, "not found") || strings.Contains(text, "not exist") ||
		strings.Contains(text, "invalid") || strings.Contains(text, "not_found") || strings.Contains(text, "unknown")):
		return userKeyFailModel, code
	}
	return userKeyFailService, code
}

// detailCode:错误码有的家是字符串,有的家是数字,没有时是 nil。
func detailCode(v any) string {
	switch c := v.(type) {
	case nil:
		return ""
	case string:
		return c
	case float64:
		return strconv.FormatFloat(c, 'f', -1, 64)
	}
	return ""
}
