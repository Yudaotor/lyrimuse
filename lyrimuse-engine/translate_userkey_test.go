package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

const userKeyTestKey = "test-secret-0123456789"

// useFakeUserKey 把自填密钥那一级指到假服务器上,并选好服务和密钥。
func useFakeUserKey(t *testing.T, service string, handler http.HandlerFunc) {
	t.Helper()
	srv := httptest.NewServer(handler)
	prevEndpoints, prevAccount, prevFeatures := userKeyTranslateEndpoints, userKeyTranslateAccount, features()
	u := srv.URL
	userKeyTranslateEndpoints = userKeyEndpoints{microsoft: u + "/ms", deeplFree: u + "/free", deeplPro: u + "/pro", niutrans: u + "/niu", google: u + "/google"}
	setUserKeyAccount(service, userKeyTestKey)
	testUserKeyService = service
	for _, s := range userKeyServices {
		setTranslationEngine(s, s == service)
	}
	if service == userKeyServiceGoogle {
		setTranslationEngine(service, true)
	}
	resetUserKeyCooldowns()
	t.Cleanup(func() {
		srv.Close()
		userKeyTranslateEndpoints, userKeyTranslateAccount = prevEndpoints, prevAccount
		setFeatures(prevFeatures)
		testUserKeyService = ""
		resetUserKeyCooldowns()
	})
}

func setUserKeyAccount(service, key string) {
	userKeyTranslateAccount = func(s string) (userKeyAccount, bool) {
		return userKeyAccount{service: service, key: key}, key != "" && s == service
	}
}

// userKeyFake 按各家真实的形状收请求、回译文;translate 给每行的译文。
func userKeyFake(t *testing.T, service string, translate func(string) string, seen *[][]string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		lines := userKeyRequestLines(t, service, body)
		if seen != nil {
			*seen = append(*seen, lines)
		}
		var out []any
		for _, l := range lines {
			switch service {
			case userKeyServiceMicrosoft:
				out = append(out, map[string]any{"translations": []any{map[string]string{"text": translate(l), "to": "zh-Hans"}}})
			case userKeyServiceDeepL:
				out = append(out, map[string]string{"detected_source_language": "JA", "text": translate(l)})
			case userKeyServiceGoogle:
				out = append(out, map[string]string{"translatedText": translate(l), "detectedSourceLanguage": "ja"})
			default:
				out = append(out, map[string]string{"tgt_text": translate(l), "from": "ja", "to": "zh"})
			}
		}
		var reply any = out
		switch service {
		case userKeyServiceDeepL:
			reply = map[string]any{"translations": out}
		case userKeyServiceNiutrans:
			reply = map[string]any{"result_code": "200", "tgt_list": out}
		case userKeyServiceGoogle:
			reply = map[string]any{"data": map[string]any{"translations": out}}
		}
		_ = json.NewEncoder(w).Encode(reply)
	}
}

func userKeyRequestLines(t *testing.T, service string, body []byte) []string {
	t.Helper()
	if service == userKeyServiceMicrosoft {
		var items []struct{ Text string }
		if err := json.Unmarshal(body, &items); err != nil {
			t.Errorf("请求正文解不出来: %v", err)
		}
		lines := make([]string, len(items))
		for i, it := range items {
			lines[i] = it.Text
		}
		return lines
	}
	var req struct {
		Text    []string `json:"text"`
		SrcText []string `json:"src_text"`
		Q       []string `json:"q"`
	}
	if err := json.Unmarshal(body, &req); err != nil {
		t.Errorf("请求正文解不出来: %v", err)
	}
	return append(append(req.Text, req.SrcText...), req.Q...)
}

// userKeyServices:列表里单独一行的三家。Google 的密钥挂在 Google 那一级上,共用请求代码的用例用 userKeyRequestServices。
var userKeyServices = []string{userKeyServiceMicrosoft, userKeyServiceDeepL, userKeyServiceNiutrans}

var userKeyRequestServices = append(slices.Clone(userKeyServices), userKeyServiceGoogle)

func TestUserKeyRequestShape(t *testing.T) {
	a := func(service, key, region string) userKeyAccount {
		return userKeyAccount{service: service, key: key, region: region}
	}
	for _, tc := range []struct {
		name    string
		account userKeyAccount
		url     string
		headers map[string]string
		body    string
	}{
		{"Microsoft 全局资源", a("microsoft", "k1", ""), "https://api.cognitive.microsofttranslator.com/translate?api-version=3.0&to=zh-Hans",
			map[string]string{"Ocp-Apim-Subscription-Key": "k1", "Ocp-Apim-Subscription-Region": ""}, `[{"Text":"あ"},{"Text":"い"}]`},
		{"Microsoft 区域资源", a("microsoft", "k1", "eastasia"), "https://api.cognitive.microsofttranslator.com/translate?api-version=3.0&to=zh-Hans",
			map[string]string{"Ocp-Apim-Subscription-Region": "eastasia"}, `[{"Text":"あ"},{"Text":"い"}]`},
		{"DeepL 免费版", a("deepl", "k2:fx", ""), "https://api-free.deepl.com/v2/translate",
			map[string]string{"Authorization": "DeepL-Auth-Key k2:fx"}, `{"context":"あ\nい","split_sentences":"0","target_lang":"ZH-HANS","text":["あ","い"]}`},
		{"DeepL 付费版", a("deepl", "k2", ""), "https://api.deepl.com/v2/translate",
			map[string]string{"Authorization": "DeepL-Auth-Key k2"}, `{"context":"あ\nい","split_sentences":"0","target_lang":"ZH-HANS","text":["あ","い"]}`},
		{"小牛", a("niutrans", "k3", ""), "https://api.niutrans.com/NiuTransServer/translationArray",
			nil, `{"apikey":"k3","from":"auto","src_text":["あ","い"],"to":"zh"}`},
		// Cloud Translation Basic v2:POST /language/translate/v2,密钥走 X-Goog-Api-Key 请求头,不进地址。
		{"Google", a("google", "k4", ""), "https://translation.googleapis.com/language/translate/v2",
			map[string]string{"X-Goog-Api-Key": "k4", "Content-Type": "application/json; charset=UTF-8"}, `{"format":"text","q":["あ","い"],"target":"zh-CN"}`},
	} {
		real := userKeyEndpoints{"https://api.cognitive.microsofttranslator.com/translate", "https://api-free.deepl.com/v2/translate",
			"https://api.deepl.com/v2/translate", "https://api.niutrans.com/NiuTransServer/translationArray",
			"https://translation.googleapis.com/language/translate/v2"}
		if real != userKeyTranslateEndpointsDefault {
			t.Fatalf("官方地址变了: %+v", userKeyTranslateEndpointsDefault)
		}
		req, err := newUserKeyRequest(context.Background(), real.forAccount(tc.account), tc.account, []string{"あ", "い"}, userKeyLangCode(tc.account.service, "zh-CN"))
		if err != nil {
			t.Fatal(err)
		}
		body, _ := io.ReadAll(req.Body)
		if req.Method != http.MethodPost || req.URL.String() != tc.url || string(body) != tc.body {
			t.Errorf("%s: %s %s %s", tc.name, req.Method, req.URL, body)
		}
		for k, v := range tc.headers {
			if got := req.Header.Get(k); got != v {
				t.Errorf("%s: 请求头 %s = %q,应为 %q", tc.name, k, got, v)
			}
		}
		if !guardReadOnlyPOST(req) {
			t.Errorf("%s: 应归出站闸管", tc.name)
		}
	}
}

func TestUserKeyLangCodes(t *testing.T) {
	for _, tc := range []struct{ target, ms, deepl, niu string }{
		{"zh-CN", "zh-Hans", "ZH-HANS", "zh"}, {"zh-TW", "zh-Hant", "ZH-HANT", "cht"},
		{"en", "en", "EN-US", "en"}, {"pt", "pt", "PT-BR", "pt"}, {"ja", "ja", "JA", "ja"},
		{"no", "nb", "NB", "no"}, {"nb", "nb", "NB", "no"}, {"fil", "fil", "TL", "fil"},
	} {
		got := []string{userKeyLangCode("microsoft", tc.target), userKeyLangCode("deepl", tc.target), userKeyLangCode("niutrans", tc.target)}
		if got[0] != tc.ms || got[1] != tc.deepl || got[2] != tc.niu {
			t.Errorf("%s → %v", tc.target, got)
		}
		// Google 认的就是 myMemoryLangCode 这套写法(zh-CN / zh-TW / 两位代码),原样给。
		if g := userKeyLangCode("google", tc.target); g != tc.target {
			t.Errorf("google %s → %s", tc.target, g)
		}
	}
}

// 分块:每家单次不超过它的行数上限,译文仍逐行对齐;译文里的换行压成空格。
func TestUserKeyTranslateChunksAndAligns(t *testing.T) {
	lines := make([]string, 120)
	for i := range lines {
		lines[i] = fmt.Sprintf("line %d", i)
	}
	for _, service := range userKeyRequestServices {
		var seen [][]string
		useFakeUserKey(t, service, userKeyFake(t, service, func(s string) string { return "译\n" + s }, &seen))
		got, err := userKeyTranslateLines(context.Background(), http.DefaultClient, testUserKeyService, lines, "zh-CN")
		if err != nil || len(got) != len(lines) {
			t.Fatalf("%s: len=%d err=%v", service, len(got), err)
		}
		for i := range lines {
			if got[i] != "译 "+lines[i] {
				t.Fatalf("%s: 第 %d 行 = %q", service, i, got[i])
			}
		}
		maxLines, _ := userKeyLimits(service)
		if want := (len(lines) + maxLines - 1) / maxLines; len(seen) != want {
			t.Errorf("%s: 发了 %d 次,应为 %d", service, len(seen), want)
		}
	}
}

// 行数对不上的那一块整块留空;小牛单句出错只空那一句。
func TestUserKeyMisalignedAndPartialReplies(t *testing.T) {
	useFakeUserKey(t, userKeyServiceDeepL, func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, `{"translations":[{"text":"只有一行"}]}`)
	})
	got, err := userKeyTranslateLines(context.Background(), http.DefaultClient, testUserKeyService, []string{"a", "b"}, "zh-CN")
	if err != nil || strings.Join(got, "|") != "|" {
		t.Errorf("行数对不上应留空: %q %v", got, err)
	}
	useFakeUserKey(t, userKeyServiceNiutrans, func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, `{"result_code":"500","tgt_list":[{"tgt_text":"甲"},{"error_code":"13003","error_msg":"x"}]}`)
	})
	got, err = userKeyTranslateLines(context.Background(), http.DefaultClient, testUserKeyService, []string{"a", "b"}, "zh-CN")
	if err != nil || strings.Join(got, "|") != "甲|" {
		t.Errorf("单句出错只空那一句: %q %v", got, err)
	}
}

// 服务层失败:归类、冷却多久、冷却期间不再请求、换了密钥立刻解除;错误文本和日志里没有密钥。
func TestUserKeyFailuresClassifyAndCoolDown(t *testing.T) {
	var logs bytes.Buffer
	for _, tc := range []struct {
		service, name string
		status        int
		header, body  string
		kind          string
		cooldown      time.Duration
	}{
		{"microsoft", "密钥错", 401, "", `{"error":{"code":401001,"message":"` + userKeyTestKey + `"}}`, userKeyFailAuth, userKeyRejectCooldown},
		{"microsoft", "免费额度用完", 403, "", `{"error":{"code":403001,"message":"x"}}`, userKeyFailQuota, userKeyRejectCooldown},
		{"microsoft", "目标语言不认", 400, "", `{"error":{"code":400036,"message":"x"}}`, userKeyFailLanguage, userKeyRejectCooldown},
		{"microsoft", "限流带 Retry-After", 429, "20", `{"error":{"code":429001,"message":"x"}}`, userKeyFailRate, 20 * time.Second},
		{"microsoft", "5xx", 503, "", "", userKeyFailService, userKeyCooldown},
		{"deepl", "密钥错", 403, "", `{"message":"Forbidden"}`, userKeyFailAuth, userKeyRejectCooldown},
		{"deepl", "额度用完", 456, "", "", userKeyFailQuota, userKeyRejectCooldown},
		{"deepl", "限流", 429, "", "", userKeyFailRate, userKeyRateCooldown},
		{"deepl", "限流的另一种写法", 529, "", "", userKeyFailRate, userKeyRateCooldown},
		{"deepl", "5xx", 500, "", "", userKeyFailService, userKeyCooldown},
		{"deepl", "跳转不跟", 307, "", "", userKeyFailService, userKeyCooldown},
		{"deepl", "返回形状不对", 200, "", "<html>" + userKeyTestKey, userKeyFailService, userKeyCooldown},
		{"niutrans", "密钥错或额度不足", 200, "", `{"error_code":"13001","error_msg":"x","apikey":"` + userKeyTestKey + `"}`, userKeyFailAuthOrQuota, userKeyRejectCooldown},
		{"niutrans", "太频繁", 200, "", `{"error_code":"10001","apikey":"` + userKeyTestKey + `"}`, userKeyFailRate, userKeyRateCooldown},
		{"niutrans", "语言不支持", 200, "", `{"error_code":"13007"}`, userKeyFailLanguage, userKeyRejectCooldown},
		{"niutrans", "错误码里塞了别的", 200, "", `{"error_code":"` + userKeyTestKey + `"}`, userKeyFailService, userKeyCooldown},
		{"google", "密钥无效", 400, "", googleCloudError(400, "API key not valid. Please pass a valid API key.", "INVALID_ARGUMENT", "badRequest", "API_KEY_INVALID"), userKeyFailAuth, userKeyRejectCooldown},
		{"google", "没开这个 API", 403, "", googleCloudError(403, "Cloud Translation API has not been used", "PERMISSION_DENIED", "accessNotConfigured", "SERVICE_DISABLED"), userKeyFailAuth, userKeyRejectCooldown},
		{"google", "密钥限定了别的 API", 403, "", googleCloudError(403, "x", "PERMISSION_DENIED", "forbidden", "API_KEY_SERVICE_BLOCKED"), userKeyFailAuth, userKeyRejectCooldown},
		{"google", "没开结算", 403, "", googleCloudError(403, "x", "PERMISSION_DENIED", "", "BILLING_DISABLED"), userKeyFailAuth, userKeyRejectCooldown},
		{"google", "当天额度用完", 403, "", googleCloudError(403, "Daily Limit Exceeded", "", "dailyLimitExceeded", ""), userKeyFailQuota, userKeyRejectCooldown},
		{"google", "每分钟配额", 403, "", googleCloudError(403, "User Rate Limit Exceeded", "", "userRateLimitExceeded", ""), userKeyFailRate, userKeyRateCooldown},
		{"google", "429", 429, "", googleCloudError(429, "x", "RESOURCE_EXHAUSTED", "", "RATE_LIMIT_EXCEEDED"), userKeyFailRate, userKeyRateCooldown},
		{"google", "目标语言不认", 400, "", googleCloudError(400, "Invalid Value", "", "invalid", ""), userKeyFailLanguage, userKeyRejectCooldown},
		{"google", "只有消息文字", 400, "", `{"error":{"code":400,"message":"API key not valid. ` + userKeyTestKey + `"}}`, userKeyFailAuth, userKeyRejectCooldown},
		{"google", "5xx", 503, "", "", userKeyFailService, userKeyCooldown},
		{"google", "返回形状不对", 200, "", `{"data":{}}`, userKeyFailService, userKeyCooldown},
	} {
		var calls atomic.Int32
		useFakeUserKey(t, tc.service, func(w http.ResponseWriter, r *http.Request) {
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
		name := tc.service + " " + tc.name
		_, err := userKeyTranslateLines(context.Background(), http.DefaultClient, testUserKeyService, []string{"a"}, "zh-CN")
		var failure *userKeyError
		if !errors.As(err, &failure) || failure.kind != tc.kind || failure.cooldown() != tc.cooldown {
			t.Errorf("%s: err=%v", name, err)
			continue
		}
		fmt.Fprintln(&logs, err)
		if _, err := userKeyTranslateLines(context.Background(), http.DefaultClient, testUserKeyService, []string{"a"}, "zh-CN"); !errors.Is(err, errUserKeyCooling) || calls.Load() != 1 {
			t.Errorf("%s: 冷却期间不该再请求: err=%v calls=%d", name, err, calls.Load())
		}
		setUserKeyAccount(tc.service, userKeyTestKey+"-new")
		if _, err := userKeyTranslateLines(context.Background(), http.DefaultClient, testUserKeyService, []string{"a"}, "zh-CN"); errors.Is(err, errUserKeyCooling) || calls.Load() != 2 {
			t.Errorf("%s: 换了密钥应当场再试: err=%v calls=%d", name, err, calls.Load())
		}
	}
	if strings.Contains(logs.String(), userKeyTestKey) {
		t.Errorf("错误文本里带着密钥:\n%s", logs.String())
	}
}

// googleCloudError 拼一份 Google API 的错误正文(error.errors[] 是旧格式的原因,error.details[] 是 ErrorInfo)。
func googleCloudError(code int, message, status, reason, info string) string {
	e := map[string]any{"code": code, "message": message}
	if status != "" {
		e["status"] = status
	}
	if reason != "" {
		e["errors"] = []any{map[string]string{"message": message, "domain": "global", "reason": reason}}
	}
	if info != "" {
		e["details"] = []any{map[string]any{"@type": "type.googleapis.com/google.rpc.ErrorInfo", "reason": info, "domain": "googleapis.com"}}
	}
	b, _ := json.Marshal(map[string]any{"error": e})
	return string(b)
}

// 错误码只带认得的原因,不照抄响应。
func TestGoogleCloudFailureCode(t *testing.T) {
	if userKeyServiceGoogle != translationEngineGoogle {
		t.Fatal("Google 的服务名和来源 id 必须同值")
	}
	kind, code := googleCloudFailure(400, []byte(googleCloudError(400, "x", "", "badRequest", "API_KEY_INVALID")))
	if kind != userKeyFailAuth || code != "400 API_KEY_INVALID" {
		t.Errorf("kind=%s code=%q", kind, code)
	}
	if _, code := googleCloudFailure(403, []byte(googleCloudError(403, "x", "", userKeyTestKey, userKeyTestKey))); code != "403" {
		t.Errorf("不认得的原因不该进 code: %q", code)
	}
	// 同一份错误里带了几类原因时,密钥问题优先。
	if kind, code := googleCloudFailure(400, []byte(googleCloudError(400, "x", "", "rateLimitExceeded", "API_KEY_INVALID"))); kind != userKeyFailAuth || code != "400 API_KEY_INVALID" {
		t.Errorf("几类原因并存: kind=%s code=%q", kind, code)
	}
	// 原因一个都不认得时按状态码兜底。
	for _, tc := range []struct {
		status int
		want   string
	}{{401, userKeyFailAuth}, {403, userKeyFailAuth}, {429, userKeyFailRate}, {500, userKeyFailService}} {
		if kind, _ := googleCloudFailure(tc.status, []byte(googleCloudError(tc.status, "x", "", "", ""))); kind != tc.want {
			t.Errorf("%d 没有原因: kind=%s, want %s", tc.status, kind, tc.want)
		}
	}
}

func TestUserKeyUnreachableAndCanceled(t *testing.T) {
	useFakeUserKey(t, userKeyServiceMicrosoft, func(http.ResponseWriter, *http.Request) {})
	userKeyTranslateEndpoints.microsoft = "http://127.0.0.1:1/translate"
	canceled, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := userKeyTranslateLines(canceled, http.DefaultClient, testUserKeyService, []string{"a"}, "zh-CN"); err == nil || userKeyCooling(userKeyAccount{service: "microsoft", key: userKeyTestKey}, "zh-CN", time.Now()) != nil {
		t.Errorf("上层取消不算服务的问题,不冷却: %v", err)
	}
	_, err := userKeyTranslateLines(context.Background(), http.DefaultClient, testUserKeyService, []string{"a"}, "zh-CN")
	var failure *userKeyError
	if !errors.As(err, &failure) || failure.kind != userKeyFailUnreachable {
		t.Errorf("连不上: %v", err)
	}
}

// 中途失败:前面翻好的那一块照样交回。
func TestUserKeyKeepsFinishedChunksOnFailure(t *testing.T) {
	lines := make([]string, 60)
	for i := range lines {
		lines[i] = fmt.Sprintf("line %d", i)
	}
	ok := userKeyFake(t, userKeyServiceDeepL, func(s string) string { return "译" + s }, nil)
	var calls atomic.Int32
	useFakeUserKey(t, userKeyServiceDeepL, func(w http.ResponseWriter, r *http.Request) {
		if calls.Add(1) > 1 {
			w.WriteHeader(456)
			return
		}
		ok(w, r)
	})
	got, err := userKeyTranslateLines(context.Background(), http.DefaultClient, testUserKeyService, lines, "zh-CN")
	if err == nil || len(got) != 60 || got[49] != "译line 49" || got[50] != "" {
		t.Errorf("err=%v len=%d", err, len(got))
	}
}

const userKeyTestLRC = "[00:01.00]きみのことがすき\n[00:02.00]あいたいよ\n[00:03.00]よるがあける\n"

// 链顺序:自填密钥翻够了,Google 和 MyMemory 都不问。
func TestChainUserKeyComesBeforeGoogle(t *testing.T) {
	for _, service := range userKeyServices {
		var google atomic.Int32
		useFakeGoogle(t, func(http.ResponseWriter, *http.Request) { google.Add(1) })
		useFakeUserKey(t, service, userKeyFake(t, service, func(s string) string { return fakeTranslated("钥:", s) }, nil))
		res, err := machineTranslateLRCWithBase(context.Background(), http.DefaultClient, "http://127.0.0.1:1", userKeyTestLRC, "zh-CN", "", "")
		if err != nil || strings.Count(res.lrc, "钥:") != 3 || google.Load() != 0 || res.engines != service+"=3" {
			t.Errorf("%s: err=%v google=%d engines=%q\n%s", service, err, google.Load(), res.engines, res.lrc)
		}
	}
}

// 没选服务或没填密钥:这一级不走,Google 照旧接手。
func TestChainUserKeyOffGoesStraightToGoogle(t *testing.T) {
	var calls atomic.Int32
	useFakeUserKey(t, userKeyServiceDeepL, func(http.ResponseWriter, *http.Request) { calls.Add(1) })
	setUserKeyAccount(userKeyServiceOff, "")
	useFakeGoogle(t, func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, googleReply(t, []string{"谷一", "谷二", "谷三"}))
	})
	res, err := machineTranslateLRCWithBase(context.Background(), http.DefaultClient, "http://127.0.0.1:1", userKeyTestLRC, "zh-CN", "", "")
	if err != nil || calls.Load() != 0 || res.engines != "google=3" {
		t.Errorf("err=%v calls=%d engines=%q", err, calls.Load(), res.engines)
	}
}

// 密钥被拒:Google 接手,译文照出;Google、MyMemory 也没翻出来时报「服务不可用」,不算这首歌一次尝试。
func TestChainUserKeyRejectedFallsBackWithoutBurningRetries(t *testing.T) {
	reject := func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusForbidden) }
	useFakeUserKey(t, userKeyServiceDeepL, reject)
	reply := []string{"谷一", "谷二", "谷三"}
	useFakeGoogle(t, func(w http.ResponseWriter, _ *http.Request) { _, _ = io.WriteString(w, googleReply(t, reply)) })
	mymemory := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewEncoder(w).Encode(map[string]any{"responseStatus": 200, "responseData": map[string]string{"translatedText": r.URL.Query().Get("q")}})
	}))
	defer mymemory.Close()
	run := func() (translationResult, error) {
		return machineTranslateLRCWithBase(context.Background(), http.DefaultClient, mymemory.URL, userKeyTestLRC, "zh-CN", "", "")
	}
	if res, err := run(); err != nil || res.engines != "google=3" {
		t.Errorf("Google 应接手: err=%v engines=%q", err, res.engines)
	}
	reply = []string{"きみのことがすき", "あいたいよ", "よるがあける"}
	for _, when := range []string{"冷却中", "刚被拒"} {
		if res, err := run(); !errors.Is(err, errTranslateServiceDown) || res.lrc != "" {
			t.Errorf("%s: 应报服务不可用: %v %+v", when, err, res)
		}
		resetUserKeyCooldowns()
	}
	// 没有自填密钥时同样的结果按「翻不出来」算,跟以前一样。
	setUserKeyAccount(userKeyServiceOff, "")
	if res, err := run(); err != nil || res.lrc != "" {
		t.Errorf("没选服务: %v %+v", err, res)
	}
}

// 机翻在半路关掉:还没发的请求不发。
func TestChainUserKeyStopsWhenMachineTranslationTurnedOff(t *testing.T) {
	var calls atomic.Int32
	useFakeUserKey(t, userKeyServiceMicrosoft, func(http.ResponseWriter, *http.Request) { calls.Add(1) })
	f := features()
	f.LyricsMachineTranslation = false
	setFeatures(f)
	_, err := machineTranslateLRCWithBase(withTranslationSwitch(context.Background()), http.DefaultClient, "http://127.0.0.1:1", userKeyTestLRC, "zh-CN", "", "")
	if !errors.Is(err, errMachineTranslationOff) || calls.Load() != 0 {
		t.Errorf("err=%v calls=%d", err, calls.Load())
	}
}

func TestConfigUserKeyAccount(t *testing.T) {
	c := configFromBytes([]byte(`{"translate_microsoft_key":" ms-key-000 ","translate_microsoft_region":"eastasia ","translate_deepl_key":"dl-key-000:fx"}`))
	if a, ok := c.userKeyAccount("microsoft"); !ok || a != (userKeyAccount{service: "microsoft", key: "ms-key-000", region: "eastasia"}) {
		t.Errorf("microsoft: %+v %v", a, ok)
	}
	if a, ok := c.userKeyAccount("deepl"); !ok || a.key != "dl-key-000:fx" || a.region != "" {
		t.Errorf("deepl: %+v %v", a, ok)
	}
	for _, s := range []string{"niutrans", "off", ""} {
		if _, ok := c.userKeyAccount(s); ok {
			t.Errorf("%q 没有密钥,不该走", s)
		}
	}
	for in, want := range map[string]string{"DeepL ": "deepl", "microsoft": "microsoft", "niutrans": "niutrans", "": "off", "baidu": "off"} {
		if got := resolveTranslationService(in); got != want {
			t.Errorf("resolveTranslationService(%q) = %q", in, got)
		}
	}
	if got := scrubSecrets("boom ms-key-000 dl-key-000:fx"); strings.Contains(got, "key-000") {
		t.Errorf("日志脱敏没认出密钥: %s", got)
	}
}

// 状态文件:只在密钥被拒、额度用完时写,翻成一次就删;形状跟 App 读的样例一致。
func TestUserKeyStatusFile(t *testing.T) {
	path := filepath.Join(t.TempDir(), "translate-status.json")
	setUserKeyStatusPath(path)
	t.Cleanup(func() { setUserKeyStatusPath("") })
	exists := func() bool { _, err := os.Stat(path); return err == nil }

	noteUserKeyFailure(&userKeyError{service: "deepl", kind: userKeyFailService})
	if exists() {
		t.Error("5xx 不写状态文件")
	}
	noteUserKeyFailure(&userKeyError{service: "deepl", kind: userKeyFailQuota})
	var got, sample userKeyStatusFile
	data, err := os.ReadFile(path)
	if err != nil || json.Unmarshal(data, &got) != nil {
		t.Fatalf("额度用完应写状态文件: %v", err)
	}
	raw, err := os.ReadFile(filepath.Join("..", "shared", "testdata", "translate-status", "quota.json"))
	if err != nil || json.Unmarshal(raw, &sample) != nil {
		t.Fatalf("样例: %v", err)
	}
	if got.Since = sample.Since; got != sample {
		t.Errorf("跟样例不一致: %+v %+v", got, sample)
	}
	noteUserKeyWorked("microsoft")
	if !exists() {
		t.Error("别家翻成不该删掉")
	}
	noteUserKeyWorked("deepl")
	if exists() {
		t.Error("翻成一次应删掉")
	}
	noteUserKeyFailure(&userKeyError{service: "deepl", kind: userKeyFailAuth})
	applyConfigChange(&config{TranslateMicrosoftKey: "old", TranslateMicrosoftRegion: "a"}, &config{TranslateMicrosoftKey: "new", TranslateMicrosoftRegion: "b"})
	if !exists() {
		t.Error("换的是别家的密钥,记着 DeepL 被拒的状态文件不该删")
	}
	applyConfigChange(&config{TranslateDeepLKey: "old"}, &config{TranslateDeepLKey: "new"})
	if exists() {
		t.Error("换了密钥应删掉")
	}
	noteUserKeyFailure(&userKeyError{service: "microsoft", kind: userKeyFailAuth})
	applyConfigChange(&config{TranslateMicrosoftRegion: "a"}, &config{TranslateMicrosoftRegion: "b"})
	if exists() {
		t.Error("换了 Azure 区域应删掉 Microsoft 那份")
	}
	// App 撤掉了文件、引擎没经 userKeyStatusDismissed(冷却过了期):同一家同一种再失败要照写,不能当成写过了。
	noteUserKeyFailure(&userKeyError{service: "deepl", kind: userKeyFailQuota})
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	noteUserKeyFailure(&userKeyError{service: "deepl", kind: userKeyFailQuota})
	if !exists() {
		t.Error("文件被撤掉后同一种失败又来,应重新写出")
	}
}

// 不支持目标语言引起的冷却:报 errUserKeyCoolingLanguage(仍算 errUserKeyCooling),链上不据此判服务不可用(等多久都一样,
// 按服务不可用交回会一直推迟、不记次数)。
func TestUserKeyLanguageCooldownIsNotServiceDown(t *testing.T) {
	var calls atomic.Int32
	useFakeUserKey(t, userKeyServiceDeepL, func(w http.ResponseWriter, _ *http.Request) { calls.Add(1) })
	tripUserKeyCooldown(userKeyAccount{service: userKeyServiceDeepL, key: userKeyTestKey}, "zh-CN", userKeyFailLanguage, time.Now().Add(time.Hour))
	_, err := userKeyTranslateLines(context.Background(), http.DefaultClient, testUserKeyService, []string{"a"}, "zh-CN")
	if !errors.Is(err, errUserKeyCoolingLanguage) || !errors.Is(err, errUserKeyCooling) || calls.Load() != 0 {
		t.Fatalf("语言类冷却: %v calls=%d", err, calls.Load())
	}
	mymemory := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewEncoder(w).Encode(map[string]any{"responseStatus": 200, "responseData": map[string]string{"translatedText": r.URL.Query().Get("q")}})
	}))
	defer mymemory.Close()
	setTranslationEngineOrder(userKeyServiceDeepL, translationEngineMyMemory)
	res, err := machineTranslateLRCWithBase(context.Background(), http.DefaultClient, mymemory.URL, userKeyTestLRC, "zh-CN", "", "")
	if errors.Is(err, errTranslateServiceDown) || res.lrc != "" {
		t.Errorf("语言类冷却、后面也没翻出来:按翻不出来算,不报服务不可用: %v %+v", err, res)
	}
	resetUserKeyCooldowns()
	tripUserKeyCooldown(userKeyAccount{service: userKeyServiceDeepL, key: userKeyTestKey}, "zh-CN", userKeyFailAuth, time.Now().Add(time.Hour))
	if _, err := machineTranslateLRCWithBase(context.Background(), http.DefaultClient, mymemory.URL, userKeyTestLRC, "zh-CN", "", ""); !errors.Is(err, errTranslateServiceDown) {
		t.Errorf("对照:密钥被拒的冷却照旧报服务不可用: %v", err)
	}
}

// 「测试」测通后 App 删了状态文件:密钥被拒引起的冷却当场解除,下一次照常请求;语言类冷却、别家的状态文件不受影响。
func TestUserKeyCooldownLiftedWhenStatusDismissed(t *testing.T) {
	var calls atomic.Int32
	var reject atomic.Bool
	reject.Store(true)
	useFakeUserKey(t, userKeyServiceDeepL, func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		if reject.Load() {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		userKeyFake(t, userKeyServiceDeepL, func(s string) string { return "译" + s }, nil)(w, r)
	})
	path := filepath.Join(t.TempDir(), "translate-status.json")
	setUserKeyStatusPath(path)
	t.Cleanup(func() { setUserKeyStatusPath("") })
	translate := func() error {
		_, err := userKeyTranslateLines(context.Background(), http.DefaultClient, testUserKeyService, []string{"a"}, "zh-CN")
		return err
	}
	if err := translate(); err == nil {
		t.Fatal("前提:密钥被拒")
	}
	if _, err := os.Stat(path); err != nil {
		t.Fatalf("前提:写了状态文件: %v", err)
	}
	if err := translate(); !errors.Is(err, errUserKeyCooling) || calls.Load() != 1 {
		t.Fatalf("文件还在就照样冷却: %v calls=%d", err, calls.Load())
	}
	reject.Store(false)
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if err := translate(); err != nil || calls.Load() != 2 {
		t.Fatalf("文件被撤掉:冷却解除、照常请求: %v calls=%d", err, calls.Load())
	}

	// 写过的是别家:文件没了也不解除这一家。
	resetUserKeyCooldowns()
	tripUserKeyCooldown(userKeyAccount{service: userKeyServiceDeepL, key: userKeyTestKey}, "zh-CN", userKeyFailAuth, time.Now().Add(time.Hour))
	noteUserKeyFailure(&userKeyError{service: userKeyServiceMicrosoft, kind: userKeyFailAuth})
	_ = os.Remove(path)
	if err := translate(); !errors.Is(err, errUserKeyCooling) {
		t.Errorf("状态文件记的是别家:不解除: %v", err)
	}
}

func TestTestTranslationService(t *testing.T) {
	ctx := context.Background()
	for _, service := range userKeyRequestServices {
		srv := httptest.NewServer(userKeyFake(t, service, func(s string) string { return "译" + s }, nil))
		got := testTranslationService(ctx, http.DefaultClient, translationTestRequest{Service: service, Key: userKeyTestKey, Target: "zh", Endpoint: srv.URL})
		if !got.OK || strings.Join(got.Lines, "") != "译Good morning" {
			t.Errorf("%s: %+v", service, got)
		}
		srv.Close()
		got = testTranslationService(ctx, http.DefaultClient, translationTestRequest{Service: service, Key: userKeyTestKey, Target: "zh", Endpoint: srv.URL})
		if got.OK || got.Kind != userKeyFailUnreachable {
			t.Errorf("%s 连不上: %+v", service, got)
		}
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusUnauthorized) }))
	defer srv.Close()
	if got := testTranslationService(ctx, http.DefaultClient, translationTestRequest{Service: "microsoft", Key: userKeyTestKey, Target: "zh", Endpoint: srv.URL}); got.Kind != userKeyFailAuth || got.Code != "401" {
		t.Errorf("密钥错: %+v", got)
	}
	// 地址不是回环的一律不发,免得密钥被带到别处。
	for _, endpoint := range []string{"https://example.com/translate", "http://127.0.0.1.example.com/"} {
		if got := testTranslationService(ctx, http.DefaultClient, translationTestRequest{Service: "deepl", Key: userKeyTestKey, Target: "zh", Endpoint: endpoint}); got.OK || got.Code != "endpoint must be loopback" {
			t.Errorf("%s: %+v", endpoint, got)
		}
	}
	if got := testTranslationService(ctx, http.DefaultClient, translationTestRequest{Service: "deepl", Key: "  ", Target: "zh"}); got.Kind != userKeyFailAuth {
		t.Errorf("没填密钥: %+v", got)
	}
}

// 回补整条路(backfillTranslation):自填密钥翻出的译文落盘、标机翻和语言;密钥被拒时 Google 接手,
// 同样落盘、不记这首歌一次尝试。App 读的是磁盘上这份缓存。
func TestBackfillUserKeyPersistsAndFallsBackToGoogle(t *testing.T) {
	for _, reject := range []bool{false, true} {
		var google, mymemory atomic.Int32
		useFakeGoogle(t, func(w http.ResponseWriter, _ *http.Request) {
			google.Add(1)
			_, _ = io.WriteString(w, googleReply(t, []string{"谷一", "谷二", "谷三"}))
		})
		handler := userKeyFake(t, userKeyServiceDeepL, func(s string) string { return fakeTranslated("钥:", s) }, nil)
		if reject {
			handler = func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusUnauthorized) }
		}
		useFakeUserKey(t, userKeyServiceDeepL, handler)
		f := features()
		f.LyricsMachineTranslation, f.LyricsTranslationLanguage = true, "zh"
		setFeatures(f)
		mm := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { mymemory.Add(1) }))

		savedCache, savedPath, savedBase, savedDir, savedClient := enrichCache, enrichPath, translateBaseURL, lyricsDir(), translateClient
		translateBaseURL, translateClient = mm.URL, http.DefaultClient
		setLyricsDir("")
		cachePath := filepath.Join(t.TempDir(), "enrich-cache.json")
		enrichPath = cachePath
		const key = "Lyrimuse测试|自填密钥|"
		enrichCache = enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt(userKeyTestLRC)}})
		translationInflight = map[string]bool{key: true}

		backfillTranslation(key)

		raw, err := os.ReadFile(cachePath)
		var onDisk enrichMap
		if err == nil {
			err = json.Unmarshal(raw, &onDisk)
		}
		enrichCache, enrichPath, translateBaseURL, translateClient = savedCache, savedPath, savedBase, savedClient
		setLyricsDir(savedDir)
		mm.Close()
		if err != nil {
			t.Fatalf("reject=%v: 缓存没落盘: %v", reject, err)
		}
		hydrateEnrichBodies(onDisk, enrichBodiesDirFor(cachePath))
		got := onDisk.at(key)
		want, wantGoogle := "钥:", int32(0)
		if reject {
			want, wantGoogle = "谷", 1
		}
		if strings.Count(got.LyricsTr.String(), want) != 3 || got.LyricsTrSource != lyricsTrSourceMachine || got.LyricsTrLang != "zh-CN" ||
			got.TranslationRetryCount != 0 || google.Load() != wantGoogle || mymemory.Load() != 0 {
			t.Errorf("reject=%v: source=%q lang=%q retries=%d google=%d mymemory=%d\n%s", reject, got.LyricsTrSource, got.LyricsTrLang,
				got.TranslationRetryCount, google.Load(), mymemory.Load(), got.LyricsTr.String())
		}
	}
}
