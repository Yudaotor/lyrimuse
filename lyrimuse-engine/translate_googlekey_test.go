package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
)

// googleKeyFakes 把 Google 那一级的官方接口和免费端点都指到假服务器上。official 为 nil = 没填密钥。
func googleKeyFakes(t *testing.T, official http.HandlerFunc, free []string) (officialCalls, freeCalls *atomic.Int32, seen *[]*http.Request) {
	t.Helper()
	officialCalls, freeCalls = new(atomic.Int32), new(atomic.Int32)
	var reqs []*http.Request
	useFakeGoogle(t, func(w http.ResponseWriter, _ *http.Request) {
		freeCalls.Add(1)
		_, _ = io.WriteString(w, googleReply(t, free))
	})
	handler := official
	if handler == nil {
		handler = func(http.ResponseWriter, *http.Request) {}
	}
	useFakeUserKey(t, userKeyServiceGoogle, func(w http.ResponseWriter, r *http.Request) {
		officialCalls.Add(1)
		reqs = append(reqs, r.Clone(context.Background()))
		handler(w, r)
	})
	if official == nil {
		setUserKeyAccount(userKeyServiceOff, "")
	}
	return officialCalls, freeCalls, &reqs
}

func runGoogleKeyChain(t *testing.T) (translationResult, error) {
	t.Helper()
	return machineTranslateLRCWithBase(context.Background(), http.DefaultClient, "http://127.0.0.1:1", userKeyTestLRC, "zh-CN", "", "")
}

// 填了密钥:只走官方接口,密钥在请求头、不在地址里,免费端点不碰。
func TestChainGoogleKeyUsesOfficialAPI(t *testing.T) {
	official, free, reqs := googleKeyFakes(t, userKeyFake(t, userKeyServiceGoogle, func(s string) string { return fakeTranslated("官:", s) }, nil),
		[]string{"谷一", "谷二", "谷三"})
	res, err := runGoogleKeyChain(t)
	if err != nil || strings.Count(res.lrc, "官:") != 3 || res.engines != "google-api=3" || res.order != "apple google" {
		t.Fatalf("err=%v engines=%q order=%q\n%s", err, res.engines, res.order, res.lrc)
	}
	if official.Load() != 1 || free.Load() != 0 {
		t.Errorf("official=%d free=%d", official.Load(), free.Load())
	}
	r := (*reqs)[0]
	if r.Method != http.MethodPost || r.Header.Get("X-Goog-Api-Key") != userKeyTestKey || strings.Contains(r.URL.String(), userKeyTestKey) {
		t.Errorf("请求: %s %s key=%q", r.Method, r.URL, r.Header.Get("X-Goog-Api-Key"))
	}
}

// 填了密钥、官方接口原样交回(当成已经是目标语言):不再拿免费端点重翻一遍。
func TestChainGoogleKeyUntranslatedStaysOffFreeEndpoint(t *testing.T) {
	official, free, _ := googleKeyFakes(t, userKeyFake(t, userKeyServiceGoogle, func(s string) string { return s }, nil),
		[]string{"谷一", "谷二", "谷三"})
	_, _ = runGoogleKeyChain(t)
	if official.Load() != 1 || free.Load() != 0 {
		t.Errorf("official=%d free=%d", official.Load(), free.Load())
	}
}

// 没填密钥:照旧走免费端点,官方接口不碰。
func TestChainGoogleWithoutKeyUsesFreeEndpoint(t *testing.T) {
	official, free, _ := googleKeyFakes(t, nil, []string{"谷一", "谷二", "谷三"})
	res, err := runGoogleKeyChain(t)
	if err != nil || res.engines != "google=3" || official.Load() != 0 || free.Load() != 1 {
		t.Errorf("err=%v engines=%q official=%d free=%d", err, res.engines, official.Load(), free.Load())
	}
}

// 密钥被拒:这一次就回到免费端点接着翻,状态文件记下 Google 被拒;冷却期间不再请求官方接口;免费端点也没翻出来时按服务
// 不可用交回、不记这首歌一次尝试;换了能用的密钥后翻成一次,状态文件删掉。
func TestChainGoogleKeyRejectedFallsBackToFreeEndpoint(t *testing.T) {
	path := filepath.Join(t.TempDir(), "translate-status.json")
	setUserKeyStatusPath(path)
	t.Cleanup(func() { setUserKeyStatusPath("") })
	rejected := true
	ok := userKeyFake(t, userKeyServiceGoogle, func(s string) string { return fakeTranslated("官:", s) }, nil)
	free := []string{"谷一", "谷二", "谷三"}
	official, freeCalls, _ := googleKeyFakes(t, func(w http.ResponseWriter, r *http.Request) {
		if rejected {
			w.WriteHeader(http.StatusBadRequest)
			_, _ = io.WriteString(w, googleCloudError(400, "API key not valid. Please pass a valid API key.", "INVALID_ARGUMENT", "badRequest", "API_KEY_INVALID"))
			return
		}
		ok(w, r)
	}, nil)
	useFakeGoogle(t, func(w http.ResponseWriter, _ *http.Request) {
		freeCalls.Add(1)
		_, _ = io.WriteString(w, googleReply(t, free))
	})

	res, err := runGoogleKeyChain(t)
	if err != nil || res.engines != "google=3" || official.Load() != 1 || freeCalls.Load() != 1 {
		t.Fatalf("被拒应回到免费端点: err=%v engines=%q official=%d free=%d", err, res.engines, official.Load(), freeCalls.Load())
	}
	var status userKeyStatusFile
	data, err := os.ReadFile(path)
	if err != nil || json.Unmarshal(data, &status) != nil || status.Service != "google" || status.Kind != userKeyFailAuth {
		t.Fatalf("状态文件: %s %v", data, err)
	}

	if res, err := runGoogleKeyChain(t); err != nil || res.engines != "google=3" || official.Load() != 1 || freeCalls.Load() != 2 {
		t.Errorf("冷却中: err=%v engines=%q official=%d free=%d", err, res.engines, official.Load(), freeCalls.Load())
	}

	free = []string{"きみのことがすき", "あいたいよ", "よるがあける"}
	if res, err := runGoogleKeyChain(t); !errors.Is(err, errTranslateServiceDown) || res.lrc != "" {
		t.Errorf("免费端点也没翻出来应报服务不可用: %v %+v", err, res)
	}

	rejected = false
	setUserKeyAccount(userKeyServiceGoogle, userKeyTestKey+"-new")
	if res, err := runGoogleKeyChain(t); err != nil || res.engines != "google-api=3" || official.Load() != 2 {
		t.Errorf("换了密钥: err=%v engines=%q official=%d", err, res.engines, official.Load())
	}
	if _, err := os.Stat(path); err == nil {
		t.Error("翻成一次应删掉状态文件")
	}
}

// 密钥头一回被拒、免费端点回了话却原样交回:整首没翻出来,按服务不可用交回、不记这首歌一次尝试。
func TestChainGoogleKeyRejectedNothingTranslatedIsServiceDown(t *testing.T) {
	official, free, _ := googleKeyFakes(t, func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusBadRequest)
		_, _ = io.WriteString(w, googleCloudError(400, "x", "INVALID_ARGUMENT", "badRequest", "API_KEY_INVALID"))
	}, []string{"きみのことがすき", "あいたいよ", "よるがあける"})
	res, err := runGoogleKeyChain(t)
	if !errors.Is(err, errTranslateServiceDown) || res.lrc != "" || official.Load() != 1 || free.Load() != 1 {
		t.Errorf("err=%v lrc=%q official=%d free=%d", err, res.lrc, official.Load(), free.Load())
	}
}

// 命令行 -key-file:service=file,逗号分开;服务名不认识、文件为空都拒。
func TestReadTranslateKeyFiles(t *testing.T) {
	dir := t.TempDir()
	key := filepath.Join(dir, "google.key")
	empty := filepath.Join(dir, "empty.key")
	_ = os.WriteFile(key, []byte(" k-123\n"), 0o600)
	_ = os.WriteFile(empty, []byte("\n"), 0o600)
	got, err := readTranslateKeyFiles("google=" + key + ",deepl=" + key)
	if err != nil || got["google"].key != "k-123" || got["deepl"].service != "deepl" || len(got) != 2 {
		t.Errorf("got=%+v err=%v", got, err)
	}
	for _, bad := range []string{"bing=" + key, "google", "google=" + empty, "google=" + filepath.Join(dir, "missing")} {
		if _, err := readTranslateKeyFiles(bad); err == nil {
			t.Errorf("%s 应拒", bad)
		}
	}
}
