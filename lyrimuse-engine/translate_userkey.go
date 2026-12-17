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
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

// 用户自己填密钥的翻译服务(Microsoft Translator / DeepL / 小牛翻译 / 大模型),排在端上翻译之后、Google 之前(链路顺序见
// translate.go 头注)。默认关:设置里选了服务、也填了那一家的密钥才走。大模型那一家的地址规则、请求和回复在 translate_llm.go,
// 本机地址不用密钥。
//
// Google 那一级的密钥可选(Cloud Translation Basic v2):填了先走官方接口,没填、失败、冷却中都回到免费端点,接法在 machineTranslateLRCWithBase
// 的 Google 分支。请求、归类、冷却、状态文件跟这三家共用这里的代码。见 10 章决策 97。
//
// 密钥在凭据保险箱里(credentialvault.go),只放进请求头或 JSON 正文,不进地址、日志和错误文本。小牛的错误响应会把密钥
// 和原文原样带回来,所以响应正文一律不写进错误,只留错误码。见 10 章决策 94。

const (
	userKeyServiceOff       = "off"
	userKeyServiceMicrosoft = "microsoft"
	userKeyServiceDeepL     = "deepl"
	userKeyServiceNiutrans  = "niutrans"
	// userKeyServiceGoogle 跟来源 id translationEngineGoogle 必须同值。不在旧的服务下拉里,resolveTranslationService 不认它。
	userKeyServiceGoogle = "google"
	// userKeyServiceLLM:大模型翻译,同上不在旧的服务下拉里。
	userKeyServiceLLM = "llm"
)

// resolveTranslationService 清洗设置里存的服务名,缺失或不认识 = off。跟 App 的 TranslationService 逐字一致。
func resolveTranslationService(v string) string {
	switch v := strings.ToLower(strings.TrimSpace(v)); v {
	case userKeyServiceMicrosoft, userKeyServiceDeepL, userKeyServiceNiutrans:
		return v
	}
	return userKeyServiceOff
}

// resolveUserKeyService:「测试」和命令行认的服务名,比 resolveTranslationService 多认 Google 和大模型。
func resolveUserKeyService(v string) string {
	if v := strings.ToLower(strings.TrimSpace(v)); v == userKeyServiceGoogle || v == userKeyServiceLLM {
		return v
	}
	return resolveTranslationService(v)
}

// userKeyEndpoints:各家的请求地址,空串 = 跳过那一家。单测在 TestMain 里整份置空,要测的用例自己指向假服务器。
type userKeyEndpoints struct {
	microsoft, deeplFree, deeplPro, niutrans, google string
}

var userKeyTranslateEndpoints = userKeyTranslateEndpointsDefault

// userKeyTranslateEndpointsDefault:各家的官方地址。
var userKeyTranslateEndpointsDefault = userKeyEndpoints{
	microsoft: "https://api.cognitive.microsofttranslator.com/translate",
	deeplFree: "https://api-free.deepl.com/v2/translate",
	deeplPro:  "https://api.deepl.com/v2/translate",
	niutrans:  "https://api.niutrans.com/NiuTransServer/translationArray",
	google:    "https://translation.googleapis.com/language/translate/v2",
}

// userKeyAccount:选了哪家、用什么密钥。region 只有 Azure 的区域型资源要填;endpoint、model 只有大模型那一家有(请求地址由
// 用户填,不在 userKeyEndpoints 里)。
type userKeyAccount struct {
	service, key, region string
	endpoint, model      string
}

// userKeyTranslateAccount 取这一家此刻的密钥;没填密钥、没登记热重读(子命令)时 ok 为 false。单测换掉。
var userKeyTranslateAccount = func(service string) (userKeyAccount, bool) {
	cfg := liveConfig()
	if cfg == nil {
		return userKeyAccount{}, false
	}
	return cfg.userKeyAccount(service)
}

func (c *config) userKeyAccount(service string) (userKeyAccount, bool) {
	a := userKeyAccount{service: service}
	switch service {
	case userKeyServiceMicrosoft:
		a.key, a.region = c.TranslateMicrosoftKey, c.TranslateMicrosoftRegion
	case userKeyServiceDeepL:
		a.key = c.TranslateDeepLKey
	case userKeyServiceNiutrans:
		a.key = c.TranslateNiutransKey
	case userKeyServiceGoogle:
		a.key = c.TranslateGoogleKey
	case userKeyServiceLLM:
		return llmAccount(c.TranslateLLMEndpoint, c.TranslateLLMModel, c.TranslateLLMKey)
	}
	return a, a.key != ""
}

const (
	userKeyMaxChunks = 8
	// 服务层失败后停用多久:连不上、5xx、返回形状不对停 10 分钟;密钥被拒、额度用完停 6 小时(换了密钥立刻解除,
	// 见 userKeyCooldownState);限流按对方给的 Retry-After,没给就停 5 分钟。
	userKeyCooldown       = 10 * time.Minute
	userKeyRejectCooldown = 6 * time.Hour
	userKeyRateCooldown   = 5 * time.Minute
)

// userKeyLimits:单次请求最多几行、几字节。Microsoft 是 1000 行 / 50000 字符,DeepL 50 行 / 128 KiB,小牛 50 句 / 5000 字符,
// Google 128 条、建议每次不超过 5000 字符。大模型一块装下一首歌:整首一起看,上下句才连得起来。
func userKeyLimits(service string) (lines, bytes int) {
	switch service {
	case userKeyServiceLLM:
		return 160, 8000
	case userKeyServiceMicrosoft:
		return 200, 12000
	case userKeyServiceDeepL:
		return 50, 12000
	case userKeyServiceGoogle:
		return 128, 4800
	}
	return 50, 4800
}

// 失败的种类。App 的「测试连接」和状态文件按这几个字符串选文案,跟 Core TranslationServiceFailure 逐字一致。
const (
	userKeyFailAuth        = "auth"        // 密钥(或 Azure 区域)被拒
	userKeyFailQuota       = "quota"       // 额度用完
	userKeyFailAuthOrQuota = "auth_quota"  // 小牛:密钥无效和额度不足是同一个错误码
	userKeyFailRate        = "rate"        // 请求太频繁
	userKeyFailLanguage    = "language"    // 不支持这个目标语言
	userKeyFailUnreachable = "unreachable" // 连不上
	userKeyFailService     = "service"     // 5xx、返回形状不对、别的错误
	userKeyFailModel       = "model"       // 大模型:地址或模型名不对
	userKeyFailFormat      = "format"      // 大模型:「测试」时回复里读不出译文;正式翻译时只算这一块没翻出来,不报
	userKeyFailRegion      = "region"      // 大模型:服务不对所在的国家或地区开放
)

// userKeyError:一次服务层失败。Error() 不带响应正文,可以直接进日志。
type userKeyError struct {
	service, kind string
	code          string        // 对方的错误码或 HTTP 状态
	retryAfter    time.Duration // 只有限流才有
	err           error
}

func (e *userKeyError) Error() string {
	s := fmt.Sprintf("%s translate: %s", e.service, e.kind)
	if e.code != "" {
		s += " (" + e.code + ")"
	}
	if e.err != nil {
		s += ": " + e.err.Error()
	}
	return s
}

func (e *userKeyError) Unwrap() error { return e.err }

func (e *userKeyError) cooldown() time.Duration {
	switch e.kind {
	case userKeyFailAuth, userKeyFailQuota, userKeyFailAuthOrQuota, userKeyFailLanguage, userKeyFailModel, userKeyFailRegion:
		return userKeyRejectCooldown
	case userKeyFailRate:
		if e.retryAfter > 0 {
			return e.retryAfter
		}
		return userKeyRateCooldown
	}
	return userKeyCooldown
}

// errUserKeySkipped:没填密钥、没东西可翻。errUserKeyCooling:冷却中没去请求。errUserKeyCoolingLanguage:因为不支持目标语言
// 在冷却,也算 errUserKeyCooling;这家服务本身没坏,调用方别据此判服务不可用。
var (
	errUserKeySkipped         = errors.New("user key translate skipped")
	errUserKeyCooling         = errors.New("user key translate cooling down")
	errUserKeyCoolingLanguage = fmt.Errorf("%w: target language not supported", errUserKeyCooling)
)

// userKeyCooldownState 连同当时的账号和目标语言一起记:换了密钥、区域或目标语言,旧的冷却不作数。各家分开记。kind 是引起冷却的
// 那次失败(userKeyFail*)。
type userKeyCooldownState struct {
	account userKeyAccount
	target  string
	until   time.Time
	kind    string
}

var (
	userKeyCooldownMu sync.Mutex
	userKeyCooldowns  = map[string]userKeyCooldownState{}
)

// userKeyCooling:冷却中返回 errUserKeyCooling(不支持目标语言引起的是 errUserKeyCoolingLanguage),不在冷却返回 nil。密钥被拒、
// 额度用完引起的冷却,在状态文件被 App 撤掉(「测试」用存着的密钥测通了,userKeyStatusDismissed)时当场解除。见 10 章决策 100。
func userKeyCooling(a userKeyAccount, target string, now time.Time) error {
	userKeyCooldownMu.Lock()
	s := userKeyCooldowns[a.service]
	userKeyCooldownMu.Unlock()
	if s.account != a || s.target != target || !now.Before(s.until) {
		return nil
	}
	switch s.kind {
	case userKeyFailLanguage:
		return errUserKeyCoolingLanguage
	case userKeyFailAuth, userKeyFailQuota, userKeyFailAuthOrQuota, userKeyFailModel, userKeyFailRegion:
		if userKeyStatusDismissed(a.service) {
			userKeyCooldownMu.Lock()
			if userKeyCooldowns[a.service] == s {
				delete(userKeyCooldowns, a.service)
			}
			userKeyCooldownMu.Unlock()
			log.Printf("translate: %s cooldown lifted, the status file was dismissed after a passing test", a.service)
			return nil
		}
	}
	return errUserKeyCooling
}

func tripUserKeyCooldown(a userKeyAccount, target, kind string, until time.Time) {
	userKeyCooldownMu.Lock()
	userKeyCooldowns[a.service] = userKeyCooldownState{account: a, target: target, until: until, kind: kind}
	userKeyCooldownMu.Unlock()
}

// resetUserKeyCooldowns 清掉各家的冷却。只给单测用。
func resetUserKeyCooldowns() {
	userKeyCooldownMu.Lock()
	clear(userKeyCooldowns)
	userKeyCooldownMu.Unlock()
}

// userKeyTranslateLines 用 service 那一家把 lines 翻成 target(myMemoryLangCode 的写法),返回与 lines 等长的结果,空串 = 那行
// 没翻出来。中途失败时已经翻好的那几块照样随 error 返回:它们已经计过费,不该扔掉重翻。
func userKeyTranslateLines(ctx context.Context, hc *http.Client, service string, lines []string, target string) ([]string, error) {
	a, ok := userKeyTranslateAccount(service)
	if !ok || target == "" || len(lines) == 0 || userKeyTranslateEndpoints.forAccount(a) == "" {
		return nil, errUserKeySkipped
	}
	if err := userKeyCooling(a, target, time.Now()); err != nil {
		return nil, err
	}
	out, err := translateWithAccount(ctx, hc, userKeyTranslateEndpoints, a, lines, target)
	var failure *userKeyError
	switch {
	case err == nil, errors.Is(err, errLLMReplyUnusable):
		noteUserKeyWorked(a.service)
	case ctx.Err() != nil || errors.Is(err, errHostGuarded):
		// 上层超时 / 取消、本地出站闸拦下,都不是这家服务的问题。
	case errors.As(err, &failure):
		tripUserKeyCooldown(a, target, failure.kind, time.Now().Add(failure.cooldown()))
		noteUserKeyFailure(failure)
	}
	return out, err
}

func (e userKeyEndpoints) forAccount(a userKeyAccount) string {
	switch a.service {
	case userKeyServiceMicrosoft:
		return e.microsoft
	case userKeyServiceDeepL:
		// 免费版的密钥以 :fx 结尾,发到付费版的地址会被拒,反过来也一样。
		if strings.HasSuffix(a.key, ":fx") {
			return e.deeplFree
		}
		return e.deeplPro
	case userKeyServiceNiutrans:
		return e.niutrans
	case userKeyServiceGoogle:
		return e.google
	case userKeyServiceLLM:
		return a.endpoint
	}
	return ""
}

// translateWithAccount 分块逐个请求。不看冷却、不写状态文件:「测试连接」也走这里。
func translateWithAccount(ctx context.Context, hc *http.Client, endpoints userKeyEndpoints, a userKeyAccount, lines []string, target string) ([]string, error) {
	maxLines, maxBytes := userKeyLimits(a.service)
	if a.service == userKeyServiceLLM && llmEndpointLocal(a.endpoint) {
		maxLines, maxBytes = llmLocalMaxLines, llmLocalMaxBytes
	}
	chunks := chunkLinesByCount(chunkLinesByBytes(lines, maxBytes), maxLines)
	if len(chunks) > userKeyMaxChunks {
		return nil, fmt.Errorf("lyrics too long: %d chunks", len(chunks))
	}
	// 跳转不跟:跟过去会把密钥交给另一个地址。3xx 按状态码当服务异常处理。
	client := *hc
	client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	if a.service == userKeyServiceLLM && client.Timeout > 0 && client.Timeout < llmRequestTimeout {
		client.Timeout = llmRequestTimeout
	}

	out := make([]string, len(lines))
	at := 0
	// 大模型有一块读不出译文时接着翻后面几块,最后随结果交回 errLLMReplyUnusable。
	var unusable error
	for _, chunk := range chunks {
		got, err := userKeyTranslateChunk(ctx, &client, endpoints.forAccount(a), a, chunk, target)
		if errors.Is(err, errLLMReplyUnusable) {
			unusable = err
			at += len(chunk)
			continue
		}
		if err != nil {
			return out, err
		}
		// 行数对不上时那一块留空:错位的译文比没有译文更糟。
		if len(got) == len(chunk) {
			for i, t := range got {
				// 一行歌词的译文里不能有换行,LRC 一行就是一条。
				out[at+i] = strings.Join(strings.Fields(t), " ")
			}
		}
		at += len(chunk)
	}
	return out, unusable
}

// chunkLinesByCount 把每一块再按行数切开。
func chunkLinesByCount(chunks [][]string, maxLines int) [][]string {
	var out [][]string
	for _, c := range chunks {
		for len(c) > maxLines {
			out = append(out, c[:maxLines])
			c = c[maxLines:]
		}
		out = append(out, c)
	}
	return out
}

func userKeyTranslateChunk(ctx context.Context, hc *http.Client, endpoint string, a userKeyAccount, lines []string, target string) ([]string, error) {
	if a.service == userKeyServiceLLM {
		return llmTranslateChunk(ctx, hc, endpoint, a, lines, target)
	}
	fail := func(kind, code string, err error) error {
		return &userKeyError{service: a.service, kind: kind, code: code, err: err}
	}
	req, err := newUserKeyRequest(ctx, endpoint, a, lines, userKeyLangCode(a.service, target))
	if err != nil {
		return nil, fail(userKeyFailService, "", err)
	}
	resp, err := doHTTPTracked(hc, req)
	if err != nil {
		return nil, fail(userKeyFailUnreachable, "", withoutRequestURL(err))
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		return nil, fail(userKeyFailUnreachable, "", err)
	}
	if resp.StatusCode != http.StatusOK {
		kind, code := userKeyStatusFailure(a.service, resp.StatusCode, body)
		failure := &userKeyError{service: a.service, kind: kind, code: code}
		if kind == userKeyFailRate {
			if d, ok := lyricSourceRetryAfter(resp.Header.Get("Retry-After")); ok {
				failure.retryAfter = d
			}
		}
		return nil, failure
	}
	var got []string
	var ok bool
	switch a.service {
	case userKeyServiceMicrosoft:
		got, ok = parseMicrosoftTranslation(body)
	case userKeyServiceDeepL:
		got, ok = parseDeepLTranslation(body)
	case userKeyServiceGoogle:
		got, ok = parseGoogleCloudTranslation(body)
	default:
		var code string
		if got, code, ok = parseNiutransTranslation(body); code != "" {
			return nil, fail(niutransFailureKind(code), code, nil)
		}
	}
	if !ok {
		return nil, fail(userKeyFailService, "unexpected response", nil)
	}
	return got, nil
}

// newUserKeyRequest 拼一次请求。源语言一律交给对方识别:几家都是逐行识别,日英混排的歌不用先分组。
func newUserKeyRequest(ctx context.Context, endpoint string, a userKeyAccount, lines []string, lang string) (*http.Request, error) {
	var payload any
	header := http.Header{"Content-Type": {"application/json; charset=UTF-8"}}
	switch a.service {
	case userKeyServiceMicrosoft:
		type item struct{ Text string }
		items := make([]item, len(lines))
		for i, l := range lines {
			items[i].Text = l
		}
		payload = items
		header.Set("Ocp-Apim-Subscription-Key", a.key)
		if a.region != "" {
			header.Set("Ocp-Apim-Subscription-Region", a.region)
		}
		endpoint += "?api-version=3.0&to=" + lang
	case userKeyServiceDeepL:
		// context 只帮它判断语境、不翻也不计费;split_sentences=0 让一行歌词始终当一句。
		payload = map[string]any{
			"text": lines, "target_lang": lang, "split_sentences": "0", "context": strings.Join(lines, "\n"),
		}
		header.Set("Authorization", "DeepL-Auth-Key "+a.key)
	case userKeyServiceGoogle:
		// 密钥放请求头,别用 key= 查询参数:那样密钥进了地址。format 默认是 html,不写会把 & < 这类字符转成实体。
		payload = map[string]any{"q": lines, "target": lang, "format": "text"}
		header.Set("X-Goog-Api-Key", a.key)
	default:
		payload = map[string]any{"from": "auto", "to": lang, "apikey": a.key, "src_text": lines}
	}
	body, err := json.Marshal(payload)
	if err != nil {
		return nil, fmt.Errorf("encode request: %w", err)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(body))
	if err != nil {
		return nil, fmt.Errorf("build request: %w", err)
	}
	req.Header = header
	return req, nil
}

// userKeyLangCode 把 myMemoryLangCode 的写法换成各家的目标语言码;表里没有的原样给,对方不认时按 userKeyFailLanguage 处理。
func userKeyLangCode(service, target string) string {
	codes := map[string]string{}
	switch service {
	case userKeyServiceMicrosoft:
		codes = map[string]string{"zh-CN": "zh-Hans", "zh-TW": "zh-Hant", "no": "nb", "tl": "fil", "sr": "sr-Cyrl", "mn": "mn-Cyrl"}
	case userKeyServiceDeepL:
		codes = map[string]string{"zh-CN": "ZH-HANS", "zh-TW": "ZH-HANT", "en": "EN-US", "pt": "PT-BR", "no": "NB", "fil": "TL"}
	case userKeyServiceNiutrans:
		codes = map[string]string{"zh-CN": "zh", "zh-TW": "cht", "nb": "no", "tl": "fil"}
	}
	if c, ok := codes[target]; ok {
		return c
	}
	if service == userKeyServiceDeepL {
		return strings.ToUpper(target)
	}
	return target
}

// userKeyStatusFailure 按 HTTP 状态和错误码归类,返回的 code 只含数字和认得的错误原因,不带响应里的文字。
func userKeyStatusFailure(service string, status int, body []byte) (kind, code string) {
	if service == userKeyServiceGoogle {
		return googleCloudFailure(status, body)
	}
	code = strconv.Itoa(status)
	if service == userKeyServiceMicrosoft {
		var parsed struct {
			Error struct {
				Code int `json:"code"`
			} `json:"error"`
		}
		if json.Unmarshal(body, &parsed) == nil && parsed.Error.Code != 0 {
			code = strconv.Itoa(parsed.Error.Code)
		}
		switch code {
		case "403001": // 免费档这个月的额度用完
			return userKeyFailQuota, code
		case "400036": // 目标语言不认
			return userKeyFailLanguage, code
		}
	}
	switch {
	case status == http.StatusUnauthorized || status == http.StatusForbidden:
		return userKeyFailAuth, code
	case service == userKeyServiceDeepL && status == 456:
		return userKeyFailQuota, code
	case service == userKeyServiceDeepL && status == http.StatusBadRequest:
		// 请求的别的部分是写死的,400 只会是目标语言不认。
		return userKeyFailLanguage, code
	case status == http.StatusTooManyRequests || status == 529:
		return userKeyFailRate, code
	}
	return userKeyFailService, code
}

// niutransFailureKind:小牛整体出错时 HTTP 仍是 200,看正文里的 error_code。13001 同时表示密钥无效和流量不足。
func niutransFailureKind(code string) string {
	switch code {
	case "13001":
		return userKeyFailAuthOrQuota
	case "13002":
		return userKeyFailAuth
	case "10001":
		return userKeyFailRate
	case "13006", "13007":
		return userKeyFailLanguage
	}
	return userKeyFailService
}

// googleCloudReasons:Cloud Translation 错误正文里认得的原因(error.details[].reason 和 error.errors[].reason)。密钥无效回 400,
// 没开这个 API、密钥限定了别的用途、没开结算回 403,这几种都算密钥不能用;额度用完回 403,超了每分钟的配额回 403 或 429。
var googleCloudReasons = map[string]string{
	"API_KEY_INVALID": userKeyFailAuth, "keyInvalid": userKeyFailAuth, "API_KEY_SERVICE_BLOCKED": userKeyFailAuth,
	"API_KEY_HTTP_REFERRER_BLOCKED": userKeyFailAuth, "API_KEY_IP_ADDRESS_BLOCKED": userKeyFailAuth,
	"API_KEY_ANDROID_APP_BLOCKED": userKeyFailAuth, "API_KEY_IOS_APP_BLOCKED": userKeyFailAuth,
	"SERVICE_DISABLED": userKeyFailAuth, "accessNotConfigured": userKeyFailAuth, "BILLING_DISABLED": userKeyFailAuth,
	"CONSUMER_INVALID":   userKeyFailAuth,
	"dailyLimitExceeded": userKeyFailQuota, "quotaExceeded": userKeyFailQuota,
	"userRateLimitExceeded": userKeyFailRate, "rateLimitExceeded": userKeyFailRate, "RATE_LIMIT_EXCEEDED": userKeyFailRate,
}

// googleCloudFailure 归类 Cloud Translation 的错误。原因按密钥、额度、限速的先后取第一个认得的;都不认得时按状态:400 里
// 只有目标语言是可变的,errors[].reason 是 invalid 就是它不认这个语言。
func googleCloudFailure(status int, body []byte) (kind, code string) {
	var parsed struct {
		Error struct {
			Message string `json:"message"`
			Errors  []struct {
				Reason string `json:"reason"`
			} `json:"errors"`
			Details []struct {
				Reason string `json:"reason"`
			} `json:"details"`
		} `json:"error"`
	}
	_ = json.Unmarshal(body, &parsed)
	var reasons []string
	for _, d := range parsed.Error.Details {
		reasons = append(reasons, d.Reason)
	}
	for _, e := range parsed.Error.Errors {
		reasons = append(reasons, e.Reason)
	}
	code = strconv.Itoa(status)
	for _, want := range []string{userKeyFailAuth, userKeyFailQuota, userKeyFailRate} {
		for _, r := range reasons {
			if googleCloudReasons[r] == want {
				return want, code + " " + r
			}
		}
	}
	switch {
	case strings.Contains(parsed.Error.Message, "API key not valid"):
		return userKeyFailAuth, code
	case strings.Contains(parsed.Error.Message, "Daily Limit Exceeded"):
		return userKeyFailQuota, code
	case status == http.StatusBadRequest && slices.Contains(reasons, "invalid"):
		return userKeyFailLanguage, code
	case status == http.StatusUnauthorized || status == http.StatusForbidden:
		return userKeyFailAuth, code
	case status == http.StatusTooManyRequests:
		return userKeyFailRate, code
	}
	return userKeyFailService, code
}

// parseGoogleCloudTranslation:{"data": {"translations": [{"translatedText": …}, …]}},跟 q 同序。
func parseGoogleCloudTranslation(body []byte) ([]string, bool) {
	var parsed struct {
		Data struct {
			Translations []struct {
				Text string `json:"translatedText"`
			} `json:"translations"`
		} `json:"data"`
	}
	if json.Unmarshal(body, &parsed) != nil || len(parsed.Data.Translations) == 0 {
		return nil, false
	}
	out := make([]string, len(parsed.Data.Translations))
	for i, t := range parsed.Data.Translations {
		out[i] = t.Text
	}
	return out, true
}

func parseMicrosoftTranslation(body []byte) ([]string, bool) {
	var parsed []struct {
		Translations []struct {
			Text string `json:"text"`
		} `json:"translations"`
	}
	if json.Unmarshal(body, &parsed) != nil || len(parsed) == 0 {
		return nil, false
	}
	out := make([]string, len(parsed))
	for i, p := range parsed {
		if len(p.Translations) > 0 {
			out[i] = p.Translations[0].Text
		}
	}
	return out, true
}

func parseDeepLTranslation(body []byte) ([]string, bool) {
	var parsed struct {
		Translations []struct {
			Text string `json:"text"`
		} `json:"translations"`
	}
	if json.Unmarshal(body, &parsed) != nil || len(parsed.Translations) == 0 {
		return nil, false
	}
	out := make([]string, len(parsed.Translations))
	for i, t := range parsed.Translations {
		out[i] = t.Text
	}
	return out, true
}

// parseNiutransTranslation:code 非空 = 整体出错。个别句子出错时(result_code 是 "500")那几句没有 tgt_text,留空串。
func parseNiutransTranslation(body []byte) (lines []string, code string, ok bool) {
	var parsed struct {
		ErrorCode json.RawMessage `json:"error_code"`
		List      []struct {
			Text string `json:"tgt_text"`
		} `json:"tgt_list"`
	}
	if json.Unmarshal(body, &parsed) != nil {
		return nil, "", false
	}
	if len(parsed.List) == 0 {
		return nil, digitsOnly(string(parsed.ErrorCode)), false
	}
	lines = make([]string, len(parsed.List))
	for i, t := range parsed.List {
		lines[i] = t.Text
	}
	return lines, "", true
}

// digitsOnly 只留数字、最多 8 位:错误码要进日志,对方塞别的东西进来也不照抄。
func digitsOnly(s string) string {
	s = strings.Map(func(r rune) rune {
		if r >= '0' && r <= '9' {
			return r
		}
		return -1
	}, s)
	return s[:min(len(s), 8)]
}
