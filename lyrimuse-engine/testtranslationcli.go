package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net/http"
	neturl "net/url"
	"os"
	"path/filepath"
	"time"
)

// runTestTranslationCLI implements `lyrimuse-engine test-translation-service`:设置页「翻译服务」的「测试」按钮用。
// 标准输入收一份 JSON(translationTestRequest),标准输出回一份 JSON(translationTestReply),日志走 stderr。密钥只从标准
// 输入来:命令行参数和环境变量别的进程看得到。请求、解析、归类跟正式翻译同一段代码,测通了就是真的能翻。
//
// endpoint 给用假服务器验证用,只认回环地址,别的一律拒绝,免得密钥被发到别处。大模型的请求地址是用户自己填的
// (llm_endpoint,规则同正式翻译,llmChatEndpoint),endpoint 有值时照样换成它。

type translationTestRequest struct {
	Service  string   `json:"service"`
	Key      string   `json:"key"`
	Region   string   `json:"region,omitempty"`
	Target   string   `json:"target,omitempty"`   // 空 = 当前译文语言
	Lines    []string `json:"lines,omitempty"`    // 空 = 一个探测词
	Endpoint string   `json:"endpoint,omitempty"` // 只认回环地址
	// 大模型那一家:设置里填的地址和模型名。
	LLMEndpoint string `json:"llm_endpoint,omitempty"`
	LLMModel    string `json:"llm_model,omitempty"`
}

// translationTestReply 的形状跟 App Core TranslationServiceTestReply 一致。
type translationTestReply struct {
	OK    bool     `json:"ok"`
	Kind  string   `json:"kind,omitempty"` // userKeyFail* 之一
	Code  string   `json:"code,omitempty"`
	Lines []string `json:"lines,omitempty"`
}

const translationTestTimeout = 12 * time.Second

// translationTestTimeoutFor:大模型那一家等得久(llmTestTimeout),另加排在本机服务后面等一次在飞的请求(llmRequestTimeout,
// 跨进程排队见 llmLocalSlot);发出去以后仍由客户端超时管。App 那边的等待要比这里长。
func translationTestTimeoutFor(service string) time.Duration {
	if resolveUserKeyService(service) == userKeyServiceLLM {
		return llmTestTimeout + llmRequestTimeout
	}
	return translationTestTimeout
}

func runTestTranslationCLI() {
	var req translationTestRequest
	if err := json.NewDecoder(io.LimitReader(os.Stdin, 1<<20)).Decode(&req); err != nil {
		log.Fatal("test-translation-service: the request on stdin is not valid JSON")
	}
	registerSecrets(req.Key)
	if configDir() != "" {
		setFeatures(loadFeatureFlags(filepath.Join(configDir(), clientName+"-features.json")))
	}
	if req.Target == "" {
		req.Target = features().LyricsTranslationLanguage
	}
	ctx, cancel := context.WithTimeout(context.Background(), translationTestTimeoutFor(req.Service))
	defer cancel()
	if err := json.NewEncoder(os.Stdout).Encode(testTranslationService(ctx, translateClient, req)); err != nil {
		log.Fatalf("test-translation-service: %v", err)
	}
}

// translationTestWord:探测词。目标语言是英语时换一个外语词,不然原样返回也看不出通没通。
func translationTestWord(target string) string {
	if target == "en" {
		return "Bonjour"
	}
	return "Good morning"
}

func testTranslationService(ctx context.Context, hc *http.Client, req translationTestRequest) translationTestReply {
	cfg := &config{TranslateMicrosoftRegion: req.Region, TranslateMicrosoftKey: req.Key, TranslateDeepLKey: req.Key, TranslateNiutransKey: req.Key,
		TranslateGoogleKey: req.Key, TranslateLLMKey: req.Key, TranslateLLMEndpoint: req.LLMEndpoint, TranslateLLMModel: req.LLMModel}
	if req.Endpoint != "" && req.LLMEndpoint == "" {
		cfg.TranslateLLMEndpoint = req.Endpoint
	}
	cfg.trimCredentials()
	service := resolveUserKeyService(req.Service)
	account, ok := cfg.userKeyAccount(service)
	if !ok {
		if service == userKeyServiceLLM && (account.endpoint == "" || account.model == "") {
			// 地址不合规或没填模型名。
			return translationTestReply{Kind: userKeyFailModel}
		}
		return translationTestReply{Kind: userKeyFailAuth}
	}
	endpoints := userKeyTranslateEndpoints
	if req.Endpoint != "" {
		u, err := neturl.Parse(req.Endpoint)
		if err != nil || !guardIsLoopback(guardHost(u)) {
			return translationTestReply{Kind: userKeyFailService, Code: "endpoint must be loopback"}
		}
		endpoints = userKeyEndpoints{microsoft: req.Endpoint, deeplFree: req.Endpoint, deeplPro: req.Endpoint, niutrans: req.Endpoint, google: req.Endpoint}
		if service == userKeyServiceLLM {
			account.endpoint = llmChatEndpoint(req.Endpoint)
		}
	}
	target := myMemoryLangCode(req.Target)
	lines := req.Lines
	if len(lines) == 0 {
		lines = []string{translationTestWord(target)}
	}
	got, err := translateWithAccount(ctx, hc, endpoints, account, lines, target)
	if err != nil && !errors.Is(err, errLLMReplyUnusable) {
		var failure *userKeyError
		if errors.As(err, &failure) {
			return translationTestReply{Kind: failure.kind, Code: redactKey(failure.code, req.Key)}
		}
		return translationTestReply{Kind: userKeyFailService}
	}
	for _, t := range got {
		if t != "" {
			return translationTestReply{OK: true, Lines: got}
		}
	}
	if service == userKeyServiceLLM {
		// 回了话,但读不出译文:模型没照格式回(太小的模型常这样)。
		return translationTestReply{Kind: userKeyFailFormat, Code: "empty translation"}
	}
	return translationTestReply{Kind: userKeyFailService, Code: "empty translation"}
}
