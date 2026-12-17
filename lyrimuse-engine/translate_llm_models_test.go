package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"
)

func TestLLMModelsEndpoint(t *testing.T) {
	for base, want := range map[string]string{
		"https://api.deepseek.com/v1":                             "https://api.deepseek.com/v1/models",
		"https://api.openai.com/v1/":                              "https://api.openai.com/v1/models",
		"https://openrouter.ai/api/v1/chat/completions":           "https://openrouter.ai/api/v1/models",
		"https://generativelanguage.googleapis.com/v1beta/openai": "https://generativelanguage.googleapis.com/v1beta/openai/models",
		"http://localhost:11434/v1":                               "http://localhost:11434/v1/models",
		"http://example.com/v1":                                   "",
		"":                                                        "",
	} {
		if got := llmModelsEndpoint(base); got != want {
			t.Errorf("%q → %q, want %q", base, got, want)
		}
	}
}

func TestParseLLMModels(t *testing.T) {
	for _, tc := range []struct {
		name string
		body string
		want []string
		ok   bool
	}{
		{"OpenAI 兼容,滤掉不能对话的、排序", `{"object":"list","data":[{"id":"gpt-4o-mini"},{"id":"text-embedding-3-small"},{"id":"whisper-1"},
			{"id":"tts-1-hd"},{"id":"dall-e-3"},{"id":"gpt-image-1"},{"id":"omni-moderation-latest"},{"id":"gpt-4o-realtime-preview"},
			{"id":"gpt-4o-mini-transcribe"},{"id":"davinci-002"},{"id":"babbage-002"},{"id":"sora-2"},{"id":"GPT-4.1"},{"id":"gpt-4o-mini"}]}`,
			[]string{"GPT-4.1", "gpt-4o-mini"}, true},
		{"OpenRouter 带厂商前缀,按最后一段认", `{"data":[{"id":"openai/text-embedding-3-large"},{"id":"deepseek/deepseek-chat"},{"id":"embedder/chat-model"}]}`,
			[]string{"deepseek/deepseek-chat", "embedder/chat-model"}, true},
		{"Gemini 去掉 models/ 前缀", `{"data":[{"id":"models/gemini-2.5-flash"},{"id":"models/text-embedding-004"},{"id":"models/imagen-4.0-generate-001"},{"id":"models/veo-3.0-generate-001"}]}`,
			[]string{"gemini-2.5-flash"}, true},
		{"Ollama 原生形状", `{"models":[{"name":"qwen2.5:3b"},{"name":"nomic-embed-text:latest"}]}`, []string{"qwen2.5:3b"}, true},
		{"裸数组", `[{"id":"b"},{"id":"a"},{"id":" "}]`, []string{"a", "b"}, true},
		{"空列表", `{"data":[]}`, nil, true},
		{"不是模型列表", `{"error":"nope"}`, nil, false},
		{"不是 JSON", `<html>`, nil, false},
	} {
		got, ok := parseLLMModels([]byte(tc.body))
		if ok != tc.ok || !slices.Equal(got, tc.want) {
			t.Errorf("%s: %q %v, want %q %v", tc.name, got, ok, tc.want, tc.ok)
		}
	}
	ids := make([]string, 0, llmModelsMax+5)
	for i := range llmModelsMax + 5 {
		ids = append(ids, fmt.Sprintf(`{"id":"m%05d"}`, i))
	}
	if got, _ := parseLLMModels([]byte(`{"data":[` + strings.Join(ids, ",") + `]}`)); len(got) != llmModelsMax || got[0] != "m00000" {
		t.Errorf("截到 %d 个: %d", llmModelsMax, len(got))
	}
}

// llmModelsServer:一台假的 OpenAI 兼容服务,/v1/models 按 handler 回,记下收到的 Authorization。
func llmModelsServer(t *testing.T, handler func(w http.ResponseWriter, r *http.Request)) (url string, auth *[]string) {
	t.Helper()
	seen := &[]string{}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet || r.URL.Path != "/v1/models" {
			t.Errorf("请求: %s %s", r.Method, r.URL.Path)
		}
		*seen = append(*seen, r.Header.Get("Authorization"))
		handler(w, r)
	}))
	t.Cleanup(srv.Close)
	return srv.URL + "/v1", seen
}

func TestListLLMModels(t *testing.T) {
	ctx := context.Background()
	url, auth := llmModelsServer(t, func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, `{"data":[{"id":"qwen2.5:3b"},{"id":"bge-m3-embedding"}]}`)
	})
	got := listLLMModels(ctx, http.DefaultClient, llmModelsRequest{Endpoint: url})
	if !got.OK || !slices.Equal(got.Models, []string{"qwen2.5:3b"}) {
		t.Errorf("本机不带密钥: %+v", got)
	}
	got = listLLMModels(ctx, http.DefaultClient, llmModelsRequest{Endpoint: url + "/chat/completions", Key: " sk-local "})
	if !got.OK || (*auth)[0] != "" || (*auth)[1] != "Bearer sk-local" {
		t.Errorf("填了密钥就带上: %+v %q", got, *auth)
	}

	for _, tc := range []struct {
		name   string
		status int
		body   string
		kind   string
	}{
		{"密钥无效", 401, `{"error":{"message":"Incorrect API key","code":"invalid_api_key"}}`, userKeyFailAuth},
		{"没有列表接口", 404, `404 page not found`, userKeyFailModel},
		{"限速", 429, `{}`, userKeyFailRate},
		{"欠费", 429, `{"error":{"code":"1113","message":"您的账户已欠费，请充值后重试"}}`, userKeyFailQuota},
		{"内容审核(只对翻译那一块有意义,这里算服务出错)", 400, `{"error":{"type":"content_filter","message":"x"}}`, userKeyFailService},
		{"服务出错", 502, ``, userKeyFailService},
		{"回的不是列表", 200, `{"ok":true}`, userKeyFailFormat},
	} {
		url, _ := llmModelsServer(t, func(w http.ResponseWriter, _ *http.Request) {
			w.WriteHeader(tc.status)
			_, _ = io.WriteString(w, tc.body)
		})
		if got := listLLMModels(ctx, http.DefaultClient, llmModelsRequest{Endpoint: url}); got.OK || got.Kind != tc.kind || len(got.Models) != 0 {
			t.Errorf("%s: %+v", tc.name, got)
		}
	}

	for _, tc := range []struct {
		name string
		req  llmModelsRequest
		kind string
	}{
		{"地址不合规", llmModelsRequest{Endpoint: "http://example.com/v1", Key: "sk-1"}, userKeyFailModel},
		{"云端没填密钥", llmModelsRequest{Endpoint: "https://api.openai.com/v1"}, userKeyFailAuth},
	} {
		if got := listLLMModels(ctx, http.DefaultClient, tc.req); got.OK || got.Kind != tc.kind {
			t.Errorf("%s: %+v", tc.name, got)
		}
	}
}

// 出站闸拦下(这台主机正在冷却或限速)归「请求过于频繁」,不报连不上。
func TestListLLMModelsHostGuarded(t *testing.T) {
	hc := &http.Client{Transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
		return nil, fmt.Errorf("api.example.com: %w", errHostGuarded)
	})}
	got := listLLMModels(context.Background(), hc, llmModelsRequest{Endpoint: "https://api.example.com/v1", Key: "sk-guarded"})
	if got.OK || got.Kind != userKeyFailRate {
		t.Errorf("被出站闸拦下: %+v", got)
	}
}

func TestListLLMModelsTimeout(t *testing.T) {
	release := make(chan struct{})
	url, _ := llmModelsServer(t, func(w http.ResponseWriter, r *http.Request) {
		select {
		case <-r.Context().Done():
		case <-release:
		}
	})
	defer close(release)
	ctx, cancel := context.WithTimeout(context.Background(), 80*time.Millisecond)
	defer cancel()
	if got := listLLMModels(ctx, http.DefaultClient, llmModelsRequest{Endpoint: url}); got.OK || got.Kind != userKeyFailUnreachable {
		t.Errorf("超时: %+v", got)
	}
	if llmModelsTimeout > 20*time.Second {
		t.Error("App 等 20 秒,引擎要先到点")
	}
}

// 子命令:密钥只从标准输入来;服务在报错里回显密钥时,日志和输出里都不能有它。
func TestLLMModelsCLIKeepsKeyOutOfLogs(t *testing.T) {
	const key = "sk-lyrimuse-test-0123456789abcdef"
	url, auth := llmModelsServer(t, func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusUnauthorized)
		_, _ = io.WriteString(w, `{"error":{"message":"Incorrect API key provided: `+key+`","code":"`+key+`"}}`)
	})
	var logs bytes.Buffer
	prev, prevFlags := log.Writer(), log.Flags()
	log.SetOutput(&logs)
	defer func() { log.SetOutput(prev); log.SetFlags(prevFlags) }()

	in, _ := json.Marshal(llmModelsRequest{Endpoint: url, Key: key})
	var out bytes.Buffer
	if err := llmModelsCLI(bytes.NewReader(in), &out, http.DefaultClient); err != nil {
		t.Fatal(err)
	}
	var reply llmModelsReply
	if err := json.Unmarshal(out.Bytes(), &reply); err != nil || reply.OK || reply.Kind != userKeyFailAuth {
		t.Fatalf("回复: %s %v", out.String(), err)
	}
	if (*auth)[0] != "Bearer "+key {
		t.Errorf("密钥要发给服务: %q", *auth)
	}
	if !strings.Contains(logs.String(), "llm models: not listed (auth") {
		t.Errorf("失败要进日志: %q", logs.String())
	}
	for name, s := range map[string]string{"日志": logs.String(), "输出": out.String(), "日志脱敏后": scrubSecrets(logs.String() + key)} {
		if strings.Contains(s, key) {
			t.Errorf("%s里有密钥: %q", name, s)
		}
	}
	if err := llmModelsCLI(strings.NewReader("not json"), io.Discard, http.DefaultClient); err == nil {
		t.Error("不是 JSON 要报错")
	}
}

// 跳转不跟:跟过去会把密钥交给另一个地址。3xx 按服务异常归类。
func TestListLLMModelsDoesNotFollowRedirect(t *testing.T) {
	followed := 0
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		followed++
		_, _ = io.WriteString(w, `{"data":[{"id":"x"}]}`)
	}))
	t.Cleanup(target.Close)
	url, _ := llmModelsServer(t, func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, target.URL+"/v1/models", http.StatusFound)
	})
	got := listLLMModels(context.Background(), http.DefaultClient, llmModelsRequest{Endpoint: url, Key: "sk-redirect"})
	if got.OK || got.Kind != userKeyFailService || followed != 0 {
		t.Errorf("跟了跳转: %+v followed=%d", got, followed)
	}
}
