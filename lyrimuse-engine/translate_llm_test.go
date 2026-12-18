package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

const llmTestModel = "test-model"

// llmTestRequest 是假服务器收到的一次请求。
type llmTestRequest struct {
	Model           string              `json:"model"`
	Messages        []map[string]string `json:"messages"`
	Stream          *bool               `json:"stream"`
	ReasoningEffort *string             `json:"reasoning_effort"`
	Temperature     *float64            `json:"temperature"`
	ResponseFormat  any                 `json:"response_format"`
	MaxTokens       *int                `json:"max_tokens"`
	auth            string
	lines           []string
}

func readLLMTestRequest(t *testing.T, r *http.Request) llmTestRequest {
	t.Helper()
	var req llmTestRequest
	body, _ := io.ReadAll(r.Body)
	if err := json.Unmarshal(body, &req); err != nil || len(req.Messages) != 2 {
		t.Errorf("请求正文不对: %v %s", err, body)
		return req
	}
	var user struct {
		Lines []string `json:"lines"`
	}
	content := req.Messages[1]["content"]
	if i := strings.IndexByte(content, '{'); i < 0 || json.Unmarshal([]byte(content[i:]), &user) != nil {
		t.Errorf("用户消息里没有那份 JSON: %q", content)
	}
	req.lines, req.auth = user.Lines, r.Header.Get("Authorization")
	return req
}

// llmChatReply 拼一份 chat/completions 的回复;content 原样放进去(可以是字符串、null 或分段数组)。
func llmChatReply(content any, finish string) string {
	b, _ := json.Marshal(map[string]any{
		"id": "x", "object": "chat.completion",
		"choices": []any{map[string]any{"index": 0, "message": map[string]any{"role": "assistant", "content": content}, "finish_reason": finish}},
	})
	return string(b)
}

func llmLinesJSON(lines []string) string {
	b, _ := json.Marshal(map[string][]string{"lines": lines})
	return string(b)
}

// useFakeLLM 把大模型那一级指到假服务器(本机地址、不带密钥),列表里只开它;返回服务器地址。
func useFakeLLM(t *testing.T, key string, handler http.HandlerFunc) string {
	t.Helper()
	srv := httptest.NewServer(handler)
	prevAccount, prevFeatures := userKeyTranslateAccount, features()
	a, ok := llmAccount(srv.URL+"/v1", llmTestModel, key)
	if !ok {
		t.Fatalf("假服务器的账号凑不齐: %+v", a)
	}
	userKeyTranslateAccount = func(s string) (userKeyAccount, bool) { return a, s == userKeyServiceLLM }
	testUserKeyService = userKeyServiceLLM
	for _, s := range append(slices.Clone(userKeyServices), userKeyServiceLLM) {
		setTranslationEngine(s, s == userKeyServiceLLM)
	}
	resetUserKeyCooldowns()
	t.Cleanup(func() {
		srv.Close()
		llmNoReasoningMu.Lock()
		clear(llmNoReasoning)
		llmNoReasoningMu.Unlock()
		userKeyTranslateAccount = prevAccount
		setFeatures(prevFeatures)
		testUserKeyService = ""
		resetUserKeyCooldowns()
	})
	return srv.URL
}

// llmEcho 回一份「译:原文」的译文,行数照收到的。
func llmEcho(t *testing.T, calls *atomic.Int32) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		req := readLLMTestRequest(t, r)
		out := make([]string, len(req.lines))
		for i, l := range req.lines {
			out[i] = fakeTranslated("模:", l)
		}
		_, _ = io.WriteString(w, llmChatReply(llmLinesJSON(out), "stop"))
	}
}

// 地址规则:只收 https 和本机的 http,补上 /chat/completions;带账号密码、查询参数的不收。跟 App 侧
// TranslationLLM.chatEndpoint 共用样例 shared/testdata/translate-llm/endpoints.json。
func TestLLMChatEndpoint(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join("..", "shared", "testdata", "translate-llm", "endpoints.json"))
	if err != nil {
		t.Fatal(err)
	}
	var cases []struct {
		Endpoint string `json:"endpoint"`
		Chat     string `json:"chat"`
		Local    bool   `json:"local"`
		KeyHost  string `json:"keyHost"`
	}
	if err := json.Unmarshal(raw, &cases); err != nil || len(cases) < 10 {
		t.Fatalf("样例读不出: %v", err)
	}
	for _, tc := range cases {
		got := llmChatEndpoint(tc.Endpoint)
		if got != tc.Chat {
			t.Errorf("llmChatEndpoint(%q) = %q, want %q", tc.Endpoint, got, tc.Chat)
		}
		if local := got != "" && llmEndpointLocal(got); local != tc.Local {
			t.Errorf("llmEndpointLocal(%q) = %v", tc.Endpoint, local)
		}
		if host := llmKeyHost(tc.Endpoint); host != tc.KeyHost {
			t.Errorf("llmKeyHost(%q) = %q, want %q", tc.Endpoint, host, tc.KeyHost)
		}
	}
}

// 大模型密钥按主机分存:只用地址所在主机那一把;那个主机没存过、地址不合规时是空,不退回单独一把的旧键、
// 不借别的主机的;没打标记的旧配置照旧用单独一把。见 10 章决策 112。
func TestResolveLLMKeyPerHost(t *testing.T) {
	keys := `{"api.openai.com":" sk-openai ","api.deepseek.com":"sk-deepseek","":"sk-pending"}`
	for _, tc := range []struct{ name, file, want string }{
		{"取地址所在主机那一把", `{"translate_llm_key_scope":"host","translate_llm_endpoint":"https://API.openai.com/v1","translate_llm_keys":` + keys + `}`, "sk-openai"},
		{"那个主机没存过是空", `{"translate_llm_key_scope":"host","translate_llm_endpoint":"https://openrouter.ai/api/v1","translate_llm_keys":` + keys + `}`, ""},
		{"打了标记不读单独一把的旧键", `{"translate_llm_key_scope":"host","translate_llm_key":"sk-legacy","translate_llm_endpoint":"https://openrouter.ai/api/v1","translate_llm_keys":` + keys + `}`, ""},
		{"地址不合规不取待归属那一格、不退回旧键", `{"translate_llm_key_scope":"host","translate_llm_key":"sk-legacy","translate_llm_endpoint":"http://api.openai.com/v1","translate_llm_keys":` + keys + `}`, ""},
		{"没打标记照旧用单独一把", `{"translate_llm_key":"sk-legacy","translate_llm_endpoint":"https://openrouter.ai/api/v1","translate_llm_keys":` + keys + `}`, "sk-legacy"},
	} {
		if got := configFromBytes([]byte(tc.file)).TranslateLLMKey; got != tc.want {
			t.Errorf("%s: TranslateLLMKey = %q, want %q", tc.name, got, tc.want)
		}
	}
	// 那张表在钥匙串保险箱里,叠到文件上之后同样按主机取。
	vault := credentialVault{Config: map[string]json.RawMessage{"translate_llm_keys": json.RawMessage(keys)}}
	file := []byte(`{"translate_llm_key_scope":"host","translate_llm_endpoint":"https://api.deepseek.com/v1"}`)
	cfg := configFromBytes(overlayCredentials(file, vault))
	if cfg.TranslateLLMKey != "sk-deepseek" {
		t.Errorf("保险箱叠上来: TranslateLLMKey = %q", cfg.TranslateLLMKey)
	}
	if acct, ok := llmAccount(cfg.TranslateLLMEndpoint, "m", cfg.TranslateLLMKey); !ok || acct.key != "sk-deepseek" {
		t.Errorf("发请求用的账号: %+v %v", acct, ok)
	}
	// 换到一家没存过密钥的云端主机:账号凑不齐,不发请求。
	other := configFromBytes(overlayCredentials([]byte(`{"translate_llm_key_scope":"host","translate_llm_endpoint":"https://openrouter.ai/api/v1"}`), vault))
	if _, ok := llmAccount(other.TranslateLLMEndpoint, "m", other.TranslateLLMKey); ok {
		t.Errorf("没存过密钥的主机也凑齐了账号: %q", other.TranslateLLMKey)
	}
	// 当前地址以外的主机存的密钥同样登记进日志脱敏。
	if got := scrubSecrets("key sk-openai and sk-pending"); strings.Contains(got, "sk-openai") || strings.Contains(got, "sk-pending") {
		t.Errorf("别的主机的密钥没打码: %q", got)
	}
}

// 账号:本机地址不用密钥;发往别处要密钥;模型名必填。设置里的三项读进来、去掉首尾空白。
func TestLLMAccount(t *testing.T) {
	for _, tc := range []struct {
		name                 string
		endpoint, model, key string
		ok                   bool
	}{
		{"本机不用密钥", "http://localhost:11434/v1", "qwen3", "", true},
		{"云端要密钥", "https://api.openai.com/v1", "gpt-4o-mini", "", false},
		{"云端带密钥", "https://api.openai.com/v1", "gpt-4o-mini", "sk-1", true},
		{"没填模型", "http://localhost:11434/v1", " ", "", false},
		{"地址不合规", "http://example.com/v1", "m", "sk-1", false},
	} {
		if _, ok := llmAccount(tc.endpoint, tc.model, tc.key); ok != tc.ok {
			t.Errorf("%s: ok=%v", tc.name, ok)
		}
	}
	c := configFromBytes([]byte(`{"translate_llm_key":" sk-llm-key-000 ","translate_llm_endpoint":" https://api.openai.com/v1 ","translate_llm_model":" gpt-4o-mini "}`))
	a, ok := c.userKeyAccount(userKeyServiceLLM)
	if !ok || a != (userKeyAccount{service: "llm", key: "sk-llm-key-000", endpoint: "https://api.openai.com/v1/chat/completions", model: "gpt-4o-mini"}) {
		t.Errorf("config: %+v %v", a, ok)
	}
	if got := scrubSecrets("boom sk-llm-key-000"); strings.Contains(got, "llm-key-000") {
		t.Errorf("日志脱敏没认出大模型的密钥: %s", got)
	}
	if !credentialConfigKeys["translate_llm_key"] || credentialConfigKeys["translate_llm_endpoint"] || credentialConfigKeys["translate_llm_model"] {
		t.Error("只有密钥算凭据,地址和模型名不算")
	}
}

// 请求形状:标准的 chat/completions,不发 temperature、response_format;密钥走 Bearer,没有就不带这个头;只给本机地址发
// reasoning_effort=none;提示词写明目标语言和行数。
func TestLLMRequestShape(t *testing.T) {
	lines := []string{"きみのことがすき", "あいたいよ", "Tom & Jerry <3"}
	remote := userKeyAccount{service: userKeyServiceLLM, key: "sk-1", endpoint: "https://api.openai.com/v1/chat/completions", model: "gpt-4o-mini"}
	req, err := newLLMRequest(context.Background(), remote.endpoint, remote, lines, "zh-TW")
	if err != nil {
		t.Fatal(err)
	}
	if req.Method != http.MethodPost || req.URL.String() != remote.endpoint || req.Header.Get("Authorization") != "Bearer sk-1" ||
		req.Header.Get("Content-Type") != "application/json" {
		t.Errorf("请求头 / 地址不对: %s %s %v", req.Method, req.URL, req.Header)
	}
	got := readLLMTestRequest(t, req)
	if got.Model != "gpt-4o-mini" || got.Stream == nil || *got.Stream || got.Temperature != nil || got.ResponseFormat != nil ||
		got.ReasoningEffort != nil || got.MaxTokens != nil || !slices.Equal(got.lines, lines) {
		t.Errorf("正文不对: %+v", got)
	}
	system := got.Messages[0]["content"]
	if got.Messages[0]["role"] != "system" || got.Messages[1]["role"] != "user" ||
		!strings.Contains(system, "Traditional Chinese (zh-TW)") || !strings.Contains(system, "exactly 3 items") ||
		!strings.HasPrefix(got.Messages[1]["content"], "Translate these 3 lines into Traditional Chinese (zh-TW):\n{") ||
		!strings.HasSuffix(got.Messages[1]["content"], "}") {
		t.Errorf("提示词不对: %+v", got.Messages)
	}
	// & < > 原样写:转义成 \u0026 的话,模型会把转义码抄进译文。
	if user := got.Messages[1]["content"]; !strings.Contains(user, `"Tom & Jerry <3"`) || strings.Contains(user, `\u00`) {
		t.Errorf("歌词被转义了: %q", user)
	}

	local := userKeyAccount{service: userKeyServiceLLM, endpoint: "http://localhost:11434/v1/chat/completions", model: "qwen3:1.7b"}
	req, err = newLLMRequest(context.Background(), local.endpoint, local, lines, "xx")
	if err != nil {
		t.Fatal(err)
	}
	got = readLLMTestRequest(t, req)
	if req.Header.Get("Authorization") != "" || got.ReasoningEffort == nil || *got.ReasoningEffort != "none" ||
		!strings.Contains(got.Messages[0]["content"], "into xx.") {
		t.Errorf("本机请求不对: %v %+v", req.Header, got)
	}
}

// 本机服务不认 reasoning_effort(400 说 Unrecognized request argument):去掉它重发一次,这个地址加模型以后都不带;错误里没提到
// 这个字段(只是把请求原样带回来)的不重发。
func TestLLMRetriesWithoutReasoningEffort(t *testing.T) {
	var calls, withReasoning atomic.Int32
	echo := llmEcho(t, new(atomic.Int32))
	url := useFakeLLM(t, "", func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		body, _ := io.ReadAll(r.Body)
		if strings.Contains(string(body), `"reasoning_effort"`) {
			withReasoning.Add(1)
			w.WriteHeader(http.StatusBadRequest)
			_, _ = io.WriteString(w, `{"error":{"message":"Unrecognized request argument supplied: reasoning_effort","type":"invalid_request_error","param":null,"code":null}}`)
			return
		}
		r.Body = io.NopCloser(strings.NewReader(string(body)))
		echo(w, r)
	})
	for i, want := range []int32{2, 3} {
		got, err := userKeyTranslateLines(context.Background(), http.DefaultClient, userKeyServiceLLM, []string{"あいたい"}, "zh-CN")
		if err != nil || len(got) != 1 || calls.Load() != want || withReasoning.Load() != 1 {
			t.Fatalf("第 %d 次: got=%v err=%v calls=%d withReasoning=%d", i+1, got, err, calls.Load(), withReasoning.Load())
		}
	}
	if llmSendsReasoning(url+"/v1/chat/completions", llmTestModel) || !llmSendsReasoning(url+"/v1/chat/completions", "other-model") {
		t.Error("只记这个地址加这个模型")
	}

	var echoCalls atomic.Int32
	useFakeLLM(t, "", func(w http.ResponseWriter, r *http.Request) {
		echoCalls.Add(1)
		body, _ := io.ReadAll(r.Body)
		w.WriteHeader(http.StatusBadRequest)
		_, _ = io.WriteString(w, `{"error":{"message":"bad request","request":`+string(body)+`}}`)
	})
	_, err := userKeyTranslateLines(context.Background(), http.DefaultClient, userKeyServiceLLM, []string{"あいたい"}, "zh-CN")
	var failure *userKeyError
	if !errors.As(err, &failure) || failure.kind != userKeyFailService || echoCalls.Load() != 1 {
		t.Errorf("没提到这个字段不该重发: err=%v calls=%d", err, echoCalls.Load())
	}
}

// 读回复:各家、各种模型的几种写法都取得出译文;拒答、截断、读不出、行数不对算「这一块没翻出来」,不是 chat/completions 的形状
// 才算服务出错。
func TestParseLLMTranslation(t *testing.T) {
	two := []string{"一", "二"}
	plain := llmLinesJSON(two)
	for _, tc := range []struct {
		name     string
		body     string
		unusable string
		ok       bool
	}{
		{"标准", llmChatReply(plain, "stop"), "", true},
		{"围栏", llmChatReply("```json\n"+plain+"\n```", "stop"), "", true},
		{"前后多一句", llmChatReply("Here you go:\n"+plain+"\nEnjoy!", "stop"), "", true},
		{"前面的说明里带方括号", llmChatReply("Translation [zh-CN]:\n"+plain, "stop"), "", true},
		{"后面的说明里带括号", llmChatReply(plain+"\n(Names kept as-is.) [end]", "stop"), "", true},
		{"思考写在正文开头", llmChatReply("<think>\nThe user wants {\"lines\": [\"x\"]}...\n</think>\n\n"+plain, "stop"), "", true},
		{"思考放在单独的字段", `{"choices":[{"message":{"content":` + llmJSONString(plain) + `,"reasoning_content":"{\"lines\":[\"x\"]}"},"finish_reason":"stop"}]}`, "", true},
		{"直接回数组", llmChatReply(`["一","二"]`, "stop"), "", true},
		{"分段的 content", llmChatReply([]any{map[string]string{"type": "text", "text": plain}}, "stop"), "", true},
		{"行数不对", llmChatReply(llmLinesJSON([]string{"一二"}), "stop"), "1 lines for 2", true},
		{"多回了一行", llmChatReply(llmLinesJSON([]string{"一", "二", "三"}), "stop"), "3 lines for 2", true},
		{"思考没收尾、草稿里像是译文", llmChatReply("<think>\n"+plain, "stop"), "no lines in the reply", true},
		{"拒答", `{"choices":[{"message":{"content":null,"refusal":"I can't help with that."},"finish_reason":"stop"}]}`, "refused", true},
		{"内容过滤", llmChatReply(nil, "content_filter"), "refused", true},
		{"被截断", llmChatReply(`{"lines":["一","`, "length"), "cut off at the length limit", true},
		{"思考没写完就截断", llmChatReply("<think>\nhmm", "length"), "cut off at the length limit", true},
		{"没照格式回", llmChatReply("一\n二", "stop"), "no lines in the reply", true},
		{"数组里有不是字符串的", llmChatReply(`{"lines":["一",2]}`, "stop"), "no lines in the reply", true},
		{"没有 choices", `{"choices":[]}`, "", false},
		{"不是 JSON", `<html>502</html>`, "", false},
		{"content 是数字", `{"choices":[{"message":{"content":3},"finish_reason":"stop"}]}`, "", false},
	} {
		got, unusable, ok := parseLLMTranslation([]byte(tc.body), 2)
		if ok != tc.ok || unusable != tc.unusable {
			t.Errorf("%s: unusable=%q ok=%v", tc.name, unusable, ok)
			continue
		}
		if ok && unusable == "" && !slices.Equal(got, two) {
			t.Errorf("%s: got %q", tc.name, got)
		}
	}
}

func llmJSONString(v any) string {
	b, _ := json.Marshal(v)
	return string(b)
}

// 整首一次发出去,译文按行对回去;链上记的是这一级。
func TestChainLLMTranslatesWholeSongInOneRequest(t *testing.T) {
	var calls, google atomic.Int32
	useFakeGoogle(t, func(http.ResponseWriter, *http.Request) { google.Add(1) })
	useFakeLLM(t, "", llmEcho(t, &calls))
	res, err := machineTranslateLRCWithBase(context.Background(), http.DefaultClient, "http://127.0.0.1:1", userKeyTestLRC, "zh-CN", "", "")
	if err != nil || strings.Count(res.lrc, "模:") != 3 || calls.Load() != 1 || google.Load() != 0 || res.engines != "llm=3" {
		t.Errorf("err=%v calls=%d google=%d engines=%q\n%s", err, calls.Load(), google.Load(), res.engines, res.lrc)
	}
}

// 回了话但这一块不能用(行数不对、拒答、截断、没照格式、内容审核拒收):交给下一级,不冷却、不写状态文件,下一首照常先问它。
func TestChainLLMUnusableReplyFallsThroughWithoutCooldown(t *testing.T) {
	path := filepath.Join(t.TempDir(), "translate-status.json")
	setUserKeyStatusPath(path)
	t.Cleanup(func() { setUserKeyStatusPath("") })
	type rejected struct {
		status int
		body   string
	}
	for _, r := range []rejected{
		{200, llmChatReply(llmLinesJSON([]string{"只有一行"}), "stop")},
		{200, `{"choices":[{"message":{"content":null,"refusal":"no"},"finish_reason":"stop"}]}`},
		{200, llmChatReply(`{"lines":["一","`, "length")},
		{200, llmChatReply("Sorry, I only speak English.", "stop")},
		{400, `{"error":{"type":"content_filter","message":"The request was rejected because it was considered high risk"}}`},
		{400, `{"error":{"code":"data_inspection_failed","param":null,"message":"Input or output data may contain inappropriate content.","type":"data_inspection_failed"}}`},
		{400, `{"error":{"code":"1301","message":"系统检测到输入或生成内容可能包含不安全或敏感内容"}}`},
		{400, `{"error":{"code":"InputTextSensitiveContentDetected","message":"The request failed because the input text may contain sensitive information.","type":"BadRequest"}}`},
		{400, `{"error":{"code":"OutputTextSensitiveContentDetected","message":"The request failed because the output may contain sensitive information.","type":"BadRequest"}}`},
	} {
		reply := r.body
		var calls atomic.Int32
		useFakeLLM(t, "", func(w http.ResponseWriter, req *http.Request) {
			calls.Add(1)
			readLLMTestRequest(t, req)
			w.WriteHeader(r.status)
			_, _ = io.WriteString(w, reply)
		})
		setTranslationEngine(translationEngineGoogle, true)
		useFakeGoogle(t, func(w http.ResponseWriter, _ *http.Request) {
			_, _ = io.WriteString(w, googleReply(t, []string{"谷一", "谷二", "谷三"}))
		})
		for range 2 {
			res, err := machineTranslateLRCWithBase(context.Background(), http.DefaultClient, "http://127.0.0.1:1", userKeyTestLRC, "zh-CN", "", "")
			if err != nil || res.engines != "google=3" {
				t.Errorf("%.30s: Google 应接手: err=%v engines=%q", reply, err, res.engines)
			}
		}
		if calls.Load() != 2 {
			t.Errorf("%.30s: 不该冷却,两首都该先问它: calls=%d", reply, calls.Load())
		}
		if _, err := os.Stat(path); err == nil {
			t.Errorf("%.30s: 不该写状态文件", reply)
		}
	}
}

// 失败归类和冷却:跟自填密钥的几家同一套(冷却按账号记,状态文件只记要用户去改设置的几种)。
func TestLLMFailuresClassifyAndCoolDown(t *testing.T) {
	path := filepath.Join(t.TempDir(), "translate-status.json")
	setUserKeyStatusPath(path)
	t.Cleanup(func() { setUserKeyStatusPath("") })
	for _, tc := range []struct {
		name         string
		status       int
		header, body string
		kind         string
		cooldown     time.Duration
		statusFile   bool
	}{
		{"密钥错", 401, "", `{"error":{"message":"Incorrect API key provided: sk-xx","type":"invalid_request_error","code":"invalid_api_key"}}`, userKeyFailAuth, userKeyRejectCooldown, true},
		{"没权限", 403, "", `{"error":{"message":"x"}}`, userKeyFailAuth, userKeyRejectCooldown, true},
		{"Gemini 兼容端点密钥无效(包在数组里)", 400, "", `[{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}]`, userKeyFailAuth, userKeyRejectCooldown, true},
		{"密钥无效(不包数组)", 400, "", `{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}`, userKeyFailAuth, userKeyRejectCooldown, true},
		{"余额不足", 402, "", `{"error":{"message":"Insufficient Balance"}}`, userKeyFailQuota, userKeyRejectCooldown, true},
		{"OpenAI 额度用完", 429, "", `{"error":{"message":"You exceeded your current quota","type":"insufficient_quota","code":"insufficient_quota"}}`, userKeyFailQuota, userKeyRejectCooldown, true},
		{"限流带 Retry-After", 429, "7", `{"error":{"message":"Rate limit reached","code":"rate_limit_exceeded"}}`, userKeyFailRate, 7 * time.Second, false},
		{"限流", 429, "", `{"error":{"message":"Resource has been exhausted (e.g. check quota). api key"}}`, userKeyFailRate, userKeyRateCooldown, false},
		{"模型名不对", 404, "", `{"error":{"message":"The model 'gpt-9' does not exist","code":"model_not_found"}}`, userKeyFailModel, userKeyRejectCooldown, true},
		{"Ollama 没拉过的模型", 404, "", `{"error":{"message":"model \"qwen9\" not found, try pulling it first","type":"api_error"}}`, userKeyFailModel, userKeyRejectCooldown, true},
		{"400 说模型无效", 400, "", `{"error":{"message":"Invalid model name","code":"invalid_model"}}`, userKeyFailModel, userKeyRejectCooldown, true},
		{"错误正文是一句话", 400, "", `{"error":"model 'x' not found"}`, userKeyFailModel, userKeyRejectCooldown, true},
		{"通义千问 密钥错", 401, "", `{"error":{"message":"Incorrect API key provided.","type":"invalid_request_error","param":null,"code":"invalid_api_key"}}`, userKeyFailAuth, userKeyRejectCooldown, true},
		{"智谱 密钥错(数字业务码、中文正文)", 401, "", `{"error":{"code":"1000","message":"身份验证失败"}}`, userKeyFailAuth, userKeyRejectCooldown, true},
		{"Kimi 模型不存在", 404, "", `{"error":{"message":"模型不存在，或当前账号无权限访问该模型","type":"resource_not_found_error"}}`, userKeyFailModel, userKeyRejectCooldown, true},
		{"通义千问 限流", 429, "", `{"error":{"message":"Requests rate limit exceeded, please try again later.","code":"limit_requests"}}`, userKeyFailRate, userKeyRateCooldown, false},
		{"通义千问 欠费(400)", 400, "", `{"error":{"code":"Arrearage","param":null,"message":"Access denied, please make sure your account is in good standing.","type":"Arrearage"}}`, userKeyFailQuota, userKeyRejectCooldown, true},
		{"通义千问 欠费(403)", 403, "", `{"error":{"code":"Arrearage","param":null,"message":"Access denied, please make sure your account is in good standing.","type":"Arrearage"}}`, userKeyFailQuota, userKeyRejectCooldown, true},
		{"通义千问 欠费(不包 error)", 400, "", `{"code":"Arrearage","param":null,"message":"Access denied, please make sure your account is in good standing.","type":"Arrearage"}`, userKeyFailQuota, userKeyRejectCooldown, true},
		{"通义千问 免费额度用完", 403, "", `{"error":{"code":"AllocationQuota.FreeTierOnly","message":"The free tier of the model has been exhausted.","type":"AllocationQuota.FreeTierOnly"}}`, userKeyFailQuota, userKeyRejectCooldown, true},
		{"通义千问 预算用完", 429, "", `{"error":{"code":"BudgetLimitExceeded","message":"The budget configured in Budget Management has been exhausted."}}`, userKeyFailQuota, userKeyRejectCooldown, true},
		{"通义千问 无权调这个模型", 403, "", `{"error":{"code":"Model.AccessDenied","message":"Model access denied.","type":"Model.AccessDenied"}}`, userKeyFailModel, userKeyRejectCooldown, true},
		{"Kimi 欠费或额度不足(只有 type)", 429, "", `{"error":{"type":"exceeded_current_quota_error","message":"x"}}`, userKeyFailQuota, userKeyRejectCooldown, true},
		{"Kimi 过载", 429, "", `{"error":{"type":"engine_overloaded_error","message":"The engine is currently overloaded, please try again later"}}`, userKeyFailRate, userKeyRateCooldown, false},
		{"智谱 欠费(429 业务码 1113)", 429, "", `{"error":{"code":"1113","message":"您的账户已欠费，请充值后重试"}}`, userKeyFailQuota, userKeyRejectCooldown, true},
		{"智谱 模型不存在(业务码 1211、中文正文)", 400, "", `{"error":{"code":"1211","message":"模型不存在，请检查模型代码"}}`, userKeyFailModel, userKeyRejectCooldown, true},
		{"智谱 限流", 429, "", `{"error":{"code":"1302","message":"您的账户已达到速率限制，请您控制请求频率"}}`, userKeyFailRate, userKeyRateCooldown, false},
		{"硅基流动 模型不存在(不包在 error 里)", 400, "", `{"code":20012,"message":"Model does not exist. Please check it carefully.","data":null}`, userKeyFailModel, userKeyRejectCooldown, true},
		{"豆包 欠费", 403, "", `{"error":{"code":"AccountOverdueError","message":"The request failed because your account has an overdue balance. Request ID: 0217","param":"","type":"Forbidden"}}`, userKeyFailQuota, userKeyRejectCooldown, true},
		{"豆包 账单逾期", 403, "", `{"error":{"code":"OperationDenied.ServiceOverdue","message":"Operation is denied because your account balance is overdue","type":"Forbidden"}}`, userKeyFailQuota, userKeyRejectCooldown, true},
		{"豆包 免费试用额度用完", 429, "", `{"error":{"code":"QuotaExceeded","message":"Your account [x] has exhausted its free trial quota for the [m] model. Request ID: 0217","type":"TooManyRequests"}}`, userKeyFailQuota, userKeyRejectCooldown, true},
		{"豆包 到了自设的用量上限", 429, "", `{"error":{"code":"SetLimitExceeded","message":"Your account [x] has reached the set usage limit for the [m] model, and the model service has been paused.","type":"TooManyRequests"}}`, userKeyFailQuota, userKeyRejectCooldown, true},
		{"豆包 模型服务没开通(403)", 403, "", `{"error":{"code":"OperationDenied.ServiceNotOpen","message":"Operation is denied because the model service is unavailable","type":"Forbidden"}}`, userKeyFailModel, userKeyRejectCooldown, true},
		{"豆包 限流", 429, "", `{"error":{"code":"RateLimitExceeded.EndpointRPMExceeded","message":"The Requests Per Minute (RPM) limit of the associated endpoint for your account has been exceeded. Request ID: 0217","type":"TooManyRequests"}}`, userKeyFailRate, userKeyRateCooldown, false},
		{"豆包 密钥错", 401, "", `{"error":{"code":"AuthenticationError","message":"The API key or AK/SK in the request is missing or invalid. Request ID: 0217","type":"Unauthorized"}}`, userKeyFailAuth, userKeyRejectCooldown, true},
		{"400 别的", 400, "", `{"error":{"message":"This model's maximum context length is 8192 tokens","code":"context_length_exceeded"}}`, userKeyFailService, userKeyCooldown, false},
		{"400 参数不支持这个模型(不是模型名错)", 400, "", `{"error":{"message":"Invalid parameter: 'response_format' of type 'json_object' is not supported with this model.","type":"invalid_request_error","param":"response_format","code":null}}`, userKeyFailService, userKeyCooldown, false},
		{"400 模型名无效(只有 message)", 400, "", `{"error":{"message":"invalid model ID"}}`, userKeyFailModel, userKeyRejectCooldown, true},
		{"OpenAI 地区不支持(403)", 403, "", `{"error":{"code":"unsupported_country_region_territory","message":"Country, region, or territory not supported","param":null,"type":"request_forbidden"}}`, userKeyFailRegion, userKeyRejectCooldown, true},
		{"Gemini 地区不支持(400、包在数组里)", 400, "", `[{"error":{"code":400,"message":"User location is not supported for the API use.","status":"FAILED_PRECONDITION"}}]`, userKeyFailRegion, userKeyRejectCooldown, true},
		// Anthropic 的 OpenAI 兼容层:错误包成 OpenAI 的样子,原生的错误类型放在 code 里;地区不可用两种包法都要认。见 10 章决策 116。
		{"Claude 密钥错", 401, "", `{"error":{"code":"authentication_error","message":"Invalid Anthropic API Key","type":"invalid_request_error","param":null}}`, userKeyFailAuth, userKeyRejectCooldown, true},
		{"Claude Key 没权限", 403, "", `{"error":{"code":"permission_error","message":"Your API key does not have permission to use the specified resource.","type":"invalid_request_error","param":null}}`, userKeyFailAuth, userKeyRejectCooldown, true},
		{"Claude max_tokens 超了模型的输出上限(兼容层包法)", 400, "", `{"error":{"code":"invalid_request_error","message":"max_tokens: 16000 > 8192, which is the maximum allowed number of output tokens for claude-3-5-haiku-20241022","type":"invalid_request_error","param":null}}`, userKeyFailModel, userKeyRejectCooldown, true},
		{"Claude max_tokens 超了模型的输出上限(原生包法)", 400, "", `{"type":"error","error":{"type":"invalid_request_error","message":"max_tokens: 16000 > 4096, which is the maximum allowed number of output tokens for claude-3-haiku-20240307"}}`, userKeyFailModel, userKeyRejectCooldown, true},
		{"别的 max_tokens 参数错仍算服务出错", 400, "", `{"error":{"message":"max_tokens: Input should be a valid integer","type":"invalid_request_error"}}`, userKeyFailService, userKeyCooldown, false},
		{"Claude 地区不可用(原生包法)", 403, "", `{"error":{"type":"forbidden","message":"Request not allowed"}}`, userKeyFailRegion, userKeyRejectCooldown, true},
		{"Claude 地区不可用(兼容层包法)", 403, "", `{"error":{"code":"forbidden","message":"Request not allowed","type":"invalid_request_error","param":null}}`, userKeyFailRegion, userKeyRejectCooldown, true},
		{"Claude 余额不足(400)", 400, "", `{"error":{"code":"invalid_request_error","message":"Your credit balance is too low to access the Anthropic API. Please go to Plans & Billing to upgrade or purchase credits.","type":"invalid_request_error","param":null}}`, userKeyFailQuota, userKeyRejectCooldown, true},
		{"Claude 到了自设的用量上限(400)", 400, "", `{"error":{"code":"invalid_request_error","message":"You have reached your specified API usage limits. You will regain access on 2027-01-01 at 00:00 UTC.","type":"invalid_request_error","param":null}}`, userKeyFailQuota, userKeyRejectCooldown, true},
		{"Claude 到了工作区自设的用量上限(400)", 400, "", `{"error":{"code":"invalid_request_error","message":"You have reached your specified workspace API usage limits. You will regain access on 2027-01-01 at 00:00 UTC.","type":"invalid_request_error","param":null}}`, userKeyFailQuota, userKeyRejectCooldown, true},
		{"Claude 到了月度上限(429,只有正文分得开)", 429, "", `{"error":{"code":"rate_limit_error","message":"You have reached your API usage limits: your organization has crossed its monthly API usage threshold, set based on your organization's API tier. You will regain access on 2027-01-01 at 00:00 UTC.","type":"rate_limit_error","param":null}}`, userKeyFailQuota, userKeyRejectCooldown, true},
		{"Claude 到了月度上限(429,原生包法带 details)", 429, "", `{"type":"error","error":{"type":"rate_limit_error","message":"x","details":{"error_code":"enforced_spend_limit_reached"}},"request_id":"req_1"}`, userKeyFailQuota, userKeyRejectCooldown, true},
		{"Claude 限流", 429, "12", `{"error":{"code":"rate_limit_error","message":"This request would exceed the rate limit for your organization of 50 requests per minute.","type":"rate_limit_error","param":null}}`, userKeyFailRate, 12 * time.Second, false},
		{"Claude 模型名不对", 404, "", `{"error":{"code":"not_found_error","message":"model: claude-haiku-9","type":"invalid_request_error","param":null}}`, userKeyFailModel, userKeyRejectCooldown, true},
		{"Claude 参数不收(不是模型名错)", 400, "", `{"error":{"code":"invalid_request_error","message":"temperature: values below 1 are not supported for this model","type":"invalid_request_error","param":null}}`, userKeyFailService, userKeyCooldown, false},
		{"Claude 过载(529)", 529, "", `{"error":{"code":"overloaded_error","message":"Overloaded","type":"api_error","param":null}}`, userKeyFailService, userKeyCooldown, false},
		{"400 正文说 Request not allowed(不是 403,不算地区)", 400, "", `{"error":{"message":"Request not allowed: unsupported parameter"}}`, userKeyFailService, userKeyCooldown, false},
		{"Bedrock 地区不可用(400)", 400, "", `{"message":"Access to Anthropic models is not allowed from unsupported countries, regions, or territories."}`, userKeyFailRegion, userKeyRejectCooldown, true},
		{"5xx", 503, "", "", userKeyFailService, userKeyCooldown, false},
		{"跳转不跟", 307, "", "", userKeyFailService, userKeyCooldown, false},
		{"返回形状不对", 200, "", "<html>ok</html>", userKeyFailService, userKeyCooldown, false},
	} {
		var calls atomic.Int32
		useFakeLLM(t, "sk-llm-test-0000", func(w http.ResponseWriter, _ *http.Request) {
			calls.Add(1)
			if tc.header != "" {
				w.Header().Set("Retry-After", tc.header)
			}
			if tc.status == 307 {
				w.Header().Set("Location", "/elsewhere")
			}
			w.WriteHeader(tc.status)
			_, _ = io.WriteString(w, tc.body)
		})
		clearUserKeyStatus()
		_, err := userKeyTranslateLines(context.Background(), http.DefaultClient, userKeyServiceLLM, []string{"a"}, "zh-CN")
		var failure *userKeyError
		if !errors.As(err, &failure) || failure.kind != tc.kind || failure.cooldown() != tc.cooldown {
			t.Errorf("%s: err=%v", tc.name, err)
			continue
		}
		if strings.Contains(err.Error(), "sk-") || strings.Contains(err.Error(), "Incorrect") {
			t.Errorf("%s: 错误文本带了响应正文: %v", tc.name, err)
		}
		if _, err := userKeyTranslateLines(context.Background(), http.DefaultClient, userKeyServiceLLM, []string{"a"}, "zh-CN"); !errors.Is(err, errUserKeyCooling) || calls.Load() != 1 {
			t.Errorf("%s: 冷却期间不该再请求: err=%v calls=%d", tc.name, err, calls.Load())
		}
		if _, err := os.Stat(path); (err == nil) != tc.statusFile {
			t.Errorf("%s: 状态文件 写了=%v", tc.name, err == nil)
		}
		// 写了状态文件的几种:App 撤掉文件(「测试」用存着的设置测通了)后冷却当场解除。
		if tc.statusFile {
			if err := os.Remove(path); err != nil {
				t.Fatal(err)
			}
			if _, err := userKeyTranslateLines(context.Background(), http.DefaultClient, userKeyServiceLLM, []string{"a"}, "zh-CN"); errors.Is(err, errUserKeyCooling) || calls.Load() != 2 {
				t.Errorf("%s: 状态文件撤掉后冷却应解除: err=%v calls=%d", tc.name, err, calls.Load())
			}
		}
	}
}

// 换了模型名(或地址、密钥):旧的冷却不作数,状态文件撤掉。
func TestLLMCooldownFollowsAccount(t *testing.T) {
	path := filepath.Join(t.TempDir(), "translate-status.json")
	setUserKeyStatusPath(path)
	t.Cleanup(func() { setUserKeyStatusPath("") })
	var calls atomic.Int32
	base := useFakeLLM(t, "", func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		if readLLMTestRequest(t, r).Model == llmTestModel {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		_, _ = io.WriteString(w, llmChatReply(llmLinesJSON([]string{"译"}), "stop"))
	})
	if _, err := userKeyTranslateLines(context.Background(), http.DefaultClient, userKeyServiceLLM, []string{"a"}, "zh-CN"); err == nil {
		t.Fatal("模型名不对应该失败")
	}
	a, _ := llmAccount(base+"/v1", "other-model", "")
	userKeyTranslateAccount = func(string) (userKeyAccount, bool) { return a, true }
	got, err := userKeyTranslateLines(context.Background(), http.DefaultClient, userKeyServiceLLM, []string{"a"}, "zh-CN")
	if err != nil || !slices.Equal(got, []string{"译"}) || calls.Load() != 2 {
		t.Errorf("换了模型名应立刻再试: err=%v got=%q calls=%d", err, got, calls.Load())
	}
	noteUserKeyFailure(&userKeyError{service: userKeyServiceLLM, kind: userKeyFailModel})
	applyConfigChange(&config{TranslateLLMModel: "a"}, &config{TranslateLLMModel: "b"})
	if _, err := os.Stat(path); err == nil {
		t.Error("换了模型名应删掉状态文件")
	}
	noteUserKeyFailure(&userKeyError{service: userKeyServiceLLM, kind: userKeyFailAuth})
	applyConfigChange(&config{TranslateLLMEndpoint: "a"}, &config{TranslateLLMEndpoint: "b"})
	if _, err := os.Stat(path); err == nil {
		t.Error("换了地址应删掉状态文件")
	}
}

// 超时:这一级用自己的等待上限(本机模型慢),不被 translateClient 的 15 秒截断;上层的截止时间照样管用,超时不算服务的错。
func TestLLMTimeouts(t *testing.T) {
	var calls atomic.Int32
	slow := make(chan struct{})
	t.Cleanup(func() { close(slow) })
	delay := 300 * time.Millisecond
	useFakeLLM(t, "", func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		readLLMTestRequest(t, r)
		select {
		case <-time.After(delay):
		case <-slow:
		}
		_, _ = io.WriteString(w, llmChatReply(llmLinesJSON([]string{"译"}), "stop"))
	})
	short := &http.Client{Timeout: 100 * time.Millisecond}
	if got, err := userKeyTranslateLines(context.Background(), short, userKeyServiceLLM, []string{"a"}, "zh-CN"); err != nil || !slices.Equal(got, []string{"译"}) {
		t.Errorf("客户端的短超时应放宽到 llmRequestTimeout: err=%v got=%q", err, got)
	}
	delay = 5 * time.Second
	ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
	defer cancel()
	if _, err := userKeyTranslateLines(ctx, short, userKeyServiceLLM, []string{"a"}, "zh-CN"); err == nil || ctx.Err() == nil {
		t.Errorf("上层截止时间到了应放弃: %v", err)
	}
	if err := userKeyCooling(mustLLMAccount(t), "zh-CN", time.Now()); err != nil {
		t.Errorf("上层超时不是这家服务的问题,不该冷却: %v", err)
	}
}

func mustLLMAccount(t *testing.T) userKeyAccount {
	t.Helper()
	a, ok := userKeyTranslateAccount(userKeyServiceLLM)
	if !ok {
		t.Fatal("没有大模型账号")
	}
	return a
}

// 「测试」:通了回 OK;回了话但没照格式回报 format;没填模型名、地址不合规报 model;云端没填密钥报 auth。
func TestTestTranslationServiceLLM(t *testing.T) {
	ctx := context.Background()
	var calls atomic.Int32
	ok := httptest.NewServer(llmEcho(t, &calls))
	defer ok.Close()
	got := testTranslationService(ctx, http.DefaultClient, translationTestRequest{Service: "llm", Target: "zh", LLMEndpoint: ok.URL + "/v1", LLMModel: "m"})
	if !got.OK || strings.Join(got.Lines, "") != fakeTranslated("模:", "Good morning") {
		t.Errorf("本机通了: %+v", got)
	}
	prose := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, llmChatReply("早上好", "stop"))
	}))
	defer prose.Close()
	if got := testTranslationService(ctx, http.DefaultClient, translationTestRequest{Service: "llm", Target: "zh", LLMEndpoint: prose.URL, LLMModel: "m"}); got.Kind != userKeyFailFormat {
		t.Errorf("没照格式回: %+v", got)
	}
	for _, tc := range []struct {
		name string
		req  translationTestRequest
		kind string
	}{
		{"没填模型名", translationTestRequest{Service: "llm", LLMEndpoint: ok.URL}, userKeyFailModel},
		{"地址不合规", translationTestRequest{Service: "llm", Key: "sk-1", LLMEndpoint: "http://example.com/v1", LLMModel: "m"}, userKeyFailModel},
		{"云端没填密钥", translationTestRequest{Service: "llm", LLMEndpoint: "https://api.openai.com/v1", LLMModel: "m"}, userKeyFailAuth},
	} {
		if got := testTranslationService(ctx, http.DefaultClient, tc.req); got.OK || got.Kind != tc.kind {
			t.Errorf("%s: %+v", tc.name, got)
		}
	}
	// 调试用的回环地址盖过设置里的地址:密钥不会发到设置里那个云端地址去。
	before := calls.Load()
	got = testTranslationService(ctx, http.DefaultClient, translationTestRequest{Service: "llm", Key: "sk-1", Target: "zh",
		LLMEndpoint: "https://api.openai.com/v1", LLMModel: "m", Endpoint: ok.URL + "/v1"})
	if !got.OK || calls.Load() != before+1 {
		t.Errorf("调试地址: %+v calls=%d", got, calls.Load())
	}
	if translationTestTimeoutFor("llm") != llmTestTimeout+llmRequestTimeout || translationTestTimeoutFor("deepl") != translationTestTimeout {
		t.Error("大模型的「测试」等得久(含排在本机服务后面那一次),别家照旧")
	}
	// 对方在错误码里回显密钥:回给 App 的错误码里换掉。
	const key = "sk-echo-0123456789"
	echo := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusUnauthorized)
		_, _ = io.WriteString(w, `{"error":{"code":"bad key `+key+`"}}`)
	}))
	defer echo.Close()
	got = testTranslationService(ctx, http.DefaultClient, translationTestRequest{Service: "llm", Key: key, Target: "zh",
		LLMEndpoint: echo.URL + "/v1", LLMModel: "m"})
	if got.Kind != userKeyFailAuth || strings.Contains(got.Code, key) || !strings.Contains(got.Code, redactedMark) {
		t.Errorf("回显的密钥: %+v", got)
	}
}

// 出站闸:用户填的主机上 OpenAI 兼容接口的 POST 按只读查询过闸(按主机限速、429 后冷却);别的路径的 POST 不算。
func TestGuardReadOnlyPOSTLLM(t *testing.T) {
	for url, want := range map[string]bool{
		"https://api.openai.com/v1/chat/completions":                               true,
		"https://generativelanguage.googleapis.com/v1beta/openai/chat/completions": true,
		"https://api.example.com/v1/embeddings":                                    false,
		"https://api.example.com/v1/chat/completions/x":                            false,
	} {
		req := httptest.NewRequest(http.MethodPost, url, nil)
		if got := guardReadOnlyPOST(req); got != want {
			t.Errorf("%s: %v", url, got)
		}
	}
}

// 一首歌分成两块、其中一块读不出译文(前一块、后一块各试一次):翻成的照收,没翻成的那几行留给 Google,读不出的那块后面的块
// 照翻,也不按 1/3 门槛提前收下残缺的译文。
func TestChainLLMUnusableChunkLeavesItsLinesToNextEngine(t *testing.T) {
	path := filepath.Join(t.TempDir(), "translate-status.json")
	setUserKeyStatusPath(path)
	t.Cleanup(func() { setUserKeyStatusPath("") })
	// 假服务在 127.0.0.1,按本机地址分块:一块最多 llmLocalMaxLines 行,分成 llmLocalMaxLines + 10 两块
	n := llmLocalMaxLines + 10
	var lrc strings.Builder
	for i := range n {
		fmt.Fprintf(&lrc, "[%02d:%02d.00]line number %d\n", i/60, i%60, i)
	}
	for _, badFirst := range []bool{false, true} {
		useFakeLLM(t, "", func(w http.ResponseWriter, r *http.Request) {
			req := readLLMTestRequest(t, r)
			if (len(req.lines) > llmLocalMaxLines/2) == badFirst {
				_, _ = io.WriteString(w, llmChatReply("Sorry, I only speak English.", "stop"))
				return
			}
			out := make([]string, len(req.lines))
			for i, l := range req.lines {
				out[i] = fakeTranslated("模:", l)
			}
			_, _ = io.WriteString(w, llmChatReply(llmLinesJSON(out), "stop"))
		})
		setTranslationEngine(translationEngineGoogle, true)
		var google atomic.Int32
		useFakeGoogle(t, func(w http.ResponseWriter, r *http.Request) {
			google.Add(1)
			_ = r.ParseForm()
			lines := strings.Split(r.FormValue("q"), "\n")
			out := make([]string, len(lines))
			for i, l := range lines {
				out[i] = fakeTranslated("谷:", l)
			}
			_, _ = io.WriteString(w, googleReply(t, out))
		})
		wantLLM := llmLocalMaxLines
		if badFirst {
			wantLLM = 10
		}
		res, err := machineTranslateLRCWithBase(context.Background(), http.DefaultClient, "http://127.0.0.1:1", lrc.String(), "zh-CN", "", "")
		if err != nil || strings.Count(res.lrc, "模:") != wantLLM || strings.Count(res.lrc, "谷:") != n-wantLLM || google.Load() == 0 {
			t.Errorf("badFirst=%v: err=%v google=%d 模=%d 谷=%d engines=%q", badFirst, err, google.Load(),
				strings.Count(res.lrc, "模:"), strings.Count(res.lrc, "谷:"), res.engines)
		}
		if _, err := os.Stat(path); err == nil {
			t.Errorf("badFirst=%v: 读不出译文不该写状态文件", badFirst)
		}
	}
}

// 只开着大模型、它回了话却读不出译文:服务是通的,按这首没翻出来交回,不按服务不可用推迟。
func TestChainLLMUnusableReplyIsNotServiceDown(t *testing.T) {
	useFakeLLM(t, "", func(w http.ResponseWriter, r *http.Request) {
		readLLMTestRequest(t, r)
		_, _ = io.WriteString(w, llmChatReply("Sorry, I only speak English.", "stop"))
	})
	res, err := machineTranslateLRCWithBase(context.Background(), http.DefaultClient, "http://127.0.0.1:1", userKeyTestLRC, "zh-CN", "", "")
	if errors.Is(err, errTranslateServiceDown) || res.lrc != "" {
		t.Errorf("读不出译文不算服务不可用: err=%v res=%+v", err, res)
	}
}

// 本机服务(Ollama 默认)一次只算一个请求,后来的在服务端排队。引擎这边按主机排好队再发,每个请求的超时从发出去才开始算:
// 换歌后新歌的请求排在旧歌后面,不会因为排队超时被当成连不上冷却。排队时上层时限到了,按上层超时处理,不冷却。
func TestLLMLocalRequestsQueueInEngine(t *testing.T) {
	const work = 400 * time.Millisecond
	var serverBusy sync.Mutex
	var inFlight, maxInFlight atomic.Int32
	started := make(chan struct{}, 4)
	useFakeLLM(t, "", func(w http.ResponseWriter, r *http.Request) {
		n := inFlight.Add(1)
		defer inFlight.Add(-1)
		for m := maxInFlight.Load(); n > m && !maxInFlight.CompareAndSwap(m, n); m = maxInFlight.Load() {
		}
		req := readLLMTestRequest(t, r)
		started <- struct{}{}
		serverBusy.Lock() // 跟 Ollama 一样一次只算一个
		time.Sleep(work)
		serverBusy.Unlock()
		out := make([]string, len(req.lines))
		for i, l := range req.lines {
			out[i] = fakeTranslated("模:", l)
		}
		_, _ = io.WriteString(w, llmChatReply(llmLinesJSON(out), "stop"))
	})
	// 单次请求的超时比一个请求的活长、比两个短:排在服务端队列里就会超时。
	hc := &http.Client{Transport: &http.Transport{ResponseHeaderTimeout: work + 200*time.Millisecond}}
	waitStarted := func() {
		t.Helper()
		select {
		case <-started:
		case <-time.After(5 * time.Second):
			t.Fatal("旧歌的请求没发到服务")
		}
	}
	errs := make(chan error, 1)
	go func() {
		_, err := userKeyTranslateLines(context.Background(), hc, userKeyServiceLLM, []string{"旧歌"}, "zh-CN")
		errs <- err
	}()
	waitStarted()
	got, err := userKeyTranslateLines(context.Background(), hc, userKeyServiceLLM, []string{"新歌"}, "zh-CN")
	if err != nil || !slices.Equal(got, []string{fakeTranslated("模:", "新歌")}) {
		t.Errorf("新歌排在旧歌后面也该翻出来: got=%q err=%v", got, err)
	}
	if err := <-errs; err != nil {
		t.Errorf("旧歌: %v", err)
	}
	if n := maxInFlight.Load(); n != 1 {
		t.Errorf("发往本机的请求同时有 %d 个", n)
	}
	if err := userKeyCooling(mustLLMAccount(t), "zh-CN", time.Now()); err != nil {
		t.Errorf("不该冷却: %v", err)
	}

	for len(started) > 0 {
		<-started
	}
	resetUserKeyCooldowns()
	go func() {
		_, err := userKeyTranslateLines(context.Background(), hc, userKeyServiceLLM, []string{"旧歌"}, "zh-CN")
		errs <- err
	}()
	waitStarted()
	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()
	if _, err := userKeyTranslateLines(ctx, hc, userKeyServiceLLM, []string{"新歌"}, "zh-CN"); err == nil || ctx.Err() == nil {
		t.Errorf("排着队时上层时限到了应放弃: %v", err)
	}
	if err := userKeyCooling(mustLLMAccount(t), "zh-CN", time.Now()); err != nil {
		t.Errorf("排队时上层超时不是这家服务的问题,不该冷却: %v", err)
	}
	if err := <-errs; err != nil {
		t.Errorf("旧歌: %v", err)
	}
}

// 发往本机时一块最多 llmLocalMaxLines 行、llmLocalMaxBytes 字节:Ollama 默认 4096 token 的上下文装不下整首长歌加译文,
// 装不下时它丢掉前一半上下文接着生成。
func TestLLMLocalChunkFitsDefaultContext(t *testing.T) {
	var calls atomic.Int32
	var mu sync.Mutex
	var sizes [][2]int
	useFakeLLM(t, "", func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		req := readLLMTestRequest(t, r)
		n := 0
		for _, l := range req.lines {
			n += len(l) + 1
		}
		mu.Lock()
		sizes = append(sizes, [2]int{len(req.lines), n})
		mu.Unlock()
		out := make([]string, len(req.lines))
		for i, l := range req.lines {
			out[i] = fakeTranslated("模:", l)
		}
		_, _ = io.WriteString(w, llmChatReply(llmLinesJSON(out), "stop"))
	})
	var lines []string
	for i := range 130 {
		lines = append(lines, fmt.Sprintf("%03d 夜明け前の駅のホームで君の名前を呼んだ", i))
	}
	got, err := userKeyTranslateLines(context.Background(), http.DefaultClient, userKeyServiceLLM, lines, "zh-CN")
	if err != nil || len(got) != len(lines) || got[129] != fakeTranslated("模:", lines[129]) {
		t.Fatalf("err=%v got=%d 行", err, len(got))
	}
	if calls.Load() < 2 {
		t.Errorf("本机地址整首 %d 字节只发了 %d 块", len(strings.Join(lines, "\n")), calls.Load())
	}
	for _, s := range sizes {
		if s[0] > llmLocalMaxLines || s[1] > llmLocalMaxBytes {
			t.Errorf("一块 %d 行 %d 字节,超过本机上限", s[0], s[1])
		}
	}
	if llmLocalMaxBytes >= 8000 {
		t.Errorf("本机一块的上限 %d 字节,没比云端小", llmLocalMaxBytes)
	}
}

// llmAnthropicClient:发往任何主机的连接都接到这台 TLS 假服务器上,请求里的主机名照旧是 api.anthropic.com,按主机认的几处分支
// 走得到。
func llmAnthropicClient(t *testing.T, handler http.HandlerFunc) *http.Client {
	t.Helper()
	srv := httptest.NewTLSServer(handler)
	t.Cleanup(srv.Close)
	tr := srv.Client().Transport.(*http.Transport).Clone()
	tr.DialContext = func(ctx context.Context, network, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, network, srv.Listener.Addr().String())
	}
	tr.TLSClientConfig.ServerName = "example.com"
	return &http.Client{Transport: tr}
}

// 预设 Claude 走 Anthropic 的 OpenAI 兼容层:请求带足 max_tokens、不带 temperature / reasoning_effort / response_format,
// 回复按兼容层的形状读;列模型走原生的 /v1/models,带版本头、一次要全。别家地址这几样都不带。
func TestLLMAnthropicCompatLayer(t *testing.T) {
	const endpoint = "https://api.anthropic.com/v1/chat/completions"
	lines := []string{"きみのことがすき", "あいたいよ"}
	var paths []string
	hc := llmAnthropicClient(t, func(w http.ResponseWriter, r *http.Request) {
		paths = append(paths, r.Host+" "+r.Method+" "+r.URL.RequestURI()+" v="+r.Header.Get("anthropic-version")+" "+r.Header.Get("Authorization"))
		switch r.URL.Path {
		case "/v1/models":
			_, _ = io.WriteString(w, `{"data":[{"type":"model","id":"claude-sonnet-5-5","display_name":"Claude Sonnet 5.5","created_at":"2026-11-01T00:00:00Z"},`+
				`{"type":"model","id":"claude-haiku-5-5","display_name":"Claude Haiku 5.5","created_at":"2026-10-01T00:00:00Z"}],"has_more":false,"first_id":"claude-sonnet-5-5","last_id":"claude-haiku-5-5"}`)
		case "/v1/chat/completions":
			req := readLLMTestRequest(t, r)
			if req.Model != "claude-haiku-5-5" || req.MaxTokens == nil || *req.MaxTokens != llmAnthropicMaxTokens || req.Temperature != nil ||
				req.ReasoningEffort != nil || req.ResponseFormat != nil || req.Stream == nil || *req.Stream {
				t.Errorf("发往 Anthropic 的正文不对: %+v", req)
			}
			out := make([]string, len(req.lines))
			for i, l := range req.lines {
				out[i] = fakeTranslated("模:", l)
			}
			b, _ := json.Marshal(map[string]any{
				"id": "msg_01", "object": "chat.completion", "created": 1766000000, "model": "claude-haiku-5-5",
				"choices": []any{map[string]any{"index": 0, "finish_reason": "stop",
					"message": map[string]any{"role": "assistant", "content": llmLinesJSON(out)}}},
				"usage": map[string]any{"prompt_tokens": 210, "completion_tokens": 40, "total_tokens": 250},
			})
			_, _ = w.Write(b)
		default:
			t.Errorf("没想到的请求: %s", r.URL)
		}
	})

	a := userKeyAccount{service: userKeyServiceLLM, key: "sk-ant-test-0000", endpoint: endpoint, model: "claude-haiku-5-5"}
	prevAccount, prevFeatures := userKeyTranslateAccount, features()
	userKeyTranslateAccount = func(s string) (userKeyAccount, bool) { return a, s == userKeyServiceLLM }
	testUserKeyService = userKeyServiceLLM
	for _, s := range append(slices.Clone(userKeyServices), userKeyServiceLLM) {
		setTranslationEngine(s, s == userKeyServiceLLM)
	}
	resetUserKeyCooldowns()
	t.Cleanup(func() {
		userKeyTranslateAccount = prevAccount
		setFeatures(prevFeatures)
		testUserKeyService = ""
		resetUserKeyCooldowns()
	})
	got, err := userKeyTranslateLines(context.Background(), hc, userKeyServiceLLM, lines, "zh-CN")
	if err != nil || len(got) != 2 || got[0] != fakeTranslated("模:", lines[0]) {
		t.Fatalf("经兼容层翻译: %v %q", err, got)
	}

	models := listLLMModels(context.Background(), hc, llmModelsRequest{Endpoint: "https://api.anthropic.com/v1", Key: "sk-ant-test-0000"})
	if !models.OK || !slices.Equal(models.Models, []string{"claude-haiku-5-5", "claude-sonnet-5-5"}) {
		t.Errorf("列 Claude 的模型: %+v", models)
	}
	if other := listLLMModels(context.Background(), hc, llmModelsRequest{Endpoint: "https://api.openai.com/v1", Key: "sk-o"}); !other.OK {
		t.Errorf("别家列模型: %+v", other)
	}
	want := []string{
		"api.anthropic.com POST /v1/chat/completions v= Bearer sk-ant-test-0000",
		"api.anthropic.com GET /v1/models?limit=1000 v=2023-06-01 Bearer sk-ant-test-0000",
		"api.openai.com GET /v1/models v= Bearer sk-o",
	}
	if !slices.Equal(paths, want) {
		t.Errorf("请求:\n%s\n要:\n%s", strings.Join(paths, "\n"), strings.Join(want, "\n"))
	}
}
