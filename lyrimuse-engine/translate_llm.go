package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	neturl "net/url"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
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
// 本机的 http(回环地址);带账号密码、查询参数、片段(只有一个 ? / # 也算)的不收。地址只收 ASCII,主机名里不许有 %
// (百分号转义、IPv6 区域号):国际化域名填 xn-- 那种写法。App 的 URLComponents 会把转义和 xn-- 解成别的样子,两边按主机
// 存取密钥时就对不上。已经写到 /chat/completions 的原样用,没写到的补上。
func llmChatEndpoint(base string) string {
	base = strings.TrimSpace(base)
	notASCII := func(r rune) bool { return r > 0x7e || r < 0x21 }
	if strings.ContainsAny(base, "?#") || strings.ContainsFunc(base, notASCII) {
		return ""
	}
	// u.Host 是解过转义的:%C3%A9 到这里已经是 é。
	u, err := neturl.Parse(base)
	if err != nil || u.Host == "" || strings.Contains(u.Host, "%") || strings.ContainsFunc(u.Host, notASCII) || u.User != nil || u.Opaque != "" {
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

// llmSourceNames:方言歌在提示词里写明源语言。汉字写的台语、粤语不说明时,模型当成普通话,换个繁简写法就交回来。
var llmSourceNames = map[string]string{
	songLanguageHokkien:   "Taiwanese Hokkien (Min Nan, 台語)",
	songLanguageCantonese: "Cantonese (粵語)",
}

// llmSourceName:语种是 songLang 的歌译成 target 时提示词里写的源语言;不用写(不是方言歌、目标就是这门方言)时为空串。
func llmSourceName(songLang, target string) string {
	if songLang == translationLangBase(target) {
		return ""
	}
	return llmSourceNames[songLang]
}

// llmPrompt:系统提示写规矩,用户消息只放那份 JSON。规矩照着歌词翻译写:整首一起看语境、逐行对应、意译、不加说明。
// songLang 是歌的语种(translationSongLanguage),方言歌多写一条源语言的规矩,用户消息里也说一遍。
func llmPrompt(lines []string, target, songLang string) (system, user string, err error) {
	lang := llmLanguageName(target)
	source := llmSourceName(songLang, target)
	sourceRule, sourceWord := "", ""
	if source != "" {
		sourceRule = "- The song is sung in " + source + ". Its lines in Chinese characters are " + source + ", not Mandarin, so none of them is already in " +
			lang + ": read them as " + source + " and translate what they mean. Copying a line back in other character forms " +
			"(Traditional or Simplified) is not a translation.\n"
		sourceWord = " of " + source + " lyrics"
	}
	system = "You translate song lyrics. The user sends a JSON object whose \"lines\" array holds the lyrics of one song, one line per item. " +
		"Translate every item into " + lang + ".\n" +
		"Rules:\n" + sourceRule +
		"- Reply with exactly " + strconv.Itoa(len(lines)) + " items, in the same order: item N of your reply translates item N of the input. " +
		"Never merge, split, skip or reorder lines, even when a sentence runs across several lines.\n" +
		"- Read the whole song for context, then translate each line naturally, the way a human lyric translator would, not word for word.\n" +
		"- Translate the meaning. Never answer with a romanization or transliteration of the original.\n" +
		"- Leave an item as it is when it is already in " + lang + ", or is only a name, a sound or a vocable.\n" +
		"- Reply with JSON only, in the form {\"lines\":[\"...\"]}. No notes, no Markdown, no reasoning."
	// 不转义 & < >:json.Marshal 会写成 \u0026 这种,模型照抄回来,译文里就多出一串转义码。
	var body bytes.Buffer
	enc := json.NewEncoder(&body)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(map[string][]string{"lines": lines}); err != nil {
		return "", "", fmt.Errorf("encode lyrics: %w", err)
	}
	// 用户消息里再说一遍译成什么:小模型更看用户消息,只看 system 时常把日文原样抄回来(pot-desktop 也是这么写的)。
	user = "Translate these " + strconv.Itoa(len(lines)) + " lines" + sourceWord + " into " + lang + ":\n" + strings.TrimSuffix(body.String(), "\n")
	return system, user, nil
}

// newLLMRequest 拼一次请求。不发 temperature:有的推理模型只收默认值,发了就 400。本机地址发 reasoning_effort=none,
// 让会思考的模型(Qwen3、DeepSeek-R1 蒸馏版)别先想一大段,Ollama 认这个字段;云端不发,有的模型不认这个参数,发了直接 400。
// 本机的服务不认这个字段(本机跑的 OpenAI 兼容网关回 400)时,llmTranslateChunk 去掉它重发一次,这个地址加模型以后都不带。
func newLLMRequest(ctx context.Context, endpoint string, a userKeyAccount, lines []string, target string) (*http.Request, error) {
	return newLLMRequestWith(ctx, endpoint, a, lines, target, llmSendsReasoning(endpoint, a.model))
}

// Anthropic 的 OpenAI 兼容层(预设 Claude,api.anthropic.com/v1)。它不认 reasoning_effort(忽略)、temperature 小于 1 回 400、
// response_format 只收 json_schema,这几样本来就不发;不带 max_tokens 时用多少文档没写(原生接口必填),Claude 5 系列又默认开思考、
// 思考也算进 max_tokens,所以发往这台主机时显式给足。见 10 章决策 116。
const (
	llmAnthropicHost      = "api.anthropic.com"
	llmAnthropicMaxTokens = 16000
)

func llmAnthropic(endpoint string) bool { return llmKeyHost(endpoint) == llmAnthropicHost }

// llmNoReasoning 记着哪些「地址 + 模型」不认 reasoning_effort(引擎进程内,重启后重新试一次)。
var (
	llmNoReasoningMu sync.Mutex
	llmNoReasoning   = map[[2]string]bool{}
)

func llmSendsReasoning(endpoint, model string) bool {
	if !llmEndpointLocal(endpoint) {
		return false
	}
	llmNoReasoningMu.Lock()
	defer llmNoReasoningMu.Unlock()
	return !llmNoReasoning[[2]string{endpoint, model}]
}

func noteLLMNoReasoning(endpoint, model string) {
	llmNoReasoningMu.Lock()
	llmNoReasoning[[2]string{endpoint, model}] = true
	llmNoReasoningMu.Unlock()
}

func newLLMRequestWith(ctx context.Context, endpoint string, a userKeyAccount, lines []string, target string, reasoning bool) (*http.Request, error) {
	system, user, err := llmPrompt(lines, target, translationSongLanguage(ctx))
	if err != nil {
		return nil, err
	}
	return newLLMChatRequest(ctx, endpoint, a, system, user, reasoning)
}

// newLLMChatRequest 是通用 OpenAI 兼容 Chat Completions 请求。翻译和长音频专辑识别共用同一套
// 地址校验、鉴权与请求形状;不发送 temperature / response_format,后者各家兼容差异太大。
func newLLMChatRequest(ctx context.Context, endpoint string, a userKeyAccount, system, user string, reasoning bool) (*http.Request, error) {
	payload := map[string]any{
		"model":    a.model,
		"messages": []map[string]string{{"role": "system", "content": system}, {"role": "user", "content": user}},
		"stream":   false,
	}
	if reasoning {
		payload["reasoning_effort"] = "none"
	}
	if llmAnthropic(endpoint) {
		payload["max_tokens"] = llmAnthropicMaxTokens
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
	reasoning := llmSendsReasoning(endpoint, a.model)
	resp, body, err := llmPost(ctx, hc, endpoint, a, lines, target, reasoning)
	if err == nil && reasoning && llmRejectsReasoning(resp.StatusCode, body) {
		log.Printf("translate: llm server does not take reasoning_effort, retrying without it")
		noteLLMNoReasoning(endpoint, a.model)
		resp, body, err = llmPost(ctx, hc, endpoint, a, lines, target, false)
	}
	if err != nil {
		return nil, err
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

// llmPost 发一次、读完回复正文。出错时返回的已经是 *userKeyError。
func llmPost(ctx context.Context, hc *http.Client, endpoint string, a userKeyAccount, lines []string, target string, reasoning bool) (*http.Response, []byte, error) {
	system, user, err := llmPrompt(lines, target, translationSongLanguage(ctx))
	if err != nil {
		return nil, nil, &userKeyError{service: a.service, kind: userKeyFailService, err: err}
	}
	return llmPostMessages(ctx, hc, endpoint, a, system, user, reasoning)
}

// llmPostMessages 发任意 system/user 消息并读完回复正文。调用方拿到非 200 响应时负责分类。
func llmPostMessages(ctx context.Context, hc *http.Client, endpoint string, a userKeyAccount, system, user string, reasoning bool) (*http.Response, []byte, error) {
	fail := func(kind string, err error) error { return &userKeyError{service: a.service, kind: kind, err: err} }
	release, err := llmLocalSlot(ctx, endpoint)
	if err != nil {
		return nil, nil, fmt.Errorf("llm: waiting for the local server: %w", err)
	}
	defer release()
	req, err := newLLMChatRequest(ctx, endpoint, a, system, user, reasoning)
	if err != nil {
		return nil, nil, fail(userKeyFailService, err)
	}
	resp, err := doHTTPTracked(hc, req)
	if err != nil {
		return nil, nil, fail(userKeyFailUnreachable, withoutRequestURL(err))
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, llmMaxReplyBytes))
	if err != nil {
		return nil, nil, fail(userKeyFailUnreachable, err)
	}
	return resp, body, nil
}

// llmPostChat 是给非翻译任务用的一次 Chat Completions。API 明确拒绝 reasoning_effort 时
// 去掉该字段重试一次,行为与翻译路径一致。
func llmPostChat(ctx context.Context, hc *http.Client, endpoint string, a userKeyAccount, system, user string) ([]byte, error) {
	reasoning := llmSendsReasoning(endpoint, a.model)
	resp, body, err := llmPostMessages(ctx, hc, endpoint, a, system, user, reasoning)
	if err == nil && reasoning && llmRejectsReasoning(resp.StatusCode, body) {
		log.Printf("llm: server does not take reasoning_effort, retrying without it")
		noteLLMNoReasoning(endpoint, a.model)
		resp, body, err = llmPostMessages(ctx, hc, endpoint, a, system, user, false)
	}
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		kind, code := llmStatusFailure(resp.StatusCode, body)
		return nil, &userKeyError{service: a.service, kind: kind, code: code}
	}
	return body, nil
}

// 发往本机地址时一块最多几行、几字节:一块的提示词加译文要装进 Ollama 默认的 4096 token 上下文,超了它不报错、丢掉前文接着生成。
// 见 10 章决策 114。
const (
	llmLocalMaxLines = 80
	llmLocalMaxBytes = 4000
)

// llmLocalSlots:发往本机地址的请求按 llmLocalQueueKey 排队,一次只发一个,轮到了才发、才开始计时;排队时上层时限到了按超时处理、
// 不冷却。进程内排完再排跨进程那把文件锁(llmLocalFileLock),「测试」是单独的进程。见 10 章决策 114。
var (
	llmLocalSlotsMu sync.Mutex
	llmLocalSlots   = map[string]chan struct{}{}
)

func llmLocalSlot(ctx context.Context, endpoint string) (release func(), err error) {
	key, ok := llmLocalQueueKey(endpoint)
	if !ok {
		return func() {}, nil
	}
	llmLocalSlotsMu.Lock()
	slot := llmLocalSlots[key]
	if slot == nil {
		slot = make(chan struct{}, 1)
		llmLocalSlots[key] = slot
	}
	llmLocalSlotsMu.Unlock()
	select {
	case slot <- struct{}{}:
	case <-ctx.Done():
		return nil, ctx.Err()
	}
	unlock, err := llmLocalFileLock(ctx, key)
	if err != nil {
		<-slot
		return nil, err
	}
	return func() { unlock(); <-slot }, nil
}

// llmLocalQueueKey:本机服务按哪个键排队。回环地址(localhost、127.0.0.1、::1,大小写、方括号不论)是同一台服务,并成一个
// 主机名,再加端口(没写按协议补默认端口)。不是本机地址时 ok 为 false。
func llmLocalQueueKey(endpoint string) (key string, ok bool) {
	u, err := neturl.Parse(endpoint)
	if err != nil || !guardIsLoopback(guardHost(u)) {
		return "", false
	}
	port := u.Port()
	if port == "" {
		port = "80"
		if strings.EqualFold(u.Scheme, "https") {
			port = "443"
		}
	}
	return "loopback:" + port, true
}

// llmLocalLockPoll:跨进程那把锁拿不到时隔多久再试。
const llmLocalLockPoll = 50 * time.Millisecond

// llmLocalFileLock 拿缓存目录下按 key 的哈希命名的跨进程锁。先拿闸门(.gate.lock)再拿锁、拿到就放开闸门:等着的那个占着闸门,
// 刚放开锁的进程要先过闸门,连着几块也不会把等着的饿死。缓存目录建不了、flock 用不了时只在进程内排。
func llmLocalFileLock(ctx context.Context, key string) (release func(), err error) {
	dir := cacheDir()
	if dir == "" || os.MkdirAll(dir, 0o755) != nil {
		return func() {}, nil
	}
	sum := sha256.Sum256([]byte(key))
	base := filepath.Join(dir, "llm-local-"+hex.EncodeToString(sum[:6]))
	gate, locked, err := flockFileWait(ctx, base+".gate.lock")
	if err != nil || !locked {
		return func() {}, err
	}
	defer gate.Close()
	f, locked, err := flockFileWait(ctx, base+".lock")
	if err != nil || !locked {
		return func() {}, err
	}
	return func() {
		_ = syscall.Flock(int(f.Fd()), syscall.LOCK_UN)
		f.Close()
	}, nil
}

// flockFileWait 打开 path 拿排他 flock,拿不到每 llmLocalLockPoll 再试,直到 ctx 结束。locked 为 false = 文件打不开或这里
// 不支持 flock,调用方当没有这把锁;拿到时关掉返回的文件就放开。
func flockFileWait(ctx context.Context, path string) (f *os.File, locked bool, err error) {
	f, err = os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, false, nil
	}
	for {
		ferr := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		switch {
		case ferr == nil:
			return f, true, nil
		case errors.Is(ferr, syscall.EINTR):
			continue
		case !errors.Is(ferr, syscall.EWOULDBLOCK):
			f.Close()
			return nil, false, nil
		}
		select {
		case <-ctx.Done():
			f.Close()
			return nil, false, ctx.Err()
		case <-time.After(llmLocalLockPoll):
		}
	}
}

// llmRejectsReasoning:400 / 422,错误信息或错误码提到 reasoning_effort(只看解析出的错误字段,不看整段正文:有的服务把请求原样
// 带回来,里面本来就有这个字段名)。
func llmRejectsReasoning(status int, body []byte) bool {
	if status != http.StatusBadRequest && status != http.StatusUnprocessableEntity {
		return false
	}
	ids, message := llmErrorDetail(body)
	return slices.ContainsFunc(append(ids, strings.ToLower(message)), func(s string) bool { return strings.Contains(s, "reasoning_effort") })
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
		"enforced_spend_limit_reached": true,
	}
	// Anthropic 的余额不足(400 invalid_request_error)、到了自设的用量上限(400)、到了账户等级的月度上限(429,不带
	// Retry-After,到下个月才恢复)。错误类型跟参数错、限流是同一个,只有正文分得开。
	llmQuotaMarkers = []string{"credit balance is too low", "reached your api usage limits", "reached your specified api usage limits",
		"reached your specified workspace api usage limits"}
	// 这个模型没开通或无权调用:通义千问、豆包回 403,换个模型名或去控制台开通就好,不是 Key 的错。智谱 1211 是 400 的模型不存在,
	// 正文是中文,下面按英文正文认「模型不存在」的那条认不出。
	llmModelIDs = map[string]bool{"model.accessdenied": true, "operationdenied.servicenotopen": true, "1211": true}
)

// llmStatusFailure 按状态码和错误正文归类。错误正文只取错误码、类型,不进错误文本:有的服务会把请求原样带回来。
//   - 错误码 / 类型说内容审核拒收 → llmFailRejected;
//   - 402(OpenRouter、DeepSeek 余额不足)、insufficient_quota(OpenAI 额度用完)、llmQuotaIDs、llmQuotaMarkers → quota;
//   - llmModelIDs → model;
//   - 服务不对所在地区开放(OpenAI 403 unsupported_country_region_territory,Gemini 400 User location is not supported,
//     Anthropic 403 Request not allowed)→ region;
//     要排在密钥判断前面:OpenAI 回的是 403,会被当成密钥错;
//   - 401 / 403,或者 400 的正文说密钥无效(Gemini 的兼容端点密钥错了回 400)→ auth;
//   - 其余 429 → rate;
//   - 404(地址或模型名不对,Ollama 没拉过的模型也是 404)、400 里说模型不存在 / 模型名无效、max_tokens 超了模型的输出上限 → model;
//   - 其余 → service。
//
// 错误码 / 类型 / 状态三个字段都看:Kimi 只写 type,豆包的 type 是 Forbidden 这类泛称、码在 code 里。
func llmStatusFailure(status int, body []byte) (kind, code string) {
	ids, message := llmErrorDetail(body)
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
	contains := func(subs ...string) bool {
		return slices.ContainsFunc(subs, func(sub string) bool { return strings.Contains(text, sub) })
	}
	badRequest := status == http.StatusBadRequest || status == http.StatusUnprocessableEntity
	switch {
	case rejected:
		return llmFailRejected, code
	case status == http.StatusPaymentRequired || contains("insufficient_quota", "insufficient balance") || contains(llmQuotaMarkers...) || hasID(llmQuotaIDs):
		return userKeyFailQuota, code
	case hasID(llmModelIDs):
		return userKeyFailModel, code
	case hasID(llmRegionIDs) || contains(llmRegionMarkers...) || status == http.StatusForbidden && contains(llmRegionForbiddenMarkers...):
		return userKeyFailRegion, code
	case status == http.StatusUnauthorized || status == http.StatusForbidden || badRequest && contains("api key", "api_key"):
		return userKeyFailAuth, code
	case status == http.StatusTooManyRequests:
		return userKeyFailRate, code
	// 只认「模型不存在 / 模型名无效」的说法:单有 model 和 invalid 太宽,「Invalid parameter: response_format is not supported with
	// this model」这种是参数问题,改模型名也没用。
	case status == http.StatusNotFound || badRequest && contains("model") && contains(llmModelMarkers...):
		return userKeyFailModel, code
	// 所选模型的输出上限比 llmAnthropicMaxTokens 小(Anthropic 回 400「max_tokens: 16000 > 8192, which is the maximum allowed…」),
	// 换个模型才行。见 10 章决策 116。
	case badRequest && contains("max_tokens") && contains(llmOutputCapMarkers...):
		return userKeyFailModel, code
	}
	return userKeyFailService, code
}

// llmRegionIDs / llmRegionMarkers:服务不对用户所在的国家或地区开放。
var (
	llmRegionIDs     = map[string]bool{"unsupported_country_region_territory": true}
	llmRegionMarkers = []string{"user location is not supported", "unsupported_country_region_territory", "country, region, or territory not supported",
		"unsupported countries, regions, or territories"}
	// 只在 403 时认:Anthropic 对不开放的地区回 403 {"type":"forbidden","message":"Request not allowed"},Key 没权限是另一种
	// permission_error。
	llmRegionForbiddenMarkers = []string{"request not allowed"}
	llmOutputCapMarkers       = []string{"maximum allowed number of output tokens"}
	llmModelMarkers           = []string{"not found", "not exist", "not_found", "unknown model", "invalid model", "invalid_model", "model_not_found",
		"not a valid model", "model is invalid", "model name is invalid", "no such model"}
)

// llmErrorDetail 从错误回复里取错误码 / 类型 / 状态(小写、去掉空的)和错误信息。
func llmErrorDetail(body []byte) (ids []string, message string) {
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
		// Anthropic 把同一类型下的具体原因写在这里(enforced_spend_limit_reached)。
		Details struct {
			ErrorCode string `json:"error_code"`
		} `json:"details"`
	}
	if len(e.Error) > 0 {
		if json.Unmarshal(e.Error, &detail) == nil {
			message = detail.Message
		} else {
			_ = json.Unmarshal(e.Error, &message)
		}
	} else {
		detail.Code, message = e.Code, e.Message
	}
	for _, id := range []string{detailCode(detail.Code), detail.Type, detail.Status, detail.Details.ErrorCode} {
		if id = strings.ToLower(strings.TrimSpace(id)); id != "" {
			ids = append(ids, id)
		}
	}
	return ids, message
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
