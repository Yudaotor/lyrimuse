package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net/http"
	"os"
	"sort"
	"strings"
	"time"
)

// 设置里大模型「模型」那一项的候选:GET {地址}/models(OpenAI 兼容接口的模型列表),滤掉不能对话的,排好序交给 App。
// 子命令 `lyrimuse-engine list-llm-models`:标准输入收 llmModelsRequest,标准输出回 llmModelsReply,日志走 stderr。
// 密钥只从标准输入来,同 test-translation-service。
//
// 只读,用户在设置里点开或点刷新才拉:不读也不写翻译的冷却和状态文件(拉不到列表不说明翻译不能用)。发往别处的 GET
// 照常过出站闸(hostguard)。日志只记失败的类别和状态码,不记地址和回复正文:有的服务会在报错里回显密钥。见 10 章决策 108。

const (
	// llmModelsTimeout:拉一次列表最多等这么久。App 那边的等待要比这里长。
	llmModelsTimeout = 15 * time.Second
	// llmModelsMaxBytes:列表正文读这么多。OpenRouter 的列表带每个模型的说明和价格,有一两兆。
	llmModelsMaxBytes = 8 << 20
	// llmModelsMax:最多交回这么多个,多出的截掉。
	llmModelsMax = 2000
)

type llmModelsRequest struct {
	Endpoint string `json:"endpoint"`
	Key      string `json:"key"`
}

// llmModelsReply 的形状跟 App Core TranslationLLM.ModelsReply 一致。ok 为 true 时 models 可能是空的(服务没列出能对话的模型)。
type llmModelsReply struct {
	OK     bool     `json:"ok"`
	Kind   string   `json:"kind,omitempty"` // userKeyFail* 之一
	Code   string   `json:"code,omitempty"`
	Models []string `json:"models,omitempty"`
}

// llmNonChatModelWords:模型名(最后一段,小写)里含这些的不是对话模型:向量、语音、转写、生图生视频、审核、重排、实时语音。
var llmNonChatModelWords = []string{
	"embed", "tts", "whisper", "transcribe", "speech", "realtime", "moderation", "rerank",
	"dall-e", "image", "sora", "veo-", "davinci", "babbage",
}

// llmModelsEndpoint:模型列表的地址,跟请求地址同一个前缀(…/v1/chat/completions → …/v1/models)。地址不合规返回空串。
func llmModelsEndpoint(base string) string {
	chat := llmChatEndpoint(base)
	if chat == "" {
		return ""
	}
	return strings.TrimSuffix(chat, "/chat/completions") + "/models"
}

// llmChatModel:按名字看是不是对话模型。只认得出明显不是的那几类,认不出的都留着。
func llmChatModel(id string) bool {
	name := strings.ToLower(id)
	if i := strings.LastIndexByte(name, '/'); i >= 0 {
		name = name[i+1:]
	}
	for _, w := range llmNonChatModelWords {
		if strings.Contains(name, w) {
			return false
		}
	}
	return true
}

// parseLLMModels 读模型列表。认三种形状:OpenAI 兼容的 {"data":[{"id"}]}、{"models":[{"name"|"id"}]}(Ollama 原生、Gemini
// 原生)和裸数组 [{"id"}]。Gemini 的名字带 `models/` 前缀,请求里写的是去掉前缀的,这里去掉。去重、滤掉不能对话的、按名字排序。
// ok 为 false = 不是模型列表。
func parseLLMModels(body []byte) (models []string, ok bool) {
	type entry struct {
		ID    string `json:"id"`
		Name  string `json:"name"`
		Model string `json:"model"`
	}
	var wrapped struct {
		Data   *[]entry `json:"data"`
		Models *[]entry `json:"models"`
	}
	var entries []entry
	switch {
	case json.Unmarshal(body, &wrapped) == nil && wrapped.Data != nil:
		entries = *wrapped.Data
	case wrapped.Models != nil:
		entries = *wrapped.Models
	case json.Unmarshal(body, &entries) == nil:
	default:
		return nil, false
	}
	seen := make(map[string]bool, len(entries))
	for _, e := range entries {
		id := strings.TrimSpace(firstNonEmpty(e.ID, e.Name, e.Model))
		id = strings.TrimPrefix(id, "models/")
		if id == "" || seen[id] || !llmChatModel(id) {
			continue
		}
		seen[id] = true
		models = append(models, id)
	}
	sort.SliceStable(models, func(i, j int) bool {
		a, b := strings.ToLower(models[i]), strings.ToLower(models[j])
		if a != b {
			return a < b
		}
		return models[i] < models[j]
	})
	if len(models) > llmModelsMax {
		models = models[:llmModelsMax]
	}
	return models, true
}

// listLLMModels 拉一次列表。地址不合规报 model,发往别处没填密钥报 auth,其余照翻译那边归类(llmStatusFailure)。
func listLLMModels(ctx context.Context, hc *http.Client, req llmModelsRequest) llmModelsReply {
	reply := fetchLLMModels(ctx, hc, req)
	if !reply.OK {
		log.Printf("llm models: not listed (%s %s)", reply.Kind, reply.Code)
	}
	return reply
}

func fetchLLMModels(ctx context.Context, hc *http.Client, req llmModelsRequest) llmModelsReply {
	url := llmModelsEndpoint(req.Endpoint)
	if url == "" {
		return llmModelsReply{Kind: userKeyFailModel}
	}
	key := strings.TrimSpace(req.Key)
	if key == "" && !llmEndpointLocal(url) {
		return llmModelsReply{Kind: userKeyFailAuth}
	}
	// Anthropic 的 /v1/models 是原生接口:默认一页只给 20 个,要带版本头(参考页写可选,kiss-translator 注明不带会回 400)。见 10 章决策 116。
	anthropic := llmAnthropic(req.Endpoint)
	if anthropic {
		url += "?limit=1000"
	}
	hreq, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return llmModelsReply{Kind: userKeyFailService}
	}
	hreq.Header.Set("Accept", "application/json")
	if anthropic {
		hreq.Header.Set("anthropic-version", "2023-06-01")
	}
	if key != "" {
		hreq.Header.Set("Authorization", "Bearer "+key)
	}
	// 跳转不跟,同 translateWithAccount:跟过去会把密钥交给另一个地址。
	client := *hc
	client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	resp, err := doHTTPTracked(&client, hreq)
	if err != nil {
		if errors.Is(err, errHostGuarded) {
			return llmModelsReply{Kind: userKeyFailRate}
		}
		return llmModelsReply{Kind: userKeyFailUnreachable}
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, llmModelsMaxBytes))
	if err != nil {
		return llmModelsReply{Kind: userKeyFailUnreachable}
	}
	if resp.StatusCode != http.StatusOK {
		kind, code := llmStatusFailure(resp.StatusCode, body)
		if kind == llmFailRejected {
			kind = userKeyFailService
		}
		return llmModelsReply{Kind: kind, Code: redactKey(code, key)}
	}
	models, ok := parseLLMModels(body)
	if !ok {
		return llmModelsReply{Kind: userKeyFailFormat, Code: "not a model list"}
	}
	return llmModelsReply{OK: true, Models: models}
}

// llmModelsCLI:子命令本体,读一份请求、写一份回复。
func llmModelsCLI(in io.Reader, out io.Writer, hc *http.Client) error {
	var req llmModelsRequest
	if err := json.NewDecoder(io.LimitReader(in, 1<<20)).Decode(&req); err != nil {
		return errors.New("list-llm-models: the request on stdin is not valid JSON")
	}
	registerSecrets(req.Key)
	ctx, cancel := context.WithTimeout(context.Background(), llmModelsTimeout)
	defer cancel()
	return json.NewEncoder(out).Encode(listLLMModels(ctx, hc, req))
}

// runListLLMModelsCLI implements `lyrimuse-engine list-llm-models`。
func runListLLMModelsCLI() {
	if err := llmModelsCLI(os.Stdin, os.Stdout, translateClient); err != nil {
		log.Fatal(err)
	}
}
