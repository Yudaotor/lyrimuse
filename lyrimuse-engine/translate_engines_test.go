package main

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
)

// testUserKeyService:useFakeUserKey 选的那一家,setOnDeviceOnly(false) 时一起开回来。
var testUserKeyService string

// setTranslationEngine 在当前列表里开 / 关一级,开着的按默认顺序排。
func setTranslationEngine(id string, on bool) {
	f := featuresRef()
	enabled := slices.DeleteFunc(slices.Clone(f.translationEngines()), func(s string) bool { return s == id })
	if on {
		enabled = append(enabled, id)
	}
	out := []string{}
	for _, s := range translationEngineDefaultOrder {
		if slices.Contains(enabled, s) {
			out = append(out, s)
		}
	}
	f.LyricsTranslationEngines = out
}

// setOnDeviceOnly 对应旧的「只用本机翻译」:开 = 联网的几级全关;关 = Google、MyMemory 和 useFakeUserKey 选的那家开回来。
func setOnDeviceOnly(on bool) {
	for _, id := range translationEngineDefaultOrder {
		if translationEngineLocal(id) {
			continue
		}
		online := id == translationEngineGoogle || id == translationEngineMyMemory || id == testUserKeyService
		setTranslationEngine(id, !on && online)
	}
}

// setTranslationEngineOrder 把列表换成 ids(都开着、按给的顺序)。
func setTranslationEngineOrder(ids ...string) {
	featuresRef().LyricsTranslationEngines = append([]string{}, ids...)
}

// 存取:按列表顺序,只留开着的;不认识的、重复的跳过;列表里没写到的已知来源算关。
func TestResolveTranslationEngines(t *testing.T) {
	var f featureFlagsFile
	raw := `{"lyrics_translation_engines":[{"id":"google","on":true},{"id":"apple","on":true},{"id":"future","on":true},` +
		`{"id":"Bergamot","on":true},{"id":"google","on":false},{"id":"mymemory","on":false}]}`
	if err := json.Unmarshal([]byte(raw), &f); err != nil {
		t.Fatal(err)
	}
	if got := buildFeatureFlags(f).LyricsTranslationEngines; !slices.Equal(got, []string{"google", "apple", "bergamot"}) {
		t.Errorf("got %v", got)
	}
	// 新键在就不看旧键。
	f.LyricsTranslationOnDeviceOnly = new(bool)
	*f.LyricsTranslationOnDeviceOnly = true
	if got := buildFeatureFlags(f).LyricsTranslationEngines; !slices.Equal(got, []string{"google", "apple", "bergamot"}) {
		t.Errorf("新键在时读了旧键: %v", got)
	}
	allOff := buildFeatureFlags(featureFlagsFile{LyricsTranslationEngines: []translationEngineEntry{{ID: "apple"}}})
	allOff.LyricsMachineTranslation = true
	if allOff.LyricsTranslationEngines == nil || allOff.machineTranslationOn() {
		t.Errorf("全关应是非 nil 的空列表、等于不机翻: %#v", allOff.LyricsTranslationEngines)
	}
	if !slices.Equal(featureFlags{}.translationEngines(), []string{"apple", "google", "mymemory"}) {
		t.Errorf("零值按旧设置的缺省: %v", featureFlags{}.translationEngines())
	}
}

// 旧设置迁移:跟 App 侧共用 shared/testdata/translate-engines/migration.json。
func TestLegacyTranslationEnginesMatchSharedCases(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join("..", "shared", "testdata", "translate-engines", "migration.json"))
	if err != nil {
		t.Fatal(err)
	}
	var cases []struct {
		Name    string                   `json:"name"`
		Legacy  json.RawMessage          `json:"legacy"`
		Engines []translationEngineEntry `json:"engines"`
	}
	if err := json.Unmarshal(raw, &cases); err != nil || len(cases) < 3 {
		t.Fatalf("样例: %v (%d)", err, len(cases))
	}
	for _, c := range cases {
		var f featureFlagsFile
		if err := json.Unmarshal(c.Legacy, &f); err != nil {
			t.Fatal(c.Name, err)
		}
		got := legacyTranslationEngines(boolOr(f.LyricsBergamotTranslation, false), boolOr(f.LyricsTranslationOnDeviceOnly, false),
			resolveTranslationService(f.LyricsTranslationService))
		if !slices.Equal(got, c.Engines) {
			t.Errorf("%s: got %v want %v", c.Name, got, c.Engines)
		}
		var want []string
		for _, e := range c.Engines {
			if e.On {
				want = append(want, e.ID)
			}
		}
		if got := buildFeatureFlags(f).LyricsTranslationEngines; !slices.Equal(got, want) {
			t.Errorf("%s: 没有新键时按旧键推导 got %v want %v", c.Name, got, want)
		}
	}
}

// 链按列表的顺序跑、跳过关掉的,全关时不发任何请求。
func TestMachineTranslationFollowsEngineList(t *testing.T) {
	type counts struct{ onDevice, google, myMemory int32 }
	run := func(t *testing.T, engines []string, google string) (translationResult, error, *counts) {
		t.Helper()
		c := &counts{}
		myMemory := setupTranslateStart(t)
		useFakeOnDevice(t, func(_ context.Context, _, _ string, lines []string) ([]string, error) {
			atomic.AddInt32(&c.onDevice, 1)
			return translateAll("端", lines), nil
		})
		googleServer(t, google, &c.google)
		if engines != nil {
			setTranslationEngineOrder(engines...)
		}
		res, err := machineTranslateLRCWithBase(context.Background(), translateClient, translateBaseURL, bergamotSong, "zh-CN", "", "")
		c.myMemory = int32(*myMemory)
		return res, err, c
	}
	t.Run("默认顺序端上在前", func(t *testing.T) {
		res, err, c := run(t, nil, "ok")
		if err != nil || res.order != "apple" || res.engines != "on-device=3" || c.google != 0 {
			t.Fatalf("err=%v order=%q engines=%q google=%d", err, res.order, res.engines, c.google)
		}
	})
	t.Run("Google 排到端上前面", func(t *testing.T) {
		res, err, c := run(t, []string{"google", "apple", "mymemory"}, "ok")
		if err != nil || res.order != "google" || res.engines != "google=3" || c.onDevice != 0 {
			t.Fatalf("err=%v order=%q engines=%q onDevice=%d", err, res.order, res.engines, c.onDevice)
		}
		if !strings.Contains(res.lrc, "谷") {
			t.Fatalf("lrc=%q", res.lrc)
		}
	})
	t.Run("Google 不通交给下一级", func(t *testing.T) {
		res, err, c := run(t, []string{"google", "apple", "mymemory"}, "down")
		if err != nil || res.order != "google apple" || res.engines != "on-device=3" || c.myMemory != 0 {
			t.Fatalf("err=%v order=%q engines=%q mymemory=%d", err, res.order, res.engines, c.myMemory)
		}
	})
	t.Run("关掉的跳过", func(t *testing.T) {
		res, err, c := run(t, []string{"mymemory"}, "ok")
		if err != nil || res.order != "mymemory" || res.engines != "mymemory=3" || c.onDevice != 0 || c.google != 0 {
			t.Fatalf("err=%v order=%q engines=%q onDevice=%d google=%d", err, res.order, res.engines, c.onDevice, c.google)
		}
	})
	t.Run("全关不机翻", func(t *testing.T) {
		res, err, c := run(t, []string{}, "ok")
		if err != nil || res.lrc != "" || c.onDevice+c.google+c.myMemory != 0 {
			t.Fatalf("err=%v lrc=%q calls=%+v", err, res.lrc, *c)
		}
		if features().machineTranslationOn() {
			t.Fatal("全关时总开关应算关")
		}
	})
	t.Run("翻到一半关掉的那一级不再发", func(t *testing.T) {
		c := &counts{}
		myMemory := setupTranslateStart(t)
		useFakeOnDevice(t, func(context.Context, string, string, []string) ([]string, error) {
			setTranslationEngine(translationEngineGoogle, false)
			return nil, errOnDeviceUnavailable
		})
		googleServer(t, "ok", &c.google)
		res, err := machineTranslateLRCWithBase(context.Background(), translateClient, translateBaseURL, bergamotSong, "zh-CN", "", "")
		if err != nil || c.google != 0 || *myMemory != 1 || res.order != "apple mymemory" {
			t.Fatalf("err=%v google=%d mymemory=%d order=%q", err, c.google, *myMemory, res.order)
		}
	})
}

// Google 关掉、只剩自填密钥:那一家不通时不按 1/3 门槛收下残缺译文,整首交回稍后重试。
func TestUserKeyDownWithoutGoogleKeepsSongForRetry(t *testing.T) {
	setupTranslateStart(t)
	useFakeOnDevice(t, noOnDevice)
	useFakeUserKey(t, userKeyServiceDeepL, func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusServiceUnavailable)
	})
	setTranslationEngineOrder(translationEngineApple, userKeyServiceDeepL)
	_, err := machineTranslateLRCWithBase(context.Background(), translateClient, translateBaseURL, bergamotSong, "zh-CN", "", "")
	if !errors.Is(err, errTranslateServiceDown) {
		t.Fatalf("err=%v", err)
	}
}
